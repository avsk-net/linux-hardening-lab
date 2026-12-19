#!/usr/bin/env bash
# harden.sh - CIS-aligned hardening for Ubuntu 24.04. Version 1 of the project: plain Bash.
#
#   sudo ./harden.sh apply      apply every control, arm a firewall rollback timer
#   sudo ./harden.sh confirm    cancel the rollback timer (run it from a NEW ssh session)
#   sudo ./harden.sh rollback   restore the pre-change firewall now
#
# Design rules (these are the interview talking points):
#   * Idempotent: every control checks the current state first; a re-run reports changed=0.
#   * Safe: sshd and sudoers files are validated BEFORE they go live.
#   * Reversible lock-out: the firewall uses "commit confirmed": it reverts by itself unless confirmed.
#   * Honest: controls a container cannot apply (auditd, sysctl, chrony) warn instead of failing.
set -euo pipefail

ROLE="${HARDEN_ROLE:-$(hostname | cut -d- -f1)}"          # web | app | gw
ROLLBACK_SECONDS="${ROLLBACK_SECONDS:-120}"
FLEET_CIDR="${FLEET_CIDR:-172.29.0.0/24}"
WG_IFACE="${WG_IFACE:-wg0}"
CHANGED=0

log()     { printf '  %s\n' "$*"; }
section() { printf '\n== %s\n' "$*"; }
warn()    { printf '  WARN: %s\n' "$*" >&2; }
changed() { CHANGED=$((CHANGED + 1)); log "changed: $*"; }
in_container() { systemd-detect-virt --container --quiet 2>/dev/null; }

# write_file <path> <mode>   (content on stdin) - only touches the file when the content differs.
write_file() {
  local path="$1" mode="$2" tmp; tmp="$(mktemp)"
  cat > "${tmp}"
  if [[ -f "${path}" ]] && cmp -s "${tmp}" "${path}" && [[ "$(stat -c %a "${path}")" == "${mode}" ]]; then
    rm -f "${tmp}"; return 1
  fi
  install -m "${mode}" -o root -g root "${tmp}" "${path}"; rm -f "${tmp}"
  changed "${path}"; return 0
}

# set_kv <file> <key> <value>   - "KEY   value" style files such as /etc/login.defs.
# Only touches real (uncommented) settings; commented documentation lines are never rewritten.
set_kv() {
  local file="$1" key="$2" value="$3"
  if grep -qE "^${key}[[:space:]]+${value}\$" "${file}" && [[ "$(grep -cE "^${key}[[:space:]]" "${file}")" == 1 ]]; then
    return 0
  fi
  if grep -qE "^${key}[[:space:]]" "${file}"; then
    # Rewrite the first real setting, drop later duplicates, leave comments alone.
    local tmp; tmp="$(mktemp)"
    awk -v k="${key}" -v v="${value}" '$1 == k { if (!done) { print k "\t" v; done = 1 }; next } { print }' "${file}" > "${tmp}"
    cat "${tmp}" > "${file}"; rm -f "${tmp}"
  else
    printf '%s\t%s\n' "${key}" "${value}" >> "${file}"
  fi
  changed "${file}: ${key}=${value}"
}

STATE_DIR=/var/lib/harden
SSH_DROPIN=/etc/ssh/sshd_config.d/10-hardening.conf

# arm_rollback: (re)start the dead-man's-switch. Unless `harden.sh confirm` runs within
# ROLLBACK_SECONDS, `harden.sh rollback` restores the sshd drop-in and the firewall.
arm_rollback() {
  systemctl stop harden-rollback.timer harden-rollback.service 2>/dev/null || true
  systemd-run --quiet --unit=harden-rollback --on-active="${ROLLBACK_SECONDS}s" "$(readlink -f "$0")" rollback
}

require_root() { [[ ${EUID} -eq 0 ]] || { echo "run as root (sudo)" >&2; exit 1; }; }

# --------------------------------------------------------------------------- packages
c_packages() {
  section "Packages: patches and security tooling"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  # Patch first: Lynis PKGS-7392 warns about packages with known vulnerabilities.
  local before after
  before="$(dpkg-query -W -f='${Package}=${Version}\n' | sha256sum)"
  apt-get -y -qq -o Dpkg::Options::=--force-confold upgrade
  after="$(dpkg-query -W -f='${Package}=${Version}\n' | sha256sum)"
  [[ "${before}" == "${after}" ]] || changed "system packages upgraded"

  local want=(libpam-pwquality libpam-tmpdir apt-listchanges needrestart fail2ban debsums apt-show-versions
              acct sysstat auditd aide aide-common rkhunter unattended-upgrades nftables)
  local missing=() p
  for p in "${want[@]}"; do dpkg -s "${p}" >/dev/null 2>&1 || missing+=("${p}"); done
  if ((${#missing[@]})); then
    apt-get install -y -qq --no-install-recommends "${missing[@]}" >/dev/null && changed "installed: ${missing[*]}"
  fi
}

# --------------------------------------------------------------------------- ssh
c_ssh() {
  section "SSH: keys only, no root, no forwarding"
  local dropin="${SSH_DROPIN}" backup existed=no; backup="$(mktemp)"
  mkdir -p "${STATE_DIR}"; rm -f "${STATE_DIR}/sshd-dropin.rollback" "${STATE_DIR}/sshd-dropin.absent"
  if [[ -f "${dropin}" ]]; then cp -a "${dropin}" "${backup}"; cp -a "${dropin}" "${STATE_DIR}/sshd-dropin.rollback"; existed=yes
  else touch "${STATE_DIR}/sshd-dropin.absent"; fi
  if write_file "${dropin}" 644 <<EOF
# managed by harden.sh
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AllowUsers ${SSH_ALLOW_USERS:-ansible}
X11Forwarding no
AllowTcpForwarding no
AllowAgentForwarding no
TCPKeepAlive no
MaxAuthTries 3
MaxSessions 2
LoginGraceTime 20
LogLevel VERBOSE
ClientAliveInterval 300
ClientAliveCountMax 2
Banner /etc/issue.net
EOF
  then
    # Validate the FULL effective config before reloading. A typo must never lock us out.
    if sshd -t; then
      # sshd -t only proves the SYNTAX is valid. A valid-but-wrong config (e.g. AllowUsers without
      # the admin) still locks us out, so arm the rollback timer before reloading.
      arm_rollback
      systemctl reload ssh && log "sshd reloaded (auto-rollback in ${ROLLBACK_SECONDS}s unless confirmed)"
    else
      warn "sshd -t failed, reverting drop-in"
      if [[ "${existed}" == yes ]]; then cp -a "${backup}" "${dropin}"; else rm -f "${dropin}"; fi
      exit 1
    fi
  fi
  # Only touch it when the mode is wrong: an unconditional chmod changes the inode's ctime on every run,
  # which AIDE reports as a change even though nothing meaningful happened.
  if [[ -f /etc/ssh/sshd_config && "$(stat -c %a /etc/ssh/sshd_config)" != 600 ]]; then
    chmod 600 /etc/ssh/sshd_config; changed "/etc/ssh/sshd_config mode -> 600"
  fi
  rm -f "${backup}"
}

# --------------------------------------------------------------------------- sudo
c_sudo() {
  section "sudo: pty + logging, validated with visudo"
  local tmp; tmp="$(mktemp)"
  printf 'Defaults use_pty\nDefaults logfile="/var/log/sudo.log"\nDefaults !visiblepw\n' > "${tmp}"
  if ! visudo -cf "${tmp}" >/dev/null; then rm -f "${tmp}"; warn "sudoers snippet invalid, not installed"; exit 1; fi
  write_file /etc/sudoers.d/90-hardening 440 < "${tmp}" || true
  rm -f "${tmp}"
  visudo -c >/dev/null || { warn "global sudoers invalid"; exit 1; }
}

# --------------------------------------------------------------------------- accounts
c_accounts() {
  section "Accounts: password aging, hashing rounds, strength, umask"
  set_kv /etc/login.defs PASS_MAX_DAYS 90
  set_kv /etc/login.defs PASS_MIN_DAYS 1
  set_kv /etc/login.defs PASS_WARN_AGE 7
  set_kv /etc/login.defs SHA_CRYPT_MIN_ROUNDS 100000
  set_kv /etc/login.defs SHA_CRYPT_MAX_ROUNDS 200000
  set_kv /etc/login.defs UMASK 027
  # login.defs only seeds NEW accounts. Existing accounts that have a usable password keep their old
  # ageing until chage is run on them. Accounts without a password (locked, or key-only like the admin)
  # are skipped on purpose: expiring them could lock the key-only admin out through PAM.
  local user hash minage maxage warnage
  while IFS=: read -r user hash _ minage maxage warnage _; do
    [[ -z "${hash}" || "${hash}" == '!'* || "${hash}" == '*'* ]] && continue
    [[ "$(id -u "${user}" 2>/dev/null || echo 0)" -ge 1000 ]] || continue
    if [[ "${minage}" != 1 || "${maxage}" != 90 || "${warnage}" != 7 ]]; then
      chage -m 1 -M 90 -W 7 "${user}" && changed "password ageing set for existing account ${user}"
    fi
  done < <(getent shadow)
  write_file /etc/security/pwquality.conf 644 <<'EOF' || true
# managed by harden.sh
minlen = 14
minclass = 3
maxrepeat = 3
dictcheck = 1
usercheck = 1
enforcing = 1
EOF
  write_file /etc/security/limits.d/10-no-core.conf 644 <<'EOF' || true
# managed by harden.sh - no core dumps (they can contain secrets)
*  hard  core  0
EOF
  grep -qE '^\*[[:space:]]+hard[[:space:]]+core[[:space:]]+0' /etc/security/limits.conf \
    || { printf '*\thard\tcore\t0\n' >> /etc/security/limits.conf; changed "/etc/security/limits.conf core=0"; }
}

# --------------------------------------------------------------------------- banners
c_banners() {
  section "Legal banners"
  local text='Authorized use only. Activity is monitored and logged. Unauthorized access is prohibited.'
  write_file /etc/issue 644 <<<"${text}" || true
  write_file /etc/issue.net 644 <<<"${text}" || true
}

# --------------------------------------------------------------------------- kernel
c_kernel() {
  section "Kernel: unused protocols, USB storage, sysctl"
  write_file /etc/modprobe.d/90-hardening.conf 644 <<'EOF' || true
# managed by harden.sh - rarely needed, historically exploited
install dccp /bin/true
install sctp /bin/true
install rds /bin/true
install tipc /bin/true
install usb-storage /bin/true
EOF
  if write_file /etc/sysctl.d/90-hardening.conf 644 <<'EOF'
# managed by harden.sh
dev.tty.ldisc_autoload = 0
fs.protected_fifos = 2
fs.protected_hardlinks = 1
fs.protected_regular = 2
fs.protected_symlinks = 1
fs.suid_dumpable = 0
kernel.core_uses_pid = 1
kernel.kptr_restrict = 2
kernel.sysrq = 0
kernel.unprivileged_bpf_disabled = 1
net.core.bpf_jit_harden = 2
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv4.conf.all.log_martians = 1
net.ipv4.conf.default.log_martians = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.tcp_syncookies = 1
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
EOF
  then :; fi
  # Live values: on a VM this applies everything; in a container most keys are read-only.
  if ! sysctl --system >/dev/null 2>&1; then
    if in_container; then warn "some sysctl keys are read-only in a container (applied from the file on a real host)"
    else warn "sysctl --system reported errors"; fi
  fi
}

# --------------------------------------------------------------------------- permissions
c_permissions() {
  section "File permissions"
  local f m
  for f in /etc/crontab /etc/cron.hourly /etc/cron.daily /etc/cron.weekly /etc/cron.monthly /etc/cron.d; do
    [[ -e "${f}" ]] || continue
    m="$(stat -c %a "${f}")"
    [[ "${m}" =~ ^[0-7]00$ ]] || { chmod og-rwx "${f}"; changed "${f} ${m} -> og-rwx"; }
  done
  # Compilers and assemblers: root only (Lynis HRDN-7222). Resolve symlinks, chmod the real file.
  for f in /usr/bin/as /usr/bin/gcc /usr/bin/cc /usr/bin/g++ /usr/bin/c++ /usr/bin/make; do
    [[ -e "${f}" ]] || continue
    f="$(readlink -f "${f}")"; m="$(stat -c %a "${f}")"
    [[ "${m: -1}" == 0 ]] || { chmod o-rx "${f}"; changed "${f} ${m} -> o-rx"; }
  done
}

# --------------------------------------------------------------------------- services
c_services() {
  section "Accounting, audit, brute-force protection, patching"
  local u
  # sed -i rewrites the file even when nothing matches; only run it when there is something to change.
  if grep -q '^ENABLED="false"' /etc/default/sysstat 2>/dev/null; then
    sed -i 's/^ENABLED="false"/ENABLED="true"/' /etc/default/sysstat; changed "/etc/default/sysstat enabled"
  fi
  for u in acct sysstat fail2ban unattended-upgrades; do
    if ! systemctl is-enabled --quiet "${u}" 2>/dev/null; then
      if systemctl enable --now "${u}" >/dev/null 2>&1; then changed "enabled ${u}"; else warn "could not enable ${u}"; fi
    fi
  done
  # auditd needs the host kernel's audit netlink socket; a container cannot own it.
  if in_container; then warn "auditd skipped: containers cannot own the kernel audit socket (runs on VMs)"
  elif systemctl enable --now auditd >/dev/null 2>&1; then log "auditd enabled"
  else warn "auditd failed to start"; fi

  write_file /etc/apt/apt.conf.d/20auto-upgrades 644 <<'EOF' || true
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
  # Keep our settings out of the package-owned jail.conf (it is overwritten on upgrade).
  if [[ ! -f /etc/fail2ban/jail.local ]] && [[ -f /etc/fail2ban/jail.conf ]]; then
    cp /etc/fail2ban/jail.conf /etc/fail2ban/jail.local; changed "/etc/fail2ban/jail.local created"
  fi
  if write_file /etc/fail2ban/jail.d/sshd.local 644 <<'EOF'
[sshd]
enabled = true
backend = systemd
maxretry = 3
findtime = 10m
bantime = 1h
EOF
  then
    systemctl restart fail2ban >/dev/null 2>&1 || true
  fi
}

# --------------------------------------------------------------------------- integrity
c_integrity() {
  section "File integrity: AIDE on the paths attackers change"
  # Scoped on purpose: scanning / takes minutes and mostly reports noise. These paths hold the
  # configuration and binaries that matter. SHA-256 + SHA-512 checksums.
  write_file /etc/aide/aide.conf 644 <<'EOF' || true
# managed by harden.sh
database_in=file:/var/lib/aide/aide.db
database_out=file:/var/lib/aide/aide.db.new
database_new=file:/var/lib/aide/aide.db.new
gzip_dbout=no
report_url=stdout
Critical = p+i+n+u+g+s+m+c+sha256+sha512
/etc Critical
/usr/bin Critical
/usr/sbin Critical
/boot Critical
!/etc/mtab
!/etc/resolv.conf
!/etc/hosts
!/etc/hostname
EOF
  # An integrity database nobody compares against detects nothing. Check daily; a non-zero exit
  # (aide found a difference) fails the unit, which shows in `systemctl --failed` and the journal.
  write_file /etc/systemd/system/aide-check.service 644 <<'EOF' || true
[Unit]
Description=AIDE file integrity check (managed by harden.sh)
[Service]
Type=oneshot
ExecStart=/usr/bin/aide --config /etc/aide/aide.conf --check
EOF
  if write_file /etc/systemd/system/aide-check.timer 644 <<'EOF'
[Unit]
Description=Daily AIDE file integrity check (managed by harden.sh)
[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true
[Install]
WantedBy=timers.target
EOF
  then systemctl daemon-reload; fi
  if ! systemctl is-enabled --quiet aide-check.timer 2>/dev/null; then
    if systemctl enable --now aide-check.timer >/dev/null 2>&1; then changed "aide-check.timer enabled"; else warn "could not enable aide-check.timer"; fi
  fi
}

# The baseline must be the LAST thing taken: anything this script writes after it (timer units, firewall
# files) would show up as a difference on the first scheduled check. Taken once; after an intended change
# run `aide --update` and move aide.db.new into place (see README).
c_aide_baseline() {
  section "File integrity: baseline taken after every other change"
  mkdir -p /var/lib/aide
  if [[ ! -f /var/lib/aide/aide.db ]]; then
    aide --config /etc/aide/aide.conf --init >/dev/null 2>&1 || true
    if [[ -f /var/lib/aide/aide.db.new ]]; then mv /var/lib/aide/aide.db.new /var/lib/aide/aide.db; changed "AIDE database initialised"
    else warn "AIDE database could not be created"; fi
  fi
}

# --------------------------------------------------------------------------- firewall
c_firewall() {
  section "Firewall: nftables default-deny with commit-confirmed rollback"
  local ports='' extra=''
  case "${ROLE}" in
    web) ports='80, 443' ;;
    app) extra="ip saddr ${FLEET_CIDR} tcp dport 8080 accept" ;;
    gw)  extra='udp dport 51820 accept' ;;
  esac
  # A gateway must forward tunnel traffic; every other role must not. Only the WireGuard interface may
  # forward, plus replies. (NAT/masquerade is not configured here, see README limits.)
  local fwd=''
  [[ "${ROLE}" != gw ]] || fwd="iifname \"${WG_IFACE}\" accept; ct state established,related accept"

  local rules; rules="$(mktemp)"
  {
    echo 'add table inet filter'
    echo 'flush table inet filter'
    echo 'table inet filter {'
    echo '  chain input {'
    echo '    type filter hook input priority 0; policy drop;'
    echo '    ct state established,related accept'
    echo '    ct state invalid drop'
    echo '    iif lo accept'
    echo '    ip protocol icmp accept'
    echo '    ip6 nexthdr icmpv6 accept'
    echo '    tcp dport 22 accept'
    [[ -z "${ports}" ]] || echo "    tcp dport { ${ports} } accept"
    [[ -z "${extra}" ]] || echo "    ${extra}"
    echo '  }'
    echo "  chain forward { type filter hook forward priority 0; policy drop; ${fwd}${fwd:+;} }"
    echo '  chain output { type filter hook output priority 0; policy accept; }'
    echo '}'
  } > "${rules}"
  nft -c -f "${rules}" || { warn "ruleset failed validation, not applied"; rm -f "${rules}"; exit 1; }

  if [[ -f /etc/nftables.conf ]] && cmp -s "${rules}" /etc/nftables.conf; then
    rm -f "${rules}"; log "firewall already up to date"; return 0
  fi

  # Commit-confirmed: snapshot, arm a timer that restores the snapshot, then load the new rules.
  nft list table inet filter > /etc/nftables.rollback 2>/dev/null || : > /etc/nftables.rollback
  cp -a /etc/nftables.conf /etc/nftables.conf.rollback 2>/dev/null || : > /etc/nftables.conf.rollback
  arm_rollback
  install -m 600 "${rules}" /etc/nftables.conf; rm -f "${rules}"
  nft -f /etc/nftables.conf
  systemctl enable nftables >/dev/null 2>&1 || true
  changed "firewall loaded; auto-rollback in ${ROLLBACK_SECONDS}s unless you run: harden.sh confirm"
}

do_confirm() {
  systemctl stop harden-rollback.timer 2>/dev/null && echo "confirmed: rollback timer cancelled" || echo "nothing to confirm (no timer armed)"
}

do_rollback() {
  echo "ROLLBACK: restoring previous sshd drop-in and firewall"
  if [[ -f "${STATE_DIR}/sshd-dropin.rollback" ]]; then cp -a "${STATE_DIR}/sshd-dropin.rollback" "${SSH_DROPIN}"
  elif [[ -f "${STATE_DIR}/sshd-dropin.absent" ]]; then rm -f "${SSH_DROPIN}"; fi
  if sshd -t; then systemctl reload ssh || true; fi
  nft delete table inet filter 2>/dev/null || true
  [[ -s /etc/nftables.rollback ]] && nft -f /etc/nftables.rollback
  if [[ -f /etc/nftables.conf.rollback ]]; then
    if [[ -s /etc/nftables.conf.rollback ]]; then cp -a /etc/nftables.conf.rollback /etc/nftables.conf
    else : > /etc/nftables.conf; fi
  fi
  exit 0
}

do_apply() {
  require_root
  echo "harden.sh: role=${ROLE} host=$(hostname)"
  c_packages; c_ssh; c_sudo; c_accounts; c_banners; c_kernel; c_permissions; c_services; c_integrity; c_firewall; c_aide_baseline
  printf '\nharden.sh done: changed=%d\n' "${CHANGED}"
}

case "${1:-}" in
  apply)    do_apply ;;
  confirm)  require_root; do_confirm ;;
  rollback) require_root; do_rollback ;;
  *) echo "usage: $0 apply|confirm|rollback" >&2; exit 2 ;;
esac

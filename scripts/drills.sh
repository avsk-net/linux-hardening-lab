#!/usr/bin/env bash
# Failure drills for the Ansible implementation. Needs a hardened fleet (make harden-ansible).
# Usage: scripts/drills.sh lockout|broken-sudoers|bad-sshd
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
ANS="ansible-playbook -i ansible/inventory/hosts.yml ansible/playbooks/harden.yml"
export ANSIBLE_CONFIG=ansible/ansible.cfg

lockout() {
  echo "DRILL lockout: a firewall change that removes the SSH rule on web-01 (rollback timer 20s)"
  # Start from a state where the ruleset WILL change: add a harmless marker by changing the SSH rule set.
  $ANS --limit web-01 --tags firewall -e '{"hardening_firewall_ssh_ports":[],"hardening_rollback_seconds":20}' 2>&1 \
    | grep -E "^fatal|PLAY RECAP|^web-01" | cut -c1-150
  echo "  -> play failed: the fresh SSH session could not connect. Now wait for the timer:"
  for i in $(seq 1 15); do
    if ansible -i ansible/inventory/hosts.yml web-01 -m ping -T 5 2>&1 | grep -q SUCCESS; then
      echo "  -> web-01 reachable again after ~$((i * 3))s (no human action)"; break
    fi
    sleep 3
  done
  docker exec web-01 nft list chain inet filter input | grep -E "dport (22|\{ 22)" | sed 's/^/  rules restored: /'
  docker exec web-01 cmp /etc/nftables.conf /etc/nftables.conf.rollback && echo "  persisted /etc/nftables.conf == pre-change snapshot"
  $ANS --limit web-01 --tags firewall 2>&1 | grep -E "^web-01" | cut -c1-110
}

broken-sudoers() {
  echo "DRILL broken-sudoers: inject an invalid sudoers line on app-01"
  $ANS --limit app-01 --tags sudo -e 'hardening_sudoers_extra="this is not valid sudoers syntax"' 2>&1 \
    | grep -E "^fatal|failed to validate|PLAY RECAP|^app-01" | cut -c1-200
  echo "  -> validation rejected it. sudo must still work and the bad file must not exist:"
  docker exec app-01 bash -c 'visudo -c >/dev/null && echo "  visudo -c: OK"; grep -c "not valid" /etc/sudoers.d/90-hardening || true'
  ssh -i .lab/id_ed25519 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR ansible@172.29.0.12 'sudo -n true && echo "  sudo still works for ansible"'
}

bad-sshd() {
  echo "DRILL bad-sshd: AllowUsers that is VALID syntax but excludes the admin (sshd -t passes!) on gw-01"
  $ANS --limit gw-01 --tags ssh -e '{"hardening_ssh_allow_users":["nobody"]}' 2>&1 \
    | grep -E "^fatal|Probe|rescued|PLAY RECAP|^gw-01" | cut -c1-170
  echo "  -> expected: probe failed, previous drop-in restored, host still reachable:"
  ansible -i ansible/inventory/hosts.yml gw-01 -m ping 2>&1 | grep -E "SUCCESS|UNREACHABLE" | cut -c1-60
  docker exec gw-01 grep -c "AllowUsers ansible" /etc/ssh/sshd_config.d/10-hardening.conf | sed 's/^/  AllowUsers ansible lines: /'
  $ANS --limit gw-01 --tags ssh 2>&1 | grep -E "^gw-01" | cut -c1-110
}

bash-lockout() {
  echo "DRILL bash-lockout: Bash version applies an AllowUsers that excludes the admin on gw-01 (rollback 20s)"
  SSH_ALLOW_USERS=nobody ROLLBACK_SECONDS=20 NODES=gw-01 scripts/harden-bash.sh 2>&1 | grep -E "sshd reloaded|could not reconnect|Permission denied" | cut -c1-150
  echo "  -> the confirm step could not reconnect, so nothing cancelled the timer. Waiting for it:"
  for i in $(seq 1 15); do
    if ssh -i .lab/id_ed25519 -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR ansible@172.29.0.13 true 2>/dev/null; then
      echo "  -> gw-01 accepts ansible again after ~$((i * 3))s (sshd drop-in restored automatically)"; break
    fi
    sleep 3
  done
  docker exec gw-01 grep -E "^AllowUsers" /etc/ssh/sshd_config.d/10-hardening.conf | sed 's/^/  effective: /'
}

case "${1:-}" in
  lockout) lockout ;; bash-lockout) bash-lockout ;; broken-sudoers) broken-sudoers ;; bad-sshd) bad-sshd ;;
  *) echo "usage: $0 lockout|bash-lockout|broken-sudoers|bad-sshd" >&2; exit 2 ;;
esac

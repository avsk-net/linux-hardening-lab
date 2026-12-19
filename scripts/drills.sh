#!/usr/bin/env bash
# Failure drills. Each one ASSERTS its outcome, so a drill that does not behave as documented exits non-zero.
# Needs a hardened fleet (make ansible).
# Usage: scripts/drills.sh lockout|broken-sudoers|bad-sshd|bash-lockout|aging|all
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
ANS=(ansible-playbook -i ansible/inventory/hosts.yml ansible/playbooks/harden.yml)
export ANSIBLE_CONFIG=ansible/ansible.cfg
SSH_OPTS=(-i .lab/id_ed25519 -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
FAILS=0

expect() {  # description, then a command that must succeed
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "  PASS  $d"; else echo "  FAIL  $d"; FAILS=$((FAILS + 1)); fi
}
not()       { ! "$@"; }
has()       { grep -q -- "$1" <<<"$2"; }
reachable() { ansible -i ansible/inventory/hosts.yml "$1" -m ping -T 5 2>&1 | grep -q SUCCESS; }
wait_reachable() {  # host, max polls
  local i
  for i in $(seq 1 "$2"); do reachable "$1" && { echo "  -> $1 reachable again after ~$((i * 3))s"; return 0; }; sleep 3; done
  echo "  -> $1 STILL UNREACHABLE"; return 1
}
wait_ssh() {  # ip, max polls
  local i
  for i in $(seq 1 "$2"); do ssh "${SSH_OPTS[@]}" "ansible@$1" true && return 0; sleep 3; done
  return 1
}
no_change() {  # host, tag: a following run must report changed=0
  ! "${ANS[@]}" --limit "$1" --tags "$2" 2>&1 | grep -E "^$1 " | grep -vq 'changed=0 '
}

lockout() {
  local out rc
  echo "DRILL lockout: a firewall change that removes the SSH rule on web-01 (rollback timer 20s)"
  out=$("${ANS[@]}" --limit web-01 --tags firewall -e '{"hardening_firewall_ssh_ports":[],"hardening_rollback_seconds":20}' 2>&1); rc=$?
  expect "the play failed because the fresh SSH session could not connect (rc=$rc)" test "$rc" -ne 0
  expect "the rollback timer restored access with no human action" wait_reachable web-01 15
  expect "the SSH rule is back in the live ruleset" bash -c 'docker exec web-01 nft list chain inet filter input | grep -qE "dport (22|\{ 22)"'
  expect "persisted /etc/nftables.conf equals the pre-change snapshot" docker exec web-01 cmp /etc/nftables.conf /etc/nftables.conf.rollback
  expect "a normal run afterwards changes nothing" no_change web-01 firewall
}

broken-sudoers() {
  local out rc
  echo "DRILL broken-sudoers: inject an invalid sudoers line on app-01"
  out=$("${ANS[@]}" --limit app-01 --tags sudo -e 'hardening_sudoers_extra="this is not valid sudoers syntax"' 2>&1); rc=$?
  expect "the play failed (rc=$rc)" test "$rc" -ne 0
  expect "visudo said why" has "failed to validate" "$out"
  expect "the bad line never reached /etc/sudoers.d/90-hardening" not docker exec app-01 grep -q "not valid" /etc/sudoers.d/90-hardening
  expect "global sudoers is still valid" docker exec app-01 visudo -c
  expect "sudo still works for the admin" ssh "${SSH_OPTS[@]}" ansible@172.29.0.12 'sudo -n true'
}

bad-sshd() {
  local out rc
  echo "DRILL bad-sshd: AllowUsers that is VALID syntax but excludes the admin (sshd -t passes!) on gw-01"
  out=$("${ANS[@]}" --limit gw-01 --tags ssh -e '{"hardening_ssh_allow_users":["nobody"]}' 2>&1); rc=$?
  expect "the play failed (rc=$rc)" test "$rc" -ne 0
  expect "the post-change probe is what caught it" has "Probe" "$out"
  expect "the host is still reachable" reachable gw-01
  expect "the previous drop-in is back (AllowUsers ansible)" docker exec gw-01 grep -q "^AllowUsers ansible$" /etc/ssh/sshd_config.d/10-hardening.conf
  expect "a normal run afterwards changes nothing" no_change gw-01 ssh
}

bash-lockout() {
  local out rc
  echo "DRILL bash-lockout: Bash version applies an AllowUsers that excludes the admin on gw-01 (rollback 20s)"
  out=$(SSH_ALLOW_USERS=nobody ROLLBACK_SECONDS=20 NODES=gw-01 scripts/harden-bash.sh 2>&1); rc=$?
  expect "the bad drop-in was applied on the node" has "changed: /etc/ssh/sshd_config.d/10-hardening.conf" "$out"
  expect "the script said it could not reconnect and would roll back" has "could not reconnect" "$out"
  expect "the confirm step could not reconnect, so the run failed (rc=$rc)" test "$rc" -ne 0
  expect "the timer restored access with no human action (within 45 s)" wait_ssh 172.29.0.13 15
  expect "the effective AllowUsers is the admin again" docker exec gw-01 grep -q "^AllowUsers ansible$" /etc/ssh/sshd_config.d/10-hardening.conf
}

aging() {
  local out
  echo "DRILL aging: an account that already exists with a password must get the 90-day ageing (login.defs alone does not do that)"
  docker exec app-01 bash -c 'id drillpw >/dev/null 2>&1 || useradd -m -p "$(openssl passwd -6 drill-only-secret)" drillpw; chage -m 0 -M 99999 -W 7 drillpw'
  expect "precondition: the account has no ageing (maximum 99999)" docker exec app-01 bash -c 'chage -l drillpw | grep -q "Maximum.*99999"'
  out=$("${ANS[@]}" --limit app-01 --tags accounts 2>&1)
  expect "the run reported a change for it" has "changed=1" "$out"
  expect "now it expires after 90 days" docker exec app-01 bash -c 'chage -l drillpw | grep -q "Maximum.*: 90"'
  expect "the key-only admin was NOT given an expiry" docker exec app-01 bash -c 'chage -l ansible | grep -q "Password expires.*never"'
  expect "a second run changes nothing" no_change app-01 accounts
  docker exec app-01 userdel -r drillpw >/dev/null 2>&1 || true
}

case "${1:-}" in
  lockout) lockout ;; bash-lockout) bash-lockout ;; broken-sudoers) broken-sudoers ;; bad-sshd) bad-sshd ;; aging) aging ;;
  all) lockout; broken-sudoers; bad-sshd; bash-lockout; aging ;;
  *) echo "usage: $0 lockout|bash-lockout|broken-sudoers|bad-sshd|aging|all" >&2; exit 2 ;;
esac
if [ "$FAILS" -ne 0 ]; then echo "DRILL FAILED: $FAILS expectation(s) not met"; exit 1; fi
echo "drill ok"

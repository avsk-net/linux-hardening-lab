#!/usr/bin/env bash
# Push hardening/harden.sh to every node over SSH, apply it, then CONFIRM from a brand-new SSH session.
# If the new session cannot connect, the node rolls its firewall back by itself.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
KEY=.lab/id_ed25519
SSH_OPTS=(-i "${KEY}" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5)
declare -A IPS=([web-01]=172.29.0.11 [app-01]=172.29.0.12 [gw-01]=172.29.0.13)

for n in ${NODES:-web-01 app-01 gw-01}; do
  ip="${IPS[$n]}"
  echo "=== ${n} (${ip})"
  scp "${SSH_OPTS[@]}" hardening/harden.sh "ansible@${ip}:/tmp/harden.sh"
  # shellcheck disable=SC2029  # ROLLBACK_SECONDS is intentionally expanded on the client side
  ssh "${SSH_OPTS[@]}" "ansible@${ip}" "sudo install -m 700 /tmp/harden.sh /usr/local/sbin/harden.sh && sudo ROLLBACK_SECONDS=${ROLLBACK_SECONDS:-120} SSH_ALLOW_USERS=${SSH_ALLOW_USERS:-ansible} /usr/local/sbin/harden.sh apply" 2>&1 \
    | grep -E "^==|changed|WARN|done" || true
  # A fresh connection proves the new firewall + sshd config still let us in.
  if ssh "${SSH_OPTS[@]}" "ansible@${ip}" "sudo /usr/local/sbin/harden.sh confirm"; then :; else
    echo "!! ${n}: could not reconnect after hardening; the node will roll back its sshd drop-in and firewall automatically"; exit 1
  fi
done

#!/usr/bin/env bash
# Prove a SECOND run changes nothing. Usage: scripts/idempotence.sh bash|ansible
# Exit 1 if any node reports a change or if no nodes were checked.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
mkdir -p .lab
case "${1:-}" in
  bash)
    scripts/harden-bash.sh > .lab/idem.log 2>&1 || { tail -20 .lab/idem.log; echo "RUN FAILED"; exit 1; }
    n="$(grep -c 'harden.sh done: changed=' .lab/idem.log || true)"
    bad="$(grep 'harden.sh done: changed=' .lab/idem.log | grep -vc 'changed=0$' || true)"
    ;;
  ansible)
    ANSIBLE_CONFIG=ansible/ansible.cfg ansible-playbook -i ansible/inventory/hosts.yml ansible/playbooks/harden.yml > .lab/idem.log 2>&1 \
      || { tail -30 .lab/idem.log; echo "RUN FAILED"; exit 1; }
    n="$(grep -cE '^(web|app|gw)-01 +: ok=' .lab/idem.log || true)"
    bad="$(grep -E '^(web|app|gw)-01 +: ok=' .lab/idem.log | grep -vc 'changed=0 ' || true)"
    ;;
  *) echo "usage: $0 bash|ansible" >&2; exit 2 ;;
esac
(( n >= 1 )) || { echo "NO NODES CHECKED: nothing was tested"; exit 1; }
if (( bad > 0 )); then grep -E 'changed=[1-9]|changed: ' .lab/idem.log | head; echo "NOT IDEMPOTENT: ${bad} of ${n} nodes changed"; exit 1; fi
echo "idempotent (${1}): changed=0 on all ${n} nodes"

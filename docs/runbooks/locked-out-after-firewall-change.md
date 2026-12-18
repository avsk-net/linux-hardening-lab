# Runbook: locked out after a firewall or sshd change
1. Wait `ROLLBACK_SECONDS` (default 120). The `harden-rollback` timer restores the previous sshd drop-in and firewall.
2. Check from a NEW session: `ssh ansible@<host> true`. If it works, run `harden.sh confirm` only if you intend to keep
   the current state, otherwise leave the rollback to finish.
3. If the timer did not fire (host rebooted mid-change, systemd broken): use the provider console / out-of-band access:
   `nft flush table inet filter` (opens the firewall), then fix `/etc/ssh/sshd_config.d/10-hardening.conf`.
4. Re-run in check mode first: `ansible-playbook ... --check --diff --limit <host>`.
5. Write down what the check missed and add a Goss test or a probe for it.

# 0002 - Risky remote changes are "commit confirmed": they revert unless a NEW session proves they worked
**Status:** accepted

## Context
Two controls can cut off the operator on a remote host: the firewall and sshd. Validating syntax is not enough.
A drill proved it: `AllowUsers nobody` is valid syntax (`sshd -t` passes) and locks the admin out.

## Decision
* **Firewall:** snapshot live table and `/etc/nftables.conf`, arm a transient systemd timer (`harden-rollback`) that
  restores both, load the new rules, open a brand-new SSH session, then disarm. If the session fails, nothing disarms
  the timer and the host heals itself.
* **sshd:** the drop-in is validated with `sshd -t`, reloaded, then a brand-new session is opened (Ansible probes from
  the controller; Bash arms the same timer and the driver script confirms from a fresh connection). A failed probe
  restores the previous drop-in.
* Never `flush ruleset`: only our own `table inet filter` is touched.

## Consequences
Every risky change needs a second, independent path to prove the host is still reachable. In the lab that is the
controller's SSH key. The persisted file is restored along with the live rules, so a reboot cannot re-lock the host.

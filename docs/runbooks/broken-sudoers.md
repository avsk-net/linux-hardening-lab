# Runbook: a sudoers change was rejected
**Symptom:** `failed to validate` from `visudo -cf` during the `sudo` tag.
1. Nothing was installed: the real `/etc/sudoers.d/90-hardening` is unchanged and sudo still works.
2. Read the stderr from the play, fix the template or the variable (`hardening_sudoers_extra` in the drill).
3. Never edit `/etc/sudoers` directly. Always `visudo` or a drop-in validated with `visudo -cf`.
4. If sudo IS broken on a host: use another admin session, or `pkexec visudo`, or boot to single-user mode.

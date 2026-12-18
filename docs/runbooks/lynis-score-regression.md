# Runbook: the Lynis score dropped
1. `make score` and diff `results/*.suggestions` against the last good run.
2. A new suggestion ID points at the control that regressed (SSH-7408, AUTH-92xx, ...).
3. `make goss` shows whether the end-state spec still holds. A failing Goss check names the file or setting.
4. Fix the control in BOTH `hardening/harden.sh` and `ansible/roles/hardening`, then re-run `make all`.

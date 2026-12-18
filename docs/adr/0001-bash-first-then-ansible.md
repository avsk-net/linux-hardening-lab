# 0001 - Write the hardening in Bash first, then port it to Ansible
**Status:** accepted

## Context
The goal is to harden Ubuntu 24.04 servers to a measurable standard and to be able to explain every control.

## Options
1. Ansible only. Fast, but it hides what each control actually does behind module parameters.
2. Bash only. Transparent and dependency-free, but every safety property (idempotence, dry run, rolling
   batches, inventory) has to be hand-built.
3. Bash first, measure, then port to Ansible and compare.

## Decision
Option 3. `hardening/harden.sh` is the readable specification of every control. `ansible/roles/hardening`
implements the same controls as tagged task files. Both are measured with the same Lynis score and the same Goss spec.

## Evidence
Both reach Lynis 84 (baseline 64) and both report `changed=0` on a second run. What Ansible adds is
`--check --diff`, `serial` rollouts, per-control `--tags`, inventory, and Molecule. What Bash needed by hand: the
`changed()` counter, the `write_file` compare-before-write helper, and the commit-confirmed rollback.

## Consequences
Two implementations to keep in sync. The shared Goss spec is what stops them drifting apart.

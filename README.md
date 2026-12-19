# linux-hardening-lab

Hardening Ubuntu 24.04 servers to a **measurable** standard, twice: first as a readable Bash script, then as an
Ansible role, with the same Lynis score and the same Goss test spec proving both. It is the codified version of
"I harden and operate Linux servers for a living", with numbers and failure drills attached.

[![ci](https://github.com/avsk-net/linux-hardening-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/avsk-net/linux-hardening-lab/actions/workflows/ci.yml)

```
make all        # fresh nodes -> baseline -> Bash -> Ansible, with every check (about 25 minutes)
make drills     # failure drills (after make ansible)
make down       # remove everything
```
Requirements: Docker, Python 3.10+, `make`, `shellcheck` (for `make lint`).
`python3 -m venv .venv && . .venv/bin/activate && pip install -r requirements.txt && ansible-galaxy collection install -r requirements.yml`

## Results (3 nodes: web, app, gw; measured in this repo)
| Stage | Lynis hardening index | Warnings | Suggestions | Second run |
|-------|----------------------|----------|-------------|-----------|
| Baseline (fresh Ubuntu 24.04) | **64** | 1 | 48 | n/a |
| After `hardening/harden.sh` (Bash) | **84** | 0 | 14 | `changed=0` on all 3 nodes |
| After the Ansible role | **84** | 0 | 13 | `changed=0` on all 3 nodes |

* Goss: 65 common checks + 4 role-specific checks per node, all pass on both implementations.
  The same spec **fails** on the unhardened nodes (`make goss-baseline`), so it is testing something.
* Molecule (`make molecule`): converge, idempotence and Goss verification pass.
* The remaining Lynis suggestions (14 after Bash, 13 after Ansible: Lynis clears TOOL-5002 once it detects an
  automation tool on the node) are things a container cannot do (boot loader, partitions, auditd, live sysctl)
  or deliberate choices (no SSH port change). Each is explained in [ADR 0003](docs/adr/0003-lynis-and-goss-as-evidence.md).
  Scores come from containers; a real VM would also apply auditd and the sysctl profile live.

## Architecture
```mermaid
flowchart LR
  C[Controller<br/>Makefile + scripts] -->|ssh| W[web-01<br/>80, 443]
  C -->|ssh| A[app-01<br/>8080 from fleet only]
  C -->|ssh| G[gw-01<br/>51820/udp]
  subgraph Node["every node: Ubuntu 24.04 + systemd"]
    S[sshd keys only] --- F[nftables default-deny] --- K[sysctl + modules] --- I[AIDE + fail2ban]
  end
  L[Lynis] -. score .-> Node
  Q[Goss spec] -. end state .-> Node
```
Two implementations of the same controls:

| | `hardening/harden.sh` (Bash) | `ansible/roles/hardening` |
|--|--|--|
| Controls | one function per control | one task file per control, one tag per control |
| Idempotence | compare-before-write helpers, `changed=` counter | modules + `--check --diff` |
| Rollout | `scripts/harden-bash.sh`, node by node | `serial: 1`, `max_fail_percentage: 0` |
| Tests | Goss + Lynis | Goss + Lynis + Molecule |

Controls: SSH keys only/no root/no forwarding, sudoers `use_pty` + log, password aging and hashing rounds,
pwquality, umask 027, no core dumps, legal banners, blocked kernel modules (dccp, sctp, rds, tipc, usb-storage),
sysctl profile, cron and compiler permissions, fail2ban, process accounting, auditd, unattended upgrades, AIDE with
SHA-256/512 (checked daily by a systemd timer), nftables default-deny with per-role rules, an sshd login banner, and password ageing applied to existing accounts as well as new ones.

## Design decisions
* [0001 Bash first, then Ansible](docs/adr/0001-bash-first-then-ansible.md)
* [0002 Commit-confirmed rollback for firewall and sshd](docs/adr/0002-commit-confirmed-rollback.md)
* [0003 Lynis measures, Goss specifies](docs/adr/0003-lynis-and-goss-as-evidence.md)

## Failure scenarios I ran (`make drills`)
| Drill | What happened |
|-------|---------------|
| Firewall change removes the SSH rule | The fresh-session check failed and the play aborted. The node **healed itself** when the 20 s rollback timer fired (reachable again within about 3 s of polling after the failure), and the persisted `/etc/nftables.conf` matched the pre-change snapshot, so a reboot would not re-lock it. |
| Invalid sudoers content | `visudo -cf` rejected it before install. The real file was untouched and sudo kept working. |
| `AllowUsers nobody` (valid syntax, wrong meaning) | **`sshd -t` passed**, so syntax validation alone would have locked the admin out. The post-reload probe opened a new session, failed, and restored the previous drop-in. This drill is why [ADR 0002](docs/adr/0002-commit-confirmed-rollback.md) exists. |
| Same lock-out in the Bash version | The driver could not reconnect, so nothing cancelled the timer; the node restored its sshd drop-in about 27 s later. |

`make drills` runs all five drills. Each one **asserts** its outcome (exit codes, messages, file contents, reachability) and exits
non-zero if reality differs; earlier versions only printed output for a human to check. The fifth drill (`aging`) creates an
account that already has a password and shows the 90-day ageing reaching it.

Runbooks: [lock-out](docs/runbooks/locked-out-after-firewall-change.md), [sudoers](docs/runbooks/broken-sudoers.md),
[Lynis regression](docs/runbooks/lynis-score-regression.md).

## Bugs the tests caught while building this
* My `set_kv` helper rewrote commented documentation lines too, leaving three `UMASK` entries in `login.defs`. Lynis
  flagged it; it now rewrites only real settings.
* Ubuntu 24.04 containers die at boot under Docker's default AppArmor profile; they need `apparmor=unconfined`.
* The first `make all` measured a "baseline" on nodes that were still hardened from an earlier run. `all` now
  recreates the nodes first.
* Running the Bash implementation on an Ansible-managed node made the next Ansible run report 5 changes
  (header comments differ). Ansible restored them and the run after that was `changed=0`: use one tool per node.

## Found and fixed in a second review
A later review of my own work found these gaps, each now fixed and covered by a Goss check or an asserting drill:
* No `Banner` in sshd, although `/etc/issue.net` existed. sshd now sends it (`sshd -T` is checked).
* `aide --check` was never run, so the integrity database detected nothing. A daily `aide-check.timer` now runs it. Testing the
  timer found a second bug: the baseline was taken before the timer units and firewall files were written, so the **first
  scheduled check would have failed on the hardening's own changes**. The baseline is now the last step of both implementations,
  and Goss runs the check and requires exit 0 on a fresh node.
* `login.defs` ageing only applies to new accounts. Existing accounts with a password now get `chage -m 1 -M 90 -W 7`.
  Accounts without a password (the key-only admin) are skipped on purpose: expiring them could lock the admin out through PAM.
* The `gw` role dropped all forwarded traffic, which defeats a gateway. It now forwards what arrives on the WireGuard
  interface (`wg0`) plus replies; other roles still drop everything. My first version of that rule had a syntax error; the
  `nft -c` validation step rejected it before anything was loaded, which is that step doing its job.
* `harden-bash.sh` swallowed a failed `apply` with `|| true`. It now stops and prints the tail of the output.

**Still not done:** forwarding is checked as a ruleset only (no real tunnel traffic in the lab), no NAT/masquerade is configured,
and after an intended change to `/etc` or the binaries you must re-baseline AIDE by hand (`aide --update`, then move
`/var/lib/aide/aide.db.new` over `aide.db`); the daily check fails until you do, which is the point.

## Security notes
No secrets in Git: the lab SSH key and the Goss binary live in `.lab/` (gitignored); Goss is downloaded with a pinned
version and a verified SHA-256. gitleaks scans the full history in CI. Actions are pinned by SHA with `contents: read`.

## Cost and teardown
$0. Everything runs in three local containers. `make down` removes them; `make clean` also removes `.lab/`.

## Interview points
* **Idempotency:** every control checks state first; the second run reports `changed=0` in both implementations.
* **Why Ansible over Bash:** check mode with diff, rolling batches, inventory and tags, Molecule. Bash stays useful as
  the readable spec and for bootstrap.
* **Rolling this out to 150 servers:** the same role behind `serial`, a canary group first, `max_fail_percentage`, a
  preflight that aborts if any host is unreachable (see my `ansible-vpn-fleet` project), and the commit-confirmed
  rollback on every risky change.
* **Why a probe after `sshd -t`:** valid is not the same as correct (drill above).

## What I would do next
1. Run the same role on real VMs (cloud or multipass) and record the live sysctl and auditd results.
2. Ship auditd and auth logs to a central log host (the monitoring project provides Loki).
3. Add a CIS benchmark scanner (OpenSCAP) alongside Lynis for a second opinion.

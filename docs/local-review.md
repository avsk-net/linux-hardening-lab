# Review this project locally, step by step

About 40 minutes (most of it is `make all` building nodes and installing packages). Run everything from the repository root.
You need Docker, Python 3.10+, `make` and `shellcheck`. About 3 GB of Docker disk for the node image and three containers.

## 0. Prerequisites
```bash
docker ps >/dev/null && echo "docker ok"
python3 --version                      # 3.10+
shellcheck --version | head -2
```

## 1. Install the tooling (once)
```bash
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt
ansible-galaxy collection install -r requirements.yml
```

## 2. Fast checks, no containers (about 1 minute)
```bash
make lint
```
Expect `Passed: 0 failure(s), 0 warning(s) ... 'production' was required, and it passed.` (ansible-lint), and no output from yamllint or shellcheck.

## 3. Read in this order (15 minutes)
1. `hardening/harden.sh`: the Bash version, one function per control family (`c_ssh`, `c_accounts`, `c_firewall` ...). Note the order: `c_aide_baseline` runs **last**.
2. `ansible/roles/hardening/tasks/`: the same controls as an Ansible role. Compare `ssh.yml` with `c_ssh`.
3. `goss/common.yaml`: the desired end state, the test spec both versions must satisfy.
4. `scripts/drills.sh`: what each failure drill asserts.
5. `docs/adr/`: why Bash first, why a commit-confirmed rollback, why Lynis plus Goss.

## 4. Run the whole experiment (about 25 minutes)
```bash
make all
```
This recreates three unhardened Ubuntu 24.04 nodes (`web-01`, `app-01`, `gw-01`), measures them, hardens them with the Bash script, re-runs it, hardens fresh nodes with Ansible, and measures again. Watch for:

| Step | What you should see |
|---|---|
| `make baseline` | Lynis hardening index **64** on every node |
| `make goss-baseline` | `good: Goss fails on unhardened nodes` (a test that cannot fail proves nothing) |
| `make bash` | second run `changed=0`, then `idempotent (bash): changed=0 on all 3 nodes, and AIDE found no touched file`, Lynis **84**, Goss `Count: 65, Failed: 0` (common) and `Count: 4, Failed: 0` (role) per node |
| `make ansible` | the same, `idempotent (ansible): ...`, Lynis 84 |

## 5. Look at what was built
```bash
cat results/after-bash.tsv                      # node, Lynis index, warnings, suggestions
docker exec web-01 sshd -T | grep -E "permitrootlogin|passwordauthentication|allowusers|banner"
docker exec web-01 nft list chain inet filter input        # default-deny, SSH and 80/443 open
docker exec gw-01  nft list chain inet filter forward      # the gateway forwards only what arrives on wg0
docker exec web-01 systemctl list-timers aide-check.timer --no-pager     # the daily integrity check
docker exec web-01 systemctl start aide-check.service; echo "aide check exit code: $?"    # 0 = nothing changed since the baseline
```

## 6. Failure drills (about 8 minutes, after `make ansible`)
```bash
make drills
```
Five drills, each asserting its outcome (lines start with `PASS` or `FAIL`; it ends with `drill ok` and exits non-zero otherwise):
`lockout` (a firewall change that removes SSH heals itself via the rollback timer), `broken-sudoers`, `bad-sshd` (valid syntax that excludes the admin: only the post-reload probe catches it), `bash-lockout`, `aging` (password ageing reaching an existing account).

## 7. Break it yourself
- On a node, `touch /etc/hardlab-test`, then `systemctl start aide-check.service`: predict the exit code (it fails: AIDE saw a new file), read `journalctl -u aide-check.service`, then remove the file and re-baseline with `aide --update`.
- In `hardening/harden.sh` change `PermitRootLogin no` to `PermitRootLogin maybe` and run `scripts/harden-bash.sh` on one node: predict which step refuses it and whether the node stays reachable.

## 8. Clean up
```bash
make down        # remove the three nodes
make clean       # also remove keys and the Goss binary
```

## Troubleshooting
| Symptom | Fix |
|---|---|
| Nodes exit immediately at boot | Ubuntu 24.04 under Docker's default AppArmor profile needs `apparmor=unconfined`; the scripts set it, so check you are using `make up`, not `docker run` |
| `make lint` fails only on CI with SC2015 | run `shellcheck -x -S style` locally to see the same notes GitHub shows |
| Goss reports one failed check right after `make bash` | run `make goss` again: the first scheduled AIDE check needs the baseline, which is created last |

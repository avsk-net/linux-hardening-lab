# Linux hardening lab. `make all` runs the complete experiment: baseline -> Bash -> Ansible.
SHELL := /bin/bash
export ANSIBLE_CONFIG := ansible/ansible.cfg
AP := ansible-playbook -i ansible/inventory/hosts.yml ansible/playbooks/harden.yml
MIN_SCORE ?= 80

.PHONY: help up reset baseline goss-baseline bash ansible all score goss drills lint molecule down clean
help:           ## Show targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-14s %s\n", $$1, $$2}'

up:             ## Start 3 unhardened Ubuntu 24.04 nodes and fetch Goss
	scripts/fleet.sh up && scripts/get-goss.sh
reset:          ## Destroy and recreate the nodes (back to unhardened)
	scripts/fleet.sh reset
baseline:       ## Lynis score of the UNHARDENED nodes
	scripts/lynis.sh baseline
goss-baseline:  ## Goss must FAIL on unhardened nodes (proves the tests test something)
	@if scripts/goss.sh >/dev/null 2>&1; then echo "UNEXPECTED: Goss passed on unhardened nodes"; exit 1; else echo "good: Goss fails on unhardened nodes"; fi
bash: reset     ## Bash implementation: harden, re-run (changed=0), score, Goss
	scripts/harden-bash.sh && scripts/idempotence.sh bash && scripts/lynis.sh after-bash $(MIN_SCORE) && scripts/goss.sh
ansible: reset  ## Ansible implementation: harden, re-run (changed=0), score, Goss
	$(AP) && scripts/idempotence.sh ansible && scripts/lynis.sh after-ansible $(MIN_SCORE) && scripts/goss.sh
all: down up baseline goss-baseline bash ansible  ## Full experiment, same evidence as the README
score:          ## Lynis score of the current nodes (label=current)
	scripts/lynis.sh current
goss:           ## Goss spec on the current nodes
	scripts/goss.sh
drills:         ## Failure drills (needs an Ansible-hardened fleet: run `make ansible` first)
	scripts/drills.sh lockout && scripts/drills.sh broken-sudoers && scripts/drills.sh bad-sshd && scripts/drills.sh bash-lockout
lint:           ## yamllint, ansible-lint, shellcheck
	yamllint . && ansible-lint && shellcheck hardening/*.sh scripts/*.sh
molecule:       ## Role test: converge, idempotence, Goss verify
	scripts/get-goss.sh && docker image inspect hardlab-node:local >/dev/null 2>&1 || docker build -q -t hardlab-node:local docker
	cd ansible/roles/hardening && molecule test
down:           ## Remove the nodes
	scripts/fleet.sh down
clean: down     ## Also remove keys and the Goss binary
	rm -rf .lab

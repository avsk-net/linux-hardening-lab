#!/usr/bin/env bash
# Lab fleet: 3 Ubuntu 24.04 nodes (web, app, gw). Usage: scripts/fleet.sh up|down|status|reset
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAB="${ROOT}/.lab"; IMAGE="hardlab-node:local"; NETWORK="hardlab"; SUBNET="172.29.0.0/24"
NODES=(web-01 app-01 gw-01)
die() { echo "error: $*" >&2; exit 1; }

up() {
  docker image inspect "${IMAGE}" >/dev/null 2>&1 || docker build -q -t "${IMAGE}" "${ROOT}/docker" >/dev/null
  docker network inspect "${NETWORK}" >/dev/null 2>&1 || docker network create --subnet "${SUBNET}" "${NETWORK}" >/dev/null
  mkdir -p "${LAB}"
  [[ -f "${LAB}/id_ed25519" ]] || ssh-keygen -q -t ed25519 -N '' -C hardlab -f "${LAB}/id_ed25519"
  local pub i=0; pub="$(cat "${LAB}/id_ed25519.pub")"
  for n in "${NODES[@]}"; do
    i=$((i + 1))
    docker inspect "$n" >/dev/null 2>&1 && continue
    docker run -d --name "$n" --hostname "$n" --network "${NETWORK}" --ip "172.29.0.$((10 + i))" \
      --label fleet=hardlab --label "role=${n%-*}" \
      --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw --tmpfs /run --tmpfs /run/lock --tmpfs /tmp \
      --cap-add NET_ADMIN --cap-add SYS_ADMIN \
      --security-opt seccomp=unconfined --security-opt apparmor=unconfined "${IMAGE}" >/dev/null
  done
  for n in "${NODES[@]}"; do
    for _ in $(seq 1 30); do docker exec "$n" systemctl is-system-running 2>/dev/null | grep -qE "running|degraded" && break; sleep 1; done
    docker exec "$n" bash -c "
      id ansible >/dev/null 2>&1 || useradd -m -s /bin/bash ansible
      install -d -m700 -o ansible -g ansible /home/ansible/.ssh
      echo '${pub}' > /home/ansible/.ssh/authorized_keys
      chown ansible:ansible /home/ansible/.ssh/authorized_keys; chmod 600 /home/ansible/.ssh/authorized_keys
      echo 'ansible ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/ansible; chmod 440 /etc/sudoers.d/ansible
      systemctl start ssh 2>/dev/null || true"
  done
  echo "fleet up: ${NODES[*]}"
}
down() { for n in "${NODES[@]}"; do docker rm -f "$n" >/dev/null 2>&1 || true; done; docker network rm "${NETWORK}" >/dev/null 2>&1 || true; echo "fleet destroyed"; }
status() { docker ps -a --filter label=fleet=hardlab --format 'table {{.Names}}\t{{.Label "role"}}\t{{.Status}}'; }
case "${1:-}" in up) up ;; down) down ;; status) status ;; reset) down; up ;; *) die "usage: $0 up|down|status|reset" ;; esac

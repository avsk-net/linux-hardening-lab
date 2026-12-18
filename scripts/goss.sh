#!/usr/bin/env bash
# Run the Goss specs on every node: common controls + role-specific rules.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
scripts/get-goss.sh >/dev/null
fail=0
for n in web-01 app-01 gw-01; do
  role="${n%-*}"
  docker exec "$n" mkdir -p /var/tmp/goss
  docker cp .lab/goss "$n:/var/tmp/goss/goss" >/dev/null
  docker cp goss/common.yaml "$n:/var/tmp/goss/common.yaml" >/dev/null
  docker cp "goss/${role}.yaml" "$n:/var/tmp/goss/role.yaml" >/dev/null
  for spec in common role; do
    if out="$(docker exec "$n" /var/tmp/goss/goss -g "/var/tmp/goss/${spec}.yaml" validate --format documentation --no-color 2>&1)"; then
      echo "PASS ${n} ${spec}: $(tail -n 3 <<<"${out}" | grep -E '^Count' || true)"
    else
      echo "FAIL ${n} ${spec}"; grep -E 'Failed|Expected|expected|FAIL|not' <<<"${out}" | head -15; fail=1
    fi
  done
done
exit "${fail}"

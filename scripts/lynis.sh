#!/usr/bin/env bash
# Run a Lynis audit on every node and record the hardening index.
# Usage: scripts/lynis.sh <label> [min_score]     e.g. scripts/lynis.sh baseline
#   Writes results/<label>.tsv and prints a table. Exit 1 if any node scores below min_score.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
label="${1:?usage: lynis.sh <label> [min_score]}"; min="${2:-0}"
mkdir -p results; out="results/${label}.tsv"; : > "${out}"; fail=0
printf '%-8s %6s %9s %12s\n' node score warnings suggestions
for n in web-01 app-01 gw-01; do
  docker exec "$n" lynis audit system --quick --no-colors --quiet >/dev/null 2>&1 || true
  rep="$(docker exec "$n" cat /var/log/lynis-report.dat)"
  score="$(grep '^hardening_index=' <<<"${rep}" | cut -d= -f2)"
  warn="$(grep -c '^warning\[\]=' <<<"${rep}" || true)"
  sugg="$(grep -c '^suggestion\[\]=' <<<"${rep}" || true)"
  printf '%s\t%s\t%s\t%s\n' "$n" "${score}" "${warn}" "${sugg}" >> "${out}"
  printf '%-8s %6s %9s %12s\n' "$n" "${score}" "${warn}" "${sugg}"
  docker exec "$n" grep '^suggestion\[\]=' /var/log/lynis-report.dat | cut -d= -f2- | cut -d'|' -f1 | sort > "results/${label}-${n}.suggestions"
  (( score >= min )) || fail=1
done
(( fail == 0 )) || { echo "FAIL: at least one node scored below ${min}"; exit 1; }

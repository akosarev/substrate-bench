#!/usr/bin/env bash
# All counted runs of the needs-you test, one after another, in the order of results/plan.tsv.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); OUT=${OUT:-$HOME/needs-you-out}; mkdir -p "$OUT"
while IFS=$'\t' read -r id down ans <&3; do
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) run $id" >> "$OUT/batch.log"
  "$HERE/run.sh" "$id" "$down" "$ans" >> "$OUT/batch.log" 2>&1 </dev/null
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) end $id rc=$?" >> "$OUT/batch.log"
done 3< "$HERE/results/plan.tsv"

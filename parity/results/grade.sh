#!/usr/bin/env bash
# Grade every branch of test 6 with the held-out checks. Run on the PC after the last run.
# Usage: grade.sh <map.tsv>   lines: <run-id> <task t1..t4> <ref in the mirror>
# Prints: run-id task solved(1/0) failed-expectations
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MIRROR=${MIRROR:-$HOME/agent-sandbox.git}
while read -r id task ref; do
  [ -n "$id" ] || continue
  d=$(mktemp -d /tmp/grade-XXXXXX)
  if git clone -q --branch "$ref" --single-branch "$MIRROR" "$d/r" 2>/dev/null; then
    out=$(python3 "$HERE/../checks/check.py" "$task" "$d/r" 2>&1); rc=$?
    n=$(grep -c '^FAIL' <<<"$out")
    printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$task" "$((rc == 0))" "$n" "$(grep '^FAIL' <<<"$out" | head -3 | tr '\n\t' '; ')"
  else
    printf '%s\t%s\t0\t-\tno branch %s\n' "$id" "$task" "$ref"
  fi
  rm -rf "$d"
done < "${1:?map.tsv}"

#!/usr/bin/env bash
# PC side of the needs-you test (runs in WSL). One step per call, prints one JSON line.
# Usage: pc-step.sh queue <actor> <repo> <task-file> | suspend <actor> | resume <actor> | state <actor>
#        pc-step.sh wait <task-id> <limit-s> | result <task-id>
set -uo pipefail
export PATH="$HOME/.local/bin:$HOME/go/bin:$PATH"
PA=${PA:-$HOME/agents/agent-config/pc/pc-agent}; AS=${ATESPACE:-pilot}
state() { kubectl ate get actor "$1" -a "$AS" 2>/dev/null | awk 'NR==2{sub("ACTOR_STATE_","",$4); print $4}'; }
timed() {  # timed <name> <actor> <cmd...>: run, keep the last output line, read the state 2 s later
  local name=$1 a=$2; shift 2
  local t0 t1 rc=0 out; t0=$(date +%s.%N); out=$("$@" 2>&1) || rc=$?; t1=$(date +%s.%N)
  sleep 2
  jq -cn --arg step "$name" --argjson rc "$rc" --argjson t0 "$t0" --argjson t1 "$t1" --arg state "$(state "$a")" \
    --arg out "$(grep -v token-file <<<"$out" | tail -1 | tr -s ' ')" \
    '{step:$step,rc:$rc,t0:$t0,t1:$t1,ms:(($t1-$t0)*1000|round),state:$state,out:$out}'
}
case "${1:?step}" in
  queue)   "$PA" run --actor "$2" --model "${MODEL:-sonnet}" "$3" - < "$4" 2>&1 | grep '^queued' ;;
  suspend) timed suspend "$2" kubectl ate suspend actor "$2" -a "$AS" ;;  # the call pc-agent suspend makes, with its real exit code
  resume)  timed resume "$2" "$PA" resume "$2" ;;
  state)   jq -cn --arg state "$(state "$2")" --argjson t "$(date +%s.%N)" '{state:$state,t:$t}' ;;
  wait)    PC_AGENT_KEEP_AWAKE=${KEEP_AWAKE:-} "$PA" wait "$2" "${3:-3600}" >/dev/null 2>&1; echo "{\"wait_rc\":$?}" ;;
  result)  "$PA" result "$2" ;;
  *) echo "unknown step $1" >&2; exit 2 ;;
esac

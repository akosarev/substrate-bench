#!/usr/bin/env bash
# Test 6, actor arm: one run through pc-agent on a Substrate actor.
# Usage: run-actor.sh <task-file> <run-id> [plain|suspend|raw]
#   plain    normal flow: preamble, branch, pull request
#   suspend  same, but the actor is suspended SUSPEND_AFTER s after the task starts and resumed SUSPEND_FOR s later
#   raw      control: task text without the pull-request preamble; the agent only pushes its branch
set -uo pipefail
taskfile=${1:?task file}; id=${2:?run id}; mode=${3:-plain}
PA=${PA:-$HOME/agents/agent-config/pc/pc-agent}
ACTOR=${ACTOR:-w-90}
OUT=${OUT:-$HOME/parity-out}
MODEL=${MODEL:-sonnet}
REPO=akosarev/agent-sandbox
export PATH="$HOME/.local/bin:$HOME/go/bin:$PATH"
mkdir -p "$OUT"
task=$(cat "$taskfile"); flags=()
if [ "$mode" = raw ]; then
  flags+=(--raw)
  task="Do the task below in this repository. Commit your work on the current branch and push that branch. Do not open a pull request. End your reply with the branch name, or with BLOCKED: <reason> if you cannot finish.

Task:
$task"
fi
t0=$(date +%s.%N)
q=$(printf '%s' "$task" | "$PA" run --actor "$ACTOR" --model "$MODEL" "${flags[@]}" "$REPO" - 2> "$OUT/$id.err") || { echo "$id queue failed: $(cat "$OUT/$id.err")" >&2; exit 3; }
tid=$(awk '{print $2}' <<<"$q")
susp=null
if [ "$mode" = suspend ]; then
  # wait until the task is really running, then cut it
  for _ in $(seq 60); do [ "$("$PA" result "$tid" 2>/dev/null | jq -r '.state // empty')" = running ] && break; sleep 5; done
  sleep "${SUSPEND_AFTER:-45}"
  s0=$(date +%s.%N); "$PA" suspend "$ACTOR" >> "$OUT/$id.err" 2>&1; src=$?
  sleep "${SUSPEND_FOR:-30}"
  "$PA" resume "$ACTOR" >> "$OUT/$id.err" 2>&1; rrc=$?; s1=$(date +%s.%N)
  susp=$(jq -cn --argjson a "$src" --argjson b "$rrc" --argjson d "$(echo "$s1 - $s0" | bc)" '{suspend_rc:$a,resume_rc:$b,down_s:$d}')
fi
"$PA" wait "$tid" "${LIMIT:-3600}" > "$OUT/$id.wait.json" 2>> "$OUT/$id.err"; wrc=$?
t1=$(date +%s.%N)
"$PA" result "$tid" > "$OUT/$id.result.json" 2>> "$OUT/$id.err"
jq -c --arg id "$id" --arg arm "actor-$mode" --arg task "$(basename "$taskfile" .txt)" --argjson wrc "$wrc" \
  --argjson wall "$(echo "$t1 - $t0" | bc)" --argjson susp "$susp" \
  '{id:$id,arm:$arm,task:$task,task_id:.id,actor,state,attempts,exit,prs,cost_usd,model,session_id,wait_rc:$wrc,wall_s:$wall,
    inbox_s:(if .finished and .started then (.finished - .started) else null end),suspend:$susp,error:(.error // null),
    result_tail:((.result // "") | .[-300:])}' "$OUT/$id.result.json" > "$OUT/$id.run.json" 2>> "$OUT/$id.err" \
  || jq -cn --arg id "$id" --argjson wrc "$wrc" '{id:$id,arm:"actor",wait_rc:$wrc,error:"no result json"}' > "$OUT/$id.run.json"
cat "$OUT/$id.run.json"

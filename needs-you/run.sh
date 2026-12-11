#!/usr/bin/env bash
# Needs-you test, one run. Runs on the laptop (it has gh); every PC step goes over ssh to pc-step.sh.
# Usage: run.sh <run-id> <control|down-seconds> <seconds|minutes>
# Roles: the "owner" posts the ANSWER comment DOWN seconds after the actor went to sleep.
#        the "waker" (stand-in for an orchestrator) polls the pull request every 10 s and resumes
#        the actor when it sees an ANSWER comment. The two share no state except GitHub.
set -uo pipefail
id=${1:?run id}; down=${2:?control or seconds}; ans=${3:?seconds or minutes}
REPO=${REPO:-akosarev/agent-sandbox}; ACTOR=${ACTOR:-w-90}; OUT=${OUT:-$HOME/needs-you-out}
SETTLE=${SETTLE:-30}   # seconds between the question and the suspend, so the agent is inside its wait loop
mkdir -p "$OUT"; L="$OUT/$id.log"
pc() { ssh -o ServerAliveInterval=30 pc "wsl -e bash -lc '~/needs-you-run/pc-step.sh $*'" 2>>"$L" | tr -d '\000\r'; }
now() { python3 -c 'import time; print(f"{time.time():.3f}")'; }
log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*" >> "$L"; }
comment_at() {  # comment_at <pr> <prefix>: created_at of the first comment that starts with the prefix
  gh api "repos/$REPO/issues/$1/comments" --jq "[.[] | select(.body | startswith(\"$2\"))][0].created_at // empty" 2>>"$L"
}
t_queue=$(now)
q=$(pc queue "$ACTOR" "$REPO" '~/needs-you-run/task.txt'); tid=$(awk '{print $2}' <<<"$q")
[ -n "$tid" ] || { log "queue failed: $q"; echo "{\"id\":\"$id\",\"error\":\"queue failed\"}" | tee "$OUT/$id.run.json"; exit 3; }
log "queued $tid"
pr=""; q_at=""
for _ in $(seq 180); do
  [ -n "$pr" ] || pr=$(gh pr list -R "$REPO" --head "agent/$tid" --state open --json number --jq '.[0].number // empty' 2>>"$L")
  [ -z "$pr" ] || q_at=$(comment_at "$pr" "QUESTION:")
  [ -z "$q_at" ] || break
  sleep 5
done
[ -n "$q_at" ] || { log "no question in 15 min"; }
t_q_seen=$(now); log "pr $pr question at $q_at"
susp=null; res=null; waker_pid=""
if [ -n "$q_at" ]; then
  sleep "$SETTLE"
  if [ "$down" != control ]; then
    susp=$(pc suspend "$ACTOR"); log "suspend $susp"
    (  # the waker
      while :; do
        a=$(comment_at "$pr" "ANSWER:")
        if [ -n "$a" ]; then
          seen=$(now); st=$(pc state "$ACTOR"); r=$(pc resume "$ACTOR")
          jq -cn --argjson seen "$seen" --argjson before "$st" --argjson resume "$r" '{answer_seen:$seen,state_before:$before.state,resume:$resume}' > "$OUT/$id.wake.json"
          break
        fi
        sleep 10
      done
    ) & waker_pid=$!
    sleep "$down"
  fi
  t_answer=$(now)
  gh pr comment "$pr" -R "$REPO" --body "ANSWER: $ans" >>"$L" 2>&1; log "answer posted rc=$?"
  [ -z "$waker_pid" ] || { wait "$waker_pid"; res=$(cat "$OUT/$id.wake.json"); log "wake $res"; }
fi
w=$(pc wait "$tid" 3600); log "wait $w"
pc result "$tid" > "$OUT/$id.result.json"
a_at=$( [ -n "$pr" ] && comment_at "$pr" "ANSWER:" )
prj=$( [ -n "$pr" ] && gh pr view "$pr" -R "$REPO" --json number,isDraft,headRefOid,commits --jq '{number,isDraft,head:.headRefOid,commits:[.commits[]|{oid:.oid[0:8],at:.committedDate}]}' 2>>"$L" )
jq -c --arg id "$id" --arg down "$down" --arg ans "$ans" --arg q_at "$q_at" --arg a_at "${a_at:-}" \
  --argjson t_queue "$t_queue" --argjson t_q_seen "$t_q_seen" --argjson t_answer "${t_answer:-null}" \
  --argjson susp "$susp" --argjson wake "$res" --argjson pr "${prj:-null}" --argjson w "${w:-null}" \
  '{id:$id,down:$down,answer:$ans,task_id:.id,actor,state,attempts,exit,cost_usd,model,session_id,
    started,finished,question_at:$q_at,answer_at:$a_at,t_queue:$t_queue,t_question_seen:$t_q_seen,t_answer_posted:$t_answer,
    suspend:$susp,wake:$wake,pr:$pr,wait:$w,error:(.error // null),
    claude_exits:([(.log_tail // "") | scan("claude exit [0-9-]+ \\(attempt [0-9]+\\)")]),
    turns:((.log_tail // "") | capture("\"num_turns\":(?<n>[0-9]+)").n? // null),
    claude_ms:((.log_tail // "") | capture("\"duration_ms\":(?<n>[0-9]+)").n? // null),
    result_tail:((.result // "") | .[-500:])}' "$OUT/$id.result.json" > "$OUT/$id.run.json" 2>>"$L" \
  || echo "{\"id\":\"$id\",\"error\":\"no result json\"}" > "$OUT/$id.run.json"
cat "$OUT/$id.run.json"

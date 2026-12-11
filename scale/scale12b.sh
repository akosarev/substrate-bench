#!/usr/bin/env bash
# As run on the PC on 10 Dec 2026, unchanged except for this note. It drives my orchestrator's
# CLI (`$PA`: new, run, wait, resume), which is private, so it does not run as is: read it as the
# exact procedure behind the numbers in scale/results/.
# scale12b.sh: wake storm only. 12 suspended actors woken at the same moment on 4 workers x 3 slots.
# Measures per actor: resume call time, and time until the actor shows RUNNING on a worker.
# Restore order matters: suspend every test actor and confirm none is RUNNING before scaling down,
# because scaling a pool down under running actors crashes them.
set -uo pipefail
export PATH="$HOME/go/bin:$PATH"
PA="$HOME/agents/bin/pc-agent" AS=pilot NS=agent-workers POOL=claude-workers N="${N:-12}"
OUT="$HOME/metrics/scale12b-$(date -u +%Y%m%dT%H%M%SZ)"; mkdir -p "$OUT"; LOG="$OUT/log"
log() { echo "$(date -u +%H:%M:%S) $*" | tee -a "$LOG"; }
now() { date +%s.%N; }
actors=(); for i in $(seq -w 1 "$N"); do actors+=("w-s12b-$i"); done
state_of() { kubectl ate get actor "$1" -a "$AS" 2>/dev/null | awk 'NR==2{sub("ACTOR_STATE_","",$4); print $4}'; }
ready() { kubectl get workerpool "$POOL" -n "$NS" -o jsonpath='{.status.readyReplicas}' 2>/dev/null; }
scale() { kubectl patch workerpool "$POOL" -n "$NS" --type merge -p "{\"spec\":{\"replicas\":$1}}" >/dev/null; }
wait_ready() { local t0=$SECONDS; until [ "$(ready)" = "$1" ]; do [ $((SECONDS-t0)) -lt 600 ] || return 1; sleep 3; done; }

restore() {
  log "restore: suspend test actors, confirm none running, then pool back to 2"
  for _ in 1 2 3; do
    for a in "${actors[@]}"; do [ "$(state_of "$a")" = RUNNING ] && kubectl ate suspend actor "$a" -a "$AS" >/dev/null 2>&1; done
    left=0; for a in "${actors[@]}"; do [ "$(state_of "$a")" = RUNNING ] && left=$((left+1)); done
    [ "$left" -eq 0 ] && break; sleep 5
  done
  if [ "$left" -eq 0 ]; then scale 2; wait_ready 2 && log "pool back at 2"; else log "WARNING: $left test actors still RUNNING; pool left at 4"; fi
  for a in "${actors[@]}"; do log "final $a $(state_of "$a")"; done
}

[ "$(kubectl get workerpool "$POOL" -n "$NS" -o jsonpath='{.spec.replicas}')" = 2 ] || { echo "pool not at 2" >&2; exit 1; }
[ -z "$(kubectl ate get actors -a "$AS" 2>/dev/null | grep RUNNING)" ] || { echo "actors RUNNING; not starting" >&2; exit 1; }
trap restore EXIT
scale 4; wait_ready 4 || { log "pool did not reach 4"; exit 1; }; log "pool at 4"
for a in "${actors[@]}"; do PC_AGENT_MAX=99 "$PA" new "$a" >>"$LOG" 2>&1 || { log "new $a failed"; exit 1; }; done
for a in "${actors[@]}"; do log "pre $a $(state_of "$a")"; done
sleep 20
log "waking $N at once"
echo "actor,resume_s,running_s,rc" > "$OUT/b.csv"
pids=()
for a in "${actors[@]}"; do
  ( t0=$(now); PC_AGENT_WAKE_WAIT=600 "$PA" resume "$a" >>"$OUT/resume-$a.out" 2>&1; rc=$?; t1=$(now)
    until [ "$(state_of "$a")" = RUNNING ] || awk -v x="$t0" -v y="$(now)" 'BEGIN{exit !(y-x>300)}'; do sleep 0.5; done
    t2=$(now)
    echo "$a,$(awk -v x="$t0" -v y="$t1" 'BEGIN{printf "%.2f", y-x}'),$(awk -v x="$t0" -v y="$t2" 'BEGIN{printf "%.2f", y-x}'),$rc" >> "$OUT/b.csv" ) & pids+=($!)
done
wait "${pids[@]}"
running=0; for a in "${actors[@]}"; do [ "$(state_of "$a")" = RUNNING ] && running=$((running+1)); done
log "woken: $running/$N RUNNING"
exit 0

#!/usr/bin/env bash
# As run on the PC on 10 Dec 2026, unchanged except for this note. It drives my orchestrator's
# CLI (`$PA`: new, run, wait, resume), which is private, so it does not run as is: read it as the
# exact procedure behind the numbers in scale/results/.
# scale12.sh: can this PC run 12 Claude actors? Runs inside WSL on the PC.
#
#   Phase A: 12 real tasks submitted at once, one per actor, on 4 workers x 3 slots.
#   Phase B: wake storm. All 12 actors asleep, then woken at the same moment.
#
# Safety:
#   - refuses to start if the pool is not at its normal 2 replicas or another actor is RUNNING;
#   - aborts when Linux has less than MIN_AVAIL_MB available or spend passes CAP_USD;
#   - an EXIT trap always suspends the test actors and puts the pool back to 2 replicas.
# Output: ~/metrics/scale12-<UTC time>/ (host.csv, a.csv, b.csv, log).
set -uo pipefail

PA="${PA:-$HOME/agents/bin/pc-agent}"
AS="${PC_AGENT_ATESPACE:-pilot}"
NS=agent-workers POOL=claude-workers
N="${N:-12}" CAP_USD="${CAP_USD:-8}" MIN_AVAIL_MB="${MIN_AVAIL_MB:-2048}"
REPO="${REPO:-akosarev/agent-sandbox}"
TASKS="${TASKS:-$HOME/agents/agent-config/pc/bench/loadday-tasks.json}"
OUT="$HOME/metrics/scale12-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT"
LOG="$OUT/log"
log() { echo "$(date -u +%H:%M:%S) $*" | tee -a "$LOG"; }
now() { date +%s.%N; }

actors=(); for i in $(seq -w 1 "$N"); do actors+=("w-s12-$i"); done

state_of() { kubectl ate get actor "$1" -a "$AS" 2>/dev/null | awk 'NR==2{sub("ACTOR_STATE_","",$4); print $4}'; }
replicas_ready() { kubectl get workerpool "$POOL" -n "$NS" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo 0; }
scale() { kubectl patch workerpool "$POOL" -n "$NS" --type merge -p "{\"spec\":{\"replicas\":$1}}" >/dev/null; }
wait_ready() {
  local want="$1" t0=$SECONDS
  until [ "$(replicas_ready)" = "$want" ]; do
    [ $((SECONDS - t0)) -lt 600 ] || { log "pool did not reach $want ready in 600 s"; return 1; }
    sleep 5
  done
  log "pool: $want workers ready after $((SECONDS - t0)) s"
}

SAMPLER=""
sampler() {
  echo "t,avail_mb,used_mb,load1,running_actors" > "$OUT/host.csv"
  while :; do
    read -r _ _ used _ _ _ avail < <(free -m | awk '/^Mem:/')
    run=$(kubectl ate get actors -a "$AS" 2>/dev/null | grep -c RUNNING || true)
    echo "$(date +%s),$avail,$used,$(cut -d' ' -f1 /proc/loadavg),$run" >> "$OUT/host.csv"
    sleep 5
  done
}

ABORTED=""
restore() {
  local rc=$?
  log "restore: suspending test actors and putting the pool back to 2 (exit $rc${ABORTED:+, aborted: $ABORTED})"
  jobs -p | xargs -r kill 2>/dev/null
  for a in "${actors[@]}"; do
    [ "$(state_of "$a")" = RUNNING ] && kubectl ate suspend actor "$a" -a "$AS" >/dev/null 2>&1 && log "suspended $a"
  done
  scale 2; wait_ready 2 || log "WARNING: pool not back at 2 ready; check by hand"
  [ -n "$SAMPLER" ] && kill "$SAMPLER" 2>/dev/null
  log "done; results in $OUT"
}

check_limits() {
  local avail spent
  avail=$(free -m | awk '/^Mem:/{print $7}')
  [ "$avail" -ge "$MIN_AVAIL_MB" ] || { ABORTED="available memory ${avail} MB"; return 1; }
  spent=$(cat "$OUT"/A-*.json 2>/dev/null | jq -s '[.[].cost_usd // 0] | add // 0')
  awk -v s="$spent" -v c="$CAP_USD" 'BEGIN{exit !(s <= c)}' || { ABORTED="spend \$$spent over cap \$$CAP_USD"; return 1; }
}

# ---------- preflight
[ "$(kubectl get workerpool "$POOL" -n "$NS" -o jsonpath='{.spec.replicas}')" = 2 ] \
  || { echo "pool is not at 2 replicas; someone else is using it" >&2; exit 1; }
busy=$(kubectl ate get actors -a "$AS" 2>/dev/null | awk '/RUNNING/{print $1}' | grep -v '^w-s12-' || true)
[ -z "$busy" ] || { echo "other actors are RUNNING: $busy; not starting" >&2; exit 1; }
[ -f "$TASKS" ] || { echo "no task bank at $TASKS" >&2; exit 1; }

trap restore EXIT
trap 'ABORTED="signal"; exit 130' INT TERM
sampler & SAMPLER=$!
log "start: N=$N cap=\$$CAP_USD min_avail=${MIN_AVAIL_MB}MB repo=$REPO template=$(cat "$HOME/agents/state/current-template" 2>/dev/null)"

scale 4; wait_ready 4 || exit 1

for a in "${actors[@]}"; do
  [ -f "$HOME/agents/state/$a.token" ] && continue
  t0=$(now); PC_AGENT_MAX=99 "$PA" new "$a" >>"$LOG" 2>&1 || { log "new $a failed"; exit 1; }
  log "created $a in $(awk -v a="$t0" -v b="$(now)" 'BEGIN{printf "%.1f", b-a}') s"
done

# ---------- phase A: 12 tasks at once
log "phase A: submitting $N tasks"
echo "actor,id,submit_t,done_t,secs,state,cost_usd" > "$OUT/a.csv"
mapfile -t texts < <(jq -r '.[] | select(.engine=="claude") | .text' "$TASKS" | sed 's#load/#scale12/#g' | head -n "$N")
[ "${#texts[@]}" -eq "$N" ] || { log "task bank has only ${#texts[@]} claude tasks"; exit 1; }
declare -A sub
for i in "${!actors[@]}"; do
  a="${actors[$i]}"
  line=$(PC_AGENT_ROUTE=off "$PA" run --actor "$a" --model sonnet "$REPO" "${texts[$i]}" 2>>"$LOG") || { log "run on $a failed"; exit 1; }
  id=$(awk '{print $2}' <<<"$line"); sub[$id]=$(date +%s); echo "$a $id" >> "$OUT/ids"
  log "$line"
done
for id in "${!sub[@]}"; do
  ( "$PA" wait "$id" 2400 > "$OUT/A-$id.json" 2>>"$LOG"; echo "$id $(date +%s)" >> "$OUT/finished" ) &
done
while [ "$(wc -l < "$OUT/finished" 2>/dev/null || echo 0)" -lt "$N" ]; do
  check_limits || { log "ABORT: $ABORTED"; exit 2; }
  sleep 10
done
while read -r a id; do
  d=$(awk -v i="$id" '$1==i{print $2}' "$OUT/finished")
  jq -r --arg a "$a" --arg s "${sub[$id]}" --arg d "$d" \
    '[$a, .id, $s, $d, (($d|tonumber)-($s|tonumber)), .state, (.cost_usd // 0)] | @csv' "$OUT/A-$id.json" >> "$OUT/a.csv"
done < "$OUT/ids"
log "phase A done: $(awk -F, 'NR>1 && $6=="\"done\""' "$OUT/a.csv" | wc -l)/$N done"

# ---------- phase B: wake storm
for a in "${actors[@]}"; do [ "$(state_of "$a")" = RUNNING ] && kubectl ate suspend actor "$a" -a "$AS" >/dev/null; done
sleep 20
log "phase B: waking $N actors at once"
echo "actor,secs,rc" > "$OUT/b.csv"
bpids=()
for a in "${actors[@]}"; do
  ( t0=$(now); PC_AGENT_WAKE_WAIT=600 "$PA" resume "$a" >/dev/null 2>&1; rc=$?
    echo "$a,$(awk -v x="$t0" -v y="$(now)" 'BEGIN{printf "%.2f", y-x}'),$rc" >> "$OUT/b.csv" ) & bpids+=($!)
done
wait "${bpids[@]}"
log "phase B done: $(awk -F, 'NR>1 && $3==0' "$OUT/b.csv" | wc -l)/$N woke"
exit 0

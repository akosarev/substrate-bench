#!/usr/bin/env bash
# bench.sh — measurement harness for "Claude Code on Agent Substrate"
# Every result is appended to $OUT/results.csv:
#   ts_iso,test,run,metric,value,unit,notes
# Works on macOS and Linux. Needs: bash, kubectl, kubectl-ate, python3.
#
# Config (override with env vars):
#   ATESPACE   atespace that holds the bench actors      (default: bench)
#   TEMPLATE   actor template that runs Claude Code       (default: claude-bench)
#   PREFIX     name prefix for actors this script creates (default: bench)
#   OUT        output directory                           (default: ./bench-out)
#   SUBSTRATE_DIR  local clone of agent-substrate, for the commit id (optional)
#   TIMEOUT    seconds to wait for a state change         (default: 600)
set -uo pipefail

ATESPACE="${ATESPACE:-bench}"
TEMPLATE="${TEMPLATE:-claude-bench}"
PREFIX="${PREFIX:-bench}"
OUT="${OUT:-./bench-out}"
TIMEOUT="${TIMEOUT:-600}"
# Egress policy attached to every actor this script creates (as pc-agent does). Empty = none.
EGRESS_POLICY="${EGRESS_POLICY-$HOME/agents/agent-config/pc/egress-policy.yaml}"
export PATH="$HOME/go/bin:$PATH"   # kubectl-ate lives in ~/go/bin on the PC
CSV="$OUT/results.csv"
mkdir -p "$OUT"
[ -f "$CSV" ] || echo "ts_iso,test,run,metric,value,unit,notes" > "$CSV"

now_ms() { python3 -c 'import time; print(int(time.time()*1000))'; }
iso()    { date -u +%Y-%m-%dT%H:%M:%SZ; }
log()    { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >&2; }

record() { # test run metric value unit [notes]
  local notes="${6:-}"; notes="${notes//,/;}"
  echo "$(iso),$1,$2,$3,$4,$5,$notes" >> "$CSV"
  log "$1 #$2 $3 = $4 $5 ${notes:+($notes)}"
}

# Current state of an actor, e.g. ACTOR_STATE_RUNNING. Empty if not found.
actor_state() {
  kubectl ate get actor "$1" -a "$ATESPACE" -o json 2>/dev/null \
    | grep -o 'ACTOR_STATE_[A-Z_]*' | head -n1
}

# Wait until actor reaches state; echo elapsed ms, or -1 on timeout/crash.
wait_state() { # actor state start_ms
  local a="$1" want="$2" t0="$3" s deadline=$(( $(date +%s) + TIMEOUT ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    s="$(actor_state "$a")"
    if [ "$s" = "$want" ]; then echo $(( $(now_ms) - t0 )); return 0; fi
    case "$s" in ACTOR_STATE_CRASHED|ACTOR_STATE_ERROR|ACTOR_STATE_FAILED) echo -1; return 1 ;; esac
    sleep 0.25
  done
  echo -1; return 1
}

api_ready() { kubectl get --raw=/readyz >/dev/null 2>&1; }
# Substrate answers and a worker of the template's pool is ACTIVE (the Kubernetes API comes up first).
substrate_ready() { kubectl ate get workers 2>/dev/null | grep -q "${READY_POOL:-claude-workers}.*WORKER_STATE_ACTIVE"; }

boot_epoch_ms() {
  if [ "$(uname)" = "Darwin" ]; then
    sysctl -n kern.boottime | python3 -c 'import re,sys; s=sys.stdin.read(); print(int(re.search(r"sec = (\d+)",s).group(1))*1000)'
  else
    python3 -c 'import time; print(int((time.time()-float(open("/proc/uptime").read().split()[0]))*1000))'
  fi
}

host_mem_used_mb() {
  if [ "$(uname)" = "Darwin" ]; then
    vm_stat | python3 -c '
import re,sys
t=sys.stdin.read(); ps=int(re.search(r"page size of (\d+)",t).group(1))
g=lambda k:int(re.search(k+r":\s+(\d+)",t).group(1))
print(int((g("Pages active")+g("Pages wired down")+g("Pages occupied by compressor"))*ps/1048576))'
  else
    free -m | awk '/^Mem:/{print $3}'
  fi
}

# Substrate creates actors SUSPENDED: create, attach the egress policy, then resume.
new_actor() { # name -> create + egress policy + resume (does not wait)
  local a="$1"
  kubectl ate create actor "$a" --template="$TEMPLATE" -a "$ATESPACE" >/dev/null || return 1
  if [ -n "$EGRESS_POLICY" ]; then
    kubectl ate create egress-policy "$a" -a "$ATESPACE" -f "$EGRESS_POLICY" >/dev/null || return 1
  fi
  kubectl ate resume actor "$a" -a "$ATESPACE" >/dev/null || return 1
}

ensure_actor() { # name -> creates and waits RUNNING if missing
  local a="$1"
  if [ -z "$(actor_state "$a")" ]; then
    local t0; t0=$(now_ms)
    new_actor "$a" || return 1
    wait_state "$a" ACTOR_STATE_RUNNING "$t0" >/dev/null
  elif [ "$(actor_state "$a")" = "ACTOR_STATE_SUSPENDED" ]; then
    kubectl ate resume actor "$a" -a "$ATESPACE" >/dev/null
    wait_state "$a" ACTOR_STATE_RUNNING "$(now_ms)" >/dev/null
  fi
}

next_run() { # test -> next run number for that test
  awk -F, -v t="$1" '$2==t{n=$3} END{print (n?n:0)+1}' "$CSV"
}

# ---------- test 0: rig passport ----------
cmd_passport() {
  local f="$OUT/passport.txt"
  {
    echo "date: $(iso)"; echo "os: $(uname -srm)"
    if [ "$(uname)" = "Darwin" ]; then
      echo "cpu: $(sysctl -n machdep.cpu.brand_string) ($(sysctl -n hw.ncpu) cores)"
      echo "ram_gb: $(( $(sysctl -n hw.memsize) / 1073741824 ))"
    else
      echo "cpu: $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | xargs) ($(nproc) cores)"
      echo "ram_gb: $(free -g | awk '/^Mem:/{print $2}')"
    fi
    echo "disk_free: $(df -h / | awk 'NR==2{print $4}')"
    echo "docker: $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo n/a)"
    echo "kind: $(kind version 2>/dev/null || echo n/a)"
    echo "kubernetes: $(kubectl version -o json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["serverVersion"]["gitVersion"])' 2>/dev/null || echo n/a)"
    echo "kubectl-ate: $(kubectl ate --version 2>/dev/null || echo n/a)"
    [ -n "${SUBSTRATE_DIR:-}" ] && echo "substrate_commit: $(git -C "$SUBSTRATE_DIR" rev-parse --short HEAD 2>/dev/null)"
    echo "claude_code: $(claude --version 2>/dev/null || echo n/a)"
    echo "workers:"; kubectl ate get workers 2>/dev/null | sed 's/^/  /'
  } | tee "$f"
  log "passport written to $f"
}

# ---------- tests 1 + 5: after boot (run from a login/boot hook) ----------
# Records: boot -> API ready, boot -> fresh actor RUNNING (test 1),
# and for actors listed in $OUT/survivors.txt whether each came back (test 5).
cmd_after_boot() {
  local boot run1 run5 t s a
  boot=$(boot_epoch_ms); run1=$(next_run coldstart); run5=$(next_run reboot)
  log "boot at $boot; waiting for the Kubernetes API"
  local deadline=$(( $(date +%s) + TIMEOUT ))
  until api_ready; do [ "$(date +%s)" -gt "$deadline" ] && { record coldstart "$run1" api_ready -1 ms "timeout"; return 1; }; sleep 1; done
  record coldstart "$run1" boot_to_api $(( $(now_ms) - boot )) ms
  until substrate_ready; do [ "$(date +%s)" -gt "$deadline" ] && { record coldstart "$run1" substrate_ready -1 ms "timeout"; return 1; }; sleep 1; done
  record coldstart "$run1" boot_to_substrate $(( $(now_ms) - boot )) ms
  a="$PREFIX-cold-$run1"
  # create can still be refused for a few seconds after the first worker shows ACTIVE: retry it,
  # and start over cleanly when a half-made actor is left behind
  until new_actor "$a" >/dev/null 2>"$OUT/cold-$run1.err"; do
    [ "$(date +%s)" -gt "$deadline" ] && { record coldstart "$run1" boot_to_first_actor -1 ms "create failed: $(tail -1 "$OUT/cold-$run1.err" | tr ',' ';')"; return 1; }
    [ "$(actor_state "$a")" = ACTOR_STATE_RUNNING ] && break
    [ -n "$(actor_state "$a")" ] && kubectl ate delete actor "$a" -a "$ATESPACE" >/dev/null 2>&1
    sleep 2
  done
  t=$(wait_state "$a" ACTOR_STATE_RUNNING "$boot")
  record coldstart "$run1" boot_to_first_actor "$t" ms "fresh actor $a"
  kubectl ate delete actor "$a" -a "$ATESPACE" >/dev/null 2>&1
  if [ -f "$OUT/survivors.txt" ]; then
    local ok=0 total=0
    while read -r a; do
      [ -z "$a" ] && continue; total=$((total+1))
      s="$(actor_state "$a")"
      case "$s" in
        ACTOR_STATE_RUNNING|ACTOR_STATE_SUSPENDED|ACTOR_STATE_RESUMING) ok=$((ok+1)) ;;
      esac
      record reboot "$run5" actor_state_after_boot 0 - "$a=$s"
    done < "$OUT/survivors.txt"
    record reboot "$run5" actors_recovered "$ok/$total" count
  fi
}

# Names of the actors in `kubectl ate get actors -o json` (stdin), one per line. Only each actor's
# own name: nested names (template, worker, ...) are not read. Accepts a bare list, or an object
# with the list under "items"/"actors"; an actor's name is metadata.name or name.
actor_names() {
  python3 -c '
import json,sys
d=json.load(sys.stdin)
if isinstance(d,dict):
    for k in ("items","actors"):
        if isinstance(d.get(k),list): d=d[k]; break
    else: d=[d]
names=set()
for it in d:
    if not isinstance(it,dict): continue
    n=(it.get("metadata") or {}).get("name") or it.get("name")
    if isinstance(n,str) and n: names.add(n)
print("\n".join(sorted(names)))'
}

# Mark actors that should survive the next reboot (test 5).
cmd_mark_survivors() {
  local json
  json="$(kubectl ate get actors -a "$ATESPACE" -o json)" || { log "kubectl ate get actors failed"; return 1; }
  printf '%s' "$json" | actor_names > "$OUT/survivors.txt" || { log "could not parse actors JSON"; return 1; }
  log "survivors: $(tr '\n' ' ' < "$OUT/survivors.txt") (check this list; edit $OUT/survivors.txt if it caught wrong names)"
}

# ---------- test 2: suspend -> resume ----------
cmd_suspend_resume() {
  local n="${1:-10}" a="$PREFIX-sr" i t0 ts tr
  ensure_actor "$a" || { log "could not start $a"; return 1; }
  for i in $(seq 1 "$n"); do
    t0=$(now_ms); kubectl ate suspend actor "$a" -a "$ATESPACE" >/dev/null
    ts=$(wait_state "$a" ACTOR_STATE_SUSPENDED "$t0")
    record suspend_resume "$i" suspend "$ts" ms async
    sleep 2
    t0=$(now_ms); kubectl ate resume actor "$a" -a "$ATESPACE" >/dev/null
    tr=$(wait_state "$a" ACTOR_STATE_RUNNING "$t0")
    record suspend_resume "$i" resume "$tr" ms
    sleep 2
  done
  # one synchronous suspend for comparison (snapshot reaches storage)
  t0=$(now_ms); kubectl ate suspend actor "$a" -a "$ATESPACE" --mode=sync >/dev/null
  record suspend_resume sync suspend_sync $(( $(now_ms) - t0 )) ms "snapshot uploaded"
}

# ---------- test 3: kill the worker pod under a running actor ----------
# Usage: ACTOR=w-90 bench.sh kill-worker [namespace]   (default agent-workers)
# The actor must be a pc-agent actor, so pc-agent-heal.timer brings it back. Records the time from
# the pod kill to CRASHED (detection) and to healed: a new "<actor> recovered" line in heal.log
# ($HEAL_LOG, default ~/agents/state/heal.log), i.e. reverted, resumed, claimed and suspended.
# Refuses when another actor shares the worker: it would crash too, and heal only knows pc-agent's.
# BENCH_NO_PROMPT=1 skips the "start a task now" pause.
worker_pod_of() { kubectl ate get actor "$1" -a "$ATESPACE" 2>/dev/null | awk 'NR==2{sub(".*/","",$5); print $5}'; }
cmd_kill_worker() {
  local ns="${1:-agent-workers}" a="${ACTOR:-$PREFIX-sr}" run t0 tc th pod others s
  ensure_actor "$a"; run=$(next_run kill_worker)
  pod=$(worker_pod_of "$a"); [ -n "$pod" ] && [ "$pod" != "<none>" ] || { log "$a has no worker pod"; return 1; }
  others=$(kubectl ate get actor -A 2>/dev/null | awk -v p="$pod" -v a="$a" 'NR>1 && $4=="ACTOR_STATE_RUNNING" && $5 ~ ("/" p "$") && $2!=a{print $1"/"$2}')
  [ -z "$others" ] || { log "refusing: $pod also hosts $others"; return 1; }
  if [ -z "${BENCH_NO_PROMPT:-}" ]; then log "start a real task in $a now if you want to check completion; press Enter to kill $pod"; read -r _; fi
  local hl="${HEAL_LOG:-$HOME/agents/state/heal.log}" n0
  n0=$(grep -c " $a recovered" "$hl" 2>/dev/null || true); n0=${n0:-0}
  t0=$(now_ms); kubectl delete pod "$pod" -n "$ns" --wait=false >/dev/null
  tc=$(wait_any "$a" "$t0" ACTOR_STATE_CRASHED)
  th=-1; [ "$tc" != "-1" ] && th=$(wait_log "$hl" " $a recovered" "$n0" "$t0")
  s=$(actor_state "$a")
  record kill_worker "$run" crash_seen "$tc" ms "pod=$pod"
  record kill_worker "$run" healed "$th" ms "state after: $s"
  log "when the task ends, record it: bench.sh note kill_worker $run task_finished yes|no"
}
# ---------- test 3b: kill the worker mid-task; the task must still finish ----------
# Usage: ACTOR=w-91 bench.sh kill-task [namespace] [kill_after_s]   (defaults agent-workers, 240)
# Needs pc-agent with requeue (heal queues a lost task again) and an actor whose inbox pushes
# checkpoints (refs/agent-wip/<task>). Queues a real task with pc-agent ($BENCH_REPO, default
# akosarev/agent-sandbox; $BENCH_TASK replaces the default slow six-step task), kills the actor's
# worker pod kill_after_s seconds after queueing, lets pc-agent-heal bring the actor back and
# queue the task again, and waits for the result ($BENCH_WAIT, 3600 s). Records:
#   healed         ms from the kill to the "<actor> recovered" line in heal.log
#   task_finished  1 when the task ended done with a pull request, else 0
#   work_lost      seconds of agent work redone: kill time minus the checkpoint it resumed from
#                  (-1: it did not resume from a checkpoint; the note says from what)
#   total          seconds from queueing to the result
PC_AGENT="${PC_AGENT:-$HOME/agents/bin/pc-agent}"
default_kill_task() { # run -> task text: six slow steps with a commit each, so a kill lands mid-work
  cat <<TASK
Bench task (worker-kill test, run $1). Work in six steps. In step N (N = 1..6): append the line
"step N done" to bench/kill-task-$1/progress.md, commit it with the message "kill-task $1: step N",
then run \`sleep 45\` in the shell before the next step; do not skip or shorten the sleeps. After
step 6 push the branch and open the pull request.
TASK
}
# kill_task_outcome <kill_epoch> <result json> -> "finished lost_s attempt kind" (lost -1 if unknown)
kill_task_outcome() {
  python3 -c '
import json, sys
k = float(sys.argv[1]); r = json.load(open(sys.argv[2]))
fin = 1 if r.get("state") == "done" and r.get("prs") else 0
rf = r.get("resumed_from") or {}
lost = round(k - rf["at"]) if rf.get("kind") == "checkpoint" and rf.get("at") else -1
print(fin, lost, r.get("attempt") or 1, rf.get("kind") or "none")' "$1" "$2"
}
cmd_kill_task() {
  local ns="${1:-agent-workers}" after="${2:-240}" a="${ACTOR:-$PREFIX-sr}" repo="${BENCH_REPO:-akosarev/agent-sandbox}"
  local run out id t0 tk pod others n0 th hl="${HEAL_LOG:-$HOME/agents/state/heal.log}" res fin lost att kind
  run=$(next_run kill_task)
  out=$(printf '%s\n' "${BENCH_TASK:-$(default_kill_task "$run")}" | "$PC_AGENT" run --actor "$a" --model sonnet "$repo" - 2>&1) \
    || { log "queue failed: $out"; return 1; }
  id=$(sed -n 's/^queued \([^ ]*\) on .*/\1/p' <<<"$out"); [ -n "$id" ] || { log "no task id in: $out"; return 1; }
  t0=$(date +%s); log "queued $id on $a; killing its worker in ${after}s"
  while [ $(( $(date +%s) - t0 )) -lt "$after" ]; do sleep 5; done
  pod=$(worker_pod_of "$a"); [ -n "$pod" ] && [ "$pod" != "<none>" ] || { log "$a has no worker pod (state $(actor_state "$a"))"; return 1; }
  others=$(kubectl ate get actor -A 2>/dev/null | awk -v p="$pod" -v a="$a" 'NR>1 && $4=="ACTOR_STATE_RUNNING" && $5 ~ ("/" p "$") && $2!=a{print $1"/"$2}')
  [ -z "$others" ] || { log "refusing: $pod also hosts $others"; return 1; }
  n0=$(grep -c " $a recovered" "$hl" 2>/dev/null || true); n0=${n0:-0}
  tk=$(date +%s); kubectl delete pod "$pod" -n "$ns" --wait=false >/dev/null
  th=$(wait_log "$hl" " $a recovered" "$n0" "$((tk * 1000))")
  record kill_task "$run" healed "$th" ms "pod=$pod; task=$id; kill at +$((tk - t0))s"
  "$PC_AGENT" wait "$id" "${BENCH_WAIT:-3600}" >/dev/null 2>&1 || true
  res="$OUT/kill-task-$run.json"; "$PC_AGENT" result "$id" > "$res" 2>/dev/null || true
  read -r fin lost att kind < <(kill_task_outcome "$tk" "$res" 2>/dev/null || echo "0 -1 ? unreadable")
  record kill_task "$run" task_finished "$fin" bool "attempt=$att; state=$(jq -r '.state // "?"' "$res" 2>/dev/null)"
  record kill_task "$run" work_lost "$lost" s "resumed from: $kind; checkpoints=$(jq -r '.checkpoints // "?"' "$res" 2>/dev/null)"
  record kill_task "$run" total $(( $(date +%s) - t0 )) s "cost_usd=$(jq -r '.cost_usd // "?"' "$res" 2>/dev/null)"
}
# wait_log file pattern count_before start_ms -> elapsed ms once the file has more matching lines
wait_log() {
  local f="$1" pat="$2" n0="$3" t0="$4" n deadline=$(( $(date +%s) + TIMEOUT ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    n=$(grep -c "$pat" "$f" 2>/dev/null || true)
    [ "${n:-0}" -gt "$n0" ] && { echo $(( $(now_ms) - t0 )); return 0; }
    sleep 0.25
  done
  echo -1; return 1
}
# wait_any actor start_ms state... -> elapsed ms when the actor is in any of the states, or -1
wait_any() {
  local a="$1" t0="$2" s w deadline=$(( $(date +%s) + TIMEOUT )); shift 2
  while [ "$(date +%s)" -lt "$deadline" ]; do
    s="$(actor_state "$a")"
    for w in "$@"; do [ "$s" = "$w" ] && { echo $(( $(now_ms) - t0 )); return 0; }; done
    sleep 0.25
  done
  echo -1; return 1
}

# ---------- test 4: network off ----------
cmd_netcut() {
  local secs="${1:-120}" a="${ACTOR:-$PREFIX-sr}" run t0
  ensure_actor "$a"; run=$(next_run netcut)
  log "give $a a task, then CUT THE NETWORK now (Wi-Fi off / cable out). Press Enter when cut."; read -r _
  t0=$(now_ms); log "waiting $secs s"; sleep "$secs"
  log "RESTORE THE NETWORK now. Press Enter when restored."; read -r _
  record netcut "$run" outage $(( $(now_ms) - t0 )) ms "state after: $(actor_state "$a")"
  log "watch the agent; then record: bench.sh note netcut $run continued_alone yes|no"
}

# ---------- test 6: quality parity, local arm ----------
# tasks.tsv columns: id<TAB>repo_url<TAB>prompt<TAB>check_command
# Local arm runs Claude Code headless in a fresh clone. Run the actor arm through your own
# orchestrator with the same prompts, then add its results with `bench.sh note parity_actor <id> ...`.
cmd_parity_local() {
  local tasks="${1:-tasks.tsv}" id repo prompt check dir t0 dur json solved
  [ -f "$tasks" ] || { log "missing $tasks"; return 1; }
  while IFS=$'\t' read -r id repo prompt check; do
    [ -z "$id" ] || [ "${id:0:1}" = "#" ] && continue
    dir="$OUT/work/local-$id"; rm -rf "$dir"; git clone -q "$repo" "$dir" || continue
    t0=$(now_ms)
    json=$( (cd "$dir" && claude -p "$prompt" --output-format json --dangerously-skip-permissions) 2>/dev/null )
    dur=$(( $(now_ms) - t0 ))
    echo "$json" > "$OUT/work/local-$id.json"
    if (cd "$dir" && bash -c "$check") >/dev/null 2>&1; then solved=1; else solved=0; fi
    record parity_local "$id" duration "$dur" ms
    record parity_local "$id" solved "$solved" bool "check: $check"
    echo "$json" | python3 -c '
import json,sys
try: d=json.load(sys.stdin)
except Exception: sys.exit()
u=d.get("usage",{}) or {}
print(d.get("num_turns",""), u.get("input_tokens",""), u.get("output_tokens",""), d.get("total_cost_usd",""))' \
      | { read -r turns tin tout cost; record parity_local "$id" turns "${turns:-}" count; record parity_local "$id" tokens_in "${tin:-}" tokens; record parity_local "$id" tokens_out "${tout:-}" tokens; record parity_local "$id" cost "${cost:-}" usd; }
  done < "$tasks"
}

# ---------- test 7: capacity ----------
# Starts actors one by one until resume latency triples or one crashes.
cmd_capacity() {
  local max="${1:-30}" i a t0 t base="" mem err
  for i in $(seq 1 "$max"); do
    a="$PREFIX-cap-$i"
    t0=$(now_ms)
    # A failed create/resume means it will never reach RUNNING: record it now, do not wait TIMEOUT.
    if ! err=$(new_actor "$a" 2>&1); then
      record capacity "$i" start_latency -1 ms "resume failed: ${err//$'\n'/ }"
      log "actor $i: create/resume failed; stopping"; break
    fi
    t=$(wait_state "$a" ACTOR_STATE_RUNNING "$t0")
    mem=$(host_mem_used_mb)
    record capacity "$i" start_latency "$t" ms "host_mem_used_mb=$mem"
    kubectl ate top workers 2>/dev/null > "$OUT/top-$i.txt"
    [ "$t" = "-1" ] && { log "actor $i failed to start; stopping"; break; }
    [ -z "$base" ] && base="$t"
    if [ "$t" -gt $(( base * 3 )) ]; then log "latency tripled at $i actors; stopping"; break; fi
  done
  log "clean up with: bench.sh cleanup"
}

cmd_cleanup() {
  kubectl ate get actors -a "$ATESPACE" -o json | grep -o "\"$PREFIX-[a-z0-9-]*\"" | tr -d '"' | sort -u \
    | while read -r a; do kubectl ate delete actor "$a" -a "$ATESPACE" >/dev/null && log "deleted $a"; done
}

# ---------- manual results ----------
cmd_note() { record "$1" "$2" "$3" "$4" "${5:--}" "${6:-}"; }

# ---------- summary ----------
cmd_summary() {
  python3 - "$CSV" <<'PY'
import csv, sys, statistics as st
from collections import defaultdict
vals=defaultdict(list); other=defaultdict(list)
for r in csv.DictReader(open(sys.argv[1])):
    k=(r["test"], r["metric"], r["unit"])
    try:
        v=float(r["value"])
        if v>=0: vals[k].append(v)
        else: other[k].append("timeout/crash")
    except ValueError: other[k].append(r["value"])
print(f"| Test | Metric | n | Median | Worst | Unit | Other |\n|---|---|---|---|---|---|---|")
for k in sorted(set(vals)|set(other)):
    v=vals.get(k,[]); o=other.get(k,[])
    med=f"{st.median(v):.0f}" if v else ""; worst=f"{max(v):.0f}" if v else ""
    print(f"| {k[0]} | {k[1]} | {len(v)+len(o)} | {med} | {worst} | {k[2]} | {', '.join(o)} |")
PY
}

usage() {
  sed -n '2,15p' "$0"
  cat <<'EOF'
Commands:
  passport                      test 0: rig passport -> $OUT/passport.txt
  mark-survivors                before a reboot: list actors that must come back (test 5)
  after-boot                    run at login after each reboot: tests 1 and 5
  suspend-resume [N]            test 2 (default 10 cycles)
  kill-worker [ns]              test 3 (ACTOR=<pc-agent actor>; heal brings it back)
  kill-task [ns] [after_s]      test 3b: kill the worker mid-task, record whether the task finishes
  netcut [seconds]              test 4 (default 120)
  parity-local [tasks.tsv]      test 6, local Claude Code arm
  capacity [max]                test 7
  note <test> <run> <metric> <value> [unit] [notes]   add a manual result
  summary                       markdown table: median and worst per metric
  cleanup                       delete actors this script created
EOF
}

main() {
case "${1:-}" in
  passport) cmd_passport ;;
  mark-survivors) cmd_mark_survivors ;;
  after-boot) cmd_after_boot ;;
  suspend-resume) shift; cmd_suspend_resume "$@" ;;
  kill-worker) shift; cmd_kill_worker "$@" ;;
  kill-task) shift; cmd_kill_task "$@" ;;
  netcut) shift; cmd_netcut "$@" ;;
  parity-local) shift; cmd_parity_local "$@" ;;
  capacity) shift; cmd_capacity "$@" ;;
  note) shift; cmd_note "$@" ;;
  summary) cmd_summary ;;
  cleanup) cmd_cleanup ;;
  *) usage ;;
esac
}

# Run only when executed, so tests can source this file.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi

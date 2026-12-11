#!/usr/bin/env bash
# Tests for bench.sh with a fake `kubectl` on PATH. Run: bash tests/test_bench.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
fail=0
ok()   { echo "ok   - $1"; }
nok()  { echo "FAIL - $1"; fail=1; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else nok "$1 (want '$2', got '$3')"; fi; }

cat > "$T/bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
# fake kubectl: behaviour via FAKE_* env vars
args="$*"
case "$args" in
  *"ate get actors"*) cat "$FAKE_ACTORS_JSON" ;;
  *"ate get actor "*) echo "{\"state\": \"${FAKE_STATE:-ACTOR_STATE_SUSPENDED}\"}" ;;
  *"ate resume"*) [ -n "${FAKE_RESUME_FAIL:-}" ] && { echo "boom: resume denied" >&2; exit 1; }; exit 0 ;;
  *"ate top"*) exit 0 ;;
  *) exit 0 ;;
esac
FAKE
chmod +x "$T/bin/kubectl"
cat > "$T/actors.json" <<'JSON'
{"items":[
 {"metadata":{"name":"w-24","atespace":"bench"},"name":"w-24","state":"ACTOR_STATE_RUNNING",
  "template":{"name":"claude-bench"},"worker":{"name":"claude-workers-abc"}},
 {"metadata":{"name":"bench-sr"},"state":"ACTOR_STATE_SUSPENDED","template":{"name":"claude-bench"}}
]}
JSON

export PATH="$T/bin:$PATH" HOME="$T/home" OUT="$T/out" ATESPACE=bench EGRESS_POLICY= \
  FAKE_ACTORS_JSON="$T/actors.json"
mkdir -p "$HOME"
# shellcheck source=../bench.sh
source "$HERE/bench.sh"
export PATH="$T/bin:$PATH"

# --- mark-survivors: only actor names, not template/worker names
cmd_mark_survivors 2>/dev/null
check "survivors lists only actor names" "bench-sr
w-24" "$(cat "$OUT/survivors.txt")"

echo '[{"name":"a1","template":{"name":"t"}},{"name":"a2"}]' > "$T/list.json"
check "bare list with flat name" "a1
a2" "$(actor_names < "$T/list.json")"

# --- capacity: resume failure fails fast (TIMEOUT would be 30s)
PREFIX=cap; s=$(date +%s); TIMEOUT=30 FAKE_RESUME_FAIL=1 cmd_capacity 3 2>/dev/null; e=$(date +%s)
[ $(( e - s )) -lt 5 ] && ok "capacity stops fast on resume failure" || nok "capacity waited $(( e - s ))s"
grep -q 'capacity,1,start_latency,-1,ms,resume failed: boom' "$CSV" && ok "error recorded in csv" || nok "no error row: $(tail -2 "$CSV")"

# --- wait_state: error state fails fast, genuine slow state still waits
export FAKE_STATE=ACTOR_STATE_ERROR
s=$(date +%s); r=$(TIMEOUT=30 wait_state x ACTOR_STATE_RUNNING "$(now_ms)"); e=$(date +%s)
check "wait_state returns -1 on error state" "-1" "$r"
[ $(( e - s )) -lt 5 ] && ok "wait_state error is immediate" || nok "wait_state slow on error"
export FAKE_STATE=ACTOR_STATE_SUSPENDED
s=$(date +%s); r=$(TIMEOUT=2 wait_state x ACTOR_STATE_RUNNING "$(now_ms)"); e=$(date +%s)
[ "$r" = "-1" ] && [ $(( e - s )) -ge 2 ] && ok "slow resume still waits for TIMEOUT" || nok "timeout not honoured ($r, $(( e - s ))s)"

# --- passport never records the machine's host name (repo goes public)
grep -q 'hostname' "$HERE/bench.sh" && nok "bench.sh still writes hostname" || ok "bench.sh writes no hostname"
grep -qi "^host: $(hostname)$" "$HERE/bench-out/passport.txt" && nok "passport has this host name" || ok "passport has no host name"
grep -q '^host: pc (redacted)$' "$HERE/bench-out/passport.txt" && ok "committed passport host redacted" || nok "committed passport host not redacted"

# --- kill-task: outcome of a task the worker kill interrupted
echo '{"state":"done","prs":["https://github.com/o/r/pull/1"],"attempt":2,"resumed_from":{"kind":"checkpoint","at":1000.4}}' > "$T/r1.json"
check "resumed from a checkpoint: lost = kill - checkpoint" "1 95 2 checkpoint" "$(kill_task_outcome 1095 "$T/r1.json")"
echo '{"state":"done","prs":["u"],"attempt":2,"resumed_from":{"kind":"branch","head":"abc"}}' > "$T/r2.json"
check "resumed from the branch: lost unknown" "1 -1 2 branch" "$(kill_task_outcome 1095 "$T/r2.json")"
echo '{"state":"failed","prs":[],"error":"lost in 4 worker crashes"}' > "$T/r3.json"
check "failed task is not finished" "0 -1 1 none" "$(kill_task_outcome 1095 "$T/r3.json")"
echo '{"state":"done","prs":[]}' > "$T/r4.json"
check "done without a pull request is not finished" "0 -1 1 none" "$(kill_task_outcome 1095 "$T/r4.json")"
d=$(default_kill_task 7)
case "$d" in *"six steps"*"kill-task-7/progress.md"*"sleep 45"*) ok "default task: six slow committed steps" ;; *) nok "default task text: $d" ;; esac

exit $fail

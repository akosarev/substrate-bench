#!/usr/bin/env bash
# Static tests for the starter kit in starter/. No cluster, no network.
# Run from anywhere: bash tests/test_starter.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
S="$HERE/starter"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()   { echo "ok   - $1"; }
nok()  { echo "FAIL - $1"; fail=1; }
skip() { echo "skip - $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else nok "$1 (want '$2', got '$3')"; fi; }

# --- syntax: bash -n, shellcheck, python compile
for f in "$S/starter-agent" "$S/image/agent-run.sh" "$HERE/tests/test_starter.sh"; do
  bash -n "$f" 2>"$T/err" && ok "bash -n ${f#"$HERE"/}" || nok "bash -n ${f#"$HERE"/}: $(cat "$T/err")"
done
if command -v shellcheck >/dev/null; then
  shellcheck "$S/starter-agent" "$S/image/agent-run.sh" >"$T/sc" 2>&1 && ok "shellcheck starter-agent and agent-run.sh" || nok "shellcheck: $(head -20 "$T/sc")"
else
  skip "shellcheck is not installed"
fi
for f in "$S/image/inbox.py" "$S/image/ask.py" "$HERE/tests/test_starter_ask.py"; do
  PYTHONDONTWRITEBYTECODE=1 python3 -c "import sys; compile(open(sys.argv[1]).read(), sys.argv[1], 'exec')" "$f" 2>"$T/err" \
    && ok "python compile ${f#"$HERE"/}" || nok "python compile ${f#"$HERE"/}: $(cat "$T/err")"
done
[ -x "$S/starter-agent" ] && ok "starter-agent is executable" || nok "starter-agent is not executable"
grep -Eq '^ARG CLAUDE_VERSION=[0-9]+\.[0-9]+\.[0-9]+$' "$S/image/Dockerfile" && ok "Dockerfile pins Claude Code to an exact version" || nok "Dockerfile does not pin Claude Code"

# --- YAML parses
yaml_ok() {  # yaml_ok <file>
  if python3 -c 'import yaml' 2>/dev/null; then
    python3 -c 'import sys, yaml; list(yaml.safe_load_all(open(sys.argv[1])))' "$1"
  elif command -v ruby >/dev/null; then
    ruby -ryaml -e 'YAML.load_stream(File.read(ARGV[0]))' "$1"
  else
    return 99
  fi
}
for f in actor-template.yaml egress-policy.yaml workerpool.yaml; do
  yaml_ok "$S/$f" 2>"$T/err"; rc=$?
  case "$rc" in 0) ok "YAML parses: $f";; 99) skip "no PyYAML or ruby: $f not parsed";; *) nok "YAML $f: $(head -3 "$T/err")";; esac
done
# Every credential URI names a Secret under agent-secrets, and no value is inlined.
bad=$(grep -h 'credentialUri' "$S/egress-policy.yaml" | grep -vc 'ate-secret://k8s.io/default/agent-secrets/[a-z-]*/[a-z]*$')
check "egress credential URIs all point at agent-secrets" "0" "$bad"
for h in api.anthropic.com github.com api.github.com registry.npmjs.org; do
  grep -q "hostnames: \[\"$h\"" "$S/egress-policy.yaml" && ok "egress policy covers $h" || nok "egress policy lacks $h"
done

# --- leak check: the folder must be publishable
leak_scan() {  # leak_scan <dir>: prints every suspicious line; empty output = clean
  local d="$1" pat
  # Fragments that name private networks or a home directory, plus your own private words (hosts,
  # people, tools): LEAK_WORDS (a|b|c) or one word per line in ~/.config/substrate-bench/leak-words.
  local words="${LEAK_WORDS:-}" f="$HOME/.config/substrate-bench/leak-words"
  [ -z "$words" ] && [ -f "$f" ] && words=$(grep -v '^[[:space:]]*$' "$f" | paste -sd'|' -)
  pat='100\.64\.|tailscale|headscale|\.ts\.net|/Users/|ssh pc|wsl'
  [ -n "$words" ] && pat="$pat|$words"
  grep -rInEi "$pat" "$d" 2>/dev/null
  # Credential shapes.
  grep -rInE 'ghp_|gho_|ghs_|github_pat_|sk-ant|AKIA[0-9A-Z]{12}|xox[abp]-|BEGIN [A-Z ]*PRIVATE KEY|eyJ[A-Za-z0-9_-]{20,}' "$d" 2>/dev/null
  # Any long token-looking string: 32+ characters of the base64 or url-safe alphabet that mix upper
  # case, lower case and digits (ordinary paths and variable names do not), or 32+ hex digits.
  grep -rhoE '[A-Za-z0-9+/_=-]{32,}' "$d" 2>/dev/null | grep '[0-9]' | grep '[a-z]' | grep '[A-Z]'
  grep -rhoE '[0-9a-fA-F]{32,}' "$d" 2>/dev/null
  # /home paths other than the image's own user.
  grep -rInoE '/home/[A-Za-z0-9_.-]+' "$d" 2>/dev/null | grep -vE '/home/agent$'
  # IPv4 addresses other than loopback and the any-address the inbox binds.
  grep -rInoE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b' "$d" 2>/dev/null | grep -vE ':(127\.0\.0\.1|0\.0\.0\.0)$'
  # Email addresses other than GitHub's noreply form.
  grep -rInoE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "$d" 2>/dev/null | grep -vE '@users\.noreply\.github\.com$'
  # A registry host:port other than the documented default.
  grep -rInoE '[A-Za-z0-9.-]+:[0-9]{4,5}\b' "$d" 2>/dev/null | grep -vE ':(localhost:5001|127\.0\.0\.1:[0-9]+|0\.0\.0\.0:[0-9]+|[0-9]+:8700)$|localhost:5001$|:(8700|18700)$'
}
out=$(leak_scan "$S"); [ -z "$out" ] && ok "leak check: starter/ is clean" || nok "leak check found: $out"

# The leak check itself must catch what it claims to catch (private words: placeholders here).
export LEAK_WORDS='example-person|example-host|example-model'
mkdir -p "$T/leaky"
i=0
while IFS= read -r bad; do
  i=$((i + 1)); printf '%s\n' "$bad" > "$T/leaky/f$i.txt"
  [ -n "$(leak_scan "$T/leaky/f$i.txt")" ] && ok "leak check catches: $bad" || nok "leak check misses: $bad"
done <<'BAD'
ssh example-person
host example-host.local
box.tail1234.ts.net
server at 100.64.3.7
tailscale up
headscale node
cat /Users/someone/file
ls /home/someone/x
author example-person
model example-model
token ghp_aaaaaaaaaaaaaaaaaaaa
key sk-ant-api03-aaaa
GH=github_pat_11AAAAAAAAAAAAAAAAAAAA
long=AbCdEfGhIjKlMnOpQrStUvWxYz0123456789AbCd
sha 0123456789abcdef0123456789abcdef01234567
connect to 10.1.2.3
mail someone@example.com
push to registry.internal:5000/x
BAD
printf '%s\n' 'cd /home/agent && echo 127.0.0.1 localhost:5001 agent@users.noreply.github.com' > "$T/leaky/good.txt"
[ -z "$(leak_scan "$T/leaky/good.txt")" ] && ok "leak check allows /home/agent, loopback, the default registry, noreply" || nok "leak check false positive: $(leak_scan "$T/leaky/good.txt")"

# --- starter-agent against a fake kubectl and a fake curl
mkdir -p "$T/bin" "$T/state"
cat > "$T/bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
echo "kubectl $*" >> "$FAKE_LOG"
case "$*" in
  "ate get atespace"*) [ -f "$FAKE_DIR/atespace" ] || { echo "not found" >&2; exit 1; }; echo "NAME"; echo "$4";;
  "ate create atespace"*) touch "$FAKE_DIR/atespace"; echo "atespace created";;
  "ate create actor-template"*) [ -f "$FAKE_DIR/atespace" ] || { echo "FailedPrecondition" >&2; exit 1; }
                                echo "actortemplate created";;
  "ate get actor-template"*) echo "snapshotTime: now";;
  "ate create actor "*) echo "actor created";;
  "ate create egress-policy"*) echo "egresspolicy created";;
  "ate resume actor"*) [ -n "${FAKE_NO_ROOM:-}" ] && { echo "no worker has room" >&2; exit 1; }
                       echo ACTOR_STATE_RUNNING > "$FAKE_STATE"; echo "resumed";;
  "ate suspend actor"*) echo ACTOR_STATE_SUSPENDED > "$FAKE_STATE"; echo "suspended";;
  "ate get actor "*) echo "NAME TEMPLATE-NS TEMPLATE STATE"; echo "x s ns/t $(cat "$FAKE_STATE")";;
  "ate proxy actor"*) [ -n "${FAKE_PROXY_DIES:-}" ] && exit 1
                      echo "$*" > "$FAKE_DIR/proxy-args"; echo $$ > "$FAKE_DIR/proxy-pid"; exec /bin/sleep 30;;
  *) echo "fake kubectl: unexpected $*" >&2; exit 1;;
esac
FAKE
cat > "$T/bin/ss" <<'FAKE'
#!/usr/bin/env bash
# fake ss: the port's listener is the fake proxy, unless FAKE_SQUATTER says another process holds it.
me="users:((\"kubectl\",pid=$(cat "$FAKE_DIR/proxy-pid" 2>/dev/null),fd=7))"
if [ -n "${FAKE_SQUATTER:-}" ]; then echo 'LISTEN 0 4096 127.0.0.1:1 0.0.0.0:* users:(("nc",pid=1,fd=3))'
elif [ -n "${FAKE_SHARED:-}" ]; then echo "LISTEN 0 4096 127.0.0.1:1 0.0.0.0:* $me"; echo 'LISTEN 0 4096 [::1]:1 [::]:*'
else echo "LISTEN 0 4096 127.0.0.1:1 0.0.0.0:* users:((\"kubectl\",pid=$(cat "$FAKE_DIR/proxy-pid" 2>/dev/null),fd=7))"; fi
FAKE
cat > "$T/bin/lsof" <<'FAKE'
#!/usr/bin/env bash
# fake lsof (unprivileged): sees only our own proxy, never another user's socket.
printf 'p%s\n' "$(cat "$FAKE_DIR/proxy-pid" 2>/dev/null)"
FAKE
cat > "$T/bin/netstat" <<'FAKE'
#!/usr/bin/env bash
# fake netstat: lists every listener on the port; FAKE_OTHER_USER adds one lsof cannot see.
port=$(grep -o '[0-9]*:8700' "$FAKE_DIR/proxy-args" 2>/dev/null | cut -d: -f1)
echo "tcp4       0      0  127.0.0.1.$port        *.*                    LISTEN"
[ -n "${FAKE_OTHER_USER:-}" ] && echo "tcp6       0      0  ::1.$port              *.*                    LISTEN"
exit 0
FAKE
cat > "$T/bin/curl" <<'FAKE'
#!/usr/bin/env bash
# fake curl: the last argument is the URL; a body on stdin is saved.
url="${*: -1}"
echo "curl $*" >> "$FAKE_LOG"
case "$url" in
  */claim) cat > "$FAKE_DIR/claim.json"; echo '{"actor":"s-1","claimed":true}';;
  */task) cat > "$FAKE_DIR/task.json"; echo '{"id":"queued","position":0}';;
  */result/*) echo "result-fetched" >> "$FAKE_LOG"; cat "$FAKE_DIR/result.json";;
  *) exit 0;;
esac
FAKE
printf '#!/bin/sh\nexec /bin/sleep 1\n' > "$T/bin/sleep"
chmod +x "$T/bin/kubectl" "$T/bin/curl" "$T/bin/sleep" "$T/bin/ss" "$T/bin/lsof" "$T/bin/netstat"
export FAKE_LOG="$T/log" FAKE_STATE="$T/actor-state" FAKE_DIR="$T"
: > "$FAKE_LOG"; echo ACTOR_STATE_RUNNING > "$FAKE_STATE"
SA() { PATH="$T/bin:$PATH" STARTER_STATE="$T/state" STARTER_ATESPACE=testspace "$S/starter-agent" "$@"; }

SA template t1 "reg.example/img:v1" >/dev/null 2>&1; check "template refuses an image that is not pinned by digest" "1" "$?"
DIGEST=sha256:0000000000000000000000000000000000000000000000000000000000000000
SA template t1 "reg.example/img@$DIGEST" >"$T/o" 2>&1; check "template succeeds" "0" "$?"
grep -q 'image: reg.example/img@sha256:' "$T/state/t1.yaml" && ok "template renders the image" || nok "image not rendered"
grep -q 'name: t1' "$T/state/t1.yaml" && grep -q 'atespace: testspace' "$T/state/t1.yaml" && ok "template renders name and atespace" || nok "name/atespace not rendered"
grep -q '__' "$T/state/t1.yaml" && nok "placeholder left in rendered template" || ok "no placeholder left in rendered template"
yaml_ok "$T/state/t1.yaml" 2>/dev/null; [ $? -ne 1 ] && ok "rendered template parses" || nok "rendered template does not parse"
check "template becomes the current one" "t1" "$(cat "$T/state/current-template")"
check "template creates the missing atespace once" "1" "$(grep -c 'ate create atespace testspace' "$FAKE_LOG")"
SA template t1 "reg.example/img@$DIGEST" >/dev/null 2>&1
check "template leaves an existing atespace alone" "1" "$(grep -c 'ate create atespace' "$FAKE_LOG")"

SA new "Bad Name" >/dev/null 2>&1; check "new rejects a bad actor name" "1" "$?"
SA new s-1 >"$T/o" 2>&1; check "new succeeds" "0" "$?"
[ -s "$T/state/s-1.token" ] && ok "new stores a token" || nok "no token stored"
check "token file mode is 600" "600" "$(stat -c %a "$T/state/s-1.token" 2>/dev/null || stat -f %Lp "$T/state/s-1.token")"
check "token is 48 characters" "48" "$(wc -c < "$T/state/s-1.token" | tr -d ' ')"
grep -q 'ate create actor s-1 -a testspace --template t1' "$FAKE_LOG" && ok "new creates the actor from the template" || nok "actor not created: $(cat "$FAKE_LOG")"
grep -q 'ate create egress-policy s-1 -a testspace -f .*egress-policy.yaml' "$FAKE_LOG" && ok "new attaches the egress policy" || nok "no egress policy attached"
check "new leaves the actor suspended" "ACTOR_STATE_SUSPENDED" "$(cat "$FAKE_STATE")"
check "claim body carries the actor name" "s-1" "$(jq -r .actor "$T/claim.json")"
check "claim body carries the stored token" "$(cat "$T/state/s-1.token")" "$(jq -r .token "$T/claim.json")"
check "new makes it the current actor" "s-1" "$(cat "$T/state/current-actor")"
SA new s-1 >/dev/null 2>&1; check "new refuses an existing actor" "1" "$?"

SA run "own/repo" "Do the thing" >"$T/o" 2>&1; check "run succeeds" "0" "$?"
check "run sends the repo" "own/repo" "$(jq -r .repo "$T/task.json")"
check "run sends the task" "Do the thing" "$(jq -r .task "$T/task.json")"
check "run sends no model by default" "null" "$(jq -r .model "$T/task.json")"
check "run lets only the repo owner answer by default" "own" "$(jq -r .answer_from "$T/task.json")"
TOKEN_NOW=$(cat "$T/state/s-1.token")
grep -qF "$TOKEN_NOW" "$FAKE_LOG" && nok "the inbox token shows up on a command line" || ok "the inbox token never shows up on a command line"
grep -qE '^curl .*-H @' "$FAKE_LOG" && ok "curl gets the token header from a file" || nok "no header file passed to curl"
grep -Eq 'ate proxy actor s-1 [0-9]+:8700' "$FAKE_LOG" \
  && ok "run proxies on a port the kernel picked" || nok "no proxy line with a port in the log"
case "$(jq -r .id "$T/task.json")" in t-*) ok "run makes a task id";; *) nok "bad task id";; esac
check "run records the task as the last one" "$(jq -r .id "$T/task.json")" "$(cat "$T/state/last-task")"
printf 'task from stdin\n' | SA run --model opus --actor s-1 "own/repo" - >/dev/null 2>&1
check "run reads the task from stdin" "task from stdin" "$(jq -r .task "$T/task.json")"
check "run sends --model" "opus" "$(jq -r .model "$T/task.json")"
SA run --answer-from "alice,bob-2" "own/repo" "t" >/dev/null 2>&1
check "run --answer-from overrides the default" "alice,bob-2" "$(jq -r .answer_from "$T/task.json")"
STARTER_ANSWER_FROM=carol SA run "own/repo" "t" >/dev/null 2>&1
check "STARTER_ANSWER_FROM overrides the default" "carol" "$(jq -r .answer_from "$T/task.json")"
SA run --answer-from 'a;b' "own/repo" "t" >/dev/null 2>&1; check "run rejects a bad --answer-from" "1" "$?"
SA run "not-a-repo" "t" >/dev/null 2>&1; check "run rejects a repo that is not owner/name" "1" "$?"
# A proxy that dies (for example because another program holds the port) must stop the token going out.
: > "$FAKE_LOG"; rm -f "$T/task.json"
FAKE_PROXY_DIES=1 SA run "own/repo" "t" >"$T/o" 2>"$T/e"; check "run fails when the proxy is not alive" "1" "$?"
grep -q 'X-Inbox-Token' "$FAKE_LOG" && nok "the token was sent although the proxy died" || ok "no token is sent when the proxy died"
[ -e "$T/task.json" ] && nok "a task was posted through a dead proxy" || ok "no task is posted through a dead proxy"
grep -q 'not sending the token' "$T/e" && ok "run explains the dead proxy" || nok "no explanation: $(cat "$T/e")"
# A live proxy that does not hold the port (another program bound it first) must not get the token.
: > "$FAKE_LOG"; rm -f "$T/task.json"
FAKE_SQUATTER=1 SA run "own/repo" "t" >"$T/o" 2>"$T/e"; check "run fails when another process holds the port" "1" "$?"
grep -q 'X-Inbox-Token' "$FAKE_LOG" && nok "the token was sent to a port squatter" || ok "no token is sent to a port squatter"
grep -q 'not held by the proxy' "$T/e" && ok "run explains the squatted port" || nok "no explanation: $(cat "$T/e")"
# The proxy plus a second listener on the same port with no visible pid must also be refused.
: > "$FAKE_LOG"
FAKE_SHARED=1 SA run "own/repo" "t" >"$T/o" 2>"$T/e"; check "run fails when a second, unknown listener shares the port" "1" "$?"
grep -q 'X-Inbox-Token' "$FAKE_LOG" && nok "the token was sent while an unknown listener shared the port" || ok "no token is sent while an unknown listener shares the port"
# lsof path (macOS): our proxy alone passes; a listener only netstat can see (another user's) fails.
: > "$FAKE_LOG"
STARTER_LISTENER_TOOL=lsof SA run "own/repo" "t" >"$T/o" 2>"$T/e"; check "lsof path: run succeeds when only the proxy listens" "0" "$?"
: > "$FAKE_LOG"
FAKE_OTHER_USER=1 STARTER_LISTENER_TOOL=lsof SA run "own/repo" "t" >"$T/o" 2>"$T/e"; check "lsof path: run fails when another user's socket shares the port" "1" "$?"
grep -q 'X-Inbox-Token' "$FAKE_LOG" && nok "lsof path: the token was sent although netstat saw another listener" || ok "lsof path: no token while another user's socket shares the port"
SA run --model gpt "own/repo" x >/dev/null 2>&1; check "run rejects an unknown model" "1" "$?"
SA run "own/repo" "   " >/dev/null 2>&1; check "run rejects an empty task" "1" "$?"
printf '%s' "Do 'quotes' and \"doubles\" and \$vars" | SA run "own/repo" - >/dev/null 2>&1
check "run keeps shell characters in the task intact" "Do 'quotes' and \"doubles\" and \$vars" "$(jq -r .task "$T/task.json")"

# wait must not wake a suspended actor: with the actor asleep it never asks the inbox.
tid="$(cat "$T/state/last-task")"
echo ACTOR_STATE_SUSPENDED > "$FAKE_STATE"; : > "$FAKE_LOG"
SA wait "$tid" 2 >"$T/o" 2>"$T/e"; check "wait times out while the actor sleeps" "1" "$?"
grep -q 'proxy' "$FAKE_LOG" && nok "wait woke the actor through the proxy" || ok "wait does not touch the proxy while suspended"
grep -q 'suspended: not waking' "$T/e" && ok "wait explains why it is idle" || nok "no explanation: $(cat "$T/e")"
# Once the actor runs, wait reads the result and prints it.
echo ACTOR_STATE_RUNNING > "$FAKE_STATE"
echo '{"id":"x","repo":"own/repo","actor":"s-1","state":"done","attempts":1,"prs":["https://github.com/own/repo/pull/1"],"result":"ok"}' > "$T/result.json"
SA wait "$tid" 5 >"$T/o" 2>/dev/null; check "wait returns 0 for a done task" "0" "$?"
check "wait prints attempts" "1" "$(jq -r .attempts "$T/o")"
[ -f "$T/state/results/$tid.json" ] && ok "final result is cached" || nok "result not cached"
: > "$FAKE_LOG"; SA wait "$tid" 2 >/dev/null 2>&1
grep -q 'proxy' "$FAKE_LOG" && nok "a cached result still used the proxy" || ok "a cached result is read without the proxy"
echo '{"id":"y","state":"failed","error":"boom"}' > "$T/result.json"; echo "s-1 t-fail" >> "$T/state/tasks.log"
SA wait t-fail 5 >/dev/null 2>&1; check "wait returns 1 for a failed task" "1" "$?"

# suspend and resume
echo ACTOR_STATE_RUNNING > "$FAKE_STATE"
SA suspend >"$T/o" 2>&1; check "suspend succeeds and reports SUSPENDED" "0" "$?"
grep -q 'SUSPENDED' "$T/o" && ok "suspend prints the state" || nok "suspend output: $(cat "$T/o")"
SA resume >"$T/o" 2>&1; check "resume succeeds" "0" "$?"
grep -q 'RUNNING' "$T/o" && ok "resume prints the state" || nok "resume output: $(cat "$T/o")"
SA state >"$T/o" 2>&1; check "state prints the actor state" "RUNNING" "$(cat "$T/o")"
STARTER_WAKE_WAIT=0 FAKE_NO_ROOM=1 SA resume s-1 >/dev/null 2>&1; check "resume gives up when no worker has room" "1" "$?"
SA bogus >/dev/null 2>&1; check "unknown command prints usage and exits 2" "2" "$?"

# --- ask and inbox unit tests (fake gh, no network)
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest "$HERE/tests/test_starter_ask.py" >"$T/ut" 2>&1 \
  && ok "unit tests: $(grep -E '^Ran ' "$T/ut")" || nok "unit tests failed: $(tail -25 "$T/ut")"

[ "$fail" = 0 ] && echo "all starter tests passed" || echo "SOME STARTER TESTS FAILED"
exit $fail

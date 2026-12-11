#!/usr/bin/env bash
# Test 6, local arm: one run of Claude Code on the PC (WSL), outside the sandbox.
# Usage: run-local.sh <task-file> <run-id>
# The agent gets the same exported config as an actor (agent-config tools/install.sh into a
# throwaway HOME), the same model alias and the same Claude token; the token is read from the
# cluster Secret into this process's environment and is never printed or written to disk.
set -uo pipefail
taskfile=${1:?task file}; id=${2:?run id}
MIRROR=${MIRROR:-$HOME/agent-sandbox.git}
CONFIG=${CONFIG:-$HOME/agents/agent-config}
OUT=${OUT:-$HOME/parity-out}
MODEL=${MODEL:-sonnet}
export PATH="$HOME/.local/bin:$HOME/go/bin:$PATH"
branch="parity/$id"
work=$(mktemp -d /tmp/parity-XXXXXX); home="$work/home"; repo="$work/agent-sandbox"
mkdir -p "$home" "$OUT"
"$CONFIG/tools/install.sh" "$CONFIG/config" "$home" >/dev/null || { echo "$id config install failed" >&2; exit 3; }
HOME="$home" git config --global user.name "PC agent"
HOME="$home" git config --global user.email "agent@pc.invalid"
git clone -q "$MIRROR" "$repo" && git -C "$repo" checkout -q -B "$branch" origin/HEAD || { echo "$id clone failed" >&2; exit 3; }
base=$(git -C "$repo" rev-parse HEAD)
prompt="You are an autonomous agent working in a fresh clone of akosarev/agent-sandbox at $repo, already on branch $branch created from the default branch. Do the task below. Commit your work on this branch. Do not push, there is no remote access here. End your reply with DONE, or with BLOCKED: <reason> if you cannot finish.

Task:
$(cat "$taskfile")"
token=$(kubectl -n agent-secrets get secret claude-oauth -o jsonpath='{.data.token}' | base64 -d) || exit 3
t0=$(date +%s.%N)
( cd "$repo" && HOME="$home" CLAUDE_CODE_OAUTH_TOKEN="$token" DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
    timeout 3600 claude -p "$prompt" --output-format json --model "$MODEL" ) > "$OUT/$id.claude.json" 2> "$OUT/$id.err"
rc=$?
t1=$(date +%s.%N)
unset token
dirty=$(git -C "$repo" status --porcelain | wc -l)
if [ "$dirty" -gt 0 ]; then  # work the agent left uncommitted: kept for grading, counted as a delivery lapse
  git -C "$repo" add -A && HOME="$home" git -C "$repo" commit -q -m "driver: work the agent left uncommitted"
fi
commits=$(git -C "$repo" rev-list --count "$base..HEAD")
git -C "$repo" push -q origin "$branch" 2>> "$OUT/$id.err"; pushed=$?
jq -cn --arg id "$id" --arg arm local --arg task "$(basename "$taskfile" .txt)" --arg branch "$branch" \
  --argjson rc "$rc" --argjson dirty "$dirty" --argjson commits "$commits" --argjson pushed "$pushed" \
  --argjson wall "$(echo "$t1 - $t0" | bc)" --slurpfile c "$OUT/$id.claude.json" \
  '{id:$id,arm:$arm,task:$task,branch:$branch,exit:$rc,uncommitted_files:$dirty,commits:$commits,push_rc:$pushed,wall_s:$wall,
    claude_ms:($c[0].duration_ms // null),turns:($c[0].num_turns // null),cost_usd:($c[0].total_cost_usd // null),
    is_error:($c[0].is_error // null),session_id:($c[0].session_id // null),usage:($c[0].usage // null),
    model_usage:(($c[0].modelUsage // {}) | keys)}' > "$OUT/$id.run.json" 2>> "$OUT/$id.err" \
  || jq -cn --arg id "$id" --argjson rc "$rc" '{id:$id,arm:"local",exit:$rc,error:"no claude json"}' > "$OUT/$id.run.json"
cp -r "$home/.claude/projects" "$OUT/$id.transcript" 2>/dev/null
rm -rf "$work"
cat "$OUT/$id.run.json"

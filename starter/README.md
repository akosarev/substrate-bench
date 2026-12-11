# Starter kit: a Claude Code agent that sleeps while it waits for you

This folder lets you reproduce one thing from the benchmark: a Claude Code agent runs inside an
[Agent Substrate](https://github.com/agent-substrate/substrate) actor, hits a question only a
human can answer, and posts it on its pull request. While it waits, you suspend the actor. Substrate
writes a memory snapshot, so the `claude` process is frozen in the middle of its turn and costs
nothing. When you post the answer and resume the actor, the same process wakes up and continues
the same turn. There is no second Claude session and no `--resume`.

The kit is small on purpose. It is the minimum that shows the idea, not a production setup.

## How it works

1. `starter-agent run` sends a task to a small HTTP server (the inbox) inside the actor. The
   inbox clones your repository on a new branch and starts `claude -p` in it.
2. The agent opens a draft pull request and runs the `ask` helper with its question. `ask`
   posts a pull request comment that starts with `QUESTION:` and then polls the pull request
   until a later comment starts with `ANSWER:`. While it polls, the process just waits.
3. You see the question and run `starter-agent suspend`. The actor goes to `SUSPENDED`.
4. You post a comment that starts with `ANSWER:` and run `starter-agent resume`. The `ask`
   helper wakes up, sees the answer, prints it, and the agent carries on and finishes the task.

The actor holds no credentials. It has placeholder values, and the Substrate egress gateway swaps
them for real ones from Kubernetes Secrets on the way out, but only for the hosts listed in
`egress-policy.yaml`.

## What is in this folder

| File | What it is |
| --- | --- |
| `image/Dockerfile` | The agent image: Node, git, gh, python3, Claude Code (version pinned), tini |
| `image/agent-run.sh` | The image entrypoint: sets placeholder credentials, starts the inbox |
| `image/inbox.py` | The inbox: an HTTP server that runs one task at a time (fresh clone, `claude -p`, result) |
| `image/ask.py` | Installed as the `ask` command: posts a question on the pull request and blocks until an answer comment appears |
| `actor-template.yaml` | The Substrate actor template (memory snapshots, a durable `/work` directory, 1 CPU, 2 GiB) |
| `egress-policy.yaml` | Which hosts the actor may reach, and which Secret supplies each credential |
| `workerpool.yaml` | A gVisor worker pool with room for three actors |
| `starter-agent` | A bash script with the subset of commands you need: template, new, run, wait, result, state, suspend, resume |

## Prerequisites

You need all of these before you start:

- A local [kind](https://kind.sigs.k8s.io/) cluster with Agent Substrate installed at commit
  `b34fbee7` of the Substrate repository. The benchmark ran on that commit; this kit has not been tried on any other.
- gVisor-enabled Substrate workers (the `gvisor` sandbox class), and the object storage that Substrate uses
  for snapshots, both from the Substrate install. Suspending an actor writes its memory there.
- A container registry that both your machine and the kind nodes can reach. The commands below
  use the kind local registry on `localhost:5001`; set `REGISTRY` if yours is elsewhere.
- On your machine: `docker`, `kubectl`, the `kubectl-ate` plugin, `curl`, `jq`, `gh` (logged in), and bash.
- A Claude subscription or API account that can issue a long-lived token (`claude setup-token`).
- A GitHub repository you own and do not mind the agent pushing branches to. Use a throwaway
  sandbox repository with at least one commit on its default branch.
- A GitHub fine-grained personal access token limited to that repository, with Contents and
  Pull requests set to read and write. Nothing else.

## Reproduce it in about 30 minutes

All commands run from the `starter` folder of this repository, in bash. The `export` lines set
the variables the later commands use. The values shown are the defaults; change the one for your own
repository, `REPO`, at least.

1. Set the variables.

   ```bash
   cd starter
   export REGISTRY="${REGISTRY:-localhost:5001}"
   export STARTER_ATESPACE="${STARTER_ATESPACE:-starter}"
   export TEMPLATE="${TEMPLATE:-starter-v1}"
   export ACTOR="${ACTOR:-s-1}"
   export REPO="${REPO:-your-github-user/your-sandbox-repo}"
   export PATH="$PWD:$PATH"
   ```

2. Build the agent image, push it, and read back its digest. The template must pin the image by digest.

   ```bash
   docker build -t "$REGISTRY/starter-agent:v1" image
   docker push "$REGISTRY/starter-agent:v1"
   export AGENT_IMAGE="$(docker inspect --format '{{index .RepoDigests 0}}' "$REGISTRY/starter-agent:v1")"
   echo "$AGENT_IMAGE"
   ```

   The last line must look like `localhost:5001/starter-agent@sha256:` followed by 64 hex characters.

3. Create the secrets. The egress gateway reads them from the namespace `agent-secrets`. The
   `read -rs` lines ask you to paste each token without echoing it; the `<(...)` form keeps the token
   off the command line.

   ```bash
   kubectl create namespace agent-secrets
   read -rsp "Claude token (from: claude setup-token): " CLAUDE_TOKEN; echo
   kubectl create secret generic claude-token -n agent-secrets --from-file=value=<(printf %s "$CLAUDE_TOKEN")
   unset CLAUDE_TOKEN
   read -rsp "GitHub fine-grained token for the sandbox repo: " GITHUB_TOKEN; echo
   kubectl create secret generic github-token -n agent-secrets \
     --from-file=token=<(printf %s "$GITHUB_TOKEN") \
     --from-file=basic=<(printf %s "x-access-token:$GITHUB_TOKEN" | base64 | tr -d '\n')
   unset GITHUB_TOKEN
   kubectl create secret generic npm-null -n agent-secrets --from-literal=value=null
   ```

   The three secrets are what `egress-policy.yaml` refers to: `claude-token` (key `value`) is sent
   to `api.anthropic.com` as a bearer token, `github-token` (keys `token` and `basic`) goes to
   `api.github.com` and `github.com`, and `npm-null` is a junk value that replaces any
   Authorization header sent to the npm registry, so an agent cannot publish packages.
   A GitHub token expires, so create the secret again when yours does.

   The egress gateway resolves these secrets through Substrate's Kubernetes credential provider,
   and that provider only lets the atespaces in its namespace policy read a namespace. Add the
   starter atespace to it. Look at the policy first, and keep any entries it already has:

   ```bash
   kubectl get configmap k8s-credential-provider-namespace-policy -n ate-system \
     -o jsonpath='{.data.namespace-policy\.yaml}'; echo
   ```

   On a fresh install with no entries yet, set it to:

   ```bash
   kubectl patch configmap k8s-credential-provider-namespace-policy -n ate-system --type merge \
     -p "{\"data\":{\"namespace-policy.yaml\":\"policies:\\n- atespace: $STARTER_ATESPACE\\n  allowedNamespaces:\\n  - agent-secrets\\n\"}}"
   ```

   If it already lists other atespaces, add a block for `$STARTER_ATESPACE` next to them instead.
   The provider reads the policy only when it starts, so restart it after the change:

   ```bash
   kubectl rollout restart deployment/k8s-credential-provider -n ate-system
   kubectl rollout status deployment/k8s-credential-provider -n ate-system
   ```

   Without this every request that needs a credential fails with `egress denied`, and the
   gateway log says the atespace "is not permitted to resolve secrets in namespace agent-secrets".

4. Create the worker pool. Set `WORKER_IMAGE` to the gVisor worker image you built from the
   Substrate repository at the commit above and pushed to your registry, with its digest. How to build
   it is described in the Substrate repository; this kit does not change it.

   ```bash
   export WORKER_IMAGE="${WORKER_IMAGE:?set WORKER_IMAGE to your pinned gVisor worker image}"
   kubectl create namespace agent-workers
   sed "s#__WORKER_IMAGE__#$WORKER_IMAGE#" workerpool.yaml | kubectl apply -f -
   kubectl get pods -n agent-workers
   ```

   Wait until the worker pod is `Running`.

5. Create the template. This creates the atespace if it does not exist yet, renders
   `actor-template.yaml`, creates the template, and waits for Substrate
   to take its golden snapshot (usually a minute or two).

   ```bash
   starter-agent template "$TEMPLATE" "$AGENT_IMAGE"
   ```

6. Create the actor. It gets the egress policy, claims its inbox with a random token stored in
   `~/.starter-agent`, and is then suspended.

   ```bash
   starter-agent new "$ACTOR"
   ```

7. Queue the task. It asks the agent to write a small function but leaves one detail open, so
   the agent has to ask you.

   ```bash
   starter-agent run "$REPO" "Create the folder duration/ with a Python module duration.py (standard library only) \
   that has one function, parse_duration(s), turning strings like 1h30m, 45s or 2h into a number of seconds. \
   One thing is not decided: what a bare number such as 90 means, seconds or minutes. Do not guess: \
   open a draft pull request with a first version that does not handle a bare number, ask the owner, \
   and when the answer arrives implement it, add tests, and mark the pull request ready for review. \
   Touch nothing outside duration/."
   ```

8. Wait for the question. This prints the pull request number once the agent has opened it
   and posted its question.

   ```bash
   until gh pr list -R "$REPO" --state open --json number,headRefName \
       --jq '.[] | select(.headRefName | startswith("agent/")) | .number' | head -n 1 | grep -q .; do sleep 10; done
   export PR="$(gh pr list -R "$REPO" --state open --json number,headRefName --jq '[.[] | select(.headRefName | startswith("agent/"))][0].number')"
   until gh api "repos/$REPO/issues/$PR/comments" --jq '.[].body' | grep -q '^QUESTION:'; do sleep 10; done
   gh pr view "$PR" -R "$REPO" --comments
   ```

9. Put the actor to sleep while the agent waits. Give it a few seconds so the agent is inside
   its wait, then suspend. The command prints `SUSPENDED` when the snapshot is done.

   ```bash
   sleep 30
   starter-agent suspend "$ACTOR"
   ```

   You can leave it asleep as long as you like. A suspended actor gives its worker slot back.

10. Post the answer and wake the actor. The answer is a comment on the same pull request whose
    body starts with `ANSWER:`.

    ```bash
    gh pr comment "$PR" -R "$REPO" --body "ANSWER: minutes"
    starter-agent resume "$ACTOR"
    ```

11. Wait for the result and check that the same process did the whole job.

    ```bash
    starter-agent wait
    starter-agent result | jq -r '.log_tail' | grep 'claude exit'
    ```

    You should see exactly one `claude exit 0 (attempt 1)` line, and the result should show
    `"attempts": 1`. That is the proof: one `claude` process ran the whole task, across the sleep.
    The pull request is marked ready for review and `duration/duration.py` treats `90` as 5400 seconds.

If `wait` is running while the actor is suspended, it prints a note and keeps waiting without
waking the actor. Reading a result through the inbox would otherwise resume it.

## Who may answer

`ask` fails closed. It needs a list of GitHub logins in `ASK_ANSWER_FROM` and exits with code 2,
without posting anything, when the list is empty. `starter-agent run` sets the list for every task:

- default: the owner of the repository (`owner` of `owner/repo`);
- `starter-agent run --answer-from alice,bob owner/repo "..."` or `STARTER_ANSWER_FROM=alice,bob`
  to name others.

An `ANSWER:` comment counts only if its author is on the list **and** GitHub reports the
author's association with the repository as `OWNER`, `MEMBER` or `COLLABORATOR`, and it was
posted after the question. Anyone else's comment, including on a public repository, is ignored.

Only the question comment the agent itself posted counts. Its comment id is kept in
`$WORK/ask-state/<task id>/questions.json`; if that file is lost, `ask` falls back to a comment
with the question's marker written by the agent's own GitHub login.

## Tuning

- `ASK_POLL` (default 20) is the number of seconds between polls. `ASK_TIMEOUT` (default 7 days)
  is the longest an `ask` call waits. It runs on a clock that stands still while the actor sleeps.
- `TASK_TIMEOUT` (default 86400 seconds) is the longest a whole task may run, on the same kind of clock.
- `CLAUDE_TASK_MODEL` or `starter-agent run --model opus` picks the model alias (default `sonnet`).
- If you run a second actor, create it with `starter-agent new <name>` and select it with `--actor <name>`.

## Things that are deliberate

- Claude runs with `--dangerously-skip-permissions`. Nobody can click "allow" in a headless run.
  The boundary is the actor, the egress policy and the narrow GitHub token, not the permission prompt.
- There is no isolation between tasks on one actor: the home directory and `/work` are kept.
  Use a fresh actor for every task you do not trust.
- The inbox runs one task at a time and has no authentication except its token. Substrate's
  proxy is the only way to reach it. The inbox listens on all interfaces by default because the
  router reaches it over the pod network; `INBOX_BIND` narrows that if your setup allows it.
- Inbox token: set `INBOX_TOKEN_FILE` (a file with a token of 32+ characters, and `INBOX_ACTOR` for
  the actor name) when the actor is created, if your Substrate version can mount a secret into
  it. Then the token exists before the port opens and nobody can claim it. Otherwise the first claim
  sets the token (trust on first use); `starter-agent new` makes that claim at once. An
  `identity.json` that cannot be read or parsed makes the inbox refuse every claim.
- `starter-agent` talks to the inbox through `kubectl ate proxy` on a free local port chosen by
  the kernel. It sends the token only after the proxy process is confirmed alive before and after
  the readiness check, so a program that grabbed the port first cannot receive it.

## Known problems of the kind setup

Two issues showed up on the original rig. Neither is fixed by this kit, and both are in the
cluster, not in the agent. If every Claude call fails with a 503 from the gateway, look at these first.

- The kind cluster has no IPv6 route, but the egress gateway may try an IPv6 address first.
  Making CoreDNS answer AAAA queries with no records, and then restarting the `atenet-egress`
  deployment, fixed it.
- The gateway reuses TLS sessions across hostnames, and two hosts behind the same CDN
  (`api.anthropic.com` and `registry.npmjs.org`) can then present each other's certificate.
  Setting `max_session_keys: 0` in the gateway's Envoy upstream TLS contexts fixed it.

## What is not included

- The orchestrator that decides when to suspend and resume. Here you do it by hand with
  `starter-agent suspend` and `starter-agent resume`. A real setup watches the pull request and does it for you.
- Everything about the author's own agent configuration: skills, hooks, settings, memory, and the
  config image that carries them.
- Model routing, other agent engines or local models, untrusted-task handling, recovery of crashed actors, metrics, and CI runners.
- Fresh GitHub tokens: this kit uses one fine-grained token you create by hand.

## Tests

`bash tests/test_starter.sh` (from the root of this repository) runs without a cluster. It
checks the syntax of every script, parses the YAML, runs `shellcheck` when it is installed, tests
`starter-agent` against a fake `kubectl` and a fake `curl`, runs the unit tests for the answer
parsing in `ask.py`, and scans the folder for anything that looks like a private host name, a
path, or a secret.

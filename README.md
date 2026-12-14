# substrate-bench

Measurement harness for running Claude Code agents as actors on
[Agent Substrate](https://github.com/agent-substrate/substrate). It times the things that decide
whether agents can run unattended on one box: cold start, suspend and resume, a killed worker,
a network outage, a reboot, and how many actors fit.

The write-up, with what the numbers mean: [Coding agents that sleep while they wait for me](https://dev.to/artemiy_kosarev_76633b0cd/coding-agents-that-sleep-while-they-wait-for-me-1m6i).

**Start here:** to run a Claude Code agent that sleeps while it waits for your answer, use
[`starter/`](starter/README.md). It takes about 30 minutes on a kind cluster with Substrate.

## How a sleeping agent works

```mermaid
sequenceDiagram
    participant O as Orchestrator<br/>(starter-agent in starter/)
    participant A as Actor<br/>(Claude Code in gVisor)
    participant G as GitHub pull request
    participant H as You

    O->>A: task
    A->>G: branch, draft pull request
    A->>G: QUESTION comment
    O->>A: suspend (about 0.4 s, memory saved)
    Note over A: asleep: no CPU, no memory on a worker
    H->>G: ANSWER comment
    O->>A: resume (0.3 to 0.6 s)
    Note over A: same claude process continues the same turn
    A->>G: commits, pull request ready
```

The orchestrator only watches the pull request and calls suspend and resume. The agent never
learns it slept: when it wakes, the answer is waiting.

## Findings

One home PC (i7-12700K, 16 cores, WSL2, kind; see `bench-out/passport.txt`), November and
December 2026. Small samples: read these as "works on this rig", not as general numbers.

| What | Result | Runs | Details |
| --- | --- | --- | --- |
| Suspend / resume an idle agent | median 418 ms / 434 ms, worst 560 ms / 571 ms | 10 | `bench-out/results.csv` |
| Agent asks on its pull request, sleeps, wakes on the answer | 5 of 5 solved with one `claude` process; asleep up to 2 h; resume under 0.6 s | 5 | `needs-you/results/` |
| Host reboot | 10 of 10 actors back after each reboot | 3 | `bench-out/results.csv` |
| VM restart while an agent sleeps mid-turn | the same turn continued after the answer; one run met every rule of the protocol, three had too short a downtime to count | 4 | `reboot-frozen/results/` |
| Worker pod killed under an idle agent | back in 24 s (median) | 5 | `bench-out/results.csv` |
| Worker pod killed mid-task | back in 17 s (median); task resumed from its last checkpoint; 5 of 6 valid runs finished, the sixth was refused by GitHub at pull request creation | 6 | `bench-out/results.csv`, Known limits |
| Cluster internet cut for 120 s mid-task | 5 of 5 tasks continued on their own | 5 | `bench-out/results.csv` |
| Same tasks, local vs actor | 12 of 12 solved in both, no operator action | 24 | `parity/results/` |
| Twelve agents at once, 4 workers x 3 slots | 12 of 12 tasks done in 40 to 60 s; about 190 MB per agent; load 16.6 on 16 cores; 12 sleeping agents woken in under 0.9 s | 1 | `scale/results/` |
| Agent tries hosts outside its egress allowlist | 5 of 5 unlisted hosts blocked (by name and by IP); listed hosts open | 1 | `egress/` |
| Cold start after boot | first actor running about 105 s after boot (median) | 3 | `bench-out/results.csv` |

Every result is one row in `bench-out/results.csv`:

```
ts_iso,test,run,metric,value,unit,notes
```

## Files

| File | What it is |
| --- | --- |
| `bench.sh` | The harness. One subcommand per test; appends to `bench-out/results.csv` |
| `netcut.sh` | Test 4 helper: drops the kind cluster's internet for N seconds, then restores it |
| `boot/` | Boot hooks that run `bench.sh after-boot` (systemd user unit for Linux, LaunchAgent for macOS) |
| `tasks.tsv` | Task list template for test 6 (replace the placeholders with your own repos) |
| `scale/` | The twelve-agent test: the two scripts as run, and their results |
| `egress/` | The egress allowlist test: command, output and gateway log |
| `starter/` | A minimal kit to reproduce the "agent sleeps while it waits for a human answer" flow yourself: image, actor template, egress policy, worker pool, a small CLI and a README |
| `bench-out/` | Results from the rig described in `bench-out/passport.txt` |

## Requirements

bash, python3, kubectl, the `kubectl-ate` plugin, and a Substrate deployment with an actor
template that runs Claude Code. `netcut.sh` needs root and iptables.

## Configuration

Set these in the environment before running `bench.sh`:

| Variable | Meaning | Default |
| --- | --- | --- |
| `ATESPACE` | atespace that holds the bench actors | `bench` |
| `TEMPLATE` | actor template that runs Claude Code | `claude-bench` |
| `PREFIX` | name prefix for actors the script creates | `bench` |
| `OUT` | output directory | `./bench-out` |
| `SUBSTRATE_DIR` | local Substrate clone, for the commit id in the passport | unset |
| `TIMEOUT` | seconds to wait for a state change | `600` |
| `EGRESS_POLICY` | egress policy file attached to every actor the script creates; empty for none (`starter/egress-policy.yaml` is an example) | empty |

## Tests

| # | Test | Command |
| --- | --- | --- |
| 0 | Rig passport | `./bench.sh passport` |
| 1 | Cold start | boot hook runs `./bench.sh after-boot` |
| 2 | Suspend and resume | `./bench.sh suspend-resume 10` |
| 3 | Kill worker pod | `./bench.sh kill-worker <pod>` |
| 3b | Kill worker mid-task | `./bench.sh kill-task agent-workers 240` (needs an orchestrator that queues a lost task again and an inbox that pushes checkpoints; mine is private, so this test is not reproducible as is) |
| 4 | Network off | `sudo ./netcut.sh 120` while a task runs, then `./bench.sh note netcut <run> <metric> <value>` |
| 5 | Reboot | `./bench.sh mark-survivors` before, boot hook after |
| 6 | Quality parity | `./bench.sh parity-local tasks.tsv` |
| 7 | Capacity | `./bench.sh capacity 30` |

`./bench.sh summary` prints the median and worst case per metric. `./bench.sh cleanup` deletes
every actor the script made.

## Known limits

- `bench.sh netcut` is the manual version of test 4: it waits for you to pull the cable. The
  recorded runs used `netcut.sh`, which cuts only the cluster's internet, not the whole box.
- `mark-survivors` reads only each actor's own name from the JSON (`metadata.name` or `name`). The real `kubectl ate` JSON shape was not verified here, so still glance at `bench-out/survivors.txt` before a reboot.
- `capacity` stops at once when create/resume fails or the actor reaches a crashed/error state, and records `-1` with the error. Only a slow resume waits for `TIMEOUT`.
- Tests: `bash tests/test_bench.sh` (fake `kubectl`, no cluster needed) and `bash tests/test_starter.sh` (starter kit: syntax, YAML, leak scan, fake `kubectl` and `gh`, unit tests).
- `kill-worker` defaults to namespace `ate-system`; pass the namespace your workers run in.
- `kill-task` `work_lost` is the time from the last pushed checkpoint to the kill. A checkpoint
  is skipped when nothing changed, so this is an upper bound (run 8: 174 s, but no step was
  redone). It is `-1` when the resumed run started from the pushed branch instead of a
  checkpoint: everything on that branch was already safe.
- `kill-task` does not check which version of the orchestrator is running. In
  `bench-out/results.csv`, `kill_task` runs 2 and 3 are void: another deploy had switched the
  orchestrator to code that does not queue lost tasks again, so the task was lost as before.
- `kill_task` run 7 failed after a full recovery: the resumed run found all six steps pushed,
  then GitHub refused to open the pull request (GraphQL "Something went wrong"). Run 8 repeated
  the same kill point and passed.
- In `bench-out/results.csv`, `coldstart` run 1 is void (a harness bug, fixed in `bench.sh` before
  the later runs), and test 6 has not been run.

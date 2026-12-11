# substrate-bench

Measurement harness for running Claude Code agents as actors on
[Agent Substrate](https://github.com/agent-substrate/substrate). It times the things that decide
whether agents can run unattended on one box: cold start, suspend and resume, a killed worker,
a network outage, a reboot, and how many actors fit.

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
| `EGRESS_POLICY` | egress policy attached to every actor the script creates; empty for none | `~/agents/agent-config/pc/egress-policy.yaml` |

## Tests

| # | Test | Command |
| --- | --- | --- |
| 0 | Rig passport | `./bench.sh passport` |
| 1 | Cold start | boot hook runs `./bench.sh after-boot` |
| 2 | Suspend and resume | `./bench.sh suspend-resume 10` |
| 3 | Kill worker pod | `./bench.sh kill-worker <pod>` |
| 3b | Kill worker mid-task | `./bench.sh kill-task agent-workers 240` (needs pc-agent with requeue, inbox image with checkpoints) |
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
- `kill-task` does not check which pc-agent the heal timer runs. In `bench-out/results.csv`,
  `kill_task` runs 2 and 3 are void: another deploy had switched `~/agents/agent-config` to
  code without requeue, so heal suspended the actor and the task was lost as before.
- `kill_task` run 7 failed after a full recovery: the resumed run found all six steps pushed,
  then GitHub refused to open the pull request (GraphQL "Something went wrong"). Run 8 repeated
  the same kill point and passed.
- In `bench-out/results.csv`, `coldstart` run 1 is void (a harness bug, fixed in the history of
  `bench.sh`), and test 6 has not been run.

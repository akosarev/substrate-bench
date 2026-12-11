# Reboot with a frozen turn: protocol

Written and pushed before the run. One question: does an agent that is asleep in the middle of a
turn, waiting for an answer, continue that turn after the WSL VM is shut down and started again?

The claim under test is "restored from its snapshot after a VM restart and continued the same turn".
It is not "the same host process": a restore from a snapshot gives a new host process by design.

## Setup

- PC, WSL2 (Ubuntu-24.04), kind, Agent Substrate, atespace `pilot`, template `claude-agent-v19`.
- My orchestrator installed as a systemd user unit, with one slot and no other items in its queue.
- Task: `task.txt` in this directory. The agent prints the pid and start time of its parent process
  before it asks and again after the answer.
- `bench-after-boot` stays disabled: it creates an actor during boot and its survivor check counts
  `RUNNING` as fine, so it would add load and prove nothing here.

## Steps

0. Dry run, no restart: item `rb0` with the same task, answered after the actor is suspended. It
   shows what `BEFORE` and `AFTER` look like across a plain suspend and resume. Not a result.
1. Draw the answer: `seconds` or `minutes` by coin, plus 4 random hex digits (`minutes-3fa9`). Write
   it down before the dispatch. The agent cannot guess it.
2. Dispatch item `rb1`.
3. Wait for: the question in the orchestrator's queue, actor `orch-rb1` `SUSPENDED`, newest snapshot
   `SNAPSHOT_STORAGE_STATE_COMPLETED`. Record the question id, its `asked_at`, the actor version
   and the states of all other actors.
4. Check that no CI runner has a job and no actor is `RUNNING`.
5. `wsl-safe-shutdown.ps1`. The drain must exit 0 without anything suspended by hand. Record the
   time. Check every 10 s that the distro is `Stopped`, for at least 60 s.
6. Start WSL with the scheduled task `fleet-wsl-keepalive`. Start nothing else by hand. From the
   first second, poll `kubectl ate get actor` every 2 s into a file until the orchestrator has done
   three ticks.
7. Record: the unit is active without a manual start; the state of `orch-rb1` in every poll; the
   orchestrator log since boot; `~/agents/state/heal.log` since boot; the open question (same id and
   `asked_at`, no second question). Do not touch the actor's proxy: that would wake it.
8. Answer through the orchestrator. Wait for the turn to end, at most 10 minutes.
9. Stop the orchestrator, read the inbox result and the task log through the proxy, start the
   orchestrator again.

## Run rb2 (added 7 December, before that run)

Run rb1 did not reach 60 s of downtime: the scheduled task `fleet-wsl-keepalive` restarts when its
`wsl.exe` exits and brought the VM back after about 6 s. Run rb2 repeats the steps with item `rb2`
and two changes:

- Before step 5 the task is disabled (`Disable-ScheduledTask`). In step 6 it is enabled again and
  then started.
- The CI runner check is repeated directly before the shutdown command. A job that starts in the
  seconds after that check is still killed; the result file says so if it happens.

The pass rule is unchanged. Items `rb0` and `rb1` stay parked in the queue during the run.

## Run rb3 (added 8 December, before that run)

Run rb2 was down for about 17 s. The cause is found: `nanoleaf-agents`, a program on my Mac that
shows agent states on a light panel, logs in to the PC every 30 s and runs
`wsl -d Ubuntu-24.04 -- bash -s`, which starts the VM. (A second poller, the PC portal, asks
`wsl -l --running -q` first and does not start it.) Run rb3 repeats run rb2 with item `rb3` and one
more change:

- Before step 5 the `nanoleaf-agents` process on the Mac is paused (`SIGSTOP`). It is continued
  (`SIGCONT`) after WSL is started in step 6.

During the stop this test only calls `wsl -l -v`, which does not start the VM. If the VM still comes
back before 60 s, the run is recorded as it happened and the result file says what started it, if
that can be found.

The pass rule is unchanged.

## Run rb4 (added 8 December, before that run)

Run rb3 was down for about 4 s with `nanoleaf-agents` paused. The likely starter is the PC portal
(see `results/2026-12-08-rb3.md`). Run rb4 repeats run rb3 with item `rb4` and two changes:

- Both pollers on the Mac are paused before step 5 and continued after step 6: `nanoleaf-agents`
  and the PC portal.
- During the stop the Windows process list is read every 5 s for `wsl.exe` processes with their
  command lines, so that a starter can be named if the VM comes back anyway.

The pass rule is unchanged.

## Pass

All of these:

- Drain exit 0; distro `Stopped` for at least 60 s.
- After the start the unit is active on its own.
- `orch-rb1` is `SUSPENDED` in every poll before the answer. No repair line with
  `from_state` `CRASHED` or `ABSENT` for it in the orchestrator log, and no `orch-rb1` line in `heal.log`.
- The question after boot has the same id and `asked_at` as before; there is one question.
- Turn `done`. `ANSWER` is the drawn text, `CODEWORD` is right.
- Inbox result: `attempts` is 1. The task log has one `check inbox state` line, with a time before
  the shutdown, and the line `claude exit 0 (attempt 1)` is present.
- `BEFORE` and `AFTER` show the same pid and the same start time.

Other outcomes:

- **Recovered**: the turn ends `done` with the right reply, but one of the checks above shows a
  restart (`--resume`, a second task run, a repair from `CRASHED`, another pid).
- **Lost**: anything else.

If the task log tail does not reach back to `check inbox state`, that check is reported as "not
seen", not as passed.

## Limits

- One run.
- A WSL VM shutdown and start. Not a Windows reboot and not a power loss.
- The agent is asleep on a question, not working. An agent caught working by a bare shutdown is a
  different case (it crashes; the drain exists to prevent it).
- The agent is told to ask.
- One agent, no other load.
- No negative control: this run does not show the checks failing on a broken restore.
- The pid and start time are printed by the agent itself, inside the sandbox.

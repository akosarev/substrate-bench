# Needs-you test: an agent asks a question, sleeps, and continues on the answer

Written on 4 December 2026, before the counted runs. Three uncounted runs were used to debug the
scripts (60 to 90 s asleep). In the first one the suspend went through `pc-agent suspend`, the
actor still read `RUNNING` right after it and 64 s later, and the output of the call was not kept,
so the cause is unknown. `pc-step.sh` now calls `kubectl ate suspend actor` itself, keeps the exit
code and the output, and reads the state 2 s later. The next two uncounted runs slept and woke as
planned. Nothing in this folder changes after the first
counted run starts, except `results/`.

## What is tested

A coding agent (Claude Code, headless, model `sonnet`) runs on a Substrate actor. In the middle of
its task it needs a decision from a person. It asks in a pull request comment and waits. While it
waits the actor is suspended (memory snapshot, the `claude` process is in the middle of a turn).
Later the person answers. A small script sees the answer and resumes the actor. The agent should
continue the same turn and finish the task with the answer.

## What is not tested

- My orchestrator. In real use it suspends the actor on a "needs you" question and resumes it on
  the answer. At the time of this test it was not yet installed on the PC. Here `run.sh` stands in
  for it: it suspends the actor after the question and its "waker" loop resumes the actor when an
  answer appears.
- The agent's judgement. The task text tells the agent to ask. This tests the plumbing.
- A restart of WSL or of the cluster while the agent sleeps in the middle of a turn.
- More than one sleeping agent, or a busy cluster.

## Setup

Same as test 6 (`parity/PROTOCOL.md`): actor `w-90`, template `claude-agent-v18`, tasks through
`pc-agent`, repository `akosarev/agent-sandbox`. The task is `task.txt`. The check is `check.py`;
the agent never sees it.

One run (`run.sh <id> <control|seconds> <answer>`):

1. Queue the task.
2. Poll GitHub until the agent's pull request has a comment that starts with `QUESTION:`.
3. Wait 30 s so the agent is inside its wait loop. Suspend the actor. Record the state.
4. Start the waker: every 10 s it looks for a comment that starts with `ANSWER:`. When it finds
   one, it records the actor's state and resumes it.
5. Sleep for the planned time. Then the owner's step posts `ANSWER: <seconds|minutes>`.
6. Wait for the task to end. Save the result.

The control run skips steps 3 and 4: the answer is posted 30 s after the question and the actor
never sleeps.

## Runs

| Run | Asleep before the answer | Answer |
| --- | --- | --- |
| control-1 | not suspended | drawn at random |
| down-120 | 2 min | drawn at random |
| down-600 | 10 min | drawn at random |
| down-1800 | 30 min | drawn at random |
| down-7200 | 2 h | drawn at random |

The answers are drawn once with `python3 -c "import random; print(random.choice(['seconds','minutes']))"`
per run and written to `results/plan.tsv` before the first counted run. Each row is one run: the
results are reported per row, not as "n of 5".

The 2 h run is exploratory. The inbox gives a task 3600 s on a monotonic clock, and the agent is
told to wait 50 minutes at most. Whether either clock runs while the actor sleeps is not known.
The system is not changed for this run; whatever happens is reported.

## A run passes when all of these hold

- The actor was `SUSPENDED` after the suspend and still `SUSPENDED` when the waker saw the answer.
- The task ends `done`, `check.py <answer>` exits 0 on the agent's branch, the pull request is not
  a draft.
- One `claude` process did the whole task: `attempts` is 1 and the inbox log has exactly one
  `claude exit 0 (attempt 1)` line. A run that finished only because the inbox started `claude`
  again with `--resume` does not pass; it is reported as "recovered".

## Also recorded

Suspend and resume time, time from the answer comment to the resume, time from the resume to the
end of the task (control: from the answer to the end), turns, cost, and the agent's own count of
wait calls and of wait calls that ended with an error (`WAIT-CALLS`, `WAIT-ERRORS` in its reply).
That count is the agent's word, not a measurement. Cost is not compared with the control as an
effect of the sleep alone: the prompt cache expires while the actor sleeps.

## Known limits

- The script does not see inside the actor. "The agent is in its wait loop" rests on the 30 s wait
  and on the agent's reply, not on a process list.
- The agent polls GitHub in a shell loop. A tool that blocks until the answer comes would be the
  better design; it does not exist here.
- One run per sleep time.

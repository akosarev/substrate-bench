# Needs-you test: results

Five counted runs on 4 December 2026, 11:20 to 14:11 UTC, in the order of `plan.tsv`. Protocol:
`../PROTOCOL.md`. One run per row; this is not a sample.

| Run | Asleep | Answer | Solved | One `claude` process | Suspend, ms | Resume, ms | Answer posted to actor running, s | Actor running to task done, s | Turns | Cost, USD | `claude` own duration, s |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| control-1 | not suspended | minutes | yes | yes | - | - | - | 22.2 (from the answer) | 5 | 0.083 | 66 |
| down-120 | 2.2 min | seconds | yes | yes | 483 | 298 | 9.3 | 23.1 | 5 | 0.085 | 68 |
| down-600 | 10.2 min | minutes | yes | yes | 557 | 252 | 9.1 | 29.3 | 7 | 0.104 | 73 |
| down-1800 | 30.1 min | minutes | yes | yes | 474 | 507 | 5.8 | 20.6 | 5 | 0.086 | 71 |
| down-7200 | 120.2 min | minutes | yes | yes | 464 | 481 | 10.9 | 30.2 | 7 | 0.159 | 75 |

All five runs pass every rule of the protocol: the actor read `SUSPENDED` 2 s after the suspend
and again when the waker saw the answer, the task ended `done`, the held-out check passed for the
answer that was given, the pull request was marked ready, `attempts` was 1 and the inbox log has
one `claude exit 0 (attempt 1)` line.

## What the numbers say

- An agent that slept for 2 hours in the middle of a turn finished its task about 30 s after the
  actor was running again, like the one that slept for 2 minutes (23 s) and the one that never
  slept (22 s after the answer).
- From the answer comment to a running actor took 6 to 11 s. Almost all of it is the waker's 10 s
  poll and two GitHub calls; the resume itself took 0.25 to 0.5 s.
- `claude` reports its own duration as 66 to 75 s in every run, the 2 hour one included. Its
  clock did not count the sleep. That is also why the inbox's 3600 s limit (a monotonic clock)
  did not end the 2 hour run. The wall clock inside the actor was right after the resume: the
  inbox's `finished` time matches the PC's clock.
- Every agent reported one wait call and no wait errors, so the shell loop it was sleeping in
  survived the snapshot. This is the agent's own count.
- The 2 hour run cost about twice the others (0.16 against 0.08 to 0.10 USD) and took 7 turns
  instead of 5. With one run this is not an effect that can be pinned on the sleep; an expired
  prompt cache would explain it.

The "answer posted" time is read on the laptop and the resume time on the PC; the two clocks
were not compared, so the 6 to 11 s can be off by their difference.

## What they do not say

- Nothing here went through my orchestrator. `run.sh` played its part.
- The agents were told to ask. Nothing shows that an agent asks when it should.
- The cluster was not restarted while an agent slept in the middle of a turn.
- In the first uncounted debug run the suspend did not take: the actor read `RUNNING` after
  `pc-agent suspend` and the agent never slept. The output of that call was not kept. It did not
  happen again in the 7 suspends after it (one of them also through `pc-agent suspend`, the rest
  with `kubectl ate suspend actor` directly), so one suspend in 8 failed for a reason that is not known.

Files: `runs.json` (one object per run), `grades.tsv` (held-out check per branch), `plan.tsv`
(the answers, drawn before the first run). Pull requests 71 to 75 in the sandbox repository.

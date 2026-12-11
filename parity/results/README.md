# Test 6 results, 3 Dec 2026

All 29 runs came out solved, with no operator action in any of them. Both targets from the protocol are met.
At 3 runs per task this shows no large gap between the arms. It does not show that they are equal, and
these four tasks were easy enough that every run passed, so the test could not have shown a small gap.

| | local | actor |
|---|---|---|
| Runs solved | 12 of 12 | 12 of 12 |
| Tasks solved (2 of 3 runs) | 4 of 4 | 4 of 4 |
| Interventions | 0 | 0 |
| Delivery failures | 0 | 0 (12 pull requests opened) |
| Attempts per run | 1 | 1 |
| Turns per run, range | 2 to 3 | 2 to 5 |
| Cost, all 12 runs | 1.08 USD | 1.13 USD |
| Time per run, median | 12.8 s | 26.3 s |
| Time per run, worst | 34.5 s | 49.5 s |

The two time rows do not measure the same thing. Local is the `claude` process alone. Actor is the time
inside the actor's inbox: rebuilding the home directory, cloning from GitHub, `claude`, then push and
pull request. Waking the suspended actor is outside both.

Extra runs:
- Suspend and resume during a task (t2, 3 runs): 3 of 3 solved, 1 attempt each, pull request opened.
  The actor was down for about 31 s; the task took 81 to 87 s instead of 46 to 50 s. The suspend landed
  late in the task, a few seconds before it would have finished.
- No pull-request preamble (t1 and t3, 1 run each): 2 of 2 solved.

Versions: Claude Code 2.1.331 on the PC; the actor image is built with 2.1.326 (from its Dockerfile, not
read from a running actor). Model alias `sonnet` on both, reported as `claude-sonnet-5-5` in the local runs.
Agent config: agent-config at 90731b8 for the local arm. Grader: Python 3.12.3 on the PC.

Before the measured runs, actor `w-90` was found in state CRASHED when the first pilot task was queued.
`pc-agent heal` brought it back. This happened before the protocol runs and is not counted above.

Files: `runs.json` (one record per run), `grades.tsv` (check result per run), `map.tsv` (run to branch),
`grade.sh` (how the grades were produced). Transcripts and the graded branches stay on the PC
(`~/parity-out`, `~/agent-sandbox.git`). The pull requests (#52 to #67 in the sandbox repo) are closed, not merged.

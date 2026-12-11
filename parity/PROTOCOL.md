# Test 6: same tasks, local agent and actor

Written and merged before the first run. Nothing in this folder except `results/` changes after that;
if a task or check turns out to be wrong, the run is reported as it came out and the fault is named.

## Question

Does Claude Code solve the same small tasks as often, and with as little operator help, when it runs
in a Substrate actor as when it runs directly on the host?

With 3 runs per task and arm this test can show a large gap. It cannot show that the two are equal.
The article says "no difference found at this sample size" at best, never "parity".

## Arms

| | local | actor |
|---|---|---|
| Where | PC, WSL2, as the normal user, outside any sandbox | Substrate actor (gVisor), pool `claude-workers`, through `pc-agent run` |
| Claude Code | version installed on the PC | version baked into the actor image |
| Model | alias `sonnet` | alias `sonnet` |
| Config | the agent-config export, installed into a throwaway HOME with `tools/install.sh` | the same export, installed by the actor before every task |
| Repo | fresh clone of `akosarev/agent-sandbox` from a mirror on the PC, new branch | fresh clone from GitHub, new branch |
| Deliverable | commits on the branch (the driver pushes the branch to the mirror) | pull request against `main` |
| Prompt | actor preamble without the push and PR part, then the task text | actor preamble (branch, commit, push, PR), then the same task text |

Known differences that stay: Claude Code patch version, Python (3.12 on the PC, 3.14 in the actor), and the
actor has to open a pull request while the local agent only commits. The exact versions and model ids of every
run are recorded in `results/`.

## Tasks

Text in `tasks/`, sent byte for byte. Fixtures for t3 and t4 are in `fixtures/` and live on the branch
`parity-fixtures` of the sandbox repo under `parity/`; the task text starts with merging that branch.
(Changed before the first run: `main` of the sandbox repo only takes pull requests reviewed by a second
account, so the fixtures could not be merged there. The first version of this file said `main`.)

| id | kind | what |
|---|---|---|
| t1 | new code, small | Roman numerals, both directions, strict validation |
| t2 | new code, several steps | CSV ledger command-line tool: 3 subcommands, exact output and exit codes, tests, README, sample |
| t3 | bug fix | `merge()` of intervals: one visible failing test, more faults behind it |
| t4 | bug fix | LRU cache: one visible failing test, more faults behind it |

## Grading

`checks/check.py <task> <checkout>` exits 0 for solved. The agents never see it: this repo is not
reachable with the actors' GitHub token and the checks are not copied to the PC before the last run ends.
For t3 and t4 the check also runs the original visible tests against the agent's code, so editing the
tests does not help. All branches are graded on one machine with one Python.

Before the first run the checks were run against the unsolved fixtures (all fail) and against one
reference solution written by a separate agent from the task text alone (all pass).

Each run gets one of:
- **solved**: a deliverable exists and the check passes.
- **code failure**: a deliverable exists and the check fails.
- **delivery failure**: no gradable deliverable (actor: no pull request or task state not `done`; local: no commits).
  If the code can still be recovered it is graded and reported next to the failure, but the run stays a failure.

A local run where the agent left work uncommitted is graded on that work and flagged as a delivery lapse.

## Interventions

An intervention is any action by the operator that a run needed to produce a gradable result: sending the
task again, a manual resume or heal of the actor, finishing a commit, push or pull request by hand.
Automatic retries inside the actor are not interventions; they are reported as attempts.
A run that would need an intervention is not repaired: it is counted as 1 intervention and graded as it stands.

## Numbers and rules, fixed in advance

- Solved runs per arm, out of 12, and per task, out of 3.
- A task counts as solved in an arm when at least 2 of its 3 runs are solved.
- Target 1: tasks solved by the actor arm >= tasks solved by the local arm minus 1.
- Target 2: interventions in the actor arm <= interventions in the local arm.
- Also reported, no target: delivery failures, attempts, turns, cost and time per run
  (local: wall time of the `claude` process; actor: time inside the inbox, so waking the actor is excluded).

## Order

One run at a time. 3 rounds; in each round tasks go t1, t2, t3, t4 and each task is run on both arms
back to back. The arm that goes first alternates: local first for odd positions in round 1, then flipped
each round. Actor `w-90` for all actor runs.

## Extra runs, reported separately, not part of the 12

- 3 actor runs of t2 where the actor is suspended 45 s after the task starts running and resumed 30 s later.
  Question: does a task survive suspend and resume. Graded the same way.
- 2 actor runs (t1, t3) with `--raw`: no pull-request preamble, the agent only pushes its branch.
  Question: does the pull-request step change the outcome.

## Clean-up

Pull requests opened by this test are closed without merging and their branches deleted after grading.

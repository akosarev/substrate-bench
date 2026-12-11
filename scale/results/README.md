# Twelve agents on one PC: results

10 December 2026, 17:18 to 17:24 UTC. Same PC as the rest of this repository (i7-12700K,
16 cores, 23 GB for WSL2). Pool `claude-workers` scaled from 2 to 4 workers with 3 actor slots
each, template `claude-agent-v18`, model Sonnet. One run of each phase: this shows the PC can do
it, not how often.

## Phase A: twelve tasks at once (`scale12.sh`)

Twelve small coding tasks (for example a Roman numeral converter with tests), one per actor,
submitted about one second apart. Each agent wrote the code, ran its tests, pushed a branch and
opened a pull request. Raw rows: `2026-12-10/tasks.csv`, `2026-12-10/host.csv`.

| | |
| --- | --- |
| Tasks done | 12 of 12, one attempt each |
| Time from submit to done | 40 to 60 s, median 52.5 s |
| Cost, all twelve | 1.38 USD |
| Memory used by Linux | 6.4 GB before, 8.6 GB at the peak: about 190 MB per running agent |
| Memory still available, lowest | 15.4 GB |
| Load average, highest | 16.6 on 16 cores |

## Phase B: twelve sleeping agents woken at once (`scale12b.sh`)

Twelve suspended actors, all woken in the same second. Raw rows: `2026-12-10/wake.csv`.

| | |
| --- | --- |
| Woken | 12 of 12 |
| Resume call returned | 0.43 to 0.58 s |
| Actor shown `RUNNING` on a worker | 0.75 to 0.89 s after the call |

## What went wrong

- **The first wake test crashed four actors.** `scale12.sh` ran without `kubectl-ate` on its
  `PATH`, so it could not read actor states. Its clean-up step saw no running actors and scaled
  the pool back to 2 while twelve agents were running on 4 workers: the four on the removed
  workers crashed. `wake-first-try.csv` is that run, kept for the record; its times only say
  that the resume call returned. `scale12b.sh` repeats the wake test with the fix: it suspends
  every test actor and checks that none is running before it scales the pool down.
- For the same reason, the `running_actors` column in `host.csv` is always 0. Memory and load
  are correct.
- Lesson: shrink a worker pool only after its actors are asleep.

# CI wall time and queue wait

Issue #1077 set one numeric acceptance clause for the hosted gate: p50 per-PR
wall time, dispatch to green `ci gate` with queue wait included, at or under 15
minutes. The shard recalibration merged as #1104 (`f30590e`) on
2026-12-13T10:41:23Z with a 19-shard plan whose slowest planned shard was then
782.3 s; later test waves raised the live table to 220 files and
16,234.7 s, and the slowest shard on the current 19-shard plan is 854.6 s.
The owner's 2026-12-15 decision amended the acceptance to the measured floor
after the single-wave repack could not fit under 900 s per job (see
[Single-wave repack and amended acceptance](#single-wave-repack-and-amended-acceptance-2026-12-15)).
This document records what the runs after that merge actually measure, and
states plainly what is still unproven.

The gate's *definition* (which jobs must pass, and the aggregate `ci gate`
context) is in [`release-verification.md`](release-verification.md). This file
covers only its cost.

## Method

Source is the GitHub Actions runs and jobs API for `ci.yml`
(`/actions/workflows/ci.yml/runs`, then `/actions/runs/<id>/jobs`). All
timestamps are UTC.

| Metric | Definition |
|---|---|
| Queue wait | first completed job's `started_at` − run `created_at` |
| Matrix wall | last shard's `completed_at` − first shard's `started_at`, over the 19 `bats test suite (shard N)` jobs |
| Total per PR | last job's `completed_at` − `created_at`; `ci gate` runs last, so this is what the author waits for |

Four properties of the data bound what it can say:

- **`started_at` is only a start when the job ran.** On a job that never left
  `queued`, the API reports the queue timestamp, not a runner assignment.
  Queue wait is therefore taken from jobs that completed.
- **Cancelled runs measure nothing.** The per-ref `concurrency` group
  (`cancel-in-progress: true`) superseded three PR runs in this window; each
  was cut off by a newer push on its own branch, so their wall times are
  truncated, not short.
- **Two runs were still in flight at the snapshot** and are excluded from every
  percentile.
- **n = 9 completed PR runs.** That supports a p50 and does not support a p90:
  at n = 9 the interpolated p90 sits between the two slowest samples, so read it
  as "close to the maximum", not as a stable tail estimate. The sample covers
  11 h 19 min of one day.

```bash
gh api "repos/laudtetteh/the-rig/actions/workflows/ci.yml/runs?created=%3E=2026-12-13&per_page=100"
gh api "repos/laudtetteh/the-rig/actions/runs/<id>/jobs?per_page=100"
```

## Post-recalibration, PR-triggered

Window: 2026-12-13T10:41:23Z (the #1104 merge) to 2026-12-13T22:00Z. Nine
completed PR runs, all on the 19-shard plan, in minutes:

| Run | PR | dispatched | queue wait | matrix wall | total | result |
|---|---|---|---|---|---|---|
| 49100650960 | #1105 | 10:53 | 5.4 | 52.7 | 62.4 | failure |
| 49103391273 | #1110 | 11:22 | 0.1 | 27.3 | 27.9 | success |
| 49104786633 | #1106 | 11:37 | 0.1 | 26.9 | 27.5 | success |
| 49112961998 | #1112 | 13:03 | 0.0 | 30.0 | 32.4 | failure |
| 49114091613 | #1105 | 13:14 | 0.5 | 43.8 | 47.1 | success |
| 49121106363 | #1110 | 14:23 | 0.0 | 26.6 | 27.2 | success |
| 49125745288 | #1110 | 15:08 | 0.0 | 24.3 | 24.9 | success |
| 49126148390 | #1112 | 15:11 | 7.8 | 28.4 | 36.9 | success |
| 49136013934 | #1112 | 16:44 | 0.0 | 27.3 | 27.9 | success |

| Metric | p50 | p90 (weak at n = 9) | max |
|---|---|---|---|
| Queue wait | 0.1 min | 7.8 min | 7.8 min |
| Matrix wall | 27.3 min | 52.7 min | 52.7 min |
| Total per PR | **27.9 min** | 62.4 min | 62.4 min |

Seven of the nine were green, and a red run does not end early — a failing
shard still finishes its siblings — so the success-only p50 is the same 27.9
minutes (max 47.1). Two runs queued longer than the 5-minute
`--ci-queue-wait` default (5.4 and 7.8 minutes); the other seven started inside
ten seconds.

## Main pushes in the same window

Main-push runs do not consume a PR staging slot, and they run the same
19-shard matrix (n = 5, excluding one still-running push at the snapshot):
queue wait p50 0.1 min (max 10.6), matrix wall p50 26.8 min, total p50 27.4
min. The ~27-minute figure is a property of the matrix itself, not of PR
queueing — a PR and a post-merge run cost the same.

## Before the recalibration

Completed PR runs on the old 15-shard plan (n = 4, 00:21–04:39): queue wait
p50 6.0 min (max 11.3), matrix wall p50 32.1 min, total p50 41.7 min. The
recalibration cut p50 dispatch-to-green by about 14 minutes and p50 queue wait
from 6.0 to 0.1 minutes. Both moves are real. Neither reaches 15 minutes.

## Why an 820-second plan produces a 27-minute gate

A run wants 19 shards plus 5 macOS legs, plus four short jobs (classify, plan,
static, security) that finish inside the first minute. That is 24 long jobs for
a pool that measures **20 concurrent jobs**.

The ceiling is measured, not assumed. Across 718 completed job intervals from
25 non-cancelled runs, total concurrent jobs peaked at exactly 20 and never
exceeded it, and concurrency sat at 20 for 17.6% of the 21.6 hours those
intervals span. Five of the nine PR runs peak at exactly 20 simultaneously
running jobs; the four that peak lower (19, 19, 17, 15) were sharing the pool
with another run at the time. The API does not expose the configured limit, so
this is the observed ceiling, and it matches a 20-job account limit.

That ceiling, not the shard weights, is what sets the wall clock. In an
uncontended run the first wave is 15 shards plus all 5 macOS legs — 20 jobs,
starting within 0.3–0.6 minutes. The remaining 4 shards start 9.7–12.1 minutes
later, tracking the first macOS legs' completions, and then run their own ~12
minutes. Run 49125745288 is the clean example: 15 shards and 5 macOS legs start
at 0.3–0.5 min, macOS legs end at 10.8–13.8 min, and shards 0, 1, 2 and 18
start at 10.8–11.6 min and end at 22.7–24.7 min.

So the gate is two waves, not one: the 854.6 s planned maximum on the live
plan is the *work* inside a shard, while the gate's floor is roughly twice
that, because four shards cannot start until the macOS legs release their
slots. Individual jobs finish inside 15 minutes; the run does not.

## Concurrency: what 3, 4 or 5 staged PRs actually cost

The acceptance clause claims that 4–5 concurrent PRs saturate the runner pool.
That has not happened yet. The maximum number of simultaneous runs observed on
the day is **3**, and the only 3-run overlap was at 21:29–22:00Z
(runs 49166314907, 49168055312, 49169305556), which were still in flight at the
snapshot. The stress case in the clause is untested.

What the data does show is that saturation needs fewer than 4. One run already
occupies 20 of 20 slots during its first wave, so any overlap costs a full
wave:

- Three of the nine contended runs show the cost against a 27.3-minute
  uncontended matrix p50: two runs queued 5.4 and 7.8 minutes for their first
  job, and two contended runs stretched matrix wall to 43.8 and 52.7 minutes.
  In run 49100650960 the slowest shard did not get a slot until 47.4 minutes
  after dispatch.
- In the 21:29–22:00 three-run overlap, the youngest run (49169305556) had 14
  shards parked with no runner at the snapshot, and the oldest was waiting on a
  runner for its `ci gate`.

So the staging budget is doing its job in the ordinary case — seven of nine
runs started within ten seconds — but a single overlapping run, not five,
already pushes a PR past the 5-minute queue budget. The 3-run staging window
is therefore not the binding constraint at current throughput; the 20-slot
pool is. Whether 4–5 staged PRs behave worse than 2 is the part that remains
unmeasured.

## Single-wave repack and amended acceptance (2026-12-15)

The table and arithmetic below are the **2026-12-15 snapshot** (`212 files`,
`15,584.2 s`, `820.3 s` planned maximum). At v1.42.0 the live 19-shard table is
`220 files`, `16,234.7 s`, with an `854.6 s` planned maximum; re-measure before
changing shapes rather than treating the snapshot as current.

The owner's 2026-12-15 decision asked for one wave: at most 20 long jobs with
every job under 900 s, re-measured, and explicitly allowed amending the
acceptance to the measured floor if that cannot be built.

It cannot be built on the live table at that snapshot (212 files, 15,584.2 s):

| Plan | Shards | macOS legs | Long jobs | Max planned shard |
|---|---|---|---|---|
| 15 shards + 5 macOS | 15 | 5 | 20 | 1,039.0 s (17.3 min) — over 900 s |
| 16 shards + 5 macOS | 16 | 5 | 21 | 974.1 s — over 900 s |
| 17 shards + 5 macOS | 17 | 5 | 22 | 916.8 s — over 900 s |
| 18 shards + 5 macOS | 18 | 5 | 23 | 865.8 s (under cap) |
| 19 shards + 5 macOS (live) | 19 | 5 | 24 | 820.3 s (under cap) |
| 20 shards + 5 macOS | 20 | 5 | 25 | 782.3 s (under cap) |

- **macOS cannot fold below five legs under 900 s.** Five completed
  full-matrix runs put the five legs at 3,193–3,972 s total (4 macOS TAP
  medians sum to 3,429 s of test time). The best four-leg balance of those
  medians is 824/830/884/891 s *before* 11–64 s of per-job overhead, so every
  four-leg layout puts at least one job over 900 s. Five is also GitHub's
  concurrent macOS cap (#1093).
- **Ubuntu shards cannot go below 18 under 900 s.** 17 shards plan 916.8 s,
  16 plan 974.1 s and 15 plan 1,039.0 s. 18 plans 865.8 s.
- **18 + 5 = 23 long jobs, still three over the 20-job ceiling**, so the
  two-wave layout survives any count that respects the cap. Reducing 19 to 18
  is a net loss: still three spill jobs and every shard is 45.5 s heavier.
- **The one single-wave shape is 15 shards + 5 macOS = 20 long jobs.** It
  plans 1,039.0 s (17.3 min) per shard, 139 s over the 900 s policy cap, before
  runner variance. The heaviest single file is already 782.3 s, so the
  remaining spread cannot absorb 139 s per shard without splitting test
  content.

The measured single-wave floor is therefore **17.3 min of planned shard work**
(20 long jobs: 15 Ubuntu shards + 5 macOS legs), and the 900 s-compliant floor
is the two-wave count: 23–25 long jobs. Reaching 15 minutes needs the total
shard work to fall below 13,500 s (15 shard slots × 900 s): the live table is
15,584.2 s, so 2,084.2 s (15.4 %) must leave the matrix, the macOS subset must
stop occupying the PR run's slot budget, or the account ceiling must grow.
None of those is a repack.

**Amended acceptance.** #1077's target is the measured floor, not 15 minutes:
the single-wave floor is 17.3 minutes of planned work (15 Ubuntu shards + 5
macOS legs), and 15 minutes is unreachable without cutting at least 2,084.2 s
of shard work or changing the matrix shape. The 900 s per-job cap stays at 15
minutes, so the deployed two-wave 19-shard matrix at p50 27.9 minutes remains
the current shape; any change that brings total shard work below 13,500 s
re-opens the 15-minute target.

## Status of #1077

The original p50 clause (15 minutes) is **amended to the measured floor** as
of 2026-12-15; the measured p50 of the deployed two-wave matrix is 27.9
minutes (n = 9). #1077 stays open until a matrix-shape change or a 13,500 s
work budget is scheduled.

The gap is arithmetic, and it does not close by rebalancing shards again:

- 19 shards plan 15,584.2 s of work in total. With 5 macOS legs holding 5 of
  the 20 slots, 15 slots remain; 15,584.2 s ÷ 15 is 17.3 minutes even in a
  perfect single-wave layout with no queue wait at all.
- A 15-minute ceiling at 15 parallel slots allows 13,500 s of shard work. The
  suite plans 15.4 % more than that, and it grows with every new test file.
- Dropping to 20 long jobs per run while keeping every job under 900 s is not
  reachable: 18 shards + 5 macOS = 23 long jobs, and the 20-job single-wave
  shape needs 1,039.0 s shards.

What would let #1077's 15-minute target close, in order:

1. A matrix-shape change that cuts total shard work to 13,500 s or less, moves
   the macOS subset off the PR run's slot budget, or raises the account's
   20-job ceiling.
2. At least 8 completed PR runs after that change, with p50 dispatch-to-green
   at or under the amended measured floor.
3. At least one window with 4–5 concurrently staged PR runs, to test the
   staging-budget claim rather than assert it.

Until 1 and 2 exist, any p50 quoted against 15 minutes describes the current
two-wave layout, not a reachable target.

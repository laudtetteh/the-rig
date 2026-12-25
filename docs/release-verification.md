# Release verification gates

The hosted CI workflow is authoritative for release verification. A release
candidate is not ready until the complete Bats suite, shell/static checks, the
security gate, and the focused recovery checks are green. GitGuardian remains an
additional hosted secret-scanning gate; it is not replaced by local tooling.

The focused recovery checks cover the public guarantees that must survive
upgrades and interrupted operations:

- session diagnostics redact native provider identifiers;
- private evidence rejects symlinks and unsafe permissions;
- normal runtime resolution does not inspect provider-private SQLite, indexes,
  rollout files, or transcript formats;
- upgrade work is atomic where possible, reports interrupted state, and exposes
  rollback or repair instructions rather than silently continuing;
- logs, manifests, backups, and reports redact secrets and private provider
  state;
- shell syntax and ShellCheck checks pass before a release candidate is cut;
- manifest provenance, stealth status, manifest mode/hash, stale manifest
  entries, and documented upgrade-pattern checks are verified via
  `bin/rig doctor`; keep the documented gate table in `docs/customizing.md`
  synchronized with the current `doctor()` implementation;
- agent-driven callers (`agent-plan`/`agent-upgrade`) get a JSON result with
  exit code 3 on any unresolved conflict, including a future/bogus manifest
  `base_revision`.
- upgrade state retention is quarantine-first and dry-run by default for project
  reports, conflict-run reports, global reports, and backups; conflict-run
  retention keeps the newest run and layer-referenced runs, and `bin/rig doctor`
  reports `upgrade_state_size` as an advisory above 10 MiB per directory with a
  fix hint naming the matching prune verb;
- every completed upgrade-family mutation writes a durable, redacted report
  (`upgrade-reports/YYYYMMDD_HHMMSS_PID.json`), and `agent-plan` writes none;
- `rig upgrade rollback` can undo one completed upgrade from that report, and
  refuses any path edited since, any wrong-type or symlinked destination, any
  path escaping its storage root, and any unverifiable backup.
- post-release single-project pilots classify any `agent-upgrade` exit 3 before
  declaring rollout blocked: true Rig-owned convergence conflict,
  preserve-only/user-owned classification bug, stale/future manifest issue,
  symlink/wrong-type conflict, or unknown/manual investigation. The delegated
  pilot agent stays conservative and does not repair downstream files unless
  explicitly instructed after coordinator classification.

## Required hosted checks

Branch protection requires exactly three contexts:

1. **`ci gate`** — the single aggregate. It needs every matrix, static,
   security, and macOS job in `ci.yml` and fails if any result is not `success`,
   so a shard re-plan cannot change a required check name out from under the
   ruleset. This is the migration path away from pinning weight-bearing names.
2. **`GitGuardian Security Checks`** — the exact reported context name.
3. **`review label gate`** — the fail-closed review/classification label gate.
   It requires `status: reviewed` (never missing or `status: needs review`), a
   matching `Reviewed commit:` record at the head, and the applicable `type:`
   and `area:` labels. The review-label workflow's `rotate review labels` job
   returns pushed/reopened PRs to `status: needs review` and infers missing
   `type:` labels from the conventional title prefix.

The jobs behind the gate are: `classify changed files`; `plan bats shards`;
`bats test suite` (sharded); `bats test suite (shard coverage check)`;
`macOS bash 3.2 portability subset` (one job with five matrix groups:
`install`, `hooks`, `install-d`, `reports`, `recovery`);
`shell and static checks`; `security and recovery gates` (focused path,
symlink, permission, redaction, and upgrade-recovery tests plus gitleaks); and,
in docs mode only, `docs and index checks` (#1079). They are required *through*
`ci gate`, never individually: shard names embed their planned weight
(`bats test suite (shard 3, ~854.4s)` on the 19-shard plan), so a re-plan
changes the name and a rule pinned to it silently stops matching. The macOS
groups are planned from macOS TAP measurements and each finishes in about 11-14
minutes; five is the ceiling because GitHub runs at most five concurrent macOS
jobs per account (#1093).

## Optional nightly reproducibility matrix (#928)

`.github/workflows/reproducibility.yml` is **optional**. It does not run on
`pull_request`, it is not in the required-check list above, and a red cell must
not block an unrelated PR. It runs nightly and on manual dispatch.

It covers 34 installer-level cells: installer version (`previous` release tag,
or `current` HEAD) × tracking mode (`repo`, `local`, `external`, `stealth`) ×
provider set (`claude`, `codex`, `opencode`, `both`, `all`) × customization and
scenario class (`pristine`, one appended customization, one conflicting
rewrite, one `--conflicts=markers` overlap, plus the remaining #928 cells:
`non-overlapping`, `overlapping`, `structural`, `renamed`, `crash`, `global`,
and `rollback`). Each cell
installs the baseline with **that release's own installer**, upgrades with the
installer under test three times, and requires: exit 0, the user customization
preserved, conflicts bounded to at most one artifact, `Updated: 0` and no
review on the second and third upgrades, a byte-identical tree between the
second and third, a clean `rig upgrade rollback --last --dry-run`, and no
stageable report, conflict, or backup path. The `crash` cell instead SIGKILLs
the upgrade mid-copy and requires `install.sh --recover` to clear the journal
before a converging replay; the `global` cell upgrades both global roots under a
throwaway `HOME`; the `rollback` cell confirms a restore and compares the
restored bytes to the report's backup.

What remains manual: path independence across two roots (A4 beyond the one
scheduled pair), the full class × baseline × provider cross product, the
`T0`/`T1`/`T2` fixture tiers, crash injection at the other kill points, and
shared-root locking. The design and the full boundary are in
[`upgrade-reproducibility-matrix.md`](upgrade-reproducibility-matrix.md) §1.1
and §1.2.

Dispatch it before merging a change to `install.sh`, `templates/`, or the
upgrade engine, and after a release tag when the new adjacent pair should be
covered. Do not add it to branch protection until it has a hosted green and a
measured per-job runtime; the required-check list above stays the authority.

## Combined-result gate (#1060, #1077)

A pull request's own checks do not cover the tree produced when a *different*
green PR merges first: on 2026-12-10, #1046 and #1040 each passed CI, both
touched the same generated artifact (the committed Bash-guard snapshot in
`POST_MERGE_WORKFLOW.md`), and the second merge turned `main` red because no run
ever built the combination.

GitHub's merge queue would build that candidate from the current base plus
earlier queued PRs plus the next PR, and `ci.yml` still triggers on
`merge_group` for it. **This repository cannot enable the queue:** the API
rejected the `merge_queue` rule with a 422. The enforced equivalent is the
ruleset's **branches must be up to date** requirement, which forces a fresh run
on the merged-from `main` before any PR can merge, plus the `ci gate` aggregate
on that run. Do not instruct an owner to enable a queue that cannot be created.

The `merge_group` trigger therefore remains dormant until GitHub supports the
rule for this repository; keep it, because the workflow is event-independent
and a future queue needs no code change. `review-label.yml` intentionally does
not run for `merge_group` (no pull-request payload).

## Owner action: verify the ruleset

Branch protection is repository settings, not code. The owner action is:

1. **Settings → Rules → Rulesets → `main`** (ruleset `29257390`): require a pull
   request, require **`ci gate`**, **`GitGuardian Security Checks`**, and
   **`review label gate`**, and require branches to be up to date.
2. Do **not** select individual shard jobs.
3. Confirm on a real PR that `ci gate`, `review label gate`, and GitGuardian
   report and a green, reviewed PR is mergeable.

## Aggregate CI gate (#1077)

Branch protection requires one stable aggregate, **`ci gate`**, plus
**`GitGuardian Security Checks`**, instead of the weight-bearing shard names.
The `ci-gate` job needs every required job (`classify`, `plan-shards`, `test`,
`test-shard-coverage`, `macos-portability`, `static`, `security-recovery`,
`docs-checks`) and fails if any result is not the result its mode requires.
`macos-portability` is one job id whose five matrix legs (#1093) are all
covered by that single `needs` edge; a leg that fails makes the job's result
`failure`, so the gate turns red without a per-group entry.
Shard job names embed their planned weight (`bats test suite (shard 3, ~854.4s)`
on the 19-shard plan), so requiring them directly means a re-plan changes the
name and the rule silently stops matching. `tests/test_ci_gate.bats` derives the
macOS job ids from `runs-on: macos-*` and fails if any of them is missing from
the gate's `needs` or expected-result map, so a new macOS job cannot land
unaggregated.

## Docs-only fast path (#1079)

A pull request whose every changed path is documentation does not run the
19-shard installer matrix (`SHARD_COUNT` was 15 until the #1077 recalibration
on 2026-12-13 re-planned it from hosted measurements). The `classify` job diffs
`origin/<base>...HEAD` with
`git diff --name-only --no-renames` (a full-history checkout, so the diff is
never truncated the way the PR-files API truncates at 3000 entries) and sets
`docs_only=true` only when **every** path is one of:

| Class | Paths |
|---|---|
| Documentation tree | `docs/**` |
| Repository root docs | `README.md`, `CHANGELOG.md`, `PROJECT_BRIEF.md` |
| Licence | `LICENSE` |

The allowlist is explicit, not a glob: a new root-level Markdown file runs the
full matrix until it is added to the `case` in `ci.yml`. Any path under
`templates/`, `installer/`, `tests/`, `.github/`, `.husky/`, `bin/`, `src/`, any
change to `install.sh` or `VERSION`, or any other unlisted file means full.

| Mode | Runs | Skipped |
|---|---|---|
| docs-only | `classify`, `shell and static checks`, `security and recovery gates`, `docs and index checks`, `ci gate` | `plan bats shards`, every shard, `shard coverage check`, macOS subset |
| full | every job above | `docs and index checks` |

`docs and index checks` runs `tests/test_docs_drift.bats`,
`tests/test_docs_currency_gate.bats`, and a completeness check that every
tracked `docs/**/*.md` file has a row in `docs/INDEX.md`.

`ci gate` encodes the expected result for every job in both modes. In docs mode
the matrix, coverage, and macOS jobs must be `skipped` and the five fast-path
jobs must be `success`; in full mode every job must be `success` and the docs
job must be `skipped`. Any skipped shard outside docs mode fails the gate, so a
misclassification or a broken classifier output (empty is read as full) cannot
produce a false green. Only `pull_request` can be docs-only: `main` pushes and
`merge_group` candidates always get the complete matrix.

The ruleset is unchanged: `ci gate` remains the only required CI context, so a
mode switch does not change a required check name. `tests/test_ci_docs_classifier.bats`
extracts the real classifier script from `ci.yml` and seeds mixed-path diffs;
`tests/test_ci_gate.bats` drives the real aggregate script in both modes.

Rules for any test change:

- Every new `tests/*.bats` file gets a measured weight in
  `tests/.ci-shard-weights.json` or `tests/.ci-shard-weights.d/<file>.json` in
  the same PR. The planner refuses without one.
- No shard may exceed 15 minutes of planned weight. If a file would push a shard
  over, split it at `@test` boundaries (move blocks verbatim, lift helpers into
  the header); never weaken, skip, or move a test out of the matrix.
- Re-measure from a completed hosted run (`tests/measure-ci-timings.py`), not
  from a guess. A provisional local weight records that fact and is replaced by
  the first green per-file TAP timing.
- A `SHARD_COUNT` change re-plans the matrix, updates the docs, and is validated
  by `tests/test_ci_shard_planner.bats`; the aggregate gate keeps the required
  check stable across that change.
- `tests/test_ci_gate.bats` fails if the aggregate stops needing a required job,
  stops using `if: always()`, or stops failing on a non-success; it also fails
  if a `runs-on: macos-*` job is not in the gate's `needs`/result map, if the
  required check name is not exactly `ci gate`, or if the macOS subset list
  drops, duplicates, or exceeds five test-file groups.

## Gate wall time (#1077)

The gate's cost is measured separately from its definition, in
[`ci-performance.md`](ci-performance.md). After the 19-shard recalibration
(#1104) a PR-triggered run measured p50 27.9 minutes dispatch-to-green with a
p50 queue wait of 0.1 minutes: the time is inside the matrix, not in front of
it. The limiting factor is the 20-job account concurrency ceiling against 19
shards plus 5 macOS legs, not shard balance.

On 2026-12-15 the owner decision amended #1077's acceptance to the measured
floor after a single-wave repack was shown not to fit under the 900 s per-job
cap (`SHARD_COUNT` stays 19; then-live snapshot 212 files, 15,584.2 s; at v1.42.0 220 files, 16,234.7 s, 854.6 s max): macOS cannot fold below
five legs under 900 s (best four-leg balance 824–891 s of test time before
job overhead; observed five-leg totals 3,193–3,972 s), Ubuntu shards need at
least 18 under the cap (18 plan 865.8 s; 17 plan 916.8 s), and 18 + 5 = 23
long jobs still exceeds the 20-slot ceiling. The only single-wave shape, 15
shards + 5 macOS = 20 long jobs, plans 1,039.0 s (17.3 min) per shard, 139 s
over the 900 s cap. The amended acceptance is the measured floor: 17.3 minutes
of planned single-wave work, or the deployed two-wave shape's measured p50,
with 15 minutes reachable only by cutting total shard work below 13,500 s
(from 15,584.2 s at that snapshot; 16,234.7 s at v1.42.0), moving the macOS subset off the PR slot budget, or raising
the account ceiling. Do not re-plan weights to chase the old number without
reading the measurement first.

## Downstream upgrade policy classes (issue #564)

Narrow convergence tests once passed while every generic customized Rig-owned
file still refused, and no gate exercised a *historical* downstream state. A
v1.29.0 rollout then stopped on a real project whose 16 customized Rig-owned
files were tracked only in the legacy flat manifest — a shape no test covered.

A release that touches upgrade behaviour, the report schema, rollback, or
installer mutation paths must therefore keep these fixture classes green. One
fixture per class, not an unbounded matrix:

| Policy class | Fixture |
|---|---|
| Historical base, legacy flat manifest, no provenance | `tests/test_upgrade_historical_base.bats` |
| Convergence and true-conflict refusal | `tests/test_convergence_engine.bats` |
| Durable report schema and redaction | `tests/test_upgrade_reports.bats`, `tests/test_upgrade_reports_part2.bats` |
| Completed-upgrade rollback and its refusals | `tests/test_upgrade_rollback.bats`, `tests/test_upgrade_rollback_part3.bats`, `tests/test_upgrade_rollback_part2.bats` |
| Agent contract: zero-write plan, exit 3, stealth idempotence | `tests/test_upgrade_agent_contract.bats` |
| Stealth/external manifest layouts, wrong-type and symlink refusal | `tests/test_stale_manifest_layouts.bats` |
| Mutation scope confinement during upgrade prepare | `tests/test_upgrade_prepare_mutation_scope.bats` |
| Interrupted transaction recovery (`install.sh --recover`) | `tests/test_upgrade_recovery.bats` |

Two properties of the historical-base fixture class are load-bearing:

- **CI must fetch tags.** The resolver proves a merge base by matching the
  manifest's recorded hash against template content at release tags. A default
  shallow checkout has no tags, so the resolver refuses, convergence silently
  degrades to refuse-always, and these tests pass locally while failing in CI
  for an unrelated reason. The Bats job sets `fetch-depth: 0` for this.
- **A live/adversarial pilot is still required** for releases in this area.
  Automatic convergence has a real ceiling: on the downstream-pilot blocker it
  resolves 5 of 16 files, with the other 11 genuine overlapping edits reported
  per hunk. "Some files still refuse" is the designed outcome, not a failure —
  but it means a pilot, not a green suite, is what tells you a rollout will
  land.

Before opening a release PR, run the focused Bats file locally and review the
complete staged diff. Hosted CI and GitGuardian, not a partial local run, are
the authoritative release gates.

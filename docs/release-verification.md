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

The required checks are:

1. `plan bats shards` — builds the weighted shard matrix.
2. `bats test suite` — complete `bats tests/` coverage, sharded.
3. `bats test suite (shard coverage check)` — verifies every `tests/*.bats`
   file was claimed by some shard. Sharding's own failure mode is a file
   silently belonging to no shard and therefore never running.
4. `macOS bash 3.2 portability subset` — checks the selected installer, command,
   hook and CLI paths on macOS's stock Bash. Runs as two parallel matrix groups
   (`install`, `hooks`) so the subset does not become the workflow's critical
   path; every file in the subset belongs to exactly one group.
5. `shell and static checks` — Bash syntax, Python compilation, ShellCheck, and
   whitespace/error checks.
6. `security and recovery gates` — focused path, symlink, permission,
   redaction, and upgrade-recovery regression tests plus gitleaks.
7. GitGuardian — hosted secret scanning for the repository and pull request.
8. `ci gate` — the single aggregate check required by branch protection. It
   needs every job above and fails if any result is not `success`, so a shard
   re-plan cannot change a required check name out from under the ruleset.

If an upgrade is interrupted by a failed write, permission error, process exit,
or disk-full condition, the operator must preserve the failure output, inspect
the generated summary and backup state, and use the documented repair or
rollback path. A rerun is acceptable only after the interrupted state is
resolved and the result is idempotent. Do not delete backups or manifests as a
shortcut around a conflict.

## Optional nightly reproducibility matrix (#928)

`.github/workflows/reproducibility.yml` is **optional**. It does not run on
`pull_request`, it is not in the required-check list above, and a red cell must
not block an unrelated PR. It runs nightly and on manual dispatch.

It covers 26 installer-level cells: installer version (`previous` release tag,
or `current` HEAD) × tracking mode (`repo`, `local`, `external`, `stealth`) ×
provider set (`claude`, `codex`, `opencode`, `both`, `all`) × customization class
(`pristine`, one appended customization, one conflicting rewrite). Each cell
installs the baseline with **that release's own installer**, upgrades with the
installer under test three times, and requires: exit 0, the user customization
preserved, conflicts bounded to at most one artifact, `Updated: 0` and no
review on the second and third upgrades, a byte-identical tree between the
second and third, a clean `rig upgrade rollback --last --dry-run`, and no
stageable report, conflict, or backup path.

What remains manual: path independence across two roots (A4), the rest of the
customization taxonomy (hunk-level `overlapping`, `structural`, `renamed`),
`--conflicts=markers`, crash injection at kill points, the global layer, and the
rollback restore itself. The design and the full boundary are in
[`upgrade-reproducibility-matrix.md`](upgrade-reproducibility-matrix.md) §1.1.

Dispatch it before merging a change to `install.sh`, `templates/`, or the
upgrade engine, and after a release tag when the new adjacent pair should be
covered. Do not add it to branch protection until it has a hosted green and a
measured per-job runtime; the required-check list above stays the authority.

## Merge queue: gate on the combined result (#1060)

These checks cover a pull request's own head. They do not cover the tree
produced when a *different* green PR merges first: on 2026-12-10, #1046 and
#1040 each passed CI, both touched the same generated artifact (the committed
Bash-guard snapshot in `POST_MERGE_WORKFLOW.md`), and the second merge turned
`main` red because no run ever built the combination. A red `main` then blocks
every open PR until a follow-up lands.

`ci.yml` therefore also triggers on `merge_group`. With a merge queue enabled,
GitHub builds a candidate from the current base plus earlier queued PRs plus the
next PR, emits `merge_group`, and runs the same `plan bats shards` → shard →
shard-coverage → macOS → static → security matrix on that candidate. A candidate
that fails is dropped from the queue instead of reddening `main`. The workflow
has no `paths:` filter and no event-name conditions, so a candidate always gets
the complete matrix rather than a diff-derived subset; the shard planner is
event-independent and plans from the full `tests/*.bats` inventory.

`review-label.yml` intentionally does **not** run for `merge_group`. It reads
labels from a pull request, and a merge group is a merge commit with no
`pull_request` payload; the review label is a property of the PR and was already
checked there. Do not add it to the queue's required checks.

### Owner action: enable the queue on `main`

The repository cannot turn this on for itself — branch protection is repository
settings, not code. An owner must, after this workflow is on `main`:

1. Open **Settings → Rules → Rulesets → New ruleset → New branch ruleset** (or
   **Settings → Branches → Add branch protection rule** for a classic rule) and
   target `main`.
2. Enable **Require a pull request before merging**.
3. Enable **Require status checks to pass** and select **`ci gate`** — the
   aggregate job in `ci.yml` — plus `GitGuardian` at PR level. Do **not** select
   the individual shard jobs: their names embed their planned weight and drift on
   every re-plan. Do not select `review label gate`: it does not run for
   `merge_group`, so the queue would wait for a check that never reports.
4. Enable **Require merge queue**, choosing the merge method (squash, merge, or
   rebase), the maximum number of PRs per group, and a check timeout. Groups
   larger than one run the earlier queued PRs in the combined candidate, which
   is the cross-PR coverage this gate exists for.
5. Save, then confirm on a real PR: choose **Merge when ready**, and check that
   the queue run appears under `gh-readonly-queue/main/pr-<n>-<sha>` with the
   full matrix, not just the PR's checks.

The required list has three naming traps: weight-bearing shard names, GitGuardian on `merge_group` refs, and `review label gate`. Shard checks are named with their
planned weight (`bats test suite (shard 3, ~693.7s)`), so a re-plan that changes
the shard count or any weight changes the name and a rule pinned to it silently
stops matching — this is why `ci gate` exists as the single stable aggregate;
select it, not the shard names. Confirm that GitGuardian reports on
`merge_group` refs before requiring it for the queue; if it does not, keep it
required on pull requests and leave it out of the queue's set, or every
candidate waits for a check that never reports. Never
select `review label gate` for the queue: it is intentionally not triggered for
merge groups.

Until step 5 succeeds, nothing has changed: the trigger alone tests candidates
only if a queue produces them.

## Aggregate CI gate (#1077)

Branch protection requires one stable check, **`ci gate`**, instead of the
weight-bearing shard names. The `ci-gate` job needs every required job
(`plan-shards`, `test`, `test-shard-coverage`, `macos-portability`, `static`,
`security-recovery`) and fails if any result is not `success`. Shard job names
embed their planned weight (`bats test suite (shard 3, ~693.7s)`), so requiring
them directly means a re-plan changes the name and the rule silently stops
matching.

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
  stops using `if: always()`, or stops failing on a non-success.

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
| Durable report schema and redaction | `tests/test_upgrade_reports.bats` |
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

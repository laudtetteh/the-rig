# Upgrade reproducibility matrix (#928)

Status: **design specification. Not implemented.** This document defines the CI
matrix that makes upgrade behaviour provable across versions, tracking modes,
provider sets, and customization classes. It is the contract the implementation
lane follows, and the place to look before changing a case, an assertion, or the
required-check list.

Scope of this slice: the matrix only. The operator runbook
(`docs/upgrade-runbook.md`) and state retention are separate #928 slices owned by
other lanes. Nothing here changes product code, and none of these cases exist in
CI yet.

Basis: `main` @ `a410ddf`, `VERSION` 1.35.0. The [epic #916](https://github.com/laudtetteh/the-rig/issues/916)
plan (`rig-916-upgrade-epic-plan.md`) is a maintainer document under
`$RIG_DIR/docs/` and does not ship in this repository; the parts that constrain
this slice are restated inline in
[§7](#7-sequencing-what-lands-now-and-what-waits).

---

## 1. What the matrix has to prove

Upgrade has four failure modes that unit tests miss because they only appear
across a version boundary:

1. **Non-convergence.** An upgrade finishes "successfully" but a file it should
   have updated is still on the old revision, so the next upgrade keeps
   re-updating it or the project silently runs old behaviour.
2. **Instability.** A second upgrade with no upstream change does more work, or
   produces a different tree, than the first.
3. **Path dependence.** Two projects installed from the same inputs are not
   byte-identical, so "it worked on my machine" is untestable.
4. **Evidence leakage.** A run's local rollback/report/backup evidence becomes
   stageable in the user's repository, so the next commit contains it.

The matrix turns each into one assertion ([§3](#3-assertions)). The remaining
requirement is ergonomic: when a case fails, the report must name the axes, not
say "the upgrade failed" ([§5.5](#55-failure-reporting)).

| Claim | Assertion | Passes on `main` today? | Blocked by |
|---|---|---|---|
| Converges | A1 | As "no byte-changing action remains": yes (§6.4). As "the classifier reports nothing": no, and that spelling is vacuous | `#924` only for the `rig plan` spelling |
| Idempotent | A2 | Yes for the covered paths; not asserted across the axis product | — |
| No evidence stageable | A3 | Reports yes; **backups no** in repo/local/external (§6.1) | backup ignore defect |
| Path independent | A4 | Normalization designed and reproduced; unproven until the first case | `#924` for the plan hash half |
| Failure names the case | A5 | Not applicable until the matrix exists | — |

---

## 2. Axes and sampling

The full product is `3 install × 2 target × 4 tracking × 4 provider × 5 class =
480` cells (600 if `none` is treated as a fifth provider set). That is not
schedulable inside the shard budget, and most of it is duplicate code-path
coverage. Each axis is therefore **sampled by distinct code path**, not by
exhaustiveness: a value earns cells only if it changes which branch of
`install.sh` executes.

Three units are used throughout, and they are not interchangeable:

- A **cell** is one point in the axis product — a row of the sampling tables.
- A **case** is a cell the matrix actually executes against one project root. A
  case carries an id, an expected outcome, and (when it fails) a `case.json`.
- A **run** is one installer invocation. Most cases are 3 runs (merge baseline,
  upgrade under test, second no-op apply). A4 cases are **2 runs per root at two
  roots**, so they add runs without adding cases.

Out of scope for this matrix, by decision rather than oversight:

- **The global layer.** Every cell here is `--project-only`. Global upgrades have
  a different root, a different lock (`#926`), and no customization classes.
- **Rollback.** `rig upgrade rollback` has its own suites; the matrix asserts the
  backup *paths* are not stageable, not that rollback restores them.
- **Crash recovery at injected kill points.** That is `#926`'s test surface; the
  matrix would duplicate it at much higher cost.
- **`--conflicts=ask`.** Needs a pty, and agent mode never prompts.

### 2.1 Install version (baseline)

| Value | Tag | Why it is in the sample |
|---|---|---|
| `L` — oldest carried | `v1.27.1` | The support floor named by `#930`/`#942`: the real pilot installs that motivated nearest-base and stale-carry. Also the pre-split global brain era `#925`'s first migration must cross. |
| `A` — adjacent | newest tag minus one (`v1.34.1` today) | The single most common upgrade: last release to HEAD. Cheapest cell, highest traffic. |
| `N` — latest release | newest tag (`v1.35.0` today) | Distinguishes "upgrade to unreleased HEAD" from "upgrade to a released tag"; catches resolver behaviour that assumes the target and baseline are both tags. |

The `L` tag is the matrix's support-window claim in executable form. If the
project stops supporting 1.27.1, delete the `L` cells in the same change that
moves the documented floor — never leave a green cell that tests a version
nobody supports, and never leave a red cell whose product answer is "won't fix".

### 2.2 Target version

| Value | Meaning |
|---|---|
| `HEAD` | The tree under test (PR merge commit, or `main`). Its `VERSION` may be an unreleased bump; case ids record `VERSION+shortsha`. |
| `tag` | The newest release tag at the time of the run. Only the nightly run uses it, and only with `A`/`L` baselines. |

Target must be `>=` baseline. A downgrade is undefined until `#925` decides a
state-schema refusal contract, so no cell exercises it; that is deliberate, not
an oversight.

### 2.3 Tracking mode

| Value | Distinct path it covers | Sampled on |
|---|---|---|
| `repo` | `.rig/` tracked; reports under `.rig/`; backups at project root | every class |
| `local` | `.rig/` via `.git/info/exclude`; same roots, different git visibility | `none`, `structural`, a `paths` pair |
| `stealth` | RIG_DIR outside the checkout; ignored adapter paths; `.rigpath` written | `none`, `non-overlapping`, `overlapping`, a `paths` pair |
| `external` | explicit `--rig-dir` outside; `.rigpath` written; different backup base | `backup-ignore` on PR; every class nightly |

`local` and `repo` are sampled separately because A3 is about git visibility: a
backup path that is ignorable in one mode may be stageable in the other.
`stealth` and `external` are sampled separately because `external` can be a
plain directory inside another checkout, which is the configuration where a
wrong root silently writes into the user's repo.

### 2.4 Provider set

Values are `claude`, `codex`, `opencode`, `all`, plus `none`. The selectable sets
come from `install.sh`'s selector grammar; provider capabilities come from
[`installer/opencode-capabilities.json`](../installer/opencode-capabilities.json).
Neither is re-listed in the matrix (#933).

| Sampled | Cells | Why |
|---|---|---|
| `claude` | every class | Control: one provider, `settings.json` merge only. |
| `codex` | `none`, `structural` | Generated skill family + `config.toml` merge. |
| `opencode` | `none` | Project-tier-only delivery; global selection must refuse. |
| `all` | `none`, `structural` | Mixed: `settings.json` + TOML + generated command/skill families in one run. |
| `none` | nightly `none` | Install mechanics with no agent selected; cheap negative control. |

### 2.5 Customization class (the shard dimension)

This is the axis that mostly determines the job a case runs in, and the axis a
failure most needs to name.

| Class | Fixture state before the upgrade |
|---|---|
| `none` | Fresh install, no user edit. The control. |
| `non-overlapping` | User added lines to a text artifact at a location the incoming release does not touch. Must converge with no conflict. |
| `overlapping` | User edited a line the incoming release also changes. Must apply every non-conflicting hunk, keep the user's side on the overlap, and report exactly that conflict. |
| `structural` | User changed one key in a structured file (`settings.json`, `.codex/config.toml`, command frontmatter) where the release changes other keys. Must apply every other key. |
| `renamed` | User customized an artifact whose path the release renames: one table rename (`/task` → `/rig-task`) and one unmatched-content rename carried by lineage. Must land on the successor and preserve the old path. |

### 2.6 The PR case set

`L`/`A`/`N` are the three baseline tags, `T1` the full-template fixture, `T2`
the real-tag fixture ([§4.1](#41-fixture-tiers)). Cases are split by **expected
outcome**, because a job cannot be required if one of its cases is expected to
fail ([§5.1](#51-workflow)):

**Required cases — green on `main` today (19)**

| Job | Cases | Composition |
|---|---|---|
| `class:none` | 7 | `L`,`A`,`N` × `repo`; `A` × `local`; `A` × `stealth`; `A`×`repo` `T1`; `A`×`repo` `T2` |
| `class:non-overlapping` | 3 | `A` × `repo`,`stealth`; `A`×`repo` `T1` |
| `class:overlapping` | 7 | `L`,`A`,`N` × `repo`; `A` × `stealth`; `A`×`repo` `--conflicts=markers`; `A`×`repo` `T1`; `A`×`repo` `T2` |
| `paths` | 2 | A4 pairs at two absolute roots: `repo` and `stealth`, `A` → `HEAD`, `non-overlapping` |

**Promotion-pending cases — build now, required after one hosted green (12)**

| Job | Cases | Composition |
|---|---|---|
| `class:structural` | 5 | `A` × `repo`,`local`; `N` × `repo`; `A`×`repo` `T1`; `A`×`repo` `codex` |
| `class:renamed` | 3 | `L`,`A` × `repo`; `A`×`repo` `T1` |
| `providers` | 4 | `A`×`repo`×`codex`,`opencode`,`all` (`none` class); `all`×`structural` |

**Expected-red cases — advisory job, one named issue each (3)**

| Case | Why it fails today | Issue |
|---|---|---|
| `non-overlapping/A/repo/claude/retarget` | slug/base-branch retarget does not converge (§6.2) | `#963` |
| `backup-ignore/repo` | `.rig-backup/` is stageable (A3b, §6.1) | TBD, filed before the job lands |
| `backup-ignore/external` | same, `external` mode (A3b, §6.1) | TBD, filed before the job lands |

A3b is *not* asserted inside the class jobs. It fails today in `repo`, `local`,
and `external`, so asserting it per-case would make every required job red on
day one; it lives only in the two dedicated `backup-ignore` cases until the
ignore fix lands, then joins the class jobs. The L cases are expected-green:
reproduced against a real `v1.27.1` tree, one customization converges with
`converged-partial`/review on the first apply and a clean second apply (§6.3).

Total: **34 cases, 36 root-executions** (the two `paths` cases run at two
roots). Adding a case
requires the measured runtime of the job it joins and one sentence naming the
code path it covers that no existing case covers. Deleting one requires the same,
inverted — a case is the only evidence for its claim.

The nightly run adds: `L`,`N` → `tag` real-tag cases for every class;
`external` across all classes; `opencode`/`all` across all classes; the
`--no-tags` LTS variant once `#925` lands; and `none` provider. Nightly is where
coverage grows; the PR set stays fixed so its cost stays predictable.

---

## 3. Assertions

Every case runs the same five checks, plus the two supporting invariants at the
end of this section. A case that cannot run one fails; it is never partially
green.

### A1 — Plan is empty after apply

"Empty" means **no action would change a byte on the next run**. It does not mean
"the classifier has no rows", and the difference is not academic — see §6.4.

Run the read-only classifier after the upgrade, then confirm the emptiness from
the apply side:

- **Classifier (today):** `install.sh --project-only --project-agent <set>
  --target <p> --project-name <n> --tracking <mode> --strategy agent-plan` —
  JSON on stdout, no writes. Read `summary` and `conflicts`, not only the
  per-artifact classifications.
- **Apply-side pass (always):** the **second, no-op apply** — the same run A2
  uses as its idempotence check, not the upgrade under test — exited 0, printed
  `RIG_UPGRADE_REVIEW_REQUIRED=0`, and its report journal contains zero
  operations. The upgrade under test legitimately prints `1` for an `overlapping`
  case; using it here would make every conflict case fail A1 by construction.
  `write_upgrade_report` writes nothing when the run changed no bytes, so "no
  report file, or a report whose operation list is empty" is the durable
  evidence that the applied work is finished. This is the check that cannot be
  satisfied vacuously.
- **Classifier pass:** exit 0, `conflicts == []`,
  `summary.updated == summary.merged == summary.removed_obsolete == 0`, with no
  `converged-partial`, `skipped-customized`, `skipped-conflict`,
  `skipped-backup-failed`, or `skipped-replacement` row. `converged` and
  `carried_forward` counts are recorded but do **not** fail the case on their
  own, because a customized-but-converged file is re-reported on every run and
  produces identical bytes (§6.4). `user-owned-preserved` and
  `user-owned-untracked` rows are expected (project-owned files the installer
  must not take over) and never fail A1.
- **After `#924`:** `rig plan --json` and the actionable set is empty. The
  harness hides the spelling behind `tests/version-matrix/plan-probe.sh`, which
  uses `rig plan` when the verb is present and otherwise falls back to
  `--strategy agent-plan`, and records which one it used in the case record. The
  matrix must not need a rewrite when `#924` merges; it must also not report a
  `#924` regression as "plan probe unavailable".
- **Accepted `L` outcomes:** the **upgrade under test** of an `L` case
  legitimately reports one `converged-partial` with review required; the second
  apply and the classifier must not (§6.3). The first install also leaves
  `user-owned-preserved`/`user-owned-untracked` rows.
  Those are passes (§6.3). `no trusted historical base` is **not** an accepted
  outcome for the fixtures this matrix uses; if it appears, the case fails and
  names the path.

### A2 — Apply is idempotent

Apply the same target twice with no upstream change in between. The second
apply is also A1's apply-side evidence.

- **Pass:** the second run exits 0, `RIG_UPGRADE_REVIEW_REQUIRED=0`, its report
  journal contains no `created`/`modified`/`deleted`/`mode-only` operation
  (usually: no report at all), and the tree digest from A4 is unchanged.
- A third run must also be a no-op, which catches a "stabilises after two runs"
  bug that a two-run check cannot see.
- **Not** an idempotence failure: the backup and preflight-snapshot directories
  a no-op run still writes (measured: ~124 files per run, §6.4). Bounding them is
  retention's job. What must be empty is the *operation* list.

### A3 — No report, conflict, or backup path is stageable

A case must first **force** evidence to exist, or the assertion passes
vacuously.

**Forcing step.** Delete one Rig-owned file that the *baseline* installed and the
target still ships at the same path. Do not hardcode the path: `v1.27.1` installs
`.claude/commands/task.md`, while `A`/`N`/`HEAD` install
`.claude/commands/rig-task.md`, so deleting `rig-task.md` on an `L` case creates
no operation and no report. Derive the path from the baseline tier's
`.rig-manifest`: pick the first owned `.claude/commands/*.md` entry that also
exists in the target template set, and assert the choice is non-empty. That
intersection is non-empty and verified for the current pair — `rig-gaps.md`,
`rig-help.md`, `rig-propose.md`, `rig-status.md`, `rig-upgrade.md` exist in both
`v1.27.1` and `HEAD`.

**Evidence discovery.** Do not hardcode the backup roots either; they differ by
tracking mode (reproduced on `main` @ `a410ddf`):

| Mode | Transaction journal while running | Finalized backups | Preflight snapshots |
|---|---|---|---|
| `repo`, `local` | `<TARGET>/.rig/.rig-backup/.in-progress` | `<TARGET>/.rig-backup/<ts>_<pid>` | `<TARGET>/.rig-backup/preflight-snapshots/<ts>` |
| `stealth`, `external` | `<TARGET>/.git/.rig-backup/.in-progress` | `<RIG_DIR>/.rig-backup/<ts>_<pid>` | `<RIG_DIR>/preflight-snapshots/<ts>` |

The harness therefore enumerates every directory named `.rig-backup` under the
target (including inside `.git/`), under `$RIG_DIR`, and under the external root,
and applies the same assertion to each. A mode that gains a new root is covered
without a doc change.

**Journal lifecycle.** A successful upgrade *renames* `.in-progress` to
`<ts>_<pid>`; after a passing run there is no `.in-progress` left. So:

- assert `git check-ignore -q <base>/.rig-backup/.in-progress/x` for every
  discovered base that lives inside the worktree but outside `.git/` (Git never
  stages paths under `.git/`, so a `stealth`/`external` journal there is exempt by
  construction, not by ignore rule);
- assert no `.in-progress` directory remains after a successful run;
- leave "a *failed* run leaves `.in-progress` and it must never be pruned" to
  `#926` and retention — this matrix never injects a failure.

Then, in the target repository:

```bash
git -C "$target" add -A
git -C "$target" diff --cached --name-only
git -C "$target" check-ignore -q .rig/upgrade-reports/x.json
git -C "$target" check-ignore -q .rig/upgrade-conflicts/x.json
```

- **Pass (`A3a`):** for `repo`/`local`, the staged list contains no
  `upgrade-reports/` or `upgrade-conflicts/` path in any position and both
  `check-ignore` calls exit 0. For `stealth`/`external`, the report and conflict
  directories live outside the checkout, so the assertion is the stronger one:
  no staged path is outside the project at all, and no report directory appears
  inside it. The report path must also still be printed by the run — being
  unstaged is not the same as being undocumented.
- **Pass (`A3b`):** for every discovered backup base, no contained path appears
  in the staged list, and `git status --porcelain` shows no untracked backup
  directory.
- This asserts only. It does not re-plan the ignore entries (#903, #920, #919
  shipped those); a missing entry is a product bug, fixed in product code.
- **Status: `A3b` is red today in `repo`, `local`, and `external`; `stealth` is
  clean** — see §6.1. Splitting the assertion is what lets the green half be
  enforced now while the red half is a named blocker rather than a weakened
  check.

### A4 — Identical inputs produce an identical tree

Run the same case twice, in two different absolute roots (and different parent
directory names), and compare a canonical digest:

```
for each file (regular, non-excluded):
  bytes  := file content with every occurrence of <TARGET> replaced by "<TARGET>"
            and every occurrence of <RIG_DIR> replaced by "<RIG_DIR>"
  record := "<mode & 0777>\0<relpath>\0<sha256(bytes)>"
digest   := sha256 over records sorted by relpath, LC_ALL=C
excluded := .git/, every discovered .rig-backup base (A3), upgrade-reports/,
            upgrade-conflicts/, session/identity files
```

Normalization, not an allowlist, is the mechanism. Installing the same tree into
two roots today differs in exactly two files (reproduced on `main` @ `a410ddf`):

| File | Difference | Resolution |
|---|---|---|
| `.claude/settings.json` | every hook command embeds the absolute target | normalized: `<TARGET>` in the digest |
| `.rig/install-targets.json` | `project_root` is absolute | normalized: `<TARGET>` in the digest |
| `.rigpath` (stealth/external) | records the absolute RIG_DIR | normalized: `<RIG_DIR>` in the digest |

Normalizing is deliberate: allowlisting `settings.json` would hide a real
content difference in the most security-relevant file in the tree. After
normalization the bytes must be identical, or the case fails **and names the
file**.

The digest includes the mode because 18 files in a fresh install are executable
and a cross-root permission difference is a real reproducibility defect that a
content-only hash cannot see. A2 additionally catches a same-root mode-only
change through the report's `mode-only` operation.

The session/identity directory is the one true exclusion (random ids and
timestamps), and shrinking it requires an issue. Reports, conflict reports, and
backup directories are also excluded from the digest because they are run-local
evidence — A3 is what proves that evidence cannot leak.

After `#924`, A4 also compares the plan JSON from the two roots. The plan hash
must be canonical over relative paths and input digests only (epic acceptance),
which is what makes the two-machine claim testable at all.

### A5 — A failure names the case

Every test title is the case id:

```
[overlapping] v1.34.1->HEAD repo claude (overlapping/v1.34.1-HEAD/repo/claude/default)
```

- The harness writes `case.json` next to the failing run with the axes, exact
  argv, env, exit codes, the plan JSON, and report/conflict/backup paths.
- On failure it prints `::error title=<case-id>::<first failing assertion>` so
  the GitHub annotation names the case, and appends the same to
  `$GITHUB_STEP_SUMMARY`.
- No aggregated "upgrade failed" line is permitted anywhere in the harness. A
  helper that swallows a status and returns 0 is the one defect that makes the
  whole matrix dishonest.
- A skipped `@test` is only legal with an issue number in the reason
  (`#925: no-tags migration chain`), and the case must appear in `cases.json`.
  `expect: "red:<issue>"` is preferred, because it asserts the expected failure
  instead of not running anything.

### Supporting invariants

- **A6 — Hermetic:** the case must fail if it reaches the network or a
  credential. `HOME` is a temp dir, `GIT_CONFIG_GLOBAL` is a temp file,
  `GIT_ALLOW_PROTOCOL=file`, and `gh`, `curl`, `claude`, `codex`, `opencode` are
  stubs on `PATH` that exit 77 if called. `TZ=UTC`, `LC_ALL=C`, `NO_COLOR=1`,
  `CI=1`, stdin `/dev/null`.
- **A7 — Plan/apply agreement (after `#924`):** every action in the plan appears
  in the apply report and nothing else does. Until then, this is covered by the
  existing `test_upgrade_agent_contract.bats` parity tests and is not duplicated.

---

## 4. Fixtures

### 4.1 Fixture tiers

| Tier | What it is | Cost per case (local upper bound) | Proves | Does not prove |
|---|---|---|---|---|
| `T0` minimal synthetic | Three-tag git repo built from this checkout's `install.sh` + `installer/` + ~10 template files. Each tag carries the **modeled baseline shape** of those fixtures (old command names/bodies, process text, pre-split brain artifacts), not just a rewritten `VERSION`. | ~35 s | The current convergence/merge code against modeled historical file shapes. Breadth. | Anything about a real historical installer or the real historical file set. |
| `T1` full-tree synthetic | Same three tags with `templates/project/` copied whole and the same per-tag fixture shapes | ~300 s (install 99–125 s, upgrade 69 s, plan 40 s) | The real current file set (100 files fresh, 223 after upgrades+backups), provider generation, fidelity. | Historical drift beyond the fixtures each tag models. |
| `T2` real tag | `git archive <tag>` from the CI checkout (`fetch-depth: 0`), run its own `install.sh` | ~300 s | Real historical tree **and** real historical installer. Anti-drift. | Nothing it does not run. |

**What the synthetic tiers do and do not prove.** `T0` and `T1` always run the
*current* `install.sh`, `installer/`, and generators — only the fixture artifacts
change between their tags. They therefore prove "today's code converges the file
shapes a release shipped", which is the code under change. They cannot prove
"an old installer produced this baseline" or "today's resolver understands a real
old tree", because the tree is synthetic and its `install.sh` is current. `T2` is
the only tier that proves historical behaviour; that is why every class keeps a
`T2` case in the nightly set and `none` and `overlapping` keep one on every PR.

The `T0`/`T1` split is the existing pattern from
`tests/test_upgrade_partial_convergence_920.bats` and
`tests/test_upgrade_rename_carry_forward_927.bats`; reuse their `_write_release`
shape rather than inventing a third one. Those files rewrite fixture content per
tag (`old`, `drift`, `renamed`), which is the property the matrix's builder must
keep — a recipe that only rewrites `VERSION` builds three identical trees and
tests nothing about drift.

### 4.2 Tag construction

1. `cp install.sh VERSION`, `cp -R installer`, then the tier's template subset.
2. Write the tag's **fixture shape**, then commit and tag `v<version>`. At
   minimum the builder must model, per tag: the command name set (`task.md` for
   `L`; `rig-task.md` for `A`/`N`/`HEAD`), one text artifact whose body changes
   between `A` and `N`, and the pre-split global brain artifact `#925` migrates.
   A tag that differs only in `VERSION` is a builder bug, and the fixture
   self-check in §4.3 fails it.
3. The baseline install runs `--strategy merge` against the baseline tag — a
   fresh install, never an upgrade. `write_upgrade_report` refuses to write for a
   run with no prior manifest, so a merge baseline cannot satisfy A3 by accident;
   the upgrade under test is always the second run.
4. The `HEAD` target is the working tree under test — no tag, no commit needed.
   The case id uses `VERSION+shortsha` computed from the checkout, so two PRs a
   day apart produce distinguishable ids.
5. Tags must be local-only: `git init`, no remote, no `git fetch`.

### 4.3 Fixture drift guards

The epic's named risk is a green matrix against a stale copy. Four checks, all
cheap:

1. **Helper completeness.** The build script derives its file list from
   `git ls-files install.sh VERSION installer/` plus `templates/project/bin/*`
   plus an explicit template allowlist. A test asserts every path in
   `git ls-files installer/` exists byte-identically (`sha256`) in every
   synthetic tag. A new `installer/*.py` that the fixture omitted fails here
   instead of turning a case red for the wrong reason.
2. **Tag non-identity.** Every baseline pair must differ in at least one fixture
   artifact's bytes and in the command-name set. A tag set that differs only in
   `VERSION` fails, which is exactly the defect a "rewrite VERSION" builder
   produces.
3. **Installed-set containment.** The paths the `T0` install records in
   `.rig-manifest` must be a subset of the `T1` manifest. A template the
   minimal fixture forgot shows up as a missing row.
4. **`T2` disagreement.** If `T2` converges and `T0` does not (or vice versa),
   the fixture is wrong before the product is. The harness reports which tier
   disagreed.

### 4.4 Isolation

No cache. An `actions/cache` entry keyed on installer hashes would test the
cached tree, which is exactly the staleness the matrix exists to catch; the
fixture build is seconds and the tags must be rebuilt from the PR's own code.
No network (§A6), no credentials, no global git config, no `gh`.

---

## 5. CI shape

### 5.1 Workflow

A new `.github/workflows/version-matrix.yml`, not more jobs inside `ci.yml`:
the 12-shard suite is the complete-suite gate and its 15-minute planner cap must
not absorb a second, differently-shaped matrix. This workflow is not planned by
`plan-ci-shards.py`, so its budget is a per-job hard stop
(`timeout-minutes: 20`) with a **15-minute design target** per job. The
15-minute rule still governs every shard in `ci.yml`; nothing here changes it.
Triggers: `pull_request` to `main`, `schedule` (nightly), `workflow_dispatch`.

Cases are grouped by expected outcome, not only by class, because a required
check cannot contain a case that is expected to fail and §5.4 forbids
`continue-on-error`:

| Job name (the check name) | Cases | Required? |
|---|---|---|
| `matrix-inventory` | 0 (validates `cases.json`) | yes |
| `version-matrix (class: none)` | 7 | yes |
| `version-matrix (class: non-overlapping)` | 3 | yes |
| `version-matrix (class: overlapping)` | 7 | yes |
| `version-matrix (paths)` | 2 (4 runs) | yes |
| `version-matrix (class: structural)` | 5 | advisory until first hosted green |
| `version-matrix (class: renamed)` | 3 | advisory until first hosted green |
| `version-matrix (providers)` | 4 | advisory until first hosted green |
| `version-matrix (expected red)` | 3 | never required while an issue is open |

The four advisory checks are separate jobs, not one merged job, so a failure
still names the class in the check name and a promotion is a workflow edit that
moves the job's cases into the required group (or renames the job) rather than a
flag flip. `version-matrix (expected red)` is one job because every case in it is
expected to fail; bats runs all of its `@test`s and reports each, so one red case
never hides the others.

**Promotion is a two-part change:** the cases move out of the advisory job and
into their class job, and the check is added to branch protection. Until both
halves land, the case is advisory in fact even if the doc says otherwise — the
branch-protection list is the authority.

The matrix files live in `tests/version-matrix/`, **not** `tests/*.bats`. The
shard planner globs `tests/*.bats` and requires an explicit weight per file; a
10–13-minute class file would either blow the 15-minute shard cap or distort the
plan for every unrelated file. The tradeoff is explicit: files in the
subdirectory are outside `plan-ci-shards.py`'s completeness check, so
`matrix-inventory` replaces that check for them and the job matrix is static —
renaming a class file without updating the workflow fails the inventory job.
This is a deliberate deviation from the epic's named
`.github/workflows/ci.yml` + `tests/ci-version-matrix.bats`; see §7.1.

### 5.2 Case inventory

`tests/version-matrix/cases.json` is the single source of the case list:

```json
{"id":"overlapping/v1.34.1-HEAD/repo/claude/default",
 "class":"overlapping","install":"v1.34.1","target":"HEAD",
 "tracking":"repo","providers":"claude","tier":"T0","file":"class-overlapping.bats",
 "job":"class:overlapping","expect":"pass","issue":null}
```

`expect` is `"pass"` or `"red:<issue>"`; `issue` is required for `red` and for
any case the inventory cannot yet classify. `tests/version-matrix/list-cases.py`
prints the table for the job summary and fails on duplicate ids, an orphan id, a
class with no case, a `red` case without an issue, or a `red` case sitting in a
required job. Extending the matrix is a data change plus a bats test that
consumes it, so the inventory and the executable cases cannot drift apart.

### 5.3 Runtime and cost

`T1`/`T2` numbers measured on `main` @ `a410ddf`, one repo-mode claude install
then a no-change upgrade, on a loaded machine (upper bound; hosted runners are
usually faster, and the reviewer measured a 125 s `T1` install). `T0` is
measured from the #927-style scenario shape — 171.0 s for five scenarios, i.e.
~34 s per install + upgrade + assertions — and is re-measured from the first
hosted run; dividing a file weight by its current `@test` count is *not* a valid
derivation (`test_upgrade_partial_convergence_920.bats` has 10 tests, not the six
the earlier draft assumed).

| Operation | `T0` | `T1`/`T2` |
|---|---|---|
| install | ~10 s | 99–125 s |
| upgrade | ~10 s | 69 s |
| plan | ~8 s | 40 s |
| case (install + 2 applies + checks) | ~35 s | ~300 s |

| Job | Cases | Estimated worst case |
|---|---|---|
| `class: none` | 5 `T0` + `T1` + `T2` | ~13 min |
| `class: non-overlapping` | 2 `T0` + `T1` | ~6.5 min |
| `class: overlapping` | 5 `T0` + `T1` + `T2` | ~13 min |
| `class: structural` | 4 `T0` + `T1` | ~7.5 min |
| `class: renamed` | 2 `T0` + `T1` | ~6 min |
| `providers` | 4 `T0` | ~2.5 min |
| `paths` | 2 cases / 4 runs | ~2.5 min |
| `expected red` | 3 `T0` | ~2 min |

Worst case is ~13 minutes against the 15-minute design target, which is
deliberate headroom for the hosted `T1`/`T2` cost being higher than local. If a
class job exceeds 15 minutes, drop its `T1` or `T2` case to nightly rather than
raising the target again.

These are **estimates to be replaced by hosted measurements** before any job is
promoted to required — the repository's own rule
(`tests/.ci-shard-weights.json` `_method`) is that weights are measured, not
guessed. The implementation PR must record the first hosted run's per-job wall
clock in `cases.json` and in the PR evidence.

Cost is wall clock and reviewer attention, not money: the repository is public,
so hosted Ubuntu minutes are free. The scarce resources are the per-job cap, the
developer's wait, and the number of red cases they must triage.

### 5.4 Advisory versus blocking

A case is **required** only if it passes on `main` today, so a red means a
regression rather than an unimplemented feature. The consequence is structural,
not cosmetic: required and advisory cases live in different jobs (§5.1), because
a job's exit status is the check's status.

| Required at introduction | Advisory, with a promotion path |
|---|---|
| `matrix-inventory` | `version-matrix (class: structural)` — after first hosted green |
| `version-matrix (class: none)` | `version-matrix (class: renamed)` — after first hosted green |
| `version-matrix (class: non-overlapping)` | `version-matrix (providers)` — after first hosted green |
| `version-matrix (class: overlapping)` | `version-matrix (expected red)` — until `#963` and the backup-ignore issue close |
| `version-matrix (paths)` | |

Rules:

- **Advisory is not silent.** The advisory job exits non-zero like any other; it
  is simply not in the required list, and the summary prints an `expect` column.
  `continue-on-error: true` is forbidden — it erases the signal.
- **Expected red is bidirectional.** A case declaring `expect: "red:<issue>"`
  must fail; if it passes, the case fails with "unexpectedly green — close
  <issue> and promote", so a fix cannot land silently and leave a dead
  expectation. This is the only way an expected-red case can be wrong.
- **Promotion:** one green hosted run on `main`, one on a PR, a measured weight
  in `cases.json`, and the class owner's sign-off. Move the case into the
  required job's file and add the check to branch protection in the same PR.
- **Demotion** requires an issue number and an entry in §6. Silence is not a
  state a case can be in.
- **Inventory enforcement:** a `red` case in a required job fails
  `matrix-inventory`; a closed issue still referenced by a `red` case fails it on
  the next run (the inventory job may call `gh` — cases may not).

### 5.5 Failure reporting

Four layers, all naming the same id:

1. **Test title** — `[class] install->target tracking providers (case-id)`.
2. **Annotation** — `::error title=<case-id>::<assertion> — <first divergence>`.
3. **Artifact** — `case.json` plus, when present, the plan JSON, the apply
   report, and the conflict report directory, uploaded with
   `actions/upload-artifact` (`if: failure()`, 14-day retention).
4. **Summary** — a `$GITHUB_STEP_SUMMARY` table, one row per case: id, status,
   which assertion failed, plan artifacts that were not `up-to-date`, and the
   report path.

The rule that makes this work: the harness never reports a class-level result.
Only cases report, and every case is its own bats `@test`.

### 5.6 Existing jobs

Unchanged: the 12 sharded Bats shards, the macOS bash 3.2 subset, static checks,
and `security-recovery`. The new workflow does not break
`test_docs_drift`'s "release verification lists every hosted CI job" check,
because that check reads `ci.yml` only. `docs/release-verification.md` should
still list the matrix checks once they become required — a follow-up docs change
in the same PR that makes them required, so the release gate and the
required-check list stay one list.

---

## 6. Known red at authoring time

### 6.1 `.rig-backup/` is stageable (A3b fails today)

Reproduced on `main` @ `a410ddf`, repo tracking, claude, `merge` then a one-line
edit then `upgrade`:

```
$ git -C project status --porcelain
?? .rig-backup/
$ git -C project add -A && git diff --cached --name-only | grep -c rig-backup
110
```

`templates/project/.rig/.gitignore` ignores `/upgrade-reports/` and
`/upgrade-conflicts/` (#903, #920) but nothing ignores `.rig-backup/`, and
`git check-ignore .rig-backup/x` exits 1. The transaction base
`.rig/.rig-backup` is likewise unignored in repo/local tracking.

Consequences: one upgrade dirties the user's repo with 110 untracked evidence
files, and `git add -A` stages them. That is exactly the failure #903 closed for
reports, still open for backups.

**Scope correction (reproduced on `main` @ `a410ddf`):** the defect is not limited
to `repo`/`local`. `--tracking external` also leaves `?? .rig-backup/`
(9 files staged, `git check-ignore` exits 1). Only `stealth` is clean today,
because it adds the path to `.git/info/exclude`. So A3b is red in **repo,
local, and external**, and green in stealth; the fix must therefore cover every
mode whose backup base is inside the worktree, not just the tracked ones.

This slice does not fix it: the fix is a product change (an ignore entry, and a
decision about whether `.rig-backup/` belongs in `.rig/.gitignore`, the project
root `.gitignore` if one is Rig-owned, or `info/exclude`). Recommendation: file
it as its own issue, link it from `cases.json` as `expect: "red:<issue>"` on the
two `backup-ignore` cases so the matrix is honest from day one, and move those
cases into the class jobs when it closes.

### 6.2 Retarget refusal (`#963`)

A customized *converted* file does not converge after `installer/upstream-repo.txt`
or the base branch changes: the resolver renders the historical template with
the current slug, so the recorded hash never matches and the file is preserved
whole. The `non-overlapping/retarget` case reproduces this in one upgrade. It is
advisory with `expect: "red:#963"` until that lands.

### 6.3 What an `L` (v1.27.1) case actually does

Two fixtures were run against a **real** `v1.27.1` tree (`git archive v1.27.1`,
its own installer), then upgraded with `HEAD`:

| Fixture | First apply | Second apply | Exit |
|---|---|---|---|
| append a line to `.rig/processes/NEW_TASK_WORKFLOW.md` | `converged-partial`, `kind: text-partial`, 1 conflict, `RIG_UPGRADE_REVIEW_REQUIRED=1` | conflicts 0, review 0, `converged: 1` | 0 / 0 |
| append a line to `.claude/commands/task.md` | table rename carried into `rig-task.md`, old file preserved, review 0 | clean | 0 / 0 |

Neither fixture produces `no trusted historical base`. That refusal exists, but
it is not what a real 1.27.1 baseline does for these paths, so the first draft's
"named refusal" expected-red was wrong: an `L` case is **green**, with an
accepted-outcome list rather than a failure:

- the upgrade under test may report exactly one `converged-partial` with review
  required — that is the correct partial-merge behaviour for a four-release drift;
- the second apply must report zero conflicts and zero review, and the classifier
  must report zero conflicts;
- `user-owned-preserved` and `user-owned-untracked` rows are expected on an
  `L` install (v1.27.1 created project-owned files that later releases never
  managed). They are not A1 failures; `skipped-customized` and `skipped-conflict`
  are.

So `L` coverage waits for `#925` only in the **`--no-tags` migration case**,
which proves the chain replaces the resolver. Until then that one case is
expected-red. If an `L` case ever reports a different classification than the
list above, the fixture is wrong or the resolver regressed — the case fails and
names which.

Because the PR's `L` case is `T0` (modeled shapes), the nightly `T2-L` case is
what validates the model. A `T0`/`T2` disagreement at `L` demotes the `L` cases
to advisory with an issue; it does not silently stay green.

### 6.4 A customized file is re-converged and re-reported forever

Measured on `main` @ `a410ddf`, repo tracking, one appended line in
`.claude/commands/rig-task.md`:

```
run 1: Converged: 1   Updated: 0   report dir: absent
run 2: Converged: 1   Updated: 0   report dir: absent
run 3: Converged: 1   Updated: 0   report dir: absent
content sha256: identical across all three runs
```

The manifest records the *template* hash (`f5c75e5a…`), so after convergence the
destination (`f93198df…`) no longer equals the manifest entry and the next run
classifies it as convergent again. The run writes no report because no byte
changed, and still writes evidence: measured on a no-op run, 9 files in the
finalized transaction directory plus a 115-file preflight snapshot — **~124
files per upgrade**, not the 9 the first draft counted. That is the retention
problem 1.35.0 pilots hit, and it is why the retention slice bounds this rather
than the matrix.

This is why A1 is defined by **effective change**, not by the classifier's row
set:

- A case that asserted "every classification is `up-to-date`" would be red on
  every customized case forever, and the obvious "fix" would be to weaken it
  until it proves nothing.
- A case that asserted only "`converged == 0`" would pass a project that
  re-merges a file on every run and gets a different result each time.
- The durable signals are the report journal (zero operations) and the tree
  digest (unchanged). Those are what A1/A2 assert.

Whether the manifest *should* record the post-convergence hash is an open
product question (Q10). If it does not, `#924`'s "a converged tree plans empty"
has to define "empty" as "no action that changes bytes", or its acceptance
criterion is unreachable for any customized project.

---

## 7. Sequencing: what lands now and what waits

| Capability | Owner | Matrix can assert now | Waits for |
|---|---|---|---|
| `T0` fixtures + A1 (agent-plan spelling), A2, A3a, A4, A5, A6 | this slice | Yes | — |
| A1 `rig plan` spelling, plan-hash half of A4, A7 | `#924` | Shim falls back to `agent-plan` | `#924` |
| `L` cases (green today, §6.3) and the `--no-tags` migration case | `#925` | `L` cases; the `--no-tags` case is expected-red | `#925` chain |
| Journal-level idempotence (op-level, not tree-level) and recovery cases at the four kill points | `#926` | Tree-level A2 only; `.in-progress` ignore assertion only | `#926` injection points |
| `structural` TOML/frontmatter cases | `#927` — **shipped in v1.35.0** | Build now; promote after first green | — |
| `renamed` general-lineage case | `#927` — **shipped in v1.35.0** | Build now; promote after first green | — |
| Provider capability manifest | `#933` — **closed; `installer/opencode-capabilities.json` exists** | Read it now; no wait | — |
| `retarget` case green | `#963` | Expected-red | `#963` |
| Backup ignore (A3b green) | new issue | Expected-red | backup ignore fix |
| Required-check list in `docs/release-verification.md` | docs | No | first promotion |
| `docs/INDEX.md` row | index lane | No | index lane |

**Land now, in this order:** `cases.json` + inventory job; `T0` fixture builder
with the four drift guards; the required class jobs (`none`, `overlapping`,
`non-overlapping`) and `paths`; A5 reporting; then the advisory class jobs
(`structural`, `renamed`, `providers`) and the expected-red job. Promote each per
§5.4.

**Do not land now:** the nightly full-product expansion; a `--conflicts=ask`
case (needs a pty, and agent mode never prompts); downgrade cases.

### 7.1 Deviations from the epic plan

The epic assigns #928 to `.github/workflows/ci.yml` plus a new
`tests/ci-version-matrix.bats`, and orders the runbook and retention ahead of the
matrix. This spec chooses a separate `version-matrix.yml` and a
`tests/version-matrix/` directory, and this lane delivers the matrix design
first. Both are deliberate:

- **Separate workflow.** A 10–13-minute class job cannot join the 12-shard plan
  without breaching the 15-minute cap or distorting every unrelated file's
  shard; a separate workflow also keeps the required-check list independently
  promotable, which the advisory split (§5.1) depends on.
- **Subdirectory.** `plan-ci-shards.py` requires an explicit weight for every
  `tests/*.bats` file. Moving the matrix out of that glob is what makes the
  per-class job budget meaningful; `matrix-inventory` replaces the completeness
  check for those files.
- **Order.** The epic's order is about the *release* sequence, not this PR: the
  runbook and retention are separate lanes already in flight, and the design
  spec has to exist before the matrix implementation starts. Nothing here
  changes their priority.

If the owner prefers the epic's shape, the same case set can live in `ci.yml`
behind `if:` conditions; the assertions, fixtures, and reporting contract are
unchanged either way.

**Coordination:** `docs/INDEX.md` and `README.md` are owned by other lanes. This
file needs an index row — the policy says every tracked doc has one, and the row
is its required reference. Because `test_docs_drift` has no completeness check,
the omission is invisible to CI, so it is recorded as a **merge dependency**
rather than left to chance: the index lane's row must land before or with this
PR. This document references `docs/upgrade-runbook.md` by path but adds no link
assertion, so it does not depend on that file's merge order.

---

## 8. Risks

| Risk | Impact | Mitigation | Detect |
|---|---|---|---|
| Runtime exceeds the per-job cap as cells grow | Matrix becomes the critical path; reviewers start ignoring it | Per-class jobs; fixed PR set; nightly for breadth; measure before promoting | Job timeout, inventory job's own estimate check |
| Fixture drift: a new `installer/` helper is not copied, matrix green against a stale install | False confidence in exactly the code under change | §4.3 helper-completeness assertion; `T2` anti-drift cells | Fixture test fails on `sha256`/manifest-set mismatch |
| `T0` minimal templates hide a real-file-set bug | Green matrix, broken full install | One `T1` case per class | `T0` vs `T1` disagreement |
| Determinism assumption is wrong (a file legitimately embeds a path) | A4 fails for a non-bug; people widen the normalization until it proves nothing | Normalize only the two roots; any other differing path is named, never allowlisted | A4 names the differing path and both digests |
| Flaky environment (git identity, locale, random session ids) | Intermittent red on an unrelated PR | A6 sandbox; per-case `HOME`; `TZ=UTC`/`LC_ALL=C`; session dirs excluded | Flake rate per case in the summary |
| Blocking on an unimplemented feature | Matrix red on every PR; disabled within a week | Advisory/blocking table §5.4; promotion rule | Required-check list diff |
| Provider list duplicated in the matrix | Matrix stops covering a new provider, or covers a removed one | Read `installer/opencode-capabilities.json` (#933, shipped) and the selector grammar | `test_opencode_claim_consistency.bats` |
| A required job contains an expected-red case | Permanent red on the required check, disabled within a week | Cases grouped by expected outcome; inventory fails a `red` case in a required job | `matrix-inventory` |
| An expected-red case quietly starts passing | Dead expectation hides a fixed bug | Expected-red is bidirectional: passing a `red` case fails it | Case failure "unexpectedly green" |
| A4 normalizes too much (a real absolute-path bug is masked) | The digest hides a genuine portability defect | Normalize only `<TARGET>`/`<RIG_DIR>` occurrences, name the file on any other difference, and keep `settings.json` in the digest | A4 names the differing file |
| Mode differences pass A4 | Executable-bit drift across roots unnoticed | Digest includes `mode & 0777` | A4 record mismatch |
| A default-branch rename or tag rewrite breaks `T2` | Real-tag cases fail for a reason unrelated to the change | `T2` pins tags by name and asserts the tag list it expected | `T2` failure names the missing tag |
| Matrix files outside the shard planner are forgotten | No cases run, checks stay green | Static job matrix + inventory job asserts files exist and ids are claimed | Inventory job |
| Adverse selection in "empty plan" | A1 passes vacuously on a project that re-merges forever | Define A1 by effective change (report journal + tree digest), not by classifier rows | A case with an injected no-op write fails A1 |
| `.rig-backup` defect lingers as expected-red forever | A3b never enforces anything | `expect: "red:<issue>"` requires an open issue; inventory fails on a closed issue | Inventory job |

---

## 9. Open questions

1. **Support floor.** Is `v1.27.1` the LTS this matrix must carry, or is the
   floor `v1.29.0` (where `#925`'s first migration starts)? This changes the three
   `L` cases and the nightly set. *Recommendation:* `v1.27.1` — it is the version
   the two real pilot bugs were filed against, and the honest floor until a
   documented policy says otherwise.
2. **How far does normalization go?** A4 normalizes `<TARGET>` and `<RIG_DIR>`
   occurrences. Should it also normalize `$HOME` (a global-layer case would need
   it) and the projects root recorded inside `.rig/install-targets.json`? The
   narrower the substitution, the stronger the equality claim. *Recommendation:*
   the two roots only; add `$HOME` in the same PR that adds a global-layer case,
   not before.
3. **Is the required-at-introduction set right?** The spec makes five checks
   required on the first PR (`matrix-inventory`, `class: none`,
   `class: non-overlapping`, `class: overlapping`, `paths`) and three advisory
   until their first hosted green. The alternative is all-advisory for one cycle.
   *Recommendation:* as specified — the five required checks are the ones whose
   product behaviour already exists, so a red is a regression, and an
   all-advisory cycle teaches nothing about which cases are trustworthy.
4. **`--conflicts=markers` as a permanent PR case** or rely on
   `test_upgrade_partial_convergence_920.bats`? *Recommendation:* one permanent
   case — it is the only mode a human can resolve without a re-run, and it costs
   one `T0` case.
5. **Nightly target.** `main` or the last tag? *Recommendation:* both — `main`
   catches drift early, the tag proves the released artifact.
6. **Who owns the backup-ignore defect?** It must be filed before the
   expected-red job can land, because `expect: "red:<issue>"` needs an issue
   number and §5.4 forbids a `red` case without one. *Recommendation:* its own
   issue (a fix inside #928 would put product code in a docs-only lane), scoped
   to every mode whose backup base is inside the worktree, with the A3b case as
   its regression; then move the `backup-ignore` cases into the class jobs.
7. **Do we need more than two `T2` PR cases?** Every class wants one; cost says
   two on PR and the rest nightly. *Recommendation:* as specified, revisit if
   fixture drift is ever observed.
8. **Does the macOS subset ever run a matrix case?** Today no: BSD `sed`/`stat`
   differences would double the matrix. The existing macOS subset already covers
   the installer under 3.2. *Recommendation:* no, and say so in the runbook.
9. **Where does `.rig-state.json`'s schema version enter the case record?**
   After `#924`, the record should capture it so a stale-schema case is
   distinguishable from a convergence failure. *Recommendation:* add
   `state_schema` to `case.json` in the `#924` PR, not before.
10. **Should the manifest record the post-convergence hash?** Today it keeps the
    template hash, so every customized file is re-converged (and re-reported) on
    every run even when the bytes never change (§6.4). Recording the converged
    hash would make `plan` genuinely empty for a stable customized tree, but it
    weakens the manifest's provenance claim that `doctor` and rollback rely on.
    *Recommendation:* keep the provenance semantics, and define `#924`'s
    "converged tree plans empty" as "no action changes bytes"; the plan should
    emit an explicit `no-op` action for a re-converged file rather than hiding
    it. This is a `#924` decision, not a matrix decision — the matrix only
    requires that one of the two answers be written down, because A1 cannot be
    specified without it.

---

## 10. Acceptance for the implementation lane

The follow-up lane is done when:

- [ ] `tests/version-matrix/cases.json` exists and `matrix-inventory` enforces
      uniqueness, class coverage, file/job ownership, issue-tagged `red` cases,
      and "no `red` case in a required job".
- [ ] `T0`, `T1`, `T2` builders exist with all four drift guards (helper
      completeness, tag non-identity, installed-set containment, `T2`
      disagreement), and a test proves each guard fails when its invariant is
      broken.
- [ ] A1–A6 are implemented as separate assertions, each with a case that fails
      when the assertion is inverted (`T2` or a fault-injected `T0` case).
- [ ] The required jobs (`matrix-inventory`, `class: none`,
      `class: non-overlapping`, `class: overlapping`, `paths`) are green on
      `main` and in branch protection; the advisory jobs (`class: structural`,
      `class: renamed`, `providers`, `expected red`) fail visibly without being
      required, and each `red` case names its open issue.
- [ ] A passing expected-red case fails the job with "unexpectedly green".
- [ ] A4 passes on its first case: the digest normalizes `<TARGET>`/`<RIG_DIR>`
      and includes the mode, with no per-file allowlist.
- [ ] A3b's discovery covers `repo`, `local`, `external`, and `stealth`, and its
      red state is recorded against an open issue.
- [ ] A failing run names the case id in the test title, the annotation, the
      artifact, and the summary; a deliberately broken case demonstrates it.
- [ ] Hosted per-job runtimes are recorded in `cases.json` and quoted in the PR
      evidence.
- [ ] `docs/release-verification.md` lists the matrix checks in the same change
      that makes them required.
- [ ] `docs/INDEX.md` has this document's row; on the matrix-lane PR it is a
      merge dependency owned by the index lane.

# Upgrade reproducibility matrix (#928)

Status: **design specification. Not implemented.** This document defines the CI
matrix that makes upgrade behaviour provable across versions, tracking modes,
provider sets, and customization classes. It is the contract the implementation
lane follows, and the place to look before changing a case, an assertion, or the
required-check list.

Scope of this slice: the matrix only. The operator runbook
(`docs/upgrade-runbook.md`) and state retention are separate #928 slices owned by
other lanes. Nothing here changes product code, and none of these cells exist in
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
requirement is ergonomic: when a cell fails, the report must name the axes, not
say "the upgrade failed" ([§5.5](#55-failure-reporting)).

| Claim | Assertion | Passes on `main` today? | Blocked by |
|---|---|---|---|
| Converges | A1 | As "no byte-changing action remains": yes (§6.4). As "the classifier reports nothing": no, and that spelling is vacuous | `#924` only for the `rig plan` spelling |
| Idempotent | A2 | Yes for the covered paths; not asserted across the axis product | — |
| No evidence stageable | A3 | Reports yes; **backups no** (§6.1) | backup ignore defect |
| Path independent | A4 | Unproven; allowlist undefined | `#924` for the plan hash half |
| Failure names the case | A5 | Not applicable until the matrix exists | — |

---

## 2. Axes and sampling

The full product is `3 install × 2 target × 4 tracking × 4 provider × 5 class =
480` cells. That is not schedulable inside the shard budget, and most of it is
duplicate code-path coverage. Each axis is therefore **sampled by distinct code
path**, not by exhaustiveness: a value earns cells only if it changes which
branch of `install.sh` executes.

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
| `local` | `.rig/` via `.git/info/exclude`; same roots, different git visibility | `none`, `structural` |
| `stealth` | RIG_DIR outside the checkout; ignored adapter paths; `.rigpath` written | `none`, `non-overlapping`, `overlapping` |
| `external` | explicit `--rig-dir` outside; `.rigpath` written; different backup base | `none` (`L`), `overlapping` |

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

This is the axis that gets one CI job each, because it is the axis a failure
most needs to name.

| Class | Fixture state before the upgrade |
|---|---|
| `none` | Fresh install, no user edit. The control. |
| `non-overlapping` | User added lines to a text artifact at a location the incoming release does not touch. Must converge with no conflict. |
| `overlapping` | User edited a line the incoming release also changes. Must apply every non-conflicting hunk, keep the user's side on the overlap, and report exactly that conflict. |
| `structural` | User changed one key in a structured file (`settings.json`, `.codex/config.toml`, command frontmatter) where the release changes other keys. Must apply every other key. |
| `renamed` | User customized an artifact whose path the release renames: one table rename (`/task` → `/rig-task`) and one unmatched-content rename carried by lineage. Must land on the successor and preserve the old path. |

### 2.6 The PR cell set

`vL`/`vA`/`vN` are the three baseline tags; `T1` is the full-template fixture
and `T2` the real-tag fixture ([§4.1](#41-fixture-tiers)).

| Job | Cells | Composition |
|---|---|---|
| `class:none` | 7 | `L`,`A`,`N` × `repo`; `A` × `local`; `A` × `stealth`; `A` × `repo` full-tree (`T1`); `A` × `repo` real-tag (`T2`) |
| `class:non-overlapping` | 5 | `A` × `repo`,`stealth`; `L` × `repo`; `A` × `repo` `T1`; retarget variant (`#963`) |
| `class:overlapping` | 6 | `A`,`N` × `repo`; `A` × `stealth`; `L` × `repo`; `A` × `repo` `--conflicts=markers`; `A` × `repo` `T1` |
| `class:structural` | 5 | `A` × `repo`,`local`; `N` × `repo`; `A` × `repo` `T1`; `A` × `repo` `codex` |
| `class:renamed` | 3 | `A` × `repo`; `L` × `repo`; `A` × `repo` `T1` |
| `providers` | 4 | `A` × `repo` × `codex`,`opencode`,`all` (`none` class); `all` × `structural` |
| `paths` | 4 | A4 pair at two absolute roots: `repo` and `stealth`, `A` → `HEAD`, `non-overlapping` |

Total: **34 PR cells**. Adding a cell requires the measured runtime of the class
job it joins and one sentence naming the code path it covers that no existing
cell covers. Deleting one requires the same, inverted — a cell is the only
evidence for its claim.

The nightly run adds: `L`,`N` → `tag` real-tag cells for every class; `external`
across all classes; `opencode`/`all` across all classes; the `--no-tags` LTS
variant once `#925` lands; and `none` provider. Nightly is where coverage grows;
the PR set stays fixed so its cost stays predictable.

---

## 3. Assertions

Every cell runs the same five checks, plus the two supporting invariants at the
end of this section. A cell that cannot run one fails; it is never partially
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
- **Apply-side pass (always):** the apply run itself exited 0 and printed
  `RIG_UPGRADE_REVIEW_REQUIRED=0`, and its report journal contains zero
  operations. `write_upgrade_report` writes nothing when the run changed no
  bytes, so "no report file, or a report whose operation list is empty" is the
  durable evidence that the previous apply finished its own work. This is the
  check that cannot be satisfied vacuously.
- **Classifier pass:** exit 0, `conflicts == []`,
  `summary.updated == summary.merged == summary.removed_obsolete == 0`, with no
  `converged-partial`, `skipped-customized`, `skipped-conflict`,
  `skipped-backup-failed`, or `skipped-replacement` row. `converged` and
  `carried_forward` counts are recorded but do **not** fail the cell on their
  own, because a customized-but-converged file is re-reported on every run and
  produces identical bytes (§6.4).
- **After `#924`:** `rig plan --json` and the actionable set is empty. The
  harness hides the spelling behind `tests/version-matrix/plan-probe.sh`, which
  uses `rig plan` when the verb is present and otherwise falls back to
  `--strategy agent-plan`, and records which one it used in the case record. The
  matrix must not need a rewrite when `#924` merges; it must also not report a
  `#924` regression as "plan probe unavailable".
- **Known non-empty cells:** before `#925`, an `L` cell can legitimately report
  `no trusted historical base` for a customized path. That is a *refusal*, exit
  3, and it is a named expected-red (§6.3), not a pass.

### A2 — Apply is idempotent

Apply the same target twice with no upstream change in between.

- **Pass:** the second run exits 0, `RIG_UPGRADE_REVIEW_REQUIRED=0`, its report
  journal contains no `created`/`modified`/`deleted`/`mode-only` operation
  (usually: no report at all), and the tree digest from A4 is unchanged.
- A third run must also be a no-op, which catches a "stabilises after two runs"
  bug that a two-run check cannot see.
- **Not** an idempotence failure: a backup directory created by the second run.
  A re-converged file is still backed up before its (identical) bytes are
  written, so a no-op run can leave a handful of backup files; bounding those is
  retention's job, not the matrix's. What must be empty is the *operation* list.

### A3 — No report, conflict, or backup path is stageable

A cell must first **force** evidence to exist, or the assertion passes
vacuously. The forcing step is the one `test_install_903_upgrade_reports_ignore.bats`
already uses: delete one Rig-owned artifact (e.g. `.claude/commands/rig-task.md`)
before the upgrade, so the run records a `created` operation and writes a real
report. A conflict-report half additionally requires the `overlapping` class,
whose cell already produces one.

In the target repository, after that upgrade:

```bash
git -C "$target" add -A
git -C "$target" diff --cached --name-only
git -C "$target" check-ignore -q .rig/upgrade-reports/x.json
git -C "$target" check-ignore -q .rig/upgrade-conflicts/x.json
git -C "$target" check-ignore -q .rig-backup/x
```

- **Pass (`A3a`):** the staged list contains no `upgrade-reports/` or
  `upgrade-conflicts/` path in any position, and both `check-ignore` calls exit
  0. The report path must also still be printed by the run — being unstaged is
  not the same as being undocumented.
- **Pass (`A3b`):** the staged list contains no `.rig-backup/` or
  `.rig/.rig-backup/` path (preflight snapshots included), and
  `git status --porcelain` shows no `?? .rig-backup/`.
- This asserts only. It does not re-plan the ignore entries (#903, #920, #919
  shipped those); a missing entry is a product bug, fixed in product code.
- `.rig-backup/.in-progress` (the crash journal `#926` depends on) must exist
  after the run and must never appear in the staged list. Its presence is
  expected; its stageability is the failure.
- `stealth`/`external` cells assert the weaker form: no new untracked Rig
  directory appears inside the project, because their evidence lives in the
  external root by construction.
- **Status: `A3b` is red today** — see §6.1. Splitting the assertion is what
  lets the green half be enforced now while the red half is a named blocker
  rather than a weakened check.

### A4 — Identical inputs produce an identical tree

Run the same case twice, in two different absolute roots (and different parent
directory names), and compare a canonical digest:

```
sha256 over sorted "<relpath>\0<sha256(file bytes)>" lines, LC_ALL=C,
excluding: .git/, .rig-backup/, .rig/.rig-backup/,
           .rig/upgrade-reports/, .rig/upgrade-conflicts/,
           and the path-dependent allowlist below
```

The allowlist exists because some files *must* contain the absolute target path.
It is a checked artifact, not prose:

| Allowed to differ | Why |
|---|---|
| `.rigpath` | Records the resolved RIG_DIR by design. |
| `install-targets.json` | Records the projects root. |
| session/identity files under `$RIG_DIR/memory/sessions/` | Random session ids and timestamps. |

Any other differing path fails the cell and is named, with both digests. An
allowlist entry needs a comment naming the issue that made it path-dependent;
the list is compared against the observed diff, so a *smaller* list than reality
fails loudly rather than silently excluding a real regression.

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
  the GitHub annotation names the cell, and appends the same to
  `$GITHUB_STEP_SUMMARY`.
- No aggregated "upgrade failed" line is permitted anywhere in the harness. A
  helper that swallows a status and returns 0 is the one defect that makes the
  whole matrix dishonest.
- A `skip` is only legal with an issue number in the reason (`#925: LTS
  migration chain`). A bare skip fails the inventory job (§5.2).

### Supporting invariants

- **A6 — Hermetic:** the cell must fail if it reaches the network or a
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

| Tier | What it is | Cost per cell (local upper bound) | Covers | Risk |
|---|---|---|---|---|
| `T0` minimal synthetic | Git repo with three tags built from this checkout's `install.sh`, `VERSION`, `installer/`, and ~10 template files | ~35 s | The merge/convergence code path at full speed. Breadth. | Does not install the real file set; a helper the fixture forgot is invisible. |
| `T1` full-tree synthetic | Same three tags, `templates/project/` copied whole | ~280 s (install 99 s, upgrade 69 s, plan 40 s, measured) | Real installed file set, provider generation, ~223 files. Fidelity. | Cost; one cell per class only. |
| `T2` real tag | `git archive <tag>` from the CI checkout (`fetch-depth: 0`), its own `install.sh` | ~280 s | Proves the baseline was produced by the *old installer*, not by today's installer pretending to be old. Anti-drift. | Only a few cells are affordable on a PR. |

The `T0`/`T1` split is the existing pattern from
`tests/test_upgrade_partial_convergence_920.bats` and
`tests/test_upgrade_rename_carry_forward_927.bats`; reuse their
`_write_release` shape rather than inventing a third one.

**Honest limit:** a synthetic tag contains the *new* installer. It proves "the
installer under test converges from an old baseline", not "an old installer
produced this baseline". `T2` is the only tier that proves the second claim, so
every class must keep at least one `T2` cell in the nightly set, and `none` and
`overlapping` keep one on the PR.

### 4.2 Tag construction

1. `cp install.sh VERSION`, `cp -R installer`, then the tier's template subset.
2. One commit per tag with `VERSION` rewritten, then `git tag v<version>`.
3. The baseline install runs `--strategy merge` against the baseline tag — a
   fresh install, never an upgrade. `write_upgrade_report` refuses to write for a
   run with no prior manifest, so a merge baseline cannot satisfy A3 by accident;
   the upgrade under test is always the second run.
4. The `HEAD` target is the working tree under test — no tag, no commit needed.
   The case id uses `VERSION+shortsha` computed from the checkout, so two PRs a
   day apart produce distinguishable ids.
5. Tags must be local-only: `git init`, no remote, no `git fetch`.

### 4.3 Fixture drift guards

The epic's named risk is a green matrix against a stale copy. Three checks, all
cheap:

1. **Helper completeness.** The build script derives its file list from
   `git ls-files install.sh VERSION installer/` plus `templates/project/bin/*`
   plus an explicit template allowlist. A test asserts every path in
   `git ls-files installer/` exists byte-identically (`sha256`) in every
   synthetic tag. A new `installer/*.py` that the fixture omitted fails here
   instead of turning a cell red for the wrong reason.
2. **Installed-set containment.** The paths the `T0` install records in
   `.rig-manifest` must be a subset of the `T1` manifest. A template the
   minimal fixture forgot shows up as a missing row.
3. **`T2` disagreement.** If `T2` converges and `T0` does not (or vice versa),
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
(`timeout-minutes: 20`) with a **12-minute design target** per job. The
15-minute rule still governs every shard in `ci.yml`; nothing here changes it.
Triggers: `pull_request` to `main`, `schedule` (nightly), `workflow_dispatch`.

| Job | Runs | `timeout-minutes` |
|---|---|---|
| `matrix-inventory` | validates `tests/version-matrix/cases.json` (unique ids, every class non-empty, every id claimed by exactly one file, no skip without an issue) | 5 |
| `version-matrix (none)` | `bats tests/version-matrix/class-none.bats` | 20 |
| `version-matrix (non-overlapping)` | same, class file | 20 |
| `version-matrix (overlapping)` | same, class file | 20 |
| `version-matrix (structural)` | same, class file | 20 |
| `version-matrix (renamed)` | same, class file | 20 |
| `version-matrix (providers)` | same, class file | 20 |
| `version-matrix (paths)` | A4 pairs | 20 |

The matrix files live in `tests/version-matrix/`, **not** `tests/*.bats`. The
shard planner globs `tests/*.bats` and requires an explicit weight per file; a
~10-minute class file would either blow the 15-minute shard cap or distort the
plan for every unrelated file. The tradeoff is explicit: files in the
subdirectory are outside `plan-ci-shards.py`'s completeness check, so
`matrix-inventory` replaces that check for them and the job matrix is static —
renaming a class file without updating the workflow fails the inventory job.

### 5.2 Case inventory

`tests/version-matrix/cases.json` is the single source of the cell list:

```json
{"id":"overlapping/v1.34.1-HEAD/repo/claude/default",
 "class":"overlapping","install":"v1.34.1","target":"HEAD",
 "tracking":"repo","providers":"claude","tier":"T0","file":"class-overlapping.bats",
 "advisory":false,"issue":null}
```

`tests/version-matrix/list-cases.py` prints the table for the job summary and
fails on duplicate ids, an orphan id, a class with no cell, or an `advisory`
cell without a follow-up issue. Extending the matrix is a data change plus a
bats test that consumes it, so the inventory and the executable cells cannot
drift apart.

### 5.3 Runtime and cost

`T1` numbers measured on `main` @ `a410ddf`, one repo-mode claude install then a
no-change upgrade, on a loaded machine (upper bound; hosted runners are usually
faster). `T0` is derived from the measured Bats weights rather than guessed:
`test_upgrade_partial_convergence_920.bats` is 200.0 s for 6 scenarios and
`test_upgrade_rename_carry_forward_927.bats` is 171.0 s for 5, i.e. ~33–34 s per
scenario of install + upgrade + assertion.

| Operation | `T0` | `T1`/`T2` |
|---|---|---|
| install | ~10 s | 99 s |
| upgrade | ~10 s | 69 s |
| plan | ~8 s | 40 s |
| cell (install + 2 upgrades + checks) | ~35 s | ~280 s |

| Job | Cells | Estimated worst case |
|---|---|---|
| `class:none` | 7 (1 `T1`, 1 `T2`) | ~13 min |
| `class:non-overlapping` | 5 (1 `T1`) | ~8 min |
| `class:overlapping` | 6 (1 `T1`) | ~9 min |
| `class:structural` | 5 (1 `T1`) | ~8 min |
| `class:renamed` | 3 (1 `T1`) | ~7 min |
| `providers` | 4 | ~5 min |
| `paths` | 4 | ~4 min |

These are **estimates to be replaced by hosted measurements** before any cell is
promoted to blocking — the repository's own rule (`tests/.ci-shard-weights.json`
`_method`) is that weights are measured, not guessed. The implementation PR must
record the first hosted run's per-class wall clock in `cases.json` and in the PR
evidence, exactly as the shard weights do.

Cost is wall clock and reviewer attention, not money: the repository is public,
so hosted Ubuntu minutes are free. The scarce resources are the per-job cap, the
developer's wait, and the number of red cells they must triage.

### 5.4 Advisory versus blocking

A cell is **blocking** at introduction only if it passes on `main` today, so a
red means a regression rather than an unimplemented feature.

| Blocking from the first merged PR | Advisory (visible red, not required) |
|---|---|
| `matrix-inventory` | all `L` (=`v1.27.1`) cells, until `#925` |
| `class:none` (all but `L`) | `class:structural` TOML/frontmatter cells, until `#927`'s second slice |
| `class:overlapping` (all but `L`) | `class:renamed` general-lineage cell, until `#927`'s second slice |
| `class:non-overlapping` (all but `L` and retarget) | retarget (`#963`) |
| `paths` (`repo` pair) | `stealth`/`external` variants until measured once |
| `providers` `codex`, `all` | `opencode` cells until `#933`'s manifest is the only provider list |
| | `T2` `L` cells |

Rules:

- **Advisory is not silent.** The job still exits non-zero; the check is simply
  not in the required list, and the job summary prints an "advisory" column.
  `continue-on-error: true` is forbidden — it erases the signal.
- **Promotion:** one green run on `main` and one on a PR, a measured weight in
  `cases.json`, and the class owner's sign-off in the promoting PR.
- **Demotion** requires an issue number and an entry in §6. Silence is not a
  state a cell can be in.
- **Expected red** is a case field, not a skip: `expected_red: "#963"` runs the
  assertions, fails, and reports the issue. That keeps the failure visible
  without breaking the branch, and removes itself when the issue closes.

### 5.5 Failure reporting

Four layers, all naming the same id:

1. **Test title** — `[class] install->target tracking providers (case-id)`.
2. **Annotation** — `::error title=<case-id>::<assertion> — <first divergence>`.
3. **Artifact** — `case.json` plus, when present, the plan JSON, the apply
   report, and the conflict report directory, uploaded with
   `actions/upload-artifact` (`if: failure()`, 14-day retention).
4. **Summary** — a `$GITHUB_STEP_SUMMARY` table, one row per cell: id, status,
   which assertion failed, plan artifacts that were not `up-to-date`, and the
   report path.

The rule that makes this work: the harness never reports a class-level result.
Only cells report, and every cell is its own bats `@test`.

### 5.6 Existing jobs

Unchanged: the 12 sharded Bats shards, the macOS bash 3.2 subset, static checks,
and `security-recovery`. `docs/release-verification.md` should gain the matrix
job names when they become required checks — a follow-up docs change, not part
of this slice, so the release gate and the required-check list stay one list.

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
`git check-ignore .rig-backup/x` exits 1. The transaction journal
`.rig/.rig-backup/.in-progress` is likewise unignored in repo/local tracking.
`external`/`stealth` are unaffected because backups land in the external root.

Consequences: one upgrade dirties the user's repo with 110 untracked evidence
files, and `git add -A` stages them. That is exactly the failure #903 closed for
reports, still open for backups.

This slice does not fix it: the fix is a product change (an ignore entry, and a
decision about whether `.rig-backup/` belongs in `.rig/.gitignore`, the project
root `.gitignore` if one is Rig-owned, or `info/exclude`). Recommendation: file
it as its own issue, link it from `cases.json` as `expected_red` on A3b so the
matrix is honest from day one, and promote A3b to blocking when it closes.

### 6.2 Retarget refusal (`#963`)

A customized *converted* file does not converge after `installer/upstream-repo.txt`
or the base branch changes: the resolver renders the historical template with
the current slug, so the recorded hash never matches and the file is preserved
whole. The `non-overlapping/retarget` cell reproduces this in one upgrade. It is
advisory and `expected_red: "#963"` until that lands.

### 6.3 `L` cells may refuse before `#925`

An `L` (`v1.27.1`) baseline with a customization exercises four releases of
drift. `#930` and `#942` fixed the parts that were reachable; the parts that are
not reachable without a migration chain refuse with a stated reason. A refusal
(exit 3, named reason) is the *correct* behaviour today. The cell asserts the
refusal names a cause, not merely that it exits non-zero, so a generic "no
trusted historical base" without a reason fails even while `L` is advisory.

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
changed, and writes nine backup files (the converged file plus the
substitution-pass refreshes) that retention, not this matrix, must bound.

This is why A1 is defined by **effective change**, not by the classifier's row
set:

- A cell that asserted "every classification is `up-to-date`" would be red on
  every customized cell forever, and the obvious "fix" would be to weaken it
  until it proves nothing.
- A cell that asserted only "`converged == 0`" would pass a project that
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
| `T0` fixtures + A1 (agent-plan spelling), A2, A3a, A4 (tree half), A5, A6 | this slice | Yes | — |
| A1 `rig plan` spelling, plan-hash half of A4, A7 | `#924` | Shim falls back to `agent-plan` | `#924` |
| `L` cells converging rather than refusing | `#925` | Assert the refusal is named | `#925` chain |
| `--no-tags` LTS cell (proves the chain, not the resolver) | `#925` | No | `#925` |
| Journal-level idempotence (op-level, not tree-level) and recovery cells at the four kill points | `#926` | Tree-level A2 only | `#926` injection points |
| `structural` TOML/frontmatter cells | `#927` | JSON key merge only | `#927` slices 2–3 |
| `renamed` general-lineage cell | `#927` | Table rename only | `#927` slice 4 |
| `retarget` cell green | `#963` | Expected-red | `#963` |
| Backup ignore (A3b green) | new issue | Expected-red | backup ignore fix |
| Required-check list in `docs/release-verification.md` | docs | No | one green cycle |

**Land now, in this order:** `cases.json` + inventory job; `T0` fixture builder
with the three drift guards; `class:none` and `class:overlapping` cells (they
cover the convergence and conflict contracts that already exist); A5 reporting;
the `paths` job. Then add classes as their product work lands, promoting each
per §5.4.

**Do not land now:** any cell that would need a product change to be green
(`structural` TOML, `renamed` lineage, retarget) as blocking; the nightly
full-product expansion; a `--conflicts=ask` cell (needs a pty, and agent mode
never prompts); downgrade cells.

**Coordination:** `docs/INDEX.md` and `README.md` are owned by other lanes. This
file needs an index row and no README link; the #928 runbook lane owns the
README/`how-it-works.md`/`/rig-upgrade` links. `docs/upgrade-runbook.md` is
being written by another lane — this document references the path but adds no
link assertion, so it does not depend on that file's merge order.

---

## 8. Risks

| Risk | Impact | Mitigation | Detect |
|---|---|---|---|
| Runtime exceeds the per-job cap as cells grow | Matrix becomes the critical path; reviewers start ignoring it | Per-class jobs; fixed PR set; nightly for breadth; measure before promoting | Job timeout, inventory job's own estimate check |
| Fixture drift: a new `installer/` helper is not copied, matrix green against a stale install | False confidence in exactly the code under change | §4.3 helper-completeness assertion; `T2` anti-drift cells | Fixture test fails on `sha256`/manifest-set mismatch |
| `T0` minimal templates hide a real-file-set bug | Green matrix, broken full install | One `T1` cell per class | `T0` vs `T1` disagreement |
| Determinism assumption is wrong (a file legitimately embeds a path) | A4 fails for a non-bug; people widen the allowlist until it proves nothing | Allowlist is a checked list with issue citations, compared both directions | A4 names the differing path and both digests |
| Flaky environment (git identity, locale, random session ids) | Intermittent red on an unrelated PR | A6 sandbox; per-case `HOME`; `TZ=UTC`/`LC_ALL=C`; session dirs excluded | Flake rate per cell in the summary |
| Blocking on an unimplemented feature | Matrix red on every PR; disabled within a week | Advisory/blocking table §5.4; promotion rule | Required-check list diff |
| Provider list duplicated in the matrix | Matrix stops covering a new provider, or covers a removed one | Read `installer/opencode-capabilities.json` (#933) | `test_opencode_claim_consistency.bats` |
| A default-branch rename or tag rewrite breaks `T2` | Real-tag cells fail for a reason unrelated to the change | `T2` pins tags by name and asserts the tag list it expected | `T2` failure names the missing tag |
| Matrix files outside the shard planner are forgotten | No cells run, checks stay green | Static job matrix + inventory job asserts files exist and ids are claimed | Inventory job |
| Adverse selection in "empty plan" | A1 passes vacuously on a project that re-merges forever | Define A1 by effective change (report journal + tree digest), not by classifier rows | A cell with an injected no-op write fails A1 |
| `.rig-backup` defect lingers as expected-red forever | A3b never enforces anything | `expected_red` requires an open issue; inventory fails on a closed issue | Inventory job |

---

## 9. Open questions

1. **Support floor.** Is `v1.27.1` the LTS this matrix must carry, or is the
   floor `v1.29.0` (where `#925`'s first migration starts)? This changes five
   cells and the nightly set. *Recommendation:* `v1.27.1` — it is the version
   the two real pilot bugs were filed against, and the honest floor until a
   documented policy says otherwise.
2. **Is path independence required across absolute paths, or only across runs
   in one path?** The broader claim is what makes "reproducible" meaningful, but
   it forces the allowlist. *Recommendation:* across paths, with the allowlist
   as specified; if the allowlist exceeds six entries, shrink the claim.
3. **First-release posture.** Required check from the first merged PR, or after
   one green cycle? *Recommendation:* after one green cycle on `main`, because
   the first hosted timings are also the measurement that promotes the weights.
4. **`--conflicts=markers` as a permanent PR cell** or rely on
   `test_upgrade_partial_convergence_920.bats`? *Recommendation:* one permanent
   cell — it is the only mode a human can resolve without a re-run, and it costs
   one `T0` cell.
5. **Nightly target.** `main` or the last tag? *Recommendation:* both — `main`
   catches drift early, the tag proves the released artifact.
6. **Who owns the backup-ignore defect** — a fix inside #928, or its own issue?
   *Recommendation:* its own issue, and #928 ships A3b as expected-red.
7. **Do we need more than two `T2` PR cells?** Every class wants one; cost says
   two on PR and the rest nightly. *Recommendation:* as specified, revisit if
   fixture drift is ever observed.
8. **Does the macOS subset ever run a matrix cell?** Today no: BSD `sed`/`stat`
   differences would double the matrix. The existing macOS subset already covers
   the installer under 3.2. *Recommendation:* no, and say so in the runbook.
9. **Where does `.rig-state.json`'s schema version enter the case record?**
   After `#924`, the record should capture it so a stale-schema cell is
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
      uniqueness, class coverage, file ownership, and issue-tagged skips.
- [ ] `T0`, `T1`, `T2` builders exist with all three drift guards, and a test
      proves each guard fails when its invariant is broken.
- [ ] A1–A6 are implemented as separate assertions, each with a cell that fails
      when the assertion is inverted (`T2` or a fault-injected `T0` cell).
- [ ] `class:none`, `class:overlapping`, `class:non-overlapping`, and `paths`
      are green on `main` and blocking; every other cell is either green or
      `expected_red` with an open issue.
- [ ] A failing run names the case id in the test title, the annotation, the
      artifact, and the summary; a deliberately broken cell demonstrates it.
- [ ] Hosted per-class runtimes are recorded in `cases.json` and quoted in the
      PR evidence.
- [ ] `docs/release-verification.md` lists the matrix checks once they are
      required, in the same change that makes them required.
- [ ] `docs/INDEX.md` has this document's row (owned by the index lane).

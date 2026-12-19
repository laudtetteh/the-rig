# Upgrade reproducibility matrix (#928)

Status: **partially implemented.** The first CI slice now runs as
`.github/workflows/reproducibility.yml`: 34 installer-level cells over the four
axes, nightly and on manual dispatch. One of those cells is an A4 path pair: it
runs at two absolute roots and compares the normalized trees, so the matrix
executes 35 root-runs. §1.1 records exactly what that workflow
proves and what is still manual. The rest of this document is the **target
contract** for the per-case `T0`/`T1`/`T2` harness, which is not implemented yet:
it remains the design the implementation lane follows, and the place to look
before changing a case, an assertion, or the required-check list.

Scope of this slice: the matrix only. The operator runbook
(`docs/upgrade-runbook.md`) shipped separately in #975; state retention remains
a separate #928 slice owned by another lane. Nothing here changes product code.

Basis: `main` at the v1.38.0 release candidate, `VERSION` 1.38.0. The [epic #916](https://github.com/laudtetteh/the-rig/issues/916)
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
| Converges | A1 | Yes for `none`, `overlapping`, and `renamed`, with the substantive spelling "no byte-changing action remains". The "classifier reports nothing" spelling is still not the contract (a converged customization is re-reported every run, §6.4) | `#924` only for the `rig plan` spelling |
| Idempotent | A2 | Yes for `none`, `overlapping`, and `renamed` | — |
| No evidence stageable | A3 | Reports yes; backups are ignored in `repo`/`local` (#980), `external` (#1013), and `stealth` | — |
| Path independent | A4 | One cell (`previous/repo/claude/customized`, `roots: 2`) compares two roots after an identical baseline install and upgrade: normalized digests match, and any differing file is named. Comparator reproduced locally (112-file `repo`, 72-file `stealth`); the previous→`HEAD` cell awaits its first run | `#924` for the plan hash half |
| Failure names the case | A5 | Not applicable until the matrix exists | — |

## 1.1 What runs today (the CI slice)

`.github/workflows/reproducibility.yml` is deliberately separate from `ci.yml`,
is **not** triggered by `pull_request`, and is **not** a required check. It
exists so that "an upgrade preserves user work and then stops changing the
tree" can be proven against real installers, not only against the unit-level merge
cases. The workflow is designed to prove that; **no hosted cell has completed
yet**, so the property remains unproven until the first green run.

One job per cell, each independent. A single-root cell is bounded at 20 minutes
(15-minute design target); the two-root A4 cell is bounded at 45 because it
executes the eight installer invocations (baseline merge plus three upgrades, in
two roots). The bound is an expression in `matrix.roots`, so the single-root
budget never grows to hide a slow pair:

1. check out with tags, and archive one release baseline
   (`previous` = the newest tag below `VERSION`, or `current` = `HEAD`);
2. run **that release's own** `install.sh --strategy merge` against a fresh
   repository, with stubbed `claude`/`codex`/`opencode` binaries and a
   throwaway `HOME`;
3. apply the class's customization to a process file the matrix derives from
   the installed tree (never from a hardcoded path): nothing (`pristine`), an
   appended line at a path the release does not change (`customized`), or a
   user rewrite of a path the release does change (`conflict`);
4. run the current `install.sh --strategy upgrade`, and require exit 0, the
   user marker intact, zero review for `pristine`/`customized`, and at most one
   flagged artifact for `conflict` (flagged = converged-with-conflicts +
   skipped-customized + skipped-conflicts);
5. run the same upgrade a second time and require `RIG_UPGRADE_REVIEW_REQUIRED=0`
   and `Updated: 0`, recording which paths, if any, moved;
6. run it a **third** time and require the same, plus a byte-identical tree
   digest to the second run. This is the real stability claim, and it is what
   catches a tree that only settles after two runs. In the measured
   `v1.35.0 → HEAD` pair the second run rewrites the legacy
   `.rig/memory/.rig-manifest` once after a version-boundary upgrade (the
   customized file's converged hash is re-recorded); the third run is a no-op.
   The cell records that as `second_upgrade_digest: repaired` rather than
   failing, and the third run is the assertion;
7. run `rig upgrade rollback --last --dry-run` and require a printed plan. When
   the baseline is already `HEAD` the first upgrade changes no byte, writes no
   report, and `rollback --last` correctly exits 69 with "no upgrade reports
   found"; the cell asserts that this is the genuine no-op case and records the
   rollback as not applicable instead of inventing an empty plan;
8. `git add -A` and require that no `upgrade-reports/`, `upgrade-conflicts/` or
   `.rig-backup/` path is stageable.

**A4 (path independence) in the same workflow.** One case in
`tests/repro-matrix-cases.json` carries `"roots": 2`
(`previous/repo/claude/customized`). Steps 1–8 then run twice, in two
different absolute project roots that also differ in parent directory and
project name, with two separately
archived baselines and two different checkouts of the tree under test (root A
uses the workflow checkout, root B a `git archive HEAD` of it). After both
roots pass, `tests/repro-matrix-path-pair.py` builds a canonical digest per
root — `mode & 0777`, relative path, and SHA-256 of the bytes with every
literal and physical `<TARGET>`/`<RIG_DIR>` occurrence replaced and the
`.rig/.rig-state.json` run timestamp replaced by `<RUN_TIMESTAMP>` — and fails
naming the first differing file if the digests differ. The comparison record
is written to `path-pair.json`; `case.json` gains `roots`,
`path_independence`, and `path_pair_digest`. The normalizations are exactly the
differences a fresh install reproduces (`.claude/settings.json` hook commands,
`.rig/install-targets.json`, and `.rig/.rig-state.json`), so any other
difference is a real defect, not noise. The pointer-file substitution is
implemented for `stealth`/`external` pairs but this cell does not exercise it;
those pairs stay manual (below).

**The markers cell.** `previous/repo/claude/markers` upgrades with
`--conflicts=markers` and proves the one mode a human resolves without a
re-run. It cannot reuse the adjacent release pair: `previous` currently
resolves to the newest tag below `VERSION`, and that pair ships no template
text change, so members of `tests/repro-matrix-cases.json` can pin the concrete
`baseline` the class needs. The cell pins `v1.36.0`, which has a real multi-hunk
process-file delta to `HEAD`. `tests/repro-matrix-markers.py` derives the
overlap from that pair instead of hardcoding a path: it requires two separated
changed blocks, replaces the first block in the installed baseline with a
two-line user block, and records a line from the last block as the
non-conflicting upstream evidence. The cell then requires, in order: the four
diff3 boundaries (`<<<<<<< yours`, `||||||| base`, `=======`,
`>>>>>>> incoming`) present and ordered; the user's block inside them; the
incoming evidence after the closing marker; exactly one flagged artifact with
review required; and one bounded (`≤50` conflicts, untruncated) report under
`$RIG_DIR/upgrade-conflicts/` whose `mode` is `markers` and whose resolutions
are `markers`. The second and third upgrades run with the same flags and must
keep the markers and user block, report `Updated: 0` with zero review, and
leave a byte-identical tree — the same stability contract as every other cell.
Local evidence: on the `v1.36.0 → HEAD` pair the helper selected
`.rig/processes/SHIP_WORKFLOW.md` line 261 and the incoming evidence line
`RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 1`; `git merge-file --diff3`
emitted all four boundaries with both user lines inside and the evidence after
the closing marker. No hosted markers cell has completed yet, so this cell is
advisory like every other unhosted cell.

| Axis | Values |
|---|---|
| installer version | `previous` (newest tag below `VERSION`), `current` (`HEAD`) |
| tracking mode | `repo`, `local`, `external`, `stealth` |
| provider set | `claude`, `codex`, `opencode`, `both`, `all` |
| customization class | `pristine`, `customized`, `conflict`, `markers`, `non-overlapping`, `overlapping`, `structural`, `renamed`, `crash`, `global`, `rollback` |

The class axis carries the four original customization classes plus the seven
cells added for the remaining #928 coverage. §1.2 defines them; the first four
keep their original fixtures unchanged.

The product is 440 cells; 34 are scheduled and the other 406 are excluded with a
written reason. The class axis has 11 values: the four original customization
classes and the seven cells in §1.2. The scheduled set is: the three original
non-markers fixture classes (`pristine`, `customized`, `conflict`) at every
tracking mode at the previous baseline with `claude` (12 = 3 × 4), every
provider at `repo`/`pristine` (4, beyond `claude` above), the `all` provider
with both customization classes (2), current-baseline `pristine` at every
tracking mode (4), every provider at current `repo` (4, beyond `claude`
above), one markers cell (1), and the seven cells in §1.2 (7).
`tests/repro-matrix-cases.json` is
the single source; it cannot drift into
a green no-op because `tests/repro-matrix-plan.py` fails when a combination is
neither scheduled nor excluded, when an exclusion has no substantive reason,
when a case is duplicated, or when an axis value loses its last case.
`tests/test_reproducibility_matrix.bats` proves that validator and the
workflow's own wiring, with a seeded negative for each assertion. One of the 34
cells (`previous/repo/claude/customized`) carries `"roots": 2`; the plan
validator fails if no case is marked, so A4 cannot silently drop out of the
matrix. That cell still counts once in the 34, but executes 35 root-runs.

### 1.2 The remaining #928 cells

Seven cells close the gaps §1.1 originally left manual. Each is a real case with
its own job, so a failure names the case; each adds at most one installer
invocation beyond the standard baseline plus three upgrades, so it stays inside
the single-root 20-minute budget.

| Class | Baseline | Axis | What the cell asserts |
|---|---|---|---|
| `non-overlapping` | pinned `v1.36.0` | `repo` / `claude` | The user inserts a line in a process file the release changes, at a location it does not touch. The upstream hunk must apply beside the insert, nothing may be flagged for review, and the second and third applies must change no byte. |
| `overlapping` | pinned `v1.36.0` | `repo` / `claude` | A two-block overlap is seeded from the release pair, then upgraded in the default `ours` mode. Every non-conflicting upstream hunk must apply, the user's side of the overlap must be kept, no diff3 marker may be written, and exactly one bounded report with `mode: ours` must name the path. |
| `structural` | `previous` | `repo` / `codex` | The baseline already writes the managed `project_doc_fallback_filenames` key and `merge-codex-config.py` is unchanged across the pair, so the cell strips that managed assignment, prepends the user's `model = "gpt-5"`, and requires the upgrade to merge the managed key back in beside it. Both keys must survive, the fallback list must contain `CLAUDE.md`, the file must still parse as TOML, nothing may be flagged, and a re-run must change no byte. |
| `renamed` | pinned `v1.27.1` | `repo` / `claude` | A user edit on `.claude/commands/task.md`, the path the release renames. The edit must land on `rig-task.md`, the preserved old path must keep it, and the apply must be review-free. |
| `crash` | `previous` | `repo` / `claude` | A `cp` shim on `PATH` blocks on a selected destination; the harness SIGKILLs the installer mid-write. `install.sh --recover` must remove the half-written created file and clear both `.in-progress` and `.layer-in-progress`; the replay must restore the incoming bytes, record the hash in the manifest, and stop moving. |
| `global` | `previous` | `repo` / `both` | A `--global-only` upgrade of both real roots under a throwaway `HOME`. It must write exactly one report under `$HOME/.rig/upgrade-reports` naming `layer: global`, both provider roots, real changes and finalized backups; the second run must report `Updated: 0`, add no report, leave no recovery journal, and write nothing into its invocation directory. |
| `rollback` | `previous` | `repo` / `claude` | The first upgrade must leave a restorable report. `rig upgrade rollback --confirm` must exit 0, print its completion line, and put one modified path back to exactly the bytes in the pre-upgrade backup the report names; the replay must re-apply that path (a positive `Updated` count and the upgraded bytes restored), converge, and the final apply must change no byte. |

The taxonomy is four cells, not one, because #928's own acceptance says a
failure must name the class: folding them into a single composite cell would
report "the taxonomy failed" and hide which hunk-level path broke. `crash`,
`global` and `rollback` are scenario classes rather than fixtures; they use the
class axis because that is the axis a failure is named by.

Three of the cells pin a baseline for the same reason the markers cell does: the
adjacent release pair ships no overlapping process-file text delta and no
rename, so `non-overlapping` and `overlapping` pin `v1.36.0` and `renamed` pins
`v1.27.1`. Pinning is
limited to those four classes (markers included) by the plan validator and the
harness test — a
pinned baseline is only honest where the selected release pair carries the
fixture shape the class depends on.

**Seeded failures.** The workflow at `aeb7ec6` has no branch for any of these
seven values: its class dispatch ends in `fail "unknown customization class
'$CLASS'"`, and its cell never runs `--recover`, `--global-only`, or `rollback
--confirm`. Every new cell therefore fails against `aeb7ec6` with that message
(or the missing-branch structural error) before reaching an installer, and
`tests/test_reproducibility_matrix.bats` encodes the failure as a seeded
negative: removing one arm or one flag from the workflow must be rejected by
the checker.

**What this slice does not prove, and what stays manual:**

- **Path independence beyond one root pair.** A4 is covered for one cell:
  `repo` tracking, `claude` only, one previous-baseline → `HEAD` pair, at
  two roots on one runner. `repo`/`local`/`external` pairs, provider variation
  and the cross-machine claim stay manual until the `paths` job in §4 runs the
  full set. The plan hash half of A4 also waits for `#924`.
- **The full customization taxonomy across every baseline and provider.**
  `conflict` is a whole-file user rewrite, `markers` resolves a real hunk
  overlap in place, and §1.2 adds `non-overlapping`, `overlapping`,
  `structural` and `renamed` cells at one baseline each. What stays with the
  target harness is the cross product: every class at every baseline, provider
  and tracking mode, and the `T1`/`T2` tiers that prove historical file sets
  rather than one release pair.
- **Crash recovery at every kill point.** §1.2's `crash` cell kills one copy
  mid-write and requires `--recover` plus a converging replay. The four kill
  points (before copy, mid-copy, after copy, after commit) and the journal-level
  idempotence assertions stay with `#926`'s kill matrix; the cell proves the
  contract survives through the real installer at a release boundary, not the
  full injection matrix.
- **The global layer beyond one upgrade.** §1.2's `global` cell upgrades both
  provider roots once from a previous baseline and asserts the report, the
  no-op second run, and the absence of a project write or recovery journal.
  Global rollback, the shared external-root lock across different homes, and
  the Codex trust path stay with their own suites. OpenCode still has no global
  layer, and the cell does not invent one.
- **Rollback restores every type of change.** §1.2's `rollback` cell confirms
  one restore and compares the bytes of one modified path against the report's
  pre-upgrade backup. Created-file deletion, refusal after a later user edit,
  and the exit-code contract (0/3/70) stay with the rollback suites. Every other
  cell still asserts only a dry-run plan, and a current-baseline cell
  legitimately has no report to roll back.
- **Per-case reporting (A5).** A failure names the cell in the job name and
  uploads `case.json` plus logs, but the honest "never report a class-level
  result" contract in §5.5 belongs to the harness.
- **Runtimes.** No hosted measurement has been recorded yet. Locally a
  single-root cell (four installer invocations) took 535–1046 s while another
  test suite ran in parallel on the same machine (installer runs are
  CPU-bound), so treat ~6–10 min per local cell as an upper bound before
  promotion and expect hosted runners to be faster. The A4 pair is the only
  cell with eight installer invocations. On 2026-12-12 one root's baseline plus
  three upgrades measured ~31 min at load average ~22 (the same work as the
  535–1046 s range, on a much busier host), and the pair did not finish inside
  an hour there. That ~31 min/root figure is a saturated local host with other
  installer lanes running, not a hosted-runner measurement: hosted runners are
  expected to be faster. The job bound is therefore 45 minutes for the pair and
  stays 20 for every single-root cell: 45 is above twice the documented
  single-root upper bound (2 × 1046 s ≈ 35 min), so it is a hosted projection
  with headroom, not a guarantee that every hosted pair finishes inside it. The
  raised bound never applies to a single-root cell. 34 cells (35 root-runs) at
  the default 20-job concurrency
  should still settle in two waves. Replace these figures with the first hosted
  per-job wall clock before promoting anything to required. The `crash` and
  `rollback` cells add one extra installer invocation each (the killed upgrade
  and the replay after the confirm) inside the same single-root budget, so
  their runtimes need the same hosted measurement as every other cell. On
  2026-12-13 the `global` cell passed locally in 1994 s for one baseline merge
  plus two global upgrades while three unrelated installer lanes ran installer
  suites on the same host. That is a saturated-host number, not a hosted
  measurement, and it is recorded here so the first hosted run can be compared
  against it rather than promoted on a projection.

This workflow does not replace `ci.yml`'s shard plan, does not add a check to
branch protection, and must not be added to the required-check list. See
`docs/release-verification.md` for the optional-nightly wording.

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
- A **run** is one installer invocation. The shipped cells are 4 runs (baseline
  merge plus three upgrades under test). An A4 case is **4 runs per root at two
  roots** — eight installer invocations — so it adds runs without adding a
  case.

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
| `A` — adjacent | newest tag minus one (`v1.35.0` today) | The single most common upgrade: last release to HEAD. Cheapest cell, highest traffic. |
| `N` — latest release | newest tag at the time of writing (`v1.37.0`) | Distinguishes "upgrade to unreleased HEAD" from "upgrade to a released tag"; catches resolver behaviour that assumes the target and baseline are both tags. |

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
| `repo` | `.rig/` tracked; reports under `.rig/`; project-root backup base | every class |
| `local` | `.rig/` via `.git/info/exclude`; same roots, different git visibility | `none`, `structural`, a `paths` pair |
| `stealth` | RIG_DIR outside the checkout; ignored adapter paths; `.rigpath` written | `none`, `non-overlapping`, `overlapping`, a `paths` pair |
| `external` | explicit `--rig-dir` outside; `.rigpath` written; different backup base | `backup-ignore` advisory on PR until hosted green; every class nightly |

The report and backup roots themselves are documented once, in the
[upgrade runbook §3](upgrade-runbook.md#3-where-reports-and-backups-live).
This matrix does not restate that table: it changes with product behaviour
(#980 moved the `repo`/`local` ignore entries), and a copied table drifts.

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
| `structural` | User changed one key in a structured file (`.codex/config.toml`, command frontmatter) where the release changes other keys. Must apply every other key. `settings.json` is not a structural fixture: it is merged by `merge_settings_json`, which `#927` deliberately leaves outside the convergence engine. |
| `renamed` | User customized an artifact whose path the release renames: one table rename (`/task` → `/rig-task`) and one unmatched-content rename carried by lineage. Must land on the successor and preserve the old path. |

These five classes are the target harness's fixture taxonomy. The shipped CI
slice also uses the class axis for three scenario cells that are not fixtures —
`crash`, `global` and `rollback` — because the class axis is what names a
failure. Their assertions and axes are in §1.2, not duplicated here.

### 2.6 The PR case set

`L`/`A`/`N` are the three baseline tags, `T1` the full-template fixture, `T2`
the real-tag fixture ([§4.1](#41-fixture-tiers)). Cases are split by **expected
outcome**, because a job cannot be required if one of its cases is expected to
fail ([§5.1](#51-workflow)):

**Required cases — green after `#1014` (21)**

| Job | Cases | Composition |
|---|---|---|
| `class:none` | 7 | `L`,`A`,`N` × `repo`; `A` × `local`; `A` × `stealth`; `A`×`repo` `T1`; `A`×`repo` `T2` |
| `class:non-overlapping` | 5 | `A` × `repo`,`stealth`; `A`×`repo` `T1`; `A`×`repo` `T0` `retarget-t0`; `A`×`repo` `T2` `retarget-t2` |
| `class:overlapping` | 7 | `L`,`A`,`N` × `repo`; `A` × `stealth`; `A`×`repo` `--conflicts=markers`; `A`×`repo` `T1`; `A`×`repo` `T2` |
| `paths` | 2 | A4 pairs at two absolute roots: `repo` and `stealth`, `A` → `HEAD`, `non-overlapping` |

**Promotion-pending cases — build now, required after one hosted green (13)**

| Job | Cases | Composition |
|---|---|---|
| `class:structural` | 5 | `A` × `repo`,`local`; `N` × `repo`; `A`×`repo` `T1`; `A`×`repo` `codex` |
| `providers` | 4 | `A`×`repo`×`codex`,`opencode`,`all` (`none` class); `all`×`structural` |
| `class:renamed` | 3 | `L`×`repo` `T2` (`task.md` → `rig-task.md`); `A`×`repo` `T0`,`T1` (synthetic rename) |
| `backup-ignore` | 1 | `A`×`external` A3b, with a real `v1.35.0` baseline |

**Expected-red cases — advisory job, one named open issue each (0)**

No current case is expected red. Keep the bidirectional `red:<issue>` contract
for future defects; a closed issue cannot support an expected-red case.

`#963`, `#984`, and `#980` are closed and shipped in v1.36.0. The three
`renamed` cases are green and live in the promotion-pending `class:renamed`
job. After #1013, the external backup case is green and promotion-pending too.

A3b is asserted inside every `repo`/`local` class case. The dedicated external
case exercises its distinct code path and becomes required after a hosted green.

`local` keeps its own cases because it is a different code path: `.rig/` is
excluded wholesale via `info/exclude`, so `.rig/.rig-backup` cannot be staged
there, while the project-root `.rig-backup/` is covered by the `#980` entry.
`repo` proves nothing about it.

The `L` cases are green, but they do not share one outcome. `L` `none` is green
with **zero** `converged-partial` (71 updates on the first apply, clean second
apply). `L` `overlapping` is green with **exactly one** `converged-partial` and
review required on the first apply, then a clean second apply. `L` `renamed` is
green after `#984`: apply 1 carries the customization, apply 2 is a no-op, and
deleting the preserved old path keeps the customization. §6.3 has the measured
rows.

Total: **34 cases, 36 root-executions** (the two `paths` cases run at two
roots). Adding a case requires the measured runtime of the job it joins and one
sentence naming the code path it covers that no existing case covers. Deleting
one requires the same, inverted — a case is the only evidence for its claim.

The nightly run adds: `L`,`N` → `tag` real-tag cases for every class;
`external` across all classes; `opencode`/`all` across all classes; and `none`
provider. `renamed` `A`/`N` cannot have a real `T2` case: the real delta ships
no rename, and injecting one leaves the old path untracked in the baseline
manifest, which the resolver correctly refuses. It also adds the `--no-tags` LTS
migration case **once `#925` lands**; until then that case does not exist and is
not in `cases.json`. Nightly is where coverage grows; the PR set stays fixed so
its cost stays predictable.

---

## 3. Assertions

Every case runs the same five checks, plus the two supporting invariants at the
end of this section. A case that cannot run one fails; it is never partially
green.

**Apply strategy.** Every apply is `--strategy upgrade` (human mode), never
`--strategy agent-upgrade`. `agent-upgrade` exits 3 with `status: refused`
whenever any file is preserved for review, which would collapse the expected-red
refusals and the harness's own failures into the same exit code. The read-only
classifier in A1 is the only place `--strategy agent-plan` is used.

### A1 — Plan is empty after apply

"Empty" means **no action would change a byte on the next run**. It does not mean
"the classifier has no rows", and the difference is not academic — see §6.4.

Run the read-only classifier after the upgrade, then confirm the emptiness from
the apply side:

- **Classifier (today):** `install.sh --project-only --project-agent <set>
  --target <p> --project-name <n> --tracking <mode> --rig-dir <rig-dir>
  --strategy agent-plan` — JSON on stdout, no writes. `--rig-dir` is required for
  `--tracking external` (without it the installer exits 1 with
  `--tracking external requires --rig-dir <path>`); pass the same external root
  the upgrade used. Pass the same `--base-branch` the case installed with; the
  `retarget` variants use `develop`. Read `summary` and `conflicts`, not only the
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
- **Accepted `L` outcomes:** the accepted first-apply result depends on the
  class. `L` `none` reports zero `converged-partial` and zero conflicts; `L`
  `overlapping` legitimately reports exactly one `converged-partial` with review
  required; `L` `renamed` reports one `carried-forward` and review 0. In every
  green `L` case the second apply and the classifier must report zero conflicts
  (§6.3). The first install also leaves
  `user-owned-preserved`/`user-owned-untracked` rows; those are passes.
  `no trusted historical base` is **not** an accepted outcome for the `T0`/`T1`
  fixtures this matrix uses; if it appears, the case fails and names the path.
  The real-baseline `T2` retarget case is green after `#1014`: its legacy
  baseline is proven by the manifest hash (§6.2).

### A2 — Apply is idempotent

Apply the same target twice with no upstream change in between. The second
apply is also A1's apply-side evidence.

- **Pass:** the second run exits 0, `RIG_UPGRADE_REVIEW_REQUIRED=0`, its report
  journal contains no `created`/`modified`/`deleted`/`mode-only` operation
  (usually: no report at all), and the tree digest from A4 is unchanged.
- A third run must also be a no-op, which catches a "stabilises after two runs"
  bug that a two-run check cannot see.
- **Not** an idempotence failure: the backup and preflight-snapshot directories
  a no-op run still writes (measured on a fresh HEAD install with one converged
  customization: 132 new files, §6.4). Bounding them is retention's job. What
  must be empty is the *operation* list.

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
intersection is non-empty and verified for the current pair — on a default
`v1.27.1` install the commands shared with `HEAD` are `rig-help.md` and
`rig-status.md`. The old `rig-upgrade.md`, `rig-gaps.md`, and `rig-propose.md`
paths were renamed on `HEAD` to `rig-self-upgrade.md`, `rig-self-feedback.md`,
and `rig-self-improve.md`, so they are not shared paths. Use the manifest
intersection, not the template intersection.

**Evidence discovery.** Do not hardcode the backup roots either; they differ by
tracking mode and by layer, and the observed set is not the whole set. The
canonical list of report, journal, backup, and preflight-snapshot paths lives in
the [upgrade runbook §3](upgrade-runbook.md#3-where-reports-and-backups-live);
it is not copied here because it changes with product behaviour. The harness
enumerates every directory named `.rig-backup` under the target (including inside
`.git/`), under `$RIG_DIR`, and under the external root, and applies the same
assertion to each. A mode or layer that gains a new root is covered without a doc
change.

The matrix-specific fact is which of those roots are stageable, not where they
are: after `#980` and `#1013`, `repo`, `local`, and `external` leave no stageable
backup path; `stealth` is clean. The assertion is per-root rather than per-mode,
so the next mode-specific ignore gap cannot hide behind another mode's green.

**Journal lifecycle.** A successful upgrade *renames* `.in-progress` to
`<ts>_<pid>`; after a passing run there is no `.in-progress` left. So:

- assert `git check-ignore -q <base>/.in-progress/x` for every discovered backup
  base that lives inside the worktree but outside `.git/` (Git never stages paths
  under `.git/`, so a `stealth`/`external` journal there is exempt by
  construction, not by ignore rule);
- assert no `.in-progress` directory remains after a successful run;
- leave "a *failed* run leaves `.in-progress` and it must never be pruned" to
  `#926` and retention — this matrix never injects a failure.

Then, in the target repository, for every cell whose report/conflict directory is
inside the worktree (`repo`, `local`):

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
- This asserts only. It does not re-plan the ignore entries (#903, #920, #919,
  #980 shipped those); a missing entry is a product bug, fixed in product code.
- **Status: `A3b` is green in `repo`, `local`, `external`, and `stealth`** —
  see §6.1. The dedicated external case stays advisory until a hosted green.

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
two roots today differs in the same three project files, plus `.rigpath` in
`stealth`/`external` (reproduced on `main` @ `78b27fe` for the first two, and
re-measured on `main` @ `d11fc52` for all three):

| File | Difference | Resolution |
|---|---|---|
| `.claude/settings.json` | every hook command embeds the absolute target | normalized: `<TARGET>` in the digest |
| `.rig/install-targets.json` | `project_root` is absolute | normalized: `<TARGET>` in the digest |
| `.rig/.rig-state.json` | records the wall-clock `last_successful_run` | normalized: the value becomes `<RUN_TIMESTAMP>`; every other field still participates |
| `.rigpath` (stealth/external) | records the absolute RIG_DIR | normalized: `<RIG_DIR>` in the digest |

**Literal and physical roots both substitute.** The installer records the path it
was given, but some writers resolve symlinks: on macOS a target under
`/tmp/...` appears as `/private/tmp/...` in the transaction log (reproduced), and
`realpath` of the two roots differs whenever the parent is a symlink. The digest
therefore substitutes, longest string first, the literal target root *and* its
physical form with `<TARGET>`, and the same two forms of `RIG_DIR` with
`<RIG_DIR>`. Use `pwd -P` in the root (or plain `realpath`, which is the only
form macOS ships — `realpath -P` does not exist there and exits 1 with
`illegal option -- P`). Both forms are recorded in `case.json`, so a future
substitution miss is diagnosable rather than invisible.

Normalizing is deliberate: allowlisting `settings.json` would hide a real
content difference in the most security-relevant file in the tree. After
normalization the bytes must be identical, or the case fails **and names the
file**.

The digest includes the mode because 19 files in a fresh install are executable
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

**Shipped slice.** `tests/repro-matrix-path-pair.py` implements the digest
above, and the workflow runs it for the one `roots: 2` case
(`previous/repo/claude/customized`): the second root gets its own baseline
archive and is upgraded by a `git archive HEAD` checkout at a different absolute
path, then steps 1–8 are asserted in both roots before the comparison. Locally
on `main` @ `d11fc52`, a fresh `repo` install into two roots differed in exactly
`.claude/settings.json`, `.rig/install-targets.json` and `.rig/.rig-state.json`;
after normalization the 112-file digests matched, before and after a no-op
upgrade (`Updated: 0` in both roots). A `stealth` pair matched at 72 target-side
files; its external Rig root is not in the digest, which is why
`stealth`/`external` pairs stay in the manual list. The complete
previous→`HEAD` cell did not finish on a loaded local host, and no hosted cell
has run, so the matrix claim stays advisory and unproven end-to-end until its
first green run.

### A5 — A failure names the case

Every test title is the case id:

```
[overlapping] v1.35.0->HEAD repo claude (overlapping/v1.35.0-HEAD/repo/claude/default)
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
| `T1` full-tree synthetic | Same three tags with `templates/project/` copied whole and the same per-tag fixture shapes | ~300 s (install 46–125 s, upgrade 69 s, plan 40 s) | The real current file set (103 files fresh, 229 after one upgrade and its backups), provider generation, fidelity. | Historical drift beyond the fixtures each tag models. |
| `T2` real tag | `git archive <tag>` from the CI checkout (`fetch-depth: 0`), run its own `install.sh` | ~300 s | Real historical tree **and** real historical installer. Anti-drift. | Nothing it does not run. |

**What the synthetic tiers do and do not prove.** `T0` and `T1` always run the
*current* `install.sh`, `installer/`, and generators — only the fixture artifacts
change between their tags. They therefore prove "today's code converges the file
shapes a release shipped", which is the code under change. They cannot prove
"an old installer produced this baseline" or "today's resolver understands a real
old tree", because the tree is synthetic and its `install.sh` is current. `T2` is
the only tier that proves historical behaviour; that is why every class with a
real historical delta keeps a `T2` case in the nightly set, and `none` and
`overlapping` keep one on every PR. The `A`/`N` `renamed` class is the exception:
its synthetic rename does not exist in a real tag, so it is `T0`/`T1` only
(§4.2).

The `T0`/`T1` split is the existing pattern from
`tests/test_upgrade_partial_convergence_920.bats` and
`tests/test_upgrade_rename_carry_forward_927.bats`; reuse their `_write_release`
shape rather than inventing a third one. Those files rewrite fixture content per
tag (`old`, `drift`, `renamed`), which is the property the matrix's builder must
keep — a recipe that only rewrites `VERSION` builds three identical trees and
tests nothing about drift.

### 4.2 Tag construction

1. `cp install.sh VERSION`, `cp -R installer`, then the tier's template subset.
2. Write the tag's **fixture shape**, then commit and tag `v<version>`. Every
   **fixture/customization class** (`none`, `non-overlapping`, `overlapping`,
   `structural`, `renamed`) must declare a `trigger` in `cases.json`: the path
   and the delta the class depends on. A fixture class with no trigger fails the
   builder. `paths` and `backup-ignore` have no fixture delta and are exempt;
   their `trigger` is `null` by definition (they assert tree equality and ignore
   behavior, not convergence). The required triggers:
   - `none`, `overlapping`, `non-overlapping`: one text artifact whose body
     changes between `A` and `N`, plus one whose body is unchanged.
   - `structural`: a real key change in `.codex/config.toml` (or a command
     frontmatter block) where the user's key and the upstream key are
     different keys. `A`/`N` have **no** frontmatter key change in their delta
     either, so those cases use a synthetic key change and declare it in
     `trigger`. `settings.json` is **not** a structural trigger — `#927`
     deliberately keeps it in the `merge` action, outside the convergence
     engine, so a `settings.json` case would test `merge_settings_json`, not
     `structural`.
   - `renamed`: an old path present in the baseline and its successor in the
     target. `L` uses the real `task.md` → `rig-task.md` rename and is green
     after `#984`. `A`/`N` have **no** real rename in their delta (`v1.35.0` →
     `v1.36.0` ships zero), so the fixture declares a synthetic rename and says
     so in `trigger`; the case tests the rename machinery, not a shipped rename.
     It passes at `T0`/`T1` because the baseline manifest records the synthetic
     old path. It cannot be a `T2` case: injecting the old path into a real tag
     leaves it untracked, so the resolver correctly refuses it as a customized
     untracked artifact rather than treating it as a rename.
3. The `T0` `L` subset must include at least one command path **shared with
   `HEAD`** (for the current pair, the default `v1.27.1` manifest intersection is
   `rig-help.md` and `rig-status.md`) in addition to the renamed
   `task.md`. The old `rig-upgrade.md`, `rig-gaps.md`, and `rig-propose.md`
   paths were renamed on `HEAD`, so they are no longer shared paths. Without a
   real shared path, A3's forcing step has nothing that survives both the
   baseline and the target, and the `L` `none`/`overlapping` cases exercise a
   file set nobody ships. The subset must also carry the pre-split global brain
   artifact that `#925`'s first migration moves.
4. A tag that differs only in `VERSION` is a builder bug; the fixture
   self-check in §4.3 fails it.
5. The baseline install runs `--strategy merge` against the baseline tag — a
   fresh install, never an upgrade. `write_upgrade_report` refuses to write for a
   run with no prior manifest, so a merge baseline cannot satisfy A3 by accident;
   the upgrade under test is always the second run.
6. The `HEAD` target is the working tree under test — no tag, no commit needed.
   The case id uses `VERSION+shortsha` computed from the checkout, so two PRs a
   day apart produce distinguishable ids.
7. Tags must be local-only: `git init`, no remote, no `git fetch`.

### 4.3 Fixture drift guards

The epic's named risk is a green matrix against a stale copy. Four checks, all
cheap:

1. **Helper completeness.** The build script derives its file list from
   `git ls-files install.sh VERSION installer/` plus `templates/project/bin/*`
   plus an explicit template allowlist. A test asserts every path in
   `git ls-files installer/` exists byte-identically (`sha256`) in every
   synthetic tag. A new `installer/*.py` that the fixture omitted fails here
   instead of turning a case red for the wrong reason.
2. **Tag non-identity.** Every pair of tags must differ in fixture bytes **or**
   in the command-name set. `A`/`N` share a name set by construction, so
   requiring both would fail a correct pair; what must fail is a pair that
   differs only in `VERSION`. The builder asserts at least one pair differs in
   command names and every pair differs in at least one artifact's bytes.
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
the sharded `ci.yml` suite is the complete-suite gate and its 15-minute planner
cap must not absorb a second, differently-shaped matrix. That suite ran 15
shards when this spec was written and runs 19 since the #1077 recalibration; the
cap, not the count, is the constraint this section relies on. This workflow is
not planned by `plan-ci-shards.py`, so its budget is a per-job hard stop
(`timeout-minutes: 20`) with a **15-minute design target** per job. The
15-minute rule still governs every shard in `ci.yml`; nothing here changes it.
Triggers: `pull_request` to `main`, `schedule` (nightly), `workflow_dispatch`.

The first slice shipped under the same principle as
`.github/workflows/reproducibility.yml` (§1.1): a separate, nightly/manual,
27-cell (28-root-run) installer-level matrix that is not a PR trigger. It is the bootstrap for
the harness described in this section, not a replacement for it.

Cases are grouped by expected outcome, not only by class, because a required
check cannot contain a case that is expected to fail and §5.4 forbids
`continue-on-error`:

| Job name (the check name) | Cases | Required? |
|---|---|---|
| `matrix-inventory` | 0 (validates `cases.json`) | yes |
| `version-matrix (class: none)` | 7 | yes |
| `version-matrix (class: non-overlapping)` | 4 | yes |
| `version-matrix (class: overlapping)` | 7 | yes |
| `version-matrix (paths)` | 2 (4 runs) | yes |
| `version-matrix (class: structural)` | 5 | advisory until first hosted green |
| `version-matrix (providers)` | 4 | advisory until first hosted green |
| `version-matrix (class: renamed)` | 3 | advisory until first hosted green |
| `version-matrix (expected red)` | 2 | never required while an issue is open |

`class:renamed` is a class job now that `#984` is closed and
`tests/test_upgrade_rename_carry_984.bats` is 7/7 green on `main`. Its `L` case
runs at `T2`; the `A` cases are `T0`/`T1` because that baseline ships no real
rename (§4.2). It is advisory only because it has not had a hosted green yet,
the same promotion path as `structural` and `providers`.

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
`matrix-inventory` replaces that check for them. `matrix-inventory` validates
`cases.json` against `tests/version-matrix/jobs.json` (case → file → job) and
asserts every referenced file exists; it does not parse the workflow. So
renaming a class file fails in one of two visible ways: without a `cases.json`
update, `matrix-inventory` fails on the missing file; with a `cases.json` update
but no workflow update, the job runs `bats <missing path>` and fails. Neither
failure is silent, but only the first is inventory's. This is a deliberate
deviation from the epic's named `.github/workflows/ci.yml` +
`tests/ci-version-matrix.bats`; see §7.1.

### 5.2 Case inventory

`tests/version-matrix/cases.json` is the single source of the case list:

```json
[{"id":"non-overlapping/v1.35.0-HEAD/repo/claude/retarget-t2",
 "class":"non-overlapping","install":"v1.35.0","target":"HEAD",
 "tracking":"repo","providers":"claude","variant":"retarget-t2","tier":"T2",
 "file":"class-non-overlapping.bats","job":"class:non-overlapping",
 "trigger":{"kind":"text","path":".claude/commands/rig-ship.md"},
 "base_branch":"develop",
 "expect":"pass",
 "expect_detail":{"exit":0,"classification":"converged",
                  "path":".claude/commands/rig-ship.md","review":0}},
{"id":"backup-ignore/v1.35.0-HEAD/external/claude/a3b",
 "class":"backup-ignore","install":"v1.35.0","target":"HEAD",
 "tracking":"external","providers":"claude","variant":"a3b","tier":"T2",
 "file":"backup-ignore.bats","job":"backup-ignore",
 "trigger":null,"expect":"pass",
 "expect_detail":{"assertion":"A3b","path":".rig-backup/","stageable":false}}]
```

Fields that the inventory enforces:

- `job` is the key in `tests/version-matrix/jobs.json`; the check name adds the
  `version-matrix (...)` prefix (`expected-red` → `version-matrix (expected red)`).
- `id` is `<class>/<install>-<target>/<tracking>/<providers>/<variant>` for every
  case, including `backup-ignore`
  (`backup-ignore/v1.35.0-HEAD/external/claude/a3b`). When the same axes exist at
  two tiers, the variant carries the tier (`retarget-t0`, `retarget-t2`) so ids
  stay unique. There is no special shape for the backup cases; they are ordinary
  axes with `class: "backup-ignore"`, `variant: "a3b"`, and assertions A3b + A5.
- `trigger` names the fixture delta a **fixture class** depends on (§4.2).
  Missing or unknown trigger fails inventory, because a fixture class with no
  trigger is the defect the first review caught. `paths` and `backup-ignore`
  cases set `"trigger": null`; inventory rejects a non-null trigger on them and
  a null trigger on a fixture class.
- `base_branch` is optional and records a retarget case's upstream branch; the
  harness passes it to both install and plan. A `retarget` variant keeps its
  class trigger unchanged because the fixture delta is the same; only the
  invocation changes.
- `expect` is `"pass"` or `"red:<issue>"`; `issue` must be an **open** issue for
  `red`.
- `expect_detail` is required for `red` and must state **why** it fails: the exit
  code, the classification (or reason string) and the path, plus the review flag
  where the run exits 0 with a preservation. The harness compares it, so a case
  that fails for an unrelated reason — or a *different* case that starts failing
  — does not count as the expected red (N9). A future **assertion-red** case
  should state its run's own shape rather than pinning a staged count, because
  that count changes with the version delta. For example:
  `{"assertion":"A3b","path":".rig-backup/","all_staged_under_run_id":true,"staged_equals_run_backup_set":true}`.
  Every staged path must be under `.rig-backup/<this run's id>` or its `_<n>`
  direct-writer suffixes, and the number of staged backup paths must equal the
  number of files in those directories for this run. A literal count would pin
  one delta (the fresh-install number is 9; the `v1.35.0` → HEAD external run
  reports `Updated: 17`) and fail a correct run on the next release.
- `tests/version-matrix/list-cases.py` prints the table for the job summary and
  fails on duplicate ids, an orphan id, a class with no case, a `red` case
  without an issue or `expect_detail`, a `red` case in a required job, or a
  fixture class with no trigger. Extending the matrix is a data change plus a
  bats test that consumes it, so the inventory and the executable cases cannot
  drift apart.

`jobs.json` is the second contract file — the minimal shape and the
expected-red mapping:

```json
{"schema_version":1,
 "jobs":{
  "class:none":            {"file":"class-none.bats","check":"version-matrix (class: none)","required":true},
  "class:non-overlapping": {"file":"class-non-overlapping.bats","check":"version-matrix (class: non-overlapping)","required":true},
  "class:overlapping":     {"file":"class-overlapping.bats","check":"version-matrix (class: overlapping)","required":true},
  "paths":                 {"file":"paths.bats","check":"version-matrix (paths)","required":true},
  "class:structural":      {"file":"class-structural.bats","check":"version-matrix (class: structural)","required":false},
  "providers":             {"file":"providers.bats","check":"version-matrix (providers)","required":false},
  "class:renamed":         {"file":"class-renamed.bats","check":"version-matrix (class: renamed)","required":false},
  "backup-ignore":         {"file":"backup-ignore.bats","check":"version-matrix (backup ignore)","required":false},
  "expected-red":          {"file":"expected-red.bats","check":"version-matrix (expected red)","required":false}
 }}
```

- Every `job` in `cases.json` must be a key here, and every `file` must exist.
  A case's `job` is independent of its `class`: `backup-ignore` has its own
  advisory job until a hosted green, while the `renamed` cases live in
  `class-renamed.bats`.
- `check` is the workflow job's `name:` verbatim. `required` records intent; the
  branch-protection list is still the authority, and promotion updates both.
- `matrix-inventory` rejects `required: true` on a job that owns any `red` case,
  and rejects a `red` case whose `job` is missing or `required`.
- A workflow-parity test compares `jobs.json`'s `check` values against the
  workflow's **case-owning** job `name:` lines in both directions.
  `matrix-inventory` owns no cases and is deliberately not a `jobs.json` entry;
  its check name is asserted against §5.1's job table instead. That is the one
  test that reads the workflow; the cases inventory deliberately does not (N12).

### 5.3 Runtime and cost

`T1`/`T2` numbers measured on `main` @ `78b27fe`, one repo-mode claude install
then a no-change upgrade, on a loaded machine (upper bound; hosted runners are
usually faster, and the reviewer measured a 125 s `T1` install). `T0` is
measured from the #927-style scenario shape — 171.0 s for five scenarios, i.e.
~34 s per install + upgrade + assertions — and is re-measured from the first
hosted run; dividing a file weight by its current `@test` count is *not* a valid
derivation (`test_upgrade_partial_convergence_920.bats` has 10 tests, not the six
the earlier draft assumed).

| Operation | `T0` | `T1`/`T2` |
|---|---|---|
| install | ~10 s | 46–125 s |
| upgrade | ~10 s | 69 s |
| plan | ~8 s | 40 s |
| case (install + 2 applies + checks) | ~35 s | ~300 s |

| Job | Cases | Estimated worst case |
|---|---|---|
| `class: none` | 5 `T0` + `T1` + `T2` | ~13 min |
| `class: non-overlapping` | 3 `T0` + `T1` | ~7 min |
| `class: overlapping` | 5 `T0` + `T1` + `T2` | ~13 min |
| `class: structural` | 4 `T0` + `T1` | ~7.5 min |
| `providers` | 4 `T0` | ~2.5 min |
| `class: renamed` | 1 `T0` + `T1` + `T2` | ~10.5 min |
| `paths` | 2 cases / 4 runs | ~2.5 min |
| `expected red` | 1 `T0` + `T2` | ~5.5 min |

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
| `version-matrix (class: none)` | `version-matrix (providers)` — after first hosted green |
| `version-matrix (class: non-overlapping)` | `version-matrix (class: renamed)` — after first hosted green |
| `version-matrix (class: overlapping)` | `version-matrix (backup ignore)` — after first hosted green |
| `version-matrix (paths)` | |
| | `version-matrix (expected red)` — reserved for a future open issue |

Rules:

- **Advisory is not silent.** The advisory job exits non-zero like any other; it
  is simply not in the required list, and the summary prints an `expect` column.
  `continue-on-error: true` is forbidden — it erases the signal.
- **Expected red asserts a reason, not just a failure.** A case declaring
  `expect: "red:<issue>"` must fail with the exit code, classification/reason,
  and path in `expect_detail` (§5.2). A failure for any other reason fails the
  case as "wrong reason", because an expected-red that accepts any failure will
  absorb the next regression.
- **Expected red is bidirectional.** If a `red` case passes, the case fails with
  "unexpectedly green — close <issue> and promote", so a fix cannot land silently
  and leave a dead expectation.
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
   report path. For `red` cases it prints expected vs observed (exit,
   classification, path), so "wrong reason" and "unexpectedly green" are
   distinguishable at a glance.

The rule that makes this work: the harness never reports a class-level result.
Only cases report, and every case is its own bats `@test`.

### 5.6 Existing jobs

Unchanged: the sharded Bats matrix (15 shards when this spec was written, 19
since the #1077 recalibration), the macOS bash 3.2 subset, static checks,
and `security-recovery`. The new workflow does not break
`test_docs_drift`'s "release verification lists every hosted CI job" check,
because that check reads `ci.yml` only. `docs/release-verification.md` should
still list the matrix checks once they become required — a follow-up docs change
in the same PR that makes them required, so the release gate and the
required-check list stay one list. The shipped `reproducibility.yml` (§1.1) is
listed there as **optional nightly**, not required.

---

## 6. Known red at authoring time

### 6.1 Backup stageability (A3b)

`#980` fixed the ignore for `repo` and `local`. Reproduced at this head on a
fresh `v1.27.1` baseline upgraded to `HEAD` in `repo` tracking:

```
$ git -C project status --porcelain
# no .rig-backup path in the output
$ git -C project check-ignore -q .rig-backup/x; echo $?
0
$ git -C project check-ignore -q .rig/.rig-backup/x; echo $?
0
```

The project-root tree is covered by `/.rig-backup/` in `.git/info/exclude`
(written by the installer for `repo`/`local`/`external`), and the legacy in-`.rig` base is
covered by `/.rig-backup/` in `templates/project/.rig/.gitignore` (plus the
idempotent repair in `ensure_upgrade_artifacts_ignored`). `stealth` is clean
because it excludes the project root as well.

External tracking once left a stageable project-root backup tree (#1013). Its
installer path now writes `/.rig-backup/` to the per-clone `.git/info/exclude`
on install and upgrade. The focused regression removes that entry from an
existing external install, upgrades, and proves `git add -A` stages no backup
path. A3b retains the exact no-stageable-path assertion in the dedicated
`backup-ignore` case; the case is advisory until a hosted green, then required.

### 6.2 Retarget: synthetic and real legacy baselines converge

`#963` is closed, and the render recording that makes a retarget recoverable
shipped in v1.36.0. A baseline installed by the **current** installer records
`render` values in its manifest, so a `T0` retarget (install under `main`,
customize a converted file, upgrade with `--base-branch develop`) converges. That
is the green `non-overlapping/v1.35.0-HEAD/repo/claude/retarget-t0` case.

A real legacy baseline has no `render` values. Before #1014, a real `v1.35.0`
tree installed with its own installer, followed by an appended line in
`.claude/commands/rig-ship.md` and an upgrade with `--base-branch develop`,
exited 0 but reported
`Skipped customized: 1`, `RIG_UPGRADE_REVIEW_REQUIRED=1`, and:

```
the recorded baseline for .claude/commands/rig-ship.md was rendered with an
earlier [BASE_BRANCH] and [UPSTREAM_REPO] value that this manifest does not
record; the base branch or installer/upstream-repo.txt changed after this
baseline was recorded.
```

After #1014, an unchanged placeholder-bearing line in the installed command
reveals the old branch value. The resolver tries that value and the historical
`main` default, but accepts a base only when the complete rendered content
matches the manifest's recorded SHA256. The `retarget-t2` case is green. A
legacy file whose old value cannot be recovered still refuses without guessing.

### 6.3 What an `L` (v1.27.1) case actually does

Three fixtures were run against a **real** `v1.27.1` tree (`git archive v1.27.1`,
its own installer), then upgraded with `HEAD`:

| Fixture | First apply | Second apply | Third apply | Verdict |
|---|---|---|---|---|
| fresh `v1.27.1`, no edit (`none` class) | `Updated: 71`, `Converged: 0`, review 0 | `Updated: 0`, `Converged: 0`, review 0 | stable | **green** |
| append a line to `.rig/processes/NEW_TASK_WORKFLOW.md` | `Updated: 70`, then `converged-partial`, `kind: text-partial`, 1 conflict, review 1 | conflicts 0, review 0, `converged: 1` | stable | **green** |
| append a line to `.claude/commands/task.md` | carried into `rig-task.md`, `Converged: 1`, review 0 | `Updated: 0`, `Converged: 1`, review 0 | after deleting `task.md`, `Updated: 0`, `Converged: 1`, review 0; the user's line is still present | **green — `#984` fixed** |

So every `L` class is green, with different accepted first-apply outcomes:

- `L` `none`: zero `converged-partial` and zero conflicts; 71 updates on the
  first apply and an empty plan after the second.
- `L` `overlapping`: the upgrade under test may report exactly one
  `converged-partial` with review required; the second apply reports zero
  conflicts and zero review, and the classifier reports zero conflicts.
- `L` `renamed`: one `carried-forward`, review 0 on the first apply; the second
  apply is a no-op (`Updated: 0`, `Converged: 1`); deleting the preserved
  `task.md` keeps the customization and stays review-free.

In every green `L` case, `user-owned-preserved` and `user-owned-untracked` rows
are expected on a v1.27.1 install. `skipped-customized` and `skipped-conflict`
are not accepted.

If any `L` case reports a classification outside its row, the fixture is wrong
or the resolver regressed — the case fails and names which.

Because the PR's `L` cases are mostly `T0` (modeled shapes), the nightly `T2-L`
cases are what validate the model. A `T0`/`T2` disagreement at `L` demotes the
affected `L` cases to advisory with an issue; it does not silently stay green.

### 6.4 A customized file is re-converged and re-reported forever

Measured on `main` @ `78b27fe`, repo tracking, one appended line in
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
changed, and still writes evidence. On a fresh HEAD install with one converged
customization, the second (stable) no-op run writes **132 new files**:

| Base | Files |
|---|---|
| `.rig-backup/preflight-snapshots/<id>/` | 116 |
| `.rig-backup/<id>/` (transaction; the customized file is backed up) | 9 |
| `.rig-backup/<id>_1/` (direct-writer transaction, `.rig/install-targets.json`) | 2 |
| `.rig/.rig-backup/<id>/` | 3 |
| `.git/.rig-backup/<id>/` | 2 |
| **total** | **132** |

The preflight snapshot is cumulative: it grows by 3 files for each prior run
that left a `.rig/.rig-backup` entry, so a project with five prior runs measures
**144** (128 preflight plus the same 16 other files). That mature-target number
is the one to use for retention sizing; quote the run's own snapshot, not a
constant. Without the customization the transaction directory has 8 files and a
second no-op measures 131. Every one of the five bases is part of the count —
the first draft's 9-file transaction-only figure was off by an order of
magnitude. That is the retention problem 1.35.0 pilots hit, and it is why the
retention slice bounds this rather than the matrix.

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
| `T0` fixtures + A1 (agent-plan spelling), A2, A3a, A3b (`repo`/`local`), A4 (one `repo` root pair), A5, A6 | this slice | Yes | — |
| A1 `rig plan` spelling, plan-hash half of A4, A7 | `#924` | Shim falls back to `agent-plan` | `#924` |
| `L` `none`/`overlapping`/`renamed` cases (green today, §6.3) | — | Yes | — |
| `A`/`N` synthetic `renamed` cases | — | Yes at `T0`/`T1`; a real `T2` injection is not a rename | — |
| `--conflicts=markers` cell (one cell, pinned `v1.36.0` baseline) | this slice | Yes: markers resolvable, user block kept, upstream change applied, bounded report, stable re-run | — |
| `non-overlapping`, `overlapping`, `structural`, `renamed` cells (§1.2) | this slice | Yes, one cell each at one baseline: appended line kept, `ours` overlap resolved with one bounded report, user `.codex/config.toml` key kept, real `task.md` carry-forward | — |
| `retarget-t0` case green | `#963` — **shipped in v1.36.0** | Yes, because the `T0` baseline records `render` | — |
| `retarget-t2` case green | `#1014` | Yes, with hash-proven legacy base recovery | — |
| `--no-tags` migration case (nightly, not in `cases.json` yet) | `#925` | No; the case does not exist until `#925` lands | `#925` chain |
| Journal-level idempotence (op-level, not tree-level) and recovery cases at the four kill points | `#926` | One real SIGKILL cell plus `.in-progress` assertions (§1.2); op-level cases stay with `#926` | `#926` injection points |
| `structural` TOML/frontmatter cases | `#927` — **shipped in v1.35.0** | Build now; promote after first green | — |
| `renamed` general-lineage support | `#927` + `#984` — **both shipped in v1.36.0** | Build the class job now; promote after first green | — |
| `global` and `rollback` cells (§1.2) | this slice | Yes: both global roots upgraded under a throwaway `HOME` with one layer report; one confirmed restore compared to the report's backup bytes | — |
| Provider capability manifest | `#933` — **closed; `installer/opencode-capabilities.json` exists** | Read it now; no wait | — |
| Backup ignore (A3b green), `repo`/`local` | `#980` — **shipped in v1.36.0** | Yes | — |
| Backup ignore (A3b green), `external` | `#1013` | Advisory until first hosted green | — |
| Required-check list in `docs/release-verification.md` | docs | No | first promotion |
| `docs/INDEX.md` row | this PR | Yes — added with this document | — |

**Land now, in this order:** `cases.json` + inventory job; `T0` fixture builder
with the four drift guards; the required class jobs (`none`, `overlapping`,
`non-overlapping`) and `paths`; A5 reporting; then the advisory jobs
(`structural`, `providers`, `renamed`, `backup-ignore`) and the reserved
expected-red job. Promote each green advisory job per
§5.4.

**Do not land now:** the external-backup case as required before a hosted green;
the nightly full-product expansion; a `--conflicts=ask` case (needs a pty, and
agent mode never prompts); downgrade cases.

### 7.1 Deviations from the epic plan

The epic assigns #928 to `.github/workflows/ci.yml` plus a new
`tests/ci-version-matrix.bats`, and orders the runbook and retention ahead of the
matrix. This spec chooses a separate `version-matrix.yml` and a
`tests/version-matrix/` directory, and this lane delivers the matrix design
first. Both are deliberate:

- **Separate workflow.** A 10–13-minute class job cannot join the shard plan
  (15 shards when this was written, 19 since the #1077 recalibration)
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

**Coordination:** `README.md` is owned by other lanes. `docs/INDEX.md` is not a
dependency of this lane: this PR adds the document's row in the same change, as
the policy requires, so there is no "index lane must land first" gate. This
document links `docs/upgrade-runbook.md` §3 for the report and backup roots and
adds no link assertion of its own.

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
| An expected-red case fails for the wrong reason | The case absorbs the next real regression | `expect_detail` (exit, classification, path) is compared; a mismatch fails as "wrong reason" |
| An expected-red case quietly starts passing | Dead expectation hides a fixed bug | Expected-red is bidirectional: passing a `red` case fails it | Case failure "unexpectedly green" |
| A class fixture has no trigger | The case exercises a file the class never changes, and passes for the wrong reason | `trigger` required per class; inventory fails a missing/unknown trigger | `matrix-inventory`, `T0` vs `T1` disagreement |
| Rename carry-forward regresses (`#984` fixed in v1.36.0) | Customization lost on the next upgrade | `class:renamed` covers the real `L` rename and the synthetic `A` forms; the suite is 7/7 green | `class:renamed` failure |
| Literal vs physical root substitution miss (macOS `/tmp` → `/private/tmp`) | A4 fails on a non-bug, or normalizes only half the occurrences | Substitute both the literal root and `pwd -P`/plain `realpath`, longest first; record both forms in `case.json` | A4 names the file and both digests |
| A4 normalizes too much (a real absolute-path bug is masked) | The digest hides a genuine portability defect | Normalize only `<TARGET>`/`<RIG_DIR>` occurrences, name the file on any other difference, and keep `settings.json` in the digest | A4 names the differing file |
| Mode differences pass A4 | Executable-bit drift across roots unnoticed | Digest includes `mode & 0777` | A4 record mismatch |
| A default-branch rename or tag rewrite breaks `T2` | Real-tag cases fail for a reason unrelated to the change | `T2` pins tags by name and asserts the tag list it expected | `T2` failure names the missing tag |
| Matrix files outside the shard planner are forgotten | No cases run, checks stay green | Static job matrix + inventory job asserts files exist and ids are claimed | Inventory job |
| Adverse selection in "empty plan" | A1 passes vacuously on a project that re-merges forever | Define A1 by effective change (report journal + tree digest), not by classifier rows | A case with an injected no-op write fails A1 |
| A fixed defect lingers as expected-red forever | The expected-red test absorbs a regression | `expect: "red:<issue>"` requires an open issue; inventory fails on a closed issue | Inventory job |

---

## 9. Open questions

1. **Support floor.** Is `v1.27.1` the LTS this matrix must carry, or is the
   floor `v1.29.0` (where `#925`'s first migration starts)? This changes the three
   `L` cases and the nightly set. *Recommendation:* `v1.27.1` — it is the version
   the two real pilot bugs were filed against, and the honest floor until a
   documented policy says otherwise.
2. **How far does normalization go?** A4 normalizes `<TARGET>` and `<RIG_DIR>`
   occurrences, plus the wall-clock `last_successful_run` value in
   `.rig/.rig-state.json` (a timestamp is an input, not a path; every other
   field in that file is still compared). Should it also normalize `$HOME` (a
   global-layer case would need it) and the projects root recorded inside
   `.rig/install-targets.json`? The narrower the substitution, the stronger the
   equality claim. *Recommendation:* the two roots and that one timestamp only;
   add `$HOME` in the same PR that adds a global-layer case, not before.
3. **Is the required-at-introduction set right?** The spec makes five checks
   required on the first PR (`matrix-inventory`, `class: none`,
   `class: non-overlapping`, `class: overlapping`, `paths`) and four advisory
   until their first hosted green (`class: structural`, `providers`,
   `class: renamed`, `expected red`). The alternative is all-advisory for one
   cycle. *Recommendation:* as specified — the five required checks are the ones
   whose product behaviour already exists, so a red is a regression, and an
   all-advisory cycle teaches nothing about which cases are trustworthy.
4. **`--conflicts=markers` as a permanent PR case** or rely on
   `test_upgrade_partial_convergence_920.bats`? *Recommendation:* one permanent
   case — it is the only mode a human can resolve without a re-run, and it costs
   one `T0` case.
5. **Nightly target.** `main` or the last tag? *Recommendation:* both — `main`
   catches drift early, the tag proves the released artifact.
6. **Who owns the external backup contract?** `#1013` fixes external tracking
   in product code, and the dedicated `backup-ignore` A3b case pins its
   no-stageable-path behavior. Promote that case after a hosted green;
   `repo`/`local` remain asserted in the class jobs after `#980`.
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
11. **Should the `renamed` `A`/`N` cases exist while their delta ships no
    rename?** The real `v1.35.0` → `v1.36.0` delta has zero renames, so those
    cases need a synthetic trigger. *Recommendation:* keep exactly one synthetic
    rename (`A`) to exercise the machinery against the adjacent code, label it
    `synthetic: true`, and do not add `N` — a synthetic rename across the same
    code as `A` adds cost without a second path. The real `L` rename is covered
    at `T2`; re-evaluate the synthetic form when a real rename returns to a
    release.

---

## 10. Acceptance for the implementation lane

The checklist below is the harness acceptance, not the CI slice in §1.1. The
slice is intentionally narrower (34 real-installer cells, 35 root-runs, one
A4 root pair, no `T0`/`T1`/`T2` tiers) and does not close any item here.

The follow-up lane is done when:

- [ ] `tests/version-matrix/cases.json` exists and `matrix-inventory` enforces
      uniqueness, class coverage, file/job ownership, issue-tagged `red` cases
      with `expect_detail`, a `trigger` per class, and "no `red` case in a
      required job".
- [ ] `T0`, `T1`, `T2` builders exist with all four drift guards (helper
      completeness, tag non-identity, installed-set containment, `T2`
      disagreement), the per-class triggers, and the `L` subset's shared command
      path and pre-split brain artifact.
- [ ] A1–A6 are implemented as separate assertions, each with a case that fails
      when the assertion is inverted (`T2` or a fault-injected `T0` case).
- [ ] A4 substitutes both the literal and physical forms of `<TARGET>` and
      `<RIG_DIR>`, longest first, and records both in `case.json`.
- [ ] The required jobs (`matrix-inventory`, `class: none`,
      `class: non-overlapping`, `class: overlapping`, `paths`) are green on
      `main` and in branch protection; the advisory jobs (`class: structural`,
      `providers`, `class: renamed`, `expected red`) fail visibly without being
      required.
- [ ] `renamed` cases are green in `class:renamed` (the real `L` rename at `T2`,
      the synthetic `A` forms at `T0`/`T1`) and promoted after the first hosted
      green; no `renamed` case cites a closed issue.
- [ ] The dedicated `backup-ignore` case covers `external`, is green, and
      promotes after a hosted run; `repo`/`local` A3b remains in class jobs.
- [ ] Both `retarget` cases are green and required: `retarget-t0` records
      `render`, while `retarget-t2` proves the legacy base from its hash.
- [ ] An expected-red case that passes fails with "unexpectedly green"; one that
      fails for another reason fails with "wrong reason".
- [ ] A failing run names the case id in the test title, the annotation, the
      artifact, and the summary; a deliberately broken case demonstrates it.
- [ ] Hosted per-job runtimes are recorded in `cases.json` and quoted in the PR
      evidence.
- [ ] `docs/release-verification.md` lists the matrix checks in the same change
      that makes them required.
- [ ] `docs/INDEX.md` has this document's row; this PR adds it with the file, so
      there is no separate index-lane merge dependency.

# SPRINT_WORKFLOW

This is the canonical audit-to-close workflow for sprint mode. Each provider's
`rig-sprint` adapter is thin; all deterministic audit, parity, conflict,
durability, and resume behavior comes from `rig sprint`.

Sprint mode is the card-centric audit, planning, approval, coordination, and
closeout layer over task cards. The `rig-lanes` command is the execution board
operator
(`LANES_WORKFLOW.md`) that consumes an approved sprint plan or standalone
issues/cards and owns `LANES.md`, `.lanes/state.json`, worktrees, CI staging,
the watcher, refill, and merge gates. The ten hard rules in `LANES_WORKFLOW.md`
apply to lane execution; this file plans and closes the batch around them.

## Lifecycle

Follow `inspect -> plan -> approve -> execute -> validate -> ship -> closeout`
and the statuses in `WORK_MODES.md`. A sprint coordinates task cards; it never
replaces their checkpoints, operating modes, validation, or shipping gates.

## Vocabulary and state ownership

Use the four distinct terms defined in `WORK_MODES.md`:

- **Board lane (execution slot):** a `rig-lanes` board slot (`L1`, ...) with
  `owned_files`, worktree, branch, PR, and lifecycle state.
- **Sprint non-execution bucket:** entries under the `lanes` key of the `plan`
  object in `rig sprint plan --json` — `blocked`, `decision`, `research`,
  `oversized`, `release`, `deferred`, `cancelled`. The key is a stable legacy
  name kept for schema compatibility; it does not name a board lane.
- **Task-card `Sprint lane`:** the optional metadata field selecting
  `execution` or one of the non-execution buckets; it never names a board lane.
- **Sprint batch coordination label:** the batch-ledger `Lane` column naming an
  **exclusive**, **parallel-safe**, or **sequenced** planning group. When the
  sprint runs over lanes, it references the board lane ID instead of a separate
  label.

State ownership and handoff:

- Sprint revisions, approvals, and the batch ledger live under
  `$RIG_DIR/memory/sprints/<sid>/` (`revision-N.json`, `current.json`).
- The execution board lives in `$RIG_DIR/memory/LANES.md` and
  `$RIG_DIR/.lanes/state.json`; the watcher registry is
  `$RIG_DIR/memory/.rig-watch/`. Lanes owns those artifacts, lane worktrees, and
  CI staging (`--max-active-ci`) while active.
- Task cards remain task-level truth for scope, acceptance criteria, operating
  mode, checkpoints, verification evidence, and closeout notes.
- On handoff to lanes, board rows implement the approved cards; sprint ledger
  rows reference the board lane IDs and read merge state from the board,
  reconciled with GitHub. Lanes never rewrites sprint revisions or task cards;
  sprint closeout records board results instead of creating a second board.

## Batch state model

Sprint state is a batch ledger for **N issues mapped to M PRs**. Record it
explicitly whenever a sprint spans more than one issue or more than one PR:

```markdown
## Batch ledger

| Issue | Task card | Lane | PR | Status | Verification | Post-merge |
|---|---|---|---|---|---|---|
| #123 | TASK_123_slug.md | workflow-docs | #130 | shipped | focused tests | pending |
```

Use one row per issue/PR relationship. A single issue split across multiple PRs
gets multiple rows with the same issue and distinct PRs. A single PR that closes
multiple issues gets multiple rows with the same PR and distinct issues. Rows
with no PR yet use `planned`; rows intentionally shipped without tracker closure
must state the reason in `Status`.

The ledger is coordination evidence, not a substitute for task cards. Each row
must still point to the task file that owns the acceptance criteria, verification
evidence, commit reference, and closeout notes. The `Lane` cell is the sprint
batch coordination label; when the sprint runs over `rig-lanes`, it references
the board lane ID (`L1`, ...) and merge state is read from the board.

## 1. Audit

Collect tracker evidence only through documented public tools and serialize the
versioned `sprint-tracker-evidence/v1` shape. If access is unavailable, record
that limitation; never infer tracker parity from local cards. Run:

```bash
REPO=$(git rev-parse --show-toplevel) || exit 1
"$REPO/bin/rig" sprint audit --all --tracker-evidence "$EVIDENCE" --json
```

Review task schema, tracker/local parity, dependencies, duplicates, file scope,
source freshness, and confidence. A card is never scheduled when it is in
`tasks/done/` or declares a terminal `**Status**` (`done`, `complete`,
`closed`, `cancelled`); `Done.` or `✅ Done` count, `done-ish` does not. When an
open card declares a terminal status, or a `tasks/done/` card declares an open
one (`backlog`, `active`, `blocked`, ...), the audit lists it under
`status_mismatches` and warns `task_status_folder_mismatch:<slug>`, scoped to
the selection; propose moving or correcting it. Issue
links are read from `**GitHub issue**`, `**Issue**`, or the legacy `**GitHub**`
field. Repairs are proposals. Task metadata,
dependency, scope, duplicate-fold, lifecycle, and tracker changes require the
separate approval mandated by `WORK_MODES.md`.

## 2. Plan and approve

Generate a no-write preview first:

```bash
REPO=$(git rev-parse --show-toplevel) || exit 1
"$REPO/bin/rig" sprint plan --all --mode plan-only --json
```

Present waves, typed conflict/dependency edges, and every non-execution lane:
blocked, decision, research, oversized, release, deferred, and cancelled. Obtain
explicit plan approval, then repeat with `--write --approval-token TOKEN`.
Planning approval authorizes no task implementation, commit, push, PR, merge,
release, destructive action, or tracker write.

Before launch, write a **Dependency Surface Audit (DSA)** for every planned
ticket or lane. Use the same dependency-impact terms as the `rig-ship` command so planning and
pre-ship evidence line up. The DSA must list:

- **Upstream inputs:** commands, hooks, scripts, schemas, external CLIs, memory
  files, and installed project state the ticket depends on.
- **Downstream dependents:** commands, hooks, docs, tests, install paths, and
  user workflows that consume the likely touched files.
- **Generated artifacts:** Codex skill mirrors, copied templates, manifest
  metadata, helper scripts, and other derived files.
- **Upgrade/install path:** fresh install, existing install, tracking mode,
  Claude-only, Codex-only, OpenCode-only, and combined agent targets when relevant.
- **Cross-agent parity:** Claude command, Codex skill, OpenCode command/skill,
  `bin/rig`, hooks, and
  canonical process surfaces that must preserve the same contract.
- **Persistent state:** session records, snapshot/progress files, manifests,
  task/sprint state, and external `$RIG_DIR` writes.
- **Validation hooks:** focused tests, command-lint, generated-artifact parity,
  CI/security gates, and live/manual checks.

If the DSA changes ordering, ownership, shared-file exclusivity, or persistent
state risk, revise the sprint plan before launch and obtain fresh approval.

For multi-issue or multi-PR work, the approved plan must also name the batch
coordination label for each row and declare whether it is **exclusive** (one
worker owns shared files), **parallel-safe** (disjoint files), or **sequenced**
(later rows depend on earlier rows). Do not rely on branch names, conversation
order, or implicit "same sprint" assumptions as the batch identity.

When the sprint runs over `rig-lanes`, hand execution to that board and use
its contract: `LANES_WORKFLOW.md` owns the CI staging window (`--max-active-ci`,
default 3, main's post-merge run excluded), lane count, and worktree isolation.
A row past the window is **sequenced** for CI even when its files are
parallel-safe: it keeps working locally and parks its branch until a run slot
frees. Sprint mode does not assert or start its own CI staging scheme.

## 3. Launch and execute

Before launch, re-audit actual scopes and dependencies. Drift that changes
ownership/order creates a superseding plan revision and requires approval.
Launch only from the exact root session; subagents and side conversations
cannot approve, launch, or close. Do not introduce another resolver.

Delegate each approved item to its unchanged task card and the `rig-execute`
lifecycle, either directly or through the `rig-lanes` board. Respect the
exclusive/parallel-safe/sequenced coordination labels. Lane worktree isolation,
exclusive checkout, write-scope ownership, and the lane count/CI staging
contract are owned by `LANES_WORKFLOW.md` ("Lane isolation and worktrees") and
the `rig-lanes` command; the sprint does not define its own worktree flags or
setup procedure. The broader repository worktree lifecycle contract is tracked
in #1209 and coordinates with `LANES_WORKFLOW.md` so there is one operational
owner for lane isolation. When sprint execution runs over lanes, the lanes board
owns dispatch, refill, worktrees, the single all-open-PR watcher, and merge
state; ledger rows reference board lane IDs and read state from the board.
Checkpoint task and sprint state on pause, blocker, deviation, or mode
transition.

Delegated workers must run long validation commands as foreground tool calls and
let the harness manage continuation unless the coordinator explicitly asks for a
manual detach. A worker waiting on validation must report the exact command and
tool/session identifier, must not start duplicate validation while that run is
active, and must preserve the project rule that focused local tests are normal
while the project's CI executes the complete suite. Follow the repository's
documented validation policy. Prompts to review or validation workers must
state that constraint verbatim.

## 4. Validate and ship

Each task uses `SHIP_WORKFLOW.md`. In particular, #376 requires 1–5 live steps
with Setup, Command/action, Expected, Cleanup, actual agent result, explicit
skips/residual risk, and a separate commit approval. Sprint evidence can
aggregate those cards but never replace them. Both the `rig-sprint` and
`rig-lanes` commands route commit, ship, and merge through the existing
`rig-ship` command, #376 live-validation, hosted CI/security, and project merge
gates; neither adds a private gate or waives one. Hosted CI/security gates and merge/release
authorization remain task/project gates.

When the sprint runs over `rig-lanes`, lanes owns the single all-open-PR
watcher (`rig-watch-ci`, #1069 or later) and the CI staging window; the sprint
must not start a second watcher, a per-PR poller, or independent CI staging.

For a PR that closes multiple issues, verify the PR body has one closing keyword for every intended GitHub issue and that each task card's Done notes describe
the exact scope delivered by that PR. For an issue split across multiple PRs,
only the final PR should close the issue automatically unless the earlier PR's
body and issue comment explain why partial closure is correct.

## 5. Resume and close

Resume only with an explicit sprint ID:

```bash
REPO=$(git rev-parse --show-toplevel) || exit 1
"$REPO/bin/rig" sprint status --sprint "$SPRINT_ID" --refresh --json
```

Reconcile the current immutable revision with task checkpoints, repository/PR/CI
state, and fresh tracker evidence. When the sprint ran over `rig-lanes`, it
reads board lane state and merge results from `$RIG_DIR/memory/LANES.md` and
`$RIG_DIR/.lanes/state.json` (reconciled with GitHub) into the sprint ledger;
never maintain a second execution board. Never select by branch, PID, title,
singleton, or transcript. Close only when every item is terminal with exact
resume points, fresh parity is recorded, and the exact #409 root acknowledges
only its own wrap obligation and the matching post-merge SHA through the shared
obligation API.

No merge or release is automatic.

When several related PRs have merged, close the sprint with a batch post-merge
summary: one line per PR with merge SHA, closed issues, moved task cards, and
remaining rows. The summary may aggregate evidence, but `rig-post-merge` hygiene
still runs against each merged PR's repository state and exact merge SHA.

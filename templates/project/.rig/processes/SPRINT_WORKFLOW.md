# SPRINT_WORKFLOW

This is the canonical audit-to-close workflow for sprint mode. Each provider's
`rig-sprint` adapter is thin; all deterministic audit, parity, conflict,
durability, and resume behavior comes from `rig sprint`.

## Lifecycle

Follow `inspect -> plan -> approve -> execute -> validate -> ship -> closeout`
and the statuses in `WORK_MODES.md`. A sprint coordinates task cards; it never
replaces their checkpoints, operating modes, validation, or shipping gates.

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
evidence, commit reference, and closeout notes.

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
lane for each row and declare whether the lane is **exclusive** (one worker owns
shared files), **parallel-safe** (disjoint files), or **sequenced** (later rows
depend on earlier rows). Do not rely on branch names, conversation order, or
implicit "same sprint" assumptions as the batch identity.
Stage at most the `rig-lanes` CI window (`--max-active-ci`, default 3) of PR
runs at once; main's post-merge run is excluded. A row past the window is
**sequenced** for CI even when its files are parallel-safe: it keeps working
locally and parks its branch until a run slot frees.

## 3. Launch and execute

Before launch, re-audit actual scopes and dependencies. Drift that changes
ownership/order creates a superseding plan revision and requires approval.
Launch only from the exact root session; subagents and side conversations
cannot approve, launch, or close. Do not introduce another resolver.

Delegate each approved item to its unchanged task card and the `rig-execute` lifecycle.
Respect exclusive shared-file lanes and worktrees. Checkpoint task and sprint
state on pause, blocker, deviation, or mode transition.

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
aggregate those cards but never replace them. Hosted CI/security gates and
merge/release authorization remain task/project gates.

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
state, and fresh tracker evidence. Never select by branch, PID, title, singleton,
or transcript. Close only when every item is terminal with exact resume points,
fresh parity is recorded, and the exact #409 root acknowledges only its own wrap
obligation and the matching post-merge SHA through the shared obligation API.

No merge or release is automatic.

When several related PRs have merged, close the sprint with a batch post-merge
summary: one line per PR with merge SHA, closed issues, moved task cards, and
remaining rows. The summary may aggregate evidence, but `rig-post-merge` hygiene
still runs against each merged PR's repository state and exact merge SHA.

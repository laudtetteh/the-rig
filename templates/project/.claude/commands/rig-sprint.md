# Command: /rig-sprint

> **Work-mode adapter:** preserve the canonical lifecycle, approvals, and task
> checkpoints below.

Use `$RIG_DIR/processes/WORK_MODES.md` for the shared lifecycle, vocabulary,
state ownership, and routing, and `$RIG_DIR/processes/SPRINT_WORKFLOW.md` as the
sole sprint-specific contract. This file is a thin Claude adapter.

## Boundary, vocabulary, and state

Sprint mode is the card-centric audit, planning, approval, coordination, and
closeout layer over task cards. `/rig-lanes` is the execution board operator
defined by `$RIG_DIR/processes/LANES_WORKFLOW.md`; sprint does not own the board,
worktrees, CI staging, refill, or watcher.
`/rig-lanes` does not audit tracker parity or plan sprints. Keep the terms distinct:
**Board lane (execution slot)** is a row (`L1`, ...); the
`rig sprint plan --json` `lanes` key holds the **Sprint non-execution buckets**
under a legacy stable name; **Task-card `Sprint lane`** selects a bucket; the
batch-ledger `Lane` column is the **Sprint batch coordination label**, which
references a board lane ID when running over lanes.

State ownership and handoff: sprint revisions and ledger live under
`$RIG_DIR/memory/sprints/<sid>/`; the
board lives in `$RIG_DIR/memory/LANES.md` and `$RIG_DIR/.lanes/state.json`; task
cards remain task-level truth. When a sprint runs over `/rig-lanes`, ledger rows
reference board lane IDs and read merge state from the board (reconciled with
GitHub) instead of keeping a second board; lanes never rewrites sprint revisions
or task cards. Both workflows route commit, ship, and merge through the existing
`/rig-ship`, #376 live-validation, hosted CI/security, and project merge gates.
While lanes is active, lanes owns the `--max-active-ci` CI staging window and
the single all-open-PR watcher; sprint must not start a second watcher or
poller.

## Intake

Collect the requested task slugs/issue refs or `--all`, desired mode
(`audit-only`, `plan-only`, `repair-and-plan`, or `resume`), and an explicit
sprint ID for resume. Resolve `$RIG_DIR` through `.rigpath`.

When the request spans multiple issues or multiple PRs, initialize a first-class
batch ledger using the `SPRINT_WORKFLOW.md` **Batch state model**. Preserve the
N-issues-to-M-PRs mapping explicitly; do not rely on conversation order, branch
names, or "same sprint" wording as the durable state.

When tracker access is available through documented public tools, collect a
versioned `sprint-tracker-evidence/v1` document. Otherwise state the limitation;
do not fabricate parity or inspect provider-private state.

## Invoke

Resolve `REPO=$(git rev-parse --show-toplevel)` and stop if it fails. Call
`"$REPO/bin/rig" sprint audit|plan|status --json`, render its result, and obtain every
approval required by `SPRINT_WORKFLOW.md`. Pass the exact #409 root context
already established by hooks. Do not resolve sprint identity from conversation,
branch, PID, title, transcript, or singleton state.

Before launch, produce the Dependency Surface Audit required by
`SPRINT_WORKFLOW.md`: upstream inputs, downstream dependents, generated
artifacts, install/upgrade paths, cross-agent parity, persistent state, and
validation hooks for each ticket or lane. If that audit changes ordering,
ownership, or shared-file exclusivity, revise the plan and get fresh approval.

## Execute

After plan approval, delegate task execution through existing `/rig-execute` and `/rig-ship`
gates, or hand the approved plan to `/rig-lanes` when a lanes board will execute
it. Lane worktree isolation, exclusive scope, and CI staging follow
`LANES_WORKFLOW.md` (the lane isolation contract coordinates with #1209 rather
than defining a second worktree procedure here). Apply #376 validation cards
before commits. Never treat sprint approval as commit, push, PR, merge, release,
tracker-write, or destructive authorization.

For multi-issue PRs, require `/rig-ship` to verify that the PR body closes every
intended issue. For issues split across multiple PRs, keep earlier PRs from
auto-closing the issue unless that partial closure is explicitly intended.

When delegating review or validation work, follow the project's documented
validation policy and rely on CI for the complete suite. Long validation
commands should run as foreground tool calls; a worker waiting on one
must report the exact command and tool/session identifier and must not start a
duplicate run while the prior run is active.

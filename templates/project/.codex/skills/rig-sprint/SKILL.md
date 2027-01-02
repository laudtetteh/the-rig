---
name: rig-sprint
description: Audit, plan, resume, and coordinate a durable Rig sprint.
---

# Sprint

Read `$RIG_DIR/processes/WORK_MODES.md` for the shared lifecycle, vocabulary,
state ownership, and routing, and `$RIG_DIR/processes/SPRINT_WORKFLOW.md`
completely as the canonical sprint contract. This skill is a thin Codex adapter. Collect task slugs, issue refs,
or `--all`; choose `audit-only`, `plan-only`, `repair-and-plan`, or `resume`,
with an explicit sprint ID for resume. Collect documented public tracker
evidence, resolve `REPO=$(git rev-parse --show-toplevel)` and stop if it fails,
then invoke `"$REPO/bin/rig" sprint audit|plan|status --json`, render the result, and
obtain the approvals required by the canonical process. Use the exact #409
root session context; never add a sprint resolver or inspect private provider
databases, indexes, rollout/transcript formats, or prompts.

Sprint is the card-centric audit, planning, approval, coordination, and
closeout layer. `/rig-lanes` is the execution board operator defined by
`$RIG_DIR/processes/LANES_WORKFLOW.md`; sprint does not own the board,
worktrees, CI staging, refill, or watcher. Vocabulary:
**Board lane (execution slot)** is a row (`L1`, ...); the
`rig sprint plan --json` `lanes` key holds the **Sprint non-execution buckets**
under a legacy stable name; **Task-card `Sprint lane`** selects a bucket; the
batch-ledger `Lane` column is the **Sprint batch coordination label**,
referencing a board lane ID when running over lanes.
State ownership and handoff: sprint revisions and ledger live under
`$RIG_DIR/memory/sprints/<sid>/`, the
board lives in `$RIG_DIR/memory/LANES.md` and `$RIG_DIR/.lanes/state.json`, and
task cards remain task-level truth. When running over lanes, ledger rows
reference board lane IDs and read merge state from the board; lanes never
rewrites sprint revisions or task cards. Both workflows route commit, ship, and
merge through the existing `/rig-ship`, #376 live-validation, hosted
CI/security, and project merge gates; while lanes is active it owns the
`--max-active-ci` staging window and the single all-open-PR watcher, so sprint
starts no second watcher or poller.

For work spanning multiple issues or PRs, record the N-issues-to-M-PRs batch
ledger. Before launch, write a Dependency Surface Audit for each ticket or
lane, including generated artifacts, install/upgrade paths, cross-agent
parity, and persistent state. Re-plan and obtain fresh approval if it changes
order, ownership, or shared-file exclusivity. Approved tasks execute through
their existing task and ship gates, including #376 live validation evidence;
lane worktree isolation and CI staging follow `LANES_WORKFLOW.md` (coordinating
with #1209) rather than a sprint-local worktree procedure. Check closing keywords
for every issue completed by a multi-issue PR; leave a
split issue open until its final PR. Tell review and validation workers
explicitly never to run the full local Bats suite from the project repository
root without a coordinator exception.

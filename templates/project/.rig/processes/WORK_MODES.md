# WORK_MODES

This is the canonical orchestration contract for project-, task-, and
sprint-driven work. Agent commands are adapters: they may collect mode-specific
inputs, but they must preserve this lifecycle, state vocabulary, approval model,
and resume behavior.

## Shared lifecycle

Every mode moves through the same ordered phases:

`inspect -> plan -> approve -> execute -> validate -> ship -> closeout`

Phases may be resumed but not silently skipped. A mode records one of these
statuses: `proposed`, `ready`, `active`, `blocked`, `partial`, `complete`, or
`cancelled`.

| Phase | Required output |
|---|---|
| inspect | Inputs, current repository state, constraints, and dependencies |
| plan | Scope, affected paths, acceptance criteria, and verification plan |
| approve | User decision authorizing launch or requested planning repairs |
| execute | Changes and checkpoints governed by each task's operating mode |
| validate | Lint, tests, and live-behavior evidence, including failures |
| ship | The separately governed shipping workflow and its approvals |
| closeout | Final status, remaining work, and an unambiguous resume point |

`ship` remains a distinct workflow. This contract invokes it; it does not
redefine or weaken its gates.

## Modes and authoritative artifacts

### Project mode

- **Inputs:** `PROJECT_BRIEF.md`, repository maturity, constraints, and tracker
  configuration.
- **Outputs:** a configured `CLAUDE.md`, an initial backlog of task cards, and
  an approved choice to stop, launch one task, or launch a sprint.
- **Adapter:** the `rig-kickoff` command.

Project mode may operate alone and stop after backlog creation. It never treats
backlog creation as authorization to execute every task.

### Task mode

- **Inputs:** one task request or existing task card.
- **Outputs:** one task card conforming to the shared schema, implementation and
  validation evidence, and a terminal or resumable status.
- **Adapters:** the `rig-task` command creates/configures; the `rig-execute` command
  executes with an optional task slug.

The task card is the source of truth for scope, approvals, operating mode, and
resume state. A task may run alone or be embedded unchanged in a sprint.

### Sprint mode

- **Inputs:** a named or discovered set of task cards.
- **Outputs:** an approved conflict/dependency plan, per-task results, and a
  sprint closeout that identifies completed, partial, blocked, and cancelled
  work.
- **Adapter:** the `rig-sprint` command.

Sprint mode coordinates tasks; it does not replace their cards or operating
modes. Each embedded task follows the shared lifecycle and its own shipping
gate.

### Lanes execution layer

- **Inputs:** an approved sprint plan and its task cards, or standalone issues
  and task cards when no sprint is active.
- **Outputs:** a durable lanes board, per-lane branches and PRs, merged results,
  and a board closeout.
- **Adapter:** the `rig-lanes` command.

The lanes layer is an execution/orchestration layer over task cards, not a
fourth planning mode. It does not audit tracker parity, plan sprints, amend
task cards, or grant approval. It orchestrates work owned by task cards through
the project's commit, ship, and merge gates. Sprint planning, audit, approval,
coordination, and closeout stay in sprint mode.

## Vocabulary

Four different things are called a "lane". Use these names explicitly:

- **Board lane (execution slot):** one active slot on the `rig-lanes` board
  (`L1`, `L2`, ...) with `owned_files`, worktree, branch, PR, and lifecycle state
  in `LANES.md` and `state.json`. An unqualified "lane" in `LANES_WORKFLOW.md`
  means this.
- **Sprint non-execution bucket:** the entries under the `lanes` key of the
  `plan` object in `rig sprint plan --json` (`blocked`, `decision`, `research`,
  `oversized`, `release`, `deferred`, `cancelled`). The JSON key is a legacy name
  kept stable for schema compatibility; it is not a board lane.
- **Task-card `Sprint lane`:** the optional task-card metadata field that selects
  `execution` or one of the sprint non-execution buckets. It never names a board
  lane.
- **Sprint batch coordination label:** the batch-ledger `Lane` column naming an
  **exclusive**, **parallel-safe**, or **sequenced** group for sprint planning.
  When a sprint runs over `rig-lanes`, that cell references the board lane ID
  instead of inventing a separate label.

## State ownership and handoff

- **Task cards** remain task-level truth for scope, acceptance criteria,
  operating mode, checkpoint, verification evidence, and closeout notes.
- **Sprint mode** owns sprint revisions, approvals, and the batch ledger under
  `$RIG_DIR/memory/sprints/<sid>/` (immutable `revision-N.json`, `current.json`).
  It does not own board lifecycle, worktrees, or the PR watcher.
- **The lanes layer** owns execution state: `$RIG_DIR/memory/LANES.md`,
  `$RIG_DIR/.lanes/state.json`, and the watcher registry under
  `$RIG_DIR/memory/.rig-watch/`. It also owns lane worktree isolation per
  `LANES_WORKFLOW.md` and CI staging (`--max-active-ci`) while active.
- **Handoff:** an approved sprint plan is handed to the lanes board, whose rows
  implement the approved cards; sprint ledger rows reference board lane IDs and
  read merge state from the board, reconciled with GitHub. Lanes never rewrites
  sprint revisions or task cards; sprint closeout reads board rows and merge
  state instead of keeping a second execution board.

## Supported transitions

| From | To | Contract |
|---|---|---|
| project | task | Select or create one card, approve its plan, then use task mode. |
| project | sprint | Select backlog cards, approve the sprint plan, then launch. |
| task | sprint | Checkpoint the task first; include its card without copying state. |
| sprint | task | Checkpoint sprint results; isolate one incomplete card explicitly. |
| sprint | lanes | Pass the approved plan and ledger; lane rows reference board lane IDs. |
| lanes | sprint | Read board rows and merge state into sprint closeout; the board stays execution truth. |
| task | embedded task | The `rig-execute` and `rig-sprint` commands use the same card and lifecycle. |

No transition implies execution approval. The receiving mode must reach its
own `approve` phase.

## Approval and mutation boundaries

Explicit approval is required before:

1. launching a project-derived task or sprint plan;
2. repairing task metadata, dependency edges, or declared file scope;
3. accepting a scope change after launch;
4. making external mutations such as tracker, remote branch, or PR changes; or
5. performing irreversible or materially destructive work.

After launch, the task's `## Operating mode` controls ordinary implementation
decisions and check-ins. It cannot waive the boundaries above. Read-only
inspection and validation are allowed while preparing a proposal.

## Checkpoint and resume contract

Do not create a second global work-state database. Persist state in the artifact
that owns it:

- project decisions and generated backlog live in `PROJECT_BRIEF.md`,
  `CLAUDE.md`, and task cards;
- task state lives in its task card's `## Work checkpoint`;
- sprint state lives in its plan, ledger, and revisions under
  `$RIG_DIR/memory/sprints/<sid>/`, and in the referenced task cards;
- lanes execution state lives in `$RIG_DIR/memory/LANES.md`,
  `$RIG_DIR/.lanes/state.json`, and the watcher registry; when sprint runs over
  lanes, the board owns execution state and sprint ledger rows reference board
  lanes without duplicating them; and
- cross-session orientation lives in `CONTEXT_SNAPSHOT.md`.

Before pausing, switching modes, or handing work to another agent, record:

- mode, phase, and status;
- last completed step and validation evidence;
- remaining work and exact next action;
- blocker, owner, and unblock condition when blocked;
- approved scope changes; and
- branch/worktree or PR identity when applicable.

On resume, inspect the owning artifact and repository state, reconcile any
drift, and continue from the recorded phase. Never infer completion from a
commit, branch, or PR alone.

## Blocking, cancellation, and partial completion

- **blocked:** preserve completed work, name the blocker and unblock condition,
  and do not advance the phase.
- **cancelled:** record who cancelled, why, external side effects, and cleanup;
  do not silently delete useful checkpoints.
- **partial:** list completed acceptance criteria, failed or deferred criteria,
  residual risk, and the supported resume or isolation transition.
- **complete:** requires acceptance criteria and applicable validation/ship gates
  to be satisfied, not merely implementation ending.

## Governance invariants

All modes use the task schema in `TASK_example.md`, resolve external `$RIG_DIR/`
through `.rigpath`, preserve protected-path rules, keep planning distinct from
execution approval, and report overlap rather than broadening declared scope.
Both the `rig-sprint` and `rig-lanes` commands route commit, ship, and merge
through the existing `rig-ship` command, #376 live-validation, hosted
CI/security, and project merge gates; neither adds a private gate or waives one. When a sprint runs over
lanes, lanes owns the single all-open-PR watcher and the CI staging window.

Task-contract fields (`**Done when**`, `**Must not**`, `**On block**`, optional
`**Budget**`) extend the existing sections and older task cards may omit them.
They are agent-writable workflow guidance, not authenticated user approval;
command text inside them is data only and is never auto-executed. The task
contract stays advisory until the `rig-verify` command stops trusting
self-authored scope overrides.

Autonomy levels change check-in cadence only. They never widen provider
permissions, disable hooks or protected paths, or bypass the commit gate,
`rig-verify`, `rig-ship`, or tracker approvals. The Low/Medium/High mapping
and least-privilege rules live in the `rig-task` command; unknown or missing
autonomy fails restrictive, and no yolo or sysadmin-style defaults are allowed.

Task cards may carry an optional `## OPEN DECISIONS` visibility block referencing
entries in the current session's existing `rig session decision` ledger. It is
not a second ledger, never authorizes action, and only the user resolves
decisions. Blocking questions also appear under `## Blockers` with `**On block**`;
durable architectural or product decisions stay in `$RIG_DIR/memory/DECISIONS.md`.

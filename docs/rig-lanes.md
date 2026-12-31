# Multi-lane operation with `/rig-lanes`

`/rig-lanes` is the Rig's multi-lane board operator. It keeps a durable board of
4–6 disjoint work lanes, fills and refills them from the project's issues or task
cards, runs one persistent watcher over every open PR for the whole session, and
pushes each lane through independent review to merge.

It is an operator, not a new authority. Commit approval, merge approval,
tracker-write approval, protected-path rules, and the ship gate are unchanged.

## When to use it

Use `/rig-lanes` when the work is already broken into tickets and several
disjoint changes can move at once. Use another Rig workflow when the input is
different:

- A fuzzy request is not yet broken down: use `scope-to-ship` first, if installed.
- A batch needs conflict-aware planning: use `/rig-sprint`.
- One issue needs one focused run: use `/rig-execute` or `/rig-task`.
- One PR needs a review obligation held open: use `/rig-watch-ci`.
- One diff needs a review pass at one commit: use `/rig-review-diff`.

`/rig-lanes` composes with all of them rather than replacing them. It delegates
the PR poller to the canonical persistent `/rig-watch-ci` default, which watches
every open PR and re-reads the queue each cycle.

## Boundary with `/rig-sprint`

The two workflows split at planning versus execution:

- `/rig-sprint` is the card-centric audit, planning, approval, coordination,
  and closeout layer over task cards. It owns sprint revisions and the batch
  ledger under `$RIG_DIR/memory/sprints/<sid>/`.
- `/rig-lanes` is the execution board operator. It consumes an approved sprint
  plan or standalone issues/cards and owns the board, lane worktrees, CI staging,
  the watcher, refill, and merge gates. It does not audit tracker parity or plan
  sprints.

Vocabulary, defined canonically in
[`WORK_MODES.md`](../templates/project/.rig/processes/WORK_MODES.md):

- **Board lane (execution slot):** a row on this board (`L1`, ...) with
  `owned_files`, worktree, branch, PR, and lifecycle state.
- **Sprint non-execution bucket:** entries under the `lanes` key of the
  `plan` object in `rig sprint plan --json` (`blocked`, `decision`, `research`,
  `oversized`, `release`, `deferred`, `cancelled`). The key is a legacy name
  kept stable for schema compatibility; it is not a board lane.
- **Task-card `Sprint lane`:** task-card metadata selecting `execution` or a
  non-execution bucket; it never names a board lane.
- **Sprint batch coordination label:** the sprint ledger's `Lane` column naming
  an exclusive, parallel-safe, or sequenced planning group; when a sprint runs
  over lanes, it references a board lane ID.

State ownership and handoff: task cards remain task-level truth for scope,
checkpoints, and verification evidence. Sprint owns its revisions, approvals,
and ledger; lanes owns `$RIG_DIR/memory/LANES.md`,
`$RIG_DIR/.lanes/state.json`, the watcher registry, worktree assignments, and CI
staging. When a sprint runs over lanes, board rows implement the approved cards,
sprint ledger rows reference board lane IDs, and sprint closeout reads merge
state from this board (reconciled with GitHub) rather than maintaining a second
board. Lanes never rewrites sprint revisions or task cards.

Both workflows route commit, ship, and merge through the existing `/rig-ship`,
#376 live-validation, hosted CI/security, and project merge gates; neither adds
a private gate or waives one. While lanes is active, lanes owns the
`--max-active-ci` CI staging window and the single all-open-PR watcher, so a
sprint running over it does not start another watcher or poller. Lane worktree
isolation is owned by `LANES_WORKFLOW.md`, which coordinates with #1209 so the
worktree contract has one operational owner.

## Usage

```text
/rig-lanes [--lanes N|auto] [--until empty|prs|release|time <dur>]
           [--fixes-first] [--feature <slug>] [--chore]
           [--include #N,#M] [--exclude #N]
           [--watch always|off|once] [--watch-interval N] [--idle-interval N]
           [--max-open-prs N] [--max-active-ci N] [--ci-queue-wait N]
           [--serialize]
           [--worktree|--in-place]
           [--dry-run] [--resume] [--report short|full] [--model <name>]
```

Flags may also come from chat, and a chat instruction overrides the command line
for that session.

| Flag | Meaning | Default |
|---|---|---|
| `--lanes N` \| `--lanes auto` | Target active lanes; defaults to the target in `PROJECT_CONVENTIONS.md` (6–10 for this repo), else 5. `auto` = as many as the file graph allows. Lane count is independent of CI throughput | convention |
| `--until empty\|prs\|release\|time <dur>` | Stop when the board drains, a PR count is reached, a release is ready, or a time bound passes | `empty` |
| `--fixes-first` \| `--feature <slug>` \| `--chore` | Work-type ordering | `--fixes-first` |
| `--include #N,#M` / `--exclude #N` | Restrict or skip work | all board work |
| `--watch always\|off\|once` | Persistent watcher, none, or a single classification pass | `always` |
| `--watch-interval N` / `--idle-interval N` | Pending / terminal cadence in seconds; mapped to `/rig-watch-ci --interval` / `--idle-interval` | 120 / 300 |
| `--max-open-prs N` | Stop *opening* PRs beyond N (review-queue guard); does not limit lanes or CI runs | 8 |
| `--max-active-ci N` | Maximum concurrent **PR** matrix runs staged in CI (main/push runs excluded); a finished lane parks its branch until a slot frees; range 1–6 | 3 |
| `--ci-queue-wait N` | Stop staging new PR runs when any run has waited more than N minutes | 5 |
| `--serialize` | One PR run at a time (equivalent to `--max-active-ci 1`) | off |
| `--worktree` / `--in-place` | Isolated worktrees vs the current checkout | `--worktree` |
| `--dry-run` | Print the preflight and lane plan; write no board and dispatch nothing | off |
| `--resume` | Read and reconcile the existing board before acting | off |
| `--report short\|full` | One-line board vs full lane detail | `short` |
| `--model <name>` | Subagent model for lanes | harness default |

### CI staging

Keeping lanes busy and running CI are separate budgets. Stage at most
`--max-active-ci` **PR** matrix runs (default 3, range 1–6); main's post-merge
run never counts. A finished lane commits locally and parks its branch until a
slot frees. If a run waits longer than `--ci-queue-wait` minutes (default 5),
stop staging and merge — do not raise the window. Merging one staged PR
invalidates the others under the up-to-date rule, so merge the older/smaller
first and expect one rebuild.

## Board files

The board is durable and survives compaction and restarts:

- `$RIG_DIR/memory/LANES.md` — the human-readable table, queue, blocked list, and
  append-only change log.
- `$RIG_DIR/.lanes/state.json` — the machine state: schema version, target,
  stop condition, lanes, queue, and watcher record.
- `$RIG_DIR/memory/.rig-watch/` — the watcher registry, so close-out can stop
  this session's watcher.

These files are the sole execution-state store. Sprint state stays under
`$RIG_DIR/memory/sprints/<sid>/` and references board lane IDs; task cards stay
the task-level truth.

`$RIG_DIR` resolves from `.rigpath`, falling back to `$REPO/.rig`. The full
schema, reconciliation rules, lifecycle states, lane prompts, merge order, and
refill check live in
[`LANES_WORKFLOW.md`](../templates/project/.rig/processes/LANES_WORKFLOW.md).

## Lane isolation

`--worktree` (the default) gives every lane its own checkout and branch.
`--in-place` is safe only when one lane is active in that checkout; concurrent
lanes must never share a working tree.

Set up each lane with one safe mechanism, never by copying a checkout. Use
`git worktree add` from the shared repository, or `git clone --no-hardlinks`
when a lane needs its own repository:

```bash
# Preferred: a linked worktree from the shared repository.
git -C "$REPO" worktree add "$LANE_DIR" -b "$BRANCH" "<base-ref>"

# Only when a lane needs its own repository, clone without hardlinks.
git clone --no-hardlinks "$REPO" "$LANE_DIR"
```

Copying a worktree or repository can duplicate a `.git` file pointer or index,
so the copy silently shares the original object database, index, and `HEAD`;
staging in the copy then mutates the original index. A copied checkout is not
isolated. After setup, record the lane's `worktree` path and `owned_files` in
`state.json` and verify every active lane resolves its own git directory before
dispatch:

```bash
git -C "$LANE_DIR" rev-parse --absolute-git-dir
```

The primary checkout, every linked worktree, and every clone must print a
distinct absolute path. Do not use relative `--git-dir` for this check: both the
primary checkout and a separate clone print `.git`, so a clone would look like
the primary. If a lane resolves to the primary repository or another lane's
worktree, stop and recreate it.

Cross-lane rules:

- Never run `git commit`, `git rebase`, `git push`, `git stash`, or
  `git checkout`/`git switch` in another lane's worktree. Each lane's branch,
  index, and `HEAD` belong to that lane only.
- Do not edit a script or test file while a Bats run is executing it. Editing
  mid-run changes later cases or corrupts the runner; let the run finish or stop
  it, then edit and re-run.

The canonical procedure and rationale live in
[`LANES_WORKFLOW.md`](../templates/project/.rig/processes/LANES_WORKFLOW.md),
which is the single operational owner for lane worktree isolation and
write-scope ownership. Sprint mode points here instead of defining its own
worktree flags or setup procedure; the broader repository worktree lifecycle
contract is designed in #1209 and coordinates with this section.

## How the loop works

1. **Preflight** — resolve `$REPO`/`$RIG_DIR`, read conventions and tasks, list
   open PRs, check the tree, and find any live watcher.
2. **Board** — read or write `LANES.md` and `state.json`; reconcile an existing
   board with GitHub before trusting it.
3. **Fill** — fixes first, then features, then chores. A lane starts only with
   named owned files that do not overlap an active lane.
4. **Operate** — dispatch, focused checks only, commit gate, independent review
   at the exact head, merge gate.
5. **Watch** — one canonical `/rig-watch-ci` default watcher over every open PR;
   restart it before reporting if it stopped.
6. **Refill** — before every report, dispatch the next non-overlapping item or
   name the exact constraint that prevents it.
7. **Close out** — stop this session's watchers, write the final board, and hand
   off open lanes.

Before every report — ahead of the refill — the command runs a pre-report
liveness check over the registry. It starts nothing itself and prints one
verdict: reuse the live watcher, replace a live watcher that does not cover the
whole queue, or start exactly one and name why (`none`, `max-age`, `timeout`,
`signal`, `crash`). A `max-age` expiry is a clean bound stop — the watcher's
status file carries `- stop-reason: max-age` — while a crash leaves no stop
record at all. The 8 h `--max-age` stays a safety valve; the check is what keeps
coverage across a longer session.

## `gh` requirement

`/rig-lanes` requires the GitHub CLI (`gh`), authenticated for the repository,
and a GitHub-backed tracker (`issue-tracking: github`). It uses `gh` for open-PR
discovery, check state, review metadata, and merge-gate evidence. If `gh` is
missing, unauthenticated, too old, or the tracker is not GitHub, the command
stops after recording the obligation and says what could not be checked. It does
not query an unrelated repository or invent PR state.

The watcher is a **hard dependency**, not an interchangeable poller.
`/rig-lanes` requires the all-open-PR `/rig-watch-ci` from #1069 or later: every open
PR by default, a `$RIG_DIR/memory/.rig-watch/<pid>.json` registry entry that
close-out can stop, and newest-attempt check dedupe. Before starting it, the
workflow verifies those capabilities on an installed `/rig-watch-ci` surface. If
any is missing, `/rig-lanes` fails closed and tells you to run `/rig-self-upgrade`; it
never falls back to one poller per PR.

`--watch-interval` maps to `/rig-watch-ci --interval`; `--idle-interval` maps to
`/rig-watch-ci --idle-interval`. Do not use `--board` as the lanes watcher:
`rig-watch-board.py` classifies and merges, and the newest-attempt dedupe claim
applies only to the all-open-PR watcher, not board mode.

## Provider scope

The command is authored once. The install renders it to every delivered surface:

- Claude Code: `/rig-lanes`
- Codex: the generated `rig-lanes` skill, `$rig-lanes`
- OpenCode: the generated project command, `/rig-lanes`

Behavior is provider-neutral. The only provider-specific difference is the
invocation form. The workflow does not depend on a provider-specific background
tick; when the harness cannot run the watcher in the background, run it in a
foreground terminal or poll after each push.

## Safety gates

The ten hard rules in `LANES_WORKFLOW.md` are part of the contract:

- no lane without named owned files;
- no dispatch without the focused-check and no-full-suite constraint;
- no commit without the explicit gate;
- no merge without green checks at the exact reviewed head and explicit approval;
- no tracker write without approval of the exact text;
- no protected-path write by the agent;
- one watcher, not one per PR;
- refill before reporting;
- preserve unrelated untracked work;
- fixes before features and chores.

`--dry-run` prints the plan and writes nothing. Even a normal run does not treat
lane approval as commit, push, PR, merge, tracker-write, or destructive
authorization.

## Tips

The `lanes-board` Rig tip offers `/rig-lanes` when the repository has at least two
branches with unpushed commits and no current lanes board. Tips use local evidence
only, so they never call `gh` or the network.

# Command: /rig-lanes

> **Work-mode adapter:** preserve the board, refill rule, lane gates, and hard
> rules in the canonical workflow. Do not restate or relax them here.

Drive a durable multi-lane work board: keep 4–6 disjoint lanes active, fill and
refill them from the project's issues or task cards, run one persistent watcher
over every open PR for the whole session, and push each lane through independent
review to merge.

Use `$RIG_DIR/processes/LANES_WORKFLOW.md` as the sole contract for the
preflight, board schema, lane lifecycle, lane prompts, merge order, watcher
delegation, refill check, and close-out. This file is a thin adapter; resolve
`$RIG_DIR` through `.rigpath`, falling back to `$REPO/.rig`.

`/rig-lanes` is an operator, not a new authority. It never relaxes commit
approval, merge approval, tracker-write approval, protected-path rules, or the
project's ship gate.

## Usage

```
/rig-lanes [--lanes N|auto] [--until empty|prs|release|time <dur>]
           [--fixes-first] [--feature <slug>] [--chore]
           [--include #N,#M] [--exclude #N]
           [--watch always|off|once] [--watch-interval N] [--idle-interval N]
           [--max-open-prs N] [--max-active-ci N] [--ci-queue-wait N]
           [--serialize]
           [--worktree|--in-place]
           [--dry-run] [--resume] [--report short|full] [--model <name>]
```

Flags may also come from chat. A chat instruction overrides the command line for
that session.

## Flags

| Flag | Meaning | Default |
|---|---|---|
| `--lanes N` \| `--lanes auto` | Target active lanes; defaults to the target in `PROJECT_CONVENTIONS.md` (6–10 for this repo), else 5. `auto` = as many as the file graph allows. Lane count is independent of CI throughput | convention |
| `--until empty\|prs\|release\|time <dur>` | Stop condition: board drained, a PR count reached, release ready, or a time bound | `empty` |
| `--fixes-first` \| `--feature <slug>` \| `--chore` | Work-type ordering; fixes first unless another type is named | `--fixes-first` |
| `--include #N,#M` / `--exclude #N` | Restrict or skip work | all board work |
| `--watch always\|off\|once` | Persistent watcher, none, or a single classification pass | `always` |
| `--watch-interval N` / `--idle-interval N` | Pending / terminal cadence in seconds; mapped to `/rig-watch --interval` / `--idle-interval` | 120 / 300 |
| `--max-open-prs N` | Stop *opening* PRs beyond N (review-queue guard). Does not limit lanes or CI runs | 8 |
| `--max-active-ci N` | Maximum concurrent **PR** matrix runs staged in CI. Main/push runs do not count. A finished lane commits locally and parks its branch until a PR slot frees. Range 1–6 | 3 |
| `--ci-queue-wait N` | Stop staging new PR runs when any run has waited more than N minutes to start | 5 |
| `--serialize` | One PR run at a time (equivalent to `--max-active-ci 1`) | off |
| `--worktree` / `--in-place` | Isolated worktrees vs the current checkout | `--worktree` |
| `--dry-run` | Print the preflight and lane plan; write no board and dispatch nothing | off |
| `--resume` | Read the existing board and reconcile it with live state before acting | off |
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

## Loop

1. **Preflight** — resolve `$REPO` and `$RIG_DIR`, read project conventions and
   active/backlog tasks, list open PRs, check the tree, and find any live watcher.
2. **Board** — read or write `$RIG_DIR/memory/LANES.md` and
   `$RIG_DIR/.lanes/state.json`; reconcile an existing board with GitHub before
   trusting it.
3. **Fill** — fixes first, then features, then chores. A lane starts only with
   named files it owns that do not overlap an active lane. Tickets sharing a hot
   file batch onto one branch.
4. **Operate** — dispatch, focused checks only, commit gate, independent review
   at the exact head, merge gate.
5. **Watch** — delegate to the canonical persistent `/rig-watch` default (no
   `--pr`), which watches every open PR, registers its watcher, and dedupes
   check runs to the newest attempt. One watcher, one status table, one change
   log. If the installed `/rig-watch` lacks all-open-PR discovery, the
   `.rig-watch` registry, or newest-attempt dedupe, stop and tell the user to
   run `/rig-upgrade` (requires #1069 or later); never fall back to per-PR pollers. Restart a stopped watcher before reporting.
6. **Refill** — before every report, re-read the board and dispatch the next
   non-overlapping item. If none can start, name the exact constraint.
7. **Close out** — stop this session's watchers, write the final board, and hand
   off open lanes with branch, head, PR, and next action.

## Dependency

`gh` is required for PR discovery, checks, review metadata, and merge-gate
evidence, and the tracker must be GitHub-backed. If `gh` is missing,
unauthenticated, too old, or `issue-tracking:` is not `github`, stop after
recording the obligation in the owning task card and say what could not be
checked. Do not query an unrelated repository or invent PR state.

The watcher is also a hard dependency. `/rig-lanes` requires the all-open-PR
`/rig-watch` from #1069 or later, including its `$RIG_DIR/memory/.rig-watch/`
registry and newest-attempt check dedupe. An older one-shot `/rig-watch` is not
compatible: fail closed and tell the user to run `/rig-upgrade`. Do not use
`--board` as the lanes watcher, and do not claim dedupe for `--board` mode.

`--watch-interval` maps to `/rig-watch --interval`; `--idle-interval` maps to
`/rig-watch --idle-interval`. Never pass a cadence flag the installed watcher
does not accept.

## Hard rules

1. **No lane without a named file it owns.** Overlapping ownership is not a lane.
2. **No dispatch without the focused-check and no-full-suite constraint.**
3. **No commit without the explicit gate.** A prior "go" does not approve a new
   commit.
4. **No merge without green checks at the exact reviewed head and explicit approval.**
5. **No tracker write without approval of the exact text.**
6. **No protected-path write by the agent.** Draft the patch and let the owner
   apply it.
7. **One watcher, not one per PR.** Stop it at session end.
8. **Refill before reporting.** Always.
9. **Preserve unrelated untracked work.** Never delete files; move to
   `_archive/` with permission.
10. **Fixes before features and chores.** A release blocker outranks everything.

## Dry run

With `--dry-run`, stop after the preflight and the lane plan. Print the resolved
repository and `$RIG_DIR`, the open-PR summary, the candidate queue with owned
files and overlap decisions, and the exact lanes that would start. Write no
board, dispatch no lane, and start no watcher until the user approves the plan.

## Report

Keep the status scannable: lanes active vs target, open PR count, CI state,
watcher state, the next merge, refilled lanes, and blocked lanes with the exact
constraint. Detail belongs in the board file and the PR bodies.

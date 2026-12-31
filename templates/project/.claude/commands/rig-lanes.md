# Command: /rig-lanes

> **Work-mode adapter:** preserve the board, refill rule, lane gates, and hard
> rules in the canonical workflow. Do not restate or relax them here.

Drive a durable multi-lane work board: keep 4–6 disjoint lanes active, fill and
refill them from the project's issues or task cards, run one persistent watcher
over every open PR for the whole session, and push each lane through independent
review to merge.

Use `$RIG_DIR/processes/LANES_WORKFLOW.md` as the sole contract for the
preflight, board schema, lane lifecycle, lane prompts, merge order, watcher
delegation, refill check, and close-out, and `$RIG_DIR/processes/WORK_MODES.md`
for the shared lifecycle, vocabulary, state ownership, and routing. This file is
a thin adapter; resolve `$RIG_DIR` through `.rigpath`, falling back to
`$REPO/.rig`.

`/rig-lanes` is an operator, not a new authority. It never relaxes commit
approval, merge approval, tracker-write approval, protected-path rules, or the
project's ship gate.

## Boundary with `/rig-sprint`

`/rig-sprint` is the card-centric audit, planning, approval, coordination, and
closeout layer over task cards. `/rig-lanes` is the execution board operator: it
consumes an approved sprint plan or standalone issues/cards and owns the board,
lane worktrees, CI staging, the watcher, refill, and merge gates. It does not
plan sprints or audit tracker parity.

Vocabulary: **Board lane (execution slot)** is a row here (`L1`, ...). The
`lanes` key of the `plan` object in `rig sprint plan --json` holds
**Sprint non-execution bucket** entries (legacy name kept for schema
compatibility). **Task-card `Sprint lane`** is a bucket selector, not a board
lane. The sprint ledger's `Lane` column is the **Sprint batch coordination label**,
which references a board lane ID when the sprint runs over lanes.

State ownership and handoff: sprint revisions and ledger live under
`$RIG_DIR/memory/sprints/<sid>/`; this board and `$RIG_DIR/.lanes/state.json`
own execution state; task cards remain task-level truth. Sprint ledger rows
reference board lane IDs and read merge state from this board (reconciled with
GitHub). Lanes never rewrites sprint revisions or task cards. `/rig-lanes` and
`/rig-sprint` share the existing `/rig-ship`, #376 live-validation, hosted
CI/security, and project merge gates. Lane worktree isolation is owned by
`LANES_WORKFLOW.md` (coordinating with #1209); while lanes is active it owns
the `--max-active-ci` staging window and the single all-open-PR watcher, so
sprint must not start another watcher or poller.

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
| `--watch-interval N` / `--idle-interval N` | Pending / terminal cadence in seconds; mapped to `/rig-watch-ci --interval` / `--idle-interval` | 120 / 300 |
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
   at the exact head, merge gate. Where the project uses PR labels, every PR
   opens with `status: needs review` plus the applicable `type:`/`area:`
   labels; only an independent reviewer at the exact head records
   `Reviewed commit: <head>` and rotates the label to `status: reviewed`. The
   merge gate requires `review label gate` green (or the host's equivalent)
   when configured and refuses missing, `needs review`, or stale-label PRs;
   projects with `pr-labels: off` keep their own review gate policy.
5. **Watch** — delegate to the canonical persistent `/rig-watch-ci` default (no
   `--pr`), which watches every open PR, registers its watcher, and dedupes
   check runs to the newest attempt. One watcher, one status table, one change
   log. If the installed `/rig-watch-ci` lacks all-open-PR discovery, the
   `.rig-watch` registry, or newest-attempt dedupe, stop and tell the user to
   run `/rig-self-upgrade` (requires #1069 or later); never fall back to per-PR pollers. Restart a stopped watcher before reporting.
6. **Refill** — before every report, re-read the board and dispatch the next
   non-overlapping item. If none can start, name the exact constraint.
7. **Close out** — stop this session's watchers, write the final board, and hand
   off open lanes with branch, head, PR, and next action.

## Lane isolation

Summary of the canonical isolation contract in
`$RIG_DIR/processes/LANES_WORKFLOW.md`. `--worktree` (default) gives each lane
its own checkout and branch; `--in-place` is safe only when one lane is active
in that checkout. Create every lane with `git worktree add` from the shared
repository, or `git clone --no-hardlinks` when a lane needs its own repository;
never copy a checkout by hand. Copying a worktree or repository can
duplicate a `.git` file pointer or index, so the copy silently shares the
original object database, index, and `HEAD`; staging in the copy then mutates
the original index. Record `owned_files` and the lane's `worktree` path in
`state.json`. Verify each active lane with
`git -C "$LANE_DIR" rev-parse --absolute-git-dir`; the primary checkout, every
linked worktree, and every clone must print distinct absolute paths. Relative
`--git-dir` is not sufficient: both the primary checkout and a separate clone
print `.git`, so a clone would look like the primary.

Never run `git commit`, `git rebase`, `git push`, `git stash`, or
`git checkout`/`git switch` in another lane's worktree. Do not edit a script or
test file while a Bats run is executing it. The full procedure and rationale
remain in the canonical workflow.

## Watcher liveness before reporting

Run this before every report, before the refill check. It reads the registry and
starts nothing; act on its one-line verdict. `$REPO` and `$RIG_DIR` from the
preflight are reused when already set.

```bash
REPO=${REPO:-$(git rev-parse --show-toplevel 2>/dev/null)}
[ -n "$REPO" ] || exit 1
if [ -z "${RIG_DIR:-}" ]; then
  if [ -e "$REPO/.rigpath" ] || [ -L "$REPO/.rigpath" ]; then
    RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 1
  else
    RIG_DIR="$REPO/.rig"
  fi
fi
ANCHOR="${RIG_WATCH_ANCHOR:-}"
if [ -z "$ANCHOR" ]; then
  ANCHOR=$("$REPO/bin/rig" session current --json 2>/dev/null | python3 -c 'import json,sys
try: d=json.load(sys.stdin)
except ValueError: d={}
print(d.get("anchor") or "" if d.get("ok") is True else "")' 2>/dev/null) || ANCHOR=""
fi
python3 - "$RIG_DIR/memory/.rig-watch" "$ANCHOR" <<'PY'
import glob, json, os, sys

registry, anchor = sys.argv[1], sys.argv[2]


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def stop_reason(status_file, log_file):
    # The watcher writes "- stop-reason: <kind>" to the status file on every
    # clean stop, so a bound expiry is never confused with a crash.
    if status_file and os.path.isfile(status_file):
        try:
            for line in open(status_file, encoding="utf-8"):
                if line.startswith("- stop-reason:"):
                    return line.split(":", 1)[1].strip()
        except OSError:
            pass
    last = ""
    if log_file and os.path.isfile(log_file):
        try:
            for line in open(log_file, encoding="utf-8"):
                if " stop " in line:
                    last = line.split(" stop ", 1)[1].strip()
        except OSError:
            pass
    for prefix, kind in (("max-age", "max-age"), ("timeout", "timeout"),
                         ("signal:", "signal")):
        if last.startswith(prefix):
            return kind
    return ""


entries = []
for path in glob.glob(os.path.join(registry, "*.json")):
    try:
        data = json.load(open(path, encoding="utf-8"))
    except (OSError, ValueError):
        continue  # unreadable entries are tolerated; the watcher prunes them
    if not isinstance(data, dict):
        continue
    pid = data.get("pid")
    if not isinstance(pid, int) or pid <= 0:
        continue
    entries.append({
        "pid": pid,
        "anchor": str(data.get("anchor") or ""),
        "queue": str(data.get("queue") or ""),
        "started": str(data.get("started") or ""),
        "status_file": str(data.get("status_file") or ""),
        "log_file": str(data.get("log_file") or ""),
    })

live = [entry for entry in entries if alive(entry["pid"])]
all_open = [entry for entry in live if entry["queue"] == "all-open"]
if all_open:
    chosen = next((e for e in all_open if anchor and e["anchor"] == anchor),
                  all_open[0])
    owner = ("self" if anchor and chosen["anchor"] == anchor else
             "other" if chosen["anchor"] else "unattributed")
    print("rig-lanes watcher: reuse pid=%d owner=%s queue=all-open"
          % (chosen["pid"], owner))
    raise SystemExit(0)
if live:
    print("rig-lanes watcher: stop-first pid=%d queue=%s"
          % (live[0]["pid"], live[0]["queue"] or "unknown"))
    raise SystemExit(0)

def newest_activity(candidate):
    # Last artifact write beats the registry's start timestamp; a stale dead
    # entry must not outrank a newer watcher whose registry entry was removed.
    stamps = []
    for key in ("log_file", "status_file"):
        path = candidate.get(key)
        if path and os.path.isfile(path):
            try:
                stamps.append(os.path.getmtime(path))
            except OSError:
                pass
    when = max(stamps) if stamps else 0.0
    return (when, candidate.get("started", ""), candidate["pid"])


dead_entries = []
for entry in entries:
    if alive(entry["pid"]):
        continue
    entry = dict(entry)
    entry["registered"] = True
    if not entry["status_file"]:
        entry["status_file"] = os.path.join(
            registry, "status-%d.md" % entry["pid"])
    if not entry["log_file"]:
        entry["log_file"] = os.path.join(
            registry, "changes-%d.log" % entry["pid"])
    dead_entries.append(entry)

dead_pids = set(entry["pid"] for entry in dead_entries)
artifacts = []
for path in glob.glob(os.path.join(registry, "changes-*.log")):
    pid_text = os.path.basename(path)[len("changes-"):-len(".log")]
    if not pid_text.isdigit():
        continue
    pid = int(pid_text)
    if pid in dead_pids or alive(pid):
        continue
    artifacts.append({
        "pid": pid,
        "started": "",
        "status_file": os.path.join(registry, "status-%s.md" % pid_text),
        "log_file": path,
        "registered": False,
    })

candidates = dead_entries + artifacts
if candidates:
    prior = max(candidates, key=newest_activity)
    kind = stop_reason(prior.get("status_file"), prior.get("log_file"))
    if not kind and not prior["registered"] and dead_entries:
        # A one-shot log is not a crash, and must not mask an older dead
        # registry entry either.
        prior = max(dead_entries, key=newest_activity)
        kind = stop_reason(prior.get("status_file"), prior.get("log_file"))
    if kind:
        print("rig-lanes watcher: start reason=%s prior-pid=%d"
              % (kind, prior["pid"]))
    elif prior["registered"]:
        # A registered watcher that died without a stop record crashed.
        print("rig-lanes watcher: start reason=crash prior-pid=%d"
              % prior["pid"])
    else:
        # One-shot runs never register and exit without a stop record; their
        # surviving log is not evidence of a crash.
        print("rig-lanes watcher: start reason=none")
else:
    print("rig-lanes watcher: start reason=none")
PY
```

Act on the verdict:

- **`reuse`** — a watcher is live and watches every open PR. Start nothing; say
  `Watcher: running (pid N, reused)`.
- **`stop-first`** — the live watcher does not watch the full queue. Stop it with
  `SIGTERM`, wait for it to exit, then start exactly one all-open watcher. Never
  leave two running.
- **`start reason=none`** — start exactly one watcher with the `/rig-watch-ci` Step 3
  recipe; say `Watcher: started (none running)`.
- **`start reason=max-age`** — the 8 h `--max-age` bound expired. That is a bound,
  not a failure: start one watcher, keep the prior status file as evidence, and
  re-read every open PR before reporting. Say `Watcher: restarted after max-age
  expiry (prior pid N)`.
- **`start reason=timeout|signal`** — a deliberate stop. Restart only while the
  obligation is open; say how it stopped.
- **`start reason=crash`** — the process died without a stop record. Start one
  watcher, reconcile the board against `gh pr list` first, and name the crash in
  the report.

A stale registry entry (dead pid) is never an error: report it, then start the one
watcher, which prunes it at registration. Do not change `--max-age` to hide an
expiry; the liveness check is what keeps coverage, and the bound is the safety
valve.

## Dependency

`gh` is required for PR discovery, checks, review metadata, and merge-gate
evidence, and the tracker must be GitHub-backed. If `gh` is missing,
unauthenticated, too old, or `issue-tracking:` is not `github`, stop after
recording the obligation in the owning task card and say what could not be
checked. Do not query an unrelated repository or invent PR state.

The watcher is also a hard dependency. `/rig-lanes` requires the all-open-PR
`/rig-watch-ci` from #1069 or later, including its `$RIG_DIR/memory/.rig-watch/`
registry and newest-attempt check dedupe. An older one-shot `/rig-watch-ci` is not
compatible: fail closed and tell the user to run `/rig-self-upgrade`. Do not use
`--board` as the lanes watcher, and do not claim dedupe for `--board` mode.

`--watch-interval` maps to `/rig-watch-ci --interval`; `--idle-interval` maps to
`/rig-watch-ci --idle-interval`. Never pass a cadence flag the installed watcher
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
constraint. The watcher line always names how it got there — `running (pid N,
reused)`, `started (none running)`, or `restarted after max-age expiry (prior
pid N)`. Never report a board without first running the liveness check above.
Detail belongs in the board file and the PR bodies.

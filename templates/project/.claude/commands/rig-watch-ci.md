# Command: /rig-watch-ci

Hold a review obligation open until CI settles, then close it correctly: watch the
PR's checks, read failures instead of re-running everything, re-review any head
that moved after review, and merge only when the reviewed commit is the shipping
commit and two independent reviews exist.

With no flags, `/rig-watch-ci` is a **persistent watcher over every open PR** in this
repository: one background process, one `gh pr list` per cycle, one REST
check-runs read per PR, and stdout that only reports a change. A failed check is a
state to report, not a reason to exit. The watcher stops when the session stops it,
or when `--timeout` / `--max-age` is reached; use `--once` for the old
settle-and-exit contract.

`/rig-watch-ci` is the **loop**. `/rig-review-diff` is one pass over a diff,
`/rig-redteam` is an adversarial pass, `/rig-audit-claims` asks whether claims are true,
and `/rig-loose-ends` asks what was forgotten. Use `/rig-watch-ci` when a decision is
waiting on a remote, asynchronous result.

## Usage

```
/rig-watch-ci
/rig-watch-ci --pr 123 [--pr 456]
/rig-watch-ci --current
/rig-watch-ci --exclude-drafts --label ci:full
/rig-watch-ci --interval 60 --idle-interval 300 --timeout 0 --max-age 28800
/rig-watch-ci --once [--json]
/rig-watch-ci --board [--once] [--merge --order 123,456
           --required-check '[CI_JOB_GLOB]' --min-checks [EXPECTED_CHECK_COUNT]]
           [--hold-label hold]
           [--max-ticks 30 | --expires 1h] [--dry-run] [--interval 60] [--json]
```

| Flag | Meaning |
|---|---|
| `--pr N` | Narrow the queue to this PR. Repeat for a set. `--exclude-drafts` and `--label` do not filter an explicit `--pr`. |
| `--current` | Only the open PR whose head is the current branch. Restores the old current-branch-only behavior. Mutually exclusive with `--pr`. |
| `--exclude-drafts` | Drop draft PRs from the queue. |
| `--label L` | Only PRs that carry this label. Repeat to require every listed label. |
| `--interval N` | Pending cadence in seconds: used while any watched PR is pending. Default 120. |
| `--idle-interval N` | Terminal cadence in seconds: used when every watched PR is terminal (green or failed). Default 300. |
| `--timeout N` | Stop after N seconds. Default 0, meaning no timeout. With `--once`, an unset timeout means the old 3600. |
| `--max-age N` | Hard stop after N seconds, so a session that never wraps cannot leave an unkillable watcher. Default 28800 (8 h); `0` disables the bound, mirroring `--timeout 0`. The stop is recorded as `kind=max-age` in the status file and change log, and `/rig-lanes` restarts the watcher on its next report. |
| `--once` | Settle and exit with the scripted contract: `0` all green, `1` any failure or unreadable response, `2` timeout. With `--board`, classify once and make no merge call. |
| `--json` | One JSON object per change plus a final summary object. For scripted callers, not for every cycle by eye. |
| `--quiet` | Write the artifacts and exit codes; print nothing to stdout. |
| `--status-file PATH` | Override the current-state table path. Default `$RIG_DIR/memory/.rig-watch/status-<pid>.md`. |
| `--log-file PATH` | Override the append-only change log path. Default `$RIG_DIR/memory/.rig-watch/changes-<pid>.log`. |
| `--board` | Classify every open PR in this repository. Do not combine with `--pr`. |
| `--merge --order N,N` | Merge at most one listed, eligible PR per tick, in order. Unlisted PRs are watched but never merged. |
| `--hold-label LABEL` | Exclude labelled PRs from automatic merge (default `hold`). |
| `--require-review` | Require the current reviewed-commit record; always on for `--merge`. |
| `--required-check GLOB` | Require a passing check whose name matches this shell-style pattern; repeat for every CI job family that must exist before merge. |
| `--min-checks N` | Require at least this many reported checks. Required with `--required-check` for an actual `--merge` run. |
| `--dry-run` | Show a proposed merge without making the merge call. |
| `--max-ticks N`, `--expires DURATION` | Bound a board run; duration accepts seconds or `s`, `m`, `h`, `d`. |

The watcher prints one line per change, never one line per poll. `--once` exits
`0` when every watched PR is green, `1` on a failed check (or an unreadable `gh`
response), `2` on timeout, and `64` on bad usage. The persistent form exits `0` on
a clean stop: a signal, `--timeout`, or `--max-age`.

The status artifacts are the token discipline. The current-state table is
rewritten each cycle and read on demand; the change log is append-only and
survives the session. A background watcher's stdout can be discarded: the files
carry the state. Every clean stop writes one `stop <reason> kind=<kind>` line to
the change log and one `- stop-reason: <kind>` field to the status file, where
`kind` is `max-age`, `timeout`, `signal`, or `other`. A crash writes neither, so
a reader can always tell a bound expiry from a died process.

A `skipped` or `neutral` conclusion is reported as `skipping`, the same bucket
`gh pr checks` uses. It is never counted as green: an all-skipped suite is not
green, and a mixed pass/skipping suite is reported as `skipping` so the merge
gate decides whether the skip matches a path filter or a conditional job. The
watcher reports that state; it does not resolve it.

Each `gh` call is bounded at 30 s, and a stop request kills the call in flight.
Check-run pages are followed up to five pages; a list that is still truncated is
reported as an error, never as green.

Board mode is the same command with a portable helper in `bin/rig-watch-board.py`.
Run it from the repository root:

```bash
REPO=$(git rev-parse --show-toplevel) || exit 1
python3 "$REPO/bin/rig-watch-board.py" --board --once
python3 "$REPO/bin/rig-watch-board.py" --board --merge --order 123,456 \
  --required-check '[CI_JOB_GLOB]' --min-checks [EXPECTED_CHECK_COUNT] --max-ticks 30
```

Board mode classifies drafts, holds, conflicts, red checks, pending checks,
stale review labels, and green reviewed heads. A failed check yields a short
work order with the check, test ID/title when the failed job log exposes one,
and a cause line. A conflict work order reports actual paths when the base and
head commits are available for a read-only `git merge-tree`; otherwise it says
paths are unavailable and requires the owning lane to inspect a scratch merge.
The watcher never resolves a conflict. `--once` never merges, even alongside
`--merge`, and never comments. An active `--merge` run comments once per PR/head when a
`status: reviewed` label is stale; the marker in that comment prevents a
duplicate after a session restart. `--dry-run` makes no comment or merge call.
The loop stops when the board is empty or a supplied bound is met.

The newest `Reviewed commit:` or `Reviewed-SHA:` line in the PR body, comments,
or review bodies must match `headRefOid`. When the project uses the
review-label gate / labels, the PR must carry `status: reviewed`, must not
carry `status: needs review` or both status labels, and missing labels fail
closed; the review-label workflow returns a pushed or reopened PR to
`status: needs review` so the label cannot stay stale. Projects with
`pr-labels: off` do not require these labels.
The label alone is never evidence. GitHub review commit IDs corroborate and
can veto a dismissed or changes-requested review; they are not mandatory in
this repository. Before unattended merge, the watcher also requires a
reviewer-attributed comment or review record from an actor different from the
PR author, naming the head and carrying `Review verdict: CLEAN`. Finding-bearing
reviews require the normal human merge gate after author revalidation. If
independence cannot be established from GitHub data, the watcher reports the
gate and refuses automatic merge. This single-account repository may therefore
use board mode for classification while its reviewed PRs are merged manually.
Set `[CI_JOB_GLOB]` and `[EXPECTED_CHECK_COUNT]` from this repository's hosted
CI contract before an automatic merge run. A lightweight-only green check set
must never be treated as complete CI. `--once` stays read-only and does not
require those values, even when `--merge` appears in the invocation.

Queue order is declared by the caller. The helper re-reads the selected PR
and its checks immediately before any merge, uses `--match-head-commit`, and
never rebases, force-pushes, or deletes a branch. Keep the review obligation in
the owning active task card as in Step 2 below; a board tick does not replace
that durable record.

## What is portable and what is not

Two layers, only one of which is guaranteed:

- **Portable core — the watcher.** A provider-neutral shell loop over `gh`: one
  `gh pr list` per cycle, then the REST check-runs endpoint for each PR, falling
  back to the commit-status endpoint when a head reports no check runs. Its full
  source is in **Poller source** below. It has no model, no harness API, and no
  dependency on any agent runtime. It also owns its lifecycle: it registers
  itself, traps `TERM`/`INT`, writes a final snapshot, and removes its registry
  entry on a clean exit. A project can save it as a local `rig-watch-ci` script in
  `bin` if it wants one.
- **Optional — the harness.** A harness only has to start the watcher in the
  background and let it run. Nothing in `/rig-watch-ci`, `/rig-review-diff`, or
  `/rig-redteam` requires a scheduler. If the current harness cannot run
  anything in the background, run the watcher in a foreground terminal; the
  status files are the same.

The harness tick is optional; the poller is the portable core. No shipped
command depends on an OpenCode automation.

Do not add a provider-specific automation to a shipped command. Repeat the
obligation in chat and in the task file so a session that ends without a tick
still leaves a recoverable record. Never make a merge decision depend on a
harness scheduler that only one provider has.

For Claude Code and Codex, start the watcher in a background shell from the
project root (see Step 3 for the exact recipe). In OpenCode, run the same
`nohup` recipe in its terminal; this uses only the verified portable shell path.
An OpenCode interval automation may invoke the same command if that harness
exposes one, but its API is not part of the shipped workflow. If the session ends
before the watcher stops, leave the review obligation in the task card and report
the watcher's registry entry, status file, and log path in the handoff.

## Step 1 — Resolve the queue

```bash
REPO=$(git rev-parse --show-toplevel)
if [ -e "$REPO/.rigpath" ] || [ -L "$REPO/.rigpath" ]; then
  RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 1
else
  RIG_DIR="$REPO/.rig"
fi
TRACKER=$(sed -n 's/^issue-tracking:[[:space:]]*//p' "$REPO/CLAUDE.md" 2>/dev/null |
  sed -e 's/[[:space:]]#.*$//' -e 's/[[:space:]]*$//' | head -1)
TRACKER=${TRACKER:-github}
```

PR checks are a GitHub feature. When `$TRACKER` is anything other than `github`
(including `none`), say so and stop: record the obligation in the task file and
report that this command cannot poll it. Do not query an unrelated repository's
checks.

The default queue is **every open PR**, and the watcher re-reads it every cycle
so a PR opened after startup appears in the next cycle without a restart. The
watcher applies the selection itself:

- no selector — every open PR, minus drafts when `--exclude-drafts` is set and
  minus PRs lacking a requested `--label`;
- `--pr N` — only the named PRs, which bypass the draft and label filters so a
  scripted target is never silently dropped;
- `--current` — only the open PR whose head is the current branch.

For every PR, read its current state once per cycle — never guess it from local
memory. The cycle's `gh pr list` already carries the state the table needs; use
`gh pr view` only when you need a field it does not carry:

```bash
gh pr view <N> --json state,isDraft,headRefOid,headRefName,url,title,closingIssuesReferences
```

The watcher reports a PR that leaves the open list as `gone`; that is the signal
to reconcile it:

Dropping is a reconciliation, not a silent skip. Before a PR leaves the queue,
update its obligation row: `merged` for a merged PR, `abandoned` for a closed
PR with no merge (record the close reason). A queue that drops a PR while its
task-card row still says `pending-checks` is a stuck obligation, and a stuck
obligation is the defect this command exists to prevent.

## Step 2 — Record the obligation before polling

The obligation must survive the conversation. Write it into the task file that
owns the PR's issue:

1. Take the issue numbers from `closingIssuesReferences`. If there are none, the
   obligation is chat-only; say so explicitly and do not invent a task link.
2. Find the owning card under `$RIG_DIR/tasks/active/`:

   ```bash
   grep -rlF -- "#<issue>" "$RIG_DIR/tasks/active" 2>/dev/null
   ```

   Exactly one match: that is the card. Zero or several: do not pick one
   silently — report the ambiguity and keep the obligation in chat until the
   user resolves it.

3. Append this section to the card if it is absent, or update the row for each
   PR in place if it exists. Never duplicate a row, never reorder other
   sections, and never write to `tasks/done/`:

   ```markdown
   ## Review obligation

   | PR | Reviewed commit | Independent reviews | Status | Updated |
   |---|---|---|---|---|
   | #123 | — | 0 | pending-checks | 2026-12-03T10:00:00Z |
   ```

`Reviewed commit` is empty until a review completes at a specific SHA.
`Independent reviews` counts reviewers who did not write the change, at that
SHA. Status is one of `pending-checks`, `checks-failed`, `green-unreviewed`,
`delta-review-needed`, `ready-to-merge`, `merged`, or `abandoned`.

When a review completes, record the same SHA in the PR itself as
`Reviewed commit: <sha>` (or `Reviewed-SHA: <sha>`) in the body or a comment.
That is the line the `status: reviewed` check reads, and it accepts a 7-40
character prefix of the head.

This is the durable record. Print the same table in the response. Clearing it is
part of the merge step below; a session that ends mid-loop leaves the row
readable by the next one.

The table is agent-maintained prose, not an executable writer. "Never duplicate
a row" and "never write to `tasks/done/`" are a contract the agent reading the
file follows, not a guarantee the tooling enforces. For the same reason the
poller writes no task file: it reports, and you reconcile the table.

## Step 3 — Start the watcher

Start **one** persistent watcher per session. It watches the whole open queue, so
do not start one per PR. Run the **Poller source** below in the background when
the harness supports it (Claude Code's background Bash, a Codex shell session, a
separate terminal), otherwise run it in the foreground and hand the wait to the
user:

```bash
REPO=$(git rev-parse --show-toplevel) || exit 1
if [ -e "$REPO/.rigpath" ] || [ -L "$REPO/.rigpath" ]; then
  RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 1
else
  RIG_DIR="$REPO/.rig"
fi
ANCHOR=$("$REPO/bin/rig" session current --json 2>/dev/null |
  python3 -c 'import json,sys
try: data=json.load(sys.stdin)
except ValueError: data={}
print(data.get("anchor") or "" if data.get("ok") is True else "")' 2>/dev/null)
mkdir -p "$RIG_DIR/memory/.rig-watch"
POLLER="${TMPDIR:-/tmp}/rig-watch-poller"
# Write the Poller source block below to "$POLLER" once, then:
chmod 700 "$POLLER"
RIG_WATCH_ANCHOR="$ANCHOR" nohup "$POLLER" \
  --interval 120 --idle-interval 300 --max-age 28800 \
  >/dev/null 2>&1 &
```

Add `--pr N` (repeat), `--current`, `--exclude-drafts`, or `--label L` to narrow
the queue, and pass `--status-file` / `--log-file` only when a caller needs fixed
paths. Otherwise the watcher writes `status-<pid>.md` and `changes-<pid>.log`
under `$RIG_DIR/memory/.rig-watch/` and records both paths in its registry entry.

`RIG_WATCH_ANCHOR` is the exact session anchor from `bin/rig session current
--json`. Leave it empty when identity is unresolved: the watcher then registers
with an empty owner, and `/rig-session-end` reports it instead of stopping it. Never
invent an anchor.

The watcher registers `$RIG_DIR/memory/.rig-watch/<pid>.json` with its `pid`,
`pgid`, `started` timestamp, session anchor, queue, and artifact paths. Keep the
registry entry path and the artifact paths in the response so `/rig-session-end` and
`/rig-handoff` can find them. Record the exact command you ran. If the watcher
cannot start, say why and stop — a watch that is not running is not an obligation
being held.

The watcher traps `TERM`, `INT`, and `HUP`; on any of them it finishes the cycle
in progress, writes a final status snapshot, appends a `stop` line to the change
log, removes its registry entry, and exits `0`. Stop it with `SIGTERM` to its
pid, or by pid group when a launcher wrapper owns the process.

A push does not require a restart. The watcher re-reads each PR's head every
cycle and reports a head move as a change. On every push to a watched branch:

1. Record the new head SHA from the watcher's change line.
2. If the new head is not the reviewed commit, mark the row
   `delta-review-needed` before acting on any green result.
3. Re-review the delta at the new head (Step 5). The old green belongs to the
   old head.

## Step 4 — Act on what the watcher reports

The watcher's status table and change log decide the next step. Never merge on a
poll that has not settled, and never read a stale table: check the `updated`
line, then read the current state again before a merge decision.

```bash
STATUS_FILE=$RIG_DIR/memory/.rig-watch/status-<pid>.md
LOG_FILE=$RIG_DIR/memory/.rig-watch/changes-<pid>.log
tail -20 "$LOG_FILE"
cat "$STATUS_FILE"
```

### Checks settled green

Re-read the PR's state and head SHA now; a PR can merge or close between the
watcher's last cycle and this read, and checks on a merged PR are not a merge
decision:

```bash
gh pr view <N> --json state,headRefOid --jq '{state: .state, head: .headRefOid}'
```

- **`MERGED`** — set the row to `merged`, record the merge commit from
  `gh pr view <N> --json mergeCommit --jq '.mergeCommit.oid'`, and hand off to
  `/rig-post-merge`. Do not evaluate the merge gate for a merged PR and do not
  leave the row `pending-checks`.
- **`CLOSED`** — set the row to `abandoned` with the close reason and stop.
- **`OPEN`** — compare the head SHA with the `Reviewed commit` in the
  obligation table:
  - **Equal, two independent reviews present** → status `ready-to-merge`; go to
    Step 6.
  - **Equal, fewer than two independent reviews** → status `green-unreviewed`;
    dispatch `/rig-review-diff` or `/rig-redteam` now (Step 5). Green is not
    reviewed.
  - **Different** → status `delta-review-needed`; the green run belongs to a
    commit nobody reviewed. Go to Step 5 before doing anything else.

### A check failed

The watcher does not exit on a failure; it reports `fail` once and keeps
watching. Read the failures with their links:

```bash
gh pr checks <N> --json name,state,bucket,link,description
```

For each failing check:

1. Reproduce it locally with the narrowest command that exercises the failure —
   the same test file, the same lint target, the same build step. **Never run the
   project's full local suite** to confirm one failure; CI is the complete-suite
   runner and the machine is shared.
2. If it reproduces, that is a real defect: fix it, or dispatch it to the agent
   that owns the area with the reproducer attached. Record what reproduced.
3. If it does not reproduce locally, say so and check whether the check is
   flaky or environment-specific (dependency cache, runner OS, a secret that is
   absent locally). Re-running a check is a decision, not a reflex: name what you
   expect the re-run to prove. Never "fix" an unreproduced failure.
4. Never edit a test to make a failure disappear unless the test is wrong, and
   then say what was wrong with it.

Any fix means a new commit: reset `Reviewed commit` to empty and mark the row
`delta-review-needed`. The watcher will report the new head and the new checks on
its own; it does not need a restart. A fix that ships without a fresh review is
the failure mode this command exists to prevent.

Before leaving this step, set the row to `checks-failed` with the failing check
names, so a session that ends here leaves the next one a readable state rather
than a stale `pending-checks`.

### A head moved

The watcher reports `#N head <old> -> <new>`. Treat that as a new review
obligation: mark `delta-review-needed`, go to Step 5, and do not merge the new
head until the delta review records it. Checks that were green at the old head
say nothing about the new one.

### The watcher stopped

A `stop` line in the change log names the reason: `signal:TERM`, `signal:INT`,
`timeout after Ns`, or `max-age reached (Ns)`, and carries `kind=`. The final
status snapshot is the last observed state per PR and repeats the reason in its
`- stop-reason:` field.

- **Signal** — the watcher was stopped on purpose. Act on the final snapshot;
  restart only if the obligation is still open and the session is still active.
- **Timeout or max-age** — do not merge. Report the final state, the elapsed
  bound, and whether anything is still pending. Offer to resume with a longer
  `--timeout` or `--max-age`, or to investigate a check that is stuck. Mark the
  row `pending-checks`.
- **`--once` exit `2`** — the same timeout report; the run never reached a
  terminal state.

A registry entry whose pid is gone **and** whose artifacts carry no
`- stop-reason:` field is a crash, not an expiry: reconcile the board with
`gh pr list` before starting a replacement. `/rig-lanes` runs this check before
every report.

## Step 5 — Re-review a moved head

A review only covers the SHA it read. When the head moved after review, re-review
the delta rather than repeating the whole diff:

```
/rig-review-diff --delta <reviewed-sha>
```

Rules for that pass:

- Review commits `reviewed-sha..HEAD`, not the configured base remote's `<base>...HEAD` again.
- Re-open any earlier finding whose code is still present at the new head.
- Re-check any surface the delta touches, including generated artifacts and
  docs that describe the changed behavior.
- Re-run only the focused checks for the changed surface.
- Record the new head SHA in `Reviewed commit` when the delta review passes.

If the delta review is not possible (the reviewed SHA is gone after a force
push), the earlier review does not transfer. Say so, reset the counter, and
review the new head as a fresh change.

## Step 6 — Merge gate

Merge only when all six conditions hold. Each one is a fact to check, not an
inference:

1. Every required check on the exact head is `pass`. A `skipping` result is
   acceptable only when it matches a path filter or an explicitly conditional
   job; a `cancel` result is a failure.
2. Two reviews exist that the author did not write, both at the exact head SHA.
   One independent review plus the author revalidating every finding against the
   real code also counts as two pairs of eyes; author-only review does not.
3. `Reviewed commit` equals `headRefOid`.
4. Findings from those reviews are closed or explicitly accepted as non-blocking,
   each with a reproduced result or a named reason it cannot be reproduced.
5. The merge-boundary metadata check is clean. Fetch its inputs, then run the
   project CLI — it never contacts GitHub itself:

   ```bash
   gh pr view <N> --json number,state,isDraft,headRefOid,title,body,labels,commits > /tmp/pr-<N>.json
   gh pr diff <N> --name-only > /tmp/pr-<N>-files.txt
   PR_LABELS=$(python3 "$REPO/bin/rig-config" get "$REPO/CLAUDE.md" pr-labels --choices on,off) || {
     status=$?
     [ "$status" -eq 3 ] || exit 1
     PR_LABELS=
   }
   REVIEW_ARGS=(--pr /tmp/pr-<N>.json --files /tmp/pr-<N>-files.txt)
   if [ -n "$PR_LABELS" ]; then
     REVIEW_ARGS+=(--pr-labels "$PR_LABELS")
   fi
   "$REPO/bin/rig" pr review-metadata "${REVIEW_ARGS[@]}"
   ```

   Exit `3` means an approved edit or a decision is pending. Do not merge past it.
6. The user has given explicit go-ahead for **this** merge. A prior approval for
   an earlier head or another PR does not carry over.

When any condition fails, report which one and what would satisfy it. Do not
merge "green enough" and do not ask for merge approval before the other five
conditions are checked; the ask is the last step, with the evidence block from
`/rig-review-diff` above it.

After a merge: set the row to `merged`, record the merge SHA, and hand off to
`/rig-post-merge`. Do not delete the branch, the task file, or the obligation
row without explicit permission.

## Step 7 — Report format

```
## /rig-watch-ci report

**Queue:** #123 (head abc1234), #456 (head def5678)  **Watched:** 6m 12s
**Watcher:** pid 4812 · status `$RIG_DIR/memory/.rig-watch/status-4812.md`
            log `$RIG_DIR/memory/.rig-watch/changes-4812.log`
**State:** running (pending cadence 120s) | stopped (signal:TERM)

### Obligations

| PR | Reviewed commit | Independent reviews | Status |
|---|---|---|---|
| #123 | abc1234 | 2 | ready-to-merge |
| #456 | — | 0 | delta-review-needed |

### Changes observed
- #123 pending - pending=3
- #123 pass - pass=4
- #456 fail - pass=3 fail=1

### Actions taken
- [what was reproduced, fixed, dispatched, or left alone, with the exact
  narrow commands run]

### Merge gate
- Checks: PASS / FAIL / PENDING
- Independent reviews at head: N
- Reviewed commit == head: yes / no
- Merge metadata: clean / findings / not run
- Approval: requested / not requested / granted

### Next
- [one concrete next action per PR]
```

An empty action list is valid. Never report a check as green because it is
likely to pass, and never report a review as done because a reviewer was
dispatched.

## Poller source — portable core

This block is the whole watcher. Copy it to a file, or run it through `bash -s`,
and it behaves the same on any machine with `bash`, `gh`, and `python3`. It is
deliberately independent of the agent runtime: no model, no harness API, no
session state beyond the anchor it is handed.

```bash
#!/usr/bin/env bash
# Portable review watcher for the rig-watch-ci command.
# Default: persistent, every open PR re-read each cycle, change-only stdout.
# --once settles and exits 0 all green / 1 failed or unreadable / 2 timeout.
# The persistent form exits 0 on a clean stop (signal, --timeout, or --max-age).
# Usage errors exit 64.
set -u

PRS=()
CURRENT=0
EXCLUDE_DRAFTS=0
LABELS=()
INTERVAL=120
IDLE_INTERVAL=300
TIMEOUT=0
TIMEOUT_EXPLICIT=0
MAX_AGE=28800
ONCE=0
JSON=0
QUIET=0
STATUS_FILE=""
LOG_FILE=""
GH_TIMEOUT=30
PAGE_LIMIT=5

usage_error() {
  printf 'rig-watch-ci: %s\n' "$1" >&2
  exit 64
}

need_value() {
  [ "$#" -ge 2 ] || usage_error "$1 needs a value"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --pr) need_value "$@"; PRS+=("$2"); shift 2 ;;
    --current) CURRENT=1; shift ;;
    --exclude-drafts) EXCLUDE_DRAFTS=1; shift ;;
    --label) need_value "$@"; LABELS+=("$2"); shift 2 ;;
    --interval) need_value "$@"; INTERVAL="$2"; shift 2 ;;
    --idle-interval) need_value "$@"; IDLE_INTERVAL="$2"; shift 2 ;;
    --timeout) need_value "$@"; TIMEOUT="$2"; TIMEOUT_EXPLICIT=1; shift 2 ;;
    --max-age) need_value "$@"; MAX_AGE="$2"; shift 2 ;;
    --once) ONCE=1; shift ;;
    --json) JSON=1; shift ;;
    --quiet) QUIET=1; shift ;;
    --status-file) need_value "$@"; STATUS_FILE="$2"; shift 2 ;;
    --log-file) need_value "$@"; LOG_FILE="$2"; shift 2 ;;
    *) usage_error "unknown argument: $1" ;;
  esac
done

for PR in ${PRS[@]+"${PRS[@]}"}; do
  case "$PR" in
    ''|*[!0-9]*) usage_error "--pr wants a PR number, got: $PR" ;;
  esac
done
for PAIR in "interval:$INTERVAL" "idle-interval:$IDLE_INTERVAL" \
    "timeout:$TIMEOUT" "max-age:$MAX_AGE"; do
  NAME="${PAIR%%:*}"
  VALUE="${PAIR#*:}"
  case "$VALUE" in
    ''|*[!0-9]*) usage_error "--$NAME must be a whole number of seconds" ;;
  esac
done
if [ "$CURRENT" -eq 1 ] && [ "${#PRS[@]}" -gt 0 ]; then
  usage_error "--pr and --current are mutually exclusive"
fi
# With --once the old scripted contract applies: an unset timeout keeps 3600.
if [ "$ONCE" -eq 1 ] && [ "$TIMEOUT_EXPLICIT" -eq 0 ]; then
  TIMEOUT=3600
fi

command -v gh >/dev/null 2>&1 || {
  printf 'rig-watch-ci: gh is required and was not found on PATH\n' >&2
  exit 1
}

HEAD_BRANCH=""
if [ "$CURRENT" -eq 1 ]; then
  HEAD_BRANCH="$(git branch --show-current 2>/dev/null || true)"
  [ -n "$HEAD_BRANCH" ] || {
    printf 'rig-watch-ci: --current needs a checked-out branch\n' >&2
    exit 64
  }
fi

# Keep the executable name out of a slash-delimited path literal: the Codex
# generator rewrites `/rig-<name>` tokens inside fenced examples too, which
# turns this assignment into `...$rig-watch-ci.$$` and breaks under `set -u`.
WATCH_NAME=rig-watch-ci
STATE_DIR="${TMPDIR:-/tmp}/${WATCH_NAME}.$$"
mkdir -p "$STATE_DIR" || exit 69
trap 'rm -rf "$STATE_DIR"' EXIT

resolve_rig_dir() {
  local repo value
  repo="$(git rev-parse --show-toplevel 2>/dev/null)" || return 1
  [ -n "$repo" ] || return 1
  if [ -e "$repo/.rigpath" ] || [ -L "$repo/.rigpath" ]; then
    if [ -f "$repo/bin/rig-path.py" ]; then
      python3 "$repo/bin/rig-path.py" "$repo" 2>/dev/null && return 0
    fi
    value="$(sed -n '1p' "$repo/.rigpath" 2>/dev/null)"
    [ -n "$value" ] || return 1
    case "$value" in
      /*) printf '%s\n' "$value" ;;
      *) printf '%s\n' "$repo/$value" ;;
    esac
    return 0
  fi
  printf '%s\n' "$repo/.rig"
}

RIG_DIR=""
if [ -n "${RIG_WATCH_RIG_DIR:-}" ]; then
  RIG_DIR="$RIG_WATCH_RIG_DIR"
else
  RIG_DIR="$(resolve_rig_dir 2>/dev/null || true)"
fi
if [ -n "$RIG_DIR" ]; then
  ARTIFACT_DIR="$RIG_DIR/memory/.rig-watch"
else
  ARTIFACT_DIR="${TMPDIR:-/tmp}/rig-watch-state"
fi
mkdir -p "$ARTIFACT_DIR" 2>/dev/null || {
  ARTIFACT_DIR="${TMPDIR:-/tmp}/rig-watch-state"
  mkdir -p "$ARTIFACT_DIR" || exit 69
}
[ -n "$STATUS_FILE" ] || STATUS_FILE="$ARTIFACT_DIR/status-$$.md"
[ -n "$LOG_FILE" ] || LOG_FILE="$ARTIFACT_DIR/changes-$$.log"
REGISTRY_DIR="$ARTIFACT_DIR"
REG_ENTRY="$REGISTRY_DIR/$$.json"
ANCHOR="${RIG_WATCH_ANCHOR:-${RIG_SESSION_ANCHOR:-}}"
QUEUE_KIND="all-open"
if [ "$CURRENT" -eq 1 ]; then
  QUEUE_KIND="current-branch"
elif [ "${#PRS[@]}" -gt 0 ]; then
  QUEUE_KIND="named-prs"
fi
SELECTING=0
if [ "$CURRENT" -eq 1 ] || [ "${#PRS[@]}" -gt 0 ] || [ "${#LABELS[@]}" -gt 0 ]; then
  SELECTING=1
fi

now_utc() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

log_line() {
  printf '%s %s\n' "$(now_utc)" "$1" >> "$LOG_FILE" 2>/dev/null || true
}

json_string() {
  python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"
}

emit_summary() {
  # "$1" is the summary text and "$2" the exit code.
  [ "$QUIET" -eq 1 ] && return 0
  if [ "$JSON" -eq 1 ]; then
    printf '{"summary":%s,"exit":%s}\n' "$(json_string "$1")" "$2"
  else
    printf 'rig-watch-ci summary: %s\n' "$1"
  fi
}

emit_change() {
  # "$1" PR number, "$2" state, "$3" detail. Change-only: called once per change.
  log_line "#$1 $2 - $3"
  [ "$QUIET" -eq 1 ] && return 0
  if [ "$JSON" -eq 1 ]; then
    printf '{"pr":%s,"state":"%s","detail":%s}\n' "$1" "$2" "$(json_string "$3")"
  else
    printf '#%s %s - %s\n' "$1" "$2" "$3"
  fi
}

emit_event() {
  # "$1" PR number or empty, "$2" event, "$3" detail.
  if [ -n "$1" ]; then
    log_line "#$1 $2 - $3"
  else
    log_line "$2 - $3"
  fi
  [ "$QUIET" -eq 1 ] && return 0
  if [ "$JSON" -eq 1 ]; then
    if [ -n "$1" ]; then
      printf '{"pr":%s,"event":"%s","detail":%s}\n' "$1" "$2" "$(json_string "$3")"
    else
      printf '{"event":"%s","detail":%s}\n' "$2" "$(json_string "$3")"
    fi
  elif [ -n "$1" ]; then
    printf '#%s %s - %s\n' "$1" "$2" "$3"
  else
    printf 'rig-watch-ci %s: %s\n' "$2" "$3"
  fi
}

normalize_pr_list() {
  python3 -c '
import json, sys

try:
    rows = json.load(sys.stdin)
except ValueError:
    raise SystemExit("unreadable gh JSON")
if not isinstance(rows, list):
    raise SystemExit("gh returned a non-list payload")
for row in rows:
    if not isinstance(row, dict):
        continue
    labels = ",".join(
        str(item.get("name") or "")
        for item in (row.get("labels") or [])
        if isinstance(item, dict) and item.get("name")
    )
    print("%s\t%s\t%s\t%s\t%s\t%s" % (
        row.get("number") or 0,
        row.get("headRefOid") or "",
        "1" if row.get("isDraft") else "0",
        row.get("mergeable") or "UNKNOWN",
        labels or "-",
        row.get("headRefName") or "",
    ))
'
}

run_gh() {
  # "$@" is the gh command. stdout lands in $STATE_DIR/gh.out and stderr in
  # $STATE_DIR/gh.err. Returns gh's status, 124 on the per-call timeout, or 130
  # when a stop request interrupted the call. A trap on TERM/INT/HUP kills the
  # child, so a stop never waits for a slow gh.
  local status=0
  rm -f "$STATE_DIR/gh.timeout"
  : > "$STATE_DIR/gh.out"
  : > "$STATE_DIR/gh.err"
  "$@" > "$STATE_DIR/gh.out" 2> "$STATE_DIR/gh.err" &
  GH_PID=$!
  (
    sleep "$GH_TIMEOUT"
    : > "$STATE_DIR/gh.timeout"
    kill "$GH_PID" 2>/dev/null
  ) >/dev/null 2>&1 &
  WATCHDOG_PID=$!
  wait "$GH_PID" || status=$?
  kill "$WATCHDOG_PID" 2>/dev/null || true
  wait "$WATCHDOG_PID" 2>/dev/null || true
  GH_PID=""
  WATCHDOG_PID=""
  if [ "$GOING" -eq 0 ]; then
    return 130
  fi
  if [ -f "$STATE_DIR/gh.timeout" ]; then
    rm -f "$STATE_DIR/gh.timeout"
    return 124
  fi
  return "$status"
}

fetch_check_runs() {
  # "$1" is a head SHA. Writes one JSON run per line to $STATE_DIR/runs.jsonl.
  # Follows pages up to PAGE_LIMIT; a list that is still truncated is an error,
  # never green. Prints "ok", "empty", or "error|<detail>".
  local sha="$1" page=1 collected=0 total=0 counts page_len status
  : > "$STATE_DIR/runs.jsonl"
  while :; do
    run_gh gh api \
      "repos/{owner}/{repo}/commits/$sha/check-runs?per_page=100&filter=latest&page=$page"
    status=$?
    if [ "$status" -eq 130 ]; then printf 'error|stopped\n'; return 0; fi
    if [ "$status" -eq 124 ]; then
      printf 'error|check-runs timed out after %ss\n' "$GH_TIMEOUT"
      return 0
    fi
    if [ "$status" -ne 0 ]; then
      printf 'error|%s\n' "$(tr '\n' ' ' < "$STATE_DIR/gh.err" | cut -c1-200 | sed -e 's/[[:space:]]*$//')"
      return 0
    fi
    counts="$(python3 - "$STATE_DIR/gh.out" "$STATE_DIR/runs.jsonl" <<'PY'
import json
import sys

try:
    payload = json.load(open(sys.argv[1], encoding="utf-8"))
except (OSError, ValueError):
    print("-1 -1")
    raise SystemExit(0)
if not isinstance(payload, dict):
    print("-1 -1")
    raise SystemExit(0)
runs = payload.get("check_runs")
if not isinstance(runs, list):
    print("-1 -1")
    raise SystemExit(0)
with open(sys.argv[2], "a", encoding="utf-8") as handle:
    for run in runs:
        handle.write(json.dumps(run) + "\n")
try:
    total = int(payload.get("total_count") or 0)
except (TypeError, ValueError):
    total = 0
print("%d %d" % (len(runs), total))
PY
)"
    page_len="${counts%% *}"
    total="${counts##* }"
    if [ "$page_len" = "-1" ] || [ "$total" = "-1" ]; then
      printf 'error|unreadable check-runs JSON\n'
      return 0
    fi
    collected=$((collected + page_len))
    if [ "$page_len" -eq 0 ]; then
      if [ "$collected" -lt "$total" ]; then
        printf 'error|check list truncated (%d of %s)\n' "$collected" "$total"
        return 0
      fi
      break
    fi
    if [ "$collected" -ge "$total" ]; then
      break
    fi
    if [ "$page" -ge "$PAGE_LIMIT" ]; then
      printf 'error|check list truncated (%d of %s)\n' "$collected" "$total"
      return 0
    fi
    page=$((page + 1))
  done
  if [ "$collected" -eq 0 ]; then
    printf 'empty\n'
    return 0
  fi
  printf 'ok\n'
}

check_state() {
  # "$1" is a head SHA. Prints "<state>|<counts>"; state is pass, skipping,
  # pending, fail, error, or stop. One REST read per PR, newest run per name.
  local sha="$1" fetched status
  fetched="$(fetch_check_runs "$sha")"
  if [ "$GOING" -eq 0 ]; then printf 'stop|signal\n'; return 0; fi
  case "$fetched" in
    error\|*) printf '%s\n' "$fetched"; return 0 ;;
    empty)
      run_gh gh api "repos/{owner}/{repo}/commits/$sha/status?per_page=100"
      status=$?
      if [ "$status" -eq 130 ]; then printf 'stop|signal\n'; return 0; fi
      if [ "$status" -eq 124 ]; then
        printf 'error|status timed out after %ss\n' "$GH_TIMEOUT"
        return 0
      fi
      if [ "$status" -ne 0 ]; then
        printf 'error|%s\n' "$(tr '\n' ' ' < "$STATE_DIR/gh.err" | cut -c1-200 | sed -e 's/[[:space:]]*$//')"
        return 0
      fi
      python3 - "$STATE_DIR/gh.out" <<'PY'
import json
import sys

try:
    payload = json.load(open(sys.argv[1], encoding="utf-8"))
except (OSError, ValueError):
    print("error|unreadable status JSON")
    raise SystemExit(0)
if not isinstance(payload, dict):
    print("error|gh returned an unexpected status payload")
    raise SystemExit(0)
state = str(payload.get("state") or "pending")
statuses = payload.get("statuses")
counts = {}
for item in statuses if isinstance(statuses, list) else []:
    value = str(item.get("state") or "pending") if isinstance(item, dict) else "pending"
    counts[value] = counts.get(value, 0) + 1
detail = " ".join("%s=%d" % (name, counts[name]) for name in sorted(counts))
if state == "success":
    result = "pass"
elif state in ("failure", "error"):
    result = "fail"
else:
    result = "pending"
print("%s|%s" % (result, detail or "no checks reported"))
PY
      return 0
      ;;
  esac
  python3 - "$STATE_DIR/runs.jsonl" <<'PY'
import json
import sys

# Superseded attempts share a check name. Keep the newest by (started_at, id)
# before classifying, so an old failure cannot outlive the rerun that replaced it.
latest = {}
with open(sys.argv[1], encoding="utf-8") as handle:
    for line in handle:
        try:
            run = json.loads(line)
        except ValueError:
            continue
        if not isinstance(run, dict):
            continue
        name = str(run.get("name") or "")
        try:
            run_id = int(run.get("id") or 0)
        except (TypeError, ValueError):
            run_id = 0
        key = (str(run.get("started_at") or ""), run_id)
        previous = latest.get(name)
        if previous is None or key > previous[0]:
            latest[name] = (key, run)

buckets = []
for key, run in latest.values():
    status = str(run.get("status") or "")
    conclusion = str(run.get("conclusion") or "")
    if status != "completed":
        buckets.append("pending")
    elif conclusion == "success":
        buckets.append("pass")
    elif conclusion in ("neutral", "skipped"):
        # gh pr checks calls this `skipping`; it is reported, never inferred green.
        buckets.append("skipping")
    elif conclusion in ("failure", "cancelled", "timed_out",
                        "action_required", "startup_failure"):
        buckets.append("fail")
    else:
        # An unrecognised conclusion is never green.
        buckets.append("pending")

if "fail" in buckets:
    state = "fail"
elif "pending" in buckets or not buckets:
    state = "pending"
elif "skipping" in buckets:
    state = "skipping"
else:
    state = "pass"

counts = " ".join(
    "%s=%d" % (name, buckets.count(name))
    for name in ("pass", "skipping", "pending", "fail")
    if buckets.count(name)
)
print("%s|%s" % (state, counts or "no checks reported"))
PY
}

write_status() {
  # "$1" is the state note. Rewrites the current-state table atomically.
  # STOP_KIND is set just before a final write so a reader can tell a bound
  # expiry (`max-age`, `timeout`) from a deliberate stop (`signal`) or a crash
  # (no `- stop-reason:` field at all) without parsing the note text.
  [ -n "$STATUS_FILE" ] || return 0
  mkdir -p "$(dirname "$STATUS_FILE")" 2>/dev/null || true
  python3 - "$STATUS_FILE" "$1" "$(now_utc)" "$CADENCE" "$QUEUE_KIND" \
    "$SELECTED" "$$" "$STATE_DIR/rows" "$STOP_KIND" <<'PY' 2>/dev/null || true
import os
import sys

path, note, now, cadence, queue, selected, pid, rows_path, stop_kind = sys.argv[1:10]
rows = []
if os.path.isfile(rows_path):
    with open(rows_path, encoding="utf-8") as handle:
        for line in handle:
            parts = line.rstrip("\n").split("\t")
            if len(parts) == 6:
                rows.append(parts)
lines = [
    "# rig-watch-ci status",
    "",
    "- state: %s" % note,
]
if stop_kind:
    lines.append("- stop-reason: %s" % stop_kind)
lines += [
    "- updated: %s" % now,
    "- pid: %s" % pid,
    "- queue: %s (%s open)" % (queue, selected),
    "- cadence: %s" % (("%ss" % cadence) if cadence else "pending"),
    "",
    "| PR | head | checks | mergeable | review label |",
    "| --- | --- | --- | --- | --- |",
]
for number, sha, state, detail, mergeable, labels in rows:
    review = ",".join(
        label for label in labels.split(",") if label.startswith("status:")
    ) or "-"
    lines.append("| #%s | %s | %s (%s) | %s | %s |" % (
        number, sha[:7] or "-", state, detail, mergeable, review))
if not rows:
    lines.append("| — | — | — | — | — |")
temporary = path + ".tmp-%d" % os.getpid()
with open(temporary, "w", encoding="utf-8") as handle:
    handle.write("\n".join(lines) + "\n")
os.replace(temporary, path)
PY
}

clean_stale_registry() {
  # A dead pid is a watcher that died without cleanup; its entry is stale.
  local entry pid
  for entry in "$REGISTRY_DIR"/*.json; do
    [ -e "$entry" ] || continue
    pid="$(python3 -c '
import json, sys
try:
    print(json.load(open(sys.argv[1])).get("pid") or "")
except Exception:
    print("")
' "$entry" 2>/dev/null)"
    case "$pid" in
      ''|*[!0-9]*)
        rm -f "$entry"
        log_line "removed unreadable registry $(basename "$entry")"
        continue
        ;;
    esac
    [ "$pid" = "$$" ] && continue
    kill -0 "$pid" 2>/dev/null && continue
    rm -f "$entry"
    log_line "removed stale registry $(basename "$entry") pid=$pid"
  done
}

register_watcher() {
  [ "$ONCE" -eq 0 ] || return 0
  clean_stale_registry
  python3 - "$REG_ENTRY" "$$" "$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')" \
    "$(now_utc)" "$ANCHOR" "$QUEUE_KIND" "$STATUS_FILE" "$LOG_FILE" \
    "$INTERVAL" "$IDLE_INTERVAL" ${PRS[@]+"${PRS[@]}"} <<'PY'
import json
import sys

path, pid, pgid, started, anchor, queue = sys.argv[1:7]
status_file, log_file, interval, idle = sys.argv[7:11]
prs = [int(value) for value in sys.argv[11:]]
payload = {
    "pid": int(pid),
    "pgid": int(pgid) if pgid.isdigit() else None,
    "started": started,
    "anchor": anchor,
    "queue": queue,
    "prs": prs,
    "status_file": status_file,
    "log_file": log_file,
    "interval": int(interval),
    "idle_interval": int(idle),
}
with open(path + ".tmp", "w", encoding="utf-8") as handle:
    json.dump(payload, handle)
PY
  [ -f "$REG_ENTRY.tmp" ] && mv "$REG_ENTRY.tmp" "$REG_ENTRY" 2>/dev/null
  log_line "registry $REG_ENTRY"
}

remove_registry() {
  [ "$ONCE" -eq 0 ] || return 0
  rm -f "$REG_ENTRY"
}

pause() {
  # wait makes a trapped signal interrupt the pause immediately.
  sleep "$1" &
  SLEEP_PID=$!
  wait "$SLEEP_PID" 2>/dev/null || true
  SLEEP_PID=""
}

START=$SECONDS
CYCLES=0
GOING=1
STOP_REASON=""
STOP_KIND=""
CADENCE=""
LAST_SUMMARY="starting"
SELECTED=0
GH_PID=""
WATCHDOG_PID=""
SLEEP_PID=""

stop_kind() {
  # "$1" is the human stop reason. Prints the stable kind the status file
  # carries, so a later liveness check names the reason instead of guessing.
  case "$1" in
    max-age*) printf 'max-age\n' ;;
    timeout*) printf 'timeout\n' ;;
    signal:*) printf 'signal\n' ;;
    *) printf 'other\n' ;;
  esac
}

check_bound() {
  # Sets STOP_REASON and returns 0 when a persistent bound is reached.
  [ "$ONCE" -eq 1 ] && return 1
  local elapsed=$((SECONDS - START))
  if [ "$TIMEOUT" -gt 0 ] && [ "$elapsed" -ge "$TIMEOUT" ]; then
    STOP_REASON="timeout after ${TIMEOUT}s"
    return 0
  fi
  if [ "$MAX_AGE" -gt 0 ] && [ "$elapsed" -ge "$MAX_AGE" ]; then
    STOP_REASON="max-age reached (${MAX_AGE}s)"
    return 0
  fi
  return 1
}

cap_pause() {
  # "$1" is the requested cadence. --timeout and --max-age are hard bounds, so
  # sleep only until the nearest one and never past a stop request.
  local nap="$1" remaining
  if [ "$MAX_AGE" -gt 0 ]; then
    remaining=$((MAX_AGE - (SECONDS - START)))
    [ "$remaining" -lt "$nap" ] && nap="$remaining"
  fi
  if [ "$TIMEOUT" -gt 0 ]; then
    remaining=$((TIMEOUT - (SECONDS - START)))
    [ "$remaining" -lt "$nap" ] && nap="$remaining"
  fi
  [ "$nap" -ge 0 ] || nap=0
  [ "$GOING" -eq 1 ] && pause "$nap"
}

finish() {
  # "$1" exit code, "$2" stop reason, "$3" summary text.
  STOP_KIND="$(stop_kind "$2")"
  write_status "stopped ($2)"
  log_line "stop $2 kind=$STOP_KIND cycles=$CYCLES elapsed=$((SECONDS - START))s"
  remove_registry
  emit_summary "$3" "$1"
  exit "$1"
}

on_signal() {
  # A stop request ends the cycle at the next safe point and kills any child
  # gh call, so wrap's SIGTERM wait is never spent on a slow subprocess.
  STOP_REASON="signal:$1"
  GOING=0
  if [ -n "${GH_PID:-}" ]; then
    kill -KILL "$GH_PID" 2>/dev/null || true
  fi
  if [ -n "${SLEEP_PID:-}" ]; then
    kill "$SLEEP_PID" 2>/dev/null || true
  fi
}
trap 'on_signal TERM' TERM
trap 'on_signal INT' INT
trap 'on_signal HUP' HUP

log_line "start pid=$$ queue=$QUEUE_KIND interval=$INTERVAL idle=$IDLE_INTERVAL timeout=$TIMEOUT max_age=$MAX_AGE status=$STATUS_FILE"
register_watcher
write_status "starting"

while [ "$GOING" -eq 1 ]; do
  CYCLES=$((CYCLES + 1))
  if check_bound; then
    GOING=0
    break
  fi
  QUEUE_ERROR=""
  run_gh gh pr list --state open --limit 200 \
    --json number,headRefOid,headRefName,isDraft,labels,mergeable
  GH_STATUS=$?
  if [ "$GOING" -eq 0 ]; then break; fi
  if [ "$GH_STATUS" -eq 124 ]; then
    QUEUE_ERROR="gh pr list timed out after ${GH_TIMEOUT}s"
  elif [ "$GH_STATUS" -ne 0 ]; then
    QUEUE_ERROR="$(tr '\n' ' ' < "$STATE_DIR/gh.err" | cut -c1-200 |
      sed -e 's/[[:space:]]*$//')"
    [ -n "$QUEUE_ERROR" ] || QUEUE_ERROR="gh pr list failed"
  elif ! normalize_pr_list < "$STATE_DIR/gh.out" > "$STATE_DIR/list.tsv" \
      2>"$STATE_DIR/parse.err"; then
    QUEUE_ERROR="$(tr '\n' ' ' < "$STATE_DIR/parse.err" | cut -c1-200 |
      sed -e 's/[[:space:]]*$//')"
    [ -n "$QUEUE_ERROR" ] || QUEUE_ERROR="unreadable gh JSON"
  fi

  if [ -n "$QUEUE_ERROR" ]; then
    PREV_ERROR=""
    [ -f "$STATE_DIR/queue.error" ] && PREV_ERROR="$(cat "$STATE_DIR/queue.error")"
    if [ "$QUEUE_ERROR" != "$PREV_ERROR" ]; then
      emit_event "" "queue-error" "$QUEUE_ERROR"
      printf '%s\n' "$QUEUE_ERROR" > "$STATE_DIR/queue.error"
    fi
    : > "$STATE_DIR/rows"
    SELECTED=0
    PENDING=1
    FAILED=0
    ERRORED=1
    CADENCE="$INTERVAL"
    LAST_SUMMARY="queue error: $QUEUE_ERROR"
    write_status "running (queue unavailable)"
    if [ "$ONCE" -eq 1 ]; then
      emit_summary "$LAST_SUMMARY" 1
      exit 1
    fi
    cap_pause "$INTERVAL"
    continue
  fi
  rm -f "$STATE_DIR/queue.error"

  : > "$STATE_DIR/selected"
  while IFS=$'\t' read -r NUMBER SHA DRAFT MERGEABLE ROW_LABELS BRANCH; do
    [ -n "$NUMBER" ] || continue
    if [ "${#PRS[@]}" -gt 0 ]; then
      case " ${PRS[*]} " in
        *" $NUMBER "*) ;;
        *) continue ;;
      esac
    else
      if [ "$CURRENT" -eq 1 ] && [ "$BRANCH" != "$HEAD_BRANCH" ]; then
        continue
      fi
      if [ "$EXCLUDE_DRAFTS" -eq 1 ] && [ "$DRAFT" = "1" ]; then
        continue
      fi
      LABEL_OK=1
      for WANTED in ${LABELS[@]+"${LABELS[@]}"}; do
        case ",$ROW_LABELS," in
          *",$WANTED,"*) ;;
          *) LABEL_OK=0 ;;
        esac
      done
      [ "$LABEL_OK" -eq 1 ] || continue
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$NUMBER" "$SHA" "$DRAFT" "$MERGEABLE" "$ROW_LABELS" "$BRANCH" \
      >> "$STATE_DIR/selected"
  done < "$STATE_DIR/list.tsv"

  EARLY_NUMBERS=" $(cut -f1 "$STATE_DIR/selected" | tr '\n' ' ') "
  for WANTED in ${PRS[@]+"${PRS[@]}"}; do
    case "$EARLY_NUMBERS" in
      *" $WANTED "*)
        rm -f "$STATE_DIR/missing.$WANTED"
        ;;
      *)
        if [ ! -f "$STATE_DIR/missing.$WANTED" ]; then
          emit_event "$WANTED" "gone" "not in the open PR list"
          : > "$STATE_DIR/missing.$WANTED"
        fi
        ;;
    esac
  done

  SELECTED=0
  PENDING=0
  SKIPPING=0
  FAILED=0
  ERRORED=0
  SUMMARY=""
  : > "$STATE_DIR/rows"
  while IFS=$'\t' read -r NUMBER SHA DRAFT MERGEABLE ROW_LABELS BRANCH; do
    [ -n "$NUMBER" ] || continue
    if [ "$GOING" -eq 0 ]; then break; fi
    if check_bound; then
      GOING=0
      break
    fi
    SELECTED=$((SELECTED + 1))
    RESULT="$(check_state "$SHA")"
    if [ "$GOING" -eq 0 ]; then break; fi
    STATE="${RESULT%%|*}"
    DETAIL="${RESULT#*|}"
    case "$STATE" in
      pending) PENDING=$((PENDING + 1)) ;;
      skipping) SKIPPING=$((SKIPPING + 1)) ;;
      fail) FAILED=$((FAILED + 1)) ;;
      error) ERRORED=$((ERRORED + 1)) ;;
    esac
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$NUMBER" "$SHA" "$STATE" "$DETAIL" "$MERGEABLE" "$ROW_LABELS" \
      >> "$STATE_DIR/rows"
    SUMMARY="${SUMMARY}#${NUMBER} ${STATE} (${DETAIL}) "
    KEY="${STATE}|${SHA}|${MERGEABLE}"
    PREVIOUS=""
    [ -f "$STATE_DIR/prev.$NUMBER" ] && PREVIOUS="$(cat "$STATE_DIR/prev.$NUMBER")"
    if [ "$KEY" != "$PREVIOUS" ]; then
      if [ -z "$PREVIOUS" ]; then
        emit_change "$NUMBER" "$STATE" "$DETAIL"
      else
        PREV_STATE="${PREVIOUS%%|*}"
        PREV_REST="${PREVIOUS#*|}"
        PREV_SHA="${PREV_REST%%|*}"
        PREV_MERGE="${PREV_REST#*|}"
        if [ "$PREV_STATE" != "$STATE" ]; then
          emit_change "$NUMBER" "$STATE" "$DETAIL"
        elif [ "$PREV_SHA" != "$SHA" ]; then
          emit_event "$NUMBER" "head" "${PREV_SHA:0:7} -> ${SHA:0:7}"
        elif [ "$PREV_MERGE" != "$MERGEABLE" ]; then
          emit_event "$NUMBER" "mergeable" "$PREV_MERGE -> $MERGEABLE"
        fi
      fi
      printf '%s\n' "$KEY" > "$STATE_DIR/prev.$NUMBER"
    fi
  done < "$STATE_DIR/selected"

  if [ "$GOING" -eq 0 ]; then
    LAST_SUMMARY="${SUMMARY% }"
    [ -n "$LAST_SUMMARY" ] || LAST_SUMMARY="no cycle completed"
    finish 0 "$STOP_REASON" "$LAST_SUMMARY"
  fi

  cut -f1 "$STATE_DIR/selected" | tr '\n' ' ' > "$STATE_DIR/numbers"
  NUMBERS=" $(cat "$STATE_DIR/numbers") "
  if [ -f "$STATE_DIR/numbers.prev" ]; then
    for OLD in $(cat "$STATE_DIR/numbers.prev"); do
      if [ "${#PRS[@]}" -gt 0 ]; then
        case " ${PRS[*]} " in
          *" $OLD "*) continue ;;
        esac
      fi
      case "$NUMBERS" in
        *" $OLD "*) ;;
        *)
          emit_event "$OLD" "gone" "closed, merged, or filtered out"
          rm -f "$STATE_DIR/prev.$OLD"
          ;;
      esac
    done
  fi
  cp "$STATE_DIR/numbers" "$STATE_DIR/numbers.prev"

  if [ "$ONCE" -eq 1 ] && [ "${#PRS[@]}" -gt 0 ]; then
    for WANTED in "${PRS[@]}"; do
      case "$NUMBERS" in
        *" $WANTED "*) ;;
        *) ERRORED=$((ERRORED + 1)) ;;
      esac
    done
  fi

  # Adaptive cadence: retry at the pending interval while anything is
  # unresolved (including an unreadable response); idle when all terminal.
  if [ "$PENDING" -gt 0 ] || [ "$ERRORED" -gt 0 ]; then
    NEXT_CADENCE="$INTERVAL"
    CADENCE_KIND="pending"
  else
    NEXT_CADENCE="$IDLE_INTERVAL"
    CADENCE_KIND="terminal"
  fi
  if [ "$NEXT_CADENCE" != "$CADENCE" ]; then
    CADENCE="$NEXT_CADENCE"
    emit_event "" "cadence" "${CADENCE}s (${CADENCE_KIND})"
  fi

  LAST_SUMMARY="${SUMMARY% }"
  [ -n "$LAST_SUMMARY" ] || LAST_SUMMARY="no PR matched the selection"
  write_status "running"

  if [ "$ONCE" -eq 1 ]; then
    if [ "$ERRORED" -gt 0 ] || [ "$FAILED" -gt 0 ]; then
      emit_summary "$LAST_SUMMARY" 1
      exit 1
    fi
    if [ "$PENDING" -eq 0 ] && [ "$SKIPPING" -eq 0 ]; then
      if [ "$SELECTED" -gt 0 ]; then
        emit_summary "$LAST_SUMMARY" 0
        exit 0
      fi
      if [ "$SELECTING" -eq 0 ]; then
        emit_summary "no open PRs to watch" 0
        exit 0
      fi
      emit_summary "no open PR matched the requested selection" 1
      exit 1
    fi
    if [ "$TIMEOUT" -gt 0 ] && [ "$((SECONDS - START))" -ge "$TIMEOUT" ]; then
      emit_summary "timeout after ${TIMEOUT}s - ${LAST_SUMMARY}" 2
      exit 2
    fi
    cap_pause "$INTERVAL"
  else
    cap_pause "$CADENCE"
  fi
done

finish 0 "$STOP_REASON" "$LAST_SUMMARY"
```

The watcher requires a `gh` new enough to support `gh pr list --json` and
`gh api` with `{owner}`/`{repo}` placeholders. If `gh` is missing, it exits `1`
before the first cycle with the error text. An authentication or API failure is
reported as an `error` line and retried at the pending cadence; a persistent
watcher never turns a transient `gh` failure into a silent green.

## Notes

- A green check is not a review. A review is not a merge approval.
- The reviewed commit is the shipping commit. If the head moves, the delta is
  reviewed and the obligation row is updated before any merge decision.
- Never run the project's full local suite from this command. CI owns the
  complete suite; this loop runs the narrow check that failed.
- Findings are leads until reproduced. An unreproduced failure is reported, not
  "fixed".
- Persistent watching does not relax review metadata, exact-head, or approval
  requirements. The watcher reports; it never merges.
- Writes in this command: the watcher's registry entry, status table, and change
  log; the task-file obligation row; comments on the PR only when the user
  approves them; and the merge only with explicit go-ahead. Never delete a
  branch, task file, or obligation row without permission.

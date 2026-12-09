# Command: /rig-watch

Hold a review obligation open until CI settles, then close it correctly: poll the
PR's checks, read failures instead of re-running everything, re-review any head
that moved after review, and merge only when the reviewed commit is the shipping
commit and two independent reviews exist.

`/rig-watch` is the **loop**. `/rig-review` is one pass over a diff,
`/rig-redteam` is an adversarial pass, `/rig-audit` asks whether claims are true,
and `/rig-sweep` asks what was forgotten. Use `/rig-watch` when a decision is
waiting on a remote, asynchronous result.

## Usage

```
/rig-watch --pr 123 [--pr 456] [--interval 60] [--timeout 3600] [--json]
/rig-watch --board [--once] [--merge --order 123,456
           --required-check '[CI_JOB_GLOB]' --min-checks [EXPECTED_CHECK_COUNT]]
           [--hold-label hold]
           [--max-ticks 30 | --expires 1h] [--dry-run] [--interval 60] [--json]
```

| Flag | Meaning |
|---|---|
| `--pr N` | PR to watch. Repeat for a queue. If omitted, use the open PR whose head is the current branch. |
| `--interval N` | Seconds between polls. Default 60. |
| `--timeout N` | Seconds before the poller gives up. Default 3600. |
| `--json` | Emit one JSON object per change plus a final summary object. |
| `--board` | Classify every open PR in this repository. Do not combine with `--pr`. |
| `--merge --order N,N` | Merge at most one listed, eligible PR per tick, in order. Unlisted PRs are watched but never merged. |
| `--hold-label LABEL` | Exclude labelled PRs from automatic merge (default `hold`). |
| `--require-review` | Require the current reviewed-commit record; always on for `--merge`. |
| `--required-check GLOB` | Require a passing check whose name matches this shell-style pattern; repeat for every CI job family that must exist before merge. |
| `--min-checks N` | Require at least this many reported checks. Required with `--required-check` for an actual `--merge` run. |
| `--once` | Classify once, print work orders, and make no merge call. |
| `--dry-run` | Show a proposed merge without making the merge call. |
| `--max-ticks N`, `--expires DURATION` | Bound a board run; duration accepts seconds or `s`, `m`, `h`, `d`. |

The poller prints one line per change, never one line per poll, and exits `0`
when every watched PR is green, `1` on a failed check (or an unreadable `gh`
response), `2` on timeout, and `64` on bad usage.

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
or review bodies must match `headRefOid`, and the PR needs `status: reviewed`.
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

- **Portable core — the poller.** A provider-neutral shell loop over
  `gh pr checks`. Its full source is in **Poller source** below. It has no
  model, no harness API, and no dependency on any agent runtime. A project can
  save it as a local `rig-watch` script in `bin` if it wants one.
- **Optional — the tick.** A harness may re-run the poller on a schedule
  (OpenCode automation, Claude Code scheduled task, cron, a terminal). Nothing
  in `/rig-watch`, `/rig-review`, or `/rig-redteam` requires one. If the current
  harness cannot run anything in the background, run the poller in a foreground
  terminal or re-run it after each push. Never make a merge decision depend on
  a tick that only one provider has.

Do not add a provider-specific automation to a shipped command. Repeat the
obligation in chat and in the task file so a session that ends without a tick
still leaves a recoverable record.

The harness tick is optional; the poller is the portable core. No shipped
command depends on an OpenCode automation.

For Claude Code and Codex, start the same helper in a background shell from
the project root, for example:

```bash
REPO=$(git rev-parse --show-toplevel) || exit 1
if [ -e "$REPO/.rigpath" ] || [ -L "$REPO/.rigpath" ]; then
  RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 1
else
  RIG_DIR="$REPO/.rig"
fi
nohup python3 "$REPO/bin/rig-watch-board.py" --board --interval 60 \
  --max-ticks 60 > "$RIG_DIR/memory/rig-watch-board.log" 2>&1 &
```

In OpenCode, run the same `nohup` recipe in its terminal; this uses only the
verified portable shell path. An OpenCode interval automation may invoke the
same command if that harness exposes one, but its API is not part of the shipped
workflow. If the session ends before the tick returns, leave the review
obligation in the task card and report the running command and log path in the
handoff.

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

Without `--pr`, resolve the current branch's PR:

```bash
HEAD_BRANCH=$(git branch --show-current)
gh pr list --head "$HEAD_BRANCH" --json number,headRefOid,url --limit 1
```

If that returns nothing, or more than one candidate for an explicit `--pr`, ask
exactly one question before watching anything.

For every PR, read its current state once — never guess it from local memory:

```bash
gh pr view <N> --json number,state,isDraft,headRefOid,headRefName,url,title,closingIssuesReferences
```

Drop closed or merged PRs from the queue with a one-line note. A merged PR is
`/rig-post-merge` work, not watch work.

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
poller writes nothing: it reports, and you reconcile the table.

## Step 3 — Start the poller

Run the **Poller source** below in the background when the harness supports it
(Claude Code's background Bash, a Codex shell session, a separate terminal),
otherwise run it in the foreground and hand the wait to the user:

```bash
POLLER="${TMPDIR:-/tmp}/rig-watch-poller"
# Write the Poller source block below to "$POLLER" once, then:
chmod 700 "$POLLER"
"$POLLER" --pr 123 --pr 456 --interval 60 --timeout 3600
```

Record the exact command you ran. If the poller cannot start, say why and stop —
a watch that is not running is not an obligation being held.

A push invalidates the run. On every push to a watched branch:

1. Record the new head SHA.
2. Restart the poller; the previous run's check state belongs to the old head.
3. If the new head is not the reviewed commit, mark the row
   `delta-review-needed` before restarting.

Do not leave two pollers watching the same PR. Stop the old one first.

## Step 4 — Act on settle

The poller's exit code decides the next step. Never merge on a poll that has not
settled.

### Exit 0 — every check green

Re-read the PR's state and head SHA now; a PR can merge or close between the
poller's last check and this read, and checks on a merged PR are not a merge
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
    dispatch `/rig-review` or `/rig-redteam` now (Step 5). Green is not
    reviewed.
  - **Different** → status `delta-review-needed`; the green run belongs to a
    commit nobody reviewed. Go to Step 5 before doing anything else.

### Exit 1 — a check failed, or the checks could not be read

List the failures with their links, then read them:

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
   absent locally). Re-running a check is a decision, not a reflex: name what
   you expect the re-run to prove. Never "fix" an unreproduced failure.
4. Never edit a test to make a failure disappear unless the test is wrong, and
   then say what was wrong with it.

Any fix means a new commit: restart the loop (Step 3) and reset `Reviewed commit`
to empty. A fix that ships without a fresh review is the failure mode this
command exists to prevent.

Before leaving this step, set the row to `checks-failed` with the failing check
names, so a session that ends here leaves the next one a readable state rather
than a stale `pending-checks`.

### Exit 2 — timeout

Do not merge. Report the last observed state per PR, the elapsed timeout, and
whether anything is still pending. Offer to resume with a longer `--timeout` or
to investigate a check that is stuck. Mark the row `pending-checks`.

## Step 5 — Re-review a moved head

A review only covers the SHA it read. When the head moved after review, re-review
the delta rather than repeating the whole diff:

```
/rig-review --delta <reviewed-sha>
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
`/rig-review` above it.

After a merge: set the row to `merged`, record the merge SHA, and hand off to
`/rig-post-merge`. Do not delete the branch, the task file, or the obligation
row without explicit permission.

## Step 7 — Report format

```
## /rig-watch report

**Queue:** #123 (head abc1234), #456 (head def5678)  **Polled:** 6m 12s
**Poller exit:** 0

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

This block is the whole poller. Copy it to a file, or run it through `bash -s`,
and it behaves the same on any machine with `bash`, `gh`, and `python3`. It is
deliberately independent of the agent runtime: no model, no harness API, no
session state.

```bash
#!/usr/bin/env bash
# Portable review-loop poller for the rig-watch command.
# Exit: 0 all green, 1 failed check or unreadable gh response, 2 timeout, 64 usage.
set -u

PRS=()
INTERVAL=60
TIMEOUT=3600
JSON=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --pr)
      [ "$#" -ge 2 ] || { echo "rig-watch: --pr needs a value" >&2; exit 64; }
      PRS+=("$2"); shift 2 ;;
    --interval)
      [ "$#" -ge 2 ] || { echo "rig-watch: --interval needs a value" >&2; exit 64; }
      INTERVAL="$2"; shift 2 ;;
    --timeout)
      [ "$#" -ge 2 ] || { echo "rig-watch: --timeout needs a value" >&2; exit 64; }
      TIMEOUT="$2"; shift 2 ;;
    --json)
      JSON=1; shift ;;
    *)
      echo "rig-watch: unknown argument: $1" >&2; exit 64 ;;
  esac
done

[ "${#PRS[@]}" -gt 0 ] || { echo "rig-watch: at least one --pr is required" >&2; exit 64; }

for PR in "${PRS[@]}"; do
  case "$PR" in
    ''|*[!0-9]*) echo "rig-watch: --pr wants a PR number, got: $PR" >&2; exit 64 ;;
  esac
done
case "$INTERVAL" in
  ''|*[!0-9]*) echo "rig-watch: --interval must be a whole number of seconds" >&2; exit 64 ;;
esac
case "$TIMEOUT" in
  ''|*[!0-9]*) echo "rig-watch: --timeout must be a whole number of seconds" >&2; exit 64 ;;
esac

# Keep the executable name out of a slash-delimited path literal: the Codex
# generator rewrites `/rig-<name>` tokens inside fenced examples too, which
# turns this assignment into `...$rig-watch.$$` and breaks under `set -u`.
WATCH_NAME=rig-watch
STATE_DIR="${TMPDIR:-/tmp}/${WATCH_NAME}.$$"
mkdir -p "$STATE_DIR" || exit 69
trap 'rm -rf "$STATE_DIR"' EXIT HUP INT TERM

check_state() {
  # "$1" is a PR number. Prints "<state>|<counts>"; state is
  # pass, pending, fail, or error. The counts are gh's own buckets.
  local raw
  if ! raw="$(gh pr checks "$1" --json bucket 2>"$STATE_DIR/stderr")"; then
    printf 'error|%s\n' "$(tr '\n' ' ' < "$STATE_DIR/stderr" | cut -c1-200)"
    return 0
  fi
  printf '%s' "$raw" | python3 -c '
import json, sys

try:
    checks = json.load(sys.stdin)
except ValueError:
    print("error|unreadable gh JSON")
    raise SystemExit(0)
if not isinstance(checks, list):
    print("error|gh returned a non-list payload")
    raise SystemExit(0)
buckets = [str(item.get("bucket") or "") for item in checks]
known = ("pass", "fail", "pending", "skipping", "cancel")
if any(bucket in ("fail", "cancel") for bucket in buckets):
    state = "fail"
elif buckets and all(bucket in ("pass", "skipping") for bucket in buckets):
    state = "pass"
else:
    # Empty, pending, or an unrecognised bucket: never report green.
    state = "pending"
counts = " ".join(
    "%s=%d" % (name, buckets.count(name))
    for name in known
    if buckets.count(name)
)
extra = sorted(bucket for bucket in set(buckets) if bucket not in known)
if extra:
    counts = (counts + " " if counts else "") + " ".join(
        "%s=%d" % (name, buckets.count(name)) for name in extra
    )
print("%s|%s" % (state, counts or "no checks reported"))
'
}

json_string() {
  python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"
}

print_summary() {
  # "$1" is the summary text and "$2" the exit code.
  if [ "$JSON" -eq 1 ]; then
    printf '{"summary":%s,"exit":%s}\n' "$(json_string "$1")" "$2"
  else
    printf 'rig-watch summary: %s\n' "$1"
  fi
}

START=$SECONDS
while :; do
  ALL_PASS=1
  SUMMARY=""
  for PR in "${PRS[@]}"; do
    RESULT="$(check_state "$PR")"
    STATE="${RESULT%%|*}"
    DETAIL="${RESULT#*|}"
    PREVIOUS=""
    [ -f "$STATE_DIR/$PR.previous" ] && PREVIOUS="$(cat "$STATE_DIR/$PR.previous")"
    if [ "$STATE" != "$PREVIOUS" ]; then
      if [ "$JSON" -eq 1 ]; then
        printf '{"pr":%s,"state":"%s","detail":%s}\n' "$PR" "$STATE" "$(json_string "$DETAIL")"
      else
        printf '#%s %s - %s\n' "$PR" "$STATE" "$DETAIL"
      fi
      printf '%s\n' "$STATE" > "$STATE_DIR/$PR.previous"
    fi
    SUMMARY="${SUMMARY}#${PR} ${STATE} (${DETAIL}) "
    [ "$STATE" = "pass" ] || ALL_PASS=0
  done

  if [ "$ALL_PASS" -eq 1 ]; then
    print_summary "${SUMMARY% }" 0
    exit 0
  fi
  case "$SUMMARY" in
    *" error ("*|*" fail ("*)
      print_summary "${SUMMARY% }" 1
      exit 1
      ;;
  esac
  if [ "$((SECONDS - START))" -ge "$TIMEOUT" ]; then
    print_summary "timeout after ${TIMEOUT}s - ${SUMMARY% }" 2
    exit 2
  fi
  sleep "$INTERVAL"
done
```

The poller requires a `gh` new enough to support `gh pr checks --json`. If `gh`
is missing, unauthenticated, or too old, it exits non-zero with the error text;
report that instead of retrying in a loop.

## Notes

- A green check is not a review. A review is not a merge approval.
- The reviewed commit is the shipping commit. If the head moves, the delta is
  reviewed and the obligation row is updated before any merge decision.
- Never run the project's full local suite from this command. CI owns the
  complete suite; this loop runs the narrow check that failed.
- Findings are leads until reproduced. An unreproduced failure is reported, not
  "fixed".
- Writes in this command: the task-file obligation row, comments on the PR only
  when the user approves them, and the merge only with explicit go-ahead. Never
  delete a branch, task file, or obligation row without permission.

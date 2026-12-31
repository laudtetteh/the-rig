# Command: /rig-post-merge

Trigger this command immediately after a PR is merged to main.

`/rig-post-merge` runs the housekeeping that keeps the system clean between sessions:
verifies the merge on the base branch, updates memory, moves the task file, and
surfaces what's next.
It takes about 5 minutes and prevents the drift that accumulates when post-merge
hygiene is skipped.

**Always run this after a merge.** A `.husky/post-merge` git hook will remind you
when you pull a merge commit.

`/rig-post-merge` is scoped to the repository whose PR was merged. If the same
conversation also contains work in another project, do not update that other
project's Rig memory, task files, or session records here. For a combined
handoff after a merge, run `/rig-post-merge` for the merged project first, then run
`/rig-session-end` for the current project; each command owns only its own project state.

If the session includes a batch of related merged PRs, process them as a
batch ledger without weakening per-PR hygiene: verify each PR number, merge SHA,
closed issue set, and task row separately, then print one batch summary.

---

## What this does

Follows `$RIG_DIR/processes/POST_MERGE_WORKFLOW.md`:

1. Fetches `main` and verifies each expected merge SHA without switching the working tree
2. Adds an entry at the top of `$RIG_DIR/memory/PROGRESS.md` for the merged PR
3. When task lifecycle is installed, moves the task file from `$RIG_DIR/tasks/active/` → `$RIG_DIR/tasks/done/` and marks `**Status**` as `done`
4. Refreshes `$RIG_DIR/memory/CONTEXT_SNAPSHOT.md` without replacing task handoffs
5. **Checks feature doc freshness** — detects if merged changes overlap with documented features (see below)
6. Checks `$RIG_DIR/memory/ERRORS.md` and `$RIG_DIR/memory/RIG_GAPS.md` — prompts you to log anything unexpected or any workflow friction observed
7. Makes a housekeeping commit if memory updates weren't included in the PR
8. Acknowledges the exact processed merge SHA after housekeeping, independently of session naming
9. **Suggests a complete session name** through the shared exact-session generator (see below)
10. Surfaces the next priority and asks: **"What's next?"**

---

## Usage

```
/rig-post-merge
```

Run this immediately after you merge (or are told a PR merged). The agent asks
which PR merged if it's not clear from context.

### PR label setting

Post-merge only touches labels when a housekeeping PR is selected by
`pr-required` or an `ask` choice. Read the optional setting once:

<!-- pr-labels-read:start -->
```bash
PR_LABELS=$(python3 bin/rig-config get CLAUDE.md pr-labels --choices on,off) || {
  status=$?
  [ "$status" -eq 3 ] || exit 1
  PR_LABELS=
}
```
<!-- pr-labels-read:end -->

- **`off`:** open the housekeeping PR with no `--label` flag. No label is
  proposed or written.
- **`on`:** if `type: chore` does not exist, warn, skip that label, and continue.
  Do not create it.
- **Empty (absent):** current behavior; the housekeeping PR carries `type: chore`.

A label write always needs approval for that exact action; the housekeeping
commit approval does not cover it.

> **RIG_DIR resolution:** After the Git state check, before reading or writing
> any `$RIG_DIR/` path, use the inventory helper's resolved `rig_dir`. It handles
> in-repo, external, and relative `.rigpath` values without changing spaces.
>
> ```bash
> REPO=$(git rev-parse --show-toplevel)
> TASK_INVENTORY_JSON=$("$REPO/bin/rig" task inventory --json) || {
>   printf '%s\n' "$TASK_INVENTORY_JSON" >&2
>   exit 1
> }
> RIG_DIR=$(printf '%s' "$TASK_INVENTORY_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["rig_dir"])')
> DOCS_DIR="$REPO/docs"
> ```
>
> The steps below use `$RIG_DIR/` for Rig-managed state.

After the Git state check, use the inventory result from the block above.
If it reports `state: omitted`, record "task lifecycle omitted", skip the task
move and task handoff retirement, and continue shared memory and PR cleanup.
If it reports `state: ambiguous` or `ok: false`, stop and report its `reason`
as a task inventory error.
An installed but missing directory is not an empty task list.
If shared memory files such as `$RIG_DIR/memory/PROGRESS.md` are missing,
report "shared memory component unavailable" and stop before memory writes.

## Git state check — run first, before anything else

Before touching any files, verify the repo is in a known-good state:

```bash
git branch --show-current
git status --short
git log --oneline -3
```

Report briefly:

> "Branch: `[current branch]` | Working tree: `[clean | dirty: paths]` | HEAD: `abc1234` | Expected merge: `def5678`"

Report the current branch and uncommitted paths. Preserve both. A dirty or
shared feature checkout can verify a merged PR without switching branches:
POST_MERGE_WORKFLOW Step 1 fetches `[BASE_BRANCH]` and checks each exact merge
SHA for ancestry on the configured base remote's `[BASE_BRANCH]` (`git-remote:`, default `origin`). A later `HEAD` is normal when two
PRs merged. Set `POST_MERGE_EXPECTED_SHAS` from the report's full-SHA batch
ledger, oldest first, and retain the last verified SHA as
`POST_MERGE_ACK_SHA` in the working context.

Before acquiring the memory workflow lock, use Step 1's stageability gate. If
Rig memory or task files need a tracked housekeeping commit from a dirty or
non-base checkout, report the clean-base-checkout next action and stop before
memory writes. Do not stash, discard or switch the user's checkout. External
and gitignored Rig memory can proceed without changing tracked project files.

---

## Post-merge report step

**Run this after the git state check, before executing POST_MERGE_WORKFLOW steps.**
This report-first requirement applies equally to Claude `/rig-post-merge` and the
generated Codex `$rig-post-merge` skill. If no merge is applicable, print a
structured skipped report with the reason and next action, then stop before
writing memory.

### Collection phase

Gather all findings silently — no output yet:

1. **Merged PR** — title, number, branch name and exact merge SHA from context or merged PR metadata; `HEAD` may be a different commit
   If the user names several merged PRs, collect each PR with its merge SHA and
   closed issue list.
2. **"This session" summary** — from conversation context: all PRs merged or opened, tasks completed, issues resolved this session. Conversation context is the primary signal; PROGRESS.md markers are cross-reference only.
3. **Task file** — when installed, which file in `$RIG_DIR/tasks/active/` maps to the merged PR; when omitted, record "task lifecycle omitted"
4. **ERRORS.md additions** — infer from session context whether any unexpected behaviors, footguns, or pitfalls should be added
5. **Feature doc overlaps** — files changed in the merged PR vs. documented feature entry points (see Feature doc freshness step below)
6. **Session name** — derive suggestion from session file and conversation context
7. **Session identity** — run `bin/rig session resolve --json` read-only. If it
   returns `ended_record` or `not_found` and a native session environment variable
   is present, note that exact continuation recovery is pending. After acquiring
   the workflow lock, run `bin/rig session retrofit --agent codex --from-env --source resume --json`
   or `bin/rig session retrofit --agent claude --from-env --source resume --json`
   before other memory writes. UserPromptSubmit may already have attached a
   resumed thread from the hook event ID. If it remains `not_found`, or ended-record
   retrofit cannot create an exact active continuation, continue in degraded mode
   and skip final session-file mutation.
   Stop on ambiguous, duplicate, cross-project, malformed, or unsafe session
   state.

### Report

Print a single structured report before executing POST_MERGE_WORKFLOW:

```
## Post-merge report — [BASE_BRANCH] — [date]

**Scope:** post-merge for [project name] only
**Cross-project work:** [none | other projects mentioned: project-a, project-b — not updated here]

**Merged:** PR #N — type(scope): description
**Batch ledger:** [single PR | PR #N sha abc123 closes REF | PR #M sha def456 closes REF, REF] (REF in the `issue-tracking:` format; `none` → omit `closes`)

**This session:**
- PR #N merged: type(scope): description
- [other work items this session]
(omit if this is the only work item)

**ERRORS.md:** [N new entries: short-title-1 | no new entries]
**Feature docs:** [⚠ overlap — run /rig-doc-refresh X | no overlaps]
**Task file:** [TASK_N_slug.md → moving to done/ | no active task found | task lifecycle omitted]

**Session name:** [suggested: "type desc REF | type desc REF" | already set — appending: "..." | exact recovery pending | unresolved — no final session-file write performed | nothing meaningful shipped, skipped]
**Final session name:** [confirmed final: "..." | suggested final: "..." awaiting confirmation | unresolved — reliable name could not be set | nothing meaningful shipped, skipped]
```

If `/rig-post-merge` is skipped, print instead:

```
## Post-merge report — skipped — [date]

**Reason:** [no merged PR | expected SHA not on the base remote's [BASE_BRANCH] | tracked Rig housekeeping needs a clean base checkout | other concrete reason]
**Next action:** [merge a PR first | use a clean base checkout without changing this worktree | run /rig-session-end only | other concrete action]
```

If the collection phase finds no applicable merged PR, print the skipped report
and stop before acquiring the workflow lock. Do the same when Step 1's
tracked-housekeeping gate prevents execution.

### Execution

After printing the report, **execute POST_MERGE_WORKFLOW steps 1–9 automatically**:

- Fetch [BASE_BRANCH] and confirm each expected merge SHA is in its history
- Update PROGRESS.md, one entry per PR or an explicit combined batch summary
- Move an installed task file to `$RIG_DIR/tasks/done/` only when its batch ledger rows are terminal; skip this step when task lifecycle was omitted
- Write a shared-state draft under `$RIG_DIR/memory/`, then refresh the shared CONTEXT_SNAPSHOT.md header with `bin/rig memory write-snapshot --file "$SNAP_DRAFT" --shared-only --json`
- Add inferred ERRORS.md entries (if any)
- Make a housekeeping commit only for stageable in-repo memory or task changes
- Acknowledge the exact processed merge SHA before session naming
- Apply session name — only if user says "use that" or equivalent

All steps execute automatically. The session name is the only action requiring explicit user input.

In degraded mode for `not_found` or `ended_record`, continue project-level
post-merge housekeeping and write `CONTEXT_SNAPSHOT.md`, but do not fabricate a
session UUID, do not move any session record to `sessions/done/`, and do not
clear exact-session obligations that require a resolvable active session.
Use `memory write-snapshot --shared-only` for the shared refresh. A completed
session file cannot author `--owned-task`; after an exact active continuation
exists, its owner may update the handoff, with the writer backing up any
transfer from the completed owner. Until then, preserve the existing handoff
and report its update as pending rather than editing snapshot markers directly.
Record the exact session anchor selected during collection as
`POST_MERGE_SESSION_ANCHOR` only when resolution is exact; keep it unset in
degraded mode.

Acquire the workflow lock after the report and skip gates, before the first
POST_MERGE_WORKFLOW step. If a later verification step stops execution, release
the exact token before returning.

---

## Concurrent session guard — acquire before housekeeping

Acquire the owner-recorded memory workflow lock before changing memory. Preserve
its token through the housekeeping commit. The snapshot writer separately locks its
short atomic update:

```bash
LOCK_OWNER=$("$REPO/bin/rig" session current --json 2>/dev/null | \
  python3 -c 'import json,sys; print(json.load(sys.stdin).get("anchor") or "")' 2>/dev/null || true)
LOCK_ARGS=(acquire --json)
[[ -n "$LOCK_OWNER" ]] && LOCK_ARGS+=(--owner-anchor "$LOCK_OWNER")
[[ "${RIG_SESSION_PID:-}" =~ ^[0-9]+$ ]] && LOCK_ARGS+=(--provider-pid "$RIG_SESSION_PID")
SNAP_LOCK_JSON=$("$REPO/bin/rig" memory workflow-lock "${LOCK_ARGS[@]}") || {
  echo "Unable to write Rig memory lock: $SNAP_LOCK_JSON" >&2
  echo "No further memory writes were attempted." >&2
  exit 1
}
SNAP_LOCK_TOKEN=$(printf '%s' "$SNAP_LOCK_JSON" | \
  python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])') || exit 1
printf 'Rig workflow lock acquired: %s\n' "$SNAP_LOCK_JSON"
```

The lock reports the owner anchor, PID, and age when another workflow is active.
A dead provider PID is archived and recovered on the next acquire. For a
tool-sourced lock older than 30 minutes, verify that its workflow has stopped,
then retry acquire with `--recover-stale`. Age alone does not take over the lock;
the stale record is archived on explicit recovery.
Keep the exact `token` from the acquire output in your
working context and reassign `SNAP_LOCK_TOKEN` from that value in later tool-call
shells; variables do not persist between tool calls. Never read a replacement
token from the current lock file. Never remove another session's lock manually.
If acquire fails with `Operation not permitted`, request scoped write approval for $RIG_DIR
before retrying. This commonly happens when Codex is running in
a project whose `.rigpath` points outside the workspace writable roots.
If any step fails after acquire, release the exact token before stopping. Keep
the snapshot draft and pending merge obligation for a retry.
If exact session retrofit was pending during report collection, perform it now,
before other memory writes. Update the resolved session identity or continue in
degraded mode if exact recovery is unavailable.

---

For the snapshot step, write the current shared project state to
`$RIG_DIR/memory/.snapshot-draft-${SNAP_LOCK_TOKEN}.md`. Keep every
`## Resuming from` section out of this draft. The writer retains existing task
handoffs, including those from other active sessions. If Step 3 moved a task to
`$RIG_DIR/tasks/done/`, inspect the existing snapshot for its exact
`## Resuming from: <task-slug>` heading. Add a matched `--retire-task <task-slug>
--done-task-file "$RIG_DIR/tasks/done/<filename>"` pair for that task only.
The writer verifies the done file, refuses a matching active file, and saves a
backup before removing the handoff. Leave every other section intact:

```bash
SNAP_DRAFT="$RIG_DIR/memory/.snapshot-draft-${SNAP_LOCK_TOKEN}.md"
SNAP_ARGS=(--file "$SNAP_DRAFT" --shared-only --json)
# Append matched --retire-task TASK --done-task-file FILE pairs for tasks
# verified as done in Step 3; leave SNAP_ARGS unchanged otherwise.
"$REPO/bin/rig" memory write-snapshot "${SNAP_ARGS[@]}" || {
  "$REPO/bin/rig" memory workflow-lock release --token "$SNAP_LOCK_TOKEN" --json
  echo "Snapshot update failed; draft preserved at $SNAP_DRAFT" >&2
  exit 1
}
rm -f "$SNAP_DRAFT"
```

If the writer reports a malformed section, owner conflict or legacy lock,
preserve the draft and stop before clearing the merge obligation. Do not write
`CONTEXT_SNAPSHOT.md` directly.

---

## Feature doc freshness step

After updating PROGRESS.md (step 2), check whether the merged PR touched any files
that are covered by an existing feature doc.

**How:**

1. Resolve `$RIG_DIR` (see RIG_DIR resolution block above), then set
   `DOCS_DIR="$REPO/docs"` using the already resolved project root.
2. If `$DOCS_DIR` doesn't exist or has no `.md` files (other than `README.md`): skip this step silently.
3. Get changed files from each verified merge SHA in
   `POST_MERGE_EXPECTED_SHAS`, using its first parent as the before state.
   This also works for a squash commit's sole parent. Never use this
   checkout's `HEAD`, which may be on an unrelated feature branch:
   ```bash
   for EXPECTED_MERGE_SHA in "${POST_MERGE_EXPECTED_SHAS[@]}"; do
     git diff --name-only "${EXPECTED_MERGE_SHA}^1" "$EXPECTED_MERGE_SHA" || exit 1
   done
   ```
4. For each `.md` file in `$DOCS_DIR` (excluding `README.md`):
   - Read its `## Entry points` section and collect all file paths mentioned.
   - Check if any of the merged-PR changed files match (partial path match is fine — e.g. `src/auth.py` matches `auth` in the entry points).
5. If any feature docs have matching entry points, say:
   > "⚠ The following feature docs may be stale after this merge:
   > - `[feature-name]` (`$DOCS_DIR/<slug>.md`) — entry points overlap with changed files
   > Run `/rig-doc-refresh <name>` to re-verify."
   Do not block the rest of /rig-post-merge — this is advisory only.
6. If no overlap: skip silently.

---

## Exact merge acknowledgement

Release the workflow lock after memory housekeeping and the housekeeping commit,
before acknowledging the processed merge and presenting a session name. Another
session can then start its own memory housekeeping while the user decides.

```bash
"$REPO/bin/rig" memory workflow-lock release --token "$SNAP_LOCK_TOKEN" --json || exit 1
```

Set `POST_MERGE_ACK_SHA` to the last full SHA from Step 1's verified batch
ledger in this shell. Do not read `.post-merge-pending` to choose it. This
block runs immediately after Steps 2–6 succeed and lock release, whether or
not the user chooses a final session name. Exact acknowledgement is
merge-based: it clears the marker for this verified merge SHA, explicitly
adopts an other-session marker for the same SHA, and adopts a marker whose SHA
is a proven older ancestor of the verified merge while repairing the owner
record. A newer, mismatched, or unverified marker remains pending with a
visible refusal reason; stop before completing this session.

```bash
[[ -n "${POST_MERGE_ACK_SHA:-}" ]] || {
  echo "No verified merge SHA to acknowledge." >&2
  exit 1
}
if [[ -n "${POST_MERGE_SESSION_ANCHOR:-}" ]]; then
  ACK_SESSION_JSON=$("$REPO/bin/rig" session resolve --json) || {
    echo "Exact session resolution changed; merge reminder retained." >&2
    exit 1
  }
  ACK_SESSION_ANCHOR=$(printf '%s' "$ACK_SESSION_JSON" | \
    python3 -c 'import json,sys; print(json.load(sys.stdin).get("anchor") or "")')
  [[ "$ACK_SESSION_ANCHOR" == "$POST_MERGE_SESSION_ANCHOR" ]] || {
    echo "Session owner changed; merge reminder retained." >&2
    exit 1
  }
  if [[ -e "$RIG_DIR/memory/.post-merge-pending" || -L "$RIG_DIR/memory/.post-merge-pending" ]]; then
    ACK_RESULT=$("$REPO/bin/rig" session obligation clear --kind post-merge \
      --merge-sha "$POST_MERGE_ACK_SHA" --adopt-other-owner --adopt-stale --json) || {
        printf '%s\n' "${ACK_RESULT:-{\"ok\":false,\"reason\":\"acknowledgement_refused\"}}" >&2
        echo "Exact merge acknowledgement refused; the newer or unverified reminder remains pending. Inspect with \"$REPO/bin/rig\" session obligation status --json and acknowledge its exact merge SHA." >&2
        exit 1
      }
    printf '%s\n' "$ACK_RESULT"
  else
    ACK_SESSION_FILE=$(printf '%s' "$ACK_SESSION_JSON" | \
      python3 -c 'import json,sys; print(json.load(sys.stdin).get("session_file") or "")')
    ACK_PENDING=$(SESSION_F="$ACK_SESSION_FILE" python3 -c '
import json,os
d=json.load(open(os.environ["SESSION_F"]))
print("true" if d.get("obligations",{}).get("post_merge",{}).get("pending") is True or d.get("flags",{}).get("post_merge_pending") is True else "false")') || exit 1
    [[ "$ACK_PENDING" == false ]] || {
      echo "Session still records a pending merge but its marker is missing; stop for recovery." >&2
      exit 1
    }
    echo "No post-merge marker; exact session has no pending merge obligation."
  fi
else
  echo "Exact session identity unavailable; merge reminder retained for recovery."
fi
```

## Session naming step

After housekeeping and the exact merge acknowledgement in Step 7, derive the name
using `$RIG_DIR/rules/session-naming.md`. Include the just-merged PR and any newly
attributable work not already captured. Do not enumerate or resubmit earlier work
from memory: the shared generator merges the exact active record's persisted units
with every unit reached through its validated `kind=continuation` parent chain, and
persists the merged chain for later triggers. Earlier work is carried forward only
when a naming trigger persisted it with `--capture` or `suggest` before compaction
or parent completion; nothing captures units automatically, and the pre-compact
checkpoint is not naming evidence. Snapshots, untagged progress, branch history,
and unrelated session records are never evidence.

#### Ticket references

Ticket references follow the project's tracker. Read it before writing evidence:

```bash
REPO=$(git rev-parse --show-toplevel)
python3 "$REPO/bin/rig-tracker-config.py" show "$REPO/CLAUDE.md"
```

`REF` is one ticket reference in that tracker's format, without brackets. `RANGE`
is what the shared generator emits for the evidence list: GitHub `#` references
collapse to a lowest-to-highest span, while other trackers list up to three
ordered references and then `+N more`.

| `issue-tracking:` | `REF` example | `RANGE` example |
|---|---|---|
| `github` (or absent) | `#184` | `#130–#152` |
| `linear` | `ENG-184` | `ENG-130, ENG-131, ENG-132 +3 more` |
| `trello` | `trello:a1B2c3` | up to three card references, then `+N more` |
| `gus` | `W-1234567` | `W-1234501, W-1234502, W-1234503 +3 more` |
| Any other tracker | Configured `issue-ref-example:`, or the user's actual reference | Up to three references, then `+N more` |
| `none` | omit it | omit it |

Collect one reference per evidence unit in the unit format `type short-desc REF`
(for example `fix step accordion layout ENG-184` on `linear`); the shared generator
renders the final tier from the evidence you submit. A merged pull request may
still be named as `PR 12` under any tracker.

Submit the complete evidence list to the shared generator:

```bash
if ! NAMING_JSON=$(printf '%s\n' "$NAMING_EVIDENCE_JSON" | \
  "$REPO/bin/rig" session-name suggest --json); then
  printf 'Session naming stopped: %s\n' "$NAMING_JSON" >&2
  exit 1
fi
NAMING_ANCHOR=$(printf '%s' "$NAMING_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("session_anchor") or "")')
NAMING_NAME=$(printf '%s' "$NAMING_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["name"])')
printf '**Suggested session name:**\n`%s`\n' "$NAMING_NAME"
if [[ -z "${POST_MERGE_SESSION_ANCHOR:-}" || "$NAMING_ANCHOR" != "$POST_MERGE_SESSION_ANCHOR" ]]; then
  echo "Conversation-only suggestion: no exact acknowledged session anchor. Retain the post-merge obligation; do not call session-name set or write session state. Stop here."
  exit 1
fi
```

Do not calculate tiers or format names here. The generator is the only naming
implementation; it accumulates evidence only on the exact active session and follows
only validated continuation parents, and its returned `name` covers the complete
validated chain across compaction and continuations for units already persisted.
Submit only newly attributable units when earlier work is already stored; never
rely on agent memory for work that was not captured. If evidence is ambiguous or
incomplete, stop before proposing a complete name.
Present its returned `name` for user confirmation and preserve any user-supplied
edit verbatim.

After confirmation, re-resolve and verify the current anchor still equals
`POST_MERGE_SESSION_ANCHOR`, then verify `POST_MERGE_ACK_SHA` is still acknowledged
and no newer `.post-merge-pending` marker exists:

```bash
CURRENT_JSON=$("$REPO/bin/rig" session current --json) || exit 1
CURRENT_ANCHOR=$(printf '%s' "$CURRENT_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("anchor") or "")')
[[ -n "${POST_MERGE_SESSION_ANCHOR:-}" && "$CURRENT_ANCHOR" == "$POST_MERGE_SESSION_ANCHOR" ]] || exit 1
```

Complete only through the guarded writer:

```bash
"$REPO/bin/rig" session-name set --final --complete \
  --post-merge-ack-sha="$POST_MERGE_ACK_SHA" "$CONFIRMED_NAME"
```

If this is a continuation after `/rig-session-end`, the shared generator still
aggregates the complete validated parent chain plus current-segment work; never
restrict the name to only the active record. The completed parent record and its
final name are read-only and must be preserved unchanged.

## Flag cleanup

The exact merge acknowledgement is recorded after housekeeping and before any
session-name confirmation. The workflow lock was released before both actions.

The `.post-merge-pending` flag is written by `.husky/post-merge` after every merge
with the triggering merge SHA and timestamp, then detected by freshness hooks.
Saying “skip for current task” leaves the reminder and its merge metadata intact;
the exact-session acknowledgement confirms `/rig-post-merge` ran successfully for
that verified merge SHA. `"$REPO/bin/rig" session obligation status --json`
classifies the marker owner and merge relation; an older marker is adoptable
only when its SHA is a proven ancestor of the verified merge, and an
other-session marker is adoptable only for the same verified SHA. A newer or
unverified marker refuses with `reason` and `hint` and remains intact; show that
reason and the status command as the recovery path. The owner-recorded workflow
lock is released to unblock any concurrent `/rig-session-end` or
`/rig-post-merge` waiting to run.

---

## Notes

- `CONTEXT_SNAPSHOT.md` is the most important output — it's what orients the next
  session. A stale or missing snapshot means the next session loads PROGRESS.md in
  full instead, which is slower and less precise.
- If an installed `$RIG_DIR/tasks/active/` directory has no task files when
  `/rig-post-merge` runs, note it and skip the move. An omitted task component is
  reported separately; a missing installed directory is an inventory error.
- **Housekeeping commit convention** is controlled by `## Git workflow convention` in
  the project `CLAUDE.md`. Default is `pr-required` (branch and PR). Set
  `direct-push` explicitly to allow direct housekeeping commits; `ask` requires
  a user choice before committing.
- At the very end of the response, after every other report or chained command,
  repeat the session block: anchor, final or suggested name, and whether the
  record was completed or remains unresolved.

# Command: /rig-session-name

Suggest or update the current session name using the single canonical generator. This
command can run at any point; it does not wrap or complete the session.

## Steps

1. Read `$RIG_DIR/rules/session-naming.md` completely. Resolve `REPO` and `RIG_DIR`
   using the installed Rig path (`.rigpath` when present).
2. From the current conversation, identify each newly completed or merged work
   unit since the last capture, including work completed before compaction only
   when the current conversation still carries it. Do not enumerate or resubmit
   earlier work already persisted on the exact active record or reached through
   its validated `kind=continuation` parent chain: the generator merges those
   durable units with every unit reached through the validated chain, and every
   naming trigger uses that same complete aggregated chain. Nothing
   captures units automatically; the pre-compact checkpoint is not naming evidence
   and is never read by the generator. Persist each unit when it completes with the
   incremental capture path `"$REPO/bin/rig" session-name suggest --capture --json` (same JSON
   payload; a partial unit batch is accepted and stored without naming), because
   pre-compaction or earlier-session work survives only if a naming trigger
   previously persisted it. If a unit was not persisted before compaction and the
   current conversation no longer carries it, stop and report the missing
   evidence rather than guessing. Include a milestone only when established in
   this session. Do not infer missing facts from project history. Snapshots,
   untagged progress, branch history, and unrelated session records are never
   evidence.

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

3. Confirm the evidence list is complete. Capture the shared generator result; do
   not construct a name or tier yourself:

   ```bash
   if ! NAMING_JSON=$(printf '%s\n' "$NAMING_EVIDENCE_JSON" | \
     "$REPO/bin/rig" session-name suggest --json); then
     printf 'Session naming stopped: %s\n' "$NAMING_JSON" >&2
     exit 1
   fi
   NAMING_NAME=$(printf '%s' "$NAMING_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["name"])')
   NAMING_ANCHOR=$(printf '%s' "$NAMING_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("session_anchor") or "")')
   printf '**Suggested session name:**\n`%s`\n' "$NAMING_NAME"
   ```

   The input carries `schema_version:1`, `complete`, optional `milestone`, and
   `units` with `id`, `type`, `area`, `summary`, and `refs`. Submit only newly
   attributable units when prior work is already stored; an empty `units` list is
   accepted when the exact active record or validated continuation chain already
   holds evidence. The generator returns `ok`, `name`, `milestone`,
   `work_unit_count`, `persisted`, `session_anchor`, and the complete merged
   `units`; never reconstruct earlier work from memory or double count returned
   units. If the tool fails closed or the list cannot be verified as complete,
   explain what is missing and do not suggest a complete name. If `NAMING_ANCHOR`
   is empty, label this as a conversation-only suggestion; do not offer a
   session-file update or call the writer.
4. For an exact active anchor, present the returned `name` for confirmation or
   editing. Never apply it automatically. Preserve any user-supplied name verbatim.
5. After confirmation, if and only if `NAMING_ANCHOR` is nonempty, resolve again
   and verify the identity is unchanged before writing. A resumed client may
   already have attached its native ID through UserPromptSubmit, so refresh every
   captured identity field rather than trusting the earlier anchor:

   ```bash
   SESSION_JSON=$("$REPO/bin/rig" session current --json) || exit 1
   SESSION_FILE=$(printf '%s' "$SESSION_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("session_file") or "")')
   SESSION_UUID=$(printf '%s' "$SESSION_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("anchor") or "")')
   [[ -n "$SESSION_FILE" && -n "$SESSION_UUID" ]] || exit 1
   ```

   Then confirm the refreshed anchor still matches the generator's `NAMING_ANCHOR`
   and use only the atomic writer, passing the confirmed string as one opaque
   argument:

   ```bash
   [[ -n "$NAMING_ANCHOR" && "$SESSION_UUID" == "$NAMING_ANCHOR" ]] || exit 1
   "$REPO/bin/rig" session-name set --tentative "$CONFIRMED_NAME" # early
   "$REPO/bin/rig" session-name set --final "$CONFIRMED_NAME"     # later
   ```

   Run only the appropriate one. The writer rechecks project, provider, native id,
   anchor, lifecycle, and lock state. Normal `session-name set` stays active-only.
   To correct a finalized record the user explicitly identifies, use
   `session-name set --final --anchor <anchor> "<name>"` or `--file <session-file>`
   (never both); it validates project/integrity and atomically updates only
   `final`/`display_title` and `revision` without reopening lifecycle. Never write
   names to `CONTEXT_SNAPSHOT.md`.

If no meaningful work is attributable yet, report that no reliable name can be
suggested. End with the session anchor, proposed/confirmed name, and whether it was
written.

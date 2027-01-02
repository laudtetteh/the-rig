# Canonical session-name contract

All naming entry points (`rig-session-name`, `rig-session-end`, `rig-post-merge`, aliases,
and generated Claude, Codex, and OpenCode surfaces) MUST use the shared
`bin/rig session-name suggest --json` generator. Callers collect evidence and
render the returned name; they must not implement naming tiers or format strings.

## Evidence contract

Send one JSON object on stdin. The `refs` example uses GitHub's `#123`; substitute
your configured tracker's reference format:

```json
{"schema_version":1,"complete":true,"milestone":"...","units":[{"id":"issue-123","type":"fix","area":"upgrade","summary":"preserve tracked files","refs":["#123"]}]}
```

`REF` is one ticket reference in the project's tracker format, without brackets.
`issue-tracking: linear` uses `ENG-123`, `trello` uses `trello:CARD-ID`, and `gus`
uses `W-1234567`. Any other tracker uses its configured `issue-ref-example:` or the
user's actual reference; `none` omits references. Run
`python3 bin/rig-tracker-config.py show CLAUDE.md` to read the configured tracker.

`complete` must be true only after reconciling the current conversation, including
work completed before compaction. A unit is one merged PR, completed task, or
significant issue; use a stable id, one supported type (`feat`, `fix`, `chore`,
`docs`, `test`, `refactor`, `devops`), a lowercase area, a concise summary, and
the tracker references when the project has a tracker (`none` may omit them).
Include only work attributable to this
exact session. Conversation evidence is primary. On an exact active session the
generator accumulates units in that session record under lock, and every naming
trigger merges the same complete validated chain: the exact active record's
stored units, new units, and units reached through validated `kind=continuation` parent anchors. Parent records are read-only during naming
and are never rewritten. A continuation does not require re-submitting
earlier-session work that was persisted before the parent ended; only newly
attributable or never-captured units need to be supplied.

Persist early work explicitly before compaction or session completion:
`bin/rig session-name suggest --capture --json` validates and persists a partial
work-unit batch on the exact active record without producing a name, and every
`session-name suggest` naming call also persists the merged chain atomically
without double counting duplicate ids. Nothing captures units automatically from
the conversation, and the pre-compact checkpoint is not naming evidence and is
never read by the generator. Units survive compaction or continuation only when a
naming trigger (`--capture` or a prior naming `suggest`) already persisted them on
the exact active record. If a unit was not persisted before compaction, supply it
from the current conversation; if it can no longer be established, evidence is
incomplete and naming fails closed rather than reconstructing it from snapshots or
history. Capture and naming fail closed on invalid units, conflicting ids or
milestones, malformed lineage, or an unresolved/ended session. Never resubmit
already-captured work just to reconstruct it from memory; the generator returns
the complete accumulated units with the suggestion. A naming request may submit an
empty `units` list only when the exact active record or validated ancestor chain
already carries evidence.

Compaction continuation evidence must be supplied from the current
conversation; snapshots, unrelated checkpoints, untagged progress, branch history,
and unrelated session records are never evidence. Conflicting ids or milestones
fail closed.

An unresolved launch may use only the complete evidence explicitly supplied by
the current conversation; it never reads or writes session records. Missing or
ambiguous evidence fails closed before a complete suggestion is shown. Evidence
stored by the generator is not a session name and does not complete the session.

## Name format

The shared generator applies the same deterministic tiers to every caller:

- Up to 5 units: `type summary REF | ...`
- 6–15 units: grouped `type(area)` counts plus the reference range/list
- 16 or more: `milestone: NAME · N issues · feat/X fix/Y ... · RANGE`

For the largest tier, `N` is the number of attributable issue/PR/task units,
type counts sum to `N`, and references are the ordered tracker range/list. A
milestone is included only when supplied from current-session evidence or
validated continuation evidence. The generator returns JSON with the exact
suggested name and evidence summary.

## User confirmation and identity safety

Always present the generator's returned name for confirmation or editing. Never
silently rename a session. If the user supplies or edits a name, pass that exact
string as one opaque argument to `bin/rig session-name set`; preserve it verbatim.
The existing writer rechecks project, provider, native id, anchor, active state,
post-merge acknowledgement, and locks before mutation. Do not bypass it or write
session names to `CONTEXT_SNAPSHOT.md`.

## Correcting an ended record

`bin/rig session-name set` without an explicit target remains active-only and
still refuses ended records with `ended_record`. To correct a finalized record,
name it explicitly by anchor or file:

```bash
bin/rig session-name set --final --anchor <anchor> "<confirmed name>"
bin/rig session-name set --final --file <session-file> "<confirmed name>"
```

The ended-record edit path accepts exactly one explicit `--anchor` or `--file`,
validates the resolved path stays inside this project's session store, checks
the project identity and record integrity, and atomically updates only
`names.final`, `names.display_title`, and `revision`. It never changes lifecycle
state, reopens a session, moves the record, or rewrites any other session.
`--complete`, `--tentative`, and `--post-merge-ack-sha` are rejected on this
path, and active records must use the normal resolver-backed active path.

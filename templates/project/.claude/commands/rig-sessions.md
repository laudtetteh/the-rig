# Command: /rig-sessions

Route a session-record request to the existing CLI. This command discovers
nothing itself: every list, index, preview, and repair result is
`"$REPO/bin/rig" session ... --json` output rendered for the user.

## Resolve the CLI

Resolve `REPO="$(git rev-parse --show-toplevel)"` and stop if that fails. Call
`"$REPO/bin/rig"`, never a global `rig`, and always pass `--json`. If the binary is
missing or does not accept the requested verb, report that the install is stale and
stop; do not substitute a hand-rolled scan of session records.

## Scope

`session list`, `session archive` (including `--restore`), `session legacy`,
`session doctor`, and `session repair` already read only this project's Rig memory.
Only `session index` is machine-wide, and machine-wide it exits 2 whenever any
scanned scope has a bad record, even when it indexed everything else. A healthy
project can therefore look broken because a different project is not.

So every read-only index route passes `--project current`, and `--all` is the
deliberate exception for a machine-wide query. `--all` never changes an archive,
restore, legacy, or repair call: those verbs cannot act on another project's record.

## Route

Map the argument to one CLI call. An argument outside the Route and Confirm tables
stops the command; do not guess a nearby verb. Every `--archive`, `--restore`,
`--legacy`, and `--repair` row is a **preview** — the apply form is defined once
under Confirm.

| Invocation | CLI call |
|---|---|
| `/rig-sessions` | `bin/rig session list --json` |
| `/rig-sessions --search <term>` | `bin/rig session index --project current --search <term> --json` |
| `/rig-sessions --stale [--older-than <days>]` | `bin/rig session index --project current --stale [--older-than <days>] --json` |
| `/rig-sessions --all [--search <term>] [--stale [--older-than <days>]]` | `bin/rig session index [--search <term>] [--stale [--older-than <days>]] --json` (no `--project`) |
| `/rig-sessions --doctor` | `bin/rig session doctor --json` |
| `/rig-sessions --archive [--older-than <days>]` | `bin/rig session index --project current --stale [--older-than <days>] --json`, then `bin/rig session archive --anchor <anchor> --anchor <anchor>... [--older-than <days>] [--acknowledge-active] --json` |
| `/rig-sessions --restore` | `bin/rig session archive --list --json`, then `bin/rig session archive --restore <archive_id> --json` |
| `/rig-sessions --legacy` | `bin/rig session legacy --file <name> --json` |
| `/rig-sessions --repair` | `bin/rig session repair --anchor <anchor> --agent <claude\|codex> --native-session-id <id> --json` |
| `/rig-sessions --backfill ...` | `bin/rig session backfill --agent <claude\|codex\|opencode> --native-session-id <id> --created <ts> --ended <ts> --name <name> --provenance <text> --json` |

`session archive` requires at least one `--anchor`, and `--older-than` needs
`--stale` on the index; both minimums are 7 days. A lineage group needs every
`--anchor` its `next_step` lists, and an active member additionally needs
`--acknowledge-active`. Anchors and `next_step` come from `session index --stale`.
`session legacy` requires `--file`, reported by `session list` or `session doctor`
errors. `session repair` requires `--anchor`, `--agent`, and `--native-session-id`.
Add `--verbose` only when the user explicitly asks for native IDs, and never persist
them.

## Activity timestamps

`updated_at` (preferred) and `lifecycle.last_event_at` record the latest activity
of an exact active session record; sweep surfaces such as `session index --stale`,
`session archive`, `session reap`, and `/rig-loose-ends` read them, so an active
session must not look stale merely because it was bound earlier in a long-lived
process. `bin/rig session touch --agent <claude|codex|opencode> --native-session-id
<id> [--json]` refreshes both fields (and increments `revision`) for the exact
active record under the session locks, without changing the anchor, names,
lineage, native binding, or transcript content; ended, done, missing,
ambiguous, malformed, and cross-project records are refused with no write. The
OpenCode session plugin spawns `touch` in the background on every prompt
admission, including already-bound sessions, and never awaits it; a hung touch
is killed after a bounded timeout and cannot delay prompt admission.
`prompt-submit.sh` calls it synchronously as best effort for Claude and Codex
after exact resolution; a nonzero result is ignored and does not change the
context, though a slow touch shares the hook's time budget.

## Confirm

Every write route is two calls: the preview above, then **the same preview
invocation with `--confirm <token>` appended** — except legacy restore, which
appends `--restore <token>` instead. Nothing else changes — keep
`--older-than`, every `--anchor`, `--acknowledge-active`, `--file`, `--agent`, and
`--native-session-id`. The token is bound to the records and to those flags: changing
`--older-than`, `--acknowledge-active`, or the selected anchors fails `record_changed`,
and omitting a required identifier is refused as invalid input.

| Route | Apply call |
|---|---|
| archive | the preview call plus `--confirm <token>` |
| restore | `bin/rig session archive --restore <archive_id> --confirm <token> --json` |
| legacy quarantine | `bin/rig session legacy --file <name> --confirm <token> --json` |
| legacy restore | `bin/rig session legacy --file <name> --restore <token> --json`; the preview prints this exact `restore_command` |
| repair | the preview call plus `--confirm <token> --reason <reason>` |

`--reason` is required at repair confirm and must be 120 characters or fewer with
neither the anchor nor the native ID in it. `--agent` takes `claude` or `codex`;
`opencode` is advertised in the CLI usage but rejected, so never pass it. Confirm
only when the preview carries `no_write: true` and an empty or absent
`refusal_reasons`; otherwise report those reasons and stop. `--recover <archive_id>`
is only for an interrupted operation the CLI reports; it is not a general retry.

Show the preview's `confirmation_token` and the records it covers, then wait for the
user to approve that exact token before appending `--confirm`. Never auto-confirm from
an earlier run.

## Backfill historical sessions

`bin/rig session backfill --agent <claude|codex|opencode> --native-session-id <id>
--created <ts> --ended <ts> --name <name> --provenance <text> [--json]` is the
explicit one-step writer for past work whose original session is gone. It is not a
preview/confirm route: the six required flags are the complete input.

- Both timestamps must be ISO-8601 with a timezone (`Z` or an offset), and
  `--ended` must be at or after `--created`.
- `--native-session-id` is non-empty safe text (`ses_...` for OpenCode), `--name`
  is single-line printable text up to 200 characters, and `--provenance` is
  single-line printable text up to 240 characters.
- It writes one completed schema-v1 record into the completed-record
  destination of the project's session store (the `done` subdirectory under the
  session records inside `$RIG_DIR/memory`), named
  `session-<YYYYMMDD>-<anchor>.json`, with
  `lifecycle.state: "complete"`, `lifecycle.end_reason: "backfilled"`,
  `native.source: "backfill"`, `names.final`/`display_title` set to the name,
  a root lineage, and
  `provenance: {"contract":"rig-session-backfill/v1","source":<provenance>,"recorded_at":<now>}`.
- It atomically appends a matching newest-first `PROGRESS.md` stub with
  `<!-- sid:<anchor> -->` under `.progress.lock` (creating a standard log if
  missing) and copies no provider transcript.
- It refuses without writing when the native session ID is already bound in any
  active, done, archived, or legacy/quarantined record, when the store contains a
  malformed or future-schema record or a historical flat record (naming
  `bin/rig session legacy --file <file> --json` as the next step), or when input
  validation fails. Invalid input exits 3; store guard refusals exit 4.

## Render

Render a compact table and keep these visible instead of summarising them away:

- `ok` and `errors[]`, plus the exit code (2 = completed with findings, 3 = refused
  or invalid input).
- `session index`: `coverage.scopes` (per-scope `rig_dir` and `error_count`),
  `coverage.missing_projects_roots`, and `coverage.omitted_unrelated_errors`; every
  row's `ambiguous`, and on `--stale` routes its `stale_evidence.refusal_reasons`.
- `session doctor`: every `checks[]` row that is not `ok`.
- Provider, project, state, branch, name, anchor. The CLI already redacts native IDs.

### An index exit 2 is a completed query

`session index` exits 2 because it finished and found bad records, not because it
failed. Say the query completed, then report which scopes carry errors using
`coverage.scopes[].rig_dir` with its `error_count`, the reasons in `errors[]`, and
`coverage.omitted_unrelated_errors` for findings excluded by `--project current`.
Never present exit 2 as a crash, do not rerun the same command, and do not suggest a
retry: the result set is already in hand. Exit 3 is different — it is a refused or
invalid input and the rendered output must say so plainly.

## Do not

Do not read provider transcripts, session directories, or memory files to build a
list, and do not infer a session from a process, title, branch, or conversation. Every
preview and refusal carries `no_write: true`; a preview that omits it is a CLI change,
so stop before confirming.

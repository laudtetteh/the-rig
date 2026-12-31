# Session retention (`/rig-session-retention`)

The Rig ships a deterministic helper, `rig-session-retention`, plus a global
skill and a project command for inspecting provider session-retention
capabilities, configuring Claude Code's explicit user-level cleanup policy, and
archiving, restoring, or explicitly deleting older Codex and OpenCode sessions
through provider-native CLI/API surfaces. Direct transcript ownership and
pruning remain out of scope: the helper never reads, moves, or modifies provider
transcript files or SQLite databases (#1165).

## Provider coverage and limits

Session retention is asymmetric across providers; the helper reports these
limits per provider rather than treating them as uniform. See
`docs/opencode-parity-acceptance-matrix.md` for the provider surface matrix.

| Provider | Delivery | Supported | Limits |
|---|---|---|---|
| Claude Code | Global skill + project command/parity | `status --json`; preview/confirmed `config` for user-level `cleanupPeriodDays` and `desktopSessionCleanupPeriodDays` | Age-based deletion via `cleanupPeriodDays` (default 30, minimum 1, sweep runs after a session starts); `desktopSessionCleanupPeriodDays` separately controls Desktop/Cowork transcripts. No native archive/restore. `claude purge` deletes whole-project state and is not age-targeted, so the helper never uses it. |
| Codex | Global skill + project command/parity | Native list through schema-checked `codex app-server` `thread/list` (`archived` filter plus `nextCursor` pagination); archive, restore (`unarchive`), and delete through `codex archive` / `codex unarchive` / `codex delete --force <uuid>` | No documented age-based session-retention policy. `history.persistence` / `history.max_bytes` target `history.jsonl`, not a general session-retention policy, and the helper never writes `config.toml`. Delete requires `--force` and a UUID session id; non-UUID ids are refused before any mutation. |
| OpenCode | OpenCode project-tier command/skill only; no Rig global tier | Native list through paginated `GET /api/session` (archived and child sessions included) plus `GET /api/session/active`; archive/restore through `PATCH /api/session/{id}` with `{"archived": true\|false}`; delete through `opencode session delete` | No documented retention config key; Rig does not own or write `opencode.json(c)`. `opencode session delete` is documented as deleting child sessions, so the plan accounts for descendants and protects active/current/`--keep-last` descendants. OpenCode project-tier delivery only; there is no Rig global OpenCode skill root. |

The global skill `rig-session-retention-basics` lives at
`$CLAUDE_CONFIG_DIR/skills/rig-session-retention-basics/SKILL.md` and
`$CODEX_HOME/skills/rig-session-retention-basics/SKILL.md` (default `~/.agents`
when `CODEX_HOME` is unset). The project command is
`.claude/commands/rig-session-retention.md`, with generated Codex and OpenCode
project mirrors. The standalone helper is installed byte-equal in the Claude,
Codex, and project `bin/` roots.

## CLI

```text
rig-session-retention status [--json]
rig-session-retention plan --provider <codex|opencode> [--action archive|restore|delete]
    [--older-than DAYS] [--keep-last N] [--session ID]... [--json]
rig-session-retention config --provider claude
    [--cleanup-period-days N] [--desktop-cleanup-period-days N] [--confirm TOKEN] [--json]
rig-session-retention archive|prune --provider <codex|opencode>
    [--older-than DAYS] [--keep-last N] [--session ID]... [--confirm TOKEN] [--json]
rig-session-retention restore --provider <codex|opencode>
    [--older-than DAYS] [--session ID]... [--confirm TOKEN] [--json]
rig-session-retention delete --provider <codex|opencode>
    [--older-than DAYS] [--keep-last N] [--session ID]... [--confirm TOKEN] [--json]
```

`status` is the default command and is read-only. Preview is the default for
`config`, `archive`, `prune`, `restore`, and `delete`. Applying requires
repeating the same call with `--confirm <exact confirmation_token>` from the
preview; the token is bound to the action, provider, filters, exact selected
sessions and cascades with their timestamps, and for Claude the current settings
bytes. A stale or mismatched token refuses with `confirmation_mismatch` and
applies zero mutations. Apply derives mutation order from the confirmed plan
snapshot instead of taking a second ordering listing, and before each delete
mutation it revalidates live provider sessions against that snapshot: a newly
appeared descendant, a missing planned session, or changed active state or
parentage refuses with `confirmation_mismatch` before that mutation proceeds.
A session that appears after preview is therefore never silently included in an
OpenCode cascade; unrelated new sessions are left untouched. Delete is never
implied by archive or prune and requires the explicit `delete` subcommand.

`restore` selects archived sessions only and requires `--session` or
`--older-than`. `--keep-last N` protects the newest N listed sessions, and the
current provider session (`CODEX_THREAD_ID` or `OPENCODE_SESSION_ID`) and any
session the provider reports active are always protected. OpenCode deletion
uses `opencode session delete`, which cascades to child sessions; Codex
parent/child threads are also expanded from the listing so descendants are
explicitly targeted. Descendants are listed in `cascaded` and counted in
`cascade_count`; a protected descendant blocks deleting its ancestor. Delete
executes deepest children first and lists every operation. Provider mutations
are not transactional across multiple sessions: on a provider failure the
helper stops immediately, does not attempt remaining sessions, and reports
exactly what completed in `executed`.

Exit codes: `0` success, `2` usage, `3` refused or confirmation mismatch, `4`
provider failure/unavailable, `5` config or backup I/O. `--json` emits one
compact line with stable error tokens.

## `status --json`

`status --json` reports per-provider `capabilities`, `delivery`,
`retention_policy`, the observed `settings_file`, and observed settings. Setting
states are distinct:

- `absent`: the settings file does not exist.
- `unset`: the settings file is present and the key is absent.
- `malformed`: the file is a symlink, unreadable, invalid JSON/TOML, or not an
  object.
- `unknown`: the key exists but is not a valid positive integer, or no
  documented retention setting exists for that provider (Codex and OpenCode
  report `cleanupPeriodDays` as `unknown`).
- `set`: a valid positive integer value is observed.

Codex history settings are observed read-only under `CODEX_HOME/config.toml`
(default `~/.codex/config.toml`) but are not treated as session-retention
policy. OpenCode config is observed read-only and includes
`rig_owns_config: false`. The JSON document also states
`transcript_access: false` and `sqlite_access: false`.

## Claude config safety

`config --provider claude` writes only explicit user-level keys in
`${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json`. It preserves unknown keys,
backups the prior bytes to a sidecar `settings.json.rig-session-retention.bak`
file (with a numeric suffix if that exists), and writes atomically via a temp
file in the same directory and `os.replace`. It refuses symlinks, directories,
malformed JSON, files over 1 MiB, non-integers, values below 1, and an existing
target key that is not a positive integer. It never writes project settings,
Codex `config.toml`, or `opencode.json(c)`.

## Provider adapters and test overrides

Codex listing first runs `codex app-server generate-json-schema --out <temp>`
and checks the installed `v2/ThreadListParams.json` and
`v2/ThreadListResponse.json` schemas for `archived`, `cursor`, `limit`, and
`nextCursor`; a missing field fails closed with `schema_unsupported` instead of
assuming archived threads appear with empty params. It then runs an interactive
line-delimited JSON-RPC session with `codex app-server --listen stdio://`:
sends `initialize`, waits for the matching response, then sends `initialized`
and `thread/list` for both `archived: false` and `archived: true`, following
`nextCursor` pagination. Reads are line-buffered with a bounded timeout, and
the child is cleaned up/killed on EOF, malformed output, or timeout.
Codex mutations call the native `codex archive`, `codex unarchive`, and
`codex delete --force <uuid>` commands.

OpenCode listing calls `opencode api GET /api/session` with `limit=100` and
`order=desc`, following `cursor.next` across pages and omitting both `parentID`
and `archived` filters so the complete session graph (child sessions and
archived sessions, including more than 100 entries) is visible. It separately
calls `opencode api GET /api/session/active` to protect running sessions.
Archive and restore call `opencode api PATCH /api/session/<id> --data
{"archived":true|false}`; delete calls `opencode session delete <id>`, whose
provider contract removes child sessions too. The helper does not call the
nonexistent `/session/<id>/archive` route. No provider transcript path or
SQLite database is opened.

For isolated tests, `RIG_SESSION_RETENTION_CODEX_BIN` and
`RIG_SESSION_RETENTION_OPENCODE_BIN` point at fake provider CLIs, and
`RIG_SESSION_RETENTION_NOW` fixes the clock. Standard `HOME`,
`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, and `XDG_CONFIG_HOME` relocate all config
observation and writes.

## Rig Tips coverage

No tip is added for `/rig-session-retention`: local provider session state is
not Rig memory, reading provider transcripts or SQLite databases is out of
scope, and no local evidence reliably marks a retention-policy moment. The
decision is recorded in `templates/project/.rig/contextual-tips.sh`; the
per-command coverage matrix in `docs/rig-tips.md` requires the matching
`No tip` row.

## Duplicate active Codex binding recovery

`rig doctor` reports `codex_session_runtime: duplicate Codex native bindings`
when more than one current-project record claims the current
`CODEX_THREAD_ID`. The same duplicate also fails `rig session doctor`'s
`unique_native_bindings` and `continuation_lineage` checks and makes
`rig session resolve` return `duplicate_native_id` instead of guessing which
record owns the thread. The project remains operational, but doctor stays red.

### Diagnose first

```text
bin/rig session doctor --json
bin/rig doctor --json
bin/rig session resolve --agent codex --native-session-id "$CODEX_THREAD_ID" --json
```

Both doctors name the duplicate records by anchor and record file, identify the
deterministic current candidate (latest activity, then revision, then anchor and
file name) and print the exact next action. Native IDs stay redacted unless
`--verbose` is explicitly supplied. `session doctor --json` also carries a
`duplicate_native_bindings` array with `records`, `native_id_sha256`, and
`next_action`; `session resolve` includes redacted `candidates` and
`next_action` on `duplicate_native_id`. A broken graph or malformed record still
fails closed and is never repaired automatically.

### Why automatic repair is gated

`bin/rig session repair --match-transcript` or `--match-prompt` (with
`--authorize-last-resort`) fails closed with `documented_export_surface_unavailable`
and `no_write: true`. The Rig never reads or edits provider transcripts, rollout
JSONL, indexes, or SQLite databases, and no documented plain-text provider
export surface is available to prove that an older record and the current
thread are the same conversation. Repair only reopens an orphaned or
inactive record with an exact native ID supplied by the operator. Content
matching is intentionally not a silent fallback.

Age-based `session reap --older-than DAYS` also refuses a fresh duplicate with
`too_recent` until the minimum age threshold is reached, and it cannot choose
which of two equal native bindings is the current session on its own.

### Operator-approved recovery

Preview retiring the stale duplicate anchor reported by doctor:

```text
bin/rig session reap --anchor <stale-anchor> --dry-run --json
```

The preview is read-only (`no_write: true`) and reports `mode:
"explicit_anchor"`, `duplicate_binding: true`, `preserved_anchor` (the exact
current counterpart), `native_id_sha256`, and the explicit acknowledge command.
Targeted `--anchor` mode bypasses only the age threshold. It still refuses:

- the current session named by `RIG_SESSION_FILE`, `RIG_SESSION_ANCHOR`, the
  `RIG_SESSION_PID` sentinel (`/tmp/.rig-session-<pid>.uuid`), or the direct
  `session-<pid>.json` launcher path;
- a uniquely newer duplicate candidate (the deterministic current record);
- a live recorded PID unless it is the preserved counterpart's shared PID;
- any record whose recorded native ID this process still reports when no
  duplicate counterpart remains;
- non-active, missing, cross-project, malformed, symlinked, or write-refused
  records;
- a duplicate whose native ID is referenced by another record's lineage
  (`lineage.parent_native_session_id`, for example a fork or continuation
  child). Tombstoning that parent would invalidate the child graph, so the
  command refuses with `dependent_lineage_records` and makes no write or audit
  entry. Inspect those child records with `session doctor`/`session index` and
  finish or retire the dependent lineage before retrying the stale duplicate.

Malformed records or timestamps on a targeted record also fail closed with a
non-zero `storage_or_record_error`, `no_write: true`, and no audit entry; a
count-0 success is never reported for a failed target.

Apply the reviewed anchor:

```text
bin/rig session reap --anchor <stale-anchor> --acknowledge --json
```

The stale record is never deleted. Under the session bind lock it is rechecked,
then marked `inactive` with `lifecycle.end_reason: "reaped_stale"` and
`end_evidence` recording the explicit trigger, duplicate flag, previous native
ID hash, and preserved counterpart anchor hash. Its duplicate native binding is
replaced with a non-provider `retired-<digest>` tombstone (with hashes only for
the previous binding and replacement) so the current session keeps its exact
binding and the duplicate clears from resolver, index, and both doctors. A
private mode-0600 line is appended to
`$RIG_DIR/memory/session-reap-audit.jsonl` with `mode: "explicit_anchor"`,
hashed anchors/native IDs, and no native ID, prompt, transcript, or raw anchor
text.

Verify recovery:

```text
bin/rig session resolve --agent codex --native-session-id "$CODEX_THREAD_ID" --json
bin/rig session doctor --json
bin/rig doctor --json
```

Resolution is exact for the preserved current record, `session doctor` passes,
and `codex_session_runtime` reports an active Rig session binding. If the
current anchor was named by mistake, the command refuses or leaves the
preview empty; retry with the stale anchor from the fresh doctor output. To
reverse the retirement, restore the record from backup or archive before
restarting the thread; the tombstone itself is not a resumable native ID.

Regression coverage for the duplicate fixture, deterministic resolution and
candidate ordering, gated repair, age-based reap refusal, targeted retirement,
audit privacy, and post-recovery doctor checks lives in
`tests/test_session_diagnostics.bats`.

## Acceptance summary

- Installer and manifest parity cover the helper, global skill, project
  command, generated Codex skill, and generated OpenCode project command/skill;
  there is no OpenCode global delivery tier.
- `tests/test_session_retention.bats` covers status state transitions, config
  preservation/backup/atomic/refusal paths, token-bound preview/apply, stale
  tokens, schema-driven Codex archived/paginated listing, UUID/`--force` delete
  refusal, OpenCode PATCH routes and paginated >100/child graph enumeration,
  multi-entry partial-failure reporting, active/current/`--keep-last`
  protection, cascade accounting, preview-to-apply and pre-delete provider-state
  revalidation (new descendants, active state, parentage, and unrelated-session
  exclusion), provider failures, decoy transcript/SQLite
  non-interference, and installer/skill/command parity using isolated fixtures
  with strict fake provider CLIs.

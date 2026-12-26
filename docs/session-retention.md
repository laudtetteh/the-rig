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

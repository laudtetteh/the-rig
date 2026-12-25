# Command: /rig-session-retention

Inspect provider session-retention capabilities, preview and apply Claude
user-level cleanup settings, and archive, restore, or explicitly delete Codex
and OpenCode sessions through provider-native CLI/API surfaces. This command
routes every read and mutation to the canonical helper; it never reads or
modifies provider transcript files or SQLite databases.

## Resolve the CLI

Resolve `REPO="$(git rev-parse --show-toplevel)"` when inside a project. Use the
first executable of:

- `"$REPO/bin/rig-session-retention"`
- `"${CLAUDE_CONFIG_DIR:-$HOME/.claude}/bin/rig-session-retention"`
- `"${CODEX_HOME:-$HOME/.agents}/bin/rig-session-retention"`

The helper is a standalone Python CLI copied byte-equal into those roots. If no
copy exists, report that the install is stale and stop; do not reimplement its
logic or edit provider state by hand.

## Provider coverage and limits

| Provider | Supported | Limits |
|---|---|---|
| Claude Code | `status --json`; `config` for explicit user-level `cleanupPeriodDays` and `desktopSessionCleanupPeriodDays` | No native archive/restore; cleanup sweeps after session start; `claude purge` is whole-project and is not used |
| Codex | `status --json`; schema-checked `codex app-server` `thread/list` (`archived` filter + `nextCursor` pagination); archive/restore/delete through `codex archive` / `unarchive` / `delete --force <uuid>` | No documented age-based retention policy; `history.persistence` and `history.max_bytes` target `history.jsonl`, not session retention; delete requires a UUID and refuses non-UUID ids before mutation |
| OpenCode | `status --json`; paginated `opencode api GET /api/session` + `/api/session/active` covering archived and child sessions; archive/restore through `PATCH /api/session/<id>` with `{"archived":true\|false}`; delete through `opencode session delete` | No documented retention config key; Rig does not own or write `opencode.json(c)`; delete cascades child sessions; OpenCode project-tier delivery only, with no Rig global tier |

Keep each provider's limits explicit instead of collapsing them into one capability claim. Claude is configuration
only; Codex and OpenCode expose native archive/restore/delete without a
documented retention-policy setting. See the repository's OpenCode parity acceptance matrix.

## Routes

| Invocation | Helper call |
|---|---|
| `/rig-session-retention` | `rig-session-retention status --json` |
| `/rig-session-retention config --cleanup-period-days N [--desktop-cleanup-period-days M]` | `rig-session-retention config --provider claude --cleanup-period-days N [--desktop-cleanup-period-days M] --json` |
| `/rig-session-retention plan --provider codex\|opencode [--action archive\|restore\|delete] [--older-than DAYS] [--keep-last N] [--session ID]...` | `rig-session-retention plan --provider ... --json` |
| `/rig-session-retention archive --provider codex\|opencode --older-than DAYS [--keep-last N]` | `rig-session-retention archive --provider ... --older-than DAYS [--keep-last N] --json` |
| `/rig-session-retention restore --provider codex\|opencode --session ID` | `rig-session-retention restore --provider ... --session ID --json` |
| `/rig-session-retention delete --provider codex\|opencode --older-than DAYS [--keep-last N]` | `rig-session-retention delete --provider ... --older-than DAYS [--keep-last N] --json` |

`prune` is an alias for `archive`; neither ever implies delete. `restore`
requires at least one `--session` or `--older-than`. Every session filter is
refused if a selected session ID is not present in the provider's own listing.

## Preview and confirm

Every mutating route is two calls: the preview form above, then the same call
with `--confirm <token>` appended. Preview is the default; it writes nothing,
sets `dry_run: true` and `no_write: true`, and prints a `confirmation_token`
bound to the provider, action, filters, exact selected and cascaded sessions,
their timestamps, and for Claude the current settings bytes. Changing the
provider state, settings file, filters, or selected sessions invalidates the
token and refuses with `confirmation_mismatch`.

Show the preview's selected sessions, `cascaded` rows, `cascade_count`,
`protected` rows, and `confirmation_token`. Wait for the user to approve that
exact token before appending `--confirm`. Never auto-confirm, never reuse a
token from an earlier run, and never use a delete token for archive or restore
(or the reverse). A refused token applies zero provider mutations.

Delete is never the default and requires the explicit `delete` subcommand.
Active/current sessions and `--keep-last N` are protected; child sessions
removed by OpenCode's cascading `session delete` (and Codex parent/child
threads) are listed before confirmation, and a protected descendant blocks
deleting its ancestor. Provider mutations are not transactional across multiple
sessions: on a provider failure the CLI stops immediately, attempts no further
sessions, and reports completed operations in `executed`; token/filter refusals
apply zero mutations.

## Claude config safety

`config` writes only explicit user-level keys in
`${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json`. It preserves unknown keys,
backs up the existing bytes before writing, uses an atomic rename, and refuses
symlinks, malformed JSON, files over 1 MiB, non-integers, values below 1, and
an existing target key that is not a positive integer. It never writes project
settings, Codex `config.toml`, or `opencode.json(c)`.

## Render and limits

Pass `--json` output through unchanged. Report `ok`, `error`, every selected
and protected session with its reason, `cascade_count`, `refusal_reasons`, and
exit codes: 0 success, 2 usage, 3 refused/confirmation mismatch, 4 provider
failure/unavailable (including missing required Codex app-server schema fields,
which fail closed), 5 config or backup I/O. On a refusal or partial provider
failure, report the reason, `executed`, and stop. Never read provider transcript
files or SQLite databases, and keep per-provider limits explicit (see the repository's OpenCode parity acceptance matrix).

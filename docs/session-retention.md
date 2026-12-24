# Session retention (`/rig-session-retention`)

The Rig ships a deterministic helper, `rig-session-retention`, plus a global
skill and a project command for inspecting provider session-retention
capabilities, configuring Claude Code's explicit user-level cleanup policy, and
archiving, restoring, or explicitly deleting older Codex and OpenCode sessions
through provider-native CLI/API surfaces. Direct transcript ownership and
pruning remain out of scope: the helper never reads, moves, or modifies provider
transcript files or SQLite databases (#1165).

## Provider coverage and limits

Session retention is asymmetric across providers; the helper states these limits
rather than claiming parity.

| Provider | Delivery | Supported | Limits |
|---|---|---|---|
| Claude Code | Global skill + project command/parity | `status --json`; preview/confirmed `config` for user-level `cleanupPeriodDays` and `desktopSessionCleanupPeriodDays` | Age-based deletion via `cleanupPeriodDays` (default 30, minimum 1, sweep runs after a session starts); `desktopSessionCleanupPeriodDays` separately controls Desktop/Cowork transcripts. No native archive/restore. `claude purge` deletes whole-project state and is not age-targeted, so the helper never uses it. |
| Codex | Global skill + project command/parity | Native list through `codex app-server` thread APIs; archive, restore (`unarchive`), and delete through `codex archive` / `codex unarchive` / `codex delete` | No documented age-based session-retention policy. `history.persistence` / `history.max_bytes` target `history.jsonl`, not a general session-retention policy, and the helper never writes `config.toml`. |
| OpenCode | OpenCode project-tier command/skill only; no Rig global tier | Native list through `opencode session list --format json`; archive/restore through the native API; delete through `opencode session delete` | No documented retention config key; Rig does not own or write `opencode.json(c)`. OpenCode project-tier delivery only; there is no Rig global OpenCode skill root. |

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
applies zero mutations. Delete is never implied by archive or prune and requires
the explicit `delete` subcommand.

`restore` selects archived sessions only and requires `--session` or
`--older-than`. `--keep-last N` protects the newest N listed sessions, and the
current provider session (`CODEX_THREAD_ID` or `OPENCODE_SESSION_ID`) and any
listed session marked active are always protected. Child sessions removed by a
provider delete cascade are listed in `cascaded` and counted in
`cascade_count`; a protected descendant blocks deleting its ancestor. Delete
executes deepest children first and lists every operation.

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

Codex listing speaks JSON-RPC to `codex app-server --listen stdio://`
(`initialize` + `thread/list`); Codex mutations call the native `codex archive`,
`codex unarchive`, and `codex delete` commands. OpenCode listing calls
`opencode session list --format json`; archive and restore call the native API
(`opencode api POST /session/<id>/archive` and `/unarchive`), and delete calls
`opencode session delete <id>`. No provider transcript path or SQLite database
is opened.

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
  tokens, archive/restore/delete, active/current/`--keep-last` protection,
  cascade accounting, provider failures, decoy transcript/SQLite
  non-interference, and installer/skill/command parity using isolated fixtures
  with fake provider CLIs.

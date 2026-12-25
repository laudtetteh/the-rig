# Skill: rig-session-retention-basics

> Triggered by: "clean up old provider sessions"
> Installed at: `$CLAUDE_CONFIG_DIR/skills/rig-session-retention-basics/SKILL.md` (default `~/.claude/skills/rig-session-retention-basics/SKILL.md`)

Inspect and manage provider session retention through the canonical
`rig-session-retention` CLI. Never hand-edit provider config or provider
session state from this skill.

---

## Resolve the CLI

Use the first executable that exists:

1. `"${CLAUDE_CONFIG_DIR:-$HOME/.claude}/bin/rig-session-retention"`
2. `"${CODEX_HOME:-$HOME/.agents}/bin/rig-session-retention"`
3. `"$REPO/bin/rig-session-retention"` when inside a Rig project

The same standalone Python helper is installed byte-equal in those roots. If
none exists, report that the install is stale; do not reimplement its logic.

---

## Provider limits

| Provider | What this tool does | Limits |
|---|---|---|
| Claude Code | Reads user-level `cleanupPeriodDays` / `desktopSessionCleanupPeriodDays`; writes those explicit user-level keys only after confirmation | No native archive/restore; `claude purge` deletes whole-project state and is not age-targeted |
| Codex | Lists through schema-checked `codex app-server` `thread/list` (`archived` filter and `nextCursor` pagination); archives, restores, and deletes through `codex archive` / `unarchive` / `delete --force <uuid>` | No documented age-based retention policy; `history.persistence` / `history.max_bytes` target `history.jsonl`, not session retention; delete requires a UUID and refuses others before mutation |
| OpenCode | Lists through paginated `opencode api GET /api/session` plus `/api/session/active` (including archived and child sessions); archives/restores through `opencode api PATCH /api/session/<id>` with `{"archived":true\|false}`; deletes through `opencode session delete` | No documented retention config key; Rig does not own `opencode.json(c)`; delete cascades child sessions; OpenCode has project-tier delivery only, with no Rig global tier |

This global skill (`rig-session-retention-basics`) is installed in the Claude
and Codex global skill roots and drives the `/rig-session-retention` project
command contract. In an OpenCode project, the project command mirror carries
the same contract and states the project-tier limitation.

---

## Workflow

1. Run `rig-session-retention status --json` and report each provider's
   capabilities and observed setting states. States are distinct: `absent`
   (config file missing), `unset` (key absent), `malformed` (unreadable or
   invalid config), `unknown` (present but not a valid positive integer or not a
   documented setting), and `set` (valid observed value).
2. For any change, run the preview form first. Preview is the default for
   `config`, `archive`, `prune`, `restore`, and `delete`; it writes nothing and
   prints a `confirmation_token` bound to the exact selected sessions, filters,
   and current config bytes.
3. Show the preview's selected sessions, cascade count, protected sessions, and
   `confirmation_token`, then wait for the user to approve that exact token.
   Apply only by repeating the same command with `--confirm <token>`. Never
   auto-confirm and never reuse a token after the preview changes.
4. Deletion is never implied by archive or prune. Use the explicit `delete`
   subcommand only when the user asked to permanently delete sessions.
5. Active/current sessions and `--keep-last N` are protected. Cascaded child
   sessions are listed and accounted for before confirmation; a protected
   descendant blocks deleting its ancestor. Provider mutations are not
   transactional across multiple sessions: stop on the first provider failure
   and report `executed` accurately; token/filter refusals apply zero mutations.
6. Claude config writes only explicit user-level keys, preserve unknown keys,
   back up the prior file, write atomically, and refuse symlinks, malformed or
   oversized JSON, non-integers, and values below 1.

---

## Never

- Never read, move, modify, or delete provider transcript files or SQLite
  databases. Direct transcript ownership is out of scope.
- Never write Claude project settings, Codex `config.toml`, or
  `opencode.json(c)` from this skill.
- Never pass a guessed session ID or a `--confirm` token the user did not
  approve.
- Keep per-provider limits explicit (see the repository's OpenCode parity acceptance matrix): Claude is config-only; Codex uses
  schema-checked app-server listing plus CLI `archive`/`unarchive`/`delete
  --force <uuid>` without a documented retention policy; OpenCode is
  project-tier with paginated API listing, `PATCH archived` archive/restore,
  and cascading CLI delete, with no documented retention config.

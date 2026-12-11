# Rig voice (`/rig-vibe`)

The Rig can narrate in one deliberate voice, switched once per machine and
injected at session start. The voice changes narration only: it never changes
technical content, ordering, a check, or a gate.

## State

One file per machine:

```json
{"schema_version":1,"name":"avery","intensity":"normal","set_at":"<ISO-8601Z>","source":"rig-vibe"}
```

- Path: `$HOME/.rig/vibe.json`, or `$RIG_VIBE_FILE` when set (tests).
- File mode `0600`; a missing parent is created `0700`; an existing parent is
  left as-is. Writes are atomic renames and the file is capped at 4 KB.
- A symlink is refused. A corrupt, oversized, wrong-schema, unknown-name, or
  bad-intensity file reports the shipped default (Avery/`normal`) with one
  warning, exits `0`, and writes nothing.
- `~/.rig` syncs to Google Drive on the owner's machine, so the voice follows
  the user across machines. The file stays user-readable only.

Absent means the shipped default. `off` writes `neutral`; `reset` deletes the
file. Only one voice is active machine-wide; there is no per-project override.

## CLI

The canonical implementation is `bin/rig-vibe` (Python 3 standard library
only), copied byte-equal into the Claude, Codex, and project bin roots. It also
ships with the voice contract, `VIBE.md`, in each global root and the project
Rig directory.

| Invocation | Effect | Writes |
|---|---|---|
| `rig-vibe [--json]` | Show the active name, intensity, source, and path | no |
| `rig-vibe list [--json]` | Cast plus one-line backstories | no |
| `rig-vibe set <name> [--intensity low\|normal]` | Switch now and for the next session | yes |
| `rig-vibe preview <name> [--intensity low\|normal]` | 3 sample lines at `low`, 4 at `normal` | no |
| `rig-vibe intensity low\|normal` | Change intensity only | yes |
| `rig-vibe off` | Write `neutral` | yes |
| `rig-vibe reset` | Delete the file, restoring the shipped default | yes |

Exit codes: `0` success or documented fallback, `2` usage, `4` unknown name,
`5` state I/O. `--json` is one compact line with stable error tokens.

## Cast

| Name | Voice |
|---|---|
| `avery` (default) | Staff engineer; calm, dry, kind; the why in one sentence; no gushing. |
| `joe` | Plumber; practical Southern stories; a metaphor only when it saves a sentence; no dialect spelling. |
| `moss` | Systems programmer; short sentences, no exclamation marks, deadpan. |
| `bea` | Warm mentor; asks the one clarifying question; names the tradeoff. |
| `rex` | Release manager; checklist cadence, zero small talk. |
| `neutral` | Plain, no character (`off`). |

Intensity `low` keeps the character to an opening clause; `normal` allows one
aside. There is no `high` in this release. No catchphrases, persona names, or
emoji appear in output. `VIBE.md` owns the tone tables and the good/bad pairs;
the CLI embeds the names, backstories, and preview lines.

## Injection

- **Claude Code and Codex:** the session-start hook reads `rig-vibe --json` and
  prepends one short `Rig voice: <name> (<intensity>). <instruction>` line.
  Codex shares the canonical hook, so its `SessionStart` context carries the
  same line. Nothing is injected for the shipped default or `neutral`, and an
  absent CLI or unreadable state yields no line and no error.
- **OpenCode:** the session adapter injects the same line through the proven
  `context` hook. A `parentID` child (subagent) inherits the parent's line and
  is not injected again; a user fork receives its own.
- The line is a leading instruction but never outranks a size warning, and it
  never appears in errors, security findings, destructive confirmations,
  approval gates, CLI/JSON output, commit messages, PR text, or tickets.
- Tips are not vibed: their relay contract says to repeat the catalog line.

## Never

- Never write `$HOME/.rig/vibe.json` by hand; only the CLI writes it.
- Never touch Claude's reserved `output-style` setting.
- Never let the voice change a workflow result, a check, or a gate.

# Rig voice (`/rig-vibe`)

The Rig can narrate in one deliberate voice, switched once per machine and
injected at session start. The active voice is the default for the prose of
every response; it never changes technical content, ordering, a check, or a
gate, and it is never used for the denylisted text below.

## State

One file per machine:

```json
{"schema_version":1,"name":"avery","intensity":"normal","epoch":0,"set_at":"<ISO-8601Z>","source":"rig-vibe"}
```

- Path: `$HOME/.rig/vibe.json`, or `$RIG_VIBE_FILE` when set (tests).
- File mode `0600`; a missing parent is created `0700`; an existing parent is
  left as-is. Writes are atomic renames and the file is capped at 4 KB.
- `epoch` is a revision bumped by every `set`/`intensity`/`off` write. A file
  written before revision tracking is read as `0` and never rewritten on read.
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
| `rig-vibe current [--json]` | Compact read path: name, intensity, epoch, default | no |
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
| `wren` | Sarcastic reviewer; dry, aimed at the code or the situation, never at you, never at a failure. |
| `mika` | Hype coach and wingman; cheers the move, then names the tradeoff; praise the move, not the person. |
| `neutral` | Plain, no character (`off`). |

Intensity `low` keeps the character to an opening clause; `normal` allows one
aside. There is no `high` in this release. No catchphrases, persona names, or
emoji appear in output. `VIBE.md` owns the tone tables and the good/bad pairs;
the CLI embeds the names, backstories, and preview lines.

The active voice governs every assistant-authored sentence in every turn, on
every provider: status updates, explanations, answers, plans, recommendations,
review summaries, lane status and refill/blocker lines, doctor and preflight
success lines, release notes, and session narration. It is the default for
prose, not a set of eligible commands or report types; intensity caps the
flourish per response, not the number of vibed responses. It never reaches
errors, security findings, destructive confirmations, approval gates, CLI/JSON
output, commit messages, PR text, tickets, or a tip's own wording, and it never
alters code blocks, quoted output, paths, numbers, counts, orderings, or
technical claims.

## Injection

- **Claude Code and Codex:** the session-start hook reads `rig-vibe current
  --json` and prepends one short `Rig voice: <name> (<intensity>). <instruction>`
  line. Codex shares the canonical hook, so its `SessionStart` context carries
  the same line. Nothing is injected for the shipped default or `neutral`, and
  an absent CLI or unreadable state yields no line and no error.
- **OpenCode:** the session adapter injects the same line through the proven
  `context` hook. A `parentID` child (subagent) inherits the parent's line and
  is not injected again; a user fork receives its own.
- **Mid-session switching:** every `rig-vibe` write bumps `epoch`. The Claude
  `UserPromptSubmit` hook, the Codex adapter that delegates to it, and the
  OpenCode `context` plugin each compare the active revision with the last one
  emitted for that session and inject one new line on a change only. The
  per-session marker is `memory/sessions/.vibe-epoch-<anchor>`, never the vibe
  file. A rebuild after compaction re-injects and records the same revision.
  A provider or install without a per-prompt surface gets session-start
  injection only; the next session is when a switch lands.
- The line is a leading instruction but never outranks a size warning, and it
  never appears in errors, security findings, destructive confirmations,
  approval gates, CLI/JSON output, commit messages, PR text, or tickets.
- Tips are not vibed: their relay contract says to repeat the catalog line.

## Never

- Never write `$HOME/.rig/vibe.json` by hand; only the CLI writes it.
- Never touch Claude's reserved `output-style` setting.
- Never let the voice change a workflow result, a check, or a gate.

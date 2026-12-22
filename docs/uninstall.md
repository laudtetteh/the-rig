# Uninstall

`rig uninstall` plans and applies a clean removal of The Rig from a project or
a machine. By default it is a **read-only planner**: it prints exactly what
would be removed, restored, preserved, or refused, and writes nothing. Passing
`--confirm <plan_sha256>` executes that exact plan, quarantine-first, after
re-running the planner and comparing the hash
([#1075](https://github.com/laudtetteh/the-rig/issues/1075)).

```bash
rig uninstall                                   # project layer, dry run
rig uninstall --keep-data                       # keep Rig runtime state
rig uninstall --json                            # machine-readable plan
rig uninstall --layer global:claude             # one explicit global layer
rig uninstall --layer all                       # project + both global layers
rig uninstall --confirm <plan_sha256>           # apply the exact dry-run plan
```

`--dry-run` is accepted for symmetry and is the default. Any other argument is
a usage error (exit `64`), so a script written against a different contract
fails closed instead of silently doing nothing.

## Flags

| Flag | Meaning |
|---|---|
| `--dry-run` | Explicit form of the default. Nothing is written. |
| `--confirm <plan_sha256>` | Apply the exact plan whose hash the fresh dry run printed. The planner runs again; a hash mismatch, stale plan, or state change refuses with exit `3` and changes nothing. Requires one layer (not `--layer all`) and cannot be combined with `--dry-run`. |
| `--keep-data` | Preserve Rig runtime state (see below). Scoped to the layer. |
| `--json` | The planner's document under `plan`, plus the `{ok, command, layer}` envelope. On `--confirm`, adds `executed` and `quarantine`. |
| `--layer project` | The project layer. This is the default. |
| `--layer global:claude` | The Claude global layer (`$CLAUDE_CONFIG_DIR`, default `~/.claude`). |
| `--layer global:codex` | The Codex global layer, resolved exactly as the installer does (`~/.agents` for the manifest root, `$HOME` as the path base when `CODEX_HOME` is unset). |
| `--layer all` | Project plus both global layers, each planned separately. |

A project uninstall never includes a global layer. Global layers are shared
across every Rig project on the machine, so they are only ever selected
explicitly. `--layer all` is an explicit request, not an implicit one.

Exit codes: `0` the plan is clean (or the confirmed execution succeeded), `3`
at least one path was refused or the confirmation hash/state did not match,
`64` bad arguments, `69` the planner or a layer's state is unavailable, `70` a
plan could not be read or the confirmed execution failed.

## Confirmed actuator (quarantine-first)

`rig uninstall --confirm <plan_sha256>` is the destructive step. It never
deletes without quarantining:

1. Re-run the planner from the recorded baseline, manifest, and current tree.
   The freshly computed `plan_sha256` must equal the supplied hash exactly. A
   refused plan is never executed.
2. Preflight every `delete` and `restore` row against the current tree with
   `lstat` and recorded hashes. Anything changed since the plan, any symlinked
   ancestor, or a missing/mismatched baseline blob refuses the whole run with
   exit `3` before any path is moved.
3. Move every `delete` path (unchanged Rig files, Rig-created directories,
   created merged configs, and removable AGENTS blocks) into a quarantine
   stash. Nothing is unlinked. For a `restore` row, move the current file into
   quarantine first and then write the recorded `before` bytes from the
   baseline blob (mode preserved), or remove the exact recorded ignore line.
   For an edited merged config whose baseline proves which keys the installer
   added, the planner produces `restore` / `merged-config-unmerge`: current
   bytes are quarantined, then the Rig-added keys or elements (derived from
   the recorded `before -> after` blobs) are removed structurally from JSON or
   with a line-preserving TOML edit that does not reformat the file. Every
   user key and every user-added sibling is preserved. If the config is not
   safely parseable, the baseline lacks the after blob, or a Rig-added value
   was itself edited, the row stays `keep` / `user-edited-config` and the file
   is left untouched. Paths the planner marks `keep`, `refuse` (including every
   symlink row), and unbaselined or user-edited paths that cannot be safely
   unmerged are left in place; a plan with any refusal is never executed.
4. Remove emptied Rig-created directories bottom-up after the file moves.
   A directory is a candidate only when the baseline recorded it (or an
   ancestor) `before: absent` / `after: dir`, and every current child is
   already planned for deletion. Directories containing any user file, kept
   runtime state, or unknown entry stay `keep` / `shared-directory`; the
   project root, anchor roots, and `.git` (with everything under it) are never
   removed. Emptied directories themselves hold no bytes, so they are removed
   with `rmdir` only after their contents have been moved into quarantine and
   the directory is verified empty; restoring the quarantined children
   recreates the parents. A directory that was already empty at plan time is
   moved into the quarantine stash as before.

The quarantine stash uses the same layout as upgrade retention:
`<base>/.rig-backup/.quarantine/<stamp>/uninstall/<row path>`, with a
`manifest.json` readable by `rig upgrade quarantine list`. `<base>` is the
project root for a repo-tracked project, the external Rig directory for
external/stealth tracking (`rig_dir`), and `$HOME` (or the relocated root's
parent) for a global layer. The manifest also records the origin `bases` the
uninstall moved paths from (project root plus external Rig directory, or the
global base), so `rig upgrade quarantine restore <stamp>` finds every recorded
path by default; tampered bases that do not match the recorded origins or a
regular non-symlinked directory are refused.

A global layer's stash lives under `$HOME/.rig-backup/.quarantine/<stamp>` (or
the relocated root's guard base), which is not the project base. The confirmed
output therefore prints `rig upgrade quarantine list --include-global` and
`rig upgrade quarantine restore <stamp> --include-global` (equivalently
`--base <base>`) for a global layer; the default project-only commands would
not find the stash and exit `69`.

`--json` reports each action that actually ran and where its bytes went:

```json
{
  "ok": true,
  "command": "uninstall",
  "dry_run": false,
  "confirm": "<plan_sha256>",
  "executed": [
    {"path": ".claude/commands/rig-execute.md", "action": "delete",
     "reason": "rig-owned-unchanged", "quarantined": "<stamp dir>/uninstall/.claude/commands/rig-execute.md"},
    {"path": ".claude/settings.json", "action": "restore",
     "reason": "merged-config-restore", "restored": true,
     "quarantined": "<stamp dir>/uninstall/.claude/settings.json"}
  ],
  "quarantine": {"base": "<base>", "stamp": "<stamp>", "dir": "<stamp dir>", "manifest": "<stamp dir>/manifest.json"}
}
```

A confirmed run with no `delete`/`restore` rows is a successful no-op with an
empty `executed` list and `quarantine: null`.

## Where the evidence comes from

Every row is classified from two recorded facts plus the current tree, never
from a guess:

- **the install manifest** (`.rig-manifest.json`) — what The Rig wrote, and
  whether it owns the path (`owner: rig`) or the path is user prose
  (`owner: user`);
- **the pre-install baseline** (`install-baseline.json`) — what existed before
  the first write, in two phases: `before` (captured before the first mutation)
  and `after` (what the install actually left).

The baseline lives outside any tree the uninstall would delete:
`<rig_dir>/memory/install-baseline.json` for a project layer and
`~/.rig/install-baselines/global-claude.json` /
`global-codex.json` for the global layers. With `external` or `stealth`
tracking, `<rig_dir>` is the external Rig tree that `.rigpath` names, and the
planner reads the baseline from there.

Rows and their meanings:

| Action | When |
|---|---|
| `delete` | Rig installed the path and its bytes still match what was installed. |
| `restore` | The path existed before the install. The recorded pre-install bytes are what `--confirm` puts back (`restore-baseline`, `merged-config-restore`); an edited merged config with a proven key delta is surgically unmerged (`merged-config-unmerge`). |
| `keep` | User-owned prose, a shared directory, an already-edited file that cannot be safely unmerged (`user-edited-config`), a path the installer manages but never baselined, or `--keep-data`. Always reported. |
| `refuse` | The whole layer has no baseline (or an incomplete one), a symlink, a case collision, or a path outside both anchors. A refusal is the only thing that makes the plan exit `3`. |
| `ignore` | Already absent, or not a Rig path. |

A missing baseline is a refusal with an inventory, not a fallback: no row in
that layer can be trusted. A single path with no baseline record is different —
it is **kept** and reported as `unbaselined`, because a dry run deletes nothing
and an unprovable path must never be destroyed or block the rest of the plan.
The same applies to a path whose current bytes no longer match the manifest: an
edited file is `keep`, not `delete`.

## The `--keep-data` decision

`--keep-data` distinguishes Rig runtime state from user prose. The shipped
planner already encodes this in `DEFAULT_RUNTIME_PREFIXES`
(`installer/uninstall-plan.py`); this section documents that decision rather
than adding a second opinion.

**Data — kept by `--keep-data`, and removed without it only when the baseline
and manifest prove The Rig created it and it is unmodified.** The shipped
planner covers these runtime locations written by the installer, CLI, hooks,
and commands, all at the Rig root (inside `.rig/` for repo/exclude tracking,
inside the external tree for external/stealth tracking):

- `.rig/memory/sessions/` — session records and their index
- `.rig/memory/tips/` — tip delivery state
- `.rig/memory/agent-artifacts.jsonl` — captured agent artifacts
- `.rig/memory/.rig-watch/` — persistent watcher registry, status, and change logs (`bin/rig` `rig doctor`/`wrap` registry check)
- `.rig/memory/session-decisions/` — per-session decision ledger (`rig session decision`)
- `.rig/memory/snapshot-backups/` — snapshot backups written by `rig memory write-snapshot`
- `.rig/memory/workflow-lock-archive/` — stale workflow-lock archives from `rig memory workflow-lock`
- `.rig/memory/artifacts-trash/` — quarantined user content (scratch moved there by `/rig-session-end` artifact cleanup after user confirmation); kept under `--keep-data` as quarantined content, not prose
- `.rig/memory/captures/` — durable command-output capture logs (`bin/rig-capture`)
- `.rig/memory/.snapshot-draft-*.md`, `.rig/memory/.snapshot-shared-draft-*.md` — snapshot drafts written by `/rig-session-end` and `/rig-post-merge`
- `.rig/memory/.snapshot-*.tmp` — atomic snapshot-write temp files (`bin/rig-snapshot.py`)
- `.rig/memory/.snapshot-write.lock`, `.rig/memory/.snapshot-write-in-progress` — snapshot write lock and sentinel (`bin/rig-snapshot.py`)
- `.rig/memory/.memory-workflow-gate.lock`, `.rig/memory/.memory-workflow-in-progress` — memory workflow lock and sentinel (`bin/rig-snapshot.py`)
- `.rig/memory/opencode-observations.jsonl` — OpenCode event observer log consumed by `rig session reconcile`
- `.rig/memory/opencode-lifecycle.jsonl` (and rotated `.jsonl.1`) — OpenCode lifecycle/compaction observer log
- `.rig/memory/verification-evidence.json`, `.rig/memory/verification-evidence.md` — `/rig-verify` evidence output
- `.rig/upgrade-reports/` — upgrade reports (`install.sh` `upgrade_report_dir()`)
- `.rig/upgrade-conflicts/` — per-run conflict reports (`install.sh` `upgrade_conflict_root()`)
- `.rig/backups/` — external backup transactions and `doctor fix` backups
- `.rig/preflight-snapshots/` — pre-flight snapshots (external/stealth tracking)
- `.rig-backup/` — pre-upgrade and pre-flight backup state (repo/exclude tracking)
- `.rig/.rig-backup/` — the same transaction layout when it sits under the Rig directory

Hook and process markers/locks not listed above (for example `.wrap-needed`,
`.post-merge-pending`, the legacy `.rig-commit-ok`, `.session-obligations.lock`,
and `.compact-checkpoint-*.md`) are not yet in the runtime prefix list.

**Always preserved, with or without `--keep-data`, because it is user-owned
prose rather than Rig data:**

- `CLAUDE.md`, `PROJECT_BRIEF.md`, `AGENTS.md` (only the Rig-managed marker
  block is ever touched, and only when the whole file still matches what the
  install wrote);
- `rules/`, `.rig/rules/` except the generated `protected-paths.txt`;
- `memory/*.md` — `PROGRESS.md`, `CONTEXT_SNAPSHOT.md`, `DECISIONS.md`,
  `ERRORS.md`, `PROJECT_CONVENTIONS.md`, `RIG_GAPS.md`;
- task cards under `.rig/tasks/`;
- feature docs under `docs/features/`.

This is why `--keep-data` is not "keep my notes": the notes survive either way.
It selects whether Rig-generated session, upgrade, and backup state is removed
with the install or left behind.

Global-layer data under `~/.rig/projects/<project>/` and
`~/.rig/upgrade-reports/` sits outside every global layer's tree, so this
planner never sees it and never plans its deletion. `--keep-data` already
preserves project `upgrade-reports/` on uninstall; machine-level reports at
`~/.rig/upgrade-reports/` are instead read and retired through
`rig upgrade reports list --global` and `rig upgrade reports prune --global`
(quarantine-first, under `~/.rig-backup/.quarantine/`). A future actuator needs
its own explicit decision for that machine-level data; it is not implied by
`--layer global:claude` or `global:codex`.

## Baseline coverage for `.rig/VIBE.md` and `.rigpath`

The project baseline's declared touch set includes the voice contract at the
Rig directory root (`VIBE.md`, folded to `.rig/VIBE.md` for repo/exclude
tracking and recorded in the `rig_paths` bucket for external/stealth tracking),
even though it is copied from `templates/global/rig/VIBE.md` after the project
templates walk. The installer also records `.rigpath` in the install manifest
with `owner: rig` and `source: project-tooling` alongside its baseline
`before`/`after` descriptors (and the pre-install blob when a pointer already
existed).

Uninstall therefore plans `.rig/VIBE.md` and `.rigpath` from recorded
evidence: `delete` / `rig-owned-unchanged` when the baseline recorded the path
absent before the first install and the current bytes still match the
manifest, or `restore` / `restore-baseline` when a pre-existing `.rigpath` (or
`VIBE.md`) still matches what the install left. A `.rigpath` edited after
install stays `keep` / `user-modified`, an unrecorded or baseline-only path is
never destroyed, and a pointer whose destination conflicted during install is
not manifested and is kept as `unrestorable`.

No baseline or planner gap from the S1/S2 residual list remains open: any
future installed path must be added to the declared touch set or written to
the manifest at install time, or it will stay `keep` / `unbaselined`.

## Verifying a plan

The plan is deterministic: equal inputs produce byte-identical JSON, including
`plan_sha256`, so a re-run is a stable check that nothing changed between two
observations of the tree. `tests/test_uninstall_cli.bats` builds real installer
fixtures and asserts:

- the `external` fixture reads its baseline from the external Rig tree, a
  second run is byte-identical, a dry run writes nothing (including inside
  `.git`), and a missing baseline refuses with an inventory;
- the `stealth` fixture plans against its external Rig root, keeps its
  unbaselined `.git/hooks/` scripts as `keep/unbaselined`, and exits `0`;
- the external and stealth fixtures record `.rig/VIBE.md` in the baseline and
  `.rigpath` in the manifest (`owner: rig`), so both are planned
  `delete`/`rig-owned-unchanged` while an edited `.rigpath` stays
  `keep`/`user-modified`; a pre-existing `.rigpath` is restored from its
  recorded before-bytes in the planner unit tests;
- the pre-existing-settings fixture records the original `.claude/settings.json`
  bytes in the baseline, plans `restore`/`merged-config-restore` (never
  `delete`) while untouched, and switches to `restore`/`merged-config-unmerge`
  after a user edit (surgical JSON/TOML unmerge keeps user keys and
  indentation; an unsafe edit stays `keep`/`user-edited-config`);
- emptied Rig-created directories are removed bottom-up after their quarantined
  children move, while directories holding user files and pre-existing
  directories are kept;
- the customized fixture keeps a user-edited Rig-owned command as
  `keep`/`user-modified` while still planning unchanged Rig files for deletion;
- a clean install exits `0`, `--keep-data` selects only Rig runtime state, and
  a global layer is never implied by a project plan.

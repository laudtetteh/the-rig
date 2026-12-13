# Uninstall

`rig uninstall` plans how to remove The Rig from a project or a machine. This
version is a **read-only planner**: it prints exactly what would be removed,
restored, preserved, or refused, and writes nothing. The destructive actuator
is a later slice of [#1075](https://github.com/laudtetteh/the-rig/issues/1075);
nothing in this document authorises a deletion.

```bash
rig uninstall                                   # project layer, dry run
rig uninstall --keep-data                       # keep Rig runtime state
rig uninstall --json                            # machine-readable plan
rig uninstall --layer global:claude             # one explicit global layer
rig uninstall --layer all                       # project + both global layers
```

`--dry-run` is accepted for symmetry and is the only mode that exists. Any
other argument is a usage error (exit `64`), so a script written against the
future actuator fails closed instead of silently doing nothing.

## Flags

| Flag | Meaning |
|---|---|
| `--dry-run` | Explicit form of the default. Nothing is written either way. |
| `--keep-data` | Preserve Rig runtime state (see below). Scoped to the layer. |
| `--json` | The planner's document under `plan`, plus the `{ok, command, layer}` envelope. |
| `--layer project` | The project layer. This is the default. |
| `--layer global:claude` | The Claude global layer (`$CLAUDE_CONFIG_DIR`, default `~/.claude`). |
| `--layer global:codex` | The Codex global layer, resolved exactly as the installer does (`~/.agents` for the manifest root, `$HOME` as the path base when `CODEX_HOME` is unset). |
| `--layer all` | Project plus both global layers, each planned separately. |

A project uninstall never includes a global layer. Global layers are shared
across every Rig project on the machine, so they are only ever selected
explicitly. `--layer all` is an explicit request, not an implicit one.

Exit codes: `0` the plan is clean, `3` at least one path was refused, `64` bad
arguments, `69` the planner or a layer's state is unavailable, `70` a plan could
not be read.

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
| `restore` | The path existed before the install. The recorded pre-install bytes are what a future actuator would put back. |
| `keep` | User-owned prose, a shared directory, an already-edited file, or `--keep-data`. Always reported. |
| `refuse` | No recorded baseline for the path, a symlink, a case collision, or a path outside both anchors. Nothing is planned for it. |
| `ignore` | Already absent, or not a Rig path. |

A missing baseline is a refusal with an inventory, not a fallback. A path with
no baseline record is reported as **left in place** — the planner never deletes
or restores from an assumption. The same applies to a path whose current bytes
no longer match the manifest: an edited file is `keep`, not `delete`.

## The `--keep-data` decision

`--keep-data` distinguishes Rig runtime state from user prose. The shipped
planner already encodes this in `DEFAULT_RUNTIME_PREFIXES`
(`installer/uninstall-plan.py`); this section documents that decision rather
than adding a second opinion.

**Data — kept by `--keep-data`, and removed without it only when the baseline
and manifest prove The Rig created it and it is unmodified:**

- `.rig/memory/sessions/` — session records and their index
- `.rig/memory/tips/` — tip delivery state
- `.rig/memory/agent-artifacts.jsonl` — captured agent artifacts
- `.rig/memory/upgrade-reports/` — upgrade reports
- `.rig/memory/upgrade-conflicts/` — conflict reports
- `.rig/.rig-backup/`, `.rig-backup/` — pre-upgrade backup transactions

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
planner never sees it and never plans its deletion. A future actuator needs its
own explicit decision for that machine-level data; it is not implied by
`--layer global:claude` or `global:codex`.

## What remains open

This slice ships the user-facing verb over the shipped planner. Still open on
[#1075](https://github.com/laudtetteh/the-rig/issues/1075):

- the destructive actuator with quarantine and an explicit `--confirm <plan_sha256>`;
- the fixture matrix beyond the external-tracking case added with this verb
  (stealth, a project with a pre-existing `.claude/settings.json`, and a
  customized project);
- surgical JSON/TOML unmerge for an edited merged config (currently `keep`);
- removing an emptied Rig directory, `.rigpath`, and the bottom-up delete order;
- the `.rig/VIBE.md` touch set: a project install copies the voice contract from
  `templates/global/rig/VIBE.md` after the project baseline's declared touch set
  is derived, so the planner correctly refuses it as unbaselined. The fix
  belongs in the baseline capture, not here.

## Verifying a plan

The plan is deterministic: equal inputs produce byte-identical JSON, including
`plan_sha256`, so a re-run is a stable check that nothing changed between two
observations of the tree. `tests/test_uninstall_cli.bats` runs a real
`external`-tracking install and asserts the plan reads the baseline from the
external Rig tree, that a second run is byte-identical, that no write happens,
and that a missing baseline refuses with an inventory.

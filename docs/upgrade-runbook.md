# Upgrade runbook

> **Document class:** repository docs — tracked, shipped, and reviewed against
> the release commit.
>
> **Provider scope:** Claude Code and Codex at both layers; OpenCode at the
> project tier only. The Rig installs no OpenCode global layer, and OpenCode
> global selection is rejected. This is per-provider capability, not a uniform
> surface — see [`opencode-parity-acceptance-matrix.md`](opencode-parity-acceptance-matrix.md).
>
> **Basis:** `VERSION` 1.38.0. The #963 baseline-render change is merged
> (PR #971). Section 7 documents it as current behaviour: each path's manifest
> entry records the render values it was installed with, a retired path's
> baseline is retried with the legacy rendering, and a refusal names the
> placeholder whose value the manifest does not record.

This is the operator view of an upgrade: what each mode does, where its
evidence lives, how to read a conflict, how to undo or recover, and what the
exit codes mean. The full agent-driven output contract remains in
`$RIG_DIR/processes/UPGRADE_WORKFLOW.md`; the installed `/rig-self-upgrade` command
orchestrates the same installer.

---

## 1. Before you upgrade

1. Refresh the installer checkout you intend to run, and read its `VERSION`:

   ```bash
   git -C ~/tools/the-rig pull --ff-only origin main
   cat ~/tools/the-rig/VERSION
   ```

   Release tags must be reachable for customized-file convergence. In a
   shallow clone, run `git -C ~/tools/the-rig fetch --tags` first. Without
   them, only the checked-out template can serve as a merge base and older
   files refuse with a base-resolution reason — that is not a content
   conflict.

2. Confirm the tracking mode. An existing `.rigpath`, or an existing in-repo
   `.rig/` that is either committed or git-excluded, is detected automatically.
   Pass `--tracking` only when detection would be ambiguous.

3. Remember what the bare command does. Running `install.sh` with no flags
   shows the intent menu, whose default is **2) New project** (`merge`), not
   Upgrade. Choose **3) Upgrade** or pass `--strategy upgrade` explicitly.

4. Know which layer you are changing. The installer's layer flags are
   `--project-only` and `--global-only`; `--scope` is a `/rig-self-upgrade` wrapper,
   not an installer flag. Omit both layer flags for the combined flow. Passing
   `--strategy`, `--target`, `--project-only`, or `--global-only` makes
   confirmation prompts take their documented defaults, but the intent menu
   still appears when `--strategy` is omitted, and `--strategy interactive`
   still prompts per file.

5. Old targets need no helper bootstrap. The refreshed `/rig-self-upgrade`
   snippets work back to v1.27.1: when `bin/rig-path.py` (v1.30.0) is absent
   they resolve `.rigpath` with the same one-line rules and refuse symlinked,
   non-regular, control-character, and traversal paths; when
   `bin/rig base-remote` (v1.35.0) is absent or exits 64 they parse
   `git-remote:` from `CLAUDE.md` with the same single-value grammar, default
   to `origin`, and fail closed on malformed or duplicate settings. A stale
   project-installed command still needs the global-first bootstrap so the
   refreshed installer-source command is the one that runs.

---

## 2. Strategies and modes

### 2.1 Install strategies

`--strategy` selects file handling. It is orthogonal to `--target` and
`--tracking`.

| Strategy | What it does | Typical use | Default? |
|---|---|---|---|
| `merge` | Smart-merges `.claude/settings.json`; skips every other existing file | First install, new project, drop-in | Yes — intent-menu default (choice 2) |
| `upgrade` | Updates Rig-owned files, preserves user-owned files, converges customized Rig-owned files, journaled | Upgrading an existing install | No — intent-menu choice 3 |
| `overwrite` | Replaces all Rig-owned files after backing up the originals | Repair / reset | No — intent-menu choice 4 |
| `interactive` | Asks per file | Custom path | No |
| `skip` | Keeps every existing file; installs only missing ones | Custom path | No (menu default inside Custom is 2, `skip`) |
| `agent-plan` | Read-only classification; emits one JSON document; zero writes, backups, journals, snapshots, or reports | Preview before an agent applies | No |
| `agent-upgrade` | Applies the same safe and convergeable actions as `upgrade`, emits one JSON document, exits `3` when review is still needed | Agent- or script-driven upgrade | No |

A plain `--strategy upgrade` converges too. Convergence is a property of the
upgrade path, not of agent mode: agent mode changes the *output contract*
(JSON, exit `3`), not the merge rules. Customized Rig-owned files in the
Claude and Codex global layers converge from their `templates/global`
history and generated global skill sources; user-owned files (`CLAUDE.md`,
`AGENTS.md`, memory, rules, and other `owner=user` entries) are never
3-way-merged in either layer.

`/rig-self-upgrade` defaults to `--mode=agent` (`agent-upgrade`) and falls back to
it in non-interactive contexts. `--mode=classic` selects the per-file
`--strategy upgrade` flow.

### 2.2 Conflict modes

`--conflicts` controls how a hunk that both sides changed is resolved. It is
accepted by `upgrade`, `agent-plan`, and `agent-upgrade`.

| Mode | Behavior on a conflicting hunk | Default? |
|---|---|---|
| `ours` | Keep your side of that block; apply every non-conflicting upstream hunk | Yes |
| `markers` | Write diff3 markers in place so you can resolve them | No |
| `ask` | Prompt once per block with base/yours/incoming; falls back to `ours` without a terminal, and says so | No |

An invalid value exits `2` rather than silently coercing. Structured documents
(JSON, TOML, frontmatter) merge per key: `markers` has no established meaning
there, so it is treated as `ours` with a note in the conflict report.

### 2.3 Agent modes

| Invocation | Writes? | Emits | Exit |
|---|---|---|---|
| `--strategy agent-plan` | No | One JSON plan | `0` success, `3` refused, anything else fatal |
| `--strategy agent-upgrade` | Yes, safe and convergeable actions | One JSON result plus `report_path` / `rollback_id` when a report was written | `0` success, `3` refused, anything else fatal |

For a combined-layer run, `agent-upgrade` prefers the project `report_path`
when the project layer wrote a report and falls back to the global report at
`$HOME/.rig/upgrade-reports/<rollback_id>.json` (with that report's
`rollback_id`) whenever the project layer wrote no report (for example only
the global layer mutated, or a fresh project with no prior manifest). On a
`--global-only` run it reports the global report and its `rollback_id` whenever
one was written. Both fields are absent only when no report was written (for
example `agent-plan`, a converged no-op run, or a first global install).

The two report layers have distinct schemas and rollback commands:

- A **project report** under `$RIG_DIR/upgrade-reports/` carries top-level
  `target`, `tracking`, `metadata`, and `changes[]`. Roll back with
  `bin/rig upgrade rollback --id <rollback_id> --dry-run`, then
  `bin/rig upgrade rollback --id <rollback_id> --confirm <rollback_id>`.
- A **global report** under `$HOME/.rig/upgrade-reports/` carries top-level
  `"layer": "global"`, `origin_project`, `provider_selection`,
  `roots.claude`/`roots.codex`, `coverage`, and `changes[]`. Roll back with
  `bin/rig upgrade rollback --global --id <rollback_id> --dry-run`, then
  `bin/rig upgrade rollback --global --id <rollback_id> --confirm <rollback_id>`.
  Only the latest global report is eligible.

`agent-plan` writes no upgrade report and takes no preflight snapshot. It is
provably read-only.

### 2.4 Tracking modes

| `--tracking` | Where `$RIG_DIR` lives | Git visibility |
|---|---|---|
| `repo` | `<project>/.rig` | Committed with the project |
| `local` | `<project>/.rig` | Excluded through `.git/info/exclude` or the project `.gitignore` |
| `external` | The path in `.rigpath` (requires `--rig-dir`) | Outside the repo; only `.rigpath` is special |
| `stealth` | `~/.rig/projects/<project>` by default | Zero Rig traces in git; stealth hooks live in `.git/hooks/` |

Stealth is the default for a fresh non-interactive install with no recorded
tracking mode (and the tracking menu's default is 4). Existing installs are
auto-detected instead, so an upgrade keeps the mode it was installed with.
`--tracking external` requires `--rig-dir`.

The tracking mode decides which of the paths in section 3 apply. It also
decides what is committable after an upgrade: stealth has nothing to commit,
external and local commit project files but never `$RIG_DIR`, and repo commits
the project files plus `$RIG_DIR` bookkeeping.

---

## 3. Where reports and backups live

`$RIG_DIR` below means the project's Rig directory for `repo` / `local`
tracking, or the external directory named by `.rigpath` for `external` /
`stealth`.

| Artifact | Path | Written when |
|---|---|---|
| Project upgrade report | `$RIG_DIR/upgrade-reports/YYYYMMDD_HHMMSS_PID.json` | Any completed `upgrade` or `agent-upgrade` run in which the project layer wrote a report; never by `agent-plan` or a first project install with no prior manifest |
| Global upgrade report | `$HOME/.rig/upgrade-reports/YYYYMMDD_HHMMSS_PID.json` | Any completed `upgrade` or `agent-upgrade` run in which the global layer wrote a report (a mutation, migration, or direct write); never by `agent-plan` or a first global install with no prior manifest |
| Report metadata | `$RIG_DIR/upgrade-reports/YYYYMMDD_HHMMSS_PID.metadata/` (project) or `$HOME/.rig/upgrade-reports/YYYYMMDD_HHMMSS_PID.metadata/` (global) | Beside the report. Project metadata holds the pre-run project manifest pair, `.rig-manifest.after.json`, and `$RIG_DIR/VERSION`. Global metadata contains `claude/` and `codex/` subdirectories for both providers, each holding whichever pre-run manifest files exist (`.rig-global-manifest`, `.rig-global-manifest.json`) and their post-run `.after` copies; both roots are snapshotted regardless of selection, so a previously installed unselected provider keeps its pair (an uninstalled provider's directory is empty), and there is no `VERSION` file |
| Conflict reports | `$RIG_DIR/upgrade-conflicts/YYYYMMDD_HHMMSS_PID/` | One directory per run; one bounded JSON file per affected artifact |
| Backup transaction | `<base>/.rig-backup/.in-progress/` while running, renamed to a timestamped directory after the layer commits | `upgrade` / `agent-upgrade` writes |
| Layer decision | `$HOME/.rig-backup/.layer-in-progress/` for global writes or `<project>/.rig-backup/.layer-in-progress/` for project writes, removed after recovery or finalization | Coordinates all bases in one layer |
| Preflight snapshot | `<project>/.rig-backup/preflight-snapshots/<timestamp>_<pid>/` for `repo` / `local`, or `$EXTERNAL_RIG_DIR/preflight-snapshots/` | Once per real `upgrade` / `agent-upgrade` run, before the first project write |
| Non-upgrade backups | `<base>/.rig-backup/<timestamp>/`, or `$EXTERNAL_RIG_DIR/backups/<timestamp>/` | `merge`, `overwrite`, `interactive` |

`<base>` is the project root for project files and the external Rig directory
for `$RIG_DIR/…` files. For the Claude global layer it is `$HOME` when the
Claude root lives under `$HOME` (otherwise that root's parent); the Codex layer
uses its Rig artifact root (`$CODEX_HOME` when set, `$HOME` otherwise). A
default install therefore leaves global backups under `$HOME/.rig-backup/`,
and a relocated `CODEX_HOME` leaves them under `$CODEX_HOME/.rig-backup/`.

The report is a rollback contract, not a log:

- It is written `0600`; the metadata directory is `0700`.
- It records paths and metadata only — never file contents.
- Per changed path it records the operation (`created`, `modified`, `deleted`),
  storage root, relative path, before/after hash, mode and type, and either a
  backup path or `absent_before`.
- It also records `rollback_id`, version before/after, backup root, preflight
  snapshot, and the pre-run metadata snapshot.
- A run that changed nothing writes no report, because there is nothing to roll
  back to.
- `changes[]` is the complete rollback set, not only manifest-tracked
  artifacts. It also records direct writes and the `.rig-new` sidecars written
  through a report-reporting path (for example `.claude/CLAUDE.md.rig-new` from
  the global brain split, recorded either by the direct-writer report helper or
  by the `0001` migration's report row), which stay out of the manifest.
  Sidecars written outside any report recorder, such as the bare-`cp`
  contextual-tips catalog sidecar (`.rig/contextual-tips.sh.rig-new`), are not
  in `changes[]`. In the agent result,
  `artifacts[]` and `summary` count manifest-classified artifacts only, so a
  recorded sidecar appears in the report's `changes[]` without a matching
  `summary` or `artifacts[]` row. The global report's
  `roots.<provider>.artifact_count` counts every `changes[]` entry for that
  root, including recorded sidecars. Reconcile totals by comparing `changes[]`
  (all filesystem mutations the report tracks) with the mutating `summary`
  counters plus these report-only entries.

Reports and conflict reports are ignored inside repo-tracked installs through
`$RIG_DIR/.gitignore` (`/upgrade-reports/`, `/upgrade-conflicts/`). In `repo`
and `local` mode, the project-root `.rig-backup/` is ignored through
`/.rig-backup/` in `.git/info/exclude`; `$RIG_DIR/.gitignore` also ignores its
own backup directory. `stealth` excludes `.rig-backup/` automatically.

Reports, conflict reports, and finalized backups are retained without deleting
anything by default. `rig upgrade reports prune` keeps 10 reports per
directory, `rig upgrade conflicts prune` keeps 10 conflict-run directories, and
`rig upgrade backups prune` keeps 5, each acting only when the eligible count
exceeds the keep value and the entry is older than 14 days, as a dry run unless
`--confirm` is given. `rig upgrade reports list [--global]` is the read-only
report index a rollback consults. `rig upgrade reports prune --global` applies
the same policy to `$HOME/.rig/upgrade-reports/` and quarantines into
`$HOME/.rig-backup/.quarantine/<stamp>/`. A confirmed prune moves entries into
`<base>/.rig-backup/.quarantine/<stamp>/` with a manifest recording each entry
and its content hash; `rig upgrade quarantine list|restore` rounds it out, and
`purge --stamp <stamp>` is the only deletion path. In-progress journals,
layer-in-progress records (and reports or conflict runs they name), the newest
report or conflict run, and rollback-referenced directories are never pruned.
The preflight snapshot keeps the five most recent. `rig upgrade conflicts
prune` additionally rejects `--global`, `--base`, and `--include-global`
because conflicts live only under the project Rig directory.

`bin/rig doctor --json` reports `upgrade_state_size` as an advisory when
`upgrade-reports/`, `upgrade-conflicts/`, or `.rig-backup/` exceeds 10 MiB
(10,485,760 bytes); it never fails the installation, and its fix hint points at
the matching dry-run prune command.

### Global-layer report

A global upgrade writes its own report at
`$HOME/.rig/upgrade-reports/YYYYMMDD_HHMMSS_PID.json` with a `0700` metadata
directory beside it, after the deferred run stamp and under the global writer
lock. It names both provider roots (Claude and Codex) with before/after manifest
and metadata digests, `selected`, and `changed`. A first global install writes
no report. `rig upgrade reports list --global [--json]` exposes the report
index (id, rollback_id, path, metadata directory, layer, status, change count,
and backup paths) that the global rollback command reads (#721). Only the
latest global report is eligible, and rollback requires every recorded
artifact and manifest pair to still match the report's poststate. It is a
separate rollback contract from project reports: a project report never
contains global paths, and a global report is never accepted without
`--global`. `rig upgrade reports prune --global` applies the same
keep-10 / older-than-14d quarantine-first policy as project reports, keeps the
newest report and any report named by a layer transaction record, and moves
eligible reports with their metadata into
`$HOME/.rig-backup/.quarantine/<stamp>/`; restore with `rig upgrade quarantine
restore STAMP --base "$HOME"` (or `--include-global` for default roots).
Backups referenced by a retained report stay exempt from `backups prune`.
OpenCode has no global layer, so it never appears here.

---

## 4. Reading a conflict report

Start with the summary the installer printed. A classic upgrade lists
`Converged with conflicts: <path>` with the number of kept blocks and the
conflict-report path. An agent upgrade places the same artifact in
`conflicts[]` and adds `conflict_reports[]` plus `conflict_report_dir`; a
partial result also sets `partial_convergence: true`.

Each report file is JSON with these fields:

| Field | Meaning |
|---|---|
| `path` | The artifact's project-relative path |
| `kind` | `text-partial`, `structured-partial`, `rename-carried-partial`, or `refused` |
| `mode` / `fallback` | The effective conflict mode, and any substitution the format forced (`markers` → `ours` on structured files, for example) |
| `reason` | The merge helper's explanation. It carries the specific resolver cause when no base resolved; otherwise it is the generic no-base sentence. |
| `no_base` / `base_source` | Whether a trusted base was found, and which lifecycle produced it |
| `conflict_count` | The true number of conflicting hunks or keys |
| `conflicts[]` | Up to 50 entries with `path`, `lines`, `resolution`, and bounded `base` / `current` / `incoming` snippets (400 characters each) |
| `truncated` | `true` when more than 50 conflicts existed and `conflicts[]` was bounded |

`merged_output` is reserved by the payload schema but no current call site
populates it; use `conflicts[].lines` and the file on disk.

`refused` means nothing was merged for that artifact: there was no provable
base, the helper was unavailable, or a structured document could not be
parsed. The file is untouched, and the report plus the printed reason is the
diagnosis.

Read `kind` and `reason` before editing anything. A `refused` report is a
resolution problem; a `text-partial` report is a review problem, and the file
has already been written with that resolution.

---

## 5. Resolving `ours` and `markers`

### 5.1 After `ours` (the default)

The merge already happened. Every non-conflicting upstream hunk landed, and
each colliding hunk kept your side. Your next step is review, not repair:

1. Read the report's `conflicts[]` entries for the kept blocks.
2. Decide whether the incoming side of any block should replace yours.
3. Edit the file directly if it should.
4. Re-run the upgrade. A resolved file stays `customized` — its manifest
   baseline is the Rig template, not your merged bytes — and converges again
   without re-reporting the same block once your side matches the incoming
   template.

The merge baseline is deliberately the template the new version would install,
not the merged result, so a later upgrade can still tell your customization
from an upstream change. Do not expect a partial merge to be recorded as
"converged clean"; `converged-partial` keeps review required.

### 5.2 After `markers`

The file contains diff3 markers. They are written at column 1; the shape is:

```
  <<<<<<< yours
  ...your side of the block...
  ||||||| base
  ...the historical base...
  =======
  ...the incoming Rig block...
  >>>>>>> incoming
```

(the example is indented for readability; real markers start at the beginning
of the line)

1. Find every marker:

   ```bash
   grep -n '^<<<<<<<\|^|||||||\|^=======$\|^>>>>>>>' <path>
   ```

2. Resolve each block by editing the file: keep one side, combine both, or
   write new text. Delete the marker lines and the base section.
3. Confirm no markers remain, then re-run the upgrade. Do not hand-edit the
   manifest to declare the file resolved — the manifest records what Rig would
   install, and a forged baseline makes the next three-way merge wrong.

`markers` is not usable on JSON/TOML/frontmatter documents; the installer
records the fallback in the report and resolves those per key instead.

### 5.3 After a structured partial merge

JSON, TOML, and frontmatter artifacts merge per key. In the conflict report, a
structured conflict is an entry in `conflicts[]` whose `path` is the key path
(for example `settings.timeout`). In the agent JSON, those key paths appear in
the `conflicts[].details[]` array; the merge helper's raw `conflict_keys` array
is not part of the conflict-report file. Under `ours` the conflicting key kept
your value and every other upstream key applied. Review the named keys, edit
them if needed, and re-run. A structured document is refused whole only when it
cannot be parsed or no trusted base exists — never merely because one key
conflicted.

### 5.4 When no partial merge was possible

`refused` / `skipped-customized` for a Rig-owned artifact means the file is
untouched and the old baseline is still unresolved. A manual edit alone does
not clear that: the next upgrade sees the same customized bytes against the
same unprovable baseline and refuses again. Rebaseline it through the
installer, then keep your edit:

1. Save your version of the file.
2. Rebaseline with one of:
   - accept the incoming template at an interactive classic prompt
     (`o` overwrite on the raw installer; `/rig-self-upgrade --mode=classic`
     presents `[a]ccept template`);
   - remove the file and re-run the upgrade, so the installer recreates it and
     records a fresh baseline;
   - use `--strategy overwrite` (Repair) for a broader reset — it backs up the
     originals first.
3. Re-apply your customization from the saved copy and review the diff.
4. Re-run the upgrade to confirm it converges.

Agent mode will not prompt. It exits `3` and names the path with repair
guidance; re-running unchanged against the same unresolved file refuses again
by design.

---

## 6. Recovery, rollback, and exit codes

### 6.1 An interrupted upgrade: the journal and `--recover`

Use recovery when a run died partway — killed, full disk, permission error.
Each transaction base keeps its journal and backups in
`<base>/.rig-backup/.in-progress/`. A new upgrade also keeps one layer decision
at `<layer-root>/.rig-backup/.layer-in-progress/`: `$HOME` for the global layer
and the project root for the project layer. It names every transaction base
used by that layer.

The next ordinary upgrade recovers before writing. If the layer decision is
still open, it restores all recorded backups, removes created files, and says
**rolled back**. If the decision was committed, it verifies every recorded
poststate, finishes moving the backup directories, and says **completed
forward**. It then continues the requested upgrade. `--recover` makes the
same decision and stops without applying a new version. An older per-base
journal without a layer decision remains rollback-only.

The commit record captures each journaled destination's final type, SHA-256,
and mode after all layer writes finish. An exclusive legacy owner claim also
captures its inode identity. A crash before that record always rolls back;
forward completion is allowed only when the recorded poststates still match.
The journal reaches destination writes through these paths:

| Writer | Pre-write recovery record |
|---|---|
| Template copies and generated files | `copy_file`, `_copy_global_file_upgrade`, and `_upgrade_write` record creation or backup before copy. |
| Settings, hooks, pointer blocks, placeholder rewrites, target state, and `.rig/.gitignore` repairs | `guard_destination_before_write` records creation or backup before the direct write. |
| Flat manifests, JSON sidecars, carry markers, stale-row repair, and the final global version stamp | `journal_manifest_mutation` records the manifest member before its write. The late global stamp uses a fresh global decision while holding the global writer lock. |
| Exclusive legacy owner claim | A `claimed` entry records the prepared inode before `ln`; rollback removes only that inode and preserves a different winner. |

Commit-time capture replaces per-write applied records because no forward
decision is made while a writer is active. Unjournaled diagnostics such as
upgrade reports are not destination files and cannot make an incomplete
layer eligible for forward completion.

An unsafe path, missing backup, or committed poststate mismatch stops recovery
with exit `2` and preserves the decision and journals for inspection. Resolve
the reported conflict before retrying.

Run `--recover` to process an interrupted layer without applying a new version:

```bash
# Project layer. Tracking is auto-detected from .rigpath / the existing .rig/.
./install.sh --project-only --target /path/to/project --recover

# Global layer only (no project selector needed).
./install.sh --global-only --recover
```

It exits `0` after a safe decision, including when there is nothing to recover.

If a legacy `.in-progress` exists **without** a readable `.journal`, there is
nothing to replay. The ordinary upgrade refuses with:

```
Unsafe upgrade transaction: <base>/.rig-backup/.in-progress
```

and exits `1`. `--recover` does not replay a journal-less directory. In the
legacy case, with no layer record, it exits `0` and leaves the directory in
place whether it is empty or not. With an open layer record, an empty directory
is removed and a non-empty one is refused with exit `2` and
`pending transaction lacks a journal and is not empty`. Inspect the directory,
preserve anything you need, and move it aside before re-running. Do not delete
it blindly when a journal is present.

#### Global writer lock

Global recovery and global-layer writes use a per-root writer lock so two
projects cannot interleave changes to the same user-level files. The installer
locks the HOME state root and the guard bases covering Claude or Codex global
roots in a fixed order. It releases those locks before project-layer work,
then briefly reacquires them for the final global version stamp. A read-only
`agent-plan` does not acquire a lock.

If another installer holds a lock, the waiting run names its project, PID,
and start time. The default wait is 10 seconds **per lock**; set
`RIG_GLOBAL_LOCK_TIMEOUT_SEC` to an integer from 1 through 60 to change it.
An expired wait exits `2` before entering the contested global phase. The lock
files are private regular files under `/tmp`, keyed by the canonical global
roots. Do not remove one while an installer is running.

The operating-system lock is released when the holding installer exits, even
after a crash. A later run detects owner metadata left by a dead process or
reused PID, prints the evidence, reclaims the lock, and continues. Ordinary
release clears that metadata. A symlinked, non-private, or replaced lock file
is refused with exit `2`; inspect the named path before retrying.

### 6.2 A completed upgrade: rollback

Use rollback when the upgrade finished and you have decided against it.

```bash
bin/rig upgrade rollback --last --dry-run
bin/rig upgrade rollback --id <rollback-id> --dry-run
bin/rig upgrade rollback --id <rollback-id> --confirm <rollback-id>
bin/rig upgrade rollback --last --dry-run --json

# Global-layer rollback, from any installed project whose configured global
# roots match the report's recorded roots exactly.
bin/rig upgrade rollback --global --last --dry-run
bin/rig upgrade rollback --global --id <rollback-id> --confirm <rollback-id>
bin/rig upgrade rollback --global --last --dry-run --json
```

Without `--global`, rollback restores only the paths recorded in that one
project report — never the whole preflight snapshot, which would also revert
unrelated later work. It verifies each path still matches the recorded
after-state, and refuses:

- any path edited since the upgrade;
- a destination that is now a symlink, a directory, or the wrong type;
- a path that would escape its storage root or cross a symlinked parent;
- a change whose backup is missing or no longer matches the recorded pre-state.

It restores the manifest pair and `$RIG_DIR/VERSION` only when every path
succeeded. A partial restore that reverted bookkeeping while some file stayed
at its post-upgrade content would make every later upgrade misclassify files.

`--global` is a separate contract for the report `install.sh` writes under
`$HOME/.rig/upgrade-reports/`:

- Only the **latest** global report is eligible; an older report is refused
  even when later reports touched disjoint paths. The selected report's
  recorded artifact poststates and both manifest pairs must match the current
  global tree exactly.
- Any installed project may invoke `--global --confirm` when the configured
  Claude and Codex global roots (including `CLAUDE_CONFIG_DIR`, `CODEX_HOME`,
  and the Codex instruction root) match the report's recorded roots exactly.
  The originating project is recorded for audit, not authorization. A moved
  or remapped root refuses before touching anything.
- Rollback acquires the same per-root global writer lock described in §6.1
  for the whole validate/restore transaction, refuses while an interrupted
  layer transaction owns the roots, and writes through the #926 layer journal.
  A failed or interrupted restore stays recoverable with
  `install.sh --global-only --recover`.
- Restore accepts regular, non-symlinked paths under the recorded global roots
  and backups in the selected report's own `.rig-backup/<rollback-id>` slot
  under the configured storage root. It never accepts a caller-supplied root.
- Deletion is limited to artifacts the selected report records as created
  with explicit `absent_before` proof, the install-time `absence_proof:
  "lstat"` field set only after an actual pre-write inspection, and
  metadata-snapshot manifests showing the path was absent before the upgrade,
  and only while they still match the recorded poststate. Old reports that
  hardcoded `before.type: "absent"` without that proof refuse. A migration
  sidecar that already existed is backed up and reported as a modification
  (rollback restores the user's bytes instead of deleting it). Retired files
  require their original bytes and mode in the backup, and the backup must
  still match. Any missing proof or mismatch refuses the **whole** rollback
  with a specific reason; nothing is partially restored. A rollback outcome
  document `rollback_*.json` is written beside the global reports on
  completion.

Two limits matter:

- Rollback refuses rather than forcing. `3` means the plan was evaluated and
  some paths were declined (or, for `--global`, the whole rollback was
  refused), not that rollback crashed.

### 6.3 Exit codes

`install.sh`:

| Code | Meaning |
|---|---|
| `0` | Success. A classic upgrade can still have left review work; read `RIG_UPGRADE_REVIEW_REQUIRED` (`1` means review is required) and the conflict reports |
| `1` | General fatal error: invalid `--tracking`, missing target, unsafe path, backup that could not be written, malformed project or global target metadata, or an interrupted transaction directory with no journal |
| `2` | Invalid `--global-agent`/`--project-agent` value, OpenCode global selection, invalid `--conflicts`, future target metadata that requires an explicit selector, failed/unsafe recovery, or an unavailable/unsafe global writer lock |
| `3` | `agent-plan` / `agent-upgrade` only: `status: "refused"` — at least one artifact still needs review |

A plain `--strategy upgrade` never exits `3`; it converges, reports, prints
`RIG_UPGRADE_REVIEW_REQUIRED` (`1` when review is required), and exits `0`
unless a fatal error or a failed backup occurred.

`bin/rig upgrade rollback`:

| Code | Meaning |
|---|---|
| `0` | Fully undone (`--confirm`), or the plan printed (`--dry-run`) |
| `3` | Some paths refused; the upgrade is not fully reversed |
| `70` | A restore actually failed |

These codes describe `--confirm`. A `--dry-run` changes nothing and exits `0`
even when the plan lists refused paths. Usage errors exit `64`; "no upgrade
reports found", an older global report, a mismatched global root, and a busy
or unsafe global writer lock exit `69`. For `--global`, any refusal refuses
the entire rollback before moving a path.

---

## 7. When the historical baseline cannot be reproduced

> **Status of #963.** The recorded `render` values, tag-slug recovery, and
> cause-specific refusal described in §7.3 are current behaviour as of PR
> #971. A retired or renamed path whose baseline today's placeholder policy
> cannot reproduce is retried with the legacy unrestricted rendering. Rename
> carry-forward runs once: the successor's manifest baseline stays the rendered
> template, deleting the preserved old path is safe and review-free, and
> editing that old path again triggers a fresh carry.

Guarded convergence needs the file's original content, not only its hash. A
path whose layer ran a versioned migration first checks the `migration_baselines`
record and its content-addressed blob beside the manifest: when the blob's bytes
hash to the recorded value and the manifest baseline, that recorded base is used
directly and the report names `base_source: migrated-baseline`. Otherwise the
content-addressed resolver
proves a base by reproducing the manifest's recorded SHA256 from a template
revision. Rename carry-forward is a deliberate ancestry exception, described
below.

### 7.1 What the resolver proves

For an ordinary customized file, the resolver tries today's project values
(`--base-branch`, project name, and the installer's `installer/upstream-repo.txt`
slug). The content-addressed scan accepts a base only on exact hash equality;
extra value sets can widen what is proven, but they do not weaken the proof.

When the resolver is given the pre-run installed version (rename
carry-forward), it can hold two candidate bases for the same artifact — the
installed-version shape and the recorded-baseline shape — and choose the one
nearer to the current file, recording the choice as `base_source`
(`installed-version`, `recorded-baseline`, `worktree`, or `nearest`).

Rename carry-forward is the deliberate exception. When a customized artifact is
retired at an old path and merged into its new path, `install.sh` passes the
project's pre-run version (`UPGRADE_INSTALLED_VERSION`) into the resolver. That
enables an **ancestry** base: the template at the installed version, walking
back to the nearest release where the old path still exists. It deliberately
ignores the recorded hash, because the per-entry baseline can be several
releases older than the content on disk. The ancestry pick is not a hash proof,
and a partial merge from it is recorded as `rename-carried-partial`.

The old path is not moved or rewritten. Removal is scoped to the artifacts
`install.sh` lists as renamed or retired: there an unchanged copy is removed
automatically. A retired path the unmapped sweep finds is different — an
unchanged copy has nothing to carry, so it is left in place and the stale-entry
audit owns it, flagging the entry once the file is missing or its recorded type
or symlink state no longer matches. A customized copy is never removed: when a
single successor is proven, the carry merges the customization into it, leaves
the old file, and prints `The old file is preserved; delete <old> once <new> is
reviewed.`; with no provable successor it is preserved with a warning instead.
The carry happens once. The manifest records the exact old-file content that was
carried, so a later upgrade over the same content is a no-op: nothing is
merged, the summary reports `Carried forward from renamed paths: 0`, and the
old path is not re-reported. The successor's manifest baseline stays the
rendered template, not the merged bytes, so the next plan still sees your
merged copy as `converged` and a real customization stays detectable. Deleting
the preserved old path after review is safe: nothing overwrites the merged
successor, the recorded carry makes the missing old path expected rather than
stale, and the run stays `stale: 0` with
`RIG_UPGRADE_REVIEW_REQUIRED=0`. Editing the preserved old file again changes
its content hash and triggers a fresh carry of the new content.

### 7.2 What you see when the cause is not recorded

When no base can be proven, the installer preserves the file and reports the
merge helper's generic sentence:

```
Customized file detected: <path>
  ...
  no trusted historical base; ...
```

When the refusal is caused by a placeholder whose rendered value the manifest
does not record, §7.3 names the actual placeholder instead. In agent mode,
`conflicts[].reason` is the fixed classification string `local content differs
from the recorded Rig baseline (customized)`; the cause is exposed in
`conflicts[].details[]`, not in that field.

A `refused` conflict report is written either way. The usual cause is a project
value changed after the baseline was recorded — most often `base-branch:` in
`CLAUDE.md`, or a fork's upstream slug — and a legacy manifest has no record of
the old value.

### 7.3 Recorded render values and the cause-specific refusal

The resolver tries, after the ordinary project values:

- the `render` object recorded on the manifest entry. It holds only the subset
  of `base_branch`, `project_name`, and `upstream_repo` that the path's
  substitution actually applies — a verbatim copy carries none — and only the
  project manifest records it;
- for a legacy entry with no `render` values, each candidate release tag's own
  `installer/upstream-repo.txt` slug, so a fork that retargeted after install
  can still recover the install-time slug;
- for a legacy entry whose template substitutes `[BASE_BRANCH]`, the old
  branch value inferred from unchanged template lines in the installed file,
  plus the historical installer's `main` default. Each rendering must match
  the manifest's recorded SHA256 before it can be used as a merge base;
- for a retired or renamed path, the legacy unrestricted rendering as a second
  attempt after the path's current placeholder policy fails. A path that still
  ships is never widened.

If none match, the manifest recorded no `render` values, and the candidate
templates contain placeholders, the refusal names every placeholder it saw,
not only the one that changed:

```
the recorded baseline for <path> was rendered with an earlier [BASE_BRANCH] value that this manifest does not record
```

`[UPSTREAM_REPO]` is named too when that placeholder is present. In agent mode
the sentence appears in `conflicts[].details[]` as an entry whose `path` is
`historical base` and whose `current` holds the text — not in
`conflicts[].reason`, which stays the fixed classification string.

### 7.4 Recovering when the old value is known

Run the upgrade once with the value the file was installed under, then again
with the current value:

```bash
./install.sh --project-only --target /path/to/project \
  --tracking repo --strategy upgrade --base-branch <old-branch>

./install.sh --project-only --target /path/to/project \
  --tracking repo --strategy upgrade --base-branch <current-branch>
```

The first run reproduces the baseline, converges the file, and records render
values on the new manifest entry. The second run converges to the new value
using that record. `--tracking repo` is an example; use the project's tracking
mode. This is the cleanest repair when the old value is in git history, the
install log, or the release tag you installed from.

For the upstream slug there is no flag: the value comes from the installer
checkout. Fetching the release tags lets the resolver try each tag's own slug;
if you need to render with one specific old slug, run a current checkout whose
`installer/upstream-repo.txt` holds that value.

### 7.5 Recovering when the old value is unrecoverable

The baseline cannot be proven, so an in-place merge is impossible. Rebaseline
through a supported path, then re-apply your edit:

1. Save your version of the file.
2. Rebaseline with one of:
   - accept the incoming template at an interactive classic prompt
     (overwrite/accept);
   - remove the file and re-run the upgrade, so the installer recreates it from
     the template and records a fresh baseline;
   - use `--strategy overwrite` (Repair) for a broader reset; it backs up every
     Rig-owned file it replaces.
3. Re-apply your customization from the saved copy and review the diff.
4. Re-run the upgrade to confirm it converges and does not report the file
   again.

A manual merge without rebaselining leaves the file correct on disk but the
baseline unresolved, so the next upgrade refuses it again.

Do not copy the **raw** template over a substituted file: the raw bytes match
the incoming template hash, so the installer reports `Up to date` and can leave
the stale baseline, and the file now contains the literal placeholder. Copying
the **rendered** incoming template is different — the installer recognizes the
rendered hash and rewrites the manifest entry — but that only works for a
substituted path; when a file has no placeholders, raw and rendered are the same
bytes and the copy shortcut does not repair the baseline.

Do not patch the manifest hash to your customized content. The manifest is the
provenance record that future three-way merges and `doctor` rely on, and a
forged baseline silently changes the meaning of every later upgrade.

If the reason is a shallow clone with no tags, fetch tags and retry before
treating the value as lost. If the reason is an unreachable installer source,
use a full checkout of the version you installed from.

---

## 8. Provider limits during an upgrade

| Provider | Project layer | Global layer | Global upgrade |
|---|---|---|---|
| Claude Code | Commands, hooks, skills, processes, rules, manifest | `$CLAUDE_CONFIG_DIR/CLAUDE.md`, `rig-rules/`, `skills/`, `commands/`, `bin/` (default `~/.claude`) | Refreshed when selected; `/rig-self-upgrade` selects it from the installed manifest |
| Codex | Generated `.agents/skills/`, `.codex/` hook adapter, project instruction wiring | Brain at `${CODEX_HOME:-$HOME/.agents}/rig/global.md`, four mirrored `rig-rules/`, six generated personal skills, one managed pointer block in `${CODEX_HOME:-$HOME/.codex}/AGENTS.md` | Refreshed when selected; `/rig-self-upgrade` selects it from the installed manifest |
| OpenCode | Generated `.opencode/commands/rig-*` and `.opencode/skills/rig-*`, four project adapters | **None** | Never — `--global-agent opencode` or `all` exits `2` |

Consequences for an upgrade:

- **There is no OpenCode global layer to refresh, back up, or roll back.**
  `--global-agent opencode`, `all`, and the mixed OpenCode selections are
  rejected with exit `2`; use the project layer for OpenCode.
- **An OpenCode-only project skips the global phase in `/rig-self-upgrade`'s
  combined flow**, even when the machine has a Claude or Codex global layer
  installed for another project. Its project files still upgrade and still
  appear in reports and rollback. `/rig-self-upgrade --scope=global` overrides that
  skip, and the command refreshes the layers whose global manifests actually
  exist.
- **The raw installer does not infer that skip.** It runs the global layer
  whenever the run selects it (intent 1 or 3, or `--global-only`) and
  `--global-agent` is not `none`; with no selector it uses the recorded
  selection, then a provider on `PATH`, then Claude. Pass `--project-only` for
  a project-only run. `--scope` belongs to `/rig-self-upgrade`; the installer's layer
  flags are `--project-only` and `--global-only`.
- **Codex's brain is a pointer, not inline text.** `AGENTS.override.md` wins,
  so the Rig brain can be shadowed. The installer owns exactly one marked block
  in `AGENTS.md` and refuses a malformed marker layout rather than rewriting
  the user's file. Generated personal skills are not a global instruction
  brain.
- **The global layer is not Claude-only in this tree.** Issue #928 was filed
  before #828 shipped the Codex global instruction layer; that part of the
  original text is stale. What remains true is that OpenCode has no global
  layer and that provider behavior is not uniform.
- **Global rollback is explicit and report-based.** `rig upgrade rollback
  --global` undoes the latest completed global refresh from its report under
  `$HOME/.rig/upgrade-reports/` when the recorded global roots still match and
  every artifact and manifest pair matches the recorded poststate (#721). The
  global backup directories (`$HOME/.rig-backup/` and
  `$CLAUDE_CONFIG_DIR/.rig-backup/`, or the relocated Codex base) remain
  available for manual recovery.

No statement here claims uniform provider behavior. For what each provider
actually delivers and what remains gated, use the
[OpenCode parity acceptance matrix](opencode-parity-acceptance-matrix.md) and
the provider labels in `docs/how-it-works.md`.

---

## 9. #928 safeguards

The runbook, the reproducibility matrix, and quarantine-first retention are
delivered:

- **Reproducibility matrix.** CI covers install version × target version ×
  tracking mode × provider set × customization class (none, non-overlapping,
  overlapping, structural, renamed), asserting that a plan is empty after
  apply, that apply is idempotent, that no report/backup path is stageable, and
  that identical inputs produce an identical tree. One shard per class, so a
  failure names the case. Per the owner decision recorded on 2026-12-15, the
  matrix stays `workflow_dispatch` + nightly and does not run on every pull
  request; it is documented in
  [`upgrade-reproducibility-matrix.md`](upgrade-reproducibility-matrix.md).
- **Retention and pruning.** Quarantine-first retention covers
  `$RIG_DIR/upgrade-reports/`, `$RIG_DIR/upgrade-conflicts/`, global reports
  under `$HOME/.rig/upgrade-reports/`, and `.rig-backup/`: keep the last N plus
  anything a rollback id or layer transaction record references, with a
  dry-run and confirmation, never silently. `.rig-backup/.in-progress` and
  `.rig-backup/.layer-in-progress` are exempt — recovery depends on both — and
  the newest report or conflict run is kept. `bin/rig doctor` reports the
  `upgrade_state_size` advisory for an oversized `upgrade-reports/`,
  `upgrade-conflicts/`, or `.rig-backup/` (> 10 MiB each) with a fix hint naming
  the matching prune verb.

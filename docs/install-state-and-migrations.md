# Install state and upgrade migrations

> Coexistence: the installer is provider-neutral. This page describes installer
> internals that apply to every provider; provider roots are named explicitly
> below. OpenCode is a project-tier target only.

Two upgrade features shipped for issues #924 and #925: a per-layer install state
record and an ordered migration runner. They are related but not yet a complete
upgrade path.

**Current status.** `install.sh` writes the state record after a successful run
and, on an upgrade, applies the versioned migration chain for the global
layers and the project layer before each layer's copy loop. Steps are
layer-scoped: the only shipped step migrates the global brain and declares
`LAYER = "global"`, so a project layer with no project-layer step yet runs the
chain as a true no-op. For every path a step migrated, the installer also
records that baseline's bytes in the manifest metadata sidecar, the merge
engine uses the recorded baseline first (reporting `base_source:
migrated-baseline`), and unmapped rename successor proof consumes the same
verified record when the old path's baseline has one. Under external/stealth
project tracking, a project-layer
step that rewrites a `.rig/` file outside the project root is mapped onto its
manifest key `.rig/<rel>` with the external Rig directory as the report and
backup base, so those writes get the same baseline and journal treatment as
target-root paths. Historical-base resolution (`resolve_historical_base()` in
`install.sh` and `installer/resolve-historical-base.py`) remains the fallback
for paths the chain does not cover yet; because no project-layer step ships
yet, customized-file merges generally still depend on the resolver. The
authority decision for #924 A2 remains open.

---

## The per-layer state record

### Where it lives

One `.rig-state.json` file describes exactly one layer:

| Layer | Path |
|---|---|
| Project | `$RIG_DIR/.rig-state.json` |
| Global, Claude Code | `$CLAUDE_CONFIG_ROOT/.rig-state.json` |
| Global, Codex | `$CODEX_GLOBAL_ROOT/.rig-state.json` |

`$RIG_DIR` is the directory that also holds `install-targets.json`: `<target>/.rig`
for `repo` and local (`exclude`) tracking, or the configured external directory
for `external` and `stealth` tracking.

The global paths follow the provider roots the installer already uses:

- `$CLAUDE_CONFIG_ROOT` is `CLAUDE_CONFIG_DIR` when set, otherwise `~/.claude`.
- `$CODEX_GLOBAL_ROOT` is `CODEX_HOME` when set, otherwise `~/.agents`. When
  `CODEX_HOME` is unset, this is the root that holds the Codex brain, mirrored
  rules, generated skills, and global manifest — separate from the instruction
  root at `~/.codex` where the `AGENTS.md` pointer block lives. When
  `CODEX_HOME` is set, it serves as both roots.

A global layer is split by provider because each provider's files, manifest, and
manifest sidecar live under a different root. A global state file therefore
records exactly one provider and has no project tracking mode. The project
record can name one or more providers, including `opencode`; there is no
OpenCode global record because OpenCode is delivered at project scope only.

### Schema v1

Every state file has these eight keys and no others:

| Key | Value |
|---|---|
| `schema_version` | `1` |
| `installer_version` | The Rig `VERSION` that completed the run |
| `layer` | `project` or `global` |
| `tracking` | Project tracking mode (`repo`, `exclude`, `external`, `stealth`; `exclude` is the local-gitignore mode), or `null` for a global layer |
| `providers` | Sorted subset of `claude`, `codex`, `opencode`; a global file has exactly one |
| `placeholders` | Template tokens actually rendered, for example `BASE_BRANCH`; project records only |
| `last_successful_run` | UTC timestamp (`YYYY-MM-DDTHH:MM:SSZ`) of the last run that changed another field |
| `migrations` | Applied migration ids; the installer preserves the recorded list, and a freshly written record starts empty |

`last_successful_run` is not a per-run heartbeat. If a new installer run would
change no field other than that timestamp, the existing value is preserved, so a
no-op upgrade leaves the file byte-identical. When a run changes any other
field, that run's timestamp replaces it.

`migrations` is the application log the migration runner appends to. The
installer preserves an existing list unchanged; a newly created record starts
empty because a fresh layer has no migrations to record yet.

### Write behavior

The writer (`installer/rig-state.py`) serializes one canonical form: sorted
keys, `,`/`:` separators, ASCII escaping, and one trailing newline. A write is
atomic — a same-directory temporary file, `fsync`, then `rename` — and the file
is created with mode `0600`. A write whose canonical bytes match the current
file is skipped, so repeating identical input is a true no-op.

The project record is gitignored by the shipped Rig directory's `.gitignore`
(`/.rig-state.json` and `/.rig-state.json.*`); it describes the local machine's
install rather than project history. A global state file lives under the
provider's global root, not the project checkout.

Records are written only after a run that passed the same success gate as the
manifest `last_run_version` stamp: a refused agent-mode run or a failed backup
does not claim a successful run. `agent-plan` and `--preflight` write nothing.

Failure is closed. An unsupported schema, malformed existing state, a
non-regular destination, a symlinked state file, a layer mismatch, or invalid
arguments writes nothing, exits `2`, and emits one structured JSON error on
stderr. A symlinked layer root is allowed and resolved.

### Relationship to the other install records

The state record carries layer facts only. It does not replace either of the
existing views:

- `install-targets.json` — the project file at `$RIG_DIR/install-targets.json`
  and the global selection at `~/.rig/install-targets.json` — remains the
  combined authority for the layer/provider selection.
- The global manifest (`.rig-global-manifest`) and the project manifest
  (`.rig-manifest`) remain per-file provenance. Each has a JSON companion
  (`.rig-global-manifest.json` for a global layer, `.rig-manifest.json` for a
  project) that carries richer per-artifact metadata.

The three views are not interchangeable today. A2 is expected to nominate a
single authority; until then, no document or consumer should treat the state
record as a replacement for the other two.

---

## The migration runner

`installer/migrations.py` applies ordered, idempotent upgrade steps and records
the result in the state file. `install.sh` calls `apply` once per layer (the
two global layers and the project layer), under its writer lock and before that
layer's copy loop; the read-only `rig upgrade migrations` surface uses `plan`.

### Commands

```bash
python3 installer/migrations.py list
python3 installer/migrations.py plan  --state PATH [--from V] [--to V]
python3 installer/migrations.py apply --state PATH [--from V] [--to V] [--root DIR] [--dry-run]
```

`--json` switches any subcommand to one machine-readable object on stdout.
`--migrations-dir` overrides the step directory, and `--repo-root` supplies the
installer checkout used for `VERSION` and `templates/`. `--to` defaults to the
checkout's `VERSION`; `--from` defaults to the state record's
`installer_version`; `--root` defaults to the state file's directory. `plan`
never writes, and `apply --dry-run` reports the same decisions without writing.

### Step selection

A step is one file in `installer/migrations/` named `NNNN-kebab-id.py` and must
declare:

- `ID` — the applied-migrations id, which must equal the filename stem.
- `INTRODUCED_IN` — the release that introduced the change, as `X.Y.Z`.
- `FLOOR` — optional oldest installed version the step understands.
- `LAYER` — optional `project` or `global`; omitted means the step applies to
  both layers. A layer-scoped step is only offered to a state record declaring
  that layer, so a global-brain step cannot touch a project's own `CLAUDE.md`.
- `precondition(context)` — read-only; returns `apply`, `skip`, or `mismatch`.
- `apply(context)` — performs the step.
- `postcondition(context)` — read-only; returns a bool or a result dict.

The chain is loaded in filename order and refused unless filename order and
`INTRODUCED_IN` order agree. Selection is by target and layer, not by the
installed version: every step whose `INTRODUCED_IN` is at or below `--to` and
whose `LAYER` matches the state record's layer is a candidate, and every
candidate not already listed in the state record's `migrations` list is
evaluated. A gap in the record is therefore healed by running the unrecorded
older steps, not skipped.

`--from` does not filter the selection. It is the installed version used for
each selected step's `FLOOR` check and for the reported range. If an unrecorded
step declares a `FLOOR` newer than `--from`, the runner refuses with
`below-floor` and names the uncovered version range instead of guessing at the
file's shape.

A step's `precondition` decides what happens:

- `apply` — run `apply()`, verify `postcondition()`, then record the id.
- `skip` — record the id without calling `apply()`; the step is already
  satisfied for this layer.
- `mismatch` — stop the chain; the layer is in a shape the step will not touch.

A recorded step is reported `already-applied`; its `apply` and `postcondition`
are not called, and its read-only `precondition` is re-read only so the caller
can report (and repair) the paths it considers current.
The `migrations` list is an application log, not a sorted set: ids are appended
in the order they ran.

### Refusals

Every refusal is one canonical JSON object on stderr with exit `2`, and every
refusal after the first step carries the ids already recorded by this run.
Important codes include:

| Code | Meaning |
|---|---|
| `missing-state` | No state record exists at `--state` |
| `invalid-range` | `--to` is older than `--from` |
| `below-floor` | An unrecorded step's `FLOOR` is newer than `--from`; the message names the step and uncovered range |
| `state-from-newer-installer` | The record lists a migration id this installer does not ship |
| `invalid-state` | The record repeats an id, or cannot be re-read before an append |
| `precondition-mismatch` | A step declares the layer's shape unsupported and stops the chain |
| `postcondition-failed` | A step ran but did not produce its required result; nothing is recorded for it |
| `state-changed` | The re-read record no longer matches this run's loaded view. Changes to any field other than `migrations`, or a rewrite that removes/reorders expected ids, are refused; a concurrent append is merged, deduplicated, and chain-ordered |

The runner reuses `installer/rig-state.py`'s validator, canonical serializer,
and atomic writer. A per-state advisory file lock (keyed by the canonical state
path in the runtime temp directory) covers the whole read-merge-write
transaction, so concurrent runner processes serialize even outside the
installer's shell writer lock. It re-reads the record, refuses `state-changed`
when another writer changed a field other than `migrations`, and merges a
concurrent append to `migrations` (the re-read list is the expected list plus
extra ids) as a unique, order-preserving log: ids already recorded keep their
position, new ids are deduplicated and ordered by the chain's filename order,
and two writers recording the same step collapse to one id. Concurrent layer
facts are therefore not silently overwritten and concurrent migration appends
are neither lost nor duplicated.

`install.sh` also runs each layer's chain under its writer lock before copying
that layer, which is the primary serialization; the runner's file lock and
re-read merge cover a writer outside that lock or a crash/heal boundary.

### The first step

`0001-pre-split-global-brain.py` adopts the pre-split global-brain rule from
#835 as a replayable global-layer step (`LAYER = "global"`). It is introduced
in `1.33.0` with a `FLOOR` of `1.16.0`:

- No global `CLAUDE.md`, or a symlinked/non-regular one: `skip`.
- The installed file is already the split core: `skip`.
- The installed file matches one of the four known unmodified pre-split
  templates: `apply` and replace it with the shipped split core.
- Customized content: `apply`, keep the file, and write the split core beside it
  as `CLAUDE.md.rig-new` for a manual merge; `skip` when that sidecar already
  matches the current template.

### What the runner does not do

The shipped step rewrites files atomically but opens no backup/journal entry and
writes no manifest entry. `install.sh` supplies the layer facts around it: it
runs the chain before the file-copy loop, passes the pre-run installed version
explicitly for each step's `FLOOR`, writes the new manifest baseline for every
path a step rewrote, records a report artifact so the run's journal names the
change, and stores the migrated baseline bytes as a content-addressed blob at
`<manifest dir>/migration-baselines/<sha256>` (so
`<rig>/memory/migration-baselines/<sha256>` for the project layer and
`<provider root>/migration-baselines/<sha256>` for a global layer). The
metadata sidecar's top-level `migration_baselines` map, keyed by layer-root rel,
records only `sha256`, `migration`, `version`, and the relative `blob` path;
the manifest JSON therefore grows by a few fields per migrated path instead of
the whole file content. A legacy layer with no state record keeps the
copy-loop behavior until its first recorded run. A crash between the runner's
atomic replace and the manifest write is repaired on the next run: the recorded
step's read-only `precondition` still names the file and `install.sh` rewrites
the stale baseline (and backfills the recorded baseline blob), so provenance
heals instead of skipping forever.

### How a merge consumes the recorded baseline

Before calling the historical-base resolver, `attempt_convergence_merge`
looks up the path in `migration_baselines`. The record is used only when its
`sha256` equals the manifest baseline hash the merge is resolving, its `blob`
path is the canonical content-addressed one, and the blob's bytes still hash
to that value; the base is written to a temporary file and the report records
`base_source: migrated-baseline`. When no matching record exists (for example a
path no migration has handled, a baseline the manifest no longer names, or a
stale/tampered record), the merge falls back unchanged to
`resolve_historical_base()` and its tag scan. Neither path guesses: a mismatch
in any hash is a miss.

Unmapped rename successor proof uses the same trust gate. Before
`general_rename_successors()` asks the historical-base resolver to render a
placeholder-bearing successor template, it checks whether the retired old
path's manifest baseline has a verified migrated-baseline record. When the
record passes the same hash, canonical-blob, and blob-byte-hash checks, the
candidate template is rendered with today's project values and accepted as a
successor only if that rendered hash equals the old baseline hash (so the
rendered bytes are byte-identical to the verified blob). A missing or
untrusted record, or a non-matching candidate rendering, falls through
unchanged to the resolver's worktree check; no record is ever used to guess a
successor.

### Migration baseline blob retention

Baseline blobs are content-addressed and immutable; superseded records leave
their old blobs behind as harmless orphans because nothing scans or deletes
them automatically. Any future retention or prune command must leave every blob
referenced by a live `migration_baselines` entry or by a retained upgrade report
in place, and may remove only blobs no manifest sidecar or retained report
references. Deleting a live blob turns that path's merge into a resolver miss
(which is safe but loses the migrated base).

Two limits remain. A rewritten file's pre-migration bytes are not copied into
`.rig-backup`, so recovery restores provenance, not content; the idempotent
step re-derives the content. The chain is wired for the Claude and Codex global
layers and the project layer, with steps scoped by `LAYER`; no project-layer
step ships yet, so a project layer whose state has no project-layer work runs
the chain as a no-op and a converged project upgrade stays byte-identical
aside from the flat manifest's entry order. A project-layer step must declare
`LAYER = "project"` and return `details.path` under the project root (the
manifest keys layer-root rels from that root) or, under external/stealth
tracking, under the relocated `$RIG_DIR` recorded in the state record's
`placeholders.RIG_DIR`. For the relocated tree, the wiring maps a path under
the external Rig directory to its manifest key `.rig/<rel>` and its report and
backup base to that directory; a sidecar beside it is inspected and backed up
against the same base and stays out of the manifest. Paths outside both the
project root and the external Rig directory are still refused/ignored rather
than guessed at. Customized-file merges on paths no step has migrated still
use `resolve_historical_base()`.

---

See [how-it-works.md](how-it-works.md) for the installer architecture, the
manifest, and the upgrade strategies, and [customizing.md](customizing.md) for
the operator-facing upgrade flow.

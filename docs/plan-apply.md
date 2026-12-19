# `rig apply --plan` and `doctor --explain` (#1107)

`rig plan` already projected the installer's `--strategy agent-plan` classifier
into a stable action vocabulary and a `preview_hash`. This document covers the
two verbs that consume that work deterministically: `rig apply --plan` and
`doctor --explain`.

## `rig plan --json`

The envelope keeps `schema_version`, `mode`, `status`, `installer_version`,
`source_fingerprint`, `preview_hash`, `preview_only`, `actions`, and `holds`,
and carries `rows`: every per-path row (`path`, `action`, `classification`,
`reason`, plus `expected_sha256` on every writing row — current `install.sh`
emits it for `update`, `merge`, and `rewrite`; older installers may omit it —
and optional `expected_mode` and `expected_absent` when the installer emits
them) sorted in canonical order.
`preview_hash` is the SHA-256 of the canonical JSON of `status`,
`installer_version`, `source_fingerprint`, and `rows`, so a saved file can be
verified against its own contents.

`rig plan` remains read-only and exits `3` when the preview contains
review-required paths. A saved hash still authorizes nothing by itself.

## `rig apply --plan FILE [--json]`

Applies one plan document produced by `rig plan --json`. Before any write:

1. The file must parse as a schema v1 `mode: "plan"` document with unique,
   relative, traversal-free paths and only the known action vocabulary
   (`update`, `merge`, `remove`, `rewrite`, `skip`, `none`). Malformed input
   exits `3` with `error: "invalid_plan"`.
2. `preview_hash` is recomputed from the file's own rows, status, installer
   version, and source fingerprint. A mismatch is refused as
   `error: "plan_hash_mismatch"` (exit `3`): the file was edited after it was
   generated. The `actions` and `holds` lists must also still match `rows`.
3. A `status: "refused"` plan is refused as `error: "plan_refused"` (exit `3`).
   A plan carrying a review-required classification (`conflict`,
   `converged-partial`, `backup-failed`, `replacement-missing`) is refused as
   `error: "plan_requires_review"` (exit `3`) and named by path. Apply never
   resolves a conflict or guesses a decision.
4. A plan row with action `merge` must carry an authorized `expected_sha256`;
   without it apply refuses as `error: "plan_unverifiable"` (exit `3`) rather
   than executing a merge whose bytes it cannot bind to the plan.
5. The installer must advertise `--conflicts=markers` in its `--help` output.
   `markers` is the only conflict mode apply ever passes: it writes resolvable
   markers instead of choosing a side, so apply cannot resolve a hunk the plan
   did not authorize. Without that support apply refuses as
   `error: "conflicts_mode_unavailable"` (exit `3`) and runs nothing.
6. Every plan path is sealed before verification: a content fingerprint
   (existence, type, and SHA-256 for regular files) is captured for every row
   path. `rig plan --json` is run again; a different `preview_hash` is
   `error: "plan_stale"` (exit `3`). Then the seal is re-checked immediately
   before invocation; any content difference is `plan_stale` with the changed
   path states and the installer is not run.
7. Only then is the installer invoked, non-interactively, as
   `install.sh --project-only --target <root> --strategy agent-upgrade
   --conflicts=markers`. No prompt is shown and no agent judgement is involved.
8. The seal and the plan are always checked after the invocation, including
   when the installer exits `3`. If a sealed path changed during a refused
   run, apply reports `error: "apply_partial"` (exit `3`) with the exact
   `path (sha256:… -> sha256:…)` states; if nothing changed it reports
   `apply_refused` (exit `3`). Any other non-zero exit is `apply_failed`
   (exit `70`), still listing changed sealed paths when present.
9. On success, the post-state is verified by content and rows: an `update`
   must have a `none` post-plan row, must exist, must differ from its sealed
   pre-state hash, and must equal the row's `expected_sha256` when present or
   the post-run manifest's `sha256` baseline otherwise; a `merge` must equal
   its `expected_sha256`; a `remove` must be absent; a `rewrite` must have a
   `none` row, changed content, and match `expected_sha256` when present. Any
   sealed path that changed outside the authorized plan, or any post-plan
   action outside it, is divergence: `error: "apply_diverged"` (exit `3`)
   naming each mismatch.

`--json` emits `{"ok":true,"complete":true,"command":"apply","plan_hash":…,
"installer_version":…,"applied":[…],"verified":[…],"held":[…],
"unchanged":[…]}` on success. Refusals emit `{"ok":false,"complete":false,
"command":"apply","error":…}` with the same exit codes as the `upgrade`
namespace: `0` applied and verified, `3` refused/stale/partial/unverifiable/
diverged, `64` bad arguments, `69` plan unreadable or no installer source,
`70` apply failed.

`install.sh` emits `expected_sha256` for every writing row (`update`, `merge`,
and `rewrite`), bound to the final bytes after placeholder substitution and
settings rendering. Apply refuses a `merge` row without it as
`plan_unverifiable`, verifies a present `expected_sha256` against the on-disk
bytes for `update`, `merge`, and `rewrite` rows, and falls back to the post-run
manifest baseline for an `update` row only when an older installer omitted the
field.

Known gap that requires an `install.sh` change (`install.sh` is owned by #1115;
this command waits on it rather than claiming the guarantee):
- `install.sh` does not accept a sealed tree fingerprint or a plan file, so a
  write landing between apply's seal re-check and the installer's own read is
  outside apply's control. A `--conflicts=refuse` mode (abort instead of
  writing markers on a partial convergence) and a sealed-invocation contract
  in `attempt_convergence_merge`/`_copy_upgrade_existing` would close it.

## `doctor --explain [--check NAME] [--json]`

Prints the evidence chain recorded by a failing doctor check: each step is a
`(source, claim, value)` triple collected while the check ran, not a narrative
written after the fact.

- Without `--check`: every check in state `fail`. With `--check NAME`: that
  check, whatever its state (an unknown name is exit `64` with
  `error: "unknown_check"` under `--json`).
- A failing check that recorded no evidence is listed under
  `no_recorded_evidence`, printed as `evidence chain: none recorded`, and
  makes the command exit `3`. Explain never invents an explanation.
- `--check` is valid only with `--explain`; `--explain` and `--health` are
  mutually exclusive; `--explain` may be combined with `--json`.

Checks currently recording evidence:

- `manifest_mode_hash` — manifest path, counted/matched/customized/drift
  totals, and for the first five drift paths the manifest owner, resolved
  disk path, disk state, git tracking, expected `sha256`/`mode`, actual
  on-disk `sha256`/`mode`, and the recorded `local_sha256` (absent, or the
  value that proves a customization). This turns a drifted manifest entry
  into the exact manifests-vs-disk comparison that classified it.
- `stale_manifest_entries` — manifest path, entry count, and for the first
  five missing entries the manifest owner, resolved path, and `lexists`
  result.

`--json` emits `{"ok":…,"command":"doctor","root":…,"findings":[{"name":…,
"state":…,"detail":…,"fix":…,"evidence":[…]}],"no_recorded_evidence":[…]}`.
Human output prints `Check:`, `finding:`, numbered
`[source] claim = value` evidence steps, and `fix:`.

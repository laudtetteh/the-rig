# `rig apply --plan` and `doctor --explain` (#1107)

`rig plan` already projected the installer's `--strategy agent-plan` classifier
into a stable action vocabulary and a `preview_hash`. This document covers the
two verbs that consume that work deterministically: `rig apply --plan` and
`doctor --explain`.

## `rig plan --json`

The envelope keeps `schema_version`, `mode`, `status`, `installer_version`,
`source_fingerprint`, `preview_hash`, `preview_only`, `actions`, and `holds`,
and now also carries `rows`: every per-path row (`path`, `action`,
`classification`, `reason`) sorted in canonical order. `preview_hash` is the
SHA-256 of the canonical JSON of `status`, `installer_version`,
`source_fingerprint`, and `rows`, so a saved file can be verified against its
own contents.

`rig plan` remains read-only and exits `3` when the preview contains
review-required paths. A saved hash still authorizes nothing by itself.

## `rig apply --plan FILE [--json]`

Applies one plan document produced by `rig plan --json`. Before any write:

1. The file must parse as a schema v1 `mode: "plan"` document with unique
   paths and only the known action vocabulary (`update`, `merge`, `remove`,
   `rewrite`, `skip`, `none`). Malformed input exits `3` with
   `error: "invalid_plan"`.
2. `preview_hash` is recomputed from the file's own rows, status, installer
   version, and source fingerprint. A mismatch is refused as
   `error: "plan_hash_mismatch"` (exit `3`): the file was edited after it was
   generated. The `actions` and `holds` lists must also still match `rows`.
3. A `status: "refused"` plan is refused as `error: "plan_refused"` (exit `3`).
   A plan carrying a review-required classification (`conflict`,
   `converged-partial`, `backup-failed`, `replacement-missing`) is refused as
   `error: "plan_requires_review"` (exit `3`) and named by path. Apply never
   resolves a conflict or guesses a decision.
4. `rig plan --json` is run again. If the fresh `preview_hash` differs, the
   plan is stale and refused as `error: "plan_stale"` (exit `3`) with both
   hashes.
5. Only then is the installer invoked, non-interactively, as
   `install.sh --project-only --target <root> --strategy agent-upgrade
   --conflicts=ours`. No prompt is shown and no agent judgement is involved.
   Installer exit `3` is reported as `apply_refused` (exit `3`); any other
   non-zero exit is `apply_failed` (exit `70`).
6. The plan is re-run after apply. Every authorized action must have reached
   its expected post-state (an `update` is gone or `none`; a `merge` is `none`
   or a clean re-converged row; `remove`/`rewrite` are gone), and no path
   outside the authorized plan may carry a new action. Otherwise the command
   fails as `error: "apply_diverged"` (exit `3`) naming each mismatch.

`--json` emits `{"ok":true,"complete":true,"command":"apply","plan_hash":…,
"installer_version":…,"applied":[…],"held":[…],"unchanged":[…]}` on success.
Refusals emit `{"ok":false,"complete":false,"command":"apply","error":…}`
with the same exit codes as the `upgrade` namespace: `0` applied and
verified, `3` refused/stale/tampered/diverged, `64` bad arguments, `69` plan
unreadable or no installer source, `70` apply failed.

Known limit: the installer still owns classification and execution, and
`install.sh` does not yet consume the plan file directly. Apply constrains
behaviour around it — hash verification, review refusal, deterministic flags,
and post-state verification — rather than feeding the authorized rows into the
installer transaction. Wiring the plan into `install.sh` is a separate change.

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

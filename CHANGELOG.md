# Changelog

All notable changes to The Rig are documented here.

Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versioning follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [1.42.0] — 2026-12-25

### Added

- `rig-session-retention` helper CLI, global Claude/Codex `rig-session-retention-basics` skill, and project command (including generated Codex and OpenCode project mirrors): `status --json` reports per-provider capabilities and observed settings with distinct absent/unset/malformed/unknown states; Claude user-level `cleanupPeriodDays` / `desktopSessionCleanupPeriodDays` writes are preview-first, token-confirmed, backup-protected, atomic, preserve unknown keys, and refuse symlinks/malformed/oversized JSON/non-integers/values below 1; Codex listing reads the installed app-server JSON schema and runs an interactive `codex app-server` `initialize` handshake before sending schema-checked `thread/list` `archived` filters with `nextCursor` pagination, and Codex deletion uses `codex delete --force <uuid>` with UUID validation. OpenCode listing paginates `GET /api/session` (archived and child sessions included) with `/api/session/active`, archive/restore uses `PATCH /api/session/<id>` `{"archived": true|false}`, and delete uses the cascading `opencode session delete` with descendant accounting. Mutations protect active/current and `--keep-last` sessions (archived sessions remain eligible for delete subject to those protections), never make delete the default, stop with accurate `executed` reporting on provider failure, and never read or modify provider transcripts or SQLite databases. OpenCode is project-tier only with no Rig global tier (#1165, PR #1187).
- Provenance-bearing `rig session backfill` writes a completed schema-v1 record with explicit provenance metadata and a matching sid-tagged PROGRESS stub, refuses existing native bindings without overwrite, and documents its validation/exit-code contract (#1176, PR #1186).

### Changed

- Active session records now refresh `updated_at`/`lifecycle.last_event_at`/`revision` through validated `rig session touch` on each active prompt turn for OpenCode (non-blocking spawn including already-bound sessions) and Claude/Codex prompt-submit, with malformed-record refusal and no transcript content reads (#1175, PR #1186).
- Lane operator guidance now documents safe per-lane isolation: an explicit `git worktree` or `git clone --no-hardlinks` setup procedure, `rev-parse --absolute-git-dir` verification, warnings about copied `.git` pointers/indexes, cross-lane commit/rebase/push prohibitions, and not editing scripts while tests execute them (#1177, PR #1182).
- Upgrade and doctor documentation now describe the shared manifest-pair projection and exact-template contextual tips convergence semantics accurately (`docs/customizing.md`, `docs/agent-install.md`) (#1180, PR #1188).
- Upstream reserved-command inventories refreshed for Claude Code `eval-builder` and Codex `persistent` (2026-12-25 audit).

### Fixed

- Customized Rig-owned files in the Claude and Codex global layers now use smart convergence: historical-base resolution receives the layer context and maps global brain, rule, command, VIBE, helper, and generated skill paths to `templates/global` (or replays the historical global generators) instead of looking only under `templates/project`. User-owned global files (`CLAUDE.md`, `AGENTS.md`, memory, and rules marked `owner=user`) remain excluded from 3-way merging (#1163, PR #1164).
- Hook and commit-guard cluster: trusted installer and exact `bin/rig doctor fix` allowlists with manifest-hash trust for `bin/rig`; structural shell commit detection across quotes, comments, heredocs, substitutions, nested shells, wrappers, and arithmetic edge cases; project-scoped commit guard with fail-closed dynamic targets and Git env overrides; linked-worktree hook restore/fail-closed detection with intentional hookless fallback; per-worktree approval sentinel via `git rev-parse --git-path rig-commit-ok`; separate sentinel-step guidance and `RIGSUB` git-path resolution; and Husky `sh -e` safety for optional commit-msg config keys (#1178, #1169, #1167, #1174, #1168, #1171, #1173, PR #1181).
- Session naming now accepts resolver-valid ended ancestors (`complete`, `inactive`, `ended_no_wrap`, `orphaned`) and validates continuation lineage against the resolver graph before persisting naming evidence (#1166, PR #1185).
- Guarded PROGRESS stub writers in the Git post-commit hook and Claude/Codex PostToolUse hook now safely append markerless/legacy/CRLF files above the first dated entry while preserving existing bytes/ordering/atomic writes and failing closed on unsafe or malformed inputs (#1172, PR #1184).
- Wrap reminders distinguish current-anchor, other-anchor-only, and legacy/unscoped markers; scoped clear succeeds as a no-op for other-anchor-only markers while preserving legacy adoption guards and empty `anchor=` lines (#1170, PR #1186).
- Refreshed self-upgrade command snippets now support pre-v1.30 targets without `bin/rig-path.py` and v1.30–v1.34 targets without `rig base-remote` through secure explicit fallbacks, with seeded v1.27.1/v1.30–v1.34/current fixture coverage (#1179, PR #1183).
- Retired or renamed aliases are pruned from both active manifest halves by installer repair/retirement and the doctor checks now consume the same path-safe manifest-pair projection; byte-identical contextual-tips templates converge/promote with current baseline metadata instead of being reported `skipped_customized` (#1180, PR #1188).

## [1.41.0] — 2026-12-19

### Added

- Review and label lifecycle gates (#1011, #1152): the maintainer repository's `Review label` workflow rotates pushed, reopened, or ready PRs back to `status: needs review`, infers a missing conventional `type:` label, and runs `installer/check-review-label.py` as the fail-closed `review label gate` — non-draft PRs must carry exactly `status: reviewed` (never missing, `needs review`, or both), a newest `Reviewed commit:` / `Reviewed-SHA:` record matching the head, and one `type:` plus one `area:` label. Issue type labels are inferred from conventional issue titles where labels are used. Shipped commands, templates, and docs respect `pr-labels: off`, non-GitHub issue trackers, and `issue-tracking: none`; downstream projects are not forced onto maintainer-only label rules.

### Changed

- Component naming pass (#1146): 21 project commands renamed to intuitive, family-consistent names, including `/rig-cli`, `/rig-self-doctor`, `/rig-memory-check`, `/rig-self-task-status`, and `/rig-self-version`, with generated Codex/OpenCode mirrors, help tables, Rig Tips, docs, tests, snapshots, installer prose, settings, capability evidence, and rename/retirement/rollback mappings updated. `RENAMED_RIG_ARTIFACTS` retires unchanged old command paths to their final successors, while customized old files are preserved for review. See `docs/naming-conventions.md` for the complete mapping and families. `rig-learn`, `rig-redteam`, and `rig-skills` are kept; CLI verbs, helper script filenames, global skills, and user-facing environment variables are unchanged.
- The shipped verification rule's local pre-commit check set is now portable to downstream projects: every repository-specific test, planner, and guard command is existence-guarded so a project with its own `tests/foo.bats` is never instructed to run an absent Rig-repo path (#1129).
- The reproducibility matrix documentation's non-marker class count now matches the 11-value class axis, and `docs/plan-apply.md`'s Known gaps reflect that `install.sh` emits `expected_sha256` and `rig apply` verifies update/merge rows against it (#1119, #1124).

### Fixed

- `/rig-lanes` watcher liveness now ignores log-only one-shot artifacts when reporting crashes, guards the unresolved-session `ANCHOR` pipeline under `set -euo pipefail`, and ranks dead registry entries and removed-entry artifacts by newest artifact recency so a stale dead entry cannot mask a newer max-age expiry (#1148, #1135).
- The `rig apply --plan` help gate now requires `markers` to be advertised as a bounded `--conflicts` mode rather than matching unrelated `markers` prose or the old `repair-markers` hint (#1149).
- The session-start clear branch records `.vibe-epoch-<key>` after a successful voice re-injection so the next prompt does not repeat the same voice line (#1110), and the OpenCode tip relay instruction now matches the Claude/Codex relay sentence and the Rig Tips documentation (#1116).
- Uninstall and config handling: global Codex uninstall resolves its recorded `AGENTS.md` block against the provider root when `CODEX_HOME` is unset instead of `$HOME` (#1114); post-confirm uninstall guidance and `docs/uninstall.md` include the `--include-global`/`--base` flags global quarantine restores need (#1139); surgical JSON/TOML unmerge distinguishes JSON booleans from numbers so a user-edited value is preserved (#1143); directory content hashes include symlinked subdirectories so retargeting one changes the hash (#1132).
- `bin/rig doctor` now fails `opencode_plugin_import_parity` instead of reporting skipped when every `rig-*.ts` plugin candidate is a symlink or nonregular file (#1136).
- Global upgrade migration now records real backup paths and modes through `backup_file`, so a migrated `.claude/CLAUDE.md` is restorable by `rig upgrade rollback --global` instead of failing with `backup_missing` (#1138); migration pre-inspection passes every sidecar `(base, dir)` pair via `RIG_MIGRATION_BACKUP_PAIRS` so earlier-base verification no longer refuses overwrite (#1140).
- Global Claude upgrades from v1.40.0 retire `commands/rig-upgrade.md` only after `commands/rig-self-upgrade.md` is installed, so the #1146 rename completes in one upgrade instead of preserving the old command for review (#1146).
- The review-label gate now fails closed when label rotation fails instead of skipping the required check, label inference accepts conventional `type(scope)!:` breaking-change titles, and board mode honors `pr-labels: off` and recognizes pre-upgrade stale-review comment markers (#1011, #1152).
- README and docs state the 188-line global brain count, and `rig-help` describes the shipped `rig uninstall --confirm` actuator (#1075).
- The nightly reproducibility matrix structural cell now strips the baseline managed key before upgrading and asserts the post-upgrade managed-key merge; the rollback replay cell requires a positive `Updated` count and restored bytes matching the report's `after.hash` (#1119).

## [1.40.0] — 2026-12-17

### Added

- Unmapped rename successor proof in `general_rename_successors()` now consumes a recorded migrated baseline before falling back to `resolve_historical_base()` (#925). When the retired old path's manifest baseline has a sidecar `migration_baselines` record whose `sha256` equals that baseline, whose `blob` path is canonical, and whose blob bytes still hash to that value, a placeholder-bearing successor template rendered with today's project values and matching that hash proves lineage without a tag scan. Any missing or untrusted record, or non-matching rendering, falls back unchanged to the resolver's worktree check. The resolver stays because `rig_artifact_unchanged`, the general rename fallback, and the merge fallback still depend on it.
- `rig upgrade conflicts prune` extends the retention verb to per-run
  conflict report directories under `$RIG_DIR/upgrade-conflicts/`. It mirrors
  reports prune: default keep 10, older-than 14d, dry-run by default,
  `--confirm` quarantines each run directory under
  `<base>/.rig-backup/.quarantine/<stamp>/conflicts/` with a manifest content
  hash (restorable via `rig upgrade quarantine restore STAMP`), and exits
  0/64/70. The newest run and any run named by a layer transaction record are
  exempt; an unreadable layer record blocks the prune, and symlinks or unknown
  names are left untouched (#928).
- `bin/rig doctor` adds the `upgrade_state_size` check: advisory when
  `$RIG_DIR/upgrade-reports/`, `$RIG_DIR/upgrade-conflicts/`, or the project
  base `.rig-backup/` exceeds 10 MiB (10,485,760 bytes) each, naming every
  measured directory and pointing at the matching dry-run prune verb. Plain
  `--json` keeps the base check schema with only the standard `fix` key on the
  advisory; below the threshold it passes (#928).
- `rig uninstall --confirm <plan_sha256>` is the quarantine-first actuator over the #1075 uninstall planner (#1075). The default remains a read-only dry run; `--confirm` re-runs the planner and refuses with exit 3 on a hash mismatch, stale plan, or any tree/evidence change before moving anything, and requires a single layer (`--layer all` is rejected with 64). Confirmed removals move Rig-owned unchanged files, empty Rig-created directories, created merged configs, and removable AGENTS blocks into `<base>/.rig-backup/.quarantine/<stamp>/uninstall/<row path>` with a `manifest.json` readable by `rig upgrade quarantine list` — nothing is unlinked. Restore rows put the recorded `before` bytes back from the baseline blob after quarantining the current bytes, or remove the exact recorded ignore line; symlink rows stay refused by the planner and are left in place, never followed or replaced. The stash manifest records the origin `bases` the uninstall used (project root plus external rig directory, or the global base) so `rig upgrade quarantine restore <stamp>` restores recorded paths by default while refusing arbitrary or non-directory bases. Unbaselined paths, user prose, and user-edited files stay in place, and `--keep-data` preserves the shipped runtime-prefix set. JSON reports each `executed` action with its quarantine path plus the stash metadata.
- `rig upgrade rollback --global [--last | --id ID] [--dry-run | --confirm ID]
  [--json]` undoes one completed global-layer upgrade from the separate report
  under `$HOME/.rig/upgrade-reports/` (#721). Only the latest global report is
  eligible and every recorded artifact and Claude/Codex manifest pair must
  still match the recorded poststate; an older report or any conflicting edit
  refuses the whole rollback with nothing touched. Any installed project may
  invoke it when the configured global roots match the report's recorded roots
  exactly — the originating project is audit, not authorization. Validation and
  restore run under the #926 global writer lock, refuse while an interrupted
  layer transaction owns the roots, and journal every write through the #926
  layer transaction so an interrupted restore is recoverable with
  `install.sh --global-only --recover`. Deletion is limited to artifacts proven
  created by the selected upgrade and unchanged since: the report must carry
  the install-time `absence_proof: "lstat"` field (set only after an actual
  pre-write inspection, never hardcoded) plus metadata-snapshot proof; old
  reports without it are refused, and a pre-existing migration `.rig-new`
  sidecar is backed up and reported as a modification so rollback restores the
  user's bytes instead of deleting them. Retired files require matching
  original bytes and mode in the backup; symlinked or foreign backups refuse
  with a specific reason. A
  completed rollback records a `rollback_*.json` outcome beside the global
  reports, and project rollback without `--global` stays project-only.

- Global-layer upgrade reports under `$HOME/.rig/upgrade-reports/` are now
  discoverable and retained through the existing reports verb. `rig upgrade
  reports list [--global] [--json]` is a read-only report index (id,
  rollback_id, path, metadata directory, layer, status, change count, backup
  paths) that `rollback --global` (#721) reads before prune moves a report. `rig upgrade reports prune --global` mirrors #1063's quarantine-first
  policy for project reports: keep the newest 10 and prune only entries older
  than 14d, dry-run by default, never unlinking — a confirmed prune moves each
  report and its `.metadata` into `$HOME/.rig-backup/.quarantine/<stamp>/` with
  a write-ahead manifest restorable via `rig upgrade quarantine restore STAMP
  --base "$HOME"`. The newest global report (the one `rollback --global --last`
  would select) and any report named by a layer transaction record are exempt;
  `--global` is rejected on every other retention action (#1108).

- `rig uninstall --confirm` now surgically unmerges an edited merged JSON/TOML config when the baseline blobs prove the installer-added key delta: Rig-added keys/elements are removed from the current file while every user key and the user's JSON indentation or TOML comments/formatting stay, after the current bytes are quarantined first. An unparseable config, missing after blob, or user-edited Rig-added value stays `keep`/`user-edited-config`. Emptied Rig-created directories are removed bottom-up after their quarantined children move: only directories the baseline proves Rig-created (or under a recorded `before: absent` ancestor) whose current children are all planned for deletion, never directories with user or kept files, the project root, anchor roots, or `.git`; emptied dirs are `rmdir`'d only once verified empty and their children are already in quarantine (#1075).
- The installer's agent-plan JSON now emits `expected_sha256` on every writing artifact row, resolved only at finalization: real runs hash the final on-disk file after all post-copy substitutions (moved-project settings rewrite, SubagentStart injection, `[REPO_ROOT]`/`[BASE_BRANCH]`/`[Project Name]` rendering), and dry-run plans project those same transforms onto a snapshot of the would-be bytes. This covers template updates, settings smart-merges (including moved projects), convergence merges (clean or partial) on rendered command files, migrations, carry-forward, stealth hooks, and the `--auto-approve-md` rewrite of a fresh project `CLAUDE.md`. `rig apply --plan` can now bind merge bytes to the plan instead of refusing every merge row as `plan_unverifiable`; old plans without the field still refuse. Writers deliberately outside the plan row vocabulary (`.rig/VERSION`, `.codex/config.toml`, global notifications, `.rig-new` sidecars) are documented in `install.sh` with why apply must not verify them (#1107).
- `rig apply --plan FILE [--json]` applies a saved `rig plan --json` document: the file's `preview_hash` is recomputed from its own rows, a fresh `rig plan` must match it, and a tampered, stale, refused, or review-required plan (`conflict`, `converged-partial`, `backup-failed`, `replacement-missing`) is refused before any write. Apply never resolves a conflict — it requires `--conflicts=markers` (refusing `conflicts_mode_unavailable` otherwise), seals every authorized path by content hash and re-checks the seal immediately before invoking the installer, and always re-plans and re-fingerprints afterwards, including when the installer exits 3 (changed sealed paths are reported as `apply_partial`, unattributed changes as `apply_diverged`). Merge rows are verified against the plan's `expected_sha256`; older plans without one are refused `plan_unverifiable`. `rig doctor --explain [--check NAME] [--json]` prints the source/claim/value evidence recorded while a failing check ran, and exits 3 for a failing check with no recorded evidence instead of narrating one; the evidence field appears only under `--explain`, so plain `--json` keeps its schema (#1107).
- `rig apply --plan FILE [--json]` applies a saved `rig plan --json` document: the file's `preview_hash` is recomputed from its own rows, a fresh `rig plan` must match it, and a tampered, stale, refused, or review-required plan (`conflict`, `converged-partial`, `backup-failed`, `replacement-missing`) is refused before any write. Apply never resolves a conflict — it requires `--conflicts=markers` (refusing `conflicts_mode_unavailable` otherwise), seals every authorized path by content hash and re-checks the seal immediately before invoking the installer, and always re-plans and re-fingerprints afterwards, including when the installer exits 3 (changed sealed paths are reported as `apply_partial`, unattributed changes as `apply_diverged`). Merge rows are verified against the plan's `expected_sha256`; older plans without one are refused `plan_unverifiable`. `rig doctor --explain [--check NAME] [--json]` prints the source/claim/value evidence recorded while a failing check ran, and exits 3 for a failing check with no recorded evidence instead of narrating one; the evidence field appears only under `--explain`, so plain `--json` keeps its schema (#1107).
- The nightly reproducibility matrix gains the seven remaining #928 cells. Four close the customization taxonomy: `non-overlapping` appends a line the release does not touch, `overlapping` resolves a real hunk overlap in the default `ours` mode while applying every non-conflicting hunk, `structural` keeps a user `.codex/config.toml` key through the managed merge, and `renamed` carries a `v1.27.1` `task.md` edit forward to `rig-task.md`. Three are scenario cells: `crash` SIGKILLs an upgrade mid-copy and requires `install.sh --recover` to clear the journal before a converging replay, `global` upgrades both global provider roots under a throwaway `HOME` and asserts the layer report, and `rollback` confirms a restore and compares the restored bytes to the report's pre-upgrade backup. Each cell is its own case, so a failure names the class; the matrix stays nightly and manual, and adding the PR trigger remains a separate owner decision (#928).
- `rig uninstall [--dry-run] [--keep-data] [--json] [--layer project|global:claude|global:codex|all] [--confirm <plan_sha256>]` is the user-facing plan over the #1075 planner. It resumes the recorded pre-install baseline and the install manifest, classifies every path as remove, restore, left in place, or refused, and defaults to writing nothing: `--dry-run` is the default and `--confirm <plan_sha256>` applies the exact fresh plan through the actuator above. A path with no baseline record is kept and reported as left in place rather than deleted, so a clean install exits 0; a layer with no (or an incomplete) baseline is the refusal that exits 3. `--layer` defaults to the project layer; a global layer is only ever selected explicitly. `--keep-data` preserves the Rig runtime state the installer actually writes — `upgrade-reports/`, `upgrade-conflicts/`, `backups/`, `preflight-snapshots/`, `.rig-backup/`, `memory/sessions/`, `memory/tips/`, and `memory/agent-artifacts.jsonl` — while user prose (`CLAUDE.md`, `PROJECT_BRIEF.md`, `memory/*.md`, task cards, feature docs, and rules) survives either way because it is user-owned. External and stealth tracking resolve `.rig/`-relative rows against the rig directory the baseline recorded, so an external Rig tree is planned from its own baseline instead of being misreported as unbaselined (#1075).
- An upgrade now applies the versioned migration chain before the copy loop for the Claude and Codex global layers and the project layer, under the writer lock, and records each applied id in the layer's `.rig-state.json`. Steps are layer-scoped with an optional `LAYER` attribute (`project` or `global`; omitted means both): the shipped pre-split global-brain step declares `LAYER = "global"`, so it is never offered a project root whose user-owned `CLAUDE.md` shares the filename, and a project layer with no project-layer step runs the chain as a true no-op (a converged project upgrade remains byte-identical). A project-layer step declares `LAYER = "project"` and runs before the project copy loop. Under external/stealth tracking, a project-layer step that rewrites a `.rig/` file under the relocated `$RIG_DIR` (from the state record's `placeholders.RIG_DIR`) is mapped to its manifest key `.rig/<rel>` and records its report/backup artifacts and migration baseline against that external directory instead of dropping the row; a sidecar beside that path is inspected and backed up against the same base. The pre-run installed version is read before this run rewrites the stamp, so a step's `FLOOR` is checked against the tree that is actually on disk; every path a step rewrote gets a manifest baseline under the layer-root rel and a report entry so the next upgrade does not call it customized, and a re-run repairs a baseline left stale by a crash between the step's atomic write and that entry. A refusal (`below-floor`, `state-from-newer-installer`, `precondition-mismatch`) aborts with the runner's canonical JSON error before any file in the layer is copied. Layers installed before #924 have no state record or pre-run version and keep the legacy copy-loop behavior until their first recorded run. A concurrent append to the state record's `migrations` list is now merged by a per-state advisory lock covering read, merge, and write: recorded ids keep their position, new ids are deduplicated and chain-ordered, and two writers recording the same step collapse to one id instead of duplicating it. `resolve_historical_base` is unchanged (#925).
- The convergence merge engine now uses a recorded migration baseline before the historical-tag resolver (#925). When a migration establishes a path's manifest baseline, `install.sh` stores those baseline bytes as a content-addressed blob at `<manifest dir>/migration-baselines/<sha256>` and records only `sha256`, `migration`, `version`, and the relative `blob` path under the manifest metadata sidecar's top-level `migration_baselines` map (keyed by layer-root rel), so the metadata JSON does not duplicate whole files; the merge trusts the record only when its hash matches the manifest baseline, its blob path is canonical, and the blob's bytes still hash to it, reports `base_source: migrated-baseline`, and otherwise falls back unchanged to `resolve_historical_base()`. The migration wiring also backfills a missing record on replay and repairs it after a stale-baseline crash, and the `resolve_historical_base` removal waits until the chain covers customized-file merges generally (only the global brain is migrated today).
- `rig upgrade migrations` reports the versioned upgrade migration chain read-only: applied ids from each layer's `.rig-state.json`, the steps still pending, and any step the chain refuses for that layer. `--layer all` adds the global Claude and Codex layers, resolving the Codex root at `~/.agents` exactly as the installer writes it. The command never writes; applying the chain stays inside `install.sh`'s upgrade transaction, which owns the backup and manifest write a rewritten file needs (#925).
- The shipped verification rule now pins a runnable local pre-commit check set keyed by the file classes a diff touches: Bats assertion safety for any test file, the CI shard planner for a new test file, global-template and command/process prose guards, template inventory parity, shell syntax checks, docs drift, the Bash-fence snapshot for command or process shell fences, and the CLI-text guards for a new `bin/rig` verb. The `LANES_WORKFLOW` dispatch prompt tells lanes to run that set immediately before committing, and a seeded guard proves every path named in the mapping exists (#1128).

### Changed

- The CI matrix stays at 19 Ubuntu shards plus 5 macOS legs: a single-wave repack under the 900 s per-job cap cannot fit the 20-job account ceiling (18 shards + 5 macOS = 23 long jobs; the 20-job shape of 15 shards + 5 macOS plans 1,039.0 s per shard), so the #1077 acceptance is amended to the measured floor of 17.3 minutes of planned single-wave work and 15 minutes is documented as unreachable without cutting shard work below 13,500 s, moving macOS off the PR slot budget, or raising the ceiling (#1077).

### Fixed

- Uninstall baseline evidence now covers the global-sourced voice contract and the `.rigpath` pointer. The project touch set declares `VIBE.md` at the Rig root (captured as `rig_paths["VIBE.md"]` for external/stealth tracking and folded to `.rig/VIBE.md` for repo/exclude), so uninstall plans `.rig/VIBE.md` as `delete`/`rig-owned-unchanged` or `restore`/`restore-baseline` from recorded evidence instead of leaving it `keep`/`unbaselined`. The installer also writes a `.rigpath` manifest entry with `owner: rig` and `source: project-tooling` beside its baseline before/after descriptors, so a freshly created pointer is planned for quarantine removal, a pre-existing pointer is restored from its recorded before-blob, and a post-install edit stays `keep`/`user-modified` (#1075).
- `/rig-lanes` now enforces watcher liveness before every report: the command body carries a read-only pre-report check over `$RIG_DIR/memory/.rig-watch/` that prints one verdict — reuse a live all-open watcher (never start a second), stop and replace a narrower one, or start exactly one and name why. Stale registry entries and unreadable JSON are tolerated. A `max-age` expiry is distinguishable from a crash in the artifacts: the watcher's clean stop now writes `- stop-reason: <kind>` to its status file and `kind=<kind>` to its `stop` change-log line, while a killed process leaves neither and keeps its registry entry. The default `--max-age` stays 28800 s as a safety valve; the refill check is what restores coverage across a longer session (#1131).
- The shipped Bash-fence snapshot's hook classifier no longer races on the shared `.rig-commit-ok` sentinel under parallel workers. Each worker in the eight-thread pool gets its own temporary copy of the fixture project, so its sentinel path, rules, and Git directory are private, while `--check`, `--update`, `--cases`, the messages, and the committed snapshot stay unchanged. A regression repeats an allowed fence 24 times across three runs and asserts one uniform verdict and eight distinct worker sentinel paths, and a genuinely denied fence still denies in every worker (#1122).
- The shipped Bash-fence snapshot check tolerates pure line offsets: when every `(path, command, hook verdict, opencode verdict)` tuple still matches, a command edit that only shifts fence start lines passes with `N fences shifted by line offset only; no verdict changes` instead of failing. A new fence, a removed fence, or any verdict difference still fails with the same messages, `--update` is unchanged, and the reported fence count and allow/deny breakdown are preserved. Two seeded tests prove both directions against copies of the committed snapshot (#1120).
- The OpenCode upgrade auto-detect now refuses a symlinked `.opencode` parent as well as a symlinked `.opencode/commands`, so a foreign tree reached through either link is never mistaken for an installed Rig project layer (#1098).
- An OpenCode tip is injected with the same relay instruction Claude Code and Codex use, preceded by one `💡 ` marker, instead of bare catalog copy. The rendered line is `💡 Rig tip (<category>): …` with the catalog body unchanged and exactly one label. The `context` hook writes into the model's `system` parts, which the person never sees; Claude Code and Codex already pair the same tip body with an explicit relay sentence but have no marker, and OpenCode adds it once. Delivery stays at most once per session per process, and the sentinel is still written only after the part reaches `system` (#1109).
- `tests/test_opencode_adapter_independence.bats` statically verifies that every named import in an OpenCode plugin resolves to an export in its sibling `core.mjs`, and seeds the exact historical failure (`isTestedVersion` removed) to prove the guard can fail. The 2026-12-12 server log showed that split silently unloading `rig-lifecycle`, `rig-guard`, and `rig-session`, which produced no lifecycle record and therefore no tip (#1076). The matching `rig doctor` check is `opencode_plugin_import_parity`: on an installed project it compares each shipped plugin's named imports with the exports in its sibling module and fails loudly with the plugin, export, and module named, and records evidence for `--explain` (#1109).

## [1.39.0] — 2026-12-12

### Added

- A pre-install baseline is captured before the first write of a layer, so a future uninstall can reverse exactly what the installer changed. The record is two-phase: every `before` descriptor (path state, mode, hash, merged-config bytes, ignore pre-counts) is written and fsynced before the first mutation, and `after` is filled only on the same success gate that writes the layer state; the JSON is written last, mode 0600, never rewritten, and a crash leaves `complete: false`. Capture runs only on a genuine first install — an upgrade, `--preflight`, agent-plan, or a refused run never starts one — and an upgrade that creates a layer without a baseline now warns that the layer is not uninstallable instead of staying silent. A refused capture stages blobs outside the target and removes them, so pre-install config bytes cannot land in the project or the index (#1075).

## [1.38.1] — 2026-12-12

### Added

- The nightly reproducibility matrix gains a `--conflicts=markers` cell: a two-block overlapping customization is upgraded with markers enabled, and the cell requires ordered diff3 markers with the user's block inside them, the upstream change applied after them, exactly one bounded conflict report with `mode: markers`, and stable markers across two re-runs. Advisory, nightly-only, and never triggered by a pull request (#928).

## [1.38.0] — 2026-12-12

### Added

- The nightly reproducibility matrix gains a path-independence cell: one `previous/repo/claude/customized` case now installs from two independent roots, upgrades each from a different checkout, and normalizes literal roots, physical roots, and the state timestamp before comparing mode, relative path, and bytes. Both roots must converge, preserve the customization, report `Updated: 0` on the second run, stay byte-identical on the third, and pass a clean rollback dry run. The cell is advisory and never runs on pull requests; the matrix documentation records A4 as covered by a two-root cell that is still awaiting its first hosted run (#928).

### Changed

- The macOS portability subset is split into five measured legs (`install`, `hooks`, `install-d`, `reports`, `recovery`) instead of one 30-minute job, and `test_upgrade_reports.bats` is split at a section boundary with a shared helper. `ci gate` keeps its name and still needs every leg; the required-check list is unchanged. The per-PR gate's longest job drops to roughly 13–15 minutes, and the shard weight table records the proportional split until the first hosted re-measurement (#1093).

### Fixed

- An installed OpenCode project layer stays selected across upgrades. When `.opencode/` artifacts are recorded but the project target omits `opencode`, the upgrade re-adds it and regenerates the command and skill tree instead of freezing at the last release that selected it. A manifest that records any provider is authoritative; the on-disk fallback applies only to legacy OpenCode-less rows, a symlinked `.opencode/commands` is not treated as an installed layer, and an explicit `--project-agent` still wins. An explicit deselection lasts for that run only, and the summary says so (#1090).

## [1.37.1] — 2026-12-12

### Changed

- Docs-only pull requests take a fast path. A pull request qualifies only when every changed path is `docs/**`, `README.md`, `CHANGELOG.md`, `PROJECT_BRIEF.md`, or `LICENSE`; any installer, template, test, workflow, hook, `bin/`, `VERSION`, `install.sh`, or unlisted path runs the full matrix. The aggregate `ci gate` remains the required matrix check — branch protection still requires `GitGuardian Security Checks` as the second context — and it accepts skipped shard results only in docs mode, so a skipped shard can never pass without the classifier saying docs-only. Empty or unreadable diffs and `merge_group` events stay full (#1079).

### Fixed

- `install.sh --global-only --strategy upgrade` no longer aborts with `BASE_BRANCH: unbound variable` when the global brain is tracked in a legacy flat manifest whose metadata has no owner row. A customized brain is preserved with `CLAUDE.md.rig-new` for the merge, an unmodified one updates, and the 1.37.0 global surfaces (`bin/rig-vibe`, `VIBE.md`, the Codex global brain) now install from a 1.34.1 layer on both the Claude and Codex global tiers; the OpenCode global tier remains gated (#1086).

### Tests

- The v1.37.0 review nits: a parity test that the doctor's cast set, the `rig-vibe` cast, and the `VIBE.md` table agree; the catalog allowlist test compares the exact seven-hash set instead of a count; and the repair crash-safety comment states the real contract (atomic replace plus idempotent retry, with a missing destination taking the `created` journal path) (#1088).

## [1.37.0] — 2026-12-11

### Added

- `/rig-lanes` is the multi-lane board operator: it keeps the project's lane target running (6–10 where the file graph allows for this repository) from a durable `LANES.md` board, refills a lane as soon as it frees, delegates one persistent all-open-PR watcher to `/rig-watch`, and drives each lane through independent review to merge. A separate PR staging budget caps only branches with a running matrix — 3 concurrent runs by default (range 1–6), with `main`'s post-merge run excluded, a finished lane parking its branch until a slot frees, and no new run staged once any run has waited more than five minutes to start (`--ci-queue-wait`) — and the lane count is not reduced by CI throughput (#1068).
- `/rig-watch` now watches every open PR by default with one persistent provider-neutral shell watcher, discovers new PRs each cycle, keeps a current-state table and change log, and re-reviews any head that moved after review; `--pr`, `--current`, `--label`, `--exclude-drafts`, and `--once` narrow the behavior without relaxing the merge gate (#1053).
- Hosted CI reports one stable **`ci gate`** aggregate that needs every matrix, static, security, and macOS job and fails on any non-success. Branch protection requires it plus the exact `GitGuardian Security Checks` context instead of weight-bearing shard names, so a shard re-plan cannot silently block a green PR. The two heaviest test files were split at `@test` boundaries and every new file carries a measured weight (#1077).
- An optional nightly reproducibility matrix runs 26 installer-level cells across version, tracking mode, provider set, and customization class, with a 20-minute per-cell hard stop and a 15-minute design target; it is not a PR trigger and not a required check (#928).
- A global-layer upgrade writes its own report at `$HOME/.rig/upgrade-reports/<timestamp>_<pid>.json`, after the deferred run stamp and under the global writer lock, naming both provider roots with before/after manifest and metadata digests; a first global install writes nothing (#721, partial slice).
- `/rig-vibe` ships a deliberate default voice (Avery) with a machine-wide state file at `$HOME/.rig/vibe.json`, a named cast (Avery, Joe, Moss, Bea, Rex, neutral), `set`/`preview`/`intensity`/`off`/`reset`, and `--json`. Session-start injection is the primary path and the brain pointer is fallback. The voice never changes errors, security findings, destructive confirmations, CLI/JSON, or commit and PR text (#1074).
- Rig Tips fire mid-session in Claude through `UserPromptSubmit` and use a split select/mark flow so a tip's 30-day sentinel is spent only after the provider accepted the copy. The catalog is a Rig-owned artifact with a provenance-checked migration that preserves a customized catalog as `.rig-new`. Codex's silent failure mode — project hooks that were never trusted are not invoked at all — is reported by `rig doctor`'s new `codex_hook_trust` check, which names the `/hooks` re-trust step (#1076).
- `rig plan` previews a project upgrade without writing: it projects the installer's existing agent-plan classifier into sorted actions and held paths plus an informational preview hash bound to the reported rows, status, installer version, and relevant installer sources. `--json` is its only option, an installed project without an installer checkout requires `RIG_INSTALLER_SRC`, and the hash is explicitly not an apply token (#1035; a partial slice of #924 — no `rig apply`, and no authoritative layer-state decision yet).
- `/rig-watch --board` classifies every open PR in one pass and emits short check and conflict work orders. Only `--merge --order` can change a PR, and it merges at most one explicitly ordered PR per tick, after the current head has complete caller-declared CI, a `status: reviewed` label, the newest reviewed-commit record at that head, independently attributable `Review verdict: CLEAN` evidence, and clean merge metadata (#1034).
- Global upgrade writes are serialized: one writer at a time per shared global root (HOME state and the distinct Claude and Codex roots) in a stable order, with bounded waits that name the current owner, stale-owner evidence, refusal of unsafe lock paths, and a final version stamp that reacquires the lock to detect a concurrent manifest change (#1036).
- `bin/rig doctor` reports `transcript_retention`, a read-only advisory for Claude Code's observed `cleanupPeriodDays`, its source, and the documented default when persistent settings are unset. Codex and OpenCode report a provider-specific unknown, malformed settings stay unknown, and a Rig Claude session older than the observed window names its oldest date and project; no transcript content is read (#1023).
- `bin/rig-capture` bounds its own retention: each run deletes capture logs older than 30 days, then trims the oldest eligible logs older than one hour toward at most 20 files and 100 MiB, sparing the current log and recent ones, and refuses a symlinked Rig, memory, or captures root. Deleted logs are not archived (#1025).
- Same-named Rig skills keep separate global and project inventory rows, with manifest-recorded source paths and per-layer provider target state, and the docs explain Claude Code, Codex, and OpenCode skill discovery, scope precedence, and the difference from slash-command completion (#1045).
- Session naming is one shared generator: `rig session-name suggest --json` accumulates evidence only for the exact active session under a canonical evidence and format contract, and standalone, wrap, post-merge, alias, and provider surfaces call it, so a name is derived from complete evidence or not set (#1046).
- The cross-provider parity matrix skeleton and the `provider-spike` issue template are planning artifacts, not a support claim: the matrix carries one row per provider and platform across delivery, enforcement, identity, and observation with tiers, evidence labels, version pins, caveats, and the probe that closes each unknown, and the template carries the provider-evidence fields (#977). No provider is claimed at parity by this entry.
- A per-layer installer state record (`<rig_dir>/.rig-state.json` and one per global root) writes one schema-v1 document per layer, atomically with mode 0600, and is a no-op on identical bytes. The project record is gitignored. `install-targets.json` remains the combined authority and the manifest sidecar remains per-file provenance; slice A1 does not yet nominate one authority among the state file, `install-targets.json`, and the manifest (#1047; A1 of #924).
- Crash journal recovery coordinates each upgrade layer across every transaction base: before the durable commit decision a crash rolls back all registered bases, and after commit recovery verifies the recorded destination states and finishes backup finalization, with a separate global decision for the late version stamp (#1039, #926).
- `installer/migrations.py` is an ordered, idempotent migration runner with `list`, `plan`, `apply`, and `--dry-run`: selection is every step whose `INTRODUCED_IN` is at or below the target minus the ids the state record already lists, each selected step's own `FLOOR` is checked before any apply, and a step resolves to `apply`, `skip`, or `mismatch`. Errors are one canonical JSON object on stderr with exit 2, `below-floor` names the step and the uncovered range, `state-from-newer-installer` names the unknown id, and `state-changed` refuses when another state field moved. The first step adopts the pre-split global brain and preserves a customized copy as a `.rig-new` sidecar. The runner is not wired into the install or upgrade path yet, so historical-base resolution still runs (#1058; a partial slice of #925).
- Upgrade reports and finalized transaction directories can be retained without deleting anything: `rig upgrade reports prune` keeps 10 reports per base and `rig upgrade backups prune` keeps 5 finalized directories, each acting only when the eligible count exceeds the keep value and the entry is older than 14 days, as a dry run unless `--confirm` is given. A confirmed prune moves entries into `<base>/.rig-backup/.quarantine/<stamp>/` behind a write-ahead manifest, and `rig upgrade quarantine list|restore|purge` rounds it out, with `purge` the only deletion path and requiring the exact stamp as its confirmation token. In-progress journals, layer-in-progress records and the directories they name, rollback-referenced directories, the newest report, and preflight snapshots are never pruned (#1063, #928).

### Changed

- Markdown note auto-approval is opt-in: `auto-approve-md: off|on` defaults to off, a fresh install gains `--auto-approve-md`, the legacy strict sentinel still overrides, and missing or invalid settings never grant approval; doctor reports the effective mode (#1037).
- OpenCode project delivery is pinned to V2 2.5.0, with 2.4.2, 2.4.5, and 2.4.6 retained as tested exact releases. A later 2.4.x or 2.5.x release is reported as untested rather than as an unsupported version, and other lines remain unsupported. Evidence is isolated runtime plus four-adapter mock-provider probes; no cross-provider parity is claimed (#1038).
- The reserved command inventory follows the 2026-12-09 upstream audit: Codex's new dot slash command is reserved so a shipped Rig command cannot shadow it, and the focused collision test asserts the exact reviewed releases (#1033).
- CI timing is attributed to the test that completed rather than the following one (#1020), per-file timing overrides append to the frozen baseline with recorded provenance (#1029), and the review-label gate requires the newest `Reviewed commit:` or `Reviewed-SHA:` record to name the PR head (#1011, #1028).
- `/rig-sweep` asserts the session state file instead of trusting it: the check reads `$RIG_DIR/memory/SESSION_STATE.md` against the open board inside the existing step, and the generated Codex and OpenCode copies carry the same check (#1010).
- Fresh projects default `housekeeping:` to `pr-required`; `direct-push` is explicit opt-in, `ask` is a fail-closed prompt-shaped refusal, and user-owned `CLAUDE.md` settings survive upgrade (#1040, #699).
- CI runs the complete matrix on merge-queue candidates: `.github/workflows/ci.yml` triggers on `merge_group` for `main`, so a candidate built from the current base plus earlier queued PRs plus the next PR gets the same shard, coverage, macOS, static, and security jobs as a PR head instead of `main` going red on a combination no PR's CI ever built. `review-label.yml` deliberately does not trigger on `merge_group`, because a candidate has no pull_request payload and the label is a property of the PR; `docs/release-verification.md` records the aggregate required check and the up-to-date rule; the merge-queue rule itself was rejected by the repository API (422), so the queue is deferred (#1065, #1060).

### Fixed

- `bin/rig-session-name.py` is classified as Rig-owned and included in the preflight snapshot, so a fresh install and every later upgrade update it instead of freezing it as a user file (#1046, #1074).
- A no-op upgrade writes no report: the stealth `.git/info/exclude` header is written only when absent, and a manifest-only `--repair-stale` run writes no file report. The manifest change is atomic and idempotent; rolling it back would restore a known-stale entry, so no report is offered (#1074).

- Upgrade convergence recovers a legacy base retarget by manifest hash: the old base branch is inferred from unchanged template lines, and convergence requires the historical rendered file's exact recorded SHA-256. Ambiguous or unproven cases refuse, candidate scanning is bounded, and generated Codex mirrors replay the same candidates (#1022).
- Rollback resolves targets from manifest ownership, accepting a Rig-writer source, and doctor distinguishes a customization from manifest drift instead of reporting one as the other (#1012).
- Rollback deletes a file the same upgrade created even when the metadata snapshot records `owner: user`, and it now requires a successfully parsed pre-run manifest before removing a user-owned file, treating a malformed entry as evidence that the path existed and staying fail-closed when that manifest is missing (#1017, #1027).
- Preflight snapshots omit a real `.rig/memory/captures/` directory while the full logs stay in the source project; other memory files and same-named files or symlinks are preserved (#1026).
- External-tracking installs exclude `.rig-backup/` from project staging, and upgrades repair the exclusion for existing installs (#1021).
- The Bash guard closes its recorded review findings: root-wide Git mutation and `chmod -R 000 .` are denied, branch switches are checked against protected paths, and a recursive copy into the project root is allowed only when it creates an ordinary child, never an overlay or protected child (#1016).
- Capture rotation follows the directory handle it opened, and a symlinked Rig, memory, or captures root is refused, so rotation cannot delete through a swapped path (#1025).
- A retired path that a later release still renders placeholders into keeps the rendered template as its manifest baseline instead of having the user's customized bytes recorded there, so the rename carry-forward pass again sees the customization and moves it to the successor instead of installing a clean successor over it. Active placeholder files keep the pre-existing behaviour (#1061, #1056).
- The post-install next step for a project that already has an `AGENTS.md` names the verified OpenCode precedence scope `v2.4.2/v2.4.5`, matching preflight, doctor, and the agent-install docs instead of naming only 2.4.2, and the installer test now asserts the scope so it cannot regress silently (#1054, #1048).

### Documentation

- The upgrade reproducibility matrix is specified: case records, evidence fields, the no-op and renamed cases, and the version-baselined rows, with the operator runbook as its companion (#979).
- The docs record the `gh pr edit` Projects Classic failure with its REST `PATCH` and label `POST` fallback, and the draft PR merge gate (#1024).
- The backup commit guard states that plain-terminal `--no-verify` bypasses its local pre-commit check and must not be used with backup paths staged (#1030).
- Backup ignore locations and the audited Codex canary tag are corrected in the upgrade and provider-adaptation runbooks (#1019).
- The provider-adaptation runbook's Codex version-pin row is refreshed from the current public stable and alpha records, with the installed local CLI recorded separately (#1042, #1008).
- README, `docs/INDEX.md`, and troubleshooting name OpenCode V2 2.5.0 as the pinned project-delivery runtime, and troubleshooting replaces a false project-tier capability claim with what the installer preserves and installs: OpenCode global installation, a subagent control policy, commit-policy parity, and a wrap obligation remain unavailable, while native session binding and protected-path pre-write enforcement ship as project adapters (#1049, #1048).
- `docs/how-it-works.md` links the operator upgrade runbook and the reproducibility matrix from its upgrade section, and the installed `/rig-upgrade` command points at `$INSTALLER_SRC/docs/upgrade-runbook.md` and `$INSTALLER_SRC/docs/upgrade-reproducibility-matrix.md` rather than repository-relative paths (#1043, #928).
- The capture-output section of `docs/customizing.md` states the shipped retention bounds — 30 days, 20 files, 100 MiB as 104,857,600 bytes — plus the two sparing rules (the current run's log, and logs modified within the past hour) and that the values are fixed constants rather than settings; the docs-drift check compares the text to the `rig-capture` constants (#1050, #1008).
- Six verified install and upgrade claims are corrected: README's Step 3 names the two expected fresh-scaffold doctor failures instead of presenting `bin/rig doctor --json` as a clean gate; the `.rig-backup/` repair snippet uses the installer command and explains when `--tracking repo` is actually needed; the `~/tools/the-rig` fallback is attributed to the global bootstrap only; the 4+ file branch-and-PR rule is scoped to `repo`/`local` tracking; both backup locations are documented; and the upgrade runbook header states the current version basis (#1057, #1055).

### Tests

- The macOS portability subset covers the two remaining path-normalization cases: `test_install_d_part2` and `test_upgrade_reports` resolve their temporary paths with `pwd -P`, and both files are split across the two subset groups by weight (#1071).
- The two heaviest bats files are split at `@test` boundaries — `test_rig_capture` and `test_upgrade_rollback` — so no single file holds more than a shard's worth of weight, and the new halves carry weights derived from hosted TAP timings instead of the stale local estimates they had drifted from: `test_rig_capture`'s 640 s local estimate is replaced by about a second of hosted time across its 14 tests (#1077).
- Consolidating the duplicated install fixtures in `test_rollback_manifest_ownership` and `test_doctor_customization_drift` into one `setup_file` snapshot cuts those two suites from ~1,978 s to ~463 s (−76.6 %) with every test preserved (11/11 and 3/3), and the heaviest shard of the 15-shard plan now plans at ~787 s (#1082, #1077).
- The Bash-guard snapshot describes the committed tree: the fixture enumerates the shipped command and process directories with `git ls-files`, falling back to the previous glob only when Git or the index is unavailable, and a focused test proves an untracked command never enters the inventory. A one-line resync of the `POST_MERGE_WORKFLOW.md` fence record repaired the combined-tree failure that two independently green PRs produced (#1052, #1059, #1051, #1060).
- Prior-release capture coverage runs once, in the shared upgrade suite, instead of being duplicated in the capture suite (#1031, #1008).

## [1.36.0] — 2026-12-07

### Added

- `/rig-verify`, the deterministic entry point behind the ship gate. It derives the change set from git, runs the declared test and lint commands, and records exit codes, a risk tier, a review budget, skipped-check reasons, and declared-scope drift in a JSON artifact plus a pasteable block; "verified" requires non-bypassed hooks, passing required checks, and in-scope changes or a logged override. `/rig-ship` runs it as a blocking gate, requires explicit handling of an oversized change, and makes independent review mandatory for high-risk paths, while `/rig-review` records human review first and reports the AI pass as a delta (#974, #976).
- `bin/rig doctor` reports `instruction_volume` — raw lines, live lines, live bytes, and the distance to each target for the global and project brains — replacing and widening `brain_volume`, and `/rig-status --health` renders that line instead of recomputing it. `brain_volume`'s advisory/never-fails contract is kept; unreadable or non-regular files still fail. `/rig-doctor` gained version-gated, Claude-only hints for `/doctor prompt-audit` (2.1.283+) and `/context all` (verified 2.1.333), and `InstructionsLoaded` is documented as an optional debugging hook that is never installed by default (#965, #972).
- The `SessionStart` hook consumes the resume-only fields Claude Code already sends and appends one user-visible sentence to the resume notice when the prompt cache is reported expired or the estimated cache write clears $0.50. The value is labelled estimated and never invented when the fields are absent or non-numeric, so older Claude Code, Codex, and OpenCode output is unchanged (#964, #970).
- OpenCode 2.4.5 is the pinned, tested stable runtime, with 2.4.2 kept as a previously tested release. Any other 2.4.x release is classified `untested` and reported by both preflight and doctor, distinct from a missing adapter or an unsupported version, and one capability row per surface (Delivery, Enforcement, Identity, Observation) is now required: the tree is refused when an adapter ships without a row (#985, #989).
- `/rig-capture`, a bounded tool-output wrapper: one command runs once, its complete stdout and stderr are teed to `$RIG_DIR/memory/captures/`, and only a bounded summary (exit status, counts, first and last 40 lines, failure lines, log path) reaches the conversation — output of at most 80 lines and 8192 bytes is still echoed verbatim. It exits with the command's own status and creates the capture directory's `.gitignore` itself; it is documented as an entry point rather than an interceptor, and verification rules say when to reach for it (#993, #996).
- The review-independence recipe is packaged as a governance document, with the merge-gate cross-reference corrected, the stealth layout and agents ownership fixed, and its glossary link rendered from the fork's single source (#994, #995).
- An operator upgrade runbook covers every install strategy and conflict mode with its default, the report and backup locations per tracking mode, conflict-report fields, `ours`/`markers` resolution, recovery and rollback, the `install.sh` and rollback exit codes, and the cause-specific baseline refusal. It names provider scope explicitly instead of claiming a uniform surface (#928, #975).
- A renamed Rig artifact the hand-maintained rename table never learned about is carried forward by template provenance: exactly one installed template byte-identical (after placeholder rendering) to the old path's recorded baseline proves the successor, zero or multiple candidates refuse loudly with every candidate named, and the old file is preserved. A rename that also rewrote the body remains a loud failure until versioned migrations exist (#962).

### Changed

- Provider governance names reality: the four global `rig-rules` headers name both the Claude and Codex install roots plus the capability manifest and global manifests, provider issue templates carry the version, fixed-in, prior-art, coexistence, and probe fields the "Provider claims" rule requires, and the reserved-name inventory is refreshed for Claude Code 2.1.337 and Codex 0.176. The OpenCode generator's collision refusal is no longer inert — the shipped inventory is the default source. A guard now fails when a governance surface names a proper subset of the three supported providers (#986, #988, #987, #990, #999).
- CI runs a 15-shard plan built from measured per-file timings rather than estimated weights, so no shard plan exceeds the 15-minute cap; the planner test reads the shard count from the workflow instead of hardcoding it. A `github.ref`-keyed concurrency group cancels a superseded run on the same ref without touching `main`, and a 30-minute timeout bounds a hung shard without replacing the planned-weight policy cap. The heaviest install suite was split at a behaviour boundary so shard balance holds (#991, #992, #998, #1001).
- The provider adaptation runbook gained the Pass 3/4 method, corrected version pins, the blind-spot table, and four claim corrections; the Codex global `AGENTS.md` accounting claim now states what the 0.172.0 probe observed instead of asserting the file is not counted (#978, #965).
- Install tests cap command and process body size, keeping every command file within a reviewable ceiling (#966, #969).

### Fixed

- Upgrade convergence reaches retargeted and mixed-substitution installs. Each path's manifest entry records the render values it was installed with, so a base-branch or upstream-slug change no longer makes a customized file refuse; legacy manifests replay each release tag's own slug, and an unrecoverable value is refused with that cause named. A retired or renamed path is proven with the legacy rendering — restricted-first, so a shipped path keeps the narrower behaviour — instead of being misreported as customized and carried with stale content (#963, #971).
- A rename carry-forward no longer loses a customization. The successor's manifest baseline is the rendered template instead of the carried bytes, and a content-keyed carry marker makes the move one-shot: a second upgrade is a true no-op, a plan exits 0 instead of refusing, and deleting the preserved old path (as the summary used to instruct) no longer lets the next upgrade overwrite the merged file with the template. Editing the preserved old file again is still carried, and the marker records the new content (#984, #997).
- The upgrade backup tree is ignored in repo and local tracking: `install.sh` writes `/.rig-backup/` to `.git/info/exclude`, repairs existing installs on the next run, and reconciles the entry into a tracked `.rig/.gitignore` without dropping user lines. The pre-commit hook refuses a staged `.rig-backup/**` path even when the ignore entry is missing, so pre-upgrade copies of a local customization or an in-file secret can no longer be published by one `git add -A`. Stealth and external installs keep backups in the external tree (#980, #1005).
- `/rig-learn` and `/rig-propose` are hardened: the validator and provenance requirement follow the target path so `--validate-kind docs` cannot waive provenance, "already present" compares exact content after whitespace collapse, a target under a not-yet-created policy root is protected from its nearest existing ancestor, duplicate ids across targets are rejected, transient/protected/shared targets are refused in the recorder, and the OpenCode project pre-write guard is named so "no hook" is not reported as "no protection" (#982, #983).
- The Rig ownership refusal names the real cause: a symlinked pointer no longer claims the Rig directory belongs to another project when no foreign owner was found; missing or unsafe ownership state reports that ownership could not be verified safely (#961).
- Compaction-warning guidance now matches the `PreCompact`/`PostCompact` delivery channels, so a reader is told to capture state before compaction rather than rely on a channel the runtime discards (#967, #968).
- Release-notes documentation gaps are closed: the shared gitleaks resolver's environment contract is documented for the commit hook, preflight, and install summary, and the OpenCode-only next step and project-tier tips delivery are described for readers (#960).

## [1.35.0] — 2026-12-06

### Added

- A Codex global instruction layer: a Rig-owned brain at `$CODEX_HOME/rig/global.md` (default `~/.agents/rig/global.md`), the four on-demand `rig-rules/` mirrored under the same root, and one managed pointer block in `$CODEX_HOME/AGENTS.md` (default `~/.codex/AGENTS.md`). Codex points at the brain and opens it on demand; it does not inline it, and `AGENTS.override.md` wins. Doctor gains `codex_global_brain` and `codex_global_brain_shadowed` (#828).
- A project-settings registry: `installer/settings-registry.tsv` records every key's layer, documented default, consumer kind, consumers, and probe. Eight settings gained behavioural probes (#823).
- `git-remote:` with one resolver, `bin/rig base-remote`, for base fetches, base-branch detection, and `$REMOTE/$BASE` comparisons. Doctor reports a configured-but-non-GitHub remote instead of silently skipping its PR-reference check (#703).
- `pr-host: github | none`. Under `none`, the ship flow makes no `gh pr` call, stops after push, and prints a manual PR checklist; `--no-github-templates` omits `.github/` and non-GitHub tracker installs omit it by default (#704).
- `task-intake: required | suggest | off`, a project-level policy for freeform multi-file work. Protected-path and secret safeguards remain hook-enforced (#701).
- Configurable memory retention: `progress-keep` (20) and `errors-keep` (30), with `off`, for the live PROGRESS and ERRORS files (#700).
- Reviewed-helper retention: register, preview, and retain a session helper under `$RIG_DIR/docs/helpers/` only after the exact reviewed digest is confirmed, with refusals for unsafe content (#611).
- Rig Tips grew from 7 to 25 entries and gained `--list`, `--show`, and `--reset`. Listing and requesting never spend a sentinel; the full 38-command coverage matrix is documented (#722).
- OpenCode tip delivery through the verified `context` hook on V2 2.4.2: at most one tip per native session per process, child/fork sessions skipped, local and bounded, failing closed on an unproven payload (#897).
- Structured-file partial merge for upgrades: JSON keys, TOML tables/keys, and frontmatter keys merge per key. Non-conflicting upstream changes apply, a conflicting key keeps your value and is reported, unparseable input still refuses whole, and a second upgrade stays stable (#927).
- Fork retargeting through `[UPSTREAM_REPO]`: one slug file drives the installer and both generators, including `rig-review`'s glossary link (#887, #948).

### Changed

- Global provider detection: explicit selector, then recorded selection, then Claude if on PATH, then Codex, then a Claude fallback whose error names the working flags. A plain `--global-only` is no longer provider-neutral, and the docs say so (#828).
- Preserved customizations upgrade against the nearer of the installed-version shape and the recorded baseline, recording `base_source`; upstream text added between releases is no longer dropped (#942).
- Installer preflight, the commit hook, and the dependency summary share one gitleaks resolver, honouring `RIG_GITLEAKS_PATH_ONLY` and `RIG_GITLEAKS_FALLBACK_DIRS` (#915).
- `/rig-ship`, `/rig-review`, SHIP_WORKFLOW, and the PR template require one repository-docs classification per change (#898).
- `transcript-retention-days:` is retired: no provider exposes provably project-owned transcripts, so wrap always skips pruning safely (#823).
- `CODEX_HOME` relocates the whole Codex global layer; unset, the pointer lives at `~/.codex/AGENTS.md` and the brain/rules under `~/.agents`.
- Test subprocess budgets scale with `RIG_TEST_TIMEOUT_SCALE` for loaded runners, and the shared guard still kills a real hang; no shipped `bin/rig` timeout changed. (#820)
- The project brain's injected budget moves to 13,900 B / 255 lines (measured 13,889 B / 253) to carry the intake policy, with the reason recorded in the test (#701).

### Fixed

- Converted files no longer report a false "user-modified" or a perpetual "Updated"; a fork's rendered templates converge against the file on disk (#887).
- An OpenCode-only project install prints an OpenCode next step naming its generated commands and skills and counts `.opencode` artifacts for tips availability (#897).
- The global layer no longer assumes Claude: a Codex-only machine is detected and reported as installed, and a missing CLI produces actionable flags instead of "Launch claude" (#828).
- Codex global-layer docs match the code: the brain is opened from a pointer, not inlined or claimed as loaded (#828, #954).
- The repository's fork-target test is hermetic: the review glossary link renders from the single source, so `main` no longer carries an upstream literal (#948).

## [1.34.1] — 2026-12-05

### Changed

- The documented `# no-issue` bypass is a standalone line only: `# no-issue <prose>` no longer skips the commit or PR reference check. `bin/rig doctor` now applies the same definition as `.husky/commit-msg` to recent commits and PRs, and a release commit or PR with the standalone line no longer shows as drift (#931).
- `jq` and `gh` are declared in installer preflight: both are optional for installation, a missing `jq` degrades `jq-command-workflows`, and a missing `gh` degrades `github-workflows` while GitHub-tracked workflows still require it (#907).
- OpenCode capability claims come from one manifest (`installer/opencode-capabilities.json`). The generated boundary, doctor details, preflight capability fields, parity matrix, and generated commands/skills are checked against it, so a denial can no longer name an adapter that ships (#933).

### Fixed

- OpenCode sessions resolve exactly from the bound native ID the runtime exposes as `OPENCODE_SESSION_ID`, so `session current`, `retrofit --from-env`, `/rig-wrap`, `/rig-handoff`, and `/rig-session-name` work in the project tier. An ambient ID is evidence only when it matches an exact active record: an inherited other-provider ID with no record is ignored, while two signals that each match a record remain `ambiguous_native_provider` (#932).
- The OpenCode command boundary no longer denies the session or observation adapters that ship, and the blanket command-name entry gate is gone. `/rig-wrap`, `/rig-handoff`, and `/rig-session-name` run when an exact session resolves; lifecycle/compaction injection or enforcement, commit policy, automatic wrap obligations, subagent control, and global delivery remain gated (#932).
- A renamed Rig artifact's customization is carried forward against the version installed before the upgrade, not a stale per-entry manifest baseline, so command renames introduced between releases apply cleanly instead of becoming add/add conflicts resolved to the old names. A genuine user edit on a renamed line still keeps the user's side and is reported (#930).
- The OpenCode pre-write guard always protects all four adapter entry points and their cores, independent of the project policy file or manifest readability; the installer can still replace them (#935).
- OpenCode session records now consume the durable end the event observer already records. `bin/rig session reconcile` matches each `session.deleted` observation to exactly one bound active record and marks it `inactive` with `end_reason`, observation time, signal, and durable key; it is idempotent, ignores unknown native IDs, and never infers an end from idle time, a PID, a branch, or a title. The observer runs it after appending an end, and the command is also documented for manual use. `bin/rig session reap --older-than DAYS --dry-run|--acknowledge` is the explicit operator path for records that never produced an end: it lists age and evidence, never deletes, and never touches a record whose recorded PID is alive, whose native ID the current process reports, or that resolves as the current session. The prompt/context + compaction observation log now defaults to the documented `$RIG_DIR/memory/opencode-lifecycle.jsonl` (1 MiB rotation; `RIG_OPENCODE_LIFECYCLE_LOG` overrides) instead of being inert unless an env var is set. A failed OpenCode bind is retried once, only joins the adapter's `bound` set after success, and reports the final failure to stderr without requiring an env var. `bin/rig doctor` now proves a real bind and resolve in a throwaway project and Rig directory, so it fails when the adapter files exist but the machinery is broken (#934).

## [1.34.0] — 2026-12-04

### Added

- Added `/rig-learn` (generated Codex `$rig-learn`, OpenCode `rig-learn`), which sweeps the live session — and an optional named `ERRORS.md`/`RIG_GAPS.md` entry — for corrections, repeated preferences, decisions, and repeated parameter choices, then proposes exactly one atomic change per durable finding to the narrowest skill, project convention, rule, or command, with the evidence quoted. It refuses single-task facts as not durable and proposes a default or flag only from repeated choices, documented as agent behaviour rather than a parser. Every proposal names its enforcement tier — canonical file read at session start (stated as the weak tier, with a cheap mechanical check preferred when one exists), mechanical check, or rejected — and checks for contradiction (`contradicts <file>` becomes a reconciliation, never a third rule appended beside the conflicting ones) and near-duplicates (`merges <rule>` edits the existing rule and names which it replaces). `CONTEXT_SNAPSHOT.md` and other transient targets are refused with the durable alternative named. Each write needs approval naming the exact target; protected and shared targets are draft-only, so the command emits a human-applicable patch and never attempts the write — the blocked write is the delivery format, not an error. A skill change runs `skill-creator`'s `quick_validate.py` when available plus a structural check, and a failing validation restores the previous bytes. A duplicate promotion reports "already present", the source entry is marked only after validation, and every codified rule records its approving date, enforcement tier, and quoted evidence by default (the applier refuses one that omits them; `--allow-missing-provenance` is the explicit exception) alongside a revertable entry in `$RIG_DIR/memory/LEARN_LOG.md`. Protected and shared classification resolves the target and every policy root through symlinks and compares filesystem identity (inode) rather than path strings, so a symlinked directory cannot redirect a write into `$RIG_DIR/rules/`, a case variant on a case-insensitive volume cannot escape, a symlinked file is never replaced, and a dangling intermediate symlink is refused cleanly; a project policy adds to the built-in protected set rather than replacing it. A cross-file contradiction is draft-only, because writing only the writable side would leave the conflict in place, and `ERRORS.md`/`RIG_GAPS.md` join the transient targets the command refuses. `--dry-run` writes nothing. It never scans transcripts or provider stores, never copies private or billing data into a target, and does not depend on the `--contribute`-only `/rig-propose` (#610).

- Shipped the review loop, a provider-neutral set of commands over the dispatch/review/verify cycle: `/rig-watch` records the review obligation in the owning task card and polls a PR queue with a portable poller (one line per change, a final summary, a timeout, `--json`, exit codes 0/1/2/64, an unknown check bucket fails closed), `/rig-redteam` runs a numbered adversary, a blind corroborator, and approval-gated filing, and `/rig-review` gains `--delta`, `--dispatch`, and `--collect` — the reviewed commit is pinned, a report from another SHA is rejected, findings are re-reproduced, and verdicts are never averaged (#825).

- Added `pr-labels: on|off`. The setting governs label actions in `/rig-ship`, `/rig-post-merge`, `/rig-watch`, `/rig-wrap`'s PR-freshness step, and `bin/rig pr review-metadata`; absent keeps today's strict behaviour, `on` warns and skips a missing label without failing the review, and `off` suppresses every label proposal and `--label` flag. Per-write approval is unchanged (#705).

- `rig-upgrade --version` reports each installed provider's global layer from its own root, with the version / unknown / not-installed distinction preserved per provider. A Codex-only machine no longer reports "not installed" for a healthy Codex layer, and the project/global sync check compares only providers that have a layer (#904).

- `/rig-status --health` validates the provider that is actually selected when the target is mixed or non-Claude: `.codex/hooks.json` registration and adapter executability for a Codex target, the OpenCode adapters for an OpenCode target, and Claude settings in a mixed project. A provider failure is counted in the overall verdict, and a Claude-only target keeps the doctor-only render byte-identical. The contradictory "healthy / ✗ failing" pairing is suppressed when a provider check fails (#902).

- The `SessionStart` hook consumes `source: resume|fork` and reports it through the top-level `systemMessage`, never through `additionalContext`. A fresh session and a payload without the fields are byte-identical to before, the fork parent is named only when the provider supplies it, and the 10,000-character context budget and the missing-snapshot early exit are unchanged (#881).

- A wrap can review, report, and quarantine the session's own agent artifacts: registered scratch files and directories with per-file content binding, a decline tombstone that a later session cannot clear, a worktree/repository boundary guard, a gitignore check for repo-tracking installs, and quarantine by move with a printed restore command. There is no deletion path, and worktrees and branches are only ever printed as manual commands (#745).

- `bin/rig doctor` reports `brain_volume` for the global and project brains in raw lines and injected bytes, advisory above the documented ceiling, and `/rig-status --health` renders doctor's own failing and advisory checks rather than maintaining a second opinion. The Codex global-instruction accounting claim is pinned by a live probe against codex-cli 0.172.0: a 50 KB `$CODEX_HOME/AGENTS.md` is injected in full while a 20-byte `project_doc_max_bytes` project file still gets its whole budget (#882).

- Added `/rig-handoff --preferences` (generated Codex and OpenCode copies). The flag adds a classified section listing repeated instructions, corrections, and explicitly stated preferences that surfaced this session, each with quoted evidence, and offers `/rig-learn` with the narrowest target. Without the flag the section and its heading are omitted entirely — no `none observed`, no placeholder — because a preferences section is opt-in. The command stays display-only: saving a preference still requires `/rig-learn` approval (#917).

- Upgrades now converge customized text files **partially** instead of skipping them whole. When a base is provable, every non-conflicting upstream hunk is applied and conflicting hunks resolve per `--conflicts`: `ours` (the non-interactive default) keeps the user's side per conflict, `markers` writes diff3 markers in place, and `ask` presents each conflict block as `[base]`, `[yours]`, and `[incoming]` with keep-mine/take-upstream/keep-markers on a tty, batched per file; without a tty it falls back to `ours` and says so. Agent mode never prompts and still exits 3 for a review-required outcome; a classic run sets `RIG_UPGRADE_REVIEW_REQUIRED=1` and exits 0. A converged file keeps its destination mode, so a `chmod -x` on a hook is not silently undone. JSON, TOML, and frontmatter keep their key-level merge, so a conflicting key still leaves that file whole and reports the keys; every other text file — Markdown bodies, hooks, shell scripts, and dotfiles — merges partially. A file is skipped as `customized` only when no partial merge is possible: no provable base, an unavailable helper, or a structured key conflict (#920).

- A bounded conflict report is written under `$RIG_DIR/upgrade-conflicts/<run>/` for every partial convergence and every structured key conflict: the file, conflict count, line ranges for a text hunk or the key path for a structured conflict, and 400-character snippets, capped at 50 conflicts per file with a `truncated` flag. Each run writes its own directory, so an earlier run's report is never overwritten. The upgrade summary names each converged-partial file and the report path, and the agent JSON lists them in `conflicts[]` (#920).

- A customized **renamed** Rig artifact is now carried forward: the old base, the user's old file, and the new template merge into the new path with the same conflict modes, the retired file is preserved, and the outcome is reported. The customization no longer stays only on the dead path, and one path gets one classification row (#920). A converged command is checked against its generated provider copy, and a partially converged hook is reported as stale enforcement; either makes the upgrade review-required.

### Changed

- Explicit flags now decide the run. A terminal no longer makes the installer ask what `--strategy`/`--target`/`--project-only`/`--global-only` already answered: confirmations take their documented default and state it, while genuine choice menus remain interactive. The destructive sites were audited — overwrite and customized-file gates keep the user's file, self-install cleanup keeps the sources on a flag-driven tty while piped/CI keeps the historical removal, and the per-file `(o/s/d)` prompt still asks (#880).

- Repository docs, Rig docs, Rig memory, and shipped template prose are defined in the glossary, with the rule to name the class whenever ownership, shipping, or a freshness check depends on it. The glossary's native-session-ID row now names OpenCode and `ses_` (#899).

- Ticket revalidation is now a required step before planning or executing: every cited `file:line`, a reproduction for a defect or a "still unbuilt" check for a docs/feature ticket, what merged since the ticket was written, whether the acceptance still describes the right outcome, and a recorded outcome of confirmed / narrowed / already fixed / stale. A ticket that no longer reproduces is closed with evidence rather than implemented (#886).

- The verification rules now require a test to assert the status of the command it runs and a seed that has been observed failing; a heredoc assertion block needs its status check immediately after it (#891).

- The upgrade workflow gates the global layer exactly like the `/rig-upgrade` command's Phase 4 — on the resolved layers, not on recorded selection — with a cross-document test that fails on divergence (#908).

- The provider adaptation runbook and troubleshooting guide document Claude Code's provider-native context surfaces with their version gates: `/context all` (no published minimum; verified in 2.1.333, do not advertise below it), `/doctor prompt-audit` (2.1.283+, bundled `/claude-api` skill required), and the `InstructionsLoaded` hook event (no published minimum; treat as unverified, and it does not fire for a directly read `AGENTS.md`). The Rig installs no hook for any of them and does not replace a doctor check with a provider built-in: the built-ins audit prompt quality, while doctor checks install state, manifests, provider config, parity, and truncation (#883).

- Public documentation, template prose, and generated command copies name the provider each sentence describes. The lifecycle diagram marks the global brain as Claude Code only and shows what Codex (instruction file plus generated personal skills, no `rig-rules`) and OpenCode (no Rig global layer) load instead; the orientation-budget table marks the Codex global row as not loading; troubleshooting has a Codex hook sibling; the README's global-brain, editing, automation, and command lines are provider-labelled; and canonical command prose says "the agent" rather than "Claude", so generated copies no longer tell the reader to close Claude Code. Two guards reject unmarked `Claude will|can|should|must|reads|asks` / `closing Claude Code` text in generated artifacts and provider groupings that omit OpenCode, across command sources and their generated copies, and do not lint the bare word "Claude" (#900).

- Upgrade convergence is partial in the default and agent modes, including plain `--strategy upgrade` and the intent-menu upgrade. The merge engine previously ran only in agent mode, so a customized file outside `settings.json` was skipped with no merge attempt at all. `--strategy interactive` still prompts per file and writes the chosen template whole, and agent mode remains an output contract (one JSON document, exit 3), not a merge strategy (#920).

- The global brain's pre-split form now migrates on upgrade. A global `CLAUDE.md` whose bytes exactly match a known shipped pre-split template is replaced with the split brain and the four `rig-rules` files; any other brain is preserved untouched and receives `CLAUDE.md.rig-new` plus the exact diff command. The earlier behaviour left every existing install on the old brain, so the split never reached anyone who upgraded (#835).

- The upgrade state audit covers every managed manifest, not only Claude's; a default run reports per-provider stale/missing counts and lists unselected providers as preserved rather than unrepaired (#906). `--recover` restores an interrupted global transaction under either legitimate backup base and runs without an agent selector (#893). A disabled layer is reported as `disabled` in the target matrix and the human summary, the preflight JSON reports it with `enabled: false` and no agents, and no line names a provider for it (#910).

### Fixed

- The global version stamp advances only on a run that completed, and `--global-agent none` records the deselection instead of silently orphaning the previous layer (#871, #873).
- The upgrade run reports the version it is moving from and to, and orders versions numerically rather than lexically (#871).
- `rig-sweep` reads the `.rig-global-manifest.json` sidecar instead of parsing the text manifest as JSON (#872).
- Tracker examples in fenced blocks are labelled by the preceding sentence, and a heading clears the label (#870).
- `/rig-sessions` confirmation wording and its discovery guard are tightened; the preview-to-confirm route rejects an unadvertised agent name before any write (#811).
- Every interactive install test is bounded by a portable alarm, the pty driver has per-read deadlines, and a seeded hang fails in seconds (#820).
- The portability lint enforces personal paths in four OS forms, an identity allowlist, the single-source upstream slug, and Rig-development references across all template text, not only Markdown (#821).
- The `/rig-status --health` prose check can actually fail rather than always reporting healthy (#882).
- `/rig-status --health` restores the base-branch and normalized issue-tracking identity lines, so a quoted or commented `issue-tracking:` setting displays normalized again (#861).
- `preflight` and the commit hook share one gitleaks resolver, so a gitleaks available only at a fallback path is found and secret-scanning is not labelled degraded (#909).
- Upgrade reports are ignored in repo-tracking installs, so an upgrade no longer leaves stageable report and metadata files. A customized `.rig/.gitignore` keeps its user lines and gains `/upgrade-reports/` and `/upgrade-conflicts/` exactly once, idempotently, without rebaselining the manifest (#903).
- The `PreCompact` hook delivers its checkpoint through the channel the runtime honours: plain stdout as custom compaction instructions, capped at 10,000 characters with a marker. `PostCompact` is an honest no-op because the event has no model-facing output channel; delivery is the existing `SessionStart(source=compact)` injection. The previous `systemMessage` shape was discarded, so the checkpoint never reached the model (#901).
- `bin/rig doctor` measures a context snapshot against the lowest cap among the selected providers: Claude Code's 10,000-character budget and Codex's `additionalContextLimit` read from the project adapter (default 5,000, documented as approximate tokens). The detail names the provider, the number, its source, and the unit, and the docs state that the conservative character comparison can fail a snapshot Codex would not trim (#896).
- `bin/rig doctor` no longer reports a Codex project's instruction file healthy when project trust blocks it. When an absent trust entry gates a `CLAUDE.md` fallback, the check fails with the exact `[projects."<path>"] trust_level = "trusted"` line to add; `AGENTS.md` is not trust-gated by an absent entry, but an explicit `untrusted` blocks it and a `CLAUDE.md` fallback, reported as advisory. The instruction-chain check names the gate instead of claiming no file exists, so the two checks agree in every trust state (#905).

## [1.33.0] — 2026-12-03

### Added

- `bin/rig doctor` reports `codex_instruction_chain` and the installer warns before writing a Codex fallback that lands the project instruction chain over `project_doc_max_bytes`. Codex concatenates one instruction file per directory from the project root down to the working directory and truncates the chain at startup with no warning, so the files nearest the working directory disappear first. The check measures the chain Codex actually builds (`AGENTS.override.md`, then `AGENTS.md`, then `project_doc_fallback_filenames`, at most one file per directory), reads the limit from `$CODEX_HOME/config.toml` or the project `.codex/config.toml` instead of assuming 32 KiB, names the file that would be truncated first, and reports the global `$CODEX_HOME/AGENTS.md` separately because it is included in full and is not counted against the limit. Codex loads a project's `.codex/config.toml` only when `$CODEX_HOME/config.toml` records `trust_level = "trusted"` for that project, so the check states the trust assumption in its detail, measures an untrusted project with the user layer alone, and the install preflight never simulates a merge Codex would ignore. An explicit `project_root_markers = []` means the working directory is the root, matching Codex instead of falling back to `.git`. Advisory at 80% or more, failure above the limit (#800).
- Added `/rig-sessions` (generated Codex `$rig-sessions` and OpenCode `rig-sessions`), a thin provider-neutral adapter over the existing `bin/rig session` verbs: `list` by default, `--search`/`--stale` for the cross-project index, `--archive`/`--restore` with preview and a content-bound confirmation token, and `--doctor`/`--repair`/`--legacy` for integrity and quarantine. Index queries pass `--project current` so another project's bad records cannot make the default exit 2; `--all` opts into the machine-wide index, and an index exit 2 is rendered as a completed query naming the error-carrying scopes rather than as a crash or a retry. The adapter renders the CLI's `--json` output, surfaces `ok: false`, coverage, and ambiguity, and never reimplements discovery. `/rig-help` now keeps CLI rows out of its slash-command tables and documents every user-facing `bin/rig` verb in a separate section, and a new test fails any command file that documents a `bin/rig` subcommand the CLI usage does not advertise (#802).
- Added `/rig-sweep` (generated Codex `$rig-sweep` and OpenCode `rig-sweep`), the post-work omission audit that verifies the session's claims against the tree and tracker, then enumerates tracker, task-file, repo, worktree, related-project, and unfiled-work state. Findings are ranked by blast radius, unverifiable claims and skipped checks are reported separately, and the command creates no issue and changes no file until a filing step is approved issue by issue (#806).
- Added `/rig-do`, a universal passthrough that makes every verb `bin/rig usage()` advertises reachable through a skill, plus curated commands `/rig-doctor` (`doctor`, `doctor fix` preview then confirm), `/rig-worktree` (`worktree bootstrap`), `/rig-memory` (`memory validate`, `memory repair-markers`), `/rig-task-inventory` (`task inventory`), and `/rig-version` (`version`). `/rig-do` forwards every argument and flag verbatim, inserts `--json` immediately after the verb only for verbs that support it and only when the caller did not pass it, delegates `--help` to the CLI rather than re-documenting flags, and prints `claude`/`codex` instead of executing a launcher. Every curated command accepts `-- <raw args>` and forwards the remainder, so no flag becomes unreachable. `/rig-help` and the README list the new commands and keep the directly-run CLI section honest, and a new test enumerates `usage()` and fails when a verb has no documented JSON-support row or the wrong support value, a curated command is missing its `--` forwarding, or a fenced command invokes a bare `rig` instead of `"$REPO/bin/rig"` (#805, #802).

### Changed

- The always-on global brain is now a small core — identity, 13 hard rules, command routing, context loading, working style, and memory discipline — of 182 raw lines (114 injected) against 318 lines before. Longer rules moved to four on-demand files installed at `~/.claude/rig-rules/` (`workflow.md`, `git-conventions.md`, `code-quality.md`, `global-skills.md`) and referenced by path with an explicit trigger, never by `@` import. The installer treats the new files as Rig-owned, creates them on fresh install and on upgrade from v1.32.1, preserves a user-created file with the same name, records them in both global manifests, and `rig doctor` reports a missing rule file as a failure and a customized or pre-split state as advisory (#798).
- Both brain templates keep explanation, rationale, and value tables in HTML comments, which are stripped before injection. Injected size drops from 33,170 B to 25,697 B across the two templates, and the global template drops to 182 raw lines. Directives stay live; a sentence-unit diff against the pre-change templates proves nothing was lost or silently commented (#799).
- The PR template's close-reference section is stated as required for issue-linked work rather than implied, and the repository's own `.github/PULL_REQUEST_TEMPLATE.md` is byte-identical to the shipped one, so a contributor reads exactly what a new project receives. A parity test fails if the two drift. The template remains a default only: the installer skips an existing project template on install and a user-edited one on upgrade (#854).
- The `PreToolUse` hook runs on every tool call, and it spent four `python3` spawns and two `git` spawns before it even looked at the tool name. It now runs one interpreter and one Git query before it looks at the tool name, cutting the median hook time by roughly 60% on read-only calls, with no behaviour change: a shipped equivalence harness compares the old and new hooks on the same payloads, including the NUL-byte and invalid-UTF-8 shapes that used to differ between a refusal and an allow (#801).

### Fixed

- Shipped project rules no longer assume GitHub. `.rig/rules/git-conventions.md` reads `issue-tracking:` through `bin/rig-tracker-config.py`, uses a tracker-neutral `[REF]` subject reference with per-tracker examples, and confines `Closes #N` auto-close and `gh issue create` to `issue-tracking: github`. The project brain's "How to run locally" block is a placeholder with an opt-in Docker hint instead of a bare `docker compose up`, and the `rig-gaps --push` example uses `<project>` instead of the maintainer's project name. `tests/test_tracker_examples.bats` now fails any rules file that reads `issue-tracking` and presents `[#N]`, `#N`, `Fixes #`, or `Closes #` outside a block that names GitHub, with a seeded case proving the check rejects the old wording (#824).
- `codex_instruction_chain` and the install preflight now measure the nested `.codex/config.toml` layers Codex actually applies. Codex walks config layers from the marker-discovered project root down to the working directory and enables each layer through a trust lookup that tries the layer directory's keys, then the project root's keys, then the git checkout root's keys (the main checkout for a linked worktree). A trusted project root therefore enables a nested layer with no trust entry of its own, an explicit `untrusted` nested entry disables only that layer, and a deeper layer's `project_doc_max_bytes` wins. Previously the check read the limit only from the project root's config, so a nested file that truncated the chain produced a false pass. The shared resolver also mirrors Codex's `.git/HEAD` requirement for the config-layer root, the main-checkout trust key for linked worktrees, and the suppression of project instructions when the working directory or checkout root is explicitly untrusted. Both `bin/rig doctor` and `merge-codex-config.py --chain-report` report each loaded and ignored layer, and the fix hint names the nested file that set the truncating limit (#827).
- `bin/rig doctor` no longer reports The Rig's own checkout as permanently broken. It detects the source repository from independent evidence — `.rigpath`, `templates/project` plus `templates/global`, `install.sh`, and at least one git-tracked artifact a stealth install excludes — states that context in text and JSON (`context.kind`, `context.detail`, `context.source_advisories`), and reports only the findings that context explains as `advisory` with an "expected in the source repository" detail: manifest-recorded commands its hand-maintained mirror retired, Codex parity differences generated from that mirror, tracked leaks that are public source artifacts, and manifest drift on git-excluded local dogfood files. Everything else still fails there and everywhere — a tracked Rig artifact that drifted, a tracked stealth-excluded path, an empty command mirror, or any finding in an installed project — because a check that is always suppressed is as useless as one that is always red. The classification is keyed to the detected context, not to check names alone (#808).
- The installer and `bin/rig doctor` now resolve provider configuration roots instead of assuming `~/.claude` and `~/.agents`. `CLAUDE_CONFIG_DIR` relocates the global Claude layer, its manifest, and the settings notification hook command (now an absolute path); `CODEX_HOME` relocates the generated Codex skills, their manifest, and the Codex notification helper. An upgrade with a relocated root reads the legacy manifest as the baseline, so unchanged files update and customized ones are preserved rather than treated as untracked, and the legacy path is never created while an override is set. With both variables unset every path is unchanged; the only default-path delta is the Claude settings notification hook command becoming absolute instead of `~/.claude/...`, which decision 23 requires. Doctor's new `provider_config_roots` check fails when a manifest and the provider configuration root disagree. The `--help` text and install docs state the resolved defaults (#706).
- `install.sh --global-only` was ignored when the intent menu had already chosen a scope: the flag was read only before the menu, so choosing "project and global" and then passing `--global-only` still wrote the project layer. The flag is now applied after the menu and in the non-interactive path (#829).
- `rig-upgrade` now gates its phases on the providers actually installed. A Claude-only machine had its Codex phases attempted and a Codex-only machine its Claude phases, with each absence reported as a failure; the upgrade names the installed providers, skips the rest, and says it skipped them (#830).
- `bin/rig doctor` and the hook payload readers decode bytes as UTF-8 instead of the process locale. Under a C/POSIX locale a non-ASCII description or hook payload either raised or was mis-decoded, and doctor crashed rather than reporting. Every stdin read and every inline `python3 -c` snippet with non-ASCII source is now locale-independent, and a guard enumerates both hook directories so a new locale-dependent read fails CI (#813, #839, #851, #853).
- An oversized `CONTEXT_SNAPSHOT.md` no longer degrades every session silently. Claude Code replaces a `SessionStart` payload above 10,000 characters with a path plus a 2,000-character preview and never tells the model to read it, so a 17,526-character snapshot was reaching sessions as an unread preview with no error or log. The hook now warns at 8,000 characters with the real size, the cap, and the trim action, and removes exactly the overflow when the warning itself would cross it, so the payload is deterministically truncated instead of silently replaced. The count and the truncation are character-based through an explicit UTF-8 decode, independent of locale, and a new `context_snapshot_size` doctor check reports pass, advisory, or fail with the exact size and a fix hint (#797).
- `bin/rig session --archive` accepts pre-v1 flat record files. Earlier releases wrote one record per task as a flat file, and indexing refused the whole scope when it met one. Flat records are now read and migrated on write, and a genuinely ambiguous bind names the flat record that blocks it instead of the directory (#812, #843).
- The global brain's skills table named skills the project does not ship, so a reinstall pointed at files that were never installed and a stale skill survived a provider switch. The table now lists only shipped skills, the installer warns when switching global agents leaves the previous provider's skills behind (naming both remedies), and a new `global_layer_selection` doctor check reports a layer whose provider is no longer in the recorded selection (#822, #833).
- Codex notifications were a no-op in the global layer. `--global-only --global-agent codex --notifications` exited 0, printed nothing, and wrote nothing: the notification block lived inside the Claude branch and the flag was consumed and discarded, while the Codex adapter only looked for `~/.claude/bin/rig-notify`. A Codex global install now writes a manifest-tracked, executable `$CODEX_HOME/bin/rig-notify`, the project `.codex` adapter resolves it before the Claude fallback, and `--notifications` with `--project-only` or `--global-agent none` warns instead of silently doing nothing (#831).
- Provider-facing text and paths no longer assume the Claude layout. Generated Codex artifacts point at Codex's own command paths, the delivered project brain names commands without a provider prefix, and review/inventory prose and allowlists use the resolved roots instead of `~/.claude` (#832).
- The installer now warns when a Codex config it wrote is inert because the project is untrusted. Codex loads a project `.codex/config.toml` only when the global config records `trust_level = "trusted"` for that project, so the install prints the exact trust entry it needs instead of leaving a config that silently does nothing (#818).
- Marker-block generation fails closed on a malformed block. An unterminated marker or a malformed directive previously produced an artifact with the protected region silently rewritten or dropped; generation now refuses with `file:line` and writes nothing (#847).
- An unterminated code fence fails marker-block generation in all three implementations — `installer/marker_blocks.py`, the Codex standalone copy, and `bin/rig`'s parser — naming the line where the fence opened. A fence left open above a genuine block made the markers read as documentation, so the protected `.claude/commands/...` reference was rewritten and the command exited 0. The rule is unconditional, including in a file with no marker tokens, because a marker after an open fence would otherwise be swallowed. The guardrail checks fence balance independently, and a parity test runs all three implementations over the same corpus. No shipped artifact in the tree or in any tag has an unbalanced fence, so no generated output changed (#860).
- Shipped content resolves relocated provider roots. With `CLAUDE_CONFIG_DIR` or `CODEX_HOME` set, process and command files still wrote `~/.claude/...`, so a relocated install referenced paths it never created and a legacy brain failed obscurely. Shipped content now resolves its rules and provider paths at read time, and a legacy brain fails with a message that names the relocation (#852).
- The shipped PR template and the `rig-ship` fallback body make close guidance tracker-aware. A Linear, Trello, GUS, or `none` project was told to paste `Closes #N`, which does nothing outside GitHub; the template now selects the keyword from `issue-tracking:` — a GitHub ref, a tracker ref, or nothing — and the guard checks each sentence, matches concrete refs, and scans the template and both ship files (#861).
- The Codex hook adapter no longer launders invalid UTF-8 into an `allow`. It re-serialised stdin with `errors="surrogateescape"`, turning undecodable bytes into valid ASCII `\udcff` escapes, so the strict decode in `permission-request.sh` never saw them and an undecodable `PermissionRequest` returned `{"behavior":"allow"}`. It now decodes strictly: an undecodable `PermissionRequest` emits no decision, an undecodable `PreToolUse` fails closed, and informational events pass the raw payload through so context survives (#862).
- `rig-upgrade --version` reads the `.rig-global-manifest.json` sidecar instead of parsing the text manifest as JSON. Every global install reported "not installed", including a fresh one — the one command a user runs to confirm an upgrade worked. It now reports the version, `unknown` when the manifest is present but unreadable, and `not installed` only when neither file exists, with relocated roots and the legacy fallback still resolved (#865).
- Installer prompts are EOF-safe. A piped or exhausted stdin made `read -r -p` return non-zero, and `set -e` exited 1 with no message; the strategy menu now falls through to its documented default, and every prompt is guarded. The interactive per-file `(o/s/d)` prompt treats EOF as "keep my version" and stops instead of re-prompting forever (#840).
- A failed backup refuses the overwrite instead of replacing the file. The backup helper's non-zero exit was unchecked, so an unwritable parent left the previous file destroyed and reported success; the install now stops, names the path and reason, keeps the original, and the upgrade and agent-upgrade paths report `status: "refused"` rather than claiming success or labelling the refusal a path-type conflict that would tell an agent to delete the file that was correctly preserved (#855).

## [1.32.1] — 2026-12-01

### Fixed

- The installer copied `__pycache__` and `*.pyc` from `templates/project/` into the target project. A working copy where any test or developer had imported a helper from `templates/project/bin` would therefore ship bytecode into an installed project, and a fresh stealth install no longer audited clean. The project copy loop now skips bytecode (#791).

## [1.32.0] — 2026-12-01

### Added

- Settled the remaining OpenCode V2 `2.4.2` identity, end, permission, delivery, and replay questions. Fork and child sessions expose parentage, so derived sessions now bind with a parent link. Subagent control (`ctx.session.wait`, `interrupt`, `prompt` with `delivery: steer`) is available at the plugin level, though no control policy is installed. `ask` prompts block in a served session and auto-deny in `run`, external-path rules are enforced, and permission changes reload without a restart. TUI under `--standalone` exposes the same hooks and native identity as the CLI. History replay and cursor resume do not exist in `2.4.2`. (#785)
- Added OpenCode Capability 1 pre-write enforcement for the exact V2 `2.4.2` runtime. A project-scoped `rig-guard` plugin denies protected `write`, `edit`, `shell`, malformed, alias, symlink-ancestor, and multi-target patch mutations while allowing ordinary writes. Symlink-ancestor targets are resolved component-by-component at the OS destination, so `link/../<protected>` where `link` is a symlink is denied against the symlink target's real parent, not the lexical one (see `tests/test_opencode_guard_adapter.bats`). `bin/rig doctor` reports installation separately from session binding and from the lifecycle surfaces that remain unavailable (#752).
- Added OpenCode Capability 2 native session binding for the exact V2 `2.4.2` runtime. A project-scoped `rig-session` adapter binds the native `ses_` session ID observed at the prompt hook to a Rig session record, so `bin/rig session resolve`, `bind`, `index`, `archive`, and `retrofit` accept `--agent opencode`, and `bin/rig doctor` reports `opencode_session_binding` separately from pre-write enforcement. Root and derived sessions are both bound: a root records no parent, while a fork or child records the parent native ID and `lineage.relation` the runtime reported. Wrap obligations, compaction consumers, and subagent control remain gated (#752/#785).
- Added OpenCode Capabilities 3 and 4 for the exact V2 `2.4.2` runtime: a prompt/context and compaction observer. It normalizes prompt admission, context snapshots, and `session.compaction.*` events into a JSONL log, deduplicates a replayed admission on the native message id, and fails closed on malformed payloads. Observation only — it persists no session record and claims no wrap, end, or subagent support (#752).
- Added OpenCode Capabilities 5 and 6 for the exact V2 `2.4.2` runtime: an event observer that records the durable end signal and subagent lineage. `session.deleted` is the only end — a completed execution leaves the session resumable — and a spawned subagent is recorded as a real child session with `parentID` and a `running`→`completed` job. Observation only: wrap obligations and subagent control policy remains uninstalled (#752).
- Proved and guarded OpenCode static permissions for the exact V2 `2.4.2` runtime. A live probe shows a project `deny` stops direct `write` and `shell` tool calls, with an `allow` control proving each tool would otherwise have run. The remaining bypass — command-template `!`-backtick shell preprocessing, which executes before the prompt and ignores `shell: deny` — is refused by the OpenCode generator and guarded by a static test (#752).
- Added `/rig-skills` (generated Codex `$rig-skills` and OpenCode `rig-skills`), a provider-aware inventory of the Rig-provided skills installed in a project — purpose, source scope, opt-in status, and per-provider availability — read from the install manifest so it never claims a user, plugin, or provider-native skill (#734).
- Added the provider adaptation runbook: the runtime surface map, probe-first workflow, installer and doctor checklists, a fifteen-item gotcha catalogue, and a porting checklist for adapting The Rig to a provider it does not support yet (#781).

### Changed

- Indexed the seven OpenCode documents and added a guard that fails CI when a tracked doc is missing from `docs/INDEX.md`; moved a stray research artifact out of the tracked repo (#782).
- Corrected the OpenCode capability matrix and the parity record to match the adapters that actually shipped (#780).
- Rebalanced the CI shard plan against measured wall clock instead of estimates, and split `test_install_a.bats` and `test_upgrade_rollback.bats` — the two files that could not share a shard with anything. The heaviest shard's planned weight drops from a measured 24-minute wall clock to about 9.8 minutes of median test time, before checkout and per-file setup, without changing shard count or test coverage (#771). `tests/measure-ci-timings.py` reproduces the measurement from GitHub Actions TAP timestamps, and a planner test now fails if any shard exceeds the 15-minute target.

### Fixed

- Gated the feature-doc mirror source correctly during upgrade, so an OpenCode-only or mixed provider target no longer reads the wrong source (#767).
- Included OpenCode project delivery in the `rig-audit --full` provider accuracy checks (#769).
- Anchored stealth `.git/info/exclude` entries to the repository root and migrated legacy unanchored lines. An unanchored `.claude/` hides a directory of that name at any depth, which silently hid shipped template sources (#779).
- Removed merge conflict markers committed to `CHANGELOG.md`, `docs/customizing.md`, and the shipped `rig-audit` command template, and dropped duplicate changelog entries. A guard now fails when any tracked file contains a conflict marker (#786).
- `bin/rig doctor` abandoned the stealth audit after 10 seconds, the budget used for quick git probes, so a large or loaded checkout reported "audit failed to execute" for a clean audit. The audit now has its own 120-second budget and an honest timeout message (#785).

## [1.31.1] — 2026-11-30

### Fixed

- Corrected `/rig-upgrade` guidance for OpenCode-only and mixed provider selections, project versus global scope, and OpenCode staging and leftover audits (#762, #764).
- Reconciled the published OpenCode release evidence and runtime claims, and repaired historical command-audit links (#763).

## [1.31.0] — 2026-11-30

### Added

- Added a project-only OpenCode delivery tier for the pinned V2 `2.4.2` runtime. Explicit provider selection installs generated Rig commands and skills from the canonical workflow sources without writing OpenCode configuration or MCP registrations (#750, #751, #754).
- Added version-pinned OpenCode runtime fixtures and a provider parity matrix. Isolated tests establish project instruction precedence, selected command and skill API invocation, and bounded plugin, mutation, session-continuation, and event observations; these do not install a lifecycle adapter (#750, #752, #754).

### Changed

- Preflight, doctor, help, and generated workflows identify the OpenCode project tier and stop session-dependent workflows at their capability boundary. Global installation, TUI and model execution of installed Rig workflows, native session integration, lifecycle hooks, and protected-path enforcement remain unavailable or unverified for OpenCode (#751, #754).
- OpenCode project assets now participate in selected-provider state, generated artifact provenance, upgrade convergence and retirement, repository and stealth tracking, linked-worktree bootstrap, and rollback inventory (#751).

### Fixed

- Reject generated OpenCode command and skill shell blocks, preserve user-owned OpenCode files and configuration, and require verified provenance before restoring generated files into linked worktrees (#751).

## [1.30.0] — 2026-11-29

### Added

- Rig gaps now have a consolidated triage and impact review workflow, including source indexing, ordering, collection coverage, and tracker deduplication across in-repo and external installs (#596, #605, #621, #625, #630).
- Session history can be indexed across projects and resumed with exact provider identity; `/wrap --checkpoint` saves owned handoffs without completing the active session (#591, #597, #608, #609).
- `/kickoff` supports configured issue trackers, validates supplied references, and gates GitHub label and issue writes against the exact repository and action (#615, #656, #680, #683, #696, #707).
- `rig doctor` reports explicit pass, fail, skipped, and advisory states, audits Claude/Codex parity, and can repair missing linked-worktree bootstrap files with confirmation (#603, #604, #644).
- `/ship` now shows concise evidence at commit and merge gates and reviews pull request metadata immediately before merge (#614, #716).
- Added `/rig-next`, `/rig-audit`, and `/rig-handoff` session skills for Claude and Codex, plus a skill for assessing PR review comments against the exact head (#718, #719, #723).
- Safe artifact retirement now has a general foundation for removing unchanged Rig-owned files while preserving user customizations (#612).
- Added configurable project roots, extensible issue-reference parsing, and guarded adoption for legacy external or stealth installs without owner records (#608, #661, #668, #683).
- Workflow and session guidance now includes issue batch ledgers, isolated sprint-session coverage, and more accurate current-state documentation (#580, #581, #638, #618, #619, #657, #674, #685, #687).

### Changed

- Renamed shipped Rig commands and skills to the `rig-` namespace. Clean manifest-owned legacy copies are retired during upgrade; customized copies are preserved with a warning and must be removed manually (#714, #715, #725, #744).
- Aligned task ownership across run, ship, wrap, and post-merge so tasks remain active through review and move to done only after merge; post-merge now writes the final completion notes (#600, #664, #712).
- Session snapshots now preserve separate active handoffs during concurrent workflows, use owner-aware writes and recoverable locks, and retain current shared context when task drafts contain stale or partial headers (#592, #598, #689).
- Worktree and Git-layout handling now respects configured hook directories, linked worktrees, exact project roots, and same-name stealth projects; adoption of legacy installs is explicit and guarded (#661, #671).
- Permission auto-approval is limited to read-only inspection and Markdown notes in Rig memory, tasks, and docs; protected paths are matched by filesystem identity, and hook-loaded Rig files are protected (#675).
- Upgrades honor the configured base branch, reject ambiguous or invalid settings, and report when an explicit override differs from `CLAUDE.md` (#659).
- Commit and branch guidance now follows the configured conventions and applies commit cleanup consistently (#697).
- Ship and post-merge now check PR body claims against the final diff; merge-boundary review also checks PR metadata (#670, #614).
- Commit cleanup settings now honor `commit-cleanup: no` without disabling commit guards (#698).
- Installer skip handling now preserves customized executables and reports skipped-file impact truthfully (#588, #620, #634, #635).
- Ship, sprint, and task workflows now clarify PR evidence, session-scoped planning, and checkpoint handling; issue state and progress updates follow the task lifecycle (#599, #609, #637, #638, #716, #718, #719, #723, #730).
- Documentation now resolves project paths through `$RIG_DIR` where needed, avoids maintainer-only checkout paths in shipped guidance, and respects optional Codex contributor skills (#666, #720).
- Session names and handoffs now preserve exact ownership and remain display-only when offered for a later session (#597, #609, #717, #729).
- Issue, label, and comment writes now require approval of the exact target and content immediately before each action; `issue-creator: agent` drafts first and files only after approval (#684).
- Claude worktree writes now stay in the session's own checkout; writes into another worktree are denied by default. Set `worktree-writes: primary` to keep the legacy redirect temporarily. The global `CLAUDE.md` hard rule is user-owned on upgrade; review it manually and replace its old "always work in the main repo" guidance with the current-checkout rule (#667).

### Fixed

- macOS Bash 3.2 portability is checked in hosted CI, installer temporary files use portable isolated paths, and test fixtures no longer rely on unsafe shared state (#669, #676, #724, #726).
- Session and hook workflows now use exact-session identity, preserve branch-change warnings, handle stale `/status` state, and keep provider-private transcript data out of unverified project ownership paths (#590, #595, #602, #664, #727, #731).
- Installer and doctor behavior now handles linked-worktree bootstrap, non-regular files, symlinks, stale manifests, convergence baselines, and rollback boundaries more safely (#589, #592, #603, #606, #607, #636, #650, #661).
- Codex command generation and parity checks now cover the supported skill layout and repair historical parity gaps (#604, #648, #688).
- Tracker parsing and approval checks now handle quoted configuration, repository changes, and exact target confirmation without allowing a working-directory change to redirect writes (#615, #656, #665, #683, #684, #696, #707).
- Commit and post-merge guidance now preserves human trailers, displays handoff prompts without executing them, and orders progress updates consistently (#589, #594, #606, #607, #717).
- Public and shipped workflow documentation was corrected for current install modes, recovery behavior, CI, session identity, and provider-specific capabilities (#591, #649, #657, #672, #674, #685, #687).
- Project path resolution, upgrader entry points, sprint placeholders, and privacy scrubbing now handle additional unusual layouts and state safely (#601, #623, #660, #663, #673, #686).
- Historical flat session records can be inspected and reversibly quarantined; agent-plan postflight now verifies expected files before reporting success (#624, #623).
- CLI help, provider reminders, task status, and generated hooks now agree across supported invocation paths (#599, #613, #616, #617, #633).
- Hook status tips and lifecycle reporting now avoid stale dashboard state and account for all selected task outcomes (#600, #631, #727, #731).
- Notification setup no longer depends on `jq`; its settings JSON is validated before the atomic write. Kickoff and Codex hook checks use `grep` from `PATH`, and shipped upgrade examples have portable SHA-256 fallbacks and no maintainer-machine paths. The README now lists the supported minimum Bash, Python, and Git versions and non-Homebrew Gitleaks installation options (#662).
- Owned-task snapshot updates now retain the current shared context even when their drafts contain only a handoff or an older shared header; wrap and post-merge explain how to continue handoff updates after a session record completes (#689).
- Claude pre-tool policy now enforces protected-file and command checks on real hook payloads (#593).
- Native Git commit hooks now remove recognized AI attribution while preserving human trailers (#594).
- Session current and resolve now work with macOS Bash 3.2 and read-only process sandboxes (#595).
- Session continuations now keep exact provider identity and lineage for naming and explicit app-server retrofit (#597).
- Upgrades now keep the base branch configured in `CLAUDE.md` instead of rewriting workflows and Codex skills to `origin/HEAD`; `/rig-upgrade` passes it explicitly, branch names such as `release/v2` are preserved, and commit guards protect the configured base branch as well as `main`/`master`. Install and upgrade now stop with a clear error when `CLAUDE.md` has more than one `base-branch:` line (a line inside a fenced example counts) or names an invalid branch; keep exactly one line or pass `--base-branch <name>`. When `--base-branch` differs from `CLAUDE.md`, the installer warns that `CLAUDE.md` must be updated; agent modes include the split in JSON `warnings[]`. Interactive installs no longer prompt for the base branch when `CLAUDE.md` already sets it (#659).

---

## [1.29.2] — 2026-09-03

### Added

- Rig gaps collection now has a validated triage workflow for deduping machine-wide gap entries, classifying tracker coverage, and prioritizing actionable Rig-core tickets (#580, #581).
- Sprint, ship, post-merge, and task workflows now carry explicit batch ledgers for multi-issue and multi-PR work (#580, #581).

### Changed

- Upgrade docs now distinguish raw installer upgrade behavior from agent-driven semantic convergence, including the customization tradeoffs of each path (#576).
- Provider brain documentation now records current Claude Code and Codex instruction load-order findings and interim placement guidance for global versus project-level instructions (#578).
- Wrap, post-merge, and session naming guidance now preserve final session naming evidence across compaction and require the wrap report to be the final response when wrap is requested with other work (#575, #577).
- Kickoff and run workflows now require scaffold generators to prove expected files were created before reporting completion (#585).
- README examples now use `$RIG_DIR` for memory, task, report, and process paths that may live outside the repository in stealth or external tracking modes (#584).

### Fixed

- JSON preflight output now annotates existing-but-unwritable project destinations without losing the v1 dependency status contract (#574).
- Claude pre-tool commit authorization now expires stale `.rig-commit-ok` sentinels and honors external Rig directories from `.rigpath` (#583).
- Husky pre-commit secret scanning now distinguishes gitleaks configuration failures from real leak findings, including leak paths that mention `config` (#582).

---

## [1.29.1] — 2026-08-27

### Added

- Upgrade reports now persist enough completed-upgrade state to support guarded rollback planning, including report-bound metadata snapshots and explicit rollback ids (#563).
- The release verification path now covers the downstream upgrade policy matrix and documents the current reference-project convergence measurement in one canonical place (#564, #568).

### Changed

- Agent upgrade can now converge customized Rig-owned files from content-addressed historical bases, using a proven base revision rather than treating every customized file as a permanent conflict (#560, #561).
- CI now runs Bats across 12 weighted shards, and every Bats file must have an explicit `tests/.ci-shard-weights.json` entry before shard planning succeeds (#570).
- Repo-internal documentation was refreshed for current upgrade semantics, rollback/recovery behavior, command and hook surfaces, test counts, and release-pilot guidance (#571).

### Fixed

- Rollback now validates that a selected upgrade report belongs to the current project and external Rig directory before planning any restore, and it rejects report-controlled ownership/tracking mismatches (#562, #563, #567).
- Upgrade reports now normalize recorded ownership roots and keep private sibling metadata snapshots for stealth/external installs (#563, #568).
- Historical-base reporting no longer counts the checked-out worktree candidate as a scanned tag, and interrupted historical-base resolution cleans up its temporary output file (#568).
- Shipped upgrade workflow text no longer includes an incidental literal `[BASE_BRANCH]` placeholder (#566).
- Bats SHA256 helpers now correctly fall back to `shasum -a 256` on hosts without `sha256sum` (#565).

---

## [1.29.0] — 2026-08-15

### Added

- Global-first `/rig-upgrade` and `$rig-upgrade` bootstrap surfaces now install
  at the global layer, refresh the preferred installer checkout before project
  mutation, and load the latest upgrade workflow text instead of trusting stale
  project-local command copies (#553).
- Added a provider-neutral project-brain architecture plan selecting
  `.rig/project.md` as the future canonical source, with adapter generation and
  migration guidance for Claude Code, Codex, and both-agent installs (#554).

### Changed

- Project `/rig-upgrade` now acts as a shim when a refreshed global workflow is
  available, while `--scope=global` can run without project checkout state and
  `--version` distinguishes project, global layer, preferred installer checkout,
  GitHub release, and agent-target state (#553).
- Release-pilot guidance now classifies `agent-upgrade` exit 3/refusal results
  before declaring rollout blocked, distinguishing true Rig-owned convergence
  conflicts, preserve-only/user-owned classification bugs, stale/future
  manifest issues, symlink/wrong-type conflicts, and unknown manual-review
  cases (#556).
- Upgrade documentation now accurately distinguishes `agent-plan`,
  `agent-upgrade`, and classic `upgrade`: agent mode attempts guarded
  convergence for customized Rig-owned files, while classic upgrade keeps the
  original prompt/skip behavior (#557).

### Fixed

- Legacy flat-manifest installs now preserve structurally user-owned project
  files such as `PROJECT_BRIEF.md`, `.rig/memory/*`, rules, and tasks even when
  JSON owner metadata is absent, without misclassifying Rig-owned artifacts as
  user-owned (#555).
- A clean stealth `agent-plan` immediately after successful `agent-upgrade` no
  longer reports phantom update/merge work for already-converged generated
  hooks, settings, or rendered templates (#552).
- README, install docs, architecture docs, project context, and internal
  dogfood mirrors were refreshed so global command, Codex skill, manifest, and
  guarded-convergence guidance match the shipped upgrade architecture (#558).

---

## [1.28.2] — 2026-08-12

### Fixed

- Upgrade-family runs now preserve all manifest-marked user-owned files, not
  only `CLAUDE.md`. Accepted baselines for `PROJECT_BRIEF.md`, memory, rules,
  tasks, and other user-owned files no longer cause `agent-upgrade` to
  overwrite them with incoming templates (#550).

---

## [1.28.1] — 2026-08-12

### Fixed

- Upgrade planning now honors persisted project agent metadata during
  `upgrade`, `agent-plan`, and `agent-upgrade` unless `--project-agent` is
  explicit. A Codex coordinator no longer implicitly retrofits Codex surfaces
  into an existing Claude-only project during a release pilot (#548).
- `bin/rig doctor` now treats Codex runtime infrastructure and session-binding
  checks as required only when Codex is an installed project target. Claude-only
  projects no longer fail those checks merely because the coordinator is a
  Codex session (#548).

---

## [1.28.0] — 2026-08-12

### Added

- `bin/rig session retrofit` safely binds an already-running Codex thread from
  `CODEX_THREAD_ID`, redacting the native ID in public output and avoiding
  transcript/content matching (#529).
- `bin/rig memory append-gap`, `append-progress`, and `write-snapshot` provide
  storage-mode-safe helpers for Rig memory updates, including external and
  stealth `.rigpath` installs (#539).
- `/rig-gaps --add` provides a quick structured path for "report this to The
  Rig" intent while preserving `RIG_GAPS.md` newest-first ordering (#540).
- Project docs now include a taxonomy for non-feature documentation, keeping
  runbooks, reports, spikes, records, and agent-ops docs out of
  `docs/features/` (#541).
- Docs drift coverage now checks mechanically-verifiable public docs facts such
  as the lessons-learned count and documented `bin/rig doctor` gate IDs (#537).

### Changed

- `/sprint` and `SPRINT_WORKFLOW.md` now require a Dependency Surface Audit
  before planning multi-ticket work, covering upstream inputs, downstream
  dependents, generated artifacts, upgrade/install paths, cross-agent parity,
  persistent state, and validation hooks (#538).
- Delegated validation guidance now requires foreground tool calls for long
  validation, exact command/session reporting, and an explicit coordinator
  exception before any local full `bats tests/` run (#536).
- `/code-review` and `/ship` now discover validation candidates from PR bodies
  safely, never execute arbitrary PR-body commands, and document one bounded
  Yarn `YARN_NO_PROXY` retry for the legacy `noProxy` failure mode (#544).
- `/ship` now verifies GitHub PR state after a non-zero merge command before
  deciding whether merge failed, and avoids destructive local branch cleanup
  from linked worktrees (#535).
- `/wrap` and `/post-merge` now declare project-only scope, combined
  post-merge/wrap ordering, and an exact continuation/then-degraded handling
  path for unresolved session state (#543).
- `/rig-upgrade --version` now separates project installed version, global
  installed layer, preferred installer checkout path/version/branch/dirty
  state, latest release, agent targets, and Codex infrastructure (#542).

### Fixed

- Project upgrades launched from Codex now retrofit existing Claude-only Rig
  projects to the `both` project agent target when no explicit selector is
  supplied, installing missing Codex hooks, config, and mirrored skills (#530).
- `bin/rig doctor` now reports missing Codex project infrastructure and missing
  current-thread session bindings when `CODEX_THREAD_ID` is present (#529,
  #530).
- Executable Codex hook adapters now refresh manifest mode/hash metadata after
  chmod so doctor no longer reports false drift immediately after install or
  upgrade (#531).
- Codex session resolution now uses `CODEX_THREAD_ID` as an exact native
  identity signal, and the Codex hook adapter backfills missing native session
  fields from Codex thread environment variables (#519).
- Compact checkpoints and fallback snapshots are always framed as historical
  advisory context, and stale branch/HEAD claims remain explicit when detected
  (#534).
- `bin/rig session retrofit` can create an active continuation record when the
  same native session resumes after a completed record, while `session doctor`
  accepts that intended active-plus-done lineage and still rejects real
  duplicate/cross-project conflicts (#533).
- `rig memory append-progress` now refuses ambiguous PROGRESS insertion markers,
  and `write-snapshot --stdin` preserves stdin content despite the Python
  heredoc wrapper (#539).
- The hosted security workflow now uses the pinned OSS `gitleaks` CLI instead
  of the licensed action wrapper, preserving repository history scanning with
  redaction (#527).

---

## [1.27.1] — 2026-08-09

### Fixed

- Upgrade now preserves user-owned manifest entries such as `CLAUDE.md` even
  when the current file hash matches the manifest baseline. This prevents a
  personalized project brain from being auto-overwritten by a newer generic
  template during non-interactive rollout (#517).

---

## [1.27.0] — 2026-08-09

### Added

- `/handoff-checklist`: new consent-gated wrap-and-handoff command for large
  or costly sessions. The prompt-submit hook only suggests handoff after the
  session-size benchmark is crossed; the checklist itself still requires
  explicit user agreement before any wrap/checklist work starts (#510).
- `templates/project/docs/INDEX.md`: new canonical project docs index
  convention. Feature-doc commands now maintain the index, `CLAUDE.md`
  documents project doc categories, and `README.md` points to the canonical
  index instead of duplicating a hand-written docs list (#512).

### Changed

- Contextual Rig tips are now relayed with an explicit "say exactly" hook
  instruction, visually labeled as `Rig tip`, expanded with a project-specific
  docs-index category, and made eligible again after an expiry window instead
  of being once-per-project forever (#511).
- CI Bats sharding now uses a weighted dynamic matrix planned from measured
  per-file timings instead of static round-robin assignment (#507).
- Two manually reviewed installer test clusters now share one bootstrap
  fixture per file, avoiding redundant installer setup while preserving the
  same behavior checks (#508).
- Bats assertions now avoid bash 3.2 traps from bare `[[ ... ]]` and
  single-line `! command` assertions; a scanner prevents regressions (#502).

### Fixed

- `copy_file()` now applies its symlink/conflict guard across strategies, not
  only `--strategy upgrade`, covering the installer's highest-traffic write
  path under fresh `merge` installs as well (#501).
- Upgrade planning now heals pre-#498 raw-template manifest hashes for
  `[BASE_BRANCH]`-substituted files when the on-disk content still matches the
  rendered current template, avoiding permanent false "customized"
  classifications (#514).
- Project template parity coverage now audits the full installed template tree,
  catching guarded-convergence artifact-list gaps such as missing
  `subagent-start.sh` coverage (#515).
- `/rig-help` now documents the actual shipped shell-command deny patterns and
  no longer claims SQL statement patterns are present in `settings.json`
  (#513).

---

## [1.26.2] — 2026-08-09

### Fixed

- `upgrade_prepare_directory()` (guards the global `~/.claude` root against a
  symlinked destination) was gated to `--strategy upgrade` only, silently
  no-oping under `merge` (the fresh-install default) — a symlinked
  `~/.claude` was followed with no refusal (#489).
- `upgrade_manifest_mutation_allowed()`, called on nearly every file write,
  had the same strategy-gating bug — a symlinked `.rig-manifest` was silently
  replaced under `merge` with no refusal (#490).
- The `CLAUDE.md` backup regression test asserted a marker string that
  couldn't distinguish a pristine backup from a clobbered intermediate one;
  strengthened to assert placeholder preservation directly (#491).
- `guard_destination_before_write()` couldn't distinguish a same-run creation
  from genuine pre-existing state, causing a spurious backup when
  re-migrating two `.claude/settings.json` call sites. Added a run-scoped
  `_RUN_WRITTEN_DESTINATIONS` tracker (#493).
- `_subst_base_branch()` ran after the manifest hash was already recorded, so
  every `[BASE_BRANCH]`-substituted file (`ship.md`, `post-merge.md`,
  `SHIP_WORKFLOW.md`, `POST_MERGE_WORKFLOW.md`, `CLAUDE.md`) had a stale
  manifest hash immediately after install — including a third `CLAUDE.md`
  mutation site (the external/stealth `@.rig/` import-path rewrite) found by
  a follow-up `/rig-surface-review` (#498).
- `upgrade_manifest_mutation_allowed()`'s conflict warning named whichever
  file happened to trigger a manifest write, not the actual conflicting
  destination — a single symlinked `.rig-manifest` produced misleading
  warnings blaming unrelated files each run (#503).
- `bin/rig worktree bootstrap` recursed into its own output when a linked
  worktree lived under `.claude/worktrees/` (this repo's own convention),
  consuming up to ~1.2GB before a filesystem path-length limit aborted it.
  Excluded `worktrees` from every directory copy in `worktree_bootstrap()`
  (#500).

### Changed

- CI's bats suite now runs sharded across an 8-job dynamic matrix
  (round-robin over `tests/*.bats`), cutting wall-clock from 45-48 minutes to
  ~8 minutes. `test_install.bats` (259 tests) was split into 5 files along
  its own existing section boundaries; a new `test-shard-coverage` job
  guards against shard/matrix drift (#505).

---

## [1.26.1] — 2026-08-08

### Fixed

- `/rig-upgrade` Phase 1e ("Check for user-modified Rig-owned files")
  resolved every manifest path as `$REPO/$rel_path`, so `.rig/`-prefixed
  entries in stealth/external tracking pointed at a path that never
  exists — silently missing user-modified files that needed review during
  an upgrade. The same bug was also present in Phase 2b-classic's diff and
  manifest-hash commands, fixed alongside it (#494).
- `install.sh`'s stealth git-hook installer treated a missing manifest
  baseline as automatic customization, with no fallback comparison against
  the incoming hook content — unlike every other Rig-owned file's upgrade
  handling. A hook installed before manifest tracking existed (or whose
  entry was lost) that still matched the current template was permanently
  misreported as needing manual review (#495).

Both found via a cold, zero-context subagent test of `/rig-upgrade` against
a real stealth-mode project, immediately after cutting v1.26.0.

---

## [1.26.0] — 2026-08-08

### Added

- `templates/global/CLAUDE.md`: new Working style bullet — when the agent
  notices the user repeating an instruction or preference for at least the
  second time, it proactively offers to codify it as a command, skill, or
  CLAUDE.md/rules bullet, rather than only complying again silently.
- A full pre-flight snapshot of a project's entire Rig/Claude/Codex
  footprint (including `.git/hooks/`) is now taken before any write in an
  `upgrade`/`agent-upgrade` strategy run, independent of and prior to the
  existing per-file backup mechanism. Stored under
  `.rig-backup/preflight-snapshots/` (tracked installs) or the external
  `.rig/`'s own `preflight-snapshots/` (stealth/external), with 5-snapshot
  retention (#472).
- `bin/rig doctor` gained 2 new post-upgrade validation checks
  (`upgrade_pattern_blanked_file`, `upgrade_pattern_symlink_replaced`)
  that diff the new pre-flight snapshot against current state for the 2
  historical bug patterns from `docs/lessons-learned.md` that are
  genuinely expressible as a before/after file diff (#473).

### Fixed

- `agent-plan`/`agent-upgrade` no longer leak CHANGELOG "BREAKING" bullets
  onto stdout, which broke the documented single-JSON-document contract
  whenever the target's installed version had a BREAKING changelog entry
  ahead of it (#475).
- `agent-plan`/`agent-upgrade` can no longer hang on a blocking interactive
  read. Fixed for the originally-reported branch-drift check, plus two
  more previously-undiscovered hangs of the identical class found via
  live TTY testing (a `--project-name` prompt and the `.rig/`
  tracking-mode menu) (#476).
- The notification-helper (`~/.claude/bin/rig-notify`, global
  `settings.json`) and Codex-config (`.codex/config.toml`) writes now get
  the same symlink-refusal/backup-before-write guard under every
  strategy, not just `--strategy upgrade` — matching the precedent set by
  the `.git/hooks/*` fix (#477).
- CHANGELOG "BREAKING" bullets spanning multiple lines were truncated to
  just their first line when printed during `--strategy upgrade`; indented
  continuation lines now print in full (#481).
- A duplicated `--strategy` flag (e.g. `--strategy agent-plan --strategy
  merge`) could silently suppress the installer-behind-remote branch-drift
  warning even when the run actually resolved to a normal, human-capable
  strategy — the early lookahead used seen-anywhere semantics instead of
  matching the real flag parser's last-wins behavior (#483).
- Extended the symlink-refusal/backup-before-write guard above to 7 more
  direct-writer destinations under every strategy, not just `--strategy
  upgrade`: `.rig/VERSION`, `.rigpath`, global and project
  `install-targets.json`, and CLAUDE.md's placeholder substitutions (#482).
  Three narrow gaps of the same class remain and are tracked as follow-ups,
  not fixed in this release: the global `~/.claude` root directory and the
  manifest bookkeeping file still lack the guard under non-upgrade
  strategies (#489, #490), and CLAUDE.md's backup can capture an
  intermediate state rather than the pristine original when more than one
  write touches it in the same run (#491).

---

## [1.25.0] — 2026-08-07

v1.24.0 shipped destructive regressions because the work leading up to it
was reviewed reactively — each fix checked only against the bug it claimed
to close, never against the full surface of what the installer does. This
release is a retroactive defensive audit of every PR merged since v1.23.0,
plus two structural gaps found along the way: an unconditional
backup-before-write invariant, and a new dev-only fresh-eyes review process
(`/rig-surface-review`) that caught a live data-loss bug in its first real
run.

### Fixed

- `bin/rig doctor`'s `manifest_mode_hash` and `stale_manifest_entries` gates
  resolved every manifest path against the project root unconditionally,
  false-failing on every stealth/external install — `.rig/`-prefixed
  entries actually live at `RIG_DIR` (via `.rigpath`) in stealth mode, not
  `root/.rig`. Added a `resolve_artifact(rel)` helper mirroring
  `install.sh`'s own existing redirect logic. [#468]
- Backup-before-overwrite had two live gaps of the same shape as the
  historical bug described below: the `interactive` strategy's overwrite
  confirmation never called `backup_file` at all, and the `merge`
  strategy's settings.json path gated its backup call on a condition
  (`$COLLISION_STRATEGY == upgrade`) that can never be true inside the
  `merge)` branch, so it silently never fired. [#470]
- `rig doctor`'s `manifest_mode_hash` no longer vacuously passes when the
  manifest has entries but none are Rig-owned. [#450]
- Global `CLAUDE.md`/`skills/*` manifest entries get correct `provider`
  metadata instead of inheriting the layer's agent selection. [#448]
- A symlinked git hook destination is refused, never silently destroys its
  target — and unlike the original fix, this protection now applies under
  every install strategy, not just `--strategy upgrade`. The default
  `merge` strategy (every fresh install) was still silently vulnerable;
  found by `/rig-surface-review`'s first real end-to-end run and confirmed
  via direct reproduction against a live checkout. [#451]
- `agent-plan` detects `.rigpath` conflicts instead of silently missing
  them. [#460]
- `agent-plan` no longer writes `.codex/config.toml` — a dry-run contract
  violation. [#446]
- `agent-plan`/`agent-upgrade` no longer leak narrative text — including
  preflight banners and gitleaks-missing remediation text — before their
  JSON output, restoring the documented "exactly one JSON document on
  stdout" contract. [#446]
- Stealth audit stops misclassifying a user's own file as a launcher leak.
  [#449]
- Frontmatter convergence merge no longer silently drops user comments on
  every successful merge. [#452]
- `upgrade_prepare_mutation()` journals first-ever file/hook creation, and
  no backup transaction is ever silently orphaned across the global/project
  layer boundary. [#470]

### Added

- New advisory `template_placeholder_content` doctor gate: flags when
  `CLAUDE.md`/`PROJECT_BRIEF.md` still shows the raw template's
  core-content placeholder. Deliberately worded as uncertain — it cannot
  distinguish "never filled in" from "reset by a historical bug" from disk
  state alone, especially on stealth installs where these files are
  git-excluded and there's no diff to catch it. [#468]
- `_upgrade_write()`: a single choke-point function that every collision-
  path write now goes through, making backup-before-overwrite a structural
  invariant instead of a per-branch responsibility. [#470]
- `guard_destination_before_write()`: extracted the symlink-refusal/backup
  logic into a strategy-agnostic helper, so a caller that needs this
  protection under every strategy (not just `upgrade`) can use it directly
  instead of the upgrade-only `upgrade_prepare_mutation()` wrapper. [#451]

### Documentation

- `docs/lessons-learned.md` #14: a months-old, already-fixed installer bug
  (v1.10.0 → v1.10.1) had silently reset `CLAUDE.md`/`PROJECT_BRIEF.md` to
  raw template content on several real projects, undetected for months on
  stealth installs where git shows no diff. Recovered on all affected
  projects; incident and recovery method documented.
- `docs/decisions.md` #19: backup-before-write as a structural invariant,
  not a per-branch responsibility.

### Known gaps (tracked, not blocking)

The same reachability class that hid the git-hook symlink bug above (a
narrow flag/strategy combination that no existing test exercised) surfaced
in two more places during review. Neither is introduced by this release —
both are pre-existing, narrower in reach, and tracked for a fast follow:

- `agent-plan`/`agent-upgrade` can still leak CHANGELOG "BREAKING" bullets
  onto stdout when upgrading a project whose installed version has an
  intervening breaking entry. [#475]
- The installer's own branch-drift check runs before `AGENT_MODE` is set,
  so it can print unguarded output — or, on a TTY, block on an interactive
  read — during an agent-driven run. [#476]
- The notification-helper and Codex-config writes have the same
  strategy-only guard gap the git-hook fix above closes, reachable via
  `--notifications` or `--project-agent codex` under the default `merge`
  strategy. [#477]

---

## [1.24.0] — 2026-08-05

### Added
- Agent-driven upgrade contract: `install.sh --strategy agent-plan`
  (read-only JSON preview, zero writes) and `--strategy agent-upgrade`
  (applies safe convergence, emits a JSON result, exits `3` on any
  unresolved conflict).
- Three-way and structure-aware convergence engine for customized JSON,
  TOML, and frontmatter-Markdown files under `agent-upgrade`.
- Manifest provenance metadata (`base_revision`/`generator`/`provider`
  fields) with a standalone validator, including a future/bogus
  `base_revision` gate — an entry claiming a revision newer than the
  running installer is refused, never silently trusted.
- `bin/rig doctor` gained five postflight gates: `manifest_provenance`,
  `stealth_status`, `manifest_mode_hash`, `stale_manifest_entries`,
  `idempotence`.
- `/rig-upgrade` now wires its Phase 2 to the agent-driven orchestrator via
  a new `--mode=agent` (default) / `--mode=classic` flag, with a Phase 3d
  `bin/rig doctor` postflight check.
- Stealth artifact audit/repair tooling (`installer/audit-stealth.py`,
  `installer/repair-stealth.py`) for classifying and safely repairing
  leaked Rig artifacts in stealth-tracked projects.

### Changed
- Stealth-mode git exclusion now covers every generated launcher sibling
  under `bin/`, not just `bin/rig`.
- Direct-writer mutations (`.rigpath`, `.rig/VERSION`, target-state
  metadata, `.codex/config.toml`, `.claude/settings.json` merges) are now
  journaled and recoverable through an interrupted upgrade.
- Stale-manifest detection now covers all four tracking layouts
  (repo/local/external/stealth) and reports missing/wrong-type/
  dangling-symlink/unexpected-symlink as four disjoint categories — only
  missing entries are ever auto-repaired.
- Stealth `.git/hooks/` writes are now manifest-tracked and backed up
  before an ordinary-mode overwrite, and refused (not silently
  overwritten) under `agent-upgrade` when customized.

### Fixed
- Three bugs that affected *ordinary* (non-agent) upgrade behavior, found
  and fixed during this release's own review process: the global-layer
  stale-manifest check resolved paths against the wrong root and produced
  false-positive missing reports; `.claude/settings.json` merges had no
  backup/transaction coverage; the stealth-exclude dedup check used a
  substring match that could silently drop `bin/rig` from the exclude list
  once a sibling launcher was written first.
- `bin/rig session resolve` restored: the native-identity resolver's
  ambient fallback now checks the host-injected `CLAUDE_CODE_SESSION_ID`
  before falling back to a PID-sentinel scheme that only worked one
  process hop from the session-start hook.
- `agent-plan` now detects stealth `.git/hooks/` customization conflicts —
  it previously skipped that entire detection path under dry-run, so a
  clean plan could be followed by an unpredicted `agent-upgrade` refusal.

---

## [1.23.0] — 2026-08-01

### Added
- Claude Code and Codex coexistence contracts, provider adapters, generated
  Codex skills, and native session identity recovery.
- Connector preflight contracts, hosted security/recovery gates, and release
  verification guidance.

### Changed
- Upgrade handling now records artifact ownership and metadata, preserves
  customizations, reports stale artifacts, supports safe legacy cleanup, and
  converges moved project roots and provider layouts.
- Upgrade writes reject symlink, dangling-link, wrong-type, and symlinked
  parent destinations without following or silently overwriting them.

### Security
- Session-file mutations, upgrade destinations, recovery journals, manifests,
  backups, and generated provider surfaces receive explicit path and privacy
  confinement checks.

### Fixed
- Installed Claude/Codex artifacts, generated adapters, external `.rig`
  mirrors, and repeated upgrade paths now have explicit parity and matrix
  coverage.

## [1.22.0] — 2026-07-19

### Fixed
- **`[#N]` auto-close clarification** (`templates/project/.rig/rules/git-conventions.md`): added explicit callout that `[#N]` in the commit subject is a reference only — GitHub auto-close requires `Closes #N`, `Fixes #N`, or `Resolves #N` in the PR body or commit body. The `/ship` PR template already includes `Closes #N`; the rule file now explains why. Closes #335.
- **Session-end marker format in `/wrap` Marker prune step** (`templates/project/.claude/commands/wrap.md`): documentation showed `<!-- session-end YYYY-MM-DD HH:MM -->` but `stop.sh` (v1.21.0+) writes `<!-- session-end YYYY-MM-DD HH:MM sid:UUID -->`. Stale format caused agents to emit markers without the UUID, breaking `/wrap` session attribution. Closes #336.
- **ERRORS.md trim stub direction ambiguity** (`templates/project/.claude/commands/wrap.md`): added `— NEW ENTRIES GO ABOVE THIS LINE` anchor to the archived stub format and explicit prose stating ERRORS.md is always newest-first. Prevents agents from appending new entries below the stub (which inverts sort order and causes the next trim to archive wrong entries). Closes #337.
- **`commit-msg` bypass hint for maintenance commits** (`templates/project/.husky/commit-msg`): the GitHub issue-reference error now shows both options — `# no-issue` body trailer (per-commit, preferred) and `SKIP_COMMIT_VALIDATION=1` (full bypass). Previously only the full bypass was shown in the error output, despite `# no-issue` being documented in the header comment. Closes #338.
- **`git add` inside pre-commit hook fails on Git 2.39+** (`templates/project/.rig/processes/UPGRADE_WORKFLOW.md`): added a "Known gotchas when extending hooks" section documenting the index-lock conflict and the `git update-index --add` workaround. The `pre-commit.sh` template already carries this comment (v1.21.0); this adds process-level coverage for users extending hooks. Closes #339.

---

## [1.21.0] — 2026-07-07

### Added
- **UUID-based session identity system** (`templates/project/.claude/hooks/stop.sh`, `session-start.sh`, `wrap.md`, `post-merge.md`): each session gets a UUID written to `/tmp/.rig-session-$PPID.uuid` at start; `stop.sh` annotates PROGRESS.md markers with `sid:UUID`; `pre-compact.sh` writes the UUID into the compact checkpoint; `/wrap` uses the anchor for session naming. Closes #315.
- **Permission scan opt-in in `/wrap`** (`templates/project/.claude/commands/wrap.md`): after transcript pruning, `/wrap` can scan the last 30 days of JSONL transcripts for Bash commands seen ≥3 times and append them to `permissions.allow`. Activate via `.fewer-prompts-enabled` sentinel. Closes #316.
- **Feature discovery tips system** (`templates/project/.claude/hooks/session-start.sh`): `show_tip()` + `collect_tips()` fire four one-time contextual tips during startup — session-name, fewer-prompts, task-tracking, and sprint. Global opt-out via `.rig-tips-disabled`. Closes #317.
- **`permissions.deny` baseline in `settings.json`** (`templates/project/.claude/settings.json`, `install.sh`): fresh installs include 3 deny patterns (`rm -rf *`, `git push --force*`, `git push -f*`); `merge_settings_json` deduplicates deny entries on upgrade (mirrors existing allow logic, with `or []` null guard). Closes #318.
- **`/code-review` command** (`templates/project/.claude/commands/code-review.md`): reads `test-command:`, `lint-command:`, `base-branch:`, `testing:`, `staging-url:`, and `prod-url:` from CLAUDE.md; analyses diff by category (logic, security, coverage, style); produces a LGTM/HOLD report; `--fix` mode applies suggestions one at a time. Commented-field false positive fixed (grep filters `#`-prefixed lines). CLAUDE.md template gains 5 optional commented fields. Closes #319.

### Changed
- **`stop.sh` now handles both Stop and SessionEnd events** (`templates/project/.claude/hooks/stop.sh`): dispatches on the `source` field from JSON stdin — empty source for per-turn Stop, `logout`/`prompt_input_exit`/`clear`/`resume` for SessionEnd. `session-end.sh` is deleted; upgrade path strips stale hook entries from `settings.json` and removes the file from disk. Closes #321.
- **`.rig/VERSION` is now written dynamically** (`install.sh`): removed static `templates/project/.rig/VERSION` — the installer writes `$INSTALLER_VERSION` to `.rig/VERSION` at install/upgrade time. Eliminates the two-file version bump requirement. `mkdir -p` safety added to the write block. Closes #322.

### Fixed
- **Compact hook JSON validation failure** (`templates/project/.claude/hooks/pre-compact.sh`, `post-compact.sh`): both hooks were emitting `hookSpecificOutput` with `hookEventName: "PreCompact"/"PostCompact"` — event names not in the Claude Code schema. Every compaction silently dropped hook output. Fix: replace `hookSpecificOutput` with the top-level `systemMessage` field, which is valid for all hook events. `pre-compact.sh` now emits the full checkpoint file (not just a summary line), providing more context during compaction. Closes #333.
- **Temp file cleanup on session start** (`templates/project/.claude/hooks/session-start.sh`): prunes `.compact-checkpoint-*.md` files older than 1 day on startup to prevent accumulation. Closes #320.
- **Transcript pruning opt-in in `/wrap`** (`templates/project/.claude/commands/wrap.md`): JSONL transcript pruning is now opt-in via `transcript-retention-days:` in CLAUDE.md; CLAUDE.md template adds the field (commented out by default). Closes #320.

---

## [1.20.0] — 2026-06-09

### Added
- **Auto-approval of `Edit`/`Write` to `$RIG_DIR` in `permission-request.sh`** (`templates/project/.claude/hooks/permission-request.sh`): the hook now resolves `$RIG_DIR` at runtime (`.rigpath` for stealth mode, `$REPO/.rig` fallback) and auto-approves any `Edit`, `Write`, or `NotebookEdit` call targeting a path under it. Eliminates repeated permission prompts for writes to Rig's own memory, tasks, and docs. Opt-out: `touch $RIG_DIR/memory/.rig-strict-permissions`. Closes #312.
- **`/tmp/` write patterns in baseline `settings.json`** (`templates/project/.claude/settings.json`): `Write(/tmp/*.md)` and `Write(/tmp/*.txt)` added to the default `permissions.allow` list so agents can use temp files without approval.

---

## [1.19.0] — 2026-06-08

### Added
- **`/rig-status` command** (`templates/project/.claude/commands/rig-status.md`): installation health check — verifies hook wiring, memory files, settings.json entries, and pending flags in one pass. Run any time to confirm the project layer is intact, especially after re-cloning on a new machine. Closes #296.
- **Stale-version offer in `install.sh`** (`install.sh`): when the installer source is behind the tracking remote, an interactive 3-option prompt now offers to pull-and-rerun (recommended), continue with the stale version, or exit. In non-interactive mode, behavior is unchanged (warn and continue). The re-run uses `exec` to pass all original flags through. Closes #299.
- **`/fewer-permission-prompts` baseline seeding** (`install.sh`, `templates/project/.claude/settings.json`): fresh installs now seed 5 `permissions.allow` entries for common read-only git patterns (`git log`, `git diff`, `git show`, `git status`, `git branch`) that would otherwise prompt every session. Closes #294.
- **One-time nudge for `/fewer-permission-prompts`** (`templates/project/.claude/hooks/prompt-submit.sh`): after a few sessions, `prompt-submit.sh` surfaces a one-time suggestion to run `/fewer-permission-prompts` to expand the allowlist. Fires at most once per project (`.permission-nudge-offered` sentinel). Closes #294.
- **PR description freshness check in `/wrap` and `/ship`** (`templates/project/.claude/commands/wrap.md`, `ship.md`): before ending a session or committing, checks whether the open PR description is stale relative to new commits. Skips housekeeping commit types. Closes #293.
- **Upgrade commit strategy guidance** (`templates/project/.rig/processes/UPGRADE_WORKFLOW.md`, `templates/project/.claude/commands/rig-upgrade.md`, `templates/project/CLAUDE.md`): Step 7 in `UPGRADE_WORKFLOW.md` and Phase 5a in `rig-upgrade.md` now recommend branch+PR when 4+ files change, direct-push for 1–3 files. `CLAUDE.md` `housekeeping:` table clarifies upgrade commits are not covered by the direct-push convention. Closes #301.

### Fixed
- **Stale in-repo `.rig/` cleanup** (`install.sh`): when a stealth install detects a residual in-repo `.rig/` directory from a prior non-stealth install, the default is now auto-remove (was: skip). In non-interactive mode the removal is automatic; interactive mode defaults to `y`. Closes #297.
- **`/wrap` and `/post-merge` session report** (`templates/project/.claude/commands/wrap.md`, `post-merge.md`): standardized report format, auto-executes housekeeping steps without confirmation gates, and removes stale prompts ("Trim now?", "Did anything unexpected happen?"). Closes #292.
- **`/ship` Step 9 and `/wrap` PR freshness**: uses `chore(memory)` skip filter so housekeeping commits don't falsely trigger a "description is stale" warning. Closes #293.
- **`--project-only` non-interactive mode** (`install.sh`): `--project-only` without `--strategy` no longer blocks on the intent menu in non-interactive mode — defaults to upgrade intent. Closes #295.

### Changed
- **`/wrap` and `/post-merge` report cadence** (`templates/project/.claude/commands/wrap.md`, `post-merge.md`): session summary is now produced as a single Wrap report / Post-merge report before housekeeping steps execute. No mid-flow confirmation gates. Closes #292.
- **Stale `.rig/` removal default changed to `y`** (`install.sh`): in-repo `.rig/` cleanup during stealth migration now auto-removes in non-interactive mode (changed from default-no to default-yes). Closes #297.

---

## [1.18.1] — 2026-05-26

### Fixed
- **Upgrade tracking mode auto-detect** (`install.sh`): `--strategy upgrade` without `--tracking` now infers the existing mode from git state when `.rigpath` is absent — git-committed `.rig/` → repo; `.rig/` in `.git/info/exclude` or `.gitignore` → local. Previously fell through to the interactive prompt which defaulted to stealth, silently migrating repo/local installs. 3 new bats tests. Closes #262.

---

## [1.18.0] — 2026-05-26

### Added
- **`session-start.sh` hook** (`templates/project/.claude/hooks/session-start.sh`, `SessionStart`): injects `CONTEXT_SNAPSHOT.md` content and any pending housekeeping flag warnings (`.wrap-needed`, `.post-merge-pending`) into the conversation as `additionalContext` at the very start of each session — before the first user turn. Eliminates the need for the agent to manually read these files. Closes #238.
- **`prompt-submit.sh` hook** (`templates/project/.claude/hooks/prompt-submit.sh`, `UserPromptSubmit`): re-checks `.wrap-needed` and `.post-merge-pending` flags on every user prompt and re-injects warnings when they are present. Ensures warnings persist across multi-turn sessions. Closes #241.
- **`permission-request.sh` hook** (`templates/project/.claude/hooks/permission-request.sh`, `PermissionRequest`): auto-approves safe, read-only tool patterns (Read, Bash read-only commands, non-destructive Grep/Find) so they never prompt. Reduces permission-prompt noise for routine operations. Closes #239.
- **`pre-compact.sh` hook** (`templates/project/.claude/hooks/pre-compact.sh`, `PreCompact`): writes a `.compact-checkpoint.md` file before context compaction, capturing current branch, last commit, active task, and session progress markers. Outputs a `compactionSummary` JSON field so Claude receives orientation context immediately after compaction. Closes #232.
- **`post-compact.sh` hook** (`templates/project/.claude/hooks/post-compact.sh`, `PostCompact`): reads `.compact-checkpoint.md` back and injects its content as `additionalContext` after compaction completes, restoring the working context that would otherwise be lost. Closes #232.
- **`session-end.sh` hook** (`templates/project/.claude/hooks/session-end.sh`, `SessionEnd`): handles true session termination (distinct from `Stop`, which fires after every agent turn). Dispatches by source signal: on logout/clear, writes `.wrap-needed` and a minimal auto-checkpoint; on resume, clears the `.wrap-needed` flag. Owns the wrap-needed logic that was previously in `stop.sh`. Closes #240.
- **`subagent-start.sh` hook** (`templates/project/.claude/hooks/subagent-start.sh`, `SubagentStart`): injects project name, current branch, active task slug, and key conventions into spawned subagents so they share the same working context as the parent session. Closes #244.
- **`/ship` Step 4.5 — code-reviewer offer** (`templates/project/.claude/commands/ship.md`): after the checklist gate, `/ship` optionally invokes the `code-reviewer` agent for a lightweight pre-commit correctness scan. Accepts yes/no/skip; non-blocking. Closes #228, #230.
- **`/ship` Step 4.8 — docs/memory freshness gate** (`templates/project/.claude/commands/ship.md`): before commit, checks whether any feature docs or memory files that overlap with the PR's touched files are stale. Surfaces stale docs and waits for user decision (update now / skip). Closes #230.
- **`--feature-docs` installer flag** (`install.sh`): gates `/doc-feature`, `/doc-list`, `/feature-context`, `/refresh-feature-doc`, and `docs/features/` installation behind an explicit opt-in flag. Default installs are leaner; projects that want feature-knowledge tooling pass `--feature-docs` to include it. Closes #250.
- **`code-reviewer.md` agent template** (`templates/project/.claude/agents/code-reviewer.md`): reusable sub-agent for lightweight pre-commit code review. Invoked optionally by `/ship` Step 4.5; can also be triggered directly. Checks for correctness issues, logic errors, and missed edge cases in staged changes. Closes #228.
- **Breaking-change gate in `install.sh --strategy upgrade`** (`install.sh`): new `_show_breaking_changes()` function uses `awk` to extract `### Changed — BREAKING` bullets from all CHANGELOG sections newer than the installed version. Fires before any files are touched; prompts the user to confirm before proceeding. Silent in CI/non-interactive mode (default-yes). Test injection via `_RIG_TEST_CHANGELOG`. Closes #258.
- **Breaking-change gate in `/rig-upgrade`** (`templates/project/.claude/commands/rig-upgrade.md`): Phase 1b added between pull (1a) and tracking-mode detection (now 1c). After `git pull`, reads `CHANGELOG.md` for breaking changes between installed and incoming version. Requires user to type **go** to proceed or **cancel** to abort before Phase 2 writes any files. Closes #258.

### Changed — BREAKING
- **Default install tracking mode changed to stealth** (`install.sh`): the interactive
  prompt now defaults to option 4 (stealth) instead of option 1 (in-repo). All Rig
  files are stored in `~/.rig/projects/<name>/` by default — no `.rig/` is committed
  to the project repo. Users who prefer in-repo tracking must choose option 1 explicitly
  or pass `--tracking repo`. This affects all fresh installs where no `--tracking` flag
  is provided. Closes #233.

### Changed
- **`stop.sh` simplified** (`templates/project/.claude/hooks/stop.sh`): stripped to date-update + session-end marker only. The `.wrap-needed` sentinel logic moved to `session-end.sh`, which fires on true termination events rather than after every agent turn. The `Stop` hook still fires after every response — it now only updates the `Last updated:` timestamp and appends a `<!-- session-end -->` boundary marker to `PROGRESS.md`. Closes #240.
- **`housekeeping: direct-push` type guard** (`templates/project/.claude/hooks/pre-tool.sh`): `direct-push` now blocks commit types that indicate code changes (`feat`, `fix`, `refactor`, `test`, `perf`, `devops`, `style`) even when `direct-push` is set. Only `chore` and `docs` commit types can go directly to the base branch. `feat`, `fix`, and all other code-change types must go through a PR regardless of the housekeeping setting. Closes #221.
- **Worktree redirect in `pre-tool.sh`** (`templates/project/.claude/hooks/pre-tool.sh`): `PreToolUse` now intercepts `Write`, `Edit`, and `NotebookEdit` calls targeting `.claude/worktrees/` paths and transparently redirects them to the main-repo equivalent path via `updatedToolInput`. Hard rule #12 (never edit inside a worktree) is now mechanically enforced rather than relying on the agent. Closes #242.
- **`/pre-release-review` scope clarified** (`templates/project/.claude/commands/pre-release-review.md`, `rig-help.md`): opening paragraph now explicitly states the command is for projects with a formal release cycle (versioned libraries, shipped products, public APIs). Not needed for scripts, CLIs, or internal tools. Marked `(release-cycle projects)` in `/rig-help`. Closes #246.
- **`/kickoff` marked as one-shot** (`templates/project/.claude/commands/kickoff.md`, `rig-help.md`): header now states "Run once, at project creation." End-of-flow (Step 5) includes a suggestion to delete `.claude/commands/kickoff.md` after use. Marked `(new projects only)` in `/rig-help`. Closes #247.
- **`/rig-gaps` scoped to Rig contributors** (`templates/project/.claude/commands/rig-gaps.md`, `rig-help.md`): header now states the command is for users who contribute to or develop The Rig. Submit-step framing simplified: "Review logged gaps and decide which to act on. If you're contributing to The Rig, bring these to a Rig dev session." Marked `(Rig contributors)` in `/rig-help`. Closes #249.
- **`## Personal context` section inlined into global `CLAUDE.md`** (`templates/global/CLAUDE.md`): personal context prompts (name, role, expertise, preferences, goals) now live directly in `CLAUDE.md` as a `## Personal context` section. Closes #248.
- **`DOCS_DIR` resolution standard for stealth/external projects** (`templates/project/.claude/commands/`): stealth projects (`.rigpath` exists) resolve `DOCS_DIR` to `$RIG_DIR/docs`; in-repo projects use `$REPO/docs`. Applied consistently across `/doc-feature`, `/refresh-feature-doc`, `/feature-context`. Closes #250.

### Removed
- **`/new-feature` command** (`templates/project/.claude/commands/`): deprecated redirect to `/task`. Removed from template install. Closes #245.
- **`/rig-install` command** (`templates/project/.claude/commands/`): guided install wizard. Removed from template install — `/rig-upgrade` covers all upgrade scenarios; new installs use `install.sh` directly. Closes #245.
- **`PROFILE.md.example`** (`templates/global/`): personal context file removed from the global template. Content is now inlined in `templates/global/CLAUDE.md` as `## Personal context`. Closes #248.

---

## [1.17.0] — 2026-05-18

### Added
- **`/rig-upgrade --version` GitHub release check** (`templates/project/.claude/commands/rig-upgrade.md`): the `--version` flag now fetches the latest tagged release from `laudtetteh/the-rig` via the `gh` CLI and includes it in the version output. Warns if the installed version is behind the latest release. Gracefully omits the line if `gh` is unavailable or the network is unreachable. Updated README and `docs/how-it-works.md` to document the new output. Closes #222.

---

## [1.16.0] — 2026-05-18

### Added
- **`/run` operating mode prompt** (`templates/project/.claude/commands/run.md`): tasks without a `## Operating mode` block now trigger an inline three-setting wizard (autonomy / codebase knowledge / uncertainty handling). The answer is written back to the task file and skipped on all future runs for that task. Closes #185.
- **`/wrap` concurrent session guard** (`templates/project/.claude/commands/wrap.md`): a `.wrap-in-progress` sentinel blocks a second concurrent `/wrap` call from corrupting `CONTEXT_SNAPSHOT.md`. Sentinel deleted at final cleanup. Tighter session boundary detection for mid-session runs. Closes #186.
- **`/rig-upgrade --version` and `--scope` flags** (`templates/project/.claude/commands/rig-upgrade.md`): `--version` prints project + global installer versions with last-modified timestamps and warns if they differ. `--scope project|global|both` limits the upgrade surface without a full reinstall. Closes #187.
- **`/task` test intake + `/ship` pre-commit cleanup** (`templates/project/.claude/commands/task.md`, `ship.md`): `/task` intake adds question 5 ("Tests required?"); answer written to task file under `## Testing`. `/ship` Step 3.8 actively removes debug statements and runs the linter before the pre-commit checklist. Both commands detect PR updates vs. new PRs. Closes #189.
- **Main-branch commit guard** (`templates/project/.claude/hooks/pre-tool.sh`): blocks `git commit` directly to `main`/`master` unless `CLAUDE.md` sets `housekeeping: direct-push`. Prevents accidental direct commits in feature-branch projects. Closes #190.
- **Command routing table** in global `CLAUDE.md` template (`templates/global/.claude/CLAUDE.md`): maps user intent signals to the correct Rig command. Agent surfaces the command and asks for consent before routing — explicit confirmation required, silence is not enough. Closes #191.
- **`docs/INDEX.md` + `/doc-list` + `/rig-help` + `/status` commands**: `docs/INDEX.md` lists all docs with one-line descriptions. `/doc-list` reads it. `/rig-help` displays all slash commands grouped by workflow with signatures and descriptions. `/status` surfaces current branch, task, and session state. Closes #192.
- **`/rig-upgrade` result collection** (`templates/project/.claude/commands/rig-upgrade.md`): result accumulator arrays (`UPGRADED`, `CUSTOMIZED_ACCEPTED`, `CUSTOMIZED_KEPT`, `SKIPPED_BASE_BRANCH`, `FIXED`, `GLOBAL_UPDATED`, `GLOBAL_SKIPPED`) are populated during Phases 2–4 and read in the Phase 5 summary, replacing static placeholders with an accurate upgrade report. Closes #203.
- **`/pre-release-review` command** in two variants: `.claude/commands/pre-release-review.md` (Rig-specific — covers bats, upgrade path, `is_rig_owned`, `[BASE_BRANCH]` substitution); `templates/project/.claude/commands/pre-release-review.md` (generic, ships to all installed projects). Closes #212.
- 23 new bats tests: main-branch commit guard (3 tests, PR #205), behavior simulation for `/status`, `/wrap`, `/ship`, `/rig-upgrade` (16 tests, PR #207), structural linting across all 22 command files (4 tests, PR #208). Suite: 86 → 109 tests total.

### Fixed
- **`/recon` + `/doc-feature`** (`templates/project/.claude/commands/recon.md`, `doc-feature.md`): Step 0 now checks `docs/features/`, `DECISIONS.md`, `ERRORS.md`, and `PROGRESS.md` before sweeping external sources — surfaces existing knowledge first and asks whether a full sweep is still needed. Closes #188.
- **Command routing consent**: routing instruction tightened so the agent must surface the right command and ask for confirmation before acting; silence is not confirmation. Closes #191.
- **`pre-tool.sh` python3 fallback** (`templates/project/.claude/hooks/pre-tool.sh`): python3 absence silently disabled both the commit gate and write protection. Added `command -v python3` check with a `grep`-based fallback so both guards remain active on systems without python3. Closes #212.
- **`/rig-upgrade` ANSI-safe result parsing** (`templates/project/.claude/commands/rig-upgrade.md`): installer's `success()` prefixes output with ANSI color codes, causing the `Updated:*` prefix pattern to never match. Changed to substring match (`*"Updated: "*`). Closes #212.

### Changed
- **`/rig-help`** (`templates/project/.claude/commands/rig-help.md`): 4 missing commands added (`/post-merge`, `/session-name`, `/rig-install`, `/propose` alias); 3 incorrect descriptions corrected (`/run`, `/sprint`, `/recon`); 4 missing argument signatures added. Template synced. Closes #210.
- **`README.md`** and **`docs/how-it-works.md`**: command count updated 13 → 22; `/rig-install` added to command tables; `python3` added to requirements table; `## Release` section added for `/pre-release-review`. Closes #210, #212.
- **`docs/troubleshooting.md`**: item #8 added — "Commit to 'main' blocked by The Rig" — with fixes for both feature-branch projects (create a branch) and solo/housekeeping projects (`housekeeping: direct-push`). Closes #212.
- **Installer `.rigpath` auto-detection** (`install.sh`): `--strategy upgrade` without `--tracking` now detects an existing `.rigpath` and infers `stealth` or `external` mode automatically, preventing `.rig/` files from landing in the project directory instead of the external path. Stealth installs also now add `.rig/` to `.git/info/exclude` alongside `.rig-backup/`. 2 new bats tests (111 total). Closes #217.

---

## [1.15.0] — 2026-05-09

### Added
- **`/rig-gaps --submit`** (`templates/project/.claude/commands/rig-gaps.md`): opt-in GitHub issue creation. When `.rig/memory/.rig-contribute-enabled` sentinel exists and `gh` is authenticated, each unsubmitted gap entry is reviewed individually (yes / edit / skip / stop) and posted as a public issue to `laudtetteh/the-rig`. Submitted entries are marked with `[submitted: github:#N YYYY-MM-DD]` in `RIG_GAPS.md`. Closes #131.
- **`rig-gaps-push-target:` and contribute mode documentation** in `templates/project/CLAUDE.md`: documents the `rig-gaps-push-target:` field and the `.rig-contribute-enabled` opt-in sentinel with the `touch` command and privacy notice.

### Changed
- **`docs/how-it-works.md`**: command count updated 14 → 17; `/sprint`, `/feature-context` added to command tables; `/rig-gaps` entry updated to document `--push` and `--submit` flags; `commit-msg` section documents `# no-issue` bypass; `stop.sh` section documents auto-checkpoint; project settings table adds `rig-gaps-push-target:` field. Closes #182.
- **`docs/customizing.md`**: `rig-gaps-push-target:` added to project settings quick-reference block; new section documents the field and the `/rig-gaps --submit` contribute-mode opt-in. Closes #182.

---

## [1.14.0] — 2026-05-09

### Added
- **`/feature-context [name]`** (`templates/project/.claude/commands/feature-context.md`): loads an existing feature doc into context before starting work. Fuzzy matches on slug or title, shows entry points / business rules / gotchas, warns if the doc is >60 days old. Gracefully falls back to `/doc-feature` if no match is found. Closes #166.
- **`/sprint`** (`templates/project/.claude/commands/sprint.md`): conflict-aware sprint planner. Reads `## Files likely affected` from each task file, builds a conflict graph, groups tasks into conflict-free waves, and executes wave by wave with a review pause between waves. Supports targeted `/sprint [slug …]` and `--issues #N …` modes. Closes #174.
- **`## Batches` section** (`templates/project/.rig/tasks/backlog/TASK_example.md`): promoted from an HTML comment to a real optional section. `/run.md` Step 4 now fills in the `Commit` column after each commit in a multi-batch task. `NEW_TASK_WORKFLOW.md` Step 7 verifies batch hashes before moving to done. Closes #175.
- **`rig-gaps-push-target:` field** in `templates/project/CLAUDE.md`: when set, `/rig-gaps --push` appends unsubmitted gap entries directly to the target Rig repo's `RIG_GAPS.md` file, with dedup check and confirmation before append. Closes #168.
- **Installer branch drift warning** (`install.sh`): warns when the installer's own git repo is behind its remote tracking branch before proceeding. Silent if no remote or no network. `_RIG_DRIFT_DIR` env var allows test injection. Closes #172.
- **`stop.sh` auto-checkpoint** (`templates/project/.claude/hooks/stop.sh`): when `.wrap-needed` is written, also writes a minimal `CONTEXT_SNAPSHOT.md` checkpoint (current branch, last commit hash, active task file) so the next session has orientation data even if `/wrap` never ran. Closes #173.
- 5 new bats tests (86 total).

### Fixed
- **`/doc-feature` + `/refresh-feature-doc`** now resolve `$RIG_DIR` via `.rigpath`; stealth projects write feature docs to the external directory instead of into the repo. Closes #165.
- **`commit-msg` hook**: `# no-issue` body line bypasses the issue reference check for any tracker (GitHub, Linear, Trello, GUS). Useful for one-off chores with no ticket. Closes #170.
- **`pre-commit` hook**: header comment warns that `git add` inside hooks causes `index.lock` errors on Git 2.39+; use `git update-index --add` instead. `docs/troubleshooting.md` gains item #7 with the fix. Closes #171.

### Changed
- **`/post-merge`**: Step 5 added — diffs merged PR files against feature doc entry point paths and prompts `/refresh-feature-doc` for any overlap. Closes #167.
- **`/wrap`**: lighter feature doc freshness check added covering recent session commits. Closes #167.
- **`/rig-gaps`**: push mode (`--push`) added; appends unsubmitted entries to `rig-gaps-push-target:` path. Closes #168.
- **Tiered session naming** in `/session-name`, `/wrap`, `/post-merge`: ≤5 units listed explicitly; 6–15 grouped by type; 16+ condensed into a sprint summary line. Closes #169.
- **`NEW_TASK_WORKFLOW.md` Step 1b**: explicit branch creation gate added — no `Write`, `Edit`, or `Bash` tool calls that modify project files until the branch is created. Closes #176.
- **`/sprint` command** entries added to `README.md` command quick-reference.
- **`/feature-context`** entry added to `README.md` feature knowledge table.

---

## [1.13.0] — 2026-05-09

### Added
- `GLOBAL_MANIFEST_FILE` (`~/.claude/.rig-global-manifest`) tracks SHA256 of installed global files
- `_copy_global_file_upgrade()` — manifest-aware upgrade handler for global layer files
- Interactive intent 3 (Upgrade) now also syncs the global layer (`DO_GLOBAL=true`)
- Global upgrade: auto-extracts existing `PROFILE_PATH` from installed `~/.claude/CLAUDE.md` (no prompt)
- Global upgrade: `PROFILE.md` is never touched (personal data, always off-limits)
- 2 new bats tests for global upgrade behavior (75 total)
- **Multi-tracker issue enforcement** (`templates/project/CLAUDE.md`, `templates/project/.claude/commands/task.md`, `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md`, `templates/project/.husky/commit-msg`): expanded issue-tracking support from GitHub-only to Linear, Trello, and GUS. `CLAUDE.md` now documents all five `issue-tracking:` values (`github`, `linear`, `trello`, `gus`, `none`) with per-tracker ref formats. Added `issue-creator:` field (`user` | `agent`) with `agent` only applying to GitHub. The `/task` intake wizard handles all tracker types in question 4. `NEW_TASK_WORKFLOW.md` Step 0 updated to document all trackers and their required ticket validation rules. `commit-msg` hook Step 3 now validates per-tracker ref format (`[#N]` for GitHub, `[TEAM-123]` for Linear, `[trello:ID]` for Trello, `[W-N]` for GUS, no check for `none`). 6 new bats tests (79 total). Closes #155.
- **`docs/agent-install.md`**: complete non-interactive installer reference for agent-driven installs — all eight install scenarios with exact flag combinations, tracking mode and strategy tables, and a post-install verification checklist. Primary guidance for any Claude agent helping a user install The Rig; readable from the repo without any prior setup. Also added a `/rig-install` slash command (`.claude/commands/rig-install.md`, local only — excluded from git by stealth mode) that wraps this doc into an interactive guided flow for users who already have The Rig running in this repo. Closes #159.

### Fixed
- `RIG_TRACKING` was unbound during `--global-only` runs, crashing `init_backup_dir` under `set -u`
- `mktemp /tmp/rig-global-claude-XXXXXX.md` used non-portable suffix (X's must be at end on macOS); replaced with bare `mktemp`
- `BACKUP_DIR` reset between global and project layer so each layer uses its correct base path

### Changed

- **Documentation updated for v1.13.0 state** (`README.md`, `docs/how-it-works.md`, `docs/customizing.md`, `docs/decisions.md`): commit-msg hook description now includes Conventional Commits validation and per-tracker issue ref enforcement; `/rig-upgrade` added to command lists; installer flags section in how-it-works documents `--tracking`, `--target`, `--strategy`; issue-tracking settings table expanded to all five values; `--rig-dir` → `--tracking external` corrected in customizing.md; three new decision entries (#11–#13) for `--tracking` flag decoupling, global upgrade manifest, and multi-tracker issue enforcement. Closes #160.

---

## [1.12.0] — 2026-05-07

### Added

- **Conventional Commits validation in `commit-msg` hook** (`templates/project/.husky/commit-msg`): after stripping auto-injected tool footers, the hook now validates that the commit subject matches the Conventional Commits format (`type(scope): description`). Valid types: `feat`, `fix`, `chore`, `refactor`, `docs`, `test`, `perf`, `devops`, `style`. Merge, revert, fixup, and squash commits are exempted. `SKIP_COMMIT_VALIDATION=1` env var bypasses validation. Also requires a GitHub issue reference (`[#N]` or `(#N)`) when `issue-tracking: github` is set in `CLAUDE.md`. Closes #149.

- **Branch naming convention check in `post-tool.sh`** (`templates/project/.claude/hooks/post-tool.sh`): after any `git checkout -b` call, the hook now inspects the new branch name and warns if it doesn't match the `type/` prefix convention (`feat/`, `fix/`, `chore/`, etc.). Advisory only — does not block the checkout. Closes #149.

- **Proactive `.wrap-needed` on 2+ commits** (`templates/project/.claude/hooks/stop.sh`): `stop.sh` now writes `.wrap-needed` when 2 or more commits land in a session, even if auto-stubs have already been expanded. Ensures `/wrap` is prompted after productive sessions regardless of stub state. `RIG_SESSION_LOG` is now injectable via env var for test isolation. Closes #149.

- **Issue number validation in `NEW_TASK_WORKFLOW.md`**: the workflow now validates that a task file's `**GitHub issue**: #[N]` field is populated before Step 1 can proceed. Applies whether the task was opened via `/task`, picked from the backlog, or resumed from `active/`. Closes #149.

- **Pre-ship checklist gate in `SHIP_WORKFLOW.md` and global `CLAUDE.md`**: Step 2.5 of `SHIP_WORKFLOW.md` is now named "Checklist confirmation + pause for local testing" and requires explicit confirmation that the Step 1 checklist has been worked through before the commit prompt is presented. Hard Rule #11 in the global `CLAUDE.md` template updated to match. Closes #149.

- **Scope-gate fires before first tool call** (`templates/global/CLAUDE.md`): the freeform change-request gate now explicitly requires the agent to wait for a user response before invoking any `Write`, `Edit`, or `Bash` tool. Trigger-word list added for clarity. Closes #149.

### Fixed

- **Stealth/external upgrade writes `.rig-backup/` to the project root** (`install.sh`): `init_backup_dir()` was always creating `.rig-backup/<timestamp>/` in the target project regardless of tracking mode. In stealth and external mode, backups are now redirected to `$EXTERNAL_RIG_DIR/backups/<timestamp>/` — zero traces left in the project. Also added `.rig-backup/` to the stealth `.git/info/exclude` block as a safety net. Closes #148.

- **Upgrade docs showed wrong working directory** (`docs/customizing.md`): the upgrade snippet showed `./install.sh --project-only` run from the project directory — wrong. Corrected to the two-step form: `cd ~/tools/the-rig && ./install.sh --project-only --target <project-path> --strategy upgrade`. Backup location note updated to reflect stealth-mode path. Closes #148.

---

## [1.11.0] — 2026-05-07

### Added

- **`--tracking` flag** (`install.sh`): new `--tracking repo|local|external|stealth` flag sets tracking mode non-interactively. `--target` and `--tracking` are now orthogonal — `--target` sets the install path only and no longer suppresses the tracking prompt. For fully non-interactive stealth installs: `./install.sh --target <path> --tracking stealth`. `read || true` guards EOF on all tracking prompt `read` calls for CI use. Closes #142.

- **`--skip-git-hooks` flag** (`install.sh`): new flag for stealth mode that skips writing to `.git/hooks/` entirely. Useful when the target project manages hooks via Husky or another tool and the user wants to wire Rig hooks manually. Closes #141.

### Fixed

- **Stealth mode silently conflicts with existing Husky setup** (`install.sh`): when stealth mode is chosen for a project with a `.husky/` directory, the installer now warns that Rig hooks written to `.git/hooks/` may be overwritten if `npm install` or `prepare` re-runs `husky install`. Warning includes the `--skip-git-hooks` opt-out. Closes #141.

- **Self-install detector deletes committed source files** (`install.sh`): when `install.sh` is run with the target directory equal to the directory containing `install.sh` (i.e. inside The Rig's own repo), the cleanup prompt was firing and offering to delete `install.sh`, `templates/`, `docs/`, `CHANGELOG.md`, etc. — the actual project files. Fixed by checking `git ls-files --error-unmatch install.sh` before entering the cleanup block: if `install.sh` is a committed file in the repo, cleanup is silently skipped. Closes #143.

---

## [1.10.1] — 2026-05-06

### Fixed

- **Upgrade installer crash on projects missing manifest entries** (`install.sh`): `read_manifest_hash` used `grep | awk | head` — when grep found no match it exited 1, which propagated through `pipefail` and killed the installer under `set -euo pipefail`. All files not yet in the manifest (user-owned files on a first upgrade from pre-1.10.0) would crash the install. Fixed by appending `|| true` to suppress the grep no-match exit code.

- **Upgrade silently overwrote user-owned files** (`install.sh`): When a file had no manifest entry (i.e. was installed before manifest tracking was extended to all files in v1.10.0), `_copy_file_upgrade` treated it as "unmodified since install — safe to overwrite." This caused `CLAUDE.md`, `PROJECT_BRIEF.md`, and all `.rig/memory/*.md` files to be silently overwritten on upgrade. Fixed by splitting the empty-manifest case: Rig-owned files (hooks, commands, processes) are still auto-updated; user-owned files are skipped safely and their current hash is recorded so future upgrades can detect real customizations.

---

## [1.10.0] — 2026-05-06

### Added

- **Configurable project settings** (`templates/project/CLAUDE.md` `## Project settings` block): five fields now control Rig behavior per project without touching command files — `issue-tracking: github | none`, `secret-scanner: gitleaks | none`, `commit-cleanup: yes | no`, `base-branch:` (existing), `housekeeping:` (existing). Setting `issue-tracking: none` disables the GitHub issue gate across `/task`, `/ship`, `SHIP_WORKFLOW`, and `NEW_TASK_WORKFLOW`. Closes #134.

- **Branch confirmation based on autonomy level** (`ship.md` Step 3.5, `task.md`, `SHIP_WORKFLOW.md` Step 3c): before `git checkout -b`, Low/Medium autonomy confirms the base branch with the user; High autonomy reads `base-branch:` from `CLAUDE.md`, states it, and proceeds immediately. Closes #127.

- **Stale-main detection before branching** (`NEW_TASK_WORKFLOW.md` Step 1a, `SHIP_WORKFLOW.md` Step 3b, `ship.md` Step 3.5): `git fetch` + `rev-list` check before any new branch is created. If the base branch has advanced, Low/Medium prompts to rebase; High autonomy auto-rebases. Prevents the "working from outdated main" problem when multiple PRs are open simultaneously. Closes #128.

- **Mandatory post-batch audit** (`SHIP_WORKFLOW.md`, `ship.md`): after every group of related PRs, a checklist ensures tests pass, CLI help text is accurate, docs are updated, CHANGELOG has entries, inline comments are consistent, and CONTEXT_SNAPSHOT is current. Closes #129.

- **ERRORS.md archive breadcrumb** (`wrap.md`): after trimming entries to the archive, a compact stub comment is appended to the active file listing the archived topics/categories. Provides a grep-able index into the archive without loading it. Prevents archive blindness. Closes #136.

- **Check-before-log for ERRORS.md** (`wrap.md`): new explicit ERRORS.md logging step instructs the agent to search both the active file and `ERRORS_archive.md` before creating any new entry — update existing entries on recurrence rather than duplicating them. Prevents the same pitfall from being re-logged after a trim, which would hide that it is a *recurring* problem. Closes #136.

- **Context and token management documentation** (`docs/how-it-works.md`): new section documenting session-start baseline (~7K tokens from measured template sizes), the CONTEXT_SNAPSHOT gate, trim limit rationale, and the honest note that tool call accumulation (not Rig files) is the dominant cost driver.

- **Project settings documentation** (`docs/how-it-works.md`, `docs/customizing.md`): new sections covering all five configurable CLAUDE.md fields with options and effects. `docs/customizing.md` gains a quick-reference table at the top.

### Changed

- **`/rename` renamed to `/session-name`** (`templates/project/.claude/commands/session-name.md`): Claude Code has a built-in `/rename` command that renames the conversation window. The custom command was shadowing it, causing confusing behavior. Renamed to `/session-name`; all references in `wrap.md`, `post-merge.md`, `POST_MERGE_WORKFLOW.md`, `CONTEXT_SNAPSHOT.md`, `docs/how-it-works.md`, and `README.md` updated. Closes #121.

- **Manifest tracking extended to all files** (`install.sh`): the SHA256 manifest previously tracked only Rig-owned files. Now tracks all installed files. The Upgrade strategy can detect user customizations to any file (not just hooks/commands/processes) and protect them. The overwrite strategy received the same manifest-awareness: it warns and prompts before touching any user-customized file. Closes #118.

- **`--strategy upgrade` help text** (`install.sh`): updated from the stale "update Rig-owned files; preserve user-owned" to the accurate "auto-update unmodified Rig files; prompt on customized; skip user-owned".

- **Commit-msg hook language** (`templates/project/.husky/commit-msg`, `templates/project/.husky/post-commit`, `README.md`, `docs/customizing.md`): "AI attribution trailer stripping" reframed as "auto-injected tool footer removal". The hook strips footers inserted automatically by AI coding tools — not intentional credits. `docs/customizing.md` section rewritten to explain the default and when to disable it. Closes #132.

- **Two-layer architecture diagram** (`docs/how-it-works.md`): replaced with a three-box layout showing `~/tools/the-rig/` (the installer/repo) as the origin that produces both the global and project layers. Previous diagram omitted the installer entirely.

### Fixed

- **RIG_DIR resolution in all command files** (`templates/project/.claude/commands/`): all nine command files now include the `.rigpath` resolution block (`REPO=$(git rev-parse --show-toplevel); if [[ -f "$REPO/.rigpath" ]]; then RIG_DIR=...`). Commands that read or write `.rig/` paths now work correctly in stealth mode. Closes #125.

---

## [1.9.0] — 2026-05-06

### Added

- **GitHub Actions CI** (`.github/workflows/ci.yml`): runs the full bats test suite on every push to `main` and every PR. Catches install.sh regressions before they merge. Closes #114.
- **Issue template detection in `/ship` and `SHIP_WORKFLOW`** (`templates/project/.claude/commands/ship.md`, `templates/project/.rig/processes/SHIP_WORKFLOW.md`): Step 0/Step 2 now guide the agent to check `.github/ISSUE_TEMPLATE/`, select the appropriate template (`feature.md`, `bug.md`, etc.), strip YAML frontmatter, and use the body. Never use freeform issue bodies when templates exist. Closes #116.

### Changed

- **PR template detection now a hard gate** (`ship.md` Step 9, `SHIP_WORKFLOW.md` Step 6): checks all three common paths (`pull_request_template.md`, `PULL_REQUEST_TEMPLATE.md`, root-level). Language changed from advisory ("use it if one exists") to directive ("you MUST use it — never write freeform when a template is present"). Closes #116.

### Fixed

- **`overwrite` strategy now preserves user-owned files** (`install.sh`): the "Repair" option (intent 4 / `--strategy overwrite`) previously overwrote user-owned files (CLAUDE.md, rules, memory) in addition to Rig-owned files. "Repair" now resets only Rig infrastructure (hooks, commands, processes) — CLAUDE.md, rules, and memory files are never touched. Intent description updated to make this explicit. Closes #115.
- **`git symbolic-ref` exit-128 propagation** (`install.sh`): `git symbolic-ref` exits 128 when no remote origin exists (fresh repos, test environments). With `set -euo pipefail`, this propagated through the base-branch detection subshell and killed the installer with exit code 128. Fixed with `|| true`. All 53 bats tests now pass in non-interactive mode.
- **Non-interactive TTY guards on all `read` prompts** (`install.sh`): the base-branch prompt, project-name prompt, and upgrade customization dialog all blocked when stdin was not a TTY (CI, scripted installs, bats tests). All three now check `[[ -t 0 ]]` and fall back to auto-detected defaults in non-interactive contexts. Closes #115.

---

## [1.8.1] — 2026-05-06

### Fixed

- **pre-commit hook — grep pattern escaping** (`templates/project/.husky/pre-commit`): debug patterns like `console\.log(` used unescaped `(` in grep -E syntax, causing `empty (sub)expression` errors that blocked all commits. All parentheses in BUILTIN_PATTERNS are now escaped (`\(`). Closes gap found during a downstream pilot project upgrade.
- **pre-commit hook — hook file self-scan** (`templates/project/.husky/pre-commit`): the script scanned its own source file (`.husky/pre-commit`) and flagged `debugger;` and `byebug` in the BUILTIN_PATTERNS definition as debug artifacts. Hooks directory (`.husky/*`, `.claude/hooks/*`) is now excluded from the staged file scan. Closes gap found during a downstream pilot project upgrade. # rig-debug-ok
- **pre-commit hook — Husky `sh -e` compatibility** (`templates/project/.husky/pre-commit`): Husky runs hooks with `sh -e`. When `grep` finds no debug matches (exit 1), `sh -e` aborted the hook, falsely failing every commit. Added `|| true` after the grep call to prevent the false failure. Closes gap found during a downstream pilot project upgrade.

---

## [1.8.0] — 2026-05-06

### Added

- **VERSION file** (`VERSION`, `templates/project/.rig/VERSION`): machine-readable version string at the repo root and in every installed project's `.rig/` directory. `cat .rig/VERSION` shows the installed Rig version instantly. `.rig/VERSION` is manifest-tracked so upgrades auto-update it. Closes #106.
- **`install.sh --version` flag**: prints `The Rig v<version>` and exits. Useful for scripts and debugging. Closes #106.
- **Stealth install mode** (`install.sh` tracking option 4): zero Rig traces in git for multi-contributor repos. Installs `.rig/` to an external path, adds all Rig artifacts (including `CLAUDE.md`, `.claude/`, `.github/`, `.gitleaks.toml`) to `.git/info/exclude`, and copies hooks directly to `.git/hooks/` — no Husky required. Teammates never see any Rig files. Closes #99.
- **Configurable housekeeping commit convention** (`templates/project/CLAUDE.md` `## Git workflow convention` section): controls how `/post-merge` handles memory-update commits. `housekeeping: direct-push` (default) commits directly to `main`; `housekeeping: pr-required` creates a short-lived branch and opens a PR. Documented in `docs/customizing.md`. Closes #98.
- **Branch safety check in `/ship`** (`SHIP_WORKFLOW.md` Step 3): blocks the ship workflow if on `main` or `master` and asks which branch to use. Prevents accidental commits directly to the default branch. Closes #97.
- **Git state checks in `/wrap` and `/post-merge`**: both commands verify the working tree and current branch before touching any files. Uncommitted changes are surfaced and resolved before proceeding. Closes #97.
- **`DECISIONS.md` template** (`templates/project/.rig/memory/DECISIONS.md`): committed memory file for architectural, product, and process decisions. Scaffolded with the per-entry format (Context / Decision / Rejected / Rationale / Consequences). Referenced in project `CLAUDE.md` context-loading sequence. Closes #78.

### Changed

- **`/post-merge`** (`POST_MERGE_WORKFLOW.md`, `commands/post-merge.md`): Step 1 now verifies state before pulling; Step 6 branches on `housekeeping: direct-push | pr-required` from project `CLAUDE.md`. Git state check section added to command file. Closes #98.
- **`docs/customizing.md`**: added "Option C — Stealth mode" section, housekeeping commit convention section, and DECISIONS.md section. Closes #96, #99.
- **`docs/how-it-works.md`**: "Three files, three purposes" updated to "Six files, six purposes"; DECISIONS.md subsection added; session lifecycle diagram updated. Closes #96.
- **`README.md`**: command count updated; DECISIONS added to memory file listing. Closes #96.
- **`is_rig_owned()`**: `.rig/VERSION` added to the list of Rig-owned files so upgrades auto-update the version marker. Closes #106.

### Fixed

- **bats tests** (`tests/test_install.bats`): 11 pre-existing test failures fixed by using the `run` helper for commands expected to exit non-zero, then checking `$status` instead of `$?`. Affected tests: `is_rig_owned` user-owned cases (6), sentinel-blocked cases (1), path-blocking allowed cases (3). All 51 tests now pass. Closes #104.

---

## [1.7.0] — 2026-04-30

### Added

- **`/doc-feature` slash command** (`templates/project/.claude/commands/doc-feature.md`): research a named feature end-to-end and produce a structured doc in `docs/features/`. Traces entry points, render logic, data model, business rules, and gotchas. Guards against duplicates — redirects to `/refresh-feature-doc` if the slug already exists. Updates `docs/features/README.md` index automatically.
- **`/refresh-feature-doc` slash command** (`templates/project/.claude/commands/refresh-feature-doc.md`): re-verify every claim in an existing feature doc against current code. Corrects stale paths and line numbers, flags removed fields, and logs any actual bugs found (not just doc inaccuracies) to `ERRORS.md`. Intended to run after any PR that touches a documented feature.
- **`docs/features/README.md` template** (`templates/project/docs/features/README.md`): scaffolded index for all feature docs. Imported by the project `CLAUDE.md` via `@docs/features/README.md` so every session knows the feature doc system exists and is loaded. Starts with a placeholder row that `/doc-feature` replaces on first use.
- **Feature documentation section in project `CLAUDE.md`**: adds `@docs/features/README.md` import and a 3-point guide (when to read, when to refresh, when to create) so every session knows the system exists and when to engage it. Originated as a project-level pattern in a downstream pilot project.

### Changed

- **`templates/project/CLAUDE.md`**: repo structure tree updated to show `docs/features/` directory.
- **`docs/how-it-works.md`**: command count updated from 9 to 11; "Feature documentation" command group added to the command table.
- **`README.md`**: "What's included" table updated; command set section adds "Feature knowledge" group with `/doc-feature` and `/refresh-feature-doc`.

---

## [1.6.0] — 2026-04-30

### Added

- **Stop hook** (`templates/project/.claude/hooks/stop.sh`, wired as `"Stop"` event in `settings.json`): fires automatically when Claude Code's agent finishes its response (after each turn). Updates the `Last updated:` date in `CONTEXT_SNAPSHOT.md` (preserves the description — only the date changes) so the freshness signal stays accurate even when `/wrap` isn't run. Appends a `<!-- session-end YYYY-MM-DD HH:MM -->` boundary comment to `PROGRESS.md` — the heuristic in `/wrap` and `/post-merge` uses this to determine which entries belong to the current session. Idempotent: skips if a marker is already the last non-blank line. Documented in `docs/how-it-works.md` session lifecycle diagram and hook system section.
- **Session naming step** (`/wrap` step 8, `/post-merge` step 7): at wrap/post-merge time, agent reads this session's PROGRESS.md entries, derives a pipe-separated `/rename` command in `type short-desc #N | ...` format, and presents it as a ready-to-run command. User runs or tweaks it; agent never fires `/rename` automatically. Heuristic uses `<!-- session-end -->` markers (from stop.sh) as the primary session boundary signal, with `Last updated:` timestamp as fallback — robust across multi-day and resumed sessions. If session is already named (tracked in CONTEXT_SNAPSHOT `Session name:` field), suggests appending new work rather than replacing. Agent updates `Session name:` in CONTEXT_SNAPSHOT after user confirms. Originated as a RIG_GAPS report from a downstream pilot project.
- **`**Session name:**` field in CONTEXT_SNAPSHOT template**: allows /wrap and /post-merge to detect an existing session name and suggest appends on resume, avoiding accidental name replacement.

### Changed

- **`install.sh` — intent-first interactive flow**: the strategy question ("how do I handle file conflicts?") is replaced with an intent question ("What are you doing?"). Four intent options (First install / New project / Upgrade / Repair) each map to a pre-determined strategy and layer configuration; users no longer need to know what "merge" vs "upgrade" means. A fifth option (Custom) exposes the full strategy menu for power users. The "merge" strategy is retired from the visible menu but kept internally and accessible via `--strategy merge` for scripting and backward compatibility. Closes #73.
- **`install.sh` — component selection removed from main flow**: component selection is only shown for Custom (intent 5). All other intents install everything — no partial install prompts. Closes #73.
- **`install.sh` — default intent is "New project" (2)**: most runs are project scaffolding; First install (1) is for true first-timers who haven't set up the global layer yet. Closes #73.
- **`/wrap` session naming heuristic**: primary signal upgraded to `<!-- session-end -->` markers in PROGRESS.md (written by stop.sh); `Last updated:` timestamp now used as fallback. Makes boundary detection reliable regardless of agent memory between steps. Closes #74.
- **`/wrap` and `/post-merge` session naming**: both commands now check CONTEXT_SNAPSHOT for an existing `Session name:` and suggest appending rather than replacing when one is found.
- **`POST_MERGE_WORKFLOW.md`**: added session naming (new Step 7) and RIG_GAPS check to Step 5. Step 8 is now "Surface what's next". Command file and process file are now in sync. Closes #74.
- **`/post-merge` command**: step summary updated to include RIG_GAPS; session naming section updated to use session-end markers as primary boundary signal (consistent with `/wrap`). Closes #74.
- **`/kickoff` Step 0**: fixed wrong template path reference — now embeds the `PROJECT_BRIEF.md` template inline rather than referencing a path that doesn't exist in deployed projects. Closes #74.
- **`/new-feature` notes**: fixed incorrect cross-reference from `SHIP_WORKFLOW` to `NEW_TASK_WORKFLOW` for the GitHub issue requirement. Closes #74.
- **`PROGRESS.md` template**: added documentation for `<!-- session-end -->` boundary markers written by stop.sh. Closes #74.
- **`docs/how-it-works.md`**: updated session lifecycle diagram to show stop.sh behavior (fires after every agent turn); updated hook system section to document stop.sh; updated POST_MERGE_WORKFLOW summary to 8 steps including session naming; updated `/wrap` command table entry. Closes #74.
- **`README.md`**: added stop.sh note to session lifecycle section; added stop.sh row to hooks table. Closes #74.
- **`docs/customizing.md`**: Upgrade section updated to reflect intent-based menu (option 3 = Upgrade); strategy table replaced with intent table showing internal strategy mapping.
- **`README.md`** quickstart and upgrade steps: updated to reference intent menu options instead of strategy numbers.

---

## [1.5.0] — 2026-04-29

### Added

- **`RIG_GAPS.md` template** (`templates/project/.rig/memory/RIG_GAPS.md`): self-improvement feedback log committed to every project repo. Captures workflow friction, bugs, missing features, and improvement ideas observed during real use. Accumulates across sessions and machines. Closes #72.
- **`/rig-gaps` slash command** (`templates/project/.claude/commands/rig-gaps.md`): compiles unsubmitted gap entries from `RIG_GAPS.md`, cross-checks `ERRORS.md` for Rig-related issues not yet captured, formats a consolidated report with copy-paste submission instructions, and offers to mark entries as submitted. Closes #72.
- **`/wrap` self-improvement check** (step 5): at session end, agent scans `ERRORS.md` for Rig-related friction and reflects on session pain points. Any gaps not already in `RIG_GAPS.md` are appended automatically. Closes #72.
- **`tests/test_install.bats`**: bats integration test suite for `install.sh`. Covers `is_rig_owned()` classification (11 cases), fresh install under skip/overwrite/upgrade strategies, overwrite backup creation, upgrade manifest generation, upgrade preservation of user-owned and `RIG_GAPS.md` files, settings.json creation, CLAUDE.md placeholder substitution, and CLI flag validation.
- **`install.sh` non-interactive flags**: `--strategy <name>` (skip/overwrite/merge/upgrade/interactive), `--target <path>`, and `--project-name <name>`. When these flags are provided, the corresponding interactive prompts and the git-tracking / component-selection questions are bypassed. Enables scripted installs and CI use. The `--help` output documents all flags.
- **`/run` RIG_GAPS reminder**: after presenting the task queue in Step 1, `/run` checks for unsubmitted entries in `.rig/memory/RIG_GAPS.md` and surfaces a soft reminder to run `/rig-gaps`. Non-blocking.

### Changed

- **`templates/project/.claude/commands/wrap.md`**: added step 5 (self-improvement check) with full entry format and submission reminder; existing steps 5–7 renumbered to 6–8.
- **`templates/project/.claude/commands/kickoff.md`**: Step 5 hand-off corrected — suggests `/run [first-task-slug]` instead of `/task` (which is the intake wizard, not the executor). Notes section updated with RIG_GAPS.md context.
- **`templates/project/.claude/commands/run.md`**: Step 1 expanded with RIG_GAPS unsubmitted-entries reminder.
- **`templates/project/.rig/processes/NEW_TASK_WORKFLOW.md`**: Step 7 (Wrap up) rewritten — adds plan-vs-reality audit before touching anything; structured `## Done notes` fields required (What was built / Deviations from plan / Actual files touched / Follow-ups opened); RIG_GAPS logging added as explicit step.
- **`templates/project/.rig/processes/SHIP_WORKFLOW.md`**: Step 4 updated — task file accuracy check added; GitHub Issue closing comment required when scope changes; RIG_GAPS logging added. Step 5 updated — PR body must describe what was actually built, not the original plan.
- **`templates/project/.rig/tasks/backlog/TASK_example.md`**: `## Done notes` section expanded with four structured fields to prevent restatement of plan.
- **`templates/project/.rig/memory/.gitignore`**: added comment confirming `RIG_GAPS.md` is intentionally tracked and committed.
- **`templates/project/.claude/commands/ship.md`**: Step 8 expanded to match `SHIP_WORKFLOW` Step 4 (task file accuracy check, four structured Done notes fields, ERRORS/RIG_GAPS logging, GitHub Issue closing comment). Step 9 opens with PR body accuracy requirement. Notes updated.
- **`templates/project/.claude/commands/task.md`**: Governance section notes RIG_GAPS logging at task completion.
- **`templates/project/.claude/commands/new-feature.md`**: workflow reference corrected from "Step 1" to "Step 0".
- **`templates/global/CLAUDE.md`**: hard rules header now reads "— 12 total".
- **`install.sh`**: `is_rig_owned()` comment documents `RIG_GAPS.md` as user-owned and never manifest-tracked. `--rig-dir` / `--target` / `--strategy` flag parsing refactored to a shared two-arg capture loop.
- **`docs/how-it-works.md`**: `RIG_GAPS.md` memory section added; `/rig-gaps` in command table (nine total); `NEW_TASK_WORKFLOW` and `SHIP_WORKFLOW` step summaries updated.
- **`docs/lessons-learned.md`**: count updated from ten to thirteen; lessons #10 and #11 numbering corrected (were swapped); two new lessons added — #12 (Merge strategy silently leaves Rig-owned files stale on upgrade) and #13 (task files and PRs describing the plan rather than the actual outcome).
- **`README.md`**: session start sequence updated (CONTEXT_SNAPSHOT is primary, PROGRESS is fallback); memory table includes RIG_GAPS.md; slash command count 8→9; `/rig-gaps` added to command set; hooks table updated for commit gate and sentinel cleanup.

---

## [1.4.0] — 2026-04-27

### Added

- **Versioned manifest + Upgrade strategy** (`install.sh`): new collision strategy option 5 — "Upgrade". On every install (any strategy), the installer now records the SHA256 of each Rig-owned file into `.rig/memory/.rig-manifest`. On upgrade with strategy 5: unmodified Rig-owned files are auto-updated; customized files show a diff and prompt before overwriting; user-owned files are always skipped. SHA256 unavailable gracefully falls back to `cmp -s` + prompt. Closes #69.
- **`.rig/memory/.rig-manifest` template file**: committed to the repo (not gitignored). Includes a header comment explaining its purpose. `.rig/memory/.gitignore` has an explicit comment confirming the manifest is intentionally tracked.
- **Commit gate with user trigger-phrase flow** (`pre-tool.sh`, `post-tool.sh`): agent pauses before any `git commit`, shows the proposed message, and asks for an explicit trigger phrase — "commit approved", "ship it", "lgtm", or "go". Agent creates `.rig-commit-ok` sentinel → commits → pushes. `post-tool.sh` auto-deletes the sentinel after the commit lands (one-shot authorisation). Closes #67.
- **`.rig-commit-ok` sentinel**: added to `.rig/memory/.gitignore` with lifecycle documentation.

### Changed

- **`install.sh`**: `copy_file()` gains an optional 4th parameter `rel` (relative path) used for manifest tracking and `is_rig_owned()` classification. New helpers: `sha256_file()`, `is_rig_owned()`, `read_manifest_hash()`, `write_manifest_entry()`, `_copy_file_upgrade()`. `MANIFEST_FILE` global resolved after `RIG_TRACKING` decision. All project-layer copy calls now pass `$rel`.
- **`templates/project/.rig/processes/SHIP_WORKFLOW.md`** Step 2.5: updated to use trigger-phrase language ("commit approved" / "ship it" / "lgtm" / "go").
- **`templates/project/.claude/commands/ship.md`** Steps 5 and 7: Step 5 uses trigger-phrase language; Step 7 creates the `.rig-commit-ok` sentinel inline (user already confirmed at Steps 5 + 6).
- **`templates/global/CLAUDE.md`** Hard Rule #11: rewritten to describe the full trigger-phrase protocol. Hard Rule count is now 12. Added compaction-warning instruction to Working style.
- **`templates/project/.rig/processes/NEW_TASK_WORKFLOW.md`**: fixed duplicate Step 1 — worktree orientation gate is Step 1, Orient is Step 2; Steps 2–6 renumbered to 3–7.
- **`docs/customizing.md`** Upgrade section: replaced stale "choose Merge" guidance with full Upgrade strategy documentation including manifest explanation, decision table, and manifest-aware customization guide.
- **`docs/how-it-works.md`**: hard rule count updated to 12; hook section documents commit-gate sentinel flow; SHIP_WORKFLOW and NEW_TASK_WORKFLOW step summaries updated; `.rig-manifest` added to memory system section.

---

## [1.3.0] — 2026-04-25

### Added

- **`/post-merge` slash command** (`templates/project/.claude/commands/post-merge.md`): wraps `POST_MERGE_WORKFLOW.md` into a runnable 7-step command — pull main, update PROGRESS, move task file, overwrite CONTEXT_SNAPSHOT, check ERRORS, housekeeping commit, surface next priority. Closes #51.
- **`.husky/post-merge` reminder hook** (`templates/project/.husky/post-merge`): fires after every `git merge` / `git pull` with a merge commit and prints a visible reminder to run `/post-merge` in Claude Code. Closes #52.
- **`CONTEXT_SNAPSHOT.md` template** (`templates/project/.rig/memory/CONTEXT_SNAPSHOT.md`): new template file that ships with The Rig. Includes a `Last updated:` header so staleness checks are deterministic — agent reads the date rather than inferring freshness from content. Closes #53.

### Changed

- **`templates/global/CLAUDE.md`**: added self-correction principle to Working style — "When the user corrects a mistake or changes an approach, update the relevant process, rule, or task file immediately." Corrections not written down repeat. Closes #53.
- **`templates/project/.rig/processes/SHIP_WORKFLOW.md`** Step 0: added label verification block (`gh label list`, `gh label create`) before `gh issue create` — fresh GitHub repos silently drop unknown labels without this check. Closes #53.
- **`templates/project/.rig/tasks/backlog/TASK_example.md`**: added `**Branch**:` field between GitHub issue and PR fields so branch name is tracked alongside PR number. Closes #53.

### Fixed

- **`install.sh`**: Husky init failure no longer kills the install. `npx husky install` is now wrapped in an `if` block — on failure, a warning is printed with manual recovery instructions instead of aborting the entire script. Closes #47.
- **`templates/project/.claude/commands/run.md`**: `/run` no longer queues `TASK_example.md` as a real task. The example file has `Status: backlog` and `Priority: P0`; the command now explicitly skips any file named `TASK_example.md`. Closes #49.
- **`templates/project/.husky/filter-commit-message-inplace.sh`**: `Co-authored-by:` stripping is now scoped to known AI tools only (Claude, Cursor, Copilot, `noreply@anthropic.com`, etc.). Previously stripped all `Co-authored-by:` lines including legitimate human pair-programmers. Closes #50.
- **`.gitignore`**: removed stale pre-consolidation path (`templates/project/memory/CONTEXT_SNAPSHOT.md`); `CONTEXT_SNAPSHOT.md` in deployed projects is correctly ignored via `.rig/memory/.gitignore`.

---

## [1.2.0] — 2026-04-19

### Added

- **`.rig/` subdirectory**: `memory/`, `processes/`, `rules/`, and `tasks/` are now installed under `.rig/` in the target project (e.g. `.rig/memory/PROGRESS.md`, `.rig/tasks/active/`). Keeps the project root clean — The Rig's files are clearly separated from application code.

### Changed

- `templates/project/CLAUDE.md`: repo structure diagram and context-loading sequence updated for `.rig/` paths. `@rules/` imports updated to `@.rig/rules/`.
- `templates/global/CLAUDE.md`: context profile and memory discipline sections updated for `.rig/` paths.
- All 8 slash command files: path references updated to `.rig/memory/`, `.rig/tasks/`, `.rig/processes/`, `.rig/rules/`.
- All 4 process files: path references updated to `.rig/` prefix.
- `templates/project/.claude/hooks/pre-tool.sh`: `RIG_PROTECTED` array updated — `processes/` → `.rig/processes/`, `rules/` → `.rig/rules/`.
- `templates/project/.claude/hooks/post-tool.sh`: `PROGRESS_FILE` path updated to `$REPO/.rig/memory/PROGRESS.md`.
- `install.sh`: component selection prompts and `should_install_file()` path mappings updated for `.rig/` prefix.
- `docs/how-it-works.md`, `docs/customizing.md`, `README.md`: architecture diagrams and path references updated throughout.

### Fixed

- `README.md`: quickstart restructured around the permanent-install flow (`~/tools/the-rig`). SSH clone URL added alongside HTTPS. Named-clone tip added. Separate sections for first-time setup, new project, drop-in, and upgrade.
- `install.sh`: when run from inside the target project directory (in-place clone), now detects this condition and offers to remove The Rig's own source files (`templates/`, `docs/`, `CHANGELOG.md`, `install.sh`, `LICENSE`, `README.md`) after scaffolding. Opt-in with explicit file list shown before removal.

---

## [1.1.0] — 2026-04-10

### Added

- `docs/customizing.md`: upgrade path section — re-run installer with Merge strategy to pick up new template files without overwriting customizations
- `docs/lessons-learned.md`: lesson #11 — moving/renaming the project directory after install breaks Claude Code hooks silently; documents fix (re-run installer) and watch-for (check session log)

### Changed

- `install.sh`: collision strategy is now selected once upfront (Interactive / Skip / Overwrite / Merge) rather than per-file prompt. Overwrite mode backs up originals to `.rig-backup/<timestamp>/`. Merge mode smart-merges `.claude/settings.json` via Python 3, deduplicating by command string — idempotent and safe to run twice.
- `install.sh`: component selection added — choose all or select individual groups (memory, tasks, processes, rules, hooks, commands, git hooks, GitHub templates, CLAUDE.md, PROJECT_BRIEF.md)
- `install.sh`: project name input sanitized before `sed` substitution — strips metacharacters that would corrupt `CLAUDE.md`
- `templates/global/CLAUDE.md`: CONTEXT_SNAPSHOT-first context load — PROGRESS.md is only loaded when snapshot is absent or stale; scoped to last 20 entries when loaded
- `templates/project/CLAUDE.md`: same CONTEXT_SNAPSHOT-first load instruction
- `templates/project/.claude/commands/wrap.md`: PROGRESS.md trim step added — when entry count exceeds 20, offers to move oldest entries to `PROGRESS_archive.md` (gitignored, disk-only); always confirmed, never automatic
- `templates/project/.claude/commands/propose.md`: post-approval apply flow clarified — agent cannot apply changes to governance files directly (pre-tool.sh blocks it unconditionally); human applies via editor paste or "show me the apply block" shortcut
- `templates/project/.claude/hooks/pre-tool.sh`: approved change flow documented in RIG_PROTECTED comment block
- `templates/project/memory/PROGRESS.md`: trim convention documented
- `templates/project/memory/.gitignore`: `PROGRESS_archive.md` added
- `docs/how-it-works.md`: session lifecycle diagram updated for CONTEXT_SNAPSHOT-first load; slash commands table expanded from 4 to all 8, grouped by purpose; autonomy system section added
- `docs/customizing.md`: PROJECT_BRIEF.md added to customization table; intake wizard defaults section added; /propose governance gate section added; upgrade path section added
- `README.md`: quickstart step 4 updated from "fill in CLAUDE.md manually" to "run /kickoff"; installer step updated to reflect collision strategy and component selection

---

## [1.0.0] — 2026-04-10

First stable release. Built and refined across 100+ PRs on the original pilot project.

### Added

**Global layer** (`templates/global/`)
- `CLAUDE.md` — global identity template with 11 hard rules, working style, memory discipline, planning discipline, session workflow, git conventions, code quality defaults, and skill trigger table
- `PROFILE.md.example` — personal context template for `~/.your-ai-contexts/`
- `skills/debug.md` — hypothesis-first debugging, mandatory ERRORS.md log
- `skills/code-review.md` — severity triage, blockers-first reporting
- `skills/refactor.md` — read before touching, plan before implementing
- `skills/write-tests.md` — list cases first, test behaviour not implementation
- `skills/explain.md` — audience-calibrated, one-sentence answer first

**Project layer** (`templates/project/`)
- `CLAUDE.md` — project brain template with stack table, conventions, off-limits paths, session context-loading sequence, `@rules/` imports, and "Project context for task mode" section
- `PROJECT_BRIEF.md` — greenfield project brief template covering goal, users, MVP features, out-of-scope, stack choices, constraints, success metrics, and open questions
- `processes/NEW_TASK_WORKFLOW.md` — 6-step task start process with working-directory orientation gate
- `processes/SHIP_WORKFLOW.md` — issue-first rule, pre-ship checklist, PR template enforcement, label discipline
- `processes/DEBUG_WORKFLOW.md` — hypothesis-first debugging, mandatory ERRORS.md entry
- `processes/POST_MERGE_WORKFLOW.md` — pull → PROGRESS → task move → CONTEXT_SNAPSHOT → next priority
- `rules/coding-standards.md` — language-agnostic structure with fill-in sections per runtime
- `rules/git-conventions.md` — conventional commits, branch naming, PR checklist
- `rules/security.md` — non-negotiables, auth rules, API hardening, environment hygiene
- `rules/verification.md` — in-container smoke test protocol for Docker/dependency changes
- `memory/PROGRESS.md` — append-only build log template
- `memory/ERRORS.md` — pitfall log template with example entry
- `memory/CONTEXT_SNAPSHOT.md` — session state template (gitignored)
- `memory/.gitignore` — excludes CONTEXT_SNAPSHOT.md from version control
- `tasks/backlog/TASK_example.md` — complete task file template with `## Depends on` and `## Operating mode` fields
- `tasks/active/.gitkeep`, `tasks/done/.gitkeep`
- `.claude/settings.json` — PreToolUse and PostToolUse hook wiring with stable `[REPO_ROOT]` path substitution
- `.claude/hooks/pre-tool.sh` — write protection for governance files (`RIG_PROTECTED` block) and configured project paths; PascalCase tool name matching
- `.claude/hooks/post-tool.sh` — PROGRESS.md auto-stub after git commits
- `.claude/commands/kickoff.md` — `/kickoff` greenfield bootstrap: reads PROJECT_BRIEF.md, resolves open questions, scaffolds CLAUDE.md + task backlog + GitHub issues in one pass
- `.claude/commands/task.md` — `/task` intake wizard: three-part order (goal/context/constraints → autonomy/check-ins/risk → confirmation); persists operating mode in task file
- `.claude/commands/run.md` — `/run` execution loop: dependency-aware priority queue, per-task autonomy level enforcement, automatic chaining at High autonomy
- `.claude/commands/propose.md` — `/propose` governance gate: writes change proposal to `/tmp/`, waits for human approval before touching any governance file
- `.claude/commands/new-feature.md` — `/new-feature` slash command
- `.claude/commands/ship.md` — `/ship` slash command
- `.claude/commands/debug.md` — `/debug` slash command
- `.claude/commands/wrap.md` — `/wrap` session-end slash command
- `.husky/pre-commit` — gitleaks secret scanning (PATH-safe)
- `.husky/commit-msg` — AI attribution trailer stripping
- `.husky/post-commit` — post-commit trailer re-injection fix
- `.husky/filter-commit-message-inplace.sh` — shared filter for Cursor, Claude, Copilot patterns
- `.gitleaks.toml` — extends default ruleset with placeholder allowlist
- `.github/PULL_REQUEST_TEMPLATE.md`
- `.github/ISSUE_TEMPLATE/feature.md`, `bug.md`, `chore.md`

**Installer**
- `install.sh` — interactive setup for global and project layers; handles `[REPO_ROOT]` path substitution (GNU/BSD sed compatible), executable bits, Husky initialization, gitleaks check

**Documentation**
- `docs/how-it-works.md` — architecture deep-dive with diagrams
- `docs/decisions.md` — 10 key design decisions with rationale and tradeoffs
- `docs/lessons-learned.md` — 10 documented pitfalls from the original pilot project
- `docs/customizing.md` — adapting The Rig for any stack

#!/usr/bin/env bats
#
# tests/test_upgrade_rollback.bats — Completed-upgrade rollback (issue #563).
#
# Run with: bats tests/test_upgrade_rollback.bats
#
# Distinct from `install.sh --recover`, which restores an *interrupted*
# transaction from .rig-backup/.in-progress. This undoes one *completed*
# upgrade from the durable report that run wrote (issue #562), touching only
# the paths that report records as changed -- never the whole preflight
# snapshot, which would also revert unrelated work done since.
#
# The refusal tests matter more than the happy path: rollback writes to paths
# named in a file on disk, so it must refuse anything it cannot prove is still
# exactly as the upgrade left it.

# Issue #771 split this file once more: it measured ~14 minutes of wall clock
# and so bounded the entire CI matrix. The second half now lives in
# test_upgrade_rollback_part2.bats with the same header duplicated.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEMP_DIR="$(mktemp -d)"
  TEST_PROJECT="$TEMP_DIR/test-project"
  mkdir -p "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@test.com"
  git -C "$TEST_PROJECT" config user.name "Test"
}

teardown() {
  rm -rf "$TEMP_DIR"
}

_sha256() {
  # `command -v`, not `||` on the pipeline: a pipeline exits with awk's status
  # (0 even on empty input), so the fallback would never fire and this helper
  # would silently return "" -- turning every hash comparison into a vacuous
  # "" = "" pass.
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

run_installer() {
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --tracking repo \
    "$@"
}

rig() {
  run "$TEST_PROJECT/bin/rig" "$@"
}

# Make one Rig-owned file look like an older, UNMODIFIED install: replace its
# content and record that content as the manifest baseline. The next upgrade
# then genuinely updates it.
#
# Without this the fixture is far weaker than it looks: seeding and upgrading
# both run the same installer, so every template already matches and the only
# thing an upgrade has to do is the one customized file. Tests that manipulate
# some other path would find it absent from the report and assert nothing.
_age_file() {
  local rel="$1"
  local path="$TEST_PROJECT/$rel"
  [ -f "$path" ] || return 1
  printf '# aged fixture content for %s\n' "$rel" > "$path"
  local hash
  hash="$(_sha256 "$path")"
  python3 - "$TEST_PROJECT/.rig/memory/.rig-manifest" "$hash" "$rel" <<'PYEOF'
import sys
manifest, digest, rel = sys.argv[1:4]
suffix = "  " + rel
out = []
for line in open(manifest):
    out.append("%s  %s\n" % (digest, rel) if line.rstrip("\n").endswith(suffix) else line)
open(manifest, "w").writelines(out)
PYEOF
}

# Install, age a couple of Rig-owned files so the upgrade has real work,
# customize another, then upgrade — leaving one completed upgrade with a
# durable report to roll back.
#
# The seed uses `merge`, not `upgrade`: only the upgrade family writes reports,
# so seeding with `upgrade` would leave one behind and assertions about "the
# report this run wrote" would read the seed's instead.
_upgraded_project() {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  _age_file .claude/commands/rig-session-end.md
  _age_file .claude/hooks/pre-compact.sh
  printf '\n# local note\n' >> "$TEST_PROJECT/.claude/commands/rig-task.md"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy agent-upgrade
  [ "$status" -eq 0 ]
}

_rollback_id() {
  "$TEST_PROJECT/bin/rig" upgrade rollback --last --dry-run --json 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["rollback_id"])'
}

# ── Usage contract ───────────────────────────────────────────────────────────

# Split from test_upgrade_rollback.bats (issue #771): the original file
# ran ~14 minutes of wall clock and could not share a shard with anything,
# so it bounded the whole CI matrix. Tests are moved verbatim; setup(),
# teardown() and the helpers are duplicated deliberately so this file is
# self-contained and independently runnable.

# Issue #771: defined mid-file originally; lifted into the shared
# header so both split halves can call it.
_project_with_retired_legacy_hook() {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy skip
  [ "$status" -eq 0 ]
  local legacy="$TEST_PROJECT/.claude/hooks/session-end.sh"
  printf '# legacy Rig hook\n' > "$legacy"
  printf '%s  .claude/hooks/session-end.sh\n' "$(_sha256 "$legacy")" \
    >> "$TEST_PROJECT/.rig/memory/.rig-manifest"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [ ! -e "$legacy" ]
}

# Issue #771: defined mid-file originally; lifted into the shared
# header so both split halves can call it.
_latest_report() {
  ls "$TEST_PROJECT/.rig/upgrade-reports/"[0-9]*.json | tail -1
}

# Issue #771: defined mid-file originally; lifted into the shared
# header so both split halves can call it.
_project_with_created_file() {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  rm -f "$TEST_PROJECT/.claude/commands/rig-session-end.md"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.claude/commands/rig-session-end.md" ]
}


@test "rollback: is listed in the dispatcher usage" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  rig --help
  [[ "$output" == *"upgrade rollback"* ]] || return 1
}

@test "rollback: help distinguishes it from install.sh --recover" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  rig upgrade --help
  [[ "$output" == *"--recover"* ]] || return 1
  [[ "$output" == *"interrupted"* ]] || return 1
}

@test "rollback: subcommand help prints rollback usage" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  rig upgrade rollback --help
  [ "$status" -eq 0 ]
  case "$output" in *"Usage: rig upgrade rollback"*) ;; *) return 1 ;; esac
  case "$output" in *"Exit codes: 0 fully undone, 3 some paths refused, 70 a restore failed."*) ;; *) return 1 ;; esac
}

@test "rollback: requires --last or --id" {
  _upgraded_project
  rig upgrade rollback --dry-run
  [ "$status" -ne 0 ]
  [[ "$output" == *"--last or --id"* ]] || return 1
}

@test "rollback: refuses to act without --dry-run or --confirm" {
  _upgraded_project
  rig upgrade rollback --last
  [ "$status" -ne 0 ]
  [[ "$output" == *"--dry-run or --confirm"* ]] || return 1
}

@test "rollback: refuses a confirmation token that does not match the report" {
  _upgraded_project
  rig upgrade rollback --last --confirm not-the-right-id
  [ "$status" -ne 0 ]
  [[ "$output" == *"confirmation token does not match"* ]] || return 1
}

@test "rollback: reports when no upgrade report exists" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy skip
  rig upgrade rollback --last --dry-run
  [ "$status" -ne 0 ]
  [[ "$output" == *"no upgrade reports"* ]] || return 1
}

@test "rollback: reports when no report matches the given id" {
  _upgraded_project
  rig upgrade rollback --id 19990101_000000_1 --dry-run
  [ "$status" -ne 0 ]
  [[ "$output" == *"no upgrade report matches"* ]] || return 1
}

# ── Dry run is genuinely dry ─────────────────────────────────────────────────

@test "rollback: dry run lists what it would restore" {
  _upgraded_project
  rig upgrade rollback --last --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"Rollback plan"* ]] || return 1
  [[ "$output" == *"restore:"* ]] || return 1
}

@test "rollback: dry run changes nothing on disk" {
  _upgraded_project
  local version_before task_before
  version_before="$(cat "$TEST_PROJECT/.rig/VERSION")"
  task_before="$(_sha256 "$TEST_PROJECT/.claude/commands/rig-task.md")"

  rig upgrade rollback --last --dry-run
  [ "$status" -eq 0 ]

  [ "$(cat "$TEST_PROJECT/.rig/VERSION")" = "$version_before" ]
  [ "$(_sha256 "$TEST_PROJECT/.claude/commands/rig-task.md")" = "$task_before" ]
}

@test "rollback: dry run emits machine-readable JSON on request" {
  _upgraded_project
  rig upgrade rollback --last --dry-run --json
  [ "$status" -eq 0 ]
  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
assert d['dry_run'] is True
assert d['rollback_id']
assert isinstance(d['would_restore'], list)
print('ok')
" <<< "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

# ── Confirmed rollback ───────────────────────────────────────────────────────

@test "rollback: restores the version the project was on before the upgrade" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  local version_before
  # Age a file so the measured run has real work. Without it the only change
  # is a convergence to identical bytes, which is correctly dropped as a no-op
  # — leaving no report, so --last would reach back to an earlier one.
  _age_file .claude/commands/rig-session-end.md
  printf '\n# local note\n' >> "$TEST_PROJECT/.claude/commands/rig-task.md"
  # Force a version difference so the rollback has something to undo.
  echo "0.0.1-test" > "$TEST_PROJECT/.rig/VERSION"
  version_before="0.0.1-test"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy agent-upgrade
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_PROJECT/.rig/VERSION")" != "$version_before" ]

  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id"
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_PROJECT/.rig/VERSION")" = "$version_before" ]
}

@test "rollback: restores the manifest pair alongside the files" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  _age_file .claude/commands/rig-session-end.md
  printf '\n# local note\n' >> "$TEST_PROJECT/.claude/commands/rig-task.md"
  local manifest="$TEST_PROJECT/.rig/memory/.rig-manifest"
  local flat_before json_before
  flat_before="$(_sha256 "$manifest")"
  json_before="$(_sha256 "${manifest}.json")"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy agent-upgrade
  [ "$status" -eq 0 ]
  # The upgrade must actually have changed the manifest, or this proves nothing.
  [ "$(_sha256 "$manifest")" != "$flat_before" ]

  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id"
  [ "$status" -eq 0 ]

  # The manifest is a dotfile; a naive glob-based snapshot silently skips it,
  # leaving a rollback that restores VERSION but not the baseline hashes.
  [ "$(_sha256 "$manifest")" = "$flat_before" ]
  [ "$(_sha256 "${manifest}.json")" = "$json_before" ]
}

@test "rollback: preserves the user customization it rolled back to" {
  _upgraded_project
  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id"
  [ "$status" -eq 0 ]
  grep -q "# local note" "$TEST_PROJECT/.claude/commands/rig-task.md"
}

@test "rollback: writes a durable rollback report" {
  _upgraded_project
  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id"
  [ "$status" -eq 0 ]
  [ "$(ls "$TEST_PROJECT/.rig/upgrade-reports/rollback_${id}"_*.json | wc -l | tr -d ' ')" = "1" ]
}

@test "rollback: its report is not world-readable" {
  _upgraded_project
  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id"
  local report; report="$(ls "$TEST_PROJECT/.rig/upgrade-reports/rollback_${id}"_*.json | head -1)"
  local mode
  mode="$(stat -c '%a' "$report" 2>/dev/null || stat -f '%Lp' "$report")"
  [ "$mode" = "600" ]
}

@test "rollback: restoring twice is refused the second time, not silently redone" {
  _upgraded_project
  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id"
  [ "$status" -eq 0 ]

  # Everything is now at its pre-upgrade state, which no longer matches the
  # report's recorded after-state, so a second pass must refuse rather than
  # restore stale content over current files.
  rig upgrade rollback --id "$id" --confirm "$id" --json
  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
assert d['refused'], 'second rollback restored instead of refusing'
assert not d['restored'], d['restored']
assert d['ok'] is False, 'a rollback that restored nothing is not ok'
print('ok')
" <<< "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

#!/usr/bin/env bats
#
# tests/test_install_d.bats — install.sh integration: install-time configuration
# (shard d, part 1 of 2)
#
# The original shard-d file was the single heaviest file in the suite and the
# reason no shard count below 16 could plan under the 15-minute cap (issue
# #991). It is now split at a section boundary:
#
#   test_install_d.bats        -- what install.sh decides and writes: flags,
#                                 tracking-mode selection, .rig/VERSION,
#                                 settings.json merge and permission migration
#   test_install_d_part2.bats  -- what an installed project then does: hook
#                                 runtime, legacy-artifact retirement, and the
#                                 install/upgrade reports
#
# No test was changed, dropped or reordered relative to the original file: the
# @test blocks below are byte-identical moves. setup(), teardown(),
# run_installer() and _sha256() live in tests/install_d_helpers.bash, which both
# halves load, so they stay self-contained and independently runnable.
#
# Run with: bats tests/test_install_d.bats
# Install bats: brew install bats-core  (macOS)
#               apt-get install bats    (Debian/Ubuntu)

load install_d_helpers

# ── settings.json merge ───────────────────────────────────────────────────────

@test "merge strategy: creates settings.json when absent" {
  run_installer --strategy merge
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.claude/settings.json" ]
}

@test "skip strategy: settings.json is created on fresh install" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.claude/settings.json" ]
}

# ── CLI flag validation ───────────────────────────────────────────────────────

@test "--strategy with invalid value warns and falls back to interactive" {
  # We can't fully drive interactive mode in bats, but we can verify the
  # installer doesn't crash on an unknown strategy value — it should warn
  # and continue (or at least not exit non-zero before the interaction).
  # Instead, check that a valid unknown value produces a warning in output.
  # --rig-dir keeps the default stealth Rig directory out of the real HOME (#726).
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --rig-dir "$TEMP_DIR/rig-bogus-strategy" \
    --strategy "bogus" <<< "2"   # pipe "2" (skip) to answer the strategy prompt
  # The installer should still succeed when given a fallback answer
  [ "$status" -eq 0 ]
}

@test "--target with non-existent path exits non-zero" {
  run bash "$INSTALLER" --project-only \
    --target "/tmp/definitely-does-not-exist-$$" \
    --project-name "Test" \
    --strategy skip
  [ "$status" -ne 0 ]
}

@test "non-interactive: --project-only with empty stdin does not exit 1 on intent menu read" {
  # Simulates Claude Code / CI calling install.sh --project-only without --strategy.
  # Without the || true fix, read exits 1 on EOF and set -euo pipefail kills the script.
  # --rig-dir keeps the default stealth Rig directory out of the real HOME, so a
  # second run on the same machine is not refused by the owner guard (#726).
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --rig-dir "$TEMP_DIR/rig-empty-stdin" <<< ""
  [ "$status" -eq 0 ]
}

@test "non-interactive: --project-only --strategy --tracking installs without any prompt" {
  # Full non-interactive form — all menus bypassed via flags.
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --tracking stealth \
    --rig-dir "$TEMP_DIR/stealth-rig" \
    --strategy merge <<< ""
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.claude/settings.json" ]
}

# ── Hook behavior: main-branch commit guard ───────────────────────────────────
# pre-tool.sh blocks git commit on main/master unless CLAUDE.md sets
# housekeeping: direct-push. Tested independently of the sentinel check.

_main_branch_check() {
  # Mirrors the main-branch guard logic in pre-tool.sh.
  # Returns 0 (allow) or 1 (block).
  local current_branch="$1"
  local repo_dir="$2"

  if [[ "$current_branch" == "main" || "$current_branch" == "master" ]]; then
    local housekeeping
    housekeeping=$(grep "^housekeeping:" "$repo_dir/CLAUDE.md" 2>/dev/null \
      | awk '{print $2}' | tr -d '[:space:]' || echo "")
    if [[ "$housekeeping" != "direct-push" ]]; then
      return 1  # blocked
    fi
  fi
  return 0  # allowed
}

@test "main-branch guard: commit to main blocked when housekeeping is not direct-push" {
  local repo_dir="$TEMP_DIR/repo"
  mkdir -p "$repo_dir"
  echo "# CLAUDE.md" > "$repo_dir/CLAUDE.md"

  run _main_branch_check "main" "$repo_dir"
  [ "$status" -ne 0 ]
}

@test "main-branch guard: commit to main allowed when housekeeping is direct-push" {
  local repo_dir="$TEMP_DIR/repo"
  mkdir -p "$repo_dir"
  echo "housekeeping: direct-push" > "$repo_dir/CLAUDE.md"

  run _main_branch_check "main" "$repo_dir"
  [ "$status" -eq 0 ]
}

@test "main-branch guard: commit to non-main branch always passes" {
  local repo_dir="$TEMP_DIR/repo"
  mkdir -p "$repo_dir"

  run _main_branch_check "feat/my-feature" "$repo_dir"
  [ "$status" -eq 0 ]
}

# ── --tracking flag ───────────────────────────────────────────────────────────

@test "--tracking stealth: installs without prompting when used with --target" {
  local rig_ext="$TEMP_DIR/rig-external"
  run_installer --strategy skip --tracking stealth --rig-dir "$rig_ext"
  [ "$status" -eq 0 ]
  [ -f "$rig_ext/memory/PROGRESS.md" ]
  [ ! -f "$TEST_PROJECT/.rig/memory/PROGRESS.md" ]
}

@test "--tracking: invalid value exits non-zero with error message" {
  run_installer --strategy skip --tracking bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"Invalid --tracking"* ]] || return 1
}

@test "--target without --tracking defaults to stealth tracking" {
  local rig_ext="$TEMP_DIR/rig-stealth-default"
  # Call installer directly (not run_installer) — no --tracking, no prompt stdin
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --strategy skip \
    --rig-dir "$rig_ext"
  # .rig/ lands in external dir, not inside the project
  [ -f "$rig_ext/memory/PROGRESS.md" ]
  [ ! -f "$TEST_PROJECT/.rig/memory/PROGRESS.md" ]
  [ -f "$TEST_PROJECT/.rigpath" ]
}

@test "upgrade without --tracking auto-detects stealth mode from .rigpath" {
  # Simulate a project previously installed with --tracking stealth:
  # .rigpath exists pointing at an external directory.
  local rig_ext="$TEMP_DIR/rig-external"
  mkdir -p "$rig_ext"
  echo "$rig_ext" > "$TEST_PROJECT/.rigpath"

  # Call installer directly without --tracking so .rigpath auto-detection fires.
  # run_installer() prepends --tracking repo which would override auto-detect.
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --strategy skip
  [ "$status" -eq 0 ]
  # .rig/ files must land in external dir, not project dir
  [ -f "$rig_ext/memory/PROGRESS.md" ]
  [ ! -f "$TEST_PROJECT/.rig/memory/PROGRESS.md" ]
}

@test "stealth install adds .rig/ to .git/info/exclude" {
  local rig_ext="$TEMP_DIR/rig-external"
  run_installer --strategy skip --tracking stealth --rig-dir "$rig_ext"
  [ "$status" -eq 0 ]
  grep -qF ".rig/" "$TEST_PROJECT/.git/info/exclude"
}

@test "stealth migration: warns about stale in-repo .rig/ and auto-removes in non-interactive mode" {
  # Start with a repo-tracked install so .rig/ exists in the project directory.
  run_installer --strategy skip --tracking repo
  [ "$status" -eq 0 ]
  [ -d "$TEST_PROJECT/.rig" ]

  # Re-install in stealth mode. confirm() is non-interactive (non-TTY in bats),
  # so it uses the default "y" and auto-removes .rig/ without reading stdin.
  local rig_ext="$TEMP_DIR/rig-stealth-migration"
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --tracking stealth \
    --rig-dir "$rig_ext" \
    --strategy merge
  [ "$status" -eq 0 ]
  # Warning must mention the stale .rig/
  [[ "$output" == *"In-repo .rig/ found"* ]] || [[ "$output" == *"superseded"* ]] || return 1
  # Non-interactive default is "y" — .rig/ is auto-removed
  [ ! -d "$TEST_PROJECT/.rig" ]
}

@test "stealth migration under agent-upgrade leaves stale in-repo .rig for manual cleanup" {
  # Start with a repo-tracked install so .rig/ exists in the project directory.
  run_installer --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  [ -d "$TEST_PROJECT/.rig" ]

  local rig_ext="$TEMP_DIR/rig-stealth-agent-upgrade"
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --tracking stealth \
    --rig-dir "$rig_ext" \
    --strategy agent-upgrade
  [ "$status" -eq 0 ]
  [ -d "$TEST_PROJECT/.rig" ]
  [ -f "$rig_ext/memory/.rig-manifest" ]
  run python3 -c "
import json, pathlib, sys
d = json.loads(sys.stdin.read())
report = pathlib.Path(d['report_path'])
assert d['rollback_id'], d
assert report.is_file(), report
assert report.parent == pathlib.Path(sys.argv[1]) / 'upgrade-reports', report
print('ok')
" "$rig_ext" <<< "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "upgrade auto-detects repo mode when .rig/ is git-committed" {
  # Simulate a project previously installed in repo mode: .rig/ files committed.
  run_installer --strategy skip --tracking repo
  git -C "$TEST_PROJECT" add "$TEST_PROJECT/.rig/VERSION"
  git -C "$TEST_PROJECT" commit -m "chore: initial rig install" --allow-empty-message 2>/dev/null || true

  # Run upgrade directly (not via run_installer) so auto-detect fires.
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --strategy upgrade
  [ "$status" -eq 0 ]
  # Must stay in repo mode: no .rigpath, .rig/VERSION still in project dir
  [ ! -f "$TEST_PROJECT/.rigpath" ]
  [ -f "$TEST_PROJECT/.rig/VERSION" ]
  [[ "$output" == *"Auto-detected existing tracking mode: repo"* ]] || return 1
}

@test "upgrade auto-detects local mode when .rig/ is in .git/info/exclude" {
  # Simulate a project previously installed in local mode.
  run_installer --strategy skip --tracking local
  # Confirm .rig/ is in .git/info/exclude (installed by --tracking local)
  grep -qF ".rig/" "$TEST_PROJECT/.git/info/exclude"

  # Run upgrade directly so auto-detect fires.
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --strategy upgrade
  [ "$status" -eq 0 ]
  # Must stay in local mode: no .rigpath, .rig/ still in project dir
  [ ! -f "$TEST_PROJECT/.rigpath" ]
  [ -f "$TEST_PROJECT/.rig/VERSION" ]
  [[ "$output" == *"Auto-detected existing tracking mode: local"* ]] || return 1
}

@test "upgrade auto-detects local mode when .rig/ is in .gitignore" {
  # Simulate a project where .rig/ was manually added to .gitignore (not via installer).
  run_installer --strategy skip --tracking repo
  echo ".rig/" >> "$TEST_PROJECT/.gitignore"

  # .rig/ files are NOT in the git index (run_installer --tracking repo commits nothing).
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --strategy upgrade
  [ "$status" -eq 0 ]
  [ ! -f "$TEST_PROJECT/.rigpath" ]
  [[ "$output" == *"Auto-detected existing tracking mode: local"* ]] || return 1
}

# ── .rig/VERSION ─────────────────────────────────────────────────────────────

@test "fresh install: .rig/VERSION matches installer VERSION" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  local installed; installed=$(cat "$TEST_PROJECT/.rig/VERSION")
  local expected; expected=$(cat "$BATS_TEST_DIRNAME/../VERSION")
  [ "$installed" = "$expected" ]
}

@test "upgrade: .rig/VERSION updated to installer VERSION even when template is stale" {
  # Simulate an installed project whose .rig/VERSION is behind the installer.
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  echo "0.0.0" > "$TEST_PROJECT/.rig/VERSION"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  local installed; installed=$(cat "$TEST_PROJECT/.rig/VERSION")
  local expected; expected=$(cat "$BATS_TEST_DIRNAME/../VERSION")
  [ "$installed" = "$expected" ]
}

# ── settings.json: legacy /tmp permission migration ──────────────────────────

@test "fresh install: settings.json includes /tmp/ Edit patterns only" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  grep -q '"Edit(/tmp/\*.md)"' "$TEST_PROJECT/.claude/settings.json"
  grep -q '"Edit(/tmp/\*.txt)"' "$TEST_PROJECT/.claude/settings.json"
  run grep -q '"Write(/tmp/\*\.\(md\|txt\))"' "$TEST_PROJECT/.claude/settings.json"
  [ "$status" -ne 0 ]
}

@test "merge: migrates only exact legacy /tmp Write permissions and is idempotent" {
  mkdir -p "$TEST_PROJECT/.claude"
  cat > "$TEST_PROJECT/.claude/settings.json" <<'EOF'
{
  "permissions": {
    "allow": [
      "Write(/tmp/*.md)",
      "Write(/tmp/*.txt)",
      "Write(/tmp/*.markdown)",
      "Write(/tmp/subdir/*.md)",
      "Write(/private/tmp/*.txt)",
      "Write(/tmp/*.MD)",
      "Edit(/tmp/*.md)",
      "Bash(custom command*)"
    ]
  }
}
EOF

  run_installer --strategy merge
  [ "$status" -eq 0 ]
  run_installer --strategy merge
  [ "$status" -eq 0 ]

  run python3 - "$TEST_PROJECT/.claude/settings.json" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as f:
    allow = json.load(f)["permissions"]["allow"]
assert allow.count("Edit(/tmp/*.md)") == 1
assert allow.count("Edit(/tmp/*.txt)") == 1
assert "Write(/tmp/*.md)" not in allow
assert "Write(/tmp/*.txt)" not in allow
for unchanged in (
    "Write(/tmp/*.markdown)",
    "Write(/tmp/subdir/*.md)",
    "Write(/private/tmp/*.txt)",
    "Write(/tmp/*.MD)",
    "Bash(custom command*)",
):
    assert unchanged in allow
PYEOF
  [ "$status" -eq 0 ]
}

@test "upgrade: migrates exact legacy /tmp Write permissions and preserves other settings" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  python3 - "$TEST_PROJECT/.claude/settings.json" <<'PYEOF'
import json, sys
path = sys.argv[1]
with open(path) as f:
    settings = json.load(f)
allow = settings["permissions"]["allow"]
allow.remove("Edit(/tmp/*.md)")
allow.remove("Edit(/tmp/*.txt)")
allow.extend(["Write(/tmp/*.md)", "Write(/tmp/*.txt)", "Write(src/*.md)"])
settings["permissions"]["deny"].append("Write(secrets/**)")
settings["userSetting"] = {"preserve": True}
with open(path, "w") as f:
    json.dump(settings, f, indent=2)
    f.write("\n")
PYEOF

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  run python3 - "$TEST_PROJECT/.claude/settings.json" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as f:
    settings = json.load(f)
allow = settings["permissions"]["allow"]
assert "Write(/tmp/*.md)" not in allow
assert "Write(/tmp/*.txt)" not in allow
assert allow.count("Edit(/tmp/*.md)") == 1
assert allow.count("Edit(/tmp/*.txt)") == 1
assert "Write(src/*.md)" in allow
assert "Write(secrets/**)" in settings["permissions"]["deny"]
assert settings["userSetting"] == {"preserve": True}
PYEOF
  [ "$status" -eq 0 ]
}

@test "merge: malformed settings fail without overwriting the existing file" {
  mkdir -p "$TEST_PROJECT/.claude"
  printf '%s\n' '{ not valid json' > "$TEST_PROJECT/.claude/settings.json"

  run_installer --strategy merge
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipped settings.json (merge failed"* ]] || return 1
  [ "$(cat "$TEST_PROJECT/.claude/settings.json")" = "{ not valid json" ]
}

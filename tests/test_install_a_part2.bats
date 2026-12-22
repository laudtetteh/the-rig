#!/usr/bin/env bats
#
# tests/test_install_a.bats — Integration tests for install.sh (shard a)
#
# One of five files (test_install_a.bats .. test_install_e.bats) mechanically
# split from the original tests/test_install.bats (259 tests in one file,
# ~39% of the whole suite) for CI parallelism -- see
# .rig/memory/CI_PERFORMANCE_AUDIT_2026-08-09.md and issue #505. Each file is
# a pure move of complete, unmodified @test blocks along the original file's
# own "# ── section ───" boundaries -- no test content changed. setup(),
# teardown(), run_installer(), and two helpers that were called from outside
# their originally-defining section (_sentinel_check, _sha256) are
# duplicated identically into every file's header so each remains fully
# self-contained and independently runnable.
#
# Run with: bats tests/test_install_a.bats
# Install bats: brew install bats-core  (macOS)
#               apt-get install bats    (Debian/Ubuntu)
#
# These tests call install.sh with --strategy, --target, and --project-name
# flags to drive non-interactive installation into temporary directories.
# Each test is fully isolated — temp dirs are created and destroyed per test.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

# ── Helpers ───────────────────────────────────────────────────────────────────

setup_file() {
  local shared_project="$BATS_FILE_TMPDIR/provenance-project"
  mkdir -p "$shared_project"
  git -C "$shared_project" init -q
  git -C "$shared_project" config user.email "test@test.com"
  git -C "$shared_project" config user.name "Test"
  bash "$INSTALLER" --project-only \
    --target "$shared_project" \
    --project-name "TestProject" \
    --tracking repo \
    --strategy upgrade >/dev/null
}

teardown_file() {
  rm -rf "$BATS_FILE_TMPDIR/provenance-project"
}

setup() {
  # Create an isolated temp dir and a bare git repo inside it for each test.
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

run_installer() {
  # Convenience wrapper: always project-only, into TEST_PROJECT, with a fixed name.
  # Defaults to --tracking repo so tests remain isolated in TEMP_DIR.
  # Tests that need stealth/external tracking pass --tracking explicitly (overrides).
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --tracking repo \
    "$@"
}

copy_shared_provenance_project() {
  rm -rf "$TEST_PROJECT"
  mkdir -p "$TEST_PROJECT"
  cp -R "$BATS_FILE_TMPDIR/provenance-project/." "$TEST_PROJECT/"
}


# Hoisted into every split file's shared header -- _sentinel_check() is called
# from outside the section that originally defined it in test_install.bats.
_sentinel_check() {
  # Mirrors the sentinel logic in pre-tool.sh.
  # Returns 0 (allow) or 1 (block).
  local tool_name="$1"
  local rig_dir="$2"
  local sentinel
  if sentinel="$(git -C "$rig_dir" rev-parse --git-path rig-commit-ok 2>/dev/null)"; then
    case "$sentinel" in /*) ;; *) sentinel="$rig_dir/$sentinel" ;; esac
  else
    sentinel="$rig_dir/.git/rig-commit-ok"
  fi

  if [[ "$tool_name" == "Bash" ]]; then
    # Simulate checking stdin for a git commit command
    local input="$3"
    if echo "$input" | grep -q "git commit"; then
      if [[ ! -f "$sentinel" ]]; then
        return 1  # blocked
      fi
    fi
  fi
  return 0  # allowed
}

# Hoisted into every split file's shared header -- _sha256() is called
# from outside the section that originally defined it in test_install.bats.
_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

# ── Overwrite strategy ────────────────────────────────────────────────────────

# Split from test_install_a.bats (issue #771): the original file ran
# ~11 minutes of wall clock and could not share a shard with anything,
# so it bounded the whole CI matrix. Tests are moved verbatim; setup(),
# setup_file(), teardown() and the helpers are duplicated deliberately
# so this file is self-contained and independently runnable.

# Issue #771: defined mid-file originally; lifted into the shared
# header so both split halves can call it.
matrix_upgrade_case() {
  local tracking="$1" agent="$2" project rig_dir state_file settings_file
  project="$TEMP_DIR/matrix-${tracking}-${agent}"
  mkdir -p "$project"
  git -C "$project" init -q
  git -C "$project" config user.email "test@test.com"
  git -C "$project" config user.name "Test"
  rig_dir="$TEMP_DIR/rig-${tracking}-${agent}"
  local args=(--project-only --target "$project" --project-name MatrixProject
    --strategy upgrade --project-agent "$agent" --tracking "$tracking")
  if [[ "$tracking" == external || "$tracking" == stealth ]]; then
    args+=(--rig-dir "$rig_dir")
  fi

  bash "$INSTALLER" "${args[@]}" >/dev/null 2>&1
  printf '\n# preserved matrix customization\n' >> "$project/CLAUDE.md"
  if [[ "$tracking" == external || "$tracking" == stealth ]]; then
    state_file="$rig_dir/install-targets.json"
  else
    state_file="$project/.rig/install-targets.json"
  fi
  [ -f "$state_file" ]
  printf '0.1.0\n' > "$(dirname "$state_file")/VERSION"

  bash "$INSTALLER" "${args[@]}" >/dev/null 2>&1
  grep -q 'preserved matrix customization' "$project/CLAUDE.md"
  if [[ "$agent" == claude || "$agent" == both ]]; then
    settings_file="$project/.claude/settings.json"
  else
    settings_file="$project/.codex/hooks.json"
  fi
  [ -f "$settings_file" ]
}

# Issue #771: defined mid-file originally; lifted into the shared
# header so both split halves can call it.
_ship_create_commit_sentinel() {
  # Mirrors Step 7 sentinel creation in /rig-ship.
  local rig_dir="$1" value
  if value="$(git -C "$rig_dir" rev-parse --git-path rig-commit-ok 2>/dev/null)"; then
    case "$value" in /*) ;; *) value="$rig_dir/$value" ;; esac
  else
    value="$rig_dir/.git/rig-commit-ok"
  fi
  touch "$value"
}

# Issue #771: defined mid-file originally; lifted into the shared
# header so both split halves can call it.
_worktree_redirect_path() {
  # Mirrors the worktree redirect logic in pre-tool.sh.
  # Prints the redirected path, or nothing if not a worktree path.
  local path="$1"
  echo "$path" | python3 -c "
import re, sys
path = sys.stdin.read().strip()
m = re.match(r'^(.*)/\.claude/worktrees/[^/]+(/.*|$)', path)
if not m:
    sys.exit(0)
print(m.group(1) + (m.group(2) if m.group(2) else '/'))
" 2>/dev/null || true
}


@test "upgrade strategy: rewrites generated settings paths after project relocation" {
  run_installer --strategy skip --subagents
  [ "$status" -eq 0 ]

  local old_project="$TEST_PROJECT"
  local old_abs; old_abs="$(cd "$old_project" && pwd)"
  local moved_project="$TEMP_DIR/moved-project"
  mv "$old_project" "$moved_project"
  TEST_PROJECT="$moved_project"
  local new_abs; new_abs="$(cd "$TEST_PROJECT" && pwd)"
  grep -qF "$old_abs/.claude/hooks/" "$TEST_PROJECT/.claude/settings.json"

  run_installer --strategy upgrade --subagents
  [ "$status" -eq 0 ]
  grep -qF "$new_abs/.claude/hooks/" "$TEST_PROJECT/.claude/settings.json"
  if grep -qF "$old_abs/.claude/hooks/" "$TEST_PROJECT/.claude/settings.json"; then return 1; fi
  [[ "$output" == *"Updated moved-project paths in .claude/settings.json"* ]] || return 1

  cp "$TEST_PROJECT/.claude/settings.json" "$TEMP_DIR/settings-after-move.json"
  run_installer --strategy upgrade --subagents
  [ "$status" -eq 0 ]
  cmp -s "$TEMP_DIR/settings-after-move.json" "$TEST_PROJECT/.claude/settings.json"
}

@test "upgrade strategy: refuses an external .rigpath symlink without following it" {
  local rig_ext="$TEMP_DIR/external-rig"
  run_installer --strategy skip --tracking stealth --rig-dir "$rig_ext"
  [ "$status" -eq 0 ]

  local pointer="$TEST_PROJECT/.rigpath"
  local outside_pointer="$TEMP_DIR/outside-rigpath"
  printf '%s\n' "$rig_ext" > "$outside_pointer"
  rm "$pointer"
  ln -s "$outside_pointer" "$pointer"

  run_installer --strategy upgrade --tracking stealth --rig-dir "$rig_ext"
  [ "$status" -eq 1 ]
  [ -L "$pointer" ]
  [ "$(cat "$outside_pointer")" = "$rig_ext" ]
  [[ "$output" == *"Refusing a symlinked .rigpath pointer"* ]] || return 1
  [[ "$output" != *"Rig directory already belongs to another project"* ]] || return 1
}

@test "agent-plan refuses a symlinked .rigpath before planning without following it" {
  # The ownership preflight now rejects symlinked pointers before a plan can
  # be generated. Preserve the no-write guarantee for this earlier conflict.
  local rig_ext="$TEMP_DIR/external-rig"
  run_installer --strategy skip --tracking stealth --rig-dir "$rig_ext"
  [ "$status" -eq 0 ]

  local pointer="$TEST_PROJECT/.rigpath"
  local outside_pointer="$TEMP_DIR/outside-rigpath"
  printf '%s\n' "$rig_ext" > "$outside_pointer"
  rm "$pointer"
  ln -s "$outside_pointer" "$pointer"

  local manifest="$rig_ext/memory/.rig-manifest"
  local manifest_before; manifest_before="$(_sha256 "$manifest")"
  run_installer --strategy agent-plan --tracking stealth --rig-dir "$rig_ext"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Refusing a symlinked .rigpath pointer"* ]] || return 1
  [[ "$output" != *"Rig directory already belongs to another project"* ]] || return 1
  # Zero writes: agent-plan must never mutate the symlink itself, the Rig
  # directory, or create a snapshot.
  [ -L "$pointer" ]
  [ "$(cat "$outside_pointer")" = "$rig_ext" ]
  [ "$(_sha256 "$manifest")" = "$manifest_before" ]
  [ ! -d "$rig_ext/preflight-snapshots" ]
}


@test "upgrade matrix: repo Claude direct jump preserves customization" {
  matrix_upgrade_case repo claude
}

@test "upgrade matrix: local Codex direct jump preserves customization" {
  matrix_upgrade_case local codex
}

@test "upgrade matrix: external dual-provider direct jump preserves customization" {
  matrix_upgrade_case external both
}

@test "upgrade matrix: stealth dual-provider direct jump preserves customization" {
  matrix_upgrade_case stealth both
}

@test "upgrade strategy: preserves a legacy Codex artifact with no manifest entry" {
  run_installer --strategy merge --project-agent codex
  [ "$status" -eq 0 ]

  local hook="$TEST_PROJECT/.codex/hooks/rig-adapter.sh"
  local manifest="$TEST_PROJECT/.rig/memory/.rig-manifest"
  printf '\n# legacy customization\n' >> "$hook"
  grep -v '  .codex/hooks/rig-adapter.sh$' "$manifest" > "$TEMP_DIR/manifest"
  mv "$TEMP_DIR/manifest" "$manifest"

  run_installer --strategy upgrade --project-agent codex
  [ "$status" -eq 0 ]
  [[ "$output" == *"Preserved untracked Codex artifact: .codex/hooks/rig-adapter.sh"* ]] || return 1
  grep -q 'legacy customization' "$hook"
  grep -q '  .codex/hooks/rig-adapter.sh$' "$manifest"
}

@test "upgrade strategy: auto-updates unmodified Rig-owned file on re-install" {
  # First install
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]

  # Tamper with a Rig-owned file to simulate a newer Rig version
  local hook="$TEST_PROJECT/.claude/hooks/pre-tool.sh"
  local original_content
  original_content="$(cat "$hook")"

  # Overwrite with different content simulating "old version"
  echo "# OLD VERSION" > "$hook"

  # The manifest still has the hash of the original (first install), so
  # the current file hash differs from manifest → treated as customized.
  # Re-run with upgrade — since hash ≠ manifest, it would prompt.
  # We can't fully test the prompt path non-interactively, but we CAN verify
  # that a file whose hash MATCHES the manifest is auto-updated silently.

  # Reset the file to match what the manifest recorded (simulates unmodified)
  echo "$original_content" > "$hook"

  # Second install with upgrade — should auto-update silently (status 0, no prompt)
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
}

@test "upgrade strategy: never overwrites user-owned files" {
  # First install to set up everything
  run_installer --strategy overwrite
  [ "$status" -eq 0 ]

  # Write distinctive content to a user-owned file
  echo "MY CUSTOM RULES" > "$TEST_PROJECT/CLAUDE.md"

  # Upgrade run must not touch CLAUDE.md
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]

  grep -q "MY CUSTOM RULES" "$TEST_PROJECT/CLAUDE.md"
}

@test "upgrade strategy: never overwrites RIG_GAPS.md" {
  run_installer --strategy overwrite
  [ "$status" -eq 0 ]

  echo "## 2099-01-01 — My Custom Gap" > "$TEST_PROJECT/.rig/memory/RIG_GAPS.md"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]

  grep -q "My Custom Gap" "$TEST_PROJECT/.rig/memory/RIG_GAPS.md"
}

@test "upgrade strategy: manifest tracks user-owned files after install" {
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]

  # CLAUDE.md is user-owned but should now appear in the manifest
  [ -f "$TEST_PROJECT/.rig/memory/.rig-manifest" ]
  grep -q "CLAUDE.md" "$TEST_PROJECT/.rig/memory/.rig-manifest"
}

@test "upgrade strategy: preserves user-modified user-owned file (non-interactive)" {
  # Install to establish manifest baseline for user-owned files
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]

  # User modifies CLAUDE.md — hash now differs from manifest
  echo "MY BESPOKE PROJECT CONFIG" >> "$TEST_PROJECT/CLAUDE.md"

  # Upgrade non-interactive: customized user-owned file must be skipped
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]

  grep -q "MY BESPOKE PROJECT CONFIG" "$TEST_PROJECT/CLAUDE.md"
}

@test "upgrade strategy: preserves user-owned file even when it matches manifest baseline" {
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]

  printf 'MY FILLED PROJECT BRAIN\nproject: [Project Name]\nbase-branch: main\n' > "$TEST_PROJECT/CLAUDE.md"
  printf 'MY FILLED PROJECT BRAIN\nproject: [Project Name]\nbase-branch: [BASE_BRANCH]\n' > "$TEMP_DIR/raw-claude.md"
  local raw_hash
  raw_hash="$(_sha256 "$TEMP_DIR/raw-claude.md")"
  awk -v hash="$raw_hash" '
    $2 == "CLAUDE.md" { print hash "  CLAUDE.md"; next }
    { print }
  ' "$TEST_PROJECT/.rig/memory/.rig-manifest" > "$TEMP_DIR/manifest"
  mv "$TEMP_DIR/manifest" "$TEST_PROJECT/.rig/memory/.rig-manifest"
  jq --arg hash "$raw_hash" '.entries["CLAUDE.md"].sha256 = $hash | .entries["CLAUDE.md"].owner = "user"' \
    "$TEST_PROJECT/.rig/memory/.rig-manifest.json" > "$TEMP_DIR/manifest.json"
  mv "$TEMP_DIR/manifest.json" "$TEST_PROJECT/.rig/memory/.rig-manifest.json"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipped (user-owned): CLAUDE.md"* ]] || return 1
  grep -q "MY FILLED PROJECT BRAIN" "$TEST_PROJECT/CLAUDE.md"
  grep -q "project: \\[Project Name\\]" "$TEST_PROJECT/CLAUDE.md"
  run grep -q "\\[One paragraph:" "$TEST_PROJECT/CLAUDE.md"
  [ "$status" -ne 0 ]
}

@test "upgrade strategy: warns when CLAUDE.md references unset opt-in components" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  printf '\n@.claude/commands/rig-doc-write.md\n@.claude/commands/rig-self-feedback.md\n@.claude/hooks/subagent-start.sh\n' >> "$TEST_PROJECT/CLAUDE.md"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"rerun with --feature-docs"* ]] || return 1
  [[ "$output" == *"rerun with --contribute"* ]] || return 1
  [[ "$output" == *"rerun with --subagents"* ]] || return 1
}

@test "upgrade strategy: does not warn when referenced opt-in components are enabled" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  printf '\n@.claude/commands/rig-doc-write.md\n@.claude/commands/rig-self-feedback.md\n@.claude/hooks/subagent-start.sh\n' >> "$TEST_PROJECT/CLAUDE.md"

  run_installer --strategy upgrade --feature-docs --contribute --subagents
  [ "$status" -eq 0 ]
  [[ "$output" != *"Upgrade will skip"* ]] || return 1
}

@test "overwrite strategy: skips user-modified user-owned file in non-interactive mode" {
  # First install establishes manifest
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]

  # User modifies CLAUDE.md
  echo "MY CUSTOM OVERWRITE CONTENT" >> "$TEST_PROJECT/CLAUDE.md"

  # Overwrite non-interactive: confirm() defaults to "n", so customized file is skipped
  run_installer --strategy overwrite
  [ "$status" -eq 0 ]

  grep -q "MY CUSTOM OVERWRITE CONTENT" "$TEST_PROJECT/CLAUDE.md"
}

# ── stop.sh (SessionEnd) skips write_minimal_checkpoint if snap lock held ────

@test "stop.sh (SessionEnd): skips write_minimal_checkpoint when snapshot write lock exists" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local rig_dir="$TEST_PROJECT/.rig"
  local stop_hook="$TEST_PROJECT/.claude/hooks/stop.sh"
  local session_log="$TEMP_DIR/the-rig-session-test.log"
  local snap_lock="$rig_dir/memory/.snapshot-write-in-progress"

  # Write a recognisable snapshot so we can detect if it was overwritten
  printf '**Last updated:** 2026-01-01 — original snapshot\n' \
    > "$rig_dir/memory/CONTEXT_SNAPSHOT.md"

  # Simulate /rig-session-end holding the lock
  touch "$snap_lock"

  echo '{"source": "logout"}' \
    | ( cd "$TEST_PROJECT" && RIG_SESSION_LOG="$session_log" bash "$stop_hook" )

  # Snapshot must be unchanged — write_minimal_checkpoint was skipped
  grep -q "original snapshot" "$rig_dir/memory/CONTEXT_SNAPSHOT.md"
}

@test "stop.sh (SessionEnd): preserves an existing snapshot when no lock exists" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local rig_dir="$TEST_PROJECT/.rig"
  local stop_hook="$TEST_PROJECT/.claude/hooks/stop.sh"
  local session_log="$TEMP_DIR/the-rig-session-test.log"
  local snap_lock="$rig_dir/memory/.snapshot-write-in-progress"

  printf '**Last updated:** 2026-01-01 — original snapshot\n' \
    > "$rig_dir/memory/CONTEXT_SNAPSHOT.md"
  # Ensure unexpanded stubs exist so the write-needed path is triggered
  printf '[10:00:00] PROGRESS stub: abc1234 feat(x): commit [#1]\n' >> "$session_log"
  printf '[10:01:00] PROGRESS stub: def5678 feat(x): commit [#2]\n' >> "$session_log"

  rm -f "$snap_lock"

  echo '{"source": "logout"}' \
    | ( cd "$TEST_PROJECT" && RIG_SESSION_LOG="$session_log" bash "$stop_hook" )

  # A progress stub still requests wrap, but the shared snapshot stays intact.
  grep -q "original snapshot" "$rig_dir/memory/CONTEXT_SNAPSHOT.md"
  [ -e "$rig_dir/memory/.wrap-needed" ]
}

# ── Command behavior: /rig-ship commit sentinel ───────────────────────────────────
# /rig-ship Step 7 creates .rig-commit-ok before running git commit.
# pre-tool.sh checks for this sentinel (tested in the sentinel section above).
# Here we test the sentinel creation path used by /rig-ship.


@test "ship sentinel: rig-commit-ok created at correct worktree git path" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/.git"

  _ship_create_commit_sentinel "$rig_dir"
  [[ -f "$rig_dir/.git/rig-commit-ok" ]] || return 1
}

@test "ship sentinel: rig-commit-ok absent before /rig-ship creates it" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/.git"

  [[ ! -f "$rig_dir/.git/rig-commit-ok" ]] || return 1
}

@test "ship sentinel: linked worktree resolves its own Git path" {
  local primary="$TEMP_DIR/primary" linked="$TEMP_DIR/linked"
  mkdir -p "$primary"
  git -C "$primary" init -q
  git -C "$primary" config user.email test@example.com
  git -C "$primary" config user.name Test
  git -C "$primary" -c core.hooksPath=/dev/null commit --allow-empty -qm init
  git -C "$primary" worktree add -qb linked-test "$linked"
  _ship_create_commit_sentinel "$primary"
  _ship_create_commit_sentinel "$linked"
  [ -f "$primary/.git/rig-commit-ok" ]
  [ -f "$(git -C "$linked" rev-parse --git-path rig-commit-ok)" ]
  [ "$(git -C "$linked" rev-parse --absolute-git-dir)" != "$primary/.git" ]
}

@test "ship sentinel: pre-tool sentinel check passes once sentinel is created by /rig-ship" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/.git"

  # Sentinel absent → commit gate blocks
  run _sentinel_check "Bash" "$rig_dir" "git commit -m 'test'"
  [ "$status" -ne 0 ]

  # /rig-ship creates the sentinel
  _ship_create_commit_sentinel "$rig_dir"

  # Sentinel present → commit gate allows
  run _sentinel_check "Bash" "$rig_dir" "git commit -m 'test'"
  [ "$status" -eq 0 ]
}

# ── Hook behavior: worktree write redirect (#242) ─────────────────────────────
# pre-tool.sh intercepts Write/Edit targeting .claude/worktrees/ paths and
# rewrites file_path to the main repo equivalent via updatedToolInput.


@test "worktree redirect: path inside worktree is redirected to main repo" {
  local result
  result=$(_worktree_redirect_path "/repo/.claude/worktrees/my-task/src/app.py")
  [ "$result" = "/repo/src/app.py" ]
}

@test "worktree redirect: deeply nested worktree path is redirected correctly" {
  local result
  result=$(_worktree_redirect_path "/Users/dev/project/.claude/worktrees/feat-x/lib/utils/helper.sh")
  [ "$result" = "/Users/dev/project/lib/utils/helper.sh" ]
}

@test "worktree redirect: non-worktree path is not redirected" {
  local result
  result=$(_worktree_redirect_path "/repo/src/app.py")
  [ -z "$result" ]
}

@test "worktree redirect: path in .claude/hooks is not redirected (not a worktree)" {
  local result
  result=$(_worktree_redirect_path "/repo/.claude/hooks/pre-tool.sh")
  [ -z "$result" ]
}

#!/usr/bin/env bats
#
# tests/test_install_c.bats — Integration tests for install.sh (shard c)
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
# Run with: bats tests/test_install_c.bats
# Install bats: brew install bats-core  (macOS)
#               apt-get install bats    (Debian/Ubuntu)
#
# These tests call install.sh with --strategy, --target, and --project-name
# flags to drive non-interactive installation into temporary directories.
# Each test is fully isolated — temp dirs are created and destroyed per test.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

# ── Helpers ───────────────────────────────────────────────────────────────────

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

# ── is_rig_owned classification ───────────────────────────────────────────────
# These tests source a minimal stub that re-implements is_rig_owned() exactly
# as install.sh defines it, letting us unit-test the classification logic without
# running the full installer.

is_rig_owned_stub() {
  local rel="$1"
  case "$rel" in
    bin/rig|bin/rig-vibe|bin/rig-path.py|bin/rig-session-name.py|bin/rig-connector-preflight|bin/rig-sprint|bin/rig-tab-title-watch|bin/rig-watch-board.py|bin/rig-session-resolve.py|bin/rig-session-index.py|bin/rig-session-archive.py|bin/rig-session-reap.py|bin/rig_project_roots.py|bin/rig-snapshot.py|bin/rig-tracker-config.py|bin/rig-config|bin/rig-capture|\
    .claude/hooks/*|\
    .claude/commands/*|\
    .claude/agents/*|\
    .agents/skills/*|\
    .codex/skills/rig-sprint/SKILL.md|\
    .codex/hooks.json|\
    .codex/hooks/*|\
    .rig/processes/*|\
    .rig/contextual-tips.sh|\
    .rig/VIBE.md|\
    .rig/rules/protected-paths.txt|\
    .husky/*|\
    .gitleaks.toml)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

@test "is_rig_owned: dispatcher is Rig-owned" {
  is_rig_owned_stub "bin/rig"
}

@test "tip catalog adoption covers exactly every shipped catalog hash" {
  local line actual expected
  line="$(grep -m1 '^CONTEXTUAL_TIPS_LEGACY_SHA256=' "$INSTALLER")"
  [ -n "$line" ]
  actual="$(printf '%s\n' "$line" | grep -oE '[0-9a-f]{64}' | sort -u)"
  # The complete adoption allowlist: the exact SHA-256 of every catalog
  # content shipped by a prior release, plus the #727 hotfix that ran between
  # v1.29.2 and v1.30.0. Releases: v1.23.0-v1.26.2, v1.27.0-v1.29.2, #727
  # hotfix (fff1d32), v1.30.0-v1.32.1, v1.33.0, v1.34.0-v1.34.1, and
  # v1.35.0-v1.36.0. v1.37.0's catalog is the current template, so it is
  # intentionally absent. The rows below are sorted so the exact set compares
  # stably. Adoption also requires a matching manifest baseline, so a typo
  # here disables adoption and a dropped hash narrows it; both must fail loudly.
  expected="$(cat <<'EOF'
03cb600d6f54bbffd851d30034a4c934e952f6f83d5d93ff0f2db1b131311038
206cee5b6d8307daa83f8412c46810ff253b494c62f6d3ff3d5f9fd8ebd3bf7a
4ec93c369a4017b3f1e9684332a525cbce989c962ee924b0a64843ebaccef96f
52cc9331c17a59150fb7acf0dcd7ea4df8bfa23283be07f50c9cbc3d9e884dd8
70acd5c4655a9431c542ce35751de385a4eb30391c68737c58c1770b584d1cdd
7cd1963b11f38036923f0ab1f5bd165171dac419e3ac9704f4f1dcd4b7c8f299
db6afeda804a34a4f87883047a192a1b6740ec98744221e1891862209d9b6750
EOF
)"
  [ "$actual" = "$expected" ]
}

@test "is_rig_owned: shipped command helpers and sprint skill are Rig-owned" {
  local definition
  definition="$(awk '/^is_rig_owned\(\) \{/{found=1} found{print} found && /^\}/{exit}' "$INSTALLER")"
  [ -n "$definition" ]
  eval "$definition"
  is_rig_owned "bin/rig-connector-preflight"
  is_rig_owned "bin/rig-sprint"
  is_rig_owned "bin/rig-tab-title-watch"
  is_rig_owned "bin/rig-config"
  is_rig_owned "bin/rig-capture"
  is_rig_owned "bin/rig-watch-board.py"
  is_rig_owned "bin/rig-vibe"
  is_rig_owned "bin/rig-session-name.py"
  is_rig_owned ".codex/skills/rig-sprint/SKILL.md"
}

@test "is_rig_owned: voice CLI, contract, and tip catalog are Rig-owned" {
  is_rig_owned_stub "bin/rig-vibe"
  is_rig_owned_stub ".rig/VIBE.md"
  is_rig_owned_stub ".rig/contextual-tips.sh"
}

@test "is_rig_owned: hook script is Rig-owned" {
  is_rig_owned_stub ".claude/hooks/pre-tool.sh"
  [ "$?" -eq 0 ]
}

@test "is_rig_owned: slash command is Rig-owned" {
  is_rig_owned_stub ".claude/commands/rig-ship.md"
  [ "$?" -eq 0 ]
}

@test "is_rig_owned: process file is Rig-owned" {
  is_rig_owned_stub ".rig/processes/SHIP_WORKFLOW.md"
  [ "$?" -eq 0 ]
}

@test "is_rig_owned: protected-path policy is Rig-owned" {
  is_rig_owned_stub ".rig/rules/protected-paths.txt"
  [ "$?" -eq 0 ]
}

@test "is_rig_owned: husky hook is Rig-owned" {
  is_rig_owned_stub ".husky/pre-commit"
  [ "$?" -eq 0 ]
}

@test "is_rig_owned: gitleaks config is Rig-owned" {
  is_rig_owned_stub ".gitleaks.toml"
  [ "$?" -eq 0 ]
}

@test "is_rig_owned: generated Codex skill is Rig-owned" {
  is_rig_owned_stub ".agents/skills/rig-ship/SKILL.md"
}

@test "is_rig_owned: Codex hook registry is Rig-owned" {
  is_rig_owned_stub ".codex/hooks.json"
}

@test "is_rig_owned: Codex hook adapter is Rig-owned" {
  is_rig_owned_stub ".codex/hooks/rig-adapter.sh"
}

@test "is_rig_owned: CLAUDE.md is user-owned" {
  run is_rig_owned_stub "CLAUDE.md"
  [ "$status" -ne 0 ]
}

@test "is_rig_owned: rules file is user-owned" {
  run is_rig_owned_stub ".rig/rules/coding-standards.md"
  [ "$status" -ne 0 ]
}

@test "is_rig_owned: memory file is user-owned" {
  run is_rig_owned_stub ".rig/memory/PROGRESS.md"
  [ "$status" -ne 0 ]
}

@test "is_rig_owned: RIG_GAPS.md is user-owned (never overwritten)" {
  run is_rig_owned_stub ".rig/memory/RIG_GAPS.md"
  [ "$status" -ne 0 ]
}

@test "is_rig_owned: task file is user-owned" {
  run is_rig_owned_stub ".rig/tasks/backlog/TASK_example.md"
  [ "$status" -ne 0 ]
}

@test "is_rig_owned: GitHub template is user-owned" {
  run is_rig_owned_stub ".github/PULL_REQUEST_TEMPLATE.md"
  [ "$status" -ne 0 ]
}

# ── CLAUDE.md substitution ────────────────────────────────────────────────────

@test "project name is substituted into CLAUDE.md" {
  run_installer --strategy skip --project-name "MyAwesomeApp"
  [ "$status" -eq 0 ]
  grep -q "MyAwesomeApp" "$TEST_PROJECT/CLAUDE.md"
}

@test "REPO_ROOT placeholder is substituted in settings.json" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  # [REPO_ROOT] should not appear anywhere in settings.json
  run grep -q "\[REPO_ROOT\]" "$TEST_PROJECT/.claude/settings.json"
  [ "$status" -ne 0 ]
}

@test "merge strategy: does not duplicate hooks when settings.json already has Rig hooks" {
  # First install populates settings.json with the Rig hooks.
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  local count_after_first
  count_after_first=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(sum(len(v) for v in s.get('hooks', {}).values()))
")
  # Second install via merge should not add duplicate entries.
  run_installer --strategy merge
  [ "$status" -eq 0 ]
  local count_after_second
  count_after_second=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(sum(len(v) for v in s.get('hooks', {}).values()))
")
  # Count must not grow — no duplicates added
  [ "$count_after_second" -eq "$count_after_first" ]
}

@test "merge strategy: backs up settings.json before merging into an existing one (issue #470)" {
  # First install populates settings.json.
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  local before_hash
  before_hash="$(_sha256 "$TEST_PROJECT/.claude/settings.json")"

  # Second install via merge hits the merge branch against an existing
  # settings.json. Before issue #470's fix, this specific branch's backup
  # call was gated on `$COLLISION_STRATEGY == upgrade`, which is never true
  # inside the `merge)` case — so no backup was ever taken here, regardless
  # of how the merge itself turned out.
  run_installer --strategy merge
  [ "$status" -eq 0 ]

  run find "$TEST_PROJECT/.rig-backup" -name settings.json
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  local backup_hash
  backup_hash="$(_sha256 "$output")"
  [ "$backup_hash" = "$before_hash" ]
}

@test "upgrade strategy: does not duplicate hooks when settings.json already has Rig hooks" {
  # First install populates settings.json with the Rig hooks.
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  local count_after_first
  count_after_first=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(sum(len(v) for v in s.get('hooks', {}).values()))
")
  # Upgrade should not add duplicate entries.
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  local count_after_second
  count_after_second=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(sum(len(v) for v in s.get('hooks', {}).values()))
")
  # Count must not grow — no duplicates added
  [ "$count_after_second" -eq "$count_after_first" ]
}

@test "fresh install: settings.json includes baseline permissions.allow entries" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  local allow_count
  allow_count=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(len(s.get('permissions', {}).get('allow', [])))
")
  # Baseline has 5 read-only git patterns
  [ "$allow_count" -ge 5 ]
  grep -q '"Bash(git status\*)"' "$TEST_PROJECT/.claude/settings.json"
  grep -q '"Bash(git log\*)"' "$TEST_PROJECT/.claude/settings.json"
  grep -q '"Bash(git rev-parse\*)"' "$TEST_PROJECT/.claude/settings.json"
}

@test "merge strategy: does not duplicate permissions.allow on re-install" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  local count_after_first
  count_after_first=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(len(s.get('permissions', {}).get('allow', [])))
")
  run_installer --strategy merge
  [ "$status" -eq 0 ]
  local count_after_second
  count_after_second=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(len(s.get('permissions', {}).get('allow', [])))
")
  # Allow list count must not grow — no duplicates added
  [ "$count_after_second" -eq "$count_after_first" ]
}

@test "upgrade strategy: does not duplicate permissions.allow on upgrade" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  local count_after_first
  count_after_first=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(len(s.get('permissions', {}).get('allow', [])))
")
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  local count_after_second
  count_after_second=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(len(s.get('permissions', {}).get('allow', [])))
")
  [ "$count_after_second" -eq "$count_after_first" ]
}

@test "merge strategy: permissions.deny entries are preserved and not duplicated" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  # Baseline deny entries must be present after fresh install
  local deny_count
  deny_count=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(len(s.get('permissions', {}).get('deny', [])))
")
  [ "$deny_count" -ge 1 ]
  grep -q '"Bash(rm -rf \*)' "$TEST_PROJECT/.claude/settings.json"
  # Add a user-custom deny entry to verify it is preserved on re-install
  python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
s.setdefault('permissions', {}).setdefault('deny', []).append('Bash(curl *)')
with open('$TEST_PROJECT/.claude/settings.json', 'w') as f:
    json.dump(s, f, indent=2)
    f.write('\n')
"
  run_installer --strategy merge
  [ "$status" -eq 0 ]
  local deny_count_after
  deny_count_after=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(len(s.get('permissions', {}).get('deny', [])))
")
  # Count must equal original + 1 (sentinel preserved, no duplication)
  [ "$deny_count_after" -eq "$((deny_count + 1))" ]
  grep -q '"Bash(curl \*)' "$TEST_PROJECT/.claude/settings.json"
}

@test "upgrade strategy: does not duplicate permissions.deny on upgrade" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]
  local count_after_first
  count_after_first=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(len(s.get('permissions', {}).get('deny', [])))
")
  [ "$count_after_first" -ge 1 ]
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  local count_after_second
  count_after_second=$(python3 -c "
import json
with open('$TEST_PROJECT/.claude/settings.json') as f:
    s = json.load(f)
print(len(s.get('permissions', {}).get('deny', [])))
")
  [ "$count_after_second" -eq "$count_after_first" ]
}

# ── Stealth mode: Husky conflict detection ────────────────────────────────────

@test "stealth mode: warns when .husky/ exists in target project" {
  local rig_external="$TEMP_DIR/rig-ext"
  mkdir -p "$rig_external" "$TEST_PROJECT/.husky"
  touch "$TEST_PROJECT/.husky/pre-commit"

  run bash "$INSTALLER" --project-only --strategy skip \
    <<< "$(printf '%s\n4\n%s\n' "$TEST_PROJECT" "$rig_external")"

  [ "$status" -eq 0 ]
  [[ "$output" == *".husky/ detected"* ]] || return 1
}

@test "--skip-git-hooks: skips .git/hooks/ writes in stealth mode" {
  local rig_external="$TEMP_DIR/rig-ext"
  mkdir -p "$rig_external"

  run bash "$INSTALLER" --project-only --strategy skip --skip-git-hooks \
    <<< "$(printf '%s\n4\n%s\n' "$TEST_PROJECT" "$rig_external")"

  [ "$status" -eq 0 ]
  [ ! -f "$TEST_PROJECT/.git/hooks/commit-msg" ]
  [[ "$output" == *"--skip-git-hooks set"* ]] || return 1
  git -C "$TEST_PROJECT" switch -qc fix/hookless-fallback
  local rig_dir payload commit_output post_payload pending_id
  rig_dir="$(cat "$TEST_PROJECT/.rigpath")"
  pending_id="$(python3 -c 'import hashlib; print(hashlib.sha256(b"hookless-1").hexdigest()[:16])')"
  touch "$TEST_PROJECT/.git/rig-commit-ok"
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_use_id":"hookless-1","tool_input":{"command":"RIG_COMMIT_POLICY=guarded git commit --allow-empty -m \"fix: hookless [#593]\""}}'
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' _ "$TEST_PROJECT" "$payload"
  [ "$status" -eq 0 ]
  [ ! -f "$TEST_PROJECT/.git/rig-commit-ok" ]
  [ -f "$rig_dir/memory/.rig-commit-fallback-pending-$pending_id" ]

  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: hookless [#593]'
  [ "$status" -eq 0 ]
  commit_output="$output"
  post_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"hookless-1","tool_response":{"stdout":sys.argv[1]}}))' "$commit_output")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$post_payload"
  [ "$status" -eq 0 ]
  [ ! -f "$rig_dir/memory/.rig-commit-fallback-pending-$pending_id" ]
  grep -Fq "$(git -C "$TEST_PROJECT" rev-parse HEAD)" "$rig_dir/memory/PROGRESS.md"
  [ "$(grep -c 'Auto-logged by post-tool hook' "$rig_dir/memory/PROGRESS.md")" -eq 1 ]
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$post_payload"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'Auto-logged by post-tool hook' "$rig_dir/memory/PROGRESS.md")" -eq 1 ]
}

# ── pre-commit: .rig-debug-scan-exclude path exclusions ──────────────────────

@test "pre-commit: .rig-debug-scan-exclude skips matched paths" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local hook="$TEST_PROJECT/.husky/pre-commit"

  # Stage a file containing a debug artifact
  mkdir -p "$TEST_PROJECT/vendor"
  printf 'console.log("test");\n' > "$TEST_PROJECT/vendor/debug.js" # rig-debug-ok
  git -C "$TEST_PROJECT" add vendor/debug.js

  # Without exclusion the hook blocks
  run bash -c "cd '$TEST_PROJECT' && sh '$hook'"
  [ "$status" -ne 0 ]

  # Add the path to .rig-debug-scan-exclude
  printf 'vendor/*\n' > "$TEST_PROJECT/.rig-debug-scan-exclude"

  # With exclusion the hook passes
  run bash -c "cd '$TEST_PROJECT' && sh '$hook'"
  [ "$status" -eq 0 ]
}

# ── Global layer upgrade ──────────────────────────────────────────────────────

@test "notifications opt-in installs helper and merges Claude settings" {
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home"
  run env HOME="$fake_home" TERM_PROGRAM=iTerm.app TERM=xterm bash "$INSTALLER" \
    --global-only --global-agent claude --strategy skip --notifications
  [ "$status" -eq 0 ]
  [ -x "$fake_home/.claude/bin/rig-notify" ]
  run jq -e '.preferredNotifChannel == "iterm2" and (.hooks.Notification|length == 1) and (.hooks.Stop|length == 1) and (.hooks.SubagentStop|length == 1) and (.hooks.PermissionRequest|length == 1)' "$fake_home/.claude/settings.json"
  [ "$status" -eq 0 ]
}

@test "notifications install validates settings without requiring jq" {
  local fake_home="$TEMP_DIR/no-jq-home" fake_bin="$TEMP_DIR/no-jq-bin"
  mkdir -p "$fake_home" "$fake_bin"
  printf '#!/bin/sh\nprintf called > "%s/jq-called"\nexit 127\n' "$TEMP_DIR" > "$fake_bin/jq"
  chmod +x "$fake_bin/jq"
  run env HOME="$fake_home" PATH="$fake_bin:$PATH" bash "$INSTALLER" \
    --global-only --global-agent claude --strategy merge --notifications
  [ "$status" -eq 0 ]
  [ ! -e "$TEMP_DIR/jq-called" ]
  python3 - "$fake_home/.claude/settings.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert data["preferredNotifChannel"]
assert data["hooks"]["Notification"]
PY
}

@test "global Claude target installs rig-self-upgrade bootstrap command" {
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home"
  run env HOME="$fake_home" bash "$INSTALLER" \
    --global-only --global-agent claude --strategy merge
  [ "$status" -eq 0 ]
  [ -f "$fake_home/.claude/commands/rig-self-upgrade.md" ]
  grep -Fq 'Global-first bootstrap' "$fake_home/.claude/commands/rig-self-upgrade.md"
  grep -q '  commands/rig-self-upgrade.md$' "$fake_home/.claude/.rig-global-manifest"
}

@test "rig-notify fails open for CI dumb and unknown events" {
  local helper="$REPO_ROOT/templates/global/bin/rig-notify"
  run env CI=1 TERM=xterm bash "$helper" stop
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run env -u CI TERM=dumb bash "$helper" permission-request
  [ "$status" -eq 0 ]
  run env -u CI TERM=xterm bash "$helper" adversarial-secret
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

_make_failing_sha_tools() {
  FAKE_SHA_BIN="$TEMP_DIR/fake-sha-bin"
  mkdir -p "$FAKE_SHA_BIN"
  printf '#!/usr/bin/env bash\nexit 127\n' > "$FAKE_SHA_BIN/sha256sum"
  printf '#!/usr/bin/env bash\nexit 127\n' > "$FAKE_SHA_BIN/shasum"
  chmod +x "$FAKE_SHA_BIN/sha256sum" "$FAKE_SHA_BIN/shasum"
}

@test "upgrade strategy: global Codex skills are manifest tracked and customization safe" {
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home"

  run env HOME="$fake_home" bash "$INSTALLER" --global-only \
    --global-agent codex --strategy upgrade
  [ "$status" -eq 0 ]
  local skill="$fake_home/.agents/skills/rig-debug-basics/SKILL.md"
  local skill_rel=".agents/skills/rig-debug-basics/SKILL.md"
  [ -f "$skill" ]
  grep -q "  $skill_rel$" "$fake_home/.agents/.rig-global-manifest"

  printf '\n<!-- personal customization -->\n' >> "$skill"
  run env HOME="$fake_home" bash "$INSTALLER" --global-only \
    --global-agent codex --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Converged: $skill_rel"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  grep -q 'personal customization' "$skill"
  grep -q '^# Skill: rig-debug-basics' "$skill"
}

@test "upgrade strategy: clean global Claude skills still auto-update with legacy user-owned metadata" {
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home"

  run env HOME="$fake_home" bash "$INSTALLER" --global-only \
    --global-agent claude --strategy upgrade
  [ "$status" -eq 0 ]

  local skill="$fake_home/.claude/skills/rig-review-basics/SKILL.md"
  [ -f "$skill" ]
  printf '# old global skill\n' > "$skill"
  local old_hash
  old_hash="$(_sha256 "$skill")"
  awk -v hash="$old_hash" '
    $2 == "skills/rig-review-basics/SKILL.md" { print hash "  skills/rig-review-basics/SKILL.md"; next }
    { print }
  ' "$fake_home/.claude/.rig-global-manifest" > "$TEMP_DIR/global-manifest"
  mv "$TEMP_DIR/global-manifest" "$fake_home/.claude/.rig-global-manifest"
  jq --arg hash "$old_hash" '.entries["skills/rig-review-basics/SKILL.md"].sha256 = $hash | .entries["skills/rig-review-basics/SKILL.md"].owner = "user"' \
    "$fake_home/.claude/.rig-global-manifest.json" > "$TEMP_DIR/global-manifest.json"
  mv "$TEMP_DIR/global-manifest.json" "$fake_home/.claude/.rig-global-manifest.json"

  run env HOME="$fake_home" bash "$INSTALLER" --global-only \
    --global-agent claude --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Updated: skills/rig-review-basics/SKILL.md"* ]] || return 1
  run grep -q '# old global skill' "$skill"
  [ "$status" -ne 0 ]
}

@test "upgrade strategy: preserves a symlinked global Claude root" {
  local fake_home="$TEMP_DIR/fake-home"
  local outside_claude="$TEMP_DIR/outside-claude"
  mkdir -p "$fake_home"

  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy skip"
  [ "$status" -eq 0 ]
  printf 'outside-global-sentinel\n' > "$fake_home/.claude/sentinel.txt"
  mv "$fake_home/.claude" "$outside_claude"
  ln -s "$outside_claude" "$fake_home/.claude"

  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy upgrade"
  [ "$status" -eq 0 ]
  [ -L "$fake_home/.claude" ]
  [ "$(cat "$outside_claude/sentinel.txt")" = "outside-global-sentinel" ]
  [[ "$output" == *"Preserved conflicting upgrade destination: .claude (symlink)"* ]] || return 1
}

@test "upgrade strategy: global CLAUDE.md is preserved when it is not a known shipped template" {
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home"

  # First install global layer into fake home (non-interactive: pipe empty input for prompts)
  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy skip"
  [ "$status" -eq 0 ]
  [ -f "$fake_home/.claude/CLAUDE.md" ]

  # Simulate an older installed version and record its hash in the global manifest
  printf '# old version\n' > "$fake_home/.claude/CLAUDE.md"
  local old_hash
  old_hash=$(_sha256 "$fake_home/.claude/CLAUDE.md")
  printf '%s  CLAUDE.md\n' "$old_hash" > "$fake_home/.claude/.rig-global-manifest"

  # Run upgrade — CLAUDE.md is user-owned and this content is not a known
  # shipped template, so it remains protected. Only an exact shipped
  # pre-split template is migrated (#835); the new core is offered as a
  # sidecar instead.
  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy upgrade"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipped (user-owned): CLAUDE.md"* ]] || return 1
  [ -f "$fake_home/.claude/CLAUDE.md.rig-new" ]

  grep -q '# old version' "$fake_home/.claude/CLAUDE.md"
}

@test "upgrade strategy: customized global file not overwritten in non-interactive" {
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home"

  # First install global layer
  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy skip"
  [ "$status" -eq 0 ]

  # Record original hash in manifest
  local orig_hash
  orig_hash=$(_sha256 "$fake_home/.claude/CLAUDE.md")
  printf '%s  CLAUDE.md\n' "$orig_hash" > "$fake_home/.claude/.rig-global-manifest"

  # Simulate user customization (hash now differs from manifest)
  printf '\n# user customization\n' >> "$fake_home/.claude/CLAUDE.md"

  # Upgrade in non-interactive mode — must NOT overwrite the customized file
  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy upgrade"
  [ "$status" -eq 0 ]
  grep -q '# user customization' "$fake_home/.claude/CLAUDE.md"
}

@test "upgrade strategy: global CLAUDE.md never overwritten with no manifest entry (issue #470/#471 review)" {
  # The actual #140 precondition, at the global layer: a real, hand-written
  # ~/.claude/CLAUDE.md and zero manifest of any kind — no prior installer
  # run at all. _copy_global_file_upgrade() previously hardcoded
  # rig_owned_default=true for every file it handled (CLAUDE.md included),
  # so a missing manifest entry took the unconditional-overwrite branch
  # regardless of is_rig_owned("CLAUDE.md") already correctly saying
  # user-owned. Found during independent review of PR #471, before merge.
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home/.claude"
  printf 'MY REAL HAND-WRITTEN GLOBAL CLAUDE.MD CONTENT\n' > "$fake_home/.claude/CLAUDE.md"

  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy upgrade"
  [ "$status" -eq 0 ]
  grep -q 'MY REAL HAND-WRITTEN GLOBAL CLAUDE.MD CONTENT' "$fake_home/.claude/CLAUDE.md"
}

@test "upgrade strategy: global file prompts and updates when SHA256 tools fail" {
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home"
  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy skip"
  [ "$status" -eq 0 ]

  printf '# stale global version\n' > "$fake_home/.claude/CLAUDE.md"
  _make_failing_sha_tools
  run env HOME="$fake_home" PATH="$FAKE_SHA_BIN:$PATH" \
    bash -c "echo '' | bash '$INSTALLER' --global-only --strategy upgrade"
  [ "$status" -eq 0 ]
  [[ "$output" == *"sha256 unavailable — cannot detect customizations in: CLAUDE.md"* ]] || return 1
  [[ "$output" == *"Updated: CLAUDE.md"* ]] || return 1
  if grep -q '# stale global version' "$fake_home/.claude/CLAUDE.md"; then return 1; fi
}

@test "upgrade strategy: identical global file stays quiet when SHA256 tools fail" {
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home"
  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy skip"
  [ "$status" -eq 0 ]

  _make_failing_sha_tools
  run env HOME="$fake_home" PATH="$FAKE_SHA_BIN:$PATH" \
    bash -c "echo '' | bash '$INSTALLER' --global-only --strategy upgrade"
  [ "$status" -eq 0 ]
  [[ "$output" != *"sha256 unavailable"* ]] || return 1
  [[ "$output" == *"Up to date: CLAUDE.md"* ]] || return 1
}

# ── install.sh: branch drift warning ─────────────────────────────────────────

@test "installer drift check: warns when installer repo is behind remote" {
  # Create a bare remote repo and a local clone that's 1 commit behind
  local remote_repo="$TEMP_DIR/rig-remote"
  local local_repo="$TEMP_DIR/rig-local"

  git init -q "$remote_repo"
  git -C "$remote_repo" config user.email "test@test.com"
  git -C "$remote_repo" config user.name "Test"
  touch "$remote_repo/placeholder"
  git -C "$remote_repo" add placeholder
  git -C "$remote_repo" commit -q -m "initial commit"

  git clone -q "$remote_repo" "$local_repo"
  git -C "$local_repo" config user.email "test@test.com"
  git -C "$local_repo" config user.name "Test"

  # Add a commit to the remote that the local doesn't have
  touch "$remote_repo/newfile"
  git -C "$remote_repo" add newfile
  git -C "$remote_repo" commit -q -m "new commit on remote"

  # Run installer with _RIG_DRIFT_DIR pointing to the local (stale) repo
  run bash -c "_RIG_DRIFT_DIR='$local_repo' bash '$INSTALLER' --project-only \
    --target '$TEST_PROJECT' --project-name 'TestProject' --tracking repo --strategy skip"
  [ "$status" -eq 0 ]
  [[ "$output" == *"behind"* ]] || return 1
}

@test "installer drift check: no warning when installer repo is up to date" {
  # A git repo with a remote that matches HEAD — no warning expected
  local remote_repo="$TEMP_DIR/rig-remote"
  local local_repo="$TEMP_DIR/rig-local"

  git init -q "$remote_repo"
  git -C "$remote_repo" config user.email "test@test.com"
  git -C "$remote_repo" config user.name "Test"
  touch "$remote_repo/placeholder"
  git -C "$remote_repo" add placeholder
  git -C "$remote_repo" commit -q -m "initial commit"

  git clone -q "$remote_repo" "$local_repo"
  git -C "$local_repo" config user.email "test@test.com"
  git -C "$local_repo" config user.name "Test"

  # Local and remote are in sync
  run bash -c "_RIG_DRIFT_DIR='$local_repo' bash '$INSTALLER' --project-only \
    --target '$TEST_PROJECT' --project-name 'TestProject' --tracking repo --strategy skip"
  [ "$status" -eq 0 ]
  [[ "$output" != *"behind"* ]] || return 1
}

@test "installer drift check: non-interactive mode warns and continues without blocking" {
  # stdin is not a TTY in bats — this verifies the non-interactive path does not
  # hang waiting for user input and exits 0 (not 3/exit-on-default).
  local remote_repo="$TEMP_DIR/rig-remote-ni"
  local local_repo="$TEMP_DIR/rig-local-ni"

  git init -q "$remote_repo"
  git -C "$remote_repo" config user.email "test@test.com"
  git -C "$remote_repo" config user.name "Test"
  touch "$remote_repo/placeholder"
  git -C "$remote_repo" add placeholder
  git -C "$remote_repo" commit -q -m "initial commit"

  git clone -q "$remote_repo" "$local_repo"
  git -C "$local_repo" config user.email "test@test.com"
  git -C "$local_repo" config user.name "Test"

  touch "$remote_repo/newfile"
  git -C "$remote_repo" add newfile
  git -C "$remote_repo" commit -q -m "new commit on remote"

  run bash -c "_RIG_DRIFT_DIR='$local_repo' bash '$INSTALLER' --project-only \
    --target '$TEST_PROJECT' --project-name 'TestProject' --tracking repo --strategy skip"
  [ "$status" -eq 0 ]
  [[ "$output" == *"behind"* ]] || return 1
  # Installer must have continued past the warning — pre-tool.sh is a reliable install marker
  [ -f "$TEST_PROJECT/.claude/hooks/pre-tool.sh" ]
}

# ── Command behavior: /rig-status ─────────────────────────────────────────────────
# /rig-status reads RIG_DIR, counts backlog tasks, and checks pending flag files.
# We test the extractable shell logic in isolation.

_status_resolve_rig_dir() {
  # Mirrors RIG_DIR resolution in /rig-status (and all other commands).
  # Prints the resolved RIG_DIR path.
  local repo="$1"
  if [[ -f "$repo/.rigpath" ]]; then
    tr -d '[:space:]' < "$repo/.rigpath"
  else
    echo "$repo/.rig"
  fi
}

_status_pending_flags() {
  # Returns a space-separated list of active flag names, or nothing.
  local rig_dir="$1"
  local flags=""
  [[ -f "$rig_dir/memory/.wrap-needed" ]] && flags="$flags wrap-needed"
  [[ -f "$rig_dir/memory/.post-merge-pending" ]] && flags="$flags post-merge-pending"
  echo "${flags# }"
}

_status_backlog_count() {
  # Returns the number of task files in the backlog directory.
  ls "$1/tasks/backlog/" 2>/dev/null | wc -l | tr -d '[:space:]'
}

@test "status: RIG_DIR resolves to repo/.rig when .rigpath absent" {
  local repo="$TEMP_DIR/repo"
  mkdir -p "$repo"

  result=$(_status_resolve_rig_dir "$repo")
  [ "$result" = "$repo/.rig" ]
}

@test "status: RIG_DIR resolves to external path when .rigpath present" {
  local repo="$TEMP_DIR/repo"
  local external="$TEMP_DIR/external-rig"
  mkdir -p "$repo"
  echo "$external" > "$repo/.rigpath"

  result=$(_status_resolve_rig_dir "$repo")
  [ "$result" = "$external" ]
}

@test "status: no pending flags when neither sentinel exists" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/memory"

  result=$(_status_pending_flags "$rig_dir")
  [ "$result" = "" ]
}

@test "status: wrap-needed flag detected when sentinel present" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/memory"
  touch "$rig_dir/memory/.wrap-needed"

  result=$(_status_pending_flags "$rig_dir")
  [[ "$result" == *"wrap-needed"* ]] || return 1
}

@test "status: both flags detected when both sentinels present" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/memory"
  touch "$rig_dir/memory/.wrap-needed"
  touch "$rig_dir/memory/.post-merge-pending"

  result=$(_status_pending_flags "$rig_dir")
  [[ "$result" == *"wrap-needed"* ]] || return 1
  [[ "$result" == *"post-merge-pending"* ]] || return 1
}

@test "status: backlog count returns correct number of task files" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/tasks/backlog"
  touch "$rig_dir/tasks/backlog/TASK_alpha.md"
  touch "$rig_dir/tasks/backlog/TASK_beta.md"
  touch "$rig_dir/tasks/backlog/TASK_gamma.md"

  result=$(_status_backlog_count "$rig_dir")
  [ "$result" = "3" ]
}

@test "status: backlog count is zero when backlog directory is empty" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/tasks/backlog"

  result=$(_status_backlog_count "$rig_dir")
  [ "$result" = "0" ]
}

# ── Command behavior: /rig-session-end concurrent session guard ──────────────────────────
# /rig-session-end checks for .wrap-in-progress before doing anything, then creates it.
# We test the acquire/release cycle in isolation.

_wrap_acquire_lock() {
  # Mirrors the concurrent session guard in /rig-session-end and /rig-post-merge.
  # Returns 0 (lock acquired + sentinel created) or 1 (active lock present).
  local wrap_lock="$1"
  if [[ -f "$wrap_lock" ]]; then
    local lock_age
    lock_age=$(( $(date +%s) - $(stat -c %Y "$wrap_lock" 2>/dev/null || stat -f %m "$wrap_lock" 2>/dev/null || echo 0) ))
    if [[ "$lock_age" -gt 1800 ]]; then
      rm -f "$wrap_lock"  # stale — auto-expire
    else
      return 1  # active lock, block
    fi
  fi
  touch "$wrap_lock"
  return 0
}

_wrap_release_lock() {
  # Mirrors the cleanup at the end of /rig-session-end (step 11).
  local wrap_lock="$1"
  rm -f "$wrap_lock"
}

@test "wrap guard: lock acquisition blocked when sentinel already exists" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/memory"
  local lock="$rig_dir/memory/.wrap-in-progress"
  touch "$lock"  # fresh mtime — under 1800s, must block

  run _wrap_acquire_lock "$lock"
  [ "$status" -ne 0 ]
}

@test "wrap guard: stale lock (>1800s) is auto-removed and acquisition proceeds" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/memory"
  local lock="$rig_dir/memory/.wrap-in-progress"
  touch "$lock"
  # Set mtime to 2025-01-01 00:00 — guaranteed older than 30 minutes
  touch -t 202501010000 "$lock"

  run _wrap_acquire_lock "$lock"
  [ "$status" -eq 0 ]
  [ -f "$lock" ]  # new lock written
  # Verify the new lock has a recent mtime (within 60s of now)
  local new_age
  new_age=$(( $(date +%s) - $(stat -c %Y "$lock" 2>/dev/null || stat -f %m "$lock" 2>/dev/null || echo 0) ))
  [ "$new_age" -lt 60 ]
}

@test "wrap guard: lock acquired and sentinel created when none exists" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/memory"
  local lock="$rig_dir/memory/.wrap-in-progress"

  run _wrap_acquire_lock "$lock"
  [ "$status" -eq 0 ]
  [[ -f "$lock" ]] || return 1
}

@test "wrap guard: sentinel removed after lock release" {
  local rig_dir="$TEMP_DIR/rig"
  mkdir -p "$rig_dir/memory"
  local lock="$rig_dir/memory/.wrap-in-progress"
  touch "$lock"

  _wrap_release_lock "$lock"
  [[ ! -f "$lock" ]] || return 1
}

# ── #1074 / #1076: voice installation and tip-catalog adoption ───────────────

_voice_catalog_hash() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

_voice_manifest_rewrite() {
  python3 - "$1" "$2" "$3" <<'PY'
import sys
path, rel, new_hash = sys.argv[1:]
lines = open(path, encoding="utf-8").read().splitlines()
out = []
for line in lines:
    fields = line.split(None, 1)
    out.append(new_hash + "  " + rel if len(fields) == 2 and fields[1] == rel else line)
open(path, "w", encoding="utf-8").write("\n".join(out) + "\n")
PY
}

_voice_manifest_owner() {
  python3 - "$1" "$2" "$3" <<'PY'
import json, sys
path, rel, owner = sys.argv[1:]
document = json.load(open(path, encoding="utf-8"))
document["entries"].setdefault(rel, {})["owner"] = owner
json.dump(document, open(path, "w", encoding="utf-8"),
          indent=2, sort_keys=True)
PY
}

_voice_manifest_forget() {
  python3 - "$1" "$2" <<'PY'
import json, sys
manifest, rel = sys.argv[1:]
lines = [line for line in open(manifest, encoding="utf-8").read().splitlines()
         if line.split(None, 1)[-1:] != [rel]]
open(manifest, "w", encoding="utf-8").write("\n".join(lines) + "\n")
provenance = manifest + ".json"
document = json.load(open(provenance, encoding="utf-8"))
document.get("entries", {}).pop(rel, None)
json.dump(document, open(provenance, "w", encoding="utf-8"),
          indent=2, sort_keys=True)
PY
}

@test "#1074: the voice CLI and contract install byte-equal in every root" {
  local fake_home="$TEMP_DIR/home" project="$TEMP_DIR/voice-project"
  mkdir -p "$fake_home" "$project"
  git -C "$project" init -q
  git -C "$project" config user.email t@e
  git -C "$project" config user.name Test
  git -C "$project" commit -q --allow-empty -m init

  run env HOME="$fake_home" bash "$INSTALLER" --target "$project" \
    --project-name Voice --tracking repo --strategy merge \
    --project-agent both --global-agent both --no-notifications --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"re-arms this review"* ]] || return 1

  cmp "$project/bin/rig-vibe" "$fake_home/.claude/bin/rig-vibe"
  cmp "$project/bin/rig-vibe" "$fake_home/.agents/bin/rig-vibe"
  cmp "$project/.rig/VIBE.md" "$fake_home/.claude/VIBE.md"
  cmp "$project/.rig/VIBE.md" "$fake_home/.agents/rig/VIBE.md"
  [ -x "$project/bin/rig-vibe" ]
  [ -x "$fake_home/.claude/bin/rig-vibe" ]
  [ -x "$fake_home/.agents/bin/rig-vibe" ]

  # Generated provider mirrors come from the canonical command, not a copy.
  [ -f "$project/.agents/skills/rig-vibe/SKILL.md" ]
  [ -f "$project/.claude/commands/rig-vibe.md" ]

  grep -q '  bin/rig-vibe$' "$project/.rig/memory/.rig-manifest"
  grep -q '  .rig/VIBE.md$' "$project/.rig/memory/.rig-manifest"
  grep -q '  .rig/contextual-tips.sh$' "$project/.rig/memory/.rig-manifest"
  grep -q '  bin/rig-vibe$' "$fake_home/.claude/.rig-global-manifest"
  grep -q '  VIBE.md$' "$fake_home/.claude/.rig-global-manifest"
  grep -q '  .agents/bin/rig-vibe$' "$fake_home/.agents/.rig-global-manifest"
  grep -q '  .agents/rig/VIBE.md$' "$fake_home/.agents/.rig-global-manifest"

  python3 - "$project/.rig/memory/.rig-manifest.json" \
    "$fake_home/.claude/.rig-global-manifest.json" \
    "$fake_home/.agents/.rig-global-manifest.json" <<'PY'
import json, sys
problems = []
for path, wanted in (
    (sys.argv[1], ("bin/rig-vibe", ".rig/VIBE.md", ".rig/contextual-tips.sh")),
    (sys.argv[2], ("bin/rig-vibe", "VIBE.md")),
    (sys.argv[3], (".agents/bin/rig-vibe", ".agents/rig/VIBE.md")),
):
    entries = json.load(open(path, encoding="utf-8"))["entries"]
    for rel in wanted:
        if (entries.get(rel) or {}).get("owner") != "rig":
            problems.append("%s: %s owner=%r" % (path, rel, (entries.get(rel) or {}).get("owner")))
if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PY
  [ "$status" -eq 0 ]

  grep -q '^/\*\.rig-new$' "$REPO_ROOT/templates/project/.rig/.gitignore"
}

@test "#1076: an unmodified pre-CLI tip catalog is adopted on upgrade" {
  local fixture="$BATS_TEST_DIRNAME/fixtures/contextual-tips-pre-1076.sh"
  local project="$TEST_PROJECT"
  run_installer --project-agent claude
  [ "$status" -eq 0 ]
  local manifest="$project/.rig/memory/.rig-manifest"
  local legacy_hash
  legacy_hash="$(_voice_catalog_hash "$fixture")"
  [ "$legacy_hash" = "52cc9331c17a59150fb7acf0dcd7ea4df8bfa23283be07f50c9cbc3d9e884dd8" ]

  cp "$fixture" "$project/.rig/contextual-tips.sh"
  _voice_manifest_rewrite "$manifest" ".rig/contextual-tips.sh" "$legacy_hash"
  _voice_manifest_owner "$project/.rig/memory/.rig-manifest.json" \
    ".rig/contextual-tips.sh" user

  run_installer --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  [[ "$output" == *"Updated: .rig/contextual-tips.sh"* ]] || return 1
  cmp "$project/.rig/contextual-tips.sh" "$REPO_ROOT/templates/project/.rig/contextual-tips.sh"
  [ ! -e "$project/.rig/contextual-tips.sh.rig-new" ]
  grep -q "  .rig/contextual-tips.sh\$" "$manifest"
  python3 - "$project/.rig/memory/.rig-manifest.json" <<'PY'
import json, sys
entry = json.load(open(sys.argv[1], encoding="utf-8"))["entries"][".rig/contextual-tips.sh"]
assert entry.get("owner") == "rig", entry
PY
  [ "$status" -eq 0 ]
}

@test "#1076: a customized tip catalog is preserved with a .rig-new sidecar" {
  local fixture="$BATS_TEST_DIRNAME/fixtures/contextual-tips-pre-1076.sh"
  local project="$TEST_PROJECT"
  run_installer --project-agent claude
  [ "$status" -eq 0 ]
  local manifest="$project/.rig/memory/.rig-manifest"
  local legacy_hash
  legacy_hash="$(_voice_catalog_hash "$fixture")"

  cp "$fixture" "$project/.rig/contextual-tips.sh"
  printf '# local tweak\n' >> "$project/.rig/contextual-tips.sh"
  _voice_manifest_rewrite "$manifest" ".rig/contextual-tips.sh" "$legacy_hash"
  _voice_manifest_owner "$project/.rig/memory/.rig-manifest.json" \
    ".rig/contextual-tips.sh" user

  run_installer --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  [[ "$output" == *"Preserved customized or unproven tip catalog"* ]] || return 1
  grep -q '# local tweak' "$project/.rig/contextual-tips.sh"
  cmp "$project/.rig/contextual-tips.sh.rig-new" \
    "$REPO_ROOT/templates/project/.rig/contextual-tips.sh"
  grep -q "  .rig/contextual-tips.sh\$" "$manifest"
  [ "$(grep "  .rig/contextual-tips.sh\$" "$manifest" | awk '{print $1}')" = "$legacy_hash" ]
  python3 - "$project/.rig/memory/.rig-manifest.json" <<'PY'
import json, sys
entry = json.load(open(sys.argv[1], encoding="utf-8"))["entries"][".rig/contextual-tips.sh"]
assert entry.get("owner") == "user", entry
PY
  [ "$status" -eq 0 ]

  # A second upgrade preserves it again instead of adopting the sidecar.
  run_installer --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  grep -q '# local tweak' "$project/.rig/contextual-tips.sh"
  [ "$(grep "  .rig/contextual-tips.sh\$" "$manifest" | awk '{print $1}')" = "$legacy_hash" ]
}

@test "#1076: a baselined catalog that is not the known pre-CLI content is preserved" {
  local project="$TEST_PROJECT"
  run_installer --project-agent claude
  [ "$status" -eq 0 ]
  local manifest="$project/.rig/memory/.rig-manifest"

  printf '#!/usr/bin/env bash\n# baselined but unknown\n' > "$project/.rig/contextual-tips.sh"
  local custom_hash
  custom_hash="$(_voice_catalog_hash "$project/.rig/contextual-tips.sh")"
  _voice_manifest_rewrite "$manifest" ".rig/contextual-tips.sh" "$custom_hash"
  _voice_manifest_owner "$project/.rig/memory/.rig-manifest.json" \
    ".rig/contextual-tips.sh" user

  run_installer --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  [[ "$output" == *"Preserved customized or unproven tip catalog"* ]] || return 1
  grep -q '# baselined but unknown' "$project/.rig/contextual-tips.sh"
  cmp "$project/.rig/contextual-tips.sh.rig-new" \
    "$REPO_ROOT/templates/project/.rig/contextual-tips.sh"
  [ "$(grep "  .rig/contextual-tips.sh\$" "$manifest" | awk '{print $1}')" = "$custom_hash" ]
}

@test "#1076: a hand-written tip catalog with no manifest entry is preserved" {
  local project="$TEST_PROJECT"
  run_installer --project-agent claude
  [ "$status" -eq 0 ]
  local manifest="$project/.rig/memory/.rig-manifest"

  printf '#!/usr/bin/env bash\n# my own catalog\n' > "$project/.rig/contextual-tips.sh"
  _voice_manifest_forget "$manifest" ".rig/contextual-tips.sh"

  run_installer --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  [[ "$output" == *"Preserved customized or unproven tip catalog"* ]] || return 1
  grep -q '# my own catalog' "$project/.rig/contextual-tips.sh"
  cmp "$project/.rig/contextual-tips.sh.rig-new" \
    "$REPO_ROOT/templates/project/.rig/contextual-tips.sh"
  if grep -q "  .rig/contextual-tips.sh\$" "$manifest"; then
    echo "a no-manifest catalog was baselined"
    return 1
  fi
  python3 - "$project/.rig/memory/.rig-manifest.json" <<'PY'
import json, sys
assert ".rig/contextual-tips.sh" not in json.load(open(sys.argv[1], encoding="utf-8"))["entries"]
PY
  [ "$status" -eq 0 ]
}

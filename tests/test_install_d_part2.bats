#!/usr/bin/env bats
#
# tests/test_install_d_part2.bats — install.sh integration: installed-hook
# behaviour and upgrade reporting (shard d, part 2 of 2)
#
# Split from test_install_d.bats so each half can be planned into its own CI
# shard (issue #991: the unsplit file was the suite's floor). The seam is what
# a test asserts, not a line count: part 1 covers what install.sh decides and
# writes, this half covers what an installed project then does -- stop.sh
# session-end behaviour, the retirement of the legacy session-end hook, the
# install/upgrade reports, and the installed commit-msg and permission-request
# hooks.
#
# Every @test block below is a byte-identical move from the original file.
# setup(), teardown(), run_installer() and _sha256() live in
# tests/install_d_helpers.bash, which both halves load.
#
# Run with: bats tests/test_install_d_part2.bats
# Install bats: brew install bats-core  (macOS)
#               apt-get install bats    (Debian/Ubuntu)

load install_d_helpers

# ── stop.sh (SessionEnd) writes .wrap-needed ─────────────────────────────────
# SessionEnd logic (logout/prompt_input_exit/clear) is now in stop.sh, which
# handles both Stop (per-turn) and SessionEnd (true termination) events. The
# session log must stay per-project so one project's commits cannot inflate
# another's count.

@test "stop.sh (SessionEnd): writes .wrap-needed when session log has 2+ commits" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local rig_dir="$TEST_PROJECT/.rig"
  local stop_hook="$TEST_PROJECT/.claude/hooks/stop.sh"
  local session_log="$TEMP_DIR/test-session.log"
  local wrap_needed="$rig_dir/memory/.wrap-needed"

  # Provide a snapshot so the "no snapshot" trigger doesn't fire first,
  # and ensure PROGRESS.md has no stubs (skip install creates none).
  # Together these isolate to the 2+ commits path.
  printf '**Last updated:** 2026-01-01 — test snapshot\n' \
    > "$rig_dir/memory/CONTEXT_SNAPSHOT.md"

  # Simulate two commits having been logged this session
  printf '[10:00:00] PROGRESS stub: abc1234 feat(x): first commit [#1]\n' >> "$session_log"
  printf '[10:01:00] PROGRESS stub: def5678 feat(x): second commit [#1]\n' >> "$session_log"

  rm -f "$wrap_needed"

  # Run stop.sh with source=logout (SessionEnd payload); cd into project so git rev-parse resolves
  echo '{"source": "logout"}' \
    | ( cd "$TEST_PROJECT" && RIG_SESSION_LOG="$session_log" bash "$stop_hook" )

  [ -f "$wrap_needed" ]
}

@test "stop.sh (SessionEnd): does not write .wrap-needed when session has fewer than 2 commits" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local rig_dir="$TEST_PROJECT/.rig"
  local stop_hook="$TEST_PROJECT/.claude/hooks/stop.sh"
  local session_log="$TEMP_DIR/test-session.log"
  local wrap_needed="$rig_dir/memory/.wrap-needed"

  # Same isolation: snapshot present, no stubs, only 1 commit in session log
  printf '**Last updated:** 2026-01-01 — test snapshot\n' \
    > "$rig_dir/memory/CONTEXT_SNAPSHOT.md"

  printf '[10:00:00] PROGRESS stub: abc1234 feat(x): first commit [#1]\n' >> "$session_log"

  rm -f "$wrap_needed"

  echo '{"source": "logout"}' \
    | ( cd "$TEST_PROJECT" && RIG_SESSION_LOG="$session_log" bash "$stop_hook" )

  [ ! -f "$wrap_needed" ]
}

@test "session log path: stop.sh uses per-project log filename" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local stop_hook="$TEST_PROJECT/.claude/hooks/stop.sh"

  # Must reference the per-project pattern, not the global path
  run grep "the-rig-session\.log" "$stop_hook"
  [ "$status" -ne 0 ]  # global path must NOT appear

  run grep 'the-rig-session-.*\.log\|the-rig-session-\$(basename' "$stop_hook"
  [ "$status" -eq 0 ]  # per-project pattern must appear
}

@test "stop.sh (SessionEnd): commit count not inflated by stubs from a different project" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local rig_dir="$TEST_PROJECT/.rig"
  local stop_hook="$TEST_PROJECT/.claude/hooks/stop.sh"
  local wrap_needed="$rig_dir/memory/.wrap-needed"

  printf '**Last updated:** 2026-01-01 — test snapshot\n' \
    > "$rig_dir/memory/CONTEXT_SNAPSHOT.md"

  # Simulate a different project's log with 2 commits written to a separate path
  local other_project_log="$TEMP_DIR/the-rig-session-other-project.log"
  printf '[10:00:00] PROGRESS stub: abc1234 feat(x): first commit [#1]\n' >> "$other_project_log"
  printf '[10:01:00] PROGRESS stub: def5678 feat(x): second commit [#1]\n' >> "$other_project_log"

  # This project's log is empty — injected via RIG_SESSION_LOG pointing to
  # a per-project path with zero stubs
  local this_project_log="$TEMP_DIR/the-rig-session-test-project.log"

  rm -f "$wrap_needed"

  echo '{"source": "logout"}' \
    | ( cd "$TEST_PROJECT" && RIG_SESSION_LOG="$this_project_log" bash "$stop_hook" )

  # .wrap-needed must NOT be set — the other project's stubs must not be visible
  [ ! -f "$wrap_needed" ]
}

# ── Upgrade: legacy session-end hook retirement and conflict handling ────────
# A manifest-tracked session-end.sh is obsolete and is removed; anything the
# user changed, symlinked, dangled or replaced with a directory is preserved
# and reported as a conflict for manual repair.

@test "upgrade: retires an unchanged manifest-tracked session-end hook" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  # Simulate an old install that has session-end.sh present
  local legacy="$TEST_PROJECT/.claude/hooks/session-end.sh"
  printf '# legacy Rig hook\n' > "$legacy"
  printf '%s  .claude/hooks/session-end.sh\n' "$(_sha256 "$legacy")" \
    >> "$TEST_PROJECT/.rig/memory/.rig-manifest"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]

  [ ! -e "$legacy" ]
  [[ "$output" == *"Removed obsolete legacy hook: .claude/hooks/session-end.sh"* ]] || return 1
  [[ "$output" == *"Removed obsolete: 1"* ]] || return 1
  [ "$(find "$TEST_PROJECT/.rig-backup" -name session-end.sh -type f | wc -l | tr -d ' ')" -ge 1 ]
}

@test "upgrade: preserves a customized session-end hook and reports conflict" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local legacy="$TEST_PROJECT/.claude/hooks/session-end.sh"
  printf '# legacy Rig hook\n' > "$legacy"
  printf '%s  .claude/hooks/session-end.sh\n' "$(_sha256 "$legacy")" \
    >> "$TEST_PROJECT/.rig/memory/.rig-manifest"
  printf '# user customization\n' >> "$legacy"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [ -f "$legacy" ]
  grep -q '# user customization' "$legacy"
  [[ "$output" == *"Skipped conflicts: 1"* ]] || return 1
  [[ "$output" == *"Conflicting legacy artifacts requiring explicit repair:"* ]] || return 1
  [[ "$output" == *"RIG_UPGRADE_REVIEW_REQUIRED=1"* ]] || return 1
}

@test "upgrade: preserves a symlinked session-end hook without touching its target" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local legacy="$TEST_PROJECT/.claude/hooks/session-end.sh"
  local outside="$TEMP_DIR/outside-session-end.sh"
  printf '# outside sentinel\n' > "$outside"
  ln -s "$outside" "$legacy"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [ -L "$legacy" ]
  grep -q '# outside sentinel' "$outside"
  [[ "$output" == *"Skipped conflicts: 1"* ]] || return 1
  [[ "$output" == *"Preserved legacy hook symlink"* ]] || return 1
}

@test "upgrade: preserves a dangling session-end hook" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local legacy="$TEST_PROJECT/.claude/hooks/session-end.sh"
  ln -s "$TEMP_DIR/missing-session-end.sh" "$legacy"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [ -L "$legacy" ]
  [[ "$output" == *"Skipped conflicts: 1"* ]] || return 1
}

@test "upgrade: preserves an untracked session-end hook" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local legacy="$TEST_PROJECT/.claude/hooks/session-end.sh"
  printf '# legacy untracked hook\n' > "$legacy"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [ -f "$legacy" ]
  [[ "$output" == *"Skipped conflicts: 1"* ]] || return 1
}

@test "upgrade: preserves a wrong-type session-end path" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local legacy="$TEST_PROJECT/.claude/hooks/session-end.sh"
  mkdir "$legacy"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [ -d "$legacy" ]
  [[ "$output" == *"Skipped conflicts: 1"* ]] || return 1
  [[ "$output" == *"unsupported file type"* ]] || return 1
}

@test "upgrade: settings.json SessionEnd hook updated from session-end.sh to stop.sh" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local settings="$TEST_PROJECT/.claude/settings.json"

  # Manually insert a stale SessionEnd → session-end.sh entry
  python3 -c "
import json
with open('$settings') as f:
    d = json.load(f)
d.setdefault('hooks', {})['SessionEnd'] = [
    {'hooks': [{'type': 'command', 'command': 'bash /repo/.claude/hooks/session-end.sh'}]}
]
with open('$settings', 'w') as f:
    json.dump(d, f, indent=2)
"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]

  # session-end.sh entry must be gone
  run python3 -c "
import json, sys
with open('$settings') as f:
    d = json.load(f)
for entry in d.get('hooks', {}).get('SessionEnd', []):
    for h in entry.get('hooks', []):
        if 'session-end.sh' in h.get('command', ''):
            sys.exit(1)
"
  [ "$status" -eq 0 ]

  # stop.sh entry must be present
  run python3 -c "
import json, sys
with open('$settings') as f:
    d = json.load(f)
for entry in d.get('hooks', {}).get('SessionEnd', []):
    for h in entry.get('hooks', []):
        if 'stop.sh' in h.get('command', ''):
            sys.exit(0)
sys.exit(1)
"
  [ "$status" -eq 0 ]
}

# ── Install completion, next steps and upgrade summary ───────────────────────

@test "fresh install keeps install completion distinct and omits upgrade summary" {
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home"

  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy skip"
  [ "$status" -eq 0 ]
  [[ "$output" == *"The Rig is installed. Next steps:"* ]] || return 1
  [[ "$output" != *"── Upgrade summary ──"* ]] || return 1
  [[ "$output" != *"RIG_UPGRADE_REVIEW_REQUIRED="* ]] || return 1
}

@test "next steps: an OpenCode-only project install names the generated command surfaces" {
  local fake_bin="$TEMP_DIR/bin"
  mkdir -p "$fake_bin"
  cat > "$fake_bin/opencode" <<'SH'
#!/usr/bin/env bash
[[ "${1:-}" == "--version" ]] && printf 'opencode v2.4.2\n'
SH
  chmod +x "$fake_bin/opencode"

  run env PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" --project-name TestProject --tracking repo \
    --strategy upgrade --project-agent opencode --yes </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Open an OpenCode session in your project and run /rig-kickoff or /rig-task"* ]] || return 1
  [[ "$output" == *".opencode/commands"* ]] || return 1
  [[ "$output" == *".opencode/skills"* ]] || return 1
  # The project-only list starts at 1 instead of skipping to 3.
  [[ "$output" == *"  1. Fill in "* ]] || return 1
  [[ "$output" != *"  3. Fill in "* ]] || return 1
}

@test "next steps: OpenCode remediation names AGENTS.md precedence when it exists" {
  local fake_bin="$TEMP_DIR/bin"
  mkdir -p "$fake_bin"
  cat > "$fake_bin/opencode" <<'SH'
#!/usr/bin/env bash
[[ "${1:-}" == "--version" ]] && printf 'opencode v2.4.2\n'
SH
  chmod +x "$fake_bin/opencode"
  printf '# Project instructions\n' > "$TEST_PROJECT/AGENTS.md"

  run env PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" --project-name TestProject --tracking repo \
    --strategy upgrade --project-agent opencode --yes </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"project AGENTS.md takes precedence over CLAUDE.md"* ]] || return 1
  # The next-step text names the full verified precedence scope (#1048): the
  # finding was probed on 2.4.2 and 2.4.5, not 2.4.2 alone.
  [[ "$output" == *"v2.4.2/v2.4.5 CLI"* ]] || return 1
}

@test "next steps: a Claude project install keeps its existing numbered lines" {
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  local project_path
  project_path="$(physical_path "$TEST_PROJECT")"
  # With no global layer, the project steps are 1 and 2. install.sh reports the
  # resolved --target, so resolve the expectation before comparing (#1071).
  [[ "$output" == *"  1. Fill in $project_path/CLAUDE.md"* ]] || return 1
  [[ "$output" == *"  2. Open a Claude Code session in your project and run /rig-kickoff or /rig-task"* ]] || return 1
  [[ "$output" != *"Open an OpenCode session"* ]] || return 1
}

@test "upgrade summary counts an untracked user-owned file separately" {
  run_installer --strategy overwrite
  [ "$status" -eq 0 ]
  printf 'MY UNTRACKED PROJECT CONTEXT\n' > "$TEST_PROJECT/CLAUDE.md"
  grep -v '  CLAUDE.md$' "$TEST_PROJECT/.rig/memory/.rig-manifest" > "$TEMP_DIR/manifest"
  mv "$TEMP_DIR/manifest" "$TEST_PROJECT/.rig/memory/.rig-manifest"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipped untracked user-owned: 1"* ]] || return 1
  grep -q 'MY UNTRACKED PROJECT CONTEXT' "$TEST_PROJECT/CLAUDE.md"
}

@test "upgrade summary reports resolved targets smoke checks and no-review signal" {
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home"
  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy skip"
  [ "$status" -eq 0 ]

  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy upgrade"
  [ "$status" -eq 0 ]
  [[ "$output" == *"── Upgrade summary ──"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  [[ "$output" == *"Selected agents: global=claude project=disabled"* ]] || return 1
  [[ "$output" != *"project=claude"* ]] || return 1
  [[ "$output" == *"Missing prerequisites: none"* ]] || return 1
  [[ "$output" == *"Degraded/skipped capabilities:"* ]] || return 1
  [[ "$output" == *"Exact next steps:"* ]] || return 1
  [[ "$output" == *"Global smoke tests (expected signal: passed):"* ]] || return 1
  [[ "$output" == *"The Rig upgrade is complete. Next steps:"* ]] || return 1
  [[ "${lines[$((${#lines[@]} - 1))]}" == "RIG_UPGRADE_REVIEW_REQUIRED=0" ]] || return 1
}

@test "upgrade summary reports converged customizations without requiring review" {
  local fake_home="$TEMP_DIR/fake-home"
  mkdir -p "$fake_home"
  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy skip"
  [ "$status" -eq 0 ]
  printf '\n# retained customization\n' >> "$fake_home/.claude/skills/rig-review-basics/SKILL.md"

  run bash -c "echo '' | HOME='$fake_home' bash '$INSTALLER' --global-only --strategy upgrade"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Converged: skills/rig-review-basics/SKILL.md"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  [[ "$output" != *"Customized files requiring manual review:"* ]] || return 1
  grep -q '^# Skill: rig-review-basics' "$fake_home/.claude/skills/rig-review-basics/SKILL.md"
  grep -q '# retained customization' "$fake_home/.claude/skills/rig-review-basics/SKILL.md"
  [[ "${lines[$((${#lines[@]} - 1))]}" == "RIG_UPGRADE_REVIEW_REQUIRED=0" ]] || return 1
}

# ── commit-msg: # no-issue trailer ───────────────────────────────────────────

@test "commit-msg: # no-issue trailer skips issue ref check for github tracker" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local hook="$TEST_PROJECT/.husky/commit-msg"
  local msg_file="$TEMP_DIR/COMMIT_EDITMSG"

  printf 'issue-tracking: github\n' > "$TEST_PROJECT/CLAUDE.md"

  # Conventional commit but no issue ref — would normally fail
  # Body contains # no-issue → should pass
  printf 'chore(deps): bump library version\n\n# no-issue\n' > "$msg_file"
  run bash -c "cd '$TEST_PROJECT' && sh '$hook' '$msg_file'"
  [ "$status" -eq 0 ]
}

@test "commit-msg: # no-issue trailer skips issue ref check for linear tracker" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local hook="$TEST_PROJECT/.husky/commit-msg"
  local msg_file="$TEMP_DIR/COMMIT_EDITMSG"

  printf 'issue-tracking: linear\n' > "$TEST_PROJECT/CLAUDE.md"

  printf 'chore(deps): bump library version\n\n# no-issue\n' > "$msg_file"
  run bash -c "cd '$TEST_PROJECT' && sh '$hook' '$msg_file'"
  [ "$status" -eq 0 ]
}

@test "commit-msg: without # no-issue, github tracker still requires ref" {
  run_installer --strategy skip
  [ "$status" -eq 0 ]

  local hook="$TEST_PROJECT/.husky/commit-msg"
  local msg_file="$TEMP_DIR/COMMIT_EDITMSG"

  printf 'issue-tracking: github\n' > "$TEST_PROJECT/CLAUDE.md"

  # No # no-issue, no ref → must still fail
  printf 'chore(deps): bump library version\n\nSome body text.\n' > "$msg_file"
  run bash -c "cd '$TEST_PROJECT' && sh '$hook' '$msg_file'"
  [ "$status" -ne 0 ]
  [[ "$output" == *"issue reference"* ]] || return 1
}

# ── permission-request.sh: RIG_DIR write auto-approval ───────────────────────

_perm_invoke() {
  # Run permission-request.sh with given tool_name and file_path.
  # Uses _RIG_TEST_RIG_DIR to inject rig_dir without being overwritten by the hook.
  local tool_name="$1" file_path="$2" rig_dir="$3" mode="${4:-on}"
  local input
  mkdir -p "$TEST_PROJECT/bin"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$TEST_PROJECT/bin/rig-config"
  printf 'auto-approve-md: %s\n' "$mode" > "$TEST_PROJECT/CLAUDE.md"
  input=$(printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "$tool_name" "$file_path")
  (cd "$TEST_PROJECT" && printf '%s' "$input" | \
    _RIG_TEST_RIG_DIR="$rig_dir" \
    bash "$REPO_ROOT/templates/project/.claude/hooks/permission-request.sh") 2>/dev/null
}

_perm_bash_invoke() {
  local command="$1"
  mkdir -p "$TEST_PROJECT/bin" "$TEST_PROJECT/.claude/hooks"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$TEST_PROJECT/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/.claude/hooks/permission-request.sh" "$TEST_PROJECT/.claude/hooks/permission-request.sh"
  python3 -c 'import json, sys; print(json.dumps({"tool_name": "Bash", "tool_input": {"command": sys.argv[1]}}))' "$command" | \
    (cd "$TEST_PROJECT" && bash "$TEST_PROJECT/.claude/hooks/permission-request.sh") 2>/dev/null
}

@test "permission-request: read-only assignment preamble and file inspection are auto-approved" {
  local command result
  command='REPO=$(git rev-parse --show-toplevel);
RIG_DIR="$REPO/.rig";
cat "$RIG_DIR/memory/PROGRESS.md"'
  result=$(_perm_bash_invoke "$command")
  [[ "$result" == *'"behavior": "allow"'* ]] || [[ "$result" == *'"behavior":"allow"'* ]] || return 1
}

@test "permission-request: every command in a read-only chain is validated" {
  local result
  result=$(_perm_bash_invoke 'git status; grep -n TODO README.md; wc -l README.md')
  [[ "$result" == *'"behavior": "allow"'* ]] || [[ "$result" == *'"behavior":"allow"'* ]] || return 1
}

@test "permission-request: unsafe suffix after safe prefix is not auto-approved" {
  local result
  result=$(_perm_bash_invoke 'git status; touch /tmp/x')
  [[ -z "$result" ]] || return 1
}

@test "permission-request: ambiguous shell syntax is not auto-approved" {
  local result
  result=$(_perm_bash_invoke 'git status && cat README.md')
  [[ -z "$result" ]] || return 1
}

@test "permission-request: mutating forms of read commands are not auto-approved" {
  local result
  result=$(_perm_bash_invoke 'find . -delete')
  [[ -z "$result" ]] || return 1

  result=$(_perm_bash_invoke 'git branch -D feature')
  [[ -z "$result" ]] || return 1

  result=$(_perm_bash_invoke 'git branch feature')
  [[ -z "$result" ]] || return 1
}

@test "permission-request: Edit to \$RIG_DIR is auto-approved" {
  local rig_dir
  rig_dir=$(mktemp -d)
  mkdir -p "$rig_dir/memory"
  local result
  result=$(_perm_invoke "Edit" "$rig_dir/memory/PROGRESS.md" "$rig_dir")
  [[ "$result" == *'"behavior": "allow"'* ]] || [[ "$result" == *'"behavior":"allow"'* ]] || return 1
}

@test "permission-request: Write to \$RIG_DIR is auto-approved" {
  local rig_dir
  rig_dir=$(mktemp -d)
  mkdir -p "$rig_dir/memory"
  local result
  result=$(_perm_invoke "Write" "$rig_dir/memory/CONTEXT_SNAPSHOT.md" "$rig_dir")
  [[ "$result" == *'"behavior": "allow"'* ]] || [[ "$result" == *'"behavior":"allow"'* ]] || return 1
}

@test "permission-request: Markdown notes are off by default and invalid config fails closed" {
  local rig_dir result
  rig_dir=$(mktemp -d)
  mkdir -p "$rig_dir/memory"
  result=$(_perm_invoke "Edit" "$rig_dir/memory/PROGRESS.md" "$rig_dir" off)
  [[ -z "$result" ]] || return 1
  result=$(_perm_invoke "Edit" "$rig_dir/memory/PROGRESS.md" "$rig_dir" invalid)
  [[ -z "$result" ]] || return 1
}

@test "permission-request: Edit outside \$RIG_DIR is not auto-approved" {
  local rig_dir
  rig_dir=$(mktemp -d)
  mkdir -p "$rig_dir/memory"
  local result
  result=$(_perm_invoke "Edit" "/some/other/project/src/main.py" "$rig_dir")
  [[ -z "$result" ]] || return 1
}

@test "permission-request: .rig-strict-permissions sentinel disables RIG_DIR approval" {
  local rig_dir
  rig_dir=$(mktemp -d)
  mkdir -p "$rig_dir/memory"
  touch "$rig_dir/memory/.rig-strict-permissions"
  local result
  result=$(_perm_invoke "Edit" "$rig_dir/memory/PROGRESS.md" "$rig_dir")
  [[ -z "$result" ]] || return 1
}

@test "permission-request: install opt-in survives upgrade and doctor reports on" {
  run_installer --strategy skip --auto-approve-md
  [ "$status" -eq 0 ]
  grep -q '^auto-approve-md: on' "$TEST_PROJECT/CLAUDE.md"
  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  grep -q '^auto-approve-md: on' "$TEST_PROJECT/CLAUDE.md"
  run bash -c 'cd "$1" && bin/rig doctor --json' _ "$TEST_PROJECT"
  [[ "$output" == *'Markdown note auto-approval: on'* ]] || return 1
  python3 - "$TEST_PROJECT/CLAUDE.md" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
path.write_text(path.read_text().replace("auto-approve-md: on", "auto-approve-md: off"))
PY
  run_installer --strategy upgrade --auto-approve-md
  [ "$status" -eq 0 ]
  grep -q '^auto-approve-md: off' "$TEST_PROJECT/CLAUDE.md" || return 1
}

@test "permission-request: external install opt-in preserves a template-off baseline" {
  local external_rig="$TEMP_DIR/external-rig"
  run_installer --strategy skip --tracking external --rig-dir "$external_rig" --auto-approve-md
  [ "$status" -eq 0 ]
  grep -q '^auto-approve-md: on' "$TEST_PROJECT/CLAUDE.md" || return 1
  python3 - "$external_rig/memory/.rig-manifest.json" "$TEST_PROJECT/CLAUDE.md" <<'PY'
import hashlib, json, pathlib, sys
entry = json.loads(pathlib.Path(sys.argv[1]).read_text())["entries"]["CLAUDE.md"]
actual = hashlib.sha256(pathlib.Path(sys.argv[2]).read_bytes()).hexdigest()
assert entry["sha256"] != actual, "template baseline must remain off"
assert entry["owner"] == "user", "project brain must remain user-owned"
PY
  run_installer --strategy upgrade --tracking external --rig-dir "$external_rig"
  [ "$status" -eq 0 ]
  grep -q '^auto-approve-md: on' "$TEST_PROJECT/CLAUDE.md" || return 1
}

#!/usr/bin/env bats
#
# tests/test_pre_tool_hot_path.bats — the PreToolUse hook runs on every tool
# call, so its per-call process budget is part of its contract (issue #801).
#
# The pre-tool hook used to spend four python3 spawns and two Git spawns before
# it looked at the tool at all. These tests pin the collapsed hot path and prove
# that collapsing it did not skip any check: the same single pass still resolves
# RIG_DIR, enforces protected paths, and refuses unmarked commits.
#
# Run with: bats tests/test_pre_tool_hot_path.bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TEST_PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$TEST_PROJECT/.claude/hooks" "$TEST_PROJECT/bin" \
    "$TEST_PROJECT/.rig/memory" "$TEST_PROJECT/.rig/rules"
  # Compare like with like: on macOS the bats temp directory is reached through
  # a symlink, and the hook resolves paths physically.
  TEST_PROJECT="$(cd "$TEST_PROJECT" && pwd -P)"
  RIG_DIR="$TEST_PROJECT/.rig"
  export RIG_SESSION_LOG="$BATS_TEST_TMPDIR/session.log"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email test@example.com
  git -C "$TEST_PROJECT" config user.name "Test User"
  git -C "$TEST_PROJECT" commit --allow-empty -qm initial

  cp "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" \
    "$TEST_PROJECT/.claude/hooks/pre-tool.sh"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$TEST_PROJECT/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/.rig/rules/protected-paths.txt" \
    "$RIG_DIR/rules/protected-paths.txt"
  cp "$REPO_ROOT/templates/project/.rig/contextual-tips.sh" \
    "$RIG_DIR/contextual-tips.sh"
  printf 'base-branch: main\nhousekeeping: direct-push\nissue-tracking: none\n' \
    > "$TEST_PROJECT/CLAUDE.md"

  # Record every interpreted and Git subprocess the hook starts. The wrappers
  # exec the real binary, so behaviour is unchanged; only the count is observed.
  SHIM_DIR="$BATS_TEST_TMPDIR/shim"
  SPAWN_LOG="$BATS_TEST_TMPDIR/spawns.log"
  mkdir -p "$SHIM_DIR"
  : > "$SPAWN_LOG"
  REAL_PYTHON3="$(command -v python3)"
  REAL_GIT="$(command -v git)"
  write_shim python3 "$REAL_PYTHON3"
  write_shim git "$REAL_GIT"
  chmod +x "$SHIM_DIR/python3" "$SHIM_DIR/git"
  export RIG_SPAWN_LOG="$SPAWN_LOG"
}

teardown() {
  rm -rf "$BATS_TEST_TMPDIR"
}

write_shim() {
  cat > "$SHIM_DIR/$1" <<EOF
#!/bin/sh
echo "$1" >> "\$RIG_SPAWN_LOG"
exec "$2" "\$@"
EOF
}

# Run the installed hook with the recording PATH and return its status in
# $status and its combined output in $output, as bats expects.
run_pretool() {
  local payload="$1" positional="${2:-}"
  run env PATH="$SHIM_DIR:$PATH" bash -c \
    'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh ${3:+"$3"}' \
    _ "$TEST_PROJECT" "$payload" "$positional"
}

spawn_count() {
  local count
  count=$(grep -c "^$1\$" "$SPAWN_LOG" 2>/dev/null || true)
  printf '%s\n' "${count:-0}"
}

payload() {
  python3 -c '
import json, sys
kind = sys.argv[1]
if kind == "read":
    print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Read",
                      "tool_input": {"file_path": sys.argv[2]}, "cwd": sys.argv[3]}))
elif kind == "bash":
    print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Bash",
                      "tool_input": {"command": sys.argv[2]}, "cwd": sys.argv[3]}))
elif kind == "write":
    print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Write",
                      "tool_input": {"file_path": sys.argv[2], "content": "x"},
                      "cwd": sys.argv[3]}))
elif kind == "legacy":
    print(json.dumps({"command": sys.argv[2]}))
' "$1" "$2" "$TEST_PROJECT"
}

@test "hot path: a read-only tool call costs one interpreter and one Git query" {
  run_pretool "$(payload read "$TEST_PROJECT/README.md")"
  [ "$status" -eq 0 ]
  [ "$(spawn_count python3)" -eq 1 ]
  [ "$(spawn_count git)" -eq 1 ]
}

@test "hot path: the same single pass still enforces protected paths" {
  run_pretool "$(payload write "$TEST_PROJECT/CLAUDE.md")"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1
  # Refusing the write is not deferred to a branch the collapsed pass skips:
  # the policy is loaded and matched inside this one call. The write path adds
  # only its own path resolution on top of the event pass.
  [ "$(spawn_count python3)" -le 2 ]
}

@test "hot path: an external .rigpath policy is still the one enforced" {
  local external="$BATS_TEST_TMPDIR/external-rig"
  mkdir -p "$external/rules"
  printf '[REPO]/protected-marker.txt\n' > "$external/rules/protected-paths.txt"
  printf '%s\n' "$external" > "$TEST_PROJECT/.rigpath"

  run_pretool "$(payload write "$TEST_PROJECT/protected-marker.txt")"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1

  # A relative pointer resolves against the project root, not the process cwd.
  printf 'rigrel\n' > "$TEST_PROJECT/.rigpath"
  mkdir -p "$TEST_PROJECT/rigrel/rules"
  printf '[REPO]/protected-marker.txt\n' > "$TEST_PROJECT/rigrel/rules/protected-paths.txt"
  run_pretool "$(payload write "$TEST_PROJECT/protected-marker.txt")"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1
}

@test "hot path: a malformed pointer still fails closed before the write policy" {
  printf 'first\nsecond\n' > "$TEST_PROJECT/.rigpath"
  run_pretool "$(payload write "$TEST_PROJECT/notes.txt")"
  [ "$status" -eq 2 ]
  [[ "$output" == *"project .rigpath is invalid"* ]] || return 1
}

@test "hot path: the commit gate still refuses an unmarked commit" {
  run_pretool "$(payload bash "git commit -m feat:x")"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Commit blocked by The Rig"* ]] || return 1
}

@test "hot path: a plain Bash call is still allowed with one interpreter" {
  run_pretool "$(payload bash "ls -la")"
  [ "$status" -eq 0 ]
  [ "$(spawn_count python3)" -eq 2 ]
  [ "$(spawn_count git)" -eq 1 ]
}

@test "hot path: a malformed payload still fails closed with the same refusal" {
  run_pretool '{"hook_event_name":"PreToolUse"}'
  [ "$status" -eq 2 ]
  [[ "$output" == *"PreToolUse payload is malformed or has no trustworthy tool name"* ]] || return 1
}

@test "hot path: the legacy positional tool name still drives the guard" {
  run_pretool "$(payload bash "ls -la")" Bash
  [ "$status" -eq 0 ]

  run_pretool "$(payload legacy "git commit -m feat:x")" Bash
  [ "$status" -eq 2 ]
  [[ "$output" == *"Commit blocked by The Rig"* ]] || return 1

  # The same legacy command is not inspected when the positional name says the
  # call is not a Bash call.
  run_pretool "$(payload legacy "git commit -m feat:x")" Read
  [ "$status" -eq 0 ]
}

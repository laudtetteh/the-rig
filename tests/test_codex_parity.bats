#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TEST_ROOT="$(mktemp -d)"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_PROJECT/.claude/hooks" "$TEST_PROJECT/.codex/hooks" \
    "$TEST_PROJECT/.rig/memory/sessions" "$TEST_PROJECT/.rig/rules"
  TEST_PROJECT="$(cd "$TEST_PROJECT" && pwd -P)"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" commit --allow-empty -m initial -q

  cp "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" \
    "$TEST_PROJECT/.claude/hooks/pre-tool.sh"
  cp "$REPO_ROOT/templates/project/.claude/hooks/post-tool.sh" \
    "$TEST_PROJECT/.claude/hooks/post-tool.sh"
  cp "$REPO_ROOT/templates/project/.claude/hooks/session-start.sh" \
    "$TEST_PROJECT/.claude/hooks/session-start.sh"
  cp "$REPO_ROOT/templates/project/.codex/hooks/rig-adapter.sh" \
    "$TEST_PROJECT/.codex/hooks/rig-adapter.sh"
  mkdir -p "$TEST_PROJECT/bin"
  cp "$REPO_ROOT/templates/project/bin/rig" "$TEST_PROJECT/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$TEST_PROJECT/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$TEST_PROJECT/bin/rig-config"
  cp "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" "$TEST_PROJECT/bin/rig-session-resolve.py"
  chmod +x "$TEST_PROJECT/bin/rig"
  cp "$REPO_ROOT/templates/project/.rig/rules/protected-paths.txt" \
    "$TEST_PROJECT/.rig/rules/protected-paths.txt"
  local rig_hash
  rig_hash="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$TEST_PROJECT/bin/rig")"
  printf 'abc123  .rig/rules/protected-paths.txt\n%s  bin/rig\n' "$rig_hash" \
    > "$TEST_PROJECT/.rig/memory/.rig-manifest"
  printf '# Parity snapshot\nshared context\n' \
    > "$TEST_PROJECT/.rig/memory/CONTEXT_SNAPSHOT.md"
  DIRECT_SESSION_PID="$$"
  CODEX_SESSION_PID="$(( $$ + 1 ))"
}

@test "hand-maintained Codex sprint adapter names current batch and validation gates" {
  local skill="$REPO_ROOT/templates/project/.codex/skills/rig-sprint/SKILL.md"
  for phrase in 'N-issues-to-M-PRs' 'Dependency Surface Audit' \
    'shared-file exclusivity' 'closing keywords' 'full local Bats suite'; do
    grep -Fq "$phrase" "$skill"
  done
}

teardown() {
  rm -rf "$TEST_ROOT"
  rm -f "/tmp/.rig-session-${DIRECT_SESSION_PID}.uuid" \
    "/tmp/.rig-session-${CODEX_SESSION_PID}.uuid"
}

run_claude_pretool() {
  local tool="$1" payload="$2"
  run bash -c 'cd "$1" && printf "%s" "$3" | bash .claude/hooks/pre-tool.sh "$2"' \
    _ "$TEST_PROJECT" "$tool" "$payload"
}

run_claude_pretool_from_settings() {
  local payload="$1"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' \
    _ "$TEST_PROJECT" "$payload"
}

setup_linked_hook_worktrees() {
  git -C "$TEST_PROJECT" checkout -q -B main
  LINKED_FEATURE="$TEST_ROOT/feature-worktree"
  git -C "$TEST_PROJECT" worktree add -q -b feature/hook-check "$LINKED_FEATURE"
  mkdir -p "$LINKED_FEATURE/.claude/hooks" "$LINKED_FEATURE/.rig/rules" \
    "$LINKED_FEATURE/.rig/memory"
  cp "$TEST_PROJECT/.claude/hooks/pre-tool.sh" "$LINKED_FEATURE/.claude/hooks/pre-tool.sh"
  mkdir -p "$LINKED_FEATURE/bin"
  cp "$TEST_PROJECT/bin/rig-path.py" "$LINKED_FEATURE/bin/rig-path.py"
  cp "$TEST_PROJECT/.rig/rules/protected-paths.txt" "$LINKED_FEATURE/.rig/rules/protected-paths.txt"
}

run_linked_pretool() {
  local payload="$1"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' \
    _ "$LINKED_FEATURE" "$payload"
}

setup_claude_managed_worktree() {
  local branch_path="$TEST_PROJECT/.claude/worktrees/agent-session"
  mkdir -p "$(dirname "$branch_path")"
  git -C "$TEST_PROJECT" worktree add -q -b rig/agent-session "$branch_path"
  CLAUDE_MANAGED_WORKTREE="$branch_path"
}

run_codex_adapter() {
  local payload="$1"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .codex/hooks/rig-adapter.sh' \
    _ "$TEST_PROJECT" "$payload"
}

install_runtime_git_hook() {
  local layout="${1:-native}" hook_dir
  if [ "$layout" = husky ]; then
    hook_dir="$TEST_PROJECT/.husky"
    mkdir -p "$hook_dir"
    git -C "$TEST_PROJECT" config core.hooksPath .husky
  else
    hook_dir="$TEST_PROJECT/.git/hooks"
  fi
  cp "$REPO_ROOT/templates/project/.husky/commit-msg" "$hook_dir/commit-msg"
  cp "$REPO_ROOT/templates/project/.husky/filter-commit-message-inplace.sh" "$hook_dir/filter-commit-message-inplace.sh"
  chmod +x "$hook_dir/commit-msg"
}

bash_payload() {
  python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2"
}

approval_path() {
  local repo="$1" value
  value="$(git -C "$repo" rev-parse --git-path rig-commit-ok)"
  case "$value" in
    /*) ;;
    *) value="$repo/$value" ;;
  esac
  printf '%s\n' "$value"
}

@test "normal Claude PreToolUse Edit denies a protected path with blocking exit 2" {
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"file_path":sys.argv[1],"old_string":"old","new_string":"new"}}))' "$TEST_PROJECT/CLAUDE.md")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1
}

@test "normal Claude PreToolUse NotebookEdit checks notebook_path" {
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"NotebookEdit","tool_input":{"notebook_path":sys.argv[1],"cell_number":0,"new_source":"unsafe"}}))' "$TEST_PROJECT/CLAUDE.md")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1
}

@test "native Bash hook blocks plain unmarked commit even with approval" {
  touch "$(approval_path "$TEST_PROJECT")"
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git commit -m \"fix: example\""}}'
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *'Commit blocked by The Rig'* ]] || return 1
  [ -f "$(approval_path "$TEST_PROJECT")" ]
  install_runtime_git_hook
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"RIG_COMMIT_POLICY=guarded git commit -m \"fix: example\""}}'
  mv "$(approval_path "$TEST_PROJECT")" "$TEST_ROOT/approval-held"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *'Approval is missing'* ]] || return 1
  mv "$TEST_ROOT/approval-held" "$(approval_path "$TEST_PROJECT")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  [ -f "$(approval_path "$TEST_PROJECT")" ]
}

@test "marked visible commit falls back without a Git hook and rejects an incompatible installed hook" {
  git -C "$TEST_PROJECT" checkout -qb fix/hookless
  touch "$(approval_path "$TEST_PROJECT")"
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"RIG_COMMIT_POLICY=guarded git commit -m \"fix: skipped\""}}'
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
  touch "$(approval_path "$TEST_PROJECT")"
  cat > "$TEST_PROJECT/.git/hooks/commit-msg" <<'HOOK'
#!/bin/sh
# RIG_COMMIT_POLICY=guarded appears only in this comment; no approval is checked.
exit 0
HOOK
  chmod +x "$TEST_PROJECT/.git/hooks/commit-msg"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *'does not support guarded commits'* ]] || return 1
  [ -f "$(approval_path "$TEST_PROJECT")" ]
  install_runtime_git_hook
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  [ -f "$(approval_path "$TEST_PROJECT")" ]
}

@test "guarded hook probe confines an accidental wrapper write outside the project" {
  install_runtime_git_hook
  touch "$(approval_path "$TEST_PROJECT")"
  mv "$TEST_PROJECT/.git/hooks/commit-msg" "$TEST_PROJECT/.git/hooks/commit-msg-real"
  cat > "$TEST_PROJECT/.git/hooks/commit-msg" <<'HOOK'
#!/bin/sh
"$(dirname "$0")/commit-msg-real" "$1" || exit $?
printf 'wrapper wrote here\n' >> "$1"
HOOK
  chmod +x "$TEST_PROJECT/.git/hooks/commit-msg"
  local payload
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"RIG_COMMIT_POLICY=guarded git commit -m \"fix: probe [#593]\""}}'
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/--rig-policy-probe" ]
  [ -f "$(approval_path "$TEST_PROJECT")" ]
}

@test "hookless fallback keeps base-branch chore/docs policy and claims one approval" {
  git -C "$TEST_PROJECT" checkout -q -B main
  touch "$(approval_path "$TEST_PROJECT")"
  payload="$(bash_payload "$TEST_PROJECT" 'RIG_COMMIT_POLICY=guarded git commit -m "docs: allowed [#593]"')"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Commit to 'main' blocked"* ]] || return 1
  [ -f "$(approval_path "$TEST_PROJECT")" ]

  printf 'housekeeping: direct-push\n' > "$TEST_PROJECT/CLAUDE.md"
  payload="$(bash_payload "$TEST_PROJECT" 'RIG_COMMIT_POLICY=guarded git commit -m "fix: blocked [#593]"')"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *'Direct-to-main commit blocked'* ]] || return 1
  [ -f "$(approval_path "$TEST_PROJECT")" ]

  payload="$(bash_payload "$TEST_PROJECT" 'RIG_COMMIT_POLICY=guarded git commit -m "docs: allowed [#593]"')"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
  [ -f "$TEST_PROJECT/.rig/memory/.rig-commit-fallback-pending-legacy" ]
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
}

@test "hookless fallback protects the configured base branch like main" {
  git -C "$TEST_PROJECT" checkout -q -B develop
  printf 'base-branch: develop\n' > "$TEST_PROJECT/CLAUDE.md"
  touch "$(approval_path "$TEST_PROJECT")"
  payload="$(bash_payload "$TEST_PROJECT" 'RIG_COMMIT_POLICY=guarded git commit -m "feat: blocked [#659]"')"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Commit to 'develop' blocked"* ]] || return 1
  [ -f "$(approval_path "$TEST_PROJECT")" ]

  printf 'base-branch: develop\nhousekeeping: direct-push\n' > "$TEST_PROJECT/CLAUDE.md"
  payload="$(bash_payload "$TEST_PROJECT" 'RIG_COMMIT_POLICY=guarded git commit -m "feat: blocked [#659]"')"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *'Direct-to-develop commit blocked'* ]] || return 1

  payload="$(bash_payload "$TEST_PROJECT" 'RIG_COMMIT_POLICY=guarded git commit -m "chore: allowed [#659]"')"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]

  printf 'base-branch: "develop"\n' > "$TEST_PROJECT/CLAUDE.md"
  touch "$(approval_path "$TEST_PROJECT")"
  payload="$(bash_payload "$TEST_PROJECT" 'RIG_COMMIT_POLICY=guarded git commit -m "feat: blocked [#659]"')"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Commit to 'develop' blocked"* ]] || return 1
}

@test "hookless fallback rejects and clears stale approval" {
  git -C "$TEST_PROJECT" checkout -qb fix/hookless-ttl
  touch "$(approval_path "$TEST_PROJECT")"
  touch -t 200001010000 "$(approval_path "$TEST_PROJECT")"
  payload="$(bash_payload "$TEST_PROJECT" 'RIG_COMMIT_POLICY=guarded git commit -m "fix: stale [#593]"')"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *'stale'* ]] || return 1
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
}

@test "Codex adapter uses the same hookless one-shot fallback" {
  git -C "$TEST_PROJECT" checkout -qb fix/codex-hookless
  touch "$(approval_path "$TEST_PROJECT")"
  payload="$(bash_payload "$TEST_PROJECT" 'RIG_COMMIT_POLICY=guarded git commit -m "fix: codex fallback [#593]"')"
  run_codex_adapter "$payload"
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
  [ -f "$TEST_PROJECT/.rig/memory/.rig-commit-fallback-pending-legacy" ]
}

@test "marked visible commit refuses explicit Git and Husky hook bypass flags" {
  install_runtime_git_hook
  touch "$(approval_path "$TEST_PROJECT")"
  local command payload
  for command in \
    'RIG_COMMIT_POLICY=guarded git commit --no-verify -m example' \
    'RIG_COMMIT_POLICY=guarded git commit -n -m example' \
    'RIG_COMMIT_POLICY=guarded git -c core.hooksPath=/dev/null commit -m example' \
    'HUSKY=0 RIG_COMMIT_POLICY=guarded git commit -m example'; do
    payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "$command")"
    run_claude_pretool_from_settings "$payload"
    [ "$status" -eq 2 ] || { echo "Unexpectedly allowed: $command" >&3; return 1; }
  done
}

@test "marked visible commit checks native linked worktree target and Husky path" {
  setup_linked_hook_worktrees
  install_runtime_git_hook
  touch "$(approval_path "$TEST_PROJECT")"
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "RIG_COMMIT_POLICY=guarded git -C '$LINKED_FEATURE' commit -m example")"
  run_linked_pretool "$payload"
  [ "$status" -eq 2 ]
  touch "$(approval_path "$LINKED_FEATURE")"
  run_linked_pretool "$payload"
  [ "$status" -eq 0 ]

  install_runtime_git_hook husky
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"RIG_COMMIT_POLICY=guarded git commit -m example"}}'
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  git -C "$TEST_PROJECT" config core.hooksPath /dev/null
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
}

@test "marked visible commit in an unrelated repository is outside the project guard" {
  install_runtime_git_hook
  touch "$(approval_path "$TEST_PROJECT")"
  other="$TEST_ROOT/unrelated"
  mkdir -p "$other"
  git -C "$other" init -q
  payload="$(bash_payload "$TEST_PROJECT" "RIG_COMMIT_POLICY=guarded git -C '$other' commit --allow-empty -m example")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  run_codex_adapter "$payload"
  [ "$status" -eq 0 ]
  [ -f "$(approval_path "$TEST_PROJECT")" ]
}

@test "marked commit resolves nested shell, cd dash, subshell and pipeline cwd safely" {
  setup_linked_hook_worktrees
  install_runtime_git_hook
  touch "$(approval_path "$LINKED_FEATURE")"
  local command payload
  for command in \
    "bash -c 'cd \"$TEST_PROJECT\" && RIG_COMMIT_POLICY=guarded git commit -m example'" \
    "cd '$LINKED_FEATURE' && cd - && RIG_COMMIT_POLICY=guarded git commit -m example" \
    "( cd '$LINKED_FEATURE'; true ); RIG_COMMIT_POLICY=guarded git commit -m example" \
    "cd '$LINKED_FEATURE' | true; RIG_COMMIT_POLICY=guarded git commit -m example" \
    "true | cd '$LINKED_FEATURE'; RIG_COMMIT_POLICY=guarded git commit -m example"; do
    payload="$(bash_payload "$TEST_PROJECT" "$command")"
    run_claude_pretool_from_settings "$payload"
    [ "$status" -eq 2 ] || { echo "Unexpectedly allowed: $command" >&3; return 1; }
  done
}

@test "marked multi-repository commit chain is blocked before execution" {
  setup_linked_hook_worktrees
  install_runtime_git_hook
  touch "$(approval_path "$LINKED_FEATURE")" "$(approval_path "$TEST_PROJECT")"
  payload="$(bash_payload "$TEST_PROJECT" "RIG_COMMIT_POLICY=guarded git -C '$LINKED_FEATURE' commit -m first; RIG_COMMIT_POLICY=guarded git -C '$TEST_PROJECT' commit -m second")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [ -f "$(approval_path "$LINKED_FEATURE")" ]
  [ -f "$(approval_path "$TEST_PROJECT")" ]
}

@test "marked visible Git environment override is refused before target inference" {
  setup_linked_hook_worktrees
  install_runtime_git_hook
  touch "$(approval_path "$LINKED_FEATURE")" "$(approval_path "$TEST_PROJECT")"
  payload="$(bash_payload "$TEST_PROJECT" "GIT_DIR='$TEST_PROJECT/.git' GIT_WORK_TREE='$LINKED_FEATURE' RIG_COMMIT_POLICY=guarded git commit -m example")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *'environment overrides'* ]] || return 1
}

@test "early Bash check distinguishes inert script heredoc from executable substitution" {
  local command payload
  command=$'cat > example.sh <<\x27EOF\x27\n#!/bin/sh\ngit commit -m "text only"\nEOF'
  payload="$(bash_payload "$TEST_PROJECT" "$command")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]

  command=$'cat <<EOF\n$(git commit -m "executed")\nEOF'
  payload="$(bash_payload "$TEST_PROJECT" "$command")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
}

@test "commit guard ignores quoted text, comments, and inert heredoc payloads" {
  local command payload
  for command in \
    'bin/rig memory append-gap --observation "the git commit command failed"' \
    'echo "the git commit command failed"' \
    'echo git commit' \
    'echo "before" # git commit in a comment is not a command' \
    $'# git commit -m "comment only"\ntrue' \
    $'cat <<EOF\nthe git commit command failed\nEOF'; do
    payload="$(bash_payload "$TEST_PROJECT" "$command")"
    run_claude_pretool_from_settings "$payload"
    [ "$status" -eq 0 ] || { echo "Unexpectedly blocked: $command ($output)" >&3; return 1; }
    run_codex_adapter "$payload"
    [ "$status" -eq 0 ] || { echo "Unexpectedly blocked via Codex: $command ($output)" >&3; return 1; }
  done
  for command in \
    "git commit -m example" \
    "bash -c 'git commit -m example'" \
    "sh -c 'git commit -m example'" \
    $'bash <<\x27EOF\x27\ngit commit -m example\nEOF' \
    $'RIG_COMMIT_POLICY=guarded git commit -m first; git commit -m second'; do
    payload="$(bash_payload "$TEST_PROJECT" "$command")"
    run_claude_pretool_from_settings "$payload"
    [ "$status" -eq 2 ] || { echo "Unexpectedly allowed: $command ($output)" >&3; return 1; }
  done
}

@test "linked worktree missing Husky hooks fails closed without consuming approval" {
  local payload
  setup_linked_hook_worktrees
  mkdir -p "$LINKED_FEATURE/.rig/memory" "$LINKED_FEATURE/.husky"
  cp "$REPO_ROOT/templates/project/.husky/commit-msg" "$LINKED_FEATURE/.husky/commit-msg"
  git -C "$TEST_PROJECT" config core.hooksPath .husky/_
  touch "$(approval_path "$LINKED_FEATURE")"
  payload="$(bash_payload "$TEST_PROJECT" "RIG_COMMIT_POLICY=guarded git -C '$LINKED_FEATURE' commit --allow-empty -m 'fix: broken hooks [#593]'")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Rig git hooks are incomplete"* ]] || return 1
  [ -f "$(approval_path "$LINKED_FEATURE")" ]

  mkdir -p "$LINKED_FEATURE/.husky/_"
  cp "$REPO_ROOT/templates/project/.husky/commit-msg" "$LINKED_FEATURE/.husky/_/commit-msg"
  chmod +x "$LINKED_FEATURE/.husky/_/commit-msg"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ] || { echo "$output" >&3; return 1; }
  [ -f "$(approval_path "$LINKED_FEATURE")" ]
}

@test "commit guard catches wrapper and comment-heredoc edge cases" {
  local command payload
  for command in \
    $'# <<EOF\ngit commit -m bypass\nEOF' \
    'echo $((1 << n)); git commit -m bypass' \
    $'(( 1 << n ))\ngit commit -m bypass' \
    $'let x=1<<n\ngit commit -m bypass' \
    $'`let x=1<<n`\ngit commit -m bypass' \
    $'echo $[1 << n]\ngit commit -m bypass' \
    $'cat <<EOF\n\'$(git commit -m bypass)\'\nEOF' \
    'sudo -u root git commit -m bypass' \
    'timeout 5 git commit -m bypass' \
    'env -u FOO git commit -m bypass' \
    'env -uSOME_VAR git commit -m bypass' \
    'env -C/tmp/Src git commit -m bypass' \
    'nice -n 5 git commit -m bypass' \
    'sudo -S git commit -m bypass' \
    "env -S'git commit -m bypass'" \
    "env -iS'git commit -m bypass'" \
    'env -S git commit -m bypass' \
    'env --split-string git commit -m bypass'; do
    payload="$(bash_payload "$TEST_PROJECT" "$command")"
    run_claude_pretool_from_settings "$payload"
    [ "$status" -eq 2 ] || { echo "Unexpectedly allowed: $command ($output)" >&3; return 1; }
  done
}

@test "guarded commit target ignores comment and inert heredoc commit text" {
  install_runtime_git_hook
  local command payload
  for command in \
    "RIG_COMMIT_POLICY=guarded git commit --allow-empty -m 'fix: real [#593]' # git commit -m fake" \
    $'cat <<EOF\nline\ngit commit -m fake\nEOF\nRIG_COMMIT_POLICY=guarded git commit --allow-empty -m \'fix: real [#593]\'' \
    $'cat <<EOF\n$(RIG_COMMIT_POLICY=guarded git commit --allow-empty -m \'fix: real [#593]\')\nEOF' \
    "RIG_COMMIT_POLICY=guarded env -S'git commit --allow-empty -m \"fix: real [#593]\"'"; do
    touch "$(approval_path "$TEST_PROJECT")"
    payload="$(bash_payload "$TEST_PROJECT" "$command")"
    run_claude_pretool_from_settings "$payload"
    [ "$status" -eq 0 ] || { echo "Unexpectedly blocked: $command ($output)" >&3; return 1; }
    rm -f "$(approval_path "$TEST_PROJECT")"
  done
}

@test "intentional hookless fallback ignores custom non-Rig Husky hook" {
  git -C "$TEST_PROJECT" checkout -qb fix/hookless-custom
  mkdir -p "$TEST_PROJECT/.husky"
  printf '#!/bin/sh\nexit 0\n' > "$TEST_PROJECT/.husky/commit-msg"
  chmod +x "$TEST_PROJECT/.husky/commit-msg"
  touch "$(approval_path "$TEST_PROJECT")"
  local payload
  payload="$(bash_payload "$TEST_PROJECT" "RIG_COMMIT_POLICY=guarded git commit --allow-empty -m 'fix: hookless custom [#593]'")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ] || { echo "$output" >&3; return 1; }
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
}

@test "normal Claude PreToolUse rejects malformed payload and allows ordinary read" {
  run_claude_pretool_from_settings '{broken'
  [ "$status" -eq 2 ]
  run_claude_pretool_from_settings '{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"/tmp/example"}}'
  [ "$status" -eq 0 ]
}

@test "legacy positional payload retains protected block and approved-push behavior" {
  run_claude_pretool Edit "$(python3 -c 'import json,sys; print(json.dumps({"file_path":sys.argv[1]}))' "$TEST_PROJECT/CLAUDE.md")"
  [ "$status" -eq 2 ]
  run_claude_pretool_from_settings '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git push origin current-branch"}}'
  [ "$status" -eq 0 ]
}

@test "normal Claude hook denies external Rig governance path and missing policy" {
  external_rig="$TEST_ROOT/external-rig"
  mkdir -p "$external_rig/rules"
  cp "$REPO_ROOT/templates/project/.rig/rules/protected-paths.txt" "$external_rig/rules/protected-paths.txt"
  printf '%s\n' "$external_rig" > "$TEST_PROJECT/.rigpath"
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":sys.argv[1],"content":"unsafe"}}))' "$external_rig/rules/protected-paths.txt")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1
  rm "$external_rig/rules/protected-paths.txt"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"missing or unreadable"* ]] || return 1
}

@test "normal Claude hook uses installed project root after cwd changes" {
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"file_path":sys.argv[1]}}))' "$TEST_PROJECT/CLAUDE.md")"
  run bash -c 'cd "$1" && printf "%s" "$3" | bash "$2/.claude/hooks/pre-tool.sh"' \
    _ "$TEST_ROOT" "$TEST_PROJECT" "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1
}

@test "commit guard scopes project commits and allows unrelated scratch repositories" {
  local other payload
  other="$TEST_ROOT/scratch"
  mkdir -p "$other"
  git -C "$other" init -q
  git -C "$other" config user.email test@example.com
  git -C "$other" config user.name "Test User"

  payload="$(bash_payload "$TEST_PROJECT" "git commit --allow-empty -m fix:example")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]

  payload="$(bash_payload "$other" "git commit --allow-empty -m test")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ] || { echo "$output" >&3; return 1; }
  run_codex_adapter "$payload"
  [ "$status" -eq 0 ] || { echo "$output" >&3; return 1; }

  payload="$(bash_payload "$TEST_PROJECT" "git -C '$other' commit --allow-empty -m test")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ] || { echo "$output" >&3; return 1; }

  payload="$(bash_payload "$other" "git -C '$TEST_PROJECT' commit --allow-empty -m fix:example")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  run_codex_adapter "$payload"
  [ "$status" -eq 2 ]

  install_runtime_git_hook
  touch "$(approval_path "$TEST_PROJECT")"
  payload="$(bash_payload "$other" "RIG_COMMIT_POLICY=guarded git -C '$TEST_PROJECT' commit --allow-empty -m 'fix: scoped [#593]'")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ] || { echo "$output" >&3; return 1; }

  payload="$(bash_payload "$TEST_PROJECT" "D='$other'; git -C \"\$D\" commit --allow-empty -m test")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
}

@test "Claude writes in its own managed worktree stay in that checkout" {
  setup_claude_managed_worktree
  target="$CLAUDE_MANAGED_WORKTREE/src/app.py"
  payload="$(claude_write_payload "$CLAUDE_MANAGED_WORKTREE" "$target")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "Claude primary-rooted session cannot write into another managed worktree" {
  setup_claude_managed_worktree
  target="$CLAUDE_MANAGED_WORKTREE/src/app.py"
  payload="$(claude_write_payload "$TEST_PROJECT" "$target")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"another Claude worktree"* ]] || return 1
  [[ "$output" != *'"updatedInput"'* ]] || return 1
  printf 'worktree-writes: primary\n' > "$TEST_PROJECT/CLAUDE.md"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"updatedInput"'* ]] || return 1
  [[ "$output" == *"$TEST_PROJECT/src/app.py"* ]] || return 1
}

@test "Claude worktree isolation follows symlink aliases to another managed worktree" {
  setup_claude_managed_worktree
  alias="$TEST_PROJECT/worktree-alias"
  ln -s "$CLAUDE_MANAGED_WORKTREE" "$alias"
  target="$alias/src/new-file.py"
  payload="$(claude_write_payload "$TEST_PROJECT" "$target")"

  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"another Claude worktree"* ]] || return 1

  printf 'worktree-writes: primary\n' > "$TEST_PROJECT/CLAUDE.md"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"updatedInput"'* ]] || return 1
  [[ "$output" == *"$TEST_PROJECT/src/new-file.py"* ]] || return 1
}

@test "Codex apply_patch inside its managed worktree keeps the worktree target" {
  setup_claude_managed_worktree
  patch=$'*** Begin Patch\n*** Add File: src/new-file.txt\n+safe\n*** End Patch'
  run_codex_adapter "$(codex_patch_payload "$CLAUDE_MANAGED_WORKTREE" "$patch")"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "legacy worktree redirect still checks governance at its destination" {
  setup_claude_managed_worktree
  printf 'worktree-writes: primary\n' > "$TEST_PROJECT/CLAUDE.md"
  target="$CLAUDE_MANAGED_WORKTREE/CLAUDE.md"
  payload="$(claude_write_payload "$TEST_PROJECT" "$target")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1
  [[ "$output" != *'"updatedInput"'* ]] || return 1
}

@test "symlink alias to protected governance path is denied" {
  printf 'governance\n' > "$TEST_PROJECT/CLAUDE.md"
  ln -s "$TEST_PROJECT/CLAUDE.md" "$TEST_PROJECT/alias.md"
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"file_path":sys.argv[1]}}))' "$TEST_PROJECT/alias.md")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1
}

@test "linked feature hook denies protected Write and Edit in main worktree" {
  setup_linked_hook_worktrees
  local tool payload
  for tool in Write Edit; do
    payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":sys.argv[1],"cwd":sys.argv[2],"tool_input":{"file_path":sys.argv[3]}}))' "$tool" "$LINKED_FEATURE" "$TEST_PROJECT/CLAUDE.md")"
    run_linked_pretool "$payload"
    [ "$status" -eq 2 ]
    [[ "$output" == *"governance file"* ]] || return 1
  done

  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Write","cwd":sys.argv[1],"tool_input":{"file_path":sys.argv[2],"content":"unsafe"}}))' "$LINKED_FEATURE" "$TEST_PROJECT/.rig/rules/protected-paths.txt")"
  run_linked_pretool "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1

  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Edit","cwd":sys.argv[1],"tool_input":{"file_path":"CLAUDE.md","old_string":"old","new_string":"unsafe"}}))' "$TEST_PROJECT")"
  run_linked_pretool "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"$TEST_PROJECT/CLAUDE.md"* ]] || return 1

  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Write","cwd":sys.argv[1],"tool_input":{"file_path":sys.argv[2],"content":"safe"}}))' "$LINKED_FEATURE" "$TEST_PROJECT/src/ordinary.txt")"
  run_linked_pretool "$payload"
  [ "$status" -eq 0 ]
}

@test "linked hook enforces both worktree policies and fails closed on a missing target policy" {
  setup_linked_hook_worktrees
  printf '[REPO]/sensitive.txt\n' >> "$TEST_PROJECT/.rig/rules/protected-paths.txt"
  printf '[REPO]/source-only.txt\n' >> "$LINKED_FEATURE/.rig/rules/protected-paths.txt"
  local path payload

  for path in "$TEST_PROJECT/sensitive.txt" "$TEST_PROJECT/source-only.txt"; do
    payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Write","cwd":sys.argv[1],"tool_input":{"file_path":sys.argv[2],"content":"unsafe"}}))' "$LINKED_FEATURE" "$path")"
    run_linked_pretool "$payload"
    [ "$status" -eq 2 ]
    [[ "$output" == *"governance file"* ]] || return 1
  done

  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Write","cwd":sys.argv[1],"tool_input":{"file_path":sys.argv[2],"content":"safe"}}))' "$LINKED_FEATURE" "$TEST_PROJECT/ordinary.txt")"
  run_linked_pretool "$payload"
  [ "$status" -eq 0 ]

  rm "$TEST_PROJECT/.rig/rules/protected-paths.txt"
  run_linked_pretool "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"missing or unreadable"* ]] || return 1
}

@test "linked hooks resolve a shared external Rig policy against both worktree roots" {
  setup_linked_hook_worktrees
  local shared_rig="$TEST_ROOT/shared-rig" payload
  mkdir -p "$shared_rig/rules"
  cp "$TEST_PROJECT/.rig/rules/protected-paths.txt" "$shared_rig/rules/protected-paths.txt"
  printf '[REPO]/sensitive.txt\n' >> "$shared_rig/rules/protected-paths.txt"
  printf '%s\n' "$shared_rig" > "$TEST_PROJECT/.rigpath"
  printf '%s\n' "$shared_rig" > "$LINKED_FEATURE/.rigpath"

  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Write","cwd":sys.argv[1],"tool_input":{"file_path":sys.argv[2],"content":"unsafe"}}))' "$LINKED_FEATURE" "$TEST_PROJECT/sensitive.txt")"
  run_linked_pretool "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1

  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Write","cwd":sys.argv[1],"tool_input":{"file_path":sys.argv[2],"content":"safe"}}))' "$LINKED_FEATURE" "$TEST_PROJECT/ordinary.txt")"
  run_linked_pretool "$payload"
  [ "$status" -eq 0 ]
}

@test "Claude and Codex Bash hooks catch escaped g\\it and leave approval for Git" {
  touch "$(approval_path "$TEST_PROJECT")"
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"g\\it commit -m example"}}'
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  run_codex_adapter "$payload"
  [ "$status" -eq 2 ]
  [ -f "$(approval_path "$TEST_PROJECT")" ]
  install_runtime_git_hook
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"RIG_COMMIT_POLICY=guarded g\\it commit -m example"}}'
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  run_codex_adapter "$payload"
  [ "$status" -eq 0 ]
  [ -f "$(approval_path "$TEST_PROJECT")" ]
}

@test "Codex adapter allows documented installer and doctor-fix paths" {
  local valid="$TEST_ROOT/valid-installer" command payload
  mkdir -p "$valid/templates/project" "$valid/installer"
  printf '#!/usr/bin/env bash\n# The Rig installer\ntee CLAUDE.md\n' > "$valid/install.sh"
  printf '1.41.0\n' > "$valid/VERSION"
  for command in \
    "bin/rig doctor fix --check worktree_bootstrap --json" \
    "bin/rig doctor fix --check codex_skill_parity --confirm --json" \
    "bash '$valid/install.sh' --project-only --strategy agent-plan"; do
    payload="$(bash_payload "$TEST_PROJECT" "$command")"
    run_codex_adapter "$payload"
    [ "$status" -eq 0 ] || { echo "Unexpectedly blocked: $command ($output)" >&3; return 1; }
  done
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"bin/rig doctor fix --check claude_commands --confirm --json"}}'
  run_codex_adapter "$payload"
  [ "$status" -eq 2 ]
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"bash /tmp/evil/install.sh"}}'
  run_codex_adapter "$payload"
  [ "$status" -eq 2 ]
}

@test "batched sentinel creation stays blocked with separate-call guidance" {
  local payload
  install_runtime_git_hook
  payload="$(bash_payload "$TEST_PROJECT" "touch \$(git -C '$TEST_PROJECT' rev-parse --git-path rig-commit-ok) && RIG_COMMIT_POLICY=guarded git commit --allow-empty -m 'fix: batched [#593]'")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"create sentinel in a separate shell call"* ]] || { echo "$output" >&3; return 1; }
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]

  payload="$(bash_payload "$TEST_PROJECT" "RIG_COMMIT_POLICY=guarded git commit --allow-empty -m 'fix: missing [#593]'")"
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *"create sentinel in a separate shell call"* ]] || { echo "$output" >&3; return 1; }
}

@test "Codex adapter blocks plain unmarked Bash commit" {
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git commit -m example"}}'
  run_codex_adapter "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *'Commit blocked by The Rig'* ]] || return 1
}

@test "PreToolUse rejects a compound call with a second visible commit" {
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"RIG_COMMIT_POLICY=guarded git commit -m first; git commit -m second"}}'
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 2 ]
  run_codex_adapter "$payload"
  [ "$status" -eq 2 ]
}

@test "PreToolUse allows a guarded -F commit after creating its message file" {
  install_runtime_git_hook
  touch "$(approval_path "$TEST_PROJECT")"
  payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"printf \"docs: approved\\n\" > message.txt; RIG_COMMIT_POLICY=guarded git commit -F message.txt"}}'
  run_claude_pretool_from_settings "$payload"
  [ "$status" -eq 0 ]
  run_codex_adapter "$payload"
  [ "$status" -eq 0 ]
}

@test "native PostToolUse does not duplicate Git post-commit progress" {
  printf '# Progress\n\n---\n' > "$TEST_PROJECT/.rig/memory/PROGRESS.md"
  payload='{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":{"stdout":"[fix/example abcdef0] fix: example"}}'
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$payload"
  [ "$status" -eq 0 ]
  if grep -q 'Auto-logged' "$TEST_PROJECT/.rig/memory/PROGRESS.md"; then return 1; fi
}

@test "Claude Edit and Codex apply_patch produce the same protected-file outcome" {
  protected="$TEST_PROJECT/CLAUDE.md"
  claude_payload="$(python3 -c 'import json,sys; print(json.dumps({"file_path":sys.argv[1]}))' "$protected")"
  patch='*** Begin Patch
*** Update File: CLAUDE.md
@@
-old
+new
*** End Patch'
  codex_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"apply_patch","tool_input":{"command":sys.argv[1]}}))' "$patch")"

  run_claude_pretool Edit "$claude_payload"
  claude_status="$status"
  run_codex_adapter "$codex_payload"
  codex_status="$status"

  [ "$claude_status" -ne 0 ]
  [ "$codex_status" -ne 0 ]
}

@test "Codex apply_patch checks project blocked paths and target worktree policy" {
  local claude_payload codex_payload patch
  claude_payload="$(python3 -c 'import json,sys; print(json.dumps({"file_path":sys.argv[1]}))' "$TEST_PROJECT/.env.production")"
  patch=$'*** Begin Patch\n*** Add File: .env.production\n+unsafe\n*** End Patch'
  codex_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"apply_patch","tool_input":{"command":sys.argv[1]}}))' "$patch")"
  run_claude_pretool Write "$claude_payload"
  [ "$status" -eq 2 ]
  run_codex_adapter "$codex_payload"
  [ "$status" -eq 2 ]

  patch=$'*** Begin Patch\n*** Add File: ordinary.txt\nsafe\n*** Add File: .env.production\nunsafe\n*** End Patch'
  codex_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"apply_patch","tool_input":{"command":sys.argv[1]}}))' "$patch")"
  run_codex_adapter "$codex_payload"
  [ "$status" -eq 2 ]

  setup_linked_hook_worktrees
  printf '[REPO]/sensitive.txt\n' >> "$LINKED_FEATURE/.rig/rules/protected-paths.txt"
  patch="$(printf '*** Begin Patch\n*** Add File: %s\nunsafe\n*** End Patch\n' "$LINKED_FEATURE/sensitive.txt")"
  codex_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"apply_patch","tool_input":{"command":sys.argv[1]}}))' "$patch")"
  run_codex_adapter "$codex_payload"
  [ "$status" -eq 2 ]

  patch=$'*** Begin Patch\n*** Add File: ordinary.txt\nsafe\n*** End Patch'
  codex_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"apply_patch","tool_input":{"command":sys.argv[1]}}))' "$patch")"
  run_codex_adapter "$codex_payload"
  [ "$status" -eq 0 ]
}

@test "Codex apply_patch resolves relative targets against event cwd" {
  mkdir -p "$TEST_PROJECT/nested"
  patch=$'*** Begin Patch\n*** Update File: ../CLAUDE.md\n@@\n-old\n+unsafe\n*** End Patch'
  codex_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"apply_patch","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$TEST_PROJECT/nested" "$patch")"
  run_codex_adapter "$codex_payload"
  [ "$status" -eq 2 ]
}

@test "Claude and Codex SessionStart payloads emit equivalent context" {
  direct_out="$TEST_ROOT/direct.json"
  codex_out="$TEST_ROOT/codex.json"
  (
    cd "$TEST_PROJECT"
    printf '%s' '{"source":"startup"}' | \
      RIG_SESSION_PID="$DIRECT_SESSION_PID" RIG_SESSION_ANCHOR=parity \
      bash .claude/hooks/session-start.sh > "$direct_out"
  )
  (
    cd "$TEST_PROJECT"
    printf '%s' '{"hookEventName":"SessionStart","source":"startup"}' | \
      RIG_SESSION_PID="$CODEX_SESSION_PID" RIG_SESSION_ANCHOR=parity \
      bash .codex/hooks/rig-adapter.sh > "$codex_out"
  )

  run python3 - "$direct_out" "$codex_out" <<'PY'
import json, pathlib, sys
direct = json.loads(pathlib.Path(sys.argv[1]).read_text())
codex = json.loads(pathlib.Path(sys.argv[2]).read_text())
assert direct == codex
assert direct["hookSpecificOutput"]["hookEventName"] == "SessionStart"
PY
  [ "$status" -eq 0 ]
}

@test "Codex SessionStart binds CODEX_THREAD_ID as native session identity" {
  run env CODEX_THREAD_ID=codex-thread-123 bash -c 'cd "$1" && printf "%s" "$2" | bash .codex/hooks/rig-adapter.sh' \
    _ "$TEST_PROJECT" '{"hookEventName":"SessionStart","source":"startup"}'
  [ "$status" -eq 0 ]
  run "$TEST_PROJECT/bin/rig" session resolve --agent codex --native-session-id codex-thread-123 --json
  [ "$status" -eq 0 ]
  [[ "$output" == *'"agent": "codex"'* && "$output" == *'"reason": "native_id"'* ]] || return 1
}

# Encode an apply_patch PreToolUse payload: codex_patch_payload CWD PATCH
codex_patch_payload() {
  python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"apply_patch","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2"
}

# Encode a Claude Write PreToolUse payload: claude_write_payload CWD PATH
claude_write_payload() {
  python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Write","cwd":sys.argv[1],"tool_input":{"file_path":sys.argv[2],"content":"x"}}))' "$1" "$2"
}

@test "Codex apply_patch and Claude Write agree on target-only policy for symlinked and relative targets" {
  setup_linked_hook_worktrees
  printf '[REPO]/sensitive.txt\n' >> "$LINKED_FEATURE/.rig/rules/protected-paths.txt"
  ln -s "$LINKED_FEATURE/sensitive.txt" "$TEST_PROJECT/alias.txt"

  run_codex_adapter "$(codex_patch_payload "$TEST_PROJECT" $'*** Begin Patch\n*** Update File: alias.txt\n@@\n-a\n+b\n*** End Patch')"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1
  run_claude_pretool_from_settings "$(claude_write_payload "$TEST_PROJECT" "$TEST_PROJECT/alias.txt")"
  [ "$status" -eq 2 ]

  run_codex_adapter "$(codex_patch_payload "$LINKED_FEATURE" $'*** Begin Patch\n*** Add File: sensitive.txt\n+x\n*** End Patch')"
  [ "$status" -eq 2 ]
  run_claude_pretool_from_settings "$(claude_write_payload "$LINKED_FEATURE" sensitive.txt)"
  [ "$status" -eq 2 ]
}

@test "Codex apply_patch denies a mixed patch when only the other worktree's target is protected" {
  setup_linked_hook_worktrees
  printf '[REPO]/sensitive.txt\n' >> "$LINKED_FEATURE/.rig/rules/protected-paths.txt"
  patch="$(printf '*** Begin Patch\n*** Add File: ordinary.txt\n+safe\n*** Add File: %s\n+unsafe\n*** End Patch\n' "$LINKED_FEATURE/sensitive.txt")"
  run_codex_adapter "$(codex_patch_payload "$TEST_PROJECT" "$patch")"
  [ "$status" -eq 2 ]

  patch="$(printf '*** Begin Patch\n*** Add File: ordinary.txt\n+safe\n*** Add File: %s\n+safe\n*** End Patch\n' "$LINKED_FEATURE/also-ordinary.txt")"
  run_codex_adapter "$(codex_patch_payload "$TEST_PROJECT" "$patch")"
  [ "$status" -eq 0 ]
}

@test "Codex apply_patch fails closed like Claude Write on malformed missing or unreadable target policy" {
  setup_linked_hook_worktrees
  local target="$LINKED_FEATURE/ordinary.txt" policy="$LINKED_FEATURE/.rig/rules/protected-paths.txt" patch
  patch="$(printf '*** Begin Patch\n*** Add File: %s\n+x\n*** End Patch\n' "$target")"

  printf 'not-a-rooted-path\n' >> "$policy"
  run_codex_adapter "$(codex_patch_payload "$TEST_PROJECT" "$patch")"
  [ "$status" -eq 2 ]
  [[ "$output" == *"policy is malformed"* ]] || return 1
  run_claude_pretool_from_settings "$(claude_write_payload "$TEST_PROJECT" "$target")"
  [ "$status" -eq 2 ]
  [[ "$output" == *"policy is malformed"* ]] || return 1

  cp "$TEST_PROJECT/.rig/rules/protected-paths.txt" "$policy"
  chmod 000 "$policy"
  # A root runner can still read a mode-000 file, so only assert the
  # unreadable case where the permission change actually takes effect.
  if [ ! -r "$policy" ]; then
    run_codex_adapter "$(codex_patch_payload "$TEST_PROJECT" "$patch")"
    [ "$status" -eq 2 ]
    [[ "$output" == *"missing or unreadable"* ]] || return 1
  fi
  chmod 644 "$policy"

  rm "$policy"
  run_codex_adapter "$(codex_patch_payload "$TEST_PROJECT" "$patch")"
  [ "$status" -eq 2 ]
  [[ "$output" == *"missing or unreadable"* ]] || return 1
  run_claude_pretool_from_settings "$(claude_write_payload "$TEST_PROJECT" "$target")"
  [ "$status" -eq 2 ]
}

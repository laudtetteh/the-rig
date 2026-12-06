#!/usr/bin/env bats
#
# tests/test_security_gates_973.bats — focused coverage for #973.
#
# Four guards are exercised with a deny case, an allow control, and (for the
# two that carry an override) the logged override path:
#
#   1. PreToolUse protected agent-config paths
#   2. PreToolUse destructive-command classifier + production refusal
#   3. PreToolUse credential-shaped agent output
#   4. Commit gate protected paths, agent-artifact secrets, dependency provenance
#
# The pre-tool hook is on the per-tool-call hot path; this file asserts
# behaviour, not spawn counts. tests/test_pre_tool_hot_path.bats owns the cost
# contract, and tests/measure-pretool-hook.py is the measurement harness.
#
# Run with: bats tests/test_security_gates_973.bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$PROJECT/.claude/hooks" "$PROJECT/bin" "$PROJECT/.rig/memory" \
    "$PROJECT/.rig/rules" "$PROJECT/.husky" "$PROJECT/docs"
  # Compare like with like: the hook resolves paths physically, and on macOS
  # the bats temp directory is reached through a symlink.
  PROJECT="$(cd "$PROJECT" && pwd -P)"
  RIG_DIR="$PROJECT/.rig"
  export RIG_SESSION_LOG="$BATS_TEST_TMPDIR/session.log"
  git -C "$PROJECT" init -q
  git -C "$PROJECT" config user.email test@example.com
  git -C "$PROJECT" config user.name "Test User"
  git -C "$PROJECT" commit --allow-empty -qm initial

  cp "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" \
    "$PROJECT/.claude/hooks/pre-tool.sh"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$PROJECT/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/.rig/rules/protected-paths.txt" \
    "$RIG_DIR/rules/protected-paths.txt"
  cp "$REPO_ROOT/templates/project/.rig/contextual-tips.sh" \
    "$RIG_DIR/contextual-tips.sh"
  printf 'base-branch: main\nhousekeeping: direct-push\nissue-tracking: none\n' \
    > "$PROJECT/CLAUDE.md"
  # 36+ characters after the prefix; gitleaks' default stopword list contains
  # the alphabet sequence, so fixtures must look like real random tokens.
  # Split across adjacent shell strings so this committed test file does not
  # itself contain a contiguous credential-shaped literal for gitleaks.
  SECRET_TOKEN="ghp_""Zx9Qw8Er7Ty6Ui5Op4As3Df2Gh1Jk0LmNp3Qr"

  cp "$REPO_ROOT/templates/project/.husky/pre-commit" "$PROJECT/.husky/pre-commit"
  chmod +x "$PROJECT/.husky/pre-commit"
  printf '[extend]\nuseDefault = true\n' > "$PROJECT/.gitleaks.toml"
  # Keep the commit-gate tests independent of a host gitleaks install. The
  # real config is exercised separately when gitleaks is present.
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\nexit 0\n' > "$BATS_TEST_TMPDIR/bin/gitleaks"
  chmod +x "$BATS_TEST_TMPDIR/bin/gitleaks"
}

teardown() {
  rm -rf "$BATS_TEST_TMPDIR"
}

# ── Payload helpers ──────────────────────────────────────────────────────────

write_payload() {
  python3 -c '
import json, sys
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Write",
                  "tool_input": {"file_path": sys.argv[1], "content": "x"},
                  "cwd": sys.argv[2]}))
' "$1" "$PROJECT"
}

bash_payload() {
  python3 -c '
import json, sys
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Bash",
                  "tool_input": {"command": sys.argv[1]}, "cwd": sys.argv[2]}))
' "$1" "$PROJECT"
}

run_write() {
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' \
    _ "$PROJECT" "$(write_payload "$1")"
}

run_command() {
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' \
    _ "$PROJECT" "$(bash_payload "$1")"
}

run_command_env() {
  run env "$1" bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' \
    _ "$PROJECT" "$(bash_payload "$2")"
}

run_pre_commit() {
  run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" sh -c 'cd "$1" && .husky/pre-commit' \
    _ "$PROJECT"
}

run_pre_commit_env() {
  run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" "$1" \
    sh -c 'cd "$1" && .husky/pre-commit' _ "$PROJECT"
}

token_for() {
  python3 -c 'import hashlib, sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:12])' "$1"
}

stage() {
  git -C "$PROJECT" add -f "$@"
}

unstage() {
  git -C "$PROJECT" reset -q
}

# ── 1. Protected agent-config paths (PreToolUse) ─────────────────────────────

@test "pre-tool denies writes to every protected agent-config path" {
  local rel
  for rel in \
    .claude/settings.json \
    .claude/settings.local.json \
    .mcp.json \
    AGENTS.md \
    GEMINI.md \
    .github/workflows/ci.yml \
    .gitleaks.toml \
    .codex/hooks.json \
    .codex/config.toml \
    .husky/pre-commit \
    CLAUDE.md; do
    run_write "$PROJECT/$rel"
    [ "$status" -eq 2 ] || {
      echo "expected deny for $rel, got $status: $output"
      return 1
    }
    [[ "$output" == *"governance file"* ]] || return 1
  done
}

@test "pre-tool allows ordinary project writes" {
  local rel
  for rel in docs/notes.md src/app.js README.md package.json; do
    run_write "$PROJECT/$rel"
    [ "$status" -eq 0 ] || {
      echo "expected allow for $rel, got $status: $output"
      return 1
    }
  done
}

@test "pre-tool keeps the protected list even with a removed policy file" {
  rm "$RIG_DIR/rules/protected-paths.txt"
  run_write "$PROJECT/.claude/settings.json"
  # The policy file is required; a missing one fails closed before matching.
  [ "$status" -eq 2 ]
  [[ "$output" == *"protected-path policy is missing"* ]] || return 1
}

# ── 2. Destructive-command classifier (PreToolUse) ───────────────────────────

@test "pre-tool denies an unconfirmed destructive command and prints the token" {
  run_command "terraform destroy -auto-approve"
  [ "$status" -eq 2 ]
  [[ "$output" == *"destructive command (terraform destroy)"* ]] || return 1
  [[ "$output" == *"RIG_DESTRUCTIVE_CONFIRM="* ]] || return 1
}

@test "pre-tool allows the same command with the typed token and logs the override" {
  local command="terraform destroy -auto-approve" token
  token="$(token_for "$command")"
  run_command "RIG_DESTRUCTIVE_CONFIRM=$token $command"
  [ "$status" -eq 0 ] || {
    echo "expected allow, got $status: $output"
    return 1
  }
  run grep -F "destructive:terraform destroy" "$RIG_DIR/memory/security-overrides.log"
  [ "$status" -eq 0 ]
}

@test "pre-tool allows quoted destructive text that no executor runs" {
  run_command "echo 'terraform destroy'"
  [ "$status" -eq 0 ]
  run_command "grep -r 'rm -rf' docs"
  [ "$status" -eq 0 ]
}

@test "pre-tool classifies SQL, recursive delete, and cloud deletes" {
  local command
  for command in \
    "psql -c 'DROP TABLE users'" \
    "mysql -e 'TRUNCATE TABLE sessions'" \
    "rm -rf ." \
    "rm -f -r .git" \
    "rm -rf /" \
    "bash -c 'rm -rf .'" \
    "aws ec2 terminate-instances --instance-ids i-0123" \
    "kubectl delete pod api-0"; do
    run_command "$command"
    [ "$status" -eq 2 ] || {
      echo "expected deny for: $command (got $status: $output)"
      return 1
    }
  done
}

@test "pre-tool allows rm -rf on an ordinary build directory" {
  run_command "rm -rf build"
  [ "$status" -eq 0 ] || {
    echo "expected allow for build cleanup, got $status: $output"
    return 1
  }
  run_command "rm -rf node_modules dist"
  [ "$status" -eq 0 ]
}

@test "pre-tool refuses a confirmed destructive command under production credentials" {
  local command="terraform destroy -auto-approve" token
  token="$(token_for "$command")"
  run_command_env "AWS_PROFILE=prod-admin" "RIG_DESTRUCTIVE_CONFIRM=$token $command"
  [ "$status" -eq 2 ]
  [[ "$output" == *"production-scoped credentials are detectable"* ]] || return 1
  [ ! -f "$RIG_DIR/memory/security-overrides.log" ] || return 1
}

# ── 3. Credential-shaped agent output (PreToolUse) ───────────────────────────

@test "pre-tool denies a credential-shaped comment body" {
  run_command "gh pr comment 1 --body \"$SECRET_TOKEN\""
  [ "$status" -eq 2 ]
  [[ "$output" == *"credential-shaped string"* ]] || return 1
}

@test "pre-tool allows an ordinary comment body" {
  run_command 'gh pr comment 1 --body "LGTM, tests pass"'
  [ "$status" -eq 0 ]
}

@test "pre-tool does not scan non-posting commands for credentials" {
  run_command "grep -r \"$SECRET_TOKEN\" docs"
  [ "$status" -eq 0 ]
}

# ── 4. Commit gate: protected paths ──────────────────────────────────────────

@test "commit gate denies a staged protected path" {
  mkdir -p "$PROJECT/.claude"
  printf '{}\n' > "$PROJECT/.claude/settings.json"
  stage .claude/settings.json
  run_pre_commit
  [ "$status" -eq 1 ]
  [[ "$output" == *"Protected-path check blocked this commit"* ]] || return 1
  unstage
}

@test "commit gate allows an ordinary staged path" {
  printf 'export const value = 1;\n' > "$PROJECT/docs/app.js"
  stage docs/app.js
  run_pre_commit
  [ "$status" -eq 0 ] || {
    echo "expected allow, got $status: $output"
    return 1
  }
  unstage
}

@test "commit gate override is explicit and logged" {
  mkdir -p "$PROJECT/.claude"
  printf '{}\n' > "$PROJECT/.claude/settings.json"
  stage .claude/settings.json
  run_pre_commit_env "RIG_PROTECTED_PATH_OVERRIDE=1"
  [ "$status" -eq 0 ] || {
    echo "expected override allow, got $status: $output"
    return 1
  }
  run grep -F "protected-paths" "$RIG_DIR/memory/security-overrides.log"
  [ "$status" -eq 0 ]
  unstage
}

@test "commit gate refuses staged installer backup directories (#980)" {
  mkdir -p "$PROJECT/.rig-backup" "$PROJECT/.rig/.rig-backup/rules"
  printf 'pre-upgrade customization\n' > "$PROJECT/.rig-backup/customized.txt"
  printf 'pre-upgrade rules\n' > "$PROJECT/.rig/.rig-backup/rules/security.md"
  stage .rig-backup/customized.txt .rig/.rig-backup/rules/security.md
  run_pre_commit
  [ "$status" -eq 1 ]
  [[ "$output" == *"Upgrade-backup check blocked this commit"* ]] || return 1
  [[ "$output" == *".rig-backup/customized.txt"* ]] || return 1
  [[ "$output" == *".rig/.rig-backup/rules/security.md"* ]] || return 1
  unstage
}

@test "commit gate backup refusal cannot be bypassed by the protected-path override" {
  mkdir -p "$PROJECT/.rig-backup"
  printf 'pre-upgrade customization\n' > "$PROJECT/.rig-backup/customized.txt"
  stage .rig-backup/customized.txt
  run_pre_commit_env "RIG_PROTECTED_PATH_OVERRIDE=1"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Upgrade-backup check blocked this commit"* ]] || return 1
  unstage
}

@test "commit gate allows an ordinary file whose name starts like a backup" {
  printf 'notes\n' > "$PROJECT/.rig-backup-notes.md"
  stage .rig-backup-notes.md
  run_pre_commit
  [ "$status" -eq 0 ] || {
    echo "expected allow, got $status: $output"
    return 1
  }
  unstage
}

@test "commit gate still protects a path when the policy file is deleted" {
  rm "$RIG_DIR/rules/protected-paths.txt"
  mkdir -p "$PROJECT/.claude"
  printf '{}\n' > "$PROJECT/.claude/settings.json"
  stage .claude/settings.json
  run_pre_commit
  [ "$status" -eq 1 ]
  [[ "$output" == *".claude/settings.json"* ]] || return 1
  unstage
}

# ── 4. Commit gate: agent-artifact secrets ───────────────────────────────────

@test "commit gate denies a credential in an untracked agent config artifact" {
  mkdir -p "$PROJECT/.claude"
  printf '{"apiKey":"%s"}\n' "$SECRET_TOKEN" \
    > "$PROJECT/.claude/settings.local.json"
  printf 'safe\n' > "$PROJECT/docs/safe.txt"
  stage docs/safe.txt
  run_pre_commit
  [ "$status" -eq 1 ]
  [[ "$output" == *"Agent-artifact secret scan blocked"* ]] || return 1
  [[ "$output" == *"settings.local.json:1"* ]] || return 1
  unstage
}

@test "commit gate allows a placeholder in an agent config artifact" {
  mkdir -p "$PROJECT/.claude"
  printf '{"apiKey":"ghp_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}\n' \
    > "$PROJECT/.claude/settings.local.json"
  printf 'safe\n' > "$PROJECT/docs/safe.txt"
  stage docs/safe.txt
  run_pre_commit
  [ "$status" -eq 0 ] || {
    echo "expected allow, got $status: $output"
    return 1
  }
  unstage
}

# ── 4. Commit gate: dependency provenance ────────────────────────────────────

@test "commit gate denies a new package absent from the lockfile" {
  printf '{"dependencies":{"left-pad":"^1.3.0"}}\n' > "$PROJECT/package.json"
  printf '{"lockfileVersion":3,"packages":{}}\n' > "$PROJECT/package-lock.json"
  stage package.json package-lock.json
  run_pre_commit
  [ "$status" -eq 1 ]
  [[ "$output" == *"Dependency provenance blocked"* ]] || return 1
  [[ "$output" == *"left-pad"* ]] || return 1
  unstage
}

@test "commit gate allows a new package that resolves in the lockfile" {
  printf '{"dependencies":{"left-pad":"^1.3.0"}}\n' > "$PROJECT/package.json"
  printf '{"lockfileVersion":3,"packages":{"node_modules/left-pad":{"version":"1.3.0"}}}\n' \
    > "$PROJECT/package-lock.json"
  stage package.json package-lock.json
  run_pre_commit
  [ "$status" -eq 0 ] || {
    echo "expected allow, got $status: $output"
    return 1
  }
  unstage
}

@test "commit gate dependency override is explicit and logged" {
  printf '{"dependencies":{"left-pad":"^1.3.0"}}\n' > "$PROJECT/package.json"
  printf '{"lockfileVersion":3,"packages":{}}\n' > "$PROJECT/package-lock.json"
  stage package.json package-lock.json
  run_pre_commit_env "RIG_DEPENDENCY_OVERRIDE=1"
  [ "$status" -eq 0 ] || {
    echo "expected override allow, got $status: $output"
    return 1
  }
  run grep -F "dependencies" "$RIG_DIR/memory/security-overrides.log"
  [ "$status" -eq 0 ]
  unstage
}

@test "commit gate denies an unpinned or non-registry spec" {
  printf '{"dependencies":{"left-pad":"latest"}}\n' > "$PROJECT/package.json"
  printf '{"lockfileVersion":3,"packages":{"node_modules/left-pad":{"version":"1.3.0"}}}\n' \
    > "$PROJECT/package-lock.json"
  stage package.json package-lock.json
  run_pre_commit
  [ "$status" -eq 1 ]
  [[ "$output" == *"unpinned or non-registry spec"* ]] || return 1
  unstage
}

@test "commit gate warns instead of blocking when no lockfile exists" {
  printf 'requests==2.31.0\n' > "$PROJECT/requirements.txt"
  stage requirements.txt
  run_pre_commit
  [ "$status" -eq 0 ]
  [[ "$output" == *"no Python lockfile is present"* ]] || return 1
  unstage
}

@test "commit gate checks Python requirements against a lockfile" {
  printf 'requests==2.31.0\n' > "$PROJECT/requirements.txt"
  printf 'other==1.0.0\n' > "$PROJECT/requirements.lock"
  stage requirements.txt requirements.lock
  run_pre_commit
  [ "$status" -eq 1 ]
  [[ "$output" == *"requests (not present in requirements.lock)"* ]] || return 1
  unstage
}

# ── gitleaks config: agent-config rules ──────────────────────────────────────

@test "gitleaks config flags an MCP bearer token and allows a safe config" {
  command -v gitleaks >/dev/null || skip "gitleaks is not installed"
  local work="$BATS_TEST_TMPDIR/gitleaks"
  mkdir -p "$work"
  git -C "$work" init -q
  cp "$REPO_ROOT/templates/project/.gitleaks.toml" "$work/.gitleaks.toml"
  # No credential prefix: the default rules would report it under their own
  # id, and this test is about the Rig rule firing at all. Split so the
  # committed test file has no contiguous generic-key-shaped literal.
  local mcp_token="Zx9Qw8""Er7Ty6Ui5Op4As3Df2Gh1Jk0LmNp3Qr"
  printf '{"mcpServers":{"x":{"headers":{"Authorization":"Bearer %s"}}}}\n' \
    "$mcp_token" > "$work/.mcp.json"
  git -C "$work" add -f .mcp.json .gitleaks.toml

  run bash -c 'cd "$1" && gitleaks protect --staged --config .gitleaks.toml --no-banner -v' \
    _ "$work"
  [ "$status" -ne 0 ]
  [[ "$output" == *"rig-mcp-bearer-token"* ]] || {
    echo "gitleaks output was: $output"
    return 1
  }

  git -C "$work" reset -q
  printf '{"mcpServers":{"x":{"command":"npx","args":["-y","server"]}}}\n' \
    > "$work/.mcp.json"
  git -C "$work" add -f .mcp.json
  run bash -c 'cd "$1" && gitleaks protect --staged --config .gitleaks.toml --no-banner -v' \
    _ "$work"
  [ "$status" -eq 0 ]
}

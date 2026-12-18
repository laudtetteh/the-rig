#!/usr/bin/env bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEST_ROOT="$(mktemp -d)"
  TEST_PROJECT="$TEST_ROOT/project"
  TEST_HOME="$TEST_ROOT/home"
  STUB_BIN="$TEST_ROOT/bin"
  mkdir -p "$TEST_PROJECT" "$TEST_HOME" "$STUB_BIN"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"

  # The selected agent CLI is required by preflight; stub it so these tests
  # exercise jq/gh classification rather than the host's agent installs.
  printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/claude"
  # Keep the "declared set" case independent of the host: missing cases force
  # the tool absent through _RIG_TEST_MISSING_COMMANDS instead.
  printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/gh"
  printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/jq"
  chmod +x "$STUB_BIN/claude" "$STUB_BIN/gh" "$STUB_BIN/jq"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

preflight_json() {
  env HOME="$TEST_HOME" PATH="$STUB_BIN:$PATH" _RIG_TEST_MISSING_COMMANDS="$1" \
    bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --strategy merge --preflight --json
}

assert_dependency() {
  local dependency="$1" expression="$2"
  printf '%s' "$output" | python3 -c "
import json, sys
d = json.load(sys.stdin)
dep = next(x for x in d['dependencies'] if x['id'] == sys.argv[1])
$expression
" "$dependency"
}

@test "preflight declares jq optional and names the workflows that need it (#907)" {
  printf 'issue-tracking: none\n' > "$TEST_PROJECT/CLAUDE.md"
  run preflight_json jq
  [ "$status" -eq 0 ]

  assert_dependency jq "assert dep['status'] == 'missing', dep
assert dep['classification'] == 'optional', dep
assert 'rig-explore' in dep['required_for'], dep
assert 'rig-review-pr-comments' in dep['required_for'], dep"
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert "jq-command-workflows" in d["degraded_features"], d["degraded_features"]
'
}

@test "preflight reports gh as a degraded GitHub workflow feature, never an install blocker (#907)" {
  printf 'issue-tracking: github\n' > "$TEST_PROJECT/CLAUDE.md"
  run preflight_json gh
  [ "$status" -eq 0 ]

  assert_dependency gh "assert dep['status'] == 'missing', dep
assert dep['classification'] == 'optional', dep
assert 'github-issue-tracking' in dep['required_for'], dep
assert 'rig-ship' in dep['required_for'], dep
assert 'rig-task' in dep['required_for'], dep"
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert "github-workflows" in d["degraded_features"], d["degraded_features"]
assert not any(e["code"] == "missing-gh" for e in d["errors"]), d["errors"]
'
}

@test "preflight treats gh as optional for a non-GitHub tracker (#907)" {
  printf 'issue-tracking: none\n' > "$TEST_PROJECT/CLAUDE.md"
  run preflight_json gh
  [ "$status" -eq 0 ]

  assert_dependency gh "assert dep['status'] == 'missing', dep
assert dep['classification'] == 'optional', dep"
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert not any(e["code"] == "missing-gh" for e in d["errors"]), d["errors"]
'
}

@test "README and preflight declare the same jq and gh surfaces (#907)" {
  printf 'issue-tracking: github\n' > "$TEST_PROJECT/CLAUDE.md"
  run preflight_json ''
  [ "$status" -eq 0 ]

  assert_dependency jq "assert set(dep['required_for']) == {'rig-explore', 'rig-review-pr-comments'}, dep"
  assert_dependency gh "assert dep['classification'] == 'optional', dep
assert 'github-issue-tracking' in dep['required_for'], dep"

  jq_row="$(grep -E '^\| \[jq\]' "$REPO_ROOT/README.md")"
  gh_row="$(grep -E '^\| \[GitHub CLI\]' "$REPO_ROOT/README.md")"
  [[ "$jq_row" == *"/rig-explore"* && "$jq_row" == *"/rig-review-pr-comments"* ]] || return 1
  [[ "$jq_row" == *"optional"* ]] || return 1
  [[ "$gh_row" == *"Required for GitHub-tracked workflows"* ]] || return 1
  [[ "$gh_row" == *"degraded \`github-workflows\` feature"* ]] || return 1
  [[ "$gh_row" == *"/rig-ship"* && "$gh_row" == *"/rig-task"* && "$gh_row" == *"/rig-review-pr-comments"* ]] || return 1
}

@test "the jq consumers guard the tool before the first jq call (#907)" {
  for command in rig-explore rig-review-pr-comments; do
    file="$REPO_ROOT/templates/project/.claude/commands/$command.md"
    guard_line="$(grep -n 'command -v jq' "$file" | head -1 | cut -d: -f1)"
    first_jq_line="$(grep -n 'jq ' "$file" | grep -v 'command -v jq' | grep -v 'needs jq' | head -1 | cut -d: -f1)"
    [ -n "$guard_line" ] && [ -n "$first_jq_line" ] || return 1
    [ "$guard_line" -lt "$first_jq_line" ] || return 1
  done
}

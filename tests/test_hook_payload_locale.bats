#!/usr/bin/env bats
# Payload decoding must not depend on the caller's locale (#839).
#
# #813 fixed session-start.sh and `bin/rig doctor`. Four hooks kept reading
# their payload with the process locale: subagent-start.sh, post-compact.sh,
# prompt-submit.sh and pre-tool.sh. Under LC_ALL=C with PYTHONUTF8=0 and
# PYTHONCOERCECLOCALE=0, Python's stdio falls back to ASCII, so valid non-ASCII
# payloads became surrogates or raised, and anything written back out was
# encoded with the same wrong locale. pre-tool.sh is a security gate: its
# refusal of undecodable input must not soften into an allow.
#
# Each test runs the same payload twice: once in Python's UTF-8 mode (the
# behaviour a UTF-8 locale produces) and once with UTF-8 mode forced off.

setup() {
  REPO="$BATS_TEST_TMPDIR/project"
  RIG_DIR="$REPO/.rig"
  HOOKS="$REPO/.claude/hooks"
  mkdir -p "$HOOKS" "$REPO/bin" "$RIG_DIR/memory/sessions" "$RIG_DIR/rules"
  for hook in subagent-start.sh post-compact.sh prompt-submit.sh pre-tool.sh; do
    cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/$hook" "$HOOKS/$hook"
  done
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$REPO/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/.rig/rules/protected-paths.txt" \
    "$RIG_DIR/rules/protected-paths.txt"
  cp "$BATS_TEST_DIRNAME/../templates/project/.rig/contextual-tips.sh" \
    "$RIG_DIR/contextual-tips.sh"

  git -C "$REPO" init -q
  git -C "$REPO" config user.email test@example.com
  git -C "$REPO" config user.name "Test User"
  git -C "$REPO" commit --allow-empty -q -m initial

  # Non-ASCII conventions exercise both text reads in subagent-start.sh.
  cat > "$REPO/CLAUDE.md" <<'CLAUDEMD'
# Test project

## Key conventions

- Café — naïve façade
CLAUDEMD
}

# Run a hook with a payload on stdin. mode=utf8 is Python's UTF-8 mode, which is
# what a UTF-8 locale produces; mode=no_utf8 forces ASCII stdio the way a cron
# job, a minimal container, or PYTHONUTF8=0 in the environment does.
run_hook() {
  local mode="$1" hook="$2" payload="$3"
  if [ "$mode" = utf8 ]; then
    run env LC_ALL=C PYTHONUTF8=1 PYTHONCOERCECLOCALE=0 \
      bash -c 'cd "$1" && printf "%s" "$2" | bash ".claude/hooks/$3"' \
      _ "$REPO" "$payload" "$hook"
  else
    run env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
      bash -c 'cd "$1" && printf "%s" "$2" | bash ".claude/hooks/$3"' \
      _ "$REPO" "$payload" "$hook"
  fi
}

# Run a hook with a byte-exact file on stdin. A shell variable cannot carry
# invalid UTF-8 reliably, and the refusal case needs exactly that.
run_hook_bytes() {
  local mode="$1" hook="$2" file="$3"
  if [ "$mode" = utf8 ]; then
    run env LC_ALL=C PYTHONUTF8=1 PYTHONCOERCECLOCALE=0 \
      bash -c 'cd "$1" && bash ".claude/hooks/$2" < "$3"' _ "$REPO" "$hook" "$file"
  else
    run env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
      bash -c 'cd "$1" && bash ".claude/hooks/$2" < "$3"' _ "$REPO" "$hook" "$file"
  fi
}

# Write the hook's output to a file and print the JSON string at the given path,
# decoded strictly, so a lone surrogate fails the test rather than printing.
json_string_at() {
  local file="$1" path="$2"
  FILE="$file" PATH_EXPR="$path" python3 - <<'PY'
import json, os

with open(os.environ["FILE"], encoding="utf-8") as handle:
    node = json.load(handle)
for key in os.environ["PATH_EXPR"].split("."):
    node = node[key]
node.encode("utf-8")  # strict: a surrogate from a locale decode would raise
print(node)
PY
}

@test "subagent-start: non-ASCII conventions survive a non-UTF-8 locale" {
  local mode
  for mode in utf8 no_utf8; do
    run_hook "$mode" subagent-start.sh '{"agent_type":"reviewer","prompt":"café"}'
    [ "$status" -eq 0 ]
    printf '%s' "$output" > "$BATS_TEST_TMPDIR/output.json"
    json_string_at "$BATS_TEST_TMPDIR/output.json" \
      hookSpecificOutput.additionalContext > "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    grep -Fq 'Café — naïve façade' "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    if grep -Fq '\ud' "$BATS_TEST_TMPDIR/output.json"; then
      echo "surrogate escape in $mode output" >&2
      return 1
    fi
  done
  cmp "$BATS_TEST_TMPDIR/utf8.txt" "$BATS_TEST_TMPDIR/no_utf8.txt" || return 1
}

@test "post-compact: a non-ASCII checkpoint is re-injected intact" {
  local mode head branch
  head=$(git -C "$REPO" rev-parse HEAD)
  branch=$(git -C "$REPO" rev-parse --abbrev-ref HEAD)
  cat > "$RIG_DIR/memory/.compact-checkpoint-test.md" <<EOF
# Compact checkpoint

**Branch:** $branch
**HEAD SHA:** $head

Résumé — café ☕
EOF
  for mode in utf8 no_utf8; do
    run_hook "$mode" post-compact.sh '{"session_id":"unknown-session"}'
    [ "$status" -eq 0 ]
    printf '%s' "$output" > "$BATS_TEST_TMPDIR/output.json"
    json_string_at "$BATS_TEST_TMPDIR/output.json" systemMessage \
      > "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    grep -Fq 'Résumé — café ☕' "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    if grep -Fq '\ud' "$BATS_TEST_TMPDIR/output.json"; then
      echo "surrogate escape in $mode output" >&2
      return 1
    fi
  done
  cmp "$BATS_TEST_TMPDIR/utf8.txt" "$BATS_TEST_TMPDIR/no_utf8.txt" || return 1
}

@test "prompt-submit: a non-ASCII reminder payload is emitted intact" {
  local mode
  touch "$RIG_DIR/memory/.wrap-needed"
  for mode in utf8 no_utf8; do
    run_hook "$mode" prompt-submit.sh \
      '{"hook_event_name":"UserPromptSubmit","session_id":"sess","prompt":"café — naïve"}'
    [ "$status" -eq 0 ]
    printf '%s' "$output" > "$BATS_TEST_TMPDIR/output.json"
    json_string_at "$BATS_TEST_TMPDIR/output.json" additionalContext \
      > "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    grep -Fq '⚠️ The last session ended without running /rig-wrap' "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    if grep -Fq '\ud' "$BATS_TEST_TMPDIR/output.json"; then
      echo "surrogate escape in $mode output" >&2
      return 1
    fi
  done
  cmp "$BATS_TEST_TMPDIR/utf8.txt" "$BATS_TEST_TMPDIR/no_utf8.txt" || return 1
}

@test "pre-tool: a non-ASCII path or command is judged the same in both locales" {
  local mode path transcript
  path="$REPO/café-notes.txt"
  for mode in utf8 no_utf8; do
    transcript="$BATS_TEST_TMPDIR/$mode.transcript"
    : > "$transcript"

    run_hook "$mode" pre-tool.sh \
      "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$path\",\"content\":\"x\"},\"cwd\":\"$REPO\"}"
    [ "$status" -eq 0 ]
    printf 'write=%s\n' "$status" >> "$transcript"

    run_hook "$mode" pre-tool.sh \
      "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Read\",\"tool_input\":{\"file_path\":\"$path\"},\"cwd\":\"$REPO\"}"
    [ "$status" -eq 0 ]
    printf 'read=%s\n' "$status" >> "$transcript"

    run_hook "$mode" pre-tool.sh \
      "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"printf 'café'\"},\"cwd\":\"$REPO\"}"
    [ "$status" -eq 0 ]
    printf 'bash=%s\n' "$status" >> "$transcript"

    # The policy still applies while the payload is non-ASCII: an unrelated
    # non-ASCII path is allowed, the governance file is still refused.
    run_hook "$mode" pre-tool.sh \
      "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$RIG_DIR/rules/protected-paths.txt\",\"content\":\"x\"},\"cwd\":\"$REPO\"}"
    [ "$status" -eq 2 ]
    [[ "$output" == *"governance file"* ]] || return 1
    printf 'protected=%s:%s\n' "$status" "$output" >> "$transcript"
  done
  cmp "$BATS_TEST_TMPDIR/utf8.transcript" "$BATS_TEST_TMPDIR/no_utf8.transcript" || return 1
}

@test "pre-tool: an undecodable payload still fails closed in both locales" {
  local mode
  # The format string carries \xff so printf writes the raw byte 0xFF; a
  # shell variable would keep the four characters and stay valid UTF-8.
  printf '{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"\xff"},"cwd":"/tmp"}' \
    > "$BATS_TEST_TMPDIR/undecodable.bin"
  for mode in utf8 no_utf8; do
    run_hook_bytes "$mode" pre-tool.sh "$BATS_TEST_TMPDIR/undecodable.bin"
    [ "$status" -eq 2 ]
    [[ "$output" == *"PreToolUse payload is malformed or has no trustworthy tool name"* ]] || return 1
    printf '%s:%s\n' "$status" "$output" > "$BATS_TEST_TMPDIR/$mode.refusal"
  done
  cmp "$BATS_TEST_TMPDIR/utf8.refusal" "$BATS_TEST_TMPDIR/no_utf8.refusal" || return 1
}

@test "no hook reads stdin with the process locale or writes locale text" {
  local hook
  for hook in subagent-start.sh post-compact.sh prompt-submit.sh pre-tool.sh; do
    if grep -Fq 'sys.stdin.read()' "$HOOKS/$hook"; then
      grep -n 'sys.stdin.read()' "$HOOKS/$hook" >&2
      return 1
    fi
    if grep -Fq 'json.load(sys.stdin)' "$HOOKS/$hook"; then
      grep -n 'json.load(sys.stdin)' "$HOOKS/$hook" >&2
      return 1
    fi
    grep -Fq 'sys.stdin.buffer.read().decode(' "$HOOKS/$hook" || {
      echo "$hook never decodes stdin explicitly" >&2
      return 1
    }
  done
}

#!/usr/bin/env bats
# Payload decoding must not depend on the caller's locale (#839, #851, #853).
#
# #813 fixed session-start.sh and `bin/rig doctor`. #839 converted
# subagent-start.sh, post-compact.sh, prompt-submit.sh and pre-tool.sh. #851
# converted the remaining hooks: pre-compact.sh, post-tool.sh, stop.sh and
# permission-request.sh. Under LC_ALL=C with PYTHONUTF8=0 and
# PYTHONCOERCECLOCALE=0, Python's stdio falls back to ASCII, so text stdin
# yields surrogate escapes, text files raise, and print() fails on decoded
# non-ASCII text. pre-tool.sh and permission-request.sh are decision gates:
# their refusal of undecodable input must not soften into an allow.
#
# #853 covers inline `python3 -c` source: Python decodes it with the
# filesystem encoding, which is ASCII under the same environment on Linux, so
# a single non-ASCII byte (even in a comment) makes the interpreter refuse to
# start and the hook silently emits nothing. macOS uses UTF-8 for the
# filesystem encoding, so the ASCII scan below is the only local guard.
#
# Each test runs the same payload twice: once in Python's UTF-8 mode (the
# behaviour a UTF-8 locale produces) and once with UTF-8 mode forced off.

setup() {
  REPO="$BATS_TEST_TMPDIR/project"
  RIG_DIR="$REPO/.rig"
  HOOKS="$REPO/.claude/hooks"
  CODEX_HOOKS="$REPO/.codex/hooks"
  mkdir -p "$HOOKS" "$CODEX_HOOKS" "$REPO/bin" "$RIG_DIR/memory/sessions" "$RIG_DIR/rules"
  # Every shipped hook, so the locale scans below enumerate the real set
  # instead of a hand-maintained list (#853). The Codex adapter takes the same
  # payload path, so it is enumerated with the canonical hooks (#862).
  cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/"*.sh "$HOOKS/"
  cp "$BATS_TEST_DIRNAME/../templates/project/.codex/hooks/rig-adapter.sh" "$CODEX_HOOKS/"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$REPO/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/.rig/rules/protected-paths.txt" \
    "$RIG_DIR/rules/protected-paths.txt"
  cp "$BATS_TEST_DIRNAME/../templates/project/.rig/contextual-tips.sh" \
    "$RIG_DIR/contextual-tips.sh"

  printf 'abc123  .rig/rules/protected-paths.txt\n' > "$RIG_DIR/memory/.rig-manifest"

  git -C "$REPO" init -q
  git -C "$REPO" config user.email test@example.com
  git -C "$REPO" config user.name "Test User"
  git -C "$REPO" commit --allow-empty -q -m initial

  # Keep pre-compact.sh off the network: its PR detection falls back to `gh`
  # only when no PR number is supplied.
  export RIG_PR_NUMBER=1
  export RIG_SESSION_LOG="$BATS_TEST_TMPDIR/session.log"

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

# Run the Codex adapter with a payload on stdin. It reaches the same canonical
# hooks but re-serialises the event first, which is where #862 lived.
run_adapter() {
  local mode="$1" payload="$2"
  if [ "$mode" = utf8 ]; then
    run env LC_ALL=C PYTHONUTF8=1 PYTHONCOERCECLOCALE=0 \
      bash -c 'cd "$1" && printf "%s" "$2" | bash .codex/hooks/rig-adapter.sh' \
      _ "$REPO" "$payload"
  else
    run env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
      bash -c 'cd "$1" && printf "%s" "$2" | bash .codex/hooks/rig-adapter.sh' \
      _ "$REPO" "$payload"
  fi
}

# Run the adapter with a byte-exact file on stdin, for invalid UTF-8.
run_adapter_bytes() {
  local mode="$1" file="$2"
  if [ "$mode" = utf8 ]; then
    run env LC_ALL=C PYTHONUTF8=1 PYTHONCOERCECLOCALE=0 \
      bash -c 'cd "$1" && bash .codex/hooks/rig-adapter.sh < "$2"' _ "$REPO" "$file"
  else
    run env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
      bash -c 'cd "$1" && bash .codex/hooks/rig-adapter.sh < "$2"' _ "$REPO" "$file"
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

@test "post-compact emits nothing and session-start compact delivers the checkpoint" {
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
    # PostCompact discards hook output, so the hook must not pretend to inject.
    run_hook "$mode" post-compact.sh '{"session_id":"unknown-session"}'
    [ "$status" -eq 0 ]
    [ -z "$output" ] || {
      echo "post-compact emitted output in $mode (PostCompact discards it)" >&2
      return 1
    }
    # The checkpoint reaches the model through the SessionStart that follows
    # compaction (source=compact), which honours additionalContext (#901).
    run_hook "$mode" session-start.sh '{"source":"compact"}'
    [ "$status" -eq 0 ]
    printf '%s' "$output" > "$BATS_TEST_TMPDIR/output.json"
    json_string_at "$BATS_TEST_TMPDIR/output.json" \
      hookSpecificOutput.additionalContext \
      > "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    grep -Fq 'Résumé — café ☕' "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    grep -Fq '**Branch:**' "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    if grep -Fq '\ud' "$BATS_TEST_TMPDIR/output.json"; then
      echo "surrogate escape in $mode output" >&2
      return 1
    fi
  done
  cmp "$BATS_TEST_TMPDIR/utf8.txt" "$BATS_TEST_TMPDIR/no_utf8.txt" || return 1
}

@test "pre-compact: a non-ASCII checkpoint is emitted intact in both locales" {
  local mode
  # The context header is everything before the first '---' divider.
  cat > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md" <<'SNAPSHOT'
# Snapshot — Résumé café ☕
SNAPSHOT
  for mode in utf8 no_utf8; do
    run_hook "$mode" pre-compact.sh '{"session_id":"café-session"}'
    [ "$status" -eq 0 ]
    [ -n "$output" ] || {
      echo "pre-compact emitted nothing in $mode (the checkpoint vanished)" >&2
      return 1
    }
    # Plain stdout, not JSON: PreCompact discards systemMessage and uses stdout
    # as compaction-summary instructions (#901).
    printf '%s' "$output" > "$BATS_TEST_TMPDIR/$mode.txt"
    grep -Fq 'Preserve this handoff context in the compaction summary' \
      "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    grep -Fq 'Compact checkpoint' "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    grep -Fq 'Résumé café ☕' "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    if grep -Fq '\ud' "$BATS_TEST_TMPDIR/$mode.txt"; then
      echo "surrogate escape in $mode output" >&2
      return 1
    fi
    # The capture timestamp is the only legitimate difference between runs.
    sed -E -e 's/^## Compact checkpoint .*/## Compact checkpoint/' \
      -e 's/^\*\*Captured at:\*\* .*/**Captured at:**/' \
      "$BATS_TEST_TMPDIR/$mode.txt" > "$BATS_TEST_TMPDIR/$mode.norm"
  done
  cmp "$BATS_TEST_TMPDIR/utf8.norm" "$BATS_TEST_TMPDIR/no_utf8.norm" || return 1
}

@test "post-tool: a non-ASCII tool_use_id claims the same pending marker in both locales" {
  local mode marker id
  # The fallback id is sha256(tool_use_id) truncated to 16 hex characters.
  id=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode("utf-8")).hexdigest()[:16])' café-id)
  marker="$RIG_DIR/memory/.rig-commit-fallback-pending-$id"
  for mode in utf8 no_utf8; do
    printf '%s\n%s\n%s\n' "$id" "$REPO" "0000000000000000000000000000000000000000" > "$marker"
    run_hook "$mode" post-tool.sh \
      '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"café-id","tool_response":{}}'
    [ "$status" -eq 0 ]
    [ ! -e "$marker" ] || {
      echo "pending marker for a non-ASCII id was not claimed in $mode" >&2
      return 1
    }
  done
}

@test "stop: a non-ASCII session record is updated in both locales" {
  local mode state
  export RIG_SESSION_FILE="$RIG_DIR/memory/sessions/session-test.json"
  printf '## entry\n' > "$RIG_DIR/memory/PROGRESS.md"
  for mode in utf8 no_utf8; do
    printf '{"schema_version":1,"flags":{"wrap_needed":false},"tentative_name":"café","lifecycle":{"state":"active"}}\n' \
      > "$RIG_SESSION_FILE"
    run_hook "$mode" stop.sh '{"session_id":"café-session","source":"logout"}'
    [ "$status" -eq 0 ]
    state=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("lifecycle",{}).get("state"))' "$RIG_SESSION_FILE")
    [ "$state" = inactive ] || {
      echo "session record was not updated in $mode (state=$state)" >&2
      return 1
    }
  done
}

@test "permission-request: a non-ASCII payload decides the same in both locales" {
  local mode
  for mode in utf8 no_utf8; do
    run_hook "$mode" permission-request.sh \
      '{"tool_name":"Read","tool_input":{"file_path":"/tmp/café.txt"}}'
    [ "$status" -eq 0 ]
    [ -n "$output" ] || {
      echo "permission-request emitted no decision in $mode" >&2
      return 1
    }
    printf '%s' "$output" > "$BATS_TEST_TMPDIR/$mode.json"
    json_string_at "$BATS_TEST_TMPDIR/$mode.json" hookSpecificOutput.decision.behavior \
      > "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    grep -Fxq allow "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    if grep -Fq '\ud' "$BATS_TEST_TMPDIR/$mode.json"; then
      echo "surrogate escape in $mode output" >&2
      return 1
    fi
  done
  cmp "$BATS_TEST_TMPDIR/utf8.txt" "$BATS_TEST_TMPDIR/no_utf8.txt" || return 1
  cmp "$BATS_TEST_TMPDIR/utf8.json" "$BATS_TEST_TMPDIR/no_utf8.json" || return 1
}

@test "permission-request: an undecodable payload fails closed in both locales" {
  local mode
  # \xff writes the raw byte 0xFF: not valid UTF-8 anywhere.
  printf '{"tool_name":"Read","tool_input":{"file_path":"\xff"}}' \
    > "$BATS_TEST_TMPDIR/undecodable.bin"
  for mode in utf8 no_utf8; do
    run_hook_bytes "$mode" permission-request.sh "$BATS_TEST_TMPDIR/undecodable.bin"
    [ "$status" -eq 0 ]
    [ -z "$output" ] || {
      echo "permission-request decided on undecodable input in $mode" >&2
      return 1
    }
  done
}

@test "codex adapter: an undecodable PermissionRequest emits no decision" {
  local mode
  # \xff writes the raw byte 0xFF: not valid UTF-8 anywhere.
  printf '{"hook_event_name":"PermissionRequest","tool_name":"Read","tool_input":{"file_path":"\xff"}}' \
    > "$BATS_TEST_TMPDIR/undecodable-perm.bin"
  for mode in utf8 no_utf8; do
    run_adapter_bytes "$mode" "$BATS_TEST_TMPDIR/undecodable-perm.bin"
    [ "$status" -eq 0 ]
    [ -z "$output" ] || {
      echo "adapter decided on undecodable PermissionRequest in $mode" >&2
      return 1
    }
  done
}

@test "codex adapter: an undecodable PreToolUse fails closed" {
  local mode
  printf '{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"\xff"},"cwd":"/tmp"}' \
    > "$BATS_TEST_TMPDIR/undecodable-tool.bin"
  for mode in utf8 no_utf8; do
    run_adapter_bytes "$mode" "$BATS_TEST_TMPDIR/undecodable-tool.bin"
    [ "$status" -eq 2 ]
    case "$output" in
      *"not valid UTF-8 JSON"*) ;;
      *) echo "adapter did not fail closed in $mode: $output" >&2; return 1 ;;
    esac
  done
}

@test "codex adapter: a valid non-ASCII decision behaves the same in both locales" {
  local mode
  for mode in utf8 no_utf8; do
    run_adapter "$mode" \
      "{\"hook_event_name\":\"PermissionRequest\",\"tool_name\":\"Read\",\"tool_input\":{\"file_path\":\"/tmp/café.txt\"}}"
    [ "$status" -eq 0 ]
    printf '%s' "$output" > "$BATS_TEST_TMPDIR/$mode.json"
    json_string_at "$BATS_TEST_TMPDIR/$mode.json" hookSpecificOutput.decision.behavior \
      > "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    grep -Fxq allow "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    if grep -Fq '\ud' "$BATS_TEST_TMPDIR/$mode.json"; then
      echo "surrogate escape in $mode adapter output" >&2
      return 1
    fi

    run_adapter "$mode" \
      "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$REPO/café-notes.txt\",\"content\":\"x\"},\"cwd\":\"$REPO\"}"
    [ "$status" -eq 0 ]
    printf 'pretool=%s\n' "$status" >> "$BATS_TEST_TMPDIR/$mode.txt"
  done
  cmp "$BATS_TEST_TMPDIR/utf8.txt" "$BATS_TEST_TMPDIR/no_utf8.txt" || return 1
  cmp "$BATS_TEST_TMPDIR/utf8.json" "$BATS_TEST_TMPDIR/no_utf8.json" || return 1
}

@test "codex adapter: a non-decision event still emits context in both locales" {
  local mode
  touch "$RIG_DIR/memory/.wrap-needed"
  for mode in utf8 no_utf8; do
    run_adapter "$mode" '{"hook_event_name":"UserPromptSubmit","prompt":"café"}'
    [ "$status" -eq 0 ]
    printf '%s' "$output" > "$BATS_TEST_TMPDIR/$mode.json"
    json_string_at "$BATS_TEST_TMPDIR/$mode.json" \
      hookSpecificOutput.additionalContext > "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    grep -Fq 'The last session ended without running' "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    if grep -Fq '\ud' "$BATS_TEST_TMPDIR/$mode.json"; then
      echo "surrogate escape in $mode adapter output" >&2
      return 1
    fi
  done
  cmp "$BATS_TEST_TMPDIR/utf8.txt" "$BATS_TEST_TMPDIR/no_utf8.txt" || return 1
}

@test "codex adapter: an undecodable informational payload still emits context" {
  local mode
  touch "$RIG_DIR/memory/.wrap-needed"
  printf '{"hook_event_name":"UserPromptSubmit","prompt":"\xff"}' \
    > "$BATS_TEST_TMPDIR/undecodable-prompt.bin"
  for mode in utf8 no_utf8; do
    run_adapter_bytes "$mode" "$BATS_TEST_TMPDIR/undecodable-prompt.bin"
    [ "$status" -eq 0 ]
    printf '%s' "$output" > "$BATS_TEST_TMPDIR/$mode.json"
    json_string_at "$BATS_TEST_TMPDIR/$mode.json" \
      hookSpecificOutput.additionalContext > "$BATS_TEST_TMPDIR/$mode.txt" || return 1
    grep -Fq 'The last session ended without running' "$BATS_TEST_TMPDIR/$mode.txt" || return 1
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
    grep -Fq '⚠️ The last session ended without running /rig-session-end' "$BATS_TEST_TMPDIR/$mode.txt" || return 1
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

# Enumerate every shipped hook in both provider directories instead of a
# hand-maintained list, so a hook added later cannot escape the check (#853).
# The Codex adapter re-serialises the payload, so a locale-decoded read there
# defeats the strict decode in the canonical decision hooks (#862).
scan_hook_locales() {
  local hook seen=0
  for hook in "$HOOKS"/*.sh "$CODEX_HOOKS"/*.sh; do
    [ -f "$hook" ] || continue
    grep -Fq 'python3 -c' "$hook" || continue
    seen=$((seen + 1))
    if grep -Fq 'sys.stdin.read()' "$hook"; then
      grep -n 'sys.stdin.read()' "$hook" >&2
      return 1
    fi
    if grep -Fq 'json.load(sys.stdin)' "$hook"; then
      grep -n 'json.load(sys.stdin)' "$hook" >&2
      return 1
    fi
    grep -Fq 'sys.stdin.buffer.read().decode(' "$hook" || {
      echo "$(basename "$hook") never decodes stdin explicitly" >&2
      return 1
    }
  done
  # post-compact.sh is a deliberate no-op (#901): PostCompact discards hook
  # output, so the checkpoint is delivered by session-start.sh instead. That
  # leaves nine hooks with inline Python parsers in the shipped set.
  [ "$seen" -ge 9 ] || {
    echo "expected the full hook set, scanned only $seen" >&2
    return 1
  }
}

@test "no hook with an inline python body reads stdin with the process locale" {
  run scan_hook_locales
  [ "$status" -eq 0 ]
}

@test "the locale enumeration catches a seeded adapter regression" {
  cat >> "$CODEX_HOOKS/rig-adapter.sh" <<'SH'
SEEDED=$(python3 -c 'import json,sys; json.load(sys.stdin)')
SH
  run scan_hook_locales
  [ "$status" -ne 0 ]
  case "$output" in
    *"json.load(sys.stdin)"*) ;;
    *) echo "seeded adapter regression was not reported: $output" >&2; return 1 ;;
  esac
}

@test "every inline python3 -c source is pure ASCII" {
  # Python decodes -c source with the filesystem encoding. On Linux that is
  # ASCII under LC_ALL=C with PYTHONUTF8=0, so one non-ASCII byte (even in a
  # comment) stops the interpreter and the hook silently emits nothing (#853).
  python3 - "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks" \
    "$BATS_TEST_DIRNAME/../templates/project/.codex/hooks" <<'PY'
import re
import sys
from pathlib import Path

INLINE = re.compile(r"python3\s+-c\s+")
# Shell operators terminate an unquoted argument; the closing quote is often
# immediately followed by ')' or '||'.
WORD_END = " \t\n);|&"

def read_argument(text, index):
    """Render one shell word the way bash would, for quoted -c source."""
    parts = []
    while index < len(text) and text[index] not in WORD_END:
        char = text[index]
        if char == "'":
            end = text.find("'", index + 1)
            if end < 0:
                raise ValueError("unterminated single-quoted argument")
            parts.append(text[index + 1:end])
            index = end + 1
        elif char == '"':
            index += 1
            while index < len(text):
                char = text[index]
                if char == "\\" and index + 1 < len(text) and text[index + 1] in '"\\$`':
                    parts.append(text[index + 1])
                    index += 2
                    continue
                if char == '"':
                    index += 1
                    break
                parts.append(char)
                index += 1
            else:
                raise ValueError("unterminated double-quoted argument")
        elif char == "\\" and index + 1 < len(text):
            parts.append(text[index + 1])
            index += 2
        else:
            parts.append(char)
            index += 1
    return "".join(parts), index

failures = []
for root in sys.argv[1:]:
    for hook in sorted(Path(root).glob("*.sh")):
        text = hook.read_text(encoding="utf-8")
        index = 0
        found = 0
        while True:
            match = INLINE.search(text, index)
            if match is None:
                break
            index = match.end()
            try:
                source, index = read_argument(text, index)
            except ValueError as error:
                failures.append(f"{hook.name}: {error}")
                continue
            found += 1
            # A mis-parse would not compile; this keeps the scan honest.
            try:
                compile(source, f"<{hook.name} -c>", "exec")
            except SyntaxError as error:
                failures.append(f"{hook.name}: extracted -c source does not compile: {error}")
                continue
            if not source.isascii():
                bad = sorted({char for char in source if not char.isascii()})
                failures.append(f"{hook.name}: non-ASCII {bad!r} in inline -c source")
        if "python3 -c" in text and not found:
            failures.append(f"{hook.name}: no inline -c source was extracted")

if failures:
    print("\n".join(failures), file=sys.stderr)
    raise SystemExit(1)
PY
}

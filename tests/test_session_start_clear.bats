#!/usr/bin/env bats
# The /clear branch of session-start must point at the renamed status
# workflow (#714 renamed /status to /rig-status; regression tracked in #727).

setup() {
  TEST_ROOT=$(mktemp -d)
  REPO="$TEST_ROOT/repo"
  RIG_DIR="$REPO/.rig"
  mkdir -p "$REPO/.claude/hooks" "$REPO/bin" "$RIG_DIR/memory/sessions"
  cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/session-start.sh" \
    "$REPO/.claude/hooks/session-start.sh"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$REPO/bin/rig-path.py"
  git -C "$REPO" init -q -b main
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com \
    commit --allow-empty -m initial -q
  OUTPUT="$TEST_ROOT/output.json"
}

teardown() {
  rm -rf "$TEST_ROOT"
  rm -f "/tmp/.rig-session-$$.uuid"
}

run_clear() {
  (cd "$REPO" && RIG_SESSION_PID="$$" RIG_AGENT="$1" bash .claude/hooks/session-start.sh \
    > "$OUTPUT" 2>/dev/null <<<'{"source":"clear"}')
}

context() {
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hookSpecificOutput"]["additionalContext"])' "$OUTPUT"
}

write_snapshot_chars() {
  python3 -c 'import sys; sys.stdout.write("x" * int(sys.argv[1]))' "$1" \
    > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
}

run_startup() {
  # LC_ALL=C is the worst case for byte-versus-character counting, and macOS
  # hooks run with an unknown locale.
  (cd "$REPO" && LC_ALL=C RIG_SESSION_PID="$$" RIG_AGENT="$1" bash .claude/hooks/session-start.sh \
    > "$OUTPUT" 2>/dev/null <<<'{"source":"startup"}')
}

run_startup_without_utf8_mode() {
  # LC_ALL=C alone still enables Python's UTF-8 mode (PEP 540). The two extra
  # variables force the interpreter out of it, which is what a cron job, a CI
  # container, or a user with PYTHONUTF8=0 hits (#813).
  (cd "$REPO" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
    RIG_SESSION_PID="$$" RIG_AGENT="$1" bash .claude/hooks/session-start.sh \
    > "$OUTPUT" 2>/dev/null <<<'{"source":"startup"}')
}

install_doctor() {
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$REPO/bin/rig"
  chmod +x "$REPO/bin/rig"
}

run_compact() {
  (cd "$REPO" && LC_ALL=C RIG_SESSION_PID="$$" RIG_AGENT="$1" bash .claude/hooks/session-start.sh \
    > "$OUTPUT" 2>/dev/null <<<'{"source":"compact"}')
}

run_compact_without_utf8_mode() {
  (cd "$REPO" && LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
    RIG_SESSION_PID="$$" RIG_AGENT="$1" bash .claude/hooks/session-start.sh \
    > "$OUTPUT" 2>/dev/null <<<'{"source":"compact"}')
}

@test "clear: Claude is told to run /rig-status, not the built-in /status" {
  run_clear claude
  context | grep -Fq 'Session cleared — run /rig-status for current state.'
}

@test "clear: Codex is told to run \$rig-status, not the retired \$status" {
  run_clear codex
  context | grep -Fq 'Session cleared — run $rig-status for current state.'
}

@test "startup: a 7,999-character snapshot injects no size warning" {
  write_snapshot_chars 7999
  run_startup claude
  if context | grep -Fq 'CONTEXT SNAPSHOT NEAR CAP'; then
    echo "unexpected size warning for a 7,999-character snapshot" >&2
    return 1
  fi
}

@test "startup: an 8,001-character snapshot warns with its size and the cap" {
  write_snapshot_chars 8001
  run_startup claude
  context | grep -Fq 'CONTEXT SNAPSHOT NEAR CAP: 8001 chars (injection cap 10000)'
  context | grep -Fq '/rig-session-end'
  context | grep -Fq 'CONTEXT_SNAPSHOT.md'
}

@test "startup: the size warning leads the injected context" {
  write_snapshot_chars 8001
  run_startup claude
  context | head -1 | grep -Fq '⚠️ CONTEXT SNAPSHOT NEAR CAP:'
}

@test "startup: a 9,900-character snapshot is truncated to keep the whole payload at the cap" {
  write_snapshot_chars 9900
  run_startup claude
  PAYLOAD="$OUTPUT" python3 - <<'PY'
import json, os
ctx = json.load(open(os.environ["PAYLOAD"]))["hookSpecificOutput"]["additionalContext"]
assert len(ctx) == 10000, len(ctx)
assert ctx.startswith("⚠️ CONTEXT SNAPSHOT NEAR CAP: 9900 chars (injection cap 10000)"), ctx[:80]
assert "CONTEXT_SNAPSHOT.md" in ctx
assert 9000 < ctx.count("x") < 9900, ctx.count("x")
PY
}

@test "startup: truncation counts characters, not bytes, in both locale modes" {
  # 9,900 characters, 13,200 bytes. A byte-based slice would cut the payload
  # short or split a multibyte character. The second pass forces Python out of
  # UTF-8 mode, where writing the same characters as text fails outright.
  python3 -c 'import sys; sys.stdout.write("é" * 3300 + "x" * 6600)' \
    > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  local mode
  for mode in utf8 no_utf8; do
    if [ "$mode" = utf8 ]; then
      run_startup claude
    else
      run_startup_without_utf8_mode claude
    fi
    PAYLOAD="$OUTPUT" MODE="$mode" python3 - <<'PY'
import json, os
with open(os.environ["PAYLOAD"], encoding="utf-8") as handle:
    ctx = json.load(handle)["hookSpecificOutput"]["additionalContext"]
mode = os.environ["MODE"]
assert len(ctx) == 10000, (mode, len(ctx))
assert "CONTEXT SNAPSHOT NEAR CAP: 9900 chars" in ctx, mode
assert not any(0xD800 <= ord(char) <= 0xDFFF for char in ctx), mode
ctx.encode("utf-8").decode("utf-8")  # strict: no split character
assert ctx.count("é") > 3000, (mode, ctx.count("é"))
PY
  done
}

@test "compact: an oversized checkpoint is truncated to the cap with its header intact" {
  checkpoint="$RIG_DIR/memory/.compact-checkpoint-$$.md"
  {
    printf 'Advisory: historical handoff context.\n\n## Compact checkpoint — test\n\n'
    printf '**Branch:** main\n**Session anchor:** none\n\n---\n\n'
    python3 -c 'import sys; sys.stdout.write("x" * 12000)'
  } > "$checkpoint"
  # pre-compact.sh always ends the checkpoint with a newline.
  printf '\n' >> "$checkpoint"
  local mode
  for mode in utf8 no_utf8; do
    if [ "$mode" = utf8 ]; then
      run_compact claude
    else
      run_compact_without_utf8_mode claude
    fi
    PAYLOAD="$OUTPUT" MODE="$mode" python3 - <<'PY'
import json, os
with open(os.environ["PAYLOAD"], encoding="utf-8") as handle:
    ctx = json.load(handle)["hookSpecificOutput"]["additionalContext"]
mode = os.environ["MODE"]
# Exactly at the cap: the header and truncation note are kept, the body is cut.
assert len(ctx) == 10000, (mode, len(ctx))
assert "## Compact checkpoint — test" in ctx, mode
assert "**Session anchor:** none" in ctx, mode
assert "Checkpoint truncated to fit Claude Code's 10000-character injection cap" in ctx, mode
assert not any(0xD800 <= ord(char) <= 0xDFFF for char in ctx), mode
assert 8000 < ctx.count("x") < 12000, (mode, ctx.count("x"))
PY
  done
}

@test "startup: a 9,900-character snapshot with a trailing newline stays under the cap" {
  write_snapshot_chars 9900
  printf '\n' >> "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  run_startup claude
  PAYLOAD="$OUTPUT" python3 - <<'PY'
import json, os
ctx = json.load(open(os.environ["PAYLOAD"]))["hookSpecificOutput"]["additionalContext"]
assert len(ctx) <= 10000, len(ctx)
assert "CONTEXT SNAPSHOT NEAR CAP: 9901 chars" in ctx
assert 9000 < ctx.count("x") < 9900, ctx.count("x")
PY
}

@test "hook and doctor count UTF-8 characters without locale UTF-8 mode" {
  install_doctor
  # 4,000 characters but 8,000 bytes. A locale-decoded read would count 8,000
  # and falsely cross the warn threshold.
  python3 -c 'import sys; sys.stdout.write("é" * 4000)' \
    > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  run_startup claude
  if context | grep -Fq 'CONTEXT SNAPSHOT NEAR CAP'; then
    echo "hook counted bytes instead of characters" >&2
    return 1
  fi
  run env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 "$REPO/bin/rig" doctor --json
  JSON_OUTPUT="$output" python3 -c '
import json, os
check = next(x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"] if x["name"] == "context_snapshot_size")
assert check["state"] == "pass", check
assert "4000 characters" in check["detail"], check
' || {
    printf '%s\n' "$output" >&2
    return 1
  }
}

@test "hook and doctor count characters, not bytes, for a non-ASCII snapshot" {
  install_doctor
  # 7,999 characters but 8,000 bytes: the multibyte character must not tip
  # either side over the 8,000-character threshold.
  write_snapshot_chars 7998
  printf 'é' >> "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  [ "$(wc -c < "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md" | tr -d ' ')" -eq 8000 ]
  run_startup claude
  if context | grep -Fq 'CONTEXT SNAPSHOT NEAR CAP'; then
    echo "hook counted bytes instead of characters" >&2
    return 1
  fi
  run "$REPO/bin/rig" doctor --json
  JSON_OUTPUT="$output" python3 -c '
import json, os
check = next(x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"] if x["name"] == "context_snapshot_size")
assert check["state"] == "pass", check
assert "7999 characters" in check["detail"], check
' || {
    printf '%s\n' "$output" >&2
    return 1
  }
}

@test "hook and doctor count a trailing newline identically" {
  install_doctor
  write_snapshot_chars 7999
  printf '\n' >> "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  run_startup claude
  context | grep -Fq 'CONTEXT SNAPSHOT NEAR CAP: 8000 chars'
  run "$REPO/bin/rig" doctor --json
  JSON_OUTPUT="$output" python3 -c '
import json, os
check = next(x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"] if x["name"] == "context_snapshot_size")
assert check["state"] == "advisory", check
assert "8000 characters" in check["detail"], check
' || {
    printf '%s\n' "$output" >&2
    return 1
  }
}

@test "hook and doctor carry identical snapshot size thresholds" {
  local hook doctor hook_warn hook_cap doctor_warn doctor_cap
  hook="$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/session-start.sh"
  doctor="$BATS_TEST_DIRNAME/../templates/project/bin/rig"
  hook_warn=$(sed -n 's/^RIG_CONTEXT_SNAPSHOT_WARN_CHARS=//p' "$hook" | head -1)
  hook_cap=$(sed -n 's/^RIG_CONTEXT_SNAPSHOT_CAP_CHARS=//p' "$hook" | head -1)
  doctor_warn=$(sed -n 's/^CONTEXT_SNAPSHOT_WARN_CHARS = //p' "$doctor" | head -1)
  doctor_cap=$(sed -n 's/^CONTEXT_SNAPSHOT_CAP_CHARS = //p' "$doctor" | head -1)
  [ -n "$hook_warn" ]
  [ -n "$hook_cap" ]
  [ "$hook_warn" = "$doctor_warn" ]
  [ "$hook_cap" = "$doctor_cap" ]
  [ "$hook_warn" -lt "$hook_cap" ]
}

@test "startup: a non-ASCII snapshot is injected intact without UTF-8 mode" {
  # 4,000 characters but 8,000 bytes. Reading stdin with the process locale
  # decoded each byte as a surrogate, so the model saw 8,000 replacement
  # characters instead of the snapshot (#813).
  python3 -c 'import sys; sys.stdout.write("é" * 4000)' \
    > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  run_startup_without_utf8_mode claude
  PAYLOAD="$OUTPUT" python3 - <<'PY'
import json, os
with open(os.environ["PAYLOAD"], encoding="utf-8") as handle:
    ctx = json.load(handle)["hookSpecificOutput"]["additionalContext"]
assert len(ctx) == 4000, len(ctx)
assert ctx.count("é") == 4000, ctx.count("é")
assert not any(0xD800 <= ord(char) <= 0xDFFF for char in ctx), "surrogates injected"
assert "CONTEXT SNAPSHOT NEAR CAP" not in ctx
PY
}

@test "startup: UTF-8 mode injects the same bytes as a non-UTF-8 locale" {
  # LC_ALL=C alone leaves Python in UTF-8 mode, which is the realistic macOS
  # case and must behave exactly as before #813. Comparing the decoded context
  # rather than the JSON bytes keeps the assertion about the payload.
  python3 -c 'import sys; sys.stdout.write("é" * 4000)' \
    > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  run_startup claude
  cp "$OUTPUT" "$TEST_ROOT/utf8-mode.json"
  run_startup_without_utf8_mode claude
  UTF8_MODE="$TEST_ROOT/utf8-mode.json" NO_UTF8="$OUTPUT" python3 - <<'PY'
import json, os

def context(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)["hookSpecificOutput"]["additionalContext"]

assert context(os.environ["UTF8_MODE"]) == context(os.environ["NO_UTF8"])
assert context(os.environ["NO_UTF8"]).count("é") == 4000
PY
}

run_source() {
  local payload="$1"
  (cd "$REPO" && LC_ALL=C RIG_SESSION_PID="$$" RIG_AGENT=claude \
    bash .claude/hooks/session-start.sh > "$OUTPUT" 2>/dev/null <<<"$payload")
}

@test "resume: systemMessage names the resumed session, never additionalContext" {
  run write_snapshot_chars 120
  [ "$status" -eq 0 ]
  run run_source '{"source":"resume","session_id":"prior-session-42","seconds_since_last_response":90,"context_tokens":1200,"prompt_cache_likely_expired":false,"estimated_cache_write_usd":0.12}'
  [ "$status" -eq 0 ]
  PAYLOAD="$OUTPUT" python3 - <<'PY'
import json, os
d = json.load(open(os.environ["PAYLOAD"]))
msg = d.get("systemMessage", "")
ctx = d["hookSpecificOutput"]["additionalContext"]
assert "resumed" in msg, msg
assert "prior-session-42" in msg, msg
assert "prior-session-42" not in ctx, ctx
PY
}

@test "fork: systemMessage names the parent session, never additionalContext" {
  run write_snapshot_chars 120
  [ "$status" -eq 0 ]
  run run_source '{"source":"fork","session_id":"fork-session-7","forked_from_id":"parent-session-99","context_tokens":50}'
  [ "$status" -eq 0 ]
  PAYLOAD="$OUTPUT" python3 - <<'PY'
import json, os
d = json.load(open(os.environ["PAYLOAD"]))
msg = d.get("systemMessage", "")
ctx = d["hookSpecificOutput"]["additionalContext"]
assert "forked session fork-session-7" in msg, msg
assert "parent-session-99" in msg, msg
assert "parent-session-99" not in ctx, ctx
PY
}

@test "startup: resume metadata on a fresh session changes no output bytes" {
  run write_snapshot_chars 120
  [ "$status" -eq 0 ]
  run run_source '{"source":"startup","session_id":"fresh-session-1"}'
  [ "$status" -eq 0 ]
  run cp "$OUTPUT" "$TEST_ROOT/fresh-without-metadata.json"
  [ "$status" -eq 0 ]
  run run_source '{"source":"startup","session_id":"fresh-session-1","seconds_since_last_response":5,"context_tokens":42}'
  [ "$status" -eq 0 ]
  run cmp -s "$TEST_ROOT/fresh-without-metadata.json" "$OUTPUT"
  [ "$status" -eq 0 ]
  PAYLOAD="$OUTPUT" python3 - <<'PY'
import json, os
d = json.load(open(os.environ["PAYLOAD"]))
assert "systemMessage" not in d, d
PY
}

@test "resume without the provider's resume fields keeps today's output" {
  run write_snapshot_chars 120
  [ "$status" -eq 0 ]
  run run_source '{"source":"resume","session_id":"prior-session-42"}'
  [ "$status" -eq 0 ]
  PAYLOAD="$OUTPUT" python3 - <<'PY'
import json, os
d = json.load(open(os.environ["PAYLOAD"]))
assert "systemMessage" not in d, d
assert "prior-session-42" not in d["hookSpecificOutput"]["additionalContext"]
PY
}

@test "resume notice does not resurrect the missing-snapshot early exit" {
  run rm -f "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  [ "$status" -eq 0 ]
  run run_source '{"source":"resume","session_id":"prior-session-42","seconds_since_last_response":90,"context_tokens":1200}'
  [ "$status" -eq 0 ]
  [ ! -s "$OUTPUT" ]
}

@test "resume: a 9,900-character snapshot still lands exactly on the cap with a notice" {
  run write_snapshot_chars 9900
  [ "$status" -eq 0 ]
  run run_source '{"source":"resume","session_id":"prior-session-42","context_tokens":1200}'
  [ "$status" -eq 0 ]
  PAYLOAD="$OUTPUT" python3 - <<'PY'
import json, os
d = json.load(open(os.environ["PAYLOAD"]))
ctx = d["hookSpecificOutput"]["additionalContext"]
msg = d.get("systemMessage", "")
assert len(ctx) == 10000, len(ctx)
assert ctx.startswith("⚠️ CONTEXT SNAPSHOT NEAR CAP: 9900 chars (injection cap 10000)"), ctx[:80]
assert "CONTEXT_SNAPSHOT.md" in ctx
assert 9000 < ctx.count("x") < 9900, ctx.count("x")
assert msg and len(msg) <= 10000, msg
assert "prior-session-42" in msg, msg
assert "prior-session-42" not in ctx, ctx
PY
}

@test "session-start never reads stdin with the process locale" {
  local hook
  hook="$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/session-start.sh"
  grep -Fq "sys.stdin.buffer.read().decode('utf-8', 'replace')" "$hook"
  if grep -Fq 'sys.stdin.read()' "$hook"; then
    grep -n 'sys.stdin.read()' "$hook" >&2
    return 1
  fi
  if grep -Fq 'json.load(sys.stdin)' "$hook"; then
    grep -n 'json.load(sys.stdin)' "$hook" >&2
    return 1
  fi
}

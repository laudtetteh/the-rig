#!/usr/bin/env bats
# test_session_identity.bats
#
# Tests for the UUID-based session-identity system.
#
# PPID note: hooks use $PPID to scope /tmp sentinel files and session files.
# When we run `(cd "$REPO" && exec bash hook.sh)`, exec replaces the subshell
# process — so the hook's $PPID equals the test shell's $$. We write sentinel
# files using $$ so they match what the hook will look for via $PPID.
#
# RIG_DIR note: hooks derive RIG_DIR from .rigpath or fall back to $REPO/.rig.
# Tests use RIG_DIR inside REPO (no .rigpath) to avoid the .rigpath complexity.

setup() {
  TMPDIR=$(mktemp -d)
  REPO="$TMPDIR/repo"
  RIG_DIR="$REPO/.rig"
  mkdir -p "$REPO" "$RIG_DIR/memory/sessions" "$RIG_DIR/memory" "$RIG_DIR/tasks/active"
  git -C "$REPO" init -q
  git -C "$REPO" commit --allow-empty -m "initial" -q
  mkdir -p "$REPO/bin"
  cp "$(pwd)/templates/project/bin/rig" "$REPO/bin/rig"
  cp "$(pwd)/templates/project/bin/rig-path.py" "$REPO/bin/rig-path.py"
  cp "$(pwd)/templates/project/bin/rig-session-resolve.py" "$REPO/bin/rig-session-resolve.py"
  chmod +x "$REPO/bin/rig"
  unset CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID

  HOOK_DIR="$TMPDIR/hooks"
  mkdir -p "$HOOK_DIR"
  cp "$(pwd)/templates/project/.claude/hooks/session-start.sh" "$HOOK_DIR/session-start.sh"
  cp "$(pwd)/templates/project/.claude/hooks/stop.sh"          "$HOOK_DIR/stop.sh"
  cp "$(pwd)/templates/project/.claude/hooks/pre-compact.sh"   "$HOOK_DIR/pre-compact.sh"
  cp "$(pwd)/templates/project/.claude/hooks/prompt-submit.sh" "$HOOK_DIR/prompt-submit.sh"
  chmod +x "$HOOK_DIR"/*.sh

  # Session-start sources the project-local shared tip catalog and suppresses
  # tips whose commands are unavailable. Mirror those installed fixtures.
  cp "$(pwd)/templates/project/.rig/contextual-tips.sh" "$RIG_DIR/contextual-tips.sh"
  mkdir -p "$REPO/.claude/commands"
  for command in rig-debug rig-self-feedback rig-review-diff rig-sprint rig-task rig-session-name; do
    cp "$(pwd)/templates/project/.claude/commands/$command.md" "$REPO/.claude/commands/$command.md"
  done

  # Minimal CONTEXT_SNAPSHOT so startup case does not exit early
  cat > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md" <<'EOF'
# Context Snapshot
**Last updated:** 2026-06-20 — test session
**Branch:** main
EOF

  export RIG_SESSION_LOG="$TMPDIR/session.log"
  # Hermetic vibe state: an installed machine-wide CLI must not leak a voice
  # line into these tests. Tests that exercise the line point this at a state
  # file they write.
  export RIG_VIBE_FILE="$TMPDIR/vibe.json"

  # Temp file for hook stdout capture. Hooks are called via run_hook_exec which
  # writes stdout here — we read it separately to avoid $() wrapping that would
  # add an extra subshell layer and break PPID alignment.
  RUN_OUTPUT_FILE="$TMPDIR/hook.out"

  # Session files use PPID inside hooks. When run_hook_exec calls
  # `(cd "$REPO" && exec bash hook.sh)` the subshell's PPID equals the test
  # shell's $$. We confirmed this empirically: session-$$.json is created.
  TEST_SESSION_FILE="$RIG_DIR/memory/sessions/session-$$.json"
  TEST_UUID_FILE="/tmp/.rig-session-$$.uuid"
}

teardown() {
  rm -rf "$TMPDIR"
  rm -f "/tmp/.rig-session-$$.uuid" 2>/dev/null || true
}

# Run a hook; stdout goes to $RUN_OUTPUT_FILE.
# Always call without $() wrapping — that would add an extra subshell layer
# and break PPID alignment (hook's $PPID would no longer equal test's $$).
#
# We write $input to a temp file instead of using <<< because bash 3.2 on macOS
# has a bug where here-strings + exec inside a function lose the stdin file
# descriptor before the exec'd process can read it.
run_hook_exec() {
  local hook="$1"
  # Avoid ${2:-{}} — bash 3.2 (macOS) has a bug where {} in a default value
  # leaks an extra } into the result, producing invalid JSON.
  local input; input="$2"
  [[ -z "$input" ]] && input="{}"
  local infile
  infile=$(mktemp)
  printf '%s' "$input" > "$infile"
  (cd "$REPO" && exec bash "$HOOK_DIR/$hook" < "$infile" > "$RUN_OUTPUT_FILE") 2>/dev/null
  rm -f "$infile"
}

# Convenience: read output captured by the last run_hook_exec call.
hook_output() {
  cat "$RUN_OUTPUT_FILE" 2>/dev/null || true
}

# additionalContext from the last hook run, as plain text.
tip_context() {
  python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
print(d['hookSpecificOutput']['additionalContext'])
" "$RUN_OUTPUT_FILE" 2>/dev/null || true
}

# ── session-start.sh ─────────────────────────────────────────────────────────

@test "session-start: startup creates session file with anchor UUID" {
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  [ -f "$TEST_SESSION_FILE" ]
  ANCHOR=$(python3 -c "import json; print(json.load(open('$TEST_SESSION_FILE')).get('anchor',''))")
  [ -n "$ANCHOR" ]
  STATUS=$(python3 -c "import json; print(json.load(open('$TEST_SESSION_FILE')).get('status',''))")
  [ "$STATUS" = "active" ]
}

@test "session-start: startup emits additionalContext JSON" {
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  hook_output | python3 -c "
import json, sys
d = json.load(sys.stdin)
assert 'hookSpecificOutput' in d
assert 'additionalContext' in d['hookSpecificOutput']
"
}

@test "session-start: documented native ID bootstraps an exact v1 record" {
  run_hook_exec "session-start.sh" '{"source":"startup","session_id":"claude-native-1"}'
  SESSION_FILE=$(find "$RIG_DIR/memory/sessions" -name 'session-*.json' -print | head -1)
  SESSION_F="$SESSION_FILE" python3 -c 'import json,os; d=json.load(open(os.environ["SESSION_F"])); assert d["schema_version"]==1 and d["agent"]=="claude" and d["native"]["session_id"]=="claude-native-1" and d["lifecycle"]["state"]=="active"'
}

@test "session-start: resume preserves anchor while a new clear ID gets a new anchor" {
  run_hook_exec "session-start.sh" '{"source":"startup","session_id":"native-old"}'
  OLD=$(find "$RIG_DIR/memory/sessions" -name 'session-*.json' -exec python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["anchor"])' {} \;)
  run_hook_exec "session-start.sh" '{"source":"resume","session_id":"native-old"}'
  RESUMED=$(find "$RIG_DIR/memory/sessions" -name 'session-*.json' -exec python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["anchor"])' {} \;)
  [ "$OLD" = "$RESUMED" ]
  unset RIG_SESSION_FILE RIG_SESSION_ANCHOR
  run_hook_exec "session-start.sh" '{"source":"clear","session_id":"native-new"}'
  [ "$(find "$RIG_DIR/memory/sessions" -name 'session-*.json' | wc -l | tr -d ' ')" -eq 2 ]
}

@test "native compact never injects another anchor's checkpoint" {
  printf 'FOREIGN CHECKPOINT\n' > "$RIG_DIR/memory/.compact-checkpoint-foreign.md"
  run_hook_exec "session-start.sh" '{"source":"compact","session_id":"native-compact"}'
  hook_output | python3 -c '
import json,sys
ctx=json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]
assert "FOREIGN CHECKPOINT" not in ctx and "# Context Snapshot" in ctx
'
}

@test "session-start: resume restores /tmp UUID from existing session file" {
  # Pre-create session file (simulates a session that lost its /tmp sentinel)
  python3 -c "
import json
with open('$TEST_SESSION_FILE', 'w') as f:
    json.dump({'anchor':'restoreme','pid':$$,'status':'active',
               'tentative_name':None,'final_name':None,
               'started_at':'2026-06-20T09:00:00','branch':'main'}, f)
"
  rm -f "$TEST_UUID_FILE"
  run_hook_exec "session-start.sh" '{"source":"resume"}'
  [ -f "$TEST_UUID_FILE" ]
  UUID=$(cat "$TEST_UUID_FILE")
  [ "$UUID" = "restoreme" ]
}

@test "session-start: compact reads anchor from checkpoint when no session file" {
  # Write a checkpoint with a known anchor (simulating prior session's pre-compact output)
  PRIOR_ANCHOR="comptest1"
  cat > "$RIG_DIR/memory/.compact-checkpoint-9999.md" <<EOF
## Compact checkpoint

**Branch:** main
**Last commit:** abc1234 — some commit
**Active task:** none
**Last progress entry:** none
**Session anchor:** $PRIOR_ANCHOR
**Session tentative name:** none
EOF

  # No session file for our $$
  rm -f "$TEST_SESSION_FILE"

  run_hook_exec "session-start.sh" '{"source":"compact"}'
  # Should emit context from the checkpoint
  hook_output | python3 -c "
import json, sys
d = json.load(sys.stdin)
assert 'hookSpecificOutput' in d, 'no hookSpecificOutput'
assert 'additionalContext' in d['hookSpecificOutput'], 'no additionalContext'
"
}

@test "session-start: clear reuses existing session file" {
  python3 -c "
import json
with open('$TEST_SESSION_FILE', 'w') as f:
    json.dump({'anchor':'existuuid','pid':$$,'status':'active',
               'tentative_name':None,'final_name':None,
               'started_at':'2026-06-20T09:00:00','branch':'main'}, f)
"
  run_hook_exec "session-start.sh" '{"source":"clear"}'
  ANCHOR=$(python3 -c "import json; print(json.load(open('$TEST_SESSION_FILE')).get('anchor',''))")
  [ "$ANCHOR" = "existuuid" ]
}

@test "session-start: unknown source exits silently with no output" {
  OUTPUT=$(run_hook_exec "session-start.sh" '{"source":"unknown"}')
  [ -z "$OUTPUT" ]
}

# ── Resume cost line (#964) ──────────────────────────────────────────────────
# The line is user-visible, so it must ride in systemMessage. It is gated on
# prompt_cache_likely_expired or an explicit dollar threshold, labelled
# "estimated", and never fabricated when the provider omits the fields.

@test "resume: an expired cache adds one estimated cost line to systemMessage" {
  run_hook_exec "session-start.sh" '{"source":"resume","session_id":"resume-cost-1","seconds_since_last_response":7200,"context_tokens":120000,"prompt_cache_likely_expired":true,"estimated_cache_write_usd":0.42}'
  [ "$?" -eq 0 ]
  run python3 - "$RUN_OUTPUT_FILE" <<'PY'
import json, sys

d = json.load(open(sys.argv[1]))
msg = d.get("systemMessage", "")
ctx = d["hookSpecificOutput"]["additionalContext"]
assert msg, "no systemMessage"
assert "\n" not in msg, msg
assert "resumed session resume-cost-1" in msg, msg
assert "Prompt cache likely expired" in msg, msg
assert "estimated $0.42 cache write for 120,000 context tokens" in msg, msg
assert "estimated $" not in ctx and "Prompt cache likely expired" not in ctx, ctx
PY
  [ "$status" -eq 0 ]
}

@test "resume: a cache write above the dollar threshold fires without an expiry flag" {
  run_hook_exec "session-start.sh" '{"source":"resume","session_id":"resume-cost-2","seconds_since_last_response":900,"context_tokens":150000,"prompt_cache_likely_expired":false,"estimated_cache_write_usd":0.80}'
  [ "$?" -eq 0 ]
  run python3 - "$RUN_OUTPUT_FILE" <<'PY'
import json, sys

d = json.load(open(sys.argv[1]))
msg = d.get("systemMessage", "")
assert "resumed session resume-cost-2" in msg, msg
assert "Estimated $0.80 cache write for 150,000 context tokens" in msg, msg
assert "Prompt cache likely expired" not in msg, msg
PY
  [ "$status" -eq 0 ]
}

@test "resume: a cheap, unexpired cache emits the session notice only" {
  run_hook_exec "session-start.sh" '{"source":"resume","session_id":"resume-cost-3","seconds_since_last_response":60,"context_tokens":800,"prompt_cache_likely_expired":false,"estimated_cache_write_usd":0.05}'
  [ "$?" -eq 0 ]
  run python3 - "$RUN_OUTPUT_FILE" <<'PY'
import json, sys

d = json.load(open(sys.argv[1]))
msg = d.get("systemMessage", "")
assert "resumed session resume-cost-3" in msg, msg
assert "$" not in msg, msg
assert "estimated" not in msg.lower(), msg
assert "Prompt cache likely expired" not in msg, msg
PY
  [ "$status" -eq 0 ]
}

@test "resume: an expired cache without a dollar figure never fabricates one" {
  run_hook_exec "session-start.sh" '{"source":"resume","session_id":"resume-cost-4","context_tokens":9000,"prompt_cache_likely_expired":true}'
  [ "$?" -eq 0 ]
  run python3 - "$RUN_OUTPUT_FILE" <<'PY'
import json, sys

d = json.load(open(sys.argv[1]))
msg = d.get("systemMessage", "")
assert "Prompt cache likely expired; the next turn rebuilds it." in msg, msg
assert "$" not in msg, msg
PY
  [ "$status" -eq 0 ]
}

@test "resume: non-finite context tokens do not blank the hook output" {
  run_hook_exec "session-start.sh" '{"source":"resume","session_id":"resume-cost-inf","context_tokens":Infinity,"prompt_cache_likely_expired":true,"estimated_cache_write_usd":0.42}'
  [ "$?" -eq 0 ]
  run python3 - "$RUN_OUTPUT_FILE" <<'PY'
import json, sys

d = json.load(open(sys.argv[1]))
msg = d.get("systemMessage", "")
ctx = d["hookSpecificOutput"]["additionalContext"]
assert "Context Snapshot" in ctx, ctx
assert "estimated $0.42 cache write" in msg, msg
assert "context tokens" not in msg, msg
PY
  [ "$status" -eq 0 ]
}

@test "resume: non-finite or absurd dollars never render a figure" {
  for bad in Infinity NaN 1e400 '"nan"' 1e9; do
    run_hook_exec "session-start.sh" "{\"source\":\"resume\",\"session_id\":\"resume-cost-bad\",\"prompt_cache_likely_expired\":true,\"estimated_cache_write_usd\":$bad}"
    [ "$?" -eq 0 ]
    run python3 - "$RUN_OUTPUT_FILE" <<'PY'
import json, sys

d = json.load(open(sys.argv[1]))
msg = d.get("systemMessage", "")
assert "Prompt cache likely expired; the next turn rebuilds it." in msg, msg
assert "$" not in msg, msg
PY
    [ "$status" -eq 0 ]
  done
}

@test "resume: a Codex payload without the Claude fields stays silent" {
  export RIG_AGENT=codex
  run_hook_exec "session-start.sh" '{"source":"resume","session_id":"resume-cost-5"}'
  [ "$?" -eq 0 ]
  run python3 - "$RUN_OUTPUT_FILE" <<'PY'
import json, sys

d = json.load(open(sys.argv[1]))
assert "systemMessage" not in d, d
PY
  [ "$status" -eq 0 ]
}

@test "resume: a missing snapshot suppresses the snapshot and cost line but not tips" {
  rm -f "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  run_hook_exec "session-start.sh" '{"source":"resume","session_id":"resume-cost-6","context_tokens":120000,"prompt_cache_likely_expired":true,"estimated_cache_write_usd":0.42}'
  [ "$?" -eq 0 ]
  run python3 - "$RUN_OUTPUT_FILE" <<'PY'
import json, sys

d = json.load(open(sys.argv[1]))
assert "systemMessage" not in d, d
ctx = d["hookSpecificOutput"]["additionalContext"]
assert "Prompt cache" not in ctx, ctx
assert "Context Snapshot" not in ctx, ctx
PY
  [ "$status" -eq 0 ]
}

# ── stop.sh ──────────────────────────────────────────────────────────────────

@test "stop: appends session-end marker with sid:UUID when UUID file present" {
  echo "abc12345" > "$TEST_UUID_FILE"
  printf '## 2026-06-20 — entry\n' > "$RIG_DIR/memory/PROGRESS.md"

  run_hook_exec "stop.sh" '{}'

  grep -q "<!-- session-end.*sid:abc12345 -->" "$RIG_DIR/memory/PROGRESS.md"
}

@test "stop: appends plain marker when UUID file absent (backward compat)" {
  rm -f "$TEST_UUID_FILE"
  printf '## 2026-06-20 — entry\n' > "$RIG_DIR/memory/PROGRESS.md"

  run_hook_exec "stop.sh" '{}'

  grep -q "<!-- session-end" "$RIG_DIR/memory/PROGRESS.md"
  if grep -q "sid:" "$RIG_DIR/memory/PROGRESS.md"; then return 1; fi
}

@test "stop: idempotent — does not double-append marker" {
  echo "abc12345" > "$TEST_UUID_FILE"
  printf "\n<!-- session-end 2026-06-20 09:00 sid:abc12345 -->\n" \
    > "$RIG_DIR/memory/PROGRESS.md"

  run_hook_exec "stop.sh" '{}'

  COUNT=$(grep -c "<!-- session-end" "$RIG_DIR/memory/PROGRESS.md")
  [ "$COUNT" -eq 1 ]
}

# ── stop.sh (SessionEnd events) ──────────────────────────────────────────────
# stop.sh now handles both Stop (per-turn) and SessionEnd (true termination).
# SessionEnd payloads carry source=logout|prompt_input_exit|clear|resume.

@test "session-end: logout marks session file ended-no-wrap" {
  python3 -c "
import json
with open('$TEST_SESSION_FILE', 'w') as f:
    json.dump({'anchor':'abc12345','pid':$$,'status':'active',
               'tentative_name':None,'final_name':None,
               'started_at':'2026-06-20T09:00:00','branch':'main'}, f)
"
  # Need unexpanded stubs so .wrap-needed gets written (which drives checkpoint)
  echo "## stub <!-- Auto-logged by post-tool hook -->" > "$RIG_DIR/memory/PROGRESS.md"

  run_hook_exec "stop.sh" '{"source":"logout"}'

  STATUS=$(python3 -c "import json; print(json.load(open('$TEST_SESSION_FILE')).get('status',''))")
  [ "$STATUS" = "ended-no-wrap" ]
}

@test "session-end: logout cleans /tmp UUID sentinel" {
  echo "abc12345" > "$TEST_UUID_FILE"
  echo "## stub <!-- Auto-logged by post-tool hook -->" > "$RIG_DIR/memory/PROGRESS.md"

  run_hook_exec "stop.sh" '{"source":"logout"}'

  [ ! -f "$TEST_UUID_FILE" ]
}

@test "session-end: existing snapshot survives and wrap is requested" {
  echo "abc12345" > "$TEST_UUID_FILE"
  echo "## stub <!-- Auto-logged by post-tool hook -->" > "$RIG_DIR/memory/PROGRESS.md"
  before=$(cksum "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md")

  run_hook_exec "stop.sh" '{"source":"logout"}'

  [ "$before" = "$(cksum "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md")" ]
  [ -f "$RIG_DIR/memory/.wrap-needed" ]
}

@test "session-end: new post-commit stub requests wrap" {
  echo "## stub <!-- Auto-logged by post-commit hook -->" > "$RIG_DIR/memory/PROGRESS.md"
  run_hook_exec "stop.sh" '{"source":"logout"}'
  [ -f "$RIG_DIR/memory/.wrap-needed" ]
}

@test "session-end: missing snapshot gets minimal checkpoint with Session anchor field" {
  cp "$(pwd)/templates/project/bin/rig-snapshot.py" "$REPO/bin/rig-snapshot.py"
  rm "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  echo "abc12345" > "$TEST_UUID_FILE"
  echo "## stub <!-- Auto-logged by post-tool hook -->" > "$RIG_DIR/memory/PROGRESS.md"

  run_hook_exec "stop.sh" '{"source":"logout"}'

  [ -f "$RIG_DIR/memory/.wrap-needed" ]
  grep -q "\*\*Session anchor:\*\*" "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  if grep -q "\*\*Session name:\*\*" "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"; then
    return 1
  fi
}

@test "session-end: Codex minimal checkpoint names \$rig-session-end, never /rig-session-end" {
  cp "$(pwd)/templates/project/bin/rig-snapshot.py" "$REPO/bin/rig-snapshot.py"
  rm "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  echo "## stub <!-- Auto-logged by post-tool hook -->" > "$RIG_DIR/memory/PROGRESS.md"
  export RIG_AGENT=codex

  run_hook_exec "stop.sh" '{"source":"logout"}'

  grep -Fq 'Run `$rig-session-end` to capture full context.' "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  run grep -F '/rig-session-end' "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  [ "$status" -ne 0 ]
}

@test "session-end: Claude minimal checkpoint still names /rig-session-end" {
  cp "$(pwd)/templates/project/bin/rig-snapshot.py" "$REPO/bin/rig-snapshot.py"
  rm "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  echo "## stub <!-- Auto-logged by post-tool hook -->" > "$RIG_DIR/memory/PROGRESS.md"

  run_hook_exec "stop.sh" '{"source":"logout"}'

  grep -Fq 'Run `/rig-session-end` to capture full context.' "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
}

@test "session-end: clear does not set .wrap-needed" {
  echo "## stub <!-- Auto-logged by post-tool hook -->" > "$RIG_DIR/memory/PROGRESS.md"

  run_hook_exec "stop.sh" '{"source":"clear"}'

  [ ! -f "$RIG_DIR/memory/.wrap-needed" ]
}

# ── pre-compact.sh ───────────────────────────────────────────────────────────

@test "pre-compact: writes Session anchor and tentative name from session file" {
  python3 -c "
import json
with open('$TEST_SESSION_FILE', 'w') as f:
    json.dump({'anchor':'compuuid','pid':$$,'status':'active',
               'tentative_name':'feat phase2 [tentative]','final_name':None,
               'started_at':'2026-06-20T09:00:00','branch':'main'}, f)
"
  run_hook_exec "pre-compact.sh" '{}'

  CKPT="$RIG_DIR/memory/.compact-checkpoint-compuuid.md"
  [ -f "$CKPT" ]
  grep -q "\*\*Session anchor:\*\* compuuid" "$CKPT"
  grep -q "\*\*Session tentative name:\*\* feat phase2" "$CKPT"
  if grep -q "\*\*Session name:\*\*" "$CKPT"; then
    return 1
  fi
}

@test "pre-compact: uses none for anchor when no session file exists" {
  rm -f "$TEST_SESSION_FILE"

  run_hook_exec "pre-compact.sh" '{}'

  CKPT="$RIG_DIR/memory/.compact-checkpoint-$$.md"
  [ -f "$CKPT" ]
  grep -q "\*\*Session anchor:\*\* none" "$CKPT"
}

@test "pre-compact: emits plain-text summary instructions with Session anchor" {
  run_hook_exec "pre-compact.sh" '{}'
  # PreCompact discards systemMessage; plain stdout is the summary channel (#901).
  hook_output | grep -Fq 'Preserve this handoff context in the compaction summary'
  hook_output | grep -Fq 'Session anchor'
  if hook_output | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; then
    echo "pre-compact emitted JSON, which PreCompact reads as summary instructions" >&2
    return 1
  fi
}

@test "session-start: prunes compact checkpoints older than 1 day on startup" {
  STALE_CKPT="$RIG_DIR/memory/.compact-checkpoint-stale99.md"
  echo "# stale checkpoint" > "$STALE_CKPT"
  # Set mtime to 50 hours ago. find -mtime +1 uses integer division (age_seconds/86400 > 1),
  # so 25h would give 1 > 1 = false. 50h gives 180000/86400 = 2 > 1 = true.
  python3 -c "import os, time; os.utime('$STALE_CKPT', (time.time()-180000, time.time()-180000))"

  run_hook_exec "session-start.sh" '{"source":"startup"}'

  [ ! -f "$STALE_CKPT" ]
}

@test "session-start: does not prune compact checkpoints younger than 1 day on startup" {
  FRESH_CKPT="$RIG_DIR/memory/.compact-checkpoint-fresh99.md"
  echo "# fresh checkpoint" > "$FRESH_CKPT"
  # mtime is now — well within 1 day

  run_hook_exec "session-start.sh" '{"source":"startup"}'

  [ -f "$FRESH_CKPT" ]
}

# ── Feature discovery tips ────────────────────────────────────────────────────

@test "tips: opt-out sentinel suppresses all tips" {
  # Create conditions that would normally fire multiple tips
  git -C "$REPO" commit --allow-empty -m "first commit" -q
  touch "$RIG_DIR/memory/.rig-tips-disabled"

  run_hook_exec "session-start.sh" '{"source":"startup"}'

  # additionalContext must not contain any "Tip:" prefix
  hook_output | python3 -c "
import json, sys
d = json.load(sys.stdin)
ctx = d['hookSpecificOutput']['additionalContext']
assert 'Tip:' not in ctx, f'found Tip: in context with opt-out enabled: {ctx[:200]}'
"
}

@test "tips: session-name tip fires once and not again" {
  git -C "$REPO" commit --allow-empty -m "first commit" -q

  # First startup — tip should appear and sentinel should be created
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  hook_output | python3 -c "
import json, sys
d = json.load(sys.stdin)
ctx = d['hookSpecificOutput']['additionalContext']
assert '/rig-session-name' in ctx, f'/rig-session-name tip missing on first run: {ctx[:300]}'
"
  [ -f "$RIG_DIR/memory/tips/.tip-session-name-shown" ]

  # Second startup — tip must not repeat
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  hook_output | python3 -c "
import json, sys
d = json.load(sys.stdin)
ctx = d['hookSpecificOutput']['additionalContext']
assert '/rig-session-name' not in ctx, f'/rig-session-name tip repeated on second run: {ctx[:300]}'
"
}

@test "tips: fewer-prompts sentinel does not change the emitted tip context" {
  local baseline with_sentinel
  git -C "$REPO" commit --allow-empty -m "first commit" -q

  # Behavioural replacement for the old absence check (#732): run with and
  # without the sentinel and require identical output. The baseline assertion
  # proves a tip is really emitted, so this cannot pass by emitting nothing.
  rm -rf "$RIG_DIR/memory/tips"
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  baseline="$(tip_context)"
  [ -n "$baseline" ]
  case "$baseline" in
    *'Rig tip ('*) ;;
    *) echo "no tip emitted before the sentinel: $baseline"; return 1 ;;
  esac

  touch "$RIG_DIR/memory/.fewer-prompts-enabled"
  rm -rf "$RIG_DIR/memory/tips"
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  with_sentinel="$(tip_context)"

  [ "$with_sentinel" = "$baseline" ]
}

@test "tips: sprint tip fires when 3+ distinct issue refs in PROGRESS.md" {
  git -C "$REPO" commit --allow-empty -m "first commit" -q
  # Write PROGRESS.md with 3 distinct issue refs
  printf '## 2026-06-21 — work\n[#1] [#2] [#3]\n' > "$RIG_DIR/memory/PROGRESS.md"

  run_hook_exec "session-start.sh" '{"source":"startup"}'

  hook_output | python3 -c "
import json, sys
d = json.load(sys.stdin)
ctx = d['hookSpecificOutput']['additionalContext']
assert '/rig-sprint' in ctx, f'/rig-sprint tip not fired with 3+ issue refs: {ctx[:300]}'
"
  [ -f "$RIG_DIR/memory/tips/.tip-sprint-shown" ]
}

# ── #1076: tips are independent of the snapshot, and delivery precedes marking ─

@test "tips: no snapshot still emits a tip and suppresses only the snapshot block" {
  rm -f "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF

  run_hook_exec "session-start.sh" '{"source":"startup"}'

  hook_output | python3 -c "
import json, sys
d = json.load(sys.stdin)
ctx = d['hookSpecificOutput']['additionalContext']
assert 'Rig tip (' in ctx, f'tip missing without a snapshot: {ctx[:300]}'
assert 'Context Snapshot' not in ctx
"
  [ -f "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]
}

@test "tips: a failed emit spends no sentinel" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  local real_python fail_dir infile
  real_python=$(command -v python3)
  fail_dir="$TMPDIR/failpy"
  mkdir -p "$fail_dir"
  cat > "$fail_dir/python3" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  case "\$arg" in *additionalContext*|*hookSpecificOutput*) exit 1 ;; esac
done
exec "$real_python" "\$@"
EOF
  chmod +x "$fail_dir/python3"
  infile=$(mktemp)
  printf '%s' '{"source":"startup"}' > "$infile"
  (cd "$REPO" && PATH="$fail_dir:$PATH" RIG_SESSION_PID="$$" \
    exec bash "$HOOK_DIR/session-start.sh" < "$infile" > "$RUN_OUTPUT_FILE") 2>/dev/null
  rm -f "$infile"

  [ ! -s "$RUN_OUTPUT_FILE" ]
  compgen -G "$RIG_DIR/memory/tips/.tip-*-shown" >/dev/null && {
    echo "a failed emit spent a sentinel"
    return 1
  }
  return 0
}

# ── #1074: the session-start voice line ──────────────────────────────────────

# Install the canonical CLI into this project's bin and point state at an
# isolated file, so a developer's real machine-wide vibe never leaks in.
install_vibe_cli() {
  cp "$BATS_TEST_DIRNAME/../templates/global/bin/rig-vibe" "$REPO/bin/rig-vibe"
  chmod +x "$REPO/bin/rig-vibe"
  export RIG_VIBE_FILE="$TMPDIR/vibe.json"
}

write_vibe() {
  printf '{"schema_version":1,"name":"%s","intensity":"%s","set_at":"2026-12-11T00:00:00Z","source":"rig-vibe"}\n' \
    "$1" "$2" > "$RIG_VIBE_FILE"
}

voice_line_count() {
  tip_context | grep -c 'Rig voice:' || true
}

@test "vibe: default and neutral states inject no voice line" {
  install_vibe_cli
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  [ "$(voice_line_count)" -eq 0 ]
  if tip_context | grep -Fq 'Rig voice:'; then return 1; fi

  write_vibe neutral normal
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  [ "$(voice_line_count)" -eq 0 ]

  # An explicitly written Avery/normal is still the shipped voice.
  write_vibe avery normal
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  [ "$(voice_line_count)" -eq 0 ]
}

@test "vibe: joe injects exactly one line naming the cast and intensity" {
  install_vibe_cli
  write_vibe joe normal

  run_hook_exec "session-start.sh" '{"source":"startup"}'

  [ "$(voice_line_count)" -eq 1 ]
  tip_context | grep -Fq 'Rig voice: joe (normal). Plumber who has seen every weird pipe'
  tip_context | grep -Fq 'At most one aside.'
  tip_context | grep -Fq 'Narration only; errors, gates, and technical output never change.'

  write_vibe joe low
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  [ "$(voice_line_count)" -eq 1 ]
  tip_context | grep -Fq 'Keep it to an opening clause.'
}

@test "vibe: a missing CLI or unreadable state injects no line and stays silent" {
  # Non-default state on disk, but no rig-vibe CLI in any installed root. The
  # global roots are redirected so a developer's own install cannot answer.
  export RIG_VIBE_FILE="$TMPDIR/vibe.json"
  export CLAUDE_CONFIG_DIR="$TMPDIR/no-claude" CODEX_HOME="$TMPDIR/no-codex"
  write_vibe joe normal
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  [ "$?" -eq 0 ]
  if tip_context | grep -Fq 'Rig voice:'; then return 1; fi

  # Present CLI, corrupt state: the CLI falls back to the default, so no line.
  unset CLAUDE_CONFIG_DIR CODEX_HOME
  install_vibe_cli
  printf 'not json\n' > "$RIG_VIBE_FILE"
  run_hook_exec "session-start.sh" '{"source":"startup"}'
  [ "$?" -eq 0 ]
  if tip_context | grep -Fq 'Rig voice:'; then return 1; fi
}

# ── #1074 revision: mid-session switching through prompt-submit ─────────────

write_vibe_epoch() {
  printf '{"schema_version":1,"name":"%s","intensity":"%s","epoch":%s,"set_at":"2026-12-13T00:00:00Z","source":"rig-vibe"}\n' \
    "$1" "$2" "$3" > "$RIG_VIBE_FILE"
}

vibe_cli() {
  "$REPO/bin/rig-vibe" "$@"
}

run_prompt_submit() {
  local payload
  # No inline brace expansion in a default value: bash ends `"${1:-{...}}"` at
  # the first `}`, which appended a stray brace to every supplied payload.
  if [ "$#" -gt 0 ]; then
    payload="$1"
  else
    payload='{"hook_event_name":"UserPromptSubmit"}'
  fi
  local infile
  infile=$(mktemp)
  printf '%s' "$payload" > "$infile"
  (cd "$REPO" && exec bash "$HOOK_DIR/prompt-submit.sh" < "$infile" > "$RUN_OUTPUT_FILE" 2>"$TMPDIR/prompt.err")
  VIBE_PROMPT_STATUS=$?
  rm -f "$infile"
}

# prompt-submit emits the plain `additionalContext` shape; session-start emits
# the `hookSpecificOutput` shape. Read either without changing tip_context.
prompt_context() {
  python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
value = d.get('additionalContext')
if value is None:
    value = d['hookSpecificOutput']['additionalContext']
print(value)
" "$RUN_OUTPUT_FILE" 2>/dev/null || true
}

prompt_voice_line_count() {
  prompt_context | grep -c 'Rig voice:' || true
}

@test "vibe: an epoch bump injects exactly one new line and an unchanged epoch none" {
  install_vibe_cli
  write_vibe_epoch joe normal 1

  # First prompt after a start that never recorded a revision: one line.
  run_prompt_submit
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  [ "$(prompt_voice_line_count)" -eq 1 ]
  prompt_context | grep -Fq 'Rig voice: joe (normal). Plumber who has seen every weird pipe'

  # Same revision: silence, not repetition.
  run_prompt_submit
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  [ "$(prompt_voice_line_count)" -eq 0 ]

  # A CLI write bumps the revision: exactly one new line for the new voice.
  vibe_cli set mika --json >/dev/null
  [ "$(grep -o '"epoch":[0-9]*' "$RIG_VIBE_FILE")" = '"epoch":2' ]
  run_prompt_submit
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  [ "$(prompt_voice_line_count)" -eq 1 ]
  prompt_context | grep -Fq 'Rig voice: mika (normal). Hype coach and wingman'
  prompt_context | grep -Fq 'At most one aside.'

  # And it stays silent until the next switch.
  run_prompt_submit
  [ "$(prompt_voice_line_count)" -eq 0 ]

  # A second switch is noticed for the same session.
  vibe_cli intensity low >/dev/null
  run_prompt_submit
  [ "$(prompt_voice_line_count)" -eq 1 ]
  prompt_context | grep -Fq 'Rig voice: mika (low).'
  prompt_context | grep -Fq 'Keep it to an opening clause.'
}

@test "vibe: a switch to neutral or the shipped default clears with one line" {
  install_vibe_cli
  write_vibe_epoch wren normal 1
  run_prompt_submit
  [ "$(prompt_voice_line_count)" -eq 1 ]

  vibe_cli off >/dev/null
  run_prompt_submit
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  [ "$(prompt_voice_line_count)" -eq 1 ]
  prompt_context | grep -Fq 'Rig voice: neutral (plain). Narrate plainly from here'
  run_prompt_submit
  [ "$(prompt_voice_line_count)" -eq 0 ]

  vibe_cli reset >/dev/null
  [ ! -e "$RIG_VIBE_FILE" ]
  run_prompt_submit
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  [ "$(prompt_voice_line_count)" -eq 1 ]
  prompt_context | grep -Fq 'Rig voice: avery (normal). Shipped default voice restored'
  run_prompt_submit
  [ "$(prompt_voice_line_count)" -eq 0 ]
}

@test "#1110: clear records the active voice revision so the next prompt does not repeat it" {
  install_vibe_cli
  write_vibe_epoch wren normal 2
  printf '%s\n' '1:mika:normal' > "$RIG_DIR/memory/sessions/.vibe-epoch-$$"

  run_hook_exec "session-start.sh" '{"source":"clear"}'
  [ "$(voice_line_count)" -eq 1 ]
  tip_context | grep -Fq 'Rig voice: wren (normal).'
  [ "$(cat "$RIG_DIR/memory/sessions/.vibe-epoch-$$")" = '2:wren:normal' ]

  run_prompt_submit
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  [ "$(prompt_voice_line_count)" -eq 0 ]
}

@test "vibe: the last-emitted revision is per session, not machine-wide" {
  install_vibe_cli
  write_vibe_epoch bea normal 1
  # Another session already received this revision.
  printf '%s\n' '1:bea:normal' > "$RIG_DIR/memory/sessions/.vibe-epoch-othersession"
  run_prompt_submit
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  [ "$(prompt_voice_line_count)" -eq 1 ]
  prompt_context | grep -Fq 'Rig voice: bea (normal).'
  # This session's own marker now exists and suppresses the repeat.
  [ -f "$RIG_DIR/memory/sessions/.vibe-epoch-$$" ]
  run_prompt_submit
  [ "$(prompt_voice_line_count)" -eq 0 ]
  # The other session's position is untouched.
  [ "$(cat "$RIG_DIR/memory/sessions/.vibe-epoch-othersession")" = '1:bea:normal' ]
}

@test "vibe: a native session id keys the marker by anchor, not PPID" {
  install_vibe_cli
  write_vibe_epoch wren normal 1
  run_prompt_submit '{"hook_event_name":"UserPromptSubmit","session_id":"native-anchor-1"}'
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  [ "$(prompt_voice_line_count)" -eq 1 ]
  prompt_context | grep -Fq 'Rig voice: wren (normal).'

  local anchor
  anchor=$("$REPO/bin/rig" session resolve --agent claude --native-session-id native-anchor-1 --json 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("anchor") or "")')
  [ -n "$anchor" ]
  local key
  key=$(printf '%s' "$anchor" | tr -c 'A-Za-z0-9._-' '_')
  [ -f "$RIG_DIR/memory/sessions/.vibe-epoch-$key" ]
  [ ! -f "$RIG_DIR/memory/sessions/.vibe-epoch-$$" ]

  # The same native id at the same revision is silent through the anchor key.
  run_prompt_submit '{"hook_event_name":"UserPromptSubmit","session_id":"native-anchor-1"}'
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  [ "$(prompt_voice_line_count)" -eq 0 ]
}

@test "vibe: a corrupt, oversized, or symlinked state stays silent and exits 0" {
  install_vibe_cli
  printf 'not json\n' > "$RIG_VIBE_FILE"
  run_prompt_submit
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  if prompt_context | grep -Fq 'not json'; then return 1; fi

  rm -f "$RIG_VIBE_FILE"
  python3 -c 'print("{\"schema_version\":1,\"name\":\"" + "a" * 5000 + "\"}")' > "$RIG_VIBE_FILE"
  run_prompt_submit
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  if prompt_context | grep -Fq 'Rig voice: aaa'; then return 1; fi

  rm -f "$RIG_VIBE_FILE"
  local target="$TMPDIR/target.json"
  printf '%s' '{"schema_version":1,"name":"joe","intensity":"normal","epoch":9,"set_at":"2026-12-13T00:00:00Z","source":"rig-vibe"}' > "$target"
  ln -s "$target" "$RIG_VIBE_FILE"
  run_prompt_submit
  [ "$VIBE_PROMPT_STATUS" -eq 0 ]
  if prompt_context | grep -Fq 'Rig voice: joe'; then return 1; fi
  [ -L "$RIG_VIBE_FILE" ]
}

# ── #1175: activity refresh (session touch) ──────────────────────────────────

bind_touch_session() {
  "$REPO/bin/rig" session bind --agent "$1" --native-session-id "$2" --source startup --json
}

session_field() {
  printf '%s' "$1" | python3 -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$2"
}

age_session_file() {
  local file="$1"
  FILE="$file" python3 - <<'PY'
import json, os
path = os.environ["FILE"]
data = json.load(open(path))
old = "2020-01-02T03:04:05+00:00"
data["created_at"] = old
data["updated_at"] = old
data["lifecycle"]["last_event_at"] = old
json.dump(data, open(path, "w"), indent=2)
open(path, "a").write("\n")
PY
}

session_identity_snapshot() {
  local file="$1"
  FILE="$file" python3 - <<'PY'
import json, os
data = json.load(open(os.environ["FILE"]))
snapshot = {
    "anchor": data.get("anchor"),
    "agent": data.get("agent"),
    "native": data.get("native"),
    "project": data.get("project"),
    "created_at": data.get("created_at"),
    "names": data.get("names"),
    "lineage": data.get("lineage"),
    "flags": data.get("flags"),
}
print(json.dumps(snapshot, sort_keys=True))
PY
}

mutate_touch_record() {
  local file="$1" case_name="$2"
  FILE="$file" MUTATION="$case_name" python3 - <<'PY'
import json, os
path = os.environ["FILE"]
data = json.load(open(path))
name = os.environ["MUTATION"]
if name == "revision_string":
    data["revision"] = "oops"
elif name == "revision_bool":
    data["revision"] = True
elif name == "missing_root":
    data["project"].pop("root_realpath", None)
elif name == "relative_root":
    data["project"]["root_realpath"] = "relative/root"
elif name == "bad_identity":
    data["project"]["identity"] = "not-a-64-hex-identity"
elif name == "identity_null":
    data["project"]["identity"] = None
elif name == "bad_lifecycle_state":
    data["lifecycle"]["state"] = "bogus"
elif name == "lifecycle_null":
    data["lifecycle"]["state"] = None
elif name == "runtime_string":
    data["runtime"] = "bad"
elif name == "names_bad_field":
    data.setdefault("names", {})["final"] = 5
elif name == "lineage_bad_field":
    data.setdefault("lineage", {})["parent_anchor"] = 5
elif name == "anchor_bad":
    data["anchor"] = "bad anchor!"
elif name == "native_nonstring":
    data["native"]["session_id"] = 123
elif name == "native_short":
    data["native"]["session_id"] = "abc"
elif name == "native_long":
    data["native"]["session_id"] = "n" * 300
else:
    raise SystemExit("unknown mutation " + name)
json.dump(data, open(path, "w"), indent=2)
open(path, "a").write("\n")
PY
}

@test "#1175: session touch refreshes updated_at and last_event_at for the exact active record" {
  local bound file anchor before rev
  bound=$(bind_touch_session claude touch-exact-1175)
  file=$(session_field "$bound" session_file)
  anchor=$(session_field "$bound" anchor)
  run env RIG_SESSION_FILE="$file" "$REPO/bin/rig" session-name set --final --json 'touch name'
  [ "$status" -eq 0 ]
  age_session_file "$file"
  before=$(session_identity_snapshot "$file")
  rev=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' "$file")

  run "$REPO/bin/rig" session touch --agent claude --native-session-id touch-exact-1175 --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c '
import datetime, json, sys
data = json.load(sys.stdin)
assert data["ok"] is True, data
assert data["anchor"], data
stamp = data["updated_at"]
parsed = datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00"))
if parsed.tzinfo is None:
    parsed = parsed.replace(tzinfo=datetime.timezone.utc)
now = datetime.datetime.now(datetime.timezone.utc)
assert abs((now - parsed).total_seconds()) < 300, stamp
'

  [ "$(session_identity_snapshot "$file")" = "$before" ]
  FILE="$file" ANCHOR="$anchor" REV="$rev" python3 - <<'PY'
import json, os
data = json.load(open(os.environ["FILE"]))
assert data["anchor"] == os.environ["ANCHOR"]
assert data["updated_at"] != "2020-01-02T03:04:05+00:00", data["updated_at"]
assert data["lifecycle"]["last_event_at"] == data["updated_at"], data["lifecycle"]
assert data["lifecycle"]["state"] == "active"
assert data["revision"] == int(os.environ["REV"]) + 1
PY
}

@test "#1175: session touch refuses ended, done, malformed, missing, and invalid input without writing" {
  local bound file anchor before
  # Missing native binding.
  run "$REPO/bin/rig" session touch --agent claude --native-session-id touch-missing-1175 --json
  [ "$status" -eq 1 ]
  [[ "$output" == *'"reason": "not_found"'* ]] || return 1
  # Invalid input and malformed OpenCode native ID.
  run "$REPO/bin/rig" session touch --agent claude --json
  [ "$status" -eq 3 ]
  run "$REPO/bin/rig" session touch --agent opencode --native-session-id not-a-slug --json
  [ "$status" -eq 3 ]

  # Ended record refusal with no write.
  bound=$(bind_touch_session codex touch-ended-1175)
  file=$(session_field "$bound" session_file)
  SESSION_F="$file" python3 -c 'import json,os; p=os.environ["SESSION_F"]; d=json.load(open(p)); d["lifecycle"]["state"]="inactive"; json.dump(d,open(p,"w"),indent=2)'
  before=$(cksum "$file")
  run "$REPO/bin/rig" session touch --agent codex --native-session-id touch-ended-1175 --json
  [ "$status" -eq 3 ]
  [[ "$output" == *'"reason": "ended_record"'* && "$output" == *'"no_write": true'* ]] || return 1
  [ "$before" = "$(cksum "$file")" ]

  # Completed record moved to done/ is refused too.
  bound=$(bind_touch_session claude touch-done-1175)
  file=$(session_field "$bound" session_file)
  run env RIG_SESSION_FILE="$file" "$REPO/bin/rig" session-name set --final --complete --json 'done touch'
  [ "$status" -eq 0 ]
  run "$REPO/bin/rig" session touch --agent claude --native-session-id touch-done-1175 --json
  [ "$status" -eq 3 ]
  [[ "$output" == *'"reason": "ended_record"'* ]] || return 1

  # A malformed record in the store makes resolution refuse without a write.
  bound=$(bind_touch_session claude touch-malformed-1175)
  file=$(session_field "$bound" session_file)
  before=$(cksum "$file")
  printf '{broken\n' > "$RIG_DIR/memory/sessions/session-broken-1175.json"
  run "$REPO/bin/rig" session touch --agent claude --native-session-id touch-malformed-1175 --json
  [ "$status" -eq 4 ]
  [[ "$output" == *'"reason": "malformed_record"'* ]] || return 1
  [ "$before" = "$(cksum "$file")" ]
  [ "$(cat "$RIG_DIR/memory/sessions/session-broken-1175.json")" = '{broken' ]
}

@test "#1175: session touch validates the record schema before writing" {
  local case_name agent native touch_native bound file before
  while IFS='|' read -r case_name agent native touch_native; do
    [ -n "$case_name" ] || continue
    if [ "$touch_native" = "LONG_NATIVE_300" ]; then
      touch_native=$(python3 -c 'print("n" * 300)')
    fi
    bound=$(bind_touch_session "$agent" "$native")
    file=$(session_field "$bound" session_file)
    cp "$file" "$TMPDIR/mutate-orig.json"
    mutate_touch_record "$file" "$case_name"
    before=$(cksum "$file")
    run "$REPO/bin/rig" session touch --agent "$agent" --native-session-id "$touch_native" --json
    if [ "$status" -ne 4 ]; then
      echo "case $case_name exited $status: $output" >&3
      return 1
    fi
    printf '%s' "$output" | python3 -c '
import json, sys
data = json.load(sys.stdin)
assert data == {"ok": False, "reason": "malformed_record", "no_write": True}, data
'
    if [[ "$output" == *Traceback* ]]; then return 1; fi
    [ "$before" = "$(cksum "$file")" ]
    cp "$TMPDIR/mutate-orig.json" "$file"
  done <<'EOF'
revision_string|claude|touch-bad-revision-string-1175|touch-bad-revision-string-1175
revision_bool|claude|touch-bad-revision-bool-1175|touch-bad-revision-bool-1175
missing_root|claude|touch-bad-root-1175|touch-bad-root-1175
relative_root|claude|touch-bad-relroot-1175|touch-bad-relroot-1175
bad_identity|claude|touch-bad-identity-1175|touch-bad-identity-1175
identity_null|claude|touch-null-identity-1175|touch-null-identity-1175
bad_lifecycle_state|claude|touch-bad-state-1175|touch-bad-state-1175
lifecycle_null|claude|touch-null-state-1175|touch-null-state-1175
runtime_string|claude|touch-bad-runtime-1175|touch-bad-runtime-1175
names_bad_field|claude|touch-bad-names-1175|touch-bad-names-1175
lineage_bad_field|claude|touch-bad-lineage-1175|touch-bad-lineage-1175
anchor_bad|claude|touch-bad-anchor-1175|touch-bad-anchor-1175
native_nonstring|claude|touch-bad-native-type-1175|touch-bad-native-type-1175
native_short|claude|touch-bad-native-short-1175|abc
native_long|claude|touch-bad-native-long-1175|LONG_NATIVE_300
EOF
}

@test "#1175: Claude and Codex prompt-submit refresh updated_at after existing resolution" {
  local agent bound file infile status
  for agent in claude codex; do
    bound=$(bind_touch_session "$agent" "touch-prompt-$agent")
    file=$(session_field "$bound" session_file)
    age_session_file "$file"
    infile=$(mktemp)
    python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"UserPromptSubmit","session_id":sys.argv[1],"prompt":"continue"}))' "touch-prompt-$agent" > "$infile"
    (cd "$REPO" && exec env RIG_AGENT="$agent" bash "$HOOK_DIR/prompt-submit.sh" < "$infile" > "$RUN_OUTPUT_FILE" 2>"$TMPDIR/prompt.err")
    status=$?
    rm -f "$infile"
    [ "$status" -eq 0 ]
    FILE="$file" python3 - <<'PY'
import json, os
data = json.load(open(os.environ["FILE"]))
assert data["updated_at"] != "2020-01-02T03:04:05+00:00", data["updated_at"]
assert data["lifecycle"]["last_event_at"] == data["updated_at"], data["lifecycle"]
assert data["lifecycle"]["state"] == "active"
PY
  done
}

@test "#1175: a failing touch never breaks prompt-submit" {
  local bound file before attempted infile status
  bound=$(bind_touch_session codex touch-fail-1175)
  file=$(session_field "$bound" session_file)
  age_session_file "$file"
  before=$(cksum "$file")
  attempted="$REPO/touch-attempted"
  printf 'unscoped_legacy=test\n' > "$RIG_DIR/memory/.wrap-needed"
  cp "$REPO/bin/rig" "$REPO/bin/rig-real"
  cat > "$REPO/bin/rig" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == session && "${2:-}" == touch ]]; then
  printf 'attempted\n' > "$(dirname "$0")/../touch-attempted"
  exit 9
fi
exec "$(dirname "$0")/rig-real" "$@"
SH
  chmod +x "$REPO/bin/rig"
  payload='{"hook_event_name":"UserPromptSubmit","session_id":"touch-fail-1175","prompt":"continue"}'
  infile=$(mktemp)
  printf '%s' "$payload" > "$infile"
  # Run under errexit: without the hook's guarded call, a nonzero touch would
  # abort here instead of continuing to the wrap reminder.
  (cd "$REPO" && exec env RIG_AGENT=codex bash -e "$HOOK_DIR/prompt-submit.sh" < "$infile" > "$RUN_OUTPUT_FILE" 2>"$TMPDIR/prompt.err")
  status=$?
  rm -f "$infile"
  [ "$status" -eq 0 ]
  [ -f "$attempted" ]
  [ "$before" = "$(cksum "$file")" ]
  grep -Fq 'without running $rig-session-end' "$RUN_OUTPUT_FILE"
}

@test "#1175: OpenCode touches activity on every prompt admission including already-bound sessions" {
  command -v node >/dev/null || skip "node is required for the OpenCode prompt-touch test"
  local project plugin core
  project="$BATS_TEST_TMPDIR/oc-touch"
  plugin="$BATS_TEST_DIRNAME/../templates/project/.opencode/plugins/rig-session.ts"
  core="$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-session/core.mjs"
  mkdir -p "$project/bin" "$project/.rig/memory/sessions"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$project/bin/rig-real"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$project/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-session-resolve.py" "$project/bin/rig-session-resolve.py"
  cat > "$project/bin/rig" <<'SH'
#!/usr/bin/env bash
printf '%s %s\n' "${1:-}" "${2:-}" >> "$(dirname "$0")/../rig-calls.log"
exec "$(dirname "$0")/rig-real" "$@"
SH
  chmod +x "$project/bin/rig" "$project/bin/rig-real"
  git -C "$project" init -q
  git -C "$project" config user.email test@example.com
  git -C "$project" config user.name Test
  git -C "$project" commit --allow-empty -q -m initial
  if ! node --input-type=module - "$plugin" >/dev/null 2>&1 <<'JS'
import { pathToFileURL } from "node:url"
const plugin = await import(pathToFileURL(process.argv[2]).href)
if (!plugin.default) process.exit(1)
JS
  then
    skip "node cannot import TypeScript plugin sources"
  fi
  run node --input-type=module - "$plugin" "$project" <<'JS'
import { readFileSync, readdirSync, writeFileSync } from "node:fs"
import path from "node:path"
import { pathToFileURL } from "node:url"
const pluginPath = process.argv[2]
const project = process.argv[3]
const plugin = (await import(pathToFileURL(pluginPath).href)).default
const handlers = {}
const ctx = {
  location: { directory: project },
  app: { version: "2.4.2" },
  session: {
    get: async () => ({}),
    hook: (name, fn) => { handlers[name] = fn },
  },
}
await plugin.setup(ctx)
if (typeof handlers.prompt !== "function") throw new Error("prompt hook not registered")
const sessionID = "ses_touchmulti12345"
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
async function waitFor(check, label, timeout = 8000) {
  const deadline = Date.now() + timeout
  let lastError = null
  while (Date.now() < deadline) {
    try {
      const value = check()
      if (value) return value
    } catch (error) {
      lastError = error
    }
    await sleep(25)
  }
  throw new Error("timed out waiting for " + label + (lastError ? ": " + lastError : ""))
}
await handlers.prompt({ sessionID })
const dir = path.join(project, ".rig", "memory", "sessions")
const recordName = readdirSync(dir).filter((name) => name.startsWith("session-") && name.endsWith(".json"))[0]
if (!recordName) throw new Error("first prompt did not bind a record")
const recordPath = path.join(dir, recordName)
const readRecord = () => JSON.parse(readFileSync(recordPath, "utf8"))
await waitFor(() => {
  const current = readRecord()
  return current.revision >= 2 ? current : null
}, "first background touch")
let record = readRecord()
const anchor = record.anchor
const revision = record.revision
const old = "2020-01-02T03:04:05+00:00"
record.updated_at = old
record.lifecycle.last_event_at = old
writeFileSync(recordPath, JSON.stringify(record, null, 2) + "\n")
await handlers.prompt({ sessionID })
record = await waitFor(() => {
  const current = readRecord()
  return current.updated_at !== old && current.lifecycle.last_event_at !== old ? current : null
}, "second background touch")
if (record.lifecycle.last_event_at !== record.updated_at) throw new Error("activity timestamps differ")
if (record.anchor !== anchor) throw new Error("anchor changed")
if (record.revision !== revision + 1) throw new Error("revision did not advance once")
const calls = await waitFor(() => {
  const lines = readFileSync(path.join(project, "rig-calls.log"), "utf8").trim().split("\n")
  return lines.filter((line) => line === "session touch").length >= 2 ? lines : null
}, "second touch invocation")
const binds = calls.filter((line) => line === "session bind")
const touches = calls.filter((line) => line === "session touch")
if (binds.length !== 1) throw new Error("bind ran " + binds.length + " times")
if (touches.length !== 2) throw new Error("touch ran " + touches.length + " times")
JS
  [ "$status" -eq 0 ]
}

@test "#1175: OpenCode prompt admission does not wait for a hung touch" {
  command -v node >/dev/null || skip "node is required for the OpenCode non-blocking touch test"
  local project plugin
  project="$BATS_TEST_TMPDIR/oc-touch-hung"
  plugin="$BATS_TEST_DIRNAME/../templates/project/.opencode/plugins/rig-session.ts"
  mkdir -p "$project/bin" "$project/.rig/memory/sessions"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$project/bin/rig-real"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$project/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-session-resolve.py" "$project/bin/rig-session-resolve.py"
  cat > "$project/bin/rig" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == session && "${2:-}" == touch ]]; then
  printf 'touch-start\n' >> "$(dirname "$0")/../touch-starts.log"
  sleep 3
  exit 0
fi
exec "$(dirname "$0")/rig-real" "$@"
SH
  chmod +x "$project/bin/rig" "$project/bin/rig-real"
  git -C "$project" init -q
  git -C "$project" config user.email test@example.com
  git -C "$project" config user.name Test
  git -C "$project" commit --allow-empty -q -m initial
  if ! node --input-type=module - "$plugin" >/dev/null 2>&1 <<'JS'
import { pathToFileURL } from "node:url"
const plugin = await import(pathToFileURL(process.argv[2]).href)
if (!plugin.default) process.exit(1)
JS
  then
    skip "node cannot import TypeScript plugin sources"
  fi
  run node --input-type=module - "$plugin" "$project" <<'JS'
import { existsSync, readFileSync } from "node:fs"
import path from "node:path"
import { pathToFileURL } from "node:url"
const plugin = (await import(pathToFileURL(process.argv[2]).href)).default
const project = process.argv[3]
const handlers = {}
const ctx = {
  location: { directory: project },
  app: { version: "2.4.2" },
  session: {
    get: async () => ({}),
    hook: (name, fn) => { handlers[name] = fn },
  },
}
await plugin.setup(ctx)
const sessionID = "ses_hungtouch123456"
const firstStart = Date.now()
await handlers.prompt({ sessionID })
const firstElapsed = Date.now() - firstStart
if (firstElapsed > 2000) throw new Error("first prompt admission stalled for " + firstElapsed + "ms")
const secondStart = Date.now()
await handlers.prompt({ sessionID })
const secondElapsed = Date.now() - secondStart
if (secondElapsed > 2000) throw new Error("already-bound prompt admission stalled for " + secondElapsed + "ms")
const marker = path.join(project, "touch-starts.log")
const deadline = Date.now() + 3000
while (Date.now() < deadline && !existsSync(marker)) {
  await new Promise((resolve) => setTimeout(resolve, 25))
}
const starts = readFileSync(marker, "utf8").trim().split("\n").filter(Boolean)
if (starts.length < 2) throw new Error("hung touch was not spawned for each admission: " + starts.length)
JS
  [ "$status" -eq 0 ]
}

@test "#1175: refreshed activity removes an active session from the stale sweep window" {
  local bound file anchor
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-session-reap.py" "$REPO/bin/rig-session-reap.py"
  chmod +x "$REPO/bin/rig-session-reap.py"
  bound=$(bind_touch_session opencode ses_touchstale1175)
  file=$(session_field "$bound" session_file)
  anchor=$(session_field "$bound" anchor)
  FILE="$file" python3 - <<'PY'
import datetime as dt, json, os
path = os.environ["FILE"]
data = json.load(open(path))
old = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=40)).isoformat()
data["created_at"] = old
data["updated_at"] = old
data["lifecycle"]["last_event_at"] = old
data["runtime"]["pid"] = 99999999
json.dump(data, open(path, "w"), indent=2)
open(path, "a").write("\n")
PY
  run env -u RIG_SESSION_FILE -u RIG_SESSION_ANCHOR -u OPENCODE_SESSION_ID bash -c 'cd "$1" && bin/rig session reap --older-than 7 --dry-run --json' _ "$REPO"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert any(c["anchor"]==sys.argv[1] for c in d["candidates"]), d' "$anchor"
  run "$REPO/bin/rig" session touch --agent opencode --native-session-id ses_touchstale1175 --json
  [ "$status" -eq 0 ]
  run env -u RIG_SESSION_FILE -u RIG_SESSION_ANCHOR -u OPENCODE_SESSION_ID bash -c 'cd "$1" && bin/rig session reap --older-than 7 --dry-run --json' _ "$REPO"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c '
import json, sys
data = json.load(sys.stdin)
anchor = sys.argv[1]
assert not any(c["anchor"] == anchor for c in data["candidates"]), data
skipped = next(s for s in data["skipped"] if s["anchor"] == anchor)
assert "too_recent" in skipped["skip_reasons"], skipped
' "$anchor"
}

# ── #1236: ended-record rename and chain-complete naming ─────────────────────

@test "#1236: ended-record rename requires explicit anchor/file, updates final/display_title and revision, and never reopens lifecycle" {
  local bound file anchor done_file before revision first_revision rel
  bound=$(bind_touch_session claude ended-rename-1236)
  file=$(session_field "$bound" session_file)
  anchor=$(session_field "$bound" anchor)
  run env RIG_SESSION_FILE="$file" "$REPO/bin/rig" session-name set --final --complete --json 'Ended original'
  [ "$status" -eq 0 ]
  done_file=$(find "$RIG_DIR/memory/sessions/done" -name 'session-*.json' -print | head -1)
  [ -n "$done_file" ]
  [ ! -e "$file" ]

  # Normal session-name set stays active-only for an ended record.
  before=$(cksum "$done_file")
  run env -u RIG_SESSION_FILE CLAUDE_CODE_SESSION_ID=ended-rename-1236 \
    "$REPO/bin/rig" session-name set --final --json 'Must refuse ended'
  [ "$status" -eq 3 ]
  [[ "$output" == *'"reason":"ended_record"'* || "$output" == *'"reason": "ended_record"'* ]] || return 1
  [ "$before" = "$(cksum "$done_file")" ]

  # Explicit anchor edits one ended record without touching lifecycle.
  run "$REPO/bin/rig" session-name set --final --anchor "$anchor" --json 'Ended corrected'
  [ "$status" -eq 0 ]
  [[ "$output" == *'"ok":true'* && "$output" == *"$anchor"* ]] || return 1
  DONE_F="$done_file" python3 - <<'PY'
import json, os
data = json.load(open(os.environ["DONE_F"]))
assert data["names"]["final"] == "Ended corrected", data["names"]
assert data["names"]["display_title"] == "Ended corrected", data["names"]
assert data["lifecycle"]["state"] == "complete", data["lifecycle"]
assert data["revision"] == 3, data["revision"]
assert "final_name" not in data
PY
  first_revision=$(DONE_F="$done_file" python3 -c 'import json,os; print(json.load(open(os.environ["DONE_F"]))["revision"])')

  # Explicit relative path under the session store also works.
  rel="done/$(basename "$done_file")"
  run "$REPO/bin/rig" session-name set --final --file "$rel" --json 'Ended corrected again'
  [ "$status" -eq 0 ]
  DONE_F="$done_file" EXPECTED="$((first_revision + 1))" python3 - <<'PY'
import json, os
data = json.load(open(os.environ["DONE_F"]))
assert data["names"]["final"] == data["names"]["display_title"] == "Ended corrected again"
assert data["lifecycle"]["state"] == "complete"
assert data["revision"] == int(os.environ["EXPECTED"])
PY
  [ -f "$done_file" ]
  [ ! -e "$file" ]

  # Both target flags are ambiguous and change nothing.
  before=$(cksum "$done_file")
  run "$REPO/bin/rig" session-name set --final --anchor "$anchor" --file "$done_file" --json 'Both targets'
  [ "$status" -eq 64 ]
  [ "$before" = "$(cksum "$done_file")" ]

  # Lifecycle-affecting flags are refused on the ended edit path.
  run "$REPO/bin/rig" session-name set --final --complete --anchor "$anchor" --json 'Reopen attempt'
  [ "$status" -eq 64 ]
  run "$REPO/bin/rig" session-name set --tentative --anchor "$anchor" --json 'Tentative ended'
  [ "$status" -eq 64 ]
  [ "$before" = "$(cksum "$done_file")" ]

  # Missing anchor refuses without writing.
  run "$REPO/bin/rig" session-name set --final --anchor "missing-anchor-1236" --json 'Missing target'
  [ "$status" -eq 3 ]
  [[ "$output" == *'"reason":"not_found"'* ]] || return 1

  # Duplicate anchor is ambiguous and neither copy changes.
  dup="$RIG_DIR/memory/sessions/done/session-dup-1236.json"
  cp "$done_file" "$dup"
  run "$REPO/bin/rig" session-name set --final --anchor "$anchor" --json 'Ambiguous target'
  [ "$status" -eq 3 ]
  [[ "$output" == *'"reason":"ambiguous_anchor"'* ]] || return 1
  [ "$before" = "$(cksum "$done_file")" ]
  [ "$(cksum < "$done_file")" = "$(cksum < "$dup")" ]
  rm -f "$dup"

  # Cross-project record refuses without writing.
  cross="$RIG_DIR/memory/sessions/done/session-cross-1236.json"
  CROSS="$cross" SRC="$done_file" python3 - <<'PY'
import json, os
data = json.load(open(os.environ["SRC"]))
data["anchor"] = "cross-anchor-1236"
data["project"]["identity"] = "other-project-identity"
json.dump(data, open(os.environ["CROSS"], "w"), indent=2)
open(os.environ["CROSS"], "a").write("\n")
PY
  before_cross=$(cksum "$cross")
  run "$REPO/bin/rig" session-name set --final --file "$cross" --json 'Cross project'
  [ "$status" -eq 3 ]
  [[ "$output" == *'"reason":"cross_project"'* ]] || return 1
  [ "$before_cross" = "$(cksum "$cross")" ]
  rm -f "$cross"

  # Malformed and out-of-store targets refuse without writing.
  malformed="$RIG_DIR/memory/sessions/done/session-broken-1236.json"
  printf '{broken\n' > "$malformed"
  before_malformed=$(cksum "$malformed")
  run "$REPO/bin/rig" session-name set --final --file "$malformed" --json 'Malformed target'
  [ "$status" -eq 4 ]
  [[ "$output" == *'"reason":"malformed_record"'* ]] || return 1
  [ "$before_malformed" = "$(cksum "$malformed")" ]
  rm -f "$malformed"
  outside="$TMPDIR/outside-1236.json"
  cp "$done_file" "$outside"
  before_outside=$(cksum "$outside")
  run "$REPO/bin/rig" session-name set --final --file "$outside" --json 'Outside store'
  [ "$status" -eq 4 ]
  [[ "$output" == *'"reason":"invalid_session_path"'* ]] || return 1
  [ "$before_outside" = "$(cksum "$outside")" ]

  # Explicit target path refuses an active record; active use stays on resolver path.
  active_bound=$(bind_touch_session codex active-rename-1236)
  active_file=$(session_field "$active_bound" session_file)
  active_anchor=$(session_field "$active_bound" anchor)
  before_active=$(cksum "$active_file")
  run "$REPO/bin/rig" session-name set --final --anchor "$active_anchor" --json 'Active explicit'
  [ "$status" -eq 3 ]
  [[ "$output" == *'"reason":"active_record"'* ]] || return 1
  [ "$before_active" = "$(cksum "$active_file")" ]
  run env RIG_SESSION_FILE="$active_file" "$REPO/bin/rig" session-name set --final --json 'Active normal'
  [ "$status" -eq 0 ]
  ACTIVE_F="$active_file" python3 -c 'import json,os; d=json.load(open(os.environ["ACTIVE_F"])); assert d["names"]["final"]=="Active normal" and d["lifecycle"]["state"]=="active"'
}

@test "#1236: ended-record rename validates native binding and continuation lineage" {
  local ident missing invalid before
  ident=$(python3 - "$REPO" <<'PY'
import hashlib, pathlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
common = subprocess.check_output(["git", "-C", str(root), "rev-parse", "--git-common-dir"], text=True).strip()
common = pathlib.Path(common if common.startswith("/") else root / common).resolve()
print(hashlib.sha256(str(common).encode()).hexdigest())
PY
)
  mkdir -p "$RIG_DIR/memory/sessions/done"
  missing="$RIG_DIR/memory/sessions/done/session-missing-native-1236.json"
  cat > "$missing" <<EOF
{"schema_version":1,"anchor":"missing-native-1236","agent":"claude","native":{},"project":{"identity":"$ident"},"lifecycle":{"state":"complete"},"revision":1}
EOF
  before=$(cksum "$missing")
  run "$REPO/bin/rig" session-name set --final --anchor missing-native-1236 --json 'Missing native'
  [ "$status" -eq 3 ]
  [[ "$output" == *'"reason":"invalid_native_binding"'* ]] || return 1
  [ "$before" = "$(cksum "$missing")" ]
  MISSING_F="$missing" python3 -c 'import json,os; d=json.load(open(os.environ["MISSING_F"])); assert d["revision"]==1 and "names" not in d'

  invalid="$RIG_DIR/memory/sessions/done/session-bad-lineage-1236.json"
  cat > "$invalid" <<EOF
{"schema_version":1,"anchor":"bad-lineage-1236","agent":"claude","native":{"session_id":"bad-lineage-native-1236"},"project":{"identity":"$ident"},"lineage":{"kind":"continuation","parent_anchor":"missing-parent-1236","parent_native_session_id":"missing-parent-native-1236"},"lifecycle":{"state":"complete"},"revision":1}
EOF
  before=$(cksum "$invalid")
  run "$REPO/bin/rig" session-name set --final --anchor bad-lineage-1236 --json 'Bad lineage'
  [ "$status" -eq 2 ]
  [[ "$output" == *'"reason":"invalid_continuation_lineage"'* ]] || return 1
  [ "$before" = "$(cksum "$invalid")" ]
  INVALID_F="$invalid" python3 -c 'import json,os; d=json.load(open(os.environ["INVALID_F"])); assert d["revision"]==1 and "names" not in d'
}

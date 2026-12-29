#!/usr/bin/env bats
# Provider-correct housekeeping reminders (#613): Claude sees slash commands,
# Codex sees $skills, unknown providers see a neutral workflow name, and the
# merge detail comes from local Git data only.

setup() {
  CASE_DIR="$BATS_TEST_TMPDIR/project"
  RIG_DIR="$CASE_DIR/.rig"
  HOOKS="$CASE_DIR/.claude/hooks"
  mkdir -p "$RIG_DIR/memory/sessions" "$RIG_DIR/rules" "$HOOKS" "$CASE_DIR/.codex/hooks"
  for hook in prompt-submit.sh session-start.sh pre-tool.sh; do
    cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/$hook" "$HOOKS/$hook"
  done
  mkdir -p "$CASE_DIR/bin"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/.codex/hooks/rig-adapter.sh" "$CASE_DIR/.codex/hooks/rig-adapter.sh"
  cp "$BATS_TEST_DIRNAME/../templates/project/.rig/rules/protected-paths.txt" "$RIG_DIR/rules/protected-paths.txt"
  git -C "$CASE_DIR" init -q
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  git -C "$CASE_DIR" commit --allow-empty -q -m 'initial'
  printf '# Snapshot\n' > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  # The Codex adapter refuses to run without a project identity manifest.
  printf 'abc123  .rig/rules/protected-paths.txt\n' > "$RIG_DIR/memory/.rig-manifest"
  touch "$RIG_DIR/memory/.permission-nudge-offered" "$RIG_DIR/memory/.handoff-suggested"
  # Hermetic vibe state so an installed machine-wide CLI injects no line.
  export RIG_VIBE_FILE="$BATS_TEST_TMPDIR/vibe.json"
}

# Create a GitHub-style merge commit and print its full SHA.
make_pr_merge() {
  git -C "$CASE_DIR" checkout -q -b feature/widget
  git -C "$CASE_DIR" commit --allow-empty -q -m 'feat: add widget'
  git -C "$CASE_DIR" checkout -q -
  git -C "$CASE_DIR" merge -q --no-ff feature/widget \
    -m 'Merge pull request #42 from example/feature/widget' -m 'feat(widget): add the widget [#41]'
  git -C "$CASE_DIR" rev-parse HEAD
}

write_marker() {
  printf 'merge_sha=%s\nmerged_at=%s\n' "$1" "$2" > "$RIG_DIR/memory/.post-merge-pending"
}

prompt_context() {
  run env ${1:+RIG_AGENT="$1"} bash -c 'cd "$1" && bash .claude/hooks/prompt-submit.sh </dev/null' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  CONTEXT=$(OUTPUT="$output" python3 -c 'import json,os; print(json.loads(os.environ["OUTPUT"])["additionalContext"])')
}

install_rig_helpers() {
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$CASE_DIR/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-session-resolve.py" "$CASE_DIR/bin/rig-session-resolve.py"
  chmod +x "$CASE_DIR/bin/rig"
}

bind_reminder_session() {
  (cd "$CASE_DIR" && RIG_SESSION_PID=613613 bin/rig session bind --agent "$1" --native-session-id "$2" --source startup --json)
}

prompt_context_payload() {
  local agent="$1" payload="$2"
  run env RIG_AGENT="$agent" bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/prompt-submit.sh' _ "$CASE_DIR" "$payload"
  [ "$status" -eq 0 ]
  if [ -z "$output" ]; then
    CONTEXT=""
  else
    CONTEXT=$(OUTPUT="$output" python3 -c 'import json,os; print(json.loads(os.environ["OUTPUT"]).get("additionalContext",""))')
  fi
}

session_start_context() {
  local agent="$1" payload="$2"
  run env RIG_AGENT="$agent" RIG_SESSION_PID=613613 bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/session-start.sh' _ "$CASE_DIR" "$payload"
  [ "$status" -eq 0 ]
  if [ -z "$output" ]; then
    CONTEXT=""
  else
    CONTEXT=$(OUTPUT="$output" python3 -c 'import json,os
data=json.loads(os.environ["OUTPUT"])
print(data.get("hookSpecificOutput",{}).get("additionalContext") or data.get("additionalContext") or "")')
  fi
}

codex_adapter_context() {
  local payload="$1"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .codex/hooks/rig-adapter.sh' _ "$CASE_DIR" "$payload"
  [ "$status" -eq 0 ]
  if [ -z "$output" ]; then
    CONTEXT=""
  else
    CONTEXT=$(OUTPUT="$output" python3 -c 'import json,os
data=json.loads(os.environ["OUTPUT"])
print(data.get("hookSpecificOutput",{}).get("additionalContext") or data.get("additionalContext") or "")')
  fi
}

@test "Claude reminders name /rig-post-merge and /rig-session-end" {
  write_marker abc123 2026-07-31T10:20:30-07:00
  touch "$RIG_DIR/memory/.wrap-needed"
  prompt_context
  [[ "$CONTEXT" == *"since /rig-post-merge was last run"* ]] || return 1
  [[ "$CONTEXT" == *"Run /rig-post-merge now"* ]] || return 1
  [[ "$CONTEXT" == *"without running /rig-session-end."* ]] || return 1
  [[ "$CONTEXT" != *'$rig-post-merge'* ]] || return 1
}

@test "Codex reminders name \$rig-post-merge and \$rig-session-end and never a slash command" {
  write_marker abc123 2026-07-31T10:20:30-07:00
  touch "$RIG_DIR/memory/.wrap-needed"
  prompt_context codex
  [[ "$CONTEXT" == *'since $rig-post-merge was last run'* ]] || return 1
  [[ "$CONTEXT" == *'Run $rig-post-merge now'* ]] || return 1
  [[ "$CONTEXT" == *'Run $rig-session-end now'* ]] || return 1
  [[ "$CONTEXT" != *"/rig-post-merge"* && "$CONTEXT" != *"/rig-session-end"* ]] || return 1
}

@test "OpenCode reminders name /rig-post-merge and /rig-session-end in both hooks (#897)" {
  write_marker abc123 2026-07-31T10:20:30-07:00
  touch "$RIG_DIR/memory/.wrap-needed"
  prompt_context opencode
  [[ "$CONTEXT" == *"Run /rig-post-merge now"* ]] || return 1
  [[ "$CONTEXT" == *"without running /rig-session-end."* ]] || return 1
  [[ "$CONTEXT" != *'$rig-post-merge'* && "$CONTEXT" != *"the rig-post-merge workflow"* ]] || return 1

  # The session-start copy of the shared helper must agree with prompt-submit.
  run env RIG_AGENT=opencode RIG_SESSION_PID=613613 bash -c 'cd "$1" && printf "%s" "{\"source\":\"startup\"}" | bash .claude/hooks/session-start.sh' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  start_context=$(OUTPUT="$output" python3 -c 'import json,os; print(json.loads(os.environ["OUTPUT"])["hookSpecificOutput"]["additionalContext"])')
  [[ "$start_context" == *"Run /rig-post-merge now"* ]] || return 1
  [[ "$start_context" != *'$rig-post-merge'* && "$start_context" != *"the rig-post-merge workflow"* ]] || return 1
}

@test "an unknown provider gets a neutral workflow name" {
  write_marker abc123 2026-07-31T10:20:30-07:00
  prompt_context other-agent
  [[ "$CONTEXT" == *"Run the rig-post-merge workflow now"* ]] || return 1
  [[ "$CONTEXT" != *"/rig-post-merge"* && "$CONTEXT" != *'$rig-post-merge'* ]] || return 1
}

@test "a PR merge shows short SHA, PR number and title, and merge age" {
  sha=$(make_pr_merge)
  short=$(git -C "$CASE_DIR" rev-parse --short "$sha")
  write_marker "$sha" 2026-07-31T10:20:30-07:00
  prompt_context codex
  [[ "$CONTEXT" == *"Merge: $short (PR #42: feat(widget): add the widget [#41]) at 2026-07-31T10:20:30-07:00, "*" days ago."* ]] || return 1
  [[ "$CONTEXT" != *"$sha"* ]] || return 1
}

@test "a non-PR merge shows its local subject" {
  git -C "$CASE_DIR" commit --allow-empty -q -m 'chore: local merge result'
  sha=$(git -C "$CASE_DIR" rev-parse HEAD)
  write_marker "$sha" ""
  prompt_context
  [[ "$CONTEXT" == *"Merge: ${sha:0:7}"*"(chore: local merge result)."* ]] || return 1
}

@test "a non-hexadecimal marker SHA is shown verbatim and never reaches Git" {
  sentinel="$BATS_TEST_TMPDIR/injected"
  write_marker "--output=$sentinel" "not-a-time"
  prompt_context
  [ ! -e "$sentinel" ]
  [[ "$CONTEXT" == *"Merge: --output=$sentinel at not-a-time."* ]] || return 1
}

@test "session-start and prompt-submit render the same Codex merge reminder" {
  sha=$(make_pr_merge)
  write_marker "$sha" 2026-07-31T10:20:30-07:00
  prompt_context codex
  prompt_reminder=$(printf '%s\n' "$CONTEXT" | grep -F 'A merge landed')
  run env RIG_AGENT=codex RIG_SESSION_PID=613613 bash -c 'cd "$1" && printf "%s" "{\"source\":\"startup\"}" | bash .claude/hooks/session-start.sh' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  start_reminder=$(OUTPUT="$output" python3 -c 'import json,os; print(json.loads(os.environ["OUTPUT"])["hookSpecificOutput"]["additionalContext"])' | grep -F 'A merge landed')
  [ -n "$prompt_reminder" ]
  [ "$prompt_reminder" = "$start_reminder" ]
}

@test "the reminder helper block is identical in both hooks" {
  extract() {
    sed -n '/^# ── Provider-correct housekeeping reminders/,/^# ── End provider-correct housekeeping reminders/p' "$1"
  }
  hooks="$BATS_TEST_DIRNAME/../templates/project/.claude/hooks"
  [ -n "$(extract "$hooks/prompt-submit.sh")" ]
  [ "$(extract "$hooks/prompt-submit.sh")" = "$(extract "$hooks/session-start.sh")" ]
}

@test "the installed Codex adapter relays the \$rig-post-merge reminder on UserPromptSubmit" {
  write_marker abc123 2026-07-31T10:20:30-07:00
  run bash -c 'cd "$1" && printf "%s" "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"hi\"}" | bash .codex/hooks/rig-adapter.sh' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  context=$(OUTPUT="$output" python3 -c 'import json,os; print(json.loads(os.environ["OUTPUT"])["hookSpecificOutput"]["additionalContext"])')
  [[ "$context" == *'Run $rig-post-merge now'* ]] || return 1
  [[ "$context" != *"/rig-post-merge"* ]] || return 1
}

@test "Codex never sees or consumes the Claude-only permission nudge" {
  rm "$RIG_DIR/memory/.permission-nudge-offered"
  printf '{"permissions":{"allow":[]}}\n' > "$CASE_DIR/.claude/settings.json"
  run env RIG_AGENT=codex bash -c 'cd "$1" && bash .claude/hooks/prompt-submit.sh </dev/null' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" != *"fewer-permission-prompts"* ]] || return 1
  [ ! -e "$RIG_DIR/memory/.permission-nudge-offered" ]

  prompt_context
  [[ "$CONTEXT" == *"/fewer-permission-prompts"* ]] || return 1
  [ -e "$RIG_DIR/memory/.permission-nudge-offered" ]
}

@test "Codex handoff suggestion and governance denial name Codex skills" {
  rm "$RIG_DIR/memory/.handoff-suggested"
  # The suggestion measures only the exact session resolved for the prompt
  # (#665), so bind a real Codex session record and age it.
  for helper in rig rig-session-resolve.py; do
    cp "$BATS_TEST_DIRNAME/../templates/project/bin/$helper" "$CASE_DIR/bin/$helper"
  done
  chmod +x "$CASE_DIR/bin/rig"
  run env RIG_SESSION_PID=613613 bash -c 'cd "$1" && bin/rig session bind --agent codex --native-session-id thread-613 --source startup --json' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  RIG_SESSION_FILE=$(OUTPUT="$output" python3 -c 'import json,os; print(json.loads(os.environ["OUTPUT"])["session_file"])')
  python3 -c 'import json,sys,datetime; p=sys.argv[1]; d=json.load(open(p)); d["created_at"]=(datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(hours=3)).isoformat(); json.dump(d,open(p,"w"))' "$RIG_SESSION_FILE"
  payload='{"hook_event_name":"UserPromptSubmit","prompt":"hi","session_id":"thread-613"}'
  run env RIG_AGENT=codex RIG_HANDOFF_ELAPSED_SECONDS=60 \
    bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/prompt-submit.sh' _ "$CASE_DIR" "$payload"
  [ "$status" -eq 0 ]
  [[ "$output" == *"handoff suggestion"* ]] || return 1
  [[ "$output" == *'$rig-handoff'* && "$output" != *"/rig-handoff"* ]] || return 1

  patch=$'*** Begin Patch\n*** Add File: CLAUDE.md\n+unsafe\n*** End Patch'
  mkdir -p "$CASE_DIR/.agents/skills/rig-self-improve"
  touch "$CASE_DIR/.agents/skills/rig-self-improve/SKILL.md"
  payload=$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"apply_patch","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$CASE_DIR" "$patch")
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .codex/hooks/rig-adapter.sh' _ "$CASE_DIR" "$payload"
  [ "$status" -eq 2 ]
  [[ "$output" == *'$rig-self-improve'* && "$output" != *"/rig-self-improve"* ]] || return 1
}

@test "post-merge hook names both providers and never claims --no-verify silences it" {
  mkdir -p "$CASE_DIR/.husky"
  cp "$BATS_TEST_DIRNAME/../templates/project/.husky/post-merge" "$CASE_DIR/.husky/post-merge"
  run bash -c 'cd "$1" && sh .husky/post-merge 0' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *"/rig-post-merge in Claude Code"* ]] || return 1
  [[ "$output" == *'$rig-post-merge in Codex'* ]] || return 1
  [[ "$output" != *"Open Claude Code"* ]] || return 1
  if grep -Eq 'To silence .*--no-verify' "$CASE_DIR/.husky/post-merge"; then return 1; fi
  [ -f "$RIG_DIR/memory/.post-merge-pending" ]
}

@test "#1074: the Codex SessionStart context carries the Rig voice line" {
  cp "$BATS_TEST_DIRNAME/../templates/global/bin/rig-vibe" "$CASE_DIR/bin/rig-vibe"
  chmod +x "$CASE_DIR/bin/rig-vibe"
  export RIG_VIBE_FILE="$BATS_TEST_TMPDIR/vibe.json"
  printf '{"schema_version":1,"name":"joe","intensity":"normal","set_at":"2026-12-11T00:00:00Z","source":"rig-vibe"}\n' \
    > "$RIG_VIBE_FILE"

  run bash -c 'cd "$1" && printf "%s" "$2" | bash .codex/hooks/rig-adapter.sh' \
    _ "$CASE_DIR" '{"hook_event_name":"SessionStart","source":"startup"}'
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c '
import json, sys
ctx = json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]
assert "Rig voice: joe (normal)." in ctx, ctx[:400]
assert ctx.count("Rig voice:") == 1, ctx.count("Rig voice:")
'

  # The shipped default injects nothing through the adapter either.
  rm -f "$RIG_VIBE_FILE"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .codex/hooks/rig-adapter.sh' \
    _ "$CASE_DIR" '{"hook_event_name":"SessionStart","source":"startup"}'
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c '
import json, sys
ctx = json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]
assert "Rig voice:" not in ctx, ctx[:400]
'
}

@test "#1170: Claude and Codex prompt reminders ignore another anchor's wrap marker" {
  install_rig_helpers
  local claude_json codex_json claude_anchor codex_anchor marker
  claude_json=$(bind_reminder_session claude claude-reminder-1170)
  codex_json=$(bind_reminder_session codex codex-reminder-1170)
  claude_anchor=$(printf '%s' "$claude_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["anchor"])')
  codex_anchor=$(printf '%s' "$codex_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["anchor"])')
  marker="$RIG_DIR/memory/.wrap-needed"

  # Only the Codex session needs wrap: the Claude prompt must stay silent.
  printf 'anchor=%s\n' "$codex_anchor" > "$marker"
  prompt_context_payload claude '{"hook_event_name":"UserPromptSubmit","session_id":"claude-reminder-1170","prompt":"hi"}'
  [[ "$CONTEXT" != *"without running /rig-session-end"* ]] || return 1
  # A near-match keyword is not this session's anchor either.
  printf 'anchor=%sextra\n' "$claude_anchor" > "$marker"
  prompt_context_payload claude '{"hook_event_name":"UserPromptSubmit","session_id":"claude-reminder-1170","prompt":"hi"}'
  [[ "$CONTEXT" != *"without running /rig-session-end"* ]] || return 1
  # The exact current anchor warns in Claude's syntax.
  printf 'anchor=%s\n' "$claude_anchor" > "$marker"
  prompt_context_payload claude '{"hook_event_name":"UserPromptSubmit","session_id":"claude-reminder-1170","prompt":"hi"}'
  [[ "$CONTEXT" == *"without running /rig-session-end."* ]] || return 1
  [[ "$CONTEXT" != *'$rig-session-end'* ]] || return 1

  # Codex sees the same scoping through the adapter, in $skill syntax.
  printf 'anchor=%s\n' "$claude_anchor" > "$marker"
  codex_adapter_context '{"hook_event_name":"UserPromptSubmit","session_id":"codex-reminder-1170","prompt":"hi"}'
  [[ "$CONTEXT" != *'$rig-session-end'* ]] || return 1
  printf 'anchor=%s\n' "$codex_anchor" > "$marker"
  codex_adapter_context '{"hook_event_name":"UserPromptSubmit","session_id":"codex-reminder-1170","prompt":"hi"}'
  [[ "$CONTEXT" == *'Run $rig-session-end now'* ]] || return 1
  [[ "$CONTEXT" != *'/rig-session-end'* ]] || return 1
}

@test "#1170: Claude and Codex session-start reminders scope anchors and keep legacy warnings" {
  install_rig_helpers
  local claude_json codex_json claude_anchor codex_anchor marker
  claude_json=$(bind_reminder_session claude claude-start-1170)
  codex_json=$(bind_reminder_session codex codex-start-1170)
  claude_anchor=$(printf '%s' "$claude_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["anchor"])')
  codex_anchor=$(printf '%s' "$codex_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["anchor"])')
  marker="$RIG_DIR/memory/.wrap-needed"

  printf 'anchor=%s\n' "$codex_anchor" > "$marker"
  session_start_context claude '{"source":"startup","session_id":"claude-start-1170"}'
  [[ "$CONTEXT" != *"without running /rig-session-end"* ]] || return 1
  codex_adapter_context '{"hook_event_name":"SessionStart","source":"startup","session_id":"codex-start-1170"}'
  [[ "$CONTEXT" == *'Run $rig-session-end now'* ]] || return 1
  [[ "$CONTEXT" != *'/rig-session-end'* ]] || return 1

  printf 'anchor=%s\n' "$claude_anchor" > "$marker"
  session_start_context claude '{"source":"startup","session_id":"claude-start-1170"}'
  [[ "$CONTEXT" == *"Run /rig-session-end now"* ]] || return 1
  codex_adapter_context '{"hook_event_name":"SessionStart","source":"startup","session_id":"codex-start-1170"}'
  [[ "$CONTEXT" != *'$rig-session-end'* ]] || return 1

  # Legacy/unscoped content still warns even when another anchor shares the marker.
  printf 'anchor=%s\nunscoped_legacy=abc123\n' "$codex_anchor" > "$marker"
  session_start_context claude '{"source":"startup","session_id":"claude-start-1170"}'
  [[ "$CONTEXT" == *"without running /rig-session-end"* ]] || return 1
  printf 'anchor=%s\nunscoped_legacy=abc123\n' "$claude_anchor" > "$marker"
  codex_adapter_context '{"hook_event_name":"SessionStart","source":"startup","session_id":"codex-start-1170"}'
  [[ "$CONTEXT" == *'Run $rig-session-end now'* ]] || return 1
  # A project-only unscoped_progress reminder is non-blocking and warns neither session.
  printf 'unscoped_progress=abc123\n' > "$marker"
  session_start_context claude '{"source":"startup","session_id":"claude-start-1170"}'
  [[ "$CONTEXT" != *"without running /rig-session-end"* ]] || return 1
  codex_adapter_context '{"hook_event_name":"SessionStart","source":"startup","session_id":"codex-start-1170"}'
  [[ "$CONTEXT" != *'$rig-session-end'* ]] || return 1
  # An empty legacy marker still warns.
  : > "$marker"
  prompt_context_payload claude '{"hook_event_name":"UserPromptSubmit","session_id":"claude-start-1170","prompt":"hi"}'
  [[ "$CONTEXT" == *"without running /rig-session-end."* ]] || return 1

  # Empty or whitespace-only anchor lines are legacy, never a scoped anchor.
  printf 'anchor=%s\nanchor=\n' "$claude_anchor" > "$marker"
  prompt_context_payload claude '{"hook_event_name":"UserPromptSubmit","session_id":"claude-start-1170","prompt":"hi"}'
  [[ "$CONTEXT" == *"without running /rig-session-end."* ]] || return 1
  printf 'anchor=%s\nanchor=   \n' "$claude_anchor" > "$marker"
  prompt_context_payload claude '{"hook_event_name":"UserPromptSubmit","session_id":"claude-start-1170","prompt":"hi"}'
  [[ "$CONTEXT" == *"without running /rig-session-end."* ]] || return 1
}

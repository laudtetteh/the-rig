#!/usr/bin/env bats
# Focused contract tests for the shared contextual discovery tip catalog.

setup() {
  TEST_ROOT=$(mktemp -d)
  REPO="$TEST_ROOT/repo"
  RIG_DIR="$REPO/.rig"
  mkdir -p "$REPO/.claude/hooks" "$REPO/.claude/commands" \
    "$RIG_DIR/memory/sessions" "$RIG_DIR/tasks/active"
  cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/session-start.sh" \
    "$REPO/.claude/hooks/session-start.sh"
  cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/prompt-submit.sh" \
    "$REPO/.claude/hooks/prompt-submit.sh"
  mkdir -p "$REPO/bin"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$REPO/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/.rig/contextual-tips.sh" \
    "$RIG_DIR/contextual-tips.sh"
  for command in rig-debug rig-self-feedback rig-review-diff rig-sprint rig-task rig-session-name; do
    : > "$REPO/.claude/commands/$command.md"
  done
  cat > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md" <<'EOF'
# Context Snapshot
**Last updated:** 2026-07-31 — test
EOF
  git -C "$REPO" init -q -b main
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com \
    commit --allow-empty -m initial -q
  OUTPUT="$TEST_ROOT/output.json"
  # Hermetic vibe state: an installed machine-wide CLI must not add a voice
  # line to the context these tests assert on.
  export RIG_VIBE_FILE="$TEST_ROOT/vibe.json"
  # Prompt-submit's own once-only nudges are spent so a tip is the only output.
  touch "$RIG_DIR/memory/.permission-nudge-offered" "$RIG_DIR/memory/.handoff-suggested"
}

teardown() {
  rm -rf "$TEST_ROOT"
  rm -f "/tmp/.rig-session-$$.uuid"
}

run_start() {
  (cd "$REPO" && RIG_SESSION_PID="$$" bash .claude/hooks/session-start.sh \
    > "$OUTPUT" 2>/dev/null <<<'{"source":"startup"}')
}

context() {
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hookSpecificOutput"]["additionalContext"])' "$OUTPUT"
}

tip_count() {
  context | grep -c 'Rig tip (' || true
}

# Run UserPromptSubmit the way an agent does: a fresh hook process whose parent
# is this test, with no native session ID, so the fallback session key is the
# hook's PPID and stays stable across calls.
run_prompt() {
  local infile
  infile=$(mktemp)
  printf '%s' '{"hook_event_name":"UserPromptSubmit"}' > "$infile"
  (cd "$REPO" && exec bash .claude/hooks/prompt-submit.sh \
    < "$infile" > "$OUTPUT") 2>/dev/null
  rm -f "$infile"
}

prompt_context() {
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("additionalContext",""))' "$OUTPUT" 2>/dev/null || true
}

# Make every python3 -c emit fail while script-file invocations still work, so
# a hook reaches its emit step and the emit itself is the only failure.
install_failing_emit_python() {
  local real_python
  real_python=$(command -v python3)
  FAIL_PY_DIR="$TEST_ROOT/failpy"
  mkdir -p "$FAIL_PY_DIR"
  cat > "$FAIL_PY_DIR/python3" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  case "\$arg" in *additionalContext*|*hookSpecificOutput*) exit 1 ;; esac
done
exec "$real_python" "\$@"
EOF
  chmod +x "$FAIL_PY_DIR/python3"
}

@test "priority: one highest-priority tip emits and lower candidates remain unspent" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  cat > "$RIG_DIR/memory/RIG_GAPS.md" <<'EOF'
## [2026-07-31] — observed workflow gap
EOF
  printf '[#1] [#2] [#3]\n' > "$RIG_DIR/memory/PROGRESS.md"

  run_start

  [ "$(tip_count)" -eq 1 ]
  context | grep -Fq '/rig-debug'
  [ -f "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]
  [ ! -e "$RIG_DIR/memory/tips/.tip-rig-self-feedback-shown" ]
  [ ! -e "$RIG_DIR/memory/tips/.tip-sprint-shown" ]
}

@test "throttling: selected tip is one-time and next eligible tip follows later" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  cat > "$RIG_DIR/memory/RIG_GAPS.md" <<'EOF'
## [2026-07-31] — observed workflow gap
EOF
  run_start
  context | grep -Fq '/rig-debug'

  run_start

  [ "$(tip_count)" -eq 1 ]
  context | grep -Fq '/rig-self-feedback'
}

@test "opt-out suppresses all applicable tips without spending sentinels" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  touch "$RIG_DIR/memory/.rig-tips-disabled"

  run_start

  [ "$(tip_count)" -eq 0 ]
  [ ! -d "$RIG_DIR/memory/tips" ]
}

@test "suppression: unavailable and already-used commands do not emit" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  cat > "$RIG_DIR/memory/RIG_GAPS.md" <<'EOF'
## [2026-07-31] — observed workflow gap
EOF
  rm "$REPO/.claude/commands/rig-debug.md"
  printf 'Previously ran /rig-self-feedback for this project.\n' > "$RIG_DIR/memory/PROGRESS.md"

  run_start

  if context | grep -Eq '/rig-debug|/rig-self-feedback'; then return 1; fi
  [ ! -e "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]
  [ ! -e "$RIG_DIR/memory/tips/.tip-rig-self-feedback-shown" ]
}

@test "new context: logged error names evidence and concrete debug action" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  run_start
  context | grep -Fq 'ERRORS.md contains a recorded failure'
  context | grep -Fq 'Run /rig-debug'
}

@test "relay instruction tells the agent to say the Rig tip exactly" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  run_start
  context | grep -Fq 'Rig tip relay: say exactly this to the user before other work: Rig tip (workflow):'
}

@test "new context: logged workflow gap names evidence and concrete gaps action" {
  cat > "$RIG_DIR/memory/RIG_GAPS.md" <<'EOF'
## [2026-07-31] — observed workflow gap
EOF
  run_start
  context | grep -Fq 'RIG_GAPS.md contains workflow friction'
  context | grep -Fq 'Run /rig-self-feedback'
}

@test "new context: reviewable feature branch suggests code review" {
  git -C "$REPO" checkout -q -b feature/review-me
  printf 'one\n' > "$REPO/one.txt"
  git -C "$REPO" add one.txt
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit -m one -q
  printf 'two\n' > "$REPO/two.txt"
  git -C "$REPO" add two.txt
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit -m two -q

  run_start

  context | grep -Fq 'committed changes and no edited tracked files'
  context | grep -Fq 'Run /rig-review-diff'
}

@test "#722: empty commits alone are not a reviewable branch" {
  git -C "$REPO" checkout -q -b feature/empty
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m one -q
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m two -q

  run_start

  if context | grep -Fq 'Run /rig-review-diff'; then return 1; fi
  [ ! -e "$RIG_DIR/memory/tips/.tip-code-review-shown" ]
}

@test "#722: a dirty working tree is not yet a reviewable branch" {
  git -C "$REPO" checkout -q -b feature/dirty
  printf 'one\n' > "$REPO/one.txt"
  git -C "$REPO" add one.txt
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit -m one -q
  printf 'uncommitted\n' > "$REPO/one.txt"

  run_start

  if context | grep -Fq 'Run /rig-review-diff'; then return 1; fi
  [ ! -e "$RIG_DIR/memory/tips/.tip-code-review-shown" ]
}

@test "new context: reviewable-branch tip measures against the configured base branch" {
  printf 'base-branch: develop\n' > "$REPO/CLAUDE.md"
  git -C "$REPO" checkout -q -b develop
  printf 'develop\n' > "$REPO/develop.txt"
  git -C "$REPO" add develop.txt
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit -m d1 -q

  # On the configured base itself: no code-review tip.
  run_start
  run context
  [[ "$output" != *'Run /rig-review-diff'* ]] || return 1

  # Branched from develop with no commit of its own: zero files differ from
  # develop even though the branch is one file away from main.
  git -C "$REPO" checkout -q -b feature/on-develop
  run_start
  run context
  [[ "$output" != *'Run /rig-review-diff'* ]] || return 1

  printf 'feature\n' > "$REPO/feature.txt"
  git -C "$REPO" add feature.txt
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit -m f1 -q
  run_start
  context | grep -Fq 'Run /rig-review-diff'
}

@test "new context: reviewable-branch tip falls back to origin/<base> and accepts a quoted base" {
  printf 'base-branch: "develop"\n' > "$REPO/CLAUDE.md"
  printf 'develop\n' > "$REPO/develop.txt"
  git -C "$REPO" add develop.txt
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit -m d1 -q
  # Fresh-clone shape: the configured base exists only as origin/develop.
  git -C "$REPO" update-ref refs/remotes/origin/develop HEAD
  git -C "$REPO" checkout -q -b feature/from-clone
  run_start
  run context
  [[ "$output" != *'Run /rig-review-diff'* ]] || return 1

  printf 'feature\n' > "$REPO/feature.txt"
  git -C "$REPO" add feature.txt
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit -m f1 -q
  run_start
  context | grep -Fq 'Run /rig-review-diff'
}

@test "project category: docs without an index emits a project-specific tip" {
  mkdir -p "$REPO/docs" "$RIG_DIR/memory/tips"
  touch "$RIG_DIR/memory/tips/.tip-session-name-shown"

  run_start

  [ "$(tip_count)" -eq 1 ]
  context | grep -Fq 'Rig tip (project): docs/ exists without docs/INDEX.md'
}

@test "re-eligibility: expired sentinels can surface a tip again" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  mkdir -p "$RIG_DIR/memory/tips"
  touch -t 202001010000 "$RIG_DIR/memory/tips/.tip-debug-errors-shown"
  export RIG_TIP_RESET_SECONDS=1

  run_start

  [ "$(tip_count)" -eq 1 ]
  context | grep -Fq 'Rig tip (workflow): ERRORS.md contains a recorded failure'
}

@test "#317 regression: sprint outranks session-name and fires once" {
  printf '[#1] [#2] [#3]\n' > "$RIG_DIR/memory/PROGRESS.md"
  run_start
  [ "$(tip_count)" -eq 1 ]
  context | grep -Fq '/rig-sprint'
  [ -f "$RIG_DIR/memory/tips/.tip-sprint-shown" ]

  run_start
  if context | grep -Fq '/rig-sprint'; then return 1; fi
}

@test "#317 regression: the fewer-prompts sentinel does not change emitted tips" {
  # Behavioural replacement for the old absence check: run the hook with and
  # without the sentinel and require the emitted context to be identical. The
  # first run proves a tip really is emitted, so the comparison cannot pass by
  # the hook emitting nothing. (#732)
  local baseline with_sentinel
  rm -rf "$RIG_DIR/memory/tips"
  run_start
  baseline="$(context)"
  [ -n "$baseline" ]
  case "$baseline" in
    *'Rig tip ('*) ;;
    *) echo "no tip emitted before the sentinel: $baseline"; return 1 ;;
  esac

  touch "$RIG_DIR/memory/.fewer-prompts-enabled"
  rm -rf "$RIG_DIR/memory/tips"
  run_start
  with_sentinel="$(context)"

  [ "$with_sentinel" = "$baseline" ]
  [ ! -e "$RIG_DIR/memory/tips/.tip-fewer-prompts-shown" ]
}

@test "mode relevance: catalog emits nothing outside startup, resume, prompt, and fork" {
  run bash -c 'source "$1"; REPO="$2" RIG_DIR="$3" RIG_TIP_SOURCE=compact collect_contextual_tip' \
    _ "$RIG_DIR/contextual-tips.sh" "$REPO" "$RIG_DIR"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -d "$RIG_DIR/memory/tips" ]
}

@test "#1076: prompt and fork are delivery sources while compact stays silent" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  local source
  for source in prompt fork; do
    rm -rf "$RIG_DIR/memory/tips"
    run bash -c 'source "$1"; REPO="$2" RIG_DIR="$3" RIG_TIP_SOURCE="$4" select_contextual_tip' \
      _ "$RIG_DIR/contextual-tips.sh" "$REPO" "$RIG_DIR" "$source"
    [ "$status" -eq 0 ]
    [ "${output%%$'\t'*}" = "debug-errors" ] || {
      echo "$source did not select the evidenced tip: $output"
      return 1
    }
    [ ! -e "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]
  done

  rm -rf "$RIG_DIR/memory/tips"
  run bash -c 'source "$1"; REPO="$2" RIG_DIR="$3" RIG_TIP_SOURCE=compact select_contextual_tip' \
    _ "$RIG_DIR/contextual-tips.sh" "$REPO" "$RIG_DIR"
  [ -z "$output" ]
}

# ── #1076: mid-session delivery through prompt-submit ────────────────────────

@test "#1076/#1109: prompt-submit delivers one tip per turn and defers the rest" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  cat > "$RIG_DIR/memory/RIG_GAPS.md" <<'EOF'
## [2026-07-31] — observed workflow gap
EOF

  run_prompt
  prompt_context | grep -Fq 'ERRORS.md contains a recorded failure'
  prompt_context | grep -Fq 'Rig tip relay: say exactly this to the user before other work:'
  [ "$(prompt_context | grep -c 'Rig tip (')" -eq 1 ]
  [ -f "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]
  [ ! -e "$RIG_DIR/memory/tips/.tip-rig-self-feedback-shown" ]

  # The next prompt is a new turn: the deferred candidate is still unspent and
  # surfaces without waiting for a throttle window or clearing a session cap.
  run_prompt
  prompt_context | grep -Fq 'RIG_GAPS.md contains workflow friction'
  [ -f "$RIG_DIR/memory/tips/.tip-rig-self-feedback-shown" ]
}

@test "#1109: session start and the first prompt share one tip, deferred to the next prompt" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  cat > "$RIG_DIR/memory/RIG_GAPS.md" <<'EOF'
## [2026-07-31] — observed workflow gap
EOF

  run_start
  [ "$(tip_count)" -eq 1 ]
  context | grep -Fq '/rig-debug'
  [ -f "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]
  [ ! -e "$RIG_DIR/memory/tips/.tip-rig-self-feedback-shown" ]

  # The first prompt is the same visible turn as session start: it must not
  # render a second tip or spend the deferred candidate's sentinel.
  run_prompt
  if prompt_context | grep -Fq 'Rig tip ('; then
    echo "two tips delivered in one turn: $(prompt_context)"
    return 1
  fi
  [ ! -e "$RIG_DIR/memory/tips/.tip-rig-self-feedback-shown" ]

  # The next prompt can present the deferred candidate.
  run_prompt
  prompt_context | grep -Fq 'RIG_GAPS.md contains workflow friction'
  [ -f "$RIG_DIR/memory/tips/.tip-rig-self-feedback-shown" ]
}

@test "#1076: prompt-submit throttles the evidence probe within the window" {
  # The fixture repo has a commit, so session-name is otherwise eligible and
  # would make the "no evidence" first probe emit. Spend it.
  mkdir -p "$RIG_DIR/memory/tips"
  : > "$RIG_DIR/memory/tips/.tip-session-name-shown"

  run_prompt
  [ ! -s "$OUTPUT" ]
  compgen -G "$RIG_DIR/memory/tips/.tip-attempt-*" >/dev/null

  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  run_prompt
  [ ! -s "$OUTPUT" ]
  [ ! -e "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]

  # Past the window the probe runs again and delivers the waiting tip.
  rm -f "$RIG_DIR"/memory/tips/.tip-attempt-*
  run_prompt
  prompt_context | grep -Fq 'ERRORS.md contains a recorded failure'
}

@test "#1076: prompt-submit spends no sentinel when the emit fails" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  install_failing_emit_python
  local infile
  infile=$(mktemp)
  printf '%s' '{"hook_event_name":"UserPromptSubmit"}' > "$infile"
  (cd "$REPO" && PATH="$FAIL_PY_DIR:$PATH" exec bash .claude/hooks/prompt-submit.sh \
    < "$infile" > "$OUTPUT") 2>/dev/null
  rm -f "$infile"

  [ ! -s "$OUTPUT" ]
  if compgen -G "$RIG_DIR/memory/tips/.tip-*-shown" >/dev/null; then
    echo "a failed emit spent a sentinel"
    return 1
  fi
  if compgen -G "$RIG_DIR/memory/tips/.tip-turn-*" >/dev/null; then
    echo "a failed emit wrote the turn cap"
    return 1
  fi
  # The attempt is still throttled, so a broken emitter is not retried per prompt.
  compgen -G "$RIG_DIR/memory/tips/.tip-attempt-*" >/dev/null
}

@test "adversarial local text remains inert and ambiguity stays deterministic" {
  marker="$TEST_ROOT/must-not-exist"
  cat > "$RIG_DIR/memory/ERRORS.md" <<EOF
## [2026-07-31] — \$(touch $marker) | suspicious text
EOF
  cat > "$RIG_DIR/memory/RIG_GAPS.md" <<'EOF'
## [2026-07-31] — another equally applicable signal
EOF

  run_start

  [ ! -e "$marker" ]
  [ "$(tip_count)" -eq 1 ]
  context | grep -Fq '/rig-debug'
  if context | grep -Fq 'touch'; then return 1; fi
}

@test "#727: .rig/tasks/ paths in PROGRESS.md do not count as using /rig-task" {
  touch "$RIG_DIR/memory/sessions/session-1.json" "$RIG_DIR/memory/sessions/session-2.json"
  printf 'Updated .rig/tasks/active/TASK_42.md and .rig/tasks/done/TASK_41.md\n' \
    > "$RIG_DIR/memory/PROGRESS.md"

  run_start

  context | grep -Fq 'Run /rig-task to give multi-file work a recovery anchor'
}

@test "#727: an explicit /rig-task invocation still suppresses the /rig-task tip" {
  touch "$RIG_DIR/memory/sessions/session-1.json" "$RIG_DIR/memory/sessions/session-2.json"
  printf 'Opened intake with `/rig-task` for the parser fix.\n' > "$RIG_DIR/memory/PROGRESS.md"

  run_start

  if context | grep -Fq 'Run /rig-task'; then return 1; fi
  [ ! -e "$RIG_DIR/memory/tips/.tip-task-tracking-shown" ]
}

@test "#727: a Codex-only install still receives command tips" {
  rm -rf "$REPO/.claude/commands"
  mkdir -p "$REPO/.agents/skills/rig-debug"
  : > "$REPO/.agents/skills/rig-debug/SKILL.md"
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF

  run_start

  context | grep -Fq 'ERRORS.md contains a recorded failure'
}

@test "#727: the hand-maintained Codex sprint skill counts as installed" {
  rm -rf "$REPO/.claude/commands"
  mkdir -p "$REPO/.codex/skills/rig-sprint"
  : > "$REPO/.codex/skills/rig-sprint/SKILL.md"
  printf '[#1] [#2] [#3]\n' > "$RIG_DIR/memory/PROGRESS.md"

  run_start

  context | grep -Fq 'PROGRESS.md references at least three distinct issues'
}

@test "#727: a Codex session sees the tip invocation as \$rig-debug" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  (cd "$REPO" && RIG_SESSION_PID="$$" RIG_AGENT=codex bash .claude/hooks/session-start.sh \
    > "$OUTPUT" 2>/dev/null <<<'{"source":"startup"}')

  context | grep -Fq 'Run $rig-debug to investigate'
  if context | grep -Fq '/rig-debug'; then return 1; fi
}

@test "#727: a Claude session sees the tip invocation as /rig-debug" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  (cd "$REPO" && RIG_SESSION_PID="$$" RIG_AGENT=claude bash .claude/hooks/session-start.sh \
    > "$OUTPUT" 2>/dev/null <<<'{"source":"startup"}')

  context | grep -Fq 'Run /rig-debug to investigate'
  if context | grep -Fq '{rig-debug}'; then return 1; fi
}

@test "#727: a command name is matched literally, not as a regex" {
  printf 'ran /axb earlier\n' > "$RIG_DIR/memory/PROGRESS.md"
  run bash -c 'source "$1"; RIG_DIR="$2"; tip_command_already_used a.b' \
    _ "$RIG_DIR/contextual-tips.sh" "$RIG_DIR"
  [ "$status" -ne 0 ]
  run bash -c 'source "$1"; RIG_DIR="$2"; tip_command_already_used axb' \
    _ "$RIG_DIR/contextual-tips.sh" "$RIG_DIR"
  [ "$status" -eq 0 ]
}

# ── #732: only a real invocation counts as using a command ────────────────────

# Writes $2 to PROGRESS.md and reports whether it counts as using command $1.
tip_matcher_matches() {
  printf '%s\n' "$2" > "$RIG_DIR/memory/PROGRESS.md"
  bash -c 'source "$1"; RIG_DIR="$2"; tip_command_already_used "$3"' \
    _ "$RIG_DIR/contextual-tips.sh" "$RIG_DIR" "$1"
}

@test "#732: a path or shell snippet mentioning a command is not evidence of use" {
  local text
  # "task" is the weaker case: with no hyphen it is also a valid shell
  # variable name, exactly the shape the old matcher accepted as invocation.
  while IFS= read -r text; do
    if tip_matcher_matches task "$text"; then
      echo "false positive for 'task': $text"
      return 1
    fi
  done <<'EOF'
log=$(cat "$RIG_DIR/memory/ERRORS.md")
echo "$task" | tr -d '\n'
see /task.md for the command definition
rewrote the /task.md stub by hand
cd ~/task
ran docs/task earlier
ran /task-list earlier
EOF

  # The shipped names all contain a hyphen; the same shapes must stay inert.
  while IFS= read -r text; do
    if tip_matcher_matches rig-task "$text"; then
      echo "false positive for 'rig-task': $text"
      return 1
    fi
  done <<'EOF'
see /rig-task.md for the command definition
cd ~/rig-task
Updated .rig/tasks/active/rig-task.md
EOF
}

@test "#732: a real /task or \$task invocation is still evidence of use" {
  local text
  # Slash form: bare, inside backticks, in parentheses, sentence-final.
  while IFS= read -r text; do
    if ! tip_matcher_matches task "$text"; then
      echo "false negative for 'task': $text"
      return 1
    fi
  done <<'EOF'
Opened intake with `/task` for the parser fix.
Ran /task before editing.
run /task
(/task)
Ran /task.
EOF

  # A hyphenated name cannot be a shell variable, so the Codex form is evidence.
  while IFS= read -r text; do
    if ! tip_matcher_matches rig-task "$text"; then
      echo "false negative for 'rig-task': $text"
      return 1
    fi
  done <<'EOF'
Opened intake with `/rig-task` for the parser fix.
Run $rig-task in a Codex session.
(/rig-task)
Ran /rig-task.
EOF
}

@test "#732: a /rig-task.md path in PROGRESS.md does not suppress the /rig-task tip" {
  touch "$RIG_DIR/memory/sessions/session-1.json" "$RIG_DIR/memory/sessions/session-2.json"
  printf 'Rewrote the /rig-task.md command file.\n' > "$RIG_DIR/memory/PROGRESS.md"

  run_start

  context | grep -Fq 'Run /rig-task to give multi-file work a recovery anchor'
}

@test "#727: no tip promotes the disabled permission-pattern scan" {
  mkdir -p "$RIG_DIR/memory/tips"
  touch "$RIG_DIR/memory/tips/.tip-session-name-shown"

  run_start

  [ "$(tip_count)" -eq 0 ]
  [ ! -e "$RIG_DIR/memory/tips/.tip-fewer-prompts-shown" ]

  # Behaviour alone cannot show a removed tip is gone, so also pin the catalog
  # the hook actually evaluates (the data, not incidental script text). (#732)
  run bash -c 'source "$1"; tip_catalog' _ "$RIG_DIR/contextual-tips.sh"
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  if grep -Fq 'fewer-prompts' <<<"$output"; then
    echo "catalog still promotes fewer-prompts"
    return 1
  fi
  if grep -Fq 'fewer-prompts' "$RIG_DIR/contextual-tips.sh"; then return 1; fi
}

# ── Provider coverage (#897) ─────────────────────────────────────────────────

@test "#897: every provider's command artifact counts as installed" {
  # Claude command file.
  run bash -c 'REPO="$1" RIG_DIR="$2"; source "$RIG_DIR/contextual-tips.sh"; tip_command_available rig-task' \
    _ "$REPO" "$RIG_DIR"
  [ "$status" -eq 0 ]

  # Generated Codex skill and hand-maintained Codex skill.
  rm "$REPO/.claude/commands/rig-task.md"
  mkdir -p "$REPO/.agents/skills/rig-task"
  : > "$REPO/.agents/skills/rig-task/SKILL.md"
  run bash -c 'REPO="$1" RIG_DIR="$2"; source "$RIG_DIR/contextual-tips.sh"; tip_command_available rig-task' \
    _ "$REPO" "$RIG_DIR"
  [ "$status" -eq 0 ]
  rm -rf "$REPO/.agents/skills/rig-task"
  mkdir -p "$REPO/.codex/skills/rig-task"
  : > "$REPO/.codex/skills/rig-task/SKILL.md"
  run bash -c 'REPO="$1" RIG_DIR="$2"; source "$RIG_DIR/contextual-tips.sh"; tip_command_available rig-task' \
    _ "$REPO" "$RIG_DIR"
  [ "$status" -eq 0 ]

  # OpenCode command file and OpenCode skill.
  rm -rf "$REPO/.codex/skills/rig-task"
  mkdir -p "$REPO/.opencode/commands"
  : > "$REPO/.opencode/commands/rig-task.md"
  run bash -c 'REPO="$1" RIG_DIR="$2"; source "$RIG_DIR/contextual-tips.sh"; tip_command_available rig-task' \
    _ "$REPO" "$RIG_DIR"
  [ "$status" -eq 0 ]
  rm "$REPO/.opencode/commands/rig-task.md"
  mkdir -p "$REPO/.opencode/skills/rig-task"
  : > "$REPO/.opencode/skills/rig-task/SKILL.md"
  run bash -c 'REPO="$1" RIG_DIR="$2"; source "$RIG_DIR/contextual-tips.sh"; tip_command_available rig-task' \
    _ "$REPO" "$RIG_DIR"
  [ "$status" -eq 0 ]
}

@test "#897: OpenCode invocation renders /name while Codex keeps \$name" {
  run bash -c 'RIG_AGENT=opencode; source "$1"; tip_invocation rig-task' \
    _ "$RIG_DIR/contextual-tips.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "/rig-task" ]

  # Catalog copy is rendered with the active provider's invocation form.
  run bash -c 'RIG_AGENT=opencode; source "$1"; tip_render_copy "Run {rig-task} to give multi-file work a recovery anchor"' \
    _ "$RIG_DIR/contextual-tips.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "Run /rig-task to give multi-file work a recovery anchor" ]

  run bash -c 'RIG_AGENT=claude; source "$1"; tip_invocation rig-task' \
    _ "$RIG_DIR/contextual-tips.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "/rig-task" ]

  run bash -c 'RIG_AGENT=codex; source "$1"; tip_invocation rig-task' \
    _ "$RIG_DIR/contextual-tips.sh"
  [ "$status" -eq 0 ]
  [ "$output" = '$rig-task' ]
}

@test "#897: README scopes tips to providers and modes with verified delivery" {
  run python3 - "$BATS_TEST_DIRNAME/../README.md" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
start = text.index("Feature tips use")
end_marker = "all tips."
para = text[start:text.index(end_marker, start) + len(end_marker)]

# The scoped delivery claim.
assert "Tips are delivered by the Claude Code and Codex" in para, para
assert "project lifecycle adapter" in para, para
assert "once per session per process" in para, para
assert "bounded 2 s call, no network" in para, para

# Surfaces that are not proven may not be claimed here.
for unproven in ("TUI", "resume", "global"):
    assert unproven not in para, (unproven, para)

# The pre-#897 blanket negative is gone.
assert "OpenCode sessions do not receive tips" not in para, para
print("ok")
PY
  [ "$status" -eq 0 ]
}

@test "#1076: select returns a candidate without spending it and --mark spends it" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  # Spend the only other eligible tip (this fixture repo has a commit, so
  # session-name would otherwise fire next) and leave debug-errors as the sole
  # candidate.
  mkdir -p "$RIG_DIR/memory/tips"
  touch "$RIG_DIR/memory/tips/.tip-session-name-shown"

  run bash -c 'REPO="$1" RIG_DIR="$2" RIG_TIP_SOURCE=startup
    source "$2/contextual-tips.sh"; select_contextual_tip' _ "$REPO" "$RIG_DIR"
  [ "$status" -eq 0 ]
  [ "${output%%$'\t'*}" = "debug-errors" ]
  [[ "${output#*$'\t'}" == "Rig tip ("* ]] || return 1
  [ ! -e "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]

  run env REPO="$REPO" RIG_DIR="$RIG_DIR" bash "$RIG_DIR/contextual-tips.sh" --mark debug-errors
  [ "$status" -eq 0 ]
  [ -f "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]

  # Once marked, selection is empty and the cooldown holds.
  run bash -c 'REPO="$1" RIG_DIR="$2" RIG_TIP_SOURCE=startup
    source "$2/contextual-tips.sh"; select_contextual_tip' _ "$REPO" "$RIG_DIR"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "#1076: --mark rejects an unknown id and a missing id, and spends nothing" {
  run env REPO="$REPO" RIG_DIR="$RIG_DIR" bash "$RIG_DIR/contextual-tips.sh" --mark no-such-tip
  [ "$status" -eq 4 ]
  run env REPO="$REPO" RIG_DIR="$RIG_DIR" bash "$RIG_DIR/contextual-tips.sh" --mark
  [ "$status" -eq 2 ]
  [ ! -d "$RIG_DIR/memory/tips" ]
}

@test "#897: two collector processes deliver one tip because of the sentinel" {
  cat > "$RIG_DIR/memory/ERRORS.md" <<'EOF'
## [2026-07-31] — observed parser failure
EOF
  # Spend the only other eligible tip (this fixture repo has a commit, so
  # session-name would otherwise fire next) and leave debug-errors as the sole
  # candidate. Then two processes can differ only by the shared sentinel.
  mkdir -p "$RIG_DIR/memory/tips"
  touch "$RIG_DIR/memory/tips/.tip-session-name-shown"

  # Two independent shells are two independent processes, matching the
  # adapter's per-process attempt guard plus the catalog's cross-process
  # sentinel. The second must not print the same tip again.
  local first second
  first=$(bash -c 'REPO="$1" RIG_DIR="$2" RIG_TIP_SOURCE=startup
    source "$2/contextual-tips.sh"; collect_contextual_tip' _ "$REPO" "$RIG_DIR")
  second=$(bash -c 'REPO="$1" RIG_DIR="$2" RIG_TIP_SOURCE=startup
    source "$2/contextual-tips.sh"; collect_contextual_tip' _ "$REPO" "$RIG_DIR")

  [[ "$first" == "Rig tip ("* ]] || return 1
  [ -z "$second" ]
  [ -f "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]
}

# ── #722: expanded catalog, entry points, and false-positive guards ──────────

# Prints every catalog id, so a test can spend all but one sentinel and prove
# that a specific tip is the one doing the emitting.
catalog_ids() {
  bash -c 'source "$1"; tip_catalog' _ "$RIG_DIR/contextual-tips.sh" | cut -d'|' -f2
}

# Spends every sentinel except $1 and installs every catalogued command, so only
# the named tip's evidence decides whether it emits. Without the commands, every
# suppression would fire first and no tip could be tested in isolation.
only_tip() {
  local keep="$1" id name
  mkdir -p "$RIG_DIR/memory/tips" "$REPO/.claude/commands"
  bash -c 'source "$1"; tip_catalog' _ "$RIG_DIR/contextual-tips.sh" |
    grep -oE '\{[a-z][a-z0-9-]*\}' | tr -d '{}' | sort -u |
    while IFS= read -r name; do
      [[ -n "$name" ]] && : > "$REPO/.claude/commands/$name.md"
    done
  for id in $(catalog_ids); do
    [[ "$id" == "$keep" ]] || : > "$RIG_DIR/memory/tips/.tip-${id}-shown"
  done
  rm -f "$RIG_DIR/memory/tips/.tip-${keep}-shown"
}

# Moves the test onto an external/stealth layout: .rigpath points outside the
# repository and every Rig artifact lives under $RIG_DIR.
use_external_rig() {
  EXTERNAL_RIG="$TEST_ROOT/external-rig"
  mkdir -p "$EXTERNAL_RIG/memory/sessions" "$EXTERNAL_RIG/tasks/active" "$EXTERNAL_RIG/rules"
  cp "$RIG_DIR/contextual-tips.sh" "$EXTERNAL_RIG/"
  cp "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md" "$EXTERNAL_RIG/memory/"
  printf '%s\n' "$EXTERNAL_RIG" > "$REPO/.rigpath"
  RIG_DIR="$EXTERNAL_RIG"
}

@test "#722: every shipped command has a tip or a documented no-tip reason" {
  local catalog
  catalog=$(bash -c 'source "$1"; tip_catalog' _ "$RIG_DIR/contextual-tips.sh")
  CATALOG="$catalog" \
    COMMANDS="$BATS_TEST_DIRNAME/../templates/project/.claude/commands" \
    DOC="$BATS_TEST_DIRNAME/../docs/rig-tips.md" \
    python3 - <<'PY'
import os, pathlib, re

commands = sorted(p.stem for p in pathlib.Path(os.environ["COMMANDS"]).glob("*.md"))
doc = pathlib.Path(os.environ["DOC"]).read_text()
rows = re.findall(r"(?m)^\| `/(rig-[a-z0-9-]+)` \| (.+) \|$", doc)
seen = {}
for name, disposition in rows:
    if name in seen:
        raise SystemExit(f"documented twice: {name}")
    seen[name] = disposition

missing = [c for c in commands if c not in seen]
unknown = [n for n in seen if n not in commands]
if missing:
    raise SystemExit(f"commands missing from docs/rig-tips.md: {missing}")
if unknown:
    raise SystemExit(f"docs/rig-tips.md names non-commands: {unknown}")

covered = {n for n, d in seen.items() if not d.startswith("No tip")}
placeholders = set(re.findall(r"\{([a-z][a-z0-9-]*)\}", os.environ["CATALOG"]))
if covered != placeholders:
    raise SystemExit(
        "catalog/docs coverage drift:"
        + f" documented-only={sorted(covered - placeholders)}"
        + f" catalog-only={sorted(placeholders - covered)}"
    )

no_tip_without_reason = [n for n, d in seen.items() if d.startswith("No tip") and len(d) < 12]
if no_tip_without_reason:
    raise SystemExit(f"'No tip' rows without a reason: {no_tip_without_reason}")
PY
}

@test "#722: catalog ids are unique and the new workflows are present" {
  local ids
  ids=$(catalog_ids)
  [ "$(printf '%s\n' "$ids" | sort | uniq -d)" = "" ]
  for id in kickoff-pending task-run-ship post-merge-recent wrap-status \
    doctor-settings feature-docs session-records skills-inventory \
    sweep-done-task do-passthrough memory-markers version-unknown \
    watch-obligation learn-repeated redteam-scale worktree-linked \
    customized-rules upgrade-interrupted; do
    printf '%s\n' "$ids" | grep -qx "$id" || {
      echo "missing catalog id: $id"
      return 1
    }
  done
}

@test "#722: new evidence functions exist and stay false on a bare project" {
  local fn
  for fn in evidence_kickoff_pending evidence_task_active evidence_post_merge_recent \
    evidence_wrap_due evidence_settings_broken evidence_feature_docs \
    evidence_session_records evidence_hand_maintained_skills \
    evidence_sweep_done_task evidence_cli_used_directly evidence_worktree_linked \
    evidence_customized_rules evidence_large_branch evidence_snapshot_marker_missing \
    evidence_version_unknown evidence_watch_pending evidence_learn_due \
    evidence_upgrade_interrupted; do
    run bash -c 'source "$1"; declare -F "$2" >/dev/null' \
      _ "$RIG_DIR/contextual-tips.sh" "$fn"
    [ "$status" -eq 0 ] || {
      echo "missing evidence function: $fn"
      return 1
    }
    run bash -c 'REPO="$1" RIG_DIR="$2"; source "$3"; "$4"' \
      _ "$REPO" "$RIG_DIR" "$RIG_DIR/contextual-tips.sh" "$fn"
    [ "$status" -ne 0 ] || {
      echo "false positive on a bare project: $fn"
      return 1
    }
  done
}

@test "#722: kickoff tip fires on a brief with no recorded work only" {
  only_tip kickoff-pending
  : > "$REPO/PROJECT_BRIEF.md"

  run_start
  context | grep -Fq 'PROJECT_BRIEF.md is present and no work is recorded yet'
  context | grep -Fq 'Run /rig-kickoff'

  printf '## [2026-08-01] — first recorded work\n' > "$RIG_DIR/memory/PROGRESS.md"
  rm -rf "$RIG_DIR/memory/tips"
  only_tip kickoff-pending
  run_start
  if context | grep -Fq 'Run /rig-kickoff'; then return 1; fi
}

@test "#722: active task names the run and ship gate" {
  only_tip task-run-ship
  : > "$RIG_DIR/tasks/active/TASK_722.md"

  run_start
  context | grep -Fq 'a task file is active'
  context | grep -Fq 'Run /rig-execute'
  context | grep -Fq '/rig-ship'
}

@test "#722: the example task file is not an active task" {
  only_tip task-run-ship
  : > "$RIG_DIR/tasks/active/TASK_example.md"

  run_start
  if context | grep -Fq 'a task file is active'; then return 1; fi
}

@test "#722: an unrecorded recent PR merge suggests post-merge housekeeping" {
  printf 'log\n' > "$RIG_DIR/memory/PROGRESS.md"
  git -C "$REPO" checkout -q -b side
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m side -q
  git -C "$REPO" checkout -q main
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com \
    merge --no-ff -m 'Merge pull request #42 from example/side' side -q
  only_tip post-merge-recent

  run_start
  context | grep -Fq 'newest pull-request merge is not recorded in PROGRESS.md'
  context | grep -Fq 'Run /rig-post-merge'

  printf 'Merged PR #42\n' >> "$RIG_DIR/memory/PROGRESS.md"
  rm -f "$RIG_DIR/memory/tips/.tip-post-merge-recent-shown"
  run_start
  if context | grep -Fq 'Run /rig-post-merge'; then return 1; fi
}

@test "#722: a non-PR merge is not post-merge evidence" {
  printf 'log\n' > "$RIG_DIR/memory/PROGRESS.md"
  git -C "$REPO" checkout -q -b side
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m side -q
  git -C "$REPO" checkout -q main
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com \
    merge --no-ff -m "Merge branch 'side'" side -q
  only_tip post-merge-recent

  run_start
  if context | grep -Fq 'Run /rig-post-merge'; then return 1; fi
}

@test "#722: PROGRESS newer than the snapshot suggests status then wrap" {
  printf '## [2026-08-01] — work after the snapshot\n' > "$RIG_DIR/memory/PROGRESS.md"
  only_tip wrap-status

  run_start
  context | grep -Fq 'PROGRESS.md has entries newer than your context snapshot'
  context | grep -Fq 'Run /rig-status'
  context | grep -Fq '/rig-session-end'

  printf '## [2026-07-30] — older than the snapshot\n' > "$RIG_DIR/memory/PROGRESS.md"
  rm -f "$RIG_DIR/memory/tips/.tip-wrap-status-shown"
  run_start
  if context | grep -Fq 'entries newer than your context snapshot'; then return 1; fi
}

@test "#722: invalid settings JSON suggests the doctor" {
  printf '{not json\n' > "$REPO/.claude/settings.json"
  only_tip doctor-settings

  run_start
  context | grep -Fq '.claude/settings.json is not valid JSON'
  context | grep -Fq 'Run /rig-self-doctor'

  printf '{"hooks": {}}\n' > "$REPO/.claude/settings.json"
  rm -f "$RIG_DIR/memory/tips/.tip-doctor-settings-shown"
  run_start
  if context | grep -Fq 'Run /rig-self-doctor'; then return 1; fi
}

@test "#722: indexed feature docs suggest the feature-doc workflow" {
  mkdir -p "$REPO/docs/features"
  printf '# Docs index\n' > "$REPO/docs/INDEX.md"
  printf '# Auth\n' > "$REPO/docs/features/auth.md"
  only_tip feature-docs

  run_start
  context | grep -Fq 'indexed feature docs exist'
  context | grep -Fq 'Run /rig-doc-load'
  context | grep -Fq '/rig-doc-list'

  rm "$REPO/docs/INDEX.md"
  rm -f "$RIG_DIR/memory/tips/.tip-feature-docs-shown"
  run_start
  if context | grep -Fq 'indexed feature docs exist'; then return 1; fi
}

@test "#722: multiple session records suggest the sessions inventory" {
  touch "$RIG_DIR/memory/sessions/session-1.json" "$RIG_DIR/memory/sessions/session-2.json"
  only_tip session-records

  run_start
  context | grep -Fq 'multiple Rig session records'
  context | grep -Fq 'Run /rig-sessions'

  rm -f "$RIG_DIR/memory/sessions/"*.json
  : > "$RIG_DIR/memory/sessions/session-1.json"
  run bash -c 'REPO="$1" RIG_DIR="$2"; source "$3"; evidence_session_records' \
    _ "$REPO" "$RIG_DIR" "$RIG_DIR/contextual-tips.sh"
  [ "$status" -ne 0 ]
}

@test "#722: a hand-maintained Codex skill suggests the skills inventory" {
  mkdir -p "$REPO/.codex/skills/rig-sprint"
  : > "$REPO/.codex/skills/rig-sprint/SKILL.md"
  only_tip skills-inventory

  run_start
  context | grep -Fq 'hand-maintained Codex skill is installed'
  context | grep -Fq 'Run /rig-skills'

  rm -rf "$REPO/.codex/skills"
  rm -f "$RIG_DIR/memory/tips/.tip-skills-inventory-shown"
  run_start
  if context | grep -Fq 'Run /rig-skills'; then return 1; fi
}

@test "#722: a task closed after the last PROGRESS write suggests sweep" {
  mkdir -p "$RIG_DIR/tasks/done"
  printf 'log\n' > "$RIG_DIR/memory/PROGRESS.md"
  touch -t 202001010000 "$RIG_DIR/memory/PROGRESS.md"
  : > "$RIG_DIR/tasks/done/TASK_1.md"
  only_tip sweep-done-task

  run_start
  context | grep -Fq 'moved to tasks/done after the last PROGRESS.md write'
  context | grep -Fq 'Run /rig-loose-ends'

  touch -t 202001010000 "$RIG_DIR/tasks/done/TASK_1.md"
  : > "$RIG_DIR/memory/PROGRESS.md"
  rm -f "$RIG_DIR/memory/tips/.tip-sweep-done-task-shown"
  run_start
  if context | grep -Fq 'Run /rig-loose-ends'; then return 1; fi
}

@test "#722: a direct bin/rig call suggests the provider passthrough" {
  printf 'Ran bin/rig session list earlier.\n' > "$RIG_DIR/memory/PROGRESS.md"
  only_tip do-passthrough

  run_start
  context | grep -Fq 'this project calls the Rig CLI directly'
  context | grep -Fq 'Run /rig-cli'

  printf 'Ran python3 bin/rig-path.py earlier.\n' > "$RIG_DIR/memory/PROGRESS.md"
  rm -f "$RIG_DIR/memory/tips/.tip-do-passthrough-shown"
  run_start
  if context | grep -Fq 'Run /rig-cli'; then return 1; fi
}

@test "#722: a linked worktree suggests the worktree restore" {
  git -C "$REPO" worktree add -q -b wt-branch "$TEST_ROOT/wt"
  # A new worktree has only the fixture's committed tree, so copy the Rig
  # scaffolding and state the session-start hook needs.
  cp -a "$REPO/.claude" "$TEST_ROOT/wt/"
  mkdir -p "$TEST_ROOT/wt/bin" "$TEST_ROOT/wt/.rig/memory/sessions" "$TEST_ROOT/wt/.rig/tasks/active"
  cp "$REPO/bin/rig-path.py" "$TEST_ROOT/wt/bin/"
  cp "$RIG_DIR/contextual-tips.sh" "$TEST_ROOT/wt/.rig/"
  cp "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md" "$TEST_ROOT/wt/.rig/memory/"
  REPO="$TEST_ROOT/wt"
  RIG_DIR="$REPO/.rig"
  only_tip worktree-linked

  run_start
  context | grep -Fq 'this is a linked Git worktree'
  context | grep -Fq 'Run /rig-worktree'
}

@test "#722: a rule file that differs from its manifest hash suggests customization" {
  mkdir -p "$RIG_DIR/rules"
  printf 'project conventions\n' > "$RIG_DIR/rules/security.md"
  hash=$( { sha256sum "$RIG_DIR/rules/security.md" 2>/dev/null ||
    shasum -a 256 "$RIG_DIR/rules/security.md"; } | awk '{print $1}')
  {
    printf '# The Rig manifest\n'
    printf '%s  .rig/rules/security.md\n' "$hash"
  } > "$RIG_DIR/memory/.rig-manifest"
  only_tip customized-rules

  run_start
  if context | grep -Fq 'differs from its manifest hash'; then return 1; fi

  printf 'local change\n' >> "$RIG_DIR/rules/security.md"
  rm -rf "$RIG_DIR/memory/tips"
  only_tip customized-rules
  run_start
  context | grep -Fq 'differs from its manifest hash'
  context | grep -Fq '/rig-self-upgrade'
  context | grep -Fq 'docs/customizing.md'
}

@test "#722: customization resolves rule files from an external RIG_DIR" {
  use_external_rig
  printf 'project conventions\n' > "$RIG_DIR/rules/git-conventions.md"
  hash=$( { sha256sum "$RIG_DIR/rules/git-conventions.md" 2>/dev/null ||
    shasum -a 256 "$RIG_DIR/rules/git-conventions.md"; } | awk '{print $1}')
  {
    printf '# The Rig manifest\n'
    printf '%s  .rig/rules/git-conventions.md\n' "$hash"
  } > "$RIG_DIR/memory/.rig-manifest"
  only_tip customized-rules

  run_start
  if context | grep -Fq 'differs from its manifest hash'; then return 1; fi

  printf 'local change\n' >> "$RIG_DIR/rules/git-conventions.md"
  rm -rf "$RIG_DIR/memory/tips"
  only_tip customized-rules
  run_start
  context | grep -Fq 'differs from its manifest hash'
}

@test "#722: a large branch suggests the adversarial audit" {
  git -C "$REPO" checkout -q -b feature/large
  seq 1 401 > "$REPO/big.txt"
  git -C "$REPO" add big.txt
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit -m large -q
  only_tip redteam-scale

  run_start
  context | grep -Fq 'changes at least 400 lines against its base'
  context | grep -Fq 'Run /rig-redteam'

  git -C "$REPO" checkout -q main
  git -C "$REPO" checkout -q -b feature/small
  seq 1 10 > "$REPO/small.txt"
  git -C "$REPO" add small.txt
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit -m small -q
  rm -f "$RIG_DIR/memory/tips/.tip-redteam-scale-shown"
  run_start
  if context | grep -Fq 'Run /rig-redteam'; then return 1; fi
}

@test "#722: a snapshot that lost its marker suggests memory validation" {
  printf '# Context snapshot\nno freshness marker here\n' > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  only_tip memory-markers

  run_start
  context | grep -Fq 'missing its Last updated marker'
  context | grep -Fq 'Run /rig-memory-check'
}

@test "#722: a missing VERSION file suggests version then doctor" {
  : > "$RIG_DIR/memory/.rig-manifest"
  only_tip version-unknown

  run_start
  context | grep -Fq 'installed Rig VERSION file is missing'
  context | grep -Fq 'Run /rig-self-version'

  printf '1.2.3\n' > "$RIG_DIR/VERSION"
  rm -f "$RIG_DIR/memory/tips/.tip-version-unknown-shown"
  run_start
  if context | grep -Fq 'installed Rig VERSION file is missing'; then return 1; fi
}

@test "#722: an open review obligation suggests watch" {
  cat > "$RIG_DIR/tasks/active/TASK_722.md" <<'EOF'
# Task: watch

## Review obligation

| PR | Reviewed commit | Independent reviews | Status | Updated |
|---|---|---|---|---|
| #12 | — | 0 | pending-checks | 2026-12-01T00:00:00Z |
EOF
  only_tip watch-obligation

  run_start
  context | grep -Fq 'open review obligation'
  context | grep -Fq '/rig-watch-ci'

  python3 - "$RIG_DIR/tasks/active/TASK_722.md" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
path.write_text(path.read_text().replace('pending-checks', 'merged'))
PY
  rm -f "$RIG_DIR/memory/tips/.tip-watch-obligation-shown"
  run_start
  if context | grep -Fq '/rig-watch-ci'; then return 1; fi
}

@test "#722: repeated dated failures suggest learn" {
  printf '## [2026-08-01] — first failure\n## [2026-08-02] — second failure\n' \
    > "$RIG_DIR/memory/ERRORS.md"
  only_tip learn-repeated

  run_start
  context | grep -Fq 'two or more dated failures'
  context | grep -Fq 'Run /rig-learn'

  printf '## [2026-08-01] — only one failure\n' > "$RIG_DIR/memory/ERRORS.md"
  rm -f "$RIG_DIR/memory/tips/.tip-learn-repeated-shown"
  run_start
  if context | grep -Fq 'Run /rig-learn'; then return 1; fi
}

@test "#722: an interrupted upgrade left evidence and suggests upgrade" {
  mkdir -p "$REPO/.rig-backup/.in-progress"
  : > "$REPO/.rig-backup/.in-progress/.journal"
  only_tip upgrade-interrupted

  run_start
  context | grep -Fq 'recovery journal or conflict report'
  context | grep -Fq 'Run /rig-self-upgrade'

  rm -rf "$REPO/.rig-backup"
  rm -f "$RIG_DIR/memory/tips/.tip-upgrade-interrupted-shown"
  run_start
  if context | grep -Fq 'Run /rig-self-upgrade'; then return 1; fi
}

@test "#722: an external RIG_DIR upgrade journal is upgrade evidence" {
  use_external_rig
  mkdir -p "$RIG_DIR/.rig-backup/.in-progress"
  : > "$RIG_DIR/.rig-backup/.in-progress/.journal"
  only_tip upgrade-interrupted

  run_start
  context | grep -Fq 'recovery journal or conflict report'
  context | grep -Fq 'Run /rig-self-upgrade'
}

@test "#722: many simultaneous signals still emit at most one tip" {
  : > "$REPO/PROJECT_BRIEF.md"
  : > "$RIG_DIR/tasks/active/TASK_722.md"
  touch "$RIG_DIR/memory/sessions/session-1.json" "$RIG_DIR/memory/sessions/session-2.json"
  mkdir -p "$REPO/.codex/skills/rig-sprint"
  : > "$REPO/.codex/skills/rig-sprint/SKILL.md"
  printf '## [2026-08-01] — one\n## [2026-08-02] — two\n' > "$RIG_DIR/memory/ERRORS.md"

  run_start
  [ "$(tip_count)" -eq 1 ]
}

# ── #722: person-facing entry points ─────────────────────────────────────────

@test "#722: --list prints every tip and spends no sentinel" {
  run env REPO="$REPO" RIG_DIR="$RIG_DIR" bash "$RIG_DIR/contextual-tips.sh" --list
  [ "$status" -eq 0 ]
  local id
  for id in $(catalog_ids); do
    printf '%s\n' "$output" | grep -Eq "^${id}[[:space:]]" || {
      echo "not listed: $id"
      return 1
    }
  done
  printf '%s\n' "$output" | grep -Fq 'Rig tip (workflow)'
  [ ! -d "$RIG_DIR/memory/tips" ]
}

@test "#722: --show prints one tip on request without spending a sentinel" {
  run env REPO="$REPO" RIG_DIR="$RIG_DIR" bash "$RIG_DIR/contextual-tips.sh" --show debug-errors
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -Fq 'ERRORS.md contains a recorded failure'
  printf '%s\n' "$output" | grep -Fq 'Run /rig-debug'
  [ ! -d "$RIG_DIR/memory/tips" ]

  run env REPO="$REPO" RIG_DIR="$RIG_DIR" bash "$RIG_DIR/contextual-tips.sh" --show no-such-tip
  [ "$status" -eq 4 ]
}

@test "#722: --reset clears one sentinel or all sentinels" {
  mkdir -p "$RIG_DIR/memory/tips"
  : > "$RIG_DIR/memory/tips/.tip-debug-errors-shown"
  : > "$RIG_DIR/memory/tips/.tip-sprint-shown"

  run env REPO="$REPO" RIG_DIR="$RIG_DIR" bash "$RIG_DIR/contextual-tips.sh" --reset debug-errors
  [ "$status" -eq 0 ]
  [ ! -e "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]
  [ -e "$RIG_DIR/memory/tips/.tip-sprint-shown" ]

  # A known id with no sentinel is a no-op success; an unknown id is an error.
  run env REPO="$REPO" RIG_DIR="$RIG_DIR" bash "$RIG_DIR/contextual-tips.sh" --reset debug-errors
  [ "$status" -eq 0 ]

  run env REPO="$REPO" RIG_DIR="$RIG_DIR" bash "$RIG_DIR/contextual-tips.sh" --reset no-such-tip
  [ "$status" -eq 4 ]
  [ -e "$RIG_DIR/memory/tips/.tip-sprint-shown" ]

  run env REPO="$REPO" RIG_DIR="$RIG_DIR" bash "$RIG_DIR/contextual-tips.sh" --reset
  [ "$status" -eq 0 ]
  [ ! -e "$RIG_DIR/memory/tips/.tip-sprint-shown" ]
}

@test "#722: --list rejects catalog rows with a malformed identifier" {
  run bash -c 'REPO="$1" RIG_DIR="$2"; source "$3"
    tip_catalog() { printf "%s\n" "10|BAD ID|evidence|suppression|first" "20|ok-id|evidence|suppression|second"; }
    contextual_tips_list' _ "$REPO" "$RIG_DIR" "$RIG_DIR/contextual-tips.sh"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -q 'ok-id'
  if printf '%s\n' "$output" | grep -Fq 'BAD ID'; then return 1; fi
}

@test "#722: --list renders the active provider's invocation" {
  run env REPO="$REPO" RIG_DIR="$RIG_DIR" RIG_AGENT=codex \
    bash "$RIG_DIR/contextual-tips.sh" --list
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -Fq '$rig-debug'
  if printf '%s\n' "$output" | grep -Fq 'Run /rig-debug'; then return 1; fi

  run env REPO="$REPO" RIG_DIR="$RIG_DIR" RIG_AGENT=opencode \
    bash "$RIG_DIR/contextual-tips.sh" --list
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -Fq 'Run /rig-debug'
}

@test "#722: rig-help and README document the tips entry point" {
  grep -Fq 'bash "$RIG_DIR/contextual-tips.sh" --list' \
    "$BATS_TEST_DIRNAME/../templates/project/.claude/commands/rig-help.md"
  grep -Fq 'docs/rig-tips.md' \
    "$BATS_TEST_DIRNAME/../templates/project/.claude/commands/rig-help.md"
  grep -Fq 'contextual-tips.sh" --list' "$BATS_TEST_DIRNAME/../README.md"
  grep -Fq 'docs/rig-tips.md' "$BATS_TEST_DIRNAME/../README.md"
}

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
  mkdir -p "$REPO/bin"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$REPO/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/.rig/contextual-tips.sh" \
    "$RIG_DIR/contextual-tips.sh"
  for command in rig-debug rig-gaps rig-review rig-sprint rig-task rig-session-name; do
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
  [ ! -e "$RIG_DIR/memory/tips/.tip-rig-gaps-shown" ]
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
  context | grep -Fq '/rig-gaps'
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
  printf 'Previously ran /rig-gaps for this project.\n' > "$RIG_DIR/memory/PROGRESS.md"

  run_start

  if context | grep -Eq '/rig-debug|/rig-gaps'; then return 1; fi
  [ ! -e "$RIG_DIR/memory/tips/.tip-debug-errors-shown" ]
  [ ! -e "$RIG_DIR/memory/tips/.tip-rig-gaps-shown" ]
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
  context | grep -Fq 'Run /rig-gaps'
}

@test "new context: reviewable feature branch suggests code review" {
  git -C "$REPO" checkout -q -b feature/review-me
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m one -q
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m two -q

  run_start

  context | grep -Fq 'at least two commits ahead'
  context | grep -Fq 'Run /rig-review'
}

@test "new context: reviewable-branch tip measures against the configured base branch" {
  printf 'base-branch: develop\n' > "$REPO/CLAUDE.md"
  git -C "$REPO" checkout -q -b develop
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m d1 -q
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m d2 -q

  # On the configured base itself: no code-review tip, even though it is two
  # commits ahead of main.
  run_start
  run context
  [[ "$output" != *'Run /rig-review'* ]] || return 1

  # One commit ahead of develop (three ahead of main): still not reviewable.
  git -C "$REPO" checkout -q -b feature/on-develop
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m f1 -q
  run_start
  run context
  [[ "$output" != *'Run /rig-review'* ]] || return 1

  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m f2 -q
  run_start
  context | grep -Fq 'Run /rig-review'
}

@test "new context: reviewable-branch tip falls back to origin/<base> and accepts a quoted base" {
  printf 'base-branch: "develop"\n' > "$REPO/CLAUDE.md"
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m d1 -q
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m d2 -q
  # Fresh-clone shape: the configured base exists only as origin/develop.
  git -C "$REPO" update-ref refs/remotes/origin/develop HEAD
  git -C "$REPO" checkout -q -b feature/from-clone
  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m f1 -q
  run_start
  run context
  [[ "$output" != *'Run /rig-review'* ]] || return 1

  git -C "$REPO" -c user.name=Test -c user.email=test@example.com commit --allow-empty -m f2 -q
  run_start
  context | grep -Fq 'Run /rig-review'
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

@test "mode relevance: catalog emits nothing outside startup and resume" {
  run bash -c 'source "$1"; REPO="$2" RIG_DIR="$3" RIG_TIP_SOURCE=compact collect_contextual_tip' \
    _ "$RIG_DIR/contextual-tips.sh" "$REPO" "$RIG_DIR"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -d "$RIG_DIR/memory/tips" ]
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

@test "#897: README scopes tips to providers that actually inject them" {
  grep -Fq 'Tips are delivered by the Claude Code and Codex' \
    "$BATS_TEST_DIRNAME/../README.md"
  grep -Fq 'OpenCode sessions do not receive tips yet' \
    "$BATS_TEST_DIRNAME/../README.md"
}

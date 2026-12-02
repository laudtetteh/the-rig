#!/usr/bin/env bats
#
# tests/test_notifications_provider_scope.bats — issue #831
#
# `--notifications` is a global-layer capability. It used to be implemented
# only inside the Claude global branch: a Codex-only global install accepted
# the flag, printed nothing, and wrote nothing, while still suppressing the
# interactive prompt. The Codex hook adapter only looked for
# ~/.claude/bin/rig-notify, so it stayed inert on a Codex-only machine.
#
# The Codex global layer now installs ~/.agents/bin/rig-notify (which the
# project .codex adapter invokes) and every invocation that cannot apply the
# flag prints an actionable warning instead of silently discarding it.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  mkdir -p "$TEST_HOME"
}

teardown() { rm -rf "$TEST_ROOT"; }

@test "Codex global install delivers an executable notifier without a Claude layer" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent codex --notifications --strategy merge
  [ "$status" -eq 0 ]

  [ -f "$TEST_HOME/.agents/bin/rig-notify" ]
  [ -x "$TEST_HOME/.agents/bin/rig-notify" ]
  [ ! -e "$TEST_HOME/.claude" ]

  grep -Fq '.agents/bin/rig-notify' "$TEST_HOME/.agents/.rig-global-manifest"
  grep -Fq '"owner": "rig"' "$TEST_HOME/.agents/.rig-global-manifest.json"
  grep -Fq '"provider": "codex"' "$TEST_HOME/.agents/.rig-global-manifest.json"
}

@test "the Codex hook adapter resolves the Codex-global notifier" {
  # The adapter is what actually fires the notification at runtime. Assert the
  # shipped template consults ~/.agents before the legacy Claude fallback, so
  # the installed helper is a real notification path rather than a dead file.
  grep -Fq '"$HOME/.agents/bin/rig-notify"' \
    "$REPO_ROOT/templates/project/.codex/hooks/rig-adapter.sh"
  grep -Fq '"$HOME/.claude/bin/rig-notify"' \
    "$REPO_ROOT/templates/project/.codex/hooks/rig-adapter.sh"
}

@test "Codex notifications stay executable after an upgrade-strategy install" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent codex --strategy upgrade
  [ "$status" -eq 0 ]

  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent codex --notifications --strategy upgrade
  [ "$status" -eq 0 ]

  [ -x "$TEST_HOME/.agents/bin/rig-notify" ]
}

@test "Claude notifications are unchanged and do not install a Codex helper" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent claude --notifications --strategy merge
  [ "$status" -eq 0 ]

  [ -x "$TEST_HOME/.claude/bin/rig-notify" ]
  grep -Fq "bash $TEST_HOME/.claude/bin/rig-notify" "$TEST_HOME/.claude/settings.json"
  [ ! -e "$TEST_HOME/.agents/bin/rig-notify" ]
}

@test "a symlinked Codex notifier destination warns and is not written through" {
  mkdir -p "$TEST_HOME/.agents" "$TEST_ROOT/outside"
  ln -s "$TEST_ROOT/outside" "$TEST_HOME/.agents/bin"

  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent codex --notifications --strategy merge
  [ "$status" -eq 0 ]

  [ ! -e "$TEST_ROOT/outside/rig-notify" ]
  case "$output" in
    *"Skipped Codex notification helper due to a conflicting destination"*) ;;
    *) return 1 ;;
  esac
}

@test "--notifications with --project-only warns instead of silently doing nothing" {
  local project="$TEST_ROOT/project"
  mkdir -p "$project"
  git -C "$project" init -q

  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only \
    --target "$project" --tracking repo --notifications --strategy merge
  [ "$status" -eq 0 ]

  case "$output" in
    *"--notifications requires the global layer"*) ;;
    *) return 1 ;;
  esac
  [ ! -e "$TEST_HOME/.claude/bin/rig-notify" ]
  [ ! -e "$TEST_HOME/.agents/bin/rig-notify" ]
  [ ! -e "$project/.agents/bin/rig-notify" ]
}

@test "--notifications with no global agent warns instead of silently doing nothing" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent none --notifications --strategy merge
  [ "$status" -eq 0 ]

  case "$output" in
    *"--notifications has no target"*) ;;
    *) return 1 ;;
  esac
  [ ! -e "$TEST_HOME/.agents/bin/rig-notify" ]
}

@test "install help states the provider scope of --notifications" {
  run bash "$INSTALLER" --help
  [ "$status" -eq 0 ]

  case "$output" in
    *"Global layer only; has no effect with --project-only."*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"Claude: installs \$CLAUDE_CONFIG_DIR/bin/rig-notify"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"Codex: installs \$CODEX_HOME/bin/rig-notify"*) ;;
    *) return 1 ;;
  esac
}

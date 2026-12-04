#!/usr/bin/env bats
#
# tests/test_install_893_recover_global.bats — issue #893
#
# --recover looked for a global transaction under $CLAUDE_DIR while the
# installer writes global backups under the guard base ($HOME), then printed
# "Recovery complete." even though nothing was restored. It also depended on
# a provider selector, so --recover --global-only with no selector exited at
# the all-layers-none gate before recovery ran.
#
# These tests seed an interrupted transaction at the real locations and assert
# recovery with no selector.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
}

teardown() { rm -rf "$TEST_ROOT"; }

seed_saved_global_none() {
  mkdir -p "$TEST_HOME/.rig"
  printf '%s\n' '{"schema":"https://the-rig.dev/schemas/install-targets/v1","schema_version":1,"layer":"global","agents":[]}' \
    > "$TEST_HOME/.rig/install-targets.json"
}

@test "recover restores a global transaction under HOME with no selector (#893)" {
  mkdir -p "$TEST_HOME/.claude"
  printf 'original brain\n' > "$TEST_HOME/.claude/CLAUDE.md"
  printf 'created by interrupted run\n' > "$TEST_HOME/.claude/created-by-interrupted.txt"
  seed_saved_global_none

  local transaction="$TEST_HOME/.rig-backup/.in-progress"
  mkdir -p "$transaction/.claude"
  printf 'restored brain\n' > "$transaction/.claude/CLAUDE.md"
  printf 'backup\t.claude/CLAUDE.md\ncreated\t.claude/created-by-interrupted.txt\n' \
    > "$transaction/.journal"

  run env HOME="$TEST_HOME" bash "$INSTALLER" --recover --global-only
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_HOME/.claude/CLAUDE.md")" = "restored brain" ]
  [ ! -e "$TEST_HOME/.claude/created-by-interrupted.txt" ]
  [ ! -e "$transaction" ]
  [[ "$output" == *"Recovery complete."* ]] || return 1
}

@test "recover without a transaction does not claim success (#893)" {
  seed_saved_global_none
  run env HOME="$TEST_HOME" bash "$INSTALLER" --recover --global-only
  [ "$status" -eq 0 ]
  [[ "$output" != *"Recovery complete."* ]] || return 1
}

@test "project-layer recovery still runs for --project-only (#893)" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy merge
  [ "$status" -eq 0 ]

  mkdir -p "$TEST_PROJECT/.rig-backup/.in-progress/.rig/memory"
  printf 'restored project file\n' \
    > "$TEST_PROJECT/.rig-backup/.in-progress/.rig/memory/recovered.txt"
  printf 'backup\t.rig/memory/recovered.txt\n' \
    > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"

  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --recover --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_PROJECT/.rig/memory/recovered.txt")" = "restored project file" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
}

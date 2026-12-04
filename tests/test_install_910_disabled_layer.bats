#!/usr/bin/env bats
#
# tests/test_install_910_disabled_layer.bats — issue #910
#
# A --project-only run reported global=claude in the text matrix and
# layers.global.agents=["claude"] in the preflight JSON even though the global
# layer was disabled and nothing was written there. A disabled layer must
# report no provider.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
}

teardown() { rm -rf "$TEST_ROOT"; }

@test "a project-only run reports no global provider in text and JSON (#910)" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --project-only --project-agent codex --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  [[ "$output" == *"Target matrix: global=disabled project=codex"* ]] || return 1

  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --preflight --json --project-only --project-agent codex \
    --target "$TEST_PROJECT" --project-name Test --tracking repo
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e \
    '.layers.global.enabled == false and .layers.global.agents == [] and .layers.project.agents == ["codex"]' \
    >/dev/null
}

@test "a global-only run reports no project provider in text and JSON (#910)" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent claude --strategy merge
  [ "$status" -eq 0 ]
  [[ "$output" == *"Target matrix: global=claude project=disabled"* ]] || return 1

  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --preflight --json --global-only --global-agent claude
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e \
    '.layers.project.enabled == false and .layers.project.agents == [] and .layers.global.agents == ["claude"]' \
    >/dev/null
}

@test "a both-layers run keeps both providers (#910)" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --preflight --json --global-agent both --project-agent both \
    --target "$TEST_PROJECT" --project-name Test --tracking repo
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e \
    '.layers.global.enabled == true and .layers.project.enabled == true and .layers.global.agents == ["claude","codex"] and .layers.project.agents == ["claude","codex"]' \
    >/dev/null
}

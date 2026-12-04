#!/usr/bin/env bats
#
# tests/test_upgrade_906_stale_providers.bats — issue #906
#
# The global stale-manifest audit always read the Claude manifest, even on a
# Codex-only upgrade. Deleting ~/.claude and upgrading Codex therefore printed
# "Stale/missing tracked artifacts: 0" while the Codex manifest still tracked
# four missing .claude/rig-rules/* files.
#
# These tests seed that exact state and require per-provider reporting.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  mkdir -p "$TEST_HOME"
}

teardown() { rm -rf "$TEST_ROOT"; }

install_both() {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent both --strategy merge
  [ "$status" -eq 0 ]
}

@test "a Codex-only upgrade audits the Codex manifest and names missing rule files (#906)" {
  install_both
  [ -f "$TEST_HOME/.agents/.rig-global-manifest" ]
  [ -f "$TEST_HOME/.claude/rig-rules/workflow.md" ]

  rm -rf "$TEST_HOME/.claude"

  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent codex --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stale/missing tracked artifacts: 4"* ]] || return 1
  [[ "$output" == *"codex-global:missing:.claude/rig-rules/workflow.md"* ]] || return 1
  [[ "$output" == *"codex-global:missing:.claude/rig-rules/git-conventions.md"* ]] || return 1
}

@test "a Claude-only upgrade keeps the existing single-provider summary (#906)" {
  install_both
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent claude --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stale/missing tracked artifacts: 0"* ]] || return 1
  [[ "$output" != *"codex-global:missing:"* ]] || return 1
}

@test "a provider no longer selected is reported as a preserved layer (#906)" {
  install_both

  # Make the preserved Claude layer have one stale entry so the report cannot
  # look like a clean zero by accident.
  python3 - "$TEST_HOME/.claude/.rig-global-manifest.json" \
    "$TEST_HOME/.claude/.rig-global-manifest" <<'PY'
import json, sys
metadata, flat = sys.argv[1:]
data = json.load(open(metadata))
data["entries"][".claude/retired-command.md"] = {
    "sha256": "deadbeef", "owner": "user", "source": "claude-native",
    "type": "file", "mode": "644", "installer_version": "0.0.1",
}
json.dump(data, open(metadata, "w"), indent=2, sort_keys=True)
with open(flat, "a") as fh:
    fh.write("deadbeef  .claude/retired-command.md\n")
PY

  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent codex --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Preserved"* ]] || return 1
  [[ "$output" == *"claude"* ]] || return 1
  [[ "$output" == *"preserved-claude:missing:.claude/retired-command.md"* ]] || return 1
  [[ "$output" == *"Stale/missing tracked artifacts: 0"* ]] || return 1
}

#!/usr/bin/env bats
#
# tests/test_opencode_delivery_breadth.bats — #785 workstream E.
#
# Two delivery surfaces were never exercised for OpenCode V2.4.2: a global
# tier, and TUI sessions. The live fixture answers both:
#
#   global  a global config root exists at $XDG_CONFIG_HOME/opencode (default
#           ~/.config/opencode) and delivers config, commands, skills, plugins,
#           and AGENTS.md. The Rig's current global layer targets ~/.claude:
#           global skills there are discovered, but ~/.claude/CLAUDE.md is not
#           loaded as instructions, so OpenCode global selection stays rejected.
#   tui     a TUI session driven through a PTY exposes the same plugin hooks and
#           native `ses_` identity as the standalone CLI.
#
# The live test is gated and skips cleanly without the exact binary.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/delivery-breadth-contract.py"
}

@test "delivery-breadth fixture pins 2.4.2 and probes global and TUI" {
  [ -f "$FIXTURE" ]
  run grep -F 'EXPECTED = "2.4.2"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'def run_global_cli' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'def run_tui' "$FIXTURE"
  [ "$status" -eq 0 ]
  # The legacy ~/.claude probe is the evidence for the installer decision.
  run grep -F 'legacy_skill_marker_persisted' "$FIXTURE"
  [ "$status" -eq 0 ]
}

@test "OpenCode global selection stays rejected while the Rig global layer is ~/.claude" {
  run grep -F 'OpenCode global support is unavailable; select OpenCode only for the project layer' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F '"unsupported-opencode-global"' "$REPO_ROOT/installer/render-preflight.py"
  [ "$status" -eq 0 ]
  run grep -F '"global_delivery":"unsupported"' "$REPO_ROOT/installer/render-preflight.py"
  [ "$status" -eq 0 ]
}

@test "the acceptance record names the global and TUI evidence" {
  run grep -F 'delivery-breadth-contract.py' "$REPO_ROOT/docs/opencode-parity-acceptance-matrix.md"
  [ "$status" -eq 0 ]
  run grep -F 'delivery-breadth-contract.py' "$REPO_ROOT/docs/opencode-runtime-contract.md"
  [ "$status" -eq 0 ]
}

@test "V2.4.2 global tier and TUI sessions behave as recorded" {
  [ "${RIG_OPENCODE_DELIVERY_BREADTH_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_DELIVERY_BREADTH_LIVE=1 for the exact installed V2.4.2 delivery-breadth probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run python3 "$FIXTURE" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys

evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2", evidence
global_cli = evidence["global"]["cli"]
assert global_cli["exit"] == 0, global_cli
assert global_cli["global_plugin_loaded"] is True, global_cli
assert global_cli["global_plugin_versions"] == ["2.4.2"], global_cli
assert global_cli["global_agents_in_prompt"] == 1, global_cli
assert global_cli["legacy_global_agents_in_prompt"] == 0, global_cli

discovery = evidence["global"]["discovery"]
assert len(discovery["config_document_paths"]) == 1, discovery
assert len(discovery["config_directory_paths"]) == 1, discovery
assert discovery["global_command_status"] == 204, discovery
assert discovery["global_command_marker_persisted"] is True, discovery
assert discovery["global_skill_status"] == 204, discovery
assert discovery["global_skill_marker_persisted"] is True, discovery
# ~/.claude/skills is already visible to OpenCode, which is why the installer
# decision rests on instructions rather than on skills.
assert discovery["legacy_skill_status"] == 204, discovery
assert discovery["legacy_skill_marker_persisted"] is True, discovery
assert discovery["missing_skill_status"] == 404, discovery

tui = evidence["tui"]
assert tui["setup_version"] == "2.4.2", tui
assert tui["prompt_session_id_is_native"] is True, tui
assert {"prompt", "title", "context"} <= set(tui["hooks_fired"]), tui
assert tui["execute_before_tool"] == "write", tui
assert tui["execute_before_matches_prompt"] is True, tui
assert tui["tool_side_effect_observed"] is True, tui
PY
}

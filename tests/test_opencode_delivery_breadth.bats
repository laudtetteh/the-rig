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

@test "delivery-breadth fixture pins 2.4.2 and probes global, TUI, and tips" {
  [ -f "$FIXTURE" ]
  run grep -F 'EXPECTED = "2.4.2"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'def run_global_cli' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'def run_tui' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'def run_tips' "$FIXTURE"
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

  # Assert the behavior, not a source literal: preflight derives these fields
  # from installer/opencode-capabilities.json (#933).
  mkdir -p "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/global" "$BATS_TEST_TMPDIR/project"
  cat > "$BATS_TEST_TMPDIR/bin/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$BATS_TEST_TMPDIR/bin/opencode"
  run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" python3 "$REPO_ROOT/installer/render-preflight.py" \
    --manifest "$REPO_ROOT/installer/capabilities.v1.json" --version 1.35.0 --operation install \
    --global-agent opencode --global-enabled --project-agent none \
    --global-destination "$BATS_TEST_TMPDIR/global" --project-destination "$BATS_TEST_TMPDIR/project"
  # Global selection is rejected, so preflight exits nonzero; its JSON is still
  # the contract this test reads.
  python3 - "$REPO_ROOT" "$output" <<'PY'
import json
import sys

root = sys.argv[1]
sys.path.insert(0, root + "/installer")
import opencode_workflow_contract as contract

payload = json.loads(sys.argv[2])
assert any(error["code"] == "unsupported-opencode-global" for error in payload["errors"]), payload
assert payload["ok"] is False, payload
opencode = payload["capabilities"]["opencode"]
assert opencode["global_delivery"] == "unsupported", opencode
observed = [name for name in ("prompt_context_observation", "compaction_observation", "end_observed")
            if contract.CAPABILITIES[name]["status"] == "delivered"]
expected_lifecycle = ("observation-only" if len(observed) == 3
                      else "partial-observation" if observed else "unsupported")
assert opencode["lifecycle"] == expected_lifecycle, opencode
PY

  # Non-vacuous: a manifest change moves the reported field.
  cp -R "$REPO_ROOT/installer" "$BATS_TEST_TMPDIR/fixture-installer"
  python3 - "$BATS_TEST_TMPDIR/fixture-installer/opencode-capabilities.json" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
data = json.loads(path.read_text(encoding="utf-8"))
for row in data["capabilities"]:
    if row["id"] == "global_delivery":
        row["status"] = "delivered"
path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY
  run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" python3 "$BATS_TEST_TMPDIR/fixture-installer/render-preflight.py" \
    --manifest "$BATS_TEST_TMPDIR/fixture-installer/capabilities.v1.json" --version 1.35.0 --operation install \
    --global-agent opencode --global-enabled --project-agent none \
    --global-destination "$BATS_TEST_TMPDIR/global" --project-destination "$BATS_TEST_TMPDIR/project"
  python3 - "$output" <<'PY'
import json
import sys

opencode = json.loads(sys.argv[1])["capabilities"]["opencode"]
assert opencode["global_delivery"] == "supported", opencode
PY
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

# #897: the shipped adapter delivers exactly one catalog tip through the
# mutation-proven context.system part, once per session, and nothing without
# qualifying local evidence.
with_evidence = evidence["tips"]["with_evidence"]
assert with_evidence["exit"] == 0, with_evidence
assert with_evidence["model_requests"] >= 2, with_evidence
assert with_evidence["tool_side_effect_observed"] is True, with_evidence
assert with_evidence["tip_marker_occurrences"] == 1, with_evidence
assert max(with_evidence["per_request_counts"] or [0]) == 1, with_evidence
assert with_evidence["tip_injected_records"] == 1, with_evidence
assert with_evidence["invocation_rendered"] is True, with_evidence

without_evidence = evidence["tips"]["without_evidence"]
assert without_evidence["exit"] == 0, without_evidence
assert without_evidence["model_requests"] >= 2, without_evidence
assert without_evidence["tip_marker_occurrences"] == 0, without_evidence
assert without_evidence["tip_injected_records"] == 0, without_evidence
assert without_evidence["invocation_rendered"] is False, without_evidence
PY
}

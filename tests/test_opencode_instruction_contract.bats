#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/discovery-contract.sh"
}

@test "instruction evidence distinguishes provider warmup from the final instruction-bearing request" {
  python3 - "$REPO_ROOT/tests/fixtures/opencode/runtime-evidence.json" "$REPO_ROOT/docs/opencode-runtime-contract.md" "$FIXTURE" <<'PY'
import json
import pathlib
import sys

evidence = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
doc = pathlib.Path(sys.argv[2]).read_text(encoding="utf-8")
fixture = pathlib.Path(sys.argv[3]).read_text(encoding="utf-8")
v2 = next(candidate for candidate in evidence["candidates"] if candidate["version"] == "2.4.2")
assert v2["fixture_results"]["root_nested_instruction_loading"] == "verified_for_exact_v2_4_2_standalone_run"
assert "prompt_capture_control" in fixture
assert "matching[-1]" in fixture
assert "ROOT_DISCOVERY_REQUEST" in fixture and "NESTED_DISCOVERY_REQUEST" in fixture
assert "earlier fixture selected the first request" in doc.lower()
assert v2["support_claim"] is False
PY
}

@test "pinned V2 probe captures root and nested AGENTS precedence exactly once" {
  [ "${OPENCODE_INSTRUCTION_LIVE:-0}" = "1" ] || skip "set OPENCODE_INSTRUCTION_LIVE=1 to run the pinned V2.4.2 instruction probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the pinned V2.4.2 binary"
  [ "${EXPECTED_VERSION:-}" = "2.4.2" ] || skip "set EXPECTED_VERSION=2.4.2"

  local actual_hash
  actual_hash="$(shasum -a 256 "$OPENCODE_BIN" | awk '{print $1}')"
  [ "$actual_hash" = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649" ]

  run env OPENCODE_BIN="$OPENCODE_BIN" EXPECTED_VERSION="2.4.2" bash "$FIXTURE"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json
import sys

result = json.loads(sys.argv[1])["results"]["root_nested_instructions"]
assert result["prompt_capture_control"] == "verified"
assert result["status"] == "verified"
for name, request in result["requests"].items():
    assert request["prompt_capture_control"] == "verified_user_request_marker_received"
    assert request["status"] == "verified"
    assert request["matching_request_count"] >= 2
    expected = {"ROOT_AGENTS_DISCOVERY_MARKER": 1, "ROOT_CLAUDE_DISCOVERY_MARKER": 0,
                "NESTED_AGENTS_DISCOVERY_MARKER": int(name == "NESTED_DISCOVERY_REQUEST"),
                "NESTED_CLAUDE_DISCOVERY_MARKER": 0}
    assert request["marker_counts"] == expected
PY
}

@test "pinned V2 project config loads root and nested CLAUDE instructions exactly once" {
  [ "${OPENCODE_INSTRUCTION_LIVE:-0}" = "1" ] || skip "set OPENCODE_INSTRUCTION_LIVE=1 for pinned V2.4.2"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the pinned V2.4.2 binary"
  run python3 "$REPO_ROOT/tests/fixtures/opencode/instruction-config-contract.py" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json
import sys
result = json.loads(sys.argv[1])
assert result["version"] == "2.4.2"
assert result["no_agents_files"] is True
assert result["results"]["ROOT_DISCOVERY_REQUEST"]["root_claude"] == 1
assert result["results"]["ROOT_DISCOVERY_REQUEST"]["nested_claude"] == 0
assert result["results"]["NESTED_DISCOVERY_REQUEST"]["root_claude"] == 1
assert result["results"]["NESTED_DISCOVERY_REQUEST"]["nested_claude"] == 1
PY
}

@test "pinned V2 default fallback loads CLAUDE without an instructions config" {
  [ "${OPENCODE_INSTRUCTION_LIVE:-0}" = "1" ] || skip "set OPENCODE_INSTRUCTION_LIVE=1 for pinned V2.4.2"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the pinned V2.4.2 binary"
  run python3 "$REPO_ROOT/tests/fixtures/opencode/instruction-config-contract.py" "$OPENCODE_BIN" --fallback
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json
import sys
result = json.loads(sys.argv[1])
assert result["instruction_mode"] == "default_claude_fallback"
assert result["project_config"] == "disposable mock-provider config without instructions"
assert result["no_agents_files"] is True
assert result["results"]["ROOT_DISCOVERY_REQUEST"]["matching_requests"] >= 2
assert result["results"]["ROOT_DISCOVERY_REQUEST"]["root_claude"] == 1
assert result["results"]["ROOT_DISCOVERY_REQUEST"]["nested_claude"] == 0
assert result["results"]["NESTED_DISCOVERY_REQUEST"]["root_claude"] == 1
assert result["results"]["NESTED_DISCOVERY_REQUEST"]["nested_claude"] == 1
PY
}

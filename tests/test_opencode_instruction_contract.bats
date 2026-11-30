#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/discovery-contract.sh"
}

@test "instruction evidence distinguishes a captured user-prompt control from absent file markers" {
  python3 - "$REPO_ROOT/tests/fixtures/opencode/runtime-evidence.json" "$REPO_ROOT/docs/opencode-runtime-contract.md" "$FIXTURE" <<'PY'
import json
import pathlib
import sys

evidence = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
doc = pathlib.Path(sys.argv[2]).read_text(encoding="utf-8")
fixture = pathlib.Path(sys.argv[3]).read_text(encoding="utf-8")
v2 = next(candidate for candidate in evidence["candidates"] if candidate["version"] == "2.4.2")
assert v2["fixture_results"]["root_nested_instruction_loading"] == "inconclusive_conflicting_observations"
assert "prompt_capture_control" in fixture
assert "ROOT_DISCOVERY_REQUEST" in fixture and "NESTED_DISCOVERY_REQUEST" in fixture
assert "prompt-capture control" in doc.lower()
assert v2["support_claim"] is False
PY
}

@test "pinned V2 probe captures the request controls before reporting instruction markers" {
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
assert result["status"] == "inconclusive"
for request in result["requests"].values():
    assert request["prompt_capture_control"] == "verified_user_request_marker_received"
    assert request["status"] == "conflicted_with_prior_manual_observation"
    assert set(request["observed_marker_counts"].values()) == {0}
PY
}

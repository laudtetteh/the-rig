#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/discovery-contract.sh"
  TEST_ROOT="$(mktemp -d)"
  FAKE_OPENCODE="$TEST_ROOT/opencode"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

write_v1_fake() {
  cat > "$FAKE_OPENCODE" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
  --version) printf '1.18.10\n' ;;
  --help) printf 'Commands: debug config\n' ;;
  debug)
    case "$2" in
      config) printf '{"command":{"rig-probe":{"template":"Emit V1_COMMAND_DISCOVERY_MARKER only."}}}\n' ;;
      skill) printf '[{"name":"rig-probe"}]\n' ;;
      *) exit 64 ;;
    esac
    ;;
  *) exit 64 ;;
esac
FAKE
  chmod +x "$FAKE_OPENCODE"
}

@test "rejects unreviewed candidate versions before executing probes" {
  write_v1_fake
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION="2.4.20" bash "$FIXTURE"
  [ "$status" -eq 65 ]
  [[ "$output" == *"No discovery contract for OpenCode 2.4.20"* ]] || return 1
}

@test "fails when candidate binary version drifts from the pinned contract" {
  write_v1_fake
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION="2.4.2" bash "$FIXTURE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"OpenCode version drift"* ]] || return 1
}

@test "V1 project command and skill discovery fixture emits no support claim" {
  write_v1_fake
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION="1.18.10" bash "$FIXTURE"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"project_command":"verified"'* ]] || return 1
  [[ "$output" == *'"project_skill":"verified"'* ]] || return 1
  [[ "$output" == *'"root_nested_instructions":"inconclusive"'* ]] || return 1
  [[ "$output" == *'"support_claim":false'* ]] || return 1
}

@test "exact candidate runtime discovery matches the reviewed runtime-specific evidence" {
  [ "${OPENCODE_DISCOVERY_LIVE:-0}" = "1" ] || skip "set OPENCODE_DISCOVERY_LIVE=1 to run the pinned OpenCode binary probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name a pinned OpenCode candidate binary"
  local expected_version="${EXPECTED_VERSION:-}"
  case "$expected_version" in
    1.18.10|2.4.2) ;;
    *) skip "set EXPECTED_VERSION to a reviewed candidate: 1.18.10 or 2.4.2" ;;
  esac
  run env OPENCODE_BIN="$OPENCODE_BIN" EXPECTED_VERSION="$expected_version" \
    OPENCODE_DISCOVERY_ONLY=1 bash "$FIXTURE"
  [ "$status" -eq 0 ]
  python3 - "$output" "$expected_version" <<'PY'
import json
import sys
evidence = json.loads(sys.argv[1])
version = sys.argv[2]
assert evidence["version"] == version
assert evidence["results"]["support_claim"] is False
if version == "1.18.10":
    assert evidence["results"]["project_command"] == "verified"
    assert evidence["results"]["project_skill"] == "verified"
    assert evidence["results"]["root_nested_instructions"] == "inconclusive"
elif version == "2.4.2":
    assert evidence["results"]["project_command"] == "inconclusive"
    assert evidence["results"]["project_skill"] == "inconclusive"
    assert evidence["results"]["root_nested_instructions"] == "inconclusive"
    paths = evidence["results"]["query_counts"]
    assert paths and all("location" in item for item in paths)
    for item in paths:
        sources = item["config_sources"]
        assert any(path.endswith("/opencode.jsonc") for path in sources)
        assert any(path.endswith("/.opencode") for path in sources)
        assert "rig-probe" not in item["command_names"]
        assert "rig/probe" not in item["command_names"]
        assert "config-probe" not in item["command_names"]
        assert "legacy-probe" not in item["command_names"]
        assert "rig-probe" not in item["skill_names"]
        assert "legacy-probe" not in item["skill_names"]
        assert "rig-compat" not in item["skill_names"]
        assert "claude-compat" not in item["skill_names"]
PY
}

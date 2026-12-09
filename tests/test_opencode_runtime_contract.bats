#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/probe-runtime.sh"
  TEST_ROOT="$(mktemp -d)"
  FAKE_OPENCODE="$TEST_ROOT/opencode"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

write_fake_opencode() {
  local version="$1"
  cat > "$FAKE_OPENCODE" <<FAKE
#!/usr/bin/env bash
set -euo pipefail
if [[ "\$1" == "--version" ]]; then
  printf 'opencode v$version\\n'
elif [[ "\$1" == "--help" ]]; then
  printf 'Commands: debug config\\n'
elif [[ "\$1" == "debug" && "\$2" == "paths" ]]; then
  printf 'home       %s\\n' "\$HOME"
  printf 'data       %s/opencode\\n' "\$XDG_DATA_HOME"
  printf 'cache      %s/opencode\\n' "\$XDG_CACHE_HOME"
  printf 'config     %s/opencode\\n' "\$XDG_CONFIG_HOME"
  printf 'state      %s/opencode\\n' "\$XDG_STATE_HOME"
  printf 'log        %s/opencode/log\\n' "\$XDG_DATA_HOME"
  printf 'db         %s/opencode/opencode.db\\n' "\$XDG_DATA_HOME"
elif [[ "\$1" == "service" ]]; then
  exit 0
elif [[ "\$1" == "debug" && "\$2" == "config" && "$version" == "1.18.10" ]]; then
  printf '{"command":{"rig-probe":{"template":"Emit OPENCODE_COMMAND_PROBE only."}}}\\n'
elif [[ "\$1" == "debug" && "\$2" == "skill" ]]; then
  printf '[{"name":"rig-probe"}]\\n'
elif [[ "\$1" == "debug" && "\$2" == "config" ]]; then
  printf '[{"type":"document","path":"%s/opencode.jsonc","info":{"permissions":[{"action":"edit","resource":"CLAUDE.md","effect":"deny"}]}}]\\n' "\$PWD"
elif [[ "\$1" == "--standalone" && "\$2" == "debug" && "\$3" == "config" ]]; then
  printf '[{"type":"document","path":"%s/opencode.jsonc","info":{"permissions":[{"action":"edit","resource":"CLAUDE.md","effect":"deny"}]}}]\\n' "\$PWD"
elif [[ "\$1" == "session" && "\$2" == "list" ]]; then
  printf '[]\\n'
else
  exit 64
fi
FAKE
  chmod +x "$FAKE_OPENCODE"
}

@test "runtime probe rejects versions outside the pinned candidates before probing paths" {
  write_fake_opencode "2.5.1"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION="2.5.1" bash "$FIXTURE"
  [ "$status" -eq 65 ]
  [[ "$output" == *"No fixture contract is defined"* ]] || return 1
}

@test "runtime probe rejects a candidate binary that reports a different version" {
  write_fake_opencode "2.4.2"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION="1.18.10" bash "$FIXTURE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"OpenCode version mismatch"* ]] || return 1
}

@test "runtime probe compares complete version tokens instead of matching a prefix" {
  write_fake_opencode "2.4.20"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION="2.4.2" bash "$FIXTURE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"expected exactly 2.4.2"* ]] || return 1
}

@test "V1 candidate probe verifies project command and skill discovery" {
  write_fake_opencode "1.18.10"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION="1.18.10" bash "$FIXTURE"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"mode":"default-only"'* ]] || return 1
  [[ "$output" == *"V1 project command and skill discovery observed; CLI help exposes no --standalone mode"* ]] || return 1
  [[ "$output" == *'"isolated_home":true'* ]] || return 1
}

@test "V2 candidate probe verifies JSONC config and session-list shape" {
  write_fake_opencode "2.4.2"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION="2.4.2" OPENCODE_PROBE_PORT="43991" bash "$FIXTURE"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"expected_version":"2.4.2"'* ]] || return 1
  [[ "$output" == *'"mode":"background-service+standalone"'* ]] || return 1
  [[ "$output" == *"V2 JSONC config parsing and empty session lists observed in background-service and standalone modes"* ]] || return 1
  [[ "$output" == *'"isolated_home":true'* ]] || return 1
}

@test "runtime probe rejects a path that escapes isolated HOME" {
  write_fake_opencode "1.18.10"
  python3 - "$FAKE_OPENCODE" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text().replace('"$XDG_STATE_HOME"', '"/opt/shared/opencode-state"')
path.write_text(text)
PY
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION="1.18.10" bash "$FIXTURE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"escaped isolated HOME"* ]] || return 1
}

@test "runtime evidence keeps candidate versions separate and makes no support claim" {
  python3 - "$REPO_ROOT/tests/fixtures/opencode/runtime-evidence.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as evidence_file:
    evidence = json.load(evidence_file)
candidates = {candidate["version"]: candidate for candidate in evidence["candidates"]}
assert set(candidates) == {"1.18.10", "2.4.2", "2.4.5"}
assert candidates["1.18.10"]["channel"] == "V1"
assert candidates["2.4.2"]["channel"] == "V2"
assert candidates["2.4.5"]["channel"] == "V2"
assert candidates["2.4.5"]["support_claim"] is False
assert candidates["2.4.5"]["fixture_results"]["guard_protected_paths"] == "verified on 2026-12-06"
assert candidates["2.4.5"]["fixture_results"]["native_session_binding"] == "verified on 2026-12-06"
assert candidates["2.4.5"]["fixture_results"]["prompt_context_and_compaction_observation"] == "verified on 2026-12-06"
assert candidates["2.4.5"]["fixture_results"]["durable_end_observation"] == "verified on 2026-12-06"
assert candidates["1.18.10"]["support_claim"] is False
assert candidates["2.4.2"]["support_claim"] is False
assert all(candidate["observed"] and candidate["inconclusive"] for candidate in candidates.values())
PY
}

@test "2.4.6 and 2.5.0 evidence records all four exact-runtime adapter probes" {
  python3 - "$REPO_ROOT/tests/fixtures/opencode" <<'PY'
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
for version in ("2.4.6", "2.5.0"):
    evidence = json.loads((root / f"version-evidence-{version}.json").read_text())
    assert evidence["version"] == version
    assert evidence["reviewed_on"] == "2026-12-09"
    assert len(evidence["binary_sha256"]) == 64
    assert evidence["runtime_probe"]["expected_version"] == version
    assert evidence["runtime_probe"]["isolated_home"] is True
    surfaces = evidence["surfaces"]
    assert set(surfaces) == {"guard", "session", "lifecycle", "observer"}
    assert all(surface["version"] == version for surface in surfaces.values())
    guard = surfaces["guard"]
    assert all(case["postcondition_met"] for case in guard["cases"].values())
    assert guard["cases"]["write_allowed"]["deny_observed"] is False
    assert all(case["deny_observed"] for name, case in guard["cases"].items()
               if name != "write_allowed")
    assert surfaces["session"]["plugin_identity"]["prompt_hook_session_id_is_native"] is True
    assert surfaces["lifecycle"]["error_records"] == []
    assert surfaces["lifecycle"]["capability3"]["prompt_hook"]["observed"] is True
    assert surfaces["lifecycle"]["capability4"]["compaction_hook"]["observed"] is True
    assert surfaces["observer"]["end_records"] and surfaces["observer"]["get_after_delete_status"] == 404
    assert surfaces["observer"]["malformed_records"] == []
PY
}

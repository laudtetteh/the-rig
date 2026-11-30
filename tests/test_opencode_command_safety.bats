#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/command-safety-contract.py"
}

@test "command safety fixture refuses a version without an exact contract" {
  run python3 "$FIXTURE" /bin/true 2.5.0
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage: command-safety-contract.py"* ]] || return 1
}

@test "exact V2 command safety probe observes shell preprocessing under shell deny" {
  [ "${OPENCODE_COMMAND_SAFETY_LIVE:-0}" = 1 ] || skip "set OPENCODE_COMMAND_SAFETY_LIVE=1 for pinned runtime probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "set OPENCODE_BIN to the pinned 2.4.2 executable"
  run python3 "$FIXTURE" "$OPENCODE_BIN" 2.4.2
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json
import sys
observed = json.loads(sys.argv[1])
assert observed["version"] == "2.4.2"
assert observed["shell_permission_config_declared"] == "deny"
assert observed["shell_command_status"] == 204
assert observed["shell_block_ran"] is True
assert observed["shell_command_marker_persisted"] is True
assert observed["baseline_init_status"] == 204
assert observed["init_command_status"] == 204
assert observed["init_override_marker_persisted"] is False
assert observed["support_claim"] is False
PY
}

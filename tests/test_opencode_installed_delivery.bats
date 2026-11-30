#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/installed-delivery-contract.py"
}

@test "installed delivery probe rejects an unpinned executable" {
  run python3 "$FIXTURE" /bin/echo "$REPO_ROOT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"unsupported OpenCode version"* ]] || return 1
}

@test "pinned OpenCode loads installed Rig command and skill in exact API mode" {
  [ "${OPENCODE_INSTALLED_DELIVERY_LIVE:-0}" = 1 ] || skip "set OPENCODE_INSTALLED_DELIVERY_LIVE=1 for exact V2.4.2 probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the pinned V2.4.2 binary"
  run python3 "$FIXTURE" "$OPENCODE_BIN" "$REPO_ROOT"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
result = json.loads(sys.argv[1])
assert result["version"] == "2.4.2"
assert result["mode"] == "foreground-loopback-api"
assert result["project_only_install"] is True
assert result["canonical_content_persisted"] is True
assert result["capability_boundary_persisted"] is True
assert result["shell_blocks_absent"] is True
assert result["provenance_verified"] is True
assert result["tui_proven"] is False
assert result["model_execution_proven"] is False
assert result["lifecycle_parity_claim"] is False
PY
}

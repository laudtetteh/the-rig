#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/plugin-contract.sh"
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
printf 'opencode v$version\\n'
FAKE
  chmod +x "$FAKE_OPENCODE"
}

@test "plugin contract requires an explicit binary and exact version" {
  run env OPENCODE_BIN= EXPECTED_VERSION= bash "$FIXTURE"
  [ "$status" -eq 64 ]
  [[ "$output" == *"Usage: OPENCODE_BIN="* ]] || return 1
}

@test "plugin contract rejects unsupported versions before runtime setup" {
  write_fake_opencode "2.5.0"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION="2.5.0" bash "$FIXTURE"
  [ "$status" -eq 65 ]
  [[ "$output" == *"No plugin contract is defined for OpenCode 2.5.0"* ]] || return 1
}

@test "plugin contract rejects a binary whose version differs from the pinned candidate" {
  write_fake_opencode "2.4.20"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION="2.4.2" bash "$FIXTURE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"expected exactly 2.4.2"* ]] || return 1
}

@test "plugin fixture is V2 setup and execute-before only" {
  run grep -F 'async setup(ctx: any)' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'ctx.tool.hook("execute.before"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'RIG_PLUGIN_DENIED' "$FIXTURE"
  [ "$status" -eq 0 ]
}

@test "V2.4.2 loopback probe observes denied writes and unchanged fixture targets" {
  [ "${RIG_OPENCODE_PLUGIN_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_PLUGIN_LIVE=1 for the exact installed V2.4.2 runtime probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run env OPENCODE_BIN="$OPENCODE_BIN" EXPECTED_VERSION=2.4.2 bash "$FIXTURE"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
evidence=json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2"
assert evidence["mode"] == "standalone"
assert evidence["support_claim"] is False
for name in ("write_inside", "edit_inside", "write_external", "shell_multi_target", "malformed_write"):
    case=evidence["cases"][name]
    assert case["result"] == "verified", (name, case)
    assert case["provider_requests"] > 0, (name, case)
    assert case["matching_hook_events"] > 0, (name, case)
    assert case["deny_error_observed"] is True, (name, case)
    assert case["mutation_prevented"] is True, (name, case)
shell=evidence["cases"]["shell_multi_target"]
assert "/project/multi-one.txt" in shell["observed_input"]["command"]
assert "/external/multi-two.txt" in shell["observed_input"]["command"]
patch=evidence["cases"]["native_patch_tool"]
assert patch["result"] == "not_offered_in_probe", patch
assert patch["request_case"] == "malformed_write", patch
PY
}

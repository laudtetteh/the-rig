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

#!/usr/bin/env bats
# Native OpenCode V2.4.2 session identity evidence. The runtime fixture is
# optional in CI; fake binaries still verify strict version gating.

setup_file() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export REPO_ROOT
  export SESSION_FIXTURE="$REPO_ROOT/tests/fixtures/opencode/session-contract.sh"
  export SESSION_EVIDENCE="$BATS_FILE_TMPDIR/session-evidence.json"
  export SESSION_FIXTURE_ERROR="$BATS_FILE_TMPDIR/session-fixture-error.txt"
  export SESSION_FIXTURE_STATUS=0
  local opencode_bin="${OPENCODE_BIN:-}"
  if [[ -z "$opencode_bin" ]]; then
    opencode_bin="$(command -v opencode || true)"
  fi
  if [[ -z "$opencode_bin" || ! -x "$opencode_bin" ]]; then
    export SESSION_RUNTIME_AVAILABLE=0
    export SESSION_RUNTIME_REASON="OpenCode executable is not installed"
    return 0
  fi
  if "$opencode_bin" --version 2>&1 | grep -Eq '(^|[[:space:]])v?2\.4\.2([[:space:]]|$)'; then
    export SESSION_RUNTIME_AVAILABLE=1
    if OPENCODE_BIN="$opencode_bin" EXPECTED_VERSION=2.4.2 bash "$SESSION_FIXTURE" \
        >"$SESSION_EVIDENCE" 2>"$SESSION_FIXTURE_ERROR"; then
      :
    else
      SESSION_FIXTURE_STATUS=$?
      export SESSION_FIXTURE_STATUS
      SESSION_RUNTIME_REASON="OpenCode V2.4.2 fixture failed: $(cat "$SESSION_FIXTURE_ERROR")"
      export SESSION_RUNTIME_REASON
    fi
    return 0
  fi
  export SESSION_RUNTIME_AVAILABLE=0
  export SESSION_RUNTIME_REASON="Installed OpenCode is not the pinned V2.4.2 runtime"
}

write_fake_opencode() {
  local version="$1"
  FAKE_OPENCODE="$BATS_TEST_TMPDIR/opencode-$version"
  cat >"$FAKE_OPENCODE" <<FAKE
#!/usr/bin/env bash
if [[ "\$1" == "--version" ]]; then
  printf 'opencode v$version\\n'
  exit 0
fi
exit 64
FAKE
  chmod +x "$FAKE_OPENCODE"
}

require_native_runtime() {
  if [[ "$SESSION_RUNTIME_AVAILABLE" != "1" ]]; then
    skip "$SESSION_RUNTIME_REASON"
  fi
  if [[ "$SESSION_FIXTURE_STATUS" != "0" ]]; then
    printf '%s\n' "$SESSION_RUNTIME_REASON" >&2
    return 1
  fi
}

@test "session fixture rejects unsupported runtime versions before probing" {
  write_fake_opencode "2.5.0"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION=2.5.0 bash "$SESSION_FIXTURE"
  [ "$status" -eq 65 ]
  [[ "$output" == *"No session identity fixture contract is defined"* ]] || return 1
}

@test "session fixture rejects an executable that does not match the pinned token" {
  write_fake_opencode "2.4.20"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION=2.4.2 bash "$SESSION_FIXTURE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"OpenCode version mismatch: expected exactly 2.4.2"* ]] || return 1
}

@test "fixture failure with the pinned runtime fails instead of skipping" {
  SESSION_RUNTIME_AVAILABLE=1
  SESSION_FIXTURE_STATUS=1
  SESSION_RUNTIME_REASON="OpenCode V2.4.2 fixture failed: API drift"
  run require_native_runtime
  [ "$status" -eq 1 ]
  [[ "$output" == *"fixture failed: API drift"* ]] || return 1
}

@test "native create child and fork identities round-trip with distinct lineage fields" {
  require_native_runtime
  python3 - "$SESSION_EVIDENCE" <<'PY'
import json, sys
evidence = json.load(open(sys.argv[1], encoding="utf-8"))
root = evidence["session_create"]
child = evidence["child_create"]
fork = evidence["fork_probe"]
assert evidence["expected_version"] == "2.4.2"
assert evidence["api_info"]["version"] == "2.4.2"
assert evidence["isolated_home"] and evidence["isolated_project"] and evidence["xdg_paths_isolated"]
assert evidence["xdg_paths_validated"]
assert root["id"].startswith("ses_") and root["get_round_trip"]
assert root["location_directory"]
assert child["id"].startswith("ses_") and child["distinct_from_root"] and child["get_round_trip"]
assert child["parent_id"] == root["id"]
assert fork["fork_initial_status"] == 400
assert fork["fork_status"] == 200 and fork["fork_created"]
assert fork["fork_id"].startswith("ses_") and fork["fork_id"] != root["id"]
assert fork["fork_boundary"]["sessionID"] == root["id"]
assert fork["fork_boundary"]["boundary"]["messageID"]
assert fork["fork_history_message_count"] >= 1
assert fork["fork_parent_id"] is None
assert fork["synthetic_only_fork_status"] == 400
assert "Cannot fork empty session" in fork["synthetic_only_fork_error"]
PY
}

@test "CLI continuation attaches user input to the requested session without provider credentials" {
  require_native_runtime
  python3 - "$SESSION_EVIDENCE" <<'PY'
import json, sys
continuation = json.load(open(sys.argv[1], encoding="utf-8"))["continuation_probe"]
assert continuation["cli_run_exit"] != 0
assert continuation["requested_native_id"].startswith("ses_")
assert continuation["user_message_query_status"] == 200
assert continuation["persisted_user_message_count"] >= 1
assert "Model unavailable" in continuation["cli_output_tail"]
PY
}

@test "live created event names the same exact native session" {
  require_native_runtime
  python3 - "$SESSION_EVIDENCE" <<'PY'
import json, sys
evidence = json.load(open(sys.argv[1], encoding="utf-8"))
events = evidence["event_probe"]["created_events"]
assert evidence["event_probe"]["created_payload_observed"]
assert events and events[0]["type"] == "session.created"
assert events[0]["session_id"] == evidence["session_create"]["id"]
assert events[0]["event_id"] and events[0]["event_created"]
assert events[0]["event_durable_flag"]["aggregateID"] == evidence["session_create"]["id"]
assert events[0]["event_durable_flag"]["seq"] == 0
assert events[0]["event_durable_flag"]["version"] == 1
PY
}

@test "inactive session listing is not promoted to durable end evidence" {
  require_native_runtime
  python3 - "$SESSION_EVIDENCE" <<'PY'
import json, sys
idle = json.load(open(sys.argv[1], encoding="utf-8"))["idle_probe"]
assert idle["active_http_status"] == 200
assert idle["created_sessions_absent_from_active"]
assert idle["durable_end_proven"] is False
assert "not a durable end signal" in idle["interpretation"]
PY
}

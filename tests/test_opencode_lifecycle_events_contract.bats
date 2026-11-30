#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/lifecycle-events-contract.py"
}

@test "OpenCode lifecycle event probe rejects an unpinned executable" {
  run python3 "$FIXTURE" /bin/echo
  [ "$status" -ne 0 ]
  [[ "$output" == *"differs from pinned V2.4.2 fixture"* ]] || return 1
}

@test "pinned V2 lifecycle probe records bounded hook and event evidence" {
  [ "${OPENCODE_LIFECYCLE_LIVE:-0}" = 1 ] || skip "set OPENCODE_LIFECYCLE_LIVE=1 for exact V2.4.2 fixture"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name pinned V2.4.2 binary"
  run python3 "$FIXTURE" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
result = json.loads(sys.argv[1])
assert result["version"] == "2.4.2"
assert result["mode"] == "standalone-run-local-mock"
assert result["run_exit"] == 0
assert result["provider_requests"] >= 1
events = result["events"]
prompt = next(e for e in events if e["name"] == "prompt")
context = next(e for e in events if e["name"] == "context")
permission = next(e for e in events if e["name"] == "permission.evaluate")
start = next(e for e in events if e["type"] == "session.execution.started")
success = next(e for e in events if e["type"] == "session.execution.succeeded")
assert {prompt["sessionID"], context["sessionID"], permission["sessionID"],
        start["sessionID"], success["sessionID"]} == {prompt["sessionID"]}
assert start["durable"]["aggregateID"] == prompt["sessionID"]
assert success["durable"]["aggregateID"] == prompt["sessionID"]
assert start["durable"]["seq"] < success["durable"]["seq"]
assert result["support_claim"] is False
PY
}

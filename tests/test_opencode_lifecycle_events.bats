#!/usr/bin/env bats

setup() {
  FIXTURE="$BATS_TEST_DIRNAME/fixtures/opencode/lifecycle-events.py"
}

@test "lifecycle evidence fixture rejects an unknown OpenCode version" {
  fake="$BATS_TEST_TMPDIR/opencode"
  cat >"$fake" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
  printf 'opencode v2.5.0\n'
fi
SH
  chmod +x "$fake"
  run python3 "$FIXTURE" "$fake"
  [ "$status" -ne 0 ]
  [[ "$output" == *"unsupported OpenCode version"* ]] || return 1
}

@test "lifecycle evidence fixture refuses a same-version binary with unknown hash" {
  fake="$BATS_TEST_TMPDIR/opencode"
  cat >"$fake" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
  printf 'opencode v2.4.2\n'
fi
SH
  chmod +x "$fake"
  run python3 "$FIXTURE" "$fake"
  [ "$status" -ne 0 ]
  [[ "$output" == *"unsupported OpenCode binary hash"* ]] || return 1
}

@test "live pinned lifecycle probe keeps end retry compaction and subagent gated" {
  [ "${OPENCODE_LIFECYCLE_LIVE:-0}" = "1" ] || skip "set OPENCODE_LIFECYCLE_LIVE=1 for isolated V2.4.2 live probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the pinned V2.4.2 binary"
  run python3 "$FIXTURE" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json
import sys
result = json.loads(sys.argv[1])
assert result["version"] == "2.4.2"
assert result["root"]["id"].startswith("ses_")
assert result["child"]["parentID"] == result["root"]["id"]
assert result["continuation"]["mock_received_control"]
assert result["continuation"]["persisted_control"]
assert result["continuation"]["exit"] == 0
assert result["fork"]["source_sessionID"] == result["root"]["id"]
assert result["fork"]["id"] != result["root"]["id"]
assert any(event["type"] == "session.created" and event["session_id"] == result["root"]["id"]
           and event["durable"]["aggregateID"] == result["root"]["id"]
           for event in result["events"])
assert any(event["type"] == "session.created" and event["session_id"] == result["child"]["id"]
           for event in result["events"])
assert any(event["type"] == "session.forked" and event["session_id"] == result["fork"]["id"]
           for event in result["events"])
assert result["end_proven"] is False
assert result["retry_proven"] is False
assert result["compaction_proven"] is False
assert result["actual_subagent_proven"] is False
PY
}

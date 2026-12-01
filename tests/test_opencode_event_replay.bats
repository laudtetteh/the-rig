#!/usr/bin/env bats
#
# tests/test_opencode_event_replay.bats — #785 workstream E (replay/ordering).
#
# Proves that two independent processes consuming `/api/event` from one exact
# V2.4.2 runtime receive the same durable `aggregateID:seq` set without
# duplicates, and that the runtime exposes no history replay: a late subscriber
# receives only events emitted after it connects, and `Last-Event-ID` is
# ignored.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/event-replay-contract.py"
  OBSERVER_CORE="$REPO_ROOT/templates/project/.opencode/rig-observer/core.mjs"
}

@test "event replay fixture is pinned to the exact V2.4.2 binary" {
  [ -f "$FIXTURE" ]
  run grep -F 'EXPECTED = "2.4.2"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'SHA256 = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'headers["Last-Event-ID"]' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"history_replay_available": False' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"live_fanout_complete": keys_a == keys_b and len(keys_a) > 0' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"/api/event-watches"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"event_watches_route_status": watches_status' "$FIXTURE"
  [ "$status" -eq 0 ]
}

@test "observer core exposes the durable replay key without changing the merge key" {
  command -v node >/dev/null || skip "node is required for the OpenCode observer unit test"
  run node --input-type=module - "$OBSERVER_CORE" <<'JS'
import { pathToFileURL } from "node:url"
const core = await import(pathToFileURL(process.argv[2]).href)
if (typeof core.durableKeyOf !== "function") throw new Error("durableKeyOf is not exported")
const event = { type: "session.deleted", durable: { aggregateID: "ses_a000000", seq: 7, version: 1 },
                data: { sessionID: "ses_a000000" } }
const record = core.classify(event, { version: "2.4.2", supported: true }).record
if (record.durableKey !== "ses_a000000:7") throw new Error(JSON.stringify(record))
if (core.recordKey(record) !== "end:ses_a000000") throw new Error("merge key changed")
JS
  [ "$status" -eq 0 ]
}

@test "docs record live fan-out as proven and history replay as unavailable" {
  MATRIX="$REPO_ROOT/docs/opencode-parity-acceptance-matrix.md"
  CONTRACT="$REPO_ROOT/docs/opencode-runtime-contract.md"
  run grep -F 'live fan-out' "$CONTRACT"
  [ "$status" -eq 0 ]
  run grep -F 'Last-Event-ID' "$CONTRACT"
  [ "$status" -eq 0 ]
  run grep -F 'aggregateID:seq' "$MATRIX"
  [ "$status" -eq 0 ]
  run grep -F 'no history replay' "$CONTRACT"
  [ "$status" -eq 0 ]
}

@test "V2.4.2 serves an identical duplicate-free durable stream to two processes" {
  [ "${RIG_OPENCODE_REPLAY_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_REPLAY_LIVE=1 for the exact installed V2.4.2 cross-process replay probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run python3 "$FIXTURE" "$OPENCODE_BIN"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  python3 - "$output" <<'PY'
import json, sys
evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2", evidence
assert evidence["binary_sha256"] == "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649", evidence
assert evidence["live_fanout_complete"] is True, evidence
assert evidence["fanout_sets_equal"] is True, evidence
for name in ("first_a", "first_b"):
    observer = evidence["observers"][name]
    assert observer["duplicates"] == [], (name, observer)
    assert observer["ordered"] is True, (name, observer)
    assert observer["deleted_seen"] is True, (name, observer)
assert evidence["late_observer"]["first_session_keys"] == [], evidence["late_observer"]
assert evidence["late_observer"]["second_session_keys"], evidence["late_observer"]
assert evidence["resume_event_id"]["first_session_keys"] == [], evidence["resume_event_id"]
assert evidence["resume_event_id"]["third_session_keys"], evidence["resume_event_id"]
assert evidence["resume_durable_key"]["first_session_keys"] == [], evidence["resume_durable_key"]
assert evidence["resume_durable_key"]["fourth_session_keys"], evidence["resume_durable_key"]
assert evidence["history_replay_available"] is False, evidence
assert evidence["event_watches_route_status"] == 404, evidence
PY
}

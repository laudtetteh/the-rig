#!/usr/bin/env bats
#
# tests/test_session_reconcile.bats — #934
#
# The OpenCode event observer appends a durable `session.deleted` record. The
# consumer must retire exactly the matching bound active record, ignore an
# unknown native ID, and be idempotent on a replayed observation.

setup() {
  export CASE_DIR="$BATS_TEST_TMPDIR/project"
  mkdir -p "$CASE_DIR/bin" "$CASE_DIR/.rig/memory/sessions/done"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$CASE_DIR/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-session-resolve.py" "$CASE_DIR/bin/rig-session-resolve.py"
  chmod +x "$CASE_DIR/bin/rig"
  git -C "$CASE_DIR" init -q
  git -C "$CASE_DIR" checkout -q -b feat/reconcile-fixture
  unset RIG_SESSION_FILE RIG_SESSION_ANCHOR RIG_SESSION_PID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID OPENCODE_SESSION_ID
  OBSERVATIONS="$CASE_DIR/.rig/memory/opencode-observations.jsonl"
}

bind_session() {
  "$CASE_DIR/bin/rig" session bind --agent opencode --native-session-id "$1" --source hook --json
}

field() { printf '%s' "$1" | python3 -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$2"; }

write_end() {
  local session_id="$1" when="$2"
  OBSERVATIONS="$OBSERVATIONS" SESSION_ID="$session_id" WHEN="$when" python3 - <<'PY'
import json, os
with open(os.environ["OBSERVATIONS"], "a", encoding="utf-8") as stream:
    stream.write(json.dumps({"time": os.environ["WHEN"], "kind": "end",
                             "signal": "session.deleted", "sessionID": os.environ["SESSION_ID"],
                             "durable": True, "durableKey": os.environ["SESSION_ID"] + ":22"}) + "\n")
PY
}

future_time() { python3 -c 'import datetime as d; print((d.datetime.now(d.timezone.utc)+d.timedelta(minutes=1)).isoformat().replace("+00:00","Z"))'; }

@test "reconcile retires only the bound record named by a durable end and is idempotent" {
  local bound_a bound_b anchor_a anchor_b file_a file_b before revision
  bound_a=$(bind_session ses_reconcileA123456)
  bound_b=$(bind_session ses_reconcileB123456)
  anchor_a=$(field "$bound_a" anchor)
  anchor_b=$(field "$bound_b" anchor)
  file_a=$(field "$bound_a" session_file)
  file_b=$(field "$bound_b" session_file)

  write_end ses_reconcileA123456 "$(future_time)"
  write_end ses_unknown999999 "$(future_time)"
  printf 'not json\n' >> "$OBSERVATIONS"

  run "$CASE_DIR/bin/rig" session reconcile --json
  [ "$status" -eq 0 ]
  python3 - "$output" "$anchor_a" "$anchor_b" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
anchor_a, anchor_b = sys.argv[2], sys.argv[3]
assert data["ok"] is True, data
assert [item["anchor"] for item in data["transitions"]] == [anchor_a], data
assert data["transitions"][0]["end_reason"] == "opencode_session_deleted", data
assert any(item.get("reason") == "unmatched" for item in data["noops"]), data
assert data["malformed_observations"] == 1, data
PY
  revision=$(FILE_A="$file_a" python3 - <<'PY'
import json, os
data = json.load(open(os.environ["FILE_A"]))
assert data["lifecycle"]["state"] == "inactive", data["lifecycle"]
assert data["lifecycle"]["end_reason"] == "opencode_session_deleted", data["lifecycle"]
assert data["lifecycle"]["end_evidence"]["signal"] == "session.deleted", data["lifecycle"]
assert data["lifecycle"]["end_evidence"]["durable_key"].endswith(":22"), data["lifecycle"]
print(data["revision"])
PY
)

  ANCHOR_B="$anchor_b" FILE_B="$file_b" python3 - <<'PY'
import json, os
data = json.load(open(os.environ["FILE_B"]))
assert data["lifecycle"]["state"] == "active", data["lifecycle"]
PY

  # A replayed observation is a no-op: the record is not rewritten again.
  run "$CASE_DIR/bin/rig" session reconcile --json
  [ "$status" -eq 0 ]
  python3 - "$output" "$anchor_a" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["transitions"] == [], data
assert any(item.get("reason") == "already_ended" and item.get("anchor") == sys.argv[2]
           for item in data["noops"]), data
PY
  ANCHOR_A="$anchor_a" FILE_A="$file_a" EXPECTED="$revision" python3 - <<'PY'
import json, os
data = json.load(open(os.environ["FILE_A"]))
assert str(data["revision"]) == os.environ["EXPECTED"], data["revision"]
PY
}

@test "reconcile dry-run reports the transition without writing" {
  local bound anchor file
  bound=$(bind_session ses_reconcileDry12345)
  anchor=$(field "$bound" anchor)
  file=$(field "$bound" session_file)
  write_end ses_reconcileDry12345 "$(future_time)"

  run "$CASE_DIR/bin/rig" session reconcile --dry-run --json
  [ "$status" -eq 0 ]
  python3 - "$output" "$anchor" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["no_write"] is True, data
assert [item["anchor"] for item in data["would_transition"]] == [sys.argv[2]], data
assert data["transitions"] == [], data
PY
  FILE="$file" python3 - <<'PY'
import json, os
assert json.load(open(os.environ["FILE"]))["lifecycle"]["state"] == "active"
PY
}

@test "an end observed before the binding is ignored rather than inferred" {
  local bound anchor file
  bound=$(bind_session ses_reconcileOld12345)
  anchor=$(field "$bound" anchor)
  file=$(field "$bound" session_file)
  write_end ses_reconcileOld12345 "2020-01-01T00:00:00Z"

  run "$CASE_DIR/bin/rig" session reconcile --json
  [ "$status" -eq 0 ]
  python3 - "$output" "$anchor" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["transitions"] == [], data
assert any(item.get("anchor") == sys.argv[2] and item.get("reason") == "end_predates_binding"
           for item in data["noops"]), data
PY
  FILE="$file" python3 - <<'PY'
import json, os
assert json.load(open(os.environ["FILE"]))["lifecycle"]["state"] == "active"
PY
}

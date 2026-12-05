#!/usr/bin/env bats
#
# tests/test_session_reap.bats — #934
#
# `session reap` is the explicit operator path for active records that never
# produced a durable end. It never deletes and never touches a record with a
# live PID or a native ID the current process still reports.

setup() {
  export CASE_DIR="$BATS_TEST_TMPDIR/project"
  mkdir -p "$CASE_DIR/bin" "$CASE_DIR/.rig/memory/sessions/done"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$CASE_DIR/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-session-resolve.py" "$CASE_DIR/bin/rig-session-resolve.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-session-reap.py" "$CASE_DIR/bin/rig-session-reap.py"
  chmod +x "$CASE_DIR/bin/rig"
  git -C "$CASE_DIR" init -q
  git -C "$CASE_DIR" checkout -q -b feat/reap-fixture
  unset RIG_SESSION_FILE RIG_SESSION_ANCHOR RIG_SESSION_PID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID OPENCODE_SESSION_ID
  LIVE_PID=$$
}

bind_session() {
  "$CASE_DIR/bin/rig" session bind --agent opencode --native-session-id "$1" --source hook --json
}

field() { printf '%s' "$1" | python3 -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$2"; }

age_record() {
  local file="$1" days="$2" pid="$3"
  FILE="$file" DAYS="$days" PID="$pid" python3 - <<'PY'
import datetime as dt, json, os
path = os.environ["FILE"]
data = json.load(open(path))
stamp = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=int(os.environ["DAYS"]))).isoformat()
data["created_at"] = stamp
data["updated_at"] = stamp
data["lifecycle"]["last_event_at"] = stamp
data["runtime"]["pid"] = int(os.environ["PID"])
json.dump(data, open(path, "w"))
PY
}

state_of() {
  FILE="$1" python3 - <<'PY'
import json, os
print(json.load(open(os.environ["FILE"]))["lifecycle"]["state"])
PY
}

@test "reap dry-run names stale records and leaves live or recent records untouched" {
  local old_bound recent_bound live_bound old_anchor recent_anchor live_anchor old_file recent_file live_file
  old_bound=$(bind_session ses_reapOld123456789)
  recent_bound=$(bind_session ses_reapRecent123456)
  live_bound=$(bind_session ses_reapLive123456789)
  old_anchor=$(field "$old_bound" anchor)
  recent_anchor=$(field "$recent_bound" anchor)
  live_anchor=$(field "$live_bound" anchor)
  old_file=$(field "$old_bound" session_file)
  recent_file=$(field "$recent_bound" session_file)
  live_file=$(field "$live_bound" session_file)
  age_record "$old_file" 40 99999999
  age_record "$live_file" 40 "$LIVE_PID"

  run "$CASE_DIR/bin/rig" session reap --older-than 7 --dry-run --json
  [ "$status" -eq 0 ]
  python3 - "$output" "$old_anchor" "$recent_anchor" "$live_anchor" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
old, recent, live = sys.argv[2:5]
assert data["no_write"] is True, data
assert [item["anchor"] for item in data["candidates"]] == [old], data
assert data["candidates"][0]["age_days"] >= 39, data
skipped = {item["anchor"]: item for item in data["skipped"]}
assert skipped[recent]["skip_reasons"] == ["too_recent"], skipped[recent]
assert "live_pid" in skipped[live]["skip_reasons"], skipped[live]
PY
  [ "$(state_of "$old_file")" = "active" ]
  [ "$(state_of "$live_file")" = "active" ]
}

@test "reap acknowledge retires only eligible records and never deletes" {
  local old_bound live_bound new_bound old_anchor live_anchor new_anchor old_file live_file new_file
  old_bound=$(bind_session ses_reapAckOld123456)
  live_bound=$(bind_session ses_reapAckLive12345)
  new_bound=$(bind_session ses_reapAckNew123456)
  old_anchor=$(field "$old_bound" anchor)
  live_anchor=$(field "$live_bound" anchor)
  new_anchor=$(field "$new_bound" anchor)
  old_file=$(field "$old_bound" session_file)
  live_file=$(field "$live_bound" session_file)
  new_file=$(field "$new_bound" session_file)
  age_record "$old_file" 40 99999999
  age_record "$live_file" 40 "$LIVE_PID"

  run "$CASE_DIR/bin/rig" session reap --older-than 7 --acknowledge --json
  [ "$status" -eq 0 ]
  python3 - "$output" "$old_anchor" "$live_anchor" "$new_anchor" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
old, live, new = sys.argv[2:5]
assert [item["anchor"] for item in data["reaped"]] == [old], data
assert data["audit_ok"] is True, data
refused = {item["anchor"]: item for item in data["skipped"]}
assert refused[live]["live_signals"], refused[live]
assert refused[new]["skip_reasons"] == ["too_recent"], refused[new]
PY
  [ "$(state_of "$old_file")" = "inactive" ]
  [ "$(state_of "$live_file")" = "active" ]
  [ "$(state_of "$new_file")" = "active" ]
  [ -f "$old_file" ]
  OLD_FILE="$old_file" python3 - <<'PY'
import json, os
data = json.load(open(os.environ["OLD_FILE"]))
assert data["lifecycle"]["end_reason"] == "reaped_stale", data["lifecycle"]
assert data["lifecycle"]["end_evidence"]["source"] == "session_reap", data["lifecycle"]
PY
  [ -f "$CASE_DIR/.rig/memory/session-reap-audit.jsonl" ]
  [ "$(stat -f '%Lp' "$CASE_DIR/.rig/memory/session-reap-audit.jsonl" 2>/dev/null || stat -c '%a' "$CASE_DIR/.rig/memory/session-reap-audit.jsonl")" = "600" ]

  # A second run is a no-op and does not rewrite the retired record.
  run "$CASE_DIR/bin/rig" session reap --older-than 7 --acknowledge --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c 'import json,sys; assert json.load(sys.stdin)["reaped"] == []'
}

@test "reap skips a record whose native ID the current process reports" {
  local bound anchor file
  bound=$(bind_session ses_reapEnvLive12345)
  anchor=$(field "$bound" anchor)
  file=$(field "$bound" session_file)
  age_record "$file" 40 99999999

  run env OPENCODE_SESSION_ID=ses_reapEnvLive12345 "$CASE_DIR/bin/rig" session reap \
    --older-than 7 --acknowledge --json
  [ "$status" -eq 0 ]
  python3 - "$output" "$anchor" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["reaped"] == [], data
assert any(item["anchor"] == sys.argv[2] and "live_opencode_session_id" in item["live_signals"]
           for item in data["skipped"]), data
PY
  [ "$(state_of "$file")" = "active" ]
}

@test "reap requires an explicit preview or acknowledgement" {
  run "$CASE_DIR/bin/rig" session reap --older-than 7 --json
  [ "$status" -eq 3 ]
  case "$output" in *invalid_input*) ;; *) return 1 ;; esac
  run "$CASE_DIR/bin/rig" session reap --older-than 7 --dry-run --acknowledge --json
  [ "$status" -eq 3 ]
}

#!/usr/bin/env bats
#
# Contract tests for templates/global/bin/rig-session-retention (#1165).
# Every provider interaction runs through an isolated fake CLI, and every
# config path through a temporary HOME/CLAUDE_CONFIG_DIR/CODEX_HOME/XDG tree.
# No live provider data, transcripts, SQLite databases, or credentials are read.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  CLI="$REPO_ROOT/templates/global/bin/rig-session-retention"
  TEST_ROOT="$BATS_TEST_TMPDIR"
  export HOME="$TEST_ROOT/home"
  export CLAUDE_CONFIG_DIR="$TEST_ROOT/claude-config"
  export CODEX_HOME="$TEST_ROOT/codex-home"
  export XDG_CONFIG_HOME="$TEST_ROOT/xdg-config"
  export XDG_DATA_HOME="$TEST_ROOT/xdg-data"
  mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR" "$CODEX_HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME"
  export RIG_SESSION_RETENTION_NOW="2026-12-24T00:00:00Z"
  unset CODEX_THREAD_ID OPENCODE_SESSION_ID
  export RIG_SESSION_RETENTION_CODEX_BIN="$TEST_ROOT/fake-codex"
  export RIG_SESSION_RETENTION_OPENCODE_BIN="$TEST_ROOT/fake-opencode"
  export FAKE_CODEX_STATE="$TEST_ROOT/codex-sessions.json"
  export FAKE_OPENCODE_STATE="$TEST_ROOT/opencode-sessions.json"
  export FAKE_CALL_LOG="$TEST_ROOT/calls.log"
  : > "$FAKE_CALL_LOG"

  cat > "$RIG_SESSION_RETENTION_CODEX_BIN" <<'PY'
#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
log = os.environ["FAKE_CALL_LOG"]
state_path = os.environ["FAKE_CODEX_STATE"]
if args[:1] == ["app-server"]:
    try:
        state = json.load(open(state_path, encoding="utf-8"))
    except Exception:
        state = {"sessions": []}
    out = []
    for line in sys.stdin.read().splitlines():
        try:
            msg = json.loads(line)
        except Exception:
            continue
        if msg.get("id") == 1:
            out.append({"jsonrpc": "2.0", "id": 1, "result": {"serverInfo": {"name": "fake"}}})
        elif msg.get("id") == 2:
            if state.get("error"):
                out.append({"jsonrpc": "2.0", "id": 2, "error": {"code": -1, "message": state["error"]}})
            else:
                out.append({"jsonrpc": "2.0", "id": 2, "result": {"data": state.get("sessions", [])}})
    for row in out:
        print(json.dumps(row))
    sys.exit(0)
with open(log, "a", encoding="utf-8") as handle:
    handle.write("codex " + " ".join(args) + "\n")
sys.exit(int(os.environ.get("FAKE_CODEX_FAIL", "0")))
PY
  chmod +x "$RIG_SESSION_RETENTION_CODEX_BIN"

  cat > "$RIG_SESSION_RETENTION_OPENCODE_BIN" <<'PY'
#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
log = os.environ["FAKE_CALL_LOG"]
state_path = os.environ["FAKE_OPENCODE_STATE"]
if args[:2] == ["session", "list"]:
    try:
        state = json.load(open(state_path, encoding="utf-8"))
    except Exception:
        state = {"sessions": []}
    if state.get("raw") is not None:
        sys.stdout.write(state["raw"])
    else:
        print(json.dumps(state.get("sessions", [])))
    sys.exit(int(os.environ.get("FAKE_OPENCODE_LIST_FAIL", "0")))
with open(log, "a", encoding="utf-8") as handle:
    handle.write("opencode " + " ".join(args) + "\n")
sys.exit(int(os.environ.get("FAKE_OPENCODE_FAIL", "0")))
PY
  chmod +x "$RIG_SESSION_RETENTION_OPENCODE_BIN"
  OUT_FILE="$TEST_ROOT/out"
  ERR_FILE="$TEST_ROOT/err"
  STATUS=0
  OUT=""
  ERR=""
}

teardown() {
  chmod -R u+rwX "$TEST_ROOT" 2>/dev/null || true
}

retention() {
  STATUS=0
  "$CLI" "$@" >"$OUT_FILE" 2>"$ERR_FILE" || STATUS=$?
  OUT="$(cat "$OUT_FILE")"
  ERR="$(cat "$ERR_FILE")"
}

field() {
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); cur=d
for part in sys.argv[2].split("."):
    cur = cur[int(part)] if part.isdigit() else cur[part]
print(json.dumps(cur) if isinstance(cur, (dict, list, bool)) or cur is None else cur)' "$1" "$2"
}

codex_sessions() {
  cat > "$FAKE_CODEX_STATE" <<JSON
{"sessions": $1}
JSON
}

opencode_sessions() {
  cat > "$FAKE_OPENCODE_STATE" <<JSON
{"sessions": $1}
JSON
}

call_log() {
  cat "$FAKE_CALL_LOG"
}

@test "rig-session-retention is an executable python3 CLI with help" {
  [ -x "$CLI" ]
  head -1 "$CLI" | grep -q '^#!/usr/bin/env python3$'
  retention --help
  [ "$STATUS" -eq 0 ]
  printf '%s' "$OUT" | grep -q '^usage: rig-session-retention'
  printf '%s' "$OUT" | grep -q 'status'
  printf '%s' "$OUT" | grep -q 'delete'
  printf '%s' "$OUT" | grep -q 'config'
}

@test "status --json reports distinct absent, unset, malformed, unknown, and set states" {
  retention status --json
  [ "$STATUS" -eq 0 ]
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is True and d["schema_version"] == 1
claude = d["providers"]["claude"]
assert claude["delivery"] == "global_and_project"
assert claude["capabilities"]["config"] is True
assert claude["capabilities"]["archive"] is False
assert claude["observed"]["cleanupPeriodDays"]["state"] == "absent"
assert claude["observed"]["desktopSessionCleanupPeriodDays"]["state"] == "absent"
codex = d["providers"]["codex"]
assert codex["capabilities"]["archive"] is True
assert codex["capabilities"]["delete"] is True
assert codex["runner"]["state"] == "available"
assert codex["observed"]["cleanupPeriodDays"]["state"] == "unknown"
opencode = d["providers"]["opencode"]
assert opencode["delivery"] == "project_only"
assert opencode["capabilities"]["restore"] is True
assert opencode["observed"]["cleanupPeriodDays"]["state"] == "unknown"
'

  printf '{"theme":"dark"}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
  retention status --json
  [ "$(field "$OUT" providers.claude.observed.cleanupPeriodDays.state)" = "unset" ]

  printf '{not json\n' > "$CLAUDE_CONFIG_DIR/settings.json"
  retention status --json
  [ "$(field "$OUT" providers.claude.observed.cleanupPeriodDays.state)" = "malformed" ]
  [ "$(field "$OUT" providers.claude.settings_file.state)" = "malformed" ]

  printf '{"cleanupPeriodDays":"30"}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
  retention status --json
  [ "$(field "$OUT" providers.claude.observed.cleanupPeriodDays.state)" = "unknown" ]

  printf '{"cleanupPeriodDays":45,"desktopSessionCleanupPeriodDays":7,"keep":"me"}\n' \
    > "$CLAUDE_CONFIG_DIR/settings.json"
  retention status --json
  [ "$(field "$OUT" providers.claude.observed.cleanupPeriodDays.state)" = "set" ]
  [ "$(field "$OUT" providers.claude.observed.cleanupPeriodDays.value)" = "45" ]
  [ "$(field "$OUT" providers.claude.observed.desktopSessionCleanupPeriodDays.value)" = "7" ]

  printf '[history\n' > "$CODEX_HOME/config.toml"
  mkdir -p "$XDG_CONFIG_HOME/opencode"
  printf '{bad\n' > "$XDG_CONFIG_HOME/opencode/opencode.json"
  retention status --json
  [ "$(field "$OUT" providers.codex.settings_file.state)" = "malformed" ]
  [ "$(field "$OUT" providers.opencode.settings_file.state)" = "malformed" ]
}

@test "status --json reports present codex history settings without claiming a retention policy" {
  printf '[history]\npersistence = "save-all"\n' > "$CODEX_HOME/config.toml"
  retention status --json
  [ "$(field "$OUT" providers.codex.observed.history.persistence.state)" = "set" ]
  [ "$(field "$OUT" providers.codex.observed.history.max_bytes.state)" = "unset" ]
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
policy = d["providers"]["codex"]["retention_policy"]
assert policy["state"] == "unknown" and "documented" in policy["reason"]
assert d["providers"]["opencode"]["retention_policy"]["state"] == "unknown"
assert d["providers"]["opencode"]["rig_owns_config"] is False
'
}

@test "Claude config previews by default, applies only with the exact token, preserves keys, and backs up" {
  SETTINGS="$CLAUDE_CONFIG_DIR/settings.json"
  mkdir -p "$TEST_ROOT/project/.claude"
  printf '{"project":true}\n' > "$TEST_ROOT/project/.claude/settings.json"
  printf '%s\n' '{"cleanupPeriodDays":30,"theme":"dark","hooks":{"PreToolUse":[]},"custom":{"keep":1}}' \
    > "$SETTINGS"
  cp "$SETTINGS" "$TEST_ROOT/before"
  ORIGINAL_HASH="$(shasum -a 256 "$SETTINGS" | awk '{print $1}')"

  retention config --provider claude --cleanup-period-days 14 \
    --desktop-cleanup-period-days 9 --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" dry_run)" = "true" ]
  [ "$(field "$OUT" applied)" = "false" ]
  TOKEN="$(field "$OUT" confirmation_token)"
  [ -n "$TOKEN" ]
  cmp -s "$SETTINGS" "$TEST_ROOT/before"
  [ "$(shasum -a 256 "$SETTINGS" | awk '{print $1}')" = "$ORIGINAL_HASH" ]
  [ "$(cat "$TEST_ROOT/project/.claude/settings.json")" = '{"project":true}' ]

  retention config --provider claude --cleanup-period-days 14 \
    --desktop-cleanup-period-days 9 --confirm wrong-token --json
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" error)" = "confirmation_mismatch" ]
  cmp -s "$SETTINGS" "$TEST_ROOT/before"

  retention config --provider claude --cleanup-period-days 14 \
    --desktop-cleanup-period-days 9 --confirm "$TOKEN" --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" applied)" = "true" ]
  BACKUP="$(field "$OUT" backup_path)"
  [ -f "$BACKUP" ]
  cmp -s "$BACKUP" "$TEST_ROOT/before"
  BACKUP_MODE="$(stat -f '%Lp' "$BACKUP" 2>/dev/null || stat -c '%a' "$BACKUP")"
  [ -n "$BACKUP_MODE" ]

  python3 - "$SETTINGS" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["cleanupPeriodDays"] == 14, data
assert data["desktopSessionCleanupPeriodDays"] == 9, data
assert data["theme"] == "dark", data
assert data["hooks"] == {"PreToolUse": []}, data
assert data["custom"] == {"keep": 1}, data
PY
  [ "$(cat "$TEST_ROOT/project/.claude/settings.json")" = '{"project":true}' ]
  if find "$CLAUDE_CONFIG_DIR" -name '.settings.*.tmp' | grep -q .; then return 1; fi
}

@test "Claude config refuses symlinks, malformed JSON, oversized JSON, non-integers, and values below 1" {
  SETTINGS="$CLAUDE_CONFIG_DIR/settings.json"
  printf '{"cleanupPeriodDays":30}\n' > "$TEST_ROOT/target.json"
  cp "$TEST_ROOT/target.json" "$TEST_ROOT/target.before"
  ln -s "$TEST_ROOT/target.json" "$SETTINGS"
  retention config --provider claude --cleanup-period-days 14 --json
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" error)" = "symlink_refused" ]
  cmp -s "$TEST_ROOT/target.json" "$TEST_ROOT/target.before"
  rm "$SETTINGS"

  printf '{broken\n' > "$SETTINGS"
  cp "$SETTINGS" "$TEST_ROOT/before"
  retention config --provider claude --cleanup-period-days 14 --json
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" error)" = "malformed_json" ]
  cmp -s "$SETTINGS" "$TEST_ROOT/before"

  python3 - "$SETTINGS" <<'PY'
import sys
open(sys.argv[1], "w").write('{"padding":"' + ("x" * (1024 * 1024 + 8)) + '"}\n')
PY
  cp "$SETTINGS" "$TEST_ROOT/before"
  retention config --provider claude --cleanup-period-days 14 --json
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" error)" = "oversized_json" ]
  cmp -s "$SETTINGS" "$TEST_ROOT/before"

  printf '{"cleanupPeriodDays":30}\n' > "$SETTINGS"
  cp "$SETTINGS" "$TEST_ROOT/before"
  for value in 0 -2 abc 1.5; do
    retention config --provider claude --cleanup-period-days "$value" --json
    [ "$STATUS" -ne 0 ]
    cmp -s "$SETTINGS" "$TEST_ROOT/before"
  done

  printf '{"cleanupPeriodDays":"30"}\n' > "$SETTINGS"
  cp "$SETTINGS" "$TEST_ROOT/before"
  retention config --provider claude --cleanup-period-days 14 --json
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" error)" = "existing_value_invalid" ]
  cmp -s "$SETTINGS" "$TEST_ROOT/before"
}

@test "Claude config token is bound to current bytes and rejects a stale preview" {
  SETTINGS="$CLAUDE_CONFIG_DIR/settings.json"
  printf '{"cleanupPeriodDays":30}\n' > "$SETTINGS"
  retention config --provider claude --cleanup-period-days 21 --json
  [ "$STATUS" -eq 0 ]
  TOKEN="$(field "$OUT" confirmation_token)"
  printf '{"cleanupPeriodDays":30,"changed":true}\n' > "$SETTINGS"
  cp "$SETTINGS" "$TEST_ROOT/before"

  retention config --provider claude --cleanup-period-days 21 --confirm "$TOKEN" --json
  [ "$STATUS" -eq 3 ]
  [ "$(field "$OUT" error)" = "confirmation_mismatch" ]
  cmp -s "$SETTINGS" "$TEST_ROOT/before"

  retention config --provider claude --cleanup-period-days 21 --json
  NEW_TOKEN="$(field "$OUT" confirmation_token)"
  [ "$NEW_TOKEN" != "$TOKEN" ]
}

@test "Codex archive previews, protects current, active, and keep-last sessions, and applies by exact token" {
  codex_sessions '[
    {"id":"old-1","title":"Old one","updatedAt":"2026-10-01T00:00:00Z","archived":false},
    {"id":"old-2","title":"Old two","updatedAt":"2026-11-01T00:00:00Z","archived":false},
    {"id":"active-1","title":"Active","updatedAt":"2026-10-02T00:00:00Z","active":true},
    {"id":"current-1","title":"Current","updatedAt":"2026-10-03T00:00:00Z"},
    {"id":"new-1","title":"New","updatedAt":"2026-12-20T00:00:00Z"},
    {"id":"old-archived","title":"Archived","updatedAt":"2026-09-01T00:00:00Z","archived":true}
  ]'
  export CODEX_THREAD_ID="current-1"
  retention archive --provider codex --older-than 30 --keep-last 1 --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" dry_run)" = "true" ]
  [ "$(field "$OUT" action)" = "archive" ]
  TOKEN="$(field "$OUT" confirmation_token)"
  [ -n "$TOKEN" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
ids = sorted(row["id"] for row in d["sessions"])
assert ids == ["old-1", "old-2"], ids
assert all(row["source"] == "direct" for row in d["sessions"])
protected = {row["id"]: set(row["reasons"]) for row in d["protected"]}
assert "active_session" in protected["active-1"], protected
assert "current_session" in protected["current-1"], protected
assert "keep_last" in protected["new-1"], protected
assert d["no_write"] is True
'

  retention archive --provider codex --older-than 30 --keep-last 1 --confirm bad --json
  [ "$STATUS" -eq 3 ]
  [ "$(field "$OUT" error)" = "confirmation_mismatch" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]

  retention archive --provider codex --older-than 30 --keep-last 1 --confirm "$TOKEN" --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" applied)" = "true" ]
  [ "$(field "$OUT" executed.0.operation)" = "archive" ]
  LOG="$(call_log)"
  printf '%s\n' "$LOG" | grep -Fq 'codex archive old-1'
  printf '%s\n' "$LOG" | grep -Fq 'codex archive old-2'
  if printf '%s\n' "$LOG" | grep -Fq 'delete'; then return 1; fi
}

@test "Codex delete is explicit, never implied, and accounts for cascades" {
  codex_sessions '[
    {"id":"parent-1","title":"Parent","updatedAt":"2026-10-01T00:00:00Z"},
    {"id":"child-1","title":"Child","updatedAt":"2026-10-02T00:00:00Z","parentId":"parent-1"},
    {"id":"grand-1","title":"Grandchild","updatedAt":"2026-10-03T00:00:00Z","parentId":"child-1"},
    {"id":"other-1","title":"Other","updatedAt":"2026-10-04T00:00:00Z"}
  ]'
  retention archive --provider codex --session parent-1 --json
  [ "$STATUS" -eq 0 ]
  ARCHIVE_TOKEN="$(field "$OUT" confirmation_token)"
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert [r["id"] for r in d["sessions"]] == ["parent-1"], d["sessions"]
'

  retention delete --provider codex --session parent-1 --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" action)" = "delete" ]
  DELETE_TOKEN="$(field "$OUT" confirmation_token)"
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert [r["id"] for r in d["sessions"]] == ["parent-1"], d["sessions"]
assert [r["id"] for r in d["cascaded"]] == ["child-1", "grand-1"], d["cascaded"]
assert d["cascade_count"] == 2
assert d["sessions"][0]["source"] == "direct"
assert all(r["source"] == "cascade" for r in d["cascaded"])
'
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]

  retention delete --provider codex --session parent-1 --confirm "$ARCHIVE_TOKEN" --json
  [ "$STATUS" -eq 3 ]
  [ "$(field "$OUT" error)" = "confirmation_mismatch" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]

  retention delete --provider codex --session parent-1 --confirm "$DELETE_TOKEN" --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" applied)" = "true" ]
  LOG="$(call_log)"
  printf '%s\n' "$LOG" | grep -Fq 'codex delete grand-1'
  printf '%s\n' "$LOG" | grep -Fq 'codex delete child-1'
  printf '%s\n' "$LOG" | grep -Fq 'codex delete parent-1'
  python3 - "$LOG" <<'PY'
import sys
lines = sys.argv[1].splitlines()
assert lines == ["codex delete grand-1", "codex delete child-1", "codex delete parent-1"], lines
PY
}

@test "Codex cascade protection blocks deleting a parent with an active or keep-last descendant" {
  codex_sessions '[
    {"id":"parent-a","title":"Parent A","updatedAt":"2026-10-01T00:00:00Z"},
    {"id":"child-a","title":"Active child","updatedAt":"2026-10-02T00:00:00Z","parentId":"parent-a","active":true},
    {"id":"parent-b","title":"Parent B","updatedAt":"2026-10-01T00:00:00Z"},
    {"id":"child-b","title":"New child","updatedAt":"2026-12-20T00:00:00Z","parentId":"parent-b"}
  ]'
  retention delete --provider codex --session parent-a --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" confirmation_token)" = "null" ]
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["sessions"] == [], d
assert "no_eligible_sessions" in d["refusal_reasons"]
reasons = {r["id"]: set(r["reasons"]) for r in d["protected"]}
assert "cascade_contains_protected" in reasons["parent-a"], reasons
assert "active_session" in reasons["child-a"], reasons
'
  retention delete --provider codex --session parent-a --confirm anything --json
  [ "$STATUS" -eq 3 ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]

  retention delete --provider codex --session parent-b --keep-last 1 --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" confirmation_token)" = "null" ]
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
reasons = {r["id"]: set(r["reasons"]) for r in d["protected"]}
assert "keep_last" in reasons["child-b"], reasons
assert "cascade_contains_protected" in reasons["parent-b"], reasons
'
}

@test "Codex restore selects archived sessions and calls unarchive" {
  codex_sessions '[
    {"id":"old-live","title":"Live","updatedAt":"2026-10-01T00:00:00Z","archived":false},
    {"id":"old-arch","title":"Archived","updatedAt":"2026-10-02T00:00:00Z","archived":true}
  ]'
  retention restore --provider codex --older-than 30 --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" action)" = "restore" ]
  TOKEN="$(field "$OUT" confirmation_token)"
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert [r["id"] for r in d["sessions"]] == ["old-arch"], d["sessions"]
'
  retention restore --provider codex --older-than 30 --confirm "$TOKEN" --json
  [ "$STATUS" -eq 0 ]
  [ "$(call_log)" = "codex unarchive old-arch" ]
}

@test "OpenCode archive, restore, delete, active/current protection, and cascade use the native CLI/API" {
  opencode_sessions '[
    {"id":"ses_old_a","title":"Old A","updatedAt":"2026-10-01T00:00:00Z","archived":false},
    {"id":"ses_old_b","title":"Old B","updatedAt":"2026-10-02T00:00:00Z","archived":false},
    {"id":"ses_active","title":"Active","updatedAt":"2026-10-03T00:00:00Z","status":"active"},
    {"id":"ses_current","title":"Current","updatedAt":"2026-10-04T00:00:00Z"},
    {"id":"ses_new","title":"New","updatedAt":"2026-12-20T00:00:00Z"},
    {"id":"ses_arch","title":"Archived","updatedAt":"2026-09-01T00:00:00Z","archived":true}
  ]'
  export OPENCODE_SESSION_ID="ses_current"
  retention archive --provider opencode --older-than 30 --keep-last 1 --json
  [ "$STATUS" -eq 0 ]
  TOKEN="$(field "$OUT" confirmation_token)"
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert sorted(r["id"] for r in d["sessions"]) == ["ses_old_a", "ses_old_b"], d["sessions"]
reasons = {r["id"]: set(r["reasons"]) for r in d["protected"]}
assert "active_session" in reasons["ses_active"], reasons
assert "current_session" in reasons["ses_current"], reasons
assert "keep_last" in reasons["ses_new"], reasons
'
  retention archive --provider opencode --older-than 30 --keep-last 1 --confirm "$TOKEN" --json
  [ "$STATUS" -eq 0 ]
  LOG="$(call_log)"
  printf '%s\n' "$LOG" | grep -Fq 'opencode api POST /session/ses_old_a/archive'
  printf '%s\n' "$LOG" | grep -Fq 'opencode api POST /session/ses_old_b/archive'

  : > "$FAKE_CALL_LOG"
  retention restore --provider opencode --session ses_arch --json
  [ "$STATUS" -eq 0 ]
  RESTORE_TOKEN="$(field "$OUT" confirmation_token)"
  retention restore --provider opencode --session ses_arch --confirm "$RESTORE_TOKEN" --json
  [ "$STATUS" -eq 0 ]
  [ "$(call_log)" = "opencode api POST /session/ses_arch/unarchive" ]

  : > "$FAKE_CALL_LOG"
  opencode_sessions '[
    {"id":"ses_parent","title":"Parent","updatedAt":"2026-10-01T00:00:00Z"},
    {"id":"ses_child","title":"Child","updatedAt":"2026-10-02T00:00:00Z","parentID":"ses_parent"}
  ]'
  unset OPENCODE_SESSION_ID
  retention delete --provider opencode --session ses_parent --json
  [ "$STATUS" -eq 0 ]
  DELETE_TOKEN="$(field "$OUT" confirmation_token)"
  [ "$(field "$OUT" cascade_count)" = "1" ]
  retention delete --provider opencode --session ses_parent --confirm "$DELETE_TOKEN" --json
  [ "$STATUS" -eq 0 ]
  LOG="$(call_log)"
  printf '%s\n' "$LOG" | grep -Fq 'opencode session delete ses_child'
  printf '%s\n' "$LOG" | grep -Fq 'opencode session delete ses_parent'
  python3 - "$LOG" <<'PY'
import sys
lines = sys.argv[1].splitlines()
assert lines == [
    "opencode session delete ses_child",
    "opencode session delete ses_parent",
], lines
PY
}

@test "provider failures and malformed provider output are refused without partial writes" {
  printf '{"sessions":[]}\n' > "$FAKE_CODEX_STATE"
  printf '[]\n' > "$FAKE_OPENCODE_STATE"
  printf '{"raw":"not json"}\n' > "$FAKE_OPENCODE_STATE"
  retention archive --provider opencode --older-than 30 --json
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" error)" = "malformed_provider_output" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]

  printf '{"error":"boom"}\n' > "$FAKE_CODEX_STATE"
  retention archive --provider codex --older-than 30 --json
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" error)" = "provider_error" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]

  printf '{"sessions":[{"id":"old-1","updatedAt":"2026-10-01T00:00:00Z"}]}\n' > "$FAKE_CODEX_STATE"
  retention archive --provider codex --older-than 30 --json
  TOKEN="$(field "$OUT" confirmation_token)"
  STATUS=0
  env FAKE_CODEX_FAIL=1 "$CLI" archive --provider codex --older-than 30 \
    --confirm "$TOKEN" --json >"$OUT_FILE" 2>"$ERR_FILE" || STATUS=$?
  OUT="$(cat "$OUT_FILE")"
  ERR="$(cat "$ERR_FILE")"
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" error)" = "provider_command_failed" ]
}

@test "missing provider runner is reported as absent and mutations fail cleanly" {
  STATUS=0
  env RIG_SESSION_RETENTION_CODEX_BIN="$TEST_ROOT/does-not-exist" \
    "$CLI" status --json >"$OUT_FILE" 2>"$ERR_FILE" || STATUS=$?
  OUT="$(cat "$OUT_FILE")"
  ERR="$(cat "$ERR_FILE")"
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" providers.codex.runner.state)" = "absent" ]
  STATUS=0
  env RIG_SESSION_RETENTION_CODEX_BIN="$TEST_ROOT/does-not-exist" \
    "$CLI" archive --provider codex --older-than 30 --json \
    >"$OUT_FILE" 2>"$ERR_FILE" || STATUS=$?
  OUT="$(cat "$OUT_FILE")"
  ERR="$(cat "$ERR_FILE")"
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" error)" = "provider_unavailable" ]
}

@test "transcript and SQLite decoys are never read, moved, or modified" {
  mkdir -p "$HOME/.codex/sessions" "$HOME/.codex/archived_sessions" "$XDG_DATA_HOME/opencode"
  printf 'transcript-decoy\n' > "$HOME/.codex/sessions/decoy.jsonl"
  printf 'archived-decoy\n' > "$HOME/.codex/archived_sessions/decoy.jsonl"
  printf 'sqlite-decoy\n' > "$XDG_DATA_HOME/opencode/opencode.db"
  chmod 000 "$HOME/.codex/sessions" "$HOME/.codex/archived_sessions" "$XDG_DATA_HOME/opencode"
  printf '{"cleanupPeriodDays":30}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
  codex_sessions '[
    {"id":"old-1","title":"Old","updatedAt":"2026-10-01T00:00:00Z"}
  ]'
  opencode_sessions '[
    {"id":"ses_old","title":"Old","updatedAt":"2026-10-01T00:00:00Z"}
  ]'

  retention status --json
  [ "$STATUS" -eq 0 ]
  retention archive --provider codex --older-than 30 --json
  [ "$STATUS" -eq 0 ]
  TOKEN="$(field "$OUT" confirmation_token)"
  retention archive --provider codex --older-than 30 --confirm "$TOKEN" --json
  [ "$STATUS" -eq 0 ]
  retention config --provider claude --cleanup-period-days 14 --json
  [ "$STATUS" -eq 0 ]
  CONFIG_TOKEN="$(field "$OUT" confirmation_token)"
  retention config --provider claude --cleanup-period-days 14 --confirm "$CONFIG_TOKEN" --json
  [ "$STATUS" -eq 0 ]

  chmod 700 "$HOME/.codex/sessions" "$HOME/.codex/archived_sessions" "$XDG_DATA_HOME/opencode"
  [ "$(cat "$HOME/.codex/sessions/decoy.jsonl")" = "transcript-decoy" ]
  [ "$(cat "$HOME/.codex/archived_sessions/decoy.jsonl")" = "archived-decoy" ]
  [ "$(cat "$XDG_DATA_HOME/opencode/opencode.db")" = "sqlite-decoy" ]
  [ "$(call_log)" = "codex archive old-1" ]
}

@test "installer wires the global helper, global skill, and project command parity without an OpenCode global tier" {
  FAKE_HOME="$TEST_ROOT/install-home"
  PROJ="$TEST_ROOT/project-install"
  FAKE_BIN="$TEST_ROOT/install-bin"
  mkdir -p "$FAKE_HOME" "$PROJ" "$FAKE_BIN"
  git -C "$PROJ" init -q
  git -C "$PROJ" config user.email test@example.com
  git -C "$PROJ" config user.name Test
  git -C "$PROJ" commit -q --allow-empty -m init
  cat > "$FAKE_BIN/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$FAKE_BIN/opencode"

  run env -u CLAUDE_CONFIG_DIR -u CODEX_HOME -u XDG_CONFIG_HOME -u XDG_DATA_HOME \
    -u RIG_SESSION_RETENTION_CODEX_BIN -u RIG_SESSION_RETENTION_OPENCODE_BIN \
    HOME="$FAKE_HOME" PATH="$FAKE_BIN:$PATH" bash "$REPO_ROOT/install.sh" \
    --target "$PROJ" --project-name Retention --tracking repo --strategy merge \
    --project-agent all --global-agent both --no-notifications --yes
  [ "$status" -eq 0 ] || { printf '%s\n' "$output"; return 1; }

  for dest in "$PROJ/bin/rig-session-retention" \
              "$FAKE_HOME/.claude/bin/rig-session-retention" \
              "$FAKE_HOME/.agents/bin/rig-session-retention"; do
    [ -x "$dest" ] || { echo "missing executable: $dest"; return 1; }
    cmp -s "$dest" "$REPO_ROOT/templates/global/bin/rig-session-retention"
  done

  [ -f "$FAKE_HOME/.claude/skills/rig-session-retention-basics/SKILL.md" ]
  [ -f "$FAKE_HOME/.agents/skills/rig-session-retention-basics/SKILL.md" ]
  [ -f "$PROJ/.claude/commands/rig-session-retention.md" ]
  [ -f "$PROJ/.agents/skills/rig-session-retention/SKILL.md" ]
  [ -f "$PROJ/.agents/skills/rig-session-retention/references/command.md" ]
  [ -f "$PROJ/.opencode/commands/rig-session-retention.md" ]
  [ -f "$PROJ/.opencode/skills/rig-session-retention/SKILL.md" ]
  [ ! -e "$FAKE_HOME/.config/opencode/skills/rig-session-retention/SKILL.md" ]
  [ ! -e "$FAKE_HOME/.config/opencode/commands/rig-session-retention.md" ]

  grep -q '  bin/rig-session-retention$' "$PROJ/.rig/memory/.rig-manifest"
  grep -q '  \.claude/commands/rig-session-retention\.md$' "$PROJ/.rig/memory/.rig-manifest"
  grep -q '  bin/rig-session-retention$' "$FAKE_HOME/.claude/.rig-global-manifest"
  grep -q '  skills/rig-session-retention-basics/SKILL.md$' "$FAKE_HOME/.claude/.rig-global-manifest"
  grep -q '  \.agents/bin/rig-session-retention$' "$FAKE_HOME/.agents/.rig-global-manifest"
  grep -q '  \.agents/skills/rig-session-retention-basics/SKILL.md$' "$FAKE_HOME/.agents/.rig-global-manifest"
}

@test "docs, index, changelog, tips decision, skill, and command state provider limits" {
  DOC="$REPO_ROOT/docs/session-retention.md"
  [ -f "$DOC" ]
  grep -Fq 'OpenCode project-tier' "$DOC"
  grep -Fq 'no Rig global' "$DOC"
  grep -Fq 'cleanupPeriodDays' "$DOC"
  grep -Fq 'SQLite' "$DOC"
  grep -Fq '(session-retention.md)' "$REPO_ROOT/docs/INDEX.md"
  grep -Fq '#1165' "$REPO_ROOT/CHANGELOG.md"
  grep -Fq 'rig-session-retention' "$REPO_ROOT/templates/project/.rig/contextual-tips.sh"
  grep -Fq 'No tip' "$REPO_ROOT/templates/project/.rig/contextual-tips.sh"
  [ -f "$REPO_ROOT/templates/global/skills/rig-session-retention-basics.md" ]
  [ -f "$REPO_ROOT/templates/project/.claude/commands/rig-session-retention.md" ]
  grep -Fq 'OpenCode' "$REPO_ROOT/templates/global/skills/rig-session-retention-basics.md"
  grep -Fq 'OpenCode project-tier' "$REPO_ROOT/templates/project/.claude/commands/rig-session-retention.md"
  grep -Fq 'confirmation_token' "$REPO_ROOT/templates/project/.claude/commands/rig-session-retention.md"
}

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
  export FAKE_CODEX_LIST_LOG="$TEST_ROOT/codex-list.log"
  export FAKE_OPENCODE_LIST_LOG="$TEST_ROOT/opencode-list.log"
  : > "$FAKE_CALL_LOG"
  : > "$FAKE_CODEX_LIST_LOG"
  : > "$FAKE_OPENCODE_LIST_LOG"

  cat > "$RIG_SESSION_RETENTION_CODEX_BIN" <<'PY'
#!/usr/bin/env python3
import json, os, re, select, sys, time

args = sys.argv[1:]
log = os.environ["FAKE_CALL_LOG"]
state_path = os.environ["FAKE_CODEX_STATE"]
list_log = os.environ.get("FAKE_CODEX_LIST_LOG")
UUID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")


def load():
    try:
        return json.load(open(state_path, encoding="utf-8"))
    except Exception:
        return {"sessions": []}


def fail(message, code=2):
    sys.stderr.write(message + "\n")
    sys.exit(code)


if args[:2] == ["app-server", "generate-json-schema"]:
    if "--out" not in args:
        fail("generate-json-schema requires --out")
    out = args[args.index("--out") + 1]
    os.makedirs(os.path.join(out, "v2"), exist_ok=True)
    params = {
        "type": "object",
        "properties": {
            "archived": {"type": ["boolean", "null"]},
            "cursor": {"type": ["string", "null"]},
            "limit": {"type": ["integer", "null"]},
        },
    }
    if os.environ.get("FAKE_CODEX_SCHEMA_OMIT_ARCHIVED") == "1":
        params["properties"].pop("archived", None)
    with open(os.path.join(out, "v2", "ThreadListParams.json"), "w", encoding="utf-8") as handle:
        json.dump(params, handle)
    with open(os.path.join(out, "v2", "ThreadListResponse.json"), "w", encoding="utf-8") as handle:
        json.dump(
            {
                "type": "object",
                "properties": {
                    "data": {"type": "array"},
                    "nextCursor": {"type": ["string", "null"]},
                },
            },
            handle,
        )
    sys.exit(0)

if args[:1] == ["app-server"]:
    state = load()
    mode = os.environ.get("FAKE_CODEX_APP_SERVER_MODE", "ok")

    def emit(message):
        sys.stdout.write(json.dumps(message) + "\n")
        sys.stdout.flush()

    def writer_closed():
        try:
            poller = select.poll()
            poller.register(
                sys.stdin.fileno(),
                select.POLLIN | select.POLLHUP | select.POLLERR,
            )
            for _, event in poller.poll(0):
                if event & (select.POLLHUP | select.POLLERR):
                    return True
        except Exception:
            pass
        return False

    initialized = False
    while True:
        line = sys.stdin.readline()
        if not line:
            break
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            sys.stderr.write("malformed JSON request\n")
            sys.exit(2)
        if msg.get("id") == 1 and msg.get("method") == "initialize":
            emit({"jsonrpc": "2.0", "id": 1, "result": {"serverInfo": {"name": "fake"}}})
            # A single-payload writer closes stdin before reading this response.
            # Like the real server, stop instead of consuming later buffered lines.
            if writer_closed():
                sys.exit(0)
            if mode == "eof_after_initialize":
                sys.exit(0)
            if mode == "malformed_after_initialize":
                sys.stdout.write("not-json\n")
                sys.stdout.flush()
                sys.exit(0)
            if mode == "hang_after_initialize":
                time.sleep(30)
                sys.exit(0)
            continue
        if msg.get("method") == "initialized" and msg.get("id") is None:
            initialized = True
            continue
        if msg.get("id") == 2 and msg.get("method") == "thread/list":
            if not initialized:
                emit({"jsonrpc": "2.0", "id": 2, "error": {"code": -1, "message": "thread/list before initialized"}})
                continue
            if state.get("error"):
                emit({"jsonrpc": "2.0", "id": 2, "error": {"code": -1, "message": state["error"]}})
                continue
            params = msg.get("params")
            if not isinstance(params, dict) or type(params.get("archived")) is not bool:
                emit({"jsonrpc": "2.0", "id": 2, "error": {"code": -1, "message": "thread/list requires boolean archived"}})
                continue
            if type(params.get("limit")) is not int or params["limit"] < 1:
                emit({"jsonrpc": "2.0", "id": 2, "error": {"code": -1, "message": "thread/list requires positive limit"}})
                continue
            cursor = params.get("cursor")
            offset = 0
            if cursor is not None:
                match = re.fullmatch(r"offset:(\d+)", cursor) if isinstance(cursor, str) else None
                if not match:
                    emit({"jsonrpc": "2.0", "id": 2, "error": {"code": -1, "message": "invalid cursor"}})
                    continue
                offset = int(match.group(1))
            if list_log:
                with open(list_log, "a", encoding="utf-8") as handle:
                    handle.write(json.dumps(params, sort_keys=True) + "\n")
            rows = [
                row
                for row in state.get("sessions", [])
                if bool(row.get("archived")) == params["archived"]
            ]
            page_size = min(int(state.get("page_size", params["limit"])), params["limit"])
            page = rows[offset:offset + page_size]
            next_cursor = "offset:%d" % (offset + page_size) if offset + page_size < len(rows) else None
            clean = [{k: v for k, v in row.items() if k != "archived"} for row in page]
            emit({"jsonrpc": "2.0", "id": 2, "result": {"data": clean, "nextCursor": next_cursor}})
            continue
    sys.exit(0)

if args[:1] and args[0] in ("archive", "unarchive", "delete"):
    if args[0] == "delete":
        if len(args) != 3 or args[1] != "--force" or not UUID.fullmatch(args[2]):
            fail("codex delete requires --force <uuid>")
    elif len(args) != 2:
        fail("codex %s requires a session id" % args[0])
    with open(log, "a", encoding="utf-8") as handle:
        handle.write("codex " + " ".join(args) + "\n")
    if os.environ.get("FAKE_CODEX_FAIL") == "1" or os.environ.get("FAKE_CODEX_FAIL_ID") == args[-1]:
        fail("simulated codex failure", 1)
    sys.exit(0)
fail("unexpected codex args")
PY
  chmod +x "$RIG_SESSION_RETENTION_CODEX_BIN"

  cat > "$RIG_SESSION_RETENTION_OPENCODE_BIN" <<'PY'
#!/usr/bin/env python3
import json, os, re, sys
from datetime import datetime, timezone
from urllib.parse import unquote

args = sys.argv[1:]
log = os.environ["FAKE_CALL_LOG"]
state_path = os.environ["FAKE_OPENCODE_STATE"]
list_log = os.environ.get("FAKE_OPENCODE_LIST_LOG")


def load():
    try:
        return json.load(open(state_path, encoding="utf-8"))
    except Exception:
        return {"sessions": []}


def save(state):
    with open(state_path, "w", encoding="utf-8") as handle:
        json.dump(state, handle)


def fail(message, code=2):
    sys.stderr.write(message + "\n")
    sys.exit(code)


def to_ms(value):
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return int(value if value > 1e12 else value * 1000)
    if isinstance(value, str) and value:
        text = value[:-1] + "+00:00" if value.endswith("Z") else value
        try:
            parsed = datetime.fromisoformat(text)
            if parsed.tzinfo is None:
                parsed = parsed.replace(tzinfo=timezone.utc)
            return int(parsed.timestamp() * 1000)
        except ValueError:
            return 0
    return 0


def is_archived(row):
    time_block = row.get("time") if isinstance(row.get("time"), dict) else {}
    return bool(
        row.get("archived") is True
        or row.get("status") == "archived"
        or ("archived" in time_block and time_block.get("archived") is not None)
    )


def active_ids(state):
    ids = set(state.get("active", []) if isinstance(state.get("active"), list) else [])
    for row in state.get("sessions", []):
        if row.get("active") is True or row.get("status") == "active":
            ids.add(row["id"])
    return ids


def expose(row, active):
    item = {
        key: row[key]
        for key in (
            "id", "parentID", "title", "projectID", "agent", "model", "cost",
            "tokens", "outcome", "location", "subpath", "metadata",
            "permissions", "revert", "fork",
        )
        if key in row
    }
    time_block = {}
    if isinstance(row.get("time"), dict):
        time_block.update(row["time"])
    if "createdAt" in row:
        time_block.setdefault("created", to_ms(row["createdAt"]))
    if "updatedAt" in row:
        time_block.setdefault("updated", to_ms(row["updatedAt"]))
    if "updated" not in time_block:
        time_block["updated"] = time_block.get("created", 0)
    if "created" not in time_block:
        time_block["created"] = time_block["updated"]
    if is_archived(row):
        time_block["archived"] = time_block["updated"]
    else:
        time_block.pop("archived", None)
    item["time"] = time_block
    return item


if args[:2] == ["session", "list"]:
    state = load()
    if state.get("raw") is not None:
        sys.stdout.write(state["raw"])
        sys.exit(int(os.environ.get("FAKE_OPENCODE_LIST_FAIL", "0")))
    count = 100
    for index, value in enumerate(args):
        if value in ("--max-count", "-n") and index + 1 < len(args):
            count = int(args[index + 1])
    rows = [row for row in state.get("sessions", []) if not row.get("parentID")][:count]
    print(json.dumps([
        {
            "id": row["id"],
            "title": row.get("title", ""),
            "updated": to_ms(row.get("updatedAt")),
            "created": to_ms(row.get("createdAt") or row.get("updatedAt")),
            "projectId": "fake-project",
            "directory": "/tmp/fake-project",
        }
        for row in rows
    ]))
    sys.exit(0)

if args[:1] == ["api"]:
    if len(args) < 3:
        fail("api requires method and path")
    method, path = args[1], args[2]
    params = {}
    data = None
    index = 3
    while index < len(args):
        if args[index] == "--param" and index + 1 < len(args):
            key, _, value = args[index + 1].partition("=")
            params[key] = value
            index += 2
        elif args[index] == "--data" and index + 1 < len(args):
            data = args[index + 1]
            index += 2
        elif args[index] == "--header" and index + 1 < len(args):
            index += 2
        else:
            fail("unexpected api argument: %s" % args[index])
    state = load()
    if method == "GET" and path == "/api/session":
        if state.get("raw") is not None:
            sys.stdout.write(state["raw"])
            sys.exit(int(os.environ.get("FAKE_OPENCODE_LIST_FAIL", "0")))
        if os.environ.get("FAKE_OPENCODE_LIST_FAIL") == "1":
            fail("simulated list failure", 1)
        if params.get("order", "desc") not in ("asc", "desc"):
            fail("invalid order")
        rows = list(state.get("sessions", []))
        if params.get("parentID") == "null":
            rows = [row for row in rows if not row.get("parentID")]
        if "archived" in params:
            if params["archived"] not in ("true", "false"):
                fail("invalid archived")
            wanted = params["archived"] == "true"
            rows = [row for row in rows if is_archived(row) == wanted]
        try:
            limit = int(params.get("limit", "50"))
        except ValueError:
            fail("invalid limit")
        if limit < 1:
            fail("limit must be positive")
        page_size = min(limit, int(state.get("page_size", 100)))
        offset = 0
        if "cursor" in params:
            match = re.fullmatch(r"offset:(\d+)", params["cursor"])
            if not match:
                fail("invalid cursor")
            offset = int(match.group(1))
        page = rows[offset:offset + page_size]
        next_cursor = "offset:%d" % (offset + page_size) if offset + page_size < len(rows) else None
        if list_log:
            with open(list_log, "a", encoding="utf-8") as handle:
                handle.write(json.dumps({"method": method, "path": path, "params": params}, sort_keys=True) + "\n")
        active = active_ids(state)
        print(json.dumps({
            "data": [expose(row, active) for row in page],
            "cursor": {"previous": None, "next": next_cursor},
        }))
        sys.stdout.flush()
        count_path = state_path + ".listcount"
        try:
            count = int(open(count_path, encoding="utf-8").read().strip())
        except Exception:
            count = 0
        count += 1
        with open(count_path, "w", encoding="utf-8") as handle:
            handle.write(str(count))
        race_after = os.environ.get("FAKE_OPENCODE_RACE_AFTER_LIST")
        if race_after and count == int(race_after):
            race_state = load()
            race_mode = os.environ.get("FAKE_OPENCODE_RACE_MODE", "child")
            if race_mode == "child":
                child_id = os.environ.get("FAKE_OPENCODE_RACE_CHILD_ID", "ses_race_child")
                race_state.setdefault("sessions", []).append({
                    "id": child_id,
                    "title": "Race-added child",
                    "updatedAt": os.environ.get(
                        "FAKE_OPENCODE_RACE_CHILD_UPDATED", "2026-10-02T00:00:00Z"
                    ),
                    "parentID": os.environ.get("FAKE_OPENCODE_RACE_PARENT_ID", "ses_root"),
                })
                if os.environ.get("FAKE_OPENCODE_RACE_ACTIVE") == "1":
                    race_state.setdefault("active", []).append(child_id)
                if os.environ.get("FAKE_OPENCODE_RACE_ARCHIVED") == "1":
                    race_state["sessions"][-1]["archived"] = True
            elif race_mode == "active":
                race_state.setdefault("active", []).append(
                    os.environ["FAKE_OPENCODE_RACE_SESSION_ID"]
                )
            elif race_mode == "reparent":
                target = os.environ["FAKE_OPENCODE_RACE_SESSION_ID"]
                for row in race_state.get("sessions", []):
                    if row.get("id") == target:
                        row.pop("parentID", None)
            save(race_state)
        sys.exit(0)
    if method == "GET" and path == "/api/session/active":
        active = active_ids(state)
        print(json.dumps({"data": {session_id: {"type": "running"} for session_id in sorted(active)}}))
        sys.exit(0)
    if method == "PATCH" and re.fullmatch(r"/api/session/[^/]+", path):
        session_id = unquote(path.rsplit("/", 1)[1])
        if data is None:
            fail("PATCH requires --data")
        try:
            body = json.loads(data)
        except ValueError:
            fail("PATCH body is not JSON")
        if (
            not isinstance(body, dict)
            or set(body) != {"archived"}
            or type(body.get("archived")) is not bool
        ):
            fail("PATCH body must be exactly {\"archived\": boolean}")
        rows = state.get("sessions", [])
        matched = [row for row in rows if row.get("id") == session_id]
        if not matched:
            fail("session not found", 1)
        with open(log, "a", encoding="utf-8") as handle:
            handle.write("opencode api PATCH %s --data %s\n" % (
                path, json.dumps(body, separators=(",", ":"))
            ))
        if os.environ.get("FAKE_OPENCODE_FAIL") == "1" or os.environ.get("FAKE_OPENCODE_FAIL_ID") == session_id:
            fail("simulated opencode failure", 1)
        matched[0]["archived"] = body["archived"]
        if not body["archived"]:
            matched[0].pop("archived", None)
            if isinstance(matched[0].get("time"), dict):
                matched[0]["time"].pop("archived", None)
        save(state)
        sys.exit(0)
    fail("HTTP 404 Not Found: unsupported OpenCode API route %s %s" % (method, path), 1)

if args[:2] == ["session", "delete"]:
    if len(args) != 3:
        fail("session delete requires a session id")
    session_id = args[2]
    state = load()
    with open(log, "a", encoding="utf-8") as handle:
        handle.write("opencode session delete " + session_id + "\n")
    if os.environ.get("FAKE_OPENCODE_FAIL") == "1" or os.environ.get("FAKE_OPENCODE_FAIL_ID") == session_id:
        fail("simulated opencode failure", 1)
    rows = state.get("sessions", [])
    remove = {session_id}
    changed = True
    while changed:
        changed = False
        for row in rows:
            if row.get("id") not in remove and row.get("parentID") in remove:
                remove.add(row["id"])
                changed = True
    state["sessions"] = [row for row in rows if row.get("id") not in remove]
    save(state)
    sys.exit(0)
fail("unexpected opencode args: " + " ".join(args))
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

@test "Codex delete is explicit, requires UUIDs with --force, and accounts for cascades" {
  P="11111111-1111-4111-8111-111111111111"
  C="22222222-2222-4222-8222-222222222222"
  G="33333333-3333-4333-8333-333333333333"
  O="44444444-4444-4444-8444-444444444444"
  codex_sessions "[
    {\"id\":\"$P\",\"title\":\"Parent\",\"updatedAt\":\"2026-10-01T00:00:00Z\"},
    {\"id\":\"$C\",\"title\":\"Child\",\"updatedAt\":\"2026-10-02T00:00:00Z\",\"parentId\":\"$P\"},
    {\"id\":\"$G\",\"title\":\"Grandchild\",\"updatedAt\":\"2026-10-03T00:00:00Z\",\"parentId\":\"$C\"},
    {\"id\":\"$O\",\"title\":\"Other\",\"updatedAt\":\"2026-10-04T00:00:00Z\"}
  ]"
  retention archive --provider codex --session "$P" --json
  [ "$STATUS" -eq 0 ]
  ARCHIVE_TOKEN="$(field "$OUT" confirmation_token)"
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert [r["id"] for r in d["sessions"]] == [sys.argv[1]], d["sessions"]
' "$P"

  retention delete --provider codex --session "$P" --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" action)" = "delete" ]
  DELETE_TOKEN="$(field "$OUT" confirmation_token)"
  python3 - "$OUT" "$P" "$C" "$G" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
p, c, g = sys.argv[2:5]
assert [r["id"] for r in d["sessions"]] == [p], d["sessions"]
assert sorted(r["id"] for r in d["cascaded"]) == sorted([c, g]), d["cascaded"]
assert d["cascade_count"] == 2
assert d["sessions"][0]["source"] == "direct"
assert all(r["source"] == "cascade" for r in d["cascaded"])
PY
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]

  retention delete --provider codex --session "$P" --confirm "$ARCHIVE_TOKEN" --json
  [ "$STATUS" -eq 3 ]
  [ "$(field "$OUT" error)" = "confirmation_mismatch" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]

  retention delete --provider codex --session "$P" --confirm "$DELETE_TOKEN" --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" applied)" = "true" ]
  LOG="$(call_log)"
  python3 - "$LOG" "$G" "$C" "$P" <<'PY'
import sys
lines = sys.argv[1].splitlines()
g, c, p = sys.argv[2:5]
assert lines == [
    "codex delete --force " + g,
    "codex delete --force " + c,
    "codex delete --force " + p,
], lines
PY
}

@test "Codex delete refuses non-UUID ids before any mutation" {
  P="11111111-1111-4111-8111-111111111111"
  codex_sessions "[
    {\"id\":\"$P\",\"title\":\"Parent\",\"updatedAt\":\"2026-10-01T00:00:00Z\"},
    {\"id\":\"not-a-uuid\",\"title\":\"Named\",\"updatedAt\":\"2026-10-02T00:00:00Z\"}
  ]"
  retention delete --provider codex --session "$P" --session not-a-uuid --json
  [ "$STATUS" -eq 3 ]
  [ "$(field "$OUT" error)" = "non_uuid_session" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]
}

@test "Codex cascade protection blocks deleting a parent with an active or keep-last descendant" {
  PA="aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
  CA="bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
  PB="cccccccc-cccc-4ccc-8ccc-cccccccccccc"
  CB="dddddddd-dddd-4ddd-8ddd-dddddddddddd"
  codex_sessions "[
    {\"id\":\"$PA\",\"title\":\"Parent A\",\"updatedAt\":\"2026-10-01T00:00:00Z\"},
    {\"id\":\"$CA\",\"title\":\"Active child\",\"updatedAt\":\"2026-10-02T00:00:00Z\",\"parentId\":\"$PA\",\"active\":true},
    {\"id\":\"$PB\",\"title\":\"Parent B\",\"updatedAt\":\"2026-10-01T00:00:00Z\"},
    {\"id\":\"$CB\",\"title\":\"New child\",\"updatedAt\":\"2026-12-20T00:00:00Z\",\"parentId\":\"$PB\"}
  ]"
  retention delete --provider codex --session "$PA" --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" confirmation_token)" = "null" ]
  python3 - "$OUT" "$PA" "$CA" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
pa, ca = sys.argv[2:4]
assert d["sessions"] == [], d
assert "no_eligible_sessions" in d["refusal_reasons"]
reasons = {r["id"]: set(r["reasons"]) for r in d["protected"]}
assert "cascade_contains_protected" in reasons[pa], reasons
assert "active_session" in reasons[ca], reasons
PY
  retention delete --provider codex --session "$PA" --confirm anything --json
  [ "$STATUS" -eq 3 ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]

  retention delete --provider codex --session "$PB" --keep-last 1 --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" confirmation_token)" = "null" ]
  python3 - "$OUT" "$PB" "$CB" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
pb, cb = sys.argv[2:4]
reasons = {r["id"]: set(r["reasons"]) for r in d["protected"]}
assert "keep_last" in reasons[cb], reasons
assert "cascade_contains_protected" in reasons[pb], reasons
PY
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

@test "Codex app-server handshake is interactive and reports malformed, EOF, and timeout failures" {
  codex_sessions '[
    {"id":"old-1","title":"Old one","updatedAt":"2026-10-01T00:00:00Z"}
  ]'
  : > "$FAKE_CODEX_LIST_LOG"
  retention archive --provider codex --older-than 30 --json
  [ "$STATUS" -eq 0 ]
  TOKEN="$(field "$OUT" confirmation_token)"
  [ -n "$TOKEN" ]
  [ -s "$FAKE_CODEX_LIST_LOG" ]
  if grep -Fq 'offset:' "$FAKE_CODEX_LIST_LOG"; then return 1; fi

  : > "$FAKE_CALL_LOG"
  for mode in eof_after_initialize malformed_after_initialize; do
    STATUS=0
    env FAKE_CODEX_APP_SERVER_MODE="$mode" "$CLI" archive --provider codex \
      --older-than 30 --json >"$OUT_FILE" 2>"$ERR_FILE" || STATUS=$?
    OUT="$(cat "$OUT_FILE")"
    ERR="$(cat "$ERR_FILE")"
    [ "$STATUS" -ne 0 ]
    [ "$(field "$OUT" error)" = "malformed_provider_output" ]
  done

  STATUS=0
  env RIG_SESSION_RETENTION_CODEX_TIMEOUT=0.3 \
    FAKE_CODEX_APP_SERVER_MODE=hang_after_initialize \
    "$CLI" archive --provider codex --older-than 30 --json \
    >"$OUT_FILE" 2>"$ERR_FILE" || STATUS=$?
  OUT="$(cat "$OUT_FILE")"
  ERR="$(cat "$ERR_FILE")"
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" error)" = "provider_timeout" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]
}

@test "Codex schema-driven thread/list paginates active and archived threads and fails closed on unsupported schema" {
  printf '{"sessions":[
    {"id":"old-live-a","title":"Live A","updatedAt":"2026-10-01T00:00:00Z"},
    {"id":"old-live-b","title":"Live B","updatedAt":"2026-10-02T00:00:00Z"},
    {"id":"old-arch-a","title":"Arch A","updatedAt":"2026-10-03T00:00:00Z","archived":true},
    {"id":"old-arch-b","title":"Arch B","updatedAt":"2026-10-04T00:00:00Z","archived":true}
  ],"page_size":1}\n' > "$FAKE_CODEX_STATE"

  retention restore --provider codex --older-than 30 --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" counts.listed)" = "4" ]
  python3 - "$OUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert sorted(r["id"] for r in d["sessions"]) == ["old-arch-a", "old-arch-b"], d["sessions"]
PY
  python3 - "$FAKE_CODEX_LIST_LOG" <<'PY'
import json, sys
entries = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
assert any(e["archived"] is False and "cursor" in e for e in entries), entries
assert any(e["archived"] is True and "cursor" in e for e in entries), entries
archived_calls = [e for e in entries if e["archived"] is True]
assert len(archived_calls) == 2, entries
assert archived_calls[0].get("cursor") is None or archived_calls[0].get("cursor") == "offset:1", entries
assert archived_calls[1].get("cursor") == "offset:1", entries
PY

  printf '{"sessions":[]}\n' > "$FAKE_CODEX_STATE"
  : > "$FAKE_CALL_LOG"
  STATUS=0
  env FAKE_CODEX_SCHEMA_OMIT_ARCHIVED=1 "$CLI" archive --provider codex \
    --older-than 30 --json >"$OUT_FILE" 2>"$ERR_FILE" || STATUS=$?
  OUT="$(cat "$OUT_FILE")"
  ERR="$(cat "$ERR_FILE")"
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" error)" = "schema_unsupported" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]
}

@test "Codex multi-entry provider failure stops immediately and reports completed writes" {
  codex_sessions '[
    {"id":"old-1","title":"One","updatedAt":"2026-10-01T00:00:00Z"},
    {"id":"old-2","title":"Two","updatedAt":"2026-10-02T00:00:00Z"},
    {"id":"old-3","title":"Three","updatedAt":"2026-10-03T00:00:00Z"}
  ]'
  retention archive --provider codex --older-than 30 --json
  [ "$STATUS" -eq 0 ]
  TOKEN="$(field "$OUT" confirmation_token)"
  [ -n "$TOKEN" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]

  STATUS=0
  env FAKE_CODEX_FAIL_ID=old-2 "$CLI" archive --provider codex --older-than 30 \
    --confirm "$TOKEN" --json >"$OUT_FILE" 2>"$ERR_FILE" || STATUS=$?
  OUT="$(cat "$OUT_FILE")"
  ERR="$(cat "$ERR_FILE")"
  [ "$STATUS" -ne 0 ]
  [ "$(field "$OUT" ok)" = "false" ]
  [ "$(field "$OUT" applied)" = "false" ]
  [ "$(field "$OUT" error)" = "provider_command_failed" ]
  python3 - "$OUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert [row["id"] for row in d["executed"]] == ["old-1"], d["executed"]
PY
  python3 - "$(call_log)" <<'PY'
import sys
lines = sys.argv[1].splitlines()
assert lines == ["codex archive old-1", "codex archive old-2"], lines
PY
}

@test "OpenCode enumerates the complete paginated graph including children and beyond 100 sessions" {
  python3 - "$FAKE_OPENCODE_STATE" <<'PY'
import json, sys
sessions = []
for index in range(105):
    sessions.append({
        "id": "ses_%03d" % index,
        "title": "Session %03d" % index,
        "updatedAt": "2026-10-01T00:00:00Z",
    })
sessions.append({
    "id": "ses_child",
    "title": "Child",
    "updatedAt": "2026-10-02T00:00:00Z",
    "parentID": "ses_000",
})
json.dump({"sessions": sessions, "active": ["ses_001"], "page_size": 50},
          open(sys.argv[1], "w", encoding="utf-8"))
PY

  retention archive --provider opencode --session ses_child --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" counts.listed)" = "106" ]
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert [r["id"] for r in d["sessions"]] == ["ses_child"], d["sessions"]
'
  python3 - "$FAKE_OPENCODE_LIST_LOG" <<'PY'
import json, sys
entries = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
assert len(entries) == 3, entries
assert entries[0]["method"] == "GET" and entries[0]["path"] == "/api/session", entries
assert "archived" not in entries[0]["params"] and "parentID" not in entries[0]["params"], entries
assert entries[0]["params"].get("limit") == "100", entries
assert "cursor" not in entries[0]["params"], entries
assert entries[1]["params"].get("cursor") == "offset:50", entries
assert entries[2]["params"].get("cursor") == "offset:100", entries
PY

  retention delete --provider opencode --session ses_000 --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" cascade_count)" = "1" ]
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert [r["id"] for r in d["cascaded"]] == ["ses_child"], d
'
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]

  retention archive --provider opencode --session ses_001 --json
  [ "$STATUS" -eq 0 ]
  python3 - "$OUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
reasons = {r["id"]: set(r["reasons"]) for r in d["protected"]}
assert "active_session" in reasons["ses_001"], reasons
PY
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
  python3 - "$LOG" <<'PY'
import sys
lines = sorted(sys.argv[1].splitlines())
assert lines == [
    'opencode api PATCH /api/session/ses_old_a --data {"archived":true}',
    'opencode api PATCH /api/session/ses_old_b --data {"archived":true}',
], lines
PY

  : > "$FAKE_CALL_LOG"
  retention restore --provider opencode --session ses_arch --json
  [ "$STATUS" -eq 0 ]
  RESTORE_TOKEN="$(field "$OUT" confirmation_token)"
  retention restore --provider opencode --session ses_arch --confirm "$RESTORE_TOKEN" --json
  [ "$STATUS" -eq 0 ]
  [ "$(call_log)" = 'opencode api PATCH /api/session/ses_arch --data {"archived":false}' ]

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

@test "OpenCode delete includes archived sessions while protecting active and keep-last sessions" {
  opencode_sessions '[
    {"id":"ses_arch_one","title":"Archived one","updatedAt":"2026-09-01T00:00:00Z","archived":true},
    {"id":"ses_arch_two","title":"Archived two","updatedAt":"2026-09-02T00:00:00Z","archived":true},
    {"id":"ses_live_old","title":"Live old","updatedAt":"2026-10-01T00:00:00Z","archived":false},
    {"id":"ses_new","title":"New","updatedAt":"2026-12-20T00:00:00Z","archived":false}
  ]'
  unset OPENCODE_SESSION_ID
  retention delete --provider opencode --session ses_arch_one --json
  [ "$STATUS" -eq 0 ]
  EXPLICIT_TOKEN="$(field "$OUT" confirmation_token)"
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert [row["id"] for row in d["sessions"]] == ["ses_arch_one"], d["sessions"]
'
  retention delete --provider opencode --session ses_arch_one --confirm "$EXPLICIT_TOKEN" --json
  [ "$STATUS" -eq 0 ]
  [ "$(call_log)" = "opencode session delete ses_arch_one" ]

  : > "$FAKE_CALL_LOG"
  retention delete --provider opencode --older-than 30 --keep-last 1 --json
  [ "$STATUS" -eq 0 ]
  TOKEN="$(field "$OUT" confirmation_token)"
  printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert sorted(row["id"] for row in d["sessions"]) == ["ses_arch_two", "ses_live_old"], d["sessions"]
reasons = {row["id"]: set(row["reasons"]) for row in d["protected"]}
assert "keep_last" in reasons["ses_new"], reasons
'
  retention delete --provider opencode --older-than 30 --keep-last 1 --confirm "$TOKEN" --json
  [ "$STATUS" -eq 0 ]
  LOG="$(call_log)"
  printf '%s\n' "$LOG" | grep -Fq 'opencode session delete ses_arch_two'
  printf '%s\n' "$LOG" | grep -Fq 'opencode session delete ses_live_old'
  if printf '%s\n' "$LOG" | grep -Fq 'ses_new'; then return 1; fi
}

@test "provider failures and malformed provider output are refused without mutations" {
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

@test "OpenCode delete refuses a child added between preview and apply" {
  opencode_sessions '[
    {"id":"ses_root","title":"Root","updatedAt":"2026-10-01T00:00:00Z"}
  ]'
  unset OPENCODE_SESSION_ID
  retention delete --provider opencode --session ses_root --json
  [ "$STATUS" -eq 0 ]
  TOKEN="$(field "$OUT" confirmation_token)"
  python3 - "$FAKE_OPENCODE_STATE" <<'PY'
import json, sys
path = sys.argv[1]
state = json.load(open(path, encoding="utf-8"))
state["sessions"].append({
    "id": "ses_late_child",
    "title": "Late child",
    "updatedAt": "2026-10-02T00:00:00Z",
    "parentID": "ses_root",
})
json.dump(state, open(path, "w", encoding="utf-8"))
PY
  retention delete --provider opencode --session ses_root --confirm "$TOKEN" --json
  [ "$STATUS" -eq 3 ]
  [ "$(field "$OUT" error)" = "confirmation_mismatch" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]
  python3 - "$FAKE_OPENCODE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1], encoding="utf-8"))
assert sorted(row["id"] for row in state["sessions"]) == [
    "ses_late_child", "ses_root",
], state
PY
}

@test "OpenCode delete refuses a descendant that appears after the apply plan snapshot" {
  opencode_sessions '[
    {"id":"ses_root","title":"Root","updatedAt":"2026-10-01T00:00:00Z"}
  ]'
  unset OPENCODE_SESSION_ID
  retention delete --provider opencode --session ses_root --json
  [ "$STATUS" -eq 0 ]
  TOKEN="$(field "$OUT" confirmation_token)"
  export FAKE_OPENCODE_RACE_AFTER_LIST=2
  export FAKE_OPENCODE_RACE_PARENT_ID=ses_root
  retention delete --provider opencode --session ses_root --confirm "$TOKEN" --json
  [ "$STATUS" -eq 3 ]
  [ "$(field "$OUT" error)" = "confirmation_mismatch" ]
  [ "$(field "$OUT" applied)" = "false" ]
  [ "$(field "$OUT" executed)" = "[]" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]
  python3 - "$FAKE_OPENCODE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1], encoding="utf-8"))
assert sorted(row["id"] for row in state["sessions"]) == [
    "ses_race_child", "ses_root",
], state
PY
}

@test "OpenCode delete refuses active-state and parentage changes after the apply snapshot" {
  opencode_sessions '[
    {"id":"ses_root","title":"Root","updatedAt":"2026-10-01T00:00:00Z"},
    {"id":"ses_old","title":"Old","updatedAt":"2026-10-02T00:00:00Z"},
    {"id":"ses_child","title":"Child","updatedAt":"2026-10-03T00:00:00Z","parentID":"ses_root"}
  ]'
  unset OPENCODE_SESSION_ID
  retention delete --provider opencode --session ses_old --json
  [ "$STATUS" -eq 0 ]
  OLD_TOKEN="$(field "$OUT" confirmation_token)"
  export FAKE_OPENCODE_RACE_AFTER_LIST=3
  export FAKE_OPENCODE_RACE_MODE=active
  export FAKE_OPENCODE_RACE_SESSION_ID=ses_old
  retention delete --provider opencode --session ses_old --confirm "$OLD_TOKEN" --json
  [ "$STATUS" -eq 3 ]
  [ "$(field "$OUT" error)" = "confirmation_mismatch" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]
  unset FAKE_OPENCODE_RACE_MODE FAKE_OPENCODE_RACE_SESSION_ID

  : > "$FAKE_CALL_LOG"
  rm -f "$FAKE_OPENCODE_STATE.listcount"
  export FAKE_OPENCODE_RACE_AFTER_LIST=2
  retention delete --provider opencode --session ses_root --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" cascade_count)" = "1" ]
  ROOT_TOKEN="$(field "$OUT" confirmation_token)"
  export FAKE_OPENCODE_RACE_MODE=reparent
  export FAKE_OPENCODE_RACE_SESSION_ID=ses_child
  retention delete --provider opencode --session ses_root --confirm "$ROOT_TOKEN" --json
  [ "$STATUS" -eq 3 ]
  [ "$(field "$OUT" error)" = "confirmation_mismatch" ]
  [ "$(call_log | wc -l | tr -d ' ')" -eq 0 ]
  python3 - "$FAKE_OPENCODE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1], encoding="utf-8"))
assert sorted(row["id"] for row in state["sessions"]) == [
    "ses_child", "ses_old", "ses_root",
], state
PY
}

@test "OpenCode delete excludes an unrelated session appearing after the apply snapshot" {
  opencode_sessions '[
    {"id":"ses_root","title":"Root","updatedAt":"2026-10-01T00:00:00Z"}
  ]'
  unset OPENCODE_SESSION_ID
  retention delete --provider opencode --session ses_root --json
  [ "$STATUS" -eq 0 ]
  TOKEN="$(field "$OUT" confirmation_token)"
  export FAKE_OPENCODE_RACE_AFTER_LIST=2
  export FAKE_OPENCODE_RACE_CHILD_ID=ses_unrelated
  export FAKE_OPENCODE_RACE_PARENT_ID=ses_elsewhere
  retention delete --provider opencode --session ses_root --confirm "$TOKEN" --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" applied)" = "true" ]
  [ "$(field "$OUT" executed.0.id)" = "ses_root" ]
  [ "$(call_log)" = "opencode session delete ses_root" ]
  python3 - "$FAKE_OPENCODE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1], encoding="utf-8"))
assert [row["id"] for row in state["sessions"]] == ["ses_unrelated"], state
PY
}

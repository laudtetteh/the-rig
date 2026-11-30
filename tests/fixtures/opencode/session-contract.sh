#!/usr/bin/env bash
# Observe V2 session identity through an isolated, version-pinned HTTP server.
set -euo pipefail

if [[ -z "${OPENCODE_BIN:-}" || -z "${EXPECTED_VERSION:-}" ]]; then
  printf 'Usage: OPENCODE_BIN=/path/to/opencode EXPECTED_VERSION=2.4.2 bash %s\n' "$0" >&2
  exit 64
fi
if [[ ! -x "$OPENCODE_BIN" ]]; then
  printf 'OpenCode executable is not executable: %s\n' "$OPENCODE_BIN" >&2
  exit 66
fi
if [[ "$EXPECTED_VERSION" != "2.4.2" ]]; then
  printf 'No session identity fixture contract is defined for OpenCode %s\n' "$EXPECTED_VERSION" >&2
  exit 65
fi

python3 - "$OPENCODE_BIN" "$EXPECTED_VERSION" <<'PY'
import base64
import hashlib
import json
import os
import pathlib
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request


binary = pathlib.Path(sys.argv[1]).resolve()
expected_version = sys.argv[2]
version_output = subprocess.run(
    [str(binary), "--version"], check=True, text=True,
    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
).stdout.strip()
match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version_output)
reported_version = match.group(1) if match else ""
if reported_version != expected_version:
    raise SystemExit(f"OpenCode version mismatch: expected exactly {expected_version}, got {version_output}")

root = pathlib.Path(tempfile.mkdtemp(prefix="rig-opencode-session."))
home = root / "home"
project = root / "project"
for path in (home, project):
    path.mkdir(parents=True)
subprocess.run(["git", "init", "--quiet", str(project)], check=True)
env = os.environ.copy()
for name in list(env):
    upper = name.upper()
    if any(token in upper for token in (
        "API_KEY", "APIKEY", "ACCESS_TOKEN", "AUTH_TOKEN", "CLIENT_SECRET",
        "API_TOKEN", "SECRET_ACCESS_KEY", "CREDENTIAL", "OPENROUTER", "ANTHROPIC",
    )):
        env.pop(name, None)
for name, value in {
    "HOME": str(home),
    "XDG_CONFIG_HOME": str(home / "config"),
    "XDG_DATA_HOME": str(home / "data"),
    "XDG_CACHE_HOME": str(home / "cache"),
    "XDG_STATE_HOME": str(home / "state"),
    "OPENCODE_SERVER_PASSWORD": "rig-session-fixture-local-only",
}.items():
    env[name] = value
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
base = f"http://127.0.0.1:{port}"
auth = "Basic " + base64.b64encode(b"opencode:rig-session-fixture-local-only").decode("ascii")
server = None


def request(path, method="GET", payload=None, timeout=5):
    data = None if payload is None else json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        base + path,
        data=data,
        method=method,
        headers={"Authorization": auth, "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            body = response.read()
            return response.status, json.loads(body) if body else None
    except urllib.error.HTTPError as exc:
        body = exc.read()
        try:
            parsed = json.loads(body)
        except (ValueError, UnicodeDecodeError):
            parsed = {"message": body.decode("utf-8", "replace")}
        return exc.code, parsed


event_ready = threading.Event()
event_done = threading.Event()
event_observed = []
event_stream = {"status": None, "error": None}


def capture_create_event():
    req = urllib.request.Request(
        base + "/api/event?types=session.created",
        headers={"Authorization": auth, "Accept": "text/event-stream"},
    )
    try:
        response = urllib.request.urlopen(req, timeout=10)
        event_stream["status"] = response.status
        event_ready.set()
        for raw in response:
            line = raw.decode("utf-8", "replace").strip()
            if not line.startswith("data:"):
                continue
            try:
                payload = json.loads(line[5:].strip())
            except ValueError:
                continue
            event = payload.get("payload", payload)
            if event.get("type") == "session.created":
                data = event.get("properties", event.get("data", {}))
                event_observed.append({
                    "type": event.get("type"),
                    "session_id": data.get("info", {}).get("id", data.get("sessionID", data.get("id"))),
                    "event_id": payload.get("id"),
                    "event_created": payload.get("created"),
                    "event_durable_flag": payload.get("durable"),
                    "event_schema_keys": sorted(payload.keys()),
                    "payload_schema_keys": sorted(event.keys()),
                })
                event_done.set()
                return
    except Exception as exc:
        event_stream["error"] = type(exc).__name__
        event_ready.set()
    finally:
        event_done.set()


try:
    server = subprocess.Popen(
        [str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(port)],
        cwd=str(project), env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    openapi = None
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        if server.poll() is not None:
            raise SystemExit(f"OpenCode server exited with status {server.returncode}")
        try:
            status, openapi = request("/openapi.json", timeout=1)
            if status == 200 and isinstance(openapi, dict):
                break
        except (urllib.error.URLError, TimeoutError, OSError):
            pass
        time.sleep(0.2)
    if not isinstance(openapi, dict):
        raise SystemExit("Isolated OpenCode API did not become ready")
    if "/api/session" not in openapi.get("paths", {}):
        raise SystemExit("OpenCode API omitted /api/session")

    info_status, api_info = request("/api/info")
    if info_status != 200 or not isinstance(api_info, dict):
        raise SystemExit(f"OpenCode API info failed: HTTP {info_status}")
    if api_info.get("version") != expected_version:
        raise SystemExit(f"OpenCode API version mismatch: expected {expected_version}, got {api_info.get('version')}")

    event_thread = threading.Thread(target=capture_create_event, daemon=True)
    event_thread.start()
    if not event_ready.wait(5):
        event_stream["error"] = "event_stream_not_ready"
    create_status, created_response = request("/api/session", "POST", {"title": "rig-session-fixture-root"})
    if create_status != 200 or not isinstance(created_response, dict) or not isinstance(created_response.get("data"), dict):
        raise SystemExit(f"Session create failed: HTTP {create_status}")
    root_session = created_response["data"]
    root_id = root_session.get("id")
    if not isinstance(root_id, str) or not root_id.startswith("ses_"):
        raise SystemExit("Session create returned no native ses_ identity")
    root_location = (root_session.get("location") or {}).get("directory")
    if not root_location or os.path.realpath(root_location) != os.path.realpath(project):
        raise SystemExit(f"Session create did not use isolated project location: {root_location}")

    get_status, fetched_response = request("/api/session/" + urllib.parse.quote(root_id, safe=""))
    if get_status != 200 or fetched_response.get("data", {}).get("id") != root_id:
        raise SystemExit("GET session did not round-trip the exact created identity")

    child_status, child_response = request(
        "/api/session", "POST", {"title": "rig-session-fixture-child", "parentID": root_id}
    )
    if child_status != 200 or not isinstance(child_response, dict) or not isinstance(child_response.get("data"), dict):
        raise SystemExit(f"Child session create failed: HTTP {child_status}")
    child_session = child_response["data"]
    child_id = child_session.get("id")
    if not isinstance(child_id, str) or not child_id.startswith("ses_") or child_id == root_id:
        raise SystemExit("Child create did not return a distinct native ses_ identity")
    if child_session.get("parentID") != root_id:
        raise SystemExit("Child create did not preserve parentID")
    child_get_status, child_fetched = request("/api/session/" + urllib.parse.quote(child_id, safe=""))
    if child_get_status != 200 or child_fetched.get("data", {}).get("parentID") != root_id:
        raise SystemExit("GET child did not round-trip its parent identity")

    fork_initial_status, fork_initial_response = request(
        f"/api/session/{urllib.parse.quote(root_id, safe='')}/fork", "POST", {}
    )

    run_result = None
    try:
        run_result = subprocess.run(
            [str(binary), "run", "--standalone", "--session", root_id,
             "--model", "openai/gpt-4o-mini", "rig fixture resume probe"],
            cwd=str(project), env=env, text=True, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, timeout=20,
        )
        run_exit = run_result.returncode
        run_output = run_result.stdout[-1200:]
    except subprocess.TimeoutExpired as exc:
        run_exit = 124
        output = exc.stdout or b""
        run_output = output.decode("utf-8", "replace")[-1200:] if isinstance(output, bytes) else str(output)[-1200:]

    messages_status, messages_response = request(f"/api/session/{urllib.parse.quote(root_id, safe='')}/message")
    messages = (messages_response or {}).get("data", []) if isinstance(messages_response, dict) else []
    user_messages_status, user_messages_response = request(
        f"/api/session/{urllib.parse.quote(root_id, safe='')}/message?type=user"
    )
    user_messages = (user_messages_response or {}).get("data", []) if isinstance(user_messages_response, dict) else []
    if user_messages_status != 200 or not user_messages:
        raise SystemExit("CLI --session attempt did not persist a user message on the requested native session")

    fork_status, fork_response = request(
        f"/api/session/{urllib.parse.quote(root_id, safe='')}/fork", "POST", {}
    )
    fork_observation = {
        "fork_initial_status": fork_initial_status,
        "fork_initial_error": (fork_initial_response or {}).get("message"),
        "fork_status": fork_status,
        "fork_created": False,
        "fork_error_tag": (fork_response or {}).get("_tag"),
        "fork_error": (fork_response or {}).get("message"),
    }
    if fork_status == 200:
        forked = fork_response.get("data", {})
        if not isinstance(forked.get("id"), str) or not forked["id"].startswith("ses_") or forked["id"] == root_id:
            raise SystemExit("Successful fork did not return a distinct native ses_ identity")
        boundary = forked.get("fork") or {}
        if boundary.get("sessionID") != root_id:
            raise SystemExit("Successful fork did not identify its native source session")
        fork_observation.update({
            "fork_created": True,
            "fork_id": forked.get("id"),
            "fork_parent_id": forked.get("parentID"),
            "fork_boundary": forked.get("fork"),
        })
        fork_messages_status, fork_messages_response = request(
            f"/api/session/{urllib.parse.quote(forked['id'], safe='')}/message"
        )
        fork_messages = (fork_messages_response or {}).get("data", []) if isinstance(fork_messages_response, dict) else []
        if fork_messages_status != 200 or not fork_messages:
            raise SystemExit("Successful fork did not expose copied transcript history")
        fork_observation["fork_history_message_count"] = len(fork_messages)

    # A synthetic inbox item by itself does not count as forkable transcript
    # history. Probe it on a separate empty session.
    synthetic_session_status, synthetic_session_response = request(
        "/api/session", "POST", {"title": "rig-session-fixture-synthetic-only"}
    )
    if synthetic_session_status != 200:
        raise SystemExit(f"Synthetic-only session create failed: HTTP {synthetic_session_status}")
    synthetic_session_id = synthetic_session_response["data"]["id"]
    synthetic_status, synthetic_response = request(
        f"/api/session/{urllib.parse.quote(synthetic_session_id, safe='')}/synthetic",
        "POST", {"text": "synthetic fixture prompt", "resume": False},
    )
    synthetic_only_fork_status, synthetic_only_fork_response = request(
        f"/api/session/{urllib.parse.quote(synthetic_session_id, safe='')}/fork", "POST", {}
    )
    fork_observation.update({
        "synthetic_inbox_status": synthetic_status,
        "synthetic_inbox_id": ((synthetic_response or {}).get("data") or {}).get("id"),
        "synthetic_only_session_id": synthetic_session_id,
        "synthetic_only_fork_status": synthetic_only_fork_status,
        "synthetic_only_fork_error": (synthetic_only_fork_response or {}).get("message"),
    })

    active_status, active_response = request("/api/session/active")
    if active_status != 200 or not isinstance(active_response, dict):
        raise SystemExit(f"Active session query failed: HTTP {active_status}")
    active = active_response.get("data", {})
    no_active_run = root_id not in active and child_id not in active

    # Record only an event that is positively observed. This bounded subscription
    # starts before a fresh session is made and never infers end from an idle state.
    event_done.wait(3)
    event_thread.join(timeout=1)
    event_observation = {
        "stream_status": event_stream["status"],
        "stream_error": event_stream["error"],
        "created_payload_observed": bool(event_observed),
        "created_events": event_observed,
        "limitations": "Only a live session.created event is observed; this fixture does not claim replay, total ordering, or end semantics.",
    }
    if event_observed and event_observed[0].get("session_id") not in (None, root_id):
        raise SystemExit("session.created event identity did not match the API-created root session")
    debug_paths = subprocess.run(
        [str(binary), "debug", "paths"], cwd=str(project), env=env,
        check=True, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    ).stdout
    reported_paths = {}
    for line in debug_paths.splitlines():
        fields = line.split(None, 1)
        if len(fields) == 2:
            reported_paths[fields[0]] = os.path.realpath(fields[1])
    home_real = os.path.realpath(home)
    validated_paths = []
    for key in ("home", "data", "cache", "config", "state", "log", "db"):
        path = reported_paths.get(key)
        if path and os.path.commonpath((home_real, path)) != home_real:
            raise SystemExit(f"OpenCode {key} path escaped isolated HOME: {path}")
        if path:
            validated_paths.append(key)

    result = {
        "binary": str(binary),
        "binary_sha256": hashlib.sha256(binary.read_bytes()).hexdigest(),
        "version_output": version_output,
        "expected_version": expected_version,
        "invocation_mode": "isolated foreground opencode serve over loopback",
        "server_command": ["opencode", "serve", "--hostname", "127.0.0.1", "--port", "<ephemeral>"],
        "api_info": api_info,
        "platform": sys.platform,
        "isolated_home": True,
        "isolated_project": True,
        "xdg_paths_isolated": True,
        "xdg_paths_validated": validated_paths,
        "runtime_tmp_path": (api_info.get("paths") or {}).get("tmp"),
        "session_create": {
            "id": root_id,
            "get_round_trip": True,
            "parent_id": root_session.get("parentID"),
            "project_id": root_session.get("projectID"),
            "location_directory": root_location,
        },
        "child_create": {
            "id": child_id,
            "distinct_from_root": child_id != root_id,
            "parent_id": child_session.get("parentID"),
            "get_round_trip": True,
        },
        "fork_probe": fork_observation,
        "continuation_probe": {
            "cli_run_exit": run_exit,
            "cli_output_tail": run_output,
            "requested_native_id": root_id,
            "message_query_status": messages_status,
            "persisted_message_count": len(messages),
            "user_message_query_status": user_messages_status,
            "persisted_user_message_count": len(user_messages),
            "unproven": "The isolated HOME has no provider credentials; no model response is expected, so continuation identity is not established by a successful turn.",
        },
        "idle_probe": {
            "active_http_status": active_status,
            "created_sessions_absent_from_active": no_active_run,
            "durable_end_proven": False,
            "interpretation": "No active entry establishes only that these sessions were not running at query time; it is not a durable end signal.",
        },
        "event_probe": event_observation,
        "unproven": [
            "model-backed completed conversation and successful assistant-turn continuation",
            "true root/child identity during actual subagent execution",
            "durable end versus idle and background-service shutdown",
            "event replay, ordering, retry/idempotency, compaction, and execution outcome payloads",
        ],
    }
    print(json.dumps(result, separators=(",", ":")))
finally:
    if server is not None and server.poll() is None:
        server.send_signal(signal.SIGINT)
        try:
            server.wait(timeout=5)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait(timeout=5)
    shutil.rmtree(root, ignore_errors=True)
PY

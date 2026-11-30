#!/usr/bin/env python3
"""Bounded V2.4.2 session/event observation with an isolated loopback model."""

import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import urllib.error
import urllib.request


EXPECTED = "2.4.2"
SHA256 = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"


def port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def main():
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_file():
        raise SystemExit("Usage: lifecycle-events.py /path/to/opencode")
    binary = Path(sys.argv[1]).resolve()
    version_output = subprocess.run(
        [str(binary), "--version"], check=True, capture_output=True, text=True
    ).stdout.strip()
    match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version_output)
    if not match or match.group(1) != EXPECTED:
        raise SystemExit(f"unsupported OpenCode version: {version_output}; expected {EXPECTED}")
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    if digest != SHA256:
        raise SystemExit(f"unsupported OpenCode binary hash: {digest}")

    root = Path(tempfile.mkdtemp(prefix="rig-opencode-lifecycle."))
    home, project = root / "home", root / "project"
    home.mkdir()
    project.mkdir()
    subprocess.run(["git", "init", "--quiet", str(project)], check=True)
    mock_port, api_port = port(), port()
    requests = []

    class Mock(BaseHTTPRequestHandler):
        def do_GET(self):
            if not self.path.endswith("/models"):
                self.send_error(404)
                return
            body = json.dumps({"object": "list", "data": [{"id": "rig-probe", "object": "model"}]}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            requests.append(payload)
            chunk = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0,
                     "model": "rig-probe", "choices": [{"index": 0, "delta": {"role": "assistant", "content": "OK"},
                                                      "finish_reason": None}]}
            done = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0,
                    "model": "rig-probe", "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
            body = ("data: " + json.dumps(chunk) + "\n\ndata: " + json.dumps(done) + "\n\ndata: [DONE]\n\n").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_):
            pass

    mock = ThreadingHTTPServer(("127.0.0.1", mock_port), Mock)
    mock_thread = threading.Thread(target=mock.serve_forever, daemon=True)
    mock_thread.start()
    (project / "opencode.jsonc").write_text(json.dumps({
        "$schema": "https://opencode.ai/config.json", "model": "local/coder",
        "providers": {"local": {"name": "Rig lifecycle mock", "env": ["RIG_LIFECYCLE_API_KEY"],
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": {"baseURL": f"http://127.0.0.1:{mock_port}/v1", "encoding": "none"},
            "models": {"coder": {"modelID": "rig-probe", "name": "Rig lifecycle mock",
                "capabilities": {"tools": True, "input": ["text"], "output": ["text"]},
                "limit": {"context": 32768, "output": 8192}}}}},
        "permissions": [{"action": "read", "resource": "*", "effect": "allow"},
                        {"action": "edit", "resource": "*", "effect": "deny"},
                        {"action": "shell", "resource": "*", "effect": "deny"}]
    }), encoding="utf-8")
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": str(home),
           "TMPDIR": str(root), "XDG_CONFIG_HOME": str(home / "config"),
           "XDG_DATA_HOME": str(home / "data"), "XDG_CACHE_HOME": str(home / "cache"),
           "XDG_STATE_HOME": str(home / "state"), "OPENCODE_PASSWORD": "rig-lifecycle-local-only",
           "OPENCODE_SERVER_USERNAME": "opencode", "OPENCODE_DISABLE_MODELS_FETCH": "1",
           "OPENCODE_AUTOUPDATE": "0", "RIG_LIFECYCLE_API_KEY": "rig-fixture-only"}
    server = None
    stream = None
    try:
        server = subprocess.Popen(
            [str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(api_port)],
            cwd=project, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        base = f"http://127.0.0.1:{api_port}"
        auth = "Basic " + base64.b64encode(b"opencode:rig-lifecycle-local-only").decode()

        def api(path, method="GET", payload=None, timeout=15):
            data = None if payload is None else json.dumps(payload).encode()
            req = urllib.request.Request(base + path, data=data, method=method,
                                         headers={"Authorization": auth, "Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(req, timeout=timeout) as response:
                    body = response.read()
                    return response.status, json.loads(body) if body else None
            except urllib.error.HTTPError as error:
                return error.code, json.loads(error.read())

        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            if server.poll() is not None:
                raise RuntimeError(f"OpenCode server exited: {server.returncode}")
            try:
                status, info = api("/api/info", timeout=1)
                if status == 200 and info.get("version") == EXPECTED:
                    break
            except (OSError, urllib.error.URLError, TimeoutError):
                pass
            time.sleep(0.2)
        else:
            raise RuntimeError("isolated OpenCode API did not become ready")

        stream_request = urllib.request.Request(
            base + "/api/event", headers={"Authorization": auth, "Accept": "text/event-stream"})
        stream = urllib.request.urlopen(stream_request, timeout=20)
        events = []
        stop = threading.Event()

        def collect():
            try:
                for raw in stream:
                    if stop.is_set():
                        break
                    line = raw.decode("utf-8", "replace").strip()
                    if not line.startswith("data:"):
                        continue
                    try:
                        envelope = json.loads(line[5:].strip())
                    except ValueError:
                        continue
                    event = envelope.get("payload", envelope)
                    if isinstance(event, dict) and isinstance(event.get("type"), str):
                        props = event.get("properties") or event.get("data") or {}
                        events.append({"type": event["type"], "id": envelope.get("id"),
                                       "created": envelope.get("created"),
                                       "durable": envelope.get("durable"),
                                       "session_id": props.get("sessionID") or (props.get("info") or {}).get("id")})
            except (OSError, TimeoutError, AttributeError):
                # Closing the response from the owning thread can invalidate
                # http.client's buffered chunk reader between read calls.
                pass

        collector = threading.Thread(target=collect, daemon=True)
        collector.start()
        status, created = api("/api/session", "POST", {"title": "rig-lifecycle-root"})
        if status != 200:
            raise RuntimeError(f"root creation failed: {status}")
        root_id = created["data"]["id"]
        status, child = api("/api/session", "POST", {"title": "rig-lifecycle-api-child", "parentID": root_id})
        if status != 200 or child["data"].get("parentID") != root_id:
            raise RuntimeError("API child identity failed")
        child_id = child["data"]["id"]

        marker = "RIG_LIFECYCLE_CONTINUATION_CONTROL"
        run = subprocess.run(
            [str(binary), "--standalone", "run", "--auto", "--session", root_id,
             "--model", "local/coder", "--format", "json", marker + " Reply OK."],
            cwd=project, env=env, text=True, capture_output=True, timeout=40)
        status, messages_body = api(f"/api/session/{root_id}/message")
        if status != 200:
            raise RuntimeError(f"message query failed: {status}")
        messages = messages_body["data"]
        persisted = json.dumps(messages)
        status, fork = api(f"/api/session/{root_id}/fork", "POST", {})
        fork_data = fork.get("data") if isinstance(fork, dict) else None
        status_active, active_body = api("/api/session/active")
        time.sleep(1)
        stop.set()
        stream.close()
        collector.join(timeout=2)
        paths = subprocess.run([str(binary), "debug", "paths"], cwd=project, env=env,
                               check=True, capture_output=True, text=True).stdout
        canonical_home = os.path.realpath(home)
        for line in paths.splitlines():
            fields = line.split(None, 1)
            if len(fields) == 2 and fields[0] in {"home", "data", "cache", "config", "state", "log", "db"}:
                if os.path.commonpath((canonical_home, os.path.realpath(fields[1]))) != canonical_home:
                    raise RuntimeError(f"OpenCode path escaped isolated HOME: {fields[0]}")
        print(json.dumps({"version": EXPECTED, "binary_sha256": digest,
                          "mode": "isolated foreground API and standalone CLI with loopback mock",
                          "root": {"id": root_id, "parentID": created["data"].get("parentID")},
                          "child": {"id": child_id, "parentID": child["data"].get("parentID")},
                          "continuation": {"exit": run.returncode, "mock_request_count": len(requests),
                                           "mock_received_control": any(marker in json.dumps(item) for item in requests),
                                           "persisted_control": marker in persisted,
                                           "message_count": len(messages), "output_tail": (run.stdout + run.stderr)[-500:]},
                          "fork": {"http_status": status, "id": (fork_data or {}).get("id"),
                                   "source_sessionID": ((fork_data or {}).get("fork") or {}).get("sessionID")},
                          "events": events, "active_http_status": status_active,
                          "root_active_at_query": root_id in (active_body or {}).get("data", {}),
                          "end_proven": False, "retry_proven": False,
                          "compaction_proven": False, "actual_subagent_proven": False},
                         separators=(",", ":")))
    finally:
        if stream is not None:
            stream.close()
        if server is not None and server.poll() is None:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=5)
        mock.shutdown()
        mock.server_close()
        shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    main()

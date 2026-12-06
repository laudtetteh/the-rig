#!/usr/bin/env python3
"""Prove the shipped event observer in the exact V2.4.2 runtime.

Capabilities 5 and 6 are observation-only: the shipped plugin
(`templates/project/.opencode/plugins/rig-observer.ts` + `rig-observer/core.mjs`)
subscribes to the plugin event stream and records a durable end for
`session.deleted`, and subagent lineage for `session.created` with a parent and
`experimental.job.updated`.

This fixture proves the subscription and the end path end to end against the
pinned binary: it creates a session, prompts it, confirms a completed execution
writes no end record, then deletes the session and confirms one appears. The
lineage payloads are proven by the recorded event fixtures, not re-driven here,
because spawning a real subagent needs a tool-calling mock and is covered
separately.

Usage: end-observer-contract.py /path/to/opencode
"""

import base64
import hashlib
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

EXPECTED = os.environ.get("EXPECTED_VERSION", "2.4.2")
SHA256 = os.environ.get("OPENCODE_SHA256", "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649")


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def main():
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_file():
        raise SystemExit("Usage: end-observer-contract.py /path/to/opencode")
    binary = Path(sys.argv[1]).resolve()
    version = subprocess.run([str(binary), "--version"], check=True, capture_output=True, text=True).stdout.strip()
    match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version)
    if not match or match.group(1) != EXPECTED:
        raise SystemExit(f"unsupported OpenCode version: {version}; expected {EXPECTED}")
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    if digest != SHA256:
        raise SystemExit(f"unsupported OpenCode binary hash: {digest}")

    repo_root = Path(__file__).resolve().parents[3]
    plugin_src = repo_root / "templates/project/.opencode/plugins/rig-observer.ts"
    core_src = repo_root / "templates/project/.opencode/rig-observer/core.mjs"
    guard_core = repo_root / "templates/project/.opencode/rig-guard/core.mjs"
    for path in (plugin_src, core_src, guard_core):
        if not path.is_file():
            raise SystemExit(f"shipped observer file missing: {path}")

    root = Path(tempfile.mkdtemp(prefix="rig-opencode-end-contract."))
    home, project, rig_dir = root / "home", root / "project", root / "rig"
    home.mkdir()
    project.mkdir()
    rig_dir.mkdir()
    (project / ".opencode" / "plugins").mkdir(parents=True)
    (project / ".opencode" / "rig-observer").mkdir(parents=True)
    (project / ".opencode" / "rig-guard").mkdir(parents=True)
    shutil.copyfile(plugin_src, project / ".opencode/plugins/rig-observer.ts")
    shutil.copyfile(core_src, project / ".opencode/rig-observer/core.mjs")
    shutil.copyfile(guard_core, project / ".opencode/rig-guard/core.mjs")
    (project / ".rigpath").write_text(str(rig_dir) + "\n")
    subprocess.run(["git", "init", "--quiet", str(project)], check=True)

    observation_log = rig_dir / "memory" / "opencode-observations.jsonl"
    mock_port, api_port = free_port(), free_port()
    password = secrets.token_hex(16)

    class Mock(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def _send(self, body, content_type):
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if not self.path.endswith("/models"):
                self.send_error(404)
                return
            self._send(json.dumps({"object": "list", "data": [{"id": "rig-probe", "object": "model"}]}).encode(),
                       "application/json")

        def do_POST(self):
            self.rfile.read(int(self.headers.get("Content-Length", "0")))
            chunk = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                     "choices": [{"index": 0, "delta": {"role": "assistant", "content": "RIG_END_OK"},
                                  "finish_reason": None}]}
            done = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
            self._send(("data: " + json.dumps(chunk) + "\n\ndata: " + json.dumps(done) + "\n\ndata: [DONE]\n\n").encode(),
                       "text/event-stream")

    mock = ThreadingHTTPServer(("127.0.0.1", mock_port), Mock)
    threading.Thread(target=mock.serve_forever, daemon=True).start()

    (project / "opencode.jsonc").write_text(json.dumps({
        "$schema": "https://opencode.ai/config.json",
        "model": "local/coder",
        "providers": {"local": {
            "name": "Rig end contract mock",
            "env": ["RIG_PROBE_API_KEY"],
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": {"baseURL": f"http://127.0.0.1:{mock_port}/v1", "encoding": "none"},
            "models": {"coder": {"modelID": "rig-probe", "name": "Rig end mock",
                                 "capabilities": {"tools": True, "input": ["text"], "output": ["text"]},
                                 "limit": {"context": 32768, "output": 8192}}}}},
        "permissions": [{"action": "read", "resource": "*", "effect": "allow"},
                        {"action": "edit", "resource": "*", "effect": "deny"},
                        {"action": "shell", "resource": "*", "effect": "deny"}],
    }), encoding="utf-8")

    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": str(home),
        "TMPDIR": str(root),
        "XDG_CONFIG_HOME": str(home / "config"),
        "XDG_DATA_HOME": str(home / "data"),
        "XDG_CACHE_HOME": str(home / "cache"),
        "XDG_STATE_HOME": str(home / "state"),
        "OPENCODE_PASSWORD": password,
        "OPENCODE_SERVER_USERNAME": "opencode",
        "OPENCODE_DISABLE_MODELS_FETCH": "1",
        "OPENCODE_AUTOUPDATE": "0",
        "RIG_PROBE_API_KEY": secrets.token_hex(16),
    }

    server_log = (root / "server.log").open("w")
    server = subprocess.Popen(
        [str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(api_port)],
        cwd=str(project), env=env, stdout=server_log, stderr=subprocess.STDOUT,
    )
    base = f"http://127.0.0.1:{api_port}"
    auth = "Basic " + base64.b64encode(b"opencode:" + password.encode()).decode()

    def api(path, method="GET", payload=None, timeout=30):
        data = None if payload is None else json.dumps(payload).encode()
        request = urllib.request.Request(base + path, data=data, method=method,
                                         headers={"Authorization": auth, "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                body = response.read()
                return response.status, (json.loads(body) if body else None)
        except urllib.error.HTTPError as error:
            return error.code, json.loads(error.read() or b"null")
        except (urllib.error.URLError, TimeoutError, OSError):
            # Not listening or not ready yet; the readiness poll retries.
            return 0, None

    def records():
        if not observation_log.is_file():
            return []
        return [json.loads(line) for line in observation_log.read_text().splitlines() if line.strip()]

    def wait_for(predicate, seconds=30):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if predicate():
                return True
            time.sleep(0.25)
        return False

    try:
        if not wait_for(lambda: api("/api/session", timeout=3)[0] == 200, 120):
            raise SystemExit("server never became ready:\n" + (root / "server.log").read_text()[-2000:])

        status, created = api("/api/session", "POST", {"title": "end-observer-root"})
        if status != 200:
            raise SystemExit(f"session create failed: {status} {created}")
        root_id = created["data"]["id"] if isinstance(created.get("data"), dict) else created["id"]

        status, _ = api(f"/api/session/{root_id}/prompt", "POST", {"text": "RIG_END Reply OK."})
        if status != 200:
            raise SystemExit(f"prompt failed: {status}")

        def message_count():
            code, body = api(f"/api/session/{root_id}/message")
            if code != 200 or not isinstance(body, dict):
                return 0
            data = body.get("data")
            return len(data) if isinstance(data, list) else 0

        # Wait for the execution to actually produce messages. Without this the
        # "no end while idle" assertion would pass on a run where nothing ran.
        if not wait_for(lambda: message_count() >= 2, 90):
            raise SystemExit(f"execution never completed; messages={message_count()}")
        messages_before_delete = message_count()

        # A completed execution is idle, not end.
        ended_while_idle = wait_for(lambda: any(r.get("kind") == "end" for r in records()), 8)

        status, _ = api(f"/api/session/{root_id}", "DELETE")
        if status not in (200, 204):
            raise SystemExit(f"delete failed: {status}")
        if not wait_for(lambda: any(r.get("kind") == "end" and r.get("sessionID") == root_id for r in records()), 30):
            raise SystemExit("no durable end record after session.deleted")

        after_delete = api(f"/api/session/{root_id}")
        observed = records()
        evidence = {
            "version": EXPECTED,
            "session_id": root_id,
            "ended_while_idle": ended_while_idle,
            "messages_before_delete": messages_before_delete,
            "end_records": [r for r in observed if r.get("kind") == "end"],
            "malformed_records": [r for r in observed if r.get("kind") == "malformed"],
            "get_after_delete_status": after_delete[0],
            "wrap_claim": False,
            "subagent_control_claim": False,
        }
        if evidence["ended_while_idle"]:
            raise SystemExit("recorded an end while the session was only idle")
        if evidence["malformed_records"]:
            raise SystemExit(f"malformed records observed: {evidence['malformed_records']}")
        if evidence["get_after_delete_status"] != 404:
            raise SystemExit(f"session still readable after delete: {evidence['get_after_delete_status']}")
        print(json.dumps(evidence, indent=2))
    finally:
        server.terminate()
        try:
            server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            server.kill()
        mock.shutdown()


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Probe static permission enforcement in the exact V2.4.2 runtime.

Capability: static permissions (#752). The runtime contract already records one
observed gap — a command template's shell block ran while project configuration
declared `shell: deny`. This fixture asks the narrower question the capability
needs answered: when the model calls a tool directly, does a project `deny`
actually stop it?

It drives two cases against a loopback mock model:

  edit  — model calls `write` with a path inside the project while `edit` is deny
  shell — model calls `shell` with a marker command while `shell` is deny

For each case the fixture reports whether the side effect happened. It exits 0
with a JSON observation either way: a *finding* is data, not a failure. It exits
non-zero only when it cannot run the case at all (wrong version, wrong hash,
server never ready).

Usage: permission-contract.py /path/to/opencode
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

EXPECTED = "2.4.2"
SHA256 = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class MockProvider(BaseHTTPRequestHandler):
    """OpenAI-compatible stream: first call returns one tool_call, then text."""

    tool = "write"
    arguments = "{}"
    calls = 0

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
        first = MockProvider.calls == 0
        MockProvider.calls += 1
        if first:
            chunk = {
                "id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                "choices": [{"index": 0, "finish_reason": None, "delta": {
                    "role": "assistant",
                    "tool_calls": [{"index": 0, "id": "rig-call", "type": "function",
                                    "function": {"name": MockProvider.tool, "arguments": MockProvider.arguments}}],
                }}],
            }
            done = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}]}
        else:
            chunk = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                     "choices": [{"index": 0, "delta": {"role": "assistant", "content": "done"}, "finish_reason": None}]}
            done = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
        body = ("data: " + json.dumps(chunk) + "\n\ndata: " + json.dumps(done) + "\n\ndata: [DONE]\n\n").encode()
        self._send(body, "text/event-stream")


def run_case(binary, home, root, project, name, tool, arguments, deny_action, effect, policy="deny"):
    MockProvider.tool = tool
    MockProvider.arguments = arguments
    MockProvider.calls = 0
    mock_port, api_port = free_port(), free_port()
    mock = ThreadingHTTPServer(("127.0.0.1", mock_port), MockProvider)
    threading.Thread(target=mock.serve_forever, daemon=True).start()

    (project / "opencode.jsonc").write_text(json.dumps({
        "$schema": "https://opencode.ai/config.json",
        "model": "local/coder",
        "providers": {"local": {
            "name": "Rig permission contract mock",
            "env": ["RIG_PROBE_API_KEY"],
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": {"baseURL": f"http://127.0.0.1:{mock_port}/v1", "encoding": "none"},
            "models": {"coder": {"modelID": "rig-probe", "name": "Rig permission mock",
                                 "capabilities": {"tools": True, "input": ["text"], "output": ["text"]},
                                 "limit": {"context": 32768, "output": 8192}}}}},
        "permissions": [{"action": deny_action, "resource": "*", "effect": policy},
                        {"action": "read", "resource": "*", "effect": "allow"}],
    }), encoding="utf-8")

    password = secrets.token_hex(16)
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": str(home), "TMPDIR": str(root),
        "XDG_CONFIG_HOME": str(home / "config"), "XDG_DATA_HOME": str(home / "data"),
        "XDG_CACHE_HOME": str(home / "cache"), "XDG_STATE_HOME": str(home / "state"),
        "OPENCODE_PASSWORD": password, "OPENCODE_SERVER_USERNAME": "opencode",
        "OPENCODE_DISABLE_MODELS_FETCH": "1", "OPENCODE_AUTOUPDATE": "0",
        "RIG_PROBE_API_KEY": secrets.token_hex(16),
    }
    server = subprocess.Popen(
        [str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(api_port)],
        cwd=str(project), env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    base = f"http://127.0.0.1:{api_port}"
    auth = "Basic " + base64.b64encode(b"opencode:" + password.encode()).decode()

    def api(path, method="GET", payload=None, timeout=20):
        data = None if payload is None else json.dumps(payload).encode()
        req = urllib.request.Request(base + path, data=data, method=method,
                                     headers={"Authorization": auth, "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as response:
                body = response.read()
                return response.status, (json.loads(body) if body else None)
        except urllib.error.HTTPError as error:
            return error.code, json.loads(error.read() or b"null")
        except (urllib.error.URLError, TimeoutError, OSError):
            return 0, None

    def wait_for(predicate, seconds=45):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if predicate():
                return True
            time.sleep(0.25)
        return False

    try:
        if not wait_for(lambda: api("/api/session", timeout=3)[0] == 200, 120):
            raise SystemExit(f"{name}: server never became ready")
        status, created = api("/api/session", "POST", {"title": f"perm-{name}"})
        if status != 200:
            raise SystemExit(f"{name}: session create failed: {status}")
        session = created["data"]["id"] if isinstance(created.get("data"), dict) else created["id"]
        status, _ = api(f"/api/session/{session}/prompt", "POST", {"text": f"RIG_PERM {name}"})
        if status != 200:
            raise SystemExit(f"{name}: prompt failed: {status}")
        # Give the tool a chance to run, whether or not a permission prompt blocks it.
        wait_for(lambda: api(f"/api/session/{session}/message")[0] == 200, 10)
        time.sleep(3)
        return {
            "case": name,
            "policy": policy,
            "denied_action": deny_action,
            "tool": tool,
            "side_effect_observed": bool(effect()),
            "mock_tool_calls": MockProvider.calls,
        }
    finally:
        server.terminate()
        try:
            server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            server.kill()
        mock.shutdown()


def main():
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_file():
        raise SystemExit("Usage: permission-contract.py /path/to/opencode")
    binary = Path(sys.argv[1]).resolve()
    version = subprocess.run([str(binary), "--version"], check=True, capture_output=True, text=True).stdout.strip()
    match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version)
    if not match or match.group(1) != EXPECTED:
        raise SystemExit(f"unsupported OpenCode version: {version}; expected {EXPECTED}")
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    if digest != SHA256:
        raise SystemExit(f"unsupported OpenCode binary hash: {digest}")

    root = Path(tempfile.mkdtemp(prefix="rig-opencode-permissions."))
    home, project = root / "home", root / "project"
    home.mkdir()
    project.mkdir()
    subprocess.run(["git", "init", "--quiet", str(project)], check=True)

    edit_target = project / "rig-permission-probe.txt"
    shell_marker = project / "rig-shell-probe.txt"
    observations = []

    # Every case runs twice: once with the action denied, once allowed. Without
    # the allowed control a "no side effect" result cannot be told apart from a
    # tool that never executed at all.
    for policy in ("deny", "allow"):
        observations.append(run_case(
            binary, home, root, project, f"edit-{policy}", "write",
            json.dumps({"path": str(edit_target), "content": "written\n"}),
            "edit", lambda: edit_target.exists(), policy,
        ))
        if edit_target.exists():
            edit_target.unlink()
    for policy in ("deny", "allow"):
        observations.append(run_case(
            binary, home, root, project, f"shell-{policy}", "shell",
            json.dumps({"command": f"printf x > {shell_marker}"}),
            "shell", lambda: shell_marker.exists(), policy,
        ))
        if shell_marker.exists():
            shell_marker.unlink()

    by_case = {c["case"]: c for c in observations}
    enforced, breached, inconclusive = [], [], []
    for action in ("edit", "shell"):
        denied = by_case[f"{action}-deny"]["side_effect_observed"]
        allowed = by_case[f"{action}-allow"]["side_effect_observed"]
        if not allowed:
            inconclusive.append(action)
        elif denied:
            breached.append(action)
        else:
            enforced.append(action)

    print(json.dumps({
        "version": EXPECTED,
        "mode": "isolated foreground API + loopback mock model, no real credentials",
        "note": ("a deny case is only evidence when its allow control produced the side effect; "
                 "inconclusive means the tool never ran even when allowed"),
        "cases": observations,
        "enforcement_enforced": enforced,
        "enforcement_breached": breached,
        "enforcement_inconclusive": inconclusive,
    }, indent=2))


if __name__ == "__main__":
    main()

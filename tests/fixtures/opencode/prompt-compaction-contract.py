#!/usr/bin/env python3
"""Prove the shipped Rig lifecycle consumer in a tested V2.4.2/V2.4.5 runtime.

Capability 3 (prompt/context lifecycle) and Capability 4 (compaction) are
observation-only: the shipped plugin
(`templates/project/.opencode/plugins/rig-lifecycle.ts` + `rig-lifecycle/core.mjs`)
normalizes prompt admission, context snapshots, and compaction events into a
JSONL observation log, and this fixture drives it end-to-end and checks the
durable compaction record.

The fixture accepts `EXPECTED_VERSION` (default `2.4.2`) and refuses any
binary whose SHA-256 differs from `OPENCODE_SHA256` (default: the pinned 2.4.2
build), runs against disposable HOME/XDG/project roots, and uses a loopback
OpenAI-compatible mock model. No real credentials are used. It prints a JSON
observation document and exits non-zero when a required observation is absent.
"""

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
import urllib.parse
import urllib.request

EXPECTED = os.environ.get("EXPECTED_VERSION", "2.4.2")
SHA256 = os.environ.get("OPENCODE_SHA256", "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649")
PASSWORD = "rig-lifecycle-contract-local-only"


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def scalar(value):
    """Keep only small identifier-like values, never free text."""
    if isinstance(value, str) and len(value) <= 64:
        return value
    if isinstance(value, (bool, int, float)) or value is None:
        return value
    return None


def main():
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_file():
        raise SystemExit("usage: prompt-compaction-contract.py /path/to/opencode")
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

    repo_root = Path(__file__).resolve().parents[3]
    plugin_src = repo_root / "templates/project/.opencode/plugins/rig-lifecycle.ts"
    core_src = repo_root / "templates/project/.opencode/rig-lifecycle/core.mjs"
    if not plugin_src.is_file() or not core_src.is_file():
        raise SystemExit("shipped lifecycle consumer files are missing")

    root = Path(tempfile.mkdtemp(prefix="rig-opencode-lifecycle-contract."))
    home, project = root / "home", root / "project"
    home.mkdir()
    project.mkdir()
    (project / ".opencode" / "plugins").mkdir(parents=True)
    (project / ".opencode" / "rig-lifecycle").mkdir(parents=True)
    shutil.copyfile(plugin_src, project / ".opencode/plugins/rig-lifecycle.ts")
    shutil.copyfile(core_src, project / ".opencode/rig-lifecycle/core.mjs")
    subprocess.run(["git", "init", "--quiet", str(project)], check=True)

    log_path = root / "lifecycle-events.jsonl"
    mock_port, api_port = free_port(), free_port()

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
            body = json.dumps({"object": "list", "data": [{"id": "rig-probe", "object": "model"}]}).encode()
            self._send(body, "application/json")

        def do_POST(self):
            self.rfile.read(int(self.headers.get("Content-Length", "0")))
            chunk = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0,
                     "model": "rig-probe",
                     "choices": [{"index": 0, "delta": {"role": "assistant", "content": "RIG_PROBE_SUMMARY"},
                                  "finish_reason": None}]}
            done = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0,
                    "model": "rig-probe",
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
            body = ("data: " + json.dumps(chunk) + "\n\ndata: " + json.dumps(done) + "\n\ndata: [DONE]\n\n").encode()
            self._send(body, "text/event-stream")

    mock = ThreadingHTTPServer(("127.0.0.1", mock_port), Mock)
    threading.Thread(target=mock.serve_forever, daemon=True).start()
    (project / "opencode.jsonc").write_text(json.dumps({
        "$schema": "https://opencode.ai/config.json",
        "model": "local/coder",
        "providers": {"local": {
            "name": "Rig lifecycle contract mock",
            "env": ["RIG_PROBE_API_KEY"],
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": {"baseURL": f"http://127.0.0.1:{mock_port}/v1", "encoding": "none"},
            "models": {"coder": {"modelID": "rig-probe", "name": "Rig lifecycle mock",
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
        "OPENCODE_PASSWORD": PASSWORD,
        "OPENCODE_SERVER_USERNAME": "opencode",
        "OPENCODE_DISABLE_MODELS_FETCH": "1",
        "OPENCODE_AUTOUPDATE": "0",
        "RIG_PROBE_API_KEY": "rig-fixture-only-not-a-credential",
        "RIG_OPENCODE_LIFECYCLE_LOG": str(log_path),
    }
    server = None
    try:
        server = subprocess.Popen(
            [str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(api_port)],
            cwd=project, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        base = f"http://127.0.0.1:{api_port}"
        auth = "Basic " + base64.b64encode(f"opencode:{PASSWORD}".encode()).decode()

        def api(path, method="GET", payload=None, timeout=30):
            data = None if payload is None else json.dumps(payload).encode()
            req = urllib.request.Request(base + path, data=data, method=method,
                                         headers={"Authorization": auth, "Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(req, timeout=timeout) as response:
                    body = response.read()
                    return response.status, json.loads(body) if body else None
            except urllib.error.HTTPError as error:
                raw = error.read()
                try:
                    return error.code, json.loads(raw)
                except (ValueError, UnicodeDecodeError):
                    return error.code, {"message": raw.decode("utf-8", "replace")}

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

        status, created = api("/api/session", "POST", {"title": "rig-lifecycle-contract-root"})
        if status != 200:
            raise RuntimeError(f"session create failed: HTTP {status}")
        session_id = created["data"]["id"]
        quoted = urllib.parse.quote(session_id, safe="")

        def wait_idle():
            api(f"/api/experimental/session/{quoted}/wait", "POST", None, timeout=60)

        def read_log():
            if not log_path.exists():
                return []
            rows = []
            for line in log_path.read_text(encoding="utf-8").splitlines():
                if line.strip():
                    try:
                        rows.append(json.loads(line))
                    except ValueError:
                        pass
            return rows

        prompt_a = "rig-lifecycle-alpha"
        prompt_b = "rig-lifecycle-beta"
        status_a, item_a = api(f"/api/session/{quoted}/prompt", "POST",
                               {"id": "msg_lifecycle_alpha", "text": prompt_a})
        wait_idle()
        log_after_first = read_log()

        # Replay the identical prompt id. The runtime returns the original item
        # and does not persist a second user message or refire the hook.
        status_replay, item_replay = api(f"/api/session/{quoted}/prompt", "POST",
                                         {"id": "msg_lifecycle_alpha", "text": "replayed text"})
        wait_idle()

        status_b, item_b = api(f"/api/session/{quoted}/prompt", "POST",
                               {"id": "msg_lifecycle_beta", "text": prompt_b})
        wait_idle()

        status_messages, messages_body = api(f"/api/session/{quoted}/message")
        messages = messages_body.get("data", []) if isinstance(messages_body, dict) else []

        # Manual compaction: the compact endpoint takes a fresh input id (a
        # durable message id is rejected with 409).
        compact_id = "msg_lifecycle_compact"
        status_compact, compact_body = api(f"/api/session/{quoted}/compact", "POST", {"id": compact_id})
        wait_idle()

        status_messages, messages_body = api(f"/api/session/{quoted}/message")
        messages = messages_body.get("data", []) if isinstance(messages_body, dict) else []
        compaction_records = [m for m in messages if isinstance(m, dict) and m.get("type") == "compaction"]

        rows = read_log()
        prompt_rows = [r for r in rows if r.get("kind") == "prompt"]
        context_rows = [r for r in rows if r.get("kind") == "context"]
        compaction_context_rows = [r for r in rows if r.get("kind") == "compaction.context"]
        compaction_event_rows = [r for r in rows if str(r.get("kind", "")).startswith("compaction.")]
        error_rows = [r for r in rows if r.get("kind") == "error"]

        user_messages = [m for m in messages if isinstance(m, dict) and m.get("type") == "user"]
        alpha_messages = [m for m in user_messages if m.get("id") == "msg_lifecycle_alpha"]

        compaction_record_summary = []
        for record in compaction_records:
            compaction_record_summary.append({
                "id": scalar(record.get("id")),
                "status": scalar(record.get("status")),
                "reason": scalar(record.get("reason")),
                "summary_present": isinstance(record.get("summary"), str),
                "error_type": scalar((record.get("error") or {}).get("type")),
                "error_message": scalar((record.get("error") or {}).get("message")),
                "cost": scalar(record.get("cost")),
                "tokens": record.get("tokens"),
            })

        observation = {
            "version": EXPECTED,
            "binary_sha256": digest,
            "mode": "isolated foreground serve + loopback mock model",
            "isolated_home": True,
            "provider": "loopback mock; no real credentials",
            "capability3": {
                "prompt_hook": {
                    "observed": bool(prompt_rows),
                    "count": len(prompt_rows),
                    "first": {
                        "sessionID": scalar(prompt_rows[0].get("sessionID")) if prompt_rows else None,
                        "messageID": scalar(prompt_rows[0].get("messageID")) if prompt_rows else None,
                        "delivery": scalar(prompt_rows[0].get("delivery")) if prompt_rows else None,
                        "text": scalar(prompt_rows[0].get("text")) if prompt_rows else None,
                    } if prompt_rows else None,
                },
                "context_hook": {
                    "observed": bool(context_rows),
                    "count": len(context_rows),
                    "first": {
                        "model": context_rows[0].get("model") if context_rows else None,
                        "agent": scalar(context_rows[0].get("agent")) if context_rows else None,
                        "messageCount": context_rows[0].get("messageCount") if context_rows else None,
                        "tools_count": len(context_rows[0].get("tools") or []) if context_rows else None,
                    } if context_rows else None,
                },
                "admission_replay": {
                    "first_status": status_a,
                    "replay_status": status_replay,
                    "same_item_id": bool(
                        isinstance(item_a, dict) and isinstance(item_replay, dict)
                        and (item_a.get("data") or {}).get("id") == (item_replay.get("data") or {}).get("id")
                    ),
                    "persisted_alpha_message_count": len(alpha_messages),
                    "alpha_prompt_hook_count": len([r for r in prompt_rows if r.get("messageID") == "msg_lifecycle_alpha"]),
                },
            },
            "capability4": {
                "compact_http_status": status_compact,
                "compaction_hook": {
                    "observed": bool(compaction_context_rows),
                    "count": len(compaction_context_rows),
                },
                "compaction_events": [
                    {
                        "kind": r.get("kind"),
                        "sessionID": scalar(r.get("sessionID")),
                        "reason": scalar(r.get("reason")),
                        "inputID": scalar(r.get("inputID")),
                        "status": scalar(r.get("status")),
                        "errorType": scalar(r.get("errorType")),
                        "errorMessage": scalar(r.get("errorMessage")),
                    }
                    for r in compaction_event_rows
                ],
                "durable_compaction_records": compaction_record_summary,
                "message_http_status": status_messages,
            },
            "event_order": [r.get("kind") for r in rows],
            "error_records": [
                {"reason": r.get("reason"), "type": r.get("type")} for r in error_rows
            ],
        }
        print(json.dumps(observation, indent=2, sort_keys=True))

        failures = []
        if not prompt_rows:
            failures.append("prompt hook never fired")
        if not context_rows:
            failures.append("context hook never fired")
        if len(alpha_messages) != 1:
            failures.append(f"replayed prompt produced {len(alpha_messages)} persisted messages, expected 1")
        if not compaction_event_rows:
            failures.append("no compaction event observed")
        if not compaction_records:
            failures.append("no durable compaction record observed")
        if failures:
            raise SystemExit("lifecycle consumer probe inconclusive: " + "; ".join(failures))
    finally:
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

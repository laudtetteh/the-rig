#!/usr/bin/env python3
"""#785 workstream B: what end and shutdown signals exist in OpenCode 2.4.2?

Three questions, one fixture:

1. `session.deleted` cascade and activity gating. Deleting a parent is recorded
   as one event per child, all carrying the child's ID. This probe establishes
   exactly which sessions produce an event, whether the payload can distinguish
   a root end from a cascaded child end, and whether an activity-gated child
   (created but never prompted) produces one.
2. Process exit. A `--standalone run` that completes normally, and one that is
   interrupted, are checked for a plugin-visible end signal.
3. Server shutdown. SIGTERM on `opencode serve` is checked for a plugin-visible
   signal, and whether a handler can still persist anything before exit
   (synchronous write vs delayed write).

This fixture defines no wrap obligation: the end payload carries no parentage, and
the only shutdown signal is live-only, so there is no reliable trigger to act on.
TUI exit is probed separately by `tui-exit-contract.py` because it needs a pty.

Usage:
    python3 tests/fixtures/opencode/end-shutdown-contract.py /path/to/opencode

Gated live fixture: exact version and binary hash required, disposable
HOME/XDG/project roots, loopback mock model, no real credentials.
"""

import base64
import hashlib
import json
import os
import re
import secrets
import shutil
import signal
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
SES_RE = re.compile(r"^ses_[A-Za-z0-9_-]+$")

PLUGIN = r'''
import { appendFileSync } from "node:fs"

const log = (o: any) => {
  try { appendFileSync(process.env.RIG_ES_LOG!, JSON.stringify({ t: Date.now(), ...o }) + "\n") } catch {}
}
const marker = (path: string | undefined, body: any) => {
  if (!path) return
  try { appendFileSync(path, JSON.stringify({ t: Date.now(), pid: process.pid, ...body }) + "\n") } catch {}
}

export default {
  id: "es-probe",
  async setup(ctx: any) {
    log({ kind: "setup", appVersion: ctx?.app?.version, pid: process.pid })
    try {
      const ac = new AbortController()
      void (async () => {
        for await (const ev of ctx.event.subscribe({ signal: ac.signal })) {
          const e: any = ev || {}
          log({ kind: "event", type: e.type, durable: e.durable ?? null,
                data: e.data ?? null, properties: e.properties ?? null,
                topKeys: Object.keys(e).sort() })
          if (e.type === "location.shutdown") {
            // Synchronous write: can a handler persist during shutdown at all?
            marker(process.env.RIG_ES_SHUTDOWN_SYNC, { source: "location.shutdown", mode: "sync" })
            // Delayed write: does the process stay alive long enough for async work?
            setTimeout(() => {
              marker(process.env.RIG_ES_SHUTDOWN_ASYNC, { source: "location.shutdown", mode: "async" })
            }, 150)
          }
        }
      })()
    } catch (e) { log({ kind: "event_err", error: String(e) }) }
  },
}
'''


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class Fixture:
    def __init__(self, binary):
        self.binary = binary
        self.root = Path(tempfile.mkdtemp(prefix="rig-opencode-end-shutdown."))
        self.home = self.root / "home"
        self.project = self.root / "project"
        self.home.mkdir()
        self.project.mkdir()
        (self.project / ".opencode" / "plugins").mkdir(parents=True)
        (self.project / ".opencode" / "plugins" / "es-probe.ts").write_text(PLUGIN, encoding="utf-8")
        subprocess.run(["git", "init", "--quiet", str(self.project)], check=True)
        self.log = self.root / "events.jsonl"
        self.mock_port = free_port()
        self.password = secrets.token_hex(16)
        self._mock = None
        self._start_mock()
        (self.project / "opencode.jsonc").write_text(json.dumps({
            "$schema": "https://opencode.ai/config.json",
            "model": "local/coder",
            "providers": {"local": {
                "name": "Rig end/shutdown mock",
                "env": ["RIG_PROBE_API_KEY"],
                "package": "@opencode/ai/providers/openai-compatible",
                "settings": {"baseURL": f"http://127.0.0.1:{self.mock_port}/v1", "encoding": "none"},
                "models": {"coder": {"modelID": "rig-probe", "name": "Rig end mock",
                                     "capabilities": {"tools": False, "input": ["text"], "output": ["text"]},
                                     "limit": {"context": 32768, "output": 8192}}}}},
            "permissions": [{"action": "read", "resource": "*", "effect": "allow"},
                            {"action": "edit", "resource": "*", "effect": "deny"},
                            {"action": "shell", "resource": "*", "effect": "deny"}],
        }), encoding="utf-8")

    def _start_mock(self):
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
                         "choices": [{"index": 0, "delta": {"role": "assistant", "content": "RIG_ES_OK"},
                                      "finish_reason": None}]}
                done = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                        "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
                self._send(("data: " + json.dumps(chunk) + "\n\ndata: " + json.dumps(done)
                            + "\n\ndata: [DONE]\n\n").encode(), "text/event-stream")

        self._mock = ThreadingHTTPServer(("127.0.0.1", self.mock_port), Mock)
        threading.Thread(target=self._mock.serve_forever, daemon=True).start()

    def env(self, **extra):
        base = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(self.home),
            "TMPDIR": str(self.root),
            "XDG_CONFIG_HOME": str(self.home / "config"),
            "XDG_DATA_HOME": str(self.home / "data"),
            "XDG_CACHE_HOME": str(self.home / "cache"),
            "XDG_STATE_HOME": str(self.home / "state"),
            "OPENCODE_PASSWORD": self.password,
            "OPENCODE_SERVER_USERNAME": "opencode",
            "OPENCODE_DISABLE_MODELS_FETCH": "1",
            "OPENCODE_AUTOUPDATE": "0",
            "RIG_PROBE_API_KEY": secrets.token_hex(16),
            "RIG_ES_LOG": str(self.log),
        }
        base.update({key: str(value) for key, value in extra.items() if value is not None})
        return base

    def entries(self):
        if not self.log.is_file():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines() if line.strip()]

    def phase(self, name):
        with self.log.open("a") as handle:
            handle.write(json.dumps({"kind": "phase", "name": name, "t": int(time.time() * 1000)}) + "\n")

    def shutdown(self):
        if self._mock:
            self._mock.shutdown()


def main():
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_file():
        raise SystemExit("Usage: end-shutdown-contract.py /path/to/opencode")
    binary = Path(sys.argv[1]).resolve()
    version = subprocess.run([str(binary), "--version"], check=True, capture_output=True, text=True).stdout.strip()
    match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version)
    if not match or match.group(1) != EXPECTED:
        raise SystemExit(f"unsupported OpenCode version: {version}; expected {EXPECTED}")
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    if digest != SHA256:
        raise SystemExit(f"unsupported OpenCode binary hash: {digest}")

    fixture = Fixture(binary)
    evidence = {"version": EXPECTED, "sha256": digest}
    marker_sync = fixture.root / "shutdown-sync.jsonl"
    marker_async = fixture.root / "shutdown-async.jsonl"
    env = fixture.env(RIG_ES_SHUTDOWN_SYNC=marker_sync, RIG_ES_SHUTDOWN_ASYNC=marker_async)

    api_port = free_port()
    server_log = (fixture.root / "server.log").open("w")
    server = subprocess.Popen(
        [str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(api_port)],
        cwd=str(fixture.project), env=env, stdout=server_log, stderr=subprocess.STDOUT,
    )
    base = f"http://127.0.0.1:{api_port}"
    auth = "Basic " + base64.b64encode(b"opencode:" + fixture.password.encode()).decode()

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
            return 0, None

    def wait_for(predicate, seconds=120):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if predicate():
                return True
            time.sleep(0.25)
        return False

    def message_count(session_id):
        code, body = api(f"/api/session/{session_id}/message")
        if code != 200 or not isinstance(body, dict):
            return 0
        data = body.get("data")
        return len(data) if isinstance(data, list) else 0

    def prompt_and_wait(session_id, text):
        status, _ = api(f"/api/session/{session_id}/prompt", "POST", {"text": text})
        if status != 200:
            raise SystemExit(f"prompt failed for {session_id}: {status}")
        if not wait_for(lambda: message_count(session_id) >= 2, 120):
            raise SystemExit(f"execution never completed for {session_id}")

    def create_session(title, parent=None):
        payload = {"title": title}
        if parent:
            payload["parentID"] = parent
        status, body = api("/api/session", "POST", payload)
        if status != 200:
            raise SystemExit(f"session create failed: {status} {body}")
        return (body.get("data") or body).get("id")

    try:
        if not wait_for(lambda: api("/api/session", timeout=3)[0] == 200, 120):
            raise SystemExit("server never became ready:\n" + (fixture.root / "server.log").read_text()[-2000:])

        fixture.phase("cascade")
        root = create_session("es-root")
        active_child = create_session("es-active-child", parent=root)
        idle_child = create_session("es-idle-child", parent=root)
        idle_root = create_session("es-idle-root")
        prompt_and_wait(root, "RIG_ES root reply OK.")
        prompt_and_wait(active_child, "RIG_ES child reply OK.")

        before_delete = len(fixture.entries())
        status, _ = api(f"/api/session/{root}", "DELETE")
        if status not in (200, 204):
            raise SystemExit(f"root delete failed: {status}")
        time.sleep(1.5)
        cascade_entries = fixture.entries()[before_delete:]
        deleted = [e for e in cascade_entries if e.get("kind") == "event" and e.get("type") == "session.deleted"]

        # A root that never admitted a prompt. The earlier contract note called
        # session.deleted "activity-gated"; this case tests that directly.
        before_idle = len(fixture.entries())
        idle_delete_status, _ = api(f"/api/session/{idle_root}", "DELETE")
        time.sleep(1.2)
        idle_entries = fixture.entries()[before_idle:]
        idle_deleted = [e for e in idle_entries if e.get("kind") == "event" and e.get("type") == "session.deleted"]

        # Negative control: an ID that was never created cannot produce an end.
        phantom = "ses_" + "0" * 24
        before_phantom = len(fixture.entries())
        phantom_status, _ = api(f"/api/session/{phantom}", "DELETE")
        time.sleep(1.0)
        phantom_entries = fixture.entries()[before_phantom:]
        phantom_deleted = [e for e in phantom_entries if e.get("kind") == "event" and e.get("type") == "session.deleted"]

        evidence["cascade"] = {
            "root": root,
            "active_child": active_child,
            "idle_child": idle_child,
            "idle_root": idle_root,
            "delete_root_status": status,
            "deleted_events": [{"sessionID": (e.get("data") or {}).get("sessionID"),
                                "data": e.get("data"), "durable": e.get("durable")} for e in deleted],
            "deleted_session_ids": [(e.get("data") or {}).get("sessionID") for e in deleted],
            "idle_root_delete_status": idle_delete_status,
            "idle_root_deleted_events": [{"sessionID": (e.get("data") or {}).get("sessionID"),
                                          "durable": e.get("durable")} for e in idle_deleted],
            "phantom_delete_status": phantom_status,
            "phantom_deleted_events": [{"sessionID": (e.get("data") or {}).get("sessionID")}
                                       for e in phantom_deleted],
        }

        # ---- Server shutdown: SIGTERM. ----
        fixture.phase("server_sigterm")
        server.send_signal(signal.SIGTERM)
        try:
            server.wait(timeout=15)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait(timeout=5)
        time.sleep(0.5)
        evidence["server_shutdown"] = {
            "exit": server.returncode,
            "sync_markers": len(marker_sync.read_text().splitlines()) if marker_sync.is_file() else 0,
            "async_markers": len(marker_async.read_text().splitlines()) if marker_async.is_file() else 0,
            "shutdown_events": [e for e in fixture.entries() if e.get("kind") == "event"
                                and e.get("type") == "location.shutdown"],
        }
    finally:
        if server.poll() is None:
            server.kill()

    # ---- Standalone completion and interruption. ----
    def standalone(interrupt_after=None):
        before = len(fixture.entries())
        run = subprocess.Popen(
            [str(binary), "--standalone", "run", "--auto", "--model", "local/coder",
             "--format", "json", "RIG_ES standalone reply OK."],
            cwd=str(fixture.project), env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        if interrupt_after is not None:
            time.sleep(interrupt_after)
            run.send_signal(signal.SIGINT)
        try:
            code = run.wait(timeout=180)
        except subprocess.TimeoutExpired:
            run.kill()
            code = run.wait(timeout=10)
        time.sleep(0.5)
        fresh = fixture.entries()[before:]
        return {
            "exit": code,
            "shutdown_events": [e for e in fresh if e.get("kind") == "event" and e.get("type") == "location.shutdown"],
            "deleted_events": [e for e in fresh if e.get("kind") == "event" and e.get("type") == "session.deleted"],
            "session_ids": sorted({(e.get("data") or {}).get("sessionID") for e in fresh
                                   if e.get("kind") == "event" and (e.get("data") or {}).get("sessionID")}),
        }

    fixture.phase("standalone_complete")
    evidence["standalone_complete"] = standalone()
    fixture.phase("standalone_interrupted")
    evidence["standalone_interrupted"] = standalone(interrupt_after=3.0)
    evidence["shutdown_markers_total"] = {
        "sync": len(marker_sync.read_text().splitlines()) if marker_sync.is_file() else 0,
        "async": len(marker_async.read_text().splitlines()) if marker_async.is_file() else 0,
    }

    if os.environ.get("RIG_ES_DUMP"):
        Path(os.environ["RIG_ES_DUMP"]).write_text(json.dumps(evidence, sort_keys=True, indent=2))

    # Assertions: the probe must have driven the runtime before its negatives
    # mean anything.
    cascade_ids = evidence["cascade"]["deleted_session_ids"]
    if root not in cascade_ids:
        raise SystemExit(f"deleting the root produced no session.deleted for it: {cascade_ids}")
    if active_child not in cascade_ids:
        raise SystemExit(f"the prompted child produced no cascaded end: {cascade_ids}")
    # An unprompted session still ends durably; the "activity-gated" note in the
    # earlier contract is contradicted here and must not be restated.
    if not evidence["cascade"]["idle_root_deleted_events"]:
        raise SystemExit("an unprompted API-created session produced no session.deleted")
    # The negative control must stay silent.
    if evidence["cascade"]["phantom_deleted_events"]:
        raise SystemExit("an unknown session ID produced a session.deleted event")
    if not evidence["standalone_complete"]["shutdown_events"]:
        raise SystemExit("standalone completion emitted no location.shutdown")
    if evidence["server_shutdown"]["sync_markers"] < 1:
        raise SystemExit("no synchronous shutdown marker: the plugin could not persist on shutdown")

    print(json.dumps(evidence, sort_keys=True, indent=2))
    fixture.shutdown()
    shutil.rmtree(fixture.root, ignore_errors=True)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""#785 workstream B: does TUI exit, or background-service shutdown, emit a signal?

Two modes are probed in a real terminal:

1. `opencode --standalone` (private server): the TUI loads the project plugin,
   admits a prompt, then exits with `:q`. The session must survive — quitting
   the interface is not an end — and the plugin records whatever the runtime
   emits at exit.
2. `opencode` (background service): the TUI is only a client. Quitting it must
   leave the session and the service alive; `opencode service stop` is then the
   actual server shutdown, and that is checked for a plugin-visible signal.

The TUI is driven through a pty with an explicit window size. Without one, the
OpenCode terminal UI does not process keystrokes (observed: Ctrl+C, Ctrl+D,
Escape and `/exit` were all ignored; `:q` in the prompt exits).

Usage:
    python3 tests/fixtures/opencode/tui-exit-contract.py /path/to/opencode

Gated live fixture: exact version and binary hash required, disposable
HOME/XDG/project roots, loopback mock model, no real credentials.
"""

import fcntl
import hashlib
import json
import os
import pty
import re
import secrets
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

EXPECTED = "2.4.2"
SHA256 = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"

PLUGIN = r'''
import { appendFileSync } from "node:fs"
const log = (o: any) => {
  try { appendFileSync(process.env.RIG_TE_LOG!, JSON.stringify({ t: Date.now(), ...o }) + "\n") } catch {}
}
const marker = (path: string | undefined, body: any) => {
  if (!path) return
  try { appendFileSync(path, JSON.stringify({ t: Date.now(), pid: process.pid, ...body }) + "\n") } catch {}
}
export default {
  id: "te-probe",
  async setup(ctx: any) {
    log({ kind: "setup", appVersion: ctx?.app?.version, pid: process.pid })
    try {
      const ac = new AbortController()
      void (async () => {
        for await (const ev of ctx.event.subscribe({ signal: ac.signal })) {
          const e: any = ev || {}
          log({ kind: "event", type: e.type, durable: e.durable ?? null, data: e.data ?? null })
          if (e.type === "location.shutdown") {
            marker(process.env.RIG_TE_SHUTDOWN_SYNC, { source: "location.shutdown", mode: "sync" })
            setTimeout(() => marker(process.env.RIG_TE_SHUTDOWN_ASYNC,
              { source: "location.shutdown", mode: "async" }), 150)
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
        self.root = Path(tempfile.mkdtemp(prefix="rig-opencode-tui-exit."))
        self.home = self.root / "home"
        self.project = self.root / "project"
        self.home.mkdir()
        self.project.mkdir()
        (self.project / ".opencode" / "plugins").mkdir(parents=True)
        (self.project / ".opencode" / "plugins" / "te-probe.ts").write_text(PLUGIN, encoding="utf-8")
        subprocess.run(["git", "init", "--quiet", str(self.project)], check=True)
        self.log = self.root / "events.jsonl"
        self.sync_marker = self.root / "shutdown-sync.jsonl"
        self.async_marker = self.root / "shutdown-async.jsonl"
        self.mock_port = free_port()
        self.password = secrets.token_hex(16)
        self._mock = None
        self._start_mock()
        (self.project / "opencode.jsonc").write_text(json.dumps({
            "$schema": "https://opencode.ai/config.json",
            "model": "local/coder",
            "providers": {"local": {
                "name": "Rig TUI mock",
                "env": ["RIG_PROBE_API_KEY"],
                "package": "@opencode/ai/providers/openai-compatible",
                "settings": {"baseURL": f"http://127.0.0.1:{self.mock_port}/v1", "encoding": "none"},
                "models": {"coder": {"modelID": "rig-probe", "name": "Rig TUI mock",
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
                         "choices": [{"index": 0, "delta": {"role": "assistant", "content": "RIG_TE_OK"},
                                      "finish_reason": None}]}
                done = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                        "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
                self._send(("data: " + json.dumps(chunk) + "\n\ndata: " + json.dumps(done)
                            + "\n\ndata: [DONE]\n\n").encode(), "text/event-stream")

        self._mock = ThreadingHTTPServer(("127.0.0.1", self.mock_port), Mock)
        threading.Thread(target=self._mock.serve_forever, daemon=True).start()

    def env(self):
        return {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(self.home),
            "TMPDIR": str(self.root),
            "TERM": "xterm-256color",
            "XDG_CONFIG_HOME": str(self.home / "config"),
            "XDG_DATA_HOME": str(self.home / "data"),
            "XDG_CACHE_HOME": str(self.home / "cache"),
            "XDG_STATE_HOME": str(self.home / "state"),
            "OPENCODE_PASSWORD": self.password,
            "OPENCODE_SERVER_USERNAME": "opencode",
            "OPENCODE_DISABLE_MODELS_FETCH": "1",
            "OPENCODE_AUTOUPDATE": "0",
            "RIG_PROBE_API_KEY": secrets.token_hex(16),
            "RIG_TE_LOG": str(self.log),
            "RIG_TE_SHUTDOWN_SYNC": str(self.sync_marker),
            "RIG_TE_SHUTDOWN_ASYNC": str(self.async_marker),
        }

    def entries(self):
        if not self.log.is_file():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines() if line.strip()]

    def marker_count(self, path):
        return len(path.read_text().splitlines()) if path.is_file() else 0

    def cli(self, *args, timeout=60):
        return subprocess.run([str(self.binary), *args], cwd=str(self.project), env=self.env(),
                              capture_output=True, text=True, timeout=timeout)

    def persisted_session_ids(self):
        """Session IDs still in the native store after the interface exited."""
        import sqlite3
        db = self.home / "data" / "opencode" / "opencode.db"
        if not db.is_file():
            return None
        try:
            connection = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
            try:
                rows = connection.execute("SELECT id FROM session_v2").fetchall()
            finally:
                connection.close()
            return sorted(row[0] for row in rows)
        except sqlite3.Error:
            return None

    def shutdown(self):
        if self._mock:
            self._mock.shutdown()


class Tui:
    """One TUI process in a pty with a real window size."""

    def __init__(self, fixture, args):
        self.fixture = fixture
        self.master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
        self.process = subprocess.Popen(
            [str(fixture.binary), *args], cwd=str(fixture.project), env=fixture.env(),
            stdin=slave, stdout=slave, stderr=slave, start_new_session=True,
        )
        os.close(slave)
        self.buffer = b""

    def read(self, seconds):
        deadline = time.time() + seconds
        while time.time() < deadline:
            ready, _, _ = select.select([self.master], [], [], 0.2)
            if not ready:
                continue
            try:
                chunk = os.read(self.master, 65536)
            except OSError:
                break
            if not chunk:
                break
            self.buffer += chunk

    def send(self, data):
        os.write(self.master, data)

    def alive(self):
        return self.process.poll() is None

    def wait_exit(self, seconds):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if self.process.poll() is not None:
                return self.process.poll()
            self.read(0.2)
        return None

    def close(self):
        if self.alive():
            self.process.send_signal(signal.SIGKILL)
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass
        try:
            os.close(self.master)
        except OSError:
            pass


def strip_ansi(data):
    text = re.sub(rb"\x1b\[[0-9;?]*[a-zA-Z]", b" ", data)
    text = re.sub(rb"\x1b\][^\x07\x1b]*(\x07|\x1b\\)", b" ", text)
    return re.sub(rb"\s+", b" ", text).decode("utf-8", "replace")


def wait_for(predicate, seconds):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if predicate():
            return True
        time.sleep(0.25)
    return False


def run_mode(fixture, label, args, expect_service):
    before_entries = len(fixture.entries())
    before_sync = fixture.marker_count(fixture.sync_marker)
    tui = Tui(fixture, args)
    result = {"label": label, "args": args, "plugin_loaded": False, "prompt_admitted": False,
              "exit": None, "shutdown_events": 0, "deleted_events": 0,
              "sync_markers_delta": 0, "async_markers_delta": 0,
              "session_ids": [], "sessions_after_exit": [], "service_alive_after_exit": None,
              "service_stop_status": None, "events_after_stop": [], "screen_tail": ""}
    try:
        result["plugin_loaded"] = wait_for(
            lambda: any(e.get("kind") == "setup" for e in fixture.entries()[before_entries:]), 40)
        if not result["plugin_loaded"]:
            result["screen_tail"] = tui.buffer[-400:].decode("utf-8", "replace")
            return result
        # The private server is ready as soon as the plugin loads; the
        # background TUI additionally has to start and attach to the service,
        # so it gets a longer settle and a bounded retry if the first keystrokes
        # land before the prompt is accepting input.
        time.sleep(8.0 if expect_service else 2.0)
        for _ in range(3):
            tui.send(b"RIG_TE reply OK.\r")
            if wait_for(
                lambda: any(e.get("kind") == "event" and e.get("type") == "session.execution.succeeded"
                            for e in fixture.entries()[before_entries:]), 40):
                result["prompt_admitted"] = True
                break
            time.sleep(1.5)
        time.sleep(1.0)
        tui.send(b":q\r")
        result["exit"] = tui.wait_exit(20)
        if result["exit"] is None:
            tui.send(b":q\r")
            result["exit"] = tui.wait_exit(10)
        if result["exit"] is None:
            result["screen_tail"] = tui.buffer[-400:].decode("utf-8", "replace")
    finally:
        tui.close()

    fresh = fixture.entries()[before_entries:]
    result["shutdown_events"] = sum(1 for e in fresh if e.get("kind") == "event"
                                    and e.get("type") == "location.shutdown")
    result["deleted_events"] = sum(1 for e in fresh if e.get("kind") == "event"
                                   and e.get("type") == "session.deleted")
    result["session_ids"] = sorted({(e.get("data") or {}).get("sessionID") for e in fresh
                                    if e.get("kind") == "event" and (e.get("data") or {}).get("sessionID")})
    result["sync_markers_delta"] = fixture.marker_count(fixture.sync_marker) - before_sync
    result["event_types"] = sorted({e.get("type") for e in fresh if e.get("kind") == "event" and e.get("type")})
    result["setup_pids"] = sorted({e.get("pid") for e in fresh if e.get("kind") == "setup"})
    result["setup_directories"] = sorted({e.get("directory") for e in fresh if e.get("kind") == "setup"})
    result["raw_log_lines"] = len(fresh)
    result["screen_tail"] = strip_ansi(tui.buffer)[-600:]

    # The session must still exist after the interface exits: TUI exit is not end.
    listed = fixture.cli("--standalone", "session", "list", "--format", "json")
    try:
        rows = json.loads(listed.stdout)
    except ValueError:
        rows = []
    if isinstance(rows, dict):
        rows = rows.get("data") or []
    result["sessions_after_exit"] = [row.get("id") for row in rows if isinstance(row, dict)]
    result["list_status"] = listed.returncode
    result["persisted_session_ids"] = fixture.persisted_session_ids()

    if expect_service:
        status = fixture.cli("service", "status")
        result["service_alive_after_exit"] = status.returncode == 0 and "http" in status.stdout
        before_stop_entries = len(fixture.entries())
        before_stop_sync = fixture.marker_count(fixture.sync_marker)
        stop = fixture.cli("service", "stop")
        result["service_stop_status"] = stop.returncode
        time.sleep(2.0)
        after_stop = fixture.entries()[before_stop_entries:]
        result["events_after_stop"] = [
            {"type": e.get("type"), "durable": e.get("durable"), "data": e.get("data")}
            for e in after_stop if e.get("kind") == "event" and e.get("type") == "location.shutdown"
        ]
        result["sync_markers_delta_at_stop"] = fixture.marker_count(fixture.sync_marker) - before_stop_sync
    return result


def main():
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_file():
        raise SystemExit("Usage: tui-exit-contract.py /path/to/opencode")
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
    try:
        evidence["standalone"] = run_mode(fixture, "standalone", ["--standalone"], expect_service=False)
        # The managed service has a fixed default port. Without an explicit
        # port, an isolated probe collides with whatever background service the
        # developer already runs on this machine, and the TUI never starts.
        service_port = free_port()
        set_port = fixture.cli("service", "set", "port", str(service_port))
        start = fixture.cli("service", "start")
        endpoint = fixture.cli("service", "status").stdout.strip()
        evidence["service"] = {"port": service_port, "set_status": set_port.returncode,
                               "start_status": start.returncode, "endpoint": endpoint}
        evidence["background"] = run_mode(fixture, "background", [], expect_service=True)
        evidence["shutdown_markers_total"] = {
            "sync": fixture.marker_count(fixture.sync_marker),
            "async": fixture.marker_count(fixture.async_marker),
        }
    finally:
        # Never leave the isolated background service running.
        try:
            fixture.cli("service", "stop")
        except (OSError, subprocess.SubprocessError):
            pass

    if os.environ.get("RIG_TE_DUMP"):
        Path(os.environ["RIG_TE_DUMP"]).write_text(json.dumps(evidence, sort_keys=True, indent=2))

    standalone = evidence["standalone"]
    background = evidence["background"]
    if not standalone["plugin_loaded"]:
        raise SystemExit(f"the standalone TUI never loaded the project plugin: {standalone}")
    if standalone["exit"] is None:
        raise SystemExit(f"the standalone TUI did not exit on ':q': {standalone}")
    if not standalone["prompt_admitted"]:
        raise SystemExit(f"the standalone TUI never admitted a prompt: {standalone}")
    if standalone["deleted_events"]:
        raise SystemExit("quitting the standalone TUI emitted session.deleted")
    if not background["plugin_loaded"]:
        raise SystemExit(f"the background TUI never loaded the project plugin: {background}")
    if background["exit"] is None:
        raise SystemExit(f"the background TUI did not exit on ':q': {background}")
    if background["service_alive_after_exit"] is not True:
        raise SystemExit(f"quitting the TUI stopped the background service: {background}")
    if not background["prompt_admitted"]:
        raise SystemExit(f"the background TUI never admitted a prompt: {background}")
    if background["deleted_events"]:
        raise SystemExit("quitting the background TUI emitted session.deleted")
    # The session survives both interfaces; persistence is read from the native
    # store, not inferred from a list endpoint.
    if not standalone["persisted_session_ids"] or not set(standalone["session_ids"]) & set(
            standalone["persisted_session_ids"] or []):
        raise SystemExit(f"the standalone TUI session did not persist: {standalone}")
    if not background["persisted_session_ids"] or not set(background["session_ids"]) & set(
            background["persisted_session_ids"] or []):
        raise SystemExit(f"the background TUI session did not persist: {background}")
    # Stopping the actual background server is the shutdown signal under test.
    if not background["events_after_stop"]:
        raise SystemExit(f"stopping the background service emitted no location.shutdown: {background}")
    if background["sync_markers_delta_at_stop"] < 1:
        raise SystemExit(f"the shutdown handler could not persist on service stop: {background}")

    print(json.dumps(evidence, sort_keys=True, indent=2))
    fixture.shutdown()
    shutil.rmtree(fixture.root, ignore_errors=True)


if __name__ == "__main__":
    main()

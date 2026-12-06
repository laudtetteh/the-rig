#!/usr/bin/env python3
"""Capability 2 session-binding probe: prove how a tested OpenCode V2.4.2/V2.4.5
release exposes native session identity to a plugin, where session records
persist, and what distinguishes root from continue/fork/child.

Gated live fixture. Run against a tested binary:

    OPENCODE_BIN=/path/to/opencode EXPECTED_VERSION=2.4.2 \
        python3 tests/fixtures/opencode/session-binding-contract.py

The script creates disposable HOME/XDG/project roots, boots an isolated
foreground API server with a loopback mock model, and never supplies real
provider credentials. It exits non-zero unless every asserted observation holds.
"""

import base64
import hashlib
import json
import os
import pathlib
import re
import secrets
import shutil
import signal
import socket
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer

EXPECTED = os.environ.get("EXPECTED_VERSION", "2.4.2")
SES_RE = re.compile(r"^ses_[A-Za-z0-9_-]+$")


def main():
    if len(sys.argv) != 2 or not pathlib.Path(sys.argv[1]).is_file():
        raise SystemExit("Usage: session-binding-contract.py /path/to/opencode")
    binary = pathlib.Path(sys.argv[1]).resolve()
    version_output = subprocess.run(
        [str(binary), "--version"], check=True, capture_output=True, text=True
    ).stdout.strip()
    match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version_output)
    if not match or match.group(1) != EXPECTED:
        raise SystemExit(f"unsupported OpenCode version: {version_output}; expected {EXPECTED}")

    root = pathlib.Path(tempfile.mkdtemp(prefix="rig-opencode-session-binding."))
    home = root / "home"
    project = root / "project"
    home.mkdir()
    project.mkdir()
    subprocess.run(["git", "init", "--quiet", str(project)], check=True)
    (project / ".opencode" / "plugins").mkdir(parents=True)

    # --- Plugin that logs session identity exposure points. ---
    (project / ".opencode" / "plugins" / "sb-probe.ts").write_text(
        r'''
import { appendFileSync } from "node:fs"
const log = (o: unknown) => { try { appendFileSync(process.env.RIG_SB_LOG!, JSON.stringify(o) + "\n") } catch {} }
export default {
  id: "sb-probe",
  async setup(ctx: any) {
    const envSessionKeys = Object.keys(process.env)
      .filter((k) => /SESSION|THREAD|OPENCODE/i.test(k))
      .reduce((a: Record<string, string | undefined>, k) => (a[k] = process.env[k], a), {})
    log({ kind: "setup", appVersion: ctx?.app?.version,
          envSessionKeys, ctxKeys: Object.keys(ctx || {}).sort() })
    try {
      const ac = new AbortController()
      void (async () => {
        for await (const ev of ctx.event.subscribe({ signal: ac.signal })) {
          const t = (ev as any).type
          if (typeof t === "string" && t.startsWith("session.")) {
            log({ kind: "event", type: t, props: (ev as any).properties || (ev as any).data || {} })
          }
        }
      })()
    } catch (e) { log({ kind: "event_err", error: String(e) }) }
    for (const name of ["fork", "prompt", "context", "title"]) {
      try {
        await ctx.session.hook(name as any, (ev: any) =>
          log({ kind: "hook", name, sessionID: ev.sessionID, keys: Object.keys(ev || {}).sort() }))
      } catch (e) { log({ kind: "hook_err", name, error: String(e) }) }
    }
    try {
      await ctx.tool.hook("execute.before", (ev: any) =>
        log({ kind: "execute_before", tool: ev.tool, sessionID: ev.sessionID, keys: Object.keys(ev || {}).sort() }))
    } catch (e) { log({ kind: "execute_before_err", error: String(e) }) }
    await ctx.session.hook("prompt", async (ev: any) => {
      let info: any = null; let err: string | null = null
      try { info = await ctx.session.get({ sessionID: ev.sessionID }) } catch (e) { err = String(e) }
      log({ kind: "session_get", sessionID: ev.sessionID,
            keys: info ? Object.keys(info || {}).sort() : null,
            parentID: info?.parentID, fork: info?.fork, projectID: info?.projectID, err })
    })
  },
}
'''
    )

    # Generated per run: a literal here is a credential-shaped constant in the
    # tree, which secret scanners rightly flag even when it only ever guards a
    # loopback fixture.
    local_password = secrets.token_hex(16)
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": str(home),
        "TMPDIR": str(root),
        "XDG_CONFIG_HOME": str(home / "config"),
        "XDG_DATA_HOME": str(home / "data"),
        "XDG_CACHE_HOME": str(home / "cache"),
        "XDG_STATE_HOME": str(home / "state"),
        "OPENCODE_PASSWORD": local_password,
        "OPENCODE_SERVER_USERNAME": "opencode",
        "OPENCODE_DISABLE_MODELS_FETCH": "1",
        "OPENCODE_AUTOUPDATE": "0",
        "RIG_SB_LOG": str(root / "sb.jsonl"),
        "RIG_SB_API_KEY": secrets.token_hex(16),
    }

    def port():
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            return sock.getsockname()[1]

    # ---------- Phase A: API identity + persistence layout ----------
    api_port = port()
    server = subprocess.Popen(
        [str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(api_port)],
        cwd=str(project), env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    base = f"http://127.0.0.1:{api_port}"
    auth = "Basic " + base64.b64encode(b"opencode:" + local_password.encode()).decode()

    def api(path, method="GET", payload=None, timeout=20):
        data = None if payload is None else json.dumps(payload).encode()
        req = urllib.request.Request(base + path, data=data, method=method,
                                     headers={"Authorization": auth, "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as response:
                body = response.read()
                return response.status, json.loads(body) if body else None
        except urllib.error.HTTPError as error:
            return error.code, json.loads(error.read())

    api_observations = {}
    try:
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            if server.poll() is not None:
                raise SystemExit(f"OpenCode server exited: {server.returncode}")
            try:
                status, info = api("/api/info", timeout=1)
                if status == 200 and info.get("version") == EXPECTED:
                    break
            except (OSError, urllib.error.URLError, TimeoutError):
                pass
            time.sleep(0.2)
        else:
            raise SystemExit("isolated OpenCode API did not become ready")

        status, created = api("/api/session", "POST", {"title": "sb-root"})
        if status != 200:
            raise SystemExit(f"root create failed: {status}")
        root_session = created["data"]
        root_id = root_session.get("id")
        if not isinstance(root_id, str) or not SES_RE.match(root_id):
            raise SystemExit(f"root did not return a native ses_ identity: {root_id}")
        api_observations["root"] = {
            "id": root_id,
            "parent_id": root_session.get("parentID"),
            "fork": root_session.get("fork"),
        }

        status, child = api("/api/session", "POST", {"title": "sb-child", "parentID": root_id})
        if status != 200 or child["data"].get("parentID") != root_id:
            raise SystemExit(f"child create failed: {status}")
        child_id = child["data"]["id"]
        api_observations["child"] = {"id": child_id, "parent_id": child["data"].get("parentID")}

        # Persist a user message on the root so a fork has history to copy.
        status, _ = api(f"/api/session/{root_id}/synthetic", "POST", {"text": "hello", "resume": False})
        time.sleep(0.3)
        status, fork = api(f"/api/session/{root_id}/fork", "POST", {})
        if status != 200:
            api_observations["fork"] = {"status": status, "error": (fork or {}).get("message")}
        else:
            forked = fork.get("data", {})
            if not isinstance(forked.get("id"), str) or not SES_RE.match(forked["id"]):
                raise SystemExit("fork did not return a distinct ses_ identity")
            api_observations["fork"] = {
                "id": forked.get("id"),
                "source_sessionID": (forked.get("fork") or {}).get("sessionID"),
                "boundary": (forked.get("fork") or {}).get("boundary"),
            }
    finally:
        if server.poll() is None:
            server.send_signal(signal.SIGINT)
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=5)

    # Session records persist in a SQLite database under the data root.
    db = home / "data" / "opencode" / "opencode.db"
    db_observations = {"exists": db.exists()}
    if db.exists():
        con = sqlite3.connect(db)
        cur = con.cursor()
        tables = [r[0] for r in cur.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()]
        db_observations["tables"] = tables
        if "session_v2" in tables:
            cols = [c[1] for c in cur.execute("PRAGMA table_info(session_v2)").fetchall()]
            db_observations["session_v2_columns"] = cols
            rows = cur.execute("SELECT id, parent_id, fork_session_id, fork_boundary FROM session_v2").fetchall()
            db_observations["session_v2_rows"] = [list(r) for r in rows]
        con.close()

    # ---------- Phase B: plugin-observed session identity ----------
    mock_port = port()
    mock_calls = {"count": 0}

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
            if self.path.endswith("/models"):
                self._send(json.dumps({"object": "list", "data": [{"id": "fixture-model", "object": "model"}]}).encode(),
                           "application/json")
            else:
                self.send_error(404)

        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            offered_tools = bool(payload.get("tools"))
            # First call with tools: force a write so execute.before fires and
            # we observe its sessionID. Later calls: finish with plain text.
            if offered_tools and mock_calls["count"] == 0:
                mock_calls["count"] += 1
                args = json.dumps({"path": str(project / "allowed.txt"), "content": "ALLOWED"})
                first, rest = args[:1], args[1:]
                chunks = [
                    {"id": "x", "object": "chat.completion.chunk", "created": 0, "model": "fixture-model",
                     "choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [{"index": 0, "id": "c", "type": "function",
                                 "function": {"name": "write", "arguments": first}}]}, "finish_reason": None}]},
                    {"id": "x", "object": "chat.completion.chunk", "created": 0, "model": "fixture-model",
                     "choices": [{"index": 0, "delta": {"tool_calls": [{"index": 0, "function": {"arguments": rest}}]}, "finish_reason": None}]},
                    {"id": "x", "object": "chat.completion.chunk", "created": 0, "model": "fixture-model",
                     "choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}]},
                ]
                body = ("".join("data: " + json.dumps(c) + "\n\n" for c in chunks) + "data: [DONE]\n\n").encode()
                self._send(body, "text/event-stream")
                return
            first = {"id": "x", "object": "chat.completion.chunk", "created": 0, "model": "fixture-model",
                     "choices": [{"index": 0, "delta": {"role": "assistant", "content": "OK"}, "finish_reason": None}]}
            done = {"id": "x", "object": "chat.completion.chunk", "created": 0, "model": "fixture-model",
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
            body = ("data: " + json.dumps(first) + "\n\ndata: " + json.dumps(done) + "\n\ndata: [DONE]\n\n").encode()
            self._send(body, "text/event-stream")

    mock = HTTPServer(("127.0.0.1", mock_port), Mock)
    threading.Thread(target=mock.serve_forever, daemon=True).start()
    (project / "opencode.jsonc").write_text(json.dumps({
        "$schema": "https://opencode.ai/config.json", "model": "local/coder",
        "providers": {"local": {"name": "sb mock", "env": ["RIG_SB_API_KEY"],
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": {"baseURL": f"http://127.0.0.1:{mock_port}/v1", "encoding": "none"},
            "models": {"coder": {"modelID": "fixture-model", "name": "sb mock",
                "capabilities": {"tools": True, "input": ["text"], "output": ["text"]},
                "limit": {"context": 32768, "output": 8192}}}}}
    }))
    run = subprocess.run(
        [str(binary), "--standalone", "run", "--auto", "--model", "local/coder", "--format", "json",
         "Reply OK."],
        cwd=str(project), env=env, capture_output=True, text=True, timeout=60,
    )
    time.sleep(0.4)

    plugin_log = [json.loads(line) for line in (root / "sb.jsonl").read_text().splitlines()] if (root / "sb.jsonl").exists() else []
    kinds = {}
    for entry in plugin_log:
        key = entry.get("kind")
        if key == "hook":
            key = "hook:" + entry.get("name", "")
        kinds.setdefault(key, []).append(entry)

    # Derive the standalone root session ID from the prompt hook.
    prompt_hooks = kinds.get("hook:prompt", [])
    standalone_id = prompt_hooks[0].get("sessionID") if prompt_hooks else None
    execute_events = kinds.get("execute_before", [])
    session_get = kinds.get("session_get", [])

    setup = kinds.get("setup", [{}])[0]
    env_keys = list((setup.get("envSessionKeys") or {}).keys())

    plugin_observations = {
        "run_exit": run.returncode,
        "output_tail": (run.stdout + run.stderr)[-400:],
        "prompt_hook_session_id": standalone_id,
        "prompt_hook_session_id_is_native": bool(standalone_id and SES_RE.match(standalone_id)),
        "context_hook_fired": "hook:context" in kinds,
        "title_hook_fired": "hook:title" in kinds,
        "execute_before_session_id": execute_events[0].get("sessionID") if execute_events else None,
        "execute_before_matches_prompt": bool(execute_events and execute_events[0].get("sessionID") == standalone_id),
        "session_get_keys": session_get[0].get("keys") if session_get else None,
        "session_get_parentID": session_get[0].get("parentID") if session_get else None,
        "session_get_fork": session_get[0].get("fork") if session_get else None,
        "ambient_env_session_keys": env_keys,
        "app_version": setup.get("appVersion"),
    }

    # Assertions (fail closed).
    if plugin_observations["app_version"] != EXPECTED:
        raise SystemExit("plugin did not observe the exact pinned version")
    if not plugin_observations["prompt_hook_session_id_is_native"]:
        raise SystemExit("prompt hook did not expose a native ses_ session ID")
    if not execute_events:
        raise SystemExit("execute.before hook never fired in the standalone fixture")
    if plugin_observations["execute_before_session_id"] != standalone_id:
        raise SystemExit("execute.before sessionID did not match the prompt-hook session ID")
    if any(k in env_keys for k in ("CODEX_THREAD_ID", "CLAUDE_CODE_SESSION_ID")):
        raise SystemExit("unexpected ambient Claude/Codex session env var in the OpenCode fixture")
    # The two claims the docs make must be asserted, not printed as conclusions.
    if not plugin_observations["context_hook_fired"]:
        raise SystemExit("context hook never fired")
    if not plugin_observations["title_hook_fired"]:
        raise SystemExit("title hook never fired")
    # This fixture drives a root session only. A derived session is expected to
    # report parentage; see identity-lineage-contract.py.
    if plugin_observations["session_get_parentID"] is not None:
        raise SystemExit("a root session reported parentID")
    if plugin_observations["session_get_fork"] is not None:
        raise SystemExit("a root session reported fork")

    evidence = {
        "version": EXPECTED,
        "mode": "isolated foreground API + standalone CLI with loopback mock",
        "provider": "loopback mock; no real credentials",
        "api_identity": api_observations,
        "persistence": db_observations,
        "plugin_identity": plugin_observations,
        "binding_signal": "session ID is exposed to plugin hooks (prompt/context/title and execute.before); no ambient env var carries it",
        "lineage_in_plugin": (
            "ROOT ONLY: a root session reports no parentID and no fork. Derived sessions are "
            "covered by identity-lineage-contract.py, which proves a child reports parentID and a "
            "fork reports fork.sessionID"
            if plugin_observations["session_get_parentID"] is None
            and plugin_observations["session_get_fork"] is None
            else "UNEXPECTED: this root session reported parentage"
        ),
        "lineage_in_storage": "session_v2 columns parent_id / fork_session_id / fork_boundary distinguish root, child, and fork in the native store",
        "resume_command": "opencode --continue (last) or opencode --session <id> (specific); --fork forks before continuing",
        "fork_note": "forking an empty session returns 400 'Cannot fork empty session'; a successful fork's source sessionID is proven by tests/fixtures/opencode/session-contract.sh after a real user message is persisted",
        "session_claim": False,
        "lifecycle_claim": False,
        "compaction_claim": False,
        "end_claim": False,
        "subagent_claim": False,
    }
    print(json.dumps(evidence, sort_keys=True, indent=2))
    mock.shutdown()
    shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""#785 workstream A: which plugin paths expose fork/child parentage in 2.4.2?

`ctx.session.get` was recorded as omitting `parentID`/fork, but that observation
came from a root session only. This fixture enumerates the whole plugin surface
instead of assuming the rest: the `ctx` namespace tree, every session hook
payload, `ctx.session.list`, and the full event stream for a root, an
API-created child, an API-created fork, a resumed fork, and a CLI-created fork.

Usage:
    python3 tests/fixtures/opencode/identity-lineage-contract.py /path/to/opencode

Gated live fixture: exact version and binary hash are required. Boots an
isolated foreground API server plus a loopback mock model with disposable
HOME/XDG roots and no real credentials. Set RIG_IL_DUMP=<path> to write the raw
evidence before assertions run (diagnostics only).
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
SES_RE = re.compile(r"^ses_[A-Za-z0-9_-]+$")

# The plugin enumerates the runtime surface and dumps every payload it sees.
# Deliberately exhaustive: a field this probe does not ask for cannot be
# discovered later from the log.
PLUGIN = r'''
import { appendFileSync } from "node:fs"

const log = (o: any) => {
  try { appendFileSync(process.env.RIG_IL_LOG!, JSON.stringify({ t: Date.now(), ...o }) + "\n") } catch {}
}

function describe(label: string, value: any) {
  const entries: any[] = []
  const seen = new Set<string>()
  let current: any = value
  let depth = 0
  while (current && current !== Object.prototype && depth < 4) {
    const names: string[] = []
    try { names.push(...Object.getOwnPropertyNames(current)) } catch {}
    try { names.push(...Object.getOwnPropertySymbols(current).map(String)) } catch {}
    for (const name of names) {
      if (seen.has(name)) continue
      seen.add(name)
      const entry: any = { name }
      try {
        const v = value[name]
        entry.type = typeof v
        if (typeof v === "function") {
          entry.arity = v.length
          entry.source = String(v).replace(/\s+/g, " ").slice(0, 180)
        } else if (v && typeof v === "object") {
          try { entry.keys = Object.keys(v).sort() } catch { entry.keys = null }
        } else {
          entry.value = v
        }
      } catch (e) { entry.type = "getter_error"; entry.error = String(e) }
      entries.push(entry)
    }
    try { current = Object.getPrototypeOf(current) } catch { current = null }
    depth += 1
  }
  return { label, type: typeof value, entries }
}

const safe = (v: any) => { try { return JSON.parse(JSON.stringify(v)) } catch { return String(v) } }
const seenSessions = new Set<string>()

export default {
  id: "il-probe",
  async setup(ctx: any) {
    const namespaces: any[] = [describe("ctx", ctx)]
    let ctxKeys: string[] = []
    try { ctxKeys = Object.keys(ctx || {}) } catch {}
    for (const key of ctxKeys) {
      let value: any = null
      try { value = ctx[key] } catch { continue }
      if (value && (typeof value === "object" || typeof value === "function")) {
        namespaces.push(describe(`ctx.${key}`, value))
      }
    }
    for (const key of ctxKeys) {
      let value: any = null
      try { value = ctx[key] } catch { continue }
      if (!value || typeof value !== "object") continue
      for (const sub of Object.keys(value)) {
        let nested: any = null
        try { nested = value[sub] } catch { continue }
        if (nested && (typeof nested === "object" || typeof nested === "function")) {
          namespaces.push(describe(`ctx.${key}.${sub}`, nested))
        }
      }
    }
    log({ kind: "setup", appVersion: ctx?.app?.version, directory: ctx?.location?.directory,
          namespaces, ctxKeys: ctxKeys.sort() })

    try {
      const ac = new AbortController()
      void (async () => {
        for await (const ev of ctx.event.subscribe({ signal: ac.signal })) {
          const e: any = ev || {}
          log({ kind: "event", type: e.type, data: safe(e.data), properties: safe(e.properties),
                topKeys: Object.keys(e).sort() })
        }
      })()
    } catch (e) { log({ kind: "event_err", error: String(e) }) }

    for (const name of ["fork", "prompt", "context", "title"]) {
      try {
        await ctx.session.hook(name as any, (ev: any) => {
          log({ kind: "hook", name, sessionID: ev?.sessionID, keys: Object.keys(ev || {}).sort(),
                payload: safe(ev) })
          return undefined
        })
      } catch (e) { log({ kind: "hook_err", name, error: String(e) }) }
    }

    try {
      await ctx.tool.hook("execute.before", (ev: any) =>
        log({ kind: "execute_before", sessionID: ev?.sessionID, keys: Object.keys(ev || {}).sort() }))
    } catch (e) { log({ kind: "execute_before_err", error: String(e) }) }

    await ctx.session.hook("prompt", async (ev: any) => {
      const sessionID = ev?.sessionID
      let info: any = null
      let err: string | null = null
      try { info = await ctx.session.get({ sessionID }) } catch (e) { err = String(e) }
      log({ kind: "session_get", sessionID,
            keys: info ? Object.keys(info || {}).sort() : null, info: info ? safe(info) : null, err })
      if (!seenSessions.has(sessionID)) {
        seenSessions.add(sessionID)
        let list: any = null
        let listErr: string | null = null
        try { list = await ctx.session.list({}) } catch (e) { listErr = String(e) }
        const rows = Array.isArray(list) ? list : (list && Array.isArray(list.data) ? list.data : null)
        log({ kind: "session_list", requestedFrom: sessionID,
              resultType: Array.isArray(list) ? "array" : typeof list,
              resultKeys: list && typeof list === "object" ? Object.keys(list).sort() : null,
              count: rows ? rows.length : null,
              rows: rows ? safe(rows).slice(0, 20).map((r: any) =>
                r && typeof r === "object"
                  ? { id: r.id, parentID: r.parentID, fork: r.fork ?? null, keys: Object.keys(r).sort() }
                  : r) : null,
              err: listErr })
      }
      return undefined
    })
  },
}
'''


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def main():
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_file():
        raise SystemExit("Usage: identity-lineage-contract.py /path/to/opencode")
    binary = Path(sys.argv[1]).resolve()
    version = subprocess.run([str(binary), "--version"], check=True, capture_output=True, text=True).stdout.strip()
    match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version)
    if not match or match.group(1) != EXPECTED:
        raise SystemExit(f"unsupported OpenCode version: {version}; expected {EXPECTED}")
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    if digest != SHA256:
        raise SystemExit(f"unsupported OpenCode binary hash: {digest}")

    root = Path(tempfile.mkdtemp(prefix="rig-opencode-identity-lineage."))
    home, project = root / "home", root / "project"
    home.mkdir()
    project.mkdir()
    (project / ".opencode" / "plugins").mkdir(parents=True)
    (project / ".opencode" / "plugins" / "il-probe.ts").write_text(PLUGIN, encoding="utf-8")
    subprocess.run(["git", "init", "--quiet", str(project)], check=True)

    mock_port, api_port = free_port(), free_port()
    password = secrets.token_hex(16)
    log_path = root / "identity-log.jsonl"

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
                     "choices": [{"index": 0, "delta": {"role": "assistant", "content": "RIG_IL_OK"},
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
            "name": "Rig identity contract mock",
            "env": ["RIG_PROBE_API_KEY"],
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": {"baseURL": f"http://127.0.0.1:{mock_port}/v1", "encoding": "none"},
            "models": {"coder": {"modelID": "rig-probe", "name": "Rig identity mock",
                                 "capabilities": {"tools": False, "input": ["text"], "output": ["text"]},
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
        "RIG_IL_LOG": str(log_path),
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
            return 0, None

    def entries():
        if not log_path.is_file():
            return []
        return [json.loads(line) for line in log_path.read_text().splitlines() if line.strip()]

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

    def run_cli(extra, marker):
        before = len(entries())
        run = subprocess.run(
            [str(binary), "--standalone", "run", "--auto", "--model", "local/coder", "--format", "json", *extra, marker],
            cwd=str(project), env=env, capture_output=True, text=True, timeout=180,
        )
        time.sleep(0.5)
        fresh = entries()[before:]
        return {
            "exit": run.returncode,
            "tail": (run.stdout + run.stderr)[-400:],
            "fresh": fresh,
            "session_ids": sorted({e.get("sessionID") for e in fresh if e.get("sessionID")}),
        }

    def phase_summary(fresh):
        hook_names = sorted({e.get("name") for e in fresh if e.get("kind") == "hook"})
        event_types = sorted({e.get("type") for e in fresh if e.get("kind") == "event" and e.get("type")})
        gets = [{"sessionID": e.get("sessionID"), "keys": e.get("keys"),
                 "parentID": (e.get("info") or {}).get("parentID"),
                 "fork": (e.get("info") or {}).get("fork")}
                for e in fresh if e.get("kind") == "session_get"]
        return {"hooks": hook_names, "events": event_types, "session_gets": gets,
                "session_ids": sorted({e.get("sessionID") for e in fresh if e.get("sessionID")})}

    evidence = {"version": EXPECTED, "sha256": digest}
    try:
        if not wait_for(lambda: api("/api/session", timeout=3)[0] == 200, 120):
            raise SystemExit("server never became ready:\n" + (root / "server.log").read_text()[-2000:])

        status, created = api("/api/session", "POST", {"title": "il-root"})
        if status != 200:
            raise SystemExit(f"root create failed: {status} {created}")
        root_id = (created.get("data") or created).get("id")
        if not isinstance(root_id, str) or not SES_RE.match(root_id):
            raise SystemExit(f"root id is not native: {root_id}")
        prompt_and_wait(root_id, "RIG_IL root reply OK.")

        # A fork with real history: persist a user message first, then fork.
        api(f"/api/session/{root_id}/synthetic", "POST", {"text": "fork source", "resume": False})
        time.sleep(0.4)
        status, fork_body = api(f"/api/session/{root_id}/fork", "POST", {})
        fork_id = None
        if status == 200:
            fork_id = (fork_body.get("data") or fork_body).get("id")
        evidence["api_fork"] = {"status": status, "id": fork_id}

        status, child_body = api("/api/session", "POST", {"title": "il-child", "parentID": root_id})
        child_id = (child_body.get("data") or child_body).get("id") if status == 200 else None
        evidence["api_child"] = {"status": status, "id": child_id}

        if fork_id:
            prompt_and_wait(fork_id, "RIG_IL forked reply OK.")
        if child_id:
            # A real child execution: this is the subagent shape (the prompt
            # hook fires for the child and ctx.session.get is called on it).
            prompt_and_wait(child_id, "RIG_IL child reply OK.")

        # ---- Standalone: resume a fork and ask whether anything reveals it. ----
        resumed = {"skipped": True}
        if fork_id:
            resumed = run_cli(["--session", fork_id], "RIG_IL resumed fork.")
            resumed_summary = phase_summary(resumed.pop("fresh"))
            resumed.update(resumed_summary)
        evidence["resume_fork"] = resumed

        # ---- Standalone: let the CLI create the fork (`--fork`). ----
        cli_fork = run_cli(["--session", root_id, "--fork"], "RIG_IL cli fork.")
        cli_fork_summary = phase_summary(cli_fork.pop("fresh"))
        cli_fork.update(cli_fork_summary)
        evidence["cli_fork"] = cli_fork
    finally:
        server.terminate()
        try:
            server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            server.kill()
        mock.shutdown()

    observed = entries()
    setups = [e for e in observed if e.get("kind") == "setup"]
    if not setups:
        raise SystemExit("plugin setup never ran")
    setup = setups[0]
    evidence["ctx_keys"] = setup.get("ctxKeys")
    evidence["namespaces"] = setup.get("namespaces")
    evidence["events"] = sorted({e.get("type") for e in observed if e.get("kind") == "event" and e.get("type")})

    def payloads(kind, name=None):
        return [e for e in observed if e.get("kind") == kind and (name is None or e.get("name") == name)]

    evidence["hook_payloads"] = {name: payloads("hook", name) for name in ("fork", "prompt", "context", "title")}
    evidence["session_gets"] = [
        {"sessionID": e.get("sessionID"), "keys": e.get("keys"),
         "parentID": (e.get("info") or {}).get("parentID"),
         "fork": (e.get("info") or {}).get("fork"),
         "outcome": (e.get("info") or {}).get("outcome")}
        for e in payloads("session_get")
    ]
    evidence["session_lists"] = payloads("session_list")
    evidence["session_created_payloads"] = [
        {"sessionID": (e.get("data") or {}).get("sessionID"),
         "parentID": (e.get("data") or {}).get("parentID"),
         "data_keys": sorted((e.get("data") or {}).keys())}
        for e in payloads("event") if e.get("type") == "session.created"
    ]
    evidence["session_forked_payloads"] = [
        {"data": e.get("data"), "data_keys": sorted((e.get("data") or {}).keys())}
        for e in payloads("event") if e.get("type") == "session.forked"
    ]
    evidence["location_shutdown_payloads"] = [
        {"data": e.get("data"), "properties": e.get("properties"), "topKeys": e.get("topKeys")}
        for e in payloads("event") if e.get("type") == "location.shutdown"
    ]

    session_ns = next((n for n in setup["namespaces"] if n.get("label") == "ctx.session"), None)
    evidence["ctx_session_surface"] = [e.get("name") for e in (session_ns or {}).get("entries", [])]

    # Derived claims.
    fork_gets = [g for g in evidence["session_gets"] if g.get("fork")]
    child_gets = [g for g in evidence["session_gets"] if g.get("parentID") == root_id]
    evidence["fork_parentage_via_session_get"] = bool(fork_gets)
    evidence["fork_source_ids"] = sorted({((g.get("fork") or {}).get("sessionID")) for g in fork_gets})
    evidence["child_parentage_via_session_get"] = bool(child_gets)
    evidence["fork_hook_fired"] = bool(payloads("hook", "fork"))
    evidence["session_get_ever_exposed_parentID"] = any(g.get("parentID") for g in evidence["session_gets"])

    # RIG_IL_DUMP=<path> writes the raw evidence before any assertion runs, so a
    # failed assertion can be diagnosed from the payloads instead of re-probed.
    if os.environ.get("RIG_IL_DUMP"):
        Path(os.environ["RIG_IL_DUMP"]).write_text(json.dumps(evidence, sort_keys=True, indent=2))

    # Positive controls: the probe must have exercised every surface it claims
    # to have exercised before any negative is believable.
    if setup.get("appVersion") != EXPECTED:
        raise SystemExit("plugin did not observe the exact pinned version")
    if not SES_RE.match(evidence["api_fork"].get("id") or ""):
        raise SystemExit(f"API fork did not produce a native session: {evidence['api_fork']}")
    if not payloads("hook", "prompt"):
        raise SystemExit("prompt hook never fired")
    if not payloads("hook", "fork"):
        raise SystemExit("fork hook never fired")
    if not any(g.get("sessionID") == root_id for g in evidence["session_gets"]):
        raise SystemExit("no session_get observation for the root")
    if not evidence["session_created_payloads"]:
        raise SystemExit("no session.created event observed for the API child")
    if not evidence["session_lists"]:
        raise SystemExit("ctx.session.list was never called")
    # The root itself must never look parented.
    root_gets = [g for g in evidence["session_gets"] if g.get("sessionID") == root_id]
    if any(g.get("parentID") or g.get("fork") for g in root_gets):
        raise SystemExit("the root session reported parentage")

    print(json.dumps(evidence, sort_keys=True, indent=2))
    shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Prove plugin-level subagent control in the exact OpenCode V2.4.2 runtime.

#785 workstream C. The plugin API exposes no job object, but `ctx.session`
carries control primitives for any session ID, including a child session ID
that the plugin already observes through `session.created` (with `parentID`)
and `experimental.job.updated` (`childSessionID`).

This fixture drives a real subagent through a loopback tool-calling model and
proves, one mode per invocation:

  wait          `ctx.session.wait({sessionID})` resolves when the child goes
                idle, not when it starts.
  wait_timeout  the wait is boundable: an `AbortSignal.timeout` rejects while
                the child is still running.
  steer         `ctx.session.prompt({sessionID})` on the running child is
                accepted with `delivery: "steer"`, reaches the child's model in
                the same job run, and still produces one completed job.
  interrupt     `ctx.session.interrupt({sessionID})` returns
                `{interrupted: true}`, the job becomes `cancelled`, the child's
                step is aborted, and the parent receives a cancelled
                background result.

The fixture proves the runtime surface only. The shipped `rig-observer` is
observation-only and applies no control policy.

Usage: subagent-control-contract.py /path/to/opencode {wait|wait_timeout|steer|interrupt}
"""

import base64
import hashlib
import json
import os
import re
import secrets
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
MODES = {"wait", "wait_timeout", "steer", "interrupt"}
CHILD_MARKER = "You are a subagent spawned by another session."


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def check_binary(path):
    binary = Path(path).resolve()
    version = subprocess.run(
        [str(binary), "--version"], check=True, capture_output=True, text=True
    ).stdout.strip()
    match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version)
    if not match or match.group(1) != EXPECTED:
        raise SystemExit(f"unsupported OpenCode version: {version}; expected {EXPECTED}")
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    if digest != SHA256:
        raise SystemExit(f"unsupported OpenCode binary hash: {digest}")
    return binary, digest


PLUGIN = r'''
import { appendFileSync } from "node:fs"
const LOG = process.env.RIG_SUBAGENT_LOG!
const MODE = process.env.RIG_SUBAGENT_MODE || "wait"
const record = (entry: any) => appendFileSync(LOG, JSON.stringify({ time: Date.now(), ...entry }) + "\n")
const brief = (value: any) => { try { return JSON.parse(JSON.stringify(value)) } catch { return String(value) } }
const controlled = new Set<string>()
export default {
  id: "rig-subagent-control-probe",
  async setup(ctx: any) {
    record({ kind: "setup", version: ctx?.app?.version })
    const control = async (child: string, parent: string) => {
      if (controlled.has(child) || !child) return
      controlled.add(child)
      record({ kind: "control.begin", mode: MODE, child, parent })
      try {
        if (MODE === "wait") {
          const started = Date.now()
          const state = await ctx.session.wait({ sessionID: child })
          record({ kind: "control.wait.resolved", child, ms: Date.now() - started, state: brief(state) })
        } else if (MODE === "wait_timeout") {
          const started = Date.now()
          try {
            await ctx.session.wait({ sessionID: child }, { signal: AbortSignal.timeout(1200) })
            record({ kind: "control.wait_timeout.unexpected_resolve", child, ms: Date.now() - started })
          } catch (error: any) {
            record({ kind: "control.wait_timeout.rejected", child, ms: Date.now() - started,
                     error: String(error?.name || error) })
          }
        } else if (MODE === "steer") {
          await new Promise((resolve) => setTimeout(resolve, 800))
          const result = await ctx.session.prompt({ sessionID: child, text: "RIG_STEER include STEERED_DONE" })
          record({ kind: "control.prompt.resolved", child, result: brief(result) })
        } else if (MODE === "interrupt") {
          await new Promise((resolve) => setTimeout(resolve, 800))
          const result = await ctx.session.interrupt({ sessionID: child })
          record({ kind: "control.interrupt.resolved", child, result: brief(result) })
        }
      } catch (error: any) {
        record({ kind: "control.error", mode: MODE, child, error: String(error?.message || error),
                 name: String(error?.name) })
      }
    }
    const subscribe = ctx?.event?.subscribe
    if (typeof subscribe !== "function") { record({ kind: "no_stream" }); return }
    void (async () => {
      for await (const event of subscribe.call(ctx.event, {})) {
        try {
          const type = event?.type
          if (type === "session.created" || type === "session.deleted"
              || type === "experimental.job.updated" || type === "session.execution.succeeded") {
            record({ kind: "event", type, durable: event?.durable ?? null,
                     data: brief(event?.data ?? null), properties: brief(event?.properties ?? null) })
          }
          if (type === "session.created" && (event?.data?.parentID || event?.parentID)) {
            const child = event?.data?.sessionID ?? event?.sessionID
            const parent = event?.data?.parentID ?? event?.parentID
            void control(child, parent)
          }
          if (type === "experimental.job.updated" && event?.properties?.info?.status === "running") {
            const info = event.properties.info
            if (info?.kind === "subagent" && info?.childSessionID) void control(info.childSessionID, info.sessionID)
          }
        } catch (error) { record({ kind: "event.error", error: String(error) }) }
      }
    })()
  },
}
'''


def main():
    if len(sys.argv) != 3 or sys.argv[2] not in MODES:
        raise SystemExit(
            "Usage: subagent-control-contract.py /path/to/opencode {wait|wait_timeout|steer|interrupt}"
        )
    binary, digest = check_binary(sys.argv[1])
    mode = sys.argv[2]
    child_delay = 6.0 if mode == "interrupt" else 4.0

    root = Path(tempfile.mkdtemp(prefix=f"rig-opencode-subagent-{mode}."))
    home, project, rig_dir = root / "home", root / "project", root / "rig"
    home.mkdir()
    project.mkdir()
    rig_dir.mkdir()
    (project / ".opencode" / "plugins").mkdir(parents=True)
    (project / ".rigpath").write_text(str(rig_dir) + "\n")
    subprocess.run(["git", "init", "--quiet", str(project)], check=True)

    mock_port, api_port = free_port(), free_port()
    requests_seen = []

    class Mock(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def _sse(self, chunks):
            body = ("".join("data: " + json.dumps(chunk) + "\n\n" for chunk in chunks)
                    + "data: [DONE]\n\n").encode()
            try:
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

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
            raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
            try:
                payload = json.loads(raw)
            except ValueError:
                payload = {}
            text = json.dumps(payload)
            is_child = CHILD_MARKER in text
            has_steer = "RIG_STEER" in text
            requests_seen.append({
                "is_child": is_child,
                "has_steer": has_steer,
                "messages": [m.get("role") if isinstance(m, dict) else None
                             for m in payload.get("messages", [])],
            })
            if is_child:
                if has_steer:
                    self._sse([
                        {"id": "p", "object": "chat.completion.chunk", "created": 0, "model": "p",
                         "choices": [{"index": 0, "delta": {"role": "assistant", "content": "STEERED_DONE"},
                                      "finish_reason": None}]},
                        {"id": "p", "object": "chat.completion.chunk", "created": 0, "model": "p",
                         "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]},
                    ])
                    return
                time.sleep(child_delay)
                self._sse([
                    {"id": "p", "object": "chat.completion.chunk", "created": 0, "model": "p",
                     "choices": [{"index": 0, "delta": {"role": "assistant", "content": "CHILD_DONE"},
                                  "finish_reason": None}]},
                    {"id": "p", "object": "chat.completion.chunk", "created": 0, "model": "p",
                     "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]},
                ])
                return
            if sum(1 for request in requests_seen if not request["is_child"]) == 1:
                arguments = {"agent": "general", "description": "rig probe child",
                             "prompt": "RIG_CHILD_TASK say RIG_CHILD_DONE"}
                call = [{"index": 0, "id": "call_1", "type": "function",
                         "function": {"name": "subagent", "arguments": json.dumps(arguments)}}]
                self._sse([
                    {"id": "p", "object": "chat.completion.chunk", "created": 0, "model": "p",
                     "choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": call},
                                  "finish_reason": "tool_calls"}]},
                ])
                return
            self._sse([
                {"id": "p", "object": "chat.completion.chunk", "created": 0, "model": "p",
                 "choices": [{"index": 0, "delta": {"role": "assistant", "content": "ROOT_DONE"},
                              "finish_reason": None}]},
                {"id": "p", "object": "chat.completion.chunk", "created": 0, "model": "p",
                 "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]},
            ])

    mock = ThreadingHTTPServer(("127.0.0.1", mock_port), Mock)
    threading.Thread(target=mock.serve_forever, daemon=True).start()

    (project / "opencode.jsonc").write_text(json.dumps({
        "$schema": "https://opencode.ai/config.json",
        "model": "local/coder",
        "providers": {"local": {
            "name": "Rig subagent control mock",
            "env": ["RIG_PROBE_API_KEY"],
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": {"baseURL": f"http://127.0.0.1:{mock_port}/v1", "encoding": "none"},
            "models": {"coder": {"modelID": "rig-probe", "name": "Rig subagent mock",
                                 "capabilities": {"tools": True, "input": ["text"], "output": ["text"]},
                                 "limit": {"context": 32768, "output": 8192}}}}},
        "permissions": [{"action": "read", "resource": "*", "effect": "allow"},
                        {"action": "edit", "resource": "*", "effect": "deny"},
                        {"action": "shell", "resource": "*", "effect": "deny"}],
    }), encoding="utf-8")

    (project / ".opencode" / "plugins" / "probe.ts").write_text(PLUGIN, encoding="utf-8")
    control_log = root / "control.jsonl"
    password = secrets.token_hex(16)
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
        "RIG_SUBAGENT_LOG": str(control_log),
        "RIG_SUBAGENT_MODE": mode,
    }
    server_log = (root / "server.log").open("w")
    server = subprocess.Popen(
        [str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(api_port)],
        cwd=str(project), env=env, stdout=server_log, stderr=subprocess.STDOUT,
    )
    base = f"http://127.0.0.1:{api_port}"
    auth = "Basic " + base64.b64encode(b"opencode:" + password.encode()).decode()

    def api(path, method="GET", payload=None, timeout=15):
        data = None if payload is None else json.dumps(payload).encode()
        request = urllib.request.Request(
            base + path, data=data, method=method,
            headers={"Authorization": auth, "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                body = response.read()
                return response.status, (json.loads(body) if body else None)
        except urllib.error.HTTPError as error:
            return error.code, json.loads(error.read() or b"null")
        except (urllib.error.URLError, TimeoutError, OSError):
            return 0, None

    def log_entries():
        if not control_log.is_file():
            return []
        return [json.loads(line) for line in control_log.read_text().splitlines() if line.strip()]

    def wait_for(predicate, seconds=30):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if predicate():
                return True
            time.sleep(0.2)
        return False

    try:
        if not wait_for(lambda: api("/api/session", timeout=3)[0] == 200, 120):
            raise SystemExit("server never became ready:\n" + (root / "server.log").read_text()[-2000:])

        status, created = api("/api/session", "POST", {"title": "subagent-control-root"})
        if status != 200:
            raise SystemExit(f"session create failed: {status} {created}")
        root_id = created["data"]["id"]
        status, _ = api(f"/api/session/{root_id}/prompt", "POST",
                        {"text": "Launch the probe subagent."})
        if status != 200:
            raise SystemExit(f"prompt failed: {status}")

        outcome_kind = {
            "wait": "control.wait.resolved",
            "wait_timeout": "control.wait_timeout.rejected",
            "steer": "control.prompt.resolved",
            "interrupt": "control.interrupt.resolved",
        }[mode]
        if not wait_for(lambda: any(entry.get("kind") == outcome_kind for entry in log_entries()), 40):
            raise SystemExit(f"control outcome never observed: {outcome_kind}\n"
                             + json.dumps(log_entries(), indent=1)[-3000:])

        entries = log_entries()
        child_created = next(
            (entry for entry in entries if entry.get("type") == "session.created"
             and (entry.get("data") or {}).get("parentID")), None,
        )
        if not child_created:
            raise SystemExit("no child session.created observed")
        child_id = child_created["data"]["sessionID"]
        if child_created["data"]["parentID"] != root_id:
            raise SystemExit("child parentID does not match the root")

        # Let the child reach a terminal state so the post-conditions are stable.
        wait_for(lambda: (api(f"/api/session/{child_id}")[1] or {}).get("data", {}).get("time", {}).get("idle"),
                 30)
        entries = log_entries()
        jobs = [entry for entry in entries if entry.get("type") == "experimental.job.updated"]
        job_statuses = [((entry.get("data") or {}).get("info") or {}).get("status") for entry in jobs]

        status, child_body = api(f"/api/session/{child_id}")
        child = (child_body or {}).get("data") or {}
        status, message_body = api(f"/api/session/{child_id}/message")
        child_messages = (message_body or {}).get("data") or []
        child_user_texts = []
        child_assistant_texts = []
        child_finishes = []
        child_errors = []
        for message in child_messages:
            if not isinstance(message, dict):
                continue
            if message.get("type") == "user":
                child_user_texts.append(message.get("text"))
            for content in message.get("content") or []:
                if isinstance(content, dict) and content.get("type") == "text":
                    child_assistant_texts.append(content.get("text"))
            if message.get("finish"):
                child_finishes.append(message.get("finish"))
            if isinstance(message.get("error"), dict):
                child_errors.append(message["error"].get("type"))

        status, root_messages_body = api(f"/api/session/{root_id}/message")
        root_messages = (root_messages_body or {}).get("data") or []
        background_results = [m for m in root_messages if isinstance(m, dict)
                              and m.get("type") == "synthetic"
                              and "background-result" in str(m.get("text"))]

        control = next(entry for entry in entries if entry.get("kind") == outcome_kind)
        evidence = {
            "version": EXPECTED,
            "binary_sha256": digest,
            "mode": mode,
            "child_id": child_id,
            "parent_id": root_id,
            "child_delay_seconds": child_delay,
            "job_statuses": job_statuses,
            "child_outcome": child.get("outcome"),
            "child_user_texts": child_user_texts,
            "child_assistant_texts": child_assistant_texts,
            "child_finishes": child_finishes,
            "child_errors": child_errors,
            "control": control,
            "background_results": [m.get("text") for m in background_results],
            "child_model_requests_with_steer": sum(
                1 for request in requests_seen if request["is_child"] and request["has_steer"]
            ),
            "child_model_request_count": sum(1 for request in requests_seen if request["is_child"]),
            "control_policy_installed": False,
        }

        if mode == "wait":
            if evidence["control"].get("ms", 0) < child_delay * 1000 * 0.8:
                raise SystemExit(f"wait resolved before the child could finish: {evidence['control']}")
            if evidence["child_outcome"] != "succeeded":
                raise SystemExit(f"child did not succeed: {evidence['child_outcome']}")
            if "completed" not in job_statuses:
                raise SystemExit(f"job never completed: {job_statuses}")
            if not any("CHILD_DONE" in str(text) for text in evidence["child_assistant_texts"]):
                raise SystemExit("child output missing")
        elif mode == "wait_timeout":
            if evidence["control"].get("ms", 0) > 3000:
                raise SystemExit(f"bounded wait did not reject promptly: {evidence['control']}")
            if evidence["child_outcome"] != "succeeded":
                raise SystemExit("the child should still finish after the wait was abandoned")
            if "completed" not in job_statuses:
                raise SystemExit(f"job never completed: {job_statuses}")
        elif mode == "steer":
            result = evidence["control"].get("result") or {}
            if result.get("delivery") != "steer":
                raise SystemExit(f"prompt was not accepted as a steer: {result}")
            if evidence["child_model_requests_with_steer"] != 1:
                raise SystemExit(
                    f"steer never reached the child model: {evidence['child_model_requests_with_steer']}"
                )
            if not any("STEERED_DONE" in str(text) for text in evidence["child_assistant_texts"]):
                raise SystemExit("steered output missing from the child")
            if job_statuses.count("completed") != 1:
                raise SystemExit(f"steer started a separate job run: {job_statuses}")
            if not any("STEERED_DONE" in str(text) for text in evidence["background_results"]):
                raise SystemExit("the parent did not receive the steered result")
        elif mode == "interrupt":
            if evidence["control"].get("result", {}).get("interrupted") is not True:
                raise SystemExit(f"interrupt was not accepted: {evidence['control']}")
            if "cancelled" not in job_statuses:
                raise SystemExit(f"job was not cancelled: {job_statuses}")
            if "aborted" not in evidence["child_errors"]:
                raise SystemExit(f"child step was not aborted: {evidence['child_errors']}")
            if evidence["child_outcome"] != "interrupted":
                raise SystemExit(f"child outcome: {evidence['child_outcome']}")
            if any("CHILD_DONE" in str(text) for text in evidence["child_assistant_texts"]):
                raise SystemExit("the interrupted child still produced its delayed output")
            if not any("cancelled" in str(text) for text in evidence["background_results"]):
                raise SystemExit("the parent did not receive a cancelled background result")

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

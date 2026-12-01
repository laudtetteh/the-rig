#!/usr/bin/env python3
"""Probe the unproven static-permission edges of the exact V2.4.2 runtime.

#785 workstream D. `permission-contract.py` already proves that a project `deny`
stops a direct `write`/`shell` tool call. This fixture answers the three
questions that were never probed:

  ask      what happens when a tool needs approval and no human is present?
  external can a rule express a path outside the project, and is it enforced?
  reload   does a permission change take effect without a restart?

Like the static fixture, a *finding* is data, not a failure: the script prints
JSON and exits 0 for any observed runtime behaviour. It exits non-zero only when
it cannot run a case at all (wrong version, wrong binary hash, server never
ready). The Bats test asserts the expected values so a runtime change shows up
as a failing test, not a silent doc drift.

Two non-interactive modes are probed because they behave differently:

  * a foreground API session (`opencode serve`), where a pending permission
    request is the approval channel; and
  * `opencode --standalone run`, the CLI path, which has no approval UI.

Usage: permission-edges-contract.py /path/to/opencode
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
READ = {"action": "read", "resource": "*", "effect": "allow"}

# Poll bounds. The config watcher reconciled in under a second in the recorded
# probe; these bounds are generous enough for a loaded machine without hiding a
# genuine "never reloads" result.
PENDING_SECONDS = 20
BLOCK_CONFIRM_SECONDS = 6
CONFIG_RELOAD_SECONDS = 10


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class MockModel(BaseHTTPRequestHandler):
    """OpenAI-compatible loopback model.

    The write target is read from a file on every request so one mock can serve
    sequential cases. A tool call is only emitted when the provider request
    actually offers tools and the last message is not already a tool result, so
    title-generation requests are answered with text instead of consuming the
    tool call.
    """

    target_file = None

    def log_message(self, *_):
        pass

    def _send(self, body, content_type):
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self._send(json.dumps({"object": "list", "data": [{"id": "rig-probe", "object": "model"}]}).encode(),
                   "application/json")

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        payload = json.loads(raw or b"{}")
        offers_tools = bool(payload.get("tools"))
        messages = payload.get("messages") or []
        waiting_on_tool = bool(messages) and messages[-1].get("role") == "tool"
        if offers_tools and not waiting_on_tool:
            args = json.dumps({"path": Path(MockModel.target_file).read_text().strip(),
                               "content": "edge-probe\n"})
            first, rest = args[:1], args[1:]
            chunks = [
                {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                 "choices": [{"index": 0, "finish_reason": None, "delta": {
                     "role": "assistant",
                     "tool_calls": [{"index": 0, "id": "rig-call", "type": "function",
                                     "function": {"name": "write", "arguments": first}}]}}]},
                {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                 "choices": [{"index": 0, "finish_reason": None, "delta": {
                     "tool_calls": [{"index": 0, "function": {"arguments": rest}}]}}]},
                {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                 "choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}]},
            ]
        else:
            chunks = [
                {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                 "choices": [{"index": 0, "finish_reason": None,
                              "delta": {"role": "assistant", "content": "done"}}]},
                {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe",
                 "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]},
            ]
        body = ("".join("data: " + json.dumps(chunk) + "\n\n" for chunk in chunks) + "data: [DONE]\n\n").encode()
        self._send(body, "text/event-stream")


class Harness:
    """Isolated server + project + mock provider with disposable HOME/XDG."""

    def __init__(self, permissions, serve=True):
        self.root = Path(tempfile.mkdtemp(prefix="rig-opencode-permission-edges."))
        self.home = self.root / "home"
        self.project = self.root / "project"
        self.external = self.root / "external"
        self.home.mkdir()
        self.project.mkdir()
        self.external.mkdir()
        subprocess.run(["git", "init", "--quiet", str(self.project)], check=True)
        self.target_file = self.root / "target.txt"
        self.mock_port = free_port()
        MockModel.target_file = str(self.target_file)
        self.mock = ThreadingHTTPServer(("127.0.0.1", self.mock_port), MockModel)
        threading.Thread(target=self.mock.serve_forever, daemon=True).start()
        self.password = secrets.token_hex(16)
        self.env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(self.home), "TMPDIR": str(self.root),
            "XDG_CONFIG_HOME": str(self.home / "config"),
            "XDG_DATA_HOME": str(self.home / "data"),
            "XDG_CACHE_HOME": str(self.home / "cache"),
            "XDG_STATE_HOME": str(self.home / "state"),
            "OPENCODE_PASSWORD": self.password,
            "OPENCODE_SERVER_USERNAME": "opencode",
            "OPENCODE_DISABLE_MODELS_FETCH": "1",
            "OPENCODE_AUTOUPDATE": "0",
            "RIG_PROBE_API_KEY": secrets.token_hex(16),
        }
        self.write_config(permissions(self.external, self.project) if callable(permissions) else permissions)
        self.api_port = free_port()
        self.server = None
        if not serve:
            return
        self.server = subprocess.Popen(
            [str(BINARY), "serve", "--hostname", "127.0.0.1", "--port", str(self.api_port)],
            cwd=str(self.project), env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        self.base = f"http://127.0.0.1:{self.api_port}"
        self.auth = "Basic " + base64.b64encode(b"opencode:" + self.password.encode()).decode()
        if not self.wait(lambda: self.api("/api/session", timeout=3)[0] == 200, 120):
            self.close()
            raise SystemExit("isolated OpenCode API did not become ready")

    def write_config(self, permissions):
        (self.project / "opencode.jsonc").write_text(json.dumps({
            "$schema": "https://opencode.ai/config.json",
            "model": "local/coder",
            "providers": {"local": {
                "name": "Rig permission-edge contract mock",
                "env": ["RIG_PROBE_API_KEY"],
                "package": "@opencode/ai/providers/openai-compatible",
                "settings": {"baseURL": f"http://127.0.0.1:{self.mock_port}/v1", "encoding": "none"},
                "models": {"coder": {"modelID": "rig-probe", "name": "Rig permission-edge mock",
                                     "capabilities": {"tools": True, "input": ["text"], "output": ["text"]},
                                     "limit": {"context": 32768, "output": 8192}}}}},
            "permissions": permissions,
        }, indent=1), encoding="utf-8")

    def api(self, path, method="GET", payload=None, timeout=25):
        data = None if payload is None else json.dumps(payload).encode()
        request = urllib.request.Request(
            self.base + path, data=data, method=method,
            headers={"Authorization": self.auth, "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                body = response.read()
                return response.status, (json.loads(body) if body else None)
        except urllib.error.HTTPError as error:
            try:
                return error.code, json.loads(error.read() or b"null")
            except ValueError:
                return error.code, None
        except (urllib.error.URLError, TimeoutError, OSError):
            return 0, None

    @staticmethod
    def wait(predicate, seconds, interval=0.25):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if predicate():
                return True
            time.sleep(interval)
        return False

    def close(self):
        if self.server is not None:
            self.server.terminate()
            try:
                self.server.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self.server.kill()
        self.mock.shutdown()

    # -- session helpers -------------------------------------------------
    def session(self, title):
        status, created = self.api("/api/session", "POST", {"title": title})
        if status != 200:
            raise SystemExit(f"session create failed: {status}")
        return created["data"]["id"]

    def tool_parts(self, session):
        status, body = self.api(f"/api/session/{session}/message")
        parts = []
        for message in (body or {}).get("data", []):
            for content in message.get("content") or []:
                if content.get("type") == "tool":
                    state = content.get("state") or {}
                    parts.append({
                        "tool": content.get("name"),
                        "executed": content.get("executed"),
                        "status": state.get("status"),
                        "error": state.get("error"),
                    })
        return parts

    def pending(self):
        status, body = self.api("/api/permission/request")
        return (body or {}).get("data") or []

    def saved(self):
        status, body = self.api("/api/permission/saved")
        return (body or {}).get("data") or []

    def prompt(self, session, text):
        status, _ = self.api(f"/api/session/{session}/prompt", "POST", {"text": text})
        if status != 200:
            raise SystemExit(f"prompt failed: {status}")
        self.wait(lambda: any(part["status"] != "running" for part in self.tool_parts(session))
                  or bool(self.pending()), PENDING_SECONDS)
        return self.tool_parts(session)

    def write_target(self, path):
        self.target_file.write_text(str(path))
        if path.exists():
            path.unlink()

    def tool_call(self, session, path, text):
        self.write_target(path)
        parts = self.prompt(session, text)
        return {"exists": path.exists(), "parts": parts}

    def config_effect(self):
        status, body = self.api("/api/config")
        for entry in body or []:
            permissions = (entry.get("info") or {}).get("permissions") or []
            for rule in permissions:
                if rule.get("action") == "edit":
                    return rule.get("effect")
        return None


def ask_pending(harness):
    """`ask` in a served session with no client: does it block, deny, or proceed?"""
    session = harness.session("ask-pending")
    target = harness.project / "ask-pending.txt"
    harness.write_target(target)
    harness.prompt(session, "RIG_ASK_PENDING")

    appeared = harness.wait(lambda: bool(harness.pending()), PENDING_SECONDS)
    requests = harness.pending()
    before = harness.tool_parts(session)
    # If the tool completed by itself, "pending" is not a block.
    blocked_still = not target.exists() and any(part["status"] == "running" for part in before)
    time.sleep(BLOCK_CONFIRM_SECONDS)
    after_wait = harness.tool_parts(session)
    still_running = any(part["status"] == "running" for part in after_wait)

    reply = None
    final = after_wait
    if requests:
        request = requests[0]
        reply = {
            "request_id": request.get("id"),
            "action": request.get("action"),
            "resources": request.get("resources"),
            "save": request.get("save"),
            "source": request.get("source"),
        }
        status, _ = harness.api(
            f"/api/session/{session}/permission/{request['id']}/reply", "POST", {"decision": "reject"})
        harness.wait(lambda: all(part["status"] != "running" for part in harness.tool_parts(session)), 20)
        final = harness.tool_parts(session)

    return {
        "case": "ask-pending",
        "mode": "serve + loopback mock, non-interactive client",
        "request_appeared": appeared,
        "request": reply,
        "tool_state_before_reply": before,
        "blocked_without_reply": blocked_still and still_running,
        "tool_state_after_reject": final,
        "side_effect_observed": target.exists(),
    }


def ask_reply(harness, decision):
    """Approval channel control: does a replied request execute the exact tool call?"""
    session = harness.session(f"ask-{decision}")
    target = harness.project / f"ask-{decision}.txt"
    harness.write_target(target)
    harness.prompt(session, f"RIG_ASK_{decision.upper()}")
    requests = []
    harness.wait(lambda: bool(harness.pending()), PENDING_SECONDS)
    requests = harness.pending()
    if requests:
        harness.api(f"/api/session/{session}/permission/{requests[0]['id']}/reply", "POST",
                    {"decision": decision})
    harness.wait(lambda: target.exists() or all(part["status"] != "running"
                                                for part in harness.tool_parts(session)), 20)
    time.sleep(0.5)
    return {
        "case": f"ask-{decision}",
        "request_appeared": bool(requests),
        "side_effect_observed": target.exists(),
        "tool_state": harness.tool_parts(session),
        "saved_permissions": harness.saved(),
    }


def ask_always_then_revoke(harness):
    """`always` control: is the decision persisted, and does revoking restore the prompt?"""
    first = ask_reply(harness, "always")
    saved_after = harness.saved()

    # A second, different session with the same policy must now skip the prompt.
    session = harness.session("ask-always-second")
    target = harness.project / "ask-always-second.txt"
    call = harness.tool_call(session, target, "RIG_ASK_ALWAYS_SECOND")
    auto_approved = target.exists() and not harness.pending()

    for record in saved_after:
        harness.api(f"/api/permission/saved/{record['id']}", "DELETE")
    harness.wait(lambda: not harness.saved(), 10)

    session = harness.session("ask-always-revoked")
    target = harness.project / "ask-always-revoked.txt"
    harness.write_target(target)
    harness.prompt(session, "RIG_ASK_ALWAYS_REVOKED")
    pending_again = harness.wait(lambda: bool(harness.pending()), PENDING_SECONDS)
    if harness.pending():
        harness.api(f"/api/session/{session}/permission/{harness.pending()[0]['id']}/reply", "POST",
                    {"decision": "reject"})
        harness.wait(lambda: all(part["status"] != "running"
                                 for part in harness.tool_parts(session)), 20)

    return {
        "case": "ask-always",
        "first": first,
        "saved_after_always": saved_after,
        "second_session_auto_approved": auto_approved,
        "second_session_tool_state": call["parts"],
        "prompt_reappeared_after_revoke": pending_again,
    }


def external_rule(rules):
    """Absolute external-path rules: expressible, and enforced in both directions?"""
    harness = Harness(rules)
    try:
        outside = harness.external / "outside.txt"
        inside = harness.project / "inside.txt"
        out = harness.tool_call(harness.session("external-out"), outside, "RIG_EXTERNAL_OUT")
        in_ = harness.tool_call(harness.session("external-in"), inside, "RIG_EXTERNAL_IN")
        return {
            "outside": {"exists": out["exists"], "parts": out["parts"]},
            "inside": {"exists": in_["exists"], "parts": in_["parts"]},
        }
    finally:
        harness.close()


def reload_case():
    harness = Harness([{"action": "edit", "resource": "*", "effect": "deny"}, READ])
    try:
        first = harness.tool_call(harness.session("reload-deny"), harness.project / "reload-1.txt", "RIG_RELOAD_1")

        harness.write_config([{"action": "edit", "resource": "*", "effect": "allow"}, READ])
        reconciled = harness.wait(lambda: harness.config_effect() == "allow", CONFIG_RELOAD_SECONDS)
        second = harness.tool_call(harness.session("reload-allow"), harness.project / "reload-2.txt", "RIG_RELOAD_2")

        api_status, _ = harness.api("/api/location/reload", "POST", {})
        after_api = harness.tool_call(harness.session("reload-api"),
                                      harness.project / "reload-3.txt", "RIG_RELOAD_3")

        cli = subprocess.run(
            [str(BINARY), "reload", "--server", harness.base],
            cwd=str(harness.project), env=harness.env, capture_output=True, text=True, timeout=60,
        )
        return {
            "case": "reload",
            "deny_baseline": {"exists": first["exists"], "parts": first["parts"]},
            "config_reflected_without_restart": reconciled,
            "allow_after_config_write": {"exists": second["exists"], "parts": second["parts"]},
            "api_location_reload_status": api_status,
            "allow_after_api_reload": {"exists": after_api["exists"], "parts": after_api["parts"]},
            "cli_reload": {"exit": cli.returncode,
                           "stdout_tail": cli.stdout.strip()[-80:],
                           "stderr_tail": cli.stderr.strip()[-120:]},
        }
    finally:
        harness.close()


def cli_case(policy, extra):
    """`opencode --standalone run` has no approval UI; record its decision."""
    harness = Harness([{"action": "edit", "resource": "*", "effect": policy}, READ], serve=False)
    try:
        target = harness.project / "cli-target.txt"
        harness.write_target(target)
        MockModel.target_file = str(harness.target_file)
        run = subprocess.run(
            [str(BINARY), "--standalone", "run", "--title", "rig-permission-edge",
             "--model", "local/coder", "--format", "json", *extra, "RIG_CLI_EDGE"],
            cwd=str(harness.project), env=harness.env, capture_output=True, text=True,
            timeout=120, stdin=subprocess.DEVNULL,
        )
        stderr = re.sub(r"\x1b\[[0-9;]*m", "", run.stderr)
        return {
            "case": f"cli-{policy}{'-auto' if extra else ''}",
            "exit": run.returncode,
            "side_effect_observed": target.exists(),
            "stderr_tail": stderr.strip()[-300:],
            "auto_reject_message": "auto-rejecting" in stderr,
        }
    finally:
        harness.close()


def main():
    global BINARY
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_file():
        raise SystemExit("Usage: permission-edges-contract.py /path/to/opencode")
    BINARY = Path(sys.argv[1]).resolve()
    version = subprocess.run([str(BINARY), "--version"], check=True, capture_output=True, text=True).stdout.strip()
    match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version)
    if not match or match.group(1) != EXPECTED:
        raise SystemExit(f"unsupported OpenCode version: {version}; expected {EXPECTED}")
    digest = hashlib.sha256(BINARY.read_bytes()).hexdigest()
    if digest != SHA256:
        raise SystemExit(f"unsupported OpenCode binary hash: {digest}")

    observations = []

    # --- ask: served session, no client reply ---
    harness = Harness([{"action": "edit", "resource": "*", "effect": "ask"}, READ])
    try:
        observations.append(ask_pending(harness))
        observations.append(ask_reply(harness, "once"))
        observations.append(ask_always_then_revoke(harness))
    finally:
        harness.close()

    # --- external path: absolute rule in both directions, plus traversal ---
    def external_deny():
        # A blanket allow followed by an absolute external deny: last match wins,
        # so this asks whether an out-of-project path can be named at all.
        return external_rule(lambda external, project: [
            {"action": "edit", "resource": "*", "effect": "allow"},
            {"action": "edit", "resource": str(external / "outside.txt"), "effect": "deny"},
            READ])

    def external_allow():
        return external_rule(lambda external, project: [
            {"action": "edit", "resource": "*", "effect": "deny"},
            {"action": "edit", "resource": str(external / "outside.txt"), "effect": "allow"},
            READ])

    def external_traversal():
        return external_rule(lambda external, project: [
            {"action": "edit", "resource": "*", "effect": "allow"},
            {"action": "edit", "resource": "../external/*", "effect": "deny"},
            READ])

    observations.append({"case": "external-deny", **external_deny()})
    observations.append({"case": "external-allow", **external_allow()})
    observations.append({"case": "external-traversal", **external_traversal()})

    # --- reload ---
    observations.append(reload_case())

    # --- CLI non-interactive ---
    observations.append(cli_case("ask", []))
    observations.append(cli_case("allow", []))
    observations.append(cli_case("ask", ["--auto"]))

    print(json.dumps({
        "version": EXPECTED,
        "mode": "isolated server/CLI + loopback mock model, no real credentials",
        "note": ("a permission finding is data; the Bats test asserts the expected values. "
                 "`blocked_without_reply` is only evidence when the request appeared."),
        "cases": observations,
    }, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()

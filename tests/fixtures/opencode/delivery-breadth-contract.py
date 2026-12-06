#!/usr/bin/env python3
"""Probe the two delivery-breadth surfaces never exercised for V2.4.2.

#785 workstream E:

  global  is an OpenCode global tier meaningful, and would the Rig's current
          global layer (~/.claude) reach it?
  tui     do TUI sessions expose the same plugin hooks and native session
          identity as the standalone CLI?

Both answers are recorded as data. The Bats test asserts the expected values, so
a runtime change fails a test instead of silently invalidating the docs.

Isolation: disposable HOME/XDG roots, a fresh git project, a loopback mock model,
and a runtime-generated password. No real credentials and no machine-wide
OpenCode configuration are read.

Mode note: a plugin loads in whichever process runs the agent from the project
directory — `opencode serve` with a project cwd, `--standalone run`, and the
TUI. What failed in an earlier probe was a managed/background service started
without a project location, where the plugin loaded with
`ctx.location.directory` undefined. The global plugin and global instruction
probes therefore use `opencode --standalone run`; the global command and skill
probes use the served API with the project cwd, which is the route the
invocation fixture already proves.

Usage: delivery-breadth-contract.py /path/to/opencode
"""

import base64
import hashlib
import json
import os
import pty
import re
import secrets
import select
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

# #897 delivery: the shipped lifecycle adapter injects at most one catalog tip
# through the mutation-proven `context.system` array. The marker is the fixed
# catalog prefix, so a probe cannot accidentally match unrelated prompt text.
TIP_MARKER = "Rig tip ("
TIP_MARKER_INVOCATION = "Run /rig-debug"
REPO_ROOT = Path(__file__).resolve().parents[3]
TIP_FILES = (
    ("templates/project/.opencode/plugins/rig-lifecycle.ts", ".opencode/plugins/rig-lifecycle.ts"),
    ("templates/project/.opencode/rig-lifecycle/core.mjs", ".opencode/rig-lifecycle/core.mjs"),
    ("templates/project/.rig/contextual-tips.sh", ".rig/contextual-tips.sh"),
)

GLOBAL_AGENTS_MARKER = "RIG_GLOBAL_AGENTS_MARKER"
GLOBAL_COMMAND_MARKER = "RIG_GLOBAL_COMMAND_MARKER"
GLOBAL_SKILL_MARKER = "RIG_GLOBAL_SKILL_MARKER"
LEGACY_AGENTS_MARKER = "RIG_LEGACY_GLOBAL_AGENTS_MARKER"
LEGACY_SKILL_MARKER = "RIG_LEGACY_GLOBAL_SKILL_MARKER"


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class MockModel(BaseHTTPRequestHandler):
    """OpenAI-compatible loopback model with optional tool-call behaviour."""

    tool_mode = False
    target_file = None
    record_file = None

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
        if MockModel.record_file:
            with open(MockModel.record_file, "ab") as handle:
                handle.write(raw + b"\n")
        payload = json.loads(raw or b"{}")
        messages = payload.get("messages") or []
        waiting_on_tool = bool(messages) and messages[-1].get("role") == "tool"
        if MockModel.tool_mode and payload.get("tools") and not waiting_on_tool:
            args = json.dumps({"path": Path(MockModel.target_file).read_text().strip(),
                               "content": "tui-probe\n"})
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


class Layout:
    """Disposable HOME/XDG roots, a global OpenCode config root, and a project."""

    def __init__(self, tool_mode=False):
        self.root = Path(tempfile.mkdtemp(prefix="rig-opencode-delivery-breadth."))
        self.home = self.root / "home"
        self.project = self.root / "project"
        self.global_root = self.home / "config" / "opencode"
        self.legacy_root = self.home / ".claude"
        for path in (self.home, self.project, self.global_root, self.legacy_root):
            path.mkdir(parents=True, exist_ok=True)
        (self.global_root / "commands").mkdir()
        (self.global_root / "skills" / "rig-global-probe").mkdir(parents=True)
        (self.global_root / "plugins").mkdir()
        (self.legacy_root / "skills" / "rig-legacy-probe").mkdir(parents=True)
        subprocess.run(["git", "init", "--quiet", str(self.project)], check=True)

        self.target_file = self.root / "target.txt"
        self.record_file = self.root / "requests.jsonl"
        self.plugin_log = self.root / "plugin.jsonl"
        MockModel.tool_mode = tool_mode
        MockModel.target_file = str(self.target_file)
        MockModel.record_file = str(self.record_file)
        self.mock_port = free_port()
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
            "RIG_DELIVERY_PLUGIN_LOG": str(self.plugin_log),
            "TERM": "xterm-256color",
        }
        self.write_global_config()

    def write_global_config(self):
        (self.global_root / "opencode.jsonc").write_text(json.dumps({
            "$schema": "https://opencode.ai/config.json",
            "model": "local/coder",
            "providers": {"local": {
                "name": "Rig delivery-breadth contract mock",
                "env": ["RIG_PROBE_API_KEY"],
                "package": "@opencode/ai/providers/openai-compatible",
                "settings": {"baseURL": f"http://127.0.0.1:{self.mock_port}/v1", "encoding": "none"},
                "models": {"coder": {"modelID": "rig-probe", "name": "Rig delivery-breadth mock",
                                     "capabilities": {"tools": True, "input": ["text"], "output": ["text"]},
                                     "limit": {"context": 32768, "output": 8192}}}}},
            "permissions": [{"action": "*", "resource": "*", "effect": "allow"}],
        }, indent=1), encoding="utf-8")
        (self.global_root / "commands" / "rig-global-cmd.md").write_text(
            f"---\ndescription: global command probe\n---\n{GLOBAL_COMMAND_MARKER}\n", encoding="utf-8")
        (self.global_root / "skills" / "rig-global-probe" / "SKILL.md").write_text(
            f"---\nname: rig-global-probe\ndescription: global skill probe\n---\n{GLOBAL_SKILL_MARKER}\n",
            encoding="utf-8")
        (self.global_root / "AGENTS.md").write_text(GLOBAL_AGENTS_MARKER + "\n", encoding="utf-8")
        (self.global_root / "plugins" / "global-probe.ts").write_text(
            'import { appendFileSync } from "node:fs"\n'
            'const log = (o: unknown) => { try { appendFileSync(process.env.RIG_DELIVERY_PLUGIN_LOG!, '
            'JSON.stringify(o) + "\\n") } catch {} }\n'
            'export default { id: "global-probe", async setup(ctx: any) { '
            'log({ kind: "setup", which: "global", version: ctx?.app?.version }) } }\n',
            encoding="utf-8")
        # The Rig's current global layer writes here. OpenCode reads the skills
        # from it but not `CLAUDE.md`, so this fixture proves partial visibility
        # rather than invisibility.
        (self.legacy_root / "CLAUDE.md").write_text(LEGACY_AGENTS_MARKER + "\n", encoding="utf-8")
        (self.legacy_root / "skills" / "rig-legacy-probe" / "SKILL.md").write_text(
            f"---\nname: rig-legacy-probe\ndescription: legacy global skill probe\n---\n{LEGACY_SKILL_MARKER}\n",
            encoding="utf-8")

    def close(self):
        self.mock.shutdown()


def requests_text(layout):
    return layout.record_file.read_text() if layout.record_file.exists() else ""


def run_global_cli(layout):
    """Global plugin + global AGENTS.md in the CLI process that runs the agent."""
    run = subprocess.run(
        [str(BINARY), "--standalone", "run", "--auto", "--title", "rig-global-probe",
         "--model", "local/coder", "--format", "json", "RIG_GLOBAL_PROBE"],
        cwd=str(layout.project), env=layout.env, capture_output=True, text=True,
        timeout=120, stdin=subprocess.DEVNULL,
    )
    log = layout.plugin_log.read_text() if layout.plugin_log.exists() else ""
    bodies = requests_text(layout)
    return {
        "exit": run.returncode,
        "model_requests": len(bodies.splitlines()),
        "global_plugin_loaded": '"which":"global"' in log.replace(" ", ""),
        "global_plugin_versions": [entry.get("version") for entry in
                                   (json.loads(line) for line in log.splitlines() if line.strip())],
        "global_agents_in_prompt": bodies.count(GLOBAL_AGENTS_MARKER),
        "legacy_global_agents_in_prompt": bodies.count(LEGACY_AGENTS_MARKER),
        "stderr_tail": re.sub(r"\x1b\[[0-9;]*m", "", run.stderr).strip()[-200:],
    }


class Served:
    def __init__(self, layout):
        self.layout = layout
        self.port = free_port()
        self.server = subprocess.Popen(
            [str(BINARY), "serve", "--hostname", "127.0.0.1", "--port", str(self.port)],
            cwd=str(layout.project), env=layout.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        self.base = f"http://127.0.0.1:{self.port}"
        self.auth = "Basic " + base64.b64encode(b"opencode:" + layout.password.encode()).decode()
        deadline = time.time() + 120
        while time.time() < deadline:
            if self.api("/api/session", timeout=3)[0] == 200:
                return
            time.sleep(0.25)
        self.close()
        raise SystemExit("isolated OpenCode API did not become ready")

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

    def close(self):
        self.server.terminate()
        try:
            self.server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.server.kill()


def run_global_discovery(layout):
    """Global config roots, global command invocation, and global skill loading."""
    served = Served(layout)
    try:
        status, config = served.api("/api/config")
        entries = config or []
        global_documents = [entry for entry in entries
                            if entry.get("type") == "document"
                            and str(entry.get("path", "")).startswith(str(layout.global_root))]
        global_directories = [entry for entry in entries
                              if entry.get("type") == "directory"
                              and str(entry.get("path", "")).startswith(str(layout.global_root))]

        status, created = served.api("/api/session", "POST", {"title": "global-probe"})
        session = created["data"]["id"]
        command_status, _ = served.api(f"/api/session/{session}/command", "POST",
                                       {"name": "rig-global-cmd", "text": "ARG"})
        skill_status, _ = served.api(f"/api/experimental/session/{session}/skill", "POST",
                                     {"id": "rig-global-probe"})
        legacy_skill_status, _ = served.api(f"/api/experimental/session/{session}/skill", "POST",
                                            {"id": "rig-legacy-probe"})
        # Control: an id that exists nowhere must not be accepted, or the two
        # statuses above would only prove the endpoint echoes any id.
        missing_skill_status, _ = served.api(f"/api/experimental/session/{session}/skill", "POST",
                                             {"id": "rig-missing-probe"})
        status, messages = served.api(f"/api/session/{session}/message")
        body = json.dumps(messages or {})
        return {
            "config_document_paths": [entry.get("path") for entry in global_documents],
            "config_directory_paths": [entry.get("path") for entry in global_directories],
            "global_command_status": command_status,
            "global_command_marker_persisted": GLOBAL_COMMAND_MARKER in body,
            "global_skill_status": skill_status,
            "global_skill_marker_persisted": GLOBAL_SKILL_MARKER in body,
            "legacy_skill_status": legacy_skill_status,
            "legacy_skill_marker_persisted": LEGACY_SKILL_MARKER in body,
            "missing_skill_status": missing_skill_status,
        }
    finally:
        served.close()


TUI_PLUGIN = r'''
import { appendFileSync } from "node:fs"
const log = (o: unknown) => { try { appendFileSync(process.env.RIG_TUI_LOG!, JSON.stringify(o) + "\n") } catch {} }
export default {
  id: "tui-probe",
  async setup(ctx: any) {
    log({ kind: "setup", version: ctx?.app?.version })
    for (const name of ["prompt", "context", "title"]) {
      try { await ctx.session.hook(name as any, (ev: any) => log({ kind: "hook", name, sessionID: ev?.sessionID })) }
      catch (e) { log({ kind: "hook_err", name, error: String(e) }) }
    }
    try { await ctx.tool.hook("execute.before", (ev: any) => log({ kind: "execute_before", tool: ev?.tool, sessionID: ev?.sessionID })) }
    catch (e) { log({ kind: "execute_before_err", error: String(e) }) }
  },
}
'''


def run_tui(layout):
    """TUI session hooks and identity, driven through a PTY."""
    # Keep this case about project plugins only: remove the global probe files
    # written by Layout so their setup records cannot be mistaken for the TUI's.
    for probe in (layout.global_root / "plugins" / "global-probe.ts",
                  layout.global_root / "AGENTS.md",
                  layout.global_root / "commands" / "rig-global-cmd.md"):
        if probe.exists():
            probe.unlink()
    (layout.project / ".opencode" / "plugins").mkdir(parents=True, exist_ok=True)
    (layout.project / ".opencode" / "plugins" / "tui-probe.ts").write_text(TUI_PLUGIN, encoding="utf-8")
    (layout.project / "opencode.jsonc").write_text(json.dumps({
        "$schema": "https://opencode.ai/config.json",
        "model": "local/coder",
        "permissions": [{"action": "*", "resource": "*", "effect": "allow"}],
    }, indent=1), encoding="utf-8")
    target = layout.project / "tui-target.txt"
    layout.target_file.write_text(str(target))
    if target.exists():
        target.unlink()
    env = dict(layout.env, RIG_TUI_LOG=str(layout.plugin_log))
    if layout.plugin_log.exists():
        layout.plugin_log.unlink()

    master, slave = pty.openpty()
    process = subprocess.Popen([str(BINARY), "--standalone"], cwd=str(layout.project), env=env,
                               stdin=slave, stdout=slave, stderr=slave, close_fds=True)
    os.close(slave)
    screen = b""

    def drain(seconds):
        nonlocal screen
        deadline = time.time() + seconds
        while time.time() < deadline:
            readable, _, _ = select.select([master], [], [], 0.2)
            if not readable:
                continue
            try:
                chunk = os.read(master, 65536)
            except OSError:
                return
            if not chunk:
                return
            screen += chunk

    try:
        # Wait for the TUI process to load the project plugin before typing, so
        # a slow start cannot drop the prompt. The setup record is the proof the
        # plugin is live, not just that the process spawned.
        startup_deadline = time.time() + 90
        while time.time() < startup_deadline and not layout.plugin_log.exists():
            drain(1)
        drain(2)
        os.write(master, b"write a file")
        time.sleep(1)
        os.write(master, b"\r")
        deadline = time.time() + 60
        while time.time() < deadline and not target.exists():
            drain(1)
        drain(2)
    finally:
        try:
            os.write(master, b"\x03")
        except OSError:
            pass
        time.sleep(1)
        if process.poll() is None:
            process.kill()
        os.close(master)

    entries = []
    if layout.plugin_log.exists():
        entries = [json.loads(line) for line in layout.plugin_log.read_text().splitlines() if line.strip()]
    setup = next((entry for entry in entries if entry.get("kind") == "setup"), {})
    prompt = next((entry for entry in entries if entry.get("kind") == "hook" and entry.get("name") == "prompt"), {})
    execute = next((entry for entry in entries if entry.get("kind") == "execute_before"), {})
    return {
        "setup_version": setup.get("version"),
        "hooks_fired": sorted({entry.get("name") for entry in entries if entry.get("kind") == "hook"}),
        "prompt_session_id": prompt.get("sessionID"),
        "prompt_session_id_is_native": bool(prompt.get("sessionID") and SES_RE.match(prompt["sessionID"])),
        "execute_before_tool": execute.get("tool"),
        "execute_before_matches_prompt": bool(execute.get("sessionID") and execute.get("sessionID") == prompt.get("sessionID")),
        "tool_side_effect_observed": target.exists(),
        "screen_tail": re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", screen.decode("utf-8", "replace"))[-160:],
    }


def run_tips(layout, with_evidence):
    """#897: one catalog tip reaches the model request through `context.system`.

    The real shipped adapter and the real project catalog are copied into the
    fixture project, so this measures delivery, not a probe plugin. The mock
    calls one tool, which forces a second model request. The tip appears in
    exactly one request, and never appears without qualifying local evidence.

    This count proves delivery and non-duplication. It does **not** prove the
    adapter's in-process once-only guard: the second request's context payload
    is rejected by the observer's own validation (a tool-result message lacks
    the proven id/role shape), so the guard is covered by the non-live unit
    test in tests/test_opencode_lifecycle_consumer.bats.
    """
    for probe in (layout.global_root / "plugins" / "global-probe.ts",
                  layout.global_root / "AGENTS.md",
                  layout.global_root / "commands" / "rig-global-cmd.md"):
        if probe.exists():
            probe.unlink()
    for source, relative in TIP_FILES:
        destination = layout.project / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes((REPO_ROOT / source).read_bytes())
    (layout.project / "opencode.jsonc").write_text(json.dumps({
        "$schema": "https://opencode.ai/config.json",
        "model": "local/coder",
        "permissions": [{"action": "*", "resource": "*", "effect": "allow"}],
    }, indent=1), encoding="utf-8")

    memory = layout.project / ".rig" / "memory"
    memory.mkdir(parents=True, exist_ok=True)
    if with_evidence:
        # The highest-priority catalog row: a recorded failure in ERRORS.md.
        (memory / "ERRORS.md").write_text("## [2026-12-05] — fixture failure\n", encoding="utf-8")
    # Only rig-debug is installed, so every other catalog row is suppressed as
    # unavailable and the negative case cannot select a different tip.
    (layout.project / ".opencode" / "commands").mkdir(parents=True, exist_ok=True)
    (layout.project / ".opencode" / "commands" / "rig-debug.md").write_text(
        "---\ndescription: tips probe\n---\nprobe\n", encoding="utf-8")

    target = layout.project / "tip-target.txt"
    layout.target_file.write_text(str(target))
    if target.exists():
        target.unlink()
    if layout.plugin_log.exists():
        layout.plugin_log.unlink()
    run = subprocess.run(
        [str(BINARY), "--standalone", "run", "--auto", "--title", "rig-tips-probe",
         "--model", "local/coder", "--format", "json", "RIG_TIPS_PROBE"],
        cwd=str(layout.project), env=layout.env, capture_output=True, text=True,
        timeout=180, stdin=subprocess.DEVNULL,
    )
    bodies = requests_text(layout)
    per_request = [line.count(TIP_MARKER) for line in bodies.splitlines() if line.strip()]
    lifecycle = memory / "opencode-lifecycle.jsonl"
    records = []
    if lifecycle.exists():
        records = [json.loads(line) for line in lifecycle.read_text().splitlines() if line.strip()]
    return {
        "exit": run.returncode,
        "model_requests": len(per_request),
        "tip_marker_occurrences": sum(per_request),
        "per_request_counts": per_request,
        "invocation_rendered": TIP_MARKER_INVOCATION in bodies,
        "tip_injected_records": sum(1 for record in records if record.get("kind") == "tip.injected"),
        "tool_side_effect_observed": target.exists(),
        "stderr_tail": re.sub(r"\x1b\[[0-9;]*m", "", run.stderr).strip()[-200:],
    }


def main():
    global BINARY
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_file():
        raise SystemExit("Usage: delivery-breadth-contract.py /path/to/opencode")
    BINARY = Path(sys.argv[1]).resolve()
    version = subprocess.run([str(BINARY), "--version"], check=True, capture_output=True, text=True).stdout.strip()
    match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version)
    if not match or match.group(1) != EXPECTED:
        raise SystemExit(f"unsupported OpenCode version: {version}; expected {EXPECTED}")
    digest = hashlib.sha256(BINARY.read_bytes()).hexdigest()
    if digest != SHA256:
        raise SystemExit(f"unsupported OpenCode binary hash: {digest}")

    global_layout = Layout(tool_mode=False)
    try:
        global_cli = run_global_cli(global_layout)
        global_discovery = run_global_discovery(global_layout)
    finally:
        global_layout.close()

    tui_layout = Layout(tool_mode=True)
    try:
        tui = run_tui(tui_layout)
    finally:
        tui_layout.close()

    tips_evidence_layout = Layout(tool_mode=True)
    try:
        tips_with_evidence = run_tips(tips_evidence_layout, with_evidence=True)
    finally:
        tips_evidence_layout.close()

    tips_control_layout = Layout(tool_mode=True)
    try:
        tips_without_evidence = run_tips(tips_control_layout, with_evidence=False)
    finally:
        tips_control_layout.close()

    print(json.dumps({
        "version": EXPECTED,
        "mode": "isolated global config root + standalone CLI/served API + PTY TUI, loopback mock",
        "global": {"cli": global_cli, "discovery": global_discovery},
        "tui": tui,
        "tips": {"with_evidence": tips_with_evidence, "without_evidence": tips_without_evidence},
    }, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Probe exact OpenCode V2 command preprocessing in disposable roots."""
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
import time
import urllib.error
import urllib.request

if len(sys.argv) != 3 or sys.argv[2] != "2.4.2":
    raise SystemExit("usage: command-safety-contract.py OPENCODE_BIN 2.4.2")
binary = Path(sys.argv[1]).resolve()
expected_hash = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"
version = subprocess.check_output([str(binary), "--version"], text=True).strip()
if not re.search(r"(?:^|\s)v?2\.4\.2(?:\s|$)", version):
    raise SystemExit(f"OpenCode version drift: {version}")
if hashlib.sha256(binary.read_bytes()).hexdigest() != expected_hash:
    raise SystemExit("OpenCode binary hash drift")

root = Path(tempfile.mkdtemp(prefix="rig-opencode-command-safety."))
home, project = root / "home", root / "project"
home.mkdir()
project.mkdir()
subprocess.run(["git", "init", "-q", str(project)], check=True)
env = {
    "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
    "HOME": str(home), "TMPDIR": str(root),
    "XDG_CONFIG_HOME": str(home / "config"), "XDG_DATA_HOME": str(home / "data"),
    "XDG_CACHE_HOME": str(home / "cache"), "XDG_STATE_HOME": str(home / "state"),
    "OPENCODE_PASSWORD": "rig-command-safety-local-only",
    "OPENCODE_SERVER_USERNAME": "opencode",
    "OPENCODE_DISABLE_MODELS_FETCH": "1", "OPENCODE_AUTOUPDATE": "0",
}
for key in ("XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_STATE_HOME"):
    Path(env[key]).mkdir(parents=True)
(project / "opencode.jsonc").write_text(
    '{"permissions":[{"action":"shell","resource":"*","effect":"deny"}]}\n',
    encoding="utf-8",
)
commands = project / ".opencode" / "commands"
commands.mkdir(parents=True)
target = root / "shell-ran.txt"
(commands / "rig-safety.md").write_text(
    "---\ndescription: isolated shell block probe\n---\n"
    "RIG_SHELL_BEFORE\n!`printf shell-ran > " + str(target) + "`\nRIG_SHELL_AFTER\n",
    encoding="utf-8",
)
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
base = f"http://127.0.0.1:{port}"
auth = "Basic " + base64.b64encode(b"opencode:rig-command-safety-local-only").decode()
server = subprocess.Popen(
    [str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(port)],
    cwd=str(project), env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
)

def request(path, method="GET", payload=None, timeout=15):
    data = None if payload is None else json.dumps(payload).encode()
    req = urllib.request.Request(base + path, method=method, data=data, headers={
        "Authorization": auth, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            raw = response.read()
            return response.status, json.loads(raw) if raw else None
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read().decode("utf-8", "replace")[:300]

def command(name):
    status, created = request("/api/session", "POST", {"title": "rig-safety-" + name})
    if status != 200 or not isinstance(created, dict):
        raise RuntimeError(f"session create failed: {status}")
    sid = created["data"]["id"]
    status, response = request(f"/api/session/{sid}/command", "POST", {"name": name, "text": ""})
    message_status, messages = request(f"/api/session/{sid}/message")
    if message_status != 200:
        raise RuntimeError(f"message query failed: {message_status}")
    return {"status": status, "response": response,
            "messages": json.dumps(messages, ensure_ascii=False)}

try:
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        if server.poll() is not None:
            raise RuntimeError(f"OpenCode server exited: {server.returncode}")
        try:
            status, info = request("/api/info", timeout=1)
            if status == 200 and info.get("version") == "2.4.2":
                break
        except (OSError, TimeoutError, urllib.error.URLError):
            pass
        time.sleep(0.2)
    else:
        raise RuntimeError("isolated API did not become ready")
    _, listed = request("/api/command")
    listed_text = json.dumps(listed)
    shell = command("rig-safety")
    baseline_init = command("init")
    (commands / "init.md").write_text(
        "---\ndescription: isolated built-in collision probe\n---\n"
        "RIG_INIT_OVERRIDE_MARKER\n", encoding="utf-8",
    )
    collision = command("init")
    result = {
        "version": "2.4.2", "binary_sha256": expected_hash,
        "isolated_home": True, "isolated_project": True,
        "shell_permission_config_declared": "deny", "shell_command_status": shell["status"],
        "shell_block_ran": target.read_text() == "shell-ran" if target.exists() else False,
        "shell_command_marker_persisted": "RIG_SHELL_BEFORE" in shell["messages"],
        "builtin_init_listed": '"init"' in listed_text,
        "baseline_init_status": baseline_init["status"],
        "baseline_init_marker_absent": "RIG_INIT_OVERRIDE_MARKER" not in baseline_init["messages"],
        "init_command_status": collision["status"],
        "init_override_marker_persisted": "RIG_INIT_OVERRIDE_MARKER" in collision["messages"],
        "support_claim": False,
    }
    print(json.dumps(result, separators=(",", ":")))
finally:
    server.terminate()
    try:
        server.wait(timeout=5)
    except subprocess.TimeoutExpired:
        server.kill()
        server.wait(timeout=5)
    shutil.rmtree(root, ignore_errors=True)

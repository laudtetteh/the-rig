#!/usr/bin/env python3
"""Probe installed Rig command and skill delivery in exact OpenCode V2.4.2."""

import base64
import hashlib
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
from tempfile import TemporaryDirectory
import time
import urllib.error
import urllib.request


PINNED_HASH = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"
CONTENT_MARKER = "Print a reference table of all Rig slash commands"
GUARD_MARKER = "OpenCode project delivery boundary (V2.4.2/V2.4.5)"


def request(base, auth, path, method="GET", payload=None, timeout=10):
    data = None if payload is None else json.dumps(payload).encode()
    req = urllib.request.Request(base + path, data=data, method=method,
                                 headers={"Authorization": auth, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            body = response.read()
            return response.status, json.loads(body) if body else None
    except urllib.error.HTTPError as exc:
        return exc.code, json.loads(exc.read())


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: installed-delivery-contract.py /path/to/opencode /path/to/rig-source")
    binary = Path(sys.argv[1]).resolve()
    rig_source = Path(sys.argv[2]).resolve()
    if subprocess.run([str(binary), "--version"], check=True, capture_output=True,
                      text=True).stdout.strip() != "opencode v2.4.2":
        raise SystemExit("unsupported OpenCode version")
    if hashlib.sha256(binary.read_bytes()).hexdigest() != PINNED_HASH:
        raise SystemExit("unsupported OpenCode binary hash")

    with TemporaryDirectory(prefix="rig-opencode-installed-delivery.") as tmp:
        root = Path(tmp)
        home = root / "home"
        project = root / "project"
        home.mkdir()
        project.mkdir()
        subprocess.run(["git", "init", "-q", str(project)], check=True)
        password = "fixture-local-only"
        env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": str(home),
               "TMPDIR": str(root), "XDG_CONFIG_HOME": str(home / "config"),
               "XDG_DATA_HOME": str(home / "data"), "XDG_CACHE_HOME": str(home / "cache"),
               "XDG_STATE_HOME": str(home / "state"), "OPENCODE_PASSWORD": password,
               "OPENCODE_SERVER_USERNAME": "opencode", "OPENCODE_DISABLE_MODELS_FETCH": "1",
               "OPENCODE_AUTOUPDATE": "0"}
        for key in ("XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_STATE_HOME"):
            Path(env[key]).mkdir(parents=True)
        installed = subprocess.run(["bash", str(rig_source / "install.sh"), "--project-only",
                                    "--project-agent", "opencode", "--target", str(project),
                                    "--tracking", "repo", "--strategy", "merge"],
                                   env=env, capture_output=True, text=True, timeout=180)
        if installed.returncode:
            raise SystemExit("isolated Rig install failed: " + installed.stderr[-1000:])
        command = project / ".opencode/commands/rig-help.md"
        skill = project / ".opencode/skills/rig-help/SKILL.md"
        bodies = (command.read_text(encoding="utf-8"), skill.read_text(encoding="utf-8"))
        if not all(CONTENT_MARKER in body and GUARD_MARKER in body for body in bodies):
            raise SystemExit("installed canonical content or capability boundary missing")
        if any(re.search(r"![ \t]*`", body) for body in bodies):
            raise SystemExit("installed artifact contains a shell block")
        provenance = json.loads((project / ".rig/memory/.rig-manifest.json").read_text())
        for rel in (".opencode/commands/rig-help.md", ".opencode/skills/rig-help/SKILL.md"):
            entry = provenance["entries"].get(rel, {})
            if any(entry.get(key) != value for key, value in (("owner", "rig"),
                    ("source", "generated-opencode"), ("generator", "opencode-mirror"),
                    ("provider", "opencode"))):
                raise SystemExit("installed artifact provenance mismatch: " + rel)

        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        base = f"http://127.0.0.1:{port}"
        auth = "Basic " + base64.b64encode(f"opencode:{password}".encode()).decode()
        server = subprocess.Popen([str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(port)],
                                  cwd=project, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            deadline = time.monotonic() + 25
            while time.monotonic() < deadline:
                if server.poll() is not None:
                    raise SystemExit("isolated OpenCode server exited before ready")
                try:
                    status, info = request(base, auth, "/api/info", timeout=1)
                    if status == 200 and info.get("version") == "2.4.2":
                        break
                except (OSError, TimeoutError, urllib.error.URLError):
                    pass
                time.sleep(0.2)
            else:
                raise SystemExit("isolated OpenCode server did not become ready")

            def new_session():
                status, response = request(base, auth, "/api/session", "POST", {"title": "installed-rig-probe"})
                if status != 200:
                    raise SystemExit("native session creation failed")
                return response["data"]["id"]

            command_id = new_session()
            command_status, _ = request(base, auth, f"/api/session/{command_id}/command", "POST",
                                        {"name": "rig-help", "text": ""})
            _, command_messages = request(base, auth, f"/api/session/{command_id}/message")
            skill_id = new_session()
            skill_status, _ = request(base, auth, f"/api/experimental/session/{skill_id}/skill",
                                      "POST", {"id": "rig-help", "resume": False})
            _, skill_messages = request(base, auth, f"/api/session/{skill_id}/message")
            command_persisted = json.dumps(command_messages)
            skill_persisted = json.dumps(skill_messages)
            if command_status not in (200, 204) or CONTENT_MARKER not in command_persisted or GUARD_MARKER not in command_persisted:
                raise SystemExit(f"installed Rig command was not persisted by API invocation: HTTP {command_status}")
            if skill_status not in (200, 204) or CONTENT_MARKER not in skill_persisted or GUARD_MARKER not in skill_persisted:
                raise SystemExit(f"installed Rig skill was not persisted by experimental API: HTTP {skill_status}")
            print(json.dumps({"version": "2.4.2", "mode": "foreground-loopback-api",
                              "project_only_install": True, "command": "rig-help", "skill": "rig-help",
                              "canonical_content_persisted": True, "capability_boundary_persisted": True,
                              "shell_blocks_absent": True,
                              "provenance_verified": True, "tui_proven": False,
                              "model_execution_proven": False, "lifecycle_parity_claim": False},
                             separators=(",", ":")))
        finally:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=5)


if __name__ == "__main__":
    main()

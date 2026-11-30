#!/usr/bin/env bash
# Exercise project command and experimental skill invocation in isolated OpenCode V2.
set -euo pipefail

if [[ -z "${OPENCODE_BIN:-}" || -z "${EXPECTED_VERSION:-}" ]]; then
  printf 'Set OPENCODE_BIN and EXPECTED_VERSION=2.4.2.\n' >&2
  exit 64
fi
if [[ ! -x "$OPENCODE_BIN" ]]; then
  printf 'OpenCode executable is not executable: %s\n' "$OPENCODE_BIN" >&2
  exit 66
fi
if [[ "$EXPECTED_VERSION" != "2.4.2" ]]; then
  printf 'No invocation contract for OpenCode %s\n' "$EXPECTED_VERSION" >&2
  exit 65
fi

python3 - "$OPENCODE_BIN" "$EXPECTED_VERSION" <<'PY'
import base64
import hashlib
import json
import os
import pathlib
import re
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

binary = pathlib.Path(sys.argv[1]).resolve()
expected = sys.argv[2]
expected_sha256 = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"
version_output = subprocess.run(
    [str(binary), "--version"], check=True, text=True,
    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
).stdout.strip()
match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version_output)
if not match or match.group(1) != expected:
    raise SystemExit(f"OpenCode version mismatch: expected exactly {expected}, got {version_output}")
binary_sha256 = hashlib.sha256(binary.read_bytes()).hexdigest()
if binary_sha256 != expected_sha256:
    raise SystemExit(f"OpenCode V2.4.2 binary hash mismatch: expected {expected_sha256}, got {binary_sha256}")

root = pathlib.Path(tempfile.mkdtemp(prefix="rig-opencode-invocation."))
home = root / "home"
project = root / "project"
for path in (home, project):
    path.mkdir(parents=True)
subprocess.run(["git", "init", "--quiet", str(project)], check=True)
env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": str(home),
       "TMPDIR": str(root), "XDG_CONFIG_HOME": str(home / "config"),
       "XDG_DATA_HOME": str(home / "data"), "XDG_CACHE_HOME": str(home / "cache"),
       "XDG_STATE_HOME": str(home / "state"),
       "OPENCODE_PASSWORD": "rig-invocation-fixture-local-only",
       "OPENCODE_SERVER_USERNAME": "opencode", "OPENCODE_DISABLE_MODELS_FETCH": "1",
       "OPENCODE_AUTOUPDATE": "0"}
for path in env.values():
    if isinstance(path, str) and path.startswith(str(home)):
        pathlib.Path(path).mkdir(parents=True, exist_ok=True)

def write(relative, content):
    target = project / relative
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(content, encoding="utf-8")

write(".opencode/commands/md-command.md", """---\ndescription: invocation fixture flat markdown command\n---\nFLAT_MD_COMMAND_MARKER {{args}}\n""")
write(".opencode/commands/team/nested-command.md", """---\ndescription: invocation fixture nested markdown command\n---\nNESTED_MD_COMMAND_MARKER {{args}}\n""")
write("opencode.jsonc", """{\n  // Project command used to exercise JSONC configuration.\n  \"commands\": {\n    \"json-command\": {\n      \"template\": \"JSONC_COMMAND_MARKER {{args}}\",\n      \"description\": \"invocation fixture JSONC command\"\n    }\n  }\n}\n""")
for directory, skill_id, marker in (
    (".opencode/skills", "md-skill", "OPENCODE_SKILL_MARKER"),
    (".agents/skills", "agents-skill", "AGENTS_COMPAT_SKILL_MARKER"),
    (".claude/skills", "claude-skill", "CLAUDE_COMPAT_SKILL_MARKER"),
):
    write(f"{directory}/{skill_id}/SKILL.md",
          f"---\nname: {skill_id}\ndescription: isolated invocation fixture\n---\n{marker}\n")

with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
base = f"http://127.0.0.1:{port}"
auth = "Basic " + base64.b64encode(b"opencode:rig-invocation-fixture-local-only").decode("ascii")
server = subprocess.Popen([str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(port)],
                         cwd=str(project), env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

def request(path, method="GET", payload=None, timeout=10):
    data = None if payload is None else json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(base + path, data=data, method=method,
                                 headers={"Authorization": auth, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            body = response.read()
            return response.status, json.loads(body) if body else None
    except urllib.error.HTTPError as exc:
        body = exc.read()
        try:
            parsed = json.loads(body)
        except (ValueError, UnicodeDecodeError):
            parsed = {"message": body.decode("utf-8", "replace")}
        return exc.code, parsed

def session(title):
    status, response = request("/api/session", "POST", {"title": title})
    if status != 200 or not isinstance(response, dict) or not isinstance(response.get("data"), dict):
        raise RuntimeError(f"session creation failed with HTTP {status}")
    return response["data"]["id"]

def messages(session_id):
    status, response = request(f"/api/session/{session_id}/message")
    if status != 200 or not isinstance(response, dict) or not isinstance(response.get("data"), list):
        raise RuntimeError(f"message query failed with HTTP {status}")
    return response["data"]

def invoke_command(name, title, marker=None, argument=None):
    sid = session(title)
    payload = {"name": name, "text": argument or ""}
    status, body = request(f"/api/session/{sid}/command", "POST", payload)
    persisted = messages(sid)
    content = json.dumps(persisted, ensure_ascii=False)
    return {"endpoint": "POST /api/session/{sessionID}/command", "name": name,
            "http_status": status, "response": body, "persisted_message_count": len(persisted),
            "persisted_marker": marker in content if marker else False,
            "persisted_argument": argument in content if argument else False}

def invoke_skill(skill_id, marker):
    sid = session("rig-invocation-skill-" + skill_id)
    endpoint = "POST /api/experimental/session/{sessionID}/skill"
    status, body = request(f"/api/experimental/session/{sid}/skill", "POST",
                           {"id": skill_id, "resume": False})
    persisted = messages(sid)
    content = json.dumps(persisted, ensure_ascii=False)
    return {"endpoint": endpoint, "id": skill_id, "http_status": status,
            "response": body, "persisted_message_count": len(persisted),
            "persisted_marker": marker in content}

try:
    api_info = None
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        if server.poll() is not None:
            raise RuntimeError(f"OpenCode server exited with status {server.returncode}")
        try:
            status, api_info = request("/api/info", timeout=1)
            if status == 200 and isinstance(api_info, dict):
                break
        except (OSError, TimeoutError, urllib.error.URLError):
            pass
        time.sleep(0.2)
    if not isinstance(api_info, dict) or api_info.get("version") != expected:
        raise RuntimeError(f"isolated server did not report version {expected}")
    commands = [
        invoke_command("md-command", "flat-markdown-command", "FLAT_MD_COMMAND_MARKER", "ARGUMENT_FLAT"),
        invoke_command("team/nested-command", "nested-markdown-command", "NESTED_MD_COMMAND_MARKER", "ARGUMENT_NESTED"),
        invoke_command("json-command", "jsonc-command", "JSONC_COMMAND_MARKER", "ARGUMENT_JSONC"),
    ]
    unknown = invoke_command("unknown-command", "unknown-command")
    skills = [
        {"source": ".opencode/skills/md-skill/SKILL.md", **invoke_skill("md-skill", "OPENCODE_SKILL_MARKER")},
        {"source": ".agents/skills/agents-skill/SKILL.md", **invoke_skill("agents-skill", "AGENTS_COMPAT_SKILL_MARKER")},
        {"source": ".claude/skills/claude-skill/SKILL.md", **invoke_skill("claude-skill", "CLAUDE_COMPAT_SKILL_MARKER")},
    ]
    evidence = {"version": expected, "version_output": version_output,
                "binary_sha256": binary_sha256,
                "api_info_version": api_info["version"], "isolated_home": True,
                "isolated_xdg_roots": True, "isolated_project": True,
                "project_config": "opencode.jsonc", "commands": commands,
                "unknown_command": unknown, "skills": skills,
                "support_claim": False}
    print(json.dumps(evidence, separators=(",", ":")))
finally:
    server.terminate()
    try:
        server.wait(timeout=5)
    except subprocess.TimeoutExpired:
        server.kill()
        server.wait(timeout=5)
    import shutil
    shutil.rmtree(root, ignore_errors=True)
PY

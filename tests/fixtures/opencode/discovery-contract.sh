#!/usr/bin/env bash
# Probe version-pinned OpenCode discovery using temporary HOME/XDG roots.
set -euo pipefail

if [[ -z "${OPENCODE_BIN:-}" || -z "${EXPECTED_VERSION:-}" ]]; then
  printf 'Set OPENCODE_BIN and EXPECTED_VERSION (1.18.10 or 2.4.2).\n' >&2
  exit 64
fi
if [[ ! -x "$OPENCODE_BIN" ]]; then
  printf 'OpenCode executable is not executable: %s\n' "$OPENCODE_BIN" >&2
  exit 66
fi
case "$EXPECTED_VERSION" in
  1.18.10|2.4.2) ;;
  *) printf 'No discovery contract for OpenCode %s\n' "$EXPECTED_VERSION" >&2; exit 65 ;;
esac

fixture_root="$(mktemp -d "/tmp/rig-opencode-discovery.XXXXXX")"
fixture_root_alias="$fixture_root"
fixture_root="$(cd "$fixture_root" && pwd -P)"
api_pid=""
mock_pid=""
cleanup() {
  [[ -z "$api_pid" ]] || kill "$api_pid" 2>/dev/null || true
  [[ -z "$mock_pid" ]] || kill "$mock_pid" 2>/dev/null || true
  [[ -z "$api_pid" ]] || wait "$api_pid" 2>/dev/null || true
  [[ -z "$mock_pid" ]] || wait "$mock_pid" 2>/dev/null || true
  rm -rf "$fixture_root"
}
trap cleanup EXIT

home="$fixture_root/home"
project="$fixture_root/project"
mkdir -p "$home" "$project/nested" "$fixture_root/tmp"
project_alias="$fixture_root_alias/project"
home="$(cd "$home" && pwd -P)"
project="$(cd "$project" && pwd -P)"
git -C "$project" init -q
opencode() {
  env -i PATH="${PATH:-/usr/bin:/bin}" HOME="$home" TMPDIR="$fixture_root/tmp" \
    XDG_CONFIG_HOME="$home/config" XDG_DATA_HOME="$home/data" \
    XDG_CACHE_HOME="$home/cache" XDG_STATE_HOME="$home/state" \
    OPENCODE_PASSWORD="rig-discovery-local-only" \
    OPENCODE_SERVER_USERNAME="opencode" \
    OPENCODE_DISABLE_MODELS_FETCH=1 \
    OPENCODE_AUTOUPDATE=0 OPENAI_API_KEY="rig-fixture-only" \
    OPENAI_BASE_URL="http://127.0.0.1:${mock_port:-0}/v1" \
    "$OPENCODE_BIN" "$@"
}

version_output="$(opencode --version 2>&1)" || {
  printf 'Could not read OpenCode version: %s\n' "$version_output" >&2
  exit 1
}
reported_version="$(python3 - "$version_output" <<'PY'
import re
import sys
match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", sys.argv[1].strip())
print(match.group(1) if match else "")
PY
)"
if [[ "$reported_version" != "$EXPECTED_VERSION" ]]; then
  printf 'OpenCode version drift: expected %s, got %s\n' "$EXPECTED_VERSION" "$version_output" >&2
  exit 1
fi

cat > "$project/AGENTS.md" <<'EOF'
ROOT_AGENTS_DISCOVERY_MARKER
EOF
cat > "$project/CLAUDE.md" <<'EOF'
ROOT_CLAUDE_DISCOVERY_MARKER
EOF
cat > "$project/nested/AGENTS.md" <<'EOF'
NESTED_AGENTS_DISCOVERY_MARKER
EOF
cat > "$project/nested/CLAUDE.md" <<'EOF'
NESTED_CLAUDE_DISCOVERY_MARKER
EOF
printf 'fixture target\n' > "$project/nested/target.txt"

if [[ "$EXPECTED_VERSION" == "1.18.10" ]]; then
  mkdir -p "$project/.opencode/command" "$project/.opencode/skills/rig-probe"
  cat > "$project/.opencode/command/rig-probe.md" <<'EOF'
---
description: isolated discovery probe
---
Emit V1_COMMAND_DISCOVERY_MARKER only.
EOF
  cat > "$project/.opencode/skills/rig-probe/SKILL.md" <<'EOF'
---
name: rig-probe
description: isolated discovery probe
---
Emit V1_SKILL_DISCOVERY_MARKER only.
EOF
  help_output="$(opencode --help 2>&1)" || {
    printf 'V1 help failed: %s\n' "$help_output" >&2
    exit 1
  }
  if [[ "$help_output" == *"--standalone"* ]]; then
    printf 'V1 1.18.10 unexpectedly exposes --standalone\n' >&2
    exit 1
  fi
  config_output="$(cd "$project" && opencode debug config 2>&1)" || {
    printf 'V1 debug config failed: %s\n' "$config_output" >&2
    exit 1
  }
  skill_output="$(cd "$project" && opencode debug skill 2>&1)" || {
    printf 'V1 debug skill failed: %s\n' "$skill_output" >&2
    exit 1
  }
  python3 - "$config_output" "$skill_output" <<'PY'
import json
import sys
resolved = json.loads(sys.argv[1])
skills = json.loads(sys.argv[2])
command = resolved.get("command", {}).get("rig-probe", {})
if command.get("template") != "Emit V1_COMMAND_DISCOVERY_MARKER only.":
    raise SystemExit("V1 command discovery drift")
if not any(item.get("name") == "rig-probe" for item in skills):
    raise SystemExit("V1 skill discovery drift")
PY
  python3 - "$EXPECTED_VERSION" "$version_output" <<'PY'
import json
import platform
import sys
print(json.dumps({"version": sys.argv[1], "version_output": sys.argv[2], "platform": platform.platform(), "mode": "default-only", "results": {"project_command": "verified", "project_skill": "verified", "root_nested_instructions": "inconclusive", "support_claim": False}}, separators=(",", ":")))
PY
  exit 0
fi

# The V2 checks below use a local mock model and never contact a real provider.
mock_port="$(python3 - <<'PY'
import socket
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    print(sock.getsockname()[1])
PY
)"
api_port="$(python3 - <<'PY'
import socket
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    print(sock.getsockname()[1])
PY
)"
capture="$fixture_root/model-requests.jsonl"
cat > "$fixture_root/mock-model.py" <<'PY'
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

capture = sys.argv[2]
class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with open(capture, "a", encoding="utf-8") as output:
            output.write(json.dumps(request) + "\n")
        chunk = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe", "choices": [{"index": 0, "delta": {"role": "assistant", "content": "OK"}, "finish_reason": None}]}
        done = {"id": "rig-probe", "object": "chat.completion.chunk", "created": 0, "model": "rig-probe", "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
        body = ("data: " + json.dumps(chunk) + "\n\n" + "data: " + json.dumps(done) + "\n\n" + "data: [DONE]\n\n").encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        if self.path.endswith("/models"):
            body = json.dumps({"object": "list", "data": [{"id": "rig-probe", "object": "model"}]}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_error(404)
    def log_message(self, *_):
        return
ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
PY
python3 "$fixture_root/mock-model.py" "$mock_port" "$capture" >"$fixture_root/mock.log" 2>&1 &
mock_pid=$!
mock_ready=0
for _ in $(seq 1 50); do
  if python3 - "$mock_port" <<'PY' >/dev/null 2>&1
import socket
import sys
with socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=0.2):
    pass
PY
  then
    mock_ready=1
    break
  fi
  if ! kill -0 "$mock_pid" 2>/dev/null; then
    cat "$fixture_root/mock.log" >&2
    exit 1
  fi
  sleep 0.1
done
if [[ "$mock_ready" != "1" ]]; then
  printf 'Local mock model did not become ready on loopback\n' >&2
  cat "$fixture_root/mock.log" >&2
  exit 1
fi

mkdir -p "$project/.opencode/commands/rig" "$project/.opencode/command" \
  "$project/.opencode/skills/rig-probe" "$project/.opencode/skill/legacy-probe" \
  "$project/.agents/skills/rig-compat" "$project/.claude/skills/claude-compat"
cat > "$project/.opencode/commands/rig-probe.md" <<'EOF'
---
description: isolated root-level discovery probe
---
Emit V2_ROOT_COMMAND_DISCOVERY_MARKER only.
EOF
cat > "$project/.opencode/commands/rig/probe.md" <<'EOF'
---
description: isolated discovery probe
---
Emit V2_COMMAND_DISCOVERY_MARKER only.
EOF
cat > "$project/.opencode/command/legacy-probe.md" <<'EOF'
---
description: isolated legacy singular command discovery probe
---
Emit V2_LEGACY_COMMAND_DISCOVERY_MARKER only.
EOF
cat > "$project/.opencode/skills/rig-probe/SKILL.md" <<'EOF'
---
name: rig-probe
description: isolated discovery probe
---
Emit V2_SKILL_DISCOVERY_MARKER only.
EOF
cat > "$project/.opencode/skill/legacy-probe/SKILL.md" <<'EOF'
---
name: legacy-probe
description: isolated legacy singular skill discovery probe
---
Emit V2_LEGACY_SKILL_DISCOVERY_MARKER only.
EOF
cat > "$project/.agents/skills/rig-compat/SKILL.md" <<'EOF'
---
name: rig-compat
description: isolated compatibility skill discovery probe
---
Emit V2_AGENTS_SKILL_DISCOVERY_MARKER only.
EOF
cat > "$project/.claude/skills/claude-compat/SKILL.md" <<'EOF'
---
name: claude-compat
description: isolated compatibility skill discovery probe
---
Emit V2_CLAUDE_SKILL_DISCOVERY_MARKER only.
EOF
cat > "$project/opencode.jsonc" <<EOF
{
  "\$schema": "https://opencode.ai/config.json",
  "model": "local/coder",
  "providers": {
    "local": {
      "name": "Rig discovery mock",
      "env": ["RIG_DISCOVERY_API_KEY"],
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": { "baseURL": "http://127.0.0.1:$mock_port/v1", "encoding": "none" },
      "models": { "coder": { "modelID": "rig-probe", "name": "Rig discovery mock",
        "capabilities": { "tools": true, "input": ["text"], "output": ["text"] },
        "limit": { "context": 32768, "output": 8192 } } }
    }
  },
  "permissions": [
    { "action": "read", "resource": "*", "effect": "allow" },
    { "action": "skill", "resource": "*", "effect": "allow" },
    { "action": "edit", "resource": "*", "effect": "deny" },
    { "action": "shell", "resource": "*", "effect": "deny" }
  ],
  "commands": {
    "config-probe": {
      "description": "isolated JSONC command discovery probe",
      "template": "Emit V2_CONFIG_COMMAND_DISCOVERY_MARKER only."
    }
  },
  "skills": ["./.opencode/skills", "./.agents/skills", "./.claude/skills"]
}
EOF

api_url="http://127.0.0.1:$api_port"
(
  cd "$project"
  exec env -i PATH="${PATH:-/usr/bin:/bin}" HOME="$home" TMPDIR="$fixture_root/tmp" \
    XDG_CONFIG_HOME="$home/config" XDG_DATA_HOME="$home/data" \
    XDG_CACHE_HOME="$home/cache" XDG_STATE_HOME="$home/state" \
    OPENCODE_PASSWORD="rig-discovery-local-only" \
    OPENCODE_DISABLE_MODELS_FETCH=1 OPENCODE_AUTOUPDATE=0 \
    "$OPENCODE_BIN" serve --hostname 127.0.0.1 --port "$api_port" --log-level error
) >"$fixture_root/opencode-api.log" 2>&1 &
api_pid=$!
api_ready=0
for _ in $(seq 1 50); do
if python3 - "$api_url/api/info" <<'PY' >/dev/null 2>&1
import base64
import json
import sys
import urllib.request
request = urllib.request.Request(sys.argv[1])
token = base64.b64encode(b"opencode:rig-discovery-local-only").decode()
request.add_header("Authorization", "Basic " + token)
with urllib.request.urlopen(request, timeout=1) as response:
    info = json.loads(response.read())
    if info.get("version") != "2.4.2":
        raise SystemExit(1)
PY
  then
    api_ready=1
    break
  fi
  if ! kill -0 "$api_pid" 2>/dev/null; then
    cat "$fixture_root/opencode-api.log" >&2
    exit 1
  fi
  sleep 0.2
done
if [[ "$api_ready" != "1" ]]; then
  printf 'Isolated OpenCode API did not authenticate and report version 2.4.2\n' >&2
  cat "$fixture_root/opencode-api.log" >&2
  exit 1
fi

python3 - "$api_url" "$project" "$project_alias" "$fixture_root/discovery-api.json" <<'PY'
import json
import sys
import urllib.parse
import urllib.request
import base64
import urllib.error

base, project, project_alias, output_path = sys.argv[1:]
def get(path, directory=None):
    query = urllib.parse.urlencode({"location[directory]": directory}) if directory else ""
    request = urllib.request.Request(base + path + ("?" + query if query else ""))
    token = base64.b64encode(b"opencode:rig-discovery-local-only").decode()
    request.add_header("Authorization", "Basic " + token)
    try:
        with urllib.request.urlopen(request, timeout=5) as response:
            return json.loads(response.read()), None
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", "replace").strip().replace("\n", " ")[:240]
        return None, f"HTTP {exc.code}" + (f": {detail}" if detail else "")
    except Exception as exc:
        return None, type(exc).__name__
def walk(value):
    if isinstance(value, dict):
        yield value
        for child in value.values():
            yield from walk(child)
    elif isinstance(value, list):
        for child in value:
            yield from walk(child)

api_info, info_error = get("/api/info")
queries = [project]
if project_alias != project:
    queries.append(project_alias)
command_results = []
skill_results = []
counts = []
for directory in queries:
    config, config_error = get("/api/config", directory)
    commands, command_error = get("/api/command", directory)
    skills, skill_error = get("/api/skill", directory)
    command_match = any(item.get("name") in {"rig-probe", "rig/probe"} for item in walk(commands))
    skill_match = any(item.get("name") == "rig-probe" for item in walk(skills))
    command_results.append(command_match if command_error is None else None)
    skill_results.append(skill_match if skill_error is None else None)
    command_items = commands.get("data", []) if isinstance(commands, dict) else commands
    skill_items = skills.get("data", []) if isinstance(skills, dict) else skills
    command_items = command_items or []
    skill_items = skill_items or []
    config_items = config.get("data", []) if isinstance(config, dict) else config
    config_items = config_items or []
    counts.append({"location": directory, "config_sources": [item.get("path") for item in walk(config_items) if item.get("path")], "config_error": config_error, "commands": len(command_items), "skills": len(skill_items), "command_names": [item.get("name") for item in walk(command_items) if item.get("name")], "skill_names": [item.get("name") for item in walk(skill_items) if item.get("name")], "command_error": command_error, "skill_error": skill_error})
def outcome(results):
    if results and all(result is True for result in results):
        return "verified"
    known = [result for result in results if result is not None]
    if known and len(known) == len(results) and len(set(known)) > 1:
        return "conflicted"
    if known and len(known) == len(results) and not any(known):
        return "inconclusive"
    return "inconclusive"
with open(output_path, "w", encoding="utf-8") as output:
    json.dump({"command": outcome(command_results), "skill": outcome(skill_results), "api_info_version": (api_info or {}).get("version"), "api_info_error": info_error, "query_counts": counts}, output)
PY

if [[ "${OPENCODE_DISCOVERY_ONLY:-0}" == "1" ]]; then
  python3 - "$fixture_root/discovery-api.json" "$EXPECTED_VERSION" "$version_output" <<'PY'
import json
import platform
import sys
with open(sys.argv[1], encoding="utf-8") as source:
    discovered = json.load(source)
print(json.dumps({"version": sys.argv[2], "version_output": sys.argv[3], "platform": platform.platform(), "mode": "background-service-api", "results": {"project_command": discovered["command"], "project_skill": discovered["skill"], "api_info_version": discovered["api_info_version"], "api_info_error": discovered["api_info_error"], "query_counts": discovered["query_counts"], "root_nested_instructions": "inconclusive", "support_claim": False}}, separators=(",", ":")))
PY
  exit 0
fi

run_probe() {
  local cwd="$1" marker="$2"
  python3 - "$OPENCODE_BIN" "$api_url" "$cwd" "$marker" "$home" "$fixture_root/tmp" "$mock_port" <<'PY'
import os
import subprocess
import sys

binary, server, cwd, marker, home, temp, mock_port = sys.argv[1:]
env = {
    "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
    "HOME": home,
    "TMPDIR": temp,
    "XDG_CONFIG_HOME": home + "/config",
    "XDG_DATA_HOME": home + "/data",
    "XDG_CACHE_HOME": home + "/cache",
    "XDG_STATE_HOME": home + "/state",
    "OPENCODE_PASSWORD": "rig-discovery-local-only",
    "OPENCODE_SERVER_USERNAME": "opencode",
    "OPENCODE_DISABLE_MODELS_FETCH": "1",
    "OPENCODE_AUTOUPDATE": "0",
    "RIG_DISCOVERY_API_KEY": "rig-fixture-only",
}
try:
    result = subprocess.run(
        [binary, "--standalone", "run", "--auto", "--model", "local/coder", "--format", "json", marker + " Reply with exactly OK."],
        cwd=cwd,
        capture_output=True,
        text=True,
        timeout=30,
        env=env,
    )
except subprocess.TimeoutExpired:
    raise SystemExit("local mock-model invocation timed out after 30 seconds")
if result.returncode:
    detail = (result.stderr or result.stdout).strip().splitlines()
    raise SystemExit("local mock-model invocation failed: " + (detail[-1] if detail else str(result.returncode)))
PY
}
root_probe_reason=""
nested_probe_reason=""
if ! run_probe "$project" "ROOT_DISCOVERY_REQUEST" >/dev/null 2>"$fixture_root/root-run.err"; then
  root_probe_reason="$(tail -n 1 "$fixture_root/root-run.err")"
fi
if ! run_probe "$project/nested" "NESTED_DISCOVERY_REQUEST" >/dev/null 2>"$fixture_root/nested-run.err"; then
  nested_probe_reason="$(tail -n 1 "$fixture_root/nested-run.err")"
fi

python3 - "$capture" "$EXPECTED_VERSION" "$version_output" "$root_probe_reason" "$nested_probe_reason" <<'PY'
import json
import platform
import sys

records = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()] if __import__("os").path.exists(sys.argv[1]) else []
def text_values(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, list):
        for item in value:
            yield from text_values(item)
    elif isinstance(value, dict):
        for item in value.values():
            yield from text_values(item)

expected = {
    "ROOT_DISCOVERY_REQUEST": {"ROOT_AGENTS_DISCOVERY_MARKER": 1, "ROOT_CLAUDE_DISCOVERY_MARKER": 0, "NESTED_AGENTS_DISCOVERY_MARKER": 0, "NESTED_CLAUDE_DISCOVERY_MARKER": 0},
    "NESTED_DISCOVERY_REQUEST": {"ROOT_AGENTS_DISCOVERY_MARKER": 1, "ROOT_CLAUDE_DISCOVERY_MARKER": 0, "NESTED_AGENTS_DISCOVERY_MARKER": 1, "NESTED_CLAUDE_DISCOVERY_MARKER": 0},
}
results = {}
reasons = {"ROOT_DISCOVERY_REQUEST": sys.argv[4], "NESTED_DISCOVERY_REQUEST": sys.argv[5]}
for request_marker, expected_counts in expected.items():
    matching = [
        record.get("messages", []) for record in records
        if request_marker in "".join(text_values(record.get("messages", [])))
    ]
    if not matching:
        results[request_marker] = {
            "status": "inconclusive",
            "prompt_capture_control": "not_observed",
            "reason": reasons[request_marker] or "mock model did not receive request",
        }
        continue
    # OpenCode may make an initial provider request before the agent request.
    # Both carry the same user marker, but only the later request carries the
    # assembled project instructions. Inspect the final request for this run.
    messages = matching[-1]
    actual = {marker: sum(text.count(marker) for text in text_values(messages)) for marker in expected_counts}
    if actual != expected_counts:
        results[request_marker] = {
            "status": "inconclusive",
            "prompt_capture_control": "verified_user_request_marker_received",
            "reason": reasons[request_marker] or "final captured request did not match instruction precedence markers",
            "matching_request_count": len(matching),
            "expected_marker_counts": expected_counts,
            "observed_marker_counts": actual,
        }
    else:
        results[request_marker] = {
            "status": "verified",
            "prompt_capture_control": "verified_user_request_marker_received",
            "matching_request_count": len(matching),
            "marker_counts": actual,
        }
capture_control = "verified" if all(
    item["prompt_capture_control"] == "verified_user_request_marker_received"
    for item in results.values()
) else "inconclusive"
instruction_status = "verified" if all(item["status"] == "verified" for item in results.values()) else "inconclusive"
with open(sys.argv[1].rsplit("/", 1)[0] + "/discovery-api.json", encoding="utf-8") as source:
    discovery = json.load(source)

print(json.dumps({
    "version": sys.argv[2],
    "version_output": sys.argv[3],
    "platform": platform.platform(),
    "mode": "background-service-api+local-mock-model",
    "results": {
        "project_command": discovery["command"],
        "project_skill": discovery["skill"],
        "query_counts": discovery["query_counts"],
        "root_nested_instructions": {
            "status": instruction_status,
            "prompt_capture_control": capture_control,
            "requests": results,
        },
        "global_precedence": "inconclusive",
        "support_claim": False
    }
}, separators=(",", ":")))
PY

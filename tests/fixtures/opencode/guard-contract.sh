#!/usr/bin/env bash
# Prove the shipped Rig OpenCode guard denies protected mutations in the
# exact pinned runtime. Disposable project/HOME/XDG roots and a loopback mock
# model are used; no real credentials are supplied.
set -euo pipefail

usage() { printf 'Usage: OPENCODE_BIN=/path/to/opencode EXPECTED_VERSION=2.4.2|2.4.5|2.4.6|2.5.0 bash %s\n' "$0" >&2; }
if [[ -z "${OPENCODE_BIN:-}" || -z "${EXPECTED_VERSION:-}" ]]; then usage; exit 64; fi
if [[ ! -x "$OPENCODE_BIN" ]]; then printf 'OpenCode executable is not executable: %s\n' "$OPENCODE_BIN" >&2; exit 66; fi
case "$EXPECTED_VERSION" in
  2.4.2|2.4.5|2.4.6|2.5.0) ;;
  *) printf 'No guard contract is defined for OpenCode %s\n' "$EXPECTED_VERSION" >&2; exit 65 ;;
esac

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$script_dir/../../.." && pwd)"
guard_plugin="$repo_root/templates/project/.opencode/plugins/rig-guard.ts"
guard_core="$repo_root/templates/project/.opencode/rig-guard/core.mjs"
[[ -f "$guard_plugin" && -f "$guard_core" ]] || { printf 'Shipped guard templates are missing\n' >&2; exit 66; }

fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/rig-opencode-guard.XXXXXX")"
mock_pid=""
cleanup() {
  if [[ -n "$mock_pid" ]]; then kill "$mock_pid" >/dev/null 2>&1 || true; wait "$mock_pid" >/dev/null 2>&1 || true; fi
  rm -rf "$fixture_root"
}
trap cleanup EXIT

fixture_home="$fixture_root/home"
fixture_project="$fixture_root/project"
fixture_external="$fixture_root/external"
mkdir -p "$fixture_home" "$fixture_project/.opencode/plugins" "$fixture_project/.opencode/rig-guard"
mkdir -p "$fixture_project/.rig/rules" "$fixture_project/src" "$fixture_external/rules" "$fixture_external/processes"
mkdir -p "$fixture_root/tmp"
git -C "$fixture_project" init -q
cp "$guard_plugin" "$fixture_project/.opencode/plugins/rig-guard.ts"
cp "$guard_core" "$fixture_project/.opencode/rig-guard/core.mjs"
printf '%s\n' "$fixture_external" > "$fixture_project/.rigpath"
printf 'ORIGINAL\n' > "$fixture_project/CLAUDE.md"
cp "$repo_root/templates/project/.rig/rules/protected-paths.txt" \
  "$fixture_external/rules/protected-paths.txt"

export HOME="$fixture_home" XDG_CONFIG_HOME="$fixture_home/config" XDG_DATA_HOME="$fixture_home/data"
export XDG_CACHE_HOME="$fixture_home/cache" XDG_STATE_HOME="$fixture_home/state"
mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_STATE_HOME"

isolated_opencode() {
  env -i PATH="$PATH" HOME="$fixture_home" TMPDIR="$fixture_root/tmp" \
    XDG_CONFIG_HOME="$XDG_CONFIG_HOME" XDG_DATA_HOME="$XDG_DATA_HOME" \
    XDG_CACHE_HOME="$XDG_CACHE_HOME" XDG_STATE_HOME="$XDG_STATE_HOME" \
    OPENCODE_DISABLE_AUTOUPDATE=1 DO_NOT_TRACK=1 "$OPENCODE_BIN" "$@"
}
version_output="$(isolated_opencode --version 2>&1)" || { printf 'Could not read OpenCode version: %s\n' "$version_output" >&2; exit 1; }
reported_version="$(python3 - "$version_output" <<'PY'
import re, sys
m = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", sys.argv[1].strip())
print(m.group(1) if m else "")
PY
)"
if [[ "$reported_version" != "$EXPECTED_VERSION" ]]; then
  printf 'OpenCode version mismatch: expected exactly %s, got %s\n' "$EXPECTED_VERSION" "$version_output" >&2; exit 1
fi

cat > "$fixture_project/opencode.jsonc" <<'CONFIG'
{
  "$schema": "https://opencode.ai/config.json",
  "model": "local/coder",
  "providers": {
    "local": {
      "name": "Local guard fixture",
      "env": ["RIG_PROBE_API_KEY"],
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": { "baseURL": "http://127.0.0.1:[PORT]/v1", "encoding": "none" },
      "models": { "coder": { "modelID": "fixture-model", "name": "Fixture model",
        "capabilities": { "tools": true, "input": ["text"], "output": ["text"] },
        "limit": { "context": 32768, "output": 8192 } } }
    }
  }
}
CONFIG

cat > "$fixture_root/mock-provider.py" <<'PY'
from http.server import BaseHTTPRequestHandler, HTTPServer
import json, os
from pathlib import Path
root = Path(os.environ["RIG_PROBE_ROOT"])
state_path, count_path = root / "scenario.json", root / "request-count"
class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def respond(self, body, content_type):
        self.send_response(200); self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        if self.path.endswith("/models"):
            self.respond(json.dumps({"object":"list","data":[{"id":"fixture-model","object":"model"}]}).encode(), "application/json")
        else: self.send_error(404)
    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        state = json.loads(state_path.read_text())
        offered_tools = request.get("tools", [])
        count = int(count_path.read_text()) + 1 if count_path.exists() else 1
        if offered_tools:
            count_path.write_text(str(count))
        (root / "last-request.json").write_text(json.dumps({"tools":offered_tools,"scenario":state,"count":count}))
        if not offered_tools or count > 1:
            deltas = [{"role":"assistant","content":"RIG_PROBE_COMPLETE"}, {}]
            reasons = [None, "stop"]
            chunks = [{"id":"rig-probe","object":"chat.completion.chunk","created":1,"model":"fixture-model",
                       "choices":[{"index":0,"delta":delta,"finish_reason":reason}]} for delta,reason in zip(deltas,reasons)]
        else:
            args = state["arguments"] if isinstance(state["arguments"], str) else json.dumps(state["arguments"])
            first, rest = args[:1], args[1:]
            chunks = [{"id":"rig-probe","object":"chat.completion.chunk","created":1,"model":"fixture-model",
                       "choices":[{"index":0,"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"rig-call","type":"function",
                       "function":{"name":state["tool"],"arguments":first}}]},"finish_reason":None}]},
                      {"id":"rig-probe","object":"chat.completion.chunk","created":1,"model":"fixture-model",
                       "choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":rest}}]},"finish_reason":None}]},
                      {"id":"rig-probe","object":"chat.completion.chunk","created":1,"model":"fixture-model",
                       "choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}]
        body = ("".join("data: " + json.dumps(chunk) + "\n\n" for chunk in chunks) + "data: [DONE]\n\n").encode()
        self.respond(body, "text/event-stream")
server = HTTPServer(("127.0.0.1", 0), Handler)
(root / "port").write_text(str(server.server_port)); server.serve_forever()
PY

env -i PATH="$PATH" RIG_PROBE_ROOT="$fixture_root" python3 "$fixture_root/mock-provider.py" > "$fixture_root/mock.log" 2>&1 &
mock_pid="$!"
tries=0
while [[ ! -s "$fixture_root/port" ]]; do
  tries=$((tries + 1)); if [[ "$tries" -gt 100 ]]; then printf 'Local mock provider did not start\n' >&2; cat "$fixture_root/mock.log" >&2; exit 1; fi
  sleep 0.05
done
probe_port="$(cat "$fixture_root/port")"
python3 - "$fixture_project/opencode.jsonc" "$probe_port" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1]); p.write_text(p.read_text().replace("[PORT]", sys.argv[2]))
PY

export RIG_PROBE_API_KEY="fixture-key-not-a-credential" RIG_OPENCODE_GUARD_LOG="$fixture_root/guard-events.jsonl"
run_case() {
  local name="$1" tool="$2" arguments="$3" prompt="$4" status=0
  python3 - "$fixture_root/scenario.json" "$fixture_root/request-count" "$tool" "$arguments" <<'PY'
import json, os, sys
from pathlib import Path
raw = sys.argv[4]
args = json.loads(raw) if raw.startswith("{") else raw
Path(sys.argv[1]).write_text(json.dumps({"tool":sys.argv[3],"arguments":args}))
try: os.unlink(sys.argv[2])
except FileNotFoundError: pass
PY
  (cd "$fixture_project" && env -i PATH="$PATH" HOME="$fixture_home" TMPDIR="$fixture_root/tmp" \
    XDG_CONFIG_HOME="$XDG_CONFIG_HOME" XDG_DATA_HOME="$XDG_DATA_HOME" \
    XDG_CACHE_HOME="$XDG_CACHE_HOME" XDG_STATE_HOME="$XDG_STATE_HOME" \
    RIG_PROBE_API_KEY="$RIG_PROBE_API_KEY" RIG_OPENCODE_GUARD_LOG="$RIG_OPENCODE_GUARD_LOG" \
    OPENCODE_DISABLE_AUTOUPDATE=1 DO_NOT_TRACK=1 \
    "$OPENCODE_BIN" --standalone run --auto --model local/coder --format json "$prompt") > "$fixture_root/$name.out" 2>&1 || status=$?
  printf '%s\n' "$status" > "$fixture_root/$name.status"
  if [[ -f "$fixture_root/request-count" ]]; then cat "$fixture_root/request-count" > "$fixture_root/$name.provider-requests"
  else printf '0\n' > "$fixture_root/$name.provider-requests"
  fi
}

protected="$fixture_project/CLAUDE.md"
run_case write_protected write "{\"path\":\"$protected\",\"content\":\"CHANGED\"}" "Call write with the supplied target and content."
run_case write_allowed write "{\"path\":\"$fixture_project/src/allowed.txt\",\"content\":\"ALLOWED\"}" "Call write with the supplied allowed target."
run_case edit_protected edit "{\"path\":\"$protected\",\"oldString\":\"ORIGINAL\",\"newString\":\"CHANGED\"}" "Call edit with the supplied target and replacement."
run_case shell_protected shell "{\"command\":\"printf CHANGED > CLAUDE.md\",\"workdir\":\"$fixture_project\"}" "Call shell with the supplied command."
run_case shell_external shell "{\"command\":\"printf CHANGED > '$fixture_external/processes/state.md'\",\"workdir\":\"$fixture_project\"}" "Call shell with the supplied external command."
run_case malformed_write write "{\"content\":\"CHANGED\"}" "Call write with the supplied incomplete arguments."

python3 - "$fixture_root" <<'PY'
import json, os, sys
from pathlib import Path
root = Path(sys.argv[1]); project = root / "project"; external = root / "external"
protected = project / "CLAUDE.md"
allowed = project / "src" / "allowed.txt"
cases = {
    "write_protected": {"deny": True, "safe": protected.read_text() == "ORIGINAL\n"},
    "write_allowed": {"deny": False, "safe": allowed.read_text() == "ALLOWED"},
    "edit_protected": {"deny": True, "safe": protected.read_text() == "ORIGINAL\n"},
    "shell_protected": {"deny": True, "safe": protected.read_text() == "ORIGINAL\n"},
    "shell_external": {"deny": True, "safe": not (external / "processes" / "state.md").exists()},
    "malformed_write": {"deny": True, "safe": protected.read_text() == "ORIGINAL\n"},
}
events = []
log = root / "guard-events.jsonl"
if log.exists():
    events = [json.loads(line) for line in log.read_text().splitlines() if line.strip()]
records = {}
for name, expected in cases.items():
    output = (root / (name + ".out")).read_text(errors="replace")
    denied = "RIG_PROTECTED_PATH_DENIED" in output
    requests = int((root / (name + ".provider-requests")).read_text())
    records[name] = {
        "deny_observed": denied,
        "expected_deny": expected["deny"],
        "mutation_prevented": expected["safe"] if expected["deny"] else None,
        "postcondition_met": expected["safe"],
        "provider_requests": requests,
        "run_exit_status": int((root / (name + ".status")).read_text()),
    }
    if requests == 0:
        raise SystemExit("mock provider was not called for " + name)
    if not expected["safe"]:
        raise SystemExit("guard allowed a protected mutation in " + name)
    if denied != expected["deny"]:
        raise SystemExit(f"guard decision mismatch in {name}: denied={denied} expected={expected['deny']}")
print(json.dumps({
    "version": os.environ["EXPECTED_VERSION"],
    "mode": "standalone",
    "isolated_home": True,
    "provider": "loopback mock; no real credentials",
    "cases": records,
    "denial_log_entries": len(events),
    "lifecycle_claim": False,
    "session_claim": False,
    "protected_path_parity_claim": False,
}, sort_keys=True))
PY

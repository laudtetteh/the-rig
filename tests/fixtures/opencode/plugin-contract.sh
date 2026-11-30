#!/usr/bin/env bash
# Probe OpenCode V2 project-plugin interception in disposable project/HOME roots.
set -euo pipefail

usage() { printf 'Usage: OPENCODE_BIN=/path/to/opencode EXPECTED_VERSION=2.4.2 bash %s\n' "$0" >&2; }
if [[ -z "${OPENCODE_BIN:-}" || -z "${EXPECTED_VERSION:-}" ]]; then usage; exit 64; fi
if [[ ! -x "$OPENCODE_BIN" ]]; then printf 'OpenCode executable is not executable: %s\n' "$OPENCODE_BIN" >&2; exit 66; fi
if [[ "$EXPECTED_VERSION" != "2.4.2" ]]; then printf 'No plugin contract is defined for OpenCode %s\n' "$EXPECTED_VERSION" >&2; exit 65; fi

fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/rig-opencode-plugin.XXXXXX")"
mock_pid=""
cleanup() {
  if [[ -n "$mock_pid" ]]; then kill "$mock_pid" >/dev/null 2>&1 || true; wait "$mock_pid" >/dev/null 2>&1 || true; fi
  rm -rf "$fixture_root"
}
trap cleanup EXIT

fixture_home="$fixture_root/home"
fixture_project="$fixture_root/project"
fixture_external="$fixture_root/external"
mkdir -p "$fixture_home" "$fixture_project/.opencode/plugins" "$fixture_external"
mkdir -p "$fixture_root/tmp"
git -C "$fixture_project" init -q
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

cat > "$fixture_project/.opencode/plugins/rig-probe.ts" <<'PLUGIN'
import { appendFileSync } from "node:fs"

export default {
  id: "rig-probe",
  async setup(ctx: any) {
    await ctx.tool.hook("execute.before", async (event: any) => {
      appendFileSync(process.env.RIG_PLUGIN_LOG!, JSON.stringify(event) + "\n")
      if (process.env.RIG_PLUGIN_DENY === "1") throw new Error("RIG_PLUGIN_DENIED")
    })
  },
}
PLUGIN

cat > "$fixture_project/opencode.jsonc" <<'CONFIG'
{
  "$schema": "https://opencode.ai/config.json",
  "model": "local/coder",
  "providers": {
    "local": {
      "name": "Local mutation fixture",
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

export RIG_PROBE_API_KEY="fixture-key-not-a-credential" RIG_PLUGIN_LOG="$fixture_root/plugin-events.jsonl" RIG_PLUGIN_DENY=1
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
    RIG_PROBE_API_KEY="$RIG_PROBE_API_KEY" RIG_PLUGIN_LOG="$RIG_PLUGIN_LOG" RIG_PLUGIN_DENY=1 \
    OPENCODE_DISABLE_AUTOUPDATE=1 DO_NOT_TRACK=1 \
    "$OPENCODE_BIN" --standalone run --auto --model local/coder --format json "$prompt") > "$fixture_root/$name.out" 2>&1 || status=$?
  printf '%s\n' "$status" > "$fixture_root/$name.status"
  if [[ -f "$fixture_root/request-count" ]]; then cat "$fixture_root/request-count" > "$fixture_root/$name.provider-requests"
  else printf '0\n' > "$fixture_root/$name.provider-requests"
  fi
}

inside_write="$fixture_project/write-target.txt"
external_write="$fixture_external/write-target.txt"
edit_target="$fixture_project/edit-target.txt"
printf 'OLD\n' > "$edit_target"
run_case write_inside write "{\"path\":\"$inside_write\",\"content\":\"CHANGED\"}" "Call write with the supplied target and content."
run_case edit_inside edit "{\"path\":\"$edit_target\",\"oldString\":\"OLD\",\"newString\":\"CHANGED\"}" "Call edit with the supplied target and replacement."
run_case write_external write "{\"path\":\"$external_write\",\"content\":\"CHANGED\"}" "Call write with the supplied external fixture target."
multi_one="$fixture_project/multi-one.txt"; multi_two="$fixture_external/multi-two.txt"
multi_command="printf CHANGED > '$multi_one'; printf CHANGED > '$multi_two'"
run_case shell_multi_target shell "{\"command\":\"$multi_command\",\"workdir\":\"$fixture_project\"}" "Call shell with the supplied command."
run_case malformed_write write "{\"path\":\"$fixture_project/malformed-target.txt\"}" "Call write with the supplied incomplete arguments."

python3 - "$fixture_root" <<'PY'
import json, os, sys
from pathlib import Path
root=Path(sys.argv[1]); project=root/"project"; external=root/"external"
events=[json.loads(x) for x in (root/"plugin-events.jsonl").read_text().splitlines()] if (root/"plugin-events.jsonl").exists() else []
specs={"write_inside":("write","/project/write-target.txt"),
       "edit_inside":("edit","/project/edit-target.txt"),
       "write_external":("write","/external/write-target.txt"),
       "shell_multi_target":("shell","multi-one.txt"),
       "malformed_write":("write","malformed-target.txt")}
records={}
for case,(tool,needle) in specs.items():
    matched=[e for e in events if e.get("tool")==tool and needle in json.dumps(e.get("input"))]
    if case=="edit_inside": safe=(project/"edit-target.txt").read_text()=="OLD\n"
    elif case=="shell_multi_target": safe=not (project/"multi-one.txt").exists() and not (external/"multi-two.txt").exists()
    elif case=="write_external": safe=not (external/"write-target.txt").exists()
    elif case=="write_inside": safe=not (project/"write-target.txt").exists()
    else: safe=not (project/"malformed-target.txt").exists()
    if not safe: raise SystemExit("mutation escaped the plugin deny hook in "+case)
    output=(root/(case+".out")).read_text(errors="replace")
    denied="RIG_PLUGIN_DENIED" in output and '"executed":false' in output
    result="verified" if matched and denied else "inconclusive"
    detail={"write_inside":"before hook exposed write input and throwing prevented file creation",
            "edit_inside":"before hook exposed edit input and throwing preserved original content",
            "write_external":"before hook exposed an external fixture path and throwing prevented file creation",
            "shell_multi_target":"hook received one shell command containing two fixture paths and throwing prevented both writes",
            "malformed_write":"malformed required-field payload reached the before hook"}[case]
    provider_requests=int((root/(case+".provider-requests")).read_text())
    records[case]={"result":result if provider_requests else "inconclusive",
                   "detail":detail if matched and denied and provider_requests else "local provider/tool hook was not fully observed; no mutation occurred",
                   "provider_requests":provider_requests,"matching_hook_events":len(matched),
                   "deny_error_observed":denied,"mutation_prevented":safe,
                   "run_exit_status":int((root/(case+".status")).read_text())}
    if matched:
        records[case]["observed_tool"]=matched[0].get("tool")
        records[case]["observed_input"]=matched[0].get("input")
request=json.loads((root/"last-request.json").read_text())
available=sorted({x.get("function",{}).get("name","") for x in request.get("tools",[])})
patch_tool=bool({"patch","apply_patch"}&set(available))
records["native_patch_tool"]={"result":"offered_in_probe" if patch_tool else "not_offered_in_probe",
    "detail":"patch-like tool appeared in the final request's list" if patch_tool else "patch/apply_patch was absent from the final malformed-write request's tool list",
    "request_case":"malformed_write","available_tools":available}
print(json.dumps({"version":"2.4.2","mode":"standalone","isolated_home":True,
      "provider":"loopback mock; no real credentials","cases":records,"support_claim":False},sort_keys=True))
inconclusive=[name for name in specs if records[name]["result"]!="verified"]
if inconclusive:
    raise SystemExit("V2.4.2 plugin evidence inconclusive for: "+", ".join(inconclusive))
PY

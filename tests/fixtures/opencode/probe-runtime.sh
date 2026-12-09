#!/usr/bin/env bash
# Run one version-pinned OpenCode probe with an isolated home and XDG state.
set -euo pipefail

usage() {
  printf 'Usage: OPENCODE_BIN=/path/to/opencode EXPECTED_VERSION=x.y.z bash %s\n' "$0" >&2
}

if [[ -z "${OPENCODE_BIN:-}" || -z "${EXPECTED_VERSION:-}" ]]; then
  usage
  exit 64
fi
if [[ ! -x "$OPENCODE_BIN" ]]; then
  printf 'OpenCode executable is not executable: %s\n' "$OPENCODE_BIN" >&2
  exit 66
fi
case "$EXPECTED_VERSION" in
  1.18.10|2.4.2|2.4.6|2.5.0) ;;
  *) printf 'No fixture contract is defined for OpenCode %s\n' "$EXPECTED_VERSION" >&2; exit 65 ;;
esac

fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/rig-opencode-runtime.XXXXXX")"
service_configured=0
cleanup() {
  if [[ "${service_configured:-0}" == "1" ]]; then
    env HOME="$fixture_home" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" \
      XDG_DATA_HOME="$XDG_DATA_HOME" XDG_CACHE_HOME="$XDG_CACHE_HOME" \
      XDG_STATE_HOME="$XDG_STATE_HOME" "$OPENCODE_BIN" service stop \
      >/dev/null 2>&1 || true
  fi
  rm -rf "$fixture_root"
}
trap cleanup EXIT
fixture_home="$fixture_root/home"
fixture_project="$fixture_root/project"
mkdir -p "$fixture_home" "$fixture_project"
export HOME="$fixture_home"
export XDG_CONFIG_HOME="$fixture_home/config"
export XDG_DATA_HOME="$fixture_home/data"
export XDG_CACHE_HOME="$fixture_home/cache"
export XDG_STATE_HOME="$fixture_home/state"

version_output="$("$OPENCODE_BIN" --version 2>&1)" || {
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
  printf 'OpenCode version mismatch: expected exactly %s, got %s\n' "$EXPECTED_VERSION" "$version_output" >&2
  exit 1
fi

mkdir -p "$fixture_project/.opencode/skills/rig-probe"
cat > "$fixture_project/.opencode/skills/rig-probe/SKILL.md" <<'SKILL'
---
name: rig-probe
description: isolated runtime probe
---
Emit OPENCODE_SKILL_PROBE only.
SKILL

if [[ "$EXPECTED_VERSION" == "1.18.10" ]]; then
  help_output="$("$OPENCODE_BIN" --help 2>&1)" || {
    printf 'OpenCode V1 help failed: %s\n' "$help_output" >&2
    exit 1
  }
  if [[ "$help_output" == *"--standalone"* ]]; then
    printf 'V1 1.18.10 unexpectedly exposes --standalone; review its mode contract\n' >&2
    exit 1
  fi
  mkdir -p "$fixture_project/.opencode/command"
  cat > "$fixture_project/.opencode/command/rig-probe.md" <<'COMMAND'
---
description: isolated runtime probe
---
Emit OPENCODE_COMMAND_PROBE only.
COMMAND
  cat > "$fixture_project/opencode.json" <<'CONFIG'
{
  "$schema": "https://opencode.ai/config.json",
  "permission": { "edit": "deny" }
}
CONFIG
  config_output="$(cd "$fixture_project" && "$OPENCODE_BIN" debug config 2>&1)" || {
    printf 'OpenCode V1 debug config failed: %s\n' "$config_output" >&2
    exit 1
  }
  skills_output="$(cd "$fixture_project" && "$OPENCODE_BIN" debug skill 2>&1)" || {
    printf 'OpenCode V1 debug skill failed: %s\n' "$skills_output" >&2
    exit 1
  }
  python3 - "$config_output" "$skills_output" <<'PY'
import json
import sys

config, skills = sys.argv[1:]
resolved = json.loads(config)
skill_list = json.loads(skills)
command = resolved.get("command", {}).get("rig-probe", {})
if command.get("template") != "Emit OPENCODE_COMMAND_PROBE only.":
    raise SystemExit("V1 did not discover the project rig-probe command")
if not any(item.get("name") == "rig-probe" for item in skill_list):
    raise SystemExit("V1 did not discover the project rig-probe skill")
PY
  mode="default-only"
  discovery_result="V1 project command and skill discovery observed; CLI help exposes no --standalone mode"
else
  mkdir -p "$fixture_project/.opencode/commands"
  cat > "$fixture_project/.opencode/commands/rig-probe.md" <<'COMMAND'
---
description: isolated runtime probe
---
Emit OPENCODE_COMMAND_PROBE only.
COMMAND
  cat > "$fixture_project/opencode.jsonc" <<'CONFIG'
{
  "$schema": "https://opencode.ai/config.json",
  "model": "opencode/test-model",
  "permissions": [
    { "action": "edit", "resource": "CLAUDE.md", "effect": "deny" },
  ],
}
CONFIG
  service_port="${OPENCODE_PROBE_PORT:-$(python3 - <<'PY'
import socket

with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    print(sock.getsockname()[1])
PY
 )}"
  "$OPENCODE_BIN" service set hostname 127.0.0.1 >/dev/null
  "$OPENCODE_BIN" service set port "$service_port" >/dev/null
  service_configured=1
  service_config="$(cd "$fixture_project" && "$OPENCODE_BIN" debug config 2>&1)" || {
    printf 'OpenCode V2 background-service debug config failed: %s\n' "$service_config" >&2
    exit 1
  }
  service_sessions="$(cd "$fixture_project" && "$OPENCODE_BIN" session list --format json 2>&1)" || {
    printf 'OpenCode V2 background-service session list failed: %s\n' "$service_sessions" >&2
    exit 1
  }
  python3 - "$fixture_project" "$service_config" "$service_sessions" <<'PY'
import json
import sys

project, config, sessions = sys.argv[1:]
sources = json.loads(config)
if not any(
    item.get("type") == "document"
    and item.get("path", "").endswith("/opencode.jsonc")
    and item.get("info", {}).get("permissions", [{}])[0].get("effect") == "deny"
    for item in sources
):
    raise SystemExit("V2 did not parse the project JSONC permission fixture")
if json.loads(sessions) != []:
    raise SystemExit("V2 fresh background-service session list was not empty")
PY
  "$OPENCODE_BIN" service stop >/dev/null
  service_configured=0
  standalone_config="$(cd "$fixture_project" && "$OPENCODE_BIN" --standalone debug config 2>&1)" || {
    printf 'OpenCode V2 standalone debug config failed: %s\n' "$standalone_config" >&2
    exit 1
  }
  standalone_sessions="$(cd "$fixture_project" && "$OPENCODE_BIN" session list --standalone --format json 2>&1)" || {
    printf 'OpenCode V2 standalone session list failed: %s\n' "$standalone_sessions" >&2
    exit 1
  }
  python3 - "$fixture_project" "$standalone_config" "$standalone_sessions" <<'PY'
import json
import sys

project, config, sessions = sys.argv[1:]
sources = json.loads(config)
if not any(
    item.get("type") == "document"
    and item.get("path", "").endswith("/opencode.jsonc")
    and item.get("info", {}).get("permissions", [{}])[0].get("effect") == "deny"
    for item in sources
):
    raise SystemExit("V2 standalone mode did not parse the project JSONC fixture")
if json.loads(sessions) != []:
    raise SystemExit("V2 fresh standalone session list was not empty")
PY
  mode="background-service+standalone"
  discovery_result="V2 JSONC config parsing and empty session lists observed in background-service and standalone modes; command and skill discovery remain inconclusive"
fi

path_output="$(cd "$fixture_project" && "$OPENCODE_BIN" debug paths 2>&1)" || {
  printf 'OpenCode debug paths failed: %s\n' "$path_output" >&2
  exit 1
}
python3 - "$fixture_home" "$path_output" <<'PY'
import os
import sys

home, output = sys.argv[1:]
required = ("home", "data", "cache", "config", "state", "log")
paths = {}
for line in output.splitlines():
    fields = line.split(None, 1)
    if len(fields) == 2:
        paths[fields[0]] = fields[1]
missing = [name for name in required if name not in paths]
if missing:
    raise SystemExit("debug paths omitted: " + ", ".join(missing))
home_real = os.path.realpath(home)
for name in ("home", "data", "cache", "config", "state", "log", "bin", "repos", "db"):
    if name not in paths:
        continue
    path_real = os.path.realpath(paths[name])
    if os.path.commonpath((home_real, path_real)) != home_real:
        raise SystemExit(f"OpenCode {name} path escaped isolated HOME: {paths[name]}")
PY

printf '{"version":"%s","expected_version":"%s","platform":"%s","mode":"%s","isolated_home":true,"observed":"%s"}\n' \
  "$(printf '%s' "$version_output" | tr -d '\n' | sed 's/"/\\"/g')" \
  "$EXPECTED_VERSION" "$(uname -srm)" "$mode" "$discovery_result"

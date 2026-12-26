#!/usr/bin/env bats
#
# tests/test_redact_secrets_hook.bats — #1207 Claude-only opt-in stateless
# PostToolUse tool-output secret redaction pilot.
#
# The hook is disabled unless RIG_TOOL_OUTPUT_REDACT=1. These tests cover the
# opt-in gate, pattern hits and misses, Bash and MCP response shape
# preservation, fail-visible "not redacted" warnings, no raw secret in output
# or logs, settings wiring (one output-rewriting hook beside post-tool.sh),
# and the installer's fresh/merge wiring.

setup() {
  REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  HOOK="$REPO_ROOT/templates/project/.claude/hooks/redact-secrets.sh"
  SETTINGS="$REPO_ROOT/templates/project/.claude/settings.json"
  INSTALLER="$REPO_ROOT/install.sh"
  BASH_BIN="$(command -v bash)"

  CASE="$BATS_TEST_TMPDIR/case"
  mkdir -p "$CASE"
  PAYLOAD="$CASE/payload.json"
  OUT="$CASE/output.json"
  SESSION_LOG="$CASE/session.log"

  repeat_chars() {
    local unit="$1" count="$2" out="" i=0
    while [ "$i" -lt "$count" ]; do
      out="${out}${unit}"
      i=$((i + 1))
    done
    printf '%s' "$out"
  }

  export GH_TOKEN="ghp_$(repeat_chars A1 18)"
  export GH_PAT="github_pat_$(repeat_chars B2 12)"
  export OPENAI_KEY="sk-$(repeat_chars C3 10)"
  export SLACK_TOKEN="xoxb-$(repeat_chars D4 6)"
  export AWS_KEY="AKIA$(repeat_chars E5 8)"
  export GOOGLE_KEY="AIza$(repeat_chars F 35)"
  export BEARER_TOKEN="$(repeat_chars G7 12)"
  export PASSWORD_VALUE="hunter2$(repeat_chars X9 2)"
  export API_KEY_VALUE="keyval$(repeat_chars Y8 2)"
  export ACCESS_TOKEN_VALUE="accesstok$(repeat_chars Q7 2)"
  export PRIVATE_KEY_BODY="MIIEowIBAAKCAQEA$(repeat_chars Z 20)"
  local pem_head="-----BEGIN "
  local pem_foot="-----END "
  local pem_tail="PRIVATE KEY-----"
  export PRIVATE_KEY="$(printf '%s\n%s\n%s' \
    "${pem_head}RSA ${pem_tail}" \
    "$PRIVATE_KEY_BODY" \
    "${pem_foot}RSA ${pem_tail}")"
  export OPENSSH_HEADER="${pem_head}OPENSSH ${pem_tail}"
}

run_enabled() {
  local payload_file="$1"
  run env RIG_TOOL_OUTPUT_REDACT=1 RIG_SESSION_LOG="$SESSION_LOG" \
    bash -c 'bash "$1" < "$2"' _ "$HOOK" "$payload_file"
}

run_disabled() {
  local payload_file="$1"
  run env -u RIG_TOOL_OUTPUT_REDACT RIG_SESSION_LOG="$SESSION_LOG" \
    bash -c 'bash "$1" < "$2"' _ "$HOOK" "$payload_file"
}

write_json_payload() {
  local payload_file="$1" expression="$2"
  python3 - "$payload_file" "$expression" <<'PY'
import json
import os
import sys

path, expression = sys.argv[1:]
payload = eval(expression, {"__builtins__": {}}, {
    "os": os,
    "true": True,
    "false": False,
    "null": None,
})
with open(path, "w") as handle:
    json.dump(payload, handle)
PY
}

@test "syntax: redact-secrets.sh has valid bash syntax" {
  run bash -n "$HOOK"
  [ "$status" -eq 0 ]
}

@test "settings: one output-rewriting PostToolUse hook beside the non-rewriting post-tool.sh" {
  run python3 - "$SETTINGS" <<'PY'
import json
import sys

doc = json.load(open(sys.argv[1]))
entries = doc["hooks"]["PostToolUse"]
commands = []
by_matcher = {}
for entry in entries:
    matcher = entry.get("matcher", ".*")
    for hook in entry.get("hooks", []):
        command = hook.get("command", "")
        commands.append(command)
        by_matcher.setdefault(matcher, []).append(hook)

assert sum(c.endswith(".claude/hooks/post-tool.sh") for c in commands) == 1, commands
assert sum(c.endswith(".claude/hooks/redact-secrets.sh") for c in commands) == 1, commands
assert sum("redact-secrets.sh" in c for c in commands) == 1, commands

post_groups = [
    entry for entry in entries
    if any(h.get("command", "").endswith(".claude/hooks/post-tool.sh")
           for h in entry.get("hooks", []))
]
redact_groups = [
    entry for entry in entries
    if any(h.get("command", "").endswith(".claude/hooks/redact-secrets.sh")
           for h in entry.get("hooks", []))
]
assert len(post_groups) == 1 and len(redact_groups) == 1
assert post_groups[0] is not redact_groups[0], "merge would duplicate post-tool.sh"
assert post_groups[0].get("matcher") == ".*"
assert redact_groups[0].get("matcher") == ".*"

for matcher, hooks in by_matcher.items():
    rewriting = [h for h in hooks if "redact-secrets.sh" in h.get("command", "")]
    assert len(rewriting) <= 1, (matcher, rewriting)

hook = redact_groups[0]["hooks"][0]
assert hook.get("type") == "command"
assert 0 < int(hook.get("timeout", 0)) <= 5
PY
  [ "$status" -eq 0 ]
}

@test "opt-in: unset or non-opt-in value leaves output untouched and emits nothing" {
  write_json_payload "$PAYLOAD" \
    '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":{"stdout":"token " + os.environ["GH_TOKEN"]}}'

  run_disabled "$PAYLOAD"
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  run env RIG_TOOL_OUTPUT_REDACT=off RIG_SESSION_LOG="$SESSION_LOG" \
    bash -c 'bash "$1" < "$2"' _ "$HOOK" "$PAYLOAD"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$SESSION_LOG" ]
}

@test "Bash output: secret values masked and response shape preserved" {
  write_json_payload "$PAYLOAD" \
    '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"toolu_1","tool_input":{"command":"env"},"tool_response":{"stdout":"export GH=" + os.environ["GH_TOKEN"] + "\npassword=" + os.environ["PASSWORD_VALUE"] + "\nnormal line","stderr":"api_key: " + os.environ["API_KEY_VALUE"] + "\n","interrupted":false,"isImage":false,"returnCode":0,"meta":null}}'

  run_enabled "$PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *"$GH_TOKEN"* ]] || return 1
  [[ "$output" != *"$PASSWORD_VALUE"* ]] || return 1
  [[ "$output" != *"$API_KEY_VALUE"* ]] || return 1
  [ ! -e "$SESSION_LOG" ]

  printf '%s' "$output" > "$OUT"
  python3 - "$OUT" <<'PY'
import json
import sys

doc = json.load(open(sys.argv[1]))
out = doc["hookSpecificOutput"]
assert out["hookEventName"] == "PostToolUse"
response = out["updatedToolOutput"]
assert set(response) == {
    "stdout", "stderr", "interrupted", "isImage", "returnCode", "meta"
}
assert response["interrupted"] is False and response["isImage"] is False
assert response["returnCode"] == 0 and response["meta"] is None
assert response["stdout"].count("[REDACTED]") == 2
assert "export GH=[REDACTED]" in response["stdout"]
assert "password=[REDACTED]" in response["stdout"]
assert "normal line" in response["stdout"]
assert response["stderr"] == "api_key: [REDACTED]\n"
PY
}

@test "patterns: token classes, bearer, assignments, and private keys mask; ordinary text survives" {
  python3 - "$PAYLOAD" <<'PY'
import json
import os
import sys

lines = [
    "gh " + os.environ["GH_TOKEN"],
    "ghpat " + os.environ["GH_PAT"],
    "openai " + os.environ["OPENAI_KEY"],
    "slack " + os.environ["SLACK_TOKEN"],
    "aws " + os.environ["AWS_KEY"],
    "google " + os.environ["GOOGLE_KEY"],
    "Authorization: Bearer " + os.environ["BEARER_TOKEN"],
    "password=" + os.environ["PASSWORD_VALUE"],
    '"api_key": "' + os.environ["API_KEY_VALUE"] + '"',
    "access_token=" + os.environ["ACCESS_TOKEN_VALUE"],
    os.environ["PRIVATE_KEY"],
    os.environ["OPENSSH_HEADER"],
    "ordinary: token count is 5; task-runner ok; sk-short stays",
]
payload = {
    "hook_event_name": "PostToolUse",
    "tool_name": "Read",
    "tool_response": "\n".join(lines),
}
json.dump(payload, open(sys.argv[1], "w"))
PY

  run_enabled "$PAYLOAD"
  [ "$status" -eq 0 ]
  for value in "$GH_TOKEN" "$GH_PAT" "$OPENAI_KEY" "$SLACK_TOKEN" \
    "$AWS_KEY" "$GOOGLE_KEY" "$BEARER_TOKEN" "$PASSWORD_VALUE" \
    "$API_KEY_VALUE" "$ACCESS_TOKEN_VALUE" "$PRIVATE_KEY_BODY"; do
    [[ "$output" != *"$value"* ]] || { echo "leaked: $value"; return 1; }
  done
  [ ! -e "$SESSION_LOG" ]

  printf '%s' "$output" > "$OUT"
  python3 - "$OUT" <<'PY'
import json
import sys

doc = json.load(open(sys.argv[1]))
out = doc["hookSpecificOutput"]
assert out["hookEventName"] == "PostToolUse"
response = out["updatedToolOutput"]
assert isinstance(response, str)
assert "[REDACTED PRIVATE KEY]" in response
assert "BEGIN OPENSSH" not in response
assert "-----BEGIN" not in response
assert "gh [REDACTED]" in response
assert "ghpat [REDACTED]" in response
assert "openai [REDACTED]" in response
assert "slack [REDACTED]" in response
assert "aws [REDACTED]" in response
assert "google [REDACTED]" in response
assert "Authorization: Bearer [REDACTED]" in response
assert "password=[REDACTED]" in response
assert '"api_key": "[REDACTED]"' in response
assert "access_token=[REDACTED]" in response
assert "ordinary: token count is 5; task-runner ok; sk-short stays" in response
PY
}

@test "locale: non-ASCII output and redaction survive PYTHONUTF8=0 under LC_ALL=C" {
  python3 - "$PAYLOAD" <<'PY'
import json
import os
import sys

payload = {
    "hook_event_name": "PostToolUse",
    "tool_name": "Bash",
    "tool_response": {"stdout": "café " + os.environ["GH_TOKEN"]},
}
json.dump(payload, open(sys.argv[1], "w", encoding="utf-8"))
PY

  run env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 \
    RIG_TOOL_OUTPUT_REDACT=1 RIG_SESSION_LOG="$SESSION_LOG" \
    bash -c 'bash "$1" < "$2"' _ "$HOOK" "$PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *"$GH_TOKEN"* ]] || return 1

  printf '%s' "$output" > "$OUT"
  python3 - "$OUT" <<'PY'
import json
import sys

response = json.load(open(sys.argv[1], encoding="utf-8"))["hookSpecificOutput"]["updatedToolOutput"]
assert response["stdout"] == "café [REDACTED]", response
PY
}

@test "misses: ordinary output without secret patterns is not rewritten" {
  write_json_payload "$PAYLOAD" \
    '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":{"stdout":"token count is 5\ntask-runner sk-short password: short\nstatus ok","stderr":"","interrupted":false}}'

  run_enabled "$PAYLOAD"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$SESSION_LOG" ]
}

@test "MCP output: content blocks and structured shape preserved; image data not scanned" {
  python3 - "$PAYLOAD" <<'PY'
import json
import os
import sys

image_data = "AKIA" + "Z9" * 8
payload = {
    "hook_event_name": "PostToolUse",
    "tool_name": "mcp__demo__fetch",
    "tool_response": {
        "content": [
            {"type": "text", "text": "Authorization: Bearer " + os.environ["BEARER_TOKEN"]},
            {"type": "image", "data": image_data, "mimeType": "image/png"},
            {"type": "image", "source": {"type": "base64", "data": image_data}},
        ],
        "structuredContent": {
            "nested": [{"token": os.environ["PASSWORD_VALUE"], "n": 2}]
        },
        "isError": False,
    },
}
json.dump(payload, open(sys.argv[1], "w"))
PY

  run_enabled "$PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *"$BEARER_TOKEN"* ]] || return 1
  [[ "$output" != *"$PASSWORD_VALUE"* ]] || return 1

  printf '%s' "$output" > "$OUT"
  python3 - "$OUT" <<'PY'
import json
import sys

image_data = "AKIA" + "Z9" * 8
doc = json.load(open(sys.argv[1]))
out = doc["hookSpecificOutput"]
assert out["hookEventName"] == "PostToolUse"
assert "updatedMCPToolOutput" not in out
response = out["updatedToolOutput"]
assert set(response) == {"content", "structuredContent", "isError"}
assert len(response["content"]) == 3
assert response["content"][0] == {
    "type": "text", "text": "Authorization: Bearer [REDACTED]"
}
assert response["content"][1] == {
    "type": "image", "data": image_data, "mimeType": "image/png"
}
assert response["content"][2] == {
    "type": "image", "source": {"type": "base64", "data": image_data}
}
assert response["structuredContent"]["nested"][0] == {
    "token": "[REDACTED]", "n": 2
}
assert response["isError"] is False
PY
}

@test "fail-visible: oversized payload warns not redacted without echoing the secret" {
  python3 - "$PAYLOAD" "$GH_TOKEN" <<'PY'
import json
import sys

secret = sys.argv[2]
payload = {
    "hook_event_name": "PostToolUse",
    "tool_name": "Bash",
    "tool_response": {"stdout": "x" * (1024 * 1024 + 100) + secret},
}
json.dump(payload, open(sys.argv[1], "w"))
PY

  run_enabled "$PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *"$GH_TOKEN"* ]] || return 1
  [[ "$output" != *"xxxxxxxxxxxxxxxx"* ]] || return 1

  printf '%s' "$output" > "$OUT"
  python3 - "$OUT" <<'PY'
import json
import sys

out = json.load(open(sys.argv[1]))["hookSpecificOutput"]
assert out["hookEventName"] == "PostToolUse"
assert "updatedToolOutput" not in out
assert "not redacted" in out["additionalContext"]
assert "exceeds" in out["additionalContext"]
PY
}

@test "fail-visible: malformed JSON and invalid UTF-8 warn without echoing raw payload" {
  printf '{"tool_response":"%s' "$GH_TOKEN" > "$PAYLOAD"
  run_enabled "$PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *"$GH_TOKEN"* ]] || return 1
  printf '%s' "$output" > "$OUT"
  python3 - "$OUT" <<'PY'
import json
import sys

out = json.load(open(sys.argv[1]))["hookSpecificOutput"]
assert out["hookEventName"] == "PostToolUse"
assert "updatedToolOutput" not in out
assert "not redacted" in out["additionalContext"]
assert "malformed" in out["additionalContext"]
PY

  printf '{"hook_event_name":"PostToolUse","tool_response":{"stdout":"\377%s"}}' "$GH_TOKEN" > "$PAYLOAD"
  run_enabled "$PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *"$GH_TOKEN"* ]] || return 1
  printf '%s' "$output" > "$OUT"
  python3 - "$OUT" <<'PY'
import json
import sys

out = json.load(open(sys.argv[1]))["hookSpecificOutput"]
assert out["hookEventName"] == "PostToolUse"
assert "updatedToolOutput" not in out
assert "not redacted" in out["additionalContext"]
assert "malformed" in out["additionalContext"]
PY
}

@test "fail-visible: missing tool_response warns and writes no logs" {
  python3 - "$PAYLOAD" "$GH_TOKEN" <<'PY'
import json
import sys

json.dump(
    {
        "hook_event_name": "PostToolUse",
        "tool_name": "Bash",
        "tool_input": {"command": "echo " + sys.argv[2]},
    },
    open(sys.argv[1], "w"),
)
PY

  run_enabled "$PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *"$GH_TOKEN"* ]] || return 1
  [ ! -e "$SESSION_LOG" ]

  printf '%s' "$output" > "$OUT"
  python3 - "$OUT" <<'PY'
import json
import sys

out = json.load(open(sys.argv[1]))["hookSpecificOutput"]
assert out["hookEventName"] == "PostToolUse"
assert "updatedToolOutput" not in out
assert "not redacted" in out["additionalContext"]
assert "missing tool_response" in out["additionalContext"]
PY
}

@test "fail-visible: unavailable python3 warns not redacted without touching output" {
  write_json_payload "$PAYLOAD" \
    '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":{"stdout":"token " + os.environ["GH_TOKEN"]}}'
  local empty="$BATS_TEST_TMPDIR/empty-bin"
  mkdir -p "$empty"

  run env PATH="$empty" RIG_TOOL_OUTPUT_REDACT=1 "$BASH_BIN" -c \
    '"$1" "$2" < "$3"' _ "$BASH_BIN" "$HOOK" "$PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *"$GH_TOKEN"* ]] || return 1
  printf '%s' "$output" > "$OUT"
  python3 - "$OUT" <<'PY'
import json
import sys

out = json.load(open(sys.argv[1]))["hookSpecificOutput"]
assert out["hookEventName"] == "PostToolUse"
assert "updatedToolOutput" not in out
assert "not redacted" in out["additionalContext"]
assert "python3 unavailable" in out["additionalContext"]
PY
}

@test "wrong hook event is ignored silently even when enabled" {
  write_json_payload "$PAYLOAD" \
    '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_response":{"stdout":"token " + os.environ["GH_TOKEN"]}}'
  run_enabled "$PAYLOAD"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "install: project install ships the executable hook and merges one redaction entry" {
  local project="$BATS_TEST_TMPDIR/install-project"
  mkdir -p "$project"
  git -C "$project" init -q
  git -C "$project" config user.email test@example.com
  git -C "$project" config user.name Test

  run bash "$INSTALLER" --project-only --target "$project" \
    --project-name Test --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  [ -x "$project/.claude/hooks/redact-secrets.sh" ]
  [ -f "$project/.claude/settings.json" ]
  if grep -q '\[REPO_ROOT\]' "$project/.claude/settings.json"; then return 1; fi

  run bash "$INSTALLER" --project-only --target "$project" \
    --project-name Test --tracking repo --strategy merge
  [ "$status" -eq 0 ]

  python3 - "$project/.claude/settings.json" <<'PY'
import json
import sys

doc = json.load(open(sys.argv[1]))
commands = [
    hook.get("command", "")
    for entry in doc["hooks"]["PostToolUse"]
    for hook in entry.get("hooks", [])
]
assert sum(c.endswith(".claude/hooks/redact-secrets.sh") for c in commands) == 1, commands
assert sum(c.endswith(".claude/hooks/post-tool.sh") for c in commands) == 1, commands
assert not any("[REPO_ROOT]" in c for c in commands), commands
PY
}

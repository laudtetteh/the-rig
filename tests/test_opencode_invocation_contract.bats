#!/usr/bin/env bats
# Project command and experimental skill invocation on the pinned OpenCode V2 runtime.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/invocation-contract.sh"
  TEST_ROOT="$(mktemp -d)"
  FAKE_OPENCODE="$TEST_ROOT/opencode"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

write_fake_opencode() {
  local version="$1"
  cat >"$FAKE_OPENCODE" <<FAKE
#!/usr/bin/env bash
if [[ "\$1" == "--version" ]]; then
  printf 'opencode v$version\\n'
  exit 0
fi
exit 64
FAKE
  chmod +x "$FAKE_OPENCODE"
}

@test "invocation fixture rejects unreviewed OpenCode versions before probing" {
  write_fake_opencode "2.5.0"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION=2.5.0 bash "$FIXTURE"
  [ "$status" -eq 65 ]
  [[ "$output" == *"No invocation contract for OpenCode 2.5.0"* ]] || return 1
}

@test "invocation fixture rejects a binary that drifts from the V2.4.2 pin" {
  write_fake_opencode "2.4.20"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION=2.4.2 bash "$FIXTURE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"OpenCode version mismatch: expected exactly 2.4.2"* ]] || return 1
}

@test "invocation fixture rejects an unreviewed binary build with the same version token" {
  write_fake_opencode "2.4.2"
  run env OPENCODE_BIN="$FAKE_OPENCODE" EXPECTED_VERSION=2.4.2 bash "$FIXTURE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"OpenCode V2.4.2 binary hash mismatch"* ]] || return 1
}

@test "pinned OpenCode invokes project commands and compatibility skills" {
  [ "${OPENCODE_INVOCATION_LIVE:-0}" = "1" ] || skip "set OPENCODE_INVOCATION_LIVE=1 to run the isolated OpenCode V2.4.2 fixture"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must point to the reviewed V2.4.2 binary"
  run env OPENCODE_BIN="$OPENCODE_BIN" EXPECTED_VERSION=2.4.2 bash "$FIXTURE"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json
import sys

evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2"
assert evidence["api_info_version"] == "2.4.2"
assert evidence["isolated_home"] and evidence["isolated_xdg_roots"] and evidence["isolated_project"]
assert evidence["project_config"] == "opencode.jsonc"
assert evidence["support_claim"] is False
assert len(evidence["binary_sha256"]) == 64
expected_commands = {
    "md-command": ("FLAT_MD_COMMAND_MARKER", "ARGUMENT_FLAT"),
    "team/nested-command": ("NESTED_MD_COMMAND_MARKER", "ARGUMENT_NESTED"),
    "json-command": ("JSONC_COMMAND_MARKER", "ARGUMENT_JSONC"),
}
assert len(evidence["commands"]) == len(expected_commands)
for command in evidence["commands"]:
    marker, argument = expected_commands[command["name"]]
    assert command["http_status"] == 204, command
    assert command["persisted_message_count"] >= 1, command
    assert command["persisted_marker"], command
    assert command["persisted_argument"], command
assert evidence["unknown_command"]["http_status"] == 404
assert evidence["unknown_command"]["persisted_message_count"] == 0
assert evidence["unknown_command"]["persisted_marker"] is False
assert evidence["unknown_command"]["persisted_argument"] is False
expected_skills = {
    "md-skill": (".opencode/skills/md-skill/SKILL.md", "OPENCODE_SKILL_MARKER"),
    "agents-skill": (".agents/skills/agents-skill/SKILL.md", "AGENTS_COMPAT_SKILL_MARKER"),
    "claude-skill": (".claude/skills/claude-skill/SKILL.md", "CLAUDE_COMPAT_SKILL_MARKER"),
}
assert len(evidence["skills"]) == len(expected_skills)
for skill in evidence["skills"]:
    source, marker = expected_skills[skill["id"]]
    assert skill["source"] == source
    assert skill["http_status"] == 204, skill
    assert skill["persisted_message_count"] >= 1, skill
    assert skill["persisted_marker"], skill
PY
}

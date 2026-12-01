#!/usr/bin/env bats
#
# tests/test_opencode_permissions.bats — #752 static permission enforcement.
#
# Two different things were conflated in the earlier research:
#
#   1. A model calling a tool directly (`write`, `shell`). The live probe proves
#      the project `deny` stops it, with an `allow` control proving the tool
#      would otherwise have run.
#   2. A command template containing OpenCode's `!`-backtick shell
#      preprocessing, which runs before the prompt and ignores `shell: deny`.
#
# The gap is (2), and the mitigation is that generated Rig commands never use
# that syntax. That is asserted statically here so a new command cannot
# reintroduce it.
#
# #785 workstream D adds the unproven edges: `ask` with no human, an
# external-path rule, and permission reload. `permission-edges-contract.py`
# records them; the gated test below asserts the expected values so a runtime
# change fails instead of silently invalidating the docs.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/permission-contract.py"
  EDGES="$REPO_ROOT/tests/fixtures/opencode/permission-edges-contract.py"
  COMMANDS="$REPO_ROOT/templates/project/.claude/commands"
}

@test "permission fixture is pinned to 2.4.2 and states the boundary" {
  run grep -F 'EXPECTED = "2.4.2"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649' "$FIXTURE"
  [ "$status" -eq 0 ]
  # The probe must keep the allow control that makes a deny result meaningful.
  run grep -F 'for policy in ("deny", "allow")' "$FIXTURE"
  [ "$status" -eq 0 ]
}

@test "no shipped command template uses OpenCode shell preprocessing" {
  # `!` + backtick is evaluated by the runtime before the prompt and runs even
  # when the project declares `shell: deny`. Fenced code blocks are plain text
  # for the agent and are fine; this preprocessor is not.
  run grep -rEl '^!`' "$COMMANDS"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "the OpenCode generator refuses a command body with shell preprocessing" {
  # The mitigation is enforced at generation time, not just by a source grep.
  local src="$BATS_TEST_TMPDIR/src/rig-probe.md" out="$BATS_TEST_TMPDIR/out"
  mkdir -p "$(dirname "$src")" "$out"
  printf -- '---\ndescription: probe\n---\nRIG_BEFORE\n!`printf shell-ran`\nRIG_AFTER\n' > "$src"
  run python3 "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$out" --base-branch main "$src"
  [ "$status" -ne 0 ]
}

@test "V2.4.2 direct tool calls are stopped by a project deny" {
  [ "${RIG_OPENCODE_PERMISSIONS_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_PERMISSIONS_LIVE=1 for the exact installed V2.4.2 permission probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run python3 "$FIXTURE" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2"
assert evidence["enforcement_breached"] == [], evidence
assert evidence["enforcement_inconclusive"] == [], evidence
assert sorted(evidence["enforcement_enforced"]) == ["edit", "shell"], evidence
PY
}

@test "permission-edge fixture pins 2.4.2 and covers ask, external, and reload" {
  run grep -F 'EXPECTED = "2.4.2"' "$EDGES"
  [ "$status" -eq 0 ]
  run grep -F '7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649' "$EDGES"
  [ "$status" -eq 0 ]
  # Each probed edge must keep its control, or the observation proves nothing.
  run grep -F 'def ask_pending' "$EDGES"
  [ "$status" -eq 0 ]
  run grep -F 'def ask_always_then_revoke' "$EDGES"
  [ "$status" -eq 0 ]
  run grep -F '"external-traversal"' "$EDGES"
  [ "$status" -eq 0 ]
  run grep -F 'config_reflected_without_restart' "$EDGES"
  [ "$status" -eq 0 ]
}

@test "V2.4.2 permission edges behave as recorded" {
  [ "${RIG_OPENCODE_PERMISSION_EDGES_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_PERMISSION_EDGES_LIVE=1 for the exact installed V2.4.2 permission-edge probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run python3 "$EDGES" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys

evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2", evidence
cases = {case["case"]: case for case in evidence["cases"]}

pending = cases["ask-pending"]
assert pending["request_appeared"] is True, pending
assert pending["blocked_without_reply"] is True, pending
assert pending["side_effect_observed"] is False, pending
assert pending["request"]["action"] == "edit", pending
assert pending["tool_state_before_reply"][0]["status"] == "running", pending
final = pending["tool_state_after_reject"][0]
assert final["status"] == "error", pending
assert final["error"]["type"] == "aborted", pending
assert "declined" in final["error"]["message"], pending

once = cases["ask-once"]
assert once["request_appeared"] is True, once
assert once["side_effect_observed"] is True, once
assert once["saved_permissions"] == [], once

always = cases["ask-always"]
assert always["first"]["side_effect_observed"] is True, always
assert len(always["saved_after_always"]) == 1, always
assert always["saved_after_always"][0]["action"] == "edit", always
assert always["second_session_auto_approved"] is True, always
assert always["prompt_reappeared_after_revoke"] is True, always

deny = cases["external-deny"]
assert deny["outside"]["exists"] is False, deny
assert deny["outside"]["parts"][0]["error"]["type"] == "permission.rejected", deny
assert deny["inside"]["exists"] is True, deny

allow = cases["external-allow"]
assert allow["outside"]["exists"] is True, allow
assert allow["inside"]["exists"] is False, allow
assert allow["inside"]["parts"][0]["error"]["type"] == "permission.rejected", allow

traversal = cases["external-traversal"]
# A `../external/*` resource is not normalized against the project root, so it
# matches nothing. Recorded so nobody ships a rule that silently does not apply.
assert traversal["outside"]["exists"] is True, traversal

reload = cases["reload"]
assert reload["deny_baseline"]["exists"] is False, reload
assert reload["config_reflected_without_restart"] is True, reload
assert reload["allow_after_config_write"]["exists"] is True, reload
assert reload["api_location_reload_status"] == 204, reload
assert reload["allow_after_api_reload"]["exists"] is True, reload
assert reload["cli_reload"]["exit"] == 0, reload
assert "Configuration reloaded" in reload["cli_reload"]["stdout_tail"], reload

cli_ask = cases["cli-ask"]
assert cli_ask["side_effect_observed"] is False, cli_ask
assert cli_ask["auto_reject_message"] is True, cli_ask
assert cases["cli-allow"]["side_effect_observed"] is True, cases["cli-allow"]
assert cases["cli-ask-auto"]["side_effect_observed"] is True, cases["cli-ask-auto"]
PY
}

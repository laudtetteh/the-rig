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

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/permission-contract.py"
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

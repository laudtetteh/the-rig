#!/usr/bin/env bats
#
# tests/test_828_global_default.bats — issue #828 slice 1.
#
# The machine-global layer used to default to Claude unconditionally, so a
# Codex-only machine failed with "Missing prerequisites: claude" / "Launch
# claude" and never named the selector that works. Slice 1 resolves the global
# provider from the explicit selector, then the recorded selection, then PATH,
# reports the layer truthfully, and never calls a zero-check smoke "passed".
#
# Run with: bats tests/test_828_global_default.bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  STUB_BIN="$TEST_ROOT/bin"
  mkdir -p "$TEST_HOME" "$STUB_BIN"

  printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/codex"
  printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/claude"
  printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/gh"
  printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/jq"
  chmod +x "$STUB_BIN/codex" "$STUB_BIN/claude" "$STUB_BIN/gh" "$STUB_BIN/jq"
  # Never touch a developer's real global roots (the reviewer's finding): a
  # Codex user commonly exports CODEX_HOME, which would receive the skills.
  export CODEX_HOME="$TEST_HOME/.codex"
  export CLAUDE_CONFIG_DIR="$TEST_HOME/.claude"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

# _preflight BIN_DIR MISSING AGENT_ARGS...
_preflight() {
  local bin_dir="$1" missing="$2"
  shift 2
  run env HOME="$TEST_HOME" PATH="$bin_dir:/usr/bin:/bin" \
    _RIG_TEST_MISSING_COMMANDS="$missing" \
    bash "$INSTALLER" --global-only --preflight "$@" </dev/null
}

_global_agents() {
  printf '%s' "$1" | python3 -c 'import json,sys; print(",".join(json.load(sys.stdin)["layers"]["global"]["agents"]))'
}

@test "a Codex-only machine selects Codex without naming a missing claude dep (#828)" {
  _preflight "$STUB_BIN" claude --json
  [ "$status" -eq 0 ]
  [ "$(_global_agents "$output")" = "codex" ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert [x["id"] for x in d["dependencies"] if x["classification"] != "optional"].count("claude") == 0, d["dependencies"]
assert d["next_steps"] == ["Launch codex"], d["next_steps"]
'
}

@test "no CLI anywhere fails with a message naming the working selectors (#828)" {
  mkdir -p "$TEST_ROOT/empty-bin"
  _preflight "$TEST_ROOT/empty-bin" claude,codex
  [ "$status" -eq 1 ]
  [[ "$output" == *"--global-agent claude|codex|both|none"* ]] || return 1
  [[ "$output" == *"--project-agent claude|codex|opencode"* ]] || return 1
  [[ "$output" != *"Launch claude"* ]] || return 1
}

@test "an explicit missing claude names the Codex selector (#828)" {
  _preflight "$STUB_BIN" claude --global-agent claude
  [ "$status" -eq 1 ]
  [[ "$output" == *"--global-agent codex"* ]] || return 1
  [[ "$output" != *"Launch claude"* ]] || return 1
}

@test "an explicit both keeps the missing provider missing and never drops it (#828)" {
  _preflight "$STUB_BIN" claude --global-agent both
  [ "$status" -eq 1 ]
  [[ "$output" == *"Missing prerequisites: claude"* ]] || return 1
  [[ "$output" != *"Missing prerequisites: codex"* ]] || return 1
}

@test "an explicit selector beats PATH detection (#828)" {
  _preflight "$STUB_BIN" "" --global-agent claude --json
  [ "$status" -eq 0 ]
  [ "$(_global_agents "$output")" = "claude" ]
}

@test "a recorded Codex selection survives a later Claude install (#828)" {
  # First run installs Codex and records it.
  run env HOME="$TEST_HOME" PATH="$STUB_BIN:/usr/bin:/bin" \
    _RIG_TEST_MISSING_COMMANDS=claude \
    bash "$INSTALLER" --global-only --strategy merge </dev/null
  [ "$status" -eq 0 ]
  grep -q '"codex"' "$TEST_HOME/.rig/install-targets.json"

  # A Claude binary now exists, but no selector: the recorded provider wins.
  _preflight "$STUB_BIN" "" --json
  [ "$status" -eq 0 ]
  [ "$(_global_agents "$output")" = "codex" ]
}

@test "a Claude-only machine keeps installing the Claude layer by default (#828)" {
  _preflight "$STUB_BIN" codex --json
  [ "$status" -eq 0 ]
  [ "$(_global_agents "$output")" = "claude" ]
}

@test "the Codex done summary is truthful about what is not installed (#828)" {
  run env HOME="$TEST_HOME" PATH="$STUB_BIN:/usr/bin:/bin" \
    _RIG_TEST_MISSING_COMMANDS=claude \
    bash "$INSTALLER" --global-only --strategy merge </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Codex personal skills are installed under"* ]] || return 1
  [[ "$output" == *"No global Codex instruction file or rig-rules are written yet."* ]] || return 1
  [[ "$output" == *"no capability checks apply to this selection"* ]] || return 1
  [[ "$output" != *"manifest-derived checks passed"* ]] || return 1
}

@test "capability_checks never reports passed while a selected CLI is missing (#828)" {
  _preflight "$STUB_BIN" claude --global-agent claude --json
  [ "$status" -eq 1 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
checks = d["capability_checks"]
assert checks["applicable"] is True, checks
assert checks["failed"] >= 1, checks
assert checks["result"] == "failed", checks
'
}

@test "a malformed recorded state blocks an upgrade but not a fresh write (#828)" {
  mkdir -p "$TEST_HOME/.rig"
  printf 'not json\n' > "$TEST_HOME/.rig/install-targets.json"

  # An upgrade needs the recorded provider: refuse and name both remedies.
  run env HOME="$TEST_HOME" PATH="$STUB_BIN:/usr/bin:/bin" \
    bash "$INSTALLER" --global-only --strategy upgrade </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"malformed global target metadata"* ]] || return 1
  [[ "$output" == *"--global-agent"* ]] || return 1

  # A fresh merge replaces the file through the normal backup guard.
  run env HOME="$TEST_HOME" PATH="$STUB_BIN:/usr/bin:/bin" \
    bash "$INSTALLER" --global-only --global-agent claude --strategy merge </dev/null
  [ "$status" -eq 0 ]
  grep -q '"agents"' "$TEST_HOME/.rig/install-targets.json"
  run grep -rq 'not json' "$TEST_HOME/.rig-backup"
  [ "$status" -eq 0 ]
}

@test "a Codex-only preflight reports and checks the Codex destination (#828)" {
  _preflight "$STUB_BIN" claude --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
dest = d["layers"]["global"]["destination"]
assert dest.endswith("/.codex"), dest
assert d["layers"]["global"]["destinations"]["codex"] == dest, d["layers"]["global"]
dep = next(x for x in d["dependencies"] if x["id"] == "global-destination")
assert dep["status"] == "ok", dep
'
}

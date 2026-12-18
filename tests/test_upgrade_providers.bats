#!/usr/bin/env bats
#
# tests/test_upgrade_providers.bats — /rig-self-upgrade must be gated on the layers
# the install actually has (issue #830).
#
# The command is markdown, so each test extracts the shipped ``bash blocks that
# implement a phase (by a marker string unique to that block) and runs them
# against a throwaway project, exactly as an agent following the command would.
#
# Three target shapes are covered:
#   claude-only   — 3b/3c run, the global refresh targets Claude
#   codex-only    — 3b/3c report "not selected", the refresh targets Codex
#   opencode-only — the global phase is skipped even on a machine that has
#                   global layers installed for other providers
#
# Run with: bats tests/test_upgrade_providers.bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
RIG_UPGRADE="$REPO_ROOT/templates/project/.claude/commands/rig-self-upgrade.md"

setup() {
  TEST_TMP="$(mktemp -d)"
  export HOME="$TEST_TMP/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_NOSYSTEM=1
  git config --global user.email "test@example.com"
  git config --global user.name "Test"
  git config --global init.defaultBranch main
  PROJECT="$TEST_TMP/project"
  mkdir -p "$PROJECT"
  git -C "$PROJECT" init -q
  RIG_DIR="$PROJECT/.rig"
  mkdir -p "$PROJECT/bin" "$RIG_DIR"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$PROJECT/bin/rig-path.py"
  TEMPLATES="$REPO_ROOT/templates/project"
  EXTRA_PREAMBLE=""
}

teardown() {
  rm -rf "$TEST_TMP"
}

# Print the first ```bash block in $1 that contains the literal marker $2.
_extract_block() {
  python3 - "$1" "$2" <<'PY'
import sys
path, marker = sys.argv[1:]
blocks, current = [], None
for line in open(path).read().splitlines():
    stripped = line.strip()
    if current is None and stripped.startswith("```bash"):
        current = []
    elif current is not None and stripped.startswith("```"):
        blocks.append("\n".join(current))
        current = None
    elif current is not None:
        current.append(line)
for block in blocks:
    if marker in block:
        print(block)
        sys.exit(0)
sys.exit("marker not found: " + marker)
PY
}

# Build one runnable script from a preamble plus every marker's block, in
# order. Every block must survive `set -euo pipefail` on stock bash 3.2.
_chain_script() {
  local out="$TEST_TMP/chain-$RANDOM.sh" marker
  printf 'set -euo pipefail\n' > "$out"
  printf "HOME='%s'\nREPO='%s'\nRIG_DIR='%s'\nTEMPLATES='%s'\nINSTALLER_SRC='%s'\n" \
    "$HOME" "$PROJECT" "$RIG_DIR" "$TEMPLATES" "$TEST_TMP/fake" >> "$out"
  if [[ -n "$EXTRA_PREAMBLE" ]]; then printf '%s\n' "$EXTRA_PREAMBLE" >> "$out"; fi
  for marker in "$@"; do
    _extract_block "$RIG_UPGRADE" "$marker" >> "$out"
    printf '\n' >> "$out"
  done
  echo "$out"
}

# Project target metadata, as install.sh writes it.
_seed_targets() {
  mkdir -p "$RIG_DIR"
  printf '{"schema_version":1,"layer":"project","agents":%s}\n' "$1" \
    > "$RIG_DIR/install-targets.json"
}

# A global layer is proven by its manifest; create the one named in $1.
_seed_global_manifest() {
  case "$1" in
    claude) mkdir -p "$HOME/.claude"; : > "$HOME/.claude/.rig-global-manifest" ;;
    codex)  mkdir -p "$HOME/.agents"; : > "$HOME/.agents/.rig-global-manifest" ;;
  esac
}

_seed_global_targets() {
  mkdir -p "$HOME/.rig"
  printf '{"layer":"global","agents":%s}\n' "$1" \
    > "$HOME/.rig/install-targets.json"
}

# A stand-in installer that records exactly how it was invoked. The real
# install.sh is exercised by the installer suites; here the assertion is that
# /rig-self-upgrade reaches it (or does not) with the right layer flags.
_fake_installer() {
  mkdir -p "$TEST_TMP/fake"
  cat > "$TEST_TMP/fake/install.sh" <<'SH'
#!/bin/bash
printf 'FAKE_INSTALL:%s\n' "$*"
exit 0
SH
  chmod +x "$TEST_TMP/fake/install.sh"
}

@test "codex-only: settings and command inventories report not selected" {
  _seed_targets '["codex"]'
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'settings.json: not selected' \
    'commands: not selected')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Project layers: Codex (targets: codex)"* ]] || false
  [[ "$output" == *"Global layers:  none"* ]] || false
  [[ "$output" == *"settings.json: not selected"* ]] || false
  [[ "$output" == *"commands: not selected"* ]] || false
  [[ "$output" != *"Traceback"* ]] || false
  [[ "$output" != *"MISSING"* ]] || false
}

@test "claude-only: settings and command inventories still run" {
  _seed_targets '["claude"]'
  mkdir -p "$PROJECT/.claude/commands"
  printf '{"hooks": {"Stop": [{"hooks": []}]}}\n' > "$PROJECT/.claude/settings.json"
  printf 'ship\n' > "$PROJECT/.claude/commands/rig-ship.md"
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'settings.json: not selected' \
    'commands: not selected')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Project layers: Claude (targets: claude)"* ]] || false
  [[ "$output" == *"settings.json: OK (1 entry per event)"* ]] || false
  [[ "$output" == *"rig-ship.md"* ]] || false
  [[ "$output" != *"not selected"* ]] || false
}

@test "missing target metadata: 3b and 3c tolerate an absent .claude/" {
  rm -f "$RIG_DIR/install-targets.json"
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'settings.json: not selected' \
    'commands: not selected')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"assuming Claude (pre-metadata install)"* ]] || false
  [[ "$output" == *"settings.json: not present"* ]] || false
  [[ "$output" == *"commands: no .claude/commands/ directory"* ]] || false
  [[ "$output" != *"Traceback"* ]] || false
  [[ "$output" != *"FileNotFoundError"* ]] || false
}

@test "no global layer: the refresh does not run" {
  _seed_targets '["claude"]'
  _fake_installer
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'rig-self-upgrade 4a: refresh the global layer')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Global refresh: no global layer installed (skipping)"* ]] || false
  [[ "$output" != *"FAKE_INSTALL:"* ]] || false
}

@test "claude-only global: the refresh targets the Claude layer" {
  _seed_targets '["claude"]'
  _seed_global_manifest claude
  _fake_installer
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'rig-self-upgrade 4a: refresh the global layer')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"FAKE_INSTALL:--global-only --global-agent claude --strategy agent-upgrade"* ]] || false
  [[ "$output" != *"--global-agent both"* ]] || false
  [[ "$output" != *"--global-agent codex"* ]] || false
}

@test "removed global layer is not reinstalled from stale metadata" {
  _seed_targets '["claude","codex"]'
  _seed_global_manifest claude
  _seed_global_targets '["claude","codex"]'
  _fake_installer
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'rig-self-upgrade 4a: refresh the global layer')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"FAKE_INSTALL:--global-only --global-agent claude --strategy agent-upgrade"* ]] || false
  [[ "$output" != *"--global-agent both"* ]] || false
  [[ "$output" != *"--global-agent codex"* ]] || false
}

@test "codex-only: the global refresh runs and never claims Claude" {
  _seed_targets '["codex"]'
  _seed_global_manifest codex
  _fake_installer
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'rig-self-upgrade 4a: refresh the global layer')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Global layers:  Codex"* ]] || false
  [[ "$output" == *"FAKE_INSTALL:--global-only --global-agent codex --strategy agent-upgrade"* ]] || false
  [[ "$output" != *"--global-agent both"* ]] || false
}

@test "mixed install: the global refresh covers both layers" {
  _seed_targets '["claude","codex"]'
  _seed_global_manifest claude
  _seed_global_manifest codex
  _seed_global_targets '["claude","codex"]'
  _fake_installer
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'rig-self-upgrade 4a: refresh the global layer')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Global layers:  Claude"*"Codex"* ]] || false
  [[ "$output" == *"FAKE_INSTALL:--global-only --global-agent both --strategy agent-upgrade"* ]] || false
}

@test "opencode-only: the global phase is skipped" {
  _seed_targets '["opencode"]'
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'rig-self-upgrade Phase 4 gate: which global layers exist')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Project layers: OpenCode (targets: opencode)"* ]] || false
  [[ "$output" == *"Global layers:  none"* ]] || false
  [[ "$output" == *"GLOBAL_PHASE=skip: no global Rig layer installed"* ]] || false
  [[ "$output" != *"GLOBAL_PHASE=run"* ]] || false
}

@test "opencode-only: a populated HOME still skips the global phase" {
  _seed_targets '["opencode"]'
  _seed_global_manifest claude
  _seed_global_manifest codex
  _seed_global_targets '["claude","codex"]'
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'rig-self-upgrade Phase 4 gate: which global layers exist')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"GLOBAL_PHASE=skip: project agents (opencode) have no global layer"* ]] || false
  [[ "$output" != *"GLOBAL_PHASE=run"* ]] || false
}

@test "opencode-only: an explicit --scope=global overrides the project skip" {
  _seed_targets '["opencode"]'
  _seed_global_manifest claude
  _seed_global_manifest codex
  _seed_global_targets '["claude","codex"]'
  EXTRA_PREAMBLE='SKIP_PROJECT=true'
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'rig-self-upgrade Phase 4 gate: which global layers exist')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"GLOBAL_PHASE=run layers=Claude"*"Codex"* ]] || false
}

@test "codex-only: the global phase runs for the Codex layer" {
  _seed_targets '["codex"]'
  _seed_global_manifest codex
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'rig-self-upgrade Phase 4 gate: which global layers exist')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"GLOBAL_PHASE=run layers=Codex"* ]] || false
}

@test "codex-only: the global CLAUDE.md diff is skipped" {
  _seed_targets '["codex"]'
  _seed_global_manifest codex
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'Global CLAUDE.md: not installed')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Global CLAUDE.md: not installed (no Claude global layer; skipping)"* ]] || false
}

@test "claude global: the global CLAUDE.md diff still runs" {
  _seed_targets '["claude"]'
  _seed_global_manifest claude
  mkdir -p "$HOME/.claude" "$TEST_TMP/fake/templates/global"
  printf 'installed\n' > "$HOME/.claude/CLAUDE.md"
  printf 'template\n' > "$TEST_TMP/fake/templates/global/CLAUDE.md"
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers' \
    'Global CLAUDE.md: not installed')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" != *"Global CLAUDE.md: not installed"* ]] || false
  [[ "$output" == *"-installed"* ]] || false
  [[ "$output" == *"+template"* ]] || false
}

@test "missing target metadata: Claude is assumed, never Codex" {
  rm -f "$RIG_DIR/install-targets.json"
  local script
  script=$(_chain_script 'rig-self-upgrade 0f: resolve provider layers')
  run /bin/bash "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"assuming Claude (pre-metadata install)"* ]] || false
  [[ "$output" == *"Project layers: Claude (targets: claude)"* ]] || false
}

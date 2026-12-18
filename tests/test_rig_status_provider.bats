#!/usr/bin/env bats
#
# tests/test_rig_status_provider.bats — provider-aware `/rig-status --health` (#902)
#
# `/rig-status --health` renders `bin/rig doctor --health`, but doctor's Codex
# checks only run inside a Codex runtime. A Codex- or OpenCode-driven project
# therefore needs its own provider hook-wiring preflight, selected from
# `$RIG_DIR/install-targets.json`. These tests pin the three target shapes:
#
#   - Claude-only: no preflight output at all (byte-identical doctor render)
#   - Codex-only:  adapter registration + executability, missing adapter fails
#   - mixed:       one line per selected provider
#
# The preflight lives in the command file as a sentinel-delimited bash block so
# it can be exercised directly, like rig-session-end's orphan-session scan.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND="$REPO_ROOT/templates/project/.claude/commands/rig-status.md"

setup() {
  CASE="$BATS_TEST_TMPDIR/project"
  mkdir -p "$CASE/.rig/memory" "$CASE/bin"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$CASE/bin/"
  BLOCK="$BATS_TEST_TMPDIR/provider-health.sh"
  sed -n '/^# provider-health:start$/,/^# provider-health:end$/p' "$COMMAND" > "$BLOCK"
  [ -s "$BLOCK" ]
}

run_health() {
  run env REPO="$CASE" RIG_DIR="$CASE/.rig" bash "$BLOCK"
}

seed_targets() {
  printf '{"schema_version":1,"agents":[%s]}\n' "$1" \
    > "$CASE/.rig/install-targets.json"
}

seed_claude_settings() {
  mkdir -p "$CASE/.claude"
  python3 - "$CASE/.claude/settings.json" <<'PY'
import json
import sys

events = ["PreToolUse", "PostToolUse", "Stop", "SessionStart",
          "UserPromptSubmit", "PermissionRequest", "SessionEnd",
          "PreCompact", "PostCompact"]
json.dump({"hooks": {event: [{"hooks": [{"type": "command", "command": "bash hook.sh"}]}]
                     for event in events}},
          open(sys.argv[1], "w"))
PY
}

seed_codex() {
  mkdir -p "$CASE/.codex/hooks"
  python3 - "$CASE/.codex/hooks.json" <<'PY'
import json
import sys

events = ["SessionStart", "SessionEnd", "SubagentStart", "SubagentStop",
          "PreToolUse", "PermissionRequest", "PostToolUse", "PreCompact",
          "PostCompact", "UserPromptSubmit", "Stop"]
command = 'bash "$(git rev-parse --show-toplevel)/.codex/hooks/rig-adapter.sh"'
json.dump({"description": "fixture",
           "hooks": {event: [{"hooks": [{"type": "command", "command": command}]}]
                     for event in events}},
          open(sys.argv[1], "w"))
PY
  printf '#!/usr/bin/env bash\n' > "$CASE/.codex/hooks/rig-adapter.sh"
  chmod +x "$CASE/.codex/hooks/rig-adapter.sh"
}

seed_opencode() {
  mkdir -p "$CASE/.opencode/plugins" "$CASE/.opencode/rig-guard" \
    "$CASE/.opencode/rig-lifecycle"
  printf '// guard\n' > "$CASE/.opencode/plugins/rig-guard.ts"
  printf '// guard core\n' > "$CASE/.opencode/rig-guard/core.mjs"
  printf '// lifecycle\n' > "$CASE/.opencode/plugins/rig-lifecycle.ts"
  printf '// lifecycle core\n' > "$CASE/.opencode/rig-lifecycle/core.mjs"
}

record_opencode() {
  python3 - "$CASE/.rig/memory" <<'PY'
import json
import os
import sys

rels = [".opencode/plugins/rig-guard.ts", ".opencode/rig-guard/core.mjs",
        ".opencode/plugins/rig-lifecycle.ts", ".opencode/rig-lifecycle/core.mjs"]
memory = sys.argv[1]
with open(os.path.join(memory, ".rig-manifest"), "a") as handle:
    for rel in rels:
        handle.write("hash  " + rel + "\n")
with open(os.path.join(memory, ".rig-manifest.json"), "w") as handle:
    json.dump({"entries": {rel: {"owner": "rig"} for rel in rels}}, handle)
PY
}

# ── Claude-only ───────────────────────────────────────────────────────────────

@test "provider block: Claude-only target prints nothing so the report stays byte-identical" {
  seed_targets '"claude"'
  seed_claude_settings
  run_health
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "provider block: a Claude-only target without settings output prints nothing — doctor owns that line" {
  seed_targets '"claude"'
  run_health
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# ── Codex-only ────────────────────────────────────────────────────────────────

@test "provider block: Codex-only target reports registration and executability, never Claude" {
  seed_targets '"codex"'
  seed_codex
  run_health
  [ "$status" -eq 0 ]
  [[ "$output" == *"**Provider hook wiring:**"* ]] || return 1
  [[ "$output" == *"**Hooks (Codex):**"* ]] || return 1
  [[ "$output" == *".codex/hooks.json registers .codex/hooks/rig-adapter.sh for all 11 expected events"* ]] || return 1
  [[ "$output" == *"adapter executable"* ]] || return 1
  [[ "$output" != *"Claude"* ]] || return 1
  [[ "$output" != *"all required hooks"* ]] || return 1
}

@test "provider block: a missing Codex adapter is a failing item with a repair path" {
  seed_targets '"codex"'
  seed_codex
  rm "$CASE/.codex/hooks/rig-adapter.sh"
  run_health
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  hooks(Codex): .codex/hooks/rig-adapter.sh missing"* ]] || return 1
  [[ "$output" == *"fix: install.sh --project-only --project-agent codex --strategy merge"* ]] || return 1
  [[ "$output" == *"chmod +x .codex/hooks/rig-adapter.sh"* ]] || return 1
  [[ "$output" != *"**Hooks (Claude Code):**"* ]] || return 1
}

@test "provider block: a non-executable Codex adapter fails with its own repair step" {
  seed_targets '"codex"'
  seed_codex
  chmod -x "$CASE/.codex/hooks/rig-adapter.sh"
  run_health
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  hooks(Codex): .codex/hooks/rig-adapter.sh not executable"* ]] || return 1
  [[ "$output" == *"chmod +x .codex/hooks/rig-adapter.sh"* ]] || return 1
}

@test "provider block: hooks.json that does not register the adapter names the missing events" {
  seed_targets '"codex"'
  seed_codex
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash .codex/hooks/rig-adapter.sh"}]}]}}\n' \
    > "$CASE/.codex/hooks.json"
  run_health
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  hooks(Codex): .codex/hooks.json does not register rig-adapter.sh for:"* ]] || return 1
  [[ "$output" == *"SessionEnd"* ]] || return 1
  [[ "$output" == *"PostCompact"* ]] || return 1
  [[ "$output" == *"fix: install.sh"* ]] || return 1
}

@test "provider block: a hooks.json with the wrong JSON shape fails instead of crashing" {
  seed_targets '"codex"'
  seed_codex
  printf '[]\n' > "$CASE/.codex/hooks.json"
  run_health
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  hooks(Codex): .codex/hooks.json has no hooks object"* ]] || return 1
  [[ "$output" == *"fix: install.sh"* ]] || return 1
}

# ── Mixed ─────────────────────────────────────────────────────────────────────

@test "provider block: mixed target reports one line per selected provider" {
  seed_targets '"claude","codex"'
  seed_claude_settings
  seed_codex
  run_health
  [ "$status" -eq 0 ]
  [[ "$output" == *"**Hooks (Claude Code):**"* ]] || return 1
  [[ "$output" == *".claude/settings.json registers all 9 expected hook events"* ]] || return 1
  [[ "$output" == *"**Hooks (Codex):**"* ]] || return 1
  [ "$(printf '%s\n' "$output" | grep -c '^\*\*Hooks (')" -eq 2 ]
}

@test "provider block: mixed target keeps Claude green while the Codex item fails" {
  seed_targets '"claude","codex"'
  seed_claude_settings
  seed_codex
  rm "$CASE/.codex/hooks/rig-adapter.sh"
  run_health
  [ "$status" -eq 1 ]
  [[ "$output" == *"**Hooks (Claude Code):**"* ]] || return 1
  [[ "$output" == *"**Hooks (Claude Code):** ✓"* ]] || return 1
  [[ "$output" == *"FAIL  hooks(Codex): .codex/hooks/rig-adapter.sh missing"* ]] || return 1
}

# ── OpenCode ──────────────────────────────────────────────────────────────────

@test "provider block: OpenCode-only target checks plugin adapter wiring" {
  seed_targets '"opencode"'
  seed_opencode
  record_opencode
  run_health
  [ "$status" -eq 0 ]
  [[ "$output" == *"**Hooks (OpenCode):**"* ]] || return 1
  [[ "$output" == *".opencode/plugins/rig-guard.ts"* ]] || return 1
  [[ "$output" == *".opencode/plugins/rig-lifecycle.ts"* ]] || return 1
  [[ "$output" != *"Claude"* ]] || return 1
}

@test "provider block: OpenCode adapters without manifest provenance are advisory, not failing" {
  seed_targets '"opencode"'
  seed_opencode
  run_health
  [ "$status" -eq 0 ]
  [[ "$output" == *"ADVISORY  hooks(OpenCode): adapter wiring is not recorded as Rig-owned manifest provenance"* ]] || return 1
  [[ "$output" == *"fix: preview a project-only Rig installer upgrade"* ]] || return 1
  [[ "$output" != *"FAIL  hooks(OpenCode)"* ]] || return 1
}

@test "provider block: a recorded but missing OpenCode adapter fails and names the file" {
  seed_targets '"opencode"'
  seed_opencode
  record_opencode
  rm "$CASE/.opencode/plugins/rig-lifecycle.ts"
  run_health
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  hooks(OpenCode): adapter wiring missing: .opencode/plugins/rig-lifecycle.ts"* ]] || return 1
  [[ "$output" == *"fix: preview a project-only Rig installer upgrade"* ]] || return 1
}

# ── Selection edge cases ──────────────────────────────────────────────────────

@test "provider block: a legacy install without target metadata infers the present provider" {
  seed_codex
  run_health
  [ "$status" -eq 0 ]
  [[ "$output" == *"**Hooks (Codex):**"* ]] || return 1
  [[ "$output" != *"Claude"* ]] || return 1
}

@test "provider block: no selected provider says so instead of falling back to Claude" {
  seed_targets ''
  run_health
  [ "$status" -eq 0 ]
  [[ "$output" == *"no provider selected in install-targets.json"* ]] || return 1
  [[ "$output" != *"Claude"* ]] || return 1
}

@test "provider block: invalid target metadata is a failing item that names the repair" {
  printf '{not json\n' > "$CASE/.rig/install-targets.json"
  run_health
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  hooks(install-targets): install-targets.json is unreadable"* ]] || return 1
  [[ "$output" == *"fix: restore valid install-target metadata from a backup or rerun the installer"* ]] || return 1
}

# ── Command document contract ─────────────────────────────────────────────────

@test "rig-status.md: health mode scopes hook wiring to the selected providers" {
  grep -Fq '### 3. Provider hook wiring (selected providers)' "$COMMAND"
  grep -Fq 'install-targets.json' "$COMMAND"
  grep -Fq 'PROVIDER_FAILS' "$COMMAND"
  grep -Fq 'A Claude-only target prints nothing here:' "$COMMAND"
  grep -Fq 'not because doctor validated Claude hook registration' "$COMMAND"
  grep -Fq 'Never print ✗ when the failing count is 0.' "$COMMAND"
  grep -Fq 'PROVIDER_ADVISORIES' "$COMMAND"
  grep -Fq 'Rig health: doctor checks healthy, [PROVIDER_FAILS] provider hook check(s)' "$COMMAND"
  grep -Fq 'suppress doctor'"'"'s `No failing or advisory checks.` line' "$COMMAND"
  grep -Fq 'never summarize them as "all required' "$COMMAND"
  run grep -Fq 'all required hooks' "$COMMAND"
  [ "$status" -ne 0 ]
}

@test "rig-status.md: provider preflight output is placed above the doctor checks" {
  run python3 - "$COMMAND" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
section = text.index("### 3. Provider hook wiring (selected providers)")
placement = text.index("above `**Doctor checks:**`", section)
assert placement > section
summary = text[section:]
assert "PROVIDER_FAILS" in summary
assert "doctor failing count + `PROVIDER_FAILS`" in text
assert "Never print" in text and "combined failing count" in text
PY
  [ "$status" -eq 0 ]
}

@test "generated Codex and OpenCode rig-status keep the provider preflight" {
  local generated="$BATS_TEST_TMPDIR/generated"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$generated" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  grep -Fq '# provider-health:start' "$generated/rig-status/references/command.md"

  run env PYTHONPATH="$REPO_ROOT/installer" python3 \
    "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$generated/opencode" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  grep -Fq '# provider-health:start' "$generated/opencode/rig-status.md"
}

@test "rig-status.md: health mode prints doctor's instruction_volume line instead of recomputing it" {
  grep -Fq 'Doctor'"'"'s `instruction_volume` line is one of these' "$COMMAND"
  grep -Fq 'recompute instruction sizes or substitute your own' "$COMMAND"
  # The line must come from doctor's renderer, not a second measurement.
  run grep -Fq 'instruction_volume' "$COMMAND"
  [ "$status" -eq 0 ]
  run grep -Fq 'brain_volume' "$COMMAND"
  [ "$status" -ne 0 ]
}

@test "rig-status.md: provider-native hints are version-gated and Claude-only" {
  grep -Fq '### 4. Optional provider hint (Claude Code only)' "$COMMAND"
  grep -Fq 'This hint is Claude Code only.' "$COMMAND"
  grep -Fq 'no interactive command equivalent' "$COMMAND"
  grep -Fq '2.1.283+' "$COMMAND"
  grep -Fq 'verified in' "$COMMAND"
  grep -Fq '2.1.333' "$COMMAND"
  grep -Fq '`InstructionsLoaded` is an optional Claude Code debugging hook' "$COMMAND"
  grep -Fq 'install it by default' "$COMMAND"
  # The hint must not become an installed hook or an invoked command.
  run grep -Fq 'Install it in `.claude/settings.json`' "$COMMAND"
  [ "$status" -ne 0 ]
}

@test "rig-self-doctor.md: provider-native hints name Claude and install no hook" {
  local doctor_command="$REPO_ROOT/templates/project/.claude/commands/rig-self-doctor.md"
  grep -Fq '## Provider-native diagnostics (Claude Code only)' "$doctor_command"
  grep -Fq 'no interactive command equivalent' "$doctor_command"
  grep -Fq '2.1.283' "$doctor_command"
  grep -Fq '2.1.333' "$doctor_command"
  grep -Fq '`InstructionsLoaded` is an optional Claude Code debugging hook' "$doctor_command"
  grep -Fq 'does not install it by default' "$doctor_command"
  grep -Fq 'Never invoke `/doctor prompt-audit` or `/context all`' "$doctor_command"
}

@test "provider hint block never appends its closing sentence without a version-gated hint" {
  local status_block="$BATS_TEST_TMPDIR/hint-status.sh"
  local doctor_block="$BATS_TEST_TMPDIR/hint-doctor.sh"
  local doctor_command="$REPO_ROOT/templates/project/.claude/commands/rig-self-doctor.md"
  sed -n '/^# provider-hint:start$/,/^# provider-hint:end$/p' "$COMMAND" > "$status_block"
  sed -n '/^# provider-hint:start$/,/^# provider-hint:end$/p' "$doctor_command" > "$doctor_block"
  [ -s "$status_block" ]
  [ -s "$doctor_block" ]
  # One block, duplicated verbatim; a drift means the two reports disagree.
  diff -q "$status_block" "$doctor_block"

  local fakebin="$BATS_TEST_TMPDIR/fakebin"
  mkdir -p "$fakebin"
  seed_hint_version() {
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s (Claude Code)"\n' "$1" > "$fakebin/claude"
    chmod +x "$fakebin/claude"
  }

  seed_hint_version "2.1.100"
  run env PATH="$fakebin:$PATH" bash "$status_block"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 1 ]
  [[ "$output" == *"No provider-native hint"* ]] || return 1
  [[ "$output" != *"not a replacement"* ]] || return 1
  [[ "$output" != *"prompt-audit"* ]] || return 1

  seed_hint_version "2.1.283"
  run env PATH="$fakebin:$PATH" bash "$status_block"
  [ "$status" -eq 0 ]
  [[ "$output" == *'/doctor prompt-audit'* ]] || return 1
  [[ "$output" == *"not a replacement"* ]] || return 1
  [[ "$output" != *'/context all'* ]] || return 1

  seed_hint_version "2.1.333"
  run env PATH="$fakebin:$PATH" bash "$status_block"
  [ "$status" -eq 0 ]
  [[ "$output" == *'/doctor prompt-audit'* ]] || return 1
  [[ "$output" == *'/context all'* ]] || return 1
  [[ "$output" == *"not a replacement"* ]] || return 1

  # Two-component versions are padded, not treated as unknown.
  seed_hint_version "2.1"
  run env PATH="$fakebin:$PATH" bash "$status_block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"No provider-native hint"* ]] || return 1
  [[ "$output" != *"not a replacement"* ]] || return 1

  seed_hint_version "3.0"
  run env PATH="$fakebin:$PATH" bash "$status_block"
  [ "$status" -eq 0 ]
  [[ "$output" == *'/doctor prompt-audit'* ]] || return 1
  [[ "$output" == *'/context all'* ]] || return 1
  [[ "$output" == *"not a replacement"* ]] || return 1

  # A version string with no semver is treated as unknown, not as new enough.
  printf '#!/usr/bin/env bash\necho "Claude Code (unknown build)"\n' > "$fakebin/claude"
  chmod +x "$fakebin/claude"
  run env PATH="$fakebin:$PATH" bash "$status_block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"No provider-native hint"* ]] || return 1
  [[ "$output" != *"not a replacement"* ]] || return 1
}

@test "provider block: event lists match the shipped Claude and Codex hook manifests" {
  run python3 - "$COMMAND" \
    "$REPO_ROOT/templates/project/.codex/hooks.json" \
    "$REPO_ROOT/templates/project/.claude/settings.json" \
    "$BATS_TEST_FILENAME" <<'PY'
import ast
import json
import pathlib
import re
import sys

command, codex_hooks, claude_settings, tests = sys.argv[1:5]
text = pathlib.Path(command).read_text()


def declared(name, body):
    match = re.search(name + r" = \[(.*?)\]", body, re.S)
    assert match, name
    return ast.literal_eval("[" + match.group(1) + "]")


claude = declared("CLAUDE_EVENTS", text)
codex = declared("CODEX_EVENTS", text)
assert set(claude) == set(json.loads(pathlib.Path(claude_settings).read_text())["hooks"])
assert set(codex) == set(json.loads(pathlib.Path(codex_hooks).read_text())["hooks"])

# The test fixtures must not drift from the shipped manifests either.
fixtures = re.findall(r"events = \[(.*?)\]", pathlib.Path(tests).read_text(), re.S)
assert len(fixtures) == 2, len(fixtures)
assert set(ast.literal_eval("[" + fixtures[0] + "]")) == set(claude)
assert set(ast.literal_eval("[" + fixtures[1] + "]")) == set(codex)
PY
  [ "$status" -eq 0 ]
}

#!/usr/bin/env bats
#
# tests/test_828_codex_global_brain.bats — #828 slice 2
#
# A Codex-only machine gets the global identity: a Rig-owned brain at
# $CODEX_GLOBAL_ROOT/rig/global.md, the four on-demand rule files mirrored
# under that root, and one managed pointer block in the user-owned
# $CODEX_HOME/AGENTS.md. The block is the only footprint in the user's file;
# every byte outside it survives an upgrade. Duplicate, unbalanced, or
# out-of-order markers refuse the write instead of guessing.
#
# The final test is the live proof, gated on the pinned Codex CLI. It proves
# the managed block is injected into ~/.codex/AGENTS.md (its marker reaches the
# model input) and that AGENTS.override.md shadows the block. The non-live
# install test separately asserts that the block's absolute brain path resolves
# to the installed brain. It does not claim Codex loaded the brain body: Codex
# has no include directive, so the block names the path and the agent reads the
# brain on demand. Pinned to codex-cli 0.174.0; any other version skips,
# including CI images that carry a different release.

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"
CAPABILITIES="$REPO_ROOT/installer/capabilities.v1.json"
CHECKER="$REPO_ROOT/installer/check-capabilities.py"
BRAIN_TEMPLATE="$REPO_ROOT/templates/global/rig/global.md"
CLAUDE_BRAIN="$REPO_ROOT/templates/global/CLAUDE.md"
RULES_TEMPLATE="$REPO_ROOT/templates/global/rig-rules"

setup() {
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  unset CODEX_HOME CLAUDE_CONFIG_DIR
}

teardown() {
  rm -rf "$TEST_ROOT"
}

install_codex_global() {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent codex "$@"
}

install_codex_project() {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent codex \
    --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
}

doctor_json() {
  run env HOME="$TEST_HOME" bash -c 'cd "$1" && bin/rig doctor --json' _ "$TEST_PROJECT"
}

doctor_check() {
  DOCTOR_JSON="$output" CHECK_NAME="$1" python3 -c '
import json, os, sys
item = next(c for c in json.loads(os.environ["DOCTOR_JSON"])["checks"]
            if c["name"] == os.environ["CHECK_NAME"])
print(item["state"])
print(item["detail"])
assert item["state"] == sys.argv[1], item
' "$2"
}

# A real CLI, even when the suite shadows `codex` with a stub elsewhere.
real_codex() {
  local dir candidate
  local IFS=:
  for dir in $PATH; do
    candidate="$dir/codex"
    if [ -x "$candidate" ] && "$candidate" --version 2>/dev/null | grep -q '^codex-cli '; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

marker_count() {
  python3 - "$1" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8", newline="").read()
print(text.count("<!-- rig:global-brain:start -->"), text.count("<!-- rig:global-brain:end -->"))
PY
}

@test "fresh Codex global install creates the brain, rules, and one managed block" {
  mkdir -p "$TEST_HOME/.codex"
  printf 'my personal note\n' > "$TEST_HOME/.codex/AGENTS.md"

  install_codex_global --strategy merge
  [ "$status" -eq 0 ]

  [ -f "$TEST_HOME/.agents/rig/global.md" ]
  for rule in workflow git-conventions code-quality global-skills; do
    [ -f "$TEST_HOME/.agents/rig-rules/$rule.md" ]
    cmp "$RULES_TEMPLATE/$rule.md" "$TEST_HOME/.agents/rig-rules/$rule.md"
  done

  grep -q '  \.agents/rig/global\.md$' "$TEST_HOME/.agents/.rig-global-manifest"
  grep -q '  \.agents/rig-rules/workflow\.md$' "$TEST_HOME/.agents/.rig-global-manifest"

  [ "$(marker_count "$TEST_HOME/.codex/AGENTS.md")" = "1 1" ]
  python3 - "$TEST_HOME/.codex/AGENTS.md" "$TEST_HOME/.agents/rig/global.md" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
brain = sys.argv[2]
assert text.startswith("my personal note\n\n<!-- rig:global-brain:start -->"), repr(text[:80])
assert "`" + brain + "`" in text
assert text.index("<!-- rig:global-brain:start -->") < text.index("<!-- rig:global-brain:end -->")
assert text.endswith("<!-- rig:global-brain:end -->\n"), repr(text[-60:])
PY
}

@test "customized Codex global brain and rules converge with agent-upgrade" {
  install_codex_global --strategy merge
  [ "$status" -eq 0 ]

  printf '\nlocal brain note\n' >> "$TEST_HOME/.agents/rig/global.md"
  printf '\nlocal rule note\n' >> "$TEST_HOME/.agents/rig-rules/workflow.md"
  install_codex_global --strategy agent-upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  grep -Fq 'local brain note' "$TEST_HOME/.agents/rig/global.md"
  grep -Fq 'local rule note' "$TEST_HOME/.agents/rig-rules/workflow.md"
  grep -Fq '## Hard rules' "$TEST_HOME/.agents/rig/global.md"
}

@test "a CRLF AGENTS.md keeps its bytes outside the block and its final newline" {
  mkdir -p "$TEST_HOME/.codex"
  printf 'first line\r\n\r\nsecond line\r\n' > "$TEST_HOME/.codex/AGENTS.md"
  cp "$TEST_HOME/.codex/AGENTS.md" "$TEST_ROOT/agents.before"

  install_codex_global --strategy merge
  [ "$status" -eq 0 ]

  python3 - "$TEST_ROOT/agents.before" "$TEST_HOME/.codex/AGENTS.md" <<'PY'
import sys
before = open(sys.argv[1], "rb").read()
after = open(sys.argv[2], "rb").read()
assert after.startswith(before), (before, after[:len(before)])
assert b"<!-- rig:global-brain:start -->" in after
assert after.endswith(b"<!-- rig:global-brain:end -->\r\n"), repr(after[-60:])
PY
}

@test "upgrade replaces only the managed block and preserves every other byte" {
  mkdir -p "$TEST_HOME/.codex"
  printf 'preamble\n\n' > "$TEST_HOME/.codex/AGENTS.md"
  install_codex_global --strategy merge
  [ "$status" -eq 0 ]

  # User edits the block and adds text after it. The upgrade must restore the
  # block and leave both outside sections untouched.
  python3 - "$TEST_HOME/.codex/AGENTS.md" <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
text = text.replace("read this first", "user rewrote this line")
text += "\nepilogue\n"
open(path, "w", encoding="utf-8").write(text)
PY
  python3 - "$TEST_HOME/.codex/AGENTS.md" "$TEST_ROOT/outside.before" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
start = text.index("<!-- rig:global-brain:start -->")
end = text.index("<!-- rig:global-brain:end -->") + len("<!-- rig:global-brain:end -->")
open(sys.argv[2], "w", encoding="utf-8").write(text[:start] + "\0" + text[end:])
PY

  install_codex_global --strategy upgrade
  [ "$status" -eq 0 ]

  python3 - "$TEST_HOME/.codex/AGENTS.md" "$TEST_ROOT/outside.before" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
expected = open(sys.argv[2], encoding="utf-8").read().split("\0")
start = text.index("<!-- rig:global-brain:start -->")
end = text.index("<!-- rig:global-brain:end -->") + len("<!-- rig:global-brain:end -->")
assert text[:start] == expected[0], repr(text[:start])
assert text[end:] == expected[1], repr(text[end:])
assert "read this first" in text[start:end]
assert "user rewrote this line" not in text
PY
  grep -q '^epilogue$' "$TEST_HOME/.codex/AGENTS.md"
}

@test "duplicate marker pairs refuse the write and leave the file byte-identical" {
  mkdir -p "$TEST_HOME/.codex"
  printf '<!-- rig:global-brain:start -->\nA\n<!-- rig:global-brain:end -->\n<!-- rig:global-brain:start -->\nB\n<!-- rig:global-brain:end -->\n' \
    > "$TEST_HOME/.codex/AGENTS.md"
  cp "$TEST_HOME/.codex/AGENTS.md" "$TEST_ROOT/agents.before"

  install_codex_global --strategy merge
  [ "$status" -ne 0 ]
  cmp "$TEST_ROOT/agents.before" "$TEST_HOME/.codex/AGENTS.md"
  [[ "$output" == *"exactly one balanced"* ]] || return 1
  [[ "$output" == *"was left unchanged"* ]] || return 1
  # The layout is validated before any Codex global write, so a refusal leaves
  # the whole Codex root untouched — not just the pointer file.
  [ ! -e "$TEST_HOME/.agents" ]
  [ ! -e "$TEST_HOME/.rig/install-targets.json" ]
}

@test "an unbalanced marker pair refuses the write and leaves the file byte-identical" {
  mkdir -p "$TEST_HOME/.codex"
  printf 'user text\n<!-- rig:global-brain:start -->\nonly a start\n' > "$TEST_HOME/.codex/AGENTS.md"
  cp "$TEST_HOME/.codex/AGENTS.md" "$TEST_ROOT/agents.before"

  install_codex_global --strategy merge
  [ "$status" -ne 0 ]
  cmp "$TEST_ROOT/agents.before" "$TEST_HOME/.codex/AGENTS.md"
  [[ "$output" == *"exactly one balanced"* ]] || return 1
}

@test "out-of-order markers refuse the write instead of guessing" {
  mkdir -p "$TEST_HOME/.codex"
  printf '<!-- rig:global-brain:end -->\n<!-- rig:global-brain:start -->\n' > "$TEST_HOME/.codex/AGENTS.md"
  cp "$TEST_HOME/.codex/AGENTS.md" "$TEST_ROOT/agents.before"

  install_codex_global --strategy merge
  [ "$status" -ne 0 ]
  cmp "$TEST_ROOT/agents.before" "$TEST_HOME/.codex/AGENTS.md"
  [[ "$output" == *"appears before"* ]] || return 1
}

@test "--global-agent none leaves the block and the brain in place" {
  install_codex_global --strategy merge
  [ "$status" -eq 0 ]
  shasum -a 256 "$TEST_HOME/.codex/AGENTS.md" "$TEST_HOME/.agents/rig/global.md" > "$TEST_ROOT/before.sha"

  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent none --strategy upgrade
  [ "$status" -eq 0 ]
  shasum -a 256 -c "$TEST_ROOT/before.sha"
  [ -f "$TEST_HOME/.agents/rig/global.md" ]
}

@test "doctor fails when the brain is missing and when the pointer block is gone" {
  install_codex_global --strategy merge
  [ "$status" -eq 0 ]
  install_codex_project

  rm "$TEST_HOME/.agents/rig/global.md"
  doctor_json
  doctor_check codex_global_brain fail | grep -q 'missing Rig global brain'

  install_codex_global --strategy upgrade
  [ "$status" -eq 0 ]
  python3 - "$TEST_HOME/.codex/AGENTS.md" <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
start = text.index("<!-- rig:global-brain:start -->")
end = text.index("<!-- rig:global-brain:end -->") + len("<!-- rig:global-brain:end -->")
open(path, "w", encoding="utf-8").write(text[:start] + text[end:])
PY
  doctor_json
  doctor_check codex_global_brain fail | grep -q 'no <!-- rig:global-brain:start --> block'
}

@test "upgrade preserves an untracked brain and does not claim it as a baseline" {
  mkdir -p "$TEST_HOME/.agents/rig"
  printf 'hand-written brain\n' > "$TEST_HOME/.agents/rig/global.md"

  install_codex_global --strategy upgrade
  [ "$status" -eq 0 ]
  grep -q 'hand-written brain' "$TEST_HOME/.agents/rig/global.md"
  [[ "$output" == *"Preserved untracked Codex global brain"* ]] || return 1
  if grep -q '  \.agents/rig/global\.md$' "$TEST_HOME/.agents/.rig-global-manifest"; then
    return 1
  fi
  # The pointer block still points at the preserved file.
  grep -Fq "`$TEST_HOME/.agents/rig/global.md`" "$TEST_HOME/.codex/AGENTS.md"
}

@test "doctor reports a customized brain as advisory, never a failure" {
  install_codex_global --strategy merge
  [ "$status" -eq 0 ]
  install_codex_project

  printf '\nmy edit\n' >> "$TEST_HOME/.agents/rig/global.md"
  doctor_json
  doctor_check codex_global_brain advisory | grep -q 'customized since install'
}

@test "doctor reports AGENTS.override.md as an advisory shadow" {
  install_codex_global --strategy merge
  [ "$status" -eq 0 ]
  install_codex_project

  printf 'override\n' > "$TEST_HOME/.codex/AGENTS.override.md"
  doctor_json
  doctor_check codex_global_brain_shadowed advisory | grep -q 'takes precedence'

  # An override with no installed block must not be described as "no override".
  python3 - "$TEST_HOME/.codex/AGENTS.md" <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
start = text.index("<!-- rig:global-brain:start -->")
end = text.index("<!-- rig:global-brain:end -->") + len("<!-- rig:global-brain:end -->")
open(path, "w", encoding="utf-8").write(text[:start] + text[end:])
PY
  doctor_json
  doctor_check codex_global_brain_shadowed advisory | grep -q 'no Rig pointer block is installed'
}

@test "an install summary qualifies the pointer when an override takes precedence" {
  mkdir -p "$TEST_HOME/.codex"
  printf 'override\n' > "$TEST_HOME/.codex/AGENTS.override.md"

  install_codex_global --strategy merge
  [ "$status" -eq 0 ]
  [[ "$output" == *"takes precedence, so the Rig pointer is not loaded"* ]] || return 1
  [[ "$output" != *"Codex sees the pointer through"* ]] || return 1
}

@test "install help names the Codex brain and pointer, not skills only" {
  run bash "$INSTALLER" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"CODEX_HOME/rig/global.md"* ]] || return 1
  [[ "$output" == *"pointer block"* ]] || return 1
  [[ "$output" != *"personal skills only"* ]] || return 1
}

@test "capability smoke fails when the brain or pointer block is removed" {
  install_codex_global --strategy merge
  [ "$status" -eq 0 ]

  smoke() {
    run python3 "$CHECKER" "$CAPABILITIES" --layer global --agents codex \
      --root "$TEST_HOME/.agents" --root-for "codex=$TEST_HOME/.agents" \
      --instruction-root "$TEST_HOME/.codex"
  }

  smoke
  [ "$status" -eq 0 ]
  [[ "$output" == *'"id":"global-codex-pointer","type":"contains","target":"AGENTS.md","required":true,"status":"pass"'* ]] || return 1

  rm "$TEST_HOME/.agents/rig/global.md"
  smoke
  [ "$status" -eq 1 ]
  [[ "$output" == *'"id":"global-codex-brain","type":"exists","target":"rig/global.md","required":true,"status":"fail"'* ]] || return 1

  install_codex_global --strategy upgrade
  [ "$status" -eq 0 ]
  python3 - "$TEST_HOME/.codex/AGENTS.md" <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
start = text.index("<!-- rig:global-brain:start -->")
end = text.index("<!-- rig:global-brain:end -->") + len("<!-- rig:global-brain:end -->")
open(path, "w", encoding="utf-8").write(text[:start] + text[end:])
PY
  smoke
  [ "$status" -eq 1 ]
  [[ "$output" == *'"id":"global-codex-pointer","type":"contains","target":"AGENTS.md","required":true,"status":"fail"'* ]] || return 1
}

@test "capability smoke refuses a missing instruction root without a traceback" {
  run python3 "$CHECKER" "$CAPABILITIES" --layer global --agents codex \
    --root "$TEST_HOME/.agents" --root-for "codex=$TEST_HOME/.agents"
  [ "$status" -eq 1 ]
  [[ "$output" == *'"id":"global-codex-pointer"'* ]] || return 1
  [[ "$output" == *'"status":"fail"'* ]] || return 1
  [[ "$output" == *"no root supplied for this smoke check"* ]] || return 1
  [[ "$output" != *"Traceback"* ]] || return 1
}

@test "CODEX_HOME moves the brain, rules, and pointer into that root" {
  local codex_home="$TEST_ROOT/codex-home"
  mkdir -p "$codex_home"

  run env HOME="$TEST_HOME" CODEX_HOME="$codex_home" bash "$INSTALLER" \
    --global-only --global-agent codex --strategy merge
  [ "$status" -eq 0 ]

  [ -f "$codex_home/rig/global.md" ]
  [ -f "$codex_home/rig-rules/workflow.md" ]
  [ -f "$codex_home/AGENTS.md" ]
  grep -q '  rig/global\.md$' "$codex_home/.rig-global-manifest"
  [ ! -e "$TEST_HOME/.agents/rig/global.md" ]
  [ ! -e "$TEST_HOME/.codex/AGENTS.md" ]
  grep -Fq "`$codex_home/rig/global.md`" "$codex_home/AGENTS.md"
}

@test "the provider-neutral brain keeps the Claude brain's invariant sections (D2)" {
  run python3 - "$CLAUDE_BRAIN" "$BRAIN_TEMPLATE" <<'PY'
import re
import sys

claude_path, codex_path = sys.argv[1:]
claude = open(claude_path, encoding="utf-8").read()
codex = open(codex_path, encoding="utf-8").read()
# Codex skills are invoked with `$`, Claude commands with `/`; the prose around
# the sigil is the invariant part this test keeps in step.
codex_normalized = codex.replace("$rig-", "/rig-")

def sections(text):
    found = {}
    current = None
    for line in text.splitlines():
        match = re.match(r"^## (.+)$", line)
        if match:
            current = match.group(1)
            found[current] = []
        elif current is not None:
            found[current].append(line)
    return {name: "\n".join(lines).strip() for name, lines in found.items()}

claude_sections = sections(claude)
codex_sections = sections(codex_normalized)
assert set(claude_sections) == set(codex_sections), (set(claude_sections) ^ set(codex_sections))

# Every section is identical after sigil normalization except the two that name
# provider-specific file layout. That allowlist is the whole point of the test:
# a new provider-specific section must be reviewed, not silently drift.
allowed_different = {"Context profile", "On-demand rules"}
differing = {name for name in claude_sections if claude_sections[name] != codex_sections[name]}
assert differing == allowed_different, differing

identity_sentences = [
    "At the start of any session, silently read in this order:",
    "1. This file",
    "Do not summarise these back to me unless asked.",
    "> \"⚠️ The last session ended without running `/rig-session-end`.",
    "## Hard rules (non-negotiable) — 13 total",
]
for sentence in identity_sentences:
    assert sentence in claude and sentence in codex_normalized, sentence

for text in (claude, codex):
    title = next(line for line in text.splitlines() if line.startswith("# "))
    assert "Global Identity" in title, title
    assert len(re.findall(r"^\d+\. \*\*", re.sub(r"<!--.*?-->", "", text, flags=re.S), re.M)) == 13

assert "RIG_GLOBAL_BRAIN_MARKER_828" in codex
assert "RIG_GLOBAL_BRAIN_MARKER_828" not in claude
PY
  [ "$status" -eq 0 ]
}

@test "live: codex injects the managed block and AGENTS.override.md shadows it" {
  local codex_bin version
  codex_bin="$(real_codex)" || skip "no real codex CLI on PATH"
  version="$("$codex_bin" --version 2>/dev/null || true)"
  [ "$version" = "codex-cli 0.174.0" ] || skip "pinned probe needs codex-cli 0.174.0 (found: ${version:-none})"

  install_codex_global --strategy merge
  [ "$status" -eq 0 ]

  local scratch="$TEST_ROOT/scratch"
  mkdir -p "$scratch"
  ( cd "$scratch" && HOME="$TEST_HOME" CODEX_HOME="$TEST_HOME/.codex" \
      "$codex_bin" debug prompt-input "hi" ) > "$TEST_ROOT/prompt.json" 2>"$TEST_ROOT/codex.err"
  python3 - "$TEST_ROOT/prompt.json" <<'PY'
import json, sys
items = json.load(open(sys.argv[1]))
text = ""
for item in items:
    content = item.get("content")
    body = content if isinstance(content, str) else " ".join(
        part.get("text", "") for part in content or [] if isinstance(part, dict))
    if item.get("role") == "user" and "AGENTS.md instructions" in body:
        text = body
assert text, items
assert "RIG_GLOBAL_BRAIN_MARKER_828" in text, text[:400]
PY

  printf 'OVERRIDE_MARKER_999\n' > "$TEST_HOME/.codex/AGENTS.override.md"
  ( cd "$scratch" && HOME="$TEST_HOME" CODEX_HOME="$TEST_HOME/.codex" \
      "$codex_bin" debug prompt-input "hi" ) > "$TEST_ROOT/prompt-override.json" 2>"$TEST_ROOT/codex-override.err"
  python3 - "$TEST_ROOT/prompt-override.json" <<'PY'
import json, sys
items = json.load(open(sys.argv[1]))
text = ""
for item in items:
    content = item.get("content")
    body = content if isinstance(content, str) else " ".join(
        part.get("text", "") for part in content or [] if isinstance(part, dict))
    if item.get("role") == "user" and "AGENTS.md instructions" in body:
        text = body
assert text, items
assert "OVERRIDE_MARKER_999" in text, text[:400]
assert "RIG_GLOBAL_BRAIN_MARKER_828" not in text, text[:400]
PY
}

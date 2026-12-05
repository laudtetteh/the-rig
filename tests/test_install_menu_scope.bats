#!/usr/bin/env bats

load timeout

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

make_repo() {
  mkdir -p "$1"
  git -C "$1" init -q
}

@test "project-only wins over First install and Upgrade menu choices" {
  local home="$BATS_TEST_TMPDIR/home" project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$home"
  make_repo "$project"
  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-180}" bash -c 'printf "1\n" | HOME="$1" bash "$2/install.sh" --project-only --target "$3" --project-name project --tracking repo --project-agent claude' bash "$home" "$REPO_ROOT" "$project"
  [ "$status" -eq 0 ]
  [ -f "$project/bin/rig" ]
  [ ! -e "$home/.claude" ]
  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-180}" bash -c 'printf "3\n" | HOME="$1" bash "$2/install.sh" --project-only --target "$3" --project-name project --tracking repo --project-agent claude' bash "$home" "$REPO_ROOT" "$project"
  [ "$status" -eq 0 ]
  [ ! -e "$home/.claude" ]
}

@test "global-only with no strategy installs the global layer when stdin is EOF" {
  local home="$BATS_TEST_TMPDIR/home"
  mkdir -p "$home"
  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-180}" env HOME="$home" bash "$REPO_ROOT/install.sh" --global-only </dev/null
  [ "$status" -eq 0 ]
  [ -f "$home/.claude/CLAUDE.md" ]
  [ -d "$home/.claude/skills" ]
  echo "$output" | grep -q 'Created CLAUDE.md'
  if echo "$output" | grep -q 'All enabled layers selected none'; then return 1; fi
}

@test "project-only with no strategy installs only the project layer when stdin is EOF" {
  local home="$BATS_TEST_TMPDIR/home" project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$home"
  make_repo "$project"
  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-180}" env HOME="$home" bash "$REPO_ROOT/install.sh" --project-only \
    --target "$project" --project-name project --tracking repo --project-agent claude </dev/null
  [ "$status" -eq 0 ]
  [ -f "$project/bin/rig" ]
  [ ! -e "$home/.claude" ]
}

@test "menu choice 5 with EOF after it takes the documented strategy default" {
  local home="$BATS_TEST_TMPDIR/home" project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$home"
  make_repo "$project"
  # Choice 5 opens the strategy prompt; EOF there must not exit 1 under
  # `set -e`. The documented default is 2 (Skip), and the component prompt
  # that follows must also survive EOF with its own default (All).
  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-180}" bash -c 'printf "5\n" | HOME="$1" bash "$2/install.sh" --project-only --target "$3" --project-name project --tracking repo --project-agent claude' bash "$home" "$REPO_ROOT" "$project"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Strategy: skip"* ]] || return 1
  [ -f "$project/bin/rig" ]
  [ ! -e "$home/.claude" ]
}

@test "global-only and project-only together are rejected before any writes" {
  local home="$BATS_TEST_TMPDIR/home"
  mkdir -p "$home"
  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-180}" env HOME="$home" bash "$REPO_ROOT/install.sh" --global-only --project-only </dev/null
  [ "$status" -eq 2 ]
  echo "$output" | grep -q 'mutually exclusive'
  [ ! -e "$home/.claude" ]
  [ ! -e "$home/.rig" ]
}

@test "global upgrade migrates clean flat skills and preserves customized flat skills" {
  local home="$BATS_TEST_TMPDIR/home" skills manifest
  local baseline="$BATS_TEST_TMPDIR/installer-712c08c"
  mkdir -p "$home" "$baseline"
  git -C "$REPO_ROOT" archive 712c08c976b622a987e3b67ee6566d16da9adadd | tar -xf - -C "$baseline"
  run env HOME="$home" bash "$baseline/install.sh" --global-only --global-agent both --strategy merge
  [ "$status" -eq 0 ]
  skills="$home/.claude/skills"
  manifest="$home/.claude/.rig-global-manifest"
  [ -f "$skills/rig-review-basics/SKILL.md" ]
  grep -q '^name: rig-review-basics$' "$skills/rig-review-basics/SKILL.md"
  grep -q '~/.claude/skills/rig-review-basics/SKILL.md' "$skills/rig-review-basics/SKILL.md"
  grep -q '~/.agents/skills/rig-review-basics/SKILL.md' "$home/.agents/skills/rig-review-basics/SKILL.md"
  if grep -q '~/.claude/skills/rig-review-basics/SKILL.md' "$home/.agents/skills/rig-review-basics/SKILL.md"; then return 1; fi
  python3 - "$skills" "$manifest" <<'PY'
import json, pathlib, shutil, sys
skills, manifest = map(pathlib.Path, sys.argv[1:])
for name in ("rig-review-basics", "explain", "rig-debug-basics", "refactor"):
    shutil.move(str(skills / name / "SKILL.md"), str(skills / f"{name}.md"))
    (skills / name).rmdir()
manifest.write_text(manifest.read_text().replace(
    "skills/rig-review-basics/SKILL.md", "skills/rig-review-basics.md").replace(
    "skills/explain/SKILL.md", "skills/explain.md").replace(
    "skills/rig-debug-basics/SKILL.md", "skills/rig-debug-basics.md").replace(
    "skills/refactor/SKILL.md", "skills/refactor.md"))
metadata = manifest.with_name(manifest.name + ".json")
data = json.loads(metadata.read_text())
for name in ("rig-review-basics", "explain", "rig-debug-basics", "refactor"):
    data["entries"][f"skills/{name}.md"] = data["entries"].pop(f"skills/{name}/SKILL.md")
metadata.write_text(json.dumps(data) + "\n")
PY
  printf '\n# personal change\n' >> "$skills/explain.md"
  printf 'conflicting destination\n' > "$skills/rig-debug-basics"
  mkdir "$BATS_TEST_TMPDIR/external-refactor"
  cp "$skills/refactor.md" "$BATS_TEST_TMPDIR/external-refactor/SKILL.md"
  ln -s "$BATS_TEST_TMPDIR/external-refactor" "$skills/refactor"
  run env HOME="$home" bash "$REPO_ROOT/install.sh" --global-only --global-agent both --strategy agent-plan
  [ "$status" -eq 3 ]
  python3 - "$output" <<'PY' || return 1
import json, sys
plan = json.loads(sys.argv[1])
artifacts = {item["path"]: item for item in plan["artifacts"]}
assert plan["mode"] == "plan" and plan["status"] == "refused"
assert artifacts["skills/rig-review-basics.md"]["action"] == "remove"
assert artifacts["skills/explain.md"]["classification"] == "customized"
assert artifacts["skills/rig-debug-basics/SKILL.md"]["classification"] == "conflict"
PY
  [ -f "$skills/rig-review-basics.md" ]
  [ ! -e "$skills/rig-review-basics/SKILL.md" ]
  run env HOME="$home" bash "$REPO_ROOT/install.sh" --global-only --global-agent both --strategy upgrade
  [ "$status" -eq 0 ]
  [ ! -e "$skills/rig-review-basics.md" ]
  [ -f "$skills/rig-review-basics/SKILL.md" ]
  [ -f "$skills/explain.md" ]
  grep -q '# personal change' "$skills/explain.md"
  [ ! -e "$skills/explain/SKILL.md" ]
  [ -f "$skills/rig-debug-basics.md" ]
  [ -f "$skills/rig-debug-basics" ]
  [ ! -e "$skills/rig-debug-basics/SKILL.md" ]
  [ -f "$skills/rig-refactor-basics/SKILL.md" ]
  [ ! -e "$skills/refactor.md" ]
  [ -L "$skills/refactor" ]
  if grep -q 'skills/rig-review-basics.md' "$manifest"; then return 1; fi
  grep -q 'skills/rig-review-basics/SKILL.md' "$manifest"
  [[ "$output" == *'Preserved customized renamed Rig artifact: skills/explain.md'* ]] || return 1
}

@test "the per-file overwrite prompt stops at EOF instead of re-prompting forever" {
  # `read ... || true` turned EOF into an empty answer inside `while true`, so
  # a closed stdin re-prompted indefinitely instead of exiting. The prompt is
  # interactive-only, which is why this asserts the source shape rather than
  # driving a pty. Issue #920 moved the loop into one shared helper; the EOF
  # contract must survive that move.
  python3 - "$REPO_ROOT/install.sh" <<'PY'
import sys
src = open(sys.argv[1]).read()
marker = src.index('(o)verwrite  (s)kip  (d)iff')
start = src.index('prompt_customized_file_choice()', 0, marker)
end = src.index('\n}\n', marker)
block = src[start:end]
assert 'while true; do' in block, 'per-file prompt lost its loop'
assert 'if ! read -r -p' in block, 'per-file prompt does not distinguish EOF from an empty line'
read_line = next(line for line in block.splitlines() if 'read -r -p' in line)
assert '|| true' not in read_line, 'per-file prompt still swallows EOF and re-prompts: ' + read_line
eof_path = block.split('case', 1)[0]
assert 'return' in eof_path or 'break' in eof_path, 'EOF path does not leave the prompt loop'
PY
}

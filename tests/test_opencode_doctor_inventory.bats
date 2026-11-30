#!/usr/bin/env bats

setup() {
  export PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$PROJECT/bin" "$PROJECT/.rig/memory" "$PROJECT/.opencode/skills/rig-task" "$PROJECT/.opencode/commands"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$PROJECT/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$PROJECT/bin/rig-path.py"
  chmod +x "$PROJECT/bin/rig"
  git -C "$PROJECT" init -q
  printf 'skill\n' > "$PROJECT/.opencode/skills/rig-task/SKILL.md"
  printf 'command\n' > "$PROJECT/.opencode/commands/rig-task.md"
  printf 'user\n' > "$PROJECT/.opencode/commands/custom.md"
  printf '%s\n' 'hash .opencode/skills/rig-task/SKILL.md' 'hash .opencode/commands/rig-task.md' > "$PROJECT/.rig/memory/.rig-manifest"
  printf '%s\n' '{"schema_version":1,"agents":["opencode"]}' > "$PROJECT/.rig/install-targets.json"
  cat > "$PROJECT/.rig/memory/.rig-manifest.json" <<'JSON'
{"schema_version":1,"entries":{".opencode/skills/rig-task/SKILL.md":{"owner":"rig"},".opencode/commands/rig-task.md":{"owner":"rig"}}}
JSON
}

assert_inventory() {
  EXPECTED_SKILLS="$1" EXPECTED_COMMANDS="$2" JSON_OUTPUT="$output" python3 - <<'PY'
import json, os
checks = {item["name"]: item for item in json.loads(os.environ["JSON_OUTPUT"])["checks"]}
assert checks["opencode_skills"]["state"] == os.environ["EXPECTED_SKILLS"], checks["opencode_skills"]
assert checks["opencode_commands"]["state"] == os.environ["EXPECTED_COMMANDS"], checks["opencode_commands"]
assert "custom.md" not in checks["opencode_commands"]["detail"]
PY
}

@test "doctor inventories only exact Rig-owned OpenCode assets" {
  run "$PROJECT/bin/rig" doctor --json
  assert_inventory pass pass
}

@test "doctor reports AGENTS precedence without changing user instructions" {
  printf 'user instructions\n' > "$PROJECT/AGENTS.md"
  run "$PROJECT/bin/rig" doctor --json
  JSON_OUTPUT="$output" python3 - <<'PY'
import json, os
checks = {item["name"]: item for item in json.loads(os.environ["JSON_OUTPUT"])["checks"]}
assert checks["opencode_project_instructions"]["state"] == "advisory"
assert "may hide" in checks["opencode_project_instructions"]["detail"]
PY
  [ "$(cat "$PROJECT/AGENTS.md")" = 'user instructions' ]
  rm "$PROJECT/AGENTS.md"
  run "$PROJECT/bin/rig" doctor --json
  JSON_OUTPUT="$output" python3 - <<'PY'
import json, os
checks = {item["name"]: item for item in json.loads(os.environ["JSON_OUTPUT"])["checks"]}
assert checks["opencode_project_instructions"]["state"] == "pass"
PY
}

@test "doctor reports missing Rig-owned OpenCode command without offering automatic repair" {
  rm "$PROJECT/.opencode/commands/rig-task.md"
  run "$PROJECT/bin/rig" doctor --json
  assert_inventory pass fail
  JSON_OUTPUT="$output" python3 - <<'PY'
import json, os
checks = {item["name"]: item for item in json.loads(os.environ["JSON_OUTPUT"])["checks"]}
assert "preview a project-only Rig installer upgrade" in checks["opencode_commands"]["fix"]
assert "custom.md" not in checks["opencode_commands"]["detail"]
PY
}

@test "doctor rejects a symlink at an owned OpenCode path" {
  mv "$PROJECT/.opencode/skills/rig-task/SKILL.md" "$BATS_TEST_TMPDIR/outside-skill"
  ln -s "$BATS_TEST_TMPDIR/outside-skill" "$PROJECT/.opencode/skills/rig-task/SKILL.md"
  run "$PROJECT/bin/rig" doctor --json
  assert_inventory fail pass
}

@test "doctor treats a selected but undelivered OpenCode family as advisory" {
  rm "$PROJECT/.opencode/commands/rig-task.md"
  python3 - "$PROJECT/.rig/memory/.rig-manifest.json" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1]); data = json.loads(p.read_text())
del data["entries"][".opencode/commands/rig-task.md"]
p.write_text(json.dumps(data))
PY
  run "$PROJECT/bin/rig" doctor --json
  assert_inventory pass advisory
}

@test "doctor skips OpenCode families on an unselected target without a Rig-owned baseline" {
  printf '%s\n' '{"schema_version":1,"agents":["codex"]}' > "$PROJECT/.rig/install-targets.json"
  printf '%s\n' '{"schema_version":1,"entries":{}}' > "$PROJECT/.rig/memory/.rig-manifest.json"
  run "$PROJECT/bin/rig" doctor --json
  assert_inventory skipped skipped
}

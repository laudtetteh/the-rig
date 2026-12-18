#!/usr/bin/env bats
#
# tests/test_rig_verify.bats — /rig-verify evidence gate (#974)
#
# Exercises the deterministic core extracted from
# templates/project/.claude/commands/rig-verify.md against seeded fixtures.
# Every run asserts "$status". Guards cover the clean path, failing/skipped/
# optional/required checks, hook bypass (explicit and unwired), merge-base and
# unresolvable bases, non-ASCII and space paths, config grammar, artifact
# secrecy and gitignore, risk tiers, ambiguous tasks, nested-directory and
# rename scope, subdirectory invocation, and artifact self-exclusion.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND_DIR="$REPO_ROOT/templates/project/.claude/commands"
VERIFY_COMMAND="$COMMAND_DIR/rig-verify.md"
TASK_FILE_REL=".rig/tasks/active/TASK_verify.md"

setup() {
  TEST_REPO="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$TEST_REPO/src" "$TEST_REPO/hooks" \
    "$TEST_REPO/.rig/tasks/active" "$TEST_REPO/.rig/memory"

  git init -q -b main "$TEST_REPO"
  git -C "$TEST_REPO" config user.email verify@example.com
  git -C "$TEST_REPO" config user.name "Verify Test"

  printf '#!/bin/sh\nexit 0\n' > "$TEST_REPO/hooks/pre-commit"
  printf '#!/bin/sh\nexit 0\n' > "$TEST_REPO/hooks/commit-msg"
  chmod +x "$TEST_REPO/hooks/pre-commit" "$TEST_REPO/hooks/commit-msg"
  git -C "$TEST_REPO" config core.hooksPath hooks

  cp "$REPO_ROOT/templates/project/.rig/memory/.gitignore" "$TEST_REPO/.rig/memory/.gitignore"

  cat > "$TEST_REPO/CLAUDE.md" <<'MD'
# Verify fixture

```
base-branch: main
test-command: true
lint-command: true
```
MD

  set_task_paths src/a.py

  git -C "$TEST_REPO" add -A
  git -C "$TEST_REPO" commit -qm "initial"
  git -C "$TEST_REPO" checkout -qb feat/verify
  printf 'print(1)\n' > "$TEST_REPO/src/a.py"
  git -C "$TEST_REPO" add src/a.py

  CORE_PY="$BATS_TEST_TMPDIR/rig_verify_core.py"
  extract_core
  artifact_json="$TEST_REPO/.rig/memory/verification-evidence.json"
}

set_task_paths() {
  local testing="${TESTING_REQUIRED:-yes}" path
  {
    printf '# Task: verify\n\n## Files likely affected\n\n'
    for path in "$@"; do
      printf -- '- `%s` - fixture path\n' "$path"
    done
    printf '\n## Testing\n\n**Required**: %s\n' "$testing"
  } > "$TEST_REPO/$TASK_FILE_REL"
}

append_task_paths() {
  local path file tmp
  file="$TEST_REPO/$TASK_FILE_REL"
  tmp="$BATS_TEST_TMPDIR/task.tmp"
  for path in "$@"; do
    awk -v entry="- \`$path\` - fixture path" \
      '/^## Testing$/{print entry} {print}' "$file" > "$tmp"
    mv "$tmp" "$file"
  done
}

extract_core() {
  awk '/^# rig-verify-core:start$/{found=1} found{print} /^# rig-verify-core:end$/{if(found) exit}' \
    "$VERIFY_COMMAND" > "$BATS_TEST_TMPDIR/rig_verify_block.sh"
  sed -n "/<<'VERIFY_CORE_PY'/,/^VERIFY_CORE_PY\$/p" "$BATS_TEST_TMPDIR/rig_verify_block.sh" \
    | sed '1d;$d' > "$CORE_PY"
  [ -s "$CORE_PY" ]
}

verify() {
  run python3 "$CORE_PY" --repo "$TEST_REPO" --rig-dir "$TEST_REPO/.rig" "$@"
}

@test "rig-verify: the documented block extracts to a runnable core" {
  [ -s "$CORE_PY" ]
  run python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$CORE_PY"
  [ "$status" -eq 0 ]
}

@test "rig-verify: clean path verifies, writes the artifact, and exits 0" {
  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"Verified: yes"* ]] || return 1
  [[ "$output" == *"Risk tier: low"* ]] || return 1
  [[ "$output" == *"Hooks: healthy"* ]] || return 1
  [[ "$output" == *"working tree dirty"* ]] || return 1
  [ -f "$artifact_json" ]

  run python3 - "$artifact_json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert data["schema_version"] == 2
assert data["verified"] is True
assert data["blocked_reasons"] == []
assert data["diff"]["files"] == 1
assert data["diff"]["paths"] == ["src/a.py"]
assert data["commit"]["tree"]
assert all(c["status"] == "ran" and c["exit_code"] == 0 for c in data["checks"])
assert all("output_tail" not in c for c in data["checks"])
PY
  [ "$status" -eq 0 ]
}

@test "rig-verify: a failing required check refuses verification" {
  verify --check "tests=false"
  [ "$status" -eq 3 ]
  [[ "$output" == *"tests: FAIL"* ]] || return 1
  [[ "$output" == *"Verified: NO"* ]] || return 1
  [[ "$output" == *"required check failed: tests"* ]] || return 1
}

@test "rig-verify: a skipped required check refuses verification and records the reason" {
  verify --skip "tests=this machine cannot run the suite"
  [ "$status" -eq 3 ]
  [[ "$output" == *"tests: SKIPPED - this machine cannot run the suite"* ]] || return 1
  [[ "$output" == *"[required]"* ]] || return 1
  [[ "$output" == *"required check skipped: tests"* ]] || return 1
}

@test "rig-verify: a skipped optional check does not block" {
  verify --check "playwright=npx playwright test" --skip "playwright=browser unavailable"
  [ "$status" -eq 0 ]
  [[ "$output" == *"playwright: SKIPPED - browser unavailable"* ]] || return 1
  [[ "$output" == *"Verified: yes"* ]] || return 1
}

@test "rig-verify: a skip for an unconfigured check is recorded, not dropped" {
  verify --skip "playwright=browser unavailable"
  [ "$status" -eq 0 ]
  [[ "$output" == *"playwright: SKIPPED - browser unavailable"* ]] || return 1
}

@test "rig-verify: Required optional keeps a failing test non-blocking" {
  TESTING_REQUIRED=optional set_task_paths src/a.py
  verify --check "tests=false"
  [ "$status" -eq 0 ]
  [[ "$output" == *"tests: FAIL"* ]] || return 1
  [[ "$output" == *"Verified: yes"* ]] || return 1
}

@test "rig-verify: an explicit --check with no configured command is required" {
  printf '# Verify fixture\n\n```\nbase-branch: main\nlint-command: true\n```\n' > "$TEST_REPO/CLAUDE.md"
  set_task_paths src/a.py CLAUDE.md
  verify --check "tests=false"
  [ "$status" -eq 3 ]
  [[ "$output" == *"required check failed: tests"* ]] || return 1
}

@test "rig-verify: bypassed git hooks refuse verification" {
  git -C "$TEST_REPO" config core.hooksPath /dev/null
  verify
  [ "$status" -eq 3 ]
  [[ "$output" == *"Hooks: BYPASSED"* ]] || return 1
  [[ "$output" == *"git hooks bypassed"* ]] || return 1
}

@test "rig-verify: a misrouted hooks directory refuses verification" {
  git -C "$TEST_REPO" config core.hooksPath hooks-does-not-exist
  verify
  [ "$status" -eq 3 ]
  [[ "$output" == *"Hooks: BYPASSED"* ]] || return 1
}

@test "rig-verify: unwired hook scripts refuse verification and can be declared" {
  mkdir -p "$TEST_REPO/.husky"
  printf '#!/bin/sh\nexit 0\n' > "$TEST_REPO/.husky/pre-commit"
  append_task_paths .husky/pre-commit
  git -C "$TEST_REPO" config --unset core.hooksPath
  verify
  [ "$status" -eq 3 ]
  [[ "$output" == *"Hooks: BYPASSED"* ]] || return 1
  [[ "$output" == *"core.hooksPath is not set"* ]] || return 1

  verify --hooks-override "hooks are wired by the release job"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Hooks: DECLARED BYPASS - hooks are wired by the release job"* ]] || return 1
  [[ "$output" == *"Verified: yes"* ]] || return 1
}

@test "rig-verify: the change set uses the merge base, not the base tip" {
  git -C "$TEST_REPO" commit -qm "branch work"
  git -C "$TEST_REPO" checkout -q main
  mkdir -p "$TEST_REPO/src"
  printf 'x = 1\n' > "$TEST_REPO/src/main-only.py"
  git -C "$TEST_REPO" add src/main-only.py
  git -C "$TEST_REPO" commit -qm "main moves"
  git -C "$TEST_REPO" checkout -q feat/verify

  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 files"* ]] || return 1
  [[ "$output" != *"main-only.py"* ]] || return 1
}

@test "rig-verify: an unresolvable base refuses verification" {
  git -C "$TEST_REPO" branch -m main trunk
  verify
  [ "$status" -eq 3 ]
  [[ "$output" == *"configured base does not resolve: main"* ]] || return 1
  [[ "$output" == *"Verified: NO"* ]] || return 1
}

@test "rig-verify: a non-ASCII path stays in scope" {
  set_task_paths src/a.py "docs/café.md"
  mkdir -p "$TEST_REPO/docs"
  printf 'café\n' > "$TEST_REPO/docs/café.md"
  git -C "$TEST_REPO" add "docs/café.md"

  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"in scope"* ]] || return 1
  run python3 - "$artifact_json" <<'PY'
import json, sys
paths = json.load(open(sys.argv[1]))["diff"]["paths"]
assert "docs/café.md" in paths, paths
PY
  [ "$status" -eq 0 ]
}

@test "rig-verify: filenames containing a spaced dash stay in scope" {
  set_task_paths src/a.py "docs/Q3 - report.md" "Release - Notes.md"
  mkdir -p "$TEST_REPO/docs"
  printf 'q3\n' > "$TEST_REPO/docs/Q3 - report.md"
  printf 'notes\n' > "$TEST_REPO/Release - Notes.md"
  git -C "$TEST_REPO" add "docs/Q3 - report.md" "Release - Notes.md"

  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"in scope"* ]] || return 1
  run python3 - "$artifact_json" <<'PY'
import json, sys
paths = json.load(open(sys.argv[1]))["diff"]["paths"]
assert "docs/Q3 - report.md" in paths, paths
assert "Release - Notes.md" in paths, paths
PY
  [ "$status" -eq 0 ]
}

@test "rig-verify: a declared path with spaces matches" {
  set_task_paths src/a.py "src/my file.md"
  printf 'spaced\n' > "$TEST_REPO/src/my file.md"
  git -C "$TEST_REPO" add "src/my file.md"

  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"in scope"* ]] || return 1
}

@test "rig-verify: indented config keys are read like bin/rig-config" {
  printf '# Verify fixture\n\n```\nbase-branch: main\n  test-command: false\nlint-command: true\n```\n' > "$TEST_REPO/CLAUDE.md"
  set_task_paths src/a.py CLAUDE.md
  verify
  [ "$status" -eq 3 ]
  [[ "$output" == *"tests: FAIL"* ]] || return 1
}

@test "rig-verify: duplicate config keys are invalid, not first-wins" {
  printf '# Verify fixture\n\n```\nbase-branch: main\ntest-command: true\ntest-command: false\nlint-command: true\n```\n' > "$TEST_REPO/CLAUDE.md"
  verify
  [ "$status" -eq 2 ]
}

@test "rig-verify: a quoted # inside a command is not a comment" {
  cat > "$TEST_REPO/CLAUDE.md" <<'MD'
# Verify fixture

```
base-branch: main
test-command: "echo '# kept'"
lint-command: true
```
MD
  set_task_paths src/a.py CLAUDE.md
  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"tests: PASS"* ]] || return 1
}

@test "rig-verify: the installed bin/rig-config drives config with the same result" {
  mkdir -p "$TEST_REPO/bin"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$TEST_REPO/bin/rig-config"
  chmod +x "$TEST_REPO/bin/rig-config"
  printf '# Verify fixture\n\n```\nbase-branch: main\n  test-command: false\nlint-command: true\n```\n' > "$TEST_REPO/CLAUDE.md"
  set_task_paths src/a.py CLAUDE.md
  verify
  [ "$status" -eq 3 ]
  [[ "$output" == *"tests: FAIL"* ]] || return 1

  printf '# Verify fixture\n\n```\nbase-branch: main\ntest-command: true\ntest-command: false\n```\n' > "$TEST_REPO/CLAUDE.md"
  verify
  [ "$status" -eq 2 ]
}

@test "rig-verify: the artifact omits command output and is gitignored" {
  secret="$BATS_TEST_TMPDIR/secret.txt"
  printf 'AWS_SECRET_ACCESS_KEY=AKIAIOSFODNN7EXAMPLE\n' > "$secret"
  verify --check "lint=cat $secret" --check "tests=true"
  [ "$status" -eq 0 ]

  run grep -q "AKIA" "$artifact_json"
  [ "$status" -ne 0 ]
  run grep -q "AKIA" "$TEST_REPO/.rig/memory/verification-evidence.md"
  [ "$status" -ne 0 ]

  run git -C "$TEST_REPO" check-ignore -q .rig/memory/verification-evidence.json
  [ "$status" -eq 0 ]
  run git -C "$TEST_REPO" check-ignore -q .rig/memory/verification-evidence.md
  [ "$status" -eq 0 ]
}

@test "rig-verify: the artifact does not become part of the next change set" {
  verify
  [ "$status" -eq 0 ]
  verify
  [ "$status" -eq 0 ]
  run python3 - "$artifact_json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert data["diff"]["paths"] == ["src/a.py"], data["diff"]["paths"]
assert data["diff"]["untracked"] == 0, data["diff"]["untracked"]
PY
  [ "$status" -eq 0 ]
}

@test "rig-verify: untracked binaries do not inflate added lines" {
  set_task_paths src/a.py src/blob.bin
  verify
  [ "$status" -eq 0 ]
  baseline_added=$(python3 -c "import json; print(json.load(open('$artifact_json'))['diff']['added'])")

  printf '\0\0\0\0\n' > "$TEST_REPO/src/blob.bin"
  verify
  [ "$status" -eq 0 ]
  run python3 - "$artifact_json" "$baseline_added" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert data["diff"]["added"] == int(sys.argv[2]), data["diff"]
assert data["diff"]["binary"] >= 1, data["diff"]["binary"]
assert "src/blob.bin" in data["diff"]["paths"], data["diff"]["paths"]
PY
  [ "$status" -eq 0 ]
}

@test "rig-verify: an out-of-scope file refuses verification without an override" {
  printf 'x = 1\n' > "$TEST_REPO/src/extra.py"
  git -C "$TEST_REPO" add src/extra.py
  verify
  [ "$status" -eq 3 ]
  [[ "$output" == *"OUT OF SCOPE: src/extra.py"* ]] || return 1
  [[ "$output" == *"out of declared scope"* ]] || return 1
}

@test "rig-verify: an explicit scope override is logged and unblocks" {
  printf 'x = 1\n' > "$TEST_REPO/src/extra.py"
  git -C "$TEST_REPO" add src/extra.py
  verify --scope-override "approved in review #974"
  [ "$status" -eq 0 ]
  [[ "$output" == *"OUT OF SCOPE: src/extra.py (override: approved in review #974)"* ]] || return 1

  run python3 - "$artifact_json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert data["scope"]["override"] == "approved in review #974"
assert data["scope"]["out_of_scope"] == ["src/extra.py"]
PY
  [ "$status" -eq 0 ]
}

@test "rig-verify: a task-file scope override unblocks without a flag" {
  printf 'x = 1\n' > "$TEST_REPO/src/extra.py"
  git -C "$TEST_REPO" add src/extra.py
  printf '\n**Approved scope changes**: extra.py approved by owner\n' >> "$TEST_REPO/$TASK_FILE_REL"
  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"override: extra.py approved by owner"* ]] || return 1
}

@test "rig-verify: a declared nested directory matches its descendants" {
  set_task_paths src/a.py src/sub
  mkdir -p "$TEST_REPO/src/sub"
  printf 'nested\n' > "$TEST_REPO/src/sub/x.py"
  git -C "$TEST_REPO" add src/sub/x.py
  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"in scope"* ]] || return 1
}

@test "rig-verify: a rename exposes the source path to the scope check" {
  git -C "$TEST_REPO" add src/a.py
  git -C "$TEST_REPO" commit -qm "source file"
  set_task_paths src/b.py
  git -C "$TEST_REPO" mv src/a.py src/b.py
  verify --base HEAD --scope-override "rename fixture"
  [ "$status" -eq 0 ]
  run python3 - "$artifact_json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert "src/a.py" in data["scope"]["out_of_scope"], (data["scope"], data["diff"]["paths"])
assert "src/b.py" in data["diff"]["paths"], data["diff"]["paths"]
PY
  [ "$status" -eq 0 ]
}

@test "rig-verify: a pure rename does not consume the line budget" {
  python3 - "$TEST_REPO/src/a.py" <<'PY'
import sys
open(sys.argv[1], "w").write("\n".join(f"line {i}" for i in range(400)) + "\n")
PY
  git -C "$TEST_REPO" add src/a.py
  git -C "$TEST_REPO" commit -qm "large file"
  set_task_paths src/b.py
  git -C "$TEST_REPO" mv src/a.py src/b.py

  verify --base HEAD --max-lines 100 --scope-override "rename fixture"
  [ "$status" -eq 0 ]
  [[ "$output" != *"OVERSIZED"* ]] || return 1
  run python3 - "$artifact_json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert data["review_budget"]["changed_lines"] < 100, data["review_budget"]
assert data["review_budget"]["oversized"] is False, data["review_budget"]
assert "src/a.py" in data["scope"]["out_of_scope"], data["scope"]
PY
  [ "$status" -eq 0 ]
}

@test "rig-verify: a backticked description does not become a scope pattern" {
  cat > "$TEST_REPO/$TASK_FILE_REL" <<'MD'
# Task: verify

## Files likely affected

- `src/a.py — the only declared file`

## Testing

**Required**: yes
MD
  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"in scope"* ]] || return 1
}

@test "rig-verify: a missing --task file is bad input (exit 2)" {
  verify --task "$BATS_TEST_TMPDIR/does-not-exist.md"
  [ "$status" -eq 2 ]
  [[ "$output" == *"--task"* ]] || [[ "$output" == *"does not exist"* ]] || return 1
}

@test "rig-verify: a prior artifact is excluded even without --out" {
  mkdir -p "$TEST_REPO/docs"
  printf '{"old": true}\n' > "$TEST_REPO/docs/verification-evidence.json"
  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"in scope"* ]] || return 1
  run python3 - "$artifact_json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert "docs/verification-evidence.json" not in data["diff"]["paths"], data["diff"]["paths"]
PY
  [ "$status" -eq 0 ]
}

@test "rig-verify: origin/main ahead of a behind local main is the merge base" {
  git -C "$TEST_REPO" add src/a.py
  git -C "$TEST_REPO" commit -qm "branch work"
  local initial
  initial=$(git -C "$TEST_REPO" rev-parse main)

  git -C "$TEST_REPO" checkout -q main
  mkdir -p "$TEST_REPO/src"
  printf 'upstream\n' > "$TEST_REPO/src/upstream-only.py"
  git -C "$TEST_REPO" add src/upstream-only.py
  git -C "$TEST_REPO" commit -qm "upstream moves"
  git -C "$TEST_REPO" update-ref refs/remotes/origin/main HEAD
  git -C "$TEST_REPO" checkout -q feat/verify
  git -C "$TEST_REPO" rebase -q origin/main
  git -C "$TEST_REPO" branch -f main "$initial"

  # The wired command must pass the fetched base ref.
  verify --base origin/main
  [ "$status" -eq 0 ]
  [[ "$output" != *"upstream-only.py"* ]] || return 1
  run python3 - "$artifact_json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert data["diff"]["base_requested"] == "origin/main", data["diff"]
assert len(data["diff"]["base"]) == 40, data["diff"]["base"]
PY
  [ "$status" -eq 0 ]

  # Local main is behind: without --base the upstream commit leaks in.
  verify
  [ "$status" -eq 3 ]
  [[ "$output" == *"upstream-only.py"* ]] || return 1
}

@test "rig-verify: multiple active tasks refuse instead of disabling scope" {
  cp "$TEST_REPO/$TASK_FILE_REL" "$TEST_REPO/.rig/tasks/active/TASK_second.md"
  verify
  [ "$status" -eq 3 ]
  [[ "$output" == *"scope ambiguous"* ]] || return 1
  [[ "$output" == *"pass --task"* ]] || return 1

  verify --task "$TEST_REPO/$TASK_FILE_REL"
  [ "$status" -eq 0 ]
}

@test "rig-verify: no active task reports scope as not asserted" {
  rm -f "$TEST_REPO/$TASK_FILE_REL"
  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"not asserted"* ]] || return 1
}

@test "rig-verify: --repo defaults to the worktree root from a subdirectory" {
  cd "$TEST_REPO/src"
  run python3 "$CORE_PY" --rig-dir "$TEST_REPO/.rig"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Hooks: healthy"* ]] || return 1
  [[ "$output" == *"1 files"* ]] || return 1
}

@test "rig-verify: the review-budget signal flags an oversized change set" {
  verify --max-files 0
  [ "$status" -eq 0 ]
  [[ "$output" == *"Review budget: OVERSIZED"* ]] || return 1
  [[ "$output" == *"Risk tier: medium"* ]] || return 1
}

@test "rig-verify: a security-sensitive path raises the risk tier" {
  mkdir -p "$TEST_REPO/.github/workflows"
  printf 'on: push\n' > "$TEST_REPO/.github/workflows/ci.yml"
  git -C "$TEST_REPO" add .github/workflows/ci.yml
  append_task_paths .github/workflows/ci.yml
  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"Risk tier: high"* ]] || return 1
}

@test "rig-verify: shipped guard rails raise the risk tier" {
  mkdir -p "$TEST_REPO/templates/project/.husky"
  printf '#!/bin/sh\nexit 0\n' > "$TEST_REPO/templates/project/.husky/pre-commit"
  printf '# brain\n' > "$TEST_REPO/templates/project/CLAUDE.md"
  git -C "$TEST_REPO" add templates/project/.husky/pre-commit templates/project/CLAUDE.md
  append_task_paths templates/project/.husky/pre-commit templates/project/CLAUDE.md
  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"Risk tier: high"* ]] || return 1
  [[ "$output" == *"templates/project/CLAUDE.md"* ]] || return 1
}

@test "rig-ship: Step 3.9 executes with BASE unset and passes the fetched ref" {
  local ship="$COMMAND_DIR/rig-ship.md"
  local block="$BATS_TEST_TMPDIR/ship-verify-block.sh"
  sed -n '/^# ship-verify-run:start$/,/^# ship-verify-run:end$/p' "$ship" > "$block"
  [ -s "$block" ]

  mkdir -p "$TEST_REPO/bin"
  cat > "$TEST_REPO/bin/rig" <<'SH'
#!/bin/sh
case "$1 $2" in
  "base-remote "*) echo origin ;;
  "task inventory") printf '{"state":"installed","ok":true,"rig_dir":"%s"}\n' "$PWD/.rig" ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$TEST_REPO/bin/rig"

  local remote="$BATS_TEST_TMPDIR/origin.git"
  git init -q --bare "$remote"
  git -C "$TEST_REPO" remote add origin "$remote" 2>/dev/null || \
    git -C "$TEST_REPO" remote set-url origin "$remote"
  git -C "$TEST_REPO" push -q origin main

  local args="$BATS_TEST_TMPDIR/verify-args.txt"
  run bash -c '
    rig_verify_evidence() { printf "%s\n" "$@" > "$ARGS_FILE"; }
    export ARGS_FILE="$1"
    cd "$2" || exit 1
    unset BASE
    . "$3"
  ' _ "$args" "$TEST_REPO" "$block"
  [ "$status" -eq 0 ]
  grep -qx -- "--base" "$args"
  grep -qx "origin/main" "$args"
}

@test "rig-verify: the documented exit codes cover a missing --task file" {
  grep -Fq 'missing `--task` file' "$COMMAND_DIR/rig-verify.md"
  grep -Fq 'missing `--task` file' "$COMMAND_DIR/rig-ship.md"
  grep -Fq 'is bad input and exits 2' "$COMMAND_DIR/rig-verify.md"
}

@test "rig-verify: a bad invocation exits 2" {
  run python3 "$CORE_PY" --repo "$TEST_REPO" --check "not-a-pair"
  [ "$status" -eq 2 ]
}

@test "rig-ship: gates the PR on the post-commit verification block" {
  grep -Fq "## Step 3.9 — Verification evidence and diff-scope gate" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "It is
**provisional**" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "Only the post-commit block is authoritative" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "Re-run \`/rig-verify\` against the commit you just created" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "The PR body must carry the **post-commit**" "$COMMAND_DIR/rig-ship.md"
  grep -Fq 'git rev-parse --short=12 HEAD^{tree}' "$COMMAND_DIR/rig-ship.md"
  grep -Fq "Step 4.5 code review is **mandatory**" "$COMMAND_DIR/rig-ship.md"
}

@test "rig-review-diff: human review precedes the AI pass and the AI pass is a delta" {
  grep -Fq "6. **Human review comes first; the AI pass is a delta.**" "$COMMAND_DIR/rig-review-diff.md"
  grep -Fq "### Review order (\`HUMAN_REVIEW\`)" "$COMMAND_DIR/rig-review-diff.md"
  grep -Fq "the AI pass is \`advisory\`" "$COMMAND_DIR/rig-review-diff.md"
  grep -Fq -- "- Human review:" "$COMMAND_DIR/rig-review-diff.md"
  grep -Fq "AI pass is a <delta | advisory> against human review" "$COMMAND_DIR/rig-review-diff.md"
}

@test "verification rules and PR template carry the evidence contract" {
  local rules="$REPO_ROOT/templates/project/.rig/rules/verification.md"
  grep -Fq "## Verification evidence is an artifact, not a claim" "$rules"
  grep -Fq "**\`Verified: yes\` requires all three:**" "$rules"
  grep -Fq "never the output itself" "$rules"
  grep -Fq "are reserved:" "$rules"

  local template="$REPO_ROOT/templates/project/.github/PULL_REQUEST_TEMPLATE.md"
  grep -Fq "## Verification evidence" "$template"
  grep -Fq "Paste the /rig-verify block verbatim" "$template"

  local ignore="$REPO_ROOT/templates/project/.rig/memory/.gitignore"
  grep -Fqx "verification-evidence.json" "$ignore"
  grep -Fqx "verification-evidence.md" "$ignore"
}

@test "rig-help lists /rig-verify for discoverability" {
  grep -Fq '| `/rig-verify` |' "$COMMAND_DIR/rig-help.md"
}

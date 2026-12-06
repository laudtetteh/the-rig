#!/usr/bin/env bats
#
# tests/test_rig_verify.bats — /rig-verify evidence gate (#974)
#
# Exercises the deterministic core extracted from
# templates/project/.claude/commands/rig-verify.md against seeded fixtures:
# the clean path, a failing required check, a skipped required check, a git-hook
# bypass, a diff-scope failure, an explicit scope override, the review-budget
# signal, and the security-sensitive risk tier. Every run asserts "$status".

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND_DIR="$REPO_ROOT/templates/project/.claude/commands"
VERIFY_COMMAND="$COMMAND_DIR/rig-verify.md"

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

  cat > "$TEST_REPO/CLAUDE.md" <<'MD'
# Verify fixture

```
base-branch: main
test-command: true
lint-command: true
```
MD

  cat > "$TEST_REPO/.rig/tasks/active/TASK_verify.md" <<'MD'
# Task: verify

## Files likely affected

- `src/a.py` - the only declared task file

## Testing

**Required**: yes
MD

  git -C "$TEST_REPO" add -A
  git -C "$TEST_REPO" commit -qm "initial"
  git -C "$TEST_REPO" checkout -qb feat/verify
  printf 'print(1)\n' > "$TEST_REPO/src/a.py"
  git -C "$TEST_REPO" add src/a.py

  CORE_PY="$BATS_TEST_TMPDIR/rig_verify_core.py"
  extract_core
}

extract_core() {
  # Extract the function block, then recover the Python body from the heredoc
  # so a single google-free source of truth (the command file) drives the test.
  awk '/^# rig-verify-core:start$/{found=1} found{print} /^# rig-verify-core:end$/{if(found) exit}' \
    "$VERIFY_COMMAND" > "$BATS_TEST_TMPDIR/rig_verify_block.sh"
  sed -n "/<<'VERIFY_CORE_PY'/,/^VERIFY_CORE_PY\$/p" "$BATS_TEST_TMPDIR/rig_verify_block.sh" \
    | sed '1d;$d' > "$CORE_PY"
  [ -s "$CORE_PY" ]
}

verify() {
  run python3 "$CORE_PY" --repo "$TEST_REPO" --rig-dir "$TEST_REPO/.rig" "$@"
}

write_artifact() {
  printf '%s\n' "$TEST_REPO/.rig/memory/verification-evidence.json"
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
  [ -f "$(write_artifact)" ]

  run python3 - "$(write_artifact)" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert data["schema_version"] == 1
assert data["verified"] is True
assert data["blocked_reasons"] == []
assert data["diff"]["files"] == 1
assert data["diff"]["paths"] == ["src/a.py"]
assert all(c["status"] == "ran" and c["exit_code"] == 0 for c in data["checks"])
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

@test "rig-verify: bypassed git hooks refuse verification" {
  git -C "$TEST_REPO" config core.hooksPath /dev/null
  verify
  [ "$status" -eq 3 ]
  [[ "$output" == *"Hooks: BYPASSED"* ]] || return 1
  [[ "$output" == *"git hooks bypassed"* ]] || return 1
  [[ "$output" == *"Verified: NO"* ]] || return 1
}

@test "rig-verify: a misrouted hooks directory refuses verification" {
  git -C "$TEST_REPO" config core.hooksPath hooks-does-not-exist
  verify
  [ "$status" -eq 3 ]
  [[ "$output" == *"Hooks: BYPASSED"* ]] || return 1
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
  [[ "$output" == *"Verified: yes"* ]] || return 1

  run python3 - "$(write_artifact)" <<'PY'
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
  printf '\n**Approved scope changes**: extra.py approved by owner\n' >> "$TEST_REPO/.rig/tasks/active/TASK_verify.md"
  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"override: extra.py approved by owner"* ]] || return 1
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
  cat > "$TEST_REPO/.rig/tasks/active/TASK_verify.md" <<'MD'
# Task: verify

## Files likely affected

- `src/a.py` - the only declared task file
- `.github/workflows/ci.yml` - CI change

## Testing

**Required**: yes
MD
  verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"Risk tier: high"* ]] || return 1
  [[ "$output" == *".github/workflows/ci.yml"* ]] || return 1
}

@test "rig-verify: a bad invocation exits 2" {
  run python3 "$CORE_PY" --repo "$TEST_REPO" --check "not-a-pair"
  [ "$status" -eq 2 ]
}

@test "rig-ship: blocks on the verification gate and routes high-risk review" {
  grep -Fq "## Step 3.9 — Verification evidence and diff-scope gate" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "This gate is blocking." "$COMMAND_DIR/rig-ship.md"
  grep -Fq "rig_verify_evidence --repo \"\$REPO\" --rig-dir \"\$RIG_DIR\"" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "3 — not verified." "$COMMAND_DIR/rig-ship.md"
  grep -Fq "OVERSIZED" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "Step 4.5 code review is **mandatory**" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "Verification: /rig-verify" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "Review order: human review recorded" "$COMMAND_DIR/rig-ship.md"
}

@test "rig-review: human review precedes the AI pass and the AI pass is a delta" {
  grep -Fq "6. **Human review comes first; the AI pass is a delta.**" "$COMMAND_DIR/rig-review.md"
  grep -Fq "### Review order (\`HUMAN_REVIEW\`)" "$COMMAND_DIR/rig-review.md"
  grep -Fq "the AI pass is \`advisory\`" "$COMMAND_DIR/rig-review.md"
  grep -Fq -- "- Human review:" "$COMMAND_DIR/rig-review.md"
  grep -Fq "AI pass is a <delta | advisory> against human review" "$COMMAND_DIR/rig-review.md"
}

@test "verification rules and PR template carry the evidence contract" {
  local rules="$REPO_ROOT/templates/project/.rig/rules/verification.md"
  grep -Fq "## Verification evidence is an artifact, not a claim" "$rules"
  grep -Fq "**\`Verified: yes\` requires all three:**" "$rules"
  grep -Fq "A skipped required check is not a" "$rules"

  local template="$REPO_ROOT/templates/project/.github/PULL_REQUEST_TEMPLATE.md"
  grep -Fq "## Verification evidence" "$template"
  grep -Fq "Paste the /rig-verify block verbatim" "$template"
}

@test "rig-help lists /rig-verify for discoverability" {
  grep -Fq '| `/rig-verify` |' "$COMMAND_DIR/rig-help.md"
}

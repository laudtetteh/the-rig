#!/usr/bin/env bats
# Integration coverage for `rig apply --plan` against the real install.sh
# (#1107). The installer source is a minimal template tree (a handful of
# files) seeded once; each test restores that real installed state at the same
# absolute path.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
# shellcheck source=tests/lib/rig_install_fixture.bash
source "$REPO_ROOT/tests/lib/rig_install_fixture.bash"

_seed_minimal_source() {
  local src="$1"
  mkdir -p "$src/templates/project/.claude/agents" "$src/templates/project/.claude" \
    "$src/templates/project/bin" "$src/templates/global"
  cp -a "$REPO_ROOT/install.sh" "$REPO_ROOT/VERSION" "$REPO_ROOT/installer" "$src/"
  cp "$REPO_ROOT/templates/project/.claude/agents/code-reviewer.md" "$src/templates/project/.claude/agents/"
  cp "$REPO_ROOT/templates/project/.claude/settings.json" "$src/templates/project/.claude/"
  cp "$REPO_ROOT/templates/project/bin/rig" \
     "$REPO_ROOT/templates/project/bin/rig-path.py" \
     "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" \
     "$REPO_ROOT/templates/project/bin/rig-session-index.py" \
     "$REPO_ROOT/templates/project/bin/rig-snapshot.py" \
     "$src/templates/project/bin/"
}

setup_file() {
  export HOME="$BATS_FILE_TMPDIR/home"
  mkdir -p "$HOME"
  local proj="$BATS_FILE_TMPDIR/project"
  local base="$BATS_FILE_TMPDIR/source-base"
  rig_fixture_init_project "$proj"
  _seed_minimal_source "$base"
  run env HOME="$HOME" bash "$base/install.sh" --project-only --target "$proj" \
    --strategy merge --tracking repo --project-agent claude --project-name Fixture </dev/null
  [ "$status" -eq 0 ]
  rig_fixture_snapshot "$proj" "$BATS_FILE_TMPDIR/seeded"

  # A real installer source whose incoming template changes one file.
  cp -a "$base" "$BATS_FILE_TMPDIR/source-update"
  printf '\nnew upstream guidance line\n' >> \
    "$BATS_FILE_TMPDIR/source-update/templates/project/.claude/agents/code-reviewer.md"

  # A real installer source whose template changes the same line a local
  # customization touches, producing a conflict the plan must refuse.
  cp -a "$base" "$BATS_FILE_TMPDIR/source-conflict"
  python3 - "$BATS_FILE_TMPDIR/source-conflict/templates/project/.claude/agents/code-reviewer.md" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
lines = path.read_text().splitlines()
for index, line in enumerate(lines):
    if "No blocking issues found" in line:
        lines[index] = "UPSTREAM change to the shared line"
        break
path.write_text("\n".join(lines) + "\n")
PY

  # A real installer wrapped only to log arguments and simulate a concurrent
  # edit made during the agent-plan pass. The wrapper delegates every call to
  # the real install.sh copy; it never synthesizes a plan.
  cp -a "$base" "$BATS_FILE_TMPDIR/source-seal"
  printf '\nnew upstream guidance line\n' >> \
    "$BATS_FILE_TMPDIR/source-seal/templates/project/.claude/agents/code-reviewer.md"
  mv "$BATS_FILE_TMPDIR/source-seal/install.sh" "$BATS_FILE_TMPDIR/source-seal/install-real.sh"
  cat > "$BATS_FILE_TMPDIR/source-seal/install.sh" <<'SH'
#!/usr/bin/env bash
REAL="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/install-real.sh"
if [[ -n "${RIG_TEST_LOG:-}" ]]; then
  printf '%s\n' "$*" >> "$RIG_TEST_LOG"
fi
if [[ -n "${RIG_TEST_MID_PLAN_TOUCH:-}" && " $* " == *" --strategy agent-plan "* ]]; then
  bash "$REAL" "$@"
  rc=$?
  printf '\nmid-plan concurrent edit\n' >> "$RIG_TEST_MID_PLAN_TOUCH"
  exit "$rc"
fi
exec bash "$REAL" "$@"
SH
  chmod +x "$BATS_FILE_TMPDIR/source-seal/install.sh"
}

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export PROJECT="$BATS_FILE_TMPDIR/project"
  rig_fixture_restore "$BATS_FILE_TMPDIR/seeded" "$PROJECT"
  export TARGET_FILE="$PROJECT/.claude/agents/code-reviewer.md"
}

_file_hash() {
  python3 - "$1" <<'PY'
import hashlib, pathlib, sys
print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())
PY
}

@test "integration: real install.sh applies an authorized update and verifies its bytes" {
  local src="$BATS_FILE_TMPDIR/source-update" plan="$BATS_TEST_TMPDIR/plan.json"
  run env RIG_INSTALLER_SRC="$src" bash -c 'cd "$1" && bin/rig plan --json' _ "$PROJECT"
  [ "$status" -eq 0 ]
  printf '%s' "$output" > "$plan"
  local expected
  expected="$(_file_hash "$src/templates/project/.claude/agents/code-reviewer.md")"
  RIG_PLAN_JSON="$output" EXPECTED="$expected" python3 - <<'PY'
import json, os
plan = json.loads(os.environ['RIG_PLAN_JSON'])
assert plan['status'] == 'success', plan
assert plan['actions'] == [{'path': '.claude/agents/code-reviewer.md', 'action': 'update',
                            'classification': 'unmodified-since-install',
                            'reason': 'template file updated to the incoming Rig version',
                            'expected_sha256': os.environ['EXPECTED']}], plan
PY

  run env RIG_INSTALLER_SRC="$src" bash -c 'cd "$1" && bin/rig apply --plan "$2" --json' _ "$PROJECT" "$plan"
  [ "$status" -eq 0 ]
  RIG_APPLY_JSON="$output" EXPECTED="$expected" TARGET_FILE="$TARGET_FILE" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is True and result['complete'] is True, result
assert result['applied'] == [{'path': '.claude/agents/code-reviewer.md', 'action': 'update'}], result
assert result['verified'][0]['sha256'] == os.environ['EXPECTED'], result
assert os.path.exists(os.environ['TARGET_FILE'])
PY
  # The real installer wrote the incoming bytes; no conflict markers exist.
  [ "$(_file_hash "$TARGET_FILE")" = "$expected" ]
  if grep -q '^<<<<<<<' "$TARGET_FILE"; then return 1; fi
}

@test "integration: a mid-plan content change trips the seal before the installer runs" {
  local src="$BATS_FILE_TMPDIR/source-seal" plan="$BATS_TEST_TMPDIR/seal-plan.json"
  local log="$BATS_TEST_TMPDIR/seal.log"
  run env RIG_INSTALLER_SRC="$src" bash -c 'cd "$1" && bin/rig plan --json' _ "$PROJECT"
  [ "$status" -eq 0 ]
  printf '%s' "$output" > "$plan"
  local before; before="$(_file_hash "$TARGET_FILE")"

  run env RIG_INSTALLER_SRC="$src" RIG_TEST_LOG="$log" RIG_TEST_MID_PLAN_TOUCH="$TARGET_FILE" \
    bash -c 'cd "$1" && bin/rig apply --plan "$2" --json' _ "$PROJECT" "$plan"
  [ "$status" -eq 3 ]
  RIG_APPLY_JSON="$output" BEFORE="$before" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is False and result['error'] == 'plan_stale', result
assert any(path.startswith('.claude/agents/code-reviewer.md (sha256:')
               for path in result['paths']), result
assert os.environ['BEFORE'] in result['paths'][0].split(' -> ')[0], result
PY
  # Only the pre-invocation re-plan reached the installer; agent-upgrade never ran.
  grep -Fq 'agent-plan' "$log"
  if grep -Fq 'agent-upgrade' "$log"; then return 1; fi
  # The concurrent edit is what is on disk; the installer did not overwrite it.
  grep -Fq 'mid-plan concurrent edit' "$TARGET_FILE"
}

@test "integration: a conflict the plan refused is never resolved by apply" {
  local src="$BATS_FILE_TMPDIR/source-conflict" plan="$BATS_TEST_TMPDIR/conflict-plan.json"
  python3 - "$TARGET_FILE" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
lines = path.read_text().splitlines()
for index, line in enumerate(lines):
    if "No blocking issues found" in line:
        lines[index] = "LOCAL change to the shared line"
        break
path.write_text("\n".join(lines) + "\n")
PY
  local local_hash before_hash
  local_hash="$(_file_hash "$TARGET_FILE")"

  run env RIG_INSTALLER_SRC="$src" bash -c 'cd "$1" && bin/rig plan --json > "$2"' _ "$PROJECT" "$plan"
  [ "$status" -eq 3 ]
  RIG_PLAN_JSON="$(cat "$plan")" python3 - <<'PY'
import json, os
plan = json.loads(os.environ['RIG_PLAN_JSON'])
assert plan['status'] == 'refused', plan
row = next(row for row in plan['rows'] if row['path'] == '.claude/agents/code-reviewer.md')
assert row['action'] == 'skip' and row['classification'] == 'customized', row
PY
  before_hash="$(_file_hash "$TARGET_FILE")"

  run env RIG_INSTALLER_SRC="$src" bash -c 'cd "$1" && bin/rig apply --plan "$2" --json' _ "$PROJECT" "$plan"
  [ "$status" -eq 3 ]
  RIG_APPLY_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is False and result['error'] == 'plan_refused', result
assert '.claude/agents/code-reviewer.md' in result['paths'], result
PY
  # Byte-identical before and after: nothing resolved the conflict, no markers.
  [ "$(_file_hash "$TARGET_FILE")" = "$local_hash" ]
  [ "$(_file_hash "$TARGET_FILE")" = "$before_hash" ]
  grep -Fq 'LOCAL change to the shared line' "$TARGET_FILE"
  if grep -q '^<<<<<<<' "$TARGET_FILE"; then return 1; fi
  if grep -Fq 'UPSTREAM change to the shared line' "$TARGET_FILE"; then return 1; fi
}

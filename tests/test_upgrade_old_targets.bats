#!/usr/bin/env bats
#
# tests/test_upgrade_old_targets.bats — /rig-self-upgrade snippets must keep
# working on supported targets that predate current helpers (issue #1179).
#
# Fixture shapes:
#   v1.27.1  — no bin/rig-path.py (added v1.30.0) and no base-remote (v1.35.0)
#   v1.30–34 — bin/rig-path.py present, bin/rig base-remote exits 64 (legacy)
#   current  — both helpers present
#
# The command is markdown, so each block is extracted and run verbatim with
# /bin/bash 3.2 against an isolated throwaway project, as an agent would.
#
# Run with: bats tests/test_upgrade_old_targets.bats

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
  mkdir -p "$PROJECT/bin"
  git -C "$PROJECT" init -q
  # A gh stub keeps the --version block offline regardless of the host.
  mkdir -p "$TEST_TMP/bin"
  printf '#!/bin/sh\nexit 1\n' > "$TEST_TMP/bin/gh"
  chmod +x "$TEST_TMP/bin/gh"
  PATH="$TEST_TMP/bin:$PATH"
  export PATH
  TEMPLATES="$REPO_ROOT/templates/project"
  INSTALLER_SRC="$REPO_ROOT"
}

teardown() {
  rm -rf "$TEST_TMP"
}

# Print the first ```bash block in $1 containing $2. Blockquote markers are
# stripped when the fence itself is quoted (the top RIG_DIR resolution block).
_extract_block() {
  python3 - "$1" "$2" <<'PY'
import re
import sys

path, marker = sys.argv[1:]
blocks, current, quoted = [], None, False
quote = re.compile(r"^(?:>[ ]?)+")
for line in open(path).read().splitlines():
    if current is None:
        unquoted = quote.sub("", line)
        if unquoted.strip().startswith("```bash"):
            current = []
            quoted = line.lstrip().startswith(">")
    else:
        candidate = quote.sub("", line) if quoted else line
        if candidate.strip().startswith("```"):
            blocks.append("\n".join(current))
            current = None
            quoted = False
        else:
            current.append(candidate)
for block in blocks:
    if marker in block:
        print(block)
        sys.exit(0)
sys.exit("marker not found: " + marker)
PY
}

_snippet_script() {
  local marker="$1" preamble="$2" out
  out="$TEST_TMP/snippet-$RANDOM.sh"
  { printf 'set -euo pipefail\n%s\n' "$preamble"; _extract_block "$RIG_UPGRADE" "$marker"; } > "$out"
  echo "$out"
}

# Legacy bin/rig: exists, but base-remote is an unknown command (exit 64), as
# on every supported target before v1.35.0.
_use_legacy_rig() {
  cat > "$PROJECT/bin/rig" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "base-remote" ]]; then
  printf 'unknown command: base-remote\n' >&2
  exit 64
fi
exit 64
SH
  chmod +x "$PROJECT/bin/rig"
}

# v1.27.1 shape: neither helper exists.
_fixture_v127() {
  rm -f "$PROJECT/bin/rig-path.py"
  _use_legacy_rig
}

# v1.30-v1.34 shape: rig-path.py exists, base-remote does not.
_fixture_v130() {
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$PROJECT/bin/rig-path.py"
  _use_legacy_rig
}

# Current shape: both helpers exist.
_fixture_current() {
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$PROJECT/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig" "$PROJECT/bin/rig"
  chmod +x "$PROJECT/bin/rig"
}

_write_config() {
  printf '%s\n' "$1" > "$PROJECT/CLAUDE.md"
}

_write_rigpath() {
  printf '%s\n' "$1" > "$PROJECT/.rigpath"
}

_run_top() {
  local script
  script=$(_snippet_script 'First line only, CR/LF stripped' "cd '$PROJECT'")
  printf 'printf "RIG_DIR=%%s\\n" "$RIG_DIR"\n' >> "$script"
  /bin/bash "$script"
}

_run_version() {
  local script
  script=$(_snippet_script 'GLOBAL_MANIFEST_LEGACY=false' "cd '$PROJECT'")
  printf 'printf "RIG_DIR=%%s\\n" "$RIG_DIR"\n' >> "$script"
  /bin/bash "$script"
}

_run_0e() {
  local script
  script=$(_snippet_script 'Check for stealth-style absolute paths' "REPO='$PROJECT'")
  printf 'printf "TRACKING=%%s\\n" "${TRACKING:-}"\n' >> "$script"
  /bin/bash "$script"
}

_run_1c() {
  local script
  script=$(_snippet_script 'TRACKING_ARGS=(--tracking "$TRACKING")' "REPO='$PROJECT'
INSTALLER_SRC='$INSTALLER_SRC'")
  printf 'printf "RIG_DIR=%%s\\nTRACKING=%%s\\nREMOTE=%%s\\nBASE=%%s\\nARGS=%%s\\n" "$RIG_DIR" "$TRACKING" "${REMOTE:-}" "${BASE_BRANCH:-}" "${TRACKING_ARGS[*]}"\n' >> "$script"
  /bin/bash "$script"
}

_assert_no_helper_errors() {
  [[ "$output" != *"command not found"* ]] || false
  [[ "$output" != *"unbound variable"* ]] || false
  [[ "$output" != *"No such file or directory"* ]] || false
  [[ "$output" != *"can't open file"* ]] || false
  [[ "$output" != *"Traceback"* ]] || false
}

# ── v1.27.1: no bin/rig-path.py, no base-remote ───────────────────────────────

@test "v1.27.1 top block: resolves .rigpath without bin/rig-path.py" {
  _fixture_v127
  mkdir -p "$TEST_TMP/shared-rig"
  _write_rigpath "$TEST_TMP/shared-rig"
  run _run_top
  [ "$status" -eq 0 ]
  [[ "$output" == *"RIG_DIR=$TEST_TMP/shared-rig"* ]] || false
  _assert_no_helper_errors
}

@test "v1.27.1 --version: resolves .rigpath without bin/rig-path.py" {
  _fixture_v127
  mkdir -p "$TEST_TMP/shared-rig"
  _write_rigpath "$TEST_TMP/shared-rig"
  run _run_version
  [ "$status" -eq 0 ]
  [[ "$output" == *"RIG_DIR=$TEST_TMP/shared-rig"* ]] || false
  _assert_no_helper_errors
}

@test "v1.27.1 0e: tracking detection resolves .rigpath without bin/rig-path.py" {
  _fixture_v127
  local rig_dir="$HOME/.rig/projects/demo"
  mkdir -p "$rig_dir"
  _write_config 'base-branch: main'
  _write_rigpath "$rig_dir"
  run _run_0e
  [ "$status" -eq 0 ]
  [[ "$output" == *"TRACKING=stealth"* ]] || false
  _assert_no_helper_errors
}

@test "v1.27.1 1c: relative .rigpath resolves against repo root and legacy base-remote falls back" {
  _fixture_v127
  local project_real
  project_real="$(cd "$PROJECT" && pwd -P)"
  mkdir -p "$PROJECT/shared-rig"
  _write_rigpath 'shared-rig'
  _write_config 'base-branch: main'
  run _run_1c
  [ "$status" -eq 0 ]
  [[ "$output" == *"RIG_DIR=$project_real/shared-rig"* ]] || false
  [[ "$output" == *"TRACKING=external"* ]] || false
  [[ "$output" == *"REMOTE=origin"* ]] || false
  [[ "$output" == *"BASE=main"* ]] || false
  [[ "$output" == *"ARGS=--tracking external --rig-dir $project_real/shared-rig"* ]] || false
  _assert_no_helper_errors
}

@test "v1.27.1 1c: .rigpath with interior spaces is preserved verbatim" {
  _fixture_v127
  local rig_dir="$HOME/.rig/projects/live st"
  mkdir -p "$rig_dir"
  printf '%s\r\n' "$rig_dir" > "$PROJECT/.rigpath"
  _write_config 'base-branch: main'
  run _run_1c
  [ "$status" -eq 0 ]
  [[ "$output" == *"RIG_DIR=$rig_dir"* ]] || false
  [[ "$output" == *"TRACKING=stealth"* ]] || false
  [[ "$output" == *"ARGS=--tracking stealth --rig-dir $rig_dir"* ]] || false
  _assert_no_helper_errors
}

# ── v1.30-v1.34: rig-path.py present, base-remote exits 64 ────────────────────

@test "v1.30-v1.34 1c: legacy base-remote exit 64 falls back to git-remote in CLAUDE.md" {
  _fixture_v130
  _write_config 'base-branch: main
git-remote: upstream'
  run _run_1c
  [ "$status" -eq 0 ]
  [[ "$output" == *"RIG_DIR=$PROJECT/.rig"* ]] || false
  [[ "$output" == *"TRACKING=repo"* ]] || false
  [[ "$output" == *"REMOTE=upstream"* ]] || false
  [[ "$output" == *"BASE=main"* ]] || false
  _assert_no_helper_errors
}

@test "v1.30-v1.34 1c: absent CLAUDE.md defaults the base remote to origin" {
  _fixture_v130
  rm -f "$PROJECT/CLAUDE.md"
  run _run_1c
  [ "$status" -eq 0 ]
  [[ "$output" == *"REMOTE=origin"* ]] || false
  [[ "$output" == *"BASE=main"* ]] || false
  _assert_no_helper_errors
}

@test "v1.30-v1.34 1c: git-remote uses the same single-value grammar" {
  _fixture_v130
  local config value
  for value in 'upstream' '"upstream"' "'upstream'" 'upstream # trailing comment' '"upstream" # trailing comment'; do
    config="base-branch: main
git-remote: $value"
    _write_config "$config"
    run _run_1c
    [ "$status" -eq 0 ]
    [[ "$output" == *"REMOTE=upstream"* ]] || { echo "config: $config"; return 1; }
    [[ "$output" == *"BASE=main"* ]] || false
  done
}

@test "v1.30-v1.34 1c: empty git-remote value defaults to origin" {
  _fixture_v130
  _write_config 'base-branch: main
git-remote:'
  run _run_1c
  [ "$status" -eq 0 ]
  [[ "$output" == *"REMOTE=origin"* ]] || false
  _assert_no_helper_errors
}

@test "v1.30-v1.34 1c: duplicate git-remote lines fail closed" {
  _fixture_v130
  _write_config 'base-branch: main
git-remote: upstream
git-remote: backup'
  run _run_1c
  [ "$status" -ne 0 ]
  [[ "$output" == *"sets git-remote: more than once"* ]] || false
  [[ "$output" != *"REMOTE="* ]] || false
}

@test "v1.30-v1.34 1c: malformed git-remote values fail closed" {
  _fixture_v130
  local value
  for value in '../elsewhere' 'bad name' '-leading' '/absolute' 'a..b' 'bad$name'; do
    _write_config "base-branch: main
git-remote: $value"
    run _run_1c
    [ "$status" -ne 0 ] || { echo "accepted invalid git-remote: $value"; return 1; }
    [[ "$output" == *"invalid git-remote value"* ]] || { echo "config: $value"; echo "$output"; return 1; }
    [[ "$output" != *"REMOTE="* ]] || false
  done
}

# ── Symlink and path-safety refusals on the fallback ──────────────────────────

@test "v1.27.1 fallback: a symlinked bin/rig-path.py is never executed" {
  _fixture_v127
  mkdir -p "$TEST_TMP/shared-rig"
  _write_rigpath "$TEST_TMP/shared-rig"
  cat > "$TEST_TMP/evil-helper.py" <<'PY'
print("/attacker-controlled-rig")
PY
  ln -s "$TEST_TMP/evil-helper.py" "$PROJECT/bin/rig-path.py"
  run _run_top
  [ "$status" -eq 0 ]
  [[ "$output" == *"RIG_DIR=$TEST_TMP/shared-rig"* ]] || false
  [[ "$output" != *"/attacker-controlled-rig"* ]] || false
  _assert_no_helper_errors
}

@test "v1.27.1 fallback: a symlinked .rigpath is refused" {
  _fixture_v127
  mkdir -p "$TEST_TMP/shared-rig"
  printf '%s\n' "$TEST_TMP/shared-rig" > "$TEST_TMP/pointer-source"
  ln -s "$TEST_TMP/pointer-source" "$PROJECT/.rigpath"
  run _run_top
  [ "$status" -ne 0 ]
  [[ "$output" == *".rigpath must be a regular file"* ]] || false
  [[ "$output" != *"RIG_DIR="* ]] || false

  run _run_1c
  [ "$status" -ne 0 ]
  [[ "$output" == *".rigpath must be a regular file"* ]] || false
  [[ "$output" != *"RIG_DIR="* ]] || false
}

@test "v1.27.1 fallback: a non-regular .rigpath is refused" {
  _fixture_v127
  mkdir -p "$PROJECT/.rigpath"
  run _run_top
  [ "$status" -ne 0 ]
  [[ "$output" == *".rigpath must be a regular file"* ]] || false
  [[ "$output" != *"RIG_DIR="* ]] || false
}

@test "v1.27.1 fallback: control characters in .rigpath are refused" {
  _fixture_v127
  printf '%s\t%s\n' "$TEST_TMP/shared" "rig" > "$PROJECT/.rigpath"
  run _run_top
  [ "$status" -ne 0 ]
  [[ "$output" == *"control character"* ]] || false
  [[ "$output" != *"RIG_DIR="* ]] || false

  printf '%s\177%s\n' "$TEST_TMP/shared" "rig" > "$PROJECT/.rigpath"
  run _run_top
  [ "$status" -ne 0 ]
  [[ "$output" == *"control character"* ]] || false
  [[ "$output" != *"RIG_DIR="* ]] || false
}

@test "v1.27.1 fallback: traversal components in .rigpath are refused" {
  _fixture_v127
  local value
  for value in '../outside' 'a/../b' "$TEST_TMP/a/../b"; do
    _write_rigpath "$value"
    run _run_top
    [ "$status" -ne 0 ] || { echo "accepted traversal: $value"; return 1; }
    [[ "$output" == *"traversal component"* ]] || { echo "value: $value"; echo "$output"; return 1; }
    [[ "$output" != *"RIG_DIR="* ]] || false
  done
}

@test "v1.27.1 fallback: empty or multi-line .rigpath is refused" {
  _fixture_v127
  : > "$PROJECT/.rigpath"
  run _run_top
  [ "$status" -ne 0 ]
  [[ "$output" == *"one nonempty path"* ]] || false

  printf '%s\n%s\n' "$TEST_TMP/one" "$TEST_TMP/two" > "$PROJECT/.rigpath"
  run _run_top
  [ "$status" -ne 0 ]
  [[ "$output" == *"one nonempty path"* ]] || false
  [[ "$output" != *"RIG_DIR="* ]] || false
}

# ── Current targets: installed helpers still win and stay fail-closed ─────────

@test "current target: 1c uses installed rig-path.py and bin/rig base-remote" {
  _fixture_current
  mkdir -p "$TEST_TMP/shared-rig"
  _write_rigpath "$TEST_TMP/shared-rig"
  _write_config 'base-branch: release/v2
git-remote: custom'
  run _run_1c
  [ "$status" -eq 0 ]
  [[ "$output" == *"RIG_DIR=$TEST_TMP/shared-rig"* ]] || false
  [[ "$output" == *"TRACKING=external"* ]] || false
  [[ "$output" == *"REMOTE=custom"* ]] || false
  [[ "$output" == *"BASE=release/v2"* ]] || false
  [[ "$output" == *"ARGS=--tracking external --rig-dir $TEST_TMP/shared-rig"* ]] || false
  _assert_no_helper_errors
}

@test "current target: malformed git-remote remains fatal through bin/rig" {
  _fixture_current
  _write_config 'base-branch: main
git-remote: upstream
git-remote: backup'
  run _run_1c
  [ "$status" -ne 0 ]
  [[ "$output" == *"sets git-remote: more than once"* ]] || false
  [[ "$output" != *"REMOTE="* ]] || false
}

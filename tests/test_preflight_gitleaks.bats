#!/usr/bin/env bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"
HOOK_TEMPLATE="$REPO_ROOT/templates/project/.husky/pre-commit"

setup() {
  TEST_ROOT="$(mktemp -d)"
  TEST_PROJECT="$TEST_ROOT/project"
  TEST_HOME="$TEST_ROOT/home"
  STUB_BIN="$TEST_ROOT/bin"
  FALLBACK_DIR="$TEST_ROOT/fallback"
  mkdir -p "$TEST_PROJECT" "$TEST_HOME" "$STUB_BIN" "$FALLBACK_DIR"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"

  # Preflight treats the selected agent CLI as required; stub it so these tests
  # exercise gitleaks resolution without depending on the host's installs.
  printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/claude"
  chmod +x "$STUB_BIN/claude"
  # The github tracker is preflight's default, so a missing gh would fail these
  # gitleaks cases for an unrelated reason (#907).
  printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/gh"
  printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/jq"
  chmod +x "$STUB_BIN/gh" "$STUB_BIN/jq"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

# Run preflight with a PATH that cannot see gitleaks unless it is stubbed into
# STUB_BIN, and with only the given directory as a hook fallback location.
preflight_json() {
  env HOME="$TEST_HOME" PATH="$STUB_BIN:/usr/bin:/bin" \
    RIG_GITLEAKS_FALLBACK_DIRS="$1" \
    bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --strategy merge --preflight --json
}

stub_gitleaks() {
  printf '#!/bin/sh\nexit 0\n' > "$1/gitleaks"
  chmod +x "$1/gitleaks"
}

@test "preflight finds a gitleaks that exists only at a hook fallback path" {
  stub_gitleaks "$FALLBACK_DIR"
  run preflight_json "$FALLBACK_DIR"
  [ "$status" -eq 0 ]

  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
dep = next(x for x in d["dependencies"] if x["id"] == "gitleaks")
assert dep["status"] == "ok", dep
assert dep["detail"] == sys.argv[1], dep
assert "secret-scanning" not in d["degraded_features"], d["degraded_features"]
' "$FALLBACK_DIR/gitleaks"
}

@test "preflight prefers gitleaks on PATH and reports the resolved path in detail" {
  stub_gitleaks "$STUB_BIN"
  stub_gitleaks "$FALLBACK_DIR"
  run preflight_json "$FALLBACK_DIR"
  [ "$status" -eq 0 ]

  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
dep = next(x for x in d["dependencies"] if x["id"] == "gitleaks")
assert dep["status"] == "ok", dep
assert dep["detail"] == sys.argv[1], dep
assert "secret-scanning" not in d["degraded_features"], d["degraded_features"]
' "$STUB_BIN/gitleaks"
}

@test "preflight and the commit hook agree gitleaks is missing when it exists nowhere" {
  run preflight_json "$TEST_ROOT/nowhere"
  [ "$status" -eq 0 ]

  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
dep = next(x for x in d["dependencies"] if x["id"] == "gitleaks")
assert dep["status"] == "missing", dep
assert "not found" in dep["detail"], dep
assert "secret-scanning" in d["degraded_features"], d["degraded_features"]
' || return 1

  # The hook resolves through the same helper preflight calls.
  run env PATH="/usr/bin:/bin" RIG_GITLEAKS_FALLBACK_DIRS="$TEST_ROOT/nowhere" \
    RIG_GITLEAKS_RESOLVE_ONLY=1 sh "$HOOK_TEMPLATE"
  [ "$status" -eq 0 ]
  [ -z "$output" ] || return 1

  # A full hook run warns and continues rather than failing the commit.
  printf 'safe\n' > "$TEST_PROJECT/safe.txt"
  git -C "$TEST_PROJECT" add safe.txt
  run env PATH="/usr/bin:/bin" RIG_GITLEAKS_FALLBACK_DIRS="$TEST_ROOT/nowhere" \
    sh -c 'cd "$1" && sh "$2"' _ "$TEST_PROJECT" "$HOOK_TEMPLATE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"gitleaks not installed"* ]] || return 1
}

@test "hook resolve-only mode honors RIG_GITLEAKS_PATH_ONLY" {
  stub_gitleaks "$FALLBACK_DIR"
  run env PATH="/usr/bin:/bin" RIG_GITLEAKS_FALLBACK_DIRS="$FALLBACK_DIR" \
    RIG_GITLEAKS_PATH_ONLY=1 RIG_GITLEAKS_RESOLVE_ONLY=1 sh "$HOOK_TEMPLATE"
  [ "$status" -eq 0 ]
  [ -z "$output" ] || return 1

  run env PATH="/usr/bin:/bin" RIG_GITLEAKS_FALLBACK_DIRS="$FALLBACK_DIR" \
    RIG_GITLEAKS_RESOLVE_ONLY=1 sh "$HOOK_TEMPLATE"
  [ "$status" -eq 0 ]
  [ "$output" = "$FALLBACK_DIR/gitleaks" ] || return 1
}

@test "installer summary finds a fallback-only gitleaks (#915)" {
  stub_gitleaks "$FALLBACK_DIR"
  # Positive direction: PATH-only is off, so the shared resolver finds the
  # custom fallback directory. The old hard-coded check only knew the two
  # Homebrew paths, so this fails on a CI runner without them.
  run env HOME="$TEST_HOME" PATH="$STUB_BIN:/usr/bin:/bin" \
    RIG_GITLEAKS_FALLBACK_DIRS="$FALLBACK_DIR" \
    bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --strategy merge </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"gitleaks is installed — secret scanning is active"* ]] || return 1
  [[ "$output" == *"Degraded features: none"* ]] || return 1
}

@test "installer summary uses the shared resolver and honors RIG_GITLEAKS_PATH_ONLY (#915)" {
  stub_gitleaks "$FALLBACK_DIR"
  # The final summary must reflect what a commit would use. With PATH-only,
  # the fallback copy is invisible to the hook, so the summary must report the
  # degradation instead of a hard-coded directory check saying "none".
  run env HOME="$TEST_HOME" PATH="$STUB_BIN:/usr/bin:/bin" \
    RIG_GITLEAKS_FALLBACK_DIRS="$FALLBACK_DIR" RIG_GITLEAKS_PATH_ONLY=1 \
    bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --strategy merge </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Degraded features: secret-scanning (gitleaks missing)"* ]] || return 1
  [[ "$output" != *"Degraded features: none"* ]] || return 1
}

@test "_RIG_TEST_MISSING_COMMANDS still forces preflight to report gitleaks missing" {
  stub_gitleaks "$STUB_BIN"
  run env HOME="$TEST_HOME" PATH="$STUB_BIN:/usr/bin:/bin" \
    RIG_GITLEAKS_FALLBACK_DIRS="$FALLBACK_DIR" _RIG_TEST_MISSING_COMMANDS=gitleaks \
    bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --strategy merge --preflight --json
  [ "$status" -eq 0 ]

  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
dep = next(x for x in d["dependencies"] if x["id"] == "gitleaks")
assert dep["status"] == "missing", dep
assert "secret-scanning" in d["degraded_features"], d["degraded_features"]
'
}

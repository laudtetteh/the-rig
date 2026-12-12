#!/usr/bin/env bats
#
# tests/test_install_baseline.bats — issue #1075, slice S1
#
# The installer must capture the pre-install project state on a first install
# and must never rewrite it on a later upgrade. This runs the real installer in
# a throwaway repo: the unit tests in tests/test_uninstall_plan.py prove the
# record's shape and atomicity, while this file proves the two install.sh hook
# points are actually wired.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
  BASELINE="$TEST_PROJECT/.rig/memory/install-baseline.json"
}

teardown() { rm -rf "$TEST_ROOT"; }

install_project() {
  local strategy="$1" agent="${2:-claude}"
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --project-only --project-agent "$agent" --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --base-branch main \
    --strategy "$strategy" </dev/null
}

@test "first project install captures the baseline and upgrade preserves it" {
  install_project merge
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }

  [ -f "$BASELINE" ] || { echo "baseline missing: $BASELINE" >&2; return 1; }
  [ ! -e "${BASELINE}.staging" ] || { echo "staging left behind" >&2; return 1; }

  python3 - "$BASELINE" <<'PY'
import json, sys
document = json.load(open(sys.argv[1]))
assert document["schema_version"] == 1, document
assert document["kind"] == "install-baseline", document
assert document["complete"] is True, document
assert document["layer"] == "project", document
assert document["selection"]["tracking"] == "repo", document
assert document["paths"]["bin/rig"]["before"] == {"state": "absent"}, document
assert document["paths"]["bin/rig"]["after"]["state"] == "file", document
assert document["merged_configs"][".claude/settings.json"]["after"]["state"] == "file", document
lines = {(row["file"], row["line"]) for row in document["ignore_lines"]}
assert (".gitignore", "/.rig/memory/install-baseline.json") in lines or \
       (".git/info/exclude", "/.rig/memory/install-baseline.json") in lines, lines
PY

  baseline_before="$(shasum -a 256 "$BASELINE" | awk '{print $1}')"

  install_project upgrade
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(shasum -a 256 "$BASELINE" | awk '{print $1}')" = "$baseline_before" ] || {
    echo "upgrade rewrote the baseline" >&2
    return 1
  }
  [ ! -e "${BASELINE}.staging" ] || { echo "upgrade started a new staging record" >&2; return 1; }
}

@test "a no-agent project run does not leave a staged baseline" {
  install_project merge none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }

  [ ! -e "$BASELINE" ] || { echo "unexpected baseline for a no-agent layer" >&2; return 1; }
  [ ! -e "${BASELINE}.staging" ] || { echo "inert staging record left behind" >&2; return 1; }
}

@test "an upgrade that creates the layer warns that it has no baseline" {
  install_project upgrade
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ "$output" == *"Project layer has no pre-install baseline; it cannot be cleanly uninstalled."* ]] || {
    echo "$output" >&2
    return 1
  }
  [ ! -e "$BASELINE" ] || { echo "upgrade must not fabricate a baseline" >&2; return 1; }
  [ ! -e "${BASELINE}.staging" ] || { echo "upgrade must not start a staging record" >&2; return 1; }
}

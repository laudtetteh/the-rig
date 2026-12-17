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
  export TMPDIR="$TEST_ROOT/tmp"
  mkdir -p "$TMPDIR"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
  BASELINE="$TEST_PROJECT/.rig/memory/install-baseline.json"
}

teardown() { rm -rf "$TEST_ROOT"; }

install_project() {
  local strategy="$1" agent="${2:-claude}"
  run env HOME="$TEST_HOME" PYTHONDONTWRITEBYTECODE=1 bash "$INSTALLER" \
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

@test "external install records .rigpath provenance and .rig/VIBE.md baseline evidence" {
  external="$TEST_ROOT/external-rig"
  run env HOME="$TEST_HOME" PYTHONDONTWRITEBYTECODE=1 bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --project-name Test --tracking external --rig-dir "$external" \
    --base-branch main --strategy merge </dev/null
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  baseline="$external/memory/install-baseline.json"
  manifest="$external/memory/.rig-manifest.json"
  [ -f "$baseline" ] && [ -f "$manifest" ]
  run python3 - "$baseline" "$manifest" "$TEST_PROJECT" "$external" <<'PY'
import hashlib, json, os, sys
baseline_path, manifest_path, project, external = sys.argv[1:5]
baseline = json.load(open(baseline_path))
pointer_entry = baseline["paths"][".rigpath"]
assert pointer_entry["before"] == {"state": "absent"}, pointer_entry
assert pointer_entry["after"]["state"] == "file", pointer_entry
vibe_entry = baseline["rig_paths"]["VIBE.md"]
assert vibe_entry["before"] == {"state": "absent"}, vibe_entry
assert vibe_entry["after"]["state"] == "file", vibe_entry
pointer = open(os.path.join(project, ".rigpath"), "rb").read()
assert hashlib.sha256(pointer).hexdigest() == pointer_entry["after"]["sha256"]
vibe = open(os.path.join(external, "VIBE.md"), "rb").read()
assert hashlib.sha256(vibe).hexdigest() == vibe_entry["after"]["sha256"]
manifest = json.load(open(manifest_path))
recorded_pointer = manifest["entries"][".rigpath"]
assert recorded_pointer["owner"] == "rig", recorded_pointer
assert recorded_pointer["sha256"] == hashlib.sha256(pointer).hexdigest(), recorded_pointer
recorded_vibe = manifest["entries"][".rig/VIBE.md"]
assert recorded_vibe["owner"] == "rig", recorded_vibe
assert recorded_vibe["sha256"] == hashlib.sha256(vibe).hexdigest(), recorded_vibe
PY
  [ "$status" -eq 0 ] || return 1

  run python3 "$REPO_ROOT/installer/uninstall-plan.py" \
    --root "$TEST_PROJECT" --rig-dir "$external" \
    --baseline "$baseline" --manifest "$manifest" --json
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  plan_json="$output"
  run python3 - "$plan_json" <<'PY'
import json, sys
plan = json.loads(sys.argv[1])
rows = {row["path"]: row for row in plan["rows"]}
for path in (".rigpath", ".rig/VIBE.md"):
    row = rows.get(path)
    assert row is not None, path
    assert (row["action"], row["reason"]) == ("delete", "rig-owned-unchanged"), row
    assert row["before"] == {"state": "absent"}, row
assert plan["status"] == "ok", plan["status"]
PY
  [ "$status" -eq 0 ] || return 1
}

@test "a merge-mode no-agent run installs nothing and starts no baseline" {
  install_project merge none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }

  if [ -e "$TEST_PROJECT/.claude/hooks/session-start.sh" ] || [ -x "$TEST_PROJECT/bin/rig" ]; then
    # If this run ever starts installing project files, merge mode raises no
    # upgrade warning, so it MUST carry a final baseline. (Today it installs
    # nothing, which is why the else branch is the live one.)
    [ -f "$BASELINE" ] || { echo "installed files without a baseline" >&2; return 1; }
  else
    [[ "$output" == *"no destination files were written"* ]] || { echo "$output" >&2; return 1; }
    [ -z "$(find "$TEST_PROJECT" -name 'install-baseline*' -print -quit)" ] || {
      echo "no-agent run left a baseline artifact" >&2
      return 1
    }
  fi
  [ ! -e "${BASELINE}.staging" ] || { echo "inert staging record left behind" >&2; return 1; }
}

@test "a refused capture leaves no blob bytes or baseline path" {
  mkdir -p "$TEST_PROJECT/.claude"
  printf '{"token": "sk-secret-should-not-leak"}\n' > "$TEST_PROJECT/.mcp.json"
  printf '{"env": {"TOKEN": "sk-secret-should-not-leak"}}\n' \
    > "$TEST_PROJECT/.claude/settings.json"
  mkdir -p "$TEST_ROOT/outside"
  ln -s "$TEST_ROOT/outside" "$TEST_PROJECT/bin"

  install_project merge
  [ "$status" -ne 0 ] || { echo "expected the install to fail on the symlinked bin" >&2; return 1; }
  [[ "$output" == *"Could not capture the pre-install project baseline"* ]] || {
    echo "$output" >&2
    return 1
  }

  [ -z "$(find "$TEST_PROJECT" -name 'install-baseline*' -print -quit)" ] || {
    echo "a refused begin left a baseline path behind" >&2
    return 1
  }
  if grep -rq "sk-secret-should-not-leak" "$TEST_PROJECT/.rig" 2>/dev/null; then
    echo "a token blob survived a refused begin" >&2
    return 1
  fi
  [ -z "$(find "$TMPDIR" -name 'rig-install-baseline-blobs-*' -print -quit)" ] || {
    echo "staged blob directory survived the refusal" >&2
    return 1
  }

  run git -C "$TEST_PROJECT" status --short --untracked-files=all
  [[ "$output" != *"install-baseline"* ]] || {
    echo "git status reports a baseline path" >&2
    return 1
  }
}

@test "an upgrade that creates the layer warns that it has no baseline" {
  run env HOME="$TEST_HOME" PYTHONDONTWRITEBYTECODE=1 bash "$INSTALLER" \
    --global-only --global-agent claude --strategy upgrade </dev/null
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ "$output" == *"Global Claude layer has no pre-install baseline; it cannot be cleanly uninstalled."* ]] || {
    echo "$output" >&2
    return 1
  }
  [ ! -e "$TEST_HOME/.rig/install-baselines/global-claude.json" ] || {
    echo "upgrade must not fabricate a baseline" >&2
    return 1
  }
  [ ! -e "$TEST_HOME/.rig/install-baselines/global-claude.json.staging" ] || {
    echo "upgrade must not start a staging record" >&2
    return 1
  }
}

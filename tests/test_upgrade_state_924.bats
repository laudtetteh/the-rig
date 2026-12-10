#!/usr/bin/env bats
#
# tests/test_upgrade_state_924.bats -- issue #924, slice A1.
#
# Pins the per-layer state record written at the end of a successful installer
# run: one file per layer, schema v1, canonical JSON, mode 0600, idempotent,
# and fail-closed on an unsupported or malformed existing record. agent-plan
# and --preflight must write nothing. Run with:
#
#   bats tests/test_upgrade_state_924.bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
}

teardown() { rm -rf "$TEST_ROOT"; }

install_project() {
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --strategy merge --tracking repo < /dev/null
}

@test "project-only install writes one canonical project record and a second run keeps it stable" {
  install_project
  [ "$status" -eq 0 ]

  local state="$TEST_PROJECT/.rig/.rig-state.json"
  [ -f "$state" ]
  [ ! -e "$TEST_HOME/.claude/.rig-state.json" ]
  [ ! -e "$TEST_HOME/.agents/.rig-state.json" ]

  RIG_STATE="$state" RIG_VERSION="$(cat "$REPO_ROOT/VERSION")" \
    RIG_PROJECT="$TEST_PROJECT" python3 - <<'PY'
import json, os, re, stat

path = os.environ["RIG_STATE"]
raw = open(path, "rb").read()
doc = json.loads(raw)

assert doc["schema_version"] == 1, doc
assert doc["installer_version"] == os.environ["RIG_VERSION"], doc
assert doc["layer"] == "project", doc
assert doc["tracking"] == "repo", doc
assert doc["providers"] == ["claude"], doc
assert doc["migrations"] == [], doc
assert re.match(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$", doc["last_successful_run"]), doc
assert doc["placeholders"]["PROJECT_NAME"] == "project", doc
assert doc["placeholders"]["RIG_DIR"] == os.path.join(os.environ["RIG_PROJECT"], ".rig"), doc
assert doc["placeholders"]["BASE_BRANCH"], doc
assert doc["placeholders"]["UPSTREAM_REPO"], doc
assert stat.S_IMODE(os.stat(path).st_mode) == 0o600, oct(os.stat(path).st_mode)

# Canonical bytes: sorted keys, compact separators, one trailing newline.
canonical = (json.dumps(doc, sort_keys=True, separators=(",", ":")) + "\n").encode()
assert raw == canonical, (raw, canonical)
PY

  local first="$TEST_ROOT/first-state.json"
  cp "$state" "$first"

  install_project
  [ "$status" -eq 0 ]

  RIG_STATE="$state" RIG_FIRST="$first" python3 - <<'PY'
import json, os

current = json.load(open(os.environ["RIG_STATE"]))
first = json.load(open(os.environ["RIG_FIRST"]))
current.pop("last_successful_run")
first.pop("last_successful_run")
assert current == first, (current, first)
PY

  # No partial temp file survives an atomic replace.
  run find "$TEST_PROJECT/.rig" -maxdepth 1 -name '.rig-state.json.*'
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  # A repo-tracked run must not dirty the tree with the state record.
  run git -C "$TEST_PROJECT" status --porcelain -- .rig/.rig-state.json
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "global selection writes one record per selected provider root and no project record" {
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --global-only --global-agent both --strategy merge < /dev/null
  [ "$status" -eq 0 ]

  local claude="$TEST_HOME/.claude/.rig-state.json"
  local codex="$TEST_HOME/.agents/.rig-state.json"
  [ -f "$claude" ]
  [ -f "$codex" ]
  [ ! -e "$TEST_PROJECT/.rig-state.json" ]
  [ ! -e "$TEST_PROJECT/.rig/.rig-state.json" ]

  RIG_CLAUDE="$claude" RIG_CODEX="$codex" python3 - <<'PY'
import json, os

for path, provider in (
        (os.environ["RIG_CLAUDE"], "claude"),
        (os.environ["RIG_CODEX"], "codex")):
    doc = json.load(open(path))
    assert doc["schema_version"] == 1, doc
    assert doc["layer"] == "global", doc
    assert doc["tracking"] is None, doc
    assert doc["providers"] == [provider], doc
    assert doc["migrations"] == [], doc
PY
}

@test "agent-plan and preflight write no state record" {
  # --preflight is read-only and exits before any layer work.
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --strategy merge --tracking repo --preflight --json < /dev/null
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.rig/.rig-state.json" ]
  [ ! -e "$TEST_HOME/.claude/.rig-state.json" ]
  [ ! -e "$TEST_HOME/.agents/.rig-state.json" ]

  install_project
  [ "$status" -eq 0 ]
  rm -f "$TEST_PROJECT/.rig/.rig-state.json"

  # agent-plan classifies without writing, on a tree that is converged.
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --strategy agent-plan --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.rig/.rig-state.json" ]
  [ ! -e "$TEST_HOME/.claude/.rig-state.json" ]
}

@test "unsupported or malformed state fails closed without touching the file" {
  install_project
  [ "$status" -eq 0 ]

  local state="$TEST_PROJECT/.rig/.rig-state.json"
  local before="$TEST_ROOT/before.json"

  printf '{"schema_version":2}\n' > "$state"
  cp "$state" "$before"
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --strategy merge --tracking repo < /dev/null
  [ "$status" -ne 0 ]
  cmp -s "$state" "$before"
  [[ "$output" == *"unsupported-schema"* ]] || return 1

  printf 'not valid json\n' > "$state"
  cp "$state" "$before"
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --strategy merge --tracking repo < /dev/null
  [ "$status" -ne 0 ]
  cmp -s "$state" "$before"
  [[ "$output" == *"malformed-state"* ]] || return 1
}

@test "an identical write is a true no-op and preserves applied migrations" {
  local state="$TEST_ROOT/direct/.rig-state.json"
  local args=(
    write --path "$state" --layer project --providers claude
    --tracking repo --installer-version 1.36.0
    --placeholder BASE_BRANCH=main
    --completed-at 2026-12-10T00:00:00Z
  )

  run python3 "$REPO_ROOT/installer/rig-state.py" "${args[@]}"
  [ "$status" -eq 0 ]
  local inode
  inode="$(python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_ino)' "$state")"

  run python3 "$REPO_ROOT/installer/rig-state.py" "${args[@]}"
  [ "$status" -eq 0 ]
  [ "$(python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_ino)' "$state")" = "$inode" ]

  # A later writer's applied-migrations list is carried forward, not reset.
  python3 - "$state" <<'PY'
import json, sys
path = sys.argv[1]
doc = json.load(open(path))
doc["migrations"] = ["1.35.0-to-1.36.0"]
open(path, "w").write(json.dumps(doc, sort_keys=True, separators=(",", ":")) + "\n")
PY
  run python3 "$REPO_ROOT/installer/rig-state.py" "${args[@]}"
  [ "$status" -eq 0 ]
  python3 - "$state" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["migrations"] == ["1.35.0-to-1.36.0"], doc
PY
}

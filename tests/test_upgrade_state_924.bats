#!/usr/bin/env bats
#
# tests/test_upgrade_state_924.bats -- issue #924, slice A1.
#
# Pins the per-layer state record written at the end of a successful installer
# run: one file per layer, schema v1, canonical JSON, mode 0600, idempotent,
# and fail-closed on an unsupported or malformed existing record. agent-plan,
# --preflight, and a refused agent-upgrade must write nothing. Run with:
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
  # Never let the suite touch a developer's real global roots: a Codex user
  # commonly exports CODEX_HOME, and a dotfile-managed ~/.claude sets
  # CLAUDE_CONFIG_DIR. These overrides win over any hostile outer value
  # (tests/test_828_global_default.bats uses the same pair).
  export CLAUDE_CONFIG_DIR="$TEST_HOME/.claude"
  export CODEX_HOME="$TEST_HOME/.codex"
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
  [ ! -e "$TEST_HOME/.codex/.rig-state.json" ]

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
  local first_hash
  first_hash="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$state")"
  cp "$state" "$first"

  install_project
  [ "$status" -eq 0 ]

  # A no-op run must leave the record byte-identical: last_successful_run is
  # the last run that changed the record, not a per-run heartbeat.
  [ "$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$state")" = "$first_hash" ]

  RIG_STATE="$state" RIG_FIRST="$first" python3 - <<'PY'
import json, os

current = json.load(open(os.environ["RIG_STATE"]))
first = json.load(open(os.environ["RIG_FIRST"]))
assert current == first, (current, first)
PY

  # No partial temp file survives an atomic replace.
  run find "$TEST_PROJECT/.rig" -maxdepth 1 -name '.rig-state.json.*'
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  # A repo-tracked run must not dirty the tree with the state record or a
  # crashed writer's temp file.
  run git -C "$TEST_PROJECT" status --porcelain -- .rig/.rig-state.json .rig/.rig-state.json.deadbeef
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  printf 'crashed writer temp\n' > "$TEST_PROJECT/.rig/.rig-state.json.deadbeef"
  run git -C "$TEST_PROJECT" status --porcelain -- .rig/.rig-state.json.deadbeef
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "global selection writes one record per selected provider root and no project record" {
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --global-only --global-agent both --strategy merge < /dev/null
  [ "$status" -eq 0 ]

  local claude="$TEST_HOME/.claude/.rig-state.json"
  local codex="$TEST_HOME/.codex/.rig-state.json"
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
    # Global templates render neither token.
    assert "BASE_BRANCH" not in doc["placeholders"], doc
    assert "UPSTREAM_REPO" not in doc["placeholders"], doc
PY
}

# These pass on the pre-change tree by construction (nothing was ever
# written); they guard the write gate against a regression, they do not seed
# new behaviour.
@test "agent-plan, preflight, and a refused agent-upgrade write no state record (guard)" {
  # --preflight is read-only and exits before any layer work.
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --strategy merge --tracking repo --preflight --json < /dev/null
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.rig/.rig-state.json" ]
  [ ! -e "$TEST_HOME/.claude/.rig-state.json" ]
  [ ! -e "$TEST_HOME/.codex/.rig-state.json" ]

  install_project
  [ "$status" -eq 0 ]
  rm -f "$TEST_PROJECT/.rig/.rig-state.json"

  # agent-plan classifies without writing, on a tree that is converged.
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --strategy agent-plan --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.rig/.rig-state.json" ]

  # A refused agent-upgrade (exit 3) must not record a success either.
  local victim="$TEST_PROJECT/.claude/commands/rig-task.md"
  [ -f "$victim" ]
  rm -f "$victim"
  ln -s "$TEST_ROOT/elsewhere" "$victim"
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --strategy agent-upgrade --tracking repo < /dev/null
  [ "$status" -eq 3 ]
  [ ! -e "$TEST_PROJECT/.rig/.rig-state.json" ]
}

@test "unsupported or malformed state fails closed without touching the file" {
  install_project
  [ "$status" -eq 0 ]

  local state="$TEST_PROJECT/.rig/.rig-state.json"
  local before="$TEST_ROOT/before.json"

  # Installer-level propagation: unsupported schema refuses the whole run.
  printf '{"schema_version":2}\n' > "$state"
  cp "$state" "$before"
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --strategy merge --tracking repo < /dev/null
  [ "$status" -ne 0 ]
  cmp -s "$state" "$before"
  [[ "$output" == *"unsupported-schema"* ]] || return 1

  # Malformed JSON is the module's own fail-closed path; exercising it there
  # keeps one installer pass out of the suite without losing the assertion.
  printf 'not valid json\n' > "$state"
  cp "$state" "$before"
  run python3 "$REPO_ROOT/installer/rig-state.py" write \
    --path "$state" --layer project --providers claude --tracking repo \
    --installer-version 1.36.0
  [ "$status" -ne 0 ]
  cmp -s "$state" "$before"
  [[ "$output" == *"malformed-state"* ]] || return 1
}

@test "a symlinked layer root is written through, not refused" {
  local real="$TEST_ROOT/real-root"
  local link="$TEST_ROOT/link-root"
  mkdir -p "$real"
  ln -s "$real" "$link"

  run python3 "$REPO_ROOT/installer/rig-state.py" write \
    --path "$link/.rig-state.json" --layer global --providers claude \
    --installer-version 1.36.0 --completed-at 2026-12-10T00:00:00Z
  [ "$status" -eq 0 ]
  # The bytes land in the real directory; the file itself stays regular.
  [ -f "$real/.rig-state.json" ]
  [ ! -L "$real/.rig-state.json" ]
  [ -f "$link/.rig-state.json" ]
}

@test "a directory, a symlinked state file, and a layer mismatch are refused" {
  local root="$TEST_ROOT/direct"
  mkdir -p "$root/.rig-state.json"

  run python3 "$REPO_ROOT/installer/rig-state.py" write \
    --path "$root/.rig-state.json" --layer project --providers claude \
    --tracking repo --installer-version 1.36.0
  [ "$status" -ne 0 ]
  [ -d "$root/.rig-state.json" ]
  [[ "$output" == *"destination-not-regular"* ]] || return 1

  rm -rf "$root/.rig-state.json"
  local target="$TEST_ROOT/target.json"
  printf 'untouched\n' > "$target"
  ln -s "$target" "$root/.rig-state.json"
  run python3 "$REPO_ROOT/installer/rig-state.py" write \
    --path "$root/.rig-state.json" --layer project --providers claude \
    --tracking repo --installer-version 1.36.0
  [ "$status" -ne 0 ]
  [ -L "$root/.rig-state.json" ]
  [ "$(cat "$target")" = "untouched" ]
  [[ "$output" == *"destination-symlink"* ]] || return 1

  rm -f "$root/.rig-state.json"
  run python3 "$REPO_ROOT/installer/rig-state.py" write \
    --path "$root/.rig-state.json" --layer project --providers claude \
    --tracking repo --installer-version 1.36.0 \
    --completed-at 2026-12-10T00:00:00Z
  [ "$status" -eq 0 ]
  cp "$root/.rig-state.json" "$TEST_ROOT/before.json"
  run python3 "$REPO_ROOT/installer/rig-state.py" write \
    --path "$root/.rig-state.json" --layer global --providers claude \
    --installer-version 1.36.0 --completed-at 2026-12-10T00:00:00Z
  [ "$status" -ne 0 ]
  cmp -s "$root/.rig-state.json" "$TEST_ROOT/before.json"
  [[ "$output" == *"layer-mismatch"* ]] || return 1
}

@test "local (exclude) and external tracking place the project record beside install-targets" {
  # The user-facing flag is `local`; the recorded mode is `exclude`.
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --strategy merge --tracking local < /dev/null
  [ "$status" -eq 0 ]
  local local_state="$TEST_PROJECT/.rig/.rig-state.json"
  [ -f "$local_state" ]
  [ -f "$TEST_PROJECT/.rig/install-targets.json" ]
  python3 - "$local_state" "$TEST_PROJECT" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["tracking"] == "exclude", doc
assert doc["placeholders"]["RIG_DIR"] == sys.argv[2] + "/.rig", doc
PY

  local ext_project="$TEST_ROOT/project-external"
  local ext_rig="$TEST_ROOT/external-rig"
  mkdir -p "$ext_project" "$ext_rig"
  git -C "$ext_project" init -q
  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$ext_project" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$ext_project" \
    --strategy merge --tracking external --rig-dir "$ext_rig" < /dev/null
  [ "$status" -eq 0 ]
  [ -f "$ext_rig/.rig-state.json" ]
  [ -f "$ext_rig/install-targets.json" ]
  [ ! -e "$ext_project/.rig/.rig-state.json" ]
  local ext_state="$TEST_ROOT/external-state.json"
  cp "$ext_rig/.rig-state.json" "$ext_state"
  python3 - "$ext_state" "$ext_rig" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["tracking"] == "external", doc
assert doc["placeholders"]["RIG_DIR"] == sys.argv[2], doc
PY
}

@test "a failed global state write leaves no project record" {
  mkdir -p "$TEST_HOME/.claude"
  printf '{"schema_version":2}\n' > "$TEST_HOME/.claude/.rig-state.json"

  run env HOME="$TEST_HOME" _RIG_DRIFT_DIR="$TEST_PROJECT" bash "$INSTALLER" \
    --project-agent claude --global-agent claude --target "$TEST_PROJECT" \
    --strategy merge --tracking repo < /dev/null
  [ "$status" -ne 0 ]
  # The global write runs first and refuses; the project record never follows.
  [ ! -e "$TEST_PROJECT/.rig/.rig-state.json" ]
  [[ "$output" == *"unsupported-schema"* ]] || return 1
}

@test "setup sands the global roots under the test home" {
  [ "$CLAUDE_CONFIG_DIR" = "$TEST_HOME/.claude" ]
  [ "$CODEX_HOME" = "$TEST_HOME/.codex" ]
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

  # A legitimate layer change refreshes the timestamp; only the no-op case
  # preserves it. This also keeps the preserved migrations list.
  run python3 "$REPO_ROOT/installer/rig-state.py" write \
    --path "$state" --layer project --providers claude,codex --tracking repo \
    --installer-version 1.36.0 --placeholder BASE_BRANCH=main \
    --completed-at 2026-12-11T00:00:00Z
  [ "$status" -eq 0 ]
  python3 - "$state" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["providers"] == ["claude", "codex"], doc
assert doc["last_successful_run"] == "2026-12-11T00:00:00Z", doc
assert doc["migrations"] == ["1.35.0-to-1.36.0"], doc
PY
}

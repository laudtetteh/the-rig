#!/usr/bin/env bats
#
# tests/test_925_apply_wiring.bats -- issue #925, apply-half wiring.
#
# installer/migrations.py already selects and records ordered steps, but until
# this slice nothing in install.sh called it: an upgrade migrated the global
# brain through the legacy #835 special case while the layer's state record kept
# `migrations: []`. These tests pin the wiring:
#
#   * an old global layer applies the chain before the copy loop, records the
#     id, and refreshes the migrated file's manifest baseline;
#   * a chain refusal (below FLOOR) aborts the upgrade with the runner's
#     structured error and leaves the layer byte-identical;
#   * a second upgrade is a true no-op (state and file bytes unchanged);
#   * a pre-#924 layer with no state record keeps the legacy copy-loop behavior.
#
# Every fixture is a real installer run with HOME, CLAUDE_CONFIG_DIR and
# CODEX_HOME sandboxed. Run with:
#
#   bats tests/test_925_apply_wiring.bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  OLD_BRAIN="$REPO_ROOT/tests/fixtures/global-brain-v1.32.1.md"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  # Default-layout roots: a relocated root outside HOME is a separate fixture
  # (and changes what the guard base and the stale scan report).
  CLAUDE_ROOT="$TEST_HOME/.claude"
  CODEX_ROOT="$TEST_HOME/.agents"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
}

teardown() { rm -rf "$TEST_ROOT"; }

run_install() { # STRATEGY
  run env HOME="$TEST_HOME" CLAUDE_CONFIG_DIR="$CLAUDE_ROOT" \
    CODEX_HOME="$CODEX_ROOT" _RIG_DRIFT_DIR="$TEST_PROJECT" \
    bash "$INSTALLER" --global-agent claude --project-agent claude \
    --target "$TEST_PROJECT" --project-name Test --tracking repo \
    --strategy "$1" --non-interactive < /dev/null
}


# A fresh merge install must have written both layer records; without this a
# missing record would look like a degrade() bug instead of an install bug.
require_fixture_state() {
  [ -f "$CLAUDE_ROOT/.rig-state.json" ] || {
    echo "no global state record after the fixture install"; echo "$output"; return 1; }
  [ -f "$TEST_PROJECT/.rig/.rig-state.json" ] || {
    echo "no project state record after the fixture install"; echo "$output"; return 1; }
}

# degrade LAYER_VERSION [GLOBAL_BRAIN=old]
# Rewrites only the version facts and (optionally) the global brain, so the
# fixture looks like a layer installed several releases ago whose state record
# predates the chain.
degrade() {
  local version="$1" brain="${2:-old}"
  env RIG_CLAUDE_ROOT="$CLAUDE_ROOT" RIG_PROJECT="$TEST_PROJECT" \
    RIG_VERSION="$version" RIG_OLD_BRAIN="$OLD_BRAIN" RIG_BRAIN="$brain" \
    python3 - <<'PY'
import glob
import json
import os
import shutil

root = os.environ["RIG_CLAUDE_ROOT"]
project = os.environ["RIG_PROJECT"]
state_paths = [os.path.join(root, ".rig-state.json"),
               os.path.join(project, ".rig", ".rig-state.json")]
for path in state_paths:
    with open(path, encoding="utf-8") as handle:
        document = json.load(handle)
    document["installer_version"] = os.environ["RIG_VERSION"]
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(json.dumps(document, sort_keys=True,
                                separators=(",", ":")) + "\n")
with open(os.path.join(project, ".rig", "VERSION"), "w", encoding="utf-8") as handle:
    handle.write(os.environ["RIG_VERSION"] + "\n")
if os.environ["RIG_BRAIN"] == "old":
    brain = [p for p in glob.glob(os.path.join(root, "*.md"))
             if os.path.basename(p).startswith("CLAUDE")][0]
    shutil.copyfile(os.environ["RIG_OLD_BRAIN"], brain)
PY
}

state_migrations() { # STATE_PATH
  env RIG_STATE="$1" python3 - <<'PY'
import json
import os

with open(os.environ["RIG_STATE"], encoding="utf-8") as handle:
    print(json.dumps(json.load(handle)["migrations"]))
PY
}

assert_global_state() { # STATE_PATH EXPECTED_MIGRATIONS VERSION
  env RIG_STATE="$1" RIG_APPLIED="$2" RIG_VERSION="$3" python3 - <<'PY'
import json
import os

with open(os.environ["RIG_STATE"], encoding="utf-8") as handle:
    document = json.load(handle)
assert document["migrations"] == json.loads(os.environ["RIG_APPLIED"]), document
assert document["installer_version"] == os.environ["RIG_VERSION"], document
PY
}

assert_manifest_matches() { # ROOT REL
  env RIG_ROOT="$1" RIG_REL="$2" python3 - <<'PY'
import hashlib
import os

root, rel = os.environ["RIG_ROOT"], os.environ["RIG_REL"]
path = os.path.join(root, rel)
manifest = os.path.join(root, ".rig-global-manifest")
recorded = None
with open(manifest, encoding="utf-8") as handle:
    for line in handle:
        if line.startswith("#") or not line.strip():
            continue
        digest, name = line.rstrip("\n").split("  ", 1)
        if name == rel:
            recorded = digest
with open(path, "rb") as handle:
    actual = hashlib.sha256(handle.read()).hexdigest()
assert recorded == actual, (recorded, actual)
PY
}

@test "an old global layer applies the chain, records it, and repairs the manifest" {
  run_install merge
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  require_fixture_state
  degrade 1.24.0 old

  run_install upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  assert_global_state "$CLAUDE_ROOT/.rig-state.json" \
    '["0001-pre-split-global-brain"]' "$(cat "$REPO_ROOT/VERSION")"
  cmp -s "$CLAUDE_ROOT/CLAUDE.md" "$REPO_ROOT/templates/global/CLAUDE.md" || {
    echo "the chain did not migrate the pre-split brain"; return 1; }
  [ ! -e "$CLAUDE_ROOT/CLAUDE.md.rig-new" ]
  assert_manifest_matches "$CLAUDE_ROOT" "CLAUDE.md"

  # The chain ran, not the legacy copy-loop special case, and the project layer
  # was deliberately left to a future project-layer step.
  [[ "$output" == *"versioned migration chain"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"adopted the on-demand rule split"* ]] || { echo "$output"; return 1; }
  # The copy loop must not re-classify the freshly written global core as a
  # user-owned skip; an agent upgrade would report that as refused. The
  # project brain is still reported as user-owned (pre-existing behavior).
  env RIG_OUTPUT="$output" python3 - <<'PY'
import os

global_layer = os.environ["RIG_OUTPUT"].split("Project layer")[0]
assert "Skipped (user-owned): CLAUDE.md" not in global_layer, global_layer
PY
  [ "$(state_migrations "$TEST_PROJECT/.rig/.rig-state.json")" = '[]' ]
  [ ! -e "$TEST_PROJECT/CLAUDE.md.rig-new" ]
}

@test "a below-FLOOR refusal aborts the upgrade and leaves the layer untouched" {
  run_install merge
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  require_fixture_state
  degrade 1.10.0 old
  cp "$CLAUDE_ROOT/CLAUDE.md" "$TEST_ROOT/brain.before"
  cp "$CLAUDE_ROOT/.rig-state.json" "$TEST_ROOT/state.before"
  cp "$TEST_PROJECT/CLAUDE.md" "$TEST_ROOT/project-brain.before"

  run_install upgrade
  [ "$status" -ne 0 ] || { echo "the upgrade continued past a refused chain"; return 1; }
  [[ "$output" == *"below-floor"* ]] || { echo "$output"; return 1; }

  cmp -s "$CLAUDE_ROOT/CLAUDE.md" "$TEST_ROOT/brain.before" || {
    echo "the brain was rewritten despite the refusal"; return 1; }
  cmp -s "$CLAUDE_ROOT/.rig-state.json" "$TEST_ROOT/state.before" || {
    echo "the state record was rewritten despite the refusal"; return 1; }
  cmp -s "$TEST_PROJECT/CLAUDE.md" "$TEST_ROOT/project-brain.before" || {
    echo "the project layer was written despite the refusal"; return 1; }
  [ ! -e "$CLAUDE_ROOT/CLAUDE.md.rig-new" ]
  [ ! -e "$TEST_PROJECT/CLAUDE.md.rig-new" ]
  [ "$(state_migrations "$TEST_PROJECT/.rig/.rig-state.json")" = '[]' ]
}

@test "a second upgrade is a true no-op" {
  run_install merge
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  require_fixture_state
  degrade 1.24.0 old

  run_install upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  cp "$CLAUDE_ROOT/.rig-state.json" "$TEST_ROOT/state.first"
  cp "$CLAUDE_ROOT/CLAUDE.md" "$TEST_ROOT/brain.first"

  run_install upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  cmp -s "$CLAUDE_ROOT/.rig-state.json" "$TEST_ROOT/state.first" || {
    echo "the second upgrade rewrote the state record"; return 1; }
  cmp -s "$CLAUDE_ROOT/CLAUDE.md" "$TEST_ROOT/brain.first" || {
    echo "the second upgrade rewrote the brain"; return 1; }
  [[ "$output" != *"Migrated:"* ]] || { echo "$output"; return 1; }
  assert_global_state "$CLAUDE_ROOT/.rig-state.json" \
    '["0001-pre-split-global-brain"]' "$(cat "$REPO_ROOT/VERSION")"
}

@test "a legacy layer with no state record keeps the copy-loop behavior" {
  run_install merge
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  require_fixture_state
  degrade 1.24.0 old
  rm -f "$CLAUDE_ROOT/.rig-state.json"

  run_install upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  cmp -s "$CLAUDE_ROOT/CLAUDE.md" "$REPO_ROOT/templates/global/CLAUDE.md" || {
    echo "the legacy brain migration no longer runs without a state record"; return 1; }
  [[ "$output" == *"adopted the on-demand rule split"* ]] || { echo "$output"; return 1; }
  assert_global_state "$CLAUDE_ROOT/.rig-state.json" '[]' "$(cat "$REPO_ROOT/VERSION")"
}

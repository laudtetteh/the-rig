#!/usr/bin/env bats
#
# tests/test_upgrade_migrations_925.bats -- issue #925, first slice.
#
# Pins the ordered, idempotent migration runner and the first adopted step:
#
#   * a three-step chain applies in filename order and records every id in the
#     #924 state record;
#   * replaying a completed chain calls no migration and rewrites nothing;
#   * a chain that would skip a step stops with the exact version range;
#   * a precondition mismatch stops before applying, keeping only the ids that
#     actually ran;
#   * applied ids are the only state field that changes, written canonically at
#     mode 0600 through the state writer;
#   * the pre-split global-brain step is provider-neutral: Claude and Codex
#     global roots and an OpenCode-only project layer all record it, and a
#     customized brain is preserved beside the new core.
#
# No installer run is needed: each test seeds a schema-v1 state record and
# drives installer/migrations.py directly. That keeps the file cheap enough to
# run in one CI shard. Run with:
#
#   bats tests/test_upgrade_migrations_925.bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  RUNNER="$REPO_ROOT/installer/migrations.py"
  MIGRATIONS_DIR="$REPO_ROOT/installer/migrations"
  OLD_BRAIN="$REPO_ROOT/tests/fixtures/global-brain-v1.32.1.md"
  TEST_ROOT="$(mktemp -d)"
  CHAIN="$TEST_ROOT/chain"
  LAYER="$TEST_ROOT/layer"
  STATE="$LAYER/.rig-state.json"
  mkdir -p "$CHAIN" "$LAYER"
}

teardown() { rm -rf "$TEST_ROOT"; }

# seed_state PATH LAYER PROVIDERS TRACKING VERSION [APPLIED_JSON]
# TRACKING is "-" for a global layer. Added keys beyond migrations are seeded
# too, so a test can prove the runner changes nothing else.
seed_state() {
  local path="$1" layer="$2" providers="$3" tracking="$4" version="$5"
  local applied="${6:-[]}"
  mkdir -p "$(dirname "$path")"
  python3 - "$path" "$layer" "$providers" "$tracking" "$version" "$applied" <<'PY'
import json
import os
import sys

path, layer, providers, tracking, version, applied = sys.argv[1:7]
document = {
    "schema_version": 1,
    "installer_version": version,
    "layer": layer,
    "tracking": None if tracking == "-" else tracking,
    "providers": providers.split(","),
    "placeholders": {
        "BASE_BRANCH": "main",
        "RIG_DIR": os.path.dirname(path),
    },
    "last_successful_run": "2026-12-10T00:00:00Z",
    "migrations": json.loads(applied),
}
with open(path, "w", encoding="utf-8") as handle:
    handle.write(json.dumps(document, sort_keys=True, separators=(",", ":"),
                            ensure_ascii=True) + "\n")
PY
}

# make_step DIR NUMBER ID VERSION [DECISION]
# The generated step appends its id to <root>/chain.log so order is observable.
make_step() {
  local dir="$1" number="$2" id="$3" version="$4" decision="${5:-apply}"
  cat > "$dir/$number-$id.py" <<EOF
import os

ID = "$number-$id"
INTRODUCED_IN = "$version"
FLOOR = "1.0.0"
DECISION = "$decision"


def precondition(context):
    if DECISION == "mismatch":
        return {"decision": "mismatch", "reason": "seeded conflict at " + ID}
    return {"decision": "apply", "reason": "seeded step"}


def apply(context):
    path = os.path.join(context["root"], "chain.log")
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(context["migration_id"] + "\n")
    return {"action": "appended", "reason": "seeded step"}


def postcondition(context):
    return True
EOF
}

three_steps() {
  make_step "$CHAIN" 0001 step-one 1.1.0
  make_step "$CHAIN" 0002 step-two 1.2.0
  make_step "$CHAIN" 0003 step-three 1.3.0
}

assert_state_migrations() { # PATH EXPECTED_JSON
  RIG_STATE="$1" RIG_EXPECTED="$2" python3 - <<'PY'
import json
import os

document = json.load(open(os.environ["RIG_STATE"]))
expected = json.loads(os.environ["RIG_EXPECTED"])
assert document["migrations"] == expected, (document["migrations"], expected)
PY
}

@test "a three-step chain applies in order and records every id" {
  [ -f "$RUNNER" ]
  three_steps
  seed_state "$STATE" project opencode repo 1.0.0

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  JSON_OUTPUT="$output" python3 - <<'PY'
import json
import os

result = json.loads(os.environ["JSON_OUTPUT"])
assert result["ok"] is True, result
assert result["from"] == "1.0.0", result
assert result["to"] == "1.4.0", result
assert [step["id"] for step in result["steps"]] == [
    "0001-step-one", "0002-step-two", "0003-step-three"], result
assert [step["status"] for step in result["steps"]] == [
    "applied", "applied", "applied"], result
assert result["applied"] == [
    "0001-step-one", "0002-step-two", "0003-step-three"], result
PY

  printf '0001-step-one\n0002-step-two\n0003-step-three\n' > "$TEST_ROOT/expected"
  cmp -s "$LAYER/chain.log" "$TEST_ROOT/expected" || {
    echo "chain.log is not in chain order:"; cat "$LAYER/chain.log"; return 1
  }
  assert_state_migrations "$STATE" '["0001-step-one","0002-step-two","0003-step-three"]'
}

@test "replaying a completed chain is a true no-op" {
  [ -f "$RUNNER" ]
  three_steps
  seed_state "$STATE" project opencode repo 1.0.0
  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  cp "$STATE" "$TEST_ROOT/state.first"
  cp "$LAYER/chain.log" "$TEST_ROOT/chain.first"
  sleep 1
  touch "$LAYER/chain.log"

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  JSON_OUTPUT="$output" python3 - <<'PY'
import json
import os

result = json.loads(os.environ["JSON_OUTPUT"])
assert result["applied"] == [], result
assert [step["status"] for step in result["steps"]] == [
    "already-applied"] * 3, result
PY

  cmp -s "$STATE" "$TEST_ROOT/state.first" || {
    echo "replay rewrote the state record"; diff -u "$TEST_ROOT/state.first" "$STATE"; return 1
  }
  cmp -s "$LAYER/chain.log" "$TEST_ROOT/chain.first" || {
    echo "replay re-ran a migration"; return 1
  }
}

@test "a missing step stops with the exact version range" {
  [ -f "$RUNNER" ]
  three_steps
  # A later step recorded while an earlier one is absent cannot be replayed.
  seed_state "$STATE" project opencode repo 1.0.0 \
    '["0001-step-one","0003-step-three"]'
  cp "$STATE" "$TEST_ROOT/state.seeded"

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *'"code":"missing-migration"'* ]] || { echo "$output"; return 1; }
  [[ "$output" == *'"migration":"0002-step-two"'* ]] || { echo "$output"; return 1; }
  [[ "$output" == *'1.1.0 -> 1.2.0'* ]] || { echo "$output"; return 1; }
  [ ! -e "$LAYER/chain.log" ]
  cmp -s "$STATE" "$TEST_ROOT/state.seeded" || {
    echo "a refused run rewrote the state record"; return 1
  }

  # A request below the chain floor names the uncovered range too.
  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 0.9.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *'"code":"missing-migration"'* ]] || { echo "$output"; return 1; }
  [[ "$output" == *'0.9.0 -> 1.0.0'* ]] || { echo "$output"; return 1; }

  # An inverted range is refused before any chain reasoning.
  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 2.0.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *'"code":"invalid-range"'* ]] || { echo "$output"; return 1; }
  [[ "$output" == *'2.0.0 -> 1.4.0'* ]] || { echo "$output"; return 1; }
}

@test "a precondition mismatch stops before applying and records only what ran" {
  [ -f "$RUNNER" ]
  make_step "$CHAIN" 0001 step-one 1.1.0
  make_step "$CHAIN" 0002 step-two 1.2.0 mismatch
  make_step "$CHAIN" 0003 step-three 1.3.0
  seed_state "$STATE" project opencode repo 1.0.0

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *'"code":"precondition-mismatch"'* ]] || { echo "$output"; return 1; }
  [[ "$output" == *'"migration":"0002-step-two"'* ]] || { echo "$output"; return 1; }
  [[ "$output" == *'seeded conflict at 0002-step-two'* ]] || { echo "$output"; return 1; }
  [[ "$output" == *'"applied":["0001-step-one"]'* ]] || { echo "$output"; return 1; }

  printf '0001-step-one\n' > "$TEST_ROOT/expected"
  cmp -s "$LAYER/chain.log" "$TEST_ROOT/expected" || {
    echo "a step after the mismatch ran:"; cat "$LAYER/chain.log"; return 1
  }
  assert_state_migrations "$STATE" '["0001-step-one"]'
}

@test "applied ids are recorded canonically without changing other state facts" {
  [ -f "$RUNNER" ]
  make_step "$CHAIN" 0001 step-one 1.1.0
  seed_state "$STATE" global claude - 1.0.0
  cp "$STATE" "$TEST_ROOT/state.seeded"

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  RIG_STATE="$STATE" RIG_SEEDED="$TEST_ROOT/state.seeded" python3 - <<'PY'
import json
import os
import re
import stat

path = os.environ["RIG_STATE"]
raw = open(path, "rb").read()
current = json.loads(raw)
seeded = json.load(open(os.environ["RIG_SEEDED"]))

assert current["migrations"] == ["0001-step-one"], current["migrations"]
for key in seeded:
    if key == "migrations":
        continue
    assert current[key] == seeded[key], (key, current[key], seeded[key])

canonical = (json.dumps(current, sort_keys=True, separators=(",", ":")) + "\n").encode()
assert raw == canonical, (raw, canonical)
assert re.search(rb"[^\x20-\x7e\n]", raw) is None, raw
assert stat.S_IMODE(os.stat(path).st_mode) == 0o600, oct(os.stat(path).st_mode)
PY

  run find "$LAYER" -maxdepth 1 -name '.rig-state.json.*'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "the pre-split brain step is provider-neutral across claude, codex and opencode" {
  [ -f "$RUNNER" ]
  local claude_root="$TEST_ROOT/claude" codex_root="$TEST_ROOT/codex"
  local project_rig="$TEST_ROOT/project/.rig"
  mkdir -p "$claude_root" "$codex_root" "$project_rig"

  seed_state "$claude_root/.rig-state.json" global claude - 1.32.1
  seed_state "$codex_root/.rig-state.json" global codex - 1.32.1
  seed_state "$project_rig/.rig-state.json" project opencode repo 1.32.1
  cp "$OLD_BRAIN" "$claude_root/CLAUDE.md"
  printf 'model = "seeded"\n' > "$codex_root/config.toml"

  run python3 "$RUNNER" apply --state "$claude_root/.rig-state.json" \
    --root "$claude_root" --migrations-dir "$MIGRATIONS_DIR" \
    --from 1.32.1 --to 1.33.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  cmp -s "$claude_root/CLAUDE.md" "$REPO_ROOT/templates/global/CLAUDE.md" || {
    echo "the pre-split brain was not replaced with the split core"; return 1
  }
  [ ! -e "$claude_root/CLAUDE.md.rig-new" ]
  assert_state_migrations "$claude_root/.rig-state.json" \
    '["0001-pre-split-global-brain"]'

  # Codex has no global brain: the step is satisfied, not skipped forever.
  run python3 "$RUNNER" apply --state "$codex_root/.rig-state.json" \
    --root "$codex_root" --migrations-dir "$MIGRATIONS_DIR" \
    --from 1.32.1 --to 1.33.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$codex_root/CLAUDE.md" ]
  [ ! -e "$codex_root/CLAUDE.md.rig-new" ]
  printf 'model = "seeded"\n' | cmp -s - "$codex_root/config.toml" || {
    echo "the codex layer was modified"; return 1
  }
  assert_state_migrations "$codex_root/.rig-state.json" \
    '["0001-pre-split-global-brain"]'

  # An OpenCode-only project layer has no global brain either.
  run python3 "$RUNNER" apply --state "$project_rig/.rig-state.json" \
    --root "$project_rig" --migrations-dir "$MIGRATIONS_DIR" \
    --from 1.32.1 --to 1.33.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$project_rig/CLAUDE.md" ]
  assert_state_migrations "$project_rig/.rig-state.json" \
    '["0001-pre-split-global-brain"]'

  # Replaying the Claude layer is a no-op on an already-migrated tree.
  local before="$TEST_ROOT/brain.after"
  cp "$claude_root/CLAUDE.md" "$before"
  run python3 "$RUNNER" apply --state "$claude_root/.rig-state.json" \
    --root "$claude_root" --migrations-dir "$MIGRATIONS_DIR" \
    --from 1.32.1 --to 1.33.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  JSON_OUTPUT="$output" python3 - <<'PY'
import json
import os

result = json.loads(os.environ["JSON_OUTPUT"])
assert result["applied"] == [], result
assert [step["status"] for step in result["steps"]] == ["already-applied"], result
PY
  cmp -s "$claude_root/CLAUDE.md" "$before"
}

@test "a customized global brain is preserved beside the split core and recorded once" {
  [ -f "$RUNNER" ]
  local root="$TEST_ROOT/claude"
  mkdir -p "$root"
  seed_state "$root/.rig-state.json" global claude - 1.32.1
  cp "$OLD_BRAIN" "$root/CLAUDE.md"
  printf '\n# my local addition\n' >> "$root/CLAUDE.md"
  cp "$root/CLAUDE.md" "$TEST_ROOT/brain.customized"

  run python3 "$RUNNER" apply --state "$root/.rig-state.json" --root "$root" \
    --migrations-dir "$MIGRATIONS_DIR" --from 1.32.1 --to 1.33.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  cmp -s "$root/CLAUDE.md" "$TEST_ROOT/brain.customized" || {
    echo "a customized brain was overwritten"; return 1
  }
  cmp -s "$root/CLAUDE.md.rig-new" "$REPO_ROOT/templates/global/CLAUDE.md" || {
    echo "the split core sidecar is missing or wrong"; return 1
  }
  grep -q '# my local addition' "$root/CLAUDE.md"
  assert_state_migrations "$root/.rig-state.json" '["0001-pre-split-global-brain"]'

  cp "$root/CLAUDE.md.rig-new" "$TEST_ROOT/sidecar.first"
  run python3 "$RUNNER" apply --state "$root/.rig-state.json" --root "$root" \
    --migrations-dir "$MIGRATIONS_DIR" --from 1.32.1 --to 1.33.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  cmp -s "$root/CLAUDE.md.rig-new" "$TEST_ROOT/sidecar.first"
  cmp -s "$root/CLAUDE.md" "$TEST_ROOT/brain.customized"
  assert_state_migrations "$root/.rig-state.json" '["0001-pre-split-global-brain"]'
}

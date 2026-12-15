#!/usr/bin/env bats
#
# tests/test_upgrade_migrations_925.bats -- issue #925, first slice.
#
# Pins the ordered, idempotent migration runner and the first adopted step:
#
#   * a three-step chain applies in filename order and records every id in the
#     #924 state record;
#   * replaying a completed chain calls no migration and rewrites nothing;
#   * a gap in the record is filled by the unrecorded older steps, and a layer
#     below a step's FLOOR stops with that step and the exact range;
#   * a precondition mismatch stops before applying, keeping only the ids that
#     actually ran;
#   * a state that cannot be trusted (unknown id, malformed or duplicate
#     record, concurrent writer, symlink) is refused as one JSON object with
#     exit 2, never a traceback;
#   * a realistic post-#924 record (installer_version already at the new
#     release, migrations empty) still selects the pre-split step;
#   * the pre-split global-brain step is global-layer scoped: Claude and Codex
#     global roots record it, a project layer skips it, a customized brain is
#     preserved beside the new core, and a symlinked brain is skipped rather
#     than halting the chain;
#   * optional LAYER attributes route project-only and global-only steps, and
#     a concurrent append to `migrations` is merged rather than lost.
#
# No installer run is needed: each test seeds a schema-v1 state record and
# drives installer/migrations.py directly. Run with:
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

# make_step DIR NUMBER ID VERSION [DECISION] [FLOOR]
# The generated step appends its id to <root>/chain.log so order is observable.
make_step() {
  local dir="$1" number="$2" id="$3" version="$4" decision="${5:-apply}"
  local floor="${6:-1.0.0}"
  cat > "$dir/$number-$id.py" <<EOF
import os

ID = "$number-$id"
INTRODUCED_IN = "$version"
FLOOR = "$floor"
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

# A step whose apply() waits on a two-process barrier, then on role B waits
# until the peer writer's id is recorded in state. That makes two runner
# processes deterministically hold the same loaded view before either appends.
make_barrier_step() { # DIR ID
  local dir="$1" id="$2"
  mkdir -p "$dir"
  cat > "$dir/0001-$id.py" <<EOF
import json
import os
import time

ID = "0001-$id"
INTRODUCED_IN = "1.1.0"
FLOOR = "1.0.0"


def _wait_for_peer(context):
    directory = os.path.join(context["root"], "barrier")
    os.makedirs(directory, exist_ok=True)
    role = os.environ.get("RIG_TEST_ROLE", "?")
    marker = os.path.join(directory, "arrived-" + role)
    with open(marker, "w", encoding="utf-8") as handle:
        handle.write(role)
    deadline = time.time() + 15
    while time.time() < deadline:
        arrived = [name for name in os.listdir(directory)
                   if name.startswith("arrived-")]
        if len(arrived) >= 2:
            return
        time.sleep(0.02)
    raise RuntimeError("barrier timed out")


def _wait_for_recorded(context):
    target = os.environ.get("RIG_TEST_WAIT_ID", context["migration_id"])
    deadline = time.time() + 15
    while time.time() < deadline:
        try:
            with open(context["state_path"], encoding="utf-8") as handle:
                recorded = json.load(handle).get("migrations") or []
        except (OSError, ValueError):
            recorded = []
        if target in recorded:
            return
        time.sleep(0.02)
    raise RuntimeError("peer writer did not record " + target)


def precondition(context):
    return {"decision": "apply", "reason": "barrier step"}


def apply(context):
    _wait_for_peer(context)
    if os.environ.get("RIG_TEST_ROLE") == "B":
        _wait_for_recorded(context)
    return {"reason": "barrier step"}


def postcondition(context):
    return True
EOF
}

run_concurrent_runners() { # STATE ROOT DIR_A DIR_B WAIT_ID
  env RIG_MIG_RUNNER="$RUNNER" RIG_MIG_STATE="$1" RIG_MIG_ROOT="$2" \
      RIG_MIG_DIR_A="$3" RIG_MIG_DIR_B="$4" RIG_MIG_WAIT_ID="$5" \
    python3 - <<'PY'
import json
import os
import subprocess
import sys

runner = os.environ["RIG_MIG_RUNNER"]
state = os.environ["RIG_MIG_STATE"]
root = os.environ["RIG_MIG_ROOT"]
dirs = {"A": os.environ["RIG_MIG_DIR_A"], "B": os.environ["RIG_MIG_DIR_B"]}
procs = []
for role in ("A", "B"):
    command = [sys.executable, runner, "apply", "--state", state,
               "--root", root, "--migrations-dir", dirs[role],
               "--from", "1.0.0", "--to", "1.5.0", "--json"]
    env = dict(os.environ, RIG_TEST_ROLE=role,
               RIG_TEST_WAIT_ID=os.environ["RIG_MIG_WAIT_ID"])
    procs.append(subprocess.Popen(command, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True, env=env))
for role, proc in zip(("A", "B"), procs):
    out, err = proc.communicate(timeout=30)
    if proc.returncode != 0:
        sys.stderr.write("%s failed (%d): %s%s\n"
                         % (role, proc.returncode, out, err))
        raise SystemExit(1)
with open(state, encoding="utf-8") as handle:
    document = json.load(handle)
print(json.dumps(document["migrations"], separators=(",", ":")))
PY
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

# Every refusal must be exactly one canonical JSON object on stderr.
assert_structured_refusal() { # OUTPUT CODE
  JSON_OUTPUT="$1" JSON_CODE="$2" python3 - <<'PY'
import json
import os

raw = os.environ["JSON_OUTPUT"]
assert "Traceback" not in raw, raw
document = json.loads(raw)
assert document["ok"] is False, document
assert document["error"]["code"] == os.environ["JSON_CODE"], document
assert document["error"]["message"], document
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
  assert_state_migrations "$STATE" \
    '["0001-step-one","0002-step-two","0003-step-three"]'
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
    echo "replay rewrote the state record"
    diff -u "$TEST_ROOT/state.first" "$STATE"
    return 1
  }
  cmp -s "$LAYER/chain.log" "$TEST_ROOT/chain.first" || {
    echo "replay re-ran a migration"; return 1
  }
}

@test "a gap in the record is filled by the unrecorded older steps" {
  [ -f "$RUNNER" ]
  three_steps
  # 0003 is recorded but 0001/0002 are not, so the record alone cannot be a
  # replay. The older steps must run, not be filtered out by the record's
  # version, and not be refused as a gap.
  seed_state "$STATE" project opencode repo 1.3.0 \
    '["0003-step-three"]'

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.3.0 --to 1.4.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  JSON_OUTPUT="$output" python3 - <<'PY'
import json
import os

result = json.loads(os.environ["JSON_OUTPUT"])
assert result["applied"] == ["0001-step-one", "0002-step-two"], result
assert [step["status"] for step in result["steps"]] == [
    "applied", "applied", "already-applied"], result
PY

  printf '0001-step-one\n0002-step-two\n' > "$TEST_ROOT/expected"
  cmp -s "$LAYER/chain.log" "$TEST_ROOT/expected" || {
    echo "the filled steps did not run in chain order:"
    cat "$LAYER/chain.log"
    return 1
  }
  # The record is an application log, so the late steps append after 0003.
  assert_state_migrations "$STATE" \
    '["0003-step-three","0001-step-one","0002-step-two"]'
}

@test "a layer below a step's floor stops with that step and the range" {
  [ -f "$RUNNER" ]
  make_step "$CHAIN" 0001 step-one 1.1.0 apply 1.0.0
  make_step "$CHAIN" 0002 step-two 1.2.0 apply 1.5.0
  seed_state "$STATE" project opencode repo 1.1.0

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.1.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  assert_structured_refusal "$output" "below-floor"
  [[ "$output" == *'"migration":"0002-step-two"'* ]] || { echo "$output"; return 1; }
  [[ "$output" == *'1.1.0 -> 1.5.0'* ]] || { echo "$output"; return 1; }

  # The floor is checked before anything is applied or recorded.
  [ ! -e "$LAYER/chain.log" ]
  assert_state_migrations "$STATE" '[]'

  # An inverted range is refused before any chain reasoning.
  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 2.0.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  assert_structured_refusal "$output" "invalid-range"
  [[ "$output" == *'2.0.0 -> 1.4.0'* ]] || { echo "$output"; return 1; }

  # A step above the target is not needed, so its floor cannot block.
  local future="$TEST_ROOT/future-chain"
  mkdir -p "$future"
  make_step "$future" 0001 step-one 1.1.0 apply 1.0.0
  make_step "$future" 0002 step-future 3.0.0 apply 2.9.0
  seed_state "$STATE" project opencode repo 1.0.0
  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$future" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  JSON_OUTPUT="$output" python3 - <<'PY'
import json
import os

result = json.loads(os.environ["JSON_OUTPUT"])
assert result["applied"] == ["0001-step-one"], result
assert [step["id"] for step in result["steps"]] == ["0001-step-one"], result
PY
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
  assert_structured_refusal "$output" "precondition-mismatch"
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

@test "dry run reports decisions and writes nothing" {
  [ -f "$RUNNER" ]
  three_steps
  seed_state "$STATE" project opencode repo 1.0.0
  cp "$STATE" "$TEST_ROOT/state.seeded"

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --dry-run --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  JSON_OUTPUT="$output" python3 - <<'PY'
import json
import os

result = json.loads(os.environ["JSON_OUTPUT"])
assert result["dry_run"] is True, result
assert result["applied"] == [], result
assert [step["status"] for step in result["steps"]] == [
    "would-apply"] * 3, result
PY
  cmp -s "$STATE" "$TEST_ROOT/state.seeded" || {
    echo "dry run rewrote the state record"; return 1
  }
  [ ! -e "$LAYER/chain.log" ]
}

@test "an unknown recorded id refuses the run as state-from-newer-installer" {
  [ -f "$RUNNER" ]
  three_steps
  seed_state "$STATE" project opencode repo 1.0.0 \
    '["0001-step-one","0009-future-step"]'

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  assert_structured_refusal "$output" "state-from-newer-installer"
  [[ "$output" == *'0009-future-step'* ]] || { echo "$output"; return 1; }
  [ ! -e "$LAYER/chain.log" ]
}

@test "malformed or duplicate state is refused as structured JSON" {
  [ -f "$RUNNER" ]
  make_step "$CHAIN" 0001 step-one 1.1.0

  printf '{not json\n' > "$STATE"
  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  assert_structured_refusal "$output" "malformed-state"

  seed_state "$STATE" project opencode repo 1.0.0 \
    '["0001-step-one","0001-step-one"]'
  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  assert_structured_refusal "$output" "invalid-state"
  [ ! -e "$LAYER/chain.log" ]
}

@test "a concurrent state change is refused and partial application stays truthful" {
  [ -f "$RUNNER" ]
  cat > "$CHAIN/0001-concurrent-writer.py" <<'EOF'
import json

ID = "0001-concurrent-writer"
INTRODUCED_IN = "1.1.0"
FLOOR = "1.0.0"


def precondition(context):
    return {"decision": "apply", "reason": "seeded"}


def apply(context):
    # A second installer finishes between this run's load and its append.
    path = context["state_path"]
    with open(path, encoding="utf-8") as handle:
        document = json.load(handle)
    document["last_successful_run"] = "2026-12-10T01:00:00Z"
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(json.dumps(document, sort_keys=True,
                               separators=(",", ":")) + "\n")
    return {"action": "interleaved", "reason": "simulated concurrent writer"}


def postcondition(context):
    return True
EOF
  seed_state "$STATE" project opencode repo 1.0.0

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  assert_structured_refusal "$output" "state-changed"
  [[ "$output" == *'"applied":[]'* ]] || { echo "$output"; return 1; }

  # The other writer's field survives and no id was claimed.
  RIG_STATE="$STATE" python3 - <<'PY'
import json
import os

document = json.load(open(os.environ["RIG_STATE"]))
assert document["last_successful_run"] == "2026-12-10T01:00:00Z", document
assert document["migrations"] == [], document
PY

  # A writer that leaves unparseable state behind is a structured refusal too.
  cat > "$CHAIN/0001-concurrent-writer.py" <<'EOF'
ID = "0001-concurrent-writer"
INTRODUCED_IN = "1.1.0"
FLOOR = "1.0.0"


def precondition(context):
    return {"decision": "apply", "reason": "seeded"}


def apply(context):
    with open(context["state_path"], "w", encoding="utf-8") as handle:
        handle.write("{broken\n")
    return {"action": "interleaved", "reason": "simulated corruption"}


def postcondition(context):
    return True
EOF
  seed_state "$STATE" project opencode repo 1.0.0
  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  assert_structured_refusal "$output" "invalid-state"
  [[ "$output" == *'"cause":"malformed-state"'* ]] || { echo "$output"; return 1; }
}

@test "a symlinked state file is refused" {
  [ -f "$RUNNER" ]
  make_step "$CHAIN" 0001 step-one 1.1.0
  seed_state "$TEST_ROOT/real-state.json" project opencode repo 1.0.0
  ln -s "$TEST_ROOT/real-state.json" "$STATE"

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  assert_structured_refusal "$output" "destination-symlink"

  assert_state_migrations "$TEST_ROOT/real-state.json" '[]'
  [ ! -e "$LAYER/chain.log" ]
}

@test "a realistic post-#924 record still selects the pre-split step" {
  [ -f "$RUNNER" ]
  local root="$TEST_ROOT/claude"
  mkdir -p "$root"
  # #924 writes installer_version as the version that completed the run, so
  # the first record an upgraded layer gets already names the new release.
  seed_state "$root/.rig-state.json" global claude - 1.40.0 '[]'
  cp "$OLD_BRAIN" "$root/CLAUDE.md"

  run python3 "$RUNNER" apply --state "$root/.rig-state.json" --root "$root" \
    --migrations-dir "$MIGRATIONS_DIR" --to 1.40.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  JSON_OUTPUT="$output" python3 - <<'PY'
import json
import os

result = json.loads(os.environ["JSON_OUTPUT"])
assert result["from"] == "1.40.0", result
assert result["applied"] == ["0001-pre-split-global-brain"], result
assert [step["status"] for step in result["steps"]] == ["applied"], result
PY
  cmp -s "$root/CLAUDE.md" "$REPO_ROOT/templates/global/CLAUDE.md" || {
    echo "the pre-split brain was not migrated"; return 1
  }
  assert_state_migrations "$root/.rig-state.json" \
    '["0001-pre-split-global-brain"]'
}

@test "layer-scoped steps run only for the declared layer" {
  [ -f "$RUNNER" ]
  cat > "$CHAIN/0001-global-step.py" <<'EOF'
import os

ID = "0001-global-step"
INTRODUCED_IN = "1.1.0"
FLOOR = "1.0.0"
LAYER = "global"


def precondition(context):
    return {"decision": "apply", "reason": "global step"}


def apply(context):
    with open(os.path.join(context["root"], "chain.log"), "a",
              encoding="utf-8") as handle:
        handle.write(context["migration_id"] + "\n")
    return {"reason": "global step"}


def postcondition(context):
    return True
EOF
  cat > "$CHAIN/0002-project-step.py" <<'EOF'
import os

ID = "0002-project-step"
INTRODUCED_IN = "1.2.0"
FLOOR = "1.0.0"
LAYER = "project"


def precondition(context):
    return {"decision": "apply", "reason": "project step"}


def apply(context):
    with open(os.path.join(context["root"], "chain.log"), "a",
              encoding="utf-8") as handle:
        handle.write(context["migration_id"] + "\n")
    return {"reason": "project step"}


def postcondition(context):
    return True
EOF
  cat > "$CHAIN/0003-shared-step.py" <<'EOF'
import os

ID = "0003-shared-step"
INTRODUCED_IN = "1.3.0"
FLOOR = "1.0.0"


def precondition(context):
    return {"decision": "apply", "reason": "shared step"}


def apply(context):
    with open(os.path.join(context["root"], "chain.log"), "a",
              encoding="utf-8") as handle:
        handle.write(context["migration_id"] + "\n")
    return {"reason": "shared step"}


def postcondition(context):
    return True
EOF
  local project="$TEST_ROOT/project" global="$TEST_ROOT/global"
  mkdir -p "$project" "$global"
  seed_state "$project/.rig-state.json" project opencode repo 1.0.0
  seed_state "$global/.rig-state.json" global claude - 1.0.0

  run python3 "$RUNNER" apply --state "$project/.rig-state.json" \
    --root "$project" --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  printf '0002-project-step\n0003-shared-step\n' > "$TEST_ROOT/project.expected"
  cmp -s "$project/chain.log" "$TEST_ROOT/project.expected" || {
    echo "project chain.log:"; cat "$project/chain.log"; return 1; }
  assert_state_migrations "$project/.rig-state.json" \
    '["0002-project-step","0003-shared-step"]'

  run python3 "$RUNNER" apply --state "$global/.rig-state.json" \
    --root "$global" --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  printf '0001-global-step\n0003-shared-step\n' > "$TEST_ROOT/global.expected"
  cmp -s "$global/chain.log" "$TEST_ROOT/global.expected" || {
    echo "global chain.log:"; cat "$global/chain.log"; return 1; }
  assert_state_migrations "$global/.rig-state.json" \
    '["0001-global-step","0003-shared-step"]'
}

@test "a concurrent append to migrations is merged rather than lost" {
  [ -f "$RUNNER" ]
  cat > "$CHAIN/0001-concurrent-append.py" <<'EOF'
import json

ID = "0001-concurrent-append"
INTRODUCED_IN = "1.1.0"
FLOOR = "1.0.0"


def precondition(context):
    return {"decision": "apply", "reason": "seeded"}


def apply(context):
    path = context["state_path"]
    with open(path, encoding="utf-8") as handle:
        document = json.load(handle)
    document["migrations"] = document["migrations"] + ["0009-concurrent-step"]
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(json.dumps(document, sort_keys=True,
                               separators=(",", ":")) + "\n")
    return {"reason": "seeded concurrent append"}


def postcondition(context):
    return True
EOF
  seed_state "$STATE" project opencode repo 1.0.0

  run python3 "$RUNNER" apply --state "$STATE" --root "$LAYER" \
    --migrations-dir "$CHAIN" --from 1.0.0 --to 1.4.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  assert_state_migrations "$STATE" \
    '["0001-concurrent-append","0009-concurrent-step"]'
}

@test "two concurrent appends of the same step collapse to one id" {
  [ -f "$RUNNER" ]
  local dir="$TEST_ROOT/same-step" root="$TEST_ROOT/same-root"
  local state="$TEST_ROOT/same-state.json"
  make_barrier_step "$dir" shared-step
  mkdir -p "$root"
  seed_state "$state" project opencode repo 1.0.0
  local result
  result="$(run_concurrent_runners "$state" "$root" "$dir" "$dir" \
    "0001-shared-step")" || { echo "concurrent same-id appends failed"; return 1; }
  [ "$result" = '["0001-shared-step"]' ] || {
    echo "migrations: $result"; return 1; }
}

@test "two concurrent appends of different ids keep both in chain order" {
  [ -f "$RUNNER" ]
  local dir_a="$TEST_ROOT/step-two" dir_b="$TEST_ROOT/step-one"
  local root="$TEST_ROOT/different-root" state="$TEST_ROOT/different-state.json"
  # Writer A records the later filename first; writer B waits for it before
  # recording the earlier one. The merged log must still be chain order.
  make_barrier_step "$dir_a" step-two
  make_barrier_step "$dir_b" step-one
  mkdir -p "$root"
  seed_state "$state" project opencode repo 1.0.0
  local result
  result="$(run_concurrent_runners "$state" "$root" "$dir_a" "$dir_b" \
    "0001-step-two")" || { echo "concurrent different-id appends failed"; return 1; }
  [ "$result" = '["0001-step-one","0001-step-two"]' ] || {
    echo "migrations: $result"; return 1; }
}

@test "a mixed concurrent append merges to a unique chain-ordered log" {
  [ -f "$RUNNER" ]
  local state="$TEST_ROOT/mixed-state.json"
  seed_state "$state" project opencode repo 1.0.0
  env RIG_MIG_RUNNER="$RUNNER" RIG_MIG_STATE="$state" python3 - <<'PY'
import importlib.util
import json
import os

runner = os.environ["RIG_MIG_RUNNER"]
state = os.environ["RIG_MIG_STATE"]
spec = importlib.util.spec_from_file_location("rig_migrations", runner)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
state_module = module.load_state_module()
with open(state, encoding="utf-8") as handle:
    base = json.load(handle)

# Concurrent writer already recorded 0003; our loaded view only knows 0001 and
# our step is 0002. The merged log must be unique chain order 0001,0002,0003.
current = dict(base)
current["migrations"] = ["0001-step-one", "0003-step-three"]
loaded = dict(base)
loaded["migrations"] = ["0001-step-one"]
state_module.atomic_write(state, state_module.canonical_bytes(current))
merged = module.write_migrations(
    state_module, state, loaded, ["0001-step-one"],
    ["0001-step-one", "0002-step-two"], [])
assert merged == ["0001-step-one", "0002-step-two", "0003-step-three"], merged
with open(state, encoding="utf-8") as handle:
    assert json.load(handle)["migrations"] == merged

# A duplicate of a concurrently recorded step also collapses without reorder.
current["migrations"] = ["0001-step-one", "0002-step-two", "0003-step-three"]
loaded["migrations"] = ["0001-step-one", "0002-step-two"]
state_module.atomic_write(state, state_module.canonical_bytes(current))
merged = module.write_migrations(
    state_module, state, loaded, ["0001-step-one", "0002-step-two"],
    ["0001-step-one", "0002-step-two", "0003-step-three"], [])
assert merged == ["0001-step-one", "0002-step-two", "0003-step-three"], merged
PY
}

@test "the migration append lock covers read, merge, and write" {
  [ -f "$RUNNER" ]
  local state="$TEST_ROOT/locked-state.json"
  seed_state "$state" project opencode repo 1.0.0
  env RIG_MIG_RUNNER="$RUNNER" RIG_MIG_STATE="$state" python3 - <<'PY'
import importlib.util
import os
import threading
import time

runner = os.environ["RIG_MIG_RUNNER"]
state = os.environ["RIG_MIG_STATE"]
spec = importlib.util.spec_from_file_location("rig_migrations", runner)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
state_module = module.load_state_module()
with open(state, encoding="utf-8") as handle:
    initial = __import__("json").load(handle)
real_read = state_module.read_existing
guard = threading.Lock()
active = [0]
max_active = [0]


def slow_read(path):
    with guard:
        active[0] += 1
        max_active[0] = max(max_active[0], active[0])
    time.sleep(0.15)
    try:
        return real_read(path)
    finally:
        with guard:
            active[0] -= 1


state_module.read_existing = slow_read
barrier = threading.Barrier(2)
errors = []


def writer(step_id):
    try:
        document = dict(initial)
        barrier.wait(timeout=10)
        module.write_migrations(
            state_module, state, document, [], [step_id], [])
    except Exception as exc:  # surfaced below
        errors.append(exc)


threads = [threading.Thread(target=writer, args=(step_id,))
           for step_id in ("0001-step-a", "0001-step-b")]
for thread in threads:
    thread.start()
for thread in threads:
    thread.join(timeout=20)
assert not errors, errors
assert max_active[0] == 1, max_active
with open(state, encoding="utf-8") as handle:
    recorded = __import__("json").load(handle)["migrations"]
assert recorded == ["0001-step-a", "0001-step-b"], recorded
PY
}

@test "the pre-split brain step is provider-neutral across claude and codex and skips the project layer" {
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

  # A project layer never sees the global-brain step, even when its own
  # user-owned CLAUDE.md is byte-equal to the pre-split global core.
  cp "$OLD_BRAIN" "$TEST_ROOT/project/CLAUDE.md"
  run python3 "$RUNNER" apply --state "$project_rig/.rig-state.json" \
    --root "$TEST_ROOT/project" --migrations-dir "$MIGRATIONS_DIR" \
    --from 1.32.1 --to 1.33.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  JSON_OUTPUT="$output" python3 - <<'PY'
import json
import os

result = json.loads(os.environ["JSON_OUTPUT"])
assert result["applied"] == [], result
assert result["steps"] == [], result
PY
  cmp -s "$TEST_ROOT/project/CLAUDE.md" "$OLD_BRAIN" || {
    echo "a project brain was rewritten by the global step"; return 1
  }
  [ ! -e "$TEST_ROOT/project/CLAUDE.md.rig-new" ]
  assert_state_migrations "$project_rig/.rig-state.json" '[]'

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

@test "a symlinked global brain is skipped, not a chain halt" {
  [ -f "$RUNNER" ]
  local root="$TEST_ROOT/claude"
  mkdir -p "$root"
  seed_state "$root/.rig-state.json" global claude - 1.32.1
  cp "$OLD_BRAIN" "$TEST_ROOT/dotfiles-CLAUDE.md"
  ln -s "$TEST_ROOT/dotfiles-CLAUDE.md" "$root/CLAUDE.md"

  run python3 "$RUNNER" apply --state "$root/.rig-state.json" --root "$root" \
    --migrations-dir "$MIGRATIONS_DIR" --from 1.32.1 --to 1.33.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  JSON_OUTPUT="$output" python3 - <<'PY'
import json
import os

result = json.loads(os.environ["JSON_OUTPUT"])
assert [step["status"] for step in result["steps"]] == ["skipped"], result
assert "symlink" in result["steps"][0]["reason"], result
PY
  [ -L "$root/CLAUDE.md" ]
  cmp -s "$TEST_ROOT/dotfiles-CLAUDE.md" "$OLD_BRAIN" || {
    echo "the symlink target was modified"; return 1
  }
  [ ! -e "$root/CLAUDE.md.rig-new" ]
  assert_state_migrations "$root/.rig-state.json" \
    '["0001-pre-split-global-brain"]'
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
  assert_state_migrations "$root/.rig-state.json" \
    '["0001-pre-split-global-brain"]'

  cp "$root/CLAUDE.md.rig-new" "$TEST_ROOT/sidecar.first"
  run python3 "$RUNNER" apply --state "$root/.rig-state.json" --root "$root" \
    --migrations-dir "$MIGRATIONS_DIR" --from 1.32.1 --to 1.33.0 --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  cmp -s "$root/CLAUDE.md.rig-new" "$TEST_ROOT/sidecar.first"
  cmp -s "$root/CLAUDE.md" "$TEST_ROOT/brain.customized"
  assert_state_migrations "$root/.rig-state.json" \
    '["0001-pre-split-global-brain"]'
}

# ── CLI surface: rig upgrade migrations (read-only) ──────────────────────────
# The chain must be reachable from the supported CLI, not only by calling the
# Python module by path. These tests copy the shipped bin/rig into a throwaway
# project whose layer state is this runner's own, and point the CLI at this
# checkout as the installer source.

# make_cli_case DIR INSTALLED_VERSION [STATE_VERSION]
# A minimal project carrying the shipped CLI, .rig/VERSION (the installed
# version stamp) and a #924 state record. STATE_VERSION defaults to this
# checkout's VERSION, which is the post-run value #924 writes.
make_cli_case() {
  local dir="$1" installed="$2" state_version="${3:-$(cat "$REPO_ROOT/VERSION")}"
  mkdir -p "$dir/bin" "$dir/.rig/memory"
  cp "$REPO_ROOT/templates/project/bin/rig" "$dir/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$dir/bin/rig-path.py"
  chmod +x "$dir/bin/rig"
  printf '%s\n' "$installed" > "$dir/.rig/VERSION"
  seed_state "$dir/.rig/.rig-state.json" project opencode repo "$state_version"
}

cli_field() { # JSON PYTHON_EXPRESSION
  RIG_JSON="$1" RIG_EXPR="$2" python3 - <<'PY'
import json
import os

document = json.loads(os.environ["RIG_JSON"])
print(eval(os.environ["RIG_EXPR"], {"document": document, "json": json}))
PY
}

@test "rig upgrade migrations reports the record and pending chain read-only" {
  local case_dir="$TEST_ROOT/project"
  make_cli_case "$case_dir" 1.32.0
  # A project brain the pre-split step does not recognise: the decision is
  # apply, so the layer has real pending work rather than a skip.
  printf '# project brain\n' > "$case_dir/CLAUDE.md"
  cp "$case_dir/.rig/.rig-state.json" "$TEST_ROOT/state.seeded"

  run env RIG_INSTALLER_SRC="$REPO_ROOT" "$case_dir/bin/rig" upgrade migrations --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  [ "$(cli_field "$output" 'document["ok"]')" = "True" ]
  [ "$(cli_field "$output" 'document["command"]')" = "upgrade-migrations" ]
  [ "$(cli_field "$output" 'document["target"]')" = "$(cat "$REPO_ROOT/VERSION")" ]
  [ "$(cli_field "$output" 'document["layers"][0]["layer"]')" = "project" ]
  # The project layer root is the project, not the directory holding .rig.
  [ "$(cli_field "$output" 'document["layers"][0]["root"]')" = "$(cd "$case_dir" && pwd -P)" ]
  # The range starts at the installed stamp, not the post-run value #924
  # recorded, so a step's FLOOR is checked against the version actually here.
  [ "$(cli_field "$output" 'document["layers"][0]["from"]')" = "1.32.0" ]
  [ "$(cli_field "$output" 'document["layers"][0]["recorded"]')" = "[]" ]
  # The pre-split step is global-only, so the project layer has no pending
  # work even with a project brain at the old version.
  [ "$(cli_field "$output" 'document["layers"][0]["pending"]')" = "[]" ]
  [ "$(cli_field "$output" 'document["layers"][0]["steps"]')" = "[]" ]
  [ "$(cli_field "$output" 'document["layers"][0]["blocked"]')" = "False" ]

  # The global layer still reports the step as pending.
  local global="$TEST_ROOT/claude"
  mkdir -p "$global"
  seed_state "$global/.rig-state.json" global claude - 1.32.0
  cp "$OLD_BRAIN" "$global/CLAUDE.md"
  run env RIG_INSTALLER_SRC="$REPO_ROOT" CLAUDE_CONFIG_DIR="$global" \
    CODEX_HOME="$TEST_ROOT/codex" "$case_dir/bin/rig" upgrade migrations \
    --layer all --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cli_field "$output" 'document["layers"][1]["pending"]')" \
    = "['0001-pre-split-global-brain']" ]

  # Read-only: the state record is byte-identical and nothing was applied.
  cmp -s "$case_dir/.rig/.rig-state.json" "$TEST_ROOT/state.seeded" || {
    echo "the command rewrote the state record"; return 1
  }
  [ ! -e "$case_dir/CLAUDE.md.rig-new" ]
}

@test "rig upgrade migrations surfaces a step-level mismatch as blocked" {
  local case_dir="$TEST_ROOT/project" source="$TEST_ROOT/source"
  make_cli_case "$case_dir" 1.32.0
  mkdir -p "$source/installer/migrations"
  cp "$REPO_ROOT/installer/migrations.py" "$source/installer/migrations.py"
  cp "$REPO_ROOT/installer/rig-state.py" "$source/installer/rig-state.py"
  printf '1.40.0\n' > "$source/VERSION"
  cat > "$source/installer/migrations/0001-seeded-conflict.py" <<'PY'
ID = "0001-seeded-conflict"
INTRODUCED_IN = "1.33.0"
FLOOR = "1.16.0"


def precondition(context):
    return {"decision": "mismatch", "reason": "seeded conflict"}


def apply(context):
    raise AssertionError("a mismatch must never be applied")


def postcondition(context):
    return True
PY

  run env RIG_INSTALLER_SRC="$source" "$case_dir/bin/rig" upgrade migrations --json
  [ "$status" -eq 3 ] || { echo "$output"; return 1; }
  [ "$(cli_field "$output" 'document["ok"]')" = "False" ]
  [ "$(cli_field "$output" 'document["layers"][0]["blocked"]')" = "True" ]
  [ "$(cli_field "$output" 'document["layers"][0]["mismatched"]')" = "['0001-seeded-conflict']" ]
  [ "$(cli_field "$output" 'document["layers"][0]["pending"]')" = "[]" ]

  # --from overrides the installed stamp, which is what the FLOOR check reads.
  run env RIG_INSTALLER_SRC="$source" "$case_dir/bin/rig" upgrade migrations \
    --from 1.20.0 --json
  [ "$status" -eq 3 ] || { echo "$output"; return 1; }
  [ "$(cli_field "$output" 'document["layers"][0]["from"]')" = "1.20.0" ]
}

@test "rig upgrade migrations reports a recorded step as current" {
  local case_dir="$TEST_ROOT/project"
  make_cli_case "$case_dir" 1.34.0 1.33.0
  seed_state "$case_dir/.rig/.rig-state.json" project opencode repo 1.33.0 \
    '["0001-pre-split-global-brain"]'

  run env RIG_INSTALLER_SRC="$REPO_ROOT" "$case_dir/bin/rig" upgrade migrations --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cli_field "$output" 'document["layers"][0]["recorded"]')" = "['0001-pre-split-global-brain']" ]
  [ "$(cli_field "$output" 'document["layers"][0]["pending"]')" = "[]" ]

  run env RIG_INSTALLER_SRC="$REPO_ROOT" "$case_dir/bin/rig" upgrade migrations
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"0001-pre-split-global-brain"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"pending"* ]] || { echo "$output"; return 1; }
}

@test "rig upgrade migrations fails closed on a record from a newer installer" {
  local case_dir="$TEST_ROOT/project"
  make_cli_case "$case_dir" 1.32.0
  seed_state "$case_dir/.rig/.rig-state.json" project opencode repo 1.32.0 \
    '["0009-future-step"]'
  cp "$case_dir/.rig/.rig-state.json" "$TEST_ROOT/state.seeded"

  run env RIG_INSTALLER_SRC="$REPO_ROOT" "$case_dir/bin/rig" upgrade migrations --json
  [ "$status" -eq 3 ] || { echo "$output"; return 1; }
  [ "$(cli_field "$output" 'document["ok"]')" = "False" ]
  [ "$(cli_field "$output" 'document["layers"][0]["blocked"]')" = "True" ]
  [ "$(cli_field "$output" 'document["layers"][0]["error"]["code"]')" = "state-from-newer-installer" ]
  [[ "$output" == *"0009-future-step"* ]] || { echo "$output"; return 1; }
  cmp -s "$case_dir/.rig/.rig-state.json" "$TEST_ROOT/state.seeded" || {
    echo "a refused report rewrote the state record"; return 1
  }
}

@test "rig upgrade migrations includes global layers only with --layer all" {
  local case_dir="$TEST_ROOT/project" global="$TEST_ROOT/claude"
  make_cli_case "$case_dir" 1.32.0
  mkdir -p "$global"
  seed_state "$global/.rig-state.json" global claude - 1.32.0

  run env RIG_INSTALLER_SRC="$REPO_ROOT" CLAUDE_CONFIG_DIR="$global" \
    CODEX_HOME="$TEST_ROOT/codex" "$case_dir/bin/rig" upgrade migrations --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cli_field "$output" 'len(document["layers"])')" = "1" ]

  run env RIG_INSTALLER_SRC="$REPO_ROOT" CLAUDE_CONFIG_DIR="$global" \
    CODEX_HOME="$TEST_ROOT/codex" "$case_dir/bin/rig" upgrade migrations --layer all --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cli_field "$output" 'len(document["layers"])')" = "2" ]
  [ "$(cli_field "$output" '[row["layer"] for row in document["layers"]]')" = "['project', 'global:claude']" ]
  [ "$(cli_field "$output" 'document["layers"][1]["from"]')" = "1.32.0" ]
}

@test "rig upgrade migrations resolves the Codex global layer at ~/.agents" {
  local case_dir="$TEST_ROOT/project" home="$TEST_ROOT/home"
  make_cli_case "$case_dir" 1.32.0
  mkdir -p "$home/.agents" "$home/.claude"
  seed_state "$home/.agents/.rig-state.json" global codex - 1.32.0
  seed_state "$home/.claude/.rig-state.json" global claude - 1.32.0

  # CODEX_HOME is deliberately unset: the installer writes the Codex global
  # layer under ~/.agents, not the ~/.codex instruction root. Looking at
  # ~/.codex here would silently omit the layer while still reporting success.
  run env -u CODEX_HOME -u CLAUDE_CONFIG_DIR HOME="$home" \
    RIG_INSTALLER_SRC="$REPO_ROOT" "$case_dir/bin/rig" upgrade migrations --layer all --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cli_field "$output" '[row["layer"] for row in document["layers"]]')" \
    = "['project', 'global:claude', 'global:codex']" ]
  [ "$(cli_field "$output" 'document["layers"][2]["root"]')" \
    = "$(cd "$home/.agents" && pwd -P)" ]
}

@test "rig upgrade migrations refuses with 69 when there is no layer state" {
  local case_dir="$TEST_ROOT/project"
  make_cli_case "$case_dir" 1.32.0
  rm -f "$case_dir/.rig/.rig-state.json"

  run env RIG_INSTALLER_SRC="$REPO_ROOT" "$case_dir/bin/rig" upgrade migrations --json
  [ "$status" -eq 69 ] || { echo "$output"; return 1; }
  [ "$(cli_field "$output" 'document["ok"]')" = "False" ]
  [[ "$output" == *"no layer state"* ]] || { echo "$output"; return 1; }

  run env RIG_INSTALLER_SRC="$TEST_ROOT/missing" "$case_dir/bin/rig" upgrade migrations --json
  [ "$status" -eq 69 ] || { echo "$output"; return 1; }
  [[ "$output" == *"RIG_INSTALLER_SRC"* ]] || { echo "$output"; return 1; }
}

@test "rig upgrade migrations validates arguments and documents itself" {
  local case_dir="$TEST_ROOT/project"
  make_cli_case "$case_dir" 1.32.0

  run env RIG_INSTALLER_SRC="$REPO_ROOT" "$case_dir/bin/rig" upgrade migrations --layer nope
  [ "$status" -eq 64 ] || { echo "$output"; return 1; }
  # Distinguish argument validation from the pre-change tree, which exits 64
  # too but only because the verb did not exist.
  [[ "$output" == *"--layer must be project or all"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"unexpected upgrade subcommand"* ]] || { echo "$output"; return 1; }

  run env RIG_INSTALLER_SRC="$REPO_ROOT" "$case_dir/bin/rig" upgrade migrations --from
  [ "$status" -eq 64 ] || { echo "$output"; return 1; }
  [[ "$output" == *"--from requires a value"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"unexpected upgrade subcommand"* ]] || { echo "$output"; return 1; }

  run env RIG_INSTALLER_SRC="$REPO_ROOT" "$case_dir/bin/rig" upgrade migrations extra
  [ "$status" -eq 64 ] || { echo "$output"; return 1; }
  [[ "$output" == *"unexpected argument: extra"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"unexpected upgrade subcommand"* ]] || { echo "$output"; return 1; }

  run "$case_dir/bin/rig" upgrade migrations --help
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "${lines[0]}" == "Usage: rig upgrade migrations"* ]] || { echo "$output"; return 1; }
}

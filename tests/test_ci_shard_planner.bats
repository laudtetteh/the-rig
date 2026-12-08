#!/usr/bin/env bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
PLANNER="$REPO_ROOT/tests/plan-ci-shards.py"
WORKFLOW="$REPO_ROOT/.github/workflows/ci.yml"

# Single source of truth for the count: the workflow's env block. These tests
# used to hardcode 12, so bumping SHARD_COUNT in ci.yml left the suite
# planning a different matrix than CI ran — that is how a shard planned at
# 774s shipped at 22 minutes (#991). Read the workflow instead of repeating it.
SHARD_COUNT="$(sed -n 's/^  SHARD_COUNT:[[:space:]]*//p' "$WORKFLOW" | tr -dc '0-9')"

@test "the workflow declares a numeric shard count for the planner" {
  case "$SHARD_COUNT" in
    '' | *[!0-9]*)
      echo "could not read SHARD_COUNT from $WORKFLOW: '$SHARD_COUNT'"
      return 1
      ;;
  esac
  [ "$SHARD_COUNT" -gt 0 ]
}

# A missing concurrency block is invisible: the workflow still passes, it just
# races every push against the others for a 20-slot pool (#991). Assert the two
# properties that fix costs, and keep them from being deleted as noise. Read the
# keys' own lines, not the block: the comment above them names github.ref too,
# so a block-wide match would pass even if the group silently keyed on a SHA.
@test "the workflow cancels superseded runs, keyed per ref" {
  local group cancel
  group="$(grep -E '^  group: ' "$WORKFLOW" || true)"
  cancel="$(grep -E '^  cancel-in-progress: ' "$WORKFLOW" || true)"

  [ -n "$group" ] || {
    echo "workflow has no concurrency group, so every push queues a full matrix"
    return 1
  }
  case "$group" in
    *'${{ github.ref }}'*) ;;
    *)
      echo "concurrency group is not keyed on github.ref: $group"
      return 1
      ;;
  esac
  case "$cancel" in
    *'cancel-in-progress: true'*) ;;
    *)
      echo "concurrency does not cancel superseded runs: ${cancel:-<missing>}"
      return 1
      ;;
  esac
}

# The tests above plan their own matrix from SHARD_COUNT, so they stay green
# even if ci.yml hardcodes a literal and runs something else entirely. That is
# the same divergence this file just stopped committing internally (#991), one
# layer up: assert the workflow actually hands SHARD_COUNT to both invocations.
@test "the workflow passes SHARD_COUNT to both planner invocations" {
  local invocations hardcoded lineno step

  # Literal check first: a hardcoded 12 also drops the count below two, and the
  # literal message names the offending step.
  hardcoded="$(grep -nE 'plan-ci-shards\.py.*--shards[[:space:]]+[0-9]' "$WORKFLOW" || true)"
  if [ -n "$hardcoded" ]; then
    while IFS=: read -r lineno _; do
      step="$(awk -v n="$lineno" \
        'NR <= n && /^      - name: / { sub(/^      - name: /, ""); s = $0 } END { print s }' \
        "$WORKFLOW")"
      echo "ci.yml hardcodes a shard count in the step \"$step\" ($WORKFLOW:$lineno); pass \"\$SHARD_COUNT\" instead"
    done <<< "$hardcoded"
    return 1
  fi

  invocations="$(grep -cF 'plan-ci-shards.py --shards "$SHARD_COUNT"' "$WORKFLOW" || true)"
  if [ "$invocations" -ne 2 ]; then
    echo "ci.yml must pass \"\$SHARD_COUNT\" to the planner twice (plan-shards and test-shard-coverage), found $invocations:"
    grep -nF 'plan-ci-shards.py' "$WORKFLOW" || true
    return 1
  fi
}

@test "weighted CI shard planner assigns every Bats file exactly once" {
  run python3 "$PLANNER" --weights "$REPO_ROOT/tests/.ci-shard-weights.json" --shards "$SHARD_COUNT"
  [ "$status" -eq 0 ]

  SHARD_COUNT="$SHARD_COUNT" JSON_OUTPUT="$output" python3 - "$REPO_ROOT" <<'PYEOF'
import glob
import json
import os
import sys

repo = sys.argv[1]
doc = json.loads(os.environ["JSON_OUTPUT"])
expected = sorted(os.path.relpath(path, repo) for path in glob.glob(os.path.join(repo, "tests/*.bats")))
actual = sorted(path for shard in doc["include"] for path in shard["files"].split())
assert actual == expected
assert len(doc["include"]) == int(os.environ["SHARD_COUNT"])
PYEOF
}

@test "weighted CI shard planner refuses unweighted Bats files" {
  local weights="$BATS_TEST_TMPDIR/weights.json"
  python3 - "$REPO_ROOT/tests/.ci-shard-weights.json" "$weights" <<'PYEOF'
import json
import sys

source, target = sys.argv[1:3]
data = json.load(open(source))
data.pop("tests/test_ci_shard_planner.bats", None)
with open(target, "w") as handle:
    json.dump(data, handle)
PYEOF

  run python3 "$PLANNER" --weights "$weights" --shards "$SHARD_COUNT"
  [ "$status" -eq 1 ]
  case "$output" in *"missing_weights"*) ;; *) return 1 ;; esac
  case "$output" in *"tests/test_ci_shard_planner.bats"*) ;; *) return 1 ;; esac
}

@test "weighted CI shard planner separates the heaviest measured files" {
  run python3 "$PLANNER" --weights "$REPO_ROOT/tests/.ci-shard-weights.json" --shards "$SHARD_COUNT"
  [ "$status" -eq 0 ]

  JSON_OUTPUT="$output" python3 - "$REPO_ROOT" <<'PYEOF'
import json
import os
import sys

doc = json.loads(os.environ["JSON_OUTPUT"])
owner = {}
for shard in doc["include"]:
    for path in shard["files"].split():
        owner[path] = shard["shard"]

# Derive the heaviest files from the weights file rather than hard-coding
# them. A fixed list goes stale the moment the weight table changes — which
# it did when the upgrade suites were measured properly — and then fails for
# a reason that has nothing to do with the planner's behaviour.
weights = json.load(open(os.path.join(sys.argv[1], "tests/.ci-shard-weights.json")))
# Keys beginning with "_" are metadata (_default, _method), not weights. The
# planner skips them; this inline reader must too or the sort below compares
# a float against a string.
weights = {path: value for path, value in weights.items() if not path.startswith("_")}
heavy = [path for path, _ in sorted(weights.items(), key=lambda kv: -kv[1])[:4]]
assert all(path in owner for path in heavy), [p for p in heavy if p not in owner]
assert len({owner[path] for path in heavy}) == len(heavy), {p: owner[p] for p in heavy}
PYEOF
}

# The cap stays at 15 minutes. Raising it would hide a drifted weight table
# rather than fix it (#991); the shard count in ci.yml is what absorbs the
# drift, and a single file that cannot fit is split at the test boundary.
@test "weighted CI shard plan keeps every shard under the 15-minute target" {
  run python3 "$PLANNER" --weights "$REPO_ROOT/tests/.ci-shard-weights.json" --shards "$SHARD_COUNT"
  [ "$status" -eq 0 ]

  JSON_OUTPUT="$output" python3 - <<'PYEOF'
import json
import os

target_seconds = 15 * 60
doc = json.loads(os.environ["JSON_OUTPUT"])
over = [(shard["shard"], shard["weight"]) for shard in doc["include"] if shard["weight"] > target_seconds]
if over:
    raise SystemExit(f"shards over the {target_seconds}s wall-clock target: {over}")
PYEOF
}

@test "CI timing measurement assigns each TAP result to the preceding interval" {
  run python3 - "$REPO_ROOT/tests/measure-ci-timings.py" <<'PYEOF'
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("measure_ci_timings", sys.argv[1])
measure = importlib.util.module_from_spec(spec)
spec.loader.exec_module(measure)
measure.test_counts = lambda files: {"tests/a.bats": 2, "tests/b.bats": 1}

job = "bats test suite (shard 0, ~1m)\tRun tests\t"
events = [
    ("00", "1..3"),
    ("10", "ok 1 first"),
    ("30", "ok 2 second"),
    ("35", "ok 3 third"),
    ("50", "##[endgroup]"),
]
log = "\n".join(f"{job}2026-12-08T00:00:{second}.000000Z {event}" for second, event in events)
matrix = [{"shard": 0, "files": "tests/a.bats tests/b.bats"}]
durations = measure.file_seconds(log, matrix)
assert durations == {"tests/a.bats": [30.0], "tests/b.bats": [5.0]}, durations
PYEOF
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

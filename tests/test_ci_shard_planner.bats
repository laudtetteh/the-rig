#!/usr/bin/env bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
PLANNER="$REPO_ROOT/tests/plan-ci-shards.py"
MEASURER="$REPO_ROOT/tests/measure-ci-timings.py"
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

# #1060: PR checks cover that PR's head, not the tree produced when another
# green PR merges first — #1046 and #1040 combined into a red main that neither
# run tested. Assert the workflow is wired to run the same gates on a
# merge-queue candidate, and that nothing in it can shrink that candidate to
# the PR diff or skip it by event name.
@test "ci.yml runs the complete matrix for merge-queue candidates" {
  python3 - "$REPO_ROOT" "$SHARD_COUNT" <<'PY'
import glob
import json
import os
import pathlib
import re
import subprocess
import sys

repo = pathlib.Path(sys.argv[1])
shard_count = sys.argv[2]
workflow = (repo / ".github/workflows/ci.yml").read_text()

# Triggers: merge_group on main, with no changed-files filter. A path filter
# would let a queue candidate skip the job that catches a cross-PR break.
on_block = workflow.split("\non:", 1)[1].split("\nconcurrency:", 1)[0]
assert re.search(r"(?m)^  merge_group:$", on_block), (
    "ci.yml has no merge_group trigger, so the queue never tests the combined tree"
)
merge_group = on_block.split("  merge_group:", 1)[1]
assert re.search(r"(?m)^    branches: \[main\]$", merge_group), merge_group
assert not re.search(r"(?m)^    paths(-ignore)?:", on_block), (
    "a paths filter on the CI triggers skips jobs for changes it does not list"
)
for event in ("push", "pull_request", "merge_group"):
    assert re.search(rf"(?m)^  {event}:$", on_block), event

# No job-level `if:` may branch on the event or on pull_request fields: either
# would silently skip a job for merge_group, where pull_request is absent.
guards = re.findall(r"(?m)^    if:.*$", workflow)
bad = [g for g in guards if "github.event" in g]
assert not bad, f"job-level if gates on the event, skipping merge_group: {bad}"

# The planner takes no changed-files input: the queue candidate gets the same
# complete inventory as a PR, not a diff-derived subset. Prove it is
# event-independent by planning with and without a merge_group environment.
planner = [sys.executable, str(repo / "tests/plan-ci-shards.py"), "--shards", shard_count]
base_env = {k: v for k, v in os.environ.items() if not k.startswith("GITHUB_")}
plain = subprocess.run(planner, cwd=repo, env=base_env, capture_output=True, text=True)
assert plain.returncode == 0, plain.stderr
queue_env = dict(
    base_env,
    GITHUB_EVENT_NAME="merge_group",
    GITHUB_BASE_REF="main",
    GITHUB_SHA="0" * 40,
    GITHUB_REF="refs/heads/gh-readonly-queue/main/pr-1060-" + "0" * 40,
)
queued = subprocess.run(planner, cwd=repo, env=queue_env, capture_output=True, text=True)
assert queued.returncode == 0, queued.stderr
assert json.loads(plain.stdout) == json.loads(queued.stdout), (
    "the planner produces a different matrix for a merge-queue candidate"
)
matrix = json.loads(plain.stdout)
expected = sorted(
    os.path.relpath(path, repo) for path in glob.glob(str(repo / "tests/*.bats"))
)
actual = sorted(path for shard in matrix["include"] for path in shard["files"].split())
assert actual == expected, "a merge-queue candidate would not run every Bats file"
assert len(matrix["include"]) == int(shard_count), len(matrix["include"])
PY
}

# The review-label gate reads labels from a pull request. A merge-queue
# candidate is a merge commit with no pull_request payload, so the gate must
# not be scheduled for one — it would fail on the missing event (or, worse, be
# silently skipped while pretending to gate the queue).
@test "the review-label gate is not scheduled for merge-queue candidates" {
  python3 - "$REPO_ROOT/.github/workflows/review-label.yml" <<'PY'
import pathlib
import re
import sys

text = pathlib.Path(sys.argv[1]).read_text()
on_block = text.split("\non:", 1)[1].split("\nconcurrency:", 1)[0]
triggers = re.findall(r"(?m)^  ([a-z_]+):$", on_block)
assert triggers == ["pull_request"], triggers
assert "merge_group" in text, "the file does not record the merge_group decision"
PY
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

sys.path.insert(0, os.path.join(sys.argv[1], "tests"))
from ci_shard_weights import load_weights

doc = json.loads(os.environ["JSON_OUTPUT"])
owner = {}
for shard in doc["include"]:
    for path in shard["files"].split():
        owner[path] = shard["shard"]

# Derive the heaviest files from the weights file rather than hard-coding
# them. A fixed list goes stale the moment the weight table changes — which
# it did when the upgrade suites were measured properly — and then fails for
# a reason that has nothing to do with the planner's behaviour.
_, weights = load_weights(os.path.join(sys.argv[1], "tests/.ci-shard-weights.json"))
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
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(sys.argv[1]).parent))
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

@test "CI shard planner applies per-file overrides and rejects invalid rows" {
  local fixture="$BATS_TEST_TMPDIR/fixture"
  mkdir -p "$fixture/tests/.ci-shard-weights.d"
  printf '@test "a" { true; }\n' > "$fixture/tests/a.bats"
  printf '@test "b" { true; }\n' > "$fixture/tests/b.bats"
  printf '{"_default":5,"tests/a.bats":10,"tests/b.bats":5}\n' \
    > "$fixture/tests/.ci-shard-weights.json"
  cat > "$fixture/tests/.ci-shard-weights.d/a.bats.json" <<'JSON'
{"file":"tests/a.bats","measurements":[{"seconds":20,"sources":{"analysis_head":"abc","run_ids":["1"],"log_files":[]}}]}
JSON

  run bash -c 'cd "$1" && python3 "$2" --shards 1' _ "$fixture" "$PLANNER"
  [ "$status" -eq 0 ]
  JSON_OUTPUT="$output" python3 - <<'PY'
import json, os
matrix = json.loads(os.environ["JSON_OUTPUT"])
assert matrix["include"][0]["weight"] == 25.0, matrix
PY

  printf '{"file":"tests/a.bats","measurements":[{"seconds":-1,"sources":{"analysis_head":"abc","run_ids":["1"]}}]}\n' \
    > "$fixture/tests/.ci-shard-weights.d/a.bats.json"
  run bash -c 'cd "$1" && python3 "$2" --shards 1' _ "$fixture" "$PLANNER"
  [ "$status" -eq 1 ]
  [[ "$output" == *"positive finite number"* ]] || return 1

  printf '{"file":"tests/b.bats","measurements":[{"seconds":20,"sources":{"analysis_head":"abc","run_ids":["1"]}}]}\n' \
    > "$fixture/tests/.ci-shard-weights.d/a.bats.json"
  run bash -c 'cd "$1" && python3 "$2" --shards 1' _ "$fixture" "$PLANNER"
  [ "$status" -eq 1 ]
  [[ "$output" == *"override filename does not match file"* ]] || return 1
}

@test "CI timing writer appends sourced per-file rows without changing the baseline" {
  local fixture="$BATS_TEST_TMPDIR/fixture"
  mkdir -p "$fixture/tests"
  git -C "$fixture" init -q
  git -C "$fixture" config user.email test@example.com
  git -C "$fixture" config user.name Test
  git -C "$fixture" commit -q --allow-empty -m init
  printf '@test "first" { true; }\n@test "second" { true; }\n' > "$fixture/tests/a.bats"
  printf '@test "third" { true; }\n' > "$fixture/tests/b.bats"
  printf '{"_default":5,"tests/a.bats":9,"tests/b.bats":5}\n' \
    > "$fixture/tests/.ci-shard-weights.json"
  printf '{"include":[{"shard":0,"files":"tests/a.bats tests/b.bats"}]}\n' > "$fixture/matrix.json"
  python3 - "$fixture" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
job = "bats test suite (shard 0, ~1m)\tRun tests\t"
for label, first, last in (("one", 10, 30), ("two", 20, 40)):
    rows = [(0, "1..3"), (first, "ok 1 first"),
            (last, "ok 2 second"), (last + 5, "ok 3 third")]
    (root / f"{label}.log").write_text("\n".join(
        f"{job}2026-12-08T00:00:{second:02d}.000000Z {event}"
        for second, event in rows
    ))
PY

  run python3 "$MEASURER" --repo "$fixture" --shards 1 --matrix "$fixture/matrix.json" \
    --log "$fixture/one.log" --write-weights
  [ "$status" -eq 1 ]
  [[ "$output" == *"requires at least one --file"* ]] || return 1
  [ ! -e "$fixture/tests/.ci-shard-weights.d" ]

  run python3 "$MEASURER" --repo "$fixture" --shards 1 --matrix "$fixture/matrix.json" \
    --log "$fixture/one.log" --file tests/a.bats --write-weights
  [ "$status" -eq 0 ]
  run python3 "$MEASURER" --repo "$fixture" --shards 1 --matrix "$fixture/matrix.json" \
    --log "$fixture/one.log" --file tests/a.bats --write-weights
  [ "$status" -eq 0 ]
  [[ "$output" == *"already recorded"* ]] || return 1
  run python3 "$MEASURER" --repo "$fixture" --shards 1 --matrix "$fixture/matrix.json" \
    --log "$fixture/two.log" --file tests/a.bats --write-weights
  [ "$status" -eq 0 ]
  python3 - "$fixture" <<'PY'
import json, pathlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
assert json.loads((root / "tests/.ci-shard-weights.json").read_text())["tests/a.bats"] == 9
row = json.loads((root / "tests/.ci-shard-weights.d/a.bats.json").read_text())
assert row["file"] == "tests/a.bats", row
assert not (root / "tests/.ci-shard-weights.d/b.bats.json").exists()
assert [item["seconds"] for item in row["measurements"]] == [30.0, 40.0], row
assert [item["sources"]["log_files"] for item in row["measurements"]] == [["one.log"], ["two.log"]], row
head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
assert all(item["sources"]["analysis_head"] == head for item in row["measurements"]), row
PY
  run bash -c 'cd "$1" && python3 "$2" --shards 1' _ "$fixture" "$PLANNER"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"weight":45.0'* ]] || return 1
}

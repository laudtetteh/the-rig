#!/usr/bin/env bats
#
# tests/test_reproducibility_matrix.bats — structural checks for the
# reproducibility matrix (issue #928).
#
# Run with: bats tests/test_reproducibility_matrix.bats
#
# The matrix itself runs in .github/workflows/reproducibility.yml, driven by
# tests/repro-matrix-cases.json. This file does not run an installer: it proves
# the workflow and its plan cannot degrade into a green no-op. Every structural
# assertion below is paired with a seeded negative — the checker is run against
# a deliberately broken copy and must reject it — because a checker that always
# returns success is exactly the failure mode the matrix exists to catch.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
WORKFLOW="$REPO_ROOT/.github/workflows/reproducibility.yml"
PLAN="$REPO_ROOT/tests/repro-matrix-cases.json"
VALIDATOR="$REPO_ROOT/tests/repro-matrix-plan.py"
DOC="$REPO_ROOT/docs/upgrade-reproducibility-matrix.md"
RELEASE_DOC="$REPO_ROOT/docs/release-verification.md"

# Structural checker over a workflow/plan pair. Prints "ok: ..." or the
# problems, and exits non-zero. Kept as one function so the seeded tests can
# point it at a mutated copy.
check_structure() {
  python3 - "$1" "$2" <<'PY'
import importlib.util
import json
import os
import pathlib
import re
import sys

workflow_path, plan_path = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
workflow = workflow_path.read_text()
problems = []


def need(condition, message):
    if not condition:
        problems.append(message)


def job_block(name):
    # A job body runs from '  <name>:' to the next two-space key at column 0-2.
    match = re.search(rf"(?ms)^  {re.escape(name)}:\n(.*?)(?=^  [A-Za-z0-9_-]+:\n|\Z)", workflow)
    return match.group(1) if match else ""


def on_block():
    match = re.search(r"(?ms)^on:\n(.*?)^(?=[A-Za-z][A-Za-z0-9_-]*:)", workflow)
    return match.group(1) if match else ""


triggers = on_block()
need(triggers, "workflow has no top-level 'on:' trigger block")
need(re.search(r"(?m)^  workflow_dispatch:", triggers), "workflow is not manually dispatchable")
need(re.search(r"(?m)^  schedule:", triggers), "workflow has no nightly schedule")
need(re.search(r"(?m)^    - cron: '[^']+'", triggers), "schedule carries no cron expression")
need(
    not re.search(r"(?m)^  pull_request:", triggers),
    "workflow runs on pull_request; this matrix must not be a PR gate",
)

plan_job = job_block("plan")
repro_job = job_block("reproduce")
need(plan_job, "workflow has no 'plan' job")
need(repro_job, "workflow has no 'reproduce' job")

need(
    "tests/repro-matrix-plan.py" in plan_job,
    "plan job does not validate the case plan",
)
need(
    "--matrix" in plan_job and "GITHUB_OUTPUT" in plan_job,
    "plan job does not emit the matrix from the case plan",
)
need(
    "fromJson(needs.plan.outputs.matrix)" in repro_job,
    "reproduce job does not consume the emitted matrix",
)
for axis, key in (
    ("version", "VERSION_AXIS"),
    ("tracking", "TRACKING"),
    ("providers", "PROVIDERS"),
    ("class", "CLASS"),
):
    need(
        f"${{{{ matrix.{axis} }}}}" in repro_job,
        f"reproduce job does not pass the {axis} axis to the cell",
    )
    need(
        f"{key}: ${{{{ matrix.{axis} }}}}" in repro_job,
        f"reproduce job does not export {key} from the {axis} axis",
    )

# A4: the plan marks one case as a two-root pair and the cell must run it in
# both roots, then compare the normalized trees. Without either half the cell
# silently degrades to the single-root digest that already existed.
need(
    "ROOTS: ${{ matrix.roots }}" in repro_job,
    "reproduce job does not pass the plan's roots count to the cell",
)
need(
    "repro-matrix-path-pair.py" in repro_job,
    "the cell never compares two roots; A4 path independence is unproven",
)
need(
    "run_root \"b\"" in repro_job and "run_root \"a\"" in repro_job,
    "the cell does not execute the same case in two roots",
)
need(
    (pathlib.Path(workflow_path).parent.parent.parent / "tests/repro-matrix-path-pair.py").is_file(),
    "tests/repro-matrix-path-pair.py is missing",
)

timeout_line = re.search(r"(?m)^    timeout-minutes: (.+)$", repro_job)
need(timeout_line is not None, "reproduce job has no per-cell timeout")
if timeout_line is not None:
    timeout_value = timeout_line.group(1).strip()
    need(
        "matrix.roots" in timeout_value
        and "45" in timeout_value
        and "20" in timeout_value,
        "the cell timeout must scale the two-root A4 cell to 45 minutes "
        "while every single-root cell keeps its 20-minute budget",
    )
need("fail-fast: false" in repro_job, "reproduce job stops at the first failing cell")
need(
    "continue-on-error" not in workflow,
    "workflow uses continue-on-error, which erases the per-case signal",
)

# The cell must build its fixtures at run time, from the release tag, and run
# the real installer. A committed fixture tree would drift from the installer.
need(
    'git -C "$REPO" archive' in repro_job,
    "the cell does not archive the baseline release; fixtures must be built in the workflow",
)
need("--strategy merge" in repro_job, "the baseline install is not a fresh merge")
need("--strategy upgrade" in repro_job, "the cell never runs an upgrade")
need(
    'BASELINE_REF="HEAD"' in repro_job and "resolve_previous_tag" in repro_job,
    "the cell does not cover both the current and previous release baselines",
)

# The four assertions of the slice: convergence, preservation, bounded
# conflicts, rollback dry-run (and evidence not stageable).
need("RIG_UPGRADE_REVIEW_REQUIRED" in repro_job, "the cell never reads the review flag")
need("tree_digest" in repro_job and "cmp -s" in repro_job,
     "the cell never compares the tree across the second upgrade")
need('MARKER' in repro_job and "customization" in repro_job,
     "the cell never asserts the customization survived")
need("flagged1" in repro_job and "-le 1" in repro_job,
     "the cell does not bound the number of conflicting artifacts")
need("upgrade rollback --last --dry-run" in repro_job,
     "the cell never runs a rollback dry-run")
need("[.]rig-backup/" in repro_job and "diff --cached --name-only" in repro_job,
     "the cell never checks that run evidence is not stageable")

need(
    not (pathlib.Path(workflow_path).parent.parent.parent / "tests/repro-matrix").exists(),
    "a committed fixture directory exists; build fixtures in the workflow instead",
)

# ── Plan: axes, coverage, and honest exclusions ─────────────────────────────
if not plan_path.is_file():
    problems.append(f"case plan is missing: {plan_path}")
else:
    module_path = pathlib.Path(
        os.environ.get("REPRO_PLAN_MODULE", plan_path.parent / "repro-matrix-plan.py")
    )
    spec = importlib.util.spec_from_file_location("repro_matrix_plan", module_path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    document = json.loads(plan_path.read_text())
    try:
        summary = module.validate(document)
    except ValueError as exc:
        problems.append(f"case plan invalid: {exc}")
    else:
        need(
            set(summary["axes"]) == {"version", "tracking", "providers", "class"},
            "case plan does not declare all four dimensions",
        )
        expected = {
            "version": {"previous", "current"},
            "tracking": {"repo", "local", "external", "stealth"},
            "providers": {"claude", "codex", "opencode", "both", "all"},
            "class": {"pristine", "customized", "conflict"},
        }
        for axis, values in expected.items():
            need(
                set(summary["axes"][axis]) == values,
                f"{axis} dimension is not {sorted(values)}",
            )
        for axis in expected:
            for value in summary["axes"][axis]:
                covered = any(
                    case[axis] == value for case in document["cases"]
                )
                need(covered, f"no scheduled case covers {axis}={value}")
        cases = [tuple(case[name] for name in ("version", "tracking", "providers", "class"))
                 for case in document["cases"]]
        need(len(cases) >= 20, "the matrix schedules fewer than 20 cells")
        need(
            any(case.get("roots", 1) == 2 for case in document["cases"]),
            "no case is marked as a two-root A4 path pair",
        )
        need(
            summary["cells"] == len(cases) + summary["excluded"],
            "coverage arithmetic does not add up",
        )

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
print("ok")
PY
}

# Does the documentation name the workflow and draw the manual boundary?
docs_name_workflow() {
  local doc="$1"
  grep -q 'reproducibility\.yml' "$doc" \
    && grep -qi 'manual' "$doc"
}

@test "the reproducibility workflow exists and is well-formed YAML" {
  [ -f "$WORKFLOW" ]
  # Tabs are illegal for YAML indentation and are the usual hand-edit breakage.
  if grep -q "$(printf '\t')" "$WORKFLOW"; then
    echo "workflow contains a tab character"
    return 1
  fi
  python3 - "$WORKFLOW" <<'PP'
import pathlib, sys

seen = set()
for number, line in enumerate(pathlib.Path(sys.argv[1]).read_text().splitlines(), 1):
    if not line or line.startswith("#") or line[0] == " ":
        continue
    if ":" not in line:
        raise SystemExit(f"line {number} is not a top-level mapping entry: {line!r}")
    key = line.split(":", 1)[0]
    if key in seen:
        raise SystemExit(f"duplicate top-level key {key!r} on line {number}")
    seen.add(key)
if "jobs" not in seen:
    raise SystemExit("workflow has no top-level jobs key")
PP
  # PyYAML is present on the hosted runner image; when it is not, the checks
  # above still catch the breakages a hand edit produces, and GitHub itself
  # parses the workflow before dispatch.
  if python3 -c 'import yaml' 2>/dev/null; then
    python3 -c 'import yaml, sys; yaml.safe_load(open(sys.argv[1]))' "$WORKFLOW"
  fi
}

@test "the workflow is manual and nightly, never a pull-request gate" {
  run check_structure "$WORKFLOW" "$PLAN"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "the workflow is not listed as a required hosted check" {
  run python3 - "$RELEASE_DOC" <<'PY'
import pathlib, re, sys

doc = pathlib.Path(sys.argv[1]).read_text()
required = doc.split("## Required hosted checks", 1)[1].split("\n## ", 1)[0]
if "reproducibility" in required.lower():
    raise SystemExit("the repro matrix is listed among required checks")
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "each axis value is scheduled at least once (tracking and providers included)" {
  run python3 - "$PLAN" <<'PY'
import json, sys

document = json.load(open(sys.argv[1]))
axes = document["axes"]
for axis in ("tracking", "providers"):
    for value in axes[axis]:
        count = sum(1 for case in document["cases"] if case[axis] == value)
        print(f"{axis}={value}: {count}")
        if count < 1:
            raise SystemExit(f"no case covers {axis}={value}")
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "every product combination is scheduled or excluded with a reason" {
  run python3 "$VALIDATOR" "$PLAN"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  case "$output" in
    *"120 product cells"*) ;;
    *) echo "validator output did not report the full product: $output"; return 1 ;;
  esac
}

@test "seeded: dropping a case without an exclusion fails the plan" {
  python3 - "$PLAN" "$BATS_TEST_TMPDIR/dropped.json" <<'PY'
import json, sys

document = json.load(open(sys.argv[1]))
document["cases"] = document["cases"][1:]
json.dump(document, open(sys.argv[2], "w"))
PY
  run python3 "$VALIDATOR" "$BATS_TEST_TMPDIR/dropped.json"
  [ "$status" -ne 0 ]
  case "$output" in
    *"neither a case nor excluded"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: an exclusion with no real reason fails the plan" {
  python3 - "$PLAN" "$BATS_TEST_TMPDIR/reasonless.json" <<'PY'
import json, sys

document = json.load(open(sys.argv[1]))
document["exclusions"][0]["reason"] = "too many jobs"
json.dump(document, open(sys.argv[2], "w"))
PY
  run python3 "$VALIDATOR" "$BATS_TEST_TMPDIR/reasonless.json"
  [ "$status" -ne 0 ]
  case "$output" in
    *"reason"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a dead exclusion rule fails the plan" {
  python3 - "$PLAN" "$BATS_TEST_TMPDIR/dead.json" <<'PY'
import json, sys

document = json.load(open(sys.argv[1]))
document["exclusions"].append({
    "when": {"version": ["previous"], "tracking": ["repo"],
             "providers": ["claude"], "class": ["pristine"]},
    "reason": "a rule that only matches a scheduled cell must never be accepted",
})
json.dump(document, open(sys.argv[2], "w"))
PY
  run python3 "$VALIDATOR" "$BATS_TEST_TMPDIR/dead.json"
  [ "$status" -ne 0 ]
  case "$output" in
    *"scheduled"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a duplicated case fails the plan" {
  python3 - "$PLAN" "$BATS_TEST_TMPDIR/dupe.json" <<'PY'
import json, sys

document = json.load(open(sys.argv[1]))
document["cases"].append(dict(document["cases"][0]))
json.dump(document, open(sys.argv[2], "w"))
PY
  run python3 "$VALIDATOR" "$BATS_TEST_TMPDIR/dupe.json"
  [ "$status" -ne 0 ]
  case "$output" in
    *"duplicates"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a dropped dimension fails the plan" {
  python3 - "$PLAN" "$BATS_TEST_TMPDIR/dimension.json" <<'PY'
import json, sys

document = json.load(open(sys.argv[1]))
document["axes"]["providers"] = ["claude", "codex"]
json.dump(document, open(sys.argv[2], "w"))
PY
  run python3 "$VALIDATOR" "$BATS_TEST_TMPDIR/dimension.json"
  [ "$status" -ne 0 ]
}

@test "seeded: dropping the both provider from the axis fails the plan" {
  python3 - "$PLAN" "$BATS_TEST_TMPDIR/no-both.json" <<'PP'
import json, sys

document = json.load(open(sys.argv[1]))
document["axes"]["providers"].remove("both")
document["cases"] = [case for case in document["cases"] if case["providers"] != "both"]
kept = []
for rule in document["exclusions"]:
    values = rule["when"].get("providers")
    if values is None:
        kept.append(rule)
        continue
    remaining = [value for value in values if value != "both"]
    if not remaining:
        continue
    rule["when"]["providers"] = remaining
    kept.append(rule)
document["exclusions"] = kept
json.dump(document, open(sys.argv[2], "w"))
PP
  REPRO_PLAN_MODULE="$VALIDATOR" run check_structure "$WORKFLOW" "$BATS_TEST_TMPDIR/no-both.json"
  [ "$status" -ne 0 ]
  case "$output" in
    *"providers dimension"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a workflow without the rollback assertion is rejected" {
  sed 's/upgrade rollback --last --dry-run/upgrade rollback --last/' \
    "$WORKFLOW" > "$BATS_TEST_TMPDIR/no-rollback.yml"
  run check_structure "$BATS_TEST_TMPDIR/no-rollback.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"rollback"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a workflow that runs on pull requests is rejected" {
  python3 - "$WORKFLOW" "$BATS_TEST_TMPDIR/pr.yml" <<'PP'
import pathlib, sys

text = pathlib.Path(sys.argv[1]).read_text()
pathlib.Path(sys.argv[2]).write_text(text.replace("on:\n", "on:\n  pull_request:\n", 1))
PP
  run check_structure "$BATS_TEST_TMPDIR/pr.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"pull_request"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a workflow that never upgrades is rejected" {
  sed 's/--strategy upgrade/--strategy merge/' "$WORKFLOW" \
    > "$BATS_TEST_TMPDIR/no-upgrade.yml"
  run check_structure "$BATS_TEST_TMPDIR/no-upgrade.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"upgrade"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "the docs state what the matrix covers and what stays manual" {
  docs_name_workflow "$DOC" || {
    echo "$DOC does not name the workflow or its manual boundary"
    return 1
  }
  docs_name_workflow "$RELEASE_DOC" || {
    echo "$RELEASE_DOC does not name the workflow or its manual boundary"
    return 1
  }
}

@test "seeded: a doc without the workflow name is rejected" {
  grep -v 'reproducibility\.yml' "$DOC" > "$BATS_TEST_TMPDIR/no-workflow.md"
  if docs_name_workflow "$BATS_TEST_TMPDIR/no-workflow.md"; then
    echo "checker accepted a doc that does not name the workflow"
    return 1
  fi
}

# ── A4: two roots, one normalized tree ──────────────────────────────────────
# The workflow never runs on a pull request, so the comparison it relies on is
# tested here, locally, with seeded trees. Each test fails if the comparator
# stops distinguishing the thing it claims to distinguish.

PATH_PAIR="$REPO_ROOT/tests/repro-matrix-path-pair.py"

seed_pair() {
  local base="$1"
  SEED_A="$base/alpha/deep/root-a"
  SEED_B="$base/beta/root-b"
  SEED_RA="$base/alpha/rig"
  SEED_RB="$base/beta/rig"
  mkdir -p "$SEED_A/.claude" "$SEED_A/.rig/memory" \
    "$SEED_B/.claude" "$SEED_B/.rig/memory" "$SEED_RA" "$SEED_RB"
  printf '{"hooks":"%s/.claude/hooks/pre-tool.sh"}\n' "$SEED_A" > "$SEED_A/.claude/settings.json"
  printf '{"hooks":"%s/.claude/hooks/pre-tool.sh"}\n' "$SEED_B" > "$SEED_B/.claude/settings.json"
  printf '{"project_root":"%s","rig":"%s"}\n' "$SEED_A" "$SEED_RA" > "$SEED_A/.rig/install-targets.json"
  printf '{"project_root":"%s","rig":"%s"}\n' "$SEED_B" "$SEED_RB" > "$SEED_B/.rig/install-targets.json"
  printf '{"installer_version":"1.37.0","last_successful_run":"2026-12-12T13:00:27Z","placeholders":{"RIG_DIR":"%s"}}\n' "$SEED_RA" \
    > "$SEED_A/.rig/.rig-state.json"
  printf '{"installer_version":"1.37.0","last_successful_run":"2026-12-12T13:03:59Z","placeholders":{"RIG_DIR":"%s"}}\n' "$SEED_RB" \
    > "$SEED_B/.rig/.rig-state.json"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$SEED_A/.rig/memory/hook.sh"
  cp "$SEED_A/.rig/memory/hook.sh" "$SEED_B/.rig/memory/hook.sh"
  chmod 755 "$SEED_A/.rig/memory/hook.sh"
  chmod 755 "$SEED_B/.rig/memory/hook.sh"
}

@test "A4: two roots from identical inputs are path independent" {
  seed_pair "$BATS_TEST_TMPDIR/pair"
  run python3 "$PATH_PAIR" \
    --root-a "$SEED_A" --root-b "$SEED_B" \
    --rig-root-a "$SEED_RA" --rig-root-b "$SEED_RB" \
    --out "$BATS_TEST_TMPDIR/pair.json"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  case "$output" in
    ok:*path-independent*) ;;
    *) echo "unexpected success line: $output"; return 1 ;;
  esac
  python3 - "$BATS_TEST_TMPDIR/pair.json" <<'PY'
import json, sys
record = json.load(open(sys.argv[1]))
assert record["status"] == "path-independent", record["status"]
assert record["digest_a"] == record["digest_b"]
assert record["differing"] == []
assert record["normalized"] == ["<TARGET>", "<RIG_DIR>", "<RUN_TIMESTAMP>"]
PY
}

@test "seeded A4: a real content difference names the file" {
  seed_pair "$BATS_TEST_TMPDIR/content"
  printf 'different\n' >> "$SEED_B/.rig/memory/hook.sh"
  run python3 "$PATH_PAIR" --root-a "$SEED_A" --root-b "$SEED_B" \
    --rig-root-a "$SEED_RA" --rig-root-b "$SEED_RB"
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  case "$output" in
    *path-dependent*.rig/memory/hook.sh*) ;;
    *) echo "comparator did not name the differing file: $output"; return 1 ;;
  esac
}

@test "seeded A4: an executable-bit difference fails the pair" {
  seed_pair "$BATS_TEST_TMPDIR/mode"
  chmod 644 "$SEED_B/.rig/memory/hook.sh"
  run python3 "$PATH_PAIR" --root-a "$SEED_A" --root-b "$SEED_B" \
    --rig-root-a "$SEED_RA" --rig-root-b "$SEED_RB"
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  case "$output" in
    *path-dependent*.rig/memory/hook.sh:*mode*) ;;
    *) echo "comparator did not report the mode difference: $output"; return 1 ;;
  esac
}

@test "seeded A4: a file present in only one root fails the pair" {
  seed_pair "$BATS_TEST_TMPDIR/extra"
  printf 'extra\n' > "$SEED_B/.claude/only-in-b.txt"
  run python3 "$PATH_PAIR" --root-a "$SEED_A" --root-b "$SEED_B" \
    --rig-root-a "$SEED_RA" --rig-root-b "$SEED_RB"
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  case "$output" in
    *path-dependent*.claude/only-in-b.txt:*missing*) ;;
    *) echo "comparator did not report the extra file: $output"; return 1 ;;
  esac
}

@test "seeded A4: the same root twice is refused, not reported independent" {
  run python3 "$PATH_PAIR" --root-a "$BATS_TEST_TMPDIR" --root-b "$BATS_TEST_TMPDIR"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  case "$output" in
    *same\ path* | *same*) ;;
    *) echo "unexpected refusal: $output"; return 1 ;;
  esac
}

@test "the plan marks exactly one case as the A4 path pair" {
  run python3 - "$PLAN" "$VALIDATOR" <<'PY'
import importlib.util, json, sys

plan, validator = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("repro_plan", validator)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
document = json.load(open(plan))
summary = module.validate(document)
pairs = [c for c in document["cases"] if c.get("roots", 1) == 2]
assert len(pairs) == 1, pairs
assert summary["path_pairs"] == 1, summary
row = json.loads(module.emit_matrix(document, summary["axes"]))
marked = [r for r in row["include"] if r.get("roots") == 2]
assert len(marked) == 1, marked
assert marked[0]["case"] == "/".join(
    pairs[0][axis] for axis in ("version", "tracking", "providers", "class")
), marked
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "seeded: a plan with no A4 path pair fails validation" {
  python3 - "$PLAN" "$BATS_TEST_TMPDIR/no-pair.json" <<'PY'
import json, sys

document = json.load(open(sys.argv[1]))
for case in document["cases"]:
    case.pop("roots", None)
json.dump(document, open(sys.argv[2], "w"))
PY
  run python3 "$VALIDATOR" "$BATS_TEST_TMPDIR/no-pair.json"
  [ "$status" -ne 0 ]
  case "$output" in
    *"A4 path pair"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: roots: 1 is not a pair, so the plan has no A4 path pair" {
  python3 - "$PLAN" "$BATS_TEST_TMPDIR/one-root.json" <<'PY'
import json, sys

document = json.load(open(sys.argv[1]))
for case in document["cases"]:
    if case.get("roots") == 2:
        case["roots"] = 1
json.dump(document, open(sys.argv[2], "w"))
PY
  run python3 "$VALIDATOR" "$BATS_TEST_TMPDIR/one-root.json"
  [ "$status" -ne 0 ]
  case "$output" in
    *"A4 path pair"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: roots: 3 overclaims the harness and fails validation" {
  python3 - "$PLAN" "$BATS_TEST_TMPDIR/three-roots.json" <<'PY'
import json, sys

document = json.load(open(sys.argv[1]))
for case in document["cases"]:
    if case.get("roots") == 2:
        case["roots"] = 3
json.dump(document, open(sys.argv[2], "w"))
PY
  run python3 "$VALIDATOR" "$BATS_TEST_TMPDIR/three-roots.json"
  [ "$status" -ne 0 ]
  case "$output" in
    *"must be 1 or 2"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a workflow with a flat 20-minute timeout is rejected" {
  python3 - "$WORKFLOW" "$BATS_TEST_TMPDIR/flat-timeout.yml" <<'PY'
import pathlib, sys

text = pathlib.Path(sys.argv[1]).read_text()
text = text.replace(
    "timeout-minutes: ${{ matrix.roots == 2 && 45 || 20 }}",
    "timeout-minutes: 20",
)
pathlib.Path(sys.argv[2]).write_text(text)
PY
  run check_structure "$BATS_TEST_TMPDIR/flat-timeout.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"45 minutes"* | *"timeout"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a workflow without the A4 comparison is rejected" {
  sed 's|tests/repro-matrix-path-pair.py|tests/repro-matrix-plan.py|' \
    "$WORKFLOW" > "$BATS_TEST_TMPDIR/no-a4.yml"
  run check_structure "$BATS_TEST_TMPDIR/no-a4.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"A4"* | *"two roots"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

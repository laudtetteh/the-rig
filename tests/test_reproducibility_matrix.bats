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

# Markers: a cell that actually upgrades with --conflicts=markers, seeds a real
# hunk overlap from the release pair, and asserts the markers are resolvable,
# the user's block survived, the non-conflicting upstream change applied, and
# the conflict report is bounded. Without every half the cell could pass while
# overwriting the user or writing nothing.
need(
    "--conflicts=markers" in repro_job,
    "the cell never upgrades with --conflicts=markers",
)
need(
    "repro-matrix-markers.py" in repro_job,
    "the markers cell does not derive an overlapping user edit from the release pair",
)
need(
    "BASELINE_OVERRIDE: ${{ matrix.baseline }}" in repro_job,
    "the markers cell cannot pin a baseline with a real text delta",
)
need(
    '<<<<<<< yours' in repro_job and '>>>>>>> incoming' in repro_job,
    "the markers cell never asserts resolvable diff3 markers in place",
)
need(
    "upgrade-conflicts" in repro_job and "conflict_count" in repro_job
    and "truncated" in repro_job,
    "the markers cell never validates the bounded conflict report",
)
need(
    "the second markers upgrade dropped" in repro_job,
    "the markers cell does not assert the same flags stay stable on a re-run",
)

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
            "class": {
                "pristine", "customized", "conflict", "markers",
                "non-overlapping", "overlapping", "structural", "renamed",
                "crash", "global", "rollback",
            },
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
        markers = [case for case in document["cases"] if case["class"] == "markers"]
        need(markers, "the plan schedules no --conflicts=markers cell")
        for case in markers:
            need(
                case.get("baseline"),
                "a markers case must pin a baseline with a real text delta",
            )
        pinned_ok = {"markers", "non-overlapping", "overlapping", "renamed"}
        need(
            all(
                case["class"] in pinned_ok or "baseline" not in case
                for case in document["cases"]
            ),
            "only a markers, non-overlapping, overlapping or renamed case may "
            "override the previous baseline",
        )
        by_class = {}
        for case in document["cases"]:
            by_class.setdefault(case["class"], []).append(case)
        for value in ("non-overlapping", "overlapping", "structural",
                      "renamed", "crash", "global", "rollback"):
            need(
                len(by_class.get(value, [])) == 1,
                f"expected exactly one scheduled {value} cell, found "
                f"{len(by_class.get(value, []))}",
            )

        # ── The remaining #928 cells must be wired, not just listed ────────
        # A class value with no branch in the cell either fails every run as
        # "unknown customization class" or falls through an arm that asserts the
        # wrong thing. The class axis is where a failure is named, so each value
        # has to be an actual arm of the cell's dispatch.
        for value in document.get("axes", {}).get("class", []):
            need(
                re.search(
                    rf"(?m)^ {{14}}(?:[a-z-]+\|)*{re.escape(value)}[|)]",
                    repro_job,
                ),
                f"the cell has no dispatch branch for class {value}",
            )
        for needle, message in (
            ("kill -9", "the crash cell never kills the installer"),
            ("--recover", "the crash cell never runs install.sh --recover"),
            (".layer-in-progress", "the crash cell never asserts the recovery journal"),
            ("--global-only", "the matrix never runs a global-layer upgrade"),
            ("run_global_root", "the workflow defines no global cell runner"),
            ('$HOME_DIR/.rig/upgrade-reports', "the global cell never reads the HOME report root"),
            ("--confirm", "the rollback cell never confirms a restore"),
            ("Rolled back", "the rollback cell never asserts a completed restore"),
            ("rollback_backup_sha", "the rollback cell never compares restored bytes"),
            ("rollback replay updated no files", "the rollback cell never asserts the replay re-applied files"),
            ("rollback replay did not re-apply", "the rollback cell never verifies the restored path after replay"),
            ('model = "gpt-5"', "the structural cell never seeds a user key"),
            ("project_doc_fallback_filenames", "the structural cell never asserts the managed key"),
            ("Strip the managed key before prepending", "the structural cell never strips the baseline managed key to exercise the merge"),
            ("still carries the managed key before the upgrade", "the structural cell never proves the managed key is absent before the upgrade"),
            ('"CLAUDE.md" not in fallbacks', "the structural cell never asserts the managed key value"),
            ("rig-task.md", "the renamed cell never asserts the successor path"),
            ("interrupted copy", "the crash cell never asserts partial bytes were written"),
        ):
            need(needle in repro_job, message)
        need(
            not re.search(
                r'if \[ "\$CLASS" = "rollback" \]; then\n(?:\s*#.*\n)*\s*:\n',
                repro_job,
            ),
            "the rollback replay branch is a bare colon and never asserts re-application",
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
    *"440 product cells"*) ;;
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
    # Removing an axis value also orphans the class only that value scheduled,
    # so the plan's own coverage check rejects it before the axis-set check.
    *"no case covers"*) ;;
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

@test "the docs state the scheduled class counts without overclaiming the class axis" {
  run python3 - "$DOC" "$PLAN" <<'PY'
import json
import pathlib
import sys

doc = pathlib.Path(sys.argv[1]).read_text()
document = json.load(open(sys.argv[2]))
classes = document["axes"]["class"]
if len(classes) != 11:
    raise SystemExit(f"expected 11 class axis values, found {len(classes)}")
if "every non-markers class at every tracking mode" in doc:
    raise SystemExit("docs claim every non-markers class runs at every tracking mode")
for value in ("pristine", "customized", "conflict"):
    if f"`{value}`" not in doc:
        raise SystemExit(f"docs omit the original fixture class {value}")
if f"{len(document['cases'])} are scheduled" not in doc:
    raise SystemExit("docs no longer state the scheduled cell count")
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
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
MARKERS_HELPER="$REPO_ROOT/tests/repro-matrix-markers.py"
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

# ── Markers: a real hunk overlap, resolved in place ─────────────────────────
# The workflow never runs on a pull request, so the seeded overlap and the
# marker/report assertions are tested here against local fixtures. The helper
# must refuse a pair it cannot turn into two separated changed blocks, because
# a markers case that silently seeds no overlap would pass while proving
# nothing.

seed_markers_pair() {
  local dir="$1"
  mkdir -p "$dir"
  {
    printf 'line 1\n'
    printf 'BASELINE HEADER LINE\n'
    for n in 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19; do printf 'line %s\n' "$n"; done
    printf 'BASELINE TAIL LINE\n'
  } > "$dir/baseline.md"
  cp "$dir/baseline.md" "$dir/installed.md"
  {
    printf 'line 1\n'
    printf 'INCOMING HEADER LINE\n'
    for n in 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19; do printf 'line %s\n' "$n"; done
    printf 'INCOMING TAIL LINE\n'
  } > "$dir/incoming.md"
}

@test "markers helper seeds a user block and a separate upstream change" {
  seed_markers_pair "$BATS_TEST_TMPDIR/markers"
  run python3 "$MARKERS_HELPER" \
    --installed "$BATS_TEST_TMPDIR/markers/installed.md" \
    --baseline-template "$BATS_TEST_TMPDIR/markers/baseline.md" \
    --incoming-template "$BATS_TEST_TMPDIR/markers/incoming.md" \
    --report "$BATS_TEST_TMPDIR/markers/report.json"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qF 'USER OVERLAP: keep this line' "$BATS_TEST_TMPDIR/markers/installed.md"
  grep -qF 'USER OVERLAP: second kept line' "$BATS_TEST_TMPDIR/markers/installed.md"
  run grep -qF 'BASELINE HEADER LINE' "$BATS_TEST_TMPDIR/markers/installed.md"
  [ "$status" -ne 0 ]
  python3 - "$BATS_TEST_TMPDIR/markers/report.json" <<'PY'
import json, sys
record = json.load(open(sys.argv[1]))
assert record["user_block"] == "USER OVERLAP: keep this line", record
assert record["incoming_evidence"] == "INCOMING TAIL LINE", record
assert record["first_block"]["baseline"] == [2, 2], record
PY
}

@test "seeded markers: a pair with no separable upstream change is refused" {
  seed_markers_pair "$BATS_TEST_TMPDIR/markers-one"
  # Same content on both sides: there is no changed block at all.
  cp "$BATS_TEST_TMPDIR/markers-one/baseline.md" "$BATS_TEST_TMPDIR/markers-one/incoming.md"
  run python3 "$MARKERS_HELPER" \
    --installed "$BATS_TEST_TMPDIR/markers-one/installed.md" \
    --baseline-template "$BATS_TEST_TMPDIR/markers-one/baseline.md" \
    --incoming-template "$BATS_TEST_TMPDIR/markers-one/incoming.md" \
    --report "$BATS_TEST_TMPDIR/markers-one/report.json"
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  case "$output" in
    *"no first changed block"* | *"non-adjacent textual changes"*) ;;
    *) echo "wrong refusal reason: $output"; return 1 ;;
  esac
}

@test "seeded markers: a one-block delta is refused, not silently seeded" {
  seed_markers_pair "$BATS_TEST_TMPDIR/markers-tight"
  # Only the header changes; there is no second block to prove that the rest
  # of the upstream change applied.
  sed 's/^INCOMING TAIL LINE$/BASELINE TAIL LINE/' \
    "$BATS_TEST_TMPDIR/markers-tight/incoming.md" \
    > "$BATS_TEST_TMPDIR/markers-tight/incoming-tight.md"
  run python3 "$MARKERS_HELPER" \
    --installed "$BATS_TEST_TMPDIR/markers-tight/installed.md" \
    --baseline-template "$BATS_TEST_TMPDIR/markers-tight/baseline.md" \
    --incoming-template "$BATS_TEST_TMPDIR/markers-tight/incoming-tight.md" \
    --report "$BATS_TEST_TMPDIR/markers-tight/report.json"
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
}

@test "seeded: a workflow without --conflicts=markers is rejected" {
  sed 's/--conflicts=markers/--conflicts=ours/' "$WORKFLOW" \
    > "$BATS_TEST_TMPDIR/no-markers.yml"
  run check_structure "$BATS_TEST_TMPDIR/no-markers.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"markers"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a structural cell that keeps the baseline managed key is rejected" {
  python3 - "$WORKFLOW" "$BATS_TEST_TMPDIR/no-structural-strip.yml" <<'PP'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
mutations = (
    ("Strip the managed key before prepending", "Prepend the user key"),
    ("still carries the managed key before the upgrade", "kept the managed key"),
    ('"CLAUDE.md" not in fallbacks', "not document.get('project_doc_fallback_filenames')"),
)
for old, new in mutations:
    if old not in text:
        raise SystemExit(f"seeded mutation target not found: {old}")
    text = text.replace(old, new)
pathlib.Path(sys.argv[2]).write_text(text)
PP
  run check_structure "$BATS_TEST_TMPDIR/no-structural-strip.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"managed key"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a structural cell that never asserts the managed key value is rejected" {
  sed 's/"CLAUDE.md" not in fallbacks/not fallbacks/' "$WORKFLOW" \
    > "$BATS_TEST_TMPDIR/no-structural-value.yml"
  run check_structure "$BATS_TEST_TMPDIR/no-structural-value.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"managed key value"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a rollback cell with a bare replay colon is rejected" {
  python3 - "$WORKFLOW" "$BATS_TEST_TMPDIR/bare-rollback-replay.yml" <<'PP'
import pathlib
import re
import sys

text = pathlib.Path(sys.argv[1]).read_text()
pattern = re.compile(
    r'(?m)^(?P<indent>[ ]*)if \[ "\$CLASS" = "rollback" \]; then\n'
    r'(?P<body>.*?)\n(?P=indent)else\n'
    r'(?P=indent)  \[ "\$\{updated2:-0\}" = "0" \]',
    re.S,
)
match = pattern.search(text)
if not match:
    raise SystemExit("rollback replay branch not found")
indent = match.group("indent")
replacement = (
    f'{indent}if [ "$CLASS" = "rollback" ]; then\n'
    f'{indent}  :\n'
    f'{indent}else\n'
    f'{indent}  [ "${{updated2:-0}}" = "0" ]'
)
text = text[:match.start()] + replacement + text[match.end():]
pathlib.Path(sys.argv[2]).write_text(text)
PP
  run check_structure "$BATS_TEST_TMPDIR/bare-rollback-replay.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"bare colon"* | *"rollback"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a class with no executable branch is rejected" {
  # The seam is a real arm of the class dispatch: a plan value without one is
  # exactly the failure a reviewer should catch before it becomes a red cell.
  # Every arm naming the class is rewritten, because the cell dispatches the
  # same value in more than one case block.
  sed 's/structural)/structural-removed)/g' \
    "$WORKFLOW" > "$BATS_TEST_TMPDIR/no-structural.yml"
  if grep -q '^              structural)$' "$BATS_TEST_TMPDIR/no-structural.yml"; then
    echo "sed left a structural arm behind"
    return 1
  fi
  run check_structure "$BATS_TEST_TMPDIR/no-structural.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"branch for class structural"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a crash cell without --recover is rejected" {
  sed 's/--recover/--preflight/' "$WORKFLOW" > "$BATS_TEST_TMPDIR/no-recover.yml"
  run check_structure "$BATS_TEST_TMPDIR/no-recover.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"recover"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a matrix without a global-layer cell is rejected" {
  sed 's/--global-only/--project-only/g' "$WORKFLOW" \
    > "$BATS_TEST_TMPDIR/no-global.yml"
  run check_structure "$BATS_TEST_TMPDIR/no-global.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"global"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a rollback cell without --confirm is rejected" {
  sed 's/--confirm/--dry-run/g' "$WORKFLOW" > "$BATS_TEST_TMPDIR/no-confirm.yml"
  run check_structure "$BATS_TEST_TMPDIR/no-confirm.yml" "$PLAN"
  [ "$status" -ne 0 ]
  case "$output" in
    *"confirm"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

@test "seeded: a markers case without a pinned baseline is rejected" {
  python3 - "$PLAN" "$BATS_TEST_TMPDIR/no-markers-baseline.json" <<'PY'
import json, sys

document = json.load(open(sys.argv[1]))
for case in document["cases"]:
    if case["class"] == "markers":
        case.pop("baseline", None)
json.dump(document, open(sys.argv[2], "w"))
PY
  REPRO_PLAN_MODULE="$VALIDATOR" run check_structure "$WORKFLOW" "$BATS_TEST_TMPDIR/no-markers-baseline.json"
  [ "$status" -ne 0 ]
  case "$output" in
    *"pin a baseline"*) ;;
    *) echo "wrong rejection reason: $output"; return 1 ;;
  esac
}

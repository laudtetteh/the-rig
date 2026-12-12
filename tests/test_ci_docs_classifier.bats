#!/usr/bin/env bats

# Docs-only classifier for the CI fast path (#1079).
#
# These tests do not re-implement the allowlist: they extract the `classify`
# step's real script out of `.github/workflows/ci.yml`, seed a throwaway git
# repository with an exact set of changed paths, and run that script. A change
# to the workflow that widens the allowlist, drops the `pull_request` guard, or
# removes the `--no-renames` strictness fails here. Against the pre-#1079
# workflow every test fails because there is no `classify` job to extract.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
CI="$REPO_ROOT/.github/workflows/ci.yml"

extract_run_block() {
  # extract_run_block <job-id> <step-name> <destination>
  python3 - "$CI" "$1" "$2" "$3" <<'PY'
import pathlib, re, sys, textwrap

ci, job, step_name, destination = sys.argv[1:5]
text = pathlib.Path(ci).read_text()

job_match = re.search(
    rf"^  {re.escape(job)}:\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|\Z)", text, re.M | re.S
)
if not job_match:
    raise SystemExit(f"job {job} is missing")
block = job_match.group(1)

step_match = re.search(
    rf"^      - name: {re.escape(step_name)}\n((?:^[ ]{{8,}}.*\n|^\n)*)",
    block,
    re.M,
)
if not step_match:
    raise SystemExit(f"step {step_name!r} is missing from job {job}")

run_match = re.search(r"^        run: \|\n(.*)", step_match.group(1), re.M | re.S)
if not run_match:
    raise SystemExit(f"step {step_name!r} has no run block")

pathlib.Path(destination).write_text(textwrap.dedent(run_match.group(1)))
PY
}

# seed_repo <dir> <base-path>...
# One commit on main (the diff base), then a commit on the branch that adds or
# changes exactly the requested paths.
seed_repo() {
  local dir="$1"
  shift
  rm -rf "$dir"
  git init -q -b main "$dir"
  git -C "$dir" config user.email "ci-tests@example.invalid"
  git -C "$dir" config user.name "CI Test Runner"
  mkdir -p "$dir/docs"
  printf 'base\n' >"$dir/README.md"
  git -C "$dir" add -A
  git -C "$dir" commit -qm "base"
  git -C "$dir" update-ref refs/remotes/origin/main HEAD

  local path
  if [ "$#" -gt 0 ]; then
    for path in "$@"; do
      mkdir -p "$dir/$(dirname "$path")"
      printf 'changed\n' >"$dir/$path"
    done
    git -C "$dir" add -A
    git -C "$dir" commit -qm "change"
  fi
}

# classify <repo> <script> <event-name> <base-ref>
classify() {
  local repo="$1" script="$2" event="$3" base="$4"
  local out="$BATS_TEST_TMPDIR/gh-output"
  : >"$out"
  ( cd "$repo" && EVENT_NAME="$event" BASE_REF="$base" GITHUB_OUTPUT="$out" bash "$script" )
}

@test "classifier extracts from the workflow and accepts each allowlisted path alone" {
  local script="$BATS_TEST_TMPDIR/classify.sh"
  extract_run_block "classify" "Classify changed paths" "$script" || return 1
  [ -s "$script" ] || return 1

  local allowlisted
  for allowlisted in \
    "docs/guide.md" \
    "docs/features/new-feature.md" \
    "README.md" \
    "CHANGELOG.md" \
    "PROJECT_BRIEF.md" \
    "LICENSE"; do
    local repo="$BATS_TEST_TMPDIR/repo-$(printf '%s' "$allowlisted" | tr '/.' '--')"
    seed_repo "$repo" "$allowlisted"
    run classify "$repo" "$script" pull_request main
    [ "$status" -eq 0 ] || { echo "classifier failed for $allowlisted: $output"; return 1; }
    grep -qx 'docs_only=true' "$BATS_TEST_TMPDIR/gh-output" \
      || { echo "$allowlisted should be docs-only, got: $(cat "$BATS_TEST_TMPDIR/gh-output")"; return 1; }
  done
}

@test "classifier treats several allowlisted paths as docs-only" {
  local script="$BATS_TEST_TMPDIR/classify.sh"
  extract_run_block "classify" "Classify changed paths" "$script" || return 1

  local repo="$BATS_TEST_TMPDIR/repo-docs-mix"
  seed_repo "$repo" docs/a.md docs/nested/b.md README.md CHANGELOG.md LICENSE
  run classify "$repo" "$script" pull_request main
  [ "$status" -eq 0 ]
  grep -qx 'docs_only=true' "$BATS_TEST_TMPDIR/gh-output"
}

@test "one non-doc path among docs paths flips the classifier to full" {
  local script="$BATS_TEST_TMPDIR/classify.sh"
  extract_run_block "classify" "Classify changed paths" "$script" || return 1

  local disallowed
  for disallowed in \
    "tests/test_install_a.bats" \
    "templates/project/CLAUDE.md" \
    "installer/plan.py" \
    ".github/workflows/ci.yml" \
    ".husky/pre-commit" \
    "bin/rig" \
    "VERSION" \
    "install.sh" \
    "src/new_module.py" \
    "CONTRIBUTING.md" \
    "notes.txt"; do
    local repo="$BATS_TEST_TMPDIR/repo-$(printf '%s' "$disallowed" | tr '/.' '--')"
    seed_repo "$repo" docs/a.md docs/nested/b.md README.md "$disallowed"
    run classify "$repo" "$script" pull_request main
    [ "$status" -eq 0 ] || { echo "classifier failed for $disallowed: $output"; return 1; }
    grep -qx 'docs_only=false' "$BATS_TEST_TMPDIR/gh-output" \
      || { echo "$disallowed was wrongly classified docs-only"; return 1; }
  done
}

@test "a docs file renamed into a non-doc path is not docs-only" {
  local script="$BATS_TEST_TMPDIR/classify.sh"
  extract_run_block "classify" "Classify changed paths" "$script" || return 1

  local repo="$BATS_TEST_TMPDIR/repo-rename"
  seed_repo "$repo"
  mkdir -p "$repo/docs"
  printf 'doc\n' >"$repo/docs/moved.md"
  git -C "$repo" add -A
  git -C "$repo" commit -qm "add doc"
  git -C "$repo" update-ref refs/remotes/origin/main HEAD
  mkdir -p "$repo/templates"
  git -C "$repo" mv docs/moved.md templates/moved.md
  git -C "$repo" commit -qm "move doc into templates"

  # Even a perfectly doc-shaped diff is full when the move points at shipped
  # product text. --no-renames makes the old docs path visible too.
  run classify "$repo" "$script" pull_request main
  [ "$status" -eq 0 ]
  grep -qx 'docs_only=false' "$BATS_TEST_TMPDIR/gh-output"
}

@test "main pushes and merge-group runs never take the docs fast path" {
  local script="$BATS_TEST_TMPDIR/classify.sh"
  extract_run_block "classify" "Classify changed paths" "$script" || return 1

  local repo="$BATS_TEST_TMPDIR/repo-event"
  seed_repo "$repo" docs/a.md README.md
  local event
  for event in push merge_group workflow_dispatch; do
    run classify "$repo" "$script" "$event" main
    [ "$status" -eq 0 ]
    grep -qx 'docs_only=false' "$BATS_TEST_TMPDIR/gh-output" \
      || { echo "event $event took the docs fast path"; return 1; }
  done
}

@test "an empty or unreadable diff fails safe to the full matrix" {
  local script="$BATS_TEST_TMPDIR/classify.sh"
  extract_run_block "classify" "Classify changed paths" "$script" || return 1

  local repo="$BATS_TEST_TMPDIR/repo-empty"
  seed_repo "$repo"
  run classify "$repo" "$script" pull_request main
  [ "$status" -eq 0 ]
  grep -qx 'docs_only=false' "$BATS_TEST_TMPDIR/gh-output"

  # A base ref that does not resolve must also stay full rather than erroring
  # into a docs-only fallback.
  run classify "$repo" "$script" pull_request does-not-exist
  [ "$status" -eq 0 ]
  grep -qx 'docs_only=false' "$BATS_TEST_TMPDIR/gh-output"
}

@test "matrix, coverage, and macOS jobs are gated on classify in the workflow" {
  run python3 - "$CI" <<'PY'
import pathlib, re, sys

text = pathlib.Path(sys.argv[1]).read_text()

def job_block(name):
    match = re.search(
        rf"^  {re.escape(name)}:\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|\Z)", text, re.M | re.S
    )
    if not match:
        raise SystemExit(f"job {name} is missing")
    return match.group(1)

def field(block, name):
    match = re.search(rf"^    {re.escape(name)}: (.+)$", block, re.M)
    return match.group(1).strip() if match else None

for job in ("plan-shards", "test", "test-shard-coverage", "macos-portability"):
    block = job_block(job)
    if field(block, "if") != "needs.classify.outputs.docs_only != 'true'":
        raise SystemExit(f"{job} is not gated on a full-mode classification")
    needs = field(block, "needs")
    if not needs or "classify" not in needs:
        raise SystemExit(f"{job} does not depend on classify")

docs = job_block("docs-checks")
if field(docs, "if") != "needs.classify.outputs.docs_only == 'true'":
    raise SystemExit("docs-checks is not restricted to docs mode")
if field(docs, "needs") != "classify":
    raise SystemExit("docs-checks does not depend on classify")
print("ok")
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "docs index check fails for an unlisted tracked docs file and passes when listed" {
  local script="$BATS_TEST_TMPDIR/index-check.sh"
  extract_run_block \
    "docs-checks" \
    "Verify docs index lists every tracked docs file" \
    "$script" || return 1
  [ -s "$script" ] || return 1

  local repo="$BATS_TEST_TMPDIR/repo-index"
  seed_repo "$repo" docs/a.md
  printf '# Docs index\n\n| File | What it covers |\n|---|---|\n' >"$repo/docs/INDEX.md"

  run bash -c 'cd "$1" && bash "$2"' _ "$repo" "$script"
  [ "$status" -ne 0 ] || { echo "unlisted docs file did not fail the index check"; return 1; }

  printf '| [`a.md`](a.md) | row |\n' >>"$repo/docs/INDEX.md"
  run bash -c 'cd "$1" && bash "$2"' _ "$repo" "$script"
  [ "$status" -eq 0 ] || { echo "listed docs file still failed: $output"; return 1; }
}

@test "docs mode still runs the drift, currency, and docs index checks" {
  local job="$BATS_TEST_TMPDIR/docs-job.yml"
  python3 - "$CI" "$job" <<'PY'
import pathlib, re, sys

text = pathlib.Path(sys.argv[1]).read_text()
match = re.search(r"^  docs-checks:\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|\Z)", text, re.M | re.S)
if not match:
    raise SystemExit("docs-checks job is missing")
block = match.group(1)
for required in (
    "tests/test_docs_drift.bats",
    "tests/test_docs_currency_gate.bats",
    "docs/INDEX.md",
    "git\", \"ls-files\", \"-z\", \"docs\"",
):
    if required not in block:
        raise SystemExit(f"docs-checks does not run {required}")
pathlib.Path(sys.argv[2]).write_text(block)
PY
  [ -f "$job" ]
}

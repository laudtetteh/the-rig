#!/usr/bin/env bats
# tests/test_precommit_check_set.bats — guards the local pre-commit check map (#1128).
#
# The shipped verification rule maps guarded file classes to the focused check
# that must run immediately before committing. Every repository path named in
# that section has to resolve, so renaming or deleting a guard test fails here
# instead of silently leaving lanes with a dead command.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
RULES="$REPO_ROOT/templates/project/.rig/rules/verification.md"
WORKFLOW="$REPO_ROOT/templates/project/.rig/processes/LANES_WORKFLOW.md"

check_mapping() {
  python3 - "$1" "$2" <<'PYEOF'
import glob
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1]).resolve()
mapping = pathlib.Path(sys.argv[2]).read_text()
heading = "## Local pre-commit check set"
if heading not in mapping:
    raise SystemExit(f"missing section: {heading}")
section = mapping.split(heading, 1)[1].split("\n## ", 1)[0]

token = re.compile(r"(?:\./)((?:tests|templates|docs|installer|\.github)/[A-Za-z0-9_./*-]+)")
refs = sorted(set(token.findall(section)))
if not refs:
    raise SystemExit("pre-commit check set names no repository paths")

missing = []
for rel in refs:
    rel = rel.rstrip(".")
    if any(ch in rel for ch in "*?["):
        if not glob.glob(str(root / rel)):
            missing.append(rel)
    elif not (root / rel).exists():
        missing.append(rel)
if missing:
    raise SystemExit(
        "pre-commit check set references missing paths:\n" + "\n".join(missing)
    )
print(f"verified {len(refs)} repository paths")
PYEOF
}

@test "pre-commit check set names only existing repository paths" {
  run check_mapping "$REPO_ROOT" "$RULES"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -Fq "verified "
}

@test "pre-commit check set guard fails when a referenced path does not exist" {
  local seeded="$BATS_TEST_TMPDIR/verification.md"
  sed 's#tests/test_bats_assertion_safety.bats#tests/test_missing_guard.bats#' \
    "$RULES" > "$seeded"
  run check_mapping "$REPO_ROOT" "$seeded"
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | grep -Fq "tests/test_missing_guard.bats"
}

@test "lane dispatch prompt points at the local pre-commit check set" {
  grep -Fq "Immediately before committing" "$WORKFLOW"
  grep -Fq 'pre-commit check set in `$RIG_DIR/rules/verification.md`' "$WORKFLOW"
}

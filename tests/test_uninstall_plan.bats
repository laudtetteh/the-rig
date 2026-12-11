#!/usr/bin/env bats
# Read-only uninstall planner (#1075, slice S2). The decision table and the
# zero-write/determinism contract live in tests/test_uninstall_plan.py so they
# can build synthetic fixtures without an installer run. This file keeps the
# suite wired into the Bats CI matrix and gates the module's syntax.

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
PLANNER="$REPO_ROOT/installer/uninstall-plan.py"

@test "uninstall planner: module compiles" {
  run python3 -m py_compile "$PLANNER"
  [ "$status" -eq 0 ]
}

@test "uninstall planner: decision table, path safety, and determinism" {
  run python3 "$REPO_ROOT/tests/test_uninstall_plan.py"
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK"* ]] || {
    echo "$output"
    return 1
  }
}

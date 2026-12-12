#!/usr/bin/env bats
# Pre-install baseline capture + read-only uninstall planner (#1075, slice S1/S2).
# The decision table, the zero-write contract, and the capture semantics live in
# tests/test_uninstall_plan.py so they can build synthetic fixtures without an
# installer run. This file keeps both modules wired into the Bats CI matrix and
# gates their syntax.

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
PLANNER="$REPO_ROOT/installer/uninstall-plan.py"
BASELINE="$REPO_ROOT/installer/install-baseline.py"

@test "uninstall planner: module compiles" {
  run python3 -m py_compile "$PLANNER"
  [ "$status" -eq 0 ]
}

@test "install baseline: module compiles" {
  run python3 -m py_compile "$BASELINE"
  [ "$status" -eq 0 ]
}

@test "uninstall planner and baseline capture: decision table, capture, determinism" {
  run python3 "$REPO_ROOT/tests/test_uninstall_plan.py"
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK"* ]] || {
    echo "$output"
    return 1
  }
}

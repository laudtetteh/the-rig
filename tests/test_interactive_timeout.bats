#!/usr/bin/env bats
#
# Regression coverage for the portable wall-clock guard added for issue #820:
# an interactive install test must fail fast when it hangs, not wait forever.

load timeout

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

@test "the portable guard kills a seeded hang long before its sleep ends" {
  local start="$SECONDS"
  run rig_timeout 2 sleep 60
  local elapsed=$((SECONDS - start))
  echo "# seeded rig_timeout 2 sleep 60 -> status ${status} after ${elapsed}s"
  [ "$status" -ne 0 ]
  [ "$elapsed" -le 15 ] || { echo "guard let the seeded hang run ${elapsed}s"; return 1; }
}

@test "the guard works under the platform /bin/bash" {
  # macOS /bin/bash is 3.2 and has no GNU timeout; sourcing the helper there
  # is the exact environment the suite must support.
  local start="$SECONDS"
  run /bin/bash -c 'source "$1/tests/timeout.bash"; rig_timeout 2 sleep 60' _ "$REPO_ROOT"
  local elapsed=$((SECONDS - start))
  echo "# /bin/bash guarded sleep 60 -> status ${status} after ${elapsed}s"
  [ "$status" -ne 0 ]
  [ "$elapsed" -le 15 ] || { echo "guard under /bin/bash let the hang run ${elapsed}s"; return 1; }
}

@test "the guard leaves piped stdin for the interactive command" {
  # The guard must exec the real command, not drain stdin itself: a menu test
  # that feeds keystrokes through stdin has to keep receiving them.
  run rig_timeout 10 bash -c 'IFS= read -r line; printf "%s" "$line"' <<< "keystrokes"
  [ "$status" -eq 0 ]
  [ "$output" = "keystrokes" ]
}

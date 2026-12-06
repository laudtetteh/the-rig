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

@test "the fallback path keeps the command's stdin" {
  # No perl: the watchdog must not let bash redirect the guarded command's
  # stdin from /dev/null, or a prompt test silently reads nothing.
  run env RIG_TEST_NO_PERL=1 bash -c \
    'source "$1/tests/timeout.bash"; printf "keystrokes\n" | rig_timeout 10 bash -c "IFS= read -r line; printf %s \"\$line\""' \
    _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  [ "$output" = "keystrokes" ]
}

@test "the fallback path kills a child that ignores TERM" {
  local start="$SECONDS"
  cat > "$BATS_TEST_TMPDIR/term-ignorer" <<'SH'
#!/bin/bash
trap "" TERM
sleep 30
SH
  chmod +x "$BATS_TEST_TMPDIR/term-ignorer"
  run env RIG_TEST_NO_PERL=1 bash -c \
    'source "$1/tests/timeout.bash"; rig_timeout 2 bash "$2"' \
    _ "$REPO_ROOT" "$BATS_TEST_TMPDIR/term-ignorer"
  [ "$status" -ne 0 ]
  [ $((SECONDS - start)) -le 12 ] || { echo "# TERM-ignoring child outlived the guard"; return 1; }
}

@test "a non-numeric timeout is rejected instead of swallowing the command" {
  run rig_timeout sleep 10
  [ "$status" -eq 2 ]
  [[ "$output" == *"positive integer"* ]] || return 1
}

@test "the harness budget scales but keeps a finite default and rejects a disabling value" {
  run bash -c 'source "$1/tests/timeout.bash"; rig_test_timeout_seconds 4' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  [ "$output" = 4 ]

  run env RIG_TEST_TIMEOUT_SCALE=2.5 bash -c \
    'source "$1/tests/timeout.bash"; rig_test_timeout_seconds 4' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  [ "$output" = 10 ]

  run env RIG_TEST_TIMEOUT_SCALE=0 bash -c \
    'source "$1/tests/timeout.bash"; rig_test_timeout_seconds 4' _ "$REPO_ROOT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"must be a number >= 1"* ]] || return 1

  run env RIG_TEST_TIMEOUT_SCALE=banana bash -c \
    'source "$1/tests/timeout.bash"; rig_test_timeout_seconds 4' _ "$REPO_ROOT"
  [ "$status" -eq 2 ]
}

@test "the scale override raises the bound without masking a seeded hang" {
  local start="$SECONDS"
  run bash -c 'source "$1/tests/timeout.bash"; RIG_TEST_TIMEOUT_SCALE=2 rig_timeout 1 sleep 60' _ "$REPO_ROOT"
  local elapsed=$((SECONDS - start))
  echo "# scaled rig_timeout 1 sleep 60 -> status ${status} after ${elapsed}s"
  [ "$status" -ne 0 ]
  [ "$elapsed" -le 15 ] || { echo "scaled guard let the seeded hang run ${elapsed}s"; return 1; }
}

@test "a successful guarded command returns at once, not at its timeout" {
  # The watchdog must not hold the caller's pipe open: bats `run` waits on
  # that pipe, so an unreaped watchdog would make every passing call cost its
  # full bound.
  local start="$SECONDS"
  # The command must outlive the watchdog's fork: `true` finishes first and
  # would pass even against the unreaped-watchdog bug.
  run env RIG_TEST_NO_PERL=1 bash -c 'source "$1/tests/timeout.bash"; rig_timeout 20 bash -c "sleep 1"' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  [ $((SECONDS - start)) -le 5 ] || { echo "# success path waited for the watchdog"; return 1; }
}

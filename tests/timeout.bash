#!/usr/bin/env bash
# Portable wall-clock guard for tests that drive interactive prompts.
#
# macOS ships bash 3.2 and no GNU `timeout`, and an unbounded `read` on a
# terminal can park a test for hours (issue #820). `perl`'s alarm(2) timer
# survives exec(2), so it bounds the real command without a wrapper shell
# staying between the test and its stdin/stdout:
#
#   run rig_timeout 60 bash "$INSTALLER" --project-only ...
#
# The default is 60 seconds; override per call or via
# RIG_TEST_TIMEOUT_SECONDS. On a timeout the guarded command dies from
# SIGALRM (exit status 142), which fails the calling test instead of
# hanging it.
#
# Load from a Bats file with:
#   load timeout

rig_timeout() {
  local seconds="${1:-}"
  if [ -n "$seconds" ]; then
    shift
  fi
  if [ -z "$seconds" ]; then
    seconds="${RIG_TEST_TIMEOUT_SECONDS:-60}"
  fi

  if command -v perl >/dev/null 2>&1; then
    perl -e 'alarm shift; exec @ARGV or die "exec failed: $!\n"' -- "$seconds" "$@"
    return $?
  fi

  # Fallback for a host without perl: run the command under a watchdog.
  # It only signals the direct child, which is sufficient for the installer
  # invocations this helper guards.
  "$@" &
  local child=$!
  ( sleep "$seconds"; kill -TERM "$child" 2>/dev/null ) &
  local watchdog=$!
  wait "$child"
  local status=$?
  kill "$watchdog" 2>/dev/null
  wait "$watchdog" 2>/dev/null
  return "$status"
}

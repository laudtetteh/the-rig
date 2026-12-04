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
# Without perl the helper falls back to a watchdog that keeps the command's
# stdin, escalates TERM to KILL, and reaps itself. RIG_TEST_NO_PERL=1 forces
# that path so it stays tested on hosts that do have perl.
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

  case "$seconds" in
    ''|*[!0-9]*)
      echo "rig_timeout: timeout must be a positive integer, got '$seconds'" >&2
      return 2
      ;;
  esac
  if [ "$seconds" -lt 1 ]; then
    echo "rig_timeout: timeout must be at least 1 second" >&2
    return 2
  fi

  if [ "${RIG_TEST_NO_PERL:-}" != 1 ] && command -v perl >/dev/null 2>&1; then
    perl -e 'alarm shift; exec @ARGV or die "exec failed: $!\n"' -- "$seconds" "$@"
    return $?
  fi

  # Fallback for a host without perl: run the command under a watchdog.
  # `<&0` is required because a background command otherwise has its stdin
  # redirected from /dev/null, which would silently starve a guarded prompt.
  # `set -m` gives the command its own process group so TERM and the KILL
  # escalation reach its children too; a child that ignores TERM (or an
  # orphaned grandchild holding the output pipe) would otherwise outlive the
  # guard.
  #
  # The watchdog body is detached from stdout/stderr and is itself killed as a
  # process group on the success path. Without both, the watchdog's `sleep N`
  # keeps the caller's pipe open and every successful guarded call blocks for
  # its full timeout — bats `run` waits on that pipe, so the "fast fail" guard
  # would slow every passing test to the bound.
  local _job_control_was_on=false
  case "$-" in *m*) _job_control_was_on=true ;; esac
  set -m
  "$@" <&0 &
  local child=$!
  (
    sleep "$seconds"
    kill -TERM -- -"$child" 2>/dev/null || kill -TERM "$child" 2>/dev/null || exit 0
    sleep 2
    kill -KILL -- -"$child" 2>/dev/null || kill -KILL "$child" 2>/dev/null
  ) >/dev/null 2>&1 &
  local watchdog=$!
  [[ "$_job_control_was_on" == true ]] || set +m
  wait "$child"
  local status=$?
  kill -TERM -- -"$watchdog" 2>/dev/null || kill "$watchdog" 2>/dev/null
  wait "$watchdog" 2>/dev/null
  return "$status"
}

#!/usr/bin/env python3
"""Finite, load-scalable subprocess budgets for the test harness.

Tests that drive a command through Python's subprocess module need a bound so
a blocked FIFO open or an unattended prompt fails the test instead of hanging
the shard. That bound is a harness convenience budget, not a product timeout:
a loaded developer machine or a slow CI runner can need many times the local
wall clock for a command that is nonetheless making progress.

RIG_TEST_TIMEOUT_SCALE (integer or decimal, >= 1) multiplies the base budget.
It cannot disable the guard -- the scaled value is always finite -- and values
below 1 are refused so a typo cannot silently tighten a test into flakiness.
The bash equivalent is rig_test_timeout_seconds in tests/timeout.bash; keep
the rounding rule (ceil) in step with that function.
"""

import math
import os
import signal
import subprocess

SCALE_ENV = "RIG_TEST_TIMEOUT_SCALE"


def _scale():
    raw = os.environ.get(SCALE_ENV, "1").strip()
    try:
        value = float(raw)
    except ValueError:
        raise SystemExit("%s must be a number >= 1, got %r" % (SCALE_ENV, raw))
    if not math.isfinite(value) or value < 1:
        raise SystemExit("%s must be a number >= 1, got %r" % (SCALE_ENV, raw))
    return value


def seconds(base):
    """Return the effective budget for a positive integer base."""
    if not math.isfinite(base) or base < 1 or int(base) != base:
        raise ValueError("base budget must be a positive integer, got %r" % (base,))
    return max(int(base), int(math.ceil(base * _scale())))


def terminate(process):
    """Kill a wedged subprocess and reap it without leaking its pipes."""
    try:
        process_group_leader = os.getpgid(process.pid) == process.pid
    except OSError:
        process_group_leader = False
    try:
        if process_group_leader:
            os.killpg(process.pid, signal.SIGKILL)
        else:
            process.kill()
    except OSError:
        pass
    process.communicate()


def communicate(process, base, label):
    """communicate() under the scaled budget; kill and fail with label on timeout."""
    try:
        return process.communicate(timeout=seconds(base))
    except subprocess.TimeoutExpired:
        terminate(process)
        raise AssertionError(label)

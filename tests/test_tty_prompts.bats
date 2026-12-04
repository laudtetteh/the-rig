#!/usr/bin/env bats
#
# tests/test_tty_prompts.bats — issue #880
#
# A tty alone must not make the installer ask a question the caller already
# answered with flags. Before this, `confirm` was gated only on `[[ -t 0 ]]`,
# so `bash install.sh --project-only --target X --strategy merge` from a
# terminal parked on "Enable audible/visual agent notifications?" forever.
# CI never saw it because GitHub Actions gives steps a non-tty stdin.
#
# These are the two halves of the contract:
#   1. explicit flags on a pty complete with no input and state the default
#   2. a no-flag pty run still asks (the prompt is still reachable)

load timeout

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
}

teardown() { rm -rf "$TEST_ROOT"; }

@test "explicit flags on a pty complete with no input and state the notification default" {
  # The driver never writes to the pty master. Any read on that pty blocks
  # until the deadline, kills the process, and fails the test -- which is
  # exactly the #880 regression. stdout/stderr go through a pipe and are
  # drained while the process runs (install.sh output can fill a pipe buffer).
  #
  # This is the acceptance scenario from the issue: a full project install with
  # explicit flags and no --project-name/--base-branch, so the target/name/base
  # prompt sites are traversed too. The deadline is generous because a cold
  # install copies the whole template tree (a loaded machine can take a minute).
  run rig_timeout 240 python3 - "$INSTALLER" "$TEST_HOME" "$TEST_PROJECT" <<'PY'
import os, pty, select, subprocess, sys, time
installer, home, project = sys.argv[1:]

master, slave = pty.openpty()
env = dict(os.environ, HOME=home, _RIG_DRIFT_DIR=project)
process = subprocess.Popen(
    ["bash", installer, "--project-only", "--target", project,
     "--strategy", "merge", "--tracking", "repo"],
    stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    env=env, close_fds=True,
)
os.close(slave)

out = bytearray()
deadline = time.monotonic() + 210
fd = process.stdout.fileno()
while True:
    if process.poll() is not None:
        break
    if time.monotonic() > deadline:
        process.kill()
        process.wait()
        os.close(master)
        raise SystemExit("explicit-flag pty run blocked waiting for input")
    ready, _, _ = select.select([fd], [], [], 0.1)
    if ready:
        chunk = os.read(fd, 65536)
        if chunk:
            out.extend(chunk)
while True:
    chunk = os.read(fd, 65536)
    if not chunk:
        break
    out.extend(chunk)
os.close(master)
text = out.decode(errors="replace")
if process.returncode != 0:
    raise SystemExit(f"explicit-flag pty run exited {process.returncode}: {text}")

expected = "notifications: off (non-interactive, rerun with --notifications)"
if expected not in text:
    raise SystemExit(f"notification default was not stated: {text}")
# Confirmation and data prompts must be gone: the flags decided the run.
for prompt in ("What are you doing?", "Enable audible/visual agent notifications?",
               "Agent target for the project layer", "Project name (used in CLAUDE.md)?",
               "What is the base branch for this repo?"):
    if prompt in text:
        raise SystemExit(f"flag-driven pty run still prompted: {prompt}\n{text}")
PY
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/bin/rig" ]
  [ -f "$TEST_PROJECT/.rig/VERSION" ]
}

@test "a no-flag pty run still asks the notification question" {
  # Prove the interactive surface survived the fix: with no flags the
  # installer must block on the notification confirmation. The driver stops as
  # soon as the prompt is observed and kills the run, so this never waits for
  # an answer.
  run rig_timeout 60 python3 - "$INSTALLER" "$TEST_HOME" "$TEST_PROJECT" <<'PY'
import os, pty, select, subprocess, sys, time
installer, home, project = sys.argv[1:]

master, slave = pty.openpty()
env = dict(os.environ, HOME=home, _RIG_DRIFT_DIR=project)
process = subprocess.Popen(["bash", installer], stdin=slave,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           env=env, cwd=project, close_fds=True)
os.close(slave)

out = bytearray()
deadline = time.monotonic() + 30
fd = process.stdout.fileno()
seen = False
while time.monotonic() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.1)
    if ready:
        chunk = os.read(fd, 65536)
        if not chunk:
            break
        out.extend(chunk)
        if b"Enable audible/visual agent notifications?" in out:
            seen = True
            break
    if process.poll() is not None:
        break

still_running = process.poll() is None
process.kill()
process.wait()
os.close(master)
text = out.decode(errors="replace")
if not seen:
    raise SystemExit(f"no-flag pty run did not ask the notification question: {text}")
if not still_running:
    raise SystemExit(f"no-flag run exited instead of waiting for an answer: {text}")
PY
  [ "$status" -eq 0 ]
}

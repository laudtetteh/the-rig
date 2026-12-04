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
# These are the halves of the contract:
#   1. explicit flags on a pty complete with no input and state the default
#   2. a no-flag pty run still asks (the prompt is still reachable)
#   3. destructive questions default to keeping data (issue #880 review, F1/F2)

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
  run rig_timeout 300 python3 - "$INSTALLER" "$TEST_HOME" "$TEST_PROJECT" <<'PY'
import os, pty, select, subprocess, sys, time
installer, home, project = sys.argv[1:]

def run(args, deadline_seconds=210):
    master, slave = pty.openpty()
    env = dict(os.environ, HOME=home, _RIG_DRIFT_DIR=project)
    process = subprocess.Popen(["bash", installer] + args, stdin=slave,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               env=env, close_fds=True)
    os.close(slave)
    out = bytearray()
    deadline = time.monotonic() + deadline_seconds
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
    return process.returncode, out.decode(errors="replace")

prompts = ("What are you doing?", "Enable audible/visual agent notifications?",
           "Agent target for the project layer", "Project name (used in CLAUDE.md)?",
           "What is the base branch for this repo?")

# Project-only: the notifications flag is a documented no-op, so the message
# must not advertise it (issue #880 review, F3).
status, text = run(["--project-only", "--target", project,
                    "--strategy", "merge", "--tracking", "repo"])
if status != 0:
    raise SystemExit(f"project-only pty run exited {status}: {text}")
if "notifications: off (project-only run installs no notification helper)" not in text:
    raise SystemExit(f"project-only notification default was not stated: {text}")
if "rerun with --notifications" in text:
    raise SystemExit(f"project-only run advertised a no-op flag: {text}")
for prompt in prompts:
    if prompt in text:
        raise SystemExit(f"flag-driven pty run still prompted: {prompt}\n{text}")

# Global-only: the hint is valid there and must still be printed.
status, text = run(["--global-only", "--strategy", "merge"], deadline_seconds=120)
if status != 0:
    raise SystemExit(f"global-only pty run exited {status}: {text}")
if "notifications: off (non-interactive, rerun with --notifications)" not in text:
    raise SystemExit(f"global notification default was not stated: {text}")
PY
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/bin/rig" ]
  [ -f "$TEST_PROJECT/.rig/VERSION" ]
}

@test "merge into an existing committed .rig keeps it instead of silently deleting it" {
  # Issue #880 review, F1: `--project-only --target P --strategy merge` with no
  # --tracking used to fall through to stealth and then remove the in-repo
  # .rig/ with default "y" -- losing memory/ that a local-tracking install
  # never had in git. The tracker auto-detect now applies to every strategy,
  # so a repo-tracked install stays repo-tracked and the cleanup branch is
  # never reached. No input is ever written to the pty: any prompt hangs and
  # fails the test.
  mkdir -p "$TEST_PROJECT/.rig/memory"
  printf 'important project memory\n' > "$TEST_PROJECT/.rig/memory/keep-me"
  git -C "$TEST_PROJECT" add .rig
  git -C "$TEST_PROJECT" -c user.email=test@example.invalid \
    -c user.name="Test" commit -q -m "chore: seed repo-tracked .rig"

  run rig_timeout 300 python3 - "$INSTALLER" "$TEST_HOME" "$TEST_PROJECT" <<'PY'
import os, pty, select, subprocess, sys, time
installer, home, project = sys.argv[1:]

master, slave = pty.openpty()
env = dict(os.environ, HOME=home, _RIG_DRIFT_DIR=project)
process = subprocess.Popen(
    ["bash", installer, "--project-only", "--target", project,
     "--strategy", "merge"],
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
        raise SystemExit("merge pty run blocked waiting for input")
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
    raise SystemExit(f"merge pty run exited {process.returncode}: {text}")
if "Auto-detected existing tracking mode: repo" not in text:
    raise SystemExit(f"merge run did not keep repo tracking: {text}")
if "Removed stale in-repo .rig/" in text:
    raise SystemExit(f"merge run removed the existing .rig/: {text}")
PY
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.rig/memory/keep-me" ]
  [ "$(cat "$TEST_PROJECT/.rig/memory/keep-me")" = "important project memory" ]
}

@test "self-install cleanup keeps the installer source tree without a confirmation" {
  # Issue #880 review, F2: removing install.sh/templates/docs/README.md is
  # one-way and user-visible, so flags alone must not default it to "yes".
  # Reproduce the tarball flow: run the installer from inside the target
  # directory, which is not a git checkout, with stdin on a pty and no input.
  local tarball="$TEST_ROOT/tarball"
  mkdir -p "$tarball"
  cp -R "$REPO_ROOT/install.sh" "$REPO_ROOT/VERSION" "$REPO_ROOT/installer" \
        "$REPO_ROOT/templates" "$REPO_ROOT/docs" "$REPO_ROOT/CHANGELOG.md" \
        "$REPO_ROOT/README.md" "$REPO_ROOT/LICENSE" "$tarball/"

  run rig_timeout 300 python3 - "$tarball" "$TEST_HOME" <<'PY'
import os, pty, select, subprocess, sys, time
tarball, home = sys.argv[1:]

master, slave = pty.openpty()
env = dict(os.environ, HOME=home)
process = subprocess.Popen(
    ["bash", os.path.join(tarball, "install.sh"), "--project-only",
     "--target", tarball, "--project-name", "tarball",
     "--strategy", "merge", "--tracking", "repo"],
    stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    env=env, cwd=tarball, close_fds=True,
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
        raise SystemExit("self-install pty run blocked waiting for input")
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
    raise SystemExit(f"self-install pty run exited {process.returncode}: {text}")
if "Kept The Rig source files (non-interactive default: keep)" not in text:
    raise SystemExit(f"cleanup default was not stated: {text}")
PY
  [ "$status" -eq 0 ]
  [ -f "$tarball/install.sh" ]
  [ -d "$tarball/templates" ]
  [ -f "$tarball/README.md" ]
  [ -f "$tarball/CHANGELOG.md" ]
}

@test "self-install cleanup still prompts and removes when the run is interactive" {
  # Companion to the non-interactive keep default: an operator who answered
  # the intent menu is genuinely interactive, so the cleanup confirm must still
  # be reachable and still remove on "y" (issue #880 review, F2). The run uses
  # --target/--project-name/--base-branch/--tracking to skip unrelated input
  # prompts; the intent menu answer is what makes it interactive.
  local tarball="$TEST_ROOT/tarball-interactive"
  mkdir -p "$tarball"
  cp -R "$REPO_ROOT/install.sh" "$REPO_ROOT/VERSION" "$REPO_ROOT/installer" \
        "$REPO_ROOT/templates" "$REPO_ROOT/docs" "$REPO_ROOT/CHANGELOG.md" \
        "$REPO_ROOT/README.md" "$REPO_ROOT/LICENSE" "$tarball/"

  run rig_timeout 300 python3 - "$tarball" "$TEST_HOME" <<'PY'
import os, pty, select, subprocess, sys, time
tarball, home = sys.argv[1:]

master, slave = pty.openpty()
env = dict(os.environ, HOME=home)
process = subprocess.Popen(
    ["bash", os.path.join(tarball, "install.sh"), "--project-only",
     "--target", tarball, "--project-name", "tarball",
     "--base-branch", "main", "--tracking", "repo"],
    stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    env=env, cwd=tarball, close_fds=True,
)
os.close(slave)
# notification=n, intent=2 (New project), agent default, matrix confirm=y,
# then the self-install cleanup confirm=y.
os.write(master, b"n\n2\n\ny\ny\n")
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
        raise SystemExit("interactive self-install pty run blocked waiting for input")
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
    raise SystemExit(f"interactive self-install pty run exited {process.returncode}: {text}")
if "Remove these Rig source files from your project directory?" not in text:
    raise SystemExit(f"cleanup prompt was not reachable interactively: {text}")
PY
  [ "$status" -eq 0 ]
  [ ! -f "$tarball/install.sh" ]
  [ ! -d "$tarball/templates" ]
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

#!/usr/bin/env bats
#
# tests/test_rig_capture_part2.bats — bin/rig-capture (#993, split by #1077)
#
# A capture run must keep the complete output in a gitignored log and put only
# a bounded summary on stdout, while preserving the wrapped command's status.
#
# Split from tests/test_rig_capture.bats at a @test boundary (#1077): the
# summary/log contract lives in the original file and rotation plus symlink
# refusal here. Blocks are moved verbatim; setup() and the helpers are
# duplicated deliberately so this file is self-contained and runnable alone.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
# Override only for failure seeding: point the suite at a mutated copy.
CAPTURE="${RIG_CAPTURE_BIN:-$REPO_ROOT/templates/project/bin/rig-capture}"

setup() {
  PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$PROJECT/.rig/memory"
  git -C "$PROJECT" init -q
  git -C "$PROJECT" config user.email test@example.com
  git -C "$PROJECT" config user.name Test
  export RIG_CAPTURE_RIG_DIR="$PROJECT/.rig"
}

# Print the log path from a capture summary held in $output.
capture_log() {
  printf '%s\n' "$output" | sed -n 's/^rig-capture: log: //p' | tail -1
}

file_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

@test "capture: rotation prunes aged and excess logs without touching other files" {
  local dir="$PROJECT/.rig/memory/captures"
  mkdir -p "$dir"
  python3 - "$dir" <<'PY'
import os, pathlib, sys, time
directory = pathlib.Path(sys.argv[1])
for number in range(25):
    path = directory / f"20260101T000000Z-old-{number}.log"
    path.write_text("old\n")
    os.utime(path, (time.time() - 7200, time.time() - 7200))
aged = directory / "20250101T000000Z-aged.log"
aged.write_text("aged\n")
os.utime(aged, (time.time() - 31 * 86400, time.time() - 31 * 86400))
(directory / "20260101T000000Z-recent.log").write_text("possibly active\n")
(directory / "notes.txt").write_text("keep\n")
PY
  printf 'outside\n' > "$BATS_TEST_TMPDIR/outside"
  ln -s "$BATS_TEST_TMPDIR/outside" "$dir/20250101T000000Z-link.log"

  run bash "$CAPTURE" -- echo current
  [ "$status" -eq 0 ]
  local current
  current="$(capture_log)"
  [ -f "$current" ]
  [ ! -e "$dir/20250101T000000Z-aged.log" ]
  [ -f "$dir/20260101T000000Z-recent.log" ]
  [ -L "$dir/20250101T000000Z-link.log" ]
  [ "$(cat "$BATS_TEST_TMPDIR/outside")" = outside ]
  [ -f "$dir/notes.txt" ]
  [ "$(find "$dir" -maxdepth 1 -type f -name '*.log' | wc -l | tr -d ' ')" -eq 20 ]
}

@test "capture: rotation trims old log bytes and keeps the current full log" {
  local dir="$PROJECT/.rig/memory/captures"
  mkdir -p "$dir"
  python3 - "$dir" <<'PY'
import os, pathlib, sys, time
directory = pathlib.Path(sys.argv[1])
for number in range(2):
    path = directory / f"20260101T000000Z-large-{number}.log"
    with path.open("wb") as handle:
        handle.truncate(60 * 1024 * 1024)
    os.utime(path, (time.time() - 7200, time.time() - 7200))
PY

  run bash "$CAPTURE" -- printf 'complete\n'
  [ "$status" -eq 0 ]
  local current
  current="$(capture_log)"
  [ "$(cat "$current")" = complete ]
  [ "$(find "$dir" -maxdepth 1 -type f -name '20260101T000000Z-large-*.log' | wc -l | tr -d ' ')" -eq 1 ]
}

@test "capture: a symlinked captures directory cannot rotate outside Rig" {
  local outside="$BATS_TEST_TMPDIR/outside-captures"
  mkdir -p "$outside"
  printf 'keep outside\n' > "$outside/20250101T000000Z-old.log"
  python3 - "$outside/20250101T000000Z-old.log" <<'PY'
import os, sys, time
os.utime(sys.argv[1], (time.time() - 31 * 86400, time.time() - 31 * 86400))
PY
  ln -s "$outside" "$PROJECT/.rig/memory/captures"

  run bash "$CAPTURE" -- echo current
  [ "$status" -eq 69 ]
  [[ "$output" == *"capture directory is symlinked"* ]] || return 1
  [ "$(cat "$outside/20250101T000000Z-old.log")" = "keep outside" ]
}

@test "capture: a symlinked memory directory creates nothing outside Rig" {
  local outside="$BATS_TEST_TMPDIR/outside-memory"
  mkdir -p "$outside"
  rmdir "$PROJECT/.rig/memory"
  ln -s "$outside" "$PROJECT/.rig/memory"

  run bash "$CAPTURE" -- echo current
  [ "$status" -eq 69 ]
  [[ "$output" == *"capture directory is symlinked"* ]] || return 1
  [ ! -e "$outside/captures" ]
}

@test "capture: a symlinked Rig directory cannot rotate outside logs" {
  local outside="$BATS_TEST_TMPDIR/outside-rig"
  mkdir -p "$outside/memory/captures"
  printf 'keep outside\n' > "$outside/memory/captures/20250101T000000Z-old.log"
  python3 - "$outside/memory/captures/20250101T000000Z-old.log" <<'PY'
import os, sys, time
os.utime(sys.argv[1], (time.time() - 31 * 86400, time.time() - 31 * 86400))
PY
  ln -s "$outside" "$BATS_TEST_TMPDIR/rig-link"
  export RIG_CAPTURE_RIG_DIR="$BATS_TEST_TMPDIR/rig-link"

  run bash "$CAPTURE" -- echo current
  [ "$status" -eq 69 ]
  [[ "$output" == *"capture directory is symlinked"* ]] || return 1
  [ "$(cat "$outside/memory/captures/20250101T000000Z-old.log")" = "keep outside" ]
}

@test "capture: swapping captures to a symlink during the command cannot rotate outside logs" {
  local outside="$BATS_TEST_TMPDIR/outside-after-start"
  local captures="$PROJECT/.rig/memory/captures"
  mkdir -p "$outside" "$captures"
  printf 'keep outside\n' > "$outside/20250101T000000Z-old.log"
  python3 - "$outside/20250101T000000Z-old.log" <<'PY'
import os, sys, time
os.utime(sys.argv[1], (time.time() - 31 * 86400, time.time() - 31 * 86400))
PY

  run bash "$CAPTURE" -- python3 -c '
import os, sys
captures, outside = sys.argv[1:]
os.rename(captures, captures + ".parked")
os.symlink(outside, captures)
' "$captures" "$outside"
  [ "$status" -eq 0 ]
  [ -L "$captures" ]
  [ "$(cat "$outside/20250101T000000Z-old.log")" = "keep outside" ]
  [[ "$output" == *"could not rotate old capture logs"* ]] || return 1
}

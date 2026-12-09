#!/usr/bin/env bats
#
# tests/test_rig_capture.bats — bin/rig-capture (#993)
#
# A capture run must keep the complete output in a gitignored log and put only
# a bounded summary on stdout, while preserving the wrapped command's status.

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

@test "capture: 5000-line output is bounded and the full log is retrievable" {
  run bash "$CAPTURE" -- seq 1 5000
  [ "$status" -eq 0 ]
  local summary="$output"

  local log summary_lines
  log="$(capture_log)"
  [ -n "$log" ]
  [ -f "$log" ]
  [[ "$log" == /* ]] || return 1

  # The full log is complete.
  [ "$(wc -l < "$log" | tr -d ' ')" -eq 5000 ]
  seq 1 5000 > "$BATS_TEST_TMPDIR/expected"
  run cmp -s "$log" "$BATS_TEST_TMPDIR/expected"
  [ "$status" -eq 0 ]

  # The summary is bounded, states the counts, and names the omitted region.
  summary_lines="$(printf '%s\n' "$summary" | wc -l | tr -d ' ')"
  [ "$summary_lines" -lt 200 ]
  [[ "$summary" == *"rig-capture: output: 5000 lines"* ]] || return 1
  [[ "$summary" == *"4920 lines omitted"* ]] || return 1
  [[ "$summary" == *"--- first 40 lines ---"* ]] || return 1
  [[ "$summary" == *"--- last 40 lines ---"* ]] || return 1
}

@test "capture: small output is printed in full and is not truncated" {
  cat > "$BATS_TEST_TMPDIR/small.sh" <<'SH'
printf 'alpha\nbeta\ngamma\n'
SH

  run bash "$CAPTURE" -- bash "$BATS_TEST_TMPDIR/small.sh"
  [ "$status" -eq 0 ]

  [[ "$output" == *"rig-capture: output: 3 lines"* ]] || return 1
  [[ "$output" == *"alpha"* ]] || return 1
  [[ "$output" == *"beta"* ]] || return 1
  [[ "$output" == *"gamma"* ]] || return 1
  [[ "$output" != *"lines omitted"* ]] || return 1
  [[ "$output" != *"summary:"* ]] || return 1
}

@test "capture: a failing command preserves its exit code and the summary names it" {
  cat > "$BATS_TEST_TMPDIR/failing.sh" <<'SH'
echo "output from the failing command"
exit 7
SH

  run bash "$CAPTURE" -- bash "$BATS_TEST_TMPDIR/failing.sh"
  [ "$status" -eq 7 ]

  [[ "$output" == *"rig-capture: exit: 7"* ]] || return 1
  [[ "$output" == *"rig-capture: exit 7"* ]] || return 1
  [[ "$output" == *"output from the failing command"* ]] || return 1
}

@test "capture: git add -A stages nothing from the captures directory" {
  run bash "$CAPTURE" -- echo captured-output
  [ "$status" -eq 0 ]

  local log gitignore
  log="$(capture_log)"
  [ -f "$log" ]
  [ "$(file_mode "$log")" = "600" ]
  gitignore="$PROJECT/.rig/memory/captures/.gitignore"
  [ -f "$gitignore" ]
  [ "$(cat "$gitignore")" = "$(printf '*\n!.gitignore')" ]

  run git -C "$PROJECT" check-ignore -q "${log#"$PROJECT"/}"
  [ "$status" -eq 0 ]

  run git -C "$PROJECT" add -A
  [ "$status" -eq 0 ]
  run git -C "$PROJECT" diff --cached --name-only
  [ "$status" -eq 0 ]
  [[ "$output" != *"captures/"*".log"* ]] || return 1
}

@test "capture: error lines from the middle of the output appear in the summary" {
  cat > "$BATS_TEST_TMPDIR/noisy.sh" <<'SH'
i=1
while [ "$i" -le 200 ]; do
  if [ "$i" -eq 100 ]; then
    echo "not ok 1 - middle failure"
  else
    echo "line $i"
  fi
  i=$((i + 1))
done
SH

  run bash "$CAPTURE" -- bash "$BATS_TEST_TMPDIR/noisy.sh"
  [ "$status" -eq 0 ]

  [[ "$output" == *"failure lines (1 matched"* ]] || return 1
  [[ "$output" == *"L100: not ok 1 - middle failure"* ]] || return 1
}

@test "capture: secret-shaped tokens stay in the log but never in the summary" {
  local token="AKIAIOSFODNN7EXAMPLE"
  cat > "$BATS_TEST_TMPDIR/secret.sh" <<SH
echo "head $token"
i=2
while [ "\$i" -le 200 ]; do
  if [ "\$i" -eq 100 ]; then
    echo "not ok 1 - leaked $token"
  else
    echo "line \$i"
  fi
  i=\$((i + 1))
done
echo "tail $token"
SH

  run bash "$CAPTURE" -- bash "$BATS_TEST_TMPDIR/secret.sh"
  [ "$status" -eq 0 ]
  local summary="$output"

  local log
  log="$(capture_log)"
  [ -f "$log" ]
  run grep -Fq "$token" "$log"
  [ "$status" -eq 0 ]

  [[ "$summary" != *"$token"* ]] || return 1
  [[ "$summary" == *"[REDACTED]"* ]] || return 1
  [[ "$summary" == *"L100: not ok 1 - leaked [REDACTED]"* ]] || return 1
}

@test "capture: --lines narrows the head and tail and above 40 is refused" {
  cat > "$BATS_TEST_TMPDIR/lines.sh" <<'SH'
i=1
while [ "$i" -le 100 ]; do
  echo "line $i"
  i=$((i + 1))
done
SH

  run bash "$CAPTURE" --lines 5 -- bash "$BATS_TEST_TMPDIR/lines.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"--- first 5 lines ---"* ]] || return 1
  [[ "$output" == *"line 5"* ]] || return 1
  [[ "$output" != *"line 6"* ]] || return 1
  [[ "$output" == *"--- 90 lines omitted"* ]] || return 1
  [[ "$output" == *"--- last 5 lines ---"* ]] || return 1

  run bash "$CAPTURE" --lines 41 -- echo hi
  [ "$status" -eq 64 ]
  [[ "$output" == *"between 1 and 40"* ]] || return 1
}

@test "capture: the bounded summary clips lines to 400 characters, log keeps them whole" {
  cat > "$BATS_TEST_TMPDIR/longline.sh" <<'SH'
echo short
awk 'BEGIN { for (i = 0; i < 4000; i++) printf "x"; print "" }'
i=3
while [ "$i" -le 120 ]; do
  echo "line $i"
  i=$((i + 1))
done
SH

  run bash "$CAPTURE" -- bash "$BATS_TEST_TMPDIR/longline.sh"
  [ "$status" -eq 0 ]

  local log maxlen
  log="$(capture_log)"
  [ -n "$log" ]
  # Every line in the summary is at most 400 characters, ellipsis included.
  maxlen="$(printf '%s\n' "$output" | awk '{ if (length($0) > m) m = length($0) } END { print m }')"
  [ "$maxlen" -le 400 ]
  [[ "$output" == *"..."* ]] || return 1

  # The full log still holds the original 4000-character line.
  [ "$(awk 'length($0) > m { m = length($0) } END { print m }' "$log")" -eq 4000 ]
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

@test "capture: upgrade rollback removes the new executable and refuses nothing" {
  local project="$BATS_TEST_TMPDIR/rollback-project"
  local old="$BATS_TEST_TMPDIR/installer-v1.29.2"
  mkdir -p "$project" "$old"
  git -C "$project" init -q
  git -C "$project" config user.email test@example.com
  git -C "$project" config user.name Test
  git -C "$project" commit -q --allow-empty -m init
  git -C "$REPO_ROOT" archive v1.29.2 | tar -xf - -C "$old"

  run bash "$old/install.sh" --project-only --target "$project" --project-name Fixture \
    --tracking repo --strategy merge --project-agent claude </dev/null
  [ "$status" -eq 0 ]
  [ ! -e "$project/bin/rig-capture" ]

  run bash "$REPO_ROOT/install.sh" --project-only --target "$project" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent claude </dev/null
  [ "$status" -eq 0 ]
  [ -x "$project/bin/rig-capture" ]

  # The dry-run must accept every path the upgrade created.
  local dry id
  dry="$("$project/bin/rig" upgrade rollback --last --dry-run --json 2>/dev/null)"
  id="$(printf '%s' "$dry" | python3 -c 'import json,sys; print(json.load(sys.stdin)["rollback_id"])')"
  [ -n "$id" ]
  printf '%s' "$dry" | python3 -c '
import json, sys
refused = json.load(sys.stdin)["refused"]
assert refused == [], refused
'

  run "$project/bin/rig" upgrade rollback --last --confirm "$id"
  [ "$status" -eq 0 ]
  [[ "$output" != *"path is not a Rig-managed rollback target"* ]] || return 1
  [ ! -e "$project/bin/rig-capture" ]
}

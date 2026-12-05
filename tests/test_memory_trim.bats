#!/usr/bin/env bats

# Issue #700: /rig-wrap reads progress-keep and errors-keep from the project
# CLAUDE.md, defaults to 20 / 30, and supports an explicit `off` that moves
# nothing and preserves complete archives.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WRAP="$REPO_ROOT/templates/project/.claude/commands/rig-wrap.md"
  TEST_ROOT="$(mktemp -d)"
  REPO="$TEST_ROOT/repo"
  RIG="$TEST_ROOT/rig"
  mkdir -p "$REPO/bin" "$RIG/memory"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$REPO/bin/rig-config"
  chmod +x "$REPO/bin/rig-config"
  BLOCK="$TEST_ROOT/trim.sh"
  sed -n '/^# memory-trim:start$/,/^# memory-trim:end$/p' "$WRAP" > "$BLOCK"
}

teardown() { rm -rf "$TEST_ROOT"; }

write_settings() {
  local progress="$1" errors="$2"
  {
    printf '## Project settings\n\n```\n'
    if [ "$progress" != "absent" ]; then printf 'progress-keep: %s\n' "$progress"; fi
    if [ "$errors" != "absent" ]; then printf 'errors-keep: %s\n' "$errors"; fi
    printf '```\n'
  } > "$REPO/CLAUDE.md"
}

write_entries() {
  local file="$1" count="$2" prefix="$3" index
  {
    printf '# Log\n\n'
    for ((index = 1; index <= count; index++)); do
      printf '## [2026-01-01] — %s %d\n\n- bullet %d\n\n' "$prefix" "$index" "$index"
    done
  } > "$file"
  printf '%s\n' "$file"
}

count_entries() {
  grep -c '^## ' "$1"
}

run_trim() {
  local target="${1:-all}"
  run env REPO="$REPO" RIG_DIR="$RIG" MEMORY_TRIM_TARGET="$target" bash "$BLOCK"
}

expect_output() {
  case "$output" in
    *"$1"*) return 0 ;;
    *) printf 'missing %s in:\n%s\n' "$1" "$output" >&2; return 1 ;;
  esac
}

@test "ordinary trim uses defaults, moves only the oldest entries, and preserves archives" {
  write_settings absent absent
  write_entries "$RIG/memory/PROGRESS.md" 21 progress >/dev/null
  write_entries "$RIG/memory/ERRORS.md" 31 errors >/dev/null
  printf '## archived-older-progress\n\nold progress\n' > "$RIG/memory/PROGRESS_archive.md"
  printf '## archived-older-errors\n\nold errors\n' > "$RIG/memory/ERRORS_archive.md"

  run_trim all

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 21 entries; kept 20, moved 1 -> $RIG/memory/PROGRESS_archive.md (archive now 2 entries)"
  expect_output "ERRORS.md: 31 entries; kept 30, moved 1 -> $RIG/memory/ERRORS_archive.md (archive now 2 entries)"
  [ "$(count_entries "$RIG/memory/PROGRESS.md")" -eq 20 ]
  [ "$(count_entries "$RIG/memory/ERRORS.md")" -eq 30 ]
  [ "$(count_entries "$RIG/memory/PROGRESS_archive.md")" -eq 2 ]
  [ "$(count_entries "$RIG/memory/ERRORS_archive.md")" -eq 2 ]
  grep -Fq 'archived-older-progress' "$RIG/memory/PROGRESS_archive.md"
  grep -Fq 'archived-older-errors' "$RIG/memory/ERRORS_archive.md"
  grep -Fq 'progress 21' "$RIG/memory/PROGRESS_archive.md"
  grep -Fq 'errors 31' "$RIG/memory/ERRORS_archive.md"
  grep -Fq '<!-- archived ' "$RIG/memory/PROGRESS.md"
  grep -Fq 'NEW ENTRIES GO ABOVE THIS LINE' "$RIG/memory/ERRORS.md"
}

@test "boundary counts at the limit are untouched; one over trims exactly one" {
  write_settings absent absent
  write_entries "$RIG/memory/PROGRESS.md" 20 progress >/dev/null
  write_entries "$RIG/memory/ERRORS.md" 30 errors >/dev/null

  run_trim all

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 20 entries; no trim (limit 20); archive: $RIG/memory/PROGRESS_archive.md (absent)"
  expect_output "ERRORS.md: 30 entries; no trim (limit 30); archive: $RIG/memory/ERRORS_archive.md (absent)"
  [ ! -e "$RIG/memory/PROGRESS_archive.md" ]
  [ ! -e "$RIG/memory/ERRORS_archive.md" ]
  [ "$(count_entries "$RIG/memory/PROGRESS.md")" -eq 20 ]
  [ "$(count_entries "$RIG/memory/ERRORS.md")" -eq 30 ]

  write_entries "$RIG/memory/PROGRESS.md" 21 progress >/dev/null
  write_entries "$RIG/memory/ERRORS.md" 31 errors >/dev/null

  run_trim all

  [ "$status" -eq 0 ]
  expect_output "kept 20, moved 1"
  expect_output "kept 30, moved 1"
  [ "$(count_entries "$RIG/memory/PROGRESS.md")" -eq 20 ]
  [ "$(count_entries "$RIG/memory/ERRORS.md")" -eq 30 ]
  [ "$(count_entries "$RIG/memory/PROGRESS_archive.md")" -eq 1 ]
  [ "$(count_entries "$RIG/memory/ERRORS_archive.md")" -eq 1 ]
}

@test "disabled mode moves nothing and never touches a complete archive" {
  write_settings off off
  write_entries "$RIG/memory/PROGRESS.md" 25 progress >/dev/null
  write_entries "$RIG/memory/ERRORS.md" 35 errors >/dev/null
  printf '## archived-older-progress\n\nkeep me\n' > "$RIG/memory/PROGRESS_archive.md"
  printf '## archived-older-errors\n\nkeep me too\n' > "$RIG/memory/ERRORS_archive.md"
  cp "$RIG/memory/PROGRESS_archive.md" "$TEST_ROOT/progress-archive-before"
  cp "$RIG/memory/ERRORS_archive.md" "$TEST_ROOT/errors-archive-before"

  run_trim all

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 25 entries; disabled by progress-keep: off; nothing moved; archive preserved at $RIG/memory/PROGRESS_archive.md (1 entries)"
  expect_output "ERRORS.md: 35 entries; disabled by errors-keep: off; nothing moved; archive preserved at $RIG/memory/ERRORS_archive.md (1 entries)"
  [ "$(count_entries "$RIG/memory/PROGRESS.md")" -eq 25 ]
  [ "$(count_entries "$RIG/memory/ERRORS.md")" -eq 35 ]
  cmp -s "$RIG/memory/PROGRESS_archive.md" "$TEST_ROOT/progress-archive-before"
  cmp -s "$RIG/memory/ERRORS_archive.md" "$TEST_ROOT/errors-archive-before"
}

@test "disabled progress still trims errors and vice versa" {
  write_settings off 30
  write_entries "$RIG/memory/PROGRESS.md" 25 progress >/dev/null
  write_entries "$RIG/memory/ERRORS.md" 31 errors >/dev/null

  run_trim all

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 25 entries; disabled by progress-keep: off"
  expect_output "ERRORS.md: 31 entries; kept 30, moved 1"
  [ "$(count_entries "$RIG/memory/PROGRESS.md")" -eq 25 ]
  [ "$(count_entries "$RIG/memory/ERRORS.md")" -eq 30 ]
  [ ! -e "$RIG/memory/PROGRESS_archive.md" ]
}

@test "custom positive limits are honored" {
  write_settings 3 5
  write_entries "$RIG/memory/PROGRESS.md" 5 progress >/dev/null
  write_entries "$RIG/memory/ERRORS.md" 7 errors >/dev/null

  run_trim all

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 5 entries; kept 3, moved 2"
  expect_output "ERRORS.md: 7 entries; kept 5, moved 2"
  [ "$(count_entries "$RIG/memory/PROGRESS.md")" -eq 3 ]
  [ "$(count_entries "$RIG/memory/ERRORS.md")" -eq 5 ]
  [ "$(count_entries "$RIG/memory/PROGRESS_archive.md")" -eq 2 ]
  [ "$(count_entries "$RIG/memory/ERRORS_archive.md")" -eq 2 ]
}

@test "zero and non-positive limits are refused without moving anything" {
  write_settings 0 'off'
  write_entries "$RIG/memory/PROGRESS.md" 21 progress >/dev/null
  cp "$RIG/memory/PROGRESS.md" "$TEST_ROOT/progress-before"

  run_trim progress

  [ "$status" -ne 0 ]
  expect_output "progress-keep must be a positive integer or off"
  cmp -s "$RIG/memory/PROGRESS.md" "$TEST_ROOT/progress-before"
  [ ! -e "$RIG/memory/PROGRESS_archive.md" ]

  write_settings '-1' 30
  run_trim progress

  [ "$status" -ne 0 ]
  expect_output "progress-keep must be a positive integer or off"
  [ ! -e "$RIG/memory/PROGRESS_archive.md" ]
}

@test "target progress leaves ERRORS untouched" {
  write_settings absent absent
  write_entries "$RIG/memory/PROGRESS.md" 21 progress >/dev/null
  write_entries "$RIG/memory/ERRORS.md" 31 errors >/dev/null
  cp "$RIG/memory/ERRORS.md" "$TEST_ROOT/errors-before"

  run_trim progress

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 21 entries; kept 20, moved 1"
  cmp -s "$RIG/memory/ERRORS.md" "$TEST_ROOT/errors-before"
  [ ! -e "$RIG/memory/ERRORS_archive.md" ]
}

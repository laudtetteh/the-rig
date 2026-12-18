#!/usr/bin/env bats

# Issue #700: /rig-session-end reads progress-keep and errors-keep from the project
# CLAUDE.md, defaults to 20 / 30, and supports an explicit `off` that moves
# nothing and preserves complete archives. The fixtures are the shipped memory
# templates, so fenced examples, instructional headings, and the entry marker
# are exercised exactly as users receive them.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WRAP="$REPO_ROOT/templates/project/.claude/commands/rig-session-end.md"
  TEST_ROOT="$(mktemp -d)"
  REPO="$TEST_ROOT/repo"
  RIG="$TEST_ROOT/rig"
  mkdir -p "$REPO/bin" "$RIG/memory"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$REPO/bin/rig-config"
  chmod +x "$REPO/bin/rig-config"
  cp "$REPO_ROOT/templates/project/.rig/memory/PROGRESS.md" "$RIG/memory/PROGRESS.md"
  cp "$REPO_ROOT/templates/project/.rig/memory/ERRORS.md" "$RIG/memory/ERRORS.md"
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

insert_entries() {
  local file="$1" count="$2" prefix="$3"
  python3 - "$file" "$count" "$prefix" <<'PY'
import sys

path, count, prefix = sys.argv[1], int(sys.argv[2]), sys.argv[3]
lines = open(path, encoding="utf-8").read().splitlines(keepends=True)
if path.endswith("PROGRESS.md"):
    marker = "<!-- Add entries above this line, newest first -->"
    insertion = next(i for i, line in enumerate(lines) if line.strip() == marker)
else:
    marker = "<!-- Add new entries below this line, newest first -->"
    insertion = next(i for i, line in enumerate(lines) if line.strip() == marker) + 1
block = []
for number in range(1, count + 1):
    block.append("## [2026-01-01] — %s %d\n\n- bullet %d\n\n"
                 % (prefix, number, number))
lines[insertion:insertion] = block
open(path, "w", encoding="utf-8").writelines(lines)
PY
}

insert_legacy_entries() {
  local file="$1" count="$2" prefix="$3"
  python3 - "$file" "$count" "$prefix" <<'PY'
import sys

path, count, prefix = sys.argv[1], int(sys.argv[2]), sys.argv[3]
lines = open(path, encoding="utf-8").read().splitlines(keepends=True)
marker = "<!-- Add entries above this line, newest first -->"
insertion = next(i for i, line in enumerate(lines) if line.strip() == marker)
block = []
for number in range(1, count + 1):
    block.append("## 2026-01-01 — %s %d\n\n- bullet %d\n\n"
                 % (prefix, number, number))
lines[insertion:insertion] = block
open(path, "w", encoding="utf-8").writelines(lines)
PY
}

insert_fenced_entry() {
  local file="$1"
  python3 - "$file" <<'PY'
import sys

path = sys.argv[1]
lines = open(path, encoding="utf-8").read().splitlines(keepends=True)
marker = "<!-- Add entries above this line, newest first -->"
insertion = next(i for i, line in enumerate(lines) if line.strip() == marker)
entry = (
    "## [2026-01-02] — newest entry\n\n"
    "- kept\n\n"
    "## [2026-01-01] — oldest entry with a fence\n\n"
    "- the fence is part of one entry\n\n"
    "```bash\n"
    "## this heading is inside a fence\n"
    "echo hello\n"
    "```\n\n"
)
lines[insertion:insertion] = [entry]
open(path, "w", encoding="utf-8").writelines(lines)
PY
}

count_entries() {
  grep -cE '^## (\[[0-9]{4}-[0-9]{2}-[0-9]{2}\]|[0-9]{4}-[0-9]{2}-[0-9]{2}\b)' "$1" || true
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

@test "ordinary trim uses shipped templates, defaults, and preserves archives" {
  write_settings absent absent
  insert_entries "$RIG/memory/PROGRESS.md" 21 progress
  insert_entries "$RIG/memory/ERRORS.md" 31 errors
  printf '## [2025-01-01] — archived-older-progress\n\nold progress\n' \
    > "$RIG/memory/PROGRESS_archive.md"
  printf '## [2025-01-01] — archived-older-errors\n\nold errors\n' \
    > "$RIG/memory/ERRORS_archive.md"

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
  grep -Fq '<!-- Add entries above this line, newest first -->' "$RIG/memory/PROGRESS.md"
  grep -Fq '<!-- Add new entries below this line, newest first -->' "$RIG/memory/ERRORS.md"
  grep -Fq '## Format' "$RIG/memory/PROGRESS.md"
  grep -Fq '## Format' "$RIG/memory/ERRORS.md"
  grep -Fq '## Example entry' "$RIG/memory/ERRORS.md"
  if grep -Fq '## Format' "$RIG/memory/PROGRESS_archive.md"; then return 1; fi
  if grep -Fq '## Example entry' "$RIG/memory/ERRORS_archive.md"; then return 1; fi
}

@test "boundary counts at the limit are untouched; one over trims exactly one" {
  write_settings absent absent
  insert_entries "$RIG/memory/PROGRESS.md" 20 progress
  insert_entries "$RIG/memory/ERRORS.md" 30 errors

  run_trim all

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 20 entries; no trim (limit 20); archive: $RIG/memory/PROGRESS_archive.md (absent)"
  expect_output "ERRORS.md: 30 entries; no trim (limit 30); archive: $RIG/memory/ERRORS_archive.md (absent)"
  [ ! -e "$RIG/memory/PROGRESS_archive.md" ]
  [ ! -e "$RIG/memory/ERRORS_archive.md" ]

  insert_entries "$RIG/memory/PROGRESS.md" 1 extra
  insert_entries "$RIG/memory/ERRORS.md" 1 extra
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
  insert_entries "$RIG/memory/PROGRESS.md" 25 progress
  insert_entries "$RIG/memory/ERRORS.md" 35 errors
  printf '## [2025-01-01] — archived-older-progress\n\nkeep me\n' \
    > "$RIG/memory/PROGRESS_archive.md"
  printf '## [2025-01-01] — archived-older-errors\n\nkeep me too\n' \
    > "$RIG/memory/ERRORS_archive.md"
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
  insert_entries "$RIG/memory/PROGRESS.md" 25 progress
  insert_entries "$RIG/memory/ERRORS.md" 31 errors

  run_trim all

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 25 entries; disabled by progress-keep: off"
  expect_output "ERRORS.md: 31 entries; kept 30, moved 1"
  [ "$(count_entries "$RIG/memory/PROGRESS.md")" -eq 25 ]
  [ "$(count_entries "$RIG/memory/ERRORS.md")" -eq 30 ]
  [ ! -e "$RIG/memory/PROGRESS_archive.md" ]
}

@test "custom positive limits are honored on shipped templates" {
  write_settings 3 5
  insert_entries "$RIG/memory/PROGRESS.md" 5 progress
  insert_entries "$RIG/memory/ERRORS.md" 7 errors

  run_trim all

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 5 entries; kept 3, moved 2"
  expect_output "ERRORS.md: 7 entries; kept 5, moved 2"
  [ "$(count_entries "$RIG/memory/PROGRESS.md")" -eq 3 ]
  [ "$(count_entries "$RIG/memory/ERRORS.md")" -eq 5 ]
  [ "$(count_entries "$RIG/memory/PROGRESS_archive.md")" -eq 2 ]
  [ "$(count_entries "$RIG/memory/ERRORS_archive.md")" -eq 2 ]
}

@test "zero, negative, and present-but-empty limits are refused without moving anything" {
  write_settings 0 off
  insert_entries "$RIG/memory/PROGRESS.md" 21 progress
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

  write_settings '' 30
  run_trim progress

  [ "$status" -ne 0 ]
  expect_output "progress-keep must be a positive integer or off"
  [ ! -e "$RIG/memory/PROGRESS_archive.md" ]
}

@test "progress-keep: 1 moves a whole fenced entry and never splits its fence" {
  write_settings 1 30
  insert_fenced_entry "$RIG/memory/PROGRESS.md"

  run_trim progress

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 2 entries; kept 1, moved 1"
  [ "$(count_entries "$RIG/memory/PROGRESS.md")" -eq 1 ]
  [ "$(count_entries "$RIG/memory/PROGRESS_archive.md")" -eq 1 ]
  grep -Fq '## this heading is inside a fence' "$RIG/memory/PROGRESS_archive.md"
  grep -Fq 'echo hello' "$RIG/memory/PROGRESS_archive.md"
  grep -Fq '```' "$RIG/memory/PROGRESS_archive.md"
  if grep -Fq '## this heading is inside a fence' "$RIG/memory/PROGRESS.md"; then return 1; fi
}

@test "target progress leaves ERRORS untouched" {
  write_settings absent absent
  insert_entries "$RIG/memory/PROGRESS.md" 21 progress
  insert_entries "$RIG/memory/ERRORS.md" 31 errors
  cp "$RIG/memory/ERRORS.md" "$TEST_ROOT/errors-before"

  run_trim progress

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 21 entries; kept 20, moved 1"
  cmp -s "$RIG/memory/ERRORS.md" "$TEST_ROOT/errors-before"
  [ ! -e "$RIG/memory/ERRORS_archive.md" ]
}

@test "legacy unbracketed dated headings are trimmed and the marker is preserved" {
  write_settings absent absent
  insert_legacy_entries "$RIG/memory/PROGRESS.md" 21 legacy

  run_trim progress

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 21 entries; kept 20, moved 1"
  [ "$(count_entries "$RIG/memory/PROGRESS.md")" -eq 20 ]
  [ "$(count_entries "$RIG/memory/PROGRESS_archive.md")" -eq 1 ]
  grep -Fq 'legacy 21' "$RIG/memory/PROGRESS_archive.md"
  grep -Fq '<!-- Add entries above this line, newest first -->' "$RIG/memory/PROGRESS.md"
}

@test "a markerless memory file does not archive its previous trim stub" {
  write_settings absent absent
  {
    printf '# Private log\n\n'
    for ((index = 1; index <= 21; index++)); do
      printf '## [2026-01-01] — entry %d\n\n- bullet %d\n\n' "$index" "$index"
    done
    printf '<!-- archived 2025-01-01: 1 entries moved to PROGRESS_archive.md. Topics: old -->\n'
  } > "$RIG/memory/PROGRESS.md"

  run_trim progress

  [ "$status" -eq 0 ]
  expect_output "PROGRESS.md: 21 entries; kept 20, moved 1"
  [ "$(count_entries "$RIG/memory/PROGRESS.md")" -eq 20 ]
  [ "$(count_entries "$RIG/memory/PROGRESS_archive.md")" -eq 1 ]
  if grep -Fq 'archived 2025-01-01' "$RIG/memory/PROGRESS_archive.md"; then return 1; fi
  grep -Fq 'archived ' "$RIG/memory/PROGRESS.md"
}

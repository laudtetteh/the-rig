#!/usr/bin/env bats
#
# tests/test_approved_apply_helper.bats — #1201
#
# Focused contract and behavior tests for the /rig-self-improve approved-apply
# reference generator and the temporary single-use human-run script it emits.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND="$REPO_ROOT/templates/project/.claude/commands/rig-self-improve.md"

extract_generator() {
  local source="$1" out="$2"
  awk '
    /^<!-- rig-self-improve-apply-generate:start -->$/ { wanted = 1; next }
    wanted && /^```bash$/ { code = 1; next }
    code && /^```$/ { exit }
    code { print }
  ' "$source" > "$out"
  [ -s "$out" ]
}

setup() {
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  mkdir -p "$TEST_HOME"
  GEN="$TEST_ROOT/generator.sh"
  extract_generator "$COMMAND" "$GEN"
  OLD="$TEST_ROOT/old.block"
  NEW="$TEST_ROOT/new.block"
  BACKUP="$TEST_ROOT/backup.bak"
  SCRIPT="$TEST_ROOT/apply.sh"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

sha256() {
  python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$1"
}

mode_of() {
  python3 -c 'import os,stat,sys; print(oct(stat.S_IMODE(os.stat(sys.argv[1]).st_mode)))' "$1"
}

seed_case() {
  local target="$1"
  mkdir -p "$(dirname "$target")"
  cat > "$target" <<'EOF'
# Rules
old approved block
keep this line
EOF
  chmod 0640 "$target"
  cat > "$OLD" <<'EOF'
old approved block
EOF
  cat > "$NEW" <<'EOF'
new approved block
EOF
}

generate_for() {
  local target="$1" old="$2" new="$3" backup_path="$4" script_path="$5"
  local digest
  digest="$(sha256 "$target")"
  run env \
    APPROVED_APPLY_TARGET="$target" \
    APPROVED_APPLY_OLD_BLOCK="$old" \
    APPROVED_APPLY_NEW_BLOCK="$new" \
    APPROVED_APPLY_SOURCE_SHA256="$digest" \
    APPROVED_APPLY_BACKUP="$backup_path" \
    APPROVED_APPLY_SCRIPT="$script_path" \
    bash "$GEN"
}

@test "exact approved replacement succeeds when the precondition matches" {
  local target="$TEST_ROOT/project/CLAUDE.md"
  seed_case "$target"
  cp "$target" "$TEST_ROOT/original"
  local original_sha original_mode
  original_sha="$(sha256 "$target")"
  original_mode="$(mode_of "$target")"

  generate_for "$target" "$OLD" "$NEW" "$BACKUP" "$SCRIPT"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Fq "target: $target"
  printf '%s' "$output" | grep -Fq "backup: $BACKUP"
  printf '%s' "$output" | grep -Fq "script: $SCRIPT"
  printf '%s' "$output" | grep -Fq "source_sha256: $original_sha"
  printf '%s' "$output" | grep -Fq "Only the human runs the generated script"
  [ -x "$SCRIPT" ]
  # Generating the helper alone must not modify the target.
  [ "$(sha256 "$target")" = "$original_sha" ]

  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Fq "applied: $target"
  printf '%s' "$output" | grep -Fq "source_sha256: $original_sha"
  printf '%s' "$output" | grep -Fq "backup_sha256: $original_sha"
  printf '%s' "$output" | grep -Fq "human-only:"
  cat > "$TEST_ROOT/expected" <<'EOF'
# Rules
new approved block
keep this line
EOF
  cmp -s "$target" "$TEST_ROOT/expected"
  [ "$(mode_of "$target")" = "$original_mode" ]
  cmp -s "$BACKUP" "$TEST_ROOT/original"
}

@test "the original target is backed up before any write" {
  if [ "$(id -u)" -eq 0 ]; then
    skip "read-only directory check needs a non-root user"
  fi
  local target="$TEST_ROOT/project/CLAUDE.md"
  local project_dir="$TEST_ROOT/project"
  seed_case "$target"
  cp "$target" "$TEST_ROOT/original"

  generate_for "$target" "$OLD" "$NEW" "$BACKUP" "$SCRIPT"
  [ "$status" -eq 0 ]
  chmod 555 "$project_dir"
  run bash "$SCRIPT"
  local script_status="$status"
  chmod 755 "$project_dir"
  [ "$script_status" -ne 0 ]
  cmp -s "$target" "$TEST_ROOT/original"
  # The backup was created before the failed write attempt.
  [ -f "$BACKUP" ]
  cmp -s "$BACKUP" "$TEST_ROOT/original"
}

@test "untracked targets are backed up successfully" {
  local repo="$TEST_ROOT/repo"
  local target="$repo/CLAUDE.md"
  mkdir -p "$repo"
  git -C "$repo" init -q
  seed_case "$target"
  cp "$target" "$TEST_ROOT/original"
  run git -C "$repo" ls-files --error-unmatch CLAUDE.md
  [ "$status" -ne 0 ]

  generate_for "$target" "$OLD" "$NEW" "$BACKUP" "$SCRIPT"
  [ "$status" -eq 0 ]
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -Fq 'new approved block' "$target"
  [ -f "$BACKUP" ]
  cmp -s "$BACKUP" "$TEST_ROOT/original"
  run git -C "$repo" ls-files --error-unmatch CLAUDE.md
  [ "$status" -ne 0 ]
}

@test "backup failure causes a no-write refusal" {
  local target="$TEST_ROOT/project/CLAUDE.md"
  seed_case "$target"
  cp "$target" "$TEST_ROOT/original"
  local blocker="$TEST_ROOT/not-a-directory"
  printf 'blocker\n' > "$blocker"
  local bad_backup="$blocker/backup.bak"

  generate_for "$target" "$OLD" "$NEW" "$bad_backup" "$SCRIPT"
  [ "$status" -eq 0 ]
  run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "cannot create backup"
  cmp -s "$target" "$TEST_ROOT/original"
  [ ! -e "$bad_backup" ]
}

@test "changed target content causes a no-write refusal" {
  local target="$TEST_ROOT/project/CLAUDE.md"
  seed_case "$target"
  cp "$target" "$TEST_ROOT/original"
  local original_sha
  original_sha="$(sha256 "$target")"

  generate_for "$target" "$OLD" "$NEW" "$BACKUP" "$SCRIPT"
  [ "$status" -eq 0 ]
  printf 'extra line\n' >> "$target"
  cp "$target" "$TEST_ROOT/changed"
  run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "SHA-256 mismatch"
  cmp -s "$target" "$TEST_ROOT/changed"
  [ ! -e "$BACKUP" ]

  # The generator also refuses a target already diverged from the approved hash.
  run env \
    APPROVED_APPLY_TARGET="$target" \
    APPROVED_APPLY_OLD_BLOCK="$OLD" \
    APPROVED_APPLY_NEW_BLOCK="$NEW" \
    APPROVED_APPLY_SOURCE_SHA256="$original_sha" \
    APPROVED_APPLY_BACKUP="$BACKUP" \
    APPROVED_APPLY_SCRIPT="$TEST_ROOT/apply-stale.sh" \
    bash "$GEN"
  [ "$status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "does not match the approved source digest"
  [ ! -e "$TEST_ROOT/apply-stale.sh" ]
}

@test "multiple or missing matches cause a no-write refusal" {
  local target="$TEST_ROOT/project/CLAUDE.md"
  seed_case "$target"

  # Duplicate source block: generation refuses and leaves no script.
  cat > "$target" <<'EOF'
# Rules
old approved block
old approved block
EOF
  generate_for "$target" "$OLD" "$NEW" "$BACKUP" "$SCRIPT"
  [ "$status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "matches multiple times"
  [ ! -e "$SCRIPT" ]

  # Missing source block: generation refuses and leaves no script.
  cat > "$target" <<'EOF'
# Rules
something else
EOF
  generate_for "$target" "$OLD" "$NEW" "$BACKUP" "$SCRIPT"
  [ "$status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "missing from the target"
  [ ! -e "$SCRIPT" ]

  # Runtime duplicate after generation: the script refuses before any write.
  seed_case "$target"
  local backup_dup="$TEST_ROOT/backup-dup.bak"
  local script_dup="$TEST_ROOT/apply-dup.sh"
  generate_for "$target" "$OLD" "$NEW" "$backup_dup" "$script_dup"
  [ "$status" -eq 0 ]
  printf 'old approved block\n' >> "$target"
  cp "$target" "$TEST_ROOT/duplicate"
  run bash "$script_dup"
  [ "$status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "matches multiple times"
  cmp -s "$target" "$TEST_ROOT/duplicate"
  [ ! -e "$backup_dup" ]

  # Runtime missing block after generation: the script refuses before any write.
  seed_case "$target"
  local backup_miss="$TEST_ROOT/backup-miss.bak"
  local script_miss="$TEST_ROOT/apply-miss.sh"
  generate_for "$target" "$OLD" "$NEW" "$backup_miss" "$script_miss"
  [ "$status" -eq 0 ]
  python3 - "$target" <<'PY'
import pathlib
import sys
path = pathlib.Path(sys.argv[1])
path.write_bytes(path.read_bytes().replace(b"old approved block\n", b"removed\n", 1))
PY
  cp "$target" "$TEST_ROOT/removed"
  run bash "$script_miss"
  [ "$status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "missing from the target"
  cmp -s "$target" "$TEST_ROOT/removed"
  [ ! -e "$backup_miss" ]
}

@test "the backup preserves original bytes and permissions" {
  local target="$TEST_ROOT/project/CLAUDE.md"
  mkdir -p "$TEST_ROOT/project"
  python3 - "$target" <<'PY'
import pathlib
import sys
pathlib.Path(sys.argv[1]).write_bytes(
    b"line one\r\nold approved block\r\nline three")
PY
  chmod 0751 "$target"
  python3 - "$OLD" <<'PY'
import pathlib
import sys
pathlib.Path(sys.argv[1]).write_bytes(b"old approved block\r\n")
PY
  python3 - "$NEW" <<'PY'
import pathlib
import sys
pathlib.Path(sys.argv[1]).write_bytes(b"new approved block\r\n")
PY
  cp "$target" "$TEST_ROOT/original"
  local original_mode
  original_mode="$(mode_of "$target")"

  generate_for "$target" "$OLD" "$NEW" "$BACKUP" "$SCRIPT"
  [ "$status" -eq 0 ]
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]

  cmp -s "$BACKUP" "$TEST_ROOT/original"
  [ "$(mode_of "$BACKUP")" = "$original_mode" ]
  [ "$(mode_of "$target")" = "$original_mode" ]
  python3 - "$target" <<'PY'
import pathlib
import sys
assert pathlib.Path(sys.argv[1]).read_bytes() == (
    b"line one\r\nnew approved block\r\nline three")
PY
}

@test "writes are atomic and preserve permissions" {
  if [ "$(id -u)" -eq 0 ]; then
    skip "read-only directory check needs a non-root user"
  fi
  local target="$TEST_ROOT/project/CLAUDE.md"
  local project_dir="$TEST_ROOT/project"
  seed_case "$target"
  cp "$target" "$TEST_ROOT/original"

  generate_for "$target" "$OLD" "$NEW" "$BACKUP" "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -Fq 'os.replace(scratch, TARGET)' "$SCRIPT"
  grep -Fq 'dir=str(target.parent)' "$SCRIPT"
  grep -Fq 'os.fsync(handle.fileno())' "$SCRIPT"

  chmod 555 "$project_dir"
  run bash "$SCRIPT"
  local script_status="$status"
  chmod 755 "$project_dir"
  [ "$script_status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "target unchanged"
  cmp -s "$target" "$TEST_ROOT/original"
  # No scratch replacement file remains beside the target.
  local leftovers
  leftovers="$(find "$project_dir" -name '*.rig-approved-apply.*' -print)"
  [ -z "$leftovers" ]
}

@test "the agent-side hook still blocks direct writes to protected governance files" {
  local project="$TEST_ROOT/hook-project"
  mkdir -p "$project/.claude/hooks" "$project/.rig/rules" \
    "$project/.rig/memory" "$project/bin"
  git -C "$project" init -q
  cp "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" \
    "$project/.claude/hooks/pre-tool.sh"
  cp "$REPO_ROOT/templates/project/.rig/rules/protected-paths.txt" \
    "$project/.rig/rules/protected-paths.txt"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$project/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$project/bin/rig-config"
  cp "$REPO_ROOT/templates/project/bin/rig" "$project/bin/rig"
  printf '# Rules\n' > "$project/CLAUDE.md"
  local rig_hash
  rig_hash="$(sha256 "$project/bin/rig")"
  printf 'abc123  .rig/rules/protected-paths.txt\n%s  bin/rig\n' "$rig_hash" \
    > "$project/.rig/memory/.rig-manifest"

  local payload
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"file_path":sys.argv[1],"old_string":"old","new_string":"new"}}))' "$project/CLAUDE.md")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' \
    _ "$project" "$payload"
  [ "$status" -eq 2 ]
  printf '%s' "$output" | grep -Fq "governance file"

  local bash_payload
  bash_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":"printf x > CLAUDE.md"}}))' "$project")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' \
    _ "$project" "$bash_payload"
  [ "$status" -eq 2 ]

  grep -Fq 'Only the human runs the generated script; the agent must never execute it.' "$COMMAND"
  grep -Fq 'no guard is weakened' "$COMMAND"
}

@test "generated Claude, Codex, and OpenCode guidance remains in parity" {
  local codex_out="$TEST_ROOT/codex"
  local opencode_out="$TEST_ROOT/opencode"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$codex_out" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  run env PYTHONPATH="$REPO_ROOT/installer" python3 \
    "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$opencode_out" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]

  local codex_ref="$codex_out/rig-self-improve/references/command.md"
  local opencode_cmd="$opencode_out/rig-self-improve.md"
  [ -f "$codex_ref" ]
  [ -f "$opencode_cmd" ]

  local file phrase
  for file in "$COMMAND" "$codex_ref" "$opencode_cmd"; do
    for phrase in \
      'Only the human runs the generated script; the agent must never execute it.' \
      'The temporary script is not retained as a durable Rig helper unless separately' \
      'source_sha256' \
      'refuses with no write on any backup failure or divergence' \
      'os.replace(scratch, TARGET)'; do
      grep -Fq "$phrase" "$file" || {
        echo "$file missing: $phrase"
        return 1
      }
    done
  done

  extract_generator "$COMMAND" "$TEST_ROOT/gen-claude.sh"
  extract_generator "$codex_ref" "$TEST_ROOT/gen-codex.sh"
  extract_generator "$opencode_cmd" "$TEST_ROOT/gen-opencode.sh"
  cmp -s "$TEST_ROOT/gen-claude.sh" "$TEST_ROOT/gen-codex.sh"
  cmp -s "$TEST_ROOT/gen-claude.sh" "$TEST_ROOT/gen-opencode.sh"
}

@test "temporary helper content is not retained as a durable Rig helper" {
  local target="$TEST_ROOT/project/CLAUDE.md"
  seed_case "$target"
  cp "$target" "$TEST_ROOT/original"

  # The generator refuses a durable path under the repository.
  local durable="$REPO_ROOT/templates/project/bin/rig-approved-apply"
  generate_for "$target" "$OLD" "$NEW" "$BACKUP" "$durable"
  [ "$status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "temporary directory"
  [ ! -e "$durable" ]

  # Without APPROVED_APPLY_SCRIPT the helper lands in a temp location and
  # removes itself after a successful one-use run.
  local digest
  digest="$(sha256 "$target")"
  run env \
    APPROVED_APPLY_TARGET="$target" \
    APPROVED_APPLY_OLD_BLOCK="$OLD" \
    APPROVED_APPLY_NEW_BLOCK="$NEW" \
    APPROVED_APPLY_SOURCE_SHA256="$digest" \
    APPROVED_APPLY_BACKUP="$BACKUP" \
    bash "$GEN"
  [ "$status" -eq 0 ]
  local script_path
  script_path="$(printf '%s\n' "$output" | sed -n 's/^script: //p' | head -1)"
  [ -n "$script_path" ]
  [ -f "$script_path" ]
  case "$script_path" in
    "$REPO_ROOT"/*) return 1 ;;
  esac

  run bash "$script_path"
  [ "$status" -eq 0 ]
  [ ! -e "$script_path" ]

  grep -Fq 'not retained as a durable Rig helper unless separately' "$COMMAND"
}

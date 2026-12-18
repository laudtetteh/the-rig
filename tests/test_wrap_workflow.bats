#!/usr/bin/env bats

# Wrap must be able to review and quarantine its own session artifacts without
# touching user work. Provenance is a registration record bound to the exact
# session anchor; anything else is reported and kept. These tests exercise the
# `artifact-cleanup` block extracted from the shipped wrap command.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WRAP="$REPO_ROOT/templates/project/.claude/commands/rig-session-end.md"
  TEST_ROOT="$(mktemp -d)"
  REPO="$TEST_ROOT/repo"
  RIG="$TEST_ROOT/rig"
  TMP_ROOT="$TEST_ROOT/tmpdir"
  STUB="$TEST_ROOT/stubbin"
  ANCHOR="aaaaaaaa-1111-2222-3333-444444444444"
  OTHER_ANCHOR="bbbbbbbb-9999-8888-7777-666666666666"
  # A path outside every scratch root. On Linux mktemp -d lands under /tmp,
  # which the block accepts as an agent scratch root, so outside fixtures must
  # live somewhere else to mean "outside".
  if ! ESCAPE_ROOT="$(mktemp -d /var/tmp/rig885.XXXXXX 2>/dev/null)"; then
    ESCAPE_ROOT="$(mktemp -d "$HOME/rig885.XXXXXX")"
  fi

  mkdir -p "$REPO/bin" "$RIG/memory" "$RIG/tmp" "$TMP_ROOT" "$STUB"

  BLOCK="$TEST_ROOT/block.sh"
  sed -n '/^# artifact-cleanup:start$/,/^# artifact-cleanup:end$/p' "$WRAP" > "$BLOCK"

  git -C "$REPO" init -q
  git -C "$REPO" checkout -q -b main
  git -C "$REPO" config user.email test@example.invalid
  git -C "$REPO" config user.name "Wrap Test"
  printf 'base\n' > "$REPO/tracked.txt"
  git -C "$REPO" add tracked.txt
  git -C "$REPO" commit -qm "init"

  cat > "$REPO/bin/rig" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "memory" ] && [ "${2:-}" = "workflow-lock" ]; then
  case "${3:-}" in
    acquire)
      if [ "${FAKE_LOCK_BUSY:-}" = "1" ]; then
        echo "workflow_busy" >&2
        exit 1
      fi
      if [ -n "${FAKE_LOCK_LOG:-}" ]; then printf 'acquire\n' >> "$FAKE_LOCK_LOG"; fi
      printf '{"ok":true,"token":"11111111-2222-3333-4444-555555555555"}\n'
      exit 0 ;;
    release)
      if [ -n "${FAKE_LOCK_LOG:-}" ]; then printf 'release\n' >> "$FAKE_LOCK_LOG"; fi
      printf '{"ok":true,"released":true}\n'
      exit 0 ;;
  esac
  exit 1
fi
if [ "${FAKE_SESSION_STATE:-active}" = "active" ]; then
  printf '{"ok":true,"confidence":"exact","state":"active","anchor":"%s","session_file":"/tmp/rig-test-session.json"}\n' "${FAKE_ANCHOR}"
  exit 0
fi
echo "session unavailable" >&2
exit 3
SH
  chmod +x "$REPO/bin/rig"
}

teardown() { rm -rf "$TEST_ROOT" "$ESCAPE_ROOT"; }

run_env() {
  run env REPO="$REPO" RIG_DIR="$RIG" TMPDIR="$TMP_ROOT" FAKE_ANCHOR="$ANCHOR" \
    PATH="$STUB:$PATH" FAKE_LOCK_LOG="${FAKE_LOCK_LOG:-}" \
    FAKE_LOCK_BUSY="${FAKE_LOCK_BUSY:-}" WRAP_ARTIFACT_LOCK_TOKEN="${WRAP_ARTIFACT_LOCK_TOKEN:-}" \
    bash "$BLOCK"
}

run_block() {
  local mode="${1:-report}"
  WRAP_ARTIFACT_MODE="$mode" run_env
}

register() {
  local path="$1" kind="${2:-scratch-file}"
  WRAP_ARTIFACT_REGISTER="$path" WRAP_ARTIFACT_KIND="$kind" run_env
}

gh_stub() {
  cat > "$STUB/gh" <<SH
#!/usr/bin/env bash
printf '%s\n' '$1'
SH
  chmod +x "$STUB/gh"
}

append_row() {
  printf '%s\n' "$1" >> "$RIG/memory/agent-artifacts.jsonl"
}

expect_output() {
  case "$output" in
    *"$1"*) return 0 ;;
    *) printf 'missing %s in:\n%s\n' "$1" "$output" >&2; return 1 ;;
  esac
}

@test "report mode lists a registered scratch file and moves nothing" {
  printf 'scratch\n' > "$RIG/tmp/note.txt"
  register "$RIG/tmp/note.txt" scratch-file
  [ "$status" -eq 0 ]

  run_block report

  [ "$status" -eq 0 ]
  expect_output "candidate scratch-file"
  expect_output "$RIG/tmp/note.txt"
  expect_output "registered "
  expect_output "Nothing moved"
  [ -f "$RIG/tmp/note.txt" ]
}

@test "unregistered artifacts are never swept" {
  printf 'unregistered\n' > "$RIG/tmp/stranger.txt"
  printf 'unregistered\n' > "$TMP_ROOT/rig-elsewhere.txt"

  run_block clean

  [ "$status" -eq 0 ]
  expect_output "no registered artifacts"
  [ -f "$RIG/tmp/stranger.txt" ]
  [ -f "$TMP_ROOT/rig-elsewhere.txt" ]
}

@test "clean mode quarantines a proven scratch file into recoverable trash" {
  printf 'scratch body\n' > "$RIG/tmp/note.txt"
  register "$RIG/tmp/note.txt" scratch-file
  [ "$status" -eq 0 ]

  run_block clean

  [ "$status" -eq 0 ]
  expect_output "moved scratch-file"
  expect_output "restore: mv"
  [ ! -e "$RIG/tmp/note.txt" ]
  quarantined="$(find "$RIG/memory/artifacts-trash" -type f -name note.txt)"
  [ -n "$quarantined" ]
  [ "$(cat "$quarantined")" = "scratch body" ]
}

@test "clean mode quarantines a registered directory and keeps its files" {
  mkdir -p "$RIG/tmp/work/dir"
  printf 'one\n' > "$RIG/tmp/work/dir/one.txt"
  printf 'two\n' > "$RIG/tmp/work/dir/two.txt"
  register "$RIG/tmp/work" scratch-dir
  [ "$status" -eq 0 ]

  run_block clean

  [ "$status" -eq 0 ]
  expect_output "moved scratch-dir"
  [ ! -e "$RIG/tmp/work" ]
  quarantined="$(find "$RIG/memory/artifacts-trash" -type f -name one.txt)"
  [ -n "$quarantined" ]
  [ "$(dirname "$quarantined")" = "$(dirname "$(find "$RIG/memory/artifacts-trash" -type f -name two.txt)")" ]
}

@test "stale session provenance is retained and never cleaned" {
  printf 'older session\n' > "$RIG/tmp/old.txt"
  append_row "{\"kind\":\"scratch-file\",\"path\":\"$RIG/tmp/old.txt\",\"session\":\"$OTHER_ANCHOR\"}"

  run_block clean

  [ "$status" -eq 0 ]
  expect_output "stale session provenance"
  [ -f "$RIG/tmp/old.txt" ]
  [ ! -d "$RIG/memory/artifacts-trash" ]
}

@test "content changed since registration is retained" {
  printf 'first\n' > "$RIG/tmp/changing.txt"
  register "$RIG/tmp/changing.txt" scratch-file
  [ "$status" -eq 0 ]
  printf 'second\n' > "$RIG/tmp/changing.txt"

  run_block clean

  [ "$status" -eq 0 ]
  expect_output "content changed since registration"
  [ -f "$RIG/tmp/changing.txt" ]
}

@test "a path replaced by a symlink is retained and its target is untouched" {
  printf 'user data\n' > "$TEST_ROOT/outside.txt"
  printf 'temp\n' > "$RIG/tmp/link-me.txt"
  register "$RIG/tmp/link-me.txt" scratch-file
  [ "$status" -eq 0 ]
  rm -f "$RIG/tmp/link-me.txt"
  ln -s "$TEST_ROOT/outside.txt" "$RIG/tmp/link-me.txt"

  run_block clean

  [ "$status" -eq 0 ]
  expect_output "registered path is a symlink"
  [ -f "$TEST_ROOT/outside.txt" ]
  [ "$(cat "$TEST_ROOT/outside.txt")" = "user data" ]
  [ -L "$RIG/tmp/link-me.txt" ]
  [ ! -d "$RIG/memory/artifacts-trash" ]
}

@test "registration refuses a path escape through a symlinked ancestor" {
  mkdir -p "$ESCAPE_ROOT/outside-dir"
  printf 'outside\n' > "$ESCAPE_ROOT/outside-dir/file.txt"
  ln -s "$ESCAPE_ROOT/outside-dir" "$RIG/tmp/escape"

  register "$RIG/tmp/escape/file.txt" scratch-file

  [ "$status" -ne 0 ]
  expect_output "outside the agent scratch roots"
  [ ! -e "$RIG/memory/agent-artifacts.jsonl" ]
  [ -f "$ESCAPE_ROOT/outside-dir/file.txt" ]
}

@test "registration refuses a directory that contains a symlink" {
  mkdir -p "$RIG/tmp/mixed"
  printf 'x\n' > "$ESCAPE_ROOT/target.txt"
  ln -s "$ESCAPE_ROOT/target.txt" "$RIG/tmp/mixed/link.txt"

  register "$RIG/tmp/mixed" scratch-dir

  [ "$status" -ne 0 ]
  expect_output "directory contains a symlink"
  [ -f "$ESCAPE_ROOT/target.txt" ]
}

@test "registration outside the scratch roots or without the anchor is refused" {
  printf 'user file\n' > "$ESCAPE_ROOT/user-notes.txt"
  register "$ESCAPE_ROOT/user-notes.txt" scratch-file
  [ "$status" -ne 0 ]
  expect_output "outside the agent scratch roots"

  printf 'temp\n' > "$TMP_ROOT/unnamed.txt"
  register "$TMP_ROOT/unnamed.txt" scratch-file
  [ "$status" -ne 0 ]
  expect_output "must contain this session anchor in its name"

  anchored="$TMP_ROOT/rig-${ANCHOR:0:8}-notes.txt"
  printf 'temp\n' > "$anchored"
  register "$anchored" scratch-file
  [ "$status" -eq 0 ]
  expect_output "Registered scratch-file"
}

@test "registration refuses a non-worktree directory and a missing branch" {
  mkdir -p "$TEST_ROOT/not-a-worktree"
  register "$TEST_ROOT/not-a-worktree" worktree
  [ "$status" -ne 0 ]
  expect_output "not the root of a worktree"

  register task/does-not-exist branch
  [ "$status" -ne 0 ]
  expect_output "branch does not exist"
  [ ! -e "$RIG/memory/agent-artifacts.jsonl" ]
}

@test "unresolved session identity retains everything and moves nothing" {
  printf 'scratch\n' > "$RIG/tmp/note.txt"
  register "$RIG/tmp/note.txt" scratch-file
  [ "$status" -eq 0 ]

  run env REPO="$REPO" RIG_DIR="$RIG" TMPDIR="$TMP_ROOT" \
    FAKE_ANCHOR="$ANCHOR" FAKE_SESSION_STATE=inactive PATH="$STUB:$PATH" \
    WRAP_ARTIFACT_MODE=clean bash "$BLOCK"

  [ "$status" -eq 0 ]
  expect_output "session identity unresolved"
  [ -f "$RIG/tmp/note.txt" ]
  [ ! -d "$RIG/memory/artifacts-trash" ]
}

@test "a dirty worktree is retained and its uncommitted file survives clean mode" {
  git -C "$REPO" worktree add -q -b task/dirty "$TEST_ROOT/wt-dirty"
  git -C "$REPO" merge -q --ff-only task/dirty
  printf 'uncommitted\n' > "$TEST_ROOT/wt-dirty/new.txt"
  register "$TEST_ROOT/wt-dirty" worktree
  [ "$status" -eq 0 ]

  gh_stub '[]'
  run_block clean

  [ "$status" -eq 0 ]
  expect_output "dirty worktree"
  [ -d "$TEST_ROOT/wt-dirty" ]
  [ -f "$TEST_ROOT/wt-dirty/new.txt" ]
}

@test "a worktree with an open PR is retained" {
  git -C "$REPO" worktree add -q -b task/open-pr "$TEST_ROOT/wt-pr"
  git -C "$REPO" merge -q --ff-only task/open-pr
  register "$TEST_ROOT/wt-pr" worktree
  [ "$status" -eq 0 ]

  gh_stub '[{"number":12}]'
  run_block clean

  [ "$status" -eq 0 ]
  expect_output "open PR"
  expect_output "12"
  [ -d "$TEST_ROOT/wt-pr" ]
}

@test "clean merged worktree is a candidate but is never removed automatically" {
  git -C "$REPO" worktree add -q -b task/merged "$TEST_ROOT/wt-clean"
  git -C "$REPO" merge -q --ff-only task/merged
  register "$TEST_ROOT/wt-clean" worktree
  [ "$status" -eq 0 ]

  gh_stub '[]'
  run_block clean

  [ "$status" -eq 0 ]
  expect_output "candidate worktree"
  expect_output "worktree remove"
  expect_output "never removed"
  [ -d "$TEST_ROOT/wt-clean" ]
  git -C "$REPO" rev-parse --verify --quiet refs/heads/task/merged > /dev/null
}

@test "a merged branch is a candidate and the base branch is never one" {
  git -C "$REPO" branch task/landed
  register task/landed branch
  [ "$status" -eq 0 ]
  register main branch
  [ "$status" -eq 0 ]

  gh_stub '[]'
  run_block clean

  [ "$status" -eq 0 ]
  expect_output "candidate branch task/landed"
  expect_output "branch is the base branch"
  git -C "$REPO" rev-parse --verify --quiet refs/heads/task/landed > /dev/null
}

@test "unknown PR state is retained instead of assuming it is safe" {
  git -C "$REPO" worktree add -q -b task/unknown "$TEST_ROOT/wt-unknown"
  git -C "$REPO" merge -q --ff-only task/unknown
  register "$TEST_ROOT/wt-unknown" worktree
  [ "$status" -eq 0 ]

  cat > "$STUB/gh" <<'SH'
#!/usr/bin/env bash
echo "network unavailable" >&2
exit 1
SH
  chmod +x "$STUB/gh"
  run_block clean

  [ "$status" -eq 0 ]
  expect_output "open PR state unknown"
  [ -d "$TEST_ROOT/wt-unknown" ]
}

@test "a worktree holding only ignored files is retained" {
  git -C "$REPO" worktree add -q -b task/ignored "$TEST_ROOT/wt-ignored"
  git -C "$REPO" merge -q --ff-only task/ignored
  printf '.env\n' >> "$REPO/.git/info/exclude"
  printf 'SECRET=1\n' > "$TEST_ROOT/wt-ignored/.env"
  register "$TEST_ROOT/wt-ignored" worktree
  [ "$status" -eq 0 ]

  gh_stub '[]'
  run_block clean

  [ "$status" -eq 0 ]
  expect_output "ignored files present"
  [ -f "$TEST_ROOT/wt-ignored/.env" ]
  [ -d "$TEST_ROOT/wt-ignored" ]
}

@test "a declined candidate cannot be made eligible by a later session" {
  printf 'scratch\n' > "$RIG/tmp/declined.txt"
  register "$RIG/tmp/declined.txt" scratch-file
  [ "$status" -eq 0 ]

  WRAP_ARTIFACT_DECLINE=all run_env
  [ "$status" -eq 0 ]
  expect_output "Declined 1 candidate"

  run env REPO="$REPO" RIG_DIR="$RIG" TMPDIR="$TMP_ROOT" FAKE_ANCHOR="$OTHER_ANCHOR" \
    PATH="$STUB:$PATH" WRAP_ARTIFACT_REGISTER="$RIG/tmp/declined.txt" \
    WRAP_ARTIFACT_KIND=scratch-file bash "$BLOCK"
  [ "$status" -eq 0 ]

  run env REPO="$REPO" RIG_DIR="$RIG" TMPDIR="$TMP_ROOT" FAKE_ANCHOR="$OTHER_ANCHOR" \
    PATH="$STUB:$PATH" WRAP_ARTIFACT_MODE=clean bash "$BLOCK"
  [ "$status" -eq 0 ]
  expect_output "declined by the user"
  [ -f "$RIG/tmp/declined.txt" ]
  [ ! -d "$RIG/memory/artifacts-trash" ]
}

@test "edited content inside a registered directory is retained" {
  mkdir -p "$RIG/tmp/dir"
  printf 'one\n' > "$RIG/tmp/dir/one.txt"
  printf 'two\n' > "$RIG/tmp/dir/two.txt"
  register "$RIG/tmp/dir" scratch-dir
  [ "$status" -eq 0 ]
  printf 'ONE\n' > "$RIG/tmp/dir/one.txt"

  run_block clean

  [ "$status" -eq 0 ]
  expect_output "directory contents changed since registration"
  [ ! -d "$RIG/memory/artifacts-trash" ]
}

@test "a foreign file inside a registered directory is retained" {
  mkdir -p "$RIG/tmp/dir"
  printf 'mine\n' > "$RIG/tmp/dir/mine.txt"
  register "$RIG/tmp/dir" scratch-dir
  [ "$status" -eq 0 ]
  printf 'theirs\n' > "$RIG/tmp/dir/theirs.txt"

  run_block clean

  [ "$status" -eq 0 ]
  expect_output "directory contents changed since registration"
  [ -f "$RIG/tmp/dir/theirs.txt" ]
  [ -f "$RIG/tmp/dir/mine.txt" ]
}

@test "registration refuses the scratch root and overlapping registrations" {
  mkdir -p "$RIG/tmp/parent/child"
  printf 'x\n' > "$RIG/tmp/parent/child/file.txt"
  register "$RIG/tmp/parent/child/file.txt" scratch-file
  [ "$status" -eq 0 ]

  register "$RIG/tmp/parent" scratch-dir
  [ "$status" -ne 0 ]
  expect_output "overlaps an existing registration"

  register "$RIG/tmp" scratch-dir
  [ "$status" -ne 0 ]
  expect_output "scratch root itself"
}

@test "ledger writes take the workflow lock and reuse a supplied token" {
  log="$TEST_ROOT/lock.log"
  printf 'one\n' > "$RIG/tmp/one.txt"
  FAKE_LOCK_LOG="$log" register "$RIG/tmp/one.txt" scratch-file
  [ "$status" -eq 0 ]
  grep -qx acquire "$log"
  grep -qx release "$log"

  : > "$log"
  printf 'two\n' > "$RIG/tmp/two.txt"
  WRAP_ARTIFACT_LOCK_TOKEN="11111111-2222-3333-4444-555555555555" \
    FAKE_LOCK_LOG="$log" register "$RIG/tmp/two.txt" scratch-file
  [ "$status" -eq 0 ]
  [ ! -s "$log" ]
}

@test "registration fails closed when the workflow lock is busy" {
  printf 'one\n' > "$RIG/tmp/one.txt"

  FAKE_LOCK_BUSY=1 register "$RIG/tmp/one.txt" scratch-file

  [ "$status" -ne 0 ]
  expect_output "could not acquire the Rig workflow lock"
  [ ! -e "$RIG/memory/agent-artifacts.jsonl" ]
}

@test "a failing quarantine is reported and leaves the artifact in place" {
  printf 'first\n' > "$RIG/tmp/first.txt"
  register "$RIG/tmp/first.txt" scratch-file
  [ "$status" -eq 0 ]

  mkdir -p "$TEST_ROOT/readonly-trash"
  chmod 500 "$TEST_ROOT/readonly-trash"
  ln -s "$TEST_ROOT/readonly-trash" "$RIG/memory/artifacts-trash"

  run_block clean

  [ "$status" -eq 0 ]
  expect_output "quarantine failed"
  [ -f "$RIG/tmp/first.txt" ]
  case "$(cat "$RIG/memory/agent-artifacts.jsonl")" in
    *'"moved_to"'*) return 1 ;;
  esac
}

@test "repo-tracking installs do not stage artifact runtime state" {
  mkdir -p "$REPO/.rig/memory" "$REPO/.rig/tmp"
  cp "$REPO_ROOT/templates/project/.rig/memory/.gitignore" "$REPO/.rig/memory/.gitignore"
  cp "$REPO_ROOT/templates/project/.rig/.gitignore" "$REPO/.rig/.gitignore"
  printf '{"kind":"scratch-file","path":"/tmp/x","session":"a"}\n' \
    > "$REPO/.rig/memory/agent-artifacts.jsonl"
  mkdir -p "$REPO/.rig/memory/artifacts-trash/20260101T000000Z"
  printf 'moved\n' > "$REPO/.rig/memory/artifacts-trash/20260101T000000Z/note.txt"
  printf 'scratch\n' > "$REPO/.rig/tmp/note.txt"

  git -C "$REPO" check-ignore -q .rig/memory/agent-artifacts.jsonl
  git -C "$REPO" check-ignore -q .rig/memory/artifacts-trash/20260101T000000Z/note.txt
  git -C "$REPO" check-ignore -q .rig/tmp/note.txt

  git -C "$REPO" add -A
  staged="$(git -C "$REPO" diff --cached --name-only)"

  case "$staged" in
    *agent-artifacts.jsonl*|*artifacts-trash*|*.rig/tmp*) return 1 ;;
  esac
  case "$staged" in
    *".rig/.gitignore"*|*".rig/memory/.gitignore"*) ;;
    *) return 1 ;;
  esac
}

@test "a repo-tracking install without ignore entries refuses to write a ledger" {
  mkdir -p "$REPO/.rig/memory" "$REPO/.rig/tmp"
  printf '# upgraded install: older user-owned file\n' > "$REPO/.rig/memory/.gitignore"
  printf 'scratch\n' > "$REPO/.rig/tmp/note.txt"

  run env REPO="$REPO" RIG_DIR="$REPO/.rig" TMPDIR="$TMP_ROOT" FAKE_ANCHOR="$ANCHOR" \
    PATH="$STUB:$PATH" WRAP_ARTIFACT_REGISTER="$REPO/.rig/tmp/note.txt" \
    WRAP_ARTIFACT_KIND=scratch-file bash "$BLOCK"

  [ "$status" -ne 0 ]
  expect_output "would stage Rig runtime state"
  expect_output "agent-artifacts.jsonl"
  expect_output "artifacts-trash/"
  expect_output "/tmp/"
  [ ! -e "$REPO/.rig/memory/agent-artifacts.jsonl" ]

  printf '%s\n' 'agent-artifacts.jsonl' 'artifacts-trash/' >> "$REPO/.rig/memory/.gitignore"
  printf '/tmp/\n' > "$REPO/.rig/.gitignore"

  run env REPO="$REPO" RIG_DIR="$REPO/.rig" TMPDIR="$TMP_ROOT" FAKE_ANCHOR="$ANCHOR" \
    PATH="$STUB:$PATH" WRAP_ARTIFACT_REGISTER="$REPO/.rig/tmp/note.txt" \
    WRAP_ARTIFACT_KIND=scratch-file bash "$BLOCK"

  [ "$status" -eq 0 ]
  expect_output "Registered scratch-file"
  [ -f "$REPO/.rig/memory/agent-artifacts.jsonl" ]
}

@test "a scratch directory containing an unregistered worktree is refused" {
  mkdir -p "$RIG/tmp/sandbox"
  git -C "$REPO" worktree add -q -b task/unregistered "$RIG/tmp/sandbox/wt"

  register "$RIG/tmp/sandbox" scratch-dir

  [ "$status" -ne 0 ]
  expect_output "git worktree or repository boundary"
  [ -d "$RIG/tmp/sandbox/wt" ]
  [ ! -e "$RIG/memory/agent-artifacts.jsonl" ]
}

@test "a worktree added inside a registered directory is retained" {
  mkdir -p "$RIG/tmp/sandbox"
  printf 'note\n' > "$RIG/tmp/sandbox/note.txt"
  register "$RIG/tmp/sandbox" scratch-dir
  [ "$status" -eq 0 ]
  git -C "$REPO" worktree add -q -b task/later "$RIG/tmp/sandbox/wt"

  run_block clean

  [ "$status" -eq 0 ]
  expect_output "contains a .git entry"
  [ -d "$RIG/tmp/sandbox/wt" ]
  [ ! -d "$RIG/memory/artifacts-trash" ]
}

@test "a scratch directory cannot swallow a registered worktree" {
  mkdir -p "$RIG/tmp/sandbox"
  git -C "$REPO" worktree add -q -b task/sandbox "$RIG/tmp/sandbox/wt"
  register "$RIG/tmp/sandbox/wt" worktree
  [ "$status" -eq 0 ]

  register "$RIG/tmp/sandbox" scratch-dir

  [ "$status" -ne 0 ]
  expect_output "overlaps an existing registration"
  [ -d "$RIG/tmp/sandbox/wt" ]
}

@test "the artifact block quarantines through move and never deletes" {
  block="$(cat "$BLOCK")"
  case "$block" in
    *"os.remove"*|*"shutil.rmtree"*|*"rm -rf"*|*"rm -f"*) return 1 ;;
  esac
  case "$block" in *"shutil.move"*) ;; *) return 1 ;; esac
  case "$block" in *"artifacts-trash"*) ;; *) return 1 ;; esac
  case "$block" in *"WRAP_ARTIFACT_MODE"*) ;; *) return 1 ;; esac
  case "$block" in *"--ignored"*) ;; *) return 1 ;; esac

  python3 - "$BLOCK" <<'PY'
import sys
source = open(sys.argv[1]).read()
segment = source[source.index('if bucket == "candidate" and mode == "clean"'):]
assert 'write_ledger(entries)' in segment
assert segment.index('write_ledger(entries)') < segment.index('"- moved')
PY
}

@test "wrap documents the report-first artifact surface and its exclusions" {
  grep -Fq '## Agent artifact cleanup — session-owned only' "$WRAP"
  grep -Fq 'never scans a directory to discover artifacts' "$WRAP"
  grep -Fq 'Registered worktrees and branches are never removed by this step' "$WRAP"
  grep -Fq 'Task cards under `$RIG_DIR/tasks/`' "$WRAP"
  grep -Fq 'Background shells and processes' "$WRAP"
  grep -Fq 'ignored files' "$WRAP"
  grep -Fq 'WRAP_ARTIFACT_DECLINE=all' "$WRAP"
  grep -Fq 'per-file `path` + `sha256` + `size` manifest' "$WRAP"
  grep -Fq 'WRAP_ARTIFACT_LOCK_TOKEN' "$WRAP"
  grep -Fq 'git check-ignore' "$WRAP"
  grep -Fq '**Agent artifacts:**' "$WRAP"
  grep -Fq '/rig-session-end --clean-artifacts' "$WRAP"
}

@test "generated Codex and OpenCode copies preserve the artifact step" {
  local codex="$TEST_ROOT/generated-codex" opencode="$TEST_ROOT/generated-opencode"

  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$codex" --base-branch main "$WRAP"
  [ "$status" -eq 0 ]
  [ -f "$codex/rig-session-end/SKILL.md" ]
  grep -Fq '## Agent artifact cleanup — session-owned only' "$codex/rig-session-end/references/command.md"
  grep -Fq '# artifact-cleanup:start' "$codex/rig-session-end/references/command.md"

  run python3 "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$opencode" --base-branch main "$WRAP"
  [ "$status" -eq 0 ]
  grep -Fq '## Agent artifact cleanup — session-owned only' "$opencode/rig-session-end.md"
  grep -Fq '# artifact-cleanup:start' "$opencode/rig-session-end.md"
}

@test "public docs describe the artifact review surface" {
  grep -Fq 'registered session-owned artifacts' "$REPO_ROOT/docs/how-it-works.md"
  grep -Fq 'review session-owned artifacts' "$REPO_ROOT/README.md"
}

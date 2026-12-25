#!/usr/bin/env bats
# Focused regression tests for guarded PROGRESS stubs in markerless/legacy logs (#1172).

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TEST_ROOT="$(mktemp -d)"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_PROJECT/.rig/memory" "$TEST_PROJECT/.claude/hooks" "$TEST_PROJECT/bin"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.name 'Rig Test'
  git -C "$TEST_PROJECT" config user.email 'rig@example.test'
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit --allow-empty -qm initial
  git -C "$TEST_PROJECT" branch -m main
  git -C "$TEST_PROJECT" switch -qc fix/markerless-progress
  printf 'issue-tracking: none\n' > "$TEST_PROJECT/CLAUDE.md"
  PROGRESS="$TEST_PROJECT/.rig/memory/PROGRESS.md"
  printf '# Progress\n\n---\n' > "$PROGRESS"

  cp "$REPO_ROOT/templates/project/.husky/commit-msg" "$TEST_PROJECT/.git/hooks/commit-msg"
  cp "$REPO_ROOT/templates/project/.husky/post-commit" "$TEST_PROJECT/.git/hooks/post-commit"
  cp "$REPO_ROOT/templates/project/.husky/post-merge" "$TEST_PROJECT/.git/hooks/post-merge"
  cp "$REPO_ROOT/templates/project/.husky/filter-commit-message-inplace.sh" "$TEST_PROJECT/.git/hooks/filter-commit-message-inplace.sh"
  cp "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" "$TEST_PROJECT/.claude/hooks/pre-tool.sh"
  cp "$REPO_ROOT/templates/project/.claude/hooks/post-tool.sh" "$TEST_PROJECT/.claude/hooks/post-tool.sh"
  cp "$REPO_ROOT/templates/project/bin/rig" "$TEST_PROJECT/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$TEST_PROJECT/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$TEST_PROJECT/bin/rig-config"
  cp "$REPO_ROOT/templates/project/bin/rig-tracker-config.py" "$TEST_PROJECT/bin/rig-tracker-config.py"
  cp "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" "$TEST_PROJECT/bin/rig-session-resolve.py"
  chmod +x "$TEST_PROJECT/.git/hooks/commit-msg" "$TEST_PROJECT/.git/hooks/post-commit" \
    "$TEST_PROJECT/.git/hooks/post-merge" "$TEST_PROJECT/bin/rig" "$TEST_PROJECT/bin/rig-config"
}

teardown() {
  chmod -R u+w "$TEST_ROOT" 2>/dev/null || true
  rm -rf "$TEST_ROOT"
}

approval_path() {
  local value
  value="$(git -C "$TEST_PROJECT" rev-parse --git-path rig-commit-ok)"
  case "$value" in
    /*) ;;
    *) value="$TEST_PROJECT/$value" ;;
  esac
  printf '%s\n' "$value"
}

make_commit() {
  local message="$1"
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit --allow-empty -qm "$message"
}

disable_post_commit() {
  mv "$TEST_PROJECT/.git/hooks/post-commit" "$TEST_PROJECT/.git/hooks/post-commit.saved"
}

run_post_commit() {
  run env RIG_COMMIT_POLICY=guarded bash -c 'cd "$1" && .git/hooks/post-commit' _ "$TEST_PROJECT"
}

prepare_post_tool_commit() {
  local message="$1" id="$2" command payload status
  touch "$(approval_path)"
  command="RIG_COMMIT_POLICY=guarded git -C '$TEST_PROJECT' commit --allow-empty -m '$message'"
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_use_id":sys.argv[3],"cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' \
    "$TEST_PROJECT" "$command" "$id")"
  bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' _ "$TEST_PROJECT" "$payload" >/dev/null 2>&1
  status=$?
  if [ "$status" -ne 0 ]; then
    printf 'pre-tool failed with status %s\n' "$status" >&2
    return 1
  fi
  if ! COMMIT_OUTPUT=$(env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m "$message" 2>&1); then
    printf 'commit failed: %s\n' "$COMMIT_OUTPUT" >&2
    return 1
  fi
  COMMIT_HASH="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  POST_PAYLOAD="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":sys.argv[1],"tool_response":{"stdout":sys.argv[2]}}))' \
    "$id" "$COMMIT_OUTPUT")"
}

markerless_fixture() {
  cat > "$PROGRESS" <<'EOF'
# Progress

> Running log. Most recent entry at the top.

## Format

```markdown
## [2026-01-01] — fenced example
```

## 2026-11-14 — recent work

Recent body.

## 2026-11-13 — older work

Older body.
EOF
}

@test "post-commit appends stub to markerless log above first dated entry outside fences" {
  markerless_fixture
  chmod 640 "$PROGRESS"
  make_commit 'fix: markerless progress [#1172]'

  run_post_commit
  [ "$status" -eq 0 ]
  [[ "$output" != *'WARNING:'* ]] || return 1

  git -C "$TEST_PROJECT" rev-parse HEAD > "$TEST_ROOT/hash"
  PROGRESS_FILE="$PROGRESS" COMMIT_HASH="$(cat "$TEST_ROOT/hash")" python3 - <<'PY'
import os, pathlib, stat
progress = pathlib.Path(os.environ["PROGRESS_FILE"])
text = progress.read_text()
sha = os.environ["COMMIT_HASH"]
assert "fix: markerless progress [#1172]" in text
assert f"[{sha}]" in text
assert "Auto-logged by post-commit hook" in text
assert text.index("fenced example") < text.index("\n```\n") < text.index(sha) < text.index("recent work") < text.index("older work")
assert "Recent body.\n\n## 2026-11-13" in text
assert stat.S_IMODE(progress.stat().st_mode) == 0o640
assert (progress.parent / ".progress.lock").is_file()
assert not list(progress.parent.glob(".progress-*.tmp"))
PY
}

@test "post-commit preserves CRLF and legacy bracketed entries in markerless log" {
  PROGRESS_FILE="$PROGRESS" python3 - <<'PY'
import os, pathlib
pathlib.Path(os.environ["PROGRESS_FILE"]).write_bytes((
    "# Progress\r\n\r\nHeader notes.\r\n\r\n"
    "## [2026-11-14] \u2014 recent legacy\r\n\r\nBody.\r\n\r\n"
    "## [2026-11-13] \u2014 older legacy\r\n"
).encode("utf-8"))
PY
  make_commit 'fix: legacy crlf [#1172]'

  run_post_commit
  [ "$status" -eq 0 ]
  [[ "$output" != *'WARNING:'* ]] || return 1

  PROGRESS_FILE="$PROGRESS" COMMIT_HASH="$(git -C "$TEST_PROJECT" rev-parse HEAD)" python3 - <<'PY'
import os, pathlib
raw = pathlib.Path(os.environ["PROGRESS_FILE"]).read_bytes()
sha = os.environ["COMMIT_HASH"].encode()
assert b"\n" not in raw.replace(b"\r\n", b"")
assert b"\r\r\n" not in raw
assert raw.startswith(b"# Progress\r\n\r\nHeader notes.\r\n\r\n")
assert b"_Auto-logged by post-commit hook. Expand this entry during wrap-up._" in raw.split(b"\r\n")
assert raw.index(sha) < raw.index(b"recent legacy") < raw.index(b"older legacy")
assert b"Body.\r\n\r\n## [2026-11-13] " + "\u2014 older legacy\r\n".encode("utf-8") in raw
PY
}

@test "post-commit keeps marker behavior on the fresh template" {
  cp "$REPO_ROOT/templates/project/.rig/memory/PROGRESS.md" "$PROGRESS"
  make_commit 'fix: fresh template [#1172]'

  run_post_commit
  [ "$status" -eq 0 ]
  [[ "$output" != *'WARNING:'* ]] || return 1

  PROGRESS_FILE="$PROGRESS" COMMIT_HASH="$(git -C "$TEST_PROJECT" rev-parse HEAD)" python3 - <<'PY'
import os, pathlib
text = pathlib.Path(os.environ["PROGRESS_FILE"]).read_text()
sha = os.environ["COMMIT_HASH"]
marker = "---\n"
stub = text.index(sha)
assert text.index(marker) < stub < text.index("## Format")
assert text.startswith("# Progress log\n\n> Running log of completed work.")
assert "<!-- Add entries above this line, newest first -->" in text
assert "Auto-logged by post-commit hook" in text
PY
}

@test "post-commit appends after header when markerless log has no dated entries" {
  printf '# Progress\n\nNotes only.\n' > "$PROGRESS"
  make_commit 'fix: no entries [#1172]'

  run_post_commit
  [ "$status" -eq 0 ]
  [[ "$output" != *'WARNING:'* ]] || return 1

  PROGRESS_FILE="$PROGRESS" COMMIT_HASH="$(git -C "$TEST_PROJECT" rev-parse HEAD)" python3 - <<'PY'
import os, pathlib
text = pathlib.Path(os.environ["PROGRESS_FILE"]).read_text()
sha = os.environ["COMMIT_HASH"]
assert text.startswith("# Progress\n\nNotes only.\n\n## ")
assert text.index("Notes only.") < text.index(sha)
PY
}

@test "post-commit deduplicates an existing SHA in a markerless log" {
  markerless_fixture
  make_commit 'fix: duplicate sha [#1172]'
  run_post_commit
  [ "$status" -eq 0 ]
  before="$(cksum "$PROGRESS")"

  run_post_commit
  [ "$status" -eq 0 ]
  [[ "$output" != *'WARNING:'* ]] || return 1
  [ "$before" = "$(cksum "$PROGRESS")" ]
  [ "$(grep -Fc "$(git -C "$TEST_PROJECT" rev-parse HEAD)" "$PROGRESS")" -eq 1 ]
}

@test "post-commit appends SID suffix to markerless stubs" {
  markerless_fixture
  make_commit 'fix: markerless sid [#1172]'

  run env RIG_COMMIT_POLICY=guarded RIG_SESSION_ANCHOR=markerless-anchor \
    bash -c 'cd "$1" && .git/hooks/post-commit' _ "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  grep -Fq "[$(git -C "$TEST_PROJECT" rev-parse HEAD)] <!-- sid:markerless-anchor -->" "$PROGRESS"
}

@test "post-commit fails closed on symlink PROGRESS with a precise warning" {
  printf '# Progress\n\n## 2026-11-14 — existing\n' > "$TEST_ROOT/real-progress.md"
  before="$(cksum "$TEST_ROOT/real-progress.md")"
  rm "$PROGRESS"
  ln -s "$TEST_ROOT/real-progress.md" "$PROGRESS"
  make_commit 'fix: symlink progress [#1172]'

  run_post_commit
  [ "$status" -eq 0 ]
  [[ "$output" == *'PROGRESS.md is a symlink'* ]] || return 1
  [ -L "$PROGRESS" ]
  [ "$before" = "$(cksum "$TEST_ROOT/real-progress.md")" ]
}

@test "post-commit fails closed on non-regular PROGRESS with a precise warning" {
  rm "$PROGRESS"
  mkdir "$PROGRESS"
  make_commit 'fix: directory progress [#1172]'

  run_post_commit
  [ "$status" -eq 0 ]
  [[ "$output" == *'not a regular file'* ]] || return 1
  [ -d "$PROGRESS" ]
}

@test "post-commit fails closed on unreadable PROGRESS with a precise warning" {
  if [ "$(id -u)" -eq 0 ]; then skip "root bypasses file mode permissions"; fi
  markerless_fixture
  chmod 000 "$PROGRESS"
  make_commit 'fix: unreadable progress [#1172]'

  run_post_commit
  [ "$status" -eq 0 ]
  [[ "$output" == *'cannot read'* ]] || return 1
  chmod 600 "$PROGRESS"
  if grep -Fq "$(git -C "$TEST_PROJECT" rev-parse HEAD)" "$PROGRESS"; then return 1; fi
}

@test "post-commit fails closed on malformed PROGRESS with a precise warning" {
  PROGRESS_FILE="$PROGRESS" python3 - <<'PY'
import os, pathlib
pathlib.Path(os.environ["PROGRESS_FILE"]).write_bytes(b"# Progress\n\n\xff\xfe\n")
PY
  make_commit 'fix: malformed utf8 [#1172]'

  run_post_commit
  [ "$status" -eq 0 ]
  [[ "$output" == *'malformed (invalid UTF-8)'* ]] || return 1
  PROGRESS_FILE="$PROGRESS" python3 - <<'PY'
import os, pathlib
assert pathlib.Path(os.environ["PROGRESS_FILE"]).read_bytes() == b"# Progress\n\n\xff\xfe\n"
PY

  PROGRESS_FILE="$PROGRESS" python3 - <<'PY'
import os, pathlib
pathlib.Path(os.environ["PROGRESS_FILE"]).write_bytes(b"# Progress\n\n\x00\n")
PY
  run_post_commit
  [ "$status" -eq 0 ]
  [[ "$output" == *'malformed (contains NUL bytes)'* ]] || return 1
  PROGRESS_FILE="$PROGRESS" python3 - <<'PY'
import os, pathlib
assert pathlib.Path(os.environ["PROGRESS_FILE"]).read_bytes() == b"# Progress\n\n\x00\n"
PY
}

@test "PostToolUse fallback appends stub to markerless log and logs the stub line" {
  disable_post_commit
  markerless_fixture
  prepare_post_tool_commit 'fix: post-tool markerless [#1172]' pt-markerless

  run env RIG_SESSION_LOG="$TEST_ROOT/session.log" RIG_SESSION_ANCHOR=post-tool-anchor \
    bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$POST_PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *'WARNING:'* ]] || return 1

  PROGRESS_FILE="$PROGRESS" COMMIT_HASH="$COMMIT_HASH" SESSION_LOG="$TEST_ROOT/session.log" python3 - <<'PY'
import os, pathlib
text = pathlib.Path(os.environ["PROGRESS_FILE"]).read_text()
sha = os.environ["COMMIT_HASH"]
assert f"[{sha}] <!-- sid:post-tool-anchor -->" in text
assert "Auto-logged by post-tool hook" in text
assert text.index("fenced example") < text.index(sha) < text.index("recent work") < text.index("older work")
assert "PROGRESS stub: " + sha in pathlib.Path(os.environ["SESSION_LOG"]).read_text()
PY
}

@test "Codex PostToolUse surface uses the same markerless append contract" {
  disable_post_commit
  mkdir -p "$TEST_PROJECT/.codex/hooks" "$TEST_PROJECT/.rig/rules"
  cp "$REPO_ROOT/templates/project/.codex/hooks/rig-adapter.sh" "$TEST_PROJECT/.codex/hooks/rig-adapter.sh"
  cp "$REPO_ROOT/templates/project/.rig/rules/protected-paths.txt" "$TEST_PROJECT/.rig/rules/protected-paths.txt"
  printf 'abc123  .rig/rules/protected-paths.txt\n' > "$TEST_PROJECT/.rig/memory/.rig-manifest"
  markerless_fixture
  prepare_post_tool_commit 'fix: codex markerless [#1172]' codex-markerless

  run bash -c 'cd "$1" && printf "%s" "$2" | bash .codex/hooks/rig-adapter.sh' _ "$TEST_PROJECT" "$POST_PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *'WARNING:'* ]] || return 1

  PROGRESS_FILE="$PROGRESS" COMMIT_HASH="$COMMIT_HASH" python3 - <<'PY'
import os, pathlib
text = pathlib.Path(os.environ["PROGRESS_FILE"]).read_text()
sha = os.environ["COMMIT_HASH"]
assert "Auto-logged by post-tool hook" in text
assert text.index("fenced example") < text.index(sha) < text.index("recent work") < text.index("older work")
PY
}

@test "PostToolUse fallback deduplicates an existing SHA in a markerless log" {
  disable_post_commit
  markerless_fixture
  prepare_post_tool_commit 'fix: post-tool duplicate [#1172]' pt-duplicate

  PROGRESS_FILE="$PROGRESS" COMMIT_HASH="$COMMIT_HASH" python3 - <<'PY'
import os, pathlib
path = pathlib.Path(os.environ["PROGRESS_FILE"])
sha = os.environ["COMMIT_HASH"]
path.write_text(
    "# Progress\n\n"
    f"## 2026-11-14 — already logged [{sha}]\n\nExisting.\n"
)
PY
  before="$(cksum "$PROGRESS")"

  run env RIG_SESSION_LOG="$TEST_ROOT/session.log" \
    bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$POST_PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *'WARNING:'* ]] || return 1
  [ "$before" = "$(cksum "$PROGRESS")" ]
  [ "$(grep -Fc "$COMMIT_HASH" "$PROGRESS")" -eq 1 ]
  if grep -Fq 'PROGRESS stub:' "$TEST_ROOT/session.log" 2>/dev/null; then return 1; fi
}

@test "PostToolUse fallback fails closed on symlink, non-regular, and malformed PROGRESS" {
  disable_post_commit

  printf '# Progress\n\n## 2026-11-14 — existing\n' > "$TEST_ROOT/real-progress.md"
  rm "$PROGRESS"
  ln -s "$TEST_ROOT/real-progress.md" "$PROGRESS"
  prepare_post_tool_commit 'fix: pt symlink [#1172]' pt-symlink
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$POST_PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" == *'PROGRESS.md is a symlink'* ]] || return 1
  if grep -Fq "$COMMIT_HASH" "$TEST_ROOT/real-progress.md"; then return 1; fi

  rm "$PROGRESS"
  mkdir "$PROGRESS"
  prepare_post_tool_commit 'fix: pt directory [#1172]' pt-directory
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$POST_PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" == *'not a regular file'* ]] || return 1

  rmdir "$PROGRESS"
  PROGRESS_FILE="$PROGRESS" python3 - <<'PY'
import os, pathlib
pathlib.Path(os.environ["PROGRESS_FILE"]).write_bytes(b"# Progress\n\n\xff\xfe\n")
PY
  prepare_post_tool_commit 'fix: pt malformed [#1172]' pt-malformed
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$POST_PAYLOAD"
  [ "$status" -eq 0 ]
  [[ "$output" == *'malformed (invalid UTF-8)'* ]] || return 1
  PROGRESS_FILE="$PROGRESS" python3 - <<'PY'
import os, pathlib
assert pathlib.Path(os.environ["PROGRESS_FILE"]).read_bytes() == b"# Progress\n\n\xff\xfe\n"
PY
}

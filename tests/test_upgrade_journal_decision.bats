#!/usr/bin/env bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"
JOURNAL_HELPER="$REPO_ROOT/installer/upgrade-journal.py"

setup() {
  TEST_ROOT="$(mktemp -d)"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email test@test.com
  git -C "$TEST_PROJECT" config user.name Test
  DECISION="$TEST_PROJECT/.rig-backup/.layer-in-progress"
  mkdir -p "$TEST_PROJECT/.rig-backup/.in-progress"
}

teardown() { rm -rf "$TEST_ROOT"; }

recover() {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --recover
}

@test "committed layer decision completes forward and retains its backup" {
  printf 'old\n' > "$TEST_PROJECT/CLAUDE.md"
  printf 'old\n' > "$TEST_PROJECT/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  python3 "$JOURNAL_HELPER" begin "$DECISION"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"
  printf 'new\n' > "$TEST_PROJECT/CLAUDE.md"
  python3 "$JOURNAL_HELPER" commit "$DECISION"

  recover

  [ "$status" -eq 0 ]
  grep -Fxq new "$TEST_PROJECT/CLAUDE.md"
  [ ! -e "$DECISION" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  [ "$(find "$TEST_PROJECT/.rig-backup" -name CLAUDE.md -type f | wc -l | tr -d ' ')" -eq 1 ]
  [[ "$output" == *"completed forward"* ]] || return 1
}

@test "open layer decision rolls back both existing and created paths" {
  printf 'old\n' > "$TEST_PROJECT/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\ncreated\tnew-file\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  printf 'partial\n' > "$TEST_PROJECT/CLAUDE.md"
  printf 'partial\n' > "$TEST_PROJECT/new-file"
  python3 "$JOURNAL_HELPER" begin "$DECISION"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"

  recover

  [ "$status" -eq 0 ]
  grep -Fxq old "$TEST_PROJECT/CLAUDE.md"
  [ ! -e "$TEST_PROJECT/new-file" ]
  [ ! -e "$DECISION" ]
  [[ "$output" == *"rolled back across"* ]] || return 1
}

@test "committed poststate mismatch refuses and preserves recovery evidence" {
  printf 'old\n' > "$TEST_PROJECT/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  python3 "$JOURNAL_HELPER" begin "$DECISION"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"
  printf 'new\n' > "$TEST_PROJECT/CLAUDE.md"
  python3 "$JOURNAL_HELPER" commit "$DECISION"
  printf 'user edit\n' > "$TEST_PROJECT/CLAUDE.md"

  recover

  [ "$status" -ne 0 ]
  grep -Fxq 'user edit' "$TEST_PROJECT/CLAUDE.md"
  [ -f "$DECISION/decision.json" ]
  [ -f "$TEST_PROJECT/.rig-backup/.in-progress/.journal" ]
  [[ "$output" == *"poststate mismatch"* ]] || return 1
}

@test "open external layer rolls back both registered bases" {
  local external="$TEST_ROOT/external-rig"
  mkdir -p "$external/.rig-backup/.in-progress"
  printf 'project before\n' > "$TEST_PROJECT/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  printf 'rig before\n' > "$external/.rig-backup/.in-progress/VERSION"
  printf 'backup\tVERSION\n' > "$external/.rig-backup/.in-progress/.journal"
  printf 'project partial\n' > "$TEST_PROJECT/CLAUDE.md"
  printf 'rig partial\n' > "$external/VERSION"
  python3 "$JOURNAL_HELPER" begin "$DECISION"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$external"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking external --rig-dir "$external" --recover

  [ "$status" -eq 0 ]
  grep -Fxq 'project before' "$TEST_PROJECT/CLAUDE.md"
  grep -Fxq 'rig before' "$external/VERSION"
  [ ! -e "$DECISION" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  [ ! -e "$external/.rig-backup/.in-progress" ]
}

@test "repo tracking recovery allows a linked-worktree Git common directory base" {
  local common_repo="$TEST_ROOT/common-repo" linked_project="$TEST_ROOT/linked-project"
  local common_dir decision
  mkdir -p "$common_repo"
  git -C "$common_repo" init -q
  git -C "$common_repo" config user.email test@test.com
  git -C "$common_repo" config user.name Test
  printf 'initial\n' > "$common_repo/README.md"
  git -C "$common_repo" add README.md
  git -C "$common_repo" commit -qm initial
  git -C "$common_repo" worktree add -q --detach "$linked_project" HEAD

  common_dir="$(git -C "$linked_project" rev-parse --git-common-dir)"
  [[ "$common_dir" == /* ]] || common_dir="$linked_project/$common_dir"
  common_dir="$(cd "$common_dir" && pwd -P)"
  decision="$linked_project/.rig-backup/.layer-in-progress"

  mkdir -p "$linked_project/.rig-backup/.in-progress" \
    "$common_dir/.rig-backup/.in-progress/info" "$common_dir/info"
  printf 'project before\n' > "$linked_project/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\n' > "$linked_project/.rig-backup/.in-progress/.journal"
  printf 'project partial\n' > "$linked_project/CLAUDE.md"
  printf 'exclude before\n' > "$common_dir/.rig-backup/.in-progress/info/exclude"
  printf 'backup\tinfo/exclude\n' > "$common_dir/.rig-backup/.in-progress/.journal"
  printf 'exclude partial\n' > "$common_dir/info/exclude"
  python3 "$JOURNAL_HELPER" begin "$decision"
  python3 "$JOURNAL_HELPER" register "$decision" "$linked_project"
  python3 "$JOURNAL_HELPER" register "$decision" "$common_dir"

  run bash "$INSTALLER" --project-only --target "$linked_project" \
    --project-name Test --tracking repo --recover

  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&3; return 1; }
  grep -Fxq 'project before' "$linked_project/CLAUDE.md"
  grep -Fxq 'exclude before' "$common_dir/info/exclude"
  [ ! -e "$decision" ]
  [ ! -e "$linked_project/.rig-backup/.in-progress" ]
  [ ! -e "$common_dir/.rig-backup/.in-progress" ]
  [[ "$output" == *"rolled back across"* ]] || return 1
}

@test "committed external layer finishes a partially finalized pair" {
  local external="$TEST_ROOT/external-rig" finished
  mkdir -p "$external/.rig-backup/.in-progress"
  printf 'before\n' > "$TEST_PROJECT/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  printf 'before\n' > "$external/.rig-backup/.in-progress/VERSION"
  printf 'backup\tVERSION\n' > "$external/.rig-backup/.in-progress/.journal"
  printf 'after\n' > "$TEST_PROJECT/CLAUDE.md"
  printf 'after\n' > "$external/VERSION"
  python3 "$JOURNAL_HELPER" begin "$DECISION"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$external"
  python3 "$JOURNAL_HELPER" commit "$DECISION"
  finished="$(python3 "$JOURNAL_HELPER" final-path "$DECISION" "$TEST_PROJECT")"
  mv "$TEST_PROJECT/.rig-backup/.in-progress" "$finished"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking external --rig-dir "$external" --recover

  [ "$status" -eq 0 ]
  grep -Fxq after "$TEST_PROJECT/CLAUDE.md"
  grep -Fxq after "$external/VERSION"
  [ -f "$finished/CLAUDE.md" ]
  [ ! -e "$external/.rig-backup/.in-progress" ]
  [ ! -e "$DECISION" ]
  [[ "$output" == *"completed forward"* ]] || return 1
}

@test "open decision restores the manifest pair with its artifact" {
  local manifest="$TEST_PROJECT/.rig/memory/.rig-manifest"
  local metadata="${manifest}.json"
  mkdir -p "$(dirname "$manifest")" \
    "$TEST_PROJECT/.rig-backup/.in-progress/.rig/memory"
  printf 'old artifact\n' > "$TEST_PROJECT/.rig-backup/.in-progress/CLAUDE.md"
  printf 'old manifest\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.rig/memory/.rig-manifest"
  printf '{"old":true}\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.rig/memory/.rig-manifest.json"
  printf 'backup\tCLAUDE.md\nbackup\t.rig/memory/.rig-manifest\nbackup\t.rig/memory/.rig-manifest.json\n' \
    > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  printf 'new artifact\n' > "$TEST_PROJECT/CLAUDE.md"
  printf 'new manifest\n' > "$manifest"
  printf '{"new":true}\n' > "$metadata"
  python3 "$JOURNAL_HELPER" begin "$DECISION"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"

  recover

  [ "$status" -eq 0 ]
  grep -Fxq 'old artifact' "$TEST_PROJECT/CLAUDE.md"
  grep -Fxq 'old manifest' "$manifest"
  grep -Fxq '{"old":true}' "$metadata"
}

@test "decision refuses a symlinked backup root without writing through it" {
  mv "$TEST_PROJECT/.rig-backup" "$TEST_ROOT/backup-target"
  ln -s "$TEST_ROOT/backup-target" "$TEST_PROJECT/.rig-backup"

  run python3 "$JOURNAL_HELPER" begin "$DECISION"

  [ "$status" -eq 2 ]
  [ ! -e "$TEST_ROOT/backup-target/.layer-in-progress" ]
  [[ "$output" == *"symlinked layer decision parent"* ]] || return 1
}

@test "recovery clears an empty decision directory left before begin published" {
  rmdir "$TEST_PROJECT/.rig-backup/.in-progress"
  mkdir "$DECISION"

  recover

  [ "$status" -eq 0 ]
  [ ! -e "$DECISION" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
}

@test "recovery clears an empty registered base left before journal creation" {
  python3 "$JOURNAL_HELPER" begin "$DECISION"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"

  recover

  [ "$status" -eq 0 ]
  [ ! -e "$DECISION" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
}

@test "combined recovery completes a late global stamp and rolls back project work" {
  local fake_home="$TEST_ROOT/home" claude="$TEST_ROOT/home/.claude"
  local global_decision="$fake_home/.rig-backup/.layer-in-progress"
  local sidecar="$claude/.rig-global-manifest.json"
  mkdir -p "$claude/.rig-backup/.in-progress" "$fake_home/.rig-backup"
  printf '{"last_run_version":"old"}\n' > \
    "$claude/.rig-backup/.in-progress/.rig-global-manifest.json"
  printf 'backup\t.rig-global-manifest.json\n' > \
    "$claude/.rig-backup/.in-progress/.journal"
  printf '{"last_run_version":"new"}\n' > "$sidecar"
  python3 "$JOURNAL_HELPER" begin "$global_decision"
  python3 "$JOURNAL_HELPER" register "$global_decision" "$claude"
  python3 "$JOURNAL_HELPER" commit "$global_decision"
  printf 'project before\n' > "$TEST_PROJECT/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  printf 'project partial\n' > "$TEST_PROJECT/CLAUDE.md"
  python3 "$JOURNAL_HELPER" begin "$DECISION"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"

  run env HOME="$fake_home" bash "$INSTALLER" --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --global-agent claude \
    --project-agent claude --recover

  [ "$status" -eq 0 ]
  grep -Fxq '{"last_run_version":"new"}' "$sidecar"
  grep -Fxq 'project before' "$TEST_PROJECT/CLAUDE.md"
  [ ! -e "$global_decision" ]
  [ ! -e "$DECISION" ]
  [[ "$output" == *"completed forward"* ]] || return 1
  [[ "$output" == *"rolled back across"* ]] || return 1
}

@test "SIGKILL before global two-base finalization completes forward on retry" {
  local fake_home="$TEST_ROOT/home" claude="$TEST_ROOT/home/.claude"
  local global_decision="$fake_home/.rig-backup/.layer-in-progress"
  local installer_pid shim_pid attempts
  mkdir -p "$fake_home/.rig-backup/.in-progress" \
    "$claude/.rig-backup/.in-progress" "$TEST_ROOT/shim"
  printf 'home before\n' > "$fake_home/.rig-backup/.in-progress/state.txt"
  printf 'claude before\n' > "$claude/.rig-backup/.in-progress/test.txt"
  printf 'backup\tstate.txt\n' > "$fake_home/.rig-backup/.in-progress/.journal"
  printf 'backup\ttest.txt\n' > "$claude/.rig-backup/.in-progress/.journal"
  printf 'home after\n' > "$fake_home/state.txt"
  printf 'claude after\n' > "$claude/test.txt"
  python3 "$JOURNAL_HELPER" begin "$global_decision"
  python3 "$JOURNAL_HELPER" register "$global_decision" "$fake_home"
  python3 "$JOURNAL_HELPER" register "$global_decision" "$claude"
  python3 "$JOURNAL_HELPER" commit "$global_decision"
  cat > "$TEST_ROOT/shim/python3" <<'SH'
#!/bin/bash
if [[ "$1" == "$RIG_KILL_HELPER" && "$2" == finalize &&
      "$3" == "$RIG_KILL_DECISION" ]]; then
  printf '%s\n' "$$" > "$RIG_KILL_BARRIER"
  while [[ -e "$RIG_KILL_BARRIER" ]]; do sleep 0.05; done
fi
exec "$RIG_TEST_REAL_PYTHON" "$@"
SH
  chmod +x "$TEST_ROOT/shim/python3"
  env HOME="$fake_home" PATH="$TEST_ROOT/shim:$PATH" \
    RIG_KILL_HELPER="$JOURNAL_HELPER" RIG_KILL_DECISION="$global_decision" \
    RIG_KILL_BARRIER="$TEST_ROOT/barrier" \
    RIG_TEST_REAL_PYTHON="$(command -v python3)" \
    bash "$INSTALLER" --global-only --global-agent claude --recover \
    > "$TEST_ROOT/first.log" 2>&1 &
  installer_pid=$!
  for ((attempts=0; attempts<1800; attempts++)); do
    [ -f "$TEST_ROOT/barrier" ] && break
    kill -0 "$installer_pid" 2>/dev/null || break
    sleep 0.05
  done
  [ -f "$TEST_ROOT/barrier" ] || {
    cat "$TEST_ROOT/first.log"
    wait "$installer_pid" 2>/dev/null || true
    return 1
  }
  shim_pid="$(cat "$TEST_ROOT/barrier")"
  kill -9 "$installer_pid" 2>/dev/null || true
  wait "$installer_pid" 2>/dev/null || true
  kill -9 "$shim_pid" 2>/dev/null || true
  rm -f "$TEST_ROOT/barrier"

  run env HOME="$fake_home" bash "$INSTALLER" \
    --global-only --global-agent claude --recover
  [ "$status" -eq 0 ]
  grep -Fxq 'home after' "$fake_home/state.txt"
  grep -Fxq 'claude after' "$claude/test.txt"
  [ ! -e "$global_decision" ]
  [ ! -e "$fake_home/.rig-backup/.in-progress" ]
  [ ! -e "$claude/.rig-backup/.in-progress" ]
  [[ "$output" == *"completed forward"* ]] || return 1
}

@test "open claimed-owner intent removes only the inode linked by this run" {
  local owner="$TEST_PROJECT/owner.json" prepared="$TEST_ROOT/prepared" identity
  printf '{"owner":"this run"}\n' > "$prepared"
  ln "$prepared" "$owner"
  identity="$(python3 - "$prepared" <<'PY'
import os, sys
info = os.stat(sys.argv[1])
print('%s:%s' % (info.st_dev, info.st_ino))
PY
)"
  printf 'claimed\towner.json\t%s\n' "$identity" > \
    "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  python3 "$JOURNAL_HELPER" begin "$DECISION"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"

  recover

  [ "$status" -eq 0 ]
  [ ! -e "$owner" ]
  [ -f "$prepared" ]
  [ ! -e "$DECISION" ]
}

@test "open claimed-owner intent preserves a different winner" {
  local owner="$TEST_PROJECT/owner.json" prepared="$TEST_ROOT/prepared" identity
  printf '{"owner":"losing run"}\n' > "$prepared"
  printf '{"owner":"winner"}\n' > "$owner"
  identity="$(python3 - "$prepared" <<'PY'
import os, sys
info = os.stat(sys.argv[1])
print('%s:%s' % (info.st_dev, info.st_ino))
PY
)"
  printf 'claimed\towner.json\t%s\n' "$identity" > \
    "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  python3 "$JOURNAL_HELPER" begin "$DECISION"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"

  recover

  [ "$status" -eq 0 ]
  grep -Fxq '{"owner":"winner"}' "$owner"
  [[ "$output" == *"Preserved a different owner record"* ]] || return 1
  [ ! -e "$DECISION" ]
}

@test "finalize rechecks committed bytes after a prior successful verify" {
  printf 'before\n' > "$TEST_PROJECT/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  printf 'committed\n' > "$TEST_PROJECT/CLAUDE.md"
  python3 "$JOURNAL_HELPER" begin "$DECISION"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"
  python3 "$JOURNAL_HELPER" commit "$DECISION"
  python3 "$JOURNAL_HELPER" verify "$DECISION"
  printf 'edited after verify\n' > "$TEST_PROJECT/CLAUDE.md"

  run python3 "$JOURNAL_HELPER" finalize "$DECISION"

  [ "$status" -eq 2 ]
  [ -f "$DECISION/decision.json" ]
  [ -f "$TEST_PROJECT/.rig-backup/.in-progress/.journal" ]
  [[ "$output" == *"poststate mismatch"* ]] || return 1
}

@test "finalized backup names retain the rollback id and avoid a later collision" {
  local rollback_id=20261209_010203_4242 final
  mkdir "$TEST_PROJECT/.rig-backup/$rollback_id"
  python3 "$JOURNAL_HELPER" begin "$DECISION" --rollback-id "$rollback_id"
  python3 "$JOURNAL_HELPER" register "$DECISION" "$TEST_PROJECT"
  final="$(python3 "$JOURNAL_HELPER" final-path "$DECISION" "$TEST_PROJECT")"

  [ "$final" = "$(cd "$TEST_PROJECT" && pwd -P)/.rig-backup/${rollback_id}_1" ]
  [ -d "$TEST_PROJECT/.rig-backup/$rollback_id" ]
}

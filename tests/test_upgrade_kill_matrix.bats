#!/usr/bin/env bats

# #926: real SIGKILL coverage with a selected copy barrier, not a timing guess.
REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup_file() {
  TEST_PROJECT="$BATS_FILE_TMPDIR/baseline"
  mkdir -p "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email test@test.com
  git -C "$TEST_PROJECT" config user.name Test
  install_project > "$BATS_FILE_TMPDIR/initial.log" 2>&1
}

setup() {
  # The installer resolves its target through the physical /private/var path
  # on macOS; the copy shim must compare against that same destination.
  TEST_ROOT="$(cd "$BATS_TEST_TMPDIR" && pwd -P)"
  TEST_PROJECT="$TEST_ROOT/project"
  cp -R "$BATS_FILE_TMPDIR/baseline" "$TEST_PROJECT"
  mkdir -p "$TEST_ROOT/shim"
}

install_project() {
  bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --project-name Test --tracking repo \
    --strategy upgrade "$@"
}

make_copy_barrier() {
  cat > "$TEST_ROOT/shim/cp" <<'SH'
#!/bin/bash
destination="${@: -1}"
if [[ "$destination" == "$RIG_KILL_DEST" ]]; then
  case "$RIG_KILL_POINT" in
    mid) printf 'interrupted copy\n' > "$destination" ;;
    after) /bin/cp "$@" || exit $? ;;
  esac
  printf '%s\n' "$$" > "$RIG_KILL_BARRIER"
  while [[ -e "$RIG_KILL_BARRIER" ]]; do sleep 0.05; done
  [[ "$RIG_KILL_POINT" == after ]] && exit 0
fi
exec /bin/cp "$@"
SH
  chmod +x "$TEST_ROOT/shim/cp"
}

make_finalize_barrier() {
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
}

prepare_existing_replacement() {
  local destination="$TEST_PROJECT/.claude/commands/rig-watch-ci.md"
  local manifest="$TEST_PROJECT/.rig/memory/.rig-manifest"
  git -C "$REPO_ROOT" show \
    v1.36.0:templates/project/.claude/commands/rig-watch-ci.md > "$destination"
  python3 - "$destination" "$manifest" <<'PY'
import hashlib, json, pathlib, sys
artifact, manifest = (pathlib.Path(value) for value in sys.argv[1:])
digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
relative = '.claude/commands/rig-watch-ci.md'
rows = manifest.read_text().splitlines()
rows = [digest + '  ' + relative if row.endswith('  ' + relative) else row
        for row in rows]
manifest.write_text('\n'.join(rows) + '\n')
metadata_path = pathlib.Path(str(manifest) + '.json')
data = json.loads(metadata_path.read_text())
entry = data['entries'][relative]
entry['sha256'] = digest
entry['base_revision'] = '1.36.0'
entry['installer_version'] = '1.36.0'
metadata_path.write_text(json.dumps(data, indent=2, sort_keys=True) + '\n')
PY
}

kill_at_copy_barrier() {
  local point="$1" kind="${2:-created}" installer_pid shim_pid attempts destination
  if [[ "$kind" == existing ]]; then
    destination="$TEST_PROJECT/.claude/commands/rig-watch-ci.md"
    prepare_existing_replacement
  else
    destination="$TEST_PROJECT/.claude/commands/rig-status.md"
    rm -f "$destination"
  fi
  make_copy_barrier
  RIG_KILL_DEST="$destination" RIG_KILL_POINT="$point" \
    RIG_KILL_BARRIER="$TEST_ROOT/barrier" \
    PATH="$TEST_ROOT/shim:$PATH" install_project > "$TEST_ROOT/upgrade.log" 2>&1 &
  installer_pid=$!
  for ((attempts=0; attempts<1800; attempts++)); do
    [[ -f "$TEST_ROOT/barrier" ]] && break
    kill -0 "$installer_pid" 2>/dev/null || break
    sleep 0.05
  done
  [[ -f "$TEST_ROOT/barrier" ]] || {
    cat "$TEST_ROOT/upgrade.log"
    wait "$installer_pid" 2>/dev/null || true
    return 1
  }
  shim_pid="$(cat "$TEST_ROOT/barrier")"
  kill -9 "$installer_pid" 2>/dev/null || true
  wait "$installer_pid" 2>/dev/null || true
  kill -9 "$shim_pid" 2>/dev/null || true
  rm -f "$TEST_ROOT/barrier"
}

kill_at_finalize_barrier() {
  local installer_pid shim_pid attempts
  rm -f "$TEST_PROJECT/.claude/commands/rig-status.md"
  make_finalize_barrier
  RIG_KILL_HELPER="$REPO_ROOT/installer/upgrade-journal.py" \
    RIG_KILL_DECISION="$TEST_PROJECT/.rig-backup/.layer-in-progress" \
    RIG_KILL_BARRIER="$TEST_ROOT/barrier" \
    RIG_TEST_REAL_PYTHON="$(command -v python3)" \
    PATH="$TEST_ROOT/shim:$PATH" install_project > "$TEST_ROOT/upgrade.log" 2>&1 &
  installer_pid=$!
  for ((attempts=0; attempts<1800; attempts++)); do
    [[ -f "$TEST_ROOT/barrier" ]] && break
    kill -0 "$installer_pid" 2>/dev/null || break
    sleep 0.05
  done
  [[ -f "$TEST_ROOT/barrier" ]] || {
    cat "$TEST_ROOT/upgrade.log"
    wait "$installer_pid" 2>/dev/null || true
    return 1
  }
  shim_pid="$(cat "$TEST_ROOT/barrier")"
  kill -9 "$installer_pid" 2>/dev/null || true
  wait "$installer_pid" 2>/dev/null || true
  kill -9 "$shim_pid" 2>/dev/null || true
  rm -f "$TEST_ROOT/barrier"
}

assert_next_upgrade_converges() {
  local destination="$TEST_PROJECT/.claude/commands/rig-status.md" hash
  install_project > "$TEST_ROOT/retry.log" 2>&1 || {
    cat "$TEST_ROOT/retry.log"
    return 1
  }
  [ -s "$destination" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.layer-in-progress" ]
  hash="$(python3 - "$destination" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], 'rb').read()).hexdigest())
PY
)"
  grep -Fq "$hash  .claude/commands/rig-status.md" \
    "$TEST_PROJECT/.rig/memory/.rig-manifest"
}

@test "recovery removes an empty pending directory left before journal creation" {
  local record="$TEST_PROJECT/.rig-backup/.layer-in-progress"
  mkdir -p "$TEST_PROJECT/.rig-backup/.in-progress"
  python3 "$REPO_ROOT/installer/upgrade-journal.py" begin "$record" \
    --rollback-id 20261210_120000_999999

  run install_project --recover
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -n 60 >&3; return 1; }
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  [ ! -e "$record" ]
  assert_next_upgrade_converges
}

@test "recovery refuses to remove an unregistered pending directory through a symlinked backup root" {
  local record="$TEST_PROJECT/.rig-backup/.layer-in-progress"
  local outside="$TEST_ROOT/outside-backup"
  local existing="$TEST_ROOT/existing-rig-backup"
  mkdir -p "$outside/.in-progress"
  python3 "$REPO_ROOT/installer/upgrade-journal.py" begin "$record" \
    --rollback-id 20261210_120000_999999
  mv "$TEST_PROJECT/.rig/.rig-backup" "$existing"
  ln -s "$outside" "$TEST_PROJECT/.rig/.rig-backup"

  run install_project --recover
  [ "$status" -eq 2 ] || { printf '%s\n' "$output" | tail -n 60 >&3; return 1; }
  [ -d "$outside/.in-progress" ]
  [ -L "$TEST_PROJECT/.rig/.rig-backup" ]
  rm "$TEST_PROJECT/.rig/.rig-backup"
  mv "$existing" "$TEST_PROJECT/.rig/.rig-backup"
}

@test "SIGKILL before a selected copy rolls back the created-file intent" {
  kill_at_copy_barrier before

  run install_project --recover
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -n 60 >&3; return 1; }
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.claude/commands/rig-status.md" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  [[ "$output" == *"rolled back across"* ]] || return 1
  assert_next_upgrade_converges
}

@test "SIGKILL mid-copy removes partial created bytes during rollback" {
  kill_at_copy_barrier mid
  grep -Fxq 'interrupted copy' "$TEST_PROJECT/.claude/commands/rig-status.md"

  run install_project --recover
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.claude/commands/rig-status.md" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  assert_next_upgrade_converges
}

@test "SIGKILL after copy but before commit rolls back created bytes" {
  kill_at_copy_barrier after
  [ -s "$TEST_PROJECT/.claude/commands/rig-status.md" ]

  run install_project --recover
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.claude/commands/rig-status.md" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  assert_next_upgrade_converges
}

@test "SIGKILL after commit before backup finalization completes forward" {
  kill_at_finalize_barrier
  [ -f "$TEST_PROJECT/.rig-backup/.layer-in-progress/decision.json" ]
  [ -s "$TEST_PROJECT/.claude/commands/rig-status.md" ]

  run install_project --recover
  [ "$status" -eq 0 ]
  [ -s "$TEST_PROJECT/.claude/commands/rig-status.md" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.layer-in-progress" ]
  [[ "$output" == *"completed forward"* ]] || return 1
}

@test "SIGKILL during an existing-file replacement restores its prior bytes and backup" {
  local destination="$TEST_PROJECT/.claude/commands/rig-watch-ci.md"
  kill_at_copy_barrier mid existing
  grep -Fxq 'interrupted copy' "$destination"

  run install_project --recover
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  cmp -s "$destination" <(git -C "$REPO_ROOT" show \
    v1.36.0:templates/project/.claude/commands/rig-watch-ci.md)
  [[ "$output" == *"rolled back across"* ]] || return 1
}

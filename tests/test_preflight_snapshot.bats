#!/usr/bin/env bats
#
# Issue #472: before any write in an upgrade-family strategy run, take one
# full recursive "before" snapshot of the target project's entire
# Rig/provider footprint, independent of and prior to the existing
# per-file backup_file()/_upgrade_write() mechanism.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEMP_DIR="$(mktemp -d)"
  TEST_PROJECT="$TEMP_DIR/project"
  mkdir -p "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email test@test.com
  git -C "$TEST_PROJECT" config user.name Test
}

teardown() { rm -rf "$TEMP_DIR"; }

@test "preflight copy helper omits only a real captures directory" {
  local helper="$TEMP_DIR/preflight-helper.sh" src dst kind
  awk '/^preflight_copy_rig_memory\(\) \{/{copying=1}
       /^preflight_snapshot_project\(\) \{/{copying=0}
       copying {print}' "$INSTALLER" > "$helper"
  source "$helper"

  for kind in directory file symlink; do
    src="$TEMP_DIR/$kind-source"
    dst="$TEMP_DIR/$kind-snapshot"
    mkdir -p "$src/memory"
    printf 'other memory\n' > "$src/memory/neighbor.txt"
    case "$kind" in
      directory)
        mkdir -p "$src/memory/captures"
        printf 'capture evidence\n' > "$src/memory/captures/fixture.log"
        ;;
      file) printf 'user file\n' > "$src/memory/captures" ;;
      symlink)
        printf 'user target\n' > "$TEMP_DIR/target.txt"
        ln -s "$TEMP_DIR/target.txt" "$src/memory/captures"
        ;;
    esac
    preflight_copy_rig_tree "$src" "$dst" false
    cmp -s "$src/memory/neighbor.txt" "$dst/memory/neighbor.txt"
    case "$kind" in
      directory)
        [ -f "$src/memory/captures/fixture.log" ]
        [ ! -e "$dst/memory/captures" ]
        ;;
      file) cmp -s "$src/memory/captures" "$dst/memory/captures" ;;
      symlink) [ -L "$dst/memory/captures" ] ;;
    esac
  done
}

@test "OpenCode upgrade snapshot captures generated skills and commands" {
  local fake_bin="$TEMP_DIR/bin"
  mkdir -p "$fake_bin"
  cat > "$fake_bin/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$fake_bin/opencode"

  run env PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only \
    --project-agent opencode --target "$TEST_PROJECT" --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.opencode/skills/rig-help/SKILL.md" ]
  [ -f "$TEST_PROJECT/.opencode/commands/rig-help.md" ]

  run env PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only \
    --project-agent opencode --target "$TEST_PROJECT" --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  local snapshot
  snapshot="$(find "$TEST_PROJECT/.rig-backup/preflight-snapshots" -mindepth 1 -maxdepth 1 -type d)"
  cmp -s "$TEST_PROJECT/.opencode/skills/rig-help/SKILL.md" "$snapshot/.opencode/skills/rig-help/SKILL.md"
  cmp -s "$TEST_PROJECT/.opencode/commands/rig-help.md" "$snapshot/.opencode/commands/rig-help.md"
}

@test "upgrade strategy takes a whole-tree pre-flight snapshot before any write, in repo tracking mode" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  git -C "$TEST_PROJECT" add -A
  git -C "$TEST_PROJECT" commit -q -m "install"
  mkdir -p "$TEST_PROJECT/.rig/memory/captures"
  printf 'full capture evidence\n' > "$TEST_PROJECT/.rig/memory/captures/20260101T000000Z-fixture.log"
  printf 'other memory survives\n' > "$TEST_PROJECT/.rig/memory/snapshot-neighbor.txt"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  run find "$TEST_PROJECT/.rig-backup/preflight-snapshots" -mindepth 1 -maxdepth 1 -type d
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  local snap_dir="$output"
  [ -f "$snap_dir/CLAUDE.md" ]
  [ -d "$snap_dir/.claude" ]
  [ -d "$snap_dir/.rig" ]
  [ -f "$snap_dir/.rig/VERSION" ]
  [ -f "$TEST_PROJECT/.rig/memory/captures/20260101T000000Z-fixture.log" ]
  [ ! -e "$snap_dir/.rig/memory/captures" ]
  cmp -s "$TEST_PROJECT/.rig/memory/snapshot-neighbor.txt" "$snap_dir/.rig/memory/snapshot-neighbor.txt"
  [ -f "$snap_dir/bin/rig-session-resolve.py" ]
  cmp -s "$TEST_PROJECT/bin/rig-session-resolve.py" "$snap_dir/bin/rig-session-resolve.py"
  [ -f "$snap_dir/bin/rig-session-index.py" ]
  cmp -s "$TEST_PROJECT/bin/rig-session-index.py" "$snap_dir/bin/rig-session-index.py"
  # /rig-surface-review finding on PR #480: .git/hooks/ is documented
  # (install.sh's own footprint comment) as part of what Rig manages, and
  # is exactly the path lesson #15's original bug (a symlinked git hook
  # silently overwritten) hit -- without it in the snapshot, issue #473's
  # symlink-replaced doctor check would have no baseline to catch a
  # regression there.
  [ -d "$snap_dir/.git/hooks" ]
  [ -f "$snap_dir/.git/hooks/pre-commit.sample" ]
}

@test "pre-flight snapshot captures .git/hooks/, closing the gap that would leave issue #473's symlink check blind at the exact path lesson #15's bug hit" {
  # Lesson #15's original bug was specifically in stealth mode: repo/local
  # tracking installs git hooks via .husky/, never writing real (non
  # ".sample") files under .git/hooks/ at all -- only stealth mode's
  # _stealth_install_git_hook() does that, so stealth is the tracking mode
  # that must be tested here to match the actual historical bug shape.
  local rig_ext="$TEMP_DIR/external-rig"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$rig_ext" --strategy merge
  [ "$status" -eq 0 ]

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$rig_ext" --strategy upgrade
  [ "$status" -eq 0 ]

  local snap_dir
  snap_dir="$(find "$rig_ext/preflight-snapshots" -mindepth 1 -maxdepth 1 -type d)"
  [ -f "$snap_dir/.git/hooks/pre-commit" ]

  # Simulate the exact lesson #15 signature at this specific path: the
  # snapshot shows a symlink, current state shows a regular file.
  rm -f "$snap_dir/.git/hooks/pre-commit"
  ln -s /etc/hosts "$snap_dir/.git/hooks/pre-commit"
  [ -L "$snap_dir/.git/hooks/pre-commit" ]
  [ -f "$TEST_PROJECT/.git/hooks/pre-commit" ]
  [ ! -L "$TEST_PROJECT/.git/hooks/pre-commit" ]
}

@test "pre-flight snapshot in external/stealth tracking lands under EXTERNAL_RIG_DIR and includes the external .rig/ contents" {
  local rig_ext="$TEMP_DIR/external-rig"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$rig_ext" --strategy merge
  [ "$status" -eq 0 ]
  mkdir -p "$rig_ext/memory/captures"
  printf 'full capture evidence\n' > "$rig_ext/memory/captures/20260101T000000Z-fixture.log"
  printf 'other memory survives\n' > "$rig_ext/memory/snapshot-neighbor.txt"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$rig_ext" --strategy upgrade
  [ "$status" -eq 0 ]

  run find "$rig_ext/preflight-snapshots" -mindepth 1 -maxdepth 1 -type d
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  local snap_dir="$output"
  [ -f "$snap_dir/CLAUDE.md" ]
  [ -d "$snap_dir/.rig" ]
  [ -f "$snap_dir/.rig/VERSION" ]
  [ -f "$rig_ext/memory/captures/20260101T000000Z-fixture.log" ]
  [ ! -e "$snap_dir/.rig/memory/captures" ]
  cmp -s "$rig_ext/memory/snapshot-neighbor.txt" "$snap_dir/.rig/memory/snapshot-neighbor.txt"
  [ -f "$snap_dir/bin/rig-session-resolve.py" ]
  cmp -s "$TEST_PROJECT/bin/rig-session-resolve.py" "$snap_dir/bin/rig-session-resolve.py"
  [ -f "$snap_dir/bin/rig-session-index.py" ]
  cmp -s "$TEST_PROJECT/bin/rig-session-index.py" "$snap_dir/bin/rig-session-index.py"
  # The external .rig/ dir is this snapshot's own ancestor directory (both
  # preflight-snapshots/ and any .rig-backup/ transaction dirs live inside
  # it) -- neither may appear nested inside the snapshot's own .rig/ copy,
  # or the mechanism recurses into itself.
  [ ! -e "$snap_dir/.rig/preflight-snapshots" ]
  [ ! -e "$snap_dir/.rig/.rig-backup" ]
}

@test "agent-plan (dry run) never takes a pre-flight snapshot -- there is nothing to protect in a run that writes nothing" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  git -C "$TEST_PROJECT" add -A
  git -C "$TEST_PROJECT" commit -q -m "install"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy agent-plan
  [ ! -e "$TEST_PROJECT/.rig-backup/preflight-snapshots" ]
}

@test "merge strategy never takes a pre-flight snapshot -- only the upgrade family does" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.rig-backup/preflight-snapshots" ]
}

@test "agent-upgrade (real, non-dry-run mutation) takes a pre-flight snapshot" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  git -C "$TEST_PROJECT" add -A
  git -C "$TEST_PROJECT" commit -q -m "install"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy agent-upgrade
  [ "$status" -eq 0 ] || [ "$status" -eq 3 ]

  run find "$TEST_PROJECT/.rig-backup/preflight-snapshots" -mindepth 1 -maxdepth 1 -type d
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}

@test "pre-flight snapshot in external/stealth tracking excludes an existing backups/ dir, not just preflight-snapshots/ and .rig-backup/" {
  # backups/ (plural, no dash) is init_backup_dir()'s destination for
  # non-upgrade strategies in stealth/external tracking -- distinct from
  # preflight-snapshots/ and .rig-backup/, and only created once a real
  # per-file backup actually happens. Force one via --strategy overwrite
  # against an existing install before taking the snapshot, so all three
  # excluded names are genuinely present and exercised, not just asserted
  # absent by default.
  local rig_ext="$TEMP_DIR/external-rig"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$rig_ext" --strategy merge
  [ "$status" -eq 0 ]

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$rig_ext" --strategy overwrite
  [ "$status" -eq 0 ]
  [ -d "$rig_ext/backups" ]

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$rig_ext" --strategy upgrade
  [ "$status" -eq 0 ]

  run find "$rig_ext/preflight-snapshots" -mindepth 1 -maxdepth 1 -type d
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  local snap_dir="$output"
  [ ! -e "$snap_dir/.rig/backups" ]
}

@test "pre-flight snapshot retention keeps only the 5 most recent, pruning the oldest first" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  git -C "$TEST_PROJECT" add -A
  git -C "$TEST_PROJECT" commit -q -m "install"

  local i snap_root="$TEST_PROJECT/.rig-backup/preflight-snapshots"
  local -a all_snapshots=()
  for i in 1 2 3 4 5 6; do
    run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
      --project-name Test --tracking repo --strategy upgrade
    [ "$status" -eq 0 ]
    run find "$snap_root" -mindepth 1 -maxdepth 1 -type d
    [ "$status" -eq 0 ]
    # The single newest dir after this run -- the one just created.
    local newest
    newest="$(printf '%s\n' "$output" | sort | tail -1)"
    all_snapshots+=("$newest")
    sleep 1
  done

  run find "$snap_root" -mindepth 1 -maxdepth 1 -type d
  [ "$status" -eq 0 ]
  local count
  count="$(printf '%s\n' "$output" | grep -c .)"
  [ "$count" -eq 5 ]

  # The first (oldest) snapshot created across the 6 runs must be gone;
  # the last (newest) must still be present -- not just "5 remain", but
  # specifically the 5 most recent.
  [ ! -e "${all_snapshots[0]}" ]
  [ -e "${all_snapshots[5]}" ]
}

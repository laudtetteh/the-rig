#!/usr/bin/env bats
#
# tests/test_install_980_backup_ignored.bats — issue #980
#
# Repo/local tracking left .rig-backup/ unignored, so one upgrade followed by a
# routine `git add -A` staged the whole backup tree (100+ files in the original
# report). Backups are pre-upgrade copies of the project's own files: a
# local-only customization or a secret that never left the machine becomes
# publishable through a command nobody thought twice about.
#
# The fix writes the ignore entry on every install/upgrade — .git/info/exclude
# for the project-root tree in repo and local tracking, and the tracked
# .rig/.gitignore for the legacy in-repo layout — and repairs existing installs
# instead of only fresh ones. A staged-path guard in the commit hook is the
# defense in depth for when the entry is missing.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
}

teardown() { rm -rf "$TEST_ROOT"; }

install_project() {
  local tracking="$1" strategy="$2"
  shift 2
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --project-name Test --tracking "$tracking" --strategy "$strategy" "$@"
}

# A real upgrade, with a customized file so the backup tree is populated the
# way a user's machine would populate it.
upgrade_with_backups() {
  printf '\n# local customization\n' >> "$TEST_PROJECT/.claude/commands/rig-task.md"
  install_project "$1" upgrade
  [ "$status" -eq 0 ]
  [ -d "$TEST_PROJECT/.rig-backup" ]
}

# The whole issue in one assertion: stage everything, then prove no backup
# path made it into the index.
assert_no_backup_staged() {
  git -C "$TEST_PROJECT" add -A
  run git -C "$TEST_PROJECT" diff --cached --name-only
  [ "$status" -eq 0 ]
  [[ "$output" != *".rig-backup"* ]] || {
    echo "staged backup paths:" >&2
    printf '%s\n' "$output" | grep ".rig-backup" >&2 || true
    return 1
  }
}

@test "repo tracking: an upgrade leaves no stageable backup path (#980)" {
  install_project repo merge
  [ "$status" -eq 0 ]

  upgrade_with_backups repo

  # Both layouts: the project-root tree and the legacy in-repo one.
  run git -C "$TEST_PROJECT" check-ignore -q ".rig-backup/20260101/app.env"
  [ "$status" -eq 0 ]
  run git -C "$TEST_PROJECT" check-ignore -q ".rig/.rig-backup/20260101/app.env"
  [ "$status" -eq 0 ]

  # The entry lives in both places it must: per-clone exclude for the root
  # tree, tracked .rig/.gitignore for the in-repo tree.
  grep -qxF '/.rig-backup/' "$TEST_PROJECT/.git/info/exclude"
  grep -qxF '/.rig-backup/' "$TEST_PROJECT/.rig/.gitignore"

  assert_no_backup_staged
}

@test "local tracking: an upgrade leaves no stageable backup path (#980)" {
  install_project local merge
  [ "$status" -eq 0 ]

  upgrade_with_backups local

  run git -C "$TEST_PROJECT" check-ignore -q ".rig-backup/20260101/app.env"
  [ "$status" -eq 0 ]
  run git -C "$TEST_PROJECT" check-ignore -q ".rig/.rig-backup/20260101/app.env"
  [ "$status" -eq 0 ]
  grep -qxF '/.rig-backup/' "$TEST_PROJECT/.git/info/exclude"

  assert_no_backup_staged
}

@test "external tracking: project-root upgrade backups stay out of git (#1013)" {
  local ext="$TEST_ROOT/rig-ext"
  install_project external merge --rig-dir "$ext"
  [ "$status" -eq 0 ]

  # Simulate an existing external install from before the ignore fix.
  grep -qxF '/.rig-backup/' "$TEST_PROJECT/.git/info/exclude"
  grep -vxF '/.rig-backup/' "$TEST_PROJECT/.git/info/exclude" \
    > "$TEST_ROOT/exclude.tmp"
  mv "$TEST_ROOT/exclude.tmp" "$TEST_PROJECT/.git/info/exclude"
  run git -C "$TEST_PROJECT" check-ignore -q ".rig-backup/20260101/app.env"
  [ "$status" -ne 0 ]

  printf '\n# local customization\n' >> "$TEST_PROJECT/.claude/commands/rig-task.md"
  install_project external upgrade --rig-dir "$ext"
  [ "$status" -eq 0 ]
  [ -d "$TEST_PROJECT/.rig-backup" ]

  run git -C "$TEST_PROJECT" check-ignore -q ".rig-backup/20260101/app.env"
  [ "$status" -eq 0 ]
  grep -qxF '/.rig-backup/' "$TEST_PROJECT/.git/info/exclude"
  run git -C "$TEST_PROJECT" status --porcelain
  [ "$status" -eq 0 ]
  [[ "$output" != *".rig-backup/"* ]] || return 1
  assert_no_backup_staged

  install_project external upgrade --rig-dir "$ext"
  [ "$status" -eq 0 ]
  [ "$(grep -cx '/.rig-backup/' "$TEST_PROJECT/.git/info/exclude")" -eq 1 ]
}

# A project installed before this fix has no managed line anywhere. The next
# upgrade must repair it, even when .rig/.gitignore is a preserved
# customization that the copy loop refuses to overwrite.
@test "existing installs are repaired on the next upgrade (#980)" {
  install_project repo merge
  [ "$status" -eq 0 ]

  grep -vxF '/.rig-backup/' "$TEST_PROJECT/.rig/.gitignore" \
    > "$TEST_ROOT/ignore.tmp"
  mv "$TEST_ROOT/ignore.tmp" "$TEST_PROJECT/.rig/.gitignore"
  printf '\n# user customization\n' >> "$TEST_PROJECT/.rig/.gitignore"
  grep -vxF '/.rig-backup/' "$TEST_PROJECT/.git/info/exclude" \
    > "$TEST_ROOT/exclude.tmp"
  mv "$TEST_ROOT/exclude.tmp" "$TEST_PROJECT/.git/info/exclude"

  upgrade_with_backups repo
  [[ "$output" == *"Added /.rig-backup/ to .rig/.gitignore"* ]] || return 1
  [[ "$output" == *"Added /.rig-backup/ to .git/info/exclude"* ]] || return 1
  grep -qxF '/.rig-backup/' "$TEST_PROJECT/.rig/.gitignore"
  grep -qxF '/.rig-backup/' "$TEST_PROJECT/.git/info/exclude"
  grep -qxF '# user customization' "$TEST_PROJECT/.rig/.gitignore"

  # Idempotent: a second upgrade adds no duplicate lines.
  upgrade_with_backups repo
  [ "$(grep -cx '/.rig-backup/' "$TEST_PROJECT/.rig/.gitignore")" -eq 1 ]
  [ "$(grep -cx '/.rig-backup/' "$TEST_PROJECT/.git/info/exclude")" -eq 1 ]
  grep -qxF '# user customization' "$TEST_PROJECT/.rig/.gitignore"

  assert_no_backup_staged
}

@test "stealth tracking keeps backups out of the repo and writes no gitignore (#980)" {
  local ext="$TEST_ROOT/rig-ext"
  install_project stealth merge --rig-dir "$ext"
  [ "$status" -eq 0 ]

  printf '\n# local customization\n' >> "$ext/processes/SHIP_WORKFLOW.md"
  install_project stealth upgrade --rig-dir "$ext"
  [ "$status" -eq 0 ]

  # Rig-owned artifacts are backed up inside the external tree, not the repo.
  [ -n "$(find "$ext" -maxdepth 2 -type d \( -name .rig-backup -o -name backups \) -print -quit)" ]
  [ -n "$(find "$ext" -path "*.rig-backup*" -name SHIP_WORKFLOW.md -type f -print -quit)" ]

  # This installer never adds an ignore entry to a project file it does not
  # write: no .gitignore is created. Stealth's existing per-clone `.rig-backup/`
  # line is a safety net for project-root upgrade transactions, so the
  # meaningful assertions are that it is irrelevant (nothing stageable) and
  # that the tracked-file ignore never appears.
  [ ! -e "$TEST_PROJECT/.gitignore" ]

  assert_no_backup_staged
}

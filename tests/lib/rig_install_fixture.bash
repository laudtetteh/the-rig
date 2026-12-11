# shellcheck shell=bash
#
# tests/lib/rig_install_fixture.bash — shared install fixtures (issue #1077).
#
# A "seed from a released tag, then upgrade with the tree under test" pair is
# the dominant cost of every test that pins install, upgrade-report, manifest
# or rollback metadata: two full installer runs, each copying and hashing
# hundreds of files. The tests themselves differ only in what they do AFTER
# that state exists, so the files that need it build the state once in
# `setup_file`, snapshot it, and restore the snapshot per test.
#
# Snapshots are restored at the SAME absolute path the install was performed
# at. That matters: the upgrade writes absolute paths (report `target`,
# `rig_dir`, `backup_root`, `changes[].storage_root`, `changes[].backup_path`)
# into the project, and `rig upgrade rollback` reads `storage_root` from the
# report and refuses anything outside the running installation. Restoring at
# the original path keeps every one of those paths valid, so the fixture is
# byte-identical to a fresh seed+upgrade and no assertion changes meaning.
#
# Sourcing this file defines functions only; nothing runs until it is called.

# `status` and `output` are Bats globals assigned by `run` in the caller's frame.
# shellcheck disable=SC2154

RIG_FIXTURE_PRIOR_RELEASE="${RIG_FIXTURE_PRIOR_RELEASE:-v1.35.0}"

# rig_fixture_init_project DIR — git repository with one commit, no files.
rig_fixture_init_project() {
  local dir="$1"
  mkdir -p "$dir"
  git -C "$dir" init -q
  git -C "$dir" config user.email test@example.com
  git -C "$dir" config user.name Test
  git -C "$dir" commit -q --allow-empty -m init
}

# rig_fixture_release_tree REPO_ROOT — prints the extracted PRIOR_RELEASE tree.
#
# Extracted once per file (the extraction itself is cheap, but keeping it out
# of the per-test path removes one `git archive` per test).
rig_fixture_release_tree() {
  local repo_root="$1"
  local tree="${BATS_FILE_TMPDIR:-$BATS_TEST_TMPDIR}/installer-$RIG_FIXTURE_PRIOR_RELEASE"
  if [ ! -d "$tree" ]; then
    mkdir -p "$tree"
    git -C "$repo_root" archive "$RIG_FIXTURE_PRIOR_RELEASE" | tar -xf - -C "$tree"
  fi
  printf '%s\n' "$tree"
}

# rig_fixture_seed_install INSTALLER TARGET [PROJECT_NAME]
rig_fixture_seed_install() {
  local installer="$1" target="$2" name="${3:-Fixture}"
  run bash "$installer" --project-only --target "$target" \
    --project-name "$name" --tracking repo --strategy merge --project-agent claude </dev/null
  [ "$status" -eq 0 ]
}

# rig_fixture_upgrade INSTALLER TARGET [PROJECT_NAME]
rig_fixture_upgrade() {
  local installer="$1" target="$2" name="${3:-Fixture}"
  run bash "$installer" --project-only --target "$target" \
    --project-name "$name" --tracking repo --strategy upgrade --project-agent claude </dev/null
  [ "$status" -eq 0 ]
}

# rig_fixture_snapshot SOURCE SNAPSHOT — replace SNAPSHOT with a copy of SOURCE.
rig_fixture_snapshot() {
  rm -rf "$2"
  cp -a "$1" "$2"
}

# rig_fixture_restore SNAPSHOT TARGET — reset TARGET to exact snapshot state.
rig_fixture_restore() {
  rm -rf "$2"
  cp -a "$1" "$2"
}

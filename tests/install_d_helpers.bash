#!/usr/bin/env bash
#
# tests/install_d_helpers.bash — shared header for test_install_d.bats and
# test_install_d_part2.bats.
#
# The two files are one logical suite (install.sh integration, "shard d").
# They were split at a section boundary -- install-time configuration in
# test_install_d.bats, installed-hook and upgrade-artifact behaviour in
# test_install_d_part2.bats -- so each half can be planned into its own CI
# shard (issue #991, where the unsplit file was the whole suite's floor).
# Both files `load` this header instead of carrying duplicate copies, so the
# halves cannot drift apart and each remains fully self-contained and
# independently runnable.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  # Create an isolated temp dir and a bare git repo inside it for each test.
  TEMP_DIR="$(mktemp -d)"
  TEST_PROJECT="$TEMP_DIR/test-project"
  mkdir -p "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@test.com"
  git -C "$TEST_PROJECT" config user.name "Test"
}

teardown() {
  rm -rf "$TEMP_DIR"
}

# install.sh resolves --target with `cd … && pwd -P`, so a mktemp path under
# /var/folders/… on macOS is reported as /private/var/folders/… . Resolve an
# expected path the same way before comparing it with installer output (#1071).
physical_path() { (cd "$1" && pwd -P); }

run_installer() {
  # Convenience wrapper: always project-only, into TEST_PROJECT, with a fixed name.
  # Defaults to --tracking repo so tests remain isolated in TEMP_DIR.
  # Tests that need stealth/external tracking pass --tracking explicitly (overrides).
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --tracking repo \
    "$@"
}

_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

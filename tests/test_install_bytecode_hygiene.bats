#!/usr/bin/env bats
#
# tests/test_install_bytecode_hygiene.bats
#
# A dirty template tree -- any test or developer that imported a helper from
# templates/project/bin -- leaves __pycache__ behind. The installer must not
# copy it: a fresh stealth install is asserted to be bytecode-free, and CI runs
# tests in an order we do not control.
#
# #795 covers the other half: an install made before that guard existed keeps
# the bytecode files and their manifest rows. An upgrade must drop the rows and
# remove only the files whose content still matches the recorded baseline.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
}

@test "installer skips __pycache__ and .pyc files when copying templates" {
  run grep -F 'if [[ "$rel" == *__pycache__* || "$rel" == *.pyc ]]; then' "$INSTALLER"
  [ "$status" -eq 0 ]
}

@test "a template tree containing bytecode installs no bytecode" {
  local src="$BATS_TEST_TMPDIR/src" target="$BATS_TEST_TMPDIR/project"
  mkdir -p "$src" "$target"
  # Minimal installer copy: enough to exercise the project-file loop without
  # depending on the real templates.
  cp "$INSTALLER" "$src/install.sh"
  cp -R "$REPO_ROOT/templates" "$src/templates"
  cp -R "$REPO_ROOT/installer" "$src/installer"
  mkdir -p "$src/templates/project/bin/__pycache__"
  : > "$src/templates/project/bin/__pycache__/helper.cpython-39.pyc"
  : > "$src/templates/project/bin/stray.pyc"

  git -C "$target" init -q
  printf '{"scripts":{}}\n' > "$target/package.json"
  run bash "$src/install.sh" --project-only --target "$target" \
    --project-name Bytecode --tracking repo --strategy merge
  [ "$status" -eq 0 ]

  [ ! -e "$target/bin/__pycache__" ]
  [ ! -e "$target/bin/stray.pyc" ]
  # The real bin contents still install.
  [ -f "$target/bin/rig-path.py" ]
}

# ── #795: bytecode paths an earlier upgrade left behind ───────────────────────

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

# Record a manifest row for a path, as an install from a dirty tree would.
track_path() {
  printf '%s  %s\n' "$(sha256_of "$PROJECT/$1")" "$1" >> "$PROJECT/.rig/memory/.rig-manifest"
}

# Fresh project, installed once with merge (so a prior manifest exists) and
# ready for an upgrade run. No package.json: that would put the merge install on
# the "Initialize Husky?" prompt path, which a bytecode fixture does not need.
install_then_upgrade_target() {
  PROJECT="$BATS_TEST_TMPDIR/project795"
  mkdir -p "$PROJECT"
  git -C "$PROJECT" init -q
  run bash "$INSTALLER" --project-only --target "$PROJECT" --project-name Bytecode \
    --tracking repo --project-agent both --strategy merge </dev/null
  if [ "$status" -ne 0 ]; then
    printf 'merge install failed (exit %s)\n%s\n' "$status" "$output" >&3
  fi
  [ "$status" -eq 0 ]
}

run_upgrade() {
  run bash "$INSTALLER" --project-only --target "$PROJECT" --project-name Bytecode \
    --tracking repo --project-agent both --strategy upgrade </dev/null
  if [ "$status" -ne 0 ]; then
    printf 'upgrade failed (exit %s)\n%s\n' "$status" "$output" >&3
  fi
}

@test "upgrade: bytecode rows left by a dirty template install are dropped and untouched files removed" {
  install_then_upgrade_target
  mkdir -p "$PROJECT/bin/__pycache__"
  printf 'installer bytecode\n' > "$PROJECT/bin/__pycache__/installed.pyc"
  track_path bin/__pycache__/installed.pyc
  # A row whose file is already gone: bookkeeping only, nothing to delete.
  printf '%s  %s\n' '0000000000000000000000000000000000000000000000000000000000000000' \
    'bin/__pycache__/gone.pyc' >> "$PROJECT/.rig/memory/.rig-manifest"

  run_upgrade
  [ "$status" -eq 0 ]
  case "$output" in
    *"Removed stale bytecode artifact: bin/__pycache__/installed.pyc"*) ;;
    *) return 1 ;;
  esac

  [ ! -e "$PROJECT/bin/__pycache__/installed.pyc" ]
  # Nothing installer-written is left, so the directory itself goes too.
  [ ! -e "$PROJECT/bin/__pycache__" ]
  run grep -F 'bin/__pycache__/installed.pyc' "$PROJECT/.rig/memory/.rig-manifest"
  [ "$status" -ne 0 ]
  run grep -F 'bin/__pycache__/gone.pyc' "$PROJECT/.rig/memory/.rig-manifest"
  [ "$status" -ne 0 ]
  # The removed file stays recoverable from the run's backup.
  [ -n "$(find "$PROJECT/.rig-backup" -name 'installed.pyc' -type f)" ]
}

@test "upgrade: a bytecode file the user rewrote is preserved, reported and keeps its row" {
  local summary
  install_then_upgrade_target
  mkdir -p "$PROJECT/bin/__pycache__"
  printf 'installer bytecode\n' > "$PROJECT/bin/__pycache__/edited.pyc"
  track_path bin/__pycache__/edited.pyc
  printf 'user replacement\n' > "$PROJECT/bin/__pycache__/edited.pyc"

  run_upgrade
  [ "$status" -eq 0 ]
  summary="$output"

  grep -Fq 'user replacement' "$PROJECT/bin/__pycache__/edited.pyc"
  run grep -F 'bin/__pycache__/edited.pyc' "$PROJECT/.rig/memory/.rig-manifest"
  [ "$status" -eq 0 ]
  case "$summary" in
    *"Preserved customized bytecode path: bin/__pycache__/edited.pyc"*) ;;
    *) return 1 ;;
  esac
  case "$summary" in
    *"Skipped customized: 1"*) ;;
    *) return 1 ;;
  esac
}

@test "upgrade: a bytecode path outside bin loses only its manifest row" {
  install_then_upgrade_target
  mkdir -p "$PROJECT/docs/__pycache__"
  printf 'installer bytecode\n' > "$PROJECT/docs/__pycache__/helper.pyc"
  track_path docs/__pycache__/helper.pyc

  run_upgrade
  [ "$status" -eq 0 ]

  # Deletion is scoped to bin/; the file survives even though Rig wrote it.
  grep -Fq 'installer bytecode' "$PROJECT/docs/__pycache__/helper.pyc"
  run grep -F 'docs/__pycache__/helper.pyc' "$PROJECT/.rig/memory/.rig-manifest"
  [ "$status" -ne 0 ]
}

#!/usr/bin/env bats
#
# tests/test_install_bytecode_hygiene.bats
#
# A dirty template tree -- any test or developer that imported a helper from
# templates/project/bin -- leaves __pycache__ behind. The installer must not
# copy it: a fresh stealth install is asserted to be bytecode-free, and CI runs
# tests in an order we do not control.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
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

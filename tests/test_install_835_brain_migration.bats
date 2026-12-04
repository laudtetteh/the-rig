#!/usr/bin/env bats
#
# tests/test_install_835_brain_migration.bats — issue #835
#
# The global brain split (#819) reached fresh installs only. An upgraded
# install kept the pre-split 318-line core forever because CLAUDE.md is
# structurally user-owned and the upgrade preserved every user-owned file.
#
# This suite pins the deterministic migration:
#   * an installed brain that exactly matches a known shipped pre-split
#     template is replaced with the new split core;
#   * any other brain is preserved, with the new core written beside it as
#     CLAUDE.md.rig-new plus the exact merge command;
#   * a fresh install is unchanged;
#   * doctor's pre-split advisory clears after the unmodified migration.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  OLD_BRAIN="$REPO_ROOT/tests/fixtures/global-brain-v1.32.1.md"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
}

teardown() { rm -rf "$TEST_ROOT"; }

install_global() {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --global-only --global-agent claude --strategy "$1"
}

install_project() {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy merge
}

@test "an unmodified v1.32.1 brain is migrated to the split core (#835)" {
  install_global merge
  [ "$status" -eq 0 ]
  install_project
  [ "$status" -eq 0 ]

  # Materialize the exact v1.32.1 core on disk. The installer must recognize
  # it by content, not by trusting the manifest owner field.
  cp "$OLD_BRAIN" "$TEST_HOME/.claude/CLAUDE.md"

  install_global upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Migrated"* ]] || return 1
  cmp -s "$TEST_HOME/.claude/CLAUDE.md" "$REPO_ROOT/templates/global/CLAUDE.md"
  [ ! -e "$TEST_HOME/.claude/CLAUDE.md.rig-new" ]

  # The doctor advisory for a pre-split core must clear now that the brain
  # references the installed rig-rules files.
  run env HOME="$TEST_HOME" bash -c 'cd "$1" && ./bin/rig doctor --json' _ "$TEST_PROJECT"
  [ "$status" -le 1 ]
  printf '%s' "$output" | python3 -c '
import json, sys
report = json.load(sys.stdin)
item = next(c for c in report["checks"] if c["name"] == "global_brain_rules")
assert item["state"] == "pass", item
assert "on-demand rule files" in item["detail"], item
'
}

@test "a customized brain is preserved with a CLAUDE.md.rig-new sidecar (#835)" {
  install_global merge
  [ "$status" -eq 0 ]
  printf '\n# my local addition\n' >> "$TEST_HOME/.claude/CLAUDE.md"

  install_global upgrade
  [ "$status" -eq 0 ]
  grep -q '# my local addition' "$TEST_HOME/.claude/CLAUDE.md"
  cmp -s "$TEST_HOME/.claude/CLAUDE.md.rig-new" "$REPO_ROOT/templates/global/CLAUDE.md"
  [[ "$output" == *"CLAUDE.md.rig-new"* ]] || return 1
  [[ "$output" == *"diff -u"* ]] || return 1
}

@test "a fresh install lands the split core with no sidecar (#835)" {
  install_global merge
  [ "$status" -eq 0 ]
  cmp -s "$TEST_HOME/.claude/CLAUDE.md" "$REPO_ROOT/templates/global/CLAUDE.md"
  [ ! -e "$TEST_HOME/.claude/CLAUDE.md.rig-new" ]
  [ ! -e "$TEST_HOME/.claude/CLAUDE.md.rig-old" ]
}

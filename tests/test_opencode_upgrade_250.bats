#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TEST_ROOT="$BATS_TEST_TMPDIR/upgrade"
  OLD_SOURCE="$TEST_ROOT/v1.35.0"
  PROJECT="$TEST_ROOT/project"
  TEST_HOME="$TEST_ROOT/home"
  FAKE_BIN="$TEST_ROOT/bin"
  mkdir -p "$OLD_SOURCE" "$PROJECT" "$TEST_HOME" "$FAKE_BIN"
  git -C "$REPO_ROOT" archive v1.35.0 | tar -x -C "$OLD_SOURCE" || return 1
  git -C "$PROJECT" init -q
  cat > "$FAKE_BIN/opencode" <<'SH'
#!/usr/bin/env bash
printf 'opencode v%s\n' "$RIG_TEST_OPENCODE_VERSION"
SH
  chmod +x "$FAKE_BIN/opencode"
}

@test "v1.35.0 OpenCode project upgrades to the exact 2.5.0 adapter contract" {
  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:$PATH" RIG_TEST_OPENCODE_VERSION=2.4.2 \
    bash "$OLD_SOURCE/install.sh" --project-only --target "$PROJECT" \
    --project-name Test --project-agent opencode --tracking repo --strategy merge --yes
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
  [ -f "$PROJECT/.opencode/rig-guard/core.mjs" ]
  mkdir -p "$PROJECT/.opencode/commands"
  printf 'User command remains owned by the project.\n' > "$PROJECT/.opencode/commands/local.md"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:$PATH" RIG_TEST_OPENCODE_VERSION=2.5.0 \
    bash "$REPO_ROOT/install.sh" --project-only --target "$PROJECT" \
    --project-agent opencode --tracking repo --strategy upgrade --yes
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
  for adapter in guard session lifecycle observer; do
    grep -Fq 'PINNED_VERSION = "2.5.0"' "$PROJECT/.opencode/rig-$adapter/core.mjs" || return 1
    grep -Fq 'TESTED_VERSIONS = Object.freeze(["2.4.2", "2.4.5", "2.4.6", "2.5.0"])' \
      "$PROJECT/.opencode/rig-$adapter/core.mjs" || return 1
  done
  grep -Fq 'User command remains owned by the project.' "$PROJECT/.opencode/commands/local.md" || return 1
  grep -Fq '2.5.0' "$PROJECT/.opencode/commands/rig-task.md" || return 1
}

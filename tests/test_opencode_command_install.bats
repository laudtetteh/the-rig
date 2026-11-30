#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  TEST_RIG_DIR="$TEST_ROOT/rig-dir"
  TEST_BIN="$TEST_ROOT/bin"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT/.opencode/commands" "$TEST_BIN"
  git -C "$TEST_PROJECT" init -q
  cat > "$TEST_BIN/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$TEST_BIN/opencode"
}

teardown() { rm -rf "$TEST_ROOT"; }

install_opencode() {
  env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$REPO_ROOT/install.sh" \
    --project-only --project-agent opencode --target "$TEST_PROJECT" \
    --tracking stealth --rig-dir "$TEST_RIG_DIR" --strategy "$1"
}

@test "OpenCode command ownership is confined to exact Rig command files" {
  run bash -c '
    eval "$(sed -n "/^is_rig_owned()/,/^}/p" "$1")"
    eval "$(sed -n "/^is_generated_opencode_skill()/,/^}/p" "$1")"
    eval "$(sed -n "/^is_generated_opencode_command()/,/^}/p" "$1")"
    eval "$(sed -n "/^manifest_artifact_source()/,/^}/p" "$1")"
    is_generated_opencode_command .opencode/commands/rig-help.md || exit 1
    is_rig_owned .opencode/commands/rig-help.md || exit 1
    [[ "$(manifest_artifact_source .opencode/commands/rig-help.md)" == generated-opencode ]] || exit 1
    is_generated_opencode_command .opencode/commands/rig-user/nested.md && exit 1
    is_generated_opencode_command .opencode/commands/user-help.md && exit 1
    is_rig_owned .opencode/commands/rig-user/nested.md && exit 1
    exit 0
  ' _ "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
}

@test "OpenCode commands install with provenance and preserve user command collisions" {
  printf 'user command\n' > "$TEST_PROJECT/.opencode/commands/rig-task.md"
  printf 'personal command\n' > "$TEST_PROJECT/.opencode/commands/personal.md"
  printf '{"plugin":["user-plugin"]}\n' > "$TEST_PROJECT/.opencode/opencode.jsonc"

  run install_opencode overwrite
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.opencode/commands/rig-help.md" ]
  [ "$(cat "$TEST_PROJECT/.opencode/commands/rig-task.md")" = 'user command' ]
  [ "$(cat "$TEST_PROJECT/.opencode/commands/personal.md")" = 'personal command' ]
  [ "$(cat "$TEST_PROJECT/.opencode/opencode.jsonc")" = '{"plugin":["user-plugin"]}' ]
  jq -e '.entries[".opencode/commands/rig-help.md"].owner == "rig" and
    .entries[".opencode/commands/rig-help.md"].source == "generated-opencode" and
    .entries[".opencode/commands/rig-help.md"].generator == "opencode-mirror" and
    .entries[".opencode/commands/rig-help.md"].provider == "opencode" and
    (.entries[".opencode/commands/rig-task.md"] == null)' \
    "$TEST_RIG_DIR/memory/.rig-manifest.json" >/dev/null
  git -C "$TEST_PROJECT" check-ignore -q .opencode/commands/rig-help.md
  if git -C "$TEST_PROJECT" check-ignore -q .opencode/commands/rig-task.md; then return 1; fi
  if git -C "$TEST_PROJECT" check-ignore -q .opencode/commands/personal.md; then return 1; fi
  run python3 "$REPO_ROOT/installer/audit-stealth.py" "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e 'any(.artifacts[]; .path == ".opencode/commands/rig-help.md" and .status == "excluded") and all(.artifacts[]; .path != ".opencode/commands/rig-task.md")' >/dev/null

  printf 'customized\n' > "$TEST_PROJECT/.opencode/commands/rig-help.md"
  run install_opencode upgrade
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_PROJECT/.opencode/commands/rig-help.md")" = customized ]
  [ "$(cat "$TEST_PROJECT/.opencode/commands/rig-task.md")" = 'user command' ]
}

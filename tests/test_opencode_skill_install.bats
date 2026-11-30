#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  TEST_RIG_DIR="$TEST_ROOT/external-rig"
  TEST_BIN="$TEST_ROOT/bin"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT" "$TEST_BIN" \
    "$TEST_PROJECT/.opencode/skills/rig-task"
  git -C "$TEST_PROJECT" init -q
  cat > "$TEST_BIN/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
  printf 'opencode v2.4.2\n'
fi
SH
  chmod +x "$TEST_BIN/opencode"
  printf 'user-owned task skill\n' > "$TEST_PROJECT/.opencode/skills/rig-task/SKILL.md"
  printf '{"plugin":["user-plugin"],"mcp":{"user-server":{}}}\n' > "$TEST_PROJECT/.opencode/opencode.jsonc"
}

teardown() { rm -rf "$TEST_ROOT"; }

@test "OpenCode Rig ownership covers only one skill directory segment" {
  run bash -c '
    source <(sed -n "/^is_rig_owned()/,/^}/p" "$1")
    source <(sed -n "/^is_generated_opencode_skill()/,/^}/p" "$1")
    source <(sed -n "/^manifest_artifact_source()/,/^}/p" "$1")
    is_rig_owned .opencode/skills/rig-help/SKILL.md || exit 1
    is_generated_opencode_skill .opencode/skills/rig-help/SKILL.md || exit 1
    [[ "$(manifest_artifact_source .opencode/skills/rig-help/SKILL.md)" == generated-opencode ]] || exit 1
    is_rig_owned .opencode/skills/rig-personal/nested/SKILL.md && exit 1
    is_generated_opencode_skill .opencode/skills/rig-personal/nested/SKILL.md && exit 1
    [[ "$(manifest_artifact_source .opencode/skills/rig-personal/nested/SKILL.md)" != generated-opencode ]] || exit 1
  ' _ "$INSTALLER"
  [ "$status" -eq 0 ]
}

@test "OpenCode skills use external provenance and exact stealth exclusions without hiding user files" {
  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" \
    --project-only --project-agent opencode --target "$TEST_PROJECT" \
    --tracking stealth --rig-dir "$TEST_RIG_DIR" --strategy overwrite
  [ "$status" -eq 0 ]

  [ -f "$TEST_PROJECT/.opencode/skills/rig-help/SKILL.md" ]
  [ "$(cat "$TEST_PROJECT/.opencode/skills/rig-task/SKILL.md")" = "user-owned task skill" ]
  [ "$(cat "$TEST_PROJECT/.opencode/opencode.jsonc")" = '{"plugin":["user-plugin"],"mcp":{"user-server":{}}}' ]
  [ ! -e "$TEST_PROJECT/.agents" ]
  [ ! -e "$TEST_PROJECT/.codex" ]
  [ ! -e "$TEST_PROJECT/.claude/settings.json" ]
  [ -f "$TEST_RIG_DIR/memory/.rig-manifest" ]
  /usr/bin/grep -q '  .opencode/skills/rig-help/SKILL.md$' "$TEST_RIG_DIR/memory/.rig-manifest"
  if /usr/bin/grep -q '  .opencode/skills/rig-task/SKILL.md$' "$TEST_RIG_DIR/memory/.rig-manifest"; then return 1; fi

  jq -e '.entries[".opencode/skills/rig-help/SKILL.md"].source == "generated-opencode" and
    .entries[".opencode/skills/rig-help/SKILL.md"].generator == "opencode-mirror" and
    .entries[".opencode/skills/rig-help/SKILL.md"].provider == "opencode" and
    .entries[".opencode/skills/rig-help/SKILL.md"].owner == "rig"' \
    "$TEST_RIG_DIR/memory/.rig-manifest.json" >/dev/null
  run python3 "$REPO_ROOT/installer/validate-manifest-provenance.py" \
    "$TEST_RIG_DIR/memory/.rig-manifest.json"
  [ "$status" -eq 0 ]

  run git -C "$TEST_PROJECT" check-ignore -q -- .opencode/skills/rig-help/SKILL.md
  [ "$status" -eq 0 ]
  run git -C "$TEST_PROJECT" check-ignore -q -- .opencode/skills/rig-task/SKILL.md
  [ "$status" -eq 1 ]
  run git -C "$TEST_PROJECT" check-ignore -q -- .opencode/opencode.jsonc
  [ "$status" -eq 1 ]

  run python3 "$REPO_ROOT/installer/audit-stealth.py" "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e 'any(.artifacts[]; .path == ".opencode/skills/rig-help/SKILL.md" and .status == "excluded") and all(.artifacts[]; .path != ".opencode/opencode.jsonc")' >/dev/null
}

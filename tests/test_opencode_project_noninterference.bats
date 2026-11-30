#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  TEST_BIN="$TEST_ROOT/bin"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT" "$TEST_BIN"
  git -C "$TEST_PROJECT" init -q

  cat > "$TEST_BIN/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
  printf 'opencode v2.4.2\n'
fi
SH
  chmod +x "$TEST_BIN/opencode"
}

teardown() { rm -rf "$TEST_ROOT"; }

install_opencode() {
  env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" \
    --project-only --project-agent opencode --target "$TEST_PROJECT" \
    --strategy "$1" --tracking repo
}

@test "OpenCode-only install preserves user-owned OpenCode data and avoids other provider configs" {
  mkdir -p "$TEST_PROJECT/.opencode/skills/user-skill" \
    "$TEST_PROJECT/.opencode/commands" "$TEST_PROJECT/.opencode/user-data"
  cat > "$TEST_PROJECT/.opencode/opencode.jsonc" <<'JSONC'
{
  // User-owned comment and provider settings must survive unchanged.
  "plugin": ["user-plugin"],
  "mcp": {"user-server": {"type": "local", "command": ["user-mcp"]}},
  "permission": {"edit": "ask"},
  "user-setting": {"keep": true},
}
JSONC
  printf 'user skill body\n' > "$TEST_PROJECT/.opencode/skills/user-skill/SKILL.md"
  printf 'user command body\n' > "$TEST_PROJECT/.opencode/commands/user-command.md"
  printf 'arbitrary user data\n' > "$TEST_PROJECT/.opencode/user-data/keep.txt"

  cp "$TEST_PROJECT/.opencode/opencode.jsonc" "$TEST_ROOT/config.before"
  cp "$TEST_PROJECT/.opencode/skills/user-skill/SKILL.md" "$TEST_ROOT/skill.before"
  cp "$TEST_PROJECT/.opencode/commands/user-command.md" "$TEST_ROOT/command.before"
  cp "$TEST_PROJECT/.opencode/user-data/keep.txt" "$TEST_ROOT/extra.before"

  run install_opencode merge
  [ "$status" -eq 0 ]
  cmp "$TEST_ROOT/config.before" "$TEST_PROJECT/.opencode/opencode.jsonc"
  cmp "$TEST_ROOT/skill.before" "$TEST_PROJECT/.opencode/skills/user-skill/SKILL.md"
  cmp "$TEST_ROOT/command.before" "$TEST_PROJECT/.opencode/commands/user-command.md"
  cmp "$TEST_ROOT/extra.before" "$TEST_PROJECT/.opencode/user-data/keep.txt"
  [ ! -e "$TEST_PROJECT/.claude" ]
  [ ! -e "$TEST_PROJECT/.codex" ]
  [ "$(python3 "$REPO_ROOT/installer/read-target-state.py" "$TEST_PROJECT/.rig/install-targets.json")" = opencode ]
}

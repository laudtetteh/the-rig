#!/usr/bin/env bats

# OpenCode project artifacts must follow the selected Rig tracking mode while
# preserving unrelated user files under the same .opencode directory.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TEST_ROOT="$BATS_TEST_TMPDIR/opencode-tracking"
  TEST_HOME="$TEST_ROOT/home"
  TEST_BIN="$TEST_ROOT/bin"
  TEST_PROJECT="$TEST_ROOT/project"
  TEST_RIG_DIR="$TEST_ROOT/rig-state"
  mkdir -p "$TEST_HOME" "$TEST_BIN" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email test@example.com
  git -C "$TEST_PROJECT" config user.name Test
  printf 'fixture\n' > "$TEST_PROJECT/README"
  git -C "$TEST_PROJECT" add README
  git -C "$TEST_PROJECT" commit -qm seed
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
    --project-name Test --tracking "$1" --strategy merge "${@:2}"
}

@test "repo tracking records generated OpenCode skills and leaves user skills visible" {
  mkdir -p "$TEST_PROJECT/.opencode/skills/user-owned"
  printf 'user skill\n' > "$TEST_PROJECT/.opencode/skills/user-owned/SKILL.md"
  run install_opencode repo
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.opencode/skills/rig-task/SKILL.md" ]
  [ "$(cat "$TEST_PROJECT/.opencode/skills/user-owned/SKILL.md")" = 'user skill' ]
  if git -C "$TEST_PROJECT" check-ignore -q .opencode/skills/rig-task/SKILL.md; then return 1; fi
  if git -C "$TEST_PROJECT" check-ignore -q .opencode/skills/user-owned/SKILL.md; then return 1; fi
  grep -Fq '  .opencode/skills/rig-task/SKILL.md' "$TEST_PROJECT/.rig/memory/.rig-manifest"
  jq -e '.entries[".opencode/skills/rig-task/SKILL.md"].provider == "opencode"' \
    "$TEST_PROJECT/.rig/memory/.rig-manifest.json" >/dev/null
}

@test "external Rig directory records OpenCode skills without moving user project files" {
  mkdir -p "$TEST_PROJECT/.opencode/skills/user-owned"
  printf 'user skill\n' > "$TEST_PROJECT/.opencode/skills/user-owned/SKILL.md"
  run install_opencode external --rig-dir "$TEST_RIG_DIR"
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.opencode/skills/rig-task/SKILL.md" ]
  [ "$(cat "$TEST_PROJECT/.opencode/skills/user-owned/SKILL.md")" = 'user skill' ]
  [ ! -e "$TEST_PROJECT/.rig" ]
  [ "$(cat "$TEST_PROJECT/.rigpath")" = "$TEST_RIG_DIR" ]
  grep -Fq '  .opencode/skills/rig-task/SKILL.md' "$TEST_RIG_DIR/memory/.rig-manifest"
}

@test "stealth tracking excludes only Rig-owned OpenCode skills and bootstrap restores only those" {
  local linked="$TEST_ROOT/linked"
  mkdir -p "$TEST_PROJECT/.opencode/skills/user-owned"
  printf 'user skill\n' > "$TEST_PROJECT/.opencode/skills/user-owned/SKILL.md"
  run install_opencode stealth --rig-dir "$TEST_RIG_DIR"
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.opencode/skills/rig-task/SKILL.md" ]
  git -C "$TEST_PROJECT" check-ignore -q .opencode/skills/rig-task/SKILL.md
  if git -C "$TEST_PROJECT" check-ignore -q .opencode/skills/user-owned/SKILL.md; then return 1; fi

  run python3 "$REPO_ROOT/installer/audit-stealth.py" "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e \
    '.leak_count == 0 and any(.artifacts[]; .path == ".opencode/skills/rig-task/SKILL.md" and .status == "excluded") and all(.artifacts[]; .path != ".opencode/skills/user-owned/SKILL.md")' >/dev/null

  git -C "$TEST_PROJECT" worktree add -qb linked "$linked"
  run bash -c 'cd "$1" && "$2" worktree bootstrap' bash "$linked" "$TEST_PROJECT/bin/rig"
  [ "$status" -eq 0 ]
  [ -f "$linked/.opencode/skills/rig-task/SKILL.md" ]
  [ ! -e "$linked/.opencode/skills/user-owned/SKILL.md" ]
}

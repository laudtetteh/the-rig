#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  MATRIX_ROOT="$BATS_TEST_TMPDIR/provider-matrix"
  MATRIX_HOME="$MATRIX_ROOT/home"
  MATRIX_BIN="$MATRIX_ROOT/bin"
  mkdir -p "$MATRIX_HOME" "$MATRIX_BIN"
  for provider in claude codex; do
    cat > "$MATRIX_BIN/$provider" <<'SH'
#!/usr/bin/env bash
printf '1.0.0\n'
SH
    chmod +x "$MATRIX_BIN/$provider"
  done
  cat > "$MATRIX_BIN/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$MATRIX_BIN/opencode"
}

@test "project preflight resolves every provider selection without writing target state" {
  local project="$MATRIX_ROOT/project"
  mkdir -p "$project"
  git -C "$project" init -q
  while IFS='|' read -r selector expected has_opencode; do
    run env HOME="$MATRIX_HOME" PATH="$MATRIX_BIN:$PATH" bash "$REPO_ROOT/install.sh" \
      --project-only --project-agent "$selector" --target "$project" --preflight --json
    [ "$status" -eq 0 ]
    printf '%s' "$output" | jq -e --argjson expected "$expected" \
      --argjson has_opencode "$has_opencode" \
      '.layers.project.agents == $expected and
       (any(.dependencies[]; .id == "opencode") == $has_opencode)' >/dev/null
    [ ! -e "$project/.rig" ]
    [ ! -e "$project/.rigpath" ]
    [ ! -e "$project/.opencode" ]
  done <<'MATRIX'
claude|["claude"]|false
codex|["codex"]|false
opencode|["opencode"]|true
both|["claude","codex"]|false
opencode,claude|["claude","opencode"]|true
opencode,codex|["codex","opencode"]|true
all|["claude","codex","opencode"]|true
none|[]|false
MATRIX
}

@test "OpenCode project assets follow repo external and stealth tracking without hiding user commands" {
  local mode project rig_dir manifest
  for mode in repo external stealth; do
    project="$MATRIX_ROOT/$mode-project"
    rig_dir="$MATRIX_ROOT/$mode-rig"
    mkdir -p "$project/.opencode/commands"
    git -C "$project" init -q
    if [ "$mode" = stealth ]; then
      git -C "$project" config user.email test@example.com
      git -C "$project" config user.name Test
      printf 'seed\n' > "$project/README"
      git -C "$project" add README
      git -C "$project" commit -qm seed
    fi
    printf 'user command\n' > "$project/.opencode/commands/personal.md"
    if [ "$mode" = repo ]; then
      run env HOME="$MATRIX_HOME" PATH="$MATRIX_BIN:$PATH" bash "$REPO_ROOT/install.sh" \
        --project-only --project-agent opencode --target "$project" --tracking "$mode" --strategy merge
      manifest="$project/.rig/memory/.rig-manifest.json"
    else
      run env HOME="$MATRIX_HOME" PATH="$MATRIX_BIN:$PATH" bash "$REPO_ROOT/install.sh" \
        --project-only --project-agent opencode --target "$project" --tracking "$mode" \
        --rig-dir "$rig_dir" --strategy merge
      manifest="$rig_dir/memory/.rig-manifest.json"
    fi
    [ "$status" -eq 0 ]
    [ -f "$project/.opencode/skills/rig-task/SKILL.md" ]
    [ -f "$project/.opencode/commands/rig-task.md" ]
    [ "$(cat "$project/.opencode/commands/personal.md")" = 'user command' ]
    jq -e '.entries[".opencode/skills/rig-task/SKILL.md"].owner == "rig" and
      .entries[".opencode/commands/rig-task.md"].owner == "rig" and
      .entries[".opencode/commands/personal.md"] == null' "$manifest" >/dev/null
    if [ "$mode" = stealth ]; then
      git -C "$project" check-ignore -q .opencode/skills/rig-task/SKILL.md
      git -C "$project" check-ignore -q .opencode/commands/rig-task.md
      local linked="$MATRIX_ROOT/linked"
      git -C "$project" worktree add -qb linked "$linked"
      run bash -c 'cd "$1" && "$2" worktree bootstrap' bash "$linked" "$project/bin/rig"
      [ "$status" -eq 0 ]
      [ -f "$linked/.opencode/skills/rig-task/SKILL.md" ]
      [ -f "$linked/.opencode/commands/rig-task.md" ]
      [ ! -e "$linked/.opencode/commands/personal.md" ]
    else
      if git -C "$project" check-ignore -q .opencode/commands/rig-task.md; then return 1; fi
    fi
    if git -C "$project" check-ignore -q .opencode/commands/personal.md; then return 1; fi
  done
}

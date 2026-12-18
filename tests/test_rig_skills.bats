#!/usr/bin/env bats
#
# tests/test_rig_skills.bats — issue #734.
#
# `/rig-skills` is a read-only, provider-aware inventory of the skills The Rig
# provides. It is authored once as a canonical Claude command
# (templates/project/.claude/commands/rig-skills.md); Codex and OpenCode entry
# points are generated from that source at install time. The inventory is read
# from the install manifest(s), never inferred from filenames, so it lists only
# Rig-owned skills and never a user, plugin, or provider-native skill.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND="$REPO_ROOT/templates/project/.claude/commands/rig-skills.md"

setup() {
  TEST_ROOT="$(mktemp -d)"
  export HOME="$TEST_ROOT/home"
  mkdir -p "$HOME"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

# Extract the self-contained inventory script embedded in the canonical command.
inventory_script() {
  sed -n '/# rig-skills-inventory:start/,/# rig-skills-inventory:end/p' "$COMMAND" | sed '1d;$d'
}

# A 64-hex manifest hash placeholder; the inventory reader parses paths only.
HEX="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

write_manifest() {
  local manifest="$1"
  shift
  : > "$manifest"
  for rel in "$@"; do
    printf '%s  %s\n' "$HEX" "$rel" >> "$manifest"
  done
}

run_inventory() {
  run python3 -c "$(inventory_script)" "$1" "$2" --json
}

# ── Canonical source and three-provider parity ────────────────────────────────

@test "rig-skills renders to Claude, Codex, and OpenCode from one canonical source" {
  local gen_codex="$TEST_ROOT/codex" gen_oc_cmd="$TEST_ROOT/oc-cmd" gen_oc_skill="$TEST_ROOT/oc-skill"

  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$gen_codex" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  run python3 "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$gen_oc_cmd" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  run python3 "$REPO_ROOT/installer/generate-opencode-skills.py" \
    --output "$gen_oc_skill" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]

  for rendered in \
    "$COMMAND" \
    "$gen_codex/rig-skills/references/command.md" \
    "$gen_oc_cmd/rig-skills.md" \
    "$gen_oc_skill/rig-skills/SKILL.md"; do
    [ -f "$rendered" ]
    grep -Fq '# rig-skills-inventory:start' "$rendered"
    grep -Fq 'install manifest' "$rendered"
    grep -Fq 'source_paths' "$rendered"
    grep -Fq 'selected_targets' "$rendered"
  done

  # Codex rewrites slash invocations to dollar form; the inventory script body
  # is preserved byte-for-byte apart from that translation.
  grep -Fq '# Command: $rig-skills' "$gen_codex/rig-skills/references/command.md"
  grep -Fq '$rig-help' "$gen_codex/rig-skills/references/command.md"

  # OpenCode renders carry the project-tier capability boundary.
  grep -Fq 'OpenCode project delivery boundary (V2.4.2/V2.4.5/V2.4.6/V2.5.0)' "$gen_oc_cmd/rig-skills.md"
  grep -Fq 'OpenCode project delivery boundary (V2.4.2/V2.4.5/V2.4.6/V2.5.0)' "$gen_oc_skill/rig-skills/SKILL.md"
}

@test "rig-skills is a rig-prefixed name clear of the reserved command list" {
  [ "$(head -1 "$COMMAND")" = "# Command: /rig-skills" ]
  local reserved
  reserved="$(awk 'NF == 2 && $1 !~ /^#/ { print $2 }' "$REPO_ROOT/installer/reserved-command-names.txt" | sort -u)"
  if printf '%s\n' "$reserved" | grep -Fxq 'rig-skills'; then
    echo "rig-skills is reserved"; return 1
  fi
}

# ── Inventory behaviour ───────────────────────────────────────────────────────

@test "inventory lists Rig skills with purpose, scope, and per-provider availability" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  mkdir -p "$repo/.claude/commands" "$repo/.agents/skills/rig-task/references" "$rig/memory"
  printf '# Command: /rig-task\n\nStart a new unit of work.\n' > "$repo/.claude/commands/rig-task.md"
  printf '# Command: /rig-task\n\nStart a new unit of work.\n' > "$repo/.agents/skills/rig-task/references/command.md"
  write_manifest "$rig/memory/.rig-manifest" \
    ".claude/commands/rig-task.md" \
    ".agents/skills/rig-task/SKILL.md" \
    ".agents/skills/rig-task/references/command.md"

  run_inventory "$repo" "$rig"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["ok"] is True
names = {s["name"]: s for s in data["skills"]}
assert "rig-task" in names, names
task = names["rig-task"]
assert task["scope"] == "project"
assert task["purpose"] == "Start a new unit of work."
assert task["providers"] == {"claude": True, "codex": True, "opencode": False}
PY
}

@test "inventory keeps same-name global and project skills separate and shows their paths" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig" global="$HOME/.agents"
  mkdir -p "$repo/.claude/commands" "$repo/.agents/skills/rig-task" \
    "$rig/memory" "$global/skills/rig-task"
  printf '# Command: /task\n\nLegacy project command.\n' > "$repo/.claude/commands/task.md"
  printf '# Command: /rig-task\n\nProject task command.\n' > "$repo/.claude/commands/rig-task.md"
  printf '# Codex skill\n' > "$repo/.agents/skills/rig-task/SKILL.md"
  printf '# Global Codex skill\n' > "$global/skills/rig-task/SKILL.md"
  write_manifest "$rig/memory/.rig-manifest" \
    ".claude/commands/task.md" \
    ".claude/commands/rig-task.md" \
    ".agents/skills/rig-task/SKILL.md"
  write_manifest "$global/.rig-global-manifest" ".agents/skills/rig-task/SKILL.md"
  mkdir -p "$HOME/.rig"
  printf '%s\n' '{"schema":"https://the-rig.dev/schemas/install-targets/v1","schema_version":1,"layer":"global","agents":[],"updated_by":{"installer_version":"1.36.0"}}' \
    > "$HOME/.rig/install-targets.json"
  printf '%s\n' '{"schema":"https://the-rig.dev/schemas/install-targets/v1","schema_version":1,"layer":"project","agents":["codex"],"updated_by":{"installer_version":"1.36.0"}}' \
    > "$rig/install-targets.json"

  run_inventory "$repo" "$rig"
  [ "$status" -eq 0 ]
  python3 - "$output" "$repo" "$global" <<'PY'
import json, pathlib, sys
data = json.loads(sys.argv[1])
repo, global_root = map(pathlib.Path, sys.argv[2:])
rows = data["skills"]
task_rows = [row for row in rows if row["name"] == "rig-task"]
assert len(task_rows) == 2, task_rows
by_scope = {row["scope"]: row for row in task_rows}
assert set(by_scope) == {"project", "global"}, by_scope
assert by_scope["project"]["providers"] == {"claude": True, "codex": True, "opencode": False}
assert by_scope["global"]["providers"] == {"claude": False, "codex": True, "opencode": False}
assert by_scope["project"]["selected_providers"] == {"claude": False, "codex": True, "opencode": False}
assert by_scope["global"]["selected_providers"] == {"claude": False, "codex": False, "opencode": False}
assert str(repo / ".claude/commands/rig-task.md") in by_scope["project"]["source_paths"]["claude"]
assert str(repo / ".agents/skills/rig-task/SKILL.md") in by_scope["project"]["source_paths"]["codex"]
assert str(global_root / "skills/rig-task/SKILL.md") in by_scope["global"]["source_paths"]["codex"]
legacy_rows = [row for row in rows if row["name"] == "task"]
assert len(legacy_rows) == 1 and legacy_rows[0]["scope"] == "project", legacy_rows
assert data["selected_targets"]["global"] == {"status": "recorded", "agents": []}
assert data["selected_targets"]["project"] == {"status": "recorded", "agents": ["codex"]}
assert "Manifest providers show recorded files" in data["scope_note"]
PY

  run python3 -c "$(inventory_script)" "$repo" "$rig"
  [ "$status" -eq 0 ]
  [[ "$output" == *"| rig-task |"* ]] || return 1
  [[ "$output" == *"Scope | Claude manifest | Codex manifest | OpenCode manifest | Selected here | Source paths"* ]] || return 1
  [[ "$output" == *"$global/skills/rig-task/SKILL.md"* ]] || return 1
  [[ "$output" == *"Host-native visibility preferences are not inspected"* ]] || return 1
  [[ "$output" == *"global=none; project=codex"* ]] || return 1
}

@test "inventory reports opt-in components and their install status truthfully" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  mkdir -p "$repo/.claude/commands" "$rig/memory"
  printf '# Command: /rig-task\n\nStart a new unit of work.\n' > "$repo/.claude/commands/rig-task.md"

  # Without the opt-in flag, the feature-docs command is absent and reported.
  write_manifest "$rig/memory/.rig-manifest" ".claude/commands/rig-task.md"
  run_inventory "$repo" "$rig"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
names = {s["name"] for s in data["skills"]}
assert "rig-doc-write" not in names
assert "feature-docs" in data["opt_in_not_installed"]
assert "contribute" in data["opt_in_not_installed"]
PY

  # With the flag, the command appears and is labelled opt-in.
  printf '# Command: /rig-doc-write\n\nWrite a feature doc.\n' > "$repo/.claude/commands/rig-doc-write.md"
  write_manifest "$rig/memory/.rig-manifest" \
    ".claude/commands/rig-task.md" ".claude/commands/rig-doc-write.md"
  run_inventory "$repo" "$rig"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
by_name = {s["name"]: s for s in data["skills"]}
assert by_name["rig-doc-write"]["opt_in"] == "feature-docs"
assert "feature-docs" not in data["opt_in_not_installed"]
PY
}

@test "inventory never lists a user or plugin skill absent from the manifest" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  mkdir -p "$repo/.claude/commands" "$rig/memory"
  printf '# Command: /rig-task\n\nStart a new unit of work.\n' > "$repo/.claude/commands/rig-task.md"
  printf '# Command: /my-custom\n\nA user command.\n' > "$repo/.claude/commands/my-custom.md"

  write_manifest "$rig/memory/.rig-manifest" ".claude/commands/rig-task.md"
  run_inventory "$repo" "$rig"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
names = {s["name"] for s in data["skills"]}
assert "rig-task" in names
assert "my-custom" not in names
PY
}

@test "inventory marks an unselected provider as not installed" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  mkdir -p "$repo/.claude/commands" "$rig/memory"
  printf '# Command: /rig-task\n\nStart a new unit of work.\n' > "$repo/.claude/commands/rig-task.md"

  write_manifest "$rig/memory/.rig-manifest" ".claude/commands/rig-task.md"
  run_inventory "$repo" "$rig"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
task = {s["name"]: s for s in data["skills"]}["rig-task"]
assert task["providers"] == {"claude": True, "codex": False, "opencode": False}
PY
}

@test "inventory reports a missing or unreadable manifest instead of guessing" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  mkdir -p "$repo/.claude/commands" "$rig/memory"
  printf '# Command: /rig-task\n\nStart a new unit of work.\n' > "$repo/.claude/commands/rig-task.md"

  # No manifest at all: the JSON form reports the reason, and the human form
  # says it is unavailable rather than printing an empty inventory.
  run_inventory "$repo" "$rig"
  [ "$status" -eq 2 ]
  python3 - "$output" <<'JSONCHECK'
import json, sys
data = json.loads(sys.argv[1])
assert data["ok"] is False, data
assert "missing or unreadable" in data["error"], data
JSONCHECK
  run python3 -c "$(inventory_script)" "$repo" "$rig"
  [ "$status" -eq 2 ]
  case "$output" in *unavailable*) ;; *) return 1 ;; esac

  # A manifest that is not a regular file is refused the same way.
  rm -rf "$rig/memory/.rig-manifest"
  mkfifo "$rig/memory/.rig-manifest"
  run_inventory "$repo" "$rig"
  [ "$status" -eq 2 ]
  rm -f "$rig/memory/.rig-manifest"

  # A malformed manifest line is refused the same way.
  printf 'not-a-valid-manifest-line\n' > "$rig/memory/.rig-manifest"
  run_inventory "$repo" "$rig"
  [ "$status" -eq 2 ]
}

@test "inventory warns about malformed global manifests and target preferences" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  mkdir -p "$repo/.claude/commands" "$rig/memory" "$HOME/.agents" "$HOME/.rig"
  printf '# Command: /rig-task\n\nStart a new unit of work.\n' > "$repo/.claude/commands/rig-task.md"
  write_manifest "$rig/memory/.rig-manifest" ".claude/commands/rig-task.md"
  printf 'malformed manifest\n' > "$HOME/.agents/.rig-global-manifest"
  printf '{invalid json\n' > "$HOME/.rig/install-targets.json"

  run_inventory "$repo" "$rig"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["selected_targets"]["global"] == {"status": "invalid", "agents": None}
assert data["selected_targets"]["project"] == {"status": "not_recorded", "agents": None}
assert any("Codex global manifest is unreadable or malformed" in warning for warning in data["warnings"])
PY

  run python3 -c "$(inventory_script)" "$repo" "$rig"
  [ "$status" -eq 0 ]
  [[ "$output" == *"global=unknown (invalid); project=unknown (not recorded)"* ]] || return 1
  [[ "$output" == *"Warning: Codex global manifest is unreadable or malformed"* ]] || return 1

  # JSON booleans compare equal to integer 1 in Python; require a real schema version.
  printf '%s\n' '{"schema":"https://the-rig.dev/schemas/install-targets/v1","schema_version":true,"layer":"global","agents":["codex"]}' \
    > "$HOME/.rig/install-targets.json"
  run_inventory "$repo" "$rig"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["selected_targets"]["global"] == {"status": "invalid", "agents": None}
PY

  # A target record attached to another project must not be reported as current.
  printf '%s\n' "{\"schema\":\"https://the-rig.dev/schemas/install-targets/v1\",\"schema_version\":1,\"layer\":\"project\",\"agents\":[\"codex\"],\"project_root\":\"$TEST_ROOT/other-project\"}" \
    > "$rig/install-targets.json"
  run_inventory "$repo" "$rig"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["selected_targets"]["project"] == {"status": "different_project", "agents": None}
PY
}

# ── Fresh install and upgrade migration ───────────────────────────────────────

@test "fresh install and upgrade both deliver rig-skills to every selected provider" {
  local project="$TEST_ROOT/project"
  local bin="$TEST_ROOT/bin"
  mkdir -p "$project" "$bin"
  git -C "$project" init -q
  git -C "$project" config user.email test@example.com
  git -C "$project" config user.name Test
  # Hosted CI has no OpenCode binary, and the installer requires the pinned
  # version for an OpenCode project target. Stub the exact reported version.
  cat > "$bin/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$bin/opencode"

  # Fresh install with all three providers.
  run env PATH="$bin:$PATH" bash "$REPO_ROOT/install.sh" --project-only --target "$project" \
    --project-name Test --tracking repo --strategy merge --project-agent all </dev/null
  [ "$status" -eq 0 ]
  [ -f "$project/.claude/commands/rig-skills.md" ]
  [ -f "$project/.agents/skills/rig-skills/SKILL.md" ]
  [ -f "$project/.opencode/commands/rig-skills.md" ]
  [ -f "$project/.opencode/skills/rig-skills/SKILL.md" ]

  # Upgrade migration from the prior release.
  local old="$TEST_ROOT/installer-v1.31.1" legacy="$TEST_ROOT/legacy"
  mkdir -p "$old"
  git -C "$REPO_ROOT" archive v1.31.1 | tar -xf - -C "$old"
  mkdir -p "$legacy"
  git -C "$legacy" init -q
  git -C "$legacy" config user.email test@example.com
  git -C "$legacy" config user.name Test
  run env PATH="$bin:$PATH" bash "$old/install.sh" --project-only --target "$legacy" \
    --project-name Legacy --tracking repo --strategy merge --project-agent all </dev/null
  [ "$status" -eq 0 ]
  [ ! -e "$legacy/.claude/commands/rig-skills.md" ]

  run env PATH="$bin:$PATH" bash "$REPO_ROOT/install.sh" --project-only --target "$legacy" \
    --project-name Legacy --tracking repo --strategy upgrade --project-agent all </dev/null
  [ "$status" -eq 0 ]
  [ -f "$legacy/.claude/commands/rig-skills.md" ]
  [ -f "$legacy/.agents/skills/rig-skills/SKILL.md" ]
  [ -f "$legacy/.opencode/commands/rig-skills.md" ]
  [ -f "$legacy/.opencode/skills/rig-skills/SKILL.md" ]
}

@test "inventory reads a generated global skill's purpose instead of reporting it unavailable" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  mkdir -p "$repo/.claude/commands" "$rig/memory" "$HOME/.claude/skills/rig-refactor"
  printf '# Command: /rig-task\n\nStart a new unit of work.\n' > "$repo/.claude/commands/rig-task.md"
  write_manifest "$rig/memory/.rig-manifest" ".claude/commands/rig-task.md"
  # The shape the installer generates: frontmatter, a heading, then a blockquote.
  printf -- '---\nname: rig-refactor\ndescription: Refactor a module without changing behaviour.\n---\n\n# Skill: rig-refactor\n\n> Triggered by "refactor this to..."\n\nBody text.\n' \
    > "$HOME/.claude/skills/rig-refactor/SKILL.md"
  write_manifest "$HOME/.claude/.rig-global-manifest" "skills/rig-refactor/SKILL.md"

  run_inventory "$repo" "$rig"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
rows = {row["name"]: row for row in data["skills"]}
assert "rig-refactor" in rows, data
assert rows["rig-refactor"]["purpose"] == "Refactor a module without changing behaviour.", rows["rig-refactor"]
assert rows["rig-refactor"]["scope"] == "global", rows["rig-refactor"]
PY
}

@test "inventory refuses a manifest that records no entries" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  mkdir -p "$repo/.claude/commands" "$rig/memory"
  printf '# Command: /rig-task\n\nStart a new unit of work.\n' > "$repo/.claude/commands/rig-task.md"
  printf '# Rig manifest\n' > "$rig/memory/.rig-manifest"

  run_inventory "$repo" "$rig"
  [ "$status" -eq 2 ]
  case "$output" in *"records no Rig-owned entries"*) ;; *) return 1 ;; esac
}

@test "inventory reads relocated global manifests under the resolved roots" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local claude="$TEST_ROOT/claude-config" codex="$TEST_ROOT/codex-home"
  mkdir -p "$repo/.claude/commands" "$rig/memory" \
    "$claude/skills/rig-review-diff" "$codex/skills/rig-debug"
  printf '# Command: /rig-task\n\nStart a new unit of work.\n' > "$repo/.claude/commands/rig-task.md"
  write_manifest "$rig/memory/.rig-manifest" ".claude/commands/rig-task.md"
  printf -- '---\nname: rig-review-diff\ndescription: Review a change.\n---\n\nBody.\n' \
    > "$claude/skills/rig-review-diff/SKILL.md"
  printf -- '---\nname: rig-debug\ndescription: Debug a failure.\n---\n\nBody.\n' \
    > "$codex/skills/rig-debug/SKILL.md"
  write_manifest "$claude/.rig-global-manifest" "skills/rig-review-diff/SKILL.md"
  # A relocated Codex root records root-relative "skills/..." rows.
  write_manifest "$codex/.rig-global-manifest" "skills/rig-debug/SKILL.md"

  run env CLAUDE_CONFIG_DIR="$claude" CODEX_HOME="$codex" \
    python3 -c "$(inventory_script)" "$repo" "$rig" --json
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
rows = {row["name"]: row for row in json.loads(sys.argv[1])["skills"]}
assert rows["rig-review-diff"]["scope"] == "global", rows["rig-review-diff"]
assert rows["rig-review-diff"]["providers"] == {"claude": True, "codex": False, "opencode": False}
assert rows["rig-review-diff"]["purpose"] == "Review a change.", rows["rig-review-diff"]
assert rows["rig-debug"]["scope"] == "global", rows["rig-debug"]
assert rows["rig-debug"]["providers"] == {"claude": False, "codex": True, "opencode": False}
assert rows["rig-debug"]["purpose"] == "Debug a failure.", rows["rig-debug"]
PY
}

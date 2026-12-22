#!/usr/bin/env bats
# Provider configuration roots (#706): CLAUDE_CONFIG_DIR and CODEX_HOME.
#
# These tests use a throwaway HOME plus override directories so no test can
# read or write the real user configuration.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  CLAUDE_DIR="$TEST_ROOT/claude-config"
  CODEX_HOME_DIR="$TEST_ROOT/codex-home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  unset CLAUDE_CONFIG_DIR CODEX_HOME
}

teardown() { rm -rf "$TEST_ROOT"; }

run_global() {
  local agents="$1" strategy="${2:-merge}" arg
  shift 2 || true
  local -a env_vars=() installer_flags=()
  for arg in "$@"; do
    case "$arg" in
      *=*) env_vars+=("$arg") ;;
      *) installer_flags+=("$arg") ;;
    esac
  done
  run env HOME="$TEST_HOME" ${env_vars[@]+"${env_vars[@]}"} bash "$INSTALLER" --global-only \
    --global-agent "$agents" --strategy "$strategy" ${installer_flags[@]+"${installer_flags[@]}"}
}

run_project() {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only \
    --project-agent claude --target "$TEST_PROJECT" --tracking repo \
    --strategy merge --base-branch main
}

doctor_json() {
  ( cd "$TEST_PROJECT" && env HOME="$TEST_HOME" \
      CLAUDE_CONFIG_DIR="${CLAUDE_CONFIG_DIR:-}" \
      bash bin/rig doctor --json ) || true
}

@test "global Claude install writes the resolved root and manifest" {
  run_global claude merge CLAUDE_CONFIG_DIR="$CLAUDE_DIR"
  [ "$status" -eq 0 ]

  [ -f "$CLAUDE_DIR/CLAUDE.md" ]
  [ -f "$CLAUDE_DIR/rig-rules/workflow.md" ]
  [ -f "$CLAUDE_DIR/commands/rig-self-upgrade.md" ]
  [ -f "$CLAUDE_DIR/.rig-global-manifest" ]
  grep -Eq '^[0-9a-f]{64}  CLAUDE\.md$' "$CLAUDE_DIR/.rig-global-manifest"
  grep -Eq '^[0-9a-f]{64}  rig-rules/workflow\.md$' "$CLAUDE_DIR/.rig-global-manifest"
  # The legacy root must not be created while the override is set.
  [ ! -e "$TEST_HOME/.claude" ]
}

@test "global Claude notification hooks use the resolved absolute path" {
  run_global claude merge CLAUDE_CONFIG_DIR="$CLAUDE_DIR" --notifications
  [ "$status" -eq 0 ]

  [ -x "$CLAUDE_DIR/bin/rig-notify" ]
  grep -Fq "$CLAUDE_DIR/bin/rig-notify" "$CLAUDE_DIR/settings.json"
  if grep -Fq '~/.claude/bin/rig-notify' "$CLAUDE_DIR/settings.json"; then
    return 1
  fi
  [ ! -e "$TEST_HOME/.claude" ]
}

@test "a legacy notification hook is replaced, not duplicated, after relocation" {
  mkdir -p "$CLAUDE_DIR"
  cat > "$CLAUDE_DIR/settings.json" <<'JSON'
{
  "hooks": {
    "Notification": [
      {"hooks": [{"type": "command", "command": "bash ~/.claude/bin/rig-notify notification"}]}
    ]
  }
}
JSON

  run_global claude merge CLAUDE_CONFIG_DIR="$CLAUDE_DIR" --notifications
  [ "$status" -eq 0 ]

  python3 - "$CLAUDE_DIR/settings.json" "$CLAUDE_DIR" <<'PY'
import json, sys
path, root = sys.argv[1:]
hooks = json.load(open(path))["hooks"]["Notification"]
commands = [hook["command"] for entry in hooks for hook in entry["hooks"]]
assert len(commands) == 1, commands
assert commands[0] == "bash " + root + "/bin/rig-notify notification", commands
PY
}

@test "a global root at HOME exactly keeps backups under HOME" {
  mkdir -p "$TEST_HOME/bin"
  printf 'hand-written notify marker\n' > "$TEST_HOME/bin/rig-notify"

  run_global claude merge CLAUDE_CONFIG_DIR="$TEST_HOME" --notifications
  [ "$status" -eq 0 ]

  if grep -q 'hand-written notify marker' "$TEST_HOME/bin/rig-notify"; then
    return 1
  fi
  grep -rl 'hand-written notify marker' "$TEST_HOME/.rig-backup" >/dev/null
  # The guard base must not fall back to dirname($HOME) for the exact match.
  [ ! -e "$TEST_ROOT/.rig-backup" ]
}

@test "relocated Claude upgrade reads the legacy manifest as its baseline" {
  run_global claude merge
  [ "$status" -eq 0 ]
  [ -f "$TEST_HOME/.claude/.rig-global-manifest" ]

  # Seed the relocated root with a customized copy of an installed Rig-owned
  # skill, then upgrade. Only the legacy manifest can prove this is a
  # customization; without the fallback it would be overwritten as untracked.
  mkdir -p "$CLAUDE_DIR/skills/rig-review-basics"
  cp "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md" \
    "$CLAUDE_DIR/skills/rig-review-basics/SKILL.md"
  printf '\nuser customization\n' >> "$CLAUDE_DIR/skills/rig-review-basics/SKILL.md"

  run_global claude upgrade CLAUDE_CONFIG_DIR="$CLAUDE_DIR"
  [ "$status" -eq 0 ]

  grep -Fq 'user customization' "$CLAUDE_DIR/skills/rig-review-basics/SKILL.md"
  grep -Fq '# Skill: rig-review-basics' "$CLAUDE_DIR/skills/rig-review-basics/SKILL.md"
  [ -f "$CLAUDE_DIR/.rig-global-manifest" ]
  grep -Eq '^[0-9a-f]{64}  skills/rig-review-basics/SKILL\.md$' \
    "$CLAUDE_DIR/.rig-global-manifest"
  case "$output" in
    *'Converged: skills/rig-review-basics/SKILL.md'*) ;;
    *) return 1 ;;
  esac
  # The legacy install and its history stay in place.
  [ -f "$TEST_HOME/.claude/.rig-global-manifest" ]
  [ -f "$TEST_HOME/.claude/CLAUDE.md" ]
}

@test "default provider paths are unchanged when overrides are unset" {
  run_global both merge
  [ "$status" -eq 0 ]

  [ -f "$TEST_HOME/.claude/CLAUDE.md" ]
  [ -f "$TEST_HOME/.claude/.rig-global-manifest" ]
  [ -f "$TEST_HOME/.agents/.rig-global-manifest" ]
  [ -f "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md" ]
  grep -Eq '^[0-9a-f]{64}  \.agents/skills/rig-review-basics/SKILL\.md$' \
    "$TEST_HOME/.agents/.rig-global-manifest"
  [ ! -e "$CLAUDE_DIR" ]
  [ ! -e "$CODEX_HOME_DIR" ]
}

@test "CODEX_HOME relocates global Codex skills, manifest, and helper" {
  mkdir -p "$CODEX_HOME_DIR"
  printf 'sentinel = true\n' > "$CODEX_HOME_DIR/config.toml"

  run_global codex merge CODEX_HOME="$CODEX_HOME_DIR" --notifications
  [ "$status" -eq 0 ]

  [ -f "$CODEX_HOME_DIR/skills/rig-review-basics/SKILL.md" ]
  [ -f "$CODEX_HOME_DIR/.rig-global-manifest" ]
  [ -x "$CODEX_HOME_DIR/bin/rig-notify" ]
  grep -Eq '^[0-9a-f]{64}  skills/rig-review-basics/SKILL\.md$' \
    "$CODEX_HOME_DIR/.rig-global-manifest"
  # Codex's own config in the same root is never rewritten by the installer.
  [ "$(cat "$CODEX_HOME_DIR/config.toml")" = 'sentinel = true' ]
  # Neither legacy provider root is created.
  [ ! -e "$TEST_HOME/.agents" ]
  [ ! -e "$TEST_HOME/.claude" ]
}

@test "CODEX_HOME global upgrade stays in the resolved root" {
  run_global codex merge CODEX_HOME="$CODEX_HOME_DIR"
  [ "$status" -eq 0 ]

  run_global codex upgrade CODEX_HOME="$CODEX_HOME_DIR"
  [ "$status" -eq 0 ]

  [ -f "$CODEX_HOME_DIR/skills/rig-review-basics/SKILL.md" ]
  [ -f "$CODEX_HOME_DIR/.rig-global-manifest" ]
  [ ! -e "$TEST_HOME/.agents" ]
  [ ! -e "$TEST_HOME/.claude" ]
}

@test "relocated Codex upgrade reads the legacy manifest across the path change" {
  run_global codex merge
  [ "$status" -eq 0 ]
  [ -f "$TEST_HOME/.agents/.rig-global-manifest" ]

  mkdir -p "$CODEX_HOME_DIR/skills/rig-review-basics"
  cp "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md" \
    "$CODEX_HOME_DIR/skills/rig-review-basics/SKILL.md"
  printf '\nuser customization\n' >> "$CODEX_HOME_DIR/skills/rig-review-basics/SKILL.md"

  run_global codex upgrade CODEX_HOME="$CODEX_HOME_DIR"
  [ "$status" -eq 0 ]

  grep -Fq 'user customization' "$CODEX_HOME_DIR/skills/rig-review-basics/SKILL.md"
  grep -Fq '# Skill: rig-review-basics' "$CODEX_HOME_DIR/skills/rig-review-basics/SKILL.md"
  grep -Eq '^[0-9a-f]{64}  skills/rig-review-basics/SKILL\.md$' \
    "$CODEX_HOME_DIR/.rig-global-manifest"
  case "$output" in
    *'Converged: skills/rig-review-basics/SKILL.md'*) ;;
    *) return 1 ;;
  esac
  # The legacy Codex install stays where it was.
  [ -f "$TEST_HOME/.agents/.rig-global-manifest" ]
  [ -f "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md" ]
}

@test "a failed backup refuses the overwrite and never reports success" {
  # The provider root is outside HOME, so #706 backs it up under its parent.
  # Make that parent unwritable: the backup cannot be written and the
  # pre-existing helper must survive untouched (#855).
  local protected="$TEST_ROOT/protected"
  mkdir -p "$protected/claude/bin"
  printf 'user-owned helper sentinel\n' > "$protected/claude/bin/rig-notify"
  chmod 555 "$protected"

  run_global claude merge CLAUDE_CONFIG_DIR="$protected/claude" --notifications
  chmod 755 "$protected"

  [ "$status" -ne 0 ]
  grep -q 'user-owned helper sentinel' "$protected/claude/bin/rig-notify"
  [[ "$output" == *"could not create its backup"* ]] || return 1
  [[ "$output" == *"bin/rig-notify"* ]] || return 1
  # A fatal refusal must not be preceded by a success claim (#855 review).
  [[ "$output" != *"The Rig is installed"* ]] || return 1
  [[ "$output" != *"upgrade is complete"* ]] || return 1
  [ ! -e "$protected/.rig-backup" ]
}

@test "a refused backup is classified as backup-failed, not a path conflict" {
  # A path-type conflict and an unwritable backup location need different
  # remedies: the first says the destination is wrong, the second says the
  # destination is fine and untouched. Reporting the latter as the former
  # sends the user to delete a file that was correctly preserved (#855 review).
  local protected="$TEST_ROOT/protected"
  mkdir -p "$protected/claude/bin"
  printf 'user-owned helper sentinel\n' > "$protected/claude/bin/rig-notify"
  chmod 555 "$protected"

  local status=0
  env HOME="$TEST_HOME" CLAUDE_CONFIG_DIR="$protected/claude" \
    bash "$INSTALLER" --global-only --global-agent claude \
    --strategy agent-upgrade --notifications \
    > "$TEST_ROOT/agent.json" 2> "$TEST_ROOT/agent.err" || status=$?
  chmod 755 "$protected"

  [ "$status" -eq 3 ]
  grep -q 'user-owned helper sentinel' "$protected/claude/bin/rig-notify"
  python3 - "$TEST_ROOT/agent.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["status"] == "refused", doc["status"]
failed = [a for a in doc["artifacts"] if a["classification"] == "backup-failed"]
assert failed, doc["artifacts"]
paths = [a["path"] for a in failed]
assert any(c["path"] in paths for c in doc["conflicts"]), doc["conflicts"]
for conflict in doc["conflicts"]:
    if conflict["path"] in paths:
        assert "Remove or repair the conflicting path" not in conflict["repair_guidance"], conflict
        assert "backup location" in conflict["repair_guidance"], conflict
PY
}

@test "a writable destination still upgrades normally after the backup guard" {
  run_global claude merge
  [ "$status" -eq 0 ]
  mkdir -p "$TEST_HOME/.claude/bin"
  printf 'user-owned helper sentinel\n' > "$TEST_HOME/.claude/bin/rig-notify"

  run_global claude upgrade --notifications
  [ "$status" -eq 0 ]

  if grep -q 'user-owned helper sentinel' "$TEST_HOME/.claude/bin/rig-notify"; then
    return 1
  fi
  grep -rl 'user-owned helper sentinel' "$TEST_HOME/.rig-backup" >/dev/null
}

@test "doctor passes relocated roots and fails a split manifest location" {
  run_global claude merge CLAUDE_CONFIG_DIR="$CLAUDE_DIR"
  [ "$status" -eq 0 ]
  run_project
  [ "$status" -eq 0 ]

  CLAUDE_CONFIG_DIR="$CLAUDE_DIR" doctor_json > "$TEST_ROOT/pass.json"
  python3 - "$TEST_ROOT/pass.json" <<'PY'
import json, sys
checks = {item["name"]: item for item in json.load(open(sys.argv[1]))["checks"]}
assert checks["provider_config_roots"]["state"] == "pass", checks["provider_config_roots"]
PY

  # Move the manifest back to the legacy root: doctor must report that the
  # manifest and the resolved provider root disagree instead of looking healthy.
  mkdir -p "$TEST_HOME/.claude"
  mv "$CLAUDE_DIR/.rig-global-manifest" "$TEST_HOME/.claude/.rig-global-manifest"
  mv "$CLAUDE_DIR/.rig-global-manifest.json" "$TEST_HOME/.claude/.rig-global-manifest.json" 2>/dev/null || true

  CLAUDE_CONFIG_DIR="$CLAUDE_DIR" doctor_json > "$TEST_ROOT/fail.json"
  python3 - "$TEST_ROOT/fail.json" <<'PY'
import json, sys
checks = {item["name"]: item for item in json.load(open(sys.argv[1]))["checks"]}
item = checks["provider_config_roots"]
assert item["state"] == "fail", item
assert ".rig-global-manifest" in item["detail"] and "CLAUDE_CONFIG_DIR" in item["detail"], item
PY
}

# ── Shipped content names the resolved root (#852) ────────────────────────────

@test "relocated install's brain resolves its rules directory and doctor passes" {
  run_global claude merge CLAUDE_CONFIG_DIR="$CLAUDE_DIR"
  [ "$status" -eq 0 ]
  grep -Fq '$CLAUDE_CONFIG_DIR/rig-rules/' "$CLAUDE_DIR/CLAUDE.md"
  grep -Fq '$CLAUDE_CONFIG_DIR/rig-rules/workflow.md' "$CLAUDE_DIR/rig-rules/workflow.md"

  run_project
  [ "$status" -eq 0 ]
  CLAUDE_CONFIG_DIR="$CLAUDE_DIR" doctor_json > "$TEST_ROOT/relocated-brain.json"
  python3 - "$TEST_ROOT/relocated-brain.json" "$CLAUDE_DIR/rig-rules" <<'PY'
import json, sys
checks = {item["name"]: item for item in json.load(open(sys.argv[1]))["checks"]}
item = checks["global_brain_rules_path"]
assert item["state"] == "pass", item
assert sys.argv[2] in item["detail"], item
PY
}

@test "default layout's brain resolves its rules directory and doctor passes" {
  run_global claude merge
  [ "$status" -eq 0 ]
  grep -Fq '$CLAUDE_CONFIG_DIR/rig-rules/' "$TEST_HOME/.claude/CLAUDE.md"

  run_project
  [ "$status" -eq 0 ]
  CLAUDE_CONFIG_DIR= doctor_json > "$TEST_ROOT/default-brain.json"
  python3 - "$TEST_ROOT/default-brain.json" "$TEST_HOME/.claude/rig-rules" <<'PY'
import json, sys
checks = {item["name"]: item for item in json.load(open(sys.argv[1]))["checks"]}
item = checks["global_brain_rules_path"]
assert item["state"] == "pass", item
assert sys.argv[2] in item["detail"], item
PY
}

@test "doctor fails when a relocated brain still points at the legacy rules directory" {
  run_global claude merge CLAUDE_CONFIG_DIR="$CLAUDE_DIR"
  [ "$status" -eq 0 ]
  run_project
  [ "$status" -eq 0 ]

  # Rewrite the brain to the pre-#852 wording: the rules exist, but only in the
  # legacy root, which the provider never reads while the override is set.
  python3 - "$CLAUDE_DIR/CLAUDE.md" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
old = ("`$CLAUDE_CONFIG_DIR/rig-rules/` when `CLAUDE_CONFIG_DIR` is set, "
       "otherwise the `rig-rules/` directory beside this file")
assert old in text, text
path.write_text(text.replace(old, "`~/.claude/rig-rules/`"))
PY
  mkdir -p "$TEST_HOME/.claude/rig-rules"
  cp "$CLAUDE_DIR/rig-rules/workflow.md" "$TEST_HOME/.claude/rig-rules/workflow.md"

  CLAUDE_CONFIG_DIR="$CLAUDE_DIR" doctor_json > "$TEST_ROOT/stale-brain.json"
  python3 - "$TEST_ROOT/stale-brain.json" "$TEST_HOME/.claude/rig-rules" "$CLAUDE_DIR/rig-rules" <<'PY'
import json, sys
checks = {item["name"]: item for item in json.load(open(sys.argv[1]))["checks"]}
item = checks["global_brain_rules_path"]
assert item["state"] == "fail", item
assert sys.argv[2] in item["detail"], item
assert sys.argv[3] in item["detail"], item
assert "fix" in item, item
PY
}

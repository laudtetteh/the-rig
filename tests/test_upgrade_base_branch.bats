#!/usr/bin/env bats
#
# tests/test_upgrade_base_branch.bats — issue #659
#
# An upgrade must render workflow files with the base branch the project
# already configured in CLAUDE.md (`base-branch:`), not whatever origin/HEAD
# happens to point at. Before #659 the installer derived the value only from
# --base-branch, then origin/HEAD, then `main`, so a project configured for
# `develop` whose origin/HEAD pointed at `main` had post-merge.md, rig-ship.md,
# POST_MERGE_WORKFLOW.md, SHIP_WORKFLOW.md and the generated Codex skills
# rewritten to `main` by both agent-upgrade and the classic upgrade. Branch
# names were also sanitized with `tr -dc`, silently turning `release/v2`
# into `releasev2`.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEMP_DIR="$(mktemp -d)"
  export HOME="$TEMP_DIR/home"
  mkdir -p "$HOME"
  TEST_PROJECT="$TEMP_DIR/project"
  mkdir -p "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q -b develop
  git -C "$TEST_PROJECT" config user.email test@example.test
  git -C "$TEST_PROJECT" config user.name Test
  git -C "$TEST_PROJECT" commit -q --allow-empty -m initial
  # origin/HEAD deliberately disagrees with the configured base branch.
  git -C "$TEST_PROJECT" update-ref refs/remotes/origin/main HEAD
  git -C "$TEST_PROJECT" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
}

teardown() { rm -rf "$TEMP_DIR"; }

install_project() {
  local tracking="$1" base="$2" agent="${3:-both}"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent "$agent" --base-branch "$base" \
    --tracking "$tracking" --strategy merge </dev/null
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
}

upgrade_project() {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --strategy "$1" </dev/null
}

rig_dir() {
  if [[ -f "$TEST_PROJECT/.rigpath" ]]; then
    cat "$TEST_PROJECT/.rigpath"
  else
    printf '%s\n' "$TEST_PROJECT/.rig"
  fi
}

# install.sh resolves --target with `cd … && pwd -P`, so a mktemp path under
# /var/folders/… on macOS is reported as /private/var/folders/… . Resolve the
# expected path the same way before comparing it with installer output (#1062).
physical_path() { (cd "$1" && pwd -P); }

# Fails unless every base-branch-substituted workflow file and Codex mirror
# carries "$1" and none fell back to `main` for the PR/merge base.
assert_base_branch_kept() {
  local base="$1" rig f
  rig="$(rig_dir)"
  for f in "$TEST_PROJECT/.claude/commands/rig-post-merge.md" \
           "$TEST_PROJECT/.claude/commands/rig-ship.md" \
           "$rig/processes/POST_MERGE_WORKFLOW.md" \
           "$rig/processes/SHIP_WORKFLOW.md" \
           "$TEST_PROJECT/.agents/skills/rig-ship/references/command.md" \
           "$TEST_PROJECT/.agents/skills/rig-post-merge/references/command.md"; do
    [ -f "$f" ] || { echo "missing: $f"; return 1; }
    grep -Fq -- "$base" "$f" || { echo "lost base '$base': $f"; return 1; }
    if grep -Fq -- '[BASE_BRANCH]' "$f"; then echo "unsubstituted: $f"; return 1; fi
  done
  grep -Fq -- "--base $base" "$TEST_PROJECT/.claude/commands/rig-ship.md"
  grep -Fq -- "--base $base" "$rig/processes/SHIP_WORKFLOW.md"
  if grep -Fq -- '--base main' "$TEST_PROJECT/.claude/commands/rig-ship.md"; then
    echo "rig-ship.md was rewritten to --base main"; return 1
  fi
}

@test "agent-upgrade keeps the CLAUDE.md base branch when origin/HEAD points elsewhere" {
  install_project stealth develop
  assert_base_branch_kept develop
  grep -q '^base-branch: develop$' "$TEST_PROJECT/CLAUDE.md"

  upgrade_project agent-upgrade
  [ "$status" -eq 0 ]
  assert_base_branch_kept develop

  # Second upgrade: the refreshed manifest must not report the substituted
  # files as customized.
  run bash -c '"$1" --project-only --target "$2" --strategy agent-upgrade </dev/null 2>/dev/null' \
    _ "$INSTALLER" "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
doc = json.loads(sys.argv[1])
assert doc["status"] == "success", doc["status"]
assert not doc.get("conflicts"), doc.get("conflicts")
' "$output"
  [ "$status" -eq 0 ]
  assert_base_branch_kept develop
}

@test "classic upgrade keeps a quoted CLAUDE.md base branch and reports no customized files next time" {
  install_project repo develop
  # A quoted value upgraded fine before #659 (the old sanitizer dropped the
  # quotes); it must still resolve to the bare branch name.
  sed 's/^base-branch: develop$/base-branch: "develop"/' "$TEST_PROJECT/CLAUDE.md" > "$TEMP_DIR/claude.md"
  cat "$TEMP_DIR/claude.md" > "$TEST_PROJECT/CLAUDE.md"
  grep -q '^base-branch: "develop"$' "$TEST_PROJECT/CLAUDE.md"

  upgrade_project upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Base branch: develop (from CLAUDE.md base-branch:)"* ]] || return 1
  assert_base_branch_kept develop

  upgrade_project upgrade
  [ "$status" -eq 0 ]
  [[ "$output" != *"Customized file detected"* ]] || return 1
  assert_base_branch_kept develop
}

@test "--base-branch still wins over the CLAUDE.md value" {
  install_project repo develop
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --strategy upgrade --base-branch trunk </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Base branch: trunk"* ]] || return 1
  [[ "$output" != *"from CLAUDE.md"* ]] || return 1
  [[ "$output" == *"CLAUDE.md still says base-branch: develop, but workflow files were rendered with --base-branch trunk"* ]] || return 1
  local project_path
  project_path="$(physical_path "$TEST_PROJECT")"
  [[ "$output" == *"Update base-branch: in $project_path/CLAUDE.md to trunk"* ]] || return 1
  # CLAUDE.md is user-owned: warned about, never rewritten.
  grep -q '^base-branch: develop$' "$TEST_PROJECT/CLAUDE.md"
  grep -Fq -- '--base trunk' "$TEST_PROJECT/.claude/commands/rig-ship.md"
}

@test "agent plan and upgrade report a configured base branch split as JSON" {
  install_project repo develop claude
  local strategy expected_mode
  for strategy in agent-plan agent-upgrade; do
    expected_mode=plan
    [ "$strategy" = agent-plan ] || expected_mode=apply
    run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
      --strategy "$strategy" --base-branch trunk </dev/null
    [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
    run python3 -c '
import json, sys
doc = json.loads(sys.argv[1])
assert doc["mode"] == sys.argv[2], doc["mode"]
assert doc["status"] == "success", doc["status"]
assert doc["warnings"] == [{
    "code": "base_branch_config_split",
    "configured_base_branch": "develop",
    "rendered_base_branch": "trunk",
    "message": "CLAUDE.md still names a different base branch; update its base-branch value or rerun without --base-branch.",
}], doc["warnings"]
' "$output" "$expected_mode"
    [ "$status" -eq 0 ] || { printf '%s\n' "$output"; return 1; }
  done
  grep -q '^base-branch: develop$' "$TEST_PROJECT/CLAUDE.md"
  grep -Fq -- '--base trunk' "$TEST_PROJECT/.claude/commands/rig-ship.md"
}

@test "upgrade refuses a CLAUDE.md that sets base-branch more than once" {
  install_project repo develop
  cp "$TEST_PROJECT/.claude/commands/rig-ship.md" "$TEMP_DIR/ship.before"
  local lines
  for lines in $'base-branch: develop\nbase-branch: main\n' \
               $'base-branch: develop\nbase-branch:\n' \
               $'base-branch:\nbase-branch: develop\n'; do
    printf '%s' "$lines" > "$TEST_PROJECT/CLAUDE.md"
    upgrade_project upgrade
    [ "$status" -ne 0 ]
    [[ "$output" == *"sets base-branch: more than once"* ]] || return 1
    cmp -s "$TEMP_DIR/ship.before" "$TEST_PROJECT/.claude/commands/rig-ship.md"
  done
}

@test "branch names containing a slash are preserved through install and upgrade" {
  install_project repo release/v2
  grep -q '^base-branch: release/v2$' "$TEST_PROJECT/CLAUDE.md"
  assert_base_branch_kept release/v2
  if grep -rFq 'releasev2' "$TEST_PROJECT/.claude" "$TEST_PROJECT/.rig" "$TEST_PROJECT/.agents"; then
    return 1
  fi

  upgrade_project upgrade
  [ "$status" -eq 0 ]
  assert_base_branch_kept release/v2
}

@test "invalid or shell-unsafe base branch names are rejected instead of mangled" {
  local bad
  for bad in 'bad name' 'x$(id)' 'feature..x' '-leading' 'a&b'; do
    run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
      --project-name Test --base-branch "$bad" --tracking repo --strategy merge </dev/null
    [ "$status" -ne 0 ] || { echo "accepted: $bad"; return 1; }
    [[ "$output" == *"Unsupported base branch name"* ]] || { echo "no error for: $bad"; return 1; }
    [ ! -f "$TEST_PROJECT/.claude/commands/rig-ship.md" ] || { echo "installed for: $bad"; return 1; }
  done
}

@test "an unusable base branch stops a combined install before the global layer writes" {
  run bash "$INSTALLER" --target "$TEST_PROJECT" --project-name Test \
    --base-branch 'x$(id)' --tracking repo --strategy merge </dev/null
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unsupported base branch name"* ]] || return 1
  [ ! -e "$HOME/.claude" ]
  [ ! -e "$HOME/.codex" ]

  printf 'base-branch: develop\nbase-branch: main\n' > "$TEST_PROJECT/CLAUDE.md"
  run bash "$INSTALLER" --target "$TEST_PROJECT" --project-name Test \
    --tracking repo --strategy merge </dev/null
  [ "$status" -ne 0 ]
  [[ "$output" == *"sets base-branch: more than once"* ]] || return 1
  [ ! -e "$HOME/.claude" ]
}

# ── #963: a project value changed after the baseline was recorded ──────────

# Prepend a line so the customization does not sit next to the upstream change
# being tested; a clean convergence is what the seed needs to prove.
_prepend_customization() {
  local file="$1" note="$2"
  printf '%s\n' "$note" | cat - "$file" > "$file.new"
  mv "$file.new" "$file"
}

@test "v1.35.0 legacy baseline converges a retargeted base branch (#1014)" {
  local old_source="$TEMP_DIR/rig-v1.35.0"
  mkdir -p "$old_source"
  git -C "$REPO_ROOT" archive v1.35.0 | tar -x -C "$old_source"
  run bash "$old_source/install.sh" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --base-branch main \
    --tracking repo --strategy merge </dev/null
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }

  local f="$TEST_PROJECT/.claude/commands/rig-ship.md"
  _prepend_customization "$f" '<!-- legacy local note: keep -->'
  sed 's/^base-branch: main$/base-branch: develop/' \
    "$TEST_PROJECT/CLAUDE.md" > "$TEMP_DIR/claude-retargeted.md"
  cp "$TEMP_DIR/claude-retargeted.md" "$TEST_PROJECT/CLAUDE.md"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-agent claude --tracking repo --strategy upgrade </dev/null
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
  [[ "$output" == *"Converged: .claude/commands/rig-ship.md"* ]] || return 1
  [[ "$output" != *"RIG_UPGRADE_REVIEW_REQUIRED=1"* ]] || return 1
  grep -Fq 'legacy local note: keep' "$f"
  grep -Fq -- '--base develop' "$f"
}

@test "upgrade converges a customized command after the base branch changes" {
  install_project repo develop
  local f="$TEST_PROJECT/.claude/commands/rig-ship.md"
  _prepend_customization "$f" "<!-- local note: keep -->"

  # Change the configured base branch the way a user does; the upgrade reads it
  # from CLAUDE.md, so no --base-branch flag is passed. --tracking is passed so
  # the run reads the repo manifest this test installed into; omitting it makes
  # the raw installer prompt for a tracking mode and default to stealth.
  python3 - "$TEST_PROJECT/CLAUDE.md" <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
text = text.replace("base-branch: develop", "base-branch: main", 1)
open(path, "w", encoding="utf-8").write(text)
PY
  grep -q '^base-branch: main$' "$TEST_PROJECT/CLAUDE.md"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --tracking repo --strategy upgrade </dev/null
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
  [[ "$output" == *"Converged: .claude/commands/rig-ship.md"* ]] || return 1
  grep -Fq 'local note: keep' "$f"
  grep -Fq -- '--base main' "$f"
  if grep -Fq -- '[BASE_BRANCH]' "$f"; then
    echo "placeholder leaked into $f"
    return 1
  fi

  # Second upgrade: the converged baseline is stable, and the customization is
  # not re-reported as a user edit. --tracking keeps it on the repo manifest.
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --tracking repo --strategy upgrade </dev/null
  [ "$status" -eq 0 ] || return 1
  [[ "$output" != *"Customized file detected: .claude/commands/rig-ship.md"* ]] || return 1
  grep -Fq 'local note: keep' "$f"
}

@test "upgrade keeps a documented placeholder in a customized upstream-only command" {
  # #963 finding 1/#971 control: rig-self-upgrade.md documents and compares against
  # [BASE_BRANCH] but the installer substitutes only the upstream slug, so its
  # per-path mode set is "upstream", never "base". A base-branch change must
  # converge the user's edit without rewriting the documented placeholder and
  # without claiming the baseline was rendered with an earlier base.
  install_project repo develop
  local f="$TEST_PROJECT/.claude/commands/rig-self-upgrade.md"
  _prepend_customization "$f" "<!-- local upgrade note: keep -->"

  python3 - "$TEST_PROJECT/CLAUDE.md" <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
open(path, "w", encoding="utf-8").write(
    text.replace("base-branch: develop", "base-branch: main", 1))
PY

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --tracking repo --strategy upgrade </dev/null
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
  [[ "$output" == *"Converged: .claude/commands/rig-self-upgrade.md"* ]] || return 1
  [[ "$output" != *"was rendered with an earlier"* ]] || return 1
  grep -Fq 'local upgrade note: keep' "$f"
  grep -Fq -- '[BASE_BRANCH]' "$f"
}

@test "upgrade converges a customized command after the upstream slug is retargeted" {
  local source="$TEMP_DIR/rig-source"
  git clone -q --no-hardlinks "$REPO_ROOT" "$source"

  run bash "$source/install.sh" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --base-branch main \
    --tracking repo --strategy merge </dev/null
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }

  local f="$TEST_PROJECT/.claude/commands/rig-help.md"
  local g="$TEST_PROJECT/.claude/commands/rig-self-upgrade.md"
  _prepend_customization "$f" "<!-- local note: keep -->"
  _prepend_customization "$g" "<!-- local note: keep -->"
  printf 'someone/fork-rig\n' > "$source/installer/upstream-repo.txt"

  run bash "$source/install.sh" --project-only --target "$TEST_PROJECT" \
    --tracking repo --strategy upgrade </dev/null
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
  [[ "$output" == *"Converged: .claude/commands/rig-help.md"* ]] || return 1
  [[ "$output" == *"Converged: .claude/commands/rig-self-upgrade.md"* ]] || return 1
  grep -Fq 'local note: keep' "$f"
  grep -Fq 'someone/fork-rig' "$f"
  grep -Fq 'local note: keep' "$g"
  grep -Fq 'someone/fork-rig' "$g"
  if grep -Fq -- '[UPSTREAM_REPO]' "$f" "$g"; then
    echo "placeholder leaked into $f or $g"
    return 1
  fi

  run bash "$source/install.sh" --project-only --target "$TEST_PROJECT" \
    --tracking repo --strategy upgrade </dev/null
  [ "$status" -eq 0 ] || return 1
  [[ "$output" != *"Customized file detected: .claude/commands/rig-help.md"* ]] || return 1
  grep -Fq 'local note: keep' "$f"
}

@test "an unmodified command adopts a retargeted slug without a customization warning" {
  local source="$TEMP_DIR/rig-source"
  git clone -q --no-hardlinks "$REPO_ROOT" "$source"

  run bash "$source/install.sh" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --base-branch main \
    --tracking repo --strategy merge </dev/null
  [ "$status" -eq 0 ] || return 1

  printf 'someone/fork-rig\n' > "$source/installer/upstream-repo.txt"
  run bash "$source/install.sh" --project-only --target "$TEST_PROJECT" \
    --tracking repo --strategy upgrade </dev/null
  [ "$status" -eq 0 ] || return 1
  [[ "$output" != *"Customized file detected: .claude/commands/rig-help.md"* ]] || return 1
  grep -Fq 'someone/fork-rig' "$TEST_PROJECT/.claude/commands/rig-help.md"
}

@test "upgrade converges a customized generated Codex mirror after the slug is retargeted" {
  local source="$TEMP_DIR/rig-source"
  git clone -q --no-hardlinks "$REPO_ROOT" "$source"

  run bash "$source/install.sh" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent both --base-branch main \
    --tracking repo --strategy merge </dev/null
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }

  local f="$TEST_PROJECT/.agents/skills/rig-help/references/command.md"
  _prepend_customization "$f" "<!-- gen note: keep -->"
  printf 'someone/fork-rig\n' > "$source/installer/upstream-repo.txt"

  run bash "$source/install.sh" --project-only --target "$TEST_PROJECT" \
    --tracking repo --strategy upgrade </dev/null
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
  [[ "$output" == *"Converged: .agents/skills/rig-help/references/command.md"* ]] || return 1
  grep -Fq 'gen note: keep' "$f"
  grep -Fq 'someone/fork-rig' "$f"
}

@test "upgrade converges a customized generated Codex mirror after the base branch changes" {
  local source="$TEMP_DIR/rig-source"
  git clone -q --no-hardlinks "$REPO_ROOT" "$source"

  run bash "$source/install.sh" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent both --base-branch develop \
    --tracking repo --strategy merge </dev/null
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }

  local f="$TEST_PROJECT/.agents/skills/rig-ship/references/command.md"
  _prepend_customization "$f" "<!-- base note: keep -->"

  run bash "$source/install.sh" --project-only --target "$TEST_PROJECT" \
    --tracking repo --base-branch main --strategy upgrade </dev/null
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
  [[ "$output" == *"Converged: .agents/skills/rig-ship/references/command.md"* ]] || return 1
  grep -Fq 'base note: keep' "$f"
  grep -Fq -- '--base main' "$f"
  if grep -Fq -- '--base develop' "$f"; then
    echo "old base survived in $f"
    return 1
  fi
}

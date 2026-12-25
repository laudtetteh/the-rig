#!/usr/bin/env bats
#
# tests/test_command_name_collisions.bats — issues #714 and #715.
#
# Claude Code lets a project or personal command/skill replace a same-named
# built-in, and refuses custom skills named ship/ship-local/steward. The Rig
# once shipped /status, /code-review, /debug, /run and /ship (and #121 fixed the
# same mistake for /rename without a guard). These tests keep shipped names off
# the reserved list, and prove that upgrading a prior release retires the old
# files safely: unchanged Rig copies are backed up and removed, everything else
# is preserved with a warning.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
RESERVED="$REPO_ROOT/installer/reserved-command-names.txt"
PRIOR_RELEASE="v1.29.2"
PRE_498_RELEASE="v1.26.1"
# A release old enough to still ship the unprefixed command names and to have
# recorded them before the per-path render allowlist existed (#971).
PRE_RENAME_RELEASE="v1.20.0"

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  TEST_PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email test@example.com
  git -C "$TEST_PROJECT" config user.name Test
  git -C "$TEST_PROJECT" commit -q --allow-empty -m init
}

# ── Helpers ───────────────────────────────────────────────────────────────────

# Print every reserved name (all providers), one per line.
reserved_names() {
  awk 'NF == 2 && $1 !~ /^#/ { print $2 }' "$RESERVED" | sort -u
}

# Print "kind name" for every name a source tree would install: project
# commands, global skills, global commands, and the Codex skills generated
# from them. Arguments: project commands dir, global skills dir, global
# commands dir.
shipped_names() {
  local commands="$1" global_skills="$2" global_commands="$3" manual_codex="${4:-$REPO_ROOT/templates/project/.codex/skills}" stage f
  for f in "$commands"/*.md; do [ -e "$f" ] && echo "project $(basename "$f" .md)"; done
  for f in "$global_skills"/*.md; do [ -e "$f" ] && echo "global $(basename "$f" .md)"; done
  for f in "$global_commands"/*.md; do [ -e "$f" ] && echo "global $(basename "$f" .md)"; done
  stage="$(mktemp -d "$BATS_TEST_TMPDIR/codex-XXXXXX")"
  python3 "$REPO_ROOT/installer/generate-codex-skills.py" --output "$stage/project" \
    --base-branch main "$commands"/*.md >/dev/null
  python3 "$REPO_ROOT/installer/generate-codex-skills.py" --output "$stage/global" \
    --base-branch main --global-skills-source "$global_skills" >/dev/null
  for f in "$stage"/project/*/; do [ -d "$f" ] && echo "codex-project $(basename "$f")"; done
  for f in "$manual_codex"/*/; do [ -f "${f}SKILL.md" ] && echo "codex-project $(basename "$f")"; done
  for f in "$stage"/global/*/; do [ -d "$f" ] && echo "codex-global $(basename "$f")"; done
  return 0
}

# Print shipped names that are reserved built-ins.
reserved_collisions() {
  local reserved
  reserved="$(reserved_names)"
  shipped_names "$@" | while read -r kind name; do
    if printf '%s\n' "$reserved" | grep -Fxq "$name"; then
      echo "$kind $name"
    fi
  done
}

# Install with a released installer extracted from this repository's tags.
install_release() {
  local version="$1"
  shift
  local old="$BATS_TEST_TMPDIR/installer-$version"
  if [ ! -d "$old" ]; then
    mkdir -p "$old"
    git -C "$REPO_ROOT" archive "$version" | tar -xf - -C "$old"
  fi
  run bash "$old/install.sh" "$@" </dev/null
}

# Run the current installer and strip colour codes from its output.
install_current() {
  run bash "$REPO_ROOT/install.sh" "$@" </dev/null
  output="$(printf '%s' "$output" | sed 's/\x1b\[[0-9;]*m//g')"
}

# Print the manifest hash recorded for one path, or nothing.
manifest_hash() {
  local manifest="$1" rel="$2"
  grep "  ${rel}\$" "$manifest" 2>/dev/null | awk '{print $1}' | head -1 || true
}

OLD_COMMANDS="status code-review debug run ship"

# ── Reserved-name guard ───────────────────────────────────────────────────────

@test "guard: the reserved list covers both providers and the known collisions" {
  [ -f "$RESERVED" ]
  local claude codex
  claude="$(awk '$1 == "claude" { print $2 }' "$RESERVED")"
  codex="$(awk '$1 == "codex" { print $2 }' "$RESERVED")"
  for name in status code-review debug run ship ship-local steward review rename; do
    printf '%s\n' "$claude" | grep -Fxq "$name" || { echo "claude list missing $name"; return 1; }
  done
  for name in status review init diff; do
    printf '%s\n' "$codex" | grep -Fxq "$name" || { echo "codex list missing $name"; return 1; }
  done
}

@test "guard: no shipped command, skill or generated Codex skill uses a reserved name" {
  local collisions
  collisions="$(reserved_collisions "$REPO_ROOT/templates/project/.claude/commands" \
    "$REPO_ROOT/templates/global/skills" "$REPO_ROOT/templates/global/commands")"
  [ -z "$collisions" ] || { printf 'Reserved names shipped:\n%s\n' "$collisions"; return 1; }
}

@test "guard: every shipped Rig command and skill has the rig- prefix" {
  local unprefixed
  unprefixed="$(shipped_names "$REPO_ROOT/templates/project/.claude/commands" \
    "$REPO_ROOT/templates/global/skills" "$REPO_ROOT/templates/global/commands" |
    awk '$2 !~ /^rig-/ { print }')"
  [ -z "$unprefixed" ] || { printf 'Unprefixed Rig names:\n%s\n' "$unprefixed"; return 1; }
}

@test "guard: the prefix rule catches an unprefixed name in every provider surface" {
  local fake="$BATS_TEST_TMPDIR/prefix-fake" unprefixed
  mkdir -p "$fake/commands" "$fake/skills" "$fake/global-commands" "$fake/codex"
  cp "$REPO_ROOT/templates/project/.claude/commands/rig-status.md" "$fake/commands/doc-list.md"
  cp "$REPO_ROOT/templates/global/skills/rig-explain-basics.md" "$fake/skills/explain.md"
  mkdir -p "$fake/codex/sprint"
  : > "$fake/codex/sprint/SKILL.md"
  unprefixed="$(shipped_names "$fake/commands" "$fake/skills" "$fake/global-commands" "$fake/codex" | awk '$2 !~ /^rig-/ { print }')"
  [[ "$unprefixed" == *"project doc-list"* ]] || return 1
  [[ "$unprefixed" == *"global explain"* ]] || return 1
  [[ "$unprefixed" == *"codex-project sprint"* ]] || return 1
}

@test "guard: a seeded collision is detected" {
  local fake="$BATS_TEST_TMPDIR/fake"
  mkdir -p "$fake/commands" "$fake/skills" "$fake/global-commands"
  cp "$REPO_ROOT/templates/project/.claude/commands/rig-status.md" "$fake/commands/status.md"
  cp "$REPO_ROOT/templates/global/skills/rig-debug-basics.md" "$fake/skills/debug.md"
  run reserved_collisions "$fake/commands" "$fake/skills" "$fake/global-commands"
  [[ "$output" == *"project status"* ]] || return 1
  [[ "$output" == *"global debug"* ]] || return 1
  [[ "$output" == *"codex-project status"* ]] || return 1
}

@test "guard: the inventory is refreshed to the reviewed Claude and Codex releases" {
  # Header versions come from the upstream release audit; a stale header means
  # the lists below it were not re-read against the reviewed tags.
  grep -Fq 'Reviewed 2026-12-25 against Claude Code 2.1.358.' "$RESERVED"
  grep -Fq 'Reviewed 2026-12-25 against rust-v0.180.0.' "$RESERVED"
  local name
  for name in access claude-approvals eval-builder motion ship:review ship:steward whiteboard; do
    grep -Fxq "claude $name" "$RESERVED" || { echo "claude list missing $name"; return 1; }
  done
  grep -Fxq "codex dot" "$RESERVED"
  grep -Fxq "codex persistent" "$RESERVED"
  # OpenCode ships TUI built-ins but The Rig has no reviewed inventory of them.
  # The file must say so instead of implying coverage it does not have.
  grep -q '^#   opencode (V2) has no reviewed built-in command inventory' "$RESERVED"
}

@test "guard: a seeded collision with a newly reserved name is detected" {
  # /access, /motion and /whiteboard became reserved with the 2.1.337 refresh,
  # so seeding them proves the refreshed list is the one actually enforced.
  local fake="$BATS_TEST_TMPDIR/fresh" name
  mkdir -p "$fake/commands" "$fake/skills" "$fake/global-commands"
  for name in access motion whiteboard; do
    cp "$REPO_ROOT/templates/project/.claude/commands/rig-status.md" "$fake/commands/$name.md"
  done
  cp "$REPO_ROOT/templates/global/skills/rig-debug-basics.md" "$fake/skills/motion.md"
  run reserved_collisions "$fake/commands" "$fake/skills" "$fake/global-commands"
  [[ "$output" == *"project access"* ]] || return 1
  [[ "$output" == *"project motion"* ]] || return 1
  [[ "$output" == *"project whiteboard"* ]] || return 1
  [[ "$output" == *"global motion"* ]] || return 1
  [[ "$output" == *"codex-project access"* ]] || return 1
}

@test "guard: global and project names never overlap" {
  # A personal skill outranks a project one in Claude Code, and Codex lists
  # same-named skills twice, so the layers must not share a name.
  local project global overlap
  project="$(ls "$REPO_ROOT/templates/project/.claude/commands" | sed 's/\.md$//' | sort)"
  global="$( (ls "$REPO_ROOT/templates/global/skills"; ls "$REPO_ROOT/templates/global/commands") | sed 's/\.md$//' | sort)"
  # rig-self-upgrade is the one deliberate overlap: the global command is a
  # bootstrap that runs the latest installer's workflow instead of a possibly
  # stale project copy, so it is meant to take precedence.
  overlap="$(comm -12 <(printf '%s\n' "$project") <(printf '%s\n' "$global") | grep -vx 'rig-self-upgrade' || true)"
  [ -z "$overlap" ] || { printf 'Names in both layers:\n%s\n' "$overlap"; return 1; }
}

@test "guard: the retired names are no longer shipped and rig-status absorbed the dashboard" {
  local commands="$REPO_ROOT/templates/project/.claude/commands" name
  for name in $OLD_COMMANDS; do
    [ ! -e "$commands/$name.md" ] || { echo "$name.md still shipped"; return 1; }
  done
  [ ! -e "$REPO_ROOT/templates/global/skills/code-review.md" ]
  [ ! -e "$REPO_ROOT/templates/global/skills/debug.md" ]
  grep -Fq '/rig-status --health' "$commands/rig-status.md"
  grep -Fq '## Default mode — project dashboard' "$commands/rig-status.md"
  grep -Fq '## Health mode (`--health`)' "$commands/rig-status.md"
}

@test "guard: shipped guidance no longer invokes the retired command names" {
  # Mentions of Claude Code's own built-ins are allowed when they say so.
  local hits
  hits="$(cd "$REPO_ROOT" && git grep -n -E '(^|[^A-Za-z0-9_./$:-])/(status|code-review|debug|run|ship)([^A-Za-z0-9_/:-]|$)' \
    -- templates README.md PROJECT_BRIEF.md docs/how-it-works.md docs/customizing.md \
       docs/troubleshooting.md docs/agent-install.md docs/glossary.md | grep -v -E 'built-in|built in' || true)"
  [ -z "$hits" ] || { printf 'Retired invocations:\n%s\n' "$hits"; return 1; }
}

# ── Upgrade retirement ────────────────────────────────────────────────────────

@test "upgrade: unchanged renamed commands and Codex skills from the prior release are retired" {
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent both
  [ "$status" -eq 0 ]
  local name
  for name in $OLD_COMMANDS; do
    [ -f "$TEST_PROJECT/.claude/commands/$name.md" ] || { echo "fixture lacks $name.md"; return 1; }
    [ -f "$TEST_PROJECT/.agents/skills/$name/SKILL.md" ] || { echo "fixture lacks Codex $name"; return 1; }
  done
  # v1.29.2 predates the capture wrapper; this same upgrade also exercises its
  # creation and rollback without repeating the expensive installer pair.
  [ ! -e "$TEST_PROJECT/bin/rig-capture" ]

  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent both
  [ "$status" -eq 0 ]
  local manifest="$TEST_PROJECT/.rig/memory/.rig-manifest"
  for name in $OLD_COMMANDS; do
    [ ! -e "$TEST_PROJECT/.claude/commands/$name.md" ] || { echo "$name.md not retired"; return 1; }
    [ ! -e "$TEST_PROJECT/.agents/skills/$name" ] || { echo "Codex $name not retired"; return 1; }
    [ -z "$(manifest_hash "$manifest" ".claude/commands/$name.md")" ] || { echo "stale manifest $name"; return 1; }
    [[ "$output" == *"Retired renamed Rig artifact: .claude/commands/$name.md"* ]] || return 1
  done
  for name in rig-status rig-review-diff rig-debug rig-execute rig-ship; do
    [ -f "$TEST_PROJECT/.claude/commands/$name.md" ] || return 1
    [ -f "$TEST_PROJECT/.agents/skills/$name/SKILL.md" ] || return 1
  done
  [ -x "$TEST_PROJECT/bin/rig-capture" ]
  # The retirement is recorded for rollback: the backup holds the old bytes.
  local backup
  backup="$(find "$TEST_PROJECT/.rig-backup" -name ship.md -type f | head -1)"
  [ -n "$backup" ]

  local dry rollback_id
  dry="$("$TEST_PROJECT/bin/rig" upgrade rollback --last --dry-run --json 2>/dev/null)"
  rollback_id="$(printf '%s' "$dry" | python3 -c 'import json,sys; print(json.load(sys.stdin)["rollback_id"])')"
  [ -n "$rollback_id" ]
  printf '%s' "$dry" | python3 -c '
import json, sys
refused = json.load(sys.stdin)["refused"]
assert refused == [], refused
'
  run "$TEST_PROJECT/bin/rig" upgrade rollback --last --confirm "$rollback_id"
  [ "$status" -eq 0 ]
  [[ "$output" != *"path is not a Rig-managed rollback target"* ]] || return 1
  [ ! -e "$TEST_PROJECT/bin/rig-capture" ]
}

@test "upgrade: v1.40.0 prefixed commands and Codex skills retire to #1146 names and roll back" {
  local pairs="rig-upgrade:rig-self-upgrade rig-doctor:rig-self-doctor rig-version:rig-self-version rig-gaps:rig-self-feedback rig-watch:rig-watch-ci rig-recon:rig-explore rig-wrap:rig-session-end rig-do:rig-cli rig-doc-feature:rig-doc-write rig-feature-context:rig-doc-load rig-refresh-feature-doc:rig-doc-refresh rig-pre-release-review:rig-review-release rig-review-comments:rig-review-pr-comments rig-review:rig-review-diff rig-connector-preflight:rig-connector-check rig-task-inventory:rig-self-task-status rig-memory:rig-memory-check rig-run:rig-execute rig-audit:rig-audit-claims rig-sweep:rig-loose-ends rig-propose:rig-self-improve"
  install_release v1.40.0 --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent both --feature-docs --contribute
  [ "$status" -eq 0 ]
  local pair old new
  for pair in $pairs; do
    old="${pair%%:*}"
    [ -f "$TEST_PROJECT/.claude/commands/$old.md" ] || { echo "fixture lacks $old.md"; return 1; }
    [ -f "$TEST_PROJECT/.agents/skills/$old/SKILL.md" ] || { echo "fixture lacks Codex $old"; return 1; }
  done

  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent both --feature-docs --contribute
  [ "$status" -eq 0 ]
  local manifest="$TEST_PROJECT/.rig/memory/.rig-manifest"
  for pair in $pairs; do
    old="${pair%%:*}"
    new="${pair#*:}"
    [ ! -e "$TEST_PROJECT/.claude/commands/$old.md" ] || { echo "$old.md not retired"; return 1; }
    [ ! -e "$TEST_PROJECT/.agents/skills/$old" ] || { echo "Codex $old not retired"; return 1; }
    [ -z "$(manifest_hash "$manifest" ".claude/commands/$old.md")" ] || { echo "stale manifest $old"; return 1; }
    [ -f "$TEST_PROJECT/.claude/commands/$new.md" ] || { echo "$new.md not installed"; return 1; }
    [ -f "$TEST_PROJECT/.agents/skills/$new/SKILL.md" ] || { echo "Codex $new not installed"; return 1; }
    [[ "$output" == *"Retired renamed Rig artifact: .claude/commands/$old.md"* ]] || return 1
  done

  local dry rollback_id
  dry="$("$TEST_PROJECT/bin/rig" upgrade rollback --last --dry-run --json 2>/dev/null)"
  rollback_id="$(printf '%s' "$dry" | python3 -c 'import json,sys; print(json.load(sys.stdin)["rollback_id"])')"
  [ -n "$rollback_id" ]
  printf '%s' "$dry" | python3 -c '
import json, sys
refused = json.load(sys.stdin)["refused"]
assert refused == [], refused
'
  run "$TEST_PROJECT/bin/rig" upgrade rollback --last --confirm "$rollback_id"
  [ "$status" -eq 0 ]
  for pair in $pairs; do
    old="${pair%%:*}"
    new="${pair#*:}"
    [ -f "$TEST_PROJECT/.claude/commands/$old.md" ] || { echo "$old.md not restored"; return 1; }
    [ -f "$TEST_PROJECT/.agents/skills/$old/SKILL.md" ] || { echo "Codex $old not restored"; return 1; }
    [ ! -e "$TEST_PROJECT/.claude/commands/$new.md" ] || { echo "$new.md left after rollback"; return 1; }
    [ ! -e "$TEST_PROJECT/.agents/skills/$new/SKILL.md" ] || { echo "Codex $new SKILL not removed after rollback"; return 1; }
    [ ! -e "$TEST_PROJECT/.agents/skills/$new/references/command.md" ] || { echo "Codex $new reference not removed after rollback"; return 1; }
  done
}

@test "upgrade: rollback restores retired commands" {
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent claude
  [ "$status" -eq 0 ]
  local before
  before="$(cat "$TEST_PROJECT/.claude/commands/ship.md")"
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.claude/commands/ship.md" ]
  local id
  id="$("$TEST_PROJECT/bin/rig" upgrade rollback --last --dry-run --json 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["rollback_id"])')"
  [ -n "$id" ]
  run "$TEST_PROJECT/bin/rig" upgrade rollback --last --confirm "$id"
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_PROJECT/.claude/commands/ship.md")" = "$before" ]
  [ -n "$(manifest_hash "$TEST_PROJECT/.rig/memory/.rig-manifest" .claude/commands/ship.md)" ]
}

@test "upgrade: stealth installs retire renamed commands too" {
  local rig_dir="$HOME/.rig/projects/fixture"
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking stealth --rig-dir "$rig_dir" --strategy merge --project-agent claude
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.claude/commands/run.md" ]
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking stealth --rig-dir "$rig_dir" --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.claude/commands/run.md" ]
  [ -f "$TEST_PROJECT/.claude/commands/rig-execute.md" ]
  [ -z "$(manifest_hash "$rig_dir/memory/.rig-manifest" .claude/commands/run.md)" ]
}

@test "upgrade: a customized old command is carried into the new name and the old file is flagged by doctor" {
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent claude
  [ "$status" -eq 0 ]
  printf '\n<!-- team ship tweak -->\n' >> "$TEST_PROJECT/.claude/commands/ship.md"
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  # Issue #920: the customization lands on the live path, and the old file is
  # preserved (so doctor still flags the shadowing name until it is deleted).
  grep -Fq 'team ship tweak' "$TEST_PROJECT/.claude/commands/ship.md"
  grep -Fq 'team ship tweak' "$TEST_PROJECT/.claude/commands/rig-ship.md"
  [[ "$output" == *"Carried customization from .claude/commands/ship.md into .claude/commands/rig-ship.md"* ]] || return 1
  [ ! -e "$TEST_PROJECT/.claude/commands/status.md" ]
  run "$TEST_PROJECT/bin/rig" doctor --json
  printf '%s' "$output" | python3 -c '
import json, sys
check = next(c for c in json.load(sys.stdin)["checks"] if c["name"] == "retired_command_names")
assert check["state"] == "fail", check
assert ".claude/commands/ship.md (use /rig-ship)" in check["detail"], check
'
}

@test "upgrade: a user file at the new name is backed up before the old command is retired" {
  # Rig owns the rig- command namespace: classic upgrade replaces an untracked
  # file at a Rig path after backing it up. Retirement then sees an intact
  # replacement, so the user's content survives only in the backup.
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent claude
  [ "$status" -eq 0 ]
  printf '# my own rig-execute\n' > "$TEST_PROJECT/.claude/commands/rig-execute.md"
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  local backup
  backup="$(find "$TEST_PROJECT/.rig-backup" -name rig-execute.md -type f | head -1)"
  [ -n "$backup" ]
  grep -Fxq '# my own rig-execute' "$backup"
  grep -Fq '# Command: /rig-execute' "$TEST_PROJECT/.claude/commands/rig-execute.md"
  [ ! -e "$TEST_PROJECT/.claude/commands/run.md" ]
}

@test "upgrade: a replacement the upgrade could not install keeps the old command" {
  # A wrong-type path at the new name blocks the copy; the old command must
  # stay so the workflow remains available.
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent claude
  [ "$status" -eq 0 ]
  mkdir "$TEST_PROJECT/.claude/commands/rig-execute.md"
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent claude
  [ -f "$TEST_PROJECT/.claude/commands/run.md" ]
  [ -d "$TEST_PROJECT/.claude/commands/rig-execute.md" ]
  [[ "$output" == *"Preserved renamed Rig artifact because its replacement is not installed by Rig: .claude/commands/run.md"* ]] || return 1
  # The reason must not claim a type/symlink conflict: the new path is a
  # directory, but the old path's gate failed because Rig's replacement is
  # absent, not because the destination type is wrong (issue #920 review R1).
  [[ "$output" != *"unsupported type/symlink"* ]] || return 1
}

@test "upgrade: agent-plan reports retirements without changing anything" {
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent claude
  [ "$status" -eq 0 ]
  local before
  before="$(cd "$TEST_PROJECT" && find . -path ./.git -prune -o -type f -print | sort | xargs shasum)"
  run bash "$REPO_ROOT/install.sh" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy agent-plan --project-agent claude </dev/null
  [ "$(cd "$TEST_PROJECT" && find . -path ./.git -prune -o -type f -print | sort | xargs shasum)" = "$before" ]
  printf '%s\n' "$output" | grep -E '^\{' | tail -1 | python3 -c '
import json, sys
doc = json.load(sys.stdin)
assert doc["summary"]["removed_obsolete"] >= 5, doc["summary"]
'
}

@test "upgrade: an untouched ship.md from before #498 is proven by release history and retired" {
  install_release "$PRE_498_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent claude
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.claude/commands/ship.md" ]
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.claude/commands/ship.md" ]
  [ -f "$TEST_PROJECT/.claude/commands/rig-ship.md" ]
}

# Issue #971: a retired command's baseline was rendered by the installer of its
# own release, before the current per-path allowlist knew that name. The empty
# mode set for "not shipped today" must not be read as "copied verbatim": that
# made an untouched old file unprovable, so it was carried forward with false
# conflicts and the new file kept stale content.
assert_retired_command_upgrade() {
  local release="$1" base="$2" old_rel=".claude/commands/post-merge.md" new_rel=".claude/commands/rig-post-merge.md"
  git -C "$TEST_PROJECT" checkout -q -b "$base" 2>/dev/null || true
  install_release "$release" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --base-branch "$base" --tracking repo --strategy merge --project-agent claude
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
  [ -f "$TEST_PROJECT/$old_rel" ]

  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
  printf '%s\n' "$output" | grep -Fxq "Carried forward from renamed paths: 0" || return 1
  printf '%s\n' "$output" | grep -Fxq "Converged with conflicts (review required): 0" || return 1
  printf '%s\n' "$output" | grep -Fxq "RIG_UPGRADE_REVIEW_REQUIRED=0" || return 1
  [ ! -e "$TEST_PROJECT/$old_rel" ] || { echo "untouched $old_rel was not retired"; return 1; }
  [ -f "$TEST_PROJECT/$new_rel" ] || return 1
  if grep -Fq '[BASE_BRANCH]' "$TEST_PROJECT/$new_rel"; then
    echo "placeholder leaked into $new_rel"
    return 1
  fi
  # The stageability/scope block is new content the retired command must not
  # have blocked: the installed file is today's rendered template, byte for
  # byte, not stale old content with conflicts merged in.
  grep -Fq 'stageability gate' "$TEST_PROJECT/$new_rel"
  python3 - "$REPO_ROOT/templates/project/$new_rel" "$TEST_PROJECT/$new_rel" \
    "$REPO_ROOT/installer/upstream-repo.txt" "$base" <<'PY'
import sys
template, installed, upstream_file, base = sys.argv[1:]
slug = next(line.strip() for line in open(upstream_file, encoding="utf-8")
            if line.strip() and not line.lstrip().startswith("#"))
expected = (open(template, encoding="utf-8").read()
            .replace("[BASE_BRANCH]", base).replace("[UPSTREAM_REPO]", slug))
actual = open(installed, encoding="utf-8").read()
assert actual == expected, "installed command is not the rendered current template"
PY
}

@test "upgrade: an untouched post-merge.md from a pre-rename release is retired (base main)" {
  assert_retired_command_upgrade "$PRE_RENAME_RELEASE" main
}

@test "upgrade: an untouched post-merge.md from a pre-rename release is retired (base develop)" {
  assert_retired_command_upgrade "$PRE_RENAME_RELEASE" develop
}

@test "upgrade: a customized post-merge.md from a pre-rename release is still carried, not deleted" {
  install_release "$PRE_RENAME_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent claude
  [ "$status" -eq 0 ]
  printf '\n<!-- team post-merge tweak -->\n' >> "$TEST_PROJECT/.claude/commands/post-merge.md"

  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" | tail -20; return 1; }
  [[ "$output" == *"Carried customization from .claude/commands/post-merge.md into .claude/commands/rig-post-merge.md"* ]] || return 1
  printf '%s\n' "$output" | grep -Fxq "Carried forward from renamed paths: 1" || return 1
  # The old file stays for the user to delete, and the tweak lands exactly once
  # in the new command (the fallback must widen the base proof, not duplicate
  # or drop the customization).
  grep -Fq 'team post-merge tweak' "$TEST_PROJECT/.claude/commands/post-merge.md"
  [ "$(grep -c 'team post-merge tweak' "$TEST_PROJECT/.claude/commands/rig-post-merge.md")" -eq 1 ]
  [ -f "$TEST_PROJECT/.claude/commands/rig-post-merge.md" ]
}

@test "upgrade: user-owned CLAUDE.md naming retired commands gets a warning, a clean one does not" {
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent claude
  [ "$status" -eq 0 ]
  # A known, clean user-owned file first: no retired names (kept commands are
  # valid), plus shell variables that must not trip the check.
  printf '# Fixture\n\nUse /rig-ship, /rig-redteam, /rig-skills, and /rig-learn. Exit code is in $status; $run is a variable.\n' > "$TEST_PROJECT/CLAUDE.md"
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  [[ "$output" != *"mentions renamed Rig commands"* ]] || return 1
  printf 'Always run /ship before a PR.\n' >> "$TEST_PROJECT/CLAUDE.md"
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent claude
  [ "$status" -eq 0 ]
  [[ "$output" == *"CLAUDE.md mentions renamed Rig commands"* ]] || return 1
  grep -Fq 'Always run /ship before a PR.' "$TEST_PROJECT/CLAUDE.md"
}

@test "upgrade: retired-reference warning matches old prefixed names and not kept ones" {
  local pattern
  pattern="$(python3 - "$REPO_ROOT/install.sh" <<'PY'
import re
import sys

lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
found = []
for index, line in enumerate(lines[:-1]):
    if "if grep -Eq '" in line and "_retired_ref_file" in lines[index + 1]:
        match = re.search(r"grep -Eq '([^']+)'", line)
        if match:
            found.append(match.group(1))
if len(found) != 1:
    raise SystemExit(f"expected one retired-reference pattern, found {len(found)}")
print(found[0])
PY
)"
  [ -n "$pattern" ]
  local sample
  for sample in '/ship' '/rig-run' '/rig-connector-preflight' '$rig-connector-preflight' '$rig-wrap' '/rig-sweep'; do
    printf '%s\n' "$sample" | grep -Eq "$pattern" || { echo "missed $sample"; return 1; }
  done
  for sample in '/rig-redteam' '/rig-skills' '/rig-learn' '/rig-ship' '/rig-review-diff' '/rig-watch-ci' 'Exit code is in $status; $run is a variable.'; do
    if printf '%s\n' "$sample" | grep -Eq "$pattern"; then
      echo "false positive: $sample"
      return 1
    fi
  done
}

@test "upgrade: a Codex skill with one customized half is preserved whole" {
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent both
  [ "$status" -eq 0 ]
  printf '\nlocal reference note\n' >> "$TEST_PROJECT/.agents/skills/run/references/command.md"
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent both
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.agents/skills/run/SKILL.md" ]
  grep -Fq 'local reference note' "$TEST_PROJECT/.agents/skills/run/references/command.md"
  [[ "$output" == *"Preserved renamed Rig artifact with its skill: .agents/skills/run/SKILL.md"* ]] || return 1
  # The untouched skills are still retired.
  [ ! -e "$TEST_PROJECT/.agents/skills/ship" ]
}

@test "upgrade: a customized Codex SKILL.md keeps its unchanged reference" {
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent both
  [ "$status" -eq 0 ]
  printf '\nlocal skill note\n' >> "$TEST_PROJECT/.agents/skills/debug/SKILL.md"
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent both
  [ "$status" -eq 0 ]
  grep -Fq 'local skill note' "$TEST_PROJECT/.agents/skills/debug/SKILL.md"
  [ -f "$TEST_PROJECT/.agents/skills/debug/references/command.md" ]
  [[ "$output" == *"Preserved renamed Rig artifact with its skill: .agents/skills/debug/references/command.md (.agents/skills/debug/SKILL.md must stay"* ]] || return 1
}

@test "upgrade: switching from both providers to Claude leaves Codex leftovers alone and agrees with agent-plan" {
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent both
  [ "$status" -eq 0 ]
  run bash "$REPO_ROOT/install.sh" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy agent-plan --project-agent claude </dev/null
  printf '%s\n' "$output" | grep -E '^\{' | tail -1 > "$BATS_TEST_TMPDIR/plan.json"
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy agent-upgrade --project-agent claude
  printf '%s\n' "$output" | grep -E '^\{' | tail -1 > "$BATS_TEST_TMPDIR/apply.json"
  python3 - "$BATS_TEST_TMPDIR/plan.json" "$BATS_TEST_TMPDIR/apply.json" <<'PY'
import json, sys
plan, apply = (json.load(open(p)) for p in sys.argv[1:3])
retired = lambda doc: sorted(a["path"] for a in doc.get("artifacts", []) if a.get("action") == "remove" or a.get("result") == "removed")
codex = lambda paths: [p for p in paths if p.startswith(".agents/")]
assert codex(retired(plan)) == [] and codex(retired(apply)) == [], (retired(plan), retired(apply))
assert plan["summary"]["removed_obsolete"] == apply["summary"]["removed_obsolete"], (plan["summary"], apply["summary"])
assert not any(c.get("path", "").startswith(".agents/skills/") for c in apply.get("conflicts", [])), apply.get("conflicts")
PY
  [ -f "$TEST_PROJECT/.agents/skills/ship/SKILL.md" ]
  [ ! -e "$TEST_PROJECT/.claude/commands/ship.md" ]
}

@test "upgrade: unprefixed project commands and Codex skills migrate to their current names" {
  local names="task wrap sprint kickoff recon post-merge session-name doc-feature doc-list feature-context pre-release-review refresh-feature-doc connector-preflight" name new
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent both --feature-docs
  [ "$status" -eq 0 ]
  for name in $names; do
    [ -f "$TEST_PROJECT/.claude/commands/$name.md" ] || { echo "fixture lacks $name.md"; return 1; }
    [ -f "$TEST_PROJECT/.agents/skills/$name/SKILL.md" ] || { echo "fixture lacks Codex $name"; return 1; }
  done
  [ -f "$TEST_PROJECT/.codex/skills/sprint/SKILL.md" ]

  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent both
  [ "$status" -eq 0 ]
  for name in $names; do
    case "$name" in
      task) new=rig-task ;;
      wrap) new=rig-session-end ;;
      sprint) new=rig-sprint ;;
      kickoff) new=rig-kickoff ;;
      recon) new=rig-explore ;;
      post-merge) new=rig-post-merge ;;
      session-name) new=rig-session-name ;;
      doc-feature) new=rig-doc-write ;;
      doc-list) new=rig-doc-list ;;
      feature-context) new=rig-doc-load ;;
      pre-release-review) new=rig-review-release ;;
      refresh-feature-doc) new=rig-doc-refresh ;;
      connector-preflight) new=rig-connector-check ;;
    esac
    [ ! -e "$TEST_PROJECT/.claude/commands/$name.md" ] || { echo "old command remains: $name"; return 1; }
    [ ! -e "$TEST_PROJECT/.agents/skills/$name" ] || { echo "old skill remains: $name"; return 1; }
    [ -f "$TEST_PROJECT/.claude/commands/$new.md" ] || { echo "new command missing: $new"; return 1; }
    [ -f "$TEST_PROJECT/.agents/skills/$new/SKILL.md" ] || { echo "new skill missing: $new"; return 1; }
  done
  [ ! -e "$TEST_PROJECT/.codex/skills/sprint" ]
  [ -f "$TEST_PROJECT/.codex/skills/rig-sprint/SKILL.md" ]
}


@test "upgrade: Codex-only feature-doc opt-in migrates without repeating the flag" {
  local name
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent codex --feature-docs
  [ "$status" -eq 0 ]
  for name in doc-feature doc-list feature-context refresh-feature-doc; do
    [ -f "$TEST_PROJECT/.agents/skills/$name/SKILL.md" ] || { echo "fixture lacks Codex $name"; return 1; }
  done

  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent codex
  [ "$status" -eq 0 ]
  for name in doc-feature doc-list feature-context refresh-feature-doc; do
    case "$name" in
      doc-feature) new=rig-doc-write ;;
      doc-list) new=rig-doc-list ;;
      feature-context) new=rig-doc-load ;;
      refresh-feature-doc) new=rig-doc-refresh ;;
    esac
    [ ! -e "$TEST_PROJECT/.agents/skills/$name" ] || { echo "old Codex skill remains: $name"; return 1; }
    [ -f "$TEST_PROJECT/.agents/skills/$new/SKILL.md" ] || { echo "new Codex skill missing: $new"; return 1; }
  done
}

@test "upgrade: user instructions naming pre-prefix commands are reported and preserved" {
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent both
  [ "$status" -eq 0 ]
  printf '# Fixture\n\nClaude: run /task. Codex: run $task.\n' > "$TEST_PROJECT/CLAUDE.md"
  printf '\n# team task tweak\n' >> "$TEST_PROJECT/.claude/commands/task.md"
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent both
  [ "$status" -eq 0 ]
  [[ "$output" == *"CLAUDE.md mentions renamed Rig commands or skills"* ]] || return 1
  [[ "$output" == *"Carried customization from .claude/commands/task.md into .claude/commands/rig-task.md"* ]] || return 1
  grep -Fq 'run /task' "$TEST_PROJECT/CLAUDE.md"
  grep -Fq 'run $task' "$TEST_PROJECT/CLAUDE.md"
  grep -Fq 'team task tweak' "$TEST_PROJECT/.claude/commands/task.md"
  grep -Fq 'team task tweak' "$TEST_PROJECT/.claude/commands/rig-task.md"
  [ -f "$TEST_PROJECT/.claude/commands/rig-task.md" ]
}

@test "upgrade: rollback restores pre-prefix task command and generated Codex skill" {
  install_release "$PRIOR_RELEASE" --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy merge --project-agent both
  [ "$status" -eq 0 ]
  local before_command before_skill id
  before_command="$(cat "$TEST_PROJECT/.claude/commands/task.md")"
  before_skill="$(cat "$TEST_PROJECT/.agents/skills/task/SKILL.md")"
  install_current --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --strategy upgrade --project-agent both
  [ "$status" -eq 0 ]
  id="$("$TEST_PROJECT/bin/rig" upgrade rollback --last --dry-run --json 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["rollback_id"])')"
  [ -n "$id" ]
  run "$TEST_PROJECT/bin/rig" upgrade rollback --last --confirm "$id"
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_PROJECT/.claude/commands/task.md")" = "$before_command" ]
  [ "$(cat "$TEST_PROJECT/.agents/skills/task/SKILL.md")" = "$before_skill" ]
  [ ! -e "$TEST_PROJECT/.claude/commands/rig-task.md" ]
}

@test "upgrade: global code-review and debug skills are retired with a backup" {
  install_release "$PRIOR_RELEASE" --global-only --global-agent both --strategy merge
  [ "$status" -eq 0 ]
  [ -f "$HOME/.claude/skills/code-review/SKILL.md" ] || [ -f "$HOME/.claude/skills/code-review.md" ]
  [ -f "$HOME/.agents/skills/debug/SKILL.md" ]
  install_current --global-only --global-agent both --strategy upgrade
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.claude/skills/code-review" ]
  [ ! -e "$HOME/.claude/skills/code-review.md" ]
  [ ! -e "$HOME/.claude/skills/debug" ]
  [ ! -e "$HOME/.agents/skills/code-review" ]
  [ ! -e "$HOME/.agents/skills/debug" ]
  [ -f "$HOME/.claude/skills/rig-review-basics/SKILL.md" ]
  [ -f "$HOME/.agents/skills/rig-debug-basics/SKILL.md" ]
  [[ "$output" == *"global changes are not covered by rig upgrade rollback; see #721"* ]] || return 1
  [ -z "$(manifest_hash "$HOME/.claude/.rig-global-manifest" skills/code-review/SKILL.md)" ]
}

@test "upgrade: global explain refactor and write-tests skills migrate to purpose-prefixed names" {
  install_release "$PRIOR_RELEASE" --global-only --global-agent both --strategy merge
  [ "$status" -eq 0 ]
  for name in explain refactor write-tests; do
    [ -e "$HOME/.claude/skills/$name.md" ] || [ -f "$HOME/.claude/skills/$name/SKILL.md" ] || return 1
    [ -f "$HOME/.agents/skills/$name/SKILL.md" ] || return 1
  done
  install_current --global-only --global-agent both --strategy upgrade
  [ "$status" -eq 0 ]
  for name in explain refactor write-tests; do
    [ ! -e "$HOME/.claude/skills/$name.md" ] || return 1
    [ ! -e "$HOME/.claude/skills/$name" ] || return 1
    [ ! -e "$HOME/.agents/skills/$name" ] || return 1
    [ -f "$HOME/.claude/skills/rig-$name-basics/SKILL.md" ] || return 1
    [ -f "$HOME/.agents/skills/rig-$name-basics/SKILL.md" ] || return 1
  done
}

@test "upgrade: v1.40.0 global Claude command retires rig-upgrade to rig-self-upgrade" {
  install_release v1.40.0 --global-only --global-agent claude --strategy merge
  [ "$status" -eq 0 ]
  [ -f "$HOME/.claude/commands/rig-upgrade.md" ]
  install_current --global-only --global-agent claude --strategy upgrade
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.claude/commands/rig-upgrade.md" ]
  [ -f "$HOME/.claude/commands/rig-self-upgrade.md" ]
  [[ "$output" != *"replacement is not installed"* ]] || return 1
  [[ "$output" != *"RIG_UPGRADE_REVIEW_REQUIRED=1"* ]] || return 1
}

@test "upgrade: a customized global skill carries into its renamed successor" {
  install_release "$PRIOR_RELEASE" --global-only --global-agent claude --strategy merge
  [ "$status" -eq 0 ]
  local old="$HOME/.claude/skills/debug/SKILL.md"
  [ -f "$old" ] || old="$HOME/.claude/skills/debug.md"
  printf '\nmy note\n' >> "$old"
  install_current --global-only --global-agent claude --strategy upgrade
  [ "$status" -eq 0 ]
  local successor="$HOME/.claude/skills/rig-debug-basics/SKILL.md"
  [ -f "$successor" ]
  grep -Fq 'my note' "$old"
  grep -Fq 'my note' "$successor"
  [[ "$output" == *"Carried customization from"*"into skills/rig-debug-basics/SKILL.md"* ]] || return 1
}

@test "upgrade: a customized renamed Codex global skill carries into its successor" {
  install_release v1.40.0 --global-only --global-agent codex --strategy merge
  [ "$status" -eq 0 ]
  local old="$HOME/.agents/skills/rig-upgrade/SKILL.md"
  [ -f "$old" ]
  printf '\ncodex note\n' >> "$old"
  install_current --global-only --global-agent codex --strategy upgrade
  [ "$status" -eq 0 ]
  local successor="$HOME/.agents/skills/rig-self-upgrade/SKILL.md"
  [ -f "$successor" ]
  grep -Fq 'codex note' "$old"
  grep -Fq 'codex note' "$successor"
  [ -f "$HOME/.agents/skills/rig-upgrade/references/command.md" ]
  [[ "$output" == *"Carried customization from .agents/skills/rig-upgrade/SKILL.md into .agents/skills/rig-self-upgrade/SKILL.md"* ]] || return 1
}

@test "onboarding examples use the renamed commands for both providers" {
  grep -Fq 'CONTEXT_SNAPSHOT.md` (written by `/rig-session-end`)' "$REPO_ROOT/PROJECT_BRIEF.md"
  grep -Fq 'first Claude `/rig-task` → `/rig-ship` or Codex `$rig-task` → `$rig-ship`' "$REPO_ROOT/PROJECT_BRIEF.md"
  grep -Fq 'Set by the `rig-task` intake wizard.' "$REPO_ROOT/templates/project/.rig/tasks/backlog/TASK_example.md"
  grep -Fq 'Set during `rig-task` intake.' "$REPO_ROOT/templates/project/.rig/tasks/backlog/TASK_example.md"
  grep -Fq 'Open a Claude Code session in your project and run /rig-kickoff or /rig-task' "$REPO_ROOT/install.sh"
  grep -Fq 'Open a Codex session in your project and run \$rig-kickoff or \$rig-task' "$REPO_ROOT/install.sh"
  run "$REPO_ROOT/install.sh" --help
  [ "$status" -eq 0 ]
  case "$output" in *'Includes: /rig-doc-write, /rig-doc-list, /rig-doc-load,'*) ;; *) return 1 ;; esac
  case "$output" in *'/rig-doc-refresh, docs/INDEX.md, and docs/features/README.md.'*) ;; *) return 1 ;; esac
}

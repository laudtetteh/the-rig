#!/usr/bin/env bats
#
# tests/test_upgrade_stale_carry_930.bats -- issue #930.
#
# A rename carry-forward merges the old artifact into its successor. It used
# to resolve the base from the manifest entry's recorded baseline, which on a
# real 1.31.1 install still described 1.27.1: four releases of drift (including
# every command rename) became add/add conflicts resolved `ours`, so the newly
# installed generated skill kept the old command names.
#
# The fix anchors rename carry-forward to the version recorded in
# .rig/VERSION when the upgrade started. This file pins both halves of the
# contract on a 1.27.1 -> 1.34.0 fixture whose intervening release renamed
# commands and changed the command body:
#
#   (a) a drifted-but-unedited old skill is carried with the NEW names and no
#       conflict;
#   (b) a genuine user edit on a renamed line keeps the user's line and reports
#       exactly that one conflict, while the other renames still apply.
#
# The fixture source is a synthetic three-tag git repository built from this
# checkout's installer code, so the installer and generator are the real ones
# and every upstream hunk is deterministic. See the PR body for the failing
# run against the pre-fix commit.
#
# Run with: bats tests/test_upgrade_stale_carry_930.bats

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

OLD_SKILL=".agents/skills/task/references/command.md"
NEW_SKILL=".agents/skills/rig-task/references/command.md"

setup_file() {
  export FIXTURE_ROOT="$BATS_FILE_TMPDIR/fixture-930"
  export SOURCE="$FIXTURE_ROOT/src"
  mkdir -p "$FIXTURE_ROOT" "$SOURCE"

  # Minimal but real installer source: the code under test plus only the
  # templates these scenarios need. A full template tree installs ~100 files
  # per scenario for no extra coverage.
  cp "$REPO_ROOT/install.sh" "$SOURCE/install.sh"
  cp "$REPO_ROOT/VERSION" "$SOURCE/VERSION"
  cp -R "$REPO_ROOT/installer" "$SOURCE/installer"
  mkdir -p "$SOURCE/templates/project/bin" \
           "$SOURCE/templates/project/.claude/commands" \
           "$SOURCE/templates/project/.codex/hooks"
  cp "$REPO_ROOT/templates/project/bin/rig" \
     "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" \
     "$REPO_ROOT/templates/project/bin/rig-session-index.py" \
     "$REPO_ROOT/templates/project/bin/rig-snapshot.py" \
     "$SOURCE/templates/project/bin/"
  cp "$REPO_ROOT/templates/project/.claude/settings.json" \
     "$SOURCE/templates/project/.claude/settings.json"
  cp "$REPO_ROOT/templates/project/CLAUDE.md" "$SOURCE/templates/project/CLAUDE.md"
  cp "$REPO_ROOT/templates/project/.codex/hooks/rig-adapter.sh" \
     "$SOURCE/templates/project/.codex/hooks/rig-adapter.sh"
  printf '{"hooks": {}}\n' > "$SOURCE/templates/project/.codex/hooks.json"

  git -C "$SOURCE" init -q
  git -C "$SOURCE" config user.email "test@example.com"
  git -C "$SOURCE" config user.name "Test"
  _write_release v1.27.1 1.27.1 old
  _write_release v1.31.1 1.31.1 drift
  _write_release v1.34.0 1.34.0 renamed
}

# Write one release's command template, commit, and tag it. The v1.27.1 tag is
# the recorded install baseline; v1.31.1 adds a paragraph without renaming;
# v1.34.0 renames every command reference.
_write_release() {
  local tag="$1" version="$2" shape="$3"
  local commands="$SOURCE/templates/project/.claude/commands"

  printf '%s\n' "$version" > "$SOURCE/VERSION"
  rm -f "$commands/task.md" "$commands/rig-task.md"

  case "$shape" in
    old)
      cat > "$commands/task.md" <<'EOF'
# Command: /task

Start a unit of work with /task.

Line A stays.
Line B stays.
Line C stays.

Ask /task for the goal.

Line D stays.
Line E stays.
EOF
      ;;
    drift)
      cat > "$commands/task.md" <<'EOF'
# Command: /task

Start a unit of work with /task.

Line A stays.
Line B stays.
Line C stays.

Ask /task for the goal.

Line D stays.
Line E stays.

This paragraph was added while the command still had its old name and
mentions /task.
EOF
      ;;
    renamed)
      cat > "$commands/rig-task.md" <<'EOF'
# Command: /rig-task

Start a unit of work with /rig-task.

Line A stays.
Line B stays.
Line C stays.

Ask /rig-task for the goal.

Line D stays.
Line E stays.

This paragraph was added while the command still had its old name and
mentions /rig-task.
EOF
      ;;
  esac

  git -C "$SOURCE" add -A
  git -C "$SOURCE" commit -qm "release $tag"
  git -C "$SOURCE" tag "$tag"
}

setup() {
  export TEST_HOME="$BATS_TEST_TMPDIR/home"
  export TEST_PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
}

_run_source() {
  local tag="$1" strategy="$2"
  git -C "$SOURCE" checkout -q "$tag"
  run env HOME="$TEST_HOME" bash "$SOURCE/install.sh" \
    --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --project-agent both --strategy "$strategy" </dev/null
}

# Install the recorded baseline, then reproduce the real pilot's state: the
# on-disk generated skill is the v1.31.1 shape (the project was at 1.31.1),
# while the manifest entry still records the v1.27.1 baseline. The stale
# manifest is exactly what made this a carry-forward from a four-release-old
# base; the installed version is the trustworthy anchor.
_install_and_drift() {
  _run_source v1.27.1 merge
  [ "$status" -eq 0 ] || return 1

  local stage="$BATS_TEST_TMPDIR/stage-131"
  rm -rf "$stage"
  mkdir -p "$stage"
  git -C "$SOURCE" checkout -q v1.31.1
  python3 "$SOURCE/installer/generate-codex-skills.py" \
    --output "$stage" --base-branch main \
    "$SOURCE/templates/project/.claude/commands/"*.md

  mkdir -p "$TEST_PROJECT/.agents/skills/task/references"
  cp "$stage/task/SKILL.md" "$TEST_PROJECT/.agents/skills/task/SKILL.md"
  cp "$stage/task/references/command.md" "$TEST_PROJECT/$OLD_SKILL"

  # Deliberately no trailing newline: the installed-version anchor must survive
  # a VERSION file written without one (read returns 1 at EOF but still assigns).
  printf '1.31.1' > "$TEST_PROJECT/.rig/VERSION"

  # The version file itself is a managed artifact; keep its baseline in step
  # with its content so the upgrade does not report it as customized. The old
  # skill's entry is deliberately left stale.
  python3 - "$TEST_PROJECT" <<'PY'
import hashlib
import json
import os
import sys

project = sys.argv[1]
rel = ".rig/VERSION"
with open(os.path.join(project, rel), "rb") as handle:
    digest = hashlib.sha256(handle.read()).hexdigest()
flat = os.path.join(project, ".rig/memory/.rig-manifest")
lines = []
for line in open(flat):
    fields = line.rstrip("\n").split(None, 1)
    if len(fields) == 2 and fields[1] == rel:
        line = "%s  %s\n" % (digest, rel)
    lines.append(line)
with open(flat, "w") as handle:
    handle.writelines(lines)
metadata = flat + ".json"
with open(metadata) as handle:
    doc = json.load(handle)
doc["entries"][rel]["sha256"] = digest
with open(metadata, "w") as handle:
    json.dump(doc, handle, indent=2, sort_keys=True)
    handle.write("\n")
PY
}

upgrade_134() {
  _run_source v1.34.0 upgrade
}

conflict_reports() {
  find "$TEST_PROJECT/.rig/upgrade-conflicts" -name '*.json' -type f 2>/dev/null
}

@test "a stale rename carry-forward adopts the new command names with no conflict" {
  _install_and_drift
  [ -f "$TEST_PROJECT/$OLD_SKILL" ]

  upgrade_134
  [ "$status" -eq 0 ] || return 1

  # Every rename landed in the new generated skill.
  grep -q 'Start a unit of work with \$rig-task\.' "$TEST_PROJECT/$NEW_SKILL"
  grep -q 'Ask \$rig-task for the goal\.' "$TEST_PROJECT/$NEW_SKILL"
  grep -q 'mentions \$rig-task\.' "$TEST_PROJECT/$NEW_SKILL"
  if grep -qE '\$task([^a-z-]|$)' "$TEST_PROJECT/$NEW_SKILL"; then
    return 1
  fi
  # The intervening release's body change landed too.
  grep -q 'This paragraph was added while the command still had its old name' \
    "$TEST_PROJECT/$NEW_SKILL"

  # A rename-only difference is a clean carry, never a partial review.
  [[ "$output" == *"Carried customization from $OLD_SKILL into $NEW_SKILL"* ]] || return 1
  [[ "$output" == *"Carried forward from renamed paths: 1"* ]] || return 1
  [[ "$output" == *"Converged with conflicts (review required): 0"* ]] || return 1
  [ -z "$(conflict_reports)" ]

  # The retired half is preserved untouched, per the carry-forward contract.
  grep -q '\$task' "$TEST_PROJECT/$OLD_SKILL"
}

@test "a genuine user edit on a renamed line keeps the user's line and reports exactly that conflict" {
  _install_and_drift
  python3 - "$TEST_PROJECT/$OLD_SKILL" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
needle = "Ask $task for the goal.\n"
assert needle in text, text
open(path, "w").write(text.replace(needle, "Ask $task for the goal - local house rule.\n", 1))
PY

  upgrade_134
  [ "$status" -eq 0 ] || return 1

  # The user's line survives...
  grep -q '^Ask \$task for the goal - local house rule\.$' "$TEST_PROJECT/$NEW_SKILL"
  # ...while the untouched renamed lines still gain the new name.
  grep -q 'Start a unit of work with \$rig-task\.' "$TEST_PROJECT/$NEW_SKILL"
  grep -q 'mentions \$rig-task\.' "$TEST_PROJECT/$NEW_SKILL"

  [[ "$output" == *"Carried forward from renamed paths: 1"* ]] || return 1
  [[ "$output" == *"Converged with conflicts (review required): 1"* ]] || return 1

  local reports
  reports="$(conflict_reports)"
  [ -n "$reports" ]
  python3 - "$reports" "$NEW_SKILL" <<'PY'
import json
import sys

paths, rel = sys.argv[1], sys.argv[2]
docs = [json.load(open(p)) for p in paths.split()]
entry = next(d for d in docs if d["path"] == rel)
assert entry["kind"] == "rename-carried-partial", entry
assert entry["conflict_count"] == 1, entry
assert entry["conflicts"][0]["resolution"] == "ours", entry["conflicts"][0]
assert "local house rule" in entry["conflicts"][0]["current"], entry["conflicts"][0]
assert "$rig-task" in entry["conflicts"][0]["incoming"], entry["conflicts"][0]
PY
}

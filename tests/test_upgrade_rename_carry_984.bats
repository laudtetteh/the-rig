#!/usr/bin/env bats
#
# tests/test_upgrade_rename_carry_984.bats -- issue #984.
#
# A rename carry-forward wrote the successor's manifest baseline from
# `sha256_file "$new_path"`, i.e. whatever the merge had just left on disk,
# instead of the template Rig would install there. Apply 1 was correct by
# accident (the copy loop had just installed the template); apply 2 rebased
# the baseline to the carried bytes, so:
#
#   - the next plan classified the customized successor as
#     "unmodified-since-install" and refused the run, and
#   - deleting the preserved old path (which the summary told the operator to
#     do) stopped the carry from running at all, so the next upgrade
#     overwrote the customization with the template and reported success.
#
# This file pins the fixed contract on a synthetic two-tag fixture (v1.27.1
# and the current release), built from this checkout's real install.sh,
# installer/, and generators, the same way #920/#927/#930 build theirs, so
# every hash is deterministic and no network tag fetch is involved.
#
#   (1) apply 1 carries the customization and records the rendered template as
#       the successor's baseline while the disk keeps the merged bytes;
#   (4a) deleting the preserved old path after a carry keeps the customization
#       (the baseline is still the template, so nothing overwrites it).
#
# Run with: bats tests/test_upgrade_rename_carry_984.bats

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

TASK_OLD=".claude/commands/task.md"
TASK_NEW=".claude/commands/rig-task.md"
UNMAP_OLD=".claude/commands/FIXTURE_CARRY_OLD.md"
UNMAP_NEW=".claude/commands/FIXTURE_CARRY_NEW.md"
LOST_OLD=".claude/commands/FIXTURE_NO_SUCCESSOR.md"
AMB_OLD=".claude/commands/FIXTURE_AMBIGUOUS_OLD.md"
AMB_A=".claude/commands/FIXTURE_AMBIGUOUS_A.md"
AMB_B=".claude/commands/FIXTURE_AMBIGUOUS_B.md"

OLD_TASK_BODY='---
description: Fixture task command
---

# Task

Base line one.

Alpha.
Bravo.
Charlie.

Base line two.
'

NEW_TASK_BODY='---
description: Fixture task command
---

# Task

Base line one.
Upstream addition in the renamed release.

Alpha.
Bravo.
Charlie.

Base line two.
'

UNMAP_BODY='# Fixture carry workflow

Line one stays.
Line two stays.

Tail line.
'

LOST_BODY='# Fixture no-successor workflow

Only one release ever shipped this path.
'

AMB_BODY='# Fixture ambiguous workflow

Alpha.
Bravo.
'

setup_file() {
  export FIXTURE_ROOT="$BATS_FILE_TMPDIR/fixture-984"
  export SOURCE="$FIXTURE_ROOT/src"
  mkdir -p "$FIXTURE_ROOT" "$SOURCE"

  # Minimal but real installer source: the code under test plus only the
  # templates these scenarios need (same shape as the #920/#927 fixtures).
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
  _write_release v1.36.0 1.36.0 renamed
}

# Write one release's fixture artifacts, commit, and tag it.
_write_release() {
  local tag="$1" version="$2" shape="$3"
  local commands="$SOURCE/templates/project/.claude/commands"

  printf '%s\n' "$version" > "$SOURCE/VERSION"
  rm -f "$commands"/*.md

  if [[ "$shape" == old ]]; then
    printf '%s' "$OLD_TASK_BODY" > "$commands/task.md"
    printf '%s' "$UNMAP_BODY" > "$commands/FIXTURE_CARRY_OLD.md"
    printf '%s' "$LOST_BODY" > "$commands/FIXTURE_NO_SUCCESSOR.md"
    printf '%s' "$AMB_BODY" > "$commands/FIXTURE_AMBIGUOUS_OLD.md"
  else
    printf '%s' "$NEW_TASK_BODY" > "$commands/rig-task.md"
    # The content-preserving rename: byte-identical body, new path.
    printf '%s' "$UNMAP_BODY" > "$commands/FIXTURE_CARRY_NEW.md"
    # Two identical successors for the ambiguity scenario.
    printf '%s' "$AMB_BODY" > "$commands/FIXTURE_AMBIGUOUS_A.md"
    printf '%s' "$AMB_BODY" > "$commands/FIXTURE_AMBIGUOUS_B.md"
  fi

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
  local tag="$1" strategy="$2" agent="$3"
  shift 3
  git -C "$SOURCE" checkout -q "$tag"
  run env HOME="$TEST_HOME" bash "$SOURCE/install.sh" \
    --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --project-agent "$agent" --strategy "$strategy" \
    "$@" </dev/null
}

install_old() {
  _run_source v1.27.1 merge "${1:-claude}"
  [ "$status" -eq 0 ]
}

upgrade_new() {
  _run_source v1.36.0 upgrade "${1:-claude}"
}

append_marker() {
  local rel="$1" marker="$2"
  printf '\n%s\n' "$marker" >> "$TEST_PROJECT/$rel"
}

# sha256 of a file (python for macOS/Linux portability).
file_hash() {
  python3 - "$1" <<'PY'
import hashlib
import sys

print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
}

# The sha256 the manifest metadata records for one project-layer path.
manifest_hash() {
  python3 - "$TEST_PROJECT/.rig/memory/.rig-manifest.json" "$1" <<'PY'
import json
import sys

path, rel = sys.argv[1:3]
entry = (json.load(open(path)).get("entries") or {}).get(rel) or {}
print(entry.get("sha256", ""))
PY
}

# How many durable upgrade reports this project currently has.
report_count() {
  local count=0 file
  for file in "$TEST_PROJECT/.rig/upgrade-reports"/*.json; do
    [[ -f "$file" ]] || continue
    count=$((count + 1))
  done
  echo "$count"
}

@test "apply 1 carries the customization and keeps the rendered template as the baseline" {
  install_old
  append_marker "$TASK_OLD" "MY CUSTOM LINE 984"

  upgrade_new
  [ "$status" -eq 0 ]

  # The carry landed on the live path and the old file is preserved.
  [ "$(grep -c 'MY CUSTOM LINE 984' "$TEST_PROJECT/$TASK_NEW")" -eq 1 ]
  grep -q 'MY CUSTOM LINE 984' "$TEST_PROJECT/$TASK_OLD"
  # The upstream change in the renamed release also applied.
  grep -q '^Upstream addition in the renamed release\.$' "$TEST_PROJECT/$TASK_NEW"
  [[ "$output" == *"Carried customization from $TASK_OLD into $TASK_NEW"* ]] || return 1

  # The baseline is what Rig would install, never the carried bytes.
  local template_hash disk_hash recorded
  template_hash="$(file_hash "$SOURCE/templates/project/$TASK_NEW")"
  disk_hash="$(file_hash "$TEST_PROJECT/$TASK_NEW")"
  recorded="$(manifest_hash "$TASK_NEW")"
  [ "$recorded" = "$template_hash" ]
  [ "$disk_hash" != "$recorded" ]
}

@test "deleting the preserved old path after a carry keeps the customization" {
  install_old
  append_marker "$TASK_OLD" "MY CUSTOM LINE 984"

  upgrade_new
  [ "$status" -eq 0 ]
  # A second upgrade re-runs the copy loop and the carry over the same tree.
  upgrade_new
  [ "$status" -eq 0 ]
  local disk_hash
  disk_hash="$(file_hash "$TEST_PROJECT/$TASK_NEW")"
  [ "$(grep -c 'MY CUSTOM LINE 984' "$TEST_PROJECT/$TASK_NEW")" -eq 1 ]

  # Follow the instruction to delete the old path once the successor has been
  # reviewed. The carry no longer runs for this path after this point.
  rm -f "$TEST_PROJECT/$TASK_OLD"

  upgrade_new
  [ "$status" -eq 0 ]

  [ "$(grep -c 'MY CUSTOM LINE 984' "$TEST_PROJECT/$TASK_NEW")" -eq 1 ]
  [ "$(file_hash "$TEST_PROJECT/$TASK_NEW")" = "$disk_hash" ]
  [[ "$output" == *"Updated: 0"* ]] || return 1
  [[ "$output" == *"Stale/missing tracked artifacts: 0"* ]] || return 1
  [[ "$output" == *"RIG_UPGRADE_REVIEW_REQUIRED=0"* ]] || return 1

  # The marker makes the deletion review-free; a plan agrees.
  _run_source v1.36.0 agent-plan claude
  [ "$status" -eq 0 ]
  python3 -c '
import json
import sys

doc = json.loads(sys.argv[1])
assert doc["status"] == "success", doc["status"]
assert doc["summary"]["stale"] == 0, doc["summary"]
assert [a for a in doc["artifacts"] if a["path"] == ".claude/commands/task.md"] == []
' "$output"
}

@test "a second upgrade after a carry is a true no-op" {
  install_old
  append_marker "$TASK_OLD" "MY CUSTOM LINE 984"

  upgrade_new
  [ "$status" -eq 0 ]

  local disk_before manifest_before reports_before
  disk_before="$(file_hash "$TEST_PROJECT/$TASK_NEW")"
  manifest_before="$(manifest_hash "$TASK_NEW")"
  reports_before="$(report_count)"

  upgrade_new
  [ "$status" -eq 0 ]

  [ "$(file_hash "$TEST_PROJECT/$TASK_NEW")" = "$disk_before" ]
  [ "$(manifest_hash "$TASK_NEW")" = "$manifest_before" ]
  [ "$(report_count)" -eq "$reports_before" ]
  [[ "$output" == *"Updated: 0"* ]] || return 1
  [[ "$output" == *"Carried forward from renamed paths: 0"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  [[ "$output" == *"RIG_UPGRADE_REVIEW_REQUIRED=0"* ]] || return 1
  [ "$(grep -c 'MY CUSTOM LINE 984' "$TEST_PROJECT/$TASK_NEW")" -eq 1 ]
}

@test "a plan after a second upgrade exits 0 and classifies the old path carried-forward" {
  install_old
  append_marker "$TASK_OLD" "MY CUSTOM LINE 984"

  upgrade_new
  [ "$status" -eq 0 ]
  upgrade_new
  [ "$status" -eq 0 ]

  _run_source v1.36.0 agent-plan claude
  [ "$status" -eq 0 ]

  python3 -c '
import json
import sys

doc = json.loads(sys.argv[1])
assert doc["status"] == "success", doc["status"]
summary = doc["summary"]
assert summary["updated"] == 0, summary
assert summary["skipped_customized"] == 0, summary
assert doc["conflicts"] == [], doc["conflicts"]
rows = {a["path"]: a["classification"] for a in doc["artifacts"]}
assert rows[".claude/commands/task.md"] == "carried-forward", rows
assert rows[".claude/commands/rig-task.md"] == "converged", rows
' "$output"
}

@test "a clean carry writes no conflict artifacts" {
  install_old
  append_marker "$TASK_OLD" "MY CUSTOM LINE 984"

  upgrade_new
  [ "$status" -eq 0 ]
  upgrade_new
  [ "$status" -eq 0 ]

  [ ! -d "$TEST_PROJECT/.rig/upgrade-conflicts" ]
  if grep -rq 'rename-carried-partial' "$TEST_PROJECT/.rig/upgrade-reports" 2>/dev/null; then
    return 1
  fi
  [[ "$output" != *"Conflict reports for this run"* ]] || return 1
}

@test "a later edit to the preserved old path is carried again, not ignored" {
  install_old
  append_marker "$TASK_OLD" "MY CUSTOM LINE 984"

  upgrade_new
  [ "$status" -eq 0 ]
  upgrade_new
  [ "$status" -eq 0 ]

  # The old path changed after the first carry: the marker no longer matches,
  # so this content is new and must be carried too.
  append_marker "$TASK_OLD" "MY SECOND CUSTOM LINE 984"
  local old_hash
  old_hash="$(file_hash "$TEST_PROJECT/$TASK_OLD")"

  upgrade_new
  [ "$status" -eq 0 ]

  [ "$(grep -c 'MY CUSTOM LINE 984' "$TEST_PROJECT/$TASK_NEW")" -eq 1 ]
  [ "$(grep -c 'MY SECOND CUSTOM LINE 984' "$TEST_PROJECT/$TASK_NEW")" -eq 1 ]
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  [[ "$output" == *"Converged with conflicts (review required): 0"* ]] || return 1
  # The marker now records the edited old file.
  python3 - "$TEST_PROJECT/.rig/memory/.rig-manifest.json" "$TASK_OLD" "$old_hash" <<'PY'
import json
import sys

path, rel, expected = sys.argv[1:4]
marker = (json.load(open(path)).get("carried_renames") or {}).get(rel) or {}
assert marker.get("source_sha256") == expected, marker
assert marker.get("to") == ".claude/commands/rig-task.md", marker
PY
}

@test "mapped and unmapped renames still carry once, and the unsafe cases fail closed" {
  install_old
  append_marker "$TASK_OLD" "USER-MAPPED: mapped note"
  append_marker "$UNMAP_OLD" "USER-UNMAPPED: general note"
  append_marker "$AMB_OLD" "USER-AMBIGUOUS: do not guess"
  append_marker "$LOST_OLD" "USER-NO-SUCCESSOR: keep me"

  upgrade_new
  [ "$status" -eq 0 ]

  # Both proven renames carried exactly once.
  [ "$(grep -c 'USER-MAPPED: mapped note' "$TEST_PROJECT/$TASK_NEW")" -eq 1 ]
  [ "$(grep -c 'USER-UNMAPPED: general note' "$TEST_PROJECT/$UNMAP_NEW")" -eq 1 ]
  grep -q 'USER-MAPPED: mapped note' "$TEST_PROJECT/$TASK_OLD"
  grep -q 'USER-UNMAPPED: general note' "$TEST_PROJECT/$UNMAP_OLD"
  [[ "$output" == *"Carried forward from renamed paths: 2"* ]] || return 1

  # Ambiguous and unsupported renames never guess.
  grep -q 'USER-AMBIGUOUS: do not guess' "$TEST_PROJECT/$AMB_OLD"
  if grep -q 'USER-AMBIGUOUS: do not guess' "$TEST_PROJECT/$AMB_A"; then return 1; fi
  if grep -q 'USER-AMBIGUOUS: do not guess' "$TEST_PROJECT/$AMB_B"; then return 1; fi
  grep -q 'USER-NO-SUCCESSOR: keep me' "$TEST_PROJECT/$LOST_OLD"
  [[ "$output" == *"ambiguous successor"* ]] || return 1
  [[ "$output" == *"no provable successor"* ]] || return 1
  [[ "$output" == *"Skipped customized: 2"* ]] || return 1
}

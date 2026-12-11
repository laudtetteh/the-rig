#!/usr/bin/env bats
#
# tests/test_upgrade_rename_carry_forward_927.bats -- issue #927 (rename half).
#
# #920 carries a customization into a successor only when the old path appears
# in the hand-maintained RENAMED_RIG_ARTIFACTS table. A rename the table does
# not know about leaves the customization on the dead path and installs a clean
# successor, which is the same silent-loss shape #920 fixed for mapped rows.
#
# This file pins the general mechanism on a 1.29.0 -> 1.33.0 fixture. Successor
# lineage is proven from the manifest: the old path's recorded baseline must be
# byte-identical (after rendering) to a template the current release ships at
# another path, and that successor must be installed by Rig. No table entry is
# involved.
#
#   (a) a content-matched rename carries the customization to the new path and
#       preserves the old file;
#   (b) a retired customized path with no provable successor is preserved and
#       reported loudly, never guessed onto an unrelated file;
#   (c) two byte-identical templates make the successor ambiguous: refuse and
#       name every candidate;
#   (d) a second upgrade after a general carry is stable (one copy, no review);
#   (e) the hardcoded table keeps working and the general pass does not
#       second-guess it.
#
# Run with: bats tests/test_upgrade_rename_carry_forward_927.bats

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

IGNORE_REL=".rig/.gitignore"

CARRY_OLD=".rig/processes/FIXTURE_RENAME_OLD.md"
CARRY_NEW=".rig/processes/FIXTURE_RENAME_NEW.md"
LOST_OLD=".rig/processes/FIXTURE_NO_SUCCESSOR.md"
AMB_OLD=".rig/processes/FIXTURE_AMBIGUOUS_OLD.md"
AMB_A=".rig/processes/FIXTURE_AMBIGUOUS_A.md"
AMB_B=".rig/processes/FIXTURE_AMBIGUOUS_B.md"
TABLE_OLD=".claude/commands/task.md"
TABLE_NEW=".claude/commands/rig-task.md"
# #1056: a real retired path whose template carries a rendered placeholder.
SHIP_OLD=".rig/processes/SHIP_WORKFLOW.md"
SHIP_NEW=".rig/processes/POST_MERGE_WORKFLOW.md"

CARRY_BODY='# Fixture carry workflow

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

# The successor is byte-identical to the retired file *after* rendering, which
# is what makes the rename provable by template provenance (#927).
SHIP_BODY='# Fixture ship workflow

Run the ship gate on [BASE_BRANCH].

Stable line.
'

setup_file() {
  export FIXTURE_ROOT="$BATS_FILE_TMPDIR/fixture-927-rename"
  export SOURCE="$FIXTURE_ROOT/src"
  mkdir -p "$FIXTURE_ROOT" "$SOURCE"

  # Minimal but real installer source: the code under test plus only the
  # templates these scenarios need (same shape as the #920 fixture).
  cp "$REPO_ROOT/install.sh" "$SOURCE/install.sh"
  cp "$REPO_ROOT/VERSION" "$SOURCE/VERSION"
  cp -R "$REPO_ROOT/installer" "$SOURCE/installer"
  mkdir -p "$SOURCE/templates/project/bin" \
           "$SOURCE/templates/project/.claude/commands" \
           "$SOURCE/templates/project/.rig/processes" \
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
  _write_release v1.29.0 1.29.0
  _write_release v1.33.0 1.33.0
}

# Write one release's fixture artifacts, commit, and tag it.
_write_release() {
  local tag="$1" version="$2"
  local processes="$SOURCE/templates/project/.rig/processes"
  local commands="$SOURCE/templates/project/.claude/commands"

  printf '%s\n' "$version" > "$SOURCE/VERSION"
  rm -f "$processes"/*.md "$commands/task.md" "$commands/rig-task.md"

  if [[ "$tag" == "v1.29.0" ]]; then
    printf '%s' "$CARRY_BODY" > "$processes/FIXTURE_RENAME_OLD.md"
    printf '%s' "$LOST_BODY" > "$processes/FIXTURE_NO_SUCCESSOR.md"
    printf '%s' "$AMB_BODY" > "$processes/FIXTURE_AMBIGUOUS_OLD.md"
    printf '%s' "$SHIP_BODY" > "$processes/SHIP_WORKFLOW.md"
    cat > "$commands/task.md" <<'EOF'
# Task

Old table-mapped command.

Stable line.
EOF
    cat > "$SOURCE/templates/project/$IGNORE_REL" <<'EOF'
# fixture ignore v1.29
/tmp/

# marker A
alpha
# marker B
beta
EOF
  else
    # The content-preserving rename: byte-identical body, new path.
    printf '%s' "$CARRY_BODY" > "$processes/FIXTURE_RENAME_NEW.md"
    # #1056: the released rename of a rendered-placeholder file.
    printf '%s' "$SHIP_BODY" > "$processes/POST_MERGE_WORKFLOW.md"
    # Two identical successors for the ambiguity scenario.
    printf '%s' "$AMB_BODY" > "$processes/FIXTURE_AMBIGUOUS_A.md"
    printf '%s' "$AMB_BODY" > "$processes/FIXTURE_AMBIGUOUS_B.md"
    cat > "$commands/rig-task.md" <<'EOF'
# Task

Old table-mapped command, renamed.

Stable line.
EOF
    cat > "$SOURCE/templates/project/$IGNORE_REL" <<'EOF'
# fixture ignore v1.33
/tmp/

# marker A
alpha
# marker B
beta
/upgrade-reports/
/upgrade-conflicts/
EOF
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
  local tag="$1" strategy="$2"
  git -C "$SOURCE" checkout -q "$tag"
  run env HOME="$TEST_HOME" bash "$SOURCE/install.sh" \
    --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --project-agent claude --strategy "$strategy" </dev/null
}

install_129() {
  _run_source v1.29.0 merge
  [ "$status" -eq 0 ] || return 1
  _normalize_129_ignore
}

# The synthetic v1.29.0 tag ships today's install.sh, so its install step runs
# the #903/#920 ignore reconciler, which a real 1.29.0 install did not have.
# Put the ignore file and its manifest baseline back to the template bytes so
# the upgrade exercises what a 1.29 install actually left on disk.
_normalize_129_ignore() {
  python3 - "$TEST_PROJECT" "$SOURCE/templates/project/$IGNORE_REL" <<'PY'
import hashlib
import json
import os
import sys

project, template = sys.argv[1:3]
rel = ".rig/.gitignore"
target = os.path.join(project, rel)
with open(template, "rb") as handle:
    data = handle.read()
with open(target, "wb") as handle:
    handle.write(data)
digest = hashlib.sha256(data).hexdigest()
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

upgrade_133() {
  _run_source v1.33.0 upgrade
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

# The JSON manifest's recorded baseline for one installed path.
manifest_hash() {
  python3 - "$TEST_PROJECT/.rig/memory/.rig-manifest.json" "$1" <<'PY'
import json
import sys

path, rel = sys.argv[1:3]
entries = (json.load(open(path)).get("entries") or {})
print((entries.get(rel) or {}).get("sha256") or "")
PY
}

# The flat manifest's recorded baseline for one installed path.
flat_manifest_hash() {
  python3 - "$TEST_PROJECT/.rig/memory/.rig-manifest" "$1" <<'PY'
import sys

path, rel = sys.argv[1:3]
for line in open(path):
    fields = line.rstrip("\n").split(None, 1)
    if len(fields) == 2 and fields[1] == rel:
        print(fields[0])
        break
else:
    print("")
PY
}

@test "content-matched rename carries the customization to the new path and preserves the old file" {
  install_129
  [ "$status" -eq 0 ]
  append_marker "$CARRY_OLD" "USER-GENERAL-RENAME: local note"

  upgrade_133
  [ "$status" -eq 0 ]

  # The customization and the untouched body both landed on the live path.
  grep -q 'USER-GENERAL-RENAME: local note' "$TEST_PROJECT/$CARRY_NEW"
  grep -q '^Line two stays\.$' "$TEST_PROJECT/$CARRY_NEW"
  # The retired file is preserved untouched, never deleted.
  grep -q 'USER-GENERAL-RENAME: local note' "$TEST_PROJECT/$CARRY_OLD"
  # Reported exactly like a mapped carry, not as a manual-review skip.
  [[ "$output" == *"Carried customization from $CARRY_OLD into $CARRY_NEW"* ]] || return 1
  [[ "$output" == *"Carried forward from renamed paths: 1"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
}

@test "a retired customization with no provable successor is preserved and reported loudly" {
  install_129
  [ "$status" -eq 0 ]
  append_marker "$LOST_OLD" "USER-NO-SUCCESSOR: keep me"

  upgrade_133
  [ "$status" -eq 0 ]

  # Never deleted, never guessed onto an unrelated successor.
  grep -q 'USER-NO-SUCCESSOR: keep me' "$TEST_PROJECT/$LOST_OLD"
  if grep -rq 'USER-NO-SUCCESSOR: keep me' "$TEST_PROJECT/.rig/processes/"; then
    # Only the preserved old path may contain it.
    [ -z "$(grep -rl 'USER-NO-SUCCESSOR: keep me' "$TEST_PROJECT/.rig/processes/" | grep -v "$LOST_OLD")" ]
  fi
  [[ "$output" == *"no provable successor"* ]] || return 1
  [[ "$output" == *"$LOST_OLD"* ]] || return 1
  [[ "$output" == *"Skipped customized: 1"* ]] || return 1
}

@test "two byte-identical successors are ambiguous: refuse and name both candidates" {
  install_129
  [ "$status" -eq 0 ]
  append_marker "$AMB_OLD" "USER-AMBIGUOUS: do not guess"

  upgrade_133
  [ "$status" -eq 0 ]

  # Preserved on the old path; written to neither candidate.
  grep -q 'USER-AMBIGUOUS: do not guess' "$TEST_PROJECT/$AMB_OLD"
  if grep -q 'USER-AMBIGUOUS: do not guess' "$TEST_PROJECT/$AMB_A"; then return 1; fi
  if grep -q 'USER-AMBIGUOUS: do not guess' "$TEST_PROJECT/$AMB_B"; then return 1; fi
  [[ "$output" == *"ambiguous successor"* ]] || return 1
  [[ "$output" == *"$AMB_A"* ]] || return 1
  [[ "$output" == *"$AMB_B"* ]] || return 1
  [[ "$output" == *"Skipped customized: 1"* ]] || return 1
}

@test "a second upgrade after a general carry is stable: one copy, no review required" {
  install_129
  [ "$status" -eq 0 ]
  append_marker "$CARRY_OLD" "USER-GENERAL-RENAME: local note"

  upgrade_133
  [ "$status" -eq 0 ]
  grep -q 'USER-GENERAL-RENAME: local note' "$TEST_PROJECT/$CARRY_NEW"
  local disk_before template_hash
  disk_before="$(file_hash "$TEST_PROJECT/$CARRY_NEW")"
  template_hash="$(file_hash "$SOURCE/templates/project/$CARRY_NEW")"

  upgrade_133
  [ "$status" -eq 0 ]
  [ "$(grep -c 'USER-GENERAL-RENAME: local note' "$TEST_PROJECT/$CARRY_NEW")" -eq 1 ]
  # Issue #984: the carry runs once. The second run is a no-op, not a re-carry.
  [[ "$output" == *"Carried forward from renamed paths: 0"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  [[ "$output" == *"RIG_UPGRADE_REVIEW_REQUIRED=0"* ]] || return 1
  [[ "$output" != *"Preserved renamed Rig artifact"* ]] || return 1
  # Neither the bytes nor the baseline moved, and the baseline is the template.
  [ "$(file_hash "$TEST_PROJECT/$CARRY_NEW")" = "$disk_before" ]
  python3 - "$TEST_PROJECT/.rig/memory/.rig-manifest.json" "$CARRY_NEW" "$template_hash" <<'PY'
import json
import sys

path, rel, expected = sys.argv[1:4]
entry = (json.load(open(path)).get("entries") or {}).get(rel) or {}
assert entry.get("sha256") == expected, (entry, expected)
PY
}

@test "the hardcoded table still carries and the general pass does not second-guess it" {
  install_129
  [ "$status" -eq 0 ]
  append_marker "$TABLE_OLD" "USER-TABLE-MARKER: mapped note"

  upgrade_133
  [ "$status" -eq 0 ]

  grep -q 'USER-TABLE-MARKER: mapped note' "$TEST_PROJECT/$TABLE_NEW"
  grep -q 'renamed\.' "$TEST_PROJECT/$TABLE_NEW"
  grep -q 'USER-TABLE-MARKER: mapped note' "$TEST_PROJECT/$TABLE_OLD"
  [[ "$output" == *"Carried customization from $TABLE_OLD into $TABLE_NEW"* ]] || return 1
  # Exactly one carry: the general pass must not also treat the mapped old path
  # as an unmapped retirement.
  [[ "$output" == *"Carried forward from renamed paths: 1"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
}

# #1056: a retired path that is still on disk at substitution time gets its
# manifest baseline rewritten to its *customized* bytes, so the carry pass then
# reads it as unmodified Rig content and installs a clean successor. The
# baseline must stay the rendered template the retired release actually wrote.
@test "a retired customized placeholder file keeps its baseline so the carry still sees it" {
  install_129
  [ "$status" -eq 0 ]
  # The install rendered the placeholder and recorded that rendered form.
  grep -q '^Run the ship gate on main\.$' "$TEST_PROJECT/$SHIP_OLD"
  local template_hash marked_hash
  template_hash="$(file_hash "$TEST_PROJECT/$SHIP_OLD")"
  [ "$(manifest_hash "$SHIP_OLD")" = "$template_hash" ]

  append_marker "$SHIP_OLD" "USER-RETIRED-PLACEHOLDER: carry me"
  marked_hash="$(file_hash "$TEST_PROJECT/$SHIP_OLD")"
  [ "$marked_hash" != "$template_hash" ]

  upgrade_133
  [ "$status" -eq 0 ]

  # The customization reached the successor and was reported.
  grep -q 'USER-RETIRED-PLACEHOLDER: carry me' "$TEST_PROJECT/$SHIP_NEW"
  [[ "$output" == *"Carried customization from $SHIP_OLD into $SHIP_NEW"* ]] || return 1
  [[ "$output" == *"Carried forward from renamed paths: 1"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  # The retired path's baseline is still the rendered template, not the marked
  # bytes that would make the next run treat the customization as Rig content.
  [ "$(manifest_hash "$SHIP_OLD")" = "$template_hash" ]
  [ "$(flat_manifest_hash "$SHIP_OLD")" = "$template_hash" ]
  [ "$(manifest_hash "$SHIP_OLD")" != "$marked_hash" ]
}

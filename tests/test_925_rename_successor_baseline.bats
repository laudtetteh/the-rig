#!/usr/bin/env bats
#
# tests/test_925_rename_successor_baseline.bats -- issue #925, migrated
# baseline consumption in general_rename_successors().
#
# A retired customized path whose successor template carries a placeholder is
# proven by rendering that template and comparing its hash to the old path's
# recorded baseline. Previously that proof always came from
# resolve_historical_base(). When the old path's manifest baseline has a
# recorded migrated-baseline blob, the proof can come from that verified
# record instead, with the same trust rules as the merge engine: the sidecar
# entry's sha256 must equal the manifest baseline hash, the blob path must be
# canonical, and the blob bytes must hash to that value. Any mismatch falls
# back unchanged to the resolver, which here is deliberately unavailable so a
# refusal proves the record was not trusted.

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

IGNORE_REL=".rig/.gitignore"
SHIP_OLD=".rig/processes/SHIP_WORKFLOW.md"
SHIP_NEW=".rig/processes/POST_MERGE_WORKFLOW.md"

SHIP_BODY='# Fixture ship workflow

Run the ship gate on [BASE_BRANCH].

Stable line.
'

setup_file() {
  export FIXTURE_ROOT="$BATS_FILE_TMPDIR/fixture-925-rename-successor"
  export SOURCE="$FIXTURE_ROOT/src"
  mkdir -p "$FIXTURE_ROOT" "$SOURCE"

  cp "$REPO_ROOT/install.sh" "$SOURCE/install.sh"
  cp "$REPO_ROOT/VERSION" "$SOURCE/VERSION"
  cp -R "$REPO_ROOT/installer" "$SOURCE/installer"
  mkdir -p "$SOURCE/templates/project/bin" \
           "$SOURCE/templates/project/.claude" \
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
  _write_release v1.29.0 1.29.0 old
  _write_release v1.33.0 1.33.0 renamed
}

_write_release() {
  local tag="$1" version="$2" shape="$3"
  local processes="$SOURCE/templates/project/.rig/processes"
  printf '%s\n' "$version" > "$SOURCE/VERSION"
  rm -f "$processes"/*.md
  if [[ "$shape" == old ]]; then
    printf '%s' "$SHIP_BODY" > "$processes/SHIP_WORKFLOW.md"
  else
    printf '%s' "$SHIP_BODY" > "$processes/POST_MERGE_WORKFLOW.md"
  fi
  cat > "$SOURCE/templates/project/$IGNORE_REL" <<'EOF'
# fixture ignore
/tmp/
/upgrade-reports/
/upgrade-conflicts/
EOF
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
  local tag="$1" strategy="$2" remove_resolver="${3:-no}"
  git -C "$SOURCE" checkout -q "$tag"
  if [[ "$remove_resolver" == yes ]]; then
    rm -f "$SOURCE/installer/resolve-historical-base.py"
  fi
  run env HOME="$TEST_HOME" bash "$SOURCE/install.sh" \
    --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --base-branch main --tracking repo --project-agent claude \
    --strategy "$strategy" </dev/null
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

append_marker() {
  local rel="$1" marker="$2"
  printf '\n%s\n' "$marker" >> "$TEST_PROJECT/$rel"
}

# Seed a migration-baseline sidecar record for SHIP_OLD. MODE is "valid" or
# "tampered"; "tampered" stores bytes that do not hash to the manifest value.
seed_migrated_baseline() {
  local mode="$1"
  python3 - "$TEST_PROJECT" "$SHIP_OLD" "$mode" <<'PY'
import hashlib
import json
import os
import sys

project, rel, mode = sys.argv[1:4]
memory = os.path.join(project, ".rig", "memory")
metadata_path = os.path.join(memory, ".rig-manifest.json")
with open(metadata_path, encoding="utf-8") as handle:
    document = json.load(handle)
entry = document["entries"][rel]
digest = entry["sha256"]
assert len(digest) == 64, digest
blob_rel = "migration-baselines/" + digest
blob_path = os.path.join(memory, *blob_rel.split("/"))
os.makedirs(os.path.dirname(blob_path), exist_ok=True)
with open(blob_path, "wb") as handle:
    if mode == "tampered":
        handle.write(b"tampered bytes\n")
    else:
        with open(os.path.join(project, rel), "rb") as source:
            handle.write(source.read())
baselines = document.get("migration_baselines")
if not isinstance(baselines, dict):
    baselines = {}
baselines[rel] = {
    "sha256": digest,
    "migration": "0002-fixture-rename",
    "version": "1.33.0",
    "blob": blob_rel,
}
document["migration_baselines"] = baselines
with open(metadata_path, "w", encoding="utf-8") as handle:
    json.dump(document, handle, indent=2, sort_keys=True)
    handle.write("\n")
PY
}

@test "a migrated baseline proves the renamed successor when the resolver is unavailable" {
  install_129
  seed_migrated_baseline valid
  append_marker "$SHIP_OLD" "USER-MIGRATED-RENAME: carry me"

  _run_source v1.33.0 upgrade yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  grep -Fq 'USER-MIGRATED-RENAME: carry me' "$TEST_PROJECT/$SHIP_NEW" || {
    echo "$output" | tail -40; return 1; }
  grep -Fq 'USER-MIGRATED-RENAME: carry me' "$TEST_PROJECT/$SHIP_OLD"
  [[ "$output" == *"Carried customization from $SHIP_OLD into $SHIP_NEW"* ]] || {
    echo "$output" | tail -40; return 1; }
  [[ "$output" == *"Carried forward from renamed paths: 1"* ]] || {
    echo "$output" | tail -40; return 1; }
}

@test "a tampered migrated baseline falls back to the resolver instead of proving a successor" {
  install_129
  seed_migrated_baseline tampered
  append_marker "$SHIP_OLD" "USER-TAMPERED-RENAME: do not guess"

  _run_source v1.33.0 upgrade yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  # The resolver is unavailable in this fixture, so the untrusted record must
  # not produce a successor: the old customization stays on the old path and
  # is never written to the new one.
  grep -Fq 'USER-TAMPERED-RENAME: do not guess' "$TEST_PROJECT/$SHIP_OLD"
  if grep -Fq 'USER-TAMPERED-RENAME: do not guess' "$TEST_PROJECT/$SHIP_NEW"; then
    echo "$output" | tail -40; return 1
  fi
  [[ "$output" == *"no provable successor"* ]] || {
    echo "$output" | tail -40; return 1; }
  [[ "$output" == *"Skipped customized: 1"* ]] || {
    echo "$output" | tail -40; return 1; }
}

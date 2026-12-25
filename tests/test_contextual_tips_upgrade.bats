#!/usr/bin/env bats
#
# tests/test_contextual_tips_upgrade.bats — issue #1180
#
# The contextual-tip catalog has its own upgrade path because older releases
# recorded it as a user-owned file. A catalog whose bytes already match the
# incoming template is not a customization: it must converge and promote its
# manifest record to owner=rig with the current baseline, without writing a
# .rig-new sidecar or failing the run. Content that genuinely differs must
# still be preserved.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"
TEMPLATE="$REPO_ROOT/templates/project/.rig/contextual-tips.sh"

setup() {
  TEMP_DIR="$(mktemp -d)"
  TEST_PROJECT="$TEMP_DIR/project"
  mkdir -p "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email test@test.com
  git -C "$TEST_PROJECT" config user.name Test
}

teardown() { rm -rf "$TEMP_DIR"; }

run_installer() {
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name TestProject \
    --tracking repo \
    --project-agent claude \
    "$@"
}

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

set_metadata_field() {
  local metadata="$1" rel="$2" field="$3" value="$4"
  python3 - "$metadata" "$rel" "$field" "$value" <<'PY'
import json, sys
metadata, rel, field, value = sys.argv[1:]
data = json.load(open(metadata, encoding="utf-8"))
data["entries"][rel][field] = value
json.dump(data, open(metadata, "w", encoding="utf-8"), indent=2, sort_keys=True)
PY
}

assert_manifest_entry() {
  local manifest="$1" metadata="$2" expected_hash="$3"
  grep -qF "  .rig/contextual-tips.sh" "$manifest" || return 1
  [ "$(grep "  .rig/contextual-tips.sh\$" "$manifest" | awk '{print $1}' | head -1)" = "$expected_hash" ] || return 1
  python3 - "$metadata" "$expected_hash" "$(cat "$REPO_ROOT/VERSION")" <<'PY'
import json, sys
metadata, expected_hash, version = sys.argv[1:]
entry = json.load(open(metadata, encoding="utf-8"))["entries"][".rig/contextual-tips.sh"]
assert entry.get("owner") == "rig", entry
assert entry.get("sha256") == expected_hash, entry
assert entry.get("installer_version") == version, entry
assert entry.get("base_revision") == version, entry
PY
}

@test "#1180: byte-identical catalog with owner=user baseline promotes to owner=rig and exits 0" {
  run_installer --strategy merge
  [ "$status" -eq 0 ]
  local manifest="$TEST_PROJECT/.rig/memory/.rig-manifest"
  local metadata="$manifest.json"
  local template_hash
  template_hash="$(sha256 "$TEMPLATE")"
  [ "$(sha256 "$TEST_PROJECT/.rig/contextual-tips.sh")" = "$template_hash" ]
  set_metadata_field "$metadata" ".rig/contextual-tips.sh" owner user

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" != *"Preserved customized or unproven tip catalog"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  [ ! -e "$TEST_PROJECT/.rig/contextual-tips.sh.rig-new" ]
  cmp "$TEST_PROJECT/.rig/contextual-tips.sh" "$TEMPLATE"
  assert_manifest_entry "$manifest" "$metadata" "$template_hash"

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Up to date: .rig/contextual-tips.sh"* ]] || return 1
  [[ "$output" != *"Preserved customized or unproven tip catalog"* ]] || return 1
  [ ! -e "$TEST_PROJECT/.rig/contextual-tips.sh.rig-new" ]
  assert_manifest_entry "$manifest" "$metadata" "$template_hash"
}

@test "#1180: byte-identical catalog with no manifest entry is promoted to owner=rig" {
  run_installer --strategy merge
  [ "$status" -eq 0 ]
  local manifest="$TEST_PROJECT/.rig/memory/.rig-manifest"
  local metadata="$manifest.json"
  local template_hash
  template_hash="$(sha256 "$TEMPLATE")"
  python3 - "$manifest" "$metadata" <<'PY'
import json, sys
manifest, metadata = sys.argv[1:]
lines = [line for line in open(manifest, encoding="utf-8").read().splitlines()
         if line.split(None, 1)[-1:] != [".rig/contextual-tips.sh"]]
open(manifest, "w", encoding="utf-8").write("\n".join(lines) + "\n")
data = json.load(open(metadata, encoding="utf-8"))
data["entries"].pop(".rig/contextual-tips.sh", None)
json.dump(data, open(metadata, "w", encoding="utf-8"), indent=2, sort_keys=True)
PY
  [ "$(sha256 "$TEST_PROJECT/.rig/contextual-tips.sh")" = "$template_hash" ]

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" != *"Preserved customized or unproven tip catalog"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  [ ! -e "$TEST_PROJECT/.rig/contextual-tips.sh.rig-new" ]
  cmp "$TEST_PROJECT/.rig/contextual-tips.sh" "$TEMPLATE"
  assert_manifest_entry "$manifest" "$metadata" "$template_hash"
}

@test "#1180: differing customized catalog is still preserved with a sidecar" {
  run_installer --strategy merge
  [ "$status" -eq 0 ]
  local manifest="$TEST_PROJECT/.rig/memory/.rig-manifest"
  local metadata="$manifest.json"
  local template_hash
  template_hash="$(sha256 "$TEMPLATE")"
  printf '\n# local customization\n' >> "$TEST_PROJECT/.rig/contextual-tips.sh"
  set_metadata_field "$metadata" ".rig/contextual-tips.sh" owner user

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Preserved customized or unproven tip catalog"* ]] || return 1
  grep -Fq '# local customization' "$TEST_PROJECT/.rig/contextual-tips.sh"
  cmp "$TEST_PROJECT/.rig/contextual-tips.sh.rig-new" "$TEMPLATE"
  [ "$(grep "  .rig/contextual-tips.sh\$" "$manifest" | awk '{print $1}' | head -1)" = "$template_hash" ]
  python3 - "$metadata" <<'PY'
import json, sys
entry = json.load(open(sys.argv[1], encoding="utf-8"))["entries"][".rig/contextual-tips.sh"]
assert entry.get("owner") == "user", entry
PY
}

@test "#1180: agent-plan on an exact byte-identical catalog writes nothing and exits 0" {
  run_installer --strategy merge
  [ "$status" -eq 0 ]
  local manifest="$TEST_PROJECT/.rig/memory/.rig-manifest"
  local metadata="$manifest.json"
  set_metadata_field "$metadata" ".rig/contextual-tips.sh" owner user
  local before_manifest before_metadata before_catalog
  before_manifest="$(sha256 "$manifest")"
  before_metadata="$(sha256 "$metadata")"
  before_catalog="$(sha256 "$TEST_PROJECT/.rig/contextual-tips.sh")"

  run_installer --strategy agent-plan
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | python3 -c '
import json, sys
lines = [line for line in sys.stdin.read().splitlines() if line.strip()]
assert len(lines) == 1, lines
doc = json.loads(lines[0])
assert doc["status"] == "success", doc
'
  [ "$(sha256 "$manifest")" = "$before_manifest" ]
  [ "$(sha256 "$metadata")" = "$before_metadata" ]
  [ "$(sha256 "$TEST_PROJECT/.rig/contextual-tips.sh")" = "$before_catalog" ]
  [ ! -e "$TEST_PROJECT/.rig/contextual-tips.sh.rig-new" ]

  run_installer --strategy agent-upgrade
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.rig/contextual-tips.sh.rig-new" ]
  assert_manifest_entry "$manifest" "$metadata" "$(sha256 "$TEMPLATE")"
}

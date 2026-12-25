#!/usr/bin/env bats
#
# tests/test_stale_manifest_layouts.bats — issue #444, lane 444-E
#
# Before this lane, report_stale_manifest_entries() only ran for repo/local
# tracking (install.sh gated the call on
# `[[ "$RIG_TRACKING" == repo || "$RIG_TRACKING" == local ]]`). External and
# stealth projects — whose manifest mixes $TARGET-rooted paths with
# ".rig/…"-rooted paths that actually live under the external .rig/ dir —
# got no stale-manifest audit at all
# (docs/FULL_SCOPE_REVIEW_SYNTHESIS_444.md finding F-005).
#
# It also only ever reported "gone" (os.path.lexists() false) as stale, so a
# tracked path that turned into a directory, a dangling symlink, or an
# unexpected symlink looked clean and was never surfaced for review.
#
# These tests prove: the audit now fires for stealth and external tracking
# using both roots correctly, --repair-stale removes genuinely missing
# entries, and wrong-type/symlink entries are always reported and never
# silently repaired.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEMP_DIR="$(mktemp -d)"
  TEST_PROJECT="$TEMP_DIR/project"
  RIG_EXT="$TEMP_DIR/rig-external"
  mkdir -p "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email test@test.com
  git -C "$TEST_PROJECT" config user.name Test
}

teardown() { rm -rf "$TEMP_DIR"; }

# Inject a manifest entry (both the flat and JSON forms) for a path that will
# never be recreated by the ordinary template-copy step, so it stays stale
# long enough for the audit to see it. A real "renamed/removed Rig artifact"
# looks exactly like this: tracked, but no longer shipped in templates/.
file_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

inject_stale_entry() {
  local manifest_json="$1" rel="$2" owner="${3:-rig}" source="${4:-claude-native}"
  python3 -c "
import json
p = '$manifest_json'
d = json.load(open(p))
d['entries']['$rel'] = {
    'sha256': 'deadbeef', 'owner': '$owner', 'source': '$source',
    'type': 'file', 'mode': '644', 'installer_version': '0.0.1',
}
json.dump(d, open(p, 'w'), indent=2, sort_keys=True)
"
  printf 'deadbeef  %s\n' "$rel" >> "${manifest_json%.json}"
}

@test "stale-manifest audit fires for stealth tracking (both roots)" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$RIG_EXT" --strategy upgrade
  [ "$status" -eq 0 ]

  local manifest_json="$RIG_EXT/memory/.rig-manifest.json"
  # A $TARGET-rooted rel (ordinary project file) and a ".rig/"-rooted rel
  # (lives under $RIG_EXT with the ".rig/" prefix stripped) must both resolve.
  inject_stale_entry "$manifest_json" ".claude/commands/RETIRED_COMMAND.md"
  inject_stale_entry "$manifest_json" ".rig/rules/RETIRED_RULE.md" user shared-rig

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$RIG_EXT" --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stale/missing tracked artifacts: 2"* ]] || return 1
  [[ "$output" == *"project:missing:.claude/commands/RETIRED_COMMAND.md"* ]] || return 1
  [[ "$output" == *"project:missing:.rig/rules/RETIRED_RULE.md"* ]] || return 1
}

@test "stale-manifest audit fires for external tracking (both roots)" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking external --rig-dir "$RIG_EXT" --strategy upgrade
  [ "$status" -eq 0 ]

  local manifest_json="$RIG_EXT/memory/.rig-manifest.json"
  inject_stale_entry "$manifest_json" ".claude/commands/RETIRED_COMMAND.md"
  inject_stale_entry "$manifest_json" ".rig/rules/RETIRED_RULE.md" user shared-rig

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking external --rig-dir "$RIG_EXT" --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stale/missing tracked artifacts: 2"* ]] || return 1
}

@test "--repair-stale removes a genuinely missing stealth manifest entry" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$RIG_EXT" --strategy upgrade
  [ "$status" -eq 0 ]

  local manifest_json="$RIG_EXT/memory/.rig-manifest.json"
  inject_stale_entry "$manifest_json" ".rig/rules/RETIRED_RULE.md" user shared-rig

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$RIG_EXT" --repair-stale
  [ "$status" -eq 0 ]
  [[ "$output" == *"Repaired stale manifest entry: project:.rig/rules/RETIRED_RULE.md"* ]] || return 1
  if grep -qF '.rig/rules/RETIRED_RULE.md' "$RIG_EXT/memory/.rig-manifest"; then return 1; fi
  run python3 -c "
import json
d = json.load(open('$manifest_json'))
raise SystemExit(1 if '.rig/rules/RETIRED_RULE.md' in d['entries'] else 0)
"
  [ "$status" -eq 0 ]
}

@test "a tracked file replaced by a directory is reported as wrong-type, never silently changed" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  rm -f "$TEST_PROJECT/.claude/commands/rig-status.md"
  mkdir -p "$TEST_PROJECT/.claude/commands/rig-status.md"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"wrong-type"*".claude/commands/rig-status.md"* ]] || return 1
  [ -d "$TEST_PROJECT/.claude/commands/rig-status.md" ]

  # --repair-stale must not touch it either — only "missing" is auto-repaired.
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --repair-stale
  [ "$status" -eq 0 ]
  [ -d "$TEST_PROJECT/.claude/commands/rig-status.md" ]
  grep -qF '.claude/commands/rig-status.md' "$TEST_PROJECT/.rig/memory/.rig-manifest"
}

@test "a flat-only missing archived alias is reported stale and --repair-stale removes it" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  local flat="$TEST_PROJECT/.rig/memory/.rig-manifest"
  local metadata="$flat.json"
  local rel=".claude/commands/archived-alias-1180.md"
  mkdir -p "$TEST_PROJECT/.rig/_archive/commands"
  printf '# archived alias\n' > "$TEST_PROJECT/.rig/_archive/commands/alias-1180.md"
  printf 'deadbeefdeadbeef  %s\n' "$rel" >> "$flat"
  local before_count
  before_count="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["entries"]))' "$metadata")"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stale/missing tracked artifacts: 1"* ]] || return 1
  [[ "$output" == *"project:missing:$rel"* ]] || return 1
  grep -qF "  $rel" "$flat"
  python3 - "$metadata" "$rel" <<'PY'
import json, sys
metadata, rel = sys.argv[1:]
assert rel not in json.load(open(metadata, encoding="utf-8"))["entries"]
PY

  run bash -c 'cd "$1" && "$1/bin/rig" doctor --json' _ "$TEST_PROJECT"
  DOCTOR_OUTPUT="$output" ALIAS_REL="$rel" python3 - <<'PY'
import json, os
checks = {c["name"]: c for c in json.loads(os.environ["DOCTOR_OUTPUT"])["checks"]}
rel = os.environ["ALIAS_REL"]
assert checks["stale_manifest_entries"]["state"] == "fail", checks["stale_manifest_entries"]
assert rel in checks["stale_manifest_entries"]["detail"], checks["stale_manifest_entries"]
assert checks["claude_commands"]["state"] == "fail", checks["claude_commands"]
assert rel in checks["claude_commands"]["detail"], checks["claude_commands"]
PY

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --repair-stale
  [ "$status" -eq 0 ]
  [[ "$output" == *"Repaired stale manifest entry: project:$rel"* ]] || return 1
  if grep -qF "  $rel" "$flat"; then return 1; fi
  python3 - "$metadata" "$rel" "$before_count" <<'PY'
import json, sys
metadata, rel, before_count = sys.argv[1:]
entries = json.load(open(metadata, encoding="utf-8"))["entries"]
assert rel not in entries
assert len(entries) == int(before_count), (len(entries), before_count)
PY
  [ -f "$TEST_PROJECT/.rig/_archive/commands/alias-1180.md" ]

  run bash -c 'cd "$1" && "$1/bin/rig" doctor --json' _ "$TEST_PROJECT"
  DOCTOR_OUTPUT="$output" python3 - <<'PY'
import json, os
checks = {c["name"]: c for c in json.loads(os.environ["DOCTOR_OUTPUT"])["checks"]}
assert checks["stale_manifest_entries"]["state"] == "pass", checks["stale_manifest_entries"]
assert checks["claude_commands"]["state"] == "pass", checks["claude_commands"]
PY
}

@test "--repair-stale removes a stale row from both manifest halves and reports it once" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  local flat="$TEST_PROJECT/.rig/memory/.rig-manifest"
  local metadata="$flat.json"
  local rel=".claude/commands/stale-pair-1180.md"
  inject_stale_entry "$metadata" "$rel"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stale/missing tracked artifacts: 1"* ]] || return 1
  [[ "$output" == *"project:missing:$rel"* ]] || return 1

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --repair-stale
  [ "$status" -eq 0 ]
  [[ "$output" == *"Repaired stale manifest entry: project:$rel"* ]] || return 1
  if grep -qF "  $rel" "$flat"; then return 1; fi
  python3 - "$metadata" "$rel" <<'PY'
import json, sys
metadata, rel = sys.argv[1:]
assert rel not in json.load(open(metadata, encoding="utf-8"))["entries"]
PY

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stale/missing tracked artifacts: 0"* ]] || return 1
}

@test "legacy flat-only manifest without a sidecar is audited and repaired safely" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  local flat="$TEST_PROJECT/.rig/memory/.rig-manifest"
  local metadata="$flat.json"
  local user_rel=".rig/legacy-user-note.md"
  local stale_rel=".claude/commands/legacy-missing-1180.md"
  printf 'keep these user bytes\n' > "$TEST_PROJECT/$user_rel"
  printf 'deadbeefdeadbeef  %s\n' "$stale_rel" >> "$flat"
  printf '%s  %s\n' "$(file_sha256 "$TEST_PROJECT/$user_rel")" "$user_rel" >> "$flat"
  rm -f "$metadata"
  [ ! -e "$metadata" ]

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stale/missing tracked artifacts: 1"* ]] || return 1
  [[ "$output" == *"project:missing:$stale_rel"* ]] || return 1
  grep -Fq 'keep these user bytes' "$TEST_PROJECT/$user_rel"
  grep -qF "  $user_rel" "$flat"
  grep -qF "  $stale_rel" "$flat"
  # Normal upgrade bookkeeping writes .rig/VERSION and recreates the sidecar
  # for that entry before the audit; this is why the fixture starts flat-only
  # but does not promise the sidecar stays absent.
  [ -f "$metadata" ]

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --repair-stale
  [ "$status" -eq 0 ]
  [[ "$output" == *"Repaired stale manifest entry: project:$stale_rel"* ]] || return 1
  if grep -qF "  $stale_rel" "$flat"; then return 1; fi
  grep -Fq 'keep these user bytes' "$TEST_PROJECT/$user_rel"
  grep -qF "  $user_rel" "$flat"
  [ -f "$metadata" ]
  python3 - "$metadata" "$stale_rel" <<'PY'
import json, sys
metadata, stale_rel = sys.argv[1:]
data = json.load(open(metadata, encoding="utf-8"))
assert stale_rel not in data["entries"]
assert ".rig/VERSION" in data["entries"]
PY
}

@test "manifest-pair projection ignores unsafe paths" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  local flat="$TEST_PROJECT/.rig/memory/.rig-manifest"
  printf 'deadbeef  ../outside.md\n' >> "$flat"
  printf 'deadbeef  /absolute/outside.md\n' >> "$flat"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --project-agent claude --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stale/missing tracked artifacts: 0"* ]] || return 1
  grep -qF '  ../outside.md' "$flat"
  grep -qF '  /absolute/outside.md' "$flat"
}

@test "a tracked file replaced by a dangling symlink is reported, never silently removed" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  rm -f "$TEST_PROJECT/.claude/commands/rig-session-end.md"
  ln -s "/nonexistent-target-for-444-e" "$TEST_PROJECT/.claude/commands/rig-session-end.md"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"dangling-symlink"*".claude/commands/rig-session-end.md"* ]] || return 1
  [ -L "$TEST_PROJECT/.claude/commands/rig-session-end.md" ]

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --repair-stale
  [ "$status" -eq 0 ]
  [ -L "$TEST_PROJECT/.claude/commands/rig-session-end.md" ]
}

#!/usr/bin/env bats
#
# tests/test_rollback_manifest_ownership.bats — issue #1006.
#
# `rig upgrade rollback` used to resolve targets through a fixed directory
# allowlist, so a file the upgrade itself created in a new directory was
# refused as "not a Rig-managed rollback target". The rule is now ownership:
# the rollback's own metadata snapshot decides. These tests pin that contract,
# including the two ways it must fail closed.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"
PRIOR_RELEASE="v1.35.0"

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

# Seed an install from a released tag, then upgrade with the tree under test so
# there is a real completed-upgrade report and metadata snapshot to inspect.
_upgraded_project() {
  local old="$BATS_TEST_TMPDIR/installer-$PRIOR_RELEASE"
  if [ ! -d "$old" ]; then
    mkdir -p "$old"
    git -C "$REPO_ROOT" archive "$PRIOR_RELEASE" | tar -xf - -C "$old"
  fi
  run bash "$old/install.sh" --project-only --target "$TEST_PROJECT" \
    --project-name Fixture --tracking repo --strategy merge --project-agent claude </dev/null
  [ "$status" -eq 0 ]
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Fixture --tracking repo --strategy upgrade --project-agent claude </dev/null
  [ "$status" -eq 0 ]
}

_latest_report() {
  ls "$TEST_PROJECT/.rig/upgrade-reports/"*.json | tail -1
}

_rollback_id() {
  "$TEST_PROJECT/bin/rig" upgrade rollback --last --dry-run --json 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["rollback_id"])'
}

# Create a file that the report claims the upgrade created, and record its
# ownership in the rollback's own post-run metadata snapshot. `owner` may be
# "rig", "user", or "none" (an entry that omits the field entirely).
_seed_created_change() {
  local rel="$1" owner="$2" source="${3:-project-user}"
  local report snapshot target digest mode
  report="$(_latest_report)"
  snapshot="${report%.json}.metadata"
  target="$TEST_PROJECT/$rel"
  mkdir -p "$(dirname "$target")"
  printf 'fixture content for %s\n' "$rel" > "$target"
  digest="$(python3 - "$target" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
)"
  mode="$(stat -c '%a' "$target" 2>/dev/null || stat -f '%Lp' "$target")"

  python3 - "$report" "$snapshot" "$TEST_PROJECT" "$rel" "$owner" "$source" "$digest" "$mode" <<'PY'
import json, sys

report, snapshot, root, rel, owner, source, digest, mode = sys.argv[1:9]
with open(report) as handle:
    document = json.load(handle)
document["changes"].append({
    "operation": "created",
    "storage_root": root,
    "path": rel,
    "before": {"hash": None, "mode": None, "type": "absent"},
    "after": {"hash": digest, "mode": mode, "type": "file"},
    "absent_before": True,
})
with open(report, "w") as handle:
    json.dump(document, handle, indent=2, sort_keys=True)
    handle.write("\n")

# "absent" models a path the installer wrote but never recorded in the
# manifest at all (the Codex direct-writer config).
if owner == "absent":
    raise SystemExit(0)

after = f"{snapshot}/.rig-manifest.after.json"
with open(after) as handle:
    manifest = json.load(handle)
entry = {
    "sha256": digest,
    "source": source,
    "type": "file",
    "mode": mode,
}
if owner != "none":
    entry["owner"] = owner
manifest["entries"][rel] = entry
with open(after, "w") as handle:
    json.dump(manifest, handle, indent=2, sort_keys=True)
    handle.write("\n")
PY
}

# Deliberately desynchronise the LIVE manifest. A rollback that reads it would
# reach the wrong answer for every test here.
_set_live_manifest_owner() {
  local rel="$1" owner="$2"
  python3 - "$TEST_PROJECT/.rig/memory/.rig-manifest.json" "$rel" "$owner" <<'PY'
import json, sys

path, rel, owner = sys.argv[1:4]
with open(path) as handle:
    manifest = json.load(handle)
manifest.setdefault("entries", {}).setdefault(rel, {})
manifest["entries"][rel]["owner"] = owner
with open(path, "w") as handle:
    json.dump(manifest, handle, indent=2, sort_keys=True)
    handle.write("\n")
PY
}

@test "rollback: a Rig-owned file in a brand-new directory is deleted and exits 0" {
  _upgraded_project
  local rel=".github/ISSUE_TEMPLATE/fixture.md" id
  _seed_created_change "$rel" rig
  # The snapshot, not the live manifest, is the authority.
  _set_live_manifest_owner "$rel" user

  id="$(_rollback_id)"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --dry-run --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["refused"] == [], d["refused"]
assert ".github/ISSUE_TEMPLATE/fixture.md" in [p["path"] for p in d["would_delete"]], d
'

  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --confirm "$id" --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is True, d
assert d["refused"] == [], d["refused"]
'
  [ ! -e "$TEST_PROJECT/$rel" ]
}

@test "rollback: a user-owned bin script is refused and --confirm leaves it alone" {
  _upgraded_project
  local rel="bin/user-owned.sh" id
  _seed_created_change "$rel" user
  # Even a live manifest entry claiming Rig ownership cannot widen the surface.
  _set_live_manifest_owner "$rel" rig

  id="$(_rollback_id)"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --confirm "$id" --json
  [ "$status" -eq 3 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is False, d
match = [r for r in d["refused"] if r["path"] == "bin/user-owned.sh"]
assert match, d["refused"]
assert match[0]["reason"] == "path is recorded as user-owned", match
'
  [ -f "$TEST_PROJECT/$rel" ]
  [ "$(cat "$TEST_PROJECT/$rel")" = "fixture content for $rel" ]
}

@test "rollback: an installer-written Codex config is managed even when untracked" {
  _upgraded_project
  local rel=".codex/config.toml" id
  # The real Codex direct-writer upgrade creates this file without a manifest
  # entry: no owner and no source to consult. It is installer bookkeeping, not
  # a user artifact, so rollback must still be able to remove it.
  _seed_created_change "$rel" absent

  id="$(_rollback_id)"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --confirm "$id" --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is True, d
assert d["refused"] == [], d["refused"]
'
  [ ! -e "$TEST_PROJECT/$rel" ]
}

@test "rollback: a Rig-writer source marker manages an entry with no owner" {
  _upgraded_project
  local rel="bin/generated-codex.sh" id
  # Legacy/hand-edited metadata can omit owner while still naming the writer.
  _seed_created_change "$rel" none codex-native
  _set_live_manifest_owner "$rel" user

  id="$(_rollback_id)"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --confirm "$id" --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is True, d
assert d["refused"] == [], d["refused"]
'
  [ ! -e "$TEST_PROJECT/$rel" ]
}

@test "rollback: a snapshot entry without an owner fails closed" {
  _upgraded_project
  local rel="bin/no-owner.sh" id
  _seed_created_change "$rel" none
  _set_live_manifest_owner "$rel" rig

  id="$(_rollback_id)"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --confirm "$id" --json
  [ "$status" -eq 3 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is False, d
match = [r for r in d["refused"] if r["path"] == "bin/no-owner.sh"]
assert match, d["refused"]
assert match[0]["reason"] == "path is not a Rig-managed rollback target", match
'
  [ -f "$TEST_PROJECT/$rel" ]
}

#!/usr/bin/env bats
#
# tests/test_rollback_manifest_ownership.bats — issue #1006.
#
# `rig upgrade rollback` used to resolve targets through a fixed directory
# allowlist, so a file the upgrade itself created in a new directory was
# refused as "not a Rig-managed rollback target". The rule is now ownership:
# the rollback's own metadata snapshot decides. These tests pin that contract,
# including the two ways it must fail closed.
#
# Issue #1015 adds one narrow exception: a user-owned path the upgrade CREATED
# and the user has not edited is deleted (it holds no user content). A modified
# user-owned path, or one the pre-run snapshot already listed, is still refused.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

# Shared install fixtures (#1077). Every test needs the same released-tag seed
# plus the tree under test's upgrade — two full installer runs — so that state
# is built once per file and each test restores a copy at the same absolute
# path, keeping the absolute paths the upgrade recorded in its reports valid.
# shellcheck source=tests/lib/rig_install_fixture.bash
source "$REPO_ROOT/tests/lib/rig_install_fixture.bash"

setup_file() {
  export HOME="$BATS_FILE_TMPDIR/home"
  mkdir -p "$HOME"
  local old
  old="$(rig_fixture_release_tree "$REPO_ROOT")/install.sh"
  rig_fixture_init_project "$BATS_FILE_TMPDIR/project"
  rig_fixture_seed_install "$old" "$BATS_FILE_TMPDIR/project"
  # The #977 test upgrades the released seed with its own fixture installer, so
  # the seed state is snapshotted before the tree under test upgrades it.
  rig_fixture_snapshot "$BATS_FILE_TMPDIR/project" "$BATS_FILE_TMPDIR/seeded"
  rig_fixture_upgrade "$INSTALLER" "$BATS_FILE_TMPDIR/project"
  rig_fixture_snapshot "$BATS_FILE_TMPDIR/project" "$BATS_FILE_TMPDIR/upgraded"
}

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  TEST_PROJECT="$BATS_FILE_TMPDIR/project"
  rig_fixture_restore "$BATS_FILE_TMPDIR/upgraded" "$TEST_PROJECT"
}

# Seed an install from a released tag, then upgrade with the tree under test so
# there is a real completed-upgrade report and metadata snapshot to inspect.
# An alternate installer tree may be supplied (the #977 fixture ships a new
# user-owned template the released tree does not have).
_upgraded_project() {
  local installer="${1:-$INSTALLER}"
  rig_fixture_restore "$BATS_FILE_TMPDIR/seeded" "$TEST_PROJECT"
  rig_fixture_upgrade "$installer" "$TEST_PROJECT"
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

# Record REL in the PRE-run snapshot too, modelling a user file that existed
# before this upgrade. A report claiming `created` for such a path must never
# delete it.
_seed_pre_run_entry() {
  local rel="$1" owner="${2:-user}"
  local report snapshot target digest mode
  report="$(_latest_report)"
  snapshot="${report%.json}.metadata"
  target="$TEST_PROJECT/$rel"
  digest="$(python3 - "$target" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
)"
  mode="$(stat -c '%a' "$target" 2>/dev/null || stat -f '%Lp' "$target")"
  python3 - "$snapshot/.rig-manifest.json" "$rel" "$owner" "$digest" "$mode" <<'PY'
import json, sys

path, rel, owner, digest, mode = sys.argv[1:6]
with open(path) as handle:
    manifest = json.load(handle)
manifest["entries"][rel] = {
    "sha256": digest,
    "owner": owner,
    "source": "project-user",
    "type": "file",
    "mode": mode,
}
with open(path, "w") as handle:
    json.dump(manifest, handle, indent=2, sort_keys=True)
    handle.write("\n")
PY
}

# Model a user-owned file the upgrade MODIFIED: current content differs from a
# backups/ copy of the pre-upgrade bytes, and the report records both states.
# Rollback must keep refusing this — only actually-created files change.
_seed_modified_change() {
  local rel="$1" owner="$2"
  local report snapshot target backup digest mode before_hash id
  report="$(_latest_report)"
  snapshot="${report%.json}.metadata"
  target="$TEST_PROJECT/$rel"
  mkdir -p "$(dirname "$target")"
  printf 'post-upgrade body for %s\n' "$rel" > "$target"
  digest="$(python3 - "$target" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
)"
  mode="$(stat -c '%a' "$target" 2>/dev/null || stat -f '%Lp' "$target")"
  id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["rollback_id"])' "$report")"
  backup="$TEST_PROJECT/.rig-backup/$id/$rel"
  mkdir -p "$(dirname "$backup")"
  printf 'pre-upgrade body for %s\n' "$rel" > "$backup"
  before_hash="$(python3 - "$backup" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
)"

  python3 - "$report" "$snapshot" "$TEST_PROJECT" "$rel" "$owner" "$digest" \
    "$mode" "$backup" "$before_hash" <<'PY'
import json, sys

(report, snapshot, root, rel, owner, digest, mode, backup,
 before_hash) = sys.argv[1:10]
with open(report) as handle:
    document = json.load(handle)
document["changes"].append({
    "operation": "modified",
    "storage_root": root,
    "path": rel,
    "before": {"hash": before_hash, "mode": mode, "type": "file"},
    "after": {"hash": digest, "mode": mode, "type": "file"},
    "backup_path": backup,
})
with open(report, "w") as handle:
    json.dump(document, handle, indent=2, sort_keys=True)
    handle.write("\n")

after = f"{snapshot}/.rig-manifest.after.json"
with open(after) as handle:
    manifest = json.load(handle)
manifest["entries"][rel] = {
    "sha256": digest,
    "owner": owner,
    "source": "project-user",
    "type": "file",
    "mode": mode,
}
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

@test "rollback: a created user-owned file the upgrade left untouched is deleted (#1015)" {
  local rel=".github/ISSUE_TEMPLATE/fixture.md" id
  # The installer created it in its own run and recorded owner: user because
  # issue templates are structurally user-owned. Nothing user-authored is in
  # it, so undoing the upgrade must remove it.
  _seed_created_change "$rel" user
  # Even a live manifest entry claiming Rig ownership is irrelevant here.
  _set_live_manifest_owner "$rel" rig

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

@test "rollback: a created user-owned file edited after the upgrade is refused (#1015)" {
  local rel=".github/ISSUE_TEMPLATE/fixture.md" id
  _seed_created_change "$rel" user
  printf '\nlocal edit after the upgrade\n' >> "$TEST_PROJECT/$rel"

  id="$(_rollback_id)"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --confirm "$id" --json
  [ "$status" -eq 3 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is False, d
match = [r for r in d["refused"] if r["path"] == ".github/ISSUE_TEMPLATE/fixture.md"]
assert match, d["refused"]
assert match[0]["reason"] == "edited since the upgrade", match
'
  [ -f "$TEST_PROJECT/$rel" ]
  grep -q "local edit after the upgrade" "$TEST_PROJECT/$rel"
}

@test "rollback: a modified user-owned file keeps today's refusal (#1015)" {
  local rel="docs/user-notes.md" id
  _seed_modified_change "$rel" user

  id="$(_rollback_id)"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --confirm "$id" --json
  [ "$status" -eq 3 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is False, d
match = [r for r in d["refused"] if r["path"] == "docs/user-notes.md"]
assert match, d["refused"]
assert match[0]["reason"] == "path is recorded as user-owned", match
'
  [ "$(cat "$TEST_PROJECT/$rel")" = "post-upgrade body for $rel" ]
}

@test "rollback: a user file that predates the upgrade is never touched (#1015)" {
  local rel="bin/user-owned.sh" id
  # A report claiming `created` for a path the pre-run snapshot already lists
  # is not a creation this upgrade made. Explicit owner: user still refuses.
  _seed_created_change "$rel" user
  _seed_pre_run_entry "$rel" user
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

@test "rollback: missing or corrupt pre-run manifest cannot authorize created user-file deletion (#1008)" {
  local rel="bin/user-owned.sh" report snapshot id
  _seed_created_change "$rel" user
  _set_live_manifest_owner "$rel" rig
  report="$(_latest_report)"
  snapshot="${report%.json}.metadata/.rig-manifest.json"
  id="$(_rollback_id)"

  printf '{corrupt\n' > "$snapshot"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --dry-run --json
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/$rel" ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert any(r["path"] == "bin/user-owned.sh" for r in d["refused"]), d
'

  printf '{"schema_version":1,"entries":{"bin/user-owned.sh":"invalid"}}\n' > "$snapshot"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --dry-run --json
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/$rel" ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert any(r["path"] == "bin/user-owned.sh" for r in d["refused"]), d
'

  rm "$snapshot"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --confirm "$id" --json
  [ "$status" -eq 3 ]
  [ -f "$TEST_PROJECT/$rel" ]
}

@test "rollback: a user file outside the metadata snapshot is never touched (#1015)" {
  local rel="docs/preexisting-notes.md" id
  # Nothing in either snapshot mentions it, so there is no proof the upgrade
  # created it. A report alone must not widen the rollback surface.
  _seed_created_change "$rel" absent
  mkdir -p "$TEST_PROJECT/docs"
  printf 'user notes written before the upgrade\n' > "$TEST_PROJECT/$rel"

  id="$(_rollback_id)"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --confirm "$id" --json
  [ "$status" -eq 3 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is False, d
match = [r for r in d["refused"] if r["path"] == "docs/preexisting-notes.md"]
assert match, d["refused"]
assert match[0]["reason"] == "path is not a Rig-managed rollback target", match
'
  [ "$(cat "$TEST_PROJECT/$rel")" = "user notes written before the upgrade" ]
}

@test "rollback: an upgrade that ships a new user-owned issue template can be undone (#977 fixture)" {
  # The real #977 shape: a tree that ships one brand-new issue template. The
  # released installer has no such file, so the upgrade creates it and records
  # owner: user. Reproduce that tree instead of seeding a report.
  local fixture="$BATS_TEST_TMPDIR/fixture-installer"
  local rel=".github/ISSUE_TEMPLATE/provider-spike.md"
  mkdir -p "$fixture"
  cp "$REPO_ROOT/install.sh" "$REPO_ROOT/VERSION" "$fixture/"
  cp -R "$REPO_ROOT/templates" "$REPO_ROOT/installer" "$fixture/"
  mkdir -p "$fixture/templates/project/.github/ISSUE_TEMPLATE"
  cat > "$fixture/templates/project/$rel" <<'TEMPLATE'
---
name: Provider spike
about: One provider finding per issue
---

Provider evidence goes here.
TEMPLATE

  _upgraded_project "$fixture/install.sh"
  [ -f "$TEST_PROJECT/$rel" ]

  # The upgrade report recorded it as created, and the post-run snapshot as
  # user-owned: exactly the pair that used to make rollback refuse.
  python3 - "$(_latest_report)" "$rel" <<'PY'
import json, sys

report, rel = sys.argv[1:3]
document = json.load(open(report))
created = [c for c in document["changes"]
           if c["path"] == rel and c["operation"] == "created"]
assert created, [c for c in document["changes"] if c["path"] == rel]
snapshot = report[:-len(".json")] + ".metadata/.rig-manifest.after.json"
entry = json.load(open(snapshot))["entries"][rel]
assert entry["owner"] == "user", entry
PY

  local id
  id="$(_rollback_id)"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$id" --dry-run --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["refused"] == [], d["refused"]
assert ".github/ISSUE_TEMPLATE/provider-spike.md" in [p["path"] for p in d["would_delete"]], d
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

@test "rollback: an installer-written Codex config is managed even when untracked" {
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

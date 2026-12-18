#!/usr/bin/env bats
#
# tests/test_doctor_customization_drift.bats — issue #1009.
#
# The upgrade records the rendered template as the manifest baseline, so a
# legitimately customized file never matches it. Doctor must tell that
# intentional state apart from a file edited outside the installer. An upgrade
# that preserves a customization now records the on-disk hash and mode beside
# the baseline; these three outcomes are the contract.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

# Shared install fixtures (#1077). The released-tag seed install costs the same
# in all three tests, so it runs once per file and every test restores a copy of
# that exact state at the same absolute path.
# shellcheck source=tests/lib/rig_install_fixture.bash
source "$REPO_ROOT/tests/lib/rig_install_fixture.bash"

setup_file() {
  export HOME="$BATS_FILE_TMPDIR/home"
  mkdir -p "$HOME"
  local old
  old="$(rig_fixture_release_tree "$REPO_ROOT")/install.sh"
  rig_fixture_init_project "$BATS_FILE_TMPDIR/project"
  rig_fixture_seed_install "$old" "$BATS_FILE_TMPDIR/project"
  rig_fixture_snapshot "$BATS_FILE_TMPDIR/project" "$BATS_FILE_TMPDIR/seeded"
}

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  # Same path the snapshot was installed at: the upgrade records absolute paths
  # in the manifest and reports, and doctor resolves them against this project.
  TEST_PROJECT="$BATS_FILE_TMPDIR/project"
  rig_fixture_restore "$BATS_FILE_TMPDIR/seeded" "$TEST_PROJECT"
}

_upgrade() {
  rig_fixture_upgrade "$INSTALLER" "$TEST_PROJECT"
}

_customize() {
  local rel="$1"
  printf '\n<!-- local customization: %s -->\n' "$rel" >> "$TEST_PROJECT/$rel"
}

_file_hash() {
  python3 - "$1" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
}

_doctor_check() {
  "$TEST_PROJECT/bin/rig" doctor --json 2>/dev/null \
    | python3 -c '
import json, sys
d = json.load(sys.stdin)
print(json.dumps(next(x for x in d["checks"] if x["name"] == "manifest_mode_hash")))
'
}

@test "doctor: a converged customization is advisory, not manifest drift" {
  local rel=".claude/commands/rig-help.md"
  _customize "$rel"
  _upgrade

  local check
  check="$(_doctor_check)"
  printf '%s' "$check" | python3 -c '
import json, sys
c = json.load(sys.stdin)
assert c["ok"] is True, c
assert c["state"] == "advisory", c
assert "customized" in c["detail"], c
assert ".claude/commands/rig-help.md" in c["detail"], c
'

  # The baseline stays the template; the preserved on-disk content is what
  # makes this a customization rather than drift.
  python3 - "$TEST_PROJECT" <<'PY'
import hashlib, json, sys
root = sys.argv[1]
rel = ".claude/commands/rig-help.md"
entry = json.load(open(f"{root}/.rig/memory/.rig-manifest.json"))["entries"][rel]
actual = hashlib.sha256(open(f"{root}/{rel}", "rb").read()).hexdigest()
assert entry["owner"] == "rig", entry
assert entry["sha256"] != actual, entry
assert entry["local_sha256"] == actual, entry
PY
}

@test "doctor: a customization the upgrade did not change stays advisory" {
  local rel=".claude/commands/rig-audit-claims.md" before after
  _customize "$rel"
  before="$(_file_hash "$TEST_PROJECT/$rel")"
  _upgrade
  after="$(_file_hash "$TEST_PROJECT/$rel")"
  # "Untouched" is literal: the upgrade preserved these exact bytes.
  [ "$before" = "$after" ]

  local check
  check="$(_doctor_check)"
  printf '%s' "$check" | python3 -c '
import json, sys
c = json.load(sys.stdin)
assert c["ok"] is True, c
assert c["state"] == "advisory", c
assert "customized" in c["detail"], c
assert ".claude/commands/rig-audit-claims.md" in c["detail"], c
'
}

@test "doctor: a file edited outside the installer is still drift" {
  local rel=".claude/commands/rig-audit-claims.md"
  _upgrade
  printf '\n<!-- hand edit after the upgrade -->\n' >> "$TEST_PROJECT/$rel"

  local check
  check="$(_doctor_check)"
  printf '%s' "$check" | python3 -c '
import json, sys
c = json.load(sys.stdin)
assert c["ok"] is False, c
assert c["state"] == "fail", c
assert "hash mismatch" in c["detail"], c
assert ".claude/commands/rig-audit-claims.md" in c["detail"], c
'

  # The upgrade did not preserve a customization here, so no local marker may
  # exist to excuse the hand edit.
  python3 - "$TEST_PROJECT" <<'PY'
import json, sys
root = sys.argv[1]
entry = json.load(open(f"{root}/.rig/memory/.rig-manifest.json"))["entries"][".claude/commands/rig-audit-claims.md"]
assert not entry.get("local_sha256"), entry
PY
}

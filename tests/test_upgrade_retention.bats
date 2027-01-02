#!/usr/bin/env bats
#
# tests/test_upgrade_retention.bats — Upgrade state retention (issue #928).
#
# Run with: bats tests/test_upgrade_retention.bats
#
# Reports and per-file backups accumulate on every upgrade. Retention is
# opt-in and non-destructive: a dry run is the default, and a confirmed prune
# moves state into <base>/.rig-backup/.quarantine/<stamp>/ instead of deleting
# it. The refusals matter more than the happy path — a prune that removes
# recovery evidence is worse than no prune at all, so every exemption the
# design names is asserted here against a tree seeded to look prunable.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

setup() {
  CASE_DIR="$BATS_TEST_TMPDIR/project"
  mkdir -p "$CASE_DIR/bin" "$CASE_DIR/.rig/upgrade-reports" "$CASE_DIR/.rig-backup"
  cp "$REPO_ROOT/templates/project/bin/rig" "$CASE_DIR/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  chmod +x "$CASE_DIR/bin/rig"
  # The plan reports realpaths; on macOS $TMPDIR is a /var -> /private/var
  # symlink, so assertions must compare against the resolved path.
  CASE_REAL="$(cd "$CASE_DIR" && pwd -P)"
  git -C "$CASE_DIR" init -q
  git -C "$CASE_DIR" config user.email "test@example.com"
  git -C "$CASE_DIR" config user.name "Test"
  unset CLAUDE_CONFIG_DIR
}

rig() {
  run "$CASE_DIR/bin/rig" "$@"
}

# A Rig-shaped id: <YYYYmmdd_HHMMSS>_<pid>, exactly as install.sh names a
# report and a finalized transaction directory.
_id() {
  python3 -c '
import sys, time
stamp = time.strftime("%Y%m%d_%H%M%S", time.localtime(time.time() - int(sys.argv[1]) * 86400))
print("%s_%s" % (stamp, sys.argv[2]))
' "$1" "$2"
}

# One report id for a given age/pid, without a timing drift between calls.
_seed_report_id() {
  _id "$1" "$2"
}

_touch_age() {
  python3 -c '
import os, sys, time
stamp = time.time() - float(sys.argv[2]) * 86400
os.utime(sys.argv[1], (stamp, stamp))
' "$1" "$2"
}

_seed_report() {
  local id="$1" days="$2" reports="$CASE_DIR/.rig/upgrade-reports"
  printf '{"schema_version":1,"rollback_id":"%s","changes":[],"backup_root":"%s"}\n' \
    "$id" "$CASE_DIR" > "$reports/$id.json"
  mkdir -p "$reports/$id.metadata"
  printf '{"schema_version":1,"entries":{}}\n' > "$reports/$id.metadata/.rig-manifest.json"
  _touch_age "$reports/$id.json" "$days"
  _touch_age "$reports/$id.metadata" "$days"
}

# Seed one machine-level global report under a throwaway HOME, in the shape
# install.sh write_global_upgrade_report() writes (#721): layer global, both
# roots named at the envelope, and changes carrying backup paths.
_seed_global_report() {
  local id="$1" days="$2" home="$3"
  local reports="$home/.rig/upgrade-reports"
  mkdir -p "$reports/$id.metadata"
  python3 - "$reports/$id.json" "$id" "$home" <<'PY'
import json, os, sys
path, report_id, home = sys.argv[1:4]
document = {
    "schema": "https://the-rig.dev/schemas/upgrade-report/v1",
    "schema_version": 1,
    "layer": "global",
    "rollback_id": report_id,
    "mode": "upgrade",
    "status": "success",
    "version": {"before": "1.0.0", "after": "1.1.0"},
    "roots": {"claude": {"path": os.path.join(home, ".claude")},
              "codex": {"path": os.path.join(home, ".agents")}},
    "metadata": {"snapshot_dir": path[:-len(".json")] + ".metadata"},
    "changes": [{"operation": "modified", "provider_root": "claude",
                 "path": "skills/example/SKILL.md",
                 "backup_path": os.path.join(home, ".rig-backup", report_id,
                                             "skills/example/SKILL.md")}],
}
with open(path, "w") as handle:
    json.dump(document, handle, sort_keys=True)
    handle.write("\n")
PY
  printf '{"schema_version":1,"entries":{}}\n' > "$reports/$id.metadata/.rig-global-manifest.json"
  _touch_age "$reports/$id.json" "$days"
  _touch_age "$reports/$id.metadata" "$days"
}

_seed_global_layer_record() {
  local home="$1" id="$2"
  local record="$home/.rig-backup/.layer-in-progress"
  mkdir -p "$record"
  python3 - "$record/decision.json" "$home" "$id" <<'PY'
import json, os, sys
path, home, report_id = sys.argv[1:4]
base = os.path.realpath(home)
document = {
    "version": 1,
    "state": "committed",
    "bases": [base],
    "finals": {base: os.path.join(base, ".rig-backup", report_id)},
    "id": report_id,
}
with open(path, "w") as handle:
    json.dump(document, handle)
PY
}

_seed_backup() {
  local id="$1" days="$2" base="${3:-$CASE_DIR}"
  mkdir -p "$base/.rig-backup/$id/.claude"
  printf 'backup payload for %s\n' "$id" > "$base/.rig-backup/$id/.claude/file.md"
  _touch_age "$base/.rig-backup/$id" "$days"
}

# One conflict run directory as install.sh writes it:
# $RIG_DIR/upgrade-conflicts/<YYYYmmdd_HHMMSS>_<pid>/<artifact-hash>.json.
_seed_conflict_run() {
  local id="$1" days="$2"
  local dir="$CASE_DIR/.rig/upgrade-conflicts/$id"
  mkdir -p "$dir"
  printf '{"schema_version":1,"path":"CLAUDE.md","kind":"text-partial","conflict_count":1,"conflicts":[]}\n' \
    > "$dir/CLAUDE.md-0123abcd.json"
  _touch_age "$dir/CLAUDE.md-0123abcd.json" "$days"
  _touch_age "$dir" "$days"
}

# The merged #926 record shape, written by installer/upgrade-journal.py:
# <anchor>/.rig-backup/.layer-in-progress/ is a DIRECTORY containing
# decision.json, whose `bases` list and `finals` map name the bases and the
# finalized transaction directory this layer owns.
_seed_layer_record() {
  local base="$1" anchor="$2" state="$3"
  shift 3
  local record="$anchor/.rig-backup/.layer-in-progress"
  mkdir -p "$record"
  python3 - "$record/decision.json" "$base" "$state" "$@" <<'PY'
import json, os, sys
path, base, state = sys.argv[1], sys.argv[2], sys.argv[3]
finals = sys.argv[4:]
real = os.path.realpath(base)
document = {
    "version": 1,
    "state": state,
    "bases": [real],
    "finals": {real: os.path.join(real, ".rig-backup", name) for name in finals},
    "id": "20261210_120000_4242",
}
with open(path, "w") as handle:
    json.dump(document, handle)
PY
}

# Twelve reports, all past the 14d floor. The newest is always exempt, which
# leaves eleven eligible against the default keep 10, so exactly one report is
# a prune candidate. OLDEST_REPORT holds it.
_seed_twelve_old_reports() {
  OLDEST_REPORT="$(_id 60 4001)"
  _seed_report "$OLDEST_REPORT" 60
  local index
  for index in 1 2 3 4 5 6 7 8 9 10 11; do
    _seed_report "$(_id $((50 - index)) $((4100 + index)))" $((50 - index))
  done
}

_stamp_of() {
  python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["stamp"])' <<< "$1"
}

# ── Dry run is the default and writes nothing ───────────────────────────────

@test "retention: reports prune is a dry run by default and writes nothing" {
  _seed_twelve_old_reports
  local before
  before="$(find "$CASE_DIR" -mindepth 1 | sort)"

  rig upgrade reports prune --json
  [ "$status" -eq 0 ]

  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
entries = d["plan"]
assert d["dry_run"] is True, d
assert d["keep"] == 10, d
assert d["older_than"] == "14d", d
assert d["counts"]["prune"] > 0, d["counts"]
pruned = [e for e in entries if e["decision"] == "prune"]
assert pruned, "expected a prune candidate"
for entry in entries:
    assert set(entry) >= {"path", "category", "age", "decision", "reason"}, entry
    assert entry["decision"] in ("prune", "keep", "exempt"), entry
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]

  [ ! -e "$CASE_DIR/.rig-backup/.quarantine" ]
  [ "$(find "$CASE_DIR" -mindepth 1 | sort)" = "$before" ]
}

@test "retention: reports prune keeps everything when the count is at most --keep" {
  _seed_report "$(_id 200 7001)" 200
  _seed_report "$(_id 190 7002)" 190
  _seed_report "$(_id 180 7003)" 180

  rig upgrade reports prune --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["counts"]["prune"] == 0, d["counts"]
assert "only 2 eligible" in " ".join(e["reason"] for e in d["plan"]), d["plan"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ ! -e "$CASE_DIR/.rig-backup/.quarantine" ]
}

@test "retention: reports prune keeps entries younger than the age floor" {
  local index
  for index in 1 2 3 4 5 6 7 8 9 10 11 12; do
    _seed_report "$(_id "$index" $((8000 + index)))" "$index"
  done

  rig upgrade reports prune --keep 2 --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["counts"]["prune"] == 0, d["counts"]
reasons = " ".join(e["reason"] for e in d["plan"])
assert "younger than the 14d floor" in reasons, reasons
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ "$(find "$CASE_DIR/.rig/upgrade-reports" -maxdepth 1 -name '*.json' | wc -l | tr -d ' ')" -eq 12 ]
}

# ── Exemptions ──────────────────────────────────────────────────────────────

@test "retention: reports prune never prunes the newest report or a rollback outcome document" {
  local newest
  newest="$(_id 0 9001)"
  _seed_twelve_old_reports
  _seed_report "$newest" 0
  # A directory whose report is newer than every seed, and a rollback outcome
  # record that shares the reports directory but is not a report.
  printf '{"ok":true,"rollback_id":"%s"}\n' "$OLDEST_REPORT" \
    > "$CASE_DIR/.rig/upgrade-reports/rollback_${OLDEST_REPORT}_20261210_120000.json"

  rig upgrade reports prune --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
newest = [e for e in d["plan"] if e["path"].endswith("/" + sys.argv[1] + ".json")]
assert newest and newest[0]["decision"] == "exempt", newest
assert "newest report" in newest[0]["reason"], newest[0]
outcome = [e for e in d["plan"] if "rollback_" in e["path"]]
assert outcome and outcome[0]["decision"] == "exempt", outcome
assert outcome[0]["category"] == "rollback-outcome", outcome[0]
print("ok")
' "$newest" <<< "$output"
  [ "$output" = "ok" ]
}

@test "retention: backups prune exempts the journal, preflight snapshots and unknown names" {
  local index
  for index in 1 2 3 4 5 6 7 8; do
    _seed_backup "$(_id $((40 - index)) $((3000 + index)))" $((40 - index))
  done
  mkdir -p "$CASE_DIR/.rig-backup/.in-progress"
  printf 'backup\t.claude/x.md\n' > "$CASE_DIR/.rig-backup/.in-progress/.journal"
  mkdir -p "$CASE_DIR/.rig-backup/preflight-snapshots/20260101_000000_1"
  mkdir -p "$CASE_DIR/.rig-backup/my-notes"
  printf 'my own notes\n' > "$CASE_DIR/.rig-backup/my-notes/README"

  # An in-progress transaction blocks the whole base: recovery first.
  rig upgrade backups prune --keep 1 --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["counts"]["prune"] == 0, d["counts"]
reasons = " ".join(e["reason"] for e in d["plan"])
assert "run install.sh --recover first" in reasons, reasons
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]

  rm -rf "$CASE_DIR/.rig-backup/.in-progress"
  rig upgrade backups prune --keep 1 --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
bypath = {e["path"]: e for e in d["plan"]}
base = sys.argv[1]
assert bypath["%s/.rig-backup/preflight-snapshots" % base]["decision"] == "exempt"
assert bypath["%s/.rig-backup/preflight-snapshots" % base]["category"] == "preflight-snapshot"
assert bypath["%s/.rig-backup/my-notes" % base]["decision"] == "exempt"
assert bypath["%s/.rig-backup/my-notes" % base]["category"] == "unknown"
assert d["counts"]["prune"] > 0, d["counts"]
print("ok")
' "$CASE_REAL" <<< "$output"
  [ "$output" = "ok" ]
}

@test "retention: a confirmed prune moves nothing while an in-progress transaction exists" {
  local index
  for index in 1 2 3; do
    _seed_backup "$(_id "$index" $((4900 + index)))" "$index"
  done
  mkdir -p "$CASE_DIR/.rig-backup/.in-progress"
  printf 'backup\t.claude/x.md\n' > "$CASE_DIR/.rig-backup/.in-progress/.journal"

  rig upgrade backups prune --keep 1 --older-than 0s --confirm
  [ "$status" -eq 0 ]
  [[ "$output" == *"--recover"* ]] || return 1
  [ ! -e "$CASE_DIR/.rig-backup/.quarantine" ]
  [ "$(find "$CASE_DIR/.rig-backup" -maxdepth 1 -type d -name '[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]_*' | wc -l | tr -d ' ')" -eq 3 ]
}

@test "retention: the merged #926 layer record blocks its base and protects the finalized dir" {
  local named index
  named="$(_id 30 4501)"
  _seed_backup "$named" 30
  for index in 1 2 3; do
    _seed_backup "$(_id "$index" $((4510 + index)))" "$index"
  done
  _seed_layer_record "$CASE_REAL" "$CASE_REAL" committed "$named"

  rig upgrade backups prune --keep 1 --older-than 0s --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
base = sys.argv[1]
assert d["counts"]["prune"] == 0, d["counts"]
entry = [e for e in d["plan"] if e["path"] == "%s/.rig-backup/%s" % (base, sys.argv[2])][0]
assert entry["decision"] == "exempt", entry
assert "layer transaction record" in entry["reason"], entry
print("ok")
' "$CASE_REAL" "$named" <<< "$output"
  [ "$output" = "ok" ]

  rig upgrade backups prune --keep 1 --older-than 0s --confirm
  [ "$status" -eq 0 ]
  [ -d "$CASE_DIR/.rig-backup/$named" ]

  # Once recovery has removed the record, the same directories age out.
  rm -rf "$CASE_DIR/.rig-backup/.layer-in-progress"
  rig upgrade backups prune --keep 1 --older-than 0s --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["counts"]["prune"] > 0, d["counts"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
}

@test "retention: a stealth project's layer record at the target root blocks the external base" {
  local external="$BATS_TEST_TMPDIR/external-rig" named index
  mkdir -p "$external/.rig-backup" "$external/upgrade-reports"
  printf '%s\n' "$external" > "$CASE_DIR/.rigpath"
  named="$(_id 30 4601)"
  _seed_backup "$named" 30 "$external"
  for index in 1 2 3; do
    _seed_backup "$(_id "$index" $((4610 + index)))" "$index" "$external"
  done
  _seed_layer_record "$external" "$CASE_REAL" open "$named"

  rig upgrade backups prune --keep 1 --older-than 0s --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["bases"] == [sys.argv[1]], d["bases"]
assert d["counts"]["prune"] == 0, d["counts"]
reasons = " ".join(e["reason"] for e in d["plan"])
assert "layer transaction record" in reasons, reasons
print("ok")
' "$(cd "$external" && pwd -P)" <<< "$output"
  [ "$output" = "ok" ]
  [ -d "$external/.rig-backup/$named" ]
}

@test "retention: an unreadable layer record in a stealth project blocks the external base too" {
  local external="$BATS_TEST_TMPDIR/external-rig" named index
  mkdir -p "$external/.rig-backup" "$external/upgrade-reports"
  printf '%s\n' "$external" > "$CASE_DIR/.rigpath"
  named="$(_id 30 4651)"
  _seed_backup "$named" 30 "$external"
  for index in 1 2 3; do
    _seed_backup "$(_id "$index" $((4651 + index)))" "$index" "$external"
  done
  # The record's owner cannot be determined. Its anchor is the target root while
  # the finalized directories live beside the external rig dir, so blocking only
  # the anchor would leave these eligible. Unknown ownership blocks every base.
  mkdir -p "$CASE_DIR/.rig-backup/.layer-in-progress"
  printf 'not a layer decision\n' > "$CASE_DIR/.rig-backup/.layer-in-progress/decision.json"

  rig upgrade backups prune --keep 1 --older-than 0s --confirm
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not be read"* ]] || return 1
  [ ! -e "$external/.rig-backup/.quarantine" ]
  [ "$(find "$external/.rig-backup" -maxdepth 1 -type d -name '[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]_*' | wc -l | tr -d ' ')" -eq 4 ]
}

@test "retention: backups prune protects a finalized dir a report still references, _n included" {
  local referenced unrelated
  referenced="$(_id 60 5001)"
  unrelated="$(_id 59 5002)"
  _seed_backup "$referenced" 60
  _seed_backup "${referenced}_2" 60
  _seed_backup "$unrelated" 59
  local index
  for index in 1 2 3 4 5; do
    _seed_backup "$(_id "$index" $((5100 + index)))" "$index"
  done
  printf '{"schema_version":1,"rollback_id":"%s","changes":[],"backup_root":"%s"}\n' \
    "$referenced" "$CASE_DIR" > "$CASE_DIR/.rig/upgrade-reports/$referenced.json"

  rig upgrade backups prune --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
bypath = {e["path"]: e for e in d["plan"]}
base = sys.argv[2]
ref = "%s/.rig-backup/%s" % (base, sys.argv[1])
assert bypath[ref]["decision"] == "exempt", bypath[ref]
assert bypath[ref + "_2"]["decision"] == "exempt", bypath[ref + "_2"]
assert "rollback_id" in bypath[ref]["reason"]
print("ok")
' "$referenced" "$CASE_REAL" <<< "$output"
  [ "$output" = "ok" ]

  rig upgrade backups prune --confirm
  [ "$status" -eq 0 ]
  [ -d "$CASE_DIR/.rig-backup/$referenced" ]
  [ -d "$CASE_DIR/.rig-backup/${referenced}_2" ]
}

# ── Quarantine, restore, purge ──────────────────────────────────────────────

@test "retention: a confirmed prune quarantines instead of deleting and restore puts it back" {
  _seed_twelve_old_reports
  local original_hash
  original_hash="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' \
    "$CASE_DIR/.rig/upgrade-reports/$OLDEST_REPORT.json")"

  rig upgrade reports prune --json --confirm
  [ "$status" -eq 0 ]
  local stamp
  stamp="$(_stamp_of "$output")"
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["dry_run"] is False, d
assert d["stamp"], d
assert d["failed"] == [], d["failed"]
assert any(path.endswith(".json") for path in d["quarantined"]), d["quarantined"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]

  [ ! -e "$CASE_DIR/.rig/upgrade-reports/$OLDEST_REPORT.json" ]
  [ -f "$CASE_DIR/.rig-backup/.quarantine/$stamp/reports/$OLDEST_REPORT.json" ]
  [ -f "$CASE_DIR/.rig-backup/.quarantine/$stamp/manifest.json" ]
  # The move is journalled: every entry is a resolved intent, not a bare path.
  run python3 -c '
import json, sys
entries = json.load(open(sys.argv[1]))["entries"]
assert entries and all(entry["state"] == "moved" for entry in entries), entries
print("ok")
' "$CASE_DIR/.rig-backup/.quarantine/$stamp/manifest.json"
  [ "$output" = "ok" ]

  rig upgrade quarantine list --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
matches = [s for s in d["stashes"] if s["stamp"] == sys.argv[1]]
assert matches, d["stashes"]
assert matches[0]["entries"] >= 2, matches[0]
print("ok")
' "$stamp" <<< "$output"
  [ "$output" = "ok" ]

  rig upgrade quarantine restore "$stamp"
  [ "$status" -eq 0 ]
  [ -f "$CASE_DIR/.rig/upgrade-reports/$OLDEST_REPORT.json" ]
  [ ! -e "$CASE_DIR/.rig-backup/.quarantine/$stamp" ]
  [ "$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' \
    "$CASE_DIR/.rig/upgrade-reports/$OLDEST_REPORT.json")" = "$original_hash" ]
}

@test "retention: restore refuses to overwrite a path that exists again" {
  _seed_twelve_old_reports
  rig upgrade reports prune --json --confirm
  [ "$status" -eq 0 ]
  local stamp
  stamp="$(_stamp_of "$output")"

  printf 'a new report now owns this name\n' > "$CASE_DIR/.rig/upgrade-reports/$OLDEST_REPORT.json"

  # A dry run reaches the same status as the real run: a refused restore is
  # not a clean plan.
  rig upgrade quarantine restore "$stamp" --dry-run --json
  [ "$status" -eq 3 ]

  rig upgrade quarantine restore "$stamp" --json
  [ "$status" -eq 3 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False, d
assert any("destination exists again" in item["reason"] for item in d["refused"]), d["refused"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ "$(cat "$CASE_DIR/.rig/upgrade-reports/$OLDEST_REPORT.json")" = "a new report now owns this name" ]
  [ -f "$CASE_DIR/.rig-backup/.quarantine/$stamp/reports/$OLDEST_REPORT.json" ]
}

@test "retention: an interrupted move is reconciled from its write-ahead intent" {
  local stamp="20261210_120000"
  local stash="$CASE_DIR/.rig-backup/.quarantine/20261210_120000"
  local moved="$CASE_REAL/.rig/upgrade-reports/20200101_000000_1.json"
  local untouched="$CASE_REAL/.rig/upgrade-reports/20200102_000000_2.json"
  local lost="$CASE_REAL/.rig/upgrade-reports/20200103_000000_3.json"
  mkdir -p "$stash/reports"
  printf 'moved before the crash\n' > "$stash/reports/20200101_000000_1.json"
  printf 'never moved\n' > "$untouched"
  python3 - "$stash/manifest.json" "$moved" "$untouched" "$lost" "$CASE_REAL" <<'PY'
import json, os, sys
path, moved, untouched, lost, base = sys.argv[1:6]
entries = [
    {"path": moved, "stored_as": "reports/20200101_000000_1.json",
     "category": "report", "base": base, "state": "pending"},
    {"path": untouched, "stored_as": "reports/20200102_000000_2.json",
     "category": "report", "base": base, "state": "pending"},
    {"path": lost, "stored_as": "reports/20200103_000000_3.json",
     "category": "report", "base": base, "state": "pending"},
]
document = {"schema_version": 1, "kind": "rig-upgrade-quarantine",
            "stamp": "20261210_120000", "base": base,
            "created_at": "2026-12-10T12:00:00Z", "entries": entries}
with open(path, "w") as handle:
    json.dump(document, handle)
PY

  rig upgrade quarantine restore "$stamp" --json
  [ "$status" -eq 3 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["restored"] == [sys.argv[1]], d
assert any("both missing" in item["reason"] for item in d["refused"]), d["refused"]
print("ok")
' "$moved" <<< "$output"
  [ "$output" = "ok" ]
  [ -f "$CASE_DIR/.rig/upgrade-reports/20200101_000000_1.json" ]
  [ -f "$CASE_DIR/.rig/upgrade-reports/20200102_000000_2.json" ]

  # The never-moved intent is dropped; the lost one is kept as evidence.
  run python3 -c '
import json, os, sys
entries = json.load(open(sys.argv[1]))["entries"]
assert len(entries) == 1 and entries[0]["state"] == "lost", entries
print("ok")
' "$stash/manifest.json"
  [ "$output" = "ok" ]
}

@test "retention: quarantine refuses an unknown stamp, an unknown name, and a stash without a manifest" {
  rig upgrade quarantine restore ../../etc
  [ "$status" -eq 64 ]
  [[ "$output" == *"expects a Rig quarantine stamp"* ]] || return 1

  rig upgrade quarantine purge 20200101_000000 --confirm 20200101_000000
  [ "$status" -eq 69 ]
  [[ "$output" == *"no quarantine stash"* ]] || return 1

  # A directory that is not a Rig stash, and one with a Rig stamp but no
  # manifest, must both survive an attempted purge.
  mkdir -p "$CASE_DIR/.rig-backup/.quarantine/notes"
  printf 'mine\n' > "$CASE_DIR/.rig-backup/.quarantine/notes/README"
  mkdir -p "$CASE_DIR/.rig-backup/.quarantine/20260101_000000/other"
  printf 'not ours\n' > "$CASE_DIR/.rig-backup/.quarantine/20260101_000000/other/file"

  rig upgrade quarantine purge 20260101_000000 --confirm 20260101_000000
  [ "$status" -eq 69 ]
  [[ "$output" == *"no readable Rig quarantine manifest"* ]] || return 1
  [ -f "$CASE_DIR/.rig-backup/.quarantine/20260101_000000/other/file" ]

  rig upgrade quarantine list --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
stamps = [s["stamp"] for s in d["stashes"]]
assert "20260101_000000" in stamps, stamps
assert "notes" not in stamps, stamps
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
}

@test "retention: purge requires the exact stamp and removes only the stash" {
  _seed_twelve_old_reports
  rig upgrade reports prune --json --confirm
  [ "$status" -eq 0 ]
  local stamp
  stamp="$(_stamp_of "$output")"

  rig upgrade quarantine purge "$stamp" --confirm wrong-stamp
  [ "$status" -eq 64 ]
  [ -d "$CASE_DIR/.rig-backup/.quarantine/$stamp" ]

  rig upgrade quarantine purge "$stamp"
  [ "$status" -eq 0 ]
  [ -d "$CASE_DIR/.rig-backup/.quarantine/$stamp" ]

  rig upgrade quarantine purge "$stamp" --confirm "$stamp"
  [ "$status" -eq 0 ]
  [ ! -e "$CASE_DIR/.rig-backup/.quarantine/$stamp" ]
  [ ! -e "$CASE_DIR/.rig/upgrade-reports/$OLDEST_REPORT.json" ]
}

# ── Multiple bases and argument contract ────────────────────────────────────

@test "retention: backups prune --base collects a second base inside its own quarantine" {
  local other="$BATS_TEST_TMPDIR/other-base" older newer
  mkdir -p "$other/.rig-backup"
  older="$(_id 30 6101)"
  newer="$(_id 29 6102)"
  _seed_backup "$older" 30 "$other"
  _seed_backup "$newer" 29 "$other"

  rig upgrade backups prune --base "$other" --keep 1 --json --confirm
  [ "$status" -eq 0 ]
  [ ! -e "$other/.rig-backup/$older" ]
  [ -d "$other/.rig-backup/.quarantine" ]
  ls "$other/.rig-backup/.quarantine/"*/manifest.json >/dev/null
}

@test "retention: a --base stash is discoverable, restorable and purgeable by naming the base" {
  local other="$BATS_TEST_TMPDIR/other-base" stamp index
  mkdir -p "$other/.rig-backup"
  for index in 1 2 3; do
    _seed_backup "$(_id "$index" $((4800 + index)))" "$index" "$other"
  done

  rig upgrade backups prune --base "$other" --keep 1 --older-than 0s --confirm
  [ "$status" -eq 0 ]
  stamp="$(printf '%s\n' "$output" | sed -n 's/.*quarantine restore \([0-9][0-9_]*\) --base .*/\1/p' | head -1)"
  [ -n "$stamp" ]
  [[ "$output" == *"--base $(cd "$other" && pwd -P)"* ]] || return 1

  # The default list only sees the project base; --all-bases follows the
  # index the prune recorded.
  rig upgrade quarantine list --json
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert all(s["stamp"] != sys.argv[1] for s in d["stashes"]), d["stashes"]
print("ok")
' "$stamp" <<< "$output"
  [ "$output" = "ok" ]

  rig upgrade quarantine list --all-bases --json
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
matches = [s for s in d["stashes"] if s["stamp"] == sys.argv[1]]
assert matches, d["stashes"]
assert matches[0]["base"] == os.path.realpath(sys.argv[2]), matches
print("ok")
' "$stamp" "$other" <<< "$output"
  [ "$output" = "ok" ]

  # A copy under the project base makes the search ambiguous when both bases
  # are selected, and the refusal names both.
  cp -R "$other/.rig-backup/.quarantine/$stamp" "$CASE_DIR/.rig-backup/.quarantine/$stamp"
  rig upgrade quarantine purge "$stamp" --base "$other" --base "$CASE_DIR" --confirm "$stamp"
  [ "$status" -eq 64 ]
  [[ "$output" == *"more than one base"* ]] || return 1
  [ -d "$other/.rig-backup/.quarantine/$stamp" ]

  rm -rf "$CASE_DIR/.rig-backup/.quarantine/$stamp"
  rig upgrade quarantine purge "$stamp" --base "$other" --confirm "$stamp"
  [ "$status" -eq 0 ]
  [ ! -e "$other/.rig-backup/.quarantine/$stamp" ]
}

@test "retention: --include-global prunes HOME and the parent of a relocated CLAUDE_CONFIG_DIR" {
  local fake_home="$BATS_TEST_TMPDIR/home" relocated_parent="$BATS_TEST_TMPDIR/relocated"
  local relocated="$relocated_parent/claude" index
  mkdir -p "$fake_home/.rig-backup" "$relocated"
  for index in 1 2; do
    _seed_backup "$(_id "$index" $((4700 + index)))" "$index" "$fake_home"
    _seed_backup "$(_id "$index" $((4710 + index)))" "$index" "$relocated_parent"
  done

  run env HOME="$fake_home" CLAUDE_CONFIG_DIR="$relocated" \
    "$CASE_DIR/bin/rig" upgrade backups prune --include-global --keep 1 --older-than 0s --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
expected = sorted(os.path.realpath(value) for value in sys.argv[1:4])
assert sorted(d["bases"]) == expected, (d["bases"], expected)
pruned = [e["path"] for e in d["plan"] if e["decision"] == "prune"]
# The project base has no transactions; each global base keeps one and
# prunes its oldest.
for value in sys.argv[2:4]:
    real = os.path.realpath(value)
    assert any(path.startswith(real + "/.rig-backup/") for path in pruned), (value, pruned)
print("ok")
' "$CASE_DIR" "$fake_home" "$relocated_parent" <<< "$output"
  [ "$output" = "ok" ]
}

@test "retention: a prune that cannot create its stash reports the failure and exits 70" {
  [ "$(id -u)" -ne 0 ] || skip "permission bits do not apply to root"
  _seed_twelve_old_reports
  chmod 500 "$CASE_DIR/.rig-backup"

  rig upgrade reports prune --confirm --json
  [ "$status" -eq 70 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False, d
assert d["failed"], d
assert d["quarantined"] == [], d["quarantined"]
print("ok")
' <<< "$output"
  chmod 700 "$CASE_DIR/.rig-backup"
  [ "$output" = "ok" ]
  [ -f "$CASE_DIR/.rig/upgrade-reports/$OLDEST_REPORT.json" ]
}

@test "retention: prune refuses contradictory or invalid arguments" {
  _seed_report "$(_id 30 7101)" 30

  rig upgrade reports prune --dry-run --confirm
  [ "$status" -eq 64 ]
  [[ "$output" == *"mutually exclusive"* ]] || return 1

  rig upgrade reports prune --keep 0
  [ "$status" -eq 64 ]
  [[ "$output" == *"--keep expects"* ]] || return 1

  rig upgrade reports prune --older-than two-weeks
  [ "$status" -eq 64 ]
  [[ "$output" == *"--older-than expects"* ]] || return 1

  rig upgrade reports prune --base "$CASE_DIR"
  [ "$status" -eq 64 ]
  [[ "$output" == *"apply to backups and quarantine"* ]] || return 1

  rig upgrade quarantine list --all-bases --keep 1
  [ "$status" -eq 64 ]
  [[ "$output" == *"--keep and --older-than apply"* ]] || return 1

  rig upgrade reports archive
  [ "$status" -eq 64 ]
  [[ "$output" == *"unexpected upgrade reports subcommand"* ]] || return 1

  rig upgrade reports list --global --keep 1
  [ "$status" -eq 64 ]
  [[ "$output" == *"--keep and --older-than apply"* ]] || return 1

  rig upgrade reports list --global --dry-run
  [ "$status" -eq 64 ]
  [[ "$output" == *"--dry-run and --confirm apply"* ]] || return 1

  rig upgrade backups prune --global
  [ "$status" -eq 64 ]
  [[ "$output" == *"--global applies to reports"* ]] || return 1

  [ ! -e "$CASE_DIR/.rig-backup/.quarantine" ]
}


# ── Global-layer reports (#1108) ────────────────────────────────────────────

@test "retention: relocated global roots protect the backup their HOME report references" {
  local fake_home="$BATS_TEST_TMPDIR/home" rc="$BATS_TEST_TMPDIR/relocated"
  local referenced newer
  mkdir -p "$fake_home/.rig/upgrade-reports" "$rc/claude" "$rc/codex" "$rc/.rig-backup"
  referenced="$(_id 30 9801)"
  newer="$(_id 1 9802)"
  _seed_backup "$referenced" 30 "$rc"
  _seed_backup "$newer" 1 "$rc"
  _seed_global_report "$referenced" 30 "$fake_home"

  run env HOME="$fake_home" CLAUDE_CONFIG_DIR="$rc/claude" CODEX_HOME="$rc/codex" \
    "$CASE_DIR/bin/rig" upgrade backups prune --include-global \
    --keep 1 --older-than 0s --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
rc, referenced = sys.argv[1:3]
base = os.path.realpath(rc)
entry = [e for e in d["plan"]
         if e["path"] == os.path.join(base, ".rig-backup", referenced)][0]
assert entry["decision"] == "exempt", entry
assert "rollback_id" in entry["reason"], entry
newer = [e for e in d["plan"]
         if e["path"] == os.path.join(base, ".rig-backup", sys.argv[3])][0]
assert newer["decision"] == "keep", newer
print("ok")
' "$rc" "$referenced" "$newer" <<< "$output"
  [ "$output" = "ok" ]

  run env HOME="$fake_home" CLAUDE_CONFIG_DIR="$rc/claude" CODEX_HOME="$rc/codex" \
    "$CASE_DIR/bin/rig" upgrade backups prune --include-global \
    --keep 1 --older-than 0s --confirm --json
  [ "$status" -eq 0 ]
  [ -d "$rc/.rig-backup/$referenced" ]
  [ ! -e "$rc/.rig-backup/.quarantine" ]
}

@test "retention: quarantine restore reconciles an orphan copy instead of reporting lost" {
  local stamp="20261210_130000"
  local stash="$CASE_DIR/.rig-backup/.quarantine/$stamp"
  local original="$CASE_REAL/.rig/upgrade-reports/20200104_000000_4.json"
  mkdir -p "$stash/reports"
  printf 'authoritative original\n' > "$original"
  printf 'orphan duplicate copy\n' > "$stash/reports/20200104_000000_4.json"
  python3 - "$stash/manifest.json" "$original" "$CASE_REAL" <<'PY'
import hashlib, json, os, sys
path, original, base = sys.argv[1:4]
digest = hashlib.sha256(open(original, "rb").read()).hexdigest()
entries = [{
    "path": original,
    "stored_as": "reports/20200104_000000_4.json",
    "category": "report",
    "base": base,
    "state": "pending",
    "sha256": digest,
}]
document = {
    "schema_version": 1,
    "kind": "rig-upgrade-quarantine",
    "stamp": "20261210_130000",
    "base": base,
    "created_at": "2026-12-10T13:00:00Z",
    "entries": entries,
}
with open(path, "w") as handle:
    json.dump(document, handle)
PY

  rig upgrade quarantine restore "$stamp" --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is True, d
assert d["refused"] == [], d["refused"]
assert d["restored"] == [], d["restored"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ "$(cat "$original")" = "authoritative original" ]
  [ ! -e "$stash/reports/20200104_000000_4.json" ]
  [ ! -e "$stash" ]
}

@test "retention: quarantine restore verifies the manifest content hash" {
  local oldest hash stamp
  oldest="$(_seed_report_id 30 9901)"
  _seed_report "$oldest" 30
  _seed_report "$(_seed_report_id 25 9902)" 25
  _seed_report "$(_seed_report_id 20 9903)" 20
  hash="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' \
    "$CASE_DIR/.rig/upgrade-reports/$oldest.json")"

  rig upgrade reports prune --keep 1 --older-than 0s --confirm --json
  [ "$status" -eq 0 ]
  stamp="$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["stamp"])')"
  run python3 -c '
import json, sys
entries = json.load(open(sys.argv[1]))["entries"]
match = [e for e in entries if e["path"].endswith(sys.argv[2] + ".json")]
assert match and match[0].get("sha256") == sys.argv[3], match
print("ok")
' "$CASE_DIR/.rig-backup/.quarantine/$stamp/manifest.json" "$oldest" "$hash" <<< "$output"
  [ "$output" = "ok" ]

  printf 'tampered copy\n' > "$CASE_DIR/.rig-backup/.quarantine/$stamp/reports/$oldest.json"
  rig upgrade quarantine restore "$stamp" --json
  [ "$status" -eq 3 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False, d
assert any("hash does not match" in item["reason"] for item in d["refused"]), d["refused"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ ! -e "$CASE_DIR/.rig/upgrade-reports/$oldest.json" ]
  [ -f "$CASE_DIR/.rig-backup/.quarantine/$stamp/reports/$oldest.json" ]
}

@test "retention: a final manifest write failure exits 70 and leaves reconcileable state" {
  local hook_dir="$BATS_TEST_TMPDIR/hook" oldest
  oldest="$(_seed_report_id 30 9951)"
  _seed_report "$oldest" 30
  _seed_report "$(_seed_report_id 25 9952)" 25
  _seed_report "$(_seed_report_id 20 9953)" 20
  mkdir -p "$hook_dir"
  cat > "$hook_dir/sitecustomize.py" <<'PY'
import os
_real_replace = os.replace
_state = {"count": 0}
def replace(src, dst, *args, **kwargs):
    if os.path.basename(str(dst)) == "manifest.json":
        _state["count"] += 1
        if _state["count"] == 3:
            raise OSError("simulated manifest write failure")
    return _real_replace(src, dst, *args, **kwargs)
os.replace = replace
PY

  run env PYTHONPATH="$hook_dir${PYTHONPATH:+:$PYTHONPATH}" \
    "$CASE_DIR/bin/rig" upgrade reports prune --keep 1 --older-than 0s --confirm --json
  [ "$status" -eq 70 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False, d
assert d["failed"], d
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]

  # The moved report is in the stash with its pending intent, so reconcile
  # completes the move and restore puts it back after the write failure.
  local stamp
  stamp="$(find "$CASE_DIR/.rig-backup/.quarantine" -mindepth 1 -maxdepth 1 -type d | head -1 | xargs basename)"
  [ -n "$stamp" ]
  [ -f "$CASE_DIR/.rig-backup/.quarantine/$stamp/reports/$oldest.json" ]
  rig upgrade quarantine restore "$stamp" --json
  [ "$status" -eq 0 ]
  [ -f "$CASE_DIR/.rig/upgrade-reports/$oldest.json" ]
}

@test "retention: reports list --global exposes the report index as a rollback read path" {
  local fake_home="$BATS_TEST_TMPDIR/home" newest older outcome
  mkdir -p "$fake_home/.rig/upgrade-reports"
  newest="$(_id 0 9101)"
  older="$(_id 30 9102)"
  _seed_global_report "$newest" 0 "$fake_home"
  _seed_global_report "$older" 30 "$fake_home"
  outcome="rollback_${older}_20261210_120000.json"
  printf '{"ok":true,"rollback_id":"%s"}\n' "$older" \
    > "$fake_home/.rig/upgrade-reports/$outcome"
  printf 'mine\n' > "$fake_home/.rig/upgrade-reports/notes.txt"

  run env HOME="$fake_home" "$CASE_DIR/bin/rig" upgrade reports list --global --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
newest, older, home = sys.argv[1:4]
assert d["ok"] is True, d
assert d["scope"] == "global", d
assert d["directory"] == os.path.realpath(os.path.join(home, ".rig", "upgrade-reports")), d
ids = [r["id"] for r in d["reports"]]
assert ids == [newest, older], ids
first = d["reports"][0]
assert first["rollback_id"] == newest, first
assert first["layer"] == "global", first
assert first["status"] == "success", first
assert first["changes"] == 1, first
assert first["metadata"] and os.path.isdir(first["metadata"]), first
assert first["backup_paths"], first
assert first["readable"] is True, first
document = json.load(open(first["path"]))
assert document["layer"] == "global" and document["rollback_id"] == newest, document
print("ok")
' "$newest" "$older" "$fake_home" <<< "$output"
  [ "$output" = "ok" ]

  rig upgrade reports list --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["scope"] == "project", d
assert all(r["id"] != sys.argv[1] for r in d["reports"]), d
print("ok")
' "$newest" <<< "$output"
  [ "$output" = "ok" ]
}

@test "retention: global reports prune never removes a report a rollback still needs" {
  local fake_home="$BATS_TEST_TMPDIR/home" newest protected index
  mkdir -p "$fake_home/.rig/upgrade-reports"
  newest="$(_id 0 9201)"
  protected="$(_id 30 9202)"
  _seed_global_report "$newest" 0 "$fake_home"
  _seed_global_report "$protected" 30 "$fake_home"
  for index in 1 2 3; do
    _seed_global_report "$(_id $((40 - index)) $((9202 + index)))" $((40 - index)) "$fake_home"
  done
  _seed_global_layer_record "$fake_home" "$protected"

  run env HOME="$fake_home" "$CASE_DIR/bin/rig" upgrade reports prune \
    --global --keep 1 --older-than 0s --confirm --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
newest, protected = sys.argv[1:3]
assert d["dry_run"] is False, d
assert d["counts"]["prune"] > 0, d["counts"]
assert d["failed"] == [], d["failed"]
by_id = {}
for entry in d["plan"]:
    if entry["path"].endswith(".json") and "/upgrade-reports/" in entry["path"]:
        by_id[os.path.basename(entry["path"])[:-5]] = entry
assert by_id[newest]["decision"] == "exempt", by_id[newest]
assert "newest report" in by_id[newest]["reason"], by_id[newest]
assert by_id[protected]["decision"] == "exempt", by_id[protected]
assert "layer transaction record" in by_id[protected]["reason"], by_id[protected]
print("ok")
' "$newest" "$protected" <<< "$output"
  [ "$output" = "ok" ]

  [ -f "$fake_home/.rig/upgrade-reports/$newest.json" ]
  [ -f "$fake_home/.rig/upgrade-reports/$protected.json" ]
  [ -d "$fake_home/.rig/upgrade-reports/$protected.metadata" ]
  [ -d "$fake_home/.rig-backup/.quarantine" ]
}

@test "retention: global reports prune --dry-run changes nothing" {
  local fake_home="$BATS_TEST_TMPDIR/home" index before
  mkdir -p "$fake_home/.rig/upgrade-reports"
  for index in 1 2 3 4 5 6 7 8 9 10 11 12; do
    _seed_global_report "$(_id $((60 - index)) $((9300 + index)))" $((60 - index)) "$fake_home"
  done
  before="$(find "$fake_home/.rig" -mindepth 1 | sort)"

  run env HOME="$fake_home" "$CASE_DIR/bin/rig" upgrade reports prune --global --dry-run --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is True, d
assert d["dry_run"] is True, d
assert d["scope"] == "global", d
assert d["bases"] == [os.path.realpath(sys.argv[1])], d["bases"]
assert d["counts"]["prune"] > 0, d["counts"]
print("ok")
' "$fake_home" <<< "$output"
  [ "$output" = "ok" ]
  [ ! -e "$fake_home/.rig-backup" ]
  [ "$(find "$fake_home/.rig" -mindepth 1 | sort)" = "$before" ]

  run env HOME="$fake_home" "$CASE_DIR/bin/rig" upgrade reports prune --global --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["dry_run"] is True and d["counts"]["prune"] > 0, d
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ "$(find "$fake_home/.rig" -mindepth 1 | sort)" = "$before" ]
  [ ! -e "$fake_home/.rig-backup" ]
}

@test "retention: global reports prune applies policy and reports accurate counters" {
  local fake_home="$BATS_TEST_TMPDIR/home" oldest index newest
  mkdir -p "$fake_home/.rig/upgrade-reports"
  oldest="$(_id 60 9401)"
  _seed_global_report "$oldest" 60 "$fake_home"
  newest=""
  for index in 1 2 3 4 5 6 7 8 9 10 11; do
    local seeded_id
    seeded_id="$(_id $((50 - index)) $((9400 + index)))"
    _seed_global_report "$seeded_id" $((50 - index)) "$fake_home"
    [ "$index" -eq 11 ] && newest="$seeded_id"
  done

  run env HOME="$fake_home" "$CASE_DIR/bin/rig" upgrade reports prune --global --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["keep"] == 10 and d["older_than"] == "14d", d
assert d["counts"] == {"prune": 2, "keep": 20, "exempt": 2}, d["counts"]
tally = {"prune": 0, "keep": 0, "exempt": 0}
for entry in d["plan"]:
    tally[entry["decision"]] += 1
assert tally == d["counts"], tally
pruned = sorted(os.path.basename(e["path"]) for e in d["plan"] if e["decision"] == "prune")
assert pruned == sorted([sys.argv[1] + ".json", sys.argv[1] + ".metadata"]), pruned
print("ok")
' "$oldest" <<< "$output"
  [ "$output" = "ok" ]

  run env HOME="$fake_home" "$CASE_DIR/bin/rig" upgrade reports prune --global --confirm --json
  [ "$status" -eq 0 ]
  local stamp
  stamp="$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["stamp"])')"
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
oldest, newest, home, stamp = sys.argv[1:5]
assert d["dry_run"] is False, d
assert d["scope"] == "global", d
assert d["counts"] == {"prune": 2, "keep": 20, "exempt": 2}, d["counts"]
assert d["failed"] == [], d["failed"]
assert len(d["quarantined"]) == 2, d["quarantined"]
assert d["stamp"] == stamp, d
reports = os.path.join(home, ".rig", "upgrade-reports")
stash = os.path.join(home, ".rig-backup", ".quarantine", stamp, "reports")
assert not os.path.exists(os.path.join(reports, oldest + ".json")), oldest
assert not os.path.exists(os.path.join(reports, oldest + ".metadata")), oldest
assert os.path.isfile(os.path.join(stash, oldest + ".json")), stash
assert os.path.isfile(os.path.join(reports, newest + ".json")), newest
print("ok")
' "$oldest" "$newest" "$fake_home" "$stamp" <<< "$output"
  [ "$output" = "ok" ]

  run env HOME="$fake_home" "$CASE_DIR/bin/rig" upgrade quarantine restore "$stamp" \
    --base "$fake_home" --json
  [ "$status" -eq 0 ]
  [ -f "$fake_home/.rig/upgrade-reports/$oldest.json" ]
  [ -d "$fake_home/.rig/upgrade-reports/$oldest.metadata" ]
}

@test "retention: conflicts prune is a dry run by default and writes nothing" {
  local oldest index seeded_id before
  oldest="$(_id 60 7701)"
  _seed_conflict_run "$oldest" 60
  for index in 2 3 4 5 6 7 8 9 10 11 12; do
    seeded_id="$(_id $((62 - index)) $((7700 + index)))"
    _seed_conflict_run "$seeded_id" $((62 - index))
  done
  before="$(find "$CASE_DIR" -mindepth 1 | sort)"

  rig upgrade conflicts prune --json
  [ "$status" -eq 0 ]

  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["dry_run"] is True, d
assert d["keep"] == 10, d
assert d["older_than"] == "14d", d
assert d["counts"] == {"prune": 1, "keep": 10, "exempt": 1}, d["counts"]
pruned = [e for e in d["plan"] if e["decision"] == "prune"]
assert len(pruned) == 1, pruned
assert pruned[0]["category"] == "conflict-run", pruned
assert os.path.basename(pruned[0]["path"]) == sys.argv[1], pruned
assert os.path.isdir(pruned[0]["path"]), pruned
print("ok")
' "$oldest" <<< "$output"
  [ "$output" = "ok" ]

  [ ! -e "$CASE_DIR/.rig-backup/.quarantine" ]
  [ "$(find "$CASE_DIR" -mindepth 1 | sort)" = "$before" ]
}

@test "retention: conflicts prune quarantines first, records content hashes, and restore puts it back" {
  local oldest index seeded_id newest original_hash stamp
  oldest="$(_id 60 7801)"
  _seed_conflict_run "$oldest" 60
  for index in 2 3 4 5 6 7 8 9 10 11 12; do
    seeded_id="$(_id $((62 - index)) $((7800 + index)))"
    _seed_conflict_run "$seeded_id" $((62 - index))
  done
  newest="$(_id 50 7812)"
  original_hash="$(python3 -c '
import hashlib, os, sys
path = sys.argv[1]
digest = hashlib.sha256()
for directory, dirnames, filenames in os.walk(path):
    dirnames.sort(); filenames.sort()
    base = os.path.relpath(directory, path)
    if base != ".":
        digest.update(b"D\0" + base.encode("utf-8", "surrogateescape") + b"\0")
    for name in filenames:
        full = os.path.join(directory, name)
        rel = os.path.relpath(full, path)
        digest.update(b"F\0" + rel.encode("utf-8", "surrogateescape") + b"\0")
        leaf = hashlib.sha256(open(full, "rb").read()).hexdigest()
        digest.update(leaf.encode("ascii") + b"\0")
print(digest.hexdigest())
' "$CASE_DIR/.rig/upgrade-conflicts/$oldest")"

  rig upgrade conflicts prune --confirm --json
  [ "$status" -eq 0 ]
  stamp="$(_stamp_of "$output")"
  [ -n "$stamp" ]

  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
assert d["dry_run"] is False, d
assert d["failed"] == [], d["failed"]
assert len(d["quarantined"]) == 1, d["quarantined"]
assert d["quarantined"][0].endswith(sys.argv[1]), d["quarantined"]
print("ok")
' "$oldest" <<< "$output"
  [ "$output" = "ok" ]

  [ ! -e "$CASE_DIR/.rig/upgrade-conflicts/$oldest" ]
  [ -d "$CASE_DIR/.rig/upgrade-conflicts/$newest" ]
  [ -d "$CASE_DIR/.rig-backup/.quarantine/$stamp/conflicts/$oldest" ]

  run python3 -c '
import json, os, sys
manifest = json.load(open(sys.argv[1]))
assert manifest["kind"] == "rig-upgrade-quarantine", manifest
entries = [e for e in manifest["entries"] if e["category"] == "conflict-run"]
assert len(entries) == 1, entries
entry = entries[0]
assert entry["state"] == "moved", entry
assert os.path.basename(entry["path"]) == sys.argv[2], entry
assert entry["sha256"] == sys.argv[3], entry
print("ok")
' "$CASE_DIR/.rig-backup/.quarantine/$stamp/manifest.json" "$oldest" "$original_hash" <<< "$output"
  [ "$output" = "ok" ]

  rig upgrade quarantine restore "$stamp" --json
  [ "$status" -eq 0 ]
  [ -d "$CASE_DIR/.rig/upgrade-conflicts/$oldest" ]
  [ ! -e "$CASE_DIR/.rig-backup/.quarantine/$stamp" ]
}

@test "retention: conflicts prune keeps the newest run and a layer-referenced conflict run" {
  local newest protected older kept
  newest="$(_id 0 7901)"
  protected="$(_id 30 7902)"
  older="$(_id 40 7903)"
  kept="$(_id 50 7904)"
  _seed_conflict_run "$newest" 0
  _seed_conflict_run "$protected" 30
  _seed_conflict_run "$older" 40
  _seed_conflict_run "$kept" 50

  mkdir -p "$CASE_DIR/.rig-backup/.layer-in-progress"
  python3 - "$CASE_DIR/.rig-backup/.layer-in-progress/decision.json" "$CASE_DIR" "$protected" <<'PY'
import json, os, sys
path, base, protected = sys.argv[1:4]
real = os.path.realpath(base)
document = {
    "version": 1,
    "state": "committed",
    "bases": [real],
    "finals": {},
    "conflict_run": protected,
    "id": "20261210_120000_4242",
}
with open(path, "w") as handle:
    json.dump(document, handle)
PY

  rig upgrade conflicts prune --keep 1 --older-than 0s --confirm --json
  [ "$status" -eq 0 ]

  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
newest, protected, older, kept = sys.argv[1:5]
by_name = {os.path.basename(e["path"]): e for e in d["plan"]
           if e["category"] == "conflict-run"}
assert by_name[newest]["decision"] == "exempt", by_name[newest]
assert "newest conflict run" in by_name[newest]["reason"], by_name[newest]
assert by_name[protected]["decision"] == "exempt", by_name[protected]
assert "layer transaction record" in by_name[protected]["reason"], by_name[protected]
assert by_name[older]["decision"] == "keep", by_name[older]
assert by_name[kept]["decision"] == "prune", by_name[kept]
print("ok")
' "$newest" "$protected" "$older" "$kept" <<< "$output"
  [ "$output" = "ok" ]

  [ -d "$CASE_DIR/.rig/upgrade-conflicts/$newest" ]
  [ -d "$CASE_DIR/.rig/upgrade-conflicts/$protected" ]
  [ -d "$CASE_DIR/.rig/upgrade-conflicts/$older" ]
  [ ! -e "$CASE_DIR/.rig/upgrade-conflicts/$kept" ]
}

@test "retention: the four subcommands are listed and answer --help" {
  rig --help
  [[ "$output" == *"upgrade reports prune"* ]] || return 1
  [[ "$output" == *"upgrade conflicts prune"* ]] || return 1
  [[ "$output" == *"upgrade backups prune"* ]] || return 1
  [[ "$output" == *"upgrade quarantine"* ]] || return 1

  rig upgrade reports --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"reports prune"* ]] || return 1

  rig upgrade conflicts --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"conflicts prune"* ]] || return 1

  rig upgrade conflicts prune --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: rig upgrade conflicts prune"* ]] || return 1

  rig upgrade reports list --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: rig upgrade reports list"* ]] || return 1

  rig upgrade quarantine --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: rig upgrade quarantine list"* ]] || return 1

  rig upgrade quarantine restore --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"quarantine restore STAMP"* ]] || return 1
}

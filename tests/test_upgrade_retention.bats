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

_seed_backup() {
  local id="$1" days="$2" base="${3:-$CASE_DIR}"
  mkdir -p "$base/.rig-backup/$id/.claude"
  printf 'backup payload for %s\n' "$id" > "$base/.rig-backup/$id/.claude/file.md"
  _touch_age "$base/.rig-backup/$id" "$days"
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

# ── Dry run is the default and writes nothing ───────────────────────────────

@test "retention: reports prune is a dry run by default and writes nothing" {
  _seed_twelve_old_reports
  local before
  before="$(find "$CASE_DIR" -mindepth 1 | sort)"

  rig upgrade reports prune --json
  [ "$status" -eq 0 ]

  run python3 -c '
import json, sys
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
import json, sys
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
import json, sys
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
import json, sys
d = json.loads(sys.stdin.read())
bypath = {e["path"]: e for e in d["plan"]}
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

@test "retention: backups prune exempts the journal, layer journal, named final dirs, preflight snapshots and unknown names" {
  local index protected named
  for index in 1 2 3 4 5 6 7 8; do
    _seed_backup "$(_id $((40 - index)) $((3000 + index)))" $((40 - index))
  done
  protected="$(_id 39 3500)"
  _seed_backup "$protected" 39
  mkdir -p "$CASE_DIR/.rig-backup/.in-progress"
  printf 'backup\t.claude/x.md\n' > "$CASE_DIR/.rig-backup/.in-progress/.journal"
  printf '{"finalized":["%s"]}\n' "$protected" > "$CASE_DIR/.rig-backup/.layer-in-progress"
  mkdir -p "$CASE_DIR/.rig-backup/preflight-snapshots/20260101_000000_1"
  mkdir -p "$CASE_DIR/.rig-backup/my-notes"
  printf 'my own notes\n' > "$CASE_DIR/.rig-backup/my-notes/README"

  # An in-progress transaction blocks the whole base: recovery first.
  rig upgrade backups prune --keep 1 --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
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
import json, sys
d = json.loads(sys.stdin.read())
bypath = {e["path"]: e for e in d["plan"]}
protected = sys.argv[1]
base = sys.argv[2]
entry = bypath["%s/.rig-backup/%s" % (base, protected)]
assert entry["decision"] == "exempt", entry
assert "layer-in-progress" in entry["reason"], entry
assert bypath["%s/.rig-backup/preflight-snapshots" % base]["decision"] == "exempt"
assert bypath["%s/.rig-backup/preflight-snapshots" % base]["category"] == "preflight-snapshot"
assert bypath["%s/.rig-backup/my-notes" % base]["decision"] == "exempt"
assert bypath["%s/.rig-backup/my-notes" % base]["category"] == "unknown"
assert d["counts"]["prune"] > 0, d["counts"]
print("ok")
' "$protected" "$CASE_REAL" <<< "$output"
  [ "$output" = "ok" ]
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
import json, sys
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
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["dry_run"] is False, d
assert d["stamp"], d
assert d["failed"] == [], d["failed"]
assert any(path.endswith(".json") for path in d["quarantined"]), d["quarantined"]
print(d["stamp"])
' <<< "$output"
  local stamp="$output"

  [ ! -e "$CASE_DIR/.rig/upgrade-reports/$OLDEST_REPORT.json" ]
  [ -f "$CASE_DIR/.rig-backup/.quarantine/$stamp/reports/$OLDEST_REPORT.json" ]
  [ -f "$CASE_DIR/.rig-backup/.quarantine/$stamp/manifest.json" ]

  rig upgrade quarantine list --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
stamp = sys.argv[1]
matches = [s for s in d["stashes"] if s["stamp"] == stamp]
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
  stamp="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["stamp"])' <<< "$output")"

  printf 'a new report now owns this name\n' > "$CASE_DIR/.rig/upgrade-reports/$OLDEST_REPORT.json"

  rig upgrade quarantine restore "$stamp" --json
  [ "$status" -eq 3 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False, d
assert any("destination exists again" in item["reason"] for item in d["refused"]), d["refused"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ "$(cat "$CASE_DIR/.rig/upgrade-reports/$OLDEST_REPORT.json")" = "a new report now owns this name" ]
  [ -f "$CASE_DIR/.rig-backup/.quarantine/$stamp/reports/$OLDEST_REPORT.json" ]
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
import json, sys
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
  stamp="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["stamp"])' <<< "$output")"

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
  [[ "$output" == *"--base and --include-global apply to backups"* ]] || return 1

  rig upgrade reports list
  [ "$status" -eq 64 ]
  [[ "$output" == *"unexpected upgrade reports subcommand"* ]] || return 1

  [ ! -e "$CASE_DIR/.rig-backup/.quarantine" ]
}

@test "retention: the three subcommands are listed and answer --help" {
  rig --help
  [[ "$output" == *"upgrade reports prune"* ]] || return 1
  [[ "$output" == *"upgrade backups prune"* ]] || return 1
  [[ "$output" == *"upgrade quarantine"* ]] || return 1

  rig upgrade reports --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"reports prune"* ]] || return 1

  rig upgrade quarantine --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: rig upgrade quarantine list"* ]] || return 1

  rig upgrade quarantine restore --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"quarantine restore STAMP"* ]] || return 1
}

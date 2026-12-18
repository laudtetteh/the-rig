#!/usr/bin/env bats
#
# tests/test_upgrade_rollback_part3.bats — Completed-upgrade rollback (issue #563).
#
# Run with: bats tests/test_upgrade_rollback_part3.bats
#
# Distinct from `install.sh --recover`, which restores an *interrupted*
# transaction from .rig-backup/.in-progress. This undoes one *completed*
# upgrade from the durable report that run wrote (issue #562), touching only
# the paths that report records as changed -- never the whole preflight
# snapshot, which would also revert unrelated work done since.
#
# The refusal tests matter more than the happy path: rollback writes to paths
# named in a file on disk, so it must refuse anything it cannot prove is still
# exactly as the upgrade left it.

# Issue #771 split this file once more: it measured ~14 minutes of wall clock
# and so bounded the entire CI matrix. The second half now lives in
# test_upgrade_rollback_part2.bats with the same header duplicated.
#
# Issue #1077 split the file again: it measured 578.7 s planned, more than
# half of a 15-minute shard on its own. Tests 18-30 moved verbatim into
# this file; setup(), teardown() and every helper live in this header so
# the file is self-contained. _aged_entry() was defined mid-file between
# tests and is lifted here for the retention test that uses it.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEMP_DIR="$(mktemp -d)"
  TEST_PROJECT="$TEMP_DIR/test-project"
  mkdir -p "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@test.com"
  git -C "$TEST_PROJECT" config user.name "Test"
}

teardown() {
  rm -rf "$TEMP_DIR"
}

_sha256() {
  # `command -v`, not `||` on the pipeline: a pipeline exits with awk's status
  # (0 even on empty input), so the fallback would never fire and this helper
  # would silently return "" -- turning every hash comparison into a vacuous
  # "" = "" pass.
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

run_installer() {
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --tracking repo \
    "$@"
}

rig() {
  run "$TEST_PROJECT/bin/rig" "$@"
}

# Make one Rig-owned file look like an older, UNMODIFIED install: replace its
# content and record that content as the manifest baseline. The next upgrade
# then genuinely updates it.
#
# Without this the fixture is far weaker than it looks: seeding and upgrading
# both run the same installer, so every template already matches and the only
# thing an upgrade has to do is the one customized file. Tests that manipulate
# some other path would find it absent from the report and assert nothing.
_age_file() {
  local rel="$1"
  local path="$TEST_PROJECT/$rel"
  [ -f "$path" ] || return 1
  printf '# aged fixture content for %s\n' "$rel" > "$path"
  local hash
  hash="$(_sha256 "$path")"
  python3 - "$TEST_PROJECT/.rig/memory/.rig-manifest" "$hash" "$rel" <<'PYEOF'
import sys
manifest, digest, rel = sys.argv[1:4]
suffix = "  " + rel
out = []
for line in open(manifest):
    out.append("%s  %s\n" % (digest, rel) if line.rstrip("\n").endswith(suffix) else line)
open(manifest, "w").writelines(out)
PYEOF
}

# Install, age a couple of Rig-owned files so the upgrade has real work,
# customize another, then upgrade — leaving one completed upgrade with a
# durable report to roll back.
#
# The seed uses `merge`, not `upgrade`: only the upgrade family writes reports,
# so seeding with `upgrade` would leave one behind and assertions about "the
# report this run wrote" would read the seed's instead.
_upgraded_project() {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  _age_file .claude/commands/rig-session-end.md
  _age_file .claude/hooks/pre-compact.sh
  printf '\n# local note\n' >> "$TEST_PROJECT/.claude/commands/rig-task.md"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy agent-upgrade
  [ "$status" -eq 0 ]
}

_rollback_id() {
  "$TEST_PROJECT/bin/rig" upgrade rollback --last --dry-run --json 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["rollback_id"])'
}

# ── Usage contract ───────────────────────────────────────────────────────────

# Split from test_upgrade_rollback.bats (issue #771): the original file
# ran ~14 minutes of wall clock and could not share a shard with anything,
# so it bounded the whole CI matrix. Tests are moved verbatim; setup(),
# teardown() and the helpers are duplicated deliberately so this file is
# self-contained and independently runnable.

# Issue #771: defined mid-file originally; lifted into the shared
# header so both split halves can call it.
_project_with_retired_legacy_hook() {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy skip
  [ "$status" -eq 0 ]
  local legacy="$TEST_PROJECT/.claude/hooks/session-end.sh"
  printf '# legacy Rig hook\n' > "$legacy"
  printf '%s  .claude/hooks/session-end.sh\n' "$(_sha256 "$legacy")" \
    >> "$TEST_PROJECT/.rig/memory/.rig-manifest"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [ ! -e "$legacy" ]
}

# Issue #771: defined mid-file originally; lifted into the shared
# header so both split halves can call it.
_latest_report() {
  ls "$TEST_PROJECT/.rig/upgrade-reports/"[0-9]*.json | tail -1
}

# Issue #771: defined mid-file originally; lifted into the shared
# header so both split halves can call it.
_project_with_created_file() {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  rm -f "$TEST_PROJECT/.claude/commands/rig-session-end.md"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.claude/commands/rig-session-end.md" ]
}

_aged_entry() {
  python3 -c '
import os, sys, time
stamp = time.time() - float(sys.argv[2]) * 86400
os.utime(sys.argv[1], (stamp, stamp))
' "$1" "$2"
}


# ── Retired artifacts are inside the rollback contract ───────────────────────

# An old install carrying the legacy session-end.sh hook, which the upgrade
# retires. Without a recorded `deleted` operation the removal would sit outside
# the rollback contract entirely: the backup exists, but nothing would ever
# restore it.

@test "rollback: a retired legacy hook is recorded as a deleted change" {
  _project_with_retired_legacy_hook

  local report
  report="$(ls "$TEST_PROJECT/.rig/upgrade-reports/"*.json | tail -1)"
  run python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
deleted = [c for c in d['changes'] if c['operation'] == 'deleted']
assert deleted, 'retirement was not recorded as a deleted change'
entry = deleted[0]
assert entry['path'].endswith('session-end.sh'), entry['path']
assert entry['before']['hash'], 'no pre-state hash to restore against'
assert 'backup_path' in entry, 'no backup recorded'
print('ok')
" "$report"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "rollback: restores a retired legacy hook" {
  _project_with_retired_legacy_hook
  local legacy="$TEST_PROJECT/.claude/hooks/session-end.sh"

  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id"
  [ "$status" -eq 0 ]

  [ -f "$legacy" ]
  grep -q "# legacy Rig hook" "$legacy"
}

@test "rollback: refuses to restore a retired path that was recreated since" {
  _project_with_retired_legacy_hook
  local legacy="$TEST_PROJECT/.claude/hooks/session-end.sh"
  printf '# deliberately put back by the user\n' > "$legacy"

  rig upgrade rollback --last --dry-run --json
  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
refused = [r for r in d['refused'] if r['path'].endswith('session-end.sh')]
assert refused, d['refused']
assert 'recreated since the upgrade' in refused[0]['reason'], refused
print('ok')
" <<< "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]

  grep -q "deliberately put back by the user" "$legacy"
}

# ── --last must not select a previous rollback's own report ──────────────────

@test "rollback: --last still selects the upgrade report after a rollback has run" {
  _upgraded_project
  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id"
  [ "$status" -eq 0 ]
  [ "$(ls "$TEST_PROJECT/.rig/upgrade-reports/rollback_${id}"_*.json | wc -l | tr -d ' ')" = "1" ]

  # "rollback_" sorts after any timestamp, so a naive newest-file pick would
  # select the rollback's own outcome document — which has no changes, making
  # a dry run print an empty plan and --confirm silently do nothing.
  rig upgrade rollback --last --dry-run --json
  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
assert d['rollback_id'] == sys.argv[1], (d['rollback_id'], sys.argv[1])
print('ok')
" "$id" <<< "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

# ── The report is untrusted input ────────────────────────────────────────────
#
# A report is a plain JSON file in the project. A user, another tool, or a
# report copied in from elsewhere can name any path at all, so every write the
# rollback performs must be anchored to THIS installation's own roots — which
# are computed from the running install, never read from the document.


@test "rollback: refuses a report written for another project target" {
  _upgraded_project
  local report id
  report="$(_latest_report)"
  id="$(python3 -c "import json; print(json.load(open('$report'))['rollback_id'])")"

  python3 - "$report" "$TEMP_DIR/other-project" <<'PYEOF'
import json
import sys

report, other = sys.argv[1:3]
with open(report) as handle:
    data = json.load(handle)
data["target"] = other
with open(report, "w") as handle:
    json.dump(data, handle)
PYEOF

  rig upgrade rollback --id "$id" --dry-run --json
  [ "$status" -eq 69 ]
  case "$output" in *"different project target"*) ;; *) return 1 ;; esac
}

@test "rollback: refuses a stealth report written for another Rig directory" {
  local rig_ext="$TEMP_DIR/rig-ext"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking stealth --rig-dir "$rig_ext" \
    --project-agent claude --strategy merge
  [ "$status" -eq 0 ]

  rm -f "$TEST_PROJECT/.claude/commands/rig-session-end.md"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name "TestProject" --tracking stealth --rig-dir "$rig_ext" \
    --project-agent claude --strategy agent-upgrade
  [ "$status" -eq 0 ]

  local report id
  report="$(ls "$rig_ext/upgrade-reports/"[0-9]*.json | tail -1)"
  id="$(python3 -c "import json; print(json.load(open('$report'))['rollback_id'])")"
  python3 - "$report" "$TEMP_DIR/other-rig" <<'PYEOF'
import json
import sys

report, other = sys.argv[1:3]
with open(report) as handle:
    data = json.load(handle)
data["rig_dir"] = other
data["tracking"] = "repo"
with open(report, "w") as handle:
    json.dump(data, handle)
PYEOF

  rig upgrade rollback --id "$id" --dry-run --json
  [ "$status" -eq 69 ]
  case "$output" in *"different Rig directory"*) ;; *) return 1 ;; esac
}

@test "rollback: refuses a change whose storage root is outside the project" {
  _upgraded_project
  mkdir -p "$TEMP_DIR/outside"
  printf 'ORIGINAL VICTIM CONTENT\n' > "$TEMP_DIR/outside/victim"
  printf 'ATTACKER CONTENT\n' > "$TEMP_DIR/evil-backup"

  python3 - "$(_latest_report)" "$TEMP_DIR" <<'PYEOF'
import hashlib, json, sys
report, temp = sys.argv[1:3]
with open(report) as fh:
    d = json.load(fh)
victim = temp + "/outside/victim"
backup = temp + "/evil-backup"
d["changes"].append({
    "operation": "modified",
    "storage_root": temp + "/outside",
    "path": "victim",
    "before": {"hash": hashlib.sha256(open(backup, "rb").read()).hexdigest(),
               "mode": "644", "type": "file"},
    "after": {"hash": hashlib.sha256(open(victim, "rb").read()).hexdigest(),
              "mode": "644", "type": "file"},
    "backup_path": backup,
})
with open(report, "w") as fh:
    json.dump(d, fh)
PYEOF

  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id" --json

  # The file outside the project must be untouched.
  grep -q "ORIGINAL VICTIM CONTENT" "$TEMP_DIR/outside/victim"
  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
assert any('outside this project' in r['reason'] for r in d['refused']), d['refused']
print('ok')
" <<< "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "rollback: refuses a forged backup path elsewhere inside the project" {
  _upgraded_project
  local report victim payload
  report="$(_latest_report)"
  victim="$TEST_PROJECT/.claude/commands/rig-session-end.md"
  payload="$TEST_PROJECT/payload.txt"
  printf 'ATTACKER PAYLOAD\n' > "$payload"

  python3 - "$report" "$TEST_PROJECT" "$victim" "$payload" <<'PYEOF'
import hashlib, json, sys
report, root, victim, payload = sys.argv[1:5]
with open(report) as fh:
    d = json.load(fh)
d["changes"] = [{
    "operation": "modified",
    "storage_root": root,
    "path": ".claude/commands/rig-session-end.md",
    "before": {"hash": hashlib.sha256(open(payload, "rb").read()).hexdigest(),
               "mode": "644", "type": "file"},
    "after": {"hash": hashlib.sha256(open(victim, "rb").read()).hexdigest(),
              "mode": "644", "type": "file"},
    "backup_path": payload,
}]
with open(report, "w") as fh:
    json.dump(d, fh)
PYEOF

  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id" --json
  local rollback_output="$output"

  run grep -q "ATTACKER PAYLOAD" "$victim"
  [ "$status" -ne 0 ]
  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
assert any('not in this upgrade' in r['reason'] for r in d['refused']), d['refused']
print('ok')
" <<< "$rollback_output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "rollback: refuses a forged created path outside the Rig surface" {
  _upgraded_project
  local report victim
  report="$(_latest_report)"
  victim="$TEST_PROJECT/app.txt"
  printf 'application data\n' > "$victim"

  python3 - "$report" "$TEST_PROJECT" "$victim" <<'PYEOF'
import hashlib, json, sys
report, root, victim = sys.argv[1:4]
with open(report) as fh:
    d = json.load(fh)
d["changes"] = [{
    "operation": "created",
    "storage_root": root,
    "path": "app.txt",
    "before": {"hash": None, "mode": None, "type": "absent"},
    "after": {"hash": hashlib.sha256(open(victim, "rb").read()).hexdigest(),
              "mode": "644", "type": "file"},
    "absent_before": True,
}]
with open(report, "w") as fh:
    json.dump(d, fh)
PYEOF

  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id" --json
  local rollback_output="$output"

  grep -q "application data" "$victim"
  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
assert any('not a Rig-managed rollback target' in r['reason'] for r in d['refused']), d['refused']
print('ok')
" <<< "$rollback_output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "rollback: refuses a forged modified path outside the Rig surface" {
  _upgraded_project
  local report victim backup id
  report="$(_latest_report)"
  victim="$TEST_PROJECT/app.txt"
  printf 'application data\n' > "$victim"
  id="$(_rollback_id)"
  backup="$TEST_PROJECT/.rig-backup/$id/app.txt"
  mkdir -p "$(dirname "$backup")"
  printf 'ATTACKER PAYLOAD\n' > "$backup"

  python3 - "$report" "$TEST_PROJECT" "$victim" "$backup" <<'PYEOF'
import hashlib, json, sys
report, root, victim, backup = sys.argv[1:5]
with open(report) as fh:
    d = json.load(fh)
d["changes"] = [{
    "operation": "modified",
    "storage_root": root,
    "path": "app.txt",
    "before": {"hash": hashlib.sha256(open(backup, "rb").read()).hexdigest(),
               "mode": "644", "type": "file"},
    "after": {"hash": hashlib.sha256(open(victim, "rb").read()).hexdigest(),
              "mode": "644", "type": "file"},
    "backup_path": backup,
}]
with open(report, "w") as fh:
    json.dump(d, fh)
PYEOF

  rig upgrade rollback --id "$id" --confirm "$id" --json
  local rollback_output="$output"

  grep -q "application data" "$victim"
  run grep -q "ATTACKER PAYLOAD" "$victim"
  [ "$status" -ne 0 ]
  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
assert any('not a Rig-managed rollback target' in r['reason'] for r in d['refused']), d['refused']
print('ok')
" <<< "$rollback_output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "rollback: refuses an operation it does not understand instead of restoring blind" {
  _upgraded_project
  # rig-session-end.md, not rig-task.md: task.md converges to identical bytes here, so it is
  # correctly dropped from the report as a no-op and would not be in the plan.
  local victim="$TEST_PROJECT/.claude/commands/rig-session-end.md"
  printf 'MY IMPORTANT WORK WRITTEN AFTER THE UPGRADE\n' > "$victim"

  # An unhandled operation must not skip the "unchanged since the upgrade"
  # guard. mode-only and manifest-only are declared in the report schema but
  # emitted by nothing, so a reader that ignores them silently overwrites work.
  python3 - "$(_latest_report)" <<'PYEOF'
import json, sys
report = sys.argv[1]
with open(report) as fh:
    d = json.load(fh)
for change in d["changes"]:
    if change["path"].endswith("commands/rig-session-end.md"):
        change["operation"] = "mode-only"
with open(report, "w") as fh:
    json.dump(d, fh)
PYEOF

  local id; id="$(_rollback_id)"
  rig upgrade rollback --id "$id" --confirm "$id" --json

  grep -q "MY IMPORTANT WORK WRITTEN AFTER THE UPGRADE" "$victim"
  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
refused = [r for r in d['refused'] if r['path'].endswith('commands/rig-session-end.md')]
assert refused, d['refused']
assert 'unsupported operation' in refused[0]['reason'], refused
# Other aged files in this fixture legitimately restore; what matters is that
# the path with the unrecognised operation was not touched.
assert not any(p.endswith('commands/rig-session-end.md') for p in d['restored']), d['restored']
print('ok')
" <<< "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "rollback: refuses a report whose schema version it does not support" {
  _upgraded_project
  python3 - "$(_latest_report)" <<'PYEOF'
import json, sys
report = sys.argv[1]
with open(report) as fh:
    d = json.load(fh)
d["schema_version"] = 99
with open(report, "w") as fh:
    json.dump(d, fh)
PYEOF

  rig upgrade rollback --last --dry-run
  [ "$status" -ne 0 ]
  [[ "$output" == *"schema_version"* ]] || return 1
}

# ── Flag handling ────────────────────────────────────────────────────────────

# ── Retention coexistence (issue #928) ───────────────────────────────────────
# Retention must never trade away the rollback path it coexists with. A
# confirmed prune keeps the newest report (the one --last selects) and the
# finalized backup directory that report's changes were taken from, so a
# rollback still plans cleanly after both prunes have run.

@test "retention: confirmed prunes keep the report and backup a rollback still needs" {
  _upgraded_project
  local report_id index id dir
  report_id="$(_rollback_id)"

  # Twelve aged reports and six aged backup transactions, so both default keep
  # budgets (10 and 5) have real candidates to move.
  for index in 1 2 3 4 5 6 7 8 9 10 11 12; do
    id="$(printf '202001%02d_000000_%d' "$index" "$((90000 + index))")"
    printf '{"schema_version":1,"rollback_id":"%s","changes":[]}\n' "$id" \
      > "$TEST_PROJECT/.rig/upgrade-reports/$id.json"
    _aged_entry "$TEST_PROJECT/.rig/upgrade-reports/$id.json" 30
  done
  for index in 1 2 3 4 5 6; do
    id="$(printf '202002%02d_000000_%d' "$index" "$((91000 + index))")"
    dir="$TEST_PROJECT/.rig-backup/$id"
    mkdir -p "$dir/.claude"
    printf 'aged backup %s\n' "$id" > "$dir/.claude/file.md"
    _aged_entry "$dir" 30
  done

  rig upgrade reports prune --confirm
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.rig/upgrade-reports/$report_id.json" ]
  [ -d "$TEST_PROJECT/.rig/upgrade-reports/$report_id.metadata" ]

  rig upgrade backups prune --confirm
  [ "$status" -eq 0 ]
  [ -d "$TEST_PROJECT/.rig-backup/$report_id" ]

  rig upgrade rollback --last --dry-run --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["rollback_id"] == sys.argv[1], d
assert d["refused"] == [], d["refused"]
print("ok")
' "$report_id" <<< "$output"
  [ "$output" = "ok" ]
}

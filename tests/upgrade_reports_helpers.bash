#!/usr/bin/env bash
#
# tests/upgrade_reports_helpers.bash -- shared header for test_upgrade_reports.bats
# and test_upgrade_reports_part2.bats.
#
# The two files are one logical suite (durable upgrade reports, issue #562).
# They were split at a section boundary so each half can run in its own macOS
# portability job (issue #1093: the unsplit file held one job at ~18 minutes of
# macOS runtime, well over the ~15-minute job target). Part 1 covers when and
# where a report is written; part 2 covers what it contains and the backup
# contract. Both files `load` this header instead of carrying duplicate copies,
# so the halves cannot drift apart and each remains fully self-contained and
# independently runnable.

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

run_installer() {
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --tracking repo \
    "$@"
}

run_installer_stealth() {
  run bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" \
    --project-name "TestProject" \
    --tracking stealth \
    --rig-dir "$1" \
    "$@"
}

_sha256() {
  { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1"; } | awk '{print $1}'
}

# Make one Rig-owned file look like an older, UNMODIFIED install: replace its
# content and record that content as the manifest baseline, so the next upgrade
# genuinely updates it.
#
# Seeding and upgrading both run the same installer, so without this every
# template already matches and the only change in the report is the single
# customized file — which would make the `all(...)` assertions below true over
# a one-element list and hide whole classes of defect.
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

# Install once, age a few Rig-owned files, then customize another, so the next
# run has real multi-file work.
#
# The seed deliberately uses `merge`, not `upgrade`: only the upgrade family
# writes reports, so seeding with `upgrade` would leave a report behind and
# every assertion about "the report this run wrote" would read the seed's.
_seed_project() {
  run_installer --strategy merge
  [ "$status" -eq 0 ]
  _age_file .claude/commands/rig-session-end.md
  _age_file .claude/hooks/pre-compact.sh
  _age_file .rig/processes/POST_MERGE_WORKFLOW.md
  printf '\n# local note\n' >> "$TEST_PROJECT/.claude/commands/rig-task.md"
}

# Newest report: reports are named by timestamp, and a test may legitimately
# produce more than one.
_report_file() {
  ls "$TEST_PROJECT/.rig/upgrade-reports/"*.json 2>/dev/null | tail -1
}

_report_count() {
  ls "$TEST_PROJECT/.rig/upgrade-reports/"*.json 2>/dev/null | wc -l | tr -d ' '
}

# install.sh records the report path from its `cd … && pwd -P` --target
# resolution, so a mktemp path under /var/folders/… on macOS is recorded as
# /private/var/folders/… . Resolve the expected path the same way (#1071).
_physical_path() {
  (cd "$(dirname "$1")" && printf '%s/%s\n' "$(pwd -P)" "$(basename "$1")")
}

# The expression is interpolated into the script body rather than passed as
# argv: a set/dict literal contains spaces and commas, which the shell would
# split into separate arguments.
_report_field() {
  python3 -c "
import json
d = json.load(open('$(_report_file)'))
print($1)
"
}

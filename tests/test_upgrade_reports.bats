#!/usr/bin/env bats
#
# tests/test_upgrade_reports.bats -- durable upgrade reports: when and where a
# report is written (part 1 of 2, issue #562)
#
# Split from a single 28-test file so each half fits one macOS portability job
# (issue #1093). This half is the stdout/strategy contract: agent-plan stays
# zero-write, a completed apply writes exactly one report, and the classic
# strategy writes one too. The report's schema, fields, backups and privacy
# rules are in tests/test_upgrade_reports_part2.bats.
#
# Every @test block is a byte-identical move. setup(), teardown(),
# run_installer(), _seed_project() and the report readers live in
# tests/upgrade_reports_helpers.bash, which both halves load.
#
# Run with: bats tests/test_upgrade_reports.bats

load upgrade_reports_helpers

# ── agent-plan stays zero-write ──────────────────────────────────────────────

@test "upgrade report: agent-plan writes no report at all" {
  _seed_project

  run_installer --strategy agent-plan
  [ ! -d "$TEST_PROJECT/.rig/upgrade-reports" ]
}

@test "upgrade report: agent-plan stdout carries no report_path or rollback_id" {
  _seed_project

  run_installer --strategy agent-plan
  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
print('report_path' in d or 'rollback_id' in d)
" <<< "$output"
  [ "$output" = "False" ]
}

@test "upgrade report: agent-upgrade stdout omits rollback_id when no report was written" {
  run_installer --strategy merge
  [ "$status" -eq 0 ]

  printf '\n# local customization that converges to no net template change\n' \
    >> "$TEST_PROJECT/.claude/hooks/pre-tool.sh"

  run_installer --strategy agent-upgrade
  [ "$status" -eq 0 ]
  [ ! -d "$TEST_PROJECT/.rig/upgrade-reports" ]

  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
print('report_path' in d or 'rollback_id' in d)
" <<< "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "False" ]
}

# ── A completed apply run writes one ─────────────────────────────────────────

@test "upgrade report: a completed apply run writes exactly one report" {
  _seed_project

  run_installer --strategy agent-upgrade
  [ "$status" -eq 0 ]

  [ -d "$TEST_PROJECT/.rig/upgrade-reports" ]
  [ "$(_report_count)" = "1" ]
}

@test "upgrade report: stdout stays one JSON document and gains report_path and rollback_id" {
  _seed_project

  run_installer --strategy agent-upgrade
  [ "$status" -eq 0 ]

  # Exactly one machine-readable document, no extra narration around it.
  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
assert d['report_path'], 'missing report_path'
assert d['rollback_id'], 'missing rollback_id'
print('ok')
" <<< "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "upgrade report: stdout report_path names the file that was written" {
  _seed_project

  run_installer --strategy agent-upgrade
  local reported
  reported="$(python3 -c "
import json, sys
print(json.loads(sys.stdin.read())['report_path'])
" <<< "$output")"

  [ -f "$reported" ]
  [ "$(_physical_path "$reported")" = "$(_physical_path "$(_report_file)")" ]
}

@test "upgrade report: stealth tracking writes the report under the external Rig dir" {
  local rig_ext="$TEMP_DIR/rig-ext"
  run_installer_stealth "$rig_ext" --strategy merge
  [ "$status" -eq 0 ]
  rm -f "$TEST_PROJECT/.claude/commands/rig-session-end.md"

  run_installer_stealth "$rig_ext" --strategy agent-upgrade
  [ "$status" -eq 0 ]

  [ -d "$rig_ext/upgrade-reports" ]
  [ ! -d "$TEST_PROJECT/.rig/upgrade-reports" ]
  [ "$(ls "$rig_ext/upgrade-reports/"*.json | wc -l | tr -d ' ')" = "1" ]
  run python3 -c "
import json, os, sys
d = json.load(open(sys.argv[1]))
assert d['tracking'] == 'stealth', d['tracking']
assert d['target'] == os.path.realpath(sys.argv[3]), (d['target'], sys.argv[3])
assert d['rig_dir'] == os.path.realpath(sys.argv[2]), (d['rig_dir'], sys.argv[2])
print('ok')
" "$(ls "$rig_ext/upgrade-reports/"*.json | tail -1)" "$rig_ext" "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

# ── Classic upgrade ──────────────────────────────────────────────────────────

@test "upgrade report: classic upgrade strategy also writes a report" {
  _seed_project

  run_installer --strategy upgrade
  [ "$status" -eq 0 ]

  [ -f "$(_report_file)" ]
}

@test "upgrade report: classic upgrade summary points at the report and rollback" {
  _seed_project

  run_installer --strategy upgrade
  [[ "$output" == *"Upgrade report:"* ]] || return 1
  [[ "$output" == *"rig upgrade rollback"* ]] || return 1
}

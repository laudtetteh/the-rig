#!/usr/bin/env bats
#
# tests/test_upgrade_global_report.bats — global-layer upgrade report (#721).
#
# Run with: bats tests/test_upgrade_global_report.bats
#
# A global upgrade writes its own report under $HOME/.rig/upgrade-reports. It is
# deliberately NOT a project report: `rig upgrade rollback` resolves every
# storage root under the project and refuses anything else, and the 2026-12-10
# owner decision forbids one report from carrying both trust domains.
#
# Which assertions prove the change: every positive case here fails on a tree
# without the global writer, because no such report exists at all. The two
# negative cases (fresh install, refused run) are guards: they also pass before
# the change, and they exist so a future writer cannot start reporting a first
# install or a run that refused before touching anything.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
  GLOBAL_REPORTS="$TEST_HOME/.rig/upgrade-reports"
  # Ambient provider overrides would aim the run at the caller's real roots and
  # let the Codex cases write outside the sandbox. Same rule as
  # tests/test_provider_config_dirs.bats. The two terminal markers are cleared
  # too so the notification channel is decided only by the TERM_PROGRAM a test
  # sets, not by the terminal this suite happens to run in.
  unset CLAUDE_CONFIG_DIR CODEX_HOME KITTY_WINDOW_ID GHOSTTY_RESOURCES_DIR
}

teardown() { rm -rf "$TEST_ROOT"; }

run_global() {
  local agents="$1" strategy="$2"
  shift 2
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only \
    --global-agent "$agents" --strategy "$strategy" "$@"
}

# Both layers in one run: the project report is the one that must stay
# project-only, so it is only produced by this shape.
run_combined() {
  local strategy="$1"
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --target "$TEST_PROJECT" --tracking repo --project-agent claude \
    --global-agent "${GLOBAL_AGENTS:-claude}" --project-name Test \
    --base-branch main --strategy "$strategy"
}

_sha256() {
  { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1"; } | awk '{print $1}'
}

# Make one installed file look like an older, UNMODIFIED install: replace its
# content and record that content as the manifest baseline, so the next upgrade
# genuinely rewrites it. Without this the upgrade would converge and write no
# report at all.
_age_file() {
  local path="$1" manifest="$2" rel="$3"
  [ -f "$path" ] || return 1
  printf '# aged fixture content for %s\n' "$rel" > "$path"
  local hash
  hash="$(_sha256 "$path")"
  python3 - "$manifest" "$hash" "$rel" <<'PYEOF'
import sys
manifest, digest, rel = sys.argv[1:4]
suffix = "  " + rel
out = []
for line in open(manifest):
    out.append("%s  %s\n" % (digest, rel) if line.rstrip("\n").endswith(suffix) else line)
open(manifest, "w").writelines(out)
PYEOF
}

age_claude_global() {
  _age_file "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md" \
    "$TEST_HOME/.claude/.rig-global-manifest" "skills/rig-review-basics/SKILL.md"
}

age_codex_global() {
  _age_file "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md" \
    "$TEST_HOME/.agents/.rig-global-manifest" ".agents/skills/rig-review-basics/SKILL.md"
}

age_project() {
  _age_file "$TEST_PROJECT/.claude/commands/rig-session-end.md" \
    "$TEST_PROJECT/.rig/memory/.rig-manifest" ".claude/commands/rig-session-end.md"
}

_report_count() {
  ls "$GLOBAL_REPORTS"/*.json 2>/dev/null | wc -l | tr -d ' '
}

_report_file() {
  ls "$GLOBAL_REPORTS"/*.json 2>/dev/null | tail -1
}

# The expression is interpolated into the script body: a dict/list literal
# contains spaces and commas, which the shell would split into arguments.
_global_field() {
  python3 -c "
import json
d = json.load(open('$(_report_file)'))
print($1)
"
}

# ── One report per global upgrade ────────────────────────────────────────────

@test "a customized Claude global skill converges with agent-upgrade" {
  run_global claude merge
  [ "$status" -eq 0 ]
  local skill="$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md"
  [ -f "$skill" ]
  printf '\nlocal skill note\n' >> "$skill"

  run_global claude agent-upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -Fq 'local skill note' "$skill"
  grep -Fq '# Skill: rig-review-basics' "$skill"
}

@test "global report: a global-only upgrade writes exactly one report under HOME/.rig" {
  run_global claude merge
  [ "$status" -eq 0 ]
  [ ! -d "$GLOBAL_REPORTS" ]
  age_claude_global

  run_global claude upgrade
  [ "$status" -eq 0 ]

  [ -d "$GLOBAL_REPORTS" ]
  [ "$(_report_count)" = "1" ]
  # The project's report directory is never involved in a global-only run.
  [ ! -d "$TEST_PROJECT/.rig/upgrade-reports" ]
}

@test "global report: the document names the layer, both roots, and its origin" {
  run_global claude merge
  [ "$status" -eq 0 ]
  age_claude_global

  run_global claude upgrade
  [ "$status" -eq 0 ]

  [ "$(_global_field "d['schema_version']")" = "1" ]
  [ "$(_global_field "d['layer']")" = "global" ]
  [ "$(_global_field "sorted(d['roots'])")" = "['claude', 'codex']" ]
  # Both provider roots are always named, whether or not they changed.
  [ "$(_global_field "d['roots']['claude']['path']")" = "$TEST_HOME/.claude" ]
  [ "$(_global_field "d['roots']['codex']['path']")" = "$TEST_HOME/.agents" ]
  [ "$(_global_field "d['roots']['codex']['selected']")" = "False" ]
  # A global-only run has no project target; the invocation directory is the
  # origin it can honestly report.
  [ "$(_global_field "d['origin_project']['target']")" = "None" ]
  run python3 -c "
import json, os, sys
origin = json.load(open(sys.argv[1]))['origin_project']['invoked_from']
assert origin, origin
assert os.path.realpath(origin) == os.path.realpath(os.environ['PWD']), origin
print('ok')
" "$(_report_file)"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
  [ "$(_global_field "d['version']['after']")" = "$(cat "$REPO_ROOT/VERSION")" ]
  [ "$(_global_field "d['status']")" = "success" ]
}

@test "global report: the artifact list carries before/after state and a live backup" {
  run_global claude merge
  [ "$status" -eq 0 ]
  age_claude_global

  run_global claude upgrade
  [ "$status" -eq 0 ]

  [ "$(_global_field "len(d['changes'])")" = "1" ]
  [ "$(_global_field "d['changes'][0]['operation']")" = "modified" ]
  [ "$(_global_field "d['changes'][0]['provider_root']")" = "claude" ]
  [ "$(_global_field "d['changes'][0]['path']")" = "skills/rig-review-basics/SKILL.md" ]
  [ "$(_global_field "d['changes'][0]['before']['type']")" = "file" ]
  [ "$(_global_field "d['changes'][0]['after']['type']")" = "file" ]
  # The pre-state backup must still exist at the path the report names: it is
  # written under .rig-backup/.in-progress and renamed when the layer finalizes.
  run python3 -c "
import json, os, sys
entry = json.load(open(sys.argv[1]))['changes'][0]
path = entry.get('backup_path')
assert path, entry
assert '.in-progress' not in path, path
assert os.path.isfile(path), path
print('ok')
" "$(_report_file)"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
  # before/after differ, so the record is a real change and not a no-op.
  [ "$(_global_field "d['changes'][0]['before']['hash'] != d['changes'][0]['after']['hash']")" = "True" ]
}

@test "global report: a migrated pre-split brain is backed up and global rollback accepts it" {
  run_global claude merge
  [ "$status" -eq 0 ]
  python3 - "$TEST_HOME/.claude/.rig-state.json" <<'PYEOF'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["installer_version"] = "1.32.1"
json.dump(data, open(path, "w"), sort_keys=True, separators=(",", ":"))
PYEOF
  cp "$REPO_ROOT/tests/fixtures/global-brain-v1.32.1.md" "$TEST_HOME/.claude/CLAUDE.md"

  run_global claude upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  run python3 -c "
import json, os, sys
doc = json.load(open(sys.argv[1]))
entry = [c for c in doc['changes'] if c['path'] == '.claude/CLAUDE.md']
assert len(entry) == 1, doc['changes']
entry = entry[0]
assert entry['operation'] == 'modified', entry
assert entry['before']['type'] == 'file', entry
assert not entry.get('backup_missing'), entry
assert entry.get('backup_path') and os.path.isfile(entry['backup_path']), entry
print('ok')
" "$(_report_file)"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "ok" ]

  mkdir -p "$TEST_PROJECT/bin"
  cp "$REPO_ROOT/templates/project/bin/rig" "$TEST_PROJECT/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$TEST_PROJECT/bin/rig-path.py"
  chmod +x "$TEST_PROJECT/bin/rig"
  run bash -c 'cd "$1" && env HOME="$2" "$PWD/bin/rig" upgrade rollback --global --last --dry-run --json' \
    _ "$TEST_PROJECT" "$TEST_HOME"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run python3 -c '
import json, sys
doc = json.loads(sys.stdin.read())
assert doc["ok"] is True, doc
assert ".claude/CLAUDE.md" in [item["path"] for item in doc["would_restore"]], doc
print("ok")
' <<< "$output"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "ok" ]
}

@test "global report: the metadata directory is 0700 and the report is 0600" {
  run_global claude merge
  [ "$status" -eq 0 ]
  age_claude_global

  run_global claude upgrade
  [ "$status" -eq 0 ]

  local metadata
  metadata="$(ls -d "$GLOBAL_REPORTS"/*.metadata | tail -1)"
  [ -d "$metadata" ]
  [ "$(mode_of "$GLOBAL_REPORTS")" = "700" ]
  [ "$(mode_of "$metadata")" = "700" ]
  [ "$(mode_of "$(_report_file)")" = "600" ]
  # The pre-run and post-run manifest pairs are both preserved, per root.
  [ -f "$metadata/claude/.rig-global-manifest" ]
  [ -f "$metadata/claude/.rig-global-manifest.json" ]
  [ -f "$metadata/claude/.rig-global-manifest.after" ]
  [ -f "$metadata/claude/.rig-global-manifest.after.json" ]
}

mode_of() {
  if stat -c '%a' "$1" >/dev/null 2>&1; then
    stat -c '%a' "$1"
  else
    stat -f '%Lp' "$1"
  fi
}

# ── Provider selections ──────────────────────────────────────────────────────

@test "global report: Claude-only records only the Claude root as changed" {
  run_global claude merge
  [ "$status" -eq 0 ]
  age_claude_global

  run_global claude upgrade
  [ "$status" -eq 0 ]

  [ "$(_global_field "d['provider_selection']")" = "['claude']" ]
  [ "$(_global_field "d['roots']['claude']['selected']")" = "True" ]
  [ "$(_global_field "d['roots']['claude']['changed']")" = "True" ]
  [ "$(_global_field "d['roots']['codex']['selected']")" = "False" ]
  [ "$(_global_field "d['roots']['codex']['changed']")" = "False" ]
  [ "$(_global_field "sorted({c['provider_root'] for c in d['changes']})")" = "['claude']" ]
}

@test "global report: Codex-only records only the Codex root as changed" {
  run_global codex merge
  [ "$status" -eq 0 ]
  age_codex_global

  run_global codex upgrade
  [ "$status" -eq 0 ]

  [ "$(_global_field "d['provider_selection']")" = "['codex']" ]
  [ "$(_global_field "d['roots']['claude']['selected']")" = "False" ]
  [ "$(_global_field "d['roots']['claude']['changed']")" = "False" ]
  [ "$(_global_field "d['roots']['codex']['selected']")" = "True" ]
  [ "$(_global_field "d['roots']['codex']['changed']")" = "True" ]
  [ "$(_global_field "d['roots']['codex']['instruction_root']")" = "$TEST_HOME/.codex" ]
  [ "$(_global_field "sorted({c['provider_root'] for c in d['changes']})")" = "['codex']" ]
  [ "$(_global_field "[c['path'] for c in d['changes']]")" = "['.agents/skills/rig-review-basics/SKILL.md']" ]
}

@test "global report: both providers record two changed roots and their own artifacts" {
  run_global both merge
  [ "$status" -eq 0 ]
  age_claude_global
  age_codex_global

  run_global both upgrade
  [ "$status" -eq 0 ]

  [ "$(_global_field "d['provider_selection']")" = "['claude', 'codex']" ]
  [ "$(_global_field "d['roots']['claude']['changed']")" = "True" ]
  [ "$(_global_field "d['roots']['codex']['changed']")" = "True" ]
  [ "$(_global_field "sorted({c['provider_root'] for c in d['changes']})")" = "['claude', 'codex']" ]
  [ "$(_global_field "sorted(c['storage_root'] == \"$TEST_HOME/.claude\" for c in d['changes'])")" = "[False, True]" ]
}

# ── Agent JSON report pointers ───────────────────────────────────────────────

@test "global report: global-only agent-upgrade JSON exposes report_path and rollback_id" {
  run_global claude merge
  [ "$status" -eq 0 ]
  age_claude_global

  run_global claude agent-upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  run python3 -c "
import json, os, sys
d = json.loads(sys.stdin.read())
assert d.get('report_path'), d
assert d.get('rollback_id'), d
assert os.path.isfile(d['report_path']), d['report_path']
assert os.path.realpath(d['report_path']) == os.path.realpath(sys.argv[1]), (d['report_path'], sys.argv[1])
report = json.load(open(d['report_path']))
assert report['layer'] == 'global', report
assert report['rollback_id'] == d['rollback_id'], (report['rollback_id'], d['rollback_id'])
assert os.path.basename(d['report_path']) == d['rollback_id'] + '.json', d['report_path']
print('ok')
" "$(_report_file)" <<< "$output"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "ok" ]
}

@test "global report: global-only agent-upgrade JSON omits report pointers when no report is written" {
  run_global claude merge
  [ "$status" -eq 0 ]

  run_global claude agent-upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -d "$GLOBAL_REPORTS" ]

  run python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
assert 'report_path' not in d and 'rollback_id' not in d, d
print('ok')
" <<< "$output"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "ok" ]
}

@test "global report: .rig-new sidecar reconciles report changes with agent summary counters" {
  run_global claude merge
  [ "$status" -eq 0 ]
  # A customized global brain makes the pre-split migration write the current
  # template as CLAUDE.md.rig-new. Clear its recorded migration so the chain
  # runs again and creates the sidecar on this upgrade.
  printf '\n# customized global brain\n' >> "$TEST_HOME/.claude/CLAUDE.md"
  python3 - "$TEST_HOME/.claude/.rig-state.json" <<'PYEOF'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["migrations"] = [m for m in data.get("migrations", [])
                      if "0001-pre-split-global-brain" not in m]
json.dump(data, open(path, "w"), indent=2)
PYEOF
  age_claude_global

  run_global claude agent-upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  run python3 -c "
import json, os, sys
d = json.loads(sys.stdin.read())
assert d.get('report_path') and d.get('rollback_id'), d
report = json.load(open(d['report_path']))
summary = d['summary']
sidecars = [c for c in report['changes'] if c['path'].endswith('.rig-new')]
manifest_changes = [c for c in report['changes'] if not c['path'].endswith('.rig-new')]
assert [c['path'] for c in sidecars] == ['.claude/CLAUDE.md.rig-new'], report['changes']
sidecar = sidecars[0]
assert sidecar['operation'] == 'created', sidecar
assert sidecar['absence_proof'] == 'lstat', sidecar
assert sidecar['provider_root'] == 'claude', sidecar
# Sidecars are report-only rollback changes: never manifest-classified
# artifacts, so they are absent from artifacts[] and summary counters.
assert not any(a['path'].endswith('.rig-new') for a in d['artifacts']), d['artifacts']
mutating = (summary['updated'] + summary['merged'] + summary['converged']
            + summary['converged_partial'] + summary['removed_obsolete'])
assert mutating == 1, summary
assert [c['path'] for c in manifest_changes] == ['skills/rig-review-basics/SKILL.md'], manifest_changes
assert len(report['changes']) == mutating + len(sidecars) == 2, report['changes']
# The per-root artifact_count counts every changes[] entry for the root,
# including the report-recorded sidecar.
assert report['roots']['claude']['artifact_count'] == 2, report['roots']['claude']
print('ok')
" <<< "$output"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "ok" ]
}

# ── The two reports never mix ────────────────────────────────────────────────

@test "global report: a project report from the same run carries no global path" {
  GLOBAL_AGENTS=claude run_combined merge
  [ "$status" -eq 0 ]
  age_project
  age_claude_global

  GLOBAL_AGENTS=claude run_combined agent-upgrade
  [ "$status" -eq 0 ]
  local combined_json="$output"

  # Both reports exist, one per layer, in their own directories.
  [ "$(_report_count)" = "1" ]
  local project_reports
  project_reports="$(ls "$TEST_PROJECT/.rig/upgrade-reports/"*.json 2>/dev/null | wc -l | tr -d ' ')"
  [ "$project_reports" = "1" ]

  # The combined agent result prefers the project report when one was written;
  # a combined run where only the global layer mutated falls back to the
  # global report instead.
  run python3 -c "
import json, os, sys
d = json.loads(sys.argv[1])
assert d.get('report_path') and d.get('rollback_id'), d
assert os.path.realpath(d['report_path']) == os.path.realpath(sys.argv[2]), (d['report_path'], sys.argv[2])
assert os.path.basename(d['report_path'])[:-5] == d['rollback_id'], d
print('ok')
" "$combined_json" "$(ls "$TEST_PROJECT/.rig/upgrade-reports/"*.json | tail -1)"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "ok" ]

  run python3 -c "
import json, os, sys
report = json.load(open(sys.argv[1]))
project = os.path.realpath(sys.argv[2])
home = os.path.realpath(sys.argv[3])
assert report.get('layer') is None, report.get('layer')
roots = {entry['storage_root'] for entry in report['changes']}
# No mutation may be rooted at, or under, the global layer's HOME.
global_paths = [p for p in roots if p == home or p.startswith(home + os.sep)]
assert not global_paths, global_paths
assert roots and all(p == project or p.startswith(project + os.sep) for p in roots), roots
# Global-only relative paths never appear in a project report either.
assert not any(entry['path'].startswith('skills/') or entry['path'].startswith('rig-rules/')
               for entry in report['changes']), report['changes']
print('ok')
" "$(ls "$TEST_PROJECT/.rig/upgrade-reports/"*.json | tail -1)" "$TEST_PROJECT" "$TEST_HOME"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "ok" ]

  # The global report records the origin project for audit, not authorization.
  [ "$(_global_field "d['origin_project']['target']")" = "$(cd "$TEST_PROJECT" && pwd -P)" ]
  [ "$(_global_field "d['layer']")" = "global" ]
}

@test "global report: combined run with only the global layer mutated points at the global report" {
  GLOBAL_AGENTS=claude run_combined merge
  [ "$status" -eq 0 ]
  # Age only a global artifact: the project layer has nothing to mutate, so no
  # project report exists and the global report is the only pointer available.
  age_claude_global

  GLOBAL_AGENTS=claude run_combined agent-upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local combined_json="$output"

  [ "$(_report_count)" = "1" ]
  local project_reports
  project_reports="$(ls "$TEST_PROJECT/.rig/upgrade-reports/"*.json 2>/dev/null | wc -l | tr -d ' ')"
  [ "$project_reports" = "0" ]

  run python3 -c "
import json, os, sys
d = json.loads(sys.argv[1])
assert d.get('report_path') and d.get('rollback_id'), d
assert os.path.realpath(d['report_path']) == os.path.realpath(sys.argv[2]), (d['report_path'], sys.argv[2])
assert os.path.basename(d['report_path']) == d['rollback_id'] + '.json', d
report = json.load(open(d['report_path']))
assert report['layer'] == 'global', report
assert report['rollback_id'] == d['rollback_id'], (report['rollback_id'], d['rollback_id'])
print('ok')
" "$combined_json" "$(_report_file)"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "ok" ]
}

# ── Writes outside the copy path ─────────────────────────────────────────────

@test "global report: a notifications upgrade records the helper and settings.json" {
  run_global claude merge
  [ "$status" -eq 0 ]

  # A converged install with --notifications changes exactly these two files,
  # and nothing else in the global layer records them: before the review fix
  # this run mutated global files and wrote no report at all.
  run env HOME="$TEST_HOME" TERM_PROGRAM=iTerm.app bash "$INSTALLER" --global-only \
    --global-agent claude --strategy upgrade --notifications
  [ "$status" -eq 0 ]

  [ "$(_report_count)" = "1" ]
  run python3 -c "
import json, sys
doc = json.load(open(sys.argv[1]))
by_path = {entry['path']: entry for entry in doc['changes']}
assert sorted(by_path) == ['.claude/bin/rig-notify', '.claude/settings.json'], sorted(by_path)
helper = by_path['.claude/bin/rig-notify']
assert helper['provider_root'] == 'claude', helper
assert helper['storage_root'] == sys.argv[2], helper['storage_root']
assert helper['operation'] == 'created' and helper['absent_before'] is True, helper
# The recorded mode is the post-chmod one, so a restore can reproduce it.
assert helper['after']['mode'] == '755', helper
settings = by_path['.claude/settings.json']
assert settings['provider_root'] == 'claude', settings
assert settings['operation'] == 'created' and settings['absent_before'] is True, settings
print('ok')
" "$(_report_file)" "$TEST_HOME"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "ok" ]

  # A second notifications run with a different channel changes only
  # settings.json; it must be a modification with a usable backup, not a
  # silent no-report mutation.
  rm -rf "$GLOBAL_REPORTS"
  run env HOME="$TEST_HOME" TERM_PROGRAM=Apple_Terminal bash "$INSTALLER" --global-only \
    --global-agent claude --strategy upgrade --notifications
  [ "$status" -eq 0 ]
  [ "$(_report_count)" = "1" ]
  run python3 -c "
import json, os, sys
entry = json.load(open(sys.argv[1]))['changes'][0]
assert entry['path'] == '.claude/settings.json', entry
assert entry['operation'] == 'modified', entry
assert entry['before']['hash'] != entry['after']['hash'], entry
assert os.path.isfile(entry['backup_path']), entry
print('ok')
" "$(_report_file)"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "ok" ]
}

# ── Refused runs still report what they applied ──────────────────────────────

@test "global report: a refused run still reports the changes it applied" {
  run_global claude merge
  [ "$status" -eq 0 ]
  age_claude_global
  # A directory where the notification helper belongs refuses that destination
  # (skipped-conflict -> review required) while the aged skill is still applied.
  mkdir -p "$TEST_HOME/.claude/bin/rig-notify"

  run_global claude agent-upgrade --notifications
  [ "$status" -eq 3 ]

  run python3 -c "
import json, os, sys
d = json.loads(sys.stdin.read())
assert d.get('report_path') and d.get('rollback_id'), d
assert os.path.isfile(d['report_path']), d['report_path']
report = json.load(open(d['report_path']))
assert report['status'] == 'refused', report
assert report['rollback_id'] == d['rollback_id'], (report['rollback_id'], d['rollback_id'])
print('ok')
" <<< "$output"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "ok" ]

  [ "$(_report_count)" = "1" ]
  [ "$(_global_field "d['status']")" = "refused" ]
  [ "$(_global_field "len(d['changes']) >= 1")" = "True" ]
  [ "$(_global_field "'skills/rig-review-basics/SKILL.md' in [c['path'] for c in d['changes']]")" = "True" ]
}

# ── Nothing to report ────────────────────────────────────────────────────────

@test "global report: a fresh global install writes no report" {
  run_global claude upgrade
  [ "$status" -eq 0 ]

  # Fresh install, not an upgrade: a report would offer a rollback that is
  # really an uninstall.
  [ ! -d "$GLOBAL_REPORTS" ]
}

@test "global report: a converged global upgrade writes no report" {
  run_global claude merge
  [ "$status" -eq 0 ]

  run_global claude upgrade
  [ "$status" -eq 0 ]

  [ ! -d "$GLOBAL_REPORTS" ]
}

@test "global report: a global run refused before any write writes no report" {
  run_global codex merge
  [ "$status" -eq 0 ]
  # A duplicate marker pair makes the Codex pointer check refuse the layer
  # before its first write.
  printf '<!-- rig:global-brain:start -->\na\n<!-- rig:global-brain:start -->\nb\n<!-- rig:global-brain:end -->\n' \
    > "$TEST_HOME/.codex/AGENTS.md"

  run_global codex upgrade
  [ "$status" -ne 0 ]
  [ ! -d "$GLOBAL_REPORTS" ]
}

@test "global report: a project-only upgrade writes no global report" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" --tracking repo --project-agent claude \
    --project-name Test --base-branch main --strategy merge
  [ "$status" -eq 0 ]

  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only \
    --target "$TEST_PROJECT" --tracking repo --project-agent claude \
    --project-name Test --base-branch main --strategy upgrade
  [ "$status" -eq 0 ]

  [ ! -d "$GLOBAL_REPORTS" ]
}

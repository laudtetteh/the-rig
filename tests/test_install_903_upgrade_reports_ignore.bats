#!/usr/bin/env bats
#
# tests/test_install_903_upgrade_reports_ignore.bats — issue #903
#
# A repo-tracked upgrade writes $RIG_DIR/upgrade-reports/<report>.json plus a
# metadata directory. Nothing ignored that path, so git add -A committed the
# rollback evidence. The ignore entry must live in the Rig-owned .rig/.gitignore
# (not appended to a user-owned file).

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
}

teardown() { rm -rf "$TEST_ROOT"; }

install_project() {
  run env HOME="$TEST_HOME" bash "$INSTALLER" \
    --project-only --project-agent claude --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy "$1"
}

# Run an upgrade that actually writes a report: removing a Rig-owned command
# makes the next upgrade record a creation in the report journal.
force_report() {
  rm -f "$TEST_PROJECT/.claude/commands/rig-task.md"
  install_project upgrade
  [ "$status" -eq 0 ]
}

assert_no_report_staged() {
  git -C "$TEST_PROJECT" add -A
  run git -C "$TEST_PROJECT" diff --cached --name-only
  [ "$status" -eq 0 ]
  [[ "$output" != *"upgrade-reports"* ]] || return 1
  [[ "$output" != *"upgrade-conflicts"* ]] || return 1
  run git -C "$TEST_PROJECT" check-ignore -q ".rig/upgrade-reports/example.json"
  [ "$status" -eq 0 ]
  # Issue #920: per-run conflict reports are local review evidence too.
  run git -C "$TEST_PROJECT" check-ignore -q ".rig/upgrade-conflicts/example.json"
  [ "$status" -eq 0 ]
}

# Recreate the pre-fix unmodified baseline: the old .rig/.gitignore had only
# /tmp/, and the manifest recorded that exact hash.
write_old_ignore_baseline() {
  local old_ignore old_hash
  old_ignore="$(printf '%s\n' \
    '# Agent scratch space. /rig-session-end registers artifacts under tmp/ and quarantines' \
    '# only registered, unchanged scratch into memory/artifacts-trash/. Scratch' \
    '# content is session runtime state — never committed, and never staged by a wrap.' \
    '/tmp/')"
  printf '%s\n' "$old_ignore" > "$TEST_PROJECT/.rig/.gitignore"
  old_hash="$(shasum -a 256 "$TEST_PROJECT/.rig/.gitignore" | awk '{print $1}')"
  python3 - "$TEST_PROJECT/.rig/memory/.rig-manifest" \
    "$TEST_PROJECT/.rig/memory/.rig-manifest.json" "$old_hash" <<'PY'
import json, sys
flat, metadata, digest = sys.argv[1:]
lines = []
with open(flat) as fh:
    for line in fh:
        fields = line.rstrip("\n").split(None, 1)
        if len(fields) == 2 and fields[1] == ".rig/.gitignore":
            line = digest + "  .rig/.gitignore\n"
        lines.append(line)
with open(flat, "w") as fh:
    fh.writelines(lines)
data = json.load(open(metadata))
data["entries"][".rig/.gitignore"]["sha256"] = digest
json.dump(data, open(metadata, "w"), indent=2, sort_keys=True)
PY
}

@test "a customized older .rig/.gitignore gains the managed line idempotently (#903)" {
  install_project merge
  [ "$status" -eq 0 ]

  # An existing install whose ignore file was customized before the managed
  # line existed. Its manifest baseline still matches the old content, so the
  # upgrade classifies the file as customized and would normally skip it.
  write_old_ignore_baseline
  printf '\n# user customization\n' >> "$TEST_PROJECT/.rig/.gitignore"

  force_report
  [ "$status" -eq 0 ]
  grep -q '^# user customization$' "$TEST_PROJECT/.rig/.gitignore"
  [[ "$output" == *"Added /upgrade-reports/ to .rig/.gitignore"* ]] || return 1
  [ "$(grep -cx '/upgrade-reports/' "$TEST_PROJECT/.rig/.gitignore")" -eq 1 ]
  assert_no_report_staged

  # Idempotent: a second upgrade must not add a duplicate line.
  force_report
  [ "$status" -eq 0 ]
  grep -q '^# user customization$' "$TEST_PROJECT/.rig/.gitignore"
  [ "$(grep -cx '/upgrade-reports/' "$TEST_PROJECT/.rig/.gitignore")" -eq 1 ]
  assert_no_report_staged
}

@test "fresh repo-tracking install ignores upgrade reports (#903)" {
  install_project merge
  [ "$status" -eq 0 ]
  force_report
  [ -d "$TEST_PROJECT/.rig/upgrade-reports" ]
  assert_no_report_staged
}

@test "upgraded repo-tracking install with the older ignore file gains the entry (#903)" {
  install_project merge
  [ "$status" -eq 0 ]

  # An existing v1.33.0 install: old ignore content, unmodified, so the
  # manifest hash matches and the upgrade can replace it in place.
  write_old_ignore_baseline

  force_report
  grep -q '^/upgrade-reports/$' "$TEST_PROJECT/.rig/.gitignore"
  assert_no_report_staged
}

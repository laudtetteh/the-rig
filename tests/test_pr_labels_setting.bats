#!/usr/bin/env bats
# `pr-labels: on|off` (issue #705): optional type:/area: label conventions.
# Absent keeps today's hard label findings; `on` warns and skips a missing
# expected label; `off` suppresses label proposals, findings, and every
# `--label` flag in the ship and post-merge flows.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

setup() {
  CASE_DIR="$BATS_TEST_TMPDIR/project"
  mkdir -p "$CASE_DIR/bin"
  cp "$REPO_ROOT/templates/project/bin/rig" "$CASE_DIR/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$CASE_DIR/bin/rig-config"
  chmod +x "$CASE_DIR/bin/rig" "$CASE_DIR/bin/rig-config"
  git -C "$CASE_DIR" init -q
  PR_JSON="$BATS_TEST_TMPDIR/pr.json"
  CLOSING_JSON="$BATS_TEST_TMPDIR/closing.json"
  seed_labels absent
}

# seed_labels absent|on|off — write the project setting the three tested ways.
seed_labels() {
  case "$1" in
    absent) printf 'issue-tracking: github\n' > "$CASE_DIR/CLAUDE.md" ;;
    on|off) printf 'issue-tracking: github\npr-labels: %s\n' "$1" > "$CASE_DIR/CLAUDE.md" ;;
    *) return 1 ;;
  esac
}

# write_pr TITLE BODY LABELS_CSV COMMIT_HEADLINE — gh pr view JSON.
write_pr() {
  python3 - "$PR_JSON" "$1" "$2" "$3" "$4" <<'PY'
import json, sys
path, title, body, labels, headline = sys.argv[1:]
data = {
    "number": 42, "state": "OPEN", "isDraft": False, "headRefOid": "abc1234def5678",
    "title": title, "body": body,
    "labels": [{"name": name} for name in labels.split(",") if name],
    "commits": [{"oid": "abc1234def5678", "messageHeadline": headline,
                 "messageBody": ""}],
}
json.dump(data, open(path, "w"))
PY
}

write_closing() {
  python3 - "$CLOSING_JSON" "$@" <<'PY'
import json, sys
nodes = [{"number": int(number)} for number in sys.argv[2:]]
json.dump({"data": {"repository": {"pullRequest": {
    "closingIssuesReferences": {"nodes": nodes}}}}}, open(sys.argv[1], "w"))
PY
}

review() {
  run bash -c 'cd "$1" && shift && bin/rig pr review-metadata "$@"' _ "$CASE_DIR" "$@"
}

# read_setting — the documented read, for a seeded CLAUDE.md.
read_setting() {
  run bash -c 'cd "$1" && bin/rig-config get CLAUDE.md pr-labels --choices on,off' _ "$CASE_DIR"
}

# doc_read_block DOC — the documented setting-read snippet, fences stripped.
doc_read_block() {
  python3 - "$1" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
section = text.split("<!-- pr-labels-read:start -->", 1)[1].split(
    "<!-- pr-labels-read:end -->", 1)[0]
match = re.search(r"```bash\n(.*?)```", section, re.S)
if not match:
    raise SystemExit("pr-labels read block not found")
print(match.group(1), end="")
PY
}

@test "pr-labels: the setting reads as absent, on, and off without inventing a default" {
  seed_labels absent
  read_setting
  [ "$status" -eq 3 ]
  [ -z "$output" ]

  seed_labels on
  read_setting
  [ "$status" -eq 0 ]
  [ "$output" = "on" ]

  seed_labels off
  read_setting
  [ "$status" -eq 0 ]
  [ "$output" = "off" ]

  printf 'pr-labels: sometimes\n' > "$CASE_DIR/CLAUDE.md"
  read_setting
  [ "$status" -eq 2 ]
}

@test "pr-labels absent: a missing expected label stays a finding and a proposed write" {
  seed_labels absent
  write_pr 'fix(hooks): warn on branch change [#12]' 'Closes #12' '' 'fix(hooks): warn on branch change [#12]'
  write_closing 12
  review --pr "$PR_JSON" --closing "$CLOSING_JSON"
  [ "$status" -eq 3 ]
  case "$output" in
    *"[missing_label] label 'type: fix' is not applied"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"issues/42/labels --method POST"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *warnings*) return 1 ;;
    *) ;;
  esac
}

@test "pr-labels on: a missing expected label warns and skips instead of failing" {
  seed_labels on
  write_pr 'fix(hooks): warn on branch change [#12]' 'Closes #12' '' 'fix(hooks): warn on branch change [#12]'
  write_closing 12
  review --pr "$PR_JSON" --closing "$CLOSING_JSON" --pr-labels on --require-label 'area: hooks' --json
  [ "$status" -eq 0 ]
  JSON_OUTPUT="$output" python3 -c '
import json, os
d = json.loads(os.environ["JSON_OUTPUT"])
assert d["ok"] is True, d
assert [f["code"] for f in d["findings"]] == [], d["findings"]
assert d["warnings"] == ["label \u0027type: fix\u0027 is not applied; skipped",
                         "label \u0027area: hooks\u0027 is not applied; skipped"], d
assert d["proposal"]["add_labels"] == [], d
assert not any("labels" in command for command in d["commands"]), d["commands"]
'
}

@test "pr-labels off: no label finding, warning, proposal, or --label write is emitted" {
  seed_labels off
  write_pr 'fix(hooks): warn on branch change [#12]' 'Closes #12' 'type: docs' 'fix(hooks): warn on branch change [#12]'
  write_closing 12
  review --pr "$PR_JSON" --closing "$CLOSING_JSON" --pr-labels off --require-label 'area: hooks' --json
  [ "$status" -eq 0 ]
  JSON_OUTPUT="$output" python3 -c '
import json, os
d = json.loads(os.environ["JSON_OUTPUT"])
assert d["ok"] is True, d
assert [f["code"] for f in d["findings"]] == [], d["findings"]
assert "warnings" not in d, d
assert d["proposal"]["add_labels"] == [], d
assert d["proposal"]["remove_labels"] == [], d
assert not any("labels" in command for command in d["commands"]), d["commands"]
'
}

@test "pr-labels off: text output names no label and no label command" {
  seed_labels off
  write_pr 'fix(hooks): warn on branch change [#12]' 'Closes #12' 'type: docs' 'fix(hooks): warn on branch change [#12]'
  write_closing 12
  review --pr "$PR_JSON" --closing "$CLOSING_JSON" --pr-labels off
  [ "$status" -eq 0 ]
  case "$output" in
    *"Result: CLEAN"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"[missing_label]"*|*"[stale_label]"*|*"add label"*|*"remove label"*|*"--label"*|*"labels --method"*)
      return 1 ;;
    *) ;;
  esac
}

@test "pr-labels: an invalid CLI value is a usage error, not a silent default" {
  write_pr 'fix(hooks): warn [#12]' 'Closes #12' '' 'fix(hooks): warn [#12]'
  review --pr "$PR_JSON" --pr-labels sometimes
  [ "$status" -eq 64 ]
  case "$output" in
    *"--pr-labels"*) ;;
    *) return 1 ;;
  esac
}

@test "pr-labels on: non-label findings still fail the review" {
  seed_labels on

  # A blank body still fails even though the missing label is only a warning.
  write_pr 'fix(hooks): warn [#12]' '' '' 'fix(hooks): warn [#12]'
  write_closing 12
  review --pr "$PR_JSON" --closing "$CLOSING_JSON" --pr-labels on --json
  [ "$status" -eq 3 ]
  JSON_OUTPUT="$output" python3 -c '
import json, os
d = json.loads(os.environ["JSON_OUTPUT"])
codes = [finding["code"] for finding in d["findings"]]
assert "empty_body" in codes, codes
assert "missing_label" not in codes, codes
assert d["ok"] is False, d
'

  # A stale title and an unlinked Closes line also survive `on`.
  write_pr 'Repair hooks [#12]' 'Closes #12' '' 'fix(hooks): warn [#12]'
  write_closing
  review --pr "$PR_JSON" --closing "$CLOSING_JSON" --pr-labels on --json
  [ "$status" -eq 3 ]
  JSON_OUTPUT="$output" python3 -c '
import json, os
d = json.loads(os.environ["JSON_OUTPUT"])
codes = [finding["code"] for finding in d["findings"]]
assert "stale_title" in codes, codes
assert "closing_link_not_linked" in codes, codes
assert "missing_label" not in codes, codes
assert d["ok"] is False, d
'
}

@test "ship and post-merge documented setting reads seed all three states" {
  local doc snippet snippet_file
  for doc in \
    "$REPO_ROOT/templates/project/.claude/commands/rig-ship.md" \
    "$REPO_ROOT/templates/project/.claude/commands/rig-post-merge.md"; do
    snippet="$(doc_read_block "$doc")"
    snippet_file="$BATS_TEST_TMPDIR/read-block.sh"
    printf '%s\n' "$snippet" > "$snippet_file"

    seed_labels absent
    run bash -c 'cd "$1" && . "$2" && printf "%s" "$PR_LABELS"' _ "$CASE_DIR" "$snippet_file"
    [ "$status" -eq 0 ]
    [ -z "$output" ]

    seed_labels on
    run bash -c 'cd "$1" && . "$2" && printf "%s" "$PR_LABELS"' _ "$CASE_DIR" "$snippet_file"
    [ "$status" -eq 0 ]
    [ "$output" = "on" ]

    seed_labels off
    run bash -c 'cd "$1" && . "$2" && printf "%s" "$PR_LABELS"' _ "$CASE_DIR" "$snippet_file"
    [ "$status" -eq 0 ]
    [ "$output" = "off" ]
  done
}

@test "ship and post-merge flows document off, on, and absent label handling" {
  local command doc workflow
  for command in rig-ship rig-post-merge; do
    doc="$REPO_ROOT/templates/project/.claude/commands/$command.md"
    grep -Fq 'pr-labels' "$doc"
    grep -Fq 'rig-config get CLAUDE.md pr-labels' "$doc"
    grep -Fq '`off`' "$doc"
    grep -Fq '`on`' "$doc"
  done

  workflow="$REPO_ROOT/templates/project/.rig/processes/SHIP_WORKFLOW.md"
  grep -Fq 'pr-labels-read:start' "$workflow"
  grep -Fq 'Omit' "$workflow"
  grep -Fq 'every `--label` flag' "$workflow"
  grep -Fq 'warn, skip' "$workflow"

  workflow="$REPO_ROOT/templates/project/.rig/processes/POST_MERGE_WORKFLOW.md"
  grep -Fq 'pr-labels-read:start' "$workflow"
  grep -Fq 'omit the `--label` flag entirely' "$workflow"
  grep -Fq 'warn, skip it' "$workflow"

  grep -Fq 'If `PR_LABELS` is `off`, omit both `--label` lines' \
    "$REPO_ROOT/templates/project/.claude/commands/rig-ship.md"
  grep -Fq 'REVIEW_ARGS+=(--pr-labels "$PR_LABELS")' \
    "$REPO_ROOT/templates/project/.claude/commands/rig-ship.md"
  grep -Fq 'open the housekeeping PR with no `--label` flag' \
    "$REPO_ROOT/templates/project/.claude/commands/rig-post-merge.md"
}

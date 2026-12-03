#!/usr/bin/env bats
# Tracker-aware ticket examples (#615): session-naming guidance in /rig-wrap,
# /rig-session-name and /rig-post-merge reads issue-tracking at run time, so a
# Linear (or other tracker) project needs no edit to Rig-owned commands.
#
# #824 extends the guard to shipped rules files: a rules file that reads
# issue-tracking may not present a GitHub-only reference format as universal.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  COMMANDS="$REPO_ROOT/templates/project/.claude/commands"
  PROCESS="$REPO_ROOT/templates/project/.rig/processes/POST_MERGE_WORKFLOW.md"
  RULES="$REPO_ROOT/templates/project/.rig/rules"
  CHECKER="$BATS_TEST_TMPDIR/github-label-check.py"
  # Fails any tracker-aware rules file whose GitHub-only reference sits in a
  # block (paragraph or fenced example, split on blank lines) that never names
  # GitHub. Shared by the shipped-tree test and the seeded-failure test below so
  # the seeded case exercises the same logic that guards the real files.
  cat > "$CHECKER" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
if not root.is_dir():
    raise SystemExit("not a directory: %s" % root)

TOKENS = re.compile(r"\[#N\]|#N|Fixes #|Closes #")
GITHUB = re.compile("github", re.I)

checked = 0
offenders = []
for path in sorted(root.glob("*.md")):
    text = path.read_text(encoding="utf-8")
    if "issue-tracking" not in text:
        continue
    checked += 1
    for block in re.split(r"\n\s*\n", text):
        if not TOKENS.search(block) or GITHUB.search(block):
            continue
        line = next(item for item in block.splitlines() if TOKENS.search(item))
        offenders.append("%s: unlabelled GitHub-only reference: %s" % (path.name, line.strip()))

if checked == 0:
    raise SystemExit("no rules file under %s reads issue-tracking" % root)
if offenders:
    raise SystemExit("\n".join(offenders))
print("ok: %d tracker-aware rules file(s)" % checked)
PY
}

@test "naming guidance uses a tracker-neutral REF instead of GitHub-only #N" {
  local file
  for file in "$COMMANDS/rig-wrap.md" "$COMMANDS/rig-session-name.md" "$COMMANDS/rig-post-merge.md" "$PROCESS"; do
    if grep -Fq 'short-desc #N' "$file"; then echo "GitHub-only format in $file" >&3; return 1; fi
    if grep -Fq '#A–#B' "$file"; then echo "GitHub-only range in $file" >&3; return 1; fi
    grep -Fq 'type short-desc REF' "$file" || { echo "no REF format in $file" >&3; return 1; }
  done
}

@test "each naming command reads shared tracker configuration and defines generic REF" {
  local file tracker
  for file in "$COMMANDS/rig-wrap.md" "$COMMANDS/rig-session-name.md" "$COMMANDS/rig-post-merge.md"; do
    grep -Fq 'bin/rig-tracker-config.py" show "$REPO/CLAUDE.md"' "$file" || { echo "no shared tracker read in $file" >&3; return 1; }
    for tracker in '`github` (or absent) | `#184`' '`linear` | `ENG-184`' '`trello` | `trello:a1B2c3`' \
      '`gus` | `W-1234567`' '`none` | omit it'; do
      grep -Fq "| $tracker" "$file" || { echo "missing $tracker in $file" >&3; return 1; }
    done
    grep -Fq 'Any other tracker' "$file"
  done
}

@test "switching a fresh install to Linear needs no command edits: upgrade skips nothing and both providers carry Linear examples" {
  local project="$BATS_TEST_TMPDIR/linear-project" file
  mkdir -p "$project"
  git -C "$project" init -q
  git -C "$project" commit -q --allow-empty -m init
  run bash "$REPO_ROOT/install.sh" --project-only --target "$project" --project-name Linear \
    --tracking repo --project-agent both --strategy merge
  [ "$status" -eq 0 ]
  python3 - "$project/CLAUDE.md" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
assert "\nissue-tracking: github\n" in text
path.write_text(text.replace("\nissue-tracking: github\n", "\nissue-tracking: linear\n", 1))
PY
  run bash "$REPO_ROOT/install.sh" --project-only --target "$project" --project-name Linear \
    --tracking repo --project-agent both --strategy upgrade
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  grep -q '^issue-tracking: linear$' "$project/CLAUDE.md"
  for file in .claude/commands/rig-session-name.md .claude/commands/rig-wrap.md .claude/commands/rig-post-merge.md \
    .agents/skills/rig-session-name/references/command.md .agents/skills/rig-wrap/references/command.md \
    .agents/skills/rig-post-merge/references/command.md; do
    grep -Fq 'ENG-184' "$project/$file" || { echo "no Linear example in $file" >&3; return 1; }
  done
  # The tracker lookup the commands tell the agent to run must report linear.
  python3 - "$project/.claude/commands/rig-session-name.md" > "$BATS_TEST_TMPDIR/lookup.sh" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
section = text.split("#### Ticket references", 1)[1]
print(re.search(r"```bash\n(.*?)```", section, re.S).group(1))
PY
  run bash -c 'cd "$1/.claude" && bash "$2"' _ "$project" "$BATS_TEST_TMPDIR/lookup.sh"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c 'import json,sys; assert json.load(sys.stdin)["tracker"]=="linear"'
}

@test "ship and status normalize quoted GitHub settings and process supports generic refs" {
  local project="$BATS_TEST_TMPDIR/quoted-tracker" script="$BATS_TEST_TMPDIR/ship-tracker.sh"
  mkdir -p "$project/bin"
  git -C "$project" init -q
  cp "$REPO_ROOT/templates/project/bin/rig-tracker-config.py" "$project/bin/rig-tracker-config.py"
  printf "issue-tracking: 'GitHub' # comment\n" > "$project/CLAUDE.md"
  python3 - "$COMMANDS/rig-ship.md" "$script" <<'PY'
from pathlib import Path
import sys
text = Path(sys.argv[1]).read_text()
section = text.split('## Step 9.5 — Final merge-boundary metadata review', 1)[1]
code = section.split('```bash\n', 1)[1].split('```', 1)[0]
Path(sys.argv[2]).write_text(code.split('REVIEW_DIR=', 1)[0] + 'printf "%s\\n" "$TRACKING"\n')
PY
  run bash -c 'cd "$1" && bash "$2"' _ "$project" "$script"
  [ "$status" -eq 0 ]
  [ "$output" = github ]
  grep -Fq 'bin/rig-tracker-config.py" show "$REPO/CLAUDE.md"' "$COMMANDS/rig-status.md"
  local process="$REPO_ROOT/templates/project/.rig/processes/SHIP_WORKFLOW.md"
  grep -Fq 'validate-ref CLAUDE.md "REF"' "$process"
  grep -Fq 'read the task' "$process"
  grep -Fq 'create a GitHub issue for this mode' "$process"
  grep -Fq 'type(scope): short description [REF]' "$process"
  grep -Fq 'including the later housekeeping commit' "$process"
}

@test "shipped rules files label every GitHub-only reference they carry (#824)" {
  run python3 "$CHECKER" "$RULES"
  [ "$status" -eq 0 ]
  case "$output" in
    *"ok:"*) ;;
    *) return 1 ;;
  esac
}

@test "the rules check rejects a seeded tracker-neutral [#N] and accepts a labelled one (#824)" {
  local seeded="$BATS_TEST_TMPDIR/seeded-rules"
  mkdir -p "$seeded"
  cat > "$seeded/tracker-neutral.md" <<'MD'
# Conventions

This file reads `issue-tracking:` from `CLAUDE.md`.

**Issue reference:** `[#N]` at the end of the subject line. Required when an
issue exists.

Always include `Closes #N` in the PR body.
MD
  run python3 "$CHECKER" "$seeded"
  [ "$status" -ne 0 ]
  case "$output" in
    *"unlabelled GitHub-only reference"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"[#N]"*) ;;
    *) return 1 ;;
  esac

  cat > "$seeded/tracker-neutral.md" <<'MD'
# Conventions

This file reads `issue-tracking:` from `CLAUDE.md`.

**Issue reference (GitHub only):** `[#N]` at the end of the subject line.

Always include `Closes #N` in the PR body **when `issue-tracking: github`**;
GitHub is the only tracker that reads that keyword.
MD
  run python3 "$CHECKER" "$seeded"
  [ "$status" -eq 0 ]
}

@test "git conventions rules name the configured tracker and gate GitHub-only operations (#824)" {
  local file="$RULES/git-conventions.md"
  grep -Fq 'bin/rig-tracker-config.py show CLAUDE.md' "$file"
  grep -Fq 'issue-tracking: none' "$file"
  grep -Fq '| `linear` | `ENG-184` |' "$file"
  # The GitHub-only close keywords may appear only in a block that names GitHub.
  python3 - "$file" <<'PY'
import re
import sys

text = open(sys.argv[1], encoding="utf-8").read()
for block in re.split(r"\n\s*\n", text):
    if re.search(r"\[#N\]|Closes #N|Fixes #N", block) and "github" not in block.lower():
        raise SystemExit("GitHub-only keyword presented without a GitHub label:\n%s" % block)
PY
}

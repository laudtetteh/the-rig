#!/usr/bin/env bats
# Tracker-aware ticket examples (#615): session-naming guidance in /rig-session-end,
# /rig-session-name and /rig-post-merge reads issue-tracking at run time, so a
# Linear (or other tracker) project needs no edit to Rig-owned commands.
#
# #824 extends the guard to shipped rules files: a rules file that reads
# issue-tracking may not present a GitHub-only reference format as universal.
# #861 tightens the guard to per-sentence and per-fence context (a stray
# "GitHub" elsewhere in the paragraph no longer exempts a real `[#12]`), and
# covers the shipped PR template and ship fallbacks too.
# #870 closes the fenced-example gap #861 left: a fence is labelled by the last
# sentence of the preceding block, and a heading clears that label, so neither a
# sibling sentence nor an earlier section can exempt a GitHub-only example.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  COMMANDS="$REPO_ROOT/templates/project/.claude/commands"
  PROCESS="$REPO_ROOT/templates/project/.rig/processes/POST_MERGE_WORKFLOW.md"
  PROCESS_SHIP="$REPO_ROOT/templates/project/.rig/processes/SHIP_WORKFLOW.md"
  RULES="$REPO_ROOT/templates/project/.rig/rules"
  PR_TEMPLATE="$REPO_ROOT/templates/project/.github/PULL_REQUEST_TEMPLATE.md"
  CHECKER="$BATS_TEST_TMPDIR/github-label-check.py"
  # Fails any GitHub-only reference token whose own sentence (or, inside a
  # fenced example, whose labelling sentence) never names GitHub. Shared by the
  # shipped-tree test and the seeded-failure test below so the seeded case
  # exercises the same logic that guards the real files.
  cat > "$CHECKER" <<'PY'
import pathlib
import re
import sys

TOKENS = re.compile(
    r"\[#(?:N|\d+)\]"                      # [#N] or a concrete [#12]
    r"|#(?:N|\d+)\b"                       # #N or a concrete #12
    r"|(?:Closes|Fixes|Resolves|Refs)\s+#(?:N|\d+)\b"
)
GITHUB = re.compile("github", re.I)
LIST_ITEM = re.compile(r"^\s{0,3}(?:[-*+]|\d+[.)])\s")
ABBREV = re.compile(r"\b(?:e\.g|i\.e|etc|vs|cf|approx|no)\.$")


def split_sentences(text):
    parts = re.split(r"(?<=[.!?])\s+", text)
    merged = []
    for part in parts:
        if merged and ABBREV.search(merged[-1]):
            merged[-1] = merged[-1] + " " + part
        else:
            merged.append(part)
    return merged


def units(text):
    """Yield (context, chunk) pairs; context is what must name GitHub."""
    out = []
    buffer = []
    # #870: a fence is labelled by the last *sentence* of the preceding block,
    # not by the joined paragraph, and a heading clears the label so a previous
    # section cannot vouch for the next fence.
    last_sentence = ""
    in_fence = False
    fence_label = ""

    def close():
        nonlocal buffer, last_sentence
        if buffer:
            joined = " ".join(item.strip() for item in buffer)
            sentences = split_sentences(joined)
            for sentence in sentences:
                out.append((sentence, sentence))
            if sentences:
                last_sentence = sentences[-1]
            buffer = []

    for raw in text.splitlines():
        stripped = raw.strip()
        if stripped.startswith("```"):
            close()
            if in_fence:
                in_fence = False
                fence_label = ""
            else:
                in_fence = True
                fence_label = last_sentence
                last_sentence = ""
            continue
        if in_fence:
            out.append((fence_label, raw))
            continue
        if not stripped:
            close()
            continue
        if stripped.startswith("#") or stripped.startswith("|") or LIST_ITEM.match(raw):
            close()
            if stripped.startswith("#"):
                last_sentence = ""
            out.append((stripped, stripped))
            continue
        buffer.append(raw)
    close()
    return out


def files_for(arg):
    path = pathlib.Path(arg)
    if path.is_dir():
        return sorted(path.glob("*.md"))
    if path.is_file():
        return [path]
    raise SystemExit("missing path: %s" % arg)


paths = []
for argument in sys.argv[1:]:
    paths.extend(files_for(argument))
if not paths:
    raise SystemExit("no files to scan")

offenders = []
for path in paths:
    for context, chunk in units(path.read_text(encoding="utf-8")):
        if TOKENS.search(chunk) and not GITHUB.search(context):
            offenders.append(
                "%s: unlabelled GitHub-only reference: %s"
                % (path.name, " ".join(chunk.split())[:160])
            )

if offenders:
    raise SystemExit("\n".join(offenders))
print("ok: %d tracker-aware file(s)" % len(paths))
PY
}

@test "naming guidance uses a tracker-neutral REF instead of GitHub-only #N" {
  local file
  for file in "$COMMANDS/rig-session-end.md" "$COMMANDS/rig-session-name.md" "$COMMANDS/rig-post-merge.md" "$PROCESS"; do
    if grep -Fq 'short-desc #N' "$file"; then echo "GitHub-only format in $file" >&3; return 1; fi
    if grep -Fq '#A–#B' "$file"; then echo "GitHub-only range in $file" >&3; return 1; fi
    grep -Fq 'type short-desc REF' "$file" || { echo "no REF format in $file" >&3; return 1; }
  done
}

@test "each naming command reads shared tracker configuration and defines generic REF" {
  local file tracker
  for file in "$COMMANDS/rig-session-end.md" "$COMMANDS/rig-session-name.md" "$COMMANDS/rig-post-merge.md"; do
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
  for file in .claude/commands/rig-session-name.md .claude/commands/rig-session-end.md .claude/commands/rig-post-merge.md \
    .agents/skills/rig-session-name/references/command.md .agents/skills/rig-session-end/references/command.md \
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
  local process="$PROCESS_SHIP"
  grep -Fq 'validate-ref CLAUDE.md "REF"' "$process"
  grep -Fq 'read the task' "$process"
  grep -Fq 'create a GitHub issue for this mode' "$process"
  grep -Fq 'type(scope): short description [REF]' "$process"
  grep -Fq 'including the later housekeeping commit' "$process"
}

@test "shipped rules, PR template, and ship fallbacks label every GitHub-only reference (#824, #861)" {
  run python3 "$CHECKER" "$RULES" "$PR_TEMPLATE" "$COMMANDS/rig-ship.md" "$PROCESS_SHIP"
  [ "$status" -eq 0 ]
  case "$output" in
    *"ok:"*) ;;
    *) return 1 ;;
  esac
}

@test "the tracker check rejects an unlabelled [#N] even when GitHub appears elsewhere in the block (#861)" {
  local seeded="$BATS_TEST_TMPDIR/seeded-rules"
  mkdir -p "$seeded"
  cat > "$seeded/tracker-neutral.md" <<'MD'
# Conventions

This file reads `issue-tracking:` from `CLAUDE.md`.

GitHub is the default tracker and `Closes #123` works there. Issue reference:
`[#N]` at the end of the subject line, required when an issue exists.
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

@test "the tracker check matches concrete refs in fences, not just placeholders (#861)" {
  local seeded="$BATS_TEST_TMPDIR/concrete-refs"
  mkdir -p "$seeded"
  cat > "$seeded/pr-body.md" <<'MD'
# Pull requests

For a multi-issue PR, render the closing section as one line per issue:

```markdown
Closes #12
Closes #13
```
MD
  run python3 "$CHECKER" "$seeded"
  [ "$status" -ne 0 ]
  case "$output" in
    *"Closes #12"*) ;;
    *) return 1 ;;
  esac

  cat > "$seeded/pr-body.md" <<'MD'
# Pull requests

For a multi-issue PR under `issue-tracking: github`, render the closing
section as one line per issue:

```markdown
Closes #12
Closes #13
```
MD
  run python3 "$CHECKER" "$seeded"
  [ "$status" -eq 0 ]
}

@test "a fenced example is labelled by the preceding sentence, not the paragraph or section (#870)" {
  local seeded="$BATS_TEST_TMPDIR/fence-label"
  mkdir -p "$seeded"

  # Same paragraph: the last sentence ("Linear tickets close in Linear.") is the
  # label, so the earlier GitHub sentence must not exempt the fence.
  cat > "$seeded/tracker-neutral.md" <<'MD'
GitHub bodies use `Closes #12`. Linear tickets close in Linear.

```markdown
Closes #12
```
MD
  run python3 "$CHECKER" "$seeded"
  [ "$status" -ne 0 ]
  case "$output" in
    *"Closes #12"*) ;;
    *) return 1 ;;
  esac

  # A heading clears the label, so the GitHub sentence in the previous section
  # cannot vouch for a fence in the Linear section.
  cat > "$seeded/tracker-neutral.md" <<'MD'
GitHub bodies use `Closes #12`.

## Linear

```markdown
Closes #12
```
MD
  run python3 "$CHECKER" "$seeded"
  [ "$status" -ne 0 ]
  case "$output" in
    *"Closes #12"*) ;;
    *) return 1 ;;
  esac

  # The intended case still passes: the immediately preceding sentence is the
  # label and it names GitHub.
  cat > "$seeded/tracker-neutral.md" <<'MD'
## Reference formats

Configure the reference format from `CLAUDE.md`.

GitHub projects append a concrete reference such as `[#12]` to the subject.

```markdown
type(scope): short description [#12]
```
MD
  run python3 "$CHECKER" "$seeded"
  [ "$status" -eq 0 ]
}

@test "git conventions rules name the configured tracker and gate GitHub-only operations (#824)" {
  local file="$RULES/git-conventions.md"
  grep -Fq 'bin/rig-tracker-config.py show CLAUDE.md' "$file"
  grep -Fq 'issue-tracking: none' "$file"
  grep -Fq '| `linear` | `ENG-184` |' "$file"
  # An unset pattern must accept any nonempty bracketed reference, matching
  # bin/rig-tracker-config.py's reference_valid.
  grep -Fq 'otherwise accepts any nonempty bracketed reference' "$file"
}

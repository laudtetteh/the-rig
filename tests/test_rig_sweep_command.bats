#!/usr/bin/env bats
#
# tests/test_rig_sweep_command.bats — contract for `/rig-sweep` (#806).
#
# The command is a post-work omission audit. These tests pin the properties
# that make it safe to hand to another agent: a read-only contract, the exact
# verification commands it claims to run, a filing step that cannot fire
# without per-issue approval, and a header that cannot be confused with
# `/rig-gaps` or `/rig-audit`.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND="$REPO_ROOT/templates/project/.claude/commands/rig-sweep.md"

@test "rig-sweep: canonical command file exists with the adapter heading" {
  [ -f "$COMMAND" ]
  [ "$(head -1 "$COMMAND")" = "# Command: /rig-sweep" ]
  grep -q '^## ' "$COMMAND"
}

@test "rig-sweep: read-only contract is explicit and precedes the filing step" {
  grep -Fq '## Read-only contract' "$COMMAND"
  grep -Fq 'Steps 1–7 are **read-only**' "$COMMAND"
  grep -Fq 'Do not create, edit, comment on, label, close, or reopen any GitHub issue or PR.' "$COMMAND"
  grep -Fq 'Do not create, switch, or delete branches; do not commit, push, tag, or open a PR.' "$COMMAND"
  grep -Fq 'The only write in this command is the issue creation' "$COMMAND"
  run python3 - "$COMMAND" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
read_only = text.index("## Read-only contract")
filing = text.index("## Filing step — separate approval")
assert read_only < filing, "filing step must follow the read-only contract"
assert "Until the user approves the filing step" in text[:filing]
PY
  [ "$status" -eq 0 ]
}

@test "rig-sweep: names the verification commands it claims to run" {
  for expected in \
    'git status --porcelain=v1' \
    'git worktree list --porcelain' \
    'git worktree prune -n -v' \
    'gh issue list' \
    'gh pr list' \
    'gh issue view' \
    'gh pr view' \
    'bin/rig session resolve --json' \
    'bin/rig session index --json' \
    'bin/rig doctor --json' \
    'grep -rlF'; do
    grep -Fq "$expected" "$COMMAND" || { echo "missing verification command: $expected"; return 1; }
  done
  grep -Fq '## Commands this audit runs' "$COMMAND"
}

@test "rig-sweep: command ledger lists every verification command it relies on" {
  run python3 - "$COMMAND" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
ledger = text.split("## Commands this audit runs", 1)[1]
required = (
    "git rev-parse --show-toplevel",
    "bin/rig session resolve --json",
    "git status --porcelain=v1",
    "git diff --name-only",
    "git log --format",
    "git worktree list --porcelain",
    "git worktree prune -n -v",
    "gh issue list",
    "gh pr list",
    "gh issue view",
    "gh pr view",
    "bin/rig session index --json",
    "bin/rig doctor --json",
)
for command in required:
    assert command in ledger, f"ledger omits {command}"
PY
  [ "$status" -eq 0 ]
}

@test "rig-sweep: contains no unconditional tracker, commit, or push write" {
  run python3 - "$COMMAND" <<'PY'
import pathlib
import re
import sys

lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
write = re.compile(r"\b(?:gh\s+issue\s+(?:create|edit|comment)|git\s+(?:commit|push))\b")
approval = "exact tracker write approval"

# A write command is allowed only inside a fence whose preceding 16 lines show
# the approval rule. Everything else must be absent, not merely discouraged.
fence_start = None
unguarded = []
for index, line in enumerate(lines):
    if line.lstrip().startswith("```"):
        fence_start = index if fence_start is None else None
        continue
    if not write.search(line):
        continue
    if fence_start is None:
        unguarded.append((index + 1, "outside a fence: " + line.strip()))
        continue
    context = " ".join(lines[max(0, fence_start - 16):fence_start]).lower()
    if approval not in re.sub(r"\s+", " ", context):
        unguarded.append((index + 1, "unguarded write: " + line.strip()))

assert not unguarded, unguarded
assert "git commit" not in "\n".join(line for line in lines if not line.lstrip().startswith("#"))
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
  [ "$status" -eq 0 ]
}

@test "rig-sweep: filing requires per-issue exact approval and forbids silent creation" {
  grep -Fq 'Exact tracker write approval' "$COMMAND"
  grep -Fq 'One issue at a time.' "$COMMAND"
  grep -Fq 'If the proposal changes after approval, show it again and get a new approval.' "$COMMAND"
  grep -Fq 'Never create an issue for a `question`-state item' "$COMMAND"
  grep -Fq 'Do not edit files, commit, push, or open a PR as part of filing.' "$COMMAND"
  grep -Fq 'gh issue list --state all --search' "$COMMAND"
}

@test "rig-sweep: refuses to invent findings and treats unknowns separately" {
  grep -Fq 'Never add a finding to make the report look thorough' "$COMMAND"
  grep -Fq 'An empty finding section is a valid and expected result.' "$COMMAND"
  grep -Fq '## What could not be determined' "$COMMAND"
  grep -Fq 'Never convert an unknown into a pass.' "$COMMAND"
  grep -Fq 'Unverified is not true.' "$COMMAND"
  grep -Fq 'This is its own section, never folded into the findings' "$COMMAND"
}

@test "rig-sweep: ranks by blast radius, not by category" {
  run python3 - "$COMMAND" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
section = text.split("## Step 7 — Rank the report", 1)[1]
silent = section.index("**Silent wrongness**")
blocked = section.index("**Blocked work**")
hygiene = section.index("**Hygiene**")
assert silent < blocked < hygiene, (silent, blocked, hygiene)
for field in ("What is wrong:", "Evidence:", "Blast radius:", "Fix:"):
    assert field in text, field
assert "a claim in a shipped artifact" in text
PY
  [ "$status" -eq 0 ]
}

@test "rig-sweep: is visibly distinct from rig-gaps and rig-audit" {
  grep -Fq 'Distinct from `/rig-gaps`' "$COMMAND"
  grep -Fq 'Distinct from `/rig-audit`' "$COMMAND"
  grep -Fq "does not read or write \`RIG_GAPS.md\`" "$COMMAND"
  grep -Fq 'what was never claimed, never filed, or left dirty' "$COMMAND"
  grep -Fq '| `/rig-sweep` | What did we assert, file, leave dirty, and never track? |' "$COMMAND"
  run python3 - "$COMMAND" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
header = text.split("## Read-only contract", 1)[0]
assert "post-work omission audit" in header
assert "friction" in header, "rig-gaps distinction must name workflow friction"
assert "claimed fixes" in header, "rig-audit distinction must name claimed fixes"
PY
  [ "$status" -eq 0 ]
}

@test "rig-sweep: discovers related projects from Rig indexes, never a hardcoded list" {
  grep -Fq 'Do not hardcode a machine' "$COMMAND"
  grep -Fq 'coverage.projects_roots' "$COMMAND"
  grep -Fq 'coverage.scopes[]' "$COMMAND"
  grep -Fq 'sessions[]' "$COMMAND"
  grep -Fq 'errors[]' "$COMMAND"
  grep -Fq 'half-migrated' "$COMMAND"
  grep -Fq 'state: "fail"' "$COMMAND"
  run grep -nE '/(Users|home)/[a-z]+' "$COMMAND"
  [ "$status" -ne 0 ]
}

@test "rig-sweep: every bin/rig invocation is a documented CLI verb" {
  local help_text
  help_text="$(bash "$REPO_ROOT/templates/project/bin/rig" --help)"
  run python3 - "$COMMAND" "$help_text" <<'PY'
import pathlib
import re
import sys

text = pathlib.Path(sys.argv[1]).read_text()
help_text = sys.argv[2]
documented = set(re.findall(r"(?m)^  rig ((?:[a-z-]+)(?: [a-z-]+)?)", help_text))
verbs = set()
for match in re.finditer(r'bin/rig"?\s+([a-z][a-z-]*(?:\s+[a-z][a-z-]*)?)', text):
    candidate = match.group(1)
    parts = candidate.split()
    verbs.add(" ".join(parts[:2]))
missing = sorted(verb for verb in verbs
                 if verb not in documented
                 and verb.split()[0] not in documented)
assert not missing, f"undocumented bin/rig verbs: {missing}"
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
  [ "$status" -eq 0 ]
}

@test "rig-sweep: Codex and OpenCode generators accept the canonical file" {
  local codex="$BATS_TEST_TMPDIR/codex" opencode="$BATS_TEST_TMPDIR/opencode"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$codex" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  grep -Fq '## Read-only contract' "$codex/rig-sweep/references/command.md"

  run env PYTHONPATH="$REPO_ROOT/installer" python3 \
    "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$opencode" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  grep -Fq '## Read-only contract' "$opencode/rig-sweep.md"
}

@test "rig-help and how-it-works list rig-sweep next to rig-gaps" {
  run python3 - "$REPO_ROOT/templates/project/.claude/commands/rig-help.md" \
    "$REPO_ROOT/docs/how-it-works.md" <<'PY'
import pathlib
import sys

help_text, docs = (pathlib.Path(p).read_text() for p in sys.argv[1:3])
assert "| `/rig-sweep` |" in help_text
help_line = next(line for line in help_text.splitlines() if line.startswith("| `/rig-sweep` |"))
assert "Post-work omission audit" in help_line
assert "`/rig-gaps`" in help_line and "`/rig-audit`" in help_line

docs_line = next(line for line in docs.splitlines() if line.startswith("| `/rig-sweep`"))
assert "Post-work omission audit" in docs_line
assert "`/rig-gaps`" in docs_line and "`/rig-audit`" in docs_line
PY
  [ "$status" -eq 0 ]
  grep -n '/rig-gaps' "$REPO_ROOT/docs/how-it-works.md" >/dev/null
}

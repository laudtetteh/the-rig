#!/usr/bin/env bats
#
# tests/test_rig_sweep_command.bats — contract for `/rig-loose-ends` (#806).
#
# The command is a post-work omission audit. These tests pin the properties
# that make it safe to hand to another agent: a read-only contract, the exact
# verification commands it claims to run, a filing step that cannot fire
# without per-issue approval, and a header that cannot be confused with
# `/rig-self-feedback` or `/rig-audit-claims`.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND="$REPO_ROOT/templates/project/.claude/commands/rig-loose-ends.md"

@test "rig-loose-ends: canonical command file exists with the adapter heading" {
  [ -f "$COMMAND" ]
  [ "$(head -1 "$COMMAND")" = "# Command: /rig-loose-ends" ]
  grep -q '^## ' "$COMMAND"
}

@test "rig-loose-ends: read-only contract is explicit and precedes the filing step" {
  grep -Fq '## Read-only contract' "$COMMAND"
  grep -Fq 'Steps 1–7 are **read-only**' "$COMMAND"
  grep -Fq 'Do not create, edit, comment on, label, close, or reopen any GitHub issue or PR.' "$COMMAND"
  grep -Fq 'Do not create, switch, or delete branches; do not commit, push, tag, or open a PR.' "$COMMAND"
  grep -Fq 'The only writes in this command are the approved issue creation' "$COMMAND"
  grep -Fq 'plus a scratch `$BODY_FILE` outside the repository' "$COMMAND"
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

@test "rig-loose-ends: names the verification commands it claims to run" {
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

@test "rig-loose-ends: command ledger lists every verification command it relies on" {
  run python3 - "$COMMAND" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
ledger = text.split("## Commands this audit runs", 1)[1]
required = (
    "git rev-parse --show-toplevel",
    "bin/rig session resolve --json",
    "cat <session-file>",
    "git status --porcelain=v1",
    "git diff --name-only",
    "git log --format",
    "git stash list",
    "git worktree list --porcelain",
    "git worktree prune -n -v",
    'git log "origin/<branch>"..HEAD --oneline',
    'grep -rilF "$PHRASE" <rig-dir>/tasks',
    "gh issue list",
    "gh issue list --state all --search",
    "gh pr list",
    "gh issue view",
    "gh pr view",
    "bin/rig session index --json",
    "bin/rig doctor --json",
    "python3 - <installed> <current>",
    "python3 - <claude-manifest> <agents-manifest>",
)
for command in required:
    assert command in ledger, f"ledger omits {command}"
PY
  [ "$status" -eq 0 ]
}

@test "rig-loose-ends: contains no unguarded write anywhere in its fenced commands" {
  run python3 - "$COMMAND" <<'PY'
import pathlib
import re
import sys

lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
# The full write surface the read-only contract names, not just issue creation.
write = re.compile(
    r"(?:"
    r"gh\s+issue\s+(?:create|edit|comment|close|reopen|transfer|delete)"
    r"|gh\s+pr\s+(?:create|edit|comment|merge|close|reopen)"
    r"|gh\s+label\s+(?:create|edit|delete)"
    r"|gh\s+api\b[^\n]*(?:-X|--method)\s+(?:POST|PATCH|PUT|DELETE)"
    r"|git\s+(?:commit|push|tag|reset|clean|rm|mv|merge|rebase|cherry-pick|checkout|switch)"
    r"|git\s+branch\s+-[dD]"
    r"|git\s+worktree\s+prune(?!\s+-n\b)"
    r"|bin/rig\"?\s+doctor\s+fix"
    r"|bin/rig\"?\s+session\s+(?:archive|repair|legacy)"
    r"|install\.sh"
    r")\b"
)
approval = "exact tracker write approval"

fence_start = None
unguarded = []
for index, line in enumerate(lines):
    if line.lstrip().startswith("```"):
        fence_start = index if fence_start is None else None
        continue
    if fence_start is None or not write.search(line):
        continue
    context = " ".join(lines[max(0, fence_start - 16):fence_start]).lower()
    if approval not in re.sub(r"\s+", " ", context):
        unguarded.append((index + 1, line.strip()))

assert not unguarded, unguarded
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
  [ "$status" -eq 0 ]
}

@test "rig-loose-ends: read-only ban list is pinned, not incidental prose" {
  grep -Fq 'Do not create, edit, comment on, label, close, or reopen any GitHub issue or PR.' "$COMMAND"
  grep -Fq 'Do not edit repository files, task files, or Rig memory.' "$COMMAND"
  grep -Fq 'Do not create, switch, or delete branches; do not commit, push, tag, or open a PR.' "$COMMAND"
  grep -Fq 'Do not run `bin/rig doctor fix`, `install.sh`, `git worktree prune` (without `-n`), `bin/rig session archive`, or `bin/rig session repair`.' "$COMMAND"
  grep -Fq 'Do not "fix while auditing." A verified defect is reported, not repaired.' "$COMMAND"
  grep -Fq 'Never delete a branch or worktree as part of the audit.' "$COMMAND"
  grep -Fq 'never run `doctor fix`' "$COMMAND"
}

@test "rig-loose-ends: filing requires per-issue exact approval and forbids silent creation" {
  grep -Fq 'Exact tracker write approval' "$COMMAND"
  grep -Fq 'One issue at a time.' "$COMMAND"
  grep -Fq 'If the proposal changes after approval, show it again and get a new approval.' "$COMMAND"
  grep -Fq 'Never create an issue for a `question`-state item' "$COMMAND"
  grep -Fq 'Do not edit files, commit, push, or open a PR as part of filing.' "$COMMAND"
  grep -Fq 'gh issue list --state all --search' "$COMMAND"
}

@test "rig-loose-ends: refuses to invent findings and treats unknowns separately" {
  grep -Fq 'Never add a finding to make the report look thorough' "$COMMAND"
  grep -Fq 'An empty finding section is a valid and expected result.' "$COMMAND"
  grep -Fq '## What could not be determined' "$COMMAND"
  grep -Fq 'Never convert an unknown into a pass.' "$COMMAND"
  grep -Fq 'Unverified is not true.' "$COMMAND"
  grep -Fq 'This is its own section, never folded into the findings' "$COMMAND"
}

@test "rig-loose-ends: ranks by blast radius, not by category" {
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

@test "rig-loose-ends: is visibly distinct from rig-self-feedback and rig-audit-claims" {
  grep -Fq 'Distinct from `/rig-self-feedback`' "$COMMAND"
  grep -Fq 'Distinct from `/rig-audit-claims`' "$COMMAND"
  grep -Fq "does not read or write \`RIG_GAPS.md\`" "$COMMAND"
  grep -Fq 'what was never claimed, never filed, or left dirty' "$COMMAND"
  grep -Fq '| `/rig-loose-ends` | What did we assert, file, leave dirty, and never track? |' "$COMMAND"
  run python3 - "$COMMAND" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
header = text.split("## Read-only contract", 1)[0]
assert "post-work omission audit" in header
assert "friction" in header, "rig-self-feedback distinction must name workflow friction"
assert "claimed fixes" in header, "rig-audit-claims distinction must name claimed fixes"
PY
  [ "$status" -eq 0 ]
}

@test "rig-loose-ends: discovers related projects from Rig indexes, never a hardcoded list" {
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

@test "rig-loose-ends: session window uses real record fields, not the resolve payload" {
  grep -Fq 'Record `confidence`, `state`, and `session_file`.' "$COMMAND"
  grep -Fq '`created_at` for the start, then `updated_at` (preferred) or `lifecycle.last_event_at` for the latest activity' "$COMMAND"
  grep -Fq 'the index also prefers `updated_at` over `last_event_at`' "$COMMAND"
  grep -Fq 'There is no `started_at` field in the resolve payload' "$COMMAND"
  grep -Fq 'A legacy flat record may carry `started_at` instead' "$COMMAND"
  run grep -Fq 'Record `started_at`' "$COMMAND"
  [ "$status" -ne 0 ]
}

@test "rig-loose-ends: tracker steps respect issue-tracking and never assume GitHub" {
  grep -Fq 'TRACKER=$(sed -n' "$COMMAND"
  grep -Fq 'TRACKER=${TRACKER:-github}' "$COMMAND"
  grep -Fq '## Tracker coverage' "$COMMAND"
  grep -Fq '`linear`, `trello`, `gus`' "$COMMAND"
  grep -Fq 'issue-tracking: $TRACKER; this audit queries GitHub only' "$COMMAND"
  grep -Fq 'Run the issue queries only under `$TRACKER=github`' "$COMMAND"
  grep -Fq 'Filing is GitHub-only.' "$COMMAND"
  grep -Fq 'Never treat the field name as proof the tracker is GitHub.' "$COMMAND"
}

@test "rig-loose-ends: documented commented config lines parse like the Rig's own reader" {
  local project="$BATS_TEST_TMPDIR/config-project"
  mkdir -p "$project"
  cat > "$project/CLAUDE.md" <<'MD'
base-branch: main          # integration branch all PRs target
issue-tracking: linear     # github | none | any tracker name
MD
  run python3 - "$COMMAND" "$project" <<'PY'
import os
import pathlib
import subprocess
import sys

text = pathlib.Path(sys.argv[1]).read_text()
project = sys.argv[2]
start = text.index("BASE=$(sed -n")
end = text.index("TRACKER=${TRACKER:-github}") + len("TRACKER=${TRACKER:-github}")
script = text[start:end] + '\nprintf "%s %s\\n" "$BASE" "$TRACKER"\n'
result = subprocess.run(
    ["bash", "-c", script],
    capture_output=True,
    text=True,
    env=dict(os.environ, REPO=project),
)
assert result.returncode == 0, result.stderr
assert result.stdout.strip() == "main linear", result.stdout
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
  [ "$status" -eq 0 ]
}

@test "rig-loose-ends: non-zero session-index status is a completed query" {
  grep -Fq 'A non-zero exit with a complete payload is a completed query, not a failed one.' "$COMMAND"
  grep -Fq 'exits `0` when `errors` is empty and `2` when it is not' "$COMMAND"
  grep -Fq 'do not skip this step because the exit status was 2' "$COMMAND"
  grep -Fq 'Exit `3` is different: it is a refusal' "$COMMAND"
  grep -Fq 'invalid_project_filter' "$COMMAND"
  grep -Fq 'session index --json --project current' "$COMMAND"
}

@test "rig-loose-ends: unsweepable rows and worktree duplicates are handled explicitly" {
  grep -Fq 'Skip `project: null` rows' "$COMMAND"
  grep -Fq 'record without a checkout' "$COMMAND"
  grep -Fq 'Dedupe by `project_identity`' "$COMMAND"
}

@test "rig-loose-ends: report vocabulary is mapped and version/label helpers are safe" {
  grep -Fq 'The two vocabularies map directly' "$COMMAND"
  grep -Fq '`verified-by-inspection` means you read the exact file' "$COMMAND"
  grep -Fq 'print("cannot determine")' "$COMMAND"
  grep -Fq 'never treated as `current`' "$COMMAND"
  grep -Fq 'Repeat --label once per label' "$COMMAND"
  grep -Fq 'text or unreadable manifest; no version metadata' "$COMMAND"
  grep -Fq '"$CODEX_GLOBAL_ROOT/.rig-global-manifest"' "$COMMAND"
  grep -Fq 'not installed (no global manifest at the resolved provider root)' "$COMMAND"
}

@test "rig-loose-ends: the global-layer check reads the resolved provider roots" {
  local block="$BATS_TEST_TMPDIR/global-layer.sh"
  python3 - "$COMMAND" "$block" <<'PY'
import pathlib, sys
lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
blocks, current = [], None
for line in lines:
    if current is None and line.strip().startswith("```bash"):
        current = []
    elif current is not None and line.strip().startswith("```"):
        blocks.append("\n".join(current))
        current = None
    elif current is not None:
        current.append(line)
for block in blocks:
    if "not installed (no global manifest" in block:
        pathlib.Path(sys.argv[2]).write_text(block + "\n")
        break
else:
    raise SystemExit("global-layer block not found")
PY
  [ -f "$block" ]

  local home="$BATS_TEST_TMPDIR/home" claude="$BATS_TEST_TMPDIR/claude-config"
  mkdir -p "$home" "$claude"

  run env HOME="$home" CLAUDE_CONFIG_DIR="$claude" /bin/bash "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$claude/.rig-global-manifest: not installed"* ]] || false
  [[ "$output" == *"$home/.agents/.rig-global-manifest: not installed"* ]] || false

  # The default layout with a legacy text manifest is still reported as a
  # legacy install with no version metadata, not as missing.
  mkdir -p "$home/.claude"
  printf '# The Rig global manifest\n' > "$home/.claude/.rig-global-manifest"
  run env HOME="$home" CLAUDE_CONFIG_DIR= /bin/bash "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$home/.claude/.rig-global-manifest: unknown (text or unreadable manifest"* ]] || false
}

@test "rig-loose-ends: the global-layer version compares numerically and prefers the run stamp (#871)" {
  local block="$BATS_TEST_TMPDIR/global-layer-version.sh"
  python3 - "$COMMAND" "$block" <<'PY'
import pathlib, sys
lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
blocks, current = [], None
for line in lines:
    if current is None and line.strip().startswith("```bash"):
        current = []
    elif current is not None and line.strip().startswith("```"):
        blocks.append("\n".join(current))
        current = None
    elif current is not None:
        current.append(line)
for block in blocks:
    if "not installed (no global manifest" in block:
        pathlib.Path(sys.argv[2]).write_text(block + "\n")
        break
else:
    raise SystemExit("global-layer block not found")
PY
  [ -f "$block" ]

  local home="$BATS_TEST_TMPDIR/home" root="$BATS_TEST_TMPDIR/layer-root"
  mkdir -p "$home" "$root"
  : > "$root/.rig-global-manifest"
  cat > "$root/.rig-global-manifest.json" <<'EOF'
{"schema_version": 1, "entries": {
  "CLAUDE.md": {"base_revision": "1.9.0", "installer_version": "1.9.0"},
  "skills/rig-debug-basics/SKILL.md": {"base_revision": "1.10.0", "installer_version": "1.10.0"}
}}
EOF
  # Lexicographic ordering would report 1.9.0 here.
  run env HOME="$home" CLAUDE_CONFIG_DIR="$root" /bin/bash "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$root/.rig-global-manifest: 1.10.0"* ]] || false

  # The run-level stamp outranks the per-entry fallback entirely, so a no-op
  # upgrade reports the installer version it ran at.
  python3 - "$root/.rig-global-manifest.json" <<'PY'
import json, sys
path = sys.argv[1]
with open(path) as fh:
    data = json.load(fh)
data["last_run_version"] = "1.11.0"
with open(path, "w") as fh:
    json.dump(data, fh, indent=2, sort_keys=True)
PY
  run env HOME="$home" CLAUDE_CONFIG_DIR="$root" /bin/bash "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$root/.rig-global-manifest: 1.11.0"* ]] || false
}

@test "rig-loose-ends: Codex and OpenCode generators accept the canonical file" {
  local codex="$BATS_TEST_TMPDIR/codex" opencode="$BATS_TEST_TMPDIR/opencode"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$codex" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  grep -Fq '## Read-only contract' "$codex/rig-loose-ends/references/command.md"

  run env PYTHONPATH="$REPO_ROOT/installer" python3 \
    "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$opencode" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  grep -Fq '## Read-only contract' "$opencode/rig-loose-ends.md"
}

@test "rig-help and how-it-works list rig-loose-ends next to rig-self-feedback" {
  run python3 - "$REPO_ROOT/templates/project/.claude/commands/rig-help.md" \
    "$REPO_ROOT/docs/how-it-works.md" <<'PY'
import pathlib
import sys

help_text, docs = (pathlib.Path(p).read_text() for p in sys.argv[1:3])
assert "| `/rig-loose-ends` |" in help_text
help_line = next(line for line in help_text.splitlines() if line.startswith("| `/rig-loose-ends` |"))
assert "Post-work omission audit" in help_line
assert "`/rig-self-feedback`" in help_line and "`/rig-audit-claims`" in help_line

docs_line = next(line for line in docs.splitlines() if line.startswith("| `/rig-loose-ends`"))
assert "Post-work omission audit" in docs_line
assert "`/rig-self-feedback`" in docs_line and "`/rig-audit-claims`" in docs_line
PY
  [ "$status" -eq 0 ]
  grep -n '/rig-self-feedback' "$REPO_ROOT/docs/how-it-works.md" >/dev/null
}

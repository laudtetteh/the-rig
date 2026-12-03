#!/usr/bin/env bats
#
# tests/test_command_cli_contract.bats — Command files and the CLI they route to
#
# Guards the drift that produced issue #802: a command file documented a
# `bin/rig` invocation the CLI never shipped, and `/rig-help` mixed CLI rows
# into a table of slash commands.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND_DIR="$REPO_ROOT/templates/project/.claude/commands"

@test "every documented bin/rig invocation names a verb that usage() advertises" {
  run python3 - "$REPO_ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
rig = (root / "templates/project/bin/rig").read_text()

# Verb paths exactly as usage() prints them: "rig doctor fix" -> "doctor fix".
try:
    usage = rig.split("usage() {", 1)[1].split("\n}\n", 1)[0]
except IndexError:
    raise SystemExit("usage() not found in templates/project/bin/rig")
verb_paths = set()
for line in usage.splitlines():
    match = re.match(r"^  rig ([a-z][a-z0-9-]*(?: [a-z][a-z0-9-]*)?)(?:\s|$)", line)
    if match:
        verb_paths.add(match.group(1))
if not verb_paths:
    raise SystemExit("usage() lists no verbs")
first_tokens = {path.split(" ", 1)[0] for path in verb_paths}
containers = {path.split(" ", 1)[0] for path in verb_paths if " " in path}

WORD = re.compile(r"[a-z][a-z0-9-]*\Z")
INVOCATION = re.compile(r"bin/rig(?![A-Za-z0-9_.-])[\"']?\s+")
TRIM = " \t`'\"()[]" + ":;,.!?"


def normalise(token):
    """Strip markdown and sentence punctuation without hiding `session:index`."""
    token = token.strip(TRIM)
    if token.endswith("'s"):
        token = token[:-2]
    return token


failures = []
paths = sorted((root / "templates/project/.claude/commands").glob("*.md"))
if not paths:
    raise SystemExit("no command files found")
for path in paths:
    for number, line in enumerate(path.read_text().splitlines(), 1):
        for match in INVOCATION.finditer(line):
            tokens = line[match.end():].split()
            if not tokens:
                continue
            first = normalise(tokens[0])
            if not WORD.fullmatch(first):
                # Shell syntax such as `]]` is not an invocation, but a word
                # glued to punctuation (`session:index`) is a malformed verb.
                if first[:1].isalpha() and first[:1].islower():
                    failures.append(f"{path.name}:{number}: {first}")
                continue
            if first in containers and len(tokens) > 1 and WORD.fullmatch(tokens[1]):
                verb = first + " " + tokens[1]
                following = 2
            else:
                verb = first
                following = 1
            if verb in verb_paths:
                continue
            if first in containers and len(tokens) == 1:
                # `bin/rig session` with no subcommand prints its own usage.
                continue
            if first in first_tokens:
                # A valid command followed by prose stays prose ("bin/rig doctor
                # found N failures"). A real invocation ends or takes a flag.
                if following < len(tokens) and not tokens[following].startswith("-"):
                    continue
            failures.append(f"{path.name}:{number}: bin/rig {verb}")

if failures:
    raise SystemExit(
        "documented bin/rig invocations that usage() does not advertise:\n"
        + "\n".join(failures)
    )
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

# Discovery belongs to the CLI. A router that reads records is a divergence.
# `find ` is here because a shell-out to `find "$HOME/.rig/projects"` bypasses
# the CLI just as surely as reading a `.jsonl` file does. Bare `ls ` is
# deliberately absent: it matches prose such as "fails `record_changed`".
RIG_SESSIONS_FORBIDDEN_TOKENS=(
  '.jsonl' 'memory/sessions' 'sessions/' 'os.listdir' 'glob('
  'os.walk' 'subprocess' 'python3' 'pathlib' 'find ' 'ls -' 'ls "'
)

rig_sessions_discovery_violation() {
  local command="$1" forbidden
  for forbidden in "${RIG_SESSIONS_FORBIDDEN_TOKENS[@]}"; do
    if grep -Fq -- "$forbidden" "$command"; then
      printf 'rig-sessions.md reimplements discovery: %s\n' "$forbidden"
      return 1
    fi
  done
}

@test "rig-sessions routes to bin/rig session instead of reading record files itself" {
  local command="$COMMAND_DIR/rig-sessions.md"
  [ -f "$command" ]
  grep -Fq 'REPO="$(git rev-parse --show-toplevel)"' "$command"
  grep -Fq '"$REPO/bin/rig" session' "$command"
  grep -Fq -- '--json' "$command"
  grep -Fq 'confirmation_token' "$command"
  grep -Fq 'no_write' "$command"
  run rig_sessions_discovery_violation "$command"
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "rig-sessions discovery guard rejects a router that shells out to find" {
  local seeded="$BATS_TEST_TMPDIR/rig-sessions-find.md"
  cp "$COMMAND_DIR/rig-sessions.md" "$seeded"
  printf '\nfind "$HOME/.rig/projects" -name '\''session-*.json'\''\n' >> "$seeded"
  run rig_sessions_discovery_violation "$seeded"
  if [ "$status" -eq 0 ]; then
    printf 'seeded find router passed the discovery guard\n'
    return 1
  fi
  case "$output" in
    *'reimplements discovery: find '*) ;;
    *)
      printf 'find token did not fire: %s\n' "$output"
      return 1
      ;;
  esac
}

@test "rig-sessions discovery guard rejects every forbidden token but keeps ls out" {
  local token seeded
  for token in "${RIG_SESSIONS_FORBIDDEN_TOKENS[@]}"; do
    if [ "$token" = 'ls ' ]; then
      printf 'bare "ls " matches prose and must stay out of the token list\n'
      return 1
    fi
    seeded="$BATS_TEST_TMPDIR/forbidden-token.md"
    printf '%s\n' "$token" > "$seeded"
    run rig_sessions_discovery_violation "$seeded"
    if [ "$status" -eq 0 ]; then
      printf 'discovery guard accepted forbidden token: %s\n' "$token"
      return 1
    fi
  done
  # The prose that made bare `ls ` unusable still passes the narrowed list.
  seeded="$BATS_TEST_TMPDIR/prose.md"
  printf 'or the selected anchors fails `record_changed`\n' > "$seeded"
  run rig_sessions_discovery_violation "$seeded"
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "rig-sessions scopes index queries to the current project unless --all is explicit" {
  run python3 - "$COMMAND_DIR" <<'PY'
import pathlib
import sys

command = (pathlib.Path(sys.argv[1]) / "rig-sessions.md").read_text()
text = command
rows = [
    line for line in text.splitlines()
    if line.startswith("|") and "bin/rig session index" in line
]
if not rows:
    raise SystemExit("no session index route documented")

problems = []
scoped = unscoped = 0
for row in rows:
    cells = [cell.strip() for cell in row.strip().strip("|").split("|")]
    invocation = cells[0]
    if "--all" in invocation:
        unscoped += 1
        if "--project current" in row:
            problems.append(f"--all route still scopes: {invocation}")
    else:
        scoped += 1
        if "--project current" not in row:
            problems.append(f"default route lost --project current: {invocation}")

if not scoped:
    problems.append("no default (project-scoped) index route")
if not unscoped:
    problems.append("no --all route")
for required in ("completed", "coverage.omitted_unrelated_errors", "coverage.scopes"):
    if required not in command:
        problems.append(f"rendering contract omits: {required}")
if "do not suggest a\nretry" not in command and "do not suggest a retry" not in command:
    problems.append("rendering contract does not rule out a retry on exit 2")

if problems:
    raise SystemExit("\n".join(problems))
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "rig-help keeps CLI rows out of slash-command tables and lists every CLI verb" {
  run python3 - "$COMMAND_DIR" <<'PY'
import pathlib
import re
import sys

commands = pathlib.Path(sys.argv[1])
lines = (commands / "rig-help.md").read_text().splitlines()

# Split on any heading level: a ### subsection is not part of its parent body,
# so an internal-verb list cannot satisfy a human-facing table assertion.
sections = {}
current = None
for line in lines:
    match = re.match(r"^#{2,6} (.+)$", line)
    if match:
        current = match.group(1).strip()
        sections[current] = []
    elif current is not None:
        sections[current].append(line)

slash_tables = [
    name for name, body in sections.items()
    if any(re.match(r"^\|\s*`/rig-", row) for row in body)
]
if "Session management" not in slash_tables:
    raise SystemExit("Session management is no longer a slash-command table")

stray = [
    f"{name}: {row.strip()}"
    for name in slash_tables
    for row in sections[name]
    if "bin/rig" in row
]
if stray:
    raise SystemExit("CLI rows inside a slash-command table:\n" + "\n".join(stray))

required = (
    "rig doctor", "rig doctor fix", "rig connector preflight",
    "rig worktree bootstrap", "rig session list", "rig session index",
    "rig session archive", "rig session doctor", "rig session legacy",
    "rig session repair", "rig sprint", "rig task inventory",
    "rig pr review-metadata", "rig memory validate", "rig memory repair-markers",
    "rig version",
)
table = "\n".join(sections.get("CLI commands (run directly)", []))
if not table:
    raise SystemExit("no '## CLI commands (run directly)' section")
internal = "\n".join(sections.get("Internal and hook verbs", []))
if not internal:
    raise SystemExit("no '### Internal and hook verbs' section")

def flat(text):
    return re.sub(r"\s+", " ", text)

missing = [verb for verb in required if f"`{verb}`" not in table]
if missing:
    raise SystemExit("CLI table omits user-facing verbs: " + ", ".join(missing))

overlap = [verb for verb in required if f"`{verb}`" in flat(internal)]
if overlap:
    raise SystemExit(
        "user-facing verbs also listed as internal: " + ", ".join(overlap)
    )
for internal_verb in ("rig session resolve", "rig memory workflow-lock"):
    if f"`{internal_verb}`" not in flat(internal):
        raise SystemExit(f"internal list omits: {internal_verb}")
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "rig-sessions documents every route and its confirm form" {
  run python3 - "$COMMAND_DIR" <<'PY'
import pathlib
import sys

text = (pathlib.Path(sys.argv[1]) / "rig-sessions.md").read_text()
lines = text.splitlines()
rows = [line for line in lines if line.startswith("|")]
first_cells = [row.strip().strip("|").split("|")[0].strip() for row in rows]

expected = {
    "bare": "`/rig-sessions`",
    "--search": "`/rig-sessions --search <term>`",
    "--stale": "`/rig-sessions --stale [--older-than <days>]`",
    "--all": "`/rig-sessions --all [--search <term>] [--stale [--older-than <days>]]`",
    "--doctor": "`/rig-sessions --doctor`",
    "--archive": "`/rig-sessions --archive [--older-than <days>]`",
    "--restore": "`/rig-sessions --restore`",
    "--legacy": "`/rig-sessions --legacy`",
    "--repair": "`/rig-sessions --repair`",
}
problems = [
    f"routing table lost the {name} row"
    for name, cell in expected.items()
    if cell not in first_cells
]

# Each write route needs an apply form, not just a preview.
confirm = text.split("## Confirm", 1)
if len(confirm) != 2:
    problems.append("no Confirm section")
else:
    body = confirm[1]
    for required in ("--confirm <token>", "--reason <reason>", "--restore <token>"):
        if required not in body:
            problems.append(f"Confirm section omits: {required}")
    for route in ("archive", "restore", "legacy quarantine", "legacy restore", "repair"):
        if f"| {route} |" not in body:
            problems.append(f"Confirm table omits the {route} apply form")

if problems:
    raise SystemExit("\n".join(problems))
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

#!/usr/bin/env bats
#
# tests/test_rig_do_command.bats — the CLI-as-skills contract (#805).
#
# `/rig-cli` is the universal passthrough that keeps 100% of `bin/rig` reachable
# from a skill, and the curated commands are thin adapters for high-frequency
# verbs. The invariants worth guarding are not cosmetic:
#
#   1. Every verb `usage()` advertises has a row in `/rig-cli`'s JSON-support
#      matrix. The table is what makes `--json` injection safe; a verb with no
#      row could be broken by an injected flag, so coverage is asserted as an
#      exact set, not as "the passthrough reaches it". The passthrough handles
#      verbs this file has not learned about by forwarding them without
#      `--json`, but that fallback is only safe because the table is complete.
#   2. Every curated command resolves the repository-local CLI, accepts
#      `-- <raw args>`, and points at `/rig-cli` for anything it does not cover.
#   3. `--help` delegates to the CLI, and launchers are printed, never executed.
#
# The coverage assertion is proved non-vacuous in the last test by feeding the
# same checker a copy with one table row removed and a copy with one usage verb
# removed; both must fail.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND_DIR="$REPO_ROOT/templates/project/.claude/commands"
RIG_DO="$COMMAND_DIR/rig-cli.md"

CURATED="rig-self-doctor rig-worktree rig-memory-check rig-self-task-status rig-self-version"

@test "rig-cli: command file exists with the adapter heading and a coverage table" {
  [ -f "$RIG_DO" ]
  [ "$(head -1 "$RIG_DO")" = "# Command: /rig-cli" ]
  grep -q '^## ' "$RIG_DO"
  grep -Fq '## Output mode' "$RIG_DO"
  grep -Fq '## Launchers' "$RIG_DO"
}

@test "rig-cli: every usage() verb has exactly one JSON-support row" {
  run python3 - "$REPO_ROOT" "$RIG_DO" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
command = pathlib.Path(sys.argv[2]).read_text()

usage_source = (root / "templates/project/bin/rig").read_text()
try:
    usage = usage_source.split("usage() {", 1)[1].split("\n}\n", 1)[0]
except IndexError:
    raise SystemExit("usage() not found in templates/project/bin/rig")

verbs = []
for line in usage.splitlines():
    match = re.match(r"^  rig ([a-z][a-z0-9-]*(?: [a-z][a-z0-9-]*)?)(?:\s|$)", line)
    if match:
        verbs.append(match.group(1))
if not verbs:
    raise SystemExit("usage() lists no verbs")

rows = re.findall(r"^\| `([a-z][a-z0-9 -]*)` \| (yes|no|n/a) \|", command, re.M)
if not rows:
    raise SystemExit("no JSON-support table rows in rig-cli.md")
listed = [verb for verb, _ in rows]
values = {verb: value for verb, value in rows}

missing = sorted(set(verbs) - set(listed))
extra = sorted(set(listed) - set(verbs))
duplicates = sorted({verb for verb in listed if listed.count(verb) > 1})
problems = []
if missing:
    problems.append("usage() verbs with no JSON-support row: " + ", ".join(missing))
if extra:
    problems.append("rows that name no usage() verb: " + ", ".join(extra))
if duplicates:
    problems.append("duplicate rows: " + ", ".join(duplicates))

# The verb set alone is not the contract: the value decides whether `--json`
# is injected. Pin the verbs whose value would break a call if flipped.
expected_values = {
    "worktree bootstrap": "no",   # rejects any extra argument
    "claude": "n/a",              # launcher, printed not executed
    "codex": "n/a",               # launcher, printed not executed
    "doctor": "yes",
    "version": "yes",             # supports --json despite undocumented help
}
for verb, expected in sorted(expected_values.items()):
    actual = values.get(verb)
    if actual != expected:
        problems.append(
            f"{verb} must be {expected!r}, found {actual!r}; "
            "the value decides whether --json is injected"
        )
if problems:
    raise SystemExit("\n".join(problems))

# The table alone is not the passthrough contract: the command must also say
# that unknown arguments are forwarded untouched, so no flag is filtered.
if "Every argument and flag is passed through verbatim" not in command:
    raise SystemExit("rig-cli.md lost the verbatim passthrough sentence")
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "rig-cli: -- forwarding, narrow --json injection, and --help delegation are documented" {
  run python3 - "$RIG_DO" <<'PY'
import pathlib
import re
import sys

text = re.sub(r"\s+", " ", pathlib.Path(sys.argv[1]).read_text())
required = [
    "The first `--` is the skill separator and is not sent to the CLI",
    "If the invocation already contains `--json`, change nothing.",
    "insert `--json` immediately after the verb and its subcommand",
    "before the caller's arguments",
    "Never append it after the arguments",
    "do not append it",
    "`--help` or `-h` delegates to the CLI",
    "never append `--json` to a help request",
    "before the literal CLI `--`",
    "For an unknown verb, run",
    "Do not guess a nearby verb.",
]
missing = [phrase for phrase in required if phrase not in text]
if missing:
    raise SystemExit("rig-cli.md no longer states:\n" + "\n".join(missing))
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "rig-cli: injected --json lands before a forwarded literal -- and the form parses" {
  # D1 regression: the documented `/rig-cli session-name set -- -- -name` must
  # become `session-name set --json -- -name`. Appending --json after the
  # arguments makes the CLI treat it as a second positional and exit 64.
  local project="$BATS_TEST_TMPDIR/cli"
  mkdir -p "$project"
  cp -R "$REPO_ROOT/templates/project/bin" "$project/bin"
  git -C "$project" init -q
  git -C "$project" config user.email test@example.com
  git -C "$project" config user.name Test
  git -C "$project" commit -q --allow-empty -m init
  mkdir -p "$project/.rig/memory/sessions"
  cd "$project"

  run bin/rig session-name set --json -- -name
  [ "$status" -ne 64 ] || { echo "injected form hit a usage error: $output"; return 1; }
  [[ "$output" == *not_found* ]] || return 1

  run bin/rig session-name set -- -name --json
  [ "$status" -eq 64 ] || { echo "appended --json unexpectedly parsed"; return 1; }
}

@test "rig-cli: launchers are printed and explicitly never executed" {
  grep -Fq 'never execute them' "$RIG_DO"
  grep -Fq 'A skill cannot start the' "$RIG_DO"
  grep -Fq 'session it is running inside' "$RIG_DO"
  grep -Fq 'cd <REPO> && bin/rig claude <args...>' "$RIG_DO"
  grep -Fq 'cd <REPO> && bin/rig codex <args...>' "$RIG_DO"
  run python3 - "$RIG_DO" <<'PY'
import pathlib
import re
import sys

text = pathlib.Path(sys.argv[1]).read_text()
# No block may execute a launcher: every mention must be the printed command
# form or a JSON-table note. A bare `"$REPO/bin/rig" claude` would run it.
for number, line in enumerate(text.splitlines(), 1):
    if re.search(r'bin/rig"?\s+(?:claude|codex)(?:\s|$)', line) and "cd <REPO>" not in line:
        if line.lstrip().startswith("|"):
            continue  # the JSON-support table names the launcher as n/a
        raise SystemExit(f"line {number} looks like an executed launcher: {line.strip()}")
PY
  [ "$status" -eq 0 ]
}

@test "rig-cli: uses the repository-local CLI, never a bare rig" {
  grep -Fq 'REPO="$(git rev-parse --show-toplevel)"' "$RIG_DO"
  grep -Fq '"$REPO/bin/rig"' "$RIG_DO"
  run python3 - "$RIG_DO" <<'PY'
import pathlib
import re
import sys

text = re.sub(r"\s+", " ", pathlib.Path(sys.argv[1]).read_text())
if 'Call `"$REPO/bin/rig"`, never a global `rig`' not in text:
    raise SystemExit("rig-cli.md lost its repository-local CLI rule")
PY
  [ "$status" -eq 0 ]
}

@test "curated commands: each resolves the CLI, forwards --, and points at /rig-cli" {
  local name file
  for name in $CURATED; do
    file="$COMMAND_DIR/$name.md"
    [ -f "$file" ] || { echo "missing curated command: $name.md"; return 1; }
    [ "$(head -1 "$file")" = "# Command: /$name" ] || { echo "$name.md has the wrong H1"; return 1; }
    grep -Fq 'REPO="$(git rev-parse --show-toplevel)"' "$file" || { echo "$name.md does not resolve REPO"; return 1; }
    grep -Fq '"$REPO/bin/rig"' "$file" || { echo "$name.md does not call the repository CLI"; return 1; }
    grep -Fq -- '-- <raw args>' "$file" || { echo "$name.md does not document -- forwarding"; return 1; }
    grep -Fq 'forwards everything after `--` verbatim' "$file" || { echo "$name.md does not forward raw args verbatim"; return 1; }
    grep -Fq '/rig-cli' "$file" || { echo "$name.md does not offer /rig-cli for the rest"; return 1; }
    grep -Fq -- '--help' "$file" || { echo "$name.md does not document --help delegation"; return 1; }
    grep -Fq 'never a global `rig`' "$file" || { echo "$name.md does not forbid a global rig"; return 1; }
  done
}

@test "curated commands: --help shows the CLI's own text and calls no bare rig" {
  local name file
  for name in $CURATED; do
    file="$COMMAND_DIR/$name.md"
    grep -Fq "CLI's own" "$file" || { echo "$name.md does not say help is the CLI's own"; return 1; }
    run python3 - "$file" <<'PY'
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
in_fence = False
for number, line in enumerate(path.read_text().splitlines(), 1):
    if line.lstrip().startswith("```"):
        in_fence = not in_fence
        continue
    if not in_fence:
        continue
    # A fenced command that starts with a bare `rig` cannot use the project
    # binary. `bin/rig` and `"$REPO/bin/rig"` are the only accepted forms; the
    # printed launcher example is intentionally a cd-scoped relative path.
    if re.search(r"(^|[;&|]\s*)rig\s+", line) and "bin/rig" not in line:
        raise SystemExit(f"{path.name}:{number}: bare rig invocation: {line.strip()}")
    if "bin/rig" in line and "$REPO/bin/rig" not in line and "cd <REPO>" not in line:
        raise SystemExit(f"{path.name}:{number}: relative bin/rig invocation: {line.strip()}")
PY
    if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
  done
}

@test "curated commands: each documents only the verbs it owns" {
  run python3 - "$COMMAND_DIR" <<'PY'
import pathlib
import re
import sys

commands = pathlib.Path(sys.argv[1])
expected = {
    "rig-self-doctor": {"doctor", "doctor fix"},
    "rig-worktree": {"worktree bootstrap"},
    "rig-memory-check": {"memory validate", "memory repair-markers"},
    "rig-self-task-status": {"task inventory"},
    "rig-self-version": {"version"},
}
invocation = re.compile(r'"\$REPO/bin/rig" ([a-z][a-z0-9-]*(?: [a-z][a-z0-9-]*)?)(?=\s|$)')
for name, verbs in expected.items():
    text = (commands / (name + ".md")).read_text()
    found = {match.group(1) for match in invocation.finditer(text)}
    # A documented invocation may be the subcommand container plus its verb.
    # Keep the check tolerant of help forms like `memory --help`, which name a
    # container only, but fail any verb outside the owned family.
    unexpected = {
        verb for verb in found
        if verb not in verbs and verb not in {"doctor", "memory", "worktree", "task", "version"}
    }
    if unexpected:
        raise SystemExit(f"{name}.md names verbs it does not own: {sorted(unexpected)}")
    if not (found & verbs):
        raise SystemExit(f"{name}.md never calls its own verb")
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "curated commands: /rig-self-doctor and /rig-self-task-status state their distinctions" {
  grep -Fq 'Distinct from `/rig-status --health`' "$COMMAND_DIR/rig-self-doctor.md"
  grep -Fq 'dashboard' "$COMMAND_DIR/rig-self-doctor.md"
  grep -Fq 'Distinct from `/rig-task`' "$COMMAND_DIR/rig-self-task-status.md"
  grep -Fq 'intake' "$COMMAND_DIR/rig-self-task-status.md"
  grep -Fq 'Distinct from `/rig-self-upgrade --version`' "$COMMAND_DIR/rig-self-version.md"
}

@test "rig-help: lists the new commands and keeps the directly-run CLI section honest" {
  run python3 - "$COMMAND_DIR" <<'PY'
import pathlib
import re
import sys

commands = pathlib.Path(sys.argv[1])
help_text = (commands / "rig-help.md").read_text()

new_names = ["rig-cli", "rig-self-doctor", "rig-worktree", "rig-memory-check",
             "rig-self-task-status", "rig-self-version"]
listed = set(re.findall(r"^\| `/([a-z-]+)(?: <[^`]+>)?` \|", help_text, re.M))
missing = [name for name in new_names if name not in listed]
if missing:
    raise SystemExit("rig-help omits: " + ", ".join(missing))

flat = " ".join(help_text.split())
if not re.search(r"Every runnable verb below.{0,140}?reachable through `/rig-cli", flat):
    raise SystemExit("rig-help does not advertise /rig-cli over the CLI table")
if "launchers are the exception" not in flat:
    raise SystemExit("rig-help no longer states the launcher exception")
for name in ("rig-self-doctor", "rig-worktree", "rig-memory-check", "rig-self-task-status", "rig-self-version"):
    if f"`/{name}`" not in help_text:
        raise SystemExit(f"rig-help CLI notes never point at /{name}")

row = next(line for line in help_text.splitlines() if line.startswith("| `rig sprint` |"))
for term in ("/rig-cli sprint", "/rig-sprint", "durable sprint state"):
    if term not in row:
        raise SystemExit(f"rig sprint row lost {term}: {row}")
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "docs, README, and changelog: the new surface is documented" {
  local docs="$REPO_ROOT/docs/how-it-works.md"
  local readme="$REPO_ROOT/README.md"
  local changelog="$REPO_ROOT/CHANGELOG.md"
  local name
  for name in rig-cli rig-self-doctor rig-worktree rig-memory-check rig-self-task-status rig-self-version; do
    grep -Fq "| \`/$name" "$docs" || { echo "how-it-works omits /$name"; return 1; }
    grep -Fq "/$name" "$readme" || { echo "README omits /$name"; return 1; }
    grep -Fq "/$name" "$changelog" || { echo "CHANGELOG omits /$name"; return 1; }
  done
  grep -Fq '/rig-cli <verb> [args...]' "$readme"
  grep -Fq '#805' "$changelog"
}

@test "coverage checker is non-vacuous: a dropped row or a dropped verb fails" {
  run python3 - "$REPO_ROOT" "$RIG_DO" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
command_path = pathlib.Path(sys.argv[2])
command = command_path.read_text()
usage_source = (root / "templates/project/bin/rig").read_text()
usage = usage_source.split("usage() {", 1)[1].split("\n}\n", 1)[0]
verbs = [
    match.group(1)
    for match in (
        re.match(r"^  rig ([a-z][a-z0-9-]*(?: [a-z][a-z0-9-]*)?)(?:\s|$)", line)
        for line in usage.splitlines()
    )
    if match
]

def check(text, usage_verbs):
    rows = re.findall(r"^\| `([a-z][a-z0-9 -]*)` \| (yes|no|n/a) \|", text, re.M)
    listed = [verb for verb, _ in rows]
    values = {verb: value for verb, value in rows}
    problems = []
    missing = sorted(set(usage_verbs) - set(listed))
    extra = sorted(set(listed) - set(usage_verbs))
    if missing:
        problems.append("missing")
    if extra:
        problems.append("extra")
    if values.get("worktree bootstrap") != "no":
        problems.append("no-json-value")
    if values.get("claude") != "n/a" or values.get("codex") != "n/a":
        problems.append("launcher-value")
    if "Every argument and flag is passed through verbatim" not in text:
        problems.append("passthrough")
    return problems

assert not check(command, verbs), "the real file must pass"
seeded_row = re.sub(r"^\| `doctor` \| yes \|.*\n", "", command, count=1, flags=re.M)
assert seeded_row != command, "seed did not remove a row"
assert check(seeded_row, verbs), "removing a row must fail the checker"
assert check(command, [verb for verb in verbs if verb != "version"]), \
    "removing a usage verb must fail the checker"
seeded_sentence = command.replace(
    "Every argument and flag is passed through verbatim", "Arguments are forwarded."
)
assert check(seeded_sentence, verbs), "removing the passthrough sentence must fail"
# A wrong JSON-support value is the defect that would inject `--json` into a
# verb that rejects it. Flipping the one `no` row must fail the checker.
seeded_value = command.replace(
    "| `worktree bootstrap` | no |", "| `worktree bootstrap` | yes |", 1
)
assert seeded_value != command, "seed did not flip a value"
assert check(seeded_value, verbs), "a flipped JSON-support value must fail"
seeded_launcher = command.replace("| `claude` | n/a |", "| `claude` | yes |", 1)
assert seeded_launcher != command, "seed did not flip a launcher value"
assert check(seeded_launcher, verbs), "a flipped launcher value must fail"
PY
  [ "$status" -eq 0 ]
}

@test "new command names avoid reserved names and the sessions/sweep collisions" {
  local reserved="$REPO_ROOT/installer/reserved-command-names.txt"
  local name
  for name in $CURATED; do
    run awk -v n="$name" 'NF == 2 && $1 !~ /^#/ && $2 == n { print }' "$reserved"
    [ -z "$output" ] || { echo "$name is reserved by a provider"; return 1; }
    [ "$name" != sessions ] || { echo "sessions is taken by /rig-sessions"; return 1; }
    [ "$name" != sweep ] || { echo "sweep is taken by /rig-loose-ends"; return 1; }
  done
}

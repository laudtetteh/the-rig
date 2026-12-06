#!/usr/bin/env bats
#
# tests/test_task_intake_policy.bats — issue #701
#
# `task-intake: required | suggest | off` (default `required`) is stated once in
# the provider-neutral project brain. The always-on global core and the
# on-demand workflow rule defer to that section, so a Claude, Codex, or OpenCode
# install reads the same policy.
#
# `required` preserves the previous routing and pre-tool pause; `suggest` offers
# intake without the pause; `off` removes both. An absent key means `required`,
# so existing projects need no change.
#
# This policy is guidance-only (the 2026-12-04 revalidation confirmed
# prompt-submit.sh never reads project configuration). The protected-path and
# secret guards stay unconditional at every value.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
PROJECT_BRAIN="$REPO_ROOT/templates/project/CLAUDE.md"
GLOBAL_BRAIN="$REPO_ROOT/templates/global/CLAUDE.md"
WORKFLOW="$REPO_ROOT/templates/global/rig-rules/workflow.md"
CODEX_BRAIN="$REPO_ROOT/templates/global/rig/global.md"
READER="$REPO_ROOT/templates/project/bin/rig-config"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEST_HOME="$BATS_TEST_TMPDIR/home"
  TEST_PROJECT="$BATS_TEST_TMPDIR/project"
  TEST_CONFIG="$BATS_TEST_TMPDIR/seed/CLAUDE.md"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT" "$(dirname "$TEST_CONFIG")"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email test@example.com
  git -C "$TEST_PROJECT" config user.name Test
  git -C "$TEST_PROJECT" commit -q --allow-empty -m init
}

# install_project STRATEGY AGENTS — install the current source into the seeded checkout.
install_project() {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only \
    --project-agent "$2" --target "$TEST_PROJECT" --project-name Test \
    --tracking repo --strategy "$1"
}

# read_setting CONFIG — the shared reader, with the documented default and enum.
read_setting() {
  run python3 "$READER" get "$1" task-intake \
    --default required --choices required,suggest,off
}

# value_row FILE VALUE — print the value-table row for VALUE, or nothing.
value_row() {
  python3 - "$1" "$2" <<'PY'
import pathlib, re, sys
text = pathlib.Path(sys.argv[1]).read_text()
row = next((line for line in text.splitlines()
            if re.match(r"^\| `%s` \|" % re.escape(sys.argv[2]), line)), "")
print(row)
PY
}

# set_task_intake VALUE|absent — seed or replace the single declaration.
set_task_intake() {
  python3 - "$TEST_PROJECT/CLAUDE.md" "$1" <<'PY'
import pathlib, re, sys
path, value = pathlib.Path(sys.argv[1]), sys.argv[2]
text = path.read_text()
text = re.sub(r"(?m)^task-intake:.*\n?", "", text)
if value != "absent":
    text += "\ntask-intake: %s\n" % value
path.write_text(text)
PY
}

# doctor_task_intake — the product-surface validation: state, detail, and fix.
doctor_task_intake() {
  run bash -c 'cd "$1" && bin/rig doctor --json' _ "$TEST_PROJECT"
  [ "$status" -le 1 ]
  printf '%s' "$output" | python3 -c '
import json, sys
item = next(c for c in json.load(sys.stdin)["checks"] if c["name"] == "task_intake_policy")
print(item["state"])
print(item.get("detail", ""))
print(item.get("fix", ""))
'
}

@test "project brain states the task-intake policy once with all three values" {
  run python3 - "$PROJECT_BRAIN" "$READER" <<'PY'
import pathlib, re, subprocess, sys

text = pathlib.Path(sys.argv[1]).read_text()
problems = []

# Exactly one declaration, and its default is `required`.
declarations = re.findall(r"(?m)^\s*task-intake:\s*(\S+)", text)
if declarations != ["required"]:
    problems.append("expected a single 'task-intake: required' declaration, got %r" % (declarations,))

for value, marker in (
    ("required", "also used when the key is absent"),
    ("suggest", "never wait, never block a tool call"),
    ("off", "No intake routing and no pre-tool pause"),
):
    row = next((line for line in text.splitlines()
                if re.match(r"^\| `%s` \|" % re.escape(value), line)), None)
    if row is None:
        problems.append("missing value row for %s" % value)
    elif marker not in row:
        problems.append("%s row omits %r" % (value, marker))

# The required row must keep the pre-tool pause and the linked-issue gate.
required_row = next((line for line in text.splitlines() if line.startswith("| `required` |")), "")
for phrase in ("wait for the answer before any tool call", "linked issue"):
    if phrase not in required_row:
        problems.append("required row omits %r" % phrase)

# The policy names the independent safeguards so `off` cannot be read as
# disabling them.
for phrase in ("protected paths", "secret scanning", "hook-enforced"):
    if phrase not in text:
        problems.append("policy does not name the independent safeguard %r" % phrase)

# The shipped scaffold line itself must parse through the product reader.
parsed = subprocess.run(
    [sys.executable, sys.argv[2], "get", sys.argv[1], "task-intake",
     "--default", "required", "--choices", "required,suggest,off"],
    capture_output=True, text=True)
if parsed.returncode != 0 or parsed.stdout.strip() != "required":
    problems.append("shipped scaffold declaration does not parse as required: %r / %r"
                    % (parsed.returncode, parsed.stdout.strip()))

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PY
  [ "$status" -eq 0 ]
}

@test "global core defers to the project policy instead of imposing a Claude-only gate" {
  run python3 - "$GLOBAL_BRAIN" <<'PY'
import pathlib, re, sys

raw = pathlib.Path(sys.argv[1]).read_text()
live = re.sub(r"<!--.*?-->", "", raw, flags=re.S)
problems = []

for phrase in ("task-intake:", "per the project's", "project `CLAUDE.md`"):
    if phrase not in live:
        problems.append("live core does not defer to the project policy: %r" % phrase)

# Each value has its own branch; the branch text carries its behaviour.
branches = {}
for match in re.finditer(r"(?m)^\s*- \*\*`(required|suggest|off)`\*\*(.*)$", live):
    branches[match.group(1)] = match.group(2)
if sorted(branches) != ["off", "required", "suggest"]:
    problems.append("missing value branches: %r" % sorted(branches))

if "proceed/redirect" not in branches.get("required", ""):
    problems.append("required branch does not apply the existing checks")
if "never wait" not in branches.get("suggest", "") or "never block" not in branches.get("suggest", ""):
    problems.append("suggest branch still pauses")
if "no intake routing" not in branches.get("off", "") or "no pre-tool pause" not in branches.get("off", ""):
    problems.append("off branch keeps the pause")

# The required path keeps the shipped pause verbatim.
if "**Wait for the user's response. Do not invoke any tool until they answer.**" not in live:
    problems.append("required path lost the pre-tool pause")

# The always-on core is Claude-only; it must not name a Claude-specific condition.
if "Claude-only" in live or "Claude Code only" in live:
    problems.append("the core presents the policy as a Claude-only condition")

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PY
  [ "$status" -eq 0 ]
}

@test "on-demand workflow rule points at the project policy without duplicating the table" {
  run python3 - "$WORKFLOW" <<'PY'
import pathlib, sys

text = pathlib.Path(sys.argv[1]).read_text()
flat = " ".join(text.split())
problems = []

for phrase in ("task-intake:", "(`required` when absent)", "canonical value table",
               "`required` offers and waits", "`suggest` offers without waiting",
               "`off` removes routing and the pause", "fails safe to `required`"):
    if phrase not in flat:
        problems.append("workflow rule omits %r" % phrase)

# The canonical table lives in the project brain; the on-demand rule is a
# pointer plus the enum, so a third copy cannot drift.
if "| Value | Behaviour |" in flat:
    problems.append("workflow rule duplicates the canonical value table")

if "`off` never disables the independent protected-path guard" not in flat:
    problems.append("workflow rule does not keep the independent guards on off")

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PY
  [ "$status" -eq 0 ]
}

@test "the Codex always-on brain carries the same task-intake policy" {
  run python3 - "$CODEX_BRAIN" <<'PY'
import pathlib, re, sys

live = re.sub(r"<!--.*?-->", "", pathlib.Path(sys.argv[1]).read_text(), flags=re.S)
problems = []

for phrase in ("`$rig-task` per the project's `task-intake:` setting",
               "(`required` when absent)", "canonical value table"):
    if phrase not in live:
        problems.append("Codex brain does not defer to the project policy: %r" % phrase)

branches = {}
for match in re.finditer(r"(?m)^\s*- \*\*`(required|suggest|off)`\*\*(.*)$", live):
    branches[match.group(1)] = match.group(2)
if sorted(branches) != ["off", "required", "suggest"]:
    problems.append("missing Codex value branches: %r" % sorted(branches))
if "never block" not in branches.get("suggest", ""):
    problems.append("Codex suggest branch still pauses")
if "no intake routing" not in branches.get("off", ""):
    problems.append("Codex off branch keeps the pause")

# The old unconditional lead must be gone, and the `$` sigil preserved.
if "**Gate freeform change requests through `$rig-task`.**" in live:
    problems.append("Codex brain keeps the unconditional intake lead")
if "**Wait for the user's response. Do not invoke any tool until they answer.**" not in live:
    problems.append("Codex required path lost the pre-tool pause")

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PY
  [ "$status" -eq 0 ]
}

@test "the shared reader resolves every value and defaults an absent key to required" {
  local value
  for value in required suggest off; do
    printf 'issue-tracking: github\ntask-intake: %s\n' "$value" > "$TEST_CONFIG"
    read_setting "$TEST_CONFIG"
    [ "$status" -eq 0 ]
    [ "$output" = "$value" ]
  done

  # Absent key: today's behaviour, no change required for existing projects.
  printf 'issue-tracking: github\n' > "$TEST_CONFIG"
  read_setting "$TEST_CONFIG"
  [ "$status" -eq 0 ]
  [ "$output" = required ]

  # A seeded invalid value is refused, not silently treated as a default.
  printf 'task-intake: sometimes\n' > "$TEST_CONFIG"
  read_setting "$TEST_CONFIG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"expected one of: required, suggest, off"* ]] || return 1
}

@test "a fresh project ships the policy to the Claude brain and the Codex instruction chain" {
  install_project merge both
  [ "$status" -eq 0 ]

  # Claude reads the project brain natively; the installed copy carries the policy
  # (the installer substitutes placeholders, so compare content, not bytes).
  grep -Fq '# Test — project brain' "$TEST_PROJECT/CLAUDE.md"
  grep -Fq 'task-intake: required' "$TEST_PROJECT/CLAUDE.md"
  [ -n "$(value_row "$TEST_PROJECT/CLAUDE.md" suggest)" ]
  [ -n "$(value_row "$TEST_PROJECT/CLAUDE.md" off)" ]

  # Codex loads the same project brain through its configured fallback.
  [ ! -e "$TEST_PROJECT/AGENTS.md" ]
  python3 - "$TEST_PROJECT/.codex/config.toml" <<'PY'
import ast, pathlib, re, sys
text = pathlib.Path(sys.argv[1]).read_text()
match = re.search(r"project_doc_fallback_filenames\s*=\s*(\[[^]]*\])", text)
if not match:
    raise SystemExit("Codex fallback list not written")
names = ast.literal_eval(match.group(1))
if names != ["CLAUDE.md"]:
    raise SystemExit("unexpected Codex fallback list: %r" % (names,))
PY

  # The generated Codex skill baseline exists, so Codex guidance is delivered.
  [ -f "$TEST_PROJECT/.agents/skills/rig-task/SKILL.md" ]
}

@test "an upgraded project keeps its user-owned brain and an absent key still means required" {
  install_project merge claude
  [ "$status" -eq 0 ]

  # Seed a pre-#701 brain: remove the declaration, keep the rest user-owned.
  python3 - "$TEST_PROJECT/CLAUDE.md" <<'PY'
import pathlib, re, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
text = re.sub(r"(?m)^task-intake: required.*\n", "", text)
path.write_text(text)
PY
  printf '\n# local customization\n' >> "$TEST_PROJECT/CLAUDE.md"

  install_project upgrade claude
  [ "$status" -eq 0 ]

  # The upgrade preserves the user-owned file instead of injecting the key.
  grep -Fq '# local customization' "$TEST_PROJECT/CLAUDE.md"
  run grep -c '^task-intake:' "$TEST_PROJECT/CLAUDE.md"
  [ "$status" -eq 1 ]
  [ "$output" = 0 ]

  # With the key absent, the documented default keeps today's behaviour.
  read_setting "$TEST_PROJECT/CLAUDE.md"
  [ "$status" -eq 0 ]
  [ "$output" = required ]
}

@test "doctor validates task-intake and an unrecognized value fails safe to required" {
  install_project merge claude
  [ "$status" -eq 0 ]

  # Absent key: the documented default is reported, not silently skipped.
  set_task_intake absent
  out="$(doctor_task_intake)"
  [ "$(printf '%s\n' "$out" | sed -n 1p)" = pass ]
  printf '%s' "$out" | grep -q 'task-intake: required'

  # Each declared value is accepted and reported.
  local value
  for value in required suggest off; do
    set_task_intake "$value"
    out="$(doctor_task_intake)"
    [ "$(printf '%s\n' "$out" | sed -n 1p)" = pass ]
    printf '%s' "$out" | grep -q "task-intake: $value"
  done

  # An unrecognized value fails the product-surface check with repair guidance;
  # guidance treats it as `required` instead of letting it pass silently.
  set_task_intake sometimes
  out="$(doctor_task_intake)"
  [ "$(printf '%s\n' "$out" | sed -n 1p)" = fail ]
  printf '%s' "$out" | grep -q 'expected one of: required, suggest, off'
  printf '%s' "$out" | grep -q 'set task-intake to required, suggest, or off'
}

@test "the policy is guidance-only and the independent safeguards stay unconditional" {
  # No hook or installer consumer: the 2026-12-04 revalidation confirmed
  # prompt-submit.sh reads housekeeping flags, never project configuration.
  run grep -rn 'task-intake' \
    "$REPO_ROOT/templates/project/.claude/hooks" \
    "$REPO_ROOT/templates/project/.husky" \
    "$REPO_ROOT/install.sh"
  [ "$status" -eq 1 ]

  # Protected paths and secret scanning remain enforced at every value.
  grep -Fq 'RIG_PROTECTED' "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh"
  grep -Fq 'BLOCKED_PATHS=(' "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh"
  grep -Fq 'gitleaks' "$REPO_ROOT/templates/project/.husky/pre-commit"
}

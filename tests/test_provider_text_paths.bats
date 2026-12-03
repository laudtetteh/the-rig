#!/usr/bin/env bats

# Provider text must name this install's own artifacts in its own invocation
# form. Canonical command bodies are written for Claude Code; the Codex and
# OpenCode renderers rewrite them, and shared process text stays
# provider-neutral. These tests hold both rules in place.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  FAKE_BIN="$TEST_ROOT/bin"
  mkdir -p "$TEST_HOME" "$FAKE_BIN"
  printf '#!/usr/bin/env bash\nif [ "${1:-}" = "--version" ]; then printf "opencode v2.4.2\\n"; fi\n' \
    > "$FAKE_BIN/opencode"
  chmod +x "$FAKE_BIN/opencode"
}

teardown() { rm -rf "$TEST_ROOT"; }

install_provider() {
  local provider="$1"
  local project="$TEST_ROOT/$provider"
  mkdir -p "$project"
  git -C "$project" init -q
  env HOME="$TEST_HOME" PATH="$FAKE_BIN:$PATH" bash "$INSTALLER" \
    --project-only --project-agent "$provider" --target "$project" \
    --strategy merge --tracking repo
}

# Scan generated provider artifacts for project-local `.claude/` references.
# A reference is allowed only from its own context, exactly as the production
# transform decides: a template-tree prefix, the Claude global layer, a regex
# matcher that must classify every provider's manifest entries, or a block that
# operates on Claude's own install (inventory and diagnostics name real paths).
# A line that merely mentions one of those elsewhere does not excuse another
# match.
scan_provider_artifacts() {
  local target="$1"
  shift
  python3 - "$target" "$@" <<'PY'
from pathlib import Path
import re
import sys

target = Path(sys.argv[1])
roots = [target / name for name in sys.argv[2:]]
reference = re.compile(r"\.claude/(?:commands|skills)(?:/[^\s`'\")]*)?(?![A-Za-z0-9_.-])")
inventory_call = re.compile(r"re\.(?:compile|fullmatch|match|search|sub)\([^)]*$")
marker_start = "<!-- rig:claude-target-only:start -->"
marker_end = "<!-- rig:claude-target-only:end -->"
marker_token = "rig:claude-target-only:"
fence = re.compile(r"^ {0,3}(`{3,}|~{3,})")


def allowed(line, start):
    before = line[:start]
    if before.endswith(("templates/project/", "$TEMPLATES/")):
        return True
    if before.endswith(("~/", "$HOME/")):
        return True
    # Inside an unclosed re.<fn>(...) call that classifies manifest paths.
    return bool(inventory_call.search(before))


def marked_lines(lines, label):
    """Return protected line numbers, failing closed on any malformed marker.

    Written independently of every transform parser so a shared bug cannot
    excuse a bad artifact. Fenced examples are text, not structure.
    """
    protected, problems = set(), []
    open_fence, depth = None, 0
    for number, line in enumerate(lines, 1):
        fence_match = fence.match(line)
        if open_fence is not None:
            if depth:
                protected.add(number)
            if (fence_match is not None
                    and fence_match.group(1)[0] == open_fence[0]
                    and len(fence_match.group(1)) >= len(open_fence)):
                open_fence = None
            continue
        if fence_match is not None:
            if depth:
                protected.add(number)
            open_fence = fence_match.group(1)
            continue
        stripped = line.strip()
        if marker_token not in line:
            if depth:
                protected.add(number)
            continue
        protected.add(number)
        if stripped == marker_start:
            if depth:
                problems.append(f"{label}:{number}: nested marker start")
            depth += 1
        elif stripped == marker_end:
            if not depth:
                problems.append(f"{label}:{number}: marker end without a start")
            else:
                depth -= 1
        else:
            problems.append(f"{label}:{number}: marker is not on its own line")
    if depth:
        problems.append(f"{label}: marker start is never closed")
    return protected, problems


failures = []
for root in roots:
    for path in sorted(root.rglob("*.md")):
        label = str(path.relative_to(target))
        lines = path.read_text(encoding="utf-8").splitlines()
        protected, problems = marked_lines(lines, label)
        failures.extend(problems)
        for number, line in enumerate(lines, 1):
            for match in reference.finditer(line):
                if number in protected or allowed(line, match.start()):
                    continue
                failures.append(f"{label}:{number}: {match.group(0)}")
if failures:
    print("\n".join(failures))
    raise SystemExit(1)
PY
}

@test "Codex artifacts name Codex skill paths, never Claude command paths" {
  run install_provider codex
  [ "$status" -eq 0 ]
  [ -f "$TEST_ROOT/codex/.agents/skills/rig-upgrade/references/command.md" ]
  run scan_provider_artifacts "$TEST_ROOT/codex" .agents/skills
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output"
    return 1
  fi
  # The rewrite points at the generated artifact this install created. A
  # delete instruction names the whole skill directory, because the wrapper
  # and the reference are one installed skill.
  /usr/bin/grep -Fq '.agents/skills/${f%.md}/references/command.md' \
    "$TEST_ROOT/codex/.agents/skills/rig-upgrade/references/command.md"
  /usr/bin/grep -Fq 'delete `.agents/skills/rig-kickoff/`' \
    "$TEST_ROOT/codex/.agents/skills/rig-kickoff/references/command.md"
  if /usr/bin/grep -Fq 'delete `.agents/skills/rig-kickoff/references/command.md`' \
    "$TEST_ROOT/codex/.agents/skills/rig-kickoff/references/command.md"; then
    return 1
  fi
  # A Claude-target-gated diagnostic keeps naming the real directory, so the
  # operator can act on it.
  /usr/bin/grep -Fq 'commands: no .claude/commands/ directory' \
    "$TEST_ROOT/codex/.agents/skills/rig-upgrade/references/command.md"
}

@test "OpenCode artifacts name OpenCode command paths, never Claude command paths" {
  run install_provider opencode
  [ "$status" -eq 0 ]
  [ -f "$TEST_ROOT/opencode/.opencode/commands/rig-upgrade.md" ]
  run scan_provider_artifacts "$TEST_ROOT/opencode" .opencode/commands .opencode/skills
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output"
    return 1
  fi
  /usr/bin/grep -Fq '.opencode/commands/${f%.md}.md' \
    "$TEST_ROOT/opencode/.opencode/commands/rig-upgrade.md"
  /usr/bin/grep -Fq '.opencode/commands/rig-kickoff.md' \
    "$TEST_ROOT/opencode/.opencode/commands/rig-kickoff.md"
}

@test "Codex generator refuses malformed marker blocks instead of failing open" {
  run python3 - "$REPO_ROOT" "$BATS_TEST_TMPDIR" <<'PY'
import pathlib
import subprocess
import sys

root, scratch = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
generator = root / "installer/generate-codex-skills.py"
label = ".claude/commands/rig-fixture.md"
start = "<!-- rig:claude-target-only:start -->"
end = "<!-- rig:claude-target-only:end -->"

valid = [
    "# Command: /rig-fixture",
    "## Notes",
    "",
    "Before: `.claude/commands/rig-ship.md`",
    start,
    "Protected: `.claude/commands/rig-ship.md`",
    end,
    "After: `.claude/commands/rig-ship.md`",
    "",
]
valid_text = "\n".join(valid)
cases = {
    "unbalanced start": (valid_text.replace(end + "\n", ""), "marker start is never closed"),
    "unbalanced end": ("\n".join(line for line in valid if line != start),
                       "marker end without a matching start"),
    "nested": (valid_text.replace("Protected:", start + "\nProtected:"),
               "nested marker start"),
    "inline": (valid_text.replace(start, "example " + start),
               "marker must be on a line by itself"),
}

for name, (text, expected) in cases.items():
    case_dir = scratch / name.replace(" ", "-")
    case_dir.mkdir()
    source = case_dir / "rig-fixture.md"
    source.write_text(text, encoding="utf-8")
    output = case_dir / "out"
    proc = subprocess.run(
        [sys.executable, str(generator), "--output", str(output),
         "--base-branch", "main", str(source)],
        capture_output=True, text=True)
    assert proc.returncode != 0, f"{name}: generator accepted the block"
    assert label in proc.stderr, f"{name}: error does not name {label}:\n{proc.stderr}"
    assert expected in proc.stderr, f"{name}: missing {expected!r}:\n{proc.stderr}"
    assert not (output / "rig-fixture/references/command.md").exists(), \
        f"{name}: wrote a generated reference before failing"
print("all marker failure modes rejected with a file and line")
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "a marker inside a fenced example does not toggle the Codex rewrite" {
  run python3 - "$REPO_ROOT" "$BATS_TEST_TMPDIR" <<'PY'
import pathlib
import subprocess
import sys

root, scratch = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
source = scratch / "rig-fixture.md"
source.write_text("\n".join([
    "# Command: /rig-fixture",
    "## Notes",
    "",
    "```markdown",
    "<!-- rig:claude-target-only:start -->",
    "```",
    "",
    "After the example: `.claude/commands/rig-ship.md`",
    "",
]), encoding="utf-8")
output = scratch / "fenced-out"
proc = subprocess.run(
    [sys.executable, str(root / "installer/generate-codex-skills.py"),
     "--output", str(output), "--base-branch", "main", str(source)],
    capture_output=True, text=True)
assert proc.returncode == 0, proc.stderr
body = (output / "rig-fixture/references/command.md").read_text(encoding="utf-8")
assert "After the example: `.agents/skills/rig-ship/references/command.md`" in body, body
assert "<!-- rig:claude-target-only:start -->" in body, body
print("fenced marker stayed verbatim and did not protect the following line")
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "a valid marker block is preserved verbatim and only its block is protected" {
  run python3 - "$REPO_ROOT" "$BATS_TEST_TMPDIR" <<'PY'
import pathlib
import subprocess
import sys

root, scratch = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
start = "<!-- rig:claude-target-only:start -->"
end = "<!-- rig:claude-target-only:end -->"
source = scratch / "rig-fixture.md"
source.write_text("\n".join([
    "# Command: /rig-fixture",
    "## Notes",
    "",
    "Before: `.claude/commands/rig-ship.md`",
    start,
    "Protected: `.claude/commands/rig-ship.md`",
    end,
    "After: `.claude/commands/rig-ship.md`",
    "",
]), encoding="utf-8")
output = scratch / "valid-out"
proc = subprocess.run(
    [sys.executable, str(root / "installer/generate-codex-skills.py"),
     "--output", str(output), "--base-branch", "main", str(source)],
    capture_output=True, text=True)
assert proc.returncode == 0, proc.stderr
body = (output / "rig-fixture/references/command.md").read_text(encoding="utf-8")
assert body.splitlines() == [
    "# Command: $rig-fixture",
    "## Notes",
    "",
    "Before: `.agents/skills/rig-ship/references/command.md`",
    start,
    "Protected: `.claude/commands/rig-ship.md`",
    end,
    "After: `.agents/skills/rig-ship/references/command.md`",
], body
print("valid block protected verbatim; surrounding lines rewritten")
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "OpenCode renderer refuses an unbalanced marker start" {
  local source="$BATS_TEST_TMPDIR/rig-unbalanced.md"
  printf '%s\n' '# Command: /rig-fixture' '## Notes' \
    '<!-- rig:claude-target-only:start -->' \
    'Protected: `.claude/commands/rig-ship.md`' > "$source"
  run python3 "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$BATS_TEST_TMPDIR/unbalanced-out" \
    --base-branch main "$source"
  [ "$status" -ne 0 ]
  [[ "$output" == *"marker start is never closed"* ]] || return 1
  [[ "$output" == *".claude/commands/rig-unbalanced.md"* ]] || return 1
  [ ! -e "$BATS_TEST_TMPDIR/unbalanced-out" ]
}

@test "shared process, rule, memory, task, and brain text names commands without a prefix" {
  python3 - "$REPO_ROOT/templates/project" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
# The Claude command sources under .claude/commands/ are Claude's adapters,
# where `/rig-*` is the correct invocation form. Everything else ships to
# every provider and must stay neutral. A match is allowed only when the text
# immediately before it frames the slash form as Claude Code's own syntax, so
# the framing cannot excuse an unrelated invocation later on the same line.
claude_context = re.compile(r"in Claude Code,? `$")
shared = [root / "CLAUDE.md", root / "PROJECT_BRIEF.md",
          root / "docs/features/README.md"]
for directory in ("processes", "rules", "memory", "tasks/backlog"):
    shared.extend(sorted((root / ".rig" / directory).glob("*.md")))
invocations = (
    re.compile(r"(?<![A-Za-z0-9_./-])/(rig-[a-z0-9-]+)"),
    re.compile(r"(?<![A-Za-z0-9_.-])\$(rig-[a-z0-9-]+)"),
)
failures = []
for path in shared:
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        for pattern in invocations:
            for match in pattern.finditer(line):
                if claude_context.search(line[:match.start()]):
                    continue
                failures.append(
                    "%s:%d: %s" % (path.relative_to(root), number, match.group(0))
                )
if failures:
    print("\n".join(failures))
    raise SystemExit(1)
PY
}

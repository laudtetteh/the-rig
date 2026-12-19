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
  [ -f "$TEST_ROOT/codex/.agents/skills/rig-self-upgrade/references/command.md" ]
  run scan_provider_artifacts "$TEST_ROOT/codex" .agents/skills
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output"
    return 1
  fi
  # The rewrite points at the generated artifact this install created. A
  # delete instruction names the whole skill directory, because the wrapper
  # and the reference are one installed skill.
  /usr/bin/grep -Fq '.agents/skills/${f%.md}/references/command.md' \
    "$TEST_ROOT/codex/.agents/skills/rig-self-upgrade/references/command.md"
  /usr/bin/grep -Fq 'delete `.agents/skills/rig-kickoff/`' \
    "$TEST_ROOT/codex/.agents/skills/rig-kickoff/references/command.md"
  if /usr/bin/grep -Fq 'delete `.agents/skills/rig-kickoff/references/command.md`' \
    "$TEST_ROOT/codex/.agents/skills/rig-kickoff/references/command.md"; then
    return 1
  fi
  # A Claude-target-gated diagnostic keeps naming the real directory, so the
  # operator can act on it.
  /usr/bin/grep -Fq 'commands: no .claude/commands/ directory' \
    "$TEST_ROOT/codex/.agents/skills/rig-self-upgrade/references/command.md"
}

@test "OpenCode artifacts name OpenCode command paths, never Claude command paths" {
  run install_provider opencode
  [ "$status" -eq 0 ]
  [ -f "$TEST_ROOT/opencode/.opencode/commands/rig-self-upgrade.md" ]
  run scan_provider_artifacts "$TEST_ROOT/opencode" .opencode/commands .opencode/skills
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output"
    return 1
  fi
  /usr/bin/grep -Fq '.opencode/commands/${f%.md}.md' \
    "$TEST_ROOT/opencode/.opencode/commands/rig-self-upgrade.md"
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
    # A fence left open above a genuine block makes the block look like
    # documentation. The generator must name the line where the fence opened
    # rather than rewrite the protected reference and exit 0.
    "unterminated fence": ("\n".join([
        valid[0], valid[1], "", "```markdown",
        start, "Protected: `.claude/commands/rig-ship.md`", "",
    ]), ":4: code fence is never closed"),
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

@test "OpenCode renderer refuses an unterminated fence above a marker block" {
  local source="$BATS_TEST_TMPDIR/rig-open-fence.md"
  printf '%s\n' '# Command: /rig-fixture' '## Notes' '' '```markdown' \
    '<!-- rig:claude-target-only:start -->' \
    'Protected: `.claude/commands/rig-ship.md`' > "$source"
  run python3 "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$BATS_TEST_TMPDIR/open-fence-out" \
    --base-branch main "$source"
  [ "$status" -ne 0 ]
  [[ "$output" == *":4: code fence is never closed"* ]] || return 1
  [[ "$output" == *".claude/commands/rig-open-fence.md"* ]] || return 1
  [ ! -e "$BATS_TEST_TMPDIR/open-fence-out" ]
}

@test "the three marker parsers agree on one corpus, including fence balance" {
  run python3 - "$REPO_ROOT" <<'PY'
import ast
import importlib.util
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])


def load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


canonical = load(root / "installer/marker_blocks.py", "marker_blocks_canonical")
codex = load(root / "installer/generate-codex-skills.py", "codex_marker_generator")

# `bin/rig` is Bash: its marker parser lives in a `python3 <<'PY'` heredoc, so
# it cannot be imported. Rebuild only the marker names from that heredoc's AST
# and exec them, which compares the shipped parser without running the doctor.
script = (root / "templates/project/bin/rig").read_text(encoding="utf-8")
heredocs = re.findall(r"<<'PY'\n(.*?)^PY$", script, re.S | re.M)
blocks = [block for block in heredocs if "def marker_block_lines(" in block]
assert len(blocks) == 1, f"expected one marker parser heredoc, found {len(blocks)}"
wanted = {"MARKER_START", "MARKER_END", "MARKER_TOKEN", "MARKER_FENCE"}
nodes = []
for node in ast.parse(blocks[0]).body:
    if isinstance(node, (ast.Import, ast.ImportFrom)):
        nodes.append(node)
    elif isinstance(node, ast.Assign) and any(
            isinstance(target, ast.Name) and target.id in wanted
            for target in node.targets):
        nodes.append(node)
    elif isinstance(node, ast.ClassDef) and node.name == "MarkerBlockError":
        nodes.append(node)
    elif isinstance(node, ast.FunctionDef) and node.name == "marker_block_lines":
        nodes.append(node)
installed = {"__name__": "rig_marker_parser"}
exec(compile(ast.Module(body=nodes, type_ignores=[]), "bin/rig", "exec"), installed)

implementations = {
    "installer/marker_blocks.py": canonical,
    "installer/generate-codex-skills.py": codex,
    "templates/project/bin/rig": installed,
}


def outcome(implementation, body, label):
    if isinstance(implementation, dict):
        function = implementation["marker_block_lines"]
    else:
        function = implementation.marker_block_lines
    try:
        return ("ok", sorted(function(body, label)))
    except ValueError as exc:
        return ("error", " ".join(str(exc).split()))


start = "<!-- rig:claude-target-only:start -->"
end = "<!-- rig:claude-target-only:end -->"
corpus = {
    "valid block": "\n".join([
        "# Command: /rig-fixture", "## Notes", "",
        "Before", start, "Protected: `.claude/commands/rig-ship.md`", end,
        "After", ""]),
    "fenced example": "\n".join([
        "# Command: /rig-fixture", "## Notes", "", "```markdown", start, "```",
        "", "After", ""]),
    "tilde fence": "\n".join([
        "# Command: /rig-fixture", "~~~", start, end, "~~~", ""]),
    "long closing fence": "\n".join([
        "# Command: /rig-fixture", "````", start, end, "`````", ""]),
    "no markers no fences": "# Command: /rig-fixture\n## Notes\n\nPlain text.\n",
    "balanced fence no markers": "# Command: /rig-fixture\n```sh\necho hi\n```\n",
    "unterminated fence above block": "\n".join([
        "# Command: /rig-fixture", "## Notes", "", "```markdown", start,
        "Protected: `.claude/commands/rig-ship.md`", ""]),
    "unterminated fence no markers": "# Command: /rig-fixture\n```markdown\ntext\n",
    "unbalanced start": "\n".join(["# Command: /rig-fixture", start, "text", ""]),
    "unbalanced end": "\n".join(["# Command: /rig-fixture", end, ""]),
    "nested": "\n".join(["# Command: /rig-fixture", start, start, end, ""]),
    "inline marker": "\n".join([
        "# Command: /rig-fixture", "text " + start, end, ""]),
}
label = ".claude/commands/rig-fixture.md"
for name, body in corpus.items():
    results = {impl: outcome(implementation, body, label)
               for impl, implementation in implementations.items()}
    baseline = results["installer/marker_blocks.py"]
    for impl, result in results.items():
        assert result == baseline, (
            f"{name}: {impl} disagrees with installer/marker_blocks.py\n"
            f"  canonical: {baseline}\n  {impl}: {result}")

status, detail = outcome(canonical, corpus["unterminated fence above block"], label)
assert status == "error", status
assert ":4: code fence is never closed" in detail, detail
status, detail = outcome(canonical, corpus["balanced fence no markers"], label)
assert status == "ok" and detail == [], (status, detail)
print(f"three marker parsers agree on {len(corpus)} bodies")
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

# Provider-neutral guard (#900). The audit found canonical command prose that
# assumed Claude at the reader's desk: "Claude will ask", "closing Claude Code".
# Generated copies inherit it verbatim, so a Codex or OpenCode reader is told to
# close an application they are not running. These two tests hold the boundary:
# generated artifacts may not carry Claude-only behavioural wording outside a
# `rig:claude-target-only` block, and shared process/rule/brain text may not say
# "both providers" (or similar) without naming OpenCode where it applies. The
# bare word "Claude" is deliberately not linted; `(Claude only)` labels, Claude
# hooks, `additionalContext`, and the global brain must keep naming Claude.
claude_speech() {
  python3 - "$@" <<'PY'
from pathlib import Path
import re
import sys

# A line that describes what Claude does is Claude-only wording. It is allowed
# only in a block that operates on Claude's own install, which the generators
# preserve verbatim between the marker lines.
speech = re.compile(r"\bClaude (?:will|can|should|must|reads|asks)\b|closing Claude Code")
marker_start = "<!-- rig:claude-target-only:start -->"
marker_end = "<!-- rig:claude-target-only:end -->"
fence = re.compile(r"^ {0,3}(`{3,}|~{3,})")


def protected(lines):
    """Return line numbers inside a fence-aware marked block (1-based)."""
    inside, open_fence, out = False, None, set()
    for number, line in enumerate(lines, 1):
        fence_match = fence.match(line)
        if open_fence is not None:
            out.add(number)
            if (fence_match is not None
                    and fence_match.group(1)[0] == open_fence[0]
                    and len(fence_match.group(1)) >= len(open_fence)):
                open_fence = None
            continue
        if fence_match is not None:
            if inside:
                out.add(number)
            open_fence = fence_match.group(1)
            continue
        stripped = line.strip()
        if stripped == marker_start:
            inside = True
            out.add(number)
        elif stripped == marker_end:
            out.add(number)
            inside = False
        elif inside:
            out.add(number)
    return out


def scan(label, lines):
    guarded = protected(lines)
    found = []
    for number, line in enumerate(lines, 1):
        if number in guarded:
            continue
        for match in speech.finditer(line):
            found.append(f"{label}:{number}: {match.group(0)}")
    return found


def check(roots):
    failures = []
    for root in roots:
        root = Path(root)
        for path in sorted(root.rglob("*.md")):
            failures.extend(scan(str(path.relative_to(root)),
                                 path.read_text(encoding="utf-8").splitlines()))
    return failures


# Seed both sides of the rule: an unmarked line is caught, a marked line is not.
seed = [
    "# Command: /rig-fixture",
    "Claude will ask which PR merged.",
    marker_start,
    "Claude will ask which PR merged.",
    "Before closing Claude Code for the day",
    marker_end,
]
seed_failures = scan("seed.md", seed)
if seed_failures != ["seed.md:2: Claude will"]:
    raise SystemExit("guard seed did not isolate the unmarked line: "
                     + repr(seed_failures))

failures = check(sys.argv[1:])
if failures:
    print("\n".join(failures))
    raise SystemExit(1)
print("generated provider text carries no unmarked Claude-only behaviour")
PY
}

@test "generated Codex and OpenCode artifacts drop Claude-only behavioural wording" {
  run install_provider codex
  [ "$status" -eq 0 ]
  run install_provider opencode
  [ "$status" -eq 0 ]
  run claude_speech "$TEST_ROOT/codex/.agents/skills" \
    "$TEST_ROOT/opencode/.opencode/commands"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output"
    return 1
  fi
}

@test "shared and command provider text names OpenCode when it groups providers" {
  run install_provider codex
  [ "$status" -eq 0 ]
  run install_provider opencode
  [ "$status" -eq 0 ]
  python3 - "$REPO_ROOT" "$TEST_ROOT" <<'PY'
from pathlib import Path
import re
import sys

repo, scratch = Path(sys.argv[1]), Path(sys.argv[2])
templates = repo / "templates/project"
grouping = re.compile(r"both providers?|either provider|both surfaces", re.IGNORECASE)

# Markdown provider prose only. Shell comments are out of scope for this
# guard: `templates/project/.rig/contextual-tips.sh` still words its provider
# check for Claude and Codex, and its OpenCode availability gap is #897.
shared = [templates / "CLAUDE.md", templates / "PROJECT_BRIEF.md",
          templates / "docs/features/README.md"]
for directory in ("processes", "rules"):
    shared.extend(sorted((templates / ".rig" / directory).glob("*.md")))
# Canonical command sources and the global skills/commands that generate Codex
# personal skills. Three audited phrases lived in `.claude/commands/`, so a
# guard that skips them cannot enforce its own claim.
shared.extend(sorted((templates / ".claude/commands").glob("*.md")))
shared.extend(sorted((templates / ".codex/skills").rglob("*.md")))
shared.extend(sorted((repo / "templates/global/commands").glob("*.md")))
shared.extend(sorted((repo / "templates/global/skills").glob("*.md")))
# Generated copies, built by the real generators above.
for provider in ("codex", "opencode"):
    target = scratch / provider
    shared.extend(sorted((target / ".agents/skills").rglob("*.md")))
    shared.extend(sorted((target / ".opencode/commands").glob("*.md")))
    shared.extend(sorted((target / ".opencode/skills").rglob("SKILL.md")))

# The scan must actually cover each delivered surface.
for required in (templates / ".claude/commands/rig-self-upgrade.md",
                 scratch / "opencode/.opencode/commands/rig-self-upgrade.md"):
    if required not in shared:
        raise SystemExit(f"guard scan omits {required}")
if not any(path.name == "SKILL.md" for path in shared
           if ".opencode/skills" in str(path)):
    raise SystemExit("guard scan omits generated OpenCode skills")


def scan(lines, label="seed"):
    found = []
    for index, line in enumerate(lines):
        for match in grouping.finditer(line):
            # OpenCode is named on the same line or immediately beside it.
            neighbours = lines[max(0, index - 1): index + 2]
            if any("OpenCode" in neighbour for neighbour in neighbours):
                continue
            found.append(f"{label}:{index + 1}: {match.group(0)}")
    return found


# Seed both sides: a bare grouping fails, the same sentence with OpenCode passes.
if scan(["Claude and Codex share these files; both providers read the same rules."]) \
        != ["seed:1: both providers"]:
    raise SystemExit("guard seed did not isolate the unlabelled line")
if scan(["Claude Code, Codex, and OpenCode: both providers read the same rules."]) != []:
    raise SystemExit("guard seed rejected a sentence that names OpenCode")
# Seed the command-shaped path too, so re-adding the phrase to a command fails.
seed_command = scratch / "seed/.claude/commands/rig-fixture.md"
seed_command.parent.mkdir(parents=True, exist_ok=True)
seed_command.write_text("Both providers carry the same examples.\n", encoding="utf-8")
if not scan(seed_command.read_text(encoding="utf-8").splitlines()):
    raise SystemExit("guard seed missed a command-shaped violation")

failures = []
for path in shared:
    try:
        label = str(path.relative_to(repo))
    except ValueError:
        label = str(path)
    failures.extend(scan(path.read_text(encoding="utf-8").splitlines(), label))
if failures:
    print("\n".join(failures))
    raise SystemExit(1)
PY
}

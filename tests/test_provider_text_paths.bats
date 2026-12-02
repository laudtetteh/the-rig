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
claude_target_start = "rig:claude-target-only:start"
claude_target_end = "rig:claude-target-only:end"


def allowed(line, start):
    before = line[:start]
    if before.endswith(("templates/project/", "$TEMPLATES/")):
        return True
    if before.endswith(("~/", "$HOME/")):
        return True
    # Inside an unclosed re.<fn>(...) call that classifies manifest paths.
    return bool(inventory_call.search(before))


failures = []
for root in roots:
    for path in sorted(root.rglob("*.md")):
        claude_target = False
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if claude_target_start in line:
                claude_target = True
            for match in reference.finditer(line):
                if claude_target or allowed(line, match.start()):
                    continue
                failures.append(
                    "%s:%d: %s" % (path.relative_to(target), number, match.group(0))
                )
            if claude_target_end in line:
                claude_target = False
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

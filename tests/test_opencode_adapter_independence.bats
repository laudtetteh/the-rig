#!/usr/bin/env bats
#
# tests/test_opencode_adapter_independence.bats
#
# Each OpenCode adapter must stand alone. A hard import from one adapter's tree
# into another made the session adapter unloadable when the guard was deleted,
# while doctor kept reporting the session capability as passing — the opposite
# of the "a project can have one without the other" claim.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  ADAPTERS="$REPO_ROOT/templates/project/.opencode"
}

@test "no OpenCode file imports another adapter's tree" {
  python3 - "$ADAPTERS" <<'PYEOF'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
if not root.is_dir():
    raise SystemExit(f"missing adapter root: {root}")

# Static and dynamic forms, including a template-literal specifier.
spec_re = re.compile(
    r"""(?:from\s*|import\s*\(\s*|require\s*\(\s*|import\s+)['"`]([^'"`]+)['"`]"""
)
target_re = re.compile(r"(?:^|\.\./|/)(rig-[a-z-]+)/")


def owner(path, root):
    # Directory name for a core module, file stem for a plugin entry. Compare
    # relative parts only: an absolute path may contain "rig-" in a parent
    # directory such as the worktree name.
    rel = path.relative_to(root)
    for part in rel.parts[:-1]:
        if part.startswith("rig-"):
            return part
    if rel.parts and rel.parts[0] == "plugins":
        return path.stem
    return None


bad = []
for path in sorted(root.rglob("*")):
    if not path.is_file() or path.suffix not in {".mjs", ".ts", ".js"}:
        continue
    if "node_modules" in path.parts:
        continue
    mine = owner(path, root)
    for number, line in enumerate(path.read_text(errors="replace").splitlines(), 1):
        for specifier in spec_re.findall(line):
            match = target_re.search(specifier)
            if match and match.group(1) != mine:
                rel = path.relative_to(root)
                bad.append(f"{rel}:{number} imports {match.group(1)}")
if bad:
    raise SystemExit("cross-adapter imports:\n" + "\n".join(bad))
PYEOF
}

@test "the OpenCode boundary never denies an adapter that ships beside it" {
  python3 - "$REPO_ROOT" <<'PYEOF'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
sys.path.insert(0, str(root / "installer"))
from opencode_workflow_contract import OPEN_CODE_BOUNDARY, guard_body

import re

plugins = {path.stem for path in (root / "templates/project/.opencode/plugins").glob("rig-*.ts")}
flat = re.sub(r"\s+", " ", OPEN_CODE_BOUNDARY).lower()
# The boundary said "does not install an OpenCode lifecycle, session ... adapter"
# for four releases after those adapters shipped, because no test compared the
# sentence to the directory (#932). Match the normalized sentence, not a
# line-wrapped substring.
denials = {
    "does not install an opencode lifecycle, session": "rig-session",
    "no opencode session adapter": "rig-session",
    "does not install an opencode lifecycle": "rig-lifecycle",
}
for phrase, adapter in denials.items():
    if adapter in plugins and phrase in flat:
        raise SystemExit(f"boundary denies {adapter}: {phrase}")
if "rig-session" in plugins and "session-binding adapter" not in flat:
    raise SystemExit("rig-session.ts ships but the boundary does not name the binding adapter")
if {"rig-lifecycle", "rig-observer"} & plugins and "observation adapters" not in flat:
    raise SystemExit("observation adapters ship but the boundary does not name them")
# No command-name entry gate: a gate is only honest when the command body itself
# states the requirement, so the generator must not prepend one.
body = guard_body("rig-wrap", "# Command: /rig-wrap\n")
if "Stop before starting" in body or "unavailable in the OpenCode project delivery tier" in body:
    raise SystemExit("guard_body reintroduced a blanket entry gate")
PYEOF
}

@test "every adapter directory carries a core module and a plugin entry" {
  local name
  for name in "$ADAPTERS"/rig-*/; do
    name="$(basename "$name")"
    [ -f "$ADAPTERS/$name/core.mjs" ] || { echo "missing core for $name"; return 1; }
  done
  for name in "$ADAPTERS"/rig-*/; do
    name="$(basename "$name")"
    [ -f "$ADAPTERS/plugins/$name.ts" ] || { echo "missing plugin for $name"; return 1; }
  done
}

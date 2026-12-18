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
body = guard_body("rig-session-end", "# Command: /rig-session-end\n")
if "Stop before starting" in body or "unavailable in the OpenCode project delivery tier" in body:
    raise SystemExit("guard_body reintroduced a blanket entry gate")
PYEOF
}

@test "every OpenCode plugin import resolves against its sibling core module" {
  # The captured failure this guards: #1076 and the 2026-12-12 server log
  # reported `SyntaxError: Export named 'isTestedVersion' not found in
  # ../rig-lifecycle/core.mjs`. The plugin then never registers, no lifecycle
  # log is written, and nothing reports it. A static parse catches the split
  # before a runtime has to.
  python3 - "$ADAPTERS" <<'PYEOF'
import pathlib
import re
import shutil
import sys
import tempfile

root = pathlib.Path(sys.argv[1])
if not (root / "plugins").is_dir():
    raise SystemExit(f"missing plugin root: {root / 'plugins'}")

IMPORT_RE = re.compile(
    r"""^[ \t]*import\s*\{([^}]*)\}\s*from\s*["'](\.\./rig-[a-z0-9-]+/core\.mjs)["']""",
    re.MULTILINE,
)
EXPORT_RE = re.compile(
    r"\bexport\s+(?:async\s+)?(?:const|let|var|function|class)\s+([A-Za-z_$][\w$]*)"
)
EXPORT_LIST_RE = re.compile(r"\bexport\s*\{([^}]*)\}")


def exports_of(core):
    text = core.read_text(errors="replace")
    names = set(EXPORT_RE.findall(text))
    for block in EXPORT_LIST_RE.findall(text):
        for item in block.split(","):
            name = item.strip().split(" as ")[-1].strip()
            if name:
                names.add(name)
    return names


def pairing_problems(tree_root):
    problems = []
    for plugin in sorted((tree_root / "plugins").glob("rig-*.ts")):
        text = plugin.read_text(errors="replace")
        for block, specifier in IMPORT_RE.findall(text):
            core = (plugin.parent / specifier).resolve()
            if not core.is_file():
                problems.append(f"{plugin.name}: missing {specifier}")
                continue
            available = exports_of(core)
            for item in block.split(","):
                name = item.strip().split(" as ")[0].strip()
                if name and name not in available:
                    problems.append(f"{plugin.name}: {name} is not exported by {specifier}")
    return problems


problems = pairing_problems(root)
if problems:
    raise SystemExit("plugin/core pairing broken:\n" + "\n".join(problems))

# Seeded: reproduce the exact historical failure in a copy and require the same
# check to report it. A guard that cannot fail is not a guard.
with tempfile.TemporaryDirectory() as tmp:
    copy = pathlib.Path(tmp) / ".opencode"
    shutil.copytree(root, copy)
    target = copy / "rig-lifecycle" / "core.mjs"
    text = target.read_text()
    seeded = text.replace("export function isTestedVersion(", "function isTestedVersion(", 1)
    if seeded == text:
        raise SystemExit("seed failed: could not remove the isTestedVersion export")
    target.write_text(seeded)
    observed = pairing_problems(copy)
    if not any("isTestedVersion" in item for item in observed):
        raise SystemExit("seeded missing export was not detected: " + repr(observed))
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

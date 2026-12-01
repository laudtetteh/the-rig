#!/usr/bin/env bats
#
# tests/test_opencode_adapter_independence.bats
#
# Each OpenCode adapter must stand alone. A hard import from one adapter's tree
# into another made the session adapter unloadable when the guard was deleted,
# while doctor kept reporting the session check as passing — the opposite of
# the "a project can have one without the other" claim.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  ADAPTERS="$REPO_ROOT/templates/project/.opencode"
}

@test "OpenCode adapters do not import from another adapter's tree" {
  python3 - "$ADAPTERS" <<'PYEOF'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
names = sorted(p.name for p in root.glob("rig-*") if p.is_dir())
if not names:
    raise SystemExit(f"no adapter directories under {root}")

import_re = re.compile(r"""(?:from|import)\s+['"][^'"]*?/(rig-[a-z-]+)/""")
bad = []
for name in names:
    files = list((root / name).rglob("*.mjs")) + [root / "plugins" / f"{name}.ts"]
    for path in files:
        if not path.is_file():
            continue
        for number, line in enumerate(path.read_text().splitlines(), 1):
            for target in import_re.findall(line):
                if target != name:
                    bad.append(f"{path.name}:{number} imports {target}")
if bad:
    raise SystemExit("cross-adapter imports:\n" + "\n".join(bad))
PYEOF
}

@test "each adapter directory carries its own core module" {
  for name in rig-guard rig-session rig-lifecycle rig-observer; do
    [ -f "$ADAPTERS/$name/core.mjs" ]
    [ -f "$ADAPTERS/plugins/$name.ts" ]
  done
}

#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  PLUGIN="$REPO_ROOT/templates/project/.opencode/plugins/rig-guard.ts"
  CORE="$REPO_ROOT/templates/project/.opencode/rig-guard/core.mjs"
}

@test "guard adapter pins exactly OpenCode 2.4.2 and registers one execute-before hook" {
  [ -f "$PLUGIN" ]
  [ -f "$CORE" ]
  run grep -F 'SUPPORTED_VERSION = "2.4.2"' "$CORE"
  [ "$status" -eq 0 ]
  run grep -F 'ctx?.tool?.hook' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F '"execute.before"' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'RIG_PROTECTED_PATH_DENIED' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F '[REPO]/.rigpath' "$REPO_ROOT/templates/project/.rig/rules/protected-paths.txt"
  [ "$status" -eq 0 ]
  run grep -F '[REPO]/.rigpath' "$CORE"
  [ "$status" -eq 0 ]
}

@test "guard adapter does not claim lifecycle, session, or parity support" {
  run grep -F 'does not implement' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'lifecycle events' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'session' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'supported = version === SUPPORTED_VERSION' "$PLUGIN"
  [ "$status" -eq 0 ]
}

@test "installer classifies the guard as Rig-owned and gates it on OpenCode" {
  run grep -F '.opencode/plugins/rig-guard.ts' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F '.opencode/rig-guard/*' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F 'has_agent "$PROJECT_AGENT" opencode' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F 'opencode-native' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F '"opencode-native"' "$REPO_ROOT/installer/validate-manifest-provenance.py"
  [ "$status" -eq 0 ]
}

@test "guard live fixture is pinned and makes no lifecycle or parity claim" {
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/guard-contract.sh"
  run grep -F 'EXPECTED_VERSION" != "2.4.2"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"lifecycle_claim": False' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"session_claim": False' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"protected_path_parity_claim": False' "$FIXTURE"
  [ "$status" -eq 0 ]
}

@test "V2.4.2 guard denies protected mutations and allows ordinary writes" {
  [ "${RIG_OPENCODE_GUARD_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_GUARD_LIVE=1 for the exact installed V2.4.2 guard probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run env OPENCODE_BIN="$OPENCODE_BIN" EXPECTED_VERSION=2.4.2 bash "$REPO_ROOT/tests/fixtures/opencode/guard-contract.sh"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2"
assert evidence["lifecycle_claim"] is False
assert evidence["session_claim"] is False
assert evidence["protected_path_parity_claim"] is False
for name in ("write_protected", "edit_protected", "shell_protected", "shell_external", "malformed_write"):
    case = evidence["cases"][name]
    assert case["deny_observed"] is True, (name, case)
    assert case["mutation_prevented"] is True, (name, case)
    assert case["provider_requests"] > 0, (name, case)
allowed = evidence["cases"]["write_allowed"]
assert allowed["deny_observed"] is False and allowed["mutation_prevented"] is True, allowed
assert evidence["denial_log_entries"] == 5, evidence
PY
}

@test "OpenCode install records the guard as Rig-owned and doctor reports it" {
  local target="$BATS_TEST_TMPDIR/oc-project"
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$target" "$bin"
  git -C "$target" init -q
  printf '{"scripts":{}}\n' > "$target/package.json"
  # CI has no OpenCode binary; the installer requires the pinned version.
  cat > "$bin/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$bin/opencode"
  run env PATH="$bin:$PATH" bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Test --tracking repo --strategy merge --project-agent opencode --yes
  [ "$status" -eq 0 ]
  [ -f "$target/.opencode/plugins/rig-guard.ts" ]
  [ -f "$target/.opencode/rig-guard/core.mjs" ]
  python3 - "$target" <<'PY'
import json, sys
from pathlib import Path
target = Path(sys.argv[1])
entries = json.loads((target / ".rig/memory/.rig-manifest.json").read_text())["entries"]
for rel in (".opencode/plugins/rig-guard.ts", ".opencode/rig-guard/core.mjs"):
    entry = entries[rel]
    assert entry["owner"] == "rig", (rel, entry)
    assert entry["source"] == "opencode-native", (rel, entry)
    assert entry["provider"] == "opencode", (rel, entry)
PY
  run "$target/bin/rig" doctor --json
  [ -n "$output" ]
  python3 - "$output" <<'PY'
import json, sys
checks = {item["name"]: item for item in json.loads(sys.argv[1])["checks"]}
assert checks["opencode_guard_adapter"]["state"] == "pass", checks["opencode_guard_adapter"]
assert "pre-write enforcement installed" in checks["opencode_guard_adapter"]["detail"]
PY
}

@test "Claude-only install writes neither guard file and records neither in the manifest" {
  local target="$BATS_TEST_TMPDIR/claude-only-project"
  mkdir -p "$target"
  git -C "$target" init -q
  printf '{"scripts":{}}\n' > "$target/package.json"
  run bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Test --tracking repo --strategy merge --project-agent claude --yes
  [ "$status" -eq 0 ]
  [ ! -e "$target/.opencode/plugins/rig-guard.ts" ]
  [ ! -e "$target/.opencode/rig-guard/core.mjs" ]
  python3 - "$target" <<'PY'
import json, sys
from pathlib import Path
target = Path(sys.argv[1])
guard = (".opencode/plugins/rig-guard.ts", ".opencode/rig-guard/core.mjs")
flat = target / ".rig/memory/.rig-manifest"
if flat.exists():
    for line in flat.read_text().splitlines():
        for rel in guard:
            assert rel not in line, (rel, line)
provenance = target / ".rig/memory/.rig-manifest.json"
if provenance.exists():
    entries = json.loads(provenance.read_text()).get("entries", {})
    for rel in guard:
        assert rel not in entries, (rel, entries.get(rel))
PY
}

@test "stealth worktree bootstrap copies only the Rig-owned guard, not user plugins" {
  local primary="$BATS_TEST_TMPDIR/primary"
  local external="$BATS_TEST_TMPDIR/external"
  local linked="$BATS_TEST_TMPDIR/linked"
  mkdir -p "$primary/.opencode/plugins" "$primary/.opencode/rig-guard" \
    "$primary/.rig/memory" "$external/memory"
  printf '%s\n' "$external" > "$primary/.rigpath"
  printf '// guard\n' > "$primary/.opencode/plugins/rig-guard.ts"
  printf '// core\n' > "$primary/.opencode/rig-guard/core.mjs"
  printf '// user plugin\n' > "$primary/.opencode/plugins/custom.ts"
  python3 - "$primary" "$external" <<'PY'
import hashlib, json, sys
from pathlib import Path
primary, external = map(Path, sys.argv[1:])
entries, lines = {}, []
for rel in (".opencode/plugins/rig-guard.ts", ".opencode/rig-guard/core.mjs"):
    digest = hashlib.sha256((primary / rel).read_bytes()).hexdigest()
    lines.append(f"{digest}  {rel}")
    entries[rel] = {"owner": "rig", "source": "opencode-native",
                    "generator": "install.sh", "provider": "opencode",
                    "type": "file", "sha256": digest}
(external / "memory/.rig-manifest").write_text("\n".join(lines) + "\n")
(external / "memory/.rig-manifest.json").write_text(
    json.dumps({"schema_version": 1, "entries": entries}))
PY
  git -C "$primary" init -q
  printf '.opencode/\n' > "$primary/.git/info/exclude"
  git -C "$primary" -c user.email=t@example.com -c user.name=T commit -qm init --allow-empty
  git -C "$primary" worktree add -q "$linked"
  mkdir -p "$primary/bin"
  cp "$REPO_ROOT/templates/project/bin/rig" "$REPO_ROOT/templates/project/bin/rig-path.py" "$primary/bin/"
  chmod +x "$primary/bin/rig"
  run bash -c 'cd "$1" && "$2" worktree bootstrap' bash "$linked" "$primary/bin/rig"
  [ "$status" -eq 0 ]
  [ -f "$linked/.opencode/plugins/rig-guard.ts" ]
  [ -f "$linked/.opencode/rig-guard/core.mjs" ]
  [ ! -e "$linked/.opencode/plugins/custom.ts" ]
}

@test "stealth install excludes the guard from git and keeps user OpenCode files visible" {
  local root="$BATS_TEST_TMPDIR/stealth"
  local target="$root/project"
  local rig_dir="$root/rig-dir"
  mkdir -p "$target/.opencode/plugins" "$root/home" "$root/bin"
  git -C "$target" init -q
  printf '// user plugin\n' > "$target/.opencode/plugins/custom.ts"
  cat > "$root/bin/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$root/bin/opencode"
  run env HOME="$root/home" PATH="$root/bin:$PATH" bash "$REPO_ROOT/install.sh" \
    --project-only --project-agent opencode --target "$target" \
    --tracking stealth --rig-dir "$rig_dir" --strategy merge
  [ "$status" -eq 0 ]
  git -C "$target" check-ignore -q .opencode/plugins/rig-guard.ts
  git -C "$target" check-ignore -q .opencode/rig-guard/core.mjs
  if git -C "$target" check-ignore -q .opencode/plugins/custom.ts; then return 1; fi
  run python3 "$REPO_ROOT/installer/audit-stealth.py" "$target"
  [ "$status" -eq 0 ]
}

@test "guard core denies protected, malformed, alias, symlink, and multi-target mutations" {
  command -v node >/dev/null || skip "node is required for the OpenCode adapter unit test"
  run node --input-type=module - "$CORE" "$REPO_ROOT/templates/project/.rig/rules/protected-paths.txt" <<'JS'
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync, symlinkSync } from "node:fs"
import { tmpdir } from "node:os"
import path from "node:path"
import { pathToFileURL } from "node:url"

const core = await import(pathToFileURL(process.argv[2]).href)
const root = mkdtempSync(path.join(tmpdir(), "rig-guard-unit-"))
const external = mkdtempSync(path.join(tmpdir(), "rig-guard-external-"))
mkdirSync(path.join(external, "rules"), { recursive: true })
mkdirSync(path.join(external, "processes"), { recursive: true })
mkdirSync(path.join(root, ".rig", "memory"), { recursive: true })
mkdirSync(path.join(root, ".claude", "hooks"), { recursive: true })
mkdirSync(path.join(root, "linkdir"), { recursive: true })
writeFileSync(path.join(root, "CLAUDE.md"), "x\n")
writeFileSync(path.join(external, "rules", "protected-paths.txt"),
  "[RIG_DIR]/processes/\n[RIG_DIR]/rules/\n[REPO]/CLAUDE.md\n[REPO]/.rigpath\n[REPO]/.claude/hooks/\n")
writeFileSync(path.join(root, ".rigpath"), external + "\n")
symlinkSync(path.join(root, "CLAUDE.md"), path.join(root, "linkdir", "escape.md"))

const rigDir = core.resolveRigDir(root)
if (rigDir !== external) throw new Error("expected .rigpath to win: " + rigDir)
const rules = core.loadRules({ root, rigDir })
const decide = (tool, input, version = "2.4.2") =>
  core.decide({ event: { tool, input }, root, rigDir, rules, cwd: root, version, supported: version === core.SUPPORTED_VERSION })

const expectations = [
  ["write protected", decide("write", { path: path.join(root, "CLAUDE.md") }), true],
  ["write relative alias", decide("write", { path: "./CLAUDE.md" }), true],
  ["write non-protected", decide("write", { path: "src/ok.ts" }), false],
  ["write malformed", decide("write", { content: "x" }), true],
  ["edit protected", decide("edit", { filePath: ".claude/hooks/pre-tool.sh" }), true],
  ["shell protected", decide("shell", { command: "echo x > CLAUDE.md" }), true],
  ["shell variable", decide("shell", { command: "echo x > $RIG_DIR/processes/state.md" }), true],
  ["shell non-protected", decide("shell", { command: "npm test" }), false],
  ["shell ordinary word", decide("shell", { command: "echo rules processes" }), false],
  ["patch multi-target", decide("apply_patch", { patch: "*** Begin Patch\n*** Update File: src/ok.ts\n@@\n-a\n+b\n*** Update File: CLAUDE.md\n@@\n-a\n+b\n*** End Patch\n" }), true],
  ["patch unparseable", decide("apply_patch", { patch: "garbage" }), true],
  ["symlink escape", decide("write", { path: "linkdir/escape.md" }), true],
  ["external protected", decide("write", { path: path.join(external, "processes", "x.md") }), true],
  ["rigpath pointer", decide("write", { path: ".rigpath" }), true],
  ["unknown version protected", decide("write", { path: "CLAUDE.md" }, "2.5.0"), true],
  ["unknown tool", decide("read", { path: "CLAUDE.md" }), false],
]
for (const [name, result, expected] of expectations) {
  if (result.deny !== expected) throw new Error(`${name}: expected deny=${expected}, got ${JSON.stringify(result)}`)
}

// Prove the rules actually shipped to projects cover the pointer and hooks,
// not just the adapter's built-in fallback.
const shippedRoot = mkdtempSync(path.join(tmpdir(), "rig-guard-shipped-"))
const shippedRigDir = path.join(shippedRoot, ".rig")
mkdirSync(path.join(shippedRigDir, "rules"), { recursive: true })
writeFileSync(path.join(shippedRigDir, "rules", "protected-paths.txt"), readFileSync(process.argv[3], "utf8"))
const shippedRules = core.loadRules({ root: shippedRoot, rigDir: shippedRigDir })
const shipped = (tool, input) =>
  core.decide({ event: { tool, input }, root: shippedRoot, rigDir: shippedRigDir, rules: shippedRules, cwd: shippedRoot, version: "2.4.2", supported: true })
for (const [name, result, expected] of [
  ["shipped: CLAUDE.md", shipped("write", { path: path.join(shippedRoot, "CLAUDE.md") }), true],
  ["shipped: .rigpath", shipped("write", { path: path.join(shippedRoot, ".rigpath") }), true],
  ["shipped: hook", shipped("edit", { path: path.join(shippedRoot, ".claude/hooks/pre-tool.sh") }), true],
  ["shipped: husky", shipped("write", { path: path.join(shippedRoot, ".husky/pre-commit") }), true],
  ["shipped: ordinary file", shipped("write", { path: path.join(shippedRoot, "src/a.ts") }), false],
]) {
  if (result.deny !== expected) throw new Error(`${name}: expected deny=${expected}, got ${JSON.stringify(result)}`)
}
JS
  [ "$status" -eq 0 ]
}

@test "guard core denies the OS destination of a symlink-ancestor .. bypass" {
  command -v node >/dev/null || skip "node is required for the OpenCode adapter unit test"
  run node --input-type=module - "$CORE" <<'JS'
import { mkdtempSync, mkdirSync, writeFileSync, symlinkSync, realpathSync, existsSync } from "node:fs"
import { tmpdir } from "node:os"
import path from "node:path"
import { pathToFileURL } from "node:url"

const core = await import(pathToFileURL(process.argv[2]).href)
const T = mkdtempSync(path.join(tmpdir(), "rig-guard-symlink-"))
const root = path.join(T, "repo")
const rig = path.join(T, "rig")
const outside = path.join(T, "outside")
mkdirSync(root, { recursive: true })
mkdirSync(path.join(rig, "processes"), { recursive: true })
mkdirSync(path.join(rig, "rules"), { recursive: true })
mkdirSync(path.join(rig, "sub", "sub"), { recursive: true })
mkdirSync(path.join(outside, "sub"), { recursive: true })
writeFileSync(path.join(root, ".rigpath"), rig + "\n")
writeFileSync(path.join(rig, "rules", "protected-paths.txt"),
  "[RIG_DIR]/processes/\n[RIG_DIR]/rules/\n[RIG_DIR]/contextual-tips.sh\n[REPO]/CLAUDE.md\n[REPO]/.rigpath\n")
writeFileSync(path.join(rig, "contextual-tips.sh"), "x\n")
writeFileSync(path.join(root, "CLAUDE.md"), "x\n")
// link -> rig/sub (a directory inside the Rig dir); outlink -> outside/sub.
symlinkSync(path.join(rig, "sub"), path.join(root, "link"))
symlinkSync(path.join(outside, "sub"), path.join(root, "outlink"))

// Prove the OS destination first: writing through link/../ must NOT touch the
// lexical parent, it must land next to the symlink target's real parent.
writeFileSync(root + "/link/../os-probe.md", "x\n")
if (existsSync(path.join(root, "os-probe.md"))) {
  throw new Error("OS wrote through a symlink-ancestor .. onto the lexical parent")
}

const rigDir = core.resolveRigDir(root)
const rules = core.loadRules({ root, rigDir })
const decide = (tool, input) =>
  core.decide({ event: { tool, input }, root, rigDir, rules, cwd: root, version: "2.4.2", supported: true })
const deny = (name, result) => {
  if (result.deny !== true) throw new Error(`${name}: expected deny=true, got ${JSON.stringify(result)}`)
}
const allow = (name, result) => {
  if (result.deny !== false) throw new Error(`${name}: expected deny=false, got ${JSON.stringify(result)}`)
}

// 1. symlink/../<protected file> denied, and the same path denied for every
//    mutation tool.
deny("write link/../contextual-tips.sh", decide("write", { path: "link/../contextual-tips.sh" }))
deny("edit link/../contextual-tips.sh", decide("edit", { filePath: "link/../contextual-tips.sh" }))
deny("multiedit link/../contextual-tips.sh", decide("multiedit", { edits: [{ filePath: "link/../contextual-tips.sh" }] }))
deny("patch link/../contextual-tips.sh", decide("apply_patch", { patch: "*** Begin Patch\n*** Update File: link/../contextual-tips.sh\n@@\n-a\n+b\n*** End Patch\n" }))

// 2. multi-.. through a symlink ancestor.
deny("multi-.. protected dir", decide("write", { path: "link/sub/../../processes/state.md" }))

// 3. symlink into the Rig dir, then .. back into a protected tree.
deny("symlink into rig then .. back", decide("write", { path: "link/../processes/state.md" }))

// 4. a genuinely outside destination stays allowed (no over-block).
allow("outside via symlink ..", decide("write", { path: "outlink/../ok.txt" }))
allow("plain non-protected", decide("write", { path: "src/ok.ts" }))

// 5. path.resolve equivalence: the guard target equals realpathSync of the
//    nearest existing ancestor plus the remaining components, for the bypass
//    case. The nearest existing ancestor is the symlink target's parent joined
//    with the (existing) "processes" directory; "state.md" is the remainder.
const linkTarget = realpathSync(root + "/link")                      // .../rig/sub
const nearest = realpathSync(path.join(path.dirname(linkTarget), "processes")) // .../rig/processes
const osCanonical = path.join(nearest, "state.md")
const guardCanonical = core.canonicalPath(root + "/link/../processes/state.md")
if (guardCanonical !== osCanonical) {
  throw new Error(`guard target ${guardCanonical} != nearest-ancestor+remainder ${osCanonical}`)
}
if (guardCanonical !== path.join(realpathSync(rig), "processes", "state.md")) {
  throw new Error(`guard target is not the OS destination: ${guardCanonical}`)
}
JS
  [ "$status" -eq 0 ]
}

#!/usr/bin/env bats
#
# tests/test_opencode_session_binding.bats — #752 Capability 2.
#
# The session adapter binds the native OpenCode session identity to a Rig
# session record so `bin/rig session resolve/list/index/archive --agent
# opencode` can consume it. It is not lifecycle support: prompt/context,
# compaction, durable end, wrap, and subagents stay gated. Native fork/child
# parentage is read from `ctx.session.get` and covered by
# tests/test_opencode_identity_end.bats; a plain resume still binds as a root.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  PLUGIN="$REPO_ROOT/templates/project/.opencode/plugins/rig-session.ts"
  CORE="$REPO_ROOT/templates/project/.opencode/rig-session/core.mjs"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/session-binding-contract.py"
}

@test "session adapter accepts the tested OpenCode releases and registers one prompt hook" {
  [ -f "$PLUGIN" ]
  [ -f "$CORE" ]
  run grep -F 'TESTED_VERSIONS = Object.freeze(["2.4.2", "2.4.5", "2.4.6", "2.5.0"])' "$CORE"
  [ "$status" -eq 0 ]
  run grep -F 'ctx?.session?.hook' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F '"prompt"' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'isTestedVersion(version)' "$PLUGIN"
  [ "$status" -eq 0 ]
}

@test "session adapter records native parentage and names the gated surfaces" {
  run grep -F 'does not implement' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'parentageFromSession' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'never infers one from a PID, title,' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'plain resume binds as a root' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'does not implement prompt/context lifecycle, compaction' "$PLUGIN"
  [ "$status" -eq 0 ]
}

@test "installer classifies the session adapter as Rig-owned and gates it on OpenCode" {
  run grep -F '.opencode/plugins/rig-session.ts' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F '.opencode/rig-session/*' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F 'is_opencode_native_adapter' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F 'has_agent "$PROJECT_AGENT" opencode' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F '"opencode-native"' "$REPO_ROOT/installer/validate-manifest-provenance.py"
  [ "$status" -eq 0 ]
}

@test "session live fixture is pinned and disclaims lifecycle and subagent support" {
  run grep -F 'EXPECTED = os.environ.get("EXPECTED_VERSION", "2.4.2")' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"session_claim": False' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"subagent_claim": False' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'ctx.session.hook' "$FIXTURE"
  [ "$status" -eq 0 ]
}

@test "session core rejects malformed, non-native, and unsupported observations" {
  command -v node >/dev/null || skip "node is required for the OpenCode session unit test"
  run node --input-type=module - "$CORE" <<'JS'
import { pathToFileURL } from "node:url"
const core = await import(pathToFileURL(process.argv[2]).href)

const native = "ses_abc123def456"
if (core.parseSessionID(native) !== native) throw new Error("native id rejected")
for (const bad of ["", "   ", "abc123", "ses_", "ses_abc def", 42, null, undefined, "ses_" + "x".repeat(300)]) {
  if (core.parseSessionID(bad) !== null) throw new Error(`accepted malformed id: ${String(bad)}`)
}

// Unknown versions must never bind, even with a well-formed native id.
const unsupported = core.decide({ sessionID: native, version: "2.5.1", supported: false })
if (unsupported.bind) throw new Error("bound an unsupported version")
if (unsupported.reason !== "unsupported_version:2.5.1") throw new Error(unsupported.reason)

const malformed = core.decide({ sessionID: "not-a-session", version: "2.4.2", supported: true })
if (malformed.bind || malformed.reason !== "malformed_session_id") throw new Error("bound a malformed id")

// A hook observation has no provable parentage, so it must bind as a root.
const root = core.decide({ sessionID: native, version: "2.4.2", supported: true })
if (!root.bind || root.kind !== "root") throw new Error(JSON.stringify(root))
const args = core.buildBindArgs({ sessionID: root.sessionID })
const expected = ["session", "bind", "--agent", "opencode", "--native-session-id", native, "--source", "hook"]
if (JSON.stringify(args) !== JSON.stringify(expected)) throw new Error(JSON.stringify(args))

// Explicit parentage is honoured only when the caller can prove it.
const fork = core.decide({ sessionID: native, version: "2.4.2", supported: true, parentNativeSessionId: "ses_parent123" })
if (fork.kind !== "fork") throw new Error(fork.kind)
const continuation = core.decide({ sessionID: native, version: "2.4.2", supported: true, source: "continuation", parentNativeSessionId: "ses_parent123" })
if (continuation.kind !== "continuation") throw new Error(continuation.kind)
JS
  [ "$status" -eq 0 ]
}

@test "OpenCode install records the session adapter and doctor reports it separately" {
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
  [ -f "$target/.opencode/plugins/rig-session.ts" ]
  [ -f "$target/.opencode/rig-session/core.mjs" ]
  python3 - "$target" <<'PY'
import json, sys
from pathlib import Path
target = Path(sys.argv[1])
entries = json.loads((target / ".rig/memory/.rig-manifest.json").read_text())["entries"]
for rel in (".opencode/plugins/rig-session.ts", ".opencode/rig-session/core.mjs"):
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
binding = checks["opencode_session_binding"]
assert binding["state"] == "pass", binding
assert "root sessions plus native fork/child parentage" in binding["detail"], binding
assert "exact resolution and wrap work when OPENCODE_SESSION_ID resolves" in binding["detail"], binding
assert "subagent control remains unavailable" in binding["detail"], binding
# The guard check must stay independent: it is not reworded into a parity claim.
guard = checks["opencode_guard_adapter"]
assert guard["state"] == "pass", guard
assert "session binding is reported separately" in guard["detail"], guard
PY
}

@test "doctor fails when session binding is recorded but its files are missing" {
  local target="$BATS_TEST_TMPDIR/oc-missing"
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$target" "$bin"
  git -C "$target" init -q
  printf '{"scripts":{}}\n' > "$target/package.json"
  cat > "$bin/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$bin/opencode"
  run env PATH="$bin:$PATH" bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Test --tracking repo --strategy merge --project-agent opencode --yes
  [ "$status" -eq 0 ]
  rm -f "$target/.opencode/plugins/rig-session.ts"
  run "$target/bin/rig" doctor --json
  [ -n "$output" ]
  python3 - "$output" <<'PY'
import json, sys
checks = {item["name"]: item for item in json.loads(sys.argv[1])["checks"]}
binding = checks["opencode_session_binding"]
assert binding["state"] == "fail", binding
assert "missing session-binding adapter" in binding["detail"], binding
PY
}

@test "Claude-only install writes neither session adapter file" {
  local target="$BATS_TEST_TMPDIR/claude-only"
  mkdir -p "$target"
  git -C "$target" init -q
  printf '{"scripts":{}}\n' > "$target/package.json"
  run bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Test --tracking repo --strategy merge --project-agent claude --yes
  [ "$status" -eq 0 ]
  [ ! -e "$target/.opencode/plugins/rig-session.ts" ]
  [ ! -e "$target/.opencode/rig-session/core.mjs" ]
}

@test "OpenCode bind validates a ses_ identity and the session commands consume it" {
  local target="$BATS_TEST_TMPDIR/oc-bind"
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$target" "$bin"
  git -C "$target" init -q
  printf '{"scripts":{}}\n' > "$target/package.json"
  cat > "$bin/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$bin/opencode"
  run env PATH="$bin:$PATH" bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Test --tracking repo --strategy merge --project-agent opencode --yes
  [ "$status" -eq 0 ]

  local rigdir
  # Repo tracking keeps .rig/ inside the project; stealth/external use .rigpath.
  if [ -f "$target/.rigpath" ]; then
    rigdir="$(cat "$target/.rigpath")"
  else
    rigdir="$target/.rig"
  fi

  # A fabricated identity is refused by the authority, not just by the plugin.
  run env RIG_ROOT="$target" RIG_DIR="$rigdir" "$target/bin/rig" session bind \
    --agent opencode --native-session-id not-a-native-id --source hook
  [ "$status" -eq 3 ]
  case "$output" in *invalid_native_id*) ;; *) return 1 ;; esac

  # A native slug binds, resolves, and survives session doctor.
  run env RIG_ROOT="$target" RIG_DIR="$rigdir" "$target/bin/rig" session bind \
    --agent opencode --native-session-id ses_abc123def456 --source hook
  [ "$status" -eq 0 ]
  case "$output" in *'"ok":true'*|*'"ok": true'*) ;; *) return 1 ;; esac

  run env RIG_ROOT="$target" RIG_DIR="$rigdir" "$target/bin/rig" session resolve \
    --agent opencode --native-session-id ses_abc123def456 --json
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data.get("ok") is True, data
assert data.get("agent") == "opencode", data
PY

  run env RIG_ROOT="$target" RIG_DIR="$rigdir" "$target/bin/rig" session doctor --json
  python3 - "$output" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
checks = {c["name"]: c for c in data.get("checks", [])}
assert checks["v1_required_fields"]["ok"] is True, checks.get("v1_required_fields")
PY
}

@test "a failed bind is retried once and only success joins the bound set" {
  command -v node >/dev/null || skip "node is required for the OpenCode session-binding unit test"
  run node --input-type=module - "$CORE" <<'JS'
const { bindWithRetry } = await import("file://" + process.argv[2])
let attempts = 0
const recovered = await bindWithRetry(async () => {
  attempts += 1
  if (attempts === 1) throw new Error("transient")
}, 1)
if (!recovered.ok || recovered.attempts !== 2 || attempts !== 2) {
  throw new Error(JSON.stringify({ recovered, attempts }))
}
attempts = 0
const lost = await bindWithRetry(async () => {
  attempts += 1
  throw new Error("still failing")
}, 1)
if (lost.ok || lost.attempts !== 2 || attempts !== 2) {
  throw new Error(JSON.stringify({ lost, attempts }))
}
JS
  [ "$status" -eq 0 ]
  # The adapter only remembers a session after a successful bind and reports a
  # final failure to stderr, not only to an optional log file.
  run grep -F 'if (result.ok) {' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'bound.add(decision.sessionID)' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'console.error(`[rig-session] bind failed' "$PLUGIN"
  [ "$status" -eq 0 ]
}

@test "doctor fails when the adapter files exist but the fixture bind cannot resolve" {
  local target="$BATS_TEST_TMPDIR/oc-probe"
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$target" "$bin"
  git -C "$target" init -q
  printf '{"scripts":{}}\n' > "$target/package.json"
  cat > "$bin/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$bin/opencode"
  run env PATH="$bin:$PATH" bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Test --tracking repo --strategy merge --project-agent opencode --yes
  [ "$status" -eq 0 ]
  [ -f "$target/.opencode/plugins/rig-session.ts" ]
  [ -f "$target/.opencode/rig-session/core.mjs" ]

  # Baseline: the behavioural probe runs and passes on a healthy install.
  run "$target/bin/rig" doctor --json
  [ -n "$output" ]
  printf '%s' "$output" | python3 -c 'import json,sys; c={i["name"]:i for i in json.load(sys.stdin)["checks"]}; assert c["opencode_session_binding"]["state"] == "pass", c["opencode_session_binding"]; assert "bind and resolve probe passed" in c["opencode_session_binding"]["detail"]'

  # Keep every adapter file and manifest entry, but make the resolver inert.
  cat > "$target/bin/rig-session-resolve.py" <<'PY'
#!/usr/bin/env python3
import sys
sys.exit(1)
PY
  chmod +x "$target/bin/rig-session-resolve.py"
  run "$target/bin/rig" doctor --json
  [ -n "$output" ]
  printf '%s' "$output" | python3 -c 'import json,sys; c={i["name"]:i for i in json.load(sys.stdin)["checks"]}; b=c["opencode_session_binding"]; assert b["state"] == "fail", b; assert "bind/resolve probe failed" in b["detail"], b'
}

@test "#1074: the session adapter injects one voice line and skips a parentID child" {
  command -v node >/dev/null || skip "node is required for the OpenCode voice unit test"
  run node --input-type=module - "$CORE" <<'JS'
const core = await import("file://" + process.argv[2])
const fail = (message) => { throw new Error(message) }
const show = (name, intensity, isDefault = false) =>
  JSON.stringify({ ok: true, default: isDefault, name, intensity })
const list = (name, backstory) => JSON.stringify({ ok: true, vibes: [{ name, backstory }] })
const event = (id) => ({ sessionID: "ses_" + id, system: [{ type: "text", text: "system" }] })

// Default and neutral produce no line; unknown or malformed payloads are refused.
if (core.buildVibeLine(show("avery", "normal", true), list("avery", "Staff engineer.")) !== null)
  fail("default state produced a line")
if (core.buildVibeLine(show("neutral", "normal"), list("neutral", "Plain.")) !== null)
  fail("neutral produced a line")
for (const bad of [
  ["", ""],
  ["{}", "{}"],
  [JSON.stringify({ ok: true, default: false, name: "joe" }), list("joe", "Plumber.")],
  [show("joe", "high"), list("joe", "Plumber.")],
  [show("joe", "normal"), list("joe", "")],
  [show("joe", "normal"), JSON.stringify({ ok: true, vibes: [] })],
  // Explicitly written Avery/normal is still the shipped voice.
  [show("avery", "normal"), list("avery", "Staff engineer.")],
]) {
  if (core.buildVibeLine(bad[0], bad[1]) !== null) fail("accepted malformed vibe state")
}

const line = core.buildVibeLine(show("joe", "normal"), list("joe", "Practical plumber."))
const expected = "Rig voice: joe (normal). Practical plumber. At most one aside. " +
  "Narration only; errors, gates, and technical output never change."
if (line !== expected) fail("unexpected line: " + line)
if (!core.buildVibeLine(show("joe", "low"), list("joe", "Practical plumber."))
  .includes("Keep it to an opening clause.")) fail("low intensity clause missing")

const runVibe = async () => ({ show: show("joe", "normal"), list: list("joe", "Practical plumber.") })

// One valid context per session per process, and the line is the only push.
const rootInjector = core.createVibeInjector({ runVibe, getSession: async () => ({}) })
const first = event("rootone")
if (!(await rootInjector(first))) fail("root session did not receive the line")
if (first.system.length !== 2 || !first.system[1].text.startsWith("Rig voice: joe (normal)."))
  fail("unexpected system parts")
const replay = event("rootone")
if (await rootInjector(replay)) fail("second context re-injected in one process")
if (replay.system.length !== 1) fail("replay mutated the system parts")

// A parentID child inherits the parent's line: no second injection.
const childInjector = core.createVibeInjector({
  runVibe,
  getSession: async () => ({ parentID: "ses_parent123" }),
})
const child = event("childone")
if (await childInjector(child)) fail("a parentID child received its own line")
if (child.system.length !== 1) fail("child context was mutated")

// Fail closed: no identity lookup, a failed lookup, and a missing line.
let threw = false
try {
  core.createVibeInjector({ runVibe })
} catch {
  threw = true
}
if (!threw) fail("injector accepted a missing identity lookup")
const rejecting = core.createVibeInjector({
  runVibe,
  getSession: async () => { throw new Error("lookup failed") },
})
if (await rejecting(event("reject"))) fail("delivered after a failed identity lookup")
const absent = core.createVibeInjector({ runVibe: async () => null, getSession: async () => ({}) })
if (await absent(event("abs")) ) fail("delivered without a CLI result")
const noLine = core.createVibeInjector({
  runVibe: async () => ({ show: show("avery", "normal", true), list: list("avery", "Staff.") }),
  getSession: async () => ({}),
})
if (await noLine(event("none"))) fail("delivered a line for the default vibe")
JS
  [ "$status" -eq 0 ]

  # The adapter registers the voice on the context hook and reads the canonical
  # CLI, rather than holding a copy of the cast.
  run grep -F 'createVibeInjector' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'register.call(ctx.session, "context"' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F '["--json"]' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F '["list", "--json"]' "$PLUGIN"
  [ "$status" -eq 0 ]
  if grep -Fq 'Staff engineer who has survived' "$PLUGIN"; then return 1; fi
}

@test "#1074: a revision bump re-injects exactly once and an unchanged revision stays silent" {
  command -v node >/dev/null || skip "node is required for the OpenCode voice switch unit test"
  run node --input-type=module - "$CORE" <<'JS'
const core = await import("file://" + process.argv[2])
const fail = (message) => { throw new Error(message) }
const show = (name, intensity, isDefault = false) =>
  JSON.stringify({ ok: true, default: isDefault, name, intensity })
const current = (name, intensity, epoch, isDefault = false) =>
  JSON.stringify({ ok: true, default: isDefault, name, intensity, epoch })
const list = (name, backstory) => JSON.stringify({ ok: true, vibes: [{ name, backstory }] })
const event = (id) => ({ sessionID: "ses_" + id, system: [{ type: "text", text: "system" }] })

// A switch must be able to clear: neutral and the shipped default both speak.
const neutralLine = core.buildVibeSwitchLine(current("neutral", "normal", 2), list("neutral", "Plain."))
if (!neutralLine.includes("neutral (plain)")) fail("neutral switch line missing")
const cleared = core.buildVibeSwitchLine(current("avery", "normal", 3, true), list("avery", "Staff."))
if (!cleared.includes("Shipped default voice restored")) fail("default clear line missing")
if (core.buildVibeSwitchLine(current("joe", "high", 1), list("joe", "Plumber.")) !== null)
  fail("accepted a bad intensity")
if (core.buildVibeSwitchLine(current("joe", "normal", -1), list("joe", "Plumber.")) !== null)
  fail("accepted a negative epoch")

let revision = { name: "joe", intensity: "normal", epoch: 1 }
const runVibe = async () => ({
  show: show(revision.name, revision.intensity),
  list: list(revision.name, "Practical plumber."),
  current: current(revision.name, revision.intensity, revision.epoch),
})
const inject = core.createVibeInjector({ runVibe, getSession: async () => ({}) })
const first = event("switchone")
if (!(await inject(first))) fail("first context did not receive the line")
if (first.system.length !== 2) fail("unexpected first payload")
if (await inject(event("switchone"))) fail("unchanged revision re-injected")

revision = { name: "mika", intensity: "normal", epoch: 2 }
const switched = event("switchone")
if (!(await inject(switched))) fail("changed revision did not re-inject")
if (switched.system.length !== 2 || !switched.system[1].text.startsWith("Rig voice: mika (normal)."))
  fail("unexpected switch line")
const repeat = event("switchone")
if (await inject(repeat)) fail("the switch repeated")
if (repeat.system.length !== 1) fail("the repeat mutated the payload")

// A second session at the same revision still receives its own line.
if (!(await inject(event("switchtwo")))) fail("second session missed its line")

// A parentID child never receives a line, even after a bump.
revision = { name: "wren", intensity: "normal", epoch: 3 }
const childInjector = core.createVibeInjector({
  runVibe,
  getSession: async () => ({ parentID: "ses_parent123" }),
})
const child = event("switchchild")
if (await childInjector(child)) fail("a parentID child received a switch line")
if (child.system.length !== 1) fail("child context was mutated")

// Without `current` (an older CLI) the shipped once-per-process behaviour holds.
const legacy = core.createVibeInjector({
  runVibe: async () => ({ show: show("joe", "normal"), list: list("joe", "Plumber.") }),
  getSession: async () => ({}),
})
const legacyFirst = event("legacyone")
if (!(await legacy(legacyFirst))) fail("legacy path stopped injecting")
if (await legacy(event("legacyone"))) fail("legacy path re-injected")
JS
  [ "$status" -eq 0 ]
}

@test "#1074: the bash and OpenCode voice lines are byte-identical" {
  command -v node >/dev/null || skip "node is required for the cross-provider voice parity test"
  local project="$BATS_TEST_TMPDIR/vibeparity" bash_line js_line
  mkdir -p "$project/.claude/hooks" "$project/bin" "$project/.rig/memory/sessions"
  cp "$REPO_ROOT/templates/project/.claude/hooks/session-start.sh" "$project/.claude/hooks/session-start.sh"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$project/bin/rig-path.py"
  cp "$REPO_ROOT/templates/global/bin/rig-vibe" "$project/bin/rig-vibe"
  chmod +x "$project/bin/rig-vibe"
  printf '# Context Snapshot\n**Last updated:** 2026-12-11 — parity\n' \
    > "$project/.rig/memory/CONTEXT_SNAPSHOT.md"
  printf '{"schema_version":1,"name":"joe","intensity":"low","set_at":"2026-12-11T00:00:00Z","source":"rig-vibe"}\n' \
    > "$BATS_TEST_TMPDIR/vibe.json"
  git -C "$project" init -q
  git -C "$project" -c user.name=Test -c user.email=test@example.com \
    commit --allow-empty -m initial -q

  # The hook's line, extracted from the SessionStart context.
  bash_line=$(cd "$project" && RIG_VIBE_FILE="$BATS_TEST_TMPDIR/vibe.json" RIG_SESSION_PID="$$" \
    bash .claude/hooks/session-start.sh <<<'{"source":"startup"}' | python3 -c '
import json, sys
ctx = json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]
for line in ctx.splitlines():
    if line.startswith("Rig voice: "):
        print(line)
        break
')
  # The same CLI output through the OpenCode core's builder.
  js_line=$(RIG_VIBE_FILE="$BATS_TEST_TMPDIR/vibe.json" node --input-type=module - \
    "$CORE" "$project/bin/rig-vibe" <<'JS'
import { execFileSync } from "node:child_process"
const core = await import("file://" + process.argv[2])
const cli = process.argv[3]
const show = execFileSync(cli, ["--json"], { encoding: "utf8" })
const list = execFileSync(cli, ["list", "--json"], { encoding: "utf8" })
process.stdout.write(core.buildVibeLine(show, list))
JS
)

  [ -n "$bash_line" ]
  [ "$bash_line" = "$js_line" ]
}

@test "session-binding live fixture proves hook exposure and absent parentage" {  [ "${RIG_OPENCODE_SESSION_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_SESSION_LIVE=1 for the exact installed V2.4.2 session probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run python3 "$REPO_ROOT/tests/fixtures/opencode/session-binding-contract.py" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2"
plugin = evidence["plugin_identity"]
assert plugin["prompt_hook_session_id_is_native"] is True
assert plugin["context_hook_fired"] is True
assert plugin["title_hook_fired"] is True
assert plugin["session_get_parentID"] is None
assert plugin["session_get_fork"] is None
assert evidence["session_claim"] is False
assert evidence["subagent_claim"] is False
PY
}

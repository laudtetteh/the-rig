#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  PLUGIN="$REPO_ROOT/templates/project/.opencode/plugins/rig-lifecycle.ts"
  CORE="$REPO_ROOT/templates/project/.opencode/rig-lifecycle/core.mjs"
  RECORDS="$REPO_ROOT/tests/fixtures/opencode/prompt-compaction-records.json"
}

@test "lifecycle consumer accepts the tested OpenCode releases and registers the proven hooks" {
  [ -f "$PLUGIN" ]
  [ -f "$CORE" ]
  run grep -F 'TESTED_VERSIONS = Object.freeze(["2.4.2", "2.4.5", "2.4.6", "2.5.0"])' "$CORE"
  [ "$status" -eq 0 ]
  run grep -F 'session.hook("prompt"' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'session.hook("context"' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'session.hook("compaction"' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'event.subscribe' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'session.compaction.' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'RIG_OPENCODE_LIFECYCLE_LOG' "$PLUGIN"
  [ "$status" -eq 0 ]
}

@test "lifecycle consumer does not claim session, wrap, or parity support" {
  run grep -F 'does not persist a Rig session record' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'does not persist a Rig session record' "$CORE"
  [ "$status" -eq 0 ]
  run grep -F 'supported = isTestedVersion(version)' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'if (!supported) return' "$PLUGIN"
  [ "$status" -eq 0 ]
}

@test "installer classifies the lifecycle consumer as Rig-owned and gates it on OpenCode" {
  run grep -F '.opencode/plugins/rig-lifecycle.ts' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F '.opencode/rig-lifecycle/*' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F 'has_agent "$PROJECT_AGENT" opencode' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
}

@test "lifecycle consumer live fixture is pinned and makes no lifecycle or parity over-claim" {
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/prompt-compaction-contract.py"
  run grep -F 'expected {EXPECTED}' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'unsupported OpenCode binary hash' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'observation-only' "$FIXTURE"
  [ "$status" -eq 0 ]
}

@test "tip delivery is gated to the proven 2.4.2 runtime" {
  command -v node >/dev/null || skip "node is required for the OpenCode lifecycle unit test"
  run node --input-type=module - "$CORE" <<'JS'
const { tipDeliveryAllowed } =
  await import("file://" + process.argv[2])
if (!tipDeliveryAllowed("2.4.2")) throw new Error("2.4.2 must allow tips")
for (const version of ["2.4.5", "2.4.6", "2.5.0"]) {
  if (tipDeliveryAllowed(version)) throw new Error(version + " must not deliver tips")
}
JS
  [ "$status" -eq 0 ]
  run grep -F 'tipDeliveryAllowed(version)' "$PLUGIN"
  [ "$status" -eq 0 ]
}

@test "lifecycle observation log has a documented bounded default and env override" {
  command -v node >/dev/null || skip "node is required for the OpenCode lifecycle unit test"
  run node --input-type=module - "$CORE" <<'JS'
const { LIFECYCLE_LOG_MAX_BYTES, resolveLifecycleLogPath, shouldRotateLog } =
  await import("file://" + process.argv[2])
const resolved = resolveLifecycleLogPath("/p/.rig", undefined)
if (resolved !== "/p/.rig/memory/opencode-lifecycle.jsonl") throw new Error(resolved)
const overridden = resolveLifecycleLogPath("/p/.rig", "/tmp/custom.jsonl")
if (overridden !== "/tmp/custom.jsonl") throw new Error(overridden)
if (!shouldRotateLog(LIFECYCLE_LOG_MAX_BYTES)) throw new Error("rotation threshold not reached")
if (shouldRotateLog(LIFECYCLE_LOG_MAX_BYTES - 1)) throw new Error("rotated below the bound")
if (LIFECYCLE_LOG_MAX_BYTES !== 1024 * 1024) throw new Error(String(LIFECYCLE_LOG_MAX_BYTES))
JS
  [ "$status" -eq 0 ]
  run grep -F 'renameSync(file, file + ".1")' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'resolveLifecycleLogPath(' "$PLUGIN"
  [ "$status" -eq 0 ]
}

@test "lifecycle consumer delivers at most one validated catalog tip through context.system" {
  command -v node >/dev/null || skip "node is required for the OpenCode lifecycle unit test"
  run node --input-type=module - "$CORE" <<'JS'
const core = await import("file://" + process.argv[2])
const fail = (message) => { throw new Error(message) }
const tip = "Rig tip (workflow): test"
const event = (id) => ({
  sessionID: "ses_" + id,
  system: [{ type: "text", text: "system" }],
  model: { id: "coder", providerID: "local" },
  messages: [],
})

// The proven V2.4.2 context shape is accepted; anything else is refused so an
// unverified payload can never become an injection claim.
const valid = core.selectTipContext({ sessionID: "ses_abc", system: [{ type: "text", text: "x" }] })
if (!valid.ok || valid.sessionID !== "ses_abc") fail("valid context rejected")
for (const bad of [
  null,
  {},
  { sessionID: "not-a-session", system: [] },
  { sessionID: "ses_abc" },
  { sessionID: "ses_abc", system: ["raw string"] },
  { sessionID: "ses_abc", system: [{ type: "image", text: "x" }] },
]) {
  if (core.selectTipContext(bad).ok) fail("accepted unproven context: " + JSON.stringify(bad))
}

// Only genuine catalog copy is deliverable.
if (core.tipFromOutput("  Rig tip (workflow): hi \n") !== "Rig tip (workflow): hi")
  fail("catalog copy not normalized")
for (const bad of ["", "error: boom", "Rig tip (" + "x".repeat(core.TIP_MAX_CHARS)]) {
  if (core.tipFromOutput(bad) !== null) fail("non-catalog output accepted: " + bad.slice(0, 24))
}
if (core.TIP_TIMEOUT_MS !== 2000 || core.TIP_MAX_CHARS !== 2000) fail("tip bounds changed")

// One process, two VALID payloads for the same session: exactly one push.
let collects = 0
const sameSession = core.createTipInjector({
  getSession: async () => ({ sessionID: "ses_one" }),
  collect: async () => { collects += 1; return tip },
})
const first = event("one")
const second = event("one")
if (!(await sameSession(first))) fail("first valid context did not deliver")
if (await sameSession(second)) fail("second valid context re-delivered in one process")
if (collects !== 1) fail("collector ran more than once: " + collects)
if (first.system.length !== 2 || second.system.length !== 1) fail("unexpected system pushes")

// Per session, not per process: another session gets its own one attempt.
if (!(await sameSession(event("two")))) fail("second session did not deliver")

// Derived sessions are skipped without running the collector.
let derivedCollects = 0
const derived = core.createTipInjector({
  getSession: async () => ({ parentID: "ses_parent" }),
  collect: async () => { derivedCollects += 1; return tip },
})
if (await derived(event("child"))) fail("child session delivered a tip")
if (derivedCollects !== 0) fail("collector ran for a derived session")

// Fail closed on an unknown identity: rejection, timeout, and absence.
const rejecting = core.createTipInjector({
  getSession: async () => { throw new Error("lookup failed") },
  collect: async () => tip,
})
if (await rejecting(event("throw"))) fail("delivered after a failed identity lookup")
const syncThrow = core.createTipInjector({
  getSession: () => { throw new Error("synchronous lookup failure") },
  collect: async () => tip,
})
if (await syncThrow(event("sync"))) fail("delivered after a synchronous identity throw")
const hanging = core.createTipInjector({
  getSession: () => new Promise(() => {}),
  collect: async () => tip,
  lookupMs: 10,
})
if (await hanging(event("hang"))) fail("delivered after an unresponsive identity lookup")
const absent = core.createTipInjector({ collect: async () => tip })
if (await absent(event("absent"))) fail("delivered without an identity lookup")

// The in-memory guard is per process. A fresh process (fresh injector) may
// attempt again; the catalog sentinel is the cross-process guard, and the
// shell-level sentinel case lives in test_contextual_tips.bats.
const processA = core.createTipInjector({ getSession: async () => null, collect: async () => tip })
const processB = core.createTipInjector({ getSession: async () => null, collect: async () => tip })
if (!(await processA(event("cross")))) fail("first process did not attempt")
if (!(await processB(event("cross")))) fail("second process did not attempt")

// Non-catalog output is refused at the injector boundary too.
const bad = core.createTipInjector({ getSession: async () => null, collect: async () => "error: boom" })
if (await bad(event("bad"))) fail("non-catalog output delivered")

if (!(core.TIP_ATTEMPT_LIMIT > 0)) fail("in-process attempt guard is unbounded")
if (core.TIP_SESSION_LOOKUP_MS !== 1000) fail("identity lookup bound changed")
if (core.resolveTipCatalogPath("/p/.rig") !== "/p/.rig/" + core.TIP_CATALOG_NAME)
  fail("catalog path wrong")
const part = core.tipInjectionPart("text")
if (part.type !== "text" || part.text !== "text") fail("injection part shape wrong")
JS
  [ "$status" -eq 0 ]

  # The adapter must use the shared catalog, not a copy of the rules, and must
  # hand identity lookup and one-tip state to the tested core.
  run grep -F 'select_contextual_tip' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F '"--mark"' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'createTipInjector' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'TIP_TIMEOUT_MS' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'RIG_TIP_SOURCE: TIP_SOURCE' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'RIG_AGENT: "opencode"' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'detached: process.platform !== "win32"' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'process.kill(-child.pid, "SIGKILL")' "$PLUGIN"
  [ "$status" -eq 0 ]
}

@test "#1076: the injected OpenCode tip carries the relay instruction and marker" {
  command -v node >/dev/null || skip "node is required for the OpenCode tip-relay unit test"
  run node --input-type=module - "$CORE" <<'JS'
const core = await import("file://" + process.argv[2])
const fail = (message) => { throw new Error(message) }
const tip = "Rig tip (workflow): test"
const event = (id) => ({ sessionID: "ses_" + id, system: [{ type: "text", text: "system" }] })

const injector = core.createTipInjector({
  getSession: async () => ({}),
  collect: async () => tip,
})
const target = event("relay")
if (!(await injector(target))) fail("relay injection did not run")
if (target.system.length !== 2) fail("expected exactly one injected part")
const part = target.system[1]
if (!part || part.type !== "text" || typeof part.text !== "string")
  fail("injected part is not a text part: " + JSON.stringify(part))

// The person sees nothing on this channel unless the model is told to relay.
// Claude Code and Codex pair the same body with a relay sentence; OpenCode must
// not inject bare copy. The marker is prepended once to the unchanged body, so
// the rendered line is `💡 Rig tip (<category>): …` — never a second label.
const rendered = "💡 " + tip
if (!part.text.endsWith(rendered)) fail("rendered line is not marker + unchanged body")
const instruction = part.text.slice(0, part.text.length - rendered.length)
if (instruction.trim() !== "Rig tip relay: say exactly this to the user before other work:")
  fail("relay instruction is not the shared Claude/Codex sentence: " + JSON.stringify(instruction))
if ((part.text.match(/💡/g) || []).length !== 1) fail("marker is not unique")
if ((part.text.match(/Rig tip \(/g) || []).length !== 1) fail("label is not unique")
if (instruction.includes("💡")) fail("instruction carries a second marker")
if (instruction.includes("Rig tip (")) fail("instruction carries a second label")
JS
  [ "$status" -eq 0 ]
}

@test "#1116: OpenCode relay sentence matches the Claude and Codex relay sentence" {
  command -v node >/dev/null || skip "node is required for the OpenCode relay consistency test"
  run node --input-type=module - "$CORE" "$REPO_ROOT" <<'JS'
import { readFileSync } from "node:fs";
const core = await import("file://" + process.argv[2]);
const root = process.argv[3];
const sentence = "Rig tip relay: say exactly this to the user before other work:";
for (const hook of ["session-start.sh", "prompt-submit.sh"]) {
  const text = readFileSync(
    root + "/templates/project/.claude/hooks/" + hook, "utf8");
  if (!text.includes(sentence))
    throw new Error("Claude/Codex relay sentence missing from " + hook);
}
if (core.TIP_RELAY_INSTRUCTION !== sentence)
  throw new Error("OpenCode relay sentence drifted: " + core.TIP_RELAY_INSTRUCTION);
const tip = "Rig tip (workflow): test";
const expected = sentence + " 💡 " + tip;
if (core.tipRelayText(tip) !== expected)
  throw new Error("OpenCode relay payload drifted: " + core.tipRelayText(tip));
JS
  [ "$status" -eq 0 ]
}

@test "#1076: the OpenCode collector marks a tip only after the system push" {
  command -v node >/dev/null || skip "node is required for the OpenCode tip-marking unit test"
  run node --input-type=module - "$CORE" <<'JS'
const core = await import("file://" + process.argv[2])
const fail = (message) => { throw new Error(message) }
const tip = "Rig tip (workflow): test"
const event = (id) => ({ sessionID: "ses_" + id, system: [{ type: "text", text: "system" }] })

// The candidate carries the id and validated copy; malformed selections do not.
const candidate = core.tipCandidate("debug-errors\t" + tip)
if (!candidate || candidate.id !== "debug-errors" || candidate.text !== tip)
  fail("valid selection rejected: " + JSON.stringify(candidate))
for (const bad of ["", tip, "BAD ID\t" + tip, "debug-errors\tnot catalog copy",
                   "debug-errors", "debug-errors\tRig tip (" + "x".repeat(core.TIP_MAX_CHARS)]) {
  if (core.tipCandidate(bad) !== null) fail("accepted malformed selection: " + bad.slice(0, 32))
}

// Only a parentID child is skipped; a user fork is not.
if (!core.isDerivedSession({ parentID: "ses_parent" })) fail("parentID child not skipped")
if (core.isDerivedSession({ fork: { sessionID: "ses_parent" } })) fail("user fork was skipped")

// Mark runs after the push, with the selected id.
const order = []
const injector = core.createTipInjector({
  getSession: async () => ({}),
  collect: async () => ({ id: "debug-errors", text: tip }),
  mark: async (id) => { order.push("mark:" + id); return true },
})
const first = event("markone")
if (!(await injector(first))) fail("candidate was not delivered")
if (first.system.length !== 2) fail("push did not happen before marking")
if (order.join(",") !== "mark:debug-errors") fail("mark order/id wrong: " + order)

// A mark failure is logged, not rethrown, and does not retract a delivered tip.
const logs = []
const failing = core.createTipInjector({
  getSession: async () => ({}),
  collect: async () => ({ id: "debug-errors", text: tip }),
  mark: async () => { throw new Error("mark failed") },
  log: (record) => logs.push(record),
})
const second = event("marktwo")
if (!(await failing(second))) fail("delivery failed because marking failed")
if (!logs.some((record) => record.kind === "tip.mark_failed"))
  fail("mark failure was not logged: " + JSON.stringify(logs))

// A string collector still works but has no id to mark.
let marks = 0
const legacy = core.createTipInjector({
  getSession: async () => ({}),
  collect: async () => tip,
  mark: async () => { marks += 1; return true },
})
if (!(await legacy(event("legacy")))) fail("string collector stopped delivering")
if (marks !== 0) fail("string collector was marked without an id")
JS
  [ "$status" -eq 0 ]
}

@test "lifecycle consumer normalizes recorded prompt and context payloads and fails closed" {
  command -v node >/dev/null || skip "node is required for the OpenCode lifecycle unit test"
  run node --input-type=module - "$CORE" "$RECORDS" <<'JS'
import { readFileSync } from "node:fs"
import { pathToFileURL } from "node:url"

const core = await import(pathToFileURL(process.argv[2]).href)
const records = JSON.parse(readFileSync(process.argv[3], "utf8"))
const fail = (msg) => { throw new Error(msg) }

// Prompt admission: valid + keyed by messageID.
const admission = core.normalizePromptAdmission(records.prompt_admission)
if (!admission.ok) fail("prompt admission rejected: " + admission.reason)
if (admission.key !== "msg_rigalpha") fail("prompt key not messageID: " + admission.key)
if (admission.record.kind !== "prompt" || admission.record.delivery !== "steer"
    || admission.record.text !== "alpha" || admission.record.sessionID !== records.prompt_admission.sessionID)
  fail("prompt record fields wrong: " + JSON.stringify(admission.record))

// Prompt admission: fail closed on malformed payloads.
for (const bad of [
  null,
  {},
  { messageID: "msg_x", prompt: { text: "t" } },                         // no sessionID
  { sessionID: "ses_x", prompt: { text: "t" } },                          // no messageID
  { sessionID: "bad", messageID: "msg_x", prompt: { text: "t" } },        // bad sessionID
  { sessionID: "ses_x", messageID: "bad", prompt: { text: "t" } },        // bad messageID
  { sessionID: "ses_x", messageID: "msg_x" },                             // no prompt
  { sessionID: "ses_x", messageID: "msg_x", prompt: {} },                 // no text
]) {
  if (core.normalizePromptAdmission(bad).ok) fail("prompt admission accepted malformed: " + JSON.stringify(bad))
}

// Context: valid + no stable key.
const context = core.normalizeContext(records.context)
if (!context.ok) fail("context rejected: " + context.reason)
if (context.key !== null) fail("context should have no key: " + context.key)
if (context.record.model.id !== "coder" || context.record.model.providerID !== "local")
  fail("context model wrong: " + JSON.stringify(context.record.model))
if (context.record.messageCount !== 2 || context.record.agent !== "build")
  fail("context summary wrong: " + JSON.stringify(context.record))
if (!context.record.tools.includes("read") || !context.record.tools.includes("execute"))
  fail("context tools wrong: " + JSON.stringify(context.record.tools))

// Context: fail closed on malformed payloads.
for (const bad of [
  null,
  {},
  { model: { id: "coder", providerID: "local" }, messages: [] },         // no sessionID
  { sessionID: "ses_x", messages: [] },                                   // no model
  { sessionID: "ses_x", model: { id: "coder", providerID: "local" } },    // no messages
  { sessionID: "ses_x", model: { id: "coder", providerID: "local" }, messages: [{}] },
  { sessionID: "ses_x", model: { id: "coder", providerID: "local" }, messages: [{ id: "msg_x" }] },
]) {
  if (core.normalizeContext(bad).ok) fail("context accepted malformed: " + JSON.stringify(bad))
}
JS
  [ "$status" -eq 0 ]
}

@test "lifecycle consumer normalizes recorded compaction events and records and fails closed" {
  command -v node >/dev/null || skip "node is required for the OpenCode lifecycle unit test"
  run node --input-type=module - "$CORE" "$RECORDS" <<'JS'
import { readFileSync } from "node:fs"
import { pathToFileURL } from "node:url"

const core = await import(pathToFileURL(process.argv[2]).href)
const records = JSON.parse(readFileSync(process.argv[3], "utf8"))
const fail = (msg) => { throw new Error(msg) }
const events = records.compaction_events

const started = core.normalizeCompactionEvent(events.started_auto)
if (!started.ok) fail("started rejected: " + started.reason)
if (started.record.kind !== "compaction.started" || started.record.reason !== "auto")
  fail("started wrong: " + JSON.stringify(started.record))
if (started.key !== "ses_dd006c6afffeXB45PYB4wD4Jex:5") fail("started key wrong: " + started.key)

const manual = core.normalizeCompactionEvent(events.started_manual)
if (!manual.ok || manual.record.reason !== "manual" || manual.record.inputID !== "msg_turn_fresh_pending")
  fail("manual started wrong: " + JSON.stringify(manual.record))

const delta = core.normalizeCompactionEvent(events.delta)
if (!delta.ok || delta.record.kind !== "compaction.delta" || delta.record.text !== "RIG_PROBE_SUMMARY")
  fail("delta wrong: " + JSON.stringify(delta.record))
if (delta.key !== null) fail("delta should have no key: " + delta.key)

const failed = core.normalizeCompactionEvent(events.failed_auto)
if (!failed.ok || failed.record.kind !== "compaction.failed"
    || failed.record.errorType !== "compaction.failed"
    || failed.record.reason !== "auto")
  fail("failed wrong: " + JSON.stringify(failed.record))

const ended = core.normalizeCompactionEvent(events.ended_inferred)
if (!ended.ok || ended.record.kind !== "compaction.ended" || ended.record.text !== "fixture summary")
  fail("ended wrong: " + JSON.stringify(ended.record))

// An ended event without its body is malformed, not a silent success.
const endedNoText = JSON.parse(JSON.stringify(events.ended_inferred))
delete endedNoText.data.text
if (core.normalizeCompactionEvent(endedNoText).ok)
  fail("ended without text was accepted")

// Compaction event: fail closed on unknown type and malformed data.
for (const bad of [
  null,
  {},
  { type: "session.unknown", data: { sessionID: "ses_x" } },
  { type: "session.compaction.started" },
  { type: "session.compaction.started", data: {} },
]) {
  if (core.normalizeCompactionEvent(bad).ok) fail("compaction event accepted malformed: " + JSON.stringify(bad))
}

// Durable compaction records are read from the runtime by the fixture, not by
// the adapter, so there is no record normalizer to unit-test here.
JS
  [ "$status" -eq 0 ]
}

@test "lifecycle consumer deduplicates on a stable native key and never suppresses keyless payloads" {
  command -v node >/dev/null || skip "node is required for the OpenCode lifecycle unit test"
  run node --input-type=module - "$CORE" <<'JS'
import { pathToFileURL } from "node:url"
const core = await import(pathToFileURL(process.argv[2]).href)
const dedupe = core.createDeduplicator()
if (!dedupe.isNew("msg_a")) throw new Error("first sighting should be new")
if (dedupe.isNew("msg_a")) throw new Error("replay of msg_a should be suppressed")
if (!dedupe.isNew("msg_b")) throw new Error("distinct key should be new")
if (!dedupe.isNew(null)) throw new Error("null key should always be new")
if (!dedupe.isNew(null)) throw new Error("null key must never be suppressed")
if (dedupe.size() !== 2) throw new Error("dedupe size should be 2, got " + dedupe.size())
JS
  [ "$status" -eq 0 ]
}

@test "V2.4.2 lifecycle consumer observes prompt, context, replay idempotency, and compaction" {
  [ "${RIG_OPENCODE_LIFECYCLE_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_LIFECYCLE_LIVE=1 for the exact installed V2.4.2 lifecycle probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run python3 "$REPO_ROOT/tests/fixtures/opencode/prompt-compaction-contract.py" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2"
c3 = evidence["capability3"]
assert c3["prompt_hook"]["observed"] is True
assert c3["prompt_hook"]["first"]["delivery"] == "steer"
assert c3["prompt_hook"]["first"]["messageID"] == "msg_lifecycle_alpha"
assert c3["context_hook"]["observed"] is True
assert c3["context_hook"]["first"]["model"] == {"id": "coder", "providerID": "local"}
assert c3["admission_replay"]["same_item_id"] is True
assert c3["admission_replay"]["persisted_alpha_message_count"] == 1
assert c3["admission_replay"]["alpha_prompt_hook_count"] == 1
c4 = evidence["capability4"]
assert c4["compact_http_status"] == 200
assert c4["compaction_hook"]["observed"] is True
kinds = [e["kind"] for e in c4["compaction_events"]]
assert "compaction.started" in kinds
assert "compaction.failed" in kinds
assert any(e["reason"] == "manual" for e in c4["compaction_events"])
assert c4["durable_compaction_records"], c4
assert c4["durable_compaction_records"][0]["status"] == "failed"
assert evidence["error_records"] == []
order = evidence["event_order"]
assert order.index("prompt") < order.index("context") < order.index("compaction.started")
PY
}

@test "lifecycle consumer live fixture rejects an unknown version and a same-version binary with unknown hash" {
  run python3 "$REPO_ROOT/tests/fixtures/opencode/prompt-compaction-contract.py" /definitely/not/a/real/opencode
  [ "$status" -ne 0 ]
  fake="$BATS_TEST_TMPDIR/opencode"
  cat >"$fake" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.5.1\n'; fi
SH
  chmod +x "$fake"
  run python3 "$REPO_ROOT/tests/fixtures/opencode/prompt-compaction-contract.py" "$fake"
  [ "$status" -ne 0 ]
  [[ "$output" == *"unsupported OpenCode version"* ]] || return 1
  cat >"$fake" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$fake"
  run python3 "$REPO_ROOT/tests/fixtures/opencode/prompt-compaction-contract.py" "$fake"
  [ "$status" -ne 0 ]
  [[ "$output" == *"unsupported OpenCode binary hash"* ]] || return 1
}

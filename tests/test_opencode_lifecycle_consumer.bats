#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  PLUGIN="$REPO_ROOT/templates/project/.opencode/plugins/rig-lifecycle.ts"
  CORE="$REPO_ROOT/templates/project/.opencode/rig-lifecycle/core.mjs"
  RECORDS="$REPO_ROOT/tests/fixtures/opencode/prompt-compaction-records.json"
}

@test "lifecycle consumer pins exactly OpenCode 2.4.2 and registers the proven hooks" {
  [ -f "$PLUGIN" ]
  [ -f "$CORE" ]
  run grep -F 'SUPPORTED_VERSION = "2.4.2"' "$CORE"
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
  run grep -F 'supported = version === SUPPORTED_VERSION' "$PLUGIN"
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

// The proven V2.4.2 context shape is accepted; anything else is refused so an
// unverified payload can never become an injection claim.
const valid = { sessionID: "ses_abc", system: [{ type: "text", text: "x" }] }
const target = core.selectTipContext(valid)
if (!target.ok || target.sessionID !== "ses_abc") fail("valid context rejected")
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

// Derived sessions are skipped; a root is not.
if (!core.isDerivedSession({ parentID: "ses_parent" })) fail("child not detected")
if (!core.isDerivedSession({ fork: { sessionID: "ses_source" } })) fail("fork not detected")
if (core.isDerivedSession({ sessionID: "ses_root" })) fail("root misdetected as derived")

const part = core.tipInjectionPart("text")
if (part.type !== "text" || part.text !== "text") fail("injection part shape wrong")
if (core.resolveTipCatalogPath("/p/.rig") !== "/p/.rig/" + core.TIP_CATALOG_NAME)
  fail("catalog path wrong")
JS
  [ "$status" -eq 0 ]

  # The adapter must use the shared catalog, not a copy of the rules.
  run grep -F 'collect_contextual_tip' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'TIP_TIMEOUT_MS' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'RIG_TIP_SOURCE: TIP_SOURCE' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'RIG_AGENT: "opencode"' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'isDerivedSession(info)' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'event.system.push(tipInjectionPart(tip))' "$PLUGIN"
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
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.5.0\n'; fi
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

// The Rig — OpenCode prompt/context and compaction observation core
// (Capabilities 3 and 4).
//
// This module is deliberately plain ESM so it can be unit-tested with Node
// without loading the OpenCode runtime. It normalizes the prompt-admission,
// context, and compaction payloads that the exact V2.4.2 plugin API exposes
// into small, validated observation records, and it fails closed on any
// payload that does not match the pinned contract.
//
// It does not persist a Rig session record, bind session identity, or claim
// wrap/subagent/end parity. Session persistence remains a separate, gated
// capability. The only side effect a consumer is expected to attach is an
// observation log (see rig-lifecycle.ts).
//
// Version contract: OpenCode 2.5.0 is pinned; 2.4.2, 2.4.5, and
// 2.4.6 are also tested releases. The plugin reads the runtime version and never
// registers on a release outside TESTED_VERSIONS.

import { readFileSync } from "node:fs";
import path from "node:path";

export const PINNED_VERSION = "2.5.0";
export const TESTED_VERSIONS = Object.freeze(["2.4.2", "2.4.5", "2.4.6", "2.5.0"]);
export const SUPPORTED_VERSION = PINNED_VERSION;

/** Whether this runtime release was exercised by the shipped contract probes. */
export function isTestedVersion(version) {
  return TESTED_VERSIONS.includes(version);
}

// Tip delivery is proven only on the standalone 2.4.2 `context` path. Other
// tested releases keep observation but receive no tips until a fresh-load
// probe proves the same behavior.
export const TIP_DELIVERY_VERSIONS = Object.freeze(["2.4.2"]);

export function tipDeliveryAllowed(version) {
  return TIP_DELIVERY_VERSIONS.includes(version);
}

// The observation log is a diagnostic, not a record store. It defaults to a
// project-local file and rotates once it reaches this size so a long session
// cannot grow it without bound. RIG_OPENCODE_LIFECYCLE_LOG still overrides the
// location (the live probe uses that to keep its output in a temp directory).
export const LIFECYCLE_LOG_MAX_BYTES = 1024 * 1024;

export function resolveRigDir(root, readFile = readFileSync) {
  const pointer = path.join(root, ".rigpath");
  let raw = null;
  try {
    raw = String(readFile(pointer, "utf8"));
  } catch {
    raw = null;
  }
  if (raw) {
    const first = raw.split(/\r?\n/, 1)[0].trim();
    if (first) return path.resolve(root, first);
  }
  return path.join(root, ".rig");
}

export function resolveLifecycleLogPath(rigDir, override = null) {
  if (typeof override === "string" && override.trim()) return override;
  return path.join(rigDir, "memory", "opencode-lifecycle.jsonl");
}

export function shouldRotateLog(size) {
  return typeof size === "number" && Number.isFinite(size) && size >= LIFECYCLE_LOG_MAX_BYTES;
}

// The four compaction event types emitted by the exact runtime, as observed
// live (started/delta/failed) and corroborated by the binary's event table
// (ended). `ended` is the success counterpart of `failed`; it was not observed
// live because the loopback mock model never produced a template-conforming
// summary, so every compaction in the fixture failed.
export const COMPACTION_EVENT_TYPES = new Set([
  "session.compaction.started",
  "session.compaction.delta",
  "session.compaction.ended",
  "session.compaction.failed",
]);

// Status vocabulary observed on the durable `compaction` message record.
// `failed` was observed live; `running` and `completed` are corroborated by
// the binary's message sanitization logic. `completed` carries `summary`.
const SESSION_ID = /^ses_[A-Za-z0-9_-]+$/;
const MESSAGE_ID = /^msg_[A-Za-z0-9_-]+$/;

function isRecord(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function isNonEmptyString(value) {
  return typeof value === "string" && value.length > 0;
}

/**
 * Return `{ ok, record, key }` on success or `{ ok: false, reason }` when the
 * payload does not match the pinned contract. `key` is the stable native
 * identity used for replay deduplication, or `null` when the payload carries
 * no such key (context snapshots and streamed deltas).
 */
function rejected(reason) {
  return { ok: false, reason };
}

function accepted(record, key = null) {
  return { ok: true, record, key };
}

/**
 * Normalize a prompt-admission payload from `ctx.session.hook("prompt", …)`.
 *
 * Proven payload: { sessionID, messageID, prompt: { text }, delivery }.
 * The stable native key is `messageID`; the runtime itself returns the
 * original item and fires the hook only once when a messageID is replayed,
 * so deduplicating on it matches native behavior.
 */
export function normalizePromptAdmission(event, version = SUPPORTED_VERSION) {
  if (!isRecord(event)) return rejected("prompt admission is not an object");
  const sessionID = event.sessionID;
  const messageID = event.messageID;
  if (!isNonEmptyString(sessionID) || !SESSION_ID.test(sessionID)) {
    return rejected("prompt admission has no valid sessionID");
  }
  if (!isNonEmptyString(messageID) || !MESSAGE_ID.test(messageID)) {
    return rejected("prompt admission has no valid messageID");
  }
  if (!isRecord(event.prompt) || !isNonEmptyString(event.prompt.text)) {
    return rejected("prompt admission has no inspectable prompt.text");
  }
  const delivery = isNonEmptyString(event.delivery) ? event.delivery : null;
  return accepted({
    kind: "prompt",
    source: "opencode",
    version,
    sessionID,
    messageID,
    delivery,
    text: event.prompt.text,
  }, messageID);
}

/**
 * Normalize a context payload from `ctx.session.hook("context", …)` (and the
 * compaction hook, which receives the same context shape). Context snapshots
 * have no stable native key, so `key` is null and they are never deduplicated.
 */
export function normalizeContext(context, version = SUPPORTED_VERSION) {
  if (!isRecord(context)) return rejected("context is not an object");
  const sessionID = context.sessionID;
  if (!isNonEmptyString(sessionID) || !SESSION_ID.test(sessionID)) {
    return rejected("context has no valid sessionID");
  }
  if (!isRecord(context.model)
      || !isNonEmptyString(context.model.id)
      || !isNonEmptyString(context.model.providerID)) {
    return rejected("context has no valid model identity");
  }
  if (!Array.isArray(context.messages)) {
    return rejected("context has no messages array");
  }
  const messages = [];
  for (const message of context.messages) {
    if (!isRecord(message) || !isNonEmptyString(message.id) || !isNonEmptyString(message.role)) {
      return rejected("context contains a malformed message");
    }
    messages.push({ id: message.id, role: message.role });
  }
  const tools = isRecord(context.tools)
    ? Object.keys(context.tools).filter((name) => isNonEmptyString(name))
    : [];
  return accepted({
    kind: "context",
    source: "opencode",
    version,
    sessionID,
    model: { id: context.model.id, providerID: context.model.providerID },
    agent: isNonEmptyString(context.agent) ? context.agent : null,
    messageCount: messages.length,
    messageIds: messages.map((message) => message.id),
    tools,
  });
}

/**
 * Normalize one `session.compaction.*` event from `ctx.event.subscribe`.
 *
 * Proven envelopes:
 *   started → data { sessionID, reason, inputID? }  (durable, has seq)
 *   delta   → data { sessionID, text }              (non-durable)
 *   failed  → data { sessionID, reason, error, cost, tokens }  (durable)
 *   ended   → data { sessionID, reason, text, model?, cost, tokens } (durable)
 *
 * `key` is derived from the durable `seq` (with the session aggregate) so a
 * replayed durable event is recognized; streamed `delta` has no key.
 */
export function normalizeCompactionEvent(event, version = SUPPORTED_VERSION) {
  if (!isRecord(event)) return rejected("compaction event is not an object");
  const type = event.type;
  if (!isNonEmptyString(type) || !COMPACTION_EVENT_TYPES.has(type)) {
    return rejected("compaction event has an unknown type");
  }
  const data = event.data;
  if (!isRecord(data)) return rejected("compaction event has no data object");
  const sessionID = data.sessionID;
  if (!isNonEmptyString(sessionID) || !SESSION_ID.test(sessionID)) {
    return rejected("compaction event has no valid sessionID");
  }

  let key = null;
  if (isRecord(event.durable)
      && isNonEmptyString(event.durable.aggregateID)
      && typeof event.durable.seq === "number") {
    key = `${event.durable.aggregateID}:${event.durable.seq}`;
  }

  const reason = isNonEmptyString(data.reason) ? data.reason : null;
  const inputID = isNonEmptyString(data.inputID) ? data.inputID : null;

  switch (type) {
    case "session.compaction.started":
      return accepted({
        kind: "compaction.started",
        source: "opencode",
        version,
        sessionID,
        reason,
        inputID,
      }, key);
    case "session.compaction.delta":
      if (!isNonEmptyString(data.text)) return rejected("compaction delta has no text");
      return accepted({
        kind: "compaction.delta",
        source: "opencode",
        version,
        sessionID,
        text: data.text,
      }, null);
    case "session.compaction.ended":
      // The runtime's ended schema carries `text`, not `summary`; a summary is
      // derived downstream from that text. Reject an ended event without it
      // rather than recording a success with no body.
      if (!isNonEmptyString(data.text)) return rejected("compaction ended has no text");
      return accepted({
        kind: "compaction.ended",
        source: "opencode",
        version,
        sessionID,
        reason,
        text: data.text,
        cost: typeof data.cost === "number" ? data.cost : null,
        tokens: normalizeTokens(data.tokens),
      }, key);
    case "session.compaction.failed":
      return accepted({
        kind: "compaction.failed",
        source: "opencode",
        version,
        sessionID,
        reason,
        inputID,
        errorType: isRecord(data.error) ? data.error.type : null,
        errorMessage: isRecord(data.error) ? data.error.message : null,
        cost: typeof data.cost === "number" ? data.cost : null,
        tokens: normalizeTokens(data.tokens),
      }, key);
    default:
      return rejected(`unhandled compaction event type: ${type}`);
  }
}

function normalizeTokens(tokens) {
  if (!isRecord(tokens)) return null;
  const cache = isRecord(tokens.cache) ? tokens.cache : {};
  return {
    input: typeof tokens.input === "number" ? tokens.input : null,
    output: typeof tokens.output === "number" ? tokens.output : null,
    reasoning: typeof tokens.reasoning === "number" ? tokens.reasoning : null,
    cacheRead: typeof cache.read === "number" ? cache.read : null,
    cacheWrite: typeof cache.write === "number" ? cache.write : null,
  };
}


// ── Contextual tips ─────────────────────────────────────────────────────────
//
// OpenCode 2.4.2 delivers no session-start hook that can carry the Rig's
// deterministic tip. The one verified injection path is the `context` session
// hook: it receives the request's `system` array (text parts) and `messages`,
// and a part appended to `system` appears in the model request (#897).
//
// The catalog itself is unchanged and provider-neutral: the same
// `$RIG_DIR/contextual-tips.sh` and the same one-tip/sentinel semantics that
// Claude Code and Codex use. This module only decides whether the payload is
// safe to touch and whether the collector output is genuine catalog copy.
//
// `TIP_SOURCE` is `startup` because OpenCode does not distinguish a fresh
// session from a resume at the context hook. `select_contextual_tip` treats
// `startup` and `resume` identically, so the choice cannot change which tip is
// selected.
//
// The tipped part is not bare catalog copy: `system` is model-facing, so the
// part carries the relay sentence Claude Code and Codex use
// (`Rig tip relay: say exactly this to the user before other work:`) and then
// the catalog body with one `💡 ` marker in front. Claude/Codex have no marker;
// this adds it once, before the unchanged body, rather than a second label
// inside the instruction. Without the relay the model receives the tip and the
// person never does.
export const TIP_SOURCE = "startup";
export const TIP_TIMEOUT_MS = 2000;
export const TIP_MAX_CHARS = 2000;
export const TIP_PREFIX = "Rig tip (";
export const TIP_CATALOG_NAME = "contextual-tips.sh";
// The `context` hook is model-facing: a bare tip in `system` is never shown to
// the person. Claude Code and Codex pair their tip with an explicit relay
// instruction in `additionalContext`, and OpenCode needs the same shape on the
// only channel it has. The catalog body stays byte-identical; this envelope is
// delivery only. The marker is prepended here, so the rendered line is
// `💡 Rig tip (<category>): …` with exactly one label.
export const TIP_MARKER = "💡 ";
export const TIP_RELAY_INSTRUCTION =
  "Rig tip relay: in your next assistant message, before other work, present the following line to the user exactly as written, including the leading marker:";
// A session-identity lookup is bounded; an unbounded await would block the
// first model request on an unresponsive runtime.
export const TIP_SESSION_LOOKUP_MS = 1000;
// The in-process attempt guard is capped so a long-lived server cannot grow it
// without bound. Clearing it only risks one duplicate attempt in a process that
// has seen more distinct sessions than this; the catalog sentinel still
// suppresses the same tip across processes.
export const TIP_ATTEMPT_LIMIT = 512;

/** The project-local catalog is resolved from the same Rig directory. */
export function resolveTipCatalogPath(rigDir) {
  return path.join(rigDir, TIP_CATALOG_NAME);
}

/**
 * Decide whether a context payload can carry an injected tip.
 *
 * Proven V2.4.2 shape: `{ sessionID, model, system, messages, options, agent,
 * tools }` where `system` is an array of `{ type: "text", text }` parts. Any
 * other shape is refused rather than guessed: injecting into a payload the
 * fixture did not prove would be an unverified delivery claim.
 */
export function selectTipContext(event) {
  if (!isRecord(event)) return { ok: false, reason: "context is not an object" };
  const sessionID = event.sessionID;
  if (!isNonEmptyString(sessionID) || !SESSION_ID.test(sessionID)) {
    return { ok: false, reason: "context has no valid sessionID" };
  }
  if (!Array.isArray(event.system)) {
    return { ok: false, reason: "context has no system array" };
  }
  for (const part of event.system) {
    if (!isRecord(part) || part.type !== "text" || typeof part.text !== "string") {
      return { ok: false, reason: "context system is not text parts" };
    }
  }
  return { ok: true, sessionID };
}

/** Only a `parentID` child (a subagent) is skipped; a user fork is not. */
export function isDerivedSession(info) {
  return isRecord(info) && Boolean(info.parentID);
}

/**
 * Validate collector output. Only catalog copy that begins with the fixed
 * prefix is accepted, so stray stdout, a shell error, or a truncated capture
 * can never become injected context. Returns `null` when nothing is deliverable.
 */
export function tipFromOutput(raw) {
  if (typeof raw !== "string") return null;
  const text = raw.replace(/\r\n/g, "\n").trim();
  if (!text || text.length > TIP_MAX_CHARS) return null;
  if (!text.startsWith(TIP_PREFIX)) return null;
  return text;
}

/** The one part shape the fixture proved for `context.system`. */
export function tipInjectionPart(text) {
  return { type: "text", text };
}

/**
 * Wrap validated catalog copy in the relay instruction Claude Code and Codex
 * use and prepend the single `💡 ` marker. The body is appended unchanged, so
 * the rendered line is `💡 Rig tip (<category>): …` — one label, not a second
 * one invented by the instruction.
 */
export function tipRelayText(tip) {
  return TIP_RELAY_INSTRUCTION + "\n" + TIP_MARKER + tip;
}

/**
 * Parse `select_contextual_tip` output (`<id>\t<copy>`) into a deliverable
 * candidate. The id is what the caller marks after a successful push; the copy
 * must still be genuine catalog text. Returns `null` for anything else.
 */
export function tipCandidate(raw) {
  if (typeof raw !== "string") return null;
  const text = raw.replace(/\r\n/g, "\n").trim();
  const tab = text.indexOf("\t");
  if (tab <= 0) return null;
  const id = text.slice(0, tab).trim();
  const copy = tipFromOutput(text.slice(tab + 1));
  if (!/^[a-z][a-z0-9-]*$/.test(id) || !copy) return null;
  return { id, text: copy };
}

/**
 * Resolve a promise with a bound. Returns `{ ok, value }` or
 * `{ ok: false, reason }` on rejection or timeout; it never rejects.
 */
export function within(promise, ms) {
  return new Promise((resolve) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      resolve({ ok: false, reason: "timeout" });
    }, ms);
    Promise.resolve(promise).then(
      (value) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolve({ ok: true, value });
      },
      (error) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolve({ ok: false, reason: String(error) });
      },
    );
  });
}

/**
 * Build the one-tip-per-session injector.
 *
 * `getSession` must resolve a session's native record; it is bounded by
 * `lookupMs` and any rejection or timeout fails closed (no tip) because an
 * unknown identity cannot be proven to be a user session. `collect` returns
 * either catalog copy or `{ id, text }`; the id is handed to `mark` only
 * after the copy was pushed into `system`, so a failed delivery never spends
 * the tip's sentinel. A fresh injector is a fresh process: the in-memory guard
 * is per process, and the catalog's own sentinel is the cross-process guard.
 */
export function createTipInjector({
  getSession,
  collect,
  mark,
  log = () => {},
  lookupMs = TIP_SESSION_LOOKUP_MS,
}) {
  if (typeof collect !== "function") throw new TypeError("collect must be a function");
  const attempted = new Set();

  return async function handleContext(event) {
    const target = selectTipContext(event);
    if (!target.ok) return false;
    if (attempted.has(target.sessionID)) return false;
    if (attempted.size >= TIP_ATTEMPT_LIMIT) attempted.clear();
    attempted.add(target.sessionID);

    if (typeof getSession !== "function") return false;
    let lookup;
    try {
      lookup = await within(getSession(target.sessionID), lookupMs);
    } catch {
      // A synchronous throw is the same unknown identity as a rejection.
      return false;
    }
    if (!lookup.ok) return false;
    if (isDerivedSession(lookup.value)) return false;

    let collected;
    try {
      collected = await collect();
    } catch {
      return false;
    }
    let tip = null;
    let candidateID = null;
    if (typeof collected === "string") {
      tip = tipFromOutput(collected);
    } else if (isRecord(collected)) {
      tip = tipFromOutput(collected.text);
      if (typeof collected.id === "string" && /^[a-z][a-z0-9-]*$/.test(collected.id)) {
        candidateID = collected.id;
      }
    }
    if (!tip) return false;
    const relayed = tipRelayText(tip);
    event.system.push(tipInjectionPart(relayed));
    log({ kind: "tip.injected", sessionID: target.sessionID, chars: relayed.length, id: candidateID });
    // The one-time sentinel is written only after the push above. A mark
    // failure is logged and never retried within the session; the tip was
    // already delivered, so it must not become an error.
    if (candidateID && typeof mark === "function") {
      try {
        const marked = await within(mark(candidateID), TIP_TIMEOUT_MS);
        if (!marked.ok) {
          log({ kind: "tip.mark_failed", sessionID: target.sessionID, id: candidateID });
        }
      } catch {
        log({ kind: "tip.mark_failed", sessionID: target.sessionID, id: candidateID });
      }
    }
    return true;
  };
}

/**
 * A bounded replay guard. `isNew(key)` returns true and records the key the
 * first time it is seen, false afterwards. A `null` key always returns true:
 * payloads without a stable native key cannot be safely deduplicated, so they
 * are never suppressed.
 */
export function createDeduplicator(capacity = 100000) {
  const seen = new Set();
  return {
    isNew(key) {
      if (key === null || key === undefined) return true;
      if (seen.has(key)) return false;
      if (seen.size >= capacity) seen.clear();
      seen.add(key);
      return true;
    },
    size() {
      return seen.size;
    },
  };
}

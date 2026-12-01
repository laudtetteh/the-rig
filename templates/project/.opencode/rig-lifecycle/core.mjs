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
// Version contract: OpenCode 2.4.2 only. The plugin reads the runtime version
// and never registers on an unknown version.

export const SUPPORTED_VERSION = "2.4.2";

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
export const COMPACTION_STATUS = new Set(["running", "failed", "completed"]);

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
export function normalizePromptAdmission(event) {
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
    version: SUPPORTED_VERSION,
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
export function normalizeContext(context) {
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
    version: SUPPORTED_VERSION,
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
 *   ended   → data { sessionID, reason, summary, cost, tokens } (durable; inferred)
 *
 * `key` is derived from the durable `seq` (with the session aggregate) so a
 * replayed durable event is recognized; streamed `delta` has no key.
 */
export function normalizeCompactionEvent(event) {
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
        version: SUPPORTED_VERSION,
        sessionID,
        reason,
        inputID,
      }, key);
    case "session.compaction.delta":
      if (!isNonEmptyString(data.text)) return rejected("compaction delta has no text");
      return accepted({
        kind: "compaction.delta",
        source: "opencode",
        version: SUPPORTED_VERSION,
        sessionID,
        text: data.text,
      }, null);
    case "session.compaction.ended":
      return accepted({
        kind: "compaction.ended",
        source: "opencode",
        version: SUPPORTED_VERSION,
        sessionID,
        reason,
        summary: isNonEmptyString(data.summary) ? data.summary : null,
        cost: typeof data.cost === "number" ? data.cost : null,
        tokens: normalizeTokens(data.tokens),
      }, key);
    case "session.compaction.failed":
      return accepted({
        kind: "compaction.failed",
        source: "opencode",
        version: SUPPORTED_VERSION,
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

/**
 * Normalize a durable `compaction` message record from the session message
 * list. Unlike the event stream, this record has no embedded sessionID, so the
 * owning session must be supplied separately.
 *
 * Proven record: { type: "compaction", id, time: { created }, status, reason,
 *                  summary?, error?, cost, tokens }. `key` is the record id.
 */
export function normalizeCompactionRecord(record, sessionID) {
  if (!isRecord(record)) return rejected("compaction record is not an object");
  if (record.type !== "compaction") return rejected("record is not a compaction message");
  if (!isNonEmptyString(sessionID) || !SESSION_ID.test(sessionID)) {
    return rejected("compaction record has no valid sessionID");
  }
  const id = record.id;
  if (!isNonEmptyString(id) || !MESSAGE_ID.test(id)) {
    return rejected("compaction record has no valid id");
  }
  if (!isNonEmptyString(record.status) || !COMPACTION_STATUS.has(record.status)) {
    return rejected(`compaction record has an unknown status: ${record.status}`);
  }
  const reason = isNonEmptyString(record.reason) ? record.reason : null;
  return accepted({
    kind: "compaction.record",
    source: "opencode",
    version: SUPPORTED_VERSION,
    sessionID,
    id,
    status: record.status,
    reason,
    summary: isNonEmptyString(record.summary) ? record.summary : null,
    errorType: isRecord(record.error) ? record.error.type : null,
    errorMessage: isRecord(record.error) ? record.error.message : null,
    cost: typeof record.cost === "number" ? record.cost : null,
    tokens: normalizeTokens(record.tokens),
  }, id);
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

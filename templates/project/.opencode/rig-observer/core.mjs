// The Rig — OpenCode event observer core (Capabilities 5 and 6).
//
// Observation only. This module classifies the two runtime events that carry a
// durable signal, and it deliberately classifies nothing else:
//
//   Capability 5 — durable end. `session.deleted` fires when a session is
//     explicitly deleted through the API, and the session is gone afterwards
//     (GET returns 404). Idle is not end: a completed execution
//     (`session.execution.succeeded`) leaves the session resumable, and a
//     subsequent prompt is accepted. The observer records an end record only
//     for `session.deleted`, and it does not run wrap obligations.
//
//   Capability 6 — subagent lineage. A spawned subagent is a real child
//     session: `session.created` carries `parentID` and the child executes its
//     own steps. `experimental.job.updated` carries `childSessionID`, the
//     parent `sessionID`, status, agent and description. The observer records
//     the parent→child edge; it does not control or wait on subagents.
//
// Version contract: OpenCode 2.4.2 only. Unknown versions and malformed
// events produce no record and never throw into the runtime.

export const SUPPORTED_VERSION = "2.4.2";

const SES = /^ses_[A-Za-z0-9_-]+$/;

export function isNativeSessionID(value) {
  return typeof value === "string" && SES.test(value) && value.length >= 8 && value.length <= 256;
}

/**
 * Pull the fields the observer needs out of an event, tolerating both the
 * `properties` and `data` shapes the runtime has been seen to use.
 */
export function eventFields(event) {
  const props = event && (event.properties || event.data) && typeof (event.properties || event.data) === "object"
    ? event.properties || event.data
    : {};
  // Job events nest their payload under `properties.info`; session events keep
  // the same fields at the top level. Read both shapes.
  const info = props.info && typeof props.info === "object" ? props.info : {};
  return {
    type: typeof event?.type === "string" ? event.type : null,
    sessionID: event?.sessionID ?? props.sessionID ?? info.sessionID ?? null,
    parentID: event?.parentID ?? props.parentID ?? null,
    childSessionID: info.childSessionID ?? props.childSessionID ?? null,
    agent: info.agent ?? props.agent ?? null,
    description: info.description ?? props.description ?? null,
    status: info.status ?? props.status ?? null,
  };
}

/**
 * Classify one event. Returns `{ record }` when the event is a durable signal
 * the observer records, or `{ record: null, reason }` when it is not.
 *
 * `reason` distinguishes "not this adapter's concern" (`ignored`) from "this
 * adapter's concern but unusable" (`malformed`), so a caller can count both
 * without treating an ordinary event as a failure.
 */
export function classify(event, { version, supported } = {}) {
  if (!supported || version !== SUPPORTED_VERSION) {
    return { record: null, reason: `unsupported_version:${version || "unknown"}` };
  }
  const fields = eventFields(event);
  if (!fields.type) return { record: null, reason: "malformed" };

  if (fields.type === "session.deleted") {
    if (!isNativeSessionID(fields.sessionID)) return { record: null, reason: "malformed" };
    return {
      record: {
        kind: "end",
        signal: "session.deleted",
        sessionID: fields.sessionID,
        durable: true,
      },
      reason: null,
    };
  }

  if (fields.type === "session.created" && fields.parentID) {
    if (!isNativeSessionID(fields.sessionID) || !isNativeSessionID(fields.parentID)) {
      return { record: null, reason: "malformed" };
    }
    return {
      record: {
        kind: "lineage",
        signal: "session.created",
        sessionID: fields.sessionID,
        parentID: fields.parentID,
        agent: fields.agent,
        description: fields.description,
        status: null,
      },
      reason: null,
    };
  }

  if (fields.type === "experimental.job.updated") {
    const child = fields.childSessionID || fields.sessionID;
    if (!isNativeSessionID(child)) return { record: null, reason: "malformed" };
    return {
      record: {
        kind: "lineage",
        signal: "experimental.job.updated",
        sessionID: child,
        parentID: isNativeSessionID(fields.sessionID) ? fields.sessionID : null,
        agent: fields.agent,
        description: fields.description,
        status: fields.status,
      },
      reason: null,
    };
  }

  return { record: null, reason: "ignored" };
}

/** Stable key so a replayed event updates a record instead of duplicating it. */
export function recordKey(record) {
  if (!record) return null;
  if (record.kind === "end") return `end:${record.sessionID}`;
  return `lineage:${record.parentID || "unknown"}:${record.sessionID}`;
}

/**
 * Merge a replayed record into the current one. A later lineage event with a
 * status supersedes the earlier creation event without losing the edge.
 */
export function mergeRecord(existing, incoming) {
  if (!existing) return incoming;
  if (existing.kind !== incoming.kind || existing.sessionID !== incoming.sessionID) return incoming;
  return {
    ...existing,
    ...Object.fromEntries(Object.entries(incoming).filter(([, value]) => value !== null && value !== undefined)),
  };
}

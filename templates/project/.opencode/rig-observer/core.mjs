// The Rig — OpenCode event observer core (Capabilities 5 and 6).
//
// Observation only. This module classifies the two runtime events that carry a
// durable signal, and it deliberately classifies nothing else:
//
//   Capability 5 — durable end. `session.deleted` is the only end signal, and
//     the session is gone afterwards (GET returns 404). Idle is not end: a
//     completed execution (`session.execution.succeeded`) leaves the session
//     resumable. Two limits are observed rather than assumed: deleting a
//     parent cascades, so one DELETE produces an end for the parent and for
//     each child, and the payload carries only the session ID — a cascade
//     cannot be told apart from a deliberate single delete at the event level.
//     An API-created session that never admitted a prompt still emits a
//     durable end (seq 1); only an ID that never existed emits nothing (404).
//     The observer records an end record for every `session.deleted` it sees
//     and does not attempt to de-duplicate a cascade; a wrap consumer must
//     resolve that itself. `location.shutdown` exists but is not durable (no
//     durable envelope), so it is not recorded as an end.
//
//   Capability 6 — subagent lineage. A spawned subagent is a real child
//     session: `session.created` carries `parentID` and the child executes its
//     own steps. `experimental.job.updated` carries its payload under
//     `data.info` (the envelope's `properties` is `null`), including
//     `childSessionID`, the parent `sessionID`, status, agent and description.
//     Earlier fixtures recorded the same payload under `properties.info`, so
//     the reader stays tolerant of both shapes while `data.info` is the one
//     the runtime emits. The observer records the parent→child edge; it does
//     not control or wait on subagents.
//
// Version contract: OpenCode 2.5.0 is pinned; 2.4.2, 2.4.5, and
// 2.4.6 are also tested releases. Versions outside TESTED_VERSIONS and malformed
// events produce no record and never throw into the runtime.
//
// Replay boundary (probed under #785): the event stream is a live fan-out.
// Two independent observer processes attached to the same runtime received the
// same durable `aggregateID:seq` set with no duplicates, but the runtime keeps
// no history: a subscriber that connects late receives only events emitted
// after it connects, `Last-Event-ID` is ignored, and `/api/event-watches` is
// not mounted. Each record therefore carries `durableKey` when the runtime
// supplied one, so a sink shared by more than one observer can de-duplicate
// without guessing.

import { readFileSync } from "node:fs";
import path from "node:path";

export const PINNED_VERSION = "2.5.0";
export const TESTED_VERSIONS = Object.freeze(["2.4.2", "2.4.5", "2.4.6", "2.5.0"]);
export const SUPPORTED_VERSION = PINNED_VERSION;

/** Whether this runtime release was exercised by the shipped contract probes. */
export function isTestedVersion(version) {
  return TESTED_VERSIONS.includes(version);
}

/**
 * Resolve the Rig directory for this project. Duplicated from the guard core
 * on purpose: the observer must load when the guard is absent.
 */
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


const SES = /^ses_[A-Za-z0-9_-]+$/;

/**
 * The runtime's replay identity for one durable event. `session.created` and
 * `session.deleted` carry `durable: {aggregateID, seq, version}`; job updates
 * do not. The key is stable across consumers and processes, so a shared sink
 * can de-duplicate records that more than one observer appended.
 */
export function durableKeyOf(event) {
  const durable = event && typeof event === "object" ? event.durable : null;
  if (!durable || typeof durable !== "object") return null;
  if (typeof durable.aggregateID !== "string" || !durable.aggregateID) return null;
  if (typeof durable.seq !== "number") return null;
  return `${durable.aggregateID}:${durable.seq}`;
}

export function isNativeSessionID(value) {
  return typeof value === "string" && SES.test(value) && value.length >= 8 && value.length <= 256;
}

/**
 * Pull the fields the observer needs out of an event, tolerating both the
 * `properties` and `data` shapes the runtime has been seen to use.
 */
export function eventFields(event) {
  const envelope = event && typeof event === "object" ? event : {};
  const data = envelope.data && typeof envelope.data === "object" ? envelope.data : {};
  const props = envelope.properties && typeof envelope.properties === "object" ? envelope.properties : data;
  // Real session events carry `data`; job events carry `data.info` with
  // `properties: null`, while older recordings used `properties.info`. Read
  // `data` first so the observed shape is the one that matters.
  const info = props.info && typeof props.info === "object"
    ? props.info
    : data.info && typeof data.info === "object" ? data.info : {};
  return {
    type: typeof envelope.type === "string" ? envelope.type : null,
    sessionID: envelope.sessionID ?? data.sessionID ?? props.sessionID ?? info.sessionID ?? null,
    parentID: envelope.parentID ?? data.parentID ?? props.parentID ?? null,
    childSessionID: info.childSessionID ?? props.childSessionID ?? data.childSessionID ?? null,
    jobKind: typeof info.kind === "string" ? info.kind : null,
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
  if (!supported || !isTestedVersion(version)) {
    return { record: null, reason: `unsupported_version:${version || "unknown"}` };
  }
  const fields = eventFields(event);
  if (!fields.type) return { record: null, reason: "malformed" };
  const durableKey = durableKeyOf(event);

  if (fields.type === "session.deleted") {
    if (!isNativeSessionID(fields.sessionID)) return { record: null, reason: "malformed" };
    return {
      record: {
        kind: "end",
        signal: "session.deleted",
        sessionID: fields.sessionID,
        durable: true,
        durableKey,
      },
      reason: null,
    };
  }

  if (fields.type === "session.created" && fields.parentID) {
    if (!isNativeSessionID(fields.sessionID) || !isNativeSessionID(fields.parentID)) {
      return { record: null, reason: "malformed" };
    }
    // A session whose parent is itself is not lineage; refuse rather than
    // record a self-edge.
    if (fields.parentID === fields.sessionID) return { record: null, reason: "malformed" };
    return {
      record: {
        kind: "lineage",
        signal: "session.created",
        sessionID: fields.sessionID,
        parentID: fields.parentID,
        agent: fields.agent,
        description: fields.description,
        status: null,
        durableKey,
      },
      reason: null,
    };
  }

  if (fields.type === "experimental.job.updated") {
    // Only a subagent job carries an edge. Any other job would otherwise look
    // like a session parenting itself.
    if (fields.jobKind !== "subagent") return { record: null, reason: "ignored" };
    const child = fields.childSessionID;
    const parent = fields.sessionID;
    if (!isNativeSessionID(child) || !isNativeSessionID(parent) || child === parent) {
      return { record: null, reason: "malformed" };
    }
    return {
      record: {
        kind: "lineage",
        signal: "experimental.job.updated",
        sessionID: child,
        parentID: parent,
        agent: fields.agent,
        description: fields.description,
        status: fields.status,
        durableKey,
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

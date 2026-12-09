// The Rig — OpenCode session-binding core (Capability 2).
//
// This module is deliberately plain ESM so it can be unit-tested with Node
// without loading the OpenCode runtime. It contains the identity validation and
// lineage classification used by the session-binding adapter; it does not
// implement prompt/context lifecycle, compaction, durable-end, wrap, or
// subagent handling, and it makes no claim about those capabilities.
//
// Version contract: OpenCode 2.5.0 is pinned; 2.4.2, 2.4.5, and
// 2.4.6 are also tested releases. `rig-session.ts` reads the runtime version from
// `ctx.app.version` and passes it here; unknown versions are never reported as
// supported and are not bound.
//
// Proven runtime facts (tests/fixtures/opencode/):
//   - The native session ID is a server-generated `ses_` slug exposed to plugin
//     hooks (`prompt`, `context`, `title`, and `execute.before` each carry a
//     `sessionID`) and to tool shells as `OPENCODE_SESSION_ID`
//     (session-binding-contract.py).
//   - `ctx.session.get({ sessionID })` omits parentage for a ROOT session only.
//     For a derived session it does expose it: a child carries `parentID`, and
//     a fork carries `fork: { sessionID, boundary }`. `ctx.session.list()` also
//     returns both fields on every visible row, and `session.created` /
//     `session.forked` events carry `parentID` at creation time
//     (identity-lineage-contract.py). This adapter therefore binds the native
//     relation when the runtime reports one instead of discarding it.
//   - A resumed ordinary session reports neither field, so its binding stays a
//     root; nothing is inferred from a PID, title, branch, or transcript.

import { readFileSync } from "node:fs";
import path from "node:path";

export const PINNED_VERSION = "2.5.0";
export const TESTED_VERSIONS = Object.freeze(["2.4.2", "2.4.5", "2.4.6", "2.5.0"]);
export const SUPPORTED_VERSION = PINNED_VERSION;

/** Whether this runtime release was exercised by the shipped contract probes. */
export function isTestedVersion(version) {
  return TESTED_VERSIONS.includes(version);
}

// A native OpenCode session ID is always a `ses_` slug. Anything else — a PID,
// branch name, title, or transcript heuristic — is not native identity and must
// not be bound.
export function parseSessionID(value) {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  if (!/^ses_[A-Za-z0-9_-]+$/.test(trimmed)) return null;
  if (trimmed.length < 8 || trimmed.length > 256) return null;
  return trimmed;
}

/**
 * Classify a binding into the lineage kind The Rig's session records use.
 * `source` is the Rig binding source ("hook", "fork", "resume"). A known parent
 * native session marks a fork/child; an explicit resume with a parent marks a
 * continuation; otherwise the binding is a root.
 */
export function lineageKind({ parentNativeSessionId, source }) {
  if (source === "continuation" && parentNativeSessionId) return "continuation";
  if (parentNativeSessionId) return "fork";
  return "root";
}

/**
 * Read the parent relation the runtime reports for one session.
 *
 * Returns `{ parentNativeSessionId, relation }`, where `relation` is `child`
 * (the runtime reported `parentID`), `fork` (the runtime reported
 * `fork.sessionID`), or `null`. Fail-closed: a non-native parent, a missing
 * parent, or a session naming itself yields no relation.
 */
export function parentageFromSession(info, sessionID) {
  const own = parseSessionID(sessionID);
  if (!own || !info || typeof info !== "object") {
    return { parentNativeSessionId: null, relation: null };
  }
  const usable = (value) => {
    const id = parseSessionID(value);
    return id && id !== own ? id : null;
  };
  const child = usable(info.parentID);
  if (child) return { parentNativeSessionId: child, relation: "child" };
  const forkSource = info.fork && typeof info.fork === "object" ? info.fork.sessionID : null;
  const fork = usable(forkSource);
  if (fork) return { parentNativeSessionId: fork, relation: "fork" };
  return { parentNativeSessionId: null, relation: null };
}

/**
 * Build the `bin/rig session bind` arguments for a validated native session.
 * A root binds with no parent. When the runtime reports a relation, the parent
 * native ID and the relation kind travel with it so the record can distinguish
 * a provider fork from a child session.
 */
export function buildBindArgs({ sessionID, parentNativeSessionId = null, relation = null, source = "hook" }) {
  const args = ["session", "bind", "--agent", "opencode", "--native-session-id", sessionID, "--source", source];
  if (parentNativeSessionId) {
    args.push("--parent-native-session-id", parentNativeSessionId);
    if (relation === "fork" || relation === "child") {
      args.push("--lineage-relation", relation);
    }
  }
  return args;
}

/**
 * Decide whether a hook observation should produce a binding. Fail-closed:
 * an unsupported version, a missing session ID, or a malformed ID yields no
 * binding. Returns `{ bind, sessionID, kind, reason }`.
 */
export function decide({ sessionID, version, supported, source = "hook", parentNativeSessionId = null }) {
  if (!supported) {
    return { bind: false, sessionID: null, kind: null, reason: `unsupported_version:${version || "unknown"}` };
  }
  const id = parseSessionID(sessionID);
  if (!id) {
    return { bind: false, sessionID: null, kind: null, reason: "malformed_session_id" };
  }
  const kind = lineageKind({ parentNativeSessionId, source });
  return { bind: true, sessionID: id, kind, reason: null };
}

/**
 * Run one bind attempt and retry a transient failure once.
 *
 * The adapter only adds a native ID to its in-process `bound` set after an
 * attempt succeeds, so a later admission can try again even if both attempts
 * fail. `attempt` receives the zero-based attempt index and must reject on
 * failure. Returns `{ ok, attempts, error }`.
 */
export async function bindWithRetry(attempt, retries = 1) {
  let lastError = null
  for (let index = 0; index <= retries; index += 1) {
    try {
      await attempt(index)
      return { ok: true, attempts: index + 1, error: null }
    } catch (error) {
      lastError = error
    }
  }
  return { ok: false, attempts: retries + 1, error: lastError }
}

/**
 * Resolve the Rig directory for this project. Duplicated from the guard core on
 * purpose: the session adapter must load and work when the pre-write guard is
 * absent, and doctor reports the two checks as independent.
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

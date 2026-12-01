// The Rig — OpenCode session-binding core (Capability 2).
//
// This module is deliberately plain ESM so it can be unit-tested with Node
// without loading the OpenCode runtime. It contains the identity validation and
// lineage classification used by the session-binding adapter; it does not
// implement prompt/context lifecycle, compaction, durable-end, wrap, or
// subagent handling, and it makes no claim about those capabilities.
//
// Version contract: OpenCode 2.4.2 only. `rig-session.ts` reads the runtime
// version from `ctx.app.version` and passes it here; unknown versions are never
// reported as supported and are not bound.
//
// Proven runtime facts (tests/fixtures/opencode/session-binding-contract.py):
//   - The native session ID is a server-generated `ses_` slug exposed to plugin
//     hooks (`prompt`, `context`, `title`, and `execute.before` each carry a
//     `sessionID`), not an ambient environment variable.
//   - `ctx.session.get({ sessionID })` omits `parentID` and fork fields, so a
//     plugin hook cannot read fork/child parentage; lineage authority lives in
//     the native `session_v2` store (`parent_id`, `fork_session_id`,
//     `fork_boundary`) and is supplied to `bin/rig session bind` explicitly
//     via `--parent-native-session-id` / `--source fork` when known.

import { readFileSync } from "node:fs";
import path from "node:path";

export const SUPPORTED_VERSION = "2.4.2";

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
 * Build the `bin/rig session bind` arguments for a validated native session.
 * The adapter only ever knows the current session ID from a hook, so it binds a
 * root by default; fork/child/continuation parentage is supplied by callers that
 * can prove it (the native store or an explicit `--parent-native-session-id`).
 */
export function buildBindArgs({ sessionID, parentNativeSessionId = null, source = "hook" }) {
  const args = ["session", "bind", "--agent", "opencode", "--native-session-id", sessionID, "--source", source];
  if (parentNativeSessionId) {
    args.push("--parent-native-session-id", parentNativeSessionId);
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

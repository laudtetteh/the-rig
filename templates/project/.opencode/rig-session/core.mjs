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

// ── Rig voice injection (#1074) ──────────────────────────────────────────────
//
// The session-start voice line is one sentence of narration guidance read from
// the canonical machine-wide `rig-vibe` CLI (never a local copy of the cast).
// It is delivered through the proven `context` hook, once per session per
// process, and never for a `parentID` child: a subagent inherits the parent's
// line rather than receiving a second one. A missing CLI, unreadable state, or
// unexpected payload yields no line, never an error.

export const VIBE_PREFIX = "Rig voice: ";
export const VIBE_TIMEOUT_MS = 1000;
export const VIBE_INTENSITIES = Object.freeze(["low", "normal"]);

function isObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

/** Parse one compact JSON document from the CLI; null when it is not an object. */
export function parseVibeDocument(raw) {
  if (typeof raw !== "string" || !raw.trim()) return null;
  try {
    const value = JSON.parse(raw);
    return isObject(value) ? value : null;
  } catch {
    return null;
  }
}

/**
 * Build the exact one-line injection from `rig-vibe --json` and
 * `rig-vibe list --json` output, or null when the active vibe is the shipped
 * default, `neutral`, or the payload is not the documented shape.
 */
export function buildVibeLine(showRaw, listRaw) {
  const show = parseVibeDocument(showRaw);
  if (!show || show.ok !== true || show.default === true) return null;
  const name = show.name;
  const intensity = show.intensity;
  if (typeof name !== "string" || !/^[a-z][a-z0-9-]*$/.test(name)) return null;
  if (name === "neutral" || !VIBE_INTENSITIES.includes(intensity)) return null;
  // Avery at normal is the shipped voice, whether or not it was written
  // explicitly; an explicit low intensity is still worth naming.
  if (name === "avery" && intensity === "normal") return null;
  const listing = parseVibeDocument(listRaw);
  const rows = listing && Array.isArray(listing.vibes) ? listing.vibes : [];
  const row = rows.find((entry) => isObject(entry) && entry.name === name);
  const backstory = row && typeof row.backstory === "string" ? row.backstory.trim() : "";
  if (!backstory || /[\r\n]/.test(backstory)) return null;
  const clause = intensity === "low" ? "Keep it to an opening clause." : "At most one aside.";
  const line = `${VIBE_PREFIX}${name} (${intensity}). ${backstory} ${clause} ` +
    "Narration only; errors, gates, and technical output never change.";
  return line.length <= 300 ? line : null;
}

/** The runtime reports `parentID` for a child session (a subagent). */
export function hasParentSession(info) {
  return isObject(info) && Boolean(info.parentID);
}

/**
 * Validate the proven OpenCode context payload shape for an injection: a native
 * `ses_` identity and a `system` array of text parts. Any other shape is
 * refused rather than guessed.
 */
export function selectVibeContext(event) {
  if (!isObject(event)) return { ok: false };
  const sessionID = event.sessionID;
  if (typeof sessionID !== "string" || !/^ses_[A-Za-z0-9_-]+$/.test(sessionID) ||
      sessionID.length < 8 || sessionID.length > 256) {
    return { ok: false };
  }
  if (!Array.isArray(event.system)) return { ok: false };
  for (const part of event.system) {
    if (!isObject(part) || part.type !== "text" || typeof part.text !== "string") {
      return { ok: false };
    }
  }
  return { ok: true, sessionID };
}

/** Resolve a promise with a bound; never rejects. */
function bounded(promise, ms) {
  return new Promise((resolve) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      resolve({ ok: false });
    }, ms);
    Promise.resolve(promise).then(
      (value) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolve({ ok: true, value });
      },
      () => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolve({ ok: false });
      },
    );
  });
}

/**
 * Build the one-line guidance for a revision change mid-session. Unlike
 * `buildVibeLine`, it also speaks for the shipped default and for neutral: a
 * switch to either must clear the previous voice for the rest of the session.
 * Returns null when the payload is not the documented shape.
 */
export function buildVibeSwitchLine(currentRaw, listRaw) {
  const current = parseVibeDocument(currentRaw);
  if (!current || current.ok !== true) return null;
  const { name, intensity, epoch } = current;
  if (typeof name !== "string" || !/^[a-z][a-z0-9-]*$/.test(name)) return null;
  if (!VIBE_INTENSITIES.includes(intensity)) return null;
  if (!Number.isInteger(epoch) || epoch < 0) return null;
  if (name === "neutral") {
    return "Rig voice: neutral (plain). Narrate plainly from here; errors, " +
      "gates, and technical output never change.";
  }
  if (current.default === true || (name === "avery" && intensity === "normal")) {
    return "Rig voice: avery (normal). Shipped default voice restored; errors, " +
      "gates, and technical output never change.";
  }
  const listing = parseVibeDocument(listRaw);
  const rows = listing && Array.isArray(listing.vibes) ? listing.vibes : [];
  const row = rows.find((entry) => isObject(entry) && entry.name === name);
  const backstory = row && typeof row.backstory === "string" ? row.backstory.trim() : "";
  if (!backstory || /[\r\n]/.test(backstory)) return null;
  const clause = intensity === "low" ? "Keep it to an opening clause." : "At most one aside.";
  const line = `${VIBE_PREFIX}${name} (${intensity}). ${backstory} ${clause} ` +
    "Narration only; errors, gates, and technical output never change.";
  return line.length <= 300 ? line : null;
}

/** The revision token a switch check compares: null when it is malformed. */
export function vibeRevisionToken(currentRaw) {
  const current = parseVibeDocument(currentRaw);
  if (!current || current.ok !== true) return null;
  const { name, intensity, epoch } = current;
  if (typeof name !== "string" || !/^[a-z][a-z0-9-]*$/.test(name)) return null;
  if (!VIBE_INTENSITIES.includes(intensity)) return null;
  if (!Number.isInteger(epoch) || epoch < 0) return null;
  return `${epoch}:${name}:${intensity}`;
}

/**
 * Build the one-line-per-session voice injector.
 *
 * `runVibe` resolves `{ show, list, current? }` from the canonical CLI.
 * `getSession` resolves the runtime session record and is required: without a
 * provable identity the injector cannot rule out a `parentID` child, so it
 * fails closed. When `current` is present the injector compares its revision
 * against the last token it emitted for that session and speaks again exactly
 * once per change; without it the shipped once-per-process behaviour applies.
 */
export function createVibeInjector({
  runVibe,
  getSession,
  log = () => {},
  lookupMs = VIBE_TIMEOUT_MS,
  timeoutMs = VIBE_TIMEOUT_MS,
} = {}) {
  if (typeof runVibe !== "function") throw new TypeError("runVibe must be a function");
  if (typeof getSession !== "function") throw new TypeError("getSession must be a function");
  const attempted = new Set();
  const resolved = new Map();
  const emitted = new Set();
  const revisions = new Map();

  return async function handleContext(event) {
    const target = selectVibeContext(event);
    if (!target.ok) return false;
    const sessionID = target.sessionID;

    if (!resolved.has(sessionID)) {
      let lookup;
      try {
        lookup = await bounded(getSession(sessionID), lookupMs);
      } catch {
        lookup = { ok: false };
      }
      if (!lookup.ok) {
        // One failed identity lookup suppresses later attempts, matching the
        // shipped once-per-process behaviour.
        resolved.set(sessionID, false);
        return false;
      }
      if (hasParentSession(lookup.value)) {
        log({ kind: "vibe.skipped_child", sessionID });
        resolved.set(sessionID, false);
        return false;
      }
      resolved.set(sessionID, true);
    }
    if (resolved.get(sessionID) !== true) return false;

    let result;
    try {
      result = await bounded(runVibe(), timeoutMs);
    } catch {
      return false;
    }
    if (!result.ok || !isObject(result.value)) return false;

    if (typeof result.value.current === "string") {
      const token = vibeRevisionToken(result.value.current);
      if (!token) return false;
      if (revisions.get(sessionID) === token) return false;
      const line = emitted.has(sessionID)
        ? buildVibeSwitchLine(result.value.current, result.value.list)
        : buildVibeLine(result.value.show, result.value.list);
      if (!line) return false;
      event.system.push({ type: "text", text: line });
      emitted.add(sessionID);
      revisions.set(sessionID, token);
      log({ kind: "vibe.injected", sessionID, chars: line.length, revision: token });
      return true;
    }

    if (attempted.has(sessionID)) return false;
    attempted.add(sessionID);
    const line = buildVibeLine(result.value.show, result.value.list);
    if (!line) return false;
    event.system.push({ type: "text", text: line });
    log({ kind: "vibe.injected", sessionID, chars: line.length });
    return true;
  };
}

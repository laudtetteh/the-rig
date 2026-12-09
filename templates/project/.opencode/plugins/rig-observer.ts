// The Rig — OpenCode event observer (Capabilities 5 and 6).
//
// Runtime contract: OpenCode 2.5.0 (pinned), 2.4.2, 2.4.5, and 2.4.6 (tested). This plugin subscribes to the plugin
// event stream and records two durable signals to
// `$RIG_DIR/memory/opencode-observations.jsonl`:
//
//   session.deleted            — a session was explicitly deleted; that is the
//                                only durable end signal. A completed
//                                execution leaves the session resumable and is
//                                not an end.
//   session.created(parentID)  — a subagent child session was created, and
//   experimental.job.updated   — the job's childSessionID, status and agent.
//
// Observation only. It does not run wrap obligations, does not control or wait
// on subagents, and makes no lifecycle-parity claim. It records nothing for an
// unsupported version and never throws into the runtime. When it records a
// durable end it also hands the log to `bin/rig session reconcile`, which only
// retires the matching bound record; no wrap obligation runs from here.

import { spawn } from "node:child_process"
import { appendFileSync, mkdirSync } from "node:fs"
import { dirname, join } from "node:path"
import { classify, isTestedVersion, mergeRecord, recordKey, resolveRigDir } from "../rig-observer/core.mjs"

export default {
  id: "rig-observer",
  async setup(ctx: any) {
    const root: string = ctx?.location?.directory || process.cwd()
    const version: string = ctx?.app?.version || "unknown"
    const supported = isTestedVersion(version)
    const rigDir = resolveRigDir(root)
    const logPath = join(rigDir, "memory", "opencode-observations.jsonl")
    const records = new Map<string, any>()

    const append = (record: unknown) => {
      try {
        mkdirSync(dirname(logPath), { recursive: true })
        appendFileSync(logPath, JSON.stringify(record) + "\n")
      } catch {
        // Observability must never break the runtime.
      }
    }

    // Hand a durable end to the session consumer. Detached and best-effort:
    // observation must stay independent of a missing or busy `bin/rig`.
    const consumeEnd = () => {
      try {
        const child = spawn(`${root}/bin/rig`, ["session", "reconcile", "--quiet"], {
          cwd: root,
          env: { ...process.env, RIG_ROOT: root, RIG_DIR: rigDir },
          stdio: "ignore",
          detached: true,
        })
        child.on("error", () => {})
        child.unref()
      } catch {
        // A consumer that cannot start leaves the append-only signal in place;
        // `bin/rig session reconcile` remains the documented manual path.
      }
    }

    const handle = (event: unknown) => {
      const { record, reason } = classify(event, { version, supported })
      if (!record) {
        if (reason === "malformed") append({ time: new Date().toISOString(), kind: "malformed", version })
        return
      }
      const key = recordKey(record)
      const merged = mergeRecord(records.get(key), record)
      records.set(key, merged)
      append({ time: new Date().toISOString(), ...merged })
      if (merged.kind === "end") consumeEnd()
    }

    const subscribe = ctx?.event?.subscribe
    if (typeof subscribe !== "function") {
      append({ time: new Date().toISOString(), kind: "unavailable", reason: "no_event_stream", version })
      return
    }

    // Detached on purpose: awaiting the stream would never return from setup
    // and would block the runtime's own event handling.
    void (async () => {
      try {
        for await (const event of subscribe.call(ctx.event, {})) {
          try {
            handle(event)
          } catch {
            // A single unusable event must not stop observation.
          }
        }
      } catch {
        // A closed or unavailable stream is not an adapter failure.
      }
    })()
  },
}

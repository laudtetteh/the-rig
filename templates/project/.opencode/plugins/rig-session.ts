// The Rig — OpenCode session-binding adapter (Capability 2).
//
// Runtime contract: OpenCode 2.5.0 (pinned), 2.4.2, 2.4.5, and 2.4.6 (tested). This plugin binds the native OpenCode
// session identity to a Rig session record so that `bin/rig session
// resolve/list/index/archive --agent opencode` can consume it. It observes the
// session ID from the `prompt` hook (the session-admission boundary) and hands
// it to `bin/rig session bind`, which fails closed on malformed, duplicate, or
// conflicting records exactly as it does for Claude and Codex.
//
// Proven facts and limits (tests/fixtures/opencode/):
//   - The session ID is a server-generated `ses_` slug carried by `prompt`,
//     `context`, `title`, and `execute.before` hooks. The pinned runtime also
//     exports it to tool shells as `OPENCODE_SESSION_ID`; the binding adapter
//     remains the source of lineage, and resolution never infers an ID.
//   - The runtime DOES report parentage for a derived session:
//     `ctx.session.get` returns `parentID` for a child and `fork.sessionID` for
//     a fork, and `session.created` / `session.forked` carry it at creation
//     time (identity-lineage-contract.py). This adapter reads that relation at
//     the prompt hook and records it; it never infers one from a PID, title,
//     branch, or transcript, and a plain resume binds as a root.
//   - This adapter does not implement prompt/context lifecycle, compaction,
//     durable end, wrap, or subagent handling.

import { appendFileSync } from "node:fs"
import { spawn } from "node:child_process"
import { bindWithRetry, buildBindArgs, decide, isTestedVersion, parentageFromSession, resolveRigDir } from "../rig-session/core.mjs"

export default {
  id: "rig-session",
  async setup(ctx: any) {
    // The project location is not guaranteed to be attached when `setup` runs:
    // a background service started by a client was observed loading the plugin
    // with `ctx.location.directory` undefined. Prefer a later value, and fall
    // back to the process directory only as a last resort.
    const initialRoot: string = ctx?.location?.directory || process.cwd()
    const projectRoot = () => ctx?.location?.directory || initialRoot
    const version: string = ctx?.app?.version || "unknown"
    const supported = isTestedVersion(version)

    const log = (record: unknown) => {
      if (!process.env.RIG_OPENCODE_SESSION_LOG) return
      try {
        appendFileSync(
          process.env.RIG_OPENCODE_SESSION_LOG,
          JSON.stringify({ time: new Date().toISOString(), ...(record as object) }) + "\n",
        )
      } catch {
        // Logging must never turn a binding into an error.
      }
    }

    const register = ctx?.session?.hook
    if (typeof register !== "function") {
      log({ event: "no_session_hook", version, supported })
      return
    }

    // Bind each distinct native session at most once per process. Re-admission
    // of an already-bound session is a continuation that `bin/rig session bind`
    // updates idempotently, so the first admission is the only one we spawn.
    const bound = new Set<string>()

    await register.call(ctx.session, "prompt", async (event: any) => {
      const decision = decide({ sessionID: event?.sessionID, version, supported, source: "hook" })
      if (!decision.bind) {
        log({ event: "no_bind", sessionID: event?.sessionID, reason: decision.reason })
        return
      }
      if (bound.has(decision.sessionID)) return

      // The runtime reports a fork/child relation on the session record. A
      // failed lookup is not a binding failure: bind the root rather than
      // inventing a parent.
      let sessionInfo: any = null
      try {
        if (typeof ctx?.session?.get === "function") {
          sessionInfo = await ctx.session.get({ sessionID: decision.sessionID })
        }
      } catch {
        sessionInfo = null
      }
      const parentage = parentageFromSession(sessionInfo, decision.sessionID)
      const bindArgs = buildBindArgs({
        sessionID: decision.sessionID,
        parentNativeSessionId: parentage.parentNativeSessionId,
        relation: parentage.relation,
        source: "hook",
      })
      const root = projectRoot()
      const rigDir = resolveRigDir(root)
      const runBind = () =>
        new Promise<void>((resolve, reject) => {
          const child = spawn(`${root}/bin/rig`, bindArgs, {
            cwd: root,
            env: { ...process.env, RIG_ROOT: root, RIG_DIR: rigDir },
            stdio: "ignore",
          })
          child.on("error", reject)
          child.on("close", (code) => {
            if (code === 0) resolve()
            else reject(new Error(`bin/rig exited ${code}`))
          })
        })

      // A transient spawn or process failure is retried once. The ID joins
      // `bound` only after success, so a later admission is still allowed to
      // recover even if both attempts fail.
      const result = await bindWithRetry(runBind, 1)
      if (result.ok) {
        bound.add(decision.sessionID)
        log({ event: "bound", sessionID: decision.sessionID, relation: parentage.relation,
              parent: parentage.parentNativeSessionId, version, supported, attempts: result.attempts })
      } else {
        // Unconditional: a lost binding must never be silent, and must not
        // depend on an optional environment variable.
        console.error(`[rig-session] bind failed for ${decision.sessionID} ` +
                      `after ${result.attempts} attempt(s): ${String(result.error)}`)
        log({ event: "bind_error", sessionID: decision.sessionID, attempts: result.attempts,
              error: String(result.error) })
      }
    })
  },
}

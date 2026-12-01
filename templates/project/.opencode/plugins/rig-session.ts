// The Rig — OpenCode session-binding adapter (Capability 2).
//
// Runtime contract: OpenCode 2.4.2 only. This plugin binds the native OpenCode
// session identity to a Rig session record so that `bin/rig session
// resolve/list/index/archive --agent opencode` can consume it. It observes the
// session ID from the `prompt` hook (the session-admission boundary) and hands
// it to `bin/rig session bind`, which fails closed on malformed, duplicate, or
// conflicting records exactly as it does for Claude and Codex.
//
// Proven facts and limits (tests/fixtures/opencode/session-binding-contract.py):
//   - The session ID is a server-generated `ses_` slug carried by `prompt`,
//     `context`, `title`, and `execute.before` hooks — not an ambient env var.
//   - A plugin hook cannot read fork/child parentage (`ctx.session.get` omits
//     `parentID`/`fork`), so this adapter binds the observed session as a root
//     and does not fabricate lineage. Fork/child/continuation parentage remains
//     gated until a hook that exposes the source is proven, or is supplied
//     explicitly through `bin/rig session bind --parent-native-session-id ...`.
//   - This adapter does not implement prompt/context lifecycle, compaction,
//     durable end, wrap, or subagent handling.

import { appendFileSync } from "node:fs"
import { spawn } from "node:child_process"
import { resolveRigDir } from "../rig-guard/core.mjs"
import { decide, SUPPORTED_VERSION } from "../rig-session/core.mjs"

export default {
  id: "rig-session",
  async setup(ctx: any) {
    const root: string = ctx?.location?.directory || process.cwd()
    const version: string = ctx?.app?.version || "unknown"
    const supported = version === SUPPORTED_VERSION
    const rigDir = resolveRigDir(root)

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
      bound.add(decision.sessionID)

      const bindArgs = ["session", "bind", "--agent", "opencode", "--native-session-id", decision.sessionID, "--source", "hook"]
      try {
        await new Promise<void>((resolve, reject) => {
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
        log({ event: "bound", sessionID: decision.sessionID, version, supported })
      } catch (error) {
        // A failed bind is recorded but never retried into a loop.
        log({ event: "bind_error", sessionID: decision.sessionID, error: String(error) })
      }
    })
  },
}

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
//     durable end, wrap, or subagent handling. Its one `context` behaviour is
//     the resident Rig voice line: when the machine-wide `rig-vibe` state is
//     not the shipped default, one short `Rig voice:` line is appended to the
//     proven `system` text parts, once per revision change for a session (and
//     once per process when the CLI predates revision tracking). A `parentID`
//     child is skipped because it inherits the parent's line, never a second
//     one. The cast and its wording come from the canonical CLI, not this file.

import { accessSync, appendFileSync, constants } from "node:fs"
import { execFile, spawn } from "node:child_process"
import { homedir } from "node:os"
import { promisify } from "node:util"
import {
  bindWithRetry,
  buildBindArgs,
  createVibeInjector,
  decide,
  isTestedVersion,
  parentageFromSession,
  resolveRigDir,
  VIBE_TIMEOUT_MS,
} from "../rig-session/core.mjs"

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

    // Resolve the canonical machine-wide vibe CLI. The project copy wins, then
    // the Claude and Codex global roots, matching the installed layout.
    const findVibeCli = (): string | null => {
      const candidates = [
        `${projectRoot()}/bin/rig-vibe`,
        `${process.env.CLAUDE_CONFIG_DIR || `${homedir()}/.claude`}/bin/rig-vibe`,
        `${process.env.CODEX_HOME || `${homedir()}/.agents`}/bin/rig-vibe`,
      ]
      for (const candidate of candidates) {
        try {
          accessSync(candidate, constants.X_OK)
          return candidate
        } catch {
          // Try the next installed root.
        }
      }
      return null
    }

    const execFileAsync = promisify(execFile)
    // Run one CLI query under the hook bound. Any spawn failure, timeout, or
    // nonzero exit yields null, which the core treats as "no line".
    const runVibeText = async (cli: string, args: string[]): Promise<string | null> => {
      const root = projectRoot()
      try {
        const { stdout } = await execFileAsync(cli, args, {
          cwd: root,
          env: { ...process.env, RIG_ROOT: root, RIG_DIR: resolveRigDir(root) },
          timeout: VIBE_TIMEOUT_MS,
          killSignal: "SIGKILL",
          maxBuffer: 64 * 1024,
          encoding: "utf8",
        })
        return typeof stdout === "string" ? stdout : null
      } catch {
        return null
      }
    }

    const runVibe = async (): Promise<{ show: string; list: string; current?: string } | null> => {
      const cli = findVibeCli()
      if (!cli) return null
      const show = await runVibeText(cli, ["--json"])
      if (!show) return null
      const list = await runVibeText(cli, ["list", "--json"])
      if (!list) return null
      // `current` carries the revision, so a mid-session switch is noticed on
      // the next request. An older CLI without it degrades to the shipped
      // once-per-session injection rather than going silent.
      const current = await runVibeText(cli, ["current", "--json"])
      return current ? { show, list, current } : { show, list }
    }

    const getSession = typeof ctx?.session?.get === "function"
      ? (sessionID: string) => ctx.session.get({ sessionID })
      : null
    if (getSession) {
      const injectVibe = createVibeInjector({ runVibe, getSession, log })
      await register.call(ctx.session, "context", async (event: any) => {
        try {
          await injectVibe(event)
        } catch {
          // The voice line is best-effort and must never disturb the request.
        }
      })
    }

    // Bind each distinct native session at most once per process. Re-admission
    // of an already-bound session is a continuation that refreshes activity
    // timestamps through `bin/rig session touch` on every prompt admission.
    const bound = new Set<string>()
    const touchActivity = async (sessionID: string): Promise<void> => {
      const root = projectRoot()
      const rigDir = resolveRigDir(root)
      await new Promise<void>((resolve) => {
        let settled = false
        let timer: any = undefined
        const finish = () => {
          if (settled) return
          settled = true
          if (timer !== undefined) clearTimeout(timer)
          resolve()
        }
        let child: any
        try {
          child = spawn(`${root}/bin/rig`, [
            "session", "touch", "--agent", "opencode", "--native-session-id", sessionID, "--json",
          ], {
            cwd: root,
            env: { ...process.env, RIG_ROOT: root, RIG_DIR: rigDir },
            stdio: "ignore",
          })
        } catch {
          log({ event: "touch_error", sessionID })
          resolve()
          return
        }
        // Best-effort and non-blocking: a slow or failing touch never stalls
        // the prompt admission or changes its outcome.
        timer = setTimeout(() => {
          try {
            child.kill("SIGKILL")
          } catch {
            // A process that already exited needs no kill.
          }
          log({ event: "touch_timeout", sessionID })
          finish()
        }, 5000)
        child.on("error", () => {
          log({ event: "touch_error", sessionID })
          finish()
        })
        child.on("close", (code: number | null) => {
          if (code !== 0) log({ event: "touch_error", sessionID, code })
          finish()
        })
      })
    }

    await register.call(ctx.session, "prompt", async (event: any) => {
      const decision = decide({ sessionID: event?.sessionID, version, supported, source: "hook" })
      if (!decision.bind) {
        log({ event: "no_bind", sessionID: event?.sessionID, reason: decision.reason })
        return
      }
      if (bound.has(decision.sessionID)) {
        await touchActivity(decision.sessionID)
        return
      }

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
        await touchActivity(decision.sessionID)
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

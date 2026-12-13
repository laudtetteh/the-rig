// The Rig — OpenCode prompt/context and compaction observation (Cap 3 + 4),
// plus bounded one-tip delivery (#897).
//
// Runtime contract: OpenCode 2.5.0 (pinned), 2.4.2, 2.4.5, and 2.4.6 (tested). This plugin registers the prompt,
// context, and compaction session hooks plus an event subscription, normalizes
// their payloads with the pure logic in ../rig-lifecycle/core.mjs, and writes
// validated observation records (JSONL) to
// `$RIG_DIR/memory/opencode-lifecycle.jsonl` by default; the file rotates at
// 1 MiB and `RIG_OPENCODE_LIFECYCLE_LOG` overrides the location.
//
// Tip delivery rides the same `context` hook because it is the one verified
// OpenCode 2.4.2 injection path: the hook's `system` array is mutable and a
// text part appended there reaches the model request. Because that channel is
// model-facing, the part carries a relay instruction and the `💡 Rig Tip:`
// marker (`tipRelayText` in the core) so the next assistant message presents
// the tip to the person; the catalog body itself is unchanged and matches the
// Claude Code and Codex copy. At most one tip is
// collected per session per process, through the same project-local
// `.rig/contextual-tips.sh` catalog and one-tip/sentinel rules Claude Code and
// Codex use. Selection and marking are separate (#1076): the collector returns
// `{ id, text }` without spending a sentinel, and the `--mark <id>` CLI runs
// only after the part was pushed. A `parentID` child (subagent) is skipped; a
// user fork is not. The collector is a local shell call with a fixed timeout;
// it is never retried within the session and a malformed or unexpected payload
// yields no tip. No observation record is ever injected.
//
// It does not persist a Rig session record, bind session identity, or claim
// wrap/subagent/end parity.
//
// It is a separate module from the Capability 1 guard (rig-guard) so the
// pre-write enforcement adapter is unchanged. Fail-closed behavior here is
// observational: a malformed payload is reported as an error record and never
// becomes a normalized observation, but it is never thrown — a lifecycle
// observer must not abort a model run the way the guard aborts a mutation.

import { appendFileSync, mkdirSync, renameSync, statSync } from "node:fs"
import { spawn } from "node:child_process"
import { dirname } from "node:path"
import {
  isTestedVersion,
  TIP_MAX_CHARS,
  TIP_SOURCE,
  TIP_TIMEOUT_MS,
  createDeduplicator,
  createTipInjector,
  normalizeCompactionEvent,
  normalizeContext,
  normalizePromptAdmission,
  resolveLifecycleLogPath,
  resolveRigDir,
  resolveTipCatalogPath,
  shouldRotateLog,
  tipCandidate,
  tipDeliveryAllowed,
} from "../rig-lifecycle/core.mjs"

function redact(value) {
  // Keep a bounded, non-content summary of a rejected payload for diagnostics.
  try {
    if (value === null || value === undefined) return value
    if (typeof value !== "object") return typeof value === "string" ? value.slice(0, 64) : value
    if (Array.isArray(value)) return `array[${value.length}]`
    return Object.keys(value)
  } catch {
    return "unserializable"
  }
}

export default {
  id: "rig-lifecycle",
  async setup(ctx: any) {
    const version: string = ctx?.app?.version || "unknown"
    const supported = isTestedVersion(version)
    if (!supported) return
    if (typeof ctx?.session?.hook !== "function") return
    if (typeof ctx?.event?.subscribe !== "function") return

    // `location.directory` can be absent when a background service loads the
    // plugin; prefer a later value, then fall back to the process directory.
    const initialRoot: string = ctx?.location?.directory || process.cwd()
    const logPath = () => resolveLifecycleLogPath(
      resolveRigDir(ctx?.location?.directory || initialRoot),
      process.env.RIG_OPENCODE_LIFECYCLE_LOG,
    )

    const log = (record: unknown) => {
      try {
        const file = logPath()
        mkdirSync(dirname(file), { recursive: true })
        try {
          if (shouldRotateLog(statSync(file).size)) renameSync(file, file + ".1")
        } catch (error: any) {
          // A missing file is the normal first-write path; any other stat
          // failure is still not a reason to disturb the session.
          if (error?.code !== "ENOENT") return
        }
        appendFileSync(file, JSON.stringify({ time: new Date().toISOString(), ...(record as object) }) + "\n")
      } catch {
        // Logging must never disturb the session.
      }
    }
    const dedupe = createDeduplicator()

    // Run the unchanged project-local catalog with a fixed timeout. Selection
    // is separate from marking (#1076): this returns `{ id, text }` and never
    // writes a sentinel, so a failed push cannot consume the tip's cooldown.
    const collectTip = (root: string, rigDir: string) =>
      new Promise<{ id: string; text: string } | null>((resolve) => {
        const script = resolveTipCatalogPath(rigDir)
        try {
          if (!statSync(script).isFile()) return resolve(null)
        } catch {
          return resolve(null)
        }
        let settled = false
        const finish = (value: { id: string; text: string } | null) => {
          if (settled) return
          settled = true
          resolve(value)
        }
        let child: any
        try {
          child = spawn(
            "bash",
            ["-c", 'source "$1" 2>/dev/null || exit 0; select_contextual_tip', "rig-tips", script],
            {
              cwd: root,
              env: {
                ...process.env,
                REPO: root,
                RIG_DIR: rigDir,
                RIG_AGENT: "opencode",
                RIG_TIP_SOURCE: TIP_SOURCE,
              },
              stdio: ["ignore", "pipe", "ignore"],
              // A new process group lets the timeout kill the collector and any
              // git/grep/find child it spawned, not just the shell.
              detached: process.platform !== "win32",
            },
          )
        } catch {
          return finish(null)
        }
        const timer = setTimeout(() => {
          try {
            if (process.platform !== "win32" && child.pid) {
              process.kill(-child.pid, "SIGKILL")
            } else {
              child.kill("SIGKILL")
            }
          } catch {
            // A process that already exited needs no kill.
          }
          finish(null)
        }, TIP_TIMEOUT_MS)
        let out = ""
        child.stdout?.on("data", (chunk: any) => {
          if (out.length < TIP_MAX_CHARS * 2) out += String(chunk)
        })
        child.on("error", () => {
          clearTimeout(timer)
          finish(null)
        })
        child.on("close", (code: number | null) => {
          clearTimeout(timer)
          finish(code === 0 ? tipCandidate(out) : null)
        })
      })

    // Mark a delivered tip through the catalog CLI. This runs only after the
    // copy reached `system`; a failure is reported as a log record and the
    // sentinel stays unspent for a later session.
    const markTip = (root: string, rigDir: string, id: string) =>
      new Promise<boolean>((resolve) => {
        let settled = false
        const finish = (value: boolean) => {
          if (settled) return
          settled = true
          resolve(value)
        }
        let child: any
        try {
          child = spawn(
            "bash",
            [resolveTipCatalogPath(rigDir), "--mark", id],
            {
              cwd: root,
              env: { ...process.env, REPO: root, RIG_DIR: rigDir, RIG_AGENT: "opencode" },
              stdio: ["ignore", "ignore", "ignore"],
              detached: process.platform !== "win32",
            },
          )
        } catch {
          return finish(false)
        }
        const timer = setTimeout(() => {
          try {
            if (process.platform !== "win32" && child.pid) {
              process.kill(-child.pid, "SIGKILL")
            } else {
              child.kill("SIGKILL")
            }
          } catch {
            // A process that already exited needs no kill.
          }
          finish(false)
        }, TIP_TIMEOUT_MS)
        child.on("error", () => {
          clearTimeout(timer)
          finish(false)
        })
        child.on("close", (code: number | null) => {
          clearTimeout(timer)
          finish(code === 0)
        })
      })

    // One bounded tip attempt per native session per process, through the
    // shared catalog. An absent, failing, or unresponsive `session.get` fails
    // closed: an unproven identity is not a user session.
    const injectTip = createTipInjector({
      getSession: typeof ctx?.session?.get === "function"
        ? (sessionID: string) => ctx.session.get({ sessionID })
        : undefined,
      collect: () => {
        const root: string = ctx?.location?.directory || initialRoot
        return collectTip(root, resolveRigDir(root))
      },
      mark: (id: string) => {
        const root: string = ctx?.location?.directory || initialRoot
        return markTip(root, resolveRigDir(root), id)
      },
      log,
    })

    await ctx.session.hook("prompt", (event: any) => {
      const result = normalizePromptAdmission(event, version)
      if (!result.ok) {
        log({ kind: "error", reason: result.reason, shape: redact(event) })
        return
      }
      if (!dedupe.isNew(result.key)) return
      log(result.record)
    })

    await ctx.session.hook("context", async (event: any) => {
      const result = normalizeContext(event, version)
      if (!result.ok) {
        log({ kind: "error", reason: result.reason })
        return
      }
      log(result.record)
      if (tipDeliveryAllowed(version)) {
        try {
          await injectTip(event)
        } catch {
          // Tip delivery is best-effort and must never abort the model run.
        }
      }
    })

    await ctx.session.hook("compaction", (event: any) => {
      // The compaction hook receives the same context-shaped payload as the
      // context hook. Normalize it as a context snapshot marked for compaction
      // so a consumer can distinguish the observation point, but rely on the
      // durable `session.compaction.*` events for the authoritative record.
      const result = normalizeContext(event, version)
      if (!result.ok) {
        log({ kind: "error", reason: result.reason })
        return
      }
      log({ ...result.record, kind: "compaction.context" })
    })

    const controller = new AbortController()
    void (async () => {
      try {
        for await (const event of ctx.event.subscribe({ signal: controller.signal })) {
          if (typeof event?.type !== "string" || !event.type.startsWith("session.compaction.")) continue
          const result = normalizeCompactionEvent(event, version)
          if (!result.ok) {
            log({ kind: "error", reason: result.reason, type: event?.type, shape: redact(event?.data) })
            continue
          }
          if (!dedupe.isNew(result.key)) continue
          log(result.record)
        }
      } catch {
        // A closed or errored subscription is not an observation failure.
      }
    })()

    return () => controller.abort()
  },
}

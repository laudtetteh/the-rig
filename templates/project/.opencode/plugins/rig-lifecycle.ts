// The Rig — OpenCode prompt/context and compaction observation (Cap 3 + 4),
// plus bounded one-tip delivery (#897).
//
// Runtime contract: OpenCode 2.4.2 only. This plugin registers the prompt,
// context, and compaction session hooks plus an event subscription, normalizes
// their payloads with the pure logic in ../rig-lifecycle/core.mjs, and writes
// validated observation records (JSONL) to
// `$RIG_DIR/memory/opencode-lifecycle.jsonl` by default; the file rotates at
// 1 MiB and `RIG_OPENCODE_LIFECYCLE_LOG` overrides the location.
//
// Tip delivery rides the same `context` hook because it is the one verified
// OpenCode 2.4.2 injection path: the hook's `system` array is mutable and a
// text part appended there reaches the model request. At most one tip is
// collected per session per process, through the same project-local
// `.rig/contextual-tips.sh` catalog and one-tip/sentinel rules Claude Code and
// Codex use. The collector is a local shell call with a fixed timeout; it is
// never retried within the session and a malformed or unexpected payload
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
  SUPPORTED_VERSION,
  TIP_MAX_CHARS,
  TIP_SOURCE,
  TIP_TIMEOUT_MS,
  createDeduplicator,
  isDerivedSession,
  normalizeCompactionEvent,
  normalizeContext,
  normalizePromptAdmission,
  resolveLifecycleLogPath,
  resolveRigDir,
  resolveTipCatalogPath,
  selectTipContext,
  shouldRotateLog,
  tipFromOutput,
  tipInjectionPart,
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
    const supported = version === SUPPORTED_VERSION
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

    // One tip attempt per native session per process. The attempt is recorded
    // before the work runs, so a slow or failing collector is never retried on
    // a later model step of the same session. Cross-process suppression is the
    // catalog's own sentinel file, exactly as for Claude Code and Codex.
    const tipAttempted = new Set<string>()

    // Run the unchanged project-local catalog with a fixed timeout. Resolves to
    // validated catalog copy or null; it never rejects and never writes to the
    // session's stdout/stderr.
    const collectTip = (root: string, rigDir: string) =>
      new Promise<string | null>((resolve) => {
        const script = resolveTipCatalogPath(rigDir)
        try {
          if (!statSync(script).isFile()) return resolve(null)
        } catch {
          return resolve(null)
        }
        let settled = false
        const finish = (value: string | null) => {
          if (settled) return
          settled = true
          resolve(value)
        }
        let child: any
        try {
          child = spawn(
            "bash",
            ["-c", 'source "$1" 2>/dev/null || exit 0; collect_contextual_tip', "rig-tips", script],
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
            },
          )
        } catch {
          return finish(null)
        }
        const timer = setTimeout(() => {
          try {
            child.kill("SIGKILL")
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
          finish(code === 0 ? tipFromOutput(out) : null)
        })
      })

    // Inject at most one tip for this session. Every failure path is silent:
    // a tip is a discovery aid, never a reason to disturb the run.
    const maybeInjectTip = async (event: any) => {
      const target = selectTipContext(event)
      if (!target.ok) return
      if (tipAttempted.has(target.sessionID)) return
      tipAttempted.add(target.sessionID)

      // A subagent child or fork is not a user session; no tip belongs there.
      let info: any = null
      try {
        if (typeof ctx?.session?.get === "function") {
          info = await ctx.session.get({ sessionID: target.sessionID })
        }
      } catch {
        info = null
      }
      if (isDerivedSession(info)) return

      const root: string = ctx?.location?.directory || initialRoot
      const rigDir = resolveRigDir(root)
      const tip = await collectTip(root, rigDir)
      if (!tip) return

      // `selectTipContext` proved every existing part is a text part; appending
      // the same shape is the mutation the fixture verified.
      event.system.push(tipInjectionPart(tip))
      log({ kind: "tip.injected", sessionID: target.sessionID, chars: tip.length })
    }

    await ctx.session.hook("prompt", (event: any) => {
      const result = normalizePromptAdmission(event)
      if (!result.ok) {
        log({ kind: "error", reason: result.reason, shape: redact(event) })
        return
      }
      if (!dedupe.isNew(result.key)) return
      log(result.record)
    })

    await ctx.session.hook("context", async (event: any) => {
      const result = normalizeContext(event)
      if (!result.ok) {
        log({ kind: "error", reason: result.reason })
        return
      }
      log(result.record)
      try {
        await maybeInjectTip(event)
      } catch {
        // Tip delivery is best-effort and must never abort the model run.
      }
    })

    await ctx.session.hook("compaction", (event: any) => {
      // The compaction hook receives the same context-shaped payload as the
      // context hook. Normalize it as a context snapshot marked for compaction
      // so a consumer can distinguish the observation point, but rely on the
      // durable `session.compaction.*` events for the authoritative record.
      const result = normalizeContext(event)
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
          const result = normalizeCompactionEvent(event)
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

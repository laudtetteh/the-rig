// The Rig — OpenCode prompt/context and compaction observation (Cap 3 + 4).
//
// Runtime contract: OpenCode 2.4.2 only. This plugin registers the prompt,
// context, and compaction session hooks plus an event subscription, normalizes
// their payloads with the pure logic in ../rig-lifecycle/core.mjs, and writes
// validated observation records to `RIG_OPENCODE_LIFECYCLE_LOG` (JSONL) when
// that variable is set. It does not persist a Rig session record, bind session
// identity, or claim wrap/subagent/end parity.
//
// It is a separate module from the Capability 1 guard (rig-guard) so the
// pre-write enforcement adapter is unchanged. Fail-closed behavior here is
// observational: a malformed payload is reported as an error record and never
// becomes a normalized observation, but it is never thrown — a lifecycle
// observer must not abort a model run the way the guard aborts a mutation.

import { appendFileSync } from "node:fs"
import {
  SUPPORTED_VERSION,
  createDeduplicator,
  normalizeCompactionEvent,
  normalizeContext,
  normalizePromptAdmission,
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

    const log = (record: unknown) => {
      const file = process.env.RIG_OPENCODE_LIFECYCLE_LOG
      if (!file) return
      try {
        appendFileSync(file, JSON.stringify(record) + "\n")
      } catch {
        // Logging must never disturb the session.
      }
    }
    const dedupe = createDeduplicator()

    await ctx.session.hook("prompt", (event: any) => {
      const result = normalizePromptAdmission(event)
      if (!result.ok) {
        log({ kind: "error", reason: result.reason, shape: redact(event) })
        return
      }
      if (!dedupe.isNew(result.key)) return
      log(result.record)
    })

    await ctx.session.hook("context", (event: any) => {
      const result = normalizeContext(event)
      if (!result.ok) {
        log({ kind: "error", reason: result.reason })
        return
      }
      log(result.record)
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

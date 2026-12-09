// The Rig — OpenCode pre-write enforcement (Capability 1).
//
// Runtime contract: OpenCode 2.5.0 (pinned), 2.4.2, 2.4.5, and 2.4.6 (tested). This plugin registers a single
// `execute.before` hook and throws when a mutation targets a Rig-protected
// path. It does not implement, imply, or advertise lifecycle events, session
// binding, compaction, wrap, subagents, global delivery, or protected-path
// parity beyond the paths it actually inspects. The pure decision logic lives
// in ../rig-guard/core.mjs so it can be unit-tested without OpenCode.

import { appendFileSync } from "node:fs"
import { decide, isTestedVersion, loadRules, resolveRigDir } from "../rig-guard/core.mjs"

export default {
  id: "rig-guard",
  async setup(ctx: any) {
    const root: string = ctx?.location?.directory || process.cwd()
    const version: string = ctx?.app?.version || "unknown"
    const supported = isTestedVersion(version)
    const rigDir = resolveRigDir(root)
    const rules = loadRules({ root, rigDir })

    const register = ctx?.tool?.hook
    if (typeof register !== "function") return

    await register.call(ctx.tool, "execute.before", async (event: any) => {
      const result = decide({ event, root, rigDir, rules, cwd: root, version, supported })
      if (!result.deny) return

      if (process.env.RIG_OPENCODE_GUARD_LOG) {
        try {
          appendFileSync(
            process.env.RIG_OPENCODE_GUARD_LOG,
            JSON.stringify({
              time: new Date().toISOString(),
              version,
              supported,
              tool: event?.tool,
              reason: result.reason,
            }) + "\n",
          )
        } catch {
          // Logging must never turn a denial into an allow.
        }
      }
      throw new Error(`RIG_PROTECTED_PATH_DENIED: ${result.reason}`)
    })
  },
}

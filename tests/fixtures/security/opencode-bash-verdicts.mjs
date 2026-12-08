// Run a list of shell commands through the shipped OpenCode guard core.
//
// Input: a JSON document on stdin with { root, rigDir, commands: [...] }.
// Output: JSON on stdout { verdicts: ["allow"|"deny", ...], reasons: [...] }.
// The same decision path the runtime `execute.before` hook uses is exercised:
// loadRules -> decide({ tool: "shell" }).
import { readFileSync } from "node:fs"
import path from "node:path"
import { pathToFileURL } from "node:url"

const request = JSON.parse(readFileSync(0, "utf8"))
const corePath = process.argv[2]
if (!corePath) {
  console.error("usage: node opencode-bash-verdicts.mjs <core.mjs>")
  process.exit(64)
}
const core = await import(pathToFileURL(corePath).href)
const root = request.root
const rigDir = request.rigDir || core.resolveRigDir(root)
const rules = core.loadRules({ root, rigDir })
const verdicts = []
const reasons = []
for (const command of request.commands) {
  const result = core.decide({
    event: { tool: "shell", input: { command, workdir: root } },
    root,
    rigDir,
    rules,
    cwd: root,
    version: "2.4.5",
    supported: true,
  })
  verdicts.push(result.deny ? "deny" : "allow")
  reasons.push(result.reason || "")
}
process.stdout.write(JSON.stringify({ verdicts, reasons }) + "\n")

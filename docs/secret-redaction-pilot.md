# Secret-redaction pilot (Claude Code only, opt-in, stateless)

`templates/project/.claude/hooks/redact-secrets.sh` is a Claude Code
`PostToolUse` hook that masks secret-shaped tokens in tool output before the
model sees it, using `hookSpecificOutput.updatedToolOutput`.

It is a **pilot**, not a security boundary:

- **Claude Code only.** No Codex or OpenCode parity is claimed.
- **Opt-in and disabled by default.** Set `RIG_TOOL_OUTPUT_REDACT=1` in the
  environment that launches Claude Code to enable it.
- **Stateless and irreversible.** Matches become `[REDACTED]` or
  `[REDACTED PRIVATE KEY]`. There is no secret map, no placeholder IDs, and no
  rehydration. Stateful placeholder/rehydration is a separate T3 design.
- **Best-effort pattern masking.** It is not complete secret detection.

## Enable it

The hook is installed with the project layer and wired in
`.claude/settings.json`, but it exits immediately with no output unless
`RIG_TOOL_OUTPUT_REDACT` is `1` (also accepts `true` or `on`). Any other or
unset value leaves tool output untouched.

```bash
export RIG_TOOL_OUTPUT_REDACT=1
claude
```

Enabling it only for one machine or user session is also possible through the
`env` map in Claude Code user settings or `.claude/settings.local.json`
(`{"env": {"RIG_TOOL_OUTPUT_REDACT": "1"}}`); do not edit the Rig-owned
`.claude/settings.json` for opt-in, because upgrades refresh that file.

## What it does

When enabled, the hook reads the `PostToolUse` payload on stdin (maximum
1 MiB), walks string values in `tool_response`, and returns the transformed
response in `hookSpecificOutput.updatedToolOutput`:

- It uses `updatedToolOutput`, which Claude Code 2.1.354 accepts for all tools
  including MCP. It does not use the legacy MCP-only `updatedMCPToolOutput`.
- Bash and MCP response shapes are preserved: object keys, value types, list
  lengths and order, booleans, numbers, and nulls are unchanged. Only string
  values are rewritten.
- Image/binary fields (`type: "image"`, `type: "base64"`,
  `type: "input_image"` data fields, and `data:` URLs) are not scanned.
- No files, logs, or Rig memory state are written. The hook never prints the
  payload, tool input, tool response, or matched secret values to stdout or
  stderr.
- The hook entry in `.claude/settings.json` has a 5-second timeout and sits in
  its own `PostToolUse` matcher group beside the existing `post-tool.sh` entry.
  `post-tool.sh` does not rewrite tool output; `redact-secrets.sh` is the only
  output-rewriting `PostToolUse` hook, so there is no second rewrite race on
  the same matcher.

### Patterns

The baseline set matches `/rig-capture`'s summary redaction, plus full PEM
private-key blocks:

- GitHub tokens: `gh[pousr]_...`, `github_pat_...`
- OpenAI/Anthropic-style keys: `sk-...`
- Slack tokens: `xox[baprs]-...`
- AWS access keys: `AKIA...`
- Google API keys: `AIza...`
- `Bearer` credentials
- PEM private-key blocks and headers (`BEGIN`/`END` markers and key bodies)
- `api_key`, `api-key`, `token`, `secret`, `password`, or `passwd`
  assignments of 8+ characters, keeping the key and `:`/`=` separator; JSON
  object fields under those key names (for example `"access_token"`) are also
  masked when their string value is at least 8 characters

## Fail-visible "not redacted"

The hook fails open but visibly. If redaction cannot be attempted or applied,
the original tool output is left unchanged and the hook emits a `PostToolUse`
`additionalContext` warning containing **not redacted** and a short reason. The
warning never includes the payload or a secret value. Covered cases:

- input over 1 MiB;
- malformed JSON or invalid UTF-8;
- a payload with no `tool_response`;
- `python3` unavailable;
- nesting deeper than the bound or an internal hook error.

Claude Code can also reject an `updatedToolOutput` that does not match a
tool's expected output shape and fall back to the original output, and the
hook's timeout stops a slow hook. Those provider-side failures are not
observable to the hook; do not treat a missing warning as proof that the
output was masked.

## Limits and threat model

- **The tool already ran.** Redaction runs after the tool call. It cannot undo
  side effects, stop a command, prevent network egress, or remove the original
  bytes from Claude Code/provider logs, telemetry, transcripts, shell history,
  or files the tool wrote. The original may persist in those places.
- **Not a guarantee for model context.** It masks known patterns only. It
  misses secrets split across lines, encoded, compressed, obfuscated, loaded
  from arbitrary environment variables or files, embedded in images/binary
  data, or shaped unlike the patterns above. It also cannot redact tool input,
  tool names, or previously delivered messages.
- **False positives are possible.** Assignment and token patterns can mask
  ordinary code or prose; review redacted output before relying on it.
- **Irreversible.** `[REDACTED]` cannot be restored by the model or the hook.
  Do not build workflows that depend on recovering the masked value from tool
  output.
- **Not a prompt-injection defense.** It does not authenticate or sanitize
  tool output; permissions, hooks, and sandboxing remain the enforcement
  layers documented in `docs/how-it-works.md`.
- **Provider scope.** Codex 0.180.0 has no `updatedToolOutput` (its hook schema
  has an MCP-only `updatedMCPToolOutput`, which is not equivalent and is not
  wired to redaction). OpenCode's tool-output rewrite behavior is unprobed.
  `/rig-capture` still redacts only its bounded summary; its full log keeps
  original bytes by design.

## Tests

Focused coverage lives in `tests/test_redact_secrets_hook.bats`: opt-in
default-off behavior, pattern hits and misses, Bash/MCP shape preservation,
private-key and assignment masking, fail-visible oversized/malformed/missing
payloads, no raw secret in output or session logs, installation wiring, and
the single output-rewriting `PostToolUse` hook invariant.

## Revalidation (2026-12-26, 392eeee6)

Checked at pickup on base `392eeee68a551301f3d3c8f14618646fb4e7b77b`:

- Installed `claude --version` is `2.1.354 (Claude Code)`; its binary contains
  `updatedToolOutput` and "Replaces the tool output before it is sent to the
  model" / "Prefer updatedToolOutput, which works for all tools".
- `templates/project/.claude/settings.json` had one `PostToolUse` matcher
  (`.*`) running only `post-tool.sh`; no redaction hook or `updatedToolOutput`
  wiring existed in templates or tests.
- `/rig-capture` docs (`rig-capture.md`) and `templates/project/bin/rig-capture`
  state secret-shaped tokens are redacted in the summary only, while the full
  log keeps original bytes.
- Installed `codex-cli 0.180.0` binary has no `updatedToolOutput`
  (`updatedMCPToolOutput` appears only as an MCP-only hook wire field), so
  Codex replacement is not equivalent. OpenCode `v2.4.2` remains unprobed for
  tool-output rewriting.
- Issue/PR/commit/tests/decisions search found no existing runtime redaction
  hook: #1207 is the open pilot issue; merged capture work (#993/#996) only
  bounds `/rig-capture`; no `redact-secrets.sh` or `updatedToolOutput` test
  exists elsewhere. Valid and not covered.

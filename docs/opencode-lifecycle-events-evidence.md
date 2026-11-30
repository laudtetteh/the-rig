# OpenCode V2 lifecycle event probe

**Issue:** [#752](https://github.com/laudtetteh/the-rig/issues/752)
**Reviewed:** 2026-11-30
**Runtime:** local OpenCode V2 `2.4.2`, SHA-256 `7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649`
**Mode:** `--standalone run --auto` with disposable HOME, XDG roots, project, and loopback mock provider; no real credentials.

The [fixture](../tests/fixtures/opencode/lifecycle-events-contract.py) derives an isolated single-turn case from the existing [plugin contract](../tests/fixtures/opencode/plugin-contract.sh), rejects a binary with a different hash, and deletes its temporary roots and mock process on exit. The [opt-in Bats case](../tests/test_opencode_lifecycle_events_contract.bats) checks native session identity and event sequence. The local pinned probe ran twice; both exited successfully. Its output stores field names and test IDs, not prompt content or credentials.

## Observed in this mode

| Surface | Exact observation | Limit |
|---|---|---|
| Prompt admission hook | `ctx.session.hook("prompt")` ran with `sessionID`, `messageID`, `prompt`, and `delivery` keys. | One admission; no concurrent or retried prompt test. |
| Model context hook | `ctx.session.hook("context")` ran twice for the same native `ses_` ID, with `agent`, `model`, `messages`, `system`, `tools`, and `options` keys. | A second context call does not establish compaction. |
| Permission evaluation hook | `ctx.permission.hook("evaluate")` ran with `action`, `resources`, `effect`, `source`, `agent`, and the same `sessionID`. | The fixture observed a failed shell tool call; it did not prove allow/ask/deny enforcement or a permission prompt. |
| Event subscription | The project plugin received `session.execution.started` and `session.execution.succeeded`, both with `data.sessionID` and a `durable` aggregate ID matching the prompt hook's native ID. In the second run their sequences were 2 and 21. | The events mark an execution turn. They do not say that the session can no longer continue. |
| Intermediate events | `session.inbox.enqueued`, `session.inbox.delivered`, `session.step.started`, `session.step.ended`, `session.tool.failed`, and text events appeared in the subscribed stream. | Only the observed stream was inspected; no replay or total-order guarantee was tested. |

The successful execution event followed two model requests and the CLI returned zero. No `session.ended` event was observed in either bounded run. **Do not turn execution success, CLI exit, or absence from an active-session list into a Rig wrap/end obligation.** A separate #752 session-identity lane must be reviewed before relying on post-turn continuation behavior.

The plugin registered `compaction` and `retry` hooks, but neither fired in this normal turn. Prompt concurrency/retry, provider retry policy, compaction payload, explicit durable end, TUI behavior, background-server behavior, and cross-process event replay remain unverified. Lifecycle installation and protected-path parity stay capability-gated.

The [official V2 server plugin documentation](https://opencode.ai/docs/build/plugins/server) describes prompt, context, compaction, retry, permission, and event APIs. Its prompt-admission section says concurrent submissions may run hooks more than once; these docs informed the fixture but do not replace exact-version observations.

Run the bounded probe with:

```bash
OPENCODE_LIFECYCLE_LIVE=1 OPENCODE_BIN=/path/to/pinned/opencode \
  bats tests/test_opencode_lifecycle_events_contract.bats
```

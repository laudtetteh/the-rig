# OpenCode V2.4.2 lifecycle evidence for #752

**Status:** Bounded runtime observation; no lifecycle adapter or parity claim.

> **Later evidence (#785, 2026-12-01):** the subagent-control and cross-process
> fan-out limits recorded below were subsequently probed and resolved. A real
> subagent is created and executed, and `ctx.session.wait`/`prompt`/`interrupt`
> control it; two processes receive an identical duplicate-free durable stream
> with no history replay. See the [runtime contract](opencode-runtime-contract.md).
> This document remains the record of what the #752 fixture itself observed.

**Observed:** 2026-11-29 on Darwin x86_64.

**Runtime:** `opencode v2.4.2`, executable SHA-256 `7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649`.

**Fixture:** [`tests/fixtures/opencode/lifecycle-events.py`](../tests/fixtures/opencode/lifecycle-events.py).

## Scope and isolation

The fixture created a disposable Git project and HOME/XDG roots, launched one foreground OpenCode API server on loopback, and served an OpenAI-compatible mock model on loopback. It also ran one `opencode --standalone run --auto --session <root-id> --model local/coder --format json` continuation against the same isolated storage. The child environment supplied only fixture configuration and a fake local API key. The fixture checked OpenCode's reported data/config/cache/state/log/database paths against the canonical temporary HOME, terminated its server and mock, and removed the temporary root. The pre-existing machine service was not touched.

The first attempt reached the post-probe path check but produced no result because the harness compared a canonical `/private/var/...` path with a lexical `/var/...` path. Closing the SSE reader also raised a reader-thread exception. Both harness faults were corrected before the single successful rerun. Only the successful result supports the observations below.

## Observed

| Boundary | Exact observation | What it establishes |
|---|---|---|
| Root creation | `POST /api/session` returned a native `ses_` ID and null `parentID`. | API-created root identity. |
| Child creation | `POST /api/session` with `parentID=<root>` returned a distinct native `ses_` ID with the same `parentID`. | API-created child lineage, not an executing subagent. |
| Successful continuation | Standalone CLI run exited 0; the mock received one model request containing the control marker; the requested root session persisted that marker and four messages. | The exact `--session` argument bound this successful model-backed turn to the requested native root in this mode. |
| Fork | `POST /api/session/<root>/fork` returned HTTP 200, a distinct native `ses_` ID, and `fork.sessionID=<root>`. | Native fork source identity after persisted history. |
| Foreground API event stream | `session.created` named the root and child; `session.forked` named the fork. These events carried event IDs and durable aggregate metadata (root/child creation sequence 0, fork sequence 0). | The subscribed foreground server published these exact identity events. |
| Active query | `GET /api/session/active` returned HTTP 200 and did not contain the root after the standalone run. | The root was not active at query time. |

The foreground server stream did not capture events from the separate standalone CLI process. That is a fixture boundary, not evidence that the CLI emits no turn events. The stream also showed a `session.inbox.enqueued` event for the fork; this fixture did not trace its full causal or retry semantics.

## Still gated

- A durable, provider-native end signal distinct from idle, TUI exit, process exit, and background-service state. No observed event in this bounded stream proves such a signal. An absent end event in this window does not prove none exists elsewhere.
- Event replay, total order across processes, delivery after restart, and retry/idempotency semantics. Sequence metadata on three events is insufficient to establish those guarantees.
- Provider-native compaction boundaries and context payloads.
- Actual subagent creation/execution and native parent-child lineage during that execution. The tested child was explicitly API-created.
- Session identity for resumed TUI/background-service modes or versions other than the pinned V2.4.2 binary.
- Any protected-path or commit-policy enforcement; the separate mutation fixture covers only its own calls.

Consequently, #752 can use the verified root, successful standalone continuation, API child, and fork identities as inputs for a future adapter design. Rig doctor and documentation must continue to report session lifecycle, end/wrap, retry, compaction, and subagent support as unavailable until their own fixtures pass. In particular, an inactive-session query must never set a wrap obligation.

## Reproduction and validation

Run only against the pinned binary and in an available live-fixture slot:

```bash
OPENCODE_LIFECYCLE_LIVE=1 OPENCODE_BIN=/path/to/pinned/opencode \
  bats tests/test_opencode_lifecycle_events.bats
```

The default Bats run checks version/hash rejection and skips the live probe. The successful manual probe passed the locally installed, hash-pinned binary to `python3 tests/fixtures/opencode/lifecycle-events.py`. Python compilation, the focused default Bats file, shard-weight JSON parsing, and `git diff --check` passed. No broad local Bats suite was run.

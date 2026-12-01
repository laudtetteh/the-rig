# OpenCode runtime contract

**Status:** OpenCode V2 `2.4.2` supports the bounded project delivery tier in v1.31.0 and the project-scoped pre-write adapter for #752. #785 proves plugin-level subagent control and the cross-process event-delivery boundary. V1 `1.18.10`, other versions, and unverified modes remain unsupported.

**Status:** OpenCode V2 `2.4.2` supports the bounded project delivery tier in v1.31.0, the project-scoped Capability 1 pre-write adapter, native session binding with runtime-reported fork/child parentage, and observation-only lifecycle adapters for #752/#785. V1 `1.18.10`, other versions, and unverified modes remain unsupported.

**Reviewed:** 2026-12-01
**Fixture:** [`tests/fixtures/opencode/`](../tests/fixtures/opencode/)
**Runtime tests:** [`tests/test_opencode_runtime_contract.bats`](../tests/test_opencode_runtime_contract.bats), [`tests/test_opencode_invocation_contract.bats`](../tests/test_opencode_invocation_contract.bats), [`tests/test_opencode_identity_end.bats`](../tests/test_opencode_identity_end.bats)

**Reviewed:** 2026-12-01
**Fixture:** [`tests/fixtures/opencode/`](../tests/fixtures/opencode/)
**Runtime tests:** [`tests/test_opencode_runtime_contract.bats`](../tests/test_opencode_runtime_contract.bats), [`tests/test_opencode_invocation_contract.bats`](../tests/test_opencode_invocation_contract.bats), [`tests/test_opencode_permissions.bats`](../tests/test_opencode_permissions.bats), [`tests/test_opencode_delivery_breadth.bats`](../tests/test_opencode_delivery_breadth.bats)

## Decision

Track OpenCode V1 `1.18.10` and V2 `2.4.2` as separate runtime contracts. V1 project command and skill discovery is reproduced, but instruction loading and command execution remain unknown; V1 is unsupported. V2 has a project-only delivery tier: the installer selects and maintains generated project commands and skills for the exact `2.4.2` version. The isolated fixture proves root/nested project instruction loading in `--standalone run`, project command invocation through the session API, and experimental skill activation through its API. It does not prove model execution or TUI behavior for delivered Rig workflows. Selected plugin interception and native session identity observations are research evidence. Four project-scoped adapters are installed for the exact `2.4.2` runtime: `rig-guard` for pre-write enforcement, `rig-session` for native session binding, `rig-lifecycle` for prompt/context and compaction observation, and `rig-observer` for durable end and subagent lineage. The observer applies no wrap obligation and no subagent control policy. Command-list and skill-list endpoints do not expose the project definitions exercised by the invocation fixture.

Track OpenCode V1 `1.18.10` and V2 `2.4.2` as separate runtime contracts. V1 project command and skill discovery is reproduced, but instruction loading and command execution remain unknown; V1 is unsupported. V2 has a project-only delivery tier: the installer selects and maintains generated project commands and skills for the exact `2.4.2` version. The isolated fixture proves root/nested project instruction loading in `--standalone run`, project command invocation through the session API, and experimental skill activation through its API. It does not prove model execution or TUI behavior for delivered Rig workflows. Selected plugin interception and native session identity observations are research evidence. Four project-scoped adapters are installed for the exact `2.4.2` runtime: `rig-guard` for Capability 1 pre-write enforcement, `rig-session` for Capability 2 native session binding (root plus runtime-reported fork/child parentage), `rig-lifecycle` for prompt/context and compaction observation, and `rig-observer` for durable end and subagent-lineage observation. None of them runs a wrap obligation or controls a subagent. Command-list and skill-list endpoints do not expose the project definitions exercised by the invocation fixture.

Do not infer behavior across the V1/V2 boundary. The official migration guide documents distinct configuration and plugin contracts, and the official plugin migration guide warns that V1 plugins do not automatically run on V2. Documentation is a lead for fixture design; it is not runtime evidence for either pinned version.

## Reproduced evidence

Both candidates were exercised on **Darwin 24.4.0 x86_64** with temporary `HOME`, XDG config/data/cache/state roots, and fresh project fixtures. The probes supplied no real provider credentials and isolated per-user OpenCode configuration; they did not audit machine-wide configuration sources. V2 plugin/discovery probes used a loopback mock provider. The initial session probe attempted a continuation without credentials and recorded a model-unavailable result; the later isolated [lifecycle probe](opencode-lifecycle-evidence.md) used a loopback mock model and verified a successful standalone continuation of a native root session.

| Candidate | Mode | Directly observed | Not established |
|---|---|---|---|
| V1 `1.18.10` | Default CLI mode; temporary HOME/XDG roots | Exact version; `debug config` exposes `.opencode/command/rig-probe.md` as `command.rig-probe`; `debug skill` lists `.opencode/skills/rig-probe/SKILL.md`. | `AGENTS.md`/`CLAUDE.md` loading and precedence; command invocation/reload/collisions; permissions and shell-block behavior; MCP non-interference; sessions and lifecycle. |
| V2 `2.4.2` | Background service and `--standalone`; foreground loopback API; TUI through a PTY; temporary HOME/XDG roots | Exact version and binary SHA-256 `7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649`; API config sources include project `opencode.jsonc` and `.opencode`; JSONC parsing; flat, nested, and JSONC commands invoked through the session command API with rendered template and arguments persisted; unknown command returned 404 with no prompt; skill bodies loaded from `.opencode`, `.agents`, and `.claude` roots through the experimental skill API; root/nested `AGENTS.md` loaded once each with same-directory `CLAUDE.md` suppressed, and default `CLAUDE.md` fallback loaded once each when AGENTS files were absent, in exact standalone runs; selected plugin `execute.before` denials; session create/child/fork fields, `session.created` identity, and successful model-backed continuation of a native root in a standalone loopback-mock run; direct-call `deny`, non-interactive `ask`, absolute external-path rules, and config reload; a global config root with global commands, skills, plugins, and `AGENTS.md`; TUI plugin hooks and native `ses_` identity. | Project command/skill list endpoints showed only built-ins despite fixture definitions; no TUI instruction loading, TUI command/skill registration, or model execution of installed Rig workflows; one shell-block write was observed despite declared deny, but general shell-block permission/enforcement behavior remains unproven; skill activation API is experimental; global installation and global instruction precedence are unimplemented; complete mutation-target interception and shell parsing; actual subagent identity; durable end, replay/order/retry, compaction, and MCP non-interference. |

V2 project configuration discovery is verified through the exact 2.4.2 API: both canonical and lexical project paths list the fixture's `opencode.jsonc` and `.opencode` sources. The command and skill list endpoints show only built-ins despite fixture definitions, so those lists are not reliable project-discovery checks for this version. A separate exact-version invocation fixture proves flat/nested Markdown and JSONC commands persist their rendered markers and arguments through `POST /api/session/{sessionID}/command`; an unknown name returns 404 without adding a prompt. It also proves skill bodies from `.opencode/skills`, `.agents/skills`, and `.claude/skills` persist through `POST /api/experimental/session/{sessionID}/skill`. This verifies API invocation and skill loading only; it does not prove model execution, full TUI behavior, or long-term stability of the experimental skill route.

A separate exact V2.4.2 command-safety fixture invoked a project command whose template contained a shell block while project configuration declared `shell` permission `deny`. The block wrote a file before the command prompt was persisted; this fixture did not inspect the resolved permission policy. Generated Rig commands must therefore contain no shell blocks or untrusted argument expansion into shell syntax. The same fixture observed `init` accepted without a project definition and a project `init.md` marker persisted when the file existed before server startup. Adding that file after startup did not replace the already loaded command in the tested API session. Built-in collision and reload behavior remain gated until one controlled fixture establishes precedence and refresh semantics together. These are API-path observations, not TUI guarantees.

The instruction probe uses a local mock model and the exact CLI invocation `opencode --standalone run --auto --model local/coder --format json`. Each CLI run made two model requests with its own user-request marker. The first lacked project instructions; the final request included the expected `AGENTS.md` markers. At the project root, root `AGENTS.md` appeared once and root `CLAUDE.md` did not appear. From the nested workspace, root and nested `AGENTS.md` each appeared once, while both `CLAUDE.md` files were absent. The earlier fixture selected the first request and incorrectly reported instruction loading as inconclusive. These observations verify default file precedence for this exact CLI mode; TUI behavior, global precedence, and instruction reload remain untested.

With no `AGENTS.md` files and no configured `instructions` entry, a separate exact-version run loaded root `CLAUDE.md` once at the root and root plus nested `CLAUDE.md` once each from the nested workspace. Its disposable project JSONC configured only the loopback mock provider and fixture permissions. This verifies default `CLAUDE.md` fallback for the tested CLI mode without requiring The Rig to own an OpenCode config file. An additional variant with explicit project JSONC `instructions:["CLAUDE.md"]` produced the same marker counts; it does not justify overwriting user configuration.

During a local run that launched multiple live OpenCode fixtures concurrently, one canonical `/api/config` request timed out. Sequential isolated reruns, including the focused Bats run and an independent review run, returned the expected project sources for both path spellings. Run the live fixtures sequentially and treat timeouts as inconclusive probe evidence.

The V2 plugin probe verified denial for project write, project edit, an external fixture write, one shell command containing two fixture paths, and an incomplete write payload. This proves only those exact calls for V2.4.2. It does not establish complete target extraction, all shell mutation paths, static permission behavior, or protected-path parity. A patch-like tool was not offered in one tested request; that is not a runtime-wide capability result. Plugin hooks are also loaded by the CLI process, not by `opencode serve`: a server booted alone loaded no project plugin in a separate #785 probe, while the same plugin loaded under `--standalone run` and under the TUI. Any adapter claim therefore covers the process that runs the agent, not an API-only client.

The #785 permission-edge fixture (`tests/fixtures/opencode/permission-edges-contract.py`) answers the three static-permission questions. With `edit: ask`, a served session and no client created a pending `per_` request (`GET /api/permission/request`, `GET /api/session/{id}/permission`, and the reply/saved endpoints), left the `write` tool call `running` with no side effect for the whole observation window, and failed it with `aborted` / "The user declined this tool call" only when the request was replied to with `reject`. Replying `once` executed the call; `always` executed it, persisted a project-scoped saved permission, auto-approved a second session, and restored the prompt after the saved record was deleted. The non-interactive CLI path (`opencode --standalone run`) never blocks: `ask` is auto-rejected with `permission requested: edit (<path>); auto-rejecting` on stderr and the run continues, while `--auto` auto-approves the same call.

The same fixture proves external-path rules: an absolute resource outside the project is matched and enforced, `*` also matches out-of-project paths, and precedence is last-match-wins (`allow *` then an absolute deny denies; the reverse order allows). A `../external/*` resource is not normalized against the project root and matched nothing. Reload needs no restart: after the project policy changed from deny to allow, `/api/config` reported the new effect in under a second and the next tool call followed it; `opencode reload --server <url>` printed `Configuration reloaded` and `POST /api/location/reload` returned 204. An operation issued inside the watcher's debounce window can still observe the previous policy, so the fixture waits for `/api/config` to agree before asserting.

The #785 delivery-breadth fixture (`tests/fixtures/opencode/delivery-breadth-contract.py`) establishes the global root and the TUI surface. The global config root is `$XDG_CONFIG_HOME/opencode` (default `~/.config/opencode`), reported lowest-priority by `/api/config`; global `commands/<name>.md` invoked and persisted its marker, global `skills/<id>/SKILL.md` activated through the experimental API, global `plugins/*.ts` loaded in `--standalone run` (not in `serve`), and a global `AGENTS.md` appeared once in the model request. A skill under `~/.claude/skills/<id>/SKILL.md` was also discovered, while `~/.claude/CLAUDE.md` did not appear in the request — the Rig's current global layer is therefore partially visible (skills only), which is why OpenCode global selection stays rejected rather than being described as entirely invisible. The TUI was driven through a PTY as `opencode --standalone`: the project plugin loaded, `prompt`, `title`, `context`, and `execute.before` all fired with one native `ses_` ID, and an allowed `write` executed. TUI instruction loading and TUI command/skill registration were not probed.

The initial V2 session probe verified native `ses_` creation and GET round-trip, `parentID` on an API-created child, a successful fork from persisted user-message history with a distinct ID and source `sessionID`, and a live `session.created` event. A later isolated probe verified a successful model-backed `--standalone run --session <root-id>` continuation against a loopback mock. Neither probe established model execution of an installed Rig workflow; later #752/#785 fixtures established durable end, an executing subagent, its lineage, plugin-level control, and cross-process fan-out. Absence from the active-session list remains idle evidence only.

The Capability 2 fixture (`tests/fixtures/opencode/session-binding-contract.py`) isolates the plugin-facing identity surface: it boots a foreground loopback API server, registers `ctx.session.hook` handlers for `prompt`, `context`, and `title` plus an `execute.before` tool hook, and records what each receives. It proves the native `ses_` slug is delivered to all four, that the `execute.before` session ID matches the `prompt` hook's ID, that no ambient environment variable carries the identity, and that a **root** session's `ctx.session.get` omits `parentID` and `fork`.

The #785 identity-lineage fixture (`tests/fixtures/opencode/identity-lineage-contract.py`) re-probed the rest of the plugin surface and corrects an over-generalisation in the earlier note. For a **derived** session the runtime does report parentage: `ctx.session.get` returns `parentID` for a child session and `fork: {sessionID, boundary}` for a fork; `ctx.session.list({})` returns `{cursor, data}` rows carrying the same fields for every visible session; `session.created` carries `data.parentID` for a child created while subscribed; and `session.forked` carries `data.parentID`, the new `sessionID`, and the fork boundary. The `fork` hook fires with only the new `sessionID` and not the source. Resuming a fork with `--session` emits no `created`/`forked` event, but `ctx.session.get` still returns the fork source at the first prompt, so a plugin can bind parentage for a resumed fork. `--fork` fires both the hook and the event. A plain resume reports neither field. Nothing is inferred from a PID, title, branch, or transcript. The shipped `rig-session` adapter reads this relation at the prompt hook (`--parent-native-session-id` plus `--lineage-relation fork|child`) and binds a root when the runtime reports none.

The #785 end/shutdown fixtures settle the end semantics. `session.deleted` is the only end and is durable (`durable.aggregateID` equals the session ID, with `seq` and `version`). Its `data` carries only `sessionID`, so a cascaded child end and a deliberate root delete are indistinguishable at the event level; deleting a parent emits one event per descendant, root first. An API-created session that never admitted a prompt still emits a durable end (`seq` 1); only an unknown ID (404) emits nothing. The earlier "activity-gated" note is **not reproduced** and must not be restated. A completed execution writes no end and the session stays readable. `location.shutdown` is emitted at process exit (`--standalone run`, normal or SIGINT), at SIGTERM on `serve`, and on `opencode service stop`, but it carries no `durable` envelope and no session ID: it is a live-only notification. A handler can persist synchronously on it; a 150 ms deferred write landed in one of three observed shutdowns, so asynchronous work is not guaranteed. `tests/fixtures/opencode/tui-exit-contract.py` drives the TUI in a pty and shows that quitting it writes no end, that a standalone TUI's private server emits `location.shutdown`, and that a background-service TUI emits nothing at exit — `opencode service stop`, not the client, is the server shutdown.

The #785 subagent-control fixture (`tests/fixtures/opencode/subagent-control-contract.py`) drives a real subagent through a tool-calling loopback model. The plugin API exposes no job object (`ctx.job` is undefined; `ctx.experimental` contains only terminal, generate, artifact, and automation), but `ctx.session` exposes `wait`, `interrupt`, `prompt`, `create`, `remove`, `generate`, `synthetic`, `switchAgent`, `switchModel`, `update`, `move`, `context`, `instructions`, `command`, `compact`, `list`, and `get` for any session ID. Against a child ID observed from `session.created`, it proves four behaviours in the exact runtime:

- `ctx.session.wait({sessionID})` resolved 4094 ms into a 4 s child run, after the child's `session.execution.succeeded` and job `completed`, and returned `undefined`. Wait means "block until idle", not "return state".
- `ctx.session.wait({sessionID}, {signal: AbortSignal.timeout(1200)})` rejected after 1202 ms while the child was still running. A plugin can therefore bound its wait.
- `ctx.session.prompt({sessionID, text})` on the running child returned a user message with `delivery: "steer"`. The child's next model request contained the steer text, and the job emitted exactly one `running`→`completed` pair, so the steer joined the existing run rather than starting a second one.
- `ctx.session.interrupt({sessionID})` returned `{interrupted: true}`. The job became `cancelled`, the child's assistant step finished `error`/`aborted`, the child outcome was `interrupted`, and the parent received `<background-result ... state="cancelled">Subagent cancelled</background-result>`.

The shipped `rig-observer` applies none of this: it records lineage and end only. Control is a proven runtime surface, not a delivered Rig control policy, and this contract does not claim wait/steer/cancel behaviour under TUI or for a child that was not observed through lineage.

The #785 cross-process fixture (`tests/fixtures/opencode/event-replay-contract.py`) starts two independent OS-process observers on `/api/event` before any durable event. Both received the same durable `aggregateID:seq` sequence (53 keys in the recorded run) in per-aggregate order, with no duplicates, including the `session.deleted` end. A third observer connected after the first session ended received only the second session's keys. A `Last-Event-ID` request header carrying either the raw `evt_` envelope id or the durable key replayed nothing and still received live events. `/api/event-watches` exists as a route string in the binary but returned 404 in serve mode. There is therefore **no history replay or cursor resume** in this mode: a process must be attached before the events it needs. Durable keys are stable and usable for consumer-side de-duplication, but two observers appending to one sink still write two lines. Observer records now carry `durableKey` for that downstream use.

The V2 discovery fixture launches its own foreground loopback server with isolated HOME/XDG roots and a fixed `OPENCODE_PASSWORD`; `/api/info` must authenticate and report exactly `2.4.2` before discovery results are accepted. The earlier fixture accidentally launched the server outside its isolated environment, so it generated an unrelated password and returned 401. That harness issue is fixed; no pre-existing OpenCode process was changed.

The machine on which these probes ran had the V2 executable locally installed. V1 `1.18.10` was fetched from the official `opencode-ai@1.18.10` npm wrapper and its `opencode-darwin-x64@1.18.10` platform package into `/tmp`; its version was verified before running the isolated fixture. The probe harness under `tests/fixtures/opencode/probe-runtime.sh` checks the exact candidate version, exercises the version-specific config/discovery/session surfaces we observed, and rejects OpenCode paths outside its temporary home.

## Capability matrix

| Surface | V1 `1.18.10` | V2 `2.4.2` | Delivery decision |
|---|---|---|---|
| Project config | Not required by the observed file discovery | JSONC loads and permission rules normalize | Do not merge or own user config |
| Project config sources | Not separately queried | Project `opencode.jsonc` and `.opencode` returned by exact-version API for both canonical and lexical paths | V2 project discovery evidence only; do not merge or own user config |
| Project commands | File discovery verified; invocation/reload/collisions untested | Session command API invoked flat/nested Markdown and JSONC definitions; shell block ran with declared project shell deny; built-in collision/reload remained inconclusive; TUI/model execution untested | Do not generate shell blocks; gate collision/reload, other versions, and untested behaviors |
| Project skills | File discovery verified | Experimental session skill API loaded `.opencode`, `.agents`, and `.claude` skill bodies; list endpoint omitted them | Generated V2 project skills are delivered; experimental route stability and TUI behavior remain gated |
| Instructions (`AGENTS.md`, `CLAUDE.md`) | Inconclusive | Root/nested AGENTS precedence and default CLAUDE fallback each loaded once in exact `--standalone run`; explicit JSONC CLAUDE path also observed | Verified in the exact V2 CLI mode; gate TUI, global precedence, and reload |
| Global paths and precedence | Untested | Untested | Not established; keep capability-gated |
| Plugin hook registration | Untested | V2 `setup(ctx)` registered; shipped adapters use `execute.before`, the `prompt`/`context`/`title`/`compaction` session hooks, and a detached event subscription | Four adapters install; wrap obligations and subagent control policy remain absent |
| Mutation interception | Untested | Shipped adapter denies protected `write`/`edit`/`shell`/malformed payloads and allows ordinary writes in the exact standalone fixture; shell targets remain conservative | Pre-write paths only; no commit-policy parity, FIFO/race, TUI, or full-route claim |
| Static permission behavior | Untested | Configuration parsed; enforcement not proven | No static-policy guarantee |

| Project commands | File discovery verified; invocation/reload/collisions untested | Session command API invoked flat/nested Markdown and JSONC definitions; shell block ran with declared project shell deny; global command definitions also invoke; built-in collision/reload remained inconclusive; TUI registration and model execution untested | Do not generate shell blocks; gate collision/reload, TUI registration, other versions, and untested behaviors |
| Project skills | File discovery verified | Experimental session skill API loaded `.opencode`, `.agents`, and `.claude` skill bodies from project and global roots; list endpoint omitted them | Generated V2 project skills are delivered; experimental route stability and TUI registration remain gated |
| Instructions (`AGENTS.md`, `CLAUDE.md`) | Inconclusive | Root/nested AGENTS precedence and default CLAUDE fallback each loaded once in exact `--standalone run`; explicit JSONC CLAUDE path also observed; global `AGENTS.md` loaded once and `~/.claude/CLAUDE.md` was not read | Verified in the exact V2 CLI mode; gate TUI instruction loading, global precedence, and reload |
| Global paths and precedence | Untested | Global root `$XDG_CONFIG_HOME/opencode` discovered lowest-priority; global commands and skills invokable; global plugins load in the CLI process; global `AGENTS.md` loaded; `~/.claude/skills` visible but `~/.claude/CLAUDE.md` not read | A meaningful tier exists, but the Rig owns no `~/.config/opencode` destination; global installation stays gated |
| TUI sessions | Untested | `opencode --standalone` under a PTY loads the project plugin; `prompt`/`title`/`context`/`execute.before` fire with one native `ses_` ID and an allowed write executes | Same hooks and identity as the standalone CLI; TUI instruction loading and command/skill registration remain gated |
| Plugin hook registration | Untested | V2 `setup(ctx)` and `execute.before` registered; shipped `rig-guard` uses one `execute.before` hook; plugins load in the CLI/TUI process, not in `opencode serve` | Pre-write adapter only; no lifecycle registration; an API-only client gets no hooks |
| Mutation interception | Untested | Shipped adapter denies protected `write`/`edit`/`shell`/malformed payloads and allows ordinary writes in the exact standalone fixture; shell targets remain conservative | Pre-write paths only; no commit-policy parity, FIFO/race, TUI guard denial, or full-route claim |
| Static permission behavior | Untested | Direct `write`/`shell` deny enforced with allow controls; `ask` blocks on a pending request in a served session and auto-rejects in non-interactive `run` unless `--auto`; absolute external-path rules enforce with last-match-wins, `../` resources do not match; config changes reconcile without restart and `opencode reload` rebuilds locations | Direct-call and edge enforcement only; the command `!`-backtick preprocessor still bypasses `shell: deny` |
| MCP/config non-interference | Untested | Untested | User-owned; Rig must not rewrite it |
| Sessions and lifecycle | Untested | Create/child/fork identity fields and `session.created` verified; one model-backed native-root continuation succeeded in isolated standalone mode; the Capability 2 fixture proves the `ses_` ID is carried by `prompt`, `context`, `title`, and `execute.before` hooks and that `ctx.session.get` omits parentage; #785 fixtures prove durable end, subagent lineage, plugin-level wait/steer/cancel on a real child, and duplicate-free cross-process live fan-out with no history replay | Root session binding delivered; wrap obligations and control policy are not installed; fork/child parentage remains unreadable from hooks; late-subscriber recovery is unavailable |
| Subagent control | Untested | `ctx.session.wait` blocks until the child is idle and is boundable with `AbortSignal`; `ctx.session.prompt` is accepted as `delivery: "steer"` and joins the running child job; `ctx.session.interrupt` returns `{interrupted: true}` and cancels the job | No Rig control policy is installed; TUI control and control of a child not observed through lineage remain unproven |
| Event fan-out and replay | Untested | Two independent observer processes received the same durable `aggregateID:seq` set in order with no duplicates; late subscribers and `Last-Event-ID` received no history; `/api/event-watches` is not mounted | Live fan-out only; no cursor or history replay. Shared sinks must de-duplicate on the durable key |

| Sessions and lifecycle | Untested | Create/child/fork identity fields and `session.created` verified; one model-backed native-root continuation succeeded in isolated standalone mode; the Capability 2 fixture proves the `ses_` ID is carried by `prompt`, `context`, `title`, and `execute.before` hooks and that a root reports no parentage; the #785 identity fixture proves `parentID` (child) and `fork.sessionID` (fork) are readable from `ctx.session.get`, `ctx.session.list`, `session.created`, `session.forked`, and the `fork` hook for CLI forks; general resume and compaction remain unproven | Root binding plus runtime-reported fork/child parentage delivered; a plain resume has no parent to bind; compaction remains gated |
| End and shutdown | Untested | `session.deleted` is the only durable end, cascades one event per descendant, and carries only `sessionID`; an unprompted API session still ends, an unknown ID does not; `location.shutdown` fires on standalone exit, `serve` SIGTERM, and `service stop` but has no durable envelope and no session ID; a TUI exit writes no end and a background-service TUI exit writes nothing at all | Durable end observation delivered; no wrap obligation is defined because the signal is live-only and cannot distinguish a root end from a cascade |

The machine-readable observations are in [`runtime-evidence.json`](../tests/fixtures/opencode/runtime-evidence.json). Results must remain version- and mode-specific. A capability may move from gated to supported only after an isolated runtime fixture exercises its positive and negative cases.

## Delivery boundaries

1. #750 establishes the exact runtime/API contract and fixture evidence. V2 `2.4.2` is the sole pinned runtime for the v1.31.0 project delivery tier.
2. #751 delivers generated project assets with selected-provider ownership, convergence, rollback, and non-interference. Its installed-delivery fixture persists generated `rig-help` through the API. This proves the bounded API path, not model execution or TUI behavior. OpenCode global and configuration ownership remain unavailable.
3. #752 records bounded native session, event, and mutation research and installs four adapters for exact `2.4.2`: pre-write enforcement, native session binding (root, plus fork/child parentage when the runtime reports it), prompt/context and compaction observation, and durable-end/subagent-lineage observation. It installs no wrap adapter. Event ordering, mutation interception, and a wrap obligation require version-pinned evidence before implementation. No PID, title, branch, or transcript inference can substitute for native identity.
4. #754 closed its bounded project-tier parity gate for v1.31.0. Its documented capability limits remain active while #752 is open; Claude Code and Codex guarantees must not be weakened to accommodate OpenCode.

## Reproduction

Each checked-in fixture requires an explicitly selected binary and exact candidate version:

```bash
OPENCODE_BIN=/path/to/opencode EXPECTED_VERSION=2.4.2 \
  bash tests/fixtures/opencode/probe-runtime.sh

OPENCODE_BIN=/path/to/opencode EXPECTED_VERSION=2.4.2 \
  bash tests/fixtures/opencode/session-contract.sh

RIG_OPENCODE_PLUGIN_LIVE=1 OPENCODE_BIN=/path/to/opencode \
  bats tests/test_opencode_plugin_contract.bats

OPENCODE_DISCOVERY_ONLY=1 OPENCODE_BIN=/path/to/opencode EXPECTED_VERSION=2.4.2 \
  bash tests/fixtures/opencode/discovery-contract.sh

OPENCODE_INVOCATION_LIVE=1 OPENCODE_BIN=/path/to/opencode \
  bats tests/test_opencode_invocation_contract.bats

OPENCODE_INSTRUCTION_LIVE=1 OPENCODE_BIN=/path/to/opencode EXPECTED_VERSION=2.4.2 \
  bats tests/test_opencode_instruction_contract.bats

python3 tests/fixtures/opencode/instruction-config-contract.py /path/to/opencode
python3 tests/fixtures/opencode/instruction-config-contract.py /path/to/opencode --fallback

python3 tests/fixtures/opencode/subagent-control-contract.py /path/to/opencode wait
python3 tests/fixtures/opencode/subagent-control-contract.py /path/to/opencode wait_timeout
python3 tests/fixtures/opencode/subagent-control-contract.py /path/to/opencode steer
python3 tests/fixtures/opencode/subagent-control-contract.py /path/to/opencode interrupt

RIG_OPENCODE_SUBAGENT_LIVE=1 OPENCODE_BIN=/path/to/opencode \
  bats tests/test_opencode_subagent_control.bats

python3 tests/fixtures/opencode/event-replay-contract.py /path/to/opencode

RIG_OPENCODE_REPLAY_LIVE=1 OPENCODE_BIN=/path/to/opencode \
  bats tests/test_opencode_event_replay.bats

python3 tests/fixtures/opencode/identity-lineage-contract.py /path/to/opencode
python3 tests/fixtures/opencode/end-shutdown-contract.py /path/to/opencode
python3 tests/fixtures/opencode/tui-exit-contract.py /path/to/opencode

RIG_OPENCODE_IDENTITY_LIVE=1 RIG_OPENCODE_END_LIVE=1 RIG_OPENCODE_TUI_LIVE=1 \
  OPENCODE_BIN=/path/to/opencode bats tests/test_opencode_identity_end.bats

python3 tests/fixtures/opencode/permission-edges-contract.py /path/to/opencode
python3 tests/fixtures/opencode/delivery-breadth-contract.py /path/to/opencode
```

The harnesses intentionally reject unlisted versions. Add a candidate only with a separate version-specific contract and evidence record. Run probes only with disposable HOME/XDG/project roots; the scripts create those roots themselves and do not use the maintainer's normal OpenCode configuration.

## Official references consulted

- [OpenCode V1 to V2 migration guide](https://opencode.ai/docs/migrate-v1/)
- [OpenCode plugin migration guide](https://opencode.ai/docs/build/plugins/migrate-v1/)
- [OpenCode skills](https://opencode.ai/docs/skills/)
- [OpenCode instructions](https://opencode.ai/docs/instructions/)
- [OpenCode commands](https://opencode.ai/docs/commands/)
- [OpenCode configuration](https://opencode.ai/docs/config/)
- [OpenCode API](https://opencode.ai/docs/api/)
- [OpenCode permissions](https://opencode.ai/docs/permissions/)

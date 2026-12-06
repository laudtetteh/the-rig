# Provider adaptation runbook

How The Rig was wired to OpenCode V2 `2.4.2`, what actually held up, and what
to repeat — or avoid — when adapting it to a provider nobody has written an
adapter for yet.

This is written for the future "plug-and-play" project: a wizard or command that
takes an existing Rig install and adapts it to any AI coding assistant. That
project will face the same decisions, in the same order, with the same traps.
The point of this document is to compress months of probing into a checklist.

Read this before writing a line of adapter code.

---

## 1. The invariant that made this work

**Prove the runtime contract before you ship a claim.**

Every capability in the OpenCode work followed the same sequence:

1. Write an isolated probe that boots the exact runtime and records what it
   actually does.
2. Record the raw payloads verbatim.
3. Implement only what the probe proved.
4. Gate everything else explicitly, in doctor, in the capability matrix, and in
   the docs.
5. Ship the probe as a gated test so the evidence cannot rot.

The failures in this work were almost all violations of this rule, caught late:

- An adapter "recorded durable compaction records" — it didn't; the function
  existed, was unit-tested, and was called by nothing.
- A unit test passed against payloads whose shape the runtime never produces, so
  it exercised a branch production never takes.
- A "deny works" probe was meaningless until an `allow` control proved the tool
  would otherwise have run.

If you take one thing from this document: **a test that cannot fail is worse
than no test**, because it converts an unknown into a false claim.

---

## 2. What "supporting a provider" actually means

The Rig has four independent surfaces per provider. They are not one feature and
must not ship as one.

| Surface | What it is | OpenCode status |
|---|---|---|
| **Delivery** | Install generated commands/skills/instructions the provider will load | Project tier delivered |
| **Enforcement** | Stop or refuse a mutation the Rig protects | Pre-write guard delivered |
| **Identity** | Bind a session to a Rig record and resolve it | Root binding plus runtime-reported fork/child parentage delivered |
| **Observation** | Record lifecycle events the provider emits | Prompt/context, compaction, end, lineage delivered |

Each surface has its own adapter, its own doctor check, its own fixture, and its
own gate. That separation is why the OpenCode work could ship incrementally
instead of as one all-or-nothing release.

Design rule: **one capability, one adapter, one doctor check, one fixture.**
Combining them creates a single boolean that cannot express partial support, and
partial support is the normal state of a new provider.

---

## 3. What the OpenCode V2 `2.4.2` runtime actually gives you

Pinned facts. Everything here was observed, not read from documentation.

### Process and config

- Binary: `opencode`, exact version string matched, SHA-256
  `7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649`.
- Server: `opencode serve --hostname 127.0.0.1 --port <n>`, HTTP Basic auth
  (`opencode:<password>`), password supplied through `OPENCODE_PASSWORD`.
- Isolate with `HOME`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_CACHE_HOME`,
  `XDG_STATE_HOME`, and `OPENCODE_DISABLE_MODELS_FETCH=1`,
  `OPENCODE_AUTOUPDATE=0`.
- Project config is `opencode.jsonc` with `providers`, `model`, and a
  `permissions` array of `{action, resource, effect}`.
- A loopback OpenAI-compatible mock provider is enough to drive real sessions —
  no credentials. Define it with `package:
  "@opencode/ai/providers/openai-compatible"` and a `baseURL` pointing at your
  mock; stream `chat.completion.chunk` SSE.

### Plugin API

```js
export default {
  id: "rig-something",
  async setup(ctx) {
    ctx.app.version            // "2.4.2"
    ctx.location.directory     // project root
    ctx.tool.hook("execute.before", handler)
    ctx.session.hook("prompt" | "context" | "title" | "fork", handler)
    ctx.session.get({ sessionID })   // async, returns session info
    ctx.event.subscribe({ signal })  // async iterable of events
  },
}
```

### Identity

- Session IDs are server-generated `ses_[A-Za-z0-9_-]+` slugs.
- The ID is delivered to the `prompt`, `context`, `title`, and `execute.before`
  hooks; `execute.before` carries the same ID as `prompt`.
- **No ambient environment variable carries it.** Anything derived from a PID,
  branch, title, or transcript is not native identity and must never be bound.
- `ctx.session.get` returns `cost`, `id`, `location`, `model`, `projectID`,
  `time`, `tokens` for a **root**, with no `parentID` and no fork field. That is
  not the whole story for a derived session: see *Parentage* below.

### Parentage (#785)

- A derived session **does** report its parent, but only on the field that
  matches the relation: a child carries `parentID`, a fork carries
  `fork: {sessionID, boundary}`. Reading only `parentID` is why an earlier
  probe recorded "no parentage".
- `ctx.session.list({})` returns `{cursor, data}` and every row carries
  `parentID` and/or `fork`, so a plugin can read the whole lineage graph.
- `session.created` carries `data.parentID`; `session.forked` carries
  `data.parentID`, `sessionID`, and the boundary. The `fork` hook fires with
  only the new `sessionID`.
- A resumed fork emits no creation/fork event, yet `ctx.session.get` still
  returns the fork source at the first prompt. Resume is the case that matters
  for binding, so probe it separately from fork creation.
- A plain resume reports neither field. Never infer a parent from a PID, title,
  branch, or transcript.

### Events

- Session events put their payload under `data`
  (`session.created`, `session.deleted`, `session.execution.succeeded`,
  `session.usage.updated`, `session.compaction.*`).
- Job events put their payload under `data.info` (the envelope's `properties`
  is `null`). Earlier fixtures recorded them under `properties.info`; the
  observer core tolerates both, but `data.info` is the shape the runtime emits
  for `experimental.job.updated` (`kind`, `sessionID`, `childSessionID`,
  `status`, `agent`, `description`).
- Durable events carry `durable: {aggregateID, seq, version}`; use
  `aggregateID:seq` as a replay key.
- `session.deleted` is the only end signal. It is durable (`durable.aggregateID`
  = session ID), **cascades** (deleting a parent emits one event per
  descendant, root first), and its payload carries **only** `sessionID` — a
  cascaded child end cannot be told apart from a deliberate root delete at the
  event level. It is **not** activity-gated: an API-created session that never
  admitted a prompt still ends (`seq` 1); only an unknown ID emits nothing.
- `location.shutdown` is a real event: at `--standalone run` exit (normal and
  SIGINT), at SIGTERM on `serve`, and on `opencode service stop`. It is
  **live-only** (no `durable` envelope, no session ID). A synchronous handler
  write survives; a deferred write is a race and can be lost. A TUI exit is not
  a session end: a standalone TUI's private server emits `location.shutdown`,
  but a TUI attached to the background service emits nothing — `service stop`
  is the shutdown.
- `session.execution.succeeded` is idle, not end.
- `experimental.job.updated` only appears when a subagent actually runs; a run
  that never spawns one will not show it, which is not evidence that it doesn't
  exist.
- **Subagent control exists at the plugin level.** `ctx.session.wait`,
  `ctx.session.prompt`, and `ctx.session.interrupt` operate on a child ID
  observed from `session.created`. Wait resolves when the child goes idle and
  returns `undefined`; an `AbortSignal.timeout` bounds it; `prompt` is accepted
  with `delivery: "steer"` and joins the running child job; `interrupt` returns
  `{interrupted: true}` and the job becomes `cancelled`. There is no `ctx.job`.
  Observation was not the limit — a control *policy* simply was never written.
- **The event stream is live-only.** Two processes attached to the same runtime
  receive the same durable `aggregateID:seq` set with no duplicates, but there
  is no history replay: a late subscriber gets only events after it connects,
  `Last-Event-ID` is ignored, and `GET /api/event-watches` returns 404 in serve
  mode (asserted by the replay fixture). Durable keys are for consumer-side
  de-duplication, not resume.
- Compaction: `session.compaction.started` / `.delta` / `.failed` / `.ended`.
  **`ended` carries `text`, not `summary`.** `failed` leaves a durable message
  record with `status: "failed"`.

### Delivery

- Commands: `.opencode/commands/<name>.md`; skills: `.opencode/skills/<name>/SKILL.md`.
- Instructions: root/nested `AGENTS.md` loads once each; `CLAUDE.md` is a
  fallback when no `AGENTS.md` exists. Global `AGENTS.md` also loads. TUI
  instruction loading is unproven.
- Global tier: the root is `$XDG_CONFIG_HOME/opencode` (default
  `~/.config/opencode`). It carries `opencode.jsonc`, `commands/`, `skills/`,
  `plugins/`, and `AGENTS.md`, all of which load in the tested modes.
  `~/.claude/skills` is also discovered, but `~/.claude/CLAUDE.md` is not read —
  so pointing a provider's global layer at another agent's home gives you skills
  only, never instructions.
- Plugins load in whatever process runs the agent **from the project directory**.
  A `serve` process started with the project as its working directory loads the
  project plugin and runs `setup` and `prompt`; `--standalone run` and the TUI
  do too. The failure worth remembering is a managed/background service started
  **without a project location**: the plugin loads with
  `ctx.location.directory` undefined and never sees that project's events.
- Resume: `opencode --continue` (last session) or `opencode --session <id>`
  (specific); `--fork` forks before continuing.

### Permissions

- A project `deny` **does** stop a model calling `write` or `shell` directly.
  Prove it with an `allow` control; without one, "blocked" and "never ran" look
  identical.
- `ask` has no single non-interactive answer. A served session with no client
  creates a pending `per_` permission request and blocks the tool call until a
  client replies `once`/`always`/`reject` (there is a real HTTP channel for
  this). `opencode run` without `--auto` instead auto-rejects and tells you on
  stderr; `--auto` auto-approves. Decide which of those your unattended run
  actually is before claiming anything.
- External paths are expressible with an absolute `resource`. `*` matches
  out-of-project paths too, precedence is last-match-wins, and a `../relative`
  resource is not normalized — it matches nothing.
- Config changes reconcile without a restart (sub-second watcher debounce in the
  probe); `opencode reload` and `POST /api/location/reload` force a synchronous
  rebuild. Wait for `/api/config` to agree before asserting a policy change.
- A command template containing `!`-backtick shell preprocessing executes
  **before** the prompt and **ignores `shell: deny`**. This is the real gap.
  The mitigation is to refuse that syntax at generation time.

---

## 4. Probing playbook

When you face a provider you know nothing about, this is the order that works.

1. **Pin the version and the binary hash.** Refuse anything else. A single
   unversioned observation is not a contract.
2. **Isolate everything.** Disposable `HOME` and XDG roots, a temp project, a
   temp Rig directory, no real credentials.
3. **Mock the model.** A loopback OpenAI-compatible server removes the network
   from the equation and makes runs deterministic. Support tool calls if you
   need to test enforcement.
4. **Subscribe to everything and dump raw events.** Do not filter on the way in;
   filter when you analyse. You cannot discover an envelope you threw away.
5. **Prove negatives deliberately.** "Idle is not end" and "a non-subagent job
   is not lineage" are assertions, not assumptions.
6. **Add a positive control.** If the tool never ran, a deny proves nothing. Run
   the same case allowed and require the effect.
7. **Record payloads into a fixture file** with a note saying which were
   observed live and which were reconstructed — and never let a reconstructed
   payload back a live claim.
8. **Gate the probe behind an env var** (e.g. `RIG_OPENCODE_*_LIVE=1`), skip
   cleanly in CI without the binary, and run it locally when you change the
   adapter.
9. **Probe interactive surfaces through a PTY.** A TUI is not unreachable: spawn
   it with a pseudo-terminal, wait for the first render, type the prompt, and
   assert against the plugin log. Note which process loads the plugins — in
   OpenCode that is the CLI/TUI process, not `serve`.

A probe that cannot run in CI is fine. A probe that does not exist is not.

---

## 5. Adapter implementation pattern

The shape that survived four adapters:

```
templates/project/.opencode/
├── plugins/rig-guard.ts        # thin: register hooks, call core, throw on deny
├── rig-guard/core.mjs          # pure ESM: decisions, canonicalization, parsing
├── plugins/rig-session.ts      # thin: observe, spawn bind
├── rig-session/core.mjs        # pure ESM: validate identity, build argv
├── plugins/rig-lifecycle.ts    # thin: subscribe, normalize, append
├── rig-lifecycle/core.mjs      # pure ESM: normalize payloads, dedupe
├── plugins/rig-observer.ts
└── rig-observer/core.mjs       # pure ESM: classify events, merge lineage
```

Rules that earned their place:

- **Core is pure ESM and importable by Node.** That is what makes unit tests
  possible without a runtime. No imports from the runtime, no side effects at
  module scope.
- **Plugin is thin.** Register, call core, do one action.
- **Never `await` an event stream inside `setup()`.** It never returns and
  blocks the runtime's own handling. Detach it:
  `void (async () => { for await (...) { ... } })()`.
- **Guard each event.** One throw must not end observation for the session.
- **Fail closed on malformed input, but distinguish "not mine" from "malformed".**
  Return `{record: null, reason: "ignored" | "malformed"}` so a malformed count
  means something.
- **Never invent a relationship.** If the surface does not expose parentage,
  the adapter binds a root and says so.
- **Do not import across adapters.** Each core owns its own helpers (for example
  `resolveRigDir`). A shared import from `rig-guard` made the session adapter
  unloadable when the guard was deleted, while doctor kept reporting it healthy.
- **Version-pin inside the core**, and have the plugin pass `supported` down so
  an unknown version produces no records rather than wrong ones.

---

## 6. Installer integration checklist

Every new adapter file touches all of these. Missing one produces a subtle bug,
not an obvious one.

1. **Classifier** — one function that matches the adapter paths by exact path
   (not a glob that could catch user files). It decides ownership, provenance,
   and stealth exclusion at once.
2. **Provenance** — `manifest_artifact_source` returns the provider's source
   tag (here `opencode-native`), and `bin/rig`'s bootstrap allowlist accepts the
   same tag.
3. **Install gating** — `should_install_file` installs the adapter only when the
   provider's project target is selected. Verify a *different* provider install
   writes nothing.
4. **Stealth exclusion** — the adapter paths must be excluded from git, and the
   patterns must be **root-anchored** (see gotcha 6).
5. **Manifest** — the files land as Rig-owned entries with owner, source,
   provider, and hash. Doctor depends on this.
6. **Commands/skills are generated, never committed.** If the provider needs a
   command mirror, render it at install from the canonical Claude command. A
   pre-rendered copy drifts.
7. **Worktree bootstrap** — a linked worktree must be able to reconstruct the
   adapter from the manifest alone. Extend the allowlist regex.
8. **Secrets** — never a literal credential-looking constant in a fixture;
   generate it at runtime. Secret scanners are right to flag it and you will
   spend a cycle on a false positive.

---

## 7. Doctor integration checklist

Each adapter gets its own check with four states, following the guard's shape:

- **skipped** — provider not selected, or target metadata invalid.
- **advisory** — no recorded baseline (an install predating the adapter). Do not
  fail a project that predates you.
- **fail** — recorded as Rig-owned but missing on disk. Include the fix hint.
- **pass** — present and recorded.

Two habits that prevented confusion:

- **Never let a capability row and a doctor check disagree.** A run that said
  "lifecycle support unavailable" next to "prompt/context observation installed"
  is a user-visible contradiction. Reword the row to name exactly what is
  missing (session binding, wrap, subagents), not a category that is half
  delivered.
- **Update every enumeration.** Doctor check names appear in
  `docs/customizing.md` (gated by a docs-drift test), in
  `templates/project/.claude/commands/rig-audit.md`, and in `bin/rig` usage
  text. Adding a check without them fails CI or, worse, ships undiscoverable.

---

## 8. Test strategy

- **Focused, never the full suite locally.** Hosted CI is the gate.
- **Every `tests/*.bats` file needs a measured weight** in
  `tests/.ci-shard-weights.json`. Guessed weights are how one shard reached
  1410s while its job name advertised 750s.
- **Gated live tests** use a consistent env var per adapter and skip with a
  precise message when the binary is absent.
- **Static tests are cheap but weak.** Half of one adapter's tests were greps.
  They did not catch that `session doctor` rejected every record the adapter
  wrote. Add at least one behavioural test per surface: install → manifest →
  doctor → an actual operation.
- **Prove the control.** Deny needs allow. "No end while idle" needs proof the
  execution happened.
- **Verify a split** by extracting every `@test` block and comparing it, in
  order, to the original. A mechanical split can still strand helpers.

---

## 9. Gotcha catalogue

Each entry is a real failure from this work.

**1. `path.resolve` collapses `..` before symlinks.**
`link/../x` resolves lexically to the repository, but the OS writes beside the
symlink target. A guard using `path.resolve` inspects a path the write never
touches. Resolve components left to right, realpath-ing each existing prefix
before applying the next `..`.

**2. Awaiting an event stream in `setup()` blocks the runtime.**
The prompt never executes and the failure looks like a broken model, not a
plugin. Detach the loop.

**3. Recorded payloads with the wrong envelope make unit tests lie.**
Session events use `data`; job events use `data.info` (with `properties: null`).
A fixture that put fields at the top level passed while production never took
that branch. Capture raw events and assert against them.

**4. A deny without an allow control is not evidence.**
If the tool never ran, deny and allow are indistinguishable. Always pair them.

**5. Splitting a Bats file strands helpers defined between tests.**
Duplicating the header is not enough. Lift every top-level function into the
header of both halves, then verify by extracting `@test` blocks.

**6. Unanchored `.git/info/exclude` entries hide source files.**
`.claude/` matches a directory of that name at any depth, so it hid
`templates/project/.claude/...` and a new shipped command template. Anchor to
the repository root (`/.claude/`) and migrate legacy lines.

**7. A hard import between adapters breaks the independence claim.**
Doctor said "a project can have one without the other" while the session adapter
imported `resolveRigDir` from the guard core and could not load without it.
Duplicate the helper.

**8. Scattered agent allowlists.**
`"claude" | "codex"` tuples existed in the session schema check, the index, the
archive reader, and the resolve script. Adding a provider means finding all of
them; the one that was missed made `session doctor` reject every new record.

**9. Dead code that looks like a feature.**
A normalizer can be exported, documented, unit-tested, and never called. Grep
for call sites before claiming the capability.

**10. Merge conflict resolutions silently reverted doc updates.**
Six branches each edited the capability matrix; each merge kept the older text,
so main claimed everything was gated after five merges. Re-read the assembled
doc after a merge train, not just the diff.

**11. Pushes sometimes create no workflow run.**
Observed three times. An empty commit does not fix it; a rebase plus
force-push does. Watch CI after every push and restart the watcher.

**12. `--ours` / `--theirs` invert during rebase.**
`--ours` is the upstream you are rebasing onto; `--theirs` is your commit. Taking
the wrong one dropped two split-test weight entries.

**13. Tests that install a provider need a stub binary in CI.**
The installer refuses an unversioned provider. Hosted runners have no OpenCode,
so tests that install it must supply a fake `opencode --version` printing the
pinned version.

**14. Capability wording and doctor output must be updated together.**
A docs-drift test compares the doctor's check IDs against
`docs/customizing.md`. It catches additions, not contradictions — those are on
you.

**15. Local runs are unusable at high machine load.**
At load 11–15, a three-test filtered run took over 30 minutes. Do not conclude a
test is hung; check load first, and prefer CI for anything install-heavy.

**16. The managed service port is fixed, so an isolated probe collides with the
developer's service.** `HOME`/XDG isolation does not change the default managed
port. A probe that starts the background tier must run
`opencode service set port <free port>` first, or it fails with "port already in
use" and the TUI never starts. Start the service explicitly
(`opencode service start`) from the project directory before launching the TUI:
letting the TUI auto-start it was observed loading the plugin with no project
location, so project session events never reached it.

**17. The OpenCode TUI needs a pty with a real window size.**
With a default-size pty the TUI starts and renders but ignores input: Ctrl+C,
Ctrl+D, Escape and `/exit` were all discarded. Set `TIOCSWINSZ` (for example
40×120) and quit by typing `:q` (equivalently `exit` or `quit`) into the prompt.

**18. A root-only probe can produce a wrong general claim.**
`ctx.session.get` was recorded as omitting parentage because the probe only
inspected a root. A derived session reports `parentID` or `fork`, and the
field you check for a root is not the field the relation uses. Probe one root,
one child, and one fork — and resume the fork — before writing a
"parentage is not exposed" claim.

**19. A server without a project location is not the process that serves the project.**
A #785 probe that booted `opencode serve` with the project as its working
directory did load the project plugin and both `setup` and `prompt` fired. What
failed was a managed/background service started with no project location: the
plugin loaded with `ctx.location.directory` undefined, so project session events
never reached it. The same plugin loaded under `--standalone run` and in the
TUI. Probe each mode you intend to claim, and record the working directory.

**20. A permission probe must wait for the config watcher.**
OpenCode reconciles project config asynchronously (under a second in the probe).
A prompt issued immediately after rewriting `opencode.jsonc` can still see the
previous policy, which looks like "reload does not work". Poll `/api/config`
until it agrees, then assert the tool call.

---

## 10. The parity boundary, and how to talk about it

"Full parity" is not a boolean. At the end of this work the honest statement is:

**Delivered:** project delivery, pre-write enforcement, native session binding
(root plus runtime-reported fork/child parentage), prompt/context and compaction
observation, durable-end observation, subagent lineage observation, direct-call
static deny including `ask`, external-path rules and permission reload,
global-root discovery, TUI hook and identity parity, and a generator guard
against the command-preprocessor bypass.

**Not delivered, and why:**

| Surface | Why |
|---|---|
| Wrap obligations | End is proven, but the delete payload carries no parentage and no coverage of process exit; the only shutdown signal is live-only |
| Subagent control | The plugin API can wait, steer, and cancel a child session, and that is proven on a real child; no Rig control policy is installed |
| Global installation | A real global root exists, but the Rig owns no `~/.config/opencode` destination; its `~/.claude` layer reaches skills only, never instructions |
| TUI workflow parity | TUI hooks and identity are proven, but TUI instruction loading and command/skill registration are not |
| Cross-process replay, ordering | Live fan-out is duplicate-free and ordered; no history replay or cursor resume in 2.4.2 |

When writing release notes, name these explicitly. The failure mode to avoid is
a capability matrix that says "delivered" in one row and "gated" in the next
without explaining the difference.

---

## 11. Porting checklist for a new provider

Copy this into the new project's task card.

1. **Inventory the surfaces.** Plugin/hook API? Session identity? Event stream?
   Permission model? Command/skill loading? Instruction precedence? Config
   roots? Record what exists before deciding what to build.
2. **Pin version and binary hash.** Write the refusal path first.
3. **Build an isolated probe** with a mock model and disposable roots. Dump raw
   events.
4. **Record payloads** into a fixture with live-vs-reconstructed provenance.
5. **Decide the capability set.** Expect a subset. Do not promise parity.
6. **Write the core** as pure ESM with tests that run without the runtime.
7. **Write the thin adapter.** Detach streams, guard per event, fail closed.
8. **Wire the installer**: classifier, provenance, gating, stealth exclusion
   (anchored), manifest, bootstrap allowlist, generated delivery only.
9. **Add the doctor check** with skipped/advisory/fail/pass and update every
   enumeration of check names.
10. **Add tests**: static, behavioural, gated live, and a control case.
11. **Update the docs**: capability matrix row, runtime contract, customizing,
    audit command, CHANGELOG.
12. **Get two pairs of eyes** on the diff, then let CI be the gate.

---

## 12. Reviewer's checklist for provider work

Every item here corresponds to a defect that shipped or nearly shipped during
the OpenCode adaptation. Ask them in this order.

1. **Claim to fixture.** Point at the fixture assertion that proves each line of
   the capability matrix. A claim with no assertion is a guess.
2. **Deny to control.** If the work says something is blocked, require the
   allowed case that proves the mechanism runs at all.
3. **Negative to variant.** "Not exposed" must be checked per session kind,
   payload shape, and mode. One instance is not a population.
4. **Payload to envelope.** Confirm recorded fixtures use the envelope the
   runtime actually emits. A tolerant reader can hide a test that never
   exercises the production branch.
5. **Merge to document.** Read the assembled doc: duplicate headings, duplicate
   rows, and a stale sentence beside its correction are the signature of a
   "keep both" resolution.
6. **Wording to doctor.** A capability described as unavailable next to a
   passing install check is a contradiction a user will find immediately.
7. **Independence.** No adapter may import another adapter's tree; the doctor
   reports each capability as a separate check, which is not the same as verifying
   that the code is independent — the broken import stayed green for exactly that
   reason.
8. **Upgrade path.** A new shipped file, a renamed flag, or a changed manifest
   entry needs a prior-release upgrade check, not just a fresh install.

---

## 13. Provider-native context inspection (Claude Code only)

Before building a Rig check for "what is in my context", check whether the
provider already answers it. Claude Code exposes three surfaces; all are
version-gated, Claude-only, and none is a substitute for a Rig doctor check:

| Surface | What it answers | Version gate | Rig adoption |
|---|---|---|---|
| `/context all` | Lists the memory files the session loaded | No published minimum; verified in 2.1.333 (measured 2026-12-03), so do not advertise it below that version | Referenced only; never parsed as a dependency |
| `/doctor prompt-audit` | Audits `CLAUDE.md`, `AGENTS.md`, rules, skills, and commands for prompt health | Claude Code 2.1.283+; runs through the bundled `/claude-api` skill and is unavailable when bundled skills are disabled | Referenced behind the version check; the Rig never invokes it |
| `InstructionsLoaded` hook event | Reports `CLAUDE.md` and `.claude/rules/*.md` loads with `load_reason` and `file_path`; no decision control, and it does not fire for an `AGENTS.md` read directly | No published minimum; treat it as unverified | Optional debugging hook only; never installed by default |

Rules for adapter work:

- **Do not install a hook for these by default.** The Rig already pays a hook
  cost on every tool call, and `InstructionsLoaded` enforces nothing. A context
  audit hook is a cost with no measured benefit.
- **Do not replace a Rig doctor check with a provider built-in.** They answer
  different questions: Rig doctor checks install state, manifests, provider
  config, parity, and truncation; the provider audits prompt quality and the
  memory files the current session loaded. Removing a doctor check because
  Claude Code has a command also breaks every non-Claude or older target.
- **Gate the hint, not the install.** A version check around one sentence is
  enough: no new dependency, and no failure when the command is absent.

---

## 14. File map

| Path | What it is |
|---|---|
| `templates/project/.opencode/plugins/*.ts` | Thin adapters, one per capability |
| `templates/project/.opencode/*/core.mjs` | Pure ESM decision/normalization cores |
| `tests/fixtures/opencode/*.py` | Pinned live probes, one per surface |
| `tests/fixtures/opencode/*.json` | Recorded payloads with provenance notes |
| `tests/test_opencode_*.bats` | Static, behavioural, and gated live tests |
| `install.sh` | Classifier, provenance, install gating, stealth exclusions |
| `templates/project/bin/rig` | Bootstrap allowlist, doctor checks, session commands |
| `docs/opencode-runtime-contract.md` | What the runtime does, version by version |
| `docs/opencode-parity-acceptance-matrix.md` | Authoritative per-capability status |
| `docs/opencode-mutation-contract.md` | Guard decision table and limits |
| `docs/opencode-lifecycle-adapter-plan.md` | Capability plan and observation-log documentation |

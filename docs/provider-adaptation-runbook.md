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

---

## 15. Pass 3 — prior art, known fixes, and version provenance

Pass 1 inventories a provider's surfaces. Pass 2 audits the dimensions the first
pass missed. Pass 3 answers a harder question, and no sprint may schedule provider
work before it is answered: **does this pain still exist, and is there already a
fix the Rig should package rather than rebuild?**

The method is desk research with a receipt per row. The 2026-12-06 pass is the
reference implementation; these five rows show the shape.

| Finding | Primary record | What the record establishes | Disposition |
|---|---|---|---|
| Codex loses state at compaction | #5957 and #4106, both open on 0.174.0 | The defect reproduces on the current stable pin | Still live; no fix to package |
| `AGENTS.md` support in Claude Code | Changelog 2.1.277; #6235 closed completed 2026-08-17 | Reads `AGENTS.md` when no `CLAUDE.md` exists | Solved; render one file, no converter |
| "Codex has no hook enforcement" | Codex hooks reference: eleven events, `PreToolUse` deny, `PreCompact`/`PostCompact` | Enforcement exists in the provider, not just in Claude Code | Solved in the provider; the gap is adapter coverage |
| Cline "YOLO disables hooks" | PR #13126, merged 2026-08-10; YOLO removed in 4.1.8 | The finding only reproduces on builds nobody runs | Solved; delete the finding, re-probe on 4.1.8+ |
| Cursor hook bypass "fixed in 3.22" | Forum thread 167719 (2026-08-07) and one vendor reply (2026-09-22); no release note | A promise, not a shipped fix | Unconfirmed; probe 3.33 before claiming either way |

Rules that make Pass 3 trustworthy:

- **A closed issue is not a fix.** Name the release that carries the behaviour,
  or say the fix is unconfirmed. "Closed" records the tracker's decision, not
  what a user's build does: #6235 and #34556 are closed *and* released;
  Cursor's 3.22 reply is a statement, not a release.
- **A fix needs two independent sources before a workaround is reliable.** The
  Cursor bypass is corroborated by the vendor forum thread plus an independent
  reproduction. A single blog post, a single vendor reply, or a repeated
  citation of one post is a lead, not a finding.
- **Label every row** `verified-doc` (a primary record read for the pass:
  changelog, release, tracker state, npm metadata, CVE), `reported` (credible
  secondary or a vendor statement about a future build), or `unverified` (a
  lead). The label describes the record, not the runtime.
- **Record provenance per finding**: the provider/package name, the version
  range where it was observed, the version that fixed it, the latest stable
  verified at pass time, and the exact build or checksum when the claim is
  runtime-specific. Record the package identity too — `opencode-ai` and
  `@opencode/cli` are different products, and a claim tested on the wrong one is
  false, not merely stale.
- **Distinguish provider version from model version.** A model regression can
  outlive several provider releases, and a provider fix can land without
  changing the model. "Fixed in 3.22" says nothing about the model behind it.
- **Close solved findings instead of carrying them.** The 2026-12-06 pass closed
  persistent memory (Claude 2.1.59), `AGENTS.md` (2.1.277), Codex lifecycle
  hooks, Claude's `PreCompact`/`PostCompact` events, cost visibility, AI review
  availability, the Cline YOLO finding, and secret-scanning engines. Each stayed
  in scope only for the part the vendor fix does not cover: portability,
  enforcement, cross-provider consistency, or proof.
- **Ask what the Rig adds.** If the vendor fix covers it end to end, close it.
  If the Rig would only repackage it, say so and do not build.
- **Pass 3 proves nothing at runtime.** No binary ran. Every surviving row is a
  doc claim until Pass 4 re-runs it, so a Pass 3 verdict is `build`, `build
  thin`, `package`, `watch`, or `close as solved` — never "supported".

---

## 16. Pass 4 — post-implementation proof

Pass 4 is the only pass that can back a user-facing claim. Re-run the probes
that produced the report against the **shipped** adapter, then compare the report
to what happened and record every divergence.

- **Probe the install, not the working tree.** Install into a throwaway project
  and also upgrade a project installed by the previous release. The upgrade path
  is where a shipped file goes missing while the source tree looks complete.
- **Reuse the original probe fixtures**, same isolation, same version pin, same
  mock model. A new probe written after the implementation tests the
  implementation's assumptions, not the report's.
- **Cover every surface you intend to claim.** One pass, four independent
  results:

| Surface | Re-run | Must include |
|---|---|---|
| Delivery | Install, then let the provider discover the generated commands/skills/instructions | The provider actually loads them; a different provider's install writes nothing |
| Enforcement | Drive a protected mutation through the provider's own tool path | A deny **and** an allow control in the same run; timeout and malformed-payload behaviour |
| Identity | Bind a root, a child, a fork, and a resumed fork; resolve without PID/branch/title | What the provider exposes, and an explicit statement of what it does not |
| Observation | Prompt/context, compaction, end, lineage | The durable key, and the live-only or replay limits that constrain it |

- **A unit test passing against a fixture is not Pass 4.** It proves the core's
  branch; it does not prove the runtime takes it. The failure modes in §1 —
  a normalizer nobody calls, a payload shape production never emits, a deny with
  no allow control — all passed their unit tests.
- **Unknown builds report `unknown`, never `supported`.** The version pin lives
  in the core and the plugin passes `supported` down (§5), so an unproven build
  produces no records. Doctor, the capability matrix, and release notes must use
  the same word: `unknown`. A blank matrix cell means `unknown`; it never means
  "works". `unknown` is a reportable state, not a failure to hide.
- **Log divergences, including the embarrassing ones.** Every mismatch between
  report and reality gets a row: the claim, what the shipped adapter did, the
  build, and the disposition — fixed, gated with narrower wording, or retracted.
  The retraction is an artifact; deleting the claim silently is how a matrix
  keeps saying "delivered" after the code stopped doing it.
- **Do not publish a provider row before its Pass 4 evidence exists.** A
  partial row names exactly what is missing (session binding, wrap, subagent
  control), not a category that is half delivered. No pass creates full parity;
  each surface ships or stays gated on its own.

---

## 17. Version pins and revalidation

Pin the channel, not `latest`, and record the package, version, and hash. Support
claims ride stable; canaries ride `latest`/preview and are recorded separately.

| Provider | Pin | Released | Record separately |
|---|---|---|---|
| Claude Code | **2.1.332** (`stable`) | 2026-11-24 | `latest`/`next` 2.1.337 (2026-12-04) as canary |
| Codex CLI | **[0.175.0](https://github.com/openai/codex/releases/tag/rust-v0.175.0)** (`stable`); [x86_64 Darwin package](https://github.com/openai/codex/releases/download/rust-v0.175.0/codex-x86_64-apple-darwin.tar.gz) SHA-256 `35674209c472b04fb458ca4d02f46652b29de25d537cd7eea3cf21b8031e3356` | 2026-12-09 | Installed here: `codex --version` → `0.174.0` (observed 2026-12-09); latest published prerelease by time: [0.176.0-alpha.10.1](https://github.com/openai/codex/releases/tag/rust-v0.176.0-alpha.10.1), published 2026-12-09 20:29 UTC; [x86_64 Darwin package](https://github.com/openai/codex/releases/download/rust-v0.176.0-alpha.10.1/codex-x86_64-apple-darwin.tar.gz) SHA-256 `03167332e368ed92e9eeb2aa4d1bc4c060923532c0d4300fb00a5446ee0228ef` |
| OpenCode | **`@opencode/cli@2.4.5`** (npm), GitHub `v2.4.5` | 2026-12-04 | `opencode-ai@1.19.6` is V1 (2026-11-17) — record the package name in every fixture |
| Gemini CLI | **0.72.0** | 2026-12-02 | preview 0.73.0-preview.2; nightly |
| Copilot CLI | **1.0.121** | 2026-12-04 | prerelease 1.0.122-1 |
| Cursor | desktop **3.33**; record `cursor-agent` and `grok` as separate components | 2026-12-06 | Hook `cursor_version` may differ from the desktop build — never infer one from the other |
| Cline | **4.1.8+** (YOLO removed) | 2026-08-11 (`reported`; PR #13126 merged 2026-08-10) | Pre-4.1.8 yolo/hook findings are obsolete |

- **One fixture per provider per surface.** Each fixture records provider,
  package, version, SHA-256, OS/arch, argv, the raw payload verbatim, a negative
  case, and a positive control. A fixture without a control cannot distinguish
  "blocked" from "never ran".
- **The pin is not the measurement.** §13's `/context all` observation was
  measured on Claude Code 2.1.333, while the stable pin is 2.1.332. Keep a claim
  at the build that was measured; do not migrate it to the pin without re-probing.
- **Revalidation date: 2026-12-06.** That is when the Pass 3 matrix was checked
  against primary records. Every row carries its own next check — a date or a
  named release trigger; the earliest date is 2027-01-15, review and
  verification rows land 2027-02-01, the rest within 2027-Q1 or at the next
  Codex 0.176 / Claude 2.2. A finding older than the current minor release is a
  lead, not a fact.
- **Re-probe on drift, not on a calendar alone.** A provider minor release, a
  changed package name, or a new hook payload field triggers Pass 4 for that
  surface. A calendar date with no probe is paperwork.

---

## 18. Blind spots

These are the classes a provider spike reliably omits. Mark each `covered`,
`partial`, `missing`, or `not applicable` with a reason; a missing dimension is a
gap, not a pass. Status below is the tree as of 2026-12-06.

| Blind spot | What to check | Status |
|---|---|---|
| **Legal / ToS / licensing** | Whether the provider permits automated agents and generated mirrors; trademark or licence constraints on generated files | `missing` — no provider ToS or redistribution review is recorded; generated artifacts are Rig-authored but that has not been checked per provider |
| **Privacy / data residency / telemetry** | What leaves the repo, to which endpoint, under which account; whether the Rig adds telemetry (it must not) | `partial` — the Rig ships no telemetry; no per-provider egress or residency audit exists |
| **Enterprise policy / MDM / admin controls** | Which surfaces an admin can disable (hooks, skills, extensions, MCP) and what the adapter does when they are disabled | `missing` — no probe of admin-disabled hooks, skills, extensions, or MCP |
| **Auth / quota / billing** | API key vs subscription vs seat; rate limits; behaviour on quota exhaustion | `partial` — probes use a loopback mock and no credentials, so no key/seat/quota-exhaustion path is exercised |
| **Model vs provider version** | Whether a finding is tied to the model, the harness, or both | `covered` as a rule — Pass 3 records both; the evidence behind the unverified-patch row is GPT-4o/Claude 3.7-era, so a model regression can outlive a provider fix |
| **Offline / air-gapped** | Whether install, upgrade, and the adapter need network access; what degrades safely | `partial` — install and upgrade are local; provider install and model calls need network; no air-gapped probe |
| **Uninstall cleanliness** | What is left behind — config blocks, hooks, generated files, manifests, backups — and whether the user can remove it | `missing` — there is no uninstall command; retired files are only removed during an upgrade, and no per-provider removal check exists |
| **Support burden / maintenance cost** | Version cadence, breaking-change rate, matrix size, named owner | `partial` — measured CI shard weights and the macOS subset exist; no adapter has a named owner and no support cap is published |
| **Provider-native fix risk** | Whether the provider is likely to ship the feature natively, making an adapter wasted or conflicting | `covered` — Pass 3's close-as-solved rule; review load collapsed to a diff budget, review bypass to a ruleset recipe, and cost visibility closed as solved rather than built |
| **Measurement bias / false consensus** | Self-report surveys, small-N studies, one post cited repeatedly, vendor marketing | `partial` — sources are labelled; several rows still rest on `reported` (orchestrator churn, secret-sprawl and slopsquatting figures) |
| **User segments** | Solo dev vs team vs enterprise vs OSS maintainer; a fix for one can be wrong for another | `missing` — findings are not segmented by user class |
| **Support-matrix explosion** | Providers × versions × platforms × tiers × provider sets; cap what is supported and say what is not | `partial` — a cap is proposed (first-class Claude/Codex, project-tier OpenCode, next Copilot/Gemini, later Cursor, next wave Qwen/Kiro/Cline, rest watch) but not published; no row until Pass 4 |
| **Extension / plugin signing** | Whether the provider requires signed or allowlisted extensions, and how a generated adapter is trusted | `partial` — Codex's per-hook trust gating is documented but not probed here; no signing or allowlist check exists for any provider |
| **Adapter observability** | Whether the user can tell the adapter is installed, loaded, and firing — a doctor check and a canary, not just docs | `partial` — per-surface doctor checks and `/rig-status --health` hook wiring exist (#902); no hook-health canary, so "installed and skipped" still looks healthy |
| **Data loss / recovery** | Config merge, worktree cleanup, destructive actions, rollback; the failure path is part of the adapter | `partial` — install backups, reports, and the crash journal exist; Cursor's worktree GC remains a live data-loss row on 3.33 |
| **Provider detection / blocking** | Whether the provider detects or blocks automation, or changes behaviour under a managed account | `missing` — no probe of automation detection or managed-account behaviour |
| **Cross-provider coexistence** | Duplicate hooks, shared instruction files, conflicting commands, one provider reading another's config | `partial` — docs are provider-labelled and doctor checks are per provider; duplicate-hook and precedence aggregation is not built, and Copilot/Cursor reading `.claude` surfaces is documented rather than probed |
| **Docs / claims drift** | Whether README and provider pages match the supported matrix | `partial` — `tests/test_docs_drift.bats` asserts specific claims; it has no generic link or `docs/INDEX.md` completeness check (#928 verification) |

The gap checklist also carries accessibility/localization (unaddressed: generated
prose and commands assume English and a POSIX shell) and revalidation expiry
(handled by §17's dates and triggers).

---

## 19. Corrections to prior claims

Four claims still circulating in planning docs, tickets, and release prose are
false or unproven against the current tree and the 2026-12-06 Pass 3 matrix. Use
the corrected form.

**1. "Codex has no hook enforcement."** False. The installer has shipped Codex
hooks since 1.28.0 (#530); `.codex/hooks/rig-adapter.sh` fails closed with exit 2
on `PreToolUse`, with the strict-decode fix from #862 (1.33.0), and the Codex
hooks reference documents eleven events including `PreToolUse` deny and
`PreCompact`/`PostCompact`. What is true is narrower: the Rig's *adapter
coverage* is partial, and enforcement parity is an adapter problem, not a
provider-capability boundary.

**2. "The Rig global layer is Claude-only."** False since 1.35.0 (#828). Codex
gets a Rig-owned brain at `$CODEX_HOME/rig/global.md` (default
`~/.agents/rig/global.md`), the four on-demand `rig-rules/` mirrored under the
same root, and one managed pointer block in `$CODEX_HOME/AGENTS.md` (default
`~/.codex/AGENTS.md`); Codex opens the brain from the pointer rather than
inlining it, and `AGENTS.override.md` still wins. The layer is declared in
`installer/capabilities.v1.json` as `global-codex-context`, doctor reports
`codex_global_brain` and `codex_global_brain_shadowed`, and global selection is
`claude`, `codex`, `both`, or `none`. What remains true: **OpenCode has no Rig
global layer** — `--global-agent opencode` exits 2, and OpenCode's discovery of
`~/.claude/skills` reaches skills only, never `~/.claude/CLAUDE.md`
instructions. Issue #928's provider-limit line still carries the old
Claude-only wording; the upgrade runbook, when written, must use this
correction rather than copy the ticket text.

**3. "Cline's YOLO mode disables hooks."** Obsolete. YOLO was removed in
**4.1.8** (PR #13126, merged 2026-08-10; release 2026-08-11 is `reported`), and
the SDK path never read it. Any pre-4.1.8 yolo/hook finding is obsolete; re-probe
on 4.1.8+ before scheduling an adapter. The same rule applies to every finding
whose affected range ends below the current pin: close it, do not roadmap it.

**4. "Cursor's 3.22 release fixed the hook bypass."** Unconfirmed. The only
record is a vendor forum reply dated 2026-09-22; no release note names the fix,
and Cursor publishes no per-release version changelog. The bypass itself is
corroborated on 3.15.6→3.21.16 by the forum thread and an independent
reproduction. Treat it as open until a probe on 3.33 passes, and never cite the
reply as a shipped fix.

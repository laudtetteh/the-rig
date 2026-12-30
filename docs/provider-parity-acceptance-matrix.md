# Cross-provider parity acceptance matrix

**Document class:** tracked Rig repository doc — planning artifact. **Date:** 2026-12-06; OpenCode pin revised 2026-12-07; precedence map added 2026-12-29. **Base:** `a410ddf`.
**Scope:** one row per provider or platform across the four independent Rig surfaces. This page is the cross-provider index; the [OpenCode parity acceptance matrix](opencode-parity-acceptance-matrix.md) remains the detail view for OpenCode and outranks this page for OpenCode claims.

> **This is not a support claim.** No cell below asserts that a provider works, that a hook fires, that a deny blocks, or that a snapshot loads. A cell records what a primary record says and labels how strong that record is. Every provider outside Claude Code, Codex, and the OpenCode project tier has no shipped adapter; `next`, `later`, `next-wave`, and `watch` are planning tiers, not promises. A support claim requires the post-implementation probe pass described in the provider adaptation runbook.

## 1. What this page is for

The provider spikes evaluated ten targets against four surfaces that fail independently: **Delivery**, **Enforcement**, **Identity**, and **Observation**. The first pass usually overstates one surface because another looked strong. This matrix keeps them separate so planning does not collapse into a single "supported" boolean.

It also carries **version provenance** per row: the build a desk claim came from, the current stable release, and whether a fix is confirmed. A finding older than the current minor release is a lead, not a fact.

Use it to answer three questions:

1. Which surface is missing for a candidate, and does that missing surface block the intended claim?
2. How strong is the evidence behind the row: vendor documentation, a secondary report, a lead, or nothing?
3. Which probe must run before the row can move?

## 2. How to read the matrix

### 2.1 Support tiers

| Tier | Meaning |
|---|---|
| `first-class` | Shipped and test-covered at project scope, with a global layer where the provider supports one. Claude Code and Codex are here today. |
| `project-tier` | Shipped for one pinned runtime at project scope only. Narrower than first-class; global delivery, wrap obligations, and unproven modes stay gated. OpenCode is here today. |
| `next` | Desk-approved as the next adapter target. No adapter code, no installer selection, no support claim. |
| `later` | Viable, but deliberately deferred behind a measurement or a stabilising dependency. |
| `next-wave` | Cheaper lifecycle adapter scheduled after the next target; shares the Claude-shaped contract family. |
| `watch` | Worth tracking; no adapter planned. |
| `platform` | A cross-provider platform lane, not a provider adapter. It changes which shell and filesystem the existing adapters can trust. |

### 2.2 Evidence labels

The labels are deliberately about the **record**, not about a fresh runtime probe.

| Label | What it means here |
|---|---|
| `verified-doc` | A primary record was read for this matrix: vendor documentation, a changelog, a tracked issue state, or a Rig acceptance record that points at checked-in fixtures. It means the record says this, not that it ran today. |
| `reported` | A credible secondary source, a vendor statement about a future build, or a lane claim not re-checked. |
| `unverified` | A lead. One source, inference from source code, or a contradiction between sources. |
| `absent` | No record was found. Absence of evidence is not evidence of absence, and is never rendered as "works". |

Where dimensions disagree, the evidence column names each one: `D` Delivery, `E` Enforcement, `I` Identity, `O` Observation.

### 2.3 Cell states

| State | Meaning |
|---|---|
| `documented` | A primary record describes a usable mechanism for this surface. It has not necessarily been exercised. |
| `partial` | The mechanism exists but is limited by mode, surface, version, or a named defect. The limit is stated in the cell. |
| `none` | The product documents no such mechanism. |
| `unknown` | No source establishes the mechanism, or the sources contradict each other. This word is used literally; an unknown cell is not a soft "yes". |

A cell never says "works", "supported", or "parity". Those words require the probe gate.

## 3. The matrix

Pin values are the 2026-12-06 desk snapshot. `Current stable` is the channel a support claim would ride; preview and nightly builds are canaries and are recorded separately.

| Provider | Tier | Delivery | Enforcement | Identity | Observation | Evidence status |
|---|---|---|---|---|---|---|
| **Claude Code** | `first-class` | `documented` — commands, skills, `CLAUDE.md`/`AGENTS.md`, global and project layers; shipped and test-covered. | `partial` — `PreToolUse` deny, protected paths, and commit policy shipped; hook firing is unproven on 2.1.337 and tracked as #6305. | `documented` — native `session_id` in payload and environment; resume-stable. Fork parentage is not established by this page. | `documented` — `PreCompact`/`PostCompact`, `SessionStart`/`SessionEnd`, `Stop`, usage and cost. | D verified-doc; E verified-doc; I verified-doc; O verified-doc |
| **Codex** | `first-class` | `documented` — skills, `AGENTS.md`, Rig-owned global brain and mirrored rules; shipped. | `partial` — eleven hook events with `PreToolUse` deny, but untrusted hooks are skipped silently at startup. | `documented` — `session_id` in hook payloads; resume and fork stability are not established by this page. | `partial` — `PreCompact`/`PostCompact` and `SessionStart: compact` exist; compaction still loses state (#5957/#4106 open on 0.174.0). | D verified-doc; E verified-doc; I verified-doc; O verified-doc |
| **OpenCode** | `project-tier` | `documented` — project delivery only, pinned V2; generated commands and skills installed. Detail: [OpenCode matrix](opencode-parity-acceptance-matrix.md). | `partial` — pre-write guard delivered for tested routes; commit policy, command shell-block bypass, and other modes stay gated. | `documented` — native `ses_` binding; runtime-reported fork/child parentage. No PID, title, branch, or transcript inference. | `partial` — prompt, compaction, end, and lineage observed; context injection, history replay, and wrap obligation gated. | D verified-doc; E verified-doc; I verified-doc; O verified-doc |
| **GitHub Copilot** | `next` | `partial` — CLI covers instructions, commands, and skills; VS Code is preview and narrower. Whether `.claude` hooks are honoured is contradicted by open issues #2338 and #4001. | `partial` — `preToolUse` deny is documented; timeout and malformed stdout fail open, a missing script or other non-zero exit fails closed for every tool call; VS Code preview. | `partial` — `sessionId` in every payload; `COPILOT_AGENT_SESSION_ID` is reported only; no parent session ID in any payload. | `partial` — fourteen event names; per-process only, no replay; `sessionEnd` has a 1.5 s budget; `preCompact` is notification-only. | D verified-doc; E verified-doc; I reported; O verified-doc |
| **Cursor** | `later` | `partial` — `CLAUDE.md` always loads; skills and commands are plain files; `.mdc` and `.md` rules diverge between the Agents Window and the TUI. | `partial` — blocking hooks are documented; effect is unverified; fail-open unless `failClosed`; three runtimes with different policies. | `partial` — `conversation_id`/`session_id` appear in hooks; in-band shell identity is unknown; fork produces a peer with no documented parent link. | `partial` — callback events only; no stream, replay, or ordering key; the TUI emits a different event set. | D verified-doc; E unverified; I unverified; O verified-doc |
| **Gemini CLI** | `next` | `partial` — `GEMINI.md`, commands, and skills; untrusted folders load no commands; the stealth `@$RIG_DIR` shim is silently dropped. | `partial` — eleven events with real pre-tool deny; the workspace policy tier is inert (#18186); timeout, crash, empty output, and exit 1 fail open. | `documented` — `session_id` in payload and `GEMINI_SESSION_ID`; resume-stable; `/clear` rotates mid-process; a subagent reports the parent ID. | `partial` — `PreCompress` is async and cannot block; `SessionEnd` is not awaited; `AfterModel` fires per streamed chunk. | D verified-doc; E verified-doc; I verified-doc; O verified-doc |
| **Qwen Code** | `next-wave` | `partial` — `QWEN.md`, `AGENTS.md`, rules, and skills; the command path is unverified; project rules require folder trust. | `partial` — Claude-shaped `PreToolUse` deny and exit 2 block; every other exit and unparseable stdout fail open; hooks are withheld without trust. | `partial` — `session_id` on every hook and `agent_id` in subagents; resume stability is unverified. | `documented` — roughly 25 events including `Pre/PostCompact` and `Subagent*`; no durable replay; `PostCompact` fires on success only. | D verified-doc; E verified-doc; I unverified; O verified-doc |
| **Kiro** | `next-wave` | `partial` — steering, root and nested `AGENTS.md`, skills, and one JSON file per hook; a bare headless run is V2, so hooks and compaction silently disappear without `--v3`. | `documented` — a `PreToolUse` command hook that exits non-zero blocks the call; timeout and crash behaviour is undocumented. | `partial` — `session_id` on `PreToolUse`, `PermissionRequest`, and `SubagentStop`; no parent-session field is documented. | `documented` — `SessionStart`/`SessionEnd` and `Pre/PostCompact` in CLI V3; IDE and Web expose subsets; mobile exposes none. | D verified-doc; E verified-doc; I verified-doc; O verified-doc |
| **Cline** | `next-wave` | `partial` — `.clinerules/`, `.cline/rules/`, `AGENTS.md`, and skills; the workflows path is unverified. | `partial` — `PreToolUse` `cancel` aborts the whole run, but CLI 3.0.76 disables hooks in yolo, its bare-prompt default; extension 4.1.8+ removed yolo and needs a re-probe. | `partial` — the file hook carries `taskId`, not `session_id`; whether `taskId` survives `--id` resume is unverified. | `partial` — `--json` emits run and tool events; `PreCompact` is not wired, so there is no compaction event. | D verified-doc; E verified-doc; I unverified; O reported |
| **Windows / WSL2** | `platform` | `partial` — WSL2 inherits the tested Linux contract; native Windows is absent (no CI job and no installer branch); Git Bash/MSYS2 is not yet supported. | `partial` — WSL2 inherits provider hooks; in Git Bash, CRLF can silently disable protected-path matching; native Windows has no enforcement path. | `partial` — WSL2 keeps `/tmp` and PID semantics inside one distro; crossing the WSL boundary degrades confidence and is unproven. | `partial` — per-tool logs land in a `/tmp` resolved by bash only; the log is unbounded and shared per user temp dir. | D verified-doc; E verified-doc; I verified-doc; O verified-doc |

## 4. Version pins and acceptance anchors

Pin the channel, not `latest`. Record the binary SHA-256, OS, and architecture with every probe. For shipped tiers the anchor is the Rig acceptance record; for desk rows it is the maintainer spike report summarised by this page.

| Provider | Pin at 2026-12-06 | Channel note |
|---|---|---|
| Claude Code | `2.1.332` stable | `latest`/`next` 2.1.337 (2026-12-04) is the canary; #6305 is open on it. |
| Codex CLI | `0.174.0` | Depth: alpha `rust-v0.176.0-alpha.26` (2026-12-06) is not a support target; alpha.9→alpha.26 added no new slash command. |
| OpenCode | `@opencode/cli@2.5.0` | V2 only, project tier. `2.5.0` is pinned after isolated runtime and four-adapter probes; `2.4.2`, `2.4.5`, and `2.4.6` remain tested exact releases. Other releases in the tested `2.4` or `2.5` minor lines are `untested`; other lines are unsupported (#985, #989, #1032). `opencode-ai@1.19.6` is V1. |
| GitHub Copilot CLI | `1.0.121` | Prerelease `1.0.122-1` and an `unstable` tag exist; the VS Code extension version is unverified. |
| Cursor | desktop `3.33` | Record `cursor-agent --version` and `grok version` separately; hook `cursor_version` may name a different component. |
| Gemini CLI | `0.72.0` | Preview `0.73.0-preview.2` and nightly are canaries. Pre-1.0, weekly churn. |
| Qwen Code | `0.29.5` | Auto-update defaults on; set `general.enableAutoUpdate=false` for probes. |
| Kiro | CLI `3.8.1`, IDE `1.6.32` | `--v3` is mandatory for hooks, compaction, and inclusion modes. |
| Cline | extension `4.1.8+`, CLI `3.0.76` | Separate binaries with separate hook paths and defaults; record both. |
| Windows / WSL2 | no single pin | Record `git --version`, `wsl --version`, `python3 -VV`, and the exact bash the provider spawns. |

## 5. Provider notes that do not fit a cell

- **Claude Code.** The support claim is real but the hook-firing bug is the one that undermines every gate: a post-upgrade no-op looks identical to an installed guard. The canary and doctor assertion are Wave 1 work, not a doc fix.
- **Codex.** Hook trust is a safety feature and a new silent-inert path. "Installed" and "skipped" must be distinguished by a canary, not by the absence of an error.
- **OpenCode.** The project tier is tested on `2.5.0` (pinned), `2.4.6`, `2.4.5`, and `2.4.2`; other `2.4.x`/`2.5.x` releases are `untested` — not supported, not a failure. Do not widen the claim to a whole minor line or unprobed modes: a patch release is not evidence, and adding a version to `TESTED_VERSIONS` requires the four probes. The detail view is authoritative over this row (#985, #989, #1032).
- **GitHub Copilot.** The coexistence question is unresolved, not merely "double-fire": dropped `.claude` nested hooks mean zero enforcement, honoured hooks mean duplicates plus a Windows fail-closed path that can deny every call. Probe before choosing an integration order.
- **Cursor.** Both Cursor surfaces import `.claude/settings.json` hooks by default, so an existing Rig install may already run the guard there — unmeasured, and possibly doubled. Enforcement is a mistake filter, not a security boundary.
- **Gemini CLI.** The recommended `GEMINI.md` shim is unsafe in stealth mode because imports must resolve inside the project root; the `@$RIG_DIR` lines vanish without a warning. Resolve this before any stealth delivery claim.
- **Qwen Code.** The cheapest credible lifecycle adapter, but the hook timeout unit has a `>=1000` heuristic that can silently turn 1000 seconds into one. Fixture the unit, not just the event.
- **Kiro.** The cleanest ownership model (one JSON file per hook) and the sharpest version trap: no `--v3` means the lifecycle surface is absent while the CLI still runs.
- **Cline.** Enforcement is mode-dependent and the default mode is the unsafe one on the CLI; the extension and CLI can drift independently. Never claim enforcement without naming the mode.
- **Windows / WSL2.** WSL2 is the recommended model because the Linux contract is already tested. Native Windows is not a port; it is a second product. CRLF is dangerous because it fails silently, not loudly.

## 6. Where the evidence lives

This page summarises maintainer provider and platform spike reports. Those reports are Rig docs: maintainer artifacts that are never shipped and are not present in a repository reader's checkout, so they are not linked here. They hold the desk research, version provenance, and probe definitions behind each row; this page is the shipped summary.

Shipped, linkable anchors:

- [OpenCode parity acceptance matrix](opencode-parity-acceptance-matrix.md) — the only per-capability acceptance record with fixtures.
- [OpenCode runtime contract](opencode-runtime-contract.md) — pinned runtime behaviour.
- [Provider adaptation runbook](provider-adaptation-runbook.md) — what "supporting a provider" means and the probe-first rule.
- [Provider-neutral project brain](provider-neutral-project-brain.md) — instruction-file load order and the neutral-brain question.

Vendor records cited by the rows, all read 2026-12-06 unless dated: Claude Code changelog and npm metadata; Codex hooks reference and releases; OpenCode V2 changelog and releases; GitHub Copilot hooks and CLI references; Cursor/Grok hooks and rules docs; Gemini CLI hooks reference and repository source at `v0.72.0`; Qwen Code hooks and settings docs; Kiro hooks, steering, and headless docs; Cline CLI, rules, and plugin docs; Windows and WSL documentation. The exact URLs and dates are recorded in the maintainer spike reports.

## 7. Open unknowns that block a claim

Each row names the probe that would close it. These are planning blockers, not backlog wishes.

| Provider | Unknown | Probe that closes it |
|---|---|---|
| Claude Code | Whether hooks fire on the claimed stable build (#6305). | Install a counting `PreToolUse`, run one tool call, and assert the canary line appears on `2.1.332` and `2.1.337`. |
| Codex | Whether a hook is trusted and firing, not merely installed. | Run with a deliberately untrusted hook and with a trusted one; record the startup diagnostic and the fire count. |
| OpenCode | Whether a later V2 release preserves the tested contract. | Re-run the runtime and four adapter probes against that exact release and diff raw payloads against the `2.5.0` record before adding it to `TESTED_VERSIONS`. |
| Copilot | Whether `.claude` nested hooks are dropped, honoured, or fail closed. | Claude-only install plus a counting hook, one Copilot tool call; then a native `.github/hooks` counter. |
| Cursor | Whether a documented deny actually blocks on each of the three runtimes. | Deny plus allow control for write and shell on Agents Window, `grok`, and `cursor-agent`; include crash, timeout, and malformed stdout. |
| Gemini CLI | Whether the stealth shim loads any Rig rule. | `/memory show` in a stealth-style project; count each rule and each raw absolute `@` import line. |
| Qwen Code | Whether `session_id` is stable across resume and different on fork. | Capture start, resume, `/branch`, compact, and subagent payloads; assert equality and inequality. |
| Kiro | Whether timeout and crash block or allow. | Deny, allow, exit 3, sleep past the 60 s timeout, malformed stdout; record the result per case. |
| Cline | Whether enforcement survives the default bare-prompt mode and `--id` resume. | Mode matrix (`--act`, `--plan`, `-p`, `-i`, bare) with a deny hook; capture `taskId` before and after resume. |
| Windows / WSL2 | Whether protected paths still match after CRLF and path-dialect conversion. | Seed a CRLF policy entry, run `rig doctor`, then attempt the protected write from Git Bash; repeat from a subdirectory. |

## 8. Instruction, skill, and agent precedence

This section is the consolidated precedence map for the three delivered
provider targets. It is descriptive reference only: it does not widen any cell
in §3, does not claim parity, and does not make a support claim. The current
project brain remains `CLAUDE.md` for all three providers; the
[provider-neutral project brain](provider-neutral-project-brain.md) spike is a
design proposal, not a shipped `.rig/project.md` generator. The architecture
view with links lives at
[how-it-works — provider instruction and asset precedence](how-it-works.md#provider-instruction-and-asset-precedence).

| Provider | Instruction precedence (broad → specific) | Rig project delivery | Native/user-owned and limits |
|---|---|---|---|
| **Claude Code** | Managed policy memory; user instructions (`~/.claude/CLAUDE.md`, `~/.claude/rules/`); project `./CLAUDE.md` or `./.claude/CLAUDE.md`; local project instructions. Closer directory files load later and take instruction priority. | Canonical commands at `.claude/commands/rig-*.md`; Rig-emitted project agent at `.claude/agents/code-reviewer.md` (installed with the command set); global `~/.claude/skills/<name>/SKILL.md`, `~/.claude/CLAUDE.md`, on-demand `~/.claude/rig-rules/`, and global upgrade command. `.claude/skills/<name>/SKILL.md` is a provider convention only; Rig ships no project Claude skills. | Concatenated instructions are context, not enforced configuration. `.claude/agents/code-reviewer.md` is the only Rig-emitted agent; user-added agents under `.claude/agents/**` are provider-native and not Rig-emitted. Hook-firing verification remains #6305. |
| **Codex** | `$CODEX_HOME/AGENTS.override.md` if present, else `$CODEX_HOME/AGENTS.md` (default `~/.codex`); project root to working directory, one file per directory preferring `AGENTS.override.md`, then `AGENTS.md`, then configured fallback `CLAUDE.md`. Closer files load later. | Global `AGENTS.md` at the instruction root (default `~/.codex/AGENTS.md`) carries a pointer block to `$CODEX_HOME/rig/global.md` and `$CODEX_HOME/rig-rules/` when `CODEX_HOME` is set, or `~/.agents/rig/global.md` and `~/.agents/rig-rules/` when unset; project skills at `.agents/skills/rig-*/SKILL.md`; hooks at `.codex/hooks.json` and `.codex/hooks/rig-adapter.sh`. Project `CLAUDE.md` loads through the fallback. | Project `.codex/config.toml` cannot override machine-local provider, auth, profile, notification, telemetry, or model-provider keys. `AGENTS.override.md` and `AGENTS.md` shadow the fallback brain and are never overwritten. |
| **OpenCode** | Project root to working directory: each `AGENTS.md` loads once and suppresses same-directory `CLAUDE.md`; with no `AGENTS.md` and no explicit `instructions`, default `CLAUDE.md` fallback loads once per directory; explicit project `instructions` may name files. `$XDG_CONFIG_HOME/opencode` is lowest priority. | Project-only pinned V2 tier: generated `.opencode/commands/rig-*.md`, `.opencode/skills/rig-*/SKILL.md`, and `.opencode/plugins/rig-*.ts`; user `opencode.json`/`opencode.jsonc`, user plugins, and MCP are left alone. | Verified only in the exact `--standalone run` project modes. Global `AGENTS.md` loads; `~/.claude/CLAUDE.md` is not read; `~/.claude/skills` is visible incidentally. TUI instruction loading, global precedence, and instruction reload are unverified. `AGENTS.md` can shadow the Rig brain. |

**Skills and invocation controls.** Provider frontmatter is not uniform.
Canonical Rig command bodies carry no provider marker; generated Codex and
OpenCode Rig skills emit `name` and `description` frontmatter. Provider-specific
invocation controls exist only where that provider and version document them
(for example Claude Code skill frontmatter keys such as
`disable-model-invocation` and `user-invocable`), so a generated mirror must
not be assumed to inherit one and no cross-provider parity is claimed. The Rig inventory
command reports manifest-recorded files and saved layer selection, not
host-native selector visibility.

**`.agents/agents` decision — deferred, not emitted.** Rig does not create,
install, or list `.agents/agents/**` files, and no installer or command change
accompanies this section. Agent-directory emission stays deferred pending a
provider/trust/precedence probe: which providers discover project agents under
`.agents/agents`, how that path orders against `.claude/agents` (which carries
the Rig-emitted `code-reviewer.md` plus any user-added agents) and provider
native locations, and how provider hook/trust rules treat it. Until probed,
existing `.agents/agents/**` content is user-owned executable-adjacent
repository content covered by the trust checklist in
`templates/project/.rig/rules/security.md`; do not claim support, precedence,
or parity for it.

## 9. Revalidation

Revalidate this matrix when a provider ships a minor release, when a listed issue closes, or at the next release review, whichever comes first. Re-run the probe named in §7 before moving a cell to `documented`; re-run the full four-surface pass before moving a tier. Never widen a tier because a vendor shipped a feature: the tier moves when the Rig adapter and its fixtures move.

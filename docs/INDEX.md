# Docs index

Documents a reader of this repository needs live here: architecture, configuration,
decisions, incident lessons, provider contracts, and the evidence behind them. One-off
material — research, sprint plans, audits, reviews, status reports — belongs in the
external Rig docs directory (`$RIG_DIR/docs/`, resolved through `.rigpath`), which lives
with the Rig's own files rather than these project docs. A document that only informs the
session that produced it is not a repo doc. Every tracked file here needs a row below,
and the row is its required reference: add it with the file, and update it when the
file's scope changes. The index itself is the only exception. See
[`customizing.md` — Where documents go](customizing.md#where-documents-go).

| File | What it covers |
|---|---|
| [`how-it-works.md`](how-it-works.md) | End-to-end architecture: components, data flow, install mechanics, upgrade strategy |
| [`glossary.md`](glossary.md) | Short definitions of Rig storage, identity, manifest, checkpoint, obligation, and provider adapter terms |
| [`customizing.md`](customizing.md) | Configuring and extending The Rig: hooks, commands, rules, settings, tracking modes |
| [`command-prefix-audit.md`](command-prefix-audit.md) | Per-reference decisions for the #715 public command and skill prefix migration |
| [`rig-dir-path-audit.md`](rig-dir-path-audit.md) | Line-level root decisions for unambiguous paths in shipped guidance (#720) |
| [`decisions.md`](decisions.md) | Key design decisions with rationale and tradeoffs — read before changing core behaviour |
| [`lessons-learned.md`](lessons-learned.md) | Real incidents and the changes they drove — append-only historical record |
| [`troubleshooting.md`](troubleshooting.md) | Symptoms, causes, and fixes for common issues |
| [`agent-install.md`](agent-install.md) | Non-interactive and scripted installation patterns |
| [`provider-neutral-project-brain.md`](provider-neutral-project-brain.md) | Spike for moving provider-neutral project context away from a Claude-named canonical file |
| [`provider-adaptation-runbook.md`](provider-adaptation-runbook.md) | How The Rig was adapted to a new provider: runtime surface map, probing playbook, installer/doctor checklists, gotcha catalogue, a porting checklist for the plug-and-play project, and a reviewer's checklist for provider work |
| [`opencode-runtime-contract.md`](opencode-runtime-contract.md) | What the pinned OpenCode V2 `2.4.2` runtime actually does: process, config, plugin API, identity, events, permissions — version by version |
| [`opencode-parity-acceptance-matrix.md`](opencode-parity-acceptance-matrix.md) | Authoritative per-capability OpenCode status: what is delivered, what is gated, and the evidence for each |
| [`opencode-mutation-contract.md`](opencode-mutation-contract.md) | Pre-write guard decision table, protected-path rules, and the documented limits of shell detection |
| [`opencode-lifecycle-adapter-plan.md`](opencode-lifecycle-adapter-plan.md) | Capability plan, observation-log schema and retention note |
| [`opencode-lifecycle-evidence.md`](opencode-lifecycle-evidence.md) | Recorded lifecycle observations behind the runtime contract |
| [`opencode-lifecycle-events-evidence.md`](opencode-lifecycle-events-evidence.md) | Recorded event-stream observations used by the lifecycle consumer |
| [`opencode-installed-delivery-evidence.md`](opencode-installed-delivery-evidence.md) | Recorded evidence that generated commands and skills are delivered and discovered by the pinned runtime |
| `features/README.md` (optional) | Local feature documentation index, present when feature docs are installed |
| [`release-verification.md`](release-verification.md) | Hosted CI gates required before tagging a release |
| [`rig-gaps-triage-2026-11-07.md`](rig-gaps-triage-2026-11-07.md) | Preliminary cross-project Rig gap inventory and source references |
| [`rig-gaps-impact-review-2026-11-07.md`](rig-gaps-impact-review-2026-11-07.md) | Validated implementation candidates, impact assessment, and sequencing |

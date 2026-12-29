# Docs index

This index lists **repository docs** only: tracked, shipped documentation such as
`README.md`, `docs/**`, and `docs/features/**`. Maintainer audits and plans under
`$RIG_DIR/docs/**` are **Rig docs** and never ship; session-continuity files under
`$RIG_DIR/memory/**` are **Rig memory**, not documentation; comments and help text
inside `templates/**` and `install.sh` are **shipped template prose** and are
reviewed as product text. See the [glossary](glossary.md) for the classes and the
rule to name them.

Documents a reader of this repository needs live here: architecture, configuration,
decisions, incident lessons, provider contracts, and the evidence behind them. Every
tracked file needs a row below, and the row is its required reference: add it with the
file, update it when the file's scope changes. The index itself is the only exception.
Where new material belongs, and the grandfathering rule for audits already tracked
here, is in [`customizing.md` — Where documents go](customizing.md#where-documents-go).

| File | What it covers |
|---|---|
| [`how-it-works.md`](how-it-works.md) | End-to-end architecture: components, data flow, install mechanics, upgrade strategy |
| [`secret-redaction-pilot.md`](secret-redaction-pilot.md) | Opt-in Claude-only stateless tool-output secret masking: usage, patterns, fail-visible "not redacted" behavior, threat model, and residual limits |
| [`rig-lanes.md`](rig-lanes.md) | Multi-lane board operation: `/rig-lanes` flags, board files, refill rule, composition with scope-to-ship, `/rig-sprint`, and `/rig-watch-ci`, provider scope, and the `gh` requirement (#1068) |
| [`rig-watch-board.md`](rig-watch-board.md) | Board queue classification, review gate, work orders, and ordered merges |
| [`brain-injection-budget.md`](brain-injection-budget.md) | Always-on brain budget: before/after injected sizes, the core/on-demand split, and the checks that enforce it (#798/#799) |
| [`glossary.md`](glossary.md) | Short definitions of Rig storage, identity, manifest, checkpoint, obligation, provider adapter, and documentation-class terms |
| [`naming-conventions.md`](naming-conventions.md) | Component naming rules, families, current mapping, review/verify/audit ladder, and migration/retirement policy (#1146) |
| [`customizing.md`](customizing.md) | Configuring and extending The Rig: hooks, commands, rules, settings, tracking modes |
| [`install-state-and-migrations.md`](install-state-and-migrations.md) | Per-layer `.rig-state.json` schema v1, its relationship to `install-targets.json` and the manifest sidecar, and the ordered migration runner (#924/#925) |
| [`upgrade-runbook.md`](upgrade-runbook.md) | Operator runbook for upgrades: strategies and defaults, report/backup locations, conflict reports and `ours`/`markers`, recovery, rollback, exit codes, baseline-refusal causes (including the #963 baseline-render causes), and provider limits (#928) |
| [`plan-apply.md`](plan-apply.md) | `rig apply --plan` (hash, staleness, review refusal, post-state verification, exit codes) and `doctor --explain` (recorded evidence chains) (#1107) |
| [`uninstall.md`](uninstall.md) | `rig uninstall`: the dry-run plan, `--confirm <plan_sha256>` quarantine-first actuator, flags, exit codes, evidence rules (baseline + manifest, no guessing), `--keep-data`, external tracking, and what remains open on #1075 |
| [`rig-tips.md`](rig-tips.md) | Rig tips: delivery providers, the `--list`/`--show`/`--reset` entry points, controls, the trigger model, and the per-command coverage matrix (#722) |
| [`rig-vibe.md`](rig-vibe.md) | The machine-wide voice: state file and fallback, `rig-vibe` CLI, the cast and intensity contract, and per-provider injection (#1074) |
| [`session-retention.md`](session-retention.md) | Provider-native session retention: `rig-session-retention` CLI, Claude user-level `cleanupPeriodDays` config safety, Codex/OpenCode archive/restore/delete limits, and token-bound preview/confirm (#1165) |
| [`command-prefix-audit.md`](command-prefix-audit.md) | Per-reference decisions for the #715 public command and skill prefix migration |
| [`rig-dir-path-audit.md`](rig-dir-path-audit.md) | Line-level root decisions for unambiguous paths in shipped guidance (#720) |
| [`decisions.md`](decisions.md) | Key design decisions with rationale and tradeoffs — read before changing core behaviour |
| [`lessons-learned.md`](lessons-learned.md) | Real incidents and the changes they drove — append-only historical record |
| [`troubleshooting.md`](troubleshooting.md) | Symptoms, causes, and fixes for common issues |
| [`agent-install.md`](agent-install.md) | Non-interactive and scripted installation patterns for Claude Code, Codex, and OpenCode |
| [`provider-neutral-project-brain.md`](provider-neutral-project-brain.md) | Spike for moving provider-neutral project context away from a Claude-named canonical file |
| [`provider-adaptation-runbook.md`](provider-adaptation-runbook.md) | How The Rig was adapted to a new provider: runtime surface map, probing playbook, installer/doctor checklists, gotcha catalogue, a porting checklist for the plug-and-play project, and a reviewer's checklist for provider work |
| [`provider-parity-acceptance-matrix.md`](provider-parity-acceptance-matrix.md) | Cross-provider parity index: one row per provider and platform across delivery, enforcement, identity, and observation, with support tiers, evidence labels, version pins, and the probe that closes each unknown |
| [`opencode-runtime-contract.md`](opencode-runtime-contract.md) | What the pinned OpenCode V2 `2.5.0` runtime actually does: process, config, plugin API, identity, events, permissions — version by version |
| [`opencode-parity-acceptance-matrix.md`](opencode-parity-acceptance-matrix.md) | Authoritative per-capability OpenCode status: what is delivered, what is gated, and the evidence for each |
| [`opencode-mutation-contract.md`](opencode-mutation-contract.md) | Pre-write guard decision table, protected-path rules, and the documented limits of shell detection |
| [`opencode-lifecycle-adapter-plan.md`](opencode-lifecycle-adapter-plan.md) | Capability plan, observation-log schema and retention note |
| [`opencode-lifecycle-evidence.md`](opencode-lifecycle-evidence.md) | Recorded lifecycle observations behind the runtime contract |
| [`opencode-lifecycle-events-evidence.md`](opencode-lifecycle-events-evidence.md) | Recorded event-stream observations used by the lifecycle consumer |
| [`opencode-installed-delivery-evidence.md`](opencode-installed-delivery-evidence.md) | Recorded evidence that generated commands and skills are delivered and discovered by the pinned runtime |
| `features/README.md` (optional) | Local feature documentation index, present when feature docs are installed |
| [`reports/issue-1215-revalidation.md`](reports/issue-1215-revalidation.md) | Issue #1215 revalidation: sticky wrap and post-merge marker root causes and repro evidence against base `408dca3` |
| [`release-verification.md`](release-verification.md) | Hosted CI gates required before tagging: the aggregate `ci gate`, exact provider contexts, and the up-to-date combined-result rule (the merge queue is API-blocked) (#1060, #1077) |
| [`ci-performance.md`](ci-performance.md) | Measured CI cost after the 19-shard recalibration: p50/p90 queue wait and per-PR wall time, the 20-job concurrency ceiling behind the two-wave matrix, and what #1077 still needs (#1077) |
| [`upgrade-reproducibility-matrix.md`](upgrade-reproducibility-matrix.md) | Design spec for the upgrade reproducibility matrix: the axes, sampled cases, assertions, and required-check list that make upgrade behaviour provable across versions, tracking modes, provider sets, and customization classes |
| [`review-independence.md`](review-independence.md) | GitHub ruleset, CODEOWNERS, and agent-identity checks for review independence — what they enforce, and the limit that only `/rig-verify` covers (#994) |
| [`rig-gaps-triage-2026-11-07.md`](rig-gaps-triage-2026-11-07.md) | Preliminary cross-project Rig gap inventory and source references |
| [`rig-gaps-impact-review-2026-11-07.md`](rig-gaps-impact-review-2026-11-07.md) | Validated implementation candidates, impact assessment, and sequencing |
| [`research/persona-framing-review-yield.md`](research/persona-framing-review-yield.md) | Measured null: lens and expert-credential framing did not improve review yield (#826), plus the corpus, harness, and cost estimate for a re-run |

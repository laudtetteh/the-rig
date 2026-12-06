# OpenCode lifecycle adapter plan (#752)

Status: **Capabilities 1-6 delivered as bounded, project-only adapters; end
retirement through `session reconcile`, but a wrap obligation, commit policy,
subagent control, and global delivery remain gated.** OpenCode stays project-only. The shipped adapters enforce
pre-write protection (Cap 1), bind and resolve the native session (Cap 2),
observe prompt admission, context snapshots, and compaction (Caps 3 and 4), and
observe durable end and subagent lineage (Caps 5 and 6) for the exact V2 `2.4.2`
runtime. No adapter injects compaction into the model context, runs a wrap
obligation, controls a subagent, or delivers to the global tier. The
`rig-lifecycle` adapter does deliver at most one bounded contextual tip per
session through the proven `context` hook (#897). The
machine-readable status is [`installer/opencode-capabilities.json`](../installer/opencode-capabilities.json).

## Goal

Implement an author-owned, version-pinned OpenCode lifecycle adapter for exact
V2.4.2 only, beginning with **Capability 1: pre-write enforcement**. Do not
implement, advertise, or test capabilities beyond the evidence available.

## Capability matrix (current)

| Capability | Status | Evidence |
|---|---|---|
| Exact version/API fail-closed gate | Supported project tier | runtime-evidence.json, probe-runtime.sh |
| Mutation interception (selected calls) | Gated (research only) | plugin-contract.sh, external-rig-mutation-contract.py |
| Capability 1: pre-write enforcement | **Delivered for V2.4.2** | `templates/project/.opencode/`, `guard-contract.sh`, `test_opencode_guard_adapter.bats` |
| Protected paths / commit policy | Pre-write paths delivered; commit policy gated | adapter rules; commit-policy parity not implemented |
| Static permission behavior | Gated | config parsed only |
| Native session identity (binding) | **Delivered for V2.4.2** | `rig-session.ts`, session-binding-contract.py, identity-lineage-contract.py |
| Session consumers (exact resolution) | **Delivered for V2.4.2** | bind, exact resolve, end consumption, explicit reap; automatic wrap remains gated |
| Lifecycle events (prompt/context + compaction observation) | **Delivered** | `rig-lifecycle.ts`, prompt-compaction-contract.py |
| Contextual tips (one per session) | **Delivered for the tested standalone mode** | `rig-lifecycle.ts`, delivery-breadth-contract.py (#897) |
| Durable end and lineage observation | **Delivered** | `rig-observer.ts`, end-observer-contract.py |
| End consumption (record retirement) | **Delivered** | `bin/rig session reconcile` retires the matching bound record |
| Wrap obligation | Gated | no automatic checkpoint/wrap obligation is installed |
| Subagent control policy | Gated | control surface proven by #785; no Rig policy installed |
| Global delivery | Gated | no fixture |
| TUI/model execution | Gated | API only |

## Capability 1 scope (first slice)

Capability 1 is **pre-write enforcement only**. It must not advertise or imply
session, wrap, retry, compaction, subagent, or protected-path parity beyond the
exact paths and modes it proves.

- Exact V2.4.2 version/API fail-closed gate.
- Target extraction for `edit`, `write`, `patch`, and `shell`.
- Native deny for every mutation-capable path.
- Multi-target patch denial if any protected target is present.
- Malformed payload, path alias, symlink/FIFO/race handling.
- Tests: positive/negative, target extraction, native blocking, malformed
  payloads, path aliases, multi-target patches, shell mutations.
- Update `tests/.ci-shard-weights.json` for any new test files.
- Keep all other capabilities visibly uninstalled in doctor/preflight/docs.

## Explicit non-goals for Capability 1

- Capability 1 alone binds no session and persists no OpenCode session record;
  Capability 2 ships those separately.
- Capability 1 claims no durable end/wrap/subagent behavior.
- Capability 1 delivers nothing to the global tier.
- Capability 1 proves no static-permission parity.
- No claim that shell parsing is authoritative unless proven.
- No unrelated neutral-brain migration.

## Dependency surface audit (Capability 1)

- Upstream inputs: OpenCode V2.4.2 binary, plugin API, `execute.before` event
  payload, project `opencode.jsonc`, fixture harnesses, protected-path rules,
  `templates/project/.rig/rules/protected-paths.txt`.
- Downstream dependents: `bin/rig doctor`, preflight, install/upgrade, generated
  artifacts, docs, tests, CI.
- Generated artifacts: any shipped plugin template, manifest entries, generated
  command/skill parity.
- Install/upgrade: fresh + existing project, stealth/repo/local/external, Claude/
  Codex/OpenCode targets, rollback.
- Cross-agent parity: Claude/Codex unchanged; OpenCode capability reported
  independently.
- Persistent state: no session records in Capability 1.
- Validation hooks: focused Bats, command-lint, generated parity, hosted CI,
  independent review, corroboration. No full local `bats tests/`.

## Runtime evidence required before implementation

- Exact version/API contract from fixtures.
- Complete mutation-target inventory for all supported modes.
- Native deny behavior for each mutation path.
- Malformed payload and path alias behavior.
- Multi-target patch denial.
- Shell command target visibility limits (raw command only unless parsed targets
  are proven).

## Capability 1 target inventory (from evidence)

Mutation-capable paths observed or candidate. Capability 1 must handle all of
these before claiming pre-write enforcement:

- `write` with a single `path`/`filePath`/`file`/`target`.
- `edit` with a single `path`/`filePath`/`file`/`target`.
- `patch` / `apply_patch` when offered by the runtime; absence in one request is
  not runtime-wide proof.
- `shell` with a raw command string containing one or more paths.
- Multi-target shell commands.
- Multi-target patches.
- Malformed payloads (missing tool, missing args, wrong types).
- Path aliases (relative, `~`, symlink, FIFO, race).
- External `$RIG_DIR` paths.
- In-repo protected paths from `templates/project/.rig/rules/protected-paths.txt`.

Capability 1 must not assume parsed shell targets are available. If only raw
command text is visible, denial must use conservative string/path detection and
remain explicitly incomplete for shell parsing.

## Capability 1 test design

Positive:
- exact version accepted
- exact API contract accepted
- protected in-repo write denied
- protected external `$RIG_DIR` write denied
- protected edit denied
- protected shell command denied
- multi-target patch denied when any target is protected

Negative:
- unknown version rejected
- malformed payload rejected
- path alias/symlink/FIFO/race rejected
- non-protected allowed write succeeds
- no mutation on denied call
- plugin not registered for non-V2.4.2

Required checks:
- target extraction for each tool
- raw command visibility for shell
- no parsed-target assumption for shell
- fail-closed on unknown event shape
- no lifecycle/session claim
- no protected-path parity claim beyond tested paths

## Capability 1 delivered

Shipped artifacts:

- `templates/project/.opencode/plugins/rig-guard.ts` — the only plugin entry. It
  reads `ctx.app.version`, resolves `.rigpath`/`.rig`, loads project protected
  rules, and registers one `execute.before` hook.
- `templates/project/.opencode/rig-guard/core.mjs` — plain ESM decision logic
  (version pin, rule expansion, target extraction, path canonicalization,
  symlink-ancestor resolution, shell tokenization, patch headers).
- `tests/fixtures/opencode/guard-contract.sh` — isolated exact-version live
  fixture using the shipped files and the shipped `protected-paths.txt`.
- `tests/test_opencode_guard_adapter.bats` — static, unit, and gated live tests.
- `bin/rig doctor` — `opencode_guard_adapter` reports presence and manifest
  ownership independently of the lifecycle/global capability advisory.

OpenCode commands and skills are **generated at install time** from
`templates/project/.claude/commands/*.md` by `installer/generate-opencode-*.py`,
exactly like the Codex tree. No rendered OpenCode command or skill is checked
into `templates/`; the guard's and the lifecycle observer's source files are shipped, and
`tests/test_template_parity.bats` fails if untracked build output reappears
under `templates/`.

Verified behavior in the exact V2.4.2 standalone runtime (2026-11-30):

| Case | Result |
|---|---|
| `write` to in-repo `CLAUDE.md` | denied; file unchanged |
| `write` to an allowed `src/` path | allowed; file created |
| `edit` of in-repo `CLAUDE.md` | denied; original preserved |
| `shell` writing `CLAUDE.md` | denied; file unchanged |
| `shell` writing external `$RIG_DIR/processes/` | denied; file absent |
| `write` with no target field | denied as uninspectable |

Unit coverage additionally proves relative aliases, `$RIG_DIR` expansion,
symlink-ancestor escapes (including `..` through a symlink ancestor, resolved
at the OS destination rather than the lexical parent — see
`tests/test_opencode_guard_adapter.bats`), multi-target patches with one
protected target, unparseable patches, unknown versions (conservative denial),
and unknown tools (no denial).

Limits kept explicit: shell targets are detected conservatively from the raw
command, not from a parsed authoritative target list, so a shell command that
merely reads a protected path is refused as well. FIFO/race behavior is not
proven. Commit-policy parity, end consumption, wrap obligations, subagent
control, global delivery, and TUI/model execution remain gated. Session binding,
exact resolution, and prompt/context, compaction, durable-end, and lineage
observation are delivered by their own adapters.

## Release stance

Capability 1 is eligible for release after exact-head CI and the normal review
gates pass. Wrap obligations remain gated. Plugin-level subagent control is a
proven runtime surface (#785), but no wait/steer/cancel policy is installed and
none may be described as delivered while these adapters are observe-only.
## Observation log

The prompt/context and compaction observer appends to
`$RIG_DIR/memory/opencode-lifecycle.jsonl` by default (one JSON object per
line). `RIG_OPENCODE_LIFECYCLE_LOG` overrides the location; the live probe uses
that to keep its output in a temporary directory. The file rotates to
`opencode-lifecycle.jsonl.1` once it reaches 1 MiB, so one long session cannot
grow it without bound. Each line carries `time`, `kind`, `sessionID`, and the
normalized payload: for prompt admission the prompt text and delivery mode, for
context the model/agent/system/message identifiers and tool names, for
compaction the reason and, on `delta`, the streamed compaction text.

**It contains conversation content.** Prompt text and compaction deltas are
recorded verbatim, which means anything a user or model typed can appear in
this file. Treat it as sensitive, keep it out of commits and shared logs, and
prune it like other `$RIG_DIR/memory/` diagnostics.

## Session end consumption and stale records

The event observer appends a durable `session.deleted` record to
`$RIG_DIR/memory/opencode-observations.jsonl`. That record is a signal, not a
transition by itself. `bin/rig session reconcile` consumes the file, matches
each end to the one bound active record with that native ID, and marks it
`inactive` with `end_reason: opencode_session_deleted` plus evidence (signal,
observation time, and durable key). The observer runs this command after
appending an end, and it is also safe to run manually:

```bash
bin/rig session reconcile --dry-run --json
bin/rig session reconcile --json
```

It is idempotent: a second observation of the same end is a no-op, an unknown
native ID is ignored, and a record created after the observation is never
touched. Idle, execution success, and a missing active session are not ends.

For records that have no end signal at all (for example a TUI or background
session that never produced `session.deleted`), use the explicit operator
command. It never deletes a record and never touches one whose recorded PID is
alive, whose native ID the current process still reports, or that resolves as
the current session:

```bash
bin/rig session reap --older-than 30 --dry-run --json
bin/rig session reap --older-than 30 --acknowledge --json
```

`--dry-run` lists each eligible record with its age and evidence. A real run
marks eligible records `inactive` with `end_reason: reaped_stale` and appends a
private audit line to `$RIG_DIR/memory/session-reap-audit.jsonl`. Native IDs
appear only with `--verbose`.

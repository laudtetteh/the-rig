# OpenCode lifecycle adapter plan (#752)

Status: **design + scope only**. No adapter is installed. OpenCode remains project-only
and capability-gated until the acceptance below passes.

## Goal

Implement an author-owned, version-pinned OpenCode lifecycle adapter for exact
V2.4.2 only, beginning with **Capability 1: pre-write enforcement**. Do not
implement, advertise, or test capabilities beyond the evidence available.

## Capability matrix (current)

| Capability | Status | Evidence |
|---|---|---|
| Exact version/API fail-closed gate | Supported project tier | runtime-evidence.json, probe-runtime.sh |
| Mutation interception (selected calls) | Gated | plugin-contract.sh, external-rig-mutation-contract.py |
| Protected paths / commit policy | Gated | no complete target inventory |
| Static permission behavior | Gated | config parsed only |
| Native session identity | Gated | bounded ses_/child/fork + one continuation |
| Session consumers | Gated | no OpenCode persisted-session integration |
| Lifecycle events/retry | Gated | execute.before only; retry/order/idempotency unproven |
| Durable end/wrap/subagents | Gated | no true end signal |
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

- No session binding or persisted OpenCode session records.
- No durable end/wrap/subagent claims.
- No global delivery.
- No static-permission parity.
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

## Release stance

No release until Capability 1 (and any later capabilities) pass full acceptance
and exact-head CI. OpenCode parity claims must remain gated in the meantime.
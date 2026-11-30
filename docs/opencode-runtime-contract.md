# OpenCode runtime contract

**Status:** Candidate runtime evidence only. The Rig does not yet claim first-class OpenCode support.

**Reviewed:** 2026-11-30
**Fixture:** [`tests/fixtures/opencode/`](../tests/fixtures/opencode/)
**Runtime test:** [`tests/test_opencode_runtime_contract.bats`](../tests/test_opencode_runtime_contract.bats)

## Decision

Track OpenCode V1 `1.18.10` and V2 `2.4.2` as separate candidate contracts. Neither version is approved as a supported runtime. Current evidence proves only a subset of discovery and configuration behavior. Project delivery, security enforcement, native lifecycle behavior, and global support remain gated.

Do not infer behavior across the V1/V2 boundary. The official migration guide documents distinct configuration and plugin contracts, and the official plugin migration guide warns that V1 plugins do not automatically run on V2. Documentation is a lead for fixture design; it is not runtime evidence for either pinned version.

## Reproduced evidence

Both candidates were exercised on **Darwin 24.4.0 x86_64** with temporary `HOME`, XDG config/data/cache/state roots, and a fresh project fixture. No model request was made and no real OpenCode configuration was changed.

| Candidate | Mode | Directly observed | Not established |
|---|---|---|---|
| V1 `1.18.10` | Default CLI mode only; `--help` has no `--standalone` flag; temporary HOME/XDG roots | Exact version; `debug config` exposes a project command file from `.opencode/command/` as `command.rig-probe`; `debug skill` lists a project skill from `.opencode/skills/rig-probe/SKILL.md`. | Instruction precedence; global precedence; command collisions, invocation, and reload; permission enforcement; shell-block safety; MCP preservation; session identity/events; mutation interception. |
| V2 `2.4.2` | Background service and `--standalone`; temporary HOME/XDG roots | Exact version; `debug config` discovers project `opencode.jsonc`, parses a trailing comma, and normalizes `permissions`; session list returns `[]` in both modes for fresh fixtures. | Instruction precedence; command/skill discovery and invocation; collisions and reload; permission enforcement; shell-block safety; MCP preservation; authoritative session identity/lineage/events; mutation interception. |

V2 server-backed checks initially failed inside the sandbox because local server startup could not bind. The same isolated config probe succeeded outside the sandbox after approval. This is an execution-environment limitation, not a negative compatibility result. A pre-existing OpenCode process was left untouched.

The machine on which these probes ran had the V2 executable locally installed. V1 `1.18.10` was fetched from the official `opencode-ai@1.18.10` npm wrapper and its `opencode-darwin-x64@1.18.10` platform package into `/tmp`; its version was verified before running the isolated fixture. The probe harness under `tests/fixtures/opencode/probe-runtime.sh` checks the exact candidate version, exercises the version-specific config/discovery/session surfaces we observed, and rejects OpenCode paths outside its temporary home.

## Capability matrix

| Surface | V1 `1.18.10` | V2 `2.4.2` | Delivery decision |
|---|---|---|---|
| Project config | JSON config loads; project command definition observed | JSONC project config loads and permission rules normalize | Candidate evidence only; do not merge or own user config |
| Project commands | File discovery observed | Inconclusive | Capability-gated |
| Project skills | Project skill discovery observed | Inconclusive | Capability-gated |
| Instructions (`AGENTS.md`, `CLAUDE.md`) | Inconclusive | Inconclusive | Capability-gated |
| Global paths and precedence | Untested | Untested | Not established; keep capability-gated until proven |
| Permission parsing/enforcement | Parsing observed; enforcement untested | Parsing observed; enforcement untested | No security guarantee claimed |
| Shell blocks and mutation interception | Untested | Untested | No protected-path or commit-policy parity claimed |
| MCP/config non-interference | Untested | Untested | User-owned; Rig must not rewrite it |
| Sessions and lifecycle | Untested | Empty session listing only | No lifecycle adapter or session identity claim |
| Plugin/event contract | Untested | Untested | Deferred to a separately version-pinned fixture |

The machine-readable observations are in [`runtime-evidence.json`](../tests/fixtures/opencode/runtime-evidence.json). Results must remain version- and mode-specific. A capability may move from gated to supported only after an isolated runtime fixture exercises its positive and negative cases.

## Delivery boundaries

1. #750 establishes the exact runtime/API contract and fixture evidence. This decision record is the current result, not a support declaration.
2. #751 may deliver only project assets whose discovery, ownership, convergence, rollback, and non-interference are proven for a pinned runtime. Unproven skills, commands, config, and global surfaces remain visibly capability-gated.
3. #752 may implement lifecycle behavior only after native session identity, event ordering, mutation interception, and durable end semantics pass version-pinned fixtures. No PID, title, branch, or transcript inference can substitute for native identity.
4. #754 remains the parity gate. Claude Code and Codex guarantees must not be weakened to accommodate OpenCode.

## Reproduction

The isolated harness requires an explicitly selected binary and exact candidate version:

```bash
OPENCODE_BIN=/path/to/opencode EXPECTED_VERSION=2.4.2 \
  bash tests/fixtures/opencode/probe-runtime.sh
```

The harness intentionally rejects unlisted versions. Add a candidate only with a separate version-specific contract and evidence record. Do not run this probe against the maintainer's normal HOME.

## Official references consulted

- [OpenCode V1 to V2 migration guide](https://opencode.ai/docs/migrate-v1/)
- [OpenCode plugin migration guide](https://opencode.ai/docs/build/plugins/migrate-v1/)
- [OpenCode skills](https://opencode.ai/docs/skills/)
- [OpenCode commands](https://opencode.ai/docs/commands/)
- [OpenCode configuration](https://opencode.ai/docs/config/)
- [OpenCode permissions](https://opencode.ai/docs/permissions/)

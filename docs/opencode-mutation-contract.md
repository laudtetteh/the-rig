# OpenCode mutation interception probe

**Issue:** #752
**Runtime:** OpenCode V2.4.2, binary SHA-256 `7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649`
**Reviewed:** 2026-11-30
**Fixture:** `tests/fixtures/opencode/external-rig-mutation-contract.py`

The fixture runs the exact pinned binary through a disposable project, HOME, XDG roots, an external Rig directory, and a loopback mock model. It reuses the checked-in V2 project plugin probe with fail-closed source substitutions. The plugin throws from `execute.before`; all fixture targets remain unchanged. No real provider credentials are supplied.

| Probe case | Observed result | Limit |
|---|---|---|
| `write` to external `$RIG_DIR/memory/PROGRESS.md` | The hook received the full path and denial prevented file creation. | Exact tool call only. |
| `shell` command writing an in-repo file and external `$RIG_DIR/memory/DECISIONS.md` | The hook received the raw command containing both paths; denial prevented both writes. | No parsed or authoritative shell target list was exposed. |
| Patch-like tool | `patch` and `apply_patch` were absent from the final tested request's offered tools. | Does not establish runtime-wide tool availability or interception. |

The prior V2 plugin fixture also observed exact in-repo `write` and `edit` denial cases. These tests do not prove complete mutation interception. An OpenCode lifecycle adapter must still determine every mutation-capable pathway, extract all protected targets including shell and multi-target patches, handle malformed payloads and path aliases, and verify denial under every supported runtime mode before claiming protected-path parity.

Run the optional live test with:

```bash
RIG_OPENCODE_MUTATION_LIVE=1 OPENCODE_BIN=/path/to/pinned/opencode \
  bats tests/test_opencode_external_rig_mutation.bats
```

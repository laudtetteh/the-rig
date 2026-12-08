# OpenCode mutation interception probe

**Issue:** #752
**Runtime:** OpenCode V2.4.2, binary SHA-256 `7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649`
**Reviewed:** 2026-11-30
**Research fixture:** `tests/fixtures/opencode/external-rig-mutation-contract.py`
**Shipped adapter fixture:** `tests/fixtures/opencode/guard-contract.sh`

## Shipped pre-write adapter (Capability 1)

The research probe below is superseded for supported routes by the shipped
project adapter:

- `templates/project/.opencode/plugins/rig-guard.ts`
- `templates/project/.opencode/rig-guard/core.mjs`

It is installed only when the project target selects OpenCode, is recorded as
Rig-owned manifest provenance, and is reported by `bin/rig doctor` as
`opencode_guard_adapter`. The isolated exact-version fixture proved:

| Shipped-adapter case | Result |
|---|---|
| `write` to protected `CLAUDE.md` | `RIG_PROTECTED_PATH_DENIED`; file unchanged |
| `write` to an allowed `src/` path | allowed; file created |
| `edit` of protected `CLAUDE.md` | denied; original preserved |
| `shell` writing protected `CLAUDE.md` | denied; file unchanged |
| `shell` writing external `$RIG_DIR/processes/` | denied; file absent |
| `shell` reading protected `CLAUDE.md` (`grep '^base-branch:' CLAUDE.md`) | allowed; no mutation |
| `shell` naming a protected path with an unprovable command (`! cp /tmp/x .mcp.json`) | denied; file unchanged |
| `write` with no target field | denied as uninspectable |

Unit tests additionally cover relative aliases, `$RIG_DIR` expansion,
symlink-ancestor escapes (including `..` through a symlink ancestor, resolved
at the OS destination rather than the lexical parent — see
`tests/test_opencode_guard_adapter.bats`), multi-target patches containing one
protected target, unparseable patches, unknown versions, unknown tools, and the
shipped `protected-paths.txt` itself. The adapter always protects all four
adapter entry points and their core modules — `rig-guard`, `rig-session`,
`rig-lifecycle`, and `rig-observer` — regardless of whether the project policy
file lists them or the manifest is readable, plus the `[REPO]/.rigpath` pointer,
so an agent cannot disable governance by editing a sibling adapter or repoint it
at a decoy directory. Shell protection is a read-intent allowlist with default
deny: a statement that can reach a protected path is allowed only when it is
provably read-only, and every write it makes must resolve outside the protected
set. The analyzer tracks the working directory across `cd`, taints variables
assigned a protected value, decodes ANSI-C quoting, resolves globs against the
protected names, and reads a script named on the command line before deciding.
A statement that names no protected path is outside the rule, which is what
keeps the shipped command and process fences runnable. The same rule and the
same refusal shape are implemented in the Claude PreToolUse hook;
`tests/fixtures/security/` holds the shared verdict table and the whole-fence
snapshot that run both surfaces so they cannot drift. The snapshot covers every
shipped shell fence, including untagged executable blocks and fences that name
no protected path, so a shipped command cannot gain a denied verdict silently.
The same table runs again with no project policy file and with an older policy
file, so a missing or older policy cannot widen the guard. Mutating verbs are
also refused when their operand is an **ancestor** of a protected path (for
example `mv .claude`, `rm -r .rig`, `find .github -delete`,
`chmod -R .claude`), because removing or rewriting the containing directory
removes the governance files themselves. Root-targeted `git rm` and `git checkout`
writes, `chmod -R` on the project root, and `rsync` overlays into the
root are refused on both surfaces. For recursive `cp` into the root, the guard
checks the resulting child path, so `cp -r /tmp/x .` can still create `./x`.
A trailing slash on the source can copy its contents into the root on BSD
systems, so `cp -r /tmp/x/ .` is refused.
Git reset and clean forms that can replace or remove protected files are
refused without a path operand. A branch switch is allowed only when Git's
tree diff shows no protected entry would change; branch creation at the
current commit remains allowed.

**Accepted residual (not closed).** The shell decision is a text scan. A path
built at runtime — by base64 or another decoding step, by string concatenation
across separate commands, or inside a program that writes through `git apply`,
`tar`, `perl`, or a generated script — cannot be proven safe from the command
text. Those classes are structural for a text guard; the commit gate reviews
the staged content and is the backstop. Do not describe them as detected. No
parsed authoritative target list is claimed for shell.
FIFO/race behavior, commit policy,
wrap obligations, subagent control, global delivery, and
an end-to-end guard denial inside the TUI remain gated. Session binding, exact
resolution, and prompt/context, compaction, durable-end, and lineage observation
ship in their own adapters and are not part of the guard. (`#785` proves the
`execute.before` hook fires in a TUI session; it does not prove a guard denial
there.)

## Research probe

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

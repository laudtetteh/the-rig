# Command: /rig-self-doctor

Run the provider-neutral installation diagnosis, and preview or apply one
allowlisted repair. Every result is `"$REPO/bin/rig" doctor ... --json` output
rendered for the user; this command discovers nothing itself.

**Distinct from `/rig-status --health`:** `/rig-status --health` is the project
dashboard's health mode and also reports branch, tasks, and flags.
`/rig-self-doctor` runs `bin/rig doctor` directly and is the only route that can
preview and apply `doctor fix`.

## Usage

```
/rig-self-doctor
/rig-self-doctor --fix --check worktree_bootstrap|codex_skill_parity
/rig-self-doctor -h|--help
```

Anything not covered here is still reachable with `/rig-cli doctor ...` or
`/rig-cli doctor fix ...`; `/rig-cli` forwards every argument and flag verbatim.

## Resolve the CLI

Resolve `REPO="$(git rev-parse --show-toplevel)"` and stop if that fails. Call
`"$REPO/bin/rig"`, never a global `rig`. Always pass `--json`. If the binary is
missing, report that the install is stale and stop; do not reimplement a check.

## Route

| Invocation | CLI call |
|---|---|
| `/rig-self-doctor` | `"$REPO/bin/rig" doctor --json` |
| `/rig-self-doctor --fix --check worktree_bootstrap` | `"$REPO/bin/rig" doctor fix --check worktree_bootstrap --json` (preview) |
| `/rig-self-doctor --fix --check codex_skill_parity` | `"$REPO/bin/rig" doctor fix --check codex_skill_parity --json` (preview) |

`doctor` is read-only. `doctor fix` has two allowlisted checks only:
`worktree_bootstrap` and `codex_skill_parity`, and `--check` is required — this
command never picks a default repair. Any other `--check` value is a CLI
refusal; show it and stop.

## Confirm

A fix is two calls: the preview above, with the exact `--check` value, then **the
same preview invocation with `--confirm` appended**. `--confirm` is a boolean for
this verb; there is no token. Nothing else changes. The JSON payload carries
`check`, `detail`, and a `status` of `preview`, `applied`, `already_complete`,
`not_applicable`, or `failed` — that is the repair's status, not the doctor
check's state. The check's own `state` is `fail` when a repair is needed. The
CLI refuses a repair whose input changed since the preview.

Show the preview — the check name, its `status`, `detail`, and the planned
changes — then wait for the user to approve that exact repair before appending
`--confirm`. Never auto-confirm from an earlier run.

## Raw arguments

`/rig-self-doctor -- <raw args>` forwards everything after `--` verbatim to `doctor`.
On a fix route the remainder is appended verbatim to `doctor fix` after the
selected `--check`. Do not interpret or filter those tokens.

## Help

`/rig-self-doctor --help` or `-h` runs `"$REPO/bin/rig" doctor --help` and shows the
CLI's own text. Do not reproduce a flag list.

## Render

Keep these visible instead of summarising them away:

- `ok` and the exit code.
- Every `checks[]` row whose `state` is not `pass` (especially `fail`), with its
  `detail` and its `fix` text. A `skipped` check is not a failure; show why.
- For a fix: `check`, `status`, `detail`, and the applied result.

Exit 0 is healthy or applied. Exit 3 means a refusal, invalid input, or a repair
that is not applicable — report the CLI's reason rather than a crash. Never
invent a passing check, and never run `doctor fix` to make a report look clean.

## Provider-native diagnostics (Claude Code only)

After rendering the report, when the runtime is Claude Code, run the block below
once and append its single output line. This hint is Claude Code only; Codex and
OpenCode have no interactive command equivalent, so print nothing for those
providers. The block prints an explicit no-hint line on versions that predate
the surfaces, so the closing sentence is never appended on its own.

```bash
# provider-hint:start
# Claude Code only. Prints exactly one hint line, or an explicit no-hint line
# when the installed version has no version-gated provider surface. Never
# invokes a provider command and never installs a hook.
VERSION=""
if command -v claude >/dev/null 2>&1; then
  VERSION="$(claude --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)"
fi
python3 - "$VERSION" <<'PY'
import re
import sys

version = sys.argv[1]
match = re.fullmatch(r"(\d+)\.(\d+)(?:\.(\d+))?", version)
parts = tuple(int(part) for part in match.groups(default="0")) if match else None
if parts is None:
    print("No provider-native hint: Claude Code version unknown or not installed.")
elif parts >= (2, 1, 283):
    hint = ("For a prompt-quality view from the provider itself, Claude Code "
            "2.1.283+ has `/doctor prompt-audit`.")
    if parts >= (2, 1, 333):
        hint += (" `/context all` lists the memory files it loaded (verified in "
                 "2.1.333; no published minimum).")
    hint += (" These are version-gated Claude-only provider surfaces, not a "
             "replacement for the Rig doctor checks above.")
    print(hint)
else:
    print("No provider-native hint: this Claude Code version predates the "
          "version-gated provider surfaces.")
PY
# provider-hint:end
```

Never invoke `/doctor prompt-audit` or `/context all` from this command, and
never install a hook for it. `InstructionsLoaded` is an optional Claude Code debugging hook that
reports which memory files loaded; it has no published minimum, enforces
nothing, and The Rig does not install it by default. Do not add it to
`.claude/settings.json` and do not present it as a check.

## Do not

- Do not edit `.claude/settings.json`, hooks, hooks wiring, or memory files by
  hand; `doctor fix` owns its two allowlisted repairs.
- Do not widen the allowlist in prose.
- Do not report `/rig-status --health` output as this command's result.

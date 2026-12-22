# Command: /rig-worktree

Restore the stealth artifacts a linked worktree is missing. This is a thin
adapter over `"$REPO/bin/rig" worktree bootstrap`: it resolves the CLI, runs the
one verb, and reports exactly what the CLI restored or refused.

**No JSON here:** `worktree bootstrap` does not support `--json` and rejects any
argument after `bootstrap`. Do not append `--json`, and do not wrap it in a
`--json` retry.

Anything outside `worktree bootstrap` is still reachable with
`/rig-cli worktree ...`; `/rig-cli` forwards every argument and flag verbatim.

## Usage

```
/rig-worktree
/rig-worktree -h|--help
```

## Resolve the CLI

Resolve `REPO="$(git rev-parse --show-toplevel)"` and stop if that fails. Call
`"$REPO/bin/rig"`, never a global `rig`. If the binary is missing, report that
the install is stale and stop; do not copy artifacts by hand.

## Run

```
"$REPO/bin/rig" worktree bootstrap
```

The on-disk read is `"$REPO/bin/rig" worktree bootstrap` only; there is no
preview mode and no confirmation step. It copies the missing Rig-owned paths from
the primary worktree into this linked worktree, including `.husky`/`.husky/_`
hook wiring when the primary has it, and never deletes user files. It refuses
when this is not a linked stealth worktree or when a source path escapes the
primary checkout.

## Raw arguments

`/rig-worktree -- <raw args>` forwards everything after `--` verbatim to
`worktree bootstrap`. The verb currently accepts no arguments, so the CLI's own
usage error is the honest result; do not strip or reinterpret the tokens.

## Help

`/rig-worktree --help` or `-h` runs `"$REPO/bin/rig" worktree bootstrap --help`
and shows the CLI's own text. Do not reproduce a flag list.

## Render

Show the CLI's output and exit code unchanged. Keep every path it reports as
copied, blocked, or already present; do not summarise a refusal into a success.
Exit 0 means bootstrap completed. A non-zero exit is a refusal or a missing
primary worktree — report the CLI's message.

## Do not

- Do not run this from the primary checkout and call it a repair.
- Do not copy `.rigpath`, hooks, or commands by hand; the verb owns the list.
- Do not treat a skipped path as restored.

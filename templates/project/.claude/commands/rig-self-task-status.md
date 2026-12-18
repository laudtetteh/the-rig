# Command: /rig-self-task-status

Classify whether the task lifecycle is installed, omitted, or uncertain, from the
install manifest. The result is `"$REPO/bin/rig" task inventory --json` output
rendered for the user; this command reads no manifest itself.

**Distinct from `/rig-task`:** `/rig-task` is the intake wizard that creates a
new task card. `/rig-self-task-status` only reports whether the task component is
installed and healthy; it creates and edits nothing.

Anything else under `task` is still reachable with `/rig-cli task ...`;
`/rig-cli` forwards every argument and flag verbatim.

## Usage

```
/rig-self-task-status
/rig-self-task-status -h|--help
```

## Resolve the CLI

Resolve `REPO="$(git rev-parse --show-toplevel)"` and stop if that fails. Call
`"$REPO/bin/rig"`, never a global `rig`. Always pass `--json`. If the binary is
missing, report that the install is stale and stop; do not inspect the manifest
by hand.

## Run

```
"$REPO/bin/rig" task inventory --json
```

This verb is read-only. It reports one of three outcomes:

- installed — the task component and its directory are present;
- omitted — the component was intentionally not installed (exit 0, not a fault);
- uncertain — the manifest is missing, malformed, or disagrees with the tree
  (exit 3).

## Raw arguments

`/rig-self-task-status -- <raw args>` forwards everything after `--` verbatim to
`task inventory`. The escape hatch expects raw flags for the verb, not a repeat
of flags this command already added: `-- --json` sends `--json --json`, which the
verb rejects. The verb currently accepts only one `--json`; anything else is the
CLI's own usage error, and the tokens are not stripped.

## Help

`/rig-self-task-status --help` or `-h` runs
`"$REPO/bin/rig" task inventory --help` and shows the CLI's own text. Do not
reproduce a flag list.

## Render

Show the classification and the evidence it cites (manifest entry, directory, or
missing component), plus `ok`, `errors[]`, and the exit code. An intentional
omission exits 0 — do not present it as broken. Uncertainty exits 3 — do not
present it as installed. Never infer a state from filenames.

## Do not

- Do not create, move, or edit task files.
- Do not ``/rig-task`` intake from this report; that is a separate command.
- Do not treat an absent task directory as a broken install without the CLI's
  classification.

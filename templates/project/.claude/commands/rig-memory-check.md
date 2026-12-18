# Command: /rig-memory-check

Validate Rig memory files, or reposition unambiguous Rig memory markers. Every
result is `"$REPO/bin/rig" memory ... --json` output rendered for the user; this
command discovers nothing itself.

**Scope:** only `memory validate` and `memory repair-markers`. The append,
snapshot, restore-snapshot, and workflow-lock verbs are hook- and
command-invoked plumbing and are reachable through `/rig-cli memory ...` — they
are not wrapped here because a second contract for the machinery would drift.

## Usage

```
/rig-memory-check
/rig-memory-check --repair
/rig-memory-check -h|--help
```

Anything not covered here is still reachable with `/rig-cli memory ...`;
`/rig-cli` forwards every argument and flag verbatim.

## Resolve the CLI

Resolve `REPO="$(git rev-parse --show-toplevel)"` and stop if that fails. Call
`"$REPO/bin/rig"`, never a global `rig`. Always pass `--json`. If the binary is
missing, report that the install is stale and stop; do not parse memory files
yourself.

## Route

| Invocation | CLI call |
|---|---|
| `/rig-memory-check` | `"$REPO/bin/rig" memory validate --json` |
| `/rig-memory-check --repair` | `"$REPO/bin/rig" memory repair-markers --json` |

`memory validate` is read-only. `memory repair-markers` rewrites a memory file
only when a marker is unambiguous; an ambiguous marker is reported and left
alone. Run it only when the user asks for the repair — validation is the default
and never writes.

## Raw arguments

`/rig-memory-check -- <raw args>` forwards everything after `--` verbatim to the
selected verb (validate by default, repair-markers on `--repair`). Do not
interpret or filter those tokens.

## Help

`/rig-memory-check --help` shows the CLI's own `memory --help`. Per-verb help is
available as `"$REPO/bin/rig" memory validate --help` and
`"$REPO/bin/rig" memory repair-markers --help`. Show the CLI's own text; do not
reproduce a flag list.

## Render

Keep these visible instead of summarising them away:

- `ok`, `errors[]`, and the exit code.
- `memory validate`: every file and marker that failed, with the CLI's reason.
- `memory repair-markers`: which files and markers moved, and every ambiguous
  marker left untouched.

Exit 0 means clean or repaired. A non-zero exit means findings or a refusal;
report them plainly. Never invent a clean result, and never claim a repair the
CLI did not report.

## Do not

- Do not edit `PROGRESS.md`, `ERRORS.md`, `RIG_GAPS.md`, or a snapshot by hand.
- Do not run `repair-markers` as part of a routine status check.
- Do not reimplement marker detection with `grep`.

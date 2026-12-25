# Command: /rig-cli

Run any `bin/rig` verb through the project-local CLI. This is the universal
passthrough: every verb the CLI's `usage()` advertises is reachable here, including
hook-only verbs and verbs that have no curated command.

**Distinct from the curated adapters:** `/rig-self-doctor`, `/rig-worktree`,
`/rig-memory-check`, `/rig-self-task-status`, `/rig-self-version`, and `/rig-sessions` render
one verb family and can guide a preview/confirm flow. `/rig-cli` renders nothing
of its own and interprets no flag: it forwards the invocation and reports the
result.

## Usage

```
/rig-cli <verb> [args...]
/rig-cli <verb> -- <raw args>
/rig-cli --help
```

Examples:

```
/rig-cli session list
/rig-cli session index --project current --search 805
/rig-cli memory validate
/rig-cli --help
```

## Resolve the CLI

Resolve `REPO="$(git rev-parse --show-toplevel)"` and stop if that fails. Call
`"$REPO/bin/rig"`, never a global `rig`, so the invocation always uses this
project's installed CLI. If the binary is missing, report that the install is
stale and stop; do not hand-roll the operation in the shell.

## Pass arguments through verbatim

Every argument and flag is passed through verbatim, in order, with nothing
filtered, renamed, reordered, or dropped. Undocumented flags therefore work.
Do not add a flag the caller did not ask for, except the single `--json`
injection defined in **Output mode**.

`-- <raw args>` is accepted as an escape hatch. The first `--` is the skill
separator and is not sent to the CLI; every token after it is forwarded
unchanged. Because each curated command accepts the same separator, this form
works identically there. When the underlying verb itself needs a literal `--`
(for example `session-name set -- -name`), pass the separator twice:
`/rig-cli session-name set -- -- -name`. The injected `--json` lands before the
literal CLI `--`, so that example runs
`bin/rig session-name set --json -- -name` and parses.

## Output mode

The CLI has exactly one output-mode flag today: `--json`. A verb supports it
only where the table below says so. Do not assume every verb does: some reject
unknown options, so an injected `--json` turns a working call into a usage error.

- If the invocation already contains `--json`, change nothing.
- Otherwise, insert `--json` immediately after the verb and its subcommand —
  before the caller's arguments — when the table says **yes**:
  `bin/rig session list --json --search 805`, not
  `bin/rig session list --search 805 --json`. Never append it after the
  arguments: a verb that ends option parsing at `--` treats the trailing
  `--json` as a positional and fails with a usage error.
- Otherwise (table says **no**, or the verb is not listed), do not append it.
  An unlisted verb means this file is stale relative to the CLI; forward the
  invocation without `--json` and say the support matrix is stale. Never guess,
  and never substitute a nearby verb.

| Verb | `--json` | Notes |
|---|---|---|
| `doctor` | yes | Read-only installation diagnosis. |
| `plan` | yes | Read-only upgrade preview; its saved JSON is rig apply's input. |
| `apply` | yes | Applies one saved plan with sealed verification; refuses tampered, stale, partial, unverifiable, or review-required plans. |
| `doctor fix` | yes | Previews by default; writes only with `--confirm`. |
| `connector preflight` | yes | Requires `--skill ID`. |
| `worktree bootstrap` | no | Prints text and rejects any extra argument. |
| `session resolve` | yes | Hook-facing identity resolution. |
| `session current` | yes | Safe display of the exact current session. |
| `session list` | yes | Redacted public summaries. |
| `session index` | yes | Exit 2 means the query completed with findings. |
| `session archive` | yes | Preview, then `--confirm TOKEN`. |
| `session reap` | yes | Preview with `--dry-run`, then `--acknowledge`. |
| `session reconcile` | yes | Consumes recorded OpenCode ends; `--dry-run` previews. |
| `session doctor` | yes | Session-record integrity and privacy. |
| `session legacy` | yes | Preview, then `--confirm`/`--restore`. |
| `session repair` | yes | Preview, then `--confirm TOKEN --reason`. |
| `session retrofit` | yes | Hook-facing manual rebind. |
| `session obligation` | yes | Hook-facing marker maintenance. |
| `session decision` | yes | Emits JSON whether or not `--json` is given. |
| `session touch` | yes | Refreshes activity timestamps for an exact active session. |
| `session backfill` | yes | Writes one completed historical record with provenance. |
| `sprint` | yes | `audit`, `plan`, or `status`. |
| `task inventory` | yes | Install-manifest task classification. |
| `pr review-metadata` | yes | Requires caller-fetched `--pr FILE`. |
| `session-name set` | yes | `-- -- -name` for a leading dash; `--json` is inserted before the literal `--`. |
| `session-name suggest` | yes | Shared naming generator; fails closed with JSON evidence diagnostics. |
| `memory validate` | yes | Read-only. |
| `memory repair-markers` | yes | Repositions unambiguous markers only. |
| `memory append-gap` | yes | Appends one `RIG_GAPS.md` entry. |
| `memory append-progress` | yes | Appends one `PROGRESS.md` entry. |
| `memory write-snapshot` | yes | Writes only what its flags select. |
| `memory restore-snapshot` | yes | Preview unless `--confirm`. |
| `memory workflow-lock` | yes | Acquire returns the release token. |
| `upgrade migrations` | yes | Read-only chain report; `--layer project\|all`, `--from VERSION`; exit 3 refused, 69 no state. |
| `upgrade rollback` | yes | Dry run unless `--confirm ID`. |
| `upgrade reports` | yes | `list [--global]` is read-only; `prune [--global]` is a dry-run plan and `--confirm` quarantines old reports. |
| `upgrade conflicts` | yes | Dry-run plan; `prune` with `--confirm` quarantines old conflict-run directories. |
| `upgrade backups` | yes | Dry-run plan; `--base`/`--include-global` select bases. |
| `upgrade quarantine` | yes | `list`, `restore STAMP`, or `purge STAMP --confirm STAMP`. |
| `uninstall` | yes | Dry run by default; `--confirm <plan_sha256>` quarantines removals and restores before-bytes; `--layer project\|global:claude\|global:codex\|all`; exit 3 refused or hash mismatch, 69 no planner. |
| `codex` | n/a | Launcher. Not executed; see **Launchers**. |
| `claude` | n/a | Launcher. Not executed; see **Launchers**. |
| `base-remote` | yes | Prints the configured base remote; `--json` emits `{"remote": "..."}`. |
| `version` | yes | Accepted even though the CLI help does not document the flag. |

## Help and unknown verbs

`--help` or `-h` delegates to the CLI instead of re-documenting flags:

```
"$REPO/bin/rig" --help            # /rig-cli --help
"$REPO/bin/rig" <verb> --help     # /rig-cli <verb> --help
```

Run the delegated command and show its output. Do not summarise a flag list of
your own, and never append `--json` to a help request. For an unknown verb, run
`"$REPO/bin/rig" <verb> --help` and report the CLI's own error or help. Do not
guess a nearby verb.

`version` has no per-verb help text, so `/rig-cli version --help` shows
`"$REPO/bin/rig" --help`; that is the CLI's own help for the verb.

**Known CLI listing gap:** `session bind` is dispatched by the CLI but absent
from `usage()`, so it has no matrix row and `/rig-cli` reports the matrix as
stale for it. Treat it like any unlisted verb — forward it without injecting
`--json` — and pass `--json` explicitly when the output is wanted. Do not edit
the CLI from this command to close the gap.

## Launchers

`codex` and `claude` start a new provider session. A skill cannot start the
session it is running inside, so **never execute them**. Print the resolved
command instead, with the caller's arguments appended verbatim:

```
cd <REPO> && bin/rig claude <args...>
cd <REPO> && bin/rig codex <args...>
```

## Render

- With `--json`, render the payload compactly. Keep `ok`, every `errors[]`
  entry, and the exit code visible; never invent data the verb did not return.
- Without JSON, show the CLI's text output and its exit code unchanged.
- A non-zero exit is a result, not automatically a failure to retry. `session
  index` exits 2 when it completed and found bad records in a named scope; say
  the query completed and name the errors. Exit 3 is a refusal or invalid input;
  show the reason. Exit 64 is bad usage; show the CLI's message.
- Never re-run a read only because it exited non-zero, and never convert a
  failed verb into a plausible-looking table.

## Do not

- Do not call a global `rig`; the project-local binary is the contract.
- Do not filter, reinterpret, or reorder flags.
- Do not print an invented flag summary for a verb; delegate `--help`.
- Do not execute `claude` or `codex`.
- Do not auto-confirm a write: confirmation tokens and `--confirm` come from the
  user's invocation, never from this command.

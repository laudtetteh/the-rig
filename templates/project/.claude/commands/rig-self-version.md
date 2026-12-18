# Command: /rig-self-version

Print the installed Rig version for this project. The result is
`"$REPO/bin/rig" version --json` output rendered for the user; this command reads
no `VERSION` file itself.

**Distinct from `/rig-self-upgrade --version`:** that reports both installed layers,
the preferred installer checkout, and the latest release. `/rig-self-version` reports
only this project's installed layer — the one `bin/rig` runs from.

Anything else is still reachable with `/rig-cli version ...`; `/rig-cli` forwards
every argument and flag verbatim.

## Usage

```
/rig-self-version
/rig-self-version -h|--help
```

## Resolve the CLI

Resolve `REPO="$(git rev-parse --show-toplevel)"` and stop if that fails. Call
`"$REPO/bin/rig"`, never a global `rig`. If the binary is missing, say the CLI is
unavailable and stop; do not read a version from a guessed path.

## Run

```
"$REPO/bin/rig" version --json
```

`version` accepts `--json` and prints `{"version":"X.Y.Z"}`. It resolves the
installed Rig directory itself, including the `.rigpath` indirection for stealth
installs, so do not substitute a path.

## Raw arguments

`/rig-self-version -- <raw args>` forwards everything after `--` verbatim to
`version`. Do not interpret or filter those tokens.

## Help

`version` has no per-verb help text. `/rig-self-version --help` or `-h` runs
`"$REPO/bin/rig" --help`, the CLI's own top-level help, which lists the verb.
Do not reproduce a flag list, and do not run `rig version --help` expecting help
— the CLI prints the version for that form.

## Render

Show the version exactly as reported. If the payload says `unknown`, say the
installed version could not be determined — never guess from the installer
checkout, a git tag, or `$RIG_DIR/../VERSION`.

## Do not

- Do not claim a version the CLI did not print.
- Do not compare layers here; that is `/rig-self-upgrade --version`.
- Do not read `VERSION` files directly to "verify" the CLI.

# Command: /rig-capture

Run one command through `bin/rig-capture` so its complete output goes to a log
file and only a bounded summary enters the conversation.

**This is an entry point, not an interceptor.** It bounds output only for the
command it runs. It cannot see, compact, or rewrite output produced any other
way — a direct shell call, a provider tool result, or a file read. The agent
chooses it; nothing changes behind its back.

## Usage

```
/rig-capture -- <command> [args...]
/rig-capture --lines 20 -- <command> [args...]
```

## Run it

Resolve `REPO="$(git rev-parse --show-toplevel)"` and stop if that fails. Then
run the wrapper through the Bash tool:

```bash
bash "$REPO/bin/rig-capture" -- <command> [args...]
```

Never reimplement the wrapper inline, and never pipe its output through another
trimmer first — the wrapper's own caps are the contract below.

## What it guarantees

- The command runs **exactly once**. Output is piped through the wrapper, so a
  command that detects a TTY sees a pipe and may disable colour.
- Every byte of stdout and stderr is written to
  `$RIG_DIR/memory/captures/<UTC timestamp>-<slug>.log`. The log is always
  complete; the summary is never the only copy.
- `$RIG_DIR/memory/captures/.gitignore` is created containing `*` and
  `!.gitignore` when it is missing, so capture logs are never staged.
- The wrapper exits with the command's own exit status. A non-zero status is
  never swallowed or rewritten.
- Secret-shaped tokens are redacted in the summary only. The full log keeps the
  original bytes. The redacted patterns are GitHub/Slack/OpenAI-style keys,
  AWS and Google API keys, private-key headers, `Bearer` credentials, and
  `token`/`secret`/`password`/`api_key` assignments.

## Summary caps

These are exact; do not describe a different number:

- First **40** lines and last **40** lines (change with `--lines N`, which
  accepts **1–40**; larger values are refused).
- Up to **40** failure lines matching `not ok`, `FAIL`, `error:`, `Traceback`,
  or `✗`, with their line numbers.
- At most **120** content lines in total: 80 head/tail plus up to 40 failure
  lines.
- In the bounded summary, each shown line is clipped to **400** characters,
  ellipsis included.
- Output of at most **80** lines and **8192** bytes — with the default
  `--lines 40` — is printed in full and unmodified, except for secret
  redaction. Output printed in full is not clipped. A larger output gets the
  bounded summary above.

The summary always states the exit status, the total line and byte counts, and
the absolute path to the full log. The log is created with mode **0600** because
it intentionally retains secret-shaped tokens.

## When to use it

- Test suites, linters, and build logs where only failures and the tail matter.
- `git log`, `git diff`, or a large file listing that is being scanned, not
  edited.
- Any command whose full output would otherwise enter context once and never be
  read again.

## When not to use it

- The agent must read the output in full: a file it is about to edit, a short
  error, or a result it will reason over line by line.
- The command needs a TTY, interactive input, or colour output.
- The output is already small; running it directly is simpler and loses
  nothing.

## Read the summary

Report the exit status and the full-log path. When the summary is bounded, read
the specific omitted region from the full log with `sed -n` or `grep` rather
than rerunning the command. Never claim the run passed when the summary shows a
non-zero exit.

## Do not

- Do not run the wrapped command a second time to "see the rest"; the log has
  it.
- Do not copy the full log into the conversation.
- Do not claim this bounds output from commands it did not run.

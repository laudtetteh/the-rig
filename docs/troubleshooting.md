# Troubleshooting

> Coexistence: first identify whether the failing surface is shared, Claude Code-specific, Codex-specific, or OpenCode project delivery. Provider hook/configuration diagnostics are not interchangeable; shared `.rig` state remains the common source of truth.

Common problems and how to fix them.

---

## 0. First: run the status adapter

Before digging into a specific problem, run `/rig-status --health` in Claude Code
or OpenCode, or `$rig-status --health` in Codex. It checks hook files, memory files, provider wiring, and pending flags in one
pass — and prints a ✓/✗ report with fix hints for anything broken.

```
/rig-status --health   # Claude Code and OpenCode
$rig-status --health   # Codex
```

If the output is clean (0 issues), the problem is likely in how the agent
is interpreting instructions, not in the installation. Proceed to the
sections below for specific symptoms.

---

## 1. A completed upgrade needs to be undone

**Symptom:** An upgrade finished and wrote changes, but review shows you need to
return the Rig-managed files to their pre-upgrade state.

First inspect the rollback plan:

```bash
bin/rig upgrade rollback --last --dry-run
```

If the plan is correct, confirm with the rollback id printed by the dry run:

```bash
bin/rig upgrade rollback --id <rollback_id> --confirm <rollback_id>
```

Rollback is for completed upgrades that wrote a durable report under
`upgrade-reports/`. If the installer was interrupted before completion, use
`install.sh --recover` instead.

---

## 2. Hooks aren't firing

**Symptom:** Protected structured writes are not blocked, or commits do not
require approval and never auto-stub PROGRESS.md.

**Causes and fixes:**

### Hooks not executable (Claude Code and Codex)
After a re-clone or a manual copy, hook scripts can lose their executable bit.
The Claude Code adapter ships up to ten hook scripts in `.claude/hooks/`:
`pre-tool.sh`, `post-tool.sh`, `redact-secrets.sh`, `permission-request.sh`,
`prompt-submit.sh`, `session-start.sh`, `stop.sh`, `pre-compact.sh`,
`post-compact.sh`, and `subagent-start.sh` (the last only with `--subagents` or
a Codex project target).
Restore the bit on every installed hook rather than a subset:

```bash
chmod +x .claude/hooks/*.sh
# Codex project target:
chmod +x .codex/hooks/rig-adapter.sh
# Git hooks — repo, local, or external tracking:
chmod +x .husky/pre-commit .husky/commit-msg .husky/post-commit .husky/post-merge
# Git hooks — stealth tracking (installed into .git/hooks/ instead of .husky/):
chmod +x .git/hooks/pre-commit .git/hooks/commit-msg .git/hooks/post-commit .git/hooks/post-merge
```

Re-running the project installer also sets the executable bit on
`.claude/hooks/`, `.codex/hooks/`, and `.husky/` scripts (an upgrade leaves a
skipped customized file's mode alone). In stealth tracking, `.git/hooks/` files
get the bit when the installer writes them.

### Wrong tool names in Claude Code hook matchers
Claude Code tool names are **PascalCase** (`Write`, `Edit`, `Bash`). If
`.claude/settings.json` uses `snake_case` (`write_file`, `edit_file`), the hooks
silently never fire for those tools.

Check `.claude/settings.json` — every hook entry should look like:
```json
{
  "matcher": ".*",
  "hooks": [{ "type": "command", "command": ".claude/hooks/pre-tool.sh" }]
}
```

The `"matcher": ".*"` catches all tools. Don't replace it with individual tool names.

### Claude `settings.json` not wired
If `.claude/settings.json` is missing the hook entries entirely, re-run the installer:

```bash
~/tools/the-rig/install.sh --project-only
# Choose: 3) Upgrade (or 4) Repair if hooks are the only issue)
```

### Codex hooks are not firing

Codex runs hooks only when the project is trusted and the adapter is
registered. `.codex/hooks.json` must list `.codex/hooks/rig-adapter.sh` for the
events you expect, and that script must be executable. `bin/rig doctor --json`
reports both conditions. An installed Codex CLI, or a present
`.codex/config.toml`, does not prove a session loaded them. Codex loads a
project's `.codex/` layer only when the project is trusted: open `codex` in the
project and choose "Trust and continue", or run `codex exec --trust` there. An
explicit `trust_level = "untrusted"` in `$CODEX_HOME/config.toml` overrides
`--trust`, so correct that value instead.

OpenCode has no hook lifecycle in the project tier. The `rig-guard`,
`rig-session`, `rig-lifecycle`, and `rig-observer` plugins are separate adapters,
and a missing one is a delivery problem, not a hook-wiring one.

### gitleaks is installed but the hook or installer says it is missing

Git hooks run with a stripped `PATH`, so `command -v gitleaks` inside
`.husky/pre-commit` can fail even when your interactive shell finds the binary.
The hook owns one resolver: `PATH` first, then `/usr/local/bin` and
`/opt/homebrew/bin`. The install preflight and the installer's final dependency
summary execute that same resolver in resolve-only mode, so a commit, a
preflight, and an install summary cannot disagree about whether secret scanning
is available.

Two environment variables adjust the lookup when gitleaks lives somewhere else
or when you need a controlled search path:

| Variable | Effect |
|---|---|
| `RIG_GITLEAKS_FALLBACK_DIRS` | Whitespace-separated directories searched after `PATH`, replacing the default list (`/usr/local/bin /opt/homebrew/bin`). |
| `RIG_GITLEAKS_PATH_ONLY=1` | Search `PATH` only; skip every fallback directory (tests and containers). |

Pass them in the environment of the process that runs the hook or installer:

```bash
RIG_GITLEAKS_FALLBACK_DIRS="/opt/tools/bin /snap/bin" git commit -m "..."

RIG_GITLEAKS_PATH_ONLY=1 ./install.sh --project-only --target /path/to/project --preflight
```

`RIG_GITLEAKS_RESOLVE_ONLY=1` is the internal mode the preflight and the
installer summary use to ask for the resolved path without scanning. You do not
need to set it yourself.

### Commits in a linked worktree report `.gitleaks.toml` is missing

The pre-commit hook prefers the worktree's own regular `.gitleaks.toml`. If a
linked worktree has no local copy, the hook reads the ignored `.gitleaks.toml`
from the primary/common worktree root as a read-only fallback, so guarded
commits keep scanning without copying the file. A worktree-local regular file
always wins. Symlinks, directories, and paths that resolve outside the trusted
worktree root are refused, and when neither location has a config the hook
still fails closed with the missing-configuration error.

`bin/rig worktree bootstrap` copies `.gitleaks.toml` (and other gitignored
worktree artifacts) into the linked worktree. `bin/rig doctor` continues to
report the missing local copy as a `worktree_bootstrap` failure until you run
it, even though the hook can use the primary fallback:

```bash
bin/rig worktree bootstrap
```

---

## 3. Commit gate is blocking unexpectedly

**Symptom:** A guarded `git commit` reports missing or stale approval even though you
already said the trigger phrase. Or the per-worktree sentinel (`rig-commit-ok` in
the worktree's Git directory) exists but the commit still fails.

**Causes and fixes:**

### Stale sentinel from a failed commit
If a previous commit failed before `commit-msg` ran, the sentinel may remain.
If `commit-msg` ran, it consumed approval for that attempt. In a hookless
install, PreToolUse consumes approval before the visible commit runs.
After resolving merge conflicts, a guarded `git commit` is a new approved
attempt even while `MERGE_HEAD` exists. A guarded `git merge --no-ff` that
creates a commit also needs approval before it starts.

The sentinel lives in the target worktree's Git directory, not in the shared
Rig directory: resolve it with `git -C <worktree> rev-parse --git-path
rig-commit-ok` (resolve relative output against the worktree root). Create the
sentinel in a separate shell call from `git commit`; batching
`touch ... && RIG_COMMIT_POLICY=guarded git commit` is blocked because approval
is checked before any command runs.

```bash
# Resolve the target worktree's Git directory sentinel
REPO="$(git rev-parse --show-toplevel)" || exit 1
COMMIT_OK="$(git -C "$REPO" rev-parse --git-path rig-commit-ok)"
[[ "$COMMIT_OK" == /* ]] || COMMIT_OK="$REPO/$COMMIT_OK"

# Check if it exists
ls "$COMMIT_OK"

# Delete it and start the commit flow again
rm "$COMMIT_OK"
```

### Git hooks are not installed or enabled
Check `git config --get core.hooksPath` and the executable `commit-msg` and
`post-commit` files in the active hook directory. `--skip-git-hooks` omits native
hook installation. The project PreToolUse commit gate scopes itself to commits
targeting this installed project and its linked worktrees; commits in unrelated
repositories are not blocked, while dynamic targets and Git environment overrides
fail closed.

Linked worktrees do not inherit a gitignored Husky `.husky/_` directory. If a
commit is refused because the active `commit-msg` hook is missing or not
executable while Rig hooks are expected, run `npx husky install` inside that
worktree (or `bin/rig worktree bootstrap` in a linked stealth worktree) to
restore the hook wiring, then retry with fresh approval. The guard fails closed
before consuming approval instead of silently skipping hooks. With no active Rig `commit-msg`, a visible guarded agent
commit uses the limited PreToolUse gate: fresh approval, branch, and direct-push
type are checked before approval is consumed. PostToolUse stubs progress when
it sees a matching successful Git result; quiet output or opaque scripts may
leave no stub. With a compatible `commit-msg` but no working `post-commit`,
the same visible PostToolUse fallback can log the commit once from its final SHA.
An executable `commit-msg` that lacks Rig's guarded policy is
treated as incompatible and blocks the visible guarded command. PreToolUse
checks compatibility with a dedicated `--rig-policy-probe` hook argument;
custom wrappers must handle it without side effects before normal message-file
handling and delegate the real commit invocation.
Explicit `--no-verify`, `core.hooksPath` overrides, and `HUSKY=0` in visible agent
commands are blocked by PreToolUse, though dynamically assembled commands can
still bypass static detection.

### Running git commit from a plain terminal (no agent)

Ordinary terminal commits without `RIG_COMMIT_POLICY=guarded` retain format and
ticket checks but do not require the one-use approval. Agent commit commands
must create fresh approval at the target worktree's Git path
(`git -C <worktree> rev-parse --git-path rig-commit-ok`, prefixing relative
output with the worktree root).

### Commit refused because `.rig-backup/` is staged

`.rig-backup/` holds pre-upgrade copies of your own files, so the pre-commit hook
refuses any commit that stages a path inside it. Those copies can contain
local-only customizations and secrets. This check is independent of the ignore
entry: an older install, a fresh clone before its first upgrade, or an edited
`.git/info/exclude` can all leave the tree stageable.
The `--no-verify` option bypasses this pre-commit check in a plain terminal.
Do not use it while backup paths are staged; the hook is a workflow guard,
not a physical restriction.

```bash
# See what is staged
git diff --cached --name-only | grep '.rig-backup/'

# Unstage it (the tree stays on disk)
git restore --staged -- .rig-backup .rig/.rig-backup

# Repair the ignore entry, then confirm both layouts are covered
~/tools/the-rig/install.sh --project-only --target "$PWD" --strategy upgrade
git check-ignore -v .rig-backup/example .rig/.rig-backup/example
```

Pass `--tracking repo` only for a repo-tracked project whose `.rig/` is not
committed yet: otherwise the installer infers the mode from `.rigpath` or from
git, and forcing the flag on a stealth install creates a second, in-repo `.rig/`
while `.rigpath` still resolves to the external one.

Repo and local tracking write `/.rig-backup/` to `.git/info/exclude`; repo
tracking also carries `/.rig-backup/` in the tracked `.rig/.gitignore` for the
legacy in-repo layout. External tracking adds the same per-clone exclude entry,
and stealth adds it from its own per-clone block. Backups land in two places
regardless of mode: in-repo files under `<project>/.rig-backup/<timestamp>/`
and Rig-dir files under `$RIG_DIR/.rig-backup/`.

### Codex hooks or generated skills are missing

Codex uses `.codex/hooks.json` plus `.codex/hooks/rig-adapter.sh`, and receives
workflow skills generated under `.agents/skills/`. Check the persisted project
target and run the provider-neutral doctor before inspecting individual files:

```bash
RIG_DIR="$(python3 bin/rig-path.py "$PWD")" || exit 1
bin/rig doctor --json
cat "$RIG_DIR/install-targets.json" 2>/dev/null || true
test -x .codex/hooks/rig-adapter.sh
test -d .agents/skills
```

An installed Codex CLI or a present `.codex/config.toml` proves installation or
configuration only. It does not prove that a current session can see or call a
tool. Use the session-native connector preflight when a workflow depends on MCP
or app tools.

### Claude Code, Codex, and OpenCode behave differently for the same workflow

Treat `.rig/processes/` as canonical. Claude `/name` commands, Codex `$name`
skills, and OpenCode `/name` commands are delivery adapters. Re-run the installer with `--strategy upgrade` to
regenerate Codex skills from the canonical command sources; do not patch a
generated `.agents/skills/` file independently. OpenCode commands and skills are
regenerated the same way, and its project tier does not carry the wrap,
subagent-control, or global-layer behaviour described for the other two.

---

## 4. PROGRESS.md is too large / session start is slow

**Symptom:** Session startup takes a long time. The agent reads PROGRESS.md in full
instead of stopping at CONTEXT_SNAPSHOT.md.

**Causes and fixes:**

### CONTEXT_SNAPSHOT.md is missing
If `/rig-session-end` has never been run in this project, there's no snapshot and the agent
falls back to PROGRESS.md. Fix: run `/rig-session-end` at the end of the current session.

### CONTEXT_SNAPSHOT.md is stale (more than one session old)
The `**Last updated:**` field in the snapshot is older than the current session. The
agent loads PROGRESS.md as a fallback. Fix: run `/rig-session-end` to refresh the snapshot.

### PROGRESS.md has too many entries
`/rig-session-end` caps PROGRESS.md at 20 entries and archives older ones to
`$RIG_DIR/memory/PROGRESS_archive.md`, where `$RIG_DIR` is `.rig/` for repo or
local tracking and the `.rigpath` target for stealth or external tracking. If the
cap hasn't been hit yet (under 20 entries) but startup is still slow, the issue
is likely a missing or stale snapshot — see "CONTEXT_SNAPSHOT.md is missing" and
"CONTEXT_SNAPSHOT.md is stale" in this section.

To manually trim if `/rig-session-end` hasn't been run recently:
```bash
RIG_DIR="$(python3 bin/rig-path.py "$PWD")" || exit 1
# Count entries
grep -c "^## " "$RIG_DIR/memory/PROGRESS.md"
# Then run /rig-session-end; it archives entries beyond 20 automatically
```

### The brain is larger than the 200-line target
`bin/rig doctor` reports `instruction_volume`: provider-labelled rows for the
global Claude brain (`$CLAUDE_CONFIG_DIR/CLAUDE.md`), the global Codex brain
(`$CODEX_HOME/rig/global.md`, default `~/.agents/rig/global.md`), the project
`CLAUDE.md`, and the project `AGENTS.override.md` (else `AGENTS.md`), with raw lines,
live lines, live bytes, and the distance to each line target. The global Claude
brain is advisory above 200 raw lines (Anthropic's `CLAUDE.md` memory guidance;
the #798 split landed at 182, a reference point rather than a rule). The project
files' distance to the repository's 255-live-line drift target and the global
Codex brain's 200-raw distance are informational, not advisories. Fix: move
on-demand sections into `$CLAUDE_CONFIG_DIR/rig-rules/*.md` using the #798
pattern, and keep the always-on core small. Doctor never fails an install or
upgrade for instruction size.

Claude Code can also show what it actually loaded: `/context all` (verified in
Claude Code 2.1.333; no published minimum) lists the memory files, and
`/doctor prompt-audit` (Claude Code 2.1.283+) audits `CLAUDE.md`, `AGENTS.md`,
rules, skills, and commands. Both are version-gated, Claude-only surfaces. Codex
and OpenCode have no interactive command equivalent. The Rig installs no hook
for them, and they do not replace `bin/rig doctor` — doctor still checks install
state, manifests, provider config, parity, and truncation.

`InstructionsLoaded` is an optional Claude Code debugging hook that reports which
memory files loaded, with `load_reason` and `file_path`. It has no published
minimum and enforces nothing; The Rig does not install it by default. Add it
yourself only while debugging memory loading, and remove it afterward.

---

## 5. /rig-session-end suggests the wrong session name

**Symptom:** `/rig-session-end` suggests a name containing work from another session or
omitting work from the current one.

**Cause:** The current conversation or exact session record was resolved
incorrectly, or evidence from another session entered the suggestion.

**How naming works:** Every naming entry point calls the shared session-name
generator with evidence reconciled for the exact current session, including
completed work carried across validated continuations and compactions. The
generator applies one naming contract to `/rig-session-name`, `/rig-session-end`,
`/rig-post-merge`, aliases, and provider surfaces. Progress entries, snapshots,
markers, branch history, and other session records are not independent evidence;
only session-tagged records reached through the validated continuation chain may
help recover work already established by the current conversation.

**Fixes:**

- Check `bin/rig session current --json` and `bin/rig session doctor --json` for
  unresolved identity or ambiguous records. Repair the reported identity problem
  before completing a session record.
- Compare the proposed name with work completed across this exact session, including
  earlier segments carried through compaction. Discard unrelated PROGRESS entries,
  checkpoints, and project history as naming evidence.
- If exact recovery is unavailable, `/rig-session-end` may refresh shared project memory
  and `CONTEXT_SNAPSHOT.md` but skips final session-record mutation. Ambiguous,
  duplicate, malformed, or unsafe records stop the write workflow entirely.
  Pruning markers or changing a snapshot date will not repair session identity.

---

## 6. Finding and reading the session log

The hooks write a project-qualified session log to
`/tmp/the-rig-session-<project>.log` by default. Set `RIG_SESSION_LOG` to override
that path. This is the first place to look when a hook misbehaves.

```bash
# Resolve the same default path used by the hooks, unless overridden
REPO=$(git rev-parse --show-toplevel)
SESSION_LOG=${RIG_SESSION_LOG:-/tmp/the-rig-session-$(basename "$REPO").log}

# Read the full log
cat "$SESSION_LOG"

# Watch it live during a session
tail -f "$SESSION_LOG"

# Find the last time the commit sentinel was created or deleted
grep -i "commit\|sentinel" "$SESSION_LOG"
```

The log is ephemeral — it doesn't persist across machine reboots. It's written by
`pre-tool.sh`, `post-tool.sh`, and `stop.sh` on every event. Each entry is
timestamped: `[HH:MM:SS] TOOL: what happened`.

---

## 7. CONTEXT_SNAPSHOT.md is missing after a re-clone

**Symptom:** After cloning the project on a new machine (or for a new teammate),
`CONTEXT_SNAPSHOT.md` doesn't exist in the effective Rig directory's `memory/`
folder and the first session loads all of PROGRESS.md.

**Why this happens:** `CONTEXT_SNAPSHOT.md` is gitignored — it's machine-local
session state. It never travels with the repo. This is intentional.

**Fix:** Run `/rig-session-end` at the end of the first session on the new machine. It writes
a fresh snapshot reflecting the current project state. Subsequent sessions then
orient from the snapshot instead of loading all of PROGRESS.md.

**For the first session only:** the agent loads PROGRESS.md (last 20 entries) as a
fallback. This is slower but correct. No data is lost.

> **Note:** with stealth or external tracking, the Rig directory lives outside the
> repo and `.rigpath` is excluded through `.git/info/exclude`, so neither clones
> with the project. Restore the Rig directory from a backup, sync, or another
> machine, then re-run the installer with the same `--tracking` mode and a
> `--rig-dir` pointing at the restored directory.

---

## 8. Hook crashes with "fatal: cannot lock ref" or "index.lock" on Git 2.39+

**Symptom:** A commit fails with a message like:

```
error: cannot lock ref 'HEAD': unable to resolve reference 'HEAD'
fatal: cannot lock ref
```

or:

```
fatal: Unable to create '.../.git/index.lock': File exists.
```

**Cause:** In Git 2.39+, the index is locked for the duration of the commit
operation. If a hook inside that operation calls `git add` to stage a file,
Git tries to acquire a second lock — which fails because the first lock is
still held.

**Fix:** Replace any `git add <file>` calls inside hooks with:

```bash
git update-index --add <file>
```

`git update-index` writes directly to the index without acquiring the full lock,
making it safe to call from within a hook. It accepts `--add` to stage new files,
`--remove` to unstage, and `--chmod=+x` to mark executable bits.

If you're writing a custom hook for this project and need to stage a file, always
use `git update-index --add` instead of `git add`.

---

## 9. "Commit to 'main' blocked by The Rig"

**Symptom:** A guarded agent commit (`RIG_COMMIT_POLICY=guarded git commit ...`)
on `main` or `master` fails with one of these messages from the Rig `commit-msg`
hook:

```
ERROR: Commit to 'main' blocked by The Rig; create a feature branch.
```

```
ERROR: Direct-to-main commit blocked; only chore/docs subjects are allowed.
```

When no Rig `commit-msg` hook is active, the PreToolUse commit gate prints the
same text prefixed with `Blocked:` instead of `ERROR:`.

**Cause:** Both guards check guarded commits whose current branch is literally
`main` or `master`. The `commit-msg` guard skips commits Git creates while
replaying history (rebase, cherry-pick, revert, or another sequencer run).
For other guarded commits on those branches:

- With the fresh `housekeeping: pr-required` default, every guarded direct
  commit is blocked with the first message.
- With `housekeeping: direct-push`, a guarded direct commit is allowed only when
  its subject is a `chore` or `docs` Conventional Commit (for example
  `chore(rig): log session progress`). Any other type, such as `feat` or `fix`,
  is blocked with the second message.
- With `housekeeping: ask`, the hook blocks with an instruction to ask the user
  to choose `direct-push` for this commit or a feature branch and PR. A malformed
  or duplicate value is refused.

The `housekeeping: ask` commit-msg branch error is:

```
ERROR: Commit to 'main' blocked by housekeeping: ask. Ask the user, then set housekeeping: direct-push for this commit or use a feature branch and PR.
```

Ordinary terminal commits without `RIG_COMMIT_POLICY=guarded` are not checked by
this guard. The `commit-msg` hook consumes the one-use approval before its branch
check, so an attempt it blocks needs fresh approval before retrying; the
PreToolUse gate checks the branch before consuming approval.

**Fix for feature branch projects:** this is the correct behavior. Create a branch
before committing:

```bash
git checkout -b feat/your-change
```

When `branch-prefixes` is configured in `CLAUDE.md`, the hook also reports these
configuration or branch-name errors:

```
ERROR: Invalid branch prefix 'feature//' in CLAUDE.md.
```

```
ERROR: Branch 'wip/no-prefix' does not use a configured branch prefix.
```

Correct the setting to a comma-separated list of valid prefixes, or rename the
branch to start with one of the configured prefixes.

**Fix for projects** that deliberately commit housekeeping changes directly to
`main` (e.g. post-merge memory updates): set this explicit opt-in in the
project's `CLAUDE.md`:

```
housekeeping: direct-push
```

This setting permits direct guarded commits only for `chore` and `docs`
subjects. Feature and fix work still needs a branch. Keep the default
`housekeeping: pr-required` to require a PR, or set `housekeeping: ask` to
require an explicit choice before a base-branch housekeeping commit.

---

## Case-only branch rename says the branch already exists

**Symptom:** Renaming a branch only to change capitalization (for example,
`feat-241` to `FEAT-241`) reports that the target branch already exists.

**Cause:** On a case-insensitive filesystem, a direct `git branch -m` can resolve
the old and new spellings to the same ref path.

**Fix:** Use `/rig-task` or `/rig-ship`'s branch rename helper. It moves the branch through
a collision-checked `tmp/<slug>-rename` ref and then to the desired spelling. If the
second move fails, it attempts to restore the original name and reports any retained
temporary ref. A rename to a genuinely different existing branch remains an error.

---

## `gh pr edit` fails with a Projects (classic) GraphQL error

**Symptom:** `gh pr edit` exits with a `projectCards` or Projects (classic)
deprecation error while changing a pull request's title, body, or labels.

**Fix:** Use the GitHub REST API through `gh api`. Send title and body changes
to `repos/OWNER/REPO/pulls/NUMBER` with `--method PATCH --input FILE`. Add
labels with a JSON payload sent to `repos/OWNER/REPO/issues/NUMBER/labels`
using `--method POST --input FILE`. Read the PR back after each change to
verify the result. For a multiline body, write exact JSON to a file and pass
that file to `--input`.

```bash
gh api repos/OWNER/REPO/pulls/NUMBER --method PATCH --input pr-update.json
gh pr view NUMBER --json title,body,labels,isDraft
printf '%s\n' '{"labels":["LABEL_NAME"]}' > labels.json
gh api repos/OWNER/REPO/issues/NUMBER/labels --method POST --input labels.json
gh pr view NUMBER --json title,body,labels,isDraft
```

---

## A pull request has reviewed labels but is still not mergeable

**Check:** `gh pr view NUMBER --json isDraft,mergeable,headRefOid`.

A draft PR is not mergeable while `isDraft` is `true`, regardless of its review
labels or the `mergeable` conflict result. Once the PR is ready for review,
mark it ready with `gh pr ready NUMBER` and recheck the reviewed head and
required CI before merging.

---

## `gh` uses the wrong account or reports unexpected authentication failures

**Symptom:** `gh` uses a different account than `gh auth status` shows as active,
or a command fails even though the expected account is logged in through the
system keychain.

**Cause:** An inherited `GH_TOKEN` or `GITHUB_TOKEN` environment variable takes
precedence over stored credentials. A stale token can therefore shadow the account
selected in the keychain. Check whether either variable is set without printing its
value:

```bash
env | grep -E '^(GH_TOKEN|GITHUB_TOKEN)=' >/dev/null \
  && echo "A GitHub token variable is set"
```

**Fix:** Remove both variables from the current shell, select the intended stored
account, and identify the repository explicitly when the working directory or
remote could be ambiguous:

```bash
unset GH_TOKEN GITHUB_TOKEN
gh auth switch --user YOUR_GITHUB_LOGIN
gh issue list --repo owner/name
```

For a single command, remove the variables only from that command's environment:

```bash
env -u GH_TOKEN -u GITHUB_TOKEN gh issue list --repo owner/name
```

If the token variables return in a new shell, remove or update the exports in your
shell profile, environment manager, or parent process.

---

## Yarn 4 aborts because `YARN_NO_PROXY` maps to legacy `noProxy`

**Symptom:** A Yarn 4 command exits during configuration loading and reports that
`noProxy` is an unrecognized or legacy configuration setting.

**Cause:** Yarn converts inherited `YARN_*` environment variables into Yarn
configuration keys. `YARN_NO_PROXY` becomes the legacy `noProxy` key, so Yarn can
abort before it runs the requested script. This variable is often inherited from a
shell profile, proxy setup, IDE, or parent process rather than from the project.

**Fix:** Remove `YARN_NO_PROXY` from the Yarn command's environment:

```bash
env -u YARN_NO_PROXY yarn <script>
```

For example:

```bash
env -u YARN_NO_PROXY yarn test
```

If that works, remove or scope the `YARN_NO_PROXY` export at its source. Unsetting
only this variable preserves other proxy variables that unrelated tools may need.

---

## OpenCode project commands or skills are missing

Check the selected provider and delivery inventory from the project root:

```bash
bin/rig doctor --json
```

The `opencode_skills` and `opencode_commands` checks inspect exact Rig-owned
manifest paths. A selected OpenCode target without a recorded baseline is
advisory; a missing or unsafe recorded file fails the check. Inspect the named
paths, then preview a project-only upgrade before applying it:

```bash
/path/to/the-rig/install.sh --project-only --project-agent opencode \
  --target "$PWD" --tracking stealth --strategy agent-plan
```

Use your project's actual tracking mode (`repo`, `local`, `external`, or
`stealth`) and pass `--rig-dir` for a custom external Rig directory. The
installer preserves user-owned `.opencode` files and does not edit OpenCode
project config or MCP settings; it does install the four Rig-owned plugins
under `.opencode/plugins/`. OpenCode global installation, a subagent control
policy, commit-policy parity, and a wrap obligation remain unavailable in this
project tier; native session binding and protected-path pre-write enforcement
ship as project adapters. The pinned runtime (V2 `2.5.0`) and tested modes are listed in the
[runtime contract](opencode-runtime-contract.md).

---

## Still stuck?

Check the session log first (see the project-qualified path in section 6). If the log shows the hook
firing but the wrong behaviour happening, read the relevant hook script directly —
they're in `.claude/hooks/` and `.codex/hooks/` and are plain bash.

If something looks like a Rig bug or a missing feature, log it in
`$RIG_DIR/memory/RIG_GAPS.md` (`.rig/` for repo or local tracking, the `.rigpath`
target for stealth or external tracking) and submit it via `/rig-self-feedback`.

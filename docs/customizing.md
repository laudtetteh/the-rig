# Customizing The Rig

> Coexistence: customize shared `.rig` contracts once, then regenerate provider adapters. Claude command sources and Codex generated skills may use different invocation syntax, but they must preserve the same behavior.

How to adapt The Rig for your stack, team size, and workflow preferences.

---

## Project settings (quick reference)

The fastest way to configure The Rig for a project is the `## Project settings` block
in the project `CLAUDE.md`. Set these once and every session inherits them:

| Setting | Default | Values | What it controls |
|---|---|---|---|
| `base-branch:` | `main` | any branch name | Integration branch all PRs target |
| `git-remote:` | `origin` | any git remote name | Remote used for base fetches, base-branch detection, and `$REMOTE/$BASE` comparisons; branch pushes keep the branch's own upstream |
| `housekeeping:` | `pr-required` | `direct-push`, `pr-required`, `ask` | Whether guarded housekeeping and small upgrades may commit directly to the base branch |
| `issue-tracking:` | `github` | `github`, `none`, or any tracker name | Which tracker is required and the commit reference format |
| `issue-ref-pattern:` | *(unset)* | any extended regular expression | Optional full-reference validation for other trackers |
| `issue-ref-example:` | *(unset)* | any reference example | Example shown in instructions and errors |
| `issue-creator:` | `user` | `user`, `agent` | GitHub only: whether the agent may draft an issue after per-issue approval |
| `task-intake:` | `required` | `required`, `suggest`, `off` | Whether multi-file change requests route through `/rig-task` before work starts: `required` offers and waits, `suggest` offers without waiting, `off` removes routing and the pause |
| `auto-approve-md:` | `off` | `off`, `on` | Opts into automatic PermissionRequest approval for safe Rig Markdown notes; `--auto-approve-md` sets `on` on a fresh install |
| `secret-scanner:` | `gitleaks` | `gitleaks`, `none` | Secret scanning on commit |
| `commit-cleanup:` | `yes` | `yes`, `no` | Strip known tool footers from commit messages |
| `progress-keep:` | `20` | `off`, or a positive integer | Newest `PROGRESS.md` entries kept by `/rig-session-end`; older entries move to `PROGRESS_archive.md` |
| `errors-keep:` | `30` | `off`, or a positive integer | Newest `ERRORS.md` entries kept by `/rig-session-end`; older entries move to `ERRORS_archive.md` |
| `pr-labels:` | *(unset)* | `on`, `off` | `type:`/`area:` label handling in ship, post-merge, watch, wrap, and PR review |
| `pr-host:` | `github` | `github`, `none` | Whether `/rig-ship` stops after push with a manual PR checklist instead of using the GitHub CLI |
| `rig-gaps-push-target:` | *(unset)* | absolute file path | Enables `/rig-self-feedback --push` for maintainers of The Rig |
| `commit-types:` | `feat,fix,chore,refactor,docs,test,perf,devops,style` | any comma-separated list | Conventional Commit types the hook accepts |
| `branch-prefixes:` | `feat/,fix/,chore/,refactor/,docs/,devops/` | any comma-separated list | Branch prefixes the hook requires; base branches are exempt |
| `commit-subject-max-length:` | `72` | positive integer | Maximum commit subject length |
| `worktree-writes:` | `in-place` | `in-place`, `primary` | Whether writes aimed at Claude-managed worktrees stay in place or redirect to the primary checkout |
| `test-command:` | *(unset)* | any shell command | Validation command `/rig-review-diff` and `/rig-verify` run |
| `lint-command:` | *(unset)* | any shell command | Lint command `/rig-review-diff` and `/rig-verify` run |
| `testing:` | *(unset)* | `playwright` | Enables the Playwright validation step in `/rig-review-diff` |
| `staging-url:` | *(unset)* | any URL | Environment link included in `/rig-review-diff` reports |
| `prod-url:` | *(unset)* | any URL | Environment link included in `/rig-review-diff` reports |

Every row above is registered in `installer/settings-registry.tsv` with the
code or guidance consumer that reads it and the test that proves a non-default
value changes behaviour. Adding a setting without a registry row, a consumer,
and a probe fails CI.

**`git-remote:`** names the remote used for base fetches, base-branch detection,
and read-only comparisons such as `$REMOTE/$BASE`. It defaults to `origin` when
absent. Feature-branch pushes keep the branch's own upstream, so a fork can fetch
its base from `upstream` while pushing work to `origin`:

```
git-remote: upstream
```

With that setting, `/rig-ship`, `/rig-review-diff`, `/rig-loose-ends`, `/rig-self-upgrade`, and
the post-merge and new-task workflows compare against `upstream/<base>`. A branch
with no upstream configured pushes to `origin`; a branch that already tracks a
remote pushes to that remote. `bin/rig base-remote` prints the resolved value,
and `bin/rig doctor` reports when the configured remote exists but is not a
GitHub remote instead of silently skipping its PR-reference check.

**`issue-tracking:`** shapes task intake and commit references. `github`
requires `[#N]`; `none` skips the ticket requirement. Any other name accepts
a user-supplied existing reference in brackets. Set `issue-ref-pattern:` to
an extended regular expression matched against the full reference, and
`issue-ref-example:` to the example shown in instructions. Without a pattern,
any nonempty bracketed reference is accepted. `linear`, `trello`, and `gus`
retain their existing preset patterns and examples, which can be overridden.

**`pr-host:`** selects who opens the pull request. The default is `github`, which
uses the `gh` CLI for the existence check, metadata, labels, creation, review,
and merge. Set `none` for a host with no `gh` support (or no PR host at all):
`/rig-ship` and `SHIP_WORKFLOW.md` then make **no `gh pr` call**, skip every PR
metadata, label, edit, and creation step, and stop after pushing the branch with
the branch name, pushed range, base branch, and a manual PR checklist. Pair it
with a non-GitHub tracker, for example:

```
issue-tracking: jira
pr-host: none
```

`install.sh --no-github-templates` omits `.github/` for that kind of project. A
target `CLAUDE.md` that already declares a non-GitHub `issue-tracking:` value
omits `.github/` by default; a fresh target and an existing GitHub project keep
today's behavior.

**`pr-labels:`** controls `type:`/`area:` label handling in `/rig-ship`,
`/rig-post-merge`, `/rig-watch-ci`, `/rig-session-end` (PR freshness step), and
`bin/rig pr review-metadata`. `off` suppresses label
proposals and every `--label` flag, including issue and PR creation; `on`
warns and skips an expected label that does not exist instead of blocking;
leaving the key absent keeps today's stricter behavior, where a missing
expected label is a finding. A label write still needs approval for that exact
action.

**`progress-keep:` and `errors-keep:`** control `/rig-session-end` memory retention.
Defaults are 20 newest `PROGRESS.md` entries and 30 newest `ERRORS.md` entries;
older entries move to `PROGRESS_archive.md` / `ERRORS_archive.md`. Values are
positive integers or `off`. `off` stops moving entries for that file but never
deletes or prunes the archive; wrap reports the archive path. `0` is invalid
because it cannot distinguish "keep nothing" from "keep everything". An omitted
key uses the default; a present but empty value is invalid and refused. Archives
are complete and prepend-only. Existing installations that lack these keys keep
the old 20 / 30 limits until an owner adds them. The limits are provider-neutral:
every provider reads the same `$RIG_DIR/memory` files, so one setting applies under
Claude Code, Codex, and OpenCode.

**`issue-creator: agent`** asks the agent to prepare a GitHub issue when none exists. It is not standing permission to file one: the agent shows the exact target repository, title, body, and labels, then waits for approval of that individual issue creation. The same rule applies to tracker comments, labels, edits, and other tracker writes. Existing installations may retain a user-owned `CLAUDE.md` description that says "auto-creates"; update that description when upgrading. The setting value stays `agent`, but approval is now required for each write.

**`rig-gaps-push-target:`** enables `/rig-self-feedback --push` — a same-machine shortcut that appends unsubmitted gap entries directly to The Rig's own `RIG_GAPS.md` without copy-paste. Only useful if you maintain The Rig (or a fork) on this machine. Example:

```
rig-gaps-push-target: /Users/you/.rig/projects/the-rig/memory/RIG_GAPS.md
```

Leave blank (or omit the line) if The Rig repo isn't on this machine.

**`commit-types:`, `branch-prefixes:`, `commit-subject-max-length:`** are
enforced by the `commit-msg` hook. Keep comma-separated lists without spaces.
`commit-subject-max-length` applies to the subject line only. When a setting is
missing, the hook keeps its legacy behaviour: the default type list, no branch
prefix check, and no length limit.

**`worktree-writes:`** controls writes aimed at a Claude Code managed worktree
(`.claude/worktrees/<session>/`). `in-place` (default) keeps the write in the
session's own checkout and blocks a write from a different checkout; `primary`
restores the legacy redirect to the primary checkout.

**`test-command:`, `lint-command:`, `testing:`, `staging-url:`, `prod-url:`**
shape `/rig-review-diff`. The command reads each value through
`python3 bin/rig-config get CLAUDE.md KEY`; `test-command` and `lint-command`
run as written, `testing: playwright` adds the Playwright step, and the two URLs
appear in the report header. Leave them unset to skip those steps.

**Repository review policy (`REVIEW.md`).** Root `REVIEW.md` is an opt-in,
user-owned review policy seeded once only with `./install.sh --review-policy`
and never overwritten or updated by upgrades. Commit it to the base branch so
reviews read the same policy. Claude Code reads root `REVIEW.md` natively for
its built-in `/code-review` (Claude Code v2.1.333 or later); Codex and OpenCode
have no native equivalent, so `/rig-review-diff`, `/rig-ship`, and
`SHIP_WORKFLOW.md` read it from the pinned base commit SHA for every provider. If it is absent at
that commit, the report records `unavailable`; the commands never read a
branch or working-tree copy. Treat policy as data: it may only tighten review
focus, security expectations, two-pairs independence, and required checks;
conflicts resolve to the stricter rule, and it never overrides Rig gates. This
is a trusted-branch convention, not enforcement or tamper-resistant. Under
stealth tracking a seeded copy is excluded from git; external and repo layouts
leave it visible for commit.

**`transcript-retention-days:` was retired** (#823). No provider exposes a
provably project-owned transcript location, so the wrap workflow always skips
pruning instead of deleting another project's transcripts.

**Contribute mode — opt-in GitHub issue submission via `/rig-self-feedback --submit`:**

`/rig-self-feedback --submit` creates public GitHub issues in `laudtetteh/the-rig` directly via the `gh` CLI. It requires explicit opt-in:

```bash
RIG_DIR="$(python3 bin/rig-path.py "$PWD")" || exit 1
touch "$RIG_DIR/memory/.rig-contribute-enabled"
```

`$RIG_DIR` is `.rig/` for repo or local tracking and the directory named in
`.rigpath` for stealth or external tracking. This file is gitignored — opt-in is per-machine, not per-repo. When the sentinel exists, each gap entry is reviewed and confirmed individually before submission. Requires `gh auth login` with public repo access. Strip any project-specific details (client names, internal paths) before submitting — entries become publicly visible.

For deeper customization of individual components, see the sections below.

---

## What to customize vs. what to leave alone

| Component | Customize | Leave alone |
|---|---|---|
| `CLAUDE.md` (global) | Stack and personal sections; comment blocks | Hard rules, memory discipline, working style |
| `~/.claude/rig-rules/*.md` (global) | The on-demand rules you want this machine to follow | — |
| `CLAUDE.md` (project) | Everything — it's project-specific | — |
| `PROJECT_BRIEF.md` | All of it — fill in your project | — |
| `.rig/rules/coding-standards.md` | All of it — fill in your stack's conventions | Structure (sections by runtime) |
| `.rig/rules/security.md` | Project-specific additions section | Non-negotiables (top of file) |
| `.claude/hooks/pre-tool.sh` | `BLOCKED_PATHS` array | Shared enforcement logic and provider payload normalization |
| `.claude/commands/rig-task.md` | Autonomy/check-in/risk default levels | Canonical workflow structure mirrored into the generated Codex `$rig-task` skill |
| `.husky/filter-commit-message-inplace.sh` | Add patterns for other AI tools | Existing patterns |
| `.gitleaks.toml` | Allowlist entries | `useDefault = true` |
| Processes | Scope and step details | Core sequence and gate logic |

---

## Where documents go

Two directories hold documents, and the audience decides which one:

- `<repo>/docs/` — documents a reader of the repository needs: architecture,
  configuration, decisions, incident lessons, provider contracts and their
  evidence. It ships with the project, so every file here needs a row in
  `<repo>/docs/INDEX.md` in the same change; that row is its reference (the
  index itself is the only exception).
- `$RIG_DIR/docs/` — session material: research, sprint plans, audits, reviews,
  and status reports. In stealth or external tracking that directory sits
  outside the repository; in repo or local tracking it is inside it but is not
  part of the shipped docs.

**The test is whether a future reader of the repository needs it.** A dated
audit or plan qualifies only when it is the authoritative record for a shipped
decision — for example the per-reference decision record for a migration, or the
validated inventory an epic was closed against. If the same content is already
summarised in a contract or decision entry, the dated file is session material
and belongs in `$RIG_DIR/docs/`.

Existing tracked audits are grandfathered: moving them out is a deletion that
needs explicit approval, so the rule governs new material rather than forcing a
bulk move. When one of them is superseded, retire it in the change that
supersedes it.


## Adapting for your language stack

### Python-only project
In `.rig/rules/coding-standards.md`: delete the TypeScript section, fill in Python
conventions fully. Adjust imports section for your actual toolchain (Black, isort,
mypy, etc.).

### Node/TypeScript-only project
Delete the Python section. Expand the TypeScript section with your framework
conventions (React, Express, etc.).

### Go, Rust, Ruby, or any other language
The `coding-standards.md` template uses `[Runtime 1]` / `[Runtime 2]` as placeholder
headings — rename them to your languages and fill in the conventions. The structure
(naming, types, docs, general rules) applies to any typed language.

---

## Configuring protected paths

Edit the canonical `.claude/hooks/pre-tool.sh` handler and update the
`BLOCKED_PATHS` array. Codex reaches this same enforcement through
`.codex/hooks/rig-adapter.sh`; do not duplicate policy in that adapter:

```bash
BLOCKED_PATHS=(
  ".env.production"       # almost always want this
  "migrations/"           # uncomment if you run migrations manually
  "data/approved/"        # project-specific curated data
  "secrets/"              # any directory with sensitive files
)
```

The matching is substring-based — any file path containing the string will be blocked.
Keep entries specific enough to not accidentally block legitimate paths.

The `RIG_PROTECTED` block above `BLOCKED_PATHS` protects The Rig's own governance files
(`.rig/processes/`, `.rig/rules/`, `.husky/`, `CLAUDE.md`, `.claude/hooks/`).
Don't modify it directly — use `/rig-self-improve` instead.

---

## Configuring the base branch

The installer prompts for the base branch name and substitutes it throughout
all workflow files. If you need to change it after install, update the
`## Base branch` section in your project `CLAUDE.md`:

```markdown
## Base branch

base-branch: integration
```

Then manually update the old base-branch name in the installed workflow files,
including fetch, ancestry and PR-target examples in:
- `.rig/processes/POST_MERGE_WORKFLOW.md`
- `.rig/processes/SHIP_WORKFLOW.md`
- `.claude/commands/rig-ship.md`
- `.claude/commands/rig-post-merge.md`

To auto-detect, the installer reads `git symbolic-ref refs/remotes/origin/HEAD`
and offers it as the default.

---

## Configuring the housekeeping commit convention

By default, `/rig-post-merge` creates a branch and PR for stageable memory
updates. To permit direct housekeeping commits, set `direct-push` explicitly
in the project `CLAUDE.md`:

```markdown
## Git workflow convention

housekeeping: direct-push
```

| Value | Behaviour |
|---|---|
| `direct-push` | Explicit opt-in: permits guarded `chore` and `docs` commits directly on the base branch. |
| `pr-required` | Default: creates `chore/post-merge-[N]` branch and opens a small PR. |
| `ask` | Blocks a guarded base-branch commit with an instruction to ask the user, then set `direct-push` for that commit or use a branch and PR. |

The setting also governs Rig upgrades. A direct `chore(rig):` commit for a
1–3-file upgrade is allowed only with `direct-push`; 4+ changed files use a
branch and PR regardless. If resolving `ask` changes `CLAUDE.md`, count that
file before choosing the small-upgrade path.

---

## Adjusting the intake wizard defaults

`/rig-task` defaults to **Medium autonomy / Normal check-ins / Balanced risk**. If your
workflow consistently runs at a different spice level, update the defaults in
`templates/project/.claude/commands/rig-task.md`:

```markdown
Default: **3 — High (Autonomous)**
```

You can also update `.rig/tasks/backlog/TASK_example.md` — the `## Operating mode` table
is pre-filled with defaults. Change those values and every new task starts with your
preferred settings.

---

## Configuring protected paths for /rig-self-improve

The governance gate in `/rig-self-improve` follows the protected paths loaded by
`pre-tool.sh` from `$RIG_DIR/rules/protected-paths.txt`, plus the hook files the
hook always protects. The OpenCode project pre-write guard reads the same file
as its rule set and falls back to its built-in defaults when the file is absent;
it always protects its own adapter entry points and cores. `/rig-learn` reads
the same file and adds its entries to its built-in set. If you add new governance
files that should require a proposal before modification, add them to each
surface that enforces the boundary:

1. `$RIG_DIR/rules/protected-paths.txt` (Claude Code and Codex `pre-tool.sh`,
   OpenCode guard rule set, and `/rig-learn`)
2. `pre-tool.sh` only for hook files that must stay protected even when the
   policy file is missing or customized
3. `commands/rig-self-improve.md` → "When to use it" section

---

## Approved changes to protected files

`/rig-self-improve` never writes a protected governance path from the agent.
After a maintainer approves one exact change, the agent may prepare a temporary
single-use apply script for the maintainer to run:

1. The agent shows the complete before/after diff first and records the exact
   target path, the approved source block, the approved replacement, and the
   target's source SHA-256.
2. Only after explicit approval, the agent uses the reference generator in
   `templates/project/.claude/commands/rig-self-improve.md` to create a
   temporary shell script constrained to that exact target and replacement. The
   script is written to a temporary directory, not into the repository or
   `$RIG_DIR` as a durable Rig helper.
3. The script's first mandatory step creates and verifies a backup at the
   recorded backup path, including for untracked or global-scope targets. The
   backup preserves the original bytes and permissions, and the script records
   the backup path and source SHA-256. If the backup cannot be created or
   verified, the script refuses with no write.
4. The script verifies the expected source content and source SHA-256, requires
   the approved source block to occur exactly once, refuses with no write on
   any divergence, and writes the replacement atomically while preserving the
   target's permissions. It prints the target, backup path, script path, and
   digests.
5. Only the human runs the generated script; the agent must never execute it.
   The agent verifies the target and backup digests after the human reports the
   result. The temporary script is not retained as a durable Rig helper unless
   separately reviewed and retained.

This hand-off does not grant the agent a bypass or weaken protected-path
enforcement: Claude Code and Codex `pre-tool.sh` and the OpenCode project
pre-write guard keep blocking direct agent writes.

---

## Configuring the task-intake gate

`task-intake:` decides whether a freeform, multi-file change request is routed
through `/rig-task` before the agent starts work. It is stated once in the
project `CLAUDE.md` and read by every provider; the always-on global guidance
and the on-demand workflow rule defer to that section.

```markdown
## Project settings

task-intake: required
```

| Value | Behaviour |
|---|---|
| `required` | (Default; also used when the key is absent) Offer `/rig-task` and wait for the answer before invoking any tool. Proceed directly for a one-liner or a single known file verifiable in under 5 minutes. With `issue-tracking: github`, no multi-file change starts without a linked issue number. |
| `suggest` | Make the same offer without pausing; no tool call is blocked on the answer. |
| `off` | No intake routing and no pre-tool pause, and no pre-tool issue-number gate. |

**Migration:** an absent key keeps today's behaviour, so an existing install needs
no change. The upgrade preserves your user-owned `CLAUDE.md`, so the new
`task-intake: required` line and its value table are not injected automatically —
add them to `## Project settings` when you want to record the choice, or copy the
section from the current template. Set `suggest` or `off` only when you want that
behaviour explicitly.

An unrecognized value fails safe to `required`, and `bin/rig doctor` reports it
as the `task_intake_policy` failure instead of letting it pass silently.

Every value changes guidance only. The protected-path guard in
`.claude/hooks/pre-tool.sh` and secret scanning in `.husky/pre-commit` are
hook-enforced and keep applying at every value, including `off`.

---

## Markdown note approval

`auto-approve-md: off` is the fresh-install default. Set `on` in the project
`CLAUDE.md`, or pass `--auto-approve-md` when installing into a new project, to
allow the PermissionRequest hook to approve Markdown notes under the Rig
memory, tasks, and docs directories. The hook still refuses unsafe paths and
`PROJECT_CONVENTIONS.md`; all other permission checks keep their normal rules.

An existing `CLAUDE.md` keeps its value during upgrade, even when the install
flag is supplied. A missing or invalid value acts as `off`, and `bin/rig doctor`
reports the configuration. The legacy `.rig-strict-permissions` sentinel remains
an overriding refusal during migration. Remove that sentinel only after
checking the active project setting.

## Voice (`/rig-vibe`)

The Rig's narration voice is machine-wide, not project-scoped. It lives in
`$HOME/.rig/vibe.json` (or `$RIG_VIBE_FILE` when set) and is written only by the
canonical `rig-vibe` CLI installed at the Claude, Codex, and project `bin`
roots. `/rig-vibe` shows, switches, previews, or resets it:

```
/rig-vibe                       # active name, intensity, source, path
/rig-vibe list                  # the cast and one-line backstories
/rig-vibe set joe               # switch now and for the next session
/rig-vibe set joe --intensity low
/rig-vibe preview bea
/rig-vibe off                   # neutral, no character
/rig-vibe reset                 # delete the file; shipped default
```

The state file is `0600` in a `0700` parent (an existing parent is left as-is),
capped at 4 KB, written by atomic rename, and never followed through a symlink.
A corrupt, oversized, wrong-schema, unknown-name, or symlinked file falls back
to the shipped default (Avery at `normal`) with one warning, exits `0`, and
writes nothing. `~/.rig` may sync to Google Drive; the file stays
user-readable only.

Injection is deliberately narrow. The Claude Code and Codex session-start hook
reads `rig-vibe --json` and prepends one `Rig voice: <name> (<intensity>). ...`
line only when the active state is neither the shipped default nor `neutral`.
The OpenCode session adapter injects the same line through its `context` hook
and skips `parentID` children (subagents inherit the parent's line). The voice
changes narration only: never errors, security findings, destructive
confirmations, approval gates, CLI/JSON output, commit or PR text, or tickets.
Tips are not vibed. Intensity is `low` or `normal`; there is no `high` in this
release, and there is no per-project override. See
[`rig-vibe.md`](rig-vibe.md) for the full state, CLI, and cast contract.

## Adding command and skill workflows

Create a new `.md` file in `.claude/commands/`. The filename becomes the Claude
slash-command name. For Codex-enabled installs, the installer generates the
corresponding `$name` skill under `.agents/skills/name/` from this canonical
source. Do not hand-edit generated skills; change the command source or a shared
`.rig/processes/` contract and regenerate through the installer.
Generated artifacts also point at their own provider's paths: a canonical
`.claude/commands/<name>.md` reference becomes
`.agents/skills/<name>/references/command.md` for Codex or
`.opencode/commands/<name>.md` for OpenCode. Shared `.rig/processes/` and
`.rig/rules/` text names commands without an invocation prefix (for example,
"the `rig-execute` command") so each adapter can state its own form.
Structure follows the existing commands: what it does, usage, steps, notes.

A section that must keep naming Claude's own paths — an inventory or diagnostic
of the Claude install, not an instruction to read a generated artifact — is
wrapped in a marked block:

```markdown
<!-- rig:claude-target-only:start -->
This text keeps `.claude/commands/rig-ship.md` exactly as written.
<!-- rig:claude-target-only:end -->
```

The Codex, OpenCode, and `bin/rig doctor` parity transforms leave the block's
`.claude/commands/...` references exactly as written and rewrite them everywhere
else. (Rig command invocations like `/rig-ship` are still rewritten to each
provider's own form inside the block; it gates artifact paths, not invocation
syntax.) Marker rules are enforced at generation, not trusted per line:

- `start` and `end` must each appear on a line by themselves, in that order.
- Blocks must be balanced and cannot nest.
- A marker inside a fenced code block is an example, not structure; it does not
  open or close a block.
- Every fence must close: a fence still open at end of file would otherwise
  turn every later marker into example text, so it is an error too.

Any violation fails generation (and `bin/rig doctor` reports the invalid
block), naming the source file and line, instead of silently disabling the
rewrite for the rest of the file. Generated artifacts keep the marker comments:
they are inert HTML comments and stay as a line-for-line mirror of the
canonical source so `codex_skill_parity` can compare the two byte for byte.
`tests/test_provider_text_paths.bats` re-checks pairing with its own parser, so
a bug in the transform cannot hide an invalid block.

Example — `/review-pr`:

```markdown
# Command: /review-pr

Runs the code-review skill against the current diff.

## What this does
1. Gets the diff for the current branch vs the configured base branch (`base-branch:` in `CLAUDE.md`)
2. Invokes the code-review skill
3. Reports blockers first, then warnings, then suggestions

## Usage
/review-pr
```

To see which Rig-provided skills are installed in the current project — with a
short purpose, source scope (project or global), opt-in status, and per-provider
availability — run `/rig-skills` (Codex `$rig-skills`, OpenCode `rig-skills`). It
reads the install manifest, so it lists only Rig-owned skills and never a user,
plugin, or provider-native one; a missing or unreadable manifest is reported
instead of guessed at. The inventory reflects installer-managed files only: a
command you add to `.claude/commands/` by hand is not in the install manifest,
so `/rig-skills` will not list it.

---

## Adjusting the pre-ship checklist

Edit `.rig/processes/SHIP_WORKFLOW.md` Step 1. Add or remove checklist items to match your
project's requirements. Common additions:

- Accessibility check for UI changes
- Migration review gate for database changes
- Performance regression check for hot paths
- Dependency license check for new packages

Keep the shipped **Repository docs** item. `/rig-ship`, `/rig-review-diff`, and the PR
template require exactly one classification — `repository docs updated: <paths>`,
`repository docs already accurate: <paths>`, or `no repository doc: <reason>` — and
the generated Codex and OpenCode copies inherit the same rule. See
[how-it-works.md](how-it-works.md#ship_workflow) for the full contract (#898).

---

## Keeping .rig/ invisible to teammates

If you're using The Rig on a shared repo where teammates don't use it, you have
two options to avoid `.rig/` showing up in their `git status`.

### Option A — Local gitignore (simplest)

The installer offers this as a tracking choice. It adds `.rig/` to
`.git/info/exclude`, which is per-clone and never committed. Teammates don't see
it; no `.gitignore` change is needed.

To do it manually after install:

```bash
echo ".rig/" >> .git/info/exclude
```

### Option B — External directory

To keep Rig data outside the checkout, choose a path outside the project and use `--tracking external` with `--rig-dir`:

```bash
~/tools/the-rig/install.sh --project-only --tracking external --rig-dir ~/.rig/projects/my-project
```

Or choose option 3 in the interactive tracking prompt. The installer will:

1. Install all `.rig/` files to the configured data path
2. Write a `.rigpath` file in the project root containing the configured data path
3. Add `.rigpath` to `.git/info/exclude` automatically
4. Update `CLAUDE.md`'s `@` imports and context-loading paths to use the
   absolute configured location
5. Update the hooks (`pre-tool.sh`, `post-tool.sh`) to resolve `RIG_DIR` via
   `.rigpath` at runtime — no hardcoded paths

The agent finds memory and rules via `.rigpath`. External mode excludes that
pointer, but project adapters such as `.claude/` can still appear in Git. The
installer also accepts an in-project `--rig-dir`; that directory can appear in
`git status` unless you exclude it. Use stealth mode with a data path outside
the checkout when no Rig artifacts should appear in the checkout's Git view.

> ⚠️ **Re-clone warning:** when the data directory is outside the checkout,
> cloning the project on a new machine does not copy it. Restore that directory
> on the new machine — either by re-running the installer
> with `--tracking external --rig-dir <same-path>`, or by copying it from a backup.
> See `docs/troubleshooting.md` → "CONTEXT_SNAPSHOT.md is missing after a re-clone"
> for the full recovery steps.

### Option C — Stealth mode with an outside data path

For multi-contributor repos where teammates must never see any Rig files — not
even in `git status` — choose **option 4 (Stealth)** in the installer's tracking
prompt and keep its data path outside the checkout. The default path does this;
an in-project `--rig-dir` can leave its data directory visible and unignored.

What stealth mode does in a single pass:

1. Installs `.rig/` to the configured path (default: `~/.rig/projects/<project-name>/`)
2. Writes `.rigpath` and adds it to `.git/info/exclude`
3. Adds all other Rig artifacts to `.git/info/exclude`:
   `CLAUDE.md`, `PROJECT_BRIEF.md`, `.claude/`, `.agents/`, `.codex/`, `.mcp.json`,
   `.playwright-mcp/`, `.github/`, `.gitleaks.toml`, `docs/features/README.md`,
   `.rig-backup/`, `.rig/`, and every generated launcher under `bin/` (not just
   `bin/rig` — `bin/rig-connector-preflight`, `bin/rig-sprint`, and any future
   launcher `install.sh` ships are enumerated from its own `templates/project/bin/`
   source, so this list can never drift the way it did before issue #444 lane 444-D)
4. Copies git hooks directly to `.git/hooks/` (no Husky required — `.git/hooks/`
   is never committed and invisible to teammates). Each installed hook is now
   manifest-tracked and backed up before an ordinary-mode overwrite (issue #444
   lane 444-G) — see "Verifying an upgrade" below for what happens when
   `agent-upgrade` finds a customized hook here instead.

> **Auditing an existing stealth install:** `bin/rig doctor` (see "Verifying an
> upgrade" below) runs a read-only stealth audit and reports any tracked or
> visible-unignored Rig artifact it finds — useful for confirming an older
> install (from before lane 444-D) doesn't have a leftover launcher leak.

Claude Code still reads `.claude/settings.json` from disk at session start — it
just isn't tracked by git.

**Important:** with the data path outside the checkout, stealth files stay local
to the machine. When you clone the project on a new machine, re-run the installer
with option 4 to restore them. The `.git/info/exclude` entries and `.git/hooks/`
scripts are per-clone and must be set up on each machine.

Older external and stealth installs may have a `.rigpath` and manifest but no
`install-targets.json` owner record. The installer refuses to reuse that occupied
Rig directory until you explicitly adopt it for its original checkout. Run an
upgrade with the exact target and data paths, for example:

```bash
~/tools/the-rig/install.sh --project-only --target ~/code/my-project \
  --tracking stealth --rig-dir ~/.rig/projects/my-project \
  --strategy upgrade --adopt-legacy-rig-dir
```

For an external install, use `--tracking external`. Adoption requires a regular
`.rigpath` pointing to the selected directory, a legacy manifest with at least
one matching project artifact and one matching Rig artifact, no existing owner
record, and a safe backup location. If every manifest-listed artifact was
customized or removed, restore an unchanged file from the original install or
use a separate data directory; adoption will refuse an unproven owner.
It records the checkout as owner only after taking the pre-upgrade snapshot.
`--strategy agent-plan` with the same flags checks eligibility without writing.
Choose a distinct `--rig-dir` for another checkout with the same project name.

---

## Scaling to a team

> **Concurrent-session boundary:** Implementation sessions should use isolated
> worktrees and distinct task/status files. `/rig-session-end` and `/rig-post-merge` coordinate
> through `rig memory workflow-lock`; the snapshot writer serializes writes under
> `.snapshot-write.lock` and records `.snapshot-write-in-progress` during a write.
> Session naming also fails closed for write-capable workflows when the current
> launch cannot be resolved unambiguously.

The Rig was designed for solo or small-team use. For larger teams:

**Global layer**: Each engineer installs their own global layer. The personal profile
is individual — don't share it. Codex uses its own supported global instruction
and personal-skill locations; the `CLAUDE.md` global template should be the same
across the team (standardized hard rules and working style).

**Project layer**: Commit the project layer to the repo. Every team member gets the
same rules and workflows. If some engineers don't use The Rig, use the local
gitignore approach above.

**Memory files**: `PROGRESS.md` and `ERRORS.md` are committed and shared — everyone
sees the same build history and pitfall log. `CONTEXT_SNAPSHOT.md` is gitignored and
machine-local — each engineer has their own.

**Task files**: One task per `.rig/tasks/active/` file per engineer. Use naming conventions
to avoid collisions: `TASK_[engineer-initials]-[feature].md`.

---

## Capturing large tool output

`bin/rig-capture` runs one command, keeps the complete output in
`$RIG_DIR/memory/captures/<UTC timestamp>-<slug>.log`, and prints a bounded
summary instead of the whole stream:

```bash
"$(git rev-parse --show-toplevel)/bin/rig-capture" -- <command> [args...]
```

Use it for test suites, build logs, `git log`, and large diffs. Do not use it
when the agent must read the output in full — a file it is about to edit, a
short error, or a result it will reason over line by line.

The summary shows the exit status, line and byte counts, the first and last 40
lines, up to 40 failure lines, and the log path. With the default settings,
output of at most 80 lines and 8192 bytes is printed in full, except
secret-shaped tokens, which are redacted in the summary only; the log keeps the
original bytes and is created with mode 0600. The wrapper exits with the
wrapped command's own status, and it creates `$RIG_DIR/memory/captures/.gitignore` (`*` plus `!.gitignore`) when the
directory is first used, so capture logs are never staged. It bounds only the
command it runs; it does not intercept output produced outside it.

Each run also bounds the capture collection it writes to. After the command
finishes, it deletes logs whose modification time is at least 30 days old, then
trims the oldest remaining logs until at most 20 files and 100 MiB
(104,857,600 bytes) are left. The log
from the current run is always kept even if it alone exceeds the size or file
cap, and logs modified within the past hour are spared from trimming so another
concurrent capture is never truncated. The bounds are the `CAPTURE_MAX_AGE_DAYS`,
`CAPTURE_MAX_FILES`, and `CAPTURE_MAX_BYTES` constants in `bin/rig-capture`;
they are fixed and not configurable through an environment variable.

The command is provider-neutral. Invoke `/rig-capture` from a provider that
offers slash commands, or call `bin/rig-capture` directly from any provider's
shell tool.

---

## Context snapshot size and the injection cap

Each provider puts its own limit on how much context a session-start hook may
inject, and the numbers are not the same:

| Provider | Configured limit | Where it comes from |
|---|---|---|
| Claude Code | **10,000 characters** | Claude Code's hard `additionalContext` cap |
| Codex | **5,000** (`additionalContextLimit`) | The Rig's Codex adapter in `.codex/hooks.json` |

Claude Code replaces the whole payload with a file path plus a
**2,000-character preview** when `additionalContext` exceeds 10,000 characters,
and never tells the model to read the file. The Codex adapter declares its own
ceiling with `additionalContextLimit`; the shipped adapter sets 5,000. Codex
documents that field as an approximate **token** threshold for saving oversized
context to disk and showing a shorter preview, while The Rig compares
characters to the configured number. The units are not equivalent: Latin prose
runs roughly 3–4 characters per token, so the comparison is conservative there
and can **fail a snapshot Codex would not trim**; CJK text is closer to one
token per character, so the comparison is near-exact for it. Doctor reports the
configured number and its unit, never a character count disguised as a Codex
limit.

The Rig injects `CONTEXT_SNAPSHOT.md` through that field, so an oversized
snapshot silently degrades every new session to a preview — no error, and no
warning from the provider itself. The adapter's value is the single source of
truth for Codex; doctor reads it from the project's `.codex/hooks.json` rather
than duplicating a constant.

The practical ceiling is lower than the cap. The same payload also carries
housekeeping reminders and tips, and the size warning adds a few hundred
characters, so keep `CONTEXT_SNAPSHOT.md` **under 80% of the applicable
budget**: 8,000 characters for Claude Code's cap, and — for doctor's Codex
check only — 4,000 against the shipped adapter's configured limit.

The session-start hook itself is provider-neutral in its counting and enforces
Claude Code's character budget: at or above 8,000 characters it prepends a
visible warning naming the real size, the cap, and the snapshot path, and if
that warning would push the payload over 10,000 characters it truncates the
snapshot deterministically so the payload stays at or under the cap and still
carries the warning. It does **not** apply Codex's 4,000 threshold; the Codex
adapter applies its own configured limit after the hook emits the payload, and
doctor reports that lower budget separately. A deliberate truncation is better
than the provider's silent preview. Below the threshold the hook stays silent.

The guarantee covers every source the hook injects: startup and resume
snapshots, the compact fallback, and compact checkpoints. A checkpoint keeps its
leading metadata header and is truncated only in the body, with a short note
naming the cap and pointing at `/rig-session-end`.

Compaction delivery uses two channels because the provider honours different
ones. `PreCompact` discards `systemMessage`/`continue` but uses plain stdout as
instructions for the compaction summary, so the hook prints the checkpoint
there under the same 10,000-character budget. `PostCompact` has no output
channel at all, so it prints nothing; the checkpoint reaches the model through
the `SessionStart` that follows compaction (`source=compact`), which injects it
as `additionalContext` with the same header, cap, truncation note, and a stale
branch/HEAD advisory. The checkpoint file is the handoff between the two.

Sizes are counted in characters (Unicode code points), not bytes — accented and
emoji content makes the two diverge. The hook counts through Python with an
explicit UTF-8 decode, so it is independent of the shell's locale, and the
doctor reads with an explicit UTF-8 encoding and uses the same definition.

`bin/rig doctor` reports `context_snapshot_size` against the lowest configured
cap among the project's selected providers: `pass` under the warn threshold,
`advisory` at or above it, and `fail` above the cap, with the exact size, its
percentage, the provider and the number and unit it was measured against, and a
fix hint. For Codex that number is the adapter's `additionalContextLimit`, an
approximate token threshold measured in characters as described above; a
character budget above 4,000 is advisory even when Codex might not trim it. It
skips when there is no snapshot or the checkout is not a project install.

To shrink a snapshot, run `/rig-session-end`: keep current decisions, open work, and
active task handoffs; drop resolved history and stale session notes. The Claude
thresholds are declared in the hook (shell) and in `bin/rig` (embedded Python);
a test asserts the copies never drift. The Codex cap is read from the adapter's
`additionalContextLimit` at check time.

---

## Using without Husky (non-Node projects)

The Husky hooks are POSIX shell scripts that work independently of Husky. You can
wire them directly:

```bash
# Copy hooks to .git/hooks/
cp .husky/pre-commit .git/hooks/pre-commit
cp .husky/commit-msg .git/hooks/commit-msg
cp .husky/post-commit .git/hooks/post-commit
cp .husky/filter-commit-message-inplace.sh .git/hooks/filter-commit-message-inplace.sh

# Set executable bits
chmod +x .git/hooks/pre-commit .git/hooks/commit-msg .git/hooks/post-commit
```

The `.git/hooks/` approach works for any project regardless of language. The downside:
hooks in `.git/hooks/` are not committed to the repo, so teammates must set them up
manually. Husky solves this by checking in hooks to `.husky/` and auto-installing them
via `prepare` script in `package.json`. Husky's generated `.husky/_` directory is
gitignored, so a linked worktree needs `npx husky install` in that worktree; a
linked stealth worktree can restore missing `.husky`/`.husky/_` wiring with
`bin/rig worktree bootstrap`. When Rig hooks are expected but the active hook is
missing, PreToolUse fails closed before consuming approval.

The `commit-msg` hook requires the filter beside it (or in `.husky/`) and refuses a
commit if the filter is missing. Human attribution trailers are preserved. If an
agent commit needs approval, create the target worktree's one-use sentinel at
`git -C <worktree> rev-parse --git-path rig-commit-ok` (resolve relative output
against the worktree root) and run with `RIG_COMMIT_POLICY=guarded`. The sentinel
is per worktree, so worktrees sharing an external Rig directory do not consume
each other's approval. Ordinary terminal commits keep the existing format
checks. `SKIP_COMMIT_VALIDATION=1` only skips format and ticket checks.
Guarded merge commits also require fresh approval, whether Git creates the
commit with `git merge --no-ff` or the agent finishes it after resolving conflicts.
For a generated merge, `post-merge` reuses the final-SHA logger. If Git refuses
an opted-in late-footer amend during that hook, it warns and logs the unchanged
commit SHA.
PreToolUse checks an active Rig `commit-msg` hook by invoking its dedicated
`--rig-policy-probe` argument from a temporary directory. Customized hook
wrappers must handle that argument without side effects before their normal
message-file handling, and delegate the real prepared-message invocation. The
probe is a compatibility check, not proof that arbitrary custom hook code
enforces approval.
`--skip-git-hooks` leaves native Git hooks uninstalled. An active Rig Husky
`commit-msg` hook provides the commit-time gate instead. Without one, PreToolUse
checks a visible guarded commit's fresh approval, branch, and direct-push type,
then consumes approval before execution; PostToolUse attempts a progress stub
after a successful commit. This fallback cannot inspect generated scripts or
guarantee a stub when the Git output omits the commit hash. A visible command
with a compatible `commit-msg` hook also leaves a PostToolUse fallback marker;
it logs when `post-commit` is missing or custom, and skips a SHA already logged.
Visible commands that explicitly disable hooks are blocked by PreToolUse.
Git hooks can still be disabled outside its visible-command checks with
`--no-verify`, `core.hooksPath`, or `HUSKY=0`; this is a workflow guard, not a
physical restriction.

If a client adds an AI footer after `commit-msg`, `post-commit` reports it without changing
the commit SHA. Set `RIG_POST_COMMIT_AUTO_AMEND=1` to opt into amending unsigned
commits automatically during ordinary commits. Signed commits are never amended by
this hook. Git refuses `git commit --amend` while rebase, cherry-pick, or revert is
replaying commits, so the hook leaves those commits intact and warns that the
footer remains even with auto-amend enabled. Once replay finishes, inspect
`git log` for affected commits. Use `git commit --amend` if the affected commit
is HEAD; for older commits, use `git rebase -i` from a base before the oldest
affected commit and mark each one `reword`. Rewriting published commits changes
their SHAs, so coordinate with anyone using that history before updating a remote.

---

## Keeping tool attribution footers in commits

By default, the `commit-msg` hook removes known auto-injected footers
(`Co-Authored-By: Claude`, `Made-with-Claude`, etc.) before the commit. If a
client adds a footer after that hook, `post-commit` warns and leaves the SHA
unchanged. The opt-in amendment and replay limits are described above.

If you want these footers to remain (e.g. your team has a policy of crediting AI tools
in commit history), comment out or remove the `commit-msg` and `post-commit` hooks
from `.husky/`.

The `pre-commit` (gitleaks) is independent and unaffected.

---

## Replacing gitleaks with another secret scanner

Edit `.husky/pre-commit`. Replace the gitleaks block with your scanner of choice.
The hook structure (check for binary → run scanner → block on non-zero exit) works
for any scanner that exits non-zero on detection.

Common alternatives: `trufflehog`, `git-secrets`, `detect-secrets`.

### How the shipped resolver finds gitleaks

`.husky/pre-commit` contains the single resolver used by the commit hook, the
install preflight, and the installer's final dependency summary: `PATH` first,
then `/usr/local/bin` and `/opt/homebrew/bin`, because Git hooks run with a
stripped `PATH`. Two environment variables adjust it for a nonstandard install
location or a controlled environment:

| Variable | Effect |
|---|---|
| `RIG_GITLEAKS_FALLBACK_DIRS` | Whitespace-separated directories searched after `PATH`, replacing the default list (`/usr/local/bin /opt/homebrew/bin`). |
| `RIG_GITLEAKS_PATH_ONLY=1` | Search `PATH` only; skip every fallback directory. |

The preflight and the installer summary run this resolver in
`RIG_GITLEAKS_RESOLVE_ONLY=1` mode, so neither can report secret scanning as
available or degraded differently from what a commit would use. If you replace
the scanner entirely, these variables stop applying.

---

## The decisions log

`.rig/memory/DECISIONS.md` is included in the default scaffold. The agent logs to it
when a significant architectural, product, or process decision is made — especially
one that closes off alternatives or would surprise a future reader.

Format per entry:

```markdown
## [YYYY-MM-DD] — [Short title]

**Context**: Why this decision needed to be made
**Decision**: What was chosen
**Rejected**: What was considered and not chosen
**Rationale**: Why
**Consequences**: What this decision implies going forward
```

Unlike `CONTEXT_SNAPSHOT.md`, this file is committed — decisions are project history.
The project `CLAUDE.md` context-loading sequence already references it.

---

## Upgrading The Rig

When a new version of The Rig is released, pull the latest from the repo and re-run
the installer against your project:

```bash
# 1. Pull the latest Rig source
git -C ~/tools/the-rig checkout main
git -C ~/tools/the-rig pull --ff-only origin main
cat ~/tools/the-rig/VERSION

# 2. Run the installer from inside your project
cd ~/code/my-project
~/tools/the-rig/install.sh --project-only
```

Choose **Upgrade (option 3)** from the intent menu. This is the recommended
path for all upgrades. `--project-only` keeps this menu choice scoped to the
project. A combined upgrade also refreshes global Claude skills at
`~/.claude/skills/<name>/SKILL.md`; clean legacy flat skill files are migrated,
while customized flat files remain for review. The upgrade:

- **Auto-updates** Rig-owned files (hooks, commands, process workflows, husky hooks)
  that you haven't modified since install — no prompts, no friction
- **Prompts with a diff** for any Rig-owned file you've customized — you see exactly
  what changed before deciding to overwrite or keep your version
- **Skips** user-owned files entirely (`CLAUDE.md`, `.rig/rules/`, `.rig/memory/`,
  `.rig/tasks/`, `.github/`) — your customizations are always preserved
- **Smart-merges** `.claude/settings.json` — new hooks are added without duplicating
  anything already present
- **Carries** a customization across a Rig rename (a command, skill, or other
  artifact that moved to a new path). That includes a rename the built-in table
  does not name when the old file's recorded baseline is byte-identical to
  exactly one installed template. If no successor can be proven, or two could,
  the old file is preserved and the run names it rather than guessing. The
  carry happens once: the successor's recorded baseline stays the template, so
  your merged copy is still reported as customized, a second upgrade is a
  no-op, and deleting the preserved old file after review is safe and
  review-free. Editing the preserved old file again carries the new content
  too.

### Fork retargeting and the upstream placeholder

Shipped templates do not hardcode The Rig's GitHub slug. They carry a
`[UPSTREAM_REPO]` placeholder rendered at install and upgrade time from
`installer/upstream-repo.txt`, and the Codex and OpenCode generators read the same
file. A fork changes that one line, and every generated command, skill, and
repository link follows. Upgrades also converge a customized converted file against
the rendered template instead of reporting a false "user-modified" entry or a
perpetual "Updated" result (#887, #948).

### How it works: the manifest

The installer records the SHA256 hash of each Rig-owned file in
`$RIG_DIR/memory/.rig-manifest` on every install. In `repo` mode, `.rig/` is
eligible for Git tracking; `local` excludes it. In `external` mode, the
manifest's Git visibility depends on the configured path and ignore rules.
Stealth mode defaults to a directory outside the checkout and excludes known
project adapter paths. Keep any custom `--rig-dir` outside the checkout too;
an arbitrary in-project data directory is not excluded automatically.

On upgrade, for each Rig-owned file:

| Condition | What happens |
|---|---|
| Dest hash == new template hash | Up to date — skipped. `.rig/contextual-tips.sh` promotes an unproven or user-owned entry to `owner=rig` and reports it `Updated:`; only an `owner=rig` entry with matching baseline is skipped as `Up to date:` |
| Dest hash == manifest hash | Unmodified since install — overwritten silently (backup kept) |
| Dest hash != manifest hash | You've customized it — diff shown, you choose: overwrite / skip |
| No manifest entry | First upgrade (manifest didn't exist yet) — overwritten silently |

The installer and `rig doctor` project the manifest pair as the union of
classic flat rows in `.rig-manifest` and JSON metadata entries in
`.rig-manifest.json`, ignoring unsafe relpaths. A missing row present in
either half is reported stale, and `--repair-stale` removes genuinely missing
entries from both halves. A legacy flat-only manifest without a JSON sidecar
is still audited and its missing flat row is removed; normal upgrade
bookkeeping (for example writing `.rig/VERSION`) may create or rewrite the
sidecar for other entries before the audit runs. Retired artifacts also drop
leftover rows from both halves when the old path is already missing or
archived. Wrong-type and symlink entries remain manual-review findings.

An installed file whose bytes already equal the incoming template is treated
as up to date instead of customized. For `.rig/contextual-tips.sh`, an exact
match with missing or user-owned provenance promotes the manifest record to
`owner=rig` with current baseline metadata and reports `Updated:`; an already
Rig-owned entry with the same recorded baseline is reported `Up to date:`.
Both paths exit 0 and never write a `.rig-new` sidecar. Content that differs
is still preserved with a `.rig-new` sidecar unless it matches one of the
known shipped legacy catalogs with an identical manifest baseline.

Backups are written to `.rig-backup/<timestamp>/` in the project root before any
overwrite. In stealth or external tracking mode, backups go to
`$EXTERNAL_RIG_DIR/backups/<timestamp>/` instead — so they never surface in the
project's git status. Nothing is ever lost.

After a successful run the installer also writes a per-layer
`.rig-state.json` record. It carries layer-level facts, not per-file hashes;
see [install state and upgrade migrations](install-state-and-migrations.md).

### Manifest metadata and provenance fields

Alongside the plain-text `$RIG_DIR/memory/.rig-manifest` (hash + path, one line per
file), the installer also writes a JSON companion at
`$RIG_DIR/memory/.rig-manifest.json`. If you open it directly, each entry looks
like this:

```json
".claude/hooks/pre-tool.sh": {
  "sha256": "…",
  "owner": "rig",
  "source": "claude-native",
  "type": "file",
  "mode": "755",
  "installer_version": "1.24.0",
  "base_revision": "1.24.0",
  "generator": "install.sh",
  "provider": "claude"
}
```

What each field means:

- **`owner`** — `"rig"` (a Rig-owned infrastructure file — see `is_rig_owned()`
  in `install.sh`) or `"user"` (a file you're expected to edit).
- **`source`** — where the artifact family comes from:
  `generated-codex` (mirrored into `.agents/skills/`), `codex-native`
  (`.codex/*`), `claude-native` (`.claude/*`), `shared-rig` (`.rig/*`),
  `project-tooling` (`.husky/*`, `.gitleaks.toml`, stealth `.git/hooks/*`), or
  `project-user` (everything else).
- **`generator`** — the tool that actually produced the artifact's content:
  `install.sh` for a hand-authored template copied verbatim, or
  `codex-mirror` for a file `installer/generate-codex-skills.py` derived from
  a canonical Claude command.
- **`provider`** — which agent context the artifact belongs to: `claude`,
  `codex`, `both`, or `none`, using the install-target vocabulary described
  above.
- **`base_revision`** — a hint used only to order the historical template scan.
  It is never trusted as the lookup key for a three-way merge. The resolver
  proves the base by comparing the manifest's recorded SHA256 hash against
  rendered template content from reachable release tags and, first, the current
  worktree candidate. A path whose layer ran a versioned migration checks the
  sidecar's top-level `migration_baselines` record first; its content-addressed
  baseline blob (`migration-baselines/<sha256>`) is used only when the record's
  SHA256 matches the manifest baseline and the blob still hashes to it, and the
  report's `base_source` is `migrated-baseline`. Otherwise the resolver runs
  unchanged. There is no separate per-file template version yet, so
  `base_revision` is set to the installer's own `VERSION` at write time (the
  same value as `installer_version`) even though the fields answer different
  questions.

An entry written before this metadata existed (pre-issue-#444) simply omits
these fields, or carries explicit `null` — that is normal "legacy/unknown
provenance," not an error. A value present but outside its known vocabulary
(for example an unrecognized `owner`) is what the `manifest_provenance` doctor
gate below actually flags.

The sidecar also carries a top-level `last_run_version`: the installer version
that last completed a run over that layer (issue #871). It is deliberately not
a per-artifact field, because `base_revision` is the template baseline a future
three-way merge and rollback rely on — an upgrade that changed nothing must not
claim its artifacts now derive from the new revision. `/rig-self-upgrade --version`
prefers `last_run_version` for the installed layer's reported version, falling
back to the numerically newest per-entry version (so `1.10.0` outranks `1.9.0`)
when the sidecar predates the field. That is what lets a no-op upgrade clear the
project/global version-sync warning. A run that refuses (agent mode exits `3`) or
whose backup failed does not advance the stamp, and an unknown or empty
installer `VERSION` is never recorded or preferred.

A `base_revision` that is a parseable version strictly newer than the
installer version currently running (issue #463) is a separate case: it is
reported as its own `future_revision` finding, distinct from `malformed`.
`agent-plan`/`agent-upgrade` refuse (exit `3`, `status: "refused"`) with
repair guidance; plain `--strategy upgrade` still completes (exit `0`) but
prints the finding and sets `RIG_UPGRADE_REVIEW_REQUIRED=1` for manual
review, exactly as it already does for a customized or
conflicting file.

### Choosing the nearest historical base (#942)

A preserved customization can descend from either of two bases: the template at
the version the install was on (the shape a prior convergence rebaselined), or the
older manifest baseline recorded when the file was last written. Rather than
guessing which lifecycle produced the file, the resolver compares both candidates
against the file on disk and uses the nearer one, and records the choice as
`base_source` (`installed-version`, `recorded-baseline`, `worktree`, or
`nearest`; `migrated-baseline` when the base came from a recorded migration
baseline before the resolver ran).
This keeps upstream text added between the recorded baseline and the installed
version from being dropped during a later merge. If the current file is unreadable,
or the two bases are equally distant, the installed-version base wins as the safer
default. The behaviour is provider-neutral: all three providers share the same
installer.

### Manifest-aware customization

Files in the **Rig-owned** category that you commonly want to customize:

| File | Customizable section |
|---|---|
| `.claude/hooks/pre-tool.sh` | `BLOCKED_PATHS` array (project-specific protected paths) |
| `.claude/commands/rig-ship.md` | Steps can be extended with project-specific checks |
| `.rig/processes/*.md` | Steps can be extended; core gate logic should be preserved |
| `.husky/filter-commit-message-inplace.sh` | Add patterns for other AI tools |

The Upgrade strategy will detect changes to these files and prompt before overwriting.

Upgrade writes are journaled under `.rig-backup/.in-progress/` while they run.
If the process is interrupted, the next upgrade restores the recorded backups
before continuing. To perform recovery without applying a new version, run:

```bash
./install.sh --project-only --target /path/to/project --tracking repo --recover
```

Recovery records contain operation types and relative paths only; they do not
contain file contents or command output. A successful upgrade moves the journal
into its timestamped backup directory for local recovery evidence.

Completed upgrades have a separate undo path: upgrade and agent-upgrade runs
write a durable report under `upgrade-reports/`, and `bin/rig upgrade rollback`
uses that report to undo one completed upgrade after a dry-run review. It is
not a replacement for `install.sh --recover`, which only handles interrupted
transactions. Your customizations are safe.

### Upgrade migrations

Upgrades are moving from proving a historical base by rendering old release
tags to ordered, idempotent migrations. The chain ships in the installer under
`installer/migrations/`, and each applied id is recorded in the layer's
`.rig-state.json`. Inspect it read-only:

```bash
bin/rig upgrade migrations                    # this project's layer
bin/rig upgrade migrations --layer all        # add the global Claude and Codex layers
bin/rig upgrade migrations --json
```

The report prints the applied ids, the steps still pending, and any step the
chain refuses for this layer. The range starts at `.rig/VERSION` (the version
installed here); `--from` overrides it for a floor check. Set
`RIG_INSTALLER_SRC` when the project is not the installer source.

The command never writes. Applying the chain belongs to `install.sh`'s upgrade
transaction, which owns the backup and manifest write a rewritten file needs.
For each migrated path the transaction also stores the migrated baseline bytes
as a content-addressed blob under `migration-baselines/<sha256>` beside the
manifest and records its `sha256`, `migration`, `version`, and `blob` path in
`.rig-global-manifest.json` / `.rig-manifest.json` under `migration_baselines`.
The merge engine consumes that record before trying the tag-based resolver;
paths with no recorded migration baseline keep the resolver fallback, and
superseded blobs are harmless orphans that future pruning must not delete while
a manifest entry or retained upgrade report still references them. With
`--json`, exit 3 means a layer needs review, 69 means no installer source or no
layer state.

### Upgrade state retention

Reports under `upgrade-reports/` and finalized transaction directories under
`.rig-backup/` accumulate on every upgrade. Neither is aged out automatically;
retention is a manual command, and its default is a dry run:

```bash
bin/rig upgrade reports list                      # read-only project report index
bin/rig upgrade reports list --global             # read-only global report index
bin/rig upgrade reports prune                     # plan: keep 10, older than 14d
bin/rig upgrade reports prune --keep 20 --older-than 30d
bin/rig upgrade reports prune --confirm           # move the planned entries
bin/rig upgrade reports prune --global            # plan for $HOME/.rig/upgrade-reports
bin/rig upgrade reports prune --global --confirm  # quarantine global entries
bin/rig upgrade conflicts prune                   # plan: keep 10, older than 14d
bin/rig upgrade conflicts prune --confirm         # quarantine old conflict-run dirs
bin/rig upgrade backups prune                     # plan: keep 5, older than 14d
bin/rig upgrade backups prune --include-global --confirm
bin/rig upgrade quarantine list                   # this project's stashes
bin/rig upgrade quarantine list --all-bases       # every base this project used
bin/rig upgrade quarantine restore 20261210_120000
bin/rig upgrade quarantine purge 20261210_120000 --confirm 20261210_120000
```

Global-layer reports written by global-only or combined upgrades live under
`$HOME/.rig/upgrade-reports/` (outside every project base). `reports list
--global` exposes their index — id, rollback_id, path, metadata directory,
layer, status, change count, and backup paths — as the read path
`rig upgrade rollback --global` uses before prune moves a report. Only the
latest global report is eligible, and it restores the global artifacts and
manifest pair only while every recorded root and poststate still matches.
`reports prune --global`
applies the same keep-and-age policy as project reports and quarantines into
`$HOME/.rig-backup/.quarantine/<stamp>/`; the newest global report and any
report named by a layer transaction record are exempt, and a quarantined
report is restored with `quarantine restore STAMP --base "$HOME"` (or
`--include-global` when `$HOME` is a default global base).

Conflict reports live one directory per run under
`$RIG_DIR/upgrade-conflicts/<YYYYmmdd_HHMMSS>_<pid>/`. `conflicts prune`
applies the same keep-10 / older-than-14d dry-run policy to those run
directories, keeps the newest run and any run named by a layer transaction
record, leaves symlinks and unknown names alone, and moves confirmed entries
into `<base>/.rig-backup/.quarantine/<stamp>/conflicts/`.

A confirmed prune never deletes. It moves each entry into
`<base>/.rig-backup/.quarantine/<stamp>/`, records where it came from and each
moved entry's content hash in that stamp's `manifest.json`, and leaves
`quarantine restore` able to verify and put it back byte for byte. The move is
journalled first: an interrupted prune leaves a `pending` entry that the next
`restore` reconciles from the filesystem, so a copy that was moved before the
record was written is still returned. `purge` is the only destructive step: it
applies only to a quarantine stash, and it requires the stamp as its
confirmation token.

A stash belongs to one base, and the prune prints the exact `restore` and
`purge` command for each one. `quarantine restore` and `quarantine purge`
select a base with `--base PATH` (they do not search the project base at the
same time, so two bases that produced the same stamp remain distinguishable);
`list --all-bases` follows the bases earlier prunes recorded. If a stamp
matches more than one selected base, the command refuses and names both.

The defaults, all changeable on the command line, are `--keep 10` reports,
`--keep 10` conflict runs, `--keep 5` backup transactions, and `--older-than
14d` (also accepts `s`, `m` and `h`). `bin/rig doctor` reports the
`upgrade_state_size` advisory when `upgrade-reports/`, `upgrade-conflicts/`,
or `.rig-backup/` exceeds 10 MiB (10,485,760 bytes) each; its fix hint names
the matching prune command. An entry is pruned only when the number of eligible entries is above
`--keep` *and* that entry's age — measured from its modification time — is
above the floor. `--json` turns either plan into `{path, category, age,
decision, reason}` records.

These entries are never pruned:

- `.rig-backup/.in-progress` and its `.journal`, the crash journal recovery
  reads;
- any `.rig-backup/.layer-in-progress` record, in the directory shape holding
  `decision.json` that `installer/upgrade-journal.py` writes, and every
  finalized directory it names. The record is read from the project root as
  well as the rig dir, because a stealth project's record lives beside the
  project while its backups live beside the external rig dir. While a record
  owns a base, that whole base is left alone until `install.sh --recover`
  finalizes or rolls the layer back;
- any finalized directory an existing report's `rollback_id` still refers to,
  including its `_n` siblings, because that report's rollback needs it;
- the newest report, which is the one `rig upgrade rollback --last` selects
  (and `rollback --global --last` selects for the global report list), and any
  report whose id a readable layer transaction record still names, because
  recovery or rollback still needs it;
- `preflight-snapshots/`, which has its own cap in `install.sh`;
- anything whose name is not a Rig-generated `<timestamp>_<pid>` id. An
  unexpected name is treated as unknown and left alone.

`backups prune --base PATH` adds another base directory whose `.rig-backup/`
should be considered; the project base is always included. `--include-global`
adds both provider global layer bases — `$HOME` for the default `~/.claude`
and `~/.agents` locations, or the parent of a relocated `CLAUDE_CONFIG_DIR` or
`CODEX_HOME`. Retention reads the same report and backup locations regardless
of which provider is installed.

### Choosing the right intent

The installer asks "What are you doing?" and derives the right strategy from your
answer. You don't need to think about strategy names:

| Intent | Use when | Underlying strategy |
|---|---|---|
| **1) First install** | Setting up The Rig on a new machine | merge (global + project) |
| **2) New project** | Scaffolding into a new or existing project | merge (project only) |
| **3) Upgrade** | Updating an existing Rig install — recommended | upgrade (project only) |
| **4) Repair** | Resetting Rig-owned files to a clean state | overwrite (project only) |
| **5) Custom** | Full control over strategy and components | you choose |

For scripting and CI, the `--strategy` flag accepts the internal strategy name
directly (merge / skip / overwrite / upgrade / interactive), bypassing the intent
menu entirely.

After upgrading, review the CHANGELOG for any manual steps — some releases may add
new fields to `.rig/rules/` files or project `CLAUDE.md` that the Upgrade intent
skips (since those are user-owned).

### Agent-driven upgrade mode (`agent-plan` / `agent-upgrade`)

Everything above describes the **ordinary** Upgrade intent — interactive by
default, and choice-driven in non-interactive/CI use. Since issue #920 the
ordinary upgrade also converges: a customized Rig-owned file gains every
non-conflicting upstream change, and a genuinely overlapping hunk is resolved
by the conflict mode rather than causing the whole file to be skipped.

The conflict modes are supplied with `--conflicts` (accepted by
`--strategy upgrade`, `agent-plan`, and `agent-upgrade`):

| Mode | Default? | On a hunk both sides changed |
|---|---|---|
| `ours` | yes | keep your side of that block; upstream applies everywhere else |
| `markers` | no | write diff3 markers in place so you can resolve them |
| `ask` | no | prompt once per block (terminal only) with base/yours/incoming: keep mine, take upstream, or markers |

`ask` never prompts without a terminal; it falls back to `ours` and says so.
Convergence is partial in every mode — no file is skipped whole just because
one hunk collided. Since issue #927, JSON, TOML, and frontmatter documents
merge the same way: every non-conflicting key is applied, and a conflicting
key keeps your value under `ours` (or is prompted per key with `ask`) while
being reported by name and written to a conflict report. `markers` has no
established meaning for a key/value document, so it is treated as `ours` with
a note in the report. A structured file is refused whole only when it cannot
be parsed, or when no trusted base exists — never merely because one key
conflicts.

If you want semantic or intelligent convergence driven by a calling agent — a
single machine-readable result you can act on — use the agent path
(`/rig-self-upgrade --mode=agent`, `$rig-self-upgrade --mode=agent`, or
`install.sh --strategy agent-upgrade`). Agent mode is an *output contract*, not
a different merge strategy: it runs the same partial convergence, reports
`converged-partial` artifacts, and exits `3` when anything still needs review.
Do not use raw `install.sh --strategy upgrade` when you need that
machine-readable contract: it converges the same files, but prints
human-oriented output and reports review through `RIG_UPGRADE_REVIEW_REQUIRED`.

Separately, `install.sh` also accepts two more `--strategy` values that exist
specifically for a calling agent or script: `agent-plan` is read-only and emits
a JSON plan of what an upgrade would do with zero writes; `agent-upgrade`
applies the same convergeable actions non-interactive `upgrade` applies, plus
the same structure-aware/three-way merge step for customized files.
`settings.json` has a dedicated JSON merge path; JSON, TOML, frontmatter
Markdown, and other text artifacts use the convergence helper appropriate to
their file type. Both print one machine-readable JSON document
and exit `3` (`status: "refused"`) rather than `0` if anything still needs a
human — see `.rig/processes/UPGRADE_WORKFLOW.md` → "Agent-driven upgrade
contract" for the full schema, exit codes, and worked examples.

Each run that has conflicts writes bounded per-artifact reports under
`$RIG_DIR/upgrade-conflicts/<run>/`; the upgrade summary names the files and
the report directory, and a rerun never overwrites an earlier run's reports.

**`/rig-self-upgrade` now wires both modes explicitly.** Its survey phase (1c-bis)
always uses `agent-plan` as a read-only preview. Phase 2 (2-mode) then chooses
between them: `--mode=agent` (also the non-interactive default, since guarded
convergence never silently overwrites a customization) runs `install.sh
--strategy agent-upgrade`, presents each `conflicts[]` entry with its repair
guidance verbatim, and — once the upgrade succeeds — Phase 3d runs `bin/rig
doctor --json` and surfaces any failing gate before the command finishes.
`--mode=classic` runs plain `install.sh --strategy upgrade`, the original
per-file interactive review flow, unchanged from before agent-driven
convergence existed. See `templates/project/.claude/commands/rig-self-upgrade.md`
for the full Phase 2/2a-agent/2b-agent/3d flow.

Tradeoff summary:

- `--strategy upgrade`: easiest to operate; converges customized files
  partially (upstream hunks applied, colliding hunks resolved by
  `--conflicts`, default `ours`) and leaves a manual review list plus conflict
  reports for anything that genuinely needs you.
- `--strategy agent-upgrade`: the same partial convergence, with a
  machine-readable JSON result and a distinct exit `3` when review is
  required; requires the caller to inspect JSON conflicts and validate the
  result.
- `/rig-self-upgrade` / `$rig-self-upgrade`: preferred user-facing flow because it runs
  the preview, applies the selected mode, and follows with doctor checks.

### Project discovery roots

`rig session index` and `/rig-self-feedback --collect` read user-level
`~/.rig/config.json`:

```json
{"schema_version": 1, "projects_roots": ["/absolute/path/to/projects"]}
```

Each root contains immediate project directories. The optional installer
`--projects-root /absolute/path` adds one existing root to this file only when
the project layer runs; `--target` alone never changes user-level discovery.
The interactive project installer also offers an optional root prompt. An
existing config, even with an empty list, replaces the legacy `~/code` default.
With no config, an existing `~/code` directory remains the default. The
`RIG_PROJECTS_ROOTS` environment variable overrides config with paths separated
by the platform path separator (colon on Unix); `--root` on `rig session index`
adds individual projects for that invocation. External `~/.rig/projects`
discovery remains independent of these roots.

### Verifying an upgrade: `bin/rig doctor` gates

After any upgrade, `bin/rig doctor` (or `bin/rig doctor --json` for scripting)
runs these current postflight checks:

| Gate | What it verifies | Degrades to "skipped" (not "failed") when |
|---|---|---|
| `projects_roots` | User-level `~/.rig/config.json` and `RIG_PROJECTS_ROOTS` parse correctly; missing configured directories are advisory; a missing manifest-owned helper fails | The roots helper was never installed |
| `worktree_bootstrap` | A linked worktree has every copyable stealth artifact present in the primary checkout, including `.gitleaks.toml` when present | Not a linked worktree with a primary `.rigpath` |
| `rig_directory` | The resolved Rig directory exists and has a readable `memory/` directory | Never; missing Rig state is a failure |
| `rigpath` | `.rigpath` is a single non-empty line resolving to a usable Rig directory, or local `.rig/` is selected | Never; malformed path state is a failure |
| `rig_watch_registry` | `/rig-watch-ci`'s persistent watcher registers `$RIG_DIR/memory/.rig-watch/<pid>.json`; doctor removes entries whose pid is gone and reports "removed N orphaned watcher entries (dead pid)", leaves unreadable entries in place and names them, and counts live watchers. Advisory only — a dead entry is leftover runtime state, never an install failure | No watcher registry directory exists |
| `task_intake_policy` | Reads `task-intake:` through `bin/rig-config`; `required`, `suggest`, and `off` pass, an absent key behaves as `required`, and an unrecognized or duplicate value is a failure | No project `CLAUDE.md` or no `bin/rig-config` |
| `auto_approve_md` | Reports the effective Markdown note permission: `off` by default, `on` only for a valid opt-in, and `off (strict sentinel)` when the legacy sentinel overrides it; invalid or duplicate values fail | No project `CLAUDE.md` or no `bin/rig-config` |
| `stealth_exclusions` | A stealth install excludes `CLAUDE.md`, `PROJECT_BRIEF.md`, `.claude/`, `.rigpath` and any detected Codex or MCP paths from git; an external install (which tracks `CLAUDE.md` and `.claude/`) excludes `.rigpath` | Project has no `.rigpath` |
| `install_targets` | Present project target metadata is valid and names only supported agents | Metadata is absent in a legacy install; provider checks infer from files and the manifest |
| `opencode_capabilities` | When OpenCode is selected, reports the project target and that global delivery and subagent control are unavailable; session binding and exact resolution appear in `opencode_session_binding`, prompt/context and compaction observation in `opencode_lifecycle_consumer`, and durable-end observation, wrap-obligation status, and subagent lineage in `opencode_event_observer`. No doctor check reports commit policy | OpenCode is not selected |
| `opencode_project_instructions` | Reports whether an existing project `AGENTS.md` may hide Rig's `CLAUDE.md` brain in the verified OpenCode v2.4.2/v2.4.5 standalone CLI mode; never edits the user's instruction file | OpenCode is not selected or target metadata is invalid |
| `opencode_runtime_version` | Reads the installed guard core's `TESTED_VERSIONS` and the runtime's `opencode --version`: a tested release passes, an untested release inside the tested `2.4.x` line is advisory and states that the adapters record nothing, an unsupported release fails, and an absent binary is advisory. An unreadable or older adapter contract is advisory ("could not read the installed adapter contract"), never a pass | OpenCode is not selected or target metadata is invalid |
| `opencode_skills` | Exact Rig-owned OpenCode project skills recorded in both install manifests are present as regular files; missing or unsafe files fail with a manual upgrade preview | OpenCode is unselected with no owned skill baseline; a selected target with no delivered skill baseline is advisory |
| `opencode_commands` | Exact Rig-owned OpenCode project commands recorded in both install manifests are present as regular files; missing or unsafe files fail with a manual upgrade preview | OpenCode is unselected with no owned command baseline; a selected target with no delivered command baseline is advisory |
| `opencode_guard_adapter` | The shipped pre-write enforcement files (`.opencode/plugins/rig-guard.ts`, `.opencode/rig-guard/core.mjs`) recorded as Rig-owned manifest provenance are present as regular files; a recorded path that is missing fails with an upgrade preview | OpenCode is unselected, target metadata is invalid, or the install predates the adapter (no recorded baseline is advisory) |
| `opencode_session_binding` | The shipped session adapter files (`.opencode/plugins/rig-session.ts`, `.opencode/rig-session/core.mjs`) recorded as Rig-owned manifest provenance are present as regular files; a recorded path that is missing fails with an upgrade preview. Root sessions and native fork/child parentage when the runtime reports it; a plain resume binds as a root | OpenCode is unselected, target metadata is invalid, or the install predates the adapter (no recorded baseline is advisory) |
| `opencode_plugin_import_parity` | Every installed OpenCode `plugins/rig-*.ts` named import resolves to an export in the sibling module it imports (for example `../rig-lifecycle/core.mjs`); a missing export names the plugin, the export, and the module. Static only: it catches a mismatched pair without loading the runtime | OpenCode is unselected, target metadata is invalid, or no shipped plugin files are present (the adapter checks report that) |
| `opencode_lifecycle_consumer` | The shipped prompt/context and compaction observer files (`.opencode/plugins/rig-lifecycle.ts`, `.opencode/rig-lifecycle/core.mjs`) recorded as Rig-owned manifest provenance are present as regular files; a recorded path that is missing fails with an upgrade preview. Observation only — no session record, wrap, end, or subagent claim | OpenCode is unselected, target metadata is invalid, or the install predates the adapter (no recorded baseline is advisory) |
| `opencode_event_observer` | The shipped event observer files (`.opencode/plugins/rig-observer.ts`, `.opencode/rig-observer/core.mjs`) recorded as Rig-owned manifest provenance are present as regular files; a recorded path that is missing fails with an upgrade preview. Observation only — records durable end and subagent lineage, runs no wrap obligation and controls no subagent | OpenCode is unselected, target metadata is invalid, or the install predates the adapter (no recorded baseline is advisory) |
| `settings_json` | Selected, present, or manifest-recorded Claude settings and present Codex hooks JSON files parse correctly | Neither provider's settings file is selected, present, or recorded |
| `transcript_retention` | Read-only advisory of Claude Code's observed `cleanupPeriodDays`: project local, project shared, then user settings, or the documented 30-day default when unset. JSON includes `retention_days` and `source` when known. Malformed settings are unknown; managed policy and `--settings` can override the observation. Codex and OpenCode remain provider-specific unknown with probed settings paths. If a Rig Claude session's `last_activity_at` is beyond the observed window, names its oldest date and project and says the provider transcript may be unavailable. Reads no transcript content and changes no settings | No provider is selected or detected; invalid target metadata yields an unknown advisory instead |
| `vibe` | Read-only voice check: the machine-wide state file (or the shipped Avery/`normal` default), a corrupt/oversized/wrong-schema/symlinked fallback as advisory, and the `bin/rig-vibe` CLI in the project root plus each selected Claude/Codex global root. A missing CLI fails only when the manifest records it as Rig-owned; otherwise it is advisory with an upgrade hint. Never writes state | Target metadata is invalid |
| `content_file_types` | Files read for doctor checks are regular files; named pipes, symlinks, devices, and directories are refused before opening | Never; a non-regular content input fails |
| `claude_commands` | Installed Claude command files match the manifest-pair projection (union of flat rows and JSON metadata entries, unsafe paths ignored) or at least exist when no manifest baseline is present | Claude is not selected or present and no manifest command baseline exists. Reports `advisory` (with "expected in the source repository") only in the detected source repository, where the git-excluded command mirror is maintained by hand and is present |
| `codex_skill_parity` | Codex skill inventory recorded in the manifest-pair projection is present; wrappers and references for available Claude commands match after the generator's substitutions; copied Claude skill trees match by content | Codex mirroring is not enabled, or Claude command source is absent. Reports `advisory` only in the detected source repository, when the finding comes from its hand-maintained mirror rather than an empty or copied-only one |
| `codex_project_instructions` | Codex has an effective project brain when Codex is an installed target: an `AGENTS.override.md`/`AGENTS.md` that is not blocked by explicit project distrust, or a `CLAUDE.md` named by an effective `project_doc_fallback_filenames` entry from user config or a trusted project layer. A fallback or `AGENTS.md` gated by explicit `untrusted` is advisory and names the config entry; absent trust that gates a configured fallback fails and names the entry to add | Codex is not an installed project target, or present target metadata is invalid |
| `codex_hook_trust` | Reads the project `.codex/hooks.json` event names and the user `$CODEX_HOME/config.toml` (else `~/.codex/config.toml`) `[hooks.state."..."]` records. Only events present in `hooks.json` are required, mapped to snake_case (`session_start`, `user_prompt_submit`). No record fails and names `/hooks`; records for every event are advisory because doctor never recomputes Codex's hash and any `hooks.json` change re-arms the review. An unreadable config is advisory | Codex is not an installed project target, target metadata is invalid, or the project has no `.codex/hooks.json` |
| `codex_instruction_chain` | Measures the project instruction chain Codex concatenates from the project root to the working directory (`AGENTS.override.md`, then `AGENTS.md`, then `project_doc_fallback_filenames`, at most one file per directory) against `project_doc_max_bytes` after layering every `.codex/config.toml` Codex applies from the project root down to the working directory (default 32 KiB), and names the file Codex would truncate first. The global `$CODEX_HOME/AGENTS.md` is reported separately; Codex's documentation does not state whether it counts toward `project_doc_max_bytes`, and a live probe on codex-cli 0.172.0 saw it injected in full. That observation is pinned by the "global Codex AGENTS.md is reported separately from the project chain" test in `tests/test_rig_doctor.bats`, which skips when that runtime is absent. Each layer is enabled through Codex's trust lookup: the layer directory's own `[projects.*]` keys first, then the project root's, then the git checkout root's (the main checkout for a linked worktree), with the deeper layer's setting winning. A trusted project root therefore enables a nested layer with no trust entry of its own, an explicit `untrusted` nested entry disables only that layer, and an explicit `untrusted` working directory or checkout root makes Codex skip project instructions entirely. The detail states which layers loaded or were ignored. An explicit `project_root_markers = []` means the working directory is the root. Advisory at 80% or more, failure above the limit | Codex is not configured, no instruction file exists, or the Codex config is unreadable |
| `codex_global_brain` | When Codex is selected, the Rig-owned global brain exists, the managed pointer block is exactly one balanced pair, the pointer path resolves, and the brain and mirrored rules match their manifest baselines | Codex is not selected. A customized brain or rule file is advisory; a missing, duplicated, unbalanced, or unresolvable block fails |
| `codex_global_brain_shadowed` | `$CODEX_HOME/AGENTS.override.md` exists and takes precedence, so the Rig-managed block in `AGENTS.md` is not seen | Never; advisory. Reported only so the operator knows why the pointer block is inert |
| `codex_project_target_runtime` | A live Codex runtime has the project target infrastructure it needs | Codex runtime is not detected, or present target metadata is invalid |
| `codex_session_runtime` | A live Codex thread is bound to an active Rig session record | Codex runtime is not detected, or present target metadata is invalid |
| `issue_tracking` | `CLAUDE.md` has at most one valid `issue-tracking:` value and a valid optional reference pattern | Never; invalid or duplicate tracker configuration is a failure |
| `github_auth` | GitHub authentication is available when `issue-tracking: github` | A non-GitHub or invalid tracker is configured |
| `tracker_command_guidance` | `/rig-task` and `/rig-ship` guidance covers the configured tracker (falls back to a preserved customized `ship.md` when it is the only ship guidance) | Tracker configuration is invalid, or either command source is absent |
| `retired_command_names` | No Rig-installed Claude command or skill still uses a name renamed in #714 (`status`, `code-review`, `debug`, `run`, `ship`), which would replace or be refused by a Claude Code built-in | Never skipped. User-owned Claude files and stale Codex skills with those names are reported as advisory, not failures |
| `recent_commit_references` | Recent authored commits follow the configured tracker reference convention; multi-parent merge commits are excluded, and a standalone `# no-issue` line in the commit body bypasses the reference check | Tracker configuration is invalid or `none`, or there are no authored commits to inspect |
| `recent_pr_references` | Recent GitHub PRs contain issue references or close keywords, or a standalone `# no-issue` line in the PR body | Invalid or non-GitHub tracker, non-GitHub remote, or unavailable GitHub auth |
| `connector_declarations` | Optional connector dependency declarations have the expected public envelope | No connector declaration file exists |
| `template_placeholder_content` | Core project docs are not still showing raw scaffold placeholder content | Never; unfilled content is a failure, but its cause is not assumed |
| `manifest_provenance` | Every `.rig-manifest.json` entry's `owner`/`source`/`generator`/`provider`/`type` value is within its known vocabulary. Reported only where `installer/validate-manifest-provenance.py` is present (The Rig's own source checkout) | No manifest metadata file exists |
| `stealth_status` | No Rig-generated artifact is tracked by git or visible-and-unignored in a stealth/external install. Reported only where `installer/audit-stealth.py` is present (The Rig's own source checkout) | The project isn't a stealth/external install. Reports `advisory` only in the detected source repository, and only for the public source artifacts that repository tracks on purpose |
| `manifest_mode_hash` | Every Rig-owned artifact's file mode and content hash still match what the manifest recorded (catches hand-edits outside the installer) | No manifest metadata file exists. Reports `advisory` only in the detected source repository, where Rig files are a local git-excluded dogfood install and no git-tracked artifact has drifted |
| `stale_manifest_entries` | No manifest-pair entry points at a path that no longer exists on disk. Audits the union of flat rows and JSON metadata entries with unsafe paths ignored; a legacy flat-only manifest is audited, and a missing old path recorded in metadata `carried_renames` is ignored | Both manifest files are absent, or the JSON metadata sidecar is malformed |
| `context_snapshot_size` | `CONTEXT_SNAPSHOT.md` is under the warn threshold for the project's selected provider. Doctor warns at 8,000 characters for Claude Code and at 4,000 (80% of the configured number) for the shipped Codex adapter, and fails above the provider's configured cap: Claude Code's 10,000-character `additionalContext` cap, or the Codex adapter's `additionalContextLimit` (5,000 shipped), an approximate token threshold compared in characters. The doctor-side Codex threshold is not a hook warning: the session-start hook warns at 8,000 characters and truncates at 10,000 regardless of provider. The detail carries the exact size, the provider, and the number and unit it was measured against, plus a fix hint. An unreadable snapshot, or one that is not a regular file, fails rather than reporting zero or skipping | No snapshot exists, or the checkout is not a project install |
| `upgrade_state_size` | Measures `$RIG_DIR/upgrade-reports/`, `$RIG_DIR/upgrade-conflicts/`, and the project base's `.rig-backup/` without following symlinks. Advisory when any directory exceeds 10 MiB (10,485,760 bytes); the detail names each measured directory and the fix hint names the matching dry-run prune command (`reports prune`, `conflicts prune`, or `backups prune`). Never fails an installation for state size | Not a project install |
| `instruction_volume` | Reports one provider-labelled row per present instruction file: the global Claude brain (`$CLAUDE_CONFIG_DIR/CLAUDE.md`), the global Codex brain (`$CODEX_HOME/rig/global.md`, default `~/.agents/rig/global.md`), the project `CLAUDE.md` (Claude Code, Codex through the fallback, and OpenCode by default), and the project `AGENTS.override.md` when present, else `AGENTS.md` (Codex). Each row carries raw lines, live lines, and live bytes (HTML comments stripped) plus the distance to the relevant line target. The global Claude brain is advisory above 200 raw lines (Anthropic's `CLAUDE.md` memory guidance; the #798 split landed at 182, a reference point rather than a rule). The project files' distance to the repository's 255-live-line drift target, and the global Codex brain's distance to the same 200-raw reference, are reported without an advisory. Never fails an install or upgrade for size; an unreadable file, or one that is not a regular file, fails. This measures instruction volume only — it does not check what Claude Code, Codex, or OpenCode actually loaded | No global Claude or Codex brain exists and no project `CLAUDE.md`, `AGENTS.md`, or `AGENTS.override.md` exists |
| `untrusted_content_hygiene` | Read-only advisory heuristic over manifest-recorded Rig-owned project files (never user-owned files, third-party config, or global layers): flags invisible zero-width/bidi/tag Unicode and a small allowlist of high-confidence executable patterns (network/encoded pipe to shell, `/dev/tcp`, netcat exec, shell `eval` of an untrusted variable; the first-party guard hook is allowlisted). Scans only regular UTF-8 files up to 2 MiB each, bounds to 1,000 files, tolerates a leading UTF-8 BOM, and skips symlinks, binaries (NUL bytes), oversized files, and non-UTF-8 content without failing. Reports only path, line, and codepoint/pattern labels — never file contents or secrets. Findings are advisory and never rewritten; review intentional content or adjust the explicit allowlist. This is a warning heuristic, not prompt-injection enforcement or an install-time block; semantic prompt injection in plain ASCII is not detected | No `.rig-manifest.json` provenance metadata identifies Rig-owned files, no Rig-owned files are recorded, or no scannable regular UTF-8 file is within the limits |
| `context_footprint` | Approximate installed context footprint from `lstat` sizes/counts only (no file contents read, no secrets, no MCP launch or network) across canonical project plus global Claude commands (nested command directories included), project processes, project and global Claude rules, and project and global Claude skills. Reports each category's count, bytes, and top contributor plus total, labelled approximate; generated Codex and OpenCode mirrors are excluded so files are not double-counted. Sizes are not token or billing counts; MCP servers and tool/model schemas are unmeasured. Bound to 2,000 files, 10,000 directory entries, and depth 6; symlinks and out-of-root paths are skipped. Informational only (never fails); trim custom additions first and never remove security rules to save tokens | No canonical commands, processes, rules, or skills files exist |
| `global_brain_rules` | Every `rig-rules/*.md` referenced by the global `CLAUDE.md` (under `CLAUDE_CONFIG_DIR`, default `~/.claude`) is present. A missing file fails; a customized or untracked file is advisory because this table tells you to edit these files. An installed brain that references no rule files while `rig-rules/` exists is reported as a stale, pre-split core | No global Claude brain is installed, or no rule files are installed and the brain references none |
| `global_brain_rules_path` | The rules directory named by the global brain's live text resolves to the same place `CLAUDE_CONFIG_DIR` resolves to (default `~/.claude/rig-rules`), and that directory exists. A brain still pointing at the legacy `~/.claude/rig-rules` on a relocated install fails, because the provider never reads it | No global Claude brain is installed, or the brain names no absolute rules directory (a pre-split core) |
| `provider_config_roots` | The global manifest lives in the same root `CLAUDE_CONFIG_DIR`/`CODEX_HOME` resolves to, so doctor and upgrade measure the tree the provider reads | No override is set (historical paths apply) and no global install is present |
| `global_layer_selection` | A provider that is no longer in the recorded global selection still has a global manifest on disk (a preserved switch), so its layer is stale and stops receiving upgrades. Reported as advisory with the provider and root | No readable global target metadata exists, or every installed global layer is still selected |
| `idempotence` | Not verified live by `doctor` itself (a read-only command has no safe way to mutate and roll back a real project tree). Reported only in The Rig's own source checkout, as a pointer to `bats tests/test_install_idempotence.bats` | Always, where reported; it is a pointer to the real check, not a live result |
| `upgrade_pattern_blanked_file` | `CLAUDE.md`/`PROJECT_BRIEF.md` didn't revert to raw, unsubstituted template content (i.e. reintroduce the `[Project Name]` placeholder) since the last pre-flight snapshot — the signature of lessons-learned #14 | No pre-flight snapshot exists yet (issue #472 hasn't taken one — e.g. no upgrade-family run has happened on this project since the check shipped) |
| `upgrade_pattern_symlink_replaced` | No path that was a symlink in the last pre-flight snapshot now exists as a regular file — the signature of a symlink-refusal guard being bypassed (lessons-learned #15) | No pre-flight snapshot exists yet |

Each check reports `state: pass`, `fail`, `skipped`, or `advisory` in JSON.
Only failures make `doctor` exit nonzero. Failure entries include a `fix`
preview that names a command or file to inspect; ordinary `doctor` never
executes it. `untrusted_content_hygiene` is a read-only warning heuristic, not
a prompt-injection boundary or an install-time blocking scan: use provider trust
settings, permissions, hooks, and OS-level sandboxing for enforcement. Both
`untrusted_content_hygiene` and `context_footprint` never rewrite files;
`context_footprint` reports approximate file metadata only and does not measure
MCP servers or tool schemas, leaving `instruction_volume`'s pinned brain-only
contract unchanged. For a linked stealth worktree,
`bin/rig doctor fix --check worktree_bootstrap --json` previews the missing paths and recovery command.
Add `--confirm` to copy missing artifacts. That repair preserves existing
files and symlinks, and reports failure if a symlink blocks a required path. Direct `bin/rig worktree bootstrap` also
reports the blocked path and exits nonzero.

`doctor` states the install context it detected before listing checks, and
repeats it in JSON as `context.kind` (`source` or `project`), `context.detail`,
and `context.source_advisories`. The source repository is detected from
independent evidence — `.rigpath`, `templates/project` plus `templates/global`,
`install.sh`, and at least one git-tracked artifact that a stealth install
excludes (`PROJECT_BRIEF.md`, `docs/INDEX.md`, `.github/workflows/ci.yml`).
Only in that context, and only for a finding it actually explains, does doctor
report `advisory` with an "expected in the source repository" detail instead
of `fail`: missing manifest commands while the local command mirror exists,
Codex parity differences generated from that mirror, tracked leaks that are
public source artifacts, and manifest drift on git-excluded local install
files. Everything else keeps failing — a tracked Rig artifact that drifted, a
tracked stealth-excluded path, an empty command mirror, or any finding in an
installed project — because an always-suppressed check is as useless as an
always-failing one. The downgrade is keyed to the detected context, never to a
check name alone.

Malformed or unsupported `install-targets.json` fails `install_targets`.
The file must explicitly declare `schema_version: 1`.
Checks that need its provider selection skip with that dependency stated;
checks backed by installed files or the manifest still run. Older installs
without this file continue to use those available sources.

`codex_skill_parity` names each divergent command, wrapper, or copied skill.
It reads the manifest-pair projection (union of flat and JSON metadata entries,
unsafe paths ignored) for the installed command-skill inventory. `claude_commands`
uses the same projection for its expected command set. If neither baseline
exists, inventory is advisory while content differences for available command
pairs still fail.
Only command names may receive the generator's slash-to-dollar rewrite;
copied Claude skill names do not become command names. Without either
manifest, the comparison can use present non-copied skill names as command
candidates, so the inventory remains explicitly unverified.

`bin/rig doctor fix --check codex_skill_parity` previews the files a repair
would write: drifted or missing generated `references/command.md` and
`SKILL.md` files for Rig commands recorded in the install manifest,
regenerated from `.claude/commands` exactly as the installer generates them,
and drifted copied skill files re-copied byte for byte from `.claude/skills`.
User-added commands are never generated, and without an install manifest
generated files are refused rather than guessed.
Add `--confirm` to apply. Each replaced file is backed up first under
`$RIG_DIR/backups/doctor-fix/<timestamp>/` with a `manifest.json` listing
previous and new hashes; a file that changed after the plan was made is
refused. Repair never deletes anything: skills without a Claude source, extra
files in a Codex copy, symlinked targets, and base-branch content when
`base-branch:` is not set exactly once are reported as refusals and left in
place, as are targets that are not regular files. It then re-runs doctor and
exits 0 only when the check passes; refusals or a remaining failure exit 3
(including a post-repair doctor run that cannot be read, reported as
`check_after: unknown`). A write failure, or a doctor report that cannot be
read before repair, exits 1 with any completed writes listed. The manifest is not rewritten, so a later
upgrade may still report a regenerated file whose installed baseline differs.
These are the only two checks with automatic repair.
If a command still contains `[BASE_BRANCH]` and the project brain has no
unique `base-branch:` value, the content comparison is advisory because its
expected generated text cannot be determined. Review the two files and the
installer's read-only agent-plan preview before any upgrade; the installer
backs up changed files and preserves user-owned customizations.

Both new gates diff the most recent pre-flight snapshot (issue #472,
`.rig-backup/preflight-snapshots/` for tracked installs or the external
`.rig/`'s own `preflight-snapshots/` for stealth/external) against current
state. They cover exactly 2 of the incidents in `docs/lessons-learned.md` —
deliberately: the rest are process/environment lessons (worktree confusion,
hook mistiming, Docker volume shadowing) with no file-content signature an
automated diff can check.

`installer/validate-manifest-provenance.py` and `installer/audit-stealth.py`
are release-engineering tools that live in The Rig's own source repo — they
are never installed into a downstream target project. In an ordinary
downstream install, `doctor` therefore omits `manifest_provenance`,
`stealth_status` and `idempotence`; that is expected, not a gap you need to
fix.

### Repairing common post-upgrade findings

**`rig doctor` reports a stealth `tracked_leak` or `untracked_leak`.**
Run `python3 installer/audit-stealth.py <target>` for the read-only
classification, then `python3 installer/repair-stealth.py <target>` to append
any missing pattern to `.git/info/exclude` for artifacts it classified as a
leak. `repair-stealth.py` is **additive only**: it never rewrites or removes
an existing exclude line, never touches the git index, and never untracks a
file. A `tracked_leak` — a Rig-generated file that was actually `git add`-ed
and committed — is reported by the repair tool's `still_tracked` list but is
**not** fixed automatically; adding an exclude pattern has no effect on a
path git already tracks. Untrack it explicitly and deliberately
(`git rm --cached <path>`, review the diff, then commit) rather than expecting
any Rig tooling to do that for you.

**`rig doctor` reports a stale manifest entry as `wrong-type`,
`dangling-symlink`, or `unexpected-symlink`.** These three categories are
never auto-repaired, including by `--repair-stale` — only a genuinely
`missing` entry (the tracked path no longer exists at all) is safe to drop
from the manifest automatically, because removing that entry doesn't touch
the filesystem. The installer's and `rig doctor`'s projection uses the union
of the flat manifest and its JSON companion, so `stale_manifest_entries`
reports a redundant flat-only missing row and `--repair-stale` drops it from
both halves. A legacy flat-only manifest without a sidecar is still audited
and its missing flat row removed; a normal upgrade can create the sidecar for
other entries such as `.rig/VERSION` before the audit runs. The other three
mean something unexpected is sitting at a path the manifest expected to be a
plain file or directory — for example a tracked path that became a symlink,
or a symlink whose target vanished.
Inspect the path by hand, decide whether it's a real customization or
accidental drift, and either restore the expected artifact type or update the
manifest entry to match reality before re-running the upgrade.

**`agent-upgrade` (or `agent-plan`) exits `3` with `status: "refused"`.**
This means the run applied every safe/convergeable action it could (file
creation, unmodified-file updates, `settings.json` smart-merge, and any
conflict-free structure-aware merge) but left at least one artifact
untouched — check the `conflicts[]` array in the JSON output for the exact
`path`, `reason`, and `repair_guidance` per file. You have two ways forward:
resolve the conflict manually (edit the file to reconcile your customization
with the incoming change, or restore it from `.rig-backup/` and re-run to
accept the incoming template), or explicitly re-run with a strategy that
accepts the incoming version for that file (interactive `--strategy upgrade`,
which will prompt you per file). Never treat a `refused` result as a
transient failure to retry unchanged — re-running `agent-upgrade` against the
same unresolved conflict will refuse again, by design.

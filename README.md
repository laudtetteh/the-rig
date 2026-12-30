# The Rig

**An opinionated agentic coding system for Claude Code, Codex, and project-level OpenCode workflows.**

The Rig wraps Claude Code, Codex, and project-level OpenCode workflows with shared structured memory, enforced workflows, automated safety hooks, and commit-history discipline — so AI-assisted development stays consistent across sessions, agents, projects, and months.

Built and refined across 100+ pull requests on a real production project.

> **OpenCode scope.** The Rig supports Claude Code and Codex lifecycle integrations. OpenCode V2.5.0 has a project-only tier with generated commands and skills, a pre-write guard, root and derived session binding, lifecycle and compaction observation, and static permission enforcement; global installation and TUI instruction loading are not part of it. OpenCode receives the project workflow files described below. The global layer and provider hook lifecycle in the architecture diagram apply to Claude Code and Codex.

---

## The problem it solves

Coding agents are powerful but session-local. Without structure, every session:

- Starts cold — repeats decisions already made, re-asks questions already answered
- Drifts — different conventions each session, silently violated rules
- Causes invisible damage — writes to protected files, commits without scanning for secrets, amends history in hidden worktrees
- Leaves no trail — no record of why things were built the way they were

The Rig solves all of this. Not through better prompts — through enforced structure.

---

## Requirements

| Requirement | Notes |
|---|---|
| [Claude Code](https://docs.anthropic.com/claude-code) and/or [Codex](https://developers.openai.com/codex/) | At least one supported coding-agent CLI; both may be installed. OpenCode is optional and project-tier only |
| Bash 3.2+ | `install.sh` and the hook scripts; CI runs a portability subset under macOS Bash 3.2 |
| Git 2.23+ | Hooks, worktrees, and the commit-history workflows |
| Python 3.9+ | Installer, CLI helpers, and hooks for structured file and JSON handling |
| Standard CLI tools | `grep`, `awk`, `sed`, and `sha256sum` or `shasum` |
| [jq](https://jqlang.github.io/jq/) (optional) | `/rig-explore` and `/rig-review-pr-comments` use it to filter GitHub JSON; the installer does not need it |
| [GitHub CLI](https://cli.github.com/) (`gh`) | Required for GitHub-tracked workflows (`/rig-ship`, `/rig-task`, `/rig-review-pr-comments`, and doctor's auth check); optional for every other tracker. Preflight reports a missing `gh` as a degraded `github-workflows` feature instead of aborting installation. Run `gh auth login`. |
| [gitleaks](https://github.com/gitleaks/gitleaks) (optional) | Secret scanning in the pre-commit hook; install from Homebrew, `apt`, `dnf`, `pacman`, or the official release binaries |
| npm / npx (optional) | Husky initialization for Node projects |

The installer itself needs only Bash, Git, Python 3, and the standard CLI tools.
`jq` is not required for an install; `gh` is optional but required for
GitHub-tracked workflows. Preflight names a missing tool as a degraded feature
rather than aborting the install.

---

## What it costs

- **Two installs, once.** The global layer per machine, the project layer per
  project. Nothing runs in the background: hooks are local scripts invoked per
  event. The only network call is a best-effort `gh pr view` during compaction
  when no PR number can be read from the last commit; it is silent on failure.
- **Bounded session context.** A normal session start injects the current
  `CONTEXT_SNAPSHOT.md`, any pending flag warnings, and at most one tip from the catalog;
  a start after compaction injects the checkpoint instead. `PROGRESS.md` loads only
  when that snapshot is absent or stale; `ERRORS.md` loads whenever a task needs
  the pitfall log, and `PROJECT_CONVENTIONS.md` always loads. The per-session
  overhead tracks the snapshot you keep, not the size of memory.
- **Setup effort.** Two small edits in the global brain (`CLAUDE.md` for Claude Code,
  `rig/global.md` for Codex; `## Stack defaults` and `## Personal context`), a
  `## Project settings` block per project, and a task intake per task. Codex
  additionally installs 6 generated personal skills, mirrors the on-demand rules,
  and points its instruction file at the brain through one managed pointer block
  in `AGENTS.md`; the brain itself is opened on demand, and `AGENTS.override.md`
  wins when present. OpenCode has no Rig global layer. The command
  set below is the daily surface; everything else runs inside those workflows.
- **Files and review.** An install writes the files listed under
  [What's included](#whats-included); every project-layer Rig-owned file is hashed
  in `$RIG_DIR/memory/.rig-manifest`, which is how an upgrade tells your edit from
  an incoming change. The global layer keeps its own manifest under each provider's
  Rig artifact root (`CLAUDE_CONFIG_DIR`, default `~/.claude/`; `${CODEX_HOME:-$HOME/.agents}`
  for Codex). Upgrades can rewrite hooks and commands, so an upgrade that
  touches more than three files is treated as branch-and-PR work.

---

## What it will not do

- **It does not run the agent.** There is no model, proxy, or hosted service.
  The Rig is prompt, hook, and file structure around a provider CLI you already use.
- **It does not sandbox the agent.** The Claude Code and Codex hooks block
  writes to protected paths made through the write/edit tools, and gate visible
  commits; they do not parse every shell command for protected paths. OpenCode's
  pre-write adapter does inspect shell commands, conservatively — see the
  [mutation contract](docs/opencode-mutation-contract.md) for its documented limits.
- **It does not scan for secrets continuously.** Gitleaks runs in the pre-commit
  hook, on staged files, and only when it is installed; `secret-scanner: none`
  turns it off.
- **It does not replace review.** Hooks and workflows catch known failure modes;
  they do not tell you whether a change is good.
- **It supports only three providers.** Claude Code and Codex, plus OpenCode at
  the project tier only. Outside that tier: OpenCode global installation, TUI
  instruction loading, a subagent control policy, history replay (absent in the
  runtime), and versions other than the tested `2.4.2`, `2.4.5`, `2.4.6`, and
  `2.5.0`.

---

## Architecture

The Rig has two layers that load at session start when the provider supplies them:

```
┌─────────────────────────────────────────────────────────────────┐
│  GLOBAL LAYER  (Claude Code; plus selected Codex brain)         │
│  Installed once. Applies to every project on the machine.       │
│                                                                 │
│  CLAUDE.md          ← identity, hard rules, working style,      │
│                       personal context (fill in once)           │
│  skills/            ← reusable skill scripts (5 included)       │
└────────────────────────────┬────────────────────────────────────┘
                             │ loaded first in Claude Code
                             ▼
┌─────────────────────────────────────────────────────────────────┐
│  PROJECT LAYER  (tracking mode configurable)                    │
│  Scaffolded per project. Defines project-specific behaviour.    │
│                                                                 │
│  CLAUDE.md          ← project identity, stack, conventions      │
│  .rig/              ← The Rig system files                       │
│  .rig/processes/    ← new-task, ship, debug, post-merge flows   │
│  .rig/rules/        ← coding standards, git, security, verify   │
│  .rig/memory/       ← PROGRESS, ERRORS, DECISIONS, SNAPSHOT      │
│                       PROJECT_CONVENTIONS, RIG_GAPS             │
│  .rig/tasks/        ← active / backlog / done lifecycle         │
│  .claude/           ← Claude hook wiring + slash commands       │
│  .agents/skills/    ← generated Codex skills from commands      │
│  .codex/            ← Codex hook manifest + adapter             │
│  .opencode/         ← OpenCode commands, skills, plugins        │
│  .husky/            ← secret scan, commit checks, footer cleanup │
│  .github/           ← PR template + issue templates             │
└─────────────────────────────────────────────────────────────────┘
```

---

## What's included

| Component | Location | What it does |
|---|---|---|
| Global identity | `templates/global/CLAUDE.md`, `templates/global/rig/global.md` | Installed when the global selection includes the provider. Claude Code gets the 188-line core at `~/.claude/CLAUDE.md`; Codex gets a provider-neutral copy under the Rig artifact root (`${CODEX_HOME:-$HOME/.agents}/rig/global.md`) and one managed pointer block in its instruction file (`$CODEX_HOME/AGENTS.md`, default `~/.codex/AGENTS.md`). Identity, 13 hard rules, command routing, context loading, and working style — the always-on core, under 200 lines, with `## Stack defaults` and `## Personal context` to fill in once. Codex also gets 6 generated personal skills when its global layer is selected; its block is a pointer, not inline brain text, and `AGENTS.override.md` wins. OpenCode gets no Rig global layer |
| On-demand global rules (4) | `templates/global/rig-rules/` | Workflow, git conventions, code quality, and skill triggers — installed under the Claude config root (`CLAUDE_CONFIG_DIR`, default `~/.claude`) and mirrored beside the Codex brain (`${CODEX_HOME:-$HOME/.agents}/rig-rules/`); read by explicit instruction only when a task needs them |
| Skills (6) | `templates/global/skills/` | Reusable prompt scripts for debug, review, refactor, tests, explain, and provider-native session retention |
| Global upgrade command | `templates/global/commands/rig-self-upgrade.md` | Global-first bootstrap for `/rig-self-upgrade`, with generated Codex personal skill parity |
| Project brain | `templates/project/CLAUDE.md` | Project-specific identity, stack, conventions, off-limits paths |
| Review policy (opt-in) | `templates/project/REVIEW.md` | Optional root `REVIEW.md` review-policy seed, created once with `install.sh --review-policy`; user-owned, never overwritten, and read by Rig review commands from the pinned base commit (Claude Code reads root `REVIEW.md` natively) |
| Processes (10) | `templates/project/.rig/processes/` | Step-by-step workflows, including work modes, new-task, ship, debug, post-merge, sprint, multi-lane board operation, connector preflight, Rig gaps triage, and upgrade |
| Rules (8) | `templates/project/.rig/rules/` | Coding, git, security, verification, session identity, session naming, decision prompts, and protected-path contracts |
| Memory system | `templates/project/.rig/memory/` | `PROGRESS.md` (log), `ERRORS.md` (pitfalls), `DECISIONS.md` (decisions), `PROJECT_CONVENTIONS.md` (approved rules), `CONTEXT_SNAPSHOT.md` (session state), `RIG_GAPS.md` (improvement feedback) |
| Task lifecycle | `templates/project/.rig/tasks/` | Structured task files through backlog → active → done |
| Claude/Codex adapters | `templates/project/.claude/`, `.codex/`, generated `.agents/skills/` | Shared command behavior and protected-path enforcement across both agents |
| OpenCode project delivery | Generated `.opencode/commands/rig-*.md` and `.opencode/skills/rig-*/SKILL.md`, plus the `.opencode/plugins/{rig-guard,rig-session,rig-lifecycle,rig-observer}.ts` adapters | Project workflows rendered from the canonical Claude commands for V2 `2.5.0`, with protected-path pre-write enforcement, native session binding (root plus runtime-reported fork/child parentage), and prompt/context, compaction, durable-end, and subagent-lineage observation; wrap obligations and a subagent control policy remain gated |
| Skill inventory | `templates/project/.claude/commands/rig-skills.md` (generated Codex `$rig-skills` and OpenCode `rig-skills`) | Lists the Rig-provided skills installed in the project — purpose, source scope, opt-in status, and per-provider availability — read from the install manifest |
| Feature docs | `templates/project/docs/features/` | README index + `/rig-doc-write` and `/rig-doc-refresh` commands for capturing and maintaining business-critical feature knowledge |
| Git hooks | `templates/project/.husky/` | Secret scanning; commit format, tracker-reference and guarded-commit checks; tool footer cleanup; progress stubs and merge reminders |
| GitHub templates | `templates/project/.github/` | PR template + 3 issue templates |
| Installer | `install.sh` | Interactive setup script — handles both layers |
| CI | `.github/workflows/ci.yml` | Plans and runs the sharded Bats suite plus the static, security, and macOS ports, and reports one aggregate `ci gate` on pushes to main and PRs targeting main |

---

## Quickstart

### Step 1 — Install The Rig once (per machine)

```bash
# Clone to a permanent tools location — do this once, not per project
# HTTPS:
git clone https://github.com/laudtetteh/the-rig.git ~/tools/the-rig
# SSH:
git clone git@github.com:laudtetteh/the-rig.git ~/tools/the-rig

cd ~/tools/the-rig
./install.sh --global-only
# With no --global-agent, selects the recorded layer, then Claude if `claude`
# is on PATH, then Codex if `codex` is; pass --global-agent to override.

# Claude targets only: fill in your personal context (name, role, expertise,
# working style)
$EDITOR "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/CLAUDE.md"   # ## Personal context
```

This installs one global layer. Precedence is: an explicit `--global-agent`,
then the selection recorded by an earlier run, then Claude when `claude` is on
`PATH`, then Codex when `codex` is on `PATH`, then Claude as a fallback whose
error names the working flags. A plain `--global-only` is therefore not
provider-neutral: on a machine with Claude installed it installs the Claude
instruction layer (`$CLAUDE_CONFIG_DIR/CLAUDE.md`, default
`~/.claude/CLAUDE.md`, plus personal skills and `commands/rig-self-upgrade.md`).
Codex personal skills (6) are generated only for `--global-agent codex` or
`both`, under the Codex Rig artifact root (`$CODEX_HOME/skills/` when set,
`~/.agents/skills/` otherwise). That selection also installs a Rig-owned brain at
`$CODEX_HOME/rig/global.md` (`~/.agents/rig/global.md` otherwise), mirrors the four
on-demand rules beside it, and merges one pointer block into
`$CODEX_HOME/AGENTS.md` (the Codex instruction root; `~/.codex/AGENTS.md` when
`CODEX_HOME` is unset). The block names the brain
path; Codex does not inline the brain, and `AGENTS.override.md` takes precedence
when present. The Claude instruction file and its `rig-rules/` remain Claude
Code's own. OpenCode has no Rig global layer and
`--global-agent opencode` is rejected, though its runtime still discovers its
own global config root. A machine with no Claude CLI no longer stops with only
"Launch claude": when neither CLI is found, the next step names
`--global-agent codex|both|none`; a project-only run names
`--project-agent codex|opencode`.

---

### Step 2 — Scaffold a new project

```bash
# Create your project directory (name it whatever you want)
mkdir ~/code/my-project && cd ~/code/my-project
git init

# Run the installer from your permanent Rig location
~/tools/the-rig/install.sh --project-only
# Default: stealth mode — .rig data outside the repo; local adapters git-excluded
# Choose option 1 at the tracking prompt to store .rig/ in the repo instead.

# Then open Claude Code or OpenCode and run /rig-kickoff, or open Codex and run $rig-kickoff
# The kickoff adapter reads PROJECT_BRIEF.md, confirms the project shape,
# and scaffolds CLAUDE.md + a task backlog, then links tracker items.
```

The Rig stays in `~/tools/the-rig/`. Your project is clean. By default, Rig memory
and task files are stored in `~/.rig/projects/<project-name>/` — not committed to your repo.

### Step 3 — Verify

```bash
cd ~/code/my-project
bin/rig doctor --json
```

On a fresh scaffold this exits `1` with two expected failures:
`template_placeholder_content` (`CLAUDE.md` and `PROJECT_BRIEF.md` still hold
raw placeholders until `/rig-kickoff`) and `github_auth` (until `gh auth
login`); the remaining checks pass, are skipped by their conditions, or are
advisory.

Then, inside Claude Code or OpenCode, run `/rig-status --health`, or inside Codex
`$rig-status --health`, for the provider-neutral check — hooks, memory files,
provider wiring, and pending flags in one pass. `docs/troubleshooting.md` covers
what to do when a check fails.

### OpenCode project delivery

The OpenCode project tier targets the pinned `2.5.0` runtime. Select it explicitly:

```bash
~/tools/the-rig/install.sh --project-only --project-agent opencode \
  --target ~/code/my-project --tracking stealth --strategy merge
cd ~/code/my-project
bin/rig doctor --json
```

The installer keeps the project brain in `CLAUDE.md`, which the pinned
`opencode --standalone run` fixture loaded by default when no `AGENTS.md` took
precedence. It generates Rig commands and skills under `.opencode/`, preserves
user-owned OpenCode files, and does not edit `opencode.json` or `opencode.jsonc`.
If the project already has `AGENTS.md`, preflight and doctor warn that it may
hide the Rig brain. Inspect that file and explicitly include the Rig instructions
before relying on them; the installer leaves it untouched.
`--project-agent both` still means Claude Code plus Codex; `all` selects all
three providers, and comma-separated selections are supported. Outside the verified
tier: OpenCode global installation, TUI instruction loading, a subagent control policy,
history replay (absent in the runtime), and other OpenCode versions. See
the [runtime contract](docs/opencode-runtime-contract.md) and
[parity matrix](docs/opencode-parity-acceptance-matrix.md) for exact evidence.

---

### Dropping The Rig into an existing project

```bash
cd ~/code/my-project
~/tools/the-rig/install.sh --project-only
# Choose: 2) New project — preserves all existing files, smart-merges settings.json
```

---

### Reducing permission prompts (Claude Code only)

Claude Code asks for confirmation on many tool calls. The Rig seeds a baseline
allowlist for common read-only git operations in `.claude/settings.json` automatically.

To expand it based on your actual session activity, run Claude Code's bundled skill:

```
/fewer-permission-prompts
```

This scans recent tool use, identifies safe patterns, and adds them to your
`.claude/settings.json`. Run it once after a few sessions to cut the friction
significantly — it adds patterns, never removes them.

---

### Upgrading

The global `/rig-self-upgrade` and `$rig-self-upgrade` bootstrap commands refresh
`~/tools/the-rig` first, then follow the latest upgrade workflow from that
checkout. This avoids starting an upgrade from stale project-local command text.

To keep the installer checkout somewhere other than `~/tools/the-rig`, set
`RIG_INSTALLER_SRC` to that checkout's absolute path before running the upgrade
command:

```bash
export RIG_INSTALLER_SRC=/path/to/the-rig
```

`RIG_INSTALLER_SRC` is read by the `/rig-self-upgrade` and `$rig-self-upgrade` commands
and by `.rig/processes/UPGRADE_WORKFLOW.md`, not by `install.sh` itself. The
commands use it only when `$RIG_INSTALLER_SRC/install.sh` exists. Only the
global bootstrap falls back to `~/tools/the-rig` when it does not; the
project-level command errors instead, unless the current repo is itself a Rig
source checkout, which it then accepts. `UPGRADE_WORKFLOW.md` uses the value as
given whenever it is set, without that existence check. The global bootstrap re-exports the resolved
path so the delegated project workflow uses the same checkout, and it never
switches that checkout's branch without asking. When you run `install.sh`
directly, the checkout you invoke is the installer source.

```bash
# 1. Pull the latest Rig source
git -C ~/tools/the-rig checkout main
git -C ~/tools/the-rig pull --ff-only origin main
cat ~/tools/the-rig/VERSION

# 2. Run the installer from inside your project
cd ~/code/my-project
~/tools/the-rig/install.sh --project-only
# Choose: 3) Upgrade — updates Rig-owned files, detects your customizations,
# skips user-owned files (CLAUDE.md, rules/, memory/, github/)
#
# If hooks or commands are broken: 4) Repair resets Rig-owned files to factory
# state while always preserving CLAUDE.md, rules, and memory files.
```

**Non-interactive / scripted form** (skips all menus — use this from automation,
Claude Code, Codex, or OpenCode):

```bash
~/tools/the-rig/install.sh \
  --project-only \
  --target ~/code/my-project \
  --tracking stealth \
  --strategy upgrade
```

`--project-only` is a scope flag (skip the global layer). Since issue #880, any of
`--strategy`, `--target`, `--project-only`, or `--global-only` also makes the run
non-interactive: confirmation prompts take their documented default and state the
choice instead of waiting on a terminal. Destructive questions default to keeping
data (a stale in-repo `.rig/` and the installer's own source tree are only removed
when explicitly requested or interactively confirmed). The "What are you doing?"
menu still appears when `--strategy` is omitted, and `--tracking` is still needed to
pick a tracking mode other than the menu default (stealth). `--strategy interactive`
always asks per file. The scope flag also applies when you choose **First install**
or **Upgrade** in the menu. A `--global-only` run without `--global-agent` installs
the detected or recorded global layer — the recorded selection, then Claude when
`claude` is on `PATH`, then Codex when `codex` is on `PATH`, then Claude as the
fallback — so pass
`--global-agent claude|codex|both|none` when Claude is installed but not the layer
you want. Global Claude skills, when selected, live at
`$CLAUDE_CONFIG_DIR/skills/<name>/SKILL.md` (`~/.claude/skills/<name>/SKILL.md` by
default); the 6 Codex personal skills are generated only for `--global-agent codex`
or `both`, under the Codex Rig artifact root (`$CODEX_HOME/skills/` when set,
`~/.agents/skills/` otherwise), and OpenCode has no Rig global layer.

Use the agent upgrade path when you want semantic convergence with a
machine-readable result from an upgrade. Plain `--strategy upgrade` is the
classic installer wizard: it updates
unmodified Rig files, preserves user-owned files, and converges customized
Rig-owned files partially — every non-conflicting upstream change is applied,
and a colliding hunk is resolved by `--conflicts` (default `ours`) instead of
skipping the file whole. Claude `/rig-self-upgrade --mode=agent` and Codex
`$rig-self-upgrade --mode=agent` run `--strategy agent-upgrade`, the same partial
convergence with a single JSON result; it exits `3` with per-file conflict
reports and repair guidance when a human decision is still needed. This can
preserve local customizations while applying incoming Rig changes, but it is
intentionally explicit and should be reviewed like any other code-changing
upgrade.

> **Forgot to pull first?** If you run the installer before pulling, it detects
> the stale source and offers to pull and re-run automatically — just choose option 1
> at the prompt. With explicit flags it warns and continues with the current version
> instead of asking. The installer passes all your flags through to the re-run.

> **Agent-driven mode.** `install.sh` also accepts `--strategy agent-plan`
> (read-only JSON preview) and `--strategy agent-upgrade` (applies, then emits
> a JSON result and exits `3` if anything needs manual review) for scripted or
> agent-driven callers. `/rig-self-upgrade --mode=agent` (the default) calls this
> same `agent-upgrade` strategy internally — only `/rig-self-upgrade --mode=classic`
> still uses plain `--strategy upgrade` shown above. See `docs/customizing.md`
> and `.rig/processes/UPGRADE_WORKFLOW.md` for the full contract.

**Operator runbook:** [docs/upgrade-runbook.md](docs/upgrade-runbook.md) covers
every upgrade strategy and its default, where reports and backups live, how to
read a conflict report and resolve `ours`/`markers`, recovery and rollback, exit
codes, and the per-provider limits of the global layer.

**After the installer runs — repo, local, and external tracking:** check how
many files changed before committing. Under stealth tracking every Rig-owned
file is git-excluded or lives in `$RIG_DIR`, so `git diff --stat` is empty and
this rule does not fire; review the upgrade report instead.

```bash
git diff --stat
```

- **4+ files changed** (hooks, commands, process files): use a branch + PR —
  `git checkout -b chore/rig-upgrade-vX.Y.Z` — even if `housekeeping: direct-push` is set.
  Rig upgrades that rewrite hook scripts warrant review.
- **1–3 files changed**: a direct `chore(rig):` commit is permitted only if
  `housekeeping: direct-push` is set. With `ask`, get a user choice first.

> `housekeeping:` governs every direct push to the base branch, upgrades included.
> Under repo, local, or external tracking, a four-file or larger upgrade always
> needs a branch and PR.

---

### Setting up on a new machine

When you move to a new machine or re-clone a project that already has The Rig installed:

```bash
# 1. Clone The Rig itself (to a permanent location)
git clone https://github.com/laudtetteh/the-rig.git ~/tools/the-rig

# 2. Install the global layer on the new machine
#    Detection: recorded selection, then Claude if `claude` is on PATH, then
#    Codex if `codex` is. Pass --global-agent to override.
cd ~/tools/the-rig
./install.sh --global-only

# 3. Claude targets only: fill in your personal context
#    (machine-local — ## Personal context section)
$EDITOR "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/CLAUDE.md"

# 4. Clone your project
git clone <your-project-url> ~/code/my-project
cd ~/code/my-project

# 5. Re-run the project installer to wire hooks and restore the local layer
~/tools/the-rig/install.sh --project-only
# Choose: 1) First install
```

**Why step 5 is required:** several Rig files are gitignored and don't travel with
the repo (`CONTEXT_SNAPSHOT.md`, `PROGRESS_archive.md`, `ERRORS_archive.md`, flag
files). The hooks also need their executable bits set. Step 5 restores all of this.

> **External `.rig/` note:** if you use an external `.rig/` directory (`.rigpath`
> points outside the repo), the external directory doesn't clone with the project.
> You'll need to manually restore or re-create it on the new machine. See
> `docs/customizing.md` → "Keeping .rig/ invisible to teammates" for the full
> external directory setup.

Run `/rig-status --health` in Claude Code or OpenCode, or `$rig-status --health`
in Codex, any time to verify
hooks, memory files, provider wiring, and pending flags in one pass. See
`docs/troubleshooting.md` for common issues after a re-clone.

---

## How it works at session start

When you open Claude Code, Codex, or OpenCode in a project using The Rig, Claude
Code and Codex establish the shared lifecycle through their hooks, and OpenCode's
project adapters observe it and inject one bounded contextual tip:

1. **`session-start.sh`** injects `CONTEXT_SNAPSHOT.md`, pending flag warnings, and at most one applicable feature tip as hook context — before the first user turn (Claude Code natively; Codex through `.codex/hooks/rig-adapter.sh`; OpenCode's `rig-lifecycle` adapter injects at most one tip at the first model request instead)
2. Claude Code loads machine/user instructions such as `~/.claude/CLAUDE.md` and
   its on-demand `~/.claude/rig-rules/`; Codex loads
   `${CODEX_HOME:-$HOME/.codex}/AGENTS.override.md` or
   `${CODEX_HOME:-$HOME/.codex}/AGENTS.md` (the Rig-managed pointer block when the
   Codex global layer was installed), the brain at
   `${CODEX_HOME:-$HOME/.agents}/rig/global.md` on demand, and its generated
   personal skills; its brain is instructed to read the mirrored `rig-rules/`
   when a trigger applies;
   OpenCode installs no Rig global layer in this tier (the runtime still loads its
   own global config root)
3. Project instructions load after global instructions: Claude reads project
   `CLAUDE.md` / `.claude/CLAUDE.md`; Codex reads project `AGENTS.override.md`,
   `AGENTS.md`, then configured fallback names such as `CLAUDE.md`; OpenCode
   loads project `CLAUDE.md` by default when no `AGENTS.md` takes precedence
4. The agent reads `$RIG_DIR/memory/CONTEXT_SNAPSHOT.md` — **if present, this is sufficient; the agent stops here**
5. `$RIG_DIR/memory/PROGRESS.md` — only loaded if snapshot is absent or stale
6. `$RIG_DIR/memory/ERRORS.md` — what to avoid
7. When task lifecycle is installed, `$RIG_DIR/tasks/active/` — what's currently in flight

`$RIG_DIR` is the effective Rig directory. In repo/local tracking it is the
project's `.rig/`; in stealth or external tracking it is the path stored in
`.rigpath`, commonly `~/.rig/projects/<project-name>/`.

On every user prompt, `prompt-submit.sh` re-checks for pending flag warnings and re-injects them if still present. No re-briefing. No repeating context. Every session picks up exactly where the last one left off.

When several conversations are open, Claude Code's `/color` and `/rename` or the Codex CLI `codex resume` picker can help distinguish them. These are provider controls; `/rig-session-name` (Claude Code and OpenCode, when the session resolves to an exact active record) or `$rig-session-name` (Codex) writes The Rig's session name. See `/rig-help` or the Codex `$rig-help` skill for the commands.

Feature tips use only local project signals (such as recorded errors, workflow
gaps, branch history, sessions, issue references, and the install manifest). A
shared deterministic catalog selects the highest-priority applicable tip,
suppresses commands that are unavailable or already used, and records a one-time
sentinel under `$RIG_DIR/memory/tips/`. Tips are delivered by the Claude Code and Codex
session-start hooks, and in OpenCode by the project lifecycle adapter, which
adds at most one tip to the model context once per session per process through
the verified `context` hook (local catalog, bounded 2 s call, no network;
subagent sessions receive none). Claude Code and Codex deliver at most one tip
per turn: a tip delivered at session start suppresses the first prompt's
candidate, which stays unspent for the next prompt.

List or request the catalog at any time with
`bash "$RIG_DIR/contextual-tips.sh" --list`; `--show <id>` prints one tip and
`--reset [id]` clears one-time sentinels. Listing never spends a sentinel.
[`docs/rig-tips.md`](docs/rig-tips.md) documents every trigger, the controls, and
the per-command coverage matrix. To opt out, create
`$RIG_DIR/memory/.rig-tips-disabled`. To reset one tip, remove its
`$RIG_DIR/memory/tips/.tip-<id>-shown` file; remove the `tips/` directory to reset
all tips.

**At session end**, Claude Code and Codex hook adapters bind lifecycle work to the
exact native session record. `stop.sh` maintains the checkpoint and wrap obligation
for the exact root session. Use `/rig-session-end --checkpoint` in Claude Code, or
`$rig-session-end --checkpoint` in Codex, to save an active-session handoff. In OpenCode
no automatic obligation exists — the durable end is observed but never consumed —
so run `/rig-session-end --checkpoint` explicitly from the active bound session. Run
plain `/rig-session-end` or `$rig-session-end` before closing for a full snapshot — hooks are a
safety net, not a replacement.

---

## The command set

Invocation forms differ by provider: `/rig-x` is the Claude Code and OpenCode
command form, and `$rig-x` is the Codex skill form. The entries below are written
in the Claude Code form; every generated Codex adapter exposes the same workflow
under its own form. OpenCode exposes the same workflows except where its delivery
boundary names a gated capability; a step that depends on one stops at that step
rather than blocking the whole command.

**Start a project**
```
/rig-kickoff      →  reads PROJECT_BRIEF.md, scaffolds CLAUDE.md + task backlog, then links configured tracker items (run once at project creation)
```

**Daily work**
```
/rig-task              →  intake wizard: goal + autonomy/check-ins/risk/testing configuration
/rig-execute               →  execute active task; surfaces operating mode wizard if absent; chains at High autonomy
/rig-execute [slug]        →  run a single specific task
/rig-sprint            →  current conflict-aware wave planner for already-qualified task files
/rig-sprint [slug …]   →  sprint over a specific set of tasks only
/rig-lanes            →  drive the board with the project's lane target (6–10 here), a PR-run staging window, one all-open-PR watcher, and refill-on-free
```

**Ship and debug**
```
/rig-review-diff   →  review current diff for bugs, regressions, risk, missing tests, and repository-docs currency; reproduces findings, pins the reviewed commit, never runs the full local suite
/rig-watch-ci    →  watch every open PR by default (one persistent watcher, restart-free head tracking) or a narrowed queue; classify red checks and conflicts, and merge only explicitly ordered, green, independently reviewed heads
/rig-redteam  →  adversarial audit: claims with reproducers, blind corroboration, only confirmed defects filed
/rig-review-pr-comments → assess PR review comments at the pinned head SHA: blockers, nits, pushbacks, each with evidence
/rig-connector-check → verify connector readiness before MCP/app-dependent work
/rig-ship         →  pre-commit cleanup + checklist (including the repository-docs classification) + verification evidence + diff scope + commit + PR; review metadata and verify merge when authorized
/rig-verify       →  derive the change set from git, run declared checks, and write verification evidence (exit codes, risk tier, review budget, skipped checks, scope); refuses "verified" on bypassed hooks, failed/skipped required checks, or out-of-scope changes without an override
/rig-debug        →  hypothesis-first diagnosis, mandatory ERRORS.md entry
/rig-next         → read-only view of this session's open work, repo next actions, and one recommendation
/rig-audit-claims        → accuracy and completeness review; use --full for the full Rig surface
/rig-loose-ends        → post-work omission audit: verify this session's claims, then tracker, task files, repo, worktrees, related projects, and unfiled work; read-only until an approved filing step
/rig-learn        → sweep this session for corrections and repeated preferences; one atomic, evidence-backed change per finding to the narrowest skill, rule, or command, with an enforcement tier, contradiction/near-duplicate check, per-change approval, validation, and provenance; protected targets are draft-only patches
/rig-handoff      → ticket unfinished work, run the full audit, and show a handoff prompt in chat
```

**Release**
```
/rig-review-release  →  full stability review before cutting a release: regressions, tests, security,
                         docs accuracy, maintainability, edge cases, version bump readiness;
                         outputs a scored report with a SHIP / HOLD recommendation
```

**Feature knowledge**
```
/rig-explore [topic]               →  check internal docs first, then sweep PR history + codebase; synthesize timeline
/rig-doc-load [name]      →  load an existing feature doc into context before starting work on that feature
/rig-doc-write [name]          →  check for existing doc, then research end-to-end; produce doc in docs/features/
/rig-doc-refresh [name]  →  re-verify an existing feature doc against current code; correct stale claims
```

**Orientation and docs**
```
/rig-cli <verb> [args...]  →  run any bin/rig verb as a skill: flags passed verbatim, --help delegated, launchers printed instead of executed
/rig-sessions  →  list and search this project's Rig session records; `--all` goes machine-wide; `--archive` / `--restore` / `--doctor` / `--legacy` / `--repair` preview before writing
/rig-session-retention  →  inspect provider retention capabilities, preview/confirm Claude cleanup configuration, and archive/restore/delete Codex and OpenCode sessions with safety protections
/rig-status   →  project dashboard (branch, active tasks, backlog, recent progress, flags) + one-line health verdict
/rig-doc-list     →  show docs/INDEX.md without loading full doc files
/rig-help     →  print all Rig commands with descriptions and key flags
/rig-skills   →  list Rig-provided skills: purpose, scope (project/global), opt-in status, and per-provider availability
Codex `$rig-next` and `$rig-audit-claims` → session status and accuracy audit
/rig-status --health  →  full provider-neutral health check for hooks, memory, adapters, and flags
/rig-self-doctor   →  installation diagnosis via bin/rig doctor; --fix --check worktree_bootstrap|codex_skill_parity previews, then --confirm
/rig-self-version  →  print this project's installed Rig version
```

**Governance and housekeeping**
```
/rig-post-merge        →  verify exact merge SHA on fetched base, update memory and task file, then housekeeping
/rig-worktree      →  restore missing stealth artifacts in a linked worktree (bin/rig worktree bootstrap)
/rig-memory-check        →  validate memory files; --repair repositions unambiguous Rig memory markers
/rig-self-task-status →  classify the task lifecycle as installed, omitted, or uncertain from the install manifest
/rig-self-improve       →  submit a change to governance files for human approval before anything is touched
/rig-session-name      →  derive a complete name from this session's reconciled work (including continuations) and present it for confirmation
/rig-session-end              →  write CONTEXT_SNAPSHOT, capture in-flight task state, trim memory to progress-keep/errors-keep, review session-owned artifacts and pending helpers (`--register-helper`, `--retain-helper [--digest <sha256>]`)
/rig-self-feedback          →  compile workflow friction from RIG_GAPS.md + ERRORS.md; format for submission
/rig-self-feedback --push   →  append unsubmitted entries to local Rig repo (requires rig-gaps-push-target: in CLAUDE.md)
/rig-self-feedback --submit →  create public GitHub issues in laudtetteh/the-rig (opt-in; requires .rig-contribute-enabled + gh auth)
/rig-self-upgrade                →  refresh latest Rig source and run guarded upgrade
/rig-self-upgrade --version      →  print installed layers, preferred installer checkout, and latest GitHub release; warns if behind
/rig-self-upgrade --scope=global →  upgrade global layer only; --scope=project for project layer only
```

---

## What the hooks enforce

### Claude Code hooks

| Hook | Event | What it does |
|---|---|---|
| `session-start.sh` | `SessionStart` | Injects `CONTEXT_SNAPSHOT.md` and pending flag warnings before the first user turn |
| `prompt-submit.sh` | `UserPromptSubmit` | Re-checks pending flags and warns once per branch change for the exact active session |
| `permission-request.sh` | `PermissionRequest` | Auto-approves read-only tool patterns; safe Rig Markdown notes are approved only with `auto-approve-md: on` |
| `pre-tool.sh` | `PreToolUse` (every tool call) | Blocks structured writes and visible unmarked Bash commits; checks approval for marked visible commits, consuming it before execution when no Rig `commit-msg` hook is active; redirects worktree writes |
| `commit-msg` | Guarded Git commit | Consumes one-use approval and checks the prepared subject and target branch |
| `post-commit` | Guarded Git commit | Auto-stubs the target worktree's `PROGRESS.md` using the final commit SHA |
| `post-tool.sh` | `PostToolUse` (every tool call) | Logs tool completion, warns about branch naming, and backs up visible guarded commit logging when `post-commit` is absent or does not log; final-SHA checks prevent duplicate stubs |
| `pre-compact.sh` | `PreCompact` | Writes the compact checkpoint and prints it as compaction-summary instructions (plain stdout, 10,000-character cap) |
| `post-compact.sh` | `PostCompact` | No output: `PostCompact` discards hook output; `session-start.sh` delivers the checkpoint on the following `SessionStart` (`source=compact`) |
| `subagent-start.sh` | `SubagentStart` | Optional with `--subagents`; injects project name, branch, active task, and key conventions into spawned subagents |
| `stop.sh` | `Stop`, `SessionEnd` | Appends a session-end housekeeping marker to `PROGRESS.md` and handles session-end checkpoint/flag cases; snapshot timestamps change only when the snapshot writer updates project state |

### Codex hooks

`.codex/hooks.json` and `.codex/hooks/rig-adapter.sh` translate documented Codex
events and payload fields into the same canonical hook contracts. Provider-native
session IDs remain authoritative; Codex does not infer identity from branches,
titles, transcripts, or singleton state.

### Git hooks

| Hook | Trigger | What it prevents |
|---|---|---|
| `pre-commit` | Before every git commit | Secrets reaching the repository |
| `commit-msg` | On every git commit | Strips tool footers, validates Conventional Commits and tracker references; guarded agent commits additionally consume one-use approval and check the target branch |
| `post-commit` | After every git commit | Reports late AI footers; optional automatic amend for unsigned commits with `RIG_POST_COMMIT_AUTO_AMEND=1`; guarded agent commits auto-stub progress using final HEAD |
| `post-merge` | After successful git merge | Writes the merge reminder; for a guarded merge commit created directly by Git, reuses post-commit's final-SHA progress handling |

---

## Documentation

See [docs/INDEX.md](docs/INDEX.md) for the canonical documentation index, including the [glossary](docs/glossary.md). It also states what belongs in this repository's `docs/` and what belongs in the external Rig docs directory.

---

## Origin

The Rig grew organically out of real project work, starting with an AI-powered interactive resume project where each session revealed a new failure mode and prompted a new layer of scaffolding. Every component exists because something went wrong without it.

It was subsequently piloted on [4Culture.org](https://4culture.org), a shared-repo WordPress platform with multiple contributors. That engagement surfaced stealth mode, the housekeeping commit convention, and several robustness improvements to the hook system.

That first project's history — 100+ PRs, clean conventional commits, linked issues, documented architecture — is the original proof of concept.

---

## License

MIT — see [LICENSE](LICENSE).

# Command: /rig-help

Print a reference table of all Rig slash commands with descriptions and key flags.

## Usage

```
/rig-help
```

No arguments. Output the table below directly — do not read individual command files to build it.

---

## Task management

| Command | What it does |
|---|---|
| `/rig-task` | Start a new unit of work. Runs the intake wizard: goal, area, constraints, issue number, operating mode (autonomy / check-ins / risk). Creates a task file in `$RIG_DIR/tasks/`. |
| `/rig-run` | Work through the task backlog. Surveys ready tasks, proposes an execution order, and drives them to completion in the configured autonomy mode. Accepts an optional `[task-slug]` to run one specific task. Surfaces the operating mode wizard if `## Operating mode` is absent from the task file. |
| `/rig-ship` | Commit and close a task. Sequential hard gate: task ID → issue → labels → branch → pre-commit cleanup → checklist → dependency impact → testing pause → commit message → commit → post-housekeeping → PR → final merge-boundary metadata review → merge verification when authorized. |
| `/rig-sprint` | Audit, plan, resume, and coordinate a batch of tasks. Select task slugs, issue refs, or `--all`, and choose `audit-only`, `plan-only`, `repair-and-plan`, or `resume` mode. Use `/rig-run` to execute an individual task. |

## Session management

| Command | What it does |
|---|---|
| `/rig-wrap` | End a session. Writes `CONTEXT_SNAPSHOT.md`, expands `PROGRESS.md` stubs, captures in-flight task state, names the session. Use `/rig-wrap --checkpoint` to save memory and handoffs while the exact session remains active; a later ordinary wrap still finalizes. |
| `/rig-next` | Read-only current-session status, unresolved decisions, pending PR approvals, repository next actions, and one recommendation. |
| `/rig-handoff` | Reviews unfinished work and prepares a chat-only handoff. Asks separately before tracker writes, `/rig-post-merge`, or `/rig-wrap`. |
| `/rig-audit` | Audits current-session work, or the full Rig surface with `--full`; reproduces claims and reports verified fixes. |
| `/rig-post-merge` | Post-merge housekeeping. Fetches the base branch and verifies each exact merge SHA before logging the PR to `PROGRESS.md`, moving the task file to done, refreshing `CONTEXT_SNAPSHOT.md`, checking feature doc freshness, and surfacing what's next. A clean base checkout is fast-forwarded only when tracked housekeeping needs it. |
| `/rig-status` | Project state dashboard: current branch, active tasks, backlog count, recent `PROGRESS.md` entries, pending flags, and a one-line health verdict. Add `--health` for the full installation health check (hooks, memory, settings, flags). Read-only. Use Claude Code's built-in `/status` for version, model and account details. |
| `/rig-session-name` | Derive and set a session name from work completed so far. Uses the same tiered format as `/rig-wrap` and `/rig-post-merge` but callable at any time without triggering a full cycle. |
| `bin/rig session index` | Search Rig session records across the current project, immediate configured project-root projects (legacy `~/code/` fallback), and external `~/.rig/projects/` directories. Use `--root PROJECT` for another location. The index is read-only, reports coverage and ambiguity, and never scans provider transcripts. |
| `bin/rig session archive` | Preview stale v1 records by exact anchor, confirm a content-bound token to archive, or preview and confirm byte-exact restore. `session index --stale` reports evidence. Active records require explicit acknowledgement; archives stay in the current project's Rig memory. |

### Provider-native aids for concurrent conversations

These controls help you distinguish or find provider conversations. Color and provider titles do not directly name or clear Rig records. For Claude Code and Codex with an installed lifecycle adapter, resuming a conversation can trigger Rig hooks that bind or create a session anchor; `/rig-session-name`, `/rig-wrap`, and `/rig-post-merge` can then manage that record. OpenCode project delivery has no native Rig session record or lifecycle hook.

| Provider | When useful | Native control |
|---|---|---|
| Claude Code | Several terminal conversations look alike | `/color blue` changes this conversation's prompt-bar color; `/rename <label>` changes its provider title. |
| Codex CLI | Return to a saved conversation | `codex resume` opens the picker, `codex resume --all` includes other working directories, and `codex resume --last` skips the picker. |

Check the installed CLI's help if a native control is unavailable. See the [Claude Code command reference](https://code.claude.com/docs/en/commands) and [Codex CLI guide](https://learn.chatgpt.com/docs/codex/cli).

## Research and documentation

| Command | What it does |
|---|---|
| `/rig-recon <topic>` | Research how a feature or system was built. Sweeps internal memory (`DECISIONS.md`, `ERRORS.md`, `PROGRESS.md`), then PR history, commit messages, and live code; synthesizes a timeline and current state. `--depth shallow` for a quick pass, `--depth full` for exhaustive research. |
| `/rig-doc-feature <name>` | Write a new feature doc. Checks for an existing doc first, then researches and writes to `<repo>/docs/features/[name].md`. Prompts for a name if omitted. |
| `/rig-refresh-feature-doc <name>` | Update an existing feature doc after a PR changes its logic. Accepts a feature name or doc path; prompts if omitted. |
| `/rig-feature-context <name>` | Load an existing feature doc into context before touching related code. Lists available docs if no argument given. |
| `/rig-doc-list` | Show the docs index (`<repo>/docs/INDEX.md`) without loading full doc files. |

## Debugging

| Command | What it does |
|---|---|
| `/rig-debug` | Structured diagnosis. Hypothesis → reproduce → isolate → fix → log in `ERRORS.md`. No code touched until the bug is reproduced. |
| `/rig-review-comments` | Assess PR review comments (fetched with `gh`, pasted, or both) on their merits. Verifies each claim at the PR's pinned head SHA and sorts it into Blockers, Nits or Pushbacks, each with cited evidence or rationale. Read-only: replies, thread resolution, PR edits and follow-up tickets need explicit approval per write. |
| `/rig-review` | Diff-focused review of the current branch. Runs tests + lint (from `test-command:`/`lint-command:` in CLAUDE.md), analyses the diff by category (logic, security, coverage, dependency impact, style), and produces a structured LGTM/HOLD report. Playwright opt-in via `testing: playwright`. |

## Release

| Command | What it does |
|---|---|
| `/rig-pre-release-review` | _(release-cycle projects)_ Full stability review before cutting a release. Covers regressions, test coverage, security, docs accuracy, maintainability, edge cases, and version bump readiness. Outputs a scored report with a SHIP / HOLD recommendation. |

## Project setup

| Command | What it does |
|---|---|
| `/rig-kickoff` | _(new projects only)_ Bootstrap a brand new project from `PROJECT_BRIEF.md`. Run once at project creation. |

## Rig maintenance

| Command | What it does | Key flags |
|---|---|---|
| `/rig-upgrade` | Upgrade The Rig to the latest version. | `--version` (print versions only, no upgrade), `--scope=project\|global\|both`, `--mode=agent\|classic` (skip the mode prompt) |
| `/rig-connector-preflight` | Check declared connector dependencies before a workflow needs them. | — |
| `/rig-propose` | _(opt-in: `--contribute`)_ Propose a change to Rig governance files (hooks, processes, rules, CLAUDE.md). Writes a diff for human review — never applies it directly. | — |
| `/rig-gaps` | _(opt-in: `--contribute`)_ Log and submit workflow friction observed during a task. | `--push` (append to local Rig repo), `--submit` (create GitHub issue) |
| `/rig-skills` | List the Rig-provided skills installed in this project — purpose, source scope (project/global), opt-in status, and per-provider availability — read from the install manifest, not filenames. | — |
| `/rig-help` | This command. | — |

---

## Installer opt-in flags

Some features are not installed by default. Pass these flags to `install.sh` (or `/rig-upgrade`) to enable them:

| Flag | What it installs |
|---|---|
| `--feature-docs` | `/rig-doc-feature`, `/rig-doc-list`, `/rig-feature-context`, `/rig-refresh-feature-doc`, `<repo>/docs/INDEX.md`, and `<repo>/docs/features/` — for projects that maintain end-to-end feature traces |
| `--subagents` | `subagent-start.sh` hook + `SubagentStart` event wiring in `settings.json` — for projects using multi-agent Claude Code workflows |
| `--contribute` | `/rig-gaps` and `/rig-propose` — for developers who maintain The Rig or a fork |

These flags are preserved across upgrades: once a feature is installed, it is auto-detected and retained on future upgrade runs without re-passing the flag.

---

## Permission management

For Claude Code, the project wiring and bundled Claude Code commands provide four permission controls:

| Mechanism | What it does | How to configure |
|---|---|---|
| `permission-request.sh` | Runtime hook — intercepts unapproved tool requests; auto-approves read-only patterns and Markdown notes under `$RIG_DIR/memory`, `tasks`, and `docs` | Installed automatically; edit to add custom auto-approvals |
| `/permissions` | Claude Code built-in — pre-approves or pre-denies specific tool patterns before a session starts | Run `/permissions` in Claude Code |
| `settings.json` `allow`/`deny` | Persistent per-project rules loaded at every session; no prompt for matched patterns | Edit `.claude/settings.json` directly |
| `/fewer-permission-prompts` | Claude Code bundled skill (Claude only) — scans transcripts for frequent patterns and bulk-adds them to `settings.json` `allow` | Run in Claude Code; this slash skill is unavailable in Codex |

**Baseline deny patterns** (shipped in `settings.json`): `rm -rf *`, `git push --force*`, `git push -f*`. Add project-specific shell-command patterns to the `deny` array as needed.

---

## Notes

- This table is maintained manually; update it when a new command is added or flags change
- For a complete provider-aware skill inventory (which Rig skills are installed, with scope and per-provider availability), run `/rig-skills` (Codex `$rig-skills`)
- For full command details, read the relevant `.claude/commands/[name].md` file
- For Rig storage, identity, and manifest terms, see the [glossary](https://github.com/laudtetteh/the-rig/blob/main/docs/glossary.md)

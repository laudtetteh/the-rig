# Command: /rig-help

Print a reference table of all Rig slash commands, followed by the CLI verbs that are
run directly, with descriptions and key flags. Every CLI verb is also reachable
through `/rig-cli <verb> [args...]`, the universal passthrough.

## Usage

```
/rig-help
```

No arguments. Output the tables below directly — do not read individual command files to build them.

---

## Task management

| Command | What it does |
|---|---|
| `/rig-task` | Start a new unit of work. Runs the intake wizard: goal, area, constraints, issue number, operating mode (autonomy / check-ins / risk). Creates a task file in `$RIG_DIR/tasks/`. |
| `/rig-execute` | Work through the task backlog. Surveys ready tasks, proposes an execution order, and drives them to completion in the configured autonomy mode. Accepts an optional `[task-slug]` to run one specific task. Surfaces the operating mode wizard if `## Operating mode` is absent from the task file. |
| `/rig-ship` | Commit and close a task. Sequential hard gate: task ID → issue → labels → branch → pre-commit cleanup → verification evidence and diff-scope gate → checklist → dependency impact → testing pause → commit message → commit → post-housekeeping → PR → final merge-boundary metadata review → merge verification when authorized. |
| `/rig-verify` | Generate verification evidence. Derives the change set from git, runs the declared test and lint commands, records exit codes, risk tier, review budget, skipped checks, and the task's declared scope, then writes `$RIG_DIR/memory/verification-evidence.json` plus a pasteable block. Refuses `Verified: yes` on bypassed git hooks, a failed or skipped required check, or out-of-scope changes without an explicit override. |
| `/rig-sprint` | Audit, plan, resume, and coordinate a batch of tasks. Select task slugs, issue refs, or `--all`, and choose `audit-only`, `plan-only`, `repair-and-plan`, or `resume` mode. Use `/rig-execute` to execute an individual task. |
| `/rig-lanes` | Operate a durable multi-lane board: keep 4–6 disjoint lanes active, refill a lane as soon as it frees, run one `/rig-watch-ci` watcher over every open PR, and drive each lane through review to merge. Use `--dry-run` to print the plan without writing the board. Requires `gh`. |

## Session management

| Command | What it does |
|---|---|
| `/rig-session-end` | End a session. Writes `CONTEXT_SNAPSHOT.md`, expands `PROGRESS.md` stubs, captures in-flight task state, names the session. Use `/rig-session-end --checkpoint` to save memory and handoffs while the exact session remains active; a later ordinary wrap still finalizes. |
| `/rig-next` | Read-only current-session status, unresolved decisions, pending PR approvals, repository next actions, and one recommendation. |
| `/rig-handoff` | Reviews unfinished work and prepares a chat-only handoff. Asks separately before tracker writes, `/rig-post-merge`, or `/rig-session-end`. |
| `/rig-audit-claims` | Audits current-session work, or the full Rig surface with `--full`; reproduces claims and reports verified fixes. |
| `/rig-loose-ends` | Post-work omission audit. Verifies this session's claims, then checks tracker, task-file, repo, worktree, related-project, and unfiled-work state. Read-only until an approved filing step; distinct from `/rig-self-feedback` (workflow friction) and `/rig-audit-claims` (are claimed fixes real). |
| `/rig-post-merge` | Post-merge housekeeping. Fetches the base branch and verifies each exact merge SHA before logging the PR to `PROGRESS.md`, moving the task file to done, refreshing `CONTEXT_SNAPSHOT.md`, checking feature doc freshness, and surfacing what's next. A clean base checkout is fast-forwarded only when tracked housekeeping needs it. |
| `/rig-status` | Project state dashboard: current branch, active tasks, backlog count, recent `PROGRESS.md` entries, pending flags, and a one-line health verdict. Add `--health` for the full installation health check (hooks, memory, settings, flags). Read-only. Use Claude Code's built-in `/status` for version, model and account details. |
| `/rig-session-name` | Suggest or set the current session name through the shared exact-session generator; callable at any time without triggering a full cycle. |
| `/rig-sessions` | List, search, archive, restore, and check this project's Rig session records. Read-only by default (`--search`, `--stale`, `--doctor`); `--archive`, `--restore`, `--legacy`, and `--repair` preview first and write only on a confirmed content-bound token. Index queries pass `--project current` so another project's bad records cannot make them exit 2; `--all` opts into the machine-wide index. Distinct from `/rig-session-name`, which names the *current* session. |
| `/rig-session-retention` | Inspect provider session-retention capabilities, configure Claude Code user-level `cleanupPeriodDays` / `desktopSessionCleanupPeriodDays`, and preview/confirm archive, restore, or explicit delete for Codex and OpenCode sessions through native CLI/API surfaces. Claude is config-only; Codex/OpenCode have no documented retention policy; OpenCode is project-tier only; no provider transcript or SQLite database is read. |

## Rig tips

One-line workflow suggestions delivered at session start by the Claude Code and
Codex hooks, and at the first model request of an OpenCode user session by the
project `rig-lifecycle` adapter — at most one per session per process, with
subagent sessions skipped. Invocations use the active provider's form: `/rig-x`
in Claude Code and OpenCode, `$rig-x` in Codex. Each tip fires on specific local
evidence and stays quiet when its command is not installed or was already
invoked. The full catalog and the per-command coverage matrix are in
`<repo>/docs/rig-tips.md`.

List or request them directly. The script resolves the repository and `$RIG_DIR`
itself, including external and stealth layouts:

```bash
bash "$RIG_DIR/contextual-tips.sh" --list
bash "$RIG_DIR/contextual-tips.sh" --show debug-errors
bash "$RIG_DIR/contextual-tips.sh" --mark debug-errors
bash "$RIG_DIR/contextual-tips.sh" --reset debug-errors
bash "$RIG_DIR/contextual-tips.sh" --reset
```

`--list` prints `id`, category, priority, state, and the rendered copy. Listing,
`--show`, and `--mark` never select a tip; `--reset` clears one tip's sentinel
or all of them. To disable tips for this project, create
`$RIG_DIR/memory/.rig-tips-disabled`; delete it to re-enable.

## CLI access

| Command | What it does |
|---|---|
| `/rig-cli` | Universal passthrough to the project CLI, invoked as `/rig-cli <verb> [args...]`. Reaches every runnable verb the CLI advertises (the `codex` and `claude` launchers are printed, not run), forwards every argument and flag verbatim, accepts `-- <raw args>`, and delegates `--help` to the CLI instead of re-documenting flags. Use it for any verb without a curated command. |
| `/rig-self-doctor` | Run the installation diagnosis; `--fix --check worktree_bootstrap\|codex_skill_parity` previews one allowlisted repair and applies it only after `--confirm` (no default check). Distinct from `/rig-status --health`, which is the dashboard's health mode. |
| `/rig-worktree` | Restore the stealth artifacts a linked worktree is missing. Text output only — this verb has no JSON mode. |
| `/rig-memory-check` | `memory validate` by default, or `memory repair-markers` with `--repair`. Snapshots and workflow locks stay reachable through `/rig-cli`. |
| `/rig-self-task-status` | Classify the task lifecycle as installed, omitted, or uncertain from the install manifest. Distinct from `/rig-task`, the intake wizard. |
| `/rig-self-version` | Print this project's installed Rig version. Distinct from `/rig-self-upgrade --version`, which compares both layers and the latest release. |

Each curated command accepts `-- <raw args>` and forwards the remainder to the
underlying verb. Anything they do not cover is still reachable through `/rig-cli`.

### Provider-native aids for concurrent conversations

These controls help you distinguish or find provider conversations. Color and provider titles do not directly name or clear Rig records. For Claude Code and Codex with an installed lifecycle adapter, resuming a conversation can trigger Rig hooks that bind or create a session anchor; `/rig-session-name`, `/rig-session-end`, and `/rig-post-merge` can then manage that record. OpenCode project delivery binds a native `ses_` session through its adapter and resolves it from `OPENCODE_SESSION_ID`, so the same commands manage the record when `bin/rig session current --json` returns an exact active session. OpenCode observes the durable end and compaction events but does not inject context at them or enforce a commit policy.

| Provider | When useful | Native control |
|---|---|---|
| Claude Code | Several terminal conversations look alike | `/color blue` changes this conversation's prompt-bar color; `/rename <label>` changes its provider title. |
| Codex CLI | Return to a saved conversation | `codex resume` opens the picker, `codex resume --all` includes other working directories, and `codex resume --last` skips the picker. |

Check the installed CLI's help if a native control is unavailable. See the [Claude Code command reference](https://code.claude.com/docs/en/commands) and [Codex CLI guide](https://learn.chatgpt.com/docs/codex/cli).

## Research and documentation

| Command | What it does |
|---|---|
| `/rig-explore <topic>` | Research how a feature or system was built. Sweeps internal memory (`DECISIONS.md`, `ERRORS.md`, `PROGRESS.md`), then PR history, commit messages, and live code; synthesizes a timeline and current state. `--depth shallow` for a quick pass, `--depth full` for exhaustive research. |
| `/rig-doc-write <name>` | Write a new feature doc. Checks for an existing doc first, then researches and writes to `<repo>/docs/features/[name].md`. Prompts for a name if omitted. |
| `/rig-doc-refresh <name>` | Update an existing feature doc after a PR changes its logic. Accepts a feature name or doc path; prompts if omitted. |
| `/rig-doc-load <name>` | Load an existing feature doc into context before touching related code. Lists available docs if no argument given. |
| `/rig-doc-list` | Show the docs index (`<repo>/docs/INDEX.md`) without loading full doc files. |

## Debugging

| Command | What it does |
|---|---|
| `/rig-debug` | Structured diagnosis. Hypothesis → reproduce → isolate → fix → log in `ERRORS.md`. No code touched until the bug is reproduced. |
| `/rig-capture` | Run one command once with its complete output saved under `$RIG_DIR/memory/captures/` (gitignored), showing only a bounded summary: exit status, line and byte counts, first and last 40 lines, up to 40 failure lines, and the log path. An explicit entry point, not an interceptor: it bounds only the command it runs and exits with that command's status. |
| `/rig-review-diff` | Diff-focused review of the current branch. Runs focused tests + lint (from `test-command:`/`lint-command:` in CLAUDE.md), analyses the diff by category (logic, security, coverage, dependency impact, documentation currency, style), reproduces findings before calling them blocking, and ends with an evidence block. `--delta <sha>` re-reviews a moved head; `--dispatch`/`--collect` split and merge independent reviews. Never runs the project's full local suite. Playwright opt-in via `testing: playwright`. |
| `/rig-watch-ci` | Hold a review obligation open for the PRs it watches. With no flags it runs one persistent watcher over every open PR, re-reading the queue each cycle: one `gh pr list` plus one REST check-runs read per PR, an adaptive 120 s pending / 300 s terminal cadence, and a current-state table plus append-only change log under `$RIG_DIR/memory/.rig-watch/`. A failed check is reported, not an exit; `--pr`, `--current`, `--exclude-drafts`, and `--label` narrow the queue; `--once` restores the scripted exit contract. The tail records the obligation in the owning task file, re-reviews a head that moved after review, and merges only when the reviewed commit is the shipping commit and two independent reviews exist. With `--board`, classifies every open PR and can merge only an explicitly ordered, green, independently reviewed head; `--once` is read-only. The harness tick is optional; the poller is the portable core. |
| `/rig-redteam` | Adversarial audit in three phases: an adversary writes numbered claims with reproducers, a blind corroborator reproduces each from the reproducer alone, and only CONFIRMED claims are filed. FALSE claims go into a "checked, not a problem" appendix. Distinct from `/rig-review-diff` (balanced diff review), `/rig-audit-claims` (are claims true), and `/rig-loose-ends` (what was forgotten). |
| `/rig-review-pr-comments` | Assess PR review comments (fetched with `gh`, pasted, or both) on their merits. Verifies each claim at the PR's pinned head SHA and sorts it into Blockers, Nits or Pushbacks, each with cited evidence or rationale. Read-only: replies, thread resolution, PR edits and follow-up tickets need explicit approval per write. |

## Release

| Command | What it does |
|---|---|
| `/rig-review-release` | _(release-cycle projects)_ Full stability review before cutting a release. Covers regressions, test coverage, security, docs accuracy, maintainability, edge cases, and version bump readiness. Outputs a scored report with a SHIP / HOLD recommendation. |

## Project setup

| Command | What it does |
|---|---|
| `/rig-kickoff` | _(new projects only)_ Bootstrap a brand new project from `PROJECT_BRIEF.md`. Run once at project creation. |

## Rig maintenance

| Command | What it does | Key flags |
|---|---|---|
| `/rig-self-upgrade` | Upgrade The Rig to the latest version. | `--version` (print versions only, no upgrade), `--scope=project\|global\|both`, `--mode=agent\|classic` (skip the mode prompt) |
| `/rig-connector-check` | Check declared connector dependencies before a workflow needs them. | — |
| `/rig-self-improve` | _(opt-in: `--contribute`)_ Propose a change to Rig governance files (hooks, processes, rules, CLAUDE.md). Writes a diff for human review; after approval generates a temporary single-use human-run apply script with a verified backup and source/backup digests — the agent never executes it and never edits a protected path directly. | — |
| `/rig-self-feedback` | _(opt-in: `--contribute`)_ Log and submit workflow friction observed during a task. | `--push` (append to local Rig repo), `--submit` (create GitHub issue) |
| `/rig-skills` | List the Rig-provided skills installed in this project — purpose, source scope (project/global), opt-in status, and per-provider availability — read from the install manifest, not filenames. | — |
| `/rig-vibe` | Show or switch The Rig's machine-wide narration voice: one short `Rig voice:` line is injected at session start when the state is neither the shipped Avery/`normal` default nor `neutral`. The voice changes narration only; errors, gates, CLI/JSON, commits, PRs, and tickets stay plain. The canonical CLI also installs at the Claude and Codex bin roots. | `list`, `set <name> [--intensity low\|normal]`, `preview <name>`, `intensity low\|normal`, `off`, `reset`, `--json` |
| `/rig-learn` | Sweep this session (or one named `ERRORS.md`/`RIG_GAPS.md` entry) for corrections, repeated preferences, decisions, and repeated choices; propose one atomic change per finding to the narrowest skill, rule, or command, with the evidence quoted and approval per change. Each proposal names its enforcement tier (canonical read, mechanical check, or rejected; reading-only is called the weak tier), checks for contradiction or near-duplicate before adding (reconciliation/merge, never a third version; a cross-file contradiction is draft-only), and refuses transient targets such as `CONTEXT_SNAPSHOT.md`, `ERRORS.md`, and `RIG_GAPS.md`. Protected and shared targets are draft-only: the command emits a human-applicable patch and never writes them, and it resolves symlinks so a link cannot redirect a write into a governed file. Validate before reporting success, restore a failed target, and require per-rule provenance by default (approving date, tier, and quoted evidence; `--allow-missing-provenance` is the explicit exception). | `--skill <name>` (one skill), `--rules` (rule files only), `--project` (no global targets), `--since <turn>`, `--dry-run` |
| `/rig-help` | This command. | — |

---

## CLI commands (run directly)

`bin/rig` is the project-local dispatcher. **Every runnable verb below — and every
runnable verb `rig --help` lists — is reachable through `/rig-cli <verb> [args...]`**,
which forwards arguments and flags verbatim. The `codex` and `claude` launchers are
the exception: `/rig-cli` prints them rather than running them. Rows that say "also" name the curated
front end for that verb; each accepts `-- <raw args>` and forwards the
remainder to the underlying verb.

Resolve `REPO=$(git rev-parse --show-toplevel)` first and never call a global `rig`;
`"$REPO/bin/rig" <verb> --json` is the scriptable form.

| Command | What it does |
|---|---|
| `rig doctor` | Diagnose the installation. Read-only; also `/rig-self-doctor`, and `/rig-status --health` renders the full report. |
| `rig doctor fix` | Preview or apply one allowlisted repair: `--check worktree_bootstrap\|codex_skill_parity`, then `--confirm`. Also `/rig-self-doctor --fix`. |
| `rig connector preflight` | Check declared connector dependencies before a workflow needs them. Wrapped by `/rig-connector-check`. |
| `rig worktree bootstrap` | Restore missing stealth artifacts in a linked worktree. Also `/rig-worktree`; `/rig-self-upgrade` runs it when needed. No `--json`. |
| `rig session list` | Redacted public summaries of this project's session records. Wrapped by `/rig-sessions`. |
| `rig session index` | Search records across configured project roots and external project directories; reports coverage and ambiguity and never scans transcripts. `--search TEXT`, `--stale`, `--older-than DAYS` (needs `--stale`), `--project current\|PROJECT` (scopes both rows and exit status), `--root PROJECT`, `--provider`, `--state`, `--sort`. Machine-wide it exits 2 when any scanned scope has bad records, even though the query completed; `--project current` confines that status to this project. Wrapped by `/rig-sessions --search`, `--stale`, and `--all`. |
| `rig session archive` | Preview stale anchors by `--anchor`, apply by repeating the preview plus `--confirm TOKEN` (the token is bound to `--older-than` and `--acknowledge-active`), or `--list` an archive, `--restore ARCHIVE_ID` (preview, then `--confirm TOKEN`), or `--recover ARCHIVE_ID`. Wrapped by `/rig-sessions --archive` and `--restore`. |
| `rig session reconcile` | Consume `$RIG_DIR/memory/opencode-observations.jsonl`. A durable `session.deleted` marks exactly the matching bound active record inactive with evidence; idempotent, and an unknown native ID is ignored. The OpenCode observer runs it after appending an end. |
| `rig session reap` | List active records with no live native session (`--older-than DAYS --dry-run`) and, with `--acknowledge`, mark them inactive with evidence. Never deletes; never touches an alive PID, a native ID this process reports, or the current session. |
| `rig session doctor` | Session-record integrity and privacy check. Wrapped by `/rig-sessions --doctor`. |
| `rig session legacy` | Preview, quarantine, or restore one historical flat record. Requires `--file NAME`; `--confirm TOKEN` quarantines and `--restore TOKEN` restores the preview the CLI printed. Wrapped by `/rig-sessions --legacy`. |
| `rig session repair` | Preview or confirm an explicit orphan repair. Requires `--anchor`, `--agent claude\|codex`, and `--native-session-id`; applying also requires `--confirm TOKEN --reason REASON`. Wrapped by `/rig-sessions --repair`. |
| `rig sprint` | `audit\|plan\|status` over a durable sprint, reachable as `/rig-cli sprint ...`. The planning workflow is `/rig-sprint`; this verb is durable sprint state, not the workflow. |
| `rig task inventory` | Classify installed, omitted, or uncertain task lifecycle from the install manifest. Also `/rig-self-task-status`; distinct from `/rig-task`, the intake wizard. |
| `rig pr review-metadata` | Read-only final merge-boundary review of a PR's title, body, labels, and closing links. `/rig-ship` runs it; reachable by hand as `/rig-cli pr review-metadata ...`. |
| `rig memory validate` | Validate Rig memory files. Also `/rig-memory-check`. |
| `rig memory repair-markers` | Reposition unambiguous Rig memory markers. Also `/rig-memory-check --repair`. |
| `rig version` | Print the installed Rig version. Also `/rig-self-version`. |
| `rig uninstall` | Plan a clean uninstall from the recorded pre-install baseline and the install manifest: remove, restore, leave in place, or refuse. `--dry-run` is the default and writes nothing; `--layer project\|global:claude\|global:codex\|all`, `--keep-data`, `--json`. Pass `--confirm <plan_sha256>` from a fresh dry run to apply that exact plan quarantine-first (#1075). |

### Internal and hook verbs

These are called by hooks, other commands, and generators, or are provider plumbing.
They are not part of the human-facing surface, but each remains reachable through
`/rig-cli` for a human debugging a session: `rig session resolve`, `rig session
current`, `rig session bind`, `rig session retrofit`, `rig session obligation`,
`rig session decision`, `rig session-name set`, `rig memory append-gap`, `rig memory
append-progress`, `rig memory write-snapshot`, `rig memory restore-snapshot`,
`rig memory workflow-lock`, `rig upgrade rollback`.

The launchers are not in the table because they cannot run through a skill:
`/rig-cli codex` and `/rig-cli claude` print the resolved launcher command
(`rig codex` or `rig claude`) for the user to run, because a skill cannot start
the session it runs inside.

The one judgement call: `memory validate` and `memory repair-markers` are listed above
because they are safe to run by hand during recovery and `/rig-memory-check` curates them.

---

## Installer opt-in flags

Some features are not installed by default. Pass these flags to `install.sh` (or `/rig-self-upgrade`) to enable them:

| Flag | What it installs |
|---|---|
| `--feature-docs` | `/rig-doc-write`, `/rig-doc-list`, `/rig-doc-load`, `/rig-doc-refresh`, `<repo>/docs/INDEX.md`, and `<repo>/docs/features/` — for projects that maintain end-to-end feature traces |
| `--subagents` | `subagent-start.sh` hook + `SubagentStart` event wiring in `settings.json` — for projects using multi-agent Claude Code workflows |
| `--contribute` | `/rig-self-feedback` and `/rig-self-improve` — for developers who maintain The Rig or a fork |
| `--review-policy` | Seeds a root `REVIEW.md` review-policy template (opt-in, user-owned, seed-once): creates only when absent, never overwrites or updates an existing file under any strategy, and records the seeded copy as user-owned. Stealth mode excludes a seeded copy from git; external and repo layouts leave it visible for commit. Claude Code reads root `REVIEW.md` natively; Rig review commands read it from the pinned base commit for every provider |

These flags are preserved across upgrades: once a feature is installed, it is auto-detected and retained on future upgrade runs without re-passing the flag. A pre-existing root `REVIEW.md` is preserved untouched under every strategy, and a seeded copy is retained as user-owned on future upgrades.

---

## Permission management

For Claude Code, the project wiring and bundled Claude Code commands provide four permission controls:

| Mechanism | What it does | How to configure |
|---|---|---|
| `permission-request.sh` | Runtime hook — intercepts unapproved tool requests; auto-approves read-only patterns and, with `auto-approve-md: on`, safe Markdown notes under `$RIG_DIR/memory`, `tasks`, and `docs` | Installed automatically; set `auto-approve-md: on` in `CLAUDE.md` to opt in to note approval |
| `/permissions` | Claude Code built-in — pre-approves or pre-denies specific tool patterns before a session starts | Run `/permissions` in Claude Code |
| `settings.json` `allow`/`deny` | Persistent per-project rules loaded at every session; no prompt for matched patterns | Edit `.claude/settings.json` directly |
| `/fewer-permission-prompts` | Claude Code bundled skill (Claude only) — scans transcripts for frequent patterns and bulk-adds them to `settings.json` `allow` | Run in Claude Code; this slash skill is unavailable in Codex |

**Baseline deny patterns** (shipped in `settings.json`): `rm -rf *`, `git push --force*`, `git push -f*`. Add project-specific shell-command patterns to the `deny` array as needed.

---

## Notes

- These tables are maintained manually; update them when a command is added or flags change
- Slash-command tables list only `/rig-*` entries; `bin/rig` verbs belong in the CLI
  section above, and internal or hook-only verbs are named there rather than presented
  as invocations. Every CLI verb is reachable through `/rig-cli`, so a missing curated
  row is a convenience gap, never a capability loss
- For a complete provider-aware skill inventory (which Rig skills are installed, with scope and per-provider availability), run `/rig-skills` (Codex `$rig-skills`)
- For full command details, read the relevant `.claude/commands/[name].md` file
- For Rig storage, identity, and manifest terms, see the [glossary](https://github.com/[UPSTREAM_REPO]/blob/main/docs/glossary.md)

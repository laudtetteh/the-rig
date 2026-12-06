<!--
  Project brain — the Claude-native compatibility source for a project that may
  run Claude Code, Codex, or OpenCode.

  This is the Claude-native compatibility source for a project that may run Claude Code, Codex, or OpenCode. Shared `.rig` rules apply to every provider — Claude Code, Codex, and OpenCode; Codex uses its configured context/skill adapter and OpenCode loads this file by default, and neither implies Claude-only execution.
  Claude Code loads this file natively. Codex loads it through The Rig's configured project-instruction fallback unless a native `AGENTS.override.md` or `AGENTS.md` takes precedence. OpenCode loads it by default when no `AGENTS.md` takes precedence.
  Fill in every [PLACEHOLDER]. Delete sections that don't apply.
  Keep it lean — only things specific to this project belong here.
  Claude Code's global rules live in `~/.claude/CLAUDE.md` (that layer is Claude Code only); Codex uses its supported global instructions and generated personal skills, and OpenCode has no Rig global layer.

  Everything in a block-level HTML comment like this one is stripped before
  injection (#799). Directives, tables, and fenced settings blocks stay live.
-->

# [Project Name] — project brain

---

## What this project is

[One paragraph: what it does, who it's for, and why it exists.]

---

## Stack

| Layer | Technology |
|---|---|
| Backend | [e.g. FastAPI / Python 3.12, port 8000] |
| Frontend | [e.g. Next.js / Node 20, port 3001] |
| Database | [e.g. PostgreSQL, Redis] |
| Auth | [e.g. JWT — invite-based, or OAuth via ...] |
| Infra | [e.g. Docker + Docker Compose locally; GitHub Actions CI] |
| Testing | [e.g. pytest + Vitest, or TBD] |

---

## Repo structure

```
[project-name]/
├── .claude/          # Claude Code config (hooks, commands)
├── .agents/skills/   # generated Codex skills from canonical commands
├── .codex/           # Codex config and hook adapter
├── .github/          # PR and issue templates
├── .husky/           # Git hooks
├── [backend/]        # Backend application
├── [frontend/]       # Frontend application
├── <repo>/.rig/      # The Rig system files when stored in the repository
│   ├── memory/       # PROGRESS.md, ERRORS.md, CONTEXT_SNAPSHOT.md (gitignored)
│   ├── processes/    # Agent workflow files
│   ├── rules/        # Coding standards, git conventions, security, verification
│   └── tasks/        # active/, backlog/, done/
├── <repo>/docs/
│   ├── INDEX.md      # Canonical docs index (`<repo>/docs/INDEX.md`); one row per docs file
│   ├── architecture/ # System design, runtime flow, integration notes
│   ├── decisions/    # Decision records and tradeoff notes
│   ├── troubleshooting/ # Symptoms, causes, and fixes
│   └── features/     # Feature docs (README.md index + one .md per feature)
├── CLAUDE.md         # This file
└── README.md
```

---

## Project context for task mode

<!--
  The `rig-task` command reads this section to orient itself when working on an existing project.
  Fill in everything that applies. Delete lines that don't.
-->

- **Entry points**: [e.g. "Backend starts in `backend/app/main.py`. Frontend starts in `frontend/src/app/page.tsx`."]
- **Key services/modules**: [e.g. "Auth lives in `services/auth.py`. All LLM calls go through `services/llm.py`."]
- **Data layer**: [e.g. "PostgreSQL via SQLAlchemy. Migrations in `alembic/versions/`. Never run raw SQL."]
- **Environment setup**: [e.g. "Copy `.env.example` → `.env`. Run `docker compose up` to start everything."]
- **Test command**: [e.g. "`pytest backend/` for Python, `npm test` for frontend."]
- **Common gotchas**: [e.g. "Frontend runs on port 3001, not 3000. The Docker volume for Postgres is named — don't delete it."]
- **Off-limits at all times**: [e.g. "`data/approved/` is read-only. Never modify `.husky/`."]

---

## Key conventions

### Path roots

Name the root in every path in project guidance. Use `$RIG_DIR/...` for Rig-managed
state; resolve `$RIG_DIR` from `<repo>/.rigpath`, falling back to `<repo>/.rig`.
Use `<repo>/...` for files in the project repository. Use `<repo>/.rig/...` only
when explicitly describing the in-repository layout.

Current, explicitly approved project operating rules and preferences live in
`$RIG_DIR/memory/PROJECT_CONVENTIONS.md`. Read it at the start of every session.
Never add, remove, or materially change a convention without explicit user
approval, and do not infer preferences from observed behavior or one-off requests.

---

## Base branch

The repository's main integration branch. All PRs target this branch.
The `rig-post-merge` and `rig-ship` commands, and related workflows, read this field.

```
base-branch: [BASE_BRANCH]
```

## Claude managed worktree writes

Claude Code can run a session inside a linked checkout under
`.claude/worktrees/<session>/`. Writes stay in that session's checkout by default.
Writes from another checkout into a managed worktree are blocked. Set the option
below only if you need the legacy behavior that redirects those writes to the
primary checkout:

```
worktree-writes: in-place
```

| Value | Behaviour |
|---|---|
| `in-place` | Keep writes inside the checkout where the session runs. Default. |
| `primary` | Redirect writes aimed at managed worktrees to the primary checkout. |

---

## Git workflow convention

<!--
  Controls how the `rig-post-merge` command handles housekeeping commits (PROGRESS.md updates,
  task file moves) that were not included in the PR itself.
-->

```
housekeeping: direct-push
```

| Value | Behaviour |
|---|---|
| `direct-push` | Commits and pushes directly to `[BASE_BRANCH]`. No branch, no PR. Default for solo projects. **Scope:** `chore(memory)`, `chore(release)`, `chore(post-merge)`, `docs(...)` only. Code-change types (`feat`, `fix`, `refactor`, `test`, `perf`, `devops`) are blocked even with this setting — they must go through a PR. |
| `pr-required` | Creates a short-lived `chore/post-merge-[N]` branch and opens a PR. Use when your team requires PRs for all changes. |

Change this value to match your project's branching convention.

**Upgrade commits are not covered by this setting.** When the `rig-upgrade` command modifies
more than 3 files (hooks, commands, process files), use a `chore/rig-upgrade-vX.Y.Z`
branch and PR regardless of this value. `housekeeping: direct-push` applies to
memory and post-merge commits only — not to Rig upgrades.

---

## Project settings

<!--
  These fields are read by Claude commands, Codex skills, and shared workflow files. Set them once and every
  future session inherits them — no need to re-state preferences in chat.
-->

```
commit-types: feat,fix,chore,refactor,docs,test,perf,devops,style
branch-prefixes: feat/,fix/,chore/,refactor/,docs/,devops/
commit-subject-max-length: 72
issue-tracking: github
task-intake: required   # required | suggest | off
progress-keep: 20   # positive int | off
errors-keep: 30     # positive int | off
git-remote: origin
```

`commit-types`, `branch-prefixes`, and `commit-subject-max-length` are also
enforced by the commit hook. They are read through the shared
`python3 bin/rig-config get CLAUDE.md KEY` helper. Keep comma-separated lists
without spaces. Existing projects that lack these settings keep their current
hook behavior until an owner adds the settings; upgrading preserves their
user-owned `CLAUDE.md`.

`git-remote:` names the remote used for base fetches, base-branch detection,
and read-only comparisons such as `$REMOTE/$BASE`. It defaults to `origin` when
the line is absent. Branch pushes keep the branch's own upstream, so a fork can
fetch its base from `upstream` while pushing a feature branch to `origin`.

| Value | Behaviour |
|---|---|
| A git remote name | That remote is fetched, its `HEAD` can supply the default base branch, and `$REMOTE/$BASE` is the comparison ref. Default: `origin`. |
| *(absent)* | `origin` is used, preserving existing projects. |

`issue-tracking:` selects the issue tracker:

| Value | Behaviour |
|---|---|
| `github` | GitHub issues required. The `rig-task` command blocks until an issue number is provided (or drafts one and files it after exact approval when `issue-creator: agent`). Ref format: `[#N]`. `gh` CLI used for all PR/issue operations. |
| Any other tracker name | User provides an existing reference. Commits use `[reference]`. Optional `issue-ref-pattern:` validates the reference; without it, any nonempty bracketed reference is accepted. The agent does not create tickets in that tracker. |
| `none` | No issue tracker. Issue requirement is skipped in the `rig-task` and `rig-ship` commands, and in commit messages. Use for personal projects or prototypes. |

`linear`, `trello`, and `gus` remain built-in reference presets for existing
projects: `ENG-123`, `trello:CARD-ID`, and `W-1234567` respectively. Any
tracker can override the preset with `issue-ref-pattern:` and
`issue-ref-example:`. The pattern is an extended regular expression matched
against the complete reference without brackets; the example appears in
instructions and error messages. Replace the existing `issue-tracking:` line
and uncomment the optional keys if you use this example:

```
# issue-tracking: jira
# issue-ref-pattern: '[A-Z]+-[0-9]+'
# issue-ref-example: APP-123
```

```
issue-creator: user
```

| Value | Behaviour |
|---|---|
| `user` | (Default) Agent blocks and waits for the user to provide a ticket number before starting any task. |
| `agent` | Agent drafts the GitHub issue, shows its exact title, body, labels, and target repository, and files it only after the user approves that individual write. It proceeds after the issue number exists. **Only applies when `issue-tracking: github`.** For all other trackers, `user` behavior is always used regardless of this setting. |

```
secret-scanner: gitleaks
```

| Value | Behaviour |
|---|---|
| `gitleaks` | (Default) `gitleaks --staged` runs on every commit when `gitleaks` is installed; without it, `.husky/pre-commit` warns and continues. A missing or unrecognized value also runs gitleaks. |
| `none` | `.husky/pre-commit` skips secret scanning. |

```
commit-cleanup: yes
```

| Value | Behaviour |
|---|---|
| `yes` | (Default; also used when the line is missing) `commit-msg` removes known tool footers before the commit. If a client adds one later, `post-commit` warns; `RIG_POST_COMMIT_AUTO_AMEND=1` permits amendment of ordinary unsigned commits. Signed and replayed commits keep late footers for manual cleanup. |
| `no` | Footers are kept: `commit-msg` skips footer removal and `post-commit` skips the late-footer check. Commit approval, base-branch and message checks still run. Do not delete the hooks; that disables those checks too. |

`pr-labels:` (`on`/`off`; absent requires `type:`/`area:` labels) governs ship, post-merge, and `pr review-metadata` label actions.

`pr-host:` selects who opens the pull request. It defaults to `github` when the
line is absent.

```
pr-host: github
```

| Value | Behaviour |
|---|---|
| `github` | The ship workflow and `SHIP_WORKFLOW.md` use the `gh` CLI for the PR existence check, metadata, labels, creation, review, and merge. Default. |
| `none` | No `gh pr` call is made. The ship flow stops after pushing the branch and prints the branch, pushed range, base branch, and a manual PR checklist. Pair it with a non-GitHub tracker and `install.sh --no-github-templates`. |

<!--
  Transcript pruning is unavailable: no provider exposes a provably
  project-owned transcript location, so there is no retention setting to
  configure. Claude project directory names can collide and Codex has no
  documented project-scoped session directory; the wrap workflow always skips
  pruning rather than risk deleting another project's transcripts.
-->

```
rig-gaps-push-target:
```

<!--
  Optional setting for maintainers of The Rig or a fork. Set an absolute path to that
  checkout's `RIG_GAPS.md`. When set, the `rig-gaps --push` command appends unsubmitted gap
  entries directly to that file instead of requiring manual copy-paste.

  Example: `rig-gaps-push-target: /Users/you/.rig/projects/<project>/memory/RIG_GAPS.md`

  Leave blank (or omit the line) when you do not maintain a Rig source checkout.
-->

```
# test-command: bats tests/test_<scope>.bats
```

<!-- Optional. Command to run the project's test suite. Read by the `rig-review` command to validate changes before reviewing the diff. Set this once and every future `rig-review` run uses it automatically. -->

```
# lint-command: bash -n install.sh
```

<!-- Optional. Command to run the linter or syntax checker. Read by the `rig-review` command alongside `test-command`. -->

```
# testing: playwright
```

<!-- Optional. If set to `playwright`, the `rig-review` command runs `npx playwright test` as an additional validation step and includes the result in the review report. -->

```
# staging-url:
# prod-url:
```

<!-- Optional. Included in the `rig-review` command's reports when set — links review findings to the environment under test. -->

**Contribute mode** — opt-in GitHub issue submission via the `rig-gaps --submit` command:

```bash
# Enable once to allow the rig-gaps --submit command to post public GitHub issues:
REPO=$(git rev-parse --show-toplevel)
RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 1
touch "$RIG_DIR/memory/.rig-contribute-enabled"
```

<!--
  When this sentinel file exists, the `rig-gaps --submit` command can create issues in
  `[UPSTREAM_REPO]` via the `gh` CLI. Each entry is reviewed and confirmed
  individually before submission. Requires `gh auth login` with public repo access.
  The file is gitignored — opt-in is per-machine, not per-repo.
-->

### Task intake

`task-intake:` decides whether a freeform, multi-file request is routed through
`rig-task` before work starts. This is the canonical policy for all providers;
the global core and the workflow rule defer.

| Value | Behaviour |
|---|---|
| `required` | (Default; also used when the key is absent) Offer `rig-task` and wait for the answer before any tool call on a multi-file change. Proceed directly for a one-liner or a single known file verifiable in 5 minutes. With `issue-tracking: github`, no multi-file change starts without a linked issue. |
| `suggest` | Same offer, never wait, never block a tool call. |
| `off` | No intake routing and no pre-tool pause; no issue gate either. |

An unrecognized value fails safe to `required` and `rig doctor` reports it; protected paths and secret scanning stay hook-enforced at every value.

---

## Off-limits — never touch without explicit instruction

- `.husky/` — git hooks are stable; do not modify
- `.claude/worktrees/` — Claude Code-managed checkouts; never write into a different
  worktree. Work in the checkout assigned to the current session.
- `.github/` — issue and PR templates are set; do not modify
- `[any other protected path]` — [reason]

---

## How to run locally

```bash
# Full stack (optional — e.g. `docker compose up` only if the project ships a compose file)
[command]

# Backend only
[command]

# Frontend only
[command]

# Run tests
[command]
```

---

## Context files — load at session start

<!--
  **Hook-enforced:** The `SessionStart` hook automatically injects `CONTEXT_SNAPSHOT.md`
  and any pending flag warnings before the first turn. The instructions below are a
  fallback for sessions where the hook is absent or fails.
-->

When starting a new session, read in this order:

1. `$RIG_DIR/memory/PROJECT_CONVENTIONS.md` — current, explicitly user-approved
   operating rules and preferences. Always load this file; it is not replaced by
   the context snapshot.
2. `$RIG_DIR/memory/CONTEXT_SNAPSHOT.md` — **if this exists, it is sufficient for orientation.
   Stop here unless the task requires deeper history.**
3. `$RIG_DIR/memory/PROGRESS.md` — only if `CONTEXT_SNAPSHOT.md` is absent or more than one
   session old. Load the most recent entries only (last 20 `##` sections).
4. `$RIG_DIR/memory/ERRORS.md` — known pitfalls
5. `$RIG_DIR/memory/DECISIONS.md` — consequential decisions, alternatives, rationale,
   and consequences (skim only)
6. `$RIG_DIR/tasks/active/` — current in-flight task(s)

**After reading context, check for pending housekeeping flags:**

<!--
  The `UserPromptSubmit` hook injects these warnings automatically on every prompt.
  Check manually only if the hook is absent or the session started without one.
-->

- If `$RIG_DIR/memory/.wrap-needed` exists: say exactly —
  > "⚠️ The last session ended without running the `rig-wrap` command. CONTEXT_SNAPSHOT.md may be stale and PROGRESS.md has unexpanded entries. Run the `rig-wrap` command now to capture session state before we start new work — or say 'skip wrap' to proceed anyway."
  Wait for the user's response before continuing.

- If `$RIG_DIR/memory/.post-merge-pending` exists: say exactly —
  > "⚠️ A merge landed since the `rig-post-merge` command was last run. Memory may not reflect the merged state. Run the `rig-post-merge` command now — or say 'skip post-merge' to proceed anyway."
  Wait for the user's response before continuing.

<!--
  **External $RIG_DIR/ note:** if `.rigpath` exists at the project root, all `$RIG_DIR/`
  paths above resolve to the external directory it points to. The installer
  updates these paths automatically when the external tracking option is chosen.
-->

---

## Feature documentation

<!--
  End-to-end traces for business-critical features. Feature docs live in the
  project repository's `<repo>/docs/features/` directory in every tracking mode,
  including stealth and external installs. The `rig-doc-feature`, `rig-feature-context`,
  and `rig-refresh-feature-doc` commands resolve this path from the repository root.
-->

- **Before touching code** that overlaps with a documented feature, run
  the `rig-feature-context` command to load the doc into context
- **After any PR** that changes a documented feature's logic, run
  the `rig-refresh-feature-doc` command to keep the doc current
- **To document a new feature**, run the `rig-doc-feature` command with the feature name immediately
  after researching it — capture the knowledge while it's fresh

<!-- The provider-native import below is relative to `<repo>/CLAUDE.md`: -->

@./docs/features/README.md

---

## Work-mode routing

Use `$RIG_DIR/processes/WORK_MODES.md` as the canonical lifecycle, state,
transition, approval, and resume contract. Route intent to the smallest mode:

- New project with no established backlog: the `rig-kickoff` command (project mode).
- Define or configure one unit of work: the `rig-task` command (task intake).
- Execute one task or a simple ordered queue: the `rig-run` command (task mode).
- Coordinate multiple tasks with conflicts/dependencies: the `rig-sprint` command (sprint mode).

Supported compositions are project -> task, project -> sprint, task -> sprint,
and sprint -> isolated task. A task embedded in a `rig-run` or `rig-sprint` run keeps the
same task card, operating mode, checkpoint, and ship gate. Never treat a mode
transition as execution approval; checkpoint the source artifact and obtain the
receiving mode's required approval.

---

## Project rules

Read and follow each rule file from `$RIG_DIR/rules/`:

- `$RIG_DIR/rules/coding-standards.md`
- `$RIG_DIR/rules/git-conventions.md`
- `$RIG_DIR/rules/security.md`
- `$RIG_DIR/rules/verification.md`

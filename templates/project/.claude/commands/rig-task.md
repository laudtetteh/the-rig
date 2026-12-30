# Command: /rig-task

> **Work-mode adapter:** Follow `$RIG_DIR/processes/WORK_MODES.md` as the canonical
> lifecycle and state contract. This command supplies task-mode intake only;
> execution uses the same task card and requires its own approved launch.

Trigger this command to start any unit of work — a ticket, a feature, a bug fix, a
maintenance task, or a support request. It opens an intake wizard that captures what
you want built *and* how you want the agent to behave while building it.

The wizard output is written into the task file. Every future session that loads that
file will inherit the same operating mode — no need to re-configure.

> **RIG_DIR resolution (stealth mode):** Before creating any task file, resolve where
> `$RIG_DIR/` actually lives. If `.rigpath` exists at the project root, read it — it
> contains the absolute path to the external Rig directory. Set `$RIG_DIR` to that
> value; the steps below use `$RIG_DIR/` for Rig-managed state.
>
> ```bash
> REPO=$(git rev-parse --show-toplevel)
> if [[ -e "$REPO/.rigpath" || -L "$REPO/.rigpath" ]]; then
>   RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 1
> else
>   RIG_DIR="$REPO/.rig"
> fi
> ```

---

## Intake wizard

Work through the three parts in sequence. Do not skip ahead. Do not write any code
until Part 3 is confirmed.

---

### Part 1 — The Order

Ask the user the following. Collect all answers before moving to Part 2.

1. **What's the task?** One sentence — what does done look like?
2. **New or existing project?** If existing, briefly describe the relevant area of
   the codebase (what service, module, or directory will this touch?).
3. **Hard constraints?** Any deadline, off-limits paths, technology restrictions, or
   things that must not change?
4. **Issue/ticket?** Run `python3 bin/rig-tracker-config.py show CLAUDE.md` to read the normalized `tracker`, `pattern`, and `example`; also read `issue-creator:` from `CLAUDE.md`. Stop on a configuration error.
5. **Tests required?** Should this task include tests?
   - **yes** — tests are required before this task can ship
   - **no** — tests are explicitly out of scope (state why, e.g. "pure config change")
   - **optional** — write tests if the logic warrants it; no hard gate
   Record the answer in the task file under `## Testing`. The `/rig-ship` pre-commit step
   reads this field — if `yes`, tests must exist before the commit is allowed.

   - **`issue-tracking: github`** (or field absent — default):
     - Also read `issue-creator:` (default: `user`).
     - **`issue-creator: user`**: A GitHub issue is required. If the user already provided a number (e.g. `#42`), note it and continue. If none exists yet, stop and say exactly:
       > "Every task needs a GitHub issue before we start. Create one now and share the number — I'll wait. It goes in the task file and every commit."
       Do not proceed to Part 2 until a real issue number is provided.
     - **`issue-creator: agent`**: Draft the GitHub issue using the task description from question 1. Resolve the target repository, then show the complete proposed title, body, and labels. **Exact tracker write approval:** ask the user to approve creation of this one issue immediately before the command. The setting and any approval to start or plan the task are not approval to file it. If the user changes the draft, show the revised action and ask again; if they decline, wait for an existing issue number or a later exact approval. After approval, run:
       ```bash
       gh issue create --repo "[owner/repo]" --title "[approved task title]" --body "[approved body]"

       If the project uses GitHub labels, include the applicable `type:` and
       `area:` labels in the exact proposal (`--label "type: [type]" --label
       "area: [area]"`). If labels are not configured or not used, omit them;
       issue labels are not required for trackers that do not support them or
       for `issue-tracking: none`.
       ```
       Note the number, tell the user: "Created issue #[N]. Proceeding." If the user already provided a number, use that instead — skip creation.

   - **Any other tracker name:** Ask for an existing reference. Use the configured `example` when present; `linear`, `trello`, and `gus` have preset examples. Run `python3 bin/rig-tracker-config.py validate-ref CLAUDE.md "REF"` with the supplied reference replacing `REF`; stop on a nonzero exit. Record `**Issue**: REF` in the task file. The agent never creates a ticket in this tracker. If no reference exists, stop and ask the user to create one.

   - **`issue-tracking: none`**: Skip the issue requirement. Note in the task file: `**Issue**: N/A (issue-tracking: none)`. Continue to Part 2 immediately.

After collecting all answers, confirm back:

> "Got it. You want to [restate task in one sentence], working in [area], with
> [constraints or 'no hard constraints']. Issue: [ref]. Tests: [yes/no/optional].
> Let's configure how I'll operate."

---

### Part 2 — How You Want It Cooked

Present the three settings as a menu. The user can pick by number, emoji, or name.
If they skip a setting, default to the middle option.

---

#### Autonomy

How much should the agent decide independently?

| # | Level | Behaviour |
|---|---|---|
| 1 | 🌶 **Low (Guided)** | Propose a plan and wait for step-by-step approval. Pause before every file write. No surprises. |
| 2 | 🌶🌶 **Medium (Supervised)** | Propose a plan, wait for go-ahead, then execute the full plan autonomously. Surface blockers and unexpected findings — but no micro-approvals. |
| 3 | 🌶🌶🌶 **High (Autonomous)** | Execute from plan to ship with minimal interruptions. Only pause for irreversible actions (DB migrations, force pushes, deleting files). |

Default: **2 — Medium (Supervised)**

---

#### Check-ins

How much narration do you want while work is in progress?

| # | Level | Behaviour |
|---|---|---|
| 1 | **Verbose** | Narrate each step. Show what's about to change and why before writing. Explain every non-obvious decision. |
| 2 | **Normal** | Summarize progress at natural milestones: plan approved → implementation done → PR-ready. |
| 3 | **Quiet** | Status line only. Surface blockers and decisions that need input — nothing else. |

Default: **2 — Normal**

---

#### Risk tolerance

How conservatively should the agent treat scope, dependencies, and side effects?

| # | Level | Behaviour |
|---|---|---|
| 1 | **Conservative** | No new dependencies without approval. No refactoring outside the task boundary. No schema changes without explicit sign-off. Flag anything touching > 3 files. |
| 2 | **Balanced** | Use judgment. Flag anything with blast radius > 5 files. Propose rather than decide on architectural choices. |
| 3 | **Aggressive** | Move fast. Make the call on ambiguous decisions. Note what was decided, but don't stop for confirmation unless the action is irreversible. |

Default: **2 — Balanced**

---

### Part 3 — Confirmation

Read back the full order before touching anything:

> "Here's what I'm working on and how I'll operate:
>
> **Task:** [one-sentence goal]
> **Area:** [relevant codebase area or 'new project']
> **Constraints:** [list or 'none']
>
> **Operating mode:**
> - Autonomy: [level name]
> - Check-ins: [level name]
> - Risk: [level name]
>
> [One sentence describing what this combination means in practice — e.g.
> 'I'll execute the full plan after approval and give you progress updates at
> milestones, but I'll flag any change that touches more than 5 files.']
>
> Say **go** to start, or adjust any setting."

Wait for explicit go-ahead before proceeding.

---

## After confirmation

### Branch-name normalization

When the requested branch name differs from the current branch only by letter case,
do not rely on a direct rename. Case-insensitive filesystems can make Git mistake the
current ref for an existing target. Use this helper for any requested rename; it keeps
ordinary rename conflicts visible and uses a temporary ref only for a case-only change.

```bash
# branch-case-rename:start
rename_branch_case_safe() {
  local desired_branch="$1"
  local current_branch current_folded desired_folded slug temp_base temp_branch suffix rename_status

  current_branch=$(git branch --show-current) || return
  if [[ -z "$current_branch" ]]; then
    echo "Cannot rename a detached HEAD." >&2
    return 1
  fi

  current_folded=$(printf '%s' "$current_branch" | LC_ALL=C tr '[:upper:]' '[:lower:]')
  desired_folded=$(printf '%s' "$desired_branch" | LC_ALL=C tr '[:upper:]' '[:lower:]')

  if [[ "$current_branch" != "$desired_branch" && "$current_folded" == "$desired_folded" ]]; then
    slug=$(printf '%s' "$current_branch" | LC_ALL=C tr -c '[:alnum:]._- ' '-' | tr ' ' '-')
    temp_base="tmp/${slug}-rename"
    temp_branch="$temp_base"
    suffix=0
    while git show-ref --verify --quiet "refs/heads/$temp_branch"; do
      suffix=$((suffix + 1))
      temp_branch="${temp_base}-${suffix}"
    done

    git branch -m "$temp_branch" || return
    rename_status=0
    git branch -m "$desired_branch" || rename_status=$?
    if [[ "$rename_status" -ne 0 ]]; then
      if git branch -m "$current_branch"; then
        echo "Rename to '$desired_branch' failed; restored '$current_branch'." >&2
      else
        echo "Rename to '$desired_branch' failed and rollback failed; branch remains '$temp_branch'." >&2
      fi
      return "$rename_status"
    fi
    return 0
  fi

  git branch -m "$desired_branch"
}
# branch-case-rename:end

rename_branch_case_safe "[desired-branch-name]"
```

If the helper reports a failure, stop. Do not delete the temporary ref: the message
identifies it when rollback also fails, preserving the user's work for recovery.

1. Create a task file in `$RIG_DIR/tasks/backlog/` using the task template.
2. Fill in `## Goal`, `## Context`, and `## Operating mode` from the wizard answers.
   Extend the existing task-contract sections when answers provide them: add
   `**Done when**` (command + expected result) under `## Acceptance criteria`,
   `**Must not**` under `## Out of scope`, `**On block**` under `## Blockers`,
   and optional `**Budget**` under `## Work checkpoint`. These fields are
   advisory workflow guidance; older task cards may omit them, command text is
   data only and is never auto-executed, and task-file text never authenticates
   scope approval.
3. Move the task file to `$RIG_DIR/tasks/active/`.
4. Follow `$RIG_DIR/processes/NEW_TASK_WORKFLOW.md` from Step 0 (configured tracker reference first; skip when `issue-tracking: none`).
5. Execute according to the configured autonomy level.

### OPEN DECISIONS block

Use this optional block only to point at entries in the current session's
existing `rig session decision` ledger; do not create a second ledger or CLI.
When a non-blocking question is left open, append it with
`bin/rig session decision append --question "..." --json` and record its
returned `id` and question in the task card:

```markdown
## OPEN DECISIONS

- `<ledger-id>` — <unresolved question>
  - Options: <optional 2–4 options, recommended first marked (Recommended), or "none recorded">
  - Status: `open`
```

Only the user resolves a decision. Keep an entry `open` until the user answers,
then close it with `bin/rig session decision close --id <ledger-id> --answer
"<user answer>"` and mark the entry `answered by user (<YYYY-MM-DD>)` or remove
it. Never infer or self-answer. If an ID is absent from the current session's
`bin/rig session decision list --json` output (another session, answered, or
ledger unavailable), mark it `unverified` rather than resolved. Blocking
questions belong in `## Blockers` with `**On block**`; durable architectural or
product decisions belong in `$RIG_DIR/memory/DECISIONS.md`. Neither the task-card
block nor a ledger entry approves commits, merges, destructive actions, or
tracker writes.

When this workflow records completion in `$RIG_DIR/memory/PROGRESS.md`, insert the new
entry immediately after the `## Format` section, at the fixed top-insertion anchor.
Never anchor the insertion to the agent's own prior PROGRESS edit from the same
session.

### Autonomy level execution guide

**Low (Guided)**
- Present the implementation plan and wait for explicit approval.
- Before each file write, state what you're about to do and why. Wait for "ok" or "go".
- After each file write, show a summary of what changed.
- **Branch creation:** always confirm which base branch to branch off before running
  `git checkout -b`. Read `base-branch:` from `CLAUDE.md`; present it and wait for
  the user to confirm or specify a different base.

**Medium (Supervised)**
- Present the implementation plan and wait for explicit approval.
- Execute the full plan without pausing for individual file writes.
- Narrate progress at milestones (plan → implementation → tests → PR-ready).
- Pause if: an unexpected file needs changing, a dependency must be added, a decision
  branches into two reasonable approaches.
- **Branch creation:** confirm the base branch before running `git checkout -b`.

**High (Autonomous)**
- Present the implementation plan; wait for approval (one pause only).
- Execute end-to-end without interruption.
- Only pause for irreversible actions: DB migrations, deleting files, force pushes,
  publishing to external services.
- Log all decisions in `## Prompt history` of the task file.
- **Branch creation:** read `base-branch:` from `CLAUDE.md`, state the base you're
  using ("Creating `[branch-name]` off `[BASE]`"), then branch immediately — no wait.

### Autonomy mapping and least privilege

This is a T1 convention, not enforcement. Provider permissions, hooks, and Git
hooks remain authoritative and user-owned. An operating mode changes check-in
cadence only; it never edits permission/hook configuration, widens permissions,
or bypasses protected paths, commit gates, `/rig-verify`, `/rig-ship`, tracker
approvals, or irreversible-action confirmation. A profile cannot widen
permissions or bypass protected paths, hooks, commit gates, or tracker gates.
No yolo, bypass, or sysadmin-style defaults are offered. If provider settings or
installed hooks cannot be determined, fail restrictive: keep default prompts,
grant no new access, and stop rather than widening anything.

| Level | Claude Code | Codex | OpenCode | Commit/PR policy |
|---|---|---|---|---|
| Low (Guided) | Default `.claude/settings.json` allow/deny list; all hooks active; `auto-approve-md: off` unless the user separately opted in; never `--dangerously-skip-permissions` | Default approval/sandbox prompts; `.codex/hooks.json` adapter active; no permissive auto-approval or sandbox bypass | Default project/user permission prompts; project guard only as installed; no `--auto` or broad allow rule; do not rely on a hook for protected paths | Plan approval plus per-write confirmation; explicit commit gate approval before commit; `/rig-ship` and PR gates unchanged |
| Medium (Supervised) | Same least-privilege defaults and active hooks as Low; no added allow rules or disabled guards | Same defaults and hooks; no permission or sandbox widening | Same default prompts and guards; no auto-approval widening | Plan approval then autonomous implementation; explicit commit gate approval before commit; pause on unexpected files, new dependencies, or branching decisions |
| High (Autonomous) | Same least-privilege defaults and active hooks as Low; no bypass mode, no hook disable, no self-granted allow rule | Same defaults and hooks; no widening | Same default prompts and guards; no widening | Plan approval only, fewer progress pauses, but explicit commit gate approval, `/rig-verify`, `/rig-ship`, protected paths, tracker approval, and irreversible-action confirmation still apply |

Unknown or missing autonomy uses the Medium intake/execution path and
restrictive provider defaults — never a more permissive mode. Any change to
`.claude/settings.json`, `.codex/` hooks/config, `.opencode/` permissions or
plugins, or Rig hooks requires its own explicit user approval; do not make such
a change merely to let a task finish. The task card's operating mode is
agent-writable data and does not authenticate that approval.

### Governance always applies

Regardless of autonomy level:
- Claude Code and Codex pre-tool hooks still run when their adapters are installed. OpenCode project delivery has no provider-side protected-path hook; follow the governance rules below and do not rely on a hook to stop a write.
- Changes to The Rig's own `$RIG_DIR/processes/`, `$RIG_DIR/rules/`, hooks, or CLAUDE.md require `/rig-self-improve` when contributor commands were installed with `--contribute`; otherwise ask a maintainer to apply them.
- Secrets and credentials are never written to files.
- The pre-ship checklist (`/rig-ship`) still runs before any PR is opened.
- At task completion, any Rig workflow friction or gaps observed must be logged to
  `$RIG_DIR/memory/RIG_GAPS.md`. If contributor commands were installed with `--contribute`, use `/rig-self-feedback` to compile and submit them; otherwise share the log with a maintainer.

---

## Notes

- If a task file already exists in `$RIG_DIR/tasks/active/`, check before creating a new one —
  offer to resume it instead.
- The `## Operating mode` block in the task file is the source of truth for this task's
  configuration. Never change it mid-task without asking the user first.
- If the user adjusts the autonomy level mid-task, update `## Operating mode` in the
  task file and note the change under `## Prompt history`.

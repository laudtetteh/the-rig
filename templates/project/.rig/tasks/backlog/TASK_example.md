# Task: [task-name]

> Replace everything in [brackets] with real content.
> Delete sections that don't apply. Never leave placeholders in an active task file.
> Fresh-install baseline only: installed copies are user-owned, and older task
> files may omit optional fields without failing the workflow.

**Status**: `backlog` | `active` | `done`
**Priority**: `P0` | `P1` | `P2` | `P3`
**Created**: [YYYY-MM-DD]
**Updated**: [YYYY-MM-DD]
**GitHub issue**: #[N]
**Branch**: [type/short-description] *(e.g. feat/user-auth)*
**PR**: #[N] *(filled after merge)*
**Depends on**: #[N] *(remove if no dependency)*

---

## Goal

[One sentence: what does this task deliver?]

---

## Context

[Why does this task exist? What problem does it solve? What PR or milestone does it belong to?]

---

## Acceptance criteria

- [ ] [Specific, testable condition — can be verified without interpretation]
- [ ] [Another condition]
- [ ] [Another condition]

**Done when:** [Exact command and expected result that closes the task, or delete this line]

---

## Approach

> Written by the agent **before** implementation begins. Approved by the user before any code is written.

1. [Step with file-level specificity — e.g. "Edit `services/auth.py` to add token verification"]
2. [Next step]
3. [Next step]

---

## Files likely affected

- `[path/to/file]` — [what changes and why]
- `[path/to/file]` — [what changes and why]

---

## Out of scope

- [What this task explicitly does NOT do — prevents scope creep]

**Must not:** [Forbidden actions, files, or changes — delete this line if not needed]

---

## Batches *(optional — delete this section for single-commit tasks)*

> Use when a task spans multiple commits. Record each sub-goal as it lands.
> The `rig-execute` command updates the Commit column automatically after each commit in the task.

| # | Sub-goal | Commit | PR checkpoint |
|---|---|---|---|
| 1 | [What this batch delivers] | — | — |
| 2 | [Next sub-goal] | — | — |

---

## Prompt history

> Running log of significant prompts and outcomes during this task.

### [YYYY-MM-DD]

**Prompt**: [What was asked]
**Outcome**: [What happened]
**Notes**: [Anything worth remembering for future sessions]

---

## Blockers

- [ ] [Anything preventing progress — remove when resolved]

**On block:** [What to report and where to stop — include blocker evidence, owner, and unblock condition]

---

## OPEN DECISIONS *(optional — delete if none)*

> Visibility index over the current session's existing `rig session decision`
> ledger — not a second ledger. Only the user resolves decisions; old tasks may
> omit this section. See the `rig-status` command for the read path and
> `rig-task` for the block format.

- `<ledger-id>` — [unresolved question]
  - Options: [optional 2–4 options, recommended first marked (Recommended), or "none recorded"]
  - Status: `open`

---

## Work checkpoint

> Update before a pause, mode transition, or agent handoff. This is the task's
> authoritative resume state under `$RIG_DIR/processes/WORK_MODES.md`.

**Mode**: `task` | `sprint (embedded)`
**Phase**: `inspect` | `plan` | `approve` | `execute` | `validate` | `ship` | `closeout`
**Work status**: `proposed` | `ready` | `active` | `blocked` | `partial` | `complete` | `cancelled`
**Last completed**: [step and evidence]
**Next action**: [one exact resumable action]
**Blocker/unblock condition**: [owner and condition, or "none"]
**Approved scope changes**: [changes and approval, or "none"]
**Budget**: [advisory limit such as attempts or changed files, or "none"] *(optional)*
**Execution identity**: [branch/worktree/PR, or "not launched"]

---

## Operating mode

> Set by the `rig-task` intake wizard. This is the source of truth for how the agent
> operates on this task. Do not change mid-task without noting it in Prompt history.

| Setting | Value |
|---|---|
| Autonomy | 🌶🌶 Medium (Supervised) |
| Check-ins | Normal |
| Risk tolerance | Balanced |

**In practice:** I'll execute the full plan after you approve it, give you progress
updates at milestones, and flag any change that touches more than 5 files.

> This mode never changes provider permissions/hooks or bypasses the commit,
> verify, protected-path, or tracker gates. The autonomy mapping lives in
> `rig-task`; it is a convention, not enforcement.

---

## Testing

> Set during `rig-task` intake. Read by the `rig-ship` command, Step 3.8.

**Required**: `yes` | `no` | `optional`
**What to test**: [describe what tests are expected, or "N/A"]

---

## Done notes

> Filled in when the task is complete, before moving to `tasks/done/`.
> This section records **what actually happened**, not what was planned.
> `## Approach` stays as the original plan — the historical record of intent.

**What was built:** [Specific description of actual implementation — files, behaviour, decisions]
**Deviations from plan:** [Where approach or scope changed and why — write "none" if on plan]
**Actual files touched:** [Any files not in `## Files likely affected`, or files that were NOT touched]
**Follow-ups opened:** [Task files or issues created as a result — write "none" if none]

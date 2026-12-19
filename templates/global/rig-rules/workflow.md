<!--
  On-demand global rule file — installed in both provider rule roots from this
  one template:
    $CLAUDE_CONFIG_DIR/rig-rules/workflow.md
      (default ~/.claude/rig-rules/workflow.md)
    $CODEX_HOME/rig-rules/workflow.md
      (when CODEX_HOME is set; otherwise ~/.agents/rig-rules/workflow.md)
  There is no shared rule path: each provider reads its own root. The roots are
  declared in installer/capabilities.v1.json (global-claude-context and
  global-codex-context) and recorded in each provider's .rig-global-manifest.
  Referenced from the always-on core under "## On-demand rules": read it when
  starting a session, planning a multi-step task, or ending a session. Never
  `@`-imported (#798).

  This file holds the "## Planning discipline" and "## Workflow" sections that
  used to sit in the always-on global brain. The wording is preserved verbatim
  so the #799 line-diff proof shows a move, not a rewrite.
-->

# Workflow

## Planning discipline

- Before writing any code on a new task, read the task file and confirm the plan.
- If no task file exists, follow the project's `task-intake:` policy: `required` asks the user to create one before proceeding; `suggest` and `off` continue without one.
- Use Plan Mode for any task with more than 3 moving parts.
- Write plans into the task file under `## Approach` — not just in chat.

## Task intake

The project brain's `task-intake:` setting decides whether a freeform, multi-file
change request is routed through the `rig-task` command before work starts. Read it
from the project `CLAUDE.md` (`required` when absent); that section carries the
canonical value table and this rule defers to it: `required` offers and waits,
`suggest` offers without waiting, `off` removes routing and the pause.

An unrecognized value fails safe to `required`. `off` never disables the
independent protected-path guard or secret scanning; both are hook-enforced and
outside this policy.

## Workflow

### Starting a session

<!-- "above" means the always-on core at ~/.claude/CLAUDE.md, which is loaded in every session. -->

Read the context profile above silently. No summary unless asked.

### Starting a task

1. Read `$RIG_DIR/processes/NEW_TASK_WORKFLOW.md`
2. Restate the goal in one sentence
3. List the files to be touched
4. Identify risks or open questions
5. Wait for go-ahead

### Ending a session

1. Run `/rig-session-end` — writes CONTEXT_SNAPSHOT, ensures PROGRESS is current, suggests a session name
2. Ask: "What's next?"

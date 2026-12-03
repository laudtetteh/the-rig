<!--
  On-demand global rule file — installed in the Rig rules directory
  ($CLAUDE_CONFIG_DIR/rig-rules/workflow.md, default ~/.claude/rig-rules/workflow.md).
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
- If no task file exists, ask the user to create one before proceeding.
- Use Plan Mode for any task with more than 3 moving parts.
- Write plans into the task file under `## Approach` — not just in chat.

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

1. Run `/rig-wrap` — writes CONTEXT_SNAPSHOT, ensures PROGRESS is current, suggests a session name
2. Ask: "What's next?"

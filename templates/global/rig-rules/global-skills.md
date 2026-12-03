<!--
  On-demand global rule file — installed in the Rig rules directory
  ($CLAUDE_CONFIG_DIR/rig-rules/global-skills.md, default ~/.claude/rig-rules/global-skills.md).
  Referenced from the always-on core under "## On-demand rules": read it when
  choosing or invoking a bundled skill. Never `@`-imported (#798).

  This file holds the "## Global skills" table that used to sit in the
  always-on global brain. Skills are discovered from their descriptions anyway;
  this table is the human-readable trigger reference.
-->

# Global skills

These skill files are loaded when the trigger phrase appears in conversation.
Install them in the resolved Claude global skills directory
(`$CLAUDE_CONFIG_DIR/skills/`, default `~/.claude/skills/`).

| Skill | Trigger phrase | File |
|---|---|---|
| Refactor | "refactor this to…" | `$CLAUDE_CONFIG_DIR/skills/rig-refactor-basics/SKILL.md` |
| Write tests | "write tests for…" | `$CLAUDE_CONFIG_DIR/skills/rig-write-tests-basics/SKILL.md` |
| Code review | "review this" | `$CLAUDE_CONFIG_DIR/skills/rig-review-basics/SKILL.md` |
| Debug | "why is this broken" | `$CLAUDE_CONFIG_DIR/skills/rig-debug-basics/SKILL.md` |
| Explain | "explain this to me" | `$CLAUDE_CONFIG_DIR/skills/rig-explain-basics/SKILL.md` |

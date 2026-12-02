<!--
  On-demand global rule file — installed at ~/.claude/rig-rules/global-skills.md.
  Referenced from the always-on core under "## On-demand rules": read it when
  choosing or invoking a bundled skill. Never `@`-imported (#798).

  This file holds the "## Global skills" table that used to sit in the
  always-on global brain. Skills are discovered from their descriptions anyway;
  this table is the human-readable trigger reference.
-->

# Global skills

These skill files are loaded when the trigger phrase appears in conversation.
Install them at `~/.claude/skills/`.

| Skill | Trigger phrase | File |
|---|---|---|
| Refactor | "refactor this to…" | `~/.claude/skills/rig-refactor-basics/SKILL.md` |
| Write tests | "write tests for…" | `~/.claude/skills/rig-write-tests-basics/SKILL.md` |
| Code review | "review this" | `~/.claude/skills/rig-review-basics/SKILL.md` |
| Debug | "why is this broken" | `~/.claude/skills/rig-debug-basics/SKILL.md` |
| Explain | "explain this to me" | `~/.claude/skills/rig-explain-basics/SKILL.md` |

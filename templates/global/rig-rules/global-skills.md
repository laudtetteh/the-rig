<!--
  On-demand global rule file — installed in both provider rule roots from this
  one template:
    $CLAUDE_CONFIG_DIR/rig-rules/global-skills.md
      (default ~/.claude/rig-rules/global-skills.md)
    $CODEX_HOME/rig-rules/global-skills.md
      (when CODEX_HOME is set; otherwise ~/.agents/rig-rules/global-skills.md)
  There is no shared rule path: each provider reads its own root. The roots are
  declared in installer/capabilities.v1.json (global-claude-context and
  global-codex-context) and recorded in each provider's .rig-global-manifest.
  Referenced from the always-on core under "## On-demand rules": read it when
  choosing or invoking a bundled skill. Never `@`-imported (#798).

  This file holds the "## Global skills" table that used to sit in the
  always-on global brain. Skills are discovered from their descriptions anyway;
  this table is the human-readable trigger reference.
-->

# Global skills

These skill files are loaded when the trigger phrase appears in conversation.
Install them in each provider's resolved global skills directory:
`$CLAUDE_CONFIG_DIR/skills/` (default `~/.claude/skills/`) and
`$CODEX_HOME/skills/` (when `CODEX_HOME` is set; otherwise `~/.agents/skills/`).
Codex ships the same skill directory names as Claude.

| Skill | Trigger phrase | Claude file | Codex file |
|---|---|---|---|
| Refactor | "refactor this to…" | `$CLAUDE_CONFIG_DIR/skills/rig-refactor-basics/SKILL.md` | `$CODEX_HOME/skills/rig-refactor-basics/SKILL.md` |
| Write tests | "write tests for…" | `$CLAUDE_CONFIG_DIR/skills/rig-write-tests-basics/SKILL.md` | `$CODEX_HOME/skills/rig-write-tests-basics/SKILL.md` |
| Code review | "review this" | `$CLAUDE_CONFIG_DIR/skills/rig-review-basics/SKILL.md` | `$CODEX_HOME/skills/rig-review-basics/SKILL.md` |
| Debug | "why is this broken" | `$CLAUDE_CONFIG_DIR/skills/rig-debug-basics/SKILL.md` | `$CODEX_HOME/skills/rig-debug-basics/SKILL.md` |
| Explain | "explain this to me" | `$CLAUDE_CONFIG_DIR/skills/rig-explain-basics/SKILL.md` | `$CODEX_HOME/skills/rig-explain-basics/SKILL.md` |

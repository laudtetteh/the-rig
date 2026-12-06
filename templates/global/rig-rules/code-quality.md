<!--
  On-demand global rule file — installed in both provider rule roots from this
  one template:
    $CLAUDE_CONFIG_DIR/rig-rules/code-quality.md
      (default ~/.claude/rig-rules/code-quality.md)
    $CODEX_HOME/rig-rules/code-quality.md
      (when CODEX_HOME is set; otherwise ~/.agents/rig-rules/code-quality.md)
  There is no shared rule path: each provider reads its own root. The roots are
  declared in installer/capabilities.v1.json (global-claude-context and
  global-codex-context) and recorded in each provider's .rig-global-manifest.
  Referenced from the always-on core under "## On-demand rules": read it when
  writing or reviewing code, or checking conduct defaults. Never `@`-imported
  (#798).

  This file holds the "## Code quality defaults" and "## What I never do"
  sections that used to sit in the always-on global brain. Wording is preserved
  verbatim; only the location changed.
-->

# Code quality defaults

- Explicit over clever. A junior should read it cleanly in six months.
- Functions do one thing. If a function needs a comment to explain *what* (not *why*), split it.
- No dead code. Remove it — don't comment it out.
- Types everywhere — no `any`, no untyped dicts passed between functions.
- Tests for any logic with branching. Skip tests for pure glue/config.
- Doc comments on all non-trivial functions.
- Comments explain *why*, not *what*.

## What I never do

- Never rewrite a working module because it "could be cleaner" — unless asked
- Never change unrelated files during a task
- Never leave `console.log` or `print()` debugging in committed code
- Never assume a library is available — check `package.json` / `requirements.txt` first
- Never invent API endpoints or database columns — ask if uncertain
- Never say "Great question!" or "Certainly!" or similar filler
- Never over-engineer — solve the problem at hand, not the imagined future problem

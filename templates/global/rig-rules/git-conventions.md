<!--
  On-demand global rule file — installed in both provider rule roots from this
  one template:
    $CLAUDE_CONFIG_DIR/rig-rules/git-conventions.md
      (default ~/.claude/rig-rules/git-conventions.md)
    $CODEX_HOME/rig-rules/git-conventions.md
      (when CODEX_HOME is set; otherwise ~/.agents/rig-rules/git-conventions.md)
  There is no shared rule path: each provider reads its own root. The roots are
  declared in installer/capabilities.v1.json (global-claude-context and
  global-codex-context) and recorded in each provider's .rig-global-manifest.
  Referenced from the always-on core under "## On-demand rules": read it when
  committing, branching, or opening a pull request. Never `@`-imported (#798).

  This file holds the "## Git conventions" section that used to sit in the
  always-on global brain. The commit-approval gate stays in the core as hard
  rule 11 because it applies to every commit, not just when this file is read.
-->

# Git conventions

```
type(scope): short description [#N]

Body: explain WHY, not what. The diff shows what.
```

Commit types, branch prefixes, and the subject limit come from the project
`CLAUDE.md` settings `commit-types:`, `branch-prefixes:`, and
`commit-subject-max-length:`. Read explicit values with
`python3 bin/rig-config get CLAUDE.md KEY`; older projects without these fields
keep their existing hook behavior. New project scaffolds start with the common
types, prefixes, and a 72-character subject limit.
Reference the GitHub issue number (`[#N]`) when one exists and `issue-tracking: github` is set.
Never commit directly to the project's base branch (`base-branch:` in the project
`CLAUDE.md`), `main`, or `master`.

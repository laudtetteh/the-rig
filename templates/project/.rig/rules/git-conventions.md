# Git conventions

This file ships with the project and cannot read your config on its own. **The
`issue-tracking:` setting in `CLAUDE.md` is the source of truth** for every
ticket reference below, so read the effective tracker before relying on any
example here:

```bash
python3 bin/rig-tracker-config.py show CLAUDE.md
```

Use the normalized `tracker`, `pattern`, and `example` values it prints. Where
this file writes `REF`, substitute one reference in the configured tracker's
format.

---

## Branch naming

The commit hook enforces `branch-prefixes:` when the project `CLAUDE.md` sets
it. The value is a comma-separated list such as
`feat/,fix/,chore/,refactor/,docs/,devops/`; base branches are exempt. Read
the effective value with `python3 bin/rig-config get CLAUDE.md branch-prefixes`.

```
feat/short-description        # new feature
fix/short-description         # bug fix
chore/short-description       # tooling, deps, config, maintenance
refactor/short-description    # code change with no behaviour change
docs/short-description        # documentation only
devops/short-description      # CI/CD, Docker, infra, release
```

Keep branch names lowercase, hyphen-separated, under 50 characters.

---

## Commit message format

Follows [Conventional Commits](https://www.conventionalcommits.org/).

```
type(scope): short description [REF]

Optional body explaining WHY, not what. The diff shows what.
```

**Default types:** `feat` | `fix` | `chore` | `refactor` | `docs` | `test` | `perf` | `devops` | `style`

The commit hook reads the accepted types from the project's `commit-types:`
setting through `bin/rig-config`. When `commit-subject-max-length:` is set,
the hook enforces that character limit. The new project scaffold sets it to 72;
missing settings retain the existing hook behavior. Use
`python3 bin/rig-config get CLAUDE.md KEY` to inspect an explicit value.

**Scope:** the area of the codebase affected (e.g. `auth`, `api`, `ui`, `db`, `hooks`)

**Issue reference:** `[REF]` at the end of the subject line, in the configured
tracker's format. Required when a tracker issue exists; omit it entirely when
`issue-tracking: none`.

| `issue-tracking:` | `REF` example |
|---|---|
| `github` (or absent) | `#184` |
| `linear` | `ENG-184` |
| `trello` | `trello:a1B2c3` |
| `gus` | `W-1234567` |
| Any other tracker | Configured `issue-ref-example:`, or the user's actual reference |
| `none` | omit the reference entirely |

The commit hook validates the full message through
`python3 bin/rig-tracker-config.py validate-message`: GitHub requires `#N`;
any other tracker validates against the optional `issue-ref-pattern:` when one
is set, and otherwise accepts any nonempty bracketed reference. A standalone
`# no-issue` line in the commit or PR body bypasses the reference check for
any tracker; `# no-issue <prose>` is not a bypass.

**Auto-close is a GitHub feature, not a universal rule.** Under
`issue-tracking: github`, GitHub auto-closes the linked issue only when
`Closes #N`, `Fixes #N`, or `Resolves #N` appears in the **body** of a commit
merged to the default branch, or in the **PR body** of a PR merged to the
default branch; the `[#N]` subject-line reference is a link, never a close
trigger. Under any other tracker, close or transition the ticket through that
tracker's own workflow (or your team's merge process) and do not paste GitHub
close keywords into it.

### Examples

```
feat(auth): add invite token acceptance flow [REF]
fix(api): handle null user on profile fetch [REF]
chore(deps): upgrade next to 14.2.1
docs(readme): add quickstart section [REF]
devops(ci): add Docker build step to GitHub Actions [REF]
```

---

## Rules

- **Issue before commit.** Create or obtain the ticket before writing code, in the tracker `issue-tracking:` names. Under `issue-tracking: github`, `issue-creator: agent` may run `gh issue create` only after the user approves the exact draft; for any other tracker the user creates the ticket unless that tracker has its own creation flow. The reference must be in the commit message — not added retroactively.
- **Commit after each meaningful unit of work.** Not at end of day. Not after five unrelated changes.
- **Never commit directly to the configured base branch (`base-branch:` in `CLAUDE.md`), `main`, or `master`.** Always branch.
- **Never force-push to shared branches.**
- **Reference tracker issue numbers in commits** when an issue exists: `feat(scope): description [REF]`.
- Each commit must leave the repo in a working state (linting and tests pass).

---

## PR checklist

- [ ] Issue created before any code was written (skipped under `issue-tracking: none`)
- [ ] Tests added or updated (note if test framework not yet set up)
- [ ] `$RIG_DIR/memory/PROGRESS.md` updated if completing a task
- [ ] No `console.log`, `print()`, or debug statements left in
- [ ] Self-reviewed diff before opening PR
- [ ] No secrets or credentials in staged files
- [ ] Labels applied at PR creation time

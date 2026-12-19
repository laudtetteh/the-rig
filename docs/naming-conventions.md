# Component naming conventions

The Rig keeps the `rig-` prefix everywhere. Purpose names are plain, verb-first or
family-prefixed, and state what the component does. Humor and workshop voice belong
in descriptions and help headings, not in command names, errors, or installer output.

## Rules

1. **Verb-first, object obvious.** A name should say what happens to what.
2. **Separate Rig-self operations from project operations.** Commands whose object is
   The Rig installation, its governance, or its own meta-workflow live under
   `rig-self-*`.
3. **No near-homonyms.** Sibling commands belong to a stated family and differ by a
   clear scope word, not a tiny suffix.
4. **Keep family prefixes short and consistent.** Related commands share the family
   noun (`rig-doc-*`, `rig-review-*`, `rig-audit-*`, `rig-session-*`).
5. **Keep the `rig-` prefix.** It distinguishes Rig commands from provider built-ins.
6. **Do not rename for aesthetics alone.** Every rename should make a command easier
   to find, distinguish, or understand; a few deliberate exceptions below trade
   family uniformity for clarity.

## Families

| Family | Members |
|---|---|
| Rig-self | `rig-self-upgrade`, `rig-self-doctor`, `rig-self-version`, `rig-self-task-status`, `rig-self-feedback`, `rig-self-improve` |
| Docs | `rig-doc-write`, `rig-doc-refresh`, `rig-doc-list`, `rig-doc-load` |
| Review | `rig-review-diff`, `rig-review-pr-comments`, `rig-review-release` |
| Audit | `rig-audit-claims`, `rig-loose-ends`, `rig-redteam` (the last two are deliberate plain-name exceptions) |
| Session lifecycle | `rig-session-end`, `rig-session-name`, `rig-sessions`, `rig-handoff`, `rig-next`, `rig-post-merge` |
| Task flow | `rig-task`, `rig-execute`, `rig-ship` |
| Planning/board | `rig-sprint`, `rig-lanes`, `rig-kickoff`, `rig-status` |
| Research/feedback | `rig-explore`, `rig-learn`, `rig-self-feedback`, `rig-self-improve` |
| Verification | `rig-verify`, `rig-audit-claims` |
| CI | `rig-watch-ci` |
| Tooling | `rig-cli`, `rig-capture`, `rig-help`, `rig-debug`, `rig-vibe`, `rig-worktree`, `rig-connector-check`, `rig-memory-check`, `rig-skills` |

## Current mapping (v1.40.0 → this pass)

| Old | Current | Disposition |
|---|---|---|
| `rig-upgrade` | `rig-self-upgrade` | renamed |
| `rig-doctor` | `rig-self-doctor` | renamed |
| `rig-version` | `rig-self-version` | renamed |
| `rig-gaps` | `rig-self-feedback` | renamed |
| `rig-watch` | `rig-watch-ci` | renamed |
| `rig-recon` | `rig-explore` | renamed |
| `rig-wrap` | `rig-session-end` | renamed |
| `rig-do` | `rig-cli` | renamed |
| `rig-doc-feature` | `rig-doc-write` | renamed |
| `rig-feature-context` | `rig-doc-load` | renamed |
| `rig-refresh-feature-doc` | `rig-doc-refresh` | renamed |
| `rig-pre-release-review` | `rig-review-release` | renamed |
| `rig-review` | `rig-review-diff` | renamed |
| `rig-review-comments` | `rig-review-pr-comments` | renamed |
| `rig-connector-preflight` | `rig-connector-check` | renamed |
| `rig-task-inventory` | `rig-self-task-status` | renamed |
| `rig-memory` | `rig-memory-check` | renamed |
| `rig-run` | `rig-execute` | renamed |
| `rig-audit` | `rig-audit-claims` | renamed |
| `rig-sweep` | `rig-loose-ends` | renamed |
| `rig-propose` | `rig-self-improve` | renamed |
| `rig-redteam` | `rig-redteam` | kept |
| `rig-skills` | `rig-skills` | kept |
| `rig-learn` | `rig-learn` | kept (growth connotation) |
| `rig-task`, `rig-ship`, `rig-verify`, `rig-sprint`, `rig-lanes`, `rig-kickoff`, `rig-status`, `rig-handoff`, `rig-next`, `rig-post-merge`, `rig-sessions`, `rig-session-name`, `rig-debug`, `rig-capture`, `rig-help`, `rig-vibe`, `rig-worktree`, `rig-doc-list` | unchanged | kept |

Global skills keep their `rig-*-basics` names. CLI verbs, helper script filenames,
and user-facing environment variable names are unchanged; commands and CLI verbs
have separate, documented surfaces.

## Review / verify / audit ladder

| Command | Question it answers |
|---|---|
| `rig-review-diff` | Is this branch diff correct, covered, and consistent? |
| `rig-review-pr-comments` | Are the reviewer comments valid at this PR head? |
| `rig-review-release` | Is this release ready to ship or hold? |
| `rig-audit-claims` | Are current-session or full-surface claims true? |
| `rig-loose-ends` | What did this work forget or leave loose? |
| `rig-redteam` | Can an adversary and blind corroborator break it? |
| `rig-verify` | What verification evidence proves the declared change set? |

## Migration and retirement

The owner is the single consumer, so renamed paths ship without aliases or
deprecation shims. `install.sh` retires unchanged Rig-owned old command and
generated Codex skill paths through `RENAMED_RIG_ARTIFACTS`; customized old files
are preserved for review. OpenCode mirrors retire through manifest provenance.
Project-layer old paths are listed in `LEGACY_DELETED_RIG_PATHS` for rollback.

Historical records — prior `CHANGELOG.md` entries, `docs/decisions.md`,
`docs/lessons-learned.md`, historical audits, and historical test fixtures — retain
old names intentionally.

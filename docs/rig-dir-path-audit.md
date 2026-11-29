# Shipped guidance path audit (#720)

**Audited:** 2026-11-29, against the parent of this branch (`main` at `a07dc728`).

## Scope and method

The audit covered every tracked Markdown file under `templates/`, including project and global brains, Claude commands and agents, hand-maintained Codex skills, processes, rules, task examples, and scaffolded documentation. It also manually inspected hook messages and `rig-help` path wording. The table records every unrooted path reference in Markdown prose at its pre-fix source line and the chosen root. The Bats lint scans all shipped template Markdown prose and checks a seeded ambiguous example. Fenced shell examples retain command-appropriate operands; their roots are supplied by the snippet’s `<repo>`, `$REPO`, `$ROOT`, `$RIG_DIR`, `git -C`, or template-source mapping context.

Use `$RIG_DIR/...` for Rig-managed state, resolved from `<repo>/.rigpath` and falling back to `<repo>/.rig`. Use `<repo>/...` for repository files. Native `@./...` imports are relative to `<repo>/CLAUDE.md`.

## Reference decisions (187 prose references)

| Baseline source location | Original path | Decision |
|---|---|---|
| `templates/global/CLAUDE.md:19` | `./.rig/memory/CONTEXT_SNAPSHOT.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:23` | `./.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:25` | `./.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:26` | `./.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:34` | `.rig/memory/.wrap-needed` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:40` | `.rig/memory/.post-merge-pending` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:107` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:160` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:160` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:161` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:162` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:165` | `.rig/memory/DECISIONS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:167` | `.rig/memory/CONTEXT_SNAPSHOT.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/CLAUDE.md:193` | `./.rig/processes/NEW_TASK_WORKFLOW.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/global/skills/rig-debug-basics.md:22` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/agents/code-reviewer.md:14` | `.rig/rules/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-audit.md:23` | `.rig/...` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-connector-preflight.md:5` | `.rig/processes/CONNECTOR_PREFLIGHT.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-debug.md:7` | `.rig/processes/DEBUG_WORKFLOW.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-debug.md:13` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-debug.md:21` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-debug.md:46` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-doc-feature.md:4` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-doc-feature.md:13` | `docs/INDEX.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-doc-feature.md:14` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-doc-feature.md:51` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-doc-feature.md:127` | `docs/INDEX.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-doc-list.md:16` | `docs/INDEX.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-doc-list.md:37` | `docs/INDEX.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-doc-list.md:38` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-gaps.md:286` | `.rig/processes/RIG_GAPS_TRIAGE.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-help.md:19` | `.rig/tasks/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-help.md:54` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-help.md:57` | `docs/INDEX.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-help.md:97` | `docs/INDEX.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-help.md:97` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-kickoff.md:3` | `.rig/processes/WORK_MODES.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-kickoff.md:293` | `.rig/tasks/backlog/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-kickoff.md:297` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-kickoff.md:350` | `.rig/tasks/backlog/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-kickoff.md:452` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-kickoff.md:476` | `.rig/tasks/backlog/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-kickoff.md:482` | `.rig/processes/NEW_TASK_WORKFLOW.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-kickoff.md:498` | `.rig/tasks/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-kickoff.md:503` | `.rig/memory/RIG_GAPS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-post-merge.md:28` | `.rig/processes/POST_MERGE_WORKFLOW.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-post-merge.md:31` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-post-merge.md:33` | `.rig/memory/CONTEXT_SNAPSHOT.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-post-merge.md:35` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-post-merge.md:35` | `.rig/memory/RIG_GAPS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-pre-release-review.md:121` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-propose.md:4` | `.rig/processes/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-propose.md:4` | `.rig/rules/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-propose.md:10` | `.rig/memory/PROJECT_CONVENTIONS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-propose.md:42` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-propose.md:71` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-recon.md:59` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-refresh-feature-doc.md:42` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-refresh-feature-doc.md:66` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-refresh-feature-doc.md:103` | `docs/features/README.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-refresh-feature-doc.md:105` | `docs/INDEX.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-review.md:31` | `.rig/rules/coding-standards.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-review.md:165` | `docs/examples` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-review.md:168` | `.rig/rules/coding-standards.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:3` | `.rig/processes/WORK_MODES.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:51` | `.rig/tasks/backlog/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:51` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:64` | `.rig/tasks/done/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:85` | `.rig/memory/RIG_GAPS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:88` | `.rig/memory/RIG_GAPS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:152` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:167` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:175` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:187` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:222` | `.rig/tasks/backlog/feat-user-auth.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:222` | `.rig/tasks/active/feat-user-auth.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-run.md:250` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-ship.md:278` | `docs/examples` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-ship.md:281` | `.rig/rules/verification.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-ship.md:399` | `docs/INDEX.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-ship.md:403` | `docs/INDEX.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-ship.md:403` | `docs/.` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-ship.md:586` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-ship.md:596` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-ship.md:597` | `.rig/memory/RIG_GAPS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-ship.md:882` | `docs/how-it-works.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-sprint.md:6` | `.rig/processes/WORK_MODES.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-sprint.md:7` | `.rig/processes/SPRINT_WORKFLOW.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-task.md:3` | `.rig/processes/WORK_MODES.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-task.md:209` | `.rig/tasks/backlog/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-task.md:211` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-task.md:212` | `.rig/processes/NEW_TASK_WORKFLOW.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-task.md:215` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-task.md:251` | `.rig/processes/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-task.md:251` | `.rig/rules/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-task.md:255` | `.rig/memory/RIG_GAPS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-task.md:261` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-upgrade.md:170` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-upgrade.md:395` | `.rig/projects/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-upgrade.md:1302` | `docs/customizing.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.claude/commands/rig-upgrade.md:1653` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-upgrade.md:1773` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:11` | `.rig/memory/CONTEXT_SNAPSHOT.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:12` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:13` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:15` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:16` | `.rig/memory/DECISIONS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:17` | `.rig/memory/RIG_GAPS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:18` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:22` | `.rig/memory/.wrap-needed` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:337` | `.rig/memory/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:348` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:354` | `.rig/memory/PROGRESS_archive.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:355` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:420` | `.rig/memory/RIG_GAPS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:422` | `.rig/memory/RIG_GAPS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:432` | `.rig/memory/RIG_GAPS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:448` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:474` | `.rig/memory/DECISIONS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:501` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:507` | `.rig/memory/ERRORS_archive.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:508` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:977` | `.rig/memory/CONTEXT_SNAPSHOT.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:978` | `.rig/memory/PROGRESS_archive.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:978` | `.rig/memory/ERRORS_archive.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.claude/commands/rig-wrap.md:982` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.codex/skills/rig-sprint/SKILL.md:8` | `.rig/processes/SPRINT_WORKFLOW.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/memory/PROJECT_CONVENTIONS.md:21` | `.rig/processes/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/memory/PROJECT_CONVENTIONS.md:22` | `.rig/rules/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/DEBUG_WORKFLOW.md:64` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/DEBUG_WORKFLOW.md:81` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:11` | `.rig/tasks/backlog/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:12` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:50` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:68` | `.rig/processes/SPRINT_WORKFLOW.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:144` | `.rig/memory/CONTEXT_SNAPSHOT.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:145` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:146` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:147` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:147` | `.rig/tasks/backlog/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:188` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:227` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:230` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:233` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/NEW_TASK_WORKFLOW.md:235` | `.rig/memory/RIG_GAPS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/SHIP_WORKFLOW.md:580` | `docs/how-it-works.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:29` | `.rig/memory/.post-merge-pending` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:30` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:237` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:336` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:498` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:498` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:532` | `templates/project/.claude/commands/rig-upgrade.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:620` | `.rig/upgrade-reports/YYYYMMDD_HHMMSS_PID.json` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:629` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:639` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:662` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:794` | `.rig/processes/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:869` | `.rig/VERSION` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:883` | `docs/decisions.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:884` | `docs/lessons-learned.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:908` | `templates/project/.claude/commands/rig-upgrade.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.rig/processes/UPGRADE_WORKFLOW.md:962` | `templates/project/.claude/commands/rig-upgrade.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/.rig/rules/git-conventions.md:81` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/rules/verification.md:4` | `.rig/processes/SHIP_WORKFLOW.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/.rig/tasks/backlog/TASK_example.md:93` | `.rig/processes/WORK_MODES.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:80` | `.rig/memory/PROJECT_CONVENTIONS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:306` | `.rig/memory/PROJECT_CONVENTIONS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:309` | `.rig/memory/CONTEXT_SNAPSHOT.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:311` | `.rig/memory/PROGRESS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:313` | `.rig/memory/ERRORS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:314` | `.rig/memory/DECISIONS.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:316` | `.rig/tasks/active/` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:323` | `.rig/memory/.wrap-needed` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:329` | `.rig/memory/.post-merge-pending` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:343` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/CLAUDE.md:354` | `docs/features/README.md` | rewrite as `<repo>/...` (repository file) |
| `templates/project/CLAUDE.md:360` | `.rig/processes/WORK_MODES.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:378` | `.rig/rules/coding-standards.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:379` | `.rig/rules/git-conventions.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:380` | `.rig/rules/security.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/CLAUDE.md:381` | `.rig/rules/verification.md` | rewrite as `$RIG_DIR/...` (Rig-managed state) |
| `templates/project/docs/features/README.md:7` | `docs/features/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/docs/features/README.md:8` | `docs/runbooks/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/docs/features/README.md:9` | `docs/reports/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/docs/features/README.md:9` | `docs/spikes/` | rewrite as `<repo>/...` (repository file) |
| `templates/project/docs/features/README.md:10` | `docs/agent-ops/` | rewrite as `<repo>/...` (repository file) |

## Code and hook review

- Shell snippets in `rig-upgrade.md` and `UPGRADE_WORKFLOW.md` use `.rig/...` for Git pathspecs or installer logical paths where the operation is rooted with `git -C "$REPO"`, `$ROOT`, `$TEMPLATES`, or the installed `$RIG_DIR`; actual version and manifest file reads/writes use `$RIG_DIR`.
- `POST_MERGE_WORKFLOW.md` and `SHIP_WORKFLOW.md` stage repository-local Rig state only after checking `$RIG_DIR == "$ROOT/.rig"`; each Git operation uses `git -C "$ROOT"`.
- The `rig-gaps` Python snippet constructs the home-level state directory from `Path.home()` and `".rig" / "projects"`.
- Hook message/comments were reviewed. Runtime state paths use the resolved `$RIG_DIR`; the Codex adapter’s `.rig/rules/protected-paths.txt` text is a manifest entry pattern, not a filesystem write path.
- The project brain’s tree diagram explicitly marks `<repo>/.rig/` and `<repo>/docs/`. Its provider-native docs import is `@./docs/features/README.md`, relative to `<repo>/CLAUDE.md`; Rig rules are named as `$RIG_DIR/rules/...` and read by the agent.
- Bats command examples use `bats tests/` only with an explicit instruction to run it from the project repository root; the upgrade prompt therefore remains executable shell guidance.

## Validation

The Bats test `shipped guidance names the root for Rig state paths and catches seeded ambiguity` verifies that no bare Rig or repository paths remain in shipped Markdown prose and that both seeded ambiguous forms are rejected.

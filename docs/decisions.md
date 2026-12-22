# Key design decisions

## Superseding coexistence decision (2026-08-01)

The Rig is a Claude Code, Codex, and project-level OpenCode system. Shared processes, rules, memory, and public contracts are provider-neutral; provider hooks, command/skill syntax, and native lifecycle semantics remain explicitly provider-specific. The global instruction layer is Claude Code only today: Codex receives generated personal skills and OpenCode receives no Rig global layer. **Superseded (2026-12-05, #828):** Codex now has a Rig-owned global brain, mirrored rules, and a managed pointer block; see decision 28. Canonical Claude command sources may generate Codex and OpenCode adapters, which must preserve behavior without being treated as private provider internals.

**Updated (2026-12-04, #900):** this decision was written for two providers. The third provider (OpenCode, project tier only) and the then-current Claude-only boundary of the Rig global layer were named above; the reasoning is unchanged.

Why The Rig is built the way it is. Each entry covers what was decided, what was rejected, and the tradeoff accepted.

---

## 1. Two-layer architecture (global + project) rather than one big CLAUDE.md

**Decided:** Split into a global layer (`~/.claude/`, Claude Code only) and a project layer (repo root). Codex's global tier is generated personal skills with no instruction file or `rig-rules/`; OpenCode has no Rig global layer in the project tier. **Superseded (2026-12-05, #828):** Codex gained a Rig-owned brain, mirrored rules, and a managed pointer block; see decision 28.

**Rejected:** A single monolithic CLAUDE.md in every project, or a single global file for everything.

**Rationale:** The global layer contains things that are universally true: hard rules, working style, memory discipline, personal context. These don't belong in a project repo — they'd need to be duplicated across every project, drift out of sync, and would expose personal context in public repos. The project layer contains things specific to this codebase: stack, conventions, off-limits paths. The separation is clean because each layer has a distinct lifecycle (global = evolves slowly; project = evolves with the codebase).

**Tradeoff accepted:** Two places to maintain instead of one. Accepted — the separation is worth it.

---

## 2. Memory files over relying on conversation history

**Decided:** Persistent memory via `PROGRESS.md`, `ERRORS.md`, and `CONTEXT_SNAPSHOT.md`.

**Rejected:** Expecting agents to scroll back through chat history for context.

**Rationale:** Claude Code sessions are stateless — context resets between sessions. Even within a long session, context compaction summarizes conversation history, losing nuance. Three focused files are faster to read, more durable, and more reliable than any conversation artifact. `CONTEXT_SNAPSHOT.md` is designed specifically as a session-handoff document: overwritten at session end, read at session start.

**Tradeoff accepted:** The agent must be disciplined about updating these files. The Git `post-commit` hook partially automates `PROGRESS.md` for guarded agent commits; PostToolUse provides a limited fallback for approved visible commits without an active Rig Git hook.

---

## 3. CONTEXT_SNAPSHOT.md is gitignored

**Decided:** Session state lives on disk only, never committed.

**Rejected:** Committing `CONTEXT_SNAPSHOT.md` to the repo.

**Rationale:** It's session state, not project history. It would create noise PRs on every session close. It would go stale the moment a branch diverges from main. It may contain sensitive environment notes, in-flight decision details, or personal context that doesn't belong in version control. History belongs in `PROGRESS.md`. The snapshot is purely for session continuity — it belongs on the local machine.

**Tradeoff accepted:** The snapshot is not synced across machines. Acceptable — Claude Code sessions are single-machine.

---

## 4. Hooks enforce what rules document

**Decided:** Use Claude Code's `PreToolUse` hook to block structured Write, Edit, and NotebookEdit calls to protected paths. Use Git's `commit-msg` hook to guard actual commits explicitly marked with `RIG_COMMIT_POLICY=guarded`. When that hook is absent, PreToolUse retains the one-use visible-command approval, branch, and direct-push gate.

**Rejected:** Documenting "don't write to X" in rules files only.

**Rationale:** Documentation is advisory. The structured write hook rejects protected paths before those tool calls run. Bash can generate scripts, use shell escapes, or change Git's worktree through environment variables, so static PreToolUse parsing cannot guarantee a commit policy. The Git hook sees the prepared message and target worktree when an opted-in commit runs. Ordinary terminal commits keep their existing format behavior.

**Tradeoff accepted:** Structured write protection requires the provider hook system. Agent tagging is explicit: the provider cannot reliably identify all agent Bash subprocesses. The early hook rejects visible unmarked commits, but a generated or dynamically assembled unmarked command can bypass static detection. The hookless fallback is limited to visible commands. Git hooks depend on installation and can be skipped with `--no-verify`, `-c core.hooksPath=/dev/null`, or Husky's skip mechanism; they do not make commits physically impossible.

**Updated (2026-12-22, #1178):** The Bash read-intent guard allowlists only the documented trusted installer invocation — `bash "$INSTALLER_SRC/install.sh"` or a script named `install.sh` inside a verified Rig installer checkout (regular file, `VERSION`, `templates/project`, installer header) — and the exact documented `bin/rig doctor fix --check <worktree_bootstrap|codex_skill_parity>` forms with optional `--json`/`--confirm`. Arbitrary scripts, oversized untrusted scripts, unknown `--check` values, duplicate flags, untrusted `rig` paths, and protected writes outside those allowlisted flows remain blocked. The OpenCode guard core mirrors the same allowlist.

**Updated (2026-12-22, #1167):** The early commit gate parses shell command structure rather than raw text: quoted arguments, comments, and inert heredoc payloads do not trigger it, while actual `git commit` commands (including nested `sh -c`/`bash -c` payloads) do. Commits whose target cannot be resolved statically remain fail-closed by design.

**Updated (2026-12-22, #1174):** The project commit gate applies to commits whose statically resolved target is the installed project or a linked worktree. Commits in unrelated repositories are outside this hook's commit gate; dynamic/unresolved targets and Git environment overrides remain fail-closed, and project-targeted commits still require guarded approval and honor hook-bypass refusals.

**Updated (2026-12-22, #1171):** The one-use commit approval sentinel lives in the target worktree's Git directory (`git rev-parse --git-path rig-commit-ok`, normalized against the worktree root), not in the shared `$RIG_DIR/memory` directory. Worktrees sharing an external Rig directory therefore have isolated approvals, and the legacy shared marker is no longer read.

---

## 5. Task files as the plan, not the chat

**Decided:** Plans go in the task file under `## Approach` before any code is written.

**Rejected:** Planning in chat and immediately coding.

**Rationale:** Chat is ephemeral. The task file survives across sessions, is readable by future agents, and is reviewable alongside the code diff. Requiring the plan to be written into the file before coding starts means there's always a reference point — "what was this supposed to do?" is always answerable. The task file also forces explicit acceptance criteria, out-of-scope declarations, and done notes, which prevent scope creep and clarify when a task is actually complete.

**Tradeoff accepted:** Overhead for tiny changes. Accepted — the discipline pays off on any task that spans more than one exchange.

---

## 6. Issue-before-commit as a hard rule

**Decided:** The GitHub issue must be created before any code is written. The issue number must be in the commit message.

**Rejected:** Creating issues retroactively after the work is done.

**Rationale:** Retroactive issues break the audit trail — the commit message references a number that didn't exist when the commit was made. The reverse order also forces clarity: creating the issue requires articulating what's being built and why before code exists. This catches scope problems early.

**Tradeoff accepted:** Adds a step before every coding session. Worth it — the discipline is exactly the kind of "slow down to go fast" practice that separates maintainable codebases from junkyard codebases.

---

## 7. Commit trailer stripping is aggressive, not selective

**Decided:** Strip all `Co-Authored-By`, `Signed-off-by`, `Made-with`, and "Generated with [tool]" trailers unconditionally.

**Rejected:** Stripping only AI-specific trailers, or making it opt-in.

**Rationale:** The commit history is a portfolio artifact. The goal is clean, human-authored-in-tone commits. Every AI tool injects these trailers by default, and there's no reliable way to distinguish "legitimate" from "injected" at the hook level. The aggressive strip is the right default — if someone genuinely wants to credit a co-author, they can use a custom format that doesn't match the stripped patterns.

**Tradeoff accepted:** Legitimate human co-author credits using standard trailer format would also be stripped. Acceptable for solo or small-team projects. Adjust `filter-commit-message-inplace.sh` if this matters in your context.

**Superseded 2026-11-07 by #589:** The filter now removes only known AI identities and tool footers. Human `Co-authored-by` and `Signed-off-by` trailers remain. Silent post-commit amendment is disabled by default because it changes an already-created commit's SHA; an unsigned commit may be auto-amended only with `RIG_POST_COMMIT_AUTO_AMEND=1`.

**Clarified 2026-11-10 by #594:** The auto-amend opt-in applies to ordinary unsigned commits. During rebase, cherry-pick, or revert, Git refuses amend while replaying. The post-commit hook warns that the footer remains and leaves the sequencer's history intact; users remove it after replay by amending HEAD or rewording older commits.

---

## 8. Verification requires in-container smoke tests, not just diff review

**Decided:** Any PR touching Docker, dependencies, or the service layer requires an in-container smoke test before committing.

**Rejected:** Trusting diff review to catch all issues.

**Rationale:** Diff review cannot catch: Python import errors (fail at runtime, not at edit time), missing packages (only surface when the container boots), Docker layer issues, or volume mount problems. These failures are invisible until deployment. The in-container requirement was added after real production regressions — it's the single rule that eliminated an entire class of "it works on my machine" bugs.

**Tradeoff accepted:** Slightly slower pre-commit workflow for affected PRs. Worth it — a blocked deployment is more expensive than 60 seconds of verification.

---

## 9. The global CLAUDE.md references the profile via a path variable

**Decided:** `[PROFILE_PATH]` is a placeholder substituted by `install.sh`, not a hardcoded path.

**Rejected:** Hardcoding `~/.your-ai-contexts/PROFILE.md` in the template.

**Rationale:** Different users may want their profile at different paths. The path also contains `~`, which doesn't expand reliably in all contexts. The install script resolves the absolute path at install time and substitutes it, so the installed `CLAUDE.md` always has a concrete path that works.

**Tradeoff accepted:** Requires the install script to run (can't just `cp` the template). Acceptable — `install.sh` is the intended installation method.

**Correction (2026-11-18):** This decision no longer describes shipped behaviour. The global template has no `[PROFILE_PATH]` placeholder, `install.sh` performs no such substitution, and no `~/.your-ai-contexts/PROFILE.md` file is created. Personal context now lives in the `## Personal context` section of the installed `~/.claude/CLAUDE.md`, which the global upgrade treats as user-owned. The original entry above is kept as the historical record.

---

## 10. Commit hooks and PostToolUse auto-stub PROGRESS.md for guarded agent commits

**Decided:** With active Rig Git hooks, `post-commit` reads final HEAD after any optional late-footer amendment and inserts a dated stub into the actual worktree's progress log for guarded agent commits. For a generated merge commit, `commit-msg` leaves a worktree-specific pending marker and `post-merge` claims it before reusing the same final-SHA logger. A manually completed merge runs `post-commit`, which clears its marker. In a hookless install, PostToolUse uses the matching pending approval and Git result to stub approved visible commits. Both stub writers hold the same `.progress.lock` as `bin/rig memory append-progress` across their duplicate check and atomic replacement, so shared external Rig storage retains concurrent commits. A supplied `RIG_SESSION_ANCHOR` is added to a stub header as a SID marker. These paths skip ordinary terminal commits and rebase/cherry-pick/revert replay commits. A guarded merge commit requires fresh approval even while `MERGE_HEAD` exists.

**Rejected:** Relying solely on the agent to update `PROGRESS.md` during wrap-up.

**Rationale:** Agents under time pressure or approaching a context limit routinely skip housekeeping. The auto-stub leaves a placeholder after a guarded agent commit. The stub is idempotent for the final SHA and clearly marked as auto-logged.

**Tradeoff accepted:** Commits without the explicit agent marker do not create a stub. That preserves ordinary human terminal behavior and means an untagged agent commit can lack a stub. Hookless PostToolUse can miss quiet Git output or a target it could not resolve. Pending markers are keyed by the provider's tool event ID; a provider that omits that ID falls back to a shared legacy marker, so overlapping legacy events can replace one another.

---

## 11. `--tracking` flag is orthogonal to `--target`

**Decided:** `--tracking repo|local|external|stealth` is a separate flag that sets the tracking mode independently of `--target` (which only sets the destination path).

**Rejected:** Using `--target` as the signal for tracking mode (i.e. "if `--target` is provided, use local tracking"), which was the original behaviour.

**Rationale:** The original coupling meant that any non-interactive install with `--target` would silently default to local tracking, even when the user intended stealth or external. Decoupling lets users run fully non-interactive stealth installs: `./install.sh --target <path> --tracking stealth --strategy merge`. The interactive prompt still exists when neither flag is provided.

**Tradeoff accepted:** One more flag to remember for scripted installs. Documented in `docs/agent-install.md` with full non-interactive examples.

---

## 12. Global layer now tracked by a separate upgrade manifest

**Decided:** The Claude global layer (`~/.claude/CLAUDE.md`,
`~/.claude/skills/`, `~/.claude/commands/`) has its own manifest file
(`~/.claude/.rig-global-manifest`) separate from the project-layer
`.rig/memory/.rig-manifest`. Generated Codex personal skills use the analogous
Codex global manifest at `~/.agents/.rig-global-manifest`.

**Rejected:** Re-using the project manifest for global files, or having no manifest for the global layer (leaving it unprotected from silent overwrites on upgrade).

**Rationale:** The global and project layers have different file locations and lifecycles. Sharing a manifest would conflate two unrelated sets of files. Without a global manifest, every upgrade run would either silently overwrite `~/.claude/CLAUDE.md` (losing user customizations) or never update it (leaving Rig rule changes undelivered). The separate manifest gives the same upsert/detect-customization behaviour for both layers.

**Tradeoff accepted:** Two manifest files to maintain. Acceptable — they are in different directories and the same `write_manifest_entry()` / `read_manifest_hash()` functions handle both (via temporary `MANIFEST_FILE` redirection).

---

## 13. Issue tracking is configurable per project with per-tracker commit ref enforcement

**Decided:** `issue-tracking: github|linear|trello|gus|none` controls the entire intake and commit workflow. The `commit-msg` hook validates the ref format for the configured tracker at every commit.

**Rejected:** GitHub-only enforcement (the original design), or treating all non-GitHub trackers as `none` (no enforcement).

**Rationale:** Real teams use Linear, Trello, GUS, and other trackers. The original GitHub-only gate would either force teams to set `issue-tracking: none` (losing all enforcement) or use GitHub issues in addition to their real tracker (double bookkeeping). Per-tracker enforcement extends the discipline — commit messages prove the ticket exists for whichever tracker the team uses.

**Tradeoff accepted:** Each new tracker type requires a regex pattern in `commit-msg` and handling in the `/task` intake wizard. Acceptable — the pattern is simple and each tracker has a well-defined ref format.

---

## 14. Python3 JSON parsing for hook input extraction over grep pipelines

**Decided:** Use `python3 -c "import json,sys; print(json.load(sys.stdin).get(...))"` to extract fields from JSON tool input in `pre-tool.sh`.

**Rejected:** `grep -o '"field_name":"[^"]*"' | head -1 | cut -d'"' -f4` — a grep pipeline that was the original implementation for `PATH_ARG` extraction.

**Rationale:** The grep approach silently fails on any path or command string containing an escaped quote character (`\"`). JSON paths like `"/some/path/with\"quote\"/file"` would produce an empty string, causing the path block and governance protection checks to silently skip. The python3 approach correctly handles all valid JSON input including edge cases, and is consistent with how `BASH_CMD` extraction was already implemented in the same file.

**Tradeoff accepted:** Requires python3 to be present on the host (it is on macOS ≥ 10.15 and most Linux distributions). On a system without python3, the extraction returns an empty string via `|| true`, which causes path checks to pass silently — the same failure mode as the grep approach on malformed input. Acceptable: python3 availability is a reasonable baseline for Claude Code environments.

---

## 15. PreCompact/PostCompact hooks for compact checkpoint — implemented in Sprint 4

**Decided:** Use the `PreCompact` and `PostCompact` hook events (shipped in Claude Code) to write and re-inject a compact checkpoint automatically. `pre-compact.sh` writes `.compact-checkpoint-${PPID}.md` before compaction; `post-compact.sh` re-injects it as `additionalContext` after.

**Update (#901):** That delivery assumption was wrong for the pinned 2.1.333 runtime. Both events discard `systemMessage`, `PostCompact` has no model-facing output at all, and only `PreCompact`'s plain stdout reaches the compaction summary. Current behaviour: `pre-compact.sh` writes the checkpoint and prints it on stdout as summary instructions; `session-start.sh` (`source=compact`) injects it as `additionalContext`; `post-compact.sh` is a deliberate no-op.

**Original decision (superseded):** This entry originally recorded that no pre-compaction hook existed and `/wrap` was the sole compaction safeguard. That was accurate at the time of writing (early 2026). Claude Code subsequently added `PreCompact` and `PostCompact` hook events, making automatic checkpoint handling possible.

**Rejected:** Timestamp-scoped checkpoints (`date +%Y%m%d-%H%M%S`) — less reliable if two compactions land within the same millisecond; leaks files on crash. Canonical shared `.compact-checkpoint.md` — second write clobbers first in concurrent sessions (the original gap this feature was designed to fill).

**Rationale:** `$PPID` (parent PID — the Claude Code process that spawned the hook) is stable across all hook invocations within a session. `pre-compact.sh` and `post-compact.sh` share the same PPID, so they can reliably find each other's files. `session-start.sh` (source=compact) falls back to `ls -t .compact-checkpoint-*.md | head -1` when no PPID-scoped file exists (new session after compaction has a different PPID).

**Consequences:** Compact checkpoints are now PPID-scoped and isolated per session. Concurrent sessions compacting simultaneously no longer clobber each other's checkpoint. `stop.sh` (handling the SessionEnd event) deletes the PPID-scoped checkpoint on close. The `/wrap` proactive-run rule in `CLAUDE.md` is still valid as a belt-and-suspenders safeguard.

---

## 16. One project-local `rig` dispatcher

**Decided:** Ship one project-local executable at `bin/rig`. Features attach as
subcommands: `rig doctor`, `rig session resolve`, `rig session-name set`,
`rig memory validate`, `rig codex`, and `rig claude`. The dispatcher also owns
`rig version`, `rig --version`, consistent help, and `--json` output for
scriptable commands.

**Rejected:** Independent top-level scripts for each feature and one globally
installed dispatcher shared by every project.

**Rationale:** One entry point gives users and automation a stable interface
and prevents independently built features from competing over executable names.
Keeping it project-local allows projects to safely use different Rig versions.

**Distribution contract:** `templates/project/bin/rig` installs to `bin/rig` in
both in-repository and stealth modes. Stealth mode excludes only `bin/rig`, not
the whole `bin/` directory. The executable is Rig-owned and manifest-tracked,
so upgrades replace an unchanged dispatcher while preserving customizations for
review. Successful help/version calls exit 0, usage errors exit 64, and reserved
stubs exit 69. With `--json`, scriptable commands emit one JSON object.

**Tradeoff accepted:** The dispatcher initially contains unavailable stubs.
Downstream tickets replace their reserved branch instead of introducing a new
entry point.

---

## 17. Provider-neutral contracts with explicit Claude and Codex adapters

**Decided:** Shared memory, rules, processes, task state, session records, and
CLI contracts are provider-neutral. Claude Code receives them through native
`CLAUDE.md`, slash commands, and `.claude` hooks. Codex receives the same intent
through supported instruction fallback, generated `.agents/skills`, and the
`.codex` hook adapter. Provider-native session IDs remain authoritative.

**Supersedes:** The product-level assumption in early decisions that The Rig is
Claude-only or supports one active session per project. Those entries remain as
historical rationale for the canonical Claude implementation; they are not the
current compatibility boundary.

**Rejected:** Independently maintained Claude and Codex workflows, renaming
concrete compatibility files to generic names, and pretending provider event,
tool, title, transcript, or storage semantics are identical.

**Rationale:** One shared contract prevents behavioral drift, while thin,
explicit adapters preserve each provider's documented mechanics. Exact native
identity also permits concurrent sessions and worktrees without branch, PID,
title, transcript, or singleton inference.

**Consequences:** Product and shared-workflow prose says “Claude Code and Codex”
on first mention and then “agent” or “provider.” Delivery syntax is shown as
Claude `/name` and Codex `$name`. Provider-specific files and historical incident
records remain explicitly labeled rather than mechanically neutralized.

---

## 18. Every GitHub issue gets a local task card, including fast-turnover follow-ups

**Decided:** Every GitHub issue gets a local task card in `tasks/backlog/`
(this project's external Rig state, not this git repo), moved to `tasks/done/`
on completion — including fast-turnover single-PR follow-ups discovered
mid-sprint, not just planned epics.

**Rejected:** Only give epics/planned multi-lane work a task card; let GitHub
issues alone track fast reactive fixes.

**Rationale:** During the 1.24.0 sprint, three follow-up issues found by a
pre-release review (#458, #462, #463) were fixed and merged within the same
session without ever getting a local task card — they were tracked live via
the GitHub issue and the coordinator's `ACTIVE_BATCH.md` instead, which
worked in the moment but left the task-card system as an incomplete record
after the fact. Letting GitHub-issue-only tracking apply to "fast" fixes
produces exactly this inconsistency — some issues have a full paper trail,
others don't, with no principled reason for the difference from a later
reader's perspective.

**Tradeoff accepted:** Slightly more overhead per reactive fix (one card to
create), in exchange for a consistent, complete local record that doesn't
depend on GitHub being the source of truth.

---

## 19. Backup-before-write is a structural invariant, and the "no manifest entry" precondition gets its own direct test

**Decided:** Two related hardenings, both prompted by the same investigation:

1. Every collision-path write in `install.sh`/`bin/rig` that could overwrite
   an existing file goes through a single choke-point function
   (`_upgrade_write`) that unconditionally backs up the destination first if
   it exists. No classification branch calls `cp` directly onto a possibly-
   existing destination anymore.
2. The `overwrite` strategy's user-owned-file protection — previously only
   triggered when a manifest entry existed and showed customization — now
   also treats a *missing* manifest entry as "cannot prove this is safe to
   replace," warning and defaulting to skip, exactly matching issue #140's
   original fix for the `upgrade` strategy.
3. Added the direct regression test that should have existed since #140: a
   user-owned file with real content and **zero** manifest entry, run
   through `merge`/`overwrite`/`upgrade` in turn, asserting it survives.
   Verified this test actually catches the bug by running it against the
   pre-fix `overwrite` branch first (failed), then the fix (passed).

**Rejected:** Leaving backup-before-overwrite as something each classification
branch decides for itself (the prior design — `if [[ -n "$base" ]]; then
backup_file ...; fi` repeated independently at ~10 call sites); leaving the
`overwrite` strategy's silent-replace-on-no-manifest-entry behavior in place
on the reasoning that "overwrite means overwrite" (rejected because the
strategy's own documented contract says "replace all **Rig-owned** files,"
never promising to blindly replace user-owned ones).

**Rationale:** A months-old, already-fixed installer bug (v1.10.0 → v1.10.1,
see `docs/lessons-learned.md` #14) destroyed real user content specifically
because one classification branch wrongly concluded "safe to overwrite, no
backup needed." Auditing every call site for the 1.25.0 hardening pass found
three more, currently-live instances of the same underlying class: the
`interactive` strategy's overwrite confirmation never called `backup_file` at
all; the `merge` strategy's settings.json path gated its backup call on
`$COLLISION_STRATEGY == upgrade`, a condition that can never be true inside
the `merge)` case, so it silently never fired; and the `overwrite` strategy
silently replaced a user-owned file whenever no manifest entry existed at
all — not merely missing a backup, but missing the entire warn/skip
protection. Separately, and more importantly: `git show 28b8756 -- tests/`
(the original #140 fix commit) is empty — that fix was never locked in by a
test, which is exactly why its damage went undetected on real projects for
months, and why the same bug class kept reappearing in new call sites
undetected by a 260+-test suite. Per-branch discipline for backup calls, and
relying on "tests still pass" instead of a test proving the specific
invariant, both kept reintroducing this same class of bug.

**Consequences:** Any new collision-handling branch added in the future must
route its write through `_upgrade_write` rather than calling `cp` directly,
and must treat a missing manifest entry on a user-owned file as unprovable-
safe, never as "no baseline recorded, so nothing to compare against, so
overwrite." `init_backup_dir()` already branches correctly per
`$COLLISION_STRATEGY` (transactional `.in-progress` dir for `upgrade`, a
plain timestamped dir for every other strategy), so none of this required
changes to the backup storage model itself — only to how consistently both
the backup call and the user-owned-file protection are invoked.

**Addendum (same PR, found by independent review before merge):** the initial
version of this hardening pass scoped its audit to the project-layer
collision strategies (`copy_file()`/`_copy_upgrade_existing()`) and missed
the global layer's parallel handler, `_copy_global_file_upgrade()` (used for
`~/.claude/CLAUDE.md` and global skills). That function hardcoded
`rig_owned_default=true` for every file it processes — correct for the
global skills files (whose `rel` paths like `skills/$name` don't match
`is_rig_owned()`'s patterns, so they need the forced default to stay
auto-updatable), but wrong for the global `CLAUDE.md`, which is the *same*
user-owned file class the `#14`/`#140` bug was originally about. A missing
global manifest entry took the unconditional-overwrite branch regardless of
`is_rig_owned("CLAUDE.md")` already correctly saying user-owned — reproduced
live before the fix (a hand-written global `CLAUDE.md` with no manifest was
silently replaced by the stock template on `--strategy upgrade`). Fixed by
adding an explicit `rig_owned_default` parameter to
`_copy_global_file_upgrade()` (default `true`, preserving the skills
behavior) and passing `false` from the `CLAUDE.md` call site specifically.
This is exactly the kind of gap "add tests, don't just trust the diff"
review is supposed to catch — worth remembering as the standing reason PR
review can't be skipped even when the diff already includes new tests for
the scope it claims to cover.

---

## 20. `/rig-surface-review`: a dev-only holistic pre-merge review, distinct from per-fix review

**Decided:** Added a new Rig-only, dev-internal command (`.claude/commands/
rig-surface-review.md`, mirrored to `.agents/skills/rig-surface-review/` —
never shipped to `templates/`) that dispatches one fresh-eyes review agent
per merge/release, explicitly briefed to ignore all prior findings and walk
the whole diff against the full combinatorial surface of what `install.sh`
actually does (layer × agent selection × tracking mode × strategy ×
optional components × install lifecycle stage), rather than chasing a
specific bug. Supports three scope modes: a specific PR/branch vs. its own
base, the accumulated state of `main` since the last release tag
(`--since-last-release`, the default with no argument), or a specific
PR/branch diffed from the last release tag instead of its own base (so a
pending parent PR can be checked against everything that will actually ship
alongside it, not just its own isolated diff).

**Rejected:** Relying solely on per-fix/per-PR review (the pre-1.24.0 norm)
plus one whole-branch review at the end. Both are still done and both still
matter, but neither is structurally capable of the thing this command does:
a pass with zero prior bug to anchor on, reasoning fresh about interaction
effects across flag combinations nobody was specifically thinking about.

**Rationale:** v1.24.0 shipped destructive regressions specifically because
every review that preceded it was reactive in this way. The retroactive
9-PR audit that produced this same release cycle's other fixes (see the
`chore/1.24.0-retro-audit` branch, PR #474) already went through nine
individual fix reviews and one whole-branch review — and this command's
first real end-to-end run *still* found a live, previously-undiscovered
data-loss bug that survived all of that plus 585+ passing CI tests (see
`docs/lessons-learned.md` #15). That result is the actual justification for
this command existing as a standing, reusable step, not a one-off.

**Consequences:** Run this before merging any branch touching `install.sh`/
`installer/*.py`/`templates/project/bin/rig`, and always before cutting a
release, in addition to (never instead of) `/pre-release-review` and normal
per-commit review. The command was itself validated the same way it asks
reviewers to work: four parallel test agents, each cold-reading the command
document with no design context, running its Steps 1–3 for real against
this repo and reporting friction; the ambiguities they hit (an unworkable
Step 3 exclusion criterion, a real correctness bug in branch-base
resolution, missing guidance on combining scope flags) were fixed before
the command's first real production run — self-review by the author alone
had already missed some of them.

---

## 21. Issue #473's doctor validation covers only 2 of 15 lessons-learned entries, deliberately

**Decided:** Issue #473 asked for `bin/rig doctor` to gain "post-upgrade
validation against known historical bug patterns," diffing issue #472's new
pre-flight snapshot against post-upgrade state. Scoped the implementation to
exactly 2 patterns — lesson #14 (a personalized file reverting to raw
template content) and lesson #15 (a symlink silently replaced by a regular
file) — both genuinely expressible as a before/after file diff. The other 13
entries in `docs/lessons-learned.md` were surveyed and explicitly excluded.

**Rejected:** Forcing all 15 (now 17) entries into some form of automated
check, including ones with no real file-content signature — worktree
confusion, hook mistiming, Docker volume shadowing, a migration table typo,
a FastAPI route-decorator gotcha. These are process/environment lessons, not
file-diffable patterns; any "check" for them would have been a weak
heuristic dressed up as coverage.

**Rationale:** Confirmed with the user before implementing, not a
unilateral scope cut. A registry that claims to cover "known historical bug
patterns" but silently no-ops or false-negatives on most of the patterns it
implies coverage of is worse than one that's honest about a narrower, real
scope — false confidence in a safety net is worse than no safety net.

**Consequences:** The two implemented checks
(`upgrade_pattern_blanked_file`, `upgrade_pattern_symlink_replaced` — see
`docs/customizing.md`'s "Verifying an upgrade" section) are genuinely
reliable, live-tested in both tracked and stealth/external tracking modes.
Future lessons-learned entries should be evaluated against the same bar
(is this genuinely expressible as a before/after file diff?) before being
added to this registry — resist scope pressure to "cover everything" at the
cost of check quality. The registry is embedded directly as Python data in
`templates/project/bin/rig`'s `doctor()` function rather than a separate
file under `installer/`, since `bin/rig` is a self-contained script with no
access back to the installer's own source repo once deployed to a target
project.

---

## 22. Historical merge bases are content-addressed, not version-addressed

**Decided:** The upgrade convergence resolver treats `base_revision` as an
ordering hint only. A historical merge base is accepted only when rendered
template content from the checked-out worktree or a reachable release tag hashes
to the manifest's recorded SHA256 baseline.

**Rejected:** Trusting `base_revision` as the lookup key for the merge base.

**Rationale:** Real downstream evidence showed legacy flat manifests and later
manifest metadata can name a version that is not the actual template baseline a
project has on disk. A version-keyed resolver would have resolved zero files in
that shape, even though matching historical content existed. Content equality is
the proof that a three-way base is safe; version metadata is useful only for
scan order and diagnostics.

**Consequences:** Tag reachability is load-bearing. On the reference
downstream-pilot blocker, automatic convergence resolves 5 of 16 customized
Rig-owned files and reports the other 11 as genuine overlapping edits. That
ceiling is intentional release evidence, not a claim that convergence unblocks
the rollout by itself.

---

## 23. Project conventions can vary without changing Rig-owned files

**Decided (owner approved 2026-11-17, issue #674):** Add four separately
implemented configuration choices while preserving current behavior when each
new setting is absent:

1. `git-remote: origin` selects the remote used for base fetches and reads.
   Branch pushes follow the branch's own upstream. A fork may therefore fetch
   from `upstream` and push its feature branch to `origin`.
2. `pr-host: github | none` defaults to `github`. With `none`, the ship workflow
   stops after push and gives manual PR instructions. GitHub CLI remains the
   supported automated PR host.
3. `pr-labels: on | off` is unset by default, which keeps today's stricter
   behavior: missing `type:`/`area:` labels are findings. With `off`, ship,
   post-merge, and metadata review omit `type:` and `area:` label actions. With
   `on`, a missing label produces a warning and is skipped instead of failing
   the PR edit.
4. Global installation honors `CLAUDE_CONFIG_DIR` and `CODEX_HOME`. The
   settings hook command uses the resolved absolute Claude configuration path.
   When the configuration directory changes, the upgrade falls back to reading
   an existing `$HOME/.claude` manifest instead of silently creating a second
   baseline.

**Rejected for this scope:** A fixed `origin` prerequisite, GitHub-only ship
flow for non-GitHub projects, mandatory `type:`/`area:` labels, hardcoded
provider configuration directories, a `RIG_INSTALLER_SRC` rename, configurable
label prefixes, and full GitLab or Bitbucket PR adapters. Configurable label
prefixes are a won't-fix under this decision; full multi-host adapters are
deferred until a user requests them.

**Rationale:** The current defaults work for existing GitHub projects, while
forks, other trackers, repositories without Rig's label taxonomy, and custom
provider configuration directories need explicit choices. Defaults matching
the current behavior keep existing installations stable. `RIG_INSTALLER_SRC`
already supplies an installer-source override; its documentation gap was
resolved in #672/#681 and needs no new implementation ticket.

**Consequences:** The four implementation changes are separately tracked in
#703 (base remote), #704 (PR host and templates), #705 (PR labels), and #706
(provider config directories). Each must verify
fresh install, upgrade from the previous release, generated Claude/Codex
guidance, and the relevant remote, label, or provider-directory edge cases.
This entry records the design; it does not claim that those settings are
implemented yet.

---

## 24. Provider support is capability-gated per surface, not per provider

**Decided (owner approved 2026-12-01, issue #752):** Treat each provider surface
as an independent capability with its own adapter, doctor check, fixture, and
documentation row. Describe a provider **as a whole** as neither "supported" nor
"at parity"; each surface is either proven for an exact version or explicitly
gated with the evidence that it is unavailable.

**Rejected:** A per-provider support boolean, and a single "parity" claim. Both
were wrong in each direction for OpenCode `2.4.2`: a boolean would have hidden
four working capabilities and implied two the runtime forbids.

**Rationale:** OpenCode `2.4.2` accepts generated commands and skills, enforces
pre-write denial, exposes native session identity (including parentage for
derived sessions), and emits lifecycle events — but it has no durable shutdown
signal and no Rig-owned global destination. The four surfaces (delivery,
enforcement, identity, observation) also fail independently, so one broken
adapter should not invalidate the others.

**Consequences:** Every capability needs a pinned fixture before it is claimed,
and every unproven surface must appear in doctor, the parity matrix, and user
docs. "Not exposed by this version" is a valid, closable outcome and must be
recorded rather than left as pending work. Claims are version-scoped: V1 and V2
are separate contracts, and no result transfers between them. Provider-level
prose such as "supports Claude Code and Codex" refers to installed tiers, not to
surface-equivalence; where it could be read as a parity claim it is documentation
debt to reconcile.

---

## 25. A command wraps a CLI operation only when someone would ask for it in workflow language

**Superseded by decision 26 (2026-12-01).** The policy below was reversed by the owner in favour of exposing the CLI as skills. Kept for the reasoning about delivery cost, which still constrains how the wrappers are built.

**Decided (2026-12-01, issue #802):** `bin/rig` remains the provider-neutral contract for deterministic operations, and a command or skill is added only when a person or agent would ask for the operation in natural language and needs an agent-facing contract. A wrapper is a thin adapter: it resolves the repo, calls the CLI with `--json`, and renders the result. It never reimplements discovery.

**Applied:** `/rig-sprint` and `/rig-connector-preflight` already follow this shape. #802 adds one `/rig-sessions` router covering seven session verbs rather than a command per verb. Internal substrate (`session resolve`, `session retrofit`, `session obligation`, `session-name set`, the `memory` verbs, `pr review-metadata`) and launchers (`rig codex`, `rig claude`, `rig version`) stay CLI-only and are documented as internal or direct rather than wrapped.

**Rejected:** Converting every subcommand to a skill or slash command. Each wrapper must be delivered and kept in sync across Claude Code, Codex, and OpenCode; for an operation with no judgment in it, that is three surfaces of drift and no added capability, because the model can invoke the CLI directly.

**Rationale:** A real session asked to "list my sessions" guessed at `session:index` and then fell back to `session list` — not because the CLI was wrong, but because nothing gave it an agent-facing contract and `/rig-help` mixed CLI rows into a table of slash commands. The gap is discoverability, not capability.

**Consequences:** Wrapping is the exception, so the decision must name what is *not* wrapped, or the omission looks like debt. `/rig-help` separates slash commands from directly run CLI verbs, and a test asserts that every documented `bin/rig` invocation names a subcommand that exists.

**Scoping consequence (same issue):** user-facing index commands default to the current project rather than the machine. A machine-wide query exits non-zero when *any* scanned scope has errors, so one unrelated project with a malformed record makes an otherwise successful index look like a failure to every caller. Machine-wide search stays available as an explicit flag, and the wrapper explains a non-zero exit instead of reporting it as a crash.

---

## 26. The CLI is the implementation; skills are the front end

**Decided (owner direction 2026-12-01, issue #805):** Expose the CLI as skills for convenience and UX. A person or agent should be able to reach any `bin/rig` verb through a skill, and no flag may become unreachable in the process.

**Supersedes:** Decision 25's rule that a wrapper is added only when someone would ask for the operation in workflow language. That policy optimized for surface count; the owner's judgment is that discoverability and rendering are worth the surface.

**Structure:** Two layers.
1. `/rig-do <verb> [args...]` — a universal passthrough. Forwards every argument and flag verbatim, injects `--json` only for verbs that support it and only when the caller did not choose an output mode, and delegates `--help` to the CLI. This layer alone makes 100% of the CLI reachable.
2. Curated commands for high-frequency verbs (`/rig-sessions`, `/rig-doctor`, `/rig-worktree`, `/rig-memory`, `/rig-task-inventory`, `/rig-version`), each a thin adapter. The five added with decision 26 carry a `-- <raw args>` escape hatch; `/rig-sessions` predates the policy and routes only the arguments in its table.

**Invariants that preserve capability:**
- No CLI verb is removed or deprecated, and no flag loses its meaning.
- Hooks and other commands keep calling `bin/rig` directly. A hook cannot invoke a skill, so wrapping must never become the only path.
- A curated command documents the flags it uses and forwards everything after `--` untouched.
- Name collisions are resolved by keeping both: `/rig-sprint` is the planning workflow, `rig sprint` is durable sprint state via `/rig-do sprint`. No existing command is renamed to make room.
- Launchers (`rig claude`, `rig codex`) are not wrapped — a skill cannot start the session it runs in — and `/rig-do` prints the resolved command instead of executing it.

**Consequences:** The earlier objection was three delivered surfaces per wrapper. That cost is real and is paid automatically by the Codex and OpenCode generators, so the constraint is that every new command stays a thin adapter whose body is one CLI call plus rendering. A wrapper that grows its own logic is the failure mode to review for.

---

## 27. The review loop ships as commands with an inline poller, not a new `bin/rig-watch` launcher

**Decided (2026-12-03, issue #825):** Ship the review loop as three commands —
`/rig-watch`, `/rig-redteam`, and an extended `/rig-review` — and carry the
poller as a self-contained shell block inside `/rig-watch`. Do **not** add a
`bin/rig-watch` launcher or a `rig watch` verb in this change. The obligation
record lives in the owning task card's `## Review obligation` section, not in a
new Rig memory file and not in a tracker write.

**Rejected — a new `templates/project/bin/rig-watch` launcher.** A project
launcher is not a standalone file here. `install.sh` enumerates bin launchers
twice: `is_rig_owned()` decides whether an upgrade treats a changed launcher as
a Rig artifact or as user-owned (an unlisted one is reported as user-owned), and
the pre-flight snapshot list decides what a failed install can restore (an
unlisted launcher is not backed up). Both lists live in `install.sh`, which this
change does not own. Shipping the file without them installs something upgrades
misreport and recovery omits — worse than not shipping it in this change.
Worktree bootstrap needs no edit: it picks up `bin/*` entries from the installed
manifest at runtime.

**Rejected — a `rig watch` verb.** It would invent a verb and duplicate
`rig pr`'s boundary for a loop whose state is conversational (which PRs are
being watched, at which reviewed SHA). Decision 26 says the CLI implements
durable project state; a poll over `gh pr checks` is not durable state, and the
task card already is.

**Rejected — depending on an OpenCode automation or a provider tick.** The
acceptance criterion is that no shipped command requires one. A tick is
harness-specific; the poller is the portable core and runs anywhere `bash`,
`gh`, and `python3` exist.

**Rejected — `gh pr checks --watch` alone.** It has no multi-PR queue, no
timeout, no JSON output, and prints every poll rather than one line per change,
so it cannot drive the "act only on settle" rule.

**Rationale:** The loop's value is the discipline, not the executable: poll,
act on settle, re-review a moved head, merge only the reviewed commit. A
`gh`-based poller inside the command delivers that to all three providers with
no installer change and no new surface to keep in sync. The task card is the
durable record the next session already reads.

**Consequences:** If a downstream project wants a script, the poller block is
complete and can be pasted into `bin/rig-watch` locally; promoting it to a
shipped launcher is a separate change that must include the installer
classification, pre-flight snapshot, upgrade provenance, and worktree-bootstrap
entries together. `/rig-watch` reports that it cannot poll non-GitHub trackers
rather than pretending the loop ran.

---

## 28. Codex global brain is a Rig-owned file behind one managed pointer block

**Decided (2026-12-05, #828 slice 2):** The Codex global instruction layer is a
Rig-owned brain at `$CODEX_GLOBAL_ROOT/rig/global.md` (`$CODEX_HOME/rig/global.md`
when `CODEX_HOME` is set, else `~/.agents/rig/global.md`) plus one managed block
in the user-owned `$CODEX_HOME/AGENTS.md` (default `~/.codex/AGENTS.md`). The
block carries the resolved absolute brain path, the resolved `rig-rules/`
directory, a must-read-first line, and a stable brain marker. The four global
on-demand rule files are mirrored under the Codex root as `rig-rules/` and
manifest-tracked, so a machine without the Claude config root is not pointed at
a directory that does not exist.

**Merge contract.** Absent markers append the block with one blank line and
preserve the file's existing final-newline state and line endings. Exactly one
balanced pair is replaced inclusively. Duplicate, unbalanced, or out-of-order
markers refuse the write, leave the bytes untouched, and fail the run. Every
byte outside the block is preserved; the file is never manifest-tracked as a
whole. `--global-agent none` leaves the block and brain in place (no-delete
rule) and doctor reports the stale layer as advisory. `AGENTS.override.md`,
`config.toml`, `prompts/`, global hooks, and trust state are never written;
`AGENTS.override.md` is reported as an advisory shadow because it wins.

**Source of truth.** The brain is a provider-neutral copy of the 188-line Claude
brain (`templates/global/CLAUDE.md`), not a single-sourced artifact yet.
`tests/test_828_codex_global_brain.bats` requires every section to stay
word-for-word after normalizing the Codex `$rig-` sigil to Claude's `/rig-`,
with an explicit allowlist for `## Context profile` and `## On-demand rules` —
the two sections that name provider-specific file layout. A new provider-specific
section must be reviewed and added to that allowlist, not drift silently.
Single-sourcing remains a later change because it would rewrite the file #835
just migrated and widen this slice into the Claude layer.

**Proof, not file existence.** The live, version-pinned test runs
`codex debug prompt-input` and requires the pointer block's marker in the
injected instructions; creating `AGENTS.override.md` with a different marker
must remove it. This proves the managed block is injected from
`$CODEX_HOME/AGENTS.md` and that the override shadows the block. The non-live
install test separately asserts that the block's absolute brain path resolves to
the installed brain. Neither test proves Codex loaded the brain body — Codex has
no include directive, so the block instructs the agent to read the brain on
demand. The live test pins `codex-cli 0.174.0` (the observed release) and skips
on any other version, including a CI image with a different one; it never
asserts a newer release's behaviour. Doctor proves file existence, block
integrity, path resolution, and hash tracking only; it never claims the brain
was loaded.

**Rejected — an inline brain inside `AGENTS.md`.** It would put 13 KB of
placeholder text in a file the user personalizes and produce a large diff on
every brain edit. **Rejected — a second manifest root at the instruction root.**
It would duplicate orphan, upgrade, rollback, and doctor machinery for one file.
**Rejected — docs-only.** It does not give a Claude-less Codex user the global
identity, hard rules, or memory discipline.

**Consequences.** `installer/capabilities.v1.json` gains
`global-codex-context` with a `contains` smoke on the pointer marker, so the
postflight is no longer vacuous for a Codex global install. The capability
checker resolves the Codex manifest root and instruction root separately, and
install.sh smokes each selected provider against its own root. Doctor adds
`codex_global_brain` (fail when selected and missing/broken; advisory when
customized or preserved) and `codex_global_brain_shadowed` (advisory).

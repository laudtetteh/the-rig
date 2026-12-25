# Rig tips

Rig tips are short, deterministic suggestions that teach one workflow at the
moment its evidence appears. They are product text, not documentation the agent
reads later: delivery is capped at one tip per turn, and only by the providers
with a verified injection path.

## Delivery and cadence

- **Claude Code** and **Codex** receive tips through their session-start hook
  and, mid-session, through the `UserPromptSubmit` hook. Invocations render as
  `/rig-x` and `$rig-x` respectively. A session start may deliver one tip even
  when `CONTEXT_SNAPSHOT.md` is absent; only the snapshot block is skipped.
  Session start and the first prompt share one turn: a tip delivered at session
  start consumes that turn's marker at the first prompt and suppresses a second
  delivery, leaving the next candidate unspent for the next prompt.
- **OpenCode** receives tips through the project `rig-lifecycle` adapter at the
  first model request of a user session, using the verified `context` hook's
  mutable `system` parts. Invocations render as `/rig-x`. Because that channel
  is model-facing, the injected part carries the same relay instruction Claude
  Code and Codex use and prepends one `💡 ` marker, so the next assistant
  message presents a single line — `💡 Rig tip (<category>): <unchanged body>` —
  with no second label; the catalog body itself is unchanged. The adapter attempts
  once per native session per process, skips `parentID` children (subagents)
  but not user forks, delivers only on the tested 2.4.2 standalone `context` path; on the pinned 2.5.0
runtime tips stay off until the fresh-load probe passes. It runs the catalog
locally with a 2 s bound, injects only
  catalog copy, and writes the sentinel only after the part reaches `system`.
- `rig doctor`'s `opencode_plugin_import_parity` check verifies every shipped
  OpenCode plugin's named imports resolve to exports in its sibling `core.mjs`
  module. A missing export fails doctor with the plugin, export, and module
  named and is recorded as `--explain` evidence; without it, a mismatched pair
  silently unloads the plugin and the tip adapter never runs.
- Selection sources are `startup`, `resume`, `prompt`, and `fork`. At most
  **one** tip is delivered per turn: a session start delivers at most one, and
  `UserPromptSubmit` delivers one per prompt while deferring the rest. A
  deferred candidate keeps its sentinel unspent and waits for the next prompt.
  The catalog priority decides which one wins. A `UserPromptSubmit` probe that
  emits no tip is throttled for ten minutes (`RIG_TIP_PROMPT_THROTTLE_SECONDS`);
  a delivered tip clears that throttle so the next prompt may probe at once for
  the deferred candidate.
- Selection and marking are separate: `select_contextual_tip` returns a
  candidate without writing anything, and the sentinel is written only after
  the provider-facing context was emitted. A failed emit leaves the tip
  eligible for a later session.
- A selected and delivered tip writes a one-time sentinel at
  `$RIG_DIR/memory/tips/.tip-<id>-shown` and is not shown again for 30 days.

Tips use only local evidence: memory files, Git history, task files, the install
manifest, and provider command files. There are no network calls and no project
content is evaluated as shell.

## Entry points

Ask for the catalog directly. The script resolves the repository and
`$RIG_DIR` itself, including external and stealth layouts:

```bash
bash "$RIG_DIR/contextual-tips.sh" --list
bash "$RIG_DIR/contextual-tips.sh" --show debug-errors
bash "$RIG_DIR/contextual-tips.sh" --mark debug-errors    # record delivery
bash "$RIG_DIR/contextual-tips.sh" --reset debug-errors   # one tip
bash "$RIG_DIR/contextual-tips.sh" --reset                # all tips
```

`--list` prints `id`, category, priority, state, and the provider-rendered copy
for every tip. State is one of `idle`, `evidenced`, `shown`, or a `+suppressed`
combination; listing, `--show`, and `--mark` never select a tip. `--show`,
`--mark <id>`, and `--reset <id>` exit `4` when the id is not in the catalog, a
known id whose sentinel is already absent resets nothing and exits `0`, and
`--mark` exits `5` when the sentinel cannot be written. `/rig-help` documents
the same commands.

## Controls

| Control | Effect |
|---|---|
| `$RIG_DIR/memory/.rig-tips-disabled` | Disable all tips for this project. Create the file; delete it to re-enable. |
| `$RIG_DIR/memory/tips/.tip-<id>-shown` | Per-tip one-time sentinel. Remove it to make one tip eligible again. |
| `$RIG_DIR/memory/tips/.tip-turn-*` | Per-turn cap marker: session start delivered a tip for the current turn. The first prompt consumes it without selecting, so the turn shows one tip and the next prompt can show the deferred candidate. |
| `$RIG_DIR/memory/tips/.tip-attempt-*` | No-tip probe throttle marker; after a probe that emitted no tip, the next mid-session evidence check waits ten minutes. |
| Remove `$RIG_DIR/memory/tips/` | Reset every tip and the per-turn and throttle markers. |
| `RIG_TIP_RESET_SECONDS` | Override the 30-day re-eligibility window (tests and debugging). |
| `RIG_TIP_PROMPT_THROTTLE_SECONDS` | Override the ten-minute mid-session no-tip probe interval (tests and debugging). |

## Trigger model

Each catalog row pairs one evidence function with one suppression function:

- **Evidence** is a specific, verifiable local fact, for example "the newest
  pull-request merge is not recorded in `PROGRESS.md`" or "an active task card
  has an open review-obligation row". Evidence is never a guessed intent.
- **Suppression** hides a tip when its command is not installed for any
  provider, or when the memory files show the command was already invoked.
- **Sensitivity** is tuned only where a deterministic signal exists. The review
  tip, for example, now requires at least one committed file change and a clean
  working tree instead of a fixed two-commit count: two empty commits no longer
  count as reviewable, and a half-finished dirty tree does not either.

A tip that can fire on a false positive is a bug in the catalog, not noise to
tolerate. Add evidence only when the statement it makes is literally checkable
in the project.

## Coverage matrix

All three providers share this catalog and this matrix: a row's evidence and
suppression behave identically, and a delivered tip renders with the active
provider's invocation form. OpenCode applies the matrix at the first model
request of a user session, once per session per process; `parentID` children
(subagents) are skipped and user forks are not. Claude Code and Codex also
re-check the matrix during a session through `UserPromptSubmit`, under the
one-tip-per-turn cap and the no-tip probe throttle; a candidate deferred by the
startup tip waits for the next prompt.

Every shipped command has either a tip or a recorded reason it does not. "No
tip" entries are deliberate: they are either user-initiated with no local
trigger, network-dependent, or covered by a broader tip.

| Command | Disposition |
|---|---|
| `/rig-audit-claims` | No tip: verification follows a claim; no local signal separates audited from unaudited work. Listed in `/rig-help`. |
| `/rig-capture` | No tip: the trigger is a command about to produce large output, which no local file records before it runs. |
| `/rig-connector-check` | No tip: needs a declared connector and a network probe. |
| `/rig-debug` | `debug-errors` — a dated entry exists in `ERRORS.md`. |
| `/rig-cli` | `do-passthrough` — memory shows a direct `bin/rig` invocation. |
| `/rig-doc-write` | `feature-docs` — indexed feature docs exist. |
| `/rig-doc-list` | `feature-docs` — indexed feature docs exist. |
| `/rig-self-doctor` | `doctor-settings` — `.claude/settings.json` is not valid JSON. |
| `/rig-doc-load` | `feature-docs` — indexed feature docs exist. |
| `/rig-self-feedback` | `rig-self-feedback` — a dated entry exists in `RIG_GAPS.md`. |
| `/rig-handoff` | `wrap-status` — `PROGRESS.md` is newer than the snapshot. |
| `/rig-help` | No tip: this is the discovery surface itself. |
| `/rig-kickoff` | `kickoff-pending` — a brief exists and no work is recorded. |
| `/rig-lanes` | `lanes-board` — two or more branches have unpushed commits and no current lanes board. |
| `/rig-learn` | `learn-repeated` — two or more dated entries in `ERRORS.md`. |
| `/rig-memory-check` | `memory-markers` — the snapshot lost its Last updated marker. |
| `/rig-next` | `wrap-status` — `PROGRESS.md` is newer than the snapshot. |
| `/rig-post-merge` | `post-merge-recent` — a recent PR merge is absent from `PROGRESS.md`. |
| `/rig-review-release` | No tip: release-cycle projects only; the release checklist owns that moment. |
| `/rig-self-improve` | No tip: opt-in `--contribute`; `/rig-self-feedback` covers observed friction. |
| `/rig-explore` | No tip: user-initiated research, with no local event that marks a researchable gap without guessing. |
| `/rig-redteam` | `redteam-scale` — the branch changes at least 400 lines against its base. |
| `/rig-doc-refresh` | `feature-docs` — indexed feature docs exist. |
| `/rig-review-diff` | `code-review` — a non-base branch has committed changes and a clean tree. |
| `/rig-review-pr-comments` | No tip: needs a PR with review comments (network). `/rig-watch-ci` covers the polling moment. |
| `/rig-execute` | `task-run-ship` — a task file is active. |
| `/rig-session-name` | `session-name` — the repository has committed work. |
| `/rig-session-retention` | No tip: provider session state is not local Rig evidence, and reading provider transcripts or SQLite databases is out of scope. |
| `/rig-sessions` | `session-records` — two or more durable session records exist. |
| `/rig-ship` | `task-run-ship` — a task file is active. |
| `/rig-skills` | `skills-inventory` — a hand-maintained Codex skill is installed. |
| `/rig-sprint` | `sprint` — `PROGRESS.md` references three or more distinct issues. |
| `/rig-status` | `wrap-status` — `PROGRESS.md` is newer than the snapshot. |
| `/rig-loose-ends` | `sweep-done-task` — a task moved to `tasks/done` after the last `PROGRESS.md` write. |
| `/rig-task` | `task-tracking` — multiple sessions exist with no active task. |
| `/rig-self-task-status` | No tip: install/upgrade diagnostics; `/rig-self-doctor` covers the moment. |
| `/rig-self-upgrade` | `upgrade-interrupted` — an upgrade left a recovery journal or conflict report. |
| `/rig-verify` | No tip: there is no local signal that separates unverified from verified work, and `/rig-ship` already surfaces the ship moment through `task-run-ship`. |
| `/rig-self-version` | `version-unknown` — the installed `VERSION` file is missing. |
| `/rig-vibe` | No tip: switching the voice is a deliberate user action; no local evidence reveals a moment when the switch is needed. |
| `/rig-watch-ci` | `watch-obligation` — an active task has an open review obligation. |
| `/rig-worktree` | `worktree-linked` — the repository root is a linked worktree. |
| `/rig-session-end` | `wrap-status` — `PROGRESS.md` is newer than the snapshot. |

When a wave has more than two open PRs and you are about to poll a third PR by
hand, run `/rig-watch-ci --board --once` for one classification pass. This is a
manual usage tip; the session-start catalog does not infer the open GitHub board
from local files.

Two capabilities have tips without owning a single command row, and one more
row records why the tips themselves have none:

| Capability | Disposition |
|---|---|
| Project docs index | `project-docs-index` — `docs/` exists without `docs/INDEX.md`. |
| Customization | `customized-rules` — an installed rule file no longer matches its manifest hash. |
| Feature tips themselves | No tip: `/rig-help` and this document are the entry points. |

## Customization tip

The customization tip fires only when the installer's own signal says a file was
customized: a shipped `$RIG_DIR/rules/` file no longer matches the SHA256 in
`$RIG_DIR/memory/.rig-manifest`. It points at
[`customizing.md`](customizing.md) and states what the installer actually does
with a customized Rig-owned file: `/rig-self-upgrade` reports the difference and
merges it, and a rollback restores only paths the upgrade changed. The tip does
not claim that every project should customize, and it stays silent when no
portable SHA256 tool is available rather than guessing.

## Adding a tip

A new or materially changed user-facing capability decides in the same change
whether it deserves a tip. The change records either:

- `tip added/updated: <id>, trigger <evidence>` — exact invocation for the
  active provider, specific local evidence, no false-positive case; or
- `no tip: <reason>` — internal-only, not discoverable, or already covered by a
  tip the change keeps accurate.

A tip needs focused tests for its evidence, its suppression, and its
false-positive case. A "no tip" without a reason is not a pass.

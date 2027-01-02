#!/usr/bin/env bats
#
# tests/test_brain_injection_budget.bats — #798 and #799
#
# #798: the always-on global brain is a small core (identity, hard rules,
# command routing, context loading) plus on-demand rule files under
# ~/.claude/rig-rules/, referenced by instruction — never `@`-imported, which
# would inline them and defeat the split. This file pins the line/byte ceiling,
# checks index integrity, and proves fresh install, v1.32.1 upgrade, both global
# manifests, and `rig doctor` coverage.
#
# #799: explanation and rationale live in HTML comments (stripped before
# injection) while directives stay live. The proof is a sentence-unit diff:
# every unit extracted from the pre-change templates must still be live, or be
# on the reviewed move list and still present in the raw file (i.e. in a
# comment). Rewording, deleting, or silently commenting a directive changes the
# diff and fails the test.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
GLOBAL_BRAIN="$REPO_ROOT/templates/global/CLAUDE.md"
PROJECT_BRAIN="$REPO_ROOT/templates/project/CLAUDE.md"
CODEX_GLOBAL_BRAIN="$REPO_ROOT/templates/global/rig/global.md"
GLOBAL_RULES="$REPO_ROOT/templates/global/rig-rules"
UNIT_HELPER="$REPO_ROOT/tests/brain-units.py"
PRE_UNITS="$REPO_ROOT/tests/fixtures/brain-units-pre-798.txt"
MOVED_UNITS="$REPO_ROOT/tests/fixtures/brain-units-moved-pre-798.txt"

# Measured on the split commit. Ceilings sit just above the measured injected
# size and far below the pre-split 16,859 B (global) and 16,311 B (project).
# #701 added the task-intake policy and its command-routing deferral; both
# ceilings were re-measured with that reviewed addition (254 live lines /
# 13,893 B project; 13,993 B global) and stay a drift guard, not an open
# budget. #967 re-measured the global brain at 117 live lines / 14,144 B after
# the compaction instruction was corrected to capture state instead of running
# a full wrap mid-task; the global ceiling moves to 14,300 B for that reviewed
# wording and stays a drift guard.
# #1074 adds one measured ``**Rig voice.**`` pointer to each brain (240 B
# block ceiling below): global 118 live lines / 14,362 B, project 257 live
# lines / 13,982 B, Codex global 195 raw lines / 14,469 B. The ceilings move by
# that measured block plus a small drift guard; the block itself is pinned.
# #1113 replaced the global brains' retired multiple-choice sentence with a
# self-contained one: global 118 live lines / 14,415 B, project 258 live lines
# / 14,020 B (one added decision-rule pointer). #1146 renamed commands across
# both brains: global 118 live lines / 14,467 B, project 258 live lines /
# 14,043 B. The global ceiling moves by the measured 52 B rename delta to
# 14,502 B; both remain drift guards. #1171/#1173 clarified the per-worktree
# sentinel path and separate-call sequence: global 118 live lines / 14,691 B;
# the ceiling moves to 14,726 B with the same small drift guard.
# #1215 replaced bare marker-existence brain rules with the shared
# `rig session obligation status --json` marker-state contract: global 118
# live lines / 14,783 B, project 258 live lines / 14,135 B. Both ceilings move
# by the measured change plus the same small drift guard.
GLOBAL_BYTE_CEILING=14820
PROJECT_BYTE_CEILING=14170

# #966: command and process bodies are agent instructions read in full, and the
# largest keep growing. Splitting /rig-session-end and /rig-self-upgrade is deferred
# (#807 item 8), so these ceilings are a regrowth guard, not a target budget.
# Measured on main a410ddf when this guard landed: the tallest command is
# rig-session-end.md at 123,331 B and the tallest process is UPGRADE_WORKFLOW.md at
# 66,608 B. Each ceiling adds ~5% headroom (about one ordinary edit) because
# the measured growth is real: the 2026-12-03 audit recorded rig-session-end.md at
# 51,190 B and rig-self-upgrade.md at 94,016 B. A body that crosses its ceiling must
# be split — or the ceiling raised deliberately in review — never grown past by
# appending.
COMMAND_BYTE_CEILING=130000
PROCESS_BYTE_CEILING=70000

@test "always-on brain templates stay inside the injection budget (#798/#799)" {
  run python3 - "$GLOBAL_BRAIN" "$GLOBAL_BYTE_CEILING" "$PROJECT_BRAIN" "$PROJECT_BYTE_CEILING" <<'PYEOF'
import re
import sys

global_path, global_bytes, project_path, project_bytes = sys.argv[1:]
comment = re.compile(r"<!--.*?-->", re.S)


def measure(path):
    raw = open(path, encoding="utf-8").read()
    live = comment.sub("", raw)
    lines = [line for line in live.splitlines() if line.strip()]
    return len(raw.splitlines()), len(lines), len(live.encode("utf-8"))


problems = []
for path, ceiling in ((global_path, int(global_bytes)), (project_path, int(project_bytes))):
    raw_lines, live_lines, live_bytes = measure(path)
    print("%s: raw %d lines, live %d lines, live %d bytes" % (path, raw_lines, live_lines, live_bytes))
    # #798: the shipped template is the file this issue changes; Anthropic's
    # memory-file guidance targets under 200 lines, and the template itself is
    # the literal shipped artifact. Comments count toward the raw file, so the
    # core keeps its maintainer notes few.
    if path == global_path and raw_lines > 200:
        problems.append("%s is %d raw lines, over the 200-line ceiling" % (path, raw_lines))
    # The project brain keeps much more prose in comments, so only its
    # injected text is capped (measured 257 lines at #1074).
    project_line_ceiling = 260
    if path == project_path and live_lines > project_line_ceiling:
        problems.append("%s injects %d lines, over the %d-line ceiling" % (path, live_lines, project_line_ceiling))
    # Bytes are the real injected cost; a line-only cap can be gamed by joining
    # lines, so the byte ceiling guards the same budget.
    if live_bytes > ceiling:
        problems.append("%s injects %d B, over the %d B ceiling" % (path, live_bytes, ceiling))

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PYEOF
  [ "$status" -eq 0 ]
}

@test "the voice pointer is one measured block in every brain (#1074)" {  run python3 - "$GLOBAL_BRAIN" "$PROJECT_BRAIN" "$CODEX_GLOBAL_BRAIN" <<'PY'
import pathlib
import re
import sys

limit = 240
marker = "**Rig voice.**"
required = ("narration only", "errors", "CLI/JSON", "commits, PRs, and tickets stay plain")
problems = []
for path in sys.argv[1:]:
    text = pathlib.Path(path).read_text(encoding="utf-8")
    live = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    if live.count(marker) != 1:
        problems.append("%s: expected exactly one live voice pointer, found %d"
                        % (path, live.count(marker)))
        continue
    start = live.index(marker)
    line_start = live.rfind("\n", 0, start) + 1
    if live[line_start:start].strip() == "-":
        end = live.find("\n", start)  # one bullet
    else:
        end = live.find("\n\n", start)  # one paragraph
    block = live[start:end if end >= 0 else len(live)].strip()
    normalized = " ".join(block.split())
    for phrase in required:
        if phrase not in normalized:
            problems.append("%s: voice pointer is missing %r" % (path, phrase))
    size = len(block.encode("utf-8"))
    if size > limit:
        problems.append("%s: voice pointer is %d B, over the measured %d B block guard"
                        % (path, size, limit))
if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PY
  [ "$status" -eq 0 ]
}

@test "command and process bodies stay inside the measured size ceiling (#966)" {
  run python3 - "$REPO_ROOT" "$COMMAND_BYTE_CEILING" "$PROCESS_BYTE_CEILING" <<'PYEOF'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
limits = (
    ("templates/project/.claude/commands", int(sys.argv[2])),
    ("templates/project/.rig/processes", int(sys.argv[3])),
)

problems = []
for relative, ceiling in limits:
    bodies = sorted((root / relative).glob("*.md"))
    if not bodies:
        problems.append("%s holds no bodies to measure" % relative)
    for path in bodies:
        size = path.stat().st_size
        if size > ceiling:
            problems.append(
                "%s is %d B, over the %d B ceiling" % (path.relative_to(root), size, ceiling)
            )

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PYEOF
  [ "$status" -eq 0 ] || { printf 'size ceiling check failed:\n%s\n' "$output" >&3; return 1; }
}

@test "on-demand rules are reached by instruction, never by @ import (#798)" {
  run python3 - "$GLOBAL_BRAIN" "$GLOBAL_RULES" <<'PYEOF'
import pathlib
import re
import sys

core_path, rules_path = sys.argv[1:]
core_raw = pathlib.Path(core_path).read_text(encoding="utf-8")
core = re.sub(r"<!--.*?-->", "", core_raw, flags=re.S)
indexed = set(re.findall(r"`rig-rules/([a-z0-9-]+\.md)`", core))
shipped = {path.name for path in pathlib.Path(rules_path).glob("*.md")}

problems = []
for missing in sorted(indexed - shipped):
    problems.append("core indexes %s but the file is not shipped" % missing)
for orphan in sorted(shipped - indexed):
    problems.append("%s ships but the always-on core never points at it" % orphan)
if not indexed:
    problems.append("the always-on core indexes no on-demand rule files")

if "the Rig rules directory" not in core:
    problems.append("the core does not name the Rig rules directory")
if "$CLAUDE_CONFIG_DIR/rig-rules/" not in core:
    problems.append("the core does not resolve the Rig rules directory from CLAUDE_CONFIG_DIR")

# The failure mode this guards: an import inlines the file with the importing
# brain, so an "@-imported" on-demand rule is still always-on (#798). An import
# can be inline ("See @~/.claude/rig-rules/workflow.md"), so scan every live
# line outside fences and inline code spans, not just line starts (#798 review,
# D5).
def inline_imports(text):
    found = []
    in_fence = False
    for line in text.splitlines():
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        outside_code = re.sub(r"`[^`]*`", "", line)
        if re.search(r"@\S*rig-rules/", outside_code):
            found.append(line.strip())
    return found

# Non-vacuous self-check: an inline import must be caught, and a backticked
# mention of the marker must not be.
if not inline_imports("See @~/.claude/rig-rules/workflow.md for details"):
    problems.append("inline @ import detector missed a seeded inline import")
if inline_imports("These are read by instruction, never `@`-imported."):
    problems.append("inline @ import detector flagged a backticked mention")

import_lines = inline_imports(core_raw)
if import_lines:
    problems.append("rig-rules referenced by @ import: " + "; ".join(import_lines))
for path in sorted(pathlib.Path(rules_path).glob("*.md")):
    text = path.read_text(encoding="utf-8")
    imports = inline_imports(text)
    if imports:
        problems.append("%s contains an @ import: %s" % (path.name, imports[0]))

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PYEOF
  [ "$status" -eq 0 ]
}

@test "the core keeps all 13 hard rules and the routing and context sections (#798)" {
  run python3 - "$GLOBAL_BRAIN" <<'PYEOF'
import re
import sys

core = re.sub(r"<!--.*?-->", "", open(sys.argv[1], encoding="utf-8").read(), flags=re.S)
problems = []

for heading in ("## Context profile", "## Working style", "## Hard rules", "## Memory discipline",
                "## Command routing", "## On-demand rules"):
    if heading not in core:
        problems.append("missing live section: %s" % heading)

numbers = sorted(int(n) for n in re.findall(r"^(\d+)\. \*\*", core, re.M))
if numbers != list(range(1, 14)):
    problems.append("hard rules are not numbered 1-13: %r" % numbers)

for row in ("| Something is broken or misbehaving |", "| Building, fixing, or refactoring (multi-file) |",
            "| Wrapping up the session |", "| [Backend] |"):
    if row not in core:
        problems.append("missing live table row: %s" % row)

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PYEOF
  [ "$status" -eq 0 ]
}

@test "no directive was lost or moved into a comment by the split (#798/#799)" {
  run python3 - "$REPO_ROOT" "$UNIT_HELPER" "$PRE_UNITS" "$MOVED_UNITS" "$GLOBAL_BRAIN" "$PROJECT_BRAIN" "$GLOBAL_RULES" <<'PYEOF'
import collections
import pathlib
import subprocess
import sys

root, helper, pre_path, moved_path, core_path, project_path, rules_path = sys.argv[1:]
root = pathlib.Path(root)
rule_files = sorted(str(path) for path in pathlib.Path(rules_path).glob("*.md"))


def read_fixture(path):
    tagged = collections.defaultdict(set)
    for line in pathlib.Path(path).read_text(encoding="utf-8").splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        tag, unit = line.split("\t", 1)
        tagged[tag].add(unit)
    return tagged


def units(mode, paths):
    output = subprocess.check_output([sys.executable, helper, mode, *paths], text=True)
    return {line for line in output.splitlines() if line.strip()}


pre = read_fixture(pre_path)
moved = read_fixture(moved_path)
live = {
    "global": units("live", [core_path] + rule_files),
    "project": units("live", [project_path]),
}
raw = {
    "global": units("raw", [core_path] + rule_files),
    "project": units("raw", [project_path]),
}

# #832 rewrote the project brain's Claude invocation tokens into the neutral
# form used by every other shared artifact. Each entry is an exact unit pair:
# the old unit must be gone from live text and the replacement must exist in
# the file (live or comment) so a directive cannot disappear silently.
REWORDED = {
    "`/rig-task` reads this section to orient itself when working on an existing project.":
        "The `rig-task` command reads this section to orient itself when working on an existing project.",
    "This is the Claude-native compatibility source for a project that may run Claude Code and Codex.":
        "This is the Claude-native compatibility source for a project that may run Claude Code, Codex, or OpenCode.",
    "Shared `.rig` rules apply to either provider; Codex uses its configured context/skill adapter and does not imply Claude-only execution.":
        "Shared `.rig` rules apply to every provider — Claude Code, Codex, and OpenCode; Codex uses its configured context/skill adapter and OpenCode loads this file by default, and neither implies Claude-only execution.",
    "Claude global rules live in `~/.claude/CLAUDE.md`; Codex uses its supported global instructions and generated personal skills.":
        "Claude Code's global rules live in `~/.claude/CLAUDE.md` (that layer is Claude Code only); Codex uses its supported global instructions and generated personal skills, and OpenCode has no Rig global layer.",
    "`/rig-post-merge`, `/rig-ship`, and related workflows read this field.":
        "The `rig-post-merge` and `rig-ship` commands, and related workflows, read this field.",
    "**Upgrade commits are not covered by this setting.** When `/rig-self-upgrade` modifies more than 3 files (hooks, commands, process files), use a `chore/rig-upgrade-vX.Y.Z` branch and PR regardless of this value.":
        "A 1–3-file Rig upgrade may commit directly only with `direct-push`; 4+ changed files require a branch and PR regardless.",
    # #699 changes the fresh default and applies housekeeping policy to small
    # upgrades. Map each retired directive to its live replacement so the
    # conservation check still catches accidental removal of either policy.
    "`housekeeping: direct-push` applies to memory and post-merge commits only — not to Rig upgrades.":
        "`housekeeping:` governs any direct push to `[BASE_BRANCH]`, including upgrades.",
    "housekeeping: direct-push":
        "housekeeping: pr-required",
    "Change this value to match your project's branching convention.":
        "With `ask`, obtain a user choice and set `direct-push` for that commit or use a branch and PR.",
    "| `direct-push` | Commits and pushes directly to `[BASE_BRANCH]`. No branch, no PR. Default for solo projects. **Scope:** `chore(memory)`, `chore(release)`, `chore(post-merge)`, `docs(...)` only. Code-change types (`feat`, `fix`, `refactor`, `test`, `perf`, `devops`) are blocked even with this setting — they must go through a PR. |":
        "| `direct-push` | Explicit opt-in: commits and pushes `chore` or `docs` changes directly to `[BASE_BRANCH]`. Code-change types (`feat`, `fix`, `refactor`, `test`, `perf`, `devops`) still require a PR. |",
    "| `pr-required` | Creates a short-lived `chore/post-merge-[N]` branch and opens a PR. Use when your team requires PRs for all changes. |":
        "| `pr-required` | Default: creates a short-lived branch and opens a PR for housekeeping. |",
    "| `github` | GitHub issues required. `/rig-task` blocks until an issue number is provided (or drafts one and files it after exact approval when `issue-creator: agent`). Ref format: `[#N]`. `gh` CLI used for all PR/issue operations. |":
        "| `github` | GitHub issues required. The `rig-task` command blocks until an issue number is provided (or drafts one and files it after exact approval when `issue-creator: agent`). Ref format: `[#N]`. `gh` CLI used for all PR/issue operations. |",
    "| `none` | No issue tracker. Issue requirement is skipped in `/rig-task`, `/rig-ship`, and commit messages. Use for personal projects or prototypes. |":
        "| `none` | No issue tracker. Issue requirement is skipped in the `rig-task` and `rig-ship` commands, and in commit messages. Use for personal projects or prototypes. |",
    "**Contribute mode** — opt-in GitHub issue submission via `/rig-self-feedback --submit`:":
        "**Contribute mode** — opt-in GitHub issue submission via the `rig-self-feedback --submit` command:",
    "# Enable once to allow /rig-self-feedback --submit to post public GitHub issues:":
        "# Enable once to allow the rig-self-feedback --submit command to post public GitHub issues:",
    'If `$RIG_DIR/memory/.wrap-needed` exists: say exactly — "⚠️ The last session ended without running `/rig-session-end`.':
        'If `bin/rig session obligation status --json` reports `wrap.classification` as `current` or `legacy`: say exactly — "⚠️ The last session ended without running the `rig-session-end` command.',
    "Run `/rig-session-end` now to capture session state before we start new work — or say 'skip wrap' to proceed anyway.\" Wait for the user's response before continuing.":
        "Run the `rig-session-end` command now to capture session state before we start new work — or say 'skip wrap' to proceed anyway.\" Wait for the user's response before continuing.",
    'If `$RIG_DIR/memory/.post-merge-pending` exists: say exactly — "⚠️ A merge landed since `/rig-post-merge` was last run.':
        'If `bin/rig session obligation status --json` reports `post_merge.pending` true: say exactly — "⚠️ A merge landed since the `rig-post-merge` command was last run.',
    "Run `/rig-post-merge` now — or say 'skip post-merge' to proceed anyway.\" Wait for the user's response before continuing.":
        "Run the `rig-post-merge` command now — or say 'skip post-merge' to proceed anyway.\" Wait for the user's response before continuing.",
    "**Before touching code** that overlaps with a documented feature, run `/rig-doc-load <feature>` to load the doc into context":
        "**Before touching code** that overlaps with a documented feature, run the `rig-doc-load` command to load the doc into context",
    "**After any PR** that changes a documented feature's logic, run `/rig-doc-refresh <feature>` to keep the doc current":
        "**After any PR** that changes a documented feature's logic, run the `rig-doc-refresh` command to keep the doc current",
    "**To document a new feature**, run `/rig-doc-write <feature name>` immediately after researching it — capture the knowledge while it's fresh":
        "**To document a new feature**, run the `rig-doc-write` command with the feature name immediately after researching it — capture the knowledge while it's fresh",
    "New project with no established backlog: `/rig-kickoff` (project mode).":
        "New project with no established backlog: the `rig-kickoff` command (project mode).",
    "Define or configure one unit of work: `/rig-task` (task intake).":
        "Define or configure one unit of work: the `rig-task` command (task intake).",
    "Execute one task or a simple ordered queue: `/rig-execute` (task mode).":
        "Execute one task or a simple ordered queue: the `rig-execute` command (task mode).",
    "Coordinate multiple tasks with conflicts/dependencies: `/rig-sprint` (sprint mode).":
        "Coordinate multiple tasks with conflicts/dependencies: the `rig-sprint` command (sprint mode).",
    "A task embedded in `/rig-execute` or `/rig-sprint` keeps the same task card, operating mode, checkpoint, and ship gate.":
        "A task embedded in a `rig-execute`, `rig-sprint`, or `rig-lanes` run keeps the same task card, operating mode, checkpoint, and ship gate.",
    "Never treat a mode transition as execution approval; checkpoint the source artifact and obtain the receiving mode's required approval.":
        "Never treat a mode transition as execution approval; checkpoint the source artifact and obtain that mode's required approval.",
    "Supported compositions are project -> task, project -> sprint, task -> sprint, and sprint -> isolated task.":
        "Compositions: project -> task, project -> sprint, task -> sprint, sprint -> isolated task, sprint -> lanes, lanes -> sprint.",
    "Controls how `/rig-post-merge` handles housekeeping commits (PROGRESS.md updates, task file moves) that were not included in the PR itself.":
        "Controls how the `rig-post-merge` command handles housekeeping commits (PROGRESS.md updates, task file moves) that were not included in the PR itself.",
    "If set to `playwright`, `/rig-review-diff` runs `npx playwright test` as an additional validation step and includes the result in the review report.":
        "If set to `playwright`, the `rig-review-diff` command runs `npx playwright test` as an additional validation step and includes the result in the review report.",
    "Included in `/rig-review-diff` reports when set — links review findings to the environment under test.":
        "Included in the `rig-review-diff` command's reports when set — links review findings to the environment under test.",
    "Read by `/rig-review-diff` alongside `test-command`.":
        "Read by the `rig-review-diff` command alongside `test-command`.",
    "Read by `/rig-review-diff` to validate changes before reviewing the diff.":
        "Read by the `rig-review-diff` command to validate changes before reviewing the diff.",
    "Set this once and every future `/rig-review-diff` run uses it automatically.":
        "Set this once and every future `rig-review-diff` run uses it automatically.",
    "The `/rig-doc-write`, `/rig-doc-load`, and `/rig-doc-refresh` commands resolve this path from the repository root.":
        "The `rig-doc-write`, `rig-doc-load`, and `rig-doc-refresh` commands resolve this path from the repository root.",
    "When set, `/rig-self-feedback --push` appends unsubmitted gap entries directly to that file instead of requiring manual copy-paste.":
        "When set, the `rig-self-feedback --push` command appends unsubmitted gap entries directly to that file instead of requiring manual copy-paste.",
    "When this sentinel file exists, `/rig-self-feedback --submit` can create issues in `laudtetteh/the-rig` via the `gh` CLI.":
        "When this sentinel file exists, the `rig-self-feedback --submit` command can create issues in `[UPSTREAM_REPO]` via the `gh` CLI.",
    # #824: the "How to run locally" example is a placeholder with an opt-in
    # Docker hint, so a project without Docker is not told to run a stack.
    "# Full stack":
        "# Full stack (optional — e.g. `docker compose up` only if the project ships a compose file)",
    "docker compose up":
        "# Full stack (optional — e.g. `docker compose up` only if the project ships a compose file)",
    # #823 retired `transcript-retention-days`: no provider exposes a provably
    # project-owned transcript location, so the setting was removed rather than
    # left as a documented no-op. The old fenced line and its explanatory
    # comment units are replaced by one retirement note.
    "# transcript-retention-days: 14":
        "Transcript pruning is unavailable: no provider exposes a provably project-owned transcript location, so there is no retention setting to configure.",
    "Optional retention preference, commented out by default.":
        "Transcript pruning is unavailable: no provider exposes a provably project-owned transcript location, so there is no retention setting to configure.",
    "The wrap workflow currently skips automatic transcript pruning even when this is a positive integer: Claude project directory names can collide, and Codex has no documented project-scoped session directory.":
        "Transcript pruning is unavailable: no provider exposes a provably project-owned transcript location, so there is no retention setting to configure.",
    "Pruning can resume only after a trustworthy project ownership check is available.":
        "Transcript pruning is unavailable: no provider exposes a provably project-owned transcript location, so there is no retention setting to configure.",
}

# #852 repointed the global skills table and its lead-in at the resolved
# Claude config root. #986 then named the Codex skills root in the same lead-in
# and added a Codex column to every row (the table header is a unit too). The
# units are exact pairs so the pre-split directive cannot disappear: the
# replacement must be present, the old text must not be.
REWORDED_GLOBAL = {
    "Installed at: `~/.claude/CLAUDE.md` Loaded automatically by Claude Code at the start of every session, in every project.":
        "Installed at: `$CLAUDE_CONFIG_DIR/CLAUDE.md` (default `~/.claude/CLAUDE.md`) "
        "Loaded automatically by Claude Code at the start of every session, in every project.",
    "Install them at `~/.claude/skills/`.":
        "Install them in each provider's resolved global skills directory: "
        "`$CLAUDE_CONFIG_DIR/skills/` (default `~/.claude/skills/`) and "
        "`$CODEX_HOME/skills/` (when `CODEX_HOME` is set; otherwise `~/.agents/skills/`).",
    "| Skill | Trigger phrase | File |":
        "| Skill | Trigger phrase | Claude file | Codex file |",
    "| Code review | \"review this\" | `~/.claude/skills/rig-review-basics/SKILL.md` |":
        "| Code review | \"review this\" | `$CLAUDE_CONFIG_DIR/skills/rig-review-basics/SKILL.md` "
        "| `$CODEX_HOME/skills/rig-review-basics/SKILL.md` |",
    "| Debug | \"why is this broken\" | `~/.claude/skills/rig-debug-basics/SKILL.md` |":
        "| Debug | \"why is this broken\" | `$CLAUDE_CONFIG_DIR/skills/rig-debug-basics/SKILL.md` "
        "| `$CODEX_HOME/skills/rig-debug-basics/SKILL.md` |",
    "| Explain | \"explain this to me\" | `~/.claude/skills/rig-explain-basics/SKILL.md` |":
        "| Explain | \"explain this to me\" | `$CLAUDE_CONFIG_DIR/skills/rig-explain-basics/SKILL.md` "
        "| `$CODEX_HOME/skills/rig-explain-basics/SKILL.md` |",
    "| Refactor | \"refactor this to…\" | `~/.claude/skills/rig-refactor-basics/SKILL.md` |":
        "| Refactor | \"refactor this to…\" | `$CLAUDE_CONFIG_DIR/skills/rig-refactor-basics/SKILL.md` "
        "| `$CODEX_HOME/skills/rig-refactor-basics/SKILL.md` |",
    "| Write tests | \"write tests for…\" | `~/.claude/skills/rig-write-tests-basics/SKILL.md` |":
        "| Write tests | \"write tests for…\" | `$CLAUDE_CONFIG_DIR/skills/rig-write-tests-basics/SKILL.md` "
        "| `$CODEX_HOME/skills/rig-write-tests-basics/SKILL.md` |",
    # #701 moved the intake gate under the project's `task-intake:` policy. The
    # required path is unchanged; the lead-in now defers to the project brain
    # instead of stating a standalone rule.
    "**Gate freeform change requests through `/rig-task`.** This check fires **before the first Write, Edit, or Bash tool call** of any new request — not as a reminder afterward.":
        "**Gate freeform change requests through `/rig-task` per the project's `task-intake:` setting.** "
        "Read it from the project `CLAUDE.md` (`required` when absent), which carries the canonical value table.",
    # #701 also scoped the two statements that contradicted `suggest`/`off`:
    # the routing consent rule and the planning-discipline task-file rule.
    "When a user message implies a specific Rig workflow but doesn't name a command, surface the right command and ask for consent before doing anything.":
        "When a user message implies a specific Rig workflow but doesn't name a command, surface the "
        "right command and ask for consent before doing anything — except task intake, which follows "
        "`task-intake:` (`suggest` offers without waiting; `off` does not route).",
    "| Building, fixing, or refactoring (multi-file) | `/rig-task` | \"implement\", \"add\", \"build\", \"fix\", \"refactor\", \"clean up\" — scope > 2–3 files |":
        "| Building, fixing, or refactoring (multi-file) | `/rig-task` (per `task-intake:`) | "
        "\"implement\", \"add\", \"build\", \"fix\", \"refactor\", \"clean up\" — scope > 2–3 files |",
    "If no task file exists, ask the user to create one before proceeding.":
        "If no task file exists, follow the project's `task-intake:` policy: `required` asks the user "
        "to create one before proceeding; `suggest` and `off` continue without one.",
    # #967: a compaction warning mid-task now captures state instead of running a
    # full wrap, which closes out a live session. Each old sentence maps to its
    # replacement so the directive cannot disappear silently.
    '"8% until auto-compact"), run `/rig-session-end` immediately — before the next tool call.':
        '"8% until auto-compact"), capture state before the next tool call: update '
        '`$RIG_DIR/memory/PROGRESS.md`, add any new `$RIG_DIR/memory/ERRORS.md`/`DECISIONS.md` '
        'entries, and overwrite `$RIG_DIR/memory/CONTEXT_SNAPSHOT.md` while context is still healthy.',
    "Compaction destroys in-flight context.":
        "Do not run a full `/rig-session-end` mid-task — it closes out a live session.",
    "A timely `/rig-session-end` means the next session can resume cleanly.":
        "Run it only when the session is actually ending.",
    # #967: the same close-out-at-the-limit instruction in memory discipline.
    "Before ending a session or when approaching a context limit, run `/rig-session-end` to write `$RIG_DIR/memory/CONTEXT_SNAPSHOT.md`.":
        "Before ending a session, run `/rig-session-end` to write `$RIG_DIR/memory/CONTEXT_SNAPSHOT.md`.",
    # Decision prompts moved to the shared contract: the two retiring sentences
    # now live as one self-contained shape sentence. The global layer must not
    # dereference a project-only rule file.
    "Never stack multiple questions in one response.":
        "Offer 2–4 choices: the recommended option first and marked "
        "`(Recommended)`, the free-form answer last, one decision per turn.",
    'When asking, present 2–4 numbered options with "Other (describe below)" as the last choice.':
        "Offer 2–4 choices: the recommended option first and marked "
        "`(Recommended)`, the free-form answer last, one decision per turn.",
}

# #1146 renamed commands across both brains. The historical pre-split fixtures
# still carry the old command names, so map those unchanged pre-split units to
# the current raw units; this keeps the conservation proof non-vacuous.
REWORDED.update({
    '# Enable once to allow /rig-gaps --submit to post public GitHub issues:': '# Enable once to allow the rig-self-feedback --submit command to post public GitHub issues:',
    "**After any PR** that changes a documented feature's logic, run `/rig-refresh-feature-doc <feature>` to keep the doc current": "**After any PR** that changes a documented feature's logic, run the `rig-doc-refresh` command to keep the doc current",
    '**Before touching code** that overlaps with a documented feature, run `/rig-feature-context <feature>` to load the doc into context': '**Before touching code** that overlaps with a documented feature, run the `rig-doc-load` command to load the doc into context',
    '**Contribute mode** — opt-in GitHub issue submission via `/rig-gaps --submit`:': '**Contribute mode** — opt-in GitHub issue submission via the `rig-self-feedback --submit` command:',
    "**To document a new feature**, run `/rig-doc-feature <feature name>` immediately after researching it — capture the knowledge while it's fresh": "**To document a new feature**, run the `rig-doc-write` command with the feature name immediately after researching it — capture the knowledge while it's fresh",
    '**Upgrade commits are not covered by this setting.** When `/rig-upgrade` modifies more than 3 files (hooks, commands, process files), use a `chore/rig-upgrade-vX.Y.Z` branch and PR regardless of this value.': 'A 1–3-file Rig upgrade may commit directly only with `direct-push`; 4+ changed files require a branch and PR regardless.',
    'A task embedded in `/rig-run` or `/rig-sprint` keeps the same task card, operating mode, checkpoint, and ship gate.': 'A task embedded in a `rig-execute`, `rig-sprint`, or `rig-lanes` run keeps the same task card, operating mode, checkpoint, and ship gate.',
    'Execute one task or a simple ordered queue: `/rig-run` (task mode).': 'Execute one task or a simple ordered queue: the `rig-execute` command (task mode).',
    'If `$RIG_DIR/memory/.wrap-needed` exists: say exactly — "⚠️ The last session ended without running `/rig-wrap`.': 'If `bin/rig session obligation status --json` reports `wrap.classification` as `current` or `legacy`: say exactly — "⚠️ The last session ended without running the `rig-session-end` command.',
    'If set to `playwright`, `/rig-review` runs `npx playwright test` as an additional validation step and includes the result in the review report.': 'If set to `playwright`, the `rig-review-diff` command runs `npx playwright test` as an additional validation step and includes the result in the review report.',
    'Included in `/rig-review` reports when set — links review findings to the environment under test.': "Included in the `rig-review-diff` command's reports when set — links review findings to the environment under test.",
    'Read by `/rig-review` alongside `test-command`.': 'Read by the `rig-review-diff` command alongside `test-command`.',
    'Read by `/rig-review` to validate changes before reviewing the diff.': 'Read by the `rig-review-diff` command to validate changes before reviewing the diff.',
    'Run `/rig-wrap` now to capture session state before we start new work — or say \'skip wrap\' to proceed anyway." Wait for the user\'s response before continuing.': 'Run the `rig-session-end` command now to capture session state before we start new work — or say \'skip wrap\' to proceed anyway." Wait for the user\'s response before continuing.',
    'Set this once and every future `/rig-review` run uses it automatically.': 'Set this once and every future `rig-review-diff` run uses it automatically.',
    'The `/rig-doc-feature`, `/rig-feature-context`, and `/rig-refresh-feature-doc` commands resolve this path from the repository root.': 'The `rig-doc-write`, `rig-doc-load`, and `rig-doc-refresh` commands resolve this path from the repository root.',
    'When set, `/rig-gaps --push` appends unsubmitted gap entries directly to that file instead of requiring manual copy-paste.': 'When set, the `rig-self-feedback --push` command appends unsubmitted gap entries directly to that file instead of requiring manual copy-paste.',
    'When this sentinel file exists, `/rig-gaps --submit` can create issues in `laudtetteh/the-rig` via the `gh` CLI.': 'When this sentinel file exists, the `rig-self-feedback --submit` command can create issues in `[UPSTREAM_REPO]` via the `gh` CLI.',
})
REWORDED_GLOBAL.update({
    '''Test locally, then say **'commit approved'** (or 'ship it', 'lgtm', 'go') and I'll commit and push immediately." When the user says one of those trigger phrases, resolve the target worktree's `$RIG_DIR` from `.rigpath` or `.rig`, create `$RIG_DIR/memory/.rig-commit-ok`, and run `RIG_COMMIT_POLICY=guarded git commit` (including any `-F` command).''':
        '''Test locally, then say **'commit approved'** (or 'ship it', 'lgtm', 'go') and I'll commit and push immediately." When the user says one of those trigger phrases, resolve the target worktree's one-use approval path with `git -C <worktree> rev-parse --git-path rig-commit-ok` (resolve relative output against the worktree root), then create sentinel in a separate shell call by touching that path, and run `RIG_COMMIT_POLICY=guarded git commit` in a separate call (including any `-F` command; do not batch touch with commit because approval is checked before commands run).''',
    '"8% until auto-compact"), run `/rig-wrap` immediately — before the next tool call.': '"8% until auto-compact"), capture state before the next tool call: update `$RIG_DIR/memory/PROGRESS.md`, add any new `$RIG_DIR/memory/ERRORS.md`/`DECISIONS.md` entries, and overwrite `$RIG_DIR/memory/CONTEXT_SNAPSHOT.md` while context is still healthy.',
    'A timely `/rig-wrap` means the next session can resume cleanly.': 'Run it only when the session is actually ending.',
    'Before ending a session or when approaching a context limit, run `/rig-wrap` to write `$RIG_DIR/memory/CONTEXT_SNAPSHOT.md`.': 'Before ending a session, run `/rig-session-end` to write `$RIG_DIR/memory/CONTEXT_SNAPSHOT.md`.',
    'If `$RIG_DIR/memory/.wrap-needed` exists: say exactly — "⚠️ The last session ended without running `/rig-wrap`.': 'If `bin/rig session obligation status --json` reports `wrap.classification` as `current` or `legacy`: say exactly — "⚠️ The last session ended without running `/rig-session-end`.',
    'If `$RIG_DIR/memory/.post-merge-pending` exists: say exactly — "⚠️ A merge landed since `/rig-post-merge` was last run.': 'If `bin/rig session obligation status --json` reports `post_merge.pending` true: say exactly — "⚠️ A merge landed since `/rig-post-merge` was last run.',
    'Run `/rig-wrap` now to capture session state before we start new work — or say \'skip wrap\' to proceed anyway." Wait for the user\'s response before continuing.': 'Run `/rig-session-end` now to capture session state before we start new work — or say \'skip wrap\' to proceed anyway." Wait for the user\'s response before continuing.',
    'Run `/rig-wrap` — writes CONTEXT_SNAPSHOT, ensures PROGRESS is current, suggests a session name': 'Run `/rig-session-end` — writes CONTEXT_SNAPSHOT, ensures PROGRESS is current, suggests a session name',
    'When you recognize a match, name the command and ask: "This sounds like a `/rig-recon` job — want me to run that?" Do not invoke the command or handle the request yourself until the user explicitly confirms.': 'When you recognize a match, name the command and ask: "This sounds like a `/rig-explore` job — want me to run that?" Do not invoke the command or handle the request yourself until the user explicitly confirms.',
    '| Frustration with The Rig\'s own workflow | Capture it in `$RIG_DIR/memory/RIG_GAPS.md`; use `/rig-gaps` only when installed with `--contribute` | "this keeps happening", "rig is blocking me", "that\'s annoying", friction with a hook or command |': '| Frustration with The Rig\'s own workflow | Capture it in `$RIG_DIR/memory/RIG_GAPS.md`; use `/rig-self-feedback` only when installed with `--contribute` | "this keeps happening", "rig is blocking me", "that\'s annoying", friction with a hook or command |',
    '| Resuming in-flight work | `/rig-run` | "continue", "pick up", "resume", "where were we", "what\'s next on [task]" |': '| Resuming in-flight work | `/rig-execute` | "continue", "pick up", "resume", "where were we", "what\'s next on [task]" |',
    '| Understanding how existing code works | `/rig-recon` | "how does X work", "walk me through", "explain the flow", "show me how this is wired" |': '| Understanding how existing code works | `/rig-explore` | "how does X work", "walk me through", "explain the flow", "show me how this is wired" |',
    '| Wrapping up the session | `/rig-wrap` | "that\'s it for today", "wrapping up", "save progress", "end of session" |': '| Wrapping up the session | `/rig-session-end` | "that\'s it for today", "wrapping up", "save progress", "end of session" |',
})

problems = []
for tag, pairs in (("project", REWORDED), ("global", REWORDED_GLOBAL)):
    for old, new in pairs.items():
        if new not in raw[tag]:
            problems.append("%s reworded directive is missing from the brain: %s" % (tag, new[:160]))
        if old in live[tag]:
            problems.append("%s reworded directive is still live: %s" % (tag, old[:160]))
for tag in ("global", "project"):
    if not pre[tag]:
        problems.append("empty pre-change fixture for %s" % tag)
        continue
    reworded = set(REWORDED) if tag == "project" else set(REWORDED_GLOBAL)
    removed = (pre[tag] - live[tag]) - reworded
    reviewed_moved = moved[tag] - reworded
    if removed != reviewed_moved:
        for unit in sorted(removed - reviewed_moved):
            problems.append("%s unit disappeared without review: %s" % (tag, unit[:160]))
        for unit in sorted(reviewed_moved - removed):
            problems.append("%s unit on the move list is still live or renamed: %s" % (tag, unit[:160]))
    gone = (moved[tag] - raw[tag]) - reworded
    for unit in sorted(gone):
        problems.append("%s moved unit is not in the file at all (deleted, not commented): %s" % (tag, unit[:160]))

# The move list is prose, never a hard rule. List markers are stripped by the
# extractor, so match the lead-in text that identifies each rule.
hard_rule_leads = (
    "Never delete files without explicit permission.",
    "Never run destructive DB commands",
    "Never commit to the project's base branch directly",
    "Never expose secrets.",
    "Write complete code.",
    "One thing at a time.",
    "Always run the linter/formatter",
    "Never touch files outside the current task scope",
    "Never make architectural decisions silently",
    "Never assume continuity from a prior session",
    "Never run `git commit` without the pre-ship checklist",
    "Work in the checkout this session is using.",
    "Require exact approval before every external tracker write.",
)
all_moved = [unit for tag in moved for unit in moved[tag]]
for lead in hard_rule_leads:
    if any(lead in unit for unit in all_moved):
        problems.append("a numbered hard rule is on the move list: %s" % lead)

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PYEOF
  [ "$status" -eq 0 ]
}

@test "fresh install ships the on-demand rules to both global manifests and doctor reports drift (#798)" {
  local fake_home="$BATS_TEST_TMPDIR/home"
  local project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$fake_home" "$project"
  git -C "$project" init -q
  git -C "$project" -c user.email=test@example.com -c user.name=Test commit -q --allow-empty -m init

  run env HOME="$fake_home" bash "$REPO_ROOT/install.sh" \
    --target "$project" --project-name Test --tracking repo --strategy merge \
    --project-agent claude --global-agent both --no-notifications
  [ "$status" -eq 0 ]

  local rule
  for rule in workflow git-conventions code-quality global-skills; do
    [ -f "$fake_home/.claude/rig-rules/$rule.md" ]
    grep -q "  rig-rules/$rule.md\$" "$fake_home/.claude/.rig-global-manifest"
    grep -q "  .claude/rig-rules/$rule.md\$" "$fake_home/.agents/.rig-global-manifest"
  done

  run env HOME="$fake_home" bash -c 'cd "$1" && ./bin/rig doctor --json' _ "$project"
  [ "$status" -le 1 ]
  printf '%s' "$output" | python3 -c '
import json, sys
report = json.load(sys.stdin)
item = next(c for c in report["checks"] if c["name"] == "global_brain_rules")
assert item["state"] == "pass", item
assert "4 on-demand rule files" in item["detail"], item
'

  # A documented customization must not fail doctor or advertise a fix that
  # cannot clear it. Only a missing file is a failure (#798 review, D2).
  printf '\nedited\n' >> "$fake_home/.claude/rig-rules/git-conventions.md"
  run env HOME="$fake_home" bash -c 'cd "$1" && ./bin/rig doctor --json' _ "$project"
  [ "$status" -le 1 ]
  printf '%s' "$output" | python3 -c '
import json, sys
report = json.load(sys.stdin)
item = next(c for c in report["checks"] if c["name"] == "global_brain_rules")
assert item["state"] == "advisory", item
assert "customized since install: git-conventions.md" in item["detail"], item
assert "fix" not in item, item
'

  # A partially upgraded install: the file the core names is gone.
  rm "$fake_home/.claude/rig-rules/workflow.md"
  run env HOME="$fake_home" bash -c 'cd "$1" && ./bin/rig doctor --json' _ "$project"
  [ "$status" -le 1 ]
  printf '%s' "$output" | python3 -c '
import json, sys
report = json.load(sys.stdin)
item = next(c for c in report["checks"] if c["name"] == "global_brain_rules")
assert item["state"] == "fail", item
assert "missing: workflow.md" in item["detail"], item
assert "global layer upgrade" in item["fix"], item
'
}

@test "both global manifests classify the rule rows as rig-owned (#798 review D4)" {
  local fake_home="$BATS_TEST_TMPDIR/home"
  local project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$fake_home" "$project"
  git -C "$project" init -q
  git -C "$project" -c user.email=test@example.com -c user.name=Test commit -q --allow-empty -m init

  run env HOME="$fake_home" bash "$REPO_ROOT/install.sh" \
    --target "$project" --project-name Test --tracking repo --strategy merge \
    --project-agent claude --global-agent both --no-notifications
  [ "$status" -eq 0 ]

  python3 - "$fake_home/.claude/.rig-global-manifest.json" "$fake_home/.agents/.rig-global-manifest.json" <<'PYEOF'
import json
import sys

claude_rows = json.load(open(sys.argv[1]))["entries"]
codex_rows = json.load(open(sys.argv[2]))["entries"]
problems = []
for rel, entry in sorted(claude_rows.items()):
    if rel.startswith("rig-rules/") and entry.get("owner") != "rig":
        problems.append("claude row %s owner=%r" % (rel, entry.get("owner")))
for rel, entry in sorted(codex_rows.items()):
    if rel.startswith(".claude/rig-rules/"):
        if entry.get("owner") != "rig":
            problems.append("codex row %s owner=%r" % (rel, entry.get("owner")))
        if entry.get("source") != "claude-native":
            problems.append("codex row %s source=%r" % (rel, entry.get("source")))
if len([r for r in codex_rows if r.startswith(".claude/rig-rules/")]) != 4:
    problems.append("expected 4 codex rule rows, got %d" % len([r for r in codex_rows if r.startswith(".claude/rig-rules/")]))
if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PYEOF
  [ "$status" -eq 0 ]
}

@test "upgrade preserves a user-created rule file instead of overwriting it (#798 review D1)" {
  local fake_home="$BATS_TEST_TMPDIR/home"
  local project="$BATS_TEST_TMPDIR/project"
  local previous="$BATS_TEST_TMPDIR/v1.32.1"
  mkdir -p "$fake_home" "$project" "$previous"
  git -C "$project" init -q
  git -C "$project" -c user.email=test@example.com -c user.name=Test commit -q --allow-empty -m init

  run bash -c 'git -C "$1" archive v1.32.1 | tar -x -C "$2"' _ "$REPO_ROOT" "$previous"
  [ "$status" -eq 0 ]
  run env HOME="$fake_home" bash "$previous/install.sh" \
    --target "$project" --project-name Test --tracking repo --strategy merge \
    --project-agent claude --global-agent claude --no-notifications
  [ "$status" -eq 0 ]

  # The state the review reproduced: a user writes their own rule at the path
  # the new release introduces, before any Rig upgrade has tracked it.
  mkdir -p "$fake_home/.claude/rig-rules"
  printf '# my own workflow rule\n' > "$fake_home/.claude/rig-rules/workflow.md"

  run env HOME="$fake_home" bash "$REPO_ROOT/install.sh" \
    --target "$project" --project-name Test --tracking repo --strategy upgrade \
    --project-agent claude --global-agent claude --no-notifications
  [ "$status" -eq 0 ]
  [[ "$output" == *"Preserved user-owned rule file: rig-rules/workflow.md"* ]] || return 1
  grep -q '# my own workflow rule' "$fake_home/.claude/rig-rules/workflow.md"
  if grep -q '  rig-rules/workflow.md$' "$fake_home/.claude/.rig-global-manifest"; then return 1; fi
  # The other three still install.
  [ -f "$fake_home/.claude/rig-rules/code-quality.md" ]

  # A second upgrade must preserve it again, not adopt it as an unchanged
  # baseline and overwrite on the following run.
  run env HOME="$fake_home" bash "$REPO_ROOT/install.sh" \
    --target "$project" --project-name Test --tracking repo --strategy upgrade \
    --project-agent claude --global-agent claude --no-notifications
  [ "$status" -eq 0 ]
  grep -q '# my own workflow rule' "$fake_home/.claude/rig-rules/workflow.md"
  if grep -q '  rig-rules/workflow.md$' "$fake_home/.claude/.rig-global-manifest"; then return 1; fi
}

@test "upgrade from a v1.32.1 install creates the rule files and both manifest rows (#798)" {
  local fake_home="$BATS_TEST_TMPDIR/home"
  local project="$BATS_TEST_TMPDIR/project"
  local previous="$BATS_TEST_TMPDIR/v1.32.1"
  mkdir -p "$fake_home" "$project" "$previous"
  git -C "$project" init -q
  git -C "$project" -c user.email=test@example.com -c user.name=Test commit -q --allow-empty -m init

  # Materialize the real prior release. CI checks out with full history and
  # tags for the historical-base tests, so this is the actual v1.32.1 tree.
  run bash -c 'git -C "$1" archive v1.32.1 | tar -x -C "$2"' _ "$REPO_ROOT" "$previous"
  [ "$status" -eq 0 ]
  [ -x "$previous/install.sh" ]

  run env HOME="$fake_home" bash "$previous/install.sh" \
    --target "$project" --project-name Test --tracking repo --strategy merge \
    --project-agent claude --global-agent both --no-notifications
  [ "$status" -eq 0 ]
  [ ! -e "$fake_home/.claude/rig-rules" ]
  run grep -q 'rig-rules' "$fake_home/.claude/.rig-global-manifest"
  [ "$status" -ne 0 ]

  run env HOME="$fake_home" bash "$REPO_ROOT/install.sh" \
    --target "$project" --project-name Test --tracking repo --strategy upgrade \
    --project-agent claude --global-agent both --no-notifications
  [ "$status" -eq 0 ]

  local rule
  for rule in workflow git-conventions code-quality global-skills; do
    [ -f "$fake_home/.claude/rig-rules/$rule.md" ]
    grep -q "  rig-rules/$rule.md\$" "$fake_home/.claude/.rig-global-manifest"
    grep -q "  .claude/rig-rules/$rule.md\$" "$fake_home/.agents/.rig-global-manifest"
  done

  # The exact pre-split v1.32.1 brain is a known shipped template, so the
  # #835 migration replaces it with the split core. No sidecar, because it was
  # not customized.
  run grep -q '## On-demand rules' "$fake_home/.claude/CLAUDE.md"
  [ "$status" -eq 0 ]
  [ ! -e "$fake_home/.claude/CLAUDE.md.rig-new" ]

  # The pre-split advisory must clear after the deterministic migration.
  run env HOME="$fake_home" bash -c 'cd "$1" && ./bin/rig doctor --json' _ "$project"
  [ "$status" -le 1 ]
  printf '%s' "$output" | python3 -c '
import json, sys
report = json.load(sys.stdin)
item = next(c for c in report["checks"] if c["name"] == "global_brain_rules")
assert item["state"] == "pass", item
assert "4 on-demand rule files" in item["detail"], item
'
}

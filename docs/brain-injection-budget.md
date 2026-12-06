# Brain injection budget

The two brain templates — the global `~/.claude/CLAUDE.md` and the per-project
`CLAUDE.md` — are loaded into every session. This record covers the [#798](https://github.com/laudtetteh/the-rig/issues/798)
split and the [#799](https://github.com/laudtetteh/the-rig/issues/799) prose move:
what was measured, what changed, and what now enforces it.

Measured 2026-12-01 on the commit that closes both issues. "Live" means HTML
comments stripped and blank lines ignored, which is what the provider injects;
"raw" is the file as a human opens it. The numbers below are the **split-time
snapshot** of the shipped templates — the files these issues change. A real
installed copy is larger because the user fills in personal context; the research
brief measured one at 21,099 B / 379 lines against the 16,859 B / 318-line
template.

## Before and after

| Template | Raw lines | Live lines | Live bytes | Live `Never`/`Always` |
|---|---|---|---|---|
| Global brain, before | 318 | 263 | 16,859 | 31 |
| Global brain, after | 182 | 114 | 13,185 | 23 |
| Project brain, before | 391 | 291 | 16,311 | 8 |
| Project brain, after | 409 | 240 | 12,512 | 8 |

Totals across both always-on files: **33,170 B → 25,697 B (−23%)**, and
**554 → 354 live lines (−36%)**. The global template drops 43% of its raw lines
(318 → 182), which is the line-count target Anthropic publishes: "target under
200 lines per CLAUDE.md file. Longer files consume more context and reduce
adherence" (Claude Code memory docs, read 2026-12-01). The project template's
raw count grows because explanation now lives in comments; only live bytes are
injected.

This table is frozen at the split; it is not a live measurement of the current
templates. The shipped global template is now 187 raw lines. The byte ceilings
under [What is enforced now](#what-is-enforced-now) are what track the current
files, and `bin/rig doctor` `instruction_volume` reports the live count for an
installed copy.

On-demand material moved out of the global core totals 5,043 B across four
`rig-rules/*.md` files, loaded only when a task needs them. A session that never
commits, never reads code, and never picks a skill pays none of it. `@` imports
are deliberately not used for these files: Anthropic documents that an imported
file loads together with the importing file, which would leave them always-on.

## What stayed in the always-on core

- Identity and the injected-size budget itself.
- Context loading order and the two housekeeping-flag warnings, including their
  exact wording.
- Working style, including the `/rig-task` gate and the compaction instruction.
- All 13 hard rules, including the commit/merge gate (rule 11), the
  current-checkout rule (rule 12), and the per-write tracker approval rule (13).
- Memory discipline, including the display-only handoff rule.
- The full command-routing table and the confirm-before-routing rule.
- The `## Stack defaults` table and the `## Personal context` placeholders — the
  sections a user fills in.

## What moved, and where

Each file is installed to the Rig rules directory under the resolved Claude
config root (`$CLAUDE_CONFIG_DIR/rig-rules/`, default `~/.claude/rig-rules/`) and
indexed by the core's
`## On-demand rules` table. The intro line above it gives the installed base
path; the table is the only index, and every shipped file must appear in it.

| Moved from the global brain | New file | Read when |
|---|---|---|
| `## Planning discipline` and `## Workflow` | `workflow.md` | starting, planning, or ending a session or task |
| `## Git conventions` | `git-conventions.md` | committing, branching, or opening a PR |
| `## Code quality defaults` and `## What I never do` | `code-quality.md` | writing or reviewing code, or checking conduct defaults |
| `## Global skills` trigger table | `global-skills.md` | choosing or invoking a bundled skill |

What did not move: hard rules, routing, memory discipline, and working style
stay in the core because they govern classification before a task is known.
Research item 7 (making `.rig/rules/` conditional) is separate; the four
project-layer rules files still load as the project brain instructs.

## How "no directive lost" is proved

`tests/brain-units.py` extracts comparable sentence units from a brain file:
sentences for prose and list items (continuation lines joined, so re-wrapping is
invisible), one unit per table row, one unit per fenced line, and one unit per
blockquote paragraph.

`tests/fixtures/brain-units-pre-798.txt` records every unit from the two
templates at the commit before the split. `tests/fixtures/brain-units-moved-pre-798.txt`
records the units that are intentionally no longer live. The test then:

1. extracts live units from the new core plus rule files (global) and from the
   new project template (project);
2. computes `pre − live` and requires it to equal the moved list **exactly** — a
   reworded, deleted, or newly commented directive changes the set and fails;
3. requires every moved unit to still appear in the raw file, so a unit on the
   move list was moved into a comment, never deleted.

The move lists are 13 global and 44 project units, all explanatory prose or
section-introduction text that is now inside an HTML comment. No numbered hard
rule is on either list. One project policy sentence — the upgrade-commit rule —
was initially commented and has been moved back to live text. Changing the set
is a deliberate act: the fixture must be regenerated and reviewed.

## What is enforced now

| Check | Ceiling |
|---|---|
| Global template, raw lines | ≤ 200 |
| Project template, live lines | ≤ 255 |
| Global template, live bytes | ≤ 14,000 |
| Project template, live bytes | ≤ 13,900 |
| On-demand rule files | every shipped file indexed; every indexed file shipped |
| `@` imports of `rig-rules` | none |
| Fresh install and v1.32.1 upgrade | files created; row in both global manifests |
| `rig doctor` | reports a missing rule file as a failure; a customized or untracked one as advisory; a pre-split core that references none as advisory |
| `rig doctor` `instruction_volume` | reports provider-labelled rows for the global Claude brain, the global Codex brain, and the project `CLAUDE.md` and `AGENTS.override.md` (else `AGENTS.md`), with raw lines, live lines, live bytes (HTML comments stripped), and the distance to the relevant line target. The global Claude brain is advisory above the 200-raw-line target; the project files' 255-live-line distance and the global Codex brain's 200-raw distance are informational. The split's resulting line count is a reference point, not a rule; the check never fails an install or upgrade for size |

The byte ceilings are the anti-gaming guard: a line-only cap can be satisfied by
joining lines, and comment growth is invisible to a live-line count.

## Risks and limits

- The global brain is user-owned: an existing install is never rewritten by an
  upgrade, so a v1.32.1 user keeps the old core until they diff it. The rule
  files are additive and are created on upgrade, so the split cannot break a
  running install — but the benefit lands only when the core is replaced.
- The 200-line raw cap leaves limited room for new comments in the core. New
  rationale belongs in the rule files, not in the core's comment blocks.
- Provider-side stripping is documented, not observed here: Claude Code strips
  block-level HTML comments. A Codex user who mirrors the global brain into
  `AGENTS.md` should confirm that behaviour for their own version.
- The project template's live byte ceiling (13,900) is pinned close to the
  measured 13,889 B. Adding a new settings table will need a deliberate ceiling
  update.

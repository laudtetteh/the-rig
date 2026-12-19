# Decision prompts

**Applies to:** every provider-facing turn in a Rig-managed project. Commands
that ask the user to choose reference this file by path
(`$RIG_DIR/rules/decision-prompts.md`) instead of restating the format.

## Decide or act

Act without asking when the next step is reversible, in scope, and implied by
the request, the task file, or the tracker. Ask only when the choice:

- changes what gets built, filed, or shipped;
- picks between two or more defensible options;
- spends money, deletes data, or writes to an external tracker;
- would be expensive to reverse after the fact.

Never ask for confirmation of a step the user already approved. Never ask a
question that reading the task file, the code, or the tracker would answer.

**Approval gates are not decisions.** A commit, merge, tracker write, or
destructive command keeps its own exact-approval text. It does not become a
decision block; see **Placement** below.

## One decision per turn

Ask exactly one decision per turn. Never append a second question after the
first, never bury a second question in the closing paragraph, and never ask and
then keep working in the same turn. If two decisions are needed, ask the second
only after the first is answered.

## Option shape

Every decision offers:

- **2–4 choices total**, including the free-form answer.
- **The recommended choice first**, with `(Recommended)` at the end of its
  label. If the evidence is thin, the recommendation is the most reversible
  option. A decision with no recommendation is the behavior this contract
  retires.
- **The free-form answer last**, so the user can type their own answer.

Never pad the list with a choice nobody would pick, and never put the
recommended option second.

## Provider mapping

The mechanism is provider-specific. No single mechanism is the generic path.

| Provider | Mechanism | Verified shape |
|---|---|---|
| OpenCode | Use the native `question` tool (`opencode.tool.question` in 2.4.2). | `questions[]` with `header`, `question`, `options[]` (`label`, `description`), and optional `multiple`. OpenCode adds a "Type your own answer" row automatically, so do not add a free-form option yourself. Its own guidance is to put the recommended option first and end that label with `(Recommended)`. |
| Claude Code | Use the native `AskUserQuestion` tool. | 2–4 labelled options. Claude Code always adds a free-text box and a Skip button, so do not add an `Other` or `None` option. Put the recommended option first and end its label with `(Recommended)`. |
| Codex | Print the fallback block below. | No stable question tool. Codex CLI 0.174.0 carries an experimental `request_user_input` tool behind `tools.experimental_request_user_input`; it is off by default and needs an interactive stdin terminal. Do not depend on it or describe it as available. |

The provider names and tool names above were checked against the installed
artifacts on 2026-12-13: OpenCode 2.4.2 (`opencode.tool.question`), Claude Code
2.1.341 (`AskUserQuestion`), Codex 0.174.0 (experimental `request_user_input`
only). Re-verify before adding a provider; a mechanism that cannot be verified
is documented as fallback, never asserted as native.

## Fallback block

Use the fallback only when the provider has no verified question tool (today:
Codex). It is a fenced `text` block whose first line is `DECISION — ` and whose
last line is the free-form answer:

````text
DECISION — Which task should I ship?
1. Fix the session resolver (Recommended) — the only task with a reproduced defect
2. Add the docs index — smaller, no code change
3. Type your own answer: name the task file or issue
````

Why both a fence and a prefix:

- The fence keeps the block out of prose: it renders as one monospace unit, so
  the user sees where the decision starts and ends.
- The fixed `DECISION — ` prefix survives copy/paste into a provider that
  strips fences and is greppable by the command lint.
- Numbered lines are answerable by number, which is the point of the format.

Do not use a fenced `DECISION —` block on a provider that has a verified
question tool; the tool renders a real choice UI and is always preferred.

## Action lists

A command that produces several possible follow-up actions (for example
`rig-loose-ends` and `rig-learn`) ends with a multi-select action list, not a
single decision. A tracker action in the list must carry exact tracker write
approval before it runs, and selecting `all` never supplies that approval. The
example below is illustrative and does not authorize a write:

````text
ACTIONS — pick the ones to run (numbers, `all`, or `none`)
1. File the stale-PR finding (Recommended) — `gh issue create --title ...`
2. Remove the stale worktree (Recommended) — `git worktree remove ...`
3. Re-run the failing test — `bats tests/test_example.bats`
4. Type your own action: describe it and the command it should run
````

Rules: every action is numbered and names the exact command or edit it performs;
recommended actions come first and are marked `(Recommended)`; the free-form
line is last. The list is not capped at four. Nothing in the list runs until the
user selects. `all` selects every numbered action; `none` selects nothing. A
selected action that needs its own approval (a tracker write, a commit, a
destructive command) still stops at that approval.

## Placement

- The decision block or action list is the **last thing in the turn**. Nothing
  follows it except the user's answer.
- A decision block never appears inside error text, security findings, a commit,
  merge, tracker, or destructive approval gate, CLI/JSON output, a commit
  message, a PR body, or ticket text. Those surfaces stay plain: they state the
  action and its exact approval.
- In a command file, write the decision template where the agent should ask,
  not as the file's final line.

## Failure modes this contract eliminates

- A long paragraph that ends in a question, leaving the user unsure what is
  being asked.
- A recommendation buried in prose instead of being the first option.
- A free-form answer missing, or buried above a fixed choice.
- Two questions in one turn.
- One provider's tool described as if every provider had it.

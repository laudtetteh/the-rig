# Command: /rig-redteam

Adversarial audit with blind corroboration. One agent tries to break the change
and writes numbered claims with reproducers; a second agent that never saw the
first agent's reasoning reproduces each claim from the reproducer alone. Only
what survives that pass is filed.

Distinct from `/rig-audit-claims` (are the claims in this session true?), `/rig-loose-ends`
(what was never claimed, filed, or cleaned up?), and `/rig-review-diff` (a structured
diff review). `/rig-redteam` does not survey the diff for balance. It assumes
the change is wrong and tries to prove it.

## Usage

```
/rig-redteam
/rig-redteam --pr 123
/rig-redteam --claims <file>    # run only phases 2 and 3 on existing claims
```

No other flags. Without a scope, audit the current branch's diff against the base
branch. With `--pr`, audit that PR at its exact head SHA.

## Read-only contract

Phases 1 and 2 are **read-only**. Until the user approves the filing step:

- Do not edit repository files, tests, task files, or Rig memory.
- Do not commit, push, tag, branch, or open or update a PR.
- Do not comment on, label, close, or reopen any GitHub issue or PR.
- Do not "fix while red-teaming". A confirmed defect is reported, not repaired.
  Repair is a separate request after the report and its approval gate.
- Never delete anything.

Phase 3 is also read-only unless the user approves each individual write.

## Pin the reviewed commit first

Before any claim exists, fix the target:

```bash
REPO=$(git rev-parse --show-toplevel)
TARGET_SHA=$(git rev-parse HEAD)
BASE=$(sed -n 's/^base-branch:[[:space:]]*\([^[:space:]#]*\).*/\1/p' "$REPO/CLAUDE.md" 2>/dev/null | head -1)
BASE="${BASE:-main}"
REMOTE=$("$REPO/bin/rig" base-remote) || exit 1
git fetch "$REMOTE" "$BASE" || exit 1
```

With `--pr`, use `gh pr view <N> --json headRefOid --jq '.headRefOid'` and say
plainly that every claim below is about that SHA, not the working tree. If the
working tree is dirty, stop: an audit of uncommitted code cannot name a reviewed
commit. Ask the user to commit or stash first.

Write the target SHA into the claims file header. A claim whose reproducer does
not name the SHA is not usable in phase 2.

## Phase 1 — Adversary

Brief the adversary explicitly: **assume the change is wrong and find the cases
where it breaks.** Do not ask for a balanced review. Balance is what `/rig-review-diff`
already does.

The adversary produces numbered claims only. Each claim has exactly these fields:

```
### Claim 1 — <one-line assertion>
- **Expected:** what the code should do
- **Actual:** what it does instead
- **Reproducer:** a complete command or sequence a person with no context can run
  from the repository root, with the target SHA named
- **Evidence:** the exact output that shows the defect
- **Impact:** the user-visible consequence, or "none beyond noise" if truly minor
```

Rules for phase 1:

- A claim without a reproducer is a hypothesis. Do not number it; keep it in a
  separate "Unproven suspicions" list that phase 2 never sees.
- Reproducers must be the narrowest command that demonstrates the failure.
  **Never run the project's full local suite.** Run the one test file, the one
  lint target, the one build step, or the one API call. CI runs the complete
  suite; a red-team audit does not.
- Claims about style, naming, or preference are out of scope unless they cause a
  defect the reproducer shows.
- Prefer claims the change's own tests should have caught: missing branch,
  boundary condition, error path, concurrency, empty input, re-run on existing
  state, upgrade from the previous version.
- Do not propose fixes. A fix in phase 1 contaminates phase 2.

### Why a distinct brief, not a persona

The adversarial brief is a different set of questions, not a different narrator.
A headless measurement of review framings (#826, 27 reviews across three arms)
found lens framing at −0.11 defects (95% CI −0.33…+0.11) and credential framing
at 0.00, both with slightly higher token use, so neither met the pre-registered
bar for adoption. Do not add a persona or credential preamble ("senior security engineer",
"10 years of experience"), do not present one as improving yield, and do not
cite a benefit that measurement did not find. The distinct questions and adversarial
targets below are a separate variable and are what this command ships.

Write the claims to a scratch file outside the repository (for example under the
session scratchpad), never inside the repo:

```
redteam-<sha-short>-claims.md
```

The file is the only handoff to phase 2. It must contain the header SHA, the
numbered claims, and nothing about why the adversary believed them. Delete
working notes before handing it over.

## Phase 2 — Blind corroborator

Start a **fresh reviewer** — a new subagent, session, or agent — and give it
only:

1. The repository path and the target SHA.
2. The claims file.
3. The instruction below.

Do **not** give it this command file, the phase-1 conversation, the diff
author's rationale, or any hint about which claims the adversary found most
convincing. Blind means blind: it must not know what the adversary thought, only
what the reproducer says.

Instruction to the corroborator, verbatim:

> For each numbered claim below, run the reproducer exactly as written against
> the named commit. Do not read the claimant's reasoning; you have none. Mark
> each claim CONFIRMED, FALSE, or UNREPRODUCIBLE. CONFIRMED means the reproducer
> ran and showed the stated defect. FALSE means it ran and the stated defect did
> not occur. UNREPRODUCIBLE means it could not be run as written — name the
> missing prerequisite or the command that failed for an unrelated reason.
> Never run the project's full local suite. Run only the command in the
> reproducer. Do not modify any file. Do not fix anything. Report the exact
> output you saw for every claim, including the FALSE ones.

The corroborator records for each claim:

```
### Claim N — CONFIRMED | FALSE | UNREPRODUCIBLE
- **Command run:** <verbatim>
- **Observed:** <exact output or the reason it could not run>
- **Note:** <only if the reproducer was ambiguous>
```

A claim is CONFIRMED only when the reproducer, run as written, shows the defect.
If the corroborator had to adjust the command to make it fail, the claim is FALSE
or UNREPRODUCIBLE — the audit does not get to move the goalposts.

If a reproducer depends on the fix being absent, and a fix has since landed, the
result is UNREPRODUCIBLE at the new head, not CONFIRMED. Say so.

## Phase 3 — File only what survived

Sort the results and do not mix the buckets:

- **CONFIRMED** — the only items eligible for filing or fixing. Include the
  claim, the reproducer, the observed output, and the target SHA.
- **"Checked, not a problem" appendix** — every FALSE item, with the observed
  output that disproved it. This appendix is part of the report. It is what
  makes the audit trustworthy: it shows what was tested and cleared.
- **"Could not determine"** — every UNREPRODUCIBLE item and the missing
  prerequisite. Never convert an unknown into a pass or a defect.

Filing rules:

1. Each confirmed defect is a separate decision. Show the exact issue title,
   body, labels, and repository, and get approval for that one write.
2. Search the tracker first (`gh issue list --state all --search`) so a confirmed
   defect does not become a duplicate.
3. Do not file hygiene or preference items. Do not file a claim the corroborator
   marked FALSE or UNREPRODUCIBLE.
4. Fixing is a separate request. If the user asks for fixes, work through the
   confirmed list one at a time, with a test or reproducer turned into a
   regression check where the project's policy requires one.
5. Never edit a test to make a confirmed defect disappear.

## Report format

```
## /rig-redteam report

**Target:** <sha>  **Scope:** <branch diff | PR #N>  **Claims:** N

### Confirmed

| # | Claim | Reproducer | Observed | Impact |
|---|---|---|---|---|
| 1 | ... | `<command>` | ... | ... |

### Checked, not a problem

| # | Claim | Why it does not hold |
|---|---|---|
| 2 | ... | ran `<command>`, output showed ... |

### Could not determine

| # | Claim | Missing prerequisite |
|---|---|---|

### Unproven suspicions (not tested)
- [phase-1 items with no reproducer, listed for the record only]

### Filing
- [per-item: filed as #N | awaiting approval | duplicate of #N | not filed, reason]
```

An empty **Confirmed** section is a valid and useful result: it means the
adversary's claims did not survive corroboration. Never add a confirmed item to
make the report look productive.

## Notes

- Two agents, two jobs. The adversary may be the author's own agent. The
  corroborator must not be.
- Blindness is the point. A corroborator that reads the claim's reasoning will
  agree with it; a corroborator that runs the reproducer will find out.
- The reviewed commit is the shipping commit. If the head moves after phase 2,
  re-run the affected reproducers at the new head before filing, and record both
  SHAs.
- Findings are leads until reproduced. This command exists to reproduce them.

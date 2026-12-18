# Command: /rig-self-feedback

> **For Rig contributors and developers.** This command is for users who contribute to or develop The Rig. If you're working on your own project and have no interest in improving The Rig itself, you can ignore this command and `RIG_GAPS.md`.

Compile and display all logged gaps, friction points, and improvement ideas about
The Rig itself — for review and optional submission.

## What this does

1. Reads `$RIG_DIR/memory/RIG_GAPS.md` and lists all gap entries
2. Scans `$RIG_DIR/memory/ERRORS.md` for any Rig-related issues not yet captured in `RIG_GAPS.md`
3. Formats a consolidated report with copy-paste instructions
4. Offers to mark entries as submitted (adds `[submitted]` tag to entry headers)
5. With `--collect`, scans every Rig project and produces a deduplicated triage report
6. With `--triage`, validates collected gaps against current Rig source and tracker state
7. With `--add`, appends one structured gap without running the full report flow

## Usage

```
/rig-self-feedback
/rig-self-feedback --collect
/rig-self-feedback --triage
/rig-self-feedback --add "short title"
```

Use `/rig-self-feedback --collect` from any project to review unsubmitted gaps in canonical
external Rig storage and direct project checkouts under configured project roots
(legacy `~/code` fallback), including their
`.rigpath` targets. Collector mode is read-only: it does not modify source logs,
mark entries submitted, or create GitHub issues.

Use `/rig-self-feedback --triage` from a Rig development checkout to turn the collected
machine-wide candidates into a validated, deduped, prioritized report. Triage
mode is also read-only by default: it does not create issues or mutate source
project `RIG_GAPS.md` files without separate explicit approval.

> **RIG_DIR resolution (stealth mode):** Before reading any `$RIG_DIR/` path, resolve
> where `$RIG_DIR/` actually lives. If `.rigpath` exists at the project root, read it —
> it contains the absolute path to the external Rig directory. Set `$RIG_DIR` to
> that value; the steps below already use `$RIG_DIR/` for Rig-managed state.

Run this:
- When you want to report accumulated feedback to The Rig developer
- Before a major project milestone (so gaps get fixed before the next phase)
- Periodically — once every few weeks of active use

---

## Entry scope

Every new gap entry must include an explicit scope directly after `Severity`:

```markdown
**Scope**: project | rig-core
```

Choose `project` when the problem belongs to the current project's code, setup,
or decisions. Choose `rig-core` only when the same behavior could affect other Rig
projects (commands, hooks, installer, templates, or the Rig workflow itself).

Existing entries without `Scope` remain valid historical data. Normal mode should
add `**Scope**: project` when it synthesizes an entry from `ERRORS.md`. Collector
mode must retain an entry with a missing or invalid scope, label it `needs-review`,
and never silently guess that it is a Rig-core issue.

## Quick-add mode (`--add`)

If the user says **"add"**, **"--add"**, or provides `/rig-self-feedback --add "title"`,
run this flow instead of collection, push, submit, or report mode.

1. Resolve `$REPO` and `$RIG_DIR` using the standard stealth-mode pattern:
   ```bash
   REPO=$(git rev-parse --show-toplevel)
   if [[ -e "$REPO/.rigpath" || -L "$REPO/.rigpath" ]]; then
     RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 1
   else
     RIG_DIR="$REPO/.rig"
   fi
   ```
2. Collect these fields from the user or from the current conversation:
   `title`, `scope` (`project` or `rig-core`), `category`, `severity`,
   `workflow`, `observation`, and `suggested fix`.
3. If `scope` is missing, ask one concise question before writing. Use
   `project` for current-project setup or decision friction, and `rig-core` only
   for commands, hooks, installer, templates, or workflow behavior that could
   affect other Rig projects.
4. Append through the shipped helper so `.rigpath` and atomic write behavior are
   consistent:
   ```bash
   "$REPO/bin/rig" memory append-gap \
     --title "$TITLE" \
     --scope "$SCOPE" \
     --category "$CATEGORY" \
     --severity "$SEVERITY" \
     --workflow "$WORKFLOW" \
     --observation "$OBSERVATION" \
     --suggested-fix "$SUGGESTED_FIX" \
     --json
   ```
5. Confirm the file path and scope from the JSON response. Do not mark the entry
   submitted in quick-add mode.

---

## Collector mode (`--collect`)

If the user says **"collect"**, **"--collect"**, or **"collect across projects"**,
run this flow instead of Steps 1–4. Do not run push or submit mode as part of it.

Run the reference collector below exactly as a single Bash script. It selects only
canonical `memory/RIG_GAPS.md` files from external storage and direct configured roots
projects, follows `.rigpath`, and reads each physical file once. Backups and
`RIG_GAPS.md.bak` are outside these exact paths. It recognizes bracketed dates,
bare dates, and numbered undated reports outside fenced examples. The report
includes the source file and heading line; numbered reports retain `date: unknown`.

<!-- rig-gaps-collector:start -->
```bash
set -eu
REPO=$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)
ROOTS_BIN="$REPO/bin"
[[ -f "$ROOTS_BIN/rig_project_roots.py" ]] || ROOTS_BIN="$REPO/templates/project/bin"
# -B keeps the import from writing __pycache__ beside the source. A maintainer
# checkout has bin/, but CI and a fresh clone do not, so the fallback resolves
# into the shipped template tree and a stray .pyc there is an ignored build
# artifact (#791: the installer refuses to copy bytecode).
PYTHONPATH="$ROOTS_BIN" python3 -B - <<'PY'
import pathlib
import re
from rig_project_roots import read_project_roots

home = pathlib.Path.home()
external_root = home / ".rig" / "projects"
project_roots, roots_source, missing_roots = read_project_roots(home=home)
sources = []

# External storage remains discoverable independently of project roots.
# A project's .rigpath may point to another external location.
for project_dir in sorted(external_root.glob("*")):
    sources.append((project_dir.name, project_dir / "memory/RIG_GAPS.md"))
for code_root in project_roots:
    for project_dir in sorted(code_root.glob("*")):
        if not project_dir.is_dir() or project_dir.is_symlink():
            continue
        rig_dir = project_dir / ".rig"
        pointer = project_dir / ".rigpath"
        if pointer.is_file() and not pointer.is_symlink():
            try:
                value = pointer.read_text().splitlines()[0].strip()
            except (OSError, IndexError, UnicodeError):
                value = ""
            if value:
                rig_dir = pathlib.Path(value)
                if not rig_dir.is_absolute():
                    rig_dir = project_dir / rig_dir
        sources.append((project_dir.name, rig_dir / "memory/RIG_GAPS.md"))

seen_files = set()
canonical_logs = []
entries = []
date_token = r"[0-9]{4}-[0-9]{2}-[0-9]{2}"
bracketed = re.compile(r"^##[ \t]+\[(" + date_token + r")\](.*)$")
bare = re.compile(r"^##[ \t]+(" + date_token + r")(?=[ \t—–-]|$)(.*)$")
numbered = re.compile(r"^##[ \t]+[0-9]+\.[ \t]+(.+)$")
submitted = re.compile(r"\[submitted(?:[: ][^]]*)?\]", re.IGNORECASE)
scope_pattern = re.compile(r"^\*\*Scope\*\*:[ \t]*(project|rig-core)(?:[ \t]|$)", re.MULTILINE)

for project, path in sources:
    try:
        real = path.resolve(strict=True)
        if not real.is_file():
            continue
        stat_result = real.stat()
        physical_id = (stat_result.st_dev, stat_result.st_ino)
        if physical_id in seen_files:
            continue
        content = real.read_text(errors="replace")
    except (OSError, RuntimeError, UnicodeError):
        continue
    seen_files.add(physical_id)
    canonical_logs.append(real)
    # Prefer the canonical registry name if a symlinked alias was found first.
    try:
        relative = real.relative_to(external_root.resolve())
        if len(relative.parts) == 3 and relative.parts[1:] == ("memory", "RIG_GAPS.md"):
            project = relative.parts[0]
    except (OSError, ValueError):
        pass

    current = None
    fence_char = None
    fence_length = 0
    for line_number, line in enumerate(content.splitlines(), 1):
        fence = re.match(r"^ {0,3}(`{3,}|~{3,})", line)
        if fence:
            run = fence.group(1)
            if fence_char is None:
                fence_char, fence_length = run[0], len(run)
            elif run[0] == fence_char and len(run) >= fence_length and not line[fence.end(1):].strip():
                fence_char = None
            if current is not None:
                current["body"].append(line)
            continue

        heading = None
        if fence_char is None:
            match = bracketed.match(line)
            if match:
                heading = (match.group(1), match.group(2))
            else:
                match = bare.match(line)
                if match:
                    heading = (match.group(1), match.group(2))
                else:
                    match = numbered.match(line)
                    if match:
                        heading = ("unknown", match.group(1))
        if heading is not None:
            if current is not None and not submitted.search(current["header"]):
                entries.append(current)
            title = heading[1].strip().lstrip("—–- ").strip()
            current = {"project": project, "path": real, "line": line_number,
                       "date": heading[0], "title": title, "header": line,
                       "body": [line], "metadata": [line]}
        elif current is not None:
            current["body"].append(line)
            if fence_char is None:
                current["metadata"].append(line)
    if current is not None and not submitted.search(current["header"]):
        entries.append(current)

if not canonical_logs:
    selected = ", ".join(map(str, project_roots)) or "no selected project roots"
    print("No project RIG_GAPS.md files found below " + str(external_root) + " or " + selected + ".")
    raise SystemExit(0)

groups = {}
for entry in entries:
    body = "\n".join(entry["body"])
    scope_match = scope_pattern.search("\n".join(entry["metadata"]))
    scope = scope_match.group(1) if scope_match else "needs-review"
    title = entry["title"] or entry["header"][2:].strip()
    key = (scope, re.sub(r"[\W_]+", " ", title.lower()).strip())
    if key not in groups:
        groups[key] = {"scope": scope, "title": title, "body": body,
                       "date": entry["date"], "projects": [], "sources": []}
    group = groups[key]
    if entry["project"] not in group["projects"]:
        group["projects"].append(entry["project"])
    group["sources"].append(entry)

print("## Cross-project Rig Gaps — triage report")
print()
print(f"{len(entries)} source report(s) from {len(canonical_logs)} canonical log(s).")
print(f"{len(groups)} unique unsubmitted candidate(s). Near-identical titles are grouped within the same scope.")
for group in groups.values():
    scope = group["scope"]
    print()
    print(f"### [{scope}] {group['title']}")
    print("- Projects: " + ", ".join(group["projects"]))
    print("- Duplicate matches: " + str(len(group["sources"])))
    print("- Date: " + group["date"])
    print("- Sources:")
    for entry in group["sources"]:
        print(f"  - {entry['path']}:{entry['line']} (date: {entry['date']})")
    route = ("candidate for Rig core" if scope == "rig-core" else
             "route to project owner" if scope == "project" else
             "needs-review (missing or invalid Scope)")
    print("- Triage: " + route)
    print()
    print(group["body"].rstrip())
PY
```
<!-- rig-gaps-collector:end -->

The normalized key is `scope + title`, lowercased with punctuation and repeated
whitespace removed. This deliberately groups case/punctuation variants while
keeping equally named project and Rig-core gaps separate. The report includes
source projects and lines, dates, duplicate count, full representative entry, and
an explicit triage route. Review `needs-review` entries before acting. Automatic issue creation
is out of scope; use the separately gated `--submit` flow only after human review.

## Triage mode (`--triage`)

If the user says **"triage"**, **"--triage"**, or **"validate collected gaps"**,
run this flow instead of normal report, quick-add, collector-only, push, or
submit mode.

1. Read `$RIG_DIR/processes/RIG_GAPS_TRIAGE.md` completely and follow it as the
   canonical workflow.
2. Run `/rig-self-feedback --collect` first, or reuse a same-day collector report provided
   by the user. Do not inspect broad project history or unrelated source files.
3. Validate each candidate only against the current Rig source surfaces named by
   the entry or collector report.
4. Cross-check each validated candidate against open and closed GitHub issues
   before recommending a new ticket.
5. Classify every group as exactly one of `file-new`, `covered-open`,
   `covered-closed/stale`, `project-local`, or `needs-more-evidence`.
6. Produce the prioritized actionable report required by `RIG_GAPS_TRIAGE.md`.

Triage mode preserves privacy and source-project ownership. It must not mark
entries `[submitted]`, edit machine-wide gap logs, or create GitHub issues unless
the user gives a separate explicit mutation approval after reading the report.

---

## Step 1 — Read RIG_GAPS.md

Read `$RIG_DIR/memory/RIG_GAPS.md`. Collect all entries that do **not** have `[submitted]` in their header.

If there are no unsubmitted entries, say:
> "No unsubmitted gaps in `$RIG_DIR/memory/RIG_GAPS.md`.
> Run tasks for a while and then come back — gaps are logged automatically during `/rig-session-end`."

---

## Step 2 — Cross-check ERRORS.md

Read `$RIG_DIR/memory/ERRORS.md`. Look for entries that describe friction with The Rig's own
workflow rather than project-specific bugs. Examples of Rig-related errors:
- "pre-tool.sh blocked an operation that should have been allowed"
- "A process step was missing or wrong"
- "A slash command produced unexpected output"
- "Hook fired when it shouldn't have / didn't fire when it should"

For each Rig-related ERRORS.md entry NOT already reflected in `RIG_GAPS.md`:
- Synthesize it into a gap entry using the standard format, including
  `**Scope**: project` (do not infer `rig-core` without explicit evidence)
- Append it to `RIG_GAPS.md` automatically (no confirmation needed — this is non-destructive)
- Note how many new entries were synthesized

---

## Step 3 — Display report

Print the following:

```
## Rig Gaps Report — [project name] — [today's date]

[N] unsubmitted entries:

---
[paste each unsubmitted entry verbatim from RIG_GAPS.md]
---

## How to review

Review logged gaps and decide which to act on. If you're contributing to The Rig,
bring these to a Rig dev session or use `/rig-self-feedback --submit` to open GitHub issues directly.
```

---

## Step 4 — Offer to mark as submitted

After displaying the report, ask:

> "Mark these [N] entries as submitted in `RIG_GAPS.md`? (Useful if you're about to paste
> them into a Rig dev session.)"

If the user confirms:
- Append ` [submitted YYYY-MM-DD]` to each entry's `## [date]` header line
- Confirm: "[N] entries marked as submitted."

If the user declines or there's nothing to mark, skip silently.

---

## Push mode (developer shortcut)

If the user says **"push"**, **"--push"**, or **"submit to rig"**, run this flow instead
of (or after) displaying the report. This is a same-machine shortcut — it works only
when The Rig's own repo is accessible on disk.

### Step P1 — Resolve the destination

Read `rig-gaps-push-target:` from `CLAUDE.md`:

```bash
# rig-gaps-push-target-read-start
PUSH_TARGET=$(python3 "$REPO/bin/rig-config" get "$REPO/CLAUDE.md" rig-gaps-push-target) || PUSH_TARGET=""
# rig-gaps-push-target-read-end
```

If the field is absent or empty, fail gracefully:
> "No `rig-gaps-push-target:` set in `CLAUDE.md`. Add a line like:
> `rig-gaps-push-target: /Users/you/.rig/projects/<project>/memory/RIG_GAPS.md`
> Then retry."
Stop.

Verify the target file exists:
```bash
[[ -f "$PUSH_TARGET" ]] || { echo "Target not found: $PUSH_TARGET"; exit 1; }
```

If it doesn't exist, fail gracefully:
> "Target file not found: `$PUSH_TARGET`. Check the path in `rig-gaps-push-target:` and retry."
Stop.

### Step P2 — Preview and confirm

Display the entries that will be pushed (same format as Step 3 report).
Ask:
> "Push [N] entries to `$PUSH_TARGET`? These will be appended to the configured
> maintainer's `RIG_GAPS.md` for review. Strip any project-specific details
> before submitting. Confirm? (yes / no)"

Wait for explicit confirmation. Do not push without it.

### Step P3 — Append entries

Append each unsubmitted entry verbatim to `$PUSH_TARGET`:

```bash
echo "" >> "$PUSH_TARGET"
echo "## [ENTRY CONTENT]" >> "$PUSH_TARGET"
```

One blank line before each entry. Do not duplicate entries that already exist in
the destination (check for matching `## [date] —` header lines before appending).

### Step P4 — Mark as submitted

Append ` [submitted YYYY-MM-DD]` to each pushed entry's `## [date]` header in the
**source** `RIG_GAPS.md` (the current project's file, not the destination).

Confirm:
> "[N] entries pushed to `$PUSH_TARGET` and marked as submitted."

---

## Submit mode (GitHub issue creation)

If the user says **"submit"**, **"--submit"**, or **"open issues"**, run this flow.
This creates real GitHub issues in `[UPSTREAM_REPO]` via the `gh` CLI.
It requires explicit opt-in and `gh` auth with public repo access.

### Step S1 — Check opt-in

Look for the opt-in sentinel:

```bash
OPT_IN="$RIG_DIR/memory/.rig-contribute-enabled"
```

If the file does not exist:

> "GitHub submission is opt-in. To enable it, run:
> `touch $RIG_DIR/memory/.rig-contribute-enabled`
>
> This allows `/rig-self-feedback --submit` to create public GitHub issues in
> `[UPSTREAM_REPO]` on your behalf. Gap entries become publicly visible.
> Only enable this if you're comfortable sharing workflow observations publicly."

Stop. Do not proceed without the opt-in file.

### Step S2 — Check gh auth

```bash
gh auth status 2>&1
```

If `gh` is not installed or not authenticated:

> "Submit mode requires the `gh` CLI with GitHub auth.
> Install: `brew install gh`  |  Auth: `gh auth login`
> Then retry."

Stop.

### Step S3 — Privacy warning and entry preview

Show a privacy warning once:

> "⚠ **Privacy notice:** the following entries will be posted as public GitHub
> issues in `[UPSTREAM_REPO]`. Anyone can read them.
> Strip any project-specific details (client names, internal paths, proprietary
> logic) before submitting. You will review each entry individually."

Then list the unsubmitted entries by title only (no body):

> "**[N] entries ready to review:**
> 1. [title from first entry header]
> 2. [title from second entry header]
> …
>
> Say **go** to step through each one, or **cancel** to stop."

Wait for confirmation. Do not submit without it.

### Step S4 — Per-entry review and submission

For each unsubmitted entry, in order:

1. **Show the exact issue action:** target repository
   `[UPSTREAM_REPO]`, title derived from the entry header, complete body,
   and `type: gap-report` label if it exists (otherwise show that no label will
   be applied). Format the body as it will appear in the GitHub issue:

   ```
   ## Entry [N of M]: [title]

   [full entry body]

   ---
   *Submitted via `/rig-self-feedback --submit` from The Rig.*
   ```

2. **Ask the user:**

   > "Approve creation of this exact GitHub issue? Options:
   > - **yes** — submit as shown
   > - **edit** — paste a revised body, then submit
   > - **skip** — leave this entry unsubmitted
   > - **stop** — stop here, don't submit any more"

3. **If yes:**
   - Derive the issue title: take the text after `— ` in the `## [date] — [title]` header line. Strip the date prefix.
   - **Exact tracker write approval:** only this entry's explicit **yes** to
     the displayed target, title, full body, and label authorizes the one
     issue creation below. The earlier **go** only starts review. If the
     proposal changed after that **yes**, preview it again and seek a new
     approval immediately before writing.
   - Run:
     ```bash
     gh issue create \
       --repo [UPSTREAM_REPO] \
       --title "[derived title]" \
       --body "[entry body + submitted-via footer]" \
       --label "type: gap-report"
     ```
     (If the label doesn't exist, omit `--label` silently — don't fail.)
   - Capture the issue URL returned by `gh issue create`.
   - Report: `✓ Submitted as [URL]`

4. **If edit:**
   - Ask: "Paste the revised entry body:"
   - Wait for the user to provide text.
   - Return to Step 1 with the revised body and show the exact action again.
     Submit only after the user explicitly approves that revised action.

5. **If skip:**
   - Note: "[title] skipped."
   - Move to next entry.

6. **If stop:**
   - Stop the loop. Do not process remaining entries.

### Step S5 — Mark submitted entries

After the loop, for each entry that was successfully submitted:

- Update its header line in `RIG_GAPS.md`:
  ```
  ## [2026-05-09] — [title] [submitted: github:#N YYYY-MM-DD]
  ```
  Where `#N` is the issue number extracted from the URL returned by `gh issue create`.

Confirm:
> "[N] entries submitted to [UPSTREAM_REPO]. [M] skipped.
> Submitted entries marked in `RIG_GAPS.md`."

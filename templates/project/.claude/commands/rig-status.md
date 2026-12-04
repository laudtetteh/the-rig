# Command: /rig-status

Show where the project stands, with a one-line Rig health verdict. Add
`--health` for the full installation health check.
Pure diagnostic — no writes, no side effects.

## What this does

- **Default (`/rig-status`):** a project dashboard — branch, active tasks,
  backlog count, recent progress, pending flags — followed by one health line
  from `bin/rig doctor --json`.
- **`/rig-status --health`:** doctor's failing and advisory checks rendered with
  their own `fix:` hints, from `bin/rig doctor --health`. This command keeps no
  separate checklist, so it cannot reach a different verdict.

This command replaces the former `/rig-status`, which shadowed Claude Code's
built-in `/status` panel (version, model, account, API connectivity). In Claude
Code, use the built-in `/status` for those.

## Usage

```
/rig-status            # project dashboard + one-line health verdict
/rig-status --health   # full installation health check
```

Run the default:
- At the start of a session as a faster alternative to reading full context files
- After a long task to orient before deciding what's next
- When the user asks "where are we?", "what's active?", or "what's in the backlog?"

Run `--health`:
- After a fresh install to verify everything wired correctly
- When a hook is not firing and you want to diagnose why
- After an upgrade to confirm files updated as expected
- Any time you need a full "is The Rig healthy?" answer

---

> **RIG_DIR resolution (stealth mode):** Before reading any `$RIG_DIR/` path,
> resolve where `$RIG_DIR/` actually lives. If `.rigpath` exists at the project
> root, read it — it contains the absolute path to the external `$RIG_DIR/`
> directory.
>
> ```bash
> REPO=$(git rev-parse --show-toplevel)
> if [[ -e "$REPO/.rigpath" || -L "$REPO/.rigpath" ]]; then
>   RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 1
> else
>   RIG_DIR="$REPO/.rig"
> fi
> ```
>
> The checks below use `$RIG_DIR/` for Rig-managed state. `$RIG_DIR` is the
> resolved Rig directory, not the repository; `$REPO` is the repository root.

---

## Default mode — project dashboard

Use this mode unless the arguments contain `--health`. Output a clean,
scannable dashboard — not walls of text.

### 1. Branch

```bash
git branch --show-current
```

Show: `**Branch:** [name]`

### 2. Active tasks

```bash
ls "$RIG_DIR/tasks/active/" 2>/dev/null
```

Ignore dotfiles such as `.gitkeep`. For each task file: read the `## Goal`
section (first sentence only) and the `**Status**` field. Format as a bullet
list:

```
**Active tasks (N):**
- TASK_foo.md — [one-sentence goal]
```

If none: `**Active tasks:** none`

### 3. Backlog

Count task files in `$RIG_DIR/tasks/backlog/`, excluding dotfiles and
`TASK_example.md*`. Show: `**Backlog:** N task(s)` — count only, no details.

### 4. Recent progress

Read `$RIG_DIR/memory/PROGRESS.md`. New entries are inserted at the top
(after the `## Format` section when it exists), so the most recent entries are
the first entry headings in the file — not the last ones. Skip the `## Format`
heading and any `##` line inside a fenced code block (the format example).
Show the five most recent entry headings and the first body line under each:

```
**Recent progress:**
- [section heading] — [first body line]
```

If the file is absent: skip this section.

### 5. Pending flags

```bash
[[ -f "$RIG_DIR/memory/.wrap-needed" ]] && echo "wrap-needed"
[[ -f "$RIG_DIR/memory/.post-merge-pending" ]] && echo "post-merge-pending"
```

If `.wrap-needed` exists: `⚠️ /rig-wrap needed — last session didn't wrap`
If `.post-merge-pending` exists: `⚠️ /rig-post-merge pending — a merge landed since last run`

If no flags: omit this section.

### 6. Health verdict

```bash
python3 - "$REPO" <<'PY'
import json, subprocess, sys
repo = sys.argv[1]
try:
    out = subprocess.run([f"{repo}/bin/rig", "doctor", "--json"], capture_output=True,
                         text=True, timeout=60).stdout
    summary = json.loads(out)["summary"]
    print(f"pass={summary.get('pass', 0)} fail={summary.get('fail', 0)}")
except Exception as exc:
    print(f"unavailable ({type(exc).__name__})")
PY
```

- `fail=0`: `**Rig health:** ✓ healthy`
- `fail>0`: `**Rig health:** ✗ [N] check(s) failing — run /rig-status --health or bin/rig doctor`
- `unavailable`: `**Rig health:** not checked (bin/rig doctor unavailable) — run /rig-status --health`

Stop here in default mode.

---

## Health mode (`--health`) — doctor's checks, one source of truth

`--health` has no opinion of its own. It renders doctor's failing and advisory
checks. There is no second hook list, memory inventory, or permission
count here to drift from the doctor JSON report; if doctor and this report ever
disagree, this command is wrong.

### 1. Run the renderer

```bash
REPO=$(git rev-parse --show-toplevel)
"$REPO/bin/rig" doctor --health
```

`doctor --health` exits 1 when a check fails. Its output is still the complete
report, so render it and continue; do not treat the exit code as "no output".

### 2. Print the report

Print the header:

```
## Rig Status — [project name from CLAUDE.md] — [YYYY-MM-DD]
```

Then print the renderer's output verbatim under `**Doctor checks:**`. Keep every
`FAIL` and `ADVISORY` line and its `fix:` hint exactly as doctor printed them. Do
not add checks, reorder them, recompute counts, or write your own repair steps:
if a line seems missing, rerun the renderer instead of reconstructing it.

Finish with one summary line taken from the renderer's own numbers. Branch on
the failing count, never on whether an advisory line exists: an advisory-only
run is healthy.

- `Rig health: healthy` (including `healthy, 1 advisory`) →
  `**Overall: ✓ healthy — no failing checks; [M] advisory**`, or
  `**Overall: ✓ healthy — no failing or advisory checks**` when M is 0.
- `Rig health: [N] failing...` with N greater than 0 →
  `**Overall: ✗ [N] failing, [M] advisory** — see the FAIL and ADVISORY lines above`.

Never print ✗ when the failing count is 0.

Do not list the issues again; the user has already read them.

Add the identity lines once, before the checks. Resolve them from `CLAUDE.md`
and `$RIG_DIR/VERSION`; the tracker value must be the normalized one from
`rig-tracker-config.py`, not a raw grep of the setting:

```bash
RIG_VERSION=$(cat "$RIG_DIR/VERSION" 2>/dev/null || echo "unknown")
BASE_BRANCH=$(grep "^base-branch:" "$REPO/CLAUDE.md" 2>/dev/null | awk '{print $(2)}' | tr -d '[:space:]')
TRACKER_JSON=$(python3 "$REPO/bin/rig-tracker-config.py" show "$REPO/CLAUDE.md") || exit 1
ISSUE_TRACKING=$(printf '%s' "$TRACKER_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["tracker"])') || exit 1
```

```
**Rig version:** [RIG_VERSION]
**Base branch:** [BASE_BRANCH or "not set in CLAUDE.md"]
**Issue tracking:** [ISSUE_TRACKING (normalized; `github` when absent)]
```

### 3. Optional provider hint (Claude Code only)

`/doctor prompt-audit` requires Claude Code 2.1.283+. `/context all` has no
published minimum; it is verified in Claude Code 2.1.333, so do not advertise it
below that version.

- If `claude --version` reports 2.1.283 or newer, append:
  > For a prompt-quality view from the provider itself, Claude Code 2.1.283+ has `/doctor prompt-audit`.
- If it reports 2.1.333 or newer, append to the same line:
  > `/context all` lists the memory files it loaded (verified in 2.1.333).
- End the line with:
  > These are version-gated provider surfaces, not a replacement for the Rig doctor checks above.

Do not invoke either provider command or install a hook for it from this command.

---

## Notes

- `/rig-status` is read-only in both modes. It never modifies any file.
- `--health` is a view of the doctor checks, not a second diagnostic. To see
  every passing, skipped, failing, and advisory check, run the CLI with no flags
  (or pass `--json`).
- For manifest/stealth diagnostics (provenance, mode/hash drift, stale entries), run
  `bin/rig doctor` (or `bin/rig doctor --json`). Reserve `/rig-debug` for genuine
  hypothesis-driven bug investigation, not manifest inspection.
- If the report shows hooks as present but they still aren't firing, the likely cause
  is that `settings.json` does not register them — check doctor's `settings_json`
  result.

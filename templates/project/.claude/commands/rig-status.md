# Command: /rig-status

Show where the project stands, with a one-line Rig health verdict. Add
`--health` for the full installation health check.
Pure diagnostic — no writes, no side effects.

## What this does

- **Default (`/rig-status`):** a project dashboard — branch, active tasks,
  backlog count, recent progress, pending flags — followed by one health line
  from `bin/rig doctor --json`.
- **`/rig-status --health`:** doctor's failing and advisory checks rendered with
  their own `fix:` hints, from `bin/rig doctor --health`, plus one hook-wiring
  line for each provider selected in `$RIG_DIR/install-targets.json`. Doctor's
  Codex hook checks only run inside a Codex session, so a Codex or OpenCode
  target's hooks are verified by the provider preflight in step 3, not inferred
  from Claude.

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

### 4. Open decisions

Read the exact session's existing decision ledger (read-only; list does not create or modify it):

```bash
"$REPO/bin/rig" session decision list --json
```

Also scan active task cards for an optional `## OPEN DECISIONS` block. Render:

```
**Open decisions (N):**
- `<ledger-id>` — [question] — open (ledger)
- `<ledger-id>` — [question] — unverified (not in current session ledger; task card says `<status>`)
```

Show `open` only when the ID matches an open entry in the current session's ledger output. If an ID is absent (another session, answered, or ledger unavailable), label it `unverified`; never mark it resolved or infer the answer. If the session is not exact or the ledger cannot be read, state that and show task-card entries as unverified. If none: `**Open decisions:** none`.

Only the user resolves decisions; this command never closes, answers, or writes the ledger or task card. `$RIG_DIR/memory/DECISIONS.md` records durable architectural/product decisions; a blocking question belongs under `## Blockers` with `**On block**`; neither replaces the existing `rig session decision` ledger.

### 5. Recent progress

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

### 6. Pending flags

```bash
STATUS_JSON=$("$REPO/bin/rig" session obligation status --json)
STATUS_JSON="$STATUS_JSON" python3 - <<'PY'
import json, os
data = json.loads(os.environ["STATUS_JSON"])
wrap = (data.get("wrap") or {}).get("classification")
post = data.get("post_merge") or {}
if wrap in ("current", "legacy"):
    print("wrap-needed")
if wrap == "project":
    print("project-reminder")
if post.get("pending") is True:
    print("post-merge-pending")
PY
```

- `wrap-needed` (classification `current` or `legacy`): `⚠️ /rig-session-end needed — last session didn't wrap`
- `project-reminder` (classification `project`): `ⓘ Non-blocking project reminder — unscoped PROGRESS entries need expansion during the next wrap`
- `post-merge-pending` (`post_merge.pending` true): `⚠️ /rig-post-merge pending — a merge landed since last run`
- Other-anchor-only wrap markers are not attributed to this session and show no missing-wrap warning.
- If no line is printed: omit this section.

### 7. Health verdict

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

## Health mode (`--health`) — doctor's checks plus selected-provider wiring

`--health` has no opinion of its own about doctor's checks. It renders doctor's
failing and advisory checks, plus one provider hook-wiring line per selected
provider: Codex hook wiring (doctor only checks it inside a Codex session) and
OpenCode adapters (doctor reports them only when failing or advisory). That
preflight does not restate doctor's checks, memory inventory, or permission
count, so it cannot reach a different verdict about them; if doctor and this
report ever disagree, this command is wrong.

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
Doctor's `instruction_volume` line is one of these: it comes from the same
checks list as `doctor --json` and already carries live lines, live bytes, raw
lines, and the distance to the line target for each provider-labelled row (up
to four: global Claude, global Codex, and the project files). Print it; never
recompute instruction sizes or substitute your own measurement.

Doctor's first line is its own verdict, `Rig health: ...`. When `PROVIDER_FAILS`
is greater than 0 and that verdict says healthy, replace only that line with
`Rig health: doctor checks healthy, [PROVIDER_FAILS] provider hook check(s)
failing` so the report never announces healthy and failing together. Also
suppress doctor's `No failing or advisory checks.` line in that case — it is the
same verdict restated, and it contradicts the provider FAIL lines. Keep doctor's
`Checks:` line and every individual check line as printed; when doctor itself
reports failing checks, leave its verdict and closing lines unchanged.

Finish with one summary line. Three counts feed it: doctor's failing count,
`PROVIDER_FAILS` and `PROVIDER_ADVISORIES` from the step 3 preflight. Never count
a provider advisory as failing. Branch on the combined failing count, never on
whether an advisory line exists: an advisory-only run is healthy.

- `Rig health: healthy` (including `healthy, 1 advisory`) and `PROVIDER_FAILS`
  is 0 →
  `**Overall: ✓ healthy — no failing checks; [M] advisory**`, or
  `**Overall: ✓ healthy — no failing or advisory checks**` when M is 0.
- doctor failing count + `PROVIDER_FAILS` greater than 0 →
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

### 3. Provider hook wiring (selected providers)

Doctor's `settings_json` check parses Claude settings as JSON from any runtime but
does not verify hook registration, and its Codex hook checks only run inside a
Codex session (`CODEX_THREAD_ID`). The preflight below covers Codex hook wiring,
summarizes OpenCode adapters, and deliberately leaves a Claude-only report
untouched for compatibility. Run this block once and place its output under the
identity lines, above `**Doctor checks:**`:

```bash
# provider-health:start
# One line per provider selected in $RIG_DIR/install-targets.json. A Claude-only
# target intentionally prints nothing: its report stays doctor-only for
# compatibility. Doctor's settings_json only validates JSON, so this skip is
# *not* Claude hook validation — do not describe it that way.
REPO="${REPO:-$(git rev-parse --show-toplevel)}"
if [ -z "${RIG_DIR:-}" ]; then
  if [ -e "$REPO/.rigpath" ] || [ -L "$REPO/.rigpath" ]; then
    RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 1
  else
    RIG_DIR="$REPO/.rig"
  fi
fi
python3 - "$REPO" "$RIG_DIR" <<'PY'
import json
import os
import sys

root, rig = sys.argv[1], sys.argv[2]

CLAUDE_EVENTS = ["PreToolUse", "PostToolUse", "Stop", "SessionStart",
                 "UserPromptSubmit", "PermissionRequest", "SessionEnd",
                 "PreCompact", "PostCompact"]
# Mirrors templates/project/.codex/hooks.json: every event must be registered
# and every registration must point at the Rig adapter.
CODEX_EVENTS = ["SessionStart", "SessionEnd", "SubagentStart", "SubagentStop",
                "PreToolUse", "PermissionRequest", "PostToolUse", "PreCompact",
                "PostCompact", "UserPromptSubmit", "Stop"]
OPENCODE_WIRING = [".opencode/plugins/rig-guard.ts",
                   ".opencode/rig-guard/core.mjs",
                   ".opencode/plugins/rig-lifecycle.ts",
                   ".opencode/rig-lifecycle/core.mjs"]
ORDER = ["claude", "codex", "opencode"]
REINSTALL = {"claude": "install.sh --project-only --project-agent claude --strategy merge",
             "codex": "install.sh --project-only --project-agent codex --strategy merge"}
UPGRADE = "/rig-self-upgrade --scope=project --mode=agent"

output = []
failing = 0
advisory = 0


def pass_line(provider, detail):
    output.append(f"**Hooks ({provider}):** \u2713 {detail}")


def advisory_line(provider, detail, fix):
    global advisory
    advisory += 1
    output.append(f"ADVISORY  hooks({provider}): {detail}")
    output.append(f"      fix: {fix}")


def fail_line(provider, detail, fix):
    global failing
    failing += 1
    output.append(f"FAIL  hooks({provider}): {detail}")
    output.append(f"      fix: {fix}")


def selected_providers():
    targets = os.path.join(rig, "install-targets.json")
    if os.path.lexists(targets):
        try:
            with open(targets) as handle:
                data = json.load(handle)
        except (OSError, ValueError) as exc:
            return None, f"install-targets.json is unreadable ({exc})"
        if not isinstance(data, dict):
            return None, "install-targets.json has invalid target metadata"
        agents = data.get("agents")
        if (data.get("schema_version") != 1 or not isinstance(agents, list)
                or any(agent not in ORDER for agent in agents)
                or len(agents) != len(set(agents))):
            return None, "install-targets.json has invalid target metadata"
        return agents, None
    # Legacy install: infer from the same evidence doctor falls back to.
    inferred = []
    if (os.path.isfile(os.path.join(root, ".claude", "settings.json"))
            or os.path.isdir(os.path.join(root, ".claude", "commands"))):
        inferred.append("claude")
    if (os.path.isfile(os.path.join(root, ".codex", "hooks.json"))
            or os.path.isfile(os.path.join(root, ".codex", "config.toml"))
            or os.path.isdir(os.path.join(root, ".agents", "skills"))):
        inferred.append("codex")
    if os.path.isdir(os.path.join(root, ".opencode")):
        inferred.append("opencode")
    return inferred, None


def check_claude():
    path = os.path.join(root, ".claude", "settings.json")
    if not os.path.isfile(path):
        fail_line("Claude Code", ".claude/settings.json missing",
                  REINSTALL["claude"] + ", or " + UPGRADE)
        return
    try:
        with open(path) as handle:
            data = json.load(handle)
        hooks = data.get("hooks") if isinstance(data, dict) else None
    except (OSError, ValueError) as exc:
        fail_line("Claude Code", f".claude/settings.json is unreadable ({exc})",
                  "python3 -m json.tool .claude/settings.json")
        return
    missing = [event for event in CLAUDE_EVENTS
               if not isinstance(hooks, dict) or not hooks.get(event)]
    if missing:
        fail_line("Claude Code",
                  "settings.json does not register: " + ", ".join(missing),
                  "restore Claude hook registration: " + REINSTALL["claude"])
        return
    pass_line("Claude Code",
              ".claude/settings.json registers all 9 expected hook events")


def check_codex():
    problems = []
    hooks_path = os.path.join(root, ".codex", "hooks.json")
    adapter = os.path.join(root, ".codex", "hooks", "rig-adapter.sh")
    if not os.path.isfile(hooks_path):
        problems.append(".codex/hooks.json missing")
    else:
        try:
            with open(hooks_path) as handle:
                data = json.load(handle)
        except (OSError, ValueError) as exc:
            problems.append(f".codex/hooks.json is unreadable ({exc})")
        else:
            hooks = data.get("hooks") if isinstance(data, dict) else None
            if not isinstance(hooks, dict):
                problems.append(".codex/hooks.json has no hooks object")
            else:
                missing = []
                for event in CODEX_EVENTS:
                    commands = []
                    for entry in hooks.get(event) or []:
                        if not isinstance(entry, dict):
                            continue
                        for hook in entry.get("hooks") or []:
                            command = hook.get("command") if isinstance(hook, dict) else None
                            if isinstance(command, str):
                                commands.append(command)
                    if not any("rig-adapter.sh" in command for command in commands):
                        missing.append(event)
                if missing:
                    problems.append(".codex/hooks.json does not register rig-adapter.sh for: "
                                    + ", ".join(missing))
    if not os.path.isfile(adapter):
        problems.append(".codex/hooks/rig-adapter.sh missing")
    elif not os.access(adapter, os.X_OK):
        problems.append(".codex/hooks/rig-adapter.sh not executable")
    if problems:
        fail_line("Codex", "; ".join(problems),
                  REINSTALL["codex"] + " (or " + UPGRADE + "), then chmod +x .codex/hooks/rig-adapter.sh")
    else:
        pass_line("Codex", f".codex/hooks.json registers .codex/hooks/rig-adapter.sh "
                           f"for all {len(CODEX_EVENTS)} expected events; adapter executable")


def rig_recorded_paths():
    """Paths recorded as Rig-owned in provenance, as doctor computes them (#902)."""
    manifest = os.path.join(rig, "memory", ".rig-manifest")
    paths = set()
    try:
        with open(manifest) as handle:
            for line in handle:
                fields = line.split(None, 1)
                if len(fields) == 2:
                    paths.add(fields[1].strip())
    except OSError:
        return set()
    provenance = os.path.join(rig, "memory", ".rig-manifest.json")
    try:
        with open(provenance) as handle:
            data = json.load(handle)
    except (OSError, ValueError):
        return set()
    entries = data.get("entries") if isinstance(data, dict) else None
    if not isinstance(entries, dict):
        return set()
    return {rel for rel, entry in entries.items()
            if isinstance(rel, str) and rel in paths and isinstance(entry, dict)
            and entry.get("owner") == "rig"}


def check_opencode():
    missing = [rel for rel in OPENCODE_WIRING
               if not os.path.isfile(os.path.join(root, rel))]
    recorded_paths = rig_recorded_paths()
    recorded = [rel for rel in OPENCODE_WIRING if rel in recorded_paths]
    if recorded and missing:
        fail_line("OpenCode", "adapter wiring missing: " + ", ".join(missing),
                  "preview a project-only Rig installer upgrade")
    elif not recorded:
        # Doctor treats an install from before the OpenCode adapters as an
        # advisory gap, not a failure; match that severity here.
        advisory_line("OpenCode",
                      "adapter wiring is not recorded as Rig-owned manifest "
                      "provenance; preview a project-only Rig installer upgrade to add it",
                      "preview a project-only Rig installer upgrade")
    elif len(recorded) != len(OPENCODE_WIRING):
        advisory_line("OpenCode",
                      "adapter wiring present but only partly recorded as "
                      "Rig-owned manifest provenance",
                      "preview a project-only Rig installer upgrade")
    else:
        pass_line("OpenCode", "plugin adapters present: .opencode/plugins/rig-guard.ts "
                              "and .opencode/plugins/rig-lifecycle.ts (+ core modules)")


providers, error = selected_providers()
if error:
    fail_line("install-targets", error,
              "restore valid install-target metadata from a backup or rerun the installer")
elif not providers:
    output.append("**Hooks:** no provider selected in install-targets.json \u2014 "
                  "no provider hook surface to check")
elif set(providers) != {"claude"}:
    output.append("**Provider hook wiring:**")
    checks = {"claude": check_claude, "codex": check_codex, "opencode": check_opencode}
    for provider in ORDER:
        if provider in providers:
            checks[provider]()

if output:
    print("\n".join(output))
raise SystemExit(1 if failing else 0)
PY
# provider-health:end
```

The block exits 1 when a provider check fails and still prints every line, like
`doctor --health`: render the output and continue.

Rules for this section:

- Count the `FAIL  hooks(` lines as `PROVIDER_FAILS` and the
  `ADVISORY  hooks(` lines as `PROVIDER_ADVISORIES`. Report them verbatim and
  keep each `fix:` line — it is the repair path for that provider. Added to
  doctor's counts, they are the N and M in the overall line, so N and M always
  equal the FAIL and ADVISORY lines printed in the report.
- OpenCode severity matches doctor: an adapter set with no manifest provenance is
  an advisory gap, and it fails only when a recorded Rig-owned adapter is
  missing.
- Print one line per selected provider. A mixed project reports Claude and Codex
  (and OpenCode when selected) separately; never summarize them as "all required
  hooks".
- A provider the block did not print is not installed for this project. Do not
  check it, and do not describe another provider's green line as covering it.
- A Claude-only target prints nothing here: its report stays doctor-only for
  compatibility, not because doctor validated Claude hook registration.

### 4. Optional provider hint (Claude Code only)

This hint is Claude Code only. Codex and OpenCode have no interactive command equivalent;
do not print it for another provider, and do not imply it applies there.

In a Claude Code session, run the block below once and append its single output
line. In a Codex or OpenCode session, print nothing and skip this section. The
block prints an explicit no-hint line on versions that predate the surfaces, so
the closing sentence is never appended on its own.

```bash
# provider-hint:start
# Claude Code only. Prints exactly one hint line, or an explicit no-hint line
# when the installed version has no version-gated provider surface. Never
# invokes a provider command and never installs a hook.
VERSION=""
if command -v claude >/dev/null 2>&1; then
  VERSION="$(claude --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)"
fi
python3 - "$VERSION" <<'PY'
import re
import sys

version = sys.argv[1]
match = re.fullmatch(r"(\d+)\.(\d+)(?:\.(\d+))?", version)
parts = tuple(int(part) for part in match.groups(default="0")) if match else None
if parts is None:
    print("No provider-native hint: Claude Code version unknown or not installed.")
elif parts >= (2, 1, 283):
    hint = ("For a prompt-quality view from the provider itself, Claude Code "
            "2.1.283+ has `/doctor prompt-audit`.")
    if parts >= (2, 1, 333):
        hint += (" `/context all` lists the memory files it loaded (verified in "
                 "2.1.333; no published minimum).")
    hint += (" These are version-gated Claude-only provider surfaces, not a "
             "replacement for the Rig doctor checks above.")
    print(hint)
else:
    print("No provider-native hint: this Claude Code version predates the "
          "version-gated provider surfaces.")
PY
# provider-hint:end
```

Do not invoke `/doctor prompt-audit` or `/context all`, and install no hook for
it, from this command. `InstructionsLoaded` is an optional Claude Code debugging hook that
reports which memory files loaded; it has no published minimum, The Rig does not
install it by default, and it enforces nothing. Do not present it as a
diagnostic step.

---

## Notes

- `/rig-status` is read-only in both modes. It never modifies any file.
- `/rig-status` never resolves, closes, or answers a decision; it only reads the
  existing `rig session decision` ledger and task-card `OPEN DECISIONS` claims.
- `--health` is a view of the doctor checks, not a second diagnostic. To see
  every passing, skipped, failing, and advisory check, run the CLI with no flags
  (or pass `--json`).
- For manifest/stealth diagnostics (provenance, mode/hash drift, stale entries), run
  `bin/rig doctor` (or `bin/rig doctor --json`). Reserve `/rig-debug` for genuine
  hypothesis-driven bug investigation, not manifest inspection.
- If the report shows hooks as present but they still aren't firing, check the
  provider the report names: doctor's `settings_json` covers Claude Code's
  `.claude/settings.json`, `hooks(Codex)` covers `.codex/hooks.json` registration
  and the adapter's executable bit, and `hooks(OpenCode)` covers the plugin
  adapters. A provider the report does not name is not installed for this
  project; never infer its health from another provider's green line.

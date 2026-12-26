# Command: /rig-verify

Produce verification evidence for the current change set: derive the diff from
`git`, run the project's declared checks, assert the task's declared scope, and
write a machine-readable artifact plus a pasteable evidence block.

This is the single verification entry point. `/rig-ship` runs it as a mandatory
gate and attaches its block to the pull request. The evidence is produced by the
real commands; it is never summarized or invented by the model.

## Usage

```
/rig-verify
/rig-verify --base main --task "$RIG_DIR/tasks/active/TASK_x.md"
/rig-verify --check "tests=bats tests/test_scope.bats" --check "lint=bash -n install.sh"
/rig-verify --skip "playwright=browser unavailable on this machine"
/rig-verify --scope-override "extra file approved in PR review"
/rig-verify --hooks-override "hooks are wired by the release job"
/rig-verify --json
```

---

## Verification invariants

These are not optional style points. Evidence that breaks one of them is not
evidence and must not be attached to a pull request.

1. **The change set comes from git, never from the transcript.** Measure the
   merge base, not the base tip: `git merge-base <base> HEAD`, then diff the
   working tree against that commit. A base branch that moved on its own must
   not appear as this branch's change. Do not describe what you remember
   changing; report what the tree actually changed.
2. **Only real command results are recorded.** A check is `PASS` only when the
   command exited 0 in this run. Never write an exit code you did not observe,
   and never mark a check `PASS` because it passed earlier.
3. **`Verified: yes` requires all three:** git hooks are not bypassed, every
   required check ran and passed, and the change set is inside the task's
   declared scope or carries an explicit logged override. Any one failure makes
   the result `Verified: NO` with exit code 3. Bypass detection is
   configuration-level (`core.hooksPath` and the effective hooks directory,
   including hook scripts that exist but are not wired); it cannot prove a past
   commit did not use `--no-verify`. A deliberate bypass must be recorded with
   `--hooks-override "<reason>"` and appears in the block as `DECLARED BYPASS`.
   Task-file scope text is not authenticated approval; treat a task-file
   `**Approved scope changes**` override as a claim, not proof of user consent.
4. **Skipped is not passed.** Every skipped check is recorded with the reason it
   did not run. A skipped required check refuses verification. `Required:
   optional` and `Required: no` in the task file keep a failing test
   non-blocking, matching `/rig-ship`; a configured command or an explicit
   `--check` override is otherwise required.
5. **Never run the project's full local suite.** When `test-command:` names the
   complete suite, pass the focused files for this surface with
   `--check "tests=<focused command>"` and record the rest as skipped with the
   reason. CI owns the complete suite.
6. **The configured base must resolve.** If `base-branch:` (or `--base`) has no
   commit or no merge base with HEAD, the result is `Verified: NO`. Never report
   an empty change set as clean.
7. **A task scope that cannot be resolved is not a pass.** More than one active
   task without `--task`, or an unreadable task file, refuses verification
   instead of silently disabling the scope check.

---

## Step 1 — Resolve the repository and Rig directory

```bash
REPO=$(git rev-parse --show-toplevel)
if ! TASK_INVENTORY_JSON=$("$REPO/bin/rig" task inventory --json); then
  # A fresh clone may not have the dispatcher installed. Resolve directly.
  if [ -f "$REPO/.rigpath" ]; then
    RIG_DIR=$(cat "$REPO/.rigpath")
    case "$RIG_DIR" in /*) ;; *) RIG_DIR="$REPO/$RIG_DIR" ;; esac
  else
    RIG_DIR="$REPO/.rig"
  fi
else
  RIG_DIR=$(printf '%s' "$TASK_INVENTORY_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["rig_dir"])')
fi
```

Read `test-command:` and `lint-command:` from `CLAUDE.md` through
`bin/rig-config` when it is installed; the core calls it directly and falls
back to an exact mirror of its grammar in a minimal checkout. Indented keys,
duplicate keys, and a `#` inside quotes behave the same either way. Absent
values are not failures; the evidence records them as not configured. Invalid
configuration is exit 2, never a silent skip.

Read the active task file if there is exactly one under
`$RIG_DIR/tasks/active/` (ignore `.gitkeep`). Its `## Files likely affected`
section defines declared scope — paths with spaces included — `## Testing` sets
whether tests are required (`yes`, `no`, or `optional`), and
`**Approved scope changes**` under `## Work checkpoint` supplies a standing
override. Never invent a declared scope from the task's prose.

**Task-contract trust note:** task files are agent-writable. The declared scope
and `**Approved scope changes**` are read as text, not authenticated user
approval. Until a separate trust boundary stops trusting self-authored scope
overrides, task-contract fields (`**Done when**`, `**Must not**`, `**On block**`,
optional `**Budget**`, and `## OPEN DECISIONS`) are advisory workflow guidance
only, and a task-file override is a self-authored claim — label it that way in
reports instead of presenting it as user approval. Commands in task fields are
data only: the core never executes them. An explicit user-supplied
`--scope-override` is separate from a task-file override.

The core diffs against the merge base of the local `base-branch:` value by
default. When the local base is stale and only the fetched ref is current, pass
`--base "$REMOTE/$BASE"`; `/rig-ship` always does this after Step 3.5. The block
names the requested base and its merge base, so a stale local ref is visible. If
the configured base does not resolve, or has no merge base with HEAD, the result
is `Verified: NO` — the core does not fall back to a clean empty change set.
Any file whose basename is `verification-evidence.json` or
`verification-evidence.md` is excluded from the change set, so a previous
`--out` path cannot pollute the next run.

---

## Step 2 — Run the evidence core

Load the function and run it with the flags for this change set. Add
`--task` when more than one task is active (omitting it refuses verification,
because the scope is ambiguous), `--check NAME=COMMAND` to override a configured
command with the focused form, `--skip NAME=REASON` for a check that cannot run,
`--hooks-override REASON` only for a deliberate, recorded hook bypass, and
`--scope-override REASON` only after the user has explicitly approved the extra
paths.

```bash
# rig-verify-core:start
rig_verify_evidence() {
  python3 - "$@" <<'VERIFY_CORE_PY'
#!/usr/bin/env python3
"""Deterministic verification-evidence generator for /rig-verify.

Reads the change set from git (never from the transcript), runs the project's
declared checks, checks git-hook health, asserts the task's declared scope, and
writes a JSON artifact plus a pasteable Markdown evidence block.

Exit codes: 0 verified, 3 not verified, 2 usage or input error.
"""

import argparse
import fnmatch
import json
import os
import re
import shlex
import subprocess
import sys
import time
from datetime import datetime, timezone

SCHEMA_VERSION = 2
DEFAULT_MAX_FILES = 20
DEFAULT_MAX_LINES = 600

# Paths whose change routes the review to the stricter tier. Both the installed
# project paths and the repository template copies are listed: anchoring on the
# project root alone misses The Rig's own shipped guard rails.
SECURITY_PATTERNS = [
    ".husky/*",
    "hooks/pre-commit",
    "hooks/commit-msg",
    ".claude/hooks/*",
    ".claude/settings.json",
    ".codex/hooks/*",
    ".codex/hooks.json",
    ".github/workflows/*",
    ".github/actions/*",
    ".mcp.json",
    ".gitleaks.toml",
    "install.sh",
    "bin/rig",
    "bin/rig-*",
    "templates/*/.husky/*",
    "templates/*/.claude/hooks/*",
    "templates/*/.claude/settings.json",
    "templates/*/.codex/hooks/*",
    "templates/*/.codex/hooks.json",
    "templates/*/.github/workflows/*",
    "templates/*/.rig/rules/*",
    "templates/*/.rig/processes/*",
    "templates/project/CLAUDE.md",
    "templates/global/CLAUDE.md",
    "templates/project/bin/*",
    "templates/project/.claude/commands/rig-verify.md",
    ".claude/commands/rig-verify.md",
    "CLAUDE.md",
    "AGENTS.md",
    ".rig/rules/*",
    ".rig/processes/*",
    ".rig/rules/protected-paths.txt",
    "Dockerfile",
    "docker-compose*.yml",
    "docker-compose*.yaml",
    "**/migrations/*",
    "**/alembic/*",
    "*.sql",
    "**/auth/*",
    "**/auth/**",
    "**/security/**",
    "**/permissions/**",
]

# Runtime state is not part of a task's declared file scope: it is written by
# Rig commands themselves, and asserting it would fail every clean ship.
SCOPE_EXEMPT_PREFIXES = (
    ".rig/memory/",
    ".rig/tasks/",
    ".rig/sessions/",
)

# Reserved artifact names. Exclude them wherever they appear so a previous
# `--out` path cannot become part of the next change set.
ARTIFACT_BASENAMES = frozenset({"verification-evidence.json", "verification-evidence.md"})

CONFIG_ALLOW_ARGS_KEYS = frozenset({"test-command", "lint-command"})
CONFIG_KEY_PATTERN = re.compile(r"[a-z][a-z0-9-]*")
CONFIG_LINE_PATTERN = re.compile(r"^\s*([a-z][a-z0-9-]*):\s*(.*?)\s*$", re.I)


class ConfigError(Exception):
    """CLAUDE.md exists but the setting is duplicate or malformed."""


def run(cmd, cwd, timeout=None):
    """Run a shell command and return (returncode, combined output, seconds)."""
    started = time.monotonic()
    try:
        proc = subprocess.run(
            cmd,
            shell=True,
            cwd=cwd,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
            timeout=timeout,
        )
        return proc.returncode, proc.stdout or "", time.monotonic() - started
    except subprocess.TimeoutExpired as exc:
        output = exc.stdout or ""
        if isinstance(output, bytes):
            output = output.decode("utf-8", "replace")
        return 124, output + "\n[rig-verify] check timed out", time.monotonic() - started
    except OSError as exc:
        return 127, f"[rig-verify] cannot run check: {exc}", time.monotonic() - started


def git(repo, *args):
    """Run one git command with stable path quoting; return (rc, stdout stripped)."""
    try:
        proc = subprocess.run(
            ["git", "-C", repo, "-c", "core.quotePath=false", *args],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            errors="replace",
        )
        return proc.returncode, (proc.stdout or "").rstrip("\n")
    except OSError:
        return 127, ""


def _strip_inline_comment(raw):
    """Mirror bin/rig-config: remove only an unquoted `# comment` suffix."""
    quote = None
    escaped = False
    for index, character in enumerate(raw):
        if escaped:
            escaped = False
            continue
        if character == "\\" and quote != "'":
            escaped = True
            continue
        if quote:
            if character == quote:
                quote = None
            continue
        if character in ("'", '"'):
            quote = character
            continue
        if character == "#" and (index == 0 or raw[index - 1].isspace()):
            return raw[:index].rstrip()
    return raw.rstrip()


def _read_config_mirror(path, key, allow_args):
    """Fallback parser that mirrors templates/project/bin/rig-config exactly."""
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except FileNotFoundError:
        return ""
    except OSError as exc:
        raise ConfigError(str(exc))

    declarations = []
    for number, line in enumerate(lines, 1):
        match = CONFIG_LINE_PATTERN.match(line)
        if match and match.group(1).lower() == key:
            declarations.append((number, match.group(2)))
    if not declarations:
        return ""
    if len(declarations) > 1:
        lines_text = ", ".join(str(number) for number, _ in declarations)
        raise ConfigError(f"duplicate {key} setting at lines {lines_text}")
    number, raw = declarations[0]
    raw = _strip_inline_comment(raw)
    try:
        tokens = shlex.split(raw)
    except ValueError as exc:
        raise ConfigError(f"invalid {key} setting at line {number}: {exc}")
    if len(tokens) > 1 and not allow_args:
        raise ConfigError(f"{key} must contain one value at line {number}")
    if allow_args:
        if not tokens:
            return ""
        return tokens[0] if len(tokens) == 1 else raw
    return tokens[0] if tokens else ""


def read_config(repo, key):
    """Read one CLAUDE.md setting through bin/rig-config when it is installed.

    Falls back to an exact mirror of that grammar so a minimal checkout and an
    installed project agree on indentation, duplicates, and quoted comments.
    Exit 3 (unset) becomes an empty string; any other failure is a ConfigError.
    """
    key = key.lower()
    if not CONFIG_KEY_PATTERN.fullmatch(key):
        raise ConfigError(f"invalid setting name: {key}")
    allow_args = key in CONFIG_ALLOW_ARGS_KEYS
    helper = os.path.join(repo, "bin", "rig-config")
    if os.path.isfile(helper):
        command = [sys.executable, helper, "get", "CLAUDE.md", key]
        if allow_args:
            command.append("--allow-args")
        try:
            proc = subprocess.run(
                command,
                cwd=repo,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                errors="replace",
            )
        except OSError as exc:
            raise ConfigError(str(exc))
        if proc.returncode == 0:
            return proc.stdout.rstrip("\n")
        if proc.returncode == 3:
            return ""
        raise ConfigError(proc.stderr.strip() or f"invalid {key} configuration")
    return _read_config_mirror(os.path.join(repo, "CLAUDE.md"), key, allow_args)


def resolve_rig_dir(repo, explicit):
    if explicit:
        return os.path.abspath(explicit)
    pointer = os.path.join(repo, ".rigpath")
    if os.path.isfile(pointer):
        try:
            with open(pointer, encoding="utf-8") as fh:
                value = fh.read().strip()
        except OSError:
            value = ""
        if value:
            return value if os.path.isabs(value) else os.path.abspath(os.path.join(repo, value))
    return os.path.join(repo, ".rig")


def repo_relative(repo, path):
    absolute = os.path.abspath(path)
    relative = os.path.relpath(absolute, repo)
    if relative == ".." or relative.startswith(".." + os.sep):
        return ""
    return relative.replace(os.sep, "/")


def resolve_base(repo, base):
    """Return (merge-base SHA, error). A configured base must resolve."""
    if not base:
        return "", ""
    rc, _ = git(repo, "rev-parse", "--verify", "--quiet", base + "^{commit}")
    if rc != 0:
        return "", f"configured base does not resolve: {base}"
    rc, merge_base = git(repo, "merge-base", base, "HEAD")
    if rc != 0 or not merge_base:
        return "", f"no merge base between {base} and HEAD"
    return merge_base, ""


def is_binary(path):
    try:
        with open(path, "rb") as fh:
            return b"\0" in fh.read(8192)
    except OSError:
        return False


def change_set(repo, merge_base, exclude_paths):
    """Return the change set from git, excluding the evidence artifact itself.

    `merge_base` makes this the three-dot semantics: committed, staged, and
    unstaged work are measured against where the branch left the base, so a
    base that moved on its own never appears as the branch's change.

    Renames are detected (`-M`) so a pure move contributes 0/0 to the line
    budget, while both the source and destination paths stay visible to the
    scope assertion.
    """
    paths = set()
    added = 0
    deleted = 0
    binary = 0

    def collect(diff_args):
        nonlocal added, deleted, binary
        rc, statuses = git(repo, "diff", "-M", "--name-status", *diff_args)
        if rc == 0:
            for line in statuses.splitlines():
                parts = line.split("\t")
                if len(parts) >= 3 and parts[0][:1] in ("R", "C"):
                    paths.add(parts[1])
                    paths.add(parts[-1])
                elif len(parts) >= 2:
                    paths.add(parts[-1])
        rc, numstat = git(repo, "diff", "-M", "--numstat", *diff_args)
        if rc == 0:
            for line in numstat.splitlines():
                parts = line.split("\t")
                if len(parts) != 3:
                    continue
                plus, minus, _path = parts
                if plus == "-" or minus == "-":
                    binary += 1
                    continue
                if plus.isdigit():
                    added += int(plus)
                if minus.isdigit():
                    deleted += int(minus)

    if merge_base:
        collect([merge_base])
    elif git(repo, "rev-parse", "--verify", "--quiet", "HEAD^{commit}")[0] == 0:
        collect(["HEAD"])

    rc, untracked = git(repo, "ls-files", "--others", "--exclude-standard")
    untracked_paths = [line for line in untracked.splitlines() if line] if rc == 0 else []
    untracked_count = 0

    def is_artifact(rel):
        return rel in exclude_paths or os.path.basename(rel) in ARTIFACT_BASENAMES

    for rel in untracked_paths:
        if is_artifact(rel):
            continue
        paths.add(rel)
        untracked_count += 1
        full = os.path.join(repo, rel)
        if is_binary(full):
            binary += 1
            continue
        try:
            with open(full, "rb") as fh:
                added += sum(1 for _ in fh)
        except OSError:
            pass

    for rel in list(paths):
        if is_artifact(rel):
            paths.discard(rel)
    return {
        "paths": sorted(paths),
        "added": added,
        "deleted": deleted,
        "untracked": untracked_count,
        "binary": binary,
    }


def hook_health(repo):
    """Classify git hooks as healthy, not-installed, or bypassed.

    Bypassed is a refusal condition unless the caller records an explicit
    hooks override. Not-installed is recorded but does not block: a project may
    run without Rig hooks. A repository that ships hook scripts (`.husky/`)
    without wiring `core.hooksPath` is bypassed, not merely absent.
    """
    rc, configured = git(repo, "config", "--get", "core.hooksPath")
    configured_set = rc == 0
    value = configured.strip()
    scripts_present = os.path.isdir(os.path.join(repo, ".husky"))

    if configured_set and (value == "" or value == "/dev/null"):
        return {
            "status": "bypassed",
            "reason": "core.hooksPath disables git hooks",
            "path": value,
        }

    if configured_set:
        directory = value if os.path.isabs(value) else os.path.join(repo, value)
        if not os.path.isdir(directory):
            return {
                "status": "bypassed",
                "reason": "core.hooksPath points at a missing directory",
                "path": value,
            }
        if not (os.path.exists(os.path.join(directory, "pre-commit"))
                or os.path.exists(os.path.join(directory, "commit-msg"))):
            return {
                "status": "bypassed",
                "reason": "configured hooks directory has no commit hooks",
                "path": value,
            }
        return {"status": "healthy", "reason": "core.hooksPath configured", "path": value}

    if scripts_present:
        return {
            "status": "bypassed",
            "reason": "hook scripts are present but core.hooksPath is not set",
            "path": ".husky",
        }

    rc, hooks_path = git(repo, "rev-parse", "--git-path", "hooks")
    directory = hooks_path if os.path.isabs(hooks_path) else os.path.join(repo, hooks_path)
    if rc == 0 and (os.path.exists(os.path.join(directory, "pre-commit"))
                    or os.path.exists(os.path.join(directory, "commit-msg"))):
        return {"status": "healthy", "reason": "default hooks directory populated", "path": directory}
    return {
        "status": "not-installed",
        "reason": "no pre-commit or commit-msg hook found",
        "path": directory,
    }


def find_task(repo_rig_dir, explicit):
    """Return the task file and an explicit resolution state."""
    if explicit:
        path = os.path.abspath(explicit)
        if not os.path.isfile(path):
            return {"path": path, "state": "unreadable",
                    "reason": f"task file does not exist: {explicit}", "count": 1}
        return {"path": path, "state": "explicit", "reason": "", "count": 1}
    active = os.path.join(repo_rig_dir, "tasks", "active")
    try:
        names = sorted(
            name for name in os.listdir(active)
            if name.endswith(".md") and name != ".gitkeep"
        )
    except OSError:
        return {"path": "", "state": "none", "reason": "no active task directory", "count": 0}
    if not names:
        return {"path": "", "state": "none", "reason": "no active task file", "count": 0}
    if len(names) > 1:
        return {
            "path": "",
            "state": "ambiguous",
            "reason": f"{len(names)} active task files; pass --task to assert one",
            "count": len(names),
        }
    return {"path": os.path.join(active, names[0]), "state": "single", "reason": "", "count": 1}


def looks_like_path(repo, token):
    """Distinguish a declared path from a backticked prose description."""
    value = token.strip()
    if not value or value.startswith("[") or "\n" in value:
        return False
    if os.path.exists(os.path.join(repo, value)):
        return True
    if any(character in value for character in "*?["):
        return True
    if value.startswith("-"):
        return False
    # A real filename wins over the description heuristic: `docs/Q3 - report.md`
    # and `Release - Notes.md` are paths even though they contain a separator.
    if re.search(r"\.[A-Za-z0-9]{1,10}$", os.path.basename(value)):
        return True
    if " — " in value or " – " in value or " - " in value or "  " in value or "\t" in value:
        return False
    if "/" in value:
        return True
    return False


def read_task(resolution, repo):
    path = resolution["path"]
    text = ""
    if path and os.path.isfile(path):
        try:
            with open(path, encoding="utf-8") as fh:
                text = fh.read()
        except OSError as exc:
            return {
                "path": path,
                "scope": [],
                "testing_required": "",
                "override": "",
                "error": f"cannot read task file: {exc}",
            }

    def section(title):
        match = re.search(r"^##\s+" + re.escape(title) + r"\s*$", text, re.M)
        if not match:
            return ""
        rest = text[match.end():]
        stop = re.search(r"^##\s+", rest, re.M)
        return rest[: stop.start()] if stop else rest

    scope = []
    for token in re.findall(r"`([^`]+)`", section("Files likely affected")):
        # Prefer the whole token: a real filename may contain " - ". Fall back
        # to the part before a spaced separator when the token is prose such as
        # `src/a.py — the only declared file`.
        raw = token.strip()
        candidates = [raw]
        parts = re.split(r"\s+[—–-]\s+", raw, maxsplit=1)
        if len(parts) > 1:
            candidates.append(parts[0].strip())
        for candidate in candidates:
            if looks_like_path(repo, candidate):
                scope.append(candidate)
                break

    testing = section("Testing")
    match = re.search(r"\*\*Required\*\*:\s*`?(yes|no|optional)`?", testing, re.I)
    required = match.group(1).lower() if match else ""

    override = ""
    match = re.search(r"\*\*Approved scope changes\*\*:\s*(.+)", text)
    if match:
        value = match.group(1).strip().strip("`").strip()
        if value and value.lower() not in ("none", "n/a"):
            override = value

    return {
        "path": path,
        "scope": scope,
        "testing_required": required,
        "override": override,
        "error": "",
    }


def match_scope(path, declared):
    for pattern in declared:
        p = pattern.strip()
        if p.startswith("./"):
            p = p[2:]
        if not p:
            continue
        if p.endswith("/"):
            if path.startswith(p):
                return True
            continue
        if p.endswith("/**"):
            prefix = p[:-3].rstrip("/")
            if path == prefix or path.startswith(prefix + "/"):
                return True
        if fnmatch.fnmatch(path, p):
            return True
        if not any(character in p for character in "*?["):
            # A declared directory or file path matches its descendants, with or
            # without a trailing slash.
            if path.startswith(p.rstrip("/") + "/"):
                return True
        if "/" not in p and fnmatch.fnmatch(os.path.basename(path), p):
            return True
    return False


def is_security_sensitive(path):
    return any(fnmatch.fnmatch(path, pattern) for pattern in SECURITY_PATTERNS)


def render_block(result):
    diff = result["diff"]
    scope = result["scope"]
    if scope["state"] == "ambiguous":
        scope_line = "NOT ASSERTED - " + scope["reason"]
    elif scope["state"] == "unreadable":
        scope_line = "NOT ASSERTED - " + scope["reason"]
    elif not scope["declared"]:
        scope_line = "not asserted (task file names no files; advisory only)"
    elif scope["out_of_scope"]:
        listed = ", ".join(scope["out_of_scope"][:5])
        if len(scope["out_of_scope"]) > 5:
            listed += f" and {len(scope['out_of_scope']) - 5} more"
        scope_line = "OUT OF SCOPE: " + listed
        if scope["override"]:
            scope_line += f" (override: {scope['override']})"
    else:
        scope_line = f"in scope ({len(scope['declared'])} declared path/pattern(s))"

    budget = result["review_budget"]
    if budget["oversized"]:
        budget_line = (
            f"OVERSIZED: {diff['files']} files / {budget['changed_lines']} lines "
            f"(limits {budget['max_files']} / {budget['max_lines']}) - split or justify"
        )
    else:
        budget_line = (
            f"within budget ({diff['files']} files / {budget['changed_lines']} lines; "
            f"limits {budget['max_files']} / {budget['max_lines']})"
        )

    hooks = result["hooks"]
    if hooks["status"] == "healthy":
        hooks_line = "healthy"
    elif hooks["status"] == "declared-bypass":
        hooks_line = "DECLARED BYPASS - " + hooks.get("override", hooks["reason"])
    elif hooks["status"] == "bypassed":
        hooks_line = "BYPASSED - " + hooks["reason"]
    else:
        hooks_line = "not detected - " + hooks["reason"]

    check_rows = []
    for check in result["checks"]:
        if check["status"] == "ran":
            verdict = "PASS" if check["exit_code"] == 0 else "FAIL"
            row = f"  - {check['name']}: {verdict} (exit {check['exit_code']}, {check['duration_seconds']}s)"
            if check["command"]:
                row += f" - `{check['command']}`"
        elif check["status"] == "skipped":
            row = f"  - {check['name']}: SKIPPED - {check['reason']}"
        else:
            row = f"  - {check['name']}: not configured"
        if check.get("required") and check["status"] != "ran":
            row += " [required]"
        check_rows.append(row)

    if result["verified"]:
        verified_line = "yes"
    else:
        verified_line = "NO - " + "; ".join(result["blocked_reasons"])

    if diff["base_error"]:
        base_label = "unresolved: " + diff["base_requested"]
    elif diff["base"]:
        base_label = f"{diff['base_requested']} (merge base {diff['base'][:12]})"
    else:
        base_label = "HEAD"
    commit = result["commit"]
    dirty_label = "dirty" if commit["dirty"] else "clean"
    return "\n".join([
        f"Verification evidence - {result['branch']} @ {result['head'][:12]}"
        f" (tree {commit['tree'][:12]}, working tree {dirty_label})",
        f"- Change set: {diff['files']} files, +{diff['added']}/-{diff['deleted']} vs {base_label}"
        f" ({diff['untracked']} untracked, {diff['binary']} binary)",
        f"- Risk tier: {result['risk_tier']} - {result['risk_reason']}",
        f"- Review budget: {budget_line}",
        f"- Hooks: {hooks_line}",
        "- Checks:",
        *check_rows,
        f"- Scope: {scope_line}",
        f"- Verified: {verified_line}",
    ])


def main(argv):
    parser = argparse.ArgumentParser(
        prog="rig-verify-core",
        description="Generate deterministic verification evidence for a change set.",
    )
    parser.add_argument("--repo", default="")
    parser.add_argument("--rig-dir", default="")
    parser.add_argument("--base", default="")
    parser.add_argument("--task", default="")
    parser.add_argument("--check", action="append", default=[], metavar="NAME=COMMAND")
    parser.add_argument("--skip", action="append", default=[], metavar="NAME=REASON")
    parser.add_argument("--scope-override", default="")
    parser.add_argument("--hooks-override", default="")
    parser.add_argument("--max-files", type=int, default=DEFAULT_MAX_FILES)
    parser.add_argument("--max-lines", type=int, default=DEFAULT_MAX_LINES)
    parser.add_argument("--timeout", type=float, default=None)
    parser.add_argument("--out", default="")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--no-write", action="store_true")
    args = parser.parse_args(argv)

    if args.repo:
        repo = os.path.abspath(args.repo)
    else:
        rc, toplevel = git(os.getcwd(), "rev-parse", "--show-toplevel")
        repo = toplevel if rc == 0 and toplevel else os.getcwd()
    if git(repo, "rev-parse", "--git-dir")[0] != 0:
        print("[rig-verify] not a git repository: " + repo, file=sys.stderr)
        return 2

    rig_dir = resolve_rig_dir(repo, args.rig_dir)

    # Resolve the artifact paths before the diff so the evidence never counts
    # itself as changed, and an --out inside the repo cannot pollute run two.
    out = args.out or os.path.join(rig_dir, "memory", "verification-evidence.json")
    markdown_out = os.path.splitext(out)[0] + ".md"
    exclude_paths = {
        relative for relative in (repo_relative(repo, out), repo_relative(repo, markdown_out))
        if relative
    }

    try:
        configured_base = args.base or read_config(repo, "base-branch") or "main"
        configured = {
            "tests": read_config(repo, "test-command"),
            "lint": read_config(repo, "lint-command"),
        }
    except ConfigError as exc:
        print(f"[rig-verify] invalid configuration: {exc}", file=sys.stderr)
        return 2

    resolution = find_task(rig_dir, args.task)
    if resolution["state"] == "unreadable":
        print(f"[rig-verify] {resolution['reason']}", file=sys.stderr)
        return 2
    task = read_task(resolution, repo)

    merge_base, base_error = resolve_base(repo, configured_base)
    diff = change_set(repo, merge_base, exclude_paths)

    checks_spec = {}
    for key, command in configured.items():
        if command:
            checks_spec[key] = command
    for entry in args.check:
        if "=" not in entry:
            print(f"[rig-verify] --check expects NAME=COMMAND, got: {entry}", file=sys.stderr)
            return 2
        name, command = entry.split("=", 1)
        checks_spec[name.strip()] = command

    skip_reasons = {}
    for entry in args.skip:
        if "=" not in entry:
            print(f"[rig-verify] --skip expects NAME=REASON, got: {entry}", file=sys.stderr)
            return 2
        name, reason = entry.split("=", 1)
        skip_reasons[name.strip()] = reason.strip() or "no reason recorded"

    # Requiredness follows the task grammar that /rig-ship uses: `no` and
    # `optional` do not block. A configured command, or an explicit --check
    # override, is otherwise required so the documented focused run is never
    # silently advisory.
    optional_tests = task["testing_required"] in ("no", "optional")
    required_names = set()
    if "lint" in checks_spec:
        required_names.add("lint")
    if "tests" in checks_spec and not optional_tests:
        required_names.add("tests")

    checks = []
    blocked = []
    if base_error:
        blocked.append(base_error)
    for name in sorted(set(checks_spec) | set(skip_reasons)):
        command = checks_spec.get(name, "")
        required = name in required_names
        if name in skip_reasons:
            checks.append({
                "name": name,
                "command": command,
                "configured": bool(command),
                "required": required,
                "status": "skipped",
                "exit_code": None,
                "duration_seconds": 0,
                "reason": skip_reasons[name],
                "output_lines": 0,
            })
            if required:
                blocked.append(f"required check skipped: {name} ({skip_reasons[name]})")
            continue
        exit_code, output, seconds = run(command, repo, args.timeout)
        checks.append({
            "name": name,
            "command": command,
            "configured": bool(configured.get(name)),
            "required": required,
            "status": "ran",
            "exit_code": exit_code,
            "duration_seconds": round(seconds, 2),
            "reason": "",
            # The artifact is local runtime state that may leave the machine;
            # keep a count, never the output. A check can print secrets.
            "output_lines": len(output.splitlines()),
        })
        if required and exit_code != 0:
            blocked.append(f"required check failed: {name} (exit {exit_code})")

    hooks = hook_health(repo)
    if hooks["status"] == "bypassed":
        if args.hooks_override.strip():
            hooks = {
                "status": "declared-bypass",
                "reason": hooks["reason"],
                "path": hooks["path"],
                "override": args.hooks_override.strip(),
            }
        else:
            blocked.append("git hooks bypassed: " + hooks["reason"])

    scope_paths = [
        path for path in diff["paths"]
        if not path.startswith(SCOPE_EXEMPT_PREFIXES) and path not in exclude_paths
    ]
    override = args.scope_override.strip() or task["override"]
    out_of_scope = []
    if resolution["state"] == "ambiguous":
        blocked.append("task scope ambiguous: " + resolution["reason"])
    elif task["error"]:
        blocked.append(task["error"])
    elif task["scope"]:
        out_of_scope = [path for path in scope_paths if not match_scope(path, task["scope"])]
        if out_of_scope and not override:
            blocked.append(
                "out of declared scope: " + ", ".join(out_of_scope[:5])
                + (f" and {len(out_of_scope) - 5} more" if len(out_of_scope) > 5 else "")
            )

    changed_lines = diff["added"] + diff["deleted"]
    oversized = len(diff["paths"]) > args.max_files or changed_lines > args.max_lines

    security_hits = [path for path in diff["paths"] if is_security_sensitive(path)]
    if security_hits:
        risk_tier = "high"
        risk_reason = "security-sensitive path(s): " + ", ".join(security_hits[:3])
        if len(security_hits) > 3:
            risk_reason += f" and {len(security_hits) - 3} more"
    elif oversized:
        risk_tier = "medium"
        risk_reason = "oversized change set"
    else:
        risk_tier = "low"
        risk_reason = "no security-sensitive path and within review budget"

    rc, branch = git(repo, "branch", "--show-current")
    rc, head = git(repo, "rev-parse", "HEAD")
    rc, tree = git(repo, "rev-parse", "HEAD^{tree}")
    rc, status = git(repo, "status", "--porcelain")
    result = {
        "schema_version": SCHEMA_VERSION,
        "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "repo": repo,
        "branch": branch or "(detached HEAD)",
        "head": head,
        "commit": {
            "head": head,
            "tree": tree,
            "dirty": bool(status.strip()),
        },
        "diff": {
            "base": merge_base,
            "base_requested": configured_base,
            "base_error": base_error,
            "files": len(diff["paths"]),
            "added": diff["added"],
            "deleted": diff["deleted"],
            "untracked": diff["untracked"],
            "binary": diff["binary"],
            "paths": diff["paths"],
        },
        "risk_tier": risk_tier,
        "risk_reason": risk_reason,
        "security_paths": security_hits,
        "review_budget": {
            "oversized": oversized,
            "max_files": args.max_files,
            "max_lines": args.max_lines,
            "changed_lines": changed_lines,
        },
        "hooks": hooks,
        "checks": checks,
        "scope": {
            "task": task["path"],
            "state": resolution["state"],
            "reason": resolution["reason"],
            "declared": task["scope"],
            "out_of_scope": out_of_scope,
            "override": override,
        },
        "verified": not blocked,
        "blocked_reasons": blocked,
    }
    result["block"] = render_block(result)

    if not args.no_write:
        try:
            directory = os.path.dirname(out)
            if directory:
                os.makedirs(directory, exist_ok=True)
            with open(out, "w", encoding="utf-8") as fh:
                json.dump(result, fh, indent=2, sort_keys=True)
                fh.write("\n")
            with open(markdown_out, "w", encoding="utf-8") as fh:
                fh.write(result["block"] + "\n")
        except OSError as exc:
            print(f"[rig-verify] cannot write evidence artifact: {exc}", file=sys.stderr)
            return 2

    if args.json:
        print(json.dumps(result, indent=2, sort_keys=True))
    else:
        print(result["block"])
    return 0 if result["verified"] else 3


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
VERIFY_CORE_PY
}
# rig-verify-core:end
```

Run it:

```bash
rig_verify_evidence --repo "$REPO" --rig-dir "$RIG_DIR"
```

`--repo` defaults to the worktree root, so running from a subdirectory still
finds `CLAUDE.md` and resolves a relative `core.hooksPath` against the root.

The core writes `$RIG_DIR/memory/verification-evidence.json` and a matching
`.md` block by default. Both are gitignored runtime state. The artifact records
command names, exit codes, durations, and output line counts — never the command
output itself, which may contain secrets. Use `--out <path>` to write elsewhere,
`--no-write` to print without writing, and `--json` to print the JSON artifact
instead of the block.

---

## Step 3 — Act on the result

Exit codes:

- **0 — verified.** Show the block. Continue to attach it.
- **3 — not verified.** Show the block and stop. Fix the failing or skipped
  check, restore the hooks, or obtain an explicit scope approval before
  re-running. Do not soften the block into a passing summary. If the only
  override is task-file text, report it as self-authored rather than user
  approval.
- **2 — bad input.** Fix the invocation (unknown flag, malformed
  `NAME=COMMAND`, not a git repository, missing `--task` file) and re-run.

Never hand-edit the artifact or the block to change its verdict. Re-run the
command after fixing the cause. A base that does not resolve, an ambiguous task
scope, and an unreadable active task file all exit 3; a missing explicit
`--task` path is bad input and exits 2. None is a clean pass.

---

## Step 4 — Attach the evidence

Paste the block verbatim into the pull request's `## Verification evidence`
section. In `/rig-ship`, reuse the same block in the commit-gate evidence
block. If the head moves after the run, re-run `/rig-verify`; a block for an
older commit is stale.

Provider impact: Claude Code, Codex, and OpenCode all run this command as
prose-driven instructions. `/rig-ship` enforces the gate wherever the ship
workflow runs; git-hook bypass detection reads `core.hooksPath` and the hooks
directory, so it does not depend on which provider created the commit. Hook
enforcement itself is Claude Code-native; on Codex and OpenCode the command
still refuses a bypassed or unverified change set, but it cannot prevent one
from being committed outside the workflow.

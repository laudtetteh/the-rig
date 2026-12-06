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
/rig-verify --json
```

---

## Verification invariants

These are not optional style points. Evidence that breaks one of them is not
evidence and must not be attached to a pull request.

1. **The change set comes from git, never from the transcript.** Use
   `git diff` against the configured base plus untracked files. Do not describe
   what you remember changing; report what the tree actually changed.
2. **Only real command results are recorded.** A check is `PASS` only when the
   command exited 0 in this run. Never write an exit code you did not observe,
   and never mark a check `PASS` because it passed earlier.
3. **`Verified: yes` requires all three:** git hooks are not bypassed, every
   required check ran and passed, and the change set is inside the task's
   declared scope or carries an explicit logged override. Any one failure makes
   the result `Verified: NO` with exit code 3. Bypass detection is
   configuration-level (`core.hooksPath` and the effective hooks directory); it
   cannot prove a past commit did not use `--no-verify`.
4. **Skipped is not passed.** Every skipped check is recorded with the reason it
   did not run. A skipped required check refuses verification.
5. **Never run the project's full local suite.** When `test-command:` names the
   complete suite, pass the focused files for this surface with
   `--check "tests=<focused command>"` and record the rest as skipped with the
   reason. CI owns the complete suite.

---

## Step 1 — Resolve the repository and Rig directory

```bash
REPO=$(git rev-parse --show-toplevel)
TASK_INVENTORY_JSON=$("$REPO/bin/rig" task inventory --json) || {
  printf '%s\n' "$TASK_INVENTORY_JSON" >&2
  exit 1
}
RIG_DIR=$(printf '%s' "$TASK_INVENTORY_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["rig_dir"])')
```

Read `test-command:` and `lint-command:` from `CLAUDE.md` through
`bin/rig-config` (`python3 bin/rig-config get CLAUDE.md test-command --allow-args`).
Absent values are not failures; the evidence records them as not configured.

Read the active task file if there is exactly one under
`$RIG_DIR/tasks/active/` (ignore `.gitkeep`). Its `## Files likely affected`
section defines declared scope, `## Testing` sets whether tests are required,
and `**Approved scope changes**` under `## Work checkpoint` supplies a standing
override. Never invent a declared scope from the task's prose.

The core diffs against the local `base-branch:` value by default. When the local
base is stale and only the fetched ref is current, pass
`--base "$REMOTE/$BASE"`; the evidence then names that ref as its base. If no
base ref resolves, the core falls back to `HEAD` and reports it, which covers
uncommitted work only.

---

## Step 2 — Run the evidence core

Load the function and run it with the flags for this change set. Add
`--task` when more than one task is active, `--check NAME=COMMAND` to override a
configured command with the focused form, `--skip NAME=REASON` for a check that
cannot run, and `--scope-override REASON` only after the user has explicitly
approved the extra paths.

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
import subprocess
import sys
import time
from datetime import datetime, timezone

SCHEMA_VERSION = 1
DEFAULT_MAX_FILES = 20
DEFAULT_MAX_LINES = 600
OUTPUT_TAIL_LINES = 30

# Paths whose change routes the review to the stricter tier. Keep this list
# explicit and local: guessing by keyword would produce silent false negatives.
SECURITY_PATTERNS = [
    ".husky/*",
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
    "templates/project/bin/*",
    "templates/project/.claude/settings.json",
    "templates/project/.claude/hooks/*",
    "templates/project/.codex/hooks/*",
    "templates/project/.rig/rules/*",
    "templates/project/.rig/processes/*",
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
    """Run one git command and return (returncode, stdout with no trailing newline)."""
    try:
        proc = subprocess.run(
            ["git", "-C", repo, *args],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            errors="replace",
        )
        return proc.returncode, (proc.stdout or "").rstrip("\n")
    except OSError:
        return 127, ""


def read_config(repo, key):
    """Read one uncommented CLAUDE.md key without trusting the transcript."""
    path = os.path.join(repo, "CLAUDE.md")
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                match = re.match(r"^" + re.escape(key) + r":[ \t]*(.*)$", line.rstrip("\n"))
                if match:
                    value = match.group(1).split(" #", 1)[0].strip()
                    return value
    except OSError:
        return ""
    return ""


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


def change_set(repo, base):
    """Return (paths, added, deleted, untracked_count, base_used) from git."""
    base_used = ""
    if base:
        rc, _ = git(repo, "rev-parse", "--verify", "--quiet", base + "^{commit}")
        if rc == 0:
            base_used = base
    paths = set()
    added = 0
    deleted = 0

    def collect(diff_args):
        nonlocal added, deleted
        rc, names = git(repo, "diff", "--name-only", *diff_args)
        if rc == 0:
            paths.update(line for line in names.splitlines() if line)
        rc, numstat = git(repo, "diff", "--numstat", *diff_args)
        if rc == 0:
            for line in numstat.splitlines():
                parts = line.split("\t")
                if len(parts) != 3:
                    continue
                plus, minus = parts[0], parts[1]
                added += int(plus) if plus.isdigit() else 0
                deleted += int(minus) if minus.isdigit() else 0

    if base_used:
        # Two-dot diff: working tree against the merge base target, so committed,
        # staged, and unstaged work are all included exactly once.
        collect([base_used])
    else:
        collect(["HEAD"])

    rc, untracked = git(repo, "ls-files", "--others", "--exclude-standard")
    untracked_paths = [line for line in untracked.splitlines() if line] if rc == 0 else []
    artifact_names = {"verification-evidence.json", "verification-evidence.md"}
    for rel in untracked_paths:
        # The evidence artifact itself is not part of the change under review.
        if rel.startswith(".rig/memory/") and os.path.basename(rel) in artifact_names:
            continue
        paths.add(rel)
        full = os.path.join(repo, rel)
        try:
            with open(full, "rb") as fh:
                added += sum(1 for _ in fh)
        except OSError:
            pass
    return sorted(paths), added, deleted, len(untracked_paths), base_used


def hook_health(repo, base_repo):
    """Classify git hooks as healthy, not-installed, or bypassed.

    Bypassed is a refusal condition. Not-installed is recorded but does not by
    itself block verification: a project may legitimately run without Rig hooks.
    """
    rc, configured = git(repo, "config", "--get", "core.hooksPath")
    configured_set = rc == 0
    value = configured.strip()
    husky = os.path.isdir(os.path.join(base_repo, ".husky"))

    if configured_set and (value == "" or value == "/dev/null"):
        return {
            "status": "bypassed",
            "reason": "core.hooksPath disables git hooks",
            "path": value,
        }

    if configured_set:
        directory = value if os.path.isabs(value) else os.path.join(base_repo, value)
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

    if husky:
        return {
            "status": "not-installed",
            "reason": "hook scripts present but core.hooksPath is not set",
            "path": "husky",
        }

    rc, hooks_path = git(repo, "rev-parse", "--git-path", "hooks")
    directory = hooks_path if os.path.isabs(hooks_path) else os.path.join(base_repo, hooks_path)
    if rc == 0 and (os.path.exists(os.path.join(directory, "pre-commit"))
                    or os.path.exists(os.path.join(directory, "commit-msg"))):
        return {"status": "healthy", "reason": "default hooks directory populated", "path": directory}
    return {
        "status": "not-installed",
        "reason": "no pre-commit or commit-msg hook found",
        "path": directory,
    }


def find_task(repo_rig_dir, explicit):
    if explicit:
        return os.path.abspath(explicit)
    active = os.path.join(repo_rig_dir, "tasks", "active")
    try:
        names = sorted(
            name for name in os.listdir(active)
            if name.endswith(".md") and name != ".gitkeep"
        )
    except OSError:
        return ""
    if len(names) == 1:
        return os.path.join(active, names[0])
    return ""


def read_task(path):
    if not path or not os.path.isfile(path):
        return {"path": "", "text": "", "scope": [], "testing_required": "", "override": ""}
    with open(path, encoding="utf-8") as fh:
        text = fh.read()

    def section(title):
        match = re.search(r"^##\s+" + re.escape(title) + r"\s*$", text, re.M)
        if not match:
            return ""
        rest = text[match.end():]
        stop = re.search(r"^##\s+", rest, re.M)
        return rest[: stop.start()] if stop else rest

    scope = []
    for token in re.findall(r"`([^`]+)`", section("Files likely affected")):
        token = token.strip()
        if not token or " " in token or token.startswith("["):
            continue
        scope.append(token)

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
        "text": text,
        "scope": scope,
        "testing_required": required,
        "override": override,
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
            if path.startswith(prefix + "/"):
                return True
        if fnmatch.fnmatch(path, p):
            return True
        if "/" not in p and fnmatch.fnmatch(os.path.basename(path), p):
            return True
        if "/" not in p and path.startswith(p + "/"):
            return True
    return False


def is_security_sensitive(path):
    return any(fnmatch.fnmatch(path, pattern) for pattern in SECURITY_PATTERNS)


def tail(text, lines=OUTPUT_TAIL_LINES):
    rows = text.strip("\n").splitlines()
    return "\n".join(rows[-lines:])


def render_block(result):
    diff = result["diff"]
    scope = result["scope"]
    if not scope["declared"]:
        scope_line = "undeclared (task file names no files; advisory only)"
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

    return "\n".join([
        f"Verification evidence - {result['branch']} @ {result['head'][:12]}",
        f"- Change set: {diff['files']} files, +{diff['added']}/-{diff['deleted']} vs {diff['base'] or 'HEAD'}"
        f" ({diff['untracked']} untracked)",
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
    parser.add_argument("--repo", default=os.getcwd())
    parser.add_argument("--rig-dir", default="")
    parser.add_argument("--base", default="")
    parser.add_argument("--task", default="")
    parser.add_argument("--check", action="append", default=[], metavar="NAME=COMMAND")
    parser.add_argument("--skip", action="append", default=[], metavar="NAME=REASON")
    parser.add_argument("--scope-override", default="")
    parser.add_argument("--max-files", type=int, default=DEFAULT_MAX_FILES)
    parser.add_argument("--max-lines", type=int, default=DEFAULT_MAX_LINES)
    parser.add_argument("--timeout", type=float, default=None)
    parser.add_argument("--out", default="")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--no-write", action="store_true")
    args = parser.parse_args(argv)

    repo = os.path.abspath(args.repo)
    if not os.path.isdir(os.path.join(repo, ".git")) and git(repo, "rev-parse", "--git-dir")[0] != 0:
        print("[rig-verify] not a git repository: " + repo, file=sys.stderr)
        return 2

    rig_dir = resolve_rig_dir(repo, args.rig_dir)
    base = args.base or read_config(repo, "base-branch") or "main"
    task = read_task(find_task(rig_dir, args.task))

    paths, added, deleted, untracked_count, base_used = change_set(repo, base)
    artifact_names = {"verification-evidence.json", "verification-evidence.md"}
    paths = [
        path for path in paths
        if not (path.startswith(".rig/memory/") and os.path.basename(path) in artifact_names)
    ]

    # Checks: configured values, then explicit overrides.
    configured = {
        "tests": read_config(repo, "test-command"),
        "lint": read_config(repo, "lint-command"),
    }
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

    # Requiredness: lint is required when configured. Tests are required when
    # the task says so; a task that is silent makes a configured test command
    # required, because "configured but unrun" is the failure this gate exists
    # to catch.
    required_names = set()
    if configured.get("lint"):
        required_names.add("lint")
    if configured.get("tests") and task["testing_required"] != "no":
        required_names.add("tests")

    checks = []
    blocked = []
    for name in sorted(checks_spec):
        command = checks_spec[name]
        required = name in required_names
        if name in skip_reasons:
            checks.append({
                "name": name,
                "command": command,
                "required": required,
                "status": "skipped",
                "exit_code": None,
                "duration_seconds": 0,
                "reason": skip_reasons[name],
                "output_tail": "",
            })
            if required:
                blocked.append(f"required check skipped: {name} ({skip_reasons[name]})")
            continue
        exit_code, output, seconds = run(command, repo, args.timeout)
        checks.append({
            "name": name,
            "command": command,
            "required": required,
            "status": "ran",
            "exit_code": exit_code,
            "duration_seconds": round(seconds, 2),
            "reason": "",
            "output_tail": tail(output),
        })
        if required and exit_code != 0:
            blocked.append(f"required check failed: {name} (exit {exit_code})")

    hooks = hook_health(repo, repo)
    if hooks["status"] == "bypassed":
        blocked.append("git hooks bypassed: " + hooks["reason"])

    # Scope assertion. Runtime state and the evidence artifact are exempt.
    scope_paths = [
        path for path in paths
        if not path.startswith(SCOPE_EXEMPT_PREFIXES)
        and os.path.basename(path) not in artifact_names
    ]
    override = args.scope_override.strip() or task["override"]
    out_of_scope = []
    if task["scope"]:
        out_of_scope = [path for path in scope_paths if not match_scope(path, task["scope"])]
    if out_of_scope and not override:
        blocked.append(
            "out of declared scope: " + ", ".join(out_of_scope[:5])
            + (f" and {len(out_of_scope) - 5} more" if len(out_of_scope) > 5 else "")
        )

    changed_lines = added + deleted
    oversized = len(paths) > args.max_files or changed_lines > args.max_lines

    security_hits = [path for path in paths if is_security_sensitive(path)]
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
    result = {
        "schema_version": SCHEMA_VERSION,
        "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "repo": repo,
        "branch": branch or "(detached HEAD)",
        "head": head,
        "diff": {
            "base": base_used,
            "files": len(paths),
            "added": added,
            "deleted": deleted,
            "untracked": untracked_count,
            "paths": paths,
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
            "declared": task["scope"],
            "out_of_scope": out_of_scope,
            "override": override,
        },
        "verified": not blocked,
        "blocked_reasons": blocked,
    }
    result["block"] = render_block(result)

    if not args.no_write:
        out = args.out or os.path.join(rig_dir, "memory", "verification-evidence.json")
        try:
            directory = os.path.dirname(out)
            if directory:
                os.makedirs(directory, exist_ok=True)
            with open(out, "w", encoding="utf-8") as fh:
                json.dump(result, fh, indent=2, sort_keys=True)
                fh.write("\n")
            with open(os.path.splitext(out)[0] + ".md", "w", encoding="utf-8") as fh:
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

The core writes `$RIG_DIR/memory/verification-evidence.json` and a matching
`.md` block by default. Use `--out <path>` to write elsewhere, `--no-write` to
print without writing, and `--json` to print the JSON artifact instead of the
block.

---

## Step 3 — Act on the result

Exit codes:

- **0 — verified.** Show the block. Continue to attach it.
- **3 — not verified.** Show the block and stop. Fix the failing or skipped
  check, restore the hooks, or obtain an explicit scope approval before
  re-running. Do not soften the block into a passing summary.
- **2 — bad input.** Fix the invocation (unknown flag, malformed
  `NAME=COMMAND`, not a git repository) and re-run.

Never hand-edit the artifact or the block to change its verdict. Re-run the
command after fixing the cause.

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

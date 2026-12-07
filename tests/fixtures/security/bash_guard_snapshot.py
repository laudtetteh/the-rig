#!/usr/bin/env python3
"""Classify the shipped Bash lines through both protected-path surfaces.

The point of this fixture is regression detection, not a second implementation
of the guard:

  * `--check` (default) enumerates every executable Bash line in the shipped
    command and process files that names a protected path, runs each line
    through the real Claude PreToolUse hook and through the OpenCode guard core,
    and compares the two verdicts with the committed snapshot. A new or changed
    line that is refused without a deliberate snapshot update fails, and the
    failure names the file, line number, and command.
  * `--cases` runs tests/fixtures/security/bash-guard-cases.json through both
    surfaces. The table is shared so the two implementations cannot drift.
  * `--update` regenerates the snapshot from the current tree.

Usage:
    python3 tests/fixtures/security/bash_guard_snapshot.py --check
    python3 tests/fixtures/security/bash_guard_snapshot.py --cases
    python3 tests/fixtures/security/bash_guard_snapshot.py --update
"""
import argparse
import concurrent.futures
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
HOOK = os.path.join(REPO_ROOT, "templates/project/.claude/hooks/pre-tool.sh")
CORE = os.path.join(REPO_ROOT, "templates/project/.opencode/rig-guard/core.mjs")
CASES = os.path.join(HERE, "bash-guard-cases.json")
SNAPSHOT = os.path.join(HERE, "bash-guard-snapshot.json")
NODE_HARNESS = os.path.join(HERE, "opencode-bash-verdicts.mjs")

SHELL_FENCE = re.compile(r"^\s*```(?:bash|sh|shell|zsh)\b", re.I)
FENCE = re.compile(r"^\s*```")
CRITICAL = (
    ".claude/hooks/", ".claude/settings.json", ".claude/settings.local.json",
    ".mcp.json", "AGENTS.md", "GEMINI.md", ".github/workflows/",
    ".codex/hooks.json", ".codex/hooks/", ".codex/config.toml",
    ".cursor/hooks/", ".cursor/hooks.json", ".cursor/mcp.json",
    ".cursor/permissions.json", "opencode.json", "opencode.jsonc",
    ".opencode/rig-guard/", ".opencode/plugins/rig-guard.ts",
    ".opencode/plugins/rig-session.ts", ".opencode/plugins/rig-lifecycle.ts",
    ".opencode/plugins/rig-observer.ts", ".gitleaks.toml", ".husky/",
    "CLAUDE.md", ".rigpath",
)
CRITICAL_RIG = ("rules/", "processes/", "contextual-tips.sh")
UNIQUE = (".mcp.json", "CLAUDE.md", "AGENTS.md", "GEMINI.md", "opencode.json",
          "opencode.jsonc", "protected-paths.txt", "contextual-tips.sh",
          "pre-tool.sh", "pre-commit", "commit-msg", ".rigpath",
          ".gitleaks.toml", "rig-guard.ts", "rig-session.ts",
          "rig-lifecycle.ts", "rig-observer.ts")
PROJECT = "/__rig_project__"
RIG_DIR = PROJECT + "/.rig"


def policy_entries(root):
    entries = []
    policy = os.path.join(root, "templates/project/.rig/rules/protected-paths.txt")
    with open(policy, encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("[REPO]/"):
                entries.append(os.path.join(PROJECT, line[len("[REPO]/"):]))
            elif line.startswith("[RIG_DIR]/"):
                entries.append(os.path.join(RIG_DIR, line[len("[RIG_DIR]/"):]))
    for rel in CRITICAL:
        entries.append(os.path.join(PROJECT, rel))
    for rel in CRITICAL_RIG:
        entries.append(os.path.join(RIG_DIR, rel))
    return entries


def protected_forms(root):
    forms = []
    for clean in policy_entries(root):
        clean = os.path.normpath(clean)
        if clean == os.path.join(PROJECT, ".git"):
            continue
        forms.append(clean)
        relative = os.path.relpath(clean, PROJECT)
        if relative != ".." and not relative.startswith(".." + os.sep):
            forms.extend((relative, "$REPO/" + relative, "${REPO}/" + relative))
        rig_relative = os.path.relpath(clean, RIG_DIR)
        if rig_relative != ".." and not rig_relative.startswith(".." + os.sep):
            forms.extend(("$RIG_DIR/" + rig_relative, "${RIG_DIR}/" + rig_relative))
        base = os.path.basename(clean)
        if base in UNIQUE:
            forms.append(base)
    return sorted(set(form for form in forms if form))


def names_protected(command, forms):
    normalized = re.sub(r"[\x27\"\\]", "", command)
    return any(form in normalized for form in forms)


def shell_fences(root):
    # Whole fenced blocks, not lines: an agent runs the block, so the block is
    # the unit whose verdict must be reviewed and pinned.
    paths = sorted(glob.glob(os.path.join(root, "templates/project/.claude/commands/*.md"))
                   + glob.glob(os.path.join(root, "templates/project/.rig/processes/*.md")))
    for path in paths:
        inside = False
        start = 0
        body = []
        with open(path, encoding="utf-8") as handle:
            for number, raw in enumerate(handle, 1):
                line = raw.rstrip("\n")
                if not inside:
                    if SHELL_FENCE.match(line):
                        inside = True
                        start = number
                        body = []
                    continue
                if FENCE.match(line):
                    inside = False
                    text = "\n".join(body).strip("\n")
                    if text.strip():
                        yield path, start, text
                    continue
                body.append(line)
        if inside and body:
            text = "\n".join(body).strip("\n")
            if text.strip():
                yield path, start, text


def protected_fences(root):
    forms = protected_forms(root)
    for path, number, command in shell_fences(root):
        if names_protected(command, forms):
            yield path, number, command


def build_project(hook_path, base, with_policy=True, old_policy=False):
    project = os.path.join(base, "project")
    templates = os.path.join(REPO_ROOT, "templates", "project")
    for rel in (".claude/hooks", "bin", ".rig/rules", ".rig/memory",
                ".rig/processes", ".claude/commands", ".husky", ".github/workflows",
                ".codex/hooks", ".cursor/hooks", ".opencode/plugins"):
        os.makedirs(os.path.join(project, rel), exist_ok=True)
    subprocess.run(["git", "-C", project, "init", "-q"], check=True)
    for key, value in (("user.email", "rig@example.test"), ("user.name", "Rig Snapshot")):
        subprocess.run(["git", "-C", project, "config", key, value], check=True)
    subprocess.run(["git", "-C", project, "commit", "-q", "--allow-empty",
                    "-m", "initial"], check=True)
    shutil.copyfile(hook_path, os.path.join(project, ".claude/hooks/pre-tool.sh"))
    for rel in ("bin/rig-path.py", "bin/rig-config", "bin/rig-tracker-config.py"):
        source = os.path.join(templates, rel)
        if os.path.exists(source):
            shutil.copyfile(source, os.path.join(project, rel))
    shutil.copyfile(os.path.join(templates, ".rig/rules/protected-paths.txt"),
                    os.path.join(project, ".rig/rules/protected-paths.txt"))
    if not with_policy:
        os.remove(os.path.join(project, ".rig/rules/protected-paths.txt"))
    elif old_policy:
        # A policy file written before the newer governance paths existed.
        with open(os.path.join(project, ".rig/rules/protected-paths.txt"), "w",
                  encoding="utf-8") as handle:
            handle.write("[REPO]/.husky/\n[REPO]/CLAUDE.md\n")
    shutil.copyfile(os.path.join(templates, ".rig/contextual-tips.sh"),
                    os.path.join(project, ".rig/contextual-tips.sh"))
    # The commit gate is an independent control with its own tests. The
    # protected-path snapshot isolates the read rule, so the fixture carries
    # the approval sentinel the gate looks for.
    os.makedirs(os.path.join(project, ".rig/memory"), exist_ok=True)
    with open(os.path.join(project, ".rig/memory/.rig-commit-ok"), "w",
              encoding="utf-8") as handle:
        handle.write("snapshot fixture\n")
    with open(os.path.join(project, "CLAUDE.md"), "w", encoding="utf-8") as handle:
        handle.write("base-branch: main\nhousekeeping: direct-push\nissue-tracking: none\n")
    for rel in (".mcp.json", "AGENTS.md", ".claude/settings.json", ".husky/pre-commit",
                ".github/workflows/ci.yml", ".codex/hooks.json", ".codex/hooks/rig-adapter.sh",
                ".cursor/hooks.json", "opencode.json", ".gitleaks.toml",
                ".opencode/plugins/rig-guard.ts", ".claude/commands/rig-task.md",
                ".rig/processes/SHIP_WORKFLOW.md", "notes.txt"):
        full = os.path.join(project, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as handle:
            handle.write("x\n")
    return project


def hook_verdicts(project, commands):
    env = dict(os.environ, RIG_SESSION_LOG=os.devnull)
    hook = os.path.join(project, ".claude/hooks/pre-tool.sh")

    def one(command):
        payload = json.dumps({
            "hook_event_name": "PreToolUse",
            "tool_name": "Bash",
            "tool_input": {"command": command},
            "cwd": project,
        })
        result = subprocess.run(["bash", hook], input=payload.encode(),
                                capture_output=True, cwd=project, env=env)
        if result.returncode == 0:
            return "allow"
        if result.returncode == 2:
            return "deny"
        return "error:" + str(result.returncode)

    # The hook is independent per command and writes only to os.devnull here,
    # so the snapshot can fan out without ordering concerns.
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        return list(pool.map(one, commands))


def opencode_verdicts(project, commands, core_path):
    request = json.dumps({"root": project, "rigDir": os.path.join(project, ".rig"),
                          "commands": commands})
    result = subprocess.run(["node", NODE_HARNESS, core_path], input=request,
                            capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit("OpenCode verdict harness failed:\n" + result.stderr)
    return json.loads(result.stdout)["verdicts"]


def run_cases(hook_path, core_path, only=None, with_policy=True, old_policy=False):
    with open(CASES, encoding="utf-8") as handle:
        cases = json.load(handle)["cases"]
    if only:
        wanted = set(only.split(","))
        cases = [case for case in cases if case["name"] in wanted]
        if not cases:
            raise SystemExit("no shared case matched --only " + only)
    base = tempfile.mkdtemp(prefix="rig-bash-cases.")
    try:
        project = build_project(hook_path, base, with_policy=with_policy,
                                old_policy=old_policy)
        hook_results = []
        opencode_results = []
        for case in cases:
            for relative, content in (case.get("files") or {}).items():
                target = os.path.join(project, relative)
                os.makedirs(os.path.dirname(target), exist_ok=True)
                with open(target, "w", encoding="utf-8") as handle:
                    handle.write(content)
            hook_results.extend(hook_verdicts(project, [case["command"]]))
            opencode_results.extend(opencode_verdicts(project, [case["command"]], core_path))
        opencode = opencode_results
        hook = hook_results
        failures = 0
        for index, case in enumerate(cases):
            expected = "deny" if case["deny"] else "allow"
            for surface, verdict in (("claude", hook[index]), ("opencode", opencode[index])):
                if verdict != expected:
                    failures += 1
                    print("CASE FAIL %s [%s]: expected %s, got %s\n  command: %s"
                          % (case["name"], surface, expected, verdict, case["command"]))
        print("%d/%d shared verdict cases agree" % (len(cases) - failures, len(cases)))
        return 1 if failures else 0
    finally:
        shutil.rmtree(base, ignore_errors=True)


def collect(hook_path, core_path):
    base = tempfile.mkdtemp(prefix="rig-bash-snapshot.")
    try:
        project = build_project(hook_path, base)
        fences = [(os.path.relpath(path, REPO_ROOT), number, command)
                  for path, number, command in protected_fences(REPO_ROOT)]
        commands = [command for _, _, command in fences]
        hooks = hook_verdicts(project, commands)
        opens = opencode_verdicts(project, commands, core_path)
        entries = []
        for (relative, number, command), hook, opencode in zip(fences, hooks, opens):
            entries.append({"path": relative, "line": number, "command": command,
                            "hook": hook, "opencode": opencode})
        return entries
    finally:
        shutil.rmtree(base, ignore_errors=True)


def load_snapshot(snapshot_path=SNAPSHOT):
    if not os.path.exists(snapshot_path):
        return None
    with open(snapshot_path, encoding="utf-8") as handle:
        return json.load(handle)["fences"]


def update(hook_path, core_path, snapshot_path=SNAPSHOT):
    entries = collect(hook_path, core_path)
    differences = [entry for entry in entries if entry["hook"] != entry["opencode"]]
    document = {
        "description": "Verdicts for every shipped Bash fence that names a protected path. Regenerate deliberately with --update after reviewing each entry.",
        "fences": entries,
        "differences": differences,
    }
    with open(snapshot_path, "w", encoding="utf-8") as handle:
        json.dump(document, handle, indent=1, ensure_ascii=False, sort_keys=True)
        handle.write("\n")
    print("wrote %d fences to %s" % (len(entries), os.path.relpath(snapshot_path, REPO_ROOT)))
    if differences:
        print("WARNING: %d fences differ between surfaces:" % len(differences))
        for entry in differences:
            print("  %s:%s hook=%s opencode=%s\n    %s"
                  % (entry["path"], entry["line"], entry["hook"], entry["opencode"],
                     entry["command"]))
    return 0


def check(hook_path, core_path, snapshot_path=SNAPSHOT):
    expected = load_snapshot(snapshot_path)
    if expected is None:
        print("Snapshot is missing. Regenerate with --update after reviewing the verdicts.")
        return 1
    actual = collect(hook_path, core_path)
    by_key = {(entry["path"], entry["line"]): entry for entry in expected}
    actual_by_key = {(entry["path"], entry["line"]): entry for entry in actual}
    failures = 0
    differences = 0
    for key in sorted(set(by_key) | set(actual_by_key)):
        want = by_key.get(key)
        got = actual_by_key.get(key)
        if want == got:
            if got and got["hook"] != got["opencode"]:
                differences += 1
                print("BASH GUARD SNAPSHOT DIFFERENCE\n  %s:%s\n  command: %s\n"
                      "  hook=%s opencode=%s" % (key[0], key[1], got["command"],
                                                got["hook"], got["opencode"]))
            continue
        failures += 1
        print("BASH GUARD SNAPSHOT MISMATCH\n  %s:%s" % key)
        if got:
            print("  command: %s" % got["command"])
            print("  hook=%s opencode=%s" % (got["hook"], got["opencode"]))
        if want:
            print("  snapshot: hook=%s opencode=%s%s"
                  % (want["hook"], want["opencode"],
                     "" if want["command"] == (got or {}).get("command")
                     else "\n  snapshot command: " + want["command"]))
    if differences:
        print("%d fences disagree between the Claude and OpenCode surfaces. "
              "The two implementations must return the same verdict." % differences)
    if failures:
        print("%d snapshot entries differ. Review the new or changed fence(s) and "
              "regenerate deliberately with --update." % failures)
        return 1
    if differences:
        return 1
    print("%d protected Bash fences match the snapshot (%d surface differences)"
          % (len(actual), sum(1 for entry in actual if entry["hook"] != entry["opencode"])))
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0], allow_abbrev=False)
    parser.add_argument("--check", action="store_true", help="compare against the snapshot (default)")
    parser.add_argument("--update", action="store_true", help="regenerate the snapshot")
    parser.add_argument("--cases", action="store_true", help="run the shared verdict table")
    parser.add_argument("--only", default="", help="comma-separated case names for a seeded run")
    parser.add_argument("--no-policy", action="store_true",
                        help="run the shared cases without a project policy file")
    parser.add_argument("--old-policy", action="store_true",
                        help="run the shared cases with a pre-#973 policy file")
    parser.add_argument("--hook", default=HOOK, help="hook path override (for seed tests)")
    parser.add_argument("--core", default=CORE, help="OpenCode core path override (for seed tests)")
    parser.add_argument("--snapshot-file", default=SNAPSHOT,
                        help="snapshot path override (for seed tests)")
    options = parser.parse_args()
    if options.cases:
        return run_cases(options.hook, options.core, options.only,
                         with_policy=not options.no_policy,
                         old_policy=options.old_policy)
    if options.update:
        return update(options.hook, options.core, options.snapshot_file)
    return check(options.hook, options.core, options.snapshot_file)


if __name__ == "__main__":
    sys.exit(main())

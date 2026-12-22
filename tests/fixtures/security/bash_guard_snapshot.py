#!/usr/bin/env python3
"""Classify the shipped Bash lines through both protected-path surfaces.

The point of this fixture is regression detection, not a second implementation
of the guard:

  * `--check` (default) enumerates every executable Bash line in the shipped
    command and process files that names a protected path, runs each line
    through the real Claude PreToolUse hook and through the OpenCode guard core,
    and compares the two verdicts with the committed snapshot. An added,
    removed, or changed fence fails without a deliberate snapshot update, and
    the failure names the file, line number, and command. A fence that only
    moved to a different start line — every (path, command, hook, opencode)
    tuple unchanged — passes with a notice, because an offset carries no
    security signal (#1120).
  * `--cases` runs tests/fixtures/security/bash-guard-cases.json through both
    surfaces. The table is shared so the two implementations cannot drift.
  * `--update` regenerates the snapshot from the current tree.

Usage:
    python3 tests/fixtures/security/bash_guard_snapshot.py --check
    python3 tests/fixtures/security/bash_guard_snapshot.py --cases
    python3 tests/fixtures/security/bash_guard_snapshot.py --update
"""
import argparse
import collections
import concurrent.futures
import hashlib
import glob
import json
import os
import queue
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

OPENER = re.compile(r"^\s*```(.*)$")
SHELL_TAGS = {"bash", "sh", "shell", "zsh"}
UNTAGGED_SIGNAL = re.compile(
    r"(?m)^\s*(?:[A-Za-z_][A-Za-z0-9_]*=|"
    r"[A-Za-z_][A-Za-z0-9_]*\(\)|\$\(|"
    r"if\b|for\b|while\b|case\b|cd\b|export\b|source\b|\.\s|"
    r"git\b|gh\b|python3?\b|bash\b|sh\b|node\b|echo\b|printf\b|"
    r"bin/rig\b|\"\$REPO|'\$REPO)")
CRITICAL = (
    ".claude/hooks/", ".claude/settings.json", ".claude/settings.local.json",
    ".mcp.json", "AGENTS.md", "GEMINI.md", ".github/workflows/", "bin/rig",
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


def looks_executable(body):
    # An untagged fence runs when its first meaningful line is a command, not a
    # usage line, a report heading, or a table. The review named the bare block
    # in rig-session-end.md as one that executes; this is the general form.
    lines = [line for line in body.splitlines()
             if line.strip() and not line.strip().startswith("#")]
    if not lines:
        return False
    first = lines[0].strip()
    if first.startswith(("/", "|", ">", "<", "[", "{", "###", "##")):
        return False
    if re.match(r"^[A-Za-z0-9_.-]+\s*:\s+\S", first) and not first.startswith(
            ("cd ", "if ", "for ")):
        return False
    return bool(UNTAGGED_SIGNAL.search(body))


def shipped_paths(root):
    """Enumerate the committed command and process files.

    The snapshot describes the committed tree, not the working directory. An
    untracked stray under templates/ (for example a restored pre-rename source
    tree) must not change the inventory, or a local check can demand fences CI
    will never see. Fall back to a filesystem glob when Git or the index is
    unavailable, such as an unpacked release tarball.
    """
    dirs = ("templates/project/.claude/commands", "templates/project/.rig/processes")
    try:
        listed = subprocess.run(
            ["git", "-C", root, "ls-files", "-z", "--", *dirs],
            check=True, capture_output=True, text=True).stdout
    except (OSError, subprocess.CalledProcessError):
        listed = ""
    paths = [os.path.join(root, rel) for rel in listed.split("\0")
             if rel.endswith(".md") and os.path.isfile(os.path.join(root, rel))]
    if paths:
        return sorted(paths)
    return sorted(glob.glob(os.path.join(root, dirs[0], "*.md"))
                  + glob.glob(os.path.join(root, dirs[1], "*.md")))


def shell_fences(root):
    # Every shell fence, tagged or an executable untagged block. The snapshot
    # Every shipped command is inventoried. A fence that names no protected
    # path must still be classified so additions and removals are reviewed.
    paths = shipped_paths(root)
    for path in paths:
        inside = False
        tag = ""
        start = 0
        body = []
        with open(path, encoding="utf-8") as handle:
            for number, raw in enumerate(handle, 1):
                line = raw.rstrip("\n")
                match = OPENER.match(line)
                if not inside:
                    if match:
                        inside = True
                        tag = match.group(1).strip().split()[0] if match.group(1).strip() else ""
                        start = number
                        body = []
                    continue
                if match:
                    inside = False
                    text = "\n".join(body).strip("\n")
                    shell = tag.lower() in SHELL_TAGS
                    if text.strip() and (shell or (not tag and looks_executable(text))):
                        yield path, start, text
                    tag = ""
                    continue
                body.append(line)
        if inside and body:
            text = "\n".join(body).strip("\n")
            shell = tag.lower() in SHELL_TAGS
            if text.strip() and (shell or (not tag and looks_executable(text))):
                yield path, start, text


def build_project(hook_path, base, with_policy=True, old_policy=False):
    project = os.path.join(base, "project")
    templates = os.path.join(REPO_ROOT, "templates", "project")
    for rel in (".claude/hooks", "bin", ".rig/rules", ".rig/memory",
                ".rig/processes", ".claude/commands", ".husky", ".github/workflows",
                ".codex/hooks", ".cursor/hooks", ".opencode/plugins"):
        os.makedirs(os.path.join(project, rel), exist_ok=True)
    subprocess.run(["git", "-C", project, "init", "-q"], check=True)
    # git init defaults vary by runner. The shipped fence below switches to
    # main, so the fixture must start on main on macOS and Linux alike.
    subprocess.run(["git", "-C", project, "symbolic-ref", "HEAD",
                    "refs/heads/main"], check=True)
    for key, value in (("user.email", "rig@example.test"), ("user.name", "Rig Snapshot")):
        subprocess.run(["git", "-C", project, "config", key, value], check=True)
    subprocess.run(["git", "-C", project, "commit", "-q", "--allow-empty",
                    "-m", "initial"], check=True)
    shutil.copyfile(hook_path, os.path.join(project, ".claude/hooks/pre-tool.sh"))
    for rel in ("bin/rig", "bin/rig-path.py", "bin/rig-config",
                "bin/rig-tracker-config.py", "bin/rig-watch-board.py"):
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
    with open(os.path.join(project, "bin/rig"), "rb") as handle:
        rig_hash = hashlib.sha256(handle.read()).hexdigest()
    with open(os.path.join(project, ".rig/memory/.rig-manifest"), "w",
              encoding="utf-8") as handle:
        handle.write(rig_hash + "  bin/rig\n")
    # The commit gate is an independent control with its own tests. The
    # protected-path snapshot isolates the read rule, so the fixture carries
    # the approval sentinel the gate looks for.
    os.makedirs(os.path.join(project, ".git"), exist_ok=True)
    with open(os.path.join(project, ".git/rig-commit-ok"), "w",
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


def gate_from_stderr(stderr):
    # The commit gate and the agent-output secret scan are independent Claude
    # controls, not the protected-path rule. Record them so the surface
    # comparison does not treat an expected Claude-only denial as drift.
    if "post agent output" in stderr:
        return "agent-output-scan"
    if ("commit blocked" in stderr.lower() or "approval is missing" in stderr
            or "commit target could not be inspected" in stderr):
        return "commit"
    return ""


def _worker_projects(project, count):
    """Clone the fixture project once per hook worker (#1122).

    The commit gate consumes or rewrites the per-worktree `rig-commit-ok` inside the project
    it inspects, so parallel hook processes sharing one project raced on that
    sentinel. Each worker gets its own temporary project (and therefore its own
    sentinel, rules, and Git directory) under the fixture's temp area; the
    caller removes the returned copies by deleting each parent directory.
    """
    parent = os.path.dirname(os.path.abspath(project))
    workers = []
    try:
        for _ in range(count):
            root = tempfile.mkdtemp(prefix="rig-hook-worker.", dir=parent)
            worker = os.path.join(root, os.path.basename(os.path.abspath(project)))
            workers.append(worker)
            shutil.copytree(project, worker, symlinks=True)
    except BaseException:
        for worker in workers:
            shutil.rmtree(os.path.dirname(worker), ignore_errors=True)
        raise
    return workers


def hook_verdicts(project, commands):
    env = dict(os.environ, RIG_SESSION_LOG=os.devnull)
    if not commands:
        return []
    workers = _worker_projects(project, min(8, len(commands)))
    available = queue.Queue()
    for worker in workers:
        available.put(worker)

    def one(command):
        worker = available.get()
        try:
            hook = os.path.join(worker, ".claude/hooks/pre-tool.sh")
            # The commit gate is an independent control; recreate its approval
            # sentinel per fence so the snapshot isolates the protected-path
            # rule. The sentinel lives in this worker's own project copy, so no
            # other worker can consume or overwrite it.
            try:
                os.makedirs(os.path.join(worker, ".git"), exist_ok=True)
                with open(os.path.join(worker, ".git/rig-commit-ok"), "w",
                          encoding="utf-8") as handle:
                    handle.write("snapshot fixture\n")
            except OSError:
                pass
            payload = json.dumps({
                "hook_event_name": "PreToolUse",
                "tool_name": "Bash",
                "tool_input": {"command": command},
                "cwd": worker,
            })
            result = subprocess.run(["bash", hook], input=payload.encode(),
                                    capture_output=True, cwd=worker, env=env)
            stderr = result.stderr.decode("utf-8", "replace")
            if result.returncode == 0:
                return {"verdict": "allow", "gate": ""}
            if result.returncode == 2:
                return {"verdict": "deny", "gate": gate_from_stderr(stderr)}
            return {"verdict": "error:" + str(result.returncode), "gate": ""}
        finally:
            available.put(worker)

    try:
        # Parallel classification is safe because no two workers share a
        # project directory or sentinel path.
        with concurrent.futures.ThreadPoolExecutor(max_workers=len(workers)) as pool:
            return list(pool.map(one, commands))
    finally:
        for worker in workers:
            shutil.rmtree(os.path.dirname(worker), ignore_errors=True)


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
            hook_results.extend(entry["verdict"] for entry in hook_verdicts(project, [case["command"]]))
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
                  for path, number, command in shell_fences(REPO_ROOT)]
        # The installer renders this placeholder in executable workflows.
        # Classify what a main-based test install actually runs while keeping
        # the source text as the stable snapshot key.
        commands = [command.replace("[BASE_BRANCH]", "main")
                    for _, _, command in fences]
        hooks = hook_verdicts(project, commands)
        opens = opencode_verdicts(project, commands, core_path)
        entries = []
        for (relative, number, command), hook, opencode in zip(fences, hooks, opens):
            entry = {"path": relative, "line": number, "command": command,
                     "hook": hook["verdict"], "opencode": opencode}
            if hook["gate"]:
                entry["gate"] = hook["gate"]
            entries.append(entry)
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
    differences = [entry for entry in entries
                   if not entry.get("gate") and entry["hook"] != entry["opencode"]]
    document = {
        "description": "Verdicts for every shipped shell fence, tagged or an executable untagged block. Regenerate deliberately with --update after reviewing each entry.",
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


def verdict_multiset(entries):
    """The part of a fence that carries the security signal.

    Identity is the path plus the command text; the signal is both surface
    verdicts plus the Claude-only gate. The start line is deliberately absent:
    adding a row above a fence shifts every fence below it without changing
    what runs or what either surface decides (#1120).
    """
    return collections.Counter(
        (entry["path"], entry["command"], entry["hook"], entry["opencode"],
         entry.get("gate", ""))
        for entry in entries)


def check(hook_path, core_path, snapshot_path=SNAPSHOT):
    expected = load_snapshot(snapshot_path)
    if expected is None:
        print("Snapshot is missing. Regenerate with --update after reviewing the verdicts.")
        return 1
    actual = collect(hook_path, core_path)
    expected_by_key = {(entry["path"], entry["line"], entry["command"]): entry
                       for entry in expected}
    differences = 0
    new_denied = 0
    new_allowed = 0
    gated = 0
    seen = set()
    unmatched = 0
    # Failure text is held until the offset question is settled: an entry that
    # only moved to another start line is not a new, removed, or changed fence.
    report = []
    for entry in actual:
        key = (entry["path"], entry["line"], entry["command"])
        seen.add(key)
        want = expected_by_key.get(key)
        if entry.get("gate"):
            gated += 1
        surface_difference = (entry["hook"] != entry["opencode"]
                              and not entry.get("gate"))
        if surface_difference:
            differences += 1
            print("BASH GUARD SNAPSHOT DIFFERENCE\n  %s:%s\n  command: %s\n"
                  "  hook=%s opencode=%s" % (key[0], key[1], key[2],
                                            entry["hook"], entry["opencode"]))
        if want is None:
            unmatched += 1
            # A complete inventory detects both new denials and new commands
            # that need an explicit verdict recorded before shipping.
            if "deny" in (entry["hook"], entry["opencode"]):
                new_denied += 1
                report.append("BASH GUARD NEW DENIED FENCE\n  %s:%s\n  command: %s\n"
                              "  hook=%s opencode=%s gate=%s"
                              % (key[0], key[1], key[2], entry["hook"],
                                 entry["opencode"], entry.get("gate", "")))
            else:
                new_allowed += 1
                report.append("BASH GUARD NEW ALLOWED FENCE\n  %s:%s\n  command: %s"
                              % key)
            continue
        if (want["hook"] != entry["hook"] or want["opencode"] != entry["opencode"]
                or want.get("gate") != entry.get("gate")):
            report.append("BASH GUARD SNAPSHOT MISMATCH\n  %s:%s\n  command: %s\n"
                          "  snapshot: hook=%s opencode=%s gate=%s\n"
                          "  actual:   hook=%s opencode=%s gate=%s"
                          % (key[0], key[1], key[2], want["hook"], want["opencode"],
                             want.get("gate"), entry["hook"], entry["opencode"],
                             entry.get("gate")))
    for key in expected_by_key.keys() - seen:
        report.append("BASH GUARD REMOVED FENCE\n  %s:%s\n  command: %s" % key)
    if report:
        if verdict_multiset(actual) == verdict_multiset(expected):
            # Every fence the snapshot knows is still here, with the same
            # command and the same two verdicts, and no fence is unaccounted
            # for. The only difference is where the fences start, so there is
            # no security signal to report. Anything else — an added, removed,
            # or changed fence — falls through to the messages below.
            print("%d fences shifted by line offset only; no verdict changes"
                  % unmatched)
            # The shifted fences are accounted for, so the summary's "new
            # allowed" count must not report them as unreviewed additions.
            new_allowed = 0
        else:
            for message in report:
                print(message)
            print("%d snapshot entries differ (%d new denied, %d new allowed fences). "
                  "Review the added, removed, or changed fences and regenerate "
                  "deliberately with --update."
                  % (len(report), new_denied, new_allowed))
            return 1
    if differences:
        print("%d fences disagree between the Claude and OpenCode surfaces. "
              "The two implementations must return the same verdict." % differences)
    allow = sum(1 for entry in actual if entry["hook"] == "allow"
                and entry["opencode"] == "allow")
    deny = sum(1 for entry in actual if entry["hook"] == "deny"
               and entry["opencode"] == "deny")
    print("%d shipped Bash fences match the snapshot (%d allow, %d deny, "
          "%d claude-only gates, %d new allowed, %d surface differences)"
          % (len(actual), allow, deny, gated, new_allowed,
             sum(1 for entry in actual
                 if entry["hook"] != entry["opencode"] and not entry.get("gate"))))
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

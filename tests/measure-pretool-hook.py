#!/usr/bin/env python3
"""Measure the PreToolUse hook cost, before and after, on this machine.

The pre-tool hook runs on every tool call, so its per-call cost is a product
surface (issue #801). This script exists so a before/after claim can be
reproduced rather than taken on trust.

Method
------
1. Two throwaway "installed projects" are built from the same templates. They
   differ only in `pre-tool.sh`: one from a Git revision (default `HEAD`), one
   from the working tree.
2. One sample is the wall time of `bash <hook>` with a realistic PreToolUse
   payload on stdin, which is exactly how Claude Code invokes it.
3. The two hooks alternate on every sample, so machine load drift hits both
   equally and cannot be mistaken for the change.
4. p50 is the median; p95 is nearest-rank. Report both: a hook that is fast on
   average but occasionally stalls still costs a session.

Usage
-----
    python3 tests/measure-pretool-hook.py                 # HEAD vs working tree
    python3 tests/measure-pretool-hook.py --runs 50
    python3 tests/measure-pretool-hook.py --ref origin/main --shape Read

The script is read-only: it writes only to a temporary directory.
"""
import argparse
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

HOOK_RELATIVE = "templates/project/.claude/hooks/pre-tool.sh"

# A payload per tool shape. Each names something that exists in the sandbox.
SHAPES = {
    "Read": lambda root: {"tool_name": "Read", "tool_input": {"file_path": os.path.join(root, "CLAUDE.md")}},
    "Grep": lambda root: {"tool_name": "Grep", "tool_input": {"pattern": "x", "path": root}},
    "Bash": lambda root: {"tool_name": "Bash", "tool_input": {"command": "ls -la"}},
    "Write": lambda root: {"tool_name": "Write",
                           "tool_input": {"file_path": os.path.join(root, "notes.md"), "content": "x"}},
    "Edit-protected": lambda root: {"tool_name": "Edit",
                                    "tool_input": {"file_path": os.path.join(root, "CLAUDE.md"),
                                                   "old_string": "a", "new_string": "b"}},
}


def git(repo, *args, text=True):
    return subprocess.run(["git", "-C", repo] + list(args), check=True,
                          capture_output=True, text=text).stdout


def build_sandbox(base, repo, hook_path):
    """Create an installed-looking project that uses hook_path as its hook."""
    project = os.path.join(base, "project")
    os.makedirs(os.path.join(project, ".claude", "hooks"))
    os.makedirs(os.path.join(project, "bin"))
    os.makedirs(os.path.join(project, ".rig", "rules"))
    os.makedirs(os.path.join(project, ".rig", "memory"))
    git_init = subprocess.run(["git", "-C", project, "init", "-q"])
    if git_init.returncode != 0:
        raise SystemExit("git init failed in %s" % project)
    for key, value in (("user.email", "rig@example.test"), ("user.name", "Rig Bench")):
        subprocess.run(["git", "-C", project, "config", key, value], check=True)
    subprocess.run(["git", "-C", project, "commit", "-q", "--allow-empty",
                    "-m", "initial"], check=True)

    templates = os.path.join(repo, "templates", "project")
    shutil.copyfile(hook_path, os.path.join(project, ".claude", "hooks", "pre-tool.sh"))
    shutil.copyfile(os.path.join(templates, "bin", "rig-path.py"),
                    os.path.join(project, "bin", "rig-path.py"))
    shutil.copyfile(os.path.join(templates, "bin", "rig-config"),
                    os.path.join(project, "bin", "rig-config"))
    shutil.copyfile(os.path.join(templates, ".rig", "rules", "protected-paths.txt"),
                    os.path.join(project, ".rig", "rules", "protected-paths.txt"))
    shutil.copyfile(os.path.join(templates, ".rig", "contextual-tips.sh"),
                    os.path.join(project, ".rig", "contextual-tips.sh"))
    with open(os.path.join(project, "CLAUDE.md"), "w") as handle:
        handle.write("base-branch: main\nhousekeeping: direct-push\nissue-tracking: none\n")
    return project


def invoke(project, shape):
    payload = dict(shape(project), hook_event_name="PreToolUse", cwd=project,
                   tool_use_id="toolu_measure")
    started = time.perf_counter()
    subprocess.run(
        ["bash", os.path.join(project, ".claude", "hooks", "pre-tool.sh")],
        input=json.dumps(payload).encode(), stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL, env=dict(os.environ, RIG_SESSION_LOG=os.devnull))
    return (time.perf_counter() - started) * 1000.0


def percentile(samples, fraction):
    ordered = sorted(samples)
    index = max(0, int(round(fraction * len(ordered))) - 1)
    return ordered[index]


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--ref", default="HEAD",
                        help="Git revision to measure as 'before' (default: HEAD)")
    parser.add_argument("--runs", type=int, default=30,
                        help="samples per shape per hook (default: 30)")
    parser.add_argument("--shape", action="append", choices=sorted(SHAPES),
                        help="limit to one or more tool shapes")
    parser.add_argument("--worktree", default=os.getcwd(),
                        help="Rig checkout to measure (default: current directory)")
    options = parser.parse_args()

    repo = os.path.abspath(options.worktree)
    before_source = git(repo, "show", "%s:%s" % (options.ref, HOOK_RELATIVE))
    work = tempfile.mkdtemp(prefix="rig-pretool-measure.")
    try:
        before_hook = os.path.join(work, "before-pre-tool.sh")
        with open(before_hook, "w") as handle:
            handle.write(before_source)
        after_hook = os.path.join(repo, HOOK_RELATIVE)

        before_project = build_sandbox(os.path.join(work, "before"), repo, before_hook)
        after_project = build_sandbox(os.path.join(work, "after"), repo, after_hook)

        shapes = options.shape or list(SHAPES)
        print("before: %s:%s" % (options.ref, HOOK_RELATIVE))
        print("after:  %s" % after_hook)
        print("samples: %d per shape per hook, before/after alternating\n" % options.runs)
        print("%-16s %16s %16s %9s" % ("shape", "before p50/p95", "after p50/p95", "p50 cut"))
        print("-" * 62)
        for name in shapes:
            shape = SHAPES[name]
            before, after = [], []
            for _ in range(options.runs):
                before.append(invoke(before_project, shape))
                after.append(invoke(after_project, shape))
            b50, a50 = statistics.median(before), statistics.median(after)
            print("%-16s %7.0f / %-6.0f %7.0f / %-6.0f %8.0f%%"
                  % (name, b50, percentile(before, 0.95),
                     a50, percentile(after, 0.95),
                     100.0 * (b50 - a50) / b50))
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())

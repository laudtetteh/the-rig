#!/usr/bin/env python3
"""Differentially compare two versions of the PreToolUse hook.

The pre-tool hook is a security gate. When its control flow changes, the
question that matters is not "does it still block the obvious case" but "does
it decide every input exactly as before". This script answers that by running
the same bytes through two hooks and comparing exit status and output.

Method
------
1. Two throwaway "installed projects" are built from the same templates. They
   differ only in `pre-tool.sh`: one from a Git revision (default `origin/main`,
   the base of the change), one from the working tree.
2. Every case is sent to both hooks as raw standard input, which is exactly how
   Claude Code invokes the hook.
3. Sandbox paths are normalised before comparison, because each hook sees its
   own checkout.
4. Any difference in exit status, stdout or stderr fails the run.

Cases cover event decoding (allowed and refused tools, malformed JSON, wrong
event, positional and legacy Codex shapes, whitespace), binary input (NUL
bytes, invalid UTF-8), and every `.rigpath` shape that selects the policy
directory.

Usage
-----
    python3 tests/compare-pretool-hooks.py
    python3 tests/compare-pretool-hooks.py --ref HEAD~1
    python3 tests/compare-pretool-hooks.py --keep     # leave sandboxes behind

The script is read-only for the checkout: it writes only to a temporary
directory.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

HOOK_RELATIVE = "templates/project/.claude/hooks/pre-tool.sh"
MARKER = "protected-marker.txt"


def git(repo, *args):
    return subprocess.run(["git", "-C", repo] + list(args), check=True,
                          capture_output=True, text=True).stdout


def build_sandbox(base, repo, hook_source):
    """Create an installed-looking project whose hook is hook_source."""
    project = os.path.join(base, "project")
    for path in (".claude/hooks", "bin", ".rig/rules", ".rig/memory"):
        os.makedirs(os.path.join(project, path))
    subprocess.run(["git", "-C", project, "init", "-q"], check=True)
    subprocess.run(["git", "-C", project, "config", "user.email", "rig@example.test"], check=True)
    subprocess.run(["git", "-C", project, "config", "user.name", "Rig Compare"], check=True)
    subprocess.run(["git", "-C", project, "commit", "-q", "--allow-empty", "-m", "initial"],
                   check=True)

    templates = os.path.join(repo, "templates", "project")
    with open(os.path.join(project, ".claude", "hooks", "pre-tool.sh"), "w") as handle:
        handle.write(hook_source)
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


def event(name, payload, positional=None):
    return {"name": name, "data": payload.encode() if isinstance(payload, str) else payload,
            "positional": positional, "pointer": None}


def event_cases(root):
    """Native Claude Code events, the legacy Codex shape, and malformed input."""
    read = {"hook_event_name": "PreToolUse", "tool_name": "Read",
            "tool_input": {"file_path": os.path.join(root, "CLAUDE.md")}, "cwd": root}

    def payload(**overrides):
        body = dict(read)
        body.update(overrides)
        return json.dumps(body)

    def bash(command):
        return payload(tool_name="Bash", tool_input={"command": command})

    def write(path):
        return payload(tool_name="Write", tool_input={"file_path": path, "content": "x"})

    return [
        event("read allowed", payload()),
        event("grep allowed", payload(tool_name="Grep", tool_input={"pattern": "x", "path": root})),
        event("bash allowed", bash("ls -la")),
        event("bash unmarked commit refused", bash("git commit -m feat:x")),
        event("bash two commits refused", bash("git commit -m a; git commit -m b")),
        event("bash guarded commit without approval",
              bash("RIG_COMMIT_POLICY=guarded git commit -m chore:x")),
        event("bash --no-verify refused",
              bash("RIG_COMMIT_POLICY=guarded git commit --no-verify -m chore:x")),
        event("bash GIT_DIR override refused", bash("GIT_DIR=/tmp/x git commit -m chore:x")),
        event("bash nested shell commit", bash("bash -c 'git commit -m feat:x'")),
        event("bash heredoc allowed", bash("bash <<'EOF'\necho hello\nEOF")),
        event("bash escaped g\\it commit", bash("g\\it commit -m feat:x")),
        event("write allowed", write(os.path.join(root, "notes", "a.md"))),
        event("write relative allowed", payload(tool_name="Write",
                                                tool_input={"file_path": "notes/b.md", "content": "x"})),
        event("write CLAUDE.md refused", write(os.path.join(root, "CLAUDE.md"))),
        event("write policy file refused", write(os.path.join(root, ".rig", "rules", "protected-paths.txt"))),
        event("write hooks dir refused", write(os.path.join(root, ".claude", "hooks", "pre-tool.sh"))),
        event("write env production refused", write(os.path.join(root, ".env.production"))),
        event("write without path refused", payload(tool_name="Write", tool_input={"content": "x"})),
        event("edit allowed", payload(tool_name="Edit",
                                      tool_input={"file_path": os.path.join(root, "a.txt"),
                                                  "old_string": "a", "new_string": "b"})),
        event("notebook edit allowed", payload(tool_name="NotebookEdit",
                                              tool_input={"notebook_path": os.path.join(root, "n.ipynb")})),
        event("tool input not an object", payload(tool_input="nope")),
        event("malformed json", "{not json"),
        event("not an object", "[]"),
        event("missing tool name", json.dumps({"hook_event_name": "PreToolUse", "tool_input": {}})),
        event("wrong hook event", payload(hook_event_name="PostToolUse")),
        event("positional tool name", payload(tool_name="Bash", tool_input={"command": "ls"}), "Bash"),
        event("positional mismatch", payload(tool_name="Bash", tool_input={"command": "ls"}), "Read"),
        event("legacy codex shape", json.dumps({"command": "ls"}), "Bash"),
        event("legacy codex commit", json.dumps({"command": "git commit -m feat:x"}), "Bash"),
        event("bash missing command", payload(tool_name="Bash", tool_input={})),
        event("no cwd", json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Read",
                                    "tool_input": {"file_path": "/x"}})),
        event("trailing newline", payload() + "\n"),
        event("trailing blank lines", payload() + "\n\n\n"),
        event("leading whitespace", "  " + payload()),
        event("embedded newlines in command", bash("echo a\necho b\ngit commit -m feat:x")),
    ]


def binary_cases():
    """Input a JSON text reader cannot represent: NUL bytes and invalid UTF-8."""
    read = b'{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"x"},"cwd":"/tmp"}'
    grep = b'{"hook_event_name":"PreToolUse","tool_name":"Grep","tool_input":{"pattern":"x"},"cwd":"/tmp"}'
    commit = b'{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git commit -m feat:x"},"cwd":"/tmp"}'
    return [
        event("nul split: read then commit", read + b"\x00" + commit),
        event("nul split: read then read", read + b"\x00" + grep),
        event("nul split: commit then read", commit + b"\x00" + read),
        event("nul inside one document", read[:40] + b"\x00" + read[40:]),
        event("trailing nul only", read + b"\x00"),
        event("leading nul only", b"\x00" + read),
        event("two nuls", read + b"\x00\x00" + grep),
        event("invalid utf-8 tool name", b'{"hook_event_name":"PreToolUse","tool_name":"\xff\xfe"}'),
        event("invalid utf-8 file path",
              b'{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"\xff"}}'),
    ]


def pointer_cases():
    """Every `.rigpath` shape that selects the policy directory."""
    return ["none", "absolute", "relative", "two lines", "empty", "blank line",
            "directory", "symlink", "missing policy"]


def apply_pointer(project, work, kind):
    """Install one `.rigpath` shape; return the path the policy protects."""
    pointer = os.path.join(project, ".rigpath")
    if os.path.isdir(pointer) and not os.path.islink(pointer):
        shutil.rmtree(pointer)
    elif os.path.lexists(pointer):
        os.remove(pointer)

    external = os.path.join(work, "external-rig")
    shutil.rmtree(external, ignore_errors=True)
    os.makedirs(os.path.join(external, "rules"))
    with open(os.path.join(external, "rules", "protected-paths.txt"), "w") as handle:
        handle.write("[REPO]/%s\n" % MARKER)
    marker = os.path.join(project, MARKER)

    if kind == "absolute":
        with open(pointer, "w") as handle:
            handle.write(external + "\n")
    elif kind == "relative":
        relative = os.path.join(project, "rigrel")
        os.makedirs(os.path.join(relative, "rules"), exist_ok=True)
        with open(os.path.join(relative, "rules", "protected-paths.txt"), "w") as handle:
            handle.write("[REPO]/%s\n" % MARKER)
        with open(pointer, "w") as handle:
            handle.write("rigrel\n")
    elif kind == "two lines":
        with open(pointer, "w") as handle:
            handle.write(external + "\n" + external + "\n")
    elif kind == "empty":
        open(pointer, "w").close()
    elif kind == "blank line":
        with open(pointer, "w") as handle:
            handle.write("\n")
    elif kind == "directory":
        os.makedirs(pointer)
    elif kind == "symlink":
        os.symlink(external, pointer)
    elif kind == "missing policy":
        shutil.rmtree(os.path.join(external, "rules"))
        with open(pointer, "w") as handle:
            handle.write(external + "\n")
    return marker


def run_hook(project, data, positional):
    argv = ["bash", os.path.join(project, ".claude", "hooks", "pre-tool.sh")]
    if positional:
        argv.append(positional)
    proc = subprocess.run(argv, input=data, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, cwd=project,
                          env=dict(os.environ, RIG_SESSION_LOG=os.devnull))
    output = (proc.stdout + proc.stderr).decode("utf-8", "replace").replace(project, "<PROJECT>")
    return proc.returncode, output


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--ref", default="origin/main",
                        help="Git revision to compare against (default: origin/main)")
    parser.add_argument("--worktree", default=os.getcwd(),
                        help="Rig checkout to compare (default: current directory)")
    parser.add_argument("--keep", action="store_true",
                        help="keep the temporary sandboxes for inspection")
    options = parser.parse_args()

    repo = os.path.abspath(options.worktree)
    old_source = git(repo, "show", "%s:%s" % (options.ref, HOOK_RELATIVE))
    with open(os.path.join(repo, HOOK_RELATIVE)) as handle:
        new_source = handle.read()

    work = tempfile.mkdtemp(prefix="rig-pretool-compare.")
    old_project = build_sandbox(os.path.join(work, "old"), repo, old_source)
    new_project = build_sandbox(os.path.join(work, "new"), repo, new_source)

    failures = 0
    total = 0
    try:
        # Each hook must see paths inside its own sandbox, so the case set is
        # generated per project and paired by position.
        old_cases = event_cases(old_project) + binary_cases()
        new_cases = event_cases(new_project) + binary_cases()
        for old_case, new_case in zip(old_cases, new_cases):
            total += 1
            old = run_hook(old_project, old_case["data"], old_case["positional"])
            new = run_hook(new_project, new_case["data"], new_case["positional"])
            if old != new:
                failures += 1
                print("DIFF: %s\n  %s: %s\n  %s: %s"
                      % (old_case["name"], options.ref, old, "working tree", new))

        for kind in pointer_cases():
            total += 1
            results = []
            for project, label in ((old_project, "old"), (new_project, "new")):
                marker = apply_pointer(project, work, kind)
                payload = json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Write",
                                      "tool_input": {"file_path": marker, "content": "x"},
                                      "cwd": project}).encode()
                results.append(run_hook(project, payload, None))
            if results[0] != results[1]:
                failures += 1
                print("DIFF: .rigpath %s\n  %s: %s\n  %s: %s"
                      % (kind, options.ref, results[0], "working tree", results[1]))
    finally:
        if options.keep:
            print("\nsandboxes kept in %s" % work)
        else:
            shutil.rmtree(work, ignore_errors=True)

    print("%d cases compared against %s, %d differences" % (total, options.ref, failures))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())

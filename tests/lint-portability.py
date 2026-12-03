#!/usr/bin/env python3
"""Reject maintainer-specific identifiers and non-portable mktemp templates in tracked public source."""

import argparse
import pathlib
import re
import subprocess
import sys

PATTERNS = {
    "personal_home": re.compile(r"/(?:Users|home)/(?!you/|user/|name/|dev/|code/|\.rig/)[A-Za-z0-9._-]+/"),
    "private_identifier": re.compile(r"\b(?:beaconavenue|dedoress|beaconessentials|seattlecollisions|laudbot)\b", re.I),
    "pilot_name": re.compile(r"\b4Culture\b", re.I),
    # BSD mktemp replaces only a trailing run of X's; anything after the X's
    # (for example a .json suffix) makes it create that literal path, so
    # concurrent runs collide (issue #724).
    # Inspect quoted and unquoted template arguments separately: quoted
    # suffixes may contain spaces or shell punctuation, while unquoted command
    # separators and the closing command-substitution paren are delimiters.
    "mktemp_suffix": re.compile(
        r"\bmktemp\b[^\n;|&]*?(?:\"[^\"\n]*?X{3,}(?!X)[^\"\n]+\"|"
        r"'[^'\n]*?X{3,}(?!X)[^'\n]+'|\S*?X{3,}(?!X)[^\s;)|&\"']+)"
    ),
}
TEMPLATE_DEV_REFERENCE = re.compile(
    r"(?:~/tools/the-rig|~/code/the-rig|\b(?:issue|PR)\s+#\d+\b|"
    r"\blane\s+\d+-[A-Z]\b|\bPROFILE_PATH\b|"
    r"\bThe Rig(?:'s)? (?:own )?(?:source|dev) (?:checkout|session)\b|"
    r"\btwo Rig repos on this machine\b)", re.I)
FULL_BATS_SUITE = re.compile(r"\bbats tests/(?:[ \t`\"']|$|\*)")
OPTIONAL_CONTRIBUTOR_INSTRUCTION = re.compile(
    r"\b(?:run|use|see)\s+[`\"']?(?:/|\$)rig-(?:gaps|propose)\b", re.I)
OPTIONAL_CONTRIBUTOR_CONDITION = re.compile(
    r"--contribute|opt[- ]in|if installed|when installed|when available", re.I)
OPTIONAL_CONTRIBUTOR_ENTRYPOINTS = {
    "templates/project/.claude/commands/rig-gaps.md",
    "templates/project/.claude/commands/rig-propose.md",
}
# A shipped template may only name a global skill the installer actually writes.
# The installer turns every templates/global/skills/<name>.md into
# ~/.claude/skills/<name>/SKILL.md, and rewrites a flat `<name>.md` reference in
# the skill body to that installed form. Both forms resolve to
# templates/global/skills/<name>.md, so neither may name a file that is not
# there (issue #822).
CLAUDE_SKILL_REFERENCE = re.compile(
    r"(?:~/\.claude|\$\{?CLAUDE_CONFIG_DIR\}?)/skills/"
    r"(?P<name>[A-Za-z0-9][A-Za-z0-9._-]*)"
    r"(?:/SKILL\.md|\.md)?(?![A-Za-z0-9._/-])")

ALLOW = {("README.md", "pilot_name"):
         re.compile(r"^It was subsequently piloted on \[4Culture\.org\]\(https://4culture\.org\),"),
         # The release note for the earlier fix quotes the broken template.
         ("CHANGELOG.md", "mktemp_suffix"):
         re.compile(r"^- `mktemp /tmp/rig-global-claude-XXXXXX\.md` used non-portable suffix")}


def paths(root):
    result = subprocess.run(["git", "-C", str(root), "ls-files", "-z"],
                            check=True, capture_output=True)
    return [pathlib.Path(item.decode()) for item in result.stdout.split(b"\0") if item]


def lint(root):
    findings = []
    for rel in paths(root):
        if rel == pathlib.Path("tests/lint-portability.py"):
            continue
        path = root / rel
        try:
            content = path.read_text(encoding="utf-8")
        except (UnicodeError, OSError):
            continue
        is_template_markdown = rel.parts[0] == "templates" and rel.suffix.lower() == ".md"
        for number, line in enumerate(content.splitlines(), 1):
            for name, pattern in PATTERNS.items():
                allowed = ALLOW.get((rel.as_posix(), name))
                if pattern.search(line) and not (allowed and allowed.search(line)):
                    findings.append(f"{rel}:{number}: {name}")
            if is_template_markdown:
                if TEMPLATE_DEV_REFERENCE.search(line):
                    findings.append(f"{rel}:{number}: rig_dev_reference")
                if FULL_BATS_SUITE.search(line):
                    findings.append(f"{rel}:{number}: full_bats_suite")
                if (rel.as_posix() not in OPTIONAL_CONTRIBUTOR_ENTRYPOINTS
                        and OPTIONAL_CONTRIBUTOR_INSTRUCTION.search(line)
                        and not OPTIONAL_CONTRIBUTOR_CONDITION.search(line)):
                    findings.append(f"{rel}:{number}: unconditional_contribute_command")
            if rel.parts[0] == "templates":
                for match in CLAUDE_SKILL_REFERENCE.finditer(line):
                    name = match.group("name")
                    if name.endswith(".md"):
                        name = name[:-3]
                    if not (root / "templates" / "global" / "skills" / f"{name}.md").is_file():
                        findings.append(f"{rel}:{number}: unknown_global_skill:{name}")
    return findings


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=pathlib.Path, default=pathlib.Path(__file__).resolve().parent.parent)
    root = parser.parse_args().root.resolve()
    findings = lint(root)
    for finding in findings:
        print(finding)
    print(f"portability lint: {len(findings)} finding(s)")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())

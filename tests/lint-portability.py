#!/usr/bin/env python3
"""Reject maintainer-specific identifiers and non-portable mktemp templates in tracked public source.

The guards here are allowlists, not denylists: a maintainer identity the
repository has never seen still fails, because only reviewed values may appear
in shipped templates.
"""

import argparse
import pathlib
import re
import subprocess
import sys

# The upstream repository slug has exactly one source of truth. Every
# self-reference in templates/ must equal this value, so a fork retargets and a
# rename is a single-file edit instead of a search-and-replace across templates.
UPSTREAM_REPO_FILE = pathlib.Path("installer/upstream-repo.txt")
UPSTREAM_SLUG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$")

# A personal home directory is a path segment naming a real account, with or
# without a trailing slash and on any of the three platforms (#821). The
# placeholders documented for readers (you, user, name, dev) and the segments
# shared CI and system accounts own (Shared, runner, .rig) are not personal
# accounts.
HOME_PATH = re.compile(
    r"(?<![A-Za-z0-9._/-])"
    r"(?:"
    r"/(?:Users|home)/"
    r"(?!(?:you|user|name|dev|\.rig|Shared|runner)(?![A-Za-z0-9._-]))"
    r"[A-Za-z0-9._-]+"
    r"|/root"
    r"|C:\\Users\\"
    r"(?!(?:you|user|name|dev)(?![A-Za-z0-9._-]))"
    r"[A-Za-z0-9._-]+"
    r")"
    r"(?=$|[/\\\s`'\")<>,;:])"
)
# A path rooted at a shell variable (`$TEST_ROOT/home/...`) is test scaffolding,
# not a personal account. Only a literal account segment is a finding.
SHELL_VAR_BEFORE_PATH = re.compile(r"\$(?:\{[^}\n]*\}|[A-Za-z_][A-Za-z0-9_]*)$")

PATTERNS = {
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

# GitHub slugs allowed in shipped templates. Each entry records the review
# decision: why the slug is safe to ship, not merely that it once appeared.
# The project's own upstream slug is deliberately absent: it is approved once
# by installer/upstream-repo.txt, so a fork retargets exactly one file.
GITHUB_SLUG_ALLOW = {
    "gitleaks/gitleaks": "credential scanner named in install and doctor guidance",
    "openai/codex": "vendor repository named in Codex integration guidance",
    "bats-core/bats-core": "test framework prerequisite linked from contributor guidance",
    "anthropics/claude-code": "vendor repository named in Claude Code integration guidance",
    "owner/project.git": "generic placeholder in install and clone examples",
}
# The project's repository name, used to recognise a self-reference in prose or
# in a backticked identifier (the explicit-URL form is matched by its owner).
PROJECT_REPO_NAME = "the-rig"
# Only explicit GitHub origins are slugs. A backticked path such as
# `tests/test_install_a.bats` is not a repository, and treating every
# `word/word` token as one would flag ordinary file paths.
# A slug never ends in a dot, so sentence punctuation stays out of the token.
SLUG_TOKEN = r"[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?"
OWNER_TOKEN = r"[A-Za-z0-9][A-Za-z0-9-]*"
GITHUB_SLUG = re.compile(
    r"(?:"
    rf"(?:https?://)?github\.com[:/](?P<url>{OWNER_TOKEN}/{SLUG_TOKEN})"
    rf"|--repo[= ]+(?P<flag>{OWNER_TOKEN}/{SLUG_TOKEN})"
    rf"|(?<![A-Za-z0-9._/-])(?P<clone>{OWNER_TOKEN}/{SLUG_TOKEN}\.git)(?![A-Za-z0-9._-])"
    r")"
)


def normalize_slug(value):
    """Compare slugs without the optional clone suffix."""
    return value[:-4] if value.endswith(".git") else value


ALLOWED_SLUGS = {normalize_slug(value) for value in GITHUB_SLUG_ALLOW}

# Email addresses allowed in tracked source. These are placeholders and
# provider service mailboxes, never a maintainer's own address.
EMAIL_ALLOW = (
    # RFC 2606 reserved domains: documentation and fixture placeholders.
    re.compile(r"(?i)^[^@\s]+@(?:[A-Za-z0-9-]+\.)*example\.(?:com|org|net|test|invalid)$"),
    # The generic test mailbox used by installer fixtures.
    re.compile(r"(?i)^test@test\.com$"),
    # Bot and no-reply mailboxes belong to a provider, not a person.
    re.compile(r"(?i)^noreply@"),
    re.compile(r"(?i)@users\.noreply\.github\.com$"),
    # SSH clone placeholders and the vendor service mailbox quoted in the
    # commit-footer filter.
    re.compile(r"(?i)^git@github\.com$"),
    re.compile(r"(?i)^copilot@github\.com$"),
)
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
# Copyright holders keep their attribution. No other tracked file may carry a
# commit author's name.
IDENTITY_FILE_ALLOW = {pathlib.Path("LICENSE")}
# Platform accounts and generic words that are never a person's name.
IDENTITY_NAME_ALLOW = {"github", "root", "unknown", "you", "admin", "user"}

TEMPLATE_DEV_REFERENCE = re.compile(
    r"(?:~/tools/the-rig|~/tools/|~/code/the-rig|\b(?:issue|PR)\s+#\d+\b|"
    r"\blane\s+\d+-[A-Z]\b|\bPROFILE_PATH\b|\bCI pending\b|"
    r"\bThe Rig(?:'s)? (?:own )?(?:source|dev) (?:checkout|session)\b|"
    r"\btwo Rig repos(?: on this machine)?\b)", re.I)
FULL_BATS_SUITE = re.compile(r"\bbats tests/(?:[ \t`\"']|$|\*)")
OPTIONAL_CONTRIBUTOR_INSTRUCTION = re.compile(
    r"\b(?:run|use|see)\s+[`\"']?(?:/|\$)rig-(?:self-feedback|self-improve)\b", re.I)
OPTIONAL_CONTRIBUTOR_CONDITION = re.compile(
    r"--contribute|opt[- ]in|if installed|when installed|when available", re.I)
OPTIONAL_CONTRIBUTOR_ENTRYPOINTS = {
    "templates/project/.claude/commands/rig-self-feedback.md",
    "templates/project/.claude/commands/rig-self-improve.md",
}
# Sites whose `/rig-<name>` hint is already conditional in code rather than in
# prose. The pre-tool hook emits the hint only inside a guard that the command
# file exists, so no reader sees it on an install that lacks the command.
OPTIONAL_CONTRIBUTOR_CODE_GUARDED = {
    "templates/project/.claude/hooks/pre-tool.sh":
        "the hint is emitted only inside a `-f .../rig-self-improve.md` guard",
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


# Tracked files the lint must not police: its own source and the regression
# test that seeds intentionally broken fixtures.
SELF_FILES = {pathlib.Path("tests/lint-portability.py"),
              pathlib.Path("tests/test_portability_lint.bats")}


def paths(root):
    result = subprocess.run(["git", "-C", str(root), "ls-files", "-z"],
                            check=True, capture_output=True)
    return [pathlib.Path(item.decode()) for item in result.stdout.split(b"\0") if item]


def read_text(path):
    """Return UTF-8 text for a tracked file, or None for binary/unreadable files."""
    try:
        raw = path.read_bytes()
    except OSError:
        return None
    if b"\0" in raw:
        return None
    try:
        return raw.decode("utf-8")
    except UnicodeError:
        return None


def upstream_repo(root):
    """Return (slug, error) for the single-source upstream repository file."""
    text = read_text(root / UPSTREAM_REPO_FILE)
    if text is None:
        return None, f"{UPSTREAM_REPO_FILE}: missing or unreadable"
    values = [line.strip() for line in text.splitlines()
              if line.strip() and not line.lstrip().startswith("#")]
    if len(values) != 1:
        return None, f"{UPSTREAM_REPO_FILE}: expected exactly one slug, found {len(values)}"
    if not UPSTREAM_SLUG_RE.match(values[0]):
        return None, f"{UPSTREAM_REPO_FILE}: {values[0]!r} is not an owner/repo slug"
    return values[0], None


def home_path_hits(line):
    """Yield personal home matches, skipping paths rooted at a shell variable."""
    for match in HOME_PATH.finditer(line):
        if SHELL_VAR_BEFORE_PATH.search(line[:match.start()]):
            continue
        yield match


def committed_identities(root):
    """Return git author names, or an empty set outside a git repository."""
    result = subprocess.run(["git", "-C", str(root), "log", "--format=%an"],
                            check=False, capture_output=True, text=True)
    if result.returncode != 0:
        return set()
    return {line.strip() for line in result.stdout.splitlines() if line.strip()}


def email_allowed(email):
    return any(pattern.search(email) for pattern in EMAIL_ALLOW)


def lint(root):
    findings = []
    slug, slug_error = upstream_repo(root)
    if slug_error:
        findings.append(f"{UPSTREAM_REPO_FILE}:1: upstream_repo_invalid")
    # Names of one or two characters are not distinctive enough to search for.
    author_names = {name for name in committed_identities(root)
                    if name.lower() not in IDENTITY_NAME_ALLOW
                    and len(name.replace(" ", "")) >= 3}
    author_patterns = [
        (name, re.compile(rf"(?<![A-Za-z0-9]){re.escape(name)}(?![A-Za-z0-9])", re.I))
        for name in sorted(author_names)
    ]
    slug_repo = slug.split("/", 1)[1] if slug else None

    for rel in paths(root):
        if rel in SELF_FILES:
            continue
        content = read_text(root / rel)
        if content is None:
            continue
        template_path = rel.as_posix()
        is_template = rel.parts[0] == "templates"
        for number, line in enumerate(content.splitlines(), 1):
            for name, pattern in PATTERNS.items():
                # JSON quoting adds a backslash after the trailing X's of a
                # valid mktemp template. The source fence is linted separately.
                if (name == "mktemp_suffix" and template_path ==
                        "tests/fixtures/security/bash-guard-snapshot.json"):
                    continue
                allowed = ALLOW.get((template_path, name))
                if pattern.search(line) and not (allowed and allowed.search(line)):
                    findings.append(f"{rel}:{number}: {name}")
            for _ in home_path_hits(line):
                findings.append(f"{rel}:{number}: personal_home")
            for match in EMAIL.finditer(line):
                if not email_allowed(match.group(0)):
                    findings.append(f"{rel}:{number}: unknown_email:{match.group(0)}")
            if author_patterns and rel not in IDENTITY_FILE_ALLOW:
                for author, pattern in author_patterns:
                    if pattern.search(line):
                        findings.append(f"{rel}:{number}: committed_identity:{author}")
            if not is_template:
                continue
            if TEMPLATE_DEV_REFERENCE.search(line):
                findings.append(f"{rel}:{number}: rig_dev_reference")
            if FULL_BATS_SUITE.search(line):
                findings.append(f"{rel}:{number}: full_bats_suite")
            if (template_path not in OPTIONAL_CONTRIBUTOR_ENTRYPOINTS
                    and template_path not in OPTIONAL_CONTRIBUTOR_CODE_GUARDED
                    and OPTIONAL_CONTRIBUTOR_INSTRUCTION.search(line)
                    and not OPTIONAL_CONTRIBUTOR_CONDITION.search(line)):
                findings.append(f"{rel}:{number}: unconditional_contribute_command")
            for match in CLAUDE_SKILL_REFERENCE.finditer(line):
                name = match.group("name")
                if name.endswith(".md"):
                    name = name[:-3]
                if not (root / "templates" / "global" / "skills" / f"{name}.md").is_file():
                    findings.append(f"{rel}:{number}: unknown_global_skill:{name}")
            reported_slugs = set()
            for match in GITHUB_SLUG.finditer(line):
                candidate = normalize_slug(next(group for group in match.groups() if group))
                if candidate in ALLOWED_SLUGS or (slug and candidate == normalize_slug(slug)):
                    continue
                if candidate in reported_slugs:
                    continue
                reported_slugs.add(candidate)
                findings.append(f"{rel}:{number}: unknown_github_slug:{candidate}")
            if slug:
                repo_names = {PROJECT_REPO_NAME, slug_repo}
                for match in re.finditer(
                        rf"(?<![A-Za-z0-9._/~-])(?P<owner>[A-Za-z0-9][A-Za-z0-9-]*)/"
                        rf"(?P<repo>{'|'.join(re.escape(name) for name in sorted(repo_names))})"
                        rf"(?:\.git)?(?![\w.-])", line):
                    reference = f"{match.group('owner')}/{match.group('repo')}"
                    if reference != slug:
                        findings.append(f"{rel}:{number}: upstream_slug_mismatch:{reference}")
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

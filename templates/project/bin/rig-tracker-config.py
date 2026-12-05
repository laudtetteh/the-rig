#!/usr/bin/env python3
"""Read the project's issue tracker settings for Rig commands and hooks."""

import argparse
import json
import os
import re
import shlex
import stat
import subprocess
import sys
from pathlib import Path

PRESETS = {
    "linear": (r"[A-Z]+-[0-9]+", "ENG-123"),
    "trello": (r"trello:[^]]+", "trello:CARD-ID"),
    "gus": (r"W-[0-9]+", "W-1234567"),
}
KEYS = {"issue-tracking", "issue-ref-pattern", "issue-ref-example"}
# One definition of the documented per-commit/per-PR bypass. The commit-msg
# hook, the PR template, and `bin/rig doctor` all accept this standalone line;
# keep the acceptance in this helper so the three cannot drift (#931).
NO_ISSUE_BYPASS = re.compile(r"^# no-issue[ \t]*$", re.M)
# PR titles are not required to carry the commit-only [#N] suffix, so a linked
# PR is either a bracket ref or a close keyword in its title/body.
PR_REFERENCE = re.compile(r"(?i)(?:\[#\d+\]|\b(?:closes|fixes|resolves)\s+#\d+\b)")


def read_config(path):
    values = {}
    config_path = Path(path)
    if config_path.exists() or config_path.is_symlink():
        flags = os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW
        descriptor = os.open(config_path, flags)
        with os.fdopen(descriptor, "r") as handle:
            if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
                raise ValueError("CLAUDE.md must be a regular file")
            lines = handle.read().splitlines()
    else:
        lines = []
    for number, line in enumerate(lines, 1):
        match = re.match(r"^\s*([a-z][a-z-]*):\s*(.*?)\s*$", line, re.I)
        if not match or match.group(1).lower() not in KEYS:
            continue
        key = match.group(1).lower()
        if key in values:
            raise ValueError(f"duplicate {key} setting at line {number}")
        try:
            tokens = shlex.split(match.group(2), comments=True)
        except ValueError as exc:
            raise ValueError(f"invalid {key} setting at line {number}: {exc}") from exc
        if len(tokens) > 1:
            raise ValueError(f"{key} must contain one value at line {number}")
        values[key] = tokens[0] if tokens else ""

    tracker = values.get("issue-tracking", "github").lower()
    if not tracker or not re.fullmatch(r"[a-z][a-z0-9_-]*", tracker):
        raise ValueError("issue-tracking must be one tracker name")
    pattern = values.get("issue-ref-pattern") or PRESETS.get(tracker, ("", ""))[0]
    example = values.get("issue-ref-example") or PRESETS.get(tracker, ("", ""))[1]
    if tracker == "github":
        pattern, example = r"#[0-9]+", "#123"
    if tracker == "none":
        pattern, example = "", ""
    if pattern:
        check = subprocess.run(["grep", "-E", "-q", "-e", pattern],
                               input="", text=True, capture_output=True)
        if check.returncode == 2:
            raise ValueError(f"invalid issue-ref-pattern: {check.stderr.strip()}")
    return {"tracker": tracker, "pattern": pattern, "example": example}


def reference_valid(config, ref):
    if not ref or ref.strip() != ref or "\n" in ref or "\r" in ref:
        return False
    if config["tracker"] == "none":
        return False
    if config["tracker"] == "github":
        return bool(re.fullmatch(r"#[0-9]+", ref))
    if not config["pattern"]:
        return True
    expression = f"^({config['pattern']})$"
    return subprocess.run(["grep", "-E", "-q", "-e", expression],
                          input=ref + "\n", text=True).returncode == 0


def subject_has_ref(config, subject):
    if config["tracker"] == "none":
        return True
    if config["tracker"] == "github" and re.search(r"\(#[0-9]+\)", subject):
        return True
    return any(reference_valid(config, ref)
               for ref in re.findall(r"\[([^\]\n]+)\]", subject))


def has_no_issue_bypass(message):
    """True when the full text carries the documented standalone bypass line."""
    # Git normalises commit messages, but PR bodies arrive from the API with
    # whatever line endings the author used; accept CRLF too (#907 review).
    text = (message or "").replace("\r\n", "\n").replace("\r", "\n")
    return bool(NO_ISSUE_BYPASS.search(text))


def message_valid(config, message):
    """Commit validity: an issue ref in the subject, or a body bypass line."""
    if has_no_issue_bypass(message):
        return True
    subject = message.splitlines()[0] if message.splitlines() else ""
    return subject_has_ref(config, subject)


def pr_valid(config, pull_request):
    """PR validity: a linked title/body, or the documented body bypass line."""
    title = pull_request.get("title") or ""
    body = pull_request.get("body") or ""
    if has_no_issue_bypass(body):
        return True
    return bool(PR_REFERENCE.search(title + "\n" + body))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=("show", "validate-ref", "validate-subject",
                                           "validate-message", "validate-pr"))
    parser.add_argument("config")
    parser.add_argument("subject", nargs="?")
    args = parser.parse_args()
    try:
        config = read_config(args.config)
    except (OSError, ValueError, UnicodeError) as exc:
        print(f"ERROR: invalid tracker configuration: {exc}", file=sys.stderr)
        return 2
    if args.action == "show":
        print(json.dumps(config, sort_keys=True))
        return 0
    if args.action == "validate-message":
        # Full commit message on stdin: the subject carries the reference and
        # the body may carry the standalone # no-issue bypass (#931).
        valid = message_valid(config, sys.stdin.read())
    elif args.action == "validate-pr":
        try:
            pull_request = json.load(sys.stdin)
        except ValueError:
            print("ERROR: validate-pr expects one JSON object on stdin.", file=sys.stderr)
            return 2
        if not isinstance(pull_request, dict):
            print("ERROR: validate-pr expects one JSON object on stdin.", file=sys.stderr)
            return 2
        valid = pr_valid(config, pull_request)
    else:
        if args.subject is None:
            parser.error(f"{args.action} requires a value")
        valid = (reference_valid(config, args.subject) if args.action == "validate-ref"
                 else subject_has_ref(config, args.subject))
    if valid:
        return 0
    example = config["example"] or "TICKET-123"
    tracker_name = {"github": "GitHub", "gus": "GUS"}.get(
        config["tracker"], config["tracker"].title())
    if args.action == "validate-ref":
        print(f"ERROR: invalid {tracker_name} reference; expected {example}.", file=sys.stderr)
    elif args.action == "validate-pr":
        print(f"ERROR: Pull request must reference a {tracker_name} issue such as [{example}], "
              "or carry # no-issue as a line in its body.", file=sys.stderr)
    else:
        kind = "issue reference" if config["tracker"] == "github" else "reference"
        print(f"ERROR: Commit message must include a {tracker_name} {kind} such as [{example}]. "
              "Per-commit bypass: add # no-issue as a line in the commit body.", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Plain-text three-way merge fallback (issue #444 lane 444-C, issue #920).

The catch-all for any customized artifact with no known structure (shell
scripts, plain docs, anything not handled by merge-json.py, merge-toml.py, or
merge-frontmatter-markdown.py).

Resolved without conflict, in order:
  - current == incoming                             -> already converged
  - a trusted --base is given and current == base   -> only incoming changed, take incoming
  - a trusted --base is given and incoming == base  -> only current changed, take current
  - a trusted --base is given                       -> line-level three-way merge

The line-level step (issue #561) delegates to `git merge-file` rather than a
hand-rolled hunk-aligning algorithm. Originally this tool resolved only the
three whole-file cases above, because issue #444 lane 444-B never supplied a
base and guessing which side changed would silently discard either the user's
customization or the incoming Rig improvement. Now that
installer/resolve-historical-base.py proves a base by hash (issue #560), the
ambiguity is gone and standard diff3 semantics apply.

Issue #920 makes the merge *partial*: when `git merge-file` reports
conflicting hunks, every non-conflicting upstream hunk is still applied and
each conflicting hunk is resolved according to --conflicts:

  ours     (default)  keep the user's side of that hunk
  markers             write diff3 markers so the user can resolve in place
  ask                 prompt once per hunk (tty only); without a tty it
                      falls back to ours and reports that it did

The output file is written for a partial merge too. Exit code 0 means merged
(clean or partial) and 1 means refused with nothing written. Only a result
that genuinely cannot be produced refuses: no base, git unavailable, or git
itself failing.

Without a trusted base the old conservative behaviour is unchanged: any
difference between current and incoming is a conflict. The conflict report is
specific either way -- git's conflicting hunks (with base/ours/theirs and the
output line range) when a base was available, or every differing line range
between current and incoming (via difflib) when it was not, with
"no_base": true saying why.

Usage:
    merge-text3way.py --current <path> --incoming <path> --output <path> \
        [--base <path>] [--conflicts ours|markers|ask]

Prints one JSON report line to stdout (same shape as merge-json.py) and
exits 0 (merged, possibly partial), 1 (conflicts, nothing written), or 2
(I/O failure).
"""
import argparse
import difflib
import json
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from _convergence_common import (  # noqa: E402
    CONFLICT_MODES,
    DEFAULT_CONFLICT_MODE,
    merge_text_3way,
)

_SNIPPET_LIMIT = 200


def read_lines(path):
    if not path or not os.path.exists(path):
        return None
    # newline="" disables universal-newline translation. Without it a CRLF file
    # is read as LF and written back as LF, so a merge that changed nothing
    # would silently rewrite every line and still report a clean convergence.
    with open(path, encoding="utf-8", newline="") as handle:
        return handle.readlines()


def snippet(lines):
    text = "".join(lines)
    if len(text) > _SNIPPET_LIMIT:
        text = text[:_SNIPPET_LIMIT] + "..."
    return text


def line_conflicts(current_lines, incoming_lines):
    matcher = difflib.SequenceMatcher(None, current_lines, incoming_lines, autojunk=False)
    conflicts = []
    for tag, i1, i2, j1, j2 in matcher.get_opcodes():
        if tag == "equal":
            continue
        current_range = f"{i1 + 1}-{i2}" if i2 > i1 else f"{i1 + 1} (no local content)"
        incoming_range = f"{j1 + 1}-{j2}" if j2 > j1 else f"{j1 + 1} (removed upstream)"
        conflicts.append({
            "path": f"lines {current_range} (yours) vs {incoming_range} (incoming)",
            "current": snippet(current_lines[i1:i2]),
            "incoming": snippet(incoming_lines[j1:j2]),
        })
    return conflicts


def write_output(path, lines):
    directory = os.path.dirname(os.path.abspath(path)) or "."
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".rig-merge-text.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as handle:
            handle.writelines(lines)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base")
    parser.add_argument("--current", required=True)
    parser.add_argument("--incoming", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--conflicts", default=DEFAULT_CONFLICT_MODE,
                        choices=list(CONFLICT_MODES))
    args = parser.parse_args()

    try:
        base_lines = read_lines(args.base)
        current_lines = read_lines(args.current)
        incoming_lines = read_lines(args.incoming)
    except OSError as exc:
        print(json.dumps({"ok": False, "error": str(exc), "conflicts": []}))
        return 2

    if current_lines is None or incoming_lines is None:
        print(json.dumps({"ok": False, "error": "current/incoming file is unreadable", "conflicts": []}))
        return 2

    if current_lines == incoming_lines:
        merged_lines = current_lines
        partial = False
        conflicts = []
        meta = {"mode": args.conflicts, "fallback": ""}
    elif base_lines is not None and current_lines == base_lines:
        merged_lines = incoming_lines
        partial = False
        conflicts = []
        meta = {"mode": args.conflicts, "fallback": ""}
    elif base_lines is not None and incoming_lines == base_lines:
        merged_lines = current_lines
        partial = False
        conflicts = []
        meta = {"mode": args.conflicts, "fallback": ""}
    elif base_lines is not None:
        merged_text, conflicts, meta = merge_text_3way(
            "".join(base_lines),
            "".join(current_lines),
            "".join(incoming_lines),
            conflicts_mode=args.conflicts,
        )
        if merged_text is None:
            # git unavailable, git itself broke, or an unparseable marker
            # stream. Fall back to the difflib report so the refusal still
            # names every differing region.
            report = {
                "ok": False,
                "partial": False,
                "conflicts": line_conflicts(current_lines, incoming_lines),
                "mode": meta.get("mode", args.conflicts),
                "fallback": meta.get("fallback", ""),
                "reason": "line-level merge unavailable; nothing written",
            }
            print(json.dumps(report))
            return 1
        merged_lines = [merged_text]
        partial = bool(meta.get("partial"))
    else:
        report = {
            "ok": False,
            "partial": False,
            "conflicts": line_conflicts(current_lines, incoming_lines),
            "no_base": True,
            "mode": args.conflicts,
            "fallback": "",
            "reason": (
                "no trusted historical base; whole-file comparison only, so "
                "every difference is a conflict"
            ),
        }
        print(json.dumps(report))
        return 1

    write_output(args.output, merged_lines)
    report = {
        "ok": True,
        "partial": partial,
        "conflicts": conflicts,
        "mode": meta.get("mode", args.conflicts),
        "fallback": meta.get("fallback", ""),
    }
    print(json.dumps(report))
    return 0


if __name__ == "__main__":
    sys.exit(main())

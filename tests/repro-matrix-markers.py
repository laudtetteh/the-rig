#!/usr/bin/env python3
"""Seed a real hunk-level overlap for the reproducibility matrix's markers cell.

The markers cell exists to prove one thing the `conflict` cell (a whole-file
rewrite) cannot: when both the user and the incoming release edit the *same
lines*, `--conflicts=markers` writes resolvable diff3 markers in place, keeps
the user's block inside those markers, and still applies every upstream change
outside the conflicting hunk. Prescribing that shape from the workflow would
need a hardcoded file and line, which drifts with every release; this helper
derives it from the actual release pair instead.

Given the installed baseline file, its baseline template and the incoming
template, it:

1. diffs the baseline template against the incoming template line by line;
2. requires at least two separate changed blocks, so "the rest of the upstream
   change applies" is a real assertion and not a vacuous one;
3. replaces the first changed block in the *installed* file with a two-line
   user block that differs from both sides, producing a guaranteed overlap;
4. prints one JSON object naming the user block, one incoming line from the
   last changed block (the non-conflicting upstream evidence), and the line
   ranges it chose.

Rendering substitutes text within lines and never adds or removes lines, so the
baseline template's line numbers are valid for the installed file. That
assumption is checked, not assumed: a line-count mismatch fails loudly.

Exit codes: 0 success, 2 usage error, 1 a pair with no usable overlap.
"""

import argparse
import difflib
import json
import pathlib
import sys

# Words that must never appear in the seeded block: the workflow asserts the
# marker tokens at the same path, and a user block that contained one would
# make that assertion meaningless.
FORBIDDEN_IN_USER_BLOCK = ("<<<<<<<", "|||||||", "=======", ">>>>>>>")

USER_BLOCK = (
    "USER OVERLAP: keep this line",
    "USER OVERLAP: second kept line",
)

# Lines between the first and last changed block. git merge-file needs enough
# context separation to treat them as two hunks; 8 is comfortable.
MIN_BLOCK_GAP = 8


def read_lines(path):
    return pathlib.Path(path).read_text(encoding="utf-8").splitlines(keepends=True)


def changed_blocks(baseline, incoming):
    """Yield (i1, i2, j1, j2) for each non-equal block, in file order."""
    matcher = difflib.SequenceMatcher(a=baseline, b=incoming, autojunk=False)
    for tag, i1, i2, j1, j2 in matcher.get_opcodes():
        if tag != "equal":
            yield tag, i1, i2, j1, j2


def choose_blocks(baseline, incoming):
    blocks = list(changed_blocks(baseline, incoming))
    replacements = [b for b in blocks if b[0] == "replace" and b[2] > b[1] and b[4] > b[3]]
    if not replacements:
        return None
    first = replacements[0]
    # The last replacement must be far enough below the first block that git
    # treats it as a separate hunk, and must carry text the baseline lacks so
    # its presence in the merged file is evidence the upstream change landed.
    for candidate in reversed(replacements[1:]):
        if candidate[1] < first[2] + MIN_BLOCK_GAP:
            continue
        incoming_text = "".join(incoming[candidate[3]:candidate[4]])
        baseline_text = "".join(baseline)
        for line in reversed(incoming[candidate[3]:candidate[4]]):
            stripped = line.strip()
            if stripped and stripped not in baseline_text and stripped not in USER_BLOCK:
                return first, candidate, stripped
        if incoming_text and incoming_text not in baseline_text:
            return first, candidate, incoming_text.strip().splitlines()[0]
    return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--installed", required=True)
    parser.add_argument("--baseline-template", required=True)
    parser.add_argument("--incoming-template", required=True)
    parser.add_argument("--report", required=True)
    args = parser.parse_args()

    installed_path = pathlib.Path(args.installed)
    baseline = read_lines(args.baseline_template)
    incoming = read_lines(args.incoming_template)
    installed = read_lines(installed_path)

    if len(installed) != len(baseline):
        print(
            "installed file has %d lines but its baseline template has %d; "
            "rendering no longer preserves line numbers, so the derived "
            "overlap would target the wrong lines" % (len(installed), len(baseline)),
            file=sys.stderr,
        )
        return 1

    chosen = choose_blocks(baseline, incoming)
    if chosen is None:
        print(
            "the baseline/incoming pair has no first changed block with a "
            "separately applicable second block; the markers cell needs a "
            "release pair with at least two non-adjacent textual changes",
            file=sys.stderr,
        )
        return 1
    first, last, evidence = chosen
    _, i1, i2, _, _ = first

    for line in USER_BLOCK:
        if any(token in line for token in FORBIDDEN_IN_USER_BLOCK):
            print("internal error: user block contains a marker token", file=sys.stderr)
            return 2

    user_text = "".join(line + "\n" for line in USER_BLOCK)
    merged_lines = installed[:i1] + [user_text] + installed[i2:]
    installed_path.write_text("".join(merged_lines), encoding="utf-8")

    record = {
        "path": args.installed,
        "user_block": USER_BLOCK[0],
        "user_block_second_line": USER_BLOCK[1],
        "incoming_evidence": evidence,
        "first_block": {"baseline": [i1 + 1, i2], "incoming": [first[3] + 1, first[4]]},
        "last_block": {"baseline": [last[1] + 1, last[2]], "incoming": [last[3] + 1, last[4]]},
    }
    pathlib.Path(args.report).write_text(json.dumps(record, indent=2) + "\n")
    print("ok: %s lines %d-%d overlap; upstream evidence %r" % (args.installed, i1 + 1, i2, evidence))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

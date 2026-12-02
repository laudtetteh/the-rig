#!/usr/bin/env python3
"""Extract comparable sentence units from a brain template.

Used by tests/test_brain_injection_budget.bats (#798/#799) and to regenerate
tests/fixtures/brain-units-pre-798.txt. Two modes:

  live   strip HTML comments first (what a provider injects)
  raw    keep comments (what a human opens)

Units are: sentences for prose and list items (continuation lines joined, so
re-wrapping never changes them), one unit per table row, one unit per non-empty
fenced line, and one unit per blockquote paragraph. Headings and rules are
ignored because they carry no directive text.

Re-wrapping is deliberately invisible; rewording, deleting, or moving a unit
between live text and a comment is deliberately visible.
"""
import re
import sys

ITEM = re.compile(r"^\s*(?:[-*]|\d+[.)])\s+")
COMMENT = re.compile(r"<!--.*?-->", re.S)


def strip_comments(text):
    return COMMENT.sub(lambda match: "\n" * match.group(0).count("\n"), text)


def normalize(text):
    return re.sub(r"\s+", " ", text).strip()


def units(text, keep_comments):
    if keep_comments:
        # Keep the prose but drop the delimiters so a comment's first line is
        # not glued to "<!--" and still forms its own block.
        text = re.sub(r"<!--|-->", "\n", text)
    else:
        text = strip_comments(text)
    out = []
    block = []
    in_fence = False

    def flush():
        if not block:
            return
        joined = normalize(" ".join(block))
        del block[:]
        if not joined:
            return
        for part in re.split(r"(?<=[.!?])\s+", joined):
            part = normalize(part)
            if part:
                out.append(part)

    for raw in text.splitlines():
        line = raw.rstrip()
        stripped = line.strip()
        if stripped.startswith("```"):
            flush()
            in_fence = not in_fence
            continue
        if in_fence:
            if stripped:
                out.append(normalize(stripped))
            continue
        if not stripped:
            flush()
            continue
        if stripped.startswith("#"):
            flush()
            continue
        if re.fullmatch(r"-{3,}", stripped):
            flush()
            continue
        if stripped.startswith("|"):
            flush()
            if re.fullmatch(r"\|[\s:|-]+\|", stripped):
                continue
            out.append(normalize(stripped))
            continue
        if stripped.startswith(">"):
            block.append(stripped.lstrip("> ").strip())
            continue
        if ITEM.match(stripped):
            flush()
            block.append(ITEM.sub("", stripped))
            continue
        block.append(stripped)
    flush()
    return out


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ("live", "raw"):
        print(__doc__, file=sys.stderr)
        return 2
    keep_comments = sys.argv[1] == "raw"
    for path in sys.argv[2:]:
        with open(path, encoding="utf-8") as handle:
            for unit in units(handle.read(), keep_comments):
                print(unit)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

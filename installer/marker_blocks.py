"""Validate `rig:claude-target-only` marker blocks in canonical command text.

A marked block is a pair of HTML comments on their own lines:

    <!-- rig:claude-target-only:start -->
    ...text a non-Claude provider transform must leave verbatim...
    <!-- rig:claude-target-only:end -->

The block decides whether `.claude/commands/...` references are rewritten for
the target provider. A per-line toggle fails open: an unclosed start protects
everything to EOF, a nested start is closed by the first end, and a marker
shown inside a fenced example toggles a real block. This module parses the
markers once, fence-aware, and refuses anything it cannot interpret safely.

`generate-codex-skills.py` and `templates/project/bin/rig` carry mirrored
copies of this parser. They cannot import it: the Codex generator is replayed
standalone at historical tags, and `bin/rig` is installed without `installer/`.
Keep the three implementations aligned.
"""

from __future__ import annotations

import re


MARKER_START = "<!-- rig:claude-target-only:start -->"
MARKER_END = "<!-- rig:claude-target-only:end -->"
MARKER_TOKEN = "rig:claude-target-only:"

# CommonMark fences: up to three spaces, then three or more backticks or tildes.
_FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})")


class MarkerBlockError(ValueError):
    """A marked block that is unbalanced, nested, or not on its own line."""


def marker_block_lines(body: str, source: str = "input") -> set[int]:
    """Return the 0-based line indexes inside a marked block.

    Includes the two marker lines themselves. Markers inside a fenced code
    block are documentation, not structure, so they neither open nor close a
    block. Raises `MarkerBlockError` naming `source` and every offending line.
    """
    lines = body.split("\n")
    protected: set[int] = set()
    problems: list[str] = []
    fence: str | None = None
    fence_at: int | None = None
    opened_at: int | None = None

    for index, line in enumerate(lines):
        number = index + 1
        fence_match = _FENCE.match(line)
        if fence is not None:
            if opened_at is not None:
                protected.add(index)
            if (fence_match is not None
                    and fence_match.group(1)[0] == fence[0]
                    and len(fence_match.group(1)) >= len(fence)):
                fence = None
                fence_at = None
            continue
        if fence_match is not None:
            if opened_at is not None:
                protected.add(index)
            fence = fence_match.group(1)
            fence_at = number
            continue

        stripped = line.strip()
        if MARKER_TOKEN not in line:
            if opened_at is not None:
                protected.add(index)
            continue

        if stripped == MARKER_START:
            if opened_at is not None:
                problems.append(
                    f"{source}:{number}: nested marker start "
                    f"(block opened at line {opened_at} is still open)")
            else:
                opened_at = number
            protected.add(index)
        elif stripped == MARKER_END:
            if opened_at is None:
                problems.append(
                    f"{source}:{number}: marker end without a matching start")
            else:
                opened_at = None
            protected.add(index)
        else:
            problems.append(
                f"{source}:{number}: marker must be on a line by itself")

    if opened_at is not None:
        problems.append(f"{source}:{opened_at}: marker start is never closed")
    if fence_at is not None:
        problems.append(
            f"{source}:{fence_at}: code fence is never closed "
            "(markers after it cannot be trusted as structure)")

    if problems:
        raise MarkerBlockError(
            "invalid provider marker block:\n  " + "\n  ".join(problems))
    return protected

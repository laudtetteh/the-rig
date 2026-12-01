#!/usr/bin/env python3
"""Fail when a tracked file contains a merge conflict marker.

A merge resolution that keeps the closing marker commits ">>>>>>> <ref>" into
the tree. Nothing else in the suite parses prose or the changelog, so a marker
is valid text to every other check.

Usage:
    python3 installer/check-conflict-markers.py [repo-root]

Exit 0 when clean, 1 when a marker is found, 2 on a usage or git error.
"""

import subprocess
import sys

MARKERS = ("<<<<<<< ", ">>>>>>> ", "||||||| ")


def main() -> int:
    if len(sys.argv) > 2:
        print("usage: check-conflict-markers.py [repo-root]", file=sys.stderr)
        return 2
    root = sys.argv[1] if len(sys.argv) > 1 else "."
    try:
        files = subprocess.run(
            ["git", "-C", root, "ls-files", "-z"],
            capture_output=True, text=True, check=True,
        ).stdout.split("\0")
    except (OSError, subprocess.SubprocessError) as error:
        print(f"check-conflict-markers: git ls-files failed: {error}", file=sys.stderr)
        return 2

    hits = []
    for rel in filter(None, files):
        try:
            with open(f"{root}/{rel}", "r", encoding="utf-8", errors="replace") as handle:
                for number, line in enumerate(handle, 1):
                    if line.startswith(MARKERS):
                        hits.append(f"{rel}:{number}: {line.rstrip()[:120]}")
        except OSError:
            continue

    if hits:
        print("conflict markers found in tracked files:", file=sys.stderr)
        for hit in hits:
            print(f"  {hit}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

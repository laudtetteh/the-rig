#!/usr/bin/env python3
"""Compare two install roots for path independence (A4, #928).

The reproducibility matrix proves that one root converges and then stops
changing. It cannot prove that the same inputs installed into two different
absolute roots produce the same tree, because the per-cell digest is
root-relative and stays inside one root. This script supplies the missing
comparison: build a canonical digest per root and require the digests to match.

Normalization, not an allowlist:

* every occurrence of the root's literal and physical path becomes ``<TARGET>``;
* every occurrence of the Rig root's literal and physical path becomes
  ``<RIG_DIR>`` (both forms, longest first, because macOS ``/var`` is
  ``/private/var`` and the installer records whichever it was given);
* the recorded run timestamp in ``.rig/.rig-state.json`` becomes
  ``<RUN_TIMESTAMP>``. It is wall-clock input, not a path, and two cells never
  run at the same second. Every other field in that file still participates, so
  a state divergence is still caught.

The digest record per regular file is ``<mode & 0777>\0<relpath>\0<sha256>``
over the normalized bytes, sorted by relpath under ``LC_ALL=C``. The mode is in
the record because executable-bit drift is a real reproducibility defect.

Run-local evidence is excluded exactly as the per-cell digest excludes it:
``.git/``, every ``.rig-backup``/``upgrade-reports``/``upgrade-conflicts``/
``session`` directory.

Usage:
    repro-matrix-path-pair.py --root-a A --root-b B [--rig-root-a R] \
        [--rig-root-b R] [--out path-pair.json]
"""

import argparse
import hashlib
import json
import os
import pathlib
import re
import stat
import sys

TARGET = "<TARGET>"
RIG_DIR = "<RIG_DIR>"
RUN_TIMESTAMP = "<RUN_TIMESTAMP>"
EXCLUDED_DIRS = {
    ".git",
    ".rig-backup",
    "upgrade-reports",
    "upgrade-conflicts",
    "session",
}
STATE_FILE = ".rig/.rig-state.json"
TIMESTAMP = re.compile(r'"last_successful_run"\s*:\s*"[^"]*"')
PATCH = '"last_successful_run":"%s"' % RUN_TIMESTAMP


class PairError(Exception):
    """A root or argument makes the comparison meaningless."""


def root_forms(path):
    """Return the literal and physical forms of ``path``, longest first."""
    literal = str(pathlib.Path(path).absolute()).rstrip("/")
    try:
        physical = os.path.realpath(literal).rstrip("/")
    except OSError:
        physical = literal
    forms = {literal, physical}
    forms.discard("")
    return sorted(forms, key=len, reverse=True)


def substitution_pairs(root_a, root_b):
    pairs = []
    for path in (root_a, root_b):
        for form in root_forms(path):
            pairs.append((form.encode(), TARGET.encode()))
    return pairs


def normalize(data, pairs):
    for literal, placeholder in pairs:
        data = data.replace(literal, placeholder)
    return data


def collect(root):
    """Map relpath -> (mode, normalized sha256) for every regular file."""
    root = pathlib.Path(root)
    if not root.is_dir():
        raise PairError(f"root does not exist: {root}")
    records = {}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(name for name in dirnames if name not in EXCLUDED_DIRS)
        for name in sorted(filenames):
            path = pathlib.Path(dirpath) / name
            if path.is_symlink() or not path.is_file():
                continue
            rel = path.relative_to(root).as_posix()
            mode = stat.S_IMODE(path.lstat().st_mode) & 0o777
            records[rel] = (mode, path.read_bytes())
        # os.walk may descend into excluded dirs only if they were present in
        # dirnames; the slice above prevents that.
    return records


def canonical(root, pairs):
    records = collect(root)
    canonical_records = {}
    for rel, (mode, data) in records.items():
        data = normalize(data, pairs)
        if rel == STATE_FILE:
            data = TIMESTAMP.sub(PATCH, data.decode("utf-8", "surrogateescape")) \
                .encode("utf-8", "surrogateescape")
        canonical_records[rel] = (mode, hashlib.sha256(data).hexdigest())
    lines = [
        "%04o\0%s\0%s" % (mode, rel, digest)
        for rel, (mode, digest) in sorted(canonical_records.items())
    ]
    digest = hashlib.sha256("\n".join(lines).encode()).hexdigest()
    return canonical_records, digest


def compare(root_a, root_b, rig_root_a=None, rig_root_b=None):
    if os.path.realpath(root_a) == os.path.realpath(root_b):
        raise PairError("the two roots are the same path; A4 compares two roots")
    pairs = substitution_pairs(root_a, root_b)
    if rig_root_a:
        pairs += [(form.encode(), RIG_DIR.encode()) for form in root_forms(rig_root_a)]
    if rig_root_b:
        pairs += [(form.encode(), RIG_DIR.encode()) for form in root_forms(rig_root_b)]
    # Longest first across all pairs, so a root that contains another root is
    # replaced before its prefix is.
    pairs.sort(key=lambda pair: len(pair[0]), reverse=True)

    a, digest_a = canonical(root_a, pairs)
    b, digest_b = canonical(root_b, pairs)

    differing = []
    for rel in sorted(set(a) | set(b)):
        if rel not in a:
            differing.append({"path": rel, "difference": "missing from root-a"})
        elif rel not in b:
            differing.append({"path": rel, "difference": "missing from root-b"})
        elif a[rel][0] != b[rel][0]:
            differing.append({
                "path": rel,
                "difference": "mode %04o vs %04o" % (a[rel][0], b[rel][0]),
            })
        elif a[rel][1] != b[rel][1]:
            differing.append({
                "path": rel,
                "difference": "normalized content %s vs %s"
                % (a[rel][1][:12], b[rel][1][:12]),
            })

    return {
        "status": "path-independent" if not differing else "path-dependent",
        "digest_a": digest_a,
        "digest_b": digest_b,
        "root_a": {
            "literal": str(pathlib.Path(root_a).absolute()),
            "physical": os.path.realpath(root_a),
            "files": len(a),
        },
        "root_b": {
            "literal": str(pathlib.Path(root_b).absolute()),
            "physical": os.path.realpath(root_b),
            "files": len(b),
        },
        "rig_root_a": rig_root_a,
        "rig_root_b": rig_root_b,
        "normalized": [TARGET, RIG_DIR, RUN_TIMESTAMP],
        "differing": differing,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root-a", required=True)
    parser.add_argument("--root-b", required=True)
    parser.add_argument("--rig-root-a")
    parser.add_argument("--rig-root-b")
    parser.add_argument("--out", help="write the comparison record as JSON")
    args = parser.parse_args()

    try:
        record = compare(
            args.root_a, args.root_b, args.rig_root_a, args.rig_root_b
        )
    except PairError as exc:
        print(f"path-pair check cannot run: {exc}", file=sys.stderr)
        return 2

    if args.out:
        pathlib.Path(args.out).write_text(json.dumps(record, indent=2) + "\n")

    if record["differing"]:
        for entry in record["differing"]:
            print(f"path-dependent: {entry['path']}: {entry['difference']}",
                  file=sys.stderr)
        print(
            "digests differ: %s (root-a) vs %s (root-b)"
            % (record["digest_a"][:12], record["digest_b"][:12]),
            file=sys.stderr,
        )
        return 1

    print(
        "ok: path-independent %s (%d files, root-a %s, root-b %s)"
        % (
            record["digest_a"][:16],
            record["root_a"]["files"],
            record["root_a"]["physical"],
            record["root_b"]["physical"],
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

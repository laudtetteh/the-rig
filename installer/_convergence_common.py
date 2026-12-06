#!/usr/bin/env python3
"""Shared three-way / structure-aware merge primitive (issue #444, lane 444-C).

Not a standalone CLI -- imported by merge-json.py, merge-toml.py, and
merge-frontmatter-markdown.py. Kept in its own module purely so the same
algorithm is exercised identically by every structure-aware merge helper
rather than re-implemented per format.

A trusted base is available since issue #560
(installer/resolve-historical-base.py). `merge_dict()` still accepts an empty
base mapping and degrades gracefully without one: a key present on both sides
with differing values is reported as a conflict rather than guessed, per the
"when in doubt, report a conflict" policy.

`merge_text_3way()` (below) adds the line-level counterpart for content that
has no key structure to merge on -- Markdown prose bodies and shell scripts.
Issue #561: a trusted base alone converged only 1 of the 16 files blocking a
real downstream rollout, because treating a whole body as one atomic value
means "both sides touched this file anywhere" is always a conflict. Line-level
merging raises that to 5, with the remaining 11 being genuine overlapping
edits.

Issue #920: a line-level conflict no longer refuses the whole file. When git
reports conflicting hunks, the non-conflicting upstream hunks are still
applied and each conflicting hunk is resolved per `conflicts_mode`:

  ours (default when not interactive)  keep the user's side of the block
  markers                              emit resolvable diff3 markers in place
  ask                                  prompt once per block (tty only);
                                       falls back to ours and says so

The result is a partial merge: `(merged_text, conflicts, meta)` with
`conflicts` non-empty and `meta["partial"] True`. A partial merge is success,
not a skip -- it is the difference between "you lost every upstream change
because one hunk overlapped" and "you have one block to review".

Issue #927 extends the same rule to key-structured documents (JSON, TOML,
frontmatter) through `merge_dict_partial()`: a conflicting key keeps the
user's value instead of refusing the whole document, so every non-conflicting
upstream key is still applied. That is the documented replacement for #923's
"structured helpers stay whole-file" rule. Structured callers pass their own
`--conflicts` mode:

  ours (default)  keep the user's value for that key
  ask             prompt once per key (tty only); falls back to ours and says so
  markers         not meaningful for a key/value document; treated as ours
                  with a `fallback` note rather than inventing a marker syntax

A document is only refused whole when it cannot be parsed on one side, or when
no trusted base is available (the #923 no-base rule is unchanged).

Algorithm (per key, across the union of base/current/incoming keys):
  current == incoming            -> take that value (already converged)
  current == base                -> only incoming changed -> take incoming
  incoming == base                -> only current changed -> take current
  otherwise                      -> both sides changed it differently -> conflict

A MISSING key is treated as just another distinct value, so the same four
rules also cover additions and deletions correctly:
  - a key only incoming added (missing from base and current) is adopted
  - a key only current added (missing from base and incoming) is preserved
  - a key the user deleted that incoming left alone stays deleted
  - a key the user deleted that incoming also changed is a conflict
"""

import os
import re
import subprocess
import sys
import tempfile

MISSING = object()

CONFLICT_MODES = ("ours", "markers", "ask")
DEFAULT_CONFLICT_MODE = "ours"

_CONFLICT_START = re.compile(r"^<{7}(?: |$)")
_CONFLICT_BASE = re.compile(r"^\|{7}(?: |$)")
_CONFLICT_MID = re.compile(r"^={7}$")
_CONFLICT_END = re.compile(r"^>{7}(?: |$)")
_SNIPPET_LIMIT = 200


def _snippet_text(text):
    if len(text) > _SNIPPET_LIMIT:
        text = text[:_SNIPPET_LIMIT] + "..."
    return text


def _split_merge_output(merged_text):
    """Split git's diff3-marked output into ordered text/conflict segments.

    Each conflict carries all three sides plus its verbatim marker block, so a
    later resolver can emit ours, upstream, or the original markers without
    re-running the merge. Returns None when a marker block is unterminated --
    a malformed stream must never be silently rewritten.
    """
    segments = []
    pending = []
    state = None
    ours, base, theirs, raw = [], [], [], []

    for line in merged_text.splitlines(keepends=True):
        stripped = line.rstrip("\n")
        if state is None:
            if _CONFLICT_START.match(stripped):
                if pending:
                    segments.append(("text", "".join(pending)))
                    pending = []
                state = "ours"
                ours, base, theirs, raw = [], [], [], [line]
                continue
            pending.append(line)
            continue
        raw.append(line)
        # `not state` is impossible here, but a stray marker inside an open
        # block must stay data: this repo ships docs that literally contain
        # conflict-marker examples, and restarting the block there would both
        # corrupt the output and invent a phantom conflict.
        if _CONFLICT_BASE.match(stripped):
            state = "base"
            continue
        if _CONFLICT_MID.match(stripped):
            state = "theirs"
            continue
        if _CONFLICT_END.match(stripped):
            segments.append(("conflict", {
                "ours": "".join(ours),
                "base": "".join(base),
                "theirs": "".join(theirs),
                "markers": "".join(raw),
            }))
            state = None
            continue
        if state == "ours":
            ours.append(line)
        elif state == "base":
            base.append(line)
        else:
            theirs.append(line)

    if state is not None:
        return None
    if pending:
        segments.append(("text", "".join(pending)))
    return segments


def _prompt_conflict(index, conflict, stream):
    """Ask for one conflict block's resolution on a real terminal.

    Returns "ours", "theirs", or "markers". EOF (a closed stdin) takes the
    documented non-interactive default instead of spinning.
    """
    stream.write("\n--- %s conflict %d ---\n" % ("merge", index))
    for title, text in (("base", conflict["base"]),
                        ("yours", conflict["ours"]),
                        ("incoming", conflict["theirs"])):
        stream.write("[%s]\n" % title)
        stream.write(text if text.endswith("\n") else text + "\n")
    while True:
        stream.write("  keep (m)ine / take (u)pstream / keep mar(k)ers: ")
        stream.flush()
        answer = sys.stdin.readline()
        if not answer:
            return "ours"
        choice = answer.strip().lower()[:1]
        if choice == "m":
            return "ours"
        if choice == "u":
            return "theirs"
        if choice == "k":
            return "markers"


def _resolve_segments(segments, mode, label, interactive):
    """Return (text, records, mode_used, fallback_note) for one merge result."""
    mode_used = mode
    fallback = ""
    if mode == "ask" and not interactive:
        mode_used = DEFAULT_CONFLICT_MODE
        fallback = (
            "ask requested but stdin is not a tty; conflicts kept yours "
            "(mode=ours)"
        )

    pieces = []
    records = []
    emitted_newlines = 0
    for kind, value in segments:
        if kind == "text":
            pieces.append(value)
            emitted_newlines += value.count("\n")
            continue
        index = len(records) + 1
        if mode_used == "ask":
            decision = _prompt_conflict(index, value, sys.stderr)
        else:
            decision = mode_used
        if decision == "theirs":
            chosen = value["theirs"]
        elif decision == "markers":
            chosen = value["markers"]
        else:
            decision = "ours"
            chosen = value["ours"]
        start_line = emitted_newlines + 1
        emitted_newlines += chosen.count("\n")
        end_line = max(start_line, emitted_newlines)
        pieces.append(chosen)
        records.append({
            "path": "%s hunk %d" % (label, index),
            "current": _snippet_text(value["ours"]),
            "incoming": _snippet_text(value["theirs"]),
            "base": _snippet_text(value["base"]),
            "lines": ("%d-%d" % (start_line, end_line)
                      if end_line > start_line else str(start_line)),
            "resolution": decision,
        })
    return "".join(pieces), records, mode_used, fallback


def merge_text_3way(base_text, current_text, incoming_text, label="lines",
                    conflicts_mode=DEFAULT_CONFLICT_MODE, interactive=None):
    """Line-level three-way merge. Returns `(merged_text, conflicts, meta)`.

    `merged_text` is None only when no merge could be attempted at all: no
    base, git unavailable, or git itself failed. Otherwise it is the merged
    result -- even when hunks conflicted, in which case those hunks were
    resolved per `conflicts_mode` and `conflicts` records each one.

    Delegates to `git merge-file`, deliberately. A hand-rolled hunk-aligning
    merge would be guessing at semantics it cannot verify, whereas git's
    implementation is the same one every developer already trusts for this
    exact operation -- and git is already a hard dependency of the installer.

    A base is required. Without one there is no way to know which side
    changed, so callers must keep using the conservative whole-file rules.
    """
    meta = {
        "partial": False,
        "mode": conflicts_mode,
        "mode_requested": conflicts_mode,
        "fallback": "",
        "conflicts": 0,
    }
    if base_text is None:
        return None, [], meta
    if conflicts_mode not in CONFLICT_MODES:
        meta["fallback"] = "unknown conflict mode %r; used ours" % (conflicts_mode,)
        conflicts_mode = DEFAULT_CONFLICT_MODE
        meta["mode"] = conflicts_mode
    if interactive is None:
        interactive = sys.stdin.isatty()

    workdir = tempfile.mkdtemp(prefix=".rig-merge3.")
    try:
        paths = {}
        for name, text in (
            ("current", current_text), ("base", base_text), ("incoming", incoming_text)
        ):
            paths[name] = os.path.join(workdir, name)
            # newline="" so line endings survive the round trip. Callers read
            # with universal newlines, so a CRLF file would otherwise come back
            # all-LF and be reported as a clean convergence while every single
            # line had in fact changed.
            with open(paths[name], "w", encoding="utf-8", newline="") as handle:
                handle.write(text)
        try:
            proc = subprocess.run(
                ["git", "merge-file", "-p", "--diff3",
                 "-L", "yours", "-L", "base", "-L", "incoming",
                 paths["current"], paths["base"], paths["incoming"]],
                capture_output=True,
            )
        except OSError:
            return None, [], meta  # git unavailable: caller falls back
        merged = proc.stdout.decode("utf-8", "replace")
        if proc.returncode == 0:
            return merged, [], meta
        # git merge-file returns the number of conflicts, or 255 on its own
        # failure (bad usage, unreadable input); a negative code means a
        # signal. Only a plausible conflict count is a real conflict --
        # reporting "these lines conflict" when the truth is "git broke" would
        # send the operator after the wrong problem.
        if proc.returncode < 0 or proc.returncode >= 255:
            return None, [], meta
        segments = _split_merge_output(merged)
        if segments is None:
            return None, [], meta
        resolved, records, mode_used, fallback = _resolve_segments(
            segments, conflicts_mode, label, interactive
        )
        meta["partial"] = True
        meta["mode"] = mode_used
        meta["fallback"] = fallback
        meta["conflicts"] = len(records)
        return resolved, records, meta
    finally:
        for name in ("current", "base", "incoming"):
            path = os.path.join(workdir, name)
            if os.path.exists(path):
                os.unlink(path)
        os.rmdir(workdir)


def merge_dict(base, current, incoming, path_prefix, conflicts,
               keep_current=False, conflicts_mode=DEFAULT_CONFLICT_MODE,
               interactive=None):
    """Return the merged dict for one base/current/incoming triple.

    `base`, `current`, and `incoming` are plain dicts (base may be `{}` when
    no trusted base is available). Values that are dicts on both `current`
    and `incoming` are merged recursively; every other value (str, list,
    int, bool, None, ...) is treated as an atomic leaf compared by equality.
    Conflicts are appended to `conflicts` as
    `{"path": "a.b.c", "current": <value-or-None>, "incoming": <value-or-None>}`
    and, by default, the key is omitted from the returned dict -- callers must
    treat any non-empty `conflicts` list as "do not apply this merge".

    `keep_current=True` is the #927 structured partial rule: a conflicting
    leaf keeps `current` (the user's value) in the returned dict instead of
    being omitted, and its conflict record gains `"resolution"`. `ours` keeps
    the current value, `ask` prompts per key on a tty, and `markers` is not a
    meaningful syntax for a key/value document so it is handled by the
    wrapper. With `keep_current` the merged dict is always safe to write; the
    conflicts list is the review surface, not a refusal.
    """
    merged = {}
    seen = set()
    ordered_keys = []
    for source in (current, incoming, base):
        for key in source.keys():
            if key not in seen:
                seen.add(key)
                ordered_keys.append(key)

    ask = keep_current and conflicts_mode == "ask"
    if ask and interactive is None:
        interactive = sys.stdin.isatty()

    for key in ordered_keys:
        b = base.get(key, MISSING)
        c = current.get(key, MISSING)
        i = incoming.get(key, MISSING)
        child_path = f"{path_prefix}.{key}" if path_prefix else str(key)

        if isinstance(c, dict) and isinstance(i, dict):
            sub_base = b if isinstance(b, dict) else {}
            merged[key] = merge_dict(
                sub_base, c, i, child_path, conflicts,
                keep_current=keep_current, conflicts_mode=conflicts_mode,
                interactive=interactive,
            )
            continue

        if c == i:
            if c is not MISSING:
                merged[key] = c
            continue
        if c == b:
            if i is not MISSING:
                merged[key] = i
            continue
        if i == b:
            if c is not MISSING:
                merged[key] = c
            continue
        record = {
            "path": child_path,
            "current": None if c is MISSING else c,
            "incoming": None if i is MISSING else i,
        }
        if not keep_current:
            conflicts.append(record)
            continue
        decision = "ours"
        if ask:
            decision = _prompt_structured_conflict(
                len(conflicts) + 1, child_path, c, i, sys.stderr
            )
        record["resolution"] = decision
        conflicts.append(record)
        if decision == "theirs":
            if i is not MISSING:
                merged[key] = i
        elif c is not MISSING:
            merged[key] = c
    return merged


def _describe_missing(value):
    return "(absent)" if value is MISSING else repr(value)


def _prompt_structured_conflict(index, path, current, incoming, stream):
    """Ask for one conflicting key's resolution on a real terminal.

    Returns "ours" or "theirs". EOF (a closed stdin) takes the documented
    non-interactive default instead of spinning.
    """
    stream.write("\n--- structured key conflict %d: %s ---\n" % (index, path))
    stream.write("  yours:    %s\n" % _describe_missing(current))
    stream.write("  incoming: %s\n" % _describe_missing(incoming))
    while True:
        stream.write("  keep (m)ine / take (u)pstream: ")
        stream.flush()
        answer = sys.stdin.readline()
        if not answer:
            return "ours"
        choice = answer.strip().lower()[:1]
        if choice == "u":
            return "theirs"
        if choice == "m":
            return "ours"


def merge_dict_partial(base, current, incoming, path_prefix, conflicts,
                       conflicts_mode=DEFAULT_CONFLICT_MODE, interactive=None):
    """#927 structured partial merge.

    Returns `(merged, meta)` where `merged` always contains every key whose
    merge can be determined and `conflicts` records each key that kept the
    user's value. `meta` carries the effective `mode` and a `fallback` note
    (markers requested, ask without a tty) exactly like `merge_text_3way()`.

    `markers` is deliberately not synthesized for key/value documents: there
    is no established marker syntax for JSON/TOML/frontmatter, and inventing
    one would make the file unparseable. It degrades to `ours` and says so.
    """
    meta = {"mode": conflicts_mode, "fallback": ""}
    mode = conflicts_mode
    if mode == "markers":
        mode = DEFAULT_CONFLICT_MODE
        meta["mode"] = mode
        meta["fallback"] = (
            "markers are not meaningful for structured files; "
            "conflicting keys kept yours"
        )
    elif mode == "ask":
        if interactive is None:
            interactive = sys.stdin.isatty()
        if not interactive:
            mode = DEFAULT_CONFLICT_MODE
            meta["mode"] = mode
            meta["fallback"] = (
                "ask requested but stdin is not a tty; "
                "conflicting keys kept yours (mode=ours)"
            )
    elif mode not in CONFLICT_MODES:
        mode = DEFAULT_CONFLICT_MODE
        meta["mode"] = mode
        meta["fallback"] = "unknown conflict mode %r; used ours" % (conflicts_mode,)
    merged = merge_dict(
        base, current, incoming, path_prefix, conflicts,
        keep_current=True, conflicts_mode=mode, interactive=interactive,
    )
    return merged, meta

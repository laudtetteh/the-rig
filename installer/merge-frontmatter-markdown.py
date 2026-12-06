#!/usr/bin/env python3
"""Frontmatter + prose three-way merge for command/process Markdown
(issue #444, lane 444-C; issue #927).

Targets files shaped like `.claude/commands/*.md`, `.claude/agents/*.md`,
and `.rig/processes/*.md`: an optional leading `---`-delimited flat YAML
frontmatter block (`key: value` lines only -- no nested mappings, lists, or
block scalars; this project has no YAML parser in its stdlib-only Python
dependency budget, see installer/merge-toml.py for the same constraint
applied to TOML) followed by a Markdown prose body.

Frontmatter keys merge structurally with the exact same rule as
installer/merge-json.py (see _convergence_common.py): a key customized on
one side and untouched on the other is kept; a key changed identically on
both sides converges silently; a key changed differently on both sides is a
conflict. Issue #927 makes that conflict partial rather than fatal: every
non-conflicting frontmatter key is applied, and a conflicting key keeps the
user's value (`ours`, or `--conflicts=ask` per key on a terminal). That
replaces #923's whole-block rule. The block is refused whole only when it
cannot be parsed as flat `key: value` lines on a side that has one -- a
half-merged block this tool did not fully understand would be a guess.

Comments and blank lines inside frontmatter are preserved: the merged block
is patched onto the current side's raw text, rewriting only keys whose value
actually changed and appending keys the merge added. An unchanged block is
emitted verbatim from whichever side it came from.

The prose body is merged line-level when a trusted --base is supplied
(issue #561, via `git merge-file` -- see merge_text_3way() in
_convergence_common.py). Overlapping edits to the same region are resolved
per --conflicts (ours by default, markers, or interactive ask) and reported
as a partial merge (issue #920).

Without a trusted base the old behaviour is unchanged: differing bodies are
reported as a conflict rather than guessed, never semantically merged.

Usage:
    merge-frontmatter-markdown.py --current <path> --incoming <path> \
        --output <path> [--base <path>] [--conflicts ours|markers|ask]

Prints one JSON report line to stdout (same shape as merge-json.py) and
exits 0 (merged, possibly partial), 1 (conflicts, nothing written), or 2
(I/O failure).
"""
import argparse
import json
import os
import re
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from _convergence_common import (  # noqa: E402
    CONFLICT_MODES,
    DEFAULT_CONFLICT_MODE,
    merge_dict,
    merge_dict_partial,
    merge_text_3way,
)

_KV_RE = re.compile(r'^([A-Za-z0-9_.\-]+):[ \t]?(.*)$')


def split_frontmatter(text):
    """Return (raw_frontmatter_body_or_None, body). raw excludes the '---'
    delimiter lines themselves; None means no frontmatter block is present."""
    lines = text.splitlines(keepends=True)
    if not lines or lines[0].rstrip("\n") != "---":
        return None, text
    end_index = None
    for idx in range(1, len(lines)):
        if lines[idx].rstrip("\n") == "---":
            end_index = idx
            break
    if end_index is None:
        # Unterminated frontmatter marker -- too ambiguous to trust; treat
        # the whole file as body-only rather than guess where it ends.
        return None, text
    return "".join(lines[1:end_index]), "".join(lines[end_index + 1:])


def parse_fields(raw):
    """Parse flat `key: value` lines. Returns a dict, or None if any
    non-blank/non-comment line doesn't match that exact shape (nested
    mappings, list items, block scalars, or indented continuation lines)."""
    fields = {}
    for line in raw.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if line[:1].isspace():
            return None  # indented line -- not a flat top-level key
        match = _KV_RE.match(line)
        if not match:
            return None
        fields[match.group(1)] = match.group(2).strip()
    return fields


def frontmatter_parts(text):
    """Return (raw_with_delimiters_or_None, parsed_dict_or_None, body)."""
    raw, body = split_frontmatter(text)
    if raw is None:
        return None, None, body
    return f"---\n{raw}---\n", parse_fields(raw), body


def load(path):
    if not path or not os.path.exists(path):
        return None, None, ""  # no base file: no frontmatter, empty body
    with open(path, encoding="utf-8") as handle:
        return frontmatter_parts(handle.read())


def build_struct(raw, parsed, body, use_dict):
    struct = {"body": body}
    if raw is not None:
        struct["frontmatter"] = parsed if use_dict else raw
    return struct


def patch_frontmatter(raw, fields, merged):
    """Apply a merged key dict to the raw frontmatter block, line by line.

    `raw` is the block as stored by frontmatter_parts(): it includes the
    `---` delimiter lines. Only a key whose parsed value actually changed is
    rewritten. Comments, blank lines, ordering, and the original spacing of
    untouched keys are kept. A key the merge removed is dropped; a key the
    merge added is appended inside the block, before the closing delimiter.
    """
    if raw is None:
        raw = ""
    fields = fields or {}
    lines = raw.splitlines(keepends=True)
    leading = []
    trailing = []
    if lines and lines[0].rstrip("\r\n") == "---":
        leading = [lines[0]]
        lines = lines[1:]
        if lines and lines[-1].rstrip("\r\n") == "---":
            trailing = [lines[-1]]
            lines = lines[:-1]
    out = []
    seen = set()
    for line in lines:
        stripped = line.strip()
        if stripped and not stripped.startswith("#") and not line[:1].isspace():
            match = _KV_RE.match(line.rstrip("\r\n"))
            if match:
                key = match.group(1)
                if key not in merged:
                    continue  # removed by the merge
                seen.add(key)
                if fields.get(key) == merged[key]:
                    out.append(line)
                else:
                    ending = "\r\n" if line.endswith("\r\n") else "\n"
                    out.append("%s: %s%s" % (key, merged[key], ending))
                continue
        out.append(line)
    missing = [key for key in merged if key not in seen]
    if missing:
        insert_at = len(out)
        while insert_at > 0 and not out[insert_at - 1].strip():
            insert_at -= 1
        if insert_at > 0 and not out[insert_at - 1].endswith("\n"):
            out[insert_at - 1] += "\n"
        additions = ["%s: %s\n" % (key, merged[key]) for key in missing]
        out[insert_at:insert_at] = additions
    return "".join(leading + out + trailing)


def render(struct):
    parts = []
    if "frontmatter" in struct:
        value = struct["frontmatter"]
        if isinstance(value, dict):
            parts.append("---\n")
            for key, val in value.items():
                parts.append(f"{key}: {val}\n")
            parts.append("---\n")
        else:
            parts.append(value)
    parts.append(struct.get("body", ""))
    return "".join(parts)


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
        base_raw, base_parsed, base_body = load(args.base)
        with open(args.current, encoding="utf-8") as handle:
            cur_raw, cur_parsed, cur_body = frontmatter_parts(handle.read())
        with open(args.incoming, encoding="utf-8") as handle:
            inc_raw, inc_parsed, inc_body = frontmatter_parts(handle.read())
    except OSError as exc:
        print(json.dumps({"ok": False, "error": str(exc), "conflicts": []}))
        return 2

    # Only trust field-level (dict) frontmatter merging when every side that
    # actually has a frontmatter block parsed cleanly. Otherwise fall back to
    # comparing the whole block verbatim on every side that has one, so a
    # dict never gets recursively merged against a raw string it can't
    # meaningfully be compared to. That fallback is a refusal, not a partial
    # guess (#927): an unparseable block is not syntax this tool can edit.
    sides_with_frontmatter = [
        (raw, parsed) for raw, parsed in ((base_raw, base_parsed), (cur_raw, cur_parsed), (inc_raw, inc_parsed))
        if raw is not None
    ]
    use_dict = bool(sides_with_frontmatter) and all(parsed is not None for _, parsed in sides_with_frontmatter)

    base_struct = build_struct(base_raw, base_parsed, base_body, use_dict)
    current_struct = build_struct(cur_raw, cur_parsed, cur_body, use_dict)
    incoming_struct = build_struct(inc_raw, inc_parsed, inc_body, use_dict)

    base_exists = bool(args.base) and os.path.exists(args.base)
    partial_ok = base_exists and use_dict

    conflicts = []
    if partial_ok:
        merged, meta = merge_dict_partial(
            base_struct, current_struct, incoming_struct, "", conflicts,
            conflicts_mode=args.conflicts,
        )
    else:
        merged = merge_dict(base_struct, current_struct, incoming_struct, "", conflicts)
        meta = {"mode": args.conflicts, "fallback": ""}

    # merge_dict compares the body as one atomic value, so any concurrent edit
    # to the document lands here as a single "body" conflict. With a trusted
    # base that is far too coarse: edits to different sections of the same file
    # merge cleanly line-level. Retry just the body, and resolve overlapping
    # hunks per --conflicts instead of refusing the whole file (issue #920).
    # Guard on the base FILE existing, not just on the flag being set: load()
    # returns an empty body for a missing path, which would be a fabricated
    # base rather than a trusted one.
    partial = False
    body_conflicts = [c for c in conflicts if c["path"] == "body"]
    if body_conflicts and args.base and os.path.exists(args.base):
        merged_body, hunks, body_meta = merge_text_3way(
            base_body, cur_body, inc_body, label="body",
            conflicts_mode=args.conflicts,
        )
        meta = body_meta
        if merged_body is not None:
            conflicts = [c for c in conflicts if c["path"] != "body"]
            merged["body"] = merged_body
            if hunks:
                # A partial body merge is success with conflicts, not a skip.
                conflicts = conflicts + hunks
                partial = True
        elif hunks:
            conflicts = [c for c in conflicts if c["path"] != "body"] + hunks

    # A prose body that still carries its atomic `body` conflict means the
    # line-level retry produced nothing usable (no base for the body, or git
    # merge-file unavailable). Writing the user's whole body and calling that
    # a successful partial merge would silently drop upstream prose edits, so
    # this refuses with nothing written.
    no_base_reason = (
        "no trusted historical base; a structured merge without one would be a guess"
    )
    unparseable_reason = (
        "structure-aware merge cannot partially edit an unparseable frontmatter block"
    )
    if any(entry["path"] == "body" for entry in conflicts):
        if not base_exists:
            body_reason = no_base_reason
        elif not use_dict:
            body_reason = unparseable_reason
        else:
            body_reason = (
                "prose body conflict remains and no line-level merge was possible "
                "(git merge-file unavailable); nothing written"
            )
        print(json.dumps({
            "ok": False,
            "partial": False,
            "conflicts": conflicts,
            "conflict_keys": [entry["path"] for entry in conflicts],
            "mode": "whole-file",
            "fallback": meta.get("fallback", ""),
            "no_base": not base_exists,
            "reason": body_reason,
        }))
        return 1

    # Only a real frontmatter key conflict is a structured partial. A prose
    # body hunk is the text-partial contract (#920) and must keep that label.
    structured_partial = partial_ok and any(
        entry["path"].startswith("frontmatter") for entry in conflicts
    )
    if conflicts and not partial and not structured_partial:
        refusal_mode = "whole-file" if not base_exists else meta.get("mode", args.conflicts)
        print(json.dumps({
            "ok": False,
            "partial": False,
            "conflicts": conflicts,
            "conflict_keys": [entry["path"] for entry in conflicts],
            "mode": refusal_mode,
            "fallback": meta.get("fallback", ""),
            "no_base": not base_exists,
            "reason": unparseable_reason if base_exists else no_base_reason,
        }))
        return 1
    if (partial and not partial_ok
            and any(entry["path"].startswith("frontmatter") for entry in conflicts)):
        # Defensive: an unresolved frontmatter conflict must never be written
        # alongside a partial body merge -- that would be a partial write of a
        # block this tool could not parse.
        print(json.dumps({
            "ok": False,
            "partial": False,
            "conflicts": conflicts,
            "conflict_keys": [entry["path"] for entry in conflicts],
            "mode": meta.get("mode", args.conflicts),
            "fallback": meta.get("fallback", ""),
            "no_base": not base_exists,
            "reason": "frontmatter conflict outranks a partial body merge",
        }))
        return 1

    # render()'s dict-mode reconstruction always drops any comment or blank
    # line inside the frontmatter block -- parse_fields() has to skip them
    # to build a dict at all, and there's no way back from a dict to the
    # comments that weren't stored in it. Retro-audit finding, PR #452: this
    # was unconditional, on every successful merge, silently discarding any
    # user-added frontmatter comment even when nothing about the actual
    # field values needed to change on that side. Reuse a side's raw text
    # verbatim when the merged fields are exactly that side's; otherwise
    # patch the current side's raw text so unrelated comments survive (#927).
    if use_dict and "frontmatter" in merged and isinstance(merged["frontmatter"], dict):
        if cur_parsed is not None and merged["frontmatter"] == cur_parsed and cur_raw is not None:
            merged["frontmatter"] = cur_raw
        elif inc_parsed is not None and merged["frontmatter"] == inc_parsed and inc_raw is not None:
            merged["frontmatter"] = inc_raw
        else:
            merged["frontmatter"] = patch_frontmatter(
                cur_raw, cur_parsed, merged["frontmatter"]
            )

    directory = os.path.dirname(os.path.abspath(args.output)) or "."
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".rig-merge-md.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(render(merged))
        os.replace(tmp, args.output)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)

    report = {
        "ok": True,
        "partial": partial or structured_partial,
        "conflicts": conflicts if (partial or structured_partial) else [],
        "mode": meta.get("mode", args.conflicts),
        "fallback": meta.get("fallback", ""),
    }
    if structured_partial:
        report["kind"] = "structured-partial"
        report["conflict_keys"] = [entry["path"] for entry in conflicts]
        report["reason"] = "key conflict; kept your value and applied every other incoming change"
    print(json.dumps(report))
    return 0


if __name__ == "__main__":
    sys.exit(main())

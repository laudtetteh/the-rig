#!/usr/bin/env python3
"""Best-effort section/key-aware TOML merge (issue #444, lane 444-C; #927).

`.gitleaks.toml` is the one real TOML file this project ships, and this
installer has no third-party dependency budget (Python 3.9 is the floor here
-- see this project's CLAUDE.md "Known gotchas" -- so `tomllib`, stdlib only
since 3.11, cannot be assumed). Rather than hand-roll a full TOML AST parser,
this is a line-oriented, best-effort merge:

  - The file is split into top-level blocks: an implicit root block (any
    content before the first `[table]`/`[[array-table]]` header), one block
    per `[table]` header, and one block per `[[array-table]]` occurrence.
    A header only counts if it starts at column 0 -- this deliberately
    excludes indented continuation lines of a multi-line array (real TOML
    table headers are conventionally unindented; this project's own
    .gitleaks.toml follows that convention).
  - `[[array-table]]` blocks are always treated as a single atomic value --
    merging array-of-tables entries by identity is out of scope for a
    best-effort tool and risky to get wrong silently.
  - A `[table]` block whose keys span multiple lines (the shipped
    .gitleaks.toml `[allowlist]` regex array is the canonical example) is
    likewise atomic: it is emitted whole from whichever side `ours` selected
    and never split mid-array.
  - The root block and each `[table]` block are parsed as flat `key = value`
    lines when EVERY non-blank/non-comment line matches that shape. A
    multi-line array or string breaks this (continuation lines don't match
    `key = value`), which is expected and safe: that block just falls back
    to being compared as one atomic block instead of per-key. This is
    exactly what happens to .gitleaks.toml's own `[allowlist]` block (its
    `paths`/`regexes` arrays span multiple lines).
  - Merging otherwise follows the exact same three-way rule as
    installer/merge-json.py (see _convergence_common.py).
  - A block/key left completely unchanged by the merge is emitted using its
    original raw text (comments and formatting preserved). A block the merge
    changed is patched line-by-line from the side whose text is being kept:
    only the keys whose value actually changed are rewritten, comments and
    blank lines survive, and only a key with no original line is appended.
    A block that cannot be patched (it is atomic raw text) is emitted
    verbatim from whichever side `ours` selected.

Issue #927: a key conflict no longer refuses the whole file. Every
non-conflicting key is applied and a conflicting key keeps the user's value
(`ours`), so comments and the unrelated upstream improvements both survive.
`--conflicts=markers` is not a meaningful syntax for TOML and degrades to
`ours` with a `fallback` note. The no-base rule is unchanged: without a
trusted base the file is refused whole, because there is no way to tell which
side changed a key.

Input that is not valid TOML is refused (exit 2) rather than guessed at, and
the rendered document is validated again before it is written so a malformed
result can never reach disk. Validation is the subset this tool understands:
balanced quotes/brackets across lines and no duplicate `[table]` headers.

Usage:
    merge-toml.py --current <path> --incoming <path> --output <path> \
        [--base <path>] [--conflicts ours|markers|ask]

Prints one JSON report line to stdout (same shape as merge-json.py) and
exits 0 (merged, possibly partial), 1 (no trusted base: nothing written), or
2 (I/O failure or invalid TOML).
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
)

_HEADER_RE = re.compile(r'^\[(\[?)([^\[\]]+)\]?\]\s*(#.*)?\s*$')
_KV_RE = re.compile(r'^\s*([A-Za-z0-9_.\-]+)\s*=\s*(.+?)\s*$')
_ROOT = "__root__"


def parse_blocks(text):
    """Split TOML text into an ordered {block_name: raw_text} mapping.

    `raw_text` for a named block includes its own header line, so it can be
    emitted verbatim with no extra bookkeeping. Array-table occurrences are
    disambiguated as `name#0`, `name#1`, ...

    A line that starts with `[` while inside a multi-line string is string
    data, not a header: `.gitleaks.toml`-style regex arrays legitimately
    contain one. `analyze_toml()` identifies those lines so this splitter
    does not create a phantom block from them.
    """
    _error, inside = analyze_toml(text)
    order = []
    blocks = {}
    array_counts = {}
    current_name = _ROOT
    current_lines = []

    def flush():
        blocks[current_name] = "".join(current_lines)
        order.append(current_name)

    for number, line in enumerate(text.splitlines(keepends=True)):
        if line.startswith("[") and number not in inside:
            match = _HEADER_RE.match(line.rstrip("\n"))
            if match:
                flush()
                is_array = bool(match.group(1))
                name = match.group(2).strip()
                if is_array:
                    array_counts[name] = array_counts.get(name, -1) + 1
                    current_name = f"{name}#{array_counts[name]}"
                else:
                    current_name = name
                current_lines = [line]
                continue
        current_lines.append(line)
    flush()
    return order, blocks


def parse_simple_fields(body_text):
    """Parse a block body as flat `key = value` lines. Returns a dict, or
    None if any non-blank/non-comment line doesn't match that exact shape."""
    fields = {}
    for line in body_text.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or stripped.startswith("["):
            continue
        match = _KV_RE.match(line)
        if not match:
            return None
        fields[match.group(1)] = match.group(2)
    return fields


def analyze_toml(text):
    """Return `(error, multiline_string_lines)` for a best-effort TOML scan.

    `error` is a reason the text cannot be TOML, or "". This is not a full
    TOML parser. It catches the failure classes a line-oriented editor can
    actually create or must not paper over: unterminated strings (single,
    double, and triple-quoted), unbalanced `[]`/`{}` across lines, and stray
    closing brackets. Comments are skipped so a `#` or bracket inside one is
    never mistaken for syntax, and bracket characters inside strings are
    ignored.

    `multiline_string_lines` is the set of zero-based line numbers whose line
    *starts* inside a `'''`/`\"\"\"` block. Both the duplicate-table check and
    the block splitter need it: a TOML regex or literal string can legally
    contain a line that starts with `[name]` (the shipped .gitleaks.toml regex
    fixture does exactly that), and treating it as a real header would either
    refuse a valid file or split one block into two.
    """
    index = 0
    length = len(text)
    state = None  # None, "'", '"', "'''", '"""'
    depth = 0
    line = 0
    at_line_start = True
    inside = set()
    while index < length:
        if at_line_start:
            if state in ("'''", '"""'):
                inside.add(line)
            at_line_start = False
        if state in ("'''", '"""'):
            if text.startswith(state, index):
                index += 3
                state = None
                continue
            if text[index] == "\n":
                line += 1
                at_line_start = True
            index += 1
            continue
        if state in ("'", '"'):
            char = text[index]
            if char == "\\" and state == '"':
                index += 2
                continue
            if char == state:
                state = None
            elif char == "\n":
                line += 1
                at_line_start = True
            index += 1
            continue
        char = text[index]
        if char == "#":
            newline = text.find("\n", index)
            if newline == -1:
                index = length
            else:
                line += 1
                at_line_start = True
                index = newline + 1
            continue
        if text.startswith("'''", index) or text.startswith('"""', index):
            state = text[index:index + 3]
            index += 3
            continue
        if char in "'\"":
            state = char
            index += 1
            continue
        if char in "[{":
            depth += 1
            index += 1
            continue
        if char in "]}":
            depth -= 1
            if depth < 0:
                return "unbalanced closing %r" % char, inside
            index += 1
            continue
        if char == "\n":
            line += 1
            at_line_start = True
            index += 1
            continue
        index += 1
    if state:
        return "unterminated string", inside
    if depth:
        return "unbalanced brackets", inside
    return "", inside


def validate_toml(text):
    """Return a human-readable reason the text is not usable TOML, or ""."""
    error, inside = analyze_toml(text)
    if error:
        return error
    seen = set()
    for number, line in enumerate(text.splitlines()):
        if number in inside:
            continue  # a `[name]` line inside a multi-line string is data
        match = _HEADER_RE.match(line.rstrip("\r\n"))
        if not match or match.group(1):
            continue  # not a header, or an array-table occurrence
        name = match.group(2).strip()
        if name in seen:
            return "duplicate table [%s]" % name
        seen.add(name)
    return ""


def block_body(raw_text, name):
    """Strip a named block's own header line off its raw text (root has none)."""
    if name == _ROOT:
        return raw_text
    lines = raw_text.splitlines(keepends=True)
    return "".join(lines[1:]) if lines else ""


def normalize_trailing_blank_lines(text):
    """Collapse a block's trailing blank lines to at most one newline for
    COMPARISON purposes only. A block that gains a new sibling immediately
    after it (the common case: a whole new [table] appended at file end)
    picks up the blank line that used to separate it from EOF -- without
    this, that block would look "changed" on whichever side has the new
    sibling even though nothing inside the block itself changed. Callers
    that need the true original text for rendering must keep using the
    unnormalized raw block, not this."""
    stripped = text.rstrip("\n")
    if not text:
        return text
    return stripped + "\n"


def load(path):
    if not path or not os.path.exists(path):
        return [], {}
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    return parse_blocks(text)


def struct_for(order, blocks, other_orders_blocks):
    """Build the {block_name: dict-of-keys-or-raw-text} structure used for
    merging. A named (non-array-table) block is represented as a dict only
    when EVERY side that has that same block name also parses it cleanly --
    otherwise every side falls back to that block's raw text, so a parsed
    dict is never recursively compared against a raw string."""
    struct = {}
    for name in order:
        if "#" in name:  # array-table occurrence: always atomic
            struct[name] = normalize_trailing_blank_lines(blocks[name])
            continue
        body = block_body(blocks[name], name)
        parsed = parse_simple_fields(body)
        agrees = True
        for other_blocks in other_orders_blocks:
            if name in other_blocks and "#" not in name:
                other_body = block_body(other_blocks[name], name)
                if parse_simple_fields(other_body) is None:
                    agrees = False
                    break
        struct[name] = parsed if (parsed is not None and agrees) else normalize_trailing_blank_lines(blocks[name])
    return struct


def render_block(name, value):
    if isinstance(value, str):
        return value  # raw text, already includes its own header if any
    lines = [] if name == _ROOT else [f"[{name}]\n"]
    for key, val in value.items():
        lines.append(f"{key} = {val}\n")
    return "".join(lines)


def patch_block(name, raw_text, fields, merged):
    """Apply a merged dict to one block's original text, line by line.

    Only a key whose value actually changed is rewritten, so comments, blank
    lines, and the original spacing of every untouched key survive. A key the
    merge removed is dropped; a key the merge added is appended before the
    block's trailing blank lines.
    """
    body = block_body(raw_text, name)
    header = raw_text[:len(raw_text) - len(body)]
    out = []
    seen = set()
    for line in body.splitlines(keepends=True):
        stripped = line.strip()
        if stripped and not stripped.startswith("#") and not stripped.startswith("["):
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
                    out.append("%s = %s%s" % (key, merged[key], ending))
                continue
        out.append(line)
    missing = [key for key in merged if key not in seen]
    if missing:
        insert_at = len(out)
        while insert_at > 0 and not out[insert_at - 1].strip():
            insert_at -= 1
        # A block whose last line has no trailing newline (a hand-edited file
        # or a fixture) would otherwise concatenate the new key onto it:
        # `title = "x"other = 1`. Terminate the previous line first -- including
        # the header when the block body is empty.
        if insert_at == 0 and header and not header.endswith("\n"):
            header += "\n"
        if insert_at > 0 and not out[insert_at - 1].endswith("\n"):
            out[insert_at - 1] += "\n"
        additions = ["%s = %s\n" % (key, merged[key]) for key in missing]
        out[insert_at:insert_at] = additions
    return header + "".join(out)


def render_final(name, merged_value, current_blocks, incoming_blocks, current_struct, incoming_struct):
    """Prefer emitting a side's original raw text (comments/formatting
    intact) whenever the merge result for this block is identical to that
    side's own value. A dict block the merge changed is always patched onto
    the current side's text when one exists, so a comment the user added
    inside that block survives even when every value happens to come from
    upstream; the incoming side's text is the fallback for a block that is
    new locally. Only a block with no usable source text is regenerated."""
    if (isinstance(merged_value, dict)
            and name in current_struct and isinstance(current_struct[name], dict)
            and name in current_blocks):
        return patch_block(name, current_blocks[name], current_struct[name], merged_value)
    if isinstance(merged_value, dict):
        if (name in incoming_struct and isinstance(incoming_struct[name], dict)
                and name in incoming_blocks):
            return patch_block(name, incoming_blocks[name], incoming_struct[name], merged_value)
    if name in current_struct and current_struct[name] == merged_value and name in current_blocks:
        return current_blocks[name]
    if name in incoming_struct and incoming_struct[name] == merged_value and name in incoming_blocks:
        return incoming_blocks[name]
    return render_block(name, merged_value)


def read_text(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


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
        base_text = None
        if args.base and os.path.exists(args.base):
            base_text = read_text(args.base)
        current_text = read_text(args.current)
        incoming_text = read_text(args.incoming)
    except OSError as exc:
        print(json.dumps({"ok": False, "error": str(exc), "conflicts": []}))
        return 2

    for label, text in (("base", base_text), ("current", current_text),
                        ("incoming", incoming_text)):
        if text is None:
            continue
        error = validate_toml(text)
        if error:
            print(json.dumps({
                "ok": False,
                "error": "invalid TOML in %s: %s" % (label, error),
                "conflicts": [],
            }))
            return 2

    base_order, base_blocks = ([], {}) if base_text is None else parse_blocks(base_text)
    current_order, current_blocks = parse_blocks(current_text)
    incoming_order, incoming_blocks = parse_blocks(incoming_text)

    base_struct = struct_for(base_order, base_blocks, [current_blocks, incoming_blocks])
    current_struct = struct_for(current_order, current_blocks, [base_blocks, incoming_blocks])
    incoming_struct = struct_for(incoming_order, incoming_blocks, [base_blocks, current_blocks])

    base_present = base_text is not None
    conflicts = []
    if base_present:
        merged, meta = merge_dict_partial(
            base_struct, current_struct, incoming_struct, "", conflicts,
            conflicts_mode=args.conflicts,
        )
    else:
        merged = merge_dict(base_struct, current_struct, incoming_struct, "", conflicts)
        meta = {"mode": "whole-file", "fallback": ""}

    if conflicts and not base_present:
        # Issue #920/#923 no-base rule: every conflicting key is named, but
        # nothing is written because a partial guess would be unfounded.
        print(json.dumps({
            "ok": False,
            "partial": False,
            "conflicts": conflicts,
            "conflict_keys": [entry["path"] for entry in conflicts],
            "mode": "whole-file",
            "reason": "no trusted historical base; a structured merge without one would be a guess",
        }))
        return 1

    # Preserve current's block order; append any incoming-only blocks at the end.
    final_order = [name for name in current_order if name in merged]
    final_order += [name for name in incoming_order if name in merged and name not in final_order]

    rendered = "".join(
        render_final(name, merged[name], current_blocks, incoming_blocks, current_struct, incoming_struct)
        for name in final_order
    )

    # Never write a document this tool cannot read back. A rendered file that
    # fails the same shape check as the inputs is a bug, not user content, and
    # must be refused rather than written.
    error = validate_toml(rendered)
    if error:
        print(json.dumps({
            "ok": False,
            "error": "merged TOML failed validation: %s" % error,
            "conflicts": conflicts,
        }))
        return 2

    directory = os.path.dirname(os.path.abspath(args.output)) or "."
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".rig-merge-toml.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(rendered)
        os.replace(tmp, args.output)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)

    if conflicts:
        print(json.dumps({
            "ok": True,
            "partial": True,
            "kind": "structured-partial",
            "conflicts": conflicts,
            "conflict_keys": [entry["path"] for entry in conflicts],
            "mode": meta.get("mode", args.conflicts),
            "fallback": meta.get("fallback", ""),
            "reason": "key conflict; kept your value and applied every other incoming change",
        }))
        return 0

    print(json.dumps({"ok": True, "partial": False, "conflicts": []}))
    return 0


if __name__ == "__main__":
    sys.exit(main())

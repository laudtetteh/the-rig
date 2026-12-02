#!/usr/bin/env python3
"""Safely add CLAUDE.md to Codex's project instruction fallbacks."""

import argparse
import json
import os
import pathlib
import re
import sys
import tempfile

try:
    import tomllib
except ImportError:  # Python 3.9 compatibility path is exercised on macOS.
    tomllib = None


KEY = "project_doc_fallback_filenames"
MAX_BYTES_KEY = "project_doc_max_bytes"
ROOT_MARKERS_KEY = "project_root_markers"
OVERRIDE_NAME = "AGENTS.override.md"
AGENTS_NAME = "AGENTS.md"
DEFAULT_MAX_BYTES = 32 * 1024
DEFAULT_ROOT_MARKERS = [".git"]
ADVISORY_PERCENT = 80


def first_table_offset(text):
    """Return the first TOML table header offset, rejecting ambiguous headers."""
    offset = 0
    for line in text.splitlines(keepends=True):
        stripped = line.lstrip(" \t")
        if not stripped.startswith("["):
            offset += len(line)
            continue
        opening = 2 if stripped.startswith("[[") else 1
        index = opening
        quote = None
        escaped = False
        closing = None
        while index < len(stripped):
            char = stripped[index]
            if quote:
                if escaped:
                    escaped = False
                elif quote == '"' and char == "\\":
                    escaped = True
                elif char == quote:
                    quote = None
            elif char in "\"'":
                quote = char
            elif char == "]":
                if opening == 1 or stripped[index : index + 2] == "]]":
                    closing = index + opening
                    break
            index += 1
        if closing is None or quote:
            raise ValueError("malformed or ambiguous TOML table header")
        remainder = stripped[closing:].strip()
        if remainder and not remainder.startswith("#"):
            raise ValueError("malformed or ambiguous TOML table header")
        inner = stripped[opening : closing - opening].strip()
        if not inner:
            raise ValueError("empty TOML table header")
        return offset + len(line) - len(stripped)
    return None


def parse_string_array(source):
    values = []
    index = 1
    while index < len(source) - 1:
        while index < len(source) - 1 and source[index] in " \t\r\n,":
            index += 1
        if index < len(source) - 1 and source[index] == "#":
            newline = source.find("\n", index)
            index = len(source) - 1 if newline < 0 else newline + 1
            continue
        if index >= len(source) - 1:
            break
        quote = source[index]
        if quote not in "\"'":
            raise ValueError(f"{KEY} must contain only quoted strings")
        index += 1
        start = index
        escaped = False
        while index < len(source) - 1:
            char = source[index]
            if quote == '"' and escaped:
                escaped = False
            elif quote == '"' and char == "\\":
                escaped = True
            elif char == quote:
                break
            index += 1
        if index >= len(source) - 1:
            raise ValueError(f"unterminated string in {KEY}")
        raw = source[start:index]
        if quote == '"':
            try:
                value = json.loads('"' + raw + '"')
            except json.JSONDecodeError as exc:
                raise ValueError(f"invalid string in {KEY}: {exc}") from exc
        else:
            value = raw
        values.append(value)
        index += 1
        while index < len(source) - 1 and source[index] in " \t\r\n":
            index += 1
        if index < len(source) - 1 and source[index] not in ",#":
            raise ValueError(f"expected a comma in {KEY}")
    return values


def assignment_span(text):
    matches = list(re.finditer(rf"(?m)^[ \t]*{KEY}[ \t]*=", text))
    if len(matches) > 1:
        raise ValueError(f"multiple {KEY} assignments are ambiguous")
    if not matches:
        return None
    match = matches[0]
    start = match.start()
    index = match.end()
    while index < len(text) and text[index].isspace():
        index += 1
    if index >= len(text) or text[index] != "[":
        raise ValueError(f"{KEY} must be a TOML array")
    depth = 0
    quote = None
    escaped = False
    for position in range(index, len(text)):
        char = text[position]
        if quote:
            if escaped:
                escaped = False
            elif char == "\\" and quote == '"':
                escaped = True
            elif char == quote:
                quote = None
            continue
        if char in "\"'":
            quote = char
        elif char == "[":
            depth += 1
        elif char == "]":
            depth -= 1
            if depth == 0:
                end = position + 1
                while end < len(text) and text[end] in " \t":
                    end += 1
                if end < len(text) and text[end] == "#":
                    newline = text.find("\n", end)
                    end = len(text) if newline < 0 else newline
                return start, end, index, position + 1
    raise ValueError(f"unterminated {KEY} array")


def merged_text(text):
    span = assignment_span(text)
    table_offset = first_table_offset(text)
    if span and table_offset is not None and span[0] > table_offset:
        raise ValueError(f"{KEY} must be a top-level setting")
    use_tomllib = tomllib is not None and os.environ.get("_RIG_TEST_NO_TOMLLIB") != "1"
    if use_tomllib:
        try:
            data = tomllib.loads(text)
        except tomllib.TOMLDecodeError as exc:
            raise ValueError(f"existing Codex config is invalid TOML: {exc}") from exc
        values = data.get(KEY)
    elif span:
        values = parse_string_array(text[span[2] : span[3]])
    else:
        values = None
    if values is not None and (not isinstance(values, list) or any(not isinstance(item, str) for item in values)):
        raise ValueError(f"{KEY} must contain only strings")
    values = list(values or [])
    if "CLAUDE.md" in values:
        return text, False
    values.append("CLAUDE.md")
    assignment = f"{KEY} = {json.dumps(values, ensure_ascii=False)}"
    if span:
        result = text[: span[0]] + assignment + text[span[1] :]
    else:
        insertion = table_offset if table_offset is not None else len(text)
        prefix = text[:insertion]
        suffix = text[insertion:]
        separator = "" if not prefix or prefix.endswith("\n") else "\n"
        result = prefix + separator + assignment + "\n" + suffix
    if use_tomllib:
        try:
            tomllib.loads(result)
        except tomllib.TOMLDecodeError as exc:
            raise ValueError(f"merged Codex config would be invalid TOML: {exc}") from exc
    return result, True


# ---------------------------------------------------------------------------
# Codex instruction-chain resolution (shared by the install preflight and, in
# mirrored form, by `rig doctor`'s codex_instruction_chain check).
#
# Verified against codex-cli 0.172.0 with `codex debug prompt-input`:
#   * project_doc_max_bytes bounds only the project chain (project root -> cwd).
#     The global $CODEX_HOME/AGENTS.md is always included in full, is never
#     truncated, and does not consume the budget.
#   * the budget counts file bytes only; the two-byte "\n\n" join between files
#     is free. A file that starts before the limit is truncated to the bytes
#     that remain; every file that starts at or after the limit is dropped.
#   * per directory Codex takes at most one file: AGENTS.override.md, then
#     AGENTS.md, then project_doc_fallback_filenames in order. Fallback entries
#     that are not bare filenames are ignored.
#   * the chain stops at the project root (project_root_markers, ".git" by
#     default); with no marker, only the starting directory is read.
# ---------------------------------------------------------------------------


def plain_filename(name):
    """True when a fallback entry is a bare filename Codex will accept."""
    return (isinstance(name, str) and bool(name) and name not in (".", "..")
            and "/" not in name and "\\" not in name and "\0" not in name)


def _top_level_block(text, key, table_offset):
    """Raw value text of a top-level `key = ...` assignment, or None."""
    matches = list(re.finditer(rf"(?m)^[ \t]*{re.escape(key)}[ \t]*=", text))
    if len(matches) > 1:
        raise ValueError(f"multiple top-level {key} assignments are ambiguous")
    if not matches:
        return None
    match = matches[0]
    if table_offset is not None and match.start() > table_offset:
        raise ValueError(f"{key} must be a top-level setting")
    index = text.find("\n", match.end())
    raw = text[match.end(): len(text) if index < 0 else index]
    comment = raw.find("#")
    return (raw if comment < 0 else raw[:comment]).strip()


def config_values(text, label):
    """Top-level Codex settings the chain check needs, from raw config text."""
    use_tomllib = tomllib is not None and os.environ.get("_RIG_TEST_NO_TOMLLIB") != "1"
    if use_tomllib:
        try:
            return tomllib.loads(text)
        except tomllib.TOMLDecodeError as exc:
            raise ValueError(f"{label}: invalid TOML: {exc}") from exc
    table_offset = first_table_offset(text)
    values = {}
    raw = _top_level_block(text, KEY, table_offset)
    if raw is not None:
        values[KEY] = parse_string_array(raw)
    raw = _top_level_block(text, MAX_BYTES_KEY, table_offset)
    if raw is not None:
        try:
            values[MAX_BYTES_KEY] = int(raw)
        except ValueError:
            raise ValueError(f"{label}: {MAX_BYTES_KEY} must be an integer") from None
    raw = _top_level_block(text, ROOT_MARKERS_KEY, table_offset)
    if raw is not None:
        values[ROOT_MARKERS_KEY] = parse_string_array(raw)
    return values


def codex_home():
    """$CODEX_HOME when set, else ~/.codex."""
    configured = os.environ.get("CODEX_HOME", "").strip()
    return pathlib.Path(os.path.expanduser(configured)) if configured else pathlib.Path.home() / ".codex"


def read_config(path, label):
    """Parsed Codex settings for one config file; empty when it is absent."""
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return {}
    except OSError as exc:
        raise ValueError(f"{label}: {exc}") from exc
    return config_values(text, label)


def layered_settings(project_root, project_text=None):
    """User config first, project config second (project wins where it sets a key).

    project_text overrides the on-disk project config so the preflight can
    evaluate the post-merge state without writing anything.
    """
    values = {}
    sources = {}
    user_path = codex_home() / "config.toml"
    project_path = project_root / ".codex" / "config.toml"
    for path, label, text in (
        (user_path, "user config", None),
        (project_path, "project config", project_text),
    ):
        if text is None and not path.exists():
            continue
        layer = (config_values(text, label) if text is not None
                 else read_config(path, label))
        for key, value in layer.items():
            values[key] = value
            sources[key] = path
    return values, sources


def project_root_for(start, markers):
    """Nearest directory at or above `start` containing a root marker."""
    current = start
    while True:
        for marker in markers:
            if (current / marker).exists():
                return current
        if current.parent == current:
            return None
        current = current.parent


def _chain_directories(start, markers):
    root = project_root_for(start, markers) or start
    directories = [root]
    for part in start.relative_to(root).parts:
        directories.append(directories[-1] / part)
    return directories


def instruction_chain(start, fallbacks, markers):
    """Ordered (path, byte size) chain Codex loads from `root` down to `start`."""
    names = [OVERRIDE_NAME, AGENTS_NAME]
    for name in fallbacks:
        if plain_filename(name) and name not in names:
            names.append(name)
    chain = []
    for directory in _chain_directories(pathlib.Path(start), markers):
        for name in names:
            candidate = directory / name
            try:
                info = candidate.stat()
            except OSError:
                continue
            if not os.path.isfile(candidate):
                continue
            chain.append((candidate, info.st_size))
            break
    return chain


def chain_verdict(chain, limit):
    """Budget accounting: total bytes, and the first file Codex truncates."""
    total = sum(size for _, size in chain)
    consumed = 0
    first_dropped = None
    for path, size in chain:
        if consumed + size > limit:
            first_dropped = (path, max(0, limit - consumed))
            break
        consumed += size
    return total, first_dropped


def chain_report(project_root, start=None, project_text=None):
    """Resolve and measure the chain; returns a state/detail/fix report dict."""
    project_root = pathlib.Path(project_root)
    start = pathlib.Path(start) if start is not None else project_root
    values, sources = layered_settings(project_root, project_text)
    limit = values.get(MAX_BYTES_KEY, DEFAULT_MAX_BYTES)
    if not isinstance(limit, int) or isinstance(limit, bool) or limit < 0:
        raise ValueError(f"{MAX_BYTES_KEY} must be a non-negative integer")
    fallbacks = values.get(KEY, [])
    if not isinstance(fallbacks, list):
        raise ValueError(f"{KEY} must be a list")
    markers = values.get(ROOT_MARKERS_KEY, DEFAULT_ROOT_MARKERS)
    if not isinstance(markers, list) or not markers:
        markers = DEFAULT_ROOT_MARKERS
    chain = instruction_chain(start, fallbacks, markers)
    base = project_root_for(start, markers) or start
    if not chain:
        return {"state": "skipped", "detail": "no project instruction files in the Codex chain",
                "fix": "", "limit": limit, "bytes": 0, "files": []}
    total, first_dropped = chain_verdict(chain, limit)
    percent = 0 if limit == 0 else total * 100 // limit
    if MAX_BYTES_KEY in sources:
        origin = f"from {sources[MAX_BYTES_KEY]}"
    else:
        origin = f"Codex default; {codex_home() / 'config.toml'} does not set it"

    def shown(path):
        try:
            return str(path.relative_to(base))
        except ValueError:
            return str(path)

    files = ", ".join(f"{shown(path)} {size} B" for path, size in chain)
    detail = (f"project chain {len(chain)} file(s), {total} bytes "
              f"({percent}% of the {limit}-byte {MAX_BYTES_KEY} limit {origin}): {files}")
    if first_dropped is not None:
        path, kept = first_dropped
        detail += f"; first truncation hits {shown(path)} (keeps {kept} bytes); later files are dropped"
    else:
        detail += "; nothing is truncated"
    fix = (f"raise {MAX_BYTES_KEY} in {codex_home() / 'config.toml'} or split instructions "
           "into nested AGENTS.md files so the files nearest the working directory stay small")
    if total > limit:
        state = "fail"
        detail += "; Codex silently cuts the chain mid-file and drops every later file"
    elif total * 100 >= limit * ADVISORY_PERCENT:
        state = "advisory"
        detail += f"; at or above the {ADVISORY_PERCENT}% advisory threshold"
    else:
        state = "pass"
        fix = ""
    return {"state": state, "detail": detail, "fix": fix, "limit": limit,
            "bytes": total, "files": [str(path) for path, _ in chain]}


def atomic_write(path, content):
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=".config.toml.", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8", newline="") as handle:
            handle.write(content)
            handle.flush()
            os.fsync(handle.fileno())
        if path.exists():
            os.chmod(temporary, path.stat().st_mode & 0o777)
        os.replace(temporary, path)
    finally:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("path", nargs="?", type=pathlib.Path)
    parser.add_argument("--chain-report", metavar="PROJECT_ROOT", type=pathlib.Path,
                        help="report the Codex instruction chain without writing anything")
    args = parser.parse_args()
    if args.chain_report is not None:
        project_root = args.chain_report
        project_config = project_root / ".codex" / "config.toml"
        try:
            original = project_config.read_text(encoding="utf-8") if project_config.exists() else ""
            merged, _ = merged_text(original)
            report = chain_report(project_root, project_text=merged)
        except (OSError, UnicodeError, ValueError) as exc:
            report = {"state": "skipped", "detail": f"cannot evaluate the Codex instruction chain: {exc}", "fix": ""}
        print("\t".join((report["state"], report["detail"], report["fix"])))
        return 0
    if args.path is None:
        parser.error("a config path is required unless --chain-report is used")
    try:
        original = args.path.read_text(encoding="utf-8") if args.path.exists() else ""
        result, changed = merged_text(original)
        if changed:
            atomic_write(args.path, result)
        print("updated" if changed else "unchanged")
        return 0
    except (OSError, UnicodeError, ValueError) as exc:
        print(f"Cannot merge Codex project config: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())

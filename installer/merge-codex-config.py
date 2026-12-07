#!/usr/bin/env python3
"""Safely add CLAUDE.md to Codex's project instruction fallbacks."""

import argparse
import json
import os
import pathlib
import re
import stat
import sys
import tempfile

try:
    import tomllib
except ImportError:  # Python 3.9 compatibility path is exercised on macOS.
    tomllib = None


KEY = "project_doc_fallback_filenames"
MAX_BYTES_KEY = "project_doc_max_bytes"
ROOT_MARKERS_KEY = "project_root_markers"
KNOWN_KEYS = (KEY, MAX_BYTES_KEY, ROOT_MARKERS_KEY)
OVERRIDE_NAME = "AGENTS.override.md"
AGENTS_NAME = "AGENTS.md"
DEFAULT_MAX_BYTES = 32 * 1024
DEFAULT_ROOT_MARKERS = [".git"]
ADVISORY_PERCENT = 80
TRUSTED = "trusted"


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
#     Codex's docs do not state whether the global $CODEX_HOME/AGENTS.md counts
#     toward the limit; a codex-cli 0.172.0 probe saw it injected in full
#     without consuming the budget.
#   * the budget counts file bytes only; the two-byte "\n\n" join between files
#     is free. A file that starts before the limit is truncated to the bytes
#     that remain; every file that starts at or after the limit is dropped.
#   * per directory Codex takes at most one file: AGENTS.override.md, then
#     AGENTS.md, then project_doc_fallback_filenames in order. Fallback entries
#     that are not bare filenames are ignored.
#   * the chain stops at the project root (project_root_markers, ".git" by
#     default); with no marker, only the starting directory is read.
#   * `.codex/config.toml` is layered from the project root down to the cwd.
#     Each layer is gated by a trust decision looked up with the layer
#     directory's keys first, then the project root's keys, then the git
#     checkout root's keys (the main checkout for a linked worktree). A trusted
#     project root therefore enables a nested layer that has no entry of its own,
#     while an explicit `untrusted` on the nested directory disables only that
#     layer. Project layers override user values; a deeper layer wins.
#   * marker discovery for config layers accepts a `.git` file or a `.git`
#     directory containing `HEAD` (not a bare `.git` directory). Instruction
#     discovery only checks that the marker exists.
#   * an explicit `trust_level = "untrusted"` for the cwd or the git checkout
#     root makes Codex skip project instructions entirely.
# ---------------------------------------------------------------------------


def plain_filename(name):
    """True when a fallback entry is a bare filename Codex will accept."""
    return (isinstance(name, str) and bool(name) and name not in (".", "..")
            and "/" not in name and "\\" not in name and "\0" not in name)


def _array_end(text, start):
    """Offset just past the balanced TOML array beginning at `start`."""
    depth = 0
    quote = None
    escaped = False
    for position in range(start, len(text)):
        char = text[position]
        if quote:
            if escaped:
                escaped = False
            elif quote == '"' and char == "\\":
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
                return position + 1
    raise ValueError("unterminated TOML array")


def _top_level_block(text, key, table_offset):
    """Raw value text of a top-level `key = ...` assignment, or None.

    An array value may span lines, so `key = [\\n "a",\\n]` must not be read
    as the single character "[".
    """
    matches = list(re.finditer(rf"(?m)^[ \t]*{re.escape(key)}[ \t]*=", text))
    if len(matches) > 1:
        raise ValueError(f"multiple top-level {key} assignments are ambiguous")
    if not matches:
        return None
    match = matches[0]
    if table_offset is not None and match.start() > table_offset:
        raise ValueError(f"{key} must be a top-level setting")
    index = match.end()
    while index < len(text) and text[index] in " \t":
        index += 1
    if index < len(text) and text[index] == "[":
        end = _array_end(text, index)
        # Keep a trailing comment attached; parse_string_array skips it.
        trail = end
        while trail < len(text) and text[trail] in " \t":
            trail += 1
        if trail < len(text) and text[trail] == "#":
            newline = text.find("\n", trail)
            end = len(text) if newline < 0 else newline
        return text[match.end():end].strip()
    newline = text.find("\n", index)
    raw = text[index: len(text) if newline < 0 else newline]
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


def _toml_string(raw):
    """Decode one quoted TOML string literal."""
    if raw.startswith("'"):
        return raw[1:-1]
    try:
        return json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ValueError(f"invalid TOML string literal: {exc}") from exc


MAX_GIT_METADATA_BYTES = 64 * 1024
# A project layer replaces the user value rather than extending it. Codex also
# ignores project-layer `project_root_markers` when it discovers the root, so a
# repository cannot move its own root; only these two keys are merged.
PROJECT_LAYER_KEYS = (KEY, MAX_BYTES_KEY)


def trust_keys(path):
    """Trust-map key spellings Codex tries for a directory, canonical first.

    `normalized_project_trust_keys` returns the canonical path followed by the
    path as written, so a trust entry recorded from either spelling matches.
    """
    if path is None:
        return []
    keys = []
    for spelling in (os.path.realpath(str(path)), os.path.abspath(str(path))):
        if spelling not in keys:
            keys.append(spelling)
    if os.name == "nt":
        keys = [key.lower() for key in keys]
    return keys


def trust_entries(text):
    """`[projects.<path>] trust_level` entries recorded in a user config.

    Codex drops entries without a `trust_level`, so an empty table is not a
    decision and falls through to the next candidate directory.
    """
    if text is None:
        return {}
    use_tomllib = tomllib is not None and os.environ.get("_RIG_TEST_NO_TOMLLIB") != "1"
    if use_tomllib:
        try:
            data = tomllib.loads(text)
        except tomllib.TOMLDecodeError as exc:
            raise ValueError(f"user config: invalid TOML: {exc}") from exc
        projects = data.get("projects") or {}
        if not isinstance(projects, dict):
            raise ValueError("user config: projects must be a table")
        entries = {}
        for key, entry in projects.items():
            if not isinstance(entry, dict):
                continue
            level = entry.get("trust_level")
            if isinstance(level, str):
                entries[str(key)] = level
        return entries
    header = re.compile(
        r"(?m)^[ \t]*\[[ \t]*projects[ \t]*\.[ \t]*(\"(?:[^\"\\\\]|\\\\.)*\"|'[^']*')"
        r"[ \t]*\][ \t]*(?:#.*)?$")
    entries = {}
    for match in header.finditer(text):
        following = re.search(r"(?m)^[ \t]*\[", text[match.end():])
        body = text[match.end(): match.end() + following.start()] if following else text[match.end():]
        found = re.search(r"(?m)^[ \t]*trust_level[ \t]*=[ \t]*(\"[^\"\\\\]*\"|'[^']*')", body)
        if found:
            entries[_toml_string(match.group(1))] = _toml_string(found.group(1))
    return entries


def layer_decision(entries, directory, root_keys, repo_keys):
    """Trust decision Codex applies to one `.codex` layer directory.

    Codex tries the directory's own keys first, then the marker-discovered
    project root, then the git checkout root used for trust (the main checkout
    for a linked worktree). The first recorded decision wins, including an
    explicit `"untrusted"`.
    """
    keys = trust_keys(directory) + list(root_keys) + list(repo_keys)
    for key in keys:
        level = entries.get(key)
        if level is not None:
            return {"trusted": level == TRUSTED, "level": level, "key": key}
    fallback = (repo_keys or root_keys or [str(directory)])[0]
    return {"trusted": False, "level": None, "key": fallback}


def docs_blocked(entries, start, repo_root):
    """True when Codex skips project instructions entirely for this cwd.

    Codex resolves the active project by the working directory, then the git
    checkout root, and an explicit `trust_level = "untrusted"` there suppresses
    project instructions instead of merely disabling the config layer.
    """
    keys = trust_keys(start)
    if repo_root is not None:
        keys += trust_keys(repo_root)
    for key in keys:
        level = entries.get(key)
        if level is not None:
            return level == "untrusted", key
    return False, None


def trust_root_for(start, markers):
    """Project root Codex uses for config layers and trust decisions.

    A `.git` file (linked worktree) is a root. A `.git` directory is only a
    root when it contains `HEAD`; a bare `.git` directory is skipped, matching
    the loader's discovery instead of the looser instruction-chain walk.
    """
    if not markers:
        return start
    current = pathlib.Path(start)
    while True:
        for marker in markers:
            candidate = current / marker
            try:
                if marker == ".git" and candidate.is_dir():
                    if (candidate / "HEAD").exists():
                        return current
                    continue
                if candidate.exists():
                    return current
            except OSError:
                continue
        if current.parent == current:
            return None
        current = current.parent


def _metadata_file(path):
    """Contents of a small regular file Codex reads for git metadata, or None."""
    try:
        info = os.lstat(path)
    except OSError:
        return None
    if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_GIT_METADATA_BYTES:
        return None
    try:
        return path.read_bytes()
    except OSError:
        return None


def _git_pointer(path, prefix=b""):
    """Path stored in a `.git`/`gitdir`/`commondir` pointer file, or None."""
    data = _metadata_file(path)
    if data is None:
        return None
    raw = data.strip()
    if prefix:
        if not raw.startswith(prefix):
            return None
        raw = raw[len(prefix):].strip()
    if not raw:
        return None
    try:
        target = pathlib.Path(os.fsdecode(raw))
    except (UnicodeError, ValueError):
        return None
    return target if target.is_absolute() else path.parent / target


def repo_root_for_trust(start):
    """Main checkout root Codex uses as the last trust-lookup candidate.

    A linked worktree's own path and its main checkout are different trust
    keys. Codex resolves the main checkout from `.git` metadata so trust
    granted to the main checkout also covers the worktree.
    """
    root = trust_root_for(start, [".git"])
    if root is None:
        return None
    dot_git = root / ".git"
    if dot_git.is_dir():
        return root
    git_dir = _git_pointer(dot_git, b"gitdir:")
    if git_dir is None:
        return None
    canonical_git_dir = pathlib.Path(os.path.realpath(git_dir))
    if canonical_git_dir.parent.name != "worktrees":
        return None
    registered = _git_pointer(canonical_git_dir / "gitdir")
    common = _git_pointer(canonical_git_dir / "commondir")
    if registered is None or common is None or registered.name != ".git":
        return None
    if os.path.realpath(registered.parent) != os.path.realpath(root):
        return None
    common_dir = canonical_git_dir.parent.parent
    if os.path.realpath(common) != os.path.realpath(common_dir):
        return None
    main_root = common_dir.parent
    main_dot_git = main_root / ".git"
    main_git_dir = main_dot_git if main_dot_git.is_dir() else _git_pointer(main_dot_git, b"gitdir:")
    if main_git_dir is None:
        return None
    if os.path.realpath(main_git_dir) != os.path.realpath(common_dir):
        return None
    return main_root


def layer_directories(root, start):
    """Directories from the project root down to `start`, inclusive."""
    directories = [root]
    try:
        parts = start.relative_to(root).parts
    except ValueError:
        return [start]
    for part in parts:
        directories.append(directories[-1] / part)
    return directories


def same_file(left, right):
    """True when two paths name the same location without requiring it to exist.

    `realpath` resolves existing ancestors even when the leaf does not exist,
    so a target path reached through a symlinked temporary directory still
    matches its canonical spelling.
    """
    return os.path.realpath(str(left)) == os.path.realpath(str(right))


def layered_settings(project_root, start=None, project_text=None):
    """Effective Codex settings after applying every config layer Codex loads.

    Codex walks `.codex/config.toml` from the marker-discovered project root
    down to the working directory and enables each layer whose directory is
    trusted by its own key, the project root key, or the git checkout root key.
    A trusted ancestor therefore enables a nested layer that has no trust entry
    of its own. project_text overrides the on-disk config at `project_root` so
    the install preflight can evaluate the post-merge state without writing.
    """
    project_root = pathlib.Path(project_root)
    start = pathlib.Path(start).resolve() if start is not None else project_root.resolve()
    home = codex_home()
    user_path = home / "config.toml"
    try:
        user_text = user_path.read_text(encoding="utf-8")
    except FileNotFoundError:
        user_text = None
    except OSError as exc:
        raise ValueError(f"user config: {exc}") from exc
    user_values = config_values(user_text, "user config") if user_text is not None else {}
    markers = user_values.get(ROOT_MARKERS_KEY, DEFAULT_ROOT_MARKERS)
    if not isinstance(markers, list) or not all(isinstance(m, str) and m for m in markers):
        raise ValueError(f"{ROOT_MARKERS_KEY} must be a list of non-empty strings")
    root = trust_root_for(start, markers) or start
    repo_root = repo_root_for_trust(start)
    root_keys = trust_keys(root)
    repo_keys = trust_keys(repo_root) if repo_root is not None else []
    entries = trust_entries(user_text)
    values, sources = {}, {}
    for key in KNOWN_KEYS:
        if key in user_values:
            values[key] = user_values[key]
            sources[key] = user_path
    target_config = project_root / ".codex" / "config.toml"
    layers = []
    for directory in layer_directories(root, start):
        dot_codex = directory / ".codex"
        config_path = dot_codex / "config.toml"
        simulated = project_text is not None and same_file(config_path, target_config)
        if not dot_codex.is_dir() and not simulated:
            continue
        decision = layer_decision(entries, directory, root_keys, repo_keys)
        layers.append({"dir": directory, "config": config_path,
                       "trusted": decision["trusted"], "level": decision["level"],
                       "key": decision["key"]})
        if not decision["trusted"]:
            continue
        if simulated:
            layer_values = config_values(project_text, "project config")
        else:
            layer_values = read_config(config_path, "project config")
        for key in PROJECT_LAYER_KEYS:
            if key in layer_values:
                values[key] = layer_values[key]
                sources[key] = config_path
    return {"values": values, "sources": sources, "layers": layers,
            "home": home, "user_config": user_path, "entries": entries,
            "root": root, "repo_root": repo_root, "start": start,
            "project_decision": layer_decision(entries, project_root, root_keys, repo_keys)}


def project_root_for(start, markers):
    """Nearest directory at or above `start` containing a root marker.

    An explicit empty `project_root_markers` list means Codex treats the
    working directory itself as the root, so there is nothing to ascend.
    """
    if not markers:
        return start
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


def trust_detail(settings):
    """One sentence per config layer, so an ignored nested layer cannot hide."""
    user_config = settings["user_config"]
    loaded = [layer for layer in settings["layers"] if layer["trusted"]]
    ignored = [layer for layer in settings["layers"] if not layer["trusted"]]
    parts = []
    if loaded:
        configs = ", ".join(str(layer["config"]) for layer in loaded)
        reasons = []
        for layer in loaded:
            reason = f"{layer['key']} is trusted in {user_config}"
            if reason not in reasons:
                reasons.append(reason)
        parts.append(f"Codex loads project config {configs} ({'; '.join(reasons)})")
    for layer in ignored:
        parts.append(f"Codex does not load project config {layer['config']}: "
                     f"trust_level={layer['level'] or 'not recorded'} for "
                     f"{layer['key']} in {user_config}")
    if not settings["layers"]:
        parts.append("no project .codex/config.toml layers exist")
    return "; " + "; ".join(parts)


def trust_report(project_root):
    """Whether Codex loads this project's `.codex` layer, and how to grant trust.

    Reuses the same lookup as chain_report(): an untrusted project's config
    merge is written but never read, so the install summary has to say so
    instead of reporting a successful merge that Codex silently ignores.
    Trust is the user's decision; this only reports it.
    """
    project_root = pathlib.Path(project_root)
    settings = layered_settings(project_root)
    decision = settings["project_decision"]
    blocked, blocked_key = docs_blocked(settings["entries"], settings["start"],
                                        settings["repo_root"])
    config = project_root / ".codex" / "config.toml"
    user_config = settings["user_config"]
    if decision["trusted"] and not blocked:
        return {"trusted": True,
                "detail": f"Codex loads {config}: {decision['key']} is trusted in {user_config}",
                "action": ""}
    if blocked:
        detail = (f"Codex ignores {config}: {blocked_key} is marked untrusted in "
                  f"{user_config}, so project instructions are skipped")
        action = (f'set trust_level = "trusted" (or remove the entry) for {blocked_key} '
                  f"in {user_config}; `codex exec --trust` does not override an explicitly "
                  "untrusted project")
        return {"trusted": False, "detail": detail, "action": action}
    if decision["level"] == "untrusted":
        detail = (f"Codex ignores {config}: {decision['key']} is explicitly untrusted in "
                  f"{user_config}")
        action = (f'set trust_level = "trusted" (or remove the entry) for {decision["key"]} '
                  f"in {user_config}; `codex exec --trust` does not override an explicitly "
                  "untrusted project")
        return {"trusted": False, "detail": detail, "action": action}
    detail = (f"Codex ignores {config} because trust_level is not recorded for "
              f"{decision['key']} in {user_config}")
    action = (f'open codex in {project_root} and choose "Trust and continue", or run '
              '"codex exec --trust" there')
    return {"trusted": False, "detail": detail, "action": action}


def chain_report(project_root, start=None, project_text=None):
    """Resolve and measure the chain; returns a state/detail/fix report dict."""
    project_root = pathlib.Path(project_root)
    settings = layered_settings(project_root, start, project_text)
    start = settings["start"]
    values, sources = settings["values"], settings["sources"]
    limit = values.get(MAX_BYTES_KEY, DEFAULT_MAX_BYTES)
    if not isinstance(limit, int) or isinstance(limit, bool) or limit < 0:
        raise ValueError(f"{MAX_BYTES_KEY} must be a non-negative integer")
    fallbacks = values.get(KEY, [])
    if not isinstance(fallbacks, list):
        raise ValueError(f"{KEY} must be a list")
    markers = values.get(ROOT_MARKERS_KEY, DEFAULT_ROOT_MARKERS)
    blocked, blocked_key = docs_blocked(settings["entries"], start, settings["repo_root"])
    if blocked:
        detail = (f"Codex does not load project instructions for {start}: "
                  f"{blocked_key} is marked untrusted in {settings['user_config']}")
        return {"state": "skipped", "detail": detail, "fix": "", "limit": limit,
                "bytes": 0, "files": []}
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
        origin = f"Codex default; {settings['home'] / 'config.toml'} does not set it"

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
    detail += trust_detail(settings)
    limit_path = sources.get(MAX_BYTES_KEY, codex_home() / "config.toml")
    fix = (f"raise {MAX_BYTES_KEY} in {limit_path} or split instructions "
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
    parser.add_argument("--trust-report", metavar="PROJECT_ROOT", type=pathlib.Path,
                        help="report whether Codex loads this project's config layer "
                             "and how to grant trust, without writing anything")
    args = parser.parse_args()
    if args.trust_report is not None:
        try:
            report = trust_report(args.trust_report)
        except (OSError, UnicodeError, ValueError) as exc:
            report = {"trusted": None,
                      "detail": f"cannot evaluate project trust: {exc}", "action": ""}
        state = {True: "trusted", False: "untrusted", None: "unknown"}[report["trusted"]]
        print("\t".join((state, report["detail"], report["action"])))
        return 0
    if args.chain_report is not None:
        project_root = args.chain_report
        project_config = project_root / ".codex" / "config.toml"
        try:
            # Only an enabled project layer is measured, so only then is the
            # post-merge text worth simulating. The layer can be enabled by the
            # project's own key or by a trusted project-root key.
            settings = layered_settings(project_root)
            if settings["project_decision"]["trusted"]:
                original = project_config.read_text(encoding="utf-8") if project_config.exists() else ""
                merged, _ = merged_text(original)
                report = chain_report(project_root, project_text=merged)
            else:
                report = chain_report(project_root)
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

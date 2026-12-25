#!/usr/bin/env python3
"""Capture the pre-install state for a layer before The Rig writes anything.

issue #1075, slice S1. An install is only cleanly reversible when the bytes
that existed before the first write are recorded somewhere the uninstall can
still read after the installed tree is gone. This module owns that record:

  project layer   <rig_dir>/memory/install-baseline.json
  global layer    $HOME/.rig/install-baselines/global-<host>.json

The record is two-phase because "what was there before" and "what the install
actually wrote" are only both knowable at different times:

  begin   before the first mutation of the layer. Writes only `<name>.staging`
          with `complete:false`, the `before` descriptor of every path the
          installer may touch, and the pre-merge bytes of merged configs.
  finish  on the same success gate that writes `.rig-state.json`. Fills the
          `after` descriptor for every recorded path, derives the exact ignore
          lines the install added, and atomically publishes the final JSON.
          `after` is what proves a merged config is still exactly what the
          install left behind; without it the planner fails closed.

Contract, deliberately fail-closed:

  * `begin` never rewrites `before`: a second begin over an existing staging
    record only adds paths that were not recorded yet. A published final
    record is never touched by any command.
  * The final JSON is created with O_EXCL (temp file + link + fsync) so a
    concurrent or repeated run cannot overwrite the first capture. Staging is
    replaced atomically but only before the final exists.
  * Blobs (the literal pre/post bytes of merged configs) are written and
    fsynced before the JSON that references them. Everything is mode 0600 in
    a 0700 directory; the baseline can contain provider config such as tokens.
  * `finish --require <rel>` refuses (`unbaselined-path`, exit 4) when a path
    the caller is about to ship was not captured. A write to an unbaselined
    path is therefore refused instead of silently becoming undeletable.
    `--require` is an optional caller guard; install.sh does not pass it. The
    installer's guarantee is the touch set derived from the whole template tree
    and the command inventory, which is a superset of every path its copy loop
    can write. The flag exists for an operator or a future direct writer that
    knows its own written set.
  * Paths are validated and captured with `lstat`: `..`, absolute paths, NUL,
    and symlinked ancestors are refused. The final component may be a symlink;
    its target is recorded, never followed.
  * An unreadable path, a path that resolves outside every anchor, or an
    unbalanced AGENTS.md marker pair refuses the capture rather than guessing.

The planner (`installer/uninstall-plan.py`) already consumes this schema:
`schema_version`, `complete`, `paths[rel] = {before, after}`,
`merged_configs[rel] = {before, after}`, `agents_block{path, body_sha256}`,
and `ignore_lines[{file, line, pre_count}]`. Extra audit keys (`anchor`,
`selection`, `captured_at`, `blobs`, `ignore_files`) are ignored by the planner.

CLI:

    install-baseline.py begin  --file F --layer project|global --host H
                               --root R [--rig-dir D] [--templates T]
                               [--global-templates G] [--providers P]
                               [--tracking M] [--agents-file A]
                               [--ignore-file REL]...
    install-baseline.py finish --file F [--require REL]... [--require-rig REL]...
    install-baseline.py check  --file F [--rel REL]...
    install-baseline.py status --file F

Exit codes: 0 ok/already captured, 2 bad arguments, 3 refused state (no
staging, complete record, mismatched staging), 4 unbaselined required path,
5 unsafe or unreadable capture.
"""

import argparse
import hashlib
import json
import os
import posixpath
import shutil
import stat
import sys
import tempfile
from datetime import datetime, timezone

SCHEMA_VERSION = 1
KIND = "install-baseline"
LAYERS = ("project", "global")
HOSTS = ("project", "claude", "codex")
PROVIDERS = ("claude", "codex", "opencode")
TRACKING_MODES = ("repo", "exclude", "external", "stealth")

# The installer's declared project touch set, kept byte-for-byte in step with
# the pre-flight snapshot list in install.sh (a test asserts the parity). It is
# a coarse superset: directories stand for their installed contents, and the
# template walk below adds every concrete file the copy loop installs.
PROJECT_COARSE_PATHS = (
    "CLAUDE.md",
    "PROJECT_BRIEF.md",
    ".claude",
    ".agents",
    ".codex",
    ".opencode",
    ".mcp.json",
    ".playwright-mcp",
    ".github",
    ".gitleaks.toml",
    "docs/INDEX.md",
    "docs/features/README.md",
    ".husky",
    ".rigpath",
    "bin/rig",
    "bin/rig-path.py",
    "bin/rig-session-name.py",
    "bin/rig-watch-board.py",
    "bin/rig-session-resolve.py",
    "bin/rig-session-index.py",
    "bin/rig-session-archive.py",
    "bin/rig-session-reap.py",
    "bin/rig_project_roots.py",
    "bin/rig-snapshot.py",
    "bin/rig-tracker-config.py",
    "bin/rig-config",
    ".git/hooks",
    "bin/rig-capture",
)

# Installer-written metadata that is not a template file.
PROJECT_METADATA_REL_PATHS = (
    ".rigpath",
    "bin/rig-vibe",
    "bin/rig-session-retention",
)
PROJECT_RIG_METADATA_PATHS = (
    "VERSION",
    # Copied from templates/global/rig/VIBE.md after the project templates walk
    # (#1075). Repo/exclude tracking folds this under `.rig/`; external and
    # stealth tracking capture it at the rig root as `.rig/VIBE.md` in the plan.
    "VIBE.md",
    ".rig-state.json",
    "install-targets.json",
    "memory/.rig-manifest",
    "memory/.rig-manifest.json",
)

# Provider config files the installer merges rather than copies. Their exact
# pre-merge bytes are the only thing that makes a byte-for-byte restore
# possible, so they are recorded as blobs as well as descriptors.
MERGED_CONFIGS = {
    "project": (".claude/settings.json", ".codex/config.toml", ".codex/hooks.json"),
    "claude": ("settings.json",),
    "codex": ("config.toml", "hooks.json"),
}

GLOBAL_METADATA_PATHS = (
    ".rig-state.json",
    ".rig-global-manifest",
    ".rig-global-manifest.json",
)

IGNORE_FILES = (".gitignore", ".git/info/exclude")

AGENTS_START = "<!-- rig:global-brain:start -->"
AGENTS_END = "<!-- rig:global-brain:end -->"


class BaselineError(Exception):
    """A refused operation. `code` is stable and machine-readable."""

    def __init__(self, code, message, exit_code=5):
        super().__init__(message)
        self.code = code
        self.message = message
        self.exit_code = exit_code


def utc_now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def canonical_bytes(document):
    text = json.dumps(document, sort_keys=True, separators=(",", ":"), ensure_ascii=True)
    return (text + "\n").encode("utf-8")


def _require_mapping(value, label):
    if not isinstance(value, dict):
        raise BaselineError("invalid-record", f"{label} must be an object", 5)
    return value


def _validate_rel(rel, label="path"):
    if not isinstance(rel, str) or not rel:
        raise BaselineError("unsafe-path", f"{label} is empty", 5)
    if "\x00" in rel:
        raise BaselineError("unsafe-path", f"{label} contains NUL", 5)
    if rel.startswith("/") or rel.startswith("\\"):
        raise BaselineError("unsafe-path", f"{label} is absolute: {rel}", 5)
    normalized = posixpath.normpath(rel)
    if normalized in (".", "") or normalized.startswith("../") or "/../" in normalized:
        raise BaselineError("unsafe-path", f"{label} escapes the anchor: {rel}", 5)
    parts = normalized.split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise BaselineError("unsafe-path", f"{label} is not canonical: {rel}", 5)
    return normalized


def _mode(path):
    return format(stat.S_IMODE(os.lstat(path).st_mode), "o")


def _sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _has_symlink_ancestor(root, rel):
    current = root
    for part in rel.split("/")[:-1]:
        current = os.path.join(current, part)
        if os.path.islink(current):
            return True
    return False


def _realpath_within(root, rel, anchors):
    """Return the resolved destination when it stays under an anchor."""
    destination = os.path.join(root, rel)
    resolved = os.path.join(
        os.path.realpath(os.path.dirname(destination)), os.path.basename(destination)
    )
    for anchor in anchors:
        if anchor and (resolved == anchor or resolved.startswith(anchor + os.sep)):
            return resolved
    raise BaselineError(
        "path-escape",
        f"{rel} resolves outside the captured anchors: {resolved}",
        5,
    )


def describe(root, rel, anchors=None):
    """Return the canonical descriptor of `rel` under `root`, never following it."""
    rel = _validate_rel(rel)
    anchors = [os.path.realpath(anchor) for anchor in (anchors or [root]) if anchor]
    if _has_symlink_ancestor(root, rel):
        raise BaselineError("symlink-ancestor", f"{rel} has a symlinked ancestor", 5)
    destination = _realpath_within(root, rel, anchors)
    # _realpath_within already proves the lexical parent; re-check the real
    # parent below the resolved destination so a symlinked parent is refused.
    if _has_symlink_ancestor(root, rel):
        raise BaselineError("symlink-ancestor", f"{rel} has a symlinked ancestor", 5)
    try:
        info = os.lstat(destination)
    except (FileNotFoundError, NotADirectoryError):
        # A path under a regular-file parent (a linked worktree's `.git` is a
        # file, not a directory) cannot exist; record the honest absence.
        return {"state": "absent"}
    except OSError as exc:
        raise BaselineError("unreadable-path", f"cannot stat {rel}: {exc}", 5) from exc
    if stat.S_ISLNK(info.st_mode):
        return {
            "state": "symlink",
            "target": os.readlink(destination),
            "mode": _mode(destination),
        }
    if stat.S_ISDIR(info.st_mode):
        try:
            empty = not os.listdir(destination)
        except OSError as exc:
            raise BaselineError("unreadable-path", f"cannot list {rel}: {exc}", 5) from exc
        return {"state": "dir", "mode": _mode(destination), "empty": empty}
    if stat.S_ISREG(info.st_mode):
        return {
            "state": "file",
            "sha256": _sha256_file(destination),
            "mode": _mode(destination),
            "size": info.st_size,
        }
    return {"state": "other", "mode": _mode(destination)}


# ---------------------------------------------------------------------------
# Blob storage
# ---------------------------------------------------------------------------


def blob_directory(baseline_file):
    """Content-addressed sibling of the baseline JSON, never inside it."""
    return os.path.splitext(os.path.abspath(baseline_file))[0] + ".blobs"


def _fsync_directory(directory):
    try:
        descriptor = os.open(directory, os.O_RDONLY)
    except OSError:
        return
    try:
        os.fsync(descriptor)
    except OSError:
        # The rename/link already made the entry visible. A directory fsync
        # failure affects crash durability only, never the visible result.
        pass
    finally:
        os.close(descriptor)


def write_blob(directory, payload):
    """Write content-addressed bytes once, fsynced and mode 0600."""
    digest = hashlib.sha256(payload).hexdigest()
    existed = os.path.isdir(directory)
    os.makedirs(directory, mode=0o700, exist_ok=True)
    if not existed:
        os.chmod(directory, 0o700)
    if os.path.islink(directory) or not os.path.isdir(directory):
        raise BaselineError("unsafe-blob-directory", f"{directory} is not a directory", 5)
    final = os.path.join(directory, digest)
    if os.path.exists(final):
        if os.path.islink(final) or not os.path.isfile(final):
            raise BaselineError("unsafe-blob", f"{final} is not a regular file", 5)
        return digest
    descriptor, temporary = tempfile.mkstemp(prefix=".blob.", dir=directory)
    try:
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "wb") as handle:
            descriptor = None
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        try:
            os.link(temporary, final)
        except FileExistsError:
            pass
        _fsync_directory(directory)
    finally:
        if descriptor is not None:
            os.close(descriptor)
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass
    return digest


def _blob_for_file(directory, path):
    with open(path, "rb") as handle:
        return write_blob(directory, handle.read())


def publish_blobs(staged_directory, final_directory):
    """Move validated staged blobs into the baseline's blob directory.

    Returns `(created_directory, added_digests)` so a caller whose JSON write
    fails can remove exactly what it published. Nothing is written under the
    target until every descriptor has validated.
    """
    created = not os.path.isdir(final_directory)
    added = []
    try:
        os.makedirs(final_directory, mode=0o700, exist_ok=True)
        if created:
            os.chmod(final_directory, 0o700)
        for name in sorted(os.listdir(staged_directory)):
            source = os.path.join(staged_directory, name)
            if not os.path.isfile(source) or os.path.islink(source):
                continue
            with open(source, "rb") as handle:
                payload = handle.read()
            digest = hashlib.sha256(payload).hexdigest()
            existed = os.path.exists(os.path.join(final_directory, digest))
            write_blob(final_directory, payload)
            if not existed:
                added.append(digest)
    except BaseException:
        unpublish_blobs(final_directory, created, added)
        raise
    return created, added


def unpublish_blobs(final_directory, created, added):
    """Remove blobs a failed begin published; keep a pre-existing directory."""
    for digest in added:
        try:
            os.unlink(os.path.join(final_directory, digest))
        except FileNotFoundError:
            pass
    if created:
        try:
            os.rmdir(final_directory)
        except OSError:
            pass


# ---------------------------------------------------------------------------
# Atomic record writes
# ---------------------------------------------------------------------------


def _prepare_directory(path):
    directory = os.path.realpath(os.path.dirname(os.path.abspath(path)))
    existed = os.path.isdir(directory)
    try:
        os.makedirs(directory, mode=0o700, exist_ok=True)
        if not existed:
            # The leaf is ours: keep the baseline and its blobs private. A
            # pre-existing directory (a committed .rig/memory/) keeps the
            # owner's mode; the 0600 files inside stay private regardless.
            os.chmod(directory, 0o700)
    except OSError as exc:
        raise BaselineError("unwritable-directory", f"cannot create {directory}: {exc}", 5) from exc
    if os.path.islink(directory) and not os.path.isdir(directory):
        raise BaselineError("unsafe-directory", f"{directory} is not a directory", 5)
    return directory


def write_staging(path, document):
    """Atomically replace the staging record (only before the final exists)."""
    if os.path.lexists(path) and os.path.islink(path):
        raise BaselineError("unsafe-record", f"{path} is a symlink", 5)
    payload = canonical_bytes(document)
    directory = _prepare_directory(path)
    descriptor, temporary = tempfile.mkstemp(prefix=".install-baseline.", dir=directory)
    try:
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "wb") as handle:
            descriptor = None
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
        temporary = None
        _fsync_directory(directory)
    finally:
        if descriptor is not None:
            os.close(descriptor)
        if temporary is not None:
            try:
                os.unlink(temporary)
            except FileNotFoundError:
                pass


def write_final(path, document):
    """Publish the final record exactly once (O_EXCL, no overwrite)."""
    if os.path.lexists(path):
        raise BaselineError("baseline-exists", f"{path} already exists", 3)
    payload = canonical_bytes(document)
    directory = _prepare_directory(path)
    descriptor, temporary = tempfile.mkstemp(prefix=".install-baseline.", dir=directory)
    try:
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "wb") as handle:
            descriptor = None
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        try:
            os.link(temporary, path)
        except FileExistsError as exc:
            raise BaselineError("baseline-exists", f"{path} already exists", 3) from exc
        _fsync_directory(directory)
    finally:
        if descriptor is not None:
            os.close(descriptor)
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass


def read_record(path):
    if os.path.islink(path):
        raise BaselineError("unsafe-record", f"{path} is a symlink", 5)
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except FileNotFoundError:
        return None
    except OSError as exc:
        raise BaselineError("unreadable-record", f"cannot read {path}: {exc}", 5) from exc
    except ValueError as exc:
        raise BaselineError("invalid-record", f"invalid JSON in {path}: {exc}", 5) from exc


def validate_staging_record(document, path):
    """Fail closed on a malformed staging record before adding to it."""
    _require_mapping(document, "staging")
    if document.get("schema_version") not in (None, SCHEMA_VERSION):
        raise BaselineError("unsupported-schema", f"{path} has an unsupported schema", 5)
    if not isinstance(document.get("anchor"), dict):
        raise BaselineError("invalid-record", f"{path} has no anchor", 5)
    for key in ("paths", "rig_paths", "merged_configs", "ignore_files"):
        value = document.get(key, {})
        if not isinstance(value, dict):
            raise BaselineError("invalid-record", f"{path} {key} is not an object", 5)
        for rel, entry in value.items():
            _validate_rel(rel)
            if not isinstance(entry, dict) or "before" not in entry:
                raise BaselineError(
                    "invalid-record", f"{path} {key}[{rel}] has no before descriptor", 5
                )
    if "agents_block" in document:
        block = document["agents_block"]
        if not isinstance(block, dict) or not isinstance(block.get("path"), str):
            raise BaselineError("invalid-record", f"{path} agents_block is malformed", 5)
    return document


# ---------------------------------------------------------------------------
# Touch-set derivation
# ---------------------------------------------------------------------------


def _walk_files(root):
    found = []
    for current, directories, files in os.walk(root):
        directories[:] = sorted(
            name for name in directories if name != "__pycache__" and not name.startswith(".git")
        )
        for name in sorted(files):
            if name.endswith(".pyc") or "__pycache__" in current:
                continue
            path = os.path.join(current, name)
            found.append(os.path.relpath(path, root).replace(os.sep, "/"))
    return found


def _command_stems(templates):
    commands = os.path.join(templates, ".claude", "commands")
    if not os.path.isdir(commands):
        return []
    return sorted(
        os.path.splitext(name)[0]
        for name in os.listdir(commands)
        if name.endswith(".md") and not name.startswith(".")
    )


def _rel_prefix_join(prefix, rel):
    prefix = (prefix or "").strip("/")
    return f"{prefix}/{rel}" if prefix else rel


def derive_project_touch_set(templates, providers, tracking, rig_prefix=None):
    """Return (root-relative paths, rig-relative paths, merged configs).

    `rig_prefix` is the rig directory relative to the project root when the
    rig directory lives inside it (repo/exclude tracking). When it is None the
    caller records rig paths separately, relative to the rig directory.
    """
    paths = set(PROJECT_COARSE_PATHS)
    paths.update(PROJECT_METADATA_REL_PATHS)
    rig_paths = set(PROJECT_RIG_METADATA_PATHS)
    merged = set(MERGED_CONFIGS["project"])
    if tracking in ("repo", "exclude"):
        paths.add(".rig")
    if templates and os.path.isdir(templates):
        for rel in _walk_files(templates):
            if rel.startswith(".rig/"):
                rig_paths.add(rel[len(".rig/"):])
            elif rel not in MERGED_CONFIGS["project"]:
                # Merged configs are recorded with their exact pre-merge
                # bytes under `merged_configs`, never as a copied path.
                paths.add(rel)
        stems = _command_stems(templates)
        if "codex" in providers:
            for stem in stems:
                paths.add(f".agents/skills/{stem}/SKILL.md")
                paths.add(f".agents/skills/{stem}/references/command.md")
        if "opencode" in providers:
            for stem in stems:
                paths.add(f".opencode/skills/{stem}/SKILL.md")
                paths.add(f".opencode/commands/{stem}.md")
    if rig_prefix:
        for rel in sorted(rig_paths):
            paths.add(_rel_prefix_join(rig_prefix, rel))
        rig_paths = set()
    return sorted(path for path in paths if path), sorted(rig_paths), sorted(merged)


def derive_global_touch_set(host, templates, rel_prefix=""):
    """Return (paths, merged configs) for one global provider root."""
    paths = set(GLOBAL_METADATA_PATHS)
    merged = set(MERGED_CONFIGS.get(host, ()))
    if host == "claude":
        if templates and os.path.isdir(templates):
            for rel in _walk_files(templates):
                paths.add(_rel_prefix_join(rel_prefix, rel))
    elif host == "codex":
        if templates and os.path.isdir(templates):
            for rel in _walk_files(templates):
                if rel == "rig/global.md" or rel == "rig/VIBE.md":
                    paths.add(_rel_prefix_join(rel_prefix, rel))
                elif rel.startswith("rig-rules/") or rel in (
                    "bin/rig-vibe",
                    "bin/rig-session-retention",
                ):
                    paths.add(_rel_prefix_join(rel_prefix, rel))
                elif rel.startswith("skills/") and rel.endswith(".md"):
                    stem = os.path.splitext(os.path.basename(rel))[0]
                    paths.add(_rel_prefix_join(rel_prefix, f"skills/{stem}/SKILL.md"))
    return sorted(paths), sorted(merged)


# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------


def _base_document(args):
    return {
        "schema_version": SCHEMA_VERSION,
        "kind": KIND,
        "baseline": "incomplete",
        "complete": False,
        "layer": args.layer,
        "host": args.host,
        "installer_version": args.installer_version,
        "captured_at": args.captured_at or utc_now(),
        "selection": {
            "providers": sorted(set(args.providers or [])),
            "tracking": args.tracking,
        },
        "anchor": {
            "root": os.path.realpath(args.root),
            "rig_dir": os.path.realpath(args.rig_dir) if args.rig_dir else None,
            "agents_root": (
                os.path.realpath(os.path.dirname(args.agents_file))
                if args.agents_file
                else None
            ),
            "target": os.path.realpath(args.target) if args.target else None,
        },
        "paths": {},
        "rig_paths": {},
        "merged_configs": {},
        "ignore_files": {},
    }


def _anchors(document):
    anchor = document["anchor"]
    return [
        anchor.get("root"),
        anchor.get("rig_dir"),
        anchor.get("agents_root"),
        anchor.get("target"),
    ]


def _capture_path(document, root, rel, bucket, blob_dir=None):
    descriptor = describe(root, rel, _anchors(document))
    if descriptor.get("state") == "other" and bucket in ("paths", "rig_paths"):
        raise BaselineError("unreadable-path", f"{rel} is not a regular file or directory", 5)
    entry = {"before": descriptor}
    if blob_dir and descriptor.get("state") == "file":
        entry["before_blob"] = _blob_for_file(blob_dir, os.path.join(root, rel))
    return entry


def begin(args):
    final = os.path.abspath(args.file)
    if os.path.lexists(final):
        document = read_record(final)
        if document is None or not document.get("complete", True):
            raise BaselineError("unsafe-record", f"{final} exists but is not a complete record", 5)
        print(f"install-baseline: already-baselined: {final}")
        return 0
    staging = final + ".staging"
    _prepare_directory(staging)  # create the private baseline directory first
    document = read_record(staging)
    if document is None:
        document = _base_document(args)
    else:
        validate_staging_record(document, staging)
        for key in ("schema_version", "layer", "host"):
            expected = SCHEMA_VERSION if key == "schema_version" else getattr(args, key)
            if document.get(key) != expected:
                raise BaselineError(
                    "staging-mismatch",
                    f"{staging} describes {key}={document.get(key)!r}, not {expected!r}",
                    3,
                )
        if os.path.realpath(document["anchor"]["root"]) != os.path.realpath(args.root):
            raise BaselineError("staging-mismatch", f"{staging} anchors a different root", 3)
        recorded_tracking = (document.get("selection") or {}).get("tracking")
        if args.tracking is not None and recorded_tracking != args.tracking:
            raise BaselineError(
                "staging-mismatch",
                f"{staging} was captured with tracking={recorded_tracking!r}, "
                f"not {args.tracking!r}",
                3,
            )
        requested_rig = os.path.realpath(args.rig_dir) if args.rig_dir else None
        recorded_rig = document["anchor"].get("rig_dir")
        if recorded_rig != requested_rig:
            raise BaselineError(
                "staging-mismatch",
                f"{staging} anchors rig_dir={recorded_rig!r}, not {requested_rig!r}",
                3,
            )

    staged_blobs = tempfile.mkdtemp(prefix="rig-install-baseline-blobs-")
    published = None
    try:
        blob_dir = staged_blobs
        paths = list(args.rel_path or [])
        merged = list(args.merged_config or [])
        ignore_files = list(args.ignore_file or [])
        rig_paths = list(args.rig_path or [])
        if args.templates is not None:
            if args.layer == "project":
                rig_prefix = None
                if args.rig_dir:
                    try:
                        relative = os.path.relpath(
                            os.path.realpath(args.rig_dir), os.path.realpath(args.root)
                        )
                    except ValueError:
                        relative = ""
                    if relative and not relative.startswith(".."):
                        rig_prefix = relative.replace(os.sep, "/")
                derived_paths, derived_rig, derived_merged = derive_project_touch_set(
                    args.templates, args.providers or [], args.tracking, rig_prefix
                )
                paths.extend(derived_paths)
                if args.rig_dir is None:
                    derived_rig = []
                rig_paths.extend(derived_rig)
                merged.extend(derived_merged)
            else:
                derived_paths, derived_merged = derive_global_touch_set(
                    args.host, args.global_templates or args.templates, args.rel_prefix
                )
                paths.extend(derived_paths)
                merged.extend(derived_merged)

        for rel in sorted(set(paths)):
            if rel in document["paths"]:
                continue
            document["paths"][rel] = _capture_path(document, args.root, rel, "paths", blob_dir)
        for rel in sorted(set(rig_paths)):
            if args.rig_dir is None:
                break
            if rel in document["rig_paths"]:
                continue
            document["rig_paths"][rel] = _capture_path(
                document, args.rig_dir, rel, "rig_paths", blob_dir
            )
        for rel in sorted(set(merged)):
            if rel in document["merged_configs"]:
                continue
            document["merged_configs"][rel] = _capture_path(
                document, args.root, rel, "merged_configs", blob_dir
            )
        for rel in sorted(set(ignore_files)):
            if rel in document["ignore_files"]:
                continue
            descriptor = describe(args.root, rel, _anchors(document))
            lines = []
            if descriptor.get("state") == "file":
                try:
                    with open(os.path.join(args.root, rel), "r", encoding="utf-8") as handle:
                        lines = handle.read().splitlines()
                except (OSError, UnicodeDecodeError) as exc:
                    raise BaselineError("unreadable-path", f"cannot read {rel}: {exc}", 5) from exc
            document["ignore_files"][rel] = {"before": descriptor, "lines": lines}
            document["paths"][rel] = {"before": descriptor}

        if args.agents_file:
            agents_root = os.path.dirname(os.path.abspath(args.agents_file))
            agents_rel = os.path.basename(args.agents_file)
            if "agents_block" not in document:
                document["agents_block"] = {
                    "path": agents_rel,
                    "root": os.path.realpath(agents_root),
                    "before": describe(agents_root, agents_rel, _anchors(document)),
                    "before_blob": None,
                }
                if document["agents_block"]["before"].get("state") == "file":
                    document["agents_block"]["before_blob"] = _blob_for_file(
                        blob_dir, os.path.abspath(args.agents_file)
                    )

        final_blobs = blob_directory(final)
        created, added = publish_blobs(staged_blobs, final_blobs)
        published = (final_blobs, created, added)
        write_staging(staging, document)
    except BaseException:
        if published is not None:
            unpublish_blobs(*published)
        raise
    finally:
        shutil.rmtree(staged_blobs, ignore_errors=True)
    print(f"install-baseline: staged: {staging}")
    return 0


def _agents_after(document):
    entry = document["agents_block"]
    root = entry["root"]
    rel = entry["path"]
    descriptor = describe(root, rel, _anchors(document))
    result = {"state": descriptor.get("state")}
    if descriptor.get("state") == "file":
        try:
            with open(os.path.join(root, rel), "r", encoding="utf-8") as handle:
                text = handle.read()
        except (OSError, UnicodeDecodeError) as exc:
            raise BaselineError("unreadable-path", f"cannot read {rel}: {exc}", 5) from exc
        starts = text.count(AGENTS_START)
        ends = text.count(AGENTS_END)
        if starts != ends:
            raise BaselineError(
                "agents-block-conflict",
                f"{rel} has {starts} start and {ends} end markers",
                3,
            )
        if starts > 0:
            start = text.index(AGENTS_START)
            end = text.index(AGENTS_END)
            if start > end:
                raise BaselineError("agents-block-conflict", f"{rel} markers are reversed", 3)
            body = text[start + len(AGENTS_START):end].strip("\n")
            entry["body_sha256"] = hashlib.sha256(body.encode("utf-8")).hexdigest()
        entry["after"] = descriptor
    else:
        entry["after"] = descriptor
    return result


def finish(args):
    final = os.path.abspath(args.file)
    if os.path.lexists(final):
        print(f"install-baseline: already-complete: {final}")
        return 0
    staging = final + ".staging"
    _prepare_directory(staging)
    document = read_record(staging)
    if document is None:
        raise BaselineError("no-staging", f"no staging record at {staging}", 3)
    validate_staging_record(document, staging)
    if document.get("layer") not in LAYERS:
        raise BaselineError("invalid-record", "staging has an unknown layer", 5)

    # Caller-supplied safety net, not the installer's guarantee: install.sh
    # relies on the template-derived touch set recorded by begin().
    for rel in args.require or []:
        rel = _validate_rel(rel)
        if rel not in document.get("paths", {}):
            raise BaselineError(
                "unbaselined-path", f"refusing to finalize an unbaselined path: {rel}", 4
            )
    for rel in args.require_rig or []:
        rel = _validate_rel(rel)
        if rel not in document.get("rig_paths", {}):
            raise BaselineError(
                "unbaselined-path", f"refusing to finalize an unbaselined rig path: {rel}", 4
            )

    anchor = document["anchor"]
    root = anchor["root"]
    rig_root = anchor.get("rig_dir")
    blob_dir = blob_directory(final)

    for rel, entry in sorted(document["paths"].items()):
        after = describe(root, rel, _anchors(document))
        if after.get("state") == "other":
            raise BaselineError("unreadable-path", f"{rel} is not a regular file or directory", 5)
        entry["after"] = after
    for rel, entry in sorted(document["rig_paths"].items()):
        if not rig_root:
            raise BaselineError("invalid-record", "rig paths recorded without a rig anchor", 5)
        after = describe(rig_root, rel, _anchors(document))
        if after.get("state") == "other":
            raise BaselineError("unreadable-path", f"{rel} is not a regular file or directory", 5)
        entry["after"] = after
    for rel, entry in sorted(document["merged_configs"].items()):
        after = describe(root, rel, _anchors(document))
        entry["after"] = after
        if after.get("state") == "file":
            entry["after_blob"] = _blob_for_file(blob_dir, os.path.join(root, rel))

    ignore_records = []
    for rel, entry in sorted(document.get("ignore_files", {}).items()):
        after = describe(root, rel, _anchors(document))
        entry["after"] = after
        if after.get("state") == "file":
            try:
                with open(os.path.join(root, rel), "r", encoding="utf-8") as handle:
                    after_lines = handle.read().splitlines()
            except (OSError, UnicodeDecodeError) as exc:
                raise BaselineError("unreadable-path", f"cannot read {rel}: {exc}", 5) from exc
        else:
            after_lines = []
        before_lines = entry.get("lines") or []
        for line in after_lines:
            pre_count = before_lines.count(line)
            if after_lines.count(line) == pre_count + 1 and not any(
                record["file"] == rel and record["line"] == line for record in ignore_records
            ):
                ignore_records.append(
                    {"file": rel, "line": line, "pre_count": pre_count}
                )
    document["ignore_lines"] = ignore_records

    if "agents_block" in document:
        _agents_after(document)

    document["baseline"] = "complete"
    document["complete"] = True
    document["completed_at"] = args.completed_at or utc_now()
    document["blobs"] = os.path.basename(blob_dir)
    write_final(final, document)
    try:
        os.unlink(staging)
    except FileNotFoundError:
        pass
    except OSError:
        # The final record is already durable; a leftover staging file is
        # harmless and `finish` prefers the final record on the next run.
        pass
    print(f"install-baseline: complete: {final}")
    return 0


def check(args):
    final = os.path.abspath(args.file)
    document = read_record(final)
    complete = bool(document and document.get("complete", True))
    staging = read_record(final + ".staging")
    source = document if complete else staging
    if source is None:
        raise BaselineError("no-baseline", f"no baseline or staging record at {final}", 3)
    missing = []
    for rel in args.rel or []:
        rel = _validate_rel(rel)
        if rel not in source.get("paths", {}) and rel not in source.get("merged_configs", {}):
            missing.append(rel)
    if missing:
        raise BaselineError("unbaselined-path", "unbaselined: " + ", ".join(sorted(missing)), 4)
    return 0


def status(args):
    final = os.path.abspath(args.file)
    document = read_record(final)
    state = "complete"
    if document is None:
        document = read_record(final + ".staging")
        state = "staging" if document is not None else "missing"
    summary = {
        "file": final,
        "status": state,
        "complete": bool(document and document.get("complete", True)) if document else False,
        "layer": document.get("layer") if document else None,
        "host": document.get("host") if document else None,
        "captured_at": document.get("captured_at") if document else None,
        "paths": len(document.get("paths", {})) if document else 0,
        "rig_paths": len(document.get("rig_paths", {})) if document else 0,
        "merged_configs": len(document.get("merged_configs", {})) if document else 0,
    }
    print(json.dumps(summary, indent=2, sort_keys=True))
    return 0


class _Parser(argparse.ArgumentParser):
    def error(self, message):
        raise BaselineError("invalid-arguments", message, 2)


def build_parser():
    parser = _Parser(prog="install-baseline")
    sub = parser.add_subparsers(dest="command", required=True)

    begin_parser = sub.add_parser("begin")
    begin_parser.add_argument("--file", required=True)
    begin_parser.add_argument("--layer", required=True, choices=LAYERS)
    begin_parser.add_argument("--host", required=True, choices=HOSTS)
    begin_parser.add_argument("--root", required=True)
    begin_parser.add_argument("--rig-dir")
    begin_parser.add_argument("--target")
    begin_parser.add_argument("--templates")
    begin_parser.add_argument("--global-templates")
    begin_parser.add_argument("--rel-prefix", default="")
    begin_parser.add_argument("--providers", default="")
    begin_parser.add_argument("--tracking")
    begin_parser.add_argument("--installer-version", required=True)
    begin_parser.add_argument("--captured-at")
    begin_parser.add_argument("--rel-path", action="append", default=[])
    begin_parser.add_argument("--rig-path", action="append", default=[])
    begin_parser.add_argument("--merged-config", action="append", default=[])
    begin_parser.add_argument("--ignore-file", action="append", default=[])
    begin_parser.add_argument("--agents-file")
    begin_parser.set_defaults(handler=begin)

    finish_parser = sub.add_parser("finish")
    finish_parser.add_argument("--file", required=True)
    finish_parser.add_argument("--completed-at")
    finish_parser.add_argument("--require", action="append", default=[])
    finish_parser.add_argument("--require-rig", action="append", default=[])
    finish_parser.set_defaults(handler=finish)

    check_parser = sub.add_parser("check")
    check_parser.add_argument("--file", required=True)
    check_parser.add_argument("--rel", action="append", default=[])
    check_parser.set_defaults(handler=check)

    status_parser = sub.add_parser("status")
    status_parser.add_argument("--file", required=True)
    status_parser.set_defaults(handler=status)
    return parser


def main(argv=None):
    parser = build_parser()
    try:
        args = parser.parse_args(argv)
        if getattr(args, "providers", None):
            values = [value for value in args.providers.split(",") if value]
            unknown = sorted(set(values) - set(PROVIDERS))
            if unknown:
                raise BaselineError("invalid-providers", f"unknown providers: {', '.join(unknown)}", 2)
            args.providers = values
        else:
            args.providers = []
        if getattr(args, "tracking", None) and args.tracking not in TRACKING_MODES:
            raise BaselineError("invalid-tracking", f"unknown tracking mode: {args.tracking}", 2)
        return args.handler(args)
    except BaselineError as exc:
        print(f"install-baseline: {exc.code}: {exc.message}", file=sys.stderr)
        return exc.exit_code


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Read-only uninstall planner for The Rig (issue #1075, slice S2).

The planner answers one question without touching the tree: given the
pre-install baseline, the install manifest, the current tree, and a few
options, which paths may this uninstall delete, restore, keep, refuse, or
ignore?

`plan(baseline, manifest, tree, options)` is pure. It reads no files, writes
nothing, and makes no timestamps. The CLI wrapper at the bottom is the only
code that touches the filesystem, and it only opens files for reading.

Decision table (first matching row wins; path safety is evaluated before the
owner gate, so an unsafe path is always refused). The table is deliberately
fail-closed: an unproven path is never scheduled for destruction.

  #   gate / condition                                   action   reason
  --  -------------------------------------------------  ------   ---------------------
  1   relative path unsafe (absolute, `..`, `//`, NUL)   refuse   unsafe-path
  2   symlinked ancestor or destination                  refuse   symlink
  3   realpath outside the declared anchors              refuse   path-escape
  4   two candidate paths differ only by case            refuse   case-collision
  5   manifest owner is user / shared-rig / project-user keep     owner-user
  6   merged-config entry owner is user                  keep     owner-user
  7   manifest entry has no owner (legacy sidecar)       keep     legacy-no-owner
  8   baseline missing                                   refuse   no-baseline
  9   baseline incomplete                                refuse   incomplete-baseline
 10   no baseline evidence, manifest/merged/agents path  keep     unbaselined
 11   no baseline evidence, current under managed prefix keep     unbaselined-unowned
 12   no baseline evidence, current outside prefixes     ignore   not-rig
 13   no baseline evidence, current absent               ignore   already-removed
 14   `--keep-data` runtime path                         keep     keep-data
 15   merged config: current absent                      keep     already-removed
 16   merged config: before or after not recorded        keep     unrestorable-config
 17   merged config: current == after, before absent     delete   merged-config-created
 18   merged config: current == after, before present    restore  merged-config-restore
 19   merged config: current == before                   keep     already-at-baseline
 20   merged config: edited, surgical unmerge proven     restore  merged-config-unmerge
 21   merged config: anything else                       keep     user-edited-config
 22   AGENTS block absent, before present                keep     already-at-baseline
 23   AGENTS block absent, before absent                 ignore   already-removed
 24   AGENTS markers unbalanced                          refuse   agents-block-conflict
 25   AGENTS balance/body unverifiable                   keep     agents-block-unverified
 26   AGENTS expected body hash not recorded             keep     unrestorable-block
 27   AGENTS block body edited                           keep     agents-block-conflict
 28   AGENTS whole file != recorded after                keep     agents-block-conflict
 29   AGENTS whole file == after, before absent          delete   agents-block-remove
 30   AGENTS whole file == after, before present         restore  agents-block-restore
 31   before absent, current absent                      ignore   already-removed
 32   before absent, empty Rig-created dir               delete   rig-created-dir
 33   before absent, non-empty directory                 keep     shared-directory
 34   before absent, file with no manifest provenance    keep     unrestorable
 35   before absent, file == manifest hash               delete   rig-owned-unchanged
 36   before absent, file differs                        keep     user-modified
 37   before absent, current type conflict               keep     type-conflict
 38   before file, current == before                     keep     already-at-baseline
 39   before file, current == manifest/after             restore  restore-baseline
 40   before file, current absent                        keep     already-removed
 41   before file, current differs from both             keep     both-modified
 42   before symlink, current == after                   restore  restore-symlink
 43   before symlink, current differs                    keep     modified
 44   before directory, current directory                keep     shared-directory
 45   before directory, Rig file over it matches manifest delete  rig-owned-unchanged
 46   before directory, anything else                    keep     modified
 47   ignore line present exactly once past pre-count    restore  ignore-line-remove
 48   ignore line already absent                         keep     already-at-baseline
 49   ignore line duplicated or edited                   keep     ignore-line-edited
 50   baseline descriptor missing (malformed record)     keep     unrestorable

That is 38 distinct (action, reason) outcomes across the 50 rows; every
outcome emitted by this module appears in the table, and the test suite
asserts the vocabulary. After the per-path rows are classified, a directory
that is itself recorded `before: absent` (or sits under a recorded
`before: absent` directory) is upgraded to `delete / rig-created-dir` when
every current child is already planned for deletion, so bottom-up cleanup
removes only directories the baseline proves Rig-created and that are empty
once their quarantined children have moved. Anchors, the project root, and
`.git` are never directory candidates.

Edited merged configs are unmerged surgically only when the caller supplies
the recorded pre/post/current text (the CLI reads the baseline blobs and
current file after hash verification): the added keys/elements are derived
from `before -> after` and removed from the current JSON structure or by a
line-preserving TOML edit. If that cannot be proven safe the row stays
`keep / user-edited-config`.

Rows are canonical and sorted by path. `plan_sha256` hashes
`{"kind": "uninstall-plan", "schema_version": 1, "rows": [...]}` with sorted
keys and no timestamps, so a second dry run over the same inputs is
byte-identical. The planner never emits a `delete` for a path whose current
bytes do not match exactly what the manifest or baseline recorded as installed.

Rig-relative rows: a manifest names the Rig data tree as `.rig/<rel>` in every
tracking mode, but the baseline stores those paths in two different buckets.
Repo/exclude tracking folds them into `paths` (the tree is inside the project),
while external/stealth tracking records them in `rig_paths` relative to the rig
directory, which lives outside the project anchor. When the caller supplies
`options["rig_root"]`, `rig_paths` entries become `.rig/<rel>` candidates and
every `.rig/`-prefixed row is resolved under that root. Callers that omit
`rig_root` keep the old single-root behaviour, so nothing is planned from a
bucket whose root the caller never declared.
"""

import argparse
import fnmatch
import hashlib
import json
import os
import posixpath
import re
import stat
import sys

SCHEMA_VERSION = 1
PLAN_KIND = "uninstall-plan"
ACTIONS = ("delete", "restore", "keep", "refuse", "ignore")
RIG_OWNERS = frozenset(("rig",))
USER_OWNERS = frozenset(("user", "shared-rig", "project-user"))

AGENTS_START = "<!-- rig:global-brain:start -->"
AGENTS_END = "<!-- rig:global-brain:end -->"

# Prefixes the installer's own path classifier treats as Rig-managed. Used only
# to decide whether an unreferenced current path is worth reporting as
# "unbaselined" (keep) versus ignored as somebody else's file.
DEFAULT_MANAGED_PREFIXES = (
    ".rig/",
    ".rigpath",
    ".claude/",
    ".codex/",
    ".agents/",
    ".husky/",
    ".git/hooks/",
    "bin/rig",
    "rig-rules/",
    "skill",
    "skills/",
)

# Runtime evidence that survives `--keep-data`. These paths are not user prose;
# they are Rig-generated session, upgrade, backup, and report state. Every
# prefix is the location the installer or the installed CLI actually writes,
# relative to the project root (the rig directory inside it, or the external
# rig tree whose rows are still named `.rig/<rel>`):
#
#   <rig>/upgrade-reports/          install.sh upgrade_report_dir()      (:3935, :3937)
#   <rig>/upgrade-conflicts/        install.sh upgrade_conflict_root()   (:5602, :5604)
#   <rig>/backups/                  install.sh BACKUP_DIR (external)     (:4647)
#                                   bin/rig doctor-fix backups           (:1674)
#   <rig>/preflight-snapshots/      install.sh preflight_snapshot_project() (:4936)
#   <target>/.rig-backup/           install.sh BACKUP_DIR (repo/exclude) (:4649)
#                                   its nested preflight-snapshots/      (:4938)
#   <rig>/memory/sessions/          bin/rig session records
#   <rig>/memory/tips/              tips delivery state
#   <rig>/memory/agent-artifacts.jsonl
#   <rig>/memory/.rig-watch/        watcher registry + status/log files   (bin/rig :4772)
#   <rig>/memory/session-decisions/ rig session decision append          (bin/rig :700)
#   <rig>/memory/snapshot-backups/  bin/rig-snapshot.py write-snapshot   (:282, :317)
#   <rig>/memory/workflow-lock-archive/ bin/rig-snapshot.py stale-lock recovery (:663)
#   <rig>/memory/artifacts-trash/   /rig-session-end quarantined user scratch   (rig-session-end.md:668)
#   <rig>/memory/captures/          rig-capture command-output logs      (bin/rig-capture:118)
#   <rig>/memory/.snapshot-draft-*.md, .snapshot-shared-draft-*.md  /rig-session-end scripts
#   <rig>/memory/.snapshot-*.tmp    rig-snapshot.py atomic_write temp    (:123)
#   <rig>/memory/.snapshot-write.lock, .snapshot-write-in-progress  rig-snapshot.py
#                                   (:320, :379, :483, :491)
#   <rig>/memory/.memory-workflow-gate.lock, .memory-workflow-in-progress
#                                   rig-snapshot.py workflow lock        (:617, :625)
#   <rig>/memory/opencode-observations.jsonl  installed observer plugin  (rig-observer.ts:32; rig :6147)
#   <rig>/memory/opencode-lifecycle.jsonl     installed lifecycle plugin (rig :2909; core.mjs:63)
#   <rig>/memory/opencode-lifecycle.jsonl.1   the rotated log            (rig-lifecycle.ts:91)
#   <rig>/memory/verification-evidence.json/.md  /rig-verify writer      (rig-verify.md:786)
#
# A prefix ending in `/` matches that directory and everything under it; other
# entries match the exact path or a directory beneath it. An entry containing
# `*` is an fnmatch pattern for dynamic runtime filenames. Hook/process markers
# and locks outside this list are not covered yet.
#
# `$HOME/.rig/upgrade-reports` is the machine-level report root (install.sh
# :3770); it is outside every layer tree, so a layer plan never sees it.
DEFAULT_RUNTIME_PREFIXES = (
    ".rig/upgrade-reports/",
    ".rig/upgrade-conflicts/",
    ".rig/backups/",
    ".rig/preflight-snapshots/",
    ".rig/.rig-backup/",
    ".rig-backup/",
    ".rig/memory/sessions/",
    ".rig/memory/tips/",
    ".rig/memory/agent-artifacts.jsonl",
    ".rig/memory/.rig-watch/",
    ".rig/memory/session-decisions/",
    ".rig/memory/snapshot-backups/",
    ".rig/memory/workflow-lock-archive/",
    ".rig/memory/artifacts-trash/",
    ".rig/memory/captures/",
    ".rig/memory/.snapshot-draft-*.md",
    ".rig/memory/.snapshot-shared-draft-*.md",
    ".rig/memory/.snapshot-*.tmp",
    ".rig/memory/.snapshot-write.lock",
    ".rig/memory/.snapshot-write-in-progress",
    ".rig/memory/.memory-workflow-gate.lock",
    ".rig/memory/.memory-workflow-in-progress",
    ".rig/memory/opencode-observations.jsonl",
    ".rig/memory/opencode-lifecycle.jsonl",
    ".rig/memory/opencode-lifecycle.jsonl.1",
    ".rig/memory/verification-evidence.json",
    ".rig/memory/verification-evidence.md",
)


class PlanError(ValueError):
    """A malformed input document. Callers fail closed with exit 69."""


def _require_mapping(value, label):
    if not isinstance(value, dict):
        raise PlanError(f"{label} must be an object")
    return value


def _descriptor(value, label="descriptor"):
    """Return the canonical descriptor for one path state.

    Accepts both `state` and `kind` spellings so fixtures can follow either
    plan draft. Unknown states are rejected rather than guessed.
    """
    if value is None:
        return {"state": "absent"}
    if not isinstance(value, dict):
        raise PlanError(f"{label} must be an object")
    state = value.get("state", value.get("kind", "absent"))
    if state in (None, "absent"):
        return {"state": "absent"}
    if state == "directory":
        state = "dir"
    if state not in ("file", "symlink", "dir", "other"):
        raise PlanError(f"{label} has an unknown state: {state!r}")
    result = {"state": state}
    for key in (
        "sha256",
        "mode",
        "size",
        "target",
        "empty",
        "realpath",
        "symlink_ancestor",
        "balanced",
        "body_sha256",
        "present",
        "lines",
    ):
        if key in value and value[key] is not None:
            result[key] = value[key]
    block = value.get("agents_block")
    if isinstance(block, dict):
        # A block descriptor is side data, not a path state: it has no
        # `state` field and must not inherit the parent's.
        nested = {}
        for key in ("present", "balanced", "body_sha256"):
            if key in block and block[key] is not None:
                nested[key] = block[key]
        result["agents_block"] = nested
    return result


def _before(entry):
    if not isinstance(entry, dict) or "before" not in entry:
        return None
    return _descriptor(entry.get("before"), "baseline before")


def _after(entry, manifest_entry):
    if isinstance(entry, dict) and "after" in entry:
        return _descriptor(entry.get("after"), "baseline after")
    digest = _manifest_sha(manifest_entry)
    if digest:
        return {"state": "file", "sha256": digest}
    return None


def _manifest_sha(entry):
    if not isinstance(entry, dict):
        return None
    digest = entry.get("sha256")
    return digest if isinstance(digest, str) and digest else None


def _manifest_local_sha(entry):
    if not isinstance(entry, dict):
        return None
    digest = entry.get("local_sha256")
    return digest if isinstance(digest, str) and digest else None


def _manifest_owner(entry):
    if not isinstance(entry, dict):
        return None
    owner = entry.get("owner")
    if owner in RIG_OWNERS or owner in USER_OWNERS:
        return owner
    return None


def _manifest_entries(manifest):
    """Return the per-path entries from a manifest sidecar or a flat mapping."""
    if manifest is None:
        return {}
    document = _require_mapping(manifest, "manifest")
    entries = document.get("entries")
    if entries is not None:
        return _require_mapping(entries, "manifest.entries")
    flat = {}
    for path, entry in document.items():
        if path.startswith("_") or path in ("schema", "schema_version", "merged_configs"):
            continue
        if isinstance(entry, dict):
            flat[path] = entry
    return flat


def _manifest_merged(manifest):
    if not isinstance(manifest, dict):
        return {}
    merged = manifest.get("merged_configs")
    if merged is None:
        return {}
    return _require_mapping(merged, "manifest.merged_configs")


def _baseline_view(baseline):
    """Normalise a baseline document into paths, merged configs, and side data."""
    view = {
        "status": "present",
        "paths": {},
        "rig_paths": {},
        "merged": {},
        "agents_block": None,
        "ignore_lines": [],
    }
    if baseline is None:
        view["status"] = "missing"
        return view
    document = _require_mapping(baseline, "baseline")
    if document.get("baseline") == "missing":
        view["status"] = "missing"
        return view
    if document.get("schema_version") not in (None, SCHEMA_VERSION):
        raise PlanError("unsupported baseline schema_version")
    if document.get("complete", True) is False:
        view["status"] = "incomplete"
    raw_paths = document.get("paths")
    if raw_paths is None:
        raw_paths = {
            path: entry
            for path, entry in document.items()
            if isinstance(entry, dict) and ("before" in entry or "after" in entry)
        }
    view["paths"] = _require_mapping(raw_paths, "baseline.paths")
    # External and stealth tracking keep the Rig tree outside the project
    # anchor, so its pre/post descriptors sit in their own bucket, relative to
    # the rig directory rather than to the project root.
    view["rig_paths"] = _require_mapping(
        document.get("rig_paths") or {}, "baseline.rig_paths"
    )
    view["merged"] = _require_mapping(
        document.get("merged_configs") or {}, "baseline.merged_configs"
    )
    block = document.get("agents_block")
    if block is not None:
        view["agents_block"] = _require_mapping(block, "baseline.agents_block")
    ignore = document.get("ignore_lines") or []
    if not isinstance(ignore, list):
        raise PlanError("baseline.ignore_lines must be an array")
    view["ignore_lines"] = ignore
    return view


def _tree_paths(tree):
    if tree is None:
        return {}
    document = _require_mapping(tree, "tree")
    paths = document.get("paths")
    if paths is not None:
        return _require_mapping(paths, "tree.paths")
    return document


def _tree_dirs(tree):
    if tree is None:
        return {}
    document = _require_mapping(tree, "tree")
    dirs = document.get("dirs")
    if dirs is None:
        return {}
    return _require_mapping(dirs, "tree.dirs")


def _unsafe_path(path):
    """Return a refusal reason when a relative path is not safely confined."""
    if not isinstance(path, str) or not path:
        return "unsafe-path"
    if "\x00" in path or "\n" in path or "\r" in path or "\t" in path:
        return "unsafe-path"
    if path.startswith(("/", "~")) or "\\" in path:
        return "unsafe-path"
    if ":" in path.split("/", 1)[0]:
        return "unsafe-path"
    if posixpath.normpath(path) != path or path in (".", ".."):
        return "unsafe-path"
    parts = path.split("/")
    if any(part in ("", ".", "..") for part in parts):
        return "unsafe-path"
    return None


def _rig_prefix(options):
    """Return the row prefix the manifest uses for Rig-relative paths."""
    prefix = options.get("rig_prefix") or ".rig"
    if not isinstance(prefix, str):
        raise PlanError("rig_prefix must be a string")
    return prefix.strip("/") or ".rig"


def _rig_crumb(path, prefix):
    """Return the rig-relative crumb of a row, or None when it is not one."""
    if path == prefix:
        return ""
    if isinstance(path, str) and path.startswith(prefix + "/"):
        return path[len(prefix) + 1 :]
    return None


def _rig_row_path(rel, prefix):
    return prefix if not rel else f"{prefix}/{rel}"


def _path_safety(path, descriptor, options):
    reason = _unsafe_path(path)
    if reason:
        return reason
    if descriptor.get("symlink_ancestor"):
        return "symlink"
    if descriptor.get("state") == "symlink":
        return "symlink"
    symlinks = options.get("symlinks") or ()
    if isinstance(symlinks, (list, tuple, set, frozenset)):
        parts = path.split("/")
        for index in range(1, len(parts)):
            if "/".join(parts[:index]) in symlinks:
                return "symlink"
        if path in symlinks:
            return "symlink"
    roots = options.get("anchor_roots") or ()
    realpath = descriptor.get("realpath")
    if roots and isinstance(realpath, str) and realpath:
        expected = {
            posixpath.normpath(posixpath.join(root, path))
            for root in roots
            if isinstance(root, str)
        }
        # A rig-relative row addresses the rig repository's own tree, which is
        # a different anchor when tracking is external or stealth.
        rig_root = options.get("rig_root")
        if isinstance(rig_root, str) and rig_root:
            crumb = _rig_crumb(path, _rig_prefix(options))
            if crumb is not None:
                expected.add(
                    posixpath.normpath(posixpath.join(rig_root, crumb))
                    if crumb
                    else posixpath.normpath(rig_root)
                )
        if posixpath.normpath(realpath) not in expected:
            return "path-escape"
    return None


def _is_under(path, prefixes):
    for prefix in prefixes:
        if not isinstance(prefix, str) or not prefix:
            continue
        if "*" in prefix:
            if fnmatch.fnmatchcase(path, prefix):
                return True
        elif prefix.endswith("/"):
            if path == prefix[:-1] or path.startswith(prefix):
                return True
        elif path == prefix or path.startswith(prefix + "/"):
            return True
    return False


def _row(path, action, reason, before, after):
    if action not in ACTIONS:
        raise PlanError(f"unknown action: {action}")
    return {
        "path": path,
        "action": action,
        "reason": reason,
        "before": before,
        "after": after,
    }


def _apply_directory_cleanup(rows, view, paths, dir_snapshots, options):
    """Upgrade proven Rig-created directories to delete when they will empty.

    A directory is proven Rig-created when the baseline recorded it
    `before: absent` / `after: dir`, or when it sits under a directory that
    was. It is only scheduled for deletion when every current child is
    already planned for deletion, so a user file always keeps its directory.
    """
    keep_data = bool(options.get("keep_data"))
    runtime = tuple(options.get("runtime_prefixes") or DEFAULT_RUNTIME_PREFIXES)
    rig_prefix = _rig_prefix(options)
    rig_root = options.get("rig_root")
    rig_enabled = isinstance(rig_root, str) and bool(rig_root)
    row_map = {row["path"]: row for row in rows}

    def rig_dir_entry(entry):
        if not isinstance(entry, dict):
            return False
        before = _before(entry)
        after = _after(entry, None)
        return (
            before is not None
            and before.get("state") == "absent"
            and after is not None
            and after.get("state") == "dir"
        )

    recorded = {}
    for path, entry in view["paths"].items():
        if rig_dir_entry(entry):
            recorded[path] = entry
    if rig_enabled:
        for rel, entry in view["rig_paths"].items():
            if not rel or not rig_dir_entry(entry):
                continue
            recorded[_rig_row_path(rel, rig_prefix)] = entry

    def dir_descriptor(path):
        for source in (paths, dir_snapshots):
            descriptor = source.get(path)
            if isinstance(descriptor, dict) and descriptor.get("state") == "dir":
                return descriptor
        return None

    def present_children(path, descriptor):
        if isinstance(descriptor.get("entries"), list):
            return [name for name in descriptor["entries"] if isinstance(name, str)]
        if descriptor.get("empty") is True:
            return []
        names = set()
        for source in (paths, dir_snapshots):
            for candidate, child_desc in source.items():
                if not candidate.startswith(path + "/"):
                    continue
                if not isinstance(child_desc, dict) or child_desc.get("state") == "absent":
                    continue
                rest = candidate[len(path) + 1:]
                if rest:
                    names.add(rest.split("/", 1)[0])
        if not names and descriptor.get("empty") is False:
            return None  # unknown contents: never guess
        return sorted(names)

    candidates = set(recorded)
    for row in rows:
        if row["action"] != "delete":
            continue
        parts = row["path"].split("/")
        for index in range(1, len(parts)):
            candidates.add("/".join(parts[:index]))

    deleted = {row["path"] for row in rows if row["action"] == "delete"}
    ordered = sorted(candidates, key=lambda value: (-value.count("/"), value))
    for path in ordered:
        if not path or path == ".git" or path.startswith(".git/"):
            continue
        if path == rig_prefix and options.get("rig_dir_external"):
            continue
        descriptor = dir_descriptor(path)
        if descriptor is None:
            continue
        proven = path in recorded
        if not proven:
            parts = path.split("/")
            for index in range(1, len(parts)):
                if "/".join(parts[:index]) in recorded:
                    proven = True
                    break
        if not proven:
            continue
        existing = row_map.get(path)
        if existing is not None:
            if existing["action"] == "refuse":
                continue
            if existing["action"] == "keep" and existing["reason"] != "shared-directory":
                continue
            if existing["action"] == "ignore":
                continue
        if keep_data and _is_under(path, runtime):
            continue
        safety = _path_safety(path, descriptor, options)
        if safety:
            continue
        children = present_children(path, descriptor)
        if children is None:
            continue  # unknown non-empty directory
        covered = all((path + "/" + name) in deleted for name in children)
        if covered and (children or path in recorded):
            before = _before(recorded[path]) if path in recorded else None
            after = _after(recorded[path], None) if path in recorded else None
            row_map[path] = _row(path, "delete", "rig-created-dir", before, after)
            deleted.add(path)
            continue
        if existing is None:
            descended_deletes = any(
                item.startswith(path + "/") for item in deleted
            )
            if path in recorded or descended_deletes:
                row_map[path] = _row(path, "keep", "shared-directory", None, None)
    return sorted(row_map.values(), key=lambda row: row["path"])


# ---------------------------------------------------------------------------
# Surgical merged-config unmerge
# ---------------------------------------------------------------------------

_TOML_TOOLS = None


def _canonical_json(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True)


def _json_same(left, right):
    """Type-strict JSON equality: Python `==` treats True == 1 and False == 0."""
    return _canonical_json(left) == _canonical_json(right)


def _json_remove_rig_value(current, after_value):
    """Remove an installer-added JSON value from current.

    Returns a dict with `value`, `empty`, `changed`, and `unsafe`. Only values
    still equal to what the installer wrote are removed; user extras inside a
    Rig-added container are kept.
    """
    if isinstance(current, dict) and isinstance(after_value, dict):
        result = dict(current)
        changed = False
        for key, expected in after_value.items():
            if key not in result:
                continue
            outcome = _json_remove_rig_value(result[key], expected)
            if outcome["unsafe"]:
                return {"value": current, "empty": False, "changed": False,
                        "unsafe": outcome["unsafe"]}
            if outcome["empty"]:
                del result[key]
                changed = True
            elif outcome["changed"]:
                result[key] = outcome["value"]
                changed = True
        return {"value": result, "empty": not result, "changed": changed, "unsafe": None}
    if isinstance(current, list) and isinstance(after_value, list):
        remaining = list(current)
        changed = False
        for expected in after_value:
            for position, item in enumerate(remaining):
                if _json_same(item, expected):
                    remaining.pop(position)
                    changed = True
                    break
        return {"value": remaining, "empty": not remaining, "changed": changed,
                "unsafe": None}
    if _json_same(current, after_value):
        return {"value": None, "empty": True, "changed": True, "unsafe": None}
    return {"value": current, "empty": False, "changed": False,
            "unsafe": "merged-key-modified"}


def _json_unmerge(current, before, after):
    """Return (new_value, changed, unsafe_reason) keeping user edits."""
    if isinstance(before, dict) and isinstance(after, dict):
        if not isinstance(current, dict):
            return current, False, "merged-key-modified"
        result = dict(current)
        changed = False
        for key, after_value in after.items():
            if key not in before:
                if key not in result:
                    continue
                outcome = _json_remove_rig_value(result[key], after_value)
                if outcome["unsafe"]:
                    return current, False, outcome["unsafe"]
                if outcome["empty"]:
                    del result[key]
                    changed = True
                elif outcome["changed"]:
                    result[key] = outcome["value"]
                    changed = True
                continue
            if key not in result:
                continue  # the user already removed this key; nothing to undo
            new_child, child_changed, unsafe = _json_unmerge(
                result[key], before[key], after_value
            )
            if unsafe:
                return current, False, unsafe
            if child_changed:
                result[key] = new_child
                changed = True
        return result, changed, None
    if isinstance(before, list) and isinstance(after, list):
        if not isinstance(current, list):
            return current, False, "merged-key-modified"
        before_counts = {}
        for item in before:
            key = _canonical_json(item)
            before_counts[key] = before_counts.get(key, 0) + 1
        after_counts = {}
        for item in after:
            key = _canonical_json(item)
            after_counts[key] = after_counts.get(key, 0) + 1
        added = {}
        for key, count in after_counts.items():
            extra = count - before_counts.get(key, 0)
            if extra > 0:
                added[key] = extra
        if not added:
            return current, False, None
        result = []
        remaining = dict(added)
        changed = False
        for item in current:
            key = _canonical_json(item)
            if remaining.get(key, 0) > 0:
                remaining[key] -= 1
                changed = True
                continue
            result.append(item)
        return result, changed, None
    if not _json_same(before, after) and _json_same(current, after):
        return before, True, None
    return current, False, None


def _json_detect_indent(text):
    import re as _re
    match = _re.search(r'(?m)^([ \t]+)(?:"(?:\\.|[^"\\])*"|\{)', text)
    if not match:
        return None
    spaces = match.group(1)
    if "\t" in spaces:
        return "\t"
    return len(spaces)


def _json_dump_like(value, current_text):
    if current_text.lstrip().startswith(("{", "[")) and "\n" not in current_text.strip():
        separators = (", ", ": ") if '": ' in current_text else (",", ":")
        text = json.dumps(value, separators=separators, ensure_ascii=False)
    else:
        indent = _json_detect_indent(current_text)
        if indent is None:
            indent = 2
        ensure_ascii = all(ord(char) < 128 for char in current_text)
        text = json.dumps(
            value, indent=indent, ensure_ascii=ensure_ascii, sort_keys=False
        )
    if current_text.endswith("\n") and not text.endswith("\n"):
        text += "\n"
    elif not current_text.endswith("\n") and text.endswith("\n"):
        text = text[:-1]
    return text


def _surgical_json(before_text, after_text, current_text):
    try:
        before = json.loads(before_text)
        after = json.loads(after_text)
        current = json.loads(current_text)
    except ValueError:
        return {"ok": False, "changed": False, "reason": "invalid-json"}
    if not (isinstance(before, dict) and isinstance(after, dict)
            and isinstance(current, dict)):
        return {"ok": False, "changed": False, "reason": "json-not-object"}
    new_value, changed, unsafe = _json_unmerge(current, before, after)
    if unsafe:
        return {"ok": False, "changed": False, "reason": unsafe}
    if not changed or _json_same(new_value, current):
        return {"ok": True, "changed": False, "text": current_text}
    rendered = _json_dump_like(new_value, current_text)
    try:
        if not _json_same(json.loads(rendered), new_value):
            return {"ok": False, "changed": False, "reason": "json-render-mismatch"}
    except ValueError:
        return {"ok": False, "changed": False, "reason": "json-render-invalid"}
    return {"ok": True, "changed": True, "text": rendered}


def _toml_tools():
    global _TOML_TOOLS
    if _TOML_TOOLS is None:
        import importlib.util
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "merge-toml.py")
        spec = importlib.util.spec_from_file_location("rig_uninstall_merge_toml", path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        _TOML_TOOLS = module
    return _TOML_TOOLS


def _toml_line_patch(raw_text, block_name, remove_keys, replace_values, tools):
    body = tools.block_body(raw_text, block_name)
    header = raw_text[: len(raw_text) - len(body)]
    out = []
    changed = False
    for line in body.splitlines(keepends=True):
        stripped = line.strip()
        if stripped and not stripped.startswith("#") and not stripped.startswith("["):
            bare = line.rstrip("\r\n")
            ending = line[len(bare):]
            match = tools._KV_RE.match(bare)
            if match:
                key = match.group(1)
                if key in remove_keys:
                    changed = True
                    continue
                if key in replace_values:
                    out.append(bare[: match.start(2)] + replace_values[key] + ending)
                    changed = True
                    continue
        out.append(line)
    return header + "".join(out), changed


def _toml_block_has_keys(raw_text, block_name, tools):
    body = tools.block_body(raw_text, block_name)
    for line in body.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or stripped.startswith("["):
            continue
        return True
    return False


def _toml_block_has_comments(raw_text, block_name, tools):
    body = tools.block_body(raw_text, block_name)
    return any(line.strip().startswith("#") for line in body.splitlines())


def _surgical_toml(before_text, after_text, current_text):
    tools = _toml_tools()
    for label, text in (
        ("before", before_text),
        ("after", after_text),
        ("current", current_text),
    ):
        error = tools.validate_toml(text)
        if error:
            return {"ok": False, "changed": False,
                    "reason": "invalid-toml-%s" % label}
    _before_order, before_blocks = tools.parse_blocks(before_text)
    _after_order, after_blocks = tools.parse_blocks(after_text)
    current_order, current_blocks = tools.parse_blocks(current_text)
    parts = []
    changed = False
    for name in current_order:
        raw = current_blocks[name]
        if name not in after_blocks:
            parts.append(raw)
            continue
        after_raw = after_blocks[name]
        if name not in before_blocks:
            if (
                tools.normalize_trailing_blank_lines(raw)
                == tools.normalize_trailing_blank_lines(after_raw)
            ):
                changed = True
                continue
            if "#" in name:
                return {"ok": False, "changed": False, "reason": "toml-modified-table"}
            after_fields = tools.parse_simple_fields(tools.block_body(after_raw, name))
            current_fields = tools.parse_simple_fields(tools.block_body(raw, name))
            if after_fields is None or current_fields is None:
                return {"ok": False, "changed": False,
                        "reason": "toml-unmerge-unsupported"}
            remove_keys = set()
            for key, expected in after_fields.items():
                if key not in current_fields:
                    continue
                if current_fields[key] != expected:
                    return {"ok": False, "changed": False,
                            "reason": "merged-key-modified"}
                remove_keys.add(key)
            if not remove_keys:
                parts.append(raw)
                continue
            patched, block_changed = _toml_line_patch(raw, name, remove_keys, {}, tools)
            if not block_changed:
                parts.append(raw)
                continue
            changed = True
            # Keep the block when any keys or user comments remain. Dropping a
            # comment-only table would destroy user prose the unmerge never
            # owned, so the Rig-added header stays as an empty table instead.
            if (_toml_block_has_keys(patched, name, tools)
                    or _toml_block_has_comments(patched, name, tools)):
                parts.append(patched)
            continue
        before_raw = before_blocks[name]
        before_fields = tools.parse_simple_fields(tools.block_body(before_raw, name))
        after_fields = tools.parse_simple_fields(tools.block_body(after_raw, name))
        current_fields = tools.parse_simple_fields(tools.block_body(raw, name))
        if before_fields is not None and after_fields is not None and current_fields is not None:
            remove_keys = set()
            replace_values = {}
            unsafe = False
            for key, expected in after_fields.items():
                if key not in before_fields:
                    if key not in current_fields:
                        continue
                    if current_fields[key] != expected:
                        unsafe = True
                        break
                    remove_keys.add(key)
                    continue
                if expected == before_fields[key]:
                    continue
                if key not in current_fields:
                    continue
                if current_fields[key] != expected:
                    unsafe = True
                    break
                replace_values[key] = before_fields[key]
            if unsafe:
                return {"ok": False, "changed": False, "reason": "merged-key-modified"}
            if remove_keys or replace_values:
                patched, block_changed = _toml_line_patch(
                    raw, name, remove_keys, replace_values, tools
                )
                if block_changed:
                    parts.append(patched)
                    changed = True
                    continue
            parts.append(raw)
            continue
        if (
            tools.normalize_trailing_blank_lines(raw)
            == tools.normalize_trailing_blank_lines(after_raw)
            and tools.normalize_trailing_blank_lines(before_raw)
            != tools.normalize_trailing_blank_lines(after_raw)
        ):
            parts.append(before_raw)
            changed = True
            continue
        parts.append(raw)
    rendered = "".join(parts)
    if not changed or rendered == current_text:
        return {"ok": True, "changed": False, "text": current_text}
    error = tools.validate_toml(rendered)
    if error:
        return {"ok": False, "changed": False, "reason": "toml-render-invalid"}
    return {"ok": True, "changed": True, "text": rendered}


def surgical_unmerge(path, before_text, after_text, current_text):
    """Remove installer-added keys from an edited merged JSON/TOML config.

    Returns `{ok, changed, text}` or `{ok: False, changed: False, reason}`.
    Never reformats a TOML file; a JSON file is re-rendered with the current
    file's indentation only after the structural removal succeeds.
    """
    if not all(isinstance(text, str) for text in (before_text, after_text, current_text)):
        return {"ok": False, "changed": False, "reason": "missing-content"}
    if isinstance(path, str) and path.endswith(".json"):
        return _surgical_json(before_text, after_text, current_text)
    if isinstance(path, str) and path.endswith(".toml"):
        return _surgical_toml(before_text, after_text, current_text)
    return {"ok": False, "changed": False, "reason": "unsupported-config-format"}


def _merged_decision(path, merged, baseline_paths, current, manifest_merged, contents=None):
    entry = merged.get(path) if isinstance(merged, dict) else None
    if not isinstance(entry, dict):
        entry = {}
    before = _before(entry)
    if before is None and isinstance(baseline_paths.get(path), dict):
        before = _before(baseline_paths[path])
    after = None
    if "after" in entry:
        after = _descriptor(entry.get("after"), "merged config after")
    else:
        sidecar = manifest_merged.get(path) if isinstance(manifest_merged, dict) else None
        digest = None
        if isinstance(sidecar, dict):
            digest = sidecar.get("sha256")
        if not isinstance(digest, str) or not digest:
            digest = None
        if digest:
            after = {"state": "file", "sha256": digest}
    if after is None:
        return _row(path, "keep", "unrestorable-config", before, None)
    if current.get("state") == "absent":
        return _row(path, "keep", "already-removed", before, after)
    after_sha = after.get("sha256")
    if (
        isinstance(after_sha, str)
        and after_sha
        and current.get("state") == "file"
        and current.get("sha256") == after_sha
    ):
        if before is None:
            # The baseline has no pre-merge descriptor for this path, so the
            # planner cannot prove the file was absent before the install.
            return _row(path, "keep", "unrestorable-config", before, after)
        if before.get("state") == "absent":
            return _row(path, "delete", "merged-config-created", before, after)
        return _row(path, "restore", "merged-config-restore", before, after)
    if (
        before is not None
        and before.get("state") == "file"
        and current.get("state") == "file"
        and current.get("sha256") == before.get("sha256")
    ):
        return _row(path, "keep", "already-at-baseline", before, after)
    if (
        before is not None
        and before.get("state") == "file"
        and after.get("state") == "file"
        and current.get("state") == "file"
        and isinstance(current.get("sha256"), str)
        and isinstance(contents, dict)
        and all(isinstance(contents.get(key), str)
                for key in ("before", "after", "current"))
    ):
        outcome = surgical_unmerge(
            path, contents["before"], contents["after"], contents["current"]
        )
        if outcome.get("ok") and outcome.get("changed"):
            row = _row(path, "restore", "merged-config-unmerge", before, after)
            row["current"] = {"state": "file", "sha256": current.get("sha256")}
            return row
    return _row(path, "keep", "user-edited-config", before, after)


def _agents_decision(path, block, baseline_paths, current):
    entry = block if isinstance(block, dict) else {}
    before = _before(entry)
    if before is None and isinstance(baseline_paths.get(path), dict):
        before = _before(baseline_paths[path])
    after = _after(entry, None)
    if after is None and isinstance(baseline_paths.get(path), dict):
        after = _after(baseline_paths[path], None)
    expected_body = entry.get("body_sha256")
    state = current.get("agents_block")
    if not isinstance(state, dict):
        state = current
    present = state.get("present")
    balanced = state.get("balanced")
    body = state.get("body_sha256")
    if present is None:
        present = balanced is not None or body is not None
    if not present:
        if before is not None and before.get("state") != "absent":
            return _row(path, "keep", "already-at-baseline", before, after)
        return _row(path, "ignore", "already-removed", before, after)
    if balanced is False:
        return _row(path, "refuse", "agents-block-conflict", before, after)
    if balanced is None:
        return _row(path, "keep", "agents-block-unverified", before, after)
    if not isinstance(expected_body, str) or not expected_body:
        return _row(path, "keep", "unrestorable-block", before, after)
    if body != expected_body:
        return _row(path, "keep", "agents-block-conflict", before, after)
    # The block body is only one part of the file. Removing or restoring the
    # block is safe only when the WHOLE file is still exactly what the install
    # wrote; any edit outside the markers belongs to the user and must survive.
    if (
        after is None
        or after.get("state") != "file"
        or not isinstance(after.get("sha256"), str)
        or not after.get("sha256")
        or current.get("state") != "file"
        or current.get("sha256") != after.get("sha256")
    ):
        return _row(path, "keep", "agents-block-conflict", before, after)
    if before is None or before.get("state") == "absent":
        return _row(path, "delete", "agents-block-remove", before, after)
    return _row(path, "restore", "agents-block-restore", before, after)


def _ignore_decision(path, records, baseline_paths, current):
    lines = current.get("lines")
    if not isinstance(lines, list):
        return None
    remove = 0
    for record in records:
        if not isinstance(record, dict):
            raise PlanError("ignore_lines entries must be objects")
        line = record.get("line")
        pre_count = record.get("pre_count", 0)
        if not isinstance(line, str) or not isinstance(pre_count, int):
            raise PlanError("ignore_lines needs a string line and integer pre_count")
        count = lines.count(line)
        if count == pre_count + 1:
            remove += 1
        elif count > pre_count + 1:
            return _row(path, "keep", "ignore-line-edited", None, None)
    if remove == 0:
        return _row(path, "keep", "already-at-baseline", None, None)
    before = _before(baseline_paths.get(path))
    return _row(path, "restore", "ignore-line-remove", before, None)


def _normal_decision(path, entry, manifest_entry, current):
    before = _before(entry)
    after = _after(entry, manifest_entry)
    manifest_sha = _manifest_sha(manifest_entry)
    local_sha = _manifest_local_sha(manifest_entry)
    if before is None:
        return _row(path, "keep", "unrestorable", None, after)
    state = current.get("state")

    if before.get("state") == "absent":
        if state == "absent":
            return _row(path, "ignore", "already-removed", before, after)
        if state == "dir":
            if (
                after is not None
                and after.get("state") == "dir"
                and current.get("empty")
            ):
                return _row(path, "delete", "rig-created-dir", before, after)
            return _row(path, "keep", "shared-directory", before, after)
        if state == "file":
            digest = current.get("sha256")
            # Deletion needs current provenance, not just a baseline "after".
            # A baseline-only path, or a path whose manifest disagrees with the
            # bytes on disk, has no proof that this exact file is the one Rig
            # installed, so it is never scheduled for destruction.
            if manifest_entry is None or not manifest_sha:
                return _row(path, "keep", "unrestorable", before, after)
            if digest == manifest_sha:
                return _row(path, "delete", "rig-owned-unchanged", before, after)
            if local_sha and digest == local_sha:
                return _row(path, "keep", "user-modified", before, after)
            return _row(path, "keep", "user-modified", before, after)
        return _row(path, "keep", "type-conflict", before, after)

    if before.get("state") == "file":
        if state == "file" and current.get("sha256") == before.get("sha256"):
            return _row(path, "keep", "already-at-baseline", before, after)
        if state == "file" and manifest_sha and current.get("sha256") == manifest_sha:
            return _row(path, "restore", "restore-baseline", before, after)
        if (
            state == "file"
            and after is not None
            and after.get("sha256")
            and current.get("sha256") == after.get("sha256")
        ):
            return _row(path, "restore", "restore-baseline", before, after)
        if state == "absent":
            return _row(path, "keep", "already-removed", before, after)
        return _row(path, "keep", "both-modified", before, after)

    if before.get("state") == "symlink":
        if (
            state == "symlink"
            and after is not None
            and after.get("state") == "symlink"
            and current.get("target") == after.get("target")
        ):
            return _row(path, "restore", "restore-symlink", before, after)
        if state == "symlink" and current.get("target") == before.get("target"):
            return _row(path, "keep", "already-at-baseline", before, after)
        return _row(path, "keep", "modified", before, after)

    if before.get("state") == "dir":
        if state == "dir":
            return _row(path, "keep", "shared-directory", before, after)
        if state == "file" and manifest_sha and current.get("sha256") == manifest_sha:
            return _row(path, "delete", "rig-owned-unchanged", before, after)
        return _row(path, "keep", "modified", before, after)

    return _row(path, "keep", "unrestorable", before, after)


def plan(baseline, manifest, tree, options=None):
    """Return the deterministic read-only uninstall plan.

    Parameters are plain JSON-compatible structures:

      baseline  install-baseline/v1, `{"baseline": "missing"}`, or None
      manifest  `.rig-manifest.json` sidecar, or a flat `{path: entry}` map
      tree      `{"paths": {path: descriptor}}` or the flat mapping itself
      options   anchor_roots, layer_root, symlinks, managed_prefixes,
                runtime_prefixes, keep_data, agents_block

    The return value is a dict with `schema_version`, `kind`, `status`,
    `baseline`, `rows`, and `plan_sha256`. Rows are sorted by path; no value
    contains a timestamp, so equal inputs produce byte-identical output.
    """
    options = options if options is not None else {}
    if not isinstance(options, dict):
        raise PlanError("options must be an object")
    options = dict(options)

    view = _baseline_view(baseline)
    entries = _manifest_entries(manifest)
    merged_sidecar = _manifest_merged(manifest)
    # Copy: ignore-line side data may add synthetic absent entries, and the
    # caller's tree document must stay untouched.
    paths = dict(_tree_paths(tree))
    dir_snapshots = dict(_tree_dirs(tree))
    for path, descriptor in paths.items():
        if isinstance(descriptor, dict) and descriptor.get("state") == "dir":
            dir_snapshots.setdefault(path, descriptor)
    merged_contents = options.get("merged_contents")
    if not isinstance(merged_contents, dict):
        merged_contents = {}
    managed = tuple(options.get("managed_prefixes") or DEFAULT_MANAGED_PREFIXES)
    runtime = tuple(options.get("runtime_prefixes") or DEFAULT_RUNTIME_PREFIXES)
    keep_data = bool(options.get("keep_data"))
    rig_prefix = _rig_prefix(options)
    rig_root = options.get("rig_root")
    rig_enabled = isinstance(rig_root, str) and bool(rig_root)

    candidates = set(entries) | set(paths) | set(view["merged"])
    candidates |= set(view["paths"])
    if rig_enabled:
        # The rig directory's own tree is only plannable when the caller
        # declares the root it resolves against; without that, those rows stay
        # exactly as the manifest alone proves them (i.e. refused).
        for rel in view["rig_paths"]:
            candidates.add(_rig_row_path(rel, rig_prefix))
    agents_block = view["agents_block"] or options.get("agents_block")
    if isinstance(agents_block, dict) and isinstance(agents_block.get("path"), str):
        candidates.add(agents_block["path"])
    ignore_by_file = {}
    for record in view["ignore_lines"]:
        if not isinstance(record, dict):
            raise PlanError("ignore_lines entries must be objects")
        file_path = record.get("file")
        if not isinstance(file_path, str):
            raise PlanError("ignore_lines entries need a file path")
        ignore_by_file.setdefault(file_path, []).append(record)
        candidates.add(file_path)
    for path in list(ignore_by_file):
        if path not in paths:
            paths[path] = {"state": "absent"}

    # Two paths that differ only by case address the same file on a
    # case-insensitive filesystem. The planner cannot know which one wins, so
    # both are refused rather than guessed at.
    collisions = set()
    folded = {}
    for path in candidates:
        if isinstance(path, str):
            folded.setdefault(path.casefold(), []).append(path)
    for group in folded.values():
        if len(group) > 1:
            collisions.update(group)

    rows = []
    for path in sorted(candidates):
        current = _descriptor(paths.get(path), f"tree[{path}]")
        manifest_entry = entries.get(path)
        entry = view["paths"].get(path)
        rig_entry = None
        if rig_enabled:
            crumb = _rig_crumb(path, rig_prefix)
            if crumb is not None:
                rig_entry = view["rig_paths"].get(crumb)
                if entry is None:
                    entry = rig_entry
        merged_entry = view["merged"].get(path)
        if merged_entry is None:
            merged_entry = merged_sidecar.get(path)
        agents_path = agents_block.get("path") if isinstance(agents_block, dict) else None
        agents_recorded = (
            isinstance(view["agents_block"], dict)
            and view["agents_block"].get("path") == path
        )
        has_baseline_evidence = (
            entry is not None
            or rig_entry is not None
            or path in view["merged"]
            or agents_recorded
            or path in ignore_by_file
        )

        safety = _path_safety(path, current, options)
        if safety:
            rows.append(_row(path, "refuse", safety, _before(entry), _after(entry, manifest_entry)))
            continue

        if path in collisions:
            rows.append(
                _row(
                    path,
                    "refuse",
                    "case-collision",
                    _before(entry),
                    _after(entry, manifest_entry),
                )
            )
            continue

        owner = _manifest_owner(manifest_entry)
        if owner in USER_OWNERS:
            rows.append(
                _row(path, "keep", "owner-user", _before(entry), _after(entry, manifest_entry))
            )
            continue
        if manifest_entry is not None and owner is None:
            rows.append(
                _row(
                    path,
                    "keep",
                    "legacy-no-owner",
                    _before(entry),
                    _after(entry, manifest_entry),
                )
            )
            continue
        if any(
            _manifest_owner(candidate) in USER_OWNERS
            for candidate in (view["merged"].get(path), merged_sidecar.get(path))
        ):
            rows.append(
                _row(path, "keep", "owner-user", _before(entry), _after(entry, manifest_entry))
            )
            continue

        if view["status"] in ("missing", "incomplete"):
            reason = "no-baseline" if view["status"] == "missing" else "incomplete-baseline"
            rows.append(
                _row(path, "refuse", reason, _before(entry), _after(entry, manifest_entry))
            )
            continue

        # Nothing may be deleted, restored, or block-edited without a baseline
        # record for THIS path. A manifest merged-config hash is not a
        # baseline, so a path the installer manages but never baselined is
        # kept and reported. This does not block: a dry run deletes nothing,
        # and a path with no pre-install record can never be proven removable.
        # The whole-layer gate above (no or incomplete baseline) is different:
        # that refuses, because no row in the layer can be trusted.
        if not has_baseline_evidence:
            if (
                manifest_entry is not None
                or merged_entry is not None
                or path == agents_path
            ):
                rows.append(
                    _row(path, "keep", "unbaselined", None, _after(None, manifest_entry))
                )
            elif current.get("state") != "absent":
                if _is_under(path, managed):
                    rows.append(_row(path, "keep", "unbaselined-unowned", None, None))
                else:
                    rows.append(_row(path, "ignore", "not-rig", None, None))
            else:
                rows.append(_row(path, "ignore", "already-removed", None, None))
            continue

        if path in ignore_by_file and isinstance(current.get("lines"), list):
            decision = _ignore_decision(path, ignore_by_file[path], view["paths"], current)
            if decision is not None:
                rows.append(decision)
                continue

        if keep_data and _is_under(path, runtime):
            rows.append(
                _row(path, "keep", "keep-data", _before(entry), _after(entry, manifest_entry))
            )
            continue

        if path in view["merged"] or path in merged_sidecar:
            rows.append(
                _merged_decision(
                    path,
                    view["merged"],
                    view["paths"],
                    current,
                    merged_sidecar,
                    merged_contents.get(path),
                )
            )
            continue

        if isinstance(agents_block, dict) and path == agents_block.get("path"):
            rows.append(_agents_decision(path, agents_block, view["paths"], current))
            continue

        if entry is None:
            rows.append(_row(path, "ignore", "already-removed", None, None))
            continue

        rows.append(_normal_decision(path, entry, manifest_entry, current))

    rows = _apply_directory_cleanup(rows, view, paths, dir_snapshots, options)
    rows.sort(key=lambda row: row["path"])
    payload = {"kind": PLAN_KIND, "schema_version": SCHEMA_VERSION, "rows": rows}
    canonical = json.dumps(
        payload, sort_keys=True, separators=(",", ":"), ensure_ascii=True
    )
    digest = hashlib.sha256(canonical.encode("utf-8")).hexdigest()
    refused = any(row["action"] == "refuse" for row in rows)
    return {
        "schema_version": SCHEMA_VERSION,
        "kind": PLAN_KIND,
        "status": "refused" if refused else "ok",
        "baseline": view["status"],
        "rows": rows,
        "plan_sha256": digest,
    }


# ---------------------------------------------------------------------------
# CLI wrapper: the only filesystem access, all of it read-only.
# ---------------------------------------------------------------------------


def _sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _mode(path):
    return format(stat.S_IMODE(os.lstat(path).st_mode), "o")


def _agents_state(path):
    try:
        with open(path, "rb") as handle:
            text = handle.read().decode("utf-8")
    except (OSError, UnicodeDecodeError):
        return {"present": True, "balanced": False}
    starts = text.count(AGENTS_START)
    ends = text.count(AGENTS_END)
    if starts == 0 and ends == 0:
        return {"present": False, "balanced": True}
    if starts != 1 or ends != 1:
        return {"present": True, "balanced": False}
    start = text.index(AGENTS_START)
    end = text.index(AGENTS_END)
    if start > end:
        return {"present": True, "balanced": False}
    body = text[start + len(AGENTS_START) : end].strip("\n")
    return {
        "present": True,
        "balanced": True,
        "body_sha256": hashlib.sha256(body.encode("utf-8")).hexdigest(),
    }


def _has_symlink_ancestor(root, path):
    if os.path.islink(root):
        return True
    parts = path.split("/")[:-1]
    current = root
    for part in parts:
        current = os.path.join(current, part)
        if os.path.islink(current):
            return True
    return False


def _current(root, path, agents_path=None, ignore_files=(), rig_root=None,
             rig_prefix=".rig", agents_root=None):
    if _unsafe_path(path):
        return {"state": "other"}
    base = root
    relative = path
    if isinstance(rig_root, str) and rig_root:
        crumb = _rig_crumb(path, rig_prefix)
        if crumb is not None:
            base = rig_root
            relative = crumb
    if (agents_path and path == agents_path
            and isinstance(agents_root, str) and agents_root):
        # AGENTS.md can live outside --root (the Codex global layer roots the
        # manifest at $HOME while the pointer lives under ~/.codex).
        base = agents_root
        relative = os.path.basename(path)
    destination = os.path.join(base, relative) if relative else base
    realpath = os.path.join(
        os.path.realpath(os.path.dirname(destination)), os.path.basename(destination)
    )
    if _has_symlink_ancestor(base, relative):
        # Never open a file through a symlinked parent. The planner refuses the
        # row on this flag, so the missing content fields are harmless and no
        # bytes outside the anchor are read.
        return {"state": "other", "realpath": realpath, "symlink_ancestor": True}
    try:
        info = os.lstat(destination)
    except FileNotFoundError:
        return {"state": "absent"}
    except OSError:
        return {"state": "other", "realpath": realpath}
    result = {"state": "other", "realpath": realpath}
    if stat.S_ISLNK(info.st_mode):
        result.update(
            {
                "state": "symlink",
                "target": os.readlink(destination),
                "mode": _mode(destination),
            }
        )
        return result
    if stat.S_ISDIR(info.st_mode):
        try:
            entries = sorted(os.listdir(destination))
            empty = not entries
        except OSError:
            entries = None
            empty = False
        result.update({"state": "dir", "mode": _mode(destination), "empty": empty})
        if entries is not None:
            result["entries"] = entries
        return result
    if not stat.S_ISREG(info.st_mode):
        return result
    result.update(
        {
            "state": "file",
            "mode": _mode(destination),
            "size": info.st_size,
            "sha256": _sha256_file(destination),
        }
    )
    if agents_path and path == agents_path:
        result["agents_block"] = _agents_state(destination)
    if path in ignore_files:
        try:
            with open(destination, "r", encoding="utf-8") as handle:
                result["lines"] = handle.read().splitlines()
        except (OSError, UnicodeDecodeError):
            pass
    return result


def _read_json(path, label):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except OSError as exc:
        raise PlanError(f"cannot read {label} {path}: {exc}") from exc
    except ValueError as exc:
        raise PlanError(f"invalid JSON in {label} {path}: {exc}") from exc


class _Parser(argparse.ArgumentParser):
    def error(self, message):
        raise PlanError(f"invalid arguments: {message}")


def main(argv=None):
    parser = _Parser(
        prog="uninstall-plan",
        description="Read-only The Rig uninstall planner (dry run only).",
    )
    parser.add_argument("--baseline", help="install-baseline JSON; omit when missing")
    parser.add_argument("--manifest", help=".rig-manifest.json sidecar")
    parser.add_argument("--tree", help="synthetic tree JSON (instead of --root)")
    parser.add_argument("--root", help="project or layer root to snapshot read-only")
    parser.add_argument("--rig-dir", help="Rig directory for anchor checks (default: <root>/.rig or baseline anchor)")
    parser.add_argument("--rig-root", help="root `.rig/`-relative rows resolve against (default: --rig-dir, then <root>/.rig)")
    parser.add_argument("--options", help="planner options JSON")
    parser.add_argument("--keep-data", action="store_true")
    parser.add_argument("--agents-body-sha256")
    parser.add_argument("--agents-path", default="AGENTS.md")
    parser.add_argument("--dry-run", action="store_true", help="accepted; the planner is always read-only")
    parser.add_argument("--json", action="store_true", help="canonical JSON output")
    try:
        args = parser.parse_args(argv)
        baseline = (
            _read_json(args.baseline, "baseline")
            if args.baseline and os.path.exists(args.baseline)
            else None
        )
        manifest = (
            _read_json(args.manifest, "manifest")
            if args.manifest and os.path.exists(args.manifest)
            else None
        )
        options = _read_json(args.options, "options") if args.options else {}
        options = _require_mapping(options, "options")
        if args.keep_data:
            options["keep_data"] = True
        if args.agents_body_sha256:
            options["agents_block"] = {
                "path": args.agents_path,
                "body_sha256": args.agents_body_sha256,
            }
        if args.tree:
            tree = _read_json(args.tree, "tree")
        elif args.root:
            if os.path.islink(args.root) or not os.path.isdir(args.root):
                raise PlanError(f"--root is not a directory: {args.root}")
            rig_dir = args.rig_dir
            if not rig_dir and isinstance(baseline, dict):
                anchor = baseline.get("anchor")
                if isinstance(anchor, dict) and isinstance(anchor.get("rig_dir"), str):
                    rig_dir = anchor["rig_dir"]
            if not rig_dir:
                candidate = os.path.join(args.root, ".rig")
                if os.path.isdir(candidate):
                    rig_dir = candidate
            rig_root = args.rig_root or rig_dir
            if not rig_root:
                candidate = os.path.join(args.root, ".rig")
                if os.path.isdir(candidate):
                    rig_root = candidate
            rig_prefix = _rig_prefix(options)
            if rig_root:
                options["rig_root"] = os.path.realpath(rig_root)
                options["rig_prefix"] = rig_prefix
            entries = _manifest_entries(manifest)
            view = _baseline_view(baseline)
            agents_path = None
            agents_root = None
            block = view["agents_block"] or options.get("agents_block")
            if isinstance(block, dict) and isinstance(block.get("path"), str):
                agents_path = block["path"]
                recorded_root = block.get("root")
                if not isinstance(recorded_root, str) or not recorded_root:
                    anchor_doc = baseline.get("anchor") if isinstance(baseline, dict) else None
                    if isinstance(anchor_doc, dict):
                        recorded_root = anchor_doc.get("agents_root")
                if isinstance(recorded_root, str) and os.path.isabs(recorded_root):
                    agents_root = os.path.realpath(recorded_root)
            anchors = [os.path.realpath(args.root)]
            if rig_dir:
                anchors.append(os.path.realpath(rig_dir))
            if rig_root:
                anchors.append(os.path.realpath(rig_root))
            if agents_root:
                anchors.append(agents_root)
            options["anchor_roots"] = sorted(set(anchors))
            paths = set(entries) | set(view["paths"]) | set(view["merged"])
            if options.get("rig_root"):
                paths |= {
                    _rig_row_path(rel, rig_prefix) for rel in view["rig_paths"]
                }
            if agents_path is not None:
                paths.add(agents_path)
            ignore_files = {
                record.get("file")
                for record in view["ignore_lines"]
                if isinstance(record, dict) and isinstance(record.get("file"), str)
            }
            paths |= ignore_files
            tree = {
                "paths": {
                    path: _current(
                        args.root,
                        path,
                        agents_path,
                        ignore_files,
                        options.get("rig_root"),
                        rig_prefix,
                        agents_root,
                    )
                    for path in sorted(paths)
                    if not _unsafe_path(path)
                }
            }
            dir_paths = set()
            for path in paths:
                if _unsafe_path(path):
                    continue
                parts = path.split("/")
                for index in range(1, len(parts)):
                    ancestor = "/".join(parts[:index])
                    if (
                        ancestor
                        and ancestor != ".git"
                        and not ancestor.startswith(".git/")
                        and not _unsafe_path(ancestor)
                    ):
                        dir_paths.add(ancestor)
            tree["dirs"] = {
                path: _current(
                    args.root,
                    path,
                    None,
                    (),
                    options.get("rig_root"),
                    rig_prefix,
                )
                for path in sorted(dir_paths)
                if path not in tree["paths"]
            }
            if options.get("rig_root") and os.path.realpath(
                options["rig_root"]
            ) != os.path.realpath(os.path.join(args.root, ".rig")):
                options["rig_dir_external"] = True
            # For surgical unmerge the planner needs the recorded pre/post
            # bytes and the current bytes. Read them read-only, verify every
            # hash against the baseline descriptors/tree, and pass only text.
            merged_contents = {}
            if args.baseline and isinstance(baseline, dict):
                blob_dir = os.path.splitext(os.path.abspath(args.baseline))[0] + ".blobs"
                view = _baseline_view(baseline)

                def _recorded_blob(digest, reference):
                    if not isinstance(digest, str) or not isinstance(reference, str):
                        return None
                    if reference != digest or len(digest) != 64:
                        return None
                    if any(char not in "0123456789abcdef" for char in digest):
                        return None
                    candidate = os.path.join(blob_dir, digest)
                    if os.path.islink(candidate) or not os.path.isfile(candidate):
                        return None
                    try:
                        with open(candidate, "rb") as handle:
                            payload = handle.read()
                    except OSError:
                        return None
                    if hashlib.sha256(payload).hexdigest() != digest:
                        return None
                    try:
                        return payload.decode("utf-8")
                    except UnicodeDecodeError:
                        return None

                for path, entry in view["merged"].items():
                    if not isinstance(entry, dict):
                        continue
                    before = entry.get("before")
                    after = entry.get("after")
                    if not (isinstance(before, dict) and before.get("state") == "file"
                            and isinstance(after, dict) and after.get("state") == "file"):
                        continue
                    before_text = _recorded_blob(
                        before.get("sha256"), entry.get("before_blob")
                    )
                    after_text = _recorded_blob(
                        after.get("sha256"), entry.get("after_blob")
                    )
                    if before_text is None or after_text is None:
                        continue
                    descriptor = tree["paths"].get(path)
                    if not (isinstance(descriptor, dict)
                            and descriptor.get("state") == "file"
                            and isinstance(descriptor.get("sha256"), str)):
                        continue
                    destination = os.path.join(args.root, path)
                    current_text = None
                    try:
                        info = os.lstat(destination)
                        if stat.S_ISREG(info.st_mode):
                            with open(destination, "rb") as handle:
                                raw = handle.read()
                            if hashlib.sha256(raw).hexdigest() == descriptor["sha256"]:
                                current_text = raw.decode("utf-8")
                    except (OSError, UnicodeDecodeError):
                        current_text = None
                    if current_text is None:
                        continue
                    merged_contents[path] = {
                        "before": before_text,
                        "after": after_text,
                        "current": current_text,
                    }
                if merged_contents:
                    options["merged_contents"] = merged_contents
        else:
            tree = {}
        result = plan(baseline, manifest, tree, options)
    except PlanError as exc:
        print(f"uninstall-plan: {exc}", file=sys.stderr)
        return 69
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0 if result["status"] == "ok" else 3


if __name__ == "__main__":
    sys.exit(main())

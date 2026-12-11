#!/usr/bin/env python3
"""Read-only uninstall planner for The Rig (issue #1075, slice S2).

The planner answers one question without touching the tree: given the
pre-install baseline, the install manifest, the current tree, and a few
options, which paths may this uninstall delete, restore, keep, refuse, or
ignore?

`plan(baseline, manifest, tree, options)` is pure. It reads no files, writes
nothing, and makes no timestamps. The CLI wrapper at the bottom is the only
code that touches the filesystem, and it only opens files for reading.

Decision table (first matching row wins; the owner gate is evaluated before
path safety so a user-owned row is always `keep`). The table is deliberately
fail-closed: an unproven path is never scheduled for destruction.

  #   gate / condition                                   action   reason
  --  -------------------------------------------------  ------   ---------------------
  1   manifest owner is user / shared-rig / project-user keep     owner-user
  2   manifest entry has no owner (legacy sidecar)       keep     legacy-no-owner
  3   relative path unsafe (absolute, `..`, `//`, NUL)   refuse   unsafe-path
  4   symlinked ancestor or destination                  refuse   symlink
  5   realpath outside the declared anchors              refuse   path-escape
  6   baseline missing or incomplete                     refuse   no-baseline /
                                                                 incomplete-baseline
  7   manifest says owner=rig and no baseline entry      refuse   unbaselined
  8   path present with neither manifest nor baseline    keep     unbaselined-unowned
  9   `--keep-data` runtime path                        keep     keep-data
 10   merged config: current == recorded after          delete   merged-config-created
                                                         restore  merged-config-restore
 11   merged config: current == recorded before         keep     already-at-baseline
 12   merged config: anything else                      keep     user-edited-config
 13   AGENTS.md block balanced and body unedited        delete   agents-block-remove
                                                         restore  agents-block-restore
 14   AGENTS.md block unbalanced or edited              refuse   agents-block-conflict
 15   baseline before absent, current == manifest hash  delete   rig-owned-unchanged
 16   baseline before absent, current differs           keep     user-modified
 17   baseline before absent, current type conflicts    keep     type-conflict
 18   baseline before absent, current absent            ignore   already-removed
 19   baseline before file, current == after            restore  restore-baseline
 20   baseline before file, current == before           keep     already-at-baseline
 21   baseline before file, current differs             keep     both-modified
 22   baseline before symlink, current == after         restore  restore-symlink
 23   baseline before symlink, current differs          keep     modified
 24   baseline before directory, current empty dir      keep     shared-directory
 25   baseline before directory, Rig file over it       delete   rig-owned-unchanged
 26   ignore line present exactly once past pre-count   restore  ignore-line-remove
 27   ignore line already absent                        keep     already-at-baseline
 28   ignore line duplicated or edited                  keep     ignore-line-edited
 29   Rig-created directory, empty                      delete   rig-created-dir
 30   anything else                                     keep     unrestorable

Rows are canonical and sorted by path. `plan_sha256` hashes
`{"kind": "uninstall-plan", "schema_version": 1, "rows": [...]}` with sorted
keys and no timestamps, so a second dry run over the same inputs is
byte-identical. The planner never emits a `delete` for a path whose current
bytes do not match exactly what the manifest or baseline recorded as installed.
"""

import argparse
import hashlib
import json
import os
import posixpath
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
# they are Rig-generated session, upgrade, and backup state.
DEFAULT_RUNTIME_PREFIXES = (
    ".rig/memory/sessions/",
    ".rig/memory/tips/",
    ".rig/memory/agent-artifacts.jsonl",
    ".rig/memory/upgrade-reports/",
    ".rig/memory/upgrade-conflicts/",
    ".rig/.rig-backup/",
    ".rig-backup/",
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
        if posixpath.normpath(realpath) not in expected:
            return "path-escape"
    return None


def _is_under(path, prefixes):
    for prefix in prefixes:
        if not isinstance(prefix, str) or not prefix:
            continue
        if prefix.endswith("/"):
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


def _merged_decision(path, merged, baseline_paths, current, manifest_merged):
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
        if before is None or before.get("state") == "absent":
            return _row(path, "delete", "merged-config-created", before, after)
        return _row(path, "restore", "merged-config-restore", before, after)
    if (
        before is not None
        and before.get("state") == "file"
        and current.get("state") == "file"
        and current.get("sha256") == before.get("sha256")
    ):
        return _row(path, "keep", "already-at-baseline", before, after)
    return _row(path, "keep", "user-edited-config", before, after)


def _agents_decision(path, block, baseline_paths, current):
    entry = block if isinstance(block, dict) else {}
    before = _before(entry)
    if before is None and isinstance(baseline_paths.get(path), dict):
        before = _before(baseline_paths[path])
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
            return _row(path, "keep", "already-at-baseline", before, None)
        return _row(path, "ignore", "already-removed", before, None)
    if balanced is False:
        return _row(path, "refuse", "agents-block-conflict", before, None)
    if balanced is None:
        return _row(path, "keep", "agents-block-unverified", before, None)
    if not isinstance(expected_body, str) or not expected_body:
        return _row(path, "keep", "unrestorable-block", before, None)
    if body != expected_body:
        return _row(path, "keep", "agents-block-conflict", before, None)
    if before is None or before.get("state") == "absent":
        return _row(path, "delete", "agents-block-remove", before, None)
    return _row(path, "restore", "agents-block-restore", before, None)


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
            if manifest_sha and digest == manifest_sha:
                return _row(path, "delete", "rig-owned-unchanged", before, after)
            if after is not None and after.get("sha256") and digest == after.get("sha256"):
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
    paths = _tree_paths(tree)
    managed = tuple(options.get("managed_prefixes") or DEFAULT_MANAGED_PREFIXES)
    runtime = tuple(options.get("runtime_prefixes") or DEFAULT_RUNTIME_PREFIXES)
    keep_data = bool(options.get("keep_data"))

    candidates = set(entries) | set(paths) | set(view["merged"])
    candidates |= set(view["paths"])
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

    rows = []
    for path in sorted(candidates):
        current = _descriptor(paths.get(path), f"tree[{path}]")
        manifest_entry = entries.get(path)
        entry = view["paths"].get(path)

        safety = _path_safety(path, current, options)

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

        if safety:
            rows.append(_row(path, "refuse", safety, _before(entry), _after(entry, manifest_entry)))
            continue

        if view["status"] in ("missing", "incomplete"):
            reason = "no-baseline" if view["status"] == "missing" else "incomplete-baseline"
            rows.append(
                _row(path, "refuse", reason, _before(entry), _after(entry, manifest_entry))
            )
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
                )
            )
            continue

        if isinstance(agents_block, dict) and path == agents_block.get("path"):
            rows.append(_agents_decision(path, agents_block, view["paths"], current))
            continue

        if entry is None:
            if manifest_entry is not None:
                rows.append(
                    _row(path, "refuse", "unbaselined", None, _after(None, manifest_entry))
                )
            elif current.get("state") != "absent":
                if _is_under(path, managed):
                    rows.append(_row(path, "keep", "unbaselined-unowned", None, None))
                else:
                    rows.append(_row(path, "ignore", "not-rig", None, None))
            else:
                rows.append(_row(path, "ignore", "already-removed", None, None))
            continue

        rows.append(_normal_decision(path, entry, manifest_entry, current))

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


def _current(root, path, agents_path=None, ignore_files=()):
    if _unsafe_path(path):
        return {"state": "other"}
    destination = os.path.join(root, path)
    realpath = os.path.join(
        os.path.realpath(os.path.dirname(destination)), os.path.basename(destination)
    )
    if _has_symlink_ancestor(root, path):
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
            empty = not os.listdir(destination)
        except OSError:
            empty = False
        result.update({"state": "dir", "mode": _mode(destination), "empty": empty})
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
            entries = _manifest_entries(manifest)
            view = _baseline_view(baseline)
            paths = set(entries) | set(view["paths"]) | set(view["merged"])
            agents_path = None
            block = view["agents_block"] or options.get("agents_block")
            if isinstance(block, dict) and isinstance(block.get("path"), str):
                agents_path = block["path"]
                paths.add(agents_path)
            ignore_files = {
                record.get("file")
                for record in view["ignore_lines"]
                if isinstance(record, dict) and isinstance(record.get("file"), str)
            }
            paths |= ignore_files
            tree = {
                "paths": {
                    path: _current(args.root, path, agents_path, ignore_files)
                    for path in sorted(paths)
                    if not _unsafe_path(path)
                }
            }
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

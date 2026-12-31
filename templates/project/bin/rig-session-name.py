#!/usr/bin/env python3
"""Accumulate exact-session work units and derive the canonical session name."""

import fcntl
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile


ALLOWED_TYPES = {"feat", "fix", "chore", "docs", "test", "refactor", "devops"}
REF_PATTERN = re.compile(r"^(?:#[1-9][0-9]*|PR [1-9][0-9]*|[A-Za-z0-9][A-Za-z0-9._:/-]{0,79})$")
# Must match the resolver and doctor ended-continuation state contract.
CONTINUATION_PARENT_STATES = ("complete", "inactive", "ended_no_wrap", "orphaned")


def fail(reason, message, code=3):
    print(json.dumps({"ok": False, "reason": reason, "message": message}, separators=(",", ":")))
    raise SystemExit(code)


def is_unicode_text(value):
    if not isinstance(value, str):
        return False
    try:
        value.encode("utf-8")
    except UnicodeEncodeError:
        return False
    return True


def normalized_unit(value):
    if not isinstance(value, dict):
        fail("invalid_unit", "each unit must be an object", 64)
    unit_id = value.get("id")
    kind = value.get("type")
    area = value.get("area")
    summary = value.get("summary")
    refs = value.get("refs")
    if not is_unicode_text(unit_id) or not unit_id.strip() or len(unit_id) > 120:
        fail("invalid_unit", "unit id must be a non-empty string of at most 120 characters", 64)
    if not is_unicode_text(kind) or kind not in ALLOWED_TYPES:
        fail("invalid_unit", "unit type must be one of " + ", ".join(sorted(ALLOWED_TYPES)), 64)
    if not is_unicode_text(area) or not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,23}", area):
        fail("invalid_unit", "unit area must be a short lowercase slug", 64)
    if not is_unicode_text(summary) or not summary.strip() or len(summary.split()) > 8:
        fail("invalid_unit", "unit summary must contain one to eight words", 64)
    if not isinstance(refs, list) or any(not isinstance(ref, str) or not REF_PATTERN.fullmatch(ref) for ref in refs):
        fail("invalid_unit", "unit refs must be valid single-line tracker or PR references", 64)
    return {
        "id": unit_id.strip(),
        "type": kind,
        "area": area,
        "summary": " ".join(summary.split()),
        "refs": sorted(set(refs)),
    }


def naming_evidence(value):
    if value is None or value == {}:
        return {}
    if (not isinstance(value, dict) or type(value.get("schema_version")) is not int
            or value.get("schema_version") != 1 or not isinstance(value.get("units", []), list)):
        fail("invalid_session_record", "session naming evidence has an unsupported or malformed schema", 4)
    return value


def merge_units(groups):
    by_id = {}
    for unit in groups:
        existing = by_id.get(unit["id"])
        if existing is not None and existing != unit:
            fail("ambiguous_evidence", "conflicting evidence for " + unit["id"])
        by_id[unit["id"]] = unit
    return sorted(by_id.values(), key=lambda row: (row["refs"][0] if row["refs"] else "", row["id"]))


def reference_range(units):
    refs = sorted({ref for unit in units for ref in unit["refs"] if ref.startswith("#")},
                  key=lambda ref: int(ref[1:]))
    if refs:
        return refs[0] if len(refs) == 1 else refs[0] + "–" + refs[-1]
    refs = sorted({ref for unit in units for ref in unit["refs"]})
    if len(refs) <= 3:
        return ", ".join(refs)
    return ", ".join(refs[:3]) + f" +{len(refs) - 3} more"


def build_name(units, milestone):
    count = len(units)
    has_issue_refs = all(unit["refs"] and not all(ref.startswith("PR ") for ref in unit["refs"])
                         for unit in units)
    refs = reference_range(units)
    if count <= 5:
        pieces = []
        for unit in units:
            ref = next((item for item in unit["refs"] if item.startswith("#") or "-" in item),
                       unit["refs"][0] if unit["refs"] else "")
            suffix = f" {ref}" if ref else ""
            pieces.append(f"{unit['type']} {unit['summary']}{suffix}")
        return " | ".join(pieces)
    if count <= 15:
        groups = {}
        for unit in units:
            key = (unit["type"], unit["area"])
            groups[key] = groups.get(key, 0) + 1
        by_type = {}
        for (kind, area), amount in sorted(groups.items()):
            by_type.setdefault(kind, []).append(f"{area}" + (f" x{amount}" if amount > 1 else ""))
        parts = []
        for kind, areas in sorted(by_type.items()):
            parts.append(f"{kind}({', '.join(areas)})")
        prefix = " | ".join(parts)
        return f"{prefix} · {refs}" if refs else prefix
    type_counts = {}
    for unit in units:
        type_counts[unit["type"]] = type_counts.get(unit["type"], 0) + 1
    counts = " ".join(f"{kind}/{amount}" for kind, amount in sorted(type_counts.items()))
    head = f"milestone: {milestone} · " if milestone else ""
    unit_label = "issues" if has_issue_refs else "work units"
    suffix = f" · {refs}" if refs else ""
    return f"{head}{count} {unit_label} · {counts}{suffix}"


def load_record(path, sessions):
    try:
        path.resolve(strict=True).relative_to(sessions.resolve())
        if path.is_symlink() or not path.is_file():
            fail("invalid_session_path", "resolved session record is not a regular file", 4)
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError, RuntimeError, UnicodeError):
        fail("invalid_session_record", "resolved session record is unreadable", 4)
    if not isinstance(data, dict):
        fail("invalid_session_record", "resolved session record must be an object", 4)
    lifecycle = data.get("lifecycle")
    if not isinstance(lifecycle, dict):
        fail("invalid_session_record", "resolved session lifecycle must be an object", 4)
    if lifecycle.get("state") != "active":
        fail("ended_record", "only the exact active session can accumulate naming evidence")
    if type(data.get("schema_version")) is not int or data.get("schema_version") != 1:
        fail("migration_required", "session naming evidence requires a schema-version-1 active record")
    if not is_unicode_text(data.get("anchor")) or not data.get("anchor"):
        fail("invalid_session_record", "resolved session anchor must be a non-empty string", 4)
    return data


def validate_continuation_graph(rig_bin, rig_dir, anchor):
    resolver = rig_bin.parent / "rig-session-resolve.py"
    if resolver.is_symlink() or not resolver.is_file():
        fail("invalid_continuation_lineage", "continuation lineage validator is unavailable", 4)
    root = os.environ.get("RIG_ROOT") or str(rig_dir.parent)
    graph_env = dict(os.environ, RIG_ROOT=root, RIG_DIR=str(rig_dir))
    try:
        result = subprocess.run([sys.executable, str(resolver), "--graph-check"],
                                check=False, capture_output=True, text=True,
                                encoding="utf-8", errors="replace", env=graph_env)
        graph = json.loads(result.stdout)
    except (OSError, ValueError, RuntimeError):
        fail("lineage_validation_failed", "continuation lineage could not be validated", 4)
    if not isinstance(graph, dict):
        fail("lineage_validation_failed", "continuation lineage could not be validated", 4)
    if "invalid_anchors" not in graph:
        reason = graph.get("reason")
        if not is_unicode_text(reason) or not reason:
            reason = "lineage_validation_failed"
        fail(reason, "continuation lineage could not be validated", 4)
    invalid = graph.get("invalid_anchors")
    duplicates = graph.get("duplicate_native_anchors", [])
    if not isinstance(invalid, list) or not isinstance(duplicates, list):
        fail("lineage_validation_failed", "continuation lineage could not be validated", 4)
    if anchor in invalid or anchor in duplicates:
        fail("invalid_continuation_lineage", "continuation lineage is not graph-valid", 4)


def ancestors(record, sessions, current_path):
    groups = []
    milestones = []
    has_continuation = False
    seen = {record["anchor"]}
    child = record
    while True:
        lineage = child.get("lineage", {})
        if lineage is None:
            lineage = {}
        if not isinstance(lineage, dict):
            fail("invalid_session_record", "continuation lineage must be an object", 4)
        parent_anchor = lineage.get("parent_anchor")
        if parent_anchor in (None, ""):
            break
        if not is_unicode_text(parent_anchor):
            fail("invalid_session_record", "continuation parent anchor must be a string", 4)
        lineage_kind = lineage.get("kind")
        if not is_unicode_text(lineage_kind):
            fail("invalid_session_record", "continuation kind must be a string", 4)
        if lineage_kind != "continuation":
            break
        has_continuation = True
        if parent_anchor in seen:
            fail("invalid_continuation_lineage", "continuation lineage contains a cycle", 4)
        seen.add(parent_anchor)
        candidates = []
        for base in (sessions, sessions / "done"):
            if base.is_dir():
                for path in base.glob("session-*.json"):
                    if path.is_symlink() or not path.is_file():
                        continue
                    try:
                        candidate = json.loads(path.read_text(encoding="utf-8"))
                    except (OSError, ValueError, RuntimeError, UnicodeError):
                        continue
                    if isinstance(candidate, dict) and candidate.get("anchor") == parent_anchor:
                        candidates.append((path, candidate))
        if len(candidates) != 1:
            fail("incomplete_continuation_evidence", "cannot resolve exactly one recorded parent session", 4)
        path, parent = candidates[0]
        parent_project = parent.get("project", {})
        current_project = record.get("project", {})
        parent_project = {} if parent_project is None else parent_project
        current_project = {} if current_project is None else current_project
        if not isinstance(parent_project, dict) or not isinstance(current_project, dict):
            fail("invalid_session_record", "continuation project state must be an object", 4)
        if parent_project.get("identity") != current_project.get("identity"):
            fail("cross_project", "continuation parent belongs to a different project", 4)
        parent_lifecycle = parent.get("lifecycle", {})
        parent_lifecycle = {} if parent_lifecycle is None else parent_lifecycle
        if not isinstance(parent_lifecycle, dict):
            fail("invalid_session_record", "continuation parent lifecycle must be an object", 4)
        if parent_lifecycle.get("state") not in CONTINUATION_PARENT_STATES:
            fail("invalid_continuation_lineage", "continuation parent is not in an ended session state", 4)
        evidence = naming_evidence(parent.get("naming_evidence"))
        parent_milestone = evidence.get("milestone", "")
        if not is_unicode_text(parent_milestone) or len(parent_milestone) > 80 or "\n" in parent_milestone or "\r" in parent_milestone:
            fail("invalid_session_record", "parent naming milestone is malformed", 4)
        if parent_milestone:
            milestones.append(parent_milestone)
        groups.extend(normalized_unit(unit) for unit in evidence.get("units", []))
        child = parent
    return groups, milestones, has_continuation


def atomic_write(path, data):
    fd, temp = tempfile.mkstemp(prefix=".session-name-", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(data, handle, indent=2)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temp, path)
    finally:
        try:
            os.unlink(temp)
        except FileNotFoundError:
            pass


def main():
    args = sys.argv[1:]
    capture = "--capture" in args
    args = [arg for arg in args if arg != "--capture"]
    if args not in ([], ["--json"]):
        fail("invalid_input", "usage: rig session-name suggest [--capture] [--json] < evidence.json", 64)
    try:
        payload = json.load(sys.stdin)
    except (ValueError, UnicodeError, RuntimeError):
        fail("invalid_input", "stdin must contain one JSON evidence object", 64)
    if (not isinstance(payload, dict) or type(payload.get("schema_version")) is not int
            or payload.get("schema_version") != 1):
        fail("invalid_input", "evidence must use schema_version 1", 64)
    if not capture and payload.get("complete") is not True:
        fail("incomplete_evidence", "confirm the current-session work list is complete before naming")
    milestone = payload.get("milestone", "")
    if (not is_unicode_text(milestone) or len(milestone) > 80
            or "\n" in milestone or "\r" in milestone):
        fail("invalid_input", "milestone must be one line of at most 80 characters", 64)
    incoming = payload.get("units")
    if not isinstance(incoming, list):
        fail("invalid_input", "units must be a list of work-unit objects", 64)
    if capture and not incoming:
        # Incremental capture must carry at least one new unit; a naming
        # request may submit an empty list when the exact active record or its
        # validated continuation chain already holds evidence.
        fail("incomplete_evidence", "include at least one attributable work unit to capture")
    incoming = [normalized_unit(unit) for unit in incoming]

    rig_bin = pathlib.Path(os.environ["RIG_BIN"]).resolve()
    rig_dir = pathlib.Path(os.environ["RIG_DIR"]).resolve()
    sessions = rig_dir / "memory" / "sessions"
    resolution_status = 1
    identity = {}
    try:
        resolved = subprocess.run([str(rig_bin), "session", "resolve", "--json"],
                                  check=False, capture_output=True, text=True, encoding="utf-8")
        resolution_status = resolved.returncode
        identity = json.loads(resolved.stdout)
    except (OSError, ValueError, RuntimeError):
        pass
    if not isinstance(identity, dict):
        identity = {}
    exact = (resolution_status == 0 and identity.get("ok") is True and
             identity.get("confidence") == "exact" and identity.get("state") == "active" and
             is_unicode_text(identity.get("session_file")) and
             is_unicode_text(identity.get("anchor")) and identity.get("anchor"))
    units = list(incoming)
    persisted = False
    if exact:
        path = pathlib.Path(identity["session_file"])
        try:
            path.resolve(strict=True).relative_to(sessions.resolve())
        except (OSError, ValueError, RuntimeError):
            fail("invalid_session_path", "resolver selected a record outside this project's session directory", 4)
        sessions.mkdir(parents=True, exist_ok=True)
        with open(sessions / ".bind.lock", "a+") as bind_lock:
            fcntl.flock(bind_lock.fileno(), fcntl.LOCK_EX)
            with open(str(path) + ".lock", "a+") as record_lock:
                fcntl.flock(record_lock.fileno(), fcntl.LOCK_EX)
                record = load_record(path, sessions)
                if record.get("anchor") != identity.get("anchor"):
                    fail("record_changed", "resolved session identity changed before evidence write")
                current_project = record.get("project", {})
                current_project = {} if current_project is None else current_project
                if not isinstance(current_project, dict):
                    fail("invalid_session_record", "session project state must be an object", 4)
                evidence = naming_evidence(record.get("naming_evidence"))
                old_milestone = evidence.get("milestone", "")
                if (not is_unicode_text(old_milestone) or len(old_milestone) > 80
                        or "\n" in old_milestone or "\r" in old_milestone):
                    fail("invalid_session_record", "session naming milestone is malformed", 4)
                parent_units, parent_milestones, has_continuation = ancestors(record, sessions, path)
                if has_continuation:
                    validate_continuation_graph(rig_bin, rig_dir, record["anchor"])
                recorded_milestones = set(parent_milestones + ([old_milestone] if old_milestone else []))
                if len(recorded_milestones) > 1:
                    fail("ambiguous_milestone", "continuation chain records conflicting milestones")
                inherited_milestone = next(iter(recorded_milestones), "")
                if inherited_milestone and milestone and inherited_milestone != milestone:
                    fail("ambiguous_milestone", "current session conflicts with its continuation milestone")
                milestone = milestone or inherited_milestone
                if old_milestone and milestone and old_milestone != milestone:
                    fail("ambiguous_milestone", "current session already records a different milestone")
                units = merge_units([*parent_units,
                                     *(normalized_unit(unit) for unit in evidence.get("units", [])),
                                     *incoming])
                record["naming_evidence"] = {"schema_version": 1, "milestone": milestone, "units": units}
                revision = record.get("revision", 0)
                if type(revision) is not int or revision < 0:
                    fail("invalid_session_record", "session revision must be a non-negative integer", 4)
                record["revision"] = revision + 1
                atomic_write(path, record)
                persisted = True
    else:
        if capture:
            fail("incomplete_evidence", "incremental capture requires the exact active session")
        # An unresolved launch may use only the evidence explicitly provided by
        # the current conversation; it never reads unrelated session records.
        units = merge_units(incoming)
    if not units:
        fail("incomplete_evidence", "no complete current-session work units are available")
    if capture:
        print(json.dumps({"ok": True, "captured": True, "persisted": persisted,
                          "milestone": milestone or None, "work_unit_count": len(units),
                          "session_anchor": identity.get("anchor") if persisted else None,
                          "units": units}, ensure_ascii=False, separators=(",", ":")))
        return
    name = build_name(units, milestone)
    print(json.dumps({"ok": True, "name": name, "milestone": milestone or None,
                      "work_unit_count": len(units), "persisted": persisted,
                      "session_anchor": identity.get("anchor") if persisted else None,
                      "units": units}, ensure_ascii=False, separators=(",", ":")))


if __name__ == "__main__":
    main()

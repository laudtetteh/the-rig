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


def fail(reason, message, code=3):
    print(json.dumps({"ok": False, "reason": reason, "message": message}, separators=(",", ":")))
    raise SystemExit(code)


def normalized_unit(value):
    if not isinstance(value, dict):
        fail("invalid_unit", "each unit must be an object", 64)
    unit_id = value.get("id")
    kind = value.get("type")
    area = value.get("area")
    summary = value.get("summary")
    refs = value.get("refs")
    if not isinstance(unit_id, str) or not unit_id.strip() or len(unit_id) > 120:
        fail("invalid_unit", "unit id must be a non-empty string of at most 120 characters", 64)
    if kind not in ALLOWED_TYPES:
        fail("invalid_unit", "unit type must be one of " + ", ".join(sorted(ALLOWED_TYPES)), 64)
    if not isinstance(area, str) or not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,23}", area):
        fail("invalid_unit", "unit area must be a short lowercase slug", 64)
    if not isinstance(summary, str) or not summary.strip() or len(summary.split()) > 8:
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
    except (OSError, ValueError, RuntimeError):
        fail("invalid_session_record", "resolved session record is unreadable", 4)
    if not isinstance(data, dict) or data.get("lifecycle", {}).get("state") != "active":
        fail("ended_record", "only the exact active session can accumulate naming evidence")
    if data.get("schema_version") != 1:
        fail("migration_required", "session naming evidence requires a schema-version-1 active record")
    return data


def ancestors(record, sessions, current_path):
    groups = []
    milestones = []
    seen = {record.get("anchor")}
    child = record
    while True:
        lineage = child.get("lineage") or {}
        parent_anchor = lineage.get("parent_anchor")
        if not parent_anchor:
            break
        if lineage.get("kind") != "continuation":
            break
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
                    except (OSError, ValueError):
                        continue
                    if isinstance(candidate, dict) and candidate.get("anchor") == parent_anchor:
                        candidates.append((path, candidate))
        if len(candidates) != 1:
            fail("incomplete_continuation_evidence", "cannot resolve exactly one recorded parent session", 4)
        path, parent = candidates[0]
        if parent.get("project", {}).get("identity") != record.get("project", {}).get("identity"):
            fail("cross_project", "continuation parent belongs to a different project", 4)
        if parent.get("lifecycle", {}).get("state") != "complete":
            fail("invalid_continuation_lineage", "continuation parent is not complete", 4)
        evidence = parent.get("naming_evidence") or {}
        if not isinstance(evidence, dict) or not isinstance(evidence.get("units", []), list):
            fail("invalid_session_record", "parent naming evidence is malformed", 4)
        if evidence.get("milestone"):
            milestones.append(evidence["milestone"])
        groups.extend(normalized_unit(unit) for unit in evidence.get("units", []))
        child = parent
    return groups, milestones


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
    if sys.argv[1:] not in ([], ["--json"]):
        fail("invalid_input", "usage: rig session-name suggest [--json] < evidence.json", 64)
    try:
        payload = json.load(sys.stdin)
    except (ValueError, UnicodeError):
        fail("invalid_input", "stdin must contain one JSON evidence object", 64)
    if not isinstance(payload, dict) or payload.get("schema_version") != 1:
        fail("invalid_input", "evidence must use schema_version 1", 64)
    if payload.get("complete") is not True:
        fail("incomplete_evidence", "confirm the current-session work list is complete before naming")
    milestone = payload.get("milestone", "")
    if not isinstance(milestone, str) or len(milestone) > 80 or "\n" in milestone:
        fail("invalid_input", "milestone must be one line of at most 80 characters", 64)
    incoming = payload.get("units")
    if not isinstance(incoming, list) or not incoming:
        fail("incomplete_evidence", "include at least one attributable work unit")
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
    except (OSError, ValueError):
        pass
    exact = (resolution_status == 0 and identity.get("ok") is True and
             identity.get("confidence") == "exact" and identity.get("state") == "active" and
             isinstance(identity.get("session_file"), str) and identity.get("anchor"))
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
                evidence = record.get("naming_evidence") or {}
                if not isinstance(evidence, dict) or not isinstance(evidence.get("units", []), list):
                    fail("invalid_session_record", "session naming evidence is malformed", 4)
                old_milestone = evidence.get("milestone") or ""
                parent_units, parent_milestones = ancestors(record, sessions, path)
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
                record["revision"] = int(record.get("revision", 0)) + 1
                atomic_write(path, record)
                persisted = True
    else:
        # An unresolved launch may use only the evidence explicitly provided by
        # the current conversation; it never reads unrelated session records.
        units = merge_units(incoming)
    if not units:
        fail("incomplete_evidence", "no complete current-session work units are available")
    name = build_name(units, milestone)
    print(json.dumps({"ok": True, "name": name, "milestone": milestone or None,
                      "work_unit_count": len(units), "persisted": persisted,
                      "session_anchor": identity.get("anchor") if persisted else None,
                      "units": units}, ensure_ascii=False, separators=(",", ":")))


if __name__ == "__main__":
    main()

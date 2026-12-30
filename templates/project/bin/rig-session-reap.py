#!/usr/bin/env python3
"""Explicitly retire active session records that have no live native session.

`reap` never deletes a record. It reports the evidence behind each candidate
and, only with --acknowledge, rewrites an eligible record's lifecycle state to
`inactive` with an end reason and evidence. A record is never touched while a
local runtime PID is alive, while the current process still reports its native
ID, or while the current session resolves to it.

Targeted mode (`--anchor ANCHOR`) retires one explicitly named active record,
which is the safe operator path for a stale duplicate Codex binding even while
it is younger than the age threshold. When another active record shares the
same native binding, the deterministic current counterpart is preserved and
the stale duplicate's binding is retired to a non-provider tombstone so the
duplicate clears from resolver, index, and doctor checks.
"""
import datetime as dt
import fcntl
import hashlib
import json
import os
import pathlib
import re
import stat
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(os.environ["RIG_ROOT"]).resolve()
RIG = pathlib.Path(os.environ["RIG_DIR"])
MEMORY = RIG / "memory"
SESSIONS = MEMORY / "sessions"
AS_JSON = "--json" in sys.argv[1:]
VERBOSE = "--verbose" in sys.argv[1:]
RECORD_NAME = re.compile(r"session-[A-Za-z0-9._-]+\.json\Z")
ANCHOR_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*\Z")


class Refusal(Exception):
    def __init__(self, reason, detail=None):
        self.reason = reason
        self.detail = detail or {}


def emit(ok, reason, detail=None, status=0):
    result = {"ok": ok, "reason": reason, **(detail or {})}
    print(json.dumps(result) if AS_JSON else json.dumps(result, indent=2))
    raise SystemExit(status)


def project_identity():
    try:
        common = subprocess.check_output(
            ["git", "-C", str(ROOT), "rev-parse", "--git-common-dir"],
            text=True, encoding="utf-8", errors="replace",
            stderr=subprocess.DEVNULL).strip()
        common = pathlib.Path(common if os.path.isabs(common) else ROOT / common).resolve()
    except (OSError, subprocess.SubprocessError):
        common = ROOT
    return hashlib.sha256(str(common).encode()).hexdigest()


PROJECT_ID = project_identity()


def safe_dir(path):
    if path.is_symlink() or any(parent.is_symlink() for parent in path.parents):
        raise Refusal("unsafe_storage")
    if not path.is_dir():
        raise Refusal("unsafe_storage")


def read_record(path):
    if path.is_symlink() or not path.is_file():
        raise Refusal("unsafe_record_path")
    if path.stat().st_size > 1048576:
        raise Refusal("malformed_record")
    raw = path.read_bytes()
    try:
        data = json.loads(raw)
    except (UnicodeError, ValueError):
        raise Refusal("malformed_record") from None
    if not isinstance(data, dict) or type(data.get("schema_version")) is not int:
        raise Refusal("malformed_record")
    if data["schema_version"] != 1:
        raise Refusal("unsupported_schema")
    if (not isinstance(data.get("anchor"), str) or not data["anchor"] or
            data.get("agent") not in ("claude", "codex", "opencode") or
            not isinstance(data.get("native"), dict) or
            not isinstance(data["native"].get("session_id"), str) or
            not data["native"]["session_id"] or
            not isinstance(data.get("project"), dict) or
            not isinstance(data.get("lifecycle"), dict)):
        raise Refusal("malformed_record")
    if data["project"].get("identity") != PROJECT_ID:
        raise Refusal("cross_project")
    if data["lifecycle"].get("state") not in ("active", "inactive", "orphaned", "complete", "ended_no_wrap"):
        raise Refusal("invalid_lifecycle")
    return data, raw


def timestamp(value):
    if not isinstance(value, str):
        raise ValueError
    parsed = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError
    return parsed.astimezone(dt.timezone.utc)


def last_activity(data):
    candidates = [data.get("updated_at"), data["lifecycle"].get("last_event_at"), data.get("created_at")]
    parsed = []
    for value in candidates:
        try:
            parsed.append(timestamp(value))
        except (ValueError, TypeError, AttributeError):
            continue
    if not parsed:
        raise ValueError
    return max(parsed)


def deterministic_key(path, data):
    """Stable recency key used to identify the current duplicate counterpart.

    Later activity wins; revision and anchor/path names break equal-time ties so
    repeated runs select the same candidate regardless of directory order.
    """
    stamps = []
    for value in (data.get("updated_at"),
                  (data.get("lifecycle") or {}).get("last_event_at"),
                  (data.get("native") or {}).get("bound_at"),
                  data.get("created_at")):
        try:
            stamps.append(timestamp(value))
        except (ValueError, TypeError, AttributeError):
            continue
    latest = max(stamps) if stamps else dt.datetime.min.replace(tzinfo=dt.timezone.utc)
    revision = data.get("revision") if isinstance(data.get("revision"), int) else 0
    return (latest, revision, str(data.get("anchor") or ""), path.name)


def pid_alive(pid):
    if type(pid) is not int or pid < 1:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def current_pid_text():
    return os.environ.get("RIG_SESSION_PID") or str(os.getppid())


def current_anchor_hint():
    """Mirror the resolver's launcher anchor and PID-sentinel precedence."""
    explicit = os.environ.get("RIG_SESSION_ANCHOR", "")
    if explicit:
        return explicit, "current_session_anchor"
    pid_text = current_pid_text()
    if pid_text.isdigit():
        try:
            value = (pathlib.Path("/tmp") /
                     (".rig-session-" + pid_text + ".uuid")).read_text().strip()
        except OSError:
            value = ""
        if value:
            return value, "current_session_pid_sentinel"
    return "", None


def current_hint_entries(entries):
    """Return the record explicitly named by launcher env, sentinel, or PID."""
    current_file = os.environ.get("RIG_SESSION_FILE")
    if current_file:
        try:
            target = pathlib.Path(current_file).resolve()
        except (OSError, RuntimeError):
            target = None
        if target is not None:
            matches = [item for item in entries if item[0].resolve() == target]
            if len(matches) == 1:
                return matches[0]
    anchor, _ = current_anchor_hint()
    if anchor:
        matches = [item for item in entries if item[1].get("anchor") == anchor]
        if len(matches) == 1:
            return matches[0]
    pid_text = current_pid_text()
    if pid_text.isdigit():
        direct_name = "session-" + pid_text + ".json"
        matches = [item for item in entries if item[0].name == direct_name]
        if len(matches) == 1:
            return matches[0]
    return None


def pick_current(entries):
    hinted = current_hint_entries(entries)
    if hinted is not None:
        return hinted
    return max(entries, key=lambda item: deterministic_key(item[0], item[1]))


def live_signals(data, path):
    """Return the local signals that prove this native session is still live.

    The provider has no portable liveness API, so the evidence is deliberately
    local and conservative: an alive recorded PID, a native ID exported by the
    current process, or the current Rig session resolving to this record
    through launcher env, anchor, PID sentinel, or direct PID record.
    """
    signals = []
    pid = (data.get("runtime") or {}).get("pid")
    if pid_alive(pid):
        signals.append("live_pid")
    native = data["native"]["session_id"]
    for name in ("CODEX_THREAD_ID", "CLAUDE_CODE_SESSION_ID", "OPENCODE_SESSION_ID"):
        if os.environ.get(name) == native:
            signals.append("live_" + name.lower())
    anchor = data["anchor"]
    hinted_anchor, anchor_signal = current_anchor_hint()
    if anchor_signal and hinted_anchor == anchor:
        signals.append(anchor_signal)
    current_file = os.environ.get("RIG_SESSION_FILE")
    if current_file:
        try:
            if pathlib.Path(current_file).resolve() == path.resolve():
                signals.append("current_session_file")
        except (OSError, RuntimeError):
            pass
    pid_text = current_pid_text()
    if pid_text.isdigit() and path.name == "session-" + pid_text + ".json":
        signals.append("current_session_pid_file")
    return signals


def candidate(path, data, days, active_entries=None):
    activity = last_activity(data)
    age = max(0.0, (dt.datetime.now(dt.timezone.utc) - activity).total_seconds() / 86400)
    signals = live_signals(data, path)
    reasons = []
    if age < days:
        reasons.append("too_recent")
    reasons.extend(signals)
    if active_entries and same_binding_entries(path, data, active_entries):
        if lineage_dependents(path, data):
            reasons.append("dependent_lineage_records")
    return {
        "anchor": data["anchor"],
        "agent": data["agent"],
        "state": data["lifecycle"].get("state", "unknown"),
        "record": str(path.relative_to(SESSIONS)),
        "last_activity_at": activity.isoformat(),
        "age_days": round(age, 2),
        "pid": (data.get("runtime") or {}).get("pid"),
        "provider_live_state": "unknown",
        "native_session_live": bool(signals),
        "live_signals": signals,
        "eligible": not reasons,
        "skip_reasons": reasons,
        "native_id_sha256": hashlib.sha256(data["native"]["session_id"].encode()).hexdigest()[:16],
        "native_session_id": data["native"]["session_id"] if VERBOSE else None,
    }


def same_binding_entries(path, data, active_entries):
    return [
        item for item in active_entries
        if item[0].resolve() != path.resolve()
        and item[1].get("agent") == data.get("agent")
        and (item[1].get("project") or {}).get("identity") == (data.get("project") or {}).get("identity")
        and (item[1].get("native") or {}).get("session_id") == (data.get("native") or {}).get("session_id")
    ]


def targeted_report(path, data, active_entries):
    activity = last_activity(data)
    age = max(0.0, (dt.datetime.now(dt.timezone.utc) - activity).total_seconds() / 86400)
    peers = same_binding_entries(path, data, active_entries)
    duplicate = bool(peers)
    raw_signals = live_signals(data, path)
    skip = []
    remaining_signals = list(raw_signals)
    preserved = None
    current_tie = False
    if duplicate:
        candidates = [(path, data)] + peers
        preserved_candidates = peers
        preserved = pick_current(preserved_candidates)
        hinted = current_hint_entries(candidates)
        hinted_target = hinted is not None and hinted[0].resolve() == path.resolve()
        key = deterministic_key(path, data)
        peer_keys = [deterministic_key(peer_path, peer_data) for peer_path, peer_data in peers]
        unique_newest = all(key > peer_key for peer_key in peer_keys)
        if not unique_newest and all(key == peer_key for peer_key in peer_keys):
            current_tie = True
        if hinted_target or unique_newest:
            skip.append("current_session")
        # The live native env names the shared binding, not this specific
        # duplicate record; the preserved counterpart remains active.
        remaining_signals = [
            signal for signal in remaining_signals
            if signal not in ("live_codex_thread_id", "live_claude_code_session_id",
                              "live_opencode_session_id")
        ]
        preserved_pid = (preserved[1].get("runtime") or {}).get("pid") if preserved else None
        if (data.get("runtime") or {}).get("pid") == preserved_pid:
            remaining_signals = [signal for signal in remaining_signals if signal != "live_pid"]
        if any(signal.startswith("current_session_") for signal in remaining_signals):
            if "current_session" not in skip:
                skip.append("current_session")
            remaining_signals = [
                signal for signal in remaining_signals
                if not signal.startswith("current_session_")
            ]
    for signal in remaining_signals:
        if signal not in skip:
            skip.append(signal)
    reasons = list(dict.fromkeys(skip))
    report = {
        "anchor": data["anchor"],
        "agent": data["agent"],
        "state": data["lifecycle"].get("state", "unknown"),
        "record": str(path.relative_to(SESSIONS)),
        "last_activity_at": activity.isoformat(),
        "age_days": round(age, 2),
        "pid": (data.get("runtime") or {}).get("pid"),
        "provider_live_state": "unknown",
        "native_session_live": bool(remaining_signals),
        "live_signals": remaining_signals,
        "eligible": not reasons,
        "skip_reasons": reasons,
        "native_id_sha256": hashlib.sha256(data["native"]["session_id"].encode()).hexdigest()[:16],
        "native_session_id": data["native"]["session_id"] if VERBOSE else None,
        "mode": "explicit_anchor",
        "targeted": True,
        "bypasses_age_threshold": True,
        "duplicate_binding": duplicate,
        "current_tie": current_tie,
    }
    if duplicate and preserved is not None:
        report["preserved_anchor"] = preserved[1].get("anchor")
        report["preserved_record"] = str(preserved[0].relative_to(SESSIONS))
    return report


def scan_active():
    safe_dir(RIG)
    safe_dir(MEMORY)
    if not SESSIONS.exists() and not SESSIONS.is_symlink():
        return [], []
    safe_dir(SESSIONS)
    records, errors = [], []
    for path in sorted(SESSIONS.glob("session-*.json")):
        try:
            if not RECORD_NAME.fullmatch(path.name):
                errors.append({"record": path.name, "reason": "unsafe_record_path"})
                continue
            data, _ = read_record(path)
            if data["lifecycle"]["state"] != "active":
                continue
            records.append((path, data))
        except Refusal as exc:
            errors.append({"record": path.name, "reason": exc.reason})
    return records, errors


def eligible_records(days):
    records, errors = scan_active()
    candidates, skipped = [], []
    for path, data in records:
        report = candidate(path, data, days, records)
        (candidates if report["eligible"] else skipped).append(report)
    return candidates, skipped, errors, records


def all_record_entries():
    """Read every valid project record, including done and ended records."""
    entries = []
    for base in (SESSIONS, SESSIONS / "done"):
        if not base.is_dir():
            continue
        for path in sorted(base.glob("session-*.json")):
            if not RECORD_NAME.fullmatch(path.name):
                continue
            try:
                data, _ = read_record(path)
            except Refusal:
                continue
            entries.append((path, data))
    return entries


def lineage_dependents(path, data):
    """Records whose lineage names this record's native ID as their parent.

    Tombstoning a duplicate binding rewrites native.session_id, which would
    make every fork/continuation child reference a parent ID that no longer
    exists. Refuse the retirement instead of producing a broken graph.
    """
    native = (data.get("native") or {}).get("session_id")
    anchor = data.get("anchor")
    dependents = []
    for other_path, other in all_record_entries():
        try:
            if other_path.resolve() == path.resolve():
                continue
        except OSError:
            continue
        lineage = other.get("lineage")
        if not isinstance(lineage, dict):
            continue
        if lineage.get("parent_native_session_id") != native:
            continue
        parent_anchor = lineage.get("parent_anchor")
        if parent_anchor not in (None, "", anchor):
            continue
        dependents.append({
            "anchor": other.get("anchor"),
            "record": str(other_path.relative_to(SESSIONS)),
        })
    return dependents


def atomic_write(path, data):
    raw = (json.dumps(data, indent=2) + "\n").encode()
    mode = stat.S_IMODE(path.stat().st_mode)
    fd, name = tempfile.mkstemp(prefix=".session-", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(raw)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(name, mode)
        os.replace(name, path)
    finally:
        try:
            os.unlink(name)
        except FileNotFoundError:
            pass


def retired_binding_tombstone(native_id, anchor):
    digest = hashlib.sha256((native_id + "\0" + anchor).encode()).hexdigest()[:24]
    return "retired-" + digest


def apply_retirement(path, data, report, days, mode, active_entries):
    peers = same_binding_entries(path, data, active_entries)
    duplicate = bool(peers)
    now = dt.datetime.now(dt.timezone.utc).astimezone().isoformat(timespec="seconds")
    old_native = data["native"]["session_id"]
    preserved = pick_current(peers) if peers else None
    evidence = {
        "source": "session_reap",
        "reason": "no_live_native_session",
        "observed_at": now,
        "older_than_days": days,
        "last_activity_at": report["last_activity_at"],
        "pid": report["pid"],
        "native_id_sha256": hashlib.sha256(old_native.encode()).hexdigest()[:16],
        "mode": mode,
        "trigger": "explicit_anchor" if mode == "explicit_anchor" else "age_window",
        "duplicate_binding": duplicate,
        "binding_neutralized": duplicate,
    }
    if preserved is not None:
        preserved_anchor = preserved[1].get("anchor") or ""
        evidence["preserved_anchor_sha256"] = hashlib.sha256(
            preserved_anchor.encode()).hexdigest()[:16]
    data["lifecycle"].update({
        "state": "inactive",
        "last_event": "reaped_stale",
        "last_event_at": now,
        "end_reason": "reaped_stale",
        "end_evidence": evidence,
    })
    if duplicate:
        dependents = lineage_dependents(path, data)
        if dependents:
            raise Refusal("dependent_lineage_records", {
                "dependent_records": dependents, "no_write": True})
        tombstone = retired_binding_tombstone(old_native, data["anchor"])
        data["native"]["session_id"] = tombstone
        if data["native"].get("root_session_id") == old_native:
            data["native"]["root_session_id"] = tombstone
        data["native"]["retired_at"] = now
        data["native"]["retired_source"] = "session_reap"
        if preserved is not None:
            preserved_anchor = preserved[1].get("anchor") or ""
            data["native"]["replaced_by_anchor_sha256"] = hashlib.sha256(
                preserved_anchor.encode()).hexdigest()[:16]
    data["updated_at"] = now
    data["revision"] = int(data.get("revision", 0)) + 1
    atomic_write(path, data)
    return report


def retire(path, report, days, active_entries):
    # Re-read and re-check under the bind lock: a bind or a new activity signal
    # between the preview and the write must win over an acknowledgement.
    data, _ = read_record(path)
    if data["lifecycle"]["state"] != "active":
        return None
    current = candidate(path, data, days, active_entries)
    if not current["eligible"]:
        return current
    return apply_retirement(path, data, current, days, "age_window", active_entries)


def retire_targeted(path, days):
    active_entries, _ = scan_active()
    matches = [(p, d) for p, d in active_entries if p.resolve() == path.resolve()]
    if not matches:
        return None
    _, data = matches[0]
    current = targeted_report(path, data, active_entries)
    if not current["eligible"]:
        return current
    return apply_retirement(path, data, current, days, "explicit_anchor", active_entries)


def audit_event(older_than, reaped, mode="age_window", requested_anchors=None):
    event = {
        "schema_version": 1,
        "action": "reap",
        "mode": mode,
        "at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "older_than_days": older_than,
        "count": len(reaped),
        "anchors_sha256": [hashlib.sha256(item["anchor"].encode()).hexdigest() for item in reaped],
        "native_ids_sha256": [item["native_id_sha256"] for item in reaped],
    }
    if mode == "explicit_anchor":
        event["requested_anchors_sha256"] = [
            hashlib.sha256(anchor.encode()).hexdigest() for anchor in (requested_anchors or [])]
        event["preserved_anchors_sha256"] = [
            hashlib.sha256((item.get("preserved_anchor") or "").encode()).hexdigest()
            for item in reaped if item.get("preserved_anchor")]
    try:
        fd = os.open(MEMORY / "session-reap-audit.jsonl",
                     os.O_CREAT | os.O_APPEND | os.O_WRONLY | getattr(os, "O_NOFOLLOW", 0), 0o600)
        with os.fdopen(fd, "ab") as stream:
            if stat.S_IMODE(os.fstat(stream.fileno()).st_mode) & 0o077:
                return False
            stream.write((json.dumps(event, sort_keys=True) + "\n").encode())
            stream.flush()
            os.fsync(stream.fileno())
        return True
    except OSError:
        return False


def parse():
    args = sys.argv[1:]
    days = None
    dry_run = acknowledge = False
    anchors = []
    i = 0
    while i < len(args):
        arg = args[i]
        if arg in ("--json", "--verbose"):
            i += 1
        elif arg == "--dry-run":
            if dry_run:
                raise Refusal("invalid_input")
            dry_run = True
            i += 1
        elif arg == "--acknowledge":
            if acknowledge:
                raise Refusal("invalid_input")
            acknowledge = True
            i += 1
        elif arg == "--older-than" and i + 1 < len(args):
            if days is not None:
                raise Refusal("invalid_input")
            try:
                days = int(args[i + 1])
            except ValueError:
                raise Refusal("invalid_input") from None
            i += 2
        elif arg == "--anchor" and i + 1 < len(args):
            value = args[i + 1]
            if (not ANCHOR_NAME.fullmatch(value) or len(value) > 256 or
                    value in anchors):
                raise Refusal("invalid_input")
            anchors.append(value)
            i += 2
        else:
            raise Refusal("invalid_input")
    if anchors:
        if days is not None and not 1 <= days <= 36500:
            raise Refusal("invalid_input")
    elif days is None or not 1 <= days <= 36500:
        raise Refusal("invalid_input")
    if dry_run == acknowledge:
        # An explicit preview or an explicit acknowledgement, never neither
        # and never both.
        raise Refusal("invalid_input")
    return days, anchors, dry_run, acknowledge


def main():
    days, anchors, dry_run, acknowledge = parse()
    if anchors:
        active_entries, scan_errors = scan_active()
        by_anchor = {}
        for p, d in active_entries:
            by_anchor.setdefault(d["anchor"], []).append((p, d))
        candidates, skipped, errors = [], [], list(scan_errors)
        missing = []
        duplicate_anchors = []
        blocked_lineage = []
        for anchor in anchors:
            entries = by_anchor.get(anchor, [])
            if not entries:
                missing.append(anchor)
                skipped.append({
                    "anchor": anchor, "record": None, "eligible": False,
                    "skip_reasons": ["not_found_or_inactive"], "targeted": True,
                    "mode": "explicit_anchor",
                })
                continue
            if len(entries) > 1:
                duplicate_anchors.append(anchor)
                errors.append({"anchor": anchor, "reason": "duplicate_anchor"})
                skipped.append({
                    "anchor": anchor, "record": None, "eligible": False,
                    "skip_reasons": ["duplicate_anchor"], "targeted": True,
                    "mode": "explicit_anchor",
                })
                continue
            path, data = entries[0]
            if same_binding_entries(path, data, active_entries):
                dependents = lineage_dependents(path, data)
                if dependents:
                    blocked_lineage.append({
                        "anchor": anchor,
                        "record": str(path.relative_to(SESSIONS)),
                        "dependent_records": dependents,
                    })
                    continue
            try:
                report = targeted_report(path, data, active_entries)
            except (OSError, ValueError, TypeError, AttributeError):
                errors.append({"record": path.name, "reason": "storage_or_record_error"})
                continue
            (candidates if report["eligible"] else skipped).append(report)
        if errors:
            emit(False, "storage_or_record_error", {
                "errors": errors, "skipped": skipped,
                "no_write": True, "targeted": True,
            }, 4)
        if blocked_lineage:
            emit(False, "dependent_lineage_records", {
                "blocked": blocked_lineage, "skipped": skipped,
                "no_write": True, "targeted": True,
            }, 3)
        if missing:
            emit(False, "not_found", {
                "missing_anchors": missing, "skipped": skipped, "errors": errors,
                "no_write": True, "targeted": True,
            }, 1)
        if duplicate_anchors:
            emit(False, "duplicate_anchor", {
                "duplicate_anchors": duplicate_anchors, "skipped": skipped,
                "errors": errors, "no_write": True, "targeted": True,
            }, 2)
        command = "bin/rig session reap " + " ".join("--anchor " + a for a in anchors)
        next_step = (command + " --acknowledge --json") if candidates else "bin/rig session doctor --json"
        if dry_run:
            emit(True, "reap_preview", {
                "dry_run": True, "mode": "explicit_anchor",
                "requested_anchors": anchors, "older_than_days": days,
                "candidates": candidates, "skipped": skipped, "errors": errors,
                "no_write": True, "next_step": next_step,
            })
        lock = open(SESSIONS / ".bind.lock", "a+") if SESSIONS.is_dir() else None
        if lock is not None:
            fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        try:
            fresh_entries, _ = scan_active()
            blocked_apply = []
            for report in candidates:
                path = SESSIONS / report["record"]
                try:
                    data, _ = read_record(path)
                except Refusal as exc:
                    errors.append({"record": report["record"], "reason": exc.reason})
                    continue
                if data.get("lifecycle", {}).get("state") != "active":
                    continue
                if same_binding_entries(path, data, fresh_entries):
                    dependents = lineage_dependents(path, data)
                    if dependents:
                        blocked_apply.append({
                            "anchor": report["anchor"],
                            "record": report["record"],
                            "dependent_records": dependents,
                        })
            if errors:
                emit(False, "storage_or_record_error", {
                    "errors": errors, "skipped": skipped,
                    "no_write": True, "targeted": True,
                }, 4)
            if blocked_apply:
                emit(False, "dependent_lineage_records", {
                    "blocked": blocked_apply, "skipped": skipped,
                    "no_write": True, "targeted": True,
                }, 3)
            retired, refused = [], []
            for report in candidates:
                path = SESSIONS / report["record"]
                try:
                    current = retire_targeted(path, days)
                except Refusal as exc:
                    if exc.reason == "dependent_lineage_records":
                        emit(False, exc.reason, {
                            "errors": [{"record": report["record"], "reason": exc.reason}],
                            "no_write": True, "targeted": True,
                        }, 3)
                    refused.append({**report, "reason": exc.reason})
                    continue
                if current is None:
                    refused.append({**report, "reason": "already_inactive"})
                elif current["eligible"]:
                    retired.append(current)
                else:
                    refused.append({**report, "reason": "changed",
                                    "skip_reasons": current["skip_reasons"]})
        finally:
            if lock is not None:
                lock.close()
        audit_ok = audit_event(days, retired, "explicit_anchor", anchors) if retired else True
        emit(True, "reaped", {
            "mode": "explicit_anchor", "requested_anchors": anchors,
            "older_than_days": days, "reaped": retired, "refused": refused,
            "skipped": skipped, "errors": errors, "audit_ok": audit_ok, "no_write": False,
        })
    candidates, skipped, errors, active_entries = eligible_records(days)
    if dry_run:
        emit(True, "reap_preview", {
            "dry_run": True, "mode": "age_window", "older_than_days": days,
            "candidates": candidates, "skipped": skipped, "errors": errors,
            "no_write": True,
            "next_step": "bin/rig session reap --older-than %d --acknowledge --json" % days,
        })
    lock = open(SESSIONS / ".bind.lock", "a+") if SESSIONS.is_dir() else None
    if lock is not None:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
    try:
        retired, refused = [], []
        for report in candidates:
            path = SESSIONS / report["record"]
            try:
                fresh_entries, _ = scan_active()
                current = retire(path, report, days, fresh_entries)
            except Refusal as exc:
                refused.append({**report, "reason": exc.reason})
                continue
            if current is None:
                refused.append({**report, "reason": "already_inactive"})
            elif current["eligible"]:
                retired.append(current)
            else:
                refused.append({**report, "reason": "changed", "skip_reasons": current["skip_reasons"]})
    finally:
        if lock is not None:
            lock.close()
    audit_ok = audit_event(days, retired)
    emit(True, "reaped", {
        "mode": "age_window", "older_than_days": days,
        "reaped": retired, "refused": refused,
        "skipped": skipped, "errors": errors, "audit_ok": audit_ok, "no_write": False,
    })


if __name__ == "__main__":
    try:
        main()
    except Refusal as exc:
        emit(False, exc.reason, {"no_write": True, **exc.detail}, 3)
    except (OSError, UnicodeError, ValueError, TypeError):
        emit(False, "storage_or_record_error", {"no_write": True}, 4)

#!/usr/bin/env python3
"""Explicitly retire active session records that have no live native session.

`reap` never deletes a record. It reports the evidence behind each candidate
and, only with --acknowledge, rewrites an eligible record's lifecycle state to
`inactive` with an end reason and evidence. A record is never touched while a
local runtime PID is alive, while the current process still reports its native
ID, or while the current session resolves to it.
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
        except ValueError:
            continue
    if not parsed:
        raise ValueError
    return max(parsed)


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


def live_signals(data, path):
    """Return the local signals that prove this native session is still live.

    The provider has no portable liveness API, so the evidence is deliberately
    local and conservative: an alive recorded PID, a native ID exported by the
    current process, or the current Rig session resolving to this record.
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
    if os.environ.get("RIG_SESSION_ANCHOR") == anchor:
        signals.append("current_session_anchor")
    current_file = os.environ.get("RIG_SESSION_FILE")
    if current_file:
        try:
            if pathlib.Path(current_file).resolve() == path.resolve():
                signals.append("current_session_file")
        except (OSError, RuntimeError):
            pass
    return signals


def candidate(path, data, days):
    activity = last_activity(data)
    age = max(0.0, (dt.datetime.now(dt.timezone.utc) - activity).total_seconds() / 86400)
    signals = live_signals(data, path)
    reasons = []
    if age < days:
        reasons.append("too_recent")
    reasons.extend(signals)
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


def eligible_records(days):
    safe_dir(RIG)
    safe_dir(MEMORY)
    if not SESSIONS.exists() and not SESSIONS.is_symlink():
        return [], [], []
    safe_dir(SESSIONS)
    candidates, skipped, errors = [], [], []
    for path in sorted(SESSIONS.glob("session-*.json")):
        try:
            if not RECORD_NAME.fullmatch(path.name):
                errors.append({"record": path.name, "reason": "unsafe_record_path"})
                continue
            data, _ = read_record(path)
            if data["lifecycle"]["state"] != "active":
                continue
            report = candidate(path, data, days)
            (candidates if report["eligible"] else skipped).append(report)
        except Refusal as exc:
            errors.append({"record": path.name, "reason": exc.reason})
    return candidates, skipped, errors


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


def retire(path, report, days):
    # Re-read and re-check under the bind lock: a bind or a new activity signal
    # between the preview and the write must win over an acknowledgement.
    data, _ = read_record(path)
    if data["lifecycle"]["state"] != "active":
        return None
    current = candidate(path, data, days)
    if not current["eligible"]:
        return current
    now = dt.datetime.now(dt.timezone.utc).astimezone().isoformat(timespec="seconds")
    data["lifecycle"].update({
        "state": "inactive",
        "last_event": "reaped_stale",
        "last_event_at": now,
        "end_reason": "reaped_stale",
        "end_evidence": {
            "source": "session_reap",
            "reason": "no_live_native_session",
            "observed_at": now,
            "older_than_days": days,
            "last_activity_at": report["last_activity_at"],
            "pid": report["pid"],
            "native_id_sha256": hashlib.sha256(
                data["native"]["session_id"].encode()).hexdigest()[:16],
        },
    })
    data["updated_at"] = now
    data["revision"] = int(data.get("revision", 0)) + 1
    atomic_write(path, data)
    return current


def audit_event(older_than, reaped):
    event = {
        "schema_version": 1,
        "action": "reap",
        "at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "older_than_days": older_than,
        "count": len(reaped),
        "anchors_sha256": [hashlib.sha256(item["anchor"].encode()).hexdigest() for item in reaped],
        "native_ids_sha256": [item["native_id_sha256"] for item in reaped],
    }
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
        else:
            raise Refusal("invalid_input")
    if days is None or not 1 <= days <= 36500:
        raise Refusal("invalid_input")
    if dry_run == acknowledge:
        # An explicit preview or an explicit acknowledgement, never neither
        # and never both.
        raise Refusal("invalid_input")
    return days, dry_run, acknowledge


def main():
    days, dry_run, acknowledge = parse()
    candidates, skipped, errors = eligible_records(days)
    if dry_run:
        emit(True, "reap_preview", {
            "dry_run": True, "older_than_days": days, "candidates": candidates,
            "skipped": skipped, "errors": errors, "no_write": True,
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
                current = retire(path, report, days)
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
        "older_than_days": days, "reaped": retired, "refused": refused,
        "skipped": skipped, "errors": errors, "audit_ok": audit_ok, "no_write": False,
    })


if __name__ == "__main__":
    try:
        main()
    except Refusal as exc:
        emit(False, exc.reason, {"no_write": True, **exc.detail}, 3)
    except (OSError, UnicodeError, ValueError, TypeError):
        emit(False, "storage_or_record_error", {"no_write": True}, 4)

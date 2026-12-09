#!/usr/bin/env python3
"""Acquire a portable global installer lock on a Bash-inherited file descriptor.

Bash 3.2 opens descriptors 7–9 read-only and keeps them open through the
global section. flock belongs to each shared open file description, so locks
stay held when this short-lived helper exits and are released when Bash closes
the descriptors or dies. The metadata writer verifies the inode before writing.
"""

import argparse
import errno
import fcntl
import hashlib
import json
import os
import stat
import subprocess
import sys
import time
from datetime import datetime, timezone


def fail(message):
    print(f"Global upgrade lock: {message}", file=sys.stderr)
    return 2


def identity(path, fd):
    disk = os.lstat(path)
    opened = os.fstat(fd)
    if not stat.S_ISREG(disk.st_mode) or not stat.S_ISREG(opened.st_mode):
        raise ValueError("lock path is not a regular file")
    if (disk.st_dev, disk.st_ino) != (opened.st_dev, opened.st_ino):
        raise ValueError("lock path changed while opening it")
    if disk.st_uid != os.getuid() or disk.st_mode & 0o077:
        raise ValueError("lock file must be owned by this user and private")
    return opened


def prepare(path):
    flags = os.O_RDONLY | os.O_CREAT | os.O_NOFOLLOW
    fd = os.open(path, flags, 0o600)
    try:
        identity(path, fd)
    finally:
        os.close(fd)
    return 0


def lock_paths(roots):
    # The config root may not exist yet. Keep its lock in a stable runtime
    # location, keyed by canonical root, so first-time installs also serialize.
    # Include the uid: global layers are per-user and another user's file in
    # the shared runtime directory must not block this user's installation.
    paths = set()
    for root in roots:
        canonical = os.path.realpath(root)
        digest = hashlib.sha256(os.fsencode(canonical)).hexdigest()[:32]
        paths.add(f"/tmp/.rig-global-upgrade-{os.getuid()}-{digest}.lock")
    return sorted(paths)


def owner_from(fd):
    os.lseek(fd, 0, os.SEEK_SET)
    try:
        value = json.loads(os.read(fd, 8192))
        return value if isinstance(value, dict) else {}
    except (ValueError, UnicodeDecodeError):
        return {}


def describe(owner):
    if not owner:
        return "owner metadata unavailable"
    project = str(owner.get("project", "unknown")).replace("\n", " ")
    return (f"project={project}, pid={owner.get('pid', 'unknown')}, "
            f"started_at={owner.get('started_at', 'unknown')}")


def process_start(pid):
    try:
        result = subprocess.run(
            ["ps", "-p", str(pid), "-o", "lstart="],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, check=False,
        )
    except OSError:
        return ""
    return result.stdout.strip() if result.returncode == 0 else ""


def stale_reason(owner):
    try:
        pid = int(owner["pid"])
        if pid <= 0:
            return "invalid recorded pid"
        os.kill(pid, 0)
    except (KeyError, ValueError, TypeError):
        return "invalid recorded pid" if owner else ""
    except ProcessLookupError:
        return "recorded process is no longer running"
    except PermissionError:
        return ""
    recorded = owner.get("process_start", "")
    observed = process_start(pid)
    if recorded and observed and recorded != observed:
        return "pid was reused by a different process"
    return ""


def write_owner(path, lock_fd, owner):
    flags = os.O_WRONLY | os.O_NOFOLLOW
    fd = os.open(path, flags)
    try:
        identity(path, lock_fd)
        opened = os.fstat(fd)
        locked = os.fstat(lock_fd)
        if (opened.st_dev, opened.st_ino) != (locked.st_dev, locked.st_ino):
            raise ValueError("lock file changed before owner metadata write")
        payload = ((json.dumps(owner, sort_keys=True) + "\n").encode()
                   if owner is not None else b"")
        os.ftruncate(fd, 0)
        os.write(fd, payload)
        os.fsync(fd)
    finally:
        os.close(fd)


def acquire(path, fd, project, pid, timeout):
    identity(path, fd)
    deadline = time.monotonic() + timeout
    reported = False
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except OSError as exc:
            if exc.errno not in (errno.EAGAIN, errno.EWOULDBLOCK):
                raise
            owner = owner_from(fd)
            if not reported:
                print(f"Global upgrade lock busy ({describe(owner)}); "
                      f"waiting up to {timeout}s.", file=sys.stderr)
                reported = True
            if time.monotonic() >= deadline:
                return fail(f"timed out waiting for {describe(owner_from(fd))}")
            time.sleep(0.2)

    identity(path, fd)
    previous = owner_from(fd)
    stale = stale_reason(previous)
    if stale:
        print(f"Reclaimed stale global upgrade lock: {describe(previous)}; "
              f"evidence: {stale}.", file=sys.stderr)
    owner = {
        "project": project,
        "pid": pid,
        "started_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "process_start": process_start(pid),
    }
    write_owner(path, fd, owner)
    return 0


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    prep = sub.add_parser("prepare")
    prep.add_argument("path")
    paths = sub.add_parser("paths")
    paths.add_argument("roots", nargs="+")
    release = sub.add_parser("release")
    release.add_argument("path")
    release.add_argument("fd", nargs="?", type=int, default=9)
    claim = sub.add_parser("acquire")
    claim.add_argument("path")
    claim.add_argument("project")
    claim.add_argument("pid", type=int)
    claim.add_argument("timeout", type=int)
    claim.add_argument("fd", nargs="?", type=int, default=9)
    args = parser.parse_args()
    try:
        if args.command == "prepare":
            return prepare(args.path)
        if args.command == "paths":
            for path in lock_paths(args.roots):
                print(path)
            return 0
        if args.command == "release":
            fcntl.flock(args.fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            write_owner(args.path, args.fd, None)
            return 0
        if not 1 <= args.timeout <= 60:
            return fail("timeout must be between 1 and 60 seconds")
        return acquire(args.path, args.fd, args.project, args.pid, args.timeout)
    except (OSError, ValueError) as exc:
        return fail(str(exc))


if __name__ == "__main__":
    sys.exit(main())

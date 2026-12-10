#!/usr/bin/env python3
"""Durable layer decision record for upgrade transactions (#926).

Each base keeps its existing backup/created journal. This file only records
which bases belong to one layer and the poststates that make finalization safe.
"""

import argparse
import hashlib
import json
import os
import re
import stat
import sys
import tempfile
import time


def fail(message):
    raise ValueError(message)


def atomic_json(path, value):
    parent = os.path.dirname(path)
    if os.path.islink(parent) or not os.path.isdir(parent):
        fail('unsafe layer decision directory: ' + parent)
    fd, temporary = tempfile.mkstemp(prefix='.decision-', dir=parent)
    try:
        with os.fdopen(fd, 'w') as output:
            json.dump(value, output, sort_keys=True, separators=(',', ':'))
            output.write('\n')
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, path)
        directory_fd = os.open(parent, os.O_RDONLY)
        try:
            os.fsync(directory_fd)
        finally:
            os.close(directory_fd)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def read(path):
    with open(path, encoding='utf-8') as source:
        data = json.load(source)
    if data.get('version') != 1 or data.get('state') not in ('open', 'committed'):
        fail('invalid layer decision record')
    if not isinstance(data.get('bases'), list) or not all(
            isinstance(base, str) and os.path.isabs(base) and '\n' not in base
            and os.path.realpath(base) == base
            for base in data['bases']):
        fail('invalid transaction bases')
    token = data.get('id')
    if not isinstance(token, str) or not re.fullmatch(r'[0-9]{8}_[0-9]{6}_[0-9]+', token):
        fail('invalid layer decision identifier')
    finals = data.get('finals')
    if not isinstance(finals, dict) or set(finals) != set(data['bases']):
        fail('invalid finalized backup paths')
    for base, final in finals.items():
        expected_root = os.path.join(base, '.rig-backup')
        if not isinstance(final, str) or os.path.dirname(final) != expected_root:
            fail('invalid finalized backup path')
        if not re.fullmatch(re.escape(token) + r'(?:_[0-9]+)?', os.path.basename(final)):
            fail('invalid finalized backup name')
    return data


def safe_rel(base, rel):
    if not rel or rel.startswith('/') or any(
            part in ('', '.', '..') for part in rel.split('/')) or any(
            character in rel for character in '\t\r\n'):
        fail('unsafe transaction path: ' + repr(rel))
    path = base
    for part in rel.split('/'):
        path = os.path.join(path, part)
        if os.path.islink(path):
            fail('symlink in transaction path: ' + repr(rel))
    return path


def file_state(path):
    try:
        info = os.lstat(path)
    except FileNotFoundError:
        return {'type': 'absent'}
    if not stat.S_ISREG(info.st_mode):
        fail('non-regular transaction destination: ' + path)
    digest = hashlib.sha256()
    with open(path, 'rb') as source:
        for chunk in iter(lambda: source.read(1048576), b''):
            digest.update(chunk)
    return {'type': 'file', 'hash': digest.hexdigest(),
            'mode': stat.S_IMODE(info.st_mode)}


def transaction_dir(data, base):
    backup_root = os.path.join(base, '.rig-backup')
    if os.path.islink(backup_root) or not os.path.isdir(backup_root):
        fail('unsafe transaction backup root: ' + backup_root)
    pending = os.path.join(base, '.rig-backup', '.in-progress')
    finished = data['finals'][base]
    if os.path.isdir(pending) and not os.path.islink(pending):
        if os.path.lexists(finished):
            fail('both pending and finalized transaction exist: ' + base)
        return pending
    if os.path.isdir(finished) and not os.path.islink(finished):
        return finished
    fail('missing or unsafe transaction directory: ' + base)


def entries(data):
    for base in data['bases']:
        transaction = transaction_dir(data, base)
        journal = os.path.join(transaction, '.journal')
        if os.path.islink(journal) or not os.path.isfile(journal):
            fail('missing or unsafe transaction journal: ' + journal)
        with open(journal, encoding='utf-8') as source:
            for raw in source:
                parts = raw.rstrip('\n').split('\t')
                if (not parts or
                        (parts[0] in ('backup', 'created') and len(parts) != 2) or
                        (parts[0] == 'claimed' and
                         (len(parts) != 3 or not re.fullmatch(r'[0-9]+:[0-9]+', parts[2]))) or
                        parts[0] not in ('backup', 'created', 'claimed')):
                    fail('invalid transaction entry: ' + journal)
                rel = parts[1]
                destination = safe_rel(base, rel)
                backup = safe_rel(transaction, rel)
                if parts[0] == 'backup' and (os.path.islink(backup) or
                                             not os.path.isfile(backup)):
                    fail('missing or unsafe transaction backup: ' + backup)
                yield base, rel, destination, parts[0], parts[2] if len(parts) == 3 else ''


def verify_states(data):
    if data['state'] != 'committed':
        fail('layer decision is not committed')
    actual = {}
    for base, rel, destination, operation, evidence in entries(data):
        state = file_state(destination)
        if operation == 'claimed' and state['type'] == 'file':
            info = os.lstat(destination)
            state['inode'] = '%s:%s' % (info.st_dev, info.st_ino)
        actual.setdefault(base, {})[rel] = state
    if actual != data.get('states'):
        fail('committed poststate mismatch; preserving recovery evidence')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('command', choices=(
        'begin', 'register', 'commit', 'verify', 'bases', 'state', 'final-path',
        'finalize', 'cleanup', 'repair-begin', 'repair-empty-base',
        'repair-unregistered-empty-base'))
    parser.add_argument('record')
    parser.add_argument('base', nargs='?')
    parser.add_argument('--allow-base', action='append', default=[])
    parser.add_argument('--rollback-id')
    args = parser.parse_args()
    allowed = [os.path.realpath(base) for base in args.allow_base]
    if args.command == 'repair-begin':
        if not os.path.lexists(args.record):
            return
        if (os.path.islink(args.record) or
                os.path.islink(os.path.dirname(args.record)) or
                not os.path.isdir(args.record)):
            fail('unsafe uninitialized layer decision')
        if os.path.lexists(os.path.join(args.record, 'decision.json')):
            return
        for name in os.listdir(args.record):
            path = os.path.join(args.record, name)
            if not re.fullmatch(r'\.decision-[A-Za-z0-9_]+', name):
                fail('unknown file in uninitialized layer decision: ' + name)
            if os.path.islink(path) or not os.path.isfile(path):
                fail('unsafe provisional decision file: ' + name)
            os.unlink(path)
        os.rmdir(args.record)
        return
    if args.command == 'begin':
        if os.path.lexists(args.record):
            fail('interrupted layer decision already exists: ' + args.record)
        if os.path.islink(os.path.dirname(args.record)):
            fail('symlinked layer decision parent')
        os.mkdir(args.record, 0o700)
        rollback_id = args.rollback_id or '%s_%s' % (
            time.strftime('%Y%m%d_%H%M%S'), os.getpid())
        if not re.fullmatch(r'[0-9]{8}_[0-9]{6}_[0-9]+', rollback_id):
            fail('invalid rollback id')
        atomic_json(os.path.join(args.record, 'decision.json'),
                    {'version': 1, 'state': 'open', 'bases': [], 'finals': {},
                     'id': rollback_id})
        return
    if (os.path.islink(args.record) or
            os.path.islink(os.path.dirname(args.record)) or
            not os.path.isdir(args.record)):
        fail('unsafe or missing layer decision: ' + args.record)
    path = os.path.join(args.record, 'decision.json')
    if os.path.islink(path):
        fail('symlinked layer decision')
    data = read(path)
    if allowed and any(base not in allowed for base in data['bases']):
        fail('decision names a base outside this layer')
    if args.command == 'repair-empty-base':
        base = os.path.realpath(args.base) if args.base else None
        if data['state'] != 'open' or base not in data['bases']:
            fail('invalid empty-base repair')
        backup_root = os.path.join(base, '.rig-backup')
        if os.path.islink(backup_root) or (
                os.path.lexists(backup_root) and not os.path.isdir(backup_root)):
            fail('unsafe transaction backup root: ' + backup_root)
        pending = os.path.join(backup_root, '.in-progress')
        if not os.path.lexists(pending):
            return
        if os.path.islink(pending) or not os.path.isdir(pending):
            fail('unsafe pending transaction: ' + pending)
        if os.path.isfile(os.path.join(pending, '.journal')):
            return
        if os.listdir(pending):
            fail('pending transaction lacks a journal and is not empty: ' + pending)
        os.rmdir(pending)
        return
    if args.command == 'repair-unregistered-empty-base':
        base = os.path.realpath(args.base) if args.base else None
        if data['state'] != 'open' or base not in allowed:
            fail('invalid unregistered empty-base repair')
        if base in data['bases']:
            return
        owner_pid = int(data['id'].rsplit('_', 1)[1])
        try:
            os.kill(owner_pid, 0)
        except ProcessLookupError:
            pass
        except PermissionError:
            fail('layer decision owner is still active')
        except OSError as error:
            fail('cannot verify layer decision owner: ' + str(error))
        else:
            fail('layer decision owner is still active')
        backup_root = os.path.join(base, '.rig-backup')
        if os.path.islink(backup_root) or (
                os.path.lexists(backup_root) and not os.path.isdir(backup_root)):
            fail('unsafe unregistered backup root: ' + backup_root)
        pending = os.path.join(backup_root, '.in-progress')
        if not os.path.lexists(pending):
            return
        if os.path.islink(pending) or not os.path.isdir(pending):
            fail('unsafe unregistered pending transaction: ' + pending)
        names = os.listdir(pending)
        if names == ['.journal']:
            journal = os.path.join(pending, '.journal')
            if (os.path.islink(journal) or not os.path.isfile(journal) or
                    os.path.getsize(journal) != 0):
                fail('unsafe unregistered pending journal: ' + journal)
            os.unlink(journal)
        elif names:
            fail('unregistered pending transaction is not empty: ' + pending)
        os.rmdir(pending)
        return
    if args.command == 'register':
        if data['state'] != 'open' or not args.base or not os.path.isabs(args.base):
            fail('invalid transaction base registration')
        if '\n' in args.base or '\r' in args.base or '\t' in args.base:
            fail('unsafe transaction base')
        base = os.path.realpath(args.base)
        if allowed and base not in allowed:
            fail('transaction base is outside this layer')
        if base not in data['bases']:
            data['bases'].append(base)
            candidate = os.path.join(base, '.rig-backup', data['id'])
            suffix = 0
            while os.path.lexists(candidate):
                suffix += 1
                candidate = os.path.join(base, '.rig-backup', '%s_%s' % (data['id'], suffix))
            data['finals'][base] = candidate
            atomic_json(path, data)
    elif args.command == 'commit':
        if data['state'] != 'open':
            fail('layer decision already committed')
        states = {}
        for base, rel, destination, operation, evidence in entries(data):
            state = file_state(destination)
            if operation in ('created', 'claimed') and state['type'] != 'file':
                fail('created file is missing at commit: ' + destination)
            if operation == 'claimed':
                info = os.lstat(destination)
                state['inode'] = '%s:%s' % (info.st_dev, info.st_ino)
                if state['inode'] != evidence:
                    fail('exclusive owner record changed before commit: ' + destination)
            states.setdefault(base, {})[rel] = state
        data['states'] = states
        data['state'] = 'committed'
        atomic_json(path, data)
    elif args.command == 'verify':
        verify_states(data)
    elif args.command == 'bases':
        for base in data['bases']:
            print(base)
    elif args.command == 'state':
        print(data['state'])
    elif args.command == 'final-path':
        base = os.path.realpath(args.base) if args.base else None
        if base not in data['finals']:
            fail('unknown transaction base')
        print(data['finals'][base])
    elif args.command == 'finalize':
        verify_states(data)
        for base in data['bases']:
            pending = os.path.join(base, '.rig-backup', '.in-progress')
            finished = data['finals'][base]
            if os.path.lexists(pending):
                if os.path.lexists(finished) or os.path.islink(pending):
                    fail('unsafe finalization collision: ' + base)
                os.replace(pending, finished)
                directory_fd = os.open(os.path.dirname(pending), os.O_RDONLY)
                try:
                    os.fsync(directory_fd)
                finally:
                    os.close(directory_fd)
            elif not os.path.isdir(finished) or os.path.islink(finished):
                fail('missing finalized backup: ' + base)
        os.unlink(path)
        os.rmdir(args.record)
    elif args.command == 'cleanup':
        if data['state'] != 'open':
            fail('cannot clean up committed layer')
        if any(os.path.lexists(os.path.join(base, '.rig-backup', '.in-progress'))
               for base in data['bases']):
            fail('pending transaction still exists')
        os.unlink(path)
        os.rmdir(args.record)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print('upgrade journal: ' + str(error), file=sys.stderr)
        sys.exit(2)

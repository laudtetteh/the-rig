#!/usr/bin/env python3
"""Apply ordered, idempotent upgrade migrations (issue #925, first slice).

A migration is one file in `installer/migrations/`, named
`NNNN-kebab-id.py`, that declares exactly these module attributes:

  ID             the applied-migrations id; must equal the filename stem
  INTRODUCED_IN  the release that introduced the change, `X.Y.Z`
  FLOOR          optional oldest installed version the step understands
  LAYER          optional `project` or `global`; omitted means both layers
  precondition(context)   read-only; returns a decision dict
  apply(context)          performs the step; returns a result dict
  postcondition(context)  read-only; returns True or a result dict

`precondition` returns one of:

  {"decision": "apply", "reason": "..."}   the step is needed
  {"decision": "skip",  "reason": "..."}   already satisfied for this layer
  {"decision": "mismatch", "reason": "..."} the layer is in a shape the step
                                            will not touch; stop the chain

Selection is by target, not by the installed version: every step whose
`INTRODUCED_IN` is at or below `--to` and whose optional `LAYER` matches the
state record's layer (`global` or `project`; omitted means both) is a
candidate, and every candidate not listed in the state record's `migrations`
list is evaluated. That is deliberate. #924 writes `installer_version` as the
version that *completed* a run, so the first record an upgraded layer gets
already names the new release; an `(installed, target]` filter would then hide
every step older than the record and silently migrate nothing. Steps are
idempotent and their preconditions decide apply/skip, so re-examining an old
step is how a gap in the record is filled rather than skipped. Layer scoping
keeps a global-brain step from ever being offered a project root whose
user-owned `CLAUDE.md` shares the filename.

`--from` is the installed version used for each step's `FLOOR` check and for
the reported range; it does not filter steps. A layer older than a step's
`FLOOR` is refused with `below-floor` and the exact uncovered range. A
recorded step is reported `already-applied` and its `apply`/`postcondition` are
not called. Its read-only `precondition` may be evaluated again so a replay can
report the paths it considers current and let the caller repair a stale
manifest baseline. `migrations` is an application log, not a sorted set: ids
are appended in the order they ran.

State is the #924 record and nothing else. This runner loads
`installer/rig-state.py` and reuses its validator, canonical serializer and
atomic writer; it appends ids to the existing document's `migrations` list and
leaves every other key untouched. The `.rig-manifest` sidecar stays the
per-file provenance authority.

Wiring: `install.sh` owns the upgrade transaction. It calls this runner before
the file copy loop and, for any step that rewrites a file, writes the manifest
entry under the layer-root rel and records a report artifact; the step itself
opens no backup entry. A recorded step's read-only `precondition` is re-read on
a replay so a baseline left stale by a crash between the atomic replace and the
manifest write can be repaired. There is no content backup: the step is
idempotent, so recovery re-derives the content.

Failure is closed and structured: one canonical JSON object on stderr, exit 2,
and no step is recorded unless its postcondition held. Every refusal after the
first step carries `applied`, the ids this run already recorded.

  python3 installer/migrations.py list
  python3 installer/migrations.py plan  --state PATH [--from V] [--to V]
  python3 installer/migrations.py apply --state PATH [--from V] [--to V] [--root DIR]
"""

import argparse
import contextlib
import fcntl
import hashlib
import importlib.util
import json
import os
import re
import stat
import sys
import tempfile

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
DEFAULT_MIGRATIONS_DIR = os.path.join(SCRIPT_DIR, "migrations")
STATE_MODULE_PATH = os.path.join(SCRIPT_DIR, "rig-state.py")

VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
MIGRATION_FILENAME_RE = re.compile(r"^(\d{4})-[a-z0-9][a-z0-9-]*\.py$")
DECISIONS = ("apply", "skip", "mismatch")


class MigrationError(Exception):
    """A refused run. `code` is a stable machine-readable reason."""

    def __init__(self, code, message, **details):
        super().__init__(message)
        self.code = code
        self.message = message
        self.details = details


class JsonArgumentParser(argparse.ArgumentParser):
    """Emit structured JSON for usage errors instead of a usage paragraph."""

    def error(self, message):
        raise MigrationError("invalid-arguments", message)


def canonical_json(document):
    return json.dumps(
        document, sort_keys=True, separators=(",", ":"), ensure_ascii=True
    )


def load_state_module(path=STATE_MODULE_PATH):
    """Load installer/rig-state.py by path so its writer is the only writer."""
    spec = importlib.util.spec_from_file_location("rig_state", path)
    if spec is None or spec.loader is None:
        raise MigrationError(
            "state-module-missing", f"cannot load the state writer at {path}"
        )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def parse_version(value, label="version"):
    if not isinstance(value, str) or not VERSION_RE.match(value):
        raise MigrationError(
            "invalid-version",
            f"{label} must be a numeric X.Y.Z version, got {value!r}",
        )
    return tuple(int(part) for part in VERSION_RE.match(value).groups())


def migration_id_from_filename(name):
    match = MIGRATION_FILENAME_RE.match(name)
    return name[:-3] if match else None


def load_module(path):
    name = "rig_migration_" + re.sub(r"[^A-Za-z0-9_]", "_", os.path.basename(path)[:-3])
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise MigrationError("migration-load-failed", f"cannot load migration {path}")
    module = importlib.util.module_from_spec(spec)
    try:
        spec.loader.exec_module(module)
    except Exception as exc:  # a broken step must not look like a missing one
        raise MigrationError(
            "migration-load-failed",
            f"cannot import migration {os.path.basename(path)}: {exc}",
        )
    return module


def load_chain(directory):
    """Return migrations ordered by filename, validating the declared shape."""
    if not os.path.isdir(directory):
        raise MigrationError(
            "migrations-dir-missing", f"no migrations directory at {directory}"
        )
    chain = []
    for name in sorted(os.listdir(directory)):
        if name.startswith(".") or not name.endswith(".py"):
            continue
        stem = migration_id_from_filename(name)
        if stem is None:
            raise MigrationError(
                "invalid-migration-name",
                f"migration filename must be NNNN-kebab-id.py: {name}",
            )
        path = os.path.join(directory, name)
        module = load_module(path)
        declared = getattr(module, "ID", None)
        if declared != stem:
            raise MigrationError(
                "invalid-migration-id",
                f"{name} declares ID {declared!r}; it must equal {stem!r}",
            )
        introduced = getattr(module, "INTRODUCED_IN", None)
        floor = getattr(module, "FLOOR", None)
        layer = getattr(module, "LAYER", None)
        if layer is not None and layer not in ("project", "global"):
            raise MigrationError(
                "invalid-migration",
                f"migration {stem} LAYER must be project or global, got {layer!r}",
            )
        for attribute in ("precondition", "apply", "postcondition"):
            if not callable(getattr(module, attribute, None)):
                raise MigrationError(
                    "invalid-migration",
                    f"migration {stem} has no callable {attribute}()",
                )
        step = {
            "id": stem,
            "introduced_in": parse_version(
                introduced, f"INTRODUCED_IN of {stem}"
            ),
            "floor": parse_version(floor, f"FLOOR of {stem}") if floor else None,
            "layer": layer,
            "module": module,
            "path": path,
        }
        if chain and step["introduced_in"] <= chain[-1]["introduced_in"]:
            raise MigrationError(
                "invalid-chain",
                f"migration {stem} is not introduced after "
                f"{chain[-1]['id']}; chain order must match filename order",
            )
        chain.append(step)
    if not chain:
        raise MigrationError(
            "migrations-dir-empty", f"no migrations found in {directory}"
        )
    return chain


def format_version(version):
    return "%d.%d.%d" % version


def floor_of(chain):
    """The oldest installed version the chain understands, when declared."""
    floors = [step["floor"] for step in chain if step["floor"] is not None]
    return min(floors) if floors else None


def check_floors(selected, recorded, requested_from, requested_to):
    """Refuse a layer older than any unrecorded step this request needs.

    Each step's own FLOOR is authoritative. `from` cannot filter the selection
    (the #924 record names the post-run version), so it is checked here
    instead: a layer below a step's FLOOR is a shape the chain does not
    understand, and continuing would guess at the file's contents.
    """
    for step in selected:
        floor = step["floor"]
        if floor is None or step["id"] in recorded or requested_from >= floor:
            continue
        raise MigrationError(
            "below-floor",
            f"migration {step['id']} starts at "
            f"{format_version(floor)}, but this layer is at "
            f"{format_version(requested_from)}; no step covers "
            f"{format_version(requested_from)} -> {format_version(floor)}",
            migration=step["id"],
            range=f"{format_version(requested_from)} -> {format_version(floor)}",
            requested=f"{format_version(requested_from)} -> "
            f"{format_version(requested_to)}",
        )


def read_state(state_module, path):
    if not os.path.lexists(path):
        raise MigrationError(
            "missing-state",
            f"no state record at {path}; migrations are recorded only in the "
            "installer's per-layer state file",
        )
    try:
        document = state_module.read_existing(path)
    except state_module.StateError as exc:
        raise MigrationError(exc.code, exc.message)
    if document is None:
        raise MigrationError("missing-state", f"no state record at {path}")
    return document


def applied_ids(document):
    return list(document["migrations"])


def validate_recorded(chain, document):
    """Refuse a record this chain cannot explain.

    A gap in the record is not an error: unrecorded older steps are selected
    and applied now, which is how a partial or interrupted chain is completed.
    What is refused is an id this installer does not ship (the layer was
    written by a newer Rig) or a repeated id (the log is corrupt).
    """
    known = {step["id"] for step in chain}
    for applied in applied_ids(document):
        if applied not in known:
            raise MigrationError(
                "state-from-newer-installer",
                f"state records migration {applied}, which this installer does "
                f"not ship; the layer was written by a newer Rig",
                migration=applied,
            )
    recorded = applied_ids(document)
    if len(set(recorded)) != len(recorded):
        raise MigrationError(
            "invalid-state",
            "state migrations repeat an id: " + ", ".join(recorded),
        )


def select_steps(chain, document, requested_to):
    """Every matching-layer step at or below the target.

    The lower bound is the record, not `from`: see the module docstring. A
    step without LAYER applies to both layers; a layer-scoped step is only
    offered to the layer it declares.
    """
    recorded = set(applied_ids(document))
    layer = document.get("layer")
    return [
        step for step in chain
        if step["introduced_in"] <= requested_to
        and (step["layer"] is None or step["layer"] == layer)
    ], recorded


def step_report(step, status, reason, details=None):
    report = {
        "id": step["id"],
        "introduced_in": format_version(step["introduced_in"]),
        "status": status,
        "reason": reason,
    }
    if details:
        report["details"] = details
    return report


def decision_of(step, context, applied):
    try:
        raw = step["module"].precondition(context)
    except MigrationError:
        raise
    except Exception as exc:
        raise MigrationError(
            "precondition-failed",
            f"migration {step['id']} precondition() failed: {exc}",
            migration=step["id"],
            applied=list(applied),
        )
    if not isinstance(raw, dict) or raw.get("decision") not in DECISIONS:
        raise MigrationError(
            "invalid-migration",
            f"migration {step['id']} precondition() must return a dict with "
            f"decision in {'/'.join(DECISIONS)}",
            migration=step["id"],
            applied=list(applied),
        )
    return raw["decision"], str(raw.get("reason") or ""), raw.get("details")


def apply_step(step, context, applied):
    try:
        result = step["module"].apply(context)
    except MigrationError:
        raise
    except Exception as exc:
        raise MigrationError(
            "apply-failed",
            f"migration {step['id']} apply() failed: {exc}",
            migration=step["id"],
            applied=list(applied),
        )
    return result if isinstance(result, dict) else {}


def postcondition_ok(step, context, applied):
    try:
        raw = step["module"].postcondition(context)
    except Exception as exc:
        raise MigrationError(
            "postcondition-failed",
            f"migration {step['id']} postcondition() failed: {exc}",
            migration=step["id"],
            applied=list(applied),
        )
    if isinstance(raw, bool):
        return raw, ""
    if isinstance(raw, dict):
        return bool(raw.get("ok")), str(raw.get("reason") or "")
    raise MigrationError(
        "invalid-migration",
        f"migration {step['id']} postcondition() must return a bool or dict",
        migration=step["id"],
        applied=list(applied),
    )


def migration_state_lock_path(state_path):
    """Stable lock path for one state record, in the runtime temp dir.

    The record itself is replaced atomically, so locking it would serialize on
    a stale inode; a separate path keyed by the canonical state path stays
    stable across replacements and across processes.
    """
    canonical = os.path.realpath(os.path.abspath(state_path))
    digest = hashlib.sha256(os.fsencode(canonical)).hexdigest()[:32]
    return os.path.join(
        tempfile.gettempdir(),
        f".rig-migrations-{os.getuid()}-{digest}.lock",
    )


@contextlib.contextmanager
def state_write_lock(state_path, applied):
    """Serialize read + merge + atomic write across runner processes."""
    lock_path = migration_state_lock_path(state_path)
    flags = os.O_RDWR | os.O_CREAT
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    try:
        descriptor = os.open(lock_path, flags, 0o600)
    except OSError as exc:
        raise MigrationError(
            "lock-failed",
            f"cannot open migration lock {lock_path}: {exc}",
            applied=list(applied),
        )
    try:
        info = os.fstat(descriptor)
        if (not stat.S_ISREG(info.st_mode)
                or info.st_uid != os.getuid()
                or info.st_mode & 0o077):
            raise MigrationError(
                "lock-failed",
                f"migration lock {lock_path} must be a private regular file "
                "owned by this user",
                applied=list(applied),
            )
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX)
        except OSError as exc:
            raise MigrationError(
                "lock-failed",
                f"cannot acquire migration lock {lock_path}: {exc}",
                applied=list(applied),
            )
        try:
            yield
        finally:
            try:
                fcntl.flock(descriptor, fcntl.LOCK_UN)
            except OSError:
                pass
    finally:
        os.close(descriptor)


def merge_migration_log(current_migrations, expected, updated):
    """Unique, order-preserving union of recorded and appended migration ids.

    Ids already in `expected` keep their recorded position (application order,
    including a gap healed out of filename order). Ids appended after the loaded
    view -- concurrent extras and this step's additions -- are deduplicated and
    ordered by migration id, which is the chain's filename order, so two
    concurrent writers cannot leave a later id ahead of an earlier one or the
    same id twice.
    """
    merged = []
    seen = set()
    for item in expected:
        if item not in seen:
            seen.add(item)
            merged.append(item)
    additions = set()
    for item in (list(current_migrations[len(expected):])
                 + list(updated[len(expected):])):
        if item not in seen:
            additions.add(item)
    merged.extend(sorted(additions))
    return merged


def write_migrations(state_module, state_path, document, expected, updated, applied):
    """Append through rig-state.py's canonical atomic writer.

    The helper's file lock covers the whole read-merge-write transaction, so
    concurrent runner processes serialize here even outside the installer's
    shell writer lock. Re-read first: any non-`migrations` field must match
    the loaded view or the run is refused. A concurrent append to `migrations`
    (current = expected + extra ids) is merged as a unique, order-preserving
    log: already-recorded ids keep their position, new ids are ordered by the
    chain's filename order, and an id already present is never appended again,
    so two concurrent writers of the same step collapse to one id. Returns the
    migrations list written so the caller's in-memory document matches the
    record for the next step.
    """
    with state_write_lock(state_path, applied):
        try:
            current = state_module.read_existing(state_path)
        except state_module.StateError as exc:
            # A writer left malformed or unreadable state behind. The ids this
            # run already recorded stay recorded, so report them with the
            # refusal.
            raise MigrationError(
                "invalid-state",
                f"cannot re-read the state record before appending: "
                f"{exc.message}",
                cause=exc.code,
                applied=list(applied),
            )
        if current is None:
            raise MigrationError(
                "missing-state",
                f"state record vanished: {state_path}",
                applied=list(applied),
            )
        comparison = dict(current)
        comparison["migrations"] = expected
        if comparison != document:
            raise MigrationError(
                "state-changed",
                f"state record changed during the run: {state_path}",
                applied=list(applied),
            )
        current_migrations = current["migrations"]
        if len(current_migrations) < len(expected) or \
                current_migrations[:len(expected)] != expected:
            raise MigrationError(
                "state-changed",
                f"state record changed during the run: {state_path}",
                applied=list(applied),
            )
        merged = merge_migration_log(current_migrations, expected, updated)
        write_document(state_module, state_path, current, merged, applied)
        return merged


def write_document(state_module, state_path, document, migrations, applied):
    updated = dict(document)
    updated["migrations"] = list(migrations)
    try:
        state_module.atomic_write(state_path, state_module.canonical_bytes(updated))
    except state_module.StateError as exc:
        raise MigrationError(
            exc.code, exc.message, applied=list(applied)
        )


def prepare(args):
    """Shared setup: load the chain and state, resolve and validate the range."""
    state_module = load_state_module()
    chain = load_chain(args.migrations_dir)
    document = read_state(state_module, args.state)
    requested_to = parse_version(args.to or _version_file(args.repo_root), "--to")
    requested_from = parse_version(
        args.migrating_from or document["installer_version"], "--from"
    )
    if requested_to < requested_from:
        raise MigrationError(
            "invalid-range",
            f"--to {format_version(requested_to)} is older than --from "
            f"{format_version(requested_from)}",
            range=f"{format_version(requested_from)} -> "
            f"{format_version(requested_to)}",
        )
    validate_recorded(chain, document)
    selected, recorded = select_steps(chain, document, requested_to)
    check_floors(selected, recorded, requested_from, requested_to)
    setup = {
        "state_module": state_module,
        "chain": chain,
        "document": document,
        "from": requested_from,
        "to": requested_to,
        "root": args.root or os.path.dirname(os.path.abspath(args.state)),
        "selected": selected,
        "recorded": recorded,
    }
    return setup


def context_for(args, setup, step, dry_run):
    return {
        "root": setup["root"],
        "state_path": args.state,
        "state": setup["document"],
        "from_version": format_version(setup["from"]),
        "to_version": format_version(setup["to"]),
        "migration_id": step["id"],
        "repo_root": args.repo_root,
        "dry_run": dry_run,
    }


def result_of(command, args, setup, reports, applied, dry_run):
    return {
        "ok": True,
        "command": command,
        "state": os.path.abspath(args.state),
        "root": os.path.abspath(setup["root"]),
        "from": format_version(setup["from"]),
        "to": format_version(setup["to"]),
        "chain": [step["id"] for step in setup["chain"]],
        "applied": applied,
        "steps": reports,
        "dry_run": dry_run,
    }


def recorded_details(step, context):
    """Return a recorded step's current precondition details, read-only.

    `apply()` and `postcondition()` never run for an id the state already
    records, so a replay has no path to repair a stale manifest baseline with.
    `precondition()` is the read-only half of the contract; asking it again is
    how the caller learns which file the step considers current. A failure here
    is not a refusal: the repair is optional and the replay is still a no-op.
    """
    try:
        raw = step["module"].precondition(context)
    except Exception:
        return None
    if not isinstance(raw, dict):
        return None
    details = raw.get("details")
    return details if isinstance(details, dict) else None


def run_apply(args):
    setup = prepare(args)
    state_module = setup["state_module"]
    document = setup["document"]
    reports = []
    applied_now = []
    for step in setup["selected"]:
        if step["id"] in setup["recorded"]:
            details = recorded_details(
                step, context_for(args, setup, step, True)
            )
            reports.append(
                step_report(
                    step, "already-applied", "recorded in the state file", details
                )
            )
            continue
        context = context_for(args, setup, step, bool(args.dry_run))
        decision, reason, details = decision_of(step, context, applied_now)
        if decision == "mismatch":
            raise MigrationError(
                "precondition-mismatch",
                f"migration {step['id']} refuses this layer: {reason}",
                migration=step["id"],
                reason=reason,
                requested=f"{format_version(setup['from'])} -> "
                f"{format_version(setup['to'])}",
                applied=applied_now,
            )
        if decision == "skip":
            if args.dry_run:
                reports.append(step_report(step, "would-record", reason, details))
                continue
            updated = list(document["migrations"]) + [step["id"]]
            document["migrations"] = write_migrations(
                state_module,
                args.state,
                document,
                list(document["migrations"]),
                updated,
                applied_now,
            )
            applied_now.append(step["id"])
            reports.append(step_report(step, "skipped", reason, details))
            continue

        if args.dry_run:
            reports.append(step_report(step, "would-apply", reason, details))
            continue

        result = apply_step(step, context, applied_now)
        ok, post_reason = postcondition_ok(step, context, applied_now)
        if not ok:
            raise MigrationError(
                "postcondition-failed",
                f"migration {step['id']} applied but its postcondition did not "
                f"hold: {post_reason or 'no reason given'}",
                migration=step["id"],
                reason=post_reason,
                applied=applied_now,
            )
        updated = list(document["migrations"]) + [step["id"]]
        document["migrations"] = write_migrations(
            state_module,
            args.state,
            document,
            list(document["migrations"]),
            updated,
            applied_now,
        )
        applied_now.append(step["id"])
        reports.append(
            step_report(
                step,
                "applied",
                str(result.get("reason") or reason),
                result.get("details") or details,
            )
        )

    return result_of("apply", args, setup, reports, applied_now, bool(args.dry_run))


def run_plan(args):
    setup = prepare(args)
    reports = []
    for step in setup["selected"]:
        if step["id"] in setup["recorded"]:
            reports.append(
                step_report(step, "already-applied", "recorded in the state file")
            )
            continue
        decision, reason, details = decision_of(
            step, context_for(args, setup, step, True), []
        )
        reports.append(step_report(step, decision, reason, details))
    return result_of("plan", args, setup, reports, [], True)


def run_list(args):
    chain = load_chain(args.migrations_dir)
    floor = floor_of(chain)
    return {
        "ok": True,
        "command": "list",
        "floor": format_version(floor) if floor else None,
        "migrations": [
            {
                "id": step["id"],
                "introduced_in": format_version(step["introduced_in"]),
                "floor": (
                    format_version(step["floor"]) if step["floor"] else None
                ),
            }
            for step in chain
        ],
    }


def _version_file(repo_root):
    path = os.path.join(repo_root, "VERSION")
    try:
        with open(path, "r", encoding="utf-8") as handle:
            value = handle.read().strip()
    except OSError as exc:
        raise MigrationError(
            "invalid-arguments",
            f"cannot read {path}: {exc}; pass --to explicitly",
        )
    parse_version(value, "--to")
    return value


def render_text(result):
    if result["command"] == "list":
        lines = [f"chain floor: {result['floor'] or 'unbounded'}"]
        for step in result["migrations"]:
            lines.append(
                f"{step['id']}  introduced-in {step['introduced_in']}"
                + (f"  floor {step['floor']}" if step["floor"] else "")
            )
        return "\n".join(lines) + "\n"
    lines = [
        f"{result['command']}: {result['from']} -> {result['to']} "
        f"(state {result['state']})"
    ]
    for step in result["steps"]:
        detail = f" — {step['reason']}" if step.get("reason") else ""
        lines.append(f"  {step['status']:16} {step['id']}{detail}")
    if not result["steps"]:
        lines.append("  no steps required")
    return "\n".join(lines) + "\n"


def _add_shared_options(parser):
    """Allow the shared flags before or after the subcommand.

    SUPPRESS on the subparser copies is load-bearing: argparse writes every
    subparser default into the same namespace, so a plain default would clobber
    a value given before the subcommand.
    """
    parser.add_argument(
        "--migrations-dir",
        default=argparse.SUPPRESS,
        help="directory holding NNNN-kebab-id.py migrations",
    )
    parser.add_argument(
        "--repo-root",
        default=argparse.SUPPRESS,
        help="installer checkout root; supplies VERSION and templates/",
    )
    parser.add_argument(
        "--json", action="store_true", default=argparse.SUPPRESS,
        help="machine-readable output",
    )


def build_parser():
    parser = JsonArgumentParser(
        prog="migrations.py",
        description="Apply ordered, idempotent upgrade migrations.",
        allow_abbrev=False,
    )
    _add_shared_options(parser)
    subparsers = parser.add_subparsers(dest="command", required=True)

    listing = subparsers.add_parser("list", allow_abbrev=False)
    _add_shared_options(listing)
    listing.set_defaults(handler=run_list)

    for name, handler in (("plan", run_plan), ("apply", run_apply)):
        sub = subparsers.add_parser(name, allow_abbrev=False)
        _add_shared_options(sub)
        sub.add_argument("--state", required=True,
                         help="the #924 state record for this layer")
        sub.add_argument("--root", default=None,
                         help="layer root the migrations operate on "
                              "(default: the state file's directory)")
        sub.add_argument("--from", dest="migrating_from", default=None,
                         help="installed version for step FLOOR checks and the "
                              "reported range; it does not filter steps "
                              "(default: state installer_version)")
        sub.add_argument("--to", default=None,
                         help="target version (default: the checkout's VERSION)")
        if name == "apply":
            sub.add_argument("--dry-run", action="store_true",
                             help="report decisions without writing")
        sub.set_defaults(handler=handler)
    return parser


def main(argv):
    try:
        parser = build_parser()
        args = parser.parse_args(argv)
        # Suppressed defaults keep the flags usable on either side of the
        # subcommand; restore the real defaults here.
        for attribute, value in (
            ("migrations_dir", DEFAULT_MIGRATIONS_DIR),
            ("repo_root", os.path.dirname(SCRIPT_DIR)),
            ("json", False),
        ):
            if not hasattr(args, attribute):
                setattr(args, attribute, value)
        result = args.handler(args)
    except MigrationError as exc:
        error = {"ok": False, "error": {"code": exc.code, "message": exc.message}}
        error["error"].update(exc.details)
        sys.stderr.write(canonical_json(error) + "\n")
        return 2
    if args.json:
        sys.stdout.write(canonical_json(result) + "\n")
    else:
        sys.stdout.write(render_text(result))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

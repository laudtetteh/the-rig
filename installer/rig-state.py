#!/usr/bin/env python3
"""Write the authoritative per-layer Rig install state record (issue #924).

One state file describes one layer of an installed Rig:

  project layer   <rig_dir>/.rig-state.json
  global layer    <provider root>/.rig-state.json

The project `<rig_dir>` is the directory that also holds `install-targets.json`
(`<target>/.rig` for repo/local tracking, the external directory for
external/stealth tracking). A global layer is split by provider because each
provider's files, `.rig-global-manifest`, and manifest sidecar live under a
different root; the two roots in this installer are `$CLAUDE_CONFIG_ROOT`
(usually `~/.claude`) and `$CODEX_GLOBAL_ROOT` (usually `~/.agents`, or
`$CODEX_HOME` when that override is set). Each global file therefore records
exactly the one provider it describes; the operator's combined global
selection stays authoritative in `install-targets.json`, which this module
never reads or rewrites.

Schema v1 is exactly these eight keys:

  schema_version       1
  installer_version    the VERSION that completed the run
  layer                "project" or "global"
  tracking             project tracking mode, or null for a global layer
  providers            sorted subset of claude/codex/opencode
  placeholders         template tokens actually rendered (e.g. BASE_BRANCH)
  last_successful_run  UTC timestamp of the last run that changed any other
                       field; a run that changes nothing else preserves it
  migrations           applied migration ids, `[]` until issue #925 lands

The manifest remains the authority for per-file provenance; this record
deliberately does not copy per-file hashes.

A1 scope: these files carry layer facts only. They do not supersede
`install-targets.json`, which remains authoritative for the combined
layer/provider selection, and they do not supersede the `.rig-manifest`
sidecar, which remains authoritative for per-file provenance. Consumers must
not treat the three views as interchangeable until A2 nominates one authority.

Canonical output: keys sorted, separators `,` and `:`, ASCII escaping, one
trailing newline. Writes are atomic (same-directory temp file, fsync, rename)
and create the file with mode 0600. A write whose canonical bytes match the
current file is skipped, so repeating identical input is a true no-op.

`last_successful_run` is deliberately not a per-run heartbeat. When the only
difference between the incoming and existing record is that timestamp, the
existing value is preserved, so a no-op upgrade leaves the file byte-identical
and the idempotence contract holds. Any other changed field (installer version,
providers, tracking, placeholders) refreshes it.

Failure is closed: an unsupported schema, malformed existing state, a
non-regular destination, or invalid arguments writes nothing and exits
nonzero with a single structured JSON error on stderr.
"""

import argparse
import json
import os
import re
import sys
import tempfile
from datetime import datetime, timezone

SCHEMA_VERSION = 1
STATE_FILENAME = ".rig-state.json"
LAYERS = ("project", "global")
PROVIDER_ORDER = ("claude", "codex", "opencode")
TRACKING_MODES = ("repo", "exclude", "external", "stealth")
STATE_KEYS = frozenset(
    (
        "schema_version",
        "installer_version",
        "layer",
        "tracking",
        "providers",
        "placeholders",
        "last_successful_run",
        "migrations",
    )
)
TIMESTAMP_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
PLACEHOLDER_KEY_RE = re.compile(r"^[A-Z][A-Z0-9_]*$")


class StateError(Exception):
    """A refused write. `code` is a stable machine-readable reason."""

    def __init__(self, code, message, path=None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.path = path


class JsonArgumentParser(argparse.ArgumentParser):
    """Emit structured JSON for usage errors instead of a usage paragraph."""

    def error(self, message):
        raise StateError("invalid-arguments", message)


def canonical_bytes(document):
    """Return the one canonical serialization of a state document."""
    text = json.dumps(
        document,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=True,
    )
    return (text + "\n").encode("utf-8")


def utc_now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _require(condition, code, message, path):
    if not condition:
        raise StateError(code, message, path)


def validate_providers(values, layer, path):
    _require(isinstance(values, list) and values, "invalid-providers",
             "providers must be a non-empty list", path)
    _require(all(isinstance(value, str) for value in values), "invalid-providers",
             "providers must contain strings", path)
    _require(len(values) == len(set(values)), "invalid-providers",
             "providers must not repeat", path)
    unknown = sorted(set(values) - set(PROVIDER_ORDER), key=repr)
    _require(not unknown, "invalid-providers",
             "unknown provider(s): "
             + ", ".join(repr(value) for value in unknown), path)
    if layer == "global":
        _require(len(values) == 1, "invalid-providers",
                 "a global state file describes exactly one provider", path)
    return [provider for provider in PROVIDER_ORDER if provider in values]


def validate_existing(document, path):
    """Strictly validate an existing schema-v1 record.

    Strictness is intentional: this writer rewrites the complete document, so
    accepting a shape it does not understand would silently discard fields.
    Any future shape must bump `schema_version` and be handled explicitly.
    """
    _require(isinstance(document, dict), "malformed-state",
             "state must be a JSON object", path)
    schema = document.get("schema_version")
    _require(type(schema) is int, "malformed-state",
             "schema_version must be an integer", path)
    _require(schema == SCHEMA_VERSION, "unsupported-schema",
             "unsupported state schema_version %r (supported: %d)"
             % (schema, SCHEMA_VERSION), path)
    keys = set(document)
    missing = sorted(STATE_KEYS - keys)
    unknown = sorted(keys - STATE_KEYS)
    _require(not missing, "malformed-state",
             "state is missing key(s): " + ", ".join(missing), path)
    _require(not unknown, "malformed-state",
             "state has unknown key(s): " + ", ".join(unknown), path)
    _require(isinstance(document["installer_version"], str)
             and document["installer_version"], "malformed-state",
             "installer_version must be a non-empty string", path)
    _require(document["layer"] in LAYERS, "malformed-state",
             "layer must be one of: " + ", ".join(LAYERS), path)
    tracking = document["tracking"]
    _require(tracking is None or tracking in TRACKING_MODES, "malformed-state",
             "tracking must be null or one of: " + ", ".join(TRACKING_MODES),
             path)
    validate_providers(document["providers"], document["layer"], path)
    placeholders = document["placeholders"]
    _require(isinstance(placeholders, dict), "malformed-state",
             "placeholders must be an object", path)
    for key, value in placeholders.items():
        _require(isinstance(key, str) and PLACEHOLDER_KEY_RE.match(key),
                 "malformed-state", "invalid placeholder key %r" % (key,), path)
        _require(isinstance(value, str), "malformed-state",
                 "placeholder %r must be a string" % (key,), path)
    _require(isinstance(document["last_successful_run"], str)
             and TIMESTAMP_RE.match(document["last_successful_run"]),
             "malformed-state",
             "last_successful_run must be a UTC timestamp (YYYY-MM-DDTHH:MM:SSZ)",
             path)
    _require(isinstance(document["migrations"], list), "malformed-state",
             "migrations must be a list", path)
    _require(all(isinstance(item, str) for item in document["migrations"]),
             "malformed-state", "migrations must contain strings", path)
    return document


def read_existing(path):
    """Return the validated existing document, or None when absent."""
    if os.path.islink(path):
        raise StateError("destination-symlink",
                         "state path is a symlink; refusing to replace it", path)
    if not os.path.lexists(path):
        return None
    if not os.path.isfile(path):
        raise StateError("destination-not-regular",
                         "state path exists and is not a regular file", path)
    try:
        with open(path, "r", encoding="utf-8") as handle:
            document = json.load(handle)
    except (OSError, UnicodeError) as exc:
        raise StateError("unreadable-state",
                         "cannot read existing state: %s" % (exc,), path)
    except ValueError as exc:
        raise StateError("malformed-state",
                         "existing state is not valid JSON: %s" % (exc,), path)
    return validate_existing(document, path)


def atomic_write(path, payload):
    """Write bytes atomically with mode 0600, never leaving a partial file."""
    # A symlinked directory root is legitimate (dotfile-managed ~/.claude, an
    # exported $CODEX_HOME). Resolve it so the temp file and the rename target
    # live on the same filesystem; only the state file itself must not be a
    # symlink (checked by read_existing()).
    directory = os.path.realpath(
        os.path.dirname(os.path.abspath(path)) or "."
    )
    try:
        os.makedirs(directory, exist_ok=True)
    except OSError as exc:
        raise StateError("unwritable-directory",
                         "cannot create state directory: %s" % (exc,), path)
    descriptor = None
    temporary = None
    try:
        descriptor, temporary = tempfile.mkstemp(
            prefix=STATE_FILENAME + ".", dir=directory
        )
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "wb") as handle:
            descriptor = None
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
        temporary = None
        try:
            directory_fd = os.open(directory, os.O_RDONLY)
        except OSError:
            directory_fd = None
        if directory_fd is not None:
            try:
                os.fsync(directory_fd)
            except OSError:
                # The rename already made the new bytes visible. A directory
                # fsync failure affects crash durability only, so it must not
                # report the write as refused after it has happened.
                pass
            finally:
                os.close(directory_fd)
    except OSError as exc:
        raise StateError("write-failed", "cannot write state: %s" % (exc,), path)
    finally:
        if descriptor is not None:
            os.close(descriptor)
        if temporary is not None:
            try:
                os.unlink(temporary)
            except OSError:
                pass


def parse_placeholders(values, path=None):
    placeholders = {}
    for item in values or []:
        key, separator, value = item.partition("=")
        if not separator:
            raise StateError("invalid-placeholder",
                             "placeholder must be KEY=VALUE: %r" % (item,), path)
        if not PLACEHOLDER_KEY_RE.match(key):
            raise StateError("invalid-placeholder",
                             "invalid placeholder key: %r" % (key,), path)
        if not value:
            raise StateError("invalid-placeholder",
                             "placeholder %r has an empty value" % (key,), path)
        if key in placeholders:
            raise StateError("invalid-placeholder",
                             "placeholder %r given more than once" % (key,), path)
        placeholders[key] = value
    return placeholders


def build_document(args):
    layer = args.layer
    tracking = args.tracking if args.tracking else None
    if layer == "project":
        _require(tracking in TRACKING_MODES, "invalid-tracking",
                 "project layer requires --tracking (%s)"
                 % ", ".join(TRACKING_MODES), args.path)
    else:
        _require(tracking is None, "invalid-tracking",
                 "a global state file has no project tracking mode", args.path)
    providers = validate_providers(
        args.providers.split(","), layer, args.path
    )
    completed_at = args.completed_at or utc_now()
    _require(TIMESTAMP_RE.match(completed_at), "invalid-timestamp",
             "--completed-at must be YYYY-MM-DDTHH:MM:SSZ", args.path)
    _require(isinstance(args.installer_version, str) and args.installer_version,
             "invalid-installer-version",
             "--installer-version must be a non-empty string", args.path)
    return {
        "schema_version": SCHEMA_VERSION,
        "installer_version": args.installer_version,
        "layer": layer,
        "tracking": tracking,
        "providers": providers,
        "placeholders": parse_placeholders(args.placeholder, args.path),
        "last_successful_run": completed_at,
        "migrations": [],
    }


def same_record_except_run(existing, document):
    """True when every field except the run timestamp already matches."""
    return all(
        existing[key] == document[key]
        for key in STATE_KEYS
        if key != "last_successful_run"
    )


def write_command(args):
    existing = read_existing(args.path)
    document = build_document(args)
    if existing is not None:
        # A state file describes exactly one layer. A layer mismatch means the
        # caller pointed at the wrong root; rewriting would silently retag a
        # record that still describes the other layer.
        if existing["layer"] != document["layer"]:
            raise StateError(
                "layer-mismatch",
                "existing state describes the %r layer, not %r"
                % (existing["layer"], document["layer"]),
                args.path,
            )
        # Preserve the applied-migrations record a future writer (#925) may
        # have added. Schema v1 currently always starts empty.
        document["migrations"] = existing["migrations"]
        # The timestamp records the last run that changed the record, not
        # every successful run. Preserving it here is what makes a no-op
        # upgrade byte-identical instead of dirtying the installed tree on
        # every run (issue #924 / test_install_idempotence.bats).
        if same_record_except_run(existing, document):
            document["last_successful_run"] = existing["last_successful_run"]
    payload = canonical_bytes(document)
    if existing is not None:
        try:
            with open(args.path, "rb") as handle:
                if handle.read() == payload:
                    return 0
        except OSError as exc:
            raise StateError("unreadable-state",
                             "cannot read existing state: %s" % (exc,), args.path)
    atomic_write(args.path, payload)
    return 0


def build_parser():
    parser = JsonArgumentParser(
        prog="rig-state.py",
        description="Write the authoritative per-layer Rig install state.",
        allow_abbrev=False,
    )
    subparsers = parser.add_subparsers(dest="command", required=True)
    write = subparsers.add_parser(
        "write",
        help="atomically write one layer's state record",
        allow_abbrev=False,
    )
    write.add_argument("--path", required=True,
                       help="state file path, normally <layer root>/.rig-state.json")
    write.add_argument("--layer", required=True, choices=LAYERS)
    write.add_argument("--providers", required=True,
                       help="comma-separated claude/codex/opencode")
    write.add_argument("--tracking", default="",
                       help="project tracking mode; omitted for global")
    write.add_argument("--installer-version", required=True)
    write.add_argument("--placeholder", action="append", default=[],
                       metavar="KEY=VALUE",
                       help="template token rendered by this run; repeatable")
    write.add_argument("--completed-at", default=None,
                       help="deterministic UTC timestamp for tests/replays")
    write.set_defaults(handler=write_command)
    return parser


def main(argv):
    try:
        parser = build_parser()
        args = parser.parse_args(argv)
        return args.handler(args)
    except StateError as exc:
        error = {
            "ok": False,
            "error": {
                "code": exc.code,
                "message": exc.message,
            },
        }
        if exc.path:
            error["error"]["path"] = exc.path
        sys.stderr.write(canonical_bytes(error).decode("utf-8"))
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

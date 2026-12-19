#!/usr/bin/env python3
"""Adopt the #835 pre-split global-brain migration as an idempotent step.

The #819 split shipped a smaller always-on core plus on-demand `rig-rules/`
files. Fresh installs got it; upgrades kept the pre-split core because the
global `CLAUDE.md` is structurally user-owned and the upgrade preserves it.
#835 fixed that in `install.sh` with a content-hash rule; this step is the same
rule in the #925 chain, so the sequence is replayable and recorded rather than
a special case inside the copy loop.

Decisions for one layer root:

  no CLAUDE.md              skip   this layer never had a global brain
  known pre-split hash      apply  replace with the shipped split core, because
                                   the bytes prove the file is an unmodified
                                   shipped template, not user content
  already the split core    skip   replay is a no-op
  anything else             apply  keep the file, write the split core beside
                                   it as CLAUDE.md.rig-new for a manual merge

A symlinked or non-regular `CLAUDE.md` is a skip, matching #835: that function
bails out and lets the copy loop classify the destination as a conflict. The
chain must not halt on a shape it cannot write through.

Wiring: this step writes atomically in place and opens no backup/journal
entry itself, because `install.sh` still owns the upgrade transaction. For a
rewrite, the step's precondition names the existing brain path so `install.sh`
can call `backup_file()` before apply and record that backup in the upgrade
report; global rollback needs those pre-migration bytes. For an overwritten
`.rig-new` sidecar the installer passes every backup base/dir pair it used,
so verification works even when sidecars span more than one storage root.
`install.sh` does the manifest half after the step runs: it writes
`write_manifest_entry` with the post-step hash under the layer-root rel, so the
next upgrade does not treat the migrated brain as customized, and a re-run
repairs a baseline left stale by a crash between the atomic replace and that
write. There is no content backup inside the step itself: the atomic replace
never leaves a partial file, and the installer owns the rollback copy.
"""

import hashlib
import json
import os
import tempfile

ID = "0001-pre-split-global-brain"
# The split shipped in v1.33.0. Every installed version after it already has
# the new shape, so the step is only selected for `(installer_version, 1.33.0]`
# requests from a tree at or above FLOOR.
INTRODUCED_IN = "1.33.0"
# The hashes below are the complete set of distinct upstream global-brain
# templates shipped between v1.16.0 and v1.32.1, the last pre-split release.
FLOOR = "1.16.0"
# The global brain only. A project root also has a user-owned CLAUDE.md, and
# this step would write the global core beside it as a `.rig-new` sidecar.
LAYER = "global"

BRAIN = "CLAUDE.md"
SIDECAR_SUFFIX = ".rig-new"
PRE_SPLIT_HASHES = (
    "f427b05b86f837b91fe8d963b89c4a10c247acad221c7084c10c7c6ef2aa618b",
    "64548c2c0d30ee7b6ecb870da5494e01d3780a08e0a05d9c07cf16f4d75b2cba",
    "c3e47f7723575299a6204ce5deb5174b3441138a08b0cc398bd73aaf8b6e2f02",
    "2d578878dca84094348afa7a911e3934a4ae477d26b201925d6bd7562c52d463",
)


def _sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _template_path(context):
    return os.path.join(
        context["repo_root"], "templates", "global", BRAIN
    )


def _template_hash(context):
    return _sha256_file(_template_path(context))


def _decision(decision, reason, **details):
    result = {"decision": decision, "reason": reason}
    if details:
        result["details"] = details
    return result


def precondition(context):
    root = context["root"]
    path = os.path.join(root, BRAIN)
    sidecar = path + SIDECAR_SUFFIX

    if os.path.islink(path):
        return _decision(
            "skip",
            "the global brain is a symlink; leaving the copy path to report it",
            path=path,
        )
    if not os.path.lexists(path):
        return _decision("skip", "no global brain at this layer")
    if not os.path.isfile(path):
        return _decision(
            "skip", "the global brain is not a regular file; leaving it alone",
            path=path,
        )
    if not os.path.isfile(_template_path(context)):
        return _decision(
            "mismatch",
            "the installer ships no global template to migrate to",
            template=_template_path(context),
        )

    installed = _sha256_file(path)
    template = _template_hash(context)
    if installed == template:
        # `path` lets a replay repair a stale manifest baseline: this file is
        # the shipped core, so the manifest row must name it and hold this hash.
        return _decision("skip", "already the split core", path=path)
    if installed in PRE_SPLIT_HASHES:
        return _decision(
            "apply", "installed brain is a known unmodified pre-split template",
            path=path,
        )
    if os.path.isfile(sidecar) and _sha256_file(sidecar) == template:
        return _decision(
            "skip",
            "the split core is already written beside it",
            path=path,
            sidecar=sidecar,
        )
    return _decision(
        "apply",
        "brain is customized or not a known shipped template; keeping it",
        path=path,
        sidecar=sidecar,
    )


def _atomic_replace(path, payload, mode):
    directory = os.path.dirname(os.path.abspath(path)) or "."
    descriptor, temporary = tempfile.mkstemp(prefix=BRAIN + ".", dir=directory)
    try:
        os.fchmod(descriptor, mode)
        with os.fdopen(descriptor, "wb") as handle:
            descriptor = None
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
        temporary = None
    finally:
        if descriptor is not None:
            os.close(descriptor)
        if temporary is not None:
            try:
                os.unlink(temporary)
            except OSError:
                pass


def _backup_pairs():
    raw = os.environ.get("RIG_MIGRATION_BACKUP_PAIRS", "")
    pairs = []
    if raw:
        try:
            decoded = json.loads(raw)
        except ValueError:
            decoded = None
        if isinstance(decoded, list):
            for item in decoded:
                if not isinstance(item, dict):
                    continue
                base = item.get("base")
                directory = item.get("dir")
                if (isinstance(base, str) and base
                        and isinstance(directory, str) and directory):
                    pairs.append((base, directory))
    if not pairs:
        base = os.environ.get("RIG_MIGRATION_BACKUP_BASE", "")
        directory = os.environ.get("RIG_MIGRATION_BACKUP_DIR", "")
        if base and directory:
            pairs.append((base, directory))
    return pairs


def apply(context):
    root = context["root"]
    path = os.path.join(root, BRAIN)
    sidecar = path + SIDECAR_SUFFIX
    with open(_template_path(context), "rb") as handle:
        core = handle.read()

    installed = _sha256_file(path)
    if installed in PRE_SPLIT_HASHES:
        mode = os.stat(path).st_mode & 0o777
        _atomic_replace(path, core, mode)
        return {
            "action": "migrated",
            "reason": "replaced the unmodified pre-split core with the split core",
            "details": {"path": path, "previous_sha256": installed},
        }

    core_hash = hashlib.sha256(core).hexdigest()
    sidecar_is_current = (
        os.path.isfile(sidecar) and _sha256_file(sidecar) == core_hash
    )
    if not sidecar_is_current:
        if os.path.lexists(sidecar):
            # Never replace a user's existing .rig-new without proof that its
            # exact bytes are already preserved in the installer backup. The
            # installer performs the lstat + backup_file() before apply and
            # passes the backup location here; a standalone caller without it
            # refuses instead of destroying the file.
            backup_pairs = _backup_pairs()
            if (not backup_pairs
                    or os.path.islink(sidecar)
                    or not os.path.isfile(sidecar)):
                raise RuntimeError(
                    "refusing to overwrite an existing .rig-new sidecar without a verified backup"
                )
            current_hash = _sha256_file(sidecar)
            preserved = False
            for backup_base, backup_dir in backup_pairs:
                for base_candidate in {backup_base, os.path.realpath(backup_base)}:
                    for path_candidate in {sidecar, os.path.realpath(sidecar)}:
                        rel = os.path.relpath(path_candidate, base_candidate)
                        if (rel == os.curdir or rel == os.pardir
                                or rel.startswith(os.pardir + os.sep)
                                or os.path.isabs(rel)):
                            continue
                        candidate = os.path.join(backup_dir, rel)
                        if (os.path.isfile(candidate)
                                and not os.path.islink(candidate)
                                and _sha256_file(candidate) == current_hash):
                            preserved = True
                            break
                    if preserved:
                        break
                if preserved:
                    break
            if not preserved:
                raise RuntimeError(
                    "refusing to overwrite an existing .rig-new sidecar: "
                    "its bytes are not preserved in the backup"
                )
        mode = os.stat(path).st_mode & 0o777
        _atomic_replace(sidecar, core, mode)
    return {
        "action": "preserved",
        "reason": "kept the customized brain and wrote the split core beside it",
        "details": {
            "path": path,
            "sidecar": sidecar,
            "merge": f'diff -u "{path}" "{sidecar}"',
        },
    }


def postcondition(context):
    root = context["root"]
    path = os.path.join(root, BRAIN)
    if not os.path.isfile(path):
        return {"ok": False, "reason": "the global brain is missing after the step"}
    template = _template_hash(context)
    sidecar = path + SIDECAR_SUFFIX
    if _sha256_file(path) == template:
        return True
    if os.path.isfile(sidecar) and _sha256_file(sidecar) == template:
        return True
    return {
        "ok": False,
        "reason": "neither the brain nor its .rig-new sidecar is the split core",
    }

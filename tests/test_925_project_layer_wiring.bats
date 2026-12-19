#!/usr/bin/env bats
#
# tests/test_925_project_layer_wiring.bats -- issue #925, project-layer wiring.
#
# The migration runner is wired for the project layer with the same ordering
# and refusal semantics as the global layers, but the chain is layer-scoped:
# the only shipped step migrates the global brain and must never touch a
# project brain. These tests pin:
#
#   * a project-layer run with the shipped chain selects nothing and is
#     byte-identical (no global-brain step, no sidecar, no state rewrite);
#   * a project-layer step (declared LAYER = "project") runs before the copy
#     loop, records its id in state, and writes its manifest + baseline rows;
#   * a converged no-step project upgrade leaves the layer byte-identical;
#   * a refused project step aborts before the copy loop and leaves the layer
#     untouched.
#
# Run with:
#
#   bats tests/test_925_project_layer_wiring.bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  RUNNER="$REPO_ROOT/installer/migrations.py"
  MIGRATIONS_DIR="$REPO_ROOT/installer/migrations"
  OLD_BRAIN="$REPO_ROOT/tests/fixtures/global-brain-v1.32.1.md"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  TEST_CLAUDE="$TEST_HOME/.claude"
  TEST_CODEX="$TEST_HOME/.agents"
  TEST_EXTERNAL="$TEST_ROOT/external-rig"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
}

teardown() { rm -rf "$TEST_ROOT"; }

seed_state() { # PATH LAYER PROVIDERS TRACKING VERSION
  local path="$1" layer="$2" providers="$3" tracking="$4" version="$5"
  mkdir -p "$(dirname "$path")"
  python3 - "$path" "$layer" "$providers" "$tracking" "$version" <<'PY'
import json
import os
import sys

path, layer, providers, tracking, version = sys.argv[1:6]
document = {
    "schema_version": 1,
    "installer_version": version,
    "layer": layer,
    "tracking": None if tracking == "-" else tracking,
    "providers": providers.split(","),
    "placeholders": {
        "BASE_BRANCH": "main",
        "RIG_DIR": os.path.dirname(path),
    },
    "last_successful_run": "2026-12-10T00:00:00Z",
    "migrations": [],
}
with open(path, "w", encoding="utf-8") as handle:
    handle.write(json.dumps(document, sort_keys=True, separators=(",", ":"),
                            ensure_ascii=True) + "\n")
PY
}

run_project_install() { # INSTALLER STRATEGY
  run env HOME="$TEST_HOME" CLAUDE_CONFIG_DIR="$TEST_CLAUDE" \
    CODEX_HOME="$TEST_CODEX" _RIG_DRIFT_DIR="$TEST_PROJECT" \
    bash "$1" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --project-name Test --tracking repo \
    --strategy "$2" --non-interactive < /dev/null
}

degrade_project() { # VERSION
  env RIG_PROJECT="$TEST_PROJECT" RIG_VERSION="$1" python3 - <<'PY'
import json
import os

project = os.environ["RIG_PROJECT"]
version = os.environ["RIG_VERSION"]
state_path = os.path.join(project, ".rig", ".rig-state.json")
with open(state_path, encoding="utf-8") as handle:
    document = json.load(handle)
document["installer_version"] = version
with open(state_path, "w", encoding="utf-8") as handle:
    handle.write(json.dumps(document, sort_keys=True,
                            separators=(",", ":")) + "\n")
with open(os.path.join(project, ".rig", "VERSION"), "w",
          encoding="utf-8") as handle:
    handle.write(version + "\n")
PY
}

make_project_source() { # DIR
  local source="$1"
  mkdir -p "$source"
  cp "$INSTALLER" "$source/install.sh"
  cp "$REPO_ROOT/VERSION" "$source/VERSION"
  cp "$REPO_ROOT/CHANGELOG.md" "$source/CHANGELOG.md"
  cp -R "$REPO_ROOT/installer" "$source/installer"
  cp -R "$REPO_ROOT/templates" "$source/templates"
  find "$source" -name '__pycache__' -type d -prune -exec rm -rf {} +
}

seed_project_step() { # SOURCE MODE(apply|mismatch)
  local source="$1" mode="$2" version
  version="$(cat "$source/VERSION")"
  cat > "$source/installer/migrations/0002-seeded-project-step.py" <<EOF
import hashlib
import os

ID = "0002-seeded-project-step"
INTRODUCED_IN = "$version"
FLOOR = "1.16.0"
LAYER = "project"


def _path(context):
    return os.path.join(context["root"], "SEEDED_MIGRATION.md")


def _digest(path):
    with open(path, "rb") as handle:
        return hashlib.sha256(handle.read()).hexdigest()


def precondition(context):
    if "$mode" == "mismatch":
        return {"decision": "mismatch", "reason": "seeded conflict"}
    path = _path(context)
    if not os.path.isfile(path):
        return {"decision": "mismatch", "reason": "seeded file missing"}
    with open(path, "r", encoding="utf-8") as handle:
        content = handle.read()
    if "migrated\n" in content:
        return {"decision": "skip", "reason": "already migrated",
                "details": {"path": path}}
    return {"decision": "apply", "reason": "seeded project step"}


def apply(context):
    path = _path(context)
    previous = _digest(path)
    with open(path, "a", encoding="utf-8") as handle:
        handle.write("migrated\n")
    return {"action": "appended", "reason": "seeded project step",
            "details": {"path": path, "previous_sha256": previous}}


def postcondition(context):
    with open(_path(context), "r", encoding="utf-8") as handle:
        return "migrated\n" in handle.read()
EOF
}

seed_external_project_step() { # SOURCE
  local source="$1" version
  version="$(cat "$source/VERSION")"
  cat > "$source/installer/migrations/0002-seeded-external-step.py" <<EOF
import hashlib
import os

ID = "0002-seeded-external-step"
INTRODUCED_IN = "1.38.0"
FLOOR = "1.16.0"
LAYER = "project"


def _path(context):
    rig_dir = context["state"]["placeholders"]["RIG_DIR"]
    return os.path.join(rig_dir, "SEEDED_RIG.md")


def _digest(path):
    with open(path, "rb") as handle:
        return hashlib.sha256(handle.read()).hexdigest()


def precondition(context):
    path = _path(context)
    if not os.path.isfile(path):
        return {"decision": "mismatch", "reason": "seeded rig file missing"}
    with open(path, "r", encoding="utf-8") as handle:
        content = handle.read()
    if "migrated\n" in content:
        return {"decision": "skip", "reason": "already migrated",
                "details": {"path": path}}
    return {"decision": "apply", "reason": "seeded external project step"}


def apply(context):
    path = _path(context)
    previous = _digest(path)
    with open(path, "a", encoding="utf-8") as handle:
        handle.write("migrated\n")
    return {"action": "appended", "reason": "seeded external project step",
            "details": {"path": path, "previous_sha256": previous}}


def postcondition(context):
    with open(_path(context), "r", encoding="utf-8") as handle:
        return "migrated\n" in handle.read()
EOF
  cat > "$source/installer/migrations/0003-seeded-external-sidecar.py" <<EOF
import os

ID = "0003-seeded-external-sidecar"
INTRODUCED_IN = "$version"
FLOOR = "1.16.0"
LAYER = "project"


def _path(context):
    rig_dir = context["state"]["placeholders"]["RIG_DIR"]
    return os.path.join(rig_dir, "SEEDED_PRESERVED.md")


def _sidecar(context):
    return _path(context) + ".rig-new"


def precondition(context):
    path = _path(context)
    sidecar = _sidecar(context)
    if not os.path.isfile(path):
        return {"decision": "mismatch", "reason": "seeded preserved file missing"}
    if os.path.isfile(sidecar):
        return {"decision": "skip", "reason": "sidecar already present",
                "details": {"path": path, "sidecar": sidecar}}
    return {"decision": "apply", "reason": "seeded external sidecar",
            "details": {"path": path, "sidecar": sidecar}}


def apply(context):
    sidecar = _sidecar(context)
    with open(sidecar, "w", encoding="utf-8") as handle:
        handle.write("sidecar\n")
    return {"action": "preserved", "reason": "seeded external sidecar",
            "details": {"path": _path(context), "sidecar": sidecar}}


def postcondition(context):
    return os.path.isfile(_sidecar(context))
EOF
}

seed_external_overwrite_step() { # SOURCE
  local source="$1" version
  version="$(cat "$source/VERSION")"
  cat > "$source/installer/migrations/0002-seeded-external-overwrite.py" <<EOF
import hashlib
import os

ID = "0002-seeded-external-overwrite"
INTRODUCED_IN = "$version"
FLOOR = "1.16.0"
LAYER = "project"


def _path(context):
    rig_dir = context["state"]["placeholders"]["RIG_DIR"]
    return os.path.join(rig_dir, "SEEDED_PRESERVED.md")


def _sidecar(context):
    return _path(context) + ".rig-new"


def _sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def precondition(context):
    path = _path(context)
    sidecar = _sidecar(context)
    if not os.path.isfile(path) or not os.path.isfile(sidecar):
        return {"decision": "mismatch", "reason": "seeded sidecar missing"}
    with open(sidecar, "r", encoding="utf-8") as handle:
        content = handle.read()
    if content == "migrated sidecar\n":
        return {"decision": "skip", "reason": "already migrated",
                "details": {"path": path, "sidecar": sidecar}}
    return {"decision": "apply", "reason": "seeded sidecar overwrite",
            "details": {"path": path, "sidecar": sidecar}}


def apply(context):
    sidecar = _sidecar(context)
    backup_base = os.environ.get("RIG_MIGRATION_BACKUP_BASE", "")
    backup_dir = os.environ.get("RIG_MIGRATION_BACKUP_DIR", "")
    if not backup_base or not backup_dir or os.path.islink(sidecar):
        raise RuntimeError(
            "refusing to overwrite an existing .rig-new sidecar without a verified backup"
        )
    current_hash = _sha256_file(sidecar)
    preserved = False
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
    if not preserved:
        raise RuntimeError(
            "backup not found at base=%r dir=%r rel=%r"
            % (backup_base, backup_dir, os.path.relpath(sidecar, backup_base))
        )
    with open(sidecar, "w", encoding="utf-8") as handle:
        handle.write("migrated sidecar\n")
    return {"action": "preserved", "reason": "seeded sidecar overwrite",
            "details": {"path": _path(context), "sidecar": sidecar}}


def postcondition(context):
    with open(_sidecar(context), "r", encoding="utf-8") as handle:
        return handle.read() == "migrated sidecar\n"
EOF
}

seed_two_base_sidecar_steps() { # SOURCE
  local source="$1"
  cat > "$source/installer/migrations/0002-seeded-external-two-sidecar.py" <<'EOF'
import hashlib
import json
import os

ID = "0002-seeded-external-two-sidecar"
INTRODUCED_IN = "1.38.0"
FLOOR = "1.16.0"
LAYER = "project"


def _path(context):
    return os.path.join(
        context["state"]["placeholders"]["RIG_DIR"], "SEEDED_TWO_EXTERNAL.md")


def _sidecar(context):
    return _path(context) + ".rig-new"


def _sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _backup_pairs():
    raw = os.environ.get("RIG_MIGRATION_BACKUP_PAIRS", "")
    pairs = []
    if raw:
        for item in json.loads(raw):
            if isinstance(item, dict):
                base = item.get("base", "")
                directory = item.get("dir", "")
                if base and directory:
                    pairs.append((base, directory))
    if not pairs:
        base = os.environ.get("RIG_MIGRATION_BACKUP_BASE", "")
        directory = os.environ.get("RIG_MIGRATION_BACKUP_DIR", "")
        if base and directory:
            pairs.append((base, directory))
    return pairs


def precondition(context):
    path = _path(context)
    sidecar = _sidecar(context)
    if not os.path.isfile(path) or not os.path.isfile(sidecar):
        return {"decision": "mismatch", "reason": "seeded two-base sidecar missing"}
    with open(sidecar, "r", encoding="utf-8") as handle:
        if handle.read() == "migrated sidecar\n":
            return {"decision": "skip", "reason": "already migrated",
                    "details": {"path": path, "sidecar": sidecar}}
    return {"decision": "apply", "reason": "seeded two-base sidecar overwrite",
            "details": {"path": path, "sidecar": sidecar}}


def apply(context):
    sidecar = _sidecar(context)
    current_hash = _sha256_file(sidecar)
    preserved = False
    for backup_base, backup_dir in _backup_pairs():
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
            "backup not found for %s in pairs=%r" % (sidecar, _backup_pairs())
        )
    with open(sidecar, "w", encoding="utf-8") as handle:
        handle.write("migrated sidecar\n")
    return {"action": "preserved", "reason": "seeded two-base sidecar overwrite",
            "details": {"path": _path(context), "sidecar": sidecar}}


def postcondition(context):
    with open(_sidecar(context), "r", encoding="utf-8") as handle:
        return handle.read() == "migrated sidecar\n"
EOF
  cat > "$source/installer/migrations/0003-seeded-target-two-sidecar.py" <<'EOF'
import hashlib
import json
import os

ID = "0003-seeded-target-two-sidecar"
INTRODUCED_IN = "1.39.0"
FLOOR = "1.16.0"
LAYER = "project"


def _path(context):
    return os.path.join(context["root"], "SEEDED_TWO_TARGET.md")


def _sidecar(context):
    return _path(context) + ".rig-new"


def _sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _backup_pairs():
    raw = os.environ.get("RIG_MIGRATION_BACKUP_PAIRS", "")
    pairs = []
    if raw:
        for item in json.loads(raw):
            if isinstance(item, dict):
                base = item.get("base", "")
                directory = item.get("dir", "")
                if base and directory:
                    pairs.append((base, directory))
    if not pairs:
        base = os.environ.get("RIG_MIGRATION_BACKUP_BASE", "")
        directory = os.environ.get("RIG_MIGRATION_BACKUP_DIR", "")
        if base and directory:
            pairs.append((base, directory))
    return pairs


def precondition(context):
    path = _path(context)
    sidecar = _sidecar(context)
    if not os.path.isfile(path) or not os.path.isfile(sidecar):
        return {"decision": "mismatch", "reason": "seeded two-base sidecar missing"}
    with open(sidecar, "r", encoding="utf-8") as handle:
        if handle.read() == "migrated sidecar\n":
            return {"decision": "skip", "reason": "already migrated",
                    "details": {"path": path, "sidecar": sidecar}}
    return {"decision": "apply", "reason": "seeded two-base sidecar overwrite",
            "details": {"path": path, "sidecar": sidecar}}


def apply(context):
    sidecar = _sidecar(context)
    current_hash = _sha256_file(sidecar)
    preserved = False
    for backup_base, backup_dir in _backup_pairs():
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
            "backup not found for %s in pairs=%r" % (sidecar, _backup_pairs())
        )
    with open(sidecar, "w", encoding="utf-8") as handle:
        handle.write("migrated sidecar\n")
    return {"action": "preserved", "reason": "seeded two-base sidecar overwrite",
            "details": {"path": _path(context), "sidecar": sidecar}}


def postcondition(context):
    with open(_sidecar(context), "r", encoding="utf-8") as handle:
        return handle.read() == "migrated sidecar\n"
EOF
}

degrade_external_project() { # VERSION
  env RIG_EXTERNAL="$TEST_EXTERNAL" RIG_VERSION="$1" python3 - <<'PY'
import json
import os

external = os.environ["RIG_EXTERNAL"]
version = os.environ["RIG_VERSION"]
state_path = os.path.join(external, ".rig-state.json")
with open(state_path, encoding="utf-8") as handle:
    document = json.load(handle)
document["installer_version"] = version
with open(state_path, "w", encoding="utf-8") as handle:
    handle.write(json.dumps(document, sort_keys=True,
                            separators=(",", ":")) + "\n")
with open(os.path.join(external, "VERSION"), "w", encoding="utf-8") as handle:
    handle.write(version + "\n")
PY
}

run_external_project_install() { # INSTALLER STRATEGY
  run env HOME="$TEST_HOME" CLAUDE_CONFIG_DIR="$TEST_CLAUDE" \
    CODEX_HOME="$TEST_CODEX" _RIG_DRIFT_DIR="$TEST_PROJECT" \
    bash "$1" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --project-name Test --tracking external \
    --rig-dir "$TEST_EXTERNAL" --strategy "$2" --non-interactive < /dev/null
}

state_migrations() { # STATE_PATH
  env RIG_STATE="$1" python3 - <<'PY'
import json
import os

with open(os.environ["RIG_STATE"], encoding="utf-8") as handle:
    print(json.dumps(json.load(handle)["migrations"]))
PY
}

snapshot_tree() { # ROOT
  env RIG_ROOT="$1" python3 - <<'PY'
import hashlib
import os

root = os.environ["RIG_ROOT"]
entries = {}
for base, dirs, files in os.walk(root):
    dirs[:] = [d for d in dirs if d not in (".git", ".rig-backup")]
    for name in files:
        path = os.path.join(base, name)
        rel = os.path.relpath(path, root)
        with open(path, "rb") as handle:
            payload = handle.read()
        # A converged upgrade rewrites the flat manifest in copy order, so its
        # lines may reorder even though every recorded (hash, path) pair is
        # unchanged. Compare its entries canonically, not its line order.
        if rel == os.path.join(".rig", "memory", ".rig-manifest"):
            payload = b"".join(sorted(payload.splitlines(True)))
        entries[rel] = hashlib.sha256(payload).hexdigest()
for rel in sorted(entries):
    print("%s  %s" % (entries[rel], rel))
PY
}

@test "a project layer skips the global-brain step and a no-step run is byte-identical" {
  [ -f "$RUNNER" ]
  local state="$TEST_PROJECT/.rig/.rig-state.json"
  seed_state "$state" project claude repo 1.32.1
  # The strongest seed: project CLAUDE.md is byte-equal to a known pre-split
  # global brain. A layer-agnostic chain would replace it and record 0001.
  cp "$OLD_BRAIN" "$TEST_PROJECT/CLAUDE.md"
  cp "$TEST_PROJECT/CLAUDE.md" "$TEST_ROOT/brain.before"
  cp "$state" "$TEST_ROOT/state.before"
  local to_version
  to_version="$(cat "$REPO_ROOT/VERSION")"

  run python3 "$RUNNER" apply --state "$state" --root "$TEST_PROJECT" \
    --migrations-dir "$MIGRATIONS_DIR" --from 1.32.1 \
    --to "$to_version" --json
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  JSON_OUTPUT="$output" python3 - <<'PY'
import json
import os

result = json.loads(os.environ["JSON_OUTPUT"])
assert result["applied"] == [], result
assert result["steps"] == [], result
PY
  cmp -s "$TEST_PROJECT/CLAUDE.md" "$TEST_ROOT/brain.before" || {
    echo "the project brain was modified by a global step"; return 1; }
  [ ! -e "$TEST_PROJECT/CLAUDE.md.rig-new" ] || {
    echo "the global split sidecar was written beside the project brain"; return 1; }
  cmp -s "$state" "$TEST_ROOT/state.before" || {
    echo "the no-step project run rewrote the state record"; return 1; }
  [ "$(state_migrations "$state")" = '[]' ]
}

@test "a project-layer step runs before the project copy loop and records its baseline" {
  local source="$TEST_ROOT/source"
  make_project_source "$source"
  seed_project_step "$source" apply
  run_project_install "$source/install.sh" merge
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  degrade_project 1.32.1
  printf 'before\n' > "$TEST_PROJECT/SEEDED_MIGRATION.md"
  cp "$OLD_BRAIN" "$TEST_PROJECT/CLAUDE.md"

  run_project_install "$source/install.sh" upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  printf 'before\nmigrated\n' > "$TEST_ROOT/expected.md"
  cmp -s "$TEST_PROJECT/SEEDED_MIGRATION.md" "$TEST_ROOT/expected.md" || {
    echo "the project-layer step did not run before the copy loop"; return 1; }
  local state="$TEST_PROJECT/.rig/.rig-state.json"
  [ "$(state_migrations "$state")" = '["0002-seeded-project-step"]' ] || {
    echo "state migrations: $(state_migrations "$state")"; return 1; }
  [[ "$output" == *"Migrated: SEEDED_MIGRATION.md (versioned migration chain)"* ]] || {
    echo "$output"; return 1; }

  # 0001 is global-only: it must not touch the project brain beside it.
  cmp -s "$TEST_PROJECT/CLAUDE.md" "$OLD_BRAIN" || {
    echo "the global-brain step modified the project brain"; return 1; }
  [ ! -e "$TEST_PROJECT/CLAUDE.md.rig-new" ]

  env RIG_PROJECT="$TEST_PROJECT" python3 - <<'PY'
import hashlib
import json
import os

project = os.environ["RIG_PROJECT"]
path = os.path.join(project, "SEEDED_MIGRATION.md")
with open(path, "rb") as handle:
    digest = hashlib.sha256(handle.read()).hexdigest()
manifest = os.path.join(project, ".rig", "memory", ".rig-manifest")
recorded = None
with open(manifest, encoding="utf-8") as handle:
    for line in handle:
        if line.startswith("#") or not line.strip():
            continue
        item, name = line.rstrip("\n").split("  ", 1)
        if name == "SEEDED_MIGRATION.md":
            recorded = item
assert recorded == digest, (recorded, digest)
metadata = json.load(open(manifest + ".json", encoding="utf-8"))
entry = (metadata.get("migration_baselines") or {}).get("SEEDED_MIGRATION.md")
assert isinstance(entry, dict), metadata.get("migration_baselines")
assert entry["sha256"] == digest, entry
assert entry["migration"] == "0002-seeded-project-step", entry
assert entry["blob"] == "migration-baselines/" + digest, entry
blob = os.path.join(project, ".rig", "memory", *entry["blob"].split("/"))
with open(blob, "rb") as handle:
    assert hashlib.sha256(handle.read()).hexdigest() == digest
PY
}

@test "a converged no-step project upgrade leaves the layer byte-identical" {
  run_project_install "$INSTALLER" merge
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  printf '# my project brain\n' > "$TEST_PROJECT/CLAUDE.md"
  local state="$TEST_PROJECT/.rig/.rig-state.json"
  cp "$state" "$TEST_ROOT/state.before"
  snapshot_tree "$TEST_PROJECT" > "$TEST_ROOT/tree.before"

  run_project_install "$INSTALLER" upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  [[ "$output" != *"Migrated:"* ]] || { echo "$output"; return 1; }
  cmp -s "$state" "$TEST_ROOT/state.before" || {
    echo "the no-step project upgrade rewrote the state record"; return 1; }
  snapshot_tree "$TEST_PROJECT" > "$TEST_ROOT/tree.after"
  cmp -s "$TEST_ROOT/tree.before" "$TEST_ROOT/tree.after" || {
    echo "the no-step project upgrade changed project files"; diff -u "$TEST_ROOT/tree.before" "$TEST_ROOT/tree.after"; return 1; }
  [ "$(state_migrations "$state")" = '[]' ]
  grep -Fq '# my project brain' "$TEST_PROJECT/CLAUDE.md"
  [ ! -e "$TEST_PROJECT/CLAUDE.md.rig-new" ]
}

@test "a refused project migration aborts before the project copy loop" {
  local source="$TEST_ROOT/source"
  make_project_source "$source"
  seed_project_step "$source" mismatch
  run_project_install "$source/install.sh" merge
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  degrade_project 1.32.1
  local state="$TEST_PROJECT/.rig/.rig-state.json"
  cp "$state" "$TEST_ROOT/state.before"
  snapshot_tree "$TEST_PROJECT" > "$TEST_ROOT/tree.before"

  run_project_install "$source/install.sh" upgrade
  [ "$status" -ne 0 ] || { echo "the upgrade continued past a refused project chain"; return 1; }
  [[ "$output" == *"precondition-mismatch"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"seeded conflict"* ]] || { echo "$output"; return 1; }

  cmp -s "$state" "$TEST_ROOT/state.before" || {
    echo "the refused project run rewrote the state record"; return 1; }
  snapshot_tree "$TEST_PROJECT" > "$TEST_ROOT/tree.after"
  cmp -s "$TEST_ROOT/tree.before" "$TEST_ROOT/tree.after" || {
    echo "the refused project run changed project files"; diff -u "$TEST_ROOT/tree.before" "$TEST_ROOT/tree.after"; return 1; }
}

@test "an external-tracking project step verifies an overwritten sidecar backup" {
  mkdir -p "$TEST_EXTERNAL"
  local source="$TEST_ROOT/source"
  make_project_source "$source"
  seed_external_overwrite_step "$source"
  run_external_project_install "$source/install.sh" merge
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  degrade_external_project 1.32.1
  printf 'user brain\n' > "$TEST_EXTERNAL/SEEDED_PRESERVED.md"
  printf 'old sidecar\n' > "$TEST_EXTERNAL/SEEDED_PRESERVED.md.rig-new"

  run_external_project_install "$source/install.sh" upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  printf 'migrated sidecar\n' > "$TEST_ROOT/expected-sidecar.md"
  cmp -s "$TEST_EXTERNAL/SEEDED_PRESERVED.md.rig-new" "$TEST_ROOT/expected-sidecar.md" || {
    echo "the external sidecar was not overwritten after backup verification"; return 1; }
  printf 'user brain\n' > "$TEST_ROOT/expected-main.md"
  cmp -s "$TEST_EXTERNAL/SEEDED_PRESERVED.md" "$TEST_ROOT/expected-main.md" || {
    echo "the overwrite step changed its main file"; return 1; }
  [ "$(state_migrations "$TEST_EXTERNAL/.rig-state.json")" = '["0002-seeded-external-overwrite"]' ] || {
    echo "state migrations: $(state_migrations "$TEST_EXTERNAL/.rig-state.json")"; return 1; }
  [[ "$output" == *"Migration sidecar written: .rig/SEEDED_PRESERVED.md.rig-new"* ]] || {
    echo "$output"; return 1; }
}

@test "a project layer verifies sidecar backups spanning target and external bases" {
  mkdir -p "$TEST_EXTERNAL"
  local source="$TEST_ROOT/source"
  make_project_source "$source"
  seed_two_base_sidecar_steps "$source"
  run_external_project_install "$source/install.sh" merge
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  degrade_external_project 1.32.1
  printf 'user external\n' > "$TEST_EXTERNAL/SEEDED_TWO_EXTERNAL.md"
  printf 'old external sidecar\n' > "$TEST_EXTERNAL/SEEDED_TWO_EXTERNAL.md.rig-new"
  printf 'user target\n' > "$TEST_PROJECT/SEEDED_TWO_TARGET.md"
  printf 'old target sidecar\n' > "$TEST_PROJECT/SEEDED_TWO_TARGET.md.rig-new"

  run_external_project_install "$source/install.sh" upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  printf 'migrated sidecar\n' > "$TEST_ROOT/expected-sidecar.md"
  cmp -s "$TEST_EXTERNAL/SEEDED_TWO_EXTERNAL.md.rig-new" "$TEST_ROOT/expected-sidecar.md" || {
    echo "the external sidecar was not overwritten after multi-base backup verification"; return 1; }
  cmp -s "$TEST_PROJECT/SEEDED_TWO_TARGET.md.rig-new" "$TEST_ROOT/expected-sidecar.md" || {
    echo "the target sidecar was not overwritten after multi-base backup verification"; return 1; }
  [ "$(state_migrations "$TEST_EXTERNAL/.rig-state.json")" = '["0002-seeded-external-two-sidecar", "0003-seeded-target-two-sidecar"]' ] || {
    echo "state migrations: $(state_migrations "$TEST_EXTERNAL/.rig-state.json")"; return 1; }
}

@test "an external-tracking project step maps a .rig rewrite onto manifest and baseline rows" {
  mkdir -p "$TEST_EXTERNAL"
  local source="$TEST_ROOT/source"
  make_project_source "$source"
  seed_external_project_step "$source"
  run_external_project_install "$source/install.sh" merge
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  degrade_external_project 1.32.1
  printf 'before\n' > "$TEST_EXTERNAL/SEEDED_RIG.md"
  printf 'user brain\n' > "$TEST_EXTERNAL/SEEDED_PRESERVED.md"

  run_external_project_install "$source/install.sh" upgrade
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  printf 'before\nmigrated\n' > "$TEST_ROOT/expected.md"
  cmp -s "$TEST_EXTERNAL/SEEDED_RIG.md" "$TEST_ROOT/expected.md" || {
    echo "the external project step did not rewrite \$RIG_DIR/SEEDED_RIG.md"; return 1; }
  printf 'user brain\n' > "$TEST_ROOT/preserved.md"
  cmp -s "$TEST_EXTERNAL/SEEDED_PRESERVED.md" "$TEST_ROOT/preserved.md" || {
    echo "the seeded preserve step changed its main file"; return 1; }
  [ -f "$TEST_EXTERNAL/SEEDED_PRESERVED.md.rig-new" ] || {
    echo "the external sidecar was not written beside the preserved file"; return 1; }
  [ "$(state_migrations "$TEST_EXTERNAL/.rig-state.json")" = '["0002-seeded-external-step", "0003-seeded-external-sidecar"]' ] || {
    echo "state migrations: $(state_migrations "$TEST_EXTERNAL/.rig-state.json")"; return 1; }
  [[ "$output" == *"Migrated: .rig/SEEDED_RIG.md (versioned migration chain)"* ]] || {
    echo "$output"; return 1; }
  [[ "$output" == *"Migration sidecar written: .rig/SEEDED_PRESERVED.md.rig-new"* ]] || {
    echo "$output"; return 1; }

  env RIG_EXTERNAL="$TEST_EXTERNAL" python3 - <<'PY'
import hashlib
import json
import os

external = os.environ["RIG_EXTERNAL"]
path = os.path.join(external, "SEEDED_RIG.md")
digest = hashlib.sha256(open(path, "rb").read()).hexdigest()
manifest = os.path.join(external, "memory", ".rig-manifest")
recorded = None
with open(manifest, encoding="utf-8") as handle:
    for line in handle:
        if line.startswith("#") or not line.strip():
            continue
        item, name = line.rstrip("\n").split("  ", 1)
        if name == ".rig/SEEDED_RIG.md":
            recorded = item
        assert name != ".rig/SEEDED_RIG.md.rig-new", "sidecar must stay out of the manifest"
assert recorded == digest, ("manifest baseline", recorded, digest)
metadata = json.load(open(manifest + ".json", encoding="utf-8"))
entry = (metadata.get("migration_baselines") or {}).get(".rig/SEEDED_RIG.md")
assert isinstance(entry, dict), metadata.get("migration_baselines")
assert entry["sha256"] == digest, entry
assert entry["migration"] == "0002-seeded-external-step", entry
assert entry["blob"] == "migration-baselines/" + digest, entry
blob = os.path.join(external, "memory", *entry["blob"].split("/"))
with open(blob, "rb") as handle:
    assert hashlib.sha256(handle.read()).hexdigest() == digest
PY
}

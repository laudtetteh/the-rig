#!/usr/bin/env bats
#
# tests/test_uninstall_cli.bats — `rig uninstall` (#1075).
#
# The planner (`installer/uninstall-plan.py`) and the baseline capture
# (`installer/install-baseline.py`) are covered by tests/test_uninstall_plan.py.
# This file covers the user-facing verb: flag semantics, layer selection, the
# `--keep-data` decision, and the one thing a dry run must never do — write.
#
# Every fixture is disposable. The external-tracking fixture is a real
# `install.sh` run so the baseline and the manifest have the exact shape the
# installer produces; the script is read-only, so the single install is shared
# by every test in the file.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup_file() {
  export HOME="$BATS_FILE_TMPDIR/home"
  mkdir -p "$HOME"
  PROJECT="$BATS_FILE_TMPDIR/project"
  EXTERNAL="$BATS_FILE_TMPDIR/external-rig"
  mkdir -p "$PROJECT"
  git -C "$PROJECT" init -q
  git -C "$PROJECT" config user.email "test@example.com"
  git -C "$PROJECT" config user.name "Test"
  run bash "$INSTALLER" --project-only \
    --target "$PROJECT" \
    --project-name UninstallFixture \
    --tracking external \
    --rig-dir "$EXTERNAL" \
    --project-agent claude \
    --base-branch main \
    --strategy merge \
    --auto-approve-md
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -f "$EXTERNAL/memory/install-baseline.json" ]
  [ -f "$EXTERNAL/memory/.rig-manifest.json" ]
}

setup() {
  # Each test gets a private HOME so a global-layer fixture never reads the
  # developer's real provider roots.
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  PROJECT="$BATS_FILE_TMPDIR/project"
  EXTERNAL="$BATS_FILE_TMPDIR/external-rig"
  export RIG_INSTALLER_SRC="$REPO_ROOT"
}

# A content, mode, and membership snapshot: enough to prove a dry run wrote
# nothing, without depending on mtimes.
tree_snapshot() {
  python3 - "$1" <<'PY'
import hashlib, os, sys
root = sys.argv[1]
for base, directories, files in os.walk(root):
    directories[:] = sorted(name for name in directories if name != ".git")
    for name in sorted(directories):
        print("D " + os.path.relpath(os.path.join(base, name), root))
    for name in sorted(files):
        path = os.path.join(base, name)
        relative = os.path.relpath(path, root)
        if os.path.islink(path):
            print("L %s %s" % (relative, os.readlink(path)))
            continue
        info = os.lstat(path)
        with open(path, "rb") as handle:
            digest = hashlib.sha256(handle.read()).hexdigest()
        print("F %s %o %s" % (relative, info.st_mode, digest))
PY
}

@test "rig uninstall --help documents the verb and exits 0" {
  run bash -c 'cd "$1" && bin/rig uninstall --help' _ "$PROJECT"
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "Usage: rig uninstall"* ]] || { echo "${lines[0]}"; return 1; }
  [[ "$output" == *"--keep-data"* ]]
  [[ "$output" == *"never writes"* ]] || [[ "$output" == *"Nothing is written"* ]]
}

@test "external tracking: the plan reads the baseline from the external Rig tree" {
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$PROJECT"
  [ -n "$output" ]

  run python3 - "$EXTERNAL" "$output" <<'PY'
import json, os, sys
external = os.path.realpath(sys.argv[1])
plan = json.loads(sys.argv[2])
assert plan["command"] == "uninstall", plan
assert plan["dry_run"] is True, plan
assert plan["layer"] == "project", plan
assert plan["installed"] is True, plan
assert os.path.realpath(plan["rig_dir"]) == external, plan["rig_dir"]
assert plan["plan"]["baseline"] in ("present", "complete"), plan["plan"]["baseline"]
rows = {row["path"]: row for row in plan["plan"]["rows"]}

# The Rig tree lives outside the project anchor; those rows are planned from
# the baseline's `rig_paths` bucket, which is only resolvable via the rig root.
assert rows[".rig/processes/SHIP_WORKFLOW.md"]["action"] == "delete", rows.get(
    ".rig/processes/SHIP_WORKFLOW.md")
assert rows[".rig/processes/SHIP_WORKFLOW.md"]["reason"] == "rig-owned-unchanged"
assert rows[".rig/memory/PROGRESS.md"]["action"] == "keep", rows.get(
    ".rig/memory/PROGRESS.md")
assert rows[".rig/memory/PROGRESS.md"]["reason"] == "owner-user"
assert rows[".claude/commands/rig-run.md"]["action"] == "delete"

# Every path the external baseline recorded must be evidenced, not refused: a
# planner that resolved `.rig/` rows under the project root would call all of
# them unbaselined.
baseline = json.load(open(os.path.join(external, "memory", "install-baseline.json")))
for relative in baseline.get("rig_paths", {}):
    path = ".rig/" + relative
    assert path in rows, "no plan row for baselined external path " + path
    assert rows[path]["action"] != "refuse", (path, rows[path])

# SQL-level fail-closed guarantee: never delete on evidence the baseline lacks.
for row in plan["plan"]["rows"]:
    if row["action"] == "delete":
        assert row["reason"] in ("rig-owned-unchanged", "rig-created-dir",
                                 "merged-config-created", "agents-block-remove"), row
    if row["action"] == "restore":
        assert row["before"] is not None, row
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "a dry run writes nothing and a second run is byte-identical" {
  before_project="$(tree_snapshot "$PROJECT")"
  before_external="$(tree_snapshot "$EXTERNAL")"

  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$PROJECT"
  first="$output"
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$PROJECT"
  second="$output"

  [ "$first" = "$second" ]
  [ "$before_project" = "$(tree_snapshot "$PROJECT")" ]
  [ "$before_external" = "$(tree_snapshot "$EXTERNAL")" ]
}

@test "a missing external baseline refuses with an inventory instead of guessing" {
  baseline="$EXTERNAL/memory/install-baseline.json"
  mv "$baseline" "$baseline.aside"
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$PROJECT"
  status_missing="$status"
  # Put it back before asserting so a failure still leaves the fixture usable.
  mv "$baseline.aside" "$baseline"
  [ "$status_missing" -eq 3 ]

  run python3 - "$output" <<'PY'
import json, sys
plan = json.loads(sys.argv[1])
assert plan["plan"]["baseline"] == "missing", plan["plan"]["baseline"]
actions = {row["action"] for row in plan["plan"]["rows"]}
assert "delete" not in actions, "a missing baseline must never delete"
assert "restore" not in actions, "a missing baseline must never restore"
refusals = [row for row in plan["plan"]["rows"] if row["action"] == "refuse"]
assert refusals, plan
assert all(row["reason"] == "no-baseline" for row in refusals), refusals
assert plan["installed"] is True
assert plan["ok"] is False
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "--keep-data preserves Rig runtime state and keeps user prose either way" {
  fixture="$BATS_TEST_TMPDIR/keepdata"
  mkdir -p "$fixture/bin" "$fixture/.rig/memory/sessions"
  cp "$REPO_ROOT/templates/project/bin/rig" "$fixture/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$fixture/bin/rig-path.py"
  chmod +x "$fixture/bin/rig"
  printf 'session record' > "$fixture/.rig/memory/sessions/session-1.json"
  python3 - "$fixture" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]
session = ".rig/memory/sessions/session-1.json"
raw = open(os.path.join(root, session), "rb").read()
digest = hashlib.sha256(raw).hexdigest()
baseline = {
    "schema_version": 1,
    "baseline": "complete",
    "complete": True,
    "paths": {
        session: {
            "before": {"state": "absent"},
            "after": {"state": "file", "sha256": digest,
                      "size": len(raw), "mode": "644"},
        }
    },
}
manifest = {
    "schema_version": 1,
    "entries": {session: {"owner": "rig", "sha256": digest}},
}
memory = os.path.join(root, ".rig", "memory")
open(os.path.join(memory, "install-baseline.json"), "w").write(
    json.dumps(baseline, indent=2))
open(os.path.join(memory, ".rig-manifest.json"), "w").write(
    json.dumps(manifest, indent=2))
PY

  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$fixture"
  run python3 - "$output" <<'PY'
import json, sys
rows = {row["path"]: row for row in json.loads(sys.argv[1])["plan"]["rows"]}
row = rows[".rig/memory/sessions/session-1.json"]
assert (row["action"], row["reason"]) == ("delete", "rig-owned-unchanged"), row
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  run bash -c 'cd "$1" && bin/rig uninstall --keep-data --json' _ "$fixture"
  run python3 - "$output" <<'PY'
import json, sys
plan = json.loads(sys.argv[1])
assert plan["keep_data"] is True
rows = {row["path"]: row for row in plan["plan"]["rows"]}
row = rows[".rig/memory/sessions/session-1.json"]
assert (row["action"], row["reason"]) == ("keep", "keep-data"), row
assert plan["ok"] is True
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -f "$fixture/.rig/memory/sessions/session-1.json" ]
}

@test "a global-only layer is planned on request and never implied by the project layer" {
  global_home="$BATS_TEST_TMPDIR/global-home"
  mkdir -p "$global_home/.claude" "$global_home/.rig/install-baselines"
  printf 'rig owned global file' > "$global_home/.claude/VIBE.md"
  python3 - "$global_home" <<'PY'
import hashlib, json, os, sys
home = sys.argv[1]
raw = open(os.path.join(home, ".claude", "VIBE.md"), "rb").read()
digest = hashlib.sha256(raw).hexdigest()
baseline = {
    "schema_version": 1,
    "baseline": "complete",
    "complete": True,
    "layer": "global",
    "host": "claude",
    "anchor": {"root": os.path.join(home, ".claude"), "rig_dir": None,
               "agents_root": None, "target": None},
    "paths": {
        "VIBE.md": {
            "before": {"state": "absent"},
            "after": {"state": "file", "sha256": digest,
                      "size": len(raw), "mode": "644"},
        }
    },
}
manifest = {"schema_version": 1,
            "entries": {"VIBE.md": {"owner": "rig", "sha256": digest}}}
open(os.path.join(home, ".rig", "install-baselines", "global-claude.json"),
     "w").write(json.dumps(baseline, indent=2))
open(os.path.join(home, ".claude", ".rig-global-manifest.json"), "w").write(
    json.dumps(manifest, indent=2))
PY

  run bash -c 'cd "$1" && HOME="$2" bin/rig uninstall --layer global:claude --json' \
    _ "$PROJECT" "$global_home"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run python3 - "$global_home" "$output" <<'PY'
import json, os, sys
home = os.path.realpath(sys.argv[1])
plan = json.loads(sys.argv[2])
assert plan["layer"] == "global:claude", plan["layer"]
assert "layers" not in plan
assert os.path.realpath(plan["root"]) == os.path.join(home, ".claude"), plan["root"]
rows = {row["path"]: row for row in plan["plan"]["rows"]}
assert rows["VIBE.md"]["action"] == "delete", rows["VIBE.md"]
# The installed project layer is untouched by a global request.
assert not any(path.startswith(".claude/commands/") for path in rows), sorted(rows)
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  run bash -c 'cd "$1" && HOME="$2" bin/rig uninstall --layer all --json' \
    _ "$PROJECT" "$global_home"
  run python3 - "$output" <<'PY'
import json, sys
plan = json.loads(sys.argv[1])
assert [layer["layer"] for layer in plan["layers"]] == [
    "project", "global:claude", "global:codex"], plan["layers"]
assert plan["layers"][1]["installed"] is True
assert plan["layers"][2]["installed"] is False
assert plan["layers"][2]["plan"] is None
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "an uninstalled project is a no-op, not an error" {
  fixture="$BATS_TEST_TMPDIR/empty-project"
  mkdir -p "$fixture/bin"
  cp "$REPO_ROOT/templates/project/bin/rig" "$fixture/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$fixture/bin/rig-path.py"
  chmod +x "$fixture/bin/rig"
  git -C "$fixture" init -q

  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$fixture"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run python3 - "$output" <<'PY'
import json, sys
plan = json.loads(sys.argv[1])
assert plan["ok"] is True
assert plan["installed"] is False
assert plan["plan"] is None
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "bad flags are usage errors and a missing planner is unavailable" {
  run bash -c 'cd "$1" && bin/rig uninstall --layer nope --json' _ "$PROJECT"
  [ "$status" -eq 64 ]
  [[ "$output" == *'"error"'* ]] || { echo "$output"; return 1; }

  run bash -c 'cd "$1" && bin/rig uninstall --confirm --json' _ "$PROJECT"
  [ "$status" -eq 64 ]

  run bash -c 'cd "$1" && env -u RIG_INSTALLER_SRC bin/rig uninstall --json' _ "$PROJECT"
  [ "$status" -eq 69 ]
  [[ "$output" == *"RIG_INSTALLER_SRC"* ]] || { echo "$output"; return 1; }
}

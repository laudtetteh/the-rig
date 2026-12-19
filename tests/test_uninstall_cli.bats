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
  STEALTH_PROJECT="$BATS_FILE_TMPDIR/stealth-project"
  STEALTH_EXTERNAL="$BATS_FILE_TMPDIR/stealth-external"
  SETTINGS_PROJECT="$BATS_FILE_TMPDIR/settings-project"
  SETTINGS_EXTERNAL="$BATS_FILE_TMPDIR/settings-external"
  SETTINGS_BEFORE="$BATS_FILE_TMPDIR/settings-before.json"
  CUSTOM_PROJECT="$BATS_FILE_TMPDIR/custom-project"
  CUSTOM_EXTERNAL="$BATS_FILE_TMPDIR/custom-external"

  for fixture in "$PROJECT" "$STEALTH_PROJECT" "$SETTINGS_PROJECT" "$CUSTOM_PROJECT"; do
    mkdir -p "$fixture"
    git -C "$fixture" init -q
    git -C "$fixture" config user.email "test@example.com"
    git -C "$fixture" config user.name "Test"
  done
  mkdir -p "$SETTINGS_PROJECT/.claude"
  printf '{"permissions":{"allow":["Bash(ls:*)"]}}\n' > "$SETTINGS_BEFORE"
  cp "$SETTINGS_BEFORE" "$SETTINGS_PROJECT/.claude/settings.json"

  # Build all four real-install fixtures concurrently, each with a private
  # HOME so the installer cannot share provider state between them. The target
  # project for each fixture is independent, as is its external Rig tree.
  local home_external="$BATS_FILE_TMPDIR/home-external"
  local home_stealth="$BATS_FILE_TMPDIR/home-stealth"
  local home_settings="$BATS_FILE_TMPDIR/home-settings"
  local home_custom="$BATS_FILE_TMPDIR/home-custom"
  mkdir -p "$home_external" "$home_stealth" "$home_settings" "$home_custom"

  HOME="$home_external" bash "$INSTALLER" --project-only \
    --target "$PROJECT" \
    --project-name UninstallFixture \
    --tracking external \
    --rig-dir "$EXTERNAL" \
    --project-agent claude \
    --base-branch main \
    --strategy merge \
    --auto-approve-md > "$BATS_FILE_TMPDIR/install-external.log" 2>&1 &
  pid_external=$!
  HOME="$home_stealth" bash "$INSTALLER" --project-only \
    --target "$STEALTH_PROJECT" \
    --project-name StealthFixture \
    --tracking stealth \
    --rig-dir "$STEALTH_EXTERNAL" \
    --project-agent claude \
    --base-branch main \
    --strategy merge \
    --auto-approve-md > "$BATS_FILE_TMPDIR/install-stealth.log" 2>&1 &
  pid_stealth=$!
  HOME="$home_settings" bash "$INSTALLER" --project-only \
    --target "$SETTINGS_PROJECT" \
    --project-name SettingsFixture \
    --tracking external \
    --rig-dir "$SETTINGS_EXTERNAL" \
    --project-agent claude \
    --base-branch main \
    --strategy merge \
    --auto-approve-md > "$BATS_FILE_TMPDIR/install-settings.log" 2>&1 &
  pid_settings=$!
  HOME="$home_custom" bash "$INSTALLER" --project-only \
    --target "$CUSTOM_PROJECT" \
    --project-name CustomFixture \
    --tracking external \
    --rig-dir "$CUSTOM_EXTERNAL" \
    --project-agent claude \
    --base-branch main \
    --strategy merge \
    --auto-approve-md > "$BATS_FILE_TMPDIR/install-custom.log" 2>&1 &
  pid_custom=$!

  wait "$pid_external" || { cat "$BATS_FILE_TMPDIR/install-external.log"; return 1; }
  wait "$pid_stealth" || { cat "$BATS_FILE_TMPDIR/install-stealth.log"; return 1; }
  wait "$pid_settings" || { cat "$BATS_FILE_TMPDIR/install-settings.log"; return 1; }
  wait "$pid_custom" || { cat "$BATS_FILE_TMPDIR/install-custom.log"; return 1; }

  [ -f "$EXTERNAL/memory/install-baseline.json" ]
  [ -f "$EXTERNAL/memory/.rig-manifest.json" ]
  [ -f "$STEALTH_EXTERNAL/memory/install-baseline.json" ]
  [ -f "$STEALTH_PROJECT/.rigpath" ]
  [ -f "$SETTINGS_EXTERNAL/memory/install-baseline.json" ]
  [ -f "$SETTINGS_PROJECT/.claude/settings.json" ]
  [ -f "$CUSTOM_EXTERNAL/memory/install-baseline.json" ]
  [ -f "$CUSTOM_PROJECT/.claude/commands/rig-execute.md" ]

  # Seed the customized-file fixture: edit one Rig-owned command after install.
  printf '\n<!-- user customization -->\n' \
    >> "$CUSTOM_PROJECT/.claude/commands/rig-execute.md"
}

setup() {
  # Each test gets a private HOME so a global-layer fixture never reads the
  # developer's real provider roots.
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  PROJECT="$BATS_FILE_TMPDIR/project"
  EXTERNAL="$BATS_FILE_TMPDIR/external-rig"
  STEALTH_PROJECT="$BATS_FILE_TMPDIR/stealth-project"
  STEALTH_EXTERNAL="$BATS_FILE_TMPDIR/stealth-external"
  SETTINGS_PROJECT="$BATS_FILE_TMPDIR/settings-project"
  SETTINGS_EXTERNAL="$BATS_FILE_TMPDIR/settings-external"
  SETTINGS_BEFORE="$BATS_FILE_TMPDIR/settings-before.json"
  CUSTOM_PROJECT="$BATS_FILE_TMPDIR/custom-project"
  CUSTOM_EXTERNAL="$BATS_FILE_TMPDIR/custom-external"
  export RIG_INSTALLER_SRC="$REPO_ROOT"
}

# A content, mode, and membership snapshot: enough to prove a dry run wrote
# nothing, including inside `.git` (the reviewer's full-tree proof covered it).
tree_snapshot() {
  python3 - "$1" <<'PY'
import hashlib, os, sys
root = sys.argv[1]
for base, directories, files in os.walk(root):
    directories[:] = sorted(directories)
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
  case "$output" in
    *"--keep-data"*) ;;
    *) echo "help omits --keep-data"; return 1 ;;
  esac
  case "$output" in
    *"--confirm"*) ;;
    *) echo "help omits --confirm"; return 1 ;;
  esac
  case "$output" in
    *"never writes"*|*"nothing is written"*|*"Nothing is written"*) ;;
    *) echo "help lost the default no-write sentence"; return 1 ;;
  esac
}

@test "external tracking: the plan reads the baseline from the external Rig tree" {
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$PROJECT"
  # Capture the CLI's own status before any follow-up `run` replaces it.
  cli_status="$status"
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
assert rows[".claude/commands/rig-execute.md"]["action"] == "delete"

# Every path the external baseline recorded must be evidenced, not refused: a
# planner that resolved `.rig/` rows under the project root would call all of
# them unbaselined.
baseline = json.load(open(os.path.join(external, "memory", "install-baseline.json")))
for relative in baseline.get("rig_paths", {}):
    path = ".rig/" + relative
    assert path in rows, "no plan row for baselined external path " + path
    assert rows[path]["action"] != "refuse", (path, rows[path])

# The global-sourced voice contract and the pointer both carry provenance:
# `.rig/VIBE.md` is in the rig_paths touch set and `.rigpath` is manifest-owned.
manifest = json.load(open(os.path.join(external, "memory", ".rig-manifest.json")))
assert manifest["entries"][".rigpath"]["owner"] == "rig", manifest["entries"].get(".rigpath")
assert manifest["entries"][".rig/VIBE.md"]["owner"] == "rig"
assert "VIBE.md" in baseline["rig_paths"], sorted(baseline["rig_paths"])
assert (rows[".rig/VIBE.md"]["action"], rows[".rig/VIBE.md"]["reason"]) == (
    "delete", "rig-owned-unchanged"), rows.get(".rig/VIBE.md")
assert (rows[".rigpath"]["action"], rows[".rigpath"]["reason"]) == (
    "delete", "rig-owned-unchanged"), rows.get(".rigpath")
assert rows[".rigpath"]["before"] == {"state": "absent"}, rows[".rigpath"]

# SQL-level fail-closed guarantee: never delete on evidence the baseline lacks.
for row in plan["plan"]["rows"]:
    if row["action"] == "delete":
        assert row["reason"] in ("rig-owned-unchanged", "rig-created-dir",
                                 "merged-config-created", "agents-block-remove"), row
    if row["action"] == "restore":
        assert row["before"] is not None, row
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  # A clean external install plans real removals; it is not a refusal, so it
  # exits 0.
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
}

@test "stealth tracking: the dry-run plan reads the external rig root and exits 0" {
  run bash -c 'cd "$1" && bin/rig uninstall --dry-run --json' _ "$STEALTH_PROJECT"
  cli_status="$status"
  run python3 - "$STEALTH_PROJECT" "$STEALTH_EXTERNAL" "$output" <<'PY'
import hashlib, json, os, sys
project = os.path.realpath(sys.argv[1])
external = os.path.realpath(sys.argv[2])
plan = json.loads(sys.argv[3])
assert plan["command"] == "uninstall", plan
assert plan["dry_run"] is True, plan
assert plan["layer"] == "project", plan
assert plan["installed"] is True, plan
assert plan["ok"] is True, plan
assert os.path.realpath(plan["rig_dir"]) == external, plan["rig_dir"]
assert os.path.realpath(plan["rig_dir"]) != project, plan["rig_dir"]
assert plan["plan"]["status"] == "ok", plan["plan"]["status"]
assert plan["plan"]["baseline"] in ("present", "complete"), plan["plan"]["baseline"]

baseline_path = os.path.join(external, "memory", "install-baseline.json")
baseline = json.load(open(baseline_path))
assert baseline["selection"]["tracking"] == "stealth", baseline["selection"]
assert os.path.isdir(os.path.join(external, "processes")), external
assert not os.path.exists(os.path.join(project, ".rig")), (
    "stealth install must not write .rig inside the project")

rows = {row["path"]: row for row in plan["plan"]["rows"]}
# The external .rig/ tree is planned through the external rig root, not guessed
# from a project-relative .rig/ that stealth tracking never creates.
assert rows[".rig/processes/SHIP_WORKFLOW.md"]["action"] == "delete", (
    rows.get(".rig/processes/SHIP_WORKFLOW.md"))
assert rows[".rig/processes/SHIP_WORKFLOW.md"]["reason"] == "rig-owned-unchanged"
assert rows[".rig/memory/PROGRESS.md"]["action"] == "keep", (
    rows.get(".rig/memory/PROGRESS.md"))
assert rows[".rig/memory/PROGRESS.md"]["reason"] == "owner-user"
assert rows[".claude/commands/rig-execute.md"]["action"] == "delete"

# Every baselined external path must be evidenced, never misresolved under the
# project root as an unbaselined refusal.
for relative in baseline.get("rig_paths", {}):
    path = ".rig/" + relative
    assert path in rows, "no plan row for baselined external path " + path
    assert rows[path]["action"] != "refuse", (path, rows[path])

# The stealth/external install records both the voice contract at the rig root
# and `.rigpath` manifest provenance, so uninstall plans them from evidence.
manifest = json.load(open(os.path.join(external, "memory", ".rig-manifest.json")))
assert manifest["entries"][".rigpath"]["owner"] == "rig", manifest["entries"].get(".rigpath")
assert manifest["entries"][".rig/VIBE.md"]["owner"] == "rig"
assert "VIBE.md" in baseline["rig_paths"], sorted(baseline["rig_paths"])
assert (rows[".rig/VIBE.md"]["action"], rows[".rig/VIBE.md"]["reason"]) == (
    "delete", "rig-owned-unchanged"), rows.get(".rig/VIBE.md")
assert (rows[".rigpath"]["action"], rows[".rigpath"]["reason"]) == (
    "delete", "rig-owned-unchanged"), rows.get(".rigpath")
assert rows[".rigpath"]["before"] == {"state": "absent"}, rows[".rigpath"]

# Stealth installs hooks into .git/hooks without baselining them; they must be
# reported as keep/unbaselined, never planned for deletion.
for hook in ("commit-msg", "filter-commit-message-inplace.sh",
             "post-commit", "post-merge", "pre-commit"):
    path = ".git/hooks/" + hook
    assert path in rows, "no plan row for stealth hook " + path
    assert (rows[path]["action"], rows[path]["reason"]) == (
        "keep", "unbaselined"), (path, rows[path])
    assert os.path.isfile(os.path.join(project, path)), path

for row in plan["plan"]["rows"]:
    assert row["action"] != "refuse", row
    if row["action"] == "delete":
        assert row["reason"] in ("rig-owned-unchanged", "rig-created-dir",
                                 "merged-config-created", "agents-block-remove"), row
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
}

@test "pre-existing settings: the plan restores the user's original file and never deletes it" {
  before_sha="$(python3 - "$SETTINGS_PROJECT/.claude/settings.json" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
)"
  run bash -c 'cd "$1" && bin/rig uninstall --dry-run --json' _ "$SETTINGS_PROJECT"
  cli_status="$status"
  run python3 - "$SETTINGS_PROJECT" "$SETTINGS_EXTERNAL" "$SETTINGS_BEFORE" "$before_sha" "$output" <<'PY'
import hashlib, json, os, sys
project, external, original_path, before_sha = sys.argv[1:5]
plan = json.loads(sys.argv[5])
original = open(original_path, "rb").read()
original_sha = hashlib.sha256(original).hexdigest()

baseline = json.load(open(os.path.join(external, "memory", "install-baseline.json")))
merged = baseline["merged_configs"][".claude/settings.json"]
assert merged["before"]["state"] == "file", merged["before"]
assert merged["before"]["sha256"] == original_sha, merged["before"]
assert merged["after"]["sha256"] == before_sha, merged["after"]
assert merged["after"]["sha256"] != original_sha, merged["after"]
before_blob = os.path.join(external, "memory", "install-baseline.blobs",
                           merged["before_blob"])
assert open(before_blob, "rb").read() == original, before_blob

rows = {row["path"]: row for row in plan["plan"]["rows"]}
row = rows[".claude/settings.json"]
assert row["action"] == "restore", row
assert row["reason"] == "merged-config-restore", row
assert row["action"] != "delete", row
assert row["before"]["state"] == "file", row
assert row["before"]["sha256"] == original_sha, row
assert row["after"]["sha256"] == before_sha, row
assert plan["ok"] is True, plan
assert plan["plan"]["status"] == "ok", plan["plan"]["status"]

# The dry run leaves the user's file intact: the original key and the Rig's
# merged hooks are both still on disk.
settings_file = os.path.join(project, ".claude", "settings.json")
assert os.path.isfile(settings_file), settings_file
assert hashlib.sha256(open(settings_file, "rb").read()).hexdigest() == before_sha
settings = json.load(open(settings_file))
assert "Bash(ls:*)" in settings["permissions"]["allow"], settings.get("permissions")
assert settings.get("hooks"), settings
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }

  # A user edit on top of the merged settings is surgically unmerged (never
  # deleted): the planner preserves the user's added key and removes only the
  # Rig-added keys when the recorded baseline proves the delta.
  python3 - "$SETTINGS_PROJECT/.claude/settings.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["userAdded"] = True
open(path, "w").write(json.dumps(data, indent=2) + "\n")
PY
  edited_sha="$(python3 - "$SETTINGS_PROJECT/.claude/settings.json" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
)"
  run bash -c 'cd "$1" && bin/rig uninstall --dry-run --json' _ "$SETTINGS_PROJECT"
  cli_status="$status"
  run python3 - "$SETTINGS_BEFORE" "$edited_sha" "$output" <<'PY'
import hashlib, json, sys
original_sha = hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest()
edited_sha = sys.argv[2]
plan = json.loads(sys.argv[3])
rows = {row["path"]: row for row in plan["plan"]["rows"]}
row = rows[".claude/settings.json"]
assert (row["action"], row["reason"]) == (
    "restore", "merged-config-unmerge"), row
assert row["action"] != "delete", row
assert row["before"]["sha256"] == original_sha, row
assert row["current"]["sha256"] == edited_sha, row
assert plan["ok"] is True, plan
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
}

@test "customized files: a user-edited Rig file is kept as user-modified, never deleted" {
  custom_file="$CUSTOM_PROJECT/.claude/commands/rig-execute.md"
  before_sha="$(python3 - "$custom_file" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
)"
  run bash -c 'cd "$1" && bin/rig uninstall --dry-run --json' _ "$CUSTOM_PROJECT"
  cli_status="$status"
  run python3 - "$CUSTOM_PROJECT" "$CUSTOM_EXTERNAL" "$before_sha" "$output" <<'PY'
import hashlib, json, os, sys
project, external, current_sha = sys.argv[1:4]
plan = json.loads(sys.argv[4])
assert plan["ok"] is True, plan
assert plan["plan"]["status"] == "ok", plan["plan"]["status"]
rows = {row["path"]: row for row in plan["plan"]["rows"]}

path = ".claude/commands/rig-execute.md"
row = rows[path]
assert row["action"] == "keep", row
assert row["reason"] == "user-modified", row
assert row["action"] != "delete", row
assert row["before"]["state"] == "absent", row
assert row["after"]["sha256"] != current_sha, row
assert row["after"]["sha256"] != hashlib.sha256(
    open(os.path.join(project, path), "rb").read()).hexdigest(), row
assert not [r for r in plan["plan"]["rows"]
            if r["path"] == path and r["action"] in ("delete", "restore")], row

# The plan still removes an unchanged Rig-owned file, so keeping the edited
# one is a per-path decision rather than a blanket refusal.
unchanged = rows[".claude/commands/rig-audit-claims.md"]
assert (unchanged["action"], unchanged["reason"]) == (
    "delete", "rig-owned-unchanged"), unchanged

# The customized bytes are still on disk, untouched by the dry run.
disk = os.path.join(project, path)
assert os.path.isfile(disk), disk
raw = open(disk, "rb").read()
assert hashlib.sha256(raw).hexdigest() == current_sha
assert b"<!-- user customization -->" in raw, raw[-120:]
assert os.path.isfile(os.path.join(external, "memory", "install-baseline.json"))
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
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

@test "--keep-data preserves the real runtime state dirs and keeps user prose either way" {
  fixture="$BATS_TEST_TMPDIR/keepdata"
  mkdir -p "$fixture/bin" "$fixture/.rig/memory/sessions" \
    "$fixture/.rig/memory/.rig-watch" "$fixture/.rig/memory/captures" \
    "$fixture/.rig/upgrade-reports" "$fixture/.rig/upgrade-conflicts/run-1" \
    "$fixture/.rig/backups/2026-12-13T00-00-00" \
    "$fixture/.rig/preflight-snapshots/2026-12-13_1"
  cp "$REPO_ROOT/templates/project/bin/rig" "$fixture/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$fixture/bin/rig-path.py"
  chmod +x "$fixture/bin/rig"
  printf 'session record' > "$fixture/.rig/memory/sessions/session-1.json"
  printf '{"pid": 123}\n' > "$fixture/.rig/memory/.rig-watch/123.json"
  printf 'capture log\n' > "$fixture/.rig/memory/captures/2026-12-13_1-test.log"
  printf 'draft\n' > "$fixture/.rig/memory/.snapshot-draft-abc123.md"
  printf 'shared draft\n' > "$fixture/.rig/memory/.snapshot-shared-draft-abc123.md"
  printf 'tmp\n' > "$fixture/.rig/memory/.snapshot-xyz.tmp"
  printf 'lock\n' > "$fixture/.rig/memory/.snapshot-write.lock"
  printf '{"token": "x"}\n' > "$fixture/.rig/memory/.snapshot-write-in-progress"
  printf 'lock\n' > "$fixture/.rig/memory/.memory-workflow-gate.lock"
  printf '{"token": "x"}\n' > "$fixture/.rig/memory/.memory-workflow-in-progress"
  printf '{"run": 1}' > "$fixture/.rig/upgrade-reports/run-1.json"
  printf '{"conflict": 1}' > "$fixture/.rig/upgrade-conflicts/run-1/report.json"
  printf '{"preflight": 1}' > "$fixture/.rig/backups/2026-12-13T00-00-00/preflight.json"
  printf '{"snapshot": 1}' > "$fixture/.rig/preflight-snapshots/2026-12-13_1/manifest.json"
  printf 'user prose' > "$fixture/.rig/memory/PROGRESS.md"
  python3 - "$fixture" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]
data = (
    ".rig/memory/sessions/session-1.json",
    # The watcher registry is written by the persistent watcher and cleaned by
    # rig doctor/wrap (templates/project/bin/rig:4772).
    ".rig/memory/.rig-watch/123.json",
    # Captures (bin/rig-capture:118) and snapshot transients (bin/rig-snapshot.py).
    ".rig/memory/captures/2026-12-13_1-test.log",
    ".rig/memory/.snapshot-draft-abc123.md",
    ".rig/memory/.snapshot-shared-draft-abc123.md",
    ".rig/memory/.snapshot-xyz.tmp",
    ".rig/memory/.snapshot-write.lock",
    ".rig/memory/.snapshot-write-in-progress",
    ".rig/memory/.memory-workflow-gate.lock",
    ".rig/memory/.memory-workflow-in-progress",
    # The installer writes these at the rig root, never under memory/
    # (install.sh:3935,3937 upgrade reports; :5602,5604 conflicts;
    #  :4647 backups; :4936 preflight-snapshots).
    ".rig/upgrade-reports/run-1.json",
    ".rig/upgrade-conflicts/run-1/report.json",
    ".rig/backups/2026-12-13T00-00-00/preflight.json",
    ".rig/preflight-snapshots/2026-12-13_1/manifest.json",
)
prose = ".rig/memory/PROGRESS.md"
paths = {}
entries = {}
for relative in data:
    raw = open(os.path.join(root, relative), "rb").read()
    digest = hashlib.sha256(raw).hexdigest()
    paths[relative] = {
        "before": {"state": "absent"},
        "after": {"state": "file", "sha256": digest,
                  "size": len(raw), "mode": "644"},
    }
    entries[relative] = {"owner": "rig", "sha256": digest}
raw = open(os.path.join(root, prose), "rb").read()
paths[prose] = {
    "before": {"state": "absent"},
    "after": {"state": "file", "sha256": hashlib.sha256(raw).hexdigest(),
              "size": len(raw), "mode": "644"},
}
entries[prose] = {"owner": "user", "sha256": hashlib.sha256(raw).hexdigest()}
baseline = {"schema_version": 1, "baseline": "complete", "complete": True,
            "paths": paths}
manifest = {"schema_version": 1, "entries": entries}
memory = os.path.join(root, ".rig", "memory")
open(os.path.join(memory, "install-baseline.json"), "w").write(
    json.dumps(baseline, indent=2))
open(os.path.join(memory, ".rig-manifest.json"), "w").write(
    json.dumps(manifest, indent=2))
PY

  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$fixture"
  plain_status="$status"
  run python3 - "$output" <<'PY'
import json, sys
plan = json.loads(sys.argv[1])
rows = {row["path"]: row for row in plan["plan"]["rows"]}
# Without --keep-data, real Rig data is removable once proven unmodified.
for path in (".rig/memory/sessions/session-1.json",
             ".rig/memory/.rig-watch/123.json",
             ".rig/memory/captures/2026-12-13_1-test.log",
             ".rig/memory/.snapshot-draft-abc123.md",
             ".rig/memory/.snapshot-shared-draft-abc123.md",
             ".rig/memory/.snapshot-xyz.tmp",
             ".rig/memory/.snapshot-write.lock",
             ".rig/memory/.snapshot-write-in-progress",
             ".rig/memory/.memory-workflow-gate.lock",
             ".rig/memory/.memory-workflow-in-progress",
             ".rig/upgrade-reports/run-1.json",
             ".rig/upgrade-conflicts/run-1/report.json",
             ".rig/backups/2026-12-13T00-00-00/preflight.json",
             ".rig/preflight-snapshots/2026-12-13_1/manifest.json"):
    assert (rows[path]["action"], rows[path]["reason"]) == (
        "delete", "rig-owned-unchanged"), (path, rows[path])
assert rows[".rig/memory/PROGRESS.md"]["reason"] == "owner-user"
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$plain_status" -eq 0 ] || { echo "cli exit was $plain_status"; return 1; }

  run bash -c 'cd "$1" && bin/rig uninstall --keep-data --json' _ "$fixture"
  kept_status="$status"
  run python3 - "$output" <<'PY'
import json, sys
plan = json.loads(sys.argv[1])
assert plan["keep_data"] is True
rows = {row["path"]: row for row in plan["plan"]["rows"]}
# Seed of the reviewer's defect: a real .rig/upgrade-reports/ row planned for
# deletion under --keep-data. It must be kept, and so must the other real data
# dirs (conflicts, backups, preflight snapshots, sessions).
for path in (".rig/memory/sessions/session-1.json",
             ".rig/memory/.rig-watch/123.json",
             ".rig/memory/captures/2026-12-13_1-test.log",
             ".rig/memory/.snapshot-draft-abc123.md",
             ".rig/memory/.snapshot-shared-draft-abc123.md",
             ".rig/memory/.snapshot-xyz.tmp",
             ".rig/memory/.snapshot-write.lock",
             ".rig/memory/.snapshot-write-in-progress",
             ".rig/memory/.memory-workflow-gate.lock",
             ".rig/memory/.memory-workflow-in-progress",
             ".rig/upgrade-reports/run-1.json",
             ".rig/upgrade-conflicts/run-1/report.json",
             ".rig/backups/2026-12-13T00-00-00/preflight.json",
             ".rig/preflight-snapshots/2026-12-13_1/manifest.json"):
    assert (rows[path]["action"], rows[path]["reason"]) == (
        "keep", "keep-data"), (path, rows[path])
assert rows[".rig/memory/PROGRESS.md"]["reason"] == "owner-user"
assert plan["ok"] is True
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$kept_status" -eq 0 ] || { echo "cli exit was $kept_status"; return 1; }
  [ -f "$fixture/.rig/upgrade-reports/run-1.json" ]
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

@test "a clean install exits 0: managed-but-unbaselined paths are kept, not refused" {
  # This synthetic fixture deliberately omits baseline records for the git
  # hooks and .rig/VIBE.md (a real install baselines both now). Without
  # evidence they can never be proven removable, so they must be kept and
  # reported -- not refused, which would make a clean install exit 3 even
  # though nothing blocks a future actuator.
  fixture="$BATS_TEST_TMPDIR/clean-install"
  mkdir -p "$fixture/bin" "$fixture/.rig/memory" "$fixture/.git/hooks"
  cp "$REPO_ROOT/templates/project/bin/rig" "$fixture/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$fixture/bin/rig-path.py"
  chmod +x "$fixture/bin/rig"
  git -C "$fixture" init -q
  printf 'rig' > "$fixture/bin/rig.dist"
  printf 'voice' > "$fixture/.rig/VIBE.md"
  for hook in commit-msg post-commit post-merge pre-commit; do
    printf '#!/bin/sh\n' > "$fixture/.git/hooks/$hook"
  done
  printf '#!/bin/sh\n' > "$fixture/.git/hooks/filter-commit-message-inplace.sh"
  python3 - "$fixture" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]

def digest(path):
    return hashlib.sha256(open(os.path.join(root, path), "rb").read()).hexdigest()

unbaselined = (
    ".git/hooks/commit-msg",
    ".git/hooks/filter-commit-message-inplace.sh",
    ".git/hooks/post-commit",
    ".git/hooks/post-merge",
    ".git/hooks/pre-commit",
    ".rig/VIBE.md",
)
# One genuinely baselined, unchanged Rig-owned file, so the plan still has a
# real removal and is not empty.
baselined = "bin/rig.dist"
entries = {path: {"owner": "rig", "sha256": digest(path)}
           for path in unbaselined}
entries[baselined] = {"owner": "rig", "sha256": digest(baselined)}
baseline = {
    "schema_version": 1,
    "baseline": "complete",
    "complete": True,
    "paths": {
        baselined: {
            "before": {"state": "absent"},
            "after": {"state": "file", "sha256": digest(baselined),
                      "size": 3, "mode": "644"},
        }
    },
}
memory = os.path.join(root, ".rig", "memory")
open(os.path.join(memory, "install-baseline.json"), "w").write(
    json.dumps(baseline, indent=2))
open(os.path.join(memory, ".rig-manifest.json"), "w").write(
    json.dumps({"schema_version": 1, "entries": entries}, indent=2))
PY

  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$fixture"
  cli_status="$status"
  run python3 - "$output" <<'PY'
import json, sys
plan = json.loads(sys.argv[1])
assert plan["plan"]["status"] == "ok", plan["plan"]["status"]
assert plan["ok"] is True, plan
rows = {row["path"]: row for row in plan["plan"]["rows"]}
for path in (".git/hooks/commit-msg",
             ".git/hooks/filter-commit-message-inplace.sh",
             ".git/hooks/post-commit",
             ".git/hooks/post-merge",
             ".git/hooks/pre-commit",
             ".rig/VIBE.md"):
    assert (rows[path]["action"], rows[path]["reason"]) == (
        "keep", "unbaselined"), (path, rows[path])
# "No delete/restore rows" for the unbaselined set: unprovable never destroys.
for row in plan["plan"]["rows"]:
    if row["path"] in (".git/hooks/commit-msg",
                       ".git/hooks/filter-commit-message-inplace.sh",
                       ".git/hooks/post-commit",
                       ".git/hooks/post-merge",
                       ".git/hooks/pre-commit",
                       ".rig/VIBE.md"):
        assert row["action"] not in ("delete", "restore"), row
assert not [row for row in plan["plan"]["rows"] if row["action"] == "refuse"]
assert rows["bin/rig.dist"]["action"] == "delete", rows["bin/rig.dist"]
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; false; }
}

@test "bad flags are usage errors with the shared error shape and a missing planner is unavailable" {
  run bash -c 'cd "$1" && bin/rig uninstall --layer nope --json' _ "$PROJECT"
  [ "$status" -eq 64 ]
  run python3 - "$output" <<'PY'
import json, sys
failure = json.loads(sys.argv[1])
assert failure["ok"] is False
assert failure["error"] == "usage", failure["error"]
assert isinstance(failure["message"], str) and failure["message"], failure
assert "error" not in failure["message"]
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  run bash -c 'cd "$1" && bin/rig uninstall --confirm --json' _ "$PROJECT"
  [ "$status" -eq 64 ]
  [[ "$output" == *'"error":"usage"'* ]] || { echo "$output"; return 1; }

  run bash -c 'cd "$1" && env -u RIG_INSTALLER_SRC bin/rig uninstall --json' _ "$PROJECT"
  [ "$status" -eq 69 ]
  run python3 - "$output" <<'PY'
import json, sys
failure = json.loads(sys.argv[1])
assert failure["error"] == "unavailable", failure["error"]
assert "RIG_INSTALLER_SRC" in failure["message"], failure["message"]
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# ── Confirmed actuator (#1075) ─────────────────────────────────────────────
# Every actuator test works on a private copy of a fixture built above, or a
# small synthetic baseline, so confirm never mutates the shared dry-run tree.

copy_uninstall_fixture() {
  local source_project="$1" source_rig="$2" destination="$3"
  mkdir -p "$destination"
  cp -R "$source_project" "$destination/project"
  cp -R "$source_rig" "$destination/rig"
  printf '%s\n' "$destination/rig" > "$destination/project/.rigpath"
}

confirmation_hash() {
  python3 -c 'import json,sys; print(json.load(sys.stdin)["plan"]["plan_sha256"])'
}

@test "confirm applies the exact external plan and quarantines every removal" {
  fixture="$BATS_TEST_TMPDIR/confirm-external"
  copy_uninstall_fixture "$PROJECT" "$EXTERNAL" "$fixture"
  project="$fixture/project"
  rig="$fixture/rig"
  target="$project/.claude/commands/rig-execute.md"
  before_sha="$(python3 - "$target" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
)"
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$project"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  plan_hash="$(printf '%s' "$output" | confirmation_hash)"
  [ -n "$plan_hash" ]

  run bash -c 'cd "$1" && bin/rig uninstall --json --confirm "$2"' _ "$project" "$plan_hash"
  cli_status="$status"
  run python3 - "$project" "$rig" "$target" "$before_sha" "$plan_hash" "$output" <<'PY'
import hashlib, json, os, sys
project, rig, target, before_sha, plan_hash = sys.argv[1:6]
doc = json.loads(sys.argv[6])
assert doc["ok"] is True, doc
assert doc["command"] == "uninstall", doc
assert doc["dry_run"] is False, doc
assert doc["confirm"] == plan_hash, doc
assert doc["plan_sha256"] == plan_hash, doc
assert doc["plan"]["plan_sha256"] == plan_hash, doc
assert doc["keep_data"] is False, doc

executed = {item["path"]: item for item in doc["executed"]}
row = executed[".claude/commands/rig-execute.md"]
assert (row["action"], row["reason"]) == ("delete", "rig-owned-unchanged"), row
assert os.path.isfile(row["quarantined"]), row
assert hashlib.sha256(open(row["quarantined"], "rb").read()).hexdigest() == before_sha
assert not os.path.lexists(os.path.join(project, ".claude", "commands", "rig-execute.md"))

stash = doc["quarantine"]
real_rig = os.path.realpath(rig)
assert os.path.realpath(stash["base"]) == real_rig, stash
expected_root = os.path.join(real_rig, ".rig-backup", ".quarantine")
assert os.path.realpath(os.path.dirname(stash["dir"])) == expected_root, stash
assert os.path.isfile(stash["manifest"]), stash
manifest = json.load(open(stash["manifest"]))
assert manifest["kind"] == "rig-upgrade-quarantine", manifest
assert manifest["source"] == "rig-uninstall", manifest
assert manifest["plan_sha256"] == plan_hash, manifest
stored = {os.path.realpath(entry["path"]): entry for entry in manifest["entries"]}
target_key = os.path.realpath(target)
assert target_key in stored, sorted(stored)
assert stored[target_key]["stored_as"] == "uninstall/.claude/commands/rig-execute.md", stored[target_key]
assert stored[target_key]["state"] == "moved", stored[target_key]

# Every planned delete was executed by move, never by unlink: each source is
# gone and every quarantined copy exists with recorded bytes.
for item in doc["plan"]["rows"]:
    if item["action"] != "delete":
        continue
    assert item["path"] in executed, item
    assert os.path.lexists(executed[item["path"]]["quarantined"]), executed[item["path"]]
# The fixture relocation rewrote `.rigpath` after install, so its manifest
# record no longer matches: the pointer is kept as user-modified, never deleted.
pointer_row = next(row for row in doc["plan"]["rows"] if row["path"] == ".rigpath")
assert (pointer_row["action"], pointer_row["reason"]) == (
    "keep", "user-modified"), pointer_row
assert os.path.isfile(os.path.join(project, ".rigpath"))
# Unbaselined / user-owned paths remain.
assert os.path.isfile(os.path.join(project, "CLAUDE.md"))
for item in doc["plan"]["rows"]:
    if item["action"] in ("keep", "ignore") and item["reason"] in (
            "owner-user", "unbaselined", "unbaselined-unowned"):
        if item["path"].startswith(".rig/"):
            disk = os.path.join(real_rig, item["path"][5:])
        else:
            disk = os.path.join(project, item["path"])
        if item["reason"] != "already-removed":
            assert os.path.lexists(disk), (item, disk)
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
}

@test "confirm deletes an untouched rig pointer that still matches its manifest record" {
  # copy_uninstall_fixture rewrites `.rigpath` after install, so the relocated
  # fixtures only prove `keep/user-modified` for the pointer. This fixture is
  # installed in place with no relocation, leaving `.rigpath` untouched so the
  # confirmed uninstall must actually delete and quarantine it.
  fixture="$BATS_TEST_TMPDIR/confirm-untouched-pointer"
  project="$fixture/project"
  rig="$fixture/rig"
  home="$fixture/home"
  mkdir -p "$project" "$home"
  git -C "$project" init -q
  git -C "$project" config user.email "test@example.com"
  git -C "$project" config user.name "Test"
  HOME="$home" bash "$INSTALLER" --project-only \
    --target "$project" \
    --project-name UntouchedPointerFixture \
    --tracking external \
    --rig-dir "$rig" \
    --project-agent claude \
    --base-branch main \
    --strategy merge \
    --auto-approve-md > "$fixture/install.log" 2>&1 || { cat "$fixture/install.log"; return 1; }
  [ -f "$project/.rigpath" ]
  pointer_before="$(python3 - "$project/.rigpath" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
)"
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$project"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  plan_hash="$(printf '%s' "$output" | confirmation_hash)"
  [ -n "$plan_hash" ]

  run python3 - "$project" "$rig" "$output" <<'PY'
import json, os, sys
project, rig = sys.argv[1:3]
doc = json.loads(sys.argv[3])
assert doc["ok"] is True, doc
assert doc["dry_run"] is True, doc
rows = {row["path"]: row for row in doc["plan"]["rows"]}
pointer = rows[".rigpath"]
assert (pointer["action"], pointer["reason"]) == (
    "delete", "rig-owned-unchanged"), pointer
assert pointer["before"] == {"state": "absent"}, pointer
packet = json.load(open(os.path.join(rig, "memory", ".rig-manifest.json")))
assert packet["entries"][".rigpath"]["owner"] == "rig", packet["entries"].get(".rigpath")
assert os.path.isfile(os.path.join(project, ".rigpath"))
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  run bash -c 'cd "$1" && bin/rig uninstall --json --confirm "$2"' _ "$project" "$plan_hash"
  cli_status="$status"
  run python3 - "$project" "$rig" "$pointer_before" "$output" <<'PY'
import hashlib, json, os, sys
project, rig, pointer_before = sys.argv[1:4]
doc = json.loads(sys.argv[4])
assert doc["ok"] is True, doc
assert doc["dry_run"] is False, doc
executed = {item["path"]: item for item in doc["executed"]}
row = executed[".rigpath"]
assert (row["action"], row["reason"]) == ("delete", "rig-owned-unchanged"), row
assert os.path.isfile(row["quarantined"]), row
assert hashlib.sha256(open(row["quarantined"], "rb").read()).hexdigest() == pointer_before
assert not os.path.lexists(os.path.join(project, ".rigpath"))
# The rest of the untouched external plan still applies alongside the pointer.
assert executed[".claude/commands/rig-execute.md"]["action"] == "delete"
assert not os.path.lexists(os.path.join(project, ".claude", "commands", "rig-execute.md"))
assert os.path.realpath(row["quarantined"]).startswith(
    os.path.join(os.path.realpath(rig), ".rig-backup", ".quarantine"))
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
}

@test "confirm refuses a mutated hash or any change since the dry run without writing" {
  fixture="$BATS_TEST_TMPDIR/confirm-mutated"
  copy_uninstall_fixture "$PROJECT" "$EXTERNAL" "$fixture"
  project="$fixture/project"
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$project"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  plan_hash="$(printf '%s' "$output" | confirmation_hash)"
  before_project="$(tree_snapshot "$project")"
  before_rig="$(tree_snapshot "$fixture/rig")"

  mutated="$plan_hash"
  case "$mutated" in
    *0) mutated="${mutated%0}1" ;;
    *) mutated="${mutated%?}0" ;;
  esac
  run bash -c 'cd "$1" && bin/rig uninstall --json --confirm "$2"' _ "$project" "$mutated"
  [ "$status" -eq 3 ]
  run python3 - "$output" <<'PY'
import json, sys
doc = json.loads(sys.argv[1])
assert doc["ok"] is False, doc
assert doc["dry_run"] is False, doc
assert doc["error"] == "plan-mismatch", doc
assert isinstance(doc["expected"], str) and len(doc["expected"]) == 64, doc
assert doc["plan"]["plan_sha256"] == doc["expected"], doc
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$before_project" = "$(tree_snapshot "$project")" ]
  [ "$before_rig" = "$(tree_snapshot "$fixture/rig")" ]

  # Any tree change after the dry run changes the fresh plan hash and refuses.
  printf '\n<!-- changed after plan -->\n' >> "$project/.claude/commands/rig-execute.md"
  changed_project="$(tree_snapshot "$project")"
  run bash -c 'cd "$1" && bin/rig uninstall --json --confirm "$2"' _ "$project" "$plan_hash"
  [ "$status" -eq 3 ]
  run python3 - "$output" <<'PY'
import json, sys
doc = json.loads(sys.argv[1])
assert doc["error"] == "plan-mismatch", doc
assert "executed" not in doc, doc
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$changed_project" = "$(tree_snapshot "$project")" ]
  [ "$before_rig" = "$(tree_snapshot "$fixture/rig")" ]

  # `--confirm` cannot authorize `--layer all`, and `--dry-run` conflicts.
  run bash -c 'cd "$1" && bin/rig uninstall --layer all --confirm "$2" --json' _ "$project" "$plan_hash"
  [ "$status" -eq 64 ]
  run bash -c 'cd "$1" && bin/rig uninstall --dry-run --confirm "$2" --json' _ "$project" "$plan_hash"
  [ "$status" -eq 64 ]
}

@test "confirm restores a pre-existing merged config and a modified Rig file from the recorded before-bytes" {
  fixture="$BATS_TEST_TMPDIR/confirm-restore"
  mkdir -p "$fixture/bin" "$fixture/.claude" "$fixture/.rig/memory/install-baseline.blobs"
  cp "$REPO_ROOT/templates/project/bin/rig" "$fixture/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$fixture/bin/rig-path.py"
  chmod +x "$fixture/bin/rig"
  git -C "$fixture" init -q
  printf '{"permissions":{"allow":["Bash(ls:*)"]}}\n' > "$BATS_TEST_TMPDIR/settings-original.json"
  printf '{"merged": true}\n' > "$fixture/.claude/settings.json"
  printf 'user notes before\n' > "$BATS_TEST_TMPDIR/notes-original.txt"
  printf 'rig text\n' > "$fixture/notes.txt"
  python3 - "$fixture" "$BATS_TEST_TMPDIR/settings-original.json" "$BATS_TEST_TMPDIR/notes-original.txt" <<'PY'
import hashlib, json, os, sys
root, original_settings, original_notes = sys.argv[1:4]


def digest(payload):
    return hashlib.sha256(payload).hexdigest()


def write_blob(payload):
    blob_dir = os.path.join(root, ".rig", "memory", "install-baseline.blobs")
    open(os.path.join(blob_dir, digest(payload)), "wb").write(payload)
    return digest(payload)


settings_before = open(original_settings, "rb").read()
settings_after = open(os.path.join(root, ".claude", "settings.json"), "rb").read()
notes_before = open(original_notes, "rb").read()
notes_after = open(os.path.join(root, "notes.txt"), "rb").read()
settings_blob = write_blob(settings_before)
notes_blob = write_blob(notes_before)
baseline = {
    "schema_version": 1, "baseline": "complete", "complete": True,
    "paths": {
        "notes.txt": {
            "before": {"state": "file", "sha256": notes_blob, "mode": "644",
                       "size": len(notes_before)},
            "before_blob": notes_blob,
            "after": {"state": "file", "sha256": digest(notes_after), "mode": "644",
                      "size": len(notes_after)},
        },
    },
    "merged_configs": {
        ".claude/settings.json": {
            "before": {"state": "file", "sha256": settings_blob, "mode": "600",
                       "size": len(settings_before)},
            "before_blob": settings_blob,
            "after": {"state": "file", "sha256": digest(settings_after), "mode": "644",
                      "size": len(settings_after)},
        },
    },
}
manifest = {"schema_version": 1, "entries": {
    "notes.txt": {"owner": "rig", "sha256": digest(notes_after)},
    ".claude/settings.json": {"owner": "rig", "sha256": digest(settings_after)},
}}
memory = os.path.join(root, ".rig", "memory")
open(os.path.join(memory, "install-baseline.json"), "w").write(
    json.dumps(baseline, indent=2))
open(os.path.join(memory, ".rig-manifest.json"), "w").write(
    json.dumps(manifest, indent=2))
PY
  merged_sha="$(python3 - "$fixture/.claude/settings.json" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
)"
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$fixture"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  plan_hash="$(printf '%s' "$output" | confirmation_hash)"
  run bash -c 'cd "$1" && bin/rig uninstall --json --confirm "$2"' _ "$fixture" "$plan_hash"
  cli_status="$status"
  run python3 - "$fixture" "$BATS_TEST_TMPDIR/settings-original.json" \
    "$BATS_TEST_TMPDIR/notes-original.txt" "$merged_sha" "$output" <<'PY'
import hashlib, json, os, stat, sys
project, before_settings, before_notes, merged_sha = sys.argv[1:5]
doc = json.loads(sys.argv[5])
assert doc["ok"] is True, doc
executed = {item["path"]: item for item in doc["executed"]}
settings_row = executed[".claude/settings.json"]
assert (settings_row["action"], settings_row["reason"]) == (
    "restore", "merged-config-restore"), settings_row
assert settings_row.get("restored") is True, settings_row
restored = open(os.path.join(project, ".claude", "settings.json"), "rb").read()
assert restored == open(before_settings, "rb").read(), restored
assert stat.S_IMODE(os.stat(os.path.join(
    project, ".claude", "settings.json")).st_mode) == 0o600
assert os.path.isfile(settings_row["quarantined"]), settings_row
assert hashlib.sha256(open(settings_row["quarantined"], "rb").read()).hexdigest() == merged_sha

notes_row = executed["notes.txt"]
assert (notes_row["action"], notes_row["reason"]) == ("restore", "restore-baseline"), notes_row
assert open(os.path.join(project, "notes.txt"), "rb").read() == open(before_notes, "rb").read()
assert os.path.isfile(notes_row["quarantined"]), notes_row
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
}

@test "confirm surgically unmerges an edited JSON merged config preserving user keys and indentation" {
  fixture="$BATS_TEST_TMPDIR/confirm-json-unmerge"
  mkdir -p "$fixture/bin" "$fixture/.claude" "$fixture/.rig/memory/install-baseline.blobs"
  cp "$REPO_ROOT/templates/project/bin/rig" "$fixture/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$fixture/bin/rig-path.py"
  chmod +x "$fixture/bin/rig"
  git -C "$fixture" init -q
  python3 - "$fixture" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]
blob_dir = os.path.join(root, ".rig", "memory", "install-baseline.blobs")


def digest(payload):
    return hashlib.sha256(payload).hexdigest()


def blob(payload):
    value = digest(payload)
    open(os.path.join(blob_dir, value), "wb").write(payload)
    return value


before = b'{\n    "user": true\n}\n'
after = b'{\n  "user": true,\n  "rigHooks": {\n    "PreToolUse": []\n  }\n}\n'
current = (
    b'{\n    "user": true,\n    "userAdded": 1,\n'
    b'    "rigHooks": {\n        "PreToolUse": []\n    }\n}\n'
)
open(os.path.join(root, ".claude", "settings.json"), "wb").write(current)
before_blob = blob(before)
after_blob = blob(after)
baseline = {
    "schema_version": 1, "baseline": "complete", "complete": True,
    "paths": {},
    "merged_configs": {
        ".claude/settings.json": {
            "before": {"state": "file", "sha256": before_blob, "mode": "644",
                       "size": len(before)},
            "before_blob": before_blob,
            "after": {"state": "file", "sha256": digest(after), "mode": "644",
                      "size": len(after)},
            "after_blob": after_blob,
        },
    },
}
manifest = {"schema_version": 1, "entries": {}, "merged_configs": {
    ".claude/settings.json": {"owner": "rig", "sha256": digest(after)},
}}
memory = os.path.join(root, ".rig", "memory")
open(os.path.join(memory, "install-baseline.json"), "w").write(
    json.dumps(baseline, indent=2))
open(os.path.join(memory, ".rig-manifest.json"), "w").write(
    json.dumps(manifest, indent=2))
PY
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$fixture"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  plan_hash="$(printf '%s' "$output" | confirmation_hash)"
  run python3 - "$output" <<'PY'
import json, sys
doc = json.loads(sys.argv[1])
row = {r["path"]: r for r in doc["plan"]["rows"]}[".claude/settings.json"]
assert (row["action"], row["reason"]) == (
    "restore", "merged-config-unmerge"), row
assert row["current"]["state"] == "file", row
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run bash -c 'cd "$1" && bin/rig uninstall --json --confirm "$2"' _ "$fixture" "$plan_hash"
  cli_status="$status"
  run python3 - "$fixture" "$output" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]
doc = json.loads(sys.argv[2])
assert doc["ok"] is True, doc
executed = {item["path"]: item for item in doc["executed"]}
row = executed[".claude/settings.json"]
assert (row["action"], row["reason"]) == (
    "restore", "merged-config-unmerge"), row
assert row.get("restored") is True, row
path = os.path.join(root, ".claude", "settings.json")
raw = open(path, "rb").read()
assert json.loads(raw) == {"user": True, "userAdded": 1}, raw
text = raw.decode()
assert '\n    "user": true,' in text, text
assert '\n    "userAdded": 1' in text, text
assert "rigHooks" not in text, text
assert os.path.isfile(row["quarantined"]), row
assert hashlib.sha256(open(row["quarantined"], "rb").read()).hexdigest() != hashlib.sha256(raw).hexdigest()
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
}

@test "confirm surgically unmerges an edited TOML merged config keeping user keys" {
  fixture="$BATS_TEST_TMPDIR/confirm-toml-unmerge"
  mkdir -p "$fixture/bin" "$fixture/.codex" "$fixture/.rig/memory/install-baseline.blobs"
  cp "$REPO_ROOT/templates/project/bin/rig" "$fixture/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$fixture/bin/rig-path.py"
  chmod +x "$fixture/bin/rig"
  git -C "$fixture" init -q
  python3 - "$fixture" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]
blob_dir = os.path.join(root, ".rig", "memory", "install-baseline.blobs")


def digest(payload):
    return hashlib.sha256(payload).hexdigest()


def blob(payload):
    value = digest(payload)
    open(os.path.join(blob_dir, value), "wb").write(payload)
    return value


before = b'# user note\n[user]\nkey = 1\n'
after = (
    b'project_doc_fallback_filenames = ["CLAUDE.md"]\n\n'
    b'# user note\n[user]\nkey = 1\n'
)
current = (
    b'user_added = true\n'
    b'project_doc_fallback_filenames = ["CLAUDE.md"]\n\n'
    b'# user note\n[user]\nkey = 1\nother = 2\n'
)
open(os.path.join(root, ".codex", "config.toml"), "wb").write(current)
before_blob = blob(before)
after_blob = blob(after)
baseline = {
    "schema_version": 1, "baseline": "complete", "complete": True,
    "paths": {},
    "merged_configs": {
        ".codex/config.toml": {
            "before": {"state": "file", "sha256": before_blob, "mode": "644",
                       "size": len(before)},
            "before_blob": before_blob,
            "after": {"state": "file", "sha256": digest(after), "mode": "644",
                      "size": len(after)},
            "after_blob": after_blob,
        },
    },
}
manifest = {"schema_version": 1, "entries": {}, "merged_configs": {
    ".codex/config.toml": {"owner": "rig", "sha256": digest(after)},
}}
memory = os.path.join(root, ".rig", "memory")
open(os.path.join(memory, "install-baseline.json"), "w").write(
    json.dumps(baseline, indent=2))
open(os.path.join(memory, ".rig-manifest.json"), "w").write(
    json.dumps(manifest, indent=2))
PY
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$fixture"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  plan_hash="$(printf '%s' "$output" | confirmation_hash)"
  run bash -c 'cd "$1" && bin/rig uninstall --json --confirm "$2"' _ "$fixture" "$plan_hash"
  cli_status="$status"
  run python3 - "$fixture" "$output" <<'PY'
import json, os, sys
root = sys.argv[1]
doc = json.loads(sys.argv[2])
assert doc["ok"] is True, doc
executed = {item["path"]: item for item in doc["executed"]}
row = executed[".codex/config.toml"]
assert (row["action"], row["reason"]) == (
    "restore", "merged-config-unmerge"), row
text = open(os.path.join(root, ".codex", "config.toml")).read()
assert "project_doc_fallback_filenames" not in text, text
assert "user_added = true" in text, text
assert "# user note" in text, text
assert "[user]\nkey = 1\nother = 2" in text, text
assert os.path.isfile(row["quarantined"]), row
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
}

@test "confirm removes emptied Rig-created directories bottom-up and keeps user files" {
  fixture="$BATS_TEST_TMPDIR/confirm-dirs"
  mkdir -p "$fixture/bin" "$fixture/rigdir/nested" "$fixture/shared" \
    "$fixture/preserved" "$fixture/.rig/memory"
  cp "$REPO_ROOT/templates/project/bin/rig" "$fixture/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$fixture/bin/rig-path.py"
  chmod +x "$fixture/bin/rig"
  git -C "$fixture" init -q
  printf 'a' > "$fixture/rigdir/a.txt"
  printf 'b' > "$fixture/rigdir/nested/b.txt"
  printf 'rig' > "$fixture/shared/rig.txt"
  printf 'mine' > "$fixture/shared/user.txt"
  printf 'rig' > "$fixture/preserved/rig.txt"
  python3 - "$fixture" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]


def sha(rel):
    return hashlib.sha256(open(os.path.join(root, rel), "rb").read()).hexdigest()


def entry(rel):
    raw = open(os.path.join(root, rel), "rb").read()
    return {
        "before": {"state": "absent"},
        "after": {"state": "file", "sha256": hashlib.sha256(raw).hexdigest(),
                  "size": len(raw), "mode": "644"},
    }


def directory(rel):
    return {
        "before": {"state": "absent"},
        "after": {"state": "dir", "mode": "755"},
    }


files = ("rigdir/a.txt", "rigdir/nested/b.txt", "shared/rig.txt",
         "shared/user.txt", "preserved/rig.txt")
paths = {
    "rigdir": directory("rigdir"),
    "shared": directory("shared"),
    "preserved": {"before": {"state": "dir", "mode": "755"},
                  "after": {"state": "dir", "mode": "755"}},
}
entries = {}
for rel in files:
    paths[rel] = entry(rel)
    entries[rel] = {"owner": "rig", "sha256": sha(rel)}
entries["shared/user.txt"]["owner"] = "user"
baseline = {"schema_version": 1, "baseline": "complete", "complete": True,
            "paths": paths}
memory = os.path.join(root, ".rig", "memory")
open(os.path.join(memory, "install-baseline.json"), "w").write(
    json.dumps(baseline, indent=2))
open(os.path.join(memory, ".rig-manifest.json"), "w").write(
    json.dumps({"schema_version": 1, "entries": entries}, indent=2))
PY
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$fixture"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  plan_hash="$(printf '%s' "$output" | confirmation_hash)"
  run python3 - "$output" <<'PY'
import json, sys
doc = json.loads(sys.argv[1])
rows = {row["path"]: row for row in doc["plan"]["rows"]}
for path in ("rigdir", "rigdir/nested"):
    assert (rows[path]["action"], rows[path]["reason"]) == (
        "delete", "rig-created-dir"), rows.get(path)
assert (rows["shared"]["action"], rows["shared"]["reason"]) == (
    "keep", "shared-directory"), rows.get("shared")
assert (rows["preserved"]["action"], rows["preserved"]["reason"]) == (
    "keep", "shared-directory"), rows.get("preserved")
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run bash -c 'cd "$1" && bin/rig uninstall --json --confirm "$2"' _ "$fixture" "$plan_hash"
  cli_status="$status"
  run python3 - "$fixture" "$output" <<'PY'
import json, os, sys
root = sys.argv[1]
doc = json.loads(sys.argv[2])
assert doc["ok"] is True, doc
executed = {item["path"]: item for item in doc["executed"]}
for path in ("rigdir", "rigdir/nested"):
    row = executed[path]
    assert (row["action"], row["reason"]) == (
        "delete", "rig-created-dir"), row
    assert row.get("removed") is True, row
    assert os.path.lexists(row["quarantined"]), row
    assert not os.path.lexists(os.path.join(root, path)), path
assert os.path.isfile(os.path.join(root, "shared", "user.txt"))
assert not os.path.exists(os.path.join(root, "shared", "rig.txt"))
assert os.path.isdir(os.path.join(root, "shared"))
assert os.path.isdir(os.path.join(root, "preserved"))
assert not os.path.exists(os.path.join(root, "preserved", "rig.txt"))
assert os.path.isdir(os.path.join(root, ".git"))
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
}

@test "confirm --keep-data preserves the shipped runtime prefixes and quarantines the rest" {
  fixture="$BATS_TEST_TMPDIR/confirm-keepdata"
  mkdir -p "$fixture/bin" "$fixture/.rig/memory/sessions" \
    "$fixture/.rig/memory/.rig-watch" "$fixture/.rig/memory/tips"
  cp "$REPO_ROOT/templates/project/bin/rig" "$fixture/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$fixture/bin/rig-path.py"
  chmod +x "$fixture/bin/rig"
  git -C "$fixture" init -q
  printf 'session record' > "$fixture/.rig/memory/sessions/session-1.json"
  printf '{"pid": 1}\n' > "$fixture/.rig/memory/.rig-watch/1.json"
  printf 'tip\n' > "$fixture/.rig/memory/tips/delivered"
  printf 'rig command\n' > "$fixture/.claude-command.md"
  python3 - "$fixture" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]
runtime = (
    ".rig/memory/sessions/session-1.json",
    ".rig/memory/.rig-watch/1.json",
    ".rig/memory/tips/delivered",
)
removable = ".claude-command.md"


def sha(rel):
    return hashlib.sha256(open(os.path.join(root, rel), "rb").read()).hexdigest()


paths, entries = {}, {}
for rel in runtime + (removable,):
    raw = open(os.path.join(root, rel), "rb").read()
    paths[rel] = {
        "before": {"state": "absent"},
        "after": {"state": "file", "sha256": hashlib.sha256(raw).hexdigest(),
                  "size": len(raw), "mode": "644"},
    }
    entries[rel] = {"owner": "rig", "sha256": hashlib.sha256(raw).hexdigest()}
baseline = {"schema_version": 1, "baseline": "complete", "complete": True,
            "paths": paths}
memory = os.path.join(root, ".rig", "memory")
open(os.path.join(memory, "install-baseline.json"), "w").write(
    json.dumps(baseline, indent=2))
open(os.path.join(memory, ".rig-manifest.json"), "w").write(
    json.dumps({"schema_version": 1, "entries": entries}, indent=2))
PY
  run bash -c 'cd "$1" && bin/rig uninstall --keep-data --json' _ "$fixture"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  plan_hash="$(printf '%s' "$output" | confirmation_hash)"
  run bash -c 'cd "$1" && bin/rig uninstall --keep-data --json --confirm "$2"' _ "$fixture" "$plan_hash"
  cli_status="$status"
  run python3 - "$fixture" "$output" <<'PY'
import json, os, sys
root = sys.argv[1]
doc = json.loads(sys.argv[2])
assert doc["ok"] is True, doc
assert doc["keep_data"] is True, doc
executed = {item["path"]: item for item in doc["executed"]}
for rel in (".rig/memory/sessions/session-1.json",
            ".rig/memory/.rig-watch/1.json",
            ".rig/memory/tips/delivered"):
    assert rel not in executed, (rel, executed.get(rel))
    assert os.path.isfile(os.path.join(root, rel)), rel
row = executed[".claude-command.md"]
assert (row["action"], row["reason"]) == ("delete", "rig-owned-unchanged"), row
assert not os.path.exists(os.path.join(root, ".claude-command.md"))
assert os.path.isfile(row["quarantined"]), row
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
}

@test "confirm on the stealth fixture quarantines under the external rig tree and keeps unbaselined hooks" {
  fixture="$BATS_TEST_TMPDIR/confirm-stealth"
  copy_uninstall_fixture "$STEALTH_PROJECT" "$STEALTH_EXTERNAL" "$fixture"
  project="$fixture/project"
  rig="$fixture/rig"
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$project"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  plan_hash="$(printf '%s' "$output" | confirmation_hash)"
  run bash -c 'cd "$1" && bin/rig uninstall --json --confirm "$2"' _ "$project" "$plan_hash"
  cli_status="$status"
  run python3 - "$project" "$rig" "$output" <<'PY'
import json, os, sys
project, rig = sys.argv[1:3]
doc = json.loads(sys.argv[3])
assert doc["ok"] is True, doc
assert os.path.realpath(doc["quarantine"]["base"]) == os.path.realpath(rig)
executed = {item["path"]: item for item in doc["executed"]}
assert executed[".claude/commands/rig-execute.md"]["action"] == "delete"
assert not os.path.exists(os.path.join(project, ".claude", "commands", "rig-execute.md"))
for hook in ("commit-msg", "filter-commit-message-inplace.sh",
             "post-commit", "post-merge", "pre-commit"):
    path = ".git/hooks/" + hook
    assert path not in executed, path
    assert os.path.isfile(os.path.join(project, path)), path
    row = next(r for r in doc["plan"]["rows"] if r["path"] == path)
    assert (row["action"], row["reason"]) == ("keep", "unbaselined"), row
# `.rig/VIBE.md` is now in the baseline touch set, so the confirmed stealth
# uninstall removes it from the external rig root into quarantine.
vibe = os.path.join(rig, "VIBE.md")
assert ".rig/VIBE.md" in executed, sorted(executed)
vibe_entry = executed[".rig/VIBE.md"]
assert (vibe_entry["action"], vibe_entry["reason"]) == (
    "delete", "rig-owned-unchanged"), vibe_entry
assert not os.path.exists(vibe), vibe
assert os.path.isfile(vibe_entry["quarantined"]), vibe_entry
assert os.path.realpath(vibe_entry["quarantined"]).startswith(
    os.path.join(os.path.realpath(rig), ".rig-backup", ".quarantine")), vibe_entry
assert os.path.isfile(os.path.join(rig, "processes", "SHIP_WORKFLOW.md")) is False
assert ".rig/processes/SHIP_WORKFLOW.md" in executed
entry = executed[".rig/processes/SHIP_WORKFLOW.md"]
assert entry["quarantined"].startswith(os.path.join(doc["quarantine"]["dir"], "uninstall", ".rig")), entry
assert os.path.isfile(entry["quarantined"]), entry
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 0 ] || { echo "cli exit was $cli_status"; return 1; }
}

@test "quarantine restore defaults to the bases recorded by an external uninstall stash" {
  fixture="$BATS_TEST_TMPDIR/confirm-restore-bases"
  copy_uninstall_fixture "$PROJECT" "$EXTERNAL" "$fixture"
  project="$fixture/project"
  rig="$fixture/rig"
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$project"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  plan_hash="$(printf '%s' "$output" | confirmation_hash)"
  run bash -c 'cd "$1" && bin/rig uninstall --json --confirm "$2"' _ "$project" "$plan_hash"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  stamp="$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["quarantine"]["stamp"])')"
  manifest="$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["quarantine"]["manifest"])')"
  [ -n "$stamp" ]
  [ -f "$manifest" ]

  # The uninstall plan moves bin/rig itself, so use a helper copy outside the
  # planned tree to exercise the installed CLI after the confirmed run.
  mkdir -p "$project/.restore-bin"
  cp "$REPO_ROOT/templates/project/bin/rig" "$project/.restore-bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$project/.restore-bin/rig-path.py"
  chmod +x "$project/.restore-bin/rig"

  run bash -c 'cd "$1" && ./.restore-bin/rig upgrade quarantine restore "$2" --dry-run --json' \
    _ "$project" "$stamp"
  cli_status="$status"
  run python3 - "$manifest" "$project" "$rig" "$output" <<'PY'
import json, os, sys
manifest_path, project, rig = sys.argv[1:4]
doc = json.loads(sys.argv[4])
manifest = json.load(open(manifest_path))
entries = manifest["entries"]
assert doc["dry_run"] is True, doc
expected_restore = {entry["path"] for entry in entries
                    if not os.path.lexists(entry["path"])}
assert expected_restore, "fixture has no quarantined paths to restore"
assert set(doc["would_restore"]) == expected_restore, (
    sorted(expected_restore - set(doc["would_restore"])))
for refused in doc["refused"]:
    # Only entries whose destination exists again (restored rows) may refuse;
    # nothing may be refused as outside the recorded bases.
    assert refused["reason"] == "destination exists again; left quarantined", refused
    assert os.path.lexists(refused["path"]), refused
assert len(doc["would_restore"]) >= 80, len(doc["would_restore"])
assert doc["ok"] is False, doc
bases = {os.path.realpath(value) for value in manifest["bases"]}
assert os.path.realpath(project) in bases, bases
assert os.path.realpath(rig) in bases, bases
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$cli_status" -eq 3 ] || { echo "cli exit was $cli_status"; return 1; }

  # A tampered manifest naming an arbitrary root is refused, not widened.
  python3 - "$manifest" <<'PY'
import json, sys
path = sys.argv[1]
document = json.load(open(path))
document["bases"] = ["/"]
open(path, "w").write(json.dumps(document, indent=2, sort_keys=True) + "\n")
PY
  run bash -c 'cd "$1" && ./.restore-bin/rig upgrade quarantine restore "$2" --dry-run --json' \
    _ "$project" "$stamp"
  [ "$status" -eq 69 ]
}

@test "symlink plans stay refused and untouched, and docs make no symlink-restore claim" {
  fixture="$BATS_TEST_TMPDIR/confirm-symlink"
  mkdir -p "$fixture/bin" "$fixture/.rig/memory"
  cp "$REPO_ROOT/templates/project/bin/rig" "$fixture/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$fixture/bin/rig-path.py"
  chmod +x "$fixture/bin/rig"
  git -C "$fixture" init -q
  ln -s "current-target" "$fixture/linked.txt"
  python3 - "$fixture" <<'PY'
import json, os, sys
root = sys.argv[1]
baseline = {
    "schema_version": 1, "baseline": "complete", "complete": True,
    "paths": {
        "linked.txt": {
            "before": {"state": "symlink", "target": "before-target"},
            "after": {"state": "symlink", "target": "current-target"},
        }
    },
}
manifest = {"schema_version": 1, "entries": {
    "linked.txt": {"owner": "rig", "sha256": "0" * 64},
}}
memory = os.path.join(root, ".rig", "memory")
open(os.path.join(memory, "install-baseline.json"), "w").write(
    json.dumps(baseline, indent=2))
open(os.path.join(memory, ".rig-manifest.json"), "w").write(
    json.dumps(manifest, indent=2))
PY
  run bash -c 'cd "$1" && bin/rig uninstall --json' _ "$fixture"
  [ "$status" -eq 3 ]
  dry_output="$output"
  plan_hash="$(printf '%s' "$dry_output" | confirmation_hash)"
  [ -n "$plan_hash" ]
  run python3 - "$dry_output" <<'PY'
import json, sys
doc = json.loads(sys.argv[1])
rows = {row["path"]: row for row in doc["plan"]["rows"]}
row = rows["linked.txt"]
assert (row["action"], row["reason"]) == ("refuse", "symlink"), row
assert doc["ok"] is False, doc
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run bash -c 'cd "$1" && bin/rig uninstall --json --confirm "$2"' _ "$fixture" "$plan_hash"
  [ "$status" -eq 3 ]
  [ -L "$fixture/linked.txt" ]
  [ "$(readlink "$fixture/linked.txt")" = "current-target" ]
  [ ! -e "$fixture/.rig-backup" ]

  run python3 - "$REPO_ROOT" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
docs = (root / "docs/uninstall.md").read_text()
flat_docs = " ".join(docs.split())
changelog = (root / "CHANGELOG.md").read_text()
for forbidden in ("restore a recorded symlink target", "restore symlink targets"):
    assert forbidden not in docs, forbidden
assert "restore symlink targets" not in changelog
assert "restore symlink target" not in changelog
assert "symlink row" in flat_docs
assert "symlink rows stay refused" in changelog
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "#1114: global:codex resolves the AGENTS.md block under ~/.codex when CODEX_HOME is unset" {
  global_home="$BATS_TEST_TMPDIR/codex-global-home"
  mkdir -p "$global_home/.codex" "$global_home/.agents" \
    "$global_home/.rig/install-baselines"
  python3 - "$global_home" <<'PY'
import hashlib, json, os, sys
home = sys.argv[1]
text = (
    "user instructions\n"
    "<!-- rig:global-brain:start -->\n"
    "managed body\n"
    "<!-- rig:global-brain:end -->\n"
)
path = os.path.join(home, ".codex", "AGENTS.md")
raw = text.encode("utf-8")
open(path, "wb").write(raw)
body = b"managed body"
baseline = {
    "schema_version": 1,
    "baseline": "complete",
    "complete": True,
    "layer": "global",
    "host": "codex",
    "anchor": {
        "root": os.path.realpath(home),
        "rig_dir": None,
        "agents_root": os.path.realpath(os.path.join(home, ".codex")),
        "target": None,
    },
    "paths": {},
    "merged_configs": {},
    "agents_block": {
        "path": "AGENTS.md",
        "root": os.path.realpath(os.path.join(home, ".codex")),
        "before": {"state": "absent"},
        "after": {
            "state": "file",
            "sha256": hashlib.sha256(raw).hexdigest(),
            "size": len(raw),
            "mode": "644",
        },
        "body_sha256": hashlib.sha256(body).hexdigest(),
    },
}
manifest = {"schema_version": 1, "entries": {}}
open(os.path.join(home, ".rig", "install-baselines", "global-codex.json"),
     "w").write(json.dumps(baseline, indent=2))
open(os.path.join(home, ".agents", ".rig-global-manifest.json"),
     "w").write(json.dumps(manifest, indent=2))
PY

  run bash -c 'cd "$1" && env -u CODEX_HOME HOME="$2" bin/rig uninstall --layer global:codex --json' \
    _ "$PROJECT" "$global_home"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  dry_output="$output"
  plan_hash="$(printf '%s' "$dry_output" | confirmation_hash)"
  run python3 - "$dry_output" <<'PY'
import json, sys
doc = json.loads(sys.argv[1])
rows = {row["path"]: row for row in doc["plan"]["rows"]}
row = rows.get("AGENTS.md")
assert row is not None, doc["plan"]["rows"]
assert (row["action"], row["reason"]) == (
    "delete", "agents-block-remove"), row
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  run bash -c 'cd "$1" && env -u CODEX_HOME HOME="$2" bin/rig uninstall --layer global:codex --json --confirm "$3"' \
    _ "$PROJECT" "$global_home" "$plan_hash"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run python3 - "$global_home" "$output" <<'PY'
import json, os, sys
home = os.path.realpath(sys.argv[1])
doc = json.loads(sys.argv[2])
assert doc["ok"] is True, doc
assert not os.path.exists(os.path.join(home, ".codex", "AGENTS.md"))
executed = {item["path"]: item for item in doc["executed"]}
row = executed["AGENTS.md"]
assert (row["action"], row["reason"]) == (
    "delete", "agents-block-remove"), row
quarantine = os.path.join(home, ".rig-backup", ".quarantine")
assert row["quarantined"].startswith(quarantine), row
assert os.path.isfile(row["quarantined"]), row
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "#1139: global-layer confirm prints quarantine commands with --include-global" {
  global_home="$BATS_TEST_TMPDIR/global-claude-home"
  mkdir -p "$global_home/.claude" "$global_home/.rig/install-baselines"
  python3 - "$global_home" <<'PY'
import hashlib, json, os, sys
home = sys.argv[1]
path = os.path.join(home, ".claude", "VIBE.md")
raw = b"rig owned global file"
open(path, "wb").write(raw)
digest = hashlib.sha256(raw).hexdigest()
baseline = {
    "schema_version": 1,
    "baseline": "complete",
    "complete": True,
    "layer": "global",
    "host": "claude",
    "anchor": {
        "root": os.path.realpath(os.path.join(home, ".claude")),
        "rig_dir": None,
        "agents_root": None,
        "target": None,
    },
    "paths": {
        "VIBE.md": {
            "before": {"state": "absent"},
            "after": {
                "state": "file",
                "sha256": digest,
                "size": len(raw),
                "mode": "644",
            },
        }
    },
}
manifest = {"schema_version": 1, "entries": {
    "VIBE.md": {"owner": "rig", "sha256": digest},
}}
open(os.path.join(home, ".rig", "install-baselines", "global-claude.json"),
     "w").write(json.dumps(baseline, indent=2))
open(os.path.join(home, ".claude", ".rig-global-manifest.json"),
     "w").write(json.dumps(manifest, indent=2))
PY

  run bash -c 'cd "$1" && env -u CLAUDE_CONFIG_DIR HOME="$2" bin/rig uninstall --layer global:claude --json' \
    _ "$PROJECT" "$global_home"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  plan_hash="$(printf '%s' "$output" | confirmation_hash)"

  run bash -c 'cd "$1" && env -u CLAUDE_CONFIG_DIR HOME="$2" bin/rig uninstall --layer global:claude --confirm "$3"' \
    _ "$PROJECT" "$global_home" "$plan_hash"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Inspect with: rig upgrade quarantine list --include-global"* ]] || {
    echo "$output"; return 1; }
  stamp="$(printf '%s\n' "$output" | sed -n 's/^Restore with: rig upgrade quarantine restore \([0-9][0-9_]*\) --include-global$/\1/p')"
  [ -n "$stamp" ] || { echo "$output"; return 1; }

  # The printed flag actually reaches the global stash; the default project
  # search still fails closed with 69.
  run bash -c 'cd "$1" && env -u CLAUDE_CONFIG_DIR HOME="$2" bin/rig upgrade quarantine list --include-global --json' \
    _ "$PROJECT" "$global_home"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run python3 - "$stamp" "$output" <<'PY'
import json, sys
doc = json.loads(sys.argv[2])
assert any(stash["stamp"] == sys.argv[1] for stash in doc["stashes"]), doc["stashes"]
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run bash -c 'cd "$1" && env -u CLAUDE_CONFIG_DIR HOME="$2" bin/rig upgrade quarantine restore "$3" --include-global --dry-run --json' \
    _ "$PROJECT" "$global_home" "$stamp"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run bash -c 'cd "$1" && env -u CLAUDE_CONFIG_DIR HOME="$2" bin/rig upgrade quarantine restore "$3" --dry-run' \
    _ "$PROJECT" "$global_home" "$stamp"
  [ "$status" -eq 69 ] || { echo "$output"; return 1; }

  run python3 - "$REPO_ROOT" <<'PY'
import pathlib, sys
docs = (pathlib.Path(sys.argv[1]) / "docs/uninstall.md").read_text()
flat = " ".join(docs.split())
assert "rig upgrade quarantine list --include-global" in flat, flat
assert "rig upgrade quarantine restore <stamp> --include-global" in flat, flat
assert "exit `69`" in docs, docs
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "#1132: directory content hash covers symlinked subdirectories" {
  fixture="$BATS_TEST_TMPDIR/hash-symlink-fixture"
  mkdir -p "$fixture/bin" "$fixture/.rig" "$fixture/.rig-backup" \
    "$fixture/targets/a" "$fixture/targets/b"
  cp "$REPO_ROOT/templates/project/bin/rig" "$fixture/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$fixture/bin/rig-path.py"
  chmod +x "$fixture/bin/rig"
  git -C "$fixture" init -q
  printf 'a\n' > "$fixture/targets/a/file"
  printf 'b\n' > "$fixture/targets/b/file"
  python3 - "$fixture" <<'PY'
import os, sys, time
fixture = sys.argv[1]
base = os.path.join(fixture, ".rig-backup")
for days, pid in ((2, 4101), (1, 4102)):
    ident = time.strftime("%Y%m%d_%H%M%S",
                          time.localtime(time.time() - days * 86400)) + "_%d" % pid
    path = os.path.join(base, ident)
    os.makedirs(os.path.join(path, "real"))
    open(os.path.join(path, "real", "file.md"), "w").write("payload %d\n" % pid)
    if days == 2:
        os.symlink(os.path.join(fixture, "targets", "a"),
                   os.path.join(path, "linkdir"))
    stamp = time.time() - days * 86400
    os.utime(path, (stamp, stamp))
PY

  run bash -c 'cd "$1" && bin/rig upgrade backups prune --keep 1 --older-than 0s --confirm --json' \
    _ "$fixture"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  stamp="$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["stamp"])')"
  [ -n "$stamp" ] || { echo "$output"; return 1; }

  # Retarget the symlinked subdirectory inside the quarantined copy.
  run python3 - "$fixture" "$stamp" <<'PY'
import json, os, sys
fixture, stamp = sys.argv[1:3]
stamp_dir = os.path.join(fixture, ".rig-backup", ".quarantine", stamp)
doc = json.load(open(os.path.join(stamp_dir, "manifest.json")))
assert len(doc["entries"]) == 1, doc
entry = doc["entries"][0]
assert entry["category"] == "backup", entry
stored = os.path.join(stamp_dir, entry["stored_as"])
link = os.path.join(stored, "linkdir")
assert os.path.islink(link), (stored, os.listdir(stored))
os.unlink(link)
os.symlink(os.path.join(fixture, "targets", "b"), link)
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  run bash -c 'cd "$1" && bin/rig upgrade quarantine restore "$2" --dry-run --json' \
    _ "$fixture" "$stamp"
  [ "$status" -eq 3 ] || { echo "$output"; return 1; }
  run python3 - "$output" <<'PY'
import json, sys
doc = json.loads(sys.argv[1])
assert doc["ok"] is False, doc
assert any("hash does not match" in item["reason"] for item in doc["refused"]), doc["refused"]
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

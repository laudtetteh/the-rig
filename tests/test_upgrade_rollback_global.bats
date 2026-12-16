#!/usr/bin/env bats
#
# tests/test_upgrade_rollback_global.bats — global-layer completed-upgrade
# rollback (#721), enforcing the owner decision of 2026-12-15:
#   1. only the latest global report is eligible, with exact poststate;
#   2. any installed project may invoke --global when configured global roots
#      match exactly (origin is audit, not authorization);
#   3. backups referenced by a retained report stay live;
#   4. validation and restore run under the #926 global writer lock, write
#      through an #926 layer journal, and refuse the whole rollback if any
#      artifact, manifest pair, proof, or backup does not match.
#
# Run with: bats tests/test_upgrade_rollback_global.bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  TEST_PROJECT_B="$TEST_ROOT/project-b"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT/bin" "$TEST_PROJECT_B/bin"
  cp "$REPO_ROOT/templates/project/bin/rig" "$TEST_PROJECT/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$TEST_PROJECT/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig" "$TEST_PROJECT_B/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$TEST_PROJECT_B/bin/rig-path.py"
  chmod +x "$TEST_PROJECT/bin/rig" "$TEST_PROJECT_B/bin/rig"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
  git -C "$TEST_PROJECT_B" init -q
  git -C "$TEST_PROJECT_B" config user.email "test@example.com"
  git -C "$TEST_PROJECT_B" config user.name "Test"
  GLOBAL_REPORTS="$TEST_HOME/.rig/upgrade-reports"
  unset CLAUDE_CONFIG_DIR CODEX_HOME KITTY_WINDOW_ID GHOSTTY_RESOURCES_DIR TERM_PROGRAM
}

teardown() {
  chmod -R u+w "$TEST_ROOT" 2>/dev/null || true
  rm -rf "$TEST_ROOT"
}

run_global_installer() {
  local agents="$1" strategy="$2"
  shift 2
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only \
    --global-agent "$agents" --strategy "$strategy" "$@"
}

run_project_rig() {
  local project="$1" home="$2"
  shift 2
  run bash -c 'cd "$1" && shift && HOME_UNDER_TEST="$1" && shift && env HOME="$HOME_UNDER_TEST" "$PWD/bin/rig" "$@"' \
    _ "$project" "$home" "$@"
}

run_rig() {
  run_project_rig "$TEST_PROJECT" "$TEST_HOME" "$@"
}

_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

mode_of() {
  if stat -c '%a' "$1" >/dev/null 2>&1; then
    stat -c '%a' "$1"
  else
    stat -f '%Lp' "$1"
  fi
}

_age_file() {
  local path="$1" manifest="$2" rel="$3"
  printf '# aged fixture content for %s\n' "$rel" > "$path"
  local hash
  hash="$(_sha256 "$path")"
  python3 - "$manifest" "$hash" "$rel" <<'PYEOF'
import sys
manifest, digest, rel = sys.argv[1:4]
suffix = "  " + rel
out = []
for line in open(manifest):
    out.append("%s  %s\n" % (digest, rel) if line.rstrip("\n").endswith(suffix) else line)
open(manifest, "w").writelines(out)
PYEOF
}

age_claude_global() {
  _age_file "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md" \
    "$TEST_HOME/.claude/.rig-global-manifest" "skills/rig-review-basics/SKILL.md"
}

age_codex_global() {
  _age_file "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md" \
    "$TEST_HOME/.agents/.rig-global-manifest" ".agents/skills/rig-review-basics/SKILL.md"
}

_latest_global_report() {
  ls "$GLOBAL_REPORTS"/*.json 2>/dev/null | grep -v '/rollback_' | tail -1
}

_latest_global_id() {
  basename "$(_latest_global_report)" .json
}

_report_count() {
  ls "$GLOBAL_REPORTS"/*.json 2>/dev/null | wc -l | tr -d ' '
}

_real_global_upgrade() {
  local agents="${1:-both}"
  run_global_installer "$agents" merge
  [ "$status" -eq 0 ]
  if [ "$agents" = "both" ] || [ "$agents" = "claude" ]; then
    age_claude_global
  fi
  if [ "$agents" = "both" ] || [ "$agents" = "codex" ]; then
    age_codex_global
  fi
  run_global_installer "$agents" upgrade
  [ "$status" -eq 0 ]
}

# Seed a synthetic but shape-valid global report + metadata snapshot.
# Scenarios: retired, retired-mode-mismatch, retired-missing-backup,
#            interrupt, created-unproven, created-old-report.
_seed_synthetic_global() {
  local home="$1" scenario="$2" rid="${3:-20261210_120000_1001}"
  python3 - "$home" "$rid" "$scenario" <<'PYEOF'
import hashlib, json, os, sys

home, rid, scenario = sys.argv[1:4]
def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()

def write(path, data, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as handle:
        handle.write(data)
    os.chmod(path, mode)

claude = os.path.realpath(os.path.join(home, ".claude"))
codex = os.path.realpath(os.path.join(home, ".agents"))
codex_instr = os.path.realpath(os.path.join(home, ".codex"))
for root in (claude, codex, codex_instr):
    os.makedirs(root, exist_ok=True)
reports = os.path.realpath(os.path.join(home, ".rig", "upgrade-reports"))
snap = os.path.join(reports, rid + ".metadata")
os.makedirs(snap, exist_ok=True)

pre_plain = b"# pre manifest\n"
post_plain = b"# post manifest\n"
pre_meta = b'{"schema_version":1,"entries":{}}\n'
post_meta = b'{"schema_version":1,"entries":{}}\n'
if scenario == "created-unproven":
    created_hash = hashlib.sha256(b"created by upgrade\n").hexdigest()
    pre_meta = json.dumps({
        "schema_version": 1,
        "entries": {"skills/newly.md": {"owner": "rig", "type": "file", "sha256": created_hash}},
    }, sort_keys=True).encode() + b"\n"

snapshot_files = {}
for name in ("claude", "codex"):
    pre_m = os.path.join(snap, name, ".rig-global-manifest")
    pre_j = os.path.join(snap, name, ".rig-global-manifest.json")
    write(pre_m, pre_plain)
    write(pre_j, pre_meta)
    write(os.path.join(snap, name, ".rig-global-manifest.after"), post_plain)
    write(os.path.join(snap, name, ".rig-global-manifest.after.json"), post_meta)
    snapshot_files[name] = (pre_m, pre_j)

changes = []
if scenario in ("retired", "retired-mode-mismatch", "retired-missing-backup"):
    original = b"retired original\n"
    backup = os.path.join(claude, ".rig-backup", rid, "skills", "retired.md")
    if scenario != "retired-missing-backup":
        write(backup, original, 0o755)
    if scenario == "retired-mode-mismatch":
        os.chmod(backup, 0o644)
    changes.append({
        "provider_root": "claude",
        "operation": "deleted",
        "storage_root": claude,
        "path": "skills/retired.md",
        "before": {"hash": hashlib.sha256(original).hexdigest(), "mode": "755", "type": "file"},
        "after": {"hash": None, "mode": None, "type": "absent"},
        "backup_path": backup,
    })
elif scenario == "interrupt":
    keep = os.path.join(claude, "skills", "keep.md")
    write(keep, b"post upgrade\n")
    keep_backup = os.path.join(claude, ".rig-backup", rid, "skills", "keep.md")
    write(keep_backup, b"pre upgrade\n")
    old_bytes = b"retired old\n"
    old_backup = os.path.join(claude, ".rig-backup", rid, "skills", "retired", "old.md")
    write(old_backup, old_bytes, 0o755)
    os.makedirs(os.path.join(claude, "skills", "retired"), exist_ok=True)
    changes.append({
        "provider_root": "claude",
        "operation": "modified",
        "storage_root": claude,
        "path": "skills/keep.md",
        "before": {"hash": hashlib.sha256(b"pre upgrade\n").hexdigest(), "mode": "644", "type": "file"},
        "after": {"hash": hashlib.sha256(b"post upgrade\n").hexdigest(), "mode": "644", "type": "file"},
        "backup_path": keep_backup,
    })
    changes.append({
        "provider_root": "claude",
        "operation": "deleted",
        "storage_root": claude,
        "path": "skills/retired/old.md",
        "before": {"hash": hashlib.sha256(old_bytes).hexdigest(), "mode": "755", "type": "file"},
        "after": {"hash": None, "mode": None, "type": "absent"},
        "backup_path": old_backup,
    })
elif scenario in ("created-unproven", "created-old-report"):
    target = os.path.join(claude, "skills", "newly.md")
    write(target, b"created by upgrade\n")
    change = {
        "provider_root": "claude",
        "operation": "created",
        "storage_root": claude,
        "path": "skills/newly.md",
        "before": {"hash": None, "mode": None, "type": "absent"},
        "after": {"hash": hashlib.sha256(b"created by upgrade\n").hexdigest(),
                  "mode": "644", "type": "file"},
        "absent_before": True,
    }
    if scenario == "created-unproven":
        change["absence_proof"] = "lstat"
    changes.append(change)

roots = {}
for name, root in (("claude", claude), ("codex", codex)):
    pre_m, pre_j = snapshot_files[name]
    cur_m = os.path.join(root, ".rig-global-manifest")
    cur_j = cur_m + ".json"
    write(cur_m, post_plain)
    write(cur_j, post_meta)
    record = {
        "path": root,
        "selected": name == "claude",
        "artifact_count": sum(1 for c in changes if c["provider_root"] == name),
        "manifest": {
            "path": cur_m,
            "metadata_path": cur_j,
            "before": sha(pre_m),
            "after": sha(cur_m),
            "metadata_before": sha(pre_j),
            "metadata_after": sha(cur_j),
        },
    }
    if name == "codex":
        record["instruction_root"] = codex_instr
    roots[name] = record

document = {
    "schema": "https://the-rig.dev/schemas/upgrade-report/v1",
    "schema_version": 1,
    "layer": "global",
    "rollback_id": rid,
    "mode": "classic",
    "status": "success",
    "origin_project": {"target": None, "invoked_from": home, "rig_dir": None},
    "provider_selection": ["claude"],
    "version": {"before": "1.0.0", "after": "1.1.0"},
    "roots": roots,
    "metadata": {"snapshot_dir": snap},
    "changes": changes,
}
write(os.path.join(reports, rid + ".json"),
      json.dumps(document, indent=2, sort_keys=True).encode() + b"\n", 0o600)
PYEOF
}

# ── Happy paths: Claude and Codex roots, dry-run purity ──────────────────────

@test "global rollback: restores Claude and Codex roots and both manifest pairs" {
  _real_global_upgrade both
  local id claude_post codex_post claude_before codex_before
  id="$(_latest_global_id)"
  claude_post="$(_sha256 "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md")"
  codex_post="$(_sha256 "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md")"
  claude_before="$(_sha256 "$TEST_HOME/.claude/.rig-global-manifest")"
  codex_before="$(_sha256 "$TEST_HOME/.agents/.rig-global-manifest")"

  run_rig upgrade rollback --global --id "$id" --confirm "$id" --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is True and d["complete"] is True, d
assert d["layer"] == "global", d
assert sorted(d["restored"]) == [
    ".agents/skills/rig-review-basics/SKILL.md",
    "skills/rig-review-basics/SKILL.md",
], d["restored"]
assert len(d["metadata_restored"]) == 4, d["metadata_restored"]
assert d["refused"] == [] and d["failed"] == [], d
assert d["rollback_report"] and "rollback_" in d["rollback_report"], d
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]

  [ "$(_sha256 "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md")" != "$claude_post" ]
  [ "$(_sha256 "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md")" != "$codex_post" ]
  [ "$(_sha256 "$TEST_HOME/.claude/.rig-global-manifest")" != "$claude_before" ]
  [ "$(_sha256 "$TEST_HOME/.agents/.rig-global-manifest")" != "$codex_before" ]
  grep -q "aged fixture content" "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md"
  grep -q "aged fixture content" "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md"
  [ ! -e "$TEST_HOME/.rig-backup/.layer-in-progress" ]
}

@test "global rollback: dry-run writes nothing, opens no journal, and reports the plan" {
  _real_global_upgrade claude
  local id before_tree after_tree
  id="$(_latest_global_id)"
  before_tree="$(cd "$TEST_HOME" && find . -print | sort | while IFS= read -r p; do
    if [ -f "$p" ]; then printf '%s %s\n' "$p" "$(_sha256 "$p")"; else printf '%s\n' "$p"; fi
  done)"

  run_rig upgrade rollback --global --last --dry-run --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is True and d["dry_run"] is True, d
assert d["layer"] == "global", d
assert [i["path"] for i in d["would_restore"]] == ["skills/rig-review-basics/SKILL.md"], d
assert d["refused"] == [], d
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]

  after_tree="$(cd "$TEST_HOME" && find . -print | sort | while IFS= read -r p; do
    if [ -f "$p" ]; then printf '%s %s\n' "$p" "$(_sha256 "$p")"; else printf '%s\n' "$p"; fi
  done)"
  [ "$before_tree" = "$after_tree" ]
  [ ! -e "$TEST_HOME/.rig-backup/.layer-in-progress" ]
  [ ! -e "$TEST_HOME/.claude/.rig-backup/.in-progress" ]
}

# ── Decision rule 1: latest report only, exact poststate ─────────────────────

@test "global rollback: an older global report is refused even for --id" {
  mkdir -p "$GLOBAL_REPORTS"
  _seed_synthetic_global "$TEST_HOME" retired 20261210_120000_1001
  _seed_synthetic_global "$TEST_HOME" retired 20261210_120000_1002
  run_rig upgrade rollback --global --id 20261210_120000_1001 \
    --confirm 20261210_120000_1001 --json
  [ "$status" -eq 69 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False and "not the latest" in d["error"], d
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
}

@test "global rollback: a conflicting later-project edit refuses the whole rollback" {
  _real_global_upgrade both
  local id reports_before
  id="$(_latest_global_id)"
  reports_before="$(_report_count)"
  local codex_hash
  codex_hash="$(_sha256 "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md")"
  printf '\n# later edit by another project\n' >> "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md"
  local edited_hash claude_manifest codex_manifest
  edited_hash="$(_sha256 "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md")"
  claude_manifest="$(_sha256 "$TEST_HOME/.claude/.rig-global-manifest")"
  codex_manifest="$(_sha256 "$TEST_HOME/.agents/.rig-global-manifest")"

  run_rig upgrade rollback --global --last --confirm "$id" --json
  [ "$status" -eq 3 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False and d["restored"] == [] and d["deleted"] == [], d
reasons = [(r["path"], r["reason"]) for r in d["refused"]]
assert any(p == "skills/rig-review-basics/SKILL.md" and "edited since" in r for p, r in reasons), reasons
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]

  [ "$(_sha256 "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md")" = "$edited_hash" ]
  [ "$(_sha256 "$TEST_HOME/.claude/.rig-global-manifest")" = "$claude_manifest" ]
  [ "$(_sha256 "$TEST_HOME/.agents/.rig-global-manifest")" = "$codex_manifest" ]
  [ "$(_sha256 "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md")" = "$codex_hash" ]
  [ "$(_report_count)" = "$reports_before" ]
}

@test "global rollback: a manifest pair digest mismatch refuses the whole rollback" {
  _real_global_upgrade both
  local id file_hash
  id="$(_latest_global_id)"
  file_hash="$(_sha256 "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md")"
  printf '\n' >> "$TEST_HOME/.claude/.rig-global-manifest.json"

  run_rig upgrade rollback --global --last --confirm "$id" --json
  [ "$status" -eq 3 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False and d["restored"] == [] and d["deleted"] == [], d
why = " ".join(r["reason"] for r in d["refused"])
assert "manifest digest differs" in why, d["refused"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ "$(_sha256 "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md")" = "$file_hash" ]
}

# ── Decision rule 2: roots must match; origin is audit only ──────────────────

@test "global rollback: a moved global root refuses before touching anything" {
  _real_global_upgrade claude
  local id
  id="$(_latest_global_id)"
  mv "$TEST_HOME/.claude" "$TEST_HOME/.claude-moved"
  run env CLAUDE_CONFIG_DIR="$TEST_HOME/.claude-moved" bash -c \
    'cd "$1" && shift && HOME_UNDER_TEST="$1" && shift && env HOME="$HOME_UNDER_TEST" "$PWD/bin/rig" "$@"' \
    _ "$TEST_PROJECT" "$TEST_HOME" \
    upgrade rollback --global --last --confirm "$id" --json
  [ "$status" -eq 69 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False and "different claude root" in d["error"], d
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  grep -q "name: rig-review-basics" "$TEST_HOME/.claude-moved/skills/rig-review-basics/SKILL.md"
  [ ! -e "$TEST_HOME/.claude" ]
}

@test "global rollback: a different project may roll back when global roots match" {
  mkdir -p "$TEST_ROOT/origin"
  run bash -c 'cd "$1" && env HOME="$2" bash "$3" --global-only --global-agent claude --strategy merge' \
    _ "$TEST_ROOT/origin" "$TEST_HOME" "$INSTALLER"
  [ "$status" -eq 0 ]
  age_claude_global
  run bash -c 'cd "$1" && env HOME="$2" bash "$3" --global-only --global-agent claude --strategy upgrade' \
    _ "$TEST_ROOT/origin" "$TEST_HOME" "$INSTALLER"
  [ "$status" -eq 0 ]
  local id
  id="$(_latest_global_id)"

  run_project_rig "$TEST_PROJECT_B" "$TEST_HOME" \
    upgrade rollback --global --id "$id" --confirm "$id" --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is True and d["layer"] == "global", d
assert d["restored"] == ["skills/rig-review-basics/SKILL.md"], d
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  grep -q "aged fixture content" "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md"
}

# ── Decision rule 3: referenced global backups stay live ─────────────────────

@test "global rollback: retention does not prune a backup a retained global report references" {
  _real_global_upgrade claude
  local id
  id="$(_latest_global_id)"
  run_rig upgrade backups prune --base "$TEST_HOME/.claude" \
    --keep 1 --older-than 0s --dry-run --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
rid = sys.argv[1]
entry = [e for e in d["plan"] if os.path.basename(e["path"]) == rid]
assert entry, d["plan"]
assert entry[0]["decision"] == "exempt", entry[0]
assert "rollback_id" in entry[0]["reason"], entry[0]
print("ok")
' "$id" <<< "$output"
  [ "$output" = "ok" ]
  [ -d "$TEST_HOME/.claude/.rig-backup/$id" ]
}

# ── Decision rule 4/5: backup proof, symlinks, retired files ─────────────────

@test "global rollback: a symlinked backup refuses the whole rollback" {
  _real_global_upgrade claude
  local id report backup real_copy file_hash reports_before
  id="$(_latest_global_id)"
  report="$(_latest_global_report)"
  file_hash="$(_sha256 "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md")"
  reports_before="$(_report_count)"
  backup="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
print(d["changes"][0]["backup_path"])
' "$report")"
  real_copy="$TEST_ROOT/real-backup-copy"
  mv "$backup" "$real_copy"
  ln -s "$real_copy" "$backup"

  run_rig upgrade rollback --global --last --confirm "$id" --json
  [ "$status" -eq 3 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False and d["restored"] == [], d
assert any("symlink" in r["reason"] for r in d["refused"]), d["refused"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ "$(_sha256 "$TEST_HOME/.claude/skills/rig-review-basics/SKILL.md")" = "$file_hash" ]
  [ "$(_report_count)" = "$reports_before" ]
}

@test "global rollback: a retired file is restored with its original bytes and mode" {
  _seed_synthetic_global "$TEST_HOME" retired 20261210_120000_1001
  run_rig upgrade rollback --global --last --confirm 20261210_120000_1001 --json
  [ "$status" -eq 0 ]
  [ -f "$TEST_HOME/.claude/skills/retired.md" ]
  [ "$(cat "$TEST_HOME/.claude/skills/retired.md")" = "retired original" ]
  [ "$(mode_of "$TEST_HOME/.claude/skills/retired.md")" = "755" ]
}

@test "global rollback: a missing retired-file backup refuses the whole rollback" {
  _seed_synthetic_global "$TEST_HOME" retired-missing-backup 20261210_120000_1001
  local manifest_hash
  manifest_hash="$(_sha256 "$TEST_HOME/.claude/.rig-global-manifest")"
  run_rig upgrade rollback --global --last --confirm 20261210_120000_1001 --json
  [ "$status" -eq 3 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False and d["restored"] == [], d
assert any("backup" in r["reason"] for r in d["refused"]), d["refused"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ ! -e "$TEST_HOME/.claude/skills/retired.md" ]
  [ "$(_sha256 "$TEST_HOME/.claude/.rig-global-manifest")" = "$manifest_hash" ]
}

@test "global rollback: a retired-file backup with the wrong mode refuses the whole rollback" {
  _seed_synthetic_global "$TEST_HOME" retired-mode-mismatch 20261210_120000_1001
  run_rig upgrade rollback --global --last --confirm 20261210_120000_1001 --json
  [ "$status" -eq 3 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False and d["restored"] == [], d
assert any("mode" in r["reason"] for r in d["refused"]), d["refused"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ ! -e "$TEST_HOME/.claude/skills/retired.md" ]
}

@test "global rollback: a created file without metadata proof is refused" {
  _seed_synthetic_global "$TEST_HOME" created-unproven 20261210_120000_1001
  run_rig upgrade rollback --global --last --confirm 20261210_120000_1001 --json
  [ "$status" -eq 3 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False and d["deleted"] == [], d
assert any("pre-upgrade manifest" in r["reason"] for r in d["refused"]), d["refused"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ -f "$TEST_HOME/.claude/skills/newly.md" ]
}

@test "global rollback: an old created report without a verified absence proof is refused" {
  _seed_synthetic_global "$TEST_HOME" created-old-report 20261210_120000_1001
  local hash_before
  hash_before="$(_sha256 "$TEST_HOME/.claude/skills/newly.md")"
  run_rig upgrade rollback --global --last --dry-run --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False, d
assert d["would_delete"] == [], d
assert any("verified pre-write absence proof" in r["reason"] for r in d["refused"]), d["refused"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]

  run_rig upgrade rollback --global --last --confirm 20261210_120000_1001 --json
  [ "$status" -eq 3 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False and d["deleted"] == [], d
assert any("verified pre-write absence proof" in r["reason"] for r in d["refused"]), d["refused"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ -f "$TEST_HOME/.claude/skills/newly.md" ]
  [ "$(_sha256 "$TEST_HOME/.claude/skills/newly.md")" = "$hash_before" ]
}

@test "global rollback: a pre-existing user .rig-new sidecar is backed up and restored, never deleted" {
  run_global_installer claude merge
  [ "$status" -eq 0 ]
  printf '\n# customized global brain\n' >> "$TEST_HOME/.claude/CLAUDE.md"
  printf 'USER SIDECAR CONTENT\n' > "$TEST_HOME/.claude/CLAUDE.md.rig-new"
  python3 - "$TEST_HOME/.claude/.rig-state.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["migrations"] = [m for m in data.get("migrations", [])
                      if "0001-pre-split-global-brain" not in m]
json.dump(data, open(path, "w"), indent=2)
PY
  local sidecar_hash brain_hash
  sidecar_hash="$(_sha256 "$TEST_HOME/.claude/CLAUDE.md.rig-new")"
  brain_hash="$(_sha256 "$TEST_HOME/.claude/CLAUDE.md")"

  run_global_installer claude upgrade
  [ "$status" -eq 0 ]
  [ "$(_sha256 "$TEST_HOME/.claude/CLAUDE.md.rig-new")" != "$sidecar_hash" ]
  local report id backup
  report="$(_latest_global_report)"
  id="$(_latest_global_id)"
  backup="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
entry = [c for c in d["changes"] if c["path"] == ".claude/CLAUDE.md.rig-new"]
assert entry, d["changes"]
assert entry[0]["operation"] == "modified", entry[0]
assert entry[0]["before"]["type"] == "file", entry[0]
assert entry[0].get("backup_path"), entry[0]
print(entry[0]["backup_path"])
' "$report")"
  [ -f "$backup" ]
  [ "$(cat "$backup")" = "USER SIDECAR CONTENT" ]

  run_rig upgrade rollback --global --last --dry-run --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is True, d
assert ".claude/CLAUDE.md.rig-new" not in [i["path"] for i in d["would_delete"]], d["would_delete"]
assert ".claude/CLAUDE.md.rig-new" in [i["path"] for i in d["would_restore"]], d["would_restore"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]

  run_rig upgrade rollback --global --id "$id" --confirm "$id" --json
  [ "$status" -eq 0 ]
  [ "$(_sha256 "$TEST_HOME/.claude/CLAUDE.md.rig-new")" = "$sidecar_hash" ]
  [ "$(_sha256 "$TEST_HOME/.claude/CLAUDE.md")" = "$brain_hash" ]
  [ "$(cat "$TEST_HOME/.claude/CLAUDE.md.rig-new")" = "USER SIDECAR CONTENT" ]
}

@test "global rollback: a genuinely created .rig-new sidecar carries absence proof and is deleted" {
  run_global_installer claude merge
  [ "$status" -eq 0 ]
  printf '\n# customized global brain\n' >> "$TEST_HOME/.claude/CLAUDE.md"
  python3 - "$TEST_HOME/.claude/.rig-state.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["migrations"] = [m for m in data.get("migrations", [])
                      if "0001-pre-split-global-brain" not in m]
json.dump(data, open(path, "w"), indent=2)
PY
  [ ! -e "$TEST_HOME/.claude/CLAUDE.md.rig-new" ]
  local brain_hash
  brain_hash="$(_sha256 "$TEST_HOME/.claude/CLAUDE.md")"

  run_global_installer claude upgrade
  [ "$status" -eq 0 ]
  local report id
  report="$(_latest_global_report)"
  id="$(_latest_global_id)"
  run python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
entry = [c for c in d["changes"] if c["path"] == ".claude/CLAUDE.md.rig-new"]
assert entry, d["changes"]
assert entry[0]["operation"] == "created", entry[0]
assert entry[0].get("absence_proof") == "lstat", entry[0]
print("ok")
' "$report"
  [ "$output" = "ok" ]
  [ -f "$TEST_HOME/.claude/CLAUDE.md.rig-new" ]

  run_rig upgrade rollback --global --last --dry-run --json
  [ "$status" -eq 0 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is True, d
assert ".claude/CLAUDE.md.rig-new" in [i["path"] for i in d["would_delete"]], d["would_delete"]
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]

  run_rig upgrade rollback --global --id "$id" --confirm "$id" --json
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_HOME/.claude/CLAUDE.md.rig-new" ]
  [ "$(_sha256 "$TEST_HOME/.claude/CLAUDE.md")" = "$brain_hash" ]
}

# ── Lock and interruption recovery ───────────────────────────────────────────

@test "global rollback: a busy #926 global writer lock refuses without mutating" {
  _seed_synthetic_global "$TEST_HOME" retired 20261210_120000_1001
  local lock_path holder_pid ready
  lock_path="$(python3 -c '
import hashlib, os, sys
home = os.path.realpath(sys.argv[1])
digest = hashlib.sha256(os.fsencode(home)).hexdigest()[:32]
print("/tmp/.rig-global-upgrade-%s-%s.lock" % (os.getuid(), digest))
' "$TEST_HOME")"
  install -m 600 /dev/null "$lock_path"
  ready="$TEST_ROOT/lock-ready"
  python3 - "$lock_path" "$ready" <<'PY' &
import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDWR)
fcntl.flock(fd, fcntl.LOCK_EX)
with open(sys.argv[2], "w") as handle:
    handle.write("ready\n")
time.sleep(30)
PY
  holder_pid=$!
  local tries=0
  while [ ! -f "$ready" ] && [ "$tries" -lt 100 ]; do
    sleep 0.05
    tries=$((tries + 1))
  done
  [ -f "$ready" ]

  run env RIG_GLOBAL_LOCK_TIMEOUT_SEC=1 bash -c \
    'cd "$1" && shift && HOME_UNDER_TEST="$1" && shift && env HOME="$HOME_UNDER_TEST" "$PWD/bin/rig" "$@"' \
    _ "$TEST_PROJECT" "$TEST_HOME" upgrade rollback --global --last \
    --confirm 20261210_120000_1001 --json
  local rollback_status="$status"
  kill "$holder_pid" 2>/dev/null || true
  wait "$holder_pid" 2>/dev/null || true
  [ "$rollback_status" -eq 69 ]
  run python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["ok"] is False and "lock" in d["error"], d
print("ok")
' <<< "$output"
  [ "$output" = "ok" ]
  [ ! -e "$TEST_HOME/.claude/skills/retired.md" ]
  [ ! -e "$TEST_HOME/.rig-backup/.layer-in-progress" ]
  rm -f "$lock_path"
}

@test "global rollback: an interrupted restore stays recoverable through the layer journal" {
  _seed_synthetic_global "$TEST_HOME" interrupt 20261210_120000_1001
  chmod 500 "$TEST_HOME/.claude/skills/retired"
  local keep_post manifest_post
  keep_post="$(_sha256 "$TEST_HOME/.claude/skills/keep.md")"
  manifest_post="$(_sha256 "$TEST_HOME/.claude/.rig-global-manifest")"

  run_rig upgrade rollback --global --last --confirm 20261210_120000_1001 --json
  [ "$status" -eq 70 ]
  [ -e "$TEST_HOME/.rig-backup/.layer-in-progress/decision.json" ]
  [ -f "$TEST_HOME/.claude/.rig-backup/.in-progress/.journal" ]
  # The first restore landed, then the second failed: the journal records it.
  grep -q "pre upgrade" "$TEST_HOME/.claude/skills/keep.md"
  chmod 755 "$TEST_HOME/.claude/skills/retired"

  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --recover
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_HOME/.rig-backup/.layer-in-progress" ]
  [ ! -e "$TEST_HOME/.claude/.rig-backup/.in-progress" ]
  [ "$(_sha256 "$TEST_HOME/.claude/skills/keep.md")" = "$keep_post" ]
  [ "$(_sha256 "$TEST_HOME/.claude/.rig-global-manifest")" = "$manifest_post" ]
  [ ! -e "$TEST_HOME/.claude/skills/retired/old.md" ]
}

#!/usr/bin/env bats
# Agent-plan rows that write carry expected_sha256, bound to the bytes the
# installer actually leaves on disk (#1107). Covers rendered-template updates,
# convergence-engine merges, and settings smart-merge.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
# shellcheck source=tests/lib/rig_install_fixture.bash
source "$REPO_ROOT/tests/lib/rig_install_fixture.bash"

_seed_minimal_source() {
  local src="$1"
  mkdir -p "$src/templates/project/.claude/agents" "$src/templates/project/.claude" \
    "$src/templates/project/.claude/commands" "$src/templates/project/bin" \
    "$src/templates/global"
  cp -a "$REPO_ROOT/install.sh" "$REPO_ROOT/VERSION" "$REPO_ROOT/installer" "$src/"
  cp "$REPO_ROOT/templates/project/.claude/agents/code-reviewer.md" "$src/templates/project/.claude/agents/"
  cp "$REPO_ROOT/templates/project/.claude/settings.json" "$src/templates/project/.claude/"
  cp "$REPO_ROOT/templates/project/CLAUDE.md" "$src/templates/project/"
  cp "$REPO_ROOT/templates/project/.claude/commands/rig-ship.md" \
     "$src/templates/project/.claude/commands/"
  printf '{"template": true}\n' > "$src/templates/project/.claude/agents/merge-probe.json"
  cp "$REPO_ROOT/templates/project/bin/rig" \
     "$REPO_ROOT/templates/project/bin/rig-path.py" \
     "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" \
     "$REPO_ROOT/templates/project/bin/rig-session-index.py" \
     "$REPO_ROOT/templates/project/bin/rig-snapshot.py" \
     "$src/templates/project/bin/"
}

_run_installer() {
  local src="$1" strategy="$2"
  shift 2
  run env HOME="$HOME" bash "$src/install.sh" --project-only \
    --target "$PROJECT" --project-name Fixture --tracking repo \
    --project-agent claude --base-branch main --strategy "$strategy" "$@" </dev/null
}

setup_file() {
  export HOME="$BATS_FILE_TMPDIR/home"
  mkdir -p "$HOME"
  local proj="$BATS_FILE_TMPDIR/project"
  local base="$BATS_FILE_TMPDIR/source-base"
  rig_fixture_init_project "$proj"
  _seed_minimal_source "$base"
  # A tagged historical template so the convergence engine can prove a base
  # for a placeholder-bearing command and produce a real merge result.
  git -C "$base" init -q
  git -C "$base" config user.email test@example.com
  git -C "$base" config user.name Test
  git -C "$base" add .
  git -C "$base" commit -qm "seed"
  git -C "$base" tag v1.0.0
  run env HOME="$HOME" bash "$base/install.sh" --project-only \
    --target "$proj" --project-name Fixture --tracking repo \
    --project-agent claude --base-branch main --strategy merge </dev/null
  [ "$status" -eq 0 ]
  rig_fixture_snapshot "$proj" "$BATS_FILE_TMPDIR/seeded"
}

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export PROJECT="$BATS_FILE_TMPDIR/project"
  rig_fixture_restore "$BATS_FILE_TMPDIR/seeded" "$PROJECT"
  export SOURCE="$BATS_TEST_TMPDIR/source"
  cp -a "$BATS_FILE_TMPDIR/source-base" "$SOURCE"
  export PLAN_FILE="$BATS_TEST_TMPDIR/plan.json"
}

_plan_and_apply() {
  _run_installer "$SOURCE" agent-plan
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | tail -1 > "$PLAN_FILE"
  _run_installer "$SOURCE" agent-upgrade
  [ "$status" -eq 0 ]
}

@test "plan update row carries expected_sha256 matching rendered bytes written" {
  printf '\nnew upstream command line\n' >> \
    "$SOURCE/templates/project/.claude/commands/rig-ship.md"

  _plan_and_apply

  python3 - "$PLAN_FILE" "$PROJECT/.claude/commands/rig-ship.md" \
    "$SOURCE/templates/project/.claude/commands/rig-ship.md" <<'PY'
import hashlib, json, pathlib, sys
plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
rows = [r for r in plan["artifacts"] if r["path"] == ".claude/commands/rig-ship.md"]
assert len(rows) == 1, rows
row = rows[0]
assert row["action"] == "update" and row["classification"] == "unmodified-since-install", row
expected = row.get("expected_sha256")
assert expected, row
actual = hashlib.sha256(pathlib.Path(sys.argv[2]).read_bytes()).hexdigest()
assert expected == actual, (expected, actual)
raw = hashlib.sha256(pathlib.Path(sys.argv[3]).read_bytes()).hexdigest()
assert raw != actual, "template is not rendered; the raw hash would have been wrong"
assert "[BASE_BRANCH]" not in pathlib.Path(sys.argv[2]).read_text()
PY
}

@test "plan merge row carries expected_sha256 matching merged bytes written" {
  python3 - "$PROJECT/.claude/agents/merge-probe.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
data = json.loads(path.read_text())
data["local"] = True
path.write_text(json.dumps(data, indent=2) + "\n")
PY
  printf '{"template": true, "upstream": true}\n' > \
    "$SOURCE/templates/project/.claude/agents/merge-probe.json"

  _plan_and_apply

  python3 - "$PLAN_FILE" "$PROJECT/.claude/agents/merge-probe.json" <<'PY'
import hashlib, json, pathlib, sys
plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
rows = [r for r in plan["artifacts"] if r["path"] == ".claude/agents/merge-probe.json"]
assert len(rows) == 1, rows
row = rows[0]
assert row["action"] == "merge" and row["classification"] == "converged", row
expected = row.get("expected_sha256")
assert expected, row
path = pathlib.Path(sys.argv[2])
actual = hashlib.sha256(path.read_bytes()).hexdigest()
assert expected == actual, (expected, actual)
merged = json.loads(path.read_text())
assert merged == {"template": True, "local": True, "upstream": True}, merged
PY
}

@test "plan converged rendered command row hashes bytes after substitution" {
  printf '\nlocal customization line\n' >> "$PROJECT/.claude/commands/rig-ship.md"

  _plan_and_apply

  python3 - "$PLAN_FILE" "$PROJECT/.claude/commands/rig-ship.md" <<'PY'
import hashlib, json, pathlib, sys
plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
rows = [r for r in plan["artifacts"] if r["path"] == ".claude/commands/rig-ship.md"]
assert len(rows) == 1, rows
row = rows[0]
assert row["action"] == "merge" and row["classification"] == "converged", row
expected = row.get("expected_sha256")
assert expected, row
path = pathlib.Path(sys.argv[2])
actual = hashlib.sha256(path.read_bytes()).hexdigest()
assert expected == actual, (expected, actual)
text = path.read_text()
assert "[BASE_BRANCH]" not in text, "final file was not substituted"
assert "--base main" in text
assert "local customization line" in text
PY
}

@test "plan moved-project settings rows hash bytes after rewrite and render" {
  local moved="$BATS_TEST_TMPDIR/moved-project"
  cp -a "$PROJECT" "$moved"
  export PROJECT="$moved"

  _plan_and_apply

  python3 - "$PLAN_FILE" "$PROJECT/.claude/settings.json" <<'PY'
import hashlib, json, pathlib, sys
plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
rows = [r for r in plan["artifacts"] if r["path"] == ".claude/settings.json"]
assert rows, plan["artifacts"]
assert any(r["action"] in ("merge", "rewrite") for r in rows), rows
actual = hashlib.sha256(pathlib.Path(sys.argv[2]).read_bytes()).hexdigest()
bad = []
for row in rows:
    if row["action"] in ("merge", "rewrite", "update"):
        expected = row.get("expected_sha256")
        if not expected or expected != actual:
            bad.append((row, expected, actual))
assert not bad, (rows, bad)
text = pathlib.Path(sys.argv[2]).read_text()
assert "[REPO_ROOT]" not in text
PY
}

@test "plan --auto-approve-md projects fresh CLAUDE.md rewrite" {
  rm -f "$PROJECT/CLAUDE.md"

  _run_installer "$SOURCE" agent-plan --auto-approve-md
  [ "$status" -eq 0 ] || [ "$status" -eq 3 ]
  printf '%s\n' "$output" | tail -1 > "$PLAN_FILE"
  _run_installer "$SOURCE" agent-upgrade --auto-approve-md
  [ "$status" -eq 0 ] || [ "$status" -eq 3 ]

  python3 - "$PLAN_FILE" "$PROJECT" <<'PY'
import hashlib, json, pathlib, sys
plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
root = pathlib.Path(sys.argv[2])
rows = plan["artifacts"]
target = root / "CLAUDE.md"
assert target.is_file(), rows
text = target.read_text()
assert "auto-approve-md: on" in text, text[:400]
assert "auto-approve-md: off" not in text, text[:400]
writing = [r for r in rows if r.get("expected_sha256")]
assert any(r["path"] == "CLAUDE.md" and r["action"] == "update" for r in writing), writing
for row in writing:
    actual = hashlib.sha256((root / row["path"]).read_bytes()).hexdigest()
    assert row["expected_sha256"] == actual, (row, actual)
PY
}

@test "plan settings merge row carries expected_sha256 matching rendered settings written" {
  python3 - "$SOURCE/templates/project/.claude/settings.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
data = json.loads(path.read_text())
data.setdefault("permissions", {}).setdefault("allow", []).append("Bash(echo plan-probe)")
path.write_text(json.dumps(data, indent=2) + "\n")
PY

  _plan_and_apply

  python3 - "$PLAN_FILE" "$PROJECT/.claude/settings.json" <<'PY'
import hashlib, json, pathlib, sys
plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
rows = [r for r in plan["artifacts"] if r["path"] == ".claude/settings.json"]
assert len(rows) == 1, rows
row = rows[0]
assert row["action"] == "merge" and row["classification"] == "settings-mergeable", row
expected = row.get("expected_sha256")
assert expected, row
path = pathlib.Path(sys.argv[2])
actual = hashlib.sha256(path.read_bytes()).hexdigest()
assert expected == actual, (expected, actual)
text = path.read_text()
assert "[REPO_ROOT]" not in text
assert "Bash(echo plan-probe)" in text
PY
}

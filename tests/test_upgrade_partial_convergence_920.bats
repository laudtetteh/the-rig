#!/usr/bin/env bats
#
# tests/test_upgrade_partial_convergence_920.bats -- issue #920.
#
# The all-or-nothing rule: one conflicting hunk made the installer skip the
# whole file as `customized`, so every non-conflicting upstream change was
# lost and the user got a summary line instead of a reviewable conflict. This
# file pins the replacement contract on a 1.29.0 -> 1.33.0 fixture:
#
#   (a) a non-overlapping customization gains every upstream change;
#   (b) an overlapping customization keeps the user's side on the overlap AND
#       gains the non-overlapping upstream changes;
#   (c) a renamed artifact's customization lands on the new path (old file
#       preserved);
#   (d) a JSON key conflict is reported per key and the file is preserved whole;
#   (e) --conflicts=markers leaves resolvable markers in place;
#   (f) --conflicts=ask prompts per conflict on a pty and falls back to ours
#       without one.
#
# The fixture source is a synthetic two-tag git repository built from this
# checkout's installer code, with only the fixture artifacts differing between
# v1.29.0 and v1.33.0. That keeps the installer real (same install.sh, same
# helpers, same historical-base resolver) while making every upstream hunk and
# line number deterministic. Each scenario also runs against the unfixed code
# in the PR's seed evidence; see the PR body for the failing run.
#
# Run with: bats tests/test_upgrade_partial_convergence_920.bats

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

IGNORE_REL=".rig/.gitignore"
RENAME_OLD=".claude/commands/task.md"
RENAME_NEW=".claude/commands/rig-task.md"

setup_file() {
  export FIXTURE_ROOT="$BATS_FILE_TMPDIR/fixture-920"
  export SOURCE="$FIXTURE_ROOT/src"
  mkdir -p "$FIXTURE_ROOT" "$SOURCE"

  # A minimal but real installer source: the code under test (install.sh,
  # installer/) plus only the templates these scenarios need. A full template
  # tree installs ~100 files per scenario and would make this file the
  # heaviest in the suite for no extra coverage; the merge code path is
  # identical either way.
  cp "$REPO_ROOT/install.sh" "$SOURCE/install.sh"
  cp "$REPO_ROOT/VERSION" "$SOURCE/VERSION"
  cp -R "$REPO_ROOT/installer" "$SOURCE/installer"
  mkdir -p "$SOURCE/templates/project/bin" \
           "$SOURCE/templates/project/.claude" \
           "$SOURCE/templates/project/.claude/commands" \
           "$SOURCE/templates/project/.rig" \
           "$SOURCE/templates/project/.codex/hooks"
  # Required capabilities for the postflight smoke: the dispatcher and its
  # session helpers, the smart-merged settings file, the project brain, and
  # the Codex adapter selected by the JSON-conflict scenario.
  cp "$REPO_ROOT/templates/project/bin/rig" \
     "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" \
     "$REPO_ROOT/templates/project/bin/rig-session-index.py" \
     "$REPO_ROOT/templates/project/bin/rig-snapshot.py" \
     "$SOURCE/templates/project/bin/"
  cp "$REPO_ROOT/templates/project/.claude/settings.json" \
     "$SOURCE/templates/project/.claude/settings.json"
  cp "$REPO_ROOT/templates/project/CLAUDE.md" "$SOURCE/templates/project/CLAUDE.md"
  cp "$REPO_ROOT/templates/project/.codex/hooks/rig-adapter.sh" \
     "$SOURCE/templates/project/.codex/hooks/rig-adapter.sh"
  printf '{"hooks": {}}\n' > "$SOURCE/templates/project/.codex/hooks.json"

  git -C "$SOURCE" init -q
  git -C "$SOURCE" config user.email "test@example.com"
  git -C "$SOURCE" config user.name "Test"
  _write_release v1.29.0 1.29.0
  _write_release v1.33.0 1.33.0
}

# Write one release's fixture artifacts, commit, and tag it.
_write_release() {
  local tag="$1" version="$2"
  local ignore="$SOURCE/templates/project/$IGNORE_REL"

  printf '%s\n' "$version" > "$SOURCE/VERSION"

  if [[ "$tag" == "v1.29.0" ]]; then
    cat > "$ignore" <<'EOF'
# fixture ignore v1.29
/tmp/

# marker A
alpha
# marker B
beta
EOF
    # Rename fixture, old half: the artifact still ships under its old name.
    rm -f "$SOURCE/templates/project/$RENAME_NEW"
    cat > "$SOURCE/templates/project/$RENAME_OLD" <<'EOF'
---
description: Fixture task command
---

# Task

Base line one.

Alpha.
Bravo.
Charlie.

Base line two.
EOF
  else
    cat > "$ignore" <<'EOF'
# fixture ignore v1.33
/tmp/

# marker A
alpha
# marker B
beta
/upgrade-reports/
/upgrade-conflicts/
EOF
    rm -f "$SOURCE/templates/project/$RENAME_OLD"
    cat > "$SOURCE/templates/project/$RENAME_NEW" <<'EOF'
---
description: Fixture task command
---

# Task

Base line one (v1.33).

Alpha.
Bravo.
Charlie.

Base line two.
EOF
    # One new JSON key upstream, so a user value on the same key is a genuine
    # per-key conflict rather than a missing-key guess.
    python3 - "$SOURCE/templates/project/.codex/hooks.json" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path) as handle:
    data = json.load(handle)
data["fixture_920"] = "incoming-value"
with open(path, "w") as handle:
    json.dump(data, handle, indent=2)
    handle.write("\n")
PY
  fi

  git -C "$SOURCE" add -A
  git -C "$SOURCE" commit -qm "release $tag"
  git -C "$SOURCE" tag "$tag"
}

setup() {
  export TEST_HOME="$BATS_TEST_TMPDIR/home"
  export TEST_PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email "test@example.com"
  git -C "$TEST_PROJECT" config user.name "Test"
}

_run_source() {
  local tag="$1" strategy="$2" agent="$3"
  shift 3
  git -C "$SOURCE" checkout -q "$tag"
  run env HOME="$TEST_HOME" bash "$SOURCE/install.sh" \
    --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --project-agent "$agent" --strategy "$strategy" \
    "$@" </dev/null
}

install_129() {
  _run_source v1.29.0 merge "${1:-claude}"
}

upgrade_133() {
  local agent="${1:-claude}"
  shift || true
  _run_source v1.33.0 upgrade "$agent" "$@"
}

conflict_reports() {
  find "$TEST_PROJECT/.rig/upgrade-conflicts" -name '*.json' -type f 2>/dev/null
}

# The classification/report checks every partial scenario must satisfy.
assert_partial_summary() {
  [[ "$output" == *"Converged with conflicts (review required): 1"* ]] || return 1
  [[ "$output" == *"RIG_UPGRADE_REVIEW_REQUIRED=1"* ]] || return 1
  [[ "$output" == *"Conflict reports for this run: "* ]] || return 1
}

@test "non-overlapping customization gains upstream changes (1.29.0 -> 1.33.0)" {
  install_129
  [ "$status" -eq 0 ]
  # Insert between markers, far from both upstream hunks (line 1 and the
  # trailing append), so this is a genuinely clean three-way merge.
  python3 - "$TEST_PROJECT/$IGNORE_REL" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
needle = "# marker A\nalpha\n"
assert needle in text
open(path, "w").write(text.replace(needle, needle + "/user-scratch/\n", 1))
PY

  upgrade_133
  [ "$status" -eq 0 ]

  # The user's line survives and every upstream hunk landed.
  grep -q '^/user-scratch/$' "$TEST_PROJECT/$IGNORE_REL"
  grep -q '^# fixture ignore v1.33$' "$TEST_PROJECT/$IGNORE_REL"
  grep -q '^/upgrade-reports/$' "$TEST_PROJECT/$IGNORE_REL"
  grep -q '^/upgrade-conflicts/$' "$TEST_PROJECT/$IGNORE_REL"
  # A clean merge is converged, not a partial, and never skipped whole.
  [[ "$output" == *"Converged: $IGNORE_REL"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  [[ "$output" == *"Converged with conflicts (review required): 0"* ]] || return 1
  run grep -q '^<<<<<<<' "$TEST_PROJECT/$IGNORE_REL"
  [ "$status" -ne 0 ]
}

@test "overlapping customization keeps the user's side and still gains non-overlapping upstream changes" {
  install_129
  [ "$status" -eq 0 ]
  # Same insertion point as the upstream append: a genuine conflict block.
  printf '\n/upgrade-reports-local/\n' >> "$TEST_PROJECT/$IGNORE_REL"

  upgrade_133
  [ "$status" -eq 0 ]
  assert_partial_summary
  [[ "$output" == *"${IGNORE_REL} — conflict report: "* ]] || return 1

  # Conflict block kept the user's side...
  grep -q '^/upgrade-reports-local/$' "$TEST_PROJECT/$IGNORE_REL"
  # ...and the separate upstream hunk was still applied. This is the exact
  # behaviour #920 exists for: before the fix, both lines were absent.
  grep -q '^# fixture ignore v1.33$' "$TEST_PROJECT/$IGNORE_REL"
  # Upstream's conflicting append was not silently forced in beside it.
  run grep -qx '/upgrade-reports/' "$TEST_PROJECT/$IGNORE_REL"
  [ "$status" -ne 0 ]

  local reports
  reports="$(conflict_reports)"
  [ -n "$reports" ]
  # The report names the block, its resolution, and the merged line range.
  python3 - "$reports" <<'PY'
import json
import sys

paths = sys.argv[1:]
docs = [json.load(open(p)) for p in paths]
entry = next(d for d in docs if d["path"] == ".rig/.gitignore")
assert entry["kind"] == "text-partial", entry
assert entry["conflict_count"] >= 1, entry
block = entry["conflicts"][0]
assert block["resolution"] == "ours", block
assert block["lines"], block
assert "upgrade-reports-local" in block["current"], block
PY
}

@test "renamed artifact's customization lands on the new path and the old file is preserved" {
  install_129
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/$RENAME_OLD" ]
  printf '\nUSER-CARRY-MARKER: my local task note\n' >> "$TEST_PROJECT/$RENAME_OLD"

  upgrade_133
  [ "$status" -eq 0 ]

  # The customization is on the live path, merged with the upstream change.
  grep -q 'USER-CARRY-MARKER: my local task note' "$TEST_PROJECT/$RENAME_NEW"
  grep -q 'Base line one (v1.33).' "$TEST_PROJECT/$RENAME_NEW"
  # The retired file is preserved untouched, not deleted.
  grep -q 'USER-CARRY-MARKER: my local task note' "$TEST_PROJECT/$RENAME_OLD"
  # It is reported as carried forward, never as a manual-review skip.
  [[ "$output" == *"Carried customization from $RENAME_OLD into $RENAME_NEW"* ]] || return 1
  [[ "$output" == *"Carried forward from renamed paths: 1"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
}

@test "JSON key conflict is reported per key and the file is preserved whole" {
  install_129 both
  [ "$status" -eq 0 ]
  local hooks="$TEST_PROJECT/.codex/hooks.json"
  [ -f "$hooks" ]
  local before
  before="$(python3 -c 'print(sorted(__import__("json").load(open("'"$hooks"'"))["hooks"]))')"

  python3 - "$hooks" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path) as handle:
    data = json.load(handle)
data["fixture_920"] = "user-value"
with open(path, "w") as handle:
    json.dump(data, handle, indent=2)
    handle.write("\n")
PY

  upgrade_133 both
  [ "$status" -eq 0 ]

  [[ "$output" == *"Conflicting keys: fixture_920"* ]] || return 1
  [[ "$output" == *"Converged with conflicts (review required): 0"* ]] || return 1
  [[ "$output" == *"Skipped customized: 1"* ]] || return 1
  # Whole-file preservation: the user's value and the rest of the document are
  # exactly as they were; no partial syntax edit was attempted.
  local after
  after="$(python3 -c 'print(sorted(__import__("json").load(open("'"$hooks"'"))["hooks"]))')"
  [ "$before" = "$after" ]
  python3 - "$hooks" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1]))
assert data["fixture_920"] == "user-value", data["fixture_920"]
PY

  # Reported, never a silent skip.
  local reports
  reports="$(conflict_reports)"
  [ -n "$reports" ]
  python3 - "$reports" <<'PY'
import json
import sys

docs = [json.load(open(p)) for p in sys.argv[1:]]
entry = next(d for d in docs if d["path"] == ".codex/hooks.json")
assert entry["kind"] == "refused", entry
assert any(c["path"] == "fixture_920" for c in entry["conflicts"]), entry
PY
}

@test "--conflicts=markers leaves resolvable markers in place" {
  install_129
  [ "$status" -eq 0 ]
  printf '\n/upgrade-reports-local/\n' >> "$TEST_PROJECT/$IGNORE_REL"

  upgrade_133 claude --conflicts=markers
  [ "$status" -eq 0 ]

  local target="$TEST_PROJECT/$IGNORE_REL"
  grep -q '^<<<<<<< yours$' "$target"
  grep -q '^||||||| base$' "$target"
  grep -q '^=======$' "$target"
  grep -q '^>>>>>>> incoming$' "$target"
  grep -q '^/upgrade-reports-local/$' "$target"
  # The non-overlapping upstream hunk is still applied around the markers.
  grep -q '^# fixture ignore v1.33$' "$target"
  assert_partial_summary
  [[ "$output" == *"Resolve the markers in place"* ]] || return 1
}

@test "--conflicts=ask prompts per conflict on a pty and defaults to ours without one" {
  local workdir="$BATS_TEST_TMPDIR/ask"
  mkdir -p "$workdir"
  printf 'one\ntwo\nthree\n' > "$workdir/base"
  printf 'one\nMINE\nthree\n' > "$workdir/current"
  printf 'one\nUPSTREAM\nthree\n' > "$workdir/incoming"
  local tool="$REPO_ROOT/installer/merge-text3way.py"

  # No tty: never prompt, keep the user's side, and say why.
  run python3 "$tool" --base "$workdir/base" --current "$workdir/current" \
    --incoming "$workdir/incoming" --output "$workdir/no-tty.out" \
    --conflicts ask </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'"mode": "ours"'* ]] || return 1
  [[ "$output" == *"not a tty"* ]] || return 1
  grep -q '^MINE$' "$workdir/no-tty.out"
  run grep -q '^UPSTREAM$' "$workdir/no-tty.out"
  [ "$status" -ne 0 ]

  # A pty: one prompt per conflict block, and the chosen side wins.
  run python3 - "$tool" "$workdir" <<'PY'
import json
import os
import pty
import subprocess
import sys

tool, workdir = sys.argv[1:3]
master, slave = pty.openpty()
proc = subprocess.Popen(
    [sys.executable, tool,
     "--base", os.path.join(workdir, "base"),
     "--current", os.path.join(workdir, "current"),
     "--incoming", os.path.join(workdir, "incoming"),
     "--output", os.path.join(workdir, "pty.out"),
     "--conflicts", "ask"],
    stdin=slave, stdout=subprocess.PIPE, stderr=slave, close_fds=True,
)
os.close(slave)
os.write(master, b"u\n")
stdout, _ = proc.communicate()
os.close(master)
doc = json.loads(stdout.decode().strip().splitlines()[-1])
assert doc["ok"] is True, doc
assert doc["partial"] is True, doc
assert doc["conflicts"][0]["resolution"] == "theirs", doc
print("prompted")
PY
  [ "$status" -eq 0 ]
  [[ "$output" == *"prompted"* ]] || return 1
  grep -q '^UPSTREAM$' "$workdir/pty.out"
}

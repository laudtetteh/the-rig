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
#   (d) a JSON key conflict keeps the user's value, applies every other
#       upstream key, and is reported per key (#927 replaced whole-file);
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
    # A substituted workflow file: the post-copy [BASE_BRANCH] pass rewrites
    # it, so a rebaselined merged result would silently overwrite the user's
    # kept block on the next upgrade (issue #920 review B1).
    cat > "$SOURCE/templates/project/.claude/commands/rig-ship.md" <<'EOF'
---
description: Fixture ship command
---

# Ship

Base branch: [BASE_BRANCH]

Upstream line one.

Alpha.
Bravo.
Charlie.
EOF
    _inject_dispatcher_marker v1.29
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
    cat > "$SOURCE/templates/project/.claude/commands/rig-ship.md" <<'EOF'
---
description: Fixture ship command
---

# Ship

Base branch: [BASE_BRANCH]

Upstream line one (v1.33).

Alpha.
Bravo.
Charlie.
EOF
    _inject_dispatcher_marker v1.33
    # Two JSON keys upstream: one collides with a user value, one is a pure
    # upstream addition. #927's structured partial merge must keep the user's
    # value on the first and still apply the second.
    python3 - "$SOURCE/templates/project/.codex/hooks.json" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path) as handle:
    data = json.load(handle)
data["fixture_920"] = "incoming-value"
data["fixture_920_upstream"] = "applied"
with open(path, "w") as handle:
    json.dump(data, handle, indent=2)
    handle.write("\n")
PY
  fi

  git -C "$SOURCE" add -A
  git -C "$SOURCE" commit -qm "release $tag"
  git -C "$SOURCE" tag "$tag"
}

# Tag the copied dispatcher so a scenario can customize exactly the line
# upstream later changed. Replaces any previous marker, so each release gets
# exactly one.
_inject_dispatcher_marker() {
  python3 - "$SOURCE/templates/project/bin/rig" "$1" <<'PY'
import sys

path, version = sys.argv[1:3]
lines = [line for line in open(path) if not line.startswith("# fixture dispatcher ")]
assert lines and lines[0].startswith("#!"), lines[:1]
lines.insert(1, "# fixture dispatcher %s\n" % version)
open(path, "w").writelines(lines)
PY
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
  [ "$status" -eq 0 ] || return 1
  _normalize_129_ignore
}

# The synthetic v1.29.0 tag ships today's install.sh, so its install step runs
# the #903/#920 ignore reconciler, which a real 1.29.0 install did not have.
# Put the ignore file and its manifest baseline back to the template bytes so
# the upgrade exercises what a 1.29 install actually left on disk -- and so
# the historical-base resolver can still prove the v1.29 template as its base.
_normalize_129_ignore() {
  python3 - "$TEST_PROJECT" "$SOURCE/templates/project/$IGNORE_REL" <<'PY'
import hashlib
import json
import os
import sys

project, template = sys.argv[1:3]
rel = ".rig/.gitignore"
target = os.path.join(project, rel)
with open(template, "rb") as handle:
    data = handle.read()
with open(target, "wb") as handle:
    handle.write(data)
digest = hashlib.sha256(data).hexdigest()
flat = os.path.join(project, ".rig/memory/.rig-manifest")
lines = []
for line in open(flat):
    fields = line.rstrip("\n").split(None, 1)
    if len(fields) == 2 and fields[1] == rel:
        line = "%s  %s\n" % (digest, rel)
    lines.append(line)
with open(flat, "w") as handle:
    handle.writelines(lines)
metadata = flat + ".json"
with open(metadata) as handle:
    doc = json.load(handle)
doc["entries"][rel]["sha256"] = digest
with open(metadata, "w") as handle:
    json.dump(doc, handle, indent=2, sort_keys=True)
    handle.write("\n")
PY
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
  # behaviour #920 exists for: before the fix, the upstream change was absent.
  grep -q '^# fixture ignore v1.33$' "$TEST_PROJECT/$IGNORE_REL"
  # The conflicting block dropped upstream's managed ignore lines with it, so
  # the #903/#920 reconciler adds both afterwards: reports and conflict
  # reports stay unstageable even when the merge kept the user's side.
  grep -qx '/upgrade-reports/' "$TEST_PROJECT/$IGNORE_REL"
  grep -qx '/upgrade-conflicts/' "$TEST_PROJECT/$IGNORE_REL"
  [[ "$output" == *"Added /upgrade-reports/ to .rig/.gitignore"* ]] || return 1
  [[ "$output" == *"Added /upgrade-conflicts/ to .rig/.gitignore"* ]] || return 1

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
assert "upgrade-conflicts" in block["incoming"], block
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

@test "JSON key conflict keeps the user's value and applies every other upstream key" {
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

  # #927: the file is written, not skipped. The conflicting key kept the
  # user's value, the pure upstream addition landed, and the rest of the
  # document is intact.
  [[ "$output" == *"Converged with conflicts (review required): 1"* ]] || return 1
  [[ "$output" == *"Converged with conflicts: .codex/hooks.json"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  local after
  after="$(python3 -c 'print(sorted(__import__("json").load(open("'"$hooks"'"))["hooks"]))')"
  [ "$before" = "$after" ]
  python3 - "$hooks" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1]))
assert data["fixture_920"] == "user-value", data["fixture_920"]
assert data["fixture_920_upstream"] == "applied", data.get("fixture_920_upstream")
PY

  # Reported per key, never a silent skip.
  local reports
  reports="$(conflict_reports)"
  [ -n "$reports" ]
  python3 - "$reports" <<'PY'
import json
import sys

docs = [json.load(open(p)) for p in sys.argv[1:]]
entry = next(d for d in docs if d["path"] == ".codex/hooks.json")
# The install.sh call site forwards the helper's kind, so a structured
# partial is labelled distinctly from a text partial.
assert entry["kind"] == "structured-partial", entry
assert entry["conflict_count"] >= 1, entry
assert any(c["path"] == "fixture_920" for c in entry["conflicts"]), entry
PY

  # Second upgrade against the same source: the manifest baseline is still the
  # incoming template, so the kept value converges cleanly instead of being
  # re-reported as a conflict.
  upgrade_133 both
  [ "$status" -eq 0 ]
  [[ "$output" == *"Converged: .codex/hooks.json"* ]] || return 1
  [[ "$output" == *"RIG_UPGRADE_REVIEW_REQUIRED=0"* ]] || return 1
  python3 - "$hooks" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1]))
assert data["fixture_920"] == "user-value", data["fixture_920"]
assert data["fixture_920_upstream"] == "applied", data.get("fixture_920_upstream")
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

@test "a partially converged substituted workflow keeps the user's block on the next upgrade" {
  local workflow=".claude/commands/rig-ship.md"
  install_129
  [ "$status" -eq 0 ]
  python3 - "$TEST_PROJECT/$workflow" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
needle = "Upstream line one.\n"
assert needle in text, text
open(path, "w").write(text.replace(needle, "Line B local.\n", 1))
PY

  upgrade_133
  [ "$status" -eq 0 ]
  grep -q '^Line B local.$' "$TEST_PROJECT/$workflow"
  [[ "$output" == *"Converged with conflicts (review required): 1"* ]] || return 1

  # Second upgrade, same template: the kept block must survive. A manifest
  # rebaselined to the merged result would take the "unmodified" path here and
  # silently replace it with upstream's line.
  upgrade_133
  [ "$status" -eq 0 ]
  grep -q '^Line B local.$' "$TEST_PROJECT/$workflow"
  [[ "$output" != *"Updated: $workflow"* ]] || return 1
  [[ "$output" == *"Converged: $workflow"* ]] || return 1
}

@test "a partially converged dispatcher keeps the user's block on the next upgrade" {
  install_129
  [ "$status" -eq 0 ]
  python3 - "$TEST_PROJECT/bin/rig" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
needle = "# fixture dispatcher v1.29\n"
assert needle in text, text
open(path, "w").write(text.replace(needle, "# fixture dispatcher USER KEEP\n", 1))
PY

  upgrade_133
  [ "$status" -eq 0 ]
  grep -q '^# fixture dispatcher USER KEEP$' "$TEST_PROJECT/bin/rig"
  [[ "$output" == *"Converged with conflicts (review required): 1"* ]] || return 1
  [ -x "$TEST_PROJECT/bin/rig" ]

  upgrade_133
  [ "$status" -eq 0 ]
  grep -q '^# fixture dispatcher USER KEEP$' "$TEST_PROJECT/bin/rig"
  [[ "$output" != *"Updated: bin/rig"* ]] || return 1
  [[ "$output" == *"Converged: bin/rig"* ]] || return 1
  [ -x "$TEST_PROJECT/bin/rig" ]
}

@test "agent-upgrade carries a rename forward as one JSON document with one row per path" {
  install_129 both
  [ "$status" -eq 0 ]
  printf '\nUSER-CARRY-MARKER: my local task note\n' >> "$TEST_PROJECT/$RENAME_OLD"

  _run_source v1.33.0 agent-upgrade both
  [ "$status" -eq 0 ]

  # Agent mode is a one-document contract: narrative lines on stdout would
  # break json.loads(). Issue #920 review B4.
  python3 -c '
import json
import sys

doc = json.loads(sys.argv[1])
rows = [a for a in doc["artifacts"] if a["path"] == ".claude/commands/rig-task.md"]
assert len(rows) == 1, rows
assert rows[0]["classification"] == "converged", rows[0]
assert doc["summary"]["converged"] == 1, doc["summary"]
assert not [a for a in doc["artifacts"] if a["path"] == ".claude/commands/rig-task.md"
            and a["classification"] == "unmodified-since-install"], doc["artifacts"]
' "$output"

  grep -q 'USER-CARRY-MARKER: my local task note' "$TEST_PROJECT/$RENAME_NEW"
}

@test "a second upgrade after a carried-forward rename does not re-carry it" {
  install_129
  [ "$status" -eq 0 ]
  printf '\nUSER-CARRY-MARKER: my local task note\n' >> "$TEST_PROJECT/$RENAME_OLD"

  upgrade_133
  [ "$status" -eq 0 ]
  [[ "$output" == *"Carried customization from $RENAME_OLD into $RENAME_NEW"* ]] || return 1
  local disk_before template_hash
  disk_before="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$TEST_PROJECT/$RENAME_NEW")"
  template_hash="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$SOURCE/templates/project/$RENAME_NEW")"

  # Round 2, same source. The carry is a one-shot move (issue #984): the
  # successor is converged, its baseline is still the template, and the run
  # neither re-carries nor needs review. The old `manifest == disk` gate used
  # to call the converged successor a missing replacement and report a false
  # conflict; the old contract re-carried the same bytes a second time.
  upgrade_133
  [ "$status" -eq 0 ]
  [[ "$output" == *"Carried forward from renamed paths: 0"* ]] || return 1
  [[ "$output" == *"Skipped customized: 0"* ]] || return 1
  [[ "$output" == *"Skipped conflicts: 0"* ]] || return 1
  [[ "$output" != *"replacement is not installed"* ]] || return 1
  [[ "$output" != *"Preserved renamed Rig artifact"* ]] || return 1
  [[ "$output" == *"RIG_UPGRADE_REVIEW_REQUIRED=0"* ]] || return 1
  grep -q 'USER-CARRY-MARKER: my local task note' "$TEST_PROJECT/$RENAME_NEW"
  grep -q 'USER-CARRY-MARKER: my local task note' "$TEST_PROJECT/$RENAME_OLD"
  [ "$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$TEST_PROJECT/$RENAME_NEW")" = "$disk_before" ]
  python3 - "$TEST_PROJECT/.rig/memory/.rig-manifest.json" "$RENAME_NEW" "$template_hash" <<'PY'
import json
import sys

path, rel, expected = sys.argv[1:4]
entry = (json.load(open(path)).get("entries") or {}).get(rel) or {}
assert entry.get("sha256") == expected, (entry, expected)
PY

  # A plan on the same tree agrees: nothing to update, nothing customized, no
  # conflict, and the old path classified carried-forward rather than as a
  # manual-review item.
  _run_source v1.33.0 agent-plan claude
  [ "$status" -eq 0 ]
  python3 -c '
import json
import sys

doc = json.loads(sys.argv[1])
assert doc["status"] == "success", doc["status"]
assert doc["summary"]["updated"] == 0, doc["summary"]
assert doc["summary"]["skipped_customized"] == 0, doc["summary"]
assert doc["conflicts"] == [], doc["conflicts"]
rows = {a["path"]: a["classification"] for a in doc["artifacts"]}
assert rows[".claude/commands/task.md"] == "carried-forward", rows
assert rows[".claude/commands/rig-task.md"] == "converged", rows
' "$output"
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

#!/usr/bin/env bats
#
# tests/test_upgrade_nearest_base_942.bats — issue #942.
#
# #930 anchors rename carry-forward to the installed version. That is wrong
# when the file was *preserved* rather than rebaselined: the on-disk file still
# descends from the older recorded baseline, so upstream text added between the
# two releases looks like a deletion on the user's side and is dropped.
#
# This fixture reproduces the issue's 1.29.0 -> 1.31.0 -> 1.33.0 shape with a
# synthetic installer source. The intermediate release only moves
# `.rig/VERSION`; the file's manifest baseline stays at 1.29.0, exactly what a
# preserved file (interactive skip/EOF, refused convergence, or a pre-#920
# installer) leaves behind. The resolver must pick the nearer 1.29.0 base, so
# the paragraph added in 1.31.0 lands and only the user's edited line conflicts.
#
# Run with: bats tests/test_upgrade_nearest_base_942.bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

OLD_REL=".claude/commands/task.md"
NEW_REL=".claude/commands/rig-task.md"
IGNORE_REL=".rig/.gitignore"

setup_file() {
  export FIXTURE_ROOT="$BATS_FILE_TMPDIR/fixture-942"
  export SOURCE="$FIXTURE_ROOT/src"
  mkdir -p "$FIXTURE_ROOT" "$SOURCE"

  # A minimal but real installer source: the code under test plus only the
  # templates this fixture installs. Mirrors tests/test_upgrade_partial_
  # convergence_920.bats, whose merge path is identical.
  cp "$REPO_ROOT/install.sh" "$SOURCE/install.sh"
  cp "$REPO_ROOT/VERSION" "$SOURCE/VERSION"
  cp -R "$REPO_ROOT/installer" "$SOURCE/installer"
  mkdir -p "$SOURCE/templates/project/bin" \
           "$SOURCE/templates/project/.claude/commands" \
           "$SOURCE/templates/project/.rig" \
           "$SOURCE/templates/project/.codex/hooks"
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
  _release v1.29.0 1.29.0 old
  _release v1.31.0 1.31.0 paragraph
  _release v1.33.0 1.33.0 renamed
}

# _release TAG VERSION SHAPE
#   old       — the artifact under its old name, before the paragraph existed
#   paragraph — same path, plus the paragraph added upstream in 1.31.0
#   renamed   — new path, rename applied, paragraph retained
_release() {
  local tag="$1" version="$2" shape="$3"
  printf '%s\n' "$version" > "$SOURCE/VERSION"
  cat > "$SOURCE/templates/project/$IGNORE_REL" <<'EOF'
# fixture ignore
/tmp/
EOF
  if [[ "$shape" == renamed ]]; then
    cat > "$SOURCE/templates/project/.claude/commands/rig-help.md" <<'EOF'
# Help

Stable body changed.
EOF
  else
    cat > "$SOURCE/templates/project/.claude/commands/rig-help.md" <<'EOF'
# Help

Stable body.
EOF
  fi

  case "$shape" in
    old)
      rm -f "$SOURCE/templates/project/$NEW_REL"
      cat > "$SOURCE/templates/project/$OLD_REL" <<'EOF'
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
      ;;
    paragraph)
      cat > "$SOURCE/templates/project/$OLD_REL" <<'EOF'
---
description: Fixture task command
---

# Task

Base line one (v1.31).

Alpha.
Bravo.
Charlie.

Base line two.

Paragraph added in v1.31.
EOF
      ;;
    renamed)
      rm -f "$SOURCE/templates/project/$OLD_REL"
      cat > "$SOURCE/templates/project/$NEW_REL" <<'EOF'
---
description: Fixture task command
---

# Task

Base line one (v1.33).

Alpha (v1.33).
Bravo.
Charlie.

Base line two.

Paragraph added in v1.31.
EOF
      ;;
  esac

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
  local tag="$1" strategy="$2"
  git -C "$SOURCE" checkout -q "$tag"
  run env HOME="$TEST_HOME" bash "$SOURCE/install.sh" \
    --project-only --target "$TEST_PROJECT" --project-name Fixture \
    --tracking repo --project-agent claude --strategy "$strategy" </dev/null
}

install_129() {
  _run_source v1.29.0 merge
  [ "$status" -eq 0 ]
}

upgrade_133() {
  _run_source v1.33.0 upgrade
}

conflict_reports() {
  find "$TEST_PROJECT/.rig/upgrade-conflicts" -name '*.json' -type f 2>/dev/null
}

@test "a preserved customization anchors to the nearer recorded baseline (#942)" {
  install_129
  [ "$status" -eq 0 ]

  # The user edits one line and the file is then preserved through the 1.31.0
  # upgrade: the manifest baseline stays at 1.29.0 while the installed version
  # moves to 1.31.0. This is the state the issue reproduced.
  python3 - "$TEST_PROJECT/$OLD_REL" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
assert "Alpha.\n" in text, text
open(path, "w").write(text.replace("Alpha.\n", "Alpha (my edit).\n", 1))
PY
  printf '1.31.0\n' > "$TEST_PROJECT/.rig/VERSION"

  upgrade_133
  [ "$status" -eq 0 ]

  # The user's line survives on the live path.
  grep -q 'Alpha (my edit).' "$TEST_PROJECT/$NEW_REL"
  # The 1.31.0 paragraph is applied. Against the installed-version base it was
  # treated as a user deletion and dropped; against the recorded 1.29.0
  # baseline it is a clean upstream addition.
  grep -q 'Paragraph added in v1.31.' "$TEST_PROJECT/$NEW_REL"
  # Only the user's edited line is a conflicting block.
  [[ "$output" == *"Carried customization from $OLD_REL into $NEW_REL with conflicts"* ]] || return 1
  # The base choice is recorded, not guessed silently.
  local reports
  reports="$(conflict_reports)"
  [ -n "$reports" ]
  python3 - "$reports" <<'PY'
import json
import sys

docs = [json.load(open(p)) for p in sys.argv[1:]]
entry = next(d for d in docs if d["path"] == ".claude/commands/rig-task.md")
assert entry["base_source"] == "nearest", entry
assert entry["conflict_count"] == 1, entry
PY
}

@test "a resolver refusal keeps its reason and never aborts the merge (#942)" {
  install_129
  [ "$status" -eq 0 ]

  # A stable (non-renamed) customization whose recorded hash matches no
  # released revision and whose installed version is unknown: both bases are
  # unavailable and the resolver refuses. The merge must still run without a
  # base and the report must carry the reason, not an empty result.
  local rel=".claude/commands/rig-help.md"
  python3 - "$TEST_PROJECT" <<'PY'
import json
import sys

project = sys.argv[1]
rel = ".claude/commands/rig-help.md"
bogus = "0" * 64
flat = project + "/.rig/memory/.rig-manifest"
lines = []
for line in open(flat):
    fields = line.rstrip("\n").split(None, 1)
    if len(fields) == 2 and fields[1] == rel:
        line = "%s  %s\n" % (bogus, rel)
    lines.append(line)
open(flat, "w").writelines(lines)
meta = flat + ".json"
doc = json.load(open(meta))
doc["entries"][rel]["sha256"] = bogus
json.dump(doc, open(meta, "w"), indent=2, sort_keys=True)
open(meta, "a").write("\n")
PY
  printf '9.9.9\n' > "$TEST_PROJECT/.rig/VERSION"
  python3 - "$TEST_PROJECT/$rel" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
assert "Stable body.\n" in text, text
open(path, "w").write(text.replace("Stable body.\n", "Stable body (my edit).\n", 1))
PY

  upgrade_133
  [ "$status" -eq 0 ]

  local reports
  reports="$(conflict_reports)"
  [ -n "$reports" ]
  python3 - "$reports" <<'PY'
import json
import sys

docs = [json.load(open(p)) for p in sys.argv[1:]]
entry = next(d for d in docs if d["path"] == ".claude/commands/rig-help.md")
assert entry["kind"] == "refused", entry
assert entry["no_base"] is True, entry
base = next(c for c in entry["conflicts"] if c["path"] == "historical base")
assert base["current"].strip(), base
assert "recorded baseline" in base["current"], base
PY
}

@test "a file that descends from the installed version is not pulled back (#942)" {
  install_129
  [ "$status" -eq 0 ]

  # The manifest still records 1.29.0, but the file was rebaselined at 1.31.0
  # (the shape a normal 1.31 upgrade leaves) and then edited. The installed
  # base is nearer, so the older recorded baseline must not win.
  git -C "$SOURCE" show "v1.31.0:templates/project/$OLD_REL" \
    > "$TEST_PROJECT/$OLD_REL"
  python3 - "$TEST_PROJECT/$OLD_REL" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
open(path, "w").write(text.replace("Alpha.\n", "Alpha (my edit).\n", 1))
PY
  printf '1.31.0\n' > "$TEST_PROJECT/.rig/VERSION"

  upgrade_133
  [ "$status" -eq 0 ]

  # Both shapes are available; the installed one is nearer, so the upstream
  # line change applies cleanly and only the user's edit conflicts. Against the
  # older recorded baseline the same line change would be a second conflict.
  grep -q 'Alpha (my edit).' "$TEST_PROJECT/$NEW_REL"
  grep -q 'Base line one (v1.33).' "$TEST_PROJECT/$NEW_REL"
  [[ "$output" == *"Carried customization from $OLD_REL into $NEW_REL with conflicts"* ]] || return 1
  local reports
  reports="$(conflict_reports)"
  [ -n "$reports" ]
  python3 - "$reports" <<'PY'
import json
import sys

docs = [json.load(open(p)) for p in sys.argv[1:]]
entry = next(d for d in docs if d["path"] == ".claude/commands/rig-task.md")
assert entry["base_source"] == "nearest", entry
assert entry["conflict_count"] == 1, entry
assert entry["conflicts"][0]["current"].strip() == "Alpha (my edit).", entry
PY
}

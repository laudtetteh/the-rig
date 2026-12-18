#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  RENDERER="$REPO_ROOT/installer/generate-opencode-skills.py"
  TEST_ROOT="$(mktemp -d)"
}

teardown() { rm -rf "$TEST_ROOT"; }

@test "OpenCode skill rendering embeds the canonical workflow and substitutes the base branch" {
  cat > "$TEST_ROOT/rig-probe.md" <<'MD'
# Command: /rig-probe

Use [BASE_BRANCH] for the complete workflow.
MD
  run python3 "$RENDERER" --output "$TEST_ROOT/output" --base-branch main "$TEST_ROOT/rig-probe.md"
  [ "$status" -eq 0 ]
  [ -f "$TEST_ROOT/output/rig-probe/SKILL.md" ]
  run python3 - "$TEST_ROOT/output/rig-probe/SKILL.md" <<'PY'
from pathlib import Path
import sys
text = Path(sys.argv[1]).read_text()
assert text.startswith("---\nname: rig-probe\ndescription: Run The Rig rig-probe workflow for this repository.\n---\n\n")
assert "OpenCode project delivery boundary (V2.4.2/V2.4.5/V2.4.6/V2.5.0)" in text
assert "stop that step and report the unavailable" in text
assert "# Command: /rig-probe\n\nUse main for the complete workflow.\n" in text
assert "[BASE_BRANCH]" not in text
assert "references/command.md" not in text
PY
  [ "$status" -eq 0 ]
}

@test "OpenCode skill rendering rejects duplicate names and occupied output without replacing files" {
  printf '# One\n' > "$TEST_ROOT/rig-probe.md"
  mkdir "$TEST_ROOT/other"
  printf '# Two\n' > "$TEST_ROOT/other/rig-probe.md"
  run python3 "$RENDERER" --output "$TEST_ROOT/output" --base-branch main \
    "$TEST_ROOT/rig-probe.md" "$TEST_ROOT/other/rig-probe.md"
  [ "$status" -ne 0 ]
  [ ! -e "$TEST_ROOT/output" ]

  mkdir "$TEST_ROOT/output"
  printf 'user-owned\n' > "$TEST_ROOT/output/keep.txt"
  run python3 "$RENDERER" --output "$TEST_ROOT/output" --base-branch main "$TEST_ROOT/rig-probe.md"
  [ "$status" -ne 0 ]
  [ "$(cat "$TEST_ROOT/output/keep.txt")" = user-owned ]
  [ ! -e "$TEST_ROOT/output/rig-probe" ]

  printf '!`printf unsafe`\n' > "$TEST_ROOT/rig-probe.md"
  run python3 "$RENDERER" --output "$TEST_ROOT/new-output" --base-branch main "$TEST_ROOT/rig-probe.md"
  [ "$status" -ne 0 ]
  [ ! -e "$TEST_ROOT/new-output" ]

  printf 'Run this: !`touch /tmp/marker`\n' > "$TEST_ROOT/rig-probe.md"
  run python3 "$RENDERER" --output "$TEST_ROOT/inline-output" --base-branch main "$TEST_ROOT/rig-probe.md"
  [ "$status" -ne 0 ]
  [ ! -e "$TEST_ROOT/inline-output" ]
}

@test "session-dependent OpenCode skill carries the resolved-session boundary without an entry stop" {
  printf '# Command: /rig-session-end\n\nWrite memory later.\n' > "$TEST_ROOT/rig-session-end.md"
  run python3 "$RENDERER" --output "$TEST_ROOT/output" --base-branch main "$TEST_ROOT/rig-session-end.md"
  [ "$status" -eq 0 ]
  python3 - "$TEST_ROOT/output/rig-session-end/SKILL.md" <<'PY'
from pathlib import Path
import sys
body = Path(sys.argv[1]).read_text()
assert "Resolve the exact session before starting" not in body
assert "Stop before starting this workflow" not in body
assert "OPENCODE_SESSION_ID" in body
assert body.index("OpenCode project delivery boundary") < body.index("# Command: /rig-session-end")
assert "does not install an OpenCode lifecycle, session" not in body
PY
}

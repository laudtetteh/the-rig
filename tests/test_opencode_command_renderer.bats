#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  RENDERER="$REPO_ROOT/installer/generate-opencode-commands.py"
  CASE_DIR="$(mktemp -d)"
}

teardown() { rm -rf "$CASE_DIR"; }

@test "OpenCode command renderer embeds canonical body and preserves Bash examples" {
  printf '# Rig example\nRun $1 against [BASE_BRANCH].\n' > "$CASE_DIR/rig-example.md"
  run python3 "$RENDERER" --output "$CASE_DIR/out" --base-branch main "$CASE_DIR/rig-example.md"
  [ "$status" -eq 0 ]
  [ -f "$CASE_DIR/out/rig-example.md" ]
  grep -F 'description: Run The Rig rig-example workflow' "$CASE_DIR/out/rig-example.md"
  grep -F 'OpenCode project delivery boundary (V2.4.2/V2.4.5/V2.4.6/V2.5.0)' "$CASE_DIR/out/rig-example.md"
  grep -F 'Run ${1} against main.' "$CASE_DIR/out/rig-example.md"
}

@test "OpenCode command renderer refuses shell blocks and template arguments before writing" {
  printf 'unsafe !`touch /tmp/rig-unsafe`\n' > "$CASE_DIR/rig-shell.md"
  run python3 "$RENDERER" --output "$CASE_DIR/out" --base-branch main "$CASE_DIR/rig-shell.md"
  [ "$status" -ne 0 ]
  [ ! -e "$CASE_DIR/out" ]
  printf 'unsafe {{args}}\n' > "$CASE_DIR/rig-args.md"
  run python3 "$RENDERER" --output "$CASE_DIR/out" --base-branch main "$CASE_DIR/rig-args.md"
  [ "$status" -ne 0 ]
  [ ! -e "$CASE_DIR/out" ]
  printf 'unsafe $10\n' > "$CASE_DIR/rig-args.md"
  run python3 "$RENDERER" --output "$CASE_DIR/out" --base-branch main "$CASE_DIR/rig-args.md"
  [ "$status" -ne 0 ]
  [ ! -e "$CASE_DIR/out" ]
}

@test "OpenCode command renderer refuses bare awk dollar zero and preserves safe syntax" {
  printf "awk 'substr(\$0, 2, 1)'\n" > "$CASE_DIR/rig-awk.md"
  run python3 "$RENDERER" --output "$CASE_DIR/out" --base-branch main "$CASE_DIR/rig-awk.md"
  [ "$status" -ne 0 ]
  [ ! -e "$CASE_DIR/out" ]
  printf "awk 'substr(\$(0), 2, 1)'\n" > "$CASE_DIR/rig-awk.md"
  run python3 "$RENDERER" --output "$CASE_DIR/out" --base-branch main "$CASE_DIR/rig-awk.md"
  [ "$status" -eq 0 ]
  grep -F 'substr($(0), 2, 1)' "$CASE_DIR/out/rig-awk.md"
  [ "$(printf 'a \n' | awk 'substr($(0), 2, 1) != " "')" = '' ]
  printf 'unsafe $10\n' > "$CASE_DIR/rig-many.md"
  run python3 "$RENDERER" --output "$CASE_DIR/many" --base-branch main "$CASE_DIR/rig-many.md"
  [ "$status" -ne 0 ]
  [ ! -e "$CASE_DIR/many" ]
}

@test "rendered command corpus keeps awk field syntax and gates session workflows at entry" {
  run python3 "$RENDERER" --output "$CASE_DIR/corpus" --base-branch main \
    "$REPO_ROOT"/templates/project/.claude/commands/rig-*.md
  [ "$status" -eq 0 ]
  python3 - "$CASE_DIR/corpus" <<'PY'
from pathlib import Path
import re
import sys

files = {path.stem: path.read_text() for path in Path(sys.argv[1]).glob("rig-*.md")}
assert files
for name, body in files.items():
    assert "OpenCode project delivery boundary (V2.4.2/V2.4.5/V2.4.6/V2.5.0)" in body, name
    for awk_body in re.findall(r"\bawk\s+'([^']*)'", body):
        assert not re.search(r"\$\{[0-9]+\}", awk_body), (name, awk_body)
for name in ("rig-session-end", "rig-post-merge", "rig-session-name", "rig-handoff", "rig-connector-check"):
    assert "Resolve the exact session before starting" not in files[name], name
    assert "Stop before starting this workflow" not in files[name], name
    assert "OPENCODE_SESSION_ID" in files[name], name
wrap_flat = re.sub(r"\s+", " ", files["rig-session-end"])
assert "does not install an OpenCode lifecycle, session" not in wrap_flat
assert "session-binding adapter" in wrap_flat
assert "automatic wrap obligations" in wrap_flat
assert "local desired_branch=\"${1}\"" in files["rig-task"]
PY
  [ "$(printf 'alpha beta\n' | awk '{print $(1) ":" $(2)}')" = 'alpha:beta' ]
}

@test "OpenCode command renderer rejects collisions and duplicate sources" {
  printf 'body\n' > "$CASE_DIR/rig-example.md"
  printf 'rig-example\n' > "$CASE_DIR/reserved.txt"
  run python3 "$RENDERER" --output "$CASE_DIR/out" --base-branch main \
    --reserved-names "$CASE_DIR/reserved.txt" "$CASE_DIR/rig-example.md"
  [ "$status" -ne 0 ]
  [ ! -e "$CASE_DIR/out" ]
  run python3 "$RENDERER" --output "$CASE_DIR/out" --base-branch main \
    "$CASE_DIR/rig-example.md" "$CASE_DIR/rig-example.md"
  [ "$status" -ne 0 ]
  [ ! -e "$CASE_DIR/out" ]
}

@test "OpenCode command renderer enforces the shipped inventory with no flag" {
  # install.sh does not pass --reserved-names. The refusal must still be real,
  # so the shipped inventory next to the script is the default source.
  run python3 - "$RENDERER" <<'PY'
import importlib.util
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
sys.path.insert(0, str(path.parent))
spec = importlib.util.spec_from_file_location("renderer", path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
assert mod.SHIPPED_RESERVED.name == "reserved-command-names.txt", mod.SHIPPED_RESERVED
reserved = mod.reserved_names(None)
assert reserved == mod.reserved_names(mod.SHIPPED_RESERVED), "default and explicit inventory disagree"
for name in ("access", "claude-approvals", "ship:review", "ship:steward", "motion", "whiteboard"):
    assert name in reserved, name
assert "claude access" not in reserved, "the provider token leaked into the name set"
assert "extra-usage" in reserved, "the superset entry must be reserved"
assert not any(name.startswith("#") for name in reserved)
PY
  [ "$status" -eq 0 ]
}

@test "OpenCode command renderer falls back only when no inventory path is supplied" {
  # The {"init"} fallback exists for the packaging gap: the shipped inventory
  # is missing from the install and no caller named an alternative.
  run python3 - "$RENDERER" <<'PY'
import importlib.util
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
sys.path.insert(0, str(path.parent))
spec = importlib.util.spec_from_file_location("renderer", path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
mod.SHIPPED_RESERVED = pathlib.Path("/nonexistent/rig-shipped-inventory.txt")
assert mod.reserved_names(None) == {"init"}, "the packaging gap must fall open"
PY
  [ "$status" -eq 0 ]

  # An explicitly supplied path that does not exist is a caller error: it must
  # stop the render instead of quietly degrading the gate to {"init"}. This
  # matches the pre-default behaviour of the flag, which raised.
  printf 'body\n' > "$CASE_DIR/rig-example.md"
  run python3 "$RENDERER" --output "$CASE_DIR/out" --base-branch main \
    --reserved-names "$CASE_DIR/missing-reserved.txt" "$CASE_DIR/rig-example.md"
  [ "$status" -ne 0 ]
  [ ! -e "$CASE_DIR/out" ]
  echo "$output" | grep -F "$CASE_DIR/missing-reserved.txt"
  echo "$output" | grep -F "reserved-name inventory not found"
}

@test "OpenCode command renderer refuses a name from the provider-pair inventory format" {
  printf 'body\n' > "$CASE_DIR/rig-example.md"
  printf '# built-in commands\n\nopencode rig-example\n' > "$CASE_DIR/reserved-pairs.txt"
  run python3 "$RENDERER" --output "$CASE_DIR/out" --base-branch main \
    --reserved-names "$CASE_DIR/reserved-pairs.txt" "$CASE_DIR/rig-example.md"
  [ "$status" -ne 0 ]
  [ ! -e "$CASE_DIR/out" ]
}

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

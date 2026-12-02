#!/usr/bin/env bats
#
# Codex concatenates one instruction file per directory from the project root
# down to the working directory and truncates that chain at
# project_doc_max_bytes (#800). These tests pin the measured behaviour of
# codex-cli 0.172.0: the limit covers only the project chain (the global
# $CODEX_HOME/AGENTS.md is included in full and never counted), the budget
# counts file bytes only, and a file that starts before the limit is cut at the
# remaining bytes while every later file is dropped silently.
#
# Codex also loads a project's .codex/config.toml only when the user config
# records trust_level = "trusted" for that project, and an explicit
# project_root_markers = [] makes the working directory the root. Both are
# covered here because either one changes what the check should measure.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  PROJECT="$BATS_TEST_TMPDIR/project"
  HOME_DIR="$BATS_TEST_TMPDIR/home"
  CODEX_DIR="$HOME_DIR/.codex"
  mkdir -p "$PROJECT/bin" "$PROJECT/.rig/memory" "$CODEX_DIR" "$PROJECT/.git/info"
  local helper
  for helper in rig rig-path.py rig-tracker-config.py rig-sprint rig-session-resolve.py rig-snapshot.py; do
    cp "$REPO_ROOT/templates/project/bin/$helper" "$PROJECT/bin/$helper"
  done
  chmod +x "$PROJECT/bin/rig"
  printf 'issue-tracking: none\n' > "$PROJECT/CLAUDE.md"
  git -C "$PROJECT" init -q
}

teardown() {
  chmod -R u+rwX "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

# Pad a file with a repeated character so the byte count is predictable.
write_bytes() {
  python3 - "$1" "$2" <<'PY'
import pathlib, sys
pathlib.Path(sys.argv[1]).write_text("x" * int(sys.argv[2]))
PY
}

set_limit() {
  printf 'project_doc_max_bytes = %s\n' "$1" > "$CODEX_DIR/config.toml"
}

set_fallbacks() {
  printf 'project_doc_fallback_filenames = %s\n' "$1" > "$CODEX_DIR/config.toml"
}

# Codex loads a project's .codex/config.toml only when the user config records
# trust for that project. Codex keys the entry by the canonical project path,
# so write the resolved path. Append after any top-level keys already set.
trust_project() {
  local canonical
  canonical="$(cd "$PROJECT" && pwd -P)"
  cat >> "$CODEX_DIR/config.toml" <<EOF

[projects."$canonical"]
trust_level = "trusted"
EOF
}

run_doctor() {
  local dir="${1:-$PROJECT}"
  cd "$dir"
  run env HOME="$HOME_DIR" CODEX_HOME="$CODEX_DIR" bash "$PROJECT/bin/rig" doctor --json
  cd "$BATS_TEST_DIRNAME"
  DOCTOR_JSON="$output"
  export DOCTOR_JSON
}

# Print one field of the codex_instruction_chain check: state, detail, or fix.
chain_field() {
  DOCTOR_JSON="$DOCTOR_JSON" CHAIN_FIELD="$1" python3 - <<'PY'
import json, os
data = json.loads(os.environ["DOCTOR_JSON"])
item = next(c for c in data["checks"] if c["name"] == "codex_instruction_chain")
print(item.get(os.environ["CHAIN_FIELD"], ""))
PY
}

# The suite shadows `codex` with a no-op stub, so resolve a real CLI explicitly
# and skip the live comparison when one is not installed.
real_codex() {
  local dir candidate
  local IFS=:
  for dir in $PATH; do
    candidate="$dir/codex"
    if [ -x "$candidate" ] && "$candidate" --version 2>/dev/null | grep -q '^codex-cli '; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

@test "a small chain passes and reports the effective limit" {
  write_bytes "$PROJECT/AGENTS.md" 1000
  run_doctor
  [ "$(chain_field state)" = "pass" ]
  chain_field detail | grep -Fq "1000 bytes (3% of the 32768-byte project_doc_max_bytes limit"
}

@test "the advisory threshold is inclusive at 80 percent and exclusive below it" {
  set_limit 1000

  write_bytes "$PROJECT/AGENTS.md" 799
  run_doctor
  [ "$(chain_field state)" = "pass" ]

  write_bytes "$PROJECT/AGENTS.md" 800
  run_doctor
  [ "$(chain_field state)" = "advisory" ]
  chain_field detail | grep -Fq "80% of the 1000-byte"

  write_bytes "$PROJECT/AGENTS.md" 1000
  run_doctor
  [ "$(chain_field state)" = "advisory" ]
}

@test "the limit is inclusive and one byte over fails" {
  set_limit 1000

  write_bytes "$PROJECT/AGENTS.md" 1000
  run_doctor
  [ "$(chain_field state)" = "advisory" ]
  chain_field detail | grep -Fq "nothing is truncated"

  write_bytes "$PROJECT/AGENTS.md" 1001
  run_doctor
  [ "$(chain_field state)" = "fail" ]
  chain_field detail | grep -Fq "first truncation hits AGENTS.md (keeps 1000 bytes)"
  chain_field fix | grep -Fq "raise project_doc_max_bytes"
  chain_field fix | grep -Fq "nested AGENTS.md files"
}

@test "a configured non-default limit changes the verdict" {
  write_bytes "$PROJECT/AGENTS.md" 2000

  set_limit 1000
  run_doctor
  [ "$(chain_field state)" = "fail" ]

  set_limit 2500
  run_doctor
  [ "$(chain_field state)" = "advisory" ]

  set_limit 100000
  run_doctor
  [ "$(chain_field state)" = "pass" ]
  chain_field detail | grep -Fq "100000-byte project_doc_max_bytes limit"
}

@test "the global AGENTS.md is reported but never counted against the limit" {
  set_limit 2000
  write_bytes "$PROJECT/AGENTS.md" 1000
  write_bytes "$CODEX_DIR/AGENTS.md" 50000

  run_doctor
  [ "$(chain_field state)" = "pass" ]
  chain_field detail | grep -Fq "1000 bytes (50% of the 2000-byte"
  chain_field detail | grep -Fq "global"
  chain_field detail | grep -Fq "not counted against this limit"
}

@test "a higher-precedence AGENTS.override.md makes the fallback file irrelevant" {
  set_limit 32768
  set_fallbacks '["CLAUDE.md"]'
  printf 'override wins\n' > "$PROJECT/AGENTS.override.md"
  write_bytes "$PROJECT/CLAUDE.md" 40000

  run_doctor
  [ "$(chain_field state)" = "pass" ]
  chain_field detail | grep -Fq "AGENTS.override.md 14 B"
  if chain_field detail | grep -Fq "CLAUDE.md"; then
    return 1
  fi
}

@test "at most one file is taken per directory, fallbacks last" {
  set_limit 32768
  set_fallbacks '["TEAM.md"]'
  printf 'agents wins\n' > "$PROJECT/AGENTS.md"
  printf 'fallback loses\n' > "$PROJECT/TEAM.md"

  run_doctor
  chain_field detail | grep -Fq "AGENTS.md 12 B"
  if chain_field detail | grep -Fq "TEAM.md"; then
    return 1
  fi
}

@test "the precedence order and truncation arithmetic do not need the Codex binary" {
  set_limit 20
  mkdir -p "$PROJECT/sub/deep"
  write_bytes "$PROJECT/AGENTS.md" 11
  printf 'SUB_OVERRIDE\n' > "$PROJECT/sub/AGENTS.override.md"
  printf 'SUB_AGENTS\n' > "$PROJECT/sub/AGENTS.md"
  write_bytes "$PROJECT/sub/deep/AGENTS.md" 100

  run_doctor "$PROJECT/sub/deep"
  local detail
  detail="$(chain_field detail)"
  [ "$(chain_field state)" = "fail" ]
  case "$detail" in
    *"AGENTS.md 11 B, sub/AGENTS.override.md 13 B, sub/deep/AGENTS.md 100 B"*) ;;
    *) printf 'unexpected chain order: %s\n' "$detail"; return 1 ;;
  esac
  printf '%s' "$detail" | grep -Fq "first truncation hits sub/AGENTS.override.md (keeps 9 bytes)"
  if printf '%s' "$detail" | grep -Fq "sub/AGENTS.md"; then
    return 1
  fi
}

@test "an advisory carries a machine-readable fix" {
  set_limit 1000
  write_bytes "$PROJECT/AGENTS.md" 800

  run_doctor
  [ "$(chain_field state)" = "advisory" ]
  chain_field fix | grep -Fq "raise project_doc_max_bytes"
}

@test "an untrusted project's .codex/config.toml is ignored" {
  cat > "$CODEX_DIR/config.toml" <<'EOF'
project_doc_max_bytes = 1000
project_doc_fallback_filenames = ["BIG.md", "CLAUDE.md"]
EOF
  mkdir -p "$PROJECT/.codex"
  printf 'project_doc_fallback_filenames = ["CLAUDE.md"]\n' > "$PROJECT/.codex/config.toml"
  write_bytes "$PROJECT/BIG.md" 1200
  write_bytes "$PROJECT/CLAUDE.md" 100

  run_doctor
  [ "$(chain_field state)" = "fail" ]
  chain_field detail | grep -Fq "BIG.md 1200 B"
  chain_field detail | grep -Fq "not load project config"
  chain_field detail | grep -Fq "trust_level=not recorded"
  if chain_field detail | grep -Fq "CLAUDE.md 100 B"; then
    return 1
  fi

  run env CODEX_HOME="$CODEX_DIR" python3 "$REPO_ROOT/installer/merge-codex-config.py" --chain-report "$PROJECT"
  [ "$(printf '%s' "$output" | cut -f1)" = "fail" ]
  printf '%s' "$output" | grep -Fq "BIG.md 1200 B"
}

@test "a trusted project applies its .codex/config.toml" {
  cat > "$CODEX_DIR/config.toml" <<'EOF'
project_doc_max_bytes = 1000
project_doc_fallback_filenames = ["BIG.md", "CLAUDE.md"]
EOF
  trust_project
  mkdir -p "$PROJECT/.codex"
  printf 'project_doc_fallback_filenames = ["CLAUDE.md"]\n' > "$PROJECT/.codex/config.toml"
  write_bytes "$PROJECT/BIG.md" 1200
  write_bytes "$PROJECT/CLAUDE.md" 100

  run_doctor
  [ "$(chain_field state)" = "pass" ]
  chain_field detail | grep -Fq "CLAUDE.md 100 B"
  chain_field detail | grep -Fq "$(cd "$PROJECT" && pwd -P) is trusted in"
  if chain_field detail | grep -Fq "BIG.md"; then
    return 1
  fi
}

@test "trust is keyed by the canonical project path, like Codex" {
  local logical canonical
  ( cd "$PROJECT" && pwd -L ) > "$BATS_TEST_TMPDIR/logical"
  ( cd "$PROJECT" && pwd -P ) > "$BATS_TEST_TMPDIR/canonical"
  logical="$(cat "$BATS_TEST_TMPDIR/logical")"
  canonical="$(cat "$BATS_TEST_TMPDIR/canonical")"
  [ "$logical" != "$canonical" ] || skip "temporary path is already canonical"

  cat > "$CODEX_DIR/config.toml" <<EOF
project_doc_max_bytes = 1000
project_doc_fallback_filenames = ["BIG.md", "CLAUDE.md"]

[projects."$logical"]
trust_level = "trusted"
EOF
  mkdir -p "$PROJECT/.codex"
  printf 'project_doc_fallback_filenames = ["CLAUDE.md"]\n' > "$PROJECT/.codex/config.toml"
  write_bytes "$PROJECT/BIG.md" 1200
  write_bytes "$PROJECT/CLAUDE.md" 100

  run_doctor
  [ "$(chain_field state)" = "fail" ]
  chain_field detail | grep -Fq "BIG.md 1200 B"
}

@test "project_root_markers = [] makes the working directory the root" {
  printf 'project_root_markers = []\n' > "$CODEX_DIR/config.toml"
  mkdir -p "$PROJECT/sub"
  write_bytes "$PROJECT/AGENTS.md" 10
  write_bytes "$PROJECT/sub/AGENTS.md" 20

  run_doctor "$PROJECT/sub"
  [ "$(chain_field state)" = "pass" ]
  chain_field detail | grep -Fq "project chain 1 file(s), 20 bytes"
  chain_field detail | grep -Fq "AGENTS.md 20 B"
}

@test "the fix hint names the config file that set the limit" {
  local canonical
  canonical="$(cd "$PROJECT" && pwd -P)"
  printf '\n[projects."%s"]\ntrust_level = "trusted"\n' "$canonical" > "$CODEX_DIR/config.toml"
  mkdir -p "$PROJECT/.codex"
  printf 'project_doc_max_bytes = 10\n' > "$PROJECT/.codex/config.toml"
  write_bytes "$PROJECT/AGENTS.md" 100

  run_doctor
  [ "$(chain_field state)" = "fail" ]
  chain_field fix | grep -Fq "$PROJECT/.codex/config.toml"
  if chain_field fix | grep -Fq "$CODEX_DIR/config.toml"; then
    return 1
  fi

  run env CODEX_HOME="$CODEX_DIR" python3 "$REPO_ROOT/installer/merge-codex-config.py" --chain-report "$PROJECT"
  [ "$(printf '%s' "$output" | cut -f1)" = "fail" ]
  printf '%s' "$output" | cut -f3 | grep -Fq "$PROJECT/.codex/config.toml"
}

@test "multiline arrays are read without tomllib, matching doctor" {
  cat > "$CODEX_DIR/config.toml" <<'EOF'
project_doc_max_bytes = 10000
project_doc_fallback_filenames = [
  "CLAUDE.md",
]
project_root_markers = [
  ".git",
]
EOF
  write_bytes "$PROJECT/CLAUDE.md" 9000

  export _RIG_TEST_NO_TOMLLIB=1
  run_doctor
  [ "$(chain_field state)" = "advisory" ]
  chain_field detail | grep -Fq "CLAUDE.md 9000 B"

  run env _RIG_TEST_NO_TOMLLIB=1 CODEX_HOME="$CODEX_DIR" \
    python3 "$REPO_ROOT/installer/merge-codex-config.py" --chain-report "$PROJECT"
  [ "$(printf '%s' "$output" | cut -f1)" = "advisory" ]
  printf '%s' "$output" | grep -Fq "CLAUDE.md 9000 B"
}

@test "the install preflight resolves the root above a nested target" {
  local outer="$BATS_TEST_TMPDIR/outer"
  mkdir -p "$outer/.git" "$outer/sub/target"
  write_bytes "$outer/AGENTS.md" 10
  write_bytes "$outer/sub/target/AGENTS.md" 20
  printf 'project_doc_max_bytes = 32768\n' > "$CODEX_DIR/config.toml"

  run env CODEX_HOME="$CODEX_DIR" python3 "$REPO_ROOT/installer/merge-codex-config.py" \
    --chain-report "$outer/sub/target"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Fq "2 file(s), 30 bytes"
  printf '%s' "$output" | grep -Fq "AGENTS.md 10 B, sub/target/AGENTS.md 20 B"
}

@test "the computed chain matches the files Codex actually loads" {
  CODEX_BIN="$(real_codex)" || skip "no real codex CLI on PATH"
  set_limit 32768
  mkdir -p "$PROJECT/sub/deep"
  printf 'ROOT_TOKEN\n' > "$PROJECT/AGENTS.md"
  printf 'SUB_AGENTS\n' > "$PROJECT/sub/AGENTS.md"
  printf 'SUB_OVERRIDE\n' > "$PROJECT/sub/AGENTS.override.md"
  printf 'DEEP_TOKEN\n' > "$PROJECT/sub/deep/AGENTS.md"

  run_doctor "$PROJECT/sub/deep"
  local detail
  detail="$(chain_field detail)"
  [ "$(chain_field state)" = "pass" ]
  case "$detail" in
    *"AGENTS.md 11 B, sub/AGENTS.override.md 13 B, sub/deep/AGENTS.md 11 B"*) ;;
    *) printf 'unexpected chain: %s\n' "$detail"; return 1 ;;
  esac

  ( cd "$PROJECT/sub/deep" && CODEX_HOME="$CODEX_DIR" "$CODEX_BIN" debug prompt-input "hi" ) \
    > "$BATS_TEST_TMPDIR/prompt-input.json" 2>"$BATS_TEST_TMPDIR/codex.err"
  python3 - "$BATS_TEST_TMPDIR/prompt-input.json" <<'PY'
import json, sys
items = json.load(open(sys.argv[1]))
text = ""
for item in items:
    content = item.get("content")
    body = content if isinstance(content, str) else " ".join(
        part.get("text", "") for part in content or [] if isinstance(part, dict))
    if "instructions for" in body and item.get("role") == "user":
        text = body
assert text, items
instructions = text.split("<INSTRUCTIONS>", 1)[1].split("</INSTRUCTIONS>", 1)[0]
order = [token for token in ("ROOT_TOKEN", "SUB_OVERRIDE", "DEEP_TOKEN") if token in instructions]
assert order == ["ROOT_TOKEN", "SUB_OVERRIDE", "DEEP_TOKEN"], (order, instructions[:400])
assert "SUB_AGENTS" not in instructions, instructions[:400]
assert instructions.count("\n") >= 5, repr(instructions)
PY
}

@test "the truncated file and the kept byte count match Codex" {
  CODEX_BIN="$(real_codex)" || skip "no real codex CLI on PATH"
  set_limit 20
  mkdir -p "$PROJECT/sub/deep"
  printf 'ROOT_TOKEN\n' > "$PROJECT/AGENTS.md"
  printf 'SUB_OVERRIDE\n' > "$PROJECT/sub/AGENTS.override.md"

  run_doctor "$PROJECT/sub/deep"
  [ "$(chain_field state)" = "fail" ]
  chain_field detail | grep -Fq "first truncation hits sub/AGENTS.override.md (keeps 9 bytes)"

  ( cd "$PROJECT/sub/deep" && CODEX_HOME="$CODEX_DIR" "$CODEX_BIN" debug prompt-input "hi" ) \
    > "$BATS_TEST_TMPDIR/prompt-input.json" 2>"$BATS_TEST_TMPDIR/codex.err"
  python3 - "$BATS_TEST_TMPDIR/prompt-input.json" <<'PY'
import json, sys
items = json.load(open(sys.argv[1]))
text = ""
for item in items:
    content = item.get("content")
    body = content if isinstance(content, str) else " ".join(
        part.get("text", "") for part in content or [] if isinstance(part, dict))
    if "instructions for" in body and item.get("role") == "user":
        text = body
instructions = text.split("<INSTRUCTIONS>", 1)[1].split("</INSTRUCTIONS>", 1)[0]
project = instructions.strip("\n")
assert project == "ROOT_TOKEN\n\n\nSUB_OVERR", repr(project)
PY
}

@test "the install preflight reports the same chain as doctor" {
  set_limit 20
  mkdir -p "$PROJECT/.codex"
  write_bytes "$PROJECT/AGENTS.md" 21
  printf 'project_doc_fallback_filenames = ["CLAUDE.md"]\n' > "$PROJECT/.codex/config.toml"

  run_doctor "$PROJECT"
  doctor_state="$(chain_field state)"
  doctor_detail="$(chain_field detail)"
  [ "$doctor_state" = "fail" ]
  printf '%s' "$doctor_detail" | grep -Fq "1 file(s), 21 bytes"
  printf '%s' "$doctor_detail" | grep -Fq "first truncation hits AGENTS.md (keeps 20 bytes)"

  run env CODEX_HOME="$CODEX_DIR" python3 "$REPO_ROOT/installer/merge-codex-config.py" --chain-report "$PROJECT"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | cut -f1)" = "$doctor_state" ]
  printf '%s' "$output" | grep -Fq "1 file(s), 21 bytes"
  printf '%s' "$output" | grep -Fq "first truncation hits AGENTS.md (keeps 20 bytes)"
}

@test "the install preflight counts the fallback the merge would add" {
  set_limit 250
  trust_project
  write_bytes "$PROJECT/CLAUDE.md" 300

  run env CODEX_HOME="$CODEX_DIR" python3 "$REPO_ROOT/installer/merge-codex-config.py" --chain-report "$PROJECT"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | cut -f1)" = "fail" ]
  printf '%s' "$output" | grep -Fq "CLAUDE.md 300 B"
}

@test "an unconfigured project is skipped, not failed" {
  run_doctor
  [ "$(chain_field state)" = "skipped" ]
  chain_field detail | grep -Fq "no project instruction files"
}

@test "an unreadable Codex config is skipped, not failed" {
  printf 'project_doc_max_bytes = not-a-number\n' > "$CODEX_DIR/config.toml"
  write_bytes "$PROJECT/AGENTS.md" 100
  run_doctor
  [ "$(chain_field state)" = "skipped" ]
  chain_field detail | grep -Fq "Codex config is unreadable"
}

@test "install warns without failing when the chain exceeds the limit" {
  set_limit 5
  trust_project
  run env HOME="$HOME_DIR" bash "$REPO_ROOT/install.sh" --project-only \
    --project-agent codex --target "$PROJECT" --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Fq "Codex instruction chain is over its limit"
  printf '%s' "$output" | grep -Fq "raise project_doc_max_bytes"
}

@test "install warns when the chain report cannot be evaluated" {
  local shim="$BATS_TEST_TMPDIR/shim" real_python3
  mkdir -p "$shim"
  real_python3="$(command -v python3)"
  cat > "$shim/python3" <<SH
#!/bin/sh
for arg in "\$@"; do
  if [ "\$arg" = "--chain-report" ]; then
    echo "evaluator exploded" >&2
    exit 1
  fi
done
exec "$real_python3" "\$@"
SH
  chmod +x "$shim/python3"

  run env PATH="$shim:$PATH" HOME="$HOME_DIR" bash "$REPO_ROOT/install.sh" --project-only \
    --project-agent codex --target "$PROJECT" --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Fq "Could not evaluate the Codex instruction chain: evaluator exploded"
}

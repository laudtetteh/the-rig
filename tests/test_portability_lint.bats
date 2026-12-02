#!/usr/bin/env bats

setup() {
  export REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export CASE_DIR="$BATS_TEST_TMPDIR/case"
  mkdir -p "$CASE_DIR/docs"
  git -C "$CASE_DIR" init -q
  export LINT="$BATS_TEST_DIRNAME/lint-portability.py"
}

@test "shipped portability guidance uses PATH tools and portable migration examples" {
  local kickoff="$REPO_ROOT/templates/project/.claude/commands/rig-kickoff.md"
  local adapter="$REPO_ROOT/templates/project/.codex/hooks/rig-adapter.sh"
  local upgrade="$REPO_ROOT/templates/project/.claude/commands/rig-upgrade.md"
  local workflow="$REPO_ROOT/templates/project/.rig/processes/UPGRADE_WORKFLOW.md"
  if grep -Fq '/usr/bin/grep' "$kickoff"; then return 1; fi
  if grep -Fq '/usr/bin/grep' "$adapter"; then return 1; fi
  grep -Fq 'command -v grep' "$kickoff"
  grep -Fq 'command -v grep' "$adapter"
  if grep -Fq '/Users/*/' "$upgrade"; then return 1; fi
  grep -Fq 'sha256sum' "$upgrade"
  grep -Fq 'shasum -a 256' "$upgrade"
  grep -Fq 'sha256sum' "$workflow"
  grep -Fq 'shasum -a 256' "$workflow"
  grep -Fq 'Bash 3.2+' "$REPO_ROOT/README.md"
  grep -Fq 'Python 3.9+' "$REPO_ROOT/README.md"
  grep -Fq 'Git 2.23+' "$REPO_ROOT/README.md"
  grep -Fq 'jq` is not required' "$REPO_ROOT/README.md"
}

@test "portability lint permits the approved README pilot credit" {
  printf 'It was subsequently piloted on [%s%s.org](https://%sculture.org), a shared-repo platform.\n' '4' 'Culture' '4' > "$CASE_DIR/README.md"
  git -C "$CASE_DIR" add README.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 0 ]
}

@test "portability lint rejects a second README pilot mention" {
  printf 'The private pilot was %s%s.\n' '4' 'Culture' > "$CASE_DIR/README.md"
  git -C "$CASE_DIR" add README.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *pilot_name* ]] || return 1
}

@test "portability lint rejects private names and home paths in tracked docs" {
  printf 'Name: %s%s\nPath: /Users/%s/code\n' beacon avenue actual-person > "$CASE_DIR/docs/example.md"
  git -C "$CASE_DIR" add docs/example.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *private_identifier* && "$output" == *personal_home* ]] || return 1
}

@test "portability lint ignores untracked local notes" {
  printf 'Name: %s%s\n' beacon avenue > "$CASE_DIR/docs/local.md"
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 0 ]
}

@test "portability lint distinguishes suffixed mktemp templates from portable forms" {
  mkdir -p "$CASE_DIR/scripts"
  printf 'a="$(mktemp /tmp/rig-example-%s.json)"\nb="$(mktemp /tmp/rig-example-%s/child)"\nc="$(mktemp /tmp/rig-example-%s:suffix)"\nd="$(mktemp /tmp/rig-example-%s+suffix)"\ne="$(mktemp /tmp/rig-example-%s,suffix)"\n' \
    XXXXXX XXXXXX XXXXXX XXXXXX XXXXXX > "$CASE_DIR/scripts/template.sh"
  git -C "$CASE_DIR" add scripts/template.sh
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ]
  [ "$(printf '%s\n' "$output" | grep -c 'mktemp_suffix')" -eq 5 ] || return 1

  printf 'a="$(mktemp "${TMPDIR:-/tmp}/rig-example.%s")"\nb="$(mktemp -d /tmp/rig-dir-%s)"\nc="$(mktemp "${f}.tmp.%s")"\n' \
    XXXXXX XXXXXX XXXXXX > "$CASE_DIR/scripts/template.sh"
  git -C "$CASE_DIR" add scripts/template.sh
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 0 ]
}

@test "template portability lint rejects maintainer checkouts, internal tickets, and stale paths" {
  mkdir -p "$CASE_DIR/templates/project/.rig/processes"
  printf 'Installer source: ~/tools/the-rig\nHistorical note: PR #452 was open in lane 444-C\nImport: PROFILE_PATH\nReported only in The Rig\047s own source checkout.\n' > "$CASE_DIR/templates/project/.rig/processes/example.md"
  git -C "$CASE_DIR" add templates/project/.rig/processes/example.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *rig_dev_reference* ]] || return 1
  [ "$(printf '%s\n' "$output" | grep -c rig_dev_reference)" -eq 4 ] || return 1
}

@test "template portability lint rejects full-suite examples and unqualified opt-in commands" {
  mkdir -p "$CASE_DIR/templates/project/.rig/processes"
  printf 'Run `bats tests/` for the full local suite.\nRun `bats tests/*.bats` for the full local suite.\nUse `/rig-gaps` to submit this note.\n' > "$CASE_DIR/templates/project/.rig/processes/example.md"
  git -C "$CASE_DIR" add templates/project/.rig/processes/example.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *full_bats_suite* && "$output" == *unconditional_contribute_command* ]] || return 1
  [ "$(printf '%s\n' "$output" | grep -c full_bats_suite)" -eq 2 ] || return 1

  printf 'If installed with `--contribute`, use `/rig-gaps` to submit this note.\n' > "$CASE_DIR/templates/project/.rig/processes/example.md"
  git -C "$CASE_DIR" add templates/project/.rig/processes/example.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 0 ]
}

@test "shipped templates name only global skills the installer writes" {
  run python3 "$LINT" --root "$REPO_ROOT"
  [ "$status" -eq 0 ]
  [[ "$output" != *unknown_global_skill* ]] || return 1
}

@test "portability lint rejects a global skill reference the installer never writes" {
  mkdir -p "$CASE_DIR/templates/global/skills" "$CASE_DIR/templates/global/rig-rules"
  printf '# Skill: rig-review-basics\n' > "$CASE_DIR/templates/global/skills/rig-review-basics.md"
  printf '| Code review basics | "review this" | `~/.claude/skills/rig-review-basics/SKILL.md` |\n' > "$CASE_DIR/templates/global/rig-rules/global-skills.md"
  git -C "$CASE_DIR" add templates
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 0 ]

  printf '| Refactor | "refactor this to..." | `~/.claude/skills/refactor/SKILL.md` |\n| Write tests | "write tests for..." | `~/.claude/skills/write-tests.md` |\n' >> "$CASE_DIR/templates/global/rig-rules/global-skills.md"
  git -C "$CASE_DIR" add templates
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *unknown_global_skill:refactor* ]] || return 1
  [[ "$output" == *unknown_global_skill:write-tests* ]] || return 1
  [ "$(printf '%s\n' "$output" | grep -c unknown_global_skill)" -eq 2 ] || return 1
}

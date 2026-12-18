#!/usr/bin/env bats

setup() {
  export REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export CASE_DIR="$BATS_TEST_TMPDIR/case"
  mkdir -p "$CASE_DIR/docs" "$CASE_DIR/installer"
  printf 'laudtetteh/the-rig\n' > "$CASE_DIR/installer/upstream-repo.txt"
  git -C "$CASE_DIR" init -q
  git -C "$CASE_DIR" add installer/upstream-repo.txt
  export LINT="$BATS_TEST_DIRNAME/lint-portability.py"
}

@test "shipped portability guidance uses PATH tools and portable migration examples" {
  local kickoff="$REPO_ROOT/templates/project/.claude/commands/rig-kickoff.md"
  local adapter="$REPO_ROOT/templates/project/.codex/hooks/rig-adapter.sh"
  local upgrade="$REPO_ROOT/templates/project/.claude/commands/rig-self-upgrade.md"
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
  printf 'Run `bats tests/` for the full local suite.\nRun `bats tests/*.bats` for the full local suite.\nUse `/rig-self-feedback` to submit this note.\n' > "$CASE_DIR/templates/project/.rig/processes/example.md"
  git -C "$CASE_DIR" add templates/project/.rig/processes/example.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *full_bats_suite* && "$output" == *unconditional_contribute_command* ]] || return 1
  [ "$(printf '%s\n' "$output" | grep -c full_bats_suite)" -eq 2 ] || return 1

  printf 'If installed with `--contribute`, use `/rig-self-feedback` to submit this note.\n' > "$CASE_DIR/templates/project/.rig/processes/example.md"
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

@test "portability lint rejects a personal home path on every platform" {
  cat > "$CASE_DIR/docs/homes.md" <<'EOF'
Unix with a trailing slash: /Users/actual-person/projects
Unix without a trailing slash: /Users/actual-person
Linux home: /home/alice/work
Root home: /root/.config
Windows path: C:\Users\Tess\AppData
Windows account only: C:\Users\Tess
EOF
  git -C "$CASE_DIR" add docs/homes.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ] || return 1
  [ "$(printf '%s\n' "$output" | grep -c personal_home)" -eq 6 ] || return 1
}

@test "portability lint permits documented home placeholders and OS-owned accounts" {
  cat > "$CASE_DIR/docs/homes.md" <<'EOF'
Documented placeholders: /Users/you/rig, /Users/user/x, /Users/name/y, /Users/dev/z, /Users/.rig/projects
OS-owned accounts: /Users/Shared/Relocated Items, /Users/runner/work
Linux placeholder: /home/user
Windows placeholder: C:\Users\you\AppData
Shell-variable roots are test scaffolding: "$TEST_ROOT/home/.codex" and ${TMPDIR}/Users/example/x
EOF
  git -C "$CASE_DIR" add docs/homes.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 0 ] || return 1
}

@test "portability lint allows reviewed GitHub slugs and rejects an unreviewed one" {
  mkdir -p "$CASE_DIR/templates/project/.claude/commands"
  printf 'See [gitleaks](https://github.com/gitleaks/gitleaks) and clone git@github.com:owner/project.git.\n' \
    > "$CASE_DIR/templates/project/.claude/commands/example.md"
  printf 'A backticked path is not a repository: `tests/test_example.bats`.\n' \
    >> "$CASE_DIR/templates/project/.claude/commands/example.md"
  git -C "$CASE_DIR" add templates
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 0 ] || return 1

  printf 'Issues are filed in https://github.com/stranger/private-repo.\n' \
    >> "$CASE_DIR/templates/project/.claude/commands/example.md"
  git -C "$CASE_DIR" add templates
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ] || return 1
  [[ "$output" == *unknown_github_slug:stranger/private-repo* ]] || return 1
}

@test "portability lint allows placeholder and provider mailboxes but rejects a personal address" {
  cat > "$CASE_DIR/docs/mail.md" <<'EOF'
Placeholders: jane@example.org, fixture@example.test, you@example.invalid, test@test.com
Provider mailboxes: noreply@anthropic.com, git@github.com, bot@users.noreply.github.com
EOF
  git -C "$CASE_DIR" add docs/mail.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 0 ] || return 1

  printf 'Write to maintainer@realmail.dev for access.\n' >> "$CASE_DIR/docs/mail.md"
  git -C "$CASE_DIR" add docs/mail.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ] || return 1
  [[ "$output" == *unknown_email:maintainer@realmail.dev* ]] || return 1
}

@test "portability lint rejects a commit author name in a tracked file outside LICENSE" {
  git -C "$CASE_DIR" add docs
  git -C "$CASE_DIR" -c user.name="Ada Maintainer" -c user.email="ada@users.noreply.github.com" \
    -c commit.gpgsign=false commit -qm "seed identity"
  printf 'Reviewed by Ada Maintainer.\n' > "$CASE_DIR/docs/notes.md"
  git -C "$CASE_DIR" add docs/notes.md
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ] || return 1
  [[ "$output" == *committed_identity:Ada\ Maintainer* ]] || return 1

  rm -f "$CASE_DIR/docs/notes.md"
  printf 'Copyright (c) 2026 Ada Maintainer\n' > "$CASE_DIR/LICENSE"
  git -C "$CASE_DIR" add -A
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 0 ] || return 1
}

@test "portability lint enforces the single-source upstream repository slug" {
  mkdir -p "$CASE_DIR/templates/project/.claude/commands"
  printf 'File gaps in `laudtetteh/the-rig` and read https://github.com/laudtetteh/the-rig.\n' \
    > "$CASE_DIR/templates/project/.claude/commands/example.md"
  git -C "$CASE_DIR" add templates
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 0 ] || return 1

  printf 'acme/fork\n' > "$CASE_DIR/installer/upstream-repo.txt"
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ] || return 1
  [[ "$output" == *upstream_slug_mismatch:laudtetteh/the-rig* ]] || return 1

  printf 'File gaps in `acme/fork` with --repo acme/fork.\n' \
    > "$CASE_DIR/templates/project/.claude/commands/example.md"
  git -C "$CASE_DIR" add templates
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 0 ] || return 1

  printf 'acme/fork\nalt/fork\n' > "$CASE_DIR/installer/upstream-repo.txt"
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ] || return 1
  [[ "$output" == *upstream_repo_invalid* ]] || return 1
}

@test "template dev-reference rules apply to non-markdown template files" {
  mkdir -p "$CASE_DIR/templates/project/bin"
  cat > "$CASE_DIR/templates/project/bin/example.sh" <<'EOF'
# Gauntlet history lives in issue #452.
# Run `bats tests/` before shipping.
# Use /rig-self-feedback to report this.
# Status: CI pending on the maintainer machine.
# Clone the source to ~/tools/rig-next.
EOF
  git -C "$CASE_DIR" add templates
  run python3 "$LINT" --root "$CASE_DIR"
  [ "$status" -eq 1 ] || return 1
  [ "$(printf '%s\n' "$output" | grep -c rig_dev_reference)" -eq 3 ] || return 1
  [ "$(printf '%s\n' "$output" | grep -c full_bats_suite)" -eq 1 ] || return 1
  [ "$(printf '%s\n' "$output" | grep -c unconditional_contribute_command)" -eq 1 ] || return 1
}

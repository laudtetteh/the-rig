#!/usr/bin/env bats
# `pr-host: github|none` and `--no-github-templates` (issue #704). Under none,
# the ship command and process make no `gh pr` call and stop after push with a
# manual PR checklist. Non-GitHub tracker installs can omit .github/.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
load timeout

setup() {
  CASE_DIR="$BATS_TEST_TMPDIR/project"
  mkdir -p "$CASE_DIR/bin"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$CASE_DIR/bin/rig-config"
  chmod +x "$CASE_DIR/bin/rig-config"
  git -C "$CASE_DIR" init -q
  printf 'issue-tracking: github\n' > "$CASE_DIR/CLAUDE.md"
}

# install_project NAME [extra flags...] — fresh project install with Claude.
install_project() {
  local name="$1"; shift
  local target="$BATS_TEST_TMPDIR/$name"
  local home="$BATS_TEST_TMPDIR/home-$name"
  mkdir -p "$target" "$home"
  git -C "$target" init -q
  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-180}" env HOME="$home" \
    bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name "$name" --tracking repo --strategy merge --project-agent claude "$@" </dev/null
  PROJECT="$target"
}

read_pr_host() {
  run bash -c 'cd "$1" && bin/rig-config get CLAUDE.md pr-host --default github --choices github,none' _ "$CASE_DIR"
}

@test "pr-host reads as github by default and none when configured" {
  read_pr_host
  [ "$status" -eq 0 ]
  [ "$output" = "github" ]

  printf 'pr-host: none\n' > "$CASE_DIR/CLAUDE.md"
  read_pr_host
  [ "$status" -eq 0 ]
  [ "$output" = "none" ]

  printf 'pr-host: gitlab\n' > "$CASE_DIR/CLAUDE.md"
  read_pr_host
  [ "$status" -eq 2 ]
}

@test "rig-ship gates every gh pr call behind the configured PR host" {
  local ship="$REPO_ROOT/templates/project/.claude/commands/rig-ship.md"
  grep -Fq 'pr-host-read:start' "$ship"
  grep -Fq 'rig-config get CLAUDE.md pr-host --default github --choices github,none' "$ship"
  grep -Fq '**no `gh pr` call at all**' "$ship"
  grep -Fq 'Manual PR checklist (pr-host: none):' "$ship"
  grep -Fq 'git push -u "$PUSH_REMOTE" "$BRANCH"' "$ship"

  # The manual block comes before the first unconditional `gh pr` command, and
  # the PR-existence lookup sits after it, inside the github path.
  python3 - "$ship" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
stop = text.index("Manual PR checklist (pr-host: none):")
lookup = text.index("EXISTING_PR=$(gh pr list")
assert stop < lookup, (stop, lookup)
gate = text.index('if [[ "$PR_HOST" == "github" ]]; then')
assert gate < lookup, (gate, lookup)
PY
}

@test "SHIP_WORKFLOW gates the PR steps and stops after push under none" {
  local flow="$REPO_ROOT/templates/project/.rig/processes/SHIP_WORKFLOW.md"
  grep -Fq 'pr-host-read:start' "$flow"
  grep -Fq 'rig-config get CLAUDE.md pr-host --default github --choices github,none' "$flow"
  grep -Fq '**If `PR_HOST` is `none`:**' "$flow"
  grep -Fq 'Manual PR checklist (pr-host: none):' "$flow"
  grep -Fq 'Step 8 — Review PR metadata at the merge boundary' "$flow"
}

@test "fresh GitHub install keeps .github/ templates" {
  install_project gh-default
  [ "$status" -eq 0 ]
  [ -f "$PROJECT/.github/PULL_REQUEST_TEMPLATE.md" ]
  [ -d "$PROJECT/.github/ISSUE_TEMPLATE" ]
}

@test "--no-github-templates omits .github/ without touching other components" {
  install_project no-templates --no-github-templates
  [ "$status" -eq 0 ]
  [ ! -e "$PROJECT/.github" ]
  [ -f "$PROJECT/CLAUDE.md" ]
  [ -f "$PROJECT/PROJECT_BRIEF.md" ]
}

@test "a non-GitHub tracker omits .github/ by default" {
  local target="$BATS_TEST_TMPDIR/jira"
  mkdir -p "$target"
  git -C "$target" init -q
  printf 'issue-tracking: jira\n' > "$target/CLAUDE.md"
  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-180}" env HOME="$BATS_TEST_TMPDIR/home-jira" \
    bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Jira --tracking repo --strategy merge --project-agent claude </dev/null
  [ "$status" -eq 0 ]
  [ ! -e "$target/.github" ]
  grep -q '^issue-tracking: jira' "$target/CLAUDE.md"
}

@test "an explicitly GitHub target keeps .github/ by default" {
  local target="$BATS_TEST_TMPDIR/github"
  mkdir -p "$target"
  git -C "$target" init -q
  printf 'issue-tracking: github\n' > "$target/CLAUDE.md"
  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-180}" env HOME="$BATS_TEST_TMPDIR/home-github" \
    bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Github --tracking repo --strategy merge --project-agent claude </dev/null
  [ "$status" -eq 0 ]
  [ -f "$target/.github/PULL_REQUEST_TEMPLATE.md" ]
}

@test "the interactive GitHub-template question is retained" {
  grep -Fq 'confirm "Install GitHub templates (.github/)?" "$_GITHUB_TEMPLATES_DEFAULT"' \
    "$REPO_ROOT/install.sh"
}

@test "jira plus pr-host none installs Claude and Codex guidance without GitHub templates" {
  local target="$BATS_TEST_TMPDIR/mixed" home="$BATS_TEST_TMPDIR/home-mixed"
  mkdir -p "$target" "$home"
  git -C "$target" init -q
  printf 'issue-tracking: jira\npr-host: none\n' > "$target/CLAUDE.md"
  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-240}" env HOME="$home" \
    bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Mixed --tracking repo --strategy merge --project-agent both </dev/null
  [ "$status" -eq 0 ]

  [ ! -e "$target/.github" ]
  grep -Fq 'rig-config get CLAUDE.md pr-host --default github --choices github,none' \
    "$target/.claude/commands/rig-ship.md"
  grep -Fq 'Manual PR checklist (pr-host: none):' "$target/.claude/commands/rig-ship.md"
  grep -Fq 'pr-host' "$target/.agents/skills/rig-ship/references/command.md"
  grep -Fq 'Manual PR checklist (pr-host: none):' "$target/.agents/skills/rig-ship/references/command.md"
}

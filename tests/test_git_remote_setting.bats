#!/usr/bin/env bats
# `git-remote:` (issue #703): one resolver prints the base remote, and base
# fetch, base-branch detection, doctor, and the shipped workflows all read it.
# Branch pushes keep the branch's own upstream.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
load timeout

setup() {
  CASE_DIR="$BATS_TEST_TMPDIR/project"
  FAKE_BIN="$BATS_TEST_TMPDIR/bin"
  HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$CASE_DIR/bin" "$CASE_DIR/.rig/memory" "$CASE_DIR/.claude/commands" \
    "$CASE_DIR/.git/info" "$FAKE_BIN" "$HOME"
  cp "$REPO_ROOT/templates/project/bin/rig" "$CASE_DIR/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig-tracker-config.py" "$CASE_DIR/bin/rig-tracker-config.py"
  cp "$REPO_ROOT/templates/project/bin/rig-sprint" "$CASE_DIR/bin/rig-sprint"
  cp "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" "$CASE_DIR/bin/rig-session-resolve.py"
  cp "$REPO_ROOT/templates/project/bin/rig-snapshot.py" "$CASE_DIR/bin/rig-snapshot.py"
  chmod +x "$CASE_DIR/bin/rig" "$CASE_DIR/bin/rig-sprint"
  printf '{"hooks":{}}\n' > "$CASE_DIR/.claude/settings.json"
  printf 'issue-tracking: none\n' > "$CASE_DIR/CLAUDE.md"
  printf 'issue-tracking: github\n' > "$CASE_DIR/.claude/commands/rig-task.md"
  cp "$CASE_DIR/.claude/commands/rig-task.md" "$CASE_DIR/.claude/commands/rig-ship.md"
  printf 'hash .claude/commands/rig-task.md\nhash .claude/commands/rig-ship.md\n' \
    > "$CASE_DIR/.rig/memory/.rig-manifest"
  git -C "$CASE_DIR" init -q
  export HOME
}

json_assert() {
  JSON_OUTPUT="$output" python3 -c "$1"
}

stub_gh_with_prs() {
  cat > "$FAKE_BIN/gh" <<'SH'
#!/usr/bin/env bash
if [[ "$1 $2" == "auth status" ]]; then exit 0; fi
if [[ "$1 $2" == "pr list" ]]; then printf '%s\n' "${FAKE_PR_PAYLOAD:-[]}"; exit 0; fi
exit 99
SH
  chmod +x "$FAKE_BIN/gh"
}

@test "base-remote reads absent, explicit, quoted, duplicate, and invalid settings" {
  run bash -c 'cd "$1" && bin/rig base-remote' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [ "$output" = "origin" ]

  printf 'git-remote: upstream\n' > "$CASE_DIR/CLAUDE.md"
  run bash -c 'cd "$1" && bin/rig base-remote' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [ "$output" = "upstream" ]

  printf 'git-remote: "upstream"  # fork\n' > "$CASE_DIR/CLAUDE.md"
  run bash -c 'cd "$1" && bin/rig base-remote' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [ "$output" = "upstream" ]

  printf 'git-remote: origin\ngit-remote: upstream\n' > "$CASE_DIR/CLAUDE.md"
  run bash -c 'cd "$1" && bin/rig base-remote' _ "$CASE_DIR"
  [ "$status" -eq 2 ]
  case "$output" in *"more than once"*) ;; *) return 1 ;; esac

  printf 'git-remote: bad name\n' > "$CASE_DIR/CLAUDE.md"
  run bash -c 'cd "$1" && bin/rig base-remote' _ "$CASE_DIR"
  [ "$status" -eq 2 ]
  case "$output" in *"invalid git-remote"*) ;; *) return 1 ;; esac
}

@test "base-remote reads an explicit CLAUDE.md path before a project is installed" {
  local file="$BATS_TEST_TMPDIR/preinstall-CLAUDE.md"
  printf 'git-remote: upstream\n' > "$file"
  run "$CASE_DIR/bin/rig" base-remote "$file"
  [ "$status" -eq 0 ]
  [ "$output" = "upstream" ]
}

@test "installer base detection uses the configured remote's HEAD" {
  local target="$BATS_TEST_TMPDIR/fork" home="$BATS_TEST_TMPDIR/install-home"
  mkdir -p "$target" "$home"
  git -C "$target" init -q
  git -C "$target" remote add upstream https://example.com/fork.git
  git -C "$target" symbolic-ref refs/remotes/upstream/HEAD refs/remotes/upstream/release
  printf 'git-remote: upstream\n' > "$target/CLAUDE.md"

  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-180}" env HOME="$home" \
    bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Fork --tracking repo --strategy merge --project-agent claude </dev/null
  [ "$status" -eq 0 ]
  case "$output" in *"Base branch: release"*) ;; *) return 1 ;; esac
  grep -Fq 'release' "$target/.rig/processes/SHIP_WORKFLOW.md"
}

@test "installer base detection keeps origin/HEAD as the fallback" {
  local target="$BATS_TEST_TMPDIR/legacy" home="$BATS_TEST_TMPDIR/legacy-home"
  mkdir -p "$target" "$home"
  git -C "$target" init -q
  git -C "$target" remote add origin https://example.com/base.git
  git -C "$target" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
  printf 'git-remote: upstream\n' > "$target/CLAUDE.md"

  run rig_timeout "${RIG_TEST_TIMEOUT_SECONDS:-180}" env HOME="$home" \
    bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Legacy --tracking repo --strategy merge --project-agent claude </dev/null
  [ "$status" -eq 0 ]
  case "$output" in *"Base branch: trunk"*) ;; *) return 1 ;; esac
}

@test "doctor runs recent_pr_references against the configured GitHub remote on a fork" {
  printf 'issue-tracking: github\n' > "$CASE_DIR/CLAUDE.md"
  printf 'git-remote: upstream\n' >> "$CASE_DIR/CLAUDE.md"
  stub_gh_with_prs
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  # origin is the fork's own push remote and is not GitHub; upstream is the
  # GitHub repository this project integrates from.
  git -C "$CASE_DIR" remote add origin https://git.example.com/me/project.git
  git -C "$CASE_DIR" remote add upstream git@github.com:example/project.git
  git -C "$CASE_DIR" add . && git -C "$CASE_DIR" commit -qm 'feat: linked work [#12]'

  run env PATH="$FAKE_BIN:$PATH" FAKE_PR_PAYLOAD='[{"title":"feat: linked [#12]","body":"Closes #12"}]' \
    "$CASE_DIR/bin/rig" doctor --json
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; r=c["recent_pr_references"]; assert r["state"]=="pass", r; assert "1/1 linked" in r["detail"], r'
}

@test "doctor reports a configured remote that exists but is not GitHub" {
  printf 'issue-tracking: github\n' > "$CASE_DIR/CLAUDE.md"
  stub_gh_with_prs
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  git -C "$CASE_DIR" remote add origin https://git.example.com/me/project.git
  git -C "$CASE_DIR" add . && git -C "$CASE_DIR" commit -qm 'feat: linked work [#12]'

  run env PATH="$FAKE_BIN:$PATH" "$CASE_DIR/bin/rig" doctor --json
  [ "$status" -eq 1 ]
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; r=c["recent_pr_references"]; assert r["state"]=="fail", r; assert "is not a GitHub remote" in r["detail"], r; assert "git-remote" in r["fix"], r'
}

@test "doctor keeps a missing configured remote a skip, not a hard failure" {
  printf 'issue-tracking: github\n' > "$CASE_DIR/CLAUDE.md"
  printf 'git-remote: upstream\n' >> "$CASE_DIR/CLAUDE.md"
  stub_gh_with_prs
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  git -C "$CASE_DIR" remote add origin git@github.com:example/project.git
  git -C "$CASE_DIR" add . && git -C "$CASE_DIR" commit -qm 'feat: linked work [#12]'

  run env PATH="$FAKE_BIN:$PATH" "$CASE_DIR/bin/rig" doctor --json
  json_assert 'import json,os; c={x["name"]:x for x in json.loads(os.environ["JSON_OUTPUT"])["checks"]}; r=c["recent_pr_references"]; assert r["state"]=="skipped", r; assert "does not exist" in r["detail"], r'
}

@test "contextual tips resolve the base ref through the configured remote" {
  mkdir -p "$CASE_DIR/.rig"
  cp "$REPO_ROOT/templates/project/.rig/contextual-tips.sh" "$CASE_DIR/.rig/contextual-tips.sh"
  mkdir -p "$CASE_DIR/bin"
  cp "$REPO_ROOT/templates/project/bin/rig" "$CASE_DIR/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  chmod +x "$CASE_DIR/bin/rig"

  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  printf 'base-branch: release\ngit-remote: upstream\n' > "$CASE_DIR/CLAUDE.md"
  git -C "$CASE_DIR" add . && git -C "$CASE_DIR" commit -qm base
  git -C "$CASE_DIR" update-ref refs/remotes/upstream/release HEAD
  git -C "$CASE_DIR" checkout -qb feature
  printf 'one\n' > "$CASE_DIR/one" && git -C "$CASE_DIR" add one && git -C "$CASE_DIR" commit -qm one
  printf 'two\n' > "$CASE_DIR/two" && git -C "$CASE_DIR" add two && git -C "$CASE_DIR" commit -qm two

  run bash -c 'REPO="$1"; RIG_DIR="$1/.rig"; source "$1/.rig/contextual-tips.sh"; evidence_reviewable_branch' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
}

@test "shipped workflows route base reads through bin/rig base-remote" {
  local files=(
    "$REPO_ROOT/templates/project/.claude/commands/rig-ship.md"
    "$REPO_ROOT/templates/project/.claude/commands/rig-review-diff.md"
    "$REPO_ROOT/templates/project/.claude/commands/rig-loose-ends.md"
    "$REPO_ROOT/templates/project/.claude/commands/rig-self-upgrade.md"
    "$REPO_ROOT/templates/project/.rig/processes/SHIP_WORKFLOW.md"
    "$REPO_ROOT/templates/project/.rig/processes/NEW_TASK_WORKFLOW.md"
    "$REPO_ROOT/templates/project/.rig/processes/POST_MERGE_WORKFLOW.md"
    "$REPO_ROOT/templates/project/.rig/processes/UPGRADE_WORKFLOW.md"
  )
  local file
  for file in "${files[@]}"; do
    grep -Fq 'base-remote' "$file" || { echo "missing base-remote: $file"; return 1; }
  done

  # No shipped workflow still fetches from a hardcoded origin.
  run grep -rn 'git fetch origin\|git fetch --no-tags origin' "$REPO_ROOT/templates"
  [ "$status" -ne 0 ]
}

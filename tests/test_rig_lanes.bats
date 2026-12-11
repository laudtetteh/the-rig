#!/usr/bin/env bats
#
# tests/test_rig_lanes.bats — focused contract tests for /rig-lanes and the
# LANES_WORKFLOW process. Hosted CI is the complete-suite gate; this file covers
# the new command, its generated provider surfaces, its tip, and its docs.

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
COMMAND="$REPO_ROOT/templates/project/.claude/commands/rig-lanes.md"
WORKFLOW="$REPO_ROOT/templates/project/.rig/processes/LANES_WORKFLOW.md"
TIPS="$REPO_ROOT/templates/project/.rig/contextual-tips.sh"

setup() {
  TEST_ROOT="$(mktemp -d)"
  REPO="$TEST_ROOT/repo"
  RIG_DIR="$REPO/.rig"
  mkdir -p "$REPO/bin" "$RIG_DIR/memory" "$RIG_DIR/tasks/active"
  printf 'base-branch: main\n' > "$REPO/CLAUDE.md"
  cp "$TIPS" "$RIG_DIR/contextual-tips.sh"
  git -C "$REPO" init -q -b main
  git -C "$REPO" config user.name Test
  git -C "$REPO" config user.email test@example.com
  printf 'base\n' > "$REPO/base.txt"
  git -C "$REPO" add base.txt
  git -C "$REPO" commit -qm base
}

teardown() { rm -rf "$TEST_ROOT"; }

make_branch() {
  git -C "$REPO" checkout -q -b "$1" main
  printf '%s\n' "$1" > "$REPO/$1.txt"
  git -C "$REPO" add "$1.txt"
  git -C "$REPO" commit -qm "$1"
  git -C "$REPO" checkout -q main
}

add_remote() {
  REMOTE="$TEST_ROOT/remote.git"
  git init -q --bare "$REMOTE"
  git -C "$REPO" remote add origin "$REMOTE"
  git -C "$REPO" push -q -u origin main
}

commit_on_branch() {
  local branch="$1" file="$2"
  git -C "$REPO" checkout -q -b "$branch" main
  printf '%s\n' "$branch" > "$REPO/$file"
  git -C "$REPO" add "$file"
  git -C "$REPO" commit -qm "$branch"
}

tip_fn() {
  local fn="$1"
  run env REPO="$REPO" RIG_DIR="$RIG_DIR" bash -c \
    'source "$1"; "$2"' _ "$RIG_DIR/contextual-tips.sh" "$fn"
}

@test "rig-lanes command is a thin adapter with every flag and hard rule" {
  [ -f "$COMMAND" ]
  [ "$(head -1 "$COMMAND")" = "# Command: /rig-lanes" ]
  grep -Fq '$RIG_DIR/processes/LANES_WORKFLOW.md' "$COMMAND"
  grep -Fq '`gh` is required' "$COMMAND"
  grep -Fq 'never fall back to per-PR pollers' "$COMMAND"
  grep -Fq 'requires #1069 or later' "$COMMAND"
  grep -Fq 'newest-attempt dedupe' "$COMMAND"
  grep -Fq 'Main/push runs do not count' "$COMMAND"
  grep -Fq 'maps to `/rig-watch --interval`' "$COMMAND"
  grep -Fq 'Never delete files' "$COMMAND"

  local flag
  for flag in --lanes --until --fixes-first --feature --chore --include \
    --exclude --watch --watch-interval --idle-interval --max-open-prs \
    --max-active-ci --ci-queue-wait --serialize --worktree --in-place --dry-run --resume --report --model; do
    grep -Fq -- "$flag" "$COMMAND" || {
      echo "command omits flag: $flag"
      return 1
    }
  done

  for rule in \
    'No lane without a named file it owns' \
    'No dispatch without the focused-check and no-full-suite constraint' \
    'No commit without the explicit gate' \
    'No merge without green checks at the exact reviewed head and explicit approval' \
    'No tracker write without approval of the exact text' \
    'No protected-path write by the agent' \
    'One watcher, not one per PR' \
    'Refill before reporting' \
    'Preserve unrelated untracked work' \
    'Fixes before features and chores'; do
    grep -Fq "$rule" "$COMMAND" || {
      echo "command omits hard rule: $rule"
      return 1
    }
  done

  run grep -nE '/Users/|/private/(tmp|var)/' "$COMMAND" "$WORKFLOW"
  [ "$status" -ne 0 ]
}

@test "LANES_WORKFLOW carries the board schema, lifecycle, refill check, and every hard rule" {
  [ -f "$WORKFLOW" ]

  local key
  for key in '"schema_version"' '"updated_at"' '"repo"' '"target_lanes"' \
    '"stop"' '"lanes"' '"queue"' '"watcher"' '"id"' '"issue"' '"type"' \
    '"owned_files"' '"worktree"' '"branch"' '"pr"' '"head"' '"checks"' \
    '"review"' '"state"' '"next"'; do
    grep -Fq "$key" "$WORKFLOW" || {
      echo "board schema omits key: $key"
      return 1
    }
  done

  for state in queued running awaiting-review awaiting-ci fixing ready-to-merge \
    blocked merged abandoned; do
    grep -Fq "\`$state\`" "$WORKFLOW" || {
      echo "lifecycle omits state: $state"
      return 1
    }
  done

  grep -Fq '## Step 5 — Refill before you report' "$WORKFLOW"
  grep -Fq 'dispatch it now, in the same turn' "$WORKFLOW"
  grep -Fq 'name it' "$WORKFLOW"

  for heading in \
    '## Step 0 — Preflight (read-only)' \
    '## Step 1 — Build or resume the board' \
    '## Step 2 — Fill lanes (the scheduler)' \
    '## Step 3 — Operate each lane' \
    '## Step 4 — Watch every open PR, all session' \
    '## Step 5 — Refill before you report' \
    '## Step 6 — Merge order and CI throughput' \
    '## Step 7 — Close out' \
    '### 3.1 Dispatch — implementation' \
    '### 3.2 Dispatch — docs or investigation' \
    '### 3.3 Independent review' \
    '### 3.4 Review-fix loop' \
    '### 3.5 Commit gate' \
    '### 3.6 Merge gate' \
    '### 3.7 Refill check'; do
    grep -Fq "$heading" "$WORKFLOW" || {
      echo "workflow omits section: $heading"
      return 1
    }
  done

  grep -Fq '`rig-watch` command from #1069 or later' "$WORKFLOW"
  grep -Fq '#1069' "$WORKFLOW"
  grep -Fq 'memory/.rig-watch/<pid>.json' "$WORKFLOW"
  grep -Fq 'Superseded attempts share a check name' "$WORKFLOW"
  grep -Fq 'does not implement newest-attempt dedupe' "$WORKFLOW"
  grep -Fq 'lacks the all-open-PR watcher registry or newest-attempt dedupe' "$WORKFLOW"
  grep -Fq -- '--interval' "$WORKFLOW"
  grep -Fq -- '--idle-interval' "$WORKFLOW"
  grep -Fq 'Never run the full local test' "$WORKFLOW"
  grep -Fq 'Never fall back to one poller per PR' "$WORKFLOW"
  grep -Fq '### Reconciliation rules' "$WORKFLOW"
  grep -Fq '### `LANES.md` template' "$WORKFLOW"
  grep -Fq '## The ten hard rules' "$WORKFLOW"
  grep -Fq '## Report format' "$WORKFLOW"

  # Step bodies, not just headings: summarising any of these must fail.
  grep -Fq 'A PR that is merged or closed moves the lane to `merged` or `abandoned` and' "$WORKFLOW"
  grep -Fq 'frees the slot before any new dispatch' "$WORKFLOW"
  grep -Fq 'A queue item whose `owned_files` overlap an active lane stays queued' "$WORKFLOW"
  grep -Fq 'The board is wrong if it disagrees with `gh pr list`' "$WORKFLOW"
  grep -Fq 'Run ONLY these focused checks' "$WORKFLOW"
  grep -Fq 'Do NOT push, open a PR, or write GitHub until the parent approves' "$WORKFLOW"
  grep -Fq 'Merge in declared order. Never merge a PR whose reviewed head is not the' "$WORKFLOW"
  grep -Fq 'shipping head.' "$WORKFLOW"
  grep -Fq 'cancel superseded runs' "$WORKFLOW"
  grep -Fq 'default 3, range 1–6; main runs excluded' "$WORKFLOW"
  grep -Fq 'After every merge' "$WORKFLOW"

  for rule in \
    'No lane without a named file it owns' \
    'No dispatch without the focused-check and no-full-suite constraint' \
    'No commit without the explicit gate' \
    'No merge without green checks at the exact reviewed head and explicit approval' \
    'No tracker write without approval of the exact text' \
    'No protected-path write by the agent' \
    'One watcher, not one per PR' \
    'Refill before reporting' \
    'Preserve unrelated untracked work' \
    'Fixes before features and chores'; do
    grep -Fq "$rule" "$WORKFLOW" || {
      echo "workflow omits hard rule: $rule"
      return 1
    }
  done
}

@test "generated Codex skill and OpenCode command carry rig-lanes, flags, and the refill rule" {
  local codex="$BATS_TEST_TMPDIR/codex" opencode="$BATS_TEST_TMPDIR/opencode"

  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$codex" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  [ -f "$codex/rig-lanes/SKILL.md" ]
  grep -Fq 'name: rig-lanes' "$codex/rig-lanes/SKILL.md"
  grep -Fq 'references/command.md' "$codex/rig-lanes/SKILL.md"

  run env PYTHONPATH="$REPO_ROOT/installer" python3 \
    "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$opencode" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  [ -f "$opencode/rig-lanes.md" ]

  local surface
  for surface in "$codex/rig-lanes/references/command.md" "$opencode/rig-lanes.md"; do
    grep -Fq -- '--lanes' "$surface"
    grep -Fq -- '--dry-run' "$surface"
    grep -Fq 'Refill before reporting' "$surface"
    grep -Fq 'One watcher, not one per PR' "$surface"
    grep -Fq '$RIG_DIR/processes/LANES_WORKFLOW.md' "$surface"
  done
  grep -Fq '$rig-lanes' "$codex/rig-lanes/references/command.md"
}

@test "lanes-board tip has a catalog row, suppression, and a provider-rendered invocation" {
  run bash -c 'source "$1"; declare -F evidence_lanes_board suppress_lanes' \
    _ "$TIPS"
  [ "$status" -eq 0 ]

  run bash -c 'source "$1"; tip_catalog' _ "$TIPS"
  [ "$status" -eq 0 ]
  local row
  row=$(printf '%s\n' "$output" | grep '|lanes-board|' || true)
  [ -n "$row" ]
  [[ "$row" == *'|evidence_lanes_board|suppress_lanes|'* ]] || return 1
  [[ "$row" == *'{rig-lanes} --lanes 5'* ]] || return 1

  # Suppression hides the tip when the command is not installed.
  mkdir -p "$REPO/.claude/commands"
  cat > "$REPO/.claude/commands/rig-lanes.md" <<'EOF'
# Command: /rig-lanes
EOF
  tip_fn suppress_lanes
  [ "$status" -ne 0 ]
  rm -rf "$REPO/.claude"
  tip_fn suppress_lanes
  [ "$status" -eq 0 ]

  run env RIG_AGENT=claude bash -c \
    'source "$1"; tip_render_copy "Run {rig-lanes} --lanes 5"' _ "$TIPS"
  [ "$output" = "Run /rig-lanes --lanes 5" ]
  run env RIG_AGENT=codex bash -c \
    'source "$1"; tip_render_copy "Run {rig-lanes} --lanes 5"' _ "$TIPS"
  [ "$output" = "Run \$rig-lanes --lanes 5" ]
}

@test "lanes-board tip fires on two unpushed branches and a missing or stale board" {
  make_branch one
  make_branch two

  tip_fn tip_unpushed_branch_count
  [ "$output" -eq 2 ]
  tip_fn evidence_lanes_board
  [ "$status" -eq 0 ]

  # A fresh board suppresses it; a board older than the newest commit does not.
  touch -t 203001010000 "$RIG_DIR/memory/LANES.md"
  tip_fn evidence_lanes_board
  [ "$status" -ne 0 ]
  touch -t 200001010000 "$RIG_DIR/memory/LANES.md"
  tip_fn evidence_lanes_board
  [ "$status" -eq 0 ]
}

@test "lanes-board tip counts a pushed branch with an unpushed extra commit once" {
  add_remote
  commit_on_branch pushed-one one.txt
  git -C "$REPO" push -q -u origin pushed-one
  printf 'extra\n' >> "$REPO/one.txt"
  git -C "$REPO" commit -qam extra
  git -C "$REPO" checkout -q main

  # The local branch and its remote tip are one unit, not two.
  tip_fn tip_unpushed_branch_count
  [ "$output" -eq 1 ]
  tip_fn evidence_lanes_board
  [ "$status" -ne 0 ]
}

@test "lanes-board tip ignores a stale local base and already-merged remote branches" {
  add_remote
  commit_on_branch merged-one merged-one.txt
  git -C "$REPO" push -q -u origin merged-one
  git -C "$REPO" checkout -q main
  commit_on_branch merged-two merged-two.txt
  git -C "$REPO" push -q -u origin merged-two
  git -C "$REPO" checkout -q main

  # Advance origin/main past both branches while local main stays stale.
  git -C "$REPO" checkout -q -b integration main
  git -C "$REPO" merge -q --no-ff merged-one merged-two -m "merge remote branches"
  git -C "$REPO" push -q origin integration:main
  git -C "$REPO" checkout -q main

  tip_fn tip_unpushed_branch_count
  [ "$output" -eq 0 ]
  tip_fn evidence_lanes_board
  [ "$status" -ne 0 ]
}

@test "rig-help, docs, and the docs index expose rig-lanes" {
  grep -Fq '| `/rig-lanes` |' \
    "$REPO_ROOT/templates/project/.claude/commands/rig-help.md"
  grep -Fq '| `/rig-lanes` | `lanes-board` —' "$REPO_ROOT/docs/rig-tips.md"
  grep -Fq '[`rig-lanes.md`](rig-lanes.md)' "$REPO_ROOT/docs/INDEX.md"
  grep -Fq '[rig-lanes.md](rig-lanes.md)' "$REPO_ROOT/docs/how-it-works.md"

  local doc="$REPO_ROOT/docs/rig-lanes.md"
  [ -f "$doc" ]
  for phrase in 'scope-to-ship' '/rig-sprint' '/rig-watch' 'LANES.md' \
    'state.json' 'Claude Code' 'Codex' 'OpenCode' '`gh`' '#1069' \
    'newest-attempt' 'rig-watch-board.py'; do
    grep -Fq "$phrase" "$doc" || {
      echo "docs/rig-lanes.md omits: $phrase"
      return 1
    }
  done
}

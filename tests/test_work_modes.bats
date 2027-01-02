#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  CONTRACT="$REPO_ROOT/templates/project/.rig/processes/WORK_MODES.md"
  COMMAND_DIR="$REPO_ROOT/templates/project/.claude/commands"
  TASK_TEMPLATE="$REPO_ROOT/templates/project/.rig/tasks/backlog/TASK_example.md"
  CLAUDE_GUIDE="$REPO_ROOT/templates/project/CLAUDE.md"
}

@test "work modes define the canonical ordered lifecycle" {
  [ -f "$CONTRACT" ]
  grep -Fq '`inspect -> plan -> approve -> execute -> validate -> ship -> closeout`' "$CONTRACT"

  for phase in inspect plan approve execute validate ship closeout; do
    grep -Eq "^\| $phase \|" "$CONTRACT"
  done
}

@test "work modes define public statuses and all supported transitions" {
  for status in proposed ready active blocked partial complete cancelled; do
    grep -Fq "\`$status\`" "$CONTRACT"
  done

  for transition in 'project | task' 'project | sprint' 'task | sprint' 'sprint | task' 'task | embedded task'; do
    grep -Fq "| $transition |" "$CONTRACT"
  done
}

@test "all orchestration commands are adapters to the canonical contract" {
  for command in rig-kickoff rig-task rig-execute rig-sprint rig-lanes; do
    grep -Fq '$RIG_DIR/processes/WORK_MODES.md' "$COMMAND_DIR/$command.md"
    grep -Fq 'Work-mode adapter' "$COMMAND_DIR/$command.md"
  done
}

@test "work modes record lanes execution layer, vocabulary, and state ownership" {
  grep -Fq '### Lanes execution layer' "$CONTRACT"
  grep -Fq 'rig-lanes' "$CONTRACT"
  grep -Fq 'sprint | lanes' "$CONTRACT"
  grep -Fq 'lanes | sprint' "$CONTRACT"
  for term in \
    'Board lane (execution slot)' \
    'Sprint non-execution bucket' \
    'Task-card `Sprint lane`' \
    'Sprint batch coordination label' \
    'legacy name' \
    'State ownership and handoff'; do
    grep -Fq "$term" "$CONTRACT" || {
      echo "work modes omits vocabulary/ownership term: $term"
      return 1
    }
  done
  for path in \
    '$RIG_DIR/memory/sprints/<sid>/' \
    '$RIG_DIR/memory/LANES.md' \
    '$RIG_DIR/.lanes/state.json'; do
    grep -Fq "$path" "$CONTRACT" || {
      echo "work modes omits owned state path: $path"
      return 1
    }
  done
  grep -Fq 'remain task-level truth' "$CONTRACT"
  grep -Fq '`rig-ship`' "$CONTRACT"
  grep -Fq '#376' "$CONTRACT"
  grep -Fq -- '--max-active-ci' "$CONTRACT"
  grep -Fq 'all-open-PR watcher' "$CONTRACT"
}

@test "task schema persists resumable phase and status without parallel state" {
  grep -Fq '## Work checkpoint' "$TASK_TEMPLATE"
  grep -Fq '**Phase**:' "$TASK_TEMPLATE"
  grep -Fq '**Last completed**:' "$TASK_TEMPLATE"
  grep -Fq '**Next action**:' "$TASK_TEMPLATE"
  grep -Fq '**Blocker/unblock condition**:' "$TASK_TEMPLATE"
  grep -Fq '**Approved scope changes**:' "$TASK_TEMPLATE"
  grep -Fq '**Execution identity**:' "$TASK_TEMPLATE"
  grep -Fq 'Do not create a second global work-state database.' "$CONTRACT"
}

@test "approval boundaries cover repairs launch scope and external mutations" {
  grep -Fq 'launching a project-derived task or sprint plan' "$CONTRACT"
  grep -Fq 'repairing task metadata, dependency edges, or declared file scope' "$CONTRACT"
  grep -Fq 'accepting a scope change after launch' "$CONTRACT"
  grep -Fq 'external mutations' "$CONTRACT"
  grep -Fq 'irreversible or materially destructive work' "$CONTRACT"
}

@test "CLAUDE routes intent and rejects implicit transition approval" {
  grep -Fq '## Work-mode routing' "$CLAUDE_GUIDE"
  grep -Fq 'project -> task' "$CLAUDE_GUIDE"
  grep -Fq 'project -> sprint' "$CLAUDE_GUIDE"
  grep -Fq 'task -> sprint' "$CLAUDE_GUIDE"
  grep -Fq 'sprint -> isolated task' "$CLAUDE_GUIDE"
  grep -Fq 'sprint -> lanes' "$CLAUDE_GUIDE"
  grep -Fq 'lanes -> sprint' "$CLAUDE_GUIDE"
  grep -Fq '`rig-lanes` command (lanes mode)' "$CLAUDE_GUIDE"
  grep -Fq 'Never treat a mode' "$CLAUDE_GUIDE"
  grep -Fq 'transition as execution approval' "$CLAUDE_GUIDE"
}

@test "sprint non-execution buckets are documented under the plan object, not a top-level key" {
  for surface in \
    templates/project/.rig/processes/WORK_MODES.md \
    templates/project/.rig/processes/SPRINT_WORKFLOW.md \
    templates/project/.rig/processes/LANES_WORKFLOW.md \
    docs/rig-lanes.md \
    templates/project/.claude/commands/rig-lanes.md; do
    file="$REPO_ROOT/$surface"
    grep -Fq '`plan`' "$file" || {
      echo "$surface does not point at the plan object"
      return 1
    }
    if grep -Fq 'top-level `lanes`' "$file"; then
      echo "$surface still calls lanes a top-level key"
      return 1
    fi
  done
}

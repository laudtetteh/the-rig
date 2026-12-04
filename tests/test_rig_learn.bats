#!/usr/bin/env bats
#
# tests/test_rig_learn.bats - /rig-learn command contract and mechanical rules.
#
# The command ships four reference scripts: the planner (durability and
# repetition classification), the target guard (per-write approval, protected
# paths), the applier (duplicate refusal, backup, validation, rollback), and the
# recorder (provenance plus source marking). These tests extract each script
# from the command and exercise it directly, so the acceptance rules are
# enforced by behaviour rather than by grepping prose.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND="$REPO_ROOT/templates/project/.claude/commands/rig-learn.md"

# Extract one marked bash block from the command file into $2.
extract_block() {
  local name="$1" out="$2"
  awk -v start="<!-- ${name}:start -->" '
    $0 == start { wanted = 1; next }
    wanted && /^```bash$/ { code = 1; next }
    code && /^```$/ { exit }
    code { print }
  ' "$COMMAND" > "$out"
  [ -s "$out" ]
}

setup() {
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  mkdir -p "$TEST_HOME"
  PLAN="$TEST_ROOT/plan.sh"
  GUARD="$TEST_ROOT/guard.sh"
  APPLY="$TEST_ROOT/apply.sh"
  RECORD="$TEST_ROOT/record.sh"
  extract_block "rig-learn-plan" "$PLAN"
  extract_block "rig-learn-target-guard" "$GUARD"
  extract_block "rig-learn-apply" "$APPLY"
  extract_block "rig-learn-record" "$RECORD"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

# ---------------------------------------------------------------------------
# Command contract (prose that cannot be made mechanical)
# ---------------------------------------------------------------------------

@test "rig-learn is delivered as a recognised command with all documented flags" {
  [ -f "$COMMAND" ]
  [ "$(head -1 "$COMMAND")" = "# Command: /rig-learn" ]
  grep -Fq '/rig-learn [--skill <name> | --rules | --project] [--since <turn>] [--dry-run]' "$COMMAND"
  grep -Fq -- '--dry-run' "$COMMAND"
  grep -Fq -- '--since <turn>' "$COMMAND"
  grep -Fq -- '--skill <name>' "$COMMAND"
  grep -Fq -- '--rules' "$COMMAND"
  grep -Fq -- '--project' "$COMMAND"
}

@test "session context is the primary input and transcript scanning is forbidden" {
  grep -Fq 'The current session is the primary input' "$COMMAND"
  grep -Fq 'Do not scan transcript files.' "$COMMAND"
  grep -Fq 'Do not read provider transcript stores' "$COMMAND"
  grep -Fq 'session JSONL records' "$COMMAND"
  grep -Fq 'Do not run a finder or a parser over a transcript' "$COMMAND"
  # No instruction may point the agent at a transcript directory.
  run grep -nE 'find .*transcript|cat .*\.jsonl|os\.listdir.*transcript' "$COMMAND"
  [ "$status" -ne 0 ]
}

@test "rig-learn does not depend on rig-propose and confirms protected writes itself" {
  grep -Fq 'only installs with `--contribute`' "$COMMAND"
  grep -Fq 'does not depend on it' "$COMMAND"
  grep -Fq 'Protected governance target' "$COMMAND"
  grep -Fq 'leave the target file untouched' "$COMMAND"
  grep -Fq 'There is no bypass.' "$COMMAND"
  # No branch of the command may instruct the agent to run the proposal gate.
  run grep -nE 'Run .*/rig-propose|bash .*rig-propose' "$COMMAND"
  [ "$status" -ne 0 ]
}

@test "one finding, one target, one exact diff is stated and privacy is bounded" {
  grep -Fq 'One finding, one target, one exact diff.' "$COMMAND"
  grep -Fq 'Never bundle several lessons into one' "$COMMAND"
  grep -Fq 'never rewrite a file wholesale' "$COMMAND"
  grep -Fq 'Apply the invoice-skill model' "$COMMAND"
  grep -Fq 'the target receives the rule, never the data' "$COMMAND"
  grep -Fq 'Never copy billing details' "$COMMAND"
}

# ---------------------------------------------------------------------------
# Planner: durability, repetition, deduplication
# ---------------------------------------------------------------------------

write_candidates() {
  printf '%b\n' "$@" > "$TEST_ROOT/candidates.tsv"
}

@test "a repeated preference produces exactly one proposal with quoted evidence" {
  write_candidates \
    "lint-preference	preference	2	project	/p/project/PROJECT_CONVENTIONS.md	always run the linter before committing (turn 3)" \
    "lint-preference	preference	2	project	/p/project/PROJECT_CONVENTIONS.md	always run the linter before committing (turn 9)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 1 ]
  [ "$(printf '%s\n' "$output" | grep -c '^REJECTED ')" -eq 0 ]
  case "$output" in
    *"target: /p/project/PROJECT_CONVENTIONS.md"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *'evidence: "always run the linter before committing (turn 3)"'*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"form: rule"*) ;;
    *) return 1 ;;
  esac
}

@test "a single-task fact is rejected as not durable with the reason" {
  write_candidates \
    "branch-name	preference	2	task	/p/project/PROJECT_CONVENTIONS.md	use feat/610-rig-learn for this issue (turn 4)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^REJECTED ')" -eq 1 ]
  case "$output" in
    *"single-task fact is not durable"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"task file, PROGRESS.md, or ERRORS.md"*) ;;
    *) return 1 ;;
  esac
}

@test "a single parameter occurrence is not enough for a flag" {
  write_candidates \
    "table-format	parameter	1	project	/p/project/PROJECT_CONVENTIONS.md	prefer tables with three columns (turn 6)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^REJECTED ')" -eq 1 ]
  case "$output" in
    *"a flag needs repetition; one occurrence is not enough"*) ;;
    *) return 1 ;;
  esac
}

@test "a repeated parameter becomes a documented default, not a parser" {
  write_candidates \
    "table-format	parameter	3	project	/p/project/PROJECT_CONVENTIONS.md	prefer tables with three columns (turns 6, 8, 12)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 1 ]
  case "$output" in
    *"form: flag (documented agent behaviour; not a CLI parser)"*) ;;
    *) return 1 ;;
  esac
}

@test "distinct findings stay separate proposals" {
  write_candidates \
    "a	preference	2	project	/p/project/PROJECT_CONVENTIONS.md	always run the linter (turn 1)" \
    "b	correction	2	project	/p/project/.claude/skills/demo/SKILL.md	quote file paths in full (turns 3, 5)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 2 ]
}

# ---------------------------------------------------------------------------
# Target guard: per-write approval and protected paths
# ---------------------------------------------------------------------------

@test "a protected target without confirmation is refused" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  mkdir -p "$repo" "$rig/rules"
  printf 'base\n' > "$repo/CLAUDE.md"
  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$repo/CLAUDE.md" --approved "$repo/CLAUDE.md"
  [ "$status" -eq 3 ]
  case "$output" in
    *"decision: refuse"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"per-write confirmation naming the path"*) ;;
    *) return 1 ;;
  esac
  [ "$(cat "$repo/CLAUDE.md")" = "base" ]
}

@test "a protected target is allowed only when the confirmation names that exact path" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig" other="$TEST_ROOT/other/CLAUDE.md"
  mkdir -p "$repo" "$rig/rules" "$TEST_ROOT/other"
  printf 'base\n' > "$repo/CLAUDE.md"
  printf 'other\n' > "$other"
  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$repo/CLAUDE.md" --approved "$repo/CLAUDE.md" --confirm "$other"
  [ "$status" -eq 3 ]
  case "$output" in
    *"per-write confirmation"*) ;;
    *) return 1 ;;
  esac
  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$repo/CLAUDE.md" --approved "$repo/CLAUDE.md" --confirm "$repo/CLAUDE.md"
  [ "$status" -eq 0 ]
  case "$output" in
    *"sensitivity: protected"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"decision: allow"*) ;;
    *) return 1 ;;
  esac
}

@test "a project target still requires approval naming that exact target" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig" target="$TEST_ROOT/repo/skills/demo/SKILL.md"
  mkdir -p "$repo" "$rig" "$TEST_ROOT/repo/skills/demo"
  printf 'body\n' > "$target"
  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$target" --approved "$repo/CLAUDE.md"
  [ "$status" -eq 3 ]
  case "$output" in
    *"approval must name this exact target"*) ;;
    *) return 1 ;;
  esac
  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$target" --approved "$target"
  [ "$status" -eq 0 ]
  case "$output" in
    *"sensitivity: project"*) ;;
    *) return 1 ;;
  esac
}

# ---------------------------------------------------------------------------
# Applier: dry-run, duplicate, validation, rollback
# ---------------------------------------------------------------------------

@test "dry-run writes nothing at all" {
  local target="$TEST_ROOT/out/PROJECT_CONVENTIONS.md" content="$TEST_ROOT/new.md"
  mkdir -p "$TEST_ROOT/out"
  printf 'new rule\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --validate-kind rule --dry-run
  [ "$status" -eq 0 ]
  case "$output" in
    *"dry-run: would write"*) ;;
    *) return 1 ;;
  esac
  [ ! -e "$target" ]
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "a proposal the target already states is reported as already present and not written" {
  local target="$TEST_ROOT/PROJECT_CONVENTIONS.md" content="$TEST_ROOT/new.md"
  printf '# Conventions\n\n**Convention**: Always run the linter before committing.\n' > "$target"
  cp "$target" "$TEST_ROOT/before"
  printf '# Conventions\n\n**Convention**: Always run the linter before committing.\n\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --validate-kind rule
  [ "$status" -eq 0 ]
  case "$output" in
    *"already present:"*) ;;
    *) return 1 ;;
  esac
  cmp -s "$target" "$TEST_ROOT/before"
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "a failed skill validation restores the previous content byte for byte" {
  local skill="$TEST_ROOT/skills/demo/SKILL.md" content="$TEST_ROOT/new-skill.md"
  mkdir -p "$TEST_ROOT/skills/demo"
  printf '%s\n' '---' 'name: demo' 'description: Original description that is valid.' '---' '' '# Demo' > "$skill"
  cp "$skill" "$TEST_ROOT/before-skill"
  printf '%s\n' '---' 'name: demo' '---' '' '# Demo' 'No description field.' > "$content"
  run env HOME="$TEST_HOME" CODEX_HOME= bash "$APPLY" --target "$skill" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --validate-kind skill
  [ "$status" -eq 4 ]
  case "$output" in
    *"no description"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"rolled-back:"*) ;;
    *) return 1 ;;
  esac
  cmp -s "$skill" "$TEST_ROOT/before-skill"
}

@test "skill validation delegates to quick_validate.py when it is present" {
  local skill="$TEST_ROOT/skills/demo/SKILL.md" content="$TEST_ROOT/new-skill.md"
  local stub="$TEST_ROOT/quick_validate.py"
  mkdir -p "$TEST_ROOT/skills/demo"
  printf '%s\n' '---' 'name: demo' 'description: A description the stub rejects.' '---' '' '# Demo' > "$skill"
  cp "$skill" "$TEST_ROOT/before-skill"
  printf '%s\n' '---' 'name: demo' 'description: A description the stub rejects, expanded.' '---' '' '# Demo' > "$content"
  printf '%s\n' 'import sys' 'print("stub says the description is too vague")' 'raise SystemExit(1)' > "$stub"
  run env HOME="$TEST_HOME" RIG_LEARN_QUICK_VALIDATE="$stub" bash "$APPLY" \
    --target "$skill" --content "$content" --backup-dir "$TEST_ROOT/backups" --validate-kind skill
  [ "$status" -eq 4 ]
  case "$output" in
    *"stub says the description is too vague"*) ;;
    *) return 1 ;;
  esac
  cmp -s "$skill" "$TEST_ROOT/before-skill"
}

@test "a valid change is applied and the previous bytes are backed up" {
  local target="$TEST_ROOT/PROJECT_CONVENTIONS.md" content="$TEST_ROOT/new.md"
  printf '# Conventions\n' > "$target"
  printf '# Conventions\n\n**Convention**: Always run the linter before committing.\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --validate-kind rule
  [ "$status" -eq 0 ]
  case "$output" in
    *"applied:"*) ;;
    *) return 1 ;;
  esac
  grep -Fq 'Always run the linter' "$target"
  [ "$(find "$TEST_ROOT/backups" -type f | wc -l | tr -d ' ')" -eq 1 ]
  local backup
  backup="$(find "$TEST_ROOT/backups" -type f | head -1)"
  [ "$(cat "$backup")" = "# Conventions" ]
}

# ---------------------------------------------------------------------------
# Recorder: provenance and source marking
# ---------------------------------------------------------------------------

@test "provenance is recorded and the source entry is marked only with a target" {
  local rig="$TEST_ROOT/rig" target="$TEST_ROOT/skills/demo/SKILL.md"
  local source="$TEST_ROOT/ERRORS.md"
  mkdir -p "$rig/memory"
  printf '## [2026-12-03] - Linter ran after commit\n\n**Symptom**: late lint.\n' > "$source"
  run bash "$RECORD" --rig-dir "$rig" --target "$target" \
    --evidence 'always run the linter before committing (turn 3)' \
    --backup "$TEST_ROOT/backups/demo" --source "$source" --entry-title 'Linter ran after commit'
  [ "$status" -eq 0 ]
  [ -f "$rig/memory/LEARN_LOG.md" ]
  grep -Fq 'always run the linter before committing (turn 3)' "$rig/memory/LEARN_LOG.md"
  grep -Fq "$TEST_ROOT/backups/demo" "$rig/memory/LEARN_LOG.md"
  grep -Fq '[learned: SKILL.md]' "$source"

  run bash "$RECORD" --rig-dir "$rig" --target "$target" \
    --evidence 'always run the linter before committing (turn 3)' \
    --source "$source" --entry-title 'Linter ran after commit'
  [ "$status" -eq 0 ]
  case "$output" in
    *"already marked:"*) ;;
    *) return 1 ;;
  esac
  [ "$(grep -c '\[learned: SKILL.md\]' "$source")" -eq 1 ]
}

@test "record dry-run writes no log entry and no marker" {
  local rig="$TEST_ROOT/rig" target="$TEST_ROOT/skills/demo/SKILL.md"
  local source="$TEST_ROOT/ERRORS.md"
  mkdir -p "$rig/memory"
  printf '## [2026-12-03] - A lesson\n' > "$source"
  cp "$source" "$TEST_ROOT/before-source"
  run bash "$RECORD" --rig-dir "$rig" --target "$target" --evidence 'x' \
    --source "$source" --entry-title 'A lesson' --dry-run
  [ "$status" -eq 0 ]
  [ ! -e "$rig/memory/LEARN_LOG.md" ]
  cmp -s "$source" "$TEST_ROOT/before-source"
}

# ---------------------------------------------------------------------------
# Provider generation and delivery
# ---------------------------------------------------------------------------

@test "the generators carry rig-learn into Codex and OpenCode artifacts" {
  local codex="$TEST_ROOT/codex" opencode="$TEST_ROOT/opencode"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$codex" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  [ -f "$codex/rig-learn/SKILL.md" ]
  [ -f "$codex/rig-learn/references/command.md" ]
  grep -Fq 'name: rig-learn' "$codex/rig-learn/SKILL.md"
  grep -Fq 'already present' "$codex/rig-learn/references/command.md"
  grep -Fq 'Do not scan transcript files.' "$codex/rig-learn/references/command.md"

  run env PYTHONPATH="$REPO_ROOT/installer" python3 \
    "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$opencode" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  [ -f "$opencode/rig-learn.md" ]
  grep -Fq 'rig-learn' "$opencode/rig-learn.md"
  grep -Fq 'already present' "$opencode/rig-learn.md"
}

@test "a fresh install delivers rig-learn to every provider" {
  local project="$TEST_ROOT/project"
  local home="$TEST_ROOT/install-home"
  mkdir -p "$project" "$home"
  git -C "$project" init -q
  run env HOME="$home" bash "$REPO_ROOT/install.sh" --project-only \
    --target "$project" --project-name LearnTest --tracking repo \
    --project-agent all --strategy merge < /dev/null
  [ "$status" -eq 0 ]
  [ -f "$project/.claude/commands/rig-learn.md" ]
  [ -f "$project/.agents/skills/rig-learn/SKILL.md" ]
  [ -f "$project/.opencode/commands/rig-learn.md" ]
  grep -Fq 'Do not scan transcript files.' "$project/.claude/commands/rig-learn.md"
  grep -Fq 'already present' "$project/.agents/skills/rig-learn/references/command.md"
  grep -Fq 'already present' "$project/.opencode/commands/rig-learn.md"
}

@test "a stealth install delivers rig-learn without writing a repo .rig tree" {
  local project="$TEST_ROOT/stealth" ext="$TEST_ROOT/external-rig"
  local home="$TEST_ROOT/stealth-home"
  mkdir -p "$project" "$home"
  git -C "$project" init -q
  run env HOME="$home" bash "$REPO_ROOT/install.sh" --project-only \
    --target "$project" --project-name LearnStealth --tracking stealth \
    --rig-dir "$ext" --strategy merge < /dev/null
  [ "$status" -eq 0 ]
  [ -f "$project/.claude/commands/rig-learn.md" ]
  [ ! -d "$project/.rig" ]
  [ -d "$ext/memory" ]
}

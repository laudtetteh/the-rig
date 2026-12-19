#!/usr/bin/env bats
#
# tests/test_rig_learn.bats - /rig-learn command contract and mechanical rules.
#
# The command ships four reference scripts: the planner (durability, enforcement
# tier, repetition, contradiction and near-duplicate classification), the target
# guard (per-write approval, protected/shared draft-only delivery), the applier
# (transient refusal, duplicate refusal, provenance requirement, backup,
# validation, rollback), and the recorder (provenance plus source marking).
# These tests extract each script from the command and exercise it directly, so
# the acceptance rules are enforced by behaviour rather than by grepping prose.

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

@test "rig-learn does not depend on rig-self-improve and confirms protected writes itself" {
  grep -Fq 'only installs with `--contribute`' "$COMMAND"
  grep -Fq 'does not depend on it' "$COMMAND"
  grep -Fq 'Protected governance target' "$COMMAND"
  grep -Fq 'never attempt the write' "$COMMAND"
  grep -Fq 'The blocked write is the delivery format' "$COMMAND"
  # No branch of the command may instruct the agent to run the proposal gate.
  run grep -nE 'Run .*/rig-self-improve|bash .*rig-self-improve' "$COMMAND"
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

@test "every proposal names its enforcement tier and reading-only is the weak tier" {
  grep -Fq '## Enforcement tier' "$COMMAND"
  grep -Fq '**This is the weak tier.**' "$COMMAND"
  grep -Fq 'tier: read (reading only; weak)' "$COMMAND"
  grep -Fq 'tier: mechanical check' "$COMMAND"
  grep -Fq 'propose the check as the tier' "$COMMAND"
}

@test "contradiction, near-duplicate, transient, and provenance rules are stated" {
  grep -Fq 'contradicts <file>' "$COMMAND"
  grep -Fq 'A **reconciliation**' "$COMMAND"
  grep -Fq 'never write only the writable side' "$COMMAND"
  grep -Fq 'is refused outright: writing it would follow the link' "$COMMAND"
  grep -Fq 'merges <rule>' "$COMMAND"
  grep -Fq 'Never add a near-copy beside it.' "$COMMAND"
  grep -Fq 'Never target transient state' "$COMMAND"
  grep -Fq 'disappears or is buried' "$COMMAND"
  grep -Fq 'every codified rule records its approving date' "$COMMAND"
}

# ---------------------------------------------------------------------------
# Planner: durability, tier, repetition, relation, transient targets
# ---------------------------------------------------------------------------

write_candidates() {
  printf '%b\n' "$@" > "$TEST_ROOT/candidates.tsv"
}

@test "a repeated preference produces exactly one proposal with tier and evidence" {
  write_candidates \
    "lint-preference	preference	2	project	read	new	/p/project/PROJECT_CONVENTIONS.md	always run the linter before committing (turn 3)" \
    "lint-preference	preference	2	project	read	new	/p/project/PROJECT_CONVENTIONS.md	always run the linter before committing (turn 9)"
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
    *"tier: read (reading only; weak"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"form: rule"*) ;;
    *) return 1 ;;
  esac
}

@test "a mechanical-check tier is reported as such" {
  write_candidates \
    "lint-check	preference	2	project	check	new	/p/project/.claude/skills/demo/references/rules.md	always run the linter before committing (turns 3, 5)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  case "$output" in
    *"tier: mechanical check"*) ;;
    *) return 1 ;;
  esac
}

@test "a reject-tier finding is not proposed" {
  write_candidates \
    "no-home	preference	3	project	reject	new	/p/project/PROJECT_CONVENTIONS.md	no durable place enforces this (three times)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 0 ]
  case "$output" in
    *"enforcement tier is reject"*) ;;
    *) return 1 ;;
  esac
}

@test "a single-task fact is rejected as not durable with the reason" {
  write_candidates \
    "branch-name	preference	2	task	read	new	/p/project/PROJECT_CONVENTIONS.md	use feat/610-rig-learn for this issue (turn 4)"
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
    "table-format	parameter	1	project	read	new	/p/project/PROJECT_CONVENTIONS.md	prefer tables with three columns (turn 6)"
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
    "table-format	parameter	3	project	read	new	/p/project/PROJECT_CONVENTIONS.md	prefer tables with three columns (turns 6, 8, 12)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 1 ]
  case "$output" in
    *"form: flag (documented agent behaviour; not a CLI parser)"*) ;;
    *) return 1 ;;
  esac
}

@test "a cross-file contradiction is draft-only and never writes one side" {
  write_candidates \
    "merge-gate	preference	2	project	read	contradicts:/p/project/CLAUDE.md	/p/project/PROJECT_CONVENTIONS.md	standing merge approval is fine (turns 2, 7)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 1 ]
  case "$output" in
    *"form: reconciliation"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"contradicts: /p/project/CLAUDE.md"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"draft-only: cross-file contradiction"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"do not write only this side"*) ;;
    *) return 1 ;;
  esac
}

@test "an in-file contradiction becomes a reconciliation, never an append" {
  write_candidates \
    "merge-gate	preference	2	project	read	contradicts:/p/project/PROJECT_CONVENTIONS.md	/p/project/PROJECT_CONVENTIONS.md	the conventions contradict themselves (turns 2, 7)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 1 ]
  case "$output" in
    *"form: reconciliation"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"reconcile the two statements into one rule; do not append a third"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"draft-only:"*) return 1 ;;
    *) ;;
  esac
}

@test "a near-duplicate becomes a merge that names the rule it replaces" {
  write_candidates \
    "execution-lanes	preference	2	project	read	merges:default execution shape	/p/project/PROJECT_CONVENTIONS.md	run the lanes in this order (turns 4, 9)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 1 ]
  case "$output" in
    *"form: merge (edit the existing rule)"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"replaces: default execution shape"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"instead of adding a near-copy"*) ;;
    *) return 1 ;;
  esac
}

@test "an already-present finding is refused as already present" {
  write_candidates \
    "lint-preference	preference	2	project	read	already	/p/project/PROJECT_CONVENTIONS.md	always run the linter (turns 3, 9)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 0 ]
  case "$output" in
    *"already present:"*) ;;
    *) return 1 ;;
  esac
}

@test "a transient snapshot target is refused and names the durable alternative" {
  write_candidates \
    "late-lint	preference	2	project	read	new	/p/project/.rig/memory/CONTEXT_SNAPSHOT.md	always run the linter (turns 3, 9)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 0 ]
  case "$output" in
    *"transient target"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *'durable alternative: $RIG_DIR/memory/PROJECT_CONVENTIONS.md'*) ;;
    *) return 1 ;;
  esac
}

@test "ERRORS.md and RIG_GAPS.md are transient targets" {
  write_candidates \
    "error-rule	preference	2	project	read	new	/p/project/.rig/memory/ERRORS.md	always run the linter (turns 3, 9)" \
    "gap-rule	preference	2	project	read	new	/p/project/.rig/memory/RIG_GAPS.md	the hook order is wrong (turns 4, 8)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 0 ]
  case "$output" in
    *"transient target 'ERRORS.md'"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"transient target 'RIG_GAPS.md'"*) ;;
    *) return 1 ;;
  esac
}

@test "a lowercase transient name is refused by planner, guard, and applier" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local upper="$rig/memory/CONTEXT_SNAPSHOT.md"
  local lower="$rig/memory/context_snapshot.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo" "$rig/memory"
  printf '# Snapshot\n' > "$upper"
  cp "$upper" "$TEST_ROOT/before"
  printf '# Snapshot\n\n**Convention**: a rule that must not land here.\n' > "$content"

  write_candidates \
    "snapshot-rule	preference	2	project	read	new	$lower	always run the linter (turns 3, 9)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 0 ]
  case "$output" in
    *"transient target"*) ;;
    *) return 1 ;;
  esac

  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$lower" --approved "$lower"
  [ "$status" -eq 3 ]
  case "$output" in
    *"sensitivity: transient"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"decision: refuse"*) ;;
    *) return 1 ;;
  esac

  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$upper" --approved "$upper"
  [ "$status" -eq 3 ]
  case "$output" in
    *"sensitivity: transient"*) ;;
    *) return 1 ;;
  esac

  run env HOME="$TEST_HOME" bash "$APPLY" --target "$lower" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$rig" \
    --validate-kind rule
  [ "$status" -eq 5 ]
  cmp -s "$upper" "$TEST_ROOT/before"
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "a protected target prints one decision, not refuse and draft-only together" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  mkdir -p "$repo" "$rig"
  printf 'base\n' > "$repo/CLAUDE.md"
  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$repo/CLAUDE.md" --approved "$repo/CLAUDE.md" --confirm "$repo/CLAUDE.md"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^decision:')" -eq 1 ]
  case "$output" in
    *"decision: draft-only"*) ;;
    *) return 1 ;;
  esac
}

@test "an empty evidence quote or a relative target is rejected" {
  write_candidates \
    "no-evidence	preference	2	project	read	new	/p/project/PROJECT_CONVENTIONS.md	" \
    "relative	preference	2	project	read	new	PROJECT_CONVENTIONS.md	use the short file name (turns 2, 6)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 0 ]
  case "$output" in
    *"evidence is empty"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"target must be an absolute path"*) ;;
    *) return 1 ;;
  esac
}

@test "distinct findings stay separate proposals" {
  write_candidates \
    "a	preference	2	project	read	new	/p/project/PROJECT_CONVENTIONS.md	always run the linter (turn 1)" \
    "b	correction	2	project	read	new	/p/project/.claude/skills/demo/SKILL.md	quote file paths in full (turns 3, 5)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 2 ]
}

# ---------------------------------------------------------------------------
# Target guard: per-write approval, protected/shared draft-only delivery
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

@test "a confirmed protected target yields a patch and never a write" {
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
    *"decision: draft-only"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"delivery: human-applicable patch; never write this target"*) ;;
    *) return 1 ;;
  esac
  [ "$(cat "$repo/CLAUDE.md")" = "base" ]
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
  case "$output" in
    *"decision: allow"*) ;;
    *) return 1 ;;
  esac
}

@test "a symlinked directory cannot smuggle a governed file past the guard" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local governed="$TEST_ROOT/rig/rules/coding-standards.md"
  local target="$TEST_ROOT/repo/docs/linked/coding-standards.md"
  mkdir -p "$repo/docs" "$rig/rules"
  printf 'governed rule\n' > "$governed"
  ln -s "$rig/rules" "$repo/docs/linked"
  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$target" --approved "$target" --confirm "$target"
  [ "$status" -eq 0 ]
  case "$output" in
    *"sensitivity: protected"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"decision: draft-only"*) ;;
    *) return 1 ;;
  esac
  [ "$(cat "$governed")" = "governed rule" ]
}

@test "a symlinked file target is refused outright by the guard" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local real="$TEST_ROOT/repo/real-rule.md" link="$TEST_ROOT/repo/link-rule.md"
  mkdir -p "$repo" "$rig"
  printf 'real\n' > "$real"
  ln -s "$real" "$link"
  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$link" --approved "$link"
  [ "$status" -eq 3 ]
  case "$output" in
    *"target is a symlink"*) ;;
    *) return 1 ;;
  esac
  [ -L "$link" ]
  [ "$(cat "$real")" = "real" ]
}

# ---------------------------------------------------------------------------
# Applier: dry-run, duplicate, transient, protected, provenance, rollback
# ---------------------------------------------------------------------------

@test "dry-run writes nothing at all" {
  local target="$TEST_ROOT/out/PROJECT_CONVENTIONS.md" content="$TEST_ROOT/new.md"
  mkdir -p "$TEST_ROOT/out"
  printf 'new rule\n**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind rule --dry-run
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
  printf '# Conventions\n\n**Convention**: Always run the linter before committing.\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind rule
  [ "$status" -eq 0 ]
  case "$output" in
    *"already present:"*) ;;
    *) return 1 ;;
  esac
  cmp -s "$target" "$TEST_ROOT/before"
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "a transient snapshot target is refused before any write" {
  local rig="$TEST_ROOT/rig" target="$TEST_ROOT/rig/memory/CONTEXT_SNAPSHOT.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$rig/memory"
  printf '# Snapshot\n' > "$target"
  cp "$target" "$TEST_ROOT/before"
  printf '# Snapshot\n\n**Convention**: Always run the linter.\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$rig" --validate-kind rule
  [ "$status" -eq 5 ]
  case "$output" in
    *"transient target"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"PROJECT_CONVENTIONS.md"*) ;;
    *) return 1 ;;
  esac
  cmp -s "$target" "$TEST_ROOT/before"
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "the applier refuses a protected target even when the guard is skipped" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local target="$TEST_ROOT/repo/CLAUDE.md" content="$TEST_ROOT/new.md"
  mkdir -p "$repo" "$rig/rules"
  printf 'base\n' > "$target"
  cp "$target" "$TEST_ROOT/before"
  printf 'base\n\n**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$rig" \
    --validate-kind rule
  [ "$status" -eq 6 ]
  case "$output" in
    *"protected target"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"delivery: patch"*) ;;
    *) return 1 ;;
  esac
  cmp -s "$target" "$TEST_ROOT/before"
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "the applier refuses a symlinked directory that resolves into governance" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local governed="$TEST_ROOT/rig/rules/coding-standards.md"
  local target="$TEST_ROOT/repo/docs/linked/coding-standards.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo/docs" "$rig/rules"
  printf 'governed rule\n' > "$governed"
  cp "$governed" "$TEST_ROOT/before"
  ln -s "$rig/rules" "$repo/docs/linked"
  printf 'governed rule\n\n**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$rig" \
    --validate-kind rule
  [ "$status" -eq 6 ]
  cmp -s "$governed" "$TEST_ROOT/before"
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "the applier refuses a symlinked file target and keeps the link" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local real="$TEST_ROOT/repo/real-rule.md" link="$TEST_ROOT/repo/link-rule.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo" "$rig"
  printf 'real\n' > "$real"
  cp "$real" "$TEST_ROOT/before"
  ln -s "$real" "$link"
  printf 'real\n\n**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$link" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$rig" \
    --validate-kind rule
  [ "$status" -eq 8 ]
  case "$output" in
    *"symlinked target"*) ;;
    *) return 1 ;;
  esac
  [ -L "$link" ]
  cmp -s "$real" "$TEST_ROOT/before"
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "a case-insensitive volume cannot bypass governance through case variants" {
  # This seed proves the bypass only on a case-insensitive volume (macOS APFS
  # default). It is skipped on a case-sensitive runner, where the alias cannot
  # exist.
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local governed="$rig/rules/coding-standards.md"
  local existing="$rig/RULES/coding-standards.md"
  local fresh="$rig/RULES/new-rule.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo" "$rig/rules"
  printf 'governed rule\n' > "$governed"
  # Only meaningful where the filesystem folds case.
  printf 'probe\n' > "$rig/rules/ProbeFile.md"
  if [ ! -e "$rig/rules/probefile.md" ]; then
    rm -f "$rig/rules/ProbeFile.md"
    skip "case-sensitive volume"
  fi
  rm -f "$rig/rules/ProbeFile.md"
  cp "$governed" "$TEST_ROOT/before"
  printf 'governed rule\n\n**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"

  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$existing" --approved "$existing" --confirm "$existing"
  [ "$status" -eq 0 ]
  case "$output" in
    *"sensitivity: protected"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"decision: draft-only"*) ;;
    *) return 1 ;;
  esac

  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$fresh" --approved "$fresh" --confirm "$fresh"
  [ "$status" -eq 0 ]
  case "$output" in
    *"decision: draft-only"*) ;;
    *) return 1 ;;
  esac

  run env HOME="$TEST_HOME" bash "$APPLY" --target "$existing" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$rig" \
    --validate-kind rule
  [ "$status" -eq 6 ]
  cmp -s "$governed" "$TEST_ROOT/before"

  run env HOME="$TEST_HOME" bash "$APPLY" --target "$fresh" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$rig" \
    --validate-kind rule
  [ "$status" -eq 6 ]
  [ ! -e "$TEST_ROOT/rig/rules/new-rule.md" ]
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "a dangling intermediate symlink is refused cleanly, not a traceback" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local target="$TEST_ROOT/repo/dangling/new.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo" "$rig"
  ln -s "$TEST_ROOT/missing-directory" "$repo/dangling"
  printf '**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"

  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$target" --approved "$target"
  [ "$status" -eq 3 ]
  case "$output" in
    *"dangling symlink"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"Traceback"*) return 1 ;;
    *) ;;
  esac

  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$rig" \
    --validate-kind rule
  [ "$status" -eq 8 ]
  case "$output" in
    *"dangling symlink"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"Traceback"*) return 1 ;;
    *) ;;
  esac
}

@test "the provenance requirement is default-on and has an explicit override" {
  local target="$TEST_ROOT/plain-rule.md" content="$TEST_ROOT/plain.md"
  printf '# Plain\n' > "$target"
  cp "$target" "$TEST_ROOT/before"
  printf '# Plain\n\n**Convention**: no provenance here.\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind rule
  [ "$status" -eq 7 ]
  cmp -s "$target" "$TEST_ROOT/before"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind rule --allow-missing-provenance
  [ "$status" -eq 0 ]
  grep -Fq 'no provenance here' "$target"
}

@test "a codified rule without approving date, tier, and evidence is refused" {
  local target="$TEST_ROOT/PROJECT_CONVENTIONS.md" content="$TEST_ROOT/new.md"
  printf '# Conventions\n' > "$target"
  cp "$target" "$TEST_ROOT/before"
  printf '# Conventions\n\n**Convention**: Always run the linter.\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind rule
  [ "$status" -eq 7 ]
  case "$output" in
    *"missing provenance"*) ;;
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
  printf '%s\n' '---' 'name: demo' '---' '' '# Demo' 'No description field.' \
    '**Approved**: 2026-12-03' '<!-- rig-learn: tier: read; evidence: "x" -->' > "$content"
  run env HOME="$TEST_HOME" CODEX_HOME= bash "$APPLY" --target "$skill" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind skill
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
  printf '%s\n' '---' 'name: demo' 'description: A description the stub rejects, expanded.' '---' '' '# Demo' \
    '**Approved**: 2026-12-03' '<!-- rig-learn: tier: read; evidence: "x" -->' > "$content"
  printf '%s\n' 'import sys' 'print("stub says the description is too vague")' 'raise SystemExit(1)' > "$stub"
  run env HOME="$TEST_HOME" RIG_LEARN_QUICK_VALIDATE="$stub" bash "$APPLY" \
    --target "$skill" --content "$content" --backup-dir "$TEST_ROOT/backups" \
    --repo "$TEST_ROOT/repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind skill
  [ "$status" -eq 4 ]
  case "$output" in
    *"stub says the description is too vague"*) ;;
    *) return 1 ;;
  esac
  cmp -s "$skill" "$TEST_ROOT/before-skill"
}

@test "quick_validate is discovered in the installed .system skill-creator layout" {
  local skill="$TEST_ROOT/skills/demo/SKILL.md" content="$TEST_ROOT/new-skill.md"
  local system="$TEST_HOME/.codex/skills/.system/skill-creator/scripts"
  mkdir -p "$TEST_ROOT/skills/demo" "$system"
  printf '%s\n' '---' 'name: demo' 'description: A description the system stub rejects.' '---' '' '# Demo' > "$skill"
  cp "$skill" "$TEST_ROOT/before-skill"
  printf '%s\n' '---' 'name: demo' 'description: A description the system stub rejects, expanded.' '---' '' '# Demo' \
    '**Approved**: 2026-12-03' '<!-- rig-learn: tier: read; evidence: "x" -->' > "$content"
  printf '%s\n' 'import sys' 'print("system quick_validate rejected it")' 'raise SystemExit(1)' > "$system/quick_validate.py"
  run env HOME="$TEST_HOME" bash "$APPLY" \
    --target "$skill" --content "$content" --backup-dir "$TEST_ROOT/backups" \
    --repo "$TEST_ROOT/repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind skill
  [ "$status" -eq 4 ]
  case "$output" in
    *"system quick_validate rejected it"*) ;;
    *) return 1 ;;
  esac
  cmp -s "$skill" "$TEST_ROOT/before-skill"
}

@test "a valid change with provenance is applied and the previous bytes are backed up" {
  local target="$TEST_ROOT/PROJECT_CONVENTIONS.md" content="$TEST_ROOT/new.md"
  printf '# Conventions\n' > "$target"
  printf '%s\n' '# Conventions' '' '## [Lint order]' '' \
    '**Convention**: Always run the linter before committing.' \
    '**Approved**: 2026-12-03' \
    '<!-- rig-learn: tier: read; evidence: "always run the linter (turn 3)" -->' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind rule
  [ "$status" -eq 0 ]
  case "$output" in
    *"applied:"*) ;;
    *) return 1 ;;
  esac
  grep -Fq 'Always run the linter' "$target"
  grep -Fq 'tier: read' "$target"
  [ "$(find "$TEST_ROOT/backups" -type f | wc -l | tr -d ' ')" -eq 1 ]
  local backup
  backup="$(find "$TEST_ROOT/backups" -type f | head -1)"
  [ "$(cat "$backup")" = "# Conventions" ]
}

# ---------------------------------------------------------------------------
# Recorder: provenance and source marking
# ---------------------------------------------------------------------------

@test "provenance is recorded with the approving date, tier, and evidence" {
  local rig="$TEST_ROOT/rig" target="$TEST_ROOT/skills/demo/SKILL.md"
  local source="$TEST_ROOT/ERRORS.md"
  mkdir -p "$rig/memory"
  printf '## [2026-12-03] - Linter ran after commit\n\n**Symptom**: late lint.\n' > "$source"
  run bash "$RECORD" --rig-dir "$rig" --target "$target" \
    --evidence 'always run the linter before committing (turn 3)' --tier read \
    --backup "$TEST_ROOT/backups/demo" --source "$source" --entry-title 'Linter ran after commit'
  [ "$status" -eq 0 ]
  [ -f "$rig/memory/LEARN_LOG.md" ]
  grep -Fq 'always run the linter before committing (turn 3)' "$rig/memory/LEARN_LOG.md"
  grep -Fq -- '- **Approved**: ' "$rig/memory/LEARN_LOG.md"
  grep -Fq -- '- **Tier**: read' "$rig/memory/LEARN_LOG.md"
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
  grep -Fq 'draft-only' "$codex/rig-learn/references/command.md"
  grep -Fq 'Do not scan transcript files.' "$codex/rig-learn/references/command.md"

  run env PYTHONPATH="$REPO_ROOT/installer" python3 \
    "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$opencode" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  [ -f "$opencode/rig-learn.md" ]
  grep -Fq 'rig-learn' "$opencode/rig-learn.md"
  grep -Fq 'already present' "$opencode/rig-learn.md"
  grep -Fq 'reconciliation' "$opencode/rig-learn.md"
}

@test "a fresh install delivers rig-learn to every provider" {
  local project="$TEST_ROOT/project" fake="$TEST_ROOT/provider-bin"
  local home="$TEST_ROOT/install-home"
  mkdir -p "$project" "$home" "$fake"
  git -C "$project" init -q
  # Hosted CI has no OpenCode binary, and the installer requires the pinned
  # version for an OpenCode project target. Stub the exact reported version.
  cat > "$fake/opencode" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$fake/opencode"
  run env HOME="$home" PATH="$fake:$PATH" bash "$REPO_ROOT/install.sh" --project-only \
    --target "$project" --project-name LearnTest --tracking repo \
    --project-agent all --strategy merge < /dev/null
  [ "$status" -eq 0 ]
  [ -f "$project/.claude/commands/rig-learn.md" ]
  [ -f "$project/.agents/skills/rig-learn/SKILL.md" ]
  [ -f "$project/.opencode/commands/rig-learn.md" ]
  [ -f "$project/.opencode/skills/rig-learn/SKILL.md" ]
  grep -Fq 'Do not scan transcript files.' "$project/.claude/commands/rig-learn.md"
  grep -Fq 'already present' "$project/.agents/skills/rig-learn/references/command.md"
  grep -Fq 'already present' "$project/.opencode/commands/rig-learn.md"
}

@test "an OpenCode install delivers rig-learn where OpenCode reads it" {
  local project="$TEST_ROOT/opencode-project" fake="$TEST_ROOT/opencode-bin"
  local home="$TEST_ROOT/opencode-home"
  mkdir -p "$project" "$home" "$fake"
  git -C "$project" init -q
  printf '#!/usr/bin/env bash\nif [ "${1:-}" = "--version" ]; then printf "opencode v2.4.2\\n"; fi\n' > "$fake/opencode"
  chmod +x "$fake/opencode"
  run env HOME="$home" PATH="$fake:$PATH" bash "$REPO_ROOT/install.sh" --project-only \
    --target "$project" --project-name LearnOpenCode --tracking repo \
    --project-agent opencode --strategy merge < /dev/null
  [ "$status" -eq 0 ]
  [ -f "$project/.opencode/commands/rig-learn.md" ]
  [ -f "$project/.opencode/skills/rig-learn/SKILL.md" ]
  grep -Fq 'already present' "$project/.opencode/commands/rig-learn.md"
  grep -Fq 'Do not scan transcript files.' "$project/.opencode/commands/rig-learn.md"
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

# ---------------------------------------------------------------------------
# #982 - validation hardening
# ---------------------------------------------------------------------------

@test "provenance is required from the target class, not --validate-kind" {
  local target="$TEST_ROOT/PROJECT_CONVENTIONS.md" content="$TEST_ROOT/new.md"
  printf '# Conventions\n\n- Existing rule.\n' > "$target"
  cp "$target" "$TEST_ROOT/before"
  printf '# Conventions\n\n- Existing rule.\n- A new rule with no provenance.\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind docs
  [ "$status" -eq 7 ]
  case "$output" in
    *"missing provenance"*) ;;
    *) return 1 ;;
  esac
  cmp -s "$target" "$TEST_ROOT/before"
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "a punctuation-only edit is written, not reported already present" {
  local repo="$TEST_ROOT/repo" target="$TEST_ROOT/repo/docs/guide.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo/docs"
  printf 'Always run the linter.\n' > "$target"
  cp "$target" "$TEST_ROOT/before"
  printf 'Always run the linter!\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind docs
  [ "$status" -eq 0 ]
  case "$output" in
    *"already present:"*) return 1 ;;
    *) ;;
  esac
  grep -Fq 'Always run the linter!' "$target"
  if cmp -s "$target" "$TEST_ROOT/before"; then
    return 1
  fi
}

@test "a configured policy root protects a target before the root exists" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local target="$TEST_ROOT/repo/docs/future/new.md" content="$TEST_ROOT/new.md"
  mkdir -p "$repo" "$rig/rules"
  printf '[REPO]/docs/future/\n' > "$rig/rules/protected-paths.txt"
  printf '**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"

  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$target" --approved "$target" --confirm "$target"
  [ "$status" -eq 0 ]
  case "$output" in
    *"sensitivity: protected"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"decision: draft-only"*) ;;
    *) return 1 ;;
  esac

  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$rig" \
    --validate-kind rule
  [ "$status" -eq 6 ]
  [ ! -e "$target" ]
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "a duplicate id across targets is rejected instead of proposed twice" {
  write_candidates \
    "same-id-a	preference	2	project	read	new	/p/project/docs/one.md	always run the linter (turn 2)" \
    "same-id-a	preference	2	project	read	new	/p/project/docs/two.md	always run the linter (turn 2)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c 'duplicate id')" -eq 2 ]
}

@test "the recorder refuses a protected target and writes no record" {
  local rig="$TEST_ROOT/rig" target="$TEST_ROOT/rig/rules/coding-standards.md"
  mkdir -p "$rig/rules"
  printf 'governed rule\n' > "$target"
  run bash "$RECORD" --rig-dir "$rig" --repo "$TEST_ROOT/repo" \
    --target "$target" --evidence 'always run the linter (turn 2)'
  [ "$status" -eq 6 ]
  case "$output" in
    *"protected target"*) ;;
    *) return 1 ;;
  esac
  [ ! -e "$rig/memory/LEARN_LOG.md" ]
  [ ! -e "$rig/memory" ]
}

@test "already present does not short-circuit a protected refusal" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local target="$TEST_ROOT/repo/CLAUDE.md" content="$TEST_ROOT/new.md"
  mkdir -p "$repo" "$rig/rules"
  printf 'base\n' > "$target"
  printf 'base\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$rig" \
    --validate-kind rule
  [ "$status" -eq 6 ]
  case "$output" in
    *"already present:"*) return 1 ;;
    *) ;;
  esac
  case "$output" in
    *"protected target"*) ;;
    *) return 1 ;;
  esac
}

@test "a directory target is refused cleanly without a leftover temp file" {
  local repo="$TEST_ROOT/repo" content="$TEST_ROOT/new.md"
  mkdir -p "$repo/docs"
  printf '**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$repo/docs" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind docs
  [ "$status" -eq 9 ]
  case "$output" in
    *"Traceback"*) return 1 ;;
    *) ;;
  esac
  case "$output" in
    *"not a regular file"*) ;;
    *) return 1 ;;
  esac
  [ ! -e "$repo/.docs.rig-learn-tmp" ]
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "an impossible date, empty tier, and empty evidence all fail provenance" {
  local target="$TEST_ROOT/PROJECT_CONVENTIONS.md" content="$TEST_ROOT/new.md"
  printf '# Conventions\n' > "$target"
  cp "$target" "$TEST_ROOT/before"

  printf '%s\n' '# Conventions' '' '**Convention**: Always run the linter.' \
    '**Approved**: 2026-13-45' \
    '<!-- rig-learn: tier: read; evidence: "always run the linter (turn 2)" -->' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind rule
  [ "$status" -eq 7 ]
  case "$output" in
    *"not a real calendar date"*) ;;
    *) return 1 ;;
  esac

  printf '%s\n' '# Conventions' '' '**Convention**: Always run the linter.' \
    '**Approved**: 2026-12-03' \
    '<!-- rig-learn: tier:; evidence: "always run the linter (turn 2)" -->' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind rule
  [ "$status" -eq 7 ]

  printf '%s\n' '# Conventions' '' '**Convention**: Always run the linter.' \
    '**Approved**: 2026-12-03' \
    '<!-- rig-learn: tier: read; evidence: -->' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind rule
  [ "$status" -eq 7 ]

  cmp -s "$target" "$TEST_ROOT/before"
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "rig-self-improve names the OpenCode pre-write guard and treats refusal as delivery" {
  local propose="$REPO_ROOT/templates/project/.claude/commands/rig-self-improve.md"
  grep -Fq '.opencode/plugins/rig-guard.ts' "$propose"
  grep -Fq 'pre-write guard' "$propose"
  grep -Fq 'RIG_PROTECTED_PATH_DENIED' "$propose"
  grep -Fq 'delivery format' "$propose"
  run grep -Fi 'no provider-side protection' "$propose"
  [ "$status" -ne 0 ]
}

# ---------------------------------------------------------------------------
# #982 review F1-F8
# ---------------------------------------------------------------------------

@test "#982 F1 a not-yet-created policy root folds case like pre-tool.sh" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local target="$TEST_ROOT/repo/DoCs/future/new.md" content="$TEST_ROOT/new.md"
  mkdir -p "$repo" "$rig/rules"
  printf '[REPO]/docs/future/\n' > "$rig/rules/protected-paths.txt"
  printf '**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"

  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$target" --approved "$target" --confirm "$target"
  [ "$status" -eq 0 ]
  case "$output" in
    *"sensitivity: protected"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"decision: draft-only"*) ;;
    *) return 1 ;;
  esac

  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$rig" \
    --validate-kind rule
  [ "$status" -eq 6 ]
  [ ! -e "$target" ]
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "#982 F2 the recorder refuses a protected source and writes no marker" {
  local rig="$TEST_ROOT/rig" source="$TEST_ROOT/rig/rules/lesson.md"
  local target="$TEST_ROOT/skills/demo/SKILL.md"
  mkdir -p "$rig/rules" "$TEST_ROOT/skills/demo"
  printf '## [2026-12-03] - A lesson\n' > "$source"
  cp "$source" "$TEST_ROOT/before-source"
  run bash "$RECORD" --rig-dir "$rig" --repo "$TEST_ROOT/repo" \
    --target "$target" --evidence 'x' --source "$source" --entry-title 'A lesson'
  [ "$status" -eq 6 ]
  case "$output" in
    *"protected source"*) ;;
    *) return 1 ;;
  esac
  [ ! -e "$rig/memory/LEARN_LOG.md" ]
  cmp -s "$source" "$TEST_ROOT/before-source"
}

@test "#982 F2 the recorder requires --repo for a repo-governed source" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local source="$TEST_ROOT/repo/CLAUDE.md" target="$TEST_ROOT/skills/demo/SKILL.md"
  mkdir -p "$repo" "$rig" "$TEST_ROOT/skills/demo"
  printf '## [2026-12-03] - A lesson\n' > "$source"
  cp "$source" "$TEST_ROOT/before-source"
  run bash "$RECORD" --rig-dir "$rig" \
    --target "$target" --evidence 'x' --source "$source" --entry-title 'A lesson'
  [ "$status" -eq 6 ]
  case "$output" in
    *"--repo is required"*) ;;
    *) return 1 ;;
  esac
  [ ! -e "$rig/memory/LEARN_LOG.md" ]
  cmp -s "$source" "$TEST_ROOT/before-source"
}

@test "#982 F3 a lowercase skill.md gets the frontmatter validator" {
  local skill="$TEST_ROOT/skills/demo/skill.md" content="$TEST_ROOT/new-skill.md"
  mkdir -p "$TEST_ROOT/skills/demo"
  printf '%s\n' '---' 'name: demo' '---' '' '# Demo' > "$skill"
  cp "$skill" "$TEST_ROOT/before-skill"
  printf '%s\n' '---' 'name: demo' '---' '' '# Demo' \
    '**Approved**: 2026-12-03' '<!-- rig-learn: tier: read; evidence: "x" -->' > "$content"
  run env HOME="$TEST_HOME" CODEX_HOME= bash "$APPLY" --target "$skill" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind skill
  [ "$status" -eq 4 ]
  case "$output" in
    *"no description"*) ;;
    *) return 1 ;;
  esac
  cmp -s "$skill" "$TEST_ROOT/before-skill"
}

@test "#982 F3 an OpenCode command validates by its own frontmatter shape" {
  local repo="$TEST_ROOT/repo" target="$TEST_ROOT/repo/.opencode/commands/rig-demo.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo/.opencode/commands"
  printf '%s\n' '---' 'description: Run The Rig demo workflow for this repository.' '---' '' \
    '# Rig demo' '**Approved**: 2026-12-03' \
    '<!-- rig-learn: tier: read; evidence: "x" -->' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind command
  [ "$status" -eq 0 ]
  grep -Fq 'description: Run The Rig demo' "$target"
}

@test "#982 F3 docs/commands is docs, not a Claude command" {
  local repo="$TEST_ROOT/repo" target="$TEST_ROOT/repo/docs/commands/notes.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo/docs/commands"
  printf '# Notes\n\n## One\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind docs
  [ "$status" -eq 0 ]
  grep -Fq '## One' "$target"
}

@test "#982 F4 reorder, deletion, and indentation edits are written" {
  local repo="$TEST_ROOT/repo" target="$TEST_ROOT/repo/docs/guide.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo/docs"

  printf 'A\nB\n' > "$target"
  printf 'B\nA\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind docs
  [ "$status" -eq 0 ]
  [ "$(cat "$target")" = "$(printf 'B\nA')" ]

  printf 'A\nB\n' > "$target"
  printf 'A\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind docs
  [ "$status" -eq 0 ]
  [ "$(cat "$target")" = "A" ]

  printf 'A\n' > "$target"
  printf '  A\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind docs
  [ "$status" -eq 0 ]
  [ "$(cat "$target")" = "  A" ]
}

@test "#982 F5 an ancestor that is a regular file refuses cleanly" {
  local repo="$TEST_ROOT/repo" target="$TEST_ROOT/repo/notes.txt/child.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo"
  printf 'not a directory\n' > "$repo/notes.txt"
  printf '**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind rule
  [ "$status" -eq 9 ]
  case "$output" in
    *"Traceback"*) return 1 ;;
    *) ;;
  esac
  case "$output" in
    *"not a directory"*) ;;
    *) return 1 ;;
  esac
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "#982 F5 a trailing-slash target is refused, not written as a file" {
  local repo="$TEST_ROOT/repo" content="$TEST_ROOT/new.md"
  mkdir -p "$repo"
  printf '**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$repo/newdir/" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind rule
  [ "$status" -eq 9 ]
  [ ! -e "$repo/newdir" ]
}

@test "#982 F6 ids are trimmed, validated, and cannot collide" {
  write_candidates \
    "dup-b	preference	2	project	read	new	/p/project/docs/one.md	always run the linter (turn 2)" \
    "dup-b 	preference	2	project	read	new	/p/project/docs/two.md	always run the linter (turn 2)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c 'duplicate id')" -eq 2 ]

  write_candidates \
    "   	preference	2	project	read	new	/p/project/docs/one.md	always run the linter (turn 2)"
  run bash "$PLAN" --candidates "$TEST_ROOT/candidates.tsv"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^PROPOSAL ')" -eq 0 ]
  case "$output" in
    *"id must be"*) ;;
    *) return 1 ;;
  esac
}

@test "#982 F7 dry-run checks content and provenance before reporting success" {
  local target="$TEST_ROOT/PROJECT_CONVENTIONS.md" content="$TEST_ROOT/new.md"
  printf '# Conventions\n' > "$target"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" \
    --content "$TEST_ROOT/missing.md" --backup-dir "$TEST_ROOT/backups" \
    --repo "$TEST_ROOT/repo" --rig-dir "$TEST_ROOT/rig" --validate-kind rule --dry-run
  [ "$status" -eq 2 ]
  case "$output" in
    *"Traceback"*) return 1 ;;
    *) ;;
  esac
  case "$output" in
    *"cannot read content"*) ;;
    *) return 1 ;;
  esac

  printf '%s\n' '# Conventions' '' '**Convention**: no provenance.' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo="$TEST_ROOT/repo" \
    --rig-dir="$TEST_ROOT/rig" --validate-kind rule --dry-run
  [ "$status" -eq 7 ]
  case "$output" in
    *"missing provenance"*) ;;
    *) return 1 ;;
  esac
  [ ! -e "$TEST_ROOT/backups" ]
}

@test "#982 F8 customizing docs do not claim policy parity that does not exist" {
  local doc="$REPO_ROOT/docs/customizing.md"
  grep -Fq 'falls back to its built-in defaults' "$doc"
  grep -Fq 'adds its entries to its built-in set' "$doc"
  run grep -Fq 'read the same governance policy' "$doc"
  [ "$status" -ne 0 ]
}

@test "#982 F1 the recorder folds an existing ancestor only where the volume folds" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local target="$TEST_ROOT/rig/Rules/future/new.md"
  mkdir -p "$repo" "$rig/rules"
  if [ ! -d "$rig/Rules" ]; then
    skip "case-sensitive volume: Rules is a distinct directory"
  fi
  printf '[RIG_DIR]/rules/future/\n' > "$rig/rules/protected-paths.txt"
  run bash "$RECORD" --rig-dir "$rig" --repo "$repo" \
    --target "$target" --evidence 'x'
  [ "$status" -eq 6 ]
  case "$output" in
    *"protected target"*) ;;
    *) return 1 ;;
  esac
  [ ! -e "$rig/memory/LEARN_LOG.md" ]
}

@test "#982 F1 the recorder folds an absent policy tail on every volume" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local target="$TEST_ROOT/rig/rules/Future/new.md"
  mkdir -p "$repo" "$rig/rules"
  printf '[RIG_DIR]/rules/future/\n' > "$rig/rules/protected-paths.txt"
  run bash "$RECORD" --rig-dir "$rig" --repo "$repo" \
    --target "$target" --evidence 'x'
  [ "$status" -eq 6 ]
  case "$output" in
    *"protected target"*) ;;
    *) return 1 ;;
  esac
  [ ! -e "$rig/memory/LEARN_LOG.md" ]
}

@test "a missing candidates file is a clean rejection, not a traceback" {
  run bash "$PLAN" --candidates "$TEST_ROOT/no-such-candidates.tsv"
  [ "$status" -eq 2 ]
  case "$output" in
    *"Traceback"*) return 1 ;;
    *) ;;
  esac
  case "$output" in
    *"cannot read"*) ;;
    *) return 1 ;;
  esac
}

# ---------------------------------------------------------------------------
# #982 re-review R1-R5
# ---------------------------------------------------------------------------

@test "#982 R1 a pre-created ancestor does not defeat case-fold protection" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local target="$TEST_ROOT/repo/DoCs/future/new.md" content="$TEST_ROOT/new.md"
  mkdir -p "$repo/docs" "$rig/rules"
  if [ ! -d "$repo/DoCs" ]; then
    skip "case-sensitive volume"
  fi
  printf '[REPO]/docs/future/\n' > "$rig/rules/protected-paths.txt"
  printf '**Approved**: 2026-12-03\n<!-- rig-learn: tier: read; evidence: "x" -->\n' > "$content"

  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$target" --approved "$target" --confirm "$target"
  [ "$status" -eq 0 ]
  case "$output" in
    *"sensitivity: protected"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"decision: draft-only"*) ;;
    *) return 1 ;;
  esac

  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$rig" \
    --validate-kind rule
  [ "$status" -eq 6 ]

  run bash "$RECORD" --rig-dir "$rig" --repo "$repo" \
    --target "$target" --evidence 'x'
  [ "$status" -eq 6 ]
  [ ! -e "$rig/memory/LEARN_LOG.md" ]
}

@test "#982 R1 the policy root's own casing folds above an existing ancestor" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local target="$TEST_ROOT/repo/docs/future/new.md"
  mkdir -p "$repo/docs" "$rig/rules"
  if [ ! -d "$repo/Docs" ]; then
    skip "case-sensitive volume"
  fi
  printf '[REPO]/Docs/future/\n' > "$rig/rules/protected-paths.txt"
  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$target" --approved "$target" --confirm "$target"
  [ "$status" -eq 0 ]
  case "$output" in
    *"sensitivity: protected"*) ;;
    *) return 1 ;;
  esac
}

@test "#982 R2 a distinct Docs directory on a case-sensitive volume is not docs" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  local target="$TEST_ROOT/repo/Docs/future/new.md"
  mkdir -p "$repo/docs" "$rig/rules"
  if [ -d "$repo/Docs" ]; then
    skip "case-insensitive volume"
  fi
  mkdir -p "$repo/Docs"
  printf '[REPO]/docs/future/\n' > "$rig/rules/protected-paths.txt"
  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$target" --approved "$target"
  [ "$status" -eq 0 ]
  case "$output" in
    *"sensitivity: project"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"decision: allow"*) ;;
    *) return 1 ;;
  esac
}

@test "#982 R3 the guard refuses a regular-file ancestor and a directory shape" {
  local repo="$TEST_ROOT/repo" rig="$TEST_ROOT/rig"
  mkdir -p "$repo" "$rig"
  printf 'not a directory\n' > "$repo/notes.txt"

  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$repo/notes.txt/child.md" --approved "$repo/notes.txt/child.md"
  [ "$status" -eq 9 ]
  case "$output" in
    *"decision: refuse"*) ;;
    *) return 1 ;;
  esac
  case "$output" in
    *"not a directory"*) ;;
    *) return 1 ;;
  esac

  run bash "$GUARD" --repo "$repo" --rig-dir "$rig" \
    --target "$repo/newdir/" --approved "$repo/newdir/"
  [ "$status" -eq 9 ]
  case "$output" in
    *"directory-shaped"*) ;;
    *) return 1 ;;
  esac
}

@test "#982 R4 already present compares bytes and permits a pure removal" {
  local repo="$TEST_ROOT/repo" target="$TEST_ROOT/repo/docs/guide.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo/docs"

  printf 'A\r\nB\r\n' > "$target"
  printf 'A\nB\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind docs
  [ "$status" -eq 0 ]
  cmp -s "$target" "$content"

  target="$TEST_ROOT/repo/docs/invalid.md"
  printf '\377\n' > "$target"
  printf '\357\277\275\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind docs
  [ "$status" -eq 0 ]
  cmp -s "$target" "$content"

  target="$TEST_ROOT/PROJECT_CONVENTIONS.md"
  printf '%s\n' '# Conventions' '' '- Keep this rule.' '- Remove this rule.' \
    '**Approved**: 2026-12-03' \
    '<!-- rig-learn: tier: read; evidence: "x" -->' > "$target"
  printf '%s\n' '# Conventions' '' '- Keep this rule.' \
    '**Approved**: 2026-12-03' \
    '<!-- rig-learn: tier: read; evidence: "x" -->' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$TEST_ROOT/repo" \
    --rig-dir "$TEST_ROOT/rig" --validate-kind rule
  [ "$status" -eq 0 ]
  run grep -F 'Remove this rule' "$target"
  [ "$status" -ne 0 ]
}

@test "#982 R5 customizing points at the policy file and adapter protection" {
  local doc="$REPO_ROOT/docs/customizing.md"
  grep -Fq 'from `$RIG_DIR/rules/protected-paths.txt`' "$doc"
  grep -Fq 'always protects its own adapter entry points and cores' "$doc"
  run grep -Fq 'pre-tool.sh` → `RIG_PROTECTED` array' "$doc"
  [ "$status" -ne 0 ]
}

# ---------------------------------------------------------------------------
# #982 final re-review
# ---------------------------------------------------------------------------

@test "#982 final a provenance-only deletion still requires provenance" {
  local target="$TEST_ROOT/PROJECT_CONVENTIONS.md" content="$TEST_ROOT/new.md"
  printf '%s\n' '# Conventions' '' '- Keep this rule.' \
    '**Approved**: 2026-12-03' \
    '<!-- rig-learn: tier: read; evidence: "x" -->' > "$target"
  cp "$target" "$TEST_ROOT/before"
  printf '%s\n' '# Conventions' '' '- Keep this rule.' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo="$TEST_ROOT/repo" \
    --rig-dir="$TEST_ROOT/rig" --validate-kind rule
  [ "$status" -eq 7 ]
  cmp -s "$target" "$TEST_ROOT/before"
}

@test "#982 final a duplicate substitution still requires provenance" {
  local target="$TEST_ROOT/PROJECT_CONVENTIONS.md" content="$TEST_ROOT/new.md"
  printf '%s\n' '# Conventions' '' '- Rule A' '- Rule B' \
    '**Approved**: 2026-12-03' \
    '<!-- rig-learn: tier: read; evidence: "x" -->' > "$target"
  cp "$target" "$TEST_ROOT/before"
  printf '%s\n' '# Conventions' '' '- Rule B' '- Rule B' \
    '**Approved**: 2026-12-03' \
    '<!-- rig-learn: tier: read; evidence: "x" -->' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo="$TEST_ROOT/repo" \
    --rig-dir="$TEST_ROOT/rig" --validate-kind rule
  [ "$status" -eq 7 ]
  cmp -s "$target" "$TEST_ROOT/before"
}

@test "#982 final a distinct Docs directory does not derive docs on a case-sensitive volume" {
  local repo="$TEST_ROOT/repo" target="$TEST_ROOT/repo/Docs/guide.md"
  local content="$TEST_ROOT/new.md"
  mkdir -p "$repo/docs"
  if [ -d "$repo/Docs" ]; then
    skip "case-insensitive volume"
  fi
  mkdir -p "$repo/Docs"
  printf '# Guide\n\nA rule without provenance.\n' > "$content"
  run env HOME="$TEST_HOME" bash "$APPLY" --target "$target" --content "$content" \
    --backup-dir "$TEST_ROOT/backups" --repo "$repo" --rig-dir "$TEST_ROOT/rig" \
    --validate-kind docs
  [ "$status" -eq 7 ]
  [ ! -e "$target" ]
}

#!/usr/bin/env bats
# Settings registry and effect probes (#823).
#
# The registry is installer/settings-registry.tsv. The structural checks live in
# tests/settings-registry-check.py so each invariant reports on its own line and
# can run as its own bats test. The probe tests at the bottom set a non-default
# value and assert a behavioural difference: for `code` consumers the shipped
# reader or hook output changes; for `guidance` consumers the documented read
# block yields the configured value and the generated Codex skill carries it.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
CHECK="$REPO_ROOT/tests/settings-registry-check.py"
REVIEW="$REPO_ROOT/templates/project/.claude/commands/rig-review-diff.md"
KICKOFF="$REPO_ROOT/templates/project/.claude/commands/rig-kickoff.md"
GAPS="$REPO_ROOT/templates/project/.claude/commands/rig-self-feedback.md"

setup() {
  CASE="$BATS_TEST_TMPDIR/case"
  mkdir -p "$CASE/bin"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$CASE/bin/rig-config"
  cp "$REPO_ROOT/templates/project/bin/rig-tracker-config.py" "$CASE/bin/rig-tracker-config.py"
  chmod +x "$CASE/bin/rig-config"
  git -C "$CASE" init -q
  git -C "$CASE" config user.email test@example.com
  git -C "$CASE" config user.name "Settings Registry Test"
}

check() {
  run python3 "$CHECK" "$REPO_ROOT" "$1"
  [ "$status" -eq 0 ]
}

# review_block — print the documented rig-review-diff settings block, markers stripped.
review_block() {
  sed -n '/^# rig-review-settings:start$/,/^# rig-review-settings:end$/p' "$REVIEW" \
    | sed '/^# rig-review-settings:/d'
}

# run_review_settings — execute the documented rig-review-diff read block in CASE and
# print the five values pipe-separated.
run_review_settings() {
  local block
  block="$(review_block)"
  run bash -c "cd \"\$1\" && $block && printf '%s|%s|%s|%s|%s' \"\$TEST_COMMAND\" \"\$LINT_COMMAND\" \"\$TESTING\" \"\$STAGING_URL\" \"\$PROD_URL\"" _ "$CASE"
}

# generated_skill NAME — generate the Codex skill and print its command path.
generated_skill() {
  local name="$1" out="$BATS_TEST_TMPDIR/generated"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$out" --base-branch main \
    "$REPO_ROOT/templates/project/.claude/commands/$name.md"
  [ "$status" -eq 0 ]
  printf '%s/%s/references/command.md' "$out" "$name"
}

@test "settings registry: every row has a unique key and a valid layer and kind" {
  check shape
}

@test "settings registry: every documented and scaffolded key has a row" {
  check documented
}

@test "settings registry: every registry key is in the quick reference" {
  check undocumented
}

@test "settings registry: every key has an existing consumer that reads it" {
  check consumers
}

@test "settings registry: documented defaults match the scaffold and inline reader defaults" {
  check defaults
}

@test "settings registry: every documented enum value appears in a consumer" {
  check enums
}

@test "settings registry: every key names an existing probe test" {
  check probes
}

@test "settings registry: the retired retention setting is gone from the live layer" {
  check retired
}

@test "settings registry: a key added only to how-it-works fails the documented check" {
  local fixture="$BATS_TEST_TMPDIR/doc-fixture"
  mkdir -p "$fixture/installer" "$fixture/docs" "$fixture/templates/project"
  cp "$REPO_ROOT/installer/settings-registry.tsv" "$fixture/installer/"
  cp "$REPO_ROOT/docs/customizing.md" "$fixture/docs/"
  cp "$REPO_ROOT/docs/how-it-works.md" "$fixture/docs/"
  cp "$REPO_ROOT/templates/project/CLAUDE.md" "$fixture/templates/project/"
  printf '%s\n' '| `fake-setting:` | `on` | `on` | seeded drift |' \
    >> "$fixture/docs/how-it-works.md"

  run python3 "$CHECK" "$fixture" documented
  [ "$status" -eq 1 ]
  [[ "$output" == *"fake-setting"* ]] || return 1
  [[ "$output" == *"how-it-works.md"* ]] || return 1
}

@test "probe issue-ref-example: configured example replaces the tracker preset" {
  # Regression guard rather than an initial-red seed: rig-tracker-config.py
  # already returned `example`, so this pins the registry's claimed consumer
  # to the value the preset fallback and the configured override produce.
  printf 'issue-tracking: linear\n' > "$CASE/CLAUDE.md"
  run bash -c 'cd "$1" && python3 bin/rig-tracker-config.py show CLAUDE.md' _ "$CASE"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"example": "ENG-123"'* ]] || return 1

  printf 'issue-tracking: linear\nissue-ref-example: LIN-42\n' > "$CASE/CLAUDE.md"
  run bash -c 'cd "$1" && python3 bin/rig-tracker-config.py show CLAUDE.md' _ "$CASE"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"example": "LIN-42"'* ]] || return 1
}

@test "probe issue-creator: agent changes the kickoff guidance mode" {
  # Regression guard: the pre-#823 grep reader honoured `agent` as well, so
  # this pins the same behaviour after the kickoff block moved to the shared
  # reader, and proves the generated skill still selects the agent mode.
  local block
  block="$(sed -n '/^# kickoff-tracker-probe-start$/,/^# kickoff-tracker-probe-end$/p' "$KICKOFF" \
    | sed '/^# kickoff-tracker-probe/d')"

  printf 'issue-tracking: github\nissue-creator: user\n' > "$CASE/CLAUDE.md"
  run bash -o pipefail -c "cd \"\$1\" && $block" _ "$CASE"
  [ "$status" -eq 0 ]
  [ "$output" = "tracking=github creator=user" ]

  printf 'issue-tracking: github\nissue-creator: agent\n' > "$CASE/CLAUDE.md"
  run bash -o pipefail -c "cd \"\$1\" && $block" _ "$CASE"
  [ "$status" -eq 0 ]
  [ "$output" = "tracking=github creator=agent" ]

  skill="$(generated_skill rig-kickoff)"
  grep -Fq 'github-agent' "$skill"
  grep -Fq 'creator=agent' "$skill"
}

@test "probe test-command: a configured command reaches the generated review guidance" {
  printf 'test-command: pytest -q\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 0 ]
  [ "$output" = "pytest -q||||" ]

  printf '%s\n' 'test-command: pytest -k "not slow" tests/' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 0 ]
  [ "$output" = 'pytest -k "not slow" tests/||||' ]

  # Execution, not just the read: the review runs `bash -c "$TEST_COMMAND"`,
  # so a quoted argument and a shell operator must both survive.
  printf '%s\n' 'test-command: printf "%s|" one "two three" && printf "%s|" four' > "$CASE/CLAUDE.md"
  local block
  block="$(review_block)"
  run bash -c "cd \"\$1\" && $block && bash -c \"\$TEST_COMMAND\"" _ "$CASE"
  [ "$status" -eq 0 ]
  [ "$output" = "one|two three|four|" ]

  printf '# no settings\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 0 ]
  [ "$output" = "||||" ]

  printf 'test-command: pytest\ntest-command: npm test\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 2 ]

  skill="$(generated_skill rig-review-diff)"
  grep -Fq 'rig-review-settings:start' "$skill"
  grep -Fq 'bash -c "$TEST_COMMAND" 2>&1' "$skill"
}

@test "probe lint-command: a configured command reaches the generated review guidance" {
  printf 'lint-command: npm run lint\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 0 ]
  [ "$output" = "|npm run lint|||" ]

  printf '# no settings\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 0 ]
  [ "$output" = "||||" ]

  skill="$(generated_skill rig-review-diff)"
  grep -Fq 'bash -c "$LINT_COMMAND" 2>&1' "$skill"
}

@test "probe testing: playwright turns on the generated Playwright guidance" {
  printf 'testing: playwright\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 0 ]
  [ "$output" = "||playwright||" ]
  grep -Fq 'If `$TESTING` is `playwright`' "$REVIEW"

  printf 'testing: playwrightt\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 2 ]

  printf '# no settings\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 0 ]
  [ "$output" = "||||" ]

  skill="$(generated_skill rig-review-diff)"
  grep -Fq 'If `$TESTING` is `playwright`' "$skill"
}

@test "probe staging-url: a configured URL reaches the generated review report" {
  printf 'staging-url: https://staging.example.test\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 0 ]
  [ "$output" = "|||https://staging.example.test|" ]

  printf '# no settings\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 0 ]
  [ "$output" = "||||" ]
  grep -Fq '${STAGING_URL:-' "$REVIEW"

  skill="$(generated_skill rig-review-diff)"
  grep -Fq '${STAGING_URL:-' "$skill"
}

@test "probe prod-url: a configured URL reaches the generated review report" {
  printf 'prod-url: https://app.example.test\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 0 ]
  [ "$output" = "||||https://app.example.test" ]

  printf '# no settings\n' > "$CASE/CLAUDE.md"
  run_review_settings
  [ "$status" -eq 0 ]
  [ "$output" = "||||" ]
  grep -Fq '${PROD_URL:-' "$REVIEW"

  skill="$(generated_skill rig-review-diff)"
  grep -Fq '${PROD_URL:-' "$skill"
}

@test "probe rig-gaps-push-target: a configured target reaches the push guidance" {
  local block
  block="$(sed -n '/^# rig-gaps-push-target-read-start$/,/^# rig-gaps-push-target-read-end$/p' "$GAPS" \
    | sed '/^# rig-gaps-push-target-read/d')"

  printf 'rig-gaps-push-target: /tmp/rig/memory/RIG_GAPS.md\n' > "$CASE/CLAUDE.md"
  run bash -c "cd \"\$1\" && REPO=\"\$PWD\" && $block && printf '%s' \"\$PUSH_TARGET\"" _ "$CASE"
  [ "$status" -eq 0 ]
  [ "$output" = "/tmp/rig/memory/RIG_GAPS.md" ]

  printf '# no settings\n' > "$CASE/CLAUDE.md"
  run bash -c "cd \"\$1\" && REPO=\"\$PWD\" && $block && printf '%s' \"\$PUSH_TARGET\"" _ "$CASE"
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  skill="$(generated_skill rig-self-feedback)"
  grep -Fq 'rig-gaps-push-target-read-start' "$skill"
}

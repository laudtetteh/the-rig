#!/usr/bin/env bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

setup() {
  TEST_ROOT="$(mktemp -d)"
  REPO="$TEST_ROOT/repo"
  RIG_DIR="$REPO/.rig"
  mkdir -p "$REPO/.claude/hooks" "$RIG_DIR/memory/sessions" "$REPO/bin"
  cp "$REPO_ROOT/templates/project/.claude/hooks/prompt-submit.sh" "$REPO/.claude/hooks/prompt-submit.sh"
  cp "$REPO_ROOT/templates/project/bin/rig" "$REPO/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$REPO/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" "$REPO/bin/rig-session-resolve.py"
  chmod +x "$REPO/bin/rig"
  git -C "$REPO" init -q
  git -C "$REPO" config user.email test@example.com
  git -C "$REPO" config user.name Test
  touch "$RIG_DIR/memory/.permission-nudge-offered"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

run_prompt_submit() {
  local session_id="$1"
  local payload
  payload=$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"UserPromptSubmit","prompt":"hi","session_id":sys.argv[1]}))' "$session_id")
  (cd "$REPO" && printf '%s' "$payload" | RIG_AGENT=claude RIG_SESSION_PID=665665 RIG_HANDOFF_ELAPSED_SECONDS=1 bash .claude/hooks/prompt-submit.sh)
}

bind_session() {
  run env RIG_SESSION_PID=665665 bash -c 'cd "$1" && bin/rig session bind --agent claude --native-session-id "$2" --source startup --json' _ "$REPO" "$1"
  [ "$status" -eq 0 ]
  BOUND_FILE=$(OUTPUT="$output" python3 -c 'import json,os; print(json.loads(os.environ["OUTPUT"])["session_file"])')
}

@test "handoff detector suggests only and never runs wrap or post-merge" {
  bind_session old
  python3 -c 'import datetime,json,sys; p=sys.argv[1]; d=json.load(open(p)); d["created_at"]=(datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(hours=3)).isoformat(); json.dump(d,open(p,"w"))' "$BOUND_FILE"

  run run_prompt_submit old
  [ "$status" -eq 0 ]
  grep -Fq 'Rig handoff suggestion:' <<< "$output"
  grep -Fq 'Reply explicitly before I run /rig-handoff' <<< "$output"
  [ -f "$RIG_DIR/memory/.handoff-suggested" ]
  [ ! -f "$RIG_DIR/memory/.wrap-needed" ]
  [ ! -f "$RIG_DIR/memory/.post-merge-pending" ]
}

@test "handoff detector does not suggest below benchmark" {
  bind_session new
  python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["created_at"]="2999-01-01T00:00:00+00:00"; json.dump(d,open(p,"w"))' "$BOUND_FILE"

  run run_prompt_submit new
  [ "$status" -eq 0 ]
  run grep -F 'Rig handoff suggestion:' <<< "$output"
  [ "$status" -ne 0 ]
  [ ! -f "$RIG_DIR/memory/.handoff-suggested" ]
}

# ── Display-only handoff prompts (#717) ──────────────────────────────────────

handoff_surfaces() {
  printf '%s\n' \
    "$REPO_ROOT/templates/project/.claude/commands/rig-handoff.md" \
    "$REPO_ROOT/templates/project/.claude/commands/rig-session-end.md" \
    "$REPO_ROOT/templates/global/CLAUDE.md"
}

# Returned for a surface this helper does not know. It is not empty, so
# `grep -Fq` can never match it, and the caller rejects it explicitly: adding a
# fourth path to handoff_surfaces() fails the test until a phrase is defined,
# instead of silently grepping for "" and matching every file. (#732)
SNAPSHOT_POINTER_PHRASE_MISSING='__no snapshot pointer phrase defined__'

# Each surface's own wording for "point at the snapshot instead of restating it".
# These phrases are new with #717, so the check cannot pass on older text.
# Patterns are the full surface path, not `*/CLAUDE.md`: an unrelated CLAUDE.md
# elsewhere must not inherit templates/global/CLAUDE.md's phrase. (#732)
snapshot_pointer_phrase() {
  case "$1" in
    "$REPO_ROOT/templates/project/.claude/commands/rig-handoff.md")
      printf '%s' 'Do not restate the full snapshot' ;;
    "$REPO_ROOT/templates/project/.claude/commands/rig-session-end.md")
      printf '%s' 'instead of restating their contents' ;;
    "$REPO_ROOT/templates/global/CLAUDE.md")
      printf '%s' 'point the next agent at `CONTEXT_SNAPSHOT.md`' ;;
    *)
      printf '%s' "$SNAPSHOT_POINTER_PHRASE_MISSING" ;;
  esac
}

@test "handoff guidance: every shipped surface makes handoff prompts display-only" {
  local surface phrase checked=0
  while IFS= read -r surface; do
    [ -f "$surface" ] || { echo "missing surface: $surface"; return 1; }
    phrase="$(snapshot_pointer_phrase "$surface")"
    [ -n "$phrase" ] || { echo "empty snapshot pointer phrase: $surface"; return 1; }
    [ "$phrase" != "$SNAPSHOT_POINTER_PHRASE_MISSING" ] \
      || { echo "no snapshot pointer phrase defined for: $surface"; return 1; }
    grep -Fq 'display-only' "$surface" || { echo "missing display-only: $surface"; return 1; }
    grep -Fq '$RIG_DIR/memory/NEXT_SESSION_PROMPT.md' "$surface" || { echo "missing fixed path: $surface"; return 1; }
    case "$surface" in
      */rig-handoff.md) grep -Fq 'Never create dated copies' "$surface" || { echo "missing dated-file ban: $surface"; return 1; } ;;
      *) grep -Fq 'Never create a' "$surface" || { echo "missing dated-file ban: $surface"; return 1; } ;;
    esac
    grep -Fq "$phrase" "$surface" || { echo "missing snapshot pointer: $surface"; return 1; }
    checked=$((checked + 1))
  done < <(handoff_surfaces)
  # A loop over an unexpectedly empty list must not pass by iterating zero times.
  [ "$checked" -ge 3 ] || { echo "checked only $checked surface(s)"; return 1; }
}

@test "handoff guidance: saving a prompt requires an explicit user request" {
  local checked=0
  while IFS= read -r surface; do
    checked=$((checked + 1))
    case "$surface" in
      */rig-handoff.md) grep -Fq 'If the user explicitly asks to save the prompt' "$surface" ;;
      *) grep -Fq 'only when the user explicitly asks' "$surface" ;;
    esac \
      || { echo "missing explicit-request gate: $surface"; return 1; }
  done < <(handoff_surfaces)
  # An emptied handoff_surfaces() would otherwise pass this test vacuously.
  [ "$checked" -ge 3 ]
}

@test "handoff guidance: generated Codex skills carry the display-only rule" {
  out="$TEST_ROOT/codex-skills"
  python3 "$REPO_ROOT/installer/generate-codex-skills.py" --output "$out" --base-branch main \
    "$REPO_ROOT/templates/project/.claude/commands/rig-handoff.md" \
    "$REPO_ROOT/templates/project/.claude/commands/rig-session-end.md"
  for name in rig-handoff rig-session-end; do
    grep -Fq 'display-only' "$out/$name/references/command.md"
    grep -Fq '$RIG_DIR/memory/NEXT_SESSION_PROMPT.md' "$out/$name/references/command.md"
  done
}

# ── Session preferences in the handoff (#917) ────────────────────────────────

@test "handoff preferences: --preferences is documented as opt-in" {
  local command="$REPO_ROOT/templates/project/.claude/commands/rig-handoff.md"
  grep -Fq '/rig-handoff [--preferences]' "$command"
  grep -Fq '| `--preferences` | Show the session preferences and working style section in Step 5.' "$command"
  grep -Fq 'Without it, the section and its heading are omitted entirely.' "$command"
  grep -Fq '### Opt-in section — session preferences and working style' "$command"
  grep -Fq 'Show this section only when the user invoked the command with `--preferences`.' "$command"
  grep -Fq 'Without the flag, omit the section and its heading entirely: do not print `none observed`, a placeholder, or an empty heading.' "$command"
}

@test "handoff preferences: flag output keeps evidence and display-only rules" {
  local command="$REPO_ROOT/templates/project/.claude/commands/rig-handoff.md"
  grep -Fq '**Repeated instructions**' "$command"
  grep -Fq '**Corrections**' "$command"
  grep -Fq '**Stated preferences and working style**' "$command"
  grep -Fq 'never infer a preference from the agent' "$command"
  grep -Fq '`codified (<file or rule path>)`' "$command"
  grep -Fq '`propose codification (offer /rig-learn with target <path>)`' "$command"
  grep -Fq '`session-scoped (not durable)`' "$command"
  grep -Fq 'print `none observed` inside the section' "$command"
  grep -Fq 'The section appears only with `--preferences`.' "$command"
  grep -Fq 'it never edits `PROJECT_CONVENTIONS.md`, a skill, a rule, or any other file' "$command"
  # The section offers /rig-learn but never instructs a direct write.
  run grep -nE 'append to `\$RIG_DIR/memory/PROJECT_CONVENTIONS.md`|write the preference to' "$command"
  [ "$status" -ne 0 ]
}

@test "handoff preferences: seeds classify codified, uncodified, and session-scoped" {
  local command="$REPO_ROOT/templates/project/.claude/commands/rig-handoff.md"
  run grep -F 'Repeated instruction (2×): "run the focused test file, not the full suite" — codified (`$RIG_DIR/rules/verification.md`)' "$command"
  [ "$status" -eq 0 ]
  run grep -F 'Correction: "fail closed instead of adding a fallback" — propose codification (offer /rig-learn with target `$RIG_DIR/rules/coding-standards.md`)' "$command"
  [ "$status" -eq 0 ]
  run grep -F '"Use the hotfix branch for this release" — session-scoped (not durable)' "$command"
  [ "$status" -eq 0 ]
  # A one-off must never be labelled a preference in the seed.
  run grep -F '"Use the hotfix branch for this release" — codified' "$command"
  [ "$status" -ne 0 ]
}

@test "handoff preferences: the five close-out steps keep their order" {
  python3 - "$REPO_ROOT/templates/project/.claude/commands/rig-handoff.md" <<'PY'
import pathlib
import re
import sys

text = pathlib.Path(sys.argv[1]).read_text()
steps = [int(n) for n in re.findall(r"(?m)^## Step (\d+) —", text)]
if steps != [1, 2, 3, 4, 5]:
    raise SystemExit(f"expected handoff steps [1, 2, 3, 4, 5], got {steps}")
PY
}

@test "handoff preferences: Codex and OpenCode copies carry the opt-in flag semantics" {
  local command="$REPO_ROOT/templates/project/.claude/commands/rig-handoff.md"
  local gen_codex="$TEST_ROOT/gen-codex"
  local gen_oc_cmd="$TEST_ROOT/gen-oc-command"
  local gen_oc_skill="$TEST_ROOT/gen-oc-skill"
  python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$gen_codex" --base-branch main \
    --skills-source "$REPO_ROOT/templates/project/.claude/skills" "$command"
  python3 "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$gen_oc_cmd" --base-branch main "$command"
  python3 "$REPO_ROOT/installer/generate-opencode-skills.py" \
    --output "$gen_oc_skill" --base-branch main "$command"

  local rendered
  for rendered in \
    "$gen_codex/rig-handoff/references/command.md" \
    "$gen_oc_cmd/rig-handoff.md" \
    "$gen_oc_skill/rig-handoff/SKILL.md"; do
    [ -f "$rendered" ]
    grep -Fq 'Without the flag, omit the section and its heading entirely' "$rendered"
    grep -Fq 'Session preferences and working style' "$rendered"
    grep -Fq 'none observed' "$rendered"
    grep -Fq '`session-scoped (not durable)`' "$rendered"
    grep -Fq 'propose codification' "$rendered"
  done
  grep -Fq '$rig-handoff [--preferences]' "$gen_codex/rig-handoff/references/command.md"
  grep -Fq '/rig-handoff [--preferences]' "$gen_oc_cmd/rig-handoff.md"
  grep -Fq '/rig-handoff [--preferences]' "$gen_oc_skill/rig-handoff/SKILL.md"
  grep -Fq '$rig-learn' "$gen_codex/rig-handoff/references/command.md"
}

@test "handoff guidance: no shipped template tells agents to write a dated handoff file" {
  run grep -rEn -i \
    'next-session-prompt-[0-9]|handoff-prompt-[0-9]|(handoff|next-session)[^`]*\$\(date|(handoff|next-session)[^`]*YYYY-MM-DD' \
    "$REPO_ROOT/templates"
  [ "$status" -ne 0 ]
}

@test "handoff guidance: the saved handoff prompt file is gitignored like the snapshot" {
  repo="$TEST_ROOT/ignore-check"
  mkdir -p "$repo/.rig/memory"
  git -C "$repo" init -q
  cp "$REPO_ROOT/templates/project/.rig/memory/.gitignore" "$repo/.rig/memory/.gitignore"
  touch "$repo/.rig/memory/NEXT_SESSION_PROMPT.md" "$repo/.rig/memory/CONTEXT_SNAPSHOT.md"
  git -C "$repo" check-ignore -q .rig/memory/NEXT_SESSION_PROMPT.md
  git -C "$repo" check-ignore -q .rig/memory/CONTEXT_SNAPSHOT.md
}

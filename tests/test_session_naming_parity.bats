#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
}

teardown() { rm -rf "$TEST_ROOT"; }

run_install() {
  local strategy="${1:-merge}"
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only \
    --project-agent "${2:-both}" --target "$TEST_PROJECT" --tracking repo \
    --strategy "$strategy"
}

@test "fresh install gives Claude and generated Codex one session-local contract" {
  run_install merge all
  [ "$status" -eq 0 ]

  contract="$TEST_PROJECT/.rig/rules/session-naming.md"
  claude="$TEST_PROJECT/.claude/commands/rig-session-name.md"
  codex="$TEST_PROJECT/.agents/skills/rig-session-name/references/command.md"
  [ -f "$contract" ]
  [ -f "$claude" ]
  [ -f "$codex" ]
  run python3 - "$REPO_ROOT" "$claude" "$codex" <<'PY'
import importlib.util
import pathlib
import sys

root, claude, codex = map(pathlib.Path, sys.argv[1:])
spec = importlib.util.spec_from_file_location(
    "generate_codex_skills", root / "installer/generate-codex-skills.py"
)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
commands = {path.stem for path in claude.parent.glob("*.md")}
assert module.rewrite_invocations(claude.read_text(), commands) == codex.read_text()
PY
  [ "$status" -eq 0 ]

  for surface in "$claude" "$codex" \
    "$TEST_PROJECT/.claude/commands/rig-wrap.md" \
    "$TEST_PROJECT/.agents/skills/rig-wrap/references/command.md" \
    "$TEST_PROJECT/.claude/commands/rig-post-merge.md" \
    "$TEST_PROJECT/.agents/skills/rig-post-merge/references/command.md" \
    "$TEST_PROJECT/.opencode/commands/rig-session-name.md" \
    "$TEST_PROJECT/.opencode/commands/rig-wrap.md" \
    "$TEST_PROJECT/.opencode/commands/rig-post-merge.md"; do
    grep -Fq '$RIG_DIR/rules/session-naming.md' "$surface"
    grep -Fq 'session-name suggest --json' "$surface"
    grep -Fq 'Session naming stopped:' "$surface"
  done
  [ -f "$TEST_PROJECT/bin/rig-session-name.py" ]
  grep -Fq 'All naming entry points' "$contract"

  grep -Fq 'Codex `$rig-wrap` skill' "$TEST_PROJECT/.agents/skills/rig-wrap/references/command.md"
  grep -Fq 'Session: unresolved — no final session-file write performed' "$TEST_PROJECT/.agents/skills/rig-wrap/references/command.md"
  grep -Fq 'Codex `$rig-post-merge` skill' "$TEST_PROJECT/.agents/skills/rig-post-merge/references/command.md"
  grep -Fq 'Post-merge report — skipped' "$TEST_PROJECT/.agents/skills/rig-post-merge/references/command.md"
  for surface in "$TEST_PROJECT/.claude/commands/rig-post-merge.md" \
    "$TEST_PROJECT/.agents/skills/rig-post-merge/references/command.md"; do
    grep -Fq '## Exact merge acknowledgement' "$surface"
    grep -Fq 'POST_MERGE_ACK_SHA' "$surface"
    grep -Fq 'tracked-housekeeping gate' "$surface"
    if grep -Fq 'PENDING_MERGE_SHA=$(sed' "$surface"; then return 1; fi
  done
}

@test "adversarial cross-session evidence admits only current conversation and UUID" {
  run_install merge
  [ "$status" -eq 0 ]

  rig_dir="$TEST_PROJECT/.rig"
  mkdir -p "$rig_dir/memory/sessions/done"
  cat > "$rig_dir/memory/CONTEXT_SNAPSHOT.md" <<'EOF'
# Stale snapshot
**Session name:** feat unrelated snapshot #111
EOF
  cat > "$rig_dir/memory/PROGRESS.md" <<'EOF'
# Progress
## 2026-07-31 — test current naming parity #392 <!-- sid:current-uuid -->
## 2026-07-30 — feat unrelated UUID work #222 <!-- sid:other-uuid -->
<!-- session-end 2026-07-30 10:00 -->
## 2026-07-29 — fix legacy marker work #333
EOF
  printf '%s\n' '{"anchor":"other-uuid","final_name":"feat unrelated session #444"}' \
    > "$rig_dir/memory/sessions/done/session-other.json"

  run bash -c 'grep "^## .*<!-- sid:${1} -->" "$2/memory/PROGRESS.md"' \
    _ current-uuid "$rig_dir"
  [ "$status" -eq 0 ]
  [[ "$output" == *'test current naming parity #392'* ]] || return 1
  [[ "$output" != *'unrelated'* ]] || return 1
  [[ "$output" != *'#222'* ]] || return 1
  [[ "$output" != *'#333'* ]] || return 1
  [[ "$output" != *'#444'* ]] || return 1

  contract="$rig_dir/rules/session-naming.md"
  grep -Fq 'kind=continuation' "$contract"
}

@test "raw launch instructions reject unrelated prior-session fallback" {
  run_install merge
  [ "$status" -eq 0 ]

  for surface in \
    "$TEST_PROJECT/.claude/commands/rig-session-name.md" \
    "$TEST_PROJECT/.agents/skills/rig-session-name/references/command.md" \
    "$TEST_PROJECT/.claude/commands/rig-wrap.md" \
    "$TEST_PROJECT/.claude/commands/rig-post-merge.md"; do
    grep -Fq 'session-name suggest --json' "$surface"
    grep -Fq 'Session naming stopped:' "$surface"
    if grep -Fq 'Fallback — session-end marker boundary' "$surface"; then return 1; fi
    if grep -Fq 'legacy CONTEXT_SNAPSHOT' "$surface"; then return 1; fi
  done
  grep -Fq 'For an unresolved launch, use only' \
    "$TEST_PROJECT/.claude/commands/rig-wrap.md"
  grep -Fq 'evidence is incomplete or ambiguous' \
    "$TEST_PROJECT/.claude/commands/rig-wrap.md"
  grep -Fq 'evidence is ambiguous or incomplete' \
    "$TEST_PROJECT/.claude/commands/rig-post-merge.md"
  for surface in \
    "$TEST_PROJECT/.claude/commands/rig-session-name.md" \
    "$TEST_PROJECT/.claude/commands/rig-wrap.md" \
    "$TEST_PROJECT/.claude/commands/rig-post-merge.md"; do
    grep -Fiq 'conversation-only' "$surface"
    grep -Fiq 'do not' "$surface"
  done
  grep -Fq '[[ -n "$NAMING_ANCHOR" ]] || exit 1' \
    "$TEST_PROJECT/.claude/commands/rig-session-name.md"
  grep -Fq 'if [[ -z "$SESSION_UUID" ]]' \
    "$TEST_PROJECT/.claude/commands/rig-wrap.md"
  grep -Fq 'if [[ -z "${POST_MERGE_SESSION_ANCHOR:-}" || "$NAMING_ANCHOR" != "$POST_MERGE_SESSION_ANCHOR" ]]' \
    "$TEST_PROJECT/.claude/commands/rig-post-merge.md"
}

@test "upgrade converges a customized generated session-name artifact" {
  run_install merge
  [ "$status" -eq 0 ]
  codex="$TEST_PROJECT/.agents/skills/rig-session-name/references/command.md"
  printf '\nlegacy customized session naming\n' >> "$codex"

  run_install upgrade
  [ "$status" -eq 0 ]
  grep -Fq 'legacy customized session naming' "$codex"
  # Issue #920: the customization is applied with the merge, not skipped.
  [[ "$output" == *'Converged: .agents/skills/rig-session-name/references/command.md'* ]] || return 1
}


@test "shared generator accumulates complete evidence across compaction and continuation" {
  run_install merge
  [ "$status" -eq 0 ]

  rig_dir="$TEST_ROOT/rig"
  sessions="$rig_dir/memory/sessions"
  mkdir -p "$sessions/done"
  active="$sessions/session-current.json"
  parent="$sessions/done/session-parent.json"
  cat > "$parent" <<'JSON'
{"schema_version":1,"anchor":"parent-uuid","project":{"identity":"project-key"},"lifecycle":{"state":"complete"},"naming_evidence":{"schema_version":1,"milestone":"v1.36.0","units":[{"id":"issue-201","type":"fix","area":"upgrade","summary":"preserve backups","refs":["#201"]}]}}
JSON
  cat > "$active" <<'JSON'
{"schema_version":1,"anchor":"current-uuid","project":{"identity":"project-key"},"lineage":{"kind":"continuation","parent_anchor":"parent-uuid"},"lifecycle":{"state":"active"},"revision":1}
JSON
  resolver="$TEST_ROOT/resolve-rig"
  cat > "$resolver" <<EOF
#!/usr/bin/env bash
cat <<'IDENTITY'
{"ok":true,"confidence":"exact","state":"active","anchor":"current-uuid","session_file":"$active"}
IDENTITY
EOF
  chmod +x "$resolver"
  helper="$REPO_ROOT/templates/project/bin/rig-session-name.py"
  before_compaction='{"schema_version":1,"complete":true,"milestone":"v1.36.0","units":[{"id":"issue-202","type":"docs","area":"runbook","summary":"document upgrade path","refs":["#202"]}]}'
  run bash -c 'printf "%s\\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    "$before_compaction" "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"work_unit_count":2'* ]]
  grep -Fq 'issue-202' "$active"

  # After compaction, submit only newly recovered conversation evidence. The
  # active record carries earlier work; its validated parent carries issue #201.
  payload=$(python3 - <<'PAYLOAD'
import json
units = [{"id": f"issue-{n}", "type": "docs", "area": "runbook",
          "summary": "document upgrade path", "refs": [f"#{n}"]}
         for n in range(203, 218)]
print(json.dumps({"schema_version": 1, "complete": True,
                  "milestone": "v1.36.0", "units": units}))
PAYLOAD
  )
  run bash -c 'printf "%s\\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    "$payload" "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"work_unit_count":17'* ]]
  [[ "$output" == *'17 issues'* ]]
  [[ "$output" == *'docs/16 fix/1'* ]]
  [[ "$output" == *'milestone: v1.36.0'* ]]
  [[ "$output" == *'#201–#217'* ]]
  grep -Fq 'issue-201' "$active"
  grep -Fq 'issue-202' "$active"

  run bash -c 'printf "%s\\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":false,"units":[]}' "$rig_dir" "$resolver" "$helper"
  [ "$status" -ne 0 ]
  [[ "$output" == *'"reason":"incomplete_evidence"'* ]]
}


@test "shared generator accepts custom tracker references and reference-free units" {
  run_install merge
  [ "$status" -eq 0 ]

  rig_dir="$TEST_ROOT/rig-custom"
  sessions="$rig_dir/memory/sessions"
  mkdir -p "$sessions"
  active="$sessions/session-current.json"
  cat > "$active" <<'JSON'
{"schema_version":1,"anchor":"custom-uuid","project":{"identity":"project-key"},"lifecycle":{"state":"active"},"revision":1}
JSON
  resolver="$TEST_ROOT/resolve-custom-rig"
  cat > "$resolver" <<EOF
#!/usr/bin/env bash
cat <<'IDENTITY'
{"ok":true,"confidence":"exact","state":"active","anchor":"custom-uuid","session_file":"$active"}
IDENTITY
EOF
  chmod +x "$resolver"
  helper="$REPO_ROOT/templates/project/bin/rig-session-name.py"
  run bash -c 'printf "%s\\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":true,"units":[{"id":"trello-card","type":"fix","area":"upgrade","summary":"keep custom references","refs":["trello:a1B2c3","custom:Work.42","PR 12"]}]}' \
    "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'trello:a1B2c3'* ]]
  [[ "$output" == *'custom:Work.42'* ]]
  [[ "$output" == *'PR 12'* ]]

  run bash -c 'printf "%s\\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":true,"units":[{"id":"untracked-task","type":"chore","area":"housekeeping","summary":"record no tracker reference","refs":[]}]}' \
    "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'chore record no tracker reference'* ]]

  unresolved_payload=$(python3 - <<'PAYLOAD'
import json
units = [{"id": f"task-{n}", "type": "docs", "area": "naming",
          "summary": "suggest without resolver", "refs": []}
         for n in range(1, 17)]
print(json.dumps({"schema_version": 1, "complete": True, "units": units}))
PAYLOAD
  )
  run bash -c 'printf "%s\\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    "$unresolved_payload" "$rig_dir" "$TEST_ROOT/missing-rig" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"persisted":false'* ]]
  [[ "$output" == *'"name":"16 work units · docs/16"'* ]]
  [[ "$output" != *'docs/16 · "'* ]]
}

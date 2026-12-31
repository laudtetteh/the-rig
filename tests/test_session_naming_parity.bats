#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  # Preflight requires each selected provider's CLI on PATH. Hosted CI has none
  # of them installed, so stub all three the way test_agent_target_install does.
  FAKE_BIN="$TEST_ROOT/bin"
  mkdir -p "$FAKE_BIN"
  for provider in claude codex; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE_BIN/$provider"
    chmod +x "$FAKE_BIN/$provider"
  done
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.2\\n"\n' > "$FAKE_BIN/opencode"
  chmod +x "$FAKE_BIN/opencode"
}

teardown() { rm -rf "$TEST_ROOT"; }

@test "malformed session evidence returns JSON instead of a traceback" {
  helper="$REPO_ROOT/templates/project/bin/rig-session-name.py"
  for test_case in \
    'invalid_input|{"schema_version":true,"complete":true,"units":[{"id":"a","type":"fix","area":"fix","summary":"edge","refs":[]}]}' \
    'invalid_unit|{"schema_version":1,"complete":true,"units":[{"id":"a","type":[],"area":"fix","summary":"edge","refs":[]}]}' \
    'invalid_unit|{"schema_version":1,"complete":true,"units":[{"id":"a","type":{},"area":"fix","summary":"edge","refs":[]}]}' \
    'invalid_unit|{"schema_version":1,"complete":true,"units":[{"id":"a","type":"fix","area":[],"summary":"edge","refs":[]}]}' \
    'invalid_unit|{"schema_version":1,"complete":true,"units":[{"id":"\ud800","type":"fix","area":"fix","summary":"edge","refs":[]}]}' \
    'invalid_unit|{"schema_version":1,"complete":true,"units":[{"id":"a","type":"fix","area":"fix","summary":"\ud800","refs":[]}]}' \
    'invalid_input|{"schema_version":1,"complete":true,"milestone":"\ud800","units":[{"id":"a","type":"fix","area":"fix","summary":"edge","refs":[]}]}' \
    'invalid_input|{"schema_version":1,"complete":true,"units":"x"}' \
    'invalid_input|{"schema_version":1,"complete":true,"milestone":"\r","units":[{"id":"a","type":"fix","area":"fix","summary":"edge","refs":[]}]}'; do
    IFS='|' read -r expected_reason payload <<< "$test_case"
    run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN=/bin/false python3 "$3" --json' _ \
      "$payload" "$TEST_ROOT/rig" "$helper"
    [ "$status" -eq 64 ]
    [[ "$output" == *'"ok":false'* ]] || return 1
    [[ "$output" == *'"reason":"'"$expected_reason"'"'* ]] || return 1
    [[ "$output" != *"Traceback"* ]] || return 1
  done
}

@test "malformed active session record is rejected without a traceback" {
  rig_dir="$TEST_ROOT/rig"
  sessions="$rig_dir/memory/sessions"
  record="$sessions/session-anchor.json"
  resolver="$TEST_ROOT/rig-resolver"
  mkdir -p "$sessions"
  cat > "$record" <<'JSON'
{"schema_version":1,"anchor":"anchor","lifecycle":{"state":"active"},"lineage":[],"revision":0}
JSON
  cat > "$resolver" <<EOF
#!/bin/sh
printf '%s\\n' '{"ok":true,"confidence":"exact","state":"active","session_file":"$record","anchor":"anchor"}'
EOF
  chmod +x "$resolver"
  run bash -c 'printf "%s\\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":true,"units":[{"id":"a","type":"fix","area":"fix","summary":"edge","refs":[]}]}' \
    "$rig_dir" "$resolver" "$REPO_ROOT/templates/project/bin/rig-session-name.py"
  [ "$status" -eq 4 ]
  [[ "$output" == *'"reason":"invalid_session_record"'* ]] || return 1
  [[ "$output" != *"Traceback"* ]] || return 1
}

@test "deeply nested continuation candidate is ignored without a traceback" {
  rig_dir="$TEST_ROOT/rig"
  sessions="$rig_dir/memory/sessions"
  record="$sessions/session-anchor.json"
  resolver="$TEST_ROOT/rig-resolver"
  mkdir -p "$sessions"
  cat > "$record" <<'JSON'
{"schema_version":1,"anchor":"anchor","lifecycle":{"state":"active"},"lineage":{"kind":"continuation","parent_anchor":"parent"},"project":{"identity":"project"},"revision":0}
JSON
  python3 - "$sessions/session-parent.json" <<'PY'
import sys
from pathlib import Path
Path(sys.argv[1]).write_text("[" * 1200 + "0" + "]" * 1200, encoding="utf-8")
PY
  cat > "$resolver" <<EOF
#!/bin/sh
printf '%s\n' '{"ok":true,"confidence":"exact","state":"active","session_file":"$record","anchor":"anchor"}'
EOF
  chmod +x "$resolver"
  run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":true,"units":[{"id":"a","type":"fix","area":"fix","summary":"edge","refs":[]}]}' \
    "$rig_dir" "$resolver" "$REPO_ROOT/templates/project/bin/rig-session-name.py"
  [ "$status" -eq 4 ]
  [[ "$output" == *'"reason":"incomplete_continuation_evidence"'* ]] || return 1
  [[ "$output" != *"Traceback"* ]] || return 1
}

@test "unsupported persisted naming evidence schema is rejected" {
  rig_dir="$TEST_ROOT/rig"
  sessions="$rig_dir/memory/sessions"
  record="$sessions/session-anchor.json"
  resolver="$TEST_ROOT/rig-resolver"
  mkdir -p "$sessions"
  cat > "$record" <<'JSON'
{"schema_version":1,"anchor":"anchor","lifecycle":{"state":"active"},"naming_evidence":{"schema_version":true,"milestone":"","units":[]},"revision":0}
JSON
  cat > "$resolver" <<EOF
#!/bin/sh
printf '%s\n' '{"ok":true,"confidence":"exact","state":"active","session_file":"$record","anchor":"anchor"}'
EOF
  chmod +x "$resolver"
  run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":true,"units":[{"id":"a","type":"fix","area":"fix","summary":"edge","refs":[]}]}' \
    "$rig_dir" "$resolver" "$REPO_ROOT/templates/project/bin/rig-session-name.py"
  [ "$status" -eq 4 ]
  [[ "$output" == *'"reason":"invalid_session_record"'* ]] || return 1
  [[ "$output" != *"Traceback"* ]] || return 1
}

run_install() {
  local strategy="${1:-merge}"
  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:$PATH" bash "$INSTALLER" --project-only \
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
    "$TEST_PROJECT/.claude/commands/rig-session-end.md" \
    "$TEST_PROJECT/.agents/skills/rig-session-end/references/command.md" \
    "$TEST_PROJECT/.claude/commands/rig-post-merge.md" \
    "$TEST_PROJECT/.agents/skills/rig-post-merge/references/command.md" \
    "$TEST_PROJECT/.opencode/commands/rig-session-name.md" \
    "$TEST_PROJECT/.opencode/commands/rig-session-end.md" \
    "$TEST_PROJECT/.opencode/commands/rig-post-merge.md"; do
    grep -Fq '$RIG_DIR/rules/session-naming.md' "$surface"
    grep -Fq 'session-name suggest --json' "$surface"
    grep -Fq 'Session naming stopped:' "$surface"
  done
  [ -f "$TEST_PROJECT/bin/rig-session-name.py" ]
  grep -Fq 'All naming entry points' "$contract"

  grep -Fq 'Codex `$rig-session-end` skill' "$TEST_PROJECT/.agents/skills/rig-session-end/references/command.md"
  grep -Fq 'Session: unresolved — no final session-file write performed' "$TEST_PROJECT/.agents/skills/rig-session-end/references/command.md"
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
    "$TEST_PROJECT/.claude/commands/rig-session-end.md" \
    "$TEST_PROJECT/.claude/commands/rig-post-merge.md"; do
    grep -Fq 'session-name suggest --json' "$surface"
    grep -Fq 'Session naming stopped:' "$surface"
    if grep -Fq 'Fallback — session-end marker boundary' "$surface"; then return 1; fi
    if grep -Fq 'legacy CONTEXT_SNAPSHOT' "$surface"; then return 1; fi
  done
  grep -Fq 'For an unresolved launch, use only' \
    "$TEST_PROJECT/.claude/commands/rig-session-end.md"
  grep -Fq 'evidence is incomplete or ambiguous' \
    "$TEST_PROJECT/.claude/commands/rig-session-end.md"
  grep -Fq 'evidence is ambiguous or incomplete' \
    "$TEST_PROJECT/.claude/commands/rig-post-merge.md"
  for surface in \
    "$TEST_PROJECT/.claude/commands/rig-session-name.md" \
    "$TEST_PROJECT/.claude/commands/rig-session-end.md" \
    "$TEST_PROJECT/.claude/commands/rig-post-merge.md"; do
    grep -Fiq 'conversation-only' "$surface"
    grep -Fiq 'do not' "$surface"
  done
  grep -Fq '[[ -n "$NAMING_ANCHOR" && "$SESSION_UUID" == "$NAMING_ANCHOR" ]] || exit 1' \
    "$TEST_PROJECT/.claude/commands/rig-session-name.md"
  grep -Fq 'if [[ -z "$SESSION_UUID" ]]' \
    "$TEST_PROJECT/.claude/commands/rig-session-end.md"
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
  cp "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" "$TEST_ROOT/rig-session-resolve.py"
  cat > "$parent" <<'JSON'
{"schema_version":1,"anchor":"parent-uuid","agent":"codex","native":{"session_id":"parent-native-id"},"project":{"identity":"project-key"},"lifecycle":{"state":"complete"},"naming_evidence":{"schema_version":1,"milestone":"v1.36.0","units":[{"id":"issue-201","type":"fix","area":"upgrade","summary":"preserve backups","refs":["#201"]}]}}
JSON
  cat > "$active" <<'JSON'
{"schema_version":1,"anchor":"current-uuid","agent":"codex","native":{"session_id":"current-native-id"},"project":{"identity":"project-key"},"lineage":{"kind":"continuation","parent_anchor":"parent-uuid","parent_native_session_id":"parent-native-id"},"lifecycle":{"state":"active"},"revision":1}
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
  [[ "$output" == *'"work_unit_count":2'* ]] || return 1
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
  [[ "$output" == *'"work_unit_count":17'* ]] || return 1
  [[ "$output" == *'17 issues'* ]] || return 1
  [[ "$output" == *'docs/16 fix/1'* ]] || return 1
  [[ "$output" == *'milestone: v1.36.0'* ]] || return 1
  [[ "$output" == *'#201–#217'* ]] || return 1
  grep -Fq 'issue-201' "$active"
  grep -Fq 'issue-202' "$active"

  run bash -c 'printf "%s\\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":false,"units":[]}' "$rig_dir" "$resolver" "$helper"
  [ "$status" -ne 0 ]
  [[ "$output" == *'"reason":"incomplete_evidence"'* ]] || return 1
}


@test "shared generator accepts every resolver-valid ended continuation ancestor without rewriting parents" {
  helper="$REPO_ROOT/templates/project/bin/rig-session-name.py"
  cp "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" "$TEST_ROOT/rig-session-resolve.py"
  for state in complete inactive ended_no_wrap orphaned; do
    rig_dir="$TEST_ROOT/rig-$state"
    sessions="$rig_dir/memory/sessions"
    mkdir -p "$sessions/done"
    parent_dir="$sessions"
    if [ "$state" = complete ]; then parent_dir="$sessions/done"; fi
    parent="$parent_dir/session-parent.json"
    active="$sessions/session-current.json"
    cat > "$parent" <<JSON
{"schema_version":1,"anchor":"parent-uuid","agent":"codex","native":{"session_id":"parent-native-id"},"project":{"identity":"project-key"},"lifecycle":{"state":"$state"},"naming_evidence":{"schema_version":1,"milestone":"v1.41.0","units":[{"id":"issue-1165","type":"fix","area":"session","summary":"parent work","refs":["#1165"]}]}}
JSON
    cat > "$active" <<'JSON'
{"schema_version":1,"anchor":"current-uuid","agent":"codex","native":{"session_id":"current-native-id"},"project":{"identity":"project-key"},"lineage":{"kind":"continuation","parent_anchor":"parent-uuid","parent_native_session_id":"parent-native-id"},"lifecycle":{"state":"active"},"revision":1}
JSON
    resolver="$TEST_ROOT/resolve-$state"
    cat > "$resolver" <<EOF
#!/usr/bin/env bash
cat <<'IDENTITY'
{"ok":true,"confidence":"exact","state":"active","anchor":"current-uuid","session_file":"$active"}
IDENTITY
EOF
    chmod +x "$resolver"
    parent_before=$(cksum "$parent")
    run bash -c 'printf "%s\\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
      '{"schema_version":1,"complete":true,"units":[{"id":"issue-1166","type":"fix","area":"session","summary":"accept ancestor","refs":["#1166"]}]}' \
      "$rig_dir" "$resolver" "$helper"
    [ "$status" -eq 0 ]
    [[ "$output" == *'"persisted":true'* ]] || return 1
    [[ "$output" == *'"milestone":"v1.41.0"'* ]] || return 1
    [[ "$output" == *'"work_unit_count":2'* ]] || return 1
    [ "$(cksum "$parent")" = "$parent_before" ]
    STATE="$state" PARENT="$parent" ACTIVE="$active" python3 - <<'PY'
import json, os
parent = json.load(open(os.environ["PARENT"]))
assert parent["lifecycle"]["state"] == os.environ["STATE"]
active = json.load(open(os.environ["ACTIVE"]))
assert active["revision"] == 2
assert active["lineage"]["parent_anchor"] == "parent-uuid"
assert sorted(unit["id"] for unit in active["naming_evidence"]["units"]) == ["issue-1165", "issue-1166"]
PY
  done
}

@test "shared generator refuses invalid ambiguous cyclic cross-project and malformed continuation ancestry without mutation" {
  helper="$REPO_ROOT/templates/project/bin/rig-session-name.py"
  cp "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" "$TEST_ROOT/rig-session-resolve.py"
  for case_id in active_parent missing_state unknown_state malformed_lifecycle ambiguous_parent cycle cross_project missing_parent agent_mismatch missing_parent_native mismatched_parent_native missing_child_native second_active_child; do
    rig_dir="$TEST_ROOT/refuse-$case_id"
    CASE_ID="$case_id" RIG_DIR_CASE="$rig_dir" python3 - <<'PY'
import json, os, pathlib
rig_dir = pathlib.Path(os.environ["RIG_DIR_CASE"])
sessions = rig_dir / "memory" / "sessions"
(sessions / "done").mkdir(parents=True, exist_ok=True)
case = os.environ["CASE_ID"]
parent = {"schema_version": 1, "anchor": "parent-uuid", "agent": "codex",
          "native": {"session_id": "parent-native-id"}, "project": {"identity": "project-key"},
          "lifecycle": {"state": "inactive"},
          "naming_evidence": {"schema_version": 1, "milestone": "v1.41.0",
                              "units": [{"id": "issue-1165", "type": "fix", "area": "session",
                                         "summary": "parent work", "refs": ["#1165"]}]}}
active = {"schema_version": 1, "anchor": "current-uuid", "agent": "codex",
          "native": {"session_id": "current-native-id"}, "project": {"identity": "project-key"},
          "lineage": {"kind": "continuation", "parent_anchor": "parent-uuid",
                      "parent_native_session_id": "parent-native-id"},
          "lifecycle": {"state": "active"}, "revision": 1}
parent_path = sessions / "session-parent.json"
if case == "active_parent":
    parent["lifecycle"]["state"] = "active"
elif case == "missing_state":
    parent["lifecycle"] = {}
elif case == "unknown_state":
    parent["lifecycle"]["state"] = "paused"
elif case == "malformed_lifecycle":
    parent["lifecycle"] = []
elif case == "ambiguous_parent":
    (sessions / "done" / "session-parent-copy.json").write_text(json.dumps(parent))
elif case == "cycle":
    parent["lifecycle"]["state"] = "orphaned"
    parent["lineage"] = {"kind": "continuation", "parent_anchor": "current-uuid",
                         "parent_native_session_id": "current-native-id"}
elif case == "cross_project":
    parent["project"]["identity"] = "other-project"
elif case == "agent_mismatch":
    active["agent"] = "claude"
elif case == "missing_parent_native":
    parent["native"] = {}
elif case == "mismatched_parent_native":
    active["lineage"]["parent_native_session_id"] = "other-native-id"
elif case == "missing_child_native":
    active["native"] = {}
elif case == "second_active_child":
    (sessions / "session-sibling.json").write_text(json.dumps({
        "schema_version": 1, "anchor": "sibling-uuid", "agent": "codex",
        "native": {"session_id": "sibling-native-id"}, "project": {"identity": "project-key"},
        "lineage": {"kind": "continuation", "parent_anchor": "parent-uuid",
                    "parent_native_session_id": "parent-native-id"},
        "lifecycle": {"state": "active"}, "revision": 1}))
if case != "missing_parent":
    parent_path.write_text(json.dumps(parent))
(sessions / "session-current.json").write_text(json.dumps(active))
PY
    resolver="$TEST_ROOT/resolve-refuse-$case_id"
    active="$rig_dir/memory/sessions/session-current.json"
    cat > "$resolver" <<EOF
#!/usr/bin/env bash
cat <<'IDENTITY'
{"ok":true,"confidence":"exact","state":"active","anchor":"current-uuid","session_file":"$active"}
IDENTITY
EOF
    chmod +x "$resolver"
    before=$(cd "$rig_dir/memory/sessions" && find . -type f -name '*.json' -print | sort | xargs cksum)
    run bash -c 'printf "%s\\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
      '{"schema_version":1,"complete":true,"units":[{"id":"issue-1166","type":"fix","area":"session","summary":"accept ancestor","refs":["#1166"]}]}' \
      "$rig_dir" "$resolver" "$helper"
    [ "$status" -eq 4 ]
    case "$case_id" in
      ambiguous_parent|missing_parent) expected=incomplete_continuation_evidence ;;
      cross_project) expected=cross_project ;;
      malformed_lifecycle) expected=invalid_session_record ;;
      *) expected=invalid_continuation_lineage ;;
    esac
    [[ "$output" == *'"reason":"'"$expected"'"'* ]] || return 1
    [[ "$output" != *"Traceback"* ]] || return 1
    after=$(cd "$rig_dir/memory/sessions" && find . -type f -name '*.json' -print | sort | xargs cksum)
    [ "$before" = "$after" ]
  done
}

@test "incremental capture persists early units and later naming aggregates without resubmission" {
  rig_dir="$TEST_ROOT/rig-capture"
  sessions="$rig_dir/memory/sessions"
  mkdir -p "$sessions"
  active="$sessions/session-current.json"
  cat > "$active" <<'JSON'
{"schema_version":1,"anchor":"capture-uuid","project":{"identity":"project-key"},"lifecycle":{"state":"active"},"revision":1}
JSON
  resolver="$TEST_ROOT/resolve-capture"
  cat > "$resolver" <<EOF
#!/usr/bin/env bash
cat <<'IDENTITY'
{"ok":true,"confidence":"exact","state":"active","anchor":"capture-uuid","session_file":"$active"}
IDENTITY
EOF
  chmod +x "$resolver"
  helper="$REPO_ROOT/templates/project/bin/rig-session-name.py"

  run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --capture --json' _ \
    '{"schema_version":1,"units":[{"id":"early-docker","type":"devops","area":"docker","summary":"dockerize local site","refs":["#501"]}]}' \
    "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"captured":true'* ]] || return 1
  [[ "$output" == *'"work_unit_count":1'* ]] || return 1
  grep -Fq 'early-docker' "$active"

  run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --capture --json' _ \
    '{"schema_version":1,"units":[{"id":"early-about","type":"feat","area":"about","summary":"add founder to about page","refs":["#502"]}]}' \
    "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"work_unit_count":2'* ]] || return 1

  # After compaction, submit only the new unit; the exact active record carries
  # the earlier captured units and the generated name covers the whole chain.
  run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":true,"units":[{"id":"late-feature","type":"fix","area":"site","summary":"fix local site feature","refs":["#503"]}]}' \
    "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"work_unit_count":3'* ]] || return 1
  [[ "$output" == *'dockerize local site'* ]] || return 1
  [[ "$output" == *'add founder to about page'* ]] || return 1
  [[ "$output" == *'fix local site feature'* ]] || return 1
  [[ "$output" == *'#501'* && "$output" == *'#502'* && "$output" == *'#503'* ]] || return 1

  # A naming request with no new units still returns the complete stored chain.
  run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":true,"units":[]}' "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"work_unit_count":3'* ]] || return 1
  [[ "$output" == *'dockerize local site'* ]] || return 1
  ACTIVE="$active" python3 - <<'PY'
import json, os
record = json.load(open(os.environ["ACTIVE"]))
units = record["naming_evidence"]["units"]
assert sorted(unit["id"] for unit in units) == ["early-about", "early-docker", "late-feature"]
assert record["revision"] == 5
PY

  # Invalid capture still fails closed and leaves the record untouched.
  before=$(cksum "$active")
  run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --capture --json' _ \
    '{"schema_version":1,"units":[{"id":"bad","type":"unknown","area":"site","summary":"bad type","refs":[]}]}' \
    "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 64 ]
  [ "$before" = "$(cksum "$active")" ]

  # Capture never writes without an exact active session.
  run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --capture --json' _ \
    '{"schema_version":1,"units":[{"id":"orphan","type":"fix","area":"site","summary":"orphan capture","refs":[]}]}' \
    "$rig_dir" /bin/false "$helper"
  [ "$status" -eq 3 ]
  [[ "$output" == *'"reason":"incomplete_evidence"'* ]] || return 1
  [ "$before" = "$(cksum "$active")" ]
}

@test "shared generator handles missing, inherited, and malformed parent evidence fail-closed" {
  helper="$REPO_ROOT/templates/project/bin/rig-session-name.py"
  cp "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" "$TEST_ROOT/rig-session-resolve.py"

  # Parent ended with no naming_evidence: child naming succeeds with its own
  # validated evidence without fabricating parent work or rewriting the parent.
  rig_dir="$TEST_ROOT/rig-missing-parent-evidence"
  sessions="$rig_dir/memory/sessions"
  mkdir -p "$sessions/done"
  parent="$sessions/done/session-parent.json"
  active="$sessions/session-current.json"
  cat > "$parent" <<'JSON'
{"schema_version":1,"anchor":"parent-uuid","agent":"codex","native":{"session_id":"parent-native-id"},"project":{"identity":"project-key"},"lifecycle":{"state":"complete"},"revision":1}
JSON
  cat > "$active" <<'JSON'
{"schema_version":1,"anchor":"current-uuid","agent":"codex","native":{"session_id":"current-native-id"},"project":{"identity":"project-key"},"lineage":{"kind":"continuation","parent_anchor":"parent-uuid","parent_native_session_id":"parent-native-id"},"lifecycle":{"state":"active"},"revision":1}
JSON
  resolver="$TEST_ROOT/resolve-missing-parent-evidence"
  cat > "$resolver" <<EOF
#!/usr/bin/env bash
cat <<'IDENTITY'
{"ok":true,"confidence":"exact","state":"active","anchor":"current-uuid","session_file":"$active"}
IDENTITY
EOF
  chmod +x "$resolver"
  parent_before=$(cksum "$parent")
  run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":true,"units":[{"id":"issue-1236","type":"fix","area":"session","summary":"complete naming chain","refs":["#1236"]}]}' \
    "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"work_unit_count":1'* ]] || return 1
  [ "$(cksum "$parent")" = "$parent_before" ]

  # Parent with malformed evidence fails closed before any write.
  cat > "$parent" <<'JSON'
{"schema_version":1,"anchor":"parent-uuid","agent":"codex","native":{"session_id":"parent-native-id"},"project":{"identity":"project-key"},"lifecycle":{"state":"complete"},"naming_evidence":{"schema_version":true,"milestone":"","units":[]},"revision":1}
JSON
  before=$(cksum "$active")
  parent_before=$(cksum "$parent")
  run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":true,"units":[{"id":"issue-1237","type":"fix","area":"session","summary":"must refuse","refs":["#1237"]}]}' \
    "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 4 ]
  [[ "$output" == *'"reason":"invalid_session_record"'* ]] || return 1
  [ "$before" = "$(cksum "$active")" ]
  [ "$(cksum "$parent")" = "$parent_before" ]

  # Valid parent evidence is inherited even when the current segment submits no
  # new units, and the parent record remains byte-identical.
  cat > "$parent" <<'JSON'
{"schema_version":1,"anchor":"parent-uuid","agent":"codex","native":{"session_id":"parent-native-id"},"project":{"identity":"project-key"},"lifecycle":{"state":"complete"},"naming_evidence":{"schema_version":1,"milestone":"v1.42.0","units":[{"id":"issue-1166","type":"fix","area":"session","summary":"parent captured work","refs":["#1166"]}]},"revision":1}
JSON
  parent_before=$(cksum "$parent")
  run bash -c 'printf "%s\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":true,"units":[]}' "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"work_unit_count":2'* ]] || return 1
  [[ "$output" == *'"milestone":"v1.42.0"'* ]] || return 1
  [[ "$output" == *'parent captured work'* ]] || return 1
  [[ "$output" == *'complete naming chain'* ]] || return 1
  [ "$(cksum "$parent")" = "$parent_before" ]
}

@test "all naming triggers document complete chain aggregation and ended-record correction" {
  run_install merge all
  [ "$status" -eq 0 ]
  for surface in .claude/commands/rig-session-name.md .agents/skills/rig-session-name/references/command.md \
    .claude/commands/rig-session-end.md .agents/skills/rig-session-end/references/command.md \
    .claude/commands/rig-post-merge.md .agents/skills/rig-post-merge/references/command.md \
    .opencode/commands/rig-session-name.md .opencode/commands/rig-session-end.md .opencode/commands/rig-post-merge.md; do
    grep -Fq 'validated `kind=continuation` parent' "$TEST_PROJECT/$surface"
    grep -Fiq 'captures units automatically' "$TEST_PROJECT/$surface"
    grep -Fq 'pre-compact' "$TEST_PROJECT/$surface"
    if grep -Fq 'name only work in this active record' "$TEST_PROJECT/$surface"; then return 1; fi
    if grep -Fq 'covers work since the parent wrap' "$TEST_PROJECT/$surface"; then return 1; fi
  done
  grep -Fq 'session-name suggest --capture --json' "$TEST_PROJECT/.claude/commands/rig-session-name.md"
  grep -Fq 'session-name suggest --capture' "$TEST_PROJECT/.rig/rules/session-naming.md"
  grep -Fq 'complete validated chain' "$TEST_PROJECT/.rig/rules/session-naming.md"
  grep -Fq 'Nothing captures units automatically' "$TEST_PROJECT/.rig/rules/session-naming.md"
  grep -Fq 'pre-compact checkpoint is not naming evidence' "$TEST_PROJECT/.rig/rules/session-naming.md"
  if grep -Fq 'never depends on agent memory' "$TEST_PROJECT/.claude/commands/rig-session-end.md"; then return 1; fi
  if grep -Fq 'is never lost' "$TEST_PROJECT/.claude/commands/rig-session-name.md"; then return 1; fi
  grep -Fq -- '--final --anchor <anchor>' "$TEST_PROJECT/.rig/rules/session-naming.md"
  grep -Fq 'complete validated parent chain plus current-segment work' \
    "$TEST_PROJECT/.claude/commands/rig-post-merge.md"
  workflow="$TEST_PROJECT/.rig/processes/POST_MERGE_WORKFLOW.md"
  grep -Fq '`kind=continuation` parent chain' "$workflow"
  grep -Fq 'session-name suggest --capture --json' "$workflow"
  grep -Fq 'pre-compact checkpoint' "$workflow"
  if grep -Fq 'Enumerate all completed work' "$workflow"; then return 1; fi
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
  [[ "$output" == *'trello:a1B2c3'* ]] || return 1
  [[ "$output" == *'custom:Work.42'* ]] || return 1
  [[ "$output" == *'PR 12'* ]] || return 1

  run bash -c 'printf "%s\\n" "$1" | env RIG_DIR="$2" RIG_BIN="$3" python3 "$4" --json' _ \
    '{"schema_version":1,"complete":true,"units":[{"id":"untracked-task","type":"chore","area":"housekeeping","summary":"record no tracker reference","refs":[]}]}' \
    "$rig_dir" "$resolver" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *'chore record no tracker reference'* ]] || return 1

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
  [[ "$output" == *'"persisted":false'* ]] || return 1
  [[ "$output" == *'"name":"16 work units · docs/16"'* ]] || return 1
  [[ "$output" != *'docs/16 · "'* ]] || return 1
}

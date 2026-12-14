#!/usr/bin/env bats
# rig apply --plan (#1107): deterministic execution of a saved rig plan.

setup() {
  export CASE_ROOT="$BATS_TEST_TMPDIR/project"
  export SOURCE="$BATS_TEST_TMPDIR/source"
  mkdir -p "$CASE_ROOT/bin" "$CASE_ROOT/.rig/memory" "$SOURCE/templates/project"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$CASE_ROOT/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_ROOT/bin/rig-path.py"
  chmod +x "$CASE_ROOT/bin/rig"
  cat > "$SOURCE/install.sh" <<'SH'
#!/usr/bin/env bash
case " $* " in
  *" --strategy agent-plan "*)
    [[ " $* " == *" --project-only "* ]] || exit 1
    [[ " $* " == *" --target "* ]] || exit 1
    cat "$RIG_TEST_PLAN_DOC"
    exit "${RIG_TEST_STATUS:-0}"
    ;;
  *" --strategy agent-upgrade "*)
    printf '%s\n' "$*" >> "$RIG_TEST_APPLY_LOG"
    [[ -z "${RIG_TEST_APPLY_FAIL:-}" ]] || { echo "installer failed" >&2; exit "$RIG_TEST_APPLY_FAIL"; }
    [[ -z "${RIG_TEST_MAX_ARGS:-}" ]] || printf '%s\n' "$#" >> "$RIG_TEST_MAX_ARGS_LOG"
    if [[ -n "${RIG_TEST_POST_PLAN_DOC:-}" && -f "$RIG_TEST_POST_PLAN_DOC" ]]; then
      cp "$RIG_TEST_POST_PLAN_DOC" "$RIG_TEST_PLAN_DOC"
    fi
    exit "${RIG_TEST_APPLY_STATUS:-0}"
    ;;
esac
exit 1
SH
  chmod +x "$SOURCE/install.sh"
  printf '1.36.0\n' > "$SOURCE/VERSION"
  export RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/plan.json"
  export RIG_TEST_POST_PLAN_DOC="$BATS_TEST_TMPDIR/post-plan.json"
  export RIG_TEST_APPLY_LOG="$BATS_TEST_TMPDIR/apply.log"
  cat > "$RIG_TEST_PLAN_DOC" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"c","action":"skip","classification":"user-owned-preserved","reason":"user-owned"},{"path":"a","action":"update","classification":"unmodified-since-install","reason":"incoming version"},{"path":"b","action":"none","classification":"up-to-date","reason":"unchanged"}]}
JSON
  cat > "$RIG_TEST_POST_PLAN_DOC" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"c","action":"skip","classification":"user-owned-preserved","reason":"user-owned"},{"path":"a","action":"none","classification":"up-to-date","reason":"unchanged"},{"path":"b","action":"none","classification":"up-to-date","reason":"unchanged"}]}
JSON
}

make_plan() {
  env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --json > "$BATS_TEST_TMPDIR/saved-plan.json"
  printf '%s\n' "$BATS_TEST_TMPDIR/saved-plan.json"
}

@test "rig apply --plan applies an authorized plan and verifies the post-state" {
  local plan; plan="$(make_plan)"
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 0 ]
  RIG_APPLY_JSON="$output" PLAN_FILE="$plan" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
plan = json.loads(open(os.environ['PLAN_FILE']).read())
assert result['ok'] is True and result['complete'] is True, result
assert result['command'] == 'apply', result
assert result['plan_hash'] == plan['preview_hash'], result
assert result['applied'] == [{'path': 'a', 'action': 'update'}], result
assert result['held'] == [{'path': 'c', 'classification': 'user-owned-preserved'}], result
assert result['unchanged'] == ['b'], result
PY
  # The installer was handed the authorized work with the deterministic
  # non-interactive conflict mode, never asking a question.
  grep -Fq -- "--strategy agent-upgrade --conflicts=ours" "$RIG_TEST_APPLY_LOG"
  grep -Fq -- "--project-only --target" "$RIG_TEST_APPLY_LOG"
  grep -Fq -- "$(cd "$CASE_ROOT" && pwd -P)" "$RIG_TEST_APPLY_LOG"
  [[ "$(cat "$RIG_TEST_APPLY_LOG")" != *"--conflicts=ask"* ]]
  [[ "$(cat "$RIG_TEST_APPLY_LOG")" != *"--conflicts=markers"* ]]
}

@test "rig plan --json emits the full rows its preview_hash covers" {
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --json
  [ "$status" -eq 0 ]
  RIG_PLAN_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_PLAN_JSON'])
assert [row['path'] for row in result['rows']] == ['a', 'b', 'c'], result
assert result['rows'][0] == {'path': 'a', 'action': 'update',
                             'classification': 'unmodified-since-install',
                             'reason': 'incoming version'}, result['rows'][0]
PY
}

@test "rig apply refuses a tampered plan without invoking the installer" {
  local plan; plan="$(make_plan)"
  python3 - "$plan" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1]); doc = json.loads(path.read_text())
doc['rows'][1]['action'] = 'update'
doc['rows'][1]['classification'] = 'unmodified-since-install'
doc['actions'] = [row for row in doc['rows'] if row['action'] not in ('none', 'skip')]
path.write_text(json.dumps(doc))
PY
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  RIG_APPLY_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is False and result['error'] == 'plan_hash_mismatch', result
assert len(result['plan_hash']) == 64 and len(result['computed_hash']) == 64, result
assert result['plan_hash'] != result['computed_hash'], result
PY
  [ ! -e "$RIG_TEST_APPLY_LOG" ]

  # Editing the stored hash to a different 64-hex value is refused the same way.
  plan="$(make_plan)"
  python3 - "$plan" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1]); doc = json.loads(path.read_text())
doc['preview_hash'] = '0' * 64
path.write_text(json.dumps(doc))
PY
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  [[ "$output" == *'"error":"plan_hash_mismatch"'* ]]
  [ ! -e "$RIG_TEST_APPLY_LOG" ]
}

@test "rig apply refuses a stale plan when the tree or installer source changed" {
  local plan; plan="$(make_plan)"
  printf '1.36.1\n' > "$SOURCE/VERSION"
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  RIG_APPLY_JSON="$output" PLAN_FILE="$plan" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
plan = json.loads(open(os.environ['PLAN_FILE']).read())
assert result['ok'] is False and result['error'] == 'plan_stale', result
assert result['plan_hash'] == plan['preview_hash'], result
assert result['fresh_hash'] != result['plan_hash'], result
PY
  [ ! -e "$RIG_TEST_APPLY_LOG" ]
}

@test "rig apply refuses a conflict action rather than resolving it" {
  # A success-status plan that still carries a conflict classification is
  # refused: apply never decides a conflict on the caller's behalf.
  cat > "$BATS_TEST_TMPDIR/conflict.json" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"a","action":"update","classification":"unmodified-since-install","reason":"incoming version"},{"path":"d","action":"merge","classification":"converged-partial","reason":"partial merge applied"}]}
JSON
  RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/conflict.json" \
    "$CASE_ROOT/bin/rig" plan --json > "$BATS_TEST_TMPDIR/conflict-plan.json"
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/conflict.json" \
    "$CASE_ROOT/bin/rig" apply --plan "$BATS_TEST_TMPDIR/conflict-plan.json" --json
  [ "$status" -eq 3 ]
  RIG_APPLY_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is False and result['error'] == 'plan_requires_review', result
assert any('d' in path for path in result['paths']), result
PY
  [ ! -e "$RIG_TEST_APPLY_LOG" ]

  # A refused-status plan is refused as a whole for the same reason.
  cat > "$BATS_TEST_TMPDIR/refused.json" <<'JSON'
{"schema_version":1,"mode":"plan","status":"refused","artifacts":[{"path":"a","action":"update","classification":"unmodified-since-install","reason":"incoming version"},{"path":"b","action":"skip","classification":"customized","reason":"local content differs"}]}
JSON
  RIG_TEST_STATUS=3 RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/refused.json" RIG_INSTALLER_SRC="$SOURCE" \
    "$CASE_ROOT/bin/rig" plan --json > "$BATS_TEST_TMPDIR/refused-plan.json" || true
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/refused.json" \
    "$CASE_ROOT/bin/rig" apply --plan "$BATS_TEST_TMPDIR/refused-plan.json" --json
  [ "$status" -eq 3 ]
  [[ "$output" == *'"error":"plan_refused"'* ]]
  [ ! -e "$RIG_TEST_APPLY_LOG" ]
}

@test "rig apply fails when the post-apply tree diverges from the authorized plan" {
  local plan; plan="$(make_plan)"
  # The installer reports success but leaves the authorized update pending.
  cp "$RIG_TEST_PLAN_DOC" "$RIG_TEST_POST_PLAN_DOC"
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  RIG_APPLY_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is False and result['error'] == 'apply_diverged', result
assert any('a (authorized=update observed=update)' == path for path in result['paths']), result
PY

  # A change outside the authorized plan is also divergence.
  plan="$(make_plan)"
  cat > "$RIG_TEST_POST_PLAN_DOC" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"a","action":"none","classification":"up-to-date","reason":"unchanged"},{"path":"e","action":"update","classification":"unmodified-since-install","reason":"incoming version"}]}
JSON
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  [[ "$output" == *'"error":"apply_diverged"'* ]]
  [[ "$output" == *'e (authorized=None observed=update)'* ]]
}

@test "rig apply maps installer failure to upgrade exit codes" {
  local plan; plan="$(make_plan)"
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_POST_PLAN_DOC="" RIG_TEST_APPLY_STATUS=3 \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  [[ "$output" == *'"error":"apply_refused"'* ]]
  : > "$RIG_TEST_APPLY_LOG"
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_POST_PLAN_DOC="" RIG_TEST_APPLY_FAIL=1 \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 70 ]
  RIG_APPLY_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is False and result['error'] == 'apply_failed', result
assert 'installer failed' in result['detail'], result
PY
}

@test "rig apply refuses unreadable malformed and unknown plans with upgrade exit codes" {
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$BATS_TEST_TMPDIR/missing.json" --json
  [ "$status" -eq 69 ]
  [[ "$output" == *'"error":"plan_unreadable"'* ]]

  printf '{not json\n' > "$BATS_TEST_TMPDIR/bad.json"
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$BATS_TEST_TMPDIR/bad.json" --json
  [ "$status" -eq 3 ]
  [[ "$output" == *'"error":"invalid_plan"'* ]]

  local plan; plan="$(make_plan)"
  python3 - "$plan" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1]); doc = json.loads(path.read_text())
doc['rows'][0]['action'] = 'erase'
path.write_text(json.dumps(doc))
PY
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  [[ "$output" == *'"error":"invalid_plan"'* ]]

  run env "$CASE_ROOT/bin/rig" apply --json
  [ "$status" -eq 64 ]
  RIG_APPLY_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is False and result['error'] == 'usage', result
PY

  plan="$(make_plan)"
  run env RIG_INSTALLER_SRC="$BATS_TEST_TMPDIR/nope" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 69 ]
  [[ "$output" == *'"error":"installer_unavailable"'* ]]
  [ ! -e "$RIG_TEST_APPLY_LOG" ]
}

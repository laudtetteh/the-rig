#!/usr/bin/env bats

setup() {
  export CASE_ROOT="$BATS_TEST_TMPDIR/project"
  export SOURCE="$BATS_TEST_TMPDIR/source"
  mkdir -p "$CASE_ROOT/bin" "$CASE_ROOT/.rig/memory" "$SOURCE/templates/project"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$CASE_ROOT/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_ROOT/bin/rig-path.py"
  chmod +x "$CASE_ROOT/bin/rig"
  cat > "$SOURCE/install.sh" <<'SH'
#!/usr/bin/env bash
[[ " $* " == *" --project-only "* ]] || exit 1
[[ " $* " == *" --strategy agent-plan "* ]] || exit 1
cat "$RIG_TEST_PLAN_DOC"
exit "${RIG_TEST_STATUS:-0}"
SH
  chmod +x "$SOURCE/install.sh"
  printf '1.36.0\n' > "$SOURCE/VERSION"
  export RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/plan.json"
  cat > "$RIG_TEST_PLAN_DOC" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"z","action":"none","classification":"up-to-date","reason":"unchanged"},{"path":"b","action":"skip","classification":"user-owned-preserved","reason":"user-owned"},{"path":"a","action":"update","classification":"unmodified-since-install","reason":"incoming version"}]}
JSON
}

@test "rig plan projects the existing installer classifier into stable actions and holds" {
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --json
  [ "$status" -eq 0 ]
  RIG_PLAN_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_PLAN_JSON'])
assert result['mode'] == 'plan' and result['status'] == 'success', result
assert len(result['preview_hash']) == 64, result
assert len(result['source_fingerprint']) == 64 and result['installer_version'] == '1.36.0', result
assert result['preview_only'] is True, result
assert [row['path'] for row in result['actions']] == ['a'], result
assert [row['path'] for row in result['holds']] == ['b'], result
PY
  [ ! -e "$CASE_ROOT/.rig-state.json" ]
}

@test "rig plan fingerprint ignores artifact order and absolute project path" {
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --json
  [ "$status" -eq 0 ]
  local first="$output"
  python3 - "$RIG_TEST_PLAN_DOC" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
doc = json.loads(path.read_text())
doc['artifacts'].reverse()
path.write_text(json.dumps(doc))
PY
  mkdir -p "$SOURCE/installer/__pycache__"
  printf 'ignored cache\n' > "$SOURCE/installer/__pycache__/generated.pyc"
  local second="$BATS_TEST_TMPDIR/other-project"
  mkdir -p "$second/bin" "$second/.rig/memory"
  cp "$CASE_ROOT/bin/rig" "$CASE_ROOT/bin/rig-path.py" "$second/bin/"
  run env RIG_INSTALLER_SRC="$SOURCE" "$second/bin/rig" plan --json
  [ "$status" -eq 0 ]
  RIG_FIRST="$first" RIG_SECOND="$output" python3 - <<'PY'
import json, os
one, two = (json.loads(os.environ[name]) for name in ('RIG_FIRST', 'RIG_SECOND'))
assert one == two, (one, two)
PY
}

@test "rig plan preserves review-required exit and reports held paths" {
  export RIG_TEST_STATUS=3
  python3 - "$RIG_TEST_PLAN_DOC" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1]); doc = json.loads(path.read_text())
doc['status'] = 'refused'; path.write_text(json.dumps(doc))
PY
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --json
  [ "$status" -eq 3 ]
  RIG_PLAN_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_PLAN_JSON'])
assert result['status'] == 'refused' and result['holds'][0]['path'] == 'b', result
PY
}

@test "rig plan refuses missing installer source and unknown flags" {
  run env RIG_INSTALLER_SRC="$BATS_TEST_TMPDIR/missing" "$CASE_ROOT/bin/rig" plan --json
  [ "$status" -eq 69 ]
  [[ "$output" == *"set RIG_INSTALLER_SRC"* ]] || return 1
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --target elsewhere
  [ "$status" -eq 64 ]
}

@test "rig plan preview hash changes with source version and status" {
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --json
  [ "$status" -eq 0 ]
  local first="$output"
  printf '1.36.1\n' > "$SOURCE/VERSION"
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --json
  [ "$status" -eq 0 ]
  local second="$output"
  export RIG_TEST_STATUS=3
  python3 - "$RIG_TEST_PLAN_DOC" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1]); doc = json.loads(path.read_text())
doc['status'] = 'refused'; path.write_text(json.dumps(doc))
PY
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --json
  [ "$status" -eq 3 ]
  RIG_FIRST="$first" RIG_SECOND="$second" RIG_THIRD="$output" python3 - <<'PY'
import json, os
one, two, three = (json.loads(os.environ[name]) for name in ('RIG_FIRST', 'RIG_SECOND', 'RIG_THIRD'))
assert one['preview_hash'] != two['preview_hash'] != three['preview_hash']
assert one['source_fingerprint'] != two['source_fingerprint']
assert two['source_fingerprint'] == three['source_fingerprint']
PY
}

@test "rig plan rejects malformed duplicate and unknown artifact rows" {
  local bad
  for bad in missing duplicate unknown syntax; do
    python3 - "$RIG_TEST_PLAN_DOC" "$bad" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1]); mode = sys.argv[2]
doc = {"mode":"plan","status":"success","artifacts":[
    {"path":"a","action":"update","classification":"unmodified","reason":"incoming"}]}
if mode == 'missing': del doc['artifacts'][0]['reason']
if mode == 'duplicate': doc['artifacts'].append(dict(doc['artifacts'][0]))
if mode == 'unknown': doc['artifacts'][0]['action'] = 'erase'
path.write_text('{' if mode == 'syntax' else json.dumps(doc))
PY
    run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --json
    [ "$status" -ne 0 ]
    [[ "$output" == *"rig plan:"* ]] || return 1
    [[ "$output" != *"Traceback"* ]] || return 1
  done
}

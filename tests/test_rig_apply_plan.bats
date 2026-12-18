#!/usr/bin/env bats
# rig apply --plan (#1107): deterministic execution of a saved rig plan.

setup() {
  export CASE_ROOT="$BATS_TEST_TMPDIR/project"
  export SOURCE="$BATS_TEST_TMPDIR/source"
  mkdir -p "$CASE_ROOT/bin" "$CASE_ROOT/.rig/memory" "$SOURCE/templates/project"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$CASE_ROOT/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_ROOT/bin/rig-path.py"
  chmod +x "$CASE_ROOT/bin/rig"
  printf 'before-a\n' > "$CASE_ROOT/a"
  printf 'keep-b\n' > "$CASE_ROOT/b"
  printf 'keep-c\n' > "$CASE_ROOT/c"
  export EXPECTED_HASH
  EXPECTED_HASH="$(python3 - "$CASE_ROOT/a" <<'PY'
import hashlib, pathlib, sys
print(hashlib.sha256(b'after-a\n').hexdigest())
PY
)"
  cat > "$SOURCE/install.sh" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--help" || " $* " == *" --help "* ]]; then
  echo "Usage: ./install.sh --conflicts <mode>"
  if [[ -n "${RIG_TEST_MULTILINE_HELP:-}" ]]; then
    echo "  --conflicts <mode>    How a rig upgrade resolves a text hunk"
    echo "                        markers — write resolvable diff3 markers in place"
  elif [[ -n "${RIG_TEST_CONFLICTS_LINE:-}" ]]; then
    printf '%s\n' "$RIG_TEST_CONFLICTS_LINE"
  elif [[ -n "${RIG_TEST_NO_MARKERS:-}" ]]; then
    echo "  --conflicts <mode> ours | ask"
  else
    echo "  --conflicts <mode> ours | markers | ask"
    echo "  markers - write resolvable diff3 markers in place"
  fi
  [[ -z "${RIG_TEST_HELP_EXTRA:-}" ]] || printf '%s\n' "$RIG_TEST_HELP_EXTRA"
  exit 0
fi
case " $* " in
  *" --strategy agent-plan "*)
    [[ " $* " == *" --project-only "* ]] || exit 1
    [[ " $* " == *" --target "* ]] || exit 1
    printf 'plan\n' >> "$RIG_TEST_PLAN_LOG"
    cat "$RIG_TEST_PLAN_DOC"
    rc="${RIG_TEST_STATUS:-0}"
    if [[ -n "${RIG_TEST_MID_PLAN_TOUCH:-}" ]]; then
      printf 'mid-plan change\n' >> "$RIG_TEST_MID_PLAN_TOUCH"
    fi
    exit "$rc"
    ;;
  *" --strategy agent-upgrade "*)
    printf '%s\n' "$*" >> "$RIG_TEST_APPLY_LOG"
    [[ -z "${RIG_TEST_APPLY_FAIL:-}" ]] || { echo "installer failed" >&2; exit "$RIG_TEST_APPLY_FAIL"; }
    if [[ "${RIG_TEST_APPLY_WRITE:-1}" == 1 ]]; then
      if [[ -n "${RIG_TEST_APPLY_WRITE_TO:-}" ]]; then
        printf '%s' "${RIG_TEST_APPLY_CONTENT:-after-a}" > "$RIG_TEST_APPLY_WRITE_TO"
      fi
      if [[ -n "${RIG_TEST_MANIFEST_REL:-}" ]]; then
        python3 - "$RIG_TEST_MANIFEST_PATH" "$RIG_TEST_MANIFEST_REL" "$RIG_TEST_APPLY_WRITE_TO" <<'PY'
import hashlib, json, pathlib, sys
path = pathlib.Path(sys.argv[1])
doc = {"schema_version": 1, "entries": {sys.argv[2]: {
    "owner": "rig", "mode": "644",
    "sha256": hashlib.sha256(pathlib.Path(sys.argv[3]).read_bytes()).hexdigest()}}}
path.write_text(json.dumps(doc))
PY
      fi
    fi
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
  export RIG_TEST_PLAN_LOG="$BATS_TEST_TMPDIR/plan.log"
  export RIG_TEST_APPLY_WRITE_TO="$CASE_ROOT/a"
  export RIG_TEST_APPLY_CONTENT=$'after-a\n'
  export RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/plan.json"
  export RIG_TEST_APPLY_ORIG="$BATS_TEST_TMPDIR/plan-orig.json"
  cat > "$RIG_TEST_PLAN_DOC" <<JSON
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"c","action":"skip","classification":"user-owned-preserved","reason":"user-owned"},{"path":"a","action":"update","classification":"unmodified-since-install","reason":"incoming version","expected_sha256":"$EXPECTED_HASH"},{"path":"b","action":"none","classification":"up-to-date","reason":"unchanged"}]}
JSON
  cp "$RIG_TEST_PLAN_DOC" "$RIG_TEST_APPLY_ORIG"
  cat > "$RIG_TEST_POST_PLAN_DOC" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"c","action":"skip","classification":"user-owned-preserved","reason":"user-owned"},{"path":"a","action":"none","classification":"up-to-date","reason":"unchanged"},{"path":"b","action":"none","classification":"up-to-date","reason":"unchanged"}]}
JSON
}

make_plan() {
  cp "$RIG_TEST_APPLY_ORIG" "$RIG_TEST_PLAN_DOC"
  env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --json > "$BATS_TEST_TMPDIR/saved-plan.json"
  : > "$RIG_TEST_PLAN_LOG"
  printf '%s\n' "$BATS_TEST_TMPDIR/saved-plan.json"
}

@test "rig apply --plan applies an authorized plan with markers mode and verifies content" {
  local plan; plan="$(make_plan)"
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 0 ]
  RIG_APPLY_JSON="$output" PLAN_FILE="$plan" EXPECTED="$EXPECTED_HASH" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
plan = json.loads(open(os.environ['PLAN_FILE']).read())
assert result['ok'] is True and result['complete'] is True, result
assert result['command'] == 'apply', result
assert result['plan_hash'] == plan['preview_hash'], result
assert result['applied'] == [{'path': 'a', 'action': 'update'}], result
assert result['verified'] == [{'path': 'a', 'action': 'update',
                               'sha256': os.environ['EXPECTED'],
                               'basis': 'expected_sha256'}], result
assert result['held'] == [{'path': 'c', 'classification': 'user-owned-preserved'}], result
assert result['unchanged'] == ['b'], result
PY
  # Non-resolving mode only: markers is passed, ours/ask never is.
  grep -Fq -- "--strategy agent-upgrade --conflicts=markers" "$RIG_TEST_APPLY_LOG"
  grep -Fq -- "--project-only --target" "$RIG_TEST_APPLY_LOG"
  grep -Fq -- "$(cd "$CASE_ROOT" && pwd -P)" "$RIG_TEST_APPLY_LOG"
  case "$(cat "$RIG_TEST_APPLY_LOG")" in *"--conflicts=ours"*) return 1 ;; esac
  case "$(cat "$RIG_TEST_APPLY_LOG")" in *"--conflicts=ask"*) return 1 ;; esac
}

@test "rig plan --json emits the full rows its preview_hash covers" {
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" plan --json
  [ "$status" -eq 0 ]
  RIG_PLAN_JSON="$output" EXPECTED="$EXPECTED_HASH" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_PLAN_JSON'])
assert [row['path'] for row in result['rows']] == ['a', 'b', 'c'], result
assert result['rows'][0] == {'path': 'a', 'action': 'update',
                             'classification': 'unmodified-since-install',
                             'reason': 'incoming version',
                             'expected_sha256': os.environ['EXPECTED']}, result['rows'][0]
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
  case "$output" in *'"error":"plan_hash_mismatch"'*) ;; *) return 1 ;; esac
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

@test "rig apply seal refuses when a plan path changes during verification and runs no installer" {
  local plan; plan="$(make_plan)"
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_MID_PLAN_TOUCH="$CASE_ROOT/a" \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  RIG_APPLY_JSON="$output" CASE_ROOT="$CASE_ROOT" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is False and result['error'] == 'plan_stale', result
assert any(path.startswith('a (sha256:') for path in result['paths']), result
assert any('mid-plan change' not in path for path in result['paths']), result
PY
  [ ! -e "$RIG_TEST_APPLY_LOG" ]
  # Only the pre-invocation re-plan ran; the installer was never invoked.
  [ "$(wc -l < "$RIG_TEST_PLAN_LOG" | tr -d ' ')" -eq 1 ]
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
  case "$output" in *'"error":"plan_refused"'*) ;; *) return 1 ;; esac
  [ ! -e "$RIG_TEST_APPLY_LOG" ]
}

@test "rig apply refuses merge rows without expected_sha256 and verifies merged bytes when present" {
  cat > "$BATS_TEST_TMPDIR/merge-unverifiable.json" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"a","action":"merge","classification":"converged","reason":"clean merge"}]}
JSON
  RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/merge-unverifiable.json" \
    "$CASE_ROOT/bin/rig" plan --json > "$BATS_TEST_TMPDIR/merge-unverifiable-plan.json"
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$BATS_TEST_TMPDIR/merge-unverifiable-plan.json" --json
  [ "$status" -eq 3 ]
  RIG_APPLY_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['error'] == 'plan_unverifiable', result
assert any('a (merge, expected_sha256 missing)' == path for path in result['paths']), result
PY
  [ ! -e "$RIG_TEST_APPLY_LOG" ]

  local merged_hash
  merged_hash="$(python3 -c 'import hashlib; print(hashlib.sha256(b"merged-a\n").hexdigest())')"
  cat > "$BATS_TEST_TMPDIR/merge.json" <<JSON
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"a","action":"merge","classification":"converged","reason":"clean merge","expected_sha256":"$merged_hash"}]}
JSON
  RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/merge.json" \
    "$CASE_ROOT/bin/rig" plan --json > "$BATS_TEST_TMPDIR/merge-plan.json"
  cat > "$RIG_TEST_POST_PLAN_DOC" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"a","action":"none","classification":"up-to-date","reason":"unchanged"}]}
JSON
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/merge.json" \
    RIG_TEST_APPLY_CONTENT=$'merged-a\n' \
    "$CASE_ROOT/bin/rig" apply --plan "$BATS_TEST_TMPDIR/merge-plan.json" --json
  [ "$status" -eq 0 ]
  case "$output" in *'"action":"merge"'*) ;; *) return 1 ;; esac

  # Wrong merged bytes diverge.
  : > "$RIG_TEST_APPLY_LOG"
  printf 'before-a\n' > "$CASE_ROOT/a"
  cat > "$BATS_TEST_TMPDIR/merge.json" <<JSON
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"a","action":"merge","classification":"converged","reason":"clean merge","expected_sha256":"$merged_hash"}]}
JSON
  RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/merge.json" \
    "$CASE_ROOT/bin/rig" plan --json > "$BATS_TEST_TMPDIR/merge-plan2.json"
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/merge.json" \
    RIG_TEST_APPLY_CONTENT=$'not-the-merged-bytes\n' \
    "$CASE_ROOT/bin/rig" apply --plan "$BATS_TEST_TMPDIR/merge-plan2.json" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"apply_diverged"'*) ;; *) return 1 ;; esac
  case "$output" in *'merged bytes do not match expected_sha256'*) ;; *) return 1 ;; esac
}

@test "rig apply verifies update content against the post-run manifest when no expected_sha256 exists" {
  cat > "$BATS_TEST_TMPDIR/manifest-plan-doc.json" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"a","action":"update","classification":"unmodified-since-install","reason":"incoming version"}]}
JSON
  RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/manifest-plan-doc.json" \
    "$CASE_ROOT/bin/rig" plan --json > "$BATS_TEST_TMPDIR/manifest-plan.json"
  cat > "$RIG_TEST_POST_PLAN_DOC" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"a","action":"none","classification":"up-to-date","reason":"unchanged"}]}
JSON
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/manifest-plan-doc.json" \
    RIG_TEST_MANIFEST_REL="a" RIG_TEST_MANIFEST_PATH="$CASE_ROOT/.rig/memory/.rig-manifest.json" \
    RIG_TEST_APPLY_CONTENT=$'after-a\n' \
    "$CASE_ROOT/bin/rig" apply --plan "$BATS_TEST_TMPDIR/manifest-plan.json" --json
  [ "$status" -eq 0 ]
  RIG_APPLY_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['verified'][0]['basis'] == 'manifest', result
assert result['verified'][0]['action'] == 'update', result
PY

  # A post-run manifest baseline that disagrees with the bytes is divergence.
  printf 'before-a\n' > "$CASE_ROOT/a"
  rm -f "$CASE_ROOT/.rig/memory/.rig-manifest.json"
  cat > "$BATS_TEST_TMPDIR/manifest-plan-doc.json" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"a","action":"update","classification":"unmodified-since-install","reason":"incoming version"}]}
JSON
  RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/manifest-plan-doc.json" \
    "$CASE_ROOT/bin/rig" plan --json > "$BATS_TEST_TMPDIR/manifest-plan2.json"
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_PLAN_DOC="$BATS_TEST_TMPDIR/manifest-plan-doc.json" \
    RIG_TEST_APPLY_CONTENT=$'after-a\n' \
    "$CASE_ROOT/bin/rig" apply --plan "$BATS_TEST_TMPDIR/manifest-plan2.json" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"apply_diverged"'*) ;; *) return 1 ;; esac
  case "$output" in *'no post-run manifest baseline'*) ;; *) return 1 ;; esac
}

@test "rig apply fails when the post-apply tree diverges from the authorized plan" {
  local plan; plan="$(make_plan)"
  # The installer reports success but leaves the authorized update pending.
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_APPLY_WRITE=0 \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  RIG_APPLY_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is False and result['error'] == 'apply_diverged', result
assert any('content unchanged from the sealed pre-state' in path for path in result['paths']), result
PY

  # Missing post-plan row is not accepted as proof of a write.
  plan="$(make_plan)"
  cat > "$RIG_TEST_POST_PLAN_DOC" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"b","action":"none","classification":"up-to-date","reason":"unchanged"}]}
JSON
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"apply_diverged"'*) ;; *) return 1 ;; esac
  case "$output" in *'post-plan has no row for the authorized update'*) ;; *) return 1 ;; esac

  # A change outside the authorized plan is also divergence.
  plan="$(make_plan)"
  cat > "$RIG_TEST_POST_PLAN_DOC" <<'JSON'
{"schema_version":1,"mode":"plan","status":"success","artifacts":[{"path":"a","action":"none","classification":"up-to-date","reason":"unchanged"},{"path":"e","action":"update","classification":"unmodified-since-install","reason":"incoming version"}]}
JSON
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"apply_diverged"'*) ;; *) return 1 ;; esac
  case "$output" in *'e (post-plan carries an action not authorized by the plan'*) ;; *) return 1 ;; esac
}

@test "rig apply post-checks a refused installer run and reports partial writes" {
  local plan; plan="$(make_plan)"
  # Exit 3 with no path change is a plain refusal.
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_APPLY_WRITE=0 RIG_TEST_POST_PLAN_DOC="" \
    RIG_TEST_APPLY_STATUS=3 "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"apply_refused"'*) ;; *) return 1 ;; esac
  # The post-check re-plan ran after the installer exited 3.
  [ "$(wc -l < "$RIG_TEST_PLAN_LOG" | tr -d ' ')" -eq 2 ]

  # Exit 3 after writing a sealed path must be attributed as apply_partial.
  : > "$RIG_TEST_PLAN_LOG"
  : > "$RIG_TEST_APPLY_LOG"
  local before after
  before="$(python3 -c 'import hashlib; print(hashlib.sha256(b"before-a\n").hexdigest())')"
  after="$(python3 -c 'import hashlib; print(hashlib.sha256(b"after-a\n").hexdigest())')"
  printf 'before-a\n' > "$CASE_ROOT/a"
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_POST_PLAN_DOC="" RIG_TEST_APPLY_STATUS=3 \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  RIG_APPLY_JSON="$output" BEFORE="$before" AFTER="$after" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is False and result['error'] == 'apply_partial', result
expected = "a (sha256:%s -> sha256:%s)" % (os.environ['BEFORE'], os.environ['AFTER'])
assert result['paths'] == [expected], result
PY
  [ "$(wc -l < "$RIG_TEST_PLAN_LOG" | tr -d ' ')" -eq 2 ]
}

@test "rig apply maps installer failure to upgrade exit codes and refuses without markers support" {
  local plan; plan="$(make_plan)"
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_APPLY_FAIL=1 RIG_TEST_APPLY_WRITE=0 \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 70 ]
  RIG_APPLY_JSON="$output" python3 - <<'PY'
import json, os
result = json.loads(os.environ['RIG_APPLY_JSON'])
assert result['ok'] is False and result['error'] == 'apply_failed', result
assert 'installer failed' in result['detail'], result
PY

  rm -f "$RIG_TEST_APPLY_LOG"
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_NO_MARKERS=1 \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"conflicts_mode_unavailable"'*) ;; *) return 1 ;; esac
  [ ! -e "$RIG_TEST_APPLY_LOG" ]
}

@test "rig apply requires markers to be an advertised --conflicts mode near the option" {
  local plan; plan="$(make_plan)"
  rm -f "$RIG_TEST_APPLY_LOG"

  # An unrelated repair-markers mention must not satisfy the gate.
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_NO_MARKERS=1 \
    RIG_TEST_HELP_EXTRA="See memory repair-markers" \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"conflicts_mode_unavailable"'*) ;; *) return 1 ;; esac
  [ ! -e "$RIG_TEST_APPLY_LOG" ]

  # A standalone token elsewhere in help is not near --conflicts either.
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_NO_MARKERS=1 \
    RIG_TEST_HELP_EXTRA=$'  --rig-dir <path> store markers elsewhere' \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"conflicts_mode_unavailable"'*) ;; *) return 1 ;; esac
  [ ! -e "$RIG_TEST_APPLY_LOG" ]

  # Adjacent unrelated prose after the option line is not a mode listing.
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_NO_MARKERS=1 \
    RIG_TEST_HELP_EXTRA="See memory markers" \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"conflicts_mode_unavailable"'*) ;; *) return 1 ;; esac
  [ ! -e "$RIG_TEST_APPLY_LOG" ]

  # Unrelated prose on the --conflicts line is not a mode listing either.
  run env RIG_INSTALLER_SRC="$SOURCE" \
    RIG_TEST_CONFLICTS_LINE="  --conflicts <mode> ours | ask (see memory markers)" \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"conflicts_mode_unavailable"'*) ;; *) return 1 ;; esac
  [ ! -e "$RIG_TEST_APPLY_LOG" ]

  # Multi-line help advertising markers under --conflicts still passes.
  rm -f "$RIG_TEST_APPLY_LOG"
  run env RIG_INSTALLER_SRC="$SOURCE" RIG_TEST_MULTILINE_HELP=1 \
    "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 0 ]
  grep -Fq -- "--conflicts=markers" "$RIG_TEST_APPLY_LOG"
}

@test "rig apply refuses unreadable malformed and unknown plans with upgrade exit codes" {
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$BATS_TEST_TMPDIR/missing.json" --json
  [ "$status" -eq 69 ]
  case "$output" in *'"error":"plan_unreadable"'*) ;; *) return 1 ;; esac

  printf '{not json\n' > "$BATS_TEST_TMPDIR/bad.json"
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$BATS_TEST_TMPDIR/bad.json" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"invalid_plan"'*) ;; *) return 1 ;; esac

  local plan; plan="$(make_plan)"
  python3 - "$plan" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1]); doc = json.loads(path.read_text())
doc['rows'][0]['action'] = 'erase'
path.write_text(json.dumps(doc))
PY
  run env RIG_INSTALLER_SRC="$SOURCE" "$CASE_ROOT/bin/rig" apply --plan "$plan" --json
  [ "$status" -eq 3 ]
  case "$output" in *'"error":"invalid_plan"'*) ;; *) return 1 ;; esac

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
  case "$output" in *'"error":"installer_unavailable"'*) ;; *) return 1 ;; esac
  [ ! -e "$RIG_TEST_APPLY_LOG" ]
}

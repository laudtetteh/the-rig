#!/usr/bin/env bats
# doctor --explain (#1107): turn a finding into its recorded evidence chain.

setup() {
  export CASE_ROOT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$CASE_ROOT/bin" "$CASE_ROOT/.rig/memory" "$CASE_ROOT/.claude"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$CASE_ROOT/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_ROOT/bin/rig-path.py"
  chmod +x "$CASE_ROOT/bin/rig"
  export EXPECTED_FILE="$CASE_ROOT/.claude/rig-file.md"
  printf 'installed bytes\n' > "$EXPECTED_FILE"
  python3 - "$CASE_ROOT/.rig/memory/.rig-manifest.json" "$EXPECTED_FILE" <<'PY'
import hashlib, json, pathlib, sys
digest = hashlib.sha256(pathlib.Path(sys.argv[2]).read_bytes()).hexdigest()
doc = {"schema_version": 1, "entries": {
    ".claude/rig-file.md": {"owner": "rig", "sha256": digest, "mode": "644",
                            "source": "project-tooling", "type": "file"}}}
pathlib.Path(sys.argv[1]).write_text(json.dumps(doc))
PY
  printf '0000000000000000000000000000000000000000000000000000000000000000  .claude/rig-file.md\n' \
    > "$CASE_ROOT/.rig/memory/.rig-manifest"
}

tamper() {
  printf 'edited outside the installer\n' >> "$EXPECTED_FILE"
}

expected_hash() {
  python3 - "$1" <<'PY'
import hashlib, pathlib, sys
print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())
PY
}

@test "doctor --explain --check prints the evidence chain for a real manifest drift finding" {
  local before after
  before="$(expected_hash "$EXPECTED_FILE")"
  tamper
  after="$(expected_hash "$EXPECTED_FILE")"

  run bash -c 'cd "$1" && bin/rig doctor --explain --check manifest_mode_hash --json' _ "$CASE_ROOT"
  [ "$status" -eq 0 ]
  RIG_EXPLAIN_JSON="$output" BEFORE="$before" AFTER="$after" EXPECTED_FILE="$EXPECTED_FILE" python3 - <<'PY'
import json, os
payload = json.loads(os.environ['RIG_EXPLAIN_JSON'])
assert payload['ok'] is True, payload
assert payload['no_recorded_evidence'] == [], payload
finding = next(item for item in payload['findings'] if item['name'] == 'manifest_mode_hash')
assert finding['state'] == 'fail', finding
assert 'hash mismatch' in finding['detail'], finding
chain = finding['evidence']
assert len(chain) >= 8, chain
for step in chain:
    assert set(step) == {'source', 'claim', 'value'}, step
import os.path
expected_path = os.path.realpath(os.environ['EXPECTED_FILE'])
claims = {(step['source'], step['claim']): step['value'] for step in chain}
assert claims[('manifest', "entries['.claude/rig-file.md'].sha256")] == os.environ['BEFORE'], claims
assert claims[('disk', "sha256(" + expected_path + ")")] == os.environ['AFTER'], claims
assert claims[('manifest', "entries['.claude/rig-file.md'].local_sha256")] == 'absent', claims
assert claims[('manifest', "entries['.claude/rig-file.md'].owner")] == 'rig', claims
assert claims[('disk', '.claude/rig-file.md state')] == 'regular file', claims
assert claims[('resolution', '.claude/rig-file.md resolves to')] == expected_path, claims
PY
}

@test "doctor --explain prints the chain as labelled steps, not a narrative" {
  tamper
  run bash -c 'cd "$1" && bin/rig doctor --explain --check manifest_mode_hash' _ "$CASE_ROOT"
  [ "$status" -eq 0 ]
  case "$output" in *"Check: manifest_mode_hash (fail)"*) ;; *) return 1 ;; esac
  case "$output" in *"finding: "*"hash mismatch"*) ;; *) return 1 ;; esac
  case "$output" in *"evidence chain:"*) ;; *) return 1 ;; esac
  case "$output" in *"[manifest] entries['.claude/rig-file.md'].sha256 = "*) ;; *) return 1 ;; esac
  case "$output" in *"[disk] sha256($EXPECTED_FILE) = "*) ;; *) return 1 ;; esac
  case "$output" in *"[manifest] entries['.claude/rig-file.md'].local_sha256 = absent"*) ;; *) return 1 ;; esac
  case "$output" in *"fix: "*) ;; *) return 1 ;; esac
  # Every evidence line is a numbered source/claim/value triple.
  local line
  while IFS= read -r line; do
    case "$line" in
      *"[manifest]"*|*"[disk]"*|*"[resolution]"*|*"[git]"*)
        [[ "$line" =~ ^\ \ \ \ [0-9]+\.\ \[[a-z]+\]\ .+\ =\ .+$ ]] || return 1 ;;
    esac
  done <<< "$output"
}

@test "doctor --explain reports a failing check with no recorded evidence instead of inventing one" {
  tamper
  run bash -c 'cd "$1" && bin/rig doctor --explain --json' _ "$CASE_ROOT"
  [ "$status" -eq 3 ]
  RIG_EXPLAIN_JSON="$output" python3 - <<'PY'
import json, os
payload = json.loads(os.environ['RIG_EXPLAIN_JSON'])
assert payload['ok'] is False, payload
names = [item['name'] for item in payload['findings']]
assert 'manifest_mode_hash' in names, payload
# The minimal fixture has no tracker config helper, so issue_tracking fails
# too. It has no recorded evidence, and explain says so rather than guessing.
assert 'issue_tracking' in payload['no_recorded_evidence'], payload
unrecorded = next(item for item in payload['findings'] if item['name'] == 'issue_tracking')
assert unrecorded['evidence'] == [], unrecorded
PY

  run bash -c 'cd "$1" && bin/rig doctor --explain' _ "$CASE_ROOT"
  [ "$status" -eq 3 ]
  case "$output" in *"Check: manifest_mode_hash (fail)"*) ;; *) return 1 ;; esac
  case "$output" in *"evidence chain:"*) ;; *) return 1 ;; esac
  case "$output" in *"Check: issue_tracking (fail)"*) ;; *) return 1 ;; esac
  case "$output" in *"evidence chain: none recorded"*) ;; *) return 1 ;; esac
}

@test "doctor --explain --check accepts a passing check and rejects unknown or misplaced flags" {
  run bash -c 'cd "$1" && bin/rig doctor --explain --check manifest_mode_hash --json' _ "$CASE_ROOT"
  [ "$status" -eq 0 ]
  RIG_EXPLAIN_JSON="$output" python3 - <<'PY'
import json, os
payload = json.loads(os.environ['RIG_EXPLAIN_JSON'])
finding = payload['findings'][0]
assert finding['name'] == 'manifest_mode_hash' and finding['state'] == 'pass', finding
assert payload['ok'] is True, payload
PY

  run bash -c 'cd "$1" && bin/rig doctor --explain --check no_such_check --json' _ "$CASE_ROOT"
  [ "$status" -eq 64 ]
  case "$output" in *'"error":"unknown_check"'*) ;; *) return 1 ;; esac

  run bash -c 'cd "$1" && bin/rig doctor --check manifest_mode_hash' _ "$CASE_ROOT"
  [ "$status" -eq 64 ]
  run bash -c 'cd "$1" && bin/rig doctor --explain --check' _ "$CASE_ROOT"
  [ "$status" -eq 64 ]
  run bash -c 'cd "$1" && bin/rig doctor --explain --health' _ "$CASE_ROOT"
  [ "$status" -eq 64 ]
}

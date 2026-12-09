#!/usr/bin/env bats

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  export CASE_DIR="$BATS_TEST_TMPDIR/project"
  mkdir -p "$HOME/.claude" "$CASE_DIR/bin" "$CASE_DIR/.rig/memory" "$CASE_DIR/.claude"
  cp "${RIG_DOCTOR_SOURCE:-$BATS_TEST_DIRNAME/../templates/project/bin/rig}" "$CASE_DIR/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  chmod +x "$CASE_DIR/bin/rig"
  git -C "$CASE_DIR" init -q
  printf '{"schema_version":1,"agents":["claude"]}\n' > "$CASE_DIR/.rig/install-targets.json"
}

retention_assert() {
  DOCTOR_JSON="$output" python3 - "$@" <<'PY'
import json, os, sys
item = next(x for x in json.loads(os.environ["DOCTOR_JSON"])["checks"]
            if x["name"] == "transcript_retention")
assert item["state"] == sys.argv[1], item
assert sys.argv[2] in item["detail"], item
if len(sys.argv) > 3:
    assert item.get("retention_days") == int(sys.argv[3]), item
PY
}

@test "doctor reports explicit Claude retention with project local precedence" {
  printf '{"cleanupPeriodDays":90}\n' > "$HOME/.claude/settings.json"
  printf '{"cleanupPeriodDays":60}\n' > "$CASE_DIR/.claude/settings.json"
  printf '{"cleanupPeriodDays":14}\n' > "$CASE_DIR/.claude/settings.local.json"
  run "$CASE_DIR/bin/rig" doctor --json
  retention_assert advisory 'project local settings' 14
  [[ "$output" == *'managed policy and --settings may override'* ]] || return 1
}

@test "doctor reports documented default when Claude retention is unset" {
  printf '{"hooks":{}}\n' > "$CASE_DIR/.claude/settings.json"
  run "$CASE_DIR/bin/rig" doctor --json
  retention_assert advisory 'default 30 days' 30
}

@test "doctor honors relocated Claude user settings" {
  export CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/custom-claude"
  mkdir -p "$CLAUDE_CONFIG_DIR"
  printf '{"cleanupPeriodDays":21}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
  run "$CASE_DIR/bin/rig" doctor --json
  retention_assert advisory 'user settings' 21
}

@test "doctor reports unknown for malformed higher priority Claude settings" {
  printf '{"cleanupPeriodDays":60}\n' > "$HOME/.claude/settings.json"
  printf '{"cleanupPeriodDays":"14"}\n' > "$CASE_DIR/.claude/settings.local.json"
  run "$CASE_DIR/bin/rig" doctor --json
  retention_assert advisory 'unknown: malformed project local settings'
  DOCTOR_JSON="$output" python3 - <<'PY'
import json, os
item = next(x for x in json.loads(os.environ["DOCTOR_JSON"])["checks"] if x["name"] == "transcript_retention")
assert "retention_days" not in item, item
PY
}

@test "doctor treats a symlinked settings file as unknown" {
  printf '{"cleanupPeriodDays":60}\n' > "$HOME/.claude/settings.json"
  ln -s "$HOME/.claude/settings.json" "$CASE_DIR/.claude/settings.local.json"
  run "$CASE_DIR/bin/rig" doctor --json
  retention_assert advisory 'unknown: malformed project local settings'
}

@test "doctor stays JSON on deeply nested valid settings" {
  python3 - "$CASE_DIR/.claude/settings.json" <<'PY'
import pathlib, sys
pathlib.Path(sys.argv[1]).write_text('{"cleanupPeriodDays":1,"nested":' + '[' * 1100 + '0' + ']' * 1100 + '}')
PY
  run "$CASE_DIR/bin/rig" doctor --json
  DOCTOR_STATUS="$status" DOCTOR_JSON="$output" python3 - <<'PY'
import json, os
item = next(x for x in json.loads(os.environ["DOCTOR_JSON"])["checks"]
            if x["name"] == "transcript_retention")
assert item["state"] == "advisory" and item["ok"] is True, item
if "malformed project shared settings" in item["detail"]:
    assert os.environ["DOCTOR_STATUS"] == "1", item
    assert "retention_days" not in item, item
else:
    assert os.environ["DOCTOR_STATUS"] == "0", item
    assert item.get("retention_days") == 1, item
    assert "observed" in item["detail"], item
PY
}

@test "doctor skips retention when no provider is selected" {
  printf '{"schema_version":1,"agents":[]}\n' > "$CASE_DIR/.rig/install-targets.json"
  run "$CASE_DIR/bin/rig" doctor --json
  retention_assert skipped 'no provider selected'
}

@test "doctor honors an explicit empty selection despite leftover Claude settings" {
  printf '{"schema_version":1,"agents":[]}\n' > "$CASE_DIR/.rig/install-targets.json"
  printf '{"cleanupPeriodDays":7}\n' > "$CASE_DIR/.claude/settings.json"
  run "$CASE_DIR/bin/rig" doctor --json
  retention_assert skipped 'no provider selected'
}

@test "doctor keeps Codex and OpenCode retention unknown" {
  printf '{"schema_version":1,"agents":["codex","opencode"]}\n' > "$CASE_DIR/.rig/install-targets.json"
  run "$CASE_DIR/bin/rig" doctor --json
  retention_assert advisory 'codex retention unknown'
  [[ "$output" == *'opencode retention unknown'* ]] || return 1
  [[ "$output" == *'.codex/config.toml absent'* ]] || return 1
  [[ "$output" == *'.config/opencode/opencode.json absent'* ]] || return 1
}

@test "doctor keeps JSON output for an extremely long explicit retention window" {
  printf '{"cleanupPeriodDays":999999999999999999999}\n' > "$CASE_DIR/.claude/settings.json"
  cat > "$CASE_DIR/bin/rig-session-index.py" <<'PY'
#!/usr/bin/env python3
print('{"sessions":[]}')
PY
  run "$CASE_DIR/bin/rig" doctor --json
  retention_assert advisory '999999999999999999999 days' 999999999999999999999
}

@test "doctor reports a malformed session-index envelope without losing JSON" {
  cat > "$CASE_DIR/bin/rig-session-index.py" <<'PY'
#!/usr/bin/env python3
import os
print(os.environ["RIG_INDEX_PAYLOAD"])
PY
  local payload
  for payload in 'null' '[]' '{"sessions":null}' '{"sessions":3}'; do
    run env RIG_INDEX_PAYLOAD="$payload" "$CASE_DIR/bin/rig" doctor --json
    retention_assert advisory 'Rig session index unavailable' 30
  done
}

@test "doctor handles equal old dates with unlike project labels" {
  cat > "$CASE_DIR/bin/rig-session-index.py" <<'PY'
#!/usr/bin/env python3
import json
print(json.dumps({"sessions": [
    {"provider":"claude", "project":"fixture-project", "last_activity_at":"2020-02-02T00:00:00Z"},
    {"provider":"claude", "project":1, "last_activity_at":"2020-02-02T00:00:00Z"}
]}))
PY
  run "$CASE_DIR/bin/rig" doctor --json
  retention_assert advisory 'last active 2020-02-02' 30
}

@test "doctor uses last activity and says an old transcript may be unavailable" {
  cat > "$CASE_DIR/bin/rig-session-index.py" <<'PY'
#!/usr/bin/env python3
import json
print(json.dumps({"sessions": [
    {"provider":"claude", "project":"fixture-project", "created_at":"2020-01-01T00:00:00Z", "last_activity_at":"2099-01-01T00:00:00Z"},
    {"provider":"claude", "project":"fixture-project", "created_at":"2020-01-01T00:00:00Z", "last_activity_at":"2020-02-02T00:00:00Z"},
    {"provider":"codex", "project":"other", "last_activity_at":"2019-01-01T00:00:00Z"}
]}))
PY
  chmod +x "$CASE_DIR/bin/rig-session-index.py"
  run "$CASE_DIR/bin/rig" doctor --json
  retention_assert advisory 'last active 2020-02-02' 30
  [[ "$output" == *'fixture-project: provider transcript may be unavailable'* ]] || return 1
  [[ "$output" != *'transcript deleted'* ]] || return 1
}

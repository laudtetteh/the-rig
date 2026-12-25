#!/usr/bin/env bats

setup() {
  export CASE_DIR="$BATS_TEST_TMPDIR/project"
  mkdir -p "$CASE_DIR/bin" "$CASE_DIR/.rig/memory/sessions/done"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$CASE_DIR/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-session-resolve.py" "$CASE_DIR/bin/rig-session-resolve.py"
  chmod +x "$CASE_DIR/bin/rig"
  git -C "$CASE_DIR" init -q
  git -C "$CASE_DIR" checkout -q -b feat/backfill-1176
  cat > "$CASE_DIR/.rig/memory/PROGRESS.md" <<'EOF'
# Progress log

## Format

```markdown
## [YYYY-MM-DD] — [one-line summary] <!-- sid:UUID -->
```

---

<!-- Add entries above this line, newest first -->
EOF
  cp "$CASE_DIR/.rig/memory/PROGRESS.md" "$BATS_TEST_TMPDIR/progress-baseline.md"
  unset RIG_SESSION_FILE RIG_SESSION_ANCHOR RIG_SESSION_PID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID OPENCODE_SESSION_ID
}

rig_tree() {
  (cd "$CASE_DIR/.rig" && find . -type f -print | sort | while IFS= read -r file; do
    printf '%s ' "$file"
    cksum "$file"
  done)
}

json_assert() {
  printf '%s' "$1" | python3 -c "$2"
}

backfill() {
  local agent="$1" native="$2" name="$3" created="${4:-2026-03-01T09:00:00+00:00}" ended="${5:-2026-03-01T10:30:00+00:00}" provenance="${6:-manual reconstruction from dated notes}"
  "$CASE_DIR/bin/rig" session backfill \
    --agent "$agent" --native-session-id "$native" \
    --created "$created" --ended "$ended" \
    --name "$name" --provenance "$provenance" --json
}

assert_record_matches() {
  local output="$1" agent="$2" native="$3" name="$4" created="$5" ended="$6" provenance="$7"
  local anchor file
  anchor=$(printf '%s' "$output" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["ok"] is True, d; assert d["agent"]==sys.argv[1], d; assert d["state"]=="complete", d; assert d["progress_stub"] is True, d; print(d["anchor"])' "$agent")
  [ -n "$anchor" ]
  file=$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["session_file"])')
  [ -f "$file" ]
  [[ "$file" == *"/.rig/memory/sessions/done/"* ]] || return 1
  FILE="$file" ANCHOR="$anchor" AGENT="$agent" NATIVE="$native" NAME="$name" CREATED="$created" ENDED="$ended" PROVENANCE="$provenance" python3 - <<'PY'
import json, os
record = json.load(open(os.environ["FILE"]))
assert record["schema_version"] == 1, record
assert record["anchor"] == os.environ["ANCHOR"]
assert record["agent"] == os.environ["AGENT"]
assert record["native"]["session_id"] == os.environ["NATIVE"]
assert record["native"]["source"] == "backfill"
assert record["native"]["root_session_id"] == os.environ["NATIVE"]
assert record["project"]["identity"]
assert record["project"]["root_realpath"]
assert record["created_at"] == os.environ["CREATED"]
assert record["updated_at"] == os.environ["ENDED"]
assert record["lifecycle"]["state"] == "complete"
assert record["lifecycle"]["last_event_at"] == os.environ["ENDED"]
assert record["lifecycle"]["end_reason"] == "backfilled"
assert record["names"]["final"] == os.environ["NAME"]
assert record["names"]["display_title"] == os.environ["NAME"]
assert record["lineage"]["kind"] == "root"
assert record["flags"]["wrap_needed"] is False
assert record["provenance"]["contract"] == "rig-session-backfill/v1"
assert record["provenance"]["source"] == os.environ["PROVENANCE"]
assert record["provenance"]["recorded_at"]
assert record["revision"] == 1
PY
}

@test "#1176: backfill writes complete provenance-bearing records for every provider" {
  local agent native output created ended name provenance anchor
  created=2026-03-01T09:00:00+00:00
  ended=2026-03-01T10:30:00+00:00
  name="Historical audit"
  provenance="manual reconstruction from dated notes"
  for spec in "claude:claude-backfill-1176" "codex:codex-backfill-1176" "opencode:ses_backfill1176"; do
    agent="${spec%%:*}"
    native="${spec#*:}"
    run backfill "$agent" "$native" "$name $agent" "$created" "$ended" "$provenance"
    [ "$status" -eq 0 ]
    output="$output"
    assert_record_matches "$output" "$agent" "$native" "$name $agent" "$created" "$ended" "$provenance"
    anchor=$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["anchor"])')
    grep -Fq "<!-- sid:$anchor -->" "$CASE_DIR/.rig/memory/PROGRESS.md"
    grep -Fq "## [2026-03-01] — $name $agent <!-- sid:$anchor -->" "$CASE_DIR/.rig/memory/PROGRESS.md"
  done
  run "$CASE_DIR/bin/rig" session doctor --json
  [ "$status" -eq 0 ]
  json_assert "$output" 'import json,sys; assert json.load(sys.stdin)["ok"] is True'
  run "$CASE_DIR/bin/rig" session list --json
  [ "$status" -eq 0 ]
  json_assert "$output" 'import json,sys; rows=json.load(sys.stdin)["sessions"]; assert len(rows)==3, rows; assert {r["agent"] for r in rows}=={"claude","codex","opencode"} and all(r["state"]=="complete" and r["location"]=="done" for r in rows)'
}

@test "#1176: backfill keeps PROGRESS stubs newest-first and preserves existing entries" {
  local marker="<!-- Add entries above this line, newest first -->"
  local existing older newer anchor1 anchor2
  python3 - "$CASE_DIR/.rig/memory/PROGRESS.md" <<'PY'
import sys
path = sys.argv[1]
text = open(path).read()
entry = "## [2026-02-01] — existing entry <!-- sid:existing-anchor -->\n\nExisting body.\n\n"
marker = "<!-- Add entries above this line, newest first -->"
open(path, "w").write(text.replace(marker, entry + marker))
PY
  run backfill claude claude-order-old "Older historical" "2026-01-10T08:00:00+00:00" "2026-01-10T09:00:00+00:00"
  [ "$status" -eq 0 ]
  anchor1=$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["anchor"])')
  run backfill codex codex-order-new "Newer historical" "2026-04-10T08:00:00+00:00" "2026-04-10T09:00:00+00:00"
  [ "$status" -eq 0 ]
  anchor2=$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["anchor"])')
  PROGRESS_F="$CASE_DIR/.rig/memory/PROGRESS.md" python3 - "$anchor1" "$anchor2" <<'PY'
import re, sys
text = open(__import__("os").environ["PROGRESS_F"]).read()
anchors = [sys.argv[1], sys.argv[2]]
assert "existing-anchor" in text and "Existing body." in text
positions = [text.index("<!-- sid:%s -->" % token) for token in anchors + ["existing-anchor"]]
ordered = sorted(positions)
dates = []
for pos in ordered:
    heading = text[text.rfind("## ", 0, pos):pos]
    dates.append(re.search(r"\d{4}-\d{2}-\d{2}", heading).group(0))
assert dates == ["2026-04-10", "2026-02-01", "2026-01-10"], dates
assert text.index("<!-- sid:existing-anchor -->") > text.index("<!-- sid:%s -->" % sys.argv[2])
assert text.count("<!-- Add entries above this line, newest first -->") == 1
marker_pos = text.index("<!-- Add entries above this line, newest first -->")
for anchor in anchors:
    assert text.index("<!-- sid:%s -->" % anchor) < marker_pos
PY
}

@test "#1176: backfill rejects malformed input with no writes" {
  local before
  before=$(rig_tree)
  run "$CASE_DIR/bin/rig" session backfill --agent claude --native-session-id bad-missing --json
  [ "$status" -eq 3 ]
  json_assert "$output" 'import json,sys; d=json.load(sys.stdin); assert d["ok"] is False and d["reason"]=="invalid_input" and d.get("no_write") is True, d'
  run backfill github bad-agent "Name"
  [ "$status" -eq 3 ]
  run backfill claude "bad native" "Name"
  [ "$status" -eq 3 ]
  run backfill opencode not-a-slug "Name"
  [ "$status" -eq 3 ]
  run backfill claude claude-bad-time "Name" "2026-03-01T09:00:00" "2026-03-01T10:30:00+00:00"
  [ "$status" -eq 3 ]
  run backfill claude claude-bad-time2 "Name" "not-a-timestamp" "2026-03-01T10:30:00+00:00"
  [ "$status" -eq 3 ]
  run backfill claude claude-bad-time3 "Name" "2026-03-01" "2026-03-02"
  [ "$status" -eq 3 ]
  run backfill claude claude-ended-before "Name" "2026-03-02T09:00:00+00:00" "2026-03-01T10:30:00+00:00"
  [ "$status" -eq 3 ]
  run backfill claude claude-bad-name "   "
  [ "$status" -eq 3 ]
  run backfill claude claude-bad-name2 $'line\nbreak'
  [ "$status" -eq 3 ]
  run backfill claude claude-bad-prov "" "2026-03-01T09:00:00+00:00" "2026-03-01T10:30:00+00:00" $'two\nlines'
  [ "$status" -eq 3 ]
  python3 -c 'import sys; print("p" * 300)' > "$BATS_TEST_TMPDIR/long-prov"
  run backfill claude claude-long-prov "Name" "2026-03-01T09:00:00+00:00" "2026-03-01T10:30:00+00:00" "$(cat "$BATS_TEST_TMPDIR/long-prov")"
  [ "$status" -eq 3 ]
  [ "$before" = "$(rig_tree)" ]
}

@test "#1176: backfill refuses an existing active or completed native binding without overwriting" {
  local bound file before output anchor
  bound=$("$CASE_DIR/bin/rig" session bind --agent claude --native-session-id existing-claude-1176 --source startup --json)
  file=$(printf '%s' "$bound" | python3 -c 'import json,sys; print(json.load(sys.stdin)["session_file"])')
  before=$(cksum "$file")
  local progress_before
  progress_before=$(cksum "$CASE_DIR/.rig/memory/PROGRESS.md")
  run backfill claude existing-claude-1176 "Duplicate work"
  [ "$status" -eq 3 ]
  json_assert "$output" 'import json,sys; d=json.load(sys.stdin); assert d["ok"] is False and d["no_write"] is True, d; assert d["reason"] in ("native_conflict","duplicate_native_id"), d'
  [ "$before" = "$(cksum "$file")" ]
  [ "$progress_before" = "$(cksum "$CASE_DIR/.rig/memory/PROGRESS.md")" ]
  [ "$(find "$CASE_DIR/.rig/memory/sessions/done" -name 'session-*.json' | wc -l | tr -d ' ')" -eq 0 ]

  # A record written by backfill also blocks a second backfill for that native ID.
  run backfill opencode ses_backfilldup1176 "First backfill"
  [ "$status" -eq 0 ]
  anchor=$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["anchor"])')
  local done_file
  done_file=$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["session_file"])')
  before=$(cksum "$done_file")
  progress_before=$(cksum "$CASE_DIR/.rig/memory/PROGRESS.md")
  run backfill opencode ses_backfilldup1176 "Second backfill"
  [ "$status" -eq 3 ]
  json_assert "$output" 'import json,sys; d=json.load(sys.stdin); assert d["ok"] is False and d["no_write"] is True, d'
  [ "$before" = "$(cksum "$done_file")" ]
  [ "$progress_before" = "$(cksum "$CASE_DIR/.rig/memory/PROGRESS.md")" ]

  # A native binding under another provider is still a collision.
  run backfill claude ses_backfilldup1176 "Cross-provider duplicate"
  [ "$status" -eq 3 ]
  json_assert "$output" 'import json,sys; d=json.load(sys.stdin); assert d["ok"] is False and d["no_write"] is True, d'
}

@test "#1176: backfill refuses archived and legacy records without writing" {
  local archived_dir before output native_hash
  archived_dir="$CASE_DIR/.rig/memory/sessions/archive/abc123/records/done"
  mkdir -p "$archived_dir"
  ARCHIVED_FILE="$archived_dir/session-20260101-archived.json" python3 - <<'PY'
import json, os
record = {
    "schema_version": 1, "anchor": "archived-anchor", "agent": "codex",
    "native": {"session_id": "archived-native-1176", "root_session_id": "archived-native-1176", "bound_at": "2026-01-01T00:00:00+00:00", "source": "startup"},
    "project": {"root_realpath": "/tmp/x", "identity": "archived-project", "worktree_realpath": "/tmp/x"},
    "created_at": "2026-01-01T00:00:00+00:00", "updated_at": "2026-01-01T01:00:00+00:00",
    "lifecycle": {"state": "complete", "last_event": "session_end", "last_event_at": "2026-01-01T01:00:00+00:00", "end_reason": "wrap"},
    "revision": 1,
}
json.dump(record, open(os.environ["ARCHIVED_FILE"], "w"))
PY
  before=$(rig_tree)
  run backfill codex archived-native-1176 "Archived collision"
  [ "$status" -eq 3 ]
  json_assert "$output" 'import json,sys; d=json.load(sys.stdin); assert d["ok"] is False and d["no_write"] is True, d'
  [ "$before" = "$(rig_tree)" ]
  rm -rf "$CASE_DIR/.rig/memory/sessions/archive"

  # A historical flat record keeps the existing legacy guard and next step.
  FLAT_FILE="$CASE_DIR/.rig/memory/sessions/session-old-flat.json" python3 - <<'PY'
import json, os
json.dump({"schema_version": 1, "anchor": "old-flat", "agent": "claude",
           "project_root": "/tmp/x", "status": "complete", "binding": "historical",
           "native_session_id_sha256_prefix": "0123456789abcdef"}, open(os.environ["FLAT_FILE"], "w"))
PY
  before=$(rig_tree)
  run backfill claude claude-with-legacy "Legacy store refusal"
  [ "$status" -eq 4 ]
  json_assert "$output" 'import json,sys; d=json.load(sys.stdin); assert d["ok"] is False and d["reason"]=="historical_flat_record" and d.get("no_write") is True, d; assert "session-old-flat.json" in d["next_step"]'
  [ "$before" = "$(rig_tree)" ]
}

@test "#1176: backfill refuses unreadable or ambiguous PROGRESS with exit 4 and no write" {
  local before
  printf '\377\376\375' > "$CASE_DIR/.rig/memory/PROGRESS.md"
  before=$(rig_tree)
  run backfill claude claude-unreadable-progress "Unreadable progress"
  [ "$status" -eq 4 ]
  json_assert "$output" 'import json,sys; d=json.load(sys.stdin); assert d["ok"] is False and d["reason"]=="progress_unreadable" and d.get("no_write") is True, d'
  [ "$before" = "$(rig_tree)" ]

  printf '<!-- Add entries above this line, newest first -->\n<!-- Add entries above this line, newest first -->\n' \
    > "$CASE_DIR/.rig/memory/PROGRESS.md"
  before=$(rig_tree)
  run backfill claude claude-ambiguous-progress "Ambiguous progress"
  [ "$status" -eq 4 ]
  json_assert "$output" 'import json,sys; d=json.load(sys.stdin); assert d["ok"] is False and d["reason"]=="marker_ambiguous" and d.get("no_write") is True, d'
  [ "$before" = "$(rig_tree)" ]
}

@test "#1176: backfill creates a valid PROGRESS log when none exists" {
  rm -f "$CASE_DIR/.rig/memory/PROGRESS.md"
  run backfill claude claude-fresh-progress "Fresh progress"
  [ "$status" -eq 0 ]
  anchor=$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["anchor"])')
  grep -Fq "<!-- sid:$anchor -->" "$CASE_DIR/.rig/memory/PROGRESS.md"
  grep -Fq "## [2026-03-01] — Fresh progress <!-- sid:$anchor -->" "$CASE_DIR/.rig/memory/PROGRESS.md"
  grep -Fq "<!-- Add entries above this line, newest first -->" "$CASE_DIR/.rig/memory/PROGRESS.md"
}

@test "#1176: backfill help and command docs describe the command and schema" {
  run "$CASE_DIR/bin/rig" session backfill --help
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: rig session backfill"* ]] || return 1
  [[ "$output" == *"--provenance"* && "$output" == *"provenance"* ]] || return 1
  [[ "$output" == *"rig-session-backfill"* || "$output" == *"done/"* ]] || return 1
  run "$CASE_DIR/bin/rig" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"rig session backfill"* ]] || return 1
  grep -Fq 'session backfill' "$BATS_TEST_DIRNAME/../templates/project/.claude/commands/rig-sessions.md"
}

#!/usr/bin/env bats
# #1215: marker ownership, legacy/project classification, and verified-merge
# post-merge adoption must not leave stale reminders trapping later sessions.

setup() {
  export CASE_DIR="$BATS_TEST_TMPDIR/project"
  mkdir -p "$CASE_DIR/bin" "$CASE_DIR/.rig/memory/sessions/done" "$CASE_DIR/.claude/hooks"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig" "$CASE_DIR/bin/rig"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-session-resolve.py" "$CASE_DIR/bin/rig-session-resolve.py"
  cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/session-start.sh" "$CASE_DIR/.claude/hooks/"
  cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/prompt-submit.sh" "$CASE_DIR/.claude/hooks/"
  cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/stop.sh" "$CASE_DIR/.claude/hooks/"
  chmod +x "$CASE_DIR/bin/rig"
  git -C "$CASE_DIR" init -q
  git -C "$CASE_DIR" checkout -q -b feat/1215
  git -C "$CASE_DIR" config user.email fixture@example.com
  git -C "$CASE_DIR" config user.name Fixture
  printf '# Snapshot\n' > "$CASE_DIR/.rig/memory/CONTEXT_SNAPSHOT.md"
  printf '# Progress\n' > "$CASE_DIR/.rig/memory/PROGRESS.md"
  touch "$CASE_DIR/.rig/memory/.permission-nudge-offered" "$CASE_DIR/.rig/memory/.handoff-suggested"
  unset RIG_SESSION_FILE RIG_SESSION_ANCHOR RIG_SESSION_PID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
}

bind() {
  "$CASE_DIR/bin/rig" session bind --agent "$1" --native-session-id "$2" --source startup --json
}

field() {
  printf '%s' "$1" | python3 -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$2"
}

json_field() {
  printf '%s' "$1" | python3 -c 'import json,sys
d=json.load(sys.stdin)
for key in sys.argv[1:]:
    d=d[key]
print(d)' "$@"
}

marker_token() {
  python3 -c 'import hashlib,pathlib,sys; p=pathlib.Path(sys.argv[1]); s=p.stat() if p.exists() else None; print(hashlib.sha256(p.read_bytes()).hexdigest()+":"+str(s.st_mtime_ns)+":"+str(s.st_ino) if s else "missing")' "$1"
}

session_start_context() {
  local agent="$1" payload="$2"
  run env RIG_AGENT="$agent" RIG_SESSION_PID=515151 bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/session-start.sh' _ "$CASE_DIR" "$payload"
  [ "$status" -eq 0 ]
  CONTEXT=""
  if [ -n "$output" ]; then
    CONTEXT=$(OUTPUT="$output" python3 -c 'import json,os; d=json.loads(os.environ["OUTPUT"]); print(d.get("hookSpecificOutput",{}).get("additionalContext") or d.get("additionalContext") or "")')
  fi
}

prompt_context() {
  local agent="$1" payload="$2"
  run env RIG_AGENT="$agent" bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/prompt-submit.sh' _ "$CASE_DIR" "$payload"
  [ "$status" -eq 0 ]
  CONTEXT=""
  if [ -n "$output" ]; then
    CONTEXT=$(OUTPUT="$output" python3 -c 'import json,os; print(json.loads(os.environ["OUTPUT"]).get("additionalContext",""))')
  fi
}

status_of_file() {
  local file="$1"
  env RIG_SESSION_FILE="$file" "$CASE_DIR/bin/rig" session obligation status --json
}

@test "#1215: Codex unscoped PROGRESS stub clear leaves only a non-blocking project reminder" {
  local bound file anchor marker observed out
  bound=$(bind codex codex-stub-1215); file=$(field "$bound" session_file); anchor=$(field "$bound" anchor)
  marker="$CASE_DIR/.rig/memory/.wrap-needed"
  run env RIG_SESSION_FILE="$file" "$CASE_DIR/bin/rig" session obligation mark --kind wrap --json
  [ "$status" -eq 0 ]
  printf '## 2026-12-26 — loose [abc123]\n_Auto-logged by post-commit hook. Expand this entry during wrap-up._\n' > "$CASE_DIR/.rig/memory/PROGRESS.md"
  observed=$(marker_token "$marker")
  run env RIG_SESSION_FILE="$file" "$CASE_DIR/bin/rig" session obligation clear --kind wrap \
    --adopt-legacy-if-marker-token "$observed" --json
  [ "$status" -eq 0 ]
  [[ "$output" == *'"legacy_preserved": true'* ]] || return 1
  [[ "$output" == *'"remaining_classification": "project"'* ]] || return 1
  [[ "$output" == *'"project_reminder_remaining": true'* ]] || return 1
  grep -Eq '^unscoped_progress=[0-9a-f]{32}$' "$marker"
  if grep -Fq "anchor=$anchor" "$marker"; then return 1; fi
  SESSION_F="$file" python3 -c 'import json,os; d=json.load(open(os.environ["SESSION_F"])); assert d["flags"]["wrap_needed"] is False and d["obligations"]["wrap"]["pending"] is False'

  out=$(status_of_file "$file")
  [[ "$out" == *'"classification": "project"'* ]] || return 1
  [[ "$out" == *'"actionable": false'* ]] || return 1

  session_start_context codex '{"source":"startup","session_id":"codex-stub-1215"}'
  [[ "$CONTEXT" != *"without running"* ]] || return 1
  prompt_context codex '{"hook_event_name":"UserPromptSubmit","session_id":"codex-stub-1215","prompt":"hi"}'
  [[ "$CONTEXT" != *"without running"* ]] || return 1

  # Once the untagged stub is expanded, the next exact wrap clears the project reminder.
  printf '## 2026-12-26 — expanded entry\n' > "$CASE_DIR/.rig/memory/PROGRESS.md"
  observed=$(marker_token "$marker")
  run env RIG_SESSION_FILE="$file" "$CASE_DIR/bin/rig" session obligation clear --kind wrap \
    --adopt-legacy-if-marker-token "$observed" --json
  [ "$status" -eq 0 ]
  [[ "$output" == *'"remaining_classification": "none"'* ]] || return 1
  [ ! -e "$marker" ]
}

@test "#1215: Codex SessionEnd with an untagged stub writes only a non-blocking project marker" {
  local bound marker
  bound=$(bind codex codex-stop-1215)
  marker="$CASE_DIR/.rig/memory/.wrap-needed"
  printf '## 2026-12-26 — untagged [abc123]\n_Auto-logged by post-commit hook. Expand this entry during wrap-up._\n' > "$CASE_DIR/.rig/memory/PROGRESS.md"
  run env RIG_AGENT=codex RIG_SESSION_LOG="$BATS_TEST_TMPDIR/stop.log" \
    bash -c 'cd "$1" && printf "%s" "{\"source\":\"logout\",\"session_id\":\"codex-stop-1215\"}" | bash .claude/hooks/stop.sh' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  grep -Eq '^unscoped_progress=[0-9a-f]{32}$' "$marker"
  if grep -Fq 'anchor=' "$marker"; then return 1; fi
  session_start_context codex '{"source":"startup","session_id":"codex-stop-1215"}'
  [[ "$CONTEXT" != *"without running"* ]] || return 1
}

@test "#1215: status classifies wrap ownership, legacy, and project reminders consistently" {
  local bound file out marker
  bound=$(bind claude claude-status-1215); file=$(field "$bound" session_file); anchor=$(field "$bound" anchor)
  marker="$CASE_DIR/.rig/memory/.wrap-needed"
  out=$(status_of_file "$file")
  [[ "$out" == *'"classification": "none"'* ]] || return 1

  printf 'anchor=%s\n' "$anchor" > "$marker"
  out=$(status_of_file "$file")
  [[ "$out" == *'"classification": "current"'* ]] || return 1
  [[ "$out" == *'"actionable": true'* ]] || return 1

  printf 'anchor=11111111-2222-3333-4444-555555555555\n' > "$marker"
  out=$(status_of_file "$file")
  [[ "$out" == *'"classification": "other"'* ]] || return 1
  [[ "$out" == *'"actionable": false'* ]] || return 1

  printf 'unscoped_progress=abc123\n' > "$marker"
  out=$(status_of_file "$file")
  [[ "$out" == *'"classification": "project"'* ]] || return 1
  [[ "$out" == *'"actionable": false'* ]] || return 1

  : > "$marker"
  out=$(status_of_file "$file")
  [[ "$out" == *'"classification": "legacy"'* ]] || return 1
  [[ "$out" == *'"actionable": true'* ]] || return 1

  printf 'unscoped_legacy=abc123\n' > "$marker"
  out=$(status_of_file "$file")
  [[ "$out" == *'"classification": "legacy"'* ]] || return 1
  [[ "$out" == *'"actionable": true'* ]] || return 1

  # --kind filters the status contract to the requested marker.
  out=$(env RIG_SESSION_FILE="$file" "$CASE_DIR/bin/rig" session obligation status --kind wrap --json)
  printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["kind"]=="wrap" and "wrap" in d and "post_merge" not in d'
  out=$(env RIG_SESSION_FILE="$file" "$CASE_DIR/bin/rig" session obligation status --kind post-merge --json)
  printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["kind"]=="post-merge" and "post_merge" in d and "wrap" not in d'
}

@test "#1215: other-session wrap marker stays untouched and does not warn; brain uses status contract" {
  local one two file_one anchor_two marker before
  one=$(bind claude other-one-1215); two=$(bind claude other-two-1215)
  file_one=$(field "$one" session_file); anchor_two=$(field "$two" anchor)
  marker="$CASE_DIR/.rig/memory/.wrap-needed"
  run env RIG_SESSION_FILE="$(field "$two" session_file)" "$CASE_DIR/bin/rig" session obligation mark --kind wrap --json
  [ "$status" -eq 0 ]
  before=$(cksum "$marker")
  run env RIG_SESSION_FILE="$file_one" "$CASE_DIR/bin/rig" session obligation clear --kind wrap --json
  [ "$status" -eq 0 ]
  [[ "$output" == *'"scoped_noop": true'* ]] || return 1
  [ "$before" = "$(cksum "$marker")" ]
  grep -Fxq "anchor=$anchor_two" "$marker"
  session_start_context claude '{"source":"startup","session_id":"other-one-1215"}'
  [[ "$CONTEXT" != *"without running"* ]] || return 1
  prompt_context claude '{"hook_event_name":"UserPromptSubmit","session_id":"other-one-1215","prompt":"hi"}'
  [[ "$CONTEXT" != *"without running"* ]] || return 1

  for brain in templates/global/CLAUDE.md templates/global/rig/global.md templates/project/CLAUDE.md; do
    grep -Fq 'session obligation status --json' "$BATS_TEST_DIRNAME/../$brain"
    if grep -Fq 'wrap-needed` exists' "$BATS_TEST_DIRNAME/../$brain"; then return 1; fi
    if grep -Fq 'post-merge-pending` exists' "$BATS_TEST_DIRNAME/../$brain"; then return 1; fi
  done
}

@test "#1215: legacy wrap clear refusal reports classification and recovery; explicit adoption preserves other anchors" {
  local bound file marker out before
  bound=$(bind claude legacy-1215); file=$(field "$bound" session_file)
  marker="$CASE_DIR/.rig/memory/.wrap-needed"
  printf 'anchor=other-session\nunscoped_legacy=abc123\n' > "$marker"
  before=$(cksum "$marker")
  run env RIG_SESSION_FILE="$file" "$CASE_DIR/bin/rig" session obligation clear --kind wrap --json
  [ "$status" -eq 3 ]
  [[ "$output" == *legacy_adoption_required* ]] || return 1
  [[ "$output" == *'"classification": "legacy"'* ]] || return 1
  [[ "$output" == *'--adopt-legacy'* ]] || return 1
  [ "$before" = "$(cksum "$marker")" ]
  run env RIG_SESSION_FILE="$file" "$CASE_DIR/bin/rig" session obligation clear --kind wrap --adopt-legacy --json
  [ "$status" -eq 0 ]
  grep -Fxq 'anchor=other-session' "$marker"
  if grep -Fq 'unscoped_legacy=' "$marker"; then return 1; fi
  out=$(status_of_file "$file")
  [[ "$out" == *'"classification": "other"'* ]] || return 1
}

@test "#1215: post-merge other-owner marker refuses without adoption, adopts with repair, and surfaces reason" {
  local one two file_one file_two anchor_one anchor_two marker sha
  one=$(bind claude merge-owner-1215); two=$(bind claude merge-current-1215)
  file_one=$(field "$one" session_file); file_two=$(field "$two" session_file)
  anchor_one=$(field "$one" anchor); anchor_two=$(field "$two" anchor)
  marker="$CASE_DIR/.rig/memory/.post-merge-pending"
  sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  run env RIG_SESSION_FILE="$file_one" "$CASE_DIR/bin/rig" session obligation mark --kind post-merge --merge-sha "$sha" --json
  [ "$status" -eq 0 ]
  run env RIG_SESSION_FILE="$file_two" "$CASE_DIR/bin/rig" session obligation clear --kind post-merge --merge-sha "$sha" --json
  [ "$status" -eq 3 ]
  [[ "$output" == *marker_owner_mismatch* ]] || return 1
  [[ "$output" == *'--adopt-other-owner'* ]] || return 1
  grep -Fxq "anchor=$anchor_one" "$marker"
  SESSION_F="$file_one" python3 -c 'import json,os; assert json.load(open(os.environ["SESSION_F"]))["obligations"]["post_merge"]["pending"] is True'
  session_start_context claude '{"source":"startup","session_id":"merge-current-1215"}'
  [[ "$CONTEXT" == *"A merge landed"* ]] || return 1
  prompt_context claude '{"hook_event_name":"UserPromptSubmit","session_id":"merge-current-1215","prompt":"hi"}'
  [[ "$CONTEXT" == *"A merge landed"* ]] || return 1

  run env RIG_SESSION_FILE="$file_two" "$CASE_DIR/bin/rig" session obligation clear --kind post-merge \
    --merge-sha "$sha" --adopt-other-owner --json
  [ "$status" -eq 0 ]
  [[ "$output" == *'"owner_record_repaired": true'* ]] || return 1
  [ ! -e "$marker" ]
  SESSION_F="$file_two" OWNER="$anchor_one" SHA="$sha" python3 -c 'import json,os; d=json.load(open(os.environ["SESSION_F"])); o=d["obligations"]["post_merge"]; assert o["pending"] is False and o["merge_sha"]==os.environ["SHA"] and o["acknowledged_at"] and o["adopted_owner_anchor"]==os.environ["OWNER"]'
  SESSION_F="$file_one" OWNER="$anchor_two" SHA="$sha" python3 -c 'import json,os; d=json.load(open(os.environ["SESSION_F"])); o=d["obligations"]["post_merge"]; assert o["pending"] is False and d["flags"]["post_merge_pending"] is False and o["acknowledged_by_anchor"]==os.environ["OWNER"] and o["merge_sha"]==os.environ["SHA"]'
  session_start_context claude '{"source":"startup","session_id":"merge-current-1215"}'
  [[ "$CONTEXT" != *"A merge landed"* ]] || return 1
}

@test "#1215: verified later merge adopts a proven older marker; newer or unverified markers refuse visibly" {
  local one two file_one file_two anchor_one marker old_sha new_sha
  marker="$CASE_DIR/.rig/memory/.post-merge-pending"
  git -C "$CASE_DIR" commit -q --allow-empty -m init
  git -C "$CASE_DIR" checkout -q -b feat/old
  git -C "$CASE_DIR" commit -q --allow-empty -m old
  git -C "$CASE_DIR" checkout -q -
  git -C "$CASE_DIR" merge -q --no-ff feat/old -m 'Merge pull request #1 from example/old' -m 'old merge'
  old_sha=$(git -C "$CASE_DIR" rev-parse HEAD)
  git -C "$CASE_DIR" checkout -q -b feat/new
  git -C "$CASE_DIR" commit -q --allow-empty -m new
  git -C "$CASE_DIR" checkout -q -
  git -C "$CASE_DIR" merge -q --no-ff feat/new -m 'Merge pull request #2 from example/new' -m 'new merge'
  new_sha=$(git -C "$CASE_DIR" rev-parse HEAD)

  one=$(bind claude stale-owner-1215); two=$(bind claude stale-current-1215)
  file_one=$(field "$one" session_file); file_two=$(field "$two" session_file)
  anchor_one=$(field "$one" anchor)
  run env RIG_SESSION_FILE="$file_one" "$CASE_DIR/bin/rig" session obligation mark --kind post-merge --merge-sha "$old_sha" --json
  [ "$status" -eq 0 ]
  grep -Fxq "merge_sha=$old_sha" "$marker"

  run env RIG_SESSION_FILE="$file_two" "$CASE_DIR/bin/rig" session obligation clear --kind post-merge --merge-sha "$new_sha" --json
  [ "$status" -eq 3 ]
  [[ "$output" == *merge_mismatch* ]] || return 1
  [[ "$output" == *'"relation": "older"'* ]] || return 1
  [[ "$output" == *'--adopt-stale'* ]] || return 1
  grep -Fxq "merge_sha=$old_sha" "$marker"

  run env RIG_SESSION_FILE="$file_two" "$CASE_DIR/bin/rig" session obligation clear --kind post-merge \
    --merge-sha "$new_sha" --adopt-stale --json
  [ "$status" -eq 0 ]
  [[ "$output" == *'"adopted_stale_marker": true'* ]] || return 1
  [[ "$output" == *'"owner_record_repaired": true'* ]] || return 1
  [ ! -e "$marker" ]
  SESSION_F="$file_two" OLD="$old_sha" NEW="$new_sha" OWNER="$anchor_one" python3 -c 'import json,os; d=json.load(open(os.environ["SESSION_F"])); o=d["obligations"]["post_merge"]; assert o["pending"] is False and o["merge_sha"]==os.environ["NEW"] and o["adopted_stale_marker"]["merge_sha"]==os.environ["OLD"] and o["adopted_owner_anchor"]==os.environ["OWNER"]'
  SESSION_F="$file_one" OLD="$old_sha" NEW="$new_sha" python3 -c 'import json,os; d=json.load(open(os.environ["SESSION_F"])); o=d["obligations"]["post_merge"]; assert o["pending"] is False and d["flags"]["post_merge_pending"] is False and o["merge_sha"]==os.environ["NEW"] and o["superseded_by_merge_sha"]==os.environ["NEW"] and o["superseded_marker_merge_sha"]==os.environ["OLD"]'
  # The repaired owner can still complete with the superseding merge SHA.
  run env RIG_SESSION_FILE="$file_one" "$CASE_DIR/bin/rig" session-name set --final --complete \
    --post-merge-ack-sha="$new_sha" 'stale owner completed'
  [ "$status" -eq 0 ]

  # A marker for a newer merge cannot be adopted by an older verified SHA.
  printf 'merge_sha=%s\nmerged_at=2026-12-26T00:00:00Z\nanchor=\n' "$new_sha" > "$marker"
  run env RIG_SESSION_FILE="$file_two" "$CASE_DIR/bin/rig" session obligation clear --kind post-merge \
    --merge-sha "$old_sha" --adopt-stale --json
  [ "$status" -eq 3 ]
  [[ "$output" == *marker_newer_than_verified_merge* ]] || return 1
  grep -Fxq "merge_sha=$new_sha" "$marker"

  # An unproven SHA is refused rather than silently deleted.
  printf 'merge_sha=badc0debadc0debadc0debadc0debadc0debadc\nmerged_at=2026-12-26T00:00:00Z\nanchor=\n' > "$marker"
  run env RIG_SESSION_FILE="$file_two" "$CASE_DIR/bin/rig" session obligation clear --kind post-merge \
    --merge-sha "$new_sha" --adopt-stale --json
  [ "$status" -eq 3 ]
  [[ "$output" == *stale_adoption_unverified* ]] || return 1
  [ -e "$marker" ]

  rm "$marker"
  run env RIG_SESSION_FILE="$file_two" "$CASE_DIR/bin/rig" session obligation clear --kind post-merge --merge-sha "$new_sha" --json
  [ "$status" -eq 3 ]
  [[ "$output" == *merge_mismatch* ]] || return 1
  [[ "$output" == *'status --json'* ]] || return 1
}

@test "#1215: abbreviated same-merge SHA is not treated as stale and still enforces other-owner adoption" {
  local one two file_one file_two anchor_one marker sha short out
  git -C "$CASE_DIR" commit -q --allow-empty -m base
  sha=$(git -C "$CASE_DIR" rev-parse HEAD); short="${sha:0:7}"
  one=$(bind claude short-owner-1215); two=$(bind claude short-current-1215)
  file_one=$(field "$one" session_file); file_two=$(field "$two" session_file)
  anchor_one=$(field "$one" anchor)
  marker="$CASE_DIR/.rig/memory/.post-merge-pending"
  run env RIG_SESSION_FILE="$file_one" "$CASE_DIR/bin/rig" session obligation mark --kind post-merge --merge-sha "$sha" --json
  [ "$status" -eq 0 ]
  printf 'merge_sha=%s\nmerged_at=2026-12-26T00:00:00Z\nanchor=%s\n' "$short" "$anchor_one" > "$marker"

  out=$(env RIG_SESSION_FILE="$file_two" "$CASE_DIR/bin/rig" session obligation status --merge-sha "$sha" --json)
  [[ "$out" == *'"relation": "same"'* ]] || return 1
  [[ "$out" == *'"owner": "other"'* ]] || return 1

  run env RIG_SESSION_FILE="$file_two" "$CASE_DIR/bin/rig" session obligation clear --kind post-merge \
    --merge-sha "$sha" --adopt-stale --json
  [ "$status" -eq 3 ]
  [[ "$output" == *marker_owner_mismatch* ]] || return 1
  [[ "$output" == *'"relation": "same"'* ]] || return 1
  grep -Fxq "merge_sha=$short" "$marker"

  run env RIG_SESSION_FILE="$file_two" "$CASE_DIR/bin/rig" session obligation clear --kind post-merge \
    --merge-sha "$sha" --adopt-other-owner --json
  [ "$status" -eq 0 ]
  [ ! -e "$marker" ]
  SESSION_F="$file_one" SHA="$sha" python3 -c 'import json,os; d=json.load(open(os.environ["SESSION_F"])); o=d["obligations"]["post_merge"]; assert o["pending"] is False and o["merge_sha"]==os.environ["SHA"] and d["flags"]["post_merge_pending"] is False'
}

@test "#1215: status classifies post-merge owner and verified merge relation" {
  local bound file out anchor marker
  bound=$(bind claude post-status-1215); file=$(field "$bound" session_file); anchor=$(field "$bound" anchor)
  marker="$CASE_DIR/.rig/memory/.post-merge-pending"
  out=$(status_of_file "$file")
  [[ "$out" == *'"classification": "none"'* ]] || return 1
  [[ "$out" == *'"pending": false'* ]] || return 1

  printf 'merge_sha=abc123\nmerged_at=2026-12-26T00:00:00Z\nanchor=%s\n' "$anchor" > "$marker"
  out=$(env RIG_SESSION_FILE="$file" "$CASE_DIR/bin/rig" session obligation status --merge-sha abc123 --json)
  [[ "$out" == *'"classification": "current"'* ]] || return 1
  [[ "$out" == *'"owner": "current"'* ]] || return 1
  [[ "$out" == *'"pending": true'* ]] || return 1
  [[ "$out" == *'"relation": "same"'* ]] || return 1

  printf 'merge_sha=abc123\nanchor=\n' > "$marker"
  out=$(status_of_file "$file")
  [[ "$out" == *'"classification": "unscoped"'* ]] || return 1
  [[ "$out" == *'"owner": "unscoped"'* ]] || return 1

  : > "$marker"
  out=$(status_of_file "$file")
  [[ "$out" == *'"classification": "legacy"'* ]] || return 1
  [[ "$out" == *'"pending": true'* ]] || return 1
  [[ "$out" == *'"valid": false'* ]] || return 1
  prompt_context claude '{"hook_event_name":"UserPromptSubmit","session_id":"post-status-1215","prompt":"hi"}'
  [[ "$CONTEXT" == *"A merge landed"* ]] || return 1
}

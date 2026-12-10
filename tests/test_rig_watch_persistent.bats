#!/usr/bin/env bats
#
# tests/test_rig_watch_persistent.bats — persistent all-open-PR watcher (#1053).
#
# /rig-watch is a persistent watcher by default: one process, every open PR
# re-read each cycle, change-only stdout, a current-state table plus an
# append-only change log, and a registry entry under $RIG_DIR/memory/.rig-watch.
# A failed check is reported, never an exit. --once keeps the scripted contract.
#
# Every assertion targets behaviour the pre-#1053 one-shot poller did not have
# (gh pr checks, --pr required, exit on first failure, no artifacts), so this
# file fails against the old command.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
WATCH="$REPO_ROOT/templates/project/.claude/commands/rig-watch.md"

extract_poller() {
  python3 - "$1" "$2" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
try:
    section = text.split("## Poller source", 1)[1]
except IndexError:
    raise SystemExit("poller section missing")
lines = section.splitlines()
start = None
for index, line in enumerate(lines):
    if line.strip() == "```bash":
        start = index + 1
        break
if start is None:
    raise SystemExit("poller fence missing")
for index in range(start, len(lines)):
    if lines[index].strip() == "```":
        pathlib.Path(sys.argv[2]).write_text("\n".join(lines[start:index]) + "\n")
        raise SystemExit(0)
raise SystemExit("unterminated poller fence")
PY
}

write_fake_gh() {
  local dir="$1"
  cat > "$dir/gh" <<'PY'
#!/usr/bin/env python3
import json
import os
import sys

args = sys.argv[1:]
calls = os.environ["WATCH_CALLS"]
with open(calls, "a") as handle:
    handle.write(" ".join(args) + "\n")
fixture = json.load(open(os.environ["WATCH_FIXTURE"]))

if args[:2] == ["pr", "list"]:
    count = sum(1 for line in open(calls) if line.startswith("pr list"))
    prs = list(fixture["prs"])
    if fixture.get("appear_after") and count > fixture["appear_after"]:
        prs.append(fixture["appear"])
    print(json.dumps([
        {"number": pr["number"], "headRefOid": pr["headRefOid"],
         "headRefName": pr.get("headRefName", "branch"),
         "isDraft": pr.get("isDraft", False),
         "labels": [{"name": label} for label in pr.get("labels", [])],
         "mergeable": pr.get("mergeable", "MERGEABLE")}
        for pr in prs
    ]))
    sys.exit(0)

path = args[1]
sha = path.split("/commits/", 1)[1].split("/", 1)[0]
candidates = list(fixture["prs"])
if fixture.get("appear"):
    candidates.append(fixture["appear"])
pr = next((item for item in candidates if item["headRefOid"] == sha), None)
if pr is None:
    print("unknown sha " + sha, file=sys.stderr)
    sys.exit(2)

counter = os.path.join(os.environ["WATCH_STATE"], "count.%s" % pr["number"])
n = int(open(counter).read()) if os.path.exists(counter) else 0
n += 1
with open(counter, "w") as handle:
    handle.write(str(n))
states = pr.get("states") or ["pass"]
state = states[min(n - 1, len(states) - 1)]

if "/status" in path:
    status = ("success" if state in ("pass", "status-pass")
              else "failure" if state in ("fail", "status-fail")
              else "pending")
    statuses = [] if status == "pending" else [{"state": status}]
    print(json.dumps({"state": status, "statuses": statuses}))
    sys.exit(0)

if state in ("status-pass", "status-fail"):
    print(json.dumps({"total_count": 0, "check_runs": []}))
elif state == "pass":
    print(json.dumps({"total_count": 2, "check_runs": [
        {"name": "tests", "status": "completed", "conclusion": "success"},
        {"name": "lint", "status": "completed", "conclusion": "success"}]}))
elif state == "fail":
    print(json.dumps({"total_count": 2, "check_runs": [
        {"name": "tests", "status": "completed", "conclusion": "success"},
        {"name": "lint", "status": "completed", "conclusion": "failure"}]}))
else:
    print(json.dumps({"total_count": 1, "check_runs": [
        {"name": "tests", "status": "in_progress", "conclusion": None}]}))
PY
  chmod +x "$dir/gh"
}

setup() {
  TEST_ROOT="$BATS_TEST_TMPDIR/watch"
  FAKE_BIN="$TEST_ROOT/fake-bin"
  RIG_DIR="$TEST_ROOT/rig"
  WATCH_STATE="$TEST_ROOT/state"
  POLLER="$TEST_ROOT/poller.sh"
  mkdir -p "$FAKE_BIN" "$RIG_DIR/memory/.rig-watch" "$WATCH_STATE"
  extract_poller "$WATCH" "$POLLER"
  chmod +x "$POLLER"
  write_fake_gh "$FAKE_BIN"
  export WATCH_CALLS="$TEST_ROOT/calls"
  export WATCH_FIXTURE="$TEST_ROOT/fixture.json"
  export WATCH_STATE
  export RIG_WATCH_RIG_DIR="$RIG_DIR"
}

# One PR record with a zero-padded numeric head SHA so the fake can map it back.
pr_json() {
  # "$1" number, "$2" states (comma separated), remaining args extra JSON keys.
  python3 - "$@" <<'PY'
import json
import sys

number, states = sys.argv[1], sys.argv[2].split(",")
record = {
    "number": int(number),
    "headRefOid": str(number).zfill(40),
    "states": states,
}
for extra in sys.argv[3:]:
    key, value = extra.split("=", 1)
    record[key] = json.loads(value)
print(json.dumps(record))
PY
}

write_fixture() {
  # Arguments are JSON objects for the prs array; optional WATCH_APPEAR JSON and
  # WATCH_APPEAR_AFTER integer come from the environment.
  python3 - "$WATCH_FIXTURE" "$@" <<'PY'
import json
import os
import sys

fixture = {"prs": [json.loads(item) for item in sys.argv[2:]]}
appear = os.environ.get("WATCH_APPEAR")
if appear:
    fixture["appear"] = json.loads(appear)
    fixture["appear_after"] = int(os.environ.get("WATCH_APPEAR_AFTER", "1"))
json.dump(fixture, open(sys.argv[1], "w"))
PY
}

run_poller() {
  run env PATH="$FAKE_BIN:$PATH" "$POLLER" "$@"
}

wait_for_line() {
  # Bounded wait: "$1" file, "$2" literal, "$3" seconds.
  local file="$1" pattern="$2" limit="${3:-5}" i=0
  while [ "$i" -lt "$((limit * 10))" ]; do
    grep -Fq "$pattern" "$file" 2>/dev/null && return 0
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

@test "persistent: no flags discovers every open PR and writes the table" {
  write_fixture "$(pr_json 1 pass)" "$(pr_json 2 pass)" "$(pr_json 3 pass)"
  run_poller --once --interval 0 --timeout 5
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#1 pass'
  echo "$output" | grep -Fq '#2 pass'
  echo "$output" | grep -Fq '#3 pass'
  local status_file
  status_file="$(ls "$RIG_DIR"/memory/.rig-watch/status-*.md)"
  [ "$(grep -c '^| #' "$status_file")" -eq 3 ]
  grep -Fq '| #2 |' "$status_file"
  # One queue read per cycle, not one per PR.
  [ "$(grep -c '^pr list' "$WATCH_CALLS")" -eq 1 ]
}

@test "persistent: a PR opened after startup appears without a restart" {
  WATCH_APPEAR="$(pr_json 4 pass)" WATCH_APPEAR_AFTER=1 \
    write_fixture "$(pr_json 1 pass)"
  run_poller --interval 0 --idle-interval 0 --max-age 3
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#4 pass'
  # One process, one start line: the new PR was discovered in a later cycle.
  [ "$(grep -c 'start pid=' "$RIG_DIR"/memory/.rig-watch/changes-*.log)" -eq 1 ]
}

@test "persistent: a failed check is reported and the watcher keeps running" {
  write_fixture "$(pr_json 1 fail)"
  env PATH="$FAKE_BIN:$PATH" "$POLLER" --interval 1 --idle-interval 1 --max-age 4 \
    > "$TEST_ROOT/out" 2>&1 &
  local watcher=$!
  sleep 1
  kill -0 "$watcher"
  kill -TERM "$watcher"
  local code=0
  wait "$watcher" || code=$?
  [ "$code" -eq 0 ]
  grep -Fq '#1 fail - pass=1 fail=1' "$TEST_ROOT/out"
  grep -Fq 'stop signal:TERM' "$RIG_DIR"/memory/.rig-watch/changes-*.log
  ! grep -Fq 'stop max-age' "$RIG_DIR"/memory/.rig-watch/changes-*.log
}

@test "persistent: cadence is the pending interval, then the idle interval" {
  write_fixture "$(pr_json 1 pending,pass)" "$(pr_json 2 pass)"
  env PATH="$FAKE_BIN:$PATH" "$POLLER" --interval 1 --idle-interval 0 --max-age 10     > "$TEST_ROOT/out" 2>&1 &
  local watcher=$!
  local log="$RIG_DIR/memory/.rig-watch/changes-$watcher.log"
  wait_for_line "$log" 'cadence - 1s (pending)' 5
  wait_for_line "$log" 'cadence - 0s (terminal)' 5
  kill -TERM "$watcher"
  local code=0
  wait "$watcher" || code=$?
  [ "$code" -eq 0 ]
}

@test "persistent: registers under the session anchor and stops on SIGTERM" {
  write_fixture "$(pr_json 1 pass)"
  env PATH="$FAKE_BIN:$PATH" RIG_WATCH_ANCHOR="session-anchor-abc" \
    "$POLLER" --interval 1 --idle-interval 1 > "$TEST_ROOT/out" 2>&1 &
  local watcher=$!
  sleep 1
  local entry="$RIG_DIR/memory/.rig-watch/$watcher.json"
  [ -f "$entry" ]
  python3 - "$entry" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1]))
assert data["pid"] > 0
assert data["anchor"] == "session-anchor-abc", data
assert data["queue"] == "all-open", data
assert data["status_file"].endswith(".md"), data
assert data["log_file"].endswith(".log"), data
PY
  kill -TERM "$watcher"
  local code=0
  wait "$watcher" || code=$?
  [ "$code" -eq 0 ]
  [ ! -e "$entry" ]
  grep -Fq 'stopped (signal:TERM)' "$RIG_DIR"/memory/.rig-watch/status-*.md
  grep -Fq 'stop signal:TERM' "$RIG_DIR"/memory/.rig-watch/changes-*.log
}

@test "persistent: a dead registry entry is cleaned and a live foreign one kept" {
  write_fixture "$(pr_json 1 pass)"
  printf '{"pid": 999999, "anchor": "dead-session"}\n' \
    > "$RIG_DIR/memory/.rig-watch/999999.json"
  printf '{"pid": %d, "anchor": "other-live-session"}\n' "$$" \
    > "$RIG_DIR/memory/.rig-watch/$$.json"
  local foreign_anchor
  foreign_anchor="$(cat "$RIG_DIR/memory/.rig-watch/$$.json")"
  env PATH="$FAKE_BIN:$PATH" "$POLLER" --interval 1 --idle-interval 1 \
    > "$TEST_ROOT/out" 2>&1 &
  local watcher=$!
  sleep 1
  [ ! -e "$RIG_DIR/memory/.rig-watch/999999.json" ]
  grep -Fq 'removed stale registry 999999.json' \
    "$RIG_DIR"/memory/.rig-watch/changes-*.log
  [ -f "$RIG_DIR/memory/.rig-watch/$$.json" ]
  [ "$(cat "$RIG_DIR/memory/.rig-watch/$$.json")" = "$foreign_anchor" ]
  kill -TERM "$watcher"
  local code=0
  wait "$watcher" || code=$?
  [ "$code" -eq 0 ]
}

@test "once: exit 0 when green, 1 on a failure, 2 on timeout, 64 on usage" {
  write_fixture "$(pr_json 1 pass)"
  run_poller --once --interval 0 --timeout 5
  [ "$status" -eq 0 ]

  write_fixture "$(pr_json 1 fail)"
  run_poller --once --interval 0 --timeout 5
  [ "$status" -eq 1 ]

  write_fixture "$(pr_json 1 pending)"
  run_poller --once --interval 1 --timeout 1
  [ "$status" -eq 2 ]
  echo "$output" | grep -Fq 'timeout after 1s'

  run_poller --pr 1 --bogus
  [ "$status" -eq 64 ]
}

@test "status: an empty check-runs set falls back to commit status" {
  write_fixture "$(pr_json 1 status-pass)"
  run_poller --once --interval 0 --timeout 5
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#1 pass - success=1'
}

@test "parity: generated Codex and OpenCode surfaces carry the all-open default" {
  local out="$BATS_TEST_TMPDIR/generated"
  mkdir -p "$out"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$out/codex" --base-branch main "$WATCH"
  [ "$status" -eq 0 ]
  run python3 "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$out/opencode" --base-branch main "$WATCH"
  [ "$status" -eq 0 ]
  grep -Fq 'persistent watcher over every open PR' \
    "$out/codex/rig-watch/references/command.md"
  grep -Fq 'persistent watcher over every open PR' "$out/opencode/rig-watch.md"
  grep -Fq 'RIG_DIR/memory/.rig-watch' "$out/opencode/rig-watch.md"
}

@test "doctor: orphaned watcher entries are an advisory, never a failure" {
  python3 - "$REPO_ROOT/templates/project/bin/rig" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
assert 'check("rig_watch_registry"' in text
start = text.index('check("rig_watch_registry"')
block = text[start - 400:start + 1200]
assert "orphaned watcher" in block
assert "state=ADVISORY" in block
assert "dead pid" in block
PY
}

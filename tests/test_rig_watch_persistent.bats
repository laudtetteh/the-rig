#!/usr/bin/env bats
#
# tests/test_rig_watch_persistent.bats — persistent all-open-PR watcher (#1053).
#
# /rig-watch-ci is a persistent watcher by default: one process, every open PR
# re-read each cycle, change-only stdout, a current-state table plus an
# append-only change log, and a registry entry under $RIG_DIR/memory/.rig-watch.
# A failed check is reported, never an exit. --once keeps the scripted contract.
#
# Every assertion targets behaviour the pre-#1053 one-shot poller did not have
# (gh pr checks, --pr required, exit on first failure, no artifacts), so this
# file fails against the old command.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
WATCH="$REPO_ROOT/templates/project/.claude/commands/rig-watch-ci.md"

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
import time
import urllib.parse

args = sys.argv[1:]
calls = os.environ["WATCH_CALLS"]
with open(calls, "a") as handle:
    handle.write(" ".join(args) + "\n")
fixture = json.load(open(os.environ["WATCH_FIXTURE"]))
slow = float(os.environ.get("WATCH_SLOW", "0"))
if slow:
    time.sleep(slow)

if args[:2] == ["pr", "list"]:
    count = sum(1 for line in open(calls) if line.startswith("pr list"))
    if count <= int(fixture.get("queue_failures", 0)):
        print("gh: HTTP 403: Resource not accessible", file=sys.stderr)
        sys.exit(1)
    prs = list(fixture["prs"])
    if fixture.get("appear_after") and count > fixture["appear_after"]:
        prs.append(fixture["appear"])
    print(json.dumps([
        {"number": pr["number"], "headRefOid": pr["headRefOid"],
         "headRefName": pr.get("headRefName", "branch-" + str(pr["number"])),
         "isDraft": pr.get("isDraft", False),
         "labels": [{"name": label} for label in pr.get("labels", [])],
         "mergeable": pr.get("mergeable", "MERGEABLE")}
        for pr in prs
    ]))
    sys.exit(0)

path = args[1]
sha = path.split("/commits/", 1)[1].split("/", 1)[0]
query = urllib.parse.parse_qs(urllib.parse.urlparse(path).query)
page = int(query.get("page", ["1"])[0])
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


def run(name, conclusion=None, status="completed", run_id=1,
        started="2026-12-10T10:00:00Z"):
    return {"name": name, "status": status, "conclusion": conclusion,
            "id": run_id, "started_at": started}


if state == "superseded":
    # Same check name, old failure then a newer success. Only the newest counts.
    print(json.dumps({"total_count": 2, "check_runs": [
        run("tests", "failure", run_id=1, started="2026-12-10T10:00:00Z"),
        run("tests", "success", run_id=2, started="2026-12-10T11:00:00Z")]}))
elif state == "skipped":
    print(json.dumps({"total_count": 1, "check_runs": [run("docs", "skipped")]}))
elif state == "mixed-skip":
    print(json.dumps({"total_count": 2, "check_runs": [
        run("tests", "success"), run("docs", "neutral")]}))
elif state == "truncated":
    print(json.dumps({"total_count": 1000, "check_runs": [
        run("job-%d" % i, "success", run_id=i) for i in range(100)]}))
elif state == "paged":
    if page == 1:
        print(json.dumps({"total_count": 150, "check_runs": [
            run("job-%d" % i, "success", run_id=i) for i in range(100)]}))
    else:
        print(json.dumps({"total_count": 150, "check_runs": [
            run("job-%d" % i, "success", run_id=i) for i in range(100, 150)]}))
elif state in ("status-pass", "status-fail"):
    print(json.dumps({"total_count": 0, "check_runs": []}))
elif state == "pass":
    print(json.dumps({"total_count": 2, "check_runs": [
        run("tests", "success"), run("lint", "success")]}))
elif state == "fail":
    print(json.dumps({"total_count": 2, "check_runs": [
        run("tests", "success"), run("lint", "failure")]}))
else:
    print(json.dumps({"total_count": 1, "check_runs": [
        run("tests", status="in_progress")]}))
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
    grep -Fq -- "$pattern" "$file" 2>/dev/null && return 0
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

extract_bash_block() {
  # "$1" source file, "$2" token the block must contain, "$3" output file.
  python3 - "$1" "$2" "$3" <<'PY'
import pathlib
import sys

lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
token = sys.argv[2]
for index, line in enumerate(lines):
    if not line.strip().startswith("```bash"):
        continue
    end = index + 1
    while end < len(lines) and lines[end].strip() != "```":
        end += 1
    block = "\n".join(lines[index + 1:end])
    if token in block:
        pathlib.Path(sys.argv[3]).write_text(block + "\n")
        raise SystemExit(0)
raise SystemExit("block containing %r not found" % token)
PY
}

spawn_orphan_sleep() {
  # "$1" pidfile. Double-fork so the sleep is reparented and reaped by init,
  # which lets kill -0 observe the death the way wrap's own check does.
  ( sleep 60 & echo "$!" > "$1" ) >/dev/null 2>&1 &
  local i=0
  while [ ! -s "$1" ] && [ "$i" -lt 50 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -s "$1" ]
}

teardown() {
  # A failing assertion must not leave a poller or a test sleep running.
  pkill -f "$TEST_ROOT/poller.sh" 2>/dev/null || true
  local file pid
  for file in "$TEST_ROOT"/*.pid; do
    [ -s "$file" ] || continue
    pid="$(cat "$file")"
    kill -TERM "$pid" 2>/dev/null || true
  done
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
  env PATH="$FAKE_BIN:$PATH" "$POLLER" --interval 0 --idle-interval 0 --max-age 30 \
    > "$TEST_ROOT/out" 2>&1 &
  local watcher=$!
  local log="$RIG_DIR/memory/.rig-watch/changes-$watcher.log"
  wait_for_line "$TEST_ROOT/out" '#4 pass' 10
  kill -TERM "$watcher"
  local code=0
  wait "$watcher" || code=$?
  [ "$code" -eq 0 ]
  # One process, one start line: the new PR was discovered in a later cycle.
  [ "$(grep -c 'start pid=' "$log")" -eq 1 ]
}

@test "persistent: a failed check is reported and the watcher keeps running" {
  write_fixture "$(pr_json 1 fail)"
  env PATH="$FAKE_BIN:$PATH" "$POLLER" --interval 1 --idle-interval 1 --max-age 30 \
    > "$TEST_ROOT/out" 2>&1 &
  local watcher=$!
  local log="$RIG_DIR/memory/.rig-watch/changes-$watcher.log"
  wait_for_line "$log" '#1 fail - pass=1 fail=1' 10
  kill -0 "$watcher"
  kill -TERM "$watcher"
  local code=0
  wait "$watcher" || code=$?
  [ "$code" -eq 0 ]
  grep -Fq '#1 fail - pass=1 fail=1' "$TEST_ROOT/out"
  grep -Fq 'stop signal:TERM' "$RIG_DIR"/memory/.rig-watch/changes-*.log
  if grep -Fq 'stop max-age' "$RIG_DIR"/memory/.rig-watch/changes-*.log; then
    return 1
  fi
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
  local entry="$RIG_DIR/memory/.rig-watch/$watcher.json"
  local i=0
  while [ ! -f "$entry" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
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
  local i=0
  while [ -e "$RIG_DIR/memory/.rig-watch/999999.json" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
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
    "$out/codex/rig-watch-ci/references/command.md"
  grep -Fq 'persistent watcher over every open PR' "$out/opencode/rig-watch-ci.md"
  grep -Fq 'RIG_DIR/memory/.rig-watch' "$out/opencode/rig-watch-ci.md"
}

@test "doctor: cleans dead watcher entries and reports them as an advisory" {
  run python3 - "$REPO_ROOT/templates/project/bin/rig" "$BATS_TEST_TMPDIR" <<'PY'
import json
import os
import pathlib
import sys
import tempfile

text = pathlib.Path(sys.argv[1]).read_text()
start = text.index('watch_registry = rig / "memory" / ".rig-watch"')
stop = text.index(
    'check("rig_watch_registry", True, "no watcher registry", state=SKIPPED)',
    start)
stop = text.index("\n", stop) + 1
code = text[start:stop]

root = pathlib.Path(tempfile.mkdtemp(dir=sys.argv[2]))
registry = root / "memory" / ".rig-watch"
registry.mkdir(parents=True)
dead = registry / "999999.json"
dead.write_text(json.dumps({"pid": 999999, "anchor": "dead"}))
live = registry / ("%d.json" % os.getpid())
live.write_text(json.dumps({"pid": os.getpid(), "anchor": "live"}))
unreadable = registry / "broken.json"
unreadable.write_text("not json")
checks = []


def check(name, ok, detail, fix=None, state=None):
    checks.append({"name": name, "state": state, "detail": detail})


namespace = {
    "rig": root,
    "os": os,
    "json": json,
    "read": lambda path: pathlib.Path(path).read_text(),
    "check": check,
    "ADVISORY": "advisory",
    "SKIPPED": "skipped",
}
exec(code, namespace)
assert not dead.exists(), "doctor must clean a dead-pid entry"
assert live.exists(), "doctor must never remove a live entry"
assert unreadable.exists(), "doctor must not delete an entry it cannot parse"
assert checks and checks[0]["state"] == "advisory", checks
assert "removed 1 orphaned watcher entry (dead pid)" in checks[0]["detail"], checks
assert "1 unreadable watcher entry left in place" in checks[0]["detail"], checks
PY
  [ "$status" -eq 0 ]
}
@test "dedupe: only the newest attempt per check name is classified" {
  write_fixture "$(pr_json 1 superseded)"
  run_poller --once --interval 0 --timeout 5
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#1 pass - pass=1'
}

@test "skipping: neutral and skipped are reported, never green" {
  write_fixture "$(pr_json 1 skipped)"
  run_poller --once --interval 1 --timeout 1
  [ "$status" -eq 2 ]
  echo "$output" | grep -Fq '#1 skipping - skipping=1'

  write_fixture "$(pr_json 1 mixed-skip)"
  run_poller --once --interval 1 --timeout 1
  [ "$status" -eq 2 ]
  echo "$output" | grep -Fq '#1 skipping - pass=1 skipping=1'
}

@test "pagination: pages are followed and a truncated list is an error" {
  : > "$WATCH_CALLS"
  write_fixture "$(pr_json 1 paged)"
  run_poller --once --interval 0 --timeout 5
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#1 pass - pass=150'
  [ "$(grep -c 'check-runs' "$WATCH_CALLS")" -eq 2 ]

  : > "$WATCH_CALLS"
  write_fixture "$(pr_json 1 truncated)"
  run_poller --once --interval 0 --timeout 5
  [ "$status" -eq 1 ]
  echo "$output" | grep -Fq 'check list truncated (500 of 1000)'
}

@test "persistent: a 403 queue read is reported and retried" {
  python3 - "$WATCH_FIXTURE" <<'PY'
import json
import sys

json.dump({"queue_failures": 2, "prs": [
    {"number": 1, "headRefOid": str(1).zfill(40), "states": ["pass"]}]},
    open(sys.argv[1], "w"))
PY
  env PATH="$FAKE_BIN:$PATH" "$POLLER" --interval 0 --idle-interval 0 --max-age 30 \
    > "$TEST_ROOT/out" 2>&1 &
  local watcher=$!
  local log="$RIG_DIR/memory/.rig-watch/changes-$watcher.log"
  wait_for_line "$log" 'queue-error - gh: HTTP 403' 5
  wait_for_line "$log" '#1 pass' 5
  kill -TERM "$watcher"
  local code=0
  wait "$watcher" || code=$?
  [ "$code" -eq 0 ]
}

@test "current: only the checked-out branch's PR is watched" {
  local repo="$TEST_ROOT/repo"
  git init -q "$repo"
  git -C "$repo" -c user.email=a@b -c user.name=t commit -q --allow-empty -m init
  git -C "$repo" checkout -q -b feature-watch
  python3 - "$WATCH_FIXTURE" <<'PY'
import json
import sys

json.dump({"prs": [
    {"number": 1, "headRefOid": str(1).zfill(40), "states": ["pass"],
     "headRefName": "feature-watch"},
    {"number": 2, "headRefOid": str(2).zfill(40), "states": ["pass"],
     "headRefName": "other"}]}, open(sys.argv[1], "w"))
PY
  run env PATH="$FAKE_BIN:$PATH" bash -c \
    'cd "$1" && exec "$2" --once --current --interval 0 --timeout 5' \
    _ "$repo" "$POLLER"
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#1 pass'
  if echo "$output" | grep -Fq '#2 pass'; then return 1; fi
}

@test "persistent: a stop during a slow gh call exits well under wrap's wait" {
  write_fixture "$(pr_json 1 pass)" "$(pr_json 2 pass)" "$(pr_json 3 pass)"
  env PATH="$FAKE_BIN:$PATH" WATCH_SLOW=3 "$POLLER" --interval 1 --max-age 60 \
    > "$TEST_ROOT/out" 2>&1 &
  local watcher=$!
  local log="$RIG_DIR/memory/.rig-watch/changes-$watcher.log"
  wait_for_line "$log" 'start pid=' 10
  local signalled
  signalled="$(date +%s)"
  kill -TERM "$watcher"
  local code=0
  wait "$watcher" || code=$?
  local elapsed=$(( $(date +%s) - signalled ))
  [ "$code" -eq 0 ]
  [ "$elapsed" -lt 10 ]
  grep -Fq 'stopped (signal:TERM)' "$RIG_DIR"/memory/.rig-watch/status-*.md
}

@test "bounds: --max-age 0 disables the bound" {
  write_fixture "$(pr_json 1 pass)"
  env PATH="$FAKE_BIN:$PATH" "$POLLER" --interval 1 --max-age 0 \
    > "$TEST_ROOT/out" 2>&1 &
  local watcher=$!
  sleep 2
  kill -0 "$watcher"
  kill -TERM "$watcher"
  local code=0
  wait "$watcher" || code=$?
  [ "$code" -eq 0 ]
}

@test "max-age: expiry is recorded as a bound, not as a crash" {
  write_fixture "$(pr_json 1 pass)"
  run_poller --interval 1 --idle-interval 1 --max-age 2
  [ "$status" -eq 0 ]
  grep -Fq 'stop max-age reached (2s) kind=max-age' \
    "$RIG_DIR"/memory/.rig-watch/changes-*.log
  grep -Fq -- '- stop-reason: max-age' \
    "$RIG_DIR"/memory/.rig-watch/status-*.md
  # A clean bound stop removes its registry entry, leaving the artifact pair.
  [ "$(find "$RIG_DIR/memory/.rig-watch" -name '*.json' | wc -l | tr -d ' ')" -eq 0 ]
}

@test "max-age: a killed watcher leaves no stop record, so a crash is distinguishable" {
  write_fixture "$(pr_json 1 pass)"
  env PATH="$FAKE_BIN:$PATH" "$POLLER" --interval 1 --max-age 60 \
    > "$TEST_ROOT/out" 2>&1 &
  local watcher=$!
  local entry="$RIG_DIR/memory/.rig-watch/$watcher.json"
  local i=0
  # Registration and the first status write both land before the first cycle.
  while { [ ! -f "$entry" ] || [ ! -f "$RIG_DIR/memory/.rig-watch/status-$watcher.md" ]; } \
    && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -f "$entry" ]
  kill -KILL "$watcher" 2>/dev/null || true
  wait "$watcher" 2>/dev/null || true
  if grep -Fq 'kind=' "$RIG_DIR/memory/.rig-watch/changes-$watcher.log"; then
    return 1
  fi
  if grep -Fq -- '- stop-reason:' \
    "$RIG_DIR/memory/.rig-watch/status-$watcher.md"; then
    return 1
  fi
  # The crash also leaves the registry entry behind for the liveness check.
  [ -f "$entry" ]
}

@test "status: the review column shows the status label, and the start cadence reads pending" {
  write_fixture "$(pr_json 1 pass 'labels=["status: reviewed","ci:full"]')"
  run_poller --once --interval 0 --timeout 5
  [ "$status" -eq 0 ]
  local status_file
  status_file="$(ls "$RIG_DIR"/memory/.rig-watch/status-*.md)"
  grep -Fq '| status: reviewed |' "$status_file"
  if grep -Fq 'ci:full' "$status_file"; then return 1; fi

  rm -f "$RIG_DIR"/memory/.rig-watch/status-*.md
  env PATH="$FAKE_BIN:$PATH" WATCH_SLOW=30 "$POLLER" --interval 1 --max-age 30 \
    > "$TEST_ROOT/out" 2>&1 &
  local watcher=$!
  status_file="$RIG_DIR/memory/.rig-watch/status-$watcher.md"
  wait_for_line "$status_file" '- state: starting' 10
  grep -Fq -- '- cadence: pending' "$status_file"
  kill -TERM "$watcher"
  local code=0
  wait "$watcher" || code=$?
  [ "$code" -eq 0 ]
}

@test "wrap: stops this session's watcher, keeps another session's, removes stale entries" {
  local block="$TEST_ROOT/wrap-block.sh"
  extract_bash_block "$REPO_ROOT/templates/project/.claude/commands/rig-session-end.md" \
    'WRAP_ANCHOR="<exact anchor' "$block"
  python3 - "$block" "$RIG_DIR/memory/.rig-watch" "wrap-anchor" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text()
text = text.replace('WATCH_REGISTRY="$RIG_DIR/memory/.rig-watch"',
                    'WATCH_REGISTRY="%s"' % sys.argv[2])
text = text.replace(
    'WRAP_ANCHOR="<exact anchor from bin/rig session current --json, or empty>"',
    'WRAP_ANCHOR="%s"' % sys.argv[3])
path.write_text(text)
PY
  spawn_orphan_sleep "$TEST_ROOT/mine.pid"
  spawn_orphan_sleep "$TEST_ROOT/other.pid"
  local mine other
  mine="$(cat "$TEST_ROOT/mine.pid")"
  other="$(cat "$TEST_ROOT/other.pid")"
  printf '{"pid": %d, "anchor": "wrap-anchor", "status_file": "%s"}\n' \
    "$mine" "$TEST_ROOT/mine.md" > "$RIG_DIR/memory/.rig-watch/$mine.json"
  printf '{"pid": %d, "anchor": "other-session", "status_file": "%s"}\n' \
    "$other" "$TEST_ROOT/other.md" > "$RIG_DIR/memory/.rig-watch/$other.json"
  printf '{"pid": 999999, "anchor": "dead-session"}\n' \
    > "$RIG_DIR/memory/.rig-watch/999999.json"

  run bash "$block"
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq "stopped: $mine.json (pid $mine)"
  echo "$output" | grep -Fq "left running: $other.json (pid $other, session other-se"
  echo "$output" | grep -Fq "removed stale entries: 999999.json"
  if kill -0 "$mine" 2>/dev/null; then return 1; fi
  kill -0 "$other"
  [ ! -e "$RIG_DIR/memory/.rig-watch/$mine.json" ]
  [ -e "$RIG_DIR/memory/.rig-watch/$other.json" ]
  kill -TERM "$other" 2>/dev/null || true
}

@test "handoff: reports a live watcher without signaling it" {
  local block="$TEST_ROOT/handoff-block.sh"
  extract_bash_block "$REPO_ROOT/templates/project/.claude/commands/rig-handoff.md" \
    'WATCH_REGISTRY=' "$block"
  spawn_orphan_sleep "$TEST_ROOT/live.pid"
  local live
  live="$(cat "$TEST_ROOT/live.pid")"
  printf '{"pid": %d, "anchor": "abcdef123456", "status_file": "%s", "log_file": "%s"}\n' \
    "$live" "$TEST_ROOT/live.md" "$TEST_ROOT/live.log" \
    > "$RIG_DIR/memory/.rig-watch/$live.json"

  run env RIG_DIR="$RIG_DIR" bash "$block"
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq "pid $live, session abcdef12, running"
  echo "$output" | grep -Fq "$TEST_ROOT/live.md"
  kill -0 "$live"
  [ -e "$RIG_DIR/memory/.rig-watch/$live.json" ]
  kill -TERM "$live" 2>/dev/null || true
}

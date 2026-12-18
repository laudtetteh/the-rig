#!/usr/bin/env bats
#
# tests/test_rig_sweep_state.bats — /rig-loose-ends asserts SESSION_STATE.md
#
# Run with: bats tests/test_rig_sweep_state.bats
#
# The session-state rule makes sweep fail, not warn, when the state file and
# the board disagree. These tests execute the shipped block itself against
# seeded fixtures: a stub `gh` on PATH serves the board, and a throwaway git
# repo answers the branch-existence check. No network, no real tracker.
#
# Each failure case seeds its mismatch by mutating the canonical fixture, so
# the passing case and the failure cases differ by exactly one fact.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND="$REPO_ROOT/templates/project/.claude/commands/rig-loose-ends.md"

SHA_12="1111111111111111111111111111111111111111"
SHA_15="2222222222222222222222222222222222222222"
SHA_7="3333333333333333333333333333333333333333"

# Pull the assertion block out of the shipped command between its markers.
extract_block() {
  python3 - "$COMMAND" "$1" <<'PY'
from pathlib import Path
import sys

lines = Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()
start, end = "# session-state-check:start", "# session-state-check:end"
try:
    first = lines.index(start)
    last = lines.index(end, first + 1)
except ValueError:
    raise SystemExit("session-state-check markers not found in rig-loose-ends.md")
Path(sys.argv[2]).write_text("\n".join(lines[first:last + 1]) + "\n", encoding="utf-8")
PY
}

# A stub gh: `auth status` succeeds, `pr list` and `pr view` read the fixture.
write_stub_gh() {
  cat > "$1/gh" <<'STUB'
#!/usr/bin/env python3
import json
import os
import sys

args = sys.argv[1:]
if args[:2] == ["auth", "status"]:
    sys.exit(0)
fixture = json.load(open(os.environ["GH_FIXTURE"]))
if args[:2] == ["pr", "list"]:
    print(json.dumps(fixture.get("open", [])))
    sys.exit(0)
if args[:2] == ["pr", "view"]:
    number = args[2]
    if number in [str(value) for value in fixture.get("fail", [])]:
        sys.stderr.write("gh: could not resolve pull request %s\n" % number)
        sys.exit(1)
    entry = fixture.get("prs", {}).get(number)
    if entry is None:
        entry = next((row for row in fixture.get("open", [])
                      if str(row.get("number")) == number), None)
    if entry is None:
        sys.stderr.write("no pull request %s\n" % number)
        sys.exit(1)
    print(json.dumps({
        "number": int(number),
        "state": entry.get("state", "OPEN"),
        "headRefOid": entry.get("headRefOid", ""),
        "mergedAt": entry.get("mergedAt"),
    }))
    sys.exit(0)
sys.stderr.write("unsupported gh invocation: %s\n" % " ".join(args))
sys.exit(2)
STUB
  chmod +x "$1/gh"
}

write_board() {
  cat > "$1" <<JSON
{
  "open": [
    {"number": 12, "title": "sweep assertion", "headRefOid": "$SHA_12",
     "isDraft": false, "headRefName": "feat/sweep-state-assertion"},
    {"number": 15, "title": "docs lane", "headRefOid": "$SHA_15",
     "isDraft": true, "headRefName": "docs/lane"}
  ],
  "prs": {
    "7": {"state": "MERGED", "headRefOid": "$SHA_7", "mergedAt": "2026-12-06T00:00:00Z"}
  }
}
JSON
}

write_state() {
  cat > "$1" <<'MD'
# Session state

**Objective:** prove the sweep assertion matches the board.

## Active lanes

| Lane | Branch | Head SHA | Gate | Next action |
|---|---|---|---|---|
| sweep assertion (#12) | feat/sweep-state-assertion | 1111111111111111111111111111111111111111 | CI green, review pending | wait for review |
| docs lane (#15) | docs/lane | 2222222 | CI running (draft) | finish the draft |

## Merged this session

- #7 — earlier sweep work (merge 3333333)

## Blockers

None.

## Pending decisions

None.

## Next action

Review #12 and merge it once CI is green.
MD
}

setup() {
  WORK="$BATS_TEST_TMPDIR/work"
  rm -rf "$WORK"
  mkdir -p "$WORK/bin" "$WORK/repo/.rig/memory" "$WORK/fixture" "$WORK/nogh"
  REPO="$WORK/repo"
  RIG_DIR="$REPO/.rig"
  BOARD="$WORK/fixture/board.json"
  STATE="$RIG_DIR/memory/SESSION_STATE.md"
  BLOCK="$BATS_TEST_TMPDIR/session-state-check.sh"
  TRACKER=github

  git init -q "$REPO"
  git -C "$REPO" config user.email test@example.com
  git -C "$REPO" config user.name Test
  git -C "$REPO" symbolic-ref HEAD refs/heads/main
  git -C "$REPO" commit -q --allow-empty -m base

  extract_block "$BLOCK"
  write_stub_gh "$WORK/bin"
  write_board "$BOARD"
  write_state "$STATE"

  ln -s "$(command -v bash)" "$WORK/nogh/bash"
}

run_check() {
  run env RIG_DIR="$RIG_DIR" REPO="$REPO" REMOTE=origin TRACKER="$TRACKER" \
    GH_FIXTURE="$BOARD" PATH="$WORK/bin:$PATH" bash "$BLOCK"
}

# Mutate the canonical board: append an open PR that the state file omits.
add_open_pr() {
  python3 - "$BOARD" "$@" <<'PY'
import json
import sys

path, number, title, head = sys.argv[1:5]
doc = json.load(open(path))
doc["open"].append({
    "number": int(number),
    "title": title,
    "headRefOid": head,
    "isDraft": True,
    "headRefName": "feat/" + number,
})
json.dump(doc, open(path, "w"))
PY
}

@test "state file that matches the board passes" {
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" == *"session state: ok"* ]] || return 1
  [[ "$output" != *"FINDING:"* ]] || return 1
}

@test "a missing open PR fails and names the PR" {
  add_open_pr 21 "seeded lane" "4444444444444444444444444444444444444444"
  run_check
  [ "$status" -ne 0 ]
  [[ "$output" == *"FINDING:"* ]] || return 1
  [[ "$output" == *"open PR #21"* ]] || return 1
  [[ "$output" == *"missing from Active lanes"* ]] || return 1
}

@test "a head SHA mismatch fails with the expected and actual values" {
  python3 - "$STATE" "$SHA_12" <<'PY'
import sys

path, expected = sys.argv[1:3]
text = open(path).read().replace(expected, "9" * 40)
open(path, "w").write(text)
PY
  run_check
  [ "$status" -ne 0 ]
  [[ "$output" == *"lists head 9999"* ]] || return 1
  [[ "$output" == *"but the current head is $SHA_12"* ]] || return 1
}

@test "a listed lane with no open PR and no branch fails" {
  python3 - "$STATE" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
row = "| orphan lane | feat/orphan | 5555555 | none | decide |\n"
anchor = "| docs lane (#15) | docs/lane | 2222222 | CI running (draft) | finish the draft |\n"
open(path, "w").write(text.replace(anchor, anchor + row))
PY
  run_check
  [ "$status" -ne 0 ]
  [[ "$output" == *"orphan lane"* ]] || return 1
  [[ "$output" == *"no open PR and no branch"* ]] || return 1
}

@test "a listed lane naming a merged PR with no branch fails" {
  python3 - "$STATE" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
row = "| merged lane (#7) | feat/seven | 3333333 | merged | remove |\n"
anchor = "| docs lane (#15) | docs/lane | 2222222 | CI running (draft) | finish the draft |\n"
open(path, "w").write(text.replace(anchor, anchor + row))
PY
  run_check
  [ "$status" -ne 0 ]
  [[ "$output" == *"lane 'merged lane (#7)'"* ]] || return 1
  [[ "$output" == *"#7, which has no open PR"* ]] || return 1
}

@test "Next action naming a merged PR fails" {
  python3 - "$STATE" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
text = text.replace(
    "Review #12 and merge it once CI is green.",
    "Merge #7 before reviewing #12.",
)
open(path, "w").write(text)
PY
  run_check
  [ "$status" -ne 0 ]
  [[ "$output" == *"Next action names #7"* ]] || return 1
  [[ "$output" == *"already merged"* ]] || return 1
}

@test "no state file passes with not present" {
  rm -f "$STATE"
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" == *"not present"* ]] || return 1
  [[ "$output" == *"check skipped"* ]] || return 1
}

@test "a non-GitHub tracker degrades to cannot verify" {
  TRACKER=linear
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" == *"cannot verify (no tracker"* ]] || return 1
}

@test "a missing gh degrades to cannot verify" {
  run env PATH="$WORK/nogh" RIG_DIR="$RIG_DIR" REPO="$REPO" REMOTE=origin \
    TRACKER=github bash "$BLOCK"
  [ "$status" -eq 0 ]
  [[ "$output" == *"cannot verify (no tracker"* ]] || return 1
}

@test "the check never repairs the state file" {
  local before after
  python3 - "$STATE" "$SHA_12" <<'PY'
import sys

path, expected = sys.argv[1:3]
open(path, "w").write(open(path).read().replace(expected, "9" * 40))
PY
  before="$(cksum "$STATE")"
  run_check
  [ "$status" -ne 0 ]
  after="$(cksum "$STATE")"
  [ "$before" = "$after" ]
}

@test "a Head column in a different position is still read" {
  cat > "$STATE" <<'MD'
# Session state

## Active lanes

| Lane | Branch | Gate | Head | Next action |
|---|---|---|---|---|
| sweep assertion (#12) | feat/sweep-state-assertion | CI green | 1111111111111111111111111111111111111111 | wait |
| docs lane (#15) | docs/lane | CI running (draft) | 2222222 | finish |

## Next action

Review #12.
MD
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" == *"session state: ok"* ]] || return 1
}

@test "a headerless Active lanes table is read positionally" {
  cat > "$STATE" <<'MD'
# Session state

## Active lanes

| sweep assertion (#12) | feat/sweep-state-assertion | 1111111111111111111111111111111111111111 | CI green | wait |
| docs lane (#15) | docs/lane | 2222222 | CI running (draft) | finish |
MD
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" == *"session state: ok"* ]] || return 1
  [[ "$output" != *"FINDING:"* ]] || return 1
}

@test "a declared PR column carries the lane identity" {
  cat > "$STATE" <<'MD'
# Session state

## Active lanes

| Lane | PR | Branch | Head | Gate |
|---|---|---|---|---|
| sweep assertion | #12 | feat/sweep-state-assertion | 1111111111111111111111111111111111111111 | CI green |
| docs lane | #15 | docs/lane | 2222222 | CI running (draft) |

## Next action

Review #12.
MD
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" != *"FINDING:"* ]] || return 1
  [[ "$output" == *"session state: ok"* ]] || return 1
}

@test "another cell's PR number is not read as the lane's PR" {
  python3 - "$STATE" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
text = text.replace(
    "| docs lane (#15) | docs/lane | 2222222 | CI running (draft) | finish the draft |",
    "| docs lane (#15) | docs/lane | 2222222 | CI running (draft) | waiting on #12 first |",
)
open(path, "w").write(text)
PY
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" != *"FINDING:"* ]] || return 1
}

@test "a failed head re-read degrades to a note, not a finding" {
  python3 - "$BOARD" <<'PY'
import json
import sys

path = sys.argv[1]
doc = json.load(open(path))
doc["fail"] = [15]
for row in doc["open"]:
    if row["number"] == 15:
        row.pop("headRefOid", None)
json.dump(doc, open(path, "w"))
PY
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" == *"NOTE:"* ]] || return 1
  [[ "$output" == *"cannot verify (gh)"* ]] || return 1
  [[ "$output" != *"FINDING:"* ]] || return 1
}

@test "an unreadable-byte state file is read without a traceback" {
  printf '\xff\xfe' >> "$STATE"
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" != *"Traceback"* ]] || return 1
}

@test "a lane naming several closed PRs uses plural wording" {
  python3 - "$STATE" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
row = "| multi lane (#1006, #1009) | feat/multi | 6666666 | none | decide |\n"
anchor = "| docs lane (#15) | docs/lane | 2222222 | CI running (draft) | finish the draft |\n"
open(path, "w").write(text.replace(anchor, anchor + row))
PY
  run_check
  [ "$status" -ne 0 ]
  [[ "$output" == *"#1006, #1009, which have no open PR"* ]] || return 1
}

@test "a SHA shorter than 7 characters is named as short" {
  python3 - "$STATE" "$SHA_12" <<'PY'
import sys

path, expected = sys.argv[1:3]
text = open(path).read().replace(expected, "abc123")
open(path, "w").write(text)
PY
  run_check
  [ "$status" -ne 0 ]
  [[ "$output" == *"lists head abc123, which is shorter than 7 characters"* ]] || return 1
  [[ "$output" != *"lists no head SHA"* ]] || return 1
}

@test "the shipped command and generated provider copies carry the assertion" {
  grep -Fq '### Session state assertion' "$COMMAND" || return 1
  grep -Fq '# session-state-check:start' "$COMMAND" || return 1
  grep -Fq 'must not name a merged or closed PR' "$COMMAND" || return 1

  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$BATS_TEST_TMPDIR/codex" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  grep -Fq '# session-state-check:start' \
    "$BATS_TEST_TMPDIR/codex/rig-loose-ends/references/command.md"

  run env PYTHONPATH="$REPO_ROOT/installer" python3 \
    "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$BATS_TEST_TMPDIR/opencode" --base-branch main "$COMMAND"
  [ "$status" -eq 0 ]
  grep -Fq '# session-state-check:start' "$BATS_TEST_TMPDIR/opencode/rig-loose-ends.md"
}

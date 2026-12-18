#!/usr/bin/env bats
#
# tests/test_review_loop.bats — review loop contracts (#825).
#
# Three commands ship the maintainer's review loop: /rig-watch-ci holds the
# obligation open until CI settles, /rig-redteam audits adversarially with blind
# corroboration, and /rig-review-diff gains the invariants it previously left implicit.
# The tests pin the properties that make the loop safe to hand to an agent: the
# reviewer did not write the change, findings are reproduced before action, the
# reviewed commit is the shipping commit, the full local suite is never run, and
# the poller is portable rather than harness-specific.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND_DIR="$REPO_ROOT/templates/project/.claude/commands"
WATCH="$COMMAND_DIR/rig-watch-ci.md"
REDTEAM="$COMMAND_DIR/rig-redteam.md"
REVIEW="$COMMAND_DIR/rig-review-diff.md"

# Extract the poller block from a command file or a generated provider
# artifact. The command owns the source; a project that wants a script copies
# this block. Extraction keeps the test honest about what ships instead of
# testing a duplicate copy.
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

# gh shim: serves one `gh pr list` queue and the REST check-runs endpoint,
# replaying a comma-separated sequence of check states per PR. No network, no
# auth, no gh binary. SHIM_PRS is the open queue; SHIM_SEQ applies per PR.
write_shim() {
  local dir="$1"
  cat > "$dir/gh" <<'SH'
#!/usr/bin/env bash
set -u
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "list" ]; then
  if [ "${SHIM_QUEUE_ERROR:-0}" = "1" ]; then
    echo "gh: authentication required" >&2
    exit 4
  fi
  python3 -c 'import json, os
queue = os.environ.get("SHIM_PRS", "1 2 3 6 7 11 12 123 456 789").split()
label = os.environ.get("SHIM_PR2_LABEL")
rows = []
for number in queue:
    row = {"number": int(number), "headRefOid": str(number).zfill(40),
           "headRefName": "branch-" + number, "isDraft": False, "labels": [],
           "mergeable": "MERGEABLE"}
    if number == "2":
        if os.environ.get("SHIM_PR2_DRAFT"):
            row["isDraft"] = True
        if label:
            row["labels"] = [{"name": label}]
    rows.append(row)
print(json.dumps(rows))'
  exit 0
fi
if [ "${1:-}" != "api" ]; then
  echo "shim: unexpected arguments: $*" >&2
  exit 3
fi
path="${2:-}"
sha="${path#*commits/}"
sha="${sha%%/*}"
pr="$(python3 -c 'import sys
try:
    print(int(sys.argv[1]))
except ValueError:
    print(sys.argv[1])' "$sha")"
if [ "${SHIM_ERROR:-0}" = "1" ]; then
  echo "gh: authentication required" >&2
  exit 4
fi
counter="$SHIM_DIR/count.$pr"
n=0
[ -f "$counter" ] && n="$(cat "$counter")"
n=$((n + 1))
printf '%s\n' "$n" > "$counter"
current=""
index=0
old_ifs="$IFS"
IFS=','
for state in $SHIM_SEQ; do
  index=$((index + 1))
  [ "$index" -eq "$n" ] && current="$state"
done
IFS="$old_ifs"
[ -n "$current" ] || current="$state"
case "$path" in
  */status*)
    case "$current" in
      empty-green) printf '{"state":"success","statuses":[{"state":"success"}]}\n' ;;
      *) printf '{"state":"pending","statuses":[]}\n' ;;
    esac
    exit 0
    ;;
esac
case "$current" in
  fail) printf '{"total_count":2,"check_runs":[{"name":"tests","status":"completed","conclusion":"success"},{"name":"lint","status":"completed","conclusion":"failure"}]}\n' ;;
  cancel) printf '{"total_count":1,"check_runs":[{"name":"tests","status":"completed","conclusion":"cancelled"}]}\n' ;;
  pending) printf '{"total_count":1,"check_runs":[{"name":"tests","status":"in_progress","conclusion":null}]}\n' ;;
  empty|empty-green) printf '{"total_count":0,"check_runs":[]}\n' ;;
  stale) printf '{"total_count":1,"check_runs":[{"name":"tests","status":"completed","conclusion":"stale"}]}\n' ;;
  bad) printf 'not json\n' ;;
  *) printf '{"total_count":2,"check_runs":[{"name":"tests","status":"completed","conclusion":"success"},{"name":"lint","status":"completed","conclusion":"success"}]}\n' ;;
esac
SH
  chmod +x "$dir/gh"
}

setup() {
  TEST_ROOT="$BATS_TEST_TMPDIR/review-loop"
  SHIM_DIR="$TEST_ROOT/shim"
  POLLER="$TEST_ROOT/poller.sh"
  mkdir -p "$SHIM_DIR"
  extract_poller "$WATCH" "$POLLER"
  write_shim "$SHIM_DIR"
}

# Whitespace-insensitive containment: command prose wraps, the contract does not.
assert_contains() {
  run python3 - "$1" "$2" <<'PY'
import pathlib
import sys

text = " ".join(pathlib.Path(sys.argv[1]).read_text().split())
needle = " ".join(sys.argv[2].split())
raise SystemExit(0 if needle in text else 1)
PY
  if [ "$status" -ne 0 ]; then
    echo "missing in $1: $2"
    return 1
  fi
}

run_poller() {
  run env PATH="$SHIM_DIR:$PATH" SHIM_DIR="$SHIM_DIR" \
    RIG_WATCH_RIG_DIR="$TEST_ROOT/rig" "$@" bash "$POLLER" "${POLLER_ARGS[@]}"
}

# ── Commands exist and keep the adapter shape ────────────────────────────────

@test "review loop: the three commands ship with adapter headings" {
  [ -f "$WATCH" ]
  [ -f "$REDTEAM" ]
  [ -f "$REVIEW" ]
  [ "$(head -1 "$WATCH")" = "# Command: /rig-watch-ci" ]
  [ "$(head -1 "$REDTEAM")" = "# Command: /rig-redteam" ]
  [ "$(head -1 "$REVIEW")" = "# Command: /rig-review-diff" ]
  grep -q '^## ' "$WATCH"
  grep -q '^## ' "$REDTEAM"
}

@test "review loop: README ship/debug map lists watch and redteam" {
  grep -Fq '/rig-watch-ci' "$REPO_ROOT/README.md"
  grep -Fq '/rig-redteam' "$REPO_ROOT/README.md"
}

@test "review loop: /rig-help lists all three commands" {
  grep -Fq '| `/rig-watch-ci` |' "$COMMAND_DIR/rig-help.md"
  grep -Fq '| `/rig-redteam` |' "$COMMAND_DIR/rig-help.md"
  grep -Fq '| `/rig-review-diff` |' "$COMMAND_DIR/rig-help.md"
}

@test "review loop: how-it-works separates watch, redteam, and review" {
  local doc="$REPO_ROOT/docs/how-it-works.md"
  grep -Fq '| `/rig-watch-ci` |' "$doc"
  grep -Fq '| `/rig-redteam` |' "$doc"
  grep -Fq 'Distinct from `/rig-review-diff`' "$doc"
  grep -Fq 'whether claimed fixes are real' "$doc"
  grep -Fq 'never claimed or left dirty' "$doc"
}

# ── /rig-review-diff invariants ───────────────────────────────────────────────────

check_phrases() {
  # "$1" is the file; remaining arguments are phrases that must survive
  # wrapping. Blockquote markers break naive substring checks, so phrases stay
  # inside one prose line or one fenced example.
  local file="$1"
  shift
  python3 - "$file" "$@" <<'PY'
import pathlib
import sys

text = " ".join(pathlib.Path(sys.argv[1]).read_text().split())
missing = [needle for needle in sys.argv[2:] if " ".join(needle.split()) not in text]
if missing:
    raise SystemExit("missing from %s: %s" % (sys.argv[1], "; ".join(missing)))
PY
}

@test "rig-review-diff: invariants precede the steps and forbid author-only review" {
  run python3 - "$REVIEW" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
assert text.index("## Review invariants") < text.index("## Step 1")
PY
  [ "$status" -eq 0 ]
  check_phrases "$REVIEW" \
    "1. **The reviewer did not write the change.**" \
    "Author-only review is not two pairs of eyes"
}

@test "rig-review-diff: findings are leads and are reproduced before action" {
  check_phrases "$REVIEW" \
    "2. **Findings are leads until reproduced.**" \
    "Never fix an unreproduced finding" \
    "An \`UNREPRODUCIBLE\` finding is reported but cannot by itself block a merge"
}

@test "rig-review-diff: reviewed commit is the shipping commit, with a delta mode" {
  check_phrases "$REVIEW" \
    "REVIEWED_SHA=\$(git rev-parse HEAD)" \
    "3. **The reviewed commit is the commit that ships.**" \
    "### Delta mode (\`--delta <sha>\`)" \
    "git diff \"<sha>\"..HEAD" \
    "the earlier review does not transfer" \
    "A review at one commit never authorizes a different commit"
}

@test "rig-review-diff: forbids the full local suite in the invariant and the report" {
  check_phrases "$REVIEW" \
    "4. **Never run the project's full local suite.**" \
    "Full local suite: **not run**" \
    "CI owns the complete suite"
}

@test "rig-review-diff: ends with an evidence block naming every approval field" {
  check_phrases "$REVIEW" \
    "### Evidence block" \
    "Reviewed commit:" \
    "Diff:" \
    "Checks:" \
    "Review:" \
    "Skipped:" \
    "Open risks:" \
    "Approval covers:" \
    "the block is stale"
}

@test "rig-review-diff: dispatches and collects the loop at an exact SHA" {
  check_phrases "$REVIEW" \
    "## Step 7 — Dispatch and collect the loop (--dispatch / --collect)" \
    "### \`--dispatch\`" \
    "### \`--collect <file>\`" \
    "You did not write this change. If you did, say so and stop." \
    "Never run the project's full local suite." \
    "A dispatched review is not a completed review." \
    "A report at a different SHA does not count"
}

# ── /rig-redteam phases ──────────────────────────────────────────────────────

@test "rig-redteam: three phases run in order" {
  run python3 - "$REDTEAM" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
phases = [
    "## Phase 1 — Adversary",
    "## Phase 2 — Blind corroborator",
    "## Phase 3 — File only what survived",
]
positions = [text.index(phase) for phase in phases]
assert positions == sorted(positions), positions
PY
  [ "$status" -eq 0 ]
}

@test "rig-redteam: the corroborator is blind and reproduces from the reproducer alone" {
  check_phrases "$REDTEAM" \
    "Do **not** give it this command file" \
    "Blind means blind" \
    "Do not read the claimant's reasoning; you have none." \
    "A claim without a reproducer is a hypothesis" \
    "CONFIRMED, FALSE, or UNREPRODUCIBLE"
}

@test "rig-redteam: only confirmed claims are filed and false ones stay in an appendix" {
  check_phrases "$REDTEAM" \
    "**CONFIRMED** — the only items eligible for filing or fixing." \
    '"Checked, not a problem" appendix' \
    "Do not file a claim the corroborator" \
    "Never convert an unknown into a pass or a defect." \
    "### Checked, not a problem"
}

@test "rig-redteam: pins the target SHA, refuses an unreviewed tree, and stays read-only" {
  check_phrases "$REDTEAM" \
    "TARGET_SHA=\$(git rev-parse HEAD)" \
    "If the working tree is dirty, stop" \
    "The reviewed commit is the shipping commit." \
    "## Read-only contract" \
    'Do not "fix while red-teaming".' \
    "Never run the project's full local suite." \
    "Show the exact issue title"
}

# ── /rig-watch-ci protocol ──────────────────────────────────────────────────────

@test "rig-watch-ci: documents the poller contract and exit codes" {
  check_phrases "$WATCH" \
    "--pr 123 [--pr 456]" \
    "exits \`0\`" \
    "\`1\` on a failed check" \
    "\`2\` on timeout" \
    "\`64\` on bad usage" \
    "never one line per poll"
}

@test "rig-watch-ci: the default queue is every open PR, re-read each cycle" {
  check_phrases "$WATCH" \
    "The default queue is **every open PR**" \
    "a PR opened after startup appears in the next cycle without a restart" \
    "persistent watcher per session" \
    "\`--current\`" \
    "\`--exclude-drafts\`" \
    "\`--label L\`" \
    "\`--max-age\`"
}

@test "rig-watch-ci: a failed check is a state, not an exit" {
  check_phrases "$WATCH" \
    "A failed check is a" \
    "state to report, not a reason to exit" \
    "The watcher does not exit on a failure" \
    "The persistent form exits \`0\` on a clean stop"
}

@test "rig-watch-ci: adaptive cadence and state artifacts are specified" {
  check_phrases "$WATCH" \
    "Pending cadence in seconds" \
    "Default 120" \
    "Terminal cadence in seconds" \
    "Default 300" \
    "The status artifacts are the token discipline." \
    "the change log is append-only and survives the session"
}

@test "rig-watch-ci: the watcher registers itself and stops on a signal" {
  check_phrases "$WATCH" \
    "\$RIG_DIR/memory/.rig-watch/<pid>.json" \
    "traps \`TERM\`, \`INT\`, and \`HUP\`" \
    "writes a final" \
    "status snapshot" \
    "removes its registry entry" \
    "RIG_WATCH_ANCHOR"
}

@test "rig-watch-ci: the tick is optional and the poller is the portable core" {
  check_phrases "$WATCH" \
    "The harness tick is optional; the poller is the portable core." \
    "No shipped command depends on an OpenCode automation." \
    "Never make a merge decision depend on"
}

@test "rig-watch-ci: records the obligation in the owning task file" {
  check_phrases "$WATCH" \
    "## Review obligation" \
    "| PR | Reviewed commit | Independent reviews | Status | Updated |" \
    "Never duplicate a row" \
    "never write to \`tasks/done/\`" \
    "This is the durable record."
}

@test "rig-watch-ci: a push is reported without a restart, then re-reviewed" {
  check_phrases "$WATCH" \
    "A push does not require a restart." \
    "reports a head move as a change" \
    "persistent watcher per session" \
    "/rig-review-diff --delta <reviewed-sha>" \
    "delta-review-needed"
}

@test "rig-watch-ci: a PR that leaves the queue is reconciled, not silently skipped" {
  check_phrases "$WATCH" \
    "Dropping is a reconciliation, not a silent skip." \
    "\`merged\` for a merged PR, \`abandoned\` for a closed" \
    "gh pr view <N> --json state,headRefOid" \
    "**\`MERGED\`**" \
    "set the row to \`abandoned\` with the close reason" \
    "checks on a merged PR are not a merge"
}

@test "rig-watch-ci: merge gate requires green checks, two independent reviews, and the reviewed commit" {
  check_phrases "$WATCH" \
    "Merge only when all six conditions hold." \
    "Two reviews exist that the author did not write, both at the exact head SHA." \
    "\`Reviewed commit\` equals \`headRefOid\`." \
    "pr review-metadata" \
    "The user has given explicit go-ahead for **this** merge." \
    "A green check is not a review. A review is not a merge approval."
}

@test "rig-watch-ci: never runs the full suite and never fixes an unreproduced failure" {
  check_phrases "$WATCH" \
    "Never run the project's full local suite" \
    'Never "fix" an unreproduced failure.' \
    "Reproduce it locally with the narrowest command"
}

# ── Portable poller behaviour (mocked gh) ────────────────────────────────────
#
# The poller tests bound their own runtime with SHIM_SEQ: every sequence
# settles, so --timeout is only a liveness guard against a broken fixture, not
# the assertion. 60 s keeps a concurrently loaded host from turning a slow
# cycle into an exit-2 failure. The two tests that assert exit 2 keep a 1 s
# timeout on purpose: there the clock is the assertion.

@test "rig-watch-ci poller: --once settles when checks reach pass" {
  POLLER_ARGS=(--once --pr 123 --interval 0 --timeout 60)
  run_poller SHIM_SEQ=pending,pass
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#123 pending - pending=1'
  echo "$output" | grep -Fq '#123 pass - pass=2'
  echo "$output" | grep -Fq 'rig-watch-ci summary: #123 pass (pass=2)'
}

@test "rig-watch-ci poller: prints one line per change, not per poll" {
  POLLER_ARGS=(--once --pr 123 --interval 0 --timeout 60)
  run_poller SHIM_SEQ=pending,pending,pending,pass
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^#123 ')" -eq 2 ]
}

@test "rig-watch-ci poller: --once exits 1 on a failed check" {
  POLLER_ARGS=(--once --pr 456 --interval 0 --timeout 60)
  run_poller SHIM_SEQ=pending,fail
  [ "$status" -eq 1 ]
  echo "$output" | grep -Fq '#456 fail - pass=1 fail=1'
  echo "$output" | grep -Fq 'rig-watch-ci summary: #456 fail'
}

@test "rig-watch-ci poller: a cancelled check is a failure, not green" {
  POLLER_ARGS=(--once --pr 7 --interval 0 --timeout 60)
  run_poller SHIM_SEQ=cancel
  [ "$status" -eq 1 ]
  echo "$output" | grep -Fq '#7 fail - fail=1'
}

@test "rig-watch-ci poller: --once exits 2 on timeout and reports the pending state" {
  # Deliberately short: exit 2 is the assertion.
  POLLER_ARGS=(--once --pr 789 --interval 1 --timeout 1)
  run_poller SHIM_SEQ=pending
  [ "$status" -eq 2 ]
  echo "$output" | grep -Fq 'timeout after 1s'
  echo "$output" | grep -Fq '#789 pending'
}

@test "rig-watch-ci poller: an unreadable check-runs response is not green" {
  POLLER_ARGS=(--once --pr 11 --interval 0 --timeout 60)
  run_poller SHIM_SEQ=bad
  [ "$status" -eq 1 ]
  echo "$output" | grep -Fq '#11 error - unreadable check-runs JSON'
}

@test "rig-watch-ci poller: a gh failure is reported with its stderr" {
  POLLER_ARGS=(--once --pr 12 --interval 0 --timeout 60)
  run_poller SHIM_SEQ=pass SHIM_ERROR=1
  [ "$status" -eq 1 ]
  echo "$output" | grep -Fq '#12 error -'
  echo "$output" | grep -Fq 'authentication required'
}

@test "rig-watch-ci poller: --once watches a queue and emits one summary line" {
  POLLER_ARGS=(--once --pr 1 --pr 2 --interval 0 --timeout 60)
  run_poller SHIM_SEQ=pending,pass
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#1 pass - pass=2'
  echo "$output" | grep -Fq '#2 pass - pass=2'
  [ "$(printf '%s\n' "$output" | grep -c '^rig-watch-ci summary:')" -eq 1 ]
}

@test "rig-watch-ci poller: the default queue is every open PR with no --pr" {
  POLLER_ARGS=(--once --interval 0 --timeout 60)
  run_poller SHIM_SEQ=pass SHIM_PRS='1 2 3'
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#1 pass'
  echo "$output" | grep -Fq '#2 pass'
  echo "$output" | grep -Fq '#3 pass'
  [ "$(printf '%s\n' "$output" | grep -c '^rig-watch-ci summary:')" -eq 1 ]
}

@test "rig-watch-ci poller: --exclude-drafts and --label filter the queue" {
  POLLER_ARGS=(--once --exclude-drafts --interval 0 --timeout 60)
  run_poller SHIM_SEQ=pass SHIM_PRS='1 2' SHIM_PR2_DRAFT=1
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#1 pass'
  if echo "$output" | grep -Fq '#2 pass'; then return 1; fi

  POLLER_ARGS=(--once --label ci:full --interval 0 --timeout 60)
  run_poller SHIM_SEQ=pass SHIM_PRS='1 2' SHIM_PR2_LABEL=ci:full
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#2 pass'
  if echo "$output" | grep -Fq '#1 pass'; then return 1; fi

  POLLER_ARGS=(--once --label nope --interval 0 --timeout 60)
  run_poller SHIM_SEQ=pass SHIM_PRS='1 2'
  [ "$status" -eq 1 ]
  echo "$output" | grep -Fq 'no open PR matched the requested selection'
}

@test "rig-watch-ci poller: an empty check-runs set falls back to commit status" {
  POLLER_ARGS=(--once --pr 7 --interval 0 --timeout 60)
  run_poller SHIM_SEQ=empty-green
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#7 pass - success=1'
}

@test "rig-watch-ci poller: --json emits one object per change and a final summary" {
  POLLER_ARGS=(--once --pr 1 --interval 0 --timeout 60 --json)
  run_poller SHIM_SEQ=pending,pass
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '{"pr":1,"state":"pending","detail":"pending=1"}'
  echo "$output" | tail -1 | grep -Fq '{"summary":"#1 pass (pass=2)","exit":0}'
}

@test "rig-watch-ci poller: rejects a non-numeric interval, idle interval, or timeout" {
  POLLER_ARGS=(--pr 1 --interval abc --timeout 60)
  run_poller SHIM_SEQ=pass
  [ "$status" -eq 64 ]
  echo "$output" | grep -Fq -- '--interval must be'
  POLLER_ARGS=(--pr 1 --interval 0 --idle-interval -5 --timeout 60)
  run_poller SHIM_SEQ=pass
  [ "$status" -eq 64 ]
  echo "$output" | grep -Fq -- '--idle-interval must be'
  POLLER_ARGS=(--pr 1 --interval 0 --timeout abc)
  run_poller SHIM_SEQ=pass
  [ "$status" -eq 64 ]
  echo "$output" | grep -Fq -- '--timeout must be'
  POLLER_ARGS=(--pr 1 --interval 0 --max-age -5)
  run_poller SHIM_SEQ=pass
  [ "$status" -eq 64 ]
  echo "$output" | grep -Fq -- '--max-age must be'
}

@test "rig-watch-ci poller: a non-numeric PR is a usage error, not broken JSON" {
  POLLER_ARGS=(--pr abc --json --interval 0 --timeout 60)
  run_poller SHIM_SEQ=pass
  [ "$status" -eq 64 ]
  echo "$output" | grep -Fq 'wants a PR number'
}

@test "rig-watch-ci poller: an unrecognised conclusion is pending, never green" {
  # Deliberately short: a permanently pending state must reach the exit-2 bound.
  POLLER_ARGS=(--once --pr 6 --interval 1 --timeout 1)
  run_poller SHIM_SEQ=stale
  [ "$status" -eq 2 ]
  echo "$output" | grep -Fq '#6 pending - pending=1'
  echo "$output" | grep -Fq 'timeout after 1s'
}

@test "rig-watch-ci poller: refuses unknown or contradictory arguments" {
  # No arguments is now the persistent all-open default, so it must be a clean
  # stop at the max-age bound rather than a usage error.
  POLLER_ARGS=(--interval 0 --max-age 1)
  run_poller SHIM_SEQ=pass SHIM_PRS='1'
  [ "$status" -eq 0 ]
  POLLER_ARGS=(--pr 1 --bogus)
  run_poller SHIM_SEQ=pass
  [ "$status" -eq 64 ]
  POLLER_ARGS=(--pr)
  run_poller SHIM_SEQ=pass
  [ "$status" -eq 64 ]
  POLLER_ARGS=(--pr 1 --current)
  run_poller SHIM_SEQ=pass
  [ "$status" -eq 64 ]
}

# ── Provider delivery ────────────────────────────────────────────────────────

@test "review loop: generators render all three commands for Codex and OpenCode" {
  local out="$BATS_TEST_TMPDIR/generated"
  mkdir -p "$out"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$out/codex" --base-branch main "$WATCH" "$REDTEAM" "$REVIEW"
  [ "$status" -eq 0 ]
  run python3 "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$out/opencode" --base-branch main "$WATCH" "$REDTEAM" "$REVIEW"
  [ "$status" -eq 0 ]
  run python3 "$REPO_ROOT/installer/generate-opencode-skills.py" \
    --output "$out/opencode-skills" --base-branch main "$WATCH" "$REDTEAM" "$REVIEW"
  [ "$status" -eq 0 ]

  for name in rig-watch-ci rig-redteam rig-review-diff; do
    [ -f "$out/codex/$name/SKILL.md" ]
    [ -f "$out/codex/$name/references/command.md" ]
    [ -f "$out/opencode/$name.md" ]
    [ -f "$out/opencode-skills/$name/SKILL.md" ]
  done

  # The generated body keeps the portable poller intact under OpenCode's
  # positional rewrite: "${1}" is still valid Bash.
  grep -Fq 'PRS+=("${2}")' "$out/opencode/rig-watch-ci.md"
  grep -Fq 'gh pr checks' "$out/opencode/rig-watch-ci.md"
  # Generated surfaces carry the persistent all-open default, not the old
  # one-shot current-branch queue.
  grep -Fq 'persistent watcher over every open PR' "$out/codex/rig-watch-ci/references/command.md"
  grep -Fq 'persistent watcher over every open PR' "$out/opencode/rig-watch-ci.md"
  grep -Fq 'persistent watcher over every open PR' "$out/opencode-skills/rig-watch-ci/SKILL.md"
  grep -Fq 'CONFIRMED, FALSE, or UNREPRODUCIBLE' "$out/codex/rig-redteam/references/command.md"
  grep -Fq 'The reviewer did not write the change' "$out/opencode-skills/rig-review-diff/SKILL.md"
}

@test "rig-watch-ci poller: the generated Codex artifact runs against a mocked gh" {
  # The Codex generator rewrites `/rig-<name>` tokens inside fenced examples
  # too. Running the generated poller is the only check that catches a rewrite
  # that turns a path literal into `$rig-watch-ci` and dies under `set -u`.
  local out="$BATS_TEST_TMPDIR/codex-poller"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$out" --base-branch main "$WATCH"
  [ "$status" -eq 0 ]
  local generated="$out/rig-watch-ci/references/command.md"
  [ -f "$generated" ]
  extract_poller "$generated" "$TEST_ROOT/codex-poller.sh"

  run env PATH="$SHIM_DIR:$PATH" SHIM_DIR="$SHIM_DIR" SHIM_SEQ=pending,pass \
    RIG_WATCH_RIG_DIR="$TEST_ROOT/rig" \
    bash "$TEST_ROOT/codex-poller.sh" --once --pr 123 --interval 0 --timeout 60
  [ "$status" -eq 0 ]
  echo "$output" | grep -Fq '#123 pending - pending=1'
  echo "$output" | grep -Fq '#123 pass - pass=2'
}

@test "review loop: no persona or yield claim is shipped as a quality claim (#826)" {
  check_phrases "$REDTEAM" \
    "### Why a distinct brief, not a persona" \
    "A headless measurement of review framings (#826" \
    "do not present one as improving yield"
  check_phrases "$REVIEW" \
    "do not add persona or credential framing" \
    "found no defect improvement from either framing"

  local guard="$TEST_ROOT/persona-guard.py"
  cat > "$guard" <<'PY'
import pathlib
import re
import sys

# A shipped claim, not a disclaimer: the disclaimer lines say "do not ...".
persona = re.compile(r"\bact as a\b", re.IGNORECASE)
yield_claim = re.compile(
    r"\b(?:improves?|raises?|boosts?|increases?)\b"
    r"[^.\n]{0,60}\b(?:yield|defects?|bugs?)\b",
    re.IGNORECASE,
)

bad = []
for name in sys.argv[1:]:
    for number, line in enumerate(pathlib.Path(name).read_text().splitlines(), 1):
        if persona.search(line) or yield_claim.search(line):
            bad.append("%s:%d: %s" % (name, number, line.strip()))
if bad:
    raise SystemExit("persona or yield claim:\n" + "\n".join(bad))
PY
  run python3 "$guard" "$REDTEAM" "$REVIEW" "$WATCH"
  [ "$status" -eq 0 ]

  # Seeded mutations must fail: a yield claim, and a persona instruction.
  cp "$REDTEAM" "$TEST_ROOT/redteam-seed.md"
  echo "This framing improves review yield." >> "$TEST_ROOT/redteam-seed.md"
  run python3 "$guard" "$TEST_ROOT/redteam-seed.md"
  [ "$status" -ne 0 ]
  echo "$output" | grep -Fq 'improves review yield'

  cp "$REVIEW" "$TEST_ROOT/review-seed.md"
  echo "Act as a senior security engineer before reviewing." >> "$TEST_ROOT/review-seed.md"
  run python3 "$guard" "$TEST_ROOT/review-seed.md"
  [ "$status" -ne 0 ]
  echo "$output" | grep -Fq 'Act as a senior security engineer'
}

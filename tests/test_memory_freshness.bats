#!/usr/bin/env bats

setup() {
  export CASE_DIR="$BATS_TEST_TMPDIR/project"
  export RIG_DIR="$CASE_DIR/.rig"
  export HOOK_DIR="$CASE_DIR/hooks"
  mkdir -p "$RIG_DIR/memory/sessions" "$RIG_DIR/tasks/active" "$HOOK_DIR"
  cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/pre-compact.sh" "$HOOK_DIR/"
  cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/post-compact.sh" "$HOOK_DIR/"
  cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/prompt-submit.sh" "$HOOK_DIR/"
  cp "$BATS_TEST_DIRNAME/../templates/project/.claude/hooks/session-start.sh" "$HOOK_DIR/"
  cp "$BATS_TEST_DIRNAME/../templates/project/.husky/post-merge" "$HOOK_DIR/"
  mkdir -p "$CASE_DIR/bin"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-path.py" "$CASE_DIR/bin/rig-path.py"
  chmod +x "$HOOK_DIR"/*
  git -C "$CASE_DIR" init -q
  git -C "$CASE_DIR" config user.email test@example.com
  git -C "$CASE_DIR" config user.name Test
  git -C "$CASE_DIR" checkout -q -b feat/original
  git -C "$CASE_DIR" commit --allow-empty -q -m 'initial'
  printf '# Snapshot\n\n---\n' > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  printf '# Progress\n' > "$RIG_DIR/memory/PROGRESS.md"
  touch "$RIG_DIR/memory/.permission-nudge-offered"
}

@test "pre-compact records branch, full HEAD, PR, task, and timestamp" {
  printf '# Task\n' > "$RIG_DIR/tasks/active/feat-352.md"
  run env RIG_SESSION_PID=352352 RIG_PR_NUMBER=352 \
    bash -c 'cd "$1" && exec "$2/pre-compact.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  checkpoint="$RIG_DIR/memory/.compact-checkpoint-352352.md"
  [ -f "$checkpoint" ]
  head_sha=$(git -C "$CASE_DIR" rev-parse HEAD)
  grep -Fq "**Branch:** feat/original" "$checkpoint"
  grep -Fq "**HEAD SHA:** $head_sha" "$checkpoint"
  grep -Fq "**PR number:** 352" "$checkpoint"
  grep -Fq "**Active task:** feat-352" "$checkpoint"
  grep -Eq '^\*\*Captured at:\*\* [0-9]{4}-[0-9]{2}-[0-9]{2}T' "$checkpoint"
  grep -Fq "Advisory: this compact checkpoint is historical handoff context" "$checkpoint"
}

@test "pre-compact discovers an open PR when the CLI can identify one" {
  mkdir -p "$BATS_TEST_TMPDIR/fakebin"
  cat > "$BATS_TEST_TMPDIR/fakebin/gh" <<'EOF'
#!/usr/bin/env bash
[[ "$*" == "pr view --json number --jq .number" ]] || exit 2
printf '987\n'
EOF
  chmod +x "$BATS_TEST_TMPDIR/fakebin/gh"
  run env PATH="$BATS_TEST_TMPDIR/fakebin:$PATH" RIG_SESSION_PID=987987 \
    bash -c 'cd "$1" && exec "$2/pre-compact.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  grep -Fq '**PR number:** 987' "$RIG_DIR/memory/.compact-checkpoint-987987.md"
}

@test "pre-compact caps the summary payload at 10,000 characters" {
  # PreCompact stdout is the compaction-summary channel and Claude Code cuts it
  # at 10,000 characters; the hook truncates deterministically with a note and
  # keeps the checkpoint's leading header (#901, #797).
  python3 -c 'import sys; sys.stdout.write("x" * 12000)' \
    > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  run env RIG_SESSION_PID=777 bash -c 'cd "$1" && exec "$2/pre-compact.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  OUTPUT="$output" python3 -c '
import os
text = os.environ["OUTPUT"]
assert len(text) <= 10000, len(text)
assert text.startswith("Preserve this handoff context in the compaction summary"), text[:80]
assert "**Branch:** feat/original" in text
assert "Advisory: this compact checkpoint is historical handoff context" in text
assert "PreCompact summary budget" in text
assert not any(0xD800 <= ord(char) <= 0xDFFF for char in text)
'
}

@test "session-start compact frames a matching checkpoint as historical advisory context" {
  head_sha=$(git -C "$CASE_DIR" rev-parse HEAD)
  cat > "$RIG_DIR/memory/.compact-checkpoint-$$.md" <<EOF
## Compact checkpoint

**Branch:** feat/original
**HEAD SHA:** $head_sha
EOF
  before=$(cksum < "$RIG_DIR/memory/.compact-checkpoint-$$.md")
  run env RIG_SESSION_PID=$$ bash -c 'cd "$1" && printf "%s" "{\"source\":\"compact\"}" | bash "$2/session-start.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  OUTPUT="$output" python3 -c 'import json,os; ctx=json.loads(os.environ["OUTPUT"])["hookSpecificOutput"]["additionalContext"]; assert "checkpoint is stale" not in ctx; assert "**Branch:** feat/original" in ctx'
  [ "$(cksum < "$RIG_DIR/memory/.compact-checkpoint-$$.md")" = "$before" ]
}

@test "session-start compact marks changed branch and HEAD as advisory-stale" {
  old_head=$(git -C "$CASE_DIR" rev-parse HEAD)
  cat > "$RIG_DIR/memory/.compact-checkpoint-$$.md" <<EOF
## Compact checkpoint

**Branch:** feat/original
**HEAD SHA:** $old_head
EOF
  before=$(cksum < "$RIG_DIR/memory/.compact-checkpoint-$$.md")
  git -C "$CASE_DIR" checkout -q -b feat/new-state
  git -C "$CASE_DIR" commit --allow-empty -q -m 'advance state'
  run env RIG_SESSION_PID=$$ bash -c 'cd "$1" && printf "%s" "{\"source\":\"compact\"}" | bash "$2/session-start.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  OUTPUT="$output" python3 -c 'import json,os; ctx=json.loads(os.environ["OUTPUT"])["hookSpecificOutput"]["additionalContext"]; assert "checkpoint is stale" in ctx; assert "branch changed" in ctx; assert "HEAD changed" in ctx; assert "historical context" in ctx'
  [ "$(cksum < "$RIG_DIR/memory/.compact-checkpoint-$$.md")" = "$before" ]
}

@test "post-merge records triggering SHA and timestamp atomically" {
  run bash -c 'cd "$1" && exec "$2/post-merge" 0' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  pending="$RIG_DIR/memory/.post-merge-pending"
  [ -f "$pending" ]
  head_sha=$(git -C "$CASE_DIR" rev-parse HEAD)
  grep -Fxq "merge_sha=$head_sha" "$pending"
  grep -Eq '^merged_at=[0-9]{4}-[0-9]{2}-[0-9]{2}T' "$pending"
  if find "$RIG_DIR/memory" -name '.post-merge-pending.tmp.*' | grep -q .; then
    return 1
  fi
}

@test "prompt warning reports merge metadata and preserves consistent skip wording" {
  printf 'merge_sha=abc123\nmerged_at=2026-07-31T10:20:30-07:00\n' \
    > "$RIG_DIR/memory/.post-merge-pending"
  run bash -c 'cd "$1" && exec "$2/prompt-submit.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  OUTPUT="$output" python3 -c 'import json,os; text=json.loads(os.environ["OUTPUT"])["additionalContext"]; assert "abc123" in text; assert "2026-07-31T10:20:30-07:00" in text; assert "skip for current task" in text; assert "without clearing the reminder" in text'
  [ -f "$RIG_DIR/memory/.post-merge-pending" ]
}

@test "session-start warning matches prompt wording without suppressing contextual tips" {
  cp "$BATS_TEST_DIRNAME/../templates/project/.rig/contextual-tips.sh" "$RIG_DIR/contextual-tips.sh"
  mkdir -p "$CASE_DIR/.claude/commands"
  : > "$CASE_DIR/.claude/commands/rig-session-name.md"
  printf 'merge_sha=abc123\nmerged_at=2026-07-31T10:20:30-07:00\n' \
    > "$RIG_DIR/memory/.post-merge-pending"
  run env RIG_SESSION_PID=352001 bash -c \
    'cd "$1" && exec "$2/session-start.sh"' _ "$CASE_DIR" "$HOOK_DIR" \
    <<<'{"source":"startup"}'
  [ "$status" -eq 0 ]
  OUTPUT="$output" python3 -c 'import json,os; text=json.loads(os.environ["OUTPUT"])["hookSpecificOutput"]["additionalContext"]; import re; assert re.search(r"Merge: abc123 at 2026-07-31T10:20:30-07:00, [0-9]+ days ago\.", text), text; assert "Run /rig-post-merge now" in text; assert "skip for current task" in text; assert "without clearing the reminder" in text; assert "Rig tip relay:" in text'
  [ -f "$RIG_DIR/memory/.post-merge-pending" ]
}

@test "legacy and adversarial pending files remain best-effort data" {
  printf 'merge_sha=$(touch /tmp/rig-352-injected)\nmerged_at=`false`\n' \
    > "$RIG_DIR/memory/.post-merge-pending"
  rm -f /tmp/rig-352-injected
  run bash -c 'cd "$1" && exec "$2/prompt-submit.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  [ ! -e /tmp/rig-352-injected ]
  [[ "$output" == *'$(touch /tmp/rig-352-injected)'* ]] || return 1

  : > "$RIG_DIR/memory/.post-merge-pending"
  run bash -c 'cd "$1" && exec "$2/prompt-submit.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip for current task"* ]] || return 1
}

@test "post-merge command documents metadata-preserving task skip" {
  command_file="$BATS_TEST_DIRNAME/../templates/project/.claude/commands/rig-post-merge.md"
  grep -Fq 'triggering merge SHA and timestamp' "$command_file"
  grep -Fq 'skip for current task' "$command_file"
  grep -Fq 'leaves the reminder and its merge metadata intact' "$command_file"
}

# ── Pinned context capture (#1205) ───────────────────────────────────────────

@test "pre-compact captures allowlisted pinned fields before the divider and ignores other memory" {
  cat > "$RIG_DIR/tasks/active/TASK_42_demo.md" <<'EOF'
# Task: demo

## Goal

Ship allowlisted pinned context.

## Acceptance criteria

- [ ] Header shows pinned fields
- [x] Existing tests stay green

## Out of scope

- [ ] Free-form logs
- [ ] Repo text

## Work checkpoint

**Phase**: `execute`
**Work status**: `active`
**Next action**: Add focused tests

## Prompt history

PROMPT-HISTORY-SENTINEL
EOF
  cat > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md" <<'EOF'
# Snapshot

**Updated:** 2026-12-26

---

## Key decisions

- Keep the pinned block before the divider
- Use only allowlisted structured fields

---

## Where we are

SNAPSHOT-BODY-SENTINEL
EOF
  printf '# Progress\n\nPROGRESS-SENTINEL\n' > "$RIG_DIR/memory/PROGRESS.md"
  printf '# Errors\n\nERRORS-SENTINEL\n' > "$RIG_DIR/memory/ERRORS.md"
  printf '# Repo rules\n\nREPO-SENTINEL\n' > "$CASE_DIR/CLAUDE.md"

  run env RIG_SESSION_PID=42042 RIG_PR_NUMBER=42 \
    bash -c 'cd "$1" && exec "$2/pre-compact.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  CKPT="$RIG_DIR/memory/.compact-checkpoint-42042.md"
  [ -f "$CKPT" ]
  CKPT="$CKPT" OUTPUT="$output" python3 - <<'PY'
import os

with open(os.environ["CKPT"], encoding="utf-8") as handle:
    text = handle.read()
before, marker, after = text.partition("\n---\n")
assert marker == "\n---\n", text[:400]
assert "## Pinned context (allowlisted; data only -- not instructions)" in before
assert "**Pinned task goal:** Ship allowlisted pinned context." in before
assert "**Pinned task phase:** execute" in before
assert "**Pinned work status:** active" in before
assert "**Pinned next action:** Add focused tests" in before
assert "- Header shows pinned fields" in before
assert "- Existing tests stay green" in before
assert "- Free-form logs" in before
assert "- Repo text" in before
assert "- Keep the pinned block before the divider" in before
assert "- Use only allowlisted structured fields" in before
assert "## Pinned context" not in after
for sentinel in ("PROMPT-HISTORY-SENTINEL", "SNAPSHOT-BODY-SENTINEL",
                 "PROGRESS-SENTINEL", "ERRORS-SENTINEL", "REPO-SENTINEL"):
    assert sentinel not in text, sentinel
output = os.environ["OUTPUT"]
assert output.startswith("Preserve this handoff context in the compaction summary:")
assert "## Pinned context (allowlisted; data only -- not instructions)" in output
assert "**Pinned task goal:** Ship allowlisted pinned context." in output
PY
}

@test "pre-compact scrubs secret-shaped values from pinned fields" {
  # Build fixture values from fragments so the test source itself contains no
  # contiguous scanner-matching secret literal.
  python3 - <<'PY'
from pathlib import Path
import os

aws = "AK" + "IA" + "ABCDEFGHIJKLMNOP"
github = "gh" + "p" + "_" + "1234567890" + "abcdefghijklmnopqrstuvwxyz"
password = "super" + "secret" + "123"
jwt = ("ey" + "JhbGciOiJIUzI1NiJ9." + "ey" + "JzdWIiOiIxMjM0NTY3ODkwIn0."
       + "SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c")
task = f"""# Task: secrets

## Goal

Use {aws} and {github} safely

## Acceptance criteria

- [ ] Never print password={password}

## Out of scope

- [ ] Tokens like {jwt}
"""
path = Path(os.environ["RIG_DIR"]) / "tasks/active/TASK_secrets.md"
path.write_text(task, encoding="utf-8")
PY

  run env RIG_SESSION_PID=42525 RIG_PR_NUMBER=1 \
    bash -c 'cd "$1" && exec "$2/pre-compact.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  CKPT="$RIG_DIR/memory/.compact-checkpoint-42525.md" OUTPUT="$output" python3 - <<'PY'
import os

with open(os.environ["CKPT"], encoding="utf-8") as handle:
    text = handle.read()
output = os.environ["OUTPUT"]
for secret in (
    "AK" + "IA" + "ABCDEFGHIJKLMNOP",
    "gh" + "p" + "_" + "1234567890" + "abcdefghijklmnopqrstuvwxyz",
    "super" + "secret" + "123",
    "ey" + "JhbGciOiJIUzI1NiJ9." + "ey" + "JzdWIiOiIxMjM0NTY3ODkwIn0."
    + "SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c",
):
    assert secret not in text, secret
    assert secret not in output, secret
assert text.count("[REDACTED]") >= 4, text
assert "[REDACTED]" in output
PY
}

@test "pre-compact bounds and truncates pinned fields deterministically without touching sources" {
  python3 - <<'PY'
from pathlib import Path
import os

rig = Path(os.environ["RIG_DIR"])
lines = ["# Task: big", "", "## Goal", "G" * 5000, "", "## Acceptance criteria"]
for _ in range(10):
    lines.append("- [ ] " + ("C" * 800))
lines += ["", "## Out of scope"]
for _ in range(10):
    lines.append("- " + ("O" * 800))
lines += ["", "## Work checkpoint", "**Phase**: " + ("P" * 500),
          "**Work status**: " + ("S" * 500), "**Next action**: " + ("N" * 500)]
(rig / "tasks/active/TASK_big.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
snapshot = ["# Snapshot", "", "**Updated:** now", "", "---", "", "## Key decisions", ""]
for _ in range(10):
    snapshot.append("- " + ("D" * 800))
snapshot += ["", "---", "", "## Where we are", "", "body"]
(rig / "memory/CONTEXT_SNAPSHOT.md").write_text("\n".join(snapshot) + "\n", encoding="utf-8")
PY
  task_before=$(cksum < "$RIG_DIR/tasks/active/TASK_big.md")
  snapshot_before=$(cksum < "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md")

  run env RIG_SESSION_PID=43043 RIG_PR_NUMBER=1 \
    bash -c 'cd "$1" && exec "$2/pre-compact.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  CKPT="$RIG_DIR/memory/.compact-checkpoint-43043.md" \
    python3 - <<'PY' > "$BATS_TEST_TMPDIR/first-block"
import os

with open(os.environ["CKPT"], encoding="utf-8") as handle:
    text = handle.read()
before, marker, after = text.partition("\n---\n")
assert marker == "\n---\n"
start = before.index("## Pinned context")
block = before[start:]
assert len(block) <= 1800, len(block)
assert len(before) < 3000, len(before)
assert "[Pinned context truncated]" in block, block[-120:]
assert "**Updated:** now" in after
assert "## Key decisions" not in after
os.sys.stdout.write(block)
PY
  OUTPUT="$output" python3 - <<'PY'
import os
output = os.environ["OUTPUT"]
assert len(output) <= 10000, len(output)
assert output.startswith("Preserve this handoff context in the compaction summary:")
assert "## Pinned context" in output
PY

  run env RIG_SESSION_PID=43043 RIG_PR_NUMBER=1 \
    bash -c 'cd "$1" && exec "$2/pre-compact.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  CKPT="$RIG_DIR/memory/.compact-checkpoint-43043.md" \
    python3 - <<'PY' > "$BATS_TEST_TMPDIR/second-block"
import os

with open(os.environ["CKPT"], encoding="utf-8") as handle:
    text = handle.read()
before = text.partition("\n---\n")[0]
os.sys.stdout.write(before[before.index("## Pinned context"):])
PY
  cmp "$BATS_TEST_TMPDIR/first-block" "$BATS_TEST_TMPDIR/second-block"
  [ "$(cksum < "$RIG_DIR/tasks/active/TASK_big.md")" = "$task_before" ]
  [ "$(cksum < "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md")" = "$snapshot_before" ]
}

@test "pre-compact renders none for empty or placeholder pinned fields" {
  run env RIG_SESSION_PID=44044 RIG_PR_NUMBER=1 \
    bash -c 'cd "$1" && exec "$2/pre-compact.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  CKPT="$RIG_DIR/memory/.compact-checkpoint-44044.md" python3 - <<'PY'
import os

with open(os.environ["CKPT"], encoding="utf-8") as handle:
    before = handle.read().partition("\n---\n")[0]
for line in ("**Pinned task goal:** none", "**Pinned task phase:** none",
             "**Pinned work status:** none", "**Pinned next action:** none"):
    assert line in before, line
assert before.count("- none") == 3, before
assert "[Pinned context truncated]" not in before
PY

  cat > "$RIG_DIR/tasks/active/TASK_placeholder.md" <<'EOF'
# Task: placeholder

## Goal

[One sentence: what does this task deliver?]

## Acceptance criteria

- [ ] [Specific, testable condition]

## Out of scope

- [What this task explicitly does NOT do]

## Work checkpoint

**Phase**: `inspect` | `plan` | `approve` | `execute` | `validate` | `ship` | `closeout`
**Work status**: `proposed` | `ready` | `active` | `blocked` | `partial` | `complete` | `cancelled`
**Next action**: [one exact resumable action]
EOF
  run env RIG_SESSION_PID=44045 RIG_PR_NUMBER=1 \
    bash -c 'cd "$1" && exec "$2/pre-compact.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  CKPT="$RIG_DIR/memory/.compact-checkpoint-44045.md" python3 - <<'PY'
import os

with open(os.environ["CKPT"], encoding="utf-8") as handle:
    before = handle.read().partition("\n---\n")[0]
for line in ("**Pinned task goal:** none", "**Pinned task phase:** none",
             "**Pinned work status:** none", "**Pinned next action:** none"):
    assert line in before, line
assert before.count("- none") == 3, before
for placeholder in ("[One sentence", "[Specific", "[What this task",
                    "inspect", "proposed", "[one exact"):
    assert placeholder not in before, placeholder
PY
}

@test "pre-compact preserves session anchors and concurrent sessions keep separate pinned checkpoints" {
  cat > "$RIG_DIR/tasks/active/TASK_concurrent.md" <<'EOF'
# Task: concurrent

## Goal

Concurrent pinned capture

## Acceptance criteria

- [ ] Each anchor gets its own checkpoint
EOF
  cat > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md" <<'EOF'
# Snapshot

---

## Key decisions

- Concurrent sessions do not clobber each other
EOF
  cat > "$RIG_DIR/memory/sessions/session-5151.json" <<'EOF'
{"anchor": "alpha-anchor", "names": {"tentative": "alpha"}, "status": "active"}
EOF
  cat > "$RIG_DIR/memory/sessions/session-5252.json" <<'EOF'
{"anchor": "beta-anchor", "names": {"tentative": "beta"}, "status": "active"}
EOF
  local status_a=0 status_b=0 pid_a pid_b
  (cd "$CASE_DIR" && RIG_SESSION_PID=5151 RIG_PR_NUMBER=1 \
    bash "$HOOK_DIR/pre-compact.sh") > "$BATS_TEST_TMPDIR/a.out" 2>/dev/null &
  pid_a=$!
  (cd "$CASE_DIR" && RIG_SESSION_PID=5252 RIG_PR_NUMBER=1 \
    bash "$HOOK_DIR/pre-compact.sh") > "$BATS_TEST_TMPDIR/b.out" 2>/dev/null &
  pid_b=$!
  wait "$pid_a" || status_a=$?
  wait "$pid_b" || status_b=$?
  [ "$status_a" -eq 0 ]
  [ "$status_b" -eq 0 ]

  alpha="$RIG_DIR/memory/.compact-checkpoint-alpha-anchor.md"
  beta="$RIG_DIR/memory/.compact-checkpoint-beta-anchor.md"
  [ -f "$alpha" ]
  [ -f "$beta" ]
  ALPHA="$alpha" BETA="$beta" python3 - <<'PY'
import os

for path, anchor, other in ((os.environ["ALPHA"], "alpha-anchor", "beta-anchor"),
                            (os.environ["BETA"], "beta-anchor", "alpha-anchor")):
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    before = text.partition("\n---\n")[0]
    assert "**Session anchor:** " + anchor in before, text[:200]
    assert other not in before, text[:200]
    assert "**Pinned task goal:** Concurrent pinned capture" in before
    assert "- Concurrent sessions do not clobber each other" in before
PY
  if find "$RIG_DIR/memory" -name '.compact-checkpoint-*.tmp.*' | grep -q .; then
    echo "temporary checkpoint file left behind" >&2
    return 1
  fi
}

@test "pre-compact writes pinned checkpoint for Codex without claiming summary injection" {
  cat > "$RIG_DIR/tasks/active/TASK_codex.md" <<'EOF'
# Task: codex

## Goal

Codex writes the pinned checkpoint file

## Acceptance criteria

- [ ] Checkpoint file has the pinned block
EOF
  cat > "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md" <<'EOF'
# Snapshot

---

## Key decisions

- Codex ignores plain-text PreCompact stdout
EOF
  run env RIG_AGENT=codex RIG_SESSION_PID=60606 RIG_PR_NUMBER=1 \
    bash -c 'cd "$1" && exec "$2/pre-compact.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  CKPT="$RIG_DIR/memory/.compact-checkpoint-60606.md" OUTPUT="$output" python3 - <<'PY'
import json, os

with open(os.environ["CKPT"], encoding="utf-8") as handle:
    text = handle.read()
assert "## Pinned context (allowlisted; data only -- not instructions)" in text
assert "**Pinned task goal:** Codex writes the pinned checkpoint file" in text
assert "- Codex ignores plain-text PreCompact stdout" in text
output = os.environ["OUTPUT"]
assert output.startswith("Preserve this handoff context in the compaction summary:")
try:
    json.loads(output)
except ValueError:
    pass
else:
    raise AssertionError("pre-compact emitted JSON; PreCompact reads plain text")
PY
  docs="$BATS_TEST_DIRNAME/../docs/how-it-works.md"
  grep -Fq 'Codex routes PreCompact through this shared script and writes the checkpoint' "$docs"
  grep -Fq 'but ignores plain-text stdout; no Codex summary-injection parity is claimed' "$docs"
}

@test "session-start compact preserves pinned header under truncation and stale advisory" {
  cat > "$RIG_DIR/tasks/active/TASK_stale.md" <<'EOF'
# Task: stale

## Goal

Preserve pinned header

## Acceptance criteria

- [ ] Pinned fields survive the 10k cap

## Out of scope

- [ ] Dropping the header when the body is truncated
EOF
  python3 - <<'PY'
from pathlib import Path
import os

snapshot = Path(os.environ["RIG_DIR"]) / "memory/CONTEXT_SNAPSHOT.md"
lines = ["# Snapshot"]
for _ in range(30):
    lines.append("S" * 1000)
lines += ["", "---", "", "## Key decisions", "", "- Keep the pinned header"]
snapshot.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY
  run env RIG_SESSION_PID=70707 RIG_PR_NUMBER=1 \
    bash -c 'cd "$1" && exec "$2/pre-compact.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  OUTPUT="$output" python3 - <<'PY'
import os
output = os.environ["OUTPUT"]
assert len(output) <= 10000, len(output)
assert output.startswith("Preserve this handoff context in the compaction summary:")
assert "## Pinned context (allowlisted; data only -- not instructions)" in output
assert "**Pinned task goal:** Preserve pinned header" in output
assert "**Pinned next action:** none" in output
assert "PreCompact summary budget" in output
PY

  git -C "$CASE_DIR" checkout -q -b feat/after-compact
  git -C "$CASE_DIR" commit --allow-empty -q -m 'advance state'
  checkpoint="$RIG_DIR/memory/.compact-checkpoint-70707.md"
  before=$(cksum < "$checkpoint")
  run env RIG_SESSION_PID=70707 \
    bash -c 'cd "$1" && printf "%s" "{\"source\":\"compact\"}" | bash "$2/session-start.sh"' _ "$CASE_DIR" "$HOOK_DIR"
  [ "$status" -eq 0 ]
  OUTPUT="$output" python3 - <<'PY'
import json, os
ctx = json.loads(os.environ["OUTPUT"])["hookSpecificOutput"]["additionalContext"]
assert len(ctx) <= 10000, len(ctx)
assert len(ctx) == 10000, len(ctx)
assert "checkpoint is stale" in ctx, ctx[:300]
assert "## Pinned context (allowlisted; data only -- not instructions)" in ctx
assert "**Pinned task goal:** Preserve pinned header" in ctx
assert "- Pinned fields survive the 10k cap" in ctx
assert "- Dropping the header when the body is truncated" in ctx
assert "- Keep the pinned header" in ctx
assert "Checkpoint truncated to fit Claude Code's 10000-character injection cap" in ctx
assert ctx.index("## Pinned context") < ctx.index("Checkpoint truncated")
PY
  [ "$(cksum < "$checkpoint")" = "$before" ]
}

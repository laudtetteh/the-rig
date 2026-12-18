#!/usr/bin/env bash
# pre-compact.sh
#
# Runs before Claude Code compacts the context (PreCompact event).
# Writes a minimal checkpoint to $RIG_DIR/memory/.compact-checkpoint-{PPID}.md
# capturing current branch, last commit, active task, session anchor, and
# tentative name. The checkpoint is read back by session-start.sh when
# source=compact, which is the delivery path that reaches the model (#901).
#
# PreCompact also prints the checkpoint on plain stdout. Claude Code discards a
# PreCompact hook's systemMessage/continue fields and uses plain stdout as
# instructions for the compaction summary (hooks reference for 2.1.333,
# "PreCompact output"), so stdout is text, capped at 10,000 characters.
#
# Falls through silently (exit 0, no output) on any error or missing files.

REPO=$(git rev-parse --show-toplevel 2>/dev/null)
[[ -z "$REPO" ]] && exit 0

RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 2

[[ ! -d "$RIG_DIR/memory" ]] && exit 0

SESSION_PID="${RIG_SESSION_PID:-$PPID}"
CHECKPOINT="$RIG_DIR/memory/.compact-checkpoint-${SESSION_PID}.md"

# ── Gather context ─────────────────────────────────────────────────────────────

TIMESTAMP=$(date -Iseconds 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || true)
BRANCH=$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
HEAD_SHA=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo "unknown")
LAST_COMMIT=$(git -C "$REPO" log -1 --format="%h — %s" 2>/dev/null || echo "none")

PR_NUMBER="${RIG_PR_NUMBER:-none}"
if [[ "$PR_NUMBER" == "none" ]]; then
  _detected_pr=$(git -C "$REPO" log -1 --format='%s' 2>/dev/null \
    | sed -nE 's/.*\(#([0-9]+)\)$/\1/p' | head -1)
  [[ -n "$_detected_pr" ]] && PR_NUMBER="$_detected_pr"
fi
if [[ "$PR_NUMBER" == "none" ]] && command -v gh >/dev/null 2>&1; then
  _detected_pr=$(cd "$REPO" && gh pr view --json number --jq '.number' 2>/dev/null || true)
  [[ "$_detected_pr" =~ ^[0-9]+$ ]] && PR_NUMBER="$_detected_pr"
fi

ACTIVE_TASK="none"
if [[ -d "$RIG_DIR/tasks/active" ]]; then
  TASK_FILE=$(ls "$RIG_DIR/tasks/active"/*.md 2>/dev/null | head -1 || true)
  if [[ -n "$TASK_FILE" ]]; then
    ACTIVE_TASK=$(basename "$TASK_FILE" .md)
  fi
fi

LAST_PROGRESS="none"
PROGRESS_FILE="$RIG_DIR/memory/PROGRESS.md"
if [[ -f "$PROGRESS_FILE" ]]; then
  LAST_PROGRESS=$(grep -m1 "^## " "$PROGRESS_FILE" 2>/dev/null | sed 's/^## //' || echo "none")
fi

SNAPSHOT="$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
SESSION_ANCHOR="none"
TENTATIVE_NAME="none"
CONTEXT_HEADER=""

# ── Read session identity from session file (UUID model) ──────────────────────
SESSION_FILE="${RIG_SESSION_FILE:-$RIG_DIR/memory/sessions/session-${SESSION_PID}.json}"
NATIVE_SESSION_ID=""
INPUT=$(cat)
if command -v python3 >/dev/null 2>&1; then
  # Bytes in, UTF-8 decoded explicitly: a text read uses the process locale, so
  # under LC_ALL=C with PYTHONUTF8=0 a non-ASCII payload decoded to surrogates
  # or raised, and the session identity was lost (#851).
  NATIVE_SESSION_ID=$(printf '%s' "$INPUT" | python3 -c '
import json, sys
try:
    data = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
    sys.stdout.buffer.write((str(data.get("session_id", "")) + "\n").encode("utf-8"))
except (ValueError, TypeError, AttributeError):
    pass
' 2>/dev/null || true)
fi
if [[ -n "$NATIVE_SESSION_ID" && -x "$REPO/bin/rig" ]]; then
  _resolved=$("$REPO/bin/rig" session resolve --agent "${RIG_AGENT:-claude}" --native-session-id "$NATIVE_SESSION_ID" --json 2>/dev/null) || exit 0
  SESSION_FILE=$(printf '%s' "$_resolved" | python3 -c '
import json, sys
try:
    # Same explicit UTF-8 decode as the payload above (#851).
    data = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
    sys.stdout.buffer.write((str(data["session_file"]) + "\n").encode("utf-8"))
except (ValueError, KeyError, TypeError):
    raise SystemExit(1)
' 2>/dev/null) || exit 0
fi
if [[ -f "$SESSION_FILE" ]]; then
  # Single python3 call for both fields — halves subprocess cost and avoids
  # a race where the file changes between two sequential reads.
  _session_data=$(SESSION_F="$SESSION_FILE" python3 -c "
import json, os, sys

def emit(text):
    # Bytes out: the anchor or tentative name may be non-ASCII, and text
    # stdout is ASCII-encoded under LC_ALL=C with PYTHONUTF8=0 (#851).
    sys.stdout.buffer.write((text + '\n').encode('utf-8'))

try:
    # Explicit UTF-8: the default text mode uses the process locale and raised
    # on a non-ASCII session record, hiding the session identity (#851).
    with open(os.environ['SESSION_F'], encoding='utf-8', errors='replace') as handle:
        d = json.load(handle)
    emit(d.get('anchor') or 'none')
    names = d.get('names', {})
    emit(names.get('tentative') or d.get('tentative_name') or 'none')
except Exception:
    emit('none')
    emit('none')
" 2>/dev/null || printf 'none\nnone\n')
  SESSION_ANCHOR=$(printf '%s' "$_session_data" | head -1)
  TENTATIVE_NAME=$(printf '%s' "$_session_data" | tail -n +2 | head -1)
  [[ -z "$SESSION_ANCHOR" ]] && SESSION_ANCHOR="none"
  [[ -z "$TENTATIVE_NAME" ]] && TENTATIVE_NAME="none"
  if [[ "$SESSION_ANCHOR" != "none" ]]; then
    CHECKPOINT="$RIG_DIR/memory/.compact-checkpoint-${SESSION_ANCHOR}.md"
  fi
elif [[ -f "$SNAPSHOT" ]]; then
  # Backward-compat: session started before UUID system was installed.
  # Try to read the legacy "Session name:" field written by old /rig-session-end.
  _legacy=$(grep "^\*\*Session name:\*\*" "$SNAPSHOT" 2>/dev/null \
    | sed 's/\*\*Session name:\*\* *//' | head -1 || true)
  [[ -n "$_legacy" ]] && TENTATIVE_NAME="$_legacy"
fi
# ─────────────────────────────────────────────────────────────────────────────

if [[ -f "$SNAPSHOT" ]]; then
  # Extract the header section (everything before the first --- divider) for
  # post-compaction orientation; agent can read project state without needing
  # the full snapshot file. Capped at 25 lines to guard against malformed
  # files with no --- divider producing an oversized checkpoint.
  CONTEXT_HEADER=$(awk '/^---/{exit} {print}' "$SNAPSHOT" 2>/dev/null | head -25 || true)
fi

# ── Write checkpoint ───────────────────────────────────────────────────────────

ADVISORY_HEADER="Advisory: this compact checkpoint is historical handoff context. Verify live repository state, current branch, HEAD, session identity, and open PR status before acting on it."

CHECKPOINT_TMP=$(mktemp "${CHECKPOINT}.tmp.XXXXXX") || exit 0
cat > "$CHECKPOINT_TMP" <<CPEOF
${ADVISORY_HEADER}

## Compact checkpoint — ${TIMESTAMP}

**Branch:** ${BRANCH}
**HEAD SHA:** ${HEAD_SHA}
**PR number:** ${PR_NUMBER}
**Last commit:** ${LAST_COMMIT}
**Active task:** ${ACTIVE_TASK}
**Captured at:** ${TIMESTAMP}
**Last progress entry:** ${LAST_PROGRESS}
**Session anchor:** ${SESSION_ANCHOR}
**Session tentative name:** ${TENTATIVE_NAME}

---

${CONTEXT_HEADER}
CPEOF
mv "$CHECKPOINT_TMP" "$CHECKPOINT" || exit 0

# ── Emit the checkpoint as PreCompact summary instructions ────────────────────
# Plain stdout, never JSON: PreCompact discards systemMessage/continue, and its
# stdout is the compaction summary's instruction channel (#901). The payload is
# capped at 10,000 characters, the same budget the SessionStart injection gets,
# with an explicit truncation note instead of a silent cut (#797).

if command -v python3 >/dev/null 2>&1 && [[ -f "$CHECKPOINT" ]]; then
  CHECKPOINT_F="$CHECKPOINT" python3 -c "
import os, sys
CAP = 10000
PREFIX = 'Preserve this handoff context in the compaction summary:\n\n'
NOTE = '\n\n[Checkpoint truncated to fit the 10000-character PreCompact summary budget. Run /rig-session-end to refresh it.]'
# Bytes in and UTF-8 decoded explicitly, for the same reason as the other
# hooks: under LC_ALL=C with PYTHONUTF8=0 a text read raised and the whole
# checkpoint disappeared (#851).
with open(os.environ['CHECKPOINT_F'], 'rb') as handle:
    text = handle.read().decode('utf-8', 'replace')
if len(PREFIX) + len(text) > CAP:
    keep = max(0, CAP - len(PREFIX) - len(NOTE))
    text = PREFIX + text[:keep] + NOTE
else:
    text = PREFIX + text
# Bytes out: non-ASCII checkpoint text must survive a non-UTF-8 locale.
sys.stdout.buffer.write(text[:CAP].encode('utf-8'))
" 2>/dev/null || true
fi

exit 0

#!/usr/bin/env bash
# stop.sh
#
# Handles two Claude Code hook events in one script:
#
#   Stop (fires after every agent turn)
#     Appends a session-end comment to PROGRESS.md for housekeeping; session
#     naming uses the exact active session and current conversation.
#     The snapshot timestamp belongs to the atomic snapshot writer; Stop must
#     not rewrite a shared snapshot from a stale read.
#
#   SessionEnd (fires once when the session truly terminates)
#     Source values:
#       logout / prompt_input_exit — user closed the session
#           Write .wrap-needed if /rig-session-end hasn't run and the session had meaningful
#           commits. Create a minimal checkpoint only if no snapshot exists.
#           Mark session file ended-no-wrap.
#           Clean /tmp UUID sentinel and compact checkpoint.
#       clear — context was cleared; session continues in a new context window
#           Log "context cleared". Do NOT set .wrap-needed.
#       resume — new session starting; nothing to do.
#
# Dispatch is by the `source` field in the JSON payload:
#   SessionEnd payloads carry source = logout | prompt_input_exit | clear | resume
#   Stop payloads carry no source field (empty string after parse)
#
# Never blocks (exit 0 always). Fails silently on any error.
#
# Claude Code passes: stdin — event data as JSON

REPO=$(git rev-parse --show-toplevel 2>/dev/null)
[[ -z "$REPO" ]] && exit 0

# ── Resolve RIG_DIR ───────────────────────────────────────────────────────────
RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 2

INPUT=$(cat)

# Parse source — present only in SessionEnd payloads; empty for Stop
SOURCE=""
NATIVE_SESSION_ID=""
if command -v python3 >/dev/null 2>&1; then
  _identity_input=$(printf '%s' "$INPUT" | python3 -c "
import json, sys

def emit(text):
    # Bytes out: SessionEnd payloads carry non-ASCII session ids, and text
    # stdout is ASCII-encoded under LC_ALL=C with PYTHONUTF8=0 (#851).
    sys.stdout.buffer.write((text + '\n').encode('utf-8'))

try:
    # Bytes in, UTF-8 decoded explicitly: a text read used the process locale,
    # so under LC_ALL=C with PYTHONUTF8=0 a non-ASCII payload decoded to
    # surrogates, and writing it back raised and dropped the identity (#851).
    d = json.loads(sys.stdin.buffer.read().decode('utf-8', 'replace'))
    emit(str(d.get('source', '')))
    emit(str(d.get('session_id', '')))
except Exception:
    pass
" 2>/dev/null || true)
  SOURCE=$(printf '%s' "$_identity_input" | sed -n '1p')
  NATIVE_SESSION_ID=$(printf '%s' "$_identity_input" | sed -n '2p')
fi

SNAPSHOT="$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
PROGRESS="$RIG_DIR/memory/PROGRESS.md"
WRAP_NEEDED="$RIG_DIR/memory/.wrap-needed"
SNAP_LOCK="$RIG_DIR/memory/.snapshot-write-in-progress"
SESSION_LOG="${RIG_SESSION_LOG:-/tmp/the-rig-session-$(basename "$REPO").log}"
NOW_FULL=$(date "+%Y-%m-%d %H:%M" 2>/dev/null || true)
SESSION_PID="${RIG_SESSION_PID:-$PPID}"
SESSION_FILE="${RIG_SESSION_FILE:-$RIG_DIR/memory/sessions/session-${SESSION_PID}.json}"
if [[ -n "$NATIVE_SESSION_ID" && -x "$REPO/bin/rig" ]]; then
  _resolved=$("$REPO/bin/rig" session resolve --agent "${RIG_AGENT:-claude}" --native-session-id "$NATIVE_SESSION_ID" --json 2>/dev/null) || exit 0
  SESSION_FILE=$(printf '%s' "$_resolved" | python3 -c '
import json, sys
try:
    # Same explicit UTF-8 decode and byte-safe output as the identity pass (#851).
    data = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
    sys.stdout.buffer.write((str(data["session_file"]) + "\n").encode("utf-8"))
except (ValueError, KeyError, TypeError):
    raise SystemExit(1)
' 2>/dev/null) || exit 0
  RIG_SESSION_ANCHOR=$(printf '%s' "$_resolved" | python3 -c '
import json, sys
try:
    data = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
    sys.stdout.buffer.write((str(data["anchor"]) + "\n").encode("utf-8"))
except (ValueError, KeyError, TypeError):
    raise SystemExit(1)
' 2>/dev/null) || exit 0
fi

# ── Dispatch ──────────────────────────────────────────────────────────────────

case "$SOURCE" in

  # ── SessionEnd: logout or explicit exit ────────────────────────────────────
  logout|prompt_input_exit)
    # Helpers scoped to this branch
    write_wrap_needed() {
      local reason="$1"
      if [[ -n "$NATIVE_SESSION_ID" && -x "$REPO/bin/rig" ]]; then
        RIG_SESSION_FILE="$SESSION_FILE" "$REPO/bin/rig" session obligation mark --kind wrap --json >/dev/null 2>&1 || return
      else
        # Legacy sessions have no exact native binding. Preserve the unscoped
        # reminder for explicit migration/adoption by a later /rig-session-end.
        write_unscoped_wrap_needed legacy
      fi
      echo "[$(date +%H:%M:%S)] SESSION_END: .wrap-needed written (${reason})" \
        >> "$SESSION_LOG" 2>/dev/null || true
    }

    write_unscoped_wrap_needed() {
      local kind="${1:-progress}"
      # A normal Codex launcher leaves commit stubs without a session anchor.
      # Keep their reminder without assigning the work to the exiting session.
      [[ -d "$RIG_DIR/memory" ]] || return
      WRAP_F="$WRAP_NEEDED" OBLIGATION_LOCK="$RIG_DIR/memory/.session-obligations.lock" REMINDER_KIND="$kind" python3 - 2>/dev/null <<'PY'
import fcntl, os, pathlib, tempfile, uuid
marker = pathlib.Path(os.environ["WRAP_F"])
key = "unscoped_" + os.environ["REMINDER_KIND"]
with open(os.environ["OBLIGATION_LOCK"], "a+") as lock:
    fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
    raw = marker.read_text(encoding="utf-8", errors="surrogateescape") if marker.exists() else ""
    # A fresh generation makes a concurrent wrap's observed marker hash stale,
    # even when an earlier unscoped reminder already existed.
    content = "".join(line for line in raw.splitlines(keepends=True)
                      if not line.startswith(key + "="))
    content += ("\n" if content and not content.endswith("\n") else "")
    content += key + "=" + uuid.uuid4().hex + "\n"
    fd, temp = tempfile.mkstemp(prefix=marker.name + ".tmp.", dir=str(marker.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape") as out:
            out.write(content)
            out.flush()
            os.fsync(out.fileno())
        os.replace(temp, marker)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)
PY
      echo "[$(date +%H:%M:%S)] SESSION_END: unscoped ${kind} reminder retained" \
        >> "$SESSION_LOG" 2>/dev/null || true
    }

    write_minimal_checkpoint() {
      [[ ! -d "$RIG_DIR/memory" ]] && return
      # A completed wrap or another session may already have written a full
      # shared view. A SessionEnd hook must never replace that view.
      [[ -e "$SNAPSHOT" || -L "$SNAPSHOT" ]] && return
      if [[ -f "$SNAP_LOCK" || -f "$RIG_DIR/memory/.memory-workflow-in-progress" ]]; then
        echo "[$(date +%H:%M:%S)] SESSION_END: snapshot write in progress — skipping minimal checkpoint" \
          >> "$SESSION_LOG" 2>/dev/null || true
        return
      fi
      local branch commit active_task session_anchor="" draft
      branch=$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
      commit=$(git -C "$REPO" log -1 --format="%h %s" 2>/dev/null || echo "none")
      active_task=""
      if [[ -d "$RIG_DIR/tasks/active" ]]; then
        for active_file in "$RIG_DIR/tasks/active"/*.md; do
          [[ -f "$active_file" ]] || continue
          active_task="${active_file##*/}"
          break
        done
      fi
      session_anchor="${RIG_SESSION_ANCHOR:-$(cat "/tmp/.rig-session-${SESSION_PID}.uuid" 2>/dev/null || true)}"
      draft=$(mktemp "${TMPDIR:-/tmp}/rig-snapshot-stop.XXXXXX") || return
      # Codex runs this hook through its adapter with RIG_AGENT=codex.
      case "${RIG_AGENT:-claude}" in
        codex) wrap_invocation='$rig-session-end' ;;
        claude|opencode) wrap_invocation='/rig-session-end' ;;
        *) wrap_invocation='the wrap workflow' ;;
      esac
      {
        echo "# Context Snapshot — session-end checkpoint"
        echo ""
        echo "> Minimal checkpoint written at session end by stop.sh (SessionEnd)."
        echo "> Run \`$wrap_invocation\` at the start of the next session for a full snapshot."
        echo ""
        echo "**Last updated:** $NOW_FULL — session-end checkpoint"
        echo "**Branch:** $branch"
        echo "**Last commit:** $commit"
        [[ -n "$active_task" ]] && echo "**Active task:** $active_task"
        [[ -n "$session_anchor" ]] && echo "**Session anchor:** $session_anchor"
        echo ""
        echo "---"
        echo ""
        echo "## Status"
        echo ""
        echo "Session ended without running \`$wrap_invocation\`. Run \`$wrap_invocation\` to capture full context."
      } > "$draft" 2>/dev/null || true
      if [[ -x "$REPO/bin/rig" ]] && "$REPO/bin/rig" memory write-snapshot --file "$draft" --shared-only --if-missing --json >/dev/null 2>&1; then
        echo "[$(date +%H:%M:%S)] SESSION_END: minimal checkpoint written" \
          >> "$SESSION_LOG" 2>/dev/null || true
      fi
      rm -f "$draft"
    }

    NEEDS_WRAP=false

    # Shared PROGRESS.md can contain another session's unexpanded stub. An
    # exact native session may claim only a stub tagged with its own anchor.
    # Untagged stubs retain a project reminder without claiming this session.
    # Legacy sessions retain the prior unscoped reminder behavior.
    OWN_STUB=false
    UNSCOPED_STUB=false
    if [[ -f "$PROGRESS" ]]; then
      if [[ -n "$NATIVE_SESSION_ID" && -n "${RIG_SESSION_ANCHOR:-}" ]]; then
        STUB_SCOPE=$(PROGRESS_FILE="$PROGRESS" SESSION_ANCHOR="$RIG_SESSION_ANCHOR" python3 - 2>/dev/null <<'PY'
import os, re
anchor = os.environ["SESSION_ANCHOR"]
current = None
scopes = set()
with open(os.environ["PROGRESS_FILE"], "r", encoding="utf-8", errors="surrogateescape", newline="") as progress:
    for line in progress:
        if line.startswith("## "):
            match = re.search(r"<!-- sid:([A-Za-z0-9-]+) -->", line)
            current = match.group(1) if match else None
        elif re.search(r"Auto-logged by (post-tool|post-commit) hook", line):
            if current == anchor:
                scopes.add("own")
            elif current is None:
                scopes.add("unscoped")
print(" ".join(sorted(scopes)))
PY
        ) || STUB_SCOPE=""
        [[ " $STUB_SCOPE " == *" own "* ]] && OWN_STUB=true
        [[ " $STUB_SCOPE " == *" unscoped "* ]] && UNSCOPED_STUB=true
      elif grep -Eq "Auto-logged by (post-tool|post-commit) hook" "$PROGRESS" 2>/dev/null; then
        OWN_STUB=true
      fi
    fi
    [[ "$UNSCOPED_STUB" == true ]] && write_unscoped_wrap_needed
    if [[ "$OWN_STUB" == true ]]; then
      write_wrap_needed "unexpanded stubs in PROGRESS.md"
      NEEDS_WRAP=true
    fi

    if [[ "$NEEDS_WRAP" == false ]] && [[ ! -f "$SNAPSHOT" ]] && [[ -f "$PROGRESS" ]]; then
      write_wrap_needed "no CONTEXT_SNAPSHOT.md"
      NEEDS_WRAP=true
    fi

    if [[ "$NEEDS_WRAP" == false && -z "$NATIVE_SESSION_ID" ]]; then
      # grep -c prints 0 and exits 1 when nothing matches; don't append a second 0.
      SESSION_COMMIT_COUNT=$(grep -c "PROGRESS stub:" "$SESSION_LOG" 2>/dev/null) || SESSION_COMMIT_COUNT=0
      if [[ "$SESSION_COMMIT_COUNT" -ge 2 ]]; then
        write_wrap_needed "${SESSION_COMMIT_COUNT} commits this session"
        NEEDS_WRAP=true
      fi
    fi

    [[ "$NEEDS_WRAP" == true ]] && write_minimal_checkpoint

    rm -f "$RIG_DIR/memory/.compact-checkpoint-${SESSION_PID}.md" 2>/dev/null || true
    rm -f "/tmp/.rig-session-${SESSION_PID}.uuid" 2>/dev/null || true

    if [[ -f "$SESSION_FILE" ]]; then
      SESSION_F="$SESSION_FILE" WRAP_F="$WRAP_NEEDED" END_SOURCE="$SOURCE" python3 -c "
import datetime, fcntl, json, os, tempfile
try:
    p = os.environ['SESSION_F']
    lock=open(p+'.lock','a+'); fcntl.flock(lock.fileno(),fcntl.LOCK_EX)
    # Explicit UTF-8: the default text mode uses the process locale and raised
    # on a non-ASCII session record, silently skipping the lifecycle update
    # under LC_ALL=C with PYTHONUTF8=0 (#851). surrogateescape keeps any
    # undecodable byte intact instead of rewriting the record lossily.
    with open(p, encoding='utf-8', errors='surrogateescape') as f:
        d = json.load(f)
    if d.get('schema_version') == 1:
        now=datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec='seconds')
        d['updated_at']=now; d['revision']=int(d.get('revision',0))+1
        d['lifecycle'].update({'state':'ended_no_wrap' if d.get('flags',{}).get('wrap_needed') else 'inactive','last_event':'session_end','last_event_at':now,'end_reason':os.environ['END_SOURCE']})
    else: d['status'] = 'ended-no-wrap'
    fd,tmp=tempfile.mkstemp(prefix='.session-',suffix='.tmp',dir=os.path.dirname(p))
    with os.fdopen(fd,'w',encoding='utf-8') as f: json.dump(d,f,indent=2); f.write('\n'); f.flush(); os.fsync(f.fileno())
    os.replace(tmp,p)
except Exception:
    pass
" 2>/dev/null || true
    fi

    echo "[$(date +%H:%M:%S)] SESSION_END: source=${SOURCE} — session terminated" \
      >> "$SESSION_LOG" 2>/dev/null || true
    ;;

  # ── SessionEnd: context cleared, session continues ─────────────────────────
  clear)
    echo "[$(date +%H:%M:%S)] SESSION_END: source=clear — context cleared, session continues" \
      >> "$SESSION_LOG" 2>/dev/null || true
    ;;

  # ── SessionEnd: resume (new session starting) — no action ──────────────────
  resume)
    ;;

  # ── Stop: per-turn work (source is empty for Stop events) ──────────────────
  *)
    # Append session-end marker to PROGRESS.md
    if [[ -f "$PROGRESS" ]]; then
      SESSION_UUID="${RIG_SESSION_ANCHOR:-$(cat "/tmp/.rig-session-${SESSION_PID}.uuid" 2>/dev/null || true)}"
      LAST_MEANINGFUL=$(grep -v '^[[:space:]]*$' "$PROGRESS" | tail -1)
      if [[ "$LAST_MEANINGFUL" != "<!-- session-end"* ]]; then
        if [[ -n "$SESSION_UUID" ]]; then
          printf "\n<!-- session-end %s sid:%s -->\n" "$NOW_FULL" "$SESSION_UUID" >> "$PROGRESS"
          echo "[$(date +%H:%M:%S)] STOP: session-end marker appended ($NOW_FULL sid:$SESSION_UUID)" \
            >> "$SESSION_LOG" 2>/dev/null || true
        else
          printf "\n<!-- session-end %s -->\n" "$NOW_FULL" >> "$PROGRESS"
          echo "[$(date +%H:%M:%S)] STOP: session-end marker appended ($NOW_FULL, no UUID)" \
            >> "$SESSION_LOG" 2>/dev/null || true
        fi
      else
        echo "[$(date +%H:%M:%S)] STOP: session-end marker already present — skipped" \
          >> "$SESSION_LOG" 2>/dev/null || true
      fi
    fi
    ;;

esac

exit 0

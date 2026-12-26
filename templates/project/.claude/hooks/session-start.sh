#!/usr/bin/env bash
# session-start.sh
#
# Runs at Claude Code session start (SessionStart event).
# Injects context before the first turn so the agent is oriented without
# relying on instruction-dependent file reading — hook-enforced orientation.
#
# Source values and behaviour:
#   startup / resume  — inject CONTEXT_SNAPSHOT.md + housekeeping flag warnings
#   compact           — inject .compact-checkpoint.md written by pre-compact.sh;
#                       falls back to CONTEXT_SNAPSHOT.md if checkpoint absent.
#                       This is the path that delivers a compact checkpoint to
#                       the model: PostCompact discards hook output (#901).
#   clear             — inject minimal orientation (project name + run /rig-status)
#
# Session identity: creates $RIG_DIR/memory/sessions/session-{PPID}.json and
# /tmp/.rig-session-{PPID}.uuid on startup/resume/compact/clear. These anchor
# all PROGRESS entries and session-end markers to a specific session, enabling
# multi-session isolation and post-compaction name recovery.
#
# Output: JSON with hookSpecificOutput.additionalContext and, on a resumed or
# forked session that carries the provider's resume metadata, a user-visible
# top-level systemMessage naming that session state. When the same payload
# reports an expired prompt cache or a cache write at or above the threshold,
# that one line also carries an explicitly estimated cost (#964).
# Falls through silently (exit 0, no output) on any error or missing files.

REPO=$(git rev-parse --show-toplevel 2>/dev/null)
[[ -z "$REPO" ]] && exit 0

RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 2

# ── Provider-correct housekeeping reminders ──────────────────────────────────
# Keep this block identical in prompt-submit.sh and session-start.sh; a test
# compares the two copies. It reads only local files and Git objects, because
# UserPromptSubmit must never wait on the network.

# Print a Rig workflow invocation in the active provider's syntax, or a
# provider-neutral name when the provider is unknown. Keep in sync with
# tip_invocation() in .rig/contextual-tips.sh.
rig_workflow_invocation() {
  case "${RIG_AGENT:-claude}" in
    claude|opencode) printf '/%s' "$1" ;;
    codex) printf '$%s' "$1" ;;
    *) printf 'the %s workflow' "$1" ;;
  esac
}

# Print how long ago an ISO-8601 timestamp with a UTC offset was, or nothing.
rig_merge_age() {
  command -v python3 >/dev/null 2>&1 || return 0
  python3 -c '
import datetime, sys
try:
    then = datetime.datetime.fromisoformat(sys.argv[1])
    if then.tzinfo is None:
        raise ValueError
    seconds = int((datetime.datetime.now(datetime.timezone.utc) - then).total_seconds())
    if seconds < 0:
        raise ValueError
    if seconds < 60:
        print("just now")
    else:
        count, unit = ((seconds // 60, "minute") if seconds < 3600 else
                       (seconds // 3600, "hour") if seconds < 86400 else
                       (seconds // 86400, "day"))
        print("%d %s%s ago" % (count, unit, "" if count == 1 else "s"))
except (ValueError, OverflowError):
    pass
' "$1" 2>/dev/null || true
}

# Print " Merge: <short SHA> (<subject or PR #N: title>) at <time>, <age>."
# from a .post-merge-pending marker. Marker values are untrusted data: only a
# hexadecimal SHA is ever passed to Git.
rig_merge_detail() {
  local marker="$1" sha merged_at label subject pr title age detail=""
  sha=$(sed -n 's/^merge_sha=//p' "$marker" 2>/dev/null | head -1)
  merged_at=$(sed -n 's/^merged_at=//p' "$marker" 2>/dev/null | head -1)
  [[ "$sha" == unknown ]] && sha=""
  [[ "$merged_at" == unknown ]] && merged_at=""
  if [[ -n "$sha" ]]; then
    label="$sha"
    if [[ "$sha" =~ ^[0-9a-fA-F]{7,64}$ ]] && git -C "$REPO" cat-file -e "${sha}^{commit}" 2>/dev/null; then
      label=$(git -C "$REPO" rev-parse --short "$sha" 2>/dev/null || printf '%s' "$sha")
      subject=$(git -C "$REPO" log -1 --format=%s "$sha" 2>/dev/null || true)
      pr=$(printf '%s' "$subject" | sed -n 's/^Merge pull request #\([0-9][0-9]*\) .*/\1/p')
      if [[ -n "$pr" ]]; then
        title=$(git -C "$REPO" log -1 --format=%b "$sha" 2>/dev/null | sed -n '/[^[:space:]]/{p;q;}')
        subject="PR #${pr}${title:+: $title}"
      fi
      [[ -n "$subject" ]] && label+=" ($subject)"
    fi
    detail=" Merge: $label"
  fi
  if [[ -n "$merged_at" ]]; then
    age=$(rig_merge_age "$merged_at")
    if [[ -n "$detail" ]]; then
      detail+=" at $merged_at"
    else
      detail=" Merged at $merged_at"
    fi
    [[ -n "$age" ]] && detail+=", $age"
  fi
  [[ -n "$detail" ]] && detail+="."
  printf '%s' "$detail"
}

# Print the pending-merge reminder in the active provider's syntax.
rig_post_merge_warning() {
  local invocation
  invocation=$(rig_workflow_invocation rig-post-merge)
  printf '⚠️ A merge landed since %s was last run.%s Memory may not reflect the merged state. Run %s now — or say '"'"'skip for current task'"'"' to proceed without clearing the reminder.' \
    "$invocation" "$(rig_merge_detail "$1")" "$invocation"
}

# Print the missed-wrap reminder in the active provider's syntax.
rig_wrap_warning() {
  local invocation
  invocation=$(rig_workflow_invocation rig-session-end)
  printf '⚠️ The last session ended without running %s. CONTEXT_SNAPSHOT.md may be stale and PROGRESS.md has unexpanded entries. Run %s now to capture session state before starting new work — or say '"'"'skip wrap'"'"' to proceed anyway.' \
    "$invocation" "$invocation"
}

# Print the active session anchor for wrap attribution, reading it from a
# session record file only when no anchor was supplied.
rig_wrap_anchor_from_file() {
  local anchor="${1:-}" file="${2:-}"
  if [[ -z "$anchor" && -n "$file" && -f "$file" ]] && command -v python3 >/dev/null 2>&1; then
    anchor=$(SESSION_F="$file" python3 -c 'import json, os
try:
    value = json.load(open(os.environ["SESSION_F"])).get("anchor")
    if isinstance(value, str):
        print(value, end="")
except Exception:
    pass' 2>/dev/null || true)
  fi
  printf '%s' "$anchor"
}

# Classify a wrap marker relative to the active session anchor. Prints one of:
#   none    — no marker file
#   current — the marker names this session's anchor
#   legacy  — the marker is empty or carries unscoped legacy content
#   other   — the marker names only other sessions' anchors
#   project — the marker carries only non-blocking unscoped_progress lines
rig_wrap_marker_class() {
  local marker="$1" anchor="${2:-}" line value
  local any_line=0 has_current=0 has_other=0 has_legacy=0 has_project=0
  [[ -f "$marker" ]] || { printf 'none'; return 0; }
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*$ ]] && continue
    any_line=1
    if [[ "$line" == anchor=* ]]; then
      value="${line#anchor=}"
      if [[ -z "${value//[[:space:]]/}" ]]; then
        has_legacy=1
      elif [[ -n "$anchor" && "$line" == "anchor=$anchor" ]]; then
        has_current=1
      else
        has_other=1
      fi
    elif [[ "$line" == unscoped_progress=* ]]; then
      value="${line#unscoped_progress=}"
      if [[ -z "${value//[[:space:]]/}" ]]; then
        has_legacy=1
      else
        has_project=1
      fi
    else
      has_legacy=1
    fi
  done < "$marker"
  if [[ "$has_current" == 1 ]]; then
    printf 'current'
  elif [[ "$has_legacy" == 1 || "$any_line" == 0 ]]; then
    printf 'legacy'
  elif [[ "$has_other" == 1 ]]; then
    printf 'other'
  elif [[ "$has_project" == 1 ]]; then
    printf 'project'
  else
    printf 'legacy'
  fi
}

# Classify a post-merge marker relative to the active session anchor. Prints:
#   none     - no marker file
#   current  - valid marker owned by this session
#   other    - valid marker owned by another session
#   unscoped - valid marker with no session anchor
#   legacy   - empty or malformed marker without merge_sha
rig_post_merge_marker_class() {
  local marker="$1" anchor="${2:-}" line key value sha="" marker_anchor=""
  [[ -f "$marker" ]] || { printf 'none'; return 0; }
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" == *=* ]] || continue
    key="${line%%=*}"; value="${line#*=}"
    case "$key" in
      merge_sha) sha="$value";;
      anchor) marker_anchor="$value";;
    esac
  done < "$marker"
  if [[ -z "${sha//[[:space:]]/}" ]]; then
    printf 'legacy'; return 0
  fi
  if [[ -n "${marker_anchor//[[:space:]]/}" ]]; then
    if [[ -n "$anchor" && "$marker_anchor" == "$anchor" ]]; then
      printf 'current'
    else
      printf 'other'
    fi
  else
    printf 'unscoped'
  fi
}
# ── End provider-correct housekeeping reminders ──────────────────────────────

# ── Resume cost thresholds (#964) ─────────────────────────────────────────────
# Claude Code reports estimated_cache_write_usd on resume/fork. Both values are
# fixed constants, not environment overrides. 0.50 is a product choice: the
# #807 research (section 6) flags the missing provider guidance but names no
# figure. An expired cache fires regardless of the figure. A value above the
# display ceiling is not a credible cache write, so its figure is omitted.
RIG_RESUME_CACHE_WRITE_WARN_USD=0.50
RIG_RESUME_COST_DISPLAY_MAX_USD=1000

INPUT=$(cat)

# Parse source from stdin JSON
SOURCE=""
NATIVE_SESSION_ID=""
ROOT_SESSION_ID=""
PARENT_NATIVE_SESSION_ID=""
NATIVE_TITLE=""
AGENT_ID=""
HAS_RESUME_METADATA=""
RESUME_COST_NOTE=""
if command -v python3 >/dev/null 2>&1; then
  _identity_input=$(printf '%s' "$INPUT" | RIG_RESUME_CACHE_WRITE_WARN_USD="$RIG_RESUME_CACHE_WRITE_WARN_USD" RIG_RESUME_COST_DISPLAY_MAX_USD="$RIG_RESUME_COST_DISPLAY_MAX_USD" python3 -c "
import json, math, os, sys
try:
    # Bytes in, UTF-8 decoded explicitly: the payload is not ASCII, and the
    # process locale must not decide how it is read (#813).
    d=json.loads(sys.stdin.buffer.read().decode('utf-8', 'replace'))
    def text(value): return value if isinstance(value, str) else ''
    # Claude Code v2.1.251+ adds these fields only on resume/fork. Their
    # presence is the version gate: a provider that omits every one of them
    # must produce exactly today's output (#881).
    resume_fields = ('seconds_since_last_response', 'context_tokens',
                     'prompt_cache_likely_expired', 'estimated_cache_write_usd')
    def token_text(value):
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            return ''
        try:
            if not math.isfinite(value) or value <= 0:
                return ''
        except OverflowError:
            return ''
        return '{:,}'.format(int(value))
    def usd_value(value):
        if isinstance(value, bool):
            return None
        if isinstance(value, str):
            try:
                value = float(value)
            except (ValueError, OverflowError):
                return None
        if not isinstance(value, (int, float)):
            return None
        try:
            value = float(value)
        except (ValueError, OverflowError):
            return None
        if not math.isfinite(value) or value <= 0:
            return None
        max_usd = float(os.environ.get('RIG_RESUME_COST_DISPLAY_MAX_USD') or 0)
        if max_usd > 0 and value > max_usd:
            return None
        return value
    # One user-visible line, never unconditional: the cache must be reported
    # expired, or the estimated write must reach the threshold. The provider
    # calls the figure an estimate, so the text says so and a missing or
    # non-finite number is never invented.
    usd = usd_value(d.get('estimated_cache_write_usd'))
    expired = d.get('prompt_cache_likely_expired') is True
    threshold = float(os.environ.get('RIG_RESUME_CACHE_WRITE_WARN_USD') or 0)
    above = usd is not None and threshold > 0 and usd >= threshold
    cost = ''
    if expired or above:
        parts = []
        if expired:
            parts.append('Prompt cache likely expired')
        if usd is not None:
            detail = 'estimated \$%.2f cache write' % usd
            tokens = token_text(d.get('context_tokens'))
            if tokens:
                detail += ' for %s context tokens' % tokens
            parts.append(detail)
        elif expired:
            parts.append('the next turn rebuilds it')
        cost = '; '.join(parts) + '.'
        cost = cost[:1].upper() + cost[1:]
    print(json.dumps([
        text(d.get('source')), text(d.get('session_id')),
        text(d.get('root_session_id', d.get('rootSessionId'))),
        text(d.get('forked_from_id', d.get('forkedFromId'))
             or d.get('parent_session_id') or d.get('parentSessionId')),
        text(d.get('session_title')), text(d.get('agent_id')),
        1 if any(field in d for field in resume_fields) else 0,
        cost
    ]))
except Exception:
    pass
" 2>/dev/null || true)
  SOURCE=$(printf '%s' "$_identity_input" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))[0])' 2>/dev/null || true)
  NATIVE_SESSION_ID=$(printf '%s' "$_identity_input" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))[1])' 2>/dev/null || true)
  ROOT_SESSION_ID=$(printf '%s' "$_identity_input" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))[2])' 2>/dev/null || true)
  PARENT_NATIVE_SESSION_ID=$(printf '%s' "$_identity_input" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))[3])' 2>/dev/null || true)
  # Bytes out for the title: it is user text and may be non-ASCII, so text
  # stdout would raise and drop it under LC_ALL=C with PYTHONUTF8=0 (#851).
  NATIVE_TITLE=$(printf '%s' "$_identity_input" | python3 -c '
import json, sys
try:
    value = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))[4]
    sys.stdout.buffer.write((str(value) + "\n").encode("utf-8"))
except (ValueError, IndexError, TypeError):
    pass
' 2>/dev/null || true)
  AGENT_ID=$(printf '%s' "$_identity_input" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))[5])' 2>/dev/null || true)
  HAS_RESUME_METADATA=$(printf '%s' "$_identity_input" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))[6])' 2>/dev/null || true)
  RESUME_COST_NOTE=$(printf '%s' "$_identity_input" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))[7])' 2>/dev/null || true)
fi

SNAPSHOT="$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
WRAP_NEEDED="$RIG_DIR/memory/.wrap-needed"
POST_MERGE_PENDING="$RIG_DIR/memory/.post-merge-pending"
SESSION_DIR="$RIG_DIR/memory/sessions"
SESSION_PID="${RIG_SESSION_PID:-$PPID}"
SESSION_FILE="${RIG_SESSION_FILE:-$SESSION_DIR/session-${SESSION_PID}.json}"

# A documented native hook ID is authoritative. Bind it before any lifecycle
# work; launcher/PID files are migration hints only and cannot override it.
if [[ -n "$NATIVE_SESSION_ID" && -n "$AGENT_ID" && -x "$REPO/bin/rig" ]]; then
  # Provider-documented subagent hooks retain the root session ID and add
  # agent_id. Resolve read-only: a child must never bootstrap or rename a root.
  BIND_RESULT=$("$REPO/bin/rig" session resolve --agent "${RIG_AGENT:-claude}" --native-session-id "$NATIVE_SESSION_ID" --json 2>/dev/null) || exit 0
  SESSION_FILE=$(printf '%s' "$BIND_RESULT" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))["session_file"])' 2>/dev/null) || exit 0
  SESSION_UUID=$(printf '%s' "$BIND_RESULT" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))["anchor"])' 2>/dev/null) || exit 0
  export RIG_SESSION_FILE="$SESSION_FILE" RIG_SESSION_ANCHOR="$SESSION_UUID"
elif [[ -n "$NATIVE_SESSION_ID" && -x "$REPO/bin/rig" ]]; then
  BIND_ARGS=(--agent "${RIG_AGENT:-claude}" --native-session-id "$NATIVE_SESSION_ID" --source "$SOURCE")
  [[ -n "$ROOT_SESSION_ID" ]] && BIND_ARGS+=(--root-session-id "$ROOT_SESSION_ID")
  [[ -n "$PARENT_NATIVE_SESSION_ID" ]] && BIND_ARGS+=(--parent-native-session-id "$PARENT_NATIVE_SESSION_ID")
  [[ -n "$NATIVE_TITLE" ]] && BIND_ARGS+=(--native-title "$NATIVE_TITLE")
  [[ "$SOURCE" == resume ]] && BIND_ARGS+=(--allow-continuation)
  BIND_RESULT=$(RIG_SESSION_PID="$SESSION_PID" "$REPO/bin/rig" session bind "${BIND_ARGS[@]}" 2>/dev/null) || exit 0
  SESSION_FILE=$(printf '%s' "$BIND_RESULT" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))["session_file"])' 2>/dev/null) || exit 0
  SESSION_UUID=$(printf '%s' "$BIND_RESULT" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))["anchor"])' 2>/dev/null) || exit 0
  export RIG_SESSION_FILE="$SESSION_FILE" RIG_SESSION_ANCHOR="$SESSION_UUID"
fi

# ── Context snapshot size (#797) ──────────────────────────────────────────────
# Claude Code replaces the SessionStart additionalContext payload with a file
# path plus a 2,000-character preview when it exceeds 10,000 characters, and it
# never tells the model to read the file. These two values are the hook's copy
# of the threshold; `bin/rig doctor`'s context_snapshot_size check carries an
# identical documented pair, and tests/test_session_start_clear.bats asserts
# the two copies never drift.
RIG_CONTEXT_SNAPSHOT_WARN_CHARS=8000
RIG_CONTEXT_SNAPSHOT_CAP_CHARS=10000

# Count characters (Unicode code points), not bytes. Python decodes the UTF-8
# input explicitly, so this is independent of the caller's locale: under
# LC_ALL=C bash's ${#var} would count bytes instead. Python is the single
# counting helper for the hook; the doctor's check uses len() on decoded text,
# so both places count identically. emit_context() already requires python3 to
# produce any output, so the ${#1} fallback never affects a real payload.
snapshot_char_count() {
  local size
  size=$(printf '%s' "$1" | python3 -c 'import sys; print(len(sys.stdin.buffer.read().decode("utf-8", "replace")))' 2>/dev/null || true)
  if [[ -n "$size" ]]; then
    printf '%s' "$size"
  else
    printf '%s' "${#1}"
  fi
}

# Print a prepended warning when the snapshot is at or above the warn
# threshold, or nothing below it. Kept short: the warning is itself injected
# context, and it leads the payload so the model sees it first.
snapshot_size_warning() {
  local text="$1" size invocation
  size=$(snapshot_char_count "$text")
  [[ "$size" -ge "$RIG_CONTEXT_SNAPSHOT_WARN_CHARS" ]] || return 0
  invocation=$(rig_workflow_invocation rig-session-end)
  printf '⚠️ CONTEXT SNAPSHOT NEAR CAP: %s chars (injection cap %s). Above the cap Claude Code replaces this context with a 2,000-character preview and never tells the model to read the file, so an over-budget snapshot is truncated here — read %s for the full text. Run %s and trim it under %s chars.' \
    "$size" "$RIG_CONTEXT_SNAPSHOT_CAP_CHARS" "$SNAPSHOT" "$invocation" "$RIG_CONTEXT_SNAPSHOT_WARN_CHARS"
}

# Assemble the injected context in a fixed order: the size warning, the voice
# line, other warnings, snapshot, then tips. The voice is a leading instruction
# so it governs the whole response, but never outranks a size warning.
assemble_context() {
  local context="$1" warnings="$2" tips="$3" warning="$4" voice="${5:-}" out
  out="$context"
  [[ -n "$warnings" ]] && out="${warnings}"$'\n\n---\n\n'"${out}"
  [[ -n "$tips" ]]     && out="${out}"$'\n\n---\n\n'"Rig tip relay: say exactly this to the user before other work: ${tips}"
  [[ -n "$voice" ]]    && out="${voice}"$'\n\n---\n\n'"${out}"
  [[ -n "$warning" ]]  && out="${warning}"$'\n\n---\n\n'"${out}"
  printf '%s' "$out"
}

# Return the first $2 characters of $1, decoding UTF-8 explicitly so a
# non-UTF-8 locale (LC_ALL=C) cannot make bash slice bytes and split a
# multibyte character.
truncate_chars() {
  local text="$1" keep="$2"
  if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$text" | KEEP="$keep" python3 -c 'import os, sys
n = int(os.environ["KEEP"])
text = sys.stdin.buffer.read().decode("utf-8", "replace")
# Bytes out as well: text stdout would be ASCII-encoded under LC_ALL=C with
# PYTHONUTF8=0 and raise on the very characters this helper exists to keep.
sys.stdout.buffer.write(text[:n].encode("utf-8"))' && return 0
  fi
  printf '%s' "${text:0:$keep}"
}

# Keep the payload at or under the cap when the warning would otherwise push
# it over: remove exactly the overflow from the snapshot, leaving the warning
# and every other block intact. Deterministic truncation is better than the
# provider's silent 2,000-character preview (#797).
build_context() {
  local context="$1" warnings="$2" tips="$3" warning="$4" voice="${5:-}" full excess keep
  # The sentinel keeps command substitution from stripping trailing newlines
  # before they are counted; otherwise an ending newline makes `excess` too
  # small by one per newline and the final payload lands over the cap.
  full=$(assemble_context "$context" "$warnings" "$tips" "$warning" "$voice"; printf x)
  full=${full%x}
  if [[ -n "$warning" ]]; then
    excess=$(( $(snapshot_char_count "$full") - RIG_CONTEXT_SNAPSHOT_CAP_CHARS ))
    if [[ "$excess" -gt 0 ]]; then
      keep=$(( $(snapshot_char_count "$context") - excess ))
      [[ "$keep" -lt 0 ]] && keep=0
      # The sentinel keeps truncate_chars' trailing newlines from being
      # stripped by command substitution, so the payload lands exactly on
      # the cap rather than just under it.
      context=$(truncate_chars "$context" "$keep"; printf x)
      context=${context%x}
      full=$(assemble_context "$context" "$warnings" "$tips" "$warning" "$voice"; printf x)
      full=${full%x}
    fi
  fi
  printf '%s' "$full"
}

# Keep the checkpoint's leading header (through its "---" divider) intact and
# truncate only the body to $2 characters.
keep_checkpoint_header() {
  local text="$1" budget="$2"
  if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$text" | BUDGET="$budget" python3 -c 'import os, sys
budget = int(os.environ["BUDGET"])
text = sys.stdin.buffer.read().decode("utf-8", "replace")
marker = "\n---\n"
index = text.find(marker)
header = text[:index + len(marker)] if index >= 0 else ""
if len(header) >= budget:
    sys.stdout.buffer.write(header[:budget].encode("utf-8"))
else:
    sys.stdout.buffer.write((header + text[len(header):len(header) + (budget - len(header))]).encode("utf-8"))' && return 0
  fi
  printf '%s' "$text" | cut -c1-"$budget"
}

# Same cap guarantee for compact checkpoints: keep the metadata header, cut the
# body, and spend the leftover on a short truncation note.
CHECKPOINT_TRUNCATION_NOTE="Checkpoint truncated to fit Claude Code's 10000-character injection cap. Run /rig-session-end to refresh it."
fit_checkpoint() {
  local context="$1" warnings="$2" note="$3" voice="${4:-}" full excess keep kept
  # Same sentinel rule as build_context: count the checkpoint's trailing
  # newlines instead of letting command substitution hide them.
  full=$(assemble_context "$context" "$warnings" "" "" "$voice"; printf x)
  full=${full%x}
  excess=$(( $(snapshot_char_count "$full") + $(snapshot_char_count "$note") + 2 - RIG_CONTEXT_SNAPSHOT_CAP_CHARS ))
  if [[ "$excess" -le 0 ]]; then
    printf '%s' "$full"
    return 0
  fi
  keep=$(( $(snapshot_char_count "$context") - excess ))
  [[ "$keep" -lt 0 ]] && keep=0
  kept=$(keep_checkpoint_header "$context" "$keep"; printf x)
  kept=${kept%x}
  assemble_context "${kept}"$'\n\n'"${note}" "$warnings" "" "" "$voice"
}

# ── Helpers ───────────────────────────────────────────────────────────────────

flag_warnings() {
  local w="" wrap_anchor=""
  wrap_anchor=$(rig_wrap_anchor_from_file "${SESSION_UUID:-${RIG_SESSION_ANCHOR:-}}" "$SESSION_FILE")
  case "$(rig_wrap_marker_class "$WRAP_NEEDED" "$wrap_anchor")" in
    current|legacy) w+="$(rig_wrap_warning)";;
  esac
  if [[ "$(rig_post_merge_marker_class "$POST_MERGE_PENDING" "$wrap_anchor")" != none ]]; then
    [[ -n "$w" ]] && w+=$'\n\n'
    w+="$(rig_post_merge_warning "$POST_MERGE_PENDING")"
  fi
  printf '%s' "$w"
}

# Print an advisory when the checkpoint's recorded branch or HEAD no longer
# match the live repository, or nothing. PostCompact cannot deliver content to
# the model (#901), so this stale-context warning lives where the checkpoint is
# actually injected: the SessionStart that follows compaction.
checkpoint_staleness_note() {
  local file="$1" stored_branch stored_head live_branch live_head reasons=""
  [[ -f "$file" ]] || return 0
  stored_branch=$(sed -n 's/^\*\*Branch:\*\* //p' "$file" 2>/dev/null | head -1)
  stored_head=$(sed -n 's/^\*\*HEAD SHA:\*\* //p' "$file" 2>/dev/null | head -1)
  live_branch=$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
  live_head=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || true)
  if [[ -n "$stored_branch" && -n "$live_branch" && "$stored_branch" != "$live_branch" ]]; then
    reasons="branch changed from ${stored_branch} to ${live_branch}"
  fi
  if [[ -n "$stored_head" && -n "$live_head" && "$stored_head" != "$live_head" ]]; then
    [[ -n "$reasons" ]] && reasons+="; "
    reasons+="HEAD changed from ${stored_head} to ${live_head}"
  fi
  [[ -z "$reasons" ]] && return 0
  printf '⚠️ Advisory: compact checkpoint is stale (%s). Treat it as historical context and verify live repository state before continuing.' "$reasons"
}

# Print the user-visible session-state notice for a resume or fork, or
# nothing. The notice is user-facing, so it goes in systemMessage; a line in
# additionalContext would spend the model's context and stay invisible (#881).
# Resume metadata is the version gate: when every resume-only field is absent,
# the provider predates them and the hook returns today's output unchanged.
# The cost note (#964) is appended to that same line only when the payload
# earned it; an empty note leaves the old text byte-for-byte unchanged.
session_state_message() {
  local source="$1" native="$2" parent="$3" metadata="$4" cost="${5:-}"
  [[ "$metadata" == 1 ]] || return 0
  case "$source" in
    resume)
      [[ -n "$native" ]] || return 0
      printf 'Rig: resumed session %s.%s' "$native" "${cost:+ $cost}"
      ;;
    fork)
      if [[ -n "$native" && -n "$parent" ]]; then
        printf 'Rig: forked session %s from parent %s.%s' "$native" "$parent" "${cost:+ $cost}"
      elif [[ -n "$native" ]]; then
        printf 'Rig: forked session %s.%s' "$native" "${cost:+ $cost}"
      fi
      ;;
  esac
}

emit_context() {
  local ctx="$1" msg="${2:-}"
  # Returns nonzero when no provider-facing JSON was written, so a caller can
  # withhold a tip's sentinel until delivery actually happened.
  if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$ctx" | RIG_SYSTEM_MESSAGE="$msg" \
      RIG_SYSTEM_MESSAGE_CAP="$RIG_CONTEXT_SNAPSHOT_CAP_CHARS" python3 -c "
import json, os, sys
# Decode the payload as UTF-8 explicitly. Reading stdin as text uses the
# process locale, so under LC_ALL=C with PYTHONUTF8=0 every byte of a
# multibyte character became a surrogate here and the model received
# mojibake (#813).
ctx = sys.stdin.buffer.read().decode('utf-8', 'replace')
out = {
    'hookSpecificOutput': {
        'hookEventName': 'SessionStart',
        'additionalContext': ctx
    }
}
title = os.environ.get('RIG_PUBLIC_SESSION_TITLE', '')
if title:
    out['hookSpecificOutput']['sessionTitle'] = title
# The systemMessage key is added only when present, so a fresh session and a
# provider without the resume fields both serialise byte-for-byte as before.
msg = os.environ.get('RIG_SYSTEM_MESSAGE', '')
cap = int(os.environ.get('RIG_SYSTEM_MESSAGE_CAP') or 0)
if msg:
    out['systemMessage'] = msg[:cap] if cap > 0 else msg
# Write bytes, not locale-encoded text: json.dumps escapes non-ASCII, so the
# payload is ASCII either way, but stdout must never depend on the caller.
sys.stdout.buffer.write((json.dumps(out) + '\n').encode('utf-8'))
" 2>/dev/null && return 0
  fi
  return 1
}

# Create a new session file and /tmp UUID sentinel for this process.
# Uses env vars for all dynamic values to avoid injection via branch names.
create_session_identity() {
  mkdir -p "$SESSION_DIR"
  local branch uuid started
  branch=$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
  uuid=$(python3 -c "import uuid; print(str(uuid.uuid4())[:8])" 2>/dev/null \
    || printf '%s' "$(date +%s)" | md5sum 2>/dev/null | cut -c1-8 \
    || date +%s)
  started=$(date -Iseconds 2>/dev/null || date +%Y-%m-%dT%H:%M:%S)
  [[ -n "${RIG_SESSION_ANCHOR:-}" ]] && uuid="$RIG_SESSION_ANCHOR"
  RIG_ANC="$uuid" RIG_PID="$SESSION_PID" RIG_STARTED="$started" RIG_BRANCH="$branch" \
  python3 -c "
import json, os
print(json.dumps({
    'anchor': os.environ['RIG_ANC'],
    'pid': int(os.environ['RIG_PID']),
    'started_at': os.environ['RIG_STARTED'],
    'branch': os.environ['RIG_BRANCH'],
    'tentative_name': None,
    'final_name': None,
    'status': 'active'
}, indent=2))
" 2>/dev/null > "$SESSION_FILE" || true
  printf '%s' "$uuid" > "/tmp/.rig-session-${SESSION_PID}.uuid" 2>/dev/null || true
}

# Print "<token>\t<line>" for a non-default active vibe. The token is
# "<epoch>:<name>:<intensity>" and is recorded per session so the per-prompt
# surface stays silent until the next switch. The line is empty for the shipped
# default and for neutral; a switch to either is announced by prompt-submit
# instead, because at session start there is no stale voice to clear.
# The cast, its names, and its backstories live in the canonical rig-vibe CLI;
# this hook only reads its JSON and adds the intensity clause. An absent CLI,
# unreadable state, or unexpected payload yields no line and no error.
rig_vibe_state() {
  command -v python3 >/dev/null 2>&1 || return 0
  local cli="" candidate current list
  for candidate in "$REPO/bin/rig-vibe" \
    "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/bin/rig-vibe" \
    "${CODEX_HOME:-$HOME/.agents}/bin/rig-vibe"; do
    if [[ -x "$candidate" ]]; then
      cli="$candidate"
      break
    fi
  done
  [[ -n "$cli" ]] || return 0
  current=$("$cli" current --json 2>/dev/null) || return 0
  [[ -n "$current" ]] || return 0
  list=$("$cli" list --json 2>/dev/null) || return 0
  [[ -n "$list" ]] || return 0
  printf '%s\n%s\n' "$current" "$list" | python3 -c '
import json, re, sys
try:
    lines = sys.stdin.buffer.read().decode("utf-8", "replace").splitlines()
    current = json.loads(lines[0])
    listing = json.loads(lines[1])
except (ValueError, IndexError, TypeError):
    raise SystemExit(0)
if not isinstance(current, dict) or current.get("ok") is not True:
    raise SystemExit(0)
name = current.get("name")
intensity = current.get("intensity")
epoch = current.get("epoch")
if (not isinstance(name, str) or not re.match(r"^[a-z][a-z0-9-]*$", name)
        or intensity not in ("low", "normal") or type(epoch) is not int or epoch < 0):
    raise SystemExit(0)
token = "%d:%s:%s" % (epoch, name, intensity)
line = ""
# The shipped default and neutral inject nothing at session start.
if current.get("default") is not True and name != "neutral" and not (name == "avery" and intensity == "normal"):
    backstory = ""
    rows = listing.get("vibes") if isinstance(listing, dict) else None
    if isinstance(rows, list):
        for row in rows:
            if isinstance(row, dict) and row.get("name") == name:
                if isinstance(row.get("backstory"), str):
                    backstory = row["backstory"].strip()
                break
    if backstory and "\n" not in backstory:
        clause = "Keep it to an opening clause." if intensity == "low" else "At most one aside."
        candidate = ("Rig voice: %s (%s). %s %s Narration only; errors, gates, and technical "
                     "output never change." % (name, intensity, backstory, clause))
        if len(candidate) <= 300:
            line = candidate
# Bytes out: the line may carry non-ASCII from the CLI.
sys.stdout.buffer.write((token + "\t" + line).encode("utf-8"))
'
}

# Restore /tmp UUID from an existing session file (e.g. after tmp cleanse or restart).
restore_session_uuid() {
  local existing_uuid
  # Pass SESSION_FILE via env var — avoids python3 SyntaxError if path contains a quote.
  existing_uuid=$(SESSION_F="$SESSION_FILE" python3 -c "
import json, os
try:
    print(json.load(open(os.environ['SESSION_F'])).get('anchor',''))
except Exception:
    pass
" 2>/dev/null || true)
  [[ -n "$existing_uuid" ]] && printf '%s' "$existing_uuid" > "/tmp/.rig-session-${SESSION_PID}.uuid" 2>/dev/null || true
}

# ── Dispatch by source ────────────────────────────────────────────────────────

case "$SOURCE" in
  startup|resume|fork)
    # ── Create or restore session identity ───────────────────────────────────
    if [[ ! -f "$SESSION_FILE" ]]; then
      create_session_identity
    else
      # Always restore /tmp sentinel — may have been cleared by tmp cleanse or restart
      restore_session_uuid
    fi
    # ─────────────────────────────────────────────────────────────────────────

    # Passive cleanup: remove stale compact checkpoints older than 1 day.
    find "$RIG_DIR/memory" -name ".compact-checkpoint-*.md" -mtime +1 -delete 2>/dev/null || true

    # A missing snapshot suppresses only the snapshot block. Tips, housekeeping
    # warnings, and the voice line still emit, so a snapshot-less project is
    # not silently denied every session-start surface (#1076).
    CONTEXT=""
    SNAPSHOT_WARNING=""
    HAS_SNAPSHOT=false
    if [[ -f "$SNAPSHOT" ]]; then
      HAS_SNAPSHOT=true
      # Read the snapshot without command-substitution trimming its trailing
      # newlines, so the size counted here matches the file the doctor measures.
      CONTEXT=$(cat "$SNAPSHOT"; printf x)
      CONTEXT=${CONTEXT%x}
      SNAPSHOT_WARNING=$(snapshot_size_warning "$CONTEXT")
    fi
    WARNINGS=$(flag_warnings)
    VIBE_STATE=$(rig_vibe_state 2>/dev/null || true)
    VIBE_TOKEN=""
    VOICE=""
    if [[ "$VIBE_STATE" == *$'\t'* ]]; then
      VIBE_TOKEN="${VIBE_STATE%%$'\t'*}"
      VOICE="${VIBE_STATE#*$'\t'}"
    fi

    # Select the tip but do not mark it yet: the sentinel is spent only after
    # the provider-facing JSON is written. Session start and the first prompt
    # share one visible turn, so a delivered startup tip leaves a per-session
    # turn marker that the next prompt consumes instead of emitting a second
    # tip; the deferred candidate stays unspent for the prompt after that.
    TIP_SELECTION=""
    TIP_ID=""
    TIPS=""
    TIP_SESSION_KEY="${SESSION_UUID:-${NATIVE_SESSION_ID:-$SESSION_PID}}"
    TIP_SESSION_KEY=$(printf '%s' "$TIP_SESSION_KEY" | tr -c 'A-Za-z0-9._-' '_')
    TIP_TURN_MARKER="$RIG_DIR/memory/tips/.tip-turn-${TIP_SESSION_KEY}"
    rm -f "$TIP_TURN_MARKER" 2>/dev/null || true
    if [[ -r "$RIG_DIR/contextual-tips.sh" ]]; then
      # shellcheck source=/dev/null
      if source "$RIG_DIR/contextual-tips.sh" 2>/dev/null; then
        TIP_SELECTION=$(RIG_TIP_SOURCE="$SOURCE" select_contextual_tip 2>/dev/null || true)
        if [[ -n "$TIP_SELECTION" ]]; then
          TIP_ID="${TIP_SELECTION%%$'\t'*}"
          TIPS="${TIP_SELECTION#*$'\t'}"
        fi
      fi
    fi

    FULL_CTX=$(build_context "$CONTEXT" "$WARNINGS" "$TIPS" "$SNAPSHOT_WARNING" "$VOICE")
    [[ -n "$FULL_CTX" ]] || exit 0
    # Computed only when the snapshot exists: a snapshot-less project gets no
    # session line, matching the pre-tips behaviour for that block.
    STATE_MESSAGE=""
    if [[ "$HAS_SNAPSHOT" == true ]]; then
      STATE_MESSAGE=$(session_state_message "$SOURCE" "$NATIVE_SESSION_ID" \
        "$PARENT_NATIVE_SESSION_ID" "$HAS_RESUME_METADATA" "$RESUME_COST_NOTE")
    fi
    if [[ -z "$AGENT_ID" && "${RIG_AGENT:-claude}" == "claude" && -f "$SESSION_FILE" ]]; then
      RIG_PUBLIC_SESSION_TITLE=$(SESSION_F="$SESSION_FILE" python3 -c 'import json,os; d=json.load(open(os.environ["SESSION_F"])); n=d.get("names",{}); print(n.get("display_title") or n.get("final") or n.get("tentative") or "")' 2>/dev/null || true)
      export RIG_PUBLIC_SESSION_TITLE
    fi
    if emit_context "$FULL_CTX" "$STATE_MESSAGE"; then
      if [[ -n "$TIP_ID" ]]; then
        mark_contextual_tip "$TIP_ID" 2>/dev/null || true
        mkdir -p "$RIG_DIR/memory/tips" 2>/dev/null || true
        : > "$TIP_TURN_MARKER" 2>/dev/null || true
      fi
      # Record the revision this session received so prompt-submit stays
      # silent until the next `rig-vibe` write bumps it.
      if [[ -n "$VIBE_TOKEN" ]]; then
        VIBE_KEY=$(printf '%s' "${SESSION_UUID:-$SESSION_PID}" | tr -c 'A-Za-z0-9._-' '_')
        printf '%s\n' "$VIBE_TOKEN" \
          > "$SESSION_DIR/.vibe-epoch-$VIBE_KEY" 2>/dev/null || true
      fi
    fi
    ;;

  compact)
    SNAPSHOT_WARNING=""
    # ── Re-establish session identity after compaction ────────────────────────
    # Two scenarios:
    #   A) Same process (in-session compaction): PPID unchanged, session file exists.
    #   B) New process (new tab from compacted context): different PPID, no session
    #      file for this PPID. Fall back to reading anchor from the most recent
    #      compact checkpoint written by pre-compact.sh.
    SESSION_UUID="${RIG_SESSION_ANCHOR:-}"
    PRIOR_CKPT=""
    if [[ -f "$SESSION_FILE" ]]; then
      # Scenario A — same process
      # Pass SESSION_FILE via env var to avoid SyntaxError if path contains a quote.
      SESSION_UUID=$(SESSION_F="$SESSION_FILE" python3 -c "
import json, os
try:
    d = json.load(open(os.environ['SESSION_F']))
    print(d.get('anchor') or '')
except Exception:
    pass
" 2>/dev/null || true)
    else
      # Scenario B — new process; find anchor from most recent checkpoint.
      # Skip checkpoints that belong to a live concurrent session (their PPID
      # has an active session file) to avoid cross-session identity clobbering.
      mkdir -p "$SESSION_DIR"
      while IFS= read -r _ckpt; do
        [[ -f "$_ckpt" ]] || continue
        _ckpt_ppid=$(basename "$_ckpt" .md | sed 's/.*-//')
        _ckpt_sf="$SESSION_DIR/session-${_ckpt_ppid}.json"
        if [[ -f "$_ckpt_sf" ]] && grep -q '"status": "active"' "$_ckpt_sf" 2>/dev/null; then
          continue  # checkpoint belongs to a live session — skip
        fi
        PRIOR_CKPT="$_ckpt"
        break
      done < <(ls -t "$RIG_DIR/memory"/.compact-checkpoint-*.md 2>/dev/null || true)
      if [[ -n "$PRIOR_CKPT" ]] && [[ -f "$PRIOR_CKPT" ]]; then
        SESSION_UUID=$(grep "^\*\*Session anchor:\*\*" "$PRIOR_CKPT" 2>/dev/null \
          | sed 's/\*\*Session anchor:\*\* *//' | tr -d '[:space:]')
        [[ "$SESSION_UUID" == "none" ]] && SESSION_UUID=""
        PRIOR_TENTATIVE=$(grep "^\*\*Session tentative name:\*\*" "$PRIOR_CKPT" 2>/dev/null \
          | sed 's/\*\*Session tentative name:\*\* *//')
        [[ "$PRIOR_TENTATIVE" == "none" ]] && PRIOR_TENTATIVE=""
      fi
      if [[ -n "$SESSION_UUID" ]]; then
        # Create a new session file for this process, inheriting the prior anchor.
        # Uses env vars to avoid injection risk from branch names or tentative names.
        compact_branch=$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
        compact_started=$(date -Iseconds 2>/dev/null || date +%Y-%m-%dT%H:%M:%S)
        RIG_ANC="$SESSION_UUID" RIG_PID="$SESSION_PID" RIG_STARTED="$compact_started" \
        RIG_BRANCH="$compact_branch" RIG_TENT="${PRIOR_TENTATIVE:-}" \
        python3 -c "
import json, os
t = os.environ.get('RIG_TENT') or None
print(json.dumps({
    'anchor': os.environ['RIG_ANC'],
    'pid': int(os.environ['RIG_PID']),
    'started_at': os.environ['RIG_STARTED'],
    'branch': os.environ['RIG_BRANCH'],
    'tentative_name': t,
    'final_name': None,
    'status': 'active',
    'continued_from_compaction': True
}, indent=2))
" 2>/dev/null > "$SESSION_FILE" || true
      fi
    fi
    [[ -n "$SESSION_UUID" ]] && printf '%s' "$SESSION_UUID" \
      > "/tmp/.rig-session-${SESSION_PID}.uuid" 2>/dev/null || true
    # ─────────────────────────────────────────────────────────────────────────

    COMPACT_CHECKPOINT="$RIG_DIR/memory/.compact-checkpoint-${SESSION_UUID:-$SESSION_PID}.md"
    if [[ ! -f "$COMPACT_CHECKPOINT" ]]; then
      if [[ -n "$NATIVE_SESSION_ID" ]]; then
        # Exact native identity must never consume another session's checkpoint.
        COMPACT_CHECKPOINT=""
      else
      # In Scenario B, reuse the checkpoint already found during identity resolution
      # to avoid a second ls scan that could pick a different (possibly wrong) file.
      COMPACT_CHECKPOINT="${PRIOR_CKPT:-}"
      if [[ -z "$COMPACT_CHECKPOINT" ]]; then
        COMPACT_CHECKPOINT=$(ls -t "$RIG_DIR/memory"/.compact-checkpoint-*.md 2>/dev/null | head -1 || true)
      fi
      fi
    fi
    CONTEXT_IS_CHECKPOINT=0
    if [[ -n "$COMPACT_CHECKPOINT" ]] && [[ -f "$COMPACT_CHECKPOINT" ]]; then
      CONTEXT=$(cat "$COMPACT_CHECKPOINT"; printf x)
      CONTEXT=${CONTEXT%x}
      CONTEXT_IS_CHECKPOINT=1
    elif [[ -f "$SNAPSHOT" ]]; then
      CONTEXT=$(cat "$SNAPSHOT"; printf x)
      CONTEXT=${CONTEXT%x}
      SNAPSHOT_WARNING=$(snapshot_size_warning "$CONTEXT")
    else
      exit 0
    fi
    WARNINGS=$(flag_warnings)
    VIBE_STATE=$(rig_vibe_state 2>/dev/null || true)
    VIBE_TOKEN=""
    VOICE=""
    if [[ "$VIBE_STATE" == *$'\t'* ]]; then
      VIBE_TOKEN="${VIBE_STATE%%$'\t'*}"
      VOICE="${VIBE_STATE#*$'\t'}"
    fi
    if [[ "$CONTEXT_IS_CHECKPOINT" == 1 ]]; then
      CHECKPOINT_STALE=$(checkpoint_staleness_note "$COMPACT_CHECKPOINT")
      [[ -n "$CHECKPOINT_STALE" ]] && WARNINGS="${CHECKPOINT_STALE}${WARNINGS:+$'\n\n'}${WARNINGS}"
      FULL_CTX=$(fit_checkpoint "$CONTEXT" "$WARNINGS" "$CHECKPOINT_TRUNCATION_NOTE" "$VOICE")
    else
      FULL_CTX=$(build_context "$CONTEXT" "$WARNINGS" "" "$SNAPSHOT_WARNING" "$VOICE")
    fi
    if emit_context "$FULL_CTX"; then
      # A context rebuild after compaction keeps the active voice visible and
      # records the revision, so prompt-submit does not repeat it.
      if [[ -n "$VIBE_TOKEN" ]]; then
        VIBE_KEY=$(printf '%s' "${SESSION_UUID:-$SESSION_PID}" | tr -c 'A-Za-z0-9._-' '_')
        printf '%s\n' "$VIBE_TOKEN" \
          > "$SESSION_DIR/.vibe-epoch-$VIBE_KEY" 2>/dev/null || true
      fi
    fi
    ;;

  clear)
    # /clear continues the same process (same PPID), so reuse the existing
    # session file and UUID if they exist. Create fresh only if absent.
    if [[ ! -f "$SESSION_FILE" ]]; then
      create_session_identity
    else
      restore_session_uuid
    fi

    PROJECT_NAME=$(basename "$REPO")
    VIBE_STATE=$(rig_vibe_state 2>/dev/null || true)
    CLEAR_VIBE_TOKEN=""
    CLEAR_VOICE=""
    if [[ "$VIBE_STATE" == *$'\t'* ]]; then
      CLEAR_VIBE_TOKEN="${VIBE_STATE%%$'\t'*}"
      CLEAR_VOICE="${VIBE_STATE#*$'\t'}"
    fi
    CLEAR_CTX="Project: ${PROJECT_NAME}. Session cleared — run $(rig_workflow_invocation rig-status) for current state."
    [[ -n "$CLEAR_VOICE" ]] && CLEAR_CTX="${CLEAR_VOICE}"$'\n\n'"${CLEAR_CTX}"
    if emit_context "$CLEAR_CTX"; then
      # /clear rebuilds the context with the active voice line; record the
      # revision so the next prompt does not repeat it.
      if [[ -n "$CLEAR_VIBE_TOKEN" ]]; then
        VIBE_KEY=$(printf '%s' "${SESSION_UUID:-$SESSION_PID}" | tr -c 'A-Za-z0-9._-' '_')
        printf '%s\n' "$CLEAR_VIBE_TOKEN" \
          > "$SESSION_DIR/.vibe-epoch-$VIBE_KEY" 2>/dev/null || true
      fi
    fi
    ;;

  *)
    # Unknown source or unparseable input — fail silently
    exit 0
    ;;
esac

exit 0

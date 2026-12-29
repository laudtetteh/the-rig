#!/usr/bin/env bash
# prompt-submit.sh
#
# Runs on every user prompt (UserPromptSubmit event).
# Checks for .wrap-needed and .post-merge-pending flag files and injects
# a warning into context if either is set — so the agent sees the flag
# whether it was set at session start or mid-session (e.g. after a commit).
#
# Also fires a one-time nudge when the project's permission allowlist is
# sparse, suggesting /fewer-permission-prompts to reduce session friction.
#
# Session handoff suggestion: when a session has been active longer than the
# documented threshold, suggest /rig-handoff once. This is a consent
# gate only; the hook never runs /rig-session-end, /rig-post-merge, or any checklist step.
#
# Branch drift: when the exact session named by the payload's session_id was
# bound on a different branch than the checkout's current HEAD, warn once per
# change and suggest a dedicated worktree.
#
# Must be fast: UserPromptSubmit has a 30-second timeout.
# When no flags are set and the nudge has already been offered, exits immediately.
#
# Output: JSON {"additionalContext": "..."} when there is something to surface.
# Claude Code receives this as context alongside the user's message.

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

WRAP_NEEDED="$RIG_DIR/memory/.wrap-needed"
POST_MERGE_PENDING="$RIG_DIR/memory/.post-merge-pending"
NUDGE_FLAG="$RIG_DIR/memory/.permission-nudge-offered"
HANDOFF_SUGGESTED="$RIG_DIR/memory/.handoff-suggested"
WARNINGS=""

# ── Mid-session contextual tip (#1076) ───────────────────────────────────────
# A tip selected from the shared catalog is appended to the same
# additionalContext payload as the housekeeping reminders. Selection happens
# before the fast path because evidence can appear mid-session; marking happens
# only after the provider accepted the JSON. Delivery is capped at one tip per
# turn: a tip delivered at session start leaves a turn marker this hook consumes
# without selecting, and the deferred candidate can surface on the next prompt.
# A probe that emits no tip is throttled so the evidence check stays off the
# common prompt path.

# True when a marker file was touched within $2 seconds.
tip_attempt_recent() {
  local marker="$1" window="$2" now mtime
  [[ -f "$marker" ]] || return 1
  now=$(date +%s 2>/dev/null || printf '0')
  mtime=$(stat -c %Y "$marker" 2>/dev/null || stat -f %m "$marker" 2>/dev/null || printf '0')
  [[ "$now" =~ ^[0-9]+$ && "$mtime" =~ ^[0-9]+$ && "$window" =~ ^[0-9]+$ ]] || return 1
  [[ $((now - mtime)) -lt "$window" ]]
}
# ── End mid-session contextual tip ───────────────────────────────────────────

# ── Branch change under the exact active session ─────────────────────────────
# Another terminal or session can switch a shared checkout's branch. Compare the
# exactly resolved session's recorded branch with HEAD and warn once per change.
# The acknowledged branch lives in a per-session marker beside the session
# records (sessions/ is gitignored and only session-*.json is ever scanned), so
# this hook never rewrites the schema-v1 record or contends for its revision.

# Print how to start a session in the active provider's syntax.
rig_session_launcher() {
  case "${RIG_AGENT:-claude}" in
    claude) printf '`bin/rig claude`' ;;
    codex) printf '`bin/rig codex`' ;;
    *) printf 'a new agent session' ;;
  esac
}

# Print a branch name for people, naming a detached HEAD explicitly.
rig_branch_label() {
  local short
  if [[ "$1" != HEAD ]]; then
    printf '%s' "$1"
  elif [[ "$2" == current ]] && short=$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null); then
    printf 'detached HEAD at %s' "$short"
  else
    printf 'a detached HEAD'
  fi
}

# Print the branch-change warning for a resolver JSON result, at most once per
# change, and record the acknowledged branch. Prints nothing otherwise.
rig_branch_change_warning() {
  local fields anchor recorded current marker acknowledged tmp target bootstrap=""
  fields=$(printf '%s' "$1" | python3 -c '
import json, sys
try:
    # Bytes in, UTF-8 decoded explicitly: the resolver JSON carries branch
    # and anchor values, and a text read would use the process locale (#839).
    d = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
    anchor, branch = d.get("anchor"), d.get("branch")
    if (d.get("confidence") == "exact" and isinstance(anchor, str) and isinstance(branch, str)
            and anchor and branch and not any(c in anchor + branch for c in "\t\n\r")):
        # Bytes out: a branch name may be non-ASCII (#839).
        sys.stdout.buffer.write((anchor + "\t" + branch + "\n").encode("utf-8"))
except (ValueError, TypeError, AttributeError):
    pass
' 2>/dev/null) || return 0
  [[ -n "$fields" ]] || return 0
  anchor="${fields%%$'\t'*}"
  recorded="${fields#*$'\t'}"
  [[ "$anchor" =~ ^[A-Za-z0-9._-]+$ && "$recorded" != unknown ]] || return 0
  current=$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null) || return 0
  [[ -n "$current" ]] || return 0
  marker="$RIG_DIR/memory/sessions/.branch-ack-$anchor"
  if [[ "$current" == "$recorded" ]]; then
    # Back on the recorded branch: re-arm the warning for a later change.
    [[ -e "$marker" ]] && rm -f "$marker" 2>/dev/null
    return 0
  fi
  if [[ -f "$marker" ]]; then
    IFS= read -r acknowledged < "$marker" 2>/dev/null || true
    [[ "$acknowledged" == "$current" ]] && return 0
  fi
  tmp=$(mktemp "$RIG_DIR/memory/sessions/.branch-ack.tmp.XXXXXX" 2>/dev/null) || return 0
  if ! { printf '%s\n' "$current" > "$tmp" && mv -f "$tmp" "$marker"; } 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null
    return 0
  fi
  target="<branch>"
  [[ "$recorded" != HEAD ]] && target="$(printf '%q' "$recorded")"
  [[ -f "$REPO/.rigpath" ]] && bootstrap='run `bin/rig worktree bootstrap` there, then '
  printf '⚠️ Branch changed under this session: it was bound on %s, but this checkout is now on %s. Another session or terminal may have switched the shared checkout. Confirm which branch this work belongs on before editing or committing. For parallel work, give each session its own worktree: `git worktree add <path> %s`, then %sstart the session there with %s.' \
    "$(rig_branch_label "$recorded" recorded)" "$(rig_branch_label "$current" current)" "$target" "$bootstrap" "$(rig_session_launcher)"
}
# ── End branch change under the exact active session ─────────────────────────

# Some clients resume an already-loaded thread without another SessionStart.
# UserPromptSubmit still carries the exact native session ID. Attach it once,
# or start a continuation after a completed wrap, before the flag fast path.
PROMPT_PAYLOAD=$(cat)
PROMPT_AGENT="${RIG_AGENT:-claude}"
PROMPT_SESSION_JSON=""
if [[ "$PROMPT_AGENT" == codex || "$PROMPT_AGENT" == claude ]]; then
  PROMPT_NATIVE_ID=$(printf '%s' "$PROMPT_PAYLOAD" | python3 -c '
import json,sys
try:
    # The prompt payload is arbitrary user text (#839).
    event=json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
    if event.get("hook_event_name",event.get("hookEventName"))!="UserPromptSubmit": raise ValueError()
    value=event.get("session_id")
    if not isinstance(value,str) or not value: raise ValueError()
    sys.stdout.buffer.write((value + "\n").encode("utf-8"))
except (ValueError,TypeError,AttributeError):
    pass
' 2>/dev/null || true)
  if [[ -n "$PROMPT_NATIVE_ID" && -x "$REPO/bin/rig" ]]; then
    RESOLVE_STATUS=0
    RESOLVED=$("$REPO/bin/rig" session resolve --agent "$PROMPT_AGENT" --native-session-id "$PROMPT_NATIVE_ID" --json) || RESOLVE_STATUS=$?
    if [[ "$RESOLVE_STATUS" -ne 0 ]]; then
      RESOLVE_REASON=$(printf '%s' "$RESOLVED" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace")).get("reason") or "resolver_failed")' 2>/dev/null || printf resolver_failed)
      if [[ "$RESOLVE_REASON" == not_found || "$RESOLVE_REASON" == ended_record ]]; then
        BIND_ARGS=(session bind --agent "$PROMPT_AGENT" --native-session-id "$PROMPT_NATIVE_ID" --source prompt_resume --json)
        [[ "$RESOLVE_REASON" == ended_record ]] && BIND_ARGS+=(--allow-continuation)
        BIND_STATUS=0
        BOUND=$("$REPO/bin/rig" "${BIND_ARGS[@]}") || BIND_STATUS=$?
        [[ "$BIND_STATUS" -eq 0 ]] && PROMPT_SESSION_JSON="$BOUND"
        if [[ "$BIND_STATUS" -ne 0 ]]; then
          WARNINGS="Rig could not attach this $PROMPT_AGENT session ($RESOLVE_REASON); run session doctor before naming or wrapping it."
        fi
      else
        WARNINGS="Rig session identity is unresolved ($RESOLVE_REASON); stop before naming or completing a session record."
      fi
    else
      PROMPT_SESSION_JSON="$RESOLVED"
      BRANCH_WARNING=$(rig_branch_change_warning "$RESOLVED")
      [[ -n "$BRANCH_WARNING" ]] && WARNINGS="$BRANCH_WARNING"
      # Refresh activity timestamps for sweep and loose-ends windows. A touch
      # failure is best-effort and must never change the prompt context.
      "$REPO/bin/rig" session touch --agent "$PROMPT_AGENT" --native-session-id "$PROMPT_NATIVE_ID" --json >/dev/null 2>&1 || true
    fi
  fi
fi

# Fast path: no flags AND nudge already evaluated — exit immediately
# The permission nudge names a Claude Code built-in; other providers never
# evaluate it, and must not consume the project-wide once-only flag.
NUDGE_PENDING=false
[[ "${RIG_AGENT:-claude}" == claude && ! -f "$NUDGE_FLAG" ]] && NUDGE_PENDING=true
# The handoff suggestion is offered once per exact session. Its flag records
# the anchor it was offered to; without an exact session there is nothing to
# suggest, because elapsed time can't be attributed to this conversation.
PROMPT_SESSION_FILE=""
PROMPT_SESSION_ANCHOR=""
if [[ -n "$PROMPT_SESSION_JSON" ]]; then
  PROMPT_SESSION_FILE=$(printf '%s' "$PROMPT_SESSION_JSON" | python3 -c 'import json,sys; d=json.loads(sys.stdin.buffer.read().decode("utf-8", "replace")); print((d.get("session_file") or "") if d.get("confidence")=="exact" else "")' 2>/dev/null || true)
  PROMPT_SESSION_ANCHOR=$(printf '%s' "$PROMPT_SESSION_JSON" | python3 -c 'import json,sys; print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace")).get("anchor") or "")' 2>/dev/null || true)
fi
# Attribute a wrap reminder only when it names this exact session's anchor or
# carries legacy/unscoped content; other-anchor-only and project-only markers
# stay non-blocking.
WRAP_ANCHOR=$(rig_wrap_anchor_from_file "${PROMPT_SESSION_ANCHOR:-${RIG_SESSION_ANCHOR:-}}" "${PROMPT_SESSION_FILE:-${RIG_SESSION_FILE:-}}")
WRAP_WARNING_PENDING=false
case "$(rig_wrap_marker_class "$WRAP_NEEDED" "$WRAP_ANCHOR")" in
  current|legacy) WRAP_WARNING_PENDING=true;;
esac
POST_MERGE_CLASS=$(rig_post_merge_marker_class "$POST_MERGE_PENDING" "$WRAP_ANCHOR")
# ── Mid-session voice switching ──────────────────────────────────────────────
# SessionStart emits the active voice once. Every `rig-vibe` write bumps an
# `epoch` revision in the state file, so this per-prompt surface compares the
# revision it last emitted for this exact session against the active one and
# injects exactly one new line when they differ. The marker lives beside the
# session records, never in the vibe file, so two sessions cannot overwrite
# each other's position. No CLI, unreadable state, or a malformed payload is
# silence, never an error.

rig_vibe_cli() {
  local candidate
  for candidate in "$REPO/bin/rig-vibe" \
    "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/bin/rig-vibe" \
    "${CODEX_HOME:-$HOME/.agents}/bin/rig-vibe"; do
    if [[ -x "$candidate" ]]; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  return 0
}

rig_vibe_session_key() {
  local key="${PROMPT_SESSION_ANCHOR:-${PROMPT_NATIVE_ID:-$PPID}}"
  printf '%s' "$key" | tr -c 'A-Za-z0-9._-' '_'
}

# Print "<token>\t<name>\t<intensity>\t<default>" for the active state, or
# nothing when the CLI is absent or the payload is not the documented shape.
rig_vibe_state_fields() {
  local cli="$1" current
  [[ -n "$cli" ]] || return 0
  command -v python3 >/dev/null 2>&1 || return 0
  current=$("$cli" current --json 2>/dev/null) || return 0
  [[ -n "$current" ]] || return 0
  printf '%s' "$current" | python3 -c '
import json, sys
try:
    d = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
    name, intensity, epoch = d.get("name"), d.get("intensity"), d.get("epoch")
    default = d.get("default")
    if (d.get("ok") is not True or not isinstance(name, str) or not name
            or not isinstance(intensity, str) or intensity not in ("low", "normal")
            or type(epoch) is not int or epoch < 0 or type(default) is not bool):
        raise ValueError()
    token = "%d:%s:%s" % (epoch, name, intensity)
    sys.stdout.buffer.write(("%s\t%s\t%s\t%s\n" % (
        token, name, intensity, "1" if default else "0")).encode("utf-8"))
except (ValueError, TypeError, AttributeError):
    pass
' 2>/dev/null || true
}

# Print the one guidance sentence for the active state. A switch back to the
# shipped default or to neutral still needs a line: it clears the previous
# voice for the rest of the session instead of leaving it stale.
rig_vibe_switch_line() {
  local cli="$1" name="$2" intensity="$3" is_default="$4" listing backstory clause line
  [[ -n "$cli" ]] || return 0
  if [[ "$is_default" == 1 || ( "$name" == avery && "$intensity" == normal ) ]]; then
    printf 'Rig voice: avery (normal). Shipped default voice restored; errors, gates, and technical output never change.'
    return 0
  fi
  if [[ "$name" == neutral ]]; then
    printf 'Rig voice: neutral (plain). Narrate plainly from here; errors, gates, and technical output never change.'
    return 0
  fi
  listing=$("$cli" list --json 2>/dev/null) || return 0
  backstory=$(printf '%s' "$listing" | python3 -c '
import json, sys
try:
    d = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
    target = sys.argv[1]
    rows = d.get("vibes") if isinstance(d, dict) else None
    if not isinstance(rows, list):
        raise ValueError()
    for row in rows:
        if isinstance(row, dict) and row.get("name") == target:
            value = row.get("backstory")
            if not isinstance(value, str) or not value.strip() or "\n" in value:
                raise ValueError()
            sys.stdout.buffer.write(value.strip().encode("utf-8"))
            break
except (ValueError, TypeError, AttributeError):
    pass
' "$name" 2>/dev/null) || return 0
  [[ -n "$backstory" ]] || return 0
  clause="At most one aside."
  [[ "$intensity" == low ]] && clause="Keep it to an opening clause."
  line="Rig voice: ${name} (${intensity}). ${backstory} ${clause} Narration only; errors, gates, and technical output never change."
  (( ${#line} <= 300 )) && printf '%s' "$line"
  return 0
}

VIBE_LINE=""
VIBE_TOKEN=""
VIBE_MARKER="$RIG_DIR/memory/sessions/.vibe-epoch-$(rig_vibe_session_key)"
VIBE_CLI=$(rig_vibe_cli)
VIBE_FIELDS=$(rig_vibe_state_fields "$VIBE_CLI")
if [[ -n "$VIBE_FIELDS" ]]; then
  VIBE_TOKEN="${VIBE_FIELDS%%$'\t'*}"
  VIBE_REST="${VIBE_FIELDS#*$'\t'}"
  VIBE_NAME="${VIBE_REST%%$'\t'*}"
  VIBE_REST="${VIBE_REST#*$'\t'}"
  VIBE_INTENSITY="${VIBE_REST%%$'\t'*}"
  VIBE_IS_DEFAULT="${VIBE_REST#*$'\t'}"
  if [[ ! -f "$VIBE_MARKER" || "$(sed -n '1p' "$VIBE_MARKER" 2>/dev/null)" != "$VIBE_TOKEN" ]]; then
    VIBE_LINE=$(rig_vibe_switch_line "$VIBE_CLI" "$VIBE_NAME" "$VIBE_INTENSITY" "$VIBE_IS_DEFAULT")
  fi
fi
# ── End mid-session voice switching ──────────────────────────────────────────

HANDOFF_PENDING=false
if [[ -n "$PROMPT_SESSION_FILE" && -n "$PROMPT_SESSION_ANCHOR" ]] && \
   [[ "$(sed -n '1p' "$HANDOFF_SUGGESTED" 2>/dev/null)" != "$PROMPT_SESSION_ANCHOR" ]]; then
  HANDOFF_PENDING=true
fi

# Select a tip before the fast path exits. The session key is the exact Rig
# anchor when the resolver found one, else the provider's native session ID,
# else this hook's parent process. A selection is delivered but not marked
# here: a failed emit must not spend the tip's 30-day cooldown.
TIP_PENDING=""
TIP_PENDING_ID=""
TIP_TURN_MARKER=""
TIP_ATTEMPT_MARKER=""
TIP_CATALOG="$RIG_DIR/contextual-tips.sh"
if [[ -r "$TIP_CATALOG" && ! -f "$RIG_DIR/memory/.rig-tips-disabled" ]]; then
  TIP_SESSION_KEY="${PROMPT_SESSION_ANCHOR:-${PROMPT_NATIVE_ID:-$PPID}}"
  TIP_SESSION_KEY=$(printf '%s' "$TIP_SESSION_KEY" | tr -c 'A-Za-z0-9._-' '_')
  TIP_TURN_MARKER="$RIG_DIR/memory/tips/.tip-turn-${TIP_SESSION_KEY}"
  TIP_ATTEMPT_MARKER="$RIG_DIR/memory/tips/.tip-attempt-${TIP_SESSION_KEY}"
  TIP_THROTTLE_SECONDS="${RIG_TIP_PROMPT_THROTTLE_SECONDS:-600}"
  if [[ -f "$TIP_TURN_MARKER" ]]; then
    # Session start already delivered this turn's tip. Consume its turn marker
    # and spend nothing, leaving the deferred candidate eligible for the next
    # prompt.
    rm -f "$TIP_TURN_MARKER" "$TIP_ATTEMPT_MARKER" 2>/dev/null || true
  elif ! tip_attempt_recent "$TIP_ATTEMPT_MARKER" "$TIP_THROTTLE_SECONDS"; then
    # Spend the throttle before the probe so a slow or failing probe does not
    # run on every prompt in the window.
    mkdir -p "$RIG_DIR/memory/tips" 2>/dev/null && touch "$TIP_ATTEMPT_MARKER" 2>/dev/null || true
    # shellcheck source=/dev/null
    if source "$TIP_CATALOG" 2>/dev/null; then
      TIP_SELECTION=$(RIG_TIP_SOURCE=prompt select_contextual_tip 2>/dev/null || true)
      if [[ -n "$TIP_SELECTION" ]]; then
        TIP_PENDING_ID="${TIP_SELECTION%%$'\t'*}"
        TIP_PENDING="${TIP_SELECTION#*$'\t'}"
      fi
    fi
  fi
fi

if [[ -z "$WARNINGS" && "$WRAP_WARNING_PENDING" == false && "$POST_MERGE_CLASS" == none && "$NUDGE_PENDING" == false && "$HANDOFF_PENDING" == false && -z "$TIP_PENDING" && -z "$VIBE_LINE" ]]; then
  exit 0
fi

# Build warning text for housekeeping flags
if [[ "$WRAP_WARNING_PENDING" == true ]]; then
  [[ -n "$WARNINGS" ]] && WARNINGS+=$'\n\n'
  WARNINGS+="$(rig_wrap_warning)"
fi
if [[ "$POST_MERGE_CLASS" != none ]]; then
  [[ -n "$WARNINGS" ]] && WARNINGS+=$'\n\n'
  WARNINGS+="$(rig_post_merge_warning "$POST_MERGE_PENDING")"
fi

# Session-size/cost benchmark — default 2 hours elapsed wall-clock for the
# active session. This intentionally suggests only; the user must explicitly
# agree before /rig-handoff runs any checklist work.
if [[ "$HANDOFF_PENDING" == true ]] && command -v python3 >/dev/null 2>&1; then
  HANDOFF_SECONDS="${RIG_HANDOFF_ELAPSED_SECONDS:-7200}"
  handoff_age=$(HANDOFF_SECONDS="$HANDOFF_SECONDS" python3 - "$PROMPT_SESSION_FILE" <<'PYEOF' 2>/dev/null || true
import datetime as dt
import json
import os
import sys

# Only the exact session record resolved for this prompt is measured. The
# bind schema (schema_version 1) keeps state in lifecycle.state and the start
# time in created_at; other sessions' records are never consulted.
threshold = int(os.environ.get("HANDOFF_SECONDS", "7200"))
try:
    # The session record may carry non-ASCII names or branches; decode UTF-8
    # explicitly so the process locale cannot hide it (#839).
    with open(sys.argv[1], encoding="utf-8", errors="replace") as fh:
        doc = json.load(fh)
    if (doc.get("lifecycle") or {}).get("state") != "active":
        raise SystemExit(0)
    started = dt.datetime.fromisoformat(str(doc.get("created_at", "")).replace("Z", "+00:00"))
    if started.tzinfo is None:
        started = started.replace(tzinfo=dt.timezone.utc)
    age = int((dt.datetime.now(dt.timezone.utc) - started.astimezone(dt.timezone.utc)).total_seconds())
except (OSError, ValueError, TypeError, AttributeError):
    raise SystemExit(0)
print(age if age >= threshold else "")
PYEOF
)
  if [[ -n "$handoff_age" ]]; then
    printf '%s\n' "$PROMPT_SESSION_ANCHOR" > "$HANDOFF_SUGGESTED" 2>/dev/null || true
    [[ -n "$WARNINGS" ]] && WARNINGS+=$'\n\n'
    WARNINGS+="Rig handoff suggestion: this session has been active for about $((handoff_age / 60)) minutes. Want to wrap and hand off to a new session? Reply explicitly before I run $(rig_workflow_invocation rig-handoff); silence or an ambiguous reply is not consent."
  fi
fi

# Permission nudge — once per project when allowlist is sparse
if [[ "$NUDGE_PENDING" == true ]] && command -v python3 >/dev/null 2>&1; then
  SETTINGS="$REPO/.claude/settings.json"
  if [[ -f "$SETTINGS" ]]; then
    allowed_count=$(python3 -c "
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding='utf-8', errors='replace'))
    print(len(d.get('permissions', {}).get('allow', [])))
except Exception:
    print(99)
" "$SETTINGS" 2>/dev/null || echo 99)
    touch "$NUDGE_FLAG"
    if [[ "$allowed_count" -lt 5 ]]; then
      [[ -n "$WARNINGS" ]] && WARNINGS+=$'\n\n'
      WARNINGS+="Tip: run /fewer-permission-prompts to build a permission allowlist from your session history — reduces repetitive prompts without affecting oversight of write operations."
    fi
  fi
fi

# Contextual tip — appended last so housekeeping warnings stay first
if [[ -n "$TIP_PENDING" ]]; then
  [[ -n "$WARNINGS" ]] && WARNINGS+=$'\n\n'
  WARNINGS+="Rig tip relay: say exactly this to the user before other work: ${TIP_PENDING}"
fi

# A switched voice leads the payload, like the session-start line: it is a
# narration instruction that governs this response.
if [[ -n "$VIBE_LINE" ]]; then
  if [[ -n "$WARNINGS" ]]; then
    WARNINGS="${VIBE_LINE}"$'\n\n'"${WARNINGS}"
  else
    WARNINGS="$VIBE_LINE"
  fi
fi

# Exit cleanly if nothing to report
[[ -z "$WARNINGS" ]] && exit 0

# Output JSON additionalContext. The tip is marked only when this emit
# succeeds; a provider that never received the context has not delivered it.
if command -v python3 >/dev/null 2>&1; then
  if printf '%s' "$WARNINGS" | python3 -c "
import json, sys
# Bytes in, UTF-8 decoded explicitly: the warning text contains non-ASCII
# (warning signs, em dashes), and a text read would use the process locale
# (#839). Keep this snippet ASCII: -c source is decoded with the filesystem
# encoding, which is ASCII under LC_ALL=C with PYTHONUTF8=0.
warnings = sys.stdin.buffer.read().decode('utf-8', 'replace')
sys.stdout.buffer.write((json.dumps({'additionalContext': warnings}) + '\n').encode('utf-8'))
" 2>/dev/null; then
    if [[ -n "$TIP_PENDING_ID" ]] && declare -F mark_contextual_tip >/dev/null; then
      mark_contextual_tip "$TIP_PENDING_ID" 2>/dev/null || true
      # A delivered tip lets the very next prompt probe for the deferred
      # candidate; only no-tip and failed probes keep the attempt throttle.
      [[ -n "$TIP_ATTEMPT_MARKER" ]] && rm -f "$TIP_ATTEMPT_MARKER" 2>/dev/null || true
    fi
    # Record the emitted revision only after this session received it, so a
    # failed emit retries the next prompt instead of going silent.
    if [[ -n "$VIBE_LINE" ]]; then
      printf '%s\n' "$VIBE_TOKEN" > "$VIBE_MARKER" 2>/dev/null || true
    fi
  fi
fi

exit 0

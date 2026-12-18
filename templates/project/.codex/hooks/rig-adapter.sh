#!/usr/bin/env bash
# Translate Codex hook payloads to The Rig's canonical Claude hook scripts.

set -u

INPUT=$(cat)

fail_closed() {
  echo "Blocked: $1" >&2
  exit 2
}

command -v python3 >/dev/null 2>&1 || fail_closed "python3 is required by the Codex hook adapter."
REPO=$(git rev-parse --show-toplevel 2>/dev/null) || fail_closed "cannot resolve the project root."
[[ -n "$REPO" ]] || fail_closed "cannot resolve the project root."

if [[ -f "$REPO/.rigpath" ]]; then
  IFS= read -r RIG_DIR < "$REPO/.rigpath"
  RIG_DIR="${RIG_DIR%$'\r'}"
  [[ "$RIG_DIR" == /* ]] || fail_closed ".rigpath must contain an absolute path."
else
  RIG_DIR="$REPO/.rig"
fi

MANIFEST="$RIG_DIR/memory/.rig-manifest"
[[ -r "$MANIFEST" ]] || fail_closed "project identity manifest is missing or unreadable."
command -v grep >/dev/null 2>&1 || fail_closed "grep is required to validate the project identity manifest."
grep -Eq '^[[:xdigit:]]+[[:space:]]+\.rig/rules/protected-paths\.txt$' "$MANIFEST" || \
  fail_closed "project identity manifest does not own the protected-path policy."
EXPECTED_ADAPTER=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$REPO/.codex/hooks/rig-adapter.sh")
ACTUAL_ADAPTER=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$0")
[[ "$ACTUAL_ADAPTER" == "$EXPECTED_ADAPTER" ]] || fail_closed "Codex adapter path does not match this project."

# Classify the payload once. A strict UTF-8 decode decides whether it can be
# normalised; a replacement decode only recovers the event name, so an
# undecodable informational event can still reach its canonical hook. Bytes
# that cannot be decoded must never be re-serialised into an allow (#862).
EVENT_INFO=$(printf '%s' "$INPUT" | python3 -c '
import json, sys

raw = sys.stdin.buffer.read()

def load(mode):
    try:
        value = json.loads(raw.decode("utf-8", mode))
    except (ValueError, UnicodeError):
        return None
    return value if isinstance(value, dict) else None

data = load("strict")
valid = data is not None
if data is None:
    data = load("replace")
event = ""
if data is not None:
    value = data.get("hook_event_name", data.get("hookEventName", ""))
    if isinstance(value, str):
        event = value
sys.stdout.buffer.write((("valid" if valid else "invalid") + "\t" + event + "\n").encode("utf-8"))
')
EVENT_VALID=${EVENT_INFO%%$'\t'*}
EVENT=${EVENT_INFO#*$'\t'}
[[ -n "$EVENT" ]] || fail_closed "hook payload is invalid or has no event name."

SKIP_NORMALIZE=false
if [[ "$EVENT_VALID" != valid ]]; then
  case "$EVENT" in
    # Decision events never decide from bytes that could not be decoded.
    # PermissionRequest emits no decision, matching permission-request.sh;
    # PreToolUse fails closed, matching pre-tool.sh.
    PermissionRequest) exit 0 ;;
    PreToolUse) fail_closed "PreToolUse payload is not valid UTF-8 JSON." ;;
    # Informational events keep flowing so their context still reaches the
    # model. The raw payload is passed through, never re-serialised.
    *) SKIP_NORMALIZE=true ;;
  esac
fi

normalize_payload() {
  printf '%s' "$INPUT" | python3 -c '
import json, os, sys
d = json.loads(sys.stdin.buffer.read().decode("utf-8"))
aliases = {
    "hookEventName": "hook_event_name", "toolName": "tool_name",
    "toolInput": "tool_input", "toolResponse": "tool_response",
    "agentType": "agent_type", "agentId": "agent_id",
    "lastAssistantMessage": "last_assistant_message",
    "stopHookActive": "stop_hook_active",
}
for old, new in aliases.items():
    if new not in d and old in d: d[new] = d[old]
event = d.get("hook_event_name", "")
if event in ("SessionStart", "PreCompact", "PostCompact", "SessionEnd", "Stop", "UserPromptSubmit") and not d.get("session_id"):
    native_id = os.environ.get("CODEX_THREAD_ID", "")
    if native_id:
        d["session_id"] = native_id
if event in ("SessionStart", "PreCompact", "PostCompact") and not d.get("root_session_id"):
    root_id = os.environ.get("CODEX_ROOT_THREAD_ID", "")
    if root_id:
        d["root_session_id"] = root_id
if event == "SessionEnd": d["source"] = "logout"
if event in ("PreCompact", "PostCompact") and "trigger" in d:
    d["source"] = "compact"
print(json.dumps(d))
'
}

translate_output() {
  local event="$1" output="$2"
  [[ -z "$output" ]] && return 0
  printf '%s' "$output" | python3 -c '
import json, sys
event = sys.argv[1]
raw = sys.stdin.buffer.read().decode("utf-8")
try:
    data = json.loads(raw)
except ValueError:
    sys.stdout.buffer.write(raw.encode("utf-8"))
    raise SystemExit
if event == "UserPromptSubmit" and isinstance(data.get("additionalContext"), str):
    context = data.pop("additionalContext")
    data["hookSpecificOutput"] = {
        "hookEventName": "UserPromptSubmit", "additionalContext": context
    }
sys.stdout.buffer.write((json.dumps(data) + "\n").encode("utf-8"))
' "$event"
}

validate_protected_policy() {
  local policy="$RIG_DIR/rules/protected-paths.txt" line expanded count=0
  [[ -r "$policy" ]] || fail_closed "The Rig protected-path policy is missing or unreadable: $policy"
  PROTECTED_PATHS=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]] && continue
    case "$line" in
      '[RIG_DIR]/'*) expanded="$RIG_DIR/${line#\[RIG_DIR\]/}" ;;
      '[REPO]/'*) expanded="$REPO/${line#\[REPO\]/}" ;;
      *) fail_closed "The Rig protected-path policy is malformed: $policy" ;;
    esac
    expanded=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$expanded")
    PROTECTED_PATHS+=("$expanded")
    count=$((count + 1))
  done < "$policy"
  [[ "$count" -gt 0 ]] || fail_closed "The Rig protected-path policy contains no paths: $policy"
  # Hook-sourced files stay protected even when an older or customized policy
  # file does not list them.
  PROTECTED_PATHS+=("$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$RIG_DIR/contextual-tips.sh")")
}

# Print the first protected entry that names a path or one of its ancestors.
# Existing components are compared by filesystem identity, so case variants on
# case-insensitive volumes, symlinks, and hard links all match. Components that
# do not exist yet are compared case-insensitively.
# Usage: protected_identity_match <path> <protected-entry>...
protected_identity_match() {
  python3 -c '
import os, sys

def identity_key(path):
    path = os.path.realpath(path)
    missing = []
    while not os.path.exists(path):
        parent, name = os.path.split(path)
        if parent == path:
            break
        missing.insert(0, name.casefold())
        path = parent
    info = os.stat(path)
    return (info.st_dev, info.st_ino, tuple(missing))

def self_and_ancestors(path):
    path = os.path.realpath(path)
    while True:
        yield path
        parent = os.path.dirname(path)
        if parent == path:
            return
        path = parent

protected = {}
for entry in sys.argv[2:]:
    protected.setdefault(identity_key(entry), entry)
for candidate in self_and_ancestors(sys.argv[1]):
    match = protected.get(identity_key(candidate))
    if match is not None:
        print(match, end="")
        break
' "$@"
}

validate_apply_patch() {
  validate_protected_policy
  local paths path protected found=0
  paths=$(printf '%s' "$INPUT" | python3 -c '
import json, os, re, sys
d = json.loads(sys.stdin.buffer.read().decode("utf-8"))
tool = d.get("tool_input", d.get("toolInput", {}))
command = tool.get("command", "") if isinstance(tool, dict) else ""
cwd = d.get("cwd", os.getcwd())
if not isinstance(cwd, str) or not os.path.isabs(cwd) or not os.path.isdir(cwd):
    raise SystemExit(1)
for value in re.findall(r"^\*\*\* (?:(?:Add|Update|Delete) File|Move to): (.+)$", command, re.M):
    path = value if os.path.isabs(value) else os.path.join(cwd, value)
    print(os.path.realpath(path))
') || fail_closed "apply_patch payload is malformed."
  [[ -n "$paths" ]] || fail_closed "apply_patch payload contains no file targets."
  while IFS= read -r path; do
    found=1
    protected=$(protected_identity_match "$path" "${PROTECTED_PATHS[@]}") || \
      fail_closed "protected path could not be resolved."
    if [[ -n "$protected" ]]; then
      if [[ -f "$REPO/.agents/skills/rig-self-improve/SKILL.md" ]]; then
        fail_closed "'$path' is a The Rig governance file. Use \$rig-self-improve to stage a change for human review; a human must apply it."
      else
        fail_closed "'$path' is a The Rig governance file. Ask a project maintainer to review and apply the change."
      fi
    fi
  done <<< "$paths"
  [[ "$found" -eq 1 ]] || fail_closed "apply_patch payload contains no file targets."
  PATCH_TARGETS="$paths"
}

if [[ "$SKIP_NORMALIZE" == true ]]; then
  # Undecodable informational payload: pass the raw bytes through rather than
  # re-serialising a lossy decode. The canonical hook decides what context, if
  # any, it can still emit.
  PAYLOAD="$INPUT"
else
  PAYLOAD=$(normalize_payload) || fail_closed "hook payload could not be normalized."
fi
TOOL=$(printf '%s' "$PAYLOAD" | python3 -c '
import json, sys
try:
    data = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
    name = data.get("tool_name", "")
    print(name if isinstance(name, str) else "")
except (ValueError, UnicodeError):
    pass
')
HOOK_PAYLOAD="$PAYLOAD"

# Preserve the event cwd for the canonical PreToolUse guard. In linked
# worktrees, dropping it can make a main-branch commit appear to target the
# adapter's feature worktree instead.
if [[ "$EVENT" == "PreToolUse" ]]; then
  HOOK_PAYLOAD=$(printf '%s' "$PAYLOAD" | python3 -c '
import json, sys
data = json.loads(sys.stdin.buffer.read().decode("utf-8"))
tool_input = data.get("tool_input", {})
if not isinstance(tool_input, dict):
    raise SystemExit(1)
print(json.dumps(data))
') || fail_closed "PreToolUse payload has invalid tool input."
fi

if [[ "$EVENT" == "PreToolUse" && "$TOOL" == "apply_patch" ]]; then
  validate_apply_patch
  PATCH_EVENT=true
fi

HOOK_DIR="$REPO/.claude/hooks"
notify_event() {
  # Codex-only installs get their own helper under the resolved Codex global
  # root: $CODEX_HOME/bin when set, else ~/.agents/bin. Fall back
  # to the resolved Claude global path for machines that installed it there.
  local codex_helper="$HOME/.agents/bin/rig-notify"
  [[ -n "${CODEX_HOME:-}" ]] && codex_helper="${CODEX_HOME%/}/bin/rig-notify"
  local claude_helper="$HOME/.claude/bin/rig-notify"
  [[ -n "${CLAUDE_CONFIG_DIR:-}" ]] && claude_helper="${CLAUDE_CONFIG_DIR%/}/bin/rig-notify"
  local helper
  for helper in "$codex_helper" "$claude_helper"; do
    if [[ -x "$helper" ]]; then
      "$helper" "$1" >/dev/null 2>&1 || true
      return 0
    fi
  done
  return 0
}
case "$EVENT" in
  PreToolUse)
    [[ "$TOOL" == "apply_patch" ]] && TOOL="Write"
    HOOK="$HOOK_DIR/pre-tool.sh" ;;
  PermissionRequest) notify_event permission-request; HOOK="$HOOK_DIR/permission-request.sh" ;;
  PostToolUse) HOOK="$HOOK_DIR/post-tool.sh" ;;
  PreCompact) HOOK="$HOOK_DIR/pre-compact.sh" ;;
  PostCompact) HOOK="$HOOK_DIR/post-compact.sh" ;;
  UserPromptSubmit) HOOK="$HOOK_DIR/prompt-submit.sh" ;;
  # SessionStart carries the canonical session-start context, which includes
  # the `Rig voice:` line when the machine-wide rig-vibe state is non-default.
  SessionStart) HOOK="$HOOK_DIR/session-start.sh" ;;
  SessionEnd|Stop) [[ "$EVENT" == Stop ]] && notify_event stop; HOOK="$HOOK_DIR/stop.sh" ;;
  SubagentStart) HOOK="$HOOK_DIR/subagent-start.sh" ;;
  # The Rig has no canonical Claude SubagentStop hook. Keep this event distinct
  # from root Stop and return valid neutral JSON so the subagent may finish.
  SubagentStop) notify_event subagent-stop; printf '{}\n'; exit 0 ;;
  *) fail_closed "unsupported Codex hook event: $EVENT" ;;
esac

[[ -r "$HOOK" ]] || fail_closed "canonical hook is missing or unreadable: $HOOK"
if [[ "${PATCH_EVENT:-false}" == true ]]; then
  # The canonical Write guard checks project-specific blocked paths and the
  # target worktree's policy. Check every patch target, not just the caller's
  # governance paths. Codex cannot apply a per-target Write redirection to a
  # patch command, so require the caller to use the canonical destination.
  while IFS= read -r path; do
    target_payload=$(python3 -c '
import json, sys
data = json.loads(sys.stdin.buffer.read().decode("utf-8"))
tool_input = data.get("tool_input", {})
target = {"file_path": sys.argv[1]}
if isinstance(data.get("cwd"), str):
    target["cwd"] = data["cwd"]
print(json.dumps(target))
' "$path" <<< "$PAYLOAD") || \
      fail_closed "apply_patch target could not be encoded."
    OUTPUT=$(printf '%s' "$target_payload" | RIG_AGENT=codex bash "$HOOK" Write); STATUS=$?
    [[ "$STATUS" -eq 0 ]] || exit "$STATUS"
    [[ -z "$OUTPUT" ]] || fail_closed "apply_patch target requires a redirected write; patch the canonical destination."
  done <<< "$PATCH_TARGETS"
  exit 0
fi
if [[ "$EVENT" == "PreToolUse" || "$EVENT" == "PostToolUse" ]]; then
  OUTPUT=$(printf '%s' "$HOOK_PAYLOAD" | RIG_AGENT=codex bash "$HOOK" "$TOOL"); STATUS=$?
else
  OUTPUT=$(printf '%s' "$PAYLOAD" | RIG_AGENT=codex bash "$HOOK"); STATUS=$?
fi
[[ "$STATUS" -eq 0 ]] || exit "$STATUS"
translate_output "$EVENT" "$OUTPUT"

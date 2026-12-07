#!/bin/bash
# pre-tool.sh
#
# Runs before Claude Code executes any tool.
# Exit 0 to allow the tool call. Exit 2 to block it (stderr is shown to Claude).
#
# Claude Code passes:
#   stdin — an event JSON object with tool_name and nested tool_input
# The Codex adapter also supports its legacy positional tool-name/root-input shape.
#
# IMPORTANT: Tool names are PascalCase. Using snake_case (write_file, edit_file)
# will cause this script to silently never block anything. This was a real bug
# in production for 30+ PRs before it was caught.

TOOL="${1:-}"
# Read the event without a `cat` process. `read -d ''` stops at a NUL, so the
# loop concatenates the pieces instead of truncating: command substitution
# dropped NUL bytes and kept reading, and stopping at the first one would turn
# a single invalid document into a valid-looking prefix. The trailing-newline
# loop then reproduces what command substitution does to a terminating newline.
INPUT=""
while IFS= read -r -d '' chunk || [[ -n "$chunk" ]]; do
  INPUT="$INPUT$chunk"
  chunk=""
done
while [[ "$INPUT" == *$'\n' ]]; do INPUT="${INPUT%$'\n'}"; done

fail_closed() {
  echo "Blocked: $1" >&2
  exit 2
}

command -v python3 >/dev/null 2>&1 || fail_closed "python3 is required to inspect PreToolUse payloads."

# ── Critical protected roots ─────────────────────────────────────────────────
# These stay protected even when the policy file is missing, older, customized,
# or overwritten through a Bash redirect. Directories end with /; files do not.
# The write guard and the Bash reference scanner share this one list.
RIG_CRITICAL_RELATIVE=(
  ".claude/hooks/"
  ".claude/settings.json"
  ".claude/settings.local.json"
  ".mcp.json"
  "AGENTS.md"
  "GEMINI.md"
  ".github/workflows/"
  ".codex/hooks.json"
  ".codex/hooks/"
  ".codex/config.toml"
  ".cursor/hooks/"
  ".cursor/hooks.json"
  ".cursor/mcp.json"
  ".cursor/permissions.json"
  "opencode.json"
  "opencode.jsonc"
  ".opencode/rig-guard/"
  ".opencode/plugins/rig-guard.ts"
  ".opencode/plugins/rig-session.ts"
  ".opencode/plugins/rig-lifecycle.ts"
  ".opencode/plugins/rig-observer.ts"
  ".gitleaks.toml"
  ".husky/"
  "CLAUDE.md"
  ".rigpath"
)
RIG_CRITICAL_RIG_RELATIVE=(
  "rules/"
  "processes/"
  "contextual-tips.sh"
)
# Filenames specific enough to match from any cwd. Generic names such as
# settings.json or config.toml are matched by their relative path only.
RIG_UNIQUE_BASENAMES=(
  ".mcp.json"
  "CLAUDE.md"
  "AGENTS.md"
  "GEMINI.md"
  "opencode.json"
  "opencode.jsonc"
  "protected-paths.txt"
  "contextual-tips.sh"
  "pre-tool.sh"
  "pre-commit"
  "commit-msg"
  ".rigpath"
  ".gitleaks.toml"
  "rig-guard.ts"
  "rig-session.ts"
  "rig-lifecycle.ts"
  "rig-observer.ts"
)
add_critical_protected() {
  local root="$1" rel
  for rel in "${RIG_CRITICAL_RELATIVE[@]}"; do
    RIG_PROTECTED+=("$root/$rel")
  done
}
add_rig_critical_protected() {
  local rig="$1" rel
  for rel in "${RIG_CRITICAL_RIG_RELATIVE[@]}"; do
    RIG_PROTECTED+=("$rig/$rel")
  done
}

bash_protected_hint() {
  # Conservative text match, including policy entries. Quotes and backslashes
  # are already removed by the caller. Ordinary commands with no path-like
  # token skip the policy read; custom bare-name entries are covered by the
  # write guard and by destructive targets.
  local protected_ref protected_entry
  case "$HINT_CMD" in
    */*|*.*|*'$'*|*'~'*|*pre-commit*|*commit-msg*|*rigpath*) ;;
    *) return 1 ;;
  esac
  for protected_ref in "${RIG_CRITICAL_RELATIVE[@]}" "${RIG_UNIQUE_BASENAMES[@]}"; do
    [[ -n "$protected_ref" && "$HINT_CMD" == *"${protected_ref%/}"* ]] && return 0
  done
  if [[ -n "${BASH_RIG_REL:-}" ]]; then
    for protected_ref in "${RIG_CRITICAL_RIG_RELATIVE[@]}"; do
      [[ "$HINT_CMD" == *"$BASH_RIG_REL/${protected_ref%/}"* ]] && return 0
    done
  fi
  case "$HINT_CMD" in
    *'$RIG_DIR'*|*'${RIG_DIR}'*|*'$REPO'*|*'${REPO}'*) return 0 ;;
  esac
  [[ -r "$BASH_RIG_DIR/rules/protected-paths.txt" ]] || return 1
  while IFS= read -r protected_entry || [[ -n "$protected_entry" ]]; do
    protected_entry="${protected_entry%$'\r'}"
    [[ "$protected_entry" =~ ^[[:space:]]*$ || "$protected_entry" =~ ^[[:space:]]*# ]] && continue
    case "$protected_entry" in
      '[REPO]/'*) protected_ref="${protected_entry#\[REPO\]/}" ;;
      '[RIG_DIR]/'*) protected_ref=""; [[ -n "$BASH_RIG_REL" ]] && protected_ref="$BASH_RIG_REL/${protected_entry#\[RIG_DIR\]/}" ;;
      *) continue ;;
    esac
    [[ -n "$protected_ref" && "$HINT_CMD" == *"${protected_ref%/}"* ]] && return 0
  done < "$BASH_RIG_DIR/rules/protected-paths.txt"
  return 1
}

# ── Physical paths ───────────────────────────────────────────────────────────
# These resolve on every tool call, so they use the shell's own resolver rather
# than spawning an interpreter. `pwd -P` is the shell's realpath: it walks the
# live directory and normalises every symlink the operating system would.
# Usage: physical_path <path>
physical_path() {
  local value="$1" resolved parent name
  if resolved=$(cd "$value" 2>/dev/null && pwd -P); then
    printf '%s\n' "$resolved"
    return 0
  fi
  while [[ "$value" == */ && "$value" != / ]]; do value="${value%/}"; done
  parent=$(dirname "$value")
  name="${value##*/}"
  if [[ "$parent" != "$value" ]] && resolved=$(cd "$parent" 2>/dev/null && pwd -P); then
    printf '%s\n' "$resolved/$name"
    return 0
  fi
  # Nothing in the chain resolves. Report the input so callers compare like
  # with like and fail closed on the mismatch.
  printf '%s\n' "$value"
}

# Resolve the Git directory Git names for a checkout: `.git` relative to the
# project for a normal repository, an absolute path for a linked worktree.
# Both forms name an existing directory, so physical_path is exact here.
# Usage: common_git_dir_path <project-root> <value>
common_git_dir_path() {
  local base="$1" value="$2"
  [[ "$value" == /* ]] || value="$base/$value"
  physical_path "$value"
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
        # Bytes out: a protected path may be non-ASCII (#839).
        sys.stdout.buffer.write(match.encode("utf-8"))
        break
' "$@"
}
# ── Installed hook root ──────────────────────────────────────────────────────
# A tool may run after /cd; its cwd must not decide which policy protects it.
# This is derived from the installed hook, and it is needed by the event reader
# below because the Rig directory hangs off the project root.
hook_dir="${0%/*}"
if [[ "$hook_dir" == "$0" ]]; then hook_dir="."; fi
HOOK_ROOT=$(cd "$hook_dir/../.." && pwd -P) || fail_closed "cannot resolve the installed hook root."

# ── One interpreter for the whole event ──────────────────────────────────────
# Decoding the payload, locating RIG_DIR, and extracting the per-tool fields
# used to cost four python3 spawns before any policy check ran. On a read-only
# tool call that was the entire cost of the hook, so all of it now happens in a
# single pass. The result is shell-quoted and evaluated; Bash commands contain
# newlines, so a line-oriented protocol would not be safe here.
unset RIG_FAIL_MESSAGE
RIG_EVENT=$(printf '%s' "$INPUT" | python3 -c '
import contextlib, importlib.util, io, json, os, shlex, sys

def emit(text):
    # Bytes out. print() would encode with the process locale, so under
    # LC_ALL=C with PYTHONUTF8=0 a non-ASCII path or command raised here and
    # the event pass appeared to fail (#839).
    sys.stdout.buffer.write((text + "\n").encode("utf-8"))

def refuse(message):
    emit("RIG_FAIL_MESSAGE=" + shlex.quote(message))
    raise SystemExit(1)

def resolve_rig_dir(root):
    # The policy directory is resolved by the installed helper, never by a
    # second copy of its rules and never by a target worktree helper.
    helper = os.path.join(root, "bin", "rig-path.py")
    spec = importlib.util.spec_from_file_location("rig_path", helper)
    if spec is None or spec.loader is None:
        return None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    captured = io.StringIO()
    saved = sys.argv
    sys.argv = [helper, root]
    try:
        with contextlib.redirect_stdout(captured):
            status = module.main()
    finally:
        sys.argv = saved
    if status != 0:
        return None
    value = captured.getvalue()
    return value[:-1] if value.endswith("\n") else value

try:
    # Bytes in, decoded as UTF-8 explicitly and strictly. A text read used the
    # process locale, so under LC_ALL=C with PYTHONUTF8=0 a valid non-ASCII
    # payload was refused and invalid bytes could be replaced into a document
    # that still parsed (#839). Strict decoding keeps the refusal: undecodable
    # input raises UnicodeError and is refused exactly as before.
    data = json.loads(sys.stdin.buffer.read().decode("utf-8"))
except (ValueError, UnicodeError):
    refuse("PreToolUse payload is malformed or has no trustworthy tool name.")

hook_root = sys.argv[1]
positional = sys.argv[2] if len(sys.argv) > 2 else ""

try:
    if not isinstance(data, dict): raise ValueError("event is not an object")
    native = data.get("tool_name", "")
    if not isinstance(native, str) or (native and positional and native != positional):
        raise ValueError("tool name mismatch")
    name = native or positional
    if not name: raise ValueError("tool name is missing")
    if not positional and "tool_input" not in data:
        raise ValueError("tool input is missing")
    if "tool_input" in data and not isinstance(data["tool_input"], dict):
        raise ValueError("tool input is not an object")
    event = data.get("hook_event_name", "PreToolUse")
    if event != "PreToolUse": raise ValueError("unexpected hook event")
except (ValueError, TypeError):
    refuse("PreToolUse payload is malformed or has no trustworthy tool name.")

try:
    cwd = data.get("cwd")
    event_cwd = os.path.abspath(cwd) if isinstance(cwd, str) and cwd else ""
except (OSError, TypeError, ValueError):
    refuse("PreToolUse event cwd could not be read.")

try:
    rig_dir = resolve_rig_dir(hook_root)
except Exception:
    rig_dir = None
if rig_dir is None:
    refuse("project .rigpath is invalid.")

write_tools = ("Write", "Edit", "MultiEdit", "NotebookEdit")
path_arg = ""
path_canonical = ""
if name in write_tools:
    tool_input = data.get("tool_input", data)
    if not isinstance(tool_input, dict):
        refuse("write tool input has no file path.")
    path_arg = tool_input.get("file_path") or tool_input.get("notebook_path")
    if not isinstance(path_arg, str) or not path_arg:
        refuse("write tool input has no file path.")
    if not os.path.isabs(path_arg):
        base = data.get("cwd") if isinstance(data.get("cwd"), str) else None
        path_arg = os.path.abspath(os.path.join(base or os.getcwd(), path_arg))
    try:
        # Resolve the filesystem path as the UTF-8 bytes the payload names.
        # A str path goes through the filesystem encoding, which is ASCII under
        # LC_ALL=C with PYTHONUTF8=0, so a valid non-ASCII path raised here and
        # the event was refused (#839). Bytes are locale-independent; decoding
        # back is exact because the payload was valid UTF-8.
        path_canonical = os.path.realpath(path_arg.encode("utf-8")).decode("utf-8")
    except (OSError, ValueError):
        refuse("write path could not be resolved.")

bash_command = None
if name == "Bash":
    tool_input = data.get("tool_input", data)
    command = tool_input.get("command") if isinstance(tool_input, dict) else None
    if isinstance(command, str):
        bash_command = command

emit("TOOL=" + shlex.quote(name))
emit("EVENT_CWD=" + shlex.quote(event_cwd))
emit("RIG_DIR=" + shlex.quote(rig_dir))
if name in write_tools:
    emit("PATH_ARG=" + shlex.quote(path_arg))
    emit("PATH_CANONICAL=" + shlex.quote(path_canonical))
if name == "Bash":
    emit("BASH_CMD_SET=" + ("1" if bash_command is not None else "0"))
    if bash_command is not None:
        emit("BASH_CMD=" + shlex.quote(bash_command))
' "$HOOK_ROOT" "$TOOL")
RIG_EVENT_STATUS=$?
eval "$RIG_EVENT"
[[ "$RIG_EVENT_STATUS" -eq 0 ]] || \
  fail_closed "${RIG_FAIL_MESSAGE:-PreToolUse payload is malformed or has no trustworthy tool name.}"
EVENT_CWD="${EVENT_CWD:-$PWD}"

# ── Repo root ────────────────────────────────────────────────────────────────
# The installed hook must sit at the project root it protects. Both roots come
# from a single Git query; a partial failure falls back to the individual
# queries so it still names the root that could not be resolved.
if GIT_ROOTS=$(git -C "$HOOK_ROOT" rev-parse --show-toplevel --git-common-dir 2>/dev/null); then
  REPO="${GIT_ROOTS%%$'\n'*}"
  COMMON_GIT_DIR="${GIT_ROOTS#*$'\n'}"
else
  REPO=$(git -C "$HOOK_ROOT" rev-parse --show-toplevel 2>/dev/null) || fail_closed "cannot resolve the installed project root."
  COMMON_GIT_DIR=$(git -C "$HOOK_ROOT" rev-parse --git-common-dir 2>/dev/null) || fail_closed "cannot resolve the project Git directory."
fi
[[ "$REPO" == "$HOOK_ROOT" ]] || fail_closed "hook path is outside its project root."
# Only a worktree comparison needs the physical form, so it is resolved on the
# first comparison instead of on every tool call.
if [[ "$COMMON_GIT_DIR" == /* ]]; then
  COMMON_GIT_DIR_RAW="$COMMON_GIT_DIR"
else
  COMMON_GIT_DIR_RAW="$REPO/$COMMON_GIT_DIR"
fi
COMMON_GIT_DIR_PHYSICAL=""
common_git_dir_physical() {
  if [[ -z "$COMMON_GIT_DIR_PHYSICAL" ]]; then
    COMMON_GIT_DIR_PHYSICAL=$(physical_path "$COMMON_GIT_DIR_RAW")
  fi
  printf '%s\n' "$COMMON_GIT_DIR_PHYSICAL"
}

# Return the linked worktree containing a path, including a path whose final
# directories do not exist yet. A nested, unrelated Git repository is ignored.
same_project_root_for_path() {
  local path="$1" directory root common roots
  # os.fsencode writes the bytes the argument arrived as, so a non-ASCII path
  # cannot fail the locale-dependent text stdout under LC_ALL=C (#839).
  directory=$(python3 -c 'import os,sys; p=os.path.realpath(sys.argv[1]); sys.stdout.buffer.write(os.fsencode(p if os.path.isdir(p) else os.path.dirname(p)))' "$path") || return 1
  while [[ ! -d "$directory" && "$directory" != / ]]; do
    directory=$(dirname "$directory")
  done
  roots=$(git -C "$directory" rev-parse --show-toplevel --git-common-dir 2>/dev/null) || return 1
  root="${roots%%$'\n'*}"
  common="${roots#*$'\n'}"
  common=$(common_git_dir_path "$directory" "$common") || return 1
  [[ "$common" == "$(common_git_dir_physical)" ]] || return 1
  printf '%s\n' "$root"
}

rig_dir_for_root() {
  local root="$1"
  python3 "$REPO/bin/rig-path.py" "$root"
}

# ── Resolve RIG_DIR ───────────────────────────────────────────────────────────
# Supports external .rig/ installations (see install.sh --rig-dir).
# If .rigpath exists in the repo root, it contains the absolute path to the
# .rig/ directory (which may be outside the repo). Otherwise default to $REPO/.rig.
# RIG_DIR was resolved in the event pass above; the project root it was derived
# from is the installed hook root, which is asserted equal to $REPO there.
[[ -n "$RIG_DIR" ]] || fail_closed "project .rigpath is invalid."

# Only the hookless fallback consumes approval here. Active Rig Git hooks
# validate expiry and claim approval at commit time instead.
commit_ok_age_seconds() {
  local file="$1" now mtime
  now=$(date +%s 2>/dev/null) || return 1
  mtime=$(stat -c %Y "$file" 2>/dev/null || stat -f %m "$file" 2>/dev/null) || return 1
  case "$now:$mtime" in *[!0-9:]*|:*) return 1 ;; esac
  printf '%s\n' "$((now - mtime))"
}

record_commit_fallback_pending() {
  local target_repo="$1" fallback_id pending previous_head
  fallback_id=$(printf '%s' "$INPUT" | python3 -c '
import hashlib, json, sys
data = json.loads(sys.stdin.buffer.read().decode("utf-8"))
value = data.get("tool_use_id")
print(hashlib.sha256(value.encode()).hexdigest()[:16] if isinstance(value, str) and value else "legacy")
') || fail_closed "fallback event identity could not be read."
  pending="$RIG_DIR/memory/.rig-commit-fallback-pending-$fallback_id"
  previous_head=$(git -C "$target_repo" rev-parse HEAD 2>/dev/null || true)
  printf '%s\n%s\n%s\n' "$fallback_id" "$target_repo" "$previous_head" > "$pending.tmp-$$" || \
    fail_closed "fallback progress marker could not be written."
  mv "$pending.tmp-$$" "$pending" || \
    fail_closed "fallback progress marker could not be installed."
}

# ── Session log ──────────────────────────────────────────────────────────────
# Logs every tool call with a timestamp. Useful for debugging agent behaviour.
# Scoped per-project so concurrent sessions on different projects don't
# contaminate each other's commit counts. Override with RIG_SESSION_LOG env var.
SESSION_LOG="${RIG_SESSION_LOG:-/tmp/the-rig-session-${REPO##*/}.log}"
echo "[$(date +%H:%M:%S)] PRE  $TOOL" >> "$SESSION_LOG"

# The early Bash gate rejects visible unmarked commits before execution. It is
# a heuristic over shell text; generated scripts and shell escapes can evade it.
# The Git hook is authoritative for explicitly marked subprocesses.
if [[ "$TOOL" == "Bash" ]]; then
  # Extracted from the event payload in the single pass above.
  [[ "${BASH_CMD_SET:-0}" == 1 ]] || fail_closed "Bash tool input has no command."

  # A plain Bash call need not be shell-parsed. In particular, opaque scripts
  # and heredoc bodies may contain quoting that shlex cannot interpret, while
  # the old hook allowed them when no Git commit was visible.
  VISIBLE_COMMIT=$(printf '%s' "$BASH_CMD" | python3 -c '
import re, sys
command = sys.stdin.buffer.read().decode("utf-8")
heredoc = re.compile(r"<<(-?)(?!<)\s*(?:\x27([A-Za-z_][A-Za-z_0-9]*)\x27|\"([A-Za-z_][A-Za-z_0-9]*)\"|([A-Za-z_][A-Za-z_0-9]*))")
visible = []
pending = []
for line in command.splitlines(keepends=True):
    if pending:
        delimiter, keep_body, strip_tabs = pending[0]
        content = line.rstrip("\r\n")
        if (content.lstrip("\t") if strip_tabs else content) == delimiter:
            pending.pop(0)
        elif keep_body:
            visible.append(line)
        continue
    visible.append(line)
    # A filename such as example.sh does not execute its heredoc body. A
    # shell command or eval can, including when it appears after a pipe.
    shell_heredoc = bool(re.search(r"(?<![A-Za-z0-9_.-])(?:bash|sh|eval)(?=\s|[;<|&()]|$)", line))
    for match in heredoc.finditer(line):
        # An unquoted heredoc expands command substitutions even when the
        # receiving command is cat. Inspect its body conservatively.
        pending.append((next(group for group in match.groups()[1:] if group), shell_heredoc or bool(match.group(4)), bool(match.group(1))))
command = "".join(visible)
# Shell backslash escaping can spell the Git binary as g\it.
command = re.sub(r"\\([A-Za-z])", r"\1", command)
pattern = r"\bgit(?:\s+(?:-C(?:\s+(?:\"[^\"]*\"|\x27[^\x27]*\x27|\S+)|\S+)|-c\s+\S+|--[A-Za-z0-9-]+))*\s+commit\b"
matches = list(re.finditer(pattern, command))
if not matches:
    print(0)
elif len(matches) != 1:
    print(2)
else:
    prefix = command[:matches[0].start()]
    print(1 if re.search(r"RIG_COMMIT_POLICY=guarded[ \t]+$", prefix) else 2)
') || fail_closed "Bash command could not be inspected for commits."

  # Build the protected list before the hint so the conservative reference
  # rule can name every path, including policy entries and custom names.
  # The common case is a command in the installed project itself; resolve a
  # different worktree only when the event cwd actually points elsewhere.
  BASH_REPO="$REPO"
  if [[ -n "${EVENT_CWD:-}" && "$(physical_path "$EVENT_CWD")" != "$REPO" ]]; then
    BASH_REPO=$(same_project_root_for_path "${EVENT_CWD}/.") || BASH_REPO="$REPO"
  fi
  BASH_RIG_DIR="$RIG_DIR"
  [[ "$BASH_REPO" == "$REPO" ]] || \
    BASH_RIG_DIR=$(rig_dir_for_root "$BASH_REPO" 2>/dev/null) || BASH_RIG_DIR="$RIG_DIR"
  BASH_RIG_REL=""
  case "$BASH_RIG_DIR" in
    "$BASH_REPO"/*) BASH_RIG_REL="${BASH_RIG_DIR#"$BASH_REPO"/}" ;;
  esac
  # Conservative protected-path rule: any Bash command whose text names a
  # protected path is refused, read or write. Quotes and backslashes are
  # removed first so !, heredocs, git --git-dir=, and quote-spliced names
  # cannot hide a reference. A read that names nothing protected stays
  # allowed. shopt is scoped.
  HINT_CMD="$BASH_CMD"
  HINT_CMD="${HINT_CMD//\'/}"
  HINT_CMD="${HINT_CMD//\"/}"
  HINT_CMD="${HINT_CMD//\\/}"
  NEED_PROTECTED_SCAN=0
  NEED_DESTRUCTIVE_SCAN=0
  if shopt -s nocasematch 2>/dev/null; then
    bash_protected_hint && NEED_PROTECTED_SCAN=1
    case "$HINT_CMD" in
      *rm[[:space:]]-*|*terraform*|*"bash -c"*|*"sh -c"*|*eval[[:space:]]*|*"gh "*|*"glab "*|*api.github.com*|*psql*drop*|*psql*truncate*|*mysql*drop*|*mysql*truncate*|*sqlite3*drop*|*mongosh*drop*|*redis-cli*|*kubectl*delete*|*"aws "*delete*|*"aws "*terminate*|*"aws "*"s3 "*rm*|*gcloud*delete*|*"az "*delete*|*docker*rm*|*docker*prune*|*docker*volume*|*docker*system*)
        NEED_DESTRUCTIVE_SCAN=1 ;;
    esac
    shopt -u nocasematch
  else
    bash_protected_hint && NEED_PROTECTED_SCAN=1
    case "$HINT_CMD" in
      *rm[[:space:]]-*|*terraform*|*"bash -c"*|*"sh -c"*|*eval[[:space:]]*|*"gh "*|*"glab "*|*api.github.com*|*psql*drop*|*psql*truncate*|*mysql*drop*|*mysql*truncate*|*sqlite3*drop*|*mongosh*drop*|*redis-cli*|*kubectl*delete*|*"aws "*delete*|*"aws "*terminate*|*"aws "*"s3 "*rm*|*gcloud*delete*|*"az "*delete*|*docker*rm*|*docker*prune*|*docker*volume*|*docker*system*)
        NEED_DESTRUCTIVE_SCAN=1 ;;
    esac
  fi
  NEED_SECURITY_SCAN=$((NEED_PROTECTED_SCAN + NEED_DESTRUCTIVE_SCAN))
  if [[ "$NEED_SECURITY_SCAN" -gt 0 ]]; then
    RIG_PROTECTED=()
    add_critical_protected "$REPO"
    [[ "$BASH_REPO" == "$REPO" ]] || add_critical_protected "$BASH_REPO"
    add_rig_critical_protected "$RIG_DIR"
    [[ "$BASH_RIG_DIR" == "$RIG_DIR" ]] || add_rig_critical_protected "$BASH_RIG_DIR"
    # The Git directory is not project content, but rm -rf .git is destructive.
    RIG_PROTECTED+=("$BASH_REPO/.git")
    if [[ -r "$BASH_RIG_DIR/rules/protected-paths.txt" ]]; then
      while IFS= read -r protected_entry || [[ -n "$protected_entry" ]]; do
        protected_entry="${protected_entry%$'\r'}"
        [[ "$protected_entry" =~ ^[[:space:]]*$ || "$protected_entry" =~ ^[[:space:]]*# ]] && continue
        case "$protected_entry" in
          '[REPO]/'*) RIG_PROTECTED+=("$BASH_REPO/${protected_entry#\[REPO\]/}") ;;
          '[RIG_DIR]/'*) RIG_PROTECTED+=("$BASH_RIG_DIR/${protected_entry#\[RIG_DIR\]/}") ;;
        esac
      done < "$BASH_RIG_DIR/rules/protected-paths.txt"
    fi
  fi
  # Defined only after the cheap hint matched, so the common path never
  # compiles this body.
  scan_bash_command() {
  RIG_BASH_POLICY=$(printf '%s' "$BASH_CMD" | python3 -c '
import hashlib, os, re, shlex, sys
command = sys.stdin.buffer.read().decode("utf-8")
repo = os.path.realpath(sys.argv[1])
cwd = os.path.realpath(sys.argv[2])
rig_dir = os.path.realpath(sys.argv[3])
protected_paths = [value for value in sys.argv[4:] if value]

def emit(key, value):
    sys.stdout.buffer.write((key + "=" + shlex.quote(value) + "\n").encode("utf-8"))

def normalize_command(text):
    # Shell removes empty quotes and backslash escapes before it resolves a
    # command name: r + two empty quotes + m and r\m both run rm. Remove only
    # empty quotes here so quoted arguments such as "build" keep their quotes.
    text = re.sub(r"\x27\x27|\"\"", "", text)
    text = re.sub(r"\\(.)", r"\1", text)
    return text

# Destructive commands. Quoted text is removed first so an echo or grep of a
# dangerous string is not a false positive; a shell wrapper (bash -c, eval)
# re-enables the raw text because that quoted script does execute.
DESTRUCTIVE_PATTERNS = (
    ("terraform destroy", re.compile(r"\bterraform\b[^\n;&|]*\bdestroy\b", re.I)),
    ("terraform apply", re.compile(r"\bterraform\b[^\n;&|]*\bapply\b", re.I)),
    ("SQL DROP or TRUNCATE", re.compile(r"\b(?:drop|truncate)\s+(?:table|database|schema|index|view|materialized)\b", re.I)),
    ("cloud delete", re.compile(r"\baws\b[^\n;&|]*\b(?:delete-[a-z0-9-]+|terminate-instances)\b", re.I)),
    ("cloud delete", re.compile(r"\baws\b[^\n;&|]*\bs3\s+rm\b[^\n;&|]*--recursive\b", re.I)),
    ("cloud delete", re.compile(r"\b(?:gcloud|az)\b[^\n;&|]*\bdelete\b", re.I)),
    ("kubernetes delete", re.compile(r"\bkubectl\b[^\n;&|]*\bdelete\b", re.I)),
    ("container delete", re.compile(r"\bdocker\s+(?:volume|system|network|image|container)\b[^\n;&|]*\b(?:rm|prune|remove)\b", re.I)),
    ("database delete", re.compile(r"\b(?:dropDatabase|drop_database|deleteDBCluster|delete-db-instance|volumeDelete|deleteVolume)\b", re.I)),
)

def strip_quoted(text):
    out = []
    quote = None
    index = 0
    while index < len(text):
        char = text[index]
        if quote is not None:
            if char == "\\" and quote == "\"" and index + 1 < len(text):
                index += 2
                continue
            if char == quote:
                quote = None
            index += 1
            continue
        if char == "\"" or char == "\x27":
            quote = char
            index += 1
            continue
        out.append(char)
        index += 1
    return "".join(out)

def is_dir_entry(raw):
    return raw.endswith(os.sep) or raw.endswith("/")

def same_path(candidate, entry):
    candidate = os.path.realpath(candidate)
    entry = os.path.realpath(entry)
    try:
        if os.path.exists(candidate) and os.path.exists(entry) and os.path.samefile(candidate, entry):
            return True
    except OSError:
        pass
    return candidate.casefold() == entry.casefold()

def protected_match(target, include_ancestors=False):
    lexical = os.path.abspath(target)
    candidate = os.path.realpath(lexical)
    for raw in protected_paths:
        entry = os.path.realpath(raw)
        # Directory rules protect everything below them. The lexical path
        # catches a symlink inside a protected directory that realpath would
        # resolve somewhere else.
        if is_dir_entry(raw):
            if (lexical.casefold() == entry.casefold() or
                    lexical.casefold().startswith(entry.casefold() + os.sep) or
                    candidate.casefold() == entry.casefold() or
                    candidate.casefold().startswith(entry.casefold() + os.sep)):
                return raw
        if lexical.casefold() == entry.casefold() or same_path(candidate, entry):
            return raw
        if include_ancestors and (
                entry.casefold().startswith(lexical.casefold() + os.sep) or
                entry.casefold().startswith(candidate.casefold() + os.sep)):
            return raw
    return ""

def inside_quotes(text, position):
    quote = None
    index = 0
    while index < position:
        char = text[index]
        if quote is not None:
            if char == "\\" and quote == "\"" and index + 1 < len(text):
                index += 2
                continue
            if char == quote:
                quote = None
        elif char in ("\"", "\x27"):
            quote = char
        index += 1
    return quote is not None

def destructive_rm(text, base):
    # "rm -rf on a protected root", not every build-directory cleanup.
    # Quoted targets stay quoted so rm -rf "build" is judged like rm -rf build.
    for match in re.finditer(r"(?:^|[^A-Za-z0-9_.-])rm\s+([^\n;&|]*)", text):
        rm_pos = text.find("rm", match.start())
        # A shell wrapper can appear anywhere, including after a pipe:
        # printf "rm -rf /" | sh. Match it in command position, not as an
        # argument (echo "rm -rf /" | grep sh stays a read).
        wrapper = re.search(
            r"(?:^|[;&|]\s*)(?:(?:sudo|doas|env|nice|timeout|exec|command|nohup|stdbuf|ionice|setsid|chroot|xargs|time|busybox)\s+)*(?:bash|sh|zsh|dash|ksh|eval)\b",
            text)
        if inside_quotes(text, rm_pos) and not wrapper:
            continue
        args = match.group(1)
        short_recursive = re.search(r"(?:^|\s)-[A-Za-z]*[rR]", args)
        short_force = re.search(r"(?:^|\s)-[A-Za-z]*[fF]", args)
        long_recursive = re.search(r"(?:^|\s)--recursive\b", args)
        long_force = re.search(r"(?:^|\s)--force\b", args)
        if not ((short_recursive and short_force) or (long_recursive and long_force)):
            continue
        try:
            tokens = shlex.split(args, posix=True)
        except ValueError:
            # A wrapper script leaves its closing quote in the segment:
            # bash -c "rm -rf /". Retry without unmatched trailing quotes.
            try:
                tokens = shlex.split(args.rstrip("\"\\\x27"), posix=True)
            except ValueError:
                # An unparseable recursive-force rm is treated as unsafe.
                return True
        targets = [token for token in tokens if not token.startswith("-")]
        if not targets:
            return True
        for target in targets:
            if "$" in target or "`" in target:
                return True
            if target in (".", "./", "..", "../", "/", "/*", "*", "~", "$HOME", "${HOME}", "$PWD"):
                return True
            candidate = os.path.realpath(os.path.join(base, os.path.expanduser(target)))
            if repo == candidate or repo.startswith(candidate + os.sep):
                return True
            if protected_match(candidate, include_ancestors=True):
                return True
    return False

# --- Read-intent allowlist -----------------------------------------------
# A Bash command that names a protected path is allowed only when every simple
# command in it is provably read-only. The allowlist is deliberately small:
# each entry only reads, and the checks below disable the write modes the
# command offers. Anything the guard cannot prove is denied, because the shell
# is a programming language and a write can hide in an option, a wrapper, a
# heredoc, or a variable.
UNIQUE_PROTECTED_BASENAMES = (
    ".mcp.json", "CLAUDE.md", "AGENTS.md", "GEMINI.md", "opencode.json",
    "opencode.jsonc", "protected-paths.txt", "contextual-tips.sh",
    "pre-tool.sh", "pre-commit", "commit-msg", ".rigpath", ".gitleaks.toml",
    "rig-guard.ts", "rig-session.ts", "rig-lifecycle.ts", "rig-observer.ts",
)
# Control-flow keywords turn one line into a program with branches. A read in
# one branch does not prove the other branch is read-only, so these are denied
# rather than parsed.
RESERVED_WORDS = set((
    "if", "then", "elif", "else", "fi", "for", "while", "until", "do",
    "done", "case", "esac", "select", "function", "coproc", "time", "{", "}",
))
# Prefixes that run another program. None is transparent for this purpose:
# env can set GIT_PAGER, xargs runs a command per line, sudo changes the user
# a write would run as, and command/nohup/... only obscure the real command.
WRAPPER_COMMANDS = set((
    "sudo", "doas", "env", "timeout", "xargs", "nice", "exec", "command",
    "nohup", "stdbuf", "setsid", "busybox", "ionice", "chroot", "time",
))
# Commands that only read. Each is used by the Rig shipped commands to inspect
# a governance file; the per-command checks below remove the write modes.
READ_ONLY_COMMANDS = set((
    "cat", "head", "tail", "less", "grep", "rg", "awk", "sed", "shasum",
    "sha256sum", "stat", "ls", "find", "tr", "diff", "cmp", "wc", "sort",
    "cut", "echo", "printf", "test", "[", "[[", "true", "false", ":",
    "exit", "return",
))
GIT_READ_SUBCOMMANDS = set(("diff", "status", "log", "show", "add"))
FIND_WRITE_ACTIONS = ("-delete", "-exec", "-execdir", "-ok", "-okdir",
                      "-fprint", "-fprint0", "-fprintf", "-fls")


def quoted_stripped(text):
    # Quotes and backslashes are removed so a quote-spliced name such as
    # cat .mcp.json (written with quotes inside the name) still matches.
    text = re.sub(r"[\x27\"\\]", "", text)
    text = re.sub(r"\s+", " ", text)
    return re.sub(r"/+", "/", text).casefold()


def splice_normalized(text):
    # Shell removes empty quotes and backslash escapes before it resolves a
    # word. Removing only those keeps a name that was split across quotes
    # split, which is how a quote-spliced reference is detected.
    text = re.sub(r"\x27\x27|\"\"", "", text)
    text = re.sub(r"\\(.)", r"\1", text)
    text = re.sub(r"\s+", " ", text)
    return re.sub(r"/+", "/", text).casefold()


def protected_forms(repo, rig_dir, protected_paths):
    forms = []
    for raw in protected_paths:
        clean = os.path.normpath(raw)
        # .git is listed for the destructive rm check; it is not agent config,
        # and matching it would over-block ordinary .gitignore reads.
        if clean == os.path.join(repo, ".git"):
            continue
        forms.append((clean, raw))
        # A repo-relative form and the $REPO spelling cover the way shipped
        # commands name an in-repo governance file.
        try:
            relative = os.path.relpath(clean, repo)
        except ValueError:
            relative = ""
        if relative and relative != ".." and not relative.startswith(".." + os.sep):
            forms.append((relative, raw))
            forms.append(("$REPO/" + relative, raw))
            forms.append(("${REPO}/" + relative, raw))
        # A Rig directory outside the repo is named through $RIG_DIR. Its bare
        # relative tail (processes, rules) is not a protected path on its own.
        try:
            rig_relative = os.path.relpath(clean, rig_dir)
        except ValueError:
            rig_relative = ""
        if rig_relative and rig_relative != ".." and not rig_relative.startswith(".." + os.sep):
            forms.append(("$RIG_DIR/" + rig_relative, raw))
            forms.append(("${RIG_DIR}/" + rig_relative, raw))
        base_name = os.path.basename(clean)
        if base_name in UNIQUE_PROTECTED_BASENAMES:
            forms.append((base_name, raw))
    return forms


def protected_reference(command, forms):
    stripped = quoted_stripped(command)
    for form, raw in forms:
        if form and form.casefold() in stripped:
            return form, raw
    return None


def read_balanced(text, start):
    # start points at the opening "(". The matching ")" is returned; quoted
    # regions and backslash escapes are skipped so a paren inside a string
    # cannot end the region early.
    depth = 0
    index = start
    while index < len(text):
        char = text[index]
        if char == "\\":
            index += 2
            continue
        if char == "\x27":
            end = text.find("\x27", index + 1)
            if end < 0:
                raise ValueError("unterminated quote")
            index = end + 1
            continue
        if char == "\"":
            index += 1
            while index < len(text) and text[index] != "\"":
                if text[index] == "\\":
                    index += 2
                else:
                    index += 1
            if index >= len(text):
                raise ValueError("unterminated quote")
            index += 1
            continue
        if char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
            if depth == 0:
                return index
        index += 1
    raise ValueError("unbalanced substitution")


def strip_substitutions(text, depth=0):
    # Command substitutions execute, so their bodies are inspected as commands
    # and replaced with a placeholder the outer command does not parse.
    if depth > 8:
        raise ValueError("nested substitution limit")
    out = []
    inner = []
    index = 0
    while index < len(text):
        char = text[index]
        if char == "\\":
            out.append(text[index:index + 2])
            index += 2
            continue
        if char == "\x27":
            end = text.find("\x27", index + 1)
            if end < 0:
                raise ValueError("unterminated quote")
            out.append(text[index:end + 1])
            index = end + 1
            continue
        if text.startswith("$((", index):
            end = text.find("))", index + 3)
            if end < 0:
                raise ValueError("unbalanced arithmetic")
            out.append("RIGSUB")
            index = end + 2
            continue
        if text.startswith("$(", index):
            end = read_balanced(text, index + 1)
            inner.append(text[index + 2:end])
            out.append("RIGSUB")
            index = end + 1
            continue
        if char == "`":
            end = text.find("`", index + 1)
            if end < 0:
                raise ValueError("unterminated backtick")
            inner.append(text[index + 1:end])
            out.append("RIGSUB")
            index = end + 1
            continue
        out.append(char)
        index += 1
    return "".join(out), inner


def shell_lex(text):
    # POSIX-ish tokenizer: keeps quoted text together, records whether a word
    # needed quotes or escapes, and returns shell operators as their own
    # tokens. A word whose raw spelling differs from its value was assembled
    # from quotes or escapes and cannot name a command this guard trusts.
    tokens = []
    index = 0
    length = len(text)
    while index < length:
        char = text[index]
        if char in " \t\r":
            index += 1
            continue
        if char == "\n":
            tokens.append(("\n", "\n", False, True))
            index += 1
            continue
        if char == "#" and (not tokens or tokens[-1][3]):
            while index < length and text[index] != "\n":
                index += 1
            continue
        pair = text[index:index + 2]
        if pair in ("&&", "||", ">>", "<<", ">|", "&>", ">&", "<>"):
            tokens.append((pair, pair, False, True))
            index += 2
            continue
        if char in ";|&()<>":
            tokens.append((char, char, False, True))
            index += 1
            continue
        start = index
        value = []
        quoted = False
        while index < length:
            char = text[index]
            if char in " \t\r\n;|&()<>":
                break
            if char == "\\":
                quoted = True
                index += 1
                if index < length:
                    value.append(text[index])
                    index += 1
                continue
            if char == "\x27":
                quoted = True
                index += 1
                while index < length and text[index] != "\x27":
                    value.append(text[index])
                    index += 1
                if index >= length:
                    raise ValueError("unterminated single quote")
                index += 1
                continue
            if char == "\"":
                quoted = True
                index += 1
                while index < length and text[index] != "\"":
                    if text[index] == "\\" and index + 1 < length:
                        value.append(text[index + 1])
                        index += 2
                        continue
                    value.append(text[index])
                    index += 1
                if index >= length:
                    raise ValueError("unterminated double quote")
                index += 1
                continue
            value.append(char)
            index += 1
        tokens.append(("".join(value), text[start:index], quoted, False))
    return tokens


def expand_path(value, repo, rig_dir, cwd):
    expanded = value
    expanded = expanded.replace("${RIG_DIR}", rig_dir).replace("$RIG_DIR", rig_dir)
    expanded = expanded.replace("${REPO}", repo).replace("$REPO", repo)
    expanded = expanded.replace("${PWD}", cwd).replace("$PWD", cwd)
    expanded = os.path.expanduser(expanded)
    if not os.path.isabs(expanded):
        expanded = os.path.join(cwd, expanded)
    return os.path.realpath(expanded)


def validate_read_command(name, args, repo, rig_dir, cwd, tokens):
    values = [token[0] for token in args]
    if name in ("cat", "head", "tail", "less", "shasum", "sha256sum", "stat",
                "ls", "tr", "cmp", "wc", "cut", "echo", "printf", "test",
                "[", "[[", "true", "false", ":", "exit", "return"):
        return ""
    if name == "grep":
        return ""
    if name == "rg":
        for value in values:
            if value in ("--pre", "--pre-glob") or value.startswith("--pre="):
                return "ripgrep preprocessor"
        return ""
    if name == "sort":
        for value in values:
            if value in ("-o", "--output", "--compress-program") or value.startswith("--output="):
                return "sort output file"
        return ""
    if name == "diff":
        for value in values:
            if value in ("-o", "--output") or value.startswith("--output="):
                return "diff output file"
        return ""
    if name == "find":
        for value in values:
            if value.startswith(FIND_WRITE_ACTIONS):
                return "find write action"
        return ""
    if name == "sed":
        for value in values:
            if value in ("--in-place",) or value.startswith("--in-place="):
                return "sed in-place edit"
            if re.match(r"^-[^-]*i", value):
                return "sed in-place edit"
        return ""
    if name == "awk":
        for value in values:
            if value in ("-i", "--include"):
                return "awk in-place edit"
            if not value.startswith("-") and (
                    "system" in value or "getline" in value or ">" in value or "|" in value):
                return "awk program can write"
        return ""
    return "command is not read-only"


def validate_git(args):
    index = 0
    while index < len(args):
        value = args[index][0]
        if value == "-C":
            index += 2
            continue
        if value.startswith("-C") and len(value) > 2:
            index += 1
            continue
        if value in ("-c", "--config-env") or value.startswith("--config-env=") or (
                value.startswith("-c") and len(value) > 2):
            return "git config override"
        if value in ("--git-dir", "--work-tree", "--namespace", "--exec-path",
                     "--super-prefix") or value.startswith(("--git-dir=", "--work-tree=",
                                                            "--namespace=", "--exec-path=",
                                                            "--super-prefix=")):
            return "git repository override"
        if value in ("--no-pager", "--paginate", "--literal-pathspecs",
                     "--no-replace-objects", "-P"):
            index += 1
            continue
        break
    if index >= len(args):
        return "git without a subcommand"
    subcommand = args[index][0]
    if subcommand not in GIT_READ_SUBCOMMANDS:
        return "git subcommand " + subcommand
    for token in args[index + 1:]:
        value = token[0]
        if value in ("-o", "--output") or value.startswith("--output="):
            return "git output file"
        if value in ("--ext-diff", "--textconv") or value.startswith(("--ext-diff=", "--textconv=")):
            return "git external diff"
    return ""


def validate_python(args, repo, rig_dir, cwd):
    if not args:
        return "python without a script"
    script = args[0][0]
    if script.startswith("-") or script == "-":
        return "python inline or option"
    path = expand_path(script, repo, rig_dir, cwd)
    roots = (os.path.realpath(os.path.join(repo, "bin")),
             os.path.realpath(os.path.join(rig_dir, "bin")))
    if not any(path == root or path.startswith(root + os.sep) for root in roots):
        return "python script outside bin"
    for token in args[1:]:
        if token[0] in ("-c", "-m"):
            return "python inline code"
    return ""


def validate_rig_config(args):
    if args and args[0][0] in ("get", "list", "show"):
        return ""
    return "rig-config write subcommand"


def validate_rig(args):
    values = [token[0] for token in args]
    if not values:
        return "bin/rig without a subcommand"
    if values[0] in ("--version", "--help", "-h", "version", "help", "doctor",
                     "status", "check", "verify", "sessions", "preflight"):
        return ""
    if values[0] == "config" and len(values) > 1 and values[1] in ("get", "list", "show"):
        return ""
    if values[0] == "worktree" and len(values) > 1 and values[1] == "list":
        return ""
    return "bin/rig write subcommand " + values[0]


def validate_bash(args, repo, rig_dir, cwd):
    index = 0
    while index < len(args) and args[index][0].startswith("-"):
        if args[index][0] == "--":
            index += 1
            break
        return "shell option " + args[index][0]
    if index >= len(args):
        return "shell without a script"
    script = args[index][0]
    path = expand_path(script, repo, rig_dir, cwd)
    expected = os.path.realpath(os.path.join(rig_dir, "contextual-tips.sh"))
    if path != expected:
        return "shell script outside the Rig helper"
    rest = [token[0] for token in args[index + 1:]]
    if not rest:
        return ""
    if rest[0] in ("--list", "list", "--help", "-h"):
        return ""
    if rest[0] == "--show" and len(rest) == 2:
        return ""
    return "helper write mode " + rest[0]


def check_simple_command(tokens, repo, rig_dir, cwd):
    if not tokens:
        return ""
    for index, token in enumerate(tokens):
        if token[3] and token[0] == "<<":
            return "heredoc body"
        if token[3] and token[0] in (">", ">>", ">|", "&>", ">&", "<>"):
            target = tokens[index + 1][0] if index + 1 < len(tokens) else ""
            # A read command may discard its output or duplicate a descriptor;
            # those write no path. Anything else is a file write this guard
            # cannot prove is outside the protected set.
            if target == "/dev/null":
                continue
            if token[0] in (">&", "&>") and re.match(r"^&?[0-9]+$", target):
                continue
            return "output redirection"
    # A pure scalar or array assignment cannot write a file by itself. An
    # array assignment is NAME=(...); anything else with a paren is a
    # subshell, a grouped list, or a process substitution, none of which this
    # guard parses.
    first = tokens[0]
    if not first[3] and re.match(r"^[A-Za-z_][A-Za-z0-9_]*\+?=", first[0]):
        if len(tokens) == 1:
            return ""
        if len(tokens) > 1 and tokens[1][3] and tokens[1][0] == "(":
            depth = 0
            for index in range(1, len(tokens)):
                if tokens[index][3] and tokens[index][0] == "(":
                    depth += 1
                elif tokens[index][3] and tokens[index][0] == ")":
                    depth -= 1
                    if depth == 0:
                        if index != len(tokens) - 1:
                            return "grouping after assignment"
                        return ""
            return "unbalanced grouping"
    for token in tokens:
        if token[3] and token[0] in ("(", ")"):
            return "subshell or process substitution"
    index = 0
    while index < len(tokens) and not tokens[index][3] and re.match(
            r"^[A-Za-z_][A-Za-z0-9_]*\+?=", tokens[index][0]):
        index += 1
    if index >= len(tokens):
        return ""
    for token in tokens[:index]:
        if not token[3] and not token[2] and token[0] == "!":
            return "negation"
    args = tokens[index:]
    if args[0][3]:
        return "operator in command position"
    name_token = args[0]
    name = name_token[0]
    if name_token[2] or name_token[1] != name:
        return "quote-spliced command name " + name
    if name == "!" or name in RESERVED_WORDS:
        return "control flow " + name
    if name in WRAPPER_COMMANDS:
        return "wrapper prefix " + name
    if name == "read":
        if any(token[3] and token[0] == "<" for token in tokens):
            return ""
        return "read without input"
    if name == "git":
        return validate_git(args[1:])
    if name == "python3":
        return validate_python(args[1:], repo, rig_dir, cwd)
    if name in ("bin/rig-config", "rig-config"):
        return validate_rig_config(args[1:])
    if name in ("bin/rig", "rig"):
        return validate_rig(args[1:])
    if name in ("bash", "sh"):
        return validate_bash(args[1:], repo, rig_dir, cwd)
    if name in READ_ONLY_COMMANDS:
        return validate_read_command(name, args[1:], repo, rig_dir, cwd, tokens)
    return "command is not read-only"


def check_protected_tokens(tokens, repo, rig_dir, cwd):
    commands = []
    current = []
    for token in tokens:
        if token[3] and token[0] in (";", "&&", "||", "|", "&", "\n"):
            commands.append(current)
            current = []
        else:
            current.append(token)
    commands.append(current)
    for command in commands:
        reason = check_simple_command(command, repo, rig_dir, cwd)
        if reason:
            return reason
    return ""


def protected_label(raw, repo, rig_dir):
    value = raw.rstrip("/")
    if value.startswith("[REPO]/"):
        return os.path.join(repo, value[len("[REPO]/"):])
    if value.startswith("[RIG_DIR]/"):
        return os.path.join(rig_dir, value[len("[RIG_DIR]/"):])
    return value


def protected_access(command, repo, rig_dir, cwd, forms):
    hit = protected_reference(command, forms)
    if hit is None:
        return ""
    form, raw = hit
    label = protected_label(raw, repo, rig_dir)
    if form.casefold() not in splice_normalized(command):
        return label + " (quote-spliced name)"
    try:
        placeholder, substitutions = strip_substitutions(command)
    except ValueError:
        return label + " (unparseable shell quoting)"
    for body in substitutions:
        nested = protected_access(body, repo, rig_dir, cwd, forms)
        if nested:
            return nested
    try:
        tokens = shell_lex(placeholder)
    except ValueError:
        return label + " (unparseable shell quoting)"
    reason = check_protected_tokens(tokens, repo, rig_dir, cwd)
    return (label + ": " + reason) if reason else ""

# A quoted SQL statement or cloud call is still destructive when a client
# executes it: psql -c "DROP TABLE users". The executor must be unquoted, so
# echo "DROP TABLE users" stays a false positive.
EXECUTOR = re.compile(r"(?<![A-Za-z0-9_.-])(?:psql|mysql|mariadb|sqlite3|clickhouse-client|mongosh|mongo|redis-cli|terraform|aws|gcloud|az|kubectl|docker|helm|flyctl|heroku)\b", re.I)

def destructive_kind(text):
    normalized = normalize_command(text)
    scan = strip_quoted(normalized)
    for name, regex in DESTRUCTIVE_PATTERNS:
        if regex.search(scan):
            return name
    if destructive_rm(normalized, cwd):
        return "recursive delete"
    if re.search(r"(?<![A-Za-z0-9_.-])(?:bash|sh|zsh|eval)\b", scan) or EXECUTOR.search(scan):
        for name, regex in DESTRUCTIVE_PATTERNS:
            if regex.search(normalized):
                return name
        if destructive_rm(normalized, cwd):
            return "recursive delete"
    return ""

# Production scope is decided from credential-bearing settings only. A build
# variable such as NODE_ENV=production is not evidence that this command can
# reach production, and refusing on it would train people to bypass the gate.
PROD_MARKER = re.compile(r"(?:^|[^a-z0-9])(?:prod|production|prd)(?:[^a-z0-9]|$)", re.I)
PROD_KEYS = ("AWS_PROFILE", "AWS_DEFAULT_PROFILE", "AWS_ROLE_ARN",
             "GOOGLE_CLOUD_PROJECT", "GCLOUD_PROJECT", "GCP_PROJECT",
             "DATABASE_URL", "PGHOST", "MYSQL_HOST", "REDIS_URL",
             "KUBECONFIG", "KUBE_CONTEXT", "KUBE_NAMESPACE")
PROD_ASSIGN = re.compile(r"\b(?:AWS_PROFILE|AWS_DEFAULT_PROFILE|AWS_ROLE_ARN|GOOGLE_CLOUD_PROJECT|GCLOUD_PROJECT|GCP_PROJECT|DATABASE_URL|PGHOST|MYSQL_HOST|REDIS_URL|KUBECONFIG|KUBE_CONTEXT|KUBE_NAMESPACE)=(\"[^\"]*\"|\x27[^\x27]*\x27|[^\s;&|]+)")
PROD_FLAG = re.compile(r"(?:--profile|--project|--context|--environment|--subscription|-var-file)(?:=|\s+)(\"[^\"]*\"|\x27[^\x27]*\x27|[^\s;&|]+)", re.I)

def production_scope(text):
    for key in PROD_KEYS:
        value = os.environ.get(key, "")
        if isinstance(value, str) and PROD_MARKER.search(value):
            return key
    for match in PROD_ASSIGN.finditer(text):
        if PROD_MARKER.search(match.group(1)):
            return match.group(0).split("=", 1)[0]
    match = PROD_FLAG.search(text)
    if match and PROD_MARKER.search(match.group(1)):
        return match.group(1).strip("\"\x27")
    return ""

CONFIRM_PREFIX = re.compile(r"^\s*(?:env\s+)?RIG_DESTRUCTIVE_CONFIRM=(\"[^\"]*\"|\x27[^\x27]*\x27|\S+)\s+")

def confirmation(text):
    provided = os.environ.get("RIG_DESTRUCTIVE_CONFIRM", "")
    match = CONFIRM_PREFIX.match(text)
    if match:
        provided = match.group(1).strip("\"\x27")
        text = text[match.end():]
    token = hashlib.sha256(text.strip().encode("utf-8")).hexdigest()[:12]
    return token, ("1" if provided.strip() == token else "0")

# Credential-shaped strings in output the agent is about to post publicly.
# Prefixes and key headers only: a generic long-string rule would flag commit
# SHAs and paths.
SECRET_PATTERNS = (
    ("AWS access key", re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b")),
    ("GitHub token", re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})\b")),
    ("GitLab token", re.compile(r"\bglpat-[A-Za-z0-9_-]{20,}\b")),
    ("Slack token", re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b")),
    ("OpenAI-style key", re.compile(r"\bsk-(?:ant-|proj-|svcacct-)?[A-Za-z0-9_-]{20,}\b")),
    ("Google API key", re.compile(r"\bAIza[0-9A-Za-z_-]{35}\b")),
    ("npm token", re.compile(r"\bnpm_[A-Za-z0-9]{36}\b")),
    ("private key block", re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |DSA |PGP )?PRIVATE KEY-----")),
    ("JWT", re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b")),
)
PLACEHOLDER = re.compile(r"(?i)example|placeholder|redacted|dummy|fake|xxxx|your[-_]?token")

def posted_output(text):
    if re.search(r"(?<![A-Za-z0-9_.-])(?:gh|glab)\s+(?:pr|mr|issue|release|gist)\s+(?:comment|review|create|edit|note)\b", text, re.I):
        return True
    if re.search(r"(?<![A-Za-z0-9_.-])(?:gh|glab)\s+api\b", text, re.I) and re.search(
            r"(?:--method(?:=|\s+)(?:POST|PATCH|PUT)|-X\s*(?:POST|PATCH|PUT)|(?:^|\s)(?:-f|--field|-F|--raw-field|--input|--body-file|--notes-file)\b)",
            text, re.I):
        return True
    if re.search(r"(?<![A-Za-z0-9_.-])curl\b[^\n]*(?:api\.github\.com|api\.gitlab\.com)", text, re.I) and re.search(
            r"(?:-d|--data|--data-raw|--data-binary|-F|--form|-X\s*(?:POST|PATCH|PUT)|--request\s+(?:POST|PATCH|PUT))",
            text, re.I):
        return True
    return False

def posted_content(text):
    # Tokenizing with the guard shell lexer, not shlex, keeps a comment body
    # that contains a shell-escaped apostrophe readable instead of failing
    # closed on it.
    try:
        tokens = [token[0] for token in shell_lex(text) if not token[3]]
    except ValueError:
        return None
    paths = []
    index = 0
    file_flags = ("--body-file", "--notes-file", "--input")
    at_flags = ("-F", "-f", "--field", "--raw-field", "-d", "--data",
                "--data-raw", "--data-binary", "--form")
    while index < len(tokens):
        token = tokens[index]
        handled = False
        # pflag accepts --flag=value and -F=value as well as the bare flag
        # followed by a value. Both spellings name the same file.
        for flag in file_flags:
            if token == flag and index + 1 < len(tokens):
                paths.append(tokens[index + 1])
                index += 2
                handled = True
                break
            if token.startswith(flag + "="):
                paths.append(token.split("=", 1)[1])
                index += 1
                handled = True
                break
        if handled:
            continue
        for flag in at_flags:
            value = None
            if token == flag and index + 1 < len(tokens):
                value = tokens[index + 1]
                index += 2
            elif token.startswith(flag + "="):
                value = token.split("=", 1)[1]
                index += 1
            elif flag in ("-F", "-f", "-d") and token.startswith(flag) and len(token) > len(flag):
                value = token[len(flag):]
                index += 1
            if value is not None:
                value = value.strip("\"\x27")
                if "=@" in value:
                    paths.append(value.split("=@", 1)[1])
                elif value.startswith("@"):
                    paths.append(value[1:])
                handled = True
                break
        if handled:
            continue
        if token in ("--body", "-b", "--notes", "-n") and index + 1 < len(tokens):
            body = tokens[index + 1]
            for match in re.finditer(r"\$\(\s*cat\s+([^)]+)\)", body):
                paths.append(match.group(1).strip().strip("\"\x27"))
            index += 2
            continue
        index += 1
    # gh gist create <file> posts the file body.
    for index, token in enumerate(tokens):
        if os.path.basename(token) not in ("gh", "glab"):
            continue
        if index + 2 < len(tokens) and tokens[index + 1] == "gist" and tokens[index + 2] == "create":
            skip_next = False
            for arg in tokens[index + 3:]:
                if skip_next:
                    skip_next = False
                    continue
                if arg in ("-d", "--desc", "-f", "--filename"):
                    skip_next = True
                    continue
                if arg == "-":
                    return None  # stdin cannot be scanned
                if arg.startswith("-"):
                    continue
                paths.append(arg)
    content = text
    for path in sorted(set(path for path in paths if path)):
        if path == "-":
            return None
        if not os.path.isabs(path):
            path = os.path.join(cwd, os.path.expanduser(path))
        try:
            with open(path, encoding="utf-8", errors="replace") as handle:
                content += "\n" + handle.read(65536)
        except OSError:
            return None
    return content


def secret_name(text):
    for name, regex in SECRET_PATTERNS:
        for match in regex.finditer(text):
            if not PLACEHOLDER.search(match.group(0)):
                return name
    return ""

normalized = normalize_command(command)
PROTECTED_FORMS = protected_forms(repo, rig_dir, protected_paths)
emit("PROTECTED_REFUSAL", protected_access(command, repo, rig_dir, cwd, PROTECTED_FORMS))
kind = destructive_kind(normalized)
emit("DESTRUCTIVE_KIND", kind)
if kind:
    token, confirmed = confirmation(command)
    emit("DESTRUCTIVE_TOKEN", token)
    emit("DESTRUCTIVE_CONFIRMED", confirmed)
    emit("DESTRUCTIVE_PROD", production_scope(command))
else:
    emit("DESTRUCTIVE_TOKEN", "")
    emit("DESTRUCTIVE_CONFIRMED", "0")
    emit("DESTRUCTIVE_PROD", "")
if posted_output(normalized):
    content = posted_content(command)
    emit("AGENT_OUTPUT_SECRET", "unreadable-body-file" if content is None else secret_name(content))
else:
    emit("AGENT_OUTPUT_SECRET", "")
' "$BASH_REPO" "${EVENT_CWD:-$REPO}" "$BASH_RIG_DIR" "${RIG_PROTECTED[@]}") || \
    fail_closed "Bash command could not be inspected for writes."
  eval "$RIG_BASH_POLICY"
  : "${VISIBLE_COMMIT:=0}"
  if [[ -n "${PROTECTED_REFUSAL:-}" ]]; then
    fail_closed "Refusing Bash command that names protected path '$PROTECTED_REFUSAL'. Only a provably read-only command may name it; use the Read tool to read the file, or /rig-propose (or a human) to change it."
  fi
  if [[ -n "${AGENT_OUTPUT_SECRET:-}" ]]; then
    if [[ "$AGENT_OUTPUT_SECRET" == "unreadable-body-file" ]]; then
      fail_closed "Refusing to post agent output: the body or notes file could not be read for secret scanning."
    fi
    fail_closed "Refusing to post agent output containing a credential-shaped string ($AGENT_OUTPUT_SECRET). Remove it from the comment or review body before posting."
  fi
  if [[ -n "${DESTRUCTIVE_PROD:-}" ]]; then
    fail_closed "Refusing destructive command ($DESTRUCTIVE_KIND): production-scoped credentials are detectable ($DESTRUCTIVE_PROD). Unset the production profile or credential before retrying; this refusal has no override."
  fi
  if [[ -n "${DESTRUCTIVE_KIND:-}" && "${DESTRUCTIVE_CONFIRMED:-0}" != "1" ]]; then
    fail_closed "destructive command ($DESTRUCTIVE_KIND) requires explicit confirmation.
Re-run the same command with this prefix: RIG_DESTRUCTIVE_CONFIRM=$DESTRUCTIVE_TOKEN
The token is a deterministic speed bump, not a human-identity check; the
production-scope refusal is the hard control. The override is appended to the
project security log."
  fi
  if [[ -n "${DESTRUCTIVE_KIND:-}" ]]; then
    SECURITY_LOG="$RIG_DIR/memory/security-overrides.log"
    mkdir -p "$RIG_DIR/memory" 2>/dev/null || \
      fail_closed "destructive override could not be logged."
    # The writer is append-only; the file itself is not immutable. Create it
    # private so a log line cannot leak paths or command classes through a
    # world-readable mode. Strip tabs and newlines from the only
    # caller-controlled field so it cannot forge a second log line.
    AGENT_NAME="${RIG_AGENT:-claude}"
    AGENT_NAME="${AGENT_NAME//$'\t'/ }"
    AGENT_NAME="${AGENT_NAME//$'\n'/ }"
    AGENT_NAME="${AGENT_NAME//$'\r'/ }"
    (umask 077; printf '%s\tdestructive:%s\t%s\t%s\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$DESTRUCTIVE_KIND" \
      "$DESTRUCTIVE_TOKEN" "$AGENT_NAME" >> "$SECURITY_LOG") || \
      fail_closed "destructive override could not be logged."
    chmod 600 "$SECURITY_LOG" 2>/dev/null || \
      fail_closed "destructive override log permissions could not be secured."
  fi
  }
  if [[ "$NEED_SECURITY_SCAN" -gt 0 ]]; then
    scan_bash_command
  fi
  if [[ "$VISIBLE_COMMIT" == 2 ]]; then
    fail_closed "Commit blocked by The Rig. Use one RIG_COMMIT_POLICY=guarded git commit after approval; the active Rig guard consumes the target worktree's one-use approval."
  fi
  if [[ "$VISIBLE_COMMIT" == 1 ]]; then
    BASH_CMD_LOWER=$(printf '%s' "$BASH_CMD" | tr '[:upper:]' '[:lower:]') || \
      fail_closed "Bash command could not be normalized."
    if [[ "$BASH_CMD" =~ (^|[[:space:]])(--no-verify|-n)([[:space:]]|$) ]] || \
       [[ "$BASH_CMD_LOWER" == *core.hookspath* || "$BASH_CMD" == *HUSKY=0* || "${HUSKY:-}" == 0 ]]; then
      fail_closed "Commit blocked by The Rig. This command disables the Git commit-msg hook."
    fi
    # Literal environment overrides can redirect Git after a static -C/cd
    # resolution. Run such commands from the target worktree directly.
    if [[ "$BASH_CMD" == *GIT_DIR=* || "$BASH_CMD" == *GIT_WORK_TREE=* ]]; then
      fail_closed "Git environment overrides make the visible commit target uncertain. Run from the target worktree."
    fi
  # Track literal cd and git -C arguments, including scripts passed to
  # sh/bash -c. The event cwd is used when supplied; the process cwd is the
  # legacy fallback. Refuse visible commits with an unresolved target.
  COMMIT_TARGETS=$(printf '%s' "$INPUT" | python3 -c '
import json, os, re, shlex, sys
data = json.loads(sys.stdin.buffer.read().decode("utf-8"))
command = data.get("tool_input", data).get("command", "")
cwd = data.get("cwd") if isinstance(data.get("cwd"), str) else None
operators = (";", "&&", "||", "|", "&", "(", ")")

def resolve(base, value):
    if base is None or "$" in value or "`" in value:
        return None
    return os.path.abspath(os.path.join(base, os.path.expanduser(value)))

def subject_from_file(base, value):
    path = resolve(base, value)
    if path is None:
        return ""
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.readline().strip()
    except (OSError, UnicodeError):
        return ""

def inspect(script, current, depth=0):
    if depth > 8:
        raise ValueError("nested shell limit exceeded")
    lexer = shlex.shlex(script, posix=True, punctuation_chars=";&|()")
    lexer.whitespace_split = True
    lexer.commenters = ""
    # shlex groups adjacent punctuation (for example ");"). Split it into
    # shell operators so a subshell cannot leak its cd into the parent.
    tokens = []
    for token in lexer:
        tokens.extend(re.findall(r"&&|\|\||[;&|()]", token) if re.fullmatch(r"[;&|()]+", token) else [token])
    targets = []
    scopes = []
    command_base = current
    pipeline_base = None
    i = 0
    while i < len(tokens):
        token = tokens[i]
        if token == "(":
            scopes.append((current, command_base, pipeline_base))
            command_base = current
            pipeline_base = None
            i += 1
            continue
        if token == ")":
            if not scopes:
                raise ValueError("unbalanced subshell")
            current, command_base, pipeline_base = scopes.pop()
            i += 1
            continue
        if token == "|":
            if pipeline_base is None:
                pipeline_base = command_base
            current = pipeline_base
            command_base = current
            i += 1
            continue
        if token in (";", "&&", "||", "&"):
            if pipeline_base is not None:
                current = pipeline_base
                pipeline_base = None
            elif token == "&":
                current = command_base
            elif token == "||" and current != command_base:
                # The fallback runs only when the preceding cd failed.
                current = None
            command_base = current
            i += 1
            continue
        if token == "cd":
            j = i + 1
            while j < len(tokens) and tokens[j] in ("-L", "-P", "--"):
                j += 1
            if j < len(tokens) and tokens[j] not in operators:
                # cd - depends on OLDPWD and may return to another worktree.
                current = None if tokens[j] == "-" else resolve(current, tokens[j])
                i = j + 1
                continue
            current = os.path.expanduser("~")
        if os.path.basename(token) in ("sh", "bash"):
            j = i + 1
            has_script = False
            while j < len(tokens) and tokens[j].startswith("-"):
                flag = tokens[j]
                if flag == "--":
                    j += 1
                    break
                if not flag.startswith("--") and "c" in flag[1:]:
                    has_script = True
                j += 1
            if has_script:
                if j >= len(tokens) or tokens[j] in operators:
                    raise ValueError("shell script is missing")
                nested = tokens[j]
                if nested.startswith("$") or "`" in nested:
                    raise ValueError("shell script is dynamic")
                targets.extend(inspect(nested, current, depth + 1))
                i = j + 1
                continue
        if token == "git" or (token.startswith("/") and os.path.basename(token) == "git"):
            target = current
            j = i + 1
            while j < len(tokens):
                option = tokens[j]
                if option == "-C" and j + 1 < len(tokens):
                    target = resolve(target, tokens[j + 1])
                    j += 2
                elif option.startswith("-C") and len(option) > 2:
                    target = resolve(target, option[2:])
                    j += 1
                elif option in ("-c", "--config-env") and j + 1 < len(tokens):
                    j += 2
                elif option in ("--no-pager", "--paginate", "--literal-pathspecs"):
                    j += 1
                else:
                    break
            if j < len(tokens) and tokens[j] == "commit":
                if target is None:
                    raise ValueError("commit target is dynamic")
                subject = ""
                k = j + 1
                while k < len(tokens) and tokens[k] not in operators:
                    option = tokens[k]
                    if option in ("-m", "--message") and k + 1 < len(tokens):
                        subject = tokens[k + 1].splitlines()[0].strip()
                        break
                    if option.startswith("--message="):
                        subject = option.split("=", 1)[1].splitlines()[0].strip()
                        break
                    if option.startswith("-m") and len(option) > 2:
                        subject = option[2:].splitlines()[0].strip()
                        break
                    if option in ("-F", "--file") and k + 1 < len(tokens):
                        subject = subject_from_file(target, tokens[k + 1])
                        break
                    if option.startswith("--file="):
                        subject = subject_from_file(target, option.split("=", 1)[1])
                        break
                    if option.startswith("-F") and len(option) > 2:
                        subject = subject_from_file(target, option[2:])
                        break
                    k += 1
                typed = re.match(r"^([a-z]+)(?:\(|:)", subject)
                targets.append((target, typed.group(1) if typed else ""))
            i = j + 1
            continue
        i += 1
    if scopes:
        raise ValueError("unbalanced subshell")
    return targets

try:
    for target, commit_type in inspect(command, os.path.abspath(cwd or sys.argv[1])):
        # A commit target can name a non-ASCII directory; write the bytes the
        # filesystem uses so the process locale cannot fail this inspection.
        sys.stdout.buffer.write(os.fsencode(target) + b"\t" + commit_type.encode("utf-8") + b"\n")
except ValueError:
    raise SystemExit(1)
' "$PWD") || fail_closed "Bash commit target could not be inspected."
  # Retain the old broad guard for nested shell strings such as
  # bash -c 'git commit ...', whose contents are one shell token here.
  if [[ -z "$COMMIT_TARGETS" ]] && echo "$BASH_CMD" | grep -qE '\bgit\s+commit\b'; then
    COMMIT_TARGETS=$(printf '%s' "$INPUT" | python3 -c '
import json, os, sys
data = json.loads(sys.stdin.buffer.read().decode("utf-8"))
cwd = data.get("cwd") if isinstance(data.get("cwd"), str) else None
sys.stdout.buffer.write(os.fsencode(os.path.abspath(cwd or sys.argv[1])) + b"\t\n")
' "$PWD") || fail_closed "Bash commit cwd could not be inspected."
  fi

    COMMIT_COUNT=$(printf '%s\n' "$COMMIT_TARGETS" | awk 'NF {n++} END {print n+0}')
    [[ "$COMMIT_COUNT" -eq 1 ]] || fail_closed "marked commit target could not be verified."
    while IFS=$'\t' read -r COMMIT_TARGET DIRECT_COMMIT_TYPE; do
      [[ -n "$COMMIT_TARGET" ]] || continue
      COMMIT_REPO=$(same_project_root_for_path "$COMMIT_TARGET/.") || \
        fail_closed "commit target is outside the installed project or cannot be verified."
      COMMIT_RIG_DIR=$(rig_dir_for_root "$COMMIT_REPO") || fail_closed "commit target .rigpath is invalid."
      COMMIT_OK="$COMMIT_RIG_DIR/memory/.rig-commit-ok"
      [[ -f "$COMMIT_OK" ]] || fail_closed "Commit blocked by The Rig. Approval is missing: $COMMIT_OK"

      HOOKS_PATH=$(git -C "$COMMIT_REPO" config --get core.hooksPath 2>/dev/null || true)
      if [[ -z "$HOOKS_PATH" ]]; then
        HOOK_PATH=$(git -C "$COMMIT_REPO" rev-parse --git-path hooks/commit-msg 2>/dev/null) || \
          fail_closed "cannot resolve the target commit-msg hook."
      else
        HOOK_PATH="$HOOKS_PATH/commit-msg"
      fi
      if [[ "$HOOK_PATH" != /* ]]; then HOOK_PATH="$COMMIT_REPO/$HOOK_PATH"; fi
      if [[ -x "$HOOK_PATH" && -f "$HOOK_PATH" ]]; then
        # Run the capability argument in an isolated temporary cwd. A Git
        # commit supplies a prepared message file, never this argument. A
        # customized wrapper may still write to its cwd before delegating.
        PROBE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rig-policy-probe.XXXXXX") || \
          fail_closed "cannot create a temporary directory for the commit hook probe."
        HOOK_CAPABILITY=$(cd "$PROBE_DIR" && "$HOOK_PATH" --rig-policy-probe 2>/dev/null)
        PROBE_STATUS=$?
        rm -rf -- "$PROBE_DIR" || fail_closed "cannot clean up the commit hook probe."
        [[ "$PROBE_STATUS" -eq 0 ]] || \
          fail_closed "The target commit-msg hook does not support guarded commits: $HOOK_PATH"
        [[ "$HOOK_CAPABILITY" == rig-commit-policy-v1 ]] || \
          fail_closed "The target commit-msg hook does not support guarded commits: $HOOK_PATH"
        # commit-msg claims approval, but a customized hook directory may have
        # no Rig post-commit logger. PostToolUse will dedupe by final SHA when
        # post-commit did log it.
        record_commit_fallback_pending "$COMMIT_REPO"
        continue
      fi

      # Supported --skip-git-hooks installs have no runtime guard. Preserve
      # the old visible-command gate, including its one-attempt claim. Opaque
      # scripts remain outside what PreToolUse can establish.
      COMMIT_OK_AGE=$(commit_ok_age_seconds "$COMMIT_OK") || {
        rm -f "$COMMIT_OK"
        fail_closed "commit authorization timestamp could not be verified; approval was cleared."
      }
      COMMIT_OK_TTL_SECONDS="${RIG_COMMIT_OK_TTL_SECONDS:-900}"
      if [[ "$COMMIT_OK_AGE" == -* ]]; then
        rm -f "$COMMIT_OK"
        fail_closed "commit authorization is stale; request fresh approval."
      fi
      case "$COMMIT_OK_TTL_SECONDS:$COMMIT_OK_AGE" in
        *[!0-9:]*|:*)
          rm -f "$COMMIT_OK"
          fail_closed "commit authorization expiry setting is invalid; approval was cleared."
          ;;
      esac
      if [[ "$COMMIT_OK_AGE" -gt "$COMMIT_OK_TTL_SECONDS" ]]; then
        rm -f "$COMMIT_OK"
        fail_closed "commit authorization is stale; request fresh approval."
      fi

      CURRENT_BRANCH=$(git -C "$COMMIT_REPO" branch --show-current 2>/dev/null) || \
        fail_closed "commit branch could not be verified."
      # Protect main, master, and every base-branch: value CLAUDE.md
      # configures; a configured `develop` base is a base branch.
      CONFIGURED_BASES=$(sed -n 's/^base-branch:[[:space:]]*\([^[:space:]#][^[:space:]#]*\).*/\1/p' "$COMMIT_REPO/CLAUDE.md" 2>/dev/null |
        sed -e 's/^"\(..*\)"$/\1/' -e "s/^'\(..*\)'\$/\1/" || true)
      if [[ "$CURRENT_BRANCH" == main || "$CURRENT_BRANCH" == master ]] ||
         { [[ -n "$CURRENT_BRANCH" ]] && printf '%s\n' "$CONFIGURED_BASES" | grep -Fxq -- "$CURRENT_BRANCH"; }; then
        HOUSEKEEPING=$(sed -n 's/^housekeeping:[[:space:]]*\([^[:space:]#]*\).*/\1/p' "$COMMIT_REPO/CLAUDE.md" 2>/dev/null | head -1)
        [[ "$HOUSEKEEPING" == direct-push ]] || \
          fail_closed "Commit to '$CURRENT_BRANCH' blocked by The Rig; create a feature branch."
        [[ "$DIRECT_COMMIT_TYPE" == chore || "$DIRECT_COMMIT_TYPE" == docs ]] || \
          fail_closed "Direct-to-$CURRENT_BRANCH commit blocked; only chore/docs subjects are allowed."
      fi

      COMMIT_CLAIM="$COMMIT_OK.claimed-$$-$RANDOM"
      mv "$COMMIT_OK" "$COMMIT_CLAIM" 2>/dev/null || \
        fail_closed "commit authorization was already claimed; request fresh approval."
      rm -f "$COMMIT_CLAIM" || fail_closed "claimed commit authorization could not be removed."
      record_commit_fallback_pending "$COMMIT_REPO"
      echo "WARNING: No active Rig commit-msg hook; PreToolUse used the visible-command fallback." >&2
    done <<< "$COMMIT_TARGETS"
  fi
fi

# ── Block writes to protected paths ──────────────────────────────────────────
if [[ "$TOOL" == "Write" || "$TOOL" == "Edit" || "$TOOL" == "MultiEdit" || "$TOOL" == "NotebookEdit" ]]; then

  # PATH_ARG and PATH_CANONICAL were extracted and resolved in the single pass.
  [[ -n "${PATH_ARG:-}" ]] || fail_closed "write tool input has no file path."
  [[ -n "${PATH_CANONICAL:-}" ]] || fail_closed "write path could not be resolved."

  # ── Claude-managed worktree write policy ──────────────────────────────────
  # Keep writes in the session's own isolated checkout. A session rooted in a
  # different checkout must not silently edit that worktree's files.
  REDIRECT_ORIGINAL=""
  if [[ "$PATH_CANONICAL" == *"/.claude/worktrees/"* ]]; then
    TARGET_REPO=$(same_project_root_for_path "$PATH_CANONICAL") || \
      fail_closed "managed worktree path could not be associated with this project."
    WORKTREE_WRITE_MODE=$(python3 "$REPO/bin/rig-config" get "$REPO/CLAUDE.md" \
      worktree-writes --default in-place --choices in-place,primary) || \
      fail_closed "worktree-writes must be 'in-place' or 'primary' in CLAUDE.md."
    if [[ "$WORKTREE_WRITE_MODE" == primary ]]; then
      REDIRECT_ORIGINAL="$PATH_ARG"
      PATH_ARG=$(printf '%s' "$PATH_CANONICAL" | python3 -c '
import re, sys
path = sys.stdin.buffer.read().decode("utf-8")
match = re.match(r"^(.*)/\.claude/worktrees/[^/]+(/.*|$)", path)
if not match: raise SystemExit(1)
sys.stdout.buffer.write((match.group(1) + (match.group(2) or "/")).encode("utf-8"))
') || fail_closed "worktree write destination could not be resolved."
    else
      SESSION_REPO=$(same_project_root_for_path "$EVENT_CWD") || SESSION_REPO=""
      [[ "$SESSION_REPO" == "$TARGET_REPO" ]] || \
        fail_closed "write targets another Claude worktree; switch to that worktree or set worktree-writes: primary for the legacy redirect."
    fi
  fi
  [[ "$PATH_ARG" == "$PATH_CANONICAL" ]] || \
    PATH_CANONICAL=$(python3 -c 'import os,sys; sys.stdout.buffer.write(os.fsencode(os.path.realpath(sys.argv[1])))' "$PATH_ARG") || fail_closed "write path could not be resolved."
  TARGET_REPO=$(same_project_root_for_path "$PATH_ARG") || TARGET_REPO="$REPO"
  # The installed project root already resolved RIG_DIR through the same
  # helper, so a write inside this project reuses it instead of re-resolving.
  if [[ "$TARGET_REPO" == "$REPO" ]]; then
    TARGET_RIG_DIR="$RIG_DIR"
  else
    TARGET_RIG_DIR=$(rig_dir_for_root "$TARGET_REPO") || fail_closed "write target .rigpath is invalid."
  fi
  if [[ "$TARGET_REPO" != "$REPO" && ! -e "$TARGET_REPO/.rigpath" &&
        ! -L "$TARGET_REPO/.rigpath" && ! -d "$TARGET_RIG_DIR" ]]; then
    TARGET_RIG_DIR="$RIG_DIR"
  fi

  # ── THE RIG'S OWN GOVERNANCE FILES (self-protection) ─────────────────────
  # The agent must not rewrite the rules it is supposed to follow.
  # These paths are protected unconditionally — even after a /rig-propose approval.
  #
  # APPROVED CHANGE FLOW:
  #   1. If contributor commands are installed, use rig-propose to prepare a
  #      proposal and show the exact before/after diff; otherwise ask a
  #      maintainer to review the requested change.
  #   2. Review and approve the proposal in chat.
  #   3. A human applies the approved change; this block keeps the agent from
  #      editing its own governance files.
  #
  # This is intentional. The governance system protects itself even during
  # approved changes — the human is always the one who applies them.
  #
  # Uses absolute paths so the block works whether .rig/ is inside the repo
  # or at an external location (see .rigpath / install.sh --rig-dir).
  RIG_PROTECTED=()
  # Security-critical agent-config paths stay protected even when a customized
  # or older policy file omits them. The file that grants the agent power is
  # the last thing a guard should depend on being listed. These mirror the
  # shipped protected-paths.txt; the policy file remains the place for the
  # full list, and a missing policy still fails closed below.
  PROTECTED_ROOTS=("$REPO")
  [[ "$TARGET_REPO" == "$REPO" ]] || PROTECTED_ROOTS+=("$TARGET_REPO")
  for protected_root in "${PROTECTED_ROOTS[@]}"; do
    add_critical_protected "$protected_root"
  done
  add_rig_critical_protected "$RIG_DIR"
  [[ "$TARGET_RIG_DIR" == "$RIG_DIR" ]] || add_rig_critical_protected "$TARGET_RIG_DIR"
  load_protected_path_policy() {
    local policy="$1" policy_repo="$2" policy_rig_dir="$3" mirror_repo="$4" mirror_rig_dir="$5" protected
    local before="${#RIG_PROTECTED[@]}"
    if [[ ! -f "$policy" || ! -r "$policy" ]]; then
      echo "Blocked: The Rig protected-path policy is missing or unreadable:" >&2
      echo "  $policy" >&2
      echo "Restore it with The Rig installer before attempting writes." >&2
      exit 2
    fi

    while IFS= read -r protected || [[ -n "$protected" ]]; do
      # A CRLF checkout leaves \r on the last entry; it is not part of the path.
      protected="${protected%$'\r'}"
      # Allow comments and whitespace-only lines, but keep path fragments literal.
      [[ "$protected" =~ ^[[:space:]]*$ || "$protected" =~ ^[[:space:]]*# ]] && continue
      case "$protected" in
        '[RIG_DIR]/'*)
          RIG_PROTECTED+=("$policy_rig_dir/${protected#\[RIG_DIR\]/}")
          [[ "$mirror_rig_dir" == "$policy_rig_dir" ]] || RIG_PROTECTED+=("$mirror_rig_dir/${protected#\[RIG_DIR\]/}")
          ;;
        '[REPO]/'*)
          RIG_PROTECTED+=("$policy_repo/${protected#\[REPO\]/}")
          [[ "$mirror_repo" == "$policy_repo" ]] || RIG_PROTECTED+=("$mirror_repo/${protected#\[REPO\]/}")
          ;;
        *)
          echo "Blocked: The Rig protected-path policy is malformed:" >&2
          echo "  $policy" >&2
          echo "Every path must begin with [RIG_DIR]/ or [REPO]/." >&2
          exit 2
          ;;
      esac
    done < "$policy"

    if [[ "${#RIG_PROTECTED[@]}" -eq "$before" ]]; then
      echo "Blocked: The Rig protected-path policy contains no paths:" >&2
      echo "  $policy" >&2
      exit 2
    fi
  }

  # The installed hook keeps its policy across linked worktrees. The target
  # worktree may have a different policy; read it as well when its Rig
  # directory differs. Shared external .rigpath locations use one policy.
  load_protected_path_policy "$RIG_DIR/rules/protected-paths.txt" "$REPO" "$RIG_DIR" "$TARGET_REPO" "$TARGET_RIG_DIR"
  if [[ "$TARGET_RIG_DIR" != "$RIG_DIR" ]]; then
    load_protected_path_policy "$TARGET_RIG_DIR/rules/protected-paths.txt" "$TARGET_REPO" "$TARGET_RIG_DIR" "$TARGET_REPO" "$TARGET_RIG_DIR"
  fi

  # Files that Rig hooks source are always protected. Upgrades skip a
  # customized policy file, so an older policy may not list these entries.
  RIG_PROTECTED+=("$RIG_DIR/contextual-tips.sh")
  [[ "$TARGET_RIG_DIR" == "$RIG_DIR" ]] || RIG_PROTECTED+=("$TARGET_RIG_DIR/contextual-tips.sh")

  protected_match=""
  for protected in "${RIG_PROTECTED[@]}"; do
    if [[ "$PATH_ARG" == *"$protected"* ]]; then
      protected_match="$protected"
      break
    fi
  done
  if [[ -z "$protected_match" ]]; then
    protected_match=$(protected_identity_match "$PATH_ARG" "${RIG_PROTECTED[@]}") || fail_closed "protected path could not be resolved."
  fi
  if [[ -n "$protected_match" ]]; then
    echo "Blocked: '$PATH_ARG' is a The Rig governance file." >&2
    echo "The agent must not modify its own rules directly." >&2
    propose_invocation=""
    if [[ "${RIG_AGENT:-claude}" == "claude" && -f "$REPO/.claude/commands/rig-propose.md" ]]; then
      propose_invocation='Use /rig-propose'
    fi
    if [[ -n "$propose_invocation" ]]; then
      echo "$propose_invocation to stage a change for human review; a human must apply it." >&2
    else
      echo "Ask a project maintainer to review and apply the governance change." >&2
    fi
    exit 2
  fi

  # ── PROJECT-SPECIFIC PROTECTED PATHS ─────────────────────────────────────
  # Add paths that should never be written by the agent in this project.
  # Substring matching — any file path containing the string will be blocked.
  # Examples:
  #   ".env.production"   — production environment file
  #   "migrations/"       — database migrations (run manually, not by agent)
  #   "data/approved/"    — curated data files managed by humans
  BLOCKED_PATHS=(
    ".env.production"
    # "migrations/"
    # "data/approved/"
  )

  for blocked in "${BLOCKED_PATHS[@]}"; do
    if [[ "$PATH_ARG" == *"$blocked"* || "$PATH_CANONICAL" == *"$blocked"* ]]; then
      echo "Blocked: '$PATH_ARG' matches protected path '$blocked'" >&2
      echo "This path is off-limits. Edit it manually if a change is truly needed." >&2
      exit 2
    fi
  done

  if [[ -n "$REDIRECT_ORIGINAL" ]]; then
    REDIRECTED_INPUT=$(printf '%s' "$INPUT" | python3 -c '
import json,sys
data=json.loads(sys.stdin.buffer.read().decode("utf-8"))
tool_input=data.get("tool_input",data)
path_key="file_path" if "file_path" in tool_input else "notebook_path"
tool_input[path_key]=sys.argv[1]
if "tool_input" in data:
    out={"hookSpecificOutput":{"hookEventName":"PreToolUse","updatedInput":tool_input}}
else:
    out={"updatedToolInput":tool_input}
sys.stdout.buffer.write((json.dumps(out) + "\n").encode("utf-8"))
' "$PATH_ARG") || fail_closed "worktree write could not be redirected."
    printf '%s\n' "$REDIRECTED_INPUT"
    echo "Redirected write from worktree path to main repo: $PATH_ARG" >&2
  fi
fi

exit 0

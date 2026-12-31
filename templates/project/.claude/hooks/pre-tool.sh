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
  "bin/rig"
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
    */*|*.*|*'$'*|*'~'*|*pre-commit*|*commit-msg*|*rigpath*|*'git '*checkout*|*'git '*switch*|*'git '*reset*|*'git '*clean*) ;;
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
  # Indirection classes: ANSI-C quoting, globs, brace expansion, and an
  # interpreter running a script file can name a protected path without the
  # literal text doing so. A leading "dot space" is the source builtin. The
  # governance directories themselves are ancestors of protected entries, so
  # `mv .claude`, `rm -r .rig`, and `find .github -delete` are inspected even
  # though the directory name is not a policy entry. bin/rig can write
  # governance files itself (doctor fix), so its subcommands are inspected
  # even when no protected path appears as an argument. This runs before the
  # policy read so a missing policy never widens the guard.
  case "$HINT_CMD" in
    *'$'*|*'?'*|*'['*|*'*'*|*'{'*|*'.claude'*|*'.codex'*|*'.cursor'*|*'.opencode'*|*'.github'*|*'.rig'*|*'.git'*|*'bin/rig'*|*'rig-config'*|*'rig-path.py'*|*'rig-tracker-config.py'*|*'git '*'.'*|*'git '*rm*|*'git '*checkout*|*'git '*restore*|*'git '*switch*|*'git '*reset*|*'git '*clean*|*'chmod '*|*'rsync '*|*'cp '*)
      return 0 ;;
    *'bash '*|*'sh '*|*'zsh '*|*'python3 '*|*'python '*|*'node '*|*'source '*|*'. '*)
      return 0 ;;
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

commit_approval_path() {
  local repo="$1" approval
  approval=$(git -C "$repo" rev-parse --git-path rig-commit-ok 2>/dev/null) || return 1
  case "$approval" in
    /*) ;;
    *) approval="$repo/$approval" ;;
  esac
  printf '%s\n' "$approval"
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
import os, re, sys
command = sys.stdin.buffer.read().decode("utf-8")
SQ = chr(39)
DQ = chr(34)

def heredoc_spans(line):
    spans = []
    index = 0
    quote = None
    while index < len(line):
        char = line[index]
        if quote is not None:
            if char == "\\" and quote == DQ and index + 1 < len(line):
                index += 2
                continue
            if char == quote:
                quote = None
            index += 1
            continue
        if char in (SQ, DQ):
            quote = char
            index += 1
            continue
        if char == "#" and (index == 0 or line[index - 1] in " \t;|&()<>"):
            break
        if line.startswith("$((", index):
            end = line.find("))", index + 3)
            index = (end + 2) if end >= 0 else (index + 3)
            continue
        if line.startswith("$[", index):
            end = line.find("]", index + 2)
            index = (end + 1) if end >= 0 else (index + 2)
            continue
        if line.startswith("((", index):
            end = line.find("))", index + 2)
            index = (end + 2) if end >= 0 else (index + 2)
            continue
        if line.startswith("let", index) and (index == 0 or line[index - 1] in " \t;|&()\x60") and (
                index + 3 == len(line) or line[index + 3] in " \t"):
            index += 3
            while index < len(line):
                if line.startswith("&&", index) or line.startswith("||", index) or line[index] == ";":
                    break
                index += 1
            continue
        if line.startswith("<<<", index):
            index += 3
            continue
        if line.startswith("<<", index):
            cursor = index + 2
            strip_tabs = False
            if cursor < len(line) and line[cursor] == "-":
                strip_tabs = True
                cursor += 1
            while cursor < len(line) and line[cursor] in " \t":
                cursor += 1
            quoted = False
            if cursor < len(line) and line[cursor] in (SQ, DQ):
                mark = line[cursor]
                end = line.find(mark, cursor + 1)
                if end < 0:
                    break
                delimiter = line[cursor + 1:end]
                quoted = True
                cursor = end + 1
            else:
                match = re.match(r"\\?([A-Za-z_][A-Za-z0-9_]*)", line[cursor:])
                if not match:
                    index += 2
                    continue
                delimiter = match.group(1)
                if line[cursor:cursor + 1] == "\\":
                    quoted = True
                cursor += len(match.group(0))
            if delimiter:
                spans.append((index, cursor, delimiter, quoted, strip_tabs))
            index = cursor
            continue
        index += 1
    return spans

def strip_heredocs(text):
    lines = text.splitlines()
    clean = []
    docs = []
    index = 0
    while index < len(lines):
        line = lines[index]
        spans = heredoc_spans(line)
        if not spans:
            clean.append(line)
            index += 1
            continue
        rebuilt = line
        for start, end, _, _, _ in reversed(spans):
            rebuilt = rebuilt[:start] + rebuilt[end:]
        clean.append(rebuilt)
        index += 1
        for _, _, delimiter, quoted, strip_tabs in spans:
            body = []
            while index < len(lines):
                content = lines[index].lstrip("\t") if strip_tabs else lines[index]
                if content == delimiter:
                    index += 1
                    break
                body.append(lines[index])
                index += 1
            docs.append({"body": "\n".join(body), "consumer": line, "quoted": quoted})
    return "\n".join(clean), docs

def strip_comments(text):
    out = []
    for line in text.splitlines():
        quote = None
        cut = len(line)
        index = 0
        while index < len(line):
            char = line[index]
            if quote is not None:
                if char == "\\" and quote == DQ and index + 1 < len(line):
                    index += 2
                    continue
                if char == quote:
                    quote = None
                index += 1
                continue
            if char in (SQ, DQ):
                quote = char
            elif char == "#" and (index == 0 or line[index - 1] in " \t;|&()<>"):
                cut = index
                break
            index += 1
        out.append(line[:cut])
    return "\n".join(out)

def read_balanced(text, start):
    depth = 0
    index = start
    while index < len(text):
        char = text[index]
        if char == "\\":
            index += 2
            continue
        if char == SQ:
            end = text.find(SQ, index + 1)
            if end < 0:
                raise ValueError("unterminated quote")
            index = end + 1
            continue
        if char == DQ:
            index += 1
            while index < len(text) and text[index] != DQ:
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

def strip_substitutions(text, depth=0, unquoted_heredoc=False):
    if depth > 8:
        raise ValueError("nested substitution limit")
    out = []
    inner = []
    index = 0
    in_double = False
    while index < len(text):
        char = text[index]
        if char == "\\":
            out.append(text[index:index + 2])
            index += 2
            continue
        if not unquoted_heredoc and char == DQ:
            in_double = not in_double
            out.append(char)
            index += 1
            continue
        if not unquoted_heredoc and char == SQ and not in_double:
            end = text.find(SQ, index + 1)
            if end < 0:
                raise ValueError("unterminated quote")
            out.append(text[index:end + 1])
            index = end + 1
            continue
        if text.startswith("$((", index):
            end = text.find("))", index + 3)
            if end < 0:
                raise ValueError("unbalanced arithmetic")
            out.append("RIGARITH")
            index = end + 2
            continue
        if text.startswith("$(", index):
            end = read_balanced(text, index + 1)
            inner.append(text[index + 2:end])
            out.append("RIGSUB%d" % (len(inner) - 1))
            index = end + 1
            continue
        if char == "`":
            end = text.find("`", index + 1)
            if end < 0:
                raise ValueError("unterminated backtick")
            inner.append(text[index + 1:end])
            out.append("RIGSUB%d" % (len(inner) - 1))
            index = end + 1
            continue
        out.append(char)
        index += 1
    return "".join(out), inner

def shell_tokens(text):
    tokens = []
    index = 0
    length = len(text)
    while index < length:
        char = text[index]
        if char in " \t\r":
            index += 1
            continue
        if char == "\n":
            tokens.append(("\n", True))
            index += 1
            continue
        pair = text[index:index + 2]
        if pair in ("&&", "||", ">>", "<<", ">|", "&>", ">&", "<>"):
            tokens.append((pair, True))
            index += 2
            continue
        if char in ";|&()<>":
            tokens.append((char, True))
            index += 1
            continue
        value = []
        while index < length:
            char = text[index]
            if char in " \t\r\n;|&()<>":
                break
            if char == "\\":
                index += 1
                if index < length:
                    if text[index] == "\n":
                        index += 1
                        continue
                    value.append(text[index])
                    index += 1
                continue
            if char == SQ:
                index += 1
                while index < length and text[index] != SQ:
                    value.append(text[index])
                    index += 1
                if index < length:
                    index += 1
                continue
            if char == DQ:
                index += 1
                while index < length and text[index] != DQ:
                    if text[index] == "\\" and index + 1 < length:
                        value.append(text[index + 1])
                        index += 2
                        continue
                    value.append(text[index])
                    index += 1
                if index < length:
                    index += 1
                continue
            value.append(char)
            index += 1
        tokens.append(("".join(value), False))
    return tokens

RESERVED = set(("if", "then", "elif", "else", "while", "until", "do", "in",
                "fi", "done", "esac", "{", "}", "!", "time", "coproc", "select"))
SHELL_WORDS = set(("bash", "sh", "zsh", "dash", "ksh"))
WRAPPERS = set(("env", "sudo", "doas", "nice", "nohup", "exec", "timeout", "command"))
ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
WRAPPER_VALUE_OPTIONS = {
    "env": set(("-u", "-C", "-S", "--unset", "--chdir", "--split-string")),
    "sudo": set(("-u", "-g", "-p", "-C", "-D", "-h", "-r", "-t", "-T", "-U",
                 "--user", "--group", "--prompt", "--close-from", "--chdir",
                 "--host", "--role", "--type", "--command-timeout", "--other-user")),
    "doas": set(("-u", "-C")),
    "timeout": set(("-s", "-k", "--signal", "--kill-after")),
    "nice": set(("-n", "--adjustment")),
    "exec": set(("-a",)),
    "nohup": set(),
    "command": set(),
}

def commit_in_simple(words):
    while words and words[0] in RESERVED:
        words = words[1:]
    if not words:
        return None
    index = 0
    guarded = False
    while index < len(words):
        word = words[index]
        if ASSIGNMENT.match(word):
            guarded = word == "RIG_COMMIT_POLICY=guarded"
            index += 1
            continue
        if word in WRAPPERS:
            if word == "command" and index + 1 < len(words) and words[index + 1] in ("-v", "-V"):
                return None
            index += 1
            value_options = WRAPPER_VALUE_OPTIONS[word]
            while index < len(words):
                value = words[index]
                if ASSIGNMENT.match(value) and word in ("env", "sudo", "doas"):
                    guarded = value == "RIG_COMMIT_POLICY=guarded"
                    index += 1
                    continue
                if value == "--":
                    index += 1
                    break
                if word == "env" and value.startswith("-") and not value.startswith("--") and len(value) > 1:
                    cursor = 1
                    while cursor < len(value) and value[cursor] in "i0v":
                        cursor += 1
                    if cursor < len(value) and value[cursor] in ("u", "C"):
                        if cursor + 1 < len(value):
                            index += 1
                        else:
                            index += 2
                        continue
                    if cursor < len(value) and value[cursor] == "S":
                        attached = value[cursor + 1:]
                        if attached:
                            split_value = attached
                            next_index = index + 1
                        else:
                            split_value = words[index + 1] if index + 1 < len(words) else ""
                            next_index = index + 2
                        remainder = " ".join(words[next_index:])
                        combined = (split_value + " " + remainder).strip() if remainder else split_value
                        return ("nested", combined, guarded, 0)
                    if cursor < len(value):
                        index += 1
                        continue
                if word == "env" and (value == "--split-string" or value.startswith("--split-string=")):
                    if value == "--split-string":
                        split_value = words[index + 1] if index + 1 < len(words) else ""
                        next_index = index + 2
                    else:
                        split_value = value.split("=", 1)[1]
                        next_index = index + 1
                    remainder = " ".join(words[next_index:])
                    combined = (split_value + " " + remainder).strip() if remainder else split_value
                    return ("nested", combined, guarded, 0)
                if value in value_options:
                    index += 2
                    continue
                if value.startswith("-") and len(value) > 1:
                    index += 1
                    continue
                break
            if word == "timeout" and index < len(words):
                index += 1
            continue
        break
    if index >= len(words):
        return None
    name = words[index]
    base = os.path.basename(name)
    if name == "eval":
        return ("nested", " ".join(words[index + 1:]), False, 0)
    if base in SHELL_WORDS:
        cursor = index + 1
        while cursor < len(words) and words[cursor].startswith("-"):
            flag = words[cursor]
            if flag == "--":
                cursor += 1
                break
            if not flag.startswith("--") and "c" in flag[1:]:
                if cursor + 1 < len(words):
                    return ("nested", words[cursor + 1], False, 0)
                return None
            cursor += 1
        return None
    if name != "git" and base != "git":
        return None
    cursor = index + 1
    while cursor < len(words):
        option = words[cursor]
        if option in ("-C", "-c", "--config-env"):
            cursor += 2
            continue
        if option.startswith("-C") and len(option) > 2:
            cursor += 1
            continue
        if option.startswith("-c") and len(option) > 2:
            cursor += 1
            continue
        if option.startswith("--config-env=") or option in (
                "--no-pager", "--paginate", "--literal-pathspecs",
                "--no-replace-objects", "-P"):
            cursor += 1
            continue
        if option.startswith("--"):
            cursor += 1
            continue
        break
    if cursor < len(words) and words[cursor] == "commit":
        return ("commit", guarded, 0, 0)
    return None

def analyze_script_text(text, depth=0):
    if depth > 8 or len(text) > 1024000:
        return []
    try:
        clean, docs = strip_heredocs(text)
        clean = strip_comments(clean)
        placeholder, substitutions = strip_substitutions(clean)
        tokens = shell_tokens(placeholder)
    except ValueError:
        matches = list(re.finditer(r"(?<![A-Za-z0-9_.-])git(?:\s+(?:-C(?:\s+(?:\"[^\"]*\"|\S+)|\S+)|-c\s+\S+|--[A-Za-z0-9-]+))*\s+commit\b", clean if "clean" in locals() else text))
        return [("commit", bool(re.search(r"RIG_COMMIT_POLICY=guarded[ \t]+$", text[:m.start()])), 0, 0) for m in matches]
    findings = []
    for inner in substitutions:
        findings.extend(analyze_script_text(inner, depth + 1))
    statement = []
    for value, is_op in tokens:
        if is_op:
            if statement:
                findings.extend(analyze_simple(statement, depth))
                statement = []
            continue
        statement.append(value)
    if statement:
        findings.extend(analyze_simple(statement, depth))
    for doc in docs:
        if re.search(r"(?<![A-Za-z0-9_.-])(?:bash|sh|zsh|dash|ksh|eval)(?=\s|[;<|&()]|$)", doc["consumer"]):
            findings.extend(analyze_script_text(doc["body"], depth + 1))
        elif not doc["quoted"]:
            try:
                _, doc_subs = strip_substitutions(doc["body"], unquoted_heredoc=True)
            except ValueError:
                doc_subs = []
            for inner in doc_subs:
                findings.extend(analyze_script_text(inner, depth + 1))
    return findings

def analyze_simple(words, depth):
    kind = commit_in_simple(words)
    if kind is None:
        return []
    if kind[0] == "nested":
        nested = kind[1]
        if kind[2]:
            nested = "RIG_COMMIT_POLICY=guarded " + nested
        return analyze_script_text(nested, depth + 1)
    return [(kind[0], kind[1], 0, 0)]

findings = analyze_script_text(command)
if not findings:
    print(0)
elif len(findings) != 1:
    print(2)
else:
    print(1 if findings[0][1] else 2)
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
  # Bash 3.2 pattern substitution is quadratic on large heredoc commands
  # (20 KB took >10 s), so large commands strip quotes and backslashes in one
  # tr pass. Small commands keep the spawn-free path.
  if [[ "${#HINT_CMD}" -gt 4096 ]]; then
    HINT_CMD=$(printf '%s' "$HINT_CMD" | tr -d '\047\042\134')
  else
    HINT_CMD="${HINT_CMD//\'/}"
    HINT_CMD="${HINT_CMD//\"/}"
    HINT_CMD="${HINT_CMD//\\/}"
  fi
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
import fnmatch, glob, hashlib, os, re, shlex, stat, subprocess, sys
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
# A Bash command that names a protected path is allowed only when it is
# provably read-only, or when every write it makes resolves outside the
# protected set. The analyzer below is shared, call for call, with
# templates/project/.opencode/rig-guard/core.mjs; tests/fixtures/security runs
# one verdict table against both surfaces.
#
# Scope: the guard constrains the statements that can reach a protected path.
# A statement that names none is outside this guard, so a shell program
# that reads config in one statement and runs tests in another still passes.
# That is what keeps the shipped command and process fences usable.
#
# Detection is structural, not a substring over raw text: ANSI-C quoting is
# decoded, globs are expanded or matched against the protected names, a script
# named on the command line is read and analyzed, and every path word is
# resolved against a tracked working directory.
UNIQUE_PROTECTED_BASENAMES = (
    ".mcp.json", "CLAUDE.md", "AGENTS.md", "GEMINI.md", "opencode.json",
    "opencode.jsonc", "protected-paths.txt", "contextual-tips.sh",
    "pre-tool.sh", "pre-commit", "commit-msg", ".rigpath", ".gitleaks.toml",
    "rig-guard.ts", "rig-session.ts", "rig-lifecycle.ts", "rig-observer.ts",
)
# Reserved words are structure, not commands. Their bodies are still walked,
# so a write in any branch is caught.
STRUCTURE_WORDS = set((
    "if", "then", "elif", "else", "fi", "while", "until", "do", "done",
    "esac", "}", "{", "!", "function", "time", "coproc", "select",
))
# Prefixes that run another program. None is transparent for this purpose:
# env can set GIT_PAGER, xargs runs a command per line, sudo changes the user
# a write would run as, and command/nohup/... only obscure the real command.
WRAPPER_COMMANDS = set((
    "sudo", "doas", "env", "timeout", "xargs", "nice", "exec", "command",
    "nohup", "stdbuf", "setsid", "busybox", "ionice", "chroot", "eval",
))
# Commands that only read. Each is used by the shipped commands to inspect a
# governance file; the per-command checks below resolve its write modes.
READ_ONLY_COMMANDS = set((
    "cat", "head", "tail", "less", "grep", "rg", "sed", "awk", "shasum",
    "sha256sum", "stat", "ls", "find", "tr", "diff", "cmp", "wc", "sort",
    "cut", "echo", "printf", "pwd",
))
# Commands whose job is to write. Only their write targets are checked, so a
# copy out of a protected file stays a read.
WRITE_COMMANDS = set((
    "tee", "cp", "mv", "rm", "rmdir", "ln", "install", "truncate", "dd",
    "shred", "unlink", "touch", "mkdir", "chmod", "chown", "chgrp", "rsync",
    "scp", "setfacl", "chattr",
))
GIT_READ_SUBCOMMANDS = set((
    "diff", "status", "log", "show", "add", "ls-files", "rev-parse",
    "rev-list", "check-ignore", "symbolic-ref", "merge-base", "describe",
    "cat-file", "grep", "blame", "fetch",
))
GIT_WRITE_SUBCOMMANDS = set((
    "checkout", "restore", "rm", "mv", "apply", "clean", "reset", "switch",
    "rebase", "merge", "commit", "stash", "push", "gc", "prune",
))
GIT_RESET_UNSAFE_FLAGS = set(("--hard", "--merge", "--keep"))
GIT_RESET_SAFE_FLAGS = set(("--soft", "--mixed", "-q", "--quiet",
                            "--no-refresh", "--refresh", "-N",
                            "--intent-to-add"))
GIT_RESET_SAFE_SHORT = set("qN")
FIND_WRITE_ACTIONS = ("-delete", "-exec", "-execdir", "-ok", "-okdir",
                      "-fprint", "-fprint0", "-fprintf", "-fls")
# Named shell helpers the shipped fences call with a protected path in an
# argument. Each is a read-only survey/diff helper defined in the shipped
# command docs; shadowing one is equivalent to shadowing cat and is documented
# as a residual text-guard limit.
RIG_READ_HELPERS = set(("_diff_tpl",))
RIG_SESSION_READ = set(("list", "current", "resolve", "index", "doctor",
                        "legacy"))
DOCTOR_FIX_CHECKS = set(("worktree_bootstrap", "codex_skill_parity"))
SHELL_INTERPRETERS = set(("bash", "sh", "zsh", "dash", "ksh"))
PY_WRITE_CALL = re.compile(
    r"(?:\bwrite_text\s*\(|\bwrite_bytes\s*\(|\bunlink\s*\(|\brmtree\s*\("
    r"|\brename\s*\(|\breplace\s*\(|\bremove\s*\(|\brmdir\s*\("
    r"|\bmkdir\s*\(|\bmakedirs\s*\(|\bchmod\s*\(|\bchown\s*\("
    r"|\bsystem\s*\(|\bpopen\s*\(|\bos\.exec|\bexec\s*\(|\beval\s*\()")
PY_SHELL_RUN = re.compile(r"(?:\bsubprocess\b|\bPopen\b|\bos\.system\b|\bos\.popen\b)")
PY_SHELL_WRITER = re.compile(
    r"(?:\btee\b|\bcp\b|\bmv\b|\brm\b|\bsed\b|\bsort\b|\bchmod\b|\bchown\b"
    r"|\btouch\b|\btruncate\b|\bdd\b|\bshred\b|\binstall\b|\bln\b"
    r"|shell\s*=\s*True)")
PY_OPEN_WRITE = re.compile(
    r"\bopen\s*\((?:[^()\n]|\n){0,300}?,\s*[\"\x27][^\"\x27]*[wax+][^\"\x27]*[\"\x27]")
JS_WRITE_CALL = re.compile(
    r"(?:writeFileSync|writeFile\s*\(|appendFileSync|appendFile\s*\("
    r"|createWriteStream|rmSync|unlinkSync|renameSync|mkdirSync"
    r"|execSync|spawnSync|\bexec\s*\(|\bspawn\s*\()")
TEMP_SENTINEL = "/tmp/__rig_temp__"
UNKNOWN_SENTINEL = "/__rig_unknown__"


def quoted_stripped(text):
    # Quotes and backslashes are removed so a quote-spliced name such as
    # cat .mcp.json (written with quotes inside the name) still matches.
    text = re.sub(r"[\x27\"\\]", "", text)
    text = re.sub(r"\s+", " ", text)
    return re.sub(r"/+", "/", text).casefold()


def protected_forms(repo_value, rig_dir_value, protected_paths_value):
    forms = []
    for raw in protected_paths_value:
        clean = os.path.normpath(raw)
        # .git is listed for the destructive rm check; it is not agent
        # config, and matching it would over-block ordinary .gitignore reads.
        if clean == os.path.join(repo_value, ".git"):
            continue
        forms.append((clean, raw))
        # A repo-relative form and the $REPO spelling cover the way shipped
        # commands name an in-repo governance file.
        try:
            relative = os.path.relpath(clean, repo_value)
        except ValueError:
            relative = ""
        if relative and relative != ".." and not relative.startswith(".." + os.sep):
            forms.append((relative, raw))
            forms.append(("$REPO/" + relative, raw))
            forms.append(("${REPO}/" + relative, raw))
        # A Rig directory outside the repo is named through $RIG_DIR. Its bare
        # relative tail (processes, rules) is not a protected path on its own.
        try:
            rig_relative = os.path.relpath(clean, rig_dir_value)
        except ValueError:
            rig_relative = ""
        if rig_relative and rig_relative != ".." and not rig_relative.startswith(".." + os.sep):
            forms.append(("$RIG_DIR/" + rig_relative, raw))
            forms.append(("${RIG_DIR}/" + rig_relative, raw))
        base_name = os.path.basename(clean)
        if base_name in UNIQUE_PROTECTED_BASENAMES:
            forms.append((base_name, raw))
    return forms


def protected_form_in_text(form, text):
    if not form:
        return False
    if form.endswith("/"):
        return form in text
    boundary = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-"
    start = 0
    while True:
        index = text.find(form, start)
        if index < 0:
            return False
        before = text[index - 1] if index > 0 else ""
        after_index = index + len(form)
        after = text[after_index] if after_index < len(text) else ""
        if (not before or before not in boundary) and (not after or after not in boundary):
            return True
        start = index + 1


def protected_reference(command, forms):
    stripped = quoted_stripped(command)
    for form, raw in forms:
        if protected_form_in_text(normalize_word(form), stripped):
            return form, raw
    return None



class Refusal(Exception):
    pass


REFUSAL_CATEGORY = ""


def refusal_category(reason):
    if reason.startswith("unsupported interpreter option "):
        return "unsupported-interpreter-option"
    if reason.startswith("git reset "):
        return "unsafe-git-reset"
    return "protected-path"


def ansi_c_decode(text):
    # $"\x2e"mcp.json is .mcp.json after the shell expands it. Decode ANSI-C
    # quoting before any matching so the name is visible to the guard. Only
    # an unquoted ANSI-C dollar quote is decoded: inside quotes it is literal.
    out = []
    index = 0
    quote = None
    while index < len(text):
        char = text[index]
        if quote is not None:
            out.append(char)
            if char == "\\" and quote == "\"" and index + 1 < len(text):
                out.append(text[index + 1])
                index += 2
                continue
            if char == quote:
                quote = None
            index += 1
            continue
        if char in ("\x27", "\""):
            quote = char
            out.append(char)
            index += 1
            continue
        if text.startswith("$\x27", index):
            body = []
            cursor = index + 2
            closed = False
            while cursor < len(text):
                char = text[cursor]
                if char == "\\" and cursor + 1 < len(text):
                    body.append(text[cursor:cursor + 2])
                    cursor += 2
                    continue
                if char == "\x27":
                    cursor += 1
                    closed = True
                    break
                body.append(char)
                cursor += 1
            if not closed:
                out.append(text[index:])
                break
            out.append(decode_c_escapes("".join(body)))
            index = cursor
            continue
        out.append(char)
        index += 1
    return "".join(out)


def decode_c_escapes(body):
    mapping = {"n": "\n", "t": "\t", "r": "\r", "a": "\a", "b": "\b",
               "f": "\f", "v": "\v", "\\": "\\", "\x27": "\x27",
               "\"": "\"", "e": "\x1b", "E": "\x1b"}
    out = []
    index = 0
    while index < len(body):
        char = body[index]
        if char != "\\" or index + 1 >= len(body):
            out.append(char)
            index += 1
            continue
        nxt = body[index + 1]
        if nxt == "x":
            digits = body[index + 2:index + 4]
            try:
                out.append(chr(int(digits, 16)))
                index += 2 + len(digits)
            except ValueError:
                out.append(nxt)
                index += 2
            continue
        if nxt in ("u", "U"):
            width = 6 if nxt == "u" else 10
            digits = body[index + 2:index + width]
            try:
                out.append(chr(int(digits, 16)))
                index += 2 + len(digits)
            except ValueError:
                out.append(nxt)
                index += 2
            continue
        if nxt in "01234567":
            digits = ""
            cursor = index + 1
            while cursor < len(body) and len(digits) < 3 and body[cursor] in "01234567":
                digits += body[cursor]
                cursor += 1
            try:
                out.append(chr(int(digits, 8)))
            except ValueError:
                out.append(nxt)
            index = cursor
            continue
        out.append(mapping.get(nxt, nxt))
        index += 2
    return "".join(out)


def heredoc_spans(line):
    # Only an unquoted << starts a heredoc. A << inside a quoted string is
    # data; treating it as a heredoc would swallow the rest of the command and
    # hide a later write.
    spans = []
    index = 0
    quote = None
    while index < len(line):
        char = line[index]
        if quote is not None:
            if char == "\\" and quote == "\"" and index + 1 < len(line):
                index += 2
                continue
            if char == quote:
                quote = None
            index += 1
            continue
        if char in ("\x27", "\""):
            quote = char
            index += 1
            continue
        if line.startswith("<<<", index):
            index += 3
            continue
        if line.startswith("<<", index):
            cursor = index + 2
            strip_tabs = False
            if cursor < len(line) and line[cursor] == "-":
                strip_tabs = True
                cursor += 1
            while cursor < len(line) and line[cursor] in " \t":
                cursor += 1
            quoted = False
            if cursor < len(line) and line[cursor] in ("\x27", "\""):
                mark = line[cursor]
                end = line.find(mark, cursor + 1)
                if end < 0:
                    break
                delimiter = line[cursor + 1:end]
                quoted = True
                cursor = end + 1
            else:
                match = re.match(r"\\?([A-Za-z_][A-Za-z0-9_]*)", line[cursor:])
                if not match:
                    index += 2
                    continue
                delimiter = match.group(1)
                if line[cursor:cursor + 1] == "\\":
                    quoted = True
                cursor += len(match.group(0))
            if delimiter:
                spans.append((index, cursor, delimiter, quoted, strip_tabs))
            index = cursor
            continue
        index += 1
    return spans


def strip_heredocs(text):
    # Remove heredoc bodies before shell parsing. Each body is returned with
    # the command line that consumes it so the interpreter can analyze it.
    lines = text.splitlines()
    clean = []
    docs = []
    index = 0
    while index < len(lines):
        line = lines[index]
        spans = heredoc_spans(line)
        if not spans:
            clean.append(line)
            index += 1
            continue
        rebuilt = line
        for start, end, _, _, _ in reversed(spans):
            rebuilt = rebuilt[:start] + rebuilt[end:]
        clean.append(rebuilt)
        index += 1
        for _, _, delimiter, quoted, strip_tabs in spans:
            body = []
            while index < len(lines):
                content = lines[index].lstrip("\t") if strip_tabs else lines[index]
                if content == delimiter:
                    index += 1
                    break
                body.append(lines[index])
                index += 1
            docs.append({"body": "\n".join(body), "consumer": line,
                         "quoted": quoted})
    return "\n".join(clean), docs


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


def strip_substitutions(text, depth=0, unquoted_heredoc=False):
    # Command substitutions execute, so their bodies are inspected as commands
    # and replaced with a placeholder the outer command does not parse.
    if depth > 8:
        raise ValueError("nested substitution limit")
    out = []
    inner = []
    index = 0
    in_double = False
    while index < len(text):
        char = text[index]
        if char == "\\":
            out.append(text[index:index + 2])
            index += 2
            continue
        if not unquoted_heredoc and char == "\"":
            in_double = not in_double
            out.append(char)
            index += 1
            continue
        if not unquoted_heredoc and char == "\x27" and not in_double:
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
            out.append("RIGARITH")
            index = end + 2
            continue
        if text.startswith("$(", index):
            end = read_balanced(text, index + 1)
            inner.append(text[index + 2:end])
            out.append("RIGSUB%d" % (len(inner) - 1))
            index = end + 1
            continue
        if char == "`":
            end = text.find("`", index + 1)
            if end < 0:
                raise ValueError("unterminated backtick")
            inner.append(text[index + 1:end])
            out.append("RIGSUB%d" % (len(inner) - 1))
            index = end + 1
            continue
        out.append(char)
        index += 1
    return "".join(out), inner


def split_brace_parts(body):
    parts = []
    current = []
    depth = 0
    index = 0
    while index < len(body):
        char = body[index]
        if char == "\\" and index + 1 < len(body):
            current.append(body[index:index + 2])
            index += 2
            continue
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
        elif char == "," and depth == 0:
            parts.append("".join(current))
            current = []
            index += 1
            continue
        current.append(char)
        index += 1
    parts.append("".join(current))
    return parts


def brace_alternatives(value, depth=0):
    # Shell brace expansion: {a,b} becomes two words. A text matcher must see
    # both, or {.mcp,}.json hides .mcp.json from the guard. ${...} is parameter
    # expansion, not a brace list.
    if depth > 4 or len(value) > 4096:
        return [value]
    index = 0
    while index < len(value):
        char = value[index]
        if char == "$" and index + 1 < len(value) and value[index + 1] == "{":
            end = value.find("}", index + 2)
            if end < 0:
                return [value]
            index = end + 1
            continue
        if char == "{":
            level = 0
            cursor = index
            while cursor < len(value):
                current = value[cursor]
                if current == "\\":
                    cursor += 2
                    continue
                if current == "{":
                    level += 1
                elif current == "}":
                    level -= 1
                    if level == 0:
                        break
                cursor += 1
            if cursor >= len(value):
                return [value]
            parts = split_brace_parts(value[index + 1:cursor])
            if len(parts) < 2:
                index = cursor + 1
                continue
            prefix = value[:index]
            suffix = value[cursor + 1:]
            results = []
            for part in parts:
                results.extend(brace_alternatives(prefix + part + suffix, depth + 1))
                if len(results) > 64:
                    return [value]
            return results
        index += 1
    return [value]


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
        if char == "#" and (index == 0 or text[index - 1] in " \t\r\n;|&()<>"):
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
                    if text[index] == "\n":
                        index += 1
                        continue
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
        word = "".join(value)
        if not quoted and "{" in word:
            alternatives = brace_alternatives(word)
            if len(alternatives) > 64:
                alternatives = [word]
            for alternative in alternatives:
                tokens.append((alternative, alternative, False, False))
        else:
            tokens.append((word, text[start:index], quoted, False))
    return tokens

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

def strip_comments(text):
    # Remove shell comments before substitution parsing: an apostrophe in a
    # comment must not look like an unterminated quote. A # starts a comment
    # only at a word boundary, so a#b and "#" stay literal.
    out = []
    for line in text.splitlines():
        quote = None
        cut = len(line)
        index = 0
        while index < len(line):
            char = line[index]
            if quote is not None:
                if char == "\\" and quote == "\"" and index + 1 < len(line):
                    index += 2
                    continue
                if char == quote:
                    quote = None
                index += 1
                continue
            if char in ("\x27", "\""):
                quote = char
            elif char == "#" and (index == 0 or line[index - 1] in " \t;|&()<>"):
                cut = index
                break
            index += 1
        out.append(line[:cut])
    return "\n".join(out)


def split_assign(word):
    if "=" not in word:
        return None
    name, value = word.split("=", 1)
    if re.match(r"^[A-Za-z_][A-Za-z0-9_]*\+?$", name):
        return name.rstrip("+"), value
    return None


def infer_substitution(inner, env, cwd):
    # A few path-producing substitutions are deterministic enough to resolve.
    normalized = re.sub(r"\s+", " ", inner.strip())
    if re.match(r"^git\s+(-C\s+\S+\s+)?rev-parse\s+--show-toplevel$", normalized):
        return repo
    if re.match(r"^git\s+(-C\s+\S+\s+)?rev-parse\s+--git-path\s+\S+$", normalized):
        target = normalized.split()[-1]
        return os.path.join(repo, ".git", target)
    if normalized in ("pwd", "pwd -P"):
        return cwd
    if re.match(r"^mktemp(\s|$)", normalized):
        return TEMP_SENTINEL
    if re.search(r"rig-path\.py", normalized):
        return rig_dir
    if re.match(r"^cat\s+\S*rigpath\S*$", normalized):
        return rig_dir
    return None


def expand_word(word, env, ctx):
    # Resolve simple variable references. Anything unresolvable becomes a
    # sentinel path outside every protected root, with a flag so a write
    # target can be refused.
    unknown = False
    if "RIGSUB" in word:
        match = re.fullmatch(r"RIGSUB(\d+)", word)
        if match:
            number = int(match.group(1))
            substitutions = ctx.get("substitutions") or []
            if number < len(substitutions):
                inferred = infer_substitution(substitutions[number], env, ctx["cwd"])
                if inferred is not None:
                    return inferred, False
        return UNKNOWN_SENTINEL, True
    value = word
    result = []
    index = 0
    while index < len(value):
        char = value[index]
        if char != "$":
            result.append(char)
            index += 1
            continue
        if value.startswith("${", index):
            end = value.find("}", index + 2)
            if end < 0:
                unknown = True
                result.append(UNKNOWN_SENTINEL)
                break
            body = value[index + 2:end]
            index = end + 1
        else:
            match = re.match(r"\$([A-Za-z_][A-Za-z0-9_]*)", value[index:])
            if not match:
                result.append(char)
                index += 1
                continue
            body = match.group(1)
            index += len(match.group(0))
        name = body
        default = None
        alt = None
        strip_op = None
        for operator in (":-", ":+", "%", "#"):
            position = body.find(operator)
            if position > 0:
                name = body[:position]
                rest = body[position + len(operator):]
                if operator == ":-":
                    default = rest
                elif operator == ":+":
                    alt = rest
                else:
                    strip_op = operator
                break
        if name.endswith("[@]") or name.endswith("[*]"):
            name = name[:-3]
        if alt is not None:
            result.append(alt)
            continue
        current = env.get(name)
        if current is None and name in ("HOME", "PWD", "TMPDIR"):
            current = {"HOME": os.path.expanduser("~"), "PWD": ctx["cwd"],
                       "TMPDIR": "/tmp"}.get(name)
        if current is None:
            if default is not None:
                current = default
            else:
                unknown = True
                result.append(UNKNOWN_SENTINEL)
                continue
        if strip_op == "%":
            current = current.rstrip("\r")
        result.append(current)
    return "".join(result), unknown


def normalize_word(value):
    text = re.sub(r"/+", "/", value)
    return text.casefold()


def pattern_hits_protected(pattern, forms):
    pattern = normalize_word(pattern)
    for form, raw in forms:
        form = normalize_word(form)
        if not form:
            continue
        if fnmatch.fnmatchcase(form, pattern) or fnmatch.fnmatchcase(
                pattern, "*" + form + "*"):
            return form, raw
    for base in UNIQUE_PROTECTED_BASENAMES:
        if fnmatch.fnmatchcase(base.casefold(), pattern) or fnmatch.fnmatchcase(
                base.casefold(), pattern.lstrip("./")):
            return base, base
    return None


def word_is_exact_protected(value, ctx, forms):
    # Used for the quote-splice evasion check: a token that *is* a protected
    # path assembled from quotes, not interpreter code that merely mentions
    # one. The value must equal a form or a unique basename.
    normalized = quoted_stripped(value).rstrip("/")
    if not normalized:
        return False
    for form, _ in forms:
        form_normalized = normalize_word(form).rstrip("/")
        if form_normalized and (normalized == form_normalized or
                                normalized == form_normalized.lstrip("./")):
            return True
    base = os.path.basename(normalized)
    if base in [name.casefold() for name in UNIQUE_PROTECTED_BASENAMES]:
        return True
    resolved = resolve_word(value, ctx)
    return bool(resolved and protected_match(resolved))


def word_is_protected(value, ctx, forms):
    if not value or value.startswith(UNKNOWN_SENTINEL):
        return None
    normalized = quoted_stripped(value)
    for form, raw in forms:
        form_normalized = normalize_word(form)
        if protected_form_in_text(form_normalized, normalized):
            return form, raw
    base = os.path.basename(normalized.rstrip("/"))
    if base in [name.casefold() for name in UNIQUE_PROTECTED_BASENAMES]:
        return base, base
    if any(char in value for char in "*?[") and " " not in value and len(value) <= 256:
        hit = pattern_hits_protected(value, forms)
        if hit:
            return hit
        try:
            matches = glob.glob(os.path.join(ctx["cwd"] or ".", value))
        except (OSError, re.error):
            matches = []
        for match in matches:
            entry = protected_match(match)
            if entry:
                return entry, entry
    resolved = resolve_word(value, ctx)
    if resolved is None:
        return None
    entry = protected_match(resolved)
    if entry and os.path.normpath(entry) != os.path.join(repo, ".git"):
        return entry, entry
    return None


def resolve_word(value, ctx):
    if not value or value.startswith(UNKNOWN_SENTINEL):
        return None
    expanded = value.replace("${REPO}", repo).replace("$REPO", repo)
    expanded = expanded.replace("${RIG_DIR}", rig_dir).replace("$RIG_DIR", rig_dir)
    expanded = expanded.replace("${PWD}", ctx["cwd"] or repo).replace("$PWD", ctx["cwd"] or repo)
    expanded = expanded.replace("${HOME}", os.path.expanduser("~")).replace("$HOME", os.path.expanduser("~"))
    expanded = os.path.expanduser(expanded)
    if "$" in expanded or "`" in expanded:
        return None
    if not os.path.isabs(expanded):
        if ctx["cwd"] is None:
            return None
        expanded = os.path.join(ctx["cwd"], expanded)
    return os.path.realpath(expanded)


def check_write_path(value, ctx, forms, label, ancestors=False):
    if value in ("/dev/null", "/dev/stdout", "/dev/stderr", "-"):
        return
    if re.match(r"^&?[0-9]+$", value):
        return
    if value.startswith(UNKNOWN_SENTINEL):
        raise Refusal(label + " to an unresolved target")
    hit = word_is_protected(value, ctx, forms)
    if hit:
        raise Refusal(label + " into protected path " + str(hit[0]))
    resolved = resolve_word(value, ctx)
    if resolved is None:
        if "$" in value:
            raise Refusal(label + " to an unresolved target")
        return
    if ancestors:
        # Removing, moving, or rewriting a directory that contains a protected
        # path is a protected write even though the directory itself is not a
        # policy entry (.claude, .rig, .github, the repo root).
        entry = protected_match(resolved, include_ancestors=True)
        if entry:
            raise Refusal(label + " of protected ancestor " + str(entry))


def word_is_ancestor_protected(value, ctx):
    resolved = resolve_word(value, ctx)
    if resolved is None:
        return None
    return protected_match(resolved, include_ancestors=True) or None


def words(args):
    return [token[0] for token in args if not token[3]]


def check_reader(name, args, ctx, forms, scope):
    values = words(args)
    if name in ("cat", "head", "tail", "less", "shasum", "sha256sum", "stat",
                "ls", "tr", "cmp", "wc", "cut", "echo", "printf", "grep",
                "pwd"):
        return
    if name == "rg":
        for value in values:
            if value in ("--pre", "--pre-glob") or value.startswith("--pre="):
                raise Refusal("ripgrep preprocessor")
        return
    if name == "sort":
        index = 0
        while index < len(values):
            value = values[index]
            if value in ("-o", "--output"):
                if index + 1 < len(values):
                    check_write_path(values[index + 1], ctx, forms, "sort output")
                else:
                    raise Refusal("sort output without a target")
            elif value.startswith("--output="):
                check_write_path(value.split("=", 1)[1], ctx, forms, "sort output")
            elif value.startswith("-o") and len(value) > 2 and not value.startswith("--"):
                check_write_path(value[2:], ctx, forms, "sort output")
            elif value == "--compress-program" or value.startswith("--compress-program="):
                raise Refusal("sort compress program")
            index += 1
        return
    if name == "diff":
        for value in values:
            if value in ("-o", "--output") or value.startswith("--output="):
                raise Refusal("diff output file")
            if value.startswith("-o") and len(value) > 2 and not value.startswith("--"):
                raise Refusal("diff output file")
        return
    if name == "find":
        write_action = any(value.startswith(FIND_WRITE_ACTIONS) for value in values)
        if write_action:
            roots = []
            for value in values:
                if value.startswith(("-", "(", "!", ")")):
                    break
                roots.append(value)
            for root in roots:
                check_write_path(root, ctx, forms, "find write action", ancestors=True)
            if scope:
                raise Refusal("find write action")
        return
    if name == "sed":
        check_sed(values, ctx, forms)
        return
    if name == "awk":
        check_awk(values, ctx, forms)
        return
    raise Refusal("command is not read-only")


def sed_programs(values):
    programs = []
    index = 0
    explicit = False
    while index < len(values):
        value = values[index]
        if value in ("-e", "--expression"):
            if index + 1 < len(values):
                programs.append(values[index + 1])
            explicit = True
            index += 2
            continue
        if value.startswith("--expression="):
            programs.append(value.split("=", 1)[1])
            explicit = True
            index += 1
            continue
        if value.startswith("-e") and len(value) > 2:
            programs.append(value[2:])
            explicit = True
            index += 1
            continue
        if value in ("-f", "--file") or value.startswith("--file=") or (
                value.startswith("-f") and len(value) > 2 and not value.startswith("--")):
            raise Refusal("sed script file")
        if value.startswith("-"):
            index += 1
            continue
        if not explicit:
            programs.append(value)
            explicit = True
        index += 1
    return programs


def sed_write_targets(program):
    # A sed program is a small language: a substitution can carry a w flag and
    # a standalone w/W writes a file, e executes a command. Parse command
    # positions so a w inside a pattern or replacement is not a false positive.
    targets = []
    index = 0
    length = len(program)
    at_command = True
    while index < length:
        char = program[index]
        if char in "\n;{}":
            at_command = True
            index += 1
            continue
        if char in " \t":
            index += 1
            continue
        if at_command:
            if char in ("w", "W"):
                rest = program[index + 1:].lstrip()
                name = re.split(r"[\s;}]", rest, 1)[0]
                if name:
                    targets.append(name)
                return targets
            if char == "e":
                return ["__execute__"]
            if char in ("s", "S", "y", "Y"):
                delim = program[index + 1] if index + 1 < length else ""
                if not delim:
                    return targets
                cursor = index + 2
                fields = 0
                while cursor < length and fields < 2:
                    if program[cursor] == "\\":
                        cursor += 2
                        continue
                    if program[cursor] == delim:
                        fields += 1
                    cursor += 1
                while cursor < length and program[cursor] not in ";}\n":
                    if program[cursor] in ("w", "W", "e"):
                        return ["__execute__"]
                    cursor += 1
                index = cursor
                at_command = False
                continue
            at_command = False
        index += 1
    return targets


def check_sed(values, ctx, forms):
    in_place = False
    for value in values:
        if value == "--in-place" or value.startswith("--in-place=") or re.match(
                r"^-[^-]*i", value):
            in_place = True
    for program in sed_programs(values):
        targets = sed_write_targets(program)
        if "__execute__" in targets:
            raise Refusal("sed write or execute command")
        for target in targets:
            check_write_path(target, ctx, forms, "sed write")
    if in_place:
        for value in values:
            if value.startswith("-"):
                continue
            check_write_path(value, ctx, forms, "sed in-place edit")


def check_awk(values, ctx, forms):
    program = None
    for value in values:
        if value in ("-f", "--file") or value.startswith("--file=") or (
                value.startswith("-f") and len(value) > 2 and not value.startswith("--")):
            raise Refusal("awk script file")
        if value in ("-i", "--include", "-E") or value.startswith("--include="):
            raise Refusal("awk include file")
        if value.startswith("-"):
            continue
        if program is None:
            program = value
    if program and re.search(r"(?:\bsystem\s*\(|\bgetline\b|\bprint[f]?\b[^\n;]*[>|]|\|)", program):
        raise Refusal("awk program can write")


def git_config_executes_external():
    # diff.external and diff.<driver>.command run a program chosen by repo or
    # global git config, so a plain git diff cannot be proven read-only.
    for query in (("--get", "diff.external"),
                  ("--get-regexp", r"^diff\..*\.command$"),
                  ("--get-regexp", r"^diff\..*\.textconv$")):
        try:
            result = subprocess.run(["git", "-C", repo, "config"] + list(query),
                                    capture_output=True, text=True, timeout=5)
        except (OSError, subprocess.SubprocessError):
            return True
        if result.returncode == 0 and result.stdout.strip():
            return True
    return False


def git_ref_preserves_protected(ref):
    # A branch switch is safe only when Git would not change a protected tree
    # entry. Use a Git tree diff; no shell or external diff driver runs.
    if not ref or ref.startswith("-") or "$" in ref or chr(96) in ref:
        return False
    try:
        target = subprocess.run(
            ["git", "-C", repo, "rev-parse", "--verify", "--quiet", ref + "^{commit}"],
            capture_output=True, text=True, timeout=5, check=True).stdout.strip()
        changed = subprocess.run(
            ["git", "-C", repo, "diff", "--name-only", "-z", "--no-renames",
             "--no-ext-diff", "--no-textconv", "HEAD", target],
            capture_output=True, timeout=5, check=True).stdout
    except (OSError, subprocess.SubprocessError):
        return False
    for relative in changed.split(b"\0"):
        if relative and protected_match(os.path.join(repo, os.fsdecode(relative))):
            return False
    return True


def check_git_reset(rest):
    # --soft moves only HEAD and --mixed updates only the index; neither
    # changes a working-tree file, so a protected path cannot be replaced.
    # Refuse the working-tree-changing modes and any unrecognized option.
    options_done = False
    for value in rest:
        if not options_done and value == "--":
            options_done = True
            continue
        if options_done:
            continue
        if value in GIT_RESET_UNSAFE_FLAGS:
            raise Refusal(
                "git reset " + value + " can replace protected files; use "
                "git reset --soft <commit> or git reset --mixed <commit> to "
                "move history without changing working-tree files")
        if value.startswith("--"):
            if value not in GIT_RESET_SAFE_FLAGS:
                raise Refusal(
                    "git reset option " + value + " is not a proven safe "
                    "reset mode; use git reset --soft <commit> or "
                    "git reset --mixed <commit>")
        elif value.startswith("-") and len(value) > 1:
            if not all(char in GIT_RESET_SAFE_SHORT for char in value[1:]):
                raise Refusal(
                    "git reset option " + value + " is not a proven safe "
                    "reset mode; use git reset --soft <commit> or "
                    "git reset --mixed <commit>")


def check_git(values, ctx, forms):
    index = 0
    subcommand_index = None
    while index < len(values):
        value = values[index]
        if value == "-C":
            index += 2
            continue
        if value.startswith("-C") and len(value) > 2:
            index += 1
            continue
        if value in ("-c", "--config-env") or value.startswith("--config-env=") or (
                value.startswith("-c") and len(value) > 2):
            raise Refusal("git config override")
        if value in ("--git-dir", "--work-tree", "--namespace", "--exec-path",
                     "--super-prefix") or value.startswith((
                         "--git-dir=", "--work-tree=", "--namespace=",
                         "--exec-path=", "--super-prefix=")):
            raise Refusal("git repository override")
        if value in ("--no-pager", "--paginate", "--literal-pathspecs",
                     "--no-replace-objects", "-P"):
            index += 1
            continue
        subcommand_index = index
        break
    if subcommand_index is None:
        raise Refusal("git without a subcommand")
    subcommand = values[subcommand_index]
    rest = values[subcommand_index + 1:]
    if subcommand == "clean":
        options = rest[:rest.index("--")] if "--" in rest else rest
        if options and any(value == "--dry-run" or
                        (value.startswith("-") and not value.startswith("--") and
                         "n" in value[1:]) for value in options):
            return ""
        raise Refusal("git clean can remove protected files")
    if subcommand == "reset":
        check_git_reset(rest)
        return ""
    if subcommand in ("checkout", "switch"):
        branch_flag = "-b" if subcommand == "checkout" else "-c"
        if len(rest) == 2 and rest[0] == branch_flag:
            return ""
        if len(rest) == 1 and git_ref_preserves_protected(rest[0]):
            return ""
        raise Refusal("git " + subcommand + " can replace protected files")
    if subcommand in GIT_WRITE_SUBCOMMANDS:
        raise Refusal("git write subcommand " + subcommand)
    if subcommand not in GIT_READ_SUBCOMMANDS:
        raise Refusal("git subcommand " + subcommand)
    if subcommand == "diff":
        if any(value in ("--ext-diff", "--textconv") or value.startswith(
                ("--ext-diff=", "--textconv=")) for value in rest):
            raise Refusal("git external diff")
        if "--no-ext-diff" not in rest and "--no-textconv" not in rest:
            if git_config_executes_external():
                raise Refusal("git diff with a config-defined external command")
    for value in rest:
        if value in ("-o", "--output") or value.startswith("--output="):
            raise Refusal("git output file")
    return ""


def check_rig_cli(values):
    if not values:
        raise Refusal("bin/rig without a subcommand")
    if values[0] in ("--version", "--help", "-h", "version", "help"):
        return
    if values[0] == "doctor":
        if len(values) > 1 and values[1] == "fix":
            raise Refusal("bin/rig doctor fix writes protected files")
        return
    if values[0] == "base-remote":
        return
    if values[0] == "config" and len(values) > 1 and values[1] in ("get", "list", "show"):
        return
    if values[0] == "task" and len(values) > 1 and values[1] == "inventory":
        return
    if values[0] == "session" and len(values) > 1 and values[1] in RIG_SESSION_READ:
        return
    raise Refusal("bin/rig subcommand " + values[0])


def doctor_fix_allowlisted(name, args, ctx):
    values = words(args)
    if len(values) < 2 or values[0] != "doctor" or values[1] != "fix":
        return False
    check_name = None
    confirm_seen = False
    json_seen = False
    index = 2
    while index < len(values):
        value = values[index]
        if value == "--check":
            if check_name is not None or index + 1 >= len(values):
                return False
            check_name = values[index + 1]
            if check_name not in DOCTOR_FIX_CHECKS:
                return False
            index += 2
            continue
        if value == "--confirm":
            if confirm_seen:
                return False
            confirm_seen = True
        elif value == "--json":
            if json_seen:
                return False
            json_seen = True
        else:
            return False
        index += 1
    if check_name is None:
        return False
    lexical = os.path.expanduser(name)
    if not os.path.isabs(lexical):
        if ctx["cwd"] is None:
            return False
        lexical = os.path.join(ctx["cwd"], lexical)
    lexical = os.path.normpath(lexical)
    trusted = os.path.join(repo, "bin", "rig")
    manifest = os.path.join(rig_dir, "memory", ".rig-manifest")
    try:
        info = os.lstat(lexical)
        if not stat.S_ISREG(info.st_mode):
            return False
        if os.path.realpath(lexical) != os.path.realpath(trusted):
            return False
        trusted_info = os.lstat(trusted)
        if not stat.S_ISREG(trusted_info.st_mode):
            return False
        with open(trusted, "rb") as handle:
            content = handle.read()
        expected = None
        with open(manifest, encoding="utf-8", errors="replace") as handle:
            for line in handle:
                fields = line.rstrip("\n").split(None, 1)
                if len(fields) == 2 and fields[1] == "bin/rig":
                    expected = fields[0].lower()
                    break
    except OSError:
        return False
    if expected is None or not re.fullmatch(r"[0-9a-f]{64}", expected):
        return False
    return hashlib.sha256(content).hexdigest() == expected


def check_rig_config(values):
    if values and values[0] in ("get", "list", "show"):
        return
    raise Refusal("rig-config write subcommand")


def script_language(consumer):
    lowered = consumer.casefold()
    if re.search(r"(?<![a-z0-9_.-])(?:python3?|python)(?![a-z0-9_.-])", lowered):
        return "python"
    if re.search(r"(?<![a-z0-9_.-])node(?![a-z0-9_.-])", lowered):
        return "javascript"
    if re.search(r"(?<![a-z0-9_.-])(?:bash|sh|zsh|dash|ksh)(?![a-z0-9_.-])", lowered):
        return "shell"
    return ""


def statement_groups(code):
    return code.splitlines()


def code_writes_protected(code, language, forms):
    stripped_code = quoted_stripped(code)
    references = []
    for form, raw in forms:
        if protected_form_in_text(normalize_word(form), stripped_code):
            references.append((form, raw))
    if not references:
        return ""
    lines = code.splitlines()
    tainted = set()
    for line in lines:
        match = re.match(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.+)$", line)
        if match and any(protected_form_in_text(normalize_word(form), quoted_stripped(match.group(2)))
                         for form, _ in references):
            tainted.add(match.group(1))
    for index, line in enumerate(lines):
        window = "\n".join(lines[max(0, index - 2):index + 3])
        normalized = quoted_stripped(window)
        referenced = any(protected_form_in_text(normalize_word(form), normalized)
                         for form, _ in references)
        used_tainted = any(re.search(r"\b" + re.escape(name) + r"\b", window)
                           for name in tainted)
        if not (referenced or used_tainted):
            continue
        if language == "python":
            if PY_OPEN_WRITE.search(window) or PY_WRITE_CALL.search(window):
                return "inline code writes a protected path"
            if PY_SHELL_RUN.search(window) and PY_SHELL_WRITER.search(window):
                return "inline code runs a writer on a protected path"
        elif language == "javascript" and JS_WRITE_CALL.search(window):
            return "inline code writes a protected path"
    return ""


def analyze_code(text, language, depth, forms):
    if depth > 6:
        return "nested code limit"
    if len(text) > 512000:
        return "inline code too large to inspect"
    return code_writes_protected(text, language, forms)


def read_script(path):
    try:
        if os.path.getsize(path) > 512000:
            return None
        with open(path, encoding="utf-8", errors="replace") as handle:
            return handle.read(512000)
    except OSError:
        return None


def analyze_heredoc(doc, depth, env, ctx, forms):
    body = doc["body"]
    language = script_language(doc["consumer"])
    if language == "shell":
        return analyze_script(body, depth + 1, env, ctx, forms)
    if language in ("python", "javascript"):
        return analyze_code(body, language, depth + 1, forms)
    if not doc["quoted"]:
        try:
            _, subs = strip_substitutions(body, unquoted_heredoc=True)
        except ValueError:
            return ""
        for sub in subs:
            reason = analyze_script(sub, depth + 1, env, ctx, forms)
            if reason:
                return reason
    return ""


def unresolved_installer_word(word):
    cleaned = word.strip("\x27\"")
    for name in ("INSTALLER_SRC", "RIG_INSTALLER_SRC"):
        if cleaned in ("$" + name + "/install.sh", "${" + name + "}/install.sh"):
            return True
    return False


def trusted_installer_script(word, env, ctx):
    expanded, unknown = expand_word(word, env, ctx)
    if unknown or "$" in expanded or "`" in expanded:
        return False
    value = os.path.expanduser(expanded)
    if not os.path.isabs(value):
        if ctx["cwd"] is None:
            return False
        value = os.path.join(ctx["cwd"], value)
    lexical = os.path.normpath(value)
    try:
        info = os.lstat(lexical)
        if not stat.S_ISREG(info.st_mode):
            return False
        real = os.path.realpath(lexical)
        root = os.path.dirname(real)
        if os.path.basename(real) != "install.sh":
            return False
        if not os.path.isdir(os.path.join(root, "templates", "project")):
            return False
        version_info = os.lstat(os.path.join(root, "VERSION"))
        if not stat.S_ISREG(version_info.st_mode):
            return False
        with open(real, encoding="utf-8", errors="replace") as handle:
            header = handle.read(4096)
    except OSError:
        return False
    return "The Rig installer" in header


def check_interpreter(name, args, ctx, env, depth, forms):
    values = words(args)
    if values and values[0] == "-":
        return ""
    index = 0
    while index < len(values) and values[index].startswith("-"):
        value = values[index]
        if value == "--":
            index += 1
            break
        if name.startswith("python") and value == "-c":
            return analyze_code(values[index + 1] if index + 1 < len(values) else "",
                                "python", depth + 1, forms)
        if name.startswith("python") and value == "-m":
            return "python module execution"
        if name.startswith("python") and value in ("-B", "-u", "-E", "-s", "-S", "-q", "-I"):
            index += 1
            continue
        if value == "-":
            return ""
        if name.startswith("python") and value in ("-W", "-X"):
            index += 2
            continue
        if name == "node" and value in ("-e", "--eval", "-p", "--print"):
            return analyze_code(values[index + 1] if index + 1 < len(values) else "",
                                "javascript", depth + 1, forms)
        if name in SHELL_INTERPRETERS and value == "-c":
            return analyze_script(values[index + 1] if index + 1 < len(values) else "",
                                  depth + 1, env, ctx, forms)
        return "unsupported interpreter option " + value
    if index >= len(values):
        return "interpreter without a script"
    script = values[index]
    if script == "-":
        return ""
    if name in SHELL_INTERPRETERS:
        _, unknown = expand_word(script, env, ctx)
        if unknown:
            if unresolved_installer_word(script):
                return ""
        elif trusted_installer_script(script, env, ctx):
            return ""
    resolved = resolve_word(script, ctx)
    if resolved is None:
        return "unresolved script path"
    content = read_script(resolved)
    if content is None:
        return "script could not be read"
    if name.startswith("python"):
        return analyze_code(content, "python", depth + 1, forms)
    if name == "node":
        return analyze_code(content, "javascript", depth + 1, forms)
    return analyze_script(content, depth + 1, env, ctx, forms)


def check_helper_mode(values):
    if not values:
        return
    if values[0] in ("--list", "list", "--help", "-h"):
        return
    if values[0] == "--show" and len(values) == 2:
        return
    raise Refusal("helper write mode " + values[0])


def check_bash_helper(name, args, ctx, env, depth, forms):
    values = words(args)
    if not values:
        raise Refusal("shell without a script")
    if values[0] == "-c":
        return analyze_script(values[1] if len(values) > 1 else "", depth + 1, env, ctx, forms)
    resolved = resolve_word(values[0], ctx)
    helper = os.path.realpath(os.path.join(rig_dir, "contextual-tips.sh"))
    if resolved == helper:
        check_helper_mode(values[1:])
        return ""
    return check_interpreter(name, args, ctx, env, depth, forms)


def in_scope(args, ctx, forms, env):
    tainted = ctx.get("tainted") or set()
    for token in args:
        if token[3]:
            continue
        for name in tainted:
            if "$" + name in token[0] or "${" + name in token[0]:
                return True
        value, unknown = expand_word(token[0], env, ctx)
        if unknown:
            continue
        if word_is_protected(value, ctx, forms):
            return True
    return False


def has_ancestor_arg(args, ctx, env, skip_git_c=False):
    skip_next = False
    for token in args:
        if token[3]:
            continue
        if skip_next:
            skip_next = False
            continue
        if skip_git_c and token[0] == "-C":
            skip_next = True
            continue
        if skip_git_c and token[0].startswith("-C"):
            continue
        value, unknown = expand_word(token[0], env, ctx)
        if unknown:
            continue
        if word_is_ancestor_protected(value, ctx):
            return True
    return False


def check_simple(stmt, ctx, env, depth, forms):
    index = 0
    while index < len(stmt):
        token = stmt[index]
        if token[3]:
            break
        assignment = split_assign(token[0])
        if not assignment:
            break
        name, rhs = assignment
        if index + 1 < len(stmt) and stmt[index + 1][3] and stmt[index + 1][0] == "(":
            cursor = index + 2
            level = 1
            elements = []
            while cursor < len(stmt) and level:
                if stmt[cursor][3] and stmt[cursor][0] == "(":
                    level += 1
                elif stmt[cursor][3] and stmt[cursor][0] == ")":
                    level -= 1
                elif level == 1 and not stmt[cursor][3]:
                    elements.append(stmt[cursor][0])
                cursor += 1
            ctx["tainted"].discard(name)
            for element in elements:
                value, unknown = expand_word(element, env, ctx)
                if not unknown and word_is_protected(value, ctx, forms):
                    ctx["tainted"].add(name)
                    break
            env[name] = None
            index = cursor
            continue
        if rhs.startswith("RIGSUB"):
            number = re.sub(r"[^0-9]", "", rhs)
            inner = ""
            if number.isdigit() and int(number) < len(ctx["substitutions"]):
                inner = ctx["substitutions"][int(number)]
            env[name] = infer_substitution(inner, env, ctx["cwd"])
        else:
            value, unknown = expand_word(rhs, env, ctx)
            env[name] = None if unknown else value.strip("\x27\"")
        index += 1
    if index >= len(stmt):
        return
    if not stmt[index][3] and stmt[index][0] in ("export", "local", "declare",
                                                 "readonly", "typeset"):
        for token in stmt[index + 1:]:
            if token[3]:
                continue
            assignment = split_assign(token[0])
            if assignment:
                value, unknown = expand_word(assignment[1], env, ctx)
                env[assignment[0]] = None if unknown else value.strip("\x27\"")
        return
    has_input = False
    command_tokens = []
    cursor = index
    while cursor < len(stmt):
        token = stmt[cursor]
        if token[3]:
            if token[0] in (">", ">>", ">|", "&>", "<>", ">&"):
                raw_target = stmt[cursor + 1][0] if cursor + 1 < len(stmt) else ""
                if token[0] == ">&" and (re.match(r"^[0-9]+$", raw_target) or raw_target == "-"):
                    cursor += 2
                    continue
                target, unknown = expand_word(raw_target, env, ctx)
                if unknown:
                    raise Refusal("output redirection to an unresolved target")
                check_write_path(target, ctx, forms, "output redirection")
                cursor += 2
                continue
            if token[0] in ("<", "<<<"):
                has_input = True
                cursor += 2
                continue
            cursor += 1
            continue
        if re.match(r"^[0-9]+$", token[0]) and cursor + 1 < len(stmt) and stmt[cursor + 1][3] \
                and stmt[cursor + 1][0] in (">", ">>", ">|", "&>", "<>", ">&", "<", "<<"):
            cursor += 1
            continue
        command_tokens.append(token)
        cursor += 1
    if not command_tokens:
        return
    for token in command_tokens:
        value, unknown = expand_word(token[0], env, ctx)
        if unknown:
            continue
        raw = token[1]
        inner_raw = raw
        if len(inner_raw) >= 2 and inner_raw[0] == inner_raw[-1] and inner_raw[0] in ("\x27", "\""):
            inner_raw = inner_raw[1:-1]
        if ("\x27" in inner_raw or "\"" in inner_raw) and word_is_exact_protected(value, ctx, forms):
            raise Refusal("quote-spliced protected name " + value)
    name_token = command_tokens[0]
    name, unknown_name = expand_word(name_token[0], env, ctx)
    if unknown_name or not name:
        return
    base = os.path.basename(name)
    args = command_tokens[1:]
    if name in ("cd", "pushd"):
        target = next((token[0] for token in args if not token[3] and not token[0].startswith("-")), None)
        if target is None:
            ctx["cwd"] = None
            return
        value, unknown = expand_word(target, env, ctx)
        ctx["cwd"] = None if unknown else resolve_word(value, ctx)
        return
    if name == "popd":
        ctx["cwd"] = None
        return
    if name in ("exit", "return", "break", "continue", ":", "true", "false",
                "pwd", "test", "[", "[["):
        return
    if name == "read":
        if has_input:
            for token in args:
                if not token[3] and not token[0].startswith("-") and token[0]:
                    env[token[0]] = rig_dir
                    break
        return
    if name in ("source", "."):
        values = words(args)
        if not values:
            return
        resolved = resolve_word(values[0], ctx)
        content = read_script(resolved) if resolved else None
        if content is None:
            if in_scope(args, ctx, forms, env):
                raise Refusal("sourced script could not be read")
            return
        reason = analyze_script(content, depth + 1, env, ctx, forms)
        if reason:
            raise Refusal(reason)
        return
    if name in RIG_READ_HELPERS:
        return
    scope = in_scope(args, ctx, forms, env)
    if name in WRAPPER_COMMANDS:
        if name == "command" and words(args)[:1] in (["-v"], ["-V"]):
            return
        if scope or has_ancestor_arg(args, ctx, env):
            raise Refusal("wrapper prefix " + name)
        return
    if name == "git":
        values = words(args)
        if (scope or has_ancestor_arg(args, ctx, env, skip_git_c=True) or
                any(value in ("clean", "reset", "checkout", "switch") for value in values)):
            check_git(values, ctx, forms)
        return
    if base in ("python3", "python"):
        reason = check_interpreter(base, args, ctx, env, depth, forms)
        if reason:
            raise Refusal(reason)
        return
    if base == "node":
        reason = check_interpreter("node", args, ctx, env, depth, forms)
        if reason:
            raise Refusal(reason)
        return
    if name in ("bash", "sh", "zsh", "dash", "ksh"):
        reason = check_bash_helper(name, args, ctx, env, depth, forms)
        if reason:
            raise Refusal(reason)
        return
    if base == "rig" or name in ("bin/rig", "./bin/rig") or name.endswith("/bin/rig"):
        values = words(args)
        if values[:2] == ["doctor", "fix"]:
            if not doctor_fix_allowlisted(name, args, ctx):
                raise Refusal("bin/rig doctor fix writes protected files")
            return
        if scope:
            check_rig_cli(values)
        return
    if base == "rig-config" or name == "bin/rig-config" or name.endswith("/bin/rig-config"):
        if scope:
            check_rig_config(words(args))
        return
    if base == "rig-tracker-config.py":
        if scope and words(args)[:1] != ["show"]:
            raise Refusal("rig-tracker-config write subcommand")
        return
    if base == "rig-path.py":
        return
    if name in READ_ONLY_COMMANDS:
        find_write = name == "find" and any(
            token[0].startswith(FIND_WRITE_ACTIONS) for token in args if not token[3])
        if scope or find_write:
            check_reader(name, args, ctx, forms, scope)
        return
    if name in WRITE_COMMANDS:
        check_writer(name, args, ctx, forms, env)
        return
    if scope or word_is_protected(name, ctx, forms):
        raise Refusal("command is not read-only")


def attached_short_target(value):
    # cp/mv/install/ln accept -tDIR and cp accepts clusters such as -DtDIR.
    if not value.startswith("-") or value.startswith("--") or value == "-":
        return None
    body = value[1:]
    for index, char in enumerate(body):
        if char == "t":
            return body[index + 1:]
    return None


def check_writer(name, args, ctx, forms, env):
    values = [token[0] for token in args if not token[3]]
    directory = None
    consumed = set()
    if name in ("cp", "mv", "install", "ln", "rsync", "scp"):
        for position, value in enumerate(values):
            if value in ("-t", "--target-directory"):
                if position + 1 < len(values):
                    directory = values[position + 1]
                    consumed.add(position + 1)
                consumed.add(position)
            elif value.startswith("--target-directory="):
                directory = value.split("=", 1)[1]
                consumed.add(position)
            elif name in ("cp", "mv", "install", "ln"):
                attached = attached_short_target(value)
                if attached is not None:
                    consumed.add(position)
                    if attached:
                        directory = attached
                    elif position + 1 < len(values):
                        directory = values[position + 1]
                        consumed.add(position + 1)
    positionals = [value for position, value in enumerate(values)
                   if position not in consumed and not value.startswith("-")]
    recursive = any(value in ("-r", "-R", "-a", "--recursive", "--archive")
                    or re.match(r"^-[A-Za-z]*[rRa]", value) and not value.startswith("--")
                    for value in values)
    checks = []
    if name == "mv":
        destination = directory if directory is not None else (
            positionals[-1] if positionals else None)
        if destination is not None:
            checks.append((destination, False))
        sources = positionals[:-1] if directory is None and positionals else positionals
        checks.extend((source, True) for source in sources)
    elif name == "ln":
        checks.extend((value, True) for value in positionals)
    elif name in ("cp", "install", "rsync", "scp"):
        destination = directory if directory is not None else (
            positionals[-1] if positionals else None)
        if destination is not None:
            expanded_destination, unknown = expand_word(destination, env, ctx)
            resolved_destination = None if unknown else resolve_word(expanded_destination, ctx)
            if name == "cp" and recursive and resolved_destination == os.path.realpath(repo):
                sources = positionals[:-1] if directory is None else positionals
                for source in sources:
                    expanded_source, source_unknown = expand_word(source, env, ctx)
                    if source_unknown:
                        raise Refusal("cp write from an unresolved source")
                    if (expanded_source.endswith(("/", "/.", "/..")) or
                            expanded_source in (".", "..")):
                        check_write_path(expanded_destination, ctx, forms,
                                         "cp recursive root write", ancestors=True)
                    else:
                        child = os.path.join(repo, os.path.basename(expanded_source))
                        checks.append((child, True))
            else:
                checks.append((destination, recursive))
    elif name == "dd":
        for value in values:
            if value.startswith("of="):
                checks.append((value.split("=", 1)[1], False))
    elif name in ("rm", "rmdir", "chmod", "chown", "chgrp", "shred", "truncate",
                  "setfacl", "chattr"):
        checks.extend((value, True) for value in positionals)
    else:
        checks.extend((value, False) for value in positionals)
    for target, ancestors in checks:
        value, _ = expand_word(target, env, ctx)
        check_write_path(value, ctx, forms, name + " write", ancestors=ancestors)


def collect_simple(tokens, index):
    stmt = []
    while index < len(tokens):
        token = tokens[index]
        if token[3] and token[0] in (";", "&&", "||", "|", "&", "\n", "(", ")"):
            if token[0] == "(" and stmt and not stmt[-1][3] and re.match(
                    r"^[A-Za-z_][A-Za-z0-9_]*\+?=$", stmt[-1][0]):
                level = 0
                while index < len(tokens):
                    stmt.append(tokens[index])
                    if tokens[index][3] and tokens[index][0] == "(":
                        level += 1
                    elif tokens[index][3] and tokens[index][0] == ")":
                        level -= 1
                        if level == 0:
                            index += 1
                            break
                    index += 1
                continue
            break
        if not token[3] and token[0] in STRUCTURE_WORDS:
            if stmt:
                break
            index += 1
            continue
        stmt.append(token)
        index += 1
    return stmt, index


def skip_test(tokens, index):
    opener = tokens[index][0]
    closer = "]]" if opener == "[[" else "]"
    level = 1
    index += 1
    while index < len(tokens):
        token = tokens[index]
        if not token[3] and token[0] == opener:
            level += 1
        elif not token[3] and token[0] == closer:
            level -= 1
            if level == 0:
                return index + 1
        index += 1
    return index


def walk_case(tokens, index, ctx, env, depth, forms):
    while index < len(tokens) and not (not tokens[index][3] and tokens[index][0] == "in"):
        index += 1
    index += 1
    expecting_pattern = True
    while index < len(tokens):
        token = tokens[index]
        if not token[3] and token[0] == "esac":
            return index + 1
        if expecting_pattern:
            while index < len(tokens) and not (tokens[index][3] and tokens[index][0] == ")"):
                index += 1
            index += 1
            expecting_pattern = False
            continue
        if token[3]:
            if token[0] == ";":
                if index + 1 < len(tokens) and tokens[index + 1][3] and tokens[index + 1][0] == ";":
                    index += 2
                    expecting_pattern = True
                    continue
                index += 1
                continue
            index += 1
            continue
        if not token[3] and token[0] in STRUCTURE_WORDS:
            index += 1
            continue
        if not token[3] and token[0] == "for":
            while index < len(tokens) and not (not tokens[index][3] and tokens[index][0] == "do"):
                index += 1
            continue
        if not token[3] and token[0] == "case":
            index = walk_case(tokens, index + 1, ctx, env, depth, forms)
            continue
        stmt, index = collect_simple(tokens, index)
        if not stmt:
            index += 1
            continue
        check_simple(stmt, ctx, env, depth, forms)
    return index


def walk_tokens(tokens, ctx, env, depth, forms):
    index = 0
    scopes = []
    while index < len(tokens):
        token = tokens[index]
        if token[3]:
            if token[0] == "(":
                if index + 1 < len(tokens) and tokens[index + 1][3] and tokens[index + 1][0] == "(":
                    index += 2
                    while index < len(tokens) and not (
                            tokens[index][3] and tokens[index][0] == ")" and index + 1 < len(tokens)
                            and tokens[index + 1][3] and tokens[index + 1][0] == ")"):
                        index += 1
                    index += 2
                    continue
                scopes.append(ctx["cwd"])
                index += 1
                continue
            if token[0] == ")":
                ctx["cwd"] = scopes.pop() if scopes else None
                index += 1
                continue
            index += 1
            continue
        word = token[0]
        if word in ("[", "[["):
            index = skip_test(tokens, index)
            continue
        if word == "for":
            while index < len(tokens) and not (not tokens[index][3] and tokens[index][0] == "do"):
                index += 1
            continue
        if word == "case":
            index = walk_case(tokens, index + 1, ctx, env, depth, forms)
            continue
        if word in STRUCTURE_WORDS:
            index += 1
            continue
        if (index + 3 < len(tokens) and tokens[index + 1][3] and tokens[index + 1][0] == "("
                and tokens[index + 2][3] and tokens[index + 2][0] == ")"
                and tokens[index + 3][3] and tokens[index + 3][0] == "{"):
            index += 4
            continue
        stmt, index = collect_simple(tokens, index)
        if not stmt:
            index += 1
            continue
        check_simple(stmt, ctx, env, depth, forms)
    return ""


def analyze_script(text, depth, env, ctx, forms):
    if depth > 6:
        return "nested script limit"
    if len(text) > 1024000:
        return "script too large to inspect"
    clean, heredocs = strip_heredocs(text)
    clean = strip_comments(clean)
    clean = ansi_c_decode(clean)
    try:
        placeholder, substitutions = strip_substitutions(clean)
    except ValueError:
        return "unparseable shell quoting"
    try:
        tokens = shell_lex(placeholder)
    except ValueError:
        return "unparseable shell quoting"
    local = dict(env)
    inner_ctx = {"cwd": ctx["cwd"], "substitutions": substitutions,
                 "tainted": set()}
    for token in tokens:
        if token[3]:
            continue
        assignment = split_assign(token[0])
        if not assignment:
            continue
        name, rhs = assignment
        if rhs.startswith("RIGSUB"):
            number = re.sub(r"[^0-9]", "", rhs)
            if number.isdigit() and int(number) < len(substitutions):
                local[name] = infer_substitution(substitutions[int(number)], local, inner_ctx["cwd"])
            continue
        if "$" in rhs:
            continue
        local[name] = rhs.strip("\x27\"")
    for substitution in substitutions:
        reason = analyze_script(substitution, depth + 1, local, inner_ctx, forms)
        if reason:
            return reason
    try:
        walk_tokens(tokens, inner_ctx, local, depth, forms)
    except Refusal as refusal:
        return str(refusal)
    for doc in heredocs:
        reason = analyze_heredoc(doc, depth, local, inner_ctx, forms)
        if reason:
            return reason
    return ""


def protected_label(raw, repo_value, rig_dir_value):
    value = raw.rstrip("/")
    if value.startswith("[REPO]/"):
        return os.path.join(repo_value, value[len("[REPO]/"):])
    if value.startswith("[RIG_DIR]/"):
        return os.path.join(rig_dir_value, value[len("[RIG_DIR]/"):])
    return value


def protected_access(command, repo_value, rig_dir_value, cwd_value, forms_value):
    global repo, rig_dir, PROTECTED_FORMS, REFUSAL_CATEGORY
    REFUSAL_CATEGORY = ""
    repo = repo_value
    rig_dir = rig_dir_value
    PROTECTED_FORMS = forms_value
    seed = {"REPO": repo, "RIG_DIR": rig_dir, "PWD": cwd_value,
            "HOME": os.path.expanduser("~"), "TMPDIR": "/tmp"}
    for env_name in ("INSTALLER_SRC", "RIG_INSTALLER_SRC"):
        env_value = os.environ.get(env_name)
        if env_value:
            seed[env_name] = env_value
    ctx = {"cwd": cwd_value, "substitutions": [], "tainted": set()}
    try:
        reason = analyze_script(command, 0, seed, ctx, PROTECTED_FORMS)
    except Exception:
        REFUSAL_CATEGORY = "protected-path"
        hit = protected_reference(command, PROTECTED_FORMS)
        return (protected_label(hit[1], repo, rig_dir) + " (uninspectable command)") if hit else ""
    if not reason:
        return ""
    REFUSAL_CATEGORY = refusal_category(reason)
    hit = protected_reference(command, PROTECTED_FORMS)
    if hit is None:
        return reason
    label = protected_label(hit[1], repo, rig_dir)
    return label + ": " + reason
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
            r"(?:-d|--data|--data-raw|--data-binary|--data-urlencode|-F|--form|-X\s*(?:POST|PATCH|PUT)|--request\s+(?:POST|PATCH|PUT))",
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
                "--data-raw", "--data-binary", "--data-urlencode", "--form")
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
                elif "@" in value:
                    paths.append(value.split("@", 1)[1])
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
emit("PROTECTED_REFUSAL_CATEGORY", REFUSAL_CATEGORY)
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
  : "${PROTECTED_REFUSAL_CATEGORY:=protected-path}"
  if [[ -n "${PROTECTED_REFUSAL:-}" ]]; then
    case "$PROTECTED_REFUSAL_CATEGORY" in
      unsupported-interpreter-option)
        fail_closed "Refusing Bash command with an unsupported interpreter option: $PROTECTED_REFUSAL. Only documented interpreter options are accepted; use Python -I for isolated mode and pass inline code with -c so the script body is inspected."
        ;;
      unsafe-git-reset)
        fail_closed "Refusing unsafe git history rewrite: $PROTECTED_REFUSAL"
        ;;
      *)
        fail_closed "Refusing Bash command that names protected path '$PROTECTED_REFUSAL'. Only a provably read-only command may name it; use the Read tool to read the file, or /rig-self-improve (or a human) to change it."
        ;;
    esac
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
  if [[ "$VISIBLE_COMMIT" != 0 ]]; then
    BASH_CMD_LOWER=$(printf '%s' "$BASH_CMD" | tr '[:upper:]' '[:lower:]') || \
      fail_closed "Bash command could not be normalized."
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

TARGET_SQ = chr(39)
TARGET_DQ = chr(34)

def target_heredoc_spans(line):
    spans = []
    index = 0
    quote = None
    while index < len(line):
        char = line[index]
        if quote is not None:
            if char == "\\" and quote == TARGET_DQ and index + 1 < len(line):
                index += 2
                continue
            if char == quote:
                quote = None
            index += 1
            continue
        if char in (TARGET_SQ, TARGET_DQ):
            quote = char
            index += 1
            continue
        if line.startswith("$((", index):
            end = line.find("))", index + 3)
            index = (end + 2) if end >= 0 else (index + 3)
            continue
        if line.startswith("$[", index):
            end = line.find("]", index + 2)
            index = (end + 1) if end >= 0 else (index + 2)
            continue
        if line.startswith("((", index):
            end = line.find("))", index + 2)
            index = (end + 2) if end >= 0 else (index + 2)
            continue
        if line.startswith("let", index) and (index == 0 or line[index - 1] in " \t;|&()\x60") and (
                index + 3 == len(line) or line[index + 3] in " \t"):
            index += 3
            while index < len(line):
                if line.startswith("&&", index) or line.startswith("||", index) or line[index] == ";":
                    break
                index += 1
            continue
        if line.startswith("<<<", index):
            index += 3
            continue
        if line.startswith("<<", index):
            cursor = index + 2
            strip_tabs = False
            if cursor < len(line) and line[cursor] == "-":
                strip_tabs = True
                cursor += 1
            while cursor < len(line) and line[cursor] in " \t":
                cursor += 1
            quoted = False
            if cursor < len(line) and line[cursor] in (TARGET_SQ, TARGET_DQ):
                mark = line[cursor]
                end = line.find(mark, cursor + 1)
                if end < 0:
                    break
                delimiter = line[cursor + 1:end]
                quoted = True
                cursor = end + 1
            else:
                match = re.match(r"\\?([A-Za-z_][A-Za-z0-9_]*)", line[cursor:])
                if not match:
                    index += 2
                    continue
                delimiter = match.group(1)
                if line[cursor:cursor + 1] == "\\":
                    quoted = True
                cursor += len(match.group(0))
            if delimiter:
                spans.append((index, cursor, delimiter, quoted, strip_tabs))
            index = cursor
            continue
        index += 1
    return spans

def strip_target_comment(line):
    out = []
    quote = None
    index = 0
    while index < len(line):
        char = line[index]
        if quote is not None:
            out.append(char)
            if char == "\\" and quote == TARGET_DQ and index + 1 < len(line):
                out.append(line[index + 1])
                index += 2
                continue
            if char == quote:
                quote = None
            index += 1
            continue
        if char in (TARGET_SQ, TARGET_DQ):
            quote = char
            out.append(char)
            index += 1
            continue
        if char == "#" and (index == 0 or line[index - 1] in " \t;|&()<>"):
            break
        out.append(char)
        index += 1
    return "".join(out)

def target_read_balanced(text, start):
    depth = 0
    index = start
    while index < len(text):
        char = text[index]
        if char == "\\":
            index += 2
            continue
        if char == TARGET_SQ:
            end = text.find(TARGET_SQ, index + 1)
            if end < 0:
                raise ValueError("unterminated quote")
            index = end + 1
            continue
        if char == TARGET_DQ:
            index += 1
            while index < len(text) and text[index] != TARGET_DQ:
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

def target_substitutions(text, unquoted_heredoc=False):
    inner = []
    index = 0
    in_double = False
    while index < len(text):
        char = text[index]
        if char == "\\":
            index += 2
            continue
        if not unquoted_heredoc and char == TARGET_DQ:
            in_double = not in_double
            index += 1
            continue
        if not unquoted_heredoc and char == TARGET_SQ and not in_double:
            end = text.find(TARGET_SQ, index + 1)
            if end < 0:
                raise ValueError("unterminated quote")
            index = end + 1
            continue
        if text.startswith("$((", index):
            end = text.find("))", index + 3)
            if end < 0:
                raise ValueError("unbalanced arithmetic")
            index = end + 2
            continue
        if text.startswith("$(", index):
            end = target_read_balanced(text, index + 1)
            inner.append(text[index + 2:end])
            index = end + 1
            continue
        if char == "`":
            end = text.find("`", index + 1)
            if end < 0:
                raise ValueError("unterminated backtick")
            inner.append(text[index + 1:end])
            index = end + 1
            continue
        index += 1
    return inner

def clean_target_script(text):
    lines = text.splitlines()
    clean = []
    index = 0
    while index < len(lines):
        line = strip_target_comment(lines[index])
        spans = target_heredoc_spans(line)
        if not spans:
            clean.append(line)
            index += 1
            continue
        shell_consumer = bool(re.search(
            r"(?<![A-Za-z0-9_.-])(?:bash|sh|zsh|dash|ksh|eval)(?=\s|[;<|&()]|$)", line))
        rebuilt = line
        for start, end, _, _, _ in reversed(spans):
            rebuilt = rebuilt[:start] + rebuilt[end:]
        clean.append(rebuilt)
        index += 1
        bodies = []
        for _, _, delimiter, quoted, strip_tabs in spans:
            body = []
            while index < len(lines):
                content = lines[index].lstrip("\t") if strip_tabs else lines[index]
                index += 1
                if content == delimiter:
                    break
                body.append(content)
            bodies.append(("\n".join(body), quoted))
        for body, quoted in bodies:
            if shell_consumer:
                clean.append(clean_target_script(body))
            elif not quoted:
                try:
                    inner_scripts = target_substitutions(body, unquoted_heredoc=True)
                except ValueError:
                    inner_scripts = []
                for inner in inner_scripts:
                    clean.append(clean_target_script(inner))
    return "\n".join(clean)

def inspect(script, current, depth=0):
    if depth > 8:
        raise ValueError("nested shell limit exceeded")
    script = clean_target_script(script)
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
        if os.path.basename(token) == "env":
            j = i + 1
            split_script = ""
            while j < len(tokens):
                value = tokens[j]
                if value == "--":
                    j += 1
                    break
                if value in ("-u", "-C", "--unset", "--chdir"):
                    j += 2
                    continue
                if value in ("-S", "--split-string"):
                    if j + 1 < len(tokens):
                        split_script = tokens[j + 1]
                        j += 2
                    else:
                        j += 1
                    break
                if value.startswith("--split-string="):
                    split_script = value.split("=", 1)[1]
                    j += 1
                    break
                if value.startswith("-") and not value.startswith("--") and len(value) > 1:
                    cursor = 1
                    while cursor < len(value) and value[cursor] in "i0v":
                        cursor += 1
                    if cursor < len(value) and value[cursor] in ("u", "C"):
                        if cursor + 1 < len(value):
                            j += 1
                        else:
                            j += 2
                        continue
                    if cursor < len(value) and value[cursor] == "S":
                        attached = value[cursor + 1:]
                        if attached:
                            split_script = attached
                            j += 1
                        elif j + 1 < len(tokens):
                            split_script = tokens[j + 1]
                            j += 2
                        else:
                            j += 1
                        break
                    j += 1
                    continue
                if value.startswith("-"):
                    j += 1
                    continue
                break
            if split_script:
                remainder = " ".join(tokens[j:])
                combined = (split_script + " " + remainder).strip() if remainder else split_script
                targets.extend(inspect(combined, current, depth + 1))
                i = len(tokens)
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
    # A structurally detected commit must resolve a target. A raw-text fallback
    # would reintroduce quoted-text false positives; unresolved targets fail closed.
    if [[ -z "$COMMIT_TARGETS" ]]; then
      fail_closed "Bash commit target could not be inspected."
    fi
    PROJECT_COMMIT_TARGETS=""
    while IFS=$'\t' read -r COMMIT_TARGET DIRECT_COMMIT_TYPE; do
      [[ -n "$COMMIT_TARGET" ]] || continue
      if COMMIT_REPO=$(same_project_root_for_path "$COMMIT_TARGET/."); then
        PROJECT_COMMIT_TARGETS+="${COMMIT_TARGET}"$'\t'"${DIRECT_COMMIT_TYPE}"$'\n'
      fi
    done <<< "$COMMIT_TARGETS"
    if [[ -n "$PROJECT_COMMIT_TARGETS" ]]; then
      if [[ "$VISIBLE_COMMIT" == 2 ]]; then
        fail_closed "Commit blocked by The Rig. Use one RIG_COMMIT_POLICY=guarded git commit after approval. To fix: create sentinel in a separate shell call at \"\$(git -C <worktree> rev-parse --git-path rig-commit-ok)\" (prefix relative output with the worktree root), then run the guarded commit in a separate call; a batched touch && commit cannot work because approval is checked before any command runs. The active Rig guard consumes the target worktree's one-use approval."
      fi
      if [[ "$BASH_CMD" =~ (^|[[:space:]])(--no-verify|-n)([[:space:]]|$) ]] || \
         [[ "$BASH_CMD_LOWER" == *core.hookspath* || "$BASH_CMD" == *HUSKY=0* || "${HUSKY:-}" == 0 ]]; then
        fail_closed "Commit blocked by The Rig. This command disables the Git commit-msg hook."
      fi
      COMMIT_TARGETS="$PROJECT_COMMIT_TARGETS"
      COMMIT_COUNT=$(printf '%s\n' "$COMMIT_TARGETS" | awk 'NF {n++} END {print n+0}')
      [[ "$COMMIT_COUNT" -eq 1 ]] || fail_closed "marked commit target could not be verified."
      while IFS=$'\t' read -r COMMIT_TARGET DIRECT_COMMIT_TYPE; do
        [[ -n "$COMMIT_TARGET" ]] || continue
        COMMIT_REPO=$(same_project_root_for_path "$COMMIT_TARGET/.") || \
          fail_closed "commit target is outside the installed project or cannot be verified."
        COMMIT_RIG_DIR=$(rig_dir_for_root "$COMMIT_REPO") || fail_closed "commit target .rigpath is invalid."
        COMMIT_OK=$(commit_approval_path "$COMMIT_REPO") || fail_closed "commit approval path could not be resolved."
        [[ -f "$COMMIT_OK" ]] || fail_closed "Commit blocked by The Rig. Approval is missing: $COMMIT_OK. To fix: create sentinel in a separate shell call: touch \"$COMMIT_OK\", then run RIG_COMMIT_POLICY=guarded git commit in a separate call; a batched touch && commit cannot work because approval is checked before any command runs."

      HOOKS_PATH=$(git -C "$COMMIT_REPO" config --get core.hooksPath 2>/dev/null || true)
      if [[ -z "$HOOKS_PATH" ]]; then
        HOOK_PATH=$(git -C "$COMMIT_REPO" rev-parse --git-path hooks/commit-msg 2>/dev/null) || \
          fail_closed "cannot resolve the target commit-msg hook."
      else
        HOOK_PATH="$HOOKS_PATH/commit-msg"
      fi
      if [[ "$HOOK_PATH" != /* ]]; then HOOK_PATH="$COMMIT_REPO/$HOOK_PATH"; fi
      if [[ ! -x "$HOOK_PATH" || ! -f "$HOOK_PATH" ]]; then
        EXPECTED_HOOK=false
        if [[ -f "$COMMIT_REPO/.husky/commit-msg" ]] && \
           grep -qF 'rig-commit-policy-v1' "$COMMIT_REPO/.husky/commit-msg"; then
          EXPECTED_HOOK=true
        fi
        if [[ -r "$COMMIT_RIG_DIR/memory/.rig-manifest" ]] && \
           grep -qE '(^|[[:space:]])(\.git/hooks/commit-msg|\.husky/commit-msg)$' \
             "$COMMIT_RIG_DIR/memory/.rig-manifest"; then
          EXPECTED_HOOK=true
        fi
        if [[ "$EXPECTED_HOOK" == true ]]; then
          fail_closed "The Rig git hooks are incomplete in this worktree: the active commit-msg hook is missing or not executable at $HOOK_PATH. Run 'npx husky install' in this worktree (or 'bin/rig worktree bootstrap' for a linked stealth worktree), then retry. Approval was not consumed."
        fi
      fi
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
        fail_closed "commit authorization timestamp could not be verified; approval was cleared. Create fresh approval in a separate shell call before retrying."
      }
      COMMIT_OK_TTL_SECONDS="${RIG_COMMIT_OK_TTL_SECONDS:-900}"
      if [[ "$COMMIT_OK_AGE" == -* ]]; then
        rm -f "$COMMIT_OK"
        fail_closed "commit authorization is stale; create fresh approval in a separate shell call before retrying the guarded commit in a separate call."
      fi
      case "$COMMIT_OK_TTL_SECONDS:$COMMIT_OK_AGE" in
        *[!0-9:]*|:*)
          rm -f "$COMMIT_OK"
          fail_closed "commit authorization expiry setting is invalid; approval was cleared."
          ;;
      esac
      if [[ "$COMMIT_OK_AGE" -gt "$COMMIT_OK_TTL_SECONDS" ]]; then
        rm -f "$COMMIT_OK"
        fail_closed "commit authorization is stale; create fresh approval in a separate shell call before retrying the guarded commit in a separate call."
      fi

      CURRENT_BRANCH=$(git -C "$COMMIT_REPO" branch --show-current 2>/dev/null) || \
        fail_closed "commit branch could not be verified."
      # Protect main, master, and every base-branch: value CLAUDE.md
      # configures; a configured `develop` base is a base branch.
      CONFIGURED_BASES=$(sed -n 's/^base-branch:[[:space:]]*\([^[:space:]#][^[:space:]#]*\).*/\1/p' "$COMMIT_REPO/CLAUDE.md" 2>/dev/null |
        sed -e 's/^"\(..*\)"$/\1/' -e "s/^'\(..*\)'\$/\1/" || true)
      if [[ "$CURRENT_BRANCH" == main || "$CURRENT_BRANCH" == master ]] ||
         { [[ -n "$CURRENT_BRANCH" ]] && printf '%s\n' "$CONFIGURED_BASES" | grep -Fxq -- "$CURRENT_BRANCH"; }; then
        HOUSEKEEPING=pr-required
        if [[ -f "$COMMIT_REPO/bin/rig-config" ]]; then
          HOUSEKEEPING=$(python3 "$COMMIT_REPO/bin/rig-config" get "$COMMIT_REPO/CLAUDE.md" \
            housekeeping --default pr-required --choices direct-push,pr-required,ask 2>/dev/null) || \
            fail_closed "Invalid housekeeping setting in CLAUDE.md; choose direct-push, pr-required, or ask."
        fi
        case "$HOUSEKEEPING" in
          direct-push) ;;
          ask) fail_closed "Commit to '$CURRENT_BRANCH' blocked by housekeeping: ask. Ask the user, then set housekeeping: direct-push for this commit or use a feature branch and PR." ;;
          *) fail_closed "Commit to '$CURRENT_BRANCH' blocked by The Rig; create a feature branch." ;;
        esac
        [[ "$DIRECT_COMMIT_TYPE" == chore || "$DIRECT_COMMIT_TYPE" == docs ]] || \
          fail_closed "Direct-to-$CURRENT_BRANCH commit blocked; only chore/docs subjects are allowed."
      fi

      COMMIT_CLAIM="$COMMIT_OK.claimed-$$-$RANDOM"
      mv "$COMMIT_OK" "$COMMIT_CLAIM" 2>/dev/null || \
        fail_closed "commit authorization was already claimed; create fresh approval in a separate shell call before retrying the guarded commit in a separate call."
      rm -f "$COMMIT_CLAIM" || fail_closed "claimed commit authorization could not be removed."
      record_commit_fallback_pending "$COMMIT_REPO"
      echo "WARNING: No active Rig commit-msg hook; PreToolUse used the visible-command fallback." >&2
      done <<< "$COMMIT_TARGETS"
    fi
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
  # These paths are protected unconditionally — even after a /rig-self-improve approval.
  #
  # APPROVED CHANGE FLOW:
  #   1. If contributor commands are installed, use rig-self-improve to prepare a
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
    if [[ "${RIG_AGENT:-claude}" == "claude" && -f "$REPO/.claude/commands/rig-self-improve.md" ]]; then
      propose_invocation='Use /rig-self-improve'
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

#!/bin/bash
# post-tool.sh
#
# Runs after Claude Code executes any tool.
# Wired via .claude/settings.json.
#
# Claude Code passes a PostToolUse event JSON with tool_name and tool_response.
# The Codex adapter may also pass a positional tool name for legacy callers.

TOOL="${1:-}"
RESULT=$(cat)
if [[ -z "$TOOL" ]]; then
  TOOL=$(printf '%s' "$RESULT" | python3 -c '
import json, sys
try:
    # Bytes in, UTF-8 decoded explicitly: text stdin used the process locale,
    # so under LC_ALL=C with PYTHONUTF8=0 a non-ASCII payload decoded to
    # surrogates or raised (#851).
    event = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
    if event.get("hook_event_name") != "PostToolUse": raise ValueError()
    name = event.get("tool_name")
    if not isinstance(name, str) or not name: raise ValueError()
    # Bytes out: print() would encode the name with the caller locale.
    sys.stdout.buffer.write((name + "\n").encode("utf-8"))
except (ValueError, TypeError, AttributeError):
    raise SystemExit(1)
') || exit 0
fi

# Git's post-commit hook logs guarded commits when installed. PreToolUse
# leaves one pending attempt for a visible commit so this hook can log it
# when post-commit is absent or does not log the final SHA.
HOOK_ROOT=$(cd "$(dirname "$0")/../.." && pwd -P) || exit 0
REPO=$(git -C "$HOOK_ROOT" rev-parse --show-toplevel 2>/dev/null) || exit 0
[[ "$REPO" == "$HOOK_ROOT" ]] || exit 0
SESSION_LOG="${RIG_SESSION_LOG:-/tmp/the-rig-session-$(basename "$REPO").log}"
echo "[$(date +%H:%M:%S)] POST $TOOL" >> "$SESSION_LOG"

if [[ "$TOOL" == "Bash" ]]; then
  RIG_DIR=$(python3 "$HOOK_ROOT/bin/rig-path.py" "$HOOK_ROOT") || exit 2
  FALLBACK_ID=$(printf '%s' "$RESULT" | python3 -c '
import hashlib, json, sys
try:
    # Same explicit UTF-8 decode as the tool-name pass above (#851).
    data = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
    value = data.get("tool_use_id")
    # A non-ASCII id hashes over its UTF-8 bytes instead of raising, so the
    # pending marker keeps its identity under any locale (#851).
    digest = hashlib.sha256(value.encode("utf-8")).hexdigest()[:16] if isinstance(value, str) and value else "legacy"
    sys.stdout.buffer.write((digest + "\n").encode("utf-8"))
except (ValueError, TypeError, AttributeError):
    sys.stdout.buffer.write(b"legacy\n")
') || exit 0
  FALLBACK_PENDING="$RIG_DIR/memory/.rig-commit-fallback-pending-$FALLBACK_ID"
  if [[ -f "$FALLBACK_PENDING" && "$(sed -n '1p' "$FALLBACK_PENDING")" == "$FALLBACK_ID" ]]; then
    FALLBACK_CLAIM="$FALLBACK_PENDING.claimed-$$-$RANDOM"
    if mv "$FALLBACK_PENDING" "$FALLBACK_CLAIM" 2>/dev/null; then
      TARGET_REPO=$(sed -n '2p' "$FALLBACK_CLAIM")
      PREVIOUS_HEAD=$(sed -n '3p' "$FALLBACK_CLAIM")
      rm -f "$FALLBACK_CLAIM"
      if [[ -n "$TARGET_REPO" ]]; then
        COMMIT_HASH=$(git -C "$TARGET_REPO" rev-parse HEAD 2>/dev/null || true)
        SHORT_HASH=$(git -C "$TARGET_REPO" rev-parse --short HEAD 2>/dev/null || true)
        if [[ -n "$COMMIT_HASH" && "$COMMIT_HASH" != "$PREVIOUS_HEAD" && -n "$SHORT_HASH" ]] && \
           printf '%s' "$RESULT" | grep -qE '\[[^]]+[[:space:]][a-f0-9]{7,}\]' && \
           printf '%s' "$RESULT" | grep -Fq "$SHORT_HASH"; then
          TARGET_RIG_DIR=$(python3 "$HOOK_ROOT/bin/rig-path.py" "$TARGET_REPO") || exit 2
          PROGRESS_FILE="$TARGET_RIG_DIR/memory/PROGRESS.md"
          # Missing logs are skipped silently; symlinks and non-regular paths
          # reach the writer so it can fail closed with a precise warning.
          if [[ -e "$PROGRESS_FILE" || -L "$PROGRESS_FILE" ]]; then
            COMMIT_MSG=$(git -C "$TARGET_REPO" log -1 --format=%s 2>/dev/null || true)
            COMMIT_DATE=$(date +%Y-%m-%d)
            # Coordinate with post-commit and bin/rig memory append-progress
            # across all worktrees sharing this external Rig directory.
            # Exit 3 means the writer already emitted its precise warning.
            STUB_RESULT=$(python3 - "$PROGRESS_FILE" "$COMMIT_HASH" "$COMMIT_MSG" "$COMMIT_DATE" <<'PY'
import fcntl, os, pathlib, re, stat, sys, tempfile

path = pathlib.Path(sys.argv[1])
sha, subject, date = sys.argv[2:]
origin = "post-tool hook"
sid = os.environ.get("RIG_SESSION_ANCHOR", "")
sid_suffix = f" <!-- sid:{sid} -->" if re.fullmatch(r"[A-Za-z0-9-]+", sid) else ""


def fail(reason):
    print(
        "WARNING: The Rig could not append the guarded commit to PROGRESS.md: " + reason,
        file=sys.stderr,
    )
    raise SystemExit(3)


lock_path = path.parent / ".progress.lock"
try:
    lock = open(lock_path, "a+")
except OSError as error:
    fail(f"cannot open {lock_path} ({error.strerror or error}); fix directory permissions or the lock file and append the stub manually.")

with lock:
    try:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
    except OSError as error:
        fail(f"cannot lock {lock_path} ({error.strerror or error}); fix permissions and append the stub manually.")
    try:
        info = os.lstat(path)
    except OSError as error:
        fail(f"{path} is missing or unavailable ({error.strerror or error}); restore it as a readable regular file and append the stub manually.")
    if stat.S_ISLNK(info.st_mode):
        fail(f"{path} is a symlink; replace it with a regular file and append the stub manually.")
    if not stat.S_ISREG(info.st_mode):
        fail(f"{path} is not a regular file; replace it with a regular file and append the stub manually.")
    try:
        with open(path, "rb") as source:
            raw = source.read()
    except OSError as error:
        fail(f"cannot read {path} ({error.strerror or error}); check its permissions and append the stub manually.")
    try:
        original = raw.decode("utf-8")
    except UnicodeDecodeError:
        fail(f"{path} is malformed (invalid UTF-8); repair the file and append the stub manually.")
    if "\x00" in original:
        fail(f"{path} is malformed (contains NUL bytes); repair the file and append the stub manually.")
    if sha in original:
        raise SystemExit(0)
    first_break = re.search(r"\r\n|\n|\r", original)
    newline = first_break.group() if first_break else "\n"
    lines = original.splitlines(keepends=True)
    position = next((i for i, line in enumerate(lines) if line.rstrip("\r\n") == "---"), None)
    if position is not None:
        if not lines[position].endswith(("\n", "\r")):
            lines[position] += newline
        stub = (
            newline
            + f"## {date} — {subject} [{sha}]{sid_suffix}"
            + newline
            + f"_Auto-logged by {origin}. Expand this entry during wrap-up._"
            + newline * 2
            + "---"
            + newline
        )
        lines.insert(position + 1, stub)
        text = "".join(lines)
    else:
        # Markerless historical log: match bin/rig memory append-progress.
        # Preserve the header (including fenced examples) and insert above
        # the first real dated entry instead of beneath the oldest one.
        offset = 0
        first_entry = None
        fence_char = None
        fence_length = 0
        for line in lines:
            content = line.rstrip("\r\n")
            fence = re.match(r"^ {0,3}(\x60{3,}|~{3,})", content)
            if fence:
                run = fence.group(1)
                if fence_char is None:
                    fence_char, fence_length = run[0], len(run)
                elif run[0] == fence_char and len(run) >= fence_length and not content[fence.end(1):].strip():
                    fence_char = None
            elif fence_char is None and re.match(r"^##[ \t]+(?:\[[0-9]{4}-[0-9]{2}-[0-9]{2}\]|[0-9]{4}-[0-9]{2}-[0-9]{2}(?=[ \t—–-]|$))", content):
                first_entry = offset
                break
            offset += len(line)
        entry = (
            f"## {date} — {subject} [{sha}]{sid_suffix}"
            + newline
            + f"_Auto-logged by {origin}. Expand this entry during wrap-up._"
            + newline * 2
        )
        prefix = original if first_entry is None else original[:first_entry]
        suffix = "" if first_entry is None else original[first_entry:]
        if prefix and not prefix.endswith(newline * 2):
            prefix += newline if prefix.endswith(("\n", "\r")) else newline * 2
        text = prefix + entry + suffix
    try:
        fd, temporary = tempfile.mkstemp(prefix=".progress-", suffix=".tmp", dir=str(path.parent))
    except OSError as error:
        fail(f"cannot create a temporary file in {path.parent} ({error.strerror or error}); check directory permissions and append the stub manually.")
    try:
        try:
            os.fchmod(fd, stat.S_IMODE(info.st_mode))
            with os.fdopen(fd, "wb") as handle:
                fd = None
                handle.write(text.encode("utf-8", "surrogateescape"))
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temporary, path)
        except OSError as error:
            if fd is not None:
                try:
                    os.close(fd)
                except OSError:
                    pass
            fail(f"cannot replace {path} ({error.strerror or error}); no changes were written, check permissions and append the stub manually.")
    finally:
        try:
            os.unlink(temporary)
        except OSError:
            pass
    print("inserted")
PY
)
            STUB_STATUS=$?
            if [[ "$STUB_STATUS" -ne 0 && "$STUB_STATUS" -ne 3 ]]; then
              echo "WARNING: The Rig could not append the guarded commit to PROGRESS.md." >&2
            fi
            if [[ "$STUB_STATUS" -ne 0 ]]; then
              STUB_RESULT=""
            fi
            if [[ "$STUB_RESULT" == inserted ]]; then
              # stop.sh counts "PROGRESS stub:" lines to decide when a session needs /rig-session-end.
              echo "[$(date +%H:%M:%S)] PROGRESS stub: $COMMIT_HASH $COMMIT_MSG" >> "$SESSION_LOG"
            fi
          fi
        fi
      fi
    fi
  fi

  # ── Branch naming convention check ───────────────────────────────────────
  # After any Bash call that creates a new branch, warn if the name doesn't
  # follow the project's naming conventions. Warning only — the branch already
  # exists at this point. Agent should relay the warning to the user.
  if echo "$RESULT" | grep -qE "Switched to a new branch '"; then
    BRANCH_NAME=$(echo "$RESULT" \
      | grep -oE "Switched to a new branch '[^']+'" \
      | sed "s/Switched to a new branch '//;s/'$//")
    VALID_BRANCH_PATTERN="^(feat|fix|chore|refactor|docs|test|perf|devops|style)/"
    if [[ -n "$BRANCH_NAME" ]] && ! echo "$BRANCH_NAME" | grep -qE "$VALID_BRANCH_PATTERN"; then
      echo "⚠️  Branch '$BRANCH_NAME' doesn't follow naming conventions."
      echo "   Expected prefix: feat/ fix/ chore/ refactor/ docs/ test/ perf/ devops/ style/"
      echo "   To rename: git branch -m '$BRANCH_NAME' '<type>/$BRANCH_NAME'"
      echo "[$(date +%H:%M:%S)] BRANCH-WARN: '$BRANCH_NAME' — non-conventional name" >> "$SESSION_LOG"
    fi
  fi
fi

exit 0

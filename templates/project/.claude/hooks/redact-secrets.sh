#!/usr/bin/env bash
# redact-secrets.sh
#
# Claude Code PostToolUse hook — OPT-IN, STATELESS tool-output secret masking
# (#1207). Claude Code only; no Codex or OpenCode parity is claimed.
#
# DISABLED BY DEFAULT. Set RIG_TOOL_OUTPUT_REDACT=1 in the environment that
# launches Claude Code (or in a user/local Claude settings "env" map) to opt
# in. Any other value leaves tool output completely untouched and emits nothing.
#
# What it does when enabled:
#   Reads the PostToolUse JSON on stdin, walks every string value in
#   tool_response, replaces secret-shaped tokens with [REDACTED] (or
#   [REDACTED PRIVATE KEY]), and returns the same structure in
#   hookSpecificOutput.updatedToolOutput. Bash and MCP output shapes, keys,
#   types, list lengths, booleans, and nulls are preserved. The replacement is
#   irreversible: there is no placeholder map, no state, and no rehydration.
#
# Fail-visible "not redacted":
#   On an oversized payload (over 1 MiB), malformed JSON/UTF-8, a missing
#   tool_response, unavailable python3, or an internal error, the hook leaves
#   the original output untouched (fail open) and emits a PostToolUse
#   additionalContext warning that says the output is "not redacted". The
#   warning never includes the payload or any secret value.
#
# No raw logging:
#   This hook writes no log, temp file, or RIG_DIR state. It never prints the
#   payload, tool input, tool response, or matched secret values to stdout or
#   stderr.
#
# Limits (documented in docs/secret-redaction-pilot.md):
#   The tool has ALREADY RUN. Redaction cannot undo side effects, prevent
#   network egress, or remove the original output from Claude/provider logs,
#   telemetry, transcripts, or files written before this hook ran. Pattern
#   masking is best-effort: it misses split/encoded/obfuscated/unknown secrets
#   and can flag ordinary text. Image/binary data fields are not scanned.
#   Claude may reject an updatedToolOutput that does not match the tool's
#   output shape and use the original output; the hook cannot confirm that
#   Claude accepted the rewrite.
#
# Claude Code 2.1.354 supports PostToolUse hookSpecificOutput.updatedToolOutput
# for all tools (including MCP). Codex 0.180.0 has no updatedToolOutput
# (its MCP-only updatedMCPToolOutput is not equivalent), and OpenCode is
# unprobed; neither is wired to this hook. Stateful placeholder/rehydration is
# a separate T3 design and out of scope.

set -u

case "${RIG_TOOL_OUTPUT_REDACT:-}" in
  1|true|TRUE|on|ON)
    ;;
  *)
    exit 0
    ;;
esac

emit_fallback_warning() {
  local reason="${1:-internal error}"
  printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"WARNING: The Rig tool-output secret redaction failed; this tool output is not redacted (%s). Treat any secret-shaped values in it as exposed and do not repeat them."}}\n' "$reason"
}

PYTHON_BIN="$(command -v python3 2>/dev/null || true)"
if [ -z "$PYTHON_BIN" ]; then
  emit_fallback_warning "python3 unavailable"
  exit 0
fi

PY_SOURCE="$(cat <<'PY'
import json
import re
import sys

MAX_INPUT_BYTES = 1024 * 1024
MAX_DEPTH = 64
REDACTED = "[REDACTED]"
REDACTED_KEY = "[REDACTED PRIVATE KEY]"

PEM_BEGIN = re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")
PEM_END = re.compile(r"-----END [A-Z0-9 ]*PRIVATE KEY-----")
PEM_BODY_LINE = re.compile(r"^[ \t]*(?:[A-Za-z0-9+/=]{4,}[ \t]*)?\r?\n?$")
PEM_META_LINE = re.compile(
    r"^[ \t]*(?:Proc-Type|DEK-Info|Comment|Version):.*\r?\n?$"
)
BARE_PATTERNS = (
    re.compile(r"gh[pousr]_[A-Za-z0-9]{20,}"),
    re.compile(r"github_pat_[A-Za-z0-9_]{20,}"),
    re.compile(r"sk-[A-Za-z0-9_-]{16,}"),
    re.compile(r"xox[baprs]-[A-Za-z0-9-]{10,}"),
    re.compile(r"AKIA[0-9A-Z]{16}"),
    re.compile(r"AIza[0-9A-Za-z_-]{35}"),
)
BEARER = re.compile(r"(?i)\b(bearer[ \t]+)[A-Za-z0-9._~+/-]{20,}")
SENSITIVE_KEY = re.compile(
    r"(?i)(?:^|[_-])(?:api[_-]?key|token|secret|password|passwd)(?:$|[_-])"
)
ASSIGNMENT = re.compile(
    r"(?i)(?<![A-Za-z0-9_-])([\"']?)"
    r"([A-Za-z0-9_-]*(?:api[_-]?key|token|secret|password|passwd))\1"
    r"([ \t]*[:=][ \t]*)"
    r"(?:([\"'])([^\"'\r\n]{8,})\4|([^\s\"'\r\n]{8,}))"
)


def emit(document):
    data = json.dumps(document, ensure_ascii=True, separators=(",", ":"))
    sys.stdout.buffer.write((data + "\n").encode("ascii"))


def not_redacted(reason):
    emit({
        "hookSpecificOutput": {
            "hookEventName": "PostToolUse",
            "additionalContext": (
                "WARNING: The Rig tool-output secret redaction failed; this "
                "tool output is not redacted (%s). Treat any secret-shaped "
                "values in it as exposed and do not repeat them." % reason
            ),
        }
    })


def replace_assignment(match):
    quote = match.group(1)
    key = quote + match.group(2) + quote
    separator = match.group(3)
    value_quote = match.group(4)
    if value_quote:
        return key + separator + value_quote + REDACTED + value_quote
    return key + separator + REDACTED


def redact_pem(text):
    """Mask PEM private-key blocks in one linear pass over lines."""
    lines = text.splitlines(keepends=True)
    output = []
    total = 0
    in_pem = False
    for line in lines:
        if in_pem:
            end_match = PEM_END.search(line)
            if end_match:
                suffix = line[end_match.end():]
                if suffix.strip():
                    output.append(suffix)
                in_pem = False
                continue
            if PEM_BODY_LINE.match(line) or PEM_META_LINE.match(line):
                continue
            in_pem = False
        begin_match = PEM_BEGIN.search(line)
        if not begin_match:
            output.append(line)
            continue
        total += 1
        prefix = line[:begin_match.start()]
        newline = "\r\n" if line.endswith("\r\n") else ("\n" if line.endswith("\n") else "")
        rest = line[begin_match.end():]
        end_match = PEM_END.search(rest)
        if end_match:
            suffix = rest[end_match.end():]
            output.append(prefix + REDACTED_KEY + suffix)
            continue
        output.append(prefix + REDACTED_KEY + newline)
        in_pem = True
    return "".join(output), total


def redact_text(text):
    total = 0
    text, count = redact_pem(text)
    total += count
    for pattern in BARE_PATTERNS:
        text, count = pattern.subn(REDACTED, text)
        total += count
    text, count = BEARER.subn(lambda match: match.group(1) + REDACTED, text)
    total += count
    text, count = ASSIGNMENT.subn(replace_assignment, text)
    total += count
    return text, total


def is_binary_field(container, key, value):
    if not isinstance(value, str):
        return False
    kind = container.get("type")
    if key == "data" and kind in ("image", "base64", "input_image"):
        return True
    if key == "url" and value.startswith("data:"):
        return True
    return False


def redact_value(value, depth):
    if depth > MAX_DEPTH:
        raise ValueError("response nesting too deep")
    if isinstance(value, str):
        return redact_text(value)
    if isinstance(value, list):
        result = []
        total = 0
        for item in value:
            new_item, count = redact_value(item, depth + 1)
            result.append(new_item)
            total += count
        return result, total
    if isinstance(value, dict):
        result = {}
        total = 0
        for key, item in value.items():
            if is_binary_field(value, key, item):
                result[key] = item
                continue
            if (isinstance(key, str) and isinstance(item, str)
                    and len(item) >= 8 and SENSITIVE_KEY.search(key)):
                result[key] = REDACTED
                total += 1
                continue
            new_item, count = redact_value(item, depth + 1)
            result[key] = new_item
            total += count
        return result, total
    return value, 0


def main():
    try:
        raw = sys.stdin.buffer.read(MAX_INPUT_BYTES + 1)
    except Exception:
        return
    if len(raw) > MAX_INPUT_BYTES:
        not_redacted("payload exceeds 1048576 bytes")
        return
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        not_redacted("malformed hook payload")
        return
    try:
        event = json.loads(text)
    except (ValueError, TypeError, RecursionError):
        not_redacted("malformed hook payload")
        return
    if not isinstance(event, dict):
        not_redacted("malformed hook payload")
        return
    if "hook_event_name" in event and event.get("hook_event_name") != "PostToolUse":
        return
    if "tool_response" not in event:
        not_redacted("missing tool_response")
        return
    try:
        updated, count = redact_value(event["tool_response"], 0)
    except (ValueError, RecursionError, TypeError):
        not_redacted("unsupported tool response")
        return
    if count == 0:
        return
    emit({
        "hookSpecificOutput": {
            "hookEventName": "PostToolUse",
            "updatedToolOutput": updated,
        }
    })


if __name__ == "__main__":
    try:
        main()
    except Exception:
        try:
            not_redacted("internal error")
        except Exception:
            pass
PY
)" || {
  emit_fallback_warning "internal error"
  exit 0
}

"$PYTHON_BIN" -c "$PY_SOURCE" 2>/dev/null || emit_fallback_warning "internal error"
exit 0

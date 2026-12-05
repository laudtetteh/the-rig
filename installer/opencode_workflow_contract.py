"""Capability boundary shared by generated OpenCode commands and skills."""

import re

from marker_blocks import marker_block_lines

OPEN_CODE_BOUNDARY = """**OpenCode project delivery boundary (V2.4.2).** The Rig installs a
project-scoped pre-write guard that denies protected-path mutations for `write`
and `edit` calls and denies `shell` calls whose raw command text references a
protected path in the pinned V2.4.2 runtime. Shell detection is conservative
text matching, not a parsed target list, so a shell command that merely reads a
protected path is also refused; use the `read` tool instead. It installs a
project-scoped session-binding adapter (native `ses_` identity, plus fork/child
parentage when the runtime reports it), and resolves an exact session from that
bound native ID through `OPENCODE_SESSION_ID`, so `/rig-wrap`, `/rig-handoff`,
and `/rig-session-name` run when `bin/rig session current --json` returns an
exact active record. It ships observation adapters for prompt/context,
compaction, and the durable end, but installs no lifecycle or compaction
injection/enforcement adapter and no commit-policy adapter; automatic wrap
obligations, subagent control, and global delivery remain gated, and it makes
no global-delivery claim. Claude Code and Codex hook,
settings, and native-session instructions below apply only when those providers
are selected and their adapters are active. Before a step that depends on a
provider lifecycle end, compaction, commit policy, or enforcement outside the
guarded pre-write routes, stop that step and report the unavailable capability;
never infer identity or enforcement. Git hooks still run when Git invokes them.
Use `bin/rig doctor --json` to inspect OpenCode project delivery.
"""


def guard_body(name: str, body: str) -> str:
    """Keep canonical workflow text while making its runtime limits explicit.

    No provider-specific entry gate: every session check lives in the canonical
    body (for example `/rig-wrap --checkpoint` requires an exact active record),
    and OpenCode now resolves that record from the bound native ID. Gating by
    command name here drifted from the adapters once and blocked work that did
    not need the gated capability (#932).
    """
    return OPEN_CODE_BOUNDARY + "\n" + body


# Canonical command bodies are written against Claude Code's artifact paths.
# A provider artifact that keeps a `.claude/commands/...` reference sends that
# provider's agent to a path the install never creates, so rewrite it to the
# provider's own artifact. Installer-template paths (`templates/project/...`)
# and the install's Claude global layer (`~/.claude/...`) stay untouched: they
# name a real tree, not a project artifact this provider replaced.
#
# A skill inventory that classifies every provider's manifest entries must keep
# naming all artifact roots, so its matchers are left as written.
_COMMAND_REFERENCE = re.compile(r"\.claude/commands/(?P<rest>[^\s`'\"),]*)")
_MULTI_PROVIDER_LINE = re.compile(r"re\.(?:compile|fullmatch|match|search|sub)\(")
_UNREWRITTEN_PREFIXES = ("templates/project/", "$TEMPLATES/", "~/", "$HOME/")
_OPENCODE_COMMAND_ROOT = ".opencode/commands/"
# A block that operates on Claude's own install (inventory, diagnostics, real
# filesystem paths) names those paths as they are. It is gated on the Claude
# target and is never an instruction to read a generated OpenCode artifact.
# marker_blocks validates the pairing and fence context before any line is
# rewritten, so a malformed block fails generation instead of protecting the
# rest of the file.


def _rewrite_reference(match: re.Match) -> str:
    """Map one `.claude/commands/` reference onto the OpenCode command."""
    if match.string[: match.start()].endswith(_UNREWRITTEN_PREFIXES):
        return match.group(0)
    rest = match.group("rest")
    trailing = ""
    if rest.endswith(".") and not rest.endswith(".md"):
        trailing, rest = ".", rest[:-1]  # a sentence period, not the path
    if rest == "*":
        return _OPENCODE_COMMAND_ROOT + "*"
    if rest == "*.md":
        return _OPENCODE_COMMAND_ROOT + "*.md"
    if rest.endswith(".md"):
        stem = rest[:-3]
    elif re.fullmatch(r"\$[A-Za-z_][A-Za-z0-9_]*", rest):
        # A loop variable may or may not carry the `.md` extension; strip it
        # conditionally so the mapped path is right either way.
        stem = "${" + rest[1:] + "%.md}"
    else:
        stem = rest
    if not stem:
        return _OPENCODE_COMMAND_ROOT
    return _OPENCODE_COMMAND_ROOT + stem + ".md" + trailing


def rewrite_command_paths(body: str, source: str = "input") -> str:
    """Point copied canonical text at this install's OpenCode commands."""
    protected = marker_block_lines(body, source)
    rendered = []
    for index, line in enumerate(body.split("\n")):
        if index in protected or _MULTI_PROVIDER_LINE.search(line):
            rendered.append(line)
            continue
        rendered.append(_COMMAND_REFERENCE.sub(_rewrite_reference, line))
    return "\n".join(rendered)

"""Capability boundary shared by generated OpenCode commands and skills."""

OPEN_CODE_BOUNDARY = """**OpenCode project delivery boundary (V2.4.2).** The Rig installs a
project-scoped pre-write guard that denies protected-path mutations for `write`
and `edit` calls and denies `shell` calls whose raw command text references a
protected path in the pinned V2.4.2 runtime. Shell detection is conservative
text matching, not a parsed target list, so a shell command that merely reads a
protected path is also refused; use the `read` tool instead. It does not
install an OpenCode lifecycle, session, compaction, or commit-policy adapter,
and it makes no global-delivery claim. Claude Code and Codex hook, settings,
and native-session instructions below apply only when those providers are
selected and their adapters are active. Before a step that depends on a
provider hook, an exact Rig session, a compaction/end event, or enforcement
outside the guarded pre-write routes, stop that step and report the unavailable
capability; never infer identity or enforcement. Git hooks still run when Git
invokes them. Use `bin/rig doctor --json` to inspect OpenCode project delivery.
"""

SESSION_REQUIRED = frozenset({
    "rig-connector-preflight", "rig-handoff", "rig-post-merge",
    "rig-session-name", "rig-wrap",
})

SESSION_ENTRY_GATE = """**Stop before starting this workflow in OpenCode.** It requires
an exact Rig session or provider lifecycle event, and The Rig does not install
an OpenCode session adapter. Do not read or write workflow state, run commands,
or infer a session from a process, title, branch, or transcript. Tell the user
that this workflow is unavailable in the OpenCode project delivery tier.
"""


def guard_body(name: str, body: str) -> str:
    """Keep canonical workflow text while making its runtime limits explicit."""
    gate = SESSION_ENTRY_GATE + "\n" if name in SESSION_REQUIRED else ""
    return gate + OPEN_CODE_BOUNDARY + "\n" + body

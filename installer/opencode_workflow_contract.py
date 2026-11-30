"""Capability boundary shared by generated OpenCode commands and skills."""

OPEN_CODE_BOUNDARY = """**OpenCode project delivery boundary (V2.4.2).** The Rig has not
installed an OpenCode lifecycle or protected-path hook adapter. Claude Code and
Codex hook, settings, and native-session instructions below apply only when
those providers are selected and their adapters are active. Before a step that
depends on a provider hook, an exact Rig session, compaction/end event, or
provider-side mutation denial, stop that step and report the unavailable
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

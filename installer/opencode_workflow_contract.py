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


def guard_body(body: str) -> str:
    """Keep canonical workflow text while making its runtime limits explicit."""
    return OPEN_CODE_BOUNDARY + "\n" + body

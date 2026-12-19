"""Capability boundary shared by generated OpenCode commands and skills.

Every delivery and denial claim in ``OPEN_CODE_BOUNDARY`` is composed from
``opencode-capabilities.json`` next to this module instead of being written by
hand. Each row is rendered from its own status/evidence: a delivered row emits
its ``boundary_delivery`` text and a gated row emits its ``boundary_denial`` text.
A row is delivered only while its evidence artifact exists, so removing an
adapter turns its sentence into a denial without a second edit.
``tests/test_opencode_claim_consistency.bats`` fails when the manifest and the
adapters (or the parity matrix, doctor text, preflight output, or docs)
disagree (#933).
"""

from __future__ import annotations

import json
import re
from pathlib import Path

from marker_blocks import marker_block_lines

MANIFEST_PATH = Path(__file__).resolve().parent / "opencode-capabilities.json"
SOURCE_ROOT = MANIFEST_PATH.parent.parent
DELIVERED = "delivered"
GATED = "gated"
PARTIAL = "partial"
KNOWN_STATUSES = {DELIVERED, GATED, PARTIAL}

# Rows whose delivered text composes the session sentence. Each is rendered from
# its own status, so deleting the binding adapter does not hide a delivered
# resolution path (#933 review).
SESSION_ORDER = ("binding", "resolution")
# Rows whose delivered text composes the observation sentence.
OBSERVATION_ORDER = ("prompt_context_observation", "compaction_observation", "end_observed")
# Rows whose denial is a consequence of an observation record not being consumed.
CONSUMPTION_ORDER = ("compaction_injection", "end_consumed", "subagent_control")
# Rows whose denial is a delivery gap independent of observation.
DELIVERY_ORDER = (
    "binding",
    "resolution",
    "prompt_context_observation",
    "compaction_observation",
    "end_observed",
    "wrap_command",
    "wrap_obligation",
    "global_delivery",
    "commit_policy",
)


def _evidence_path(evidence: str) -> Path:
    """Return the repo-relative evidence file named by ``path:line``."""
    path, separator, line = evidence.rpartition(":")
    if not separator or not path or not re.fullmatch(r"[0-9]+", line):
        raise ValueError(f"evidence must be path:line, got {evidence!r}")
    candidate = (SOURCE_ROOT / path).resolve()
    try:
        candidate.relative_to(SOURCE_ROOT.resolve())
    except ValueError as exc:
        raise ValueError(f"evidence escapes the Rig source tree: {evidence!r}") from exc
    return candidate


def evidence_exists(evidence: str) -> bool:
    """Whether the artifact that supports a claim is present in this checkout."""
    return _evidence_path(evidence).is_file()


def load_capabilities(path: Path = MANIFEST_PATH) -> dict[str, dict]:
    """Load and validate the capability rows, keyed by id."""
    data = json.loads(path.read_text(encoding="utf-8"))
    rows = data.get("capabilities")
    if not isinstance(rows, list) or not rows:
        raise ValueError(f"{path}: capabilities must be a nonempty list")
    loaded: dict[str, dict] = {}
    for row in rows:
        if not isinstance(row, dict):
            raise ValueError(f"{path}: every capability must be an object")
        capability = row.get("id")
        if not isinstance(capability, str) or not capability:
            raise ValueError(f"{path}: every capability needs an id")
        if capability in loaded:
            raise ValueError(f"{path}: duplicate capability {capability}")
        if row.get("status") not in KNOWN_STATUSES:
            raise ValueError(f"{path}: {capability} has unknown status {row.get('status')!r}")
        if not isinstance(row.get("evidence"), str):
            raise ValueError(f"{path}: {capability} needs path:line evidence")
        if not isinstance(row.get("reason"), str) or not row["reason"]:
            raise ValueError(f"{path}: {capability} needs a reason")
        if not isinstance(row.get("boundary_denial"), str) or not row["boundary_denial"]:
            raise ValueError(f"{path}: {capability} needs boundary_denial text")
        _evidence_path(row["evidence"])
        loaded[capability] = row
    return loaded


CAPABILITIES = load_capabilities()


def effective_capabilities() -> dict[str, dict]:
    """Capability rows with delivery downgraded when the evidence is absent.

    A manifest row that says ``delivered`` while its adapter is missing is a
    disagreement the consistency test must report, not a claim the boundary may
    repeat. The boundary fails closed: it denies until the artifact is back.
    """
    effective: dict[str, dict] = {}
    for capability, row in CAPABILITIES.items():
        status = row["status"]
        if status == DELIVERED and not evidence_exists(row["evidence"]):
            status = GATED
        effective[capability] = {**row, "effective_status": status}
    return effective


def _requires(capabilities: dict[str, dict], capability: str) -> bool:
    try:
        return capabilities[capability]["effective_status"] == DELIVERED
    except KeyError as exc:
        raise ValueError(f"manifest is missing the {capability} capability") from exc


def _denies(capabilities: dict[str, dict], capability: str) -> bool:
    try:
        return capabilities[capability]["effective_status"] != DELIVERED
    except KeyError as exc:
        raise ValueError(f"manifest is missing the {capability} capability") from exc


def _join(items: list[str]) -> str:
    """Join clauses so each denied claim stays distinct and readable."""
    if len(items) == 1:
        return items[0]
    if len(items) == 2:
        return items[0] + " and " + items[1]
    return "; ".join(items[:-1]) + "; and " + items[-1]


def compose_boundary(capabilities: dict[str, dict] | None = None) -> str:
    """Build the OpenCode boundary from each capability's own status."""
    capabilities = capabilities or effective_capabilities()
    paragraphs: list[str] = [
        "**OpenCode project delivery boundary (V2.4.2/V2.4.5/V2.4.6/V2.5.0).** The Rig installs a "
        "project-scoped pre-write guard that denies protected-path mutations for "
        "`write` and `edit` calls and denies `shell` calls whose raw command text "
        "references a protected path in the tested V2.4.2/V2.4.5/V2.4.6/V2.5.0 runtimes. Shell detection "
        "is conservative text matching, not a parsed target list, so a shell "
        "command that merely reads a protected path is also refused; use the "
        "`read` tool instead."
    ]

    session = [
        capabilities[capability]["boundary_delivery"]
        for capability in SESSION_ORDER
        if _requires(capabilities, capability)
    ]
    if session:
        paragraphs.append(" ".join(session))

    observed = [
        capabilities[capability]["boundary_delivery"]
        for capability in OBSERVATION_ORDER
        if _requires(capabilities, capability)
    ]
    if observed:
        paragraphs.append(
            "It also installs observation adapters that record "
            f"{', '.join(observed)} when their log sinks are enabled."
        )

    if _requires(capabilities, "wrap_command"):
        paragraphs.append(capabilities["wrap_command"]["boundary_delivery"])

    consumed = [
        capabilities[capability]["boundary_delivery"]
        for capability in CONSUMPTION_ORDER
        if _requires(capabilities, capability)
    ]
    if consumed:
        paragraphs.append(f"Those records are consumed: {_join(consumed)}.")
    unconsumed = [
        capabilities[capability]["boundary_denial"]
        for capability in CONSUMPTION_ORDER
        if _denies(capabilities, capability)
    ]
    if unconsumed:
        paragraphs.append(f"Those records are not consumed: {_join(unconsumed)}.")

    withheld = [
        capabilities[capability]["boundary_denial"]
        for capability in DELIVERY_ORDER
        if _denies(capabilities, capability)
    ]
    if withheld:
        paragraphs.append(
            "Beyond the guarded pre-write routes, the following are not delivered: "
            + _join(withheld) + "."
        )

    paragraphs.append(
        "Claude Code and Codex hook, settings, and native-session instructions "
        "below apply only when those providers are selected and their adapters "
        "are active. Before a step that depends on a provider lifecycle end, "
        "compaction injection, commit policy, or enforcement outside the guarded "
        "pre-write routes, stop that step and report the unavailable capability; "
        "never infer identity or enforcement. Git hooks still run when Git invokes "
        "them. Use `bin/rig doctor --json` to inspect OpenCode project delivery."
    )
    return "\n".join(paragraphs)


OPEN_CODE_BOUNDARY = compose_boundary()


def guard_body(name: str, body: str) -> str:
    """Keep canonical workflow text while making its runtime limits explicit.

    No provider-specific entry gate: every session check lives in the canonical
    body (for example `/rig-session-end --checkpoint` requires an exact active record),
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

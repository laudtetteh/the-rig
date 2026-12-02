#!/usr/bin/env python3
"""Generate Codex repository skills from selected Rig command templates."""

from __future__ import annotations

import argparse
import re
import shutil
from pathlib import Path
from typing import Optional


def rewrite_invocations(body: str, command_names: set[str]) -> str:
    """Rewrite only known Rig slash-command tokens to Codex skill invocations."""
    if not command_names:
        return body
    names = "|".join(sorted(map(re.escape, command_names), key=len, reverse=True))
    pattern = re.compile(rf"(?<![A-Za-z0-9_./-])/({names})(?![A-Za-z0-9_-])")
    return pattern.sub(r"$\1", body)


# Canonical command bodies are written against Claude Code's artifact paths.
# A copied body that keeps a `.claude/commands/...` reference sends a Codex
# agent to a path this install never creates, so rewrite it to the generated
# skill artifact. Installer-template paths (`templates/project/...`) and the
# global Claude layer (`~/.claude/...`) stay untouched: they name a real tree,
# not a project artifact Codex replaced. A skill inventory that classifies
# every provider's manifest entries keeps its matchers as written.
#
# This block is intentionally duplicated from opencode_workflow_contract.py
# rather than imported: installer/resolve-historical-base.py replays this file
# standalone at a historical tag, where a sibling module may not exist.
_COMMAND_REFERENCE = re.compile(
    r"\.claude/commands(?:/(?P<rest>[^\s`'\"),]*))?(?![A-Za-z0-9_.-])"
)
_MULTI_PROVIDER_LINE = re.compile(r"re\.(?:compile|fullmatch|match|search|sub)\(")
_UNREWRITTEN_PREFIXES = ("templates/project/", "$TEMPLATES/", "~/", "$HOME/")
_CODEX_COMMAND_ROOT = ".agents/skills/"
_CODEX_COMMAND_SUFFIX = "/references/command.md"
_DELETE_CONTEXT = re.compile(r"\bdelete\s+`?$", re.IGNORECASE)
_WRITTEN_REFERENCE = re.compile(
    r'^(?P<indent>\s*)RIG_WRITTEN_PATHS\+=\("'
    r'(?P<path>\.agents/skills/[^"]+)/references/command\.md"\)'
    r'(?P<tail>\s*)$',
    re.MULTILINE,
)


def _rewrite_codex_reference(match: re.Match) -> str:
    """Map one `.claude/commands/` reference onto the generated Codex skill."""
    before = match.string[: match.start()]
    if before.endswith(_UNREWRITTEN_PREFIXES):
        return match.group(0)
    rest = match.group("rest") or ""
    trailing = ""
    if rest.endswith(".") and not rest.endswith(".md"):
        trailing, rest = ".", rest[:-1]  # a sentence period, not the path
    if rest == "*":
        return _CODEX_COMMAND_ROOT + "*"
    if rest == "*.md":
        return _CODEX_COMMAND_ROOT + "*" + _CODEX_COMMAND_SUFFIX
    if rest.endswith(".md"):
        stem = rest[:-3]
        # A delete instruction must remove the whole generated skill: its
        # wrapper is as much a part of the install as the reference, so
        # pointing at the reference file alone would leave SKILL.md dangling.
        if _DELETE_CONTEXT.search(before):
            return _CODEX_COMMAND_ROOT + stem + "/" + trailing
    elif re.fullmatch(r"\$[A-Za-z_][A-Za-z0-9_]*", rest):
        # A loop variable may or may not carry the `.md` extension; strip it
        # conditionally so the mapped path is right either way.
        stem = "${" + rest[1:] + "%.md}"
    else:
        stem = rest
    if not stem:
        return _CODEX_COMMAND_ROOT
    return _CODEX_COMMAND_ROOT + stem + _CODEX_COMMAND_SUFFIX + trailing


def record_skill_wrappers(body: str) -> str:
    """Record the generated wrapper next to its reference in upgrade staging.

    A generated skill is two files. A canonical step that records the
    reference path for staging must record SKILL.md too, or an upgrade leaves
    the new wrapper unstaged.
    """
    def replace(match: re.Match) -> str:
        return (
            f'{match.group("indent")}RIG_WRITTEN_PATHS+=('
            f'"{match.group("path")}/references/command.md" '
            f'"{match.group("path")}/SKILL.md"){match.group("tail")}'
        )

    return _WRITTEN_REFERENCE.sub(replace, body)


def rewrite_command_paths(body: str) -> str:
    """Point copied canonical text at this install's Codex skill artifacts."""
    rendered = []
    for line in body.split("\n"):
        if _MULTI_PROVIDER_LINE.search(line):
            rendered.append(line)
            continue
        rendered.append(_COMMAND_REFERENCE.sub(_rewrite_codex_reference, line))
    return record_skill_wrappers("\n".join(rendered))


def copy_project_skills(output: Path, skills_source: Optional[Path]) -> None:
    """Copy complete Claude skill trees without flattening relative paths."""
    if skills_source is None or not skills_source.is_dir():
        return
    for source in sorted(path for path in skills_source.rglob("*") if path.is_file()):
        destination = output / source.relative_to(skills_source)
        if destination.exists():
            raise ValueError(f"Codex skill collision: {destination.relative_to(output)}")
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, destination)


def generate_global_skills(output: Path, source: Optional[Path]) -> None:
    """Convert legacy flat global Rig skills into Codex user skills."""
    if source is None or not source.is_dir():
        return
    for path in sorted(source.glob("*.md")):
        destination = output / path.stem / "SKILL.md"
        destination.parent.mkdir(parents=True, exist_ok=True)
        body = path.read_text().replace(
            f"~/.claude/skills/{path.name}", f"~/.agents/skills/{path.stem}/SKILL.md"
        )
        destination.write_text(
            "---\n"
            f"name: {path.stem}\n"
            f"description: Apply The Rig {path.stem} workflow.\n"
            "---\n\n"
            + body
        )


def generate(
    output: Path, sources: list[Path], base_branch: str, skills_source: Optional[Path]
) -> None:
    all_commands = {path.stem for path in sources[0].parent.glob("*.md")} if sources else set()
    for source in sources:
        name = source.stem
        skill_dir = output / name
        references = skill_dir / "references"
        references.mkdir(parents=True, exist_ok=True)

        body = source.read_text()
        body = body.replace("[BASE_BRANCH]", base_branch)
        body = rewrite_command_paths(body)
        body = rewrite_invocations(body, all_commands)
        (references / "command.md").write_text(body)

        skill = (
            "---\n"
            f"name: {name}\n"
            f"description: Run The Rig {name} workflow for this repository.\n"
            "---\n\n"
            f"# {name}\n\n"
            "Follow the complete workflow in [the command reference](references/command.md).\n"
        )
        (skill_dir / "SKILL.md").write_text(skill)
    copy_project_skills(output, skills_source)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--base-branch", required=True)
    parser.add_argument("--skills-source", type=Path)
    parser.add_argument("--global-skills-source", type=Path)
    parser.add_argument("sources", nargs="*", type=Path)
    args = parser.parse_args()
    generate(args.output, args.sources, args.base_branch, args.skills_source)
    generate_global_skills(args.output, args.global_skills_source)


if __name__ == "__main__":
    main()

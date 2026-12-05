#!/usr/bin/env python3
"""Render project OpenCode skills from canonical Rig command templates.

The caller stages this output under `.opencode/skills/`, the project root
exercised by the pinned OpenCode 2.4.2 invocation fixture. The installer must
record these staged files as OpenCode-owned generated artifacts with their own
manifest entries. Existing `.agents/skills/` entries remain Codex-owned; a
future shared tree needs explicit consumer-aware provenance and migration.
"""

from __future__ import annotations

import argparse
import os
import re
from pathlib import Path
from typing import Optional

from opencode_workflow_contract import guard_body, rewrite_command_paths


NAME = re.compile(r"rig-[a-z0-9]+(?:-[a-z0-9]+)*\Z")
SHELL_BLOCK = re.compile(r"![ \t]*`")


def upstream_repo() -> Optional[str]:
    """Return the single-source upstream slug, or None when unavailable.

    See generate-codex-skills.py: the sibling file is the normal source,
    RIG_UPSTREAM_REPO covers historical replay, and an absent value leaves a
    pre-#887 template untouched.
    """
    value = os.environ.get("RIG_UPSTREAM_REPO", "").strip()
    if value:
        return value
    try:
        text = (Path(__file__).resolve().parent / "upstream-repo.txt").read_text(
            encoding="utf-8")
    except OSError:
        return None
    values = [line.strip() for line in text.splitlines()
              if line.strip() and not line.lstrip().startswith("#")]
    return values[0] if len(values) == 1 else None


def generate(output: Path, sources: list[Path], base_branch: str) -> None:
    """Write deterministic, self-contained skills into an empty staging root."""
    if not base_branch or "\n" in base_branch or "\r" in base_branch:
        raise ValueError("base branch must be a nonempty single line")
    if not sources:
        raise ValueError("at least one Rig command source is required")
    if output.is_symlink() or (output.exists() and not output.is_dir()):
        raise ValueError("output must be a real directory")
    if output.exists() and any(output.iterdir()):
        raise ValueError("output staging directory must be empty")

    rendered: dict[str, str] = {}
    for source in sources:
        name = source.stem
        if not NAME.fullmatch(name):
            raise ValueError(f"invalid Rig skill name: {name}")
        if name in rendered:
            raise ValueError(f"duplicate Rig skill name: {name}")
        if source.is_symlink() or not source.is_file():
            raise ValueError(f"command source must be a regular file: {source}")
        body = source.read_text(encoding="utf-8").replace("[BASE_BRANCH]", base_branch)
        repo = upstream_repo()
        if repo:
            body = body.replace("[UPSTREAM_REPO]", repo)
        body = rewrite_command_paths(body, f".claude/commands/{name}.md")
        if not body.strip():
            raise ValueError(f"empty Rig command source: {source}")
        if SHELL_BLOCK.search(body):
            raise ValueError(f"OpenCode shell block in Rig skill source: {source}")
        rendered[name] = (
            "---\n"
            f"name: {name}\n"
            f"description: Run The Rig {name} workflow for this repository.\n"
            "---\n\n"
            + guard_body(name, body.rstrip("\n"))
            + "\n"
        )

    output.mkdir(parents=True, exist_ok=True)
    for name, content in sorted(rendered.items()):
        skill_dir = output / name
        skill_dir.mkdir()
        (skill_dir / "SKILL.md").write_text(content, encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--base-branch", required=True)
    parser.add_argument("sources", nargs="+", type=Path)
    args = parser.parse_args()
    generate(args.output, args.sources, args.base_branch)


if __name__ == "__main__":
    main()

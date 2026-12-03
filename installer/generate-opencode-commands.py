#!/usr/bin/env python3
"""Render project OpenCode commands from canonical Rig command Markdown."""

from __future__ import annotations

import argparse
import re
from pathlib import Path

from opencode_workflow_contract import guard_body, rewrite_command_paths


NAME = re.compile(r"rig-[a-z0-9]+(?:-[a-z0-9]+)*\Z")
SHELL_BLOCK = re.compile(r"![ \t]*`")
ARG_TEMPLATE = re.compile(r"\{\{\s*args\s*\}\}|\$ARGUMENTS\b", re.IGNORECASE)
POSITIONAL = re.compile(r"\$([1-9])\b")
MULTI_DIGIT_POSITIONAL = re.compile(r"\$[0-9]{2,}")
BARE_POSITIONAL = re.compile(r"\$[0-9]")


def reserved_names(path: Path | None) -> set[str]:
    if path is None:
        return {"init"}  # Observed in the pinned V2.4.2 fixture.
    return {
        line.strip().split("#", 1)[0].strip()
        for line in path.read_text(encoding="utf-8").splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    }


def render(source: Path, base_branch: str, reserved: set[str]) -> tuple[str, str]:
    name = source.stem
    if not NAME.fullmatch(name) or name in reserved:
        raise ValueError(f"unsafe or reserved OpenCode command name: {name}")
    body = source.read_text(encoding="utf-8")
    if SHELL_BLOCK.search(body):
        raise ValueError(f"OpenCode shell block refused in {source}")
    if ARG_TEMPLATE.search(body) or MULTI_DIGIT_POSITIONAL.search(body):
        raise ValueError(f"OpenCode argument expansion refused in {source}")
    # Preserve Bash positional-argument semantics in examples without exposing
    # a bare $1 token to a provider template expander. Bare $0 is refused:
    # rewriting awk's current-record $0 to ${0} breaks the awk program.
    body = POSITIONAL.sub(lambda match: "${" + match.group(1) + "}", body)
    body = body.replace("[BASE_BRANCH]", base_branch)
    body = rewrite_command_paths(body, f".claude/commands/{name}.md")
    if SHELL_BLOCK.search(body) or ARG_TEMPLATE.search(body) or BARE_POSITIONAL.search(body):
        raise ValueError(f"unsafe rendered OpenCode template in {source}")
    return name, (
        "---\n"
        f"description: Run The Rig {name} workflow for this repository.\n"
        "---\n\n"
        + guard_body(name, body.rstrip()) + "\n"
    )


def generate(output: Path, sources: list[Path], base_branch: str,
             reserved: set[str]) -> None:
    if output.exists():
        raise ValueError(f"OpenCode command output already exists: {output}")
    if not sources:
        raise ValueError("at least one canonical Rig command is required")
    rendered: dict[str, str] = {}
    for source in sources:
        if not source.is_file() or source.suffix != ".md":
            raise ValueError(f"canonical Rig command is missing: {source}")
        name, content = render(source, base_branch, reserved)
        if name in rendered:
            raise ValueError(f"duplicate OpenCode command name: {name}")
        rendered[name] = content
    output.mkdir(parents=True)
    for name, content in sorted(rendered.items()):
        (output / f"{name}.md").write_text(content, encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--base-branch", required=True)
    parser.add_argument("--reserved-names", type=Path)
    parser.add_argument("sources", nargs="+", type=Path)
    args = parser.parse_args()
    generate(args.output, args.sources, args.base_branch,
             reserved_names(args.reserved_names))


if __name__ == "__main__":
    main()

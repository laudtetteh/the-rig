#!/usr/bin/env python3
"""Read and write the managed Rig pointer block for the Codex global brain.

The Codex global instruction root (`$CODEX_HOME`, default `~/.codex`) holds a
user-owned `AGENTS.md`. The Rig owns exactly one marked block inside it; every
byte outside that block belongs to the user and is never rewritten. The block
points at the Rig-owned brain under the Codex global root (`rig/global.md`) and
its `rig-rules/` directory.

Contract (#828 slice 2):

* absent markers        -> append, separated by one blank line, preserving the
                           file's existing final-newline state
* exactly one balanced  -> replace inclusively; bytes outside are untouched
* duplicate, unbalanced,
  or out-of-order       -> refuse, leave the file untouched, exit non-zero

`plan` never writes the destination. It validates, renders the new content to
`--output`, and prints `changed` or `unchanged`. The caller takes the backup
through the installer's normal write guard and then renames the temp file into
place.
"""
import argparse
import os
import pathlib
import re
import stat
import sys

START = "<!-- rig:global-brain:start -->"
END = "<!-- rig:global-brain:end -->"
# A stable identifier carried by the brain template and repeated in the block.
# The live Codex proof test finds it in `codex debug prompt-input` output.
MARKER = "RIG_GLOBAL_BRAIN_MARKER_828"


class Refusal(ValueError):
    """A marker layout the installer must not guess at."""


def read_target(path):
    try:
        return path.read_bytes().decode("utf-8")
    except FileNotFoundError:
        return None
    except IsADirectoryError as exc:
        raise Refusal(f"{path}: is a directory, not the user's instruction file") from exc
    except UnicodeDecodeError as exc:
        raise Refusal(f"{path}: not valid UTF-8 ({exc}); refusing to rewrite it") from exc


def marker_layout(text, path):
    """Return `absent` or `present`, or raise Refusal for an unsafe layout."""
    starts = [match.start() for match in re.finditer(re.escape(START), text)]
    ends = [match.start() for match in re.finditer(re.escape(END), text)]
    if not starts and not ends:
        return "absent"
    if len(starts) != 1 or len(ends) != 1:
        raise Refusal(
            f"{path}: expected exactly one balanced {START} ... {END} pair, "
            f"found {len(starts)} start and {len(ends)} end marker(s)")
    if starts[0] > ends[0]:
        raise Refusal(f"{path}: {END} appears before {START}; refusing to guess")
    return "present"


def render_block(brain, rules_dir, eol="\n"):
    return eol.join([
        START,
        "## The Rig global brain — read this first",
        "",
        "Before following any other instruction in this file, read the Rig global brain at:",
        f"`{brain}`",
        "",
        f"Its on-demand rules are under `{rules_dir}`.",
        "",
        f"Brain marker: {MARKER}",
        END,
    ])


def plan(target, brain, rules_dir):
    existing = read_target(target)
    eol = "\r\n" if existing and "\r\n" in existing else "\n"
    block = render_block(brain, rules_dir, eol)
    if existing is None:
        return block
    if marker_layout(existing, target) == "present":
        start = existing.index(START)
        end = existing.index(END) + len(END)
        return existing[:start] + block + existing[end:]

    ends_with_newline = existing.endswith("\n")
    if not existing:
        separator = ""
    elif existing.endswith(eol + eol):
        # Already one blank line before the append point; never rewrite bytes
        # above it to force a different count.
        separator = ""
    elif existing.endswith(eol):
        separator = eol
    else:
        separator = eol + eol
    rendered = existing + separator + block + (eol if ends_with_newline else "")
    return rendered


def write_output(path, text, target):
    mode = 0o644
    try:
        mode = stat.S_IMODE(target.stat().st_mode)
    except OSError:
        pass
    path.write_text(text, encoding="utf-8")
    os.chmod(path, mode)


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)

    check = sub.add_parser("check", help="validate the marker layout without writing")
    check.add_argument("--file", required=True, type=pathlib.Path)

    plan_parser = sub.add_parser("plan", help="validate and render the next content")
    plan_parser.add_argument("--file", required=True, type=pathlib.Path)
    plan_parser.add_argument("--brain", required=True, type=pathlib.Path)
    plan_parser.add_argument("--rules-dir", required=True, type=pathlib.Path)
    plan_parser.add_argument("--output", required=True, type=pathlib.Path)

    args = parser.parse_args()
    try:
        if args.command == "check":
            existing = read_target(args.file)
            print("absent" if existing is None else marker_layout(existing, args.file))
            return 0

        rendered = plan(args.file, args.brain, args.rules_dir)
        original = read_target(args.file)
        status = "unchanged" if original == rendered else "changed"
        write_output(args.output, rendered, args.file)
        print(status)
        return 0
    except Refusal as exc:
        print(str(exc), file=sys.stderr)
        return 2
    except OSError as exc:
        print(f"{args.file}: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Validate installer/settings-registry.tsv against the shipped project layer.

Issue #823. Each subcommand prints one problem per line and exits 1 when it
finds any. tests/test_settings_registry.bats runs one subcommand per bats test
so a failure names the invariant that broke.

    settings-registry-check.py <repo-root> shape|documented|undocumented|
        consumers|defaults|enums|probes|retired
"""

import re
import sys
from pathlib import Path

REGISTRY = "installer/settings-registry.tsv"
DOCS = "docs/customizing.md"
HOW_IT_WORKS = "docs/how-it-works.md"
SCAFFOLD = "templates/project/CLAUDE.md"
COLUMNS = ("key", "layer", "documented_default", "consumer_kind",
           "consumers", "probe_test")
LAYERS = ("project", "global")
KINDS = ("code", "guidance")
UNSET = "-"
DOC_UNSET = "*(unset)*"
BASE_PLACEHOLDER = "[BASE_BRANCH]"
INSTALLER_DEFAULT_BASE = "main"
RETIRED = "transcript-retention-days"


def registry_rows(root):
    """Return the parsed registry as a list of dicts, preserving order."""
    path = root / REGISTRY
    rows = []
    header_seen = False
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        cells = line.split("\t")
        if not header_seen:
            if tuple(cells) != COLUMNS:
                raise SystemExit(
                    f"{REGISTRY}:{number}: header must be {chr(9).join(COLUMNS)}"
                )
            header_seen = True
            continue
        if len(cells) != len(COLUMNS):
            raise SystemExit(
                f"{REGISTRY}:{number}: expected {len(COLUMNS)} tab-separated "
                f"columns, got {len(cells)}"
            )
        rows.append(dict(zip(COLUMNS, (cell.strip() for cell in cells))))
    if not header_seen:
        raise SystemExit(f"{REGISTRY}: missing header row")
    return rows


def documented_rows(root):
    """Parse the quick-reference table into key -> {default, values}."""
    text = (root / DOCS).read_text(encoding="utf-8")
    try:
        section = text.split("## Project settings (quick reference)", 1)[1]
    except IndexError:
        raise SystemExit(f"{DOCS}: missing '## Project settings (quick reference)'")
    section = re.split(r"\n## ", section, 1)[0]
    rows = {}
    for line in section.splitlines():
        if not line.startswith("|"):
            continue
        cells = [cell.strip() for cell in line.strip().strip("|").split("|")]
        if len(cells) < 3:
            continue
        key_match = re.fullmatch(r"`([a-z][a-z0-9-]*):`", cells[0])
        if not key_match:
            continue
        key = key_match.group(1)
        default = cells[1].strip("`")
        if cells[1] == DOC_UNSET:
            default = UNSET
        values = re.findall(r"`([^`]+)`", cells[2])
        rows[key] = {"default": default, "values": values}
    return rows


def how_it_works_keys(root):
    """Return settings named in the how-it-works settings table.

    Any `| `key:` |` row in the file counts: the table is a second complete
    copy of the settings documentation, so a key added only there must not
    escape the registry gate.
    """
    pattern = re.compile(r"^\|\s*`([a-z][a-z0-9-]*):`\s*\|")
    keys = set()
    for line in (root / HOW_IT_WORKS).read_text(encoding="utf-8").splitlines():
        match = pattern.match(line)
        if match:
            keys.add(match.group(1))
    return keys


def scaffold_values(root):
    """Return the uncommented settings a new install ships.

    Only fenced blocks count: prose can start a line with a word that looks like
    a setting (for example the tracker preset sentence), and that is not a
    declaration a project inherits.
    """
    values = {}
    in_fence = False
    for line in (root / SCAFFOLD).read_text(encoding="utf-8").splitlines():
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if not in_fence:
            continue
        match = re.match(r"^([a-z][a-z0-9-]*):[ \t]*(.*)$", line)
        if not match:
            continue
        key, raw = match.group(1), match.group(2)
        raw = re.split(r"\s+#", raw, 1)[0].strip().strip('"').strip("'")
        if key not in values:
            values[key] = raw or UNSET
    return values


def consumer_files(root, row):
    return [root / path for path in row["consumers"].split(",") if path]


def inline_default(root, row):
    """Return the --default a bin/rig-config call passes for this key, if any."""
    key = re.escape(row["key"])
    call = re.compile(
        r"rig-config.{0,240}?\bget\b.{0,240}?" + key + r".{0,120}?--default\s+"
        r"(?:\"([^\"]*)\"|'([^']*)'|(\S+))",
        re.S,
    )
    for path in consumer_files(root, row):
        text = path.read_text(encoding="utf-8")
        match = call.search(text)
        if match:
            value = next(group for group in match.groups() if group is not None)
            return value or UNSET
    return None


def check_shape(root, rows):
    problems = []
    keys = [row["key"] for row in rows]
    for key in sorted({key for key in keys if keys.count(key) > 1}):
        problems.append(f"{REGISTRY}: duplicate key row: {key}")
    for row in rows:
        if row["layer"] not in LAYERS:
            problems.append(f"{row['key']}: layer must be one of {', '.join(LAYERS)}")
        if row["consumer_kind"] not in KINDS:
            problems.append(
                f"{row['key']}: consumer_kind must be one of {', '.join(KINDS)}")
        if not row["consumers"]:
            problems.append(f"{row['key']}: no consumer named")
        if not row["probe_test"]:
            problems.append(f"{row['key']}: no probe test named")
    return problems


def check_documented(root, rows):
    documented = documented_rows(root)
    registered = {row["key"] for row in rows}
    problems = [f"{key}: documented in {DOCS} but missing from {REGISTRY}"
                for key in sorted(set(documented) - registered)]
    problems += [
        f"{key}: documented in {HOW_IT_WORKS} but missing from {REGISTRY}"
        for key in sorted(how_it_works_keys(root) - registered)]
    problems += [
        f"{key}: shipped in {SCAFFOLD} but missing from {REGISTRY}"
        for key in sorted(set(scaffold_values(root)) - registered)]
    return problems


def check_undocumented(root, rows):
    documented = documented_rows(root)
    return [f"{row['key']}: in {REGISTRY} but missing from {DOCS} quick reference"
            for row in rows if row["key"] not in documented]


def check_consumers(root, rows):
    problems = []
    for row in rows:
        for path in consumer_files(root, row):
            if not path.is_file():
                problems.append(f"{row['key']}: consumer does not exist: {path}")
                continue
            if row["key"] not in path.read_text(encoding="utf-8"):
                problems.append(
                    f"{row['key']}: consumer never names the setting: {path}")
    return problems


def check_defaults(root, rows):
    documented = documented_rows(root)
    scaffold = scaffold_values(root)
    problems = []
    for row in rows:
        key = row["key"]
        if key not in documented:
            problems.append(f"{key}: missing from {DOCS} quick reference")
            continue
        doc_default = documented[key]["default"]
        if doc_default != row["documented_default"]:
            problems.append(
                f"{key}: quick-reference default {doc_default!r} disagrees with "
                f"registry {row['documented_default']!r}")
        scaffolded = scaffold.get(key)
        if scaffolded is not None:
            if scaffolded == BASE_PLACEHOLDER:
                scaffolded = INSTALLER_DEFAULT_BASE
            if scaffolded != row["documented_default"]:
                problems.append(
                    f"{key}: scaffold ships {scaffolded!r} but registry says "
                    f"{row['documented_default']!r}")
        elif row["documented_default"] != UNSET:
            problems.append(
                f"{key}: {SCAFFOLD} has no uncommented {key}: line, so the "
                f"documented default must be {UNSET!r}")
        reader_default = inline_default(root, row)
        if reader_default is not None and reader_default != row["documented_default"]:
            problems.append(
                f"{key}: consumer --default {reader_default!r} disagrees with "
                f"registry {row['documented_default']!r}")
    return problems


def check_enums(root, rows):
    documented = documented_rows(root)
    problems = []
    for row in rows:
        if row["key"] not in documented:
            problems.append(f"{row['key']}: missing from {DOCS} quick reference")
            continue
        values = documented[row["key"]]["values"]
        if not values:
            continue
        text = "\n".join(
            path.read_text(encoding="utf-8") for path in consumer_files(root, row)
            if path.is_file())
        for value in values:
            if value not in text:
                problems.append(
                    f"{row['key']}: documented value {value!r} appears in no "
                    f"consumer as a --choices entry or case arm")
    return problems


def check_probes(root, rows):
    problems = []
    for row in rows:
        if "::" not in row["probe_test"]:
            problems.append(
                f"{row['key']}: probe must be path::test title, got "
                f"{row['probe_test']!r}")
            continue
        path_text, title = row["probe_test"].split("::", 1)
        path = root / path_text
        if not path.is_file():
            problems.append(f"{row['key']}: probe file does not exist: {path_text}")
            continue
        if f'@test "{title}"' not in path.read_text(encoding="utf-8"):
            problems.append(
                f"{row['key']}: {path_text} has no @test \"{title}\"")
    return problems


def live_text(path):
    text = path.read_text(encoding="utf-8")
    return re.sub(r"<!--.*?-->", "", text, flags=re.S)


def check_retired(root, rows):
    problems = []
    if RETIRED in {row["key"] for row in rows}:
        problems.append(f"{REGISTRY}: {RETIRED} is retired and must not have a row")
    live_scaffold = live_text(root / SCAFFOLD)
    if RETIRED in live_scaffold:
        problems.append(
            f"{SCAFFOLD}: {RETIRED} is still documented as a working setting")
    wrap = root / "templates/project/.claude/commands/rig-session-end.md"
    if RETIRED in wrap.read_text(encoding="utf-8"):
        problems.append(
            f"{wrap.relative_to(root)}: {RETIRED} is still read by the wrap flow")
    for number, line in enumerate(
            (root / DOCS).read_text(encoding="utf-8").splitlines(), 1):
        if RETIRED in line and "retired" not in line.lower():
            problems.append(
                f"{DOCS}:{number}: {RETIRED} may only be mentioned as retired")
    return problems


CHECKS = {
    "shape": check_shape,
    "documented": check_documented,
    "undocumented": check_undocumented,
    "consumers": check_consumers,
    "defaults": check_defaults,
    "enums": check_enums,
    "probes": check_probes,
    "retired": check_retired,
}


def main():
    if len(sys.argv) != 3 or sys.argv[2] not in CHECKS:
        raise SystemExit(__doc__)
    root = Path(sys.argv[1]).resolve()
    problems = CHECKS[sys.argv[2]](root, registry_rows(root))
    if problems:
        print("\n".join(problems))
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

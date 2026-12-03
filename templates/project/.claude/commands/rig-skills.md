# Command: /rig-skills

Print an inventory of the skills The Rig provides in this install, with a short
purpose, the source scope (project or global), and which selected provider has
each one installed. Read-only — no writes, no side effects.

## What this does

Lists only Rig-provided skills: project commands and their generated provider
mirrors, plus global personal skills and the global upgrade command. It reads the
install manifest(s) — never filenames alone — so it reports what is actually
installed, marks opt-in components, and never duplicates a user, plugin, or
provider-native skill. If the inventory cannot be read, it says so instead of
guessing.

Invocation differs by provider: Claude Code `/rig-skills`, Codex `$rig-skills`,
and the generated OpenCode `rig-skills` project command/skill. All three render
from this one source.

## Step 1 — Resolve the inventory sources

Run this from the project root:

```bash
REPO="$(git rev-parse --show-toplevel)"
RIG_DIR="$(python3 "$REPO/bin/rig-path.py" "$REPO")"
```

The script reads the project install manifest (`$RIG_DIR/memory/.rig-manifest`)
and, when present, the global Claude and Codex manifests under the resolved
provider roots (`CLAUDE_CONFIG_DIR`, default `~/.claude`; `CODEX_HOME`, default
`~/.agents`).

## Step 2 — Compute the inventory

Run the inventory script, then present its output verbatim:

```bash
python3 - "$REPO" "$RIG_DIR" <<'PY'
# rig-skills-inventory:start
import json, os, pathlib, re, sys

argv = [a for a in sys.argv[1:]]
json_out = "--json" in argv
paths = [a for a in argv if a != "--json"]
if len(paths) != 2:
    print("usage: rig-skills REPO RIG_DIR [--json]", file=sys.stderr)
    sys.exit(2)
repo, rig = (pathlib.Path(p) for p in paths)
home = pathlib.Path(os.path.expanduser("~"))

# Provider configuration roots (#706/#852). CLAUDE_CONFIG_DIR and CODEX_HOME
# relocate the global manifests and skill trees; unset keeps the historical
# location. Resolve exactly as install.sh and bin/rig doctor do.
def provider_root(variable, fallback):
    value = os.environ.get(variable, "").strip().rstrip("/")
    return pathlib.Path(os.path.expanduser(value)) if value else home / fallback

claude_global_root = provider_root("CLAUDE_CONFIG_DIR", ".claude")
codex_global_root = provider_root("CODEX_HOME", ".agents")

OPT_IN_COMPONENTS = {
    "feature-docs": {"rig-doc-feature", "rig-doc-list", "rig-feature-context", "rig-refresh-feature-doc"},
    "contribute": {"rig-gaps", "rig-propose"},
}
FLAG = {"feature-docs": "--feature-docs", "contribute": "--contribute"}


def read_manifest(path):
    p = pathlib.Path(path)
    if p.is_symlink() or not p.is_file():
        return None
    try:
        text = p.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return None
    entries = set()
    for line in text.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        match = re.fullmatch(r"[0-9a-fA-F]{64}  (.+)", line)
        if not match or match.group(1) in entries:
            return None
        entries.add(match.group(1))
    return entries


def read_file(path):
    p = pathlib.Path(path)
    if p.is_symlink() or not p.is_file():
        return None
    try:
        return p.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return None


def first_purpose(text):
    lines = text.splitlines()
    i = 0
    front = {}
    if lines and lines[0].strip() == "---":
        i = 1
        while i < len(lines) and lines[i].strip() != "---":
            key, sep, value = lines[i].partition(":")
            if sep:
                front[key.strip().lower()] = value.strip()
            i += 1
        i += 1
    # Generated global skills carry the canonical purpose in frontmatter; prefer
    # it over the body, which starts with a heading and a blockquote.
    if front.get("description"):
        return front["description"]
    # Skip blank lines, headings, and blockquotes before the body text. A single
    # heading skip was not enough: after frontmatter the next line is blank, so
    # the heading test never fired and every global row lost its purpose.
    while i < len(lines):
        stripped = lines[i].strip()
        if not stripped or stripped.startswith("#") or stripped.startswith(">"):
            i += 1
            continue
        break
    out = []
    while i < len(lines):
        stripped = lines[i].strip()
        if not stripped or stripped.startswith("#") or stripped.startswith(">"):
            break
        out.append(stripped)
        i += 1
    return " ".join(out) or None


project_entries = read_manifest(rig / "memory" / ".rig-manifest")
if project_entries is None:
    result = {"ok": False, "error": "project install manifest is missing or unreadable"}
    if json_out:
        print(json.dumps(result, separators=(",", ":")))
    else:
        print("Rig skill inventory unavailable: " + result["error"])
    sys.exit(2)

global_claude = read_manifest(claude_global_root / ".rig-global-manifest")
global_codex = read_manifest(codex_global_root / ".rig-global-manifest")

skills = {}


def register(name, scope, provider):
    entry = skills.setdefault(name, {"scope": scope, "providers": set()})
    entry["providers"].add(provider)


for rel in project_entries:
    match = re.fullmatch(r"\.claude/commands/([a-z0-9-]+)\.md", rel)
    if match:
        register(match.group(1), "project", "claude")
        continue
    match = re.fullmatch(r"\.agents/skills/([a-z0-9-]+)/SKILL\.md", rel)
    if match:
        register(match.group(1), "project", "codex")
        continue
    match = re.fullmatch(r"\.opencode/commands/([a-z0-9-]+)\.md", rel)
    if match:
        register(match.group(1), "project", "opencode")
        continue
    match = re.fullmatch(r"\.opencode/skills/([a-z0-9-]+)/SKILL\.md", rel)
    if match:
        register(match.group(1), "project", "opencode")
        continue

for rel in (global_claude or set()):
    match = re.fullmatch(r"skills/([a-z0-9-]+)/SKILL\.md", rel)
    if match:
        register(match.group(1), "global", "claude")
        continue
    match = re.fullmatch(r"commands/([a-z0-9-]+)\.md", rel)
    if match:
        register(match.group(1), "global", "claude")
        continue

for rel in (global_codex or set()):
    # A relocated CODEX_HOME records "skills/<name>/SKILL.md" from the root; the
    # historical default records the root-relative ".agents/skills/..." form.
    match = re.fullmatch(r"(?:\.agents/)?skills/([a-z0-9-]+)/SKILL\.md", rel)
    if match:
        register(match.group(1), "global", "codex")
        continue


def purpose_for(name, scope, providers):
    if scope == "project":
        candidates = [
            repo / ".claude" / "commands" / (name + ".md"),
            repo / ".agents" / "skills" / name / "references" / "command.md",
            repo / ".opencode" / "commands" / (name + ".md"),
        ]
    else:
        candidates = []
        if "claude" in providers:
            candidates.append(claude_global_root / "skills" / name / "SKILL.md")
            candidates.append(claude_global_root / "commands" / (name + ".md"))
        if "codex" in providers:
            candidates.append(codex_global_root / "skills" / name / "SKILL.md")
    for path in candidates:
        text = read_file(path)
        if text is None:
            continue
        purpose = first_purpose(text)
        if purpose:
            return purpose
    return None


items = []
for name in sorted(skills):
    entry = skills[name]
    opt_in = next((c for c, names in OPT_IN_COMPONENTS.items() if name in names), None)
    providers = {
        "claude": "claude" in entry["providers"],
        "codex": "codex" in entry["providers"],
        "opencode": "opencode" in entry["providers"],
    }
    items.append({
        "name": name,
        "scope": entry["scope"],
        "purpose": purpose_for(name, entry["scope"], entry["providers"]),
        "opt_in": opt_in,
        "providers": providers,
    })

installed_names = set(skills)
not_installed = sorted(
    component for component, names in OPT_IN_COMPONENTS.items()
    if not (names & installed_names)
)

if not project_entries:
    result = {"ok": False, "error": "project install manifest records no Rig-owned entries"}
    if json_out:
        print(json.dumps(result, separators=(",", ":")))
    else:
        print("Rig skill inventory unavailable: " + result["error"])
    sys.exit(2)

result = {"ok": True, "skills": items, "opt_in_not_installed": not_installed}

if json_out:
    print(json.dumps(result, separators=(",", ":")))
else:
    lines = []
    if not items:
        lines.append("No Rig-provided skills are recorded in the install inventory.")
    else:
        lines.append("| Skill | Purpose | Scope | Claude | Codex | OpenCode |")
        lines.append("|---|---|---|---|---|---|")
        for item in items:
            providers = item["providers"]
            scope = item["scope"]
            if item["opt_in"]:
                scope += " · opt-in " + FLAG[item["opt_in"]]
            lines.append("| %s | %s | %s | %s | %s | %s |" % (
                item["name"],
                item["purpose"] or "(purpose unavailable)",
                scope,
                "✓" if providers["claude"] else "—",
                "✓" if providers["codex"] else "—",
                "✓" if providers["opencode"] else "—",
            ))
    if not_installed:
        lines.append("")
        lines.append("Opt-in components not installed: " + ", ".join(
            "%s (enable with %s)" % (component, FLAG[component]) for component in not_installed))
    print("\n".join(lines))
# rig-skills-inventory:end
PY
```

## Step 3 — Report

Present the table from Step 2, then add one line naming the providers that are
selected in this install (from `$RIG_DIR/install-targets.json` when present).
If the script exited because the manifest is missing or unreadable, report that
exactly — do not infer skills from filenames, and do not list user or plugin
skills. For the full command reference, use `/rig-help`; for the OpenCode
project-tier capability limits, run `bin/rig doctor --json`.

# Command: /rig-skills

Print an inventory of Rig-owned skill entries recorded in install manifests,
with purpose, source scope and path, provider targets recorded for each layer,
and whether each provider is currently selected there. Same-named project and
global entries appear as separate rows. This reports Rig install state, not
effective host selector visibility. Read-only — no writes, no side effects.

## What this does

Lists only Rig-provided skills: project commands and their generated provider
mirrors, plus global personal skills and the global upgrade command. It reads the
install manifest(s) — never filenames alone — so it reports what is actually
installed, marks opt-in components, and never includes a user, plugin, or
provider-native skill that is not recorded as Rig-owned. If the inventory cannot
be read, it says so instead of guessing.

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


def read_target_state(path, expected_layer, project_root=None):
    p = pathlib.Path(path)
    try:
        p.lstat()
    except FileNotFoundError:
        return {"status": "not_recorded", "agents": None}
    except OSError:
        return {"status": "unreadable", "agents": None}
    if p.is_symlink() or not p.is_file():
        return {"status": "unreadable", "agents": None}
    try:
        state = json.loads(p.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return {"status": "invalid", "agents": None}
    agents = state.get("agents") if isinstance(state, dict) else None
    provider_order = ("claude", "codex", "opencode")
    if (not isinstance(state, dict)
            or state.get("schema") != "https://the-rig.dev/schemas/install-targets/v1"
            or type(state.get("schema_version")) is not int
            or state.get("schema_version") != 1
            or state.get("layer") != expected_layer
            or not isinstance(agents, list)
            or any(agent not in provider_order for agent in agents)
            or len(agents) != len(set(agents))):
        return {"status": "invalid", "agents": None}
    if expected_layer == "project" and "project_root" in state:
        saved_root = state["project_root"]
        if (not isinstance(saved_root, str) or not pathlib.Path(saved_root).is_absolute()
                or os.path.realpath(saved_root) != os.path.realpath(project_root)):
            return {"status": "different_project", "agents": None}
    return {
        "status": "recorded",
        "agents": [agent for agent in provider_order if agent in agents],
    }


def read_optional_manifest(path, label, warnings):
    p = pathlib.Path(path)
    try:
        p.lstat()
    except FileNotFoundError:
        return set()
    except OSError:
        warnings.append(f"{label} manifest is unreadable: {p}")
        return set()
    entries = read_manifest(p)
    if entries is None:
        warnings.append(f"{label} manifest is unreadable or malformed: {p}")
        return set()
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

manifest_warnings = []
global_claude = read_optional_manifest(
    claude_global_root / ".rig-global-manifest", "Claude global", manifest_warnings)
global_codex = read_optional_manifest(
    codex_global_root / ".rig-global-manifest", "Codex global", manifest_warnings)
selected_targets = {
    "global": read_target_state(home / ".rig" / "install-targets.json", "global"),
    "project": read_target_state(rig / "install-targets.json", "project", repo),
}

skills = {}


def register(name, scope, provider, source_path):
    key = (scope, name)
    entry = skills.setdefault(key, {"providers": set(), "source_paths": {}})
    entry["providers"].add(provider)
    entry["source_paths"].setdefault(provider, set()).add(str(source_path))


for rel in project_entries:
    match = re.fullmatch(r"\.claude/commands/([a-z0-9-]+)\.md", rel)
    if match:
        register(match.group(1), "project", "claude", repo / rel)
        continue
    match = re.fullmatch(r"\.agents/skills/([a-z0-9-]+)/SKILL\.md", rel)
    if match:
        register(match.group(1), "project", "codex", repo / rel)
        continue
    match = re.fullmatch(r"\.opencode/commands/([a-z0-9-]+)\.md", rel)
    if match:
        register(match.group(1), "project", "opencode", repo / rel)
        continue
    match = re.fullmatch(r"\.opencode/skills/([a-z0-9-]+)/SKILL\.md", rel)
    if match:
        register(match.group(1), "project", "opencode", repo / rel)
        continue

for rel in (global_claude or set()):
    match = re.fullmatch(r"skills/([a-z0-9-]+)/SKILL\.md", rel)
    if match:
        register(match.group(1), "global", "claude", claude_global_root / rel)
        continue
    match = re.fullmatch(r"commands/([a-z0-9-]+)\.md", rel)
    if match:
        register(match.group(1), "global", "claude", claude_global_root / rel)
        continue

for rel in (global_codex or set()):
    # A relocated CODEX_HOME records "skills/<name>/SKILL.md" from the root; the
    # historical default records the root-relative ".agents/skills/..." form.
    match = re.fullmatch(r"(?:\.agents/)?skills/([a-z0-9-]+)/SKILL\.md", rel)
    if match:
        codex_rel = rel[len(".agents/"):] if rel.startswith(".agents/") else rel
        register(match.group(1), "global", "codex", codex_global_root / codex_rel)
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
for (scope, name), entry in sorted(skills.items(), key=lambda row: (row[0][1], row[0][0])):
    opt_in = next((c for c, names in OPT_IN_COMPONENTS.items() if name in names), None)
    providers = {
        "claude": "claude" in entry["providers"],
        "codex": "codex" in entry["providers"],
        "opencode": "opencode" in entry["providers"],
    }
    target_state = selected_targets[scope]
    selected = None if target_state["agents"] is None else {
        provider: provider in target_state["agents"] for provider in ("claude", "codex", "opencode")
    }
    items.append({
        "name": name,
        "scope": scope,
        "purpose": purpose_for(name, scope, entry["providers"]),
        "opt_in": opt_in,
        "providers": providers,
        "selected_providers": selected,
        "source_paths": {
            provider: sorted(paths) for provider, paths in sorted(entry["source_paths"].items())
        },
    })

installed_names = {name for _, name in skills}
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

scope_note = (
    "Hosts can discover multiple global/user and project skill roots; slash-command "
    "completion may be a separate list. Manifest providers show recorded files; "
    "selected providers show the current saved layer targets. Host-native visibility "
    "preferences are not inspected, so a listed file may be hidden by its host. "
    "Skipping a layer does not remove files installed by an earlier run."
)


def target_label(target):
    if target["status"] != "recorded":
        return "unknown (" + target["status"].replace("_", " ") + ")"
    return ",".join(target["agents"]) or "none"


result = {
    "ok": True,
    "skills": items,
    "opt_in_not_installed": not_installed,
    "scope_note": scope_note,
    "selected_targets": selected_targets,
    "warnings": manifest_warnings,
}

if json_out:
    print(json.dumps(result, separators=(",", ":")))
else:
    lines = []
    if not items:
        lines.append("No Rig-provided skills are recorded in the install inventory.")
    else:
        lines.append("| Skill | Purpose | Scope | Claude manifest | Codex manifest | OpenCode manifest | Selected here | Source paths |")
        lines.append("|---|---|---|---|---|---|---|---|")
        for item in items:
            providers = item["providers"]
            scope = item["scope"]
            if item["opt_in"]:
                scope += " · opt-in " + FLAG[item["opt_in"]]
            source_paths = "; ".join(
                "%s: %s" % (provider, path)
                for provider, paths in item["source_paths"].items() for path in paths
            )
            selected_providers = item["selected_providers"]
            selected_here = "unknown" if selected_providers is None else ",".join(
                provider for provider, selected in selected_providers.items() if selected
            ) or "none"
            lines.append("| %s | %s | %s | %s | %s | %s | %s | %s |" % (
                item["name"],
                item["purpose"] or "(purpose unavailable)",
                scope,
                "✓" if providers["claude"] else "—",
                "✓" if providers["codex"] else "—",
                "✓" if providers["opencode"] else "—",
                selected_here,
                source_paths,
            ))
    lines.append("")
    lines.append(scope_note)
    lines.append("Saved installer targets: global=%s; project=%s" % (
        target_label(selected_targets["global"]), target_label(selected_targets["project"])))
    for warning in manifest_warnings:
        lines.append("Warning: " + warning)
    if not_installed:
        lines.append("")
        lines.append("Opt-in components not installed: " + ", ".join(
            "%s (enable with %s)" % (component, FLAG[component]) for component in not_installed))
    print("\n".join(lines))
# rig-skills-inventory:end
PY
```

## Step 3 — Report

Present the table from Step 2 verbatim. It distinguishes manifest-recorded files
from each layer's saved provider selection. A selected provider may have no
recorded skill files, and an unselected provider may still have manifest-recorded
files from an earlier run. Host-native visibility preferences are not inspected;
do not claim a listed file appears in a host selector. If a manifest is unreadable
or malformed, report the exact warning and do not infer skills from filenames or
list user/plugin skills. For the full command reference, use `/rig-help`; for the
OpenCode project-tier capability limits, run `bin/rig doctor --json`.

#!/usr/bin/env python3
"""Validate The Rig's capability manifest and run allowlisted smoke checks."""
import argparse
import json
import os
import re
import sys

ALLOWED_TYPES = {"exists", "executable", "json-key", "command", "contains"}
ALLOWED_SMOKE_ROOTS = {"manifest", "instruction"}
ALLOWED_AGENTS = {"claude", "codex", "opencode"}
OPENCODE_SURFACES = {"Delivery", "Enforcement", "Identity", "Observation"}
# Every shipped OpenCode plugin is a surface adapter; a new file must be
# declared by a capability row before it can ship (#985).
OPENCODE_ADAPTER = re.compile(r"\.opencode/plugins/(rig-[a-z0-9-]+)\.ts$")


def _source_templates():
    """The repository templates directory, when this checker runs from source."""
    return os.path.normpath(os.path.join(
        os.path.dirname(os.path.abspath(__file__)), os.pardir, "templates", "project"))


def verify_opencode_surfaces(data):
    """Require one classed row per surface and a row for every shipped adapter."""
    surfaces = {}
    declared = set()
    opencode_rows = [capability for capability in data.get("capabilities", [])
                     if "opencode" in capability.get("agents", [])]
    if not opencode_rows:
        return
    for capability in opencode_rows:
        capability_class = capability.get("class") or capability.get("surface")
        if capability_class:
            surfaces.setdefault(capability_class, []).append(capability.get("id", "<unknown>"))
        for artifact in capability.get("artifacts", []):
            path = artifact.get("path") if isinstance(artifact, dict) else None
            match = OPENCODE_ADAPTER.fullmatch(path) if isinstance(path, str) else None
            if match:
                declared.add(match.group(1))
    # The surface requirement is skipped for a manifest that does not model
    # classes, but adapter coverage still runs: a shipped adapter must have a row.
    if surfaces:
        missing_surfaces = sorted(OPENCODE_SURFACES - surfaces.keys())
        if missing_surfaces:
            raise ValueError("OpenCode surface(s) have no capability row: " + ", ".join(missing_surfaces))
    plugins = os.path.join(_source_templates(), ".opencode", "plugins")
    if not os.path.isdir(plugins):
        return
    shipped = {name[:-3] for name in os.listdir(plugins)
               if name.startswith("rig-") and name.endswith(".ts")}
    undeclared = sorted(shipped - declared)
    if undeclared:
        raise ValueError("OpenCode adapter(s) ship without a manifest row: " + ", ".join(undeclared))


def load(path):
    try:
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
    except (OSError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot load capability manifest: {exc}") from exc
    if data.get("schema_version") != 1:
        raise ValueError("unsupported capability manifest schema_version")
    for capability in data.get("capabilities", []):
        if not isinstance(capability, dict):
            raise ValueError("capability entries must be objects")
        agents = capability.get("agents", [])
        if not isinstance(agents, list) or any(not isinstance(agent, str) or agent not in ALLOWED_AGENTS for agent in agents):
            raise ValueError(f"invalid agent list in capability {capability.get('id', '<unknown>')}")
        for smoke in capability.get("smoke", []):
            if smoke.get("type") not in ALLOWED_TYPES:
                raise ValueError(f"unknown smoke type: {smoke.get('type')}")
            if smoke.get("type") == "contains":
                needle = smoke.get("contains")
                if not isinstance(needle, str) or not needle:
                    raise ValueError(f"contains smoke {smoke.get('id', '<unknown>')} needs a non-empty contains string")
            if smoke.get("root", "manifest") not in ALLOWED_SMOKE_ROOTS:
                raise ValueError(f"unknown smoke root: {smoke.get('root')}")
    verify_opencode_surfaces(data)
    return data


def capability_root(capability, root, roots_by_agent):
    """Root a capability is measured against.

    A layer can own artifacts under more than one root: the Codex global brain
    lives under the Codex manifest root while the pointer block lives in the
    Codex instruction root. Callers pass `--root-for codex=<path>` to route a
    capability by agent; the plain `--root` stays the default.
    """
    for agent in capability.get("agents", []):
        if agent in roots_by_agent:
            return roots_by_agent[agent]
    return root


def smoke(data, layer, agents, root, roots_by_agent=None, instruction_root=None):
    results = []
    roots_by_agent = roots_by_agent or {}
    selected = set(agents)
    for capability in data.get("capabilities", []):
        if capability.get("layer") != layer or (not capability.get("always") and not selected.intersection(capability.get("agents", []))):
            continue
        capability_base = capability_root(capability, root, roots_by_agent)
        for check in capability.get("smoke", []):
            base = instruction_root if check.get("root", "manifest") == "instruction" else capability_base
            if not base:
                # A root: instruction check needs --instruction-root; a missing
                # manifest root needs --root/--root-for. Fail the check with a
                # reason instead of crashing on os.path.join(None, ...).
                results.append({"id": check["id"], "type": check["type"],
                                "target": check["target"],
                                "required": bool(check.get("required")), "status": "fail",
                                "detail": "no root supplied for this smoke check"})
                continue
            target = os.path.join(base, check["target"])
            kind = check["type"]
            if kind == "exists":
                passed = os.path.exists(target)
            elif kind == "executable":
                passed = os.path.isfile(target) and os.access(target, os.X_OK)
            elif kind == "contains":
                try:
                    with open(target, encoding="utf-8", errors="replace") as handle:
                        passed = check["contains"] in handle.read()
                except OSError:
                    passed = False
            elif kind == "json-key":
                try:
                    with open(target, encoding="utf-8") as handle:
                        value = json.load(handle)
                    passed = all(part in value for part in check.get("key", "").split(".") if part)
                except (OSError, json.JSONDecodeError):
                    passed = False
            else:  # command: allowlisted argv only, never shell text
                argv = check.get("argv", [])
                passed = argv in [["bin/rig", "--help"]] and os.access(os.path.join(base, argv[0]), os.X_OK)
            results.append({"id": check["id"], "type": kind, "target": check["target"],
                            "required": bool(check.get("required")), "status": "pass" if passed else "fail"})
    return results


def parse_root_for(values):
    roots = {}
    for value in values or []:
        agent, separator, path = value.partition("=")
        if not separator or not agent or not path:
            raise ValueError(f"--root-for expects agent=path, got: {value}")
        if agent not in ALLOWED_AGENTS:
            raise ValueError(f"--root-for names an unknown agent: {agent}")
        roots[agent] = path
    return roots


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("manifest")
    parser.add_argument("--layer", choices=["global", "project"])
    parser.add_argument("--agents", default="")
    parser.add_argument("--root")
    parser.add_argument("--root-for", action="append", default=[],
                        help="agent=path override for capabilities owned by that agent")
    parser.add_argument("--instruction-root",
                        help="root for smoke checks that name the provider's instruction file")
    args = parser.parse_args()
    try:
        data = load(args.manifest)
        roots_by_agent = parse_root_for(args.root_for)
        if args.layer and not args.root and not roots_by_agent:
            raise ValueError("a smoke run needs --root or at least one --root-for")
        results = smoke(data, args.layer, [x for x in args.agents.split(",") if x],
                        args.root, roots_by_agent, args.instruction_root) if args.layer else []
        ok = all(item["status"] == "pass" or not item["required"] for item in results)
        print(json.dumps({"ok": ok, "results": results}, separators=(",", ":")))
        return 0 if ok else 1
    except ValueError as exc:
        print(json.dumps({"ok": False, "error": {"code": "capability-manifest-invalid", "message": str(exc)}}))
        return 2


if __name__ == "__main__":
    sys.exit(main())

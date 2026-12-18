#!/usr/bin/env python3
import argparse, json, os, re, shutil, subprocess, sys

p = argparse.ArgumentParser()
p.add_argument("--manifest", required=True); p.add_argument("--version", required=True)
p.add_argument("--operation", required=True); p.add_argument("--global-agent", required=True)
p.add_argument("--project-agent", required=True); p.add_argument("--global-enabled", action="store_true")
p.add_argument("--project-enabled", action="store_true"); p.add_argument("--global-destination", required=True)
p.add_argument("--global-destination-map", default=None)
p.add_argument("--project-husky", action="store_true")
p.add_argument("--project-destination", required=True); p.add_argument("--state-error", action="append", default=[])
a = p.parse_args()
forced_missing = set(os.environ.get("_RIG_TEST_MISSING_COMMANDS", "").split(","))
def available(name): return name not in forced_missing and bool(shutil.which(name))

# The commit hook owns the gitleaks resolver (PATH first, then the documented
# fallback install locations). Preflight executes the hook in resolve-only mode
# so both people asking "is gitleaks available?" always get the same answer
# (issue #909).
_HOOK_TEMPLATE = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, "templates", "project", ".husky", "pre-commit"))
def resolve_gitleaks():
    if "gitleaks" in forced_missing:
        return None
    if os.path.isfile(_HOOK_TEMPLATE):
        env = dict(os.environ, RIG_GITLEAKS_RESOLVE_ONLY="1")
        try:
            found = subprocess.run(["/bin/sh", _HOOK_TEMPLATE], env=env, text=True, capture_output=True, timeout=5)
            if found.returncode == 0:
                paths = found.stdout.strip().splitlines()
                return paths[0] if paths else None
        except (OSError, subprocess.SubprocessError):
            pass
    # Degraded fallback: if the hook template cannot be executed, never claim a
    # fallback path preflight cannot verify.
    return shutil.which("gitleaks")

def opencode_version():
    if not available("opencode"):
        return None
    try:
        result = subprocess.run([shutil.which("opencode"), "--version"], text=True, capture_output=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode:
        return None
    output = (result.stdout + "\n" + result.stderr).strip()
    match = re.fullmatch(r"(?:opencode\s+)?v?([0-9]+\.[0-9]+\.[0-9]+)", output, re.IGNORECASE)
    return match.group(1) if match else None
OPCODE_OBSERVATION = ("prompt_context_observation", "compaction_observation", "end_observed")
OPENCODE_MANIFEST = os.path.join(os.path.dirname(os.path.abspath(__file__)), "opencode-capabilities.json")
DEFAULT_TESTED_VERSIONS = ("2.4.2", "2.4.5", "2.4.6", "2.5.0")


def opencode_runtime_contract():
    """Pinned release, tested releases, and tested minor lines (#985/#1032).

    The same manifest that declares capability rows owns the runtime contract
    so preflight, doctor, and the adapters cannot disagree about it.
    """
    try:
        with open(OPENCODE_MANIFEST, encoding="utf-8") as handle:
            data = json.load(handle)
        pinned = str(data.get("pinned_version") or data.get("runtime") or DEFAULT_TESTED_VERSIONS[-1])
        tested = tuple(str(version) for version in data.get("tested_versions") or DEFAULT_TESTED_VERSIONS)
        minors = tuple(str(value) for value in data.get("tested_minors") or
                       sorted({".".join(version.split(".")[:2]) for version in tested}))
        minimum = str(data.get("minimum_tested_version") or tested[0])
        return pinned, tested, minors, minimum
    except (OSError, ValueError, TypeError, AttributeError):
        return DEFAULT_TESTED_VERSIONS[-1], DEFAULT_TESTED_VERSIONS, ("2.4", "2.5"), DEFAULT_TESTED_VERSIONS[0]


def _version_tuple(value):
    try:
        return tuple(int(part) for part in value.split("."))
    except (AttributeError, ValueError, TypeError):
        return ()


def opencode_version_status(detected):
    """Classify a detected runtime: tested, untested patch line, or unsupported."""
    pinned, tested, minors, minimum = opencode_runtime_contract()
    if detected in tested:
        return "ok"
    detected_tuple, minimum_tuple = _version_tuple(detected), _version_tuple(minimum)
    detected_minor = ".".join(detected.split(".")[:2]) if detected else ""
    if (detected_minor in minors and detected_tuple and minimum_tuple
            and detected_tuple >= minimum_tuple):
        return "untested"
    return "unsupported"

def opencode_capability_statuses():
    """Read the OpenCode capability manifest beside this renderer.

    Preflight reports capability state, not prose: the same manifest that
    composes OPEN_CODE_BOUNDARY also controls these fields (#933).
    """
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "opencode-capabilities.json")
    try:
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
        return {row["id"]: row["status"] for row in data["capabilities"]}
    except (OSError, ValueError, KeyError, TypeError):
        return {}
def opencode_lifecycle_state(statuses):
    observed = [name for name in OPCODE_OBSERVATION if statuses.get(name) == "delivered"]
    if len(observed) == len(OPCODE_OBSERVATION):
        return "observation-only"
    return "partial-observation" if observed else "unsupported"

def destination_status(path):
    if not os.path.isdir(path):
        return "missing", None
    if not os.access(path, os.W_OK):
        return "missing", "unwritable"
    return "ok", None

def agents(value):
    if value == "none": return []
    if value == "both": return ["claude", "codex"]
    if value == "all": return ["claude", "codex", "opencode"]
    return value.split(",")
def destination_map(raw):
    """Parse --global-destination-map into {provider: root}.

    Returns ({}, None) when no map was supplied so callers keep today's single
    --global-destination behaviour. Unknown providers are an error rather than
    a silent fallback: a typo must not leave one provider unchecked (#828).
    """
    if raw is None or not raw.strip(): return {}, None
    try: data = json.loads(raw)
    except ValueError as exc: return {}, f"malformed JSON: {exc}"
    if not isinstance(data, dict): return {}, "must be a JSON object mapping provider to root"
    roots = {}
    for key, value in data.items():
        if key not in ("claude", "codex", "opencode"): return {}, f"unknown provider: {key}"
        if not isinstance(value, str) or not value.strip(): return {}, f"destination for {key} must be a non-empty string"
        roots[key] = value
    return roots, None
def global_destination_status(path):
    """Destination is usable when it, or the parent that would create it, is writable."""
    parent = path if os.path.isdir(path) else os.path.dirname(path)
    return "ok" if os.path.isdir(parent) and os.access(parent, os.W_OK) else "missing"
def selector_hint(agent):
    """The selector that actually works when the selected provider's CLI is absent."""
    if not any(available(x) for x in ("claude", "codex") if x != agent):
        return (f"Install and authenticate the {agent} CLI; selectors: "
                "--global-agent claude|codex|both|none "
                "(project: --project-agent claude|codex|opencode).")
    global_flags = [x for x in ("claude", "codex") if x != agent]
    project_flags = [x for x in ("claude", "codex", "opencode") if x != agent]
    return (f"Select a provider you have: --global-agent {'|'.join(global_flags + ['both', 'none'])} "
            f"(project: --project-agent {'|'.join(project_flags)}).")
def provider_remediation(agent):
    global_flags = [x for x in ("claude", "codex") if x != agent]
    project_flags = [x for x in ("claude", "codex", "opencode") if x != agent]
    return (f"Install and authenticate the {agent} CLI, or select a provider you have: "
            f"--global-agent {'|'.join(global_flags + ['both', 'none'])} "
            f"(project: --project-agent {'|'.join(project_flags)}).")
_OPENCODE_PINNED, _OPENCODE_TESTED, _OPENCODE_MINORS, _OPENCODE_MINIMUM = opencode_runtime_contract()
OPENCODE_REMEDIATION = (
    f"Install OpenCode {' or '.join(_OPENCODE_TESTED)}; other versions are outside the "
    "supported project delivery tier"
)
OPENCODE_UNTESTED_REMEDIATION = (
    "OpenCode {version} is inside a tested minor line but has not been probed; the "
    "adapters will not record. Install a tested release ("
    + " or ".join(_OPENCODE_TESTED) + ") or run the four contract probes before relying on OpenCode."
)
global_agents = agents(a.global_agent) if a.global_enabled else []
global_destinations_root, destination_map_error = destination_map(a.global_destination_map)
global_destinations = {agent: global_destinations_root.get(agent, a.global_destination) for agent in global_agents}
deps = [{"id":"bash","classification":"required","scope":"both","agents":[],"status":"ok","required_for":["installer"],"remediation":"Install Bash 3.2 or newer"},
        {"id":"python3","classification":"required","scope":"both","agents":[],"status":"ok" if available("python3") else "missing","required_for":["capability-manifest"],"remediation":"Install Python 3"}]
selected = (agents(a.global_agent) if a.global_enabled else []) + (agents(a.project_agent) if a.project_enabled else [])
if global_agents:
    global_statuses = {agent: global_destination_status(root) for agent, root in global_destinations.items()}
    deps.append({"id":"global-destination","classification":"required","scope":"global","agents":global_agents,"status":"ok" if all(status == "ok" for status in global_statuses.values()) else "missing","required_for":["global-install"],"remediation":"Choose a writable HOME/global destination","destinations":global_destinations,"destination_status":global_statuses})
_untested_warnings = []
_untested_runtime = False
for agent in ("claude", "codex", "opencode"):
    if agent in selected:
        if agent == "opencode":
            present = available("opencode")
            detected = opencode_version() if present else None
            status = "missing" if not present else opencode_version_status(detected)
            remediation = (OPENCODE_UNTESTED_REMEDIATION.format(version=detected)
                           if status == "untested" else OPENCODE_REMEDIATION)
            deps.append({"id":agent,"classification":"required","scope":"project","agents":[agent],"status":status,"version":detected,"tested_versions":list(_OPENCODE_TESTED),"required_for":["opencode-project-delivery"],"remediation":remediation})
            if status == "untested":
                _untested_warnings.append({"code":"untested-opencode-runtime","message":remediation})
                _untested_runtime = True
        else:
            deps.append({"id":agent,"classification":"required","scope":"both","agents":[agent],"status":"ok" if available(agent) else "missing","required_for":[f"{agent}-integration"],"remediation":provider_remediation(agent)})
if a.project_enabled and agents(a.project_agent):
    project_destination_status, project_destination_detail = destination_status(a.project_destination)
    project_destination_dep = {"id":"project-destination","classification":"project","scope":"project","agents":agents(a.project_agent),"status":project_destination_status,"required_for":["project-install"],"remediation":"Choose an existing writable project directory"}
    if project_destination_detail: project_destination_dep["detail"] = project_destination_detail
    deps.append(project_destination_dep)
    deps.append({"id":"git","classification":"project","scope":"project","agents":agents(a.project_agent),"status":"ok" if available("git") else "missing","required_for":["project-rig-core"],"remediation":"Install git"})
    # jq is only needed by two shipped workflows. gh is needed by GitHub-tracked
    # workflows but must never block a first install, so both are declared as
    # optional/degraded rather than aborting preflight (#907 review).
    deps.append({"id":"jq","classification":"optional","scope":"project","agents":[],"status":"ok" if available("jq") else "missing","required_for":["rig-explore","rig-review-pr-comments"],"remediation":"Install jq for the rig-explore and rig-review-pr-comments workflows"})
    deps.append({"id":"gh","classification":"optional","scope":"project","agents":[],"status":"ok" if available("gh") else "missing","required_for":["github-issue-tracking","rig-ship","rig-task","rig-review-pr-comments"],"remediation":"Install the GitHub CLI (gh) and run gh auth login; GitHub-tracked workflows need it"})
    gitleaks_path = resolve_gitleaks()
    deps.append({"id":"gitleaks","classification":"optional","scope":"project","agents":[],"status":"ok" if gitleaks_path else "missing","detail":gitleaks_path or "not found on PATH or in fallback locations","required_for":["secret-scanning"],"remediation":"Install gitleaks to enable commit secret scanning"})
    deps.append({"id":"sha256","classification":"optional","scope":"project","agents":[],"status":"ok" if (shutil.which("sha256sum") or shutil.which("shasum")) else "missing","required_for":["customization-detection"],"remediation":"Install sha256sum or shasum for upgrade customization detection"})
    if a.project_husky:
        deps.append({"id":"npx","classification":"project","scope":"project","agents":agents(a.project_agent),"status":"ok" if available("npx") else "missing","required_for":["husky-initialization"],"remediation":"Install Node.js/npm to provide npx, or decline Husky initialization"})
errors = [{"code":"target-metadata-invalid","message":x} for x in a.state_error]
if destination_map_error:
    errors.append({"code":"invalid-global-destination-map","message":f"--global-destination-map is invalid: {destination_map_error}"})
if a.global_enabled and "opencode" in agents(a.global_agent):
    errors.append({"code":"unsupported-opencode-global","message":"OpenCode global support is unavailable; select OpenCode only for the project layer"})
try:
    checker = os.path.join(os.path.dirname(__file__), "check-capabilities.py")
    checked = subprocess.run([sys.executable, checker, a.manifest], text=True, capture_output=True)
    manifest_result = json.loads(checked.stdout)
    if checked.returncode: errors.append(manifest_result["error"])
except Exception as exc: errors.append({"code":"capability-manifest-invalid","message":str(exc)})
for dep in deps:
    if dep["status"] == "untested":
        # An untested release is reported as a warning/degraded feature, not as
        # a missing or unsupported provider (#985). It must never borrow the
        # missing-opencode code: that would tell the user the adapter is absent.
        continue
    if dep["classification"] != "optional" and dep["status"] != "ok":
        code = "unsupported-version-opencode" if dep["id"] == "opencode" and dep["status"] == "unsupported" else f"missing-{dep['id']}"
        errors.append({"code":code,"message":dep["remediation"]})
degraded = []
if _untested_runtime:
    degraded.append("opencode-untested-runtime")
if "opencode" in selected:
    degraded.append("opencode-global-support") if a.global_enabled else None
    degraded.append("opencode-lifecycle-consumption")
    degraded.append("opencode-instruction-loading-mode-limited")
if any(d["id"] == "gitleaks" and d["status"] != "ok" for d in deps): degraded.append("secret-scanning")
if any(d["id"] == "jq" and d["status"] != "ok" for d in deps): degraded.append("jq-command-workflows")
if any(d["id"] == "gh" and d["status"] != "ok" for d in deps): degraded.append("github-workflows")
if any(d["id"] == "sha256" and d["status"] != "ok" for d in deps): degraded.append("customization-detection")
warnings = list(_untested_warnings)
if any(d["id"] == "project-destination" and d.get("detail") == "unwritable" for d in deps):
    warnings.append({"code":"unwritable-project-destination","message":"Project destination exists but is not writable by this process"})
if a.project_enabled and "opencode" in agents(a.project_agent) and os.path.lexists(os.path.join(a.project_destination, "AGENTS.md")):
    warnings.append({"code":"opencode-agents-precedence","message":"Project AGENTS.md takes precedence over same-directory CLAUDE.md in the verified OpenCode v2.4.2/v2.4.5 standalone CLI mode; inspect AGENTS.md and explicitly include the Rig brain before relying on its instructions"})
    degraded.append("opencode-project-brain-may-be-hidden")
operation = "upgrade" if a.operation == "upgrade" else "repair" if a.operation == "overwrite" else "install"
# Only a selected provider that preflight verified may be launched. A missing
# CLI gets the selector that actually works instead (#828).
provider_ready = {dep["id"]: dep["status"] == "ok" for dep in deps if dep["id"] in ("claude", "codex", "opencode")}
next_steps = []
for agent in sorted(set(selected)):
    if provider_ready.get(agent): next_steps.append(f"Launch {agent}")
    elif agent == "opencode":
        opencode_dep = next((dep for dep in deps if dep["id"] == "opencode"), {})
        next_steps.append(
            OPENCODE_UNTESTED_REMEDIATION.format(version=opencode_dep.get("version"))
            if opencode_dep.get("status") == "untested" else OPENCODE_REMEDIATION)
    else:
        hint = selector_hint(agent)
        if hint not in next_steps: next_steps.append(hint)
if any(w["code"] == "opencode-agents-precedence" for w in warnings):
    next_steps = ["Inspect project AGENTS.md and explicitly include the Rig brain before using OpenCode"] + next_steps
# Selection-dependent checks (global/project scope). A selection with none must
# never be reported as a passing capability check (#828). Provider deps carry
# scope "both", so include any required dep whose agents intersect the
# selection; otherwise a missing selected CLI would still read "passed".
_selected_agents = set(selected)
capability_checks = [
    dep for dep in deps
    if dep["scope"] in ("global", "project")
    or (dep.get("agents") and _selected_agents.intersection(dep["agents"]))
]
capability_failures = [dep for dep in capability_checks if dep["classification"] != "optional" and dep["status"] != "ok"]
capability_check_status = {"count":len(capability_checks),"applicable":bool(capability_checks),"failed":len(capability_failures),
    "result":"no-checks" if not capability_checks else "failed" if capability_failures else "passed"}
primary_destination = a.global_destination
if global_destinations_root:
    for agent in ("claude", "codex", "opencode"):
        if agent in global_destinations: primary_destination = global_destinations[agent]; break
opencode_statuses = opencode_capability_statuses()
result={"schema":"https://the-rig.dev/schemas/install-preflight/v1","schema_version":1,"ok":not errors,"installer_version":a.version,"operation":operation,
"layers":{"global":{"enabled":a.global_enabled,"agents":agents(a.global_agent),"destination":primary_destination,"destinations":global_destinations},"project":{"enabled":a.project_enabled,"agents":agents(a.project_agent),"destination":a.project_destination}},
"capabilities":{"opencode":{"project_delivery":"supported-project-tier" if a.project_enabled and "opencode" in agents(a.project_agent) else "not-selected","project_instruction_loading":"verified-cli-mode","project_instruction_loading_scope":"OpenCode v2.4.2/v2.4.5 CLI instruction loading; TUI instruction loading and global precedence remain unverified; instruction reload is also unverified (only permission reload is proven)","global_delivery":"supported" if opencode_statuses.get("global_delivery") == "delivered" else "unsupported","lifecycle":opencode_lifecycle_state(opencode_statuses)}},
"dependencies":deps,"capability_checks":capability_check_status,"degraded_features":degraded,"errors":errors,"warnings":warnings,"next_steps":next_steps,"auto_install_dependencies":False}
print(json.dumps(result,separators=(",",":")))
sys.exit(0 if result["ok"] else 1)

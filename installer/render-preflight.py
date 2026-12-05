#!/usr/bin/env python3
import argparse, json, os, re, shutil, subprocess, sys

p = argparse.ArgumentParser()
p.add_argument("--manifest", required=True); p.add_argument("--version", required=True)
p.add_argument("--operation", required=True); p.add_argument("--global-agent", required=True)
p.add_argument("--project-agent", required=True); p.add_argument("--global-enabled", action="store_true")
p.add_argument("--project-enabled", action="store_true"); p.add_argument("--global-destination", required=True)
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
deps = [{"id":"bash","classification":"required","scope":"both","agents":[],"status":"ok","required_for":["installer"],"remediation":"Install Bash 3.2 or newer"},
        {"id":"python3","classification":"required","scope":"both","agents":[],"status":"ok" if available("python3") else "missing","required_for":["capability-manifest"],"remediation":"Install Python 3"}]
selected = (agents(a.global_agent) if a.global_enabled else []) + (agents(a.project_agent) if a.project_enabled else [])
if a.global_enabled and agents(a.global_agent):
    parent = a.global_destination if os.path.isdir(a.global_destination) else os.path.dirname(a.global_destination)
    deps.append({"id":"global-destination","classification":"required","scope":"global","agents":agents(a.global_agent),"status":"ok" if os.path.isdir(parent) and os.access(parent, os.W_OK) else "missing","required_for":["global-install"],"remediation":"Choose a writable HOME/global destination"})
for agent in ("claude", "codex", "opencode"):
    if agent in selected:
        if agent == "opencode":
            present = available("opencode")
            detected = opencode_version() if present else None
            status = "missing" if not present else "ok" if detected == "2.4.2" else "unsupported"
            remediation = "Install OpenCode v2.4.2; other versions are outside the supported project delivery tier"
            deps.append({"id":agent,"classification":"required","scope":"project","agents":[agent],"status":status,"version":detected,"required_for":["opencode-project-delivery"],"remediation":remediation})
        else:
            deps.append({"id":agent,"classification":"required","scope":"both","agents":[agent],"status":"ok" if available(agent) else "missing","required_for":[f"{agent}-integration"],"remediation":f"Install and authenticate the {agent} CLI"})
if a.project_enabled and agents(a.project_agent):
    project_destination_status, project_destination_detail = destination_status(a.project_destination)
    project_destination_dep = {"id":"project-destination","classification":"project","scope":"project","agents":agents(a.project_agent),"status":project_destination_status,"required_for":["project-install"],"remediation":"Choose an existing writable project directory"}
    if project_destination_detail: project_destination_dep["detail"] = project_destination_detail
    deps.append(project_destination_dep)
    deps.append({"id":"git","classification":"project","scope":"project","agents":agents(a.project_agent),"status":"ok" if available("git") else "missing","required_for":["project-rig-core"],"remediation":"Install git"})
    # jq is only needed by two shipped workflows. gh is needed by GitHub-tracked
    # workflows but must never block a first install, so both are declared as
    # optional/degraded rather than aborting preflight (#907 review).
    deps.append({"id":"jq","classification":"optional","scope":"project","agents":[],"status":"ok" if available("jq") else "missing","required_for":["rig-recon","rig-review-comments"],"remediation":"Install jq for the rig-recon and rig-review-comments workflows"})
    deps.append({"id":"gh","classification":"optional","scope":"project","agents":[],"status":"ok" if available("gh") else "missing","required_for":["github-issue-tracking","rig-ship","rig-task","rig-review-comments"],"remediation":"Install the GitHub CLI (gh) and run gh auth login; GitHub-tracked workflows need it"})
    gitleaks_path = resolve_gitleaks()
    deps.append({"id":"gitleaks","classification":"optional","scope":"project","agents":[],"status":"ok" if gitleaks_path else "missing","detail":gitleaks_path or "not found on PATH or in fallback locations","required_for":["secret-scanning"],"remediation":"Install gitleaks to enable commit secret scanning"})
    deps.append({"id":"sha256","classification":"optional","scope":"project","agents":[],"status":"ok" if (shutil.which("sha256sum") or shutil.which("shasum")) else "missing","required_for":["customization-detection"],"remediation":"Install sha256sum or shasum for upgrade customization detection"})
    if a.project_husky:
        deps.append({"id":"npx","classification":"project","scope":"project","agents":agents(a.project_agent),"status":"ok" if available("npx") else "missing","required_for":["husky-initialization"],"remediation":"Install Node.js/npm to provide npx, or decline Husky initialization"})
errors = [{"code":"target-metadata-invalid","message":x} for x in a.state_error]
if a.global_enabled and "opencode" in agents(a.global_agent):
    errors.append({"code":"unsupported-opencode-global","message":"OpenCode global support is unavailable; select OpenCode only for the project layer"})
try:
    checker = os.path.join(os.path.dirname(__file__), "check-capabilities.py")
    checked = subprocess.run([sys.executable, checker, a.manifest], text=True, capture_output=True)
    manifest_result = json.loads(checked.stdout)
    if checked.returncode: errors.append(manifest_result["error"])
except Exception as exc: errors.append({"code":"capability-manifest-invalid","message":str(exc)})
for dep in deps:
    if dep["classification"] != "optional" and dep["status"] != "ok":
        code = "unsupported-version-opencode" if dep["id"] == "opencode" and dep["status"] == "unsupported" else f"missing-{dep['id']}"
        errors.append({"code":code,"message":dep["remediation"]})
degraded = []
if "opencode" in selected:
    degraded.append("opencode-global-support") if a.global_enabled else None
    degraded.append("opencode-lifecycle-consumption")
    degraded.append("opencode-instruction-loading-mode-limited")
if any(d["id"] == "gitleaks" and d["status"] != "ok" for d in deps): degraded.append("secret-scanning")
if any(d["id"] == "jq" and d["status"] != "ok" for d in deps): degraded.append("jq-command-workflows")
if any(d["id"] == "gh" and d["status"] != "ok" for d in deps): degraded.append("github-workflows")
if any(d["id"] == "sha256" and d["status"] != "ok" for d in deps): degraded.append("customization-detection")
warnings = []
if any(d["id"] == "project-destination" and d.get("detail") == "unwritable" for d in deps):
    warnings.append({"code":"unwritable-project-destination","message":"Project destination exists but is not writable by this process"})
if a.project_enabled and "opencode" in agents(a.project_agent) and os.path.lexists(os.path.join(a.project_destination, "AGENTS.md")):
    warnings.append({"code":"opencode-agents-precedence","message":"Project AGENTS.md takes precedence over same-directory CLAUDE.md in the verified OpenCode v2.4.2 standalone CLI mode; inspect AGENTS.md and explicitly include the Rig brain before relying on its instructions"})
    degraded.append("opencode-project-brain-may-be-hidden")
operation = "upgrade" if a.operation == "upgrade" else "repair" if a.operation == "overwrite" else "install"
next_steps = [f"Launch {x}" for x in sorted(set(selected))]
if any(w["code"] == "opencode-agents-precedence" for w in warnings):
    next_steps = ["Inspect project AGENTS.md and explicitly include the Rig brain before using OpenCode"] + next_steps
opencode_statuses = opencode_capability_statuses()
result={"schema":"https://the-rig.dev/schemas/install-preflight/v1","schema_version":1,"ok":not errors,"installer_version":a.version,"operation":operation,
"layers":{"global":{"enabled":a.global_enabled,"agents":agents(a.global_agent),"destination":a.global_destination},"project":{"enabled":a.project_enabled,"agents":agents(a.project_agent),"destination":a.project_destination}},
"capabilities":{"opencode":{"project_delivery":"supported-project-tier" if a.project_enabled and "opencode" in agents(a.project_agent) else "not-selected","project_instruction_loading":"verified-cli-mode","project_instruction_loading_scope":"OpenCode v2.4.2 CLI instruction loading; TUI instruction loading and global precedence remain unverified; instruction reload is also unverified (only permission reload is proven)","global_delivery":"supported" if opencode_statuses.get("global_delivery") == "delivered" else "unsupported","lifecycle":opencode_lifecycle_state(opencode_statuses)}},
"dependencies":deps,"degraded_features":degraded,"errors":errors,"warnings":warnings,"next_steps":next_steps,"auto_install_dependencies":False}
print(json.dumps(result,separators=(",",":")))
sys.exit(0 if result["ok"] else 1)

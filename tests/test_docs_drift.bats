#!/usr/bin/env bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

@test "lessons-learned stated count matches numbered incidents" {
  python3 - "$REPO_ROOT/docs/lessons-learned.md" <<'PY'
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text()
count = len(re.findall(r"(?m)^## \d+\. ", text))
words = {
    20: "Twenty",
    21: "Twenty-one",
    22: "Twenty-two",
    23: "Twenty-three",
    24: "Twenty-four",
    25: "Twenty-five",
    26: "Twenty-six",
    27: "Twenty-seven",
    28: "Twenty-eight",
    29: "Twenty-nine",
    30: "Thirty",
}
expected = words.get(count, str(count))
first_line = text.splitlines()[2]
if expected not in first_line:
    raise SystemExit(f"expected {expected!r} in count line, got: {first_line!r}")
PY
}

@test "customizing doctor gate table documents current bin/rig doctor check IDs" {
  python3 - "$REPO_ROOT/templates/project/bin/rig" "$REPO_ROOT/docs/customizing.md" <<'PY'
import pathlib
import re
import sys

rig = pathlib.Path(sys.argv[1]).read_text()
docs = pathlib.Path(sys.argv[2]).read_text()

try:
    body = rig.split("doctor() {", 1)[1].split("\nsession_resolve()", 1)[0]
except IndexError:
    raise SystemExit("doctor() function not found")

actual = set(re.findall(r'check\("([^"]+)"', body))
try:
    after_heading = docs.split("### Verifying an upgrade: `bin/rig doctor` gates", 1)[1]
except IndexError:
    raise SystemExit("doctor gate docs table not found")
next_heading = re.search(r"\n### ", after_heading)
table = after_heading[: next_heading.start()] if next_heading else after_heading
documented = set(re.findall(r"(?m)^\| `([^`]+)` \|", table))

missing = sorted(actual - documented)
extra = sorted(documented - actual)
if missing or extra:
    raise SystemExit(
        "doctor gate drift:"
        + (f" missing={missing}" if missing else "")
        + (f" extra={extra}" if extra else "")
    )
PY
}

@test "upgrade docs distinguish agent convergence from raw installer upgrade" {
  grep -Fq 'semantic or intelligent convergence' "$REPO_ROOT/docs/customizing.md"
  grep -Fq 'install.sh --strategy agent-upgrade' "$REPO_ROOT/docs/customizing.md"
  grep -Fq 'Do not use raw `install.sh --strategy' "$REPO_ROOT/docs/customizing.md"
  grep -Fq 'Use the agent upgrade path when you want semantic convergence' "$REPO_ROOT/README.md"
}

@test "plan-apply docs match the installer emitting expected_sha256 on writing rows" {
  python3 - "$REPO_ROOT" <<'PY'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
install = (root / "install.sh").read_text()
doc = (root / "docs/plan-apply.md").read_text()
test = (root / "tests/test_upgrade_plan_expected_sha256.bats").read_text()
if "finalize_expected_hashes" not in install or "expected_sha256" not in test:
    raise SystemExit("installer no longer emits tested expected_sha256 rows; revisit docs/plan-apply.md")
if "carries no `expected_sha256`" in doc:
    raise SystemExit("docs/plan-apply.md still claims the installer emits no expected_sha256")
if "emits `expected_sha256` for every writing row" not in doc:
    raise SystemExit("docs/plan-apply.md does not state that writing rows carry expected_sha256")
PY
}

@test "UPGRADE_WORKFLOW global gate matches rig-self-upgrade Phase 4 and names resolved paths" {
  # UPGRADE_WORKFLOW.md is shipped template prose and the fallback authority
  # when the rig-self-upgrade command is unavailable. It must apply the same gate as
  # Phase 4 (#908, #830): the refresh target comes from the global manifests
  # that exist, not from the recorded selection alone. Both gate blocks are
  # executed against the same seeded tree so they cannot diverge again.
  python3 - "$REPO_ROOT/templates/project/.rig/processes/UPGRADE_WORKFLOW.md" \
    "$REPO_ROOT/templates/project/.claude/commands/rig-self-upgrade.md" <<'PY'
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile

workflow = pathlib.Path(sys.argv[1])
command = pathlib.Path(sys.argv[2])
text = workflow.read_text()


def fences(path):
    blocks, current = [], None
    for number, line in enumerate(path.read_text().splitlines(), 1):
        stripped = line.strip()
        if current is None and stripped.startswith("```bash"):
            current = []
        elif current is not None and stripped.startswith("```"):
            blocks.append(current)
            current = None
        elif current is not None:
            current.append((number, line))
    if current is not None:
        raise SystemExit(f"unterminated ```bash fence in {path}")
    return blocks


workflow_blocks = fences(workflow)
command_blocks = fences(command)

for number, line in enumerate(text.splitlines(), 1):
    if line.lstrip().startswith("#") and ("~/.claude" in line or "$HOME/.claude" in line):
        raise SystemExit(
            f"line {number}: the global step heading still names one Claude root: {line.strip()}"
        )


def literals_ok(line):
    stripped = line.lstrip()
    if stripped.startswith("CLAUDE_CONFIG_ROOT="):
        return True
    # Phase 4's legacy probe is conditional on a relocation override; it is a
    # manifest existence test, not a command that operates on ~/.claude.
    if stripped.startswith(("if [[", "elif [[")) and "$HOME/.claude/.rig-global-manifest" in line:
        return True
    return False


violations = []
for block in workflow_blocks:
    for number, line in block:
        if "~/.claude" not in line and "$HOME/.claude" not in line:
            continue
        if literals_ok(line):
            continue
        violations.append(f"line {number}: {line.strip()}")
if violations:
    raise SystemExit(
        "unconditional Claude global path in an UPGRADE_WORKFLOW command:\n"
        + "\n".join(violations)
    )

required = [
    "$CLAUDE_CONFIG_ROOT/CLAUDE.md",
    "$CLAUDE_CONFIG_ROOT/rig-rules/",
    "$CODEX_GLOBAL_ROOT/skills/",
    "$CODEX_GLOBAL_ROOT/.rig-global-manifest",
    "$HOME/.claude/.rig-global-manifest",
    "CLAUDE_GLOBAL_LEGACY",
    "install-targets.json",
    '--global-agent "$GLOBAL_SELECTION"',
    "no global layer for OpenCode",
]
for phrase in required:
    if phrase not in text:
        raise SystemExit(f"UPGRADE_WORKFLOW omits provider-gate evidence: {phrase}")


def block_with(blocks, marker, label):
    for block in blocks:
        body = "\n".join(line for _, line in block)
        if marker in body:
            return body
    raise SystemExit(f"{label} block not found")


workflow_gate = block_with(
    workflow_blocks, "GLOBAL_PHASE=run selection=", "UPGRADE_WORKFLOW Step 3a gate"
)
phase4_gate = block_with(
    command_blocks,
    "rig-self-upgrade Phase 4 gate: which global layers exist",
    "rig-self-upgrade Phase 4 gate",
)


def base_env(home):
    return {
        **os.environ,
        "HOME": str(home),
        "CLAUDE_CONFIG_DIR": "",
        "CODEX_HOME": "",
        "GIT_CONFIG_NOSYSTEM": "1",
    }


def seed(home, project, agents, manifests):
    (project / ".rig").mkdir(parents=True, exist_ok=True)
    if agents is not None:
        payload = agents if isinstance(agents, str) else json.dumps({"agents": agents})
        (project / ".rig/install-targets.json").write_text(payload)
    for provider in manifests:
        root = home / (".claude" if provider == "claude" else ".agents")
        root.mkdir(parents=True, exist_ok=True)
        (root / ".rig-global-manifest").write_text("")


def run_gates(agents, manifests, project_agents=None, env_extra=None):
    """Run the workflow gate and Phase 4 against one identical seeded tree."""
    with tempfile.TemporaryDirectory() as tmp:
        home = pathlib.Path(tmp, "home")
        project = pathlib.Path(tmp, "project")
        home.mkdir()
        project.mkdir()
        seed(home, project, agents, manifests)
        subprocess.run(
            ["git", "init", "-q", str(project)],
            check=True,
            env=base_env(home),
        )
        env = base_env(home)
        if env_extra:
            env.update(env_extra)
        workflow_result = subprocess.run(
            ["bash", "-c", "set -euo pipefail\n" + workflow_gate],
            cwd=project,
            env=env,
            capture_output=True,
            text=True,
        )
        preamble = "set -euo pipefail\n"
        preamble += f"RIG_DIR={str(project / '.rig')!r}\n"
        preamble += "SKIP_GLOBAL=false\nSKIP_PROJECT=false\n"
        if project_agents is not None:
            preamble += f"PROJECT_AGENTS={project_agents!r}\n"
        phase4_result = subprocess.run(
            ["bash", "-c", preamble + phase4_gate],
            cwd=project,
            env=env,
            capture_output=True,
            text=True,
        )
        for label, result in (("workflow", workflow_result), ("Phase 4", phase4_result)):
            if result.returncode != 0:
                raise SystemExit(
                    f"{label} gate failed for agents={agents} manifests={manifests}: "
                    + result.stderr.strip()
                )
        return workflow_result.stdout, phase4_result.stdout


def outcome(output):
    layers = ""
    match = re.search(r"GLOBAL_PHASE=run(?: selection=\S+)? layers=(.*)$", output, re.M)
    if match:
        layers = match.group(1).strip()
    return ("run" if "GLOBAL_PHASE=run" in output else "skip", layers)


parity_cases = [
    (["claude"], ["claude"], None),
    (["codex"], ["codex"], None),
    # #830's accepted model: the manifest decides the refresh target.
    (["codex"], ["claude"], None),
    (["claude"], ["codex"], None),
    (["claude", "codex"], ["claude"], None),
    (["claude", "codex"], ["claude", "codex"], None),
    (["opencode"], ["claude", "codex"], None),
    (["opencode"], [], None),
    # Pre-metadata is Claude by history (Phase 0f), never a Codex guess.
    (None, ["claude"], "claude"),
    (None, ["codex"], "claude"),
    (None, [], "claude"),
    # Malformed metadata falls back without aborting.
    ("not-json", ["claude"], None),
]
for agents, manifests, phase4_agents in parity_cases:
    workflow_out, phase4_out = run_gates(
        agents, manifests, project_agents=phase4_agents
    )
    workflow_outcome = outcome(workflow_out)
    phase4_outcome = outcome(phase4_out)
    if workflow_outcome != phase4_outcome:
        raise SystemExit(
            f"gate drift for agents={agents} manifests={manifests}: "
            f"workflow={workflow_outcome} phase4={phase4_outcome}"
        )

codex_only, _ = run_gates(["codex"], ["claude"])
if "GLOBAL_PHASE=run selection=claude" not in codex_only:
    raise SystemExit("Codex-only project did not refresh the installed Claude layer: " + codex_only)

pre_meta_codex, _ = run_gates(None, ["codex"])
if "GLOBAL_PHASE=run selection=codex" not in pre_meta_codex:
    raise SystemExit("pre-metadata Codex layer was not refreshed: " + pre_meta_codex)

opencode, _ = run_gates(["opencode"], ["claude", "codex"])
if "no global layer for OpenCode" not in opencode:
    raise SystemExit("OpenCode-only run did not name the missing global layer: " + opencode)

malformed, _ = run_gates("not-json", ["claude"])
if "Traceback" in malformed or "GLOBAL_PHASE=run" in malformed:
    raise SystemExit("malformed metadata produced a run or a traceback: " + malformed)

# A legacy-only manifest at the historical default follows Phase 4: warn and
# refresh the layer at the resolved root.
relocated = str(pathlib.Path(tempfile.gettempdir(), "rig-908-relocated"))
legacy_env = {"CLAUDE_CONFIG_DIR": relocated}
legacy_workflow, legacy_phase4 = run_gates(
    ["claude"], ["claude"], env_extra=legacy_env
)
if outcome(legacy_workflow) != outcome(legacy_phase4):
    raise SystemExit(
        f"legacy gate drift: workflow={outcome(legacy_workflow)} "
        f"phase4={outcome(legacy_phase4)}"
    )
if "GLOBAL_PHASE=run selection=claude" not in legacy_workflow:
    raise SystemExit("legacy relocated manifest was skipped: " + legacy_workflow)
if "historical default" not in legacy_workflow:
    raise SystemExit("legacy relocated manifest did not warn: " + legacy_workflow)
if relocated not in legacy_workflow:
    raise SystemExit("legacy refresh did not use the resolved root: " + legacy_workflow)
PY
}
@test "post-merge descriptions require exact SHA verification and conditional base update" {
  python3 - "$REPO_ROOT" <<'PY'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
for relative in (
    "README.md",
    "docs/how-it-works.md",
    "templates/project/.claude/commands/rig-help.md",
):
    content = (root / relative).read_text().lower()
    for stale in ("pull main", "pulls main", "pull base branch", "step 1: pull latest main"):
        if stale in content:
            raise SystemExit(f"stale unconditional post-merge pull in {relative}: {stale}")
    if "exact merge sha" not in content:
        raise SystemExit(f"missing exact merge verification in {relative}")
PY
}

@test "provider brain spike records Claude and Codex load order" {
  local doc="$REPO_ROOT/docs/provider-neutral-project-brain.md"
  grep -Fq '## Provider Load Order Findings' "$doc"
  grep -Fq '~/.claude/CLAUDE.md' "$doc"
  grep -Fq '~/.codex/AGENTS.override.md' "$doc"
  grep -Fq 'project config cannot override' "$doc"
  grep -Fq 'For stealth/external installs, docs should say `$RIG_DIR`' "$doc"
}

@test "troubleshooting quotes the real commit-msg branch guard messages" {
  python3 - "$REPO_ROOT/templates/project/.husky/commit-msg" "$REPO_ROOT/docs/troubleshooting.md" \
    "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" <<'PY'
import pathlib
import re
import sys

hook = pathlib.Path(sys.argv[1]).read_text()
docs = pathlib.Path(sys.argv[2]).read_text()

messages = re.findall(r'echo "(ERROR: [^"]*\$BRANCH[^"]*)"', hook)
if len(messages) != 5:
    raise SystemExit(f"expected five branch guard messages in commit-msg, found {messages!r}")
for message in messages:
    if "$BRANCH_PREFIX" in message:
        rendered = message.replace("$BRANCH_PREFIX", "feature//")
    elif "does not use a configured branch prefix" in message:
        rendered = message.replace("$BRANCH", "wip/no-prefix")
    else:
        rendered = message.replace("$BRANCH", "main")
    if rendered not in docs:
        raise SystemExit(f"troubleshooting does not quote guard message: {rendered!r}")
pretool = pathlib.Path(sys.argv[3]).read_text()
prefix = re.search(r'fail_closed\(\) \{\n  echo "([^"$]*)\$1"', pretool)
if not prefix:
    raise SystemExit("fail_closed prefix not found in pre-tool.sh")
if f"prefixed with `{prefix.group(1).strip()}`" not in docs:
    raise SystemExit(f"troubleshooting does not name the PreToolUse prefix {prefix.group(1)!r}")
pretool_messages = re.findall(r'fail_closed "([^"]*\$CURRENT_BRANCH[^"]*)"', pretool)
if len(pretool_messages) != 3:
    raise SystemExit(f"expected three PreToolUse branch guard messages, found {pretool_messages!r}")
core_hook_messages = [m for m in messages if "Commit to " in m or "Direct-to-" in m]
hook_rendered = sorted(m.replace("ERROR: ", "", 1).replace("$BRANCH", "main") for m in core_hook_messages)
pretool_rendered = sorted(m.replace("$CURRENT_BRANCH", "main") for m in pretool_messages)
if hook_rendered != pretool_rendered:
    raise SystemExit(f"PreToolUse wording differs from commit-msg: {pretool_rendered!r} vs {hook_rendered!r}")
if "Committing directly to 'main' is not allowed." in docs:
    raise SystemExit("troubleshooting still quotes a guard message the hook never prints")
if "direct commits are intentional for this project" in docs:
    raise SystemExit("troubleshooting still claims direct-push allows every direct commit")
if "only for `chore` and `docs`" not in docs:
    raise SystemExit("troubleshooting does not state the chore/docs direct-push limit")
PY
}

@test "troubleshooting numbered sections are unique and sequential" {
  python3 - "$REPO_ROOT/docs/troubleshooting.md" <<'PY'
import pathlib
import re
import sys

numbers = [int(n) for n in re.findall(r"(?m)^## (\d+)\. ", pathlib.Path(sys.argv[1]).read_text())]
if numbers != list(range(len(numbers))):
    raise SystemExit(f"section numbers are not 0..N in order: {numbers}")
PY
}

@test "troubleshooting executable-bit fix covers every shipped Claude hook script" {
  python3 - "$REPO_ROOT/templates/project/.claude/hooks" "$REPO_ROOT/docs/troubleshooting.md" <<'PY'
import pathlib
import sys

hooks = sorted(p.name for p in pathlib.Path(sys.argv[1]).glob("*.sh"))
docs = pathlib.Path(sys.argv[2]).read_text()
try:
    section = docs.split("### Hooks not executable", 1)[1].split("\n### ", 1)[0]
except IndexError:
    raise SystemExit("Hooks not executable section not found")
if "chmod +x .claude/hooks/*.sh" not in section:
    raise SystemExit("executable-bit fix does not cover all .claude/hooks/*.sh scripts")
missing = [name for name in hooks if f"`{name}`" not in section]
if missing:
    raise SystemExit(f"executable-bit section does not name shipped hooks: {missing}")
for git_hook in ("pre-commit", "commit-msg", "post-commit", "post-merge"):
    if f".git/hooks/{git_hook}" not in section or f".husky/{git_hook}" not in section:
        raise SystemExit(f"executable-bit fix misses {git_hook} for husky or stealth installs")
PY
}

@test "public doc shell examples resolve Rig state paths instead of bare .rig/memory" {
  python3 - "$REPO_ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
bad = []
for rel in ("README.md", "docs/troubleshooting.md", "docs/customizing.md", "docs/agent-install.md"):
    text = (root / rel).read_text()
    for block in re.findall(r"```(?:bash|sh)\n(.*?)```", text, re.S):
        for line in block.splitlines():
            if re.search(r"(?<![\w$/{.-])\.rig/(memory|install-targets)", line):
                bad.append(f"{rel}: {line.strip()}")
readme = (root / "README.md").read_text()
for stale in ("`.rig/memory/tips/`", "`.rig/memory/.rig-tips-disabled`"):
    if stale in readme:
        bad.append(f"README.md: {stale}")
if bad:
    raise SystemExit("bare .rig state paths fail in stealth installs:\n" + "\n".join(bad))
PY
}

@test "shipped guidance names the root for Rig state paths and catches seeded ambiguity" {
  python3 - "$REPO_ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
guidance = sorted((root / "templates").rglob("*.md"))
bare_rig = re.compile(r"(?<![\w/$<])(?:\./)?\.rig/")
bare_repo = re.compile(r"(?<![\w/$<,-])(?:docs|tests|templates)/")
def unresolved(text):
    found = []
    in_fence = False
    for number, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        if bare_rig.search(line):
            found.append((number, "Rig", line.strip()))
        if bare_repo.search(line) and "from the project repository root" not in line.lower():
            found.append((number, "repository", line.strip()))
    return found

errors = []
for path in guidance:
    if not path.is_file():
        continue
    for number, kind, line in unresolved(path.read_text()):
        errors.append(f"{path.relative_to(root)}:{number}: unresolved {kind} root: {line}")

seed = "Write the note to `.rig/memory/ERRORS.md` and update `docs/INDEX.md`."
if {kind for _, kind, _ in unresolved(seed)} != {"Rig", "repository"}:
    errors.append("seeded ambiguity did not trigger both path checks")
if errors:
    raise SystemExit("ambiguous shipped guidance paths:\n" + "\n".join(errors))
PY
}

@test "install docs do not reference the never-created PROFILE.md" {
  run grep -n "your-ai-contexts" "$REPO_ROOT/README.md" "$REPO_ROOT/docs/agent-install.md" \
    "$REPO_ROOT/docs/troubleshooting.md" "$REPO_ROOT/docs/customizing.md"
  [ "$status" -eq 1 ]
  run grep -rn "PROFILE_PATH" "$REPO_ROOT/install.sh" "$REPO_ROOT/templates/global"
  [ "$status" -eq 1 ]
  grep -q "^\*\*Correction (2026-11-18):\*\* This decision no longer describes shipped behaviour" \
    "$REPO_ROOT/docs/decisions.md"
}

@test "agent-install new-machine setup does not hardcode repo tracking or rely on a cloned .rigpath" {
  python3 - "$REPO_ROOT/docs/agent-install.md" <<'PY'
import pathlib
import sys

docs = pathlib.Path(sys.argv[1]).read_text()
try:
    section = docs.split("### 7 — New machine setup", 1)[1].split("\n### ", 1)[0]
except IndexError:
    raise SystemExit("new machine setup section not found")
if "--tracking repo" in section:
    raise SystemExit("new machine example hardcodes --tracking repo")
if "read it to know where" in section:
    raise SystemExit("new machine setup tells users to read .rigpath from a fresh clone")
if ".git/info/exclude" not in section:
    raise SystemExit("new machine setup does not explain why .rigpath is absent")
PY
}

@test "agent-install post-install checklist checks stealth git hooks and avoids repo-only Bats" {
  python3 - "$REPO_ROOT/docs/agent-install.md" <<'PY'
import pathlib
import sys

docs = pathlib.Path(sys.argv[1]).read_text()
section = docs.split("## Post-install checklist", 1)[1]
if "bats tests/" in section:
    raise SystemExit("post-install checklist tells end users to run repo-only Bats")
for hook in ("commit-msg", "filter-commit-message-inplace.sh"):
    if f".git/hooks/{hook}" not in section:
        raise SystemExit(f"post-install checklist does not check stealth .git/hooks/{hook}")
PY
}

@test "README documents RIG_INSTALLER_SRC used by the upgrade commands" {
  grep -q 'RIG_INSTALLER_SRC' "$REPO_ROOT/templates/global/commands/rig-self-upgrade.md"
  grep -q 'export RIG_INSTALLER_SRC=/path/to/the-rig' "$REPO_ROOT/README.md"
  grep -q 'not by `install.sh` itself' "$REPO_ROOT/README.md"
  run grep -n 'RIG_INSTALLER_SRC' "$REPO_ROOT/install.sh"
  [ "$status" -eq 1 ]
}

@test "public memory inventories list every scaffolded memory document" {
  python3 - "$REPO_ROOT" <<'PY'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
names = {path.name for path in (root / "templates/project/.rig/memory").glob("*.md")}
readme = next(line for line in (root / "README.md").read_text().splitlines()
              if line.startswith("| Memory system |"))
brief = next(line for line in (root / "PROJECT_BRIEF.md").read_text().splitlines()
             if line.startswith("- **Memory system**:"))
for document, row in (("README.md", readme), ("PROJECT_BRIEF.md", brief)):
    missing = sorted(name for name in names if name not in row)
    if missing:
        raise SystemExit(f"{document} memory inventory omits: {', '.join(missing)}")
PY
}

@test "release verification lists every hosted CI job" {
  python3 - "$REPO_ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
workflow = (root / ".github/workflows/ci.yml").read_text()
checks = (root / "docs/release-verification.md").read_text().split(
    "## Required hosted checks", 1)[1].split("\n## ", 1)[0]
job_names = re.findall(r"(?m)^    name:\s*(.+)$", workflow)
if not job_names:
    raise SystemExit("CI workflow has no named jobs")
for name in job_names:
    documented = name.split(" (", 1)[0] if "${{" in name else name
    if documented not in checks:
        raise SystemExit(f"release verification omits CI job: {name}")
PY
}

@test "tracked files contain no merge conflict markers" {
  # A merge resolution that keeps ">>>>>>> <ref>" leaves a marker in the tree.
  # Nothing caught it: the docs checks read prose, and no test parses the
  # changelog. The same script is runnable before a commit.
  run python3 "$REPO_ROOT/installer/check-conflict-markers.py" "$REPO_ROOT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "no doc repeats a section heading or a singleton metadata block" {
  # Merge resolutions kept both sides: whole sections duplicated, and so did
  # the "**Status:**" / "**Decision:**" / "**Reviewed:**" paragraphs that open
  # a document. README.md is included because it is the most-read document and
  # duplicated its Requirements section twice. The heading rule is scoped to
  # tracked prose, and is fence-aware, because a fenced example may
  # legitimately repeat a heading.
  python3 - "$REPO_ROOT" <<'PYEOF'
import pathlib, sys
from collections import Counter

root = pathlib.Path(sys.argv[1])
singletons = ("**Status:**", "**Reviewed:**", "**Decision:**")
bad = []
paths = sorted((root / "docs").glob("*.md")) + [root / "README.md"]
for path in paths:
    in_fence = False
    heads, metas = [], []
    for line in path.read_text(errors="replace").splitlines():
        if line.lstrip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        if line.startswith("## "):
            heads.append(line[3:].strip())
        for label in singletons:
            if line.startswith(label):
                metas.append(label)
    dupes = {k: c for k, c in Counter(heads).items() if c > 1}
    if dupes:
        bad.append(f"{path.name}: duplicate headings {dupes}")
    repeated = {k: c for k, c in Counter(metas).items() if c > 1}
    if repeated:
        bad.append(f"{path.name}: repeated metadata blocks {repeated}")
if bad:
    raise SystemExit("duplicated document structure:\n" + "\n".join(bad))
PYEOF
}

@test "no doc repeats an identical table row" {
  # The same merge failure duplicates rows instead of sections. Only fully
  # identical rows are flagged: the same first cell may legitimately appear in
  # different rows of an audit table. Fenced examples are skipped.
  python3 - "$REPO_ROOT" <<'PYEOF'
import pathlib, sys
from collections import Counter

root = pathlib.Path(sys.argv[1])
bad = []
for path in sorted((root / "docs").glob("*.md")) + [root / "README.md"]:
    in_fence = False
    table = []
    for line in path.read_text(errors="replace").splitlines() + [""]:
        if line.lstrip().startswith("```"):
            in_fence = not in_fence
            table = []
            continue
        if in_fence:
            continue
        if line.startswith("|"):
            table.append(line.strip())
            continue
        if table:
            dupes = {r: c for r, c in Counter(table).items()
                     if c > 1 and not set(r) <= set("|-: ")}
            if dupes:
                bad.append(f"{path.name}: {len(dupes)} duplicated row(s)")
            table = []
if bad:
    raise SystemExit("identical table rows repeated:\n" + "\n".join(bad))
PYEOF
}

@test "changelog keeps one change-type section per release" {
  # v1.6.0 carried a second "### Added" / "### Changed" block with no version
  # heading above it. A version-heading check cannot see that, and neither can
  # the heading or row guards, because the duplicate is valid text. Keep a
  # Changelog permits each type once per release, so this is objective.
  python3 - "$REPO_ROOT/CHANGELOG.md" <<'PYEOF'
import pathlib, sys

version, seen = None, set()
for number, line in enumerate(pathlib.Path(sys.argv[1]).read_text().splitlines(), 1):
    if line.startswith("## ["):
        version, seen = line[3:].strip(), set()
    elif line.startswith("### "):
        if line in seen:
            raise SystemExit(f"duplicate {line!r} in {version} at line {number}")
        seen.add(line)
PYEOF
}

@test "global rig rule headers name both provider install roots" {
  # The same template ships to two roots (install.sh mirrors rig-rules to the
  # Codex global root). A header that names only the Claude root is accurate
  # for one provider and wrong for the other (#986).
  for rule in "$REPO_ROOT"/templates/global/rig-rules/*.md; do
    grep -Fq '$CLAUDE_CONFIG_DIR/rig-rules/' "$rule" \
      || { echo "missing Claude rule root in $rule"; false; }
    grep -Fq '$CODEX_HOME/rig-rules/' "$rule" \
      || { echo "missing Codex rule root in $rule"; false; }
    grep -Fq 'otherwise ~/.agents/rig-rules/' "$rule" \
      || { echo "missing CODEX_HOME-unset fallback in $rule"; false; }
    grep -Fq 'installer/capabilities.v1.json' "$rule" \
      || { echo "missing capability declaration in $rule"; false; }
    grep -Fq '.rig-global-manifest' "$rule" \
      || { echo "missing manifest reference in $rule"; false; }
  done
}

@test "provider issue templates carry the verification.md provider evidence fields" {
  # The templates must ask for the evidence "Provider claims" requires, so a
  # provider ticket cannot be filed with a version-free description (#986).
  for template in "$REPO_ROOT"/.github/ISSUE_TEMPLATE/*.md; do
    for field in "Provider and surface" "Observed version range" "Channel" \
                 "Fixed-in version" "Current stable" "Prior art" "Coexistence" "Probe"; do
      grep -Fq "**$field**" "$template" \
        || { echo "missing provider field '$field' in $template"; false; }
    done
    grep -Fq 'Provider claims' "$template" \
      || { echo "missing Provider claims reference in $template"; false; }
    grep -Fq '$RIG_DIR/rules/verification.md' "$template" \
      || { echo "Provider claims reference must use the canonical rule path in $template"; false; }
    shipped="$REPO_ROOT/templates/project/.github/ISSUE_TEMPLATE/$(basename "$template")"
    [ -f "$shipped" ] \
      || { echo "missing shipped parity copy: $shipped"; false; }
  done
}

@test "upgrade runbook links resolve and its examples match real flags" {
  python3 - "$REPO_ROOT" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
runbook = root / "docs/upgrade-runbook.md"
if not runbook.is_file():
    raise SystemExit("docs/upgrade-runbook.md is missing")
doc = runbook.read_text()
readme = (root / "README.md").read_text()
index = (root / "docs/INDEX.md").read_text()

if "docs/upgrade-runbook.md" not in readme:
    raise SystemExit("README does not link the upgrade runbook")
if "[`upgrade-runbook.md`](upgrade-runbook.md)" not in index:
    raise SystemExit("docs/INDEX.md has no upgrade-runbook row")

for target in re.findall(r"\]\(([^)#]+)(?:#[^)]*)?\)", doc):
    if target.startswith(("http://", "https://", "mailto:")):
        continue
    if not (runbook.parent / target).resolve().is_file():
        raise SystemExit(f"runbook link does not resolve: {target}")

for number, line in enumerate(doc.splitlines(), 1):
    if "upgrade rollback" in line and "--" in line:
        if "--dry-run" not in line and "--confirm" not in line:
            raise SystemExit(
                f"line {number}: rollback example lacks --dry-run/--confirm: {line.strip()}"
            )

for number, line in enumerate(doc.splitlines(), 1):
    if "install.sh" in line and "--scope" in line:
        raise SystemExit(
            f"line {number}: --scope is a /rig-self-upgrade flag, not an install.sh flag"
        )

if not re.search(r"`--strategy interactive`\s+still prompts per file", doc):
    raise SystemExit("runbook does not document the --strategy interactive exception")

install = (root / "install.sh").read_text()
pending = "**not in this tree**" in doc
has_963 = "manifest_render_values()" in install
if has_963 and pending:
    raise SystemExit("#963 has merged; drop the pending label from the runbook")
if not has_963 and not pending:
    raise SystemExit("runbook presents #963 behavior without the pending label")
PY
}

@test "capture retention doc matches the rig-capture constants" {
  run python3 - "$REPO_ROOT" <<'PY'
import pathlib
import sys
root = pathlib.Path(sys.argv[1])
capture = (root / "templates/project/bin/rig-capture").read_text()
doc = (root / "docs/customizing.md").read_text()
for constant, value, phrase in (
    ("CAPTURE_MAX_AGE_DAYS", "30", "at least 30 days old"),
    ("CAPTURE_MAX_FILES", "20", "at most 20 files"),
    ("CAPTURE_MAX_BYTES", "104857600", "100 MiB\n(104,857,600 bytes)"),
):
    if f"{constant}={value}" not in capture:
        raise SystemExit(f"rig-capture {constant} is no longer {value}; update docs/customizing.md")
    if phrase not in doc:
        raise SystemExit(f"docs/customizing.md no longer states {phrase!r} for {constant}")
print("ok: capture bounds match the code")
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "lanes docs cover worktree and clone isolation plus cross-lane prohibitions" {
  local workflow="$REPO_ROOT/templates/project/.rig/processes/LANES_WORKFLOW.md"
  local command="$REPO_ROOT/templates/project/.claude/commands/rig-lanes.md"
  local doc="$REPO_ROOT/docs/rig-lanes.md"
  local file

  for file in "$workflow" "$command" "$doc"; do
    [ -f "$file" ] || {
      echo "missing lanes doc: $file"
      return 1
    }
    for phrase in \
      'git worktree add' \
      'git clone --no-hardlinks' \
      'rev-parse --absolute-git-dir' \
      '`.git` file pointer' \
      "another lane's worktree" \
      'git commit' 'git rebase' 'git push' 'git stash' 'git checkout' \
      'while a Bats run is executing it'; do
      grep -Fq -- "$phrase" "$file" || {
        echo "$(basename "$file") omits lanes isolation guidance: $phrase"
        return 1
      }
    done
    if grep -Fq 'rev-parse --git-dir' "$file"; then
      echo "$(basename "$file") still recommends relative rev-parse --git-dir"
      return 1
    fi
  done
}

@test "customizing and security docs state untrusted-content and footprint limits" {
  python3 - "$REPO_ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
doc = (root / "docs/customizing.md").read_text()
security = (root / "templates/project/.rig/rules/security.md").read_text()
for text, label in ((doc, "customizing.md"), (security, "security.md")):
    normalized = re.sub(r"\s+", " ", text.replace("**", "").replace("`", ""))
    if "prompt-injection" not in normalized:
        raise SystemExit(f"{label} does not state the prompt-injection limit")
    if "not prompt-injection enforcement" not in normalized:
        raise SystemExit(f"{label} does not label the heuristic as not prompt-injection enforcement")
    if "MCP" not in text or "unmeasured" not in normalized:
        raise SystemExit(f"{label} does not state MCP/tool schema cost is unmeasured")
if "| `untrusted_content_hygiene` |" not in doc or "| `context_footprint` |" not in doc:
    raise SystemExit("customizing.md doctor table omits the new #1206 checks")
for phrase in ("never rewrite files", "install-time", "user-owned", "symlinks",
               "zero-width/bidi/tag"):
    if phrase not in doc:
        raise SystemExit(f"customizing.md #1206 docs omit {phrase!r}")
if "On a fresh install" not in security or "untrusted repository content" not in security:
    raise SystemExit("security.md lacks fresh-install untrusted-content framing")
if "never rewrites files" not in security or "symlinks" not in security:
    raise SystemExit("security.md omits read-only/symlink scanner limits")
PY
}

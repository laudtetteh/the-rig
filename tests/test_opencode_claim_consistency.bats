#!/usr/bin/env bats
#
# tests/test_opencode_claim_consistency.bats
#
# The class-level regression for #933: every OpenCode delivery claim is stated
# once in installer/opencode-capabilities.json, rendered into
# OPEN_CODE_BOUNDARY, and checked against the adapters, generated artifacts,
# docs, and the parity matrix. A capability may not be denied while its
# evidence artifact exists, and a delivered capability may not be described as
# unavailable anywhere a user reads it.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$(mktemp -d)"
}

teardown() { rm -rf "$FIXTURE"; }

# Shared checker used by the real tree and the synthetic fixture. It fails on
# any manifest/disk disagreement, any denial that names an adapter that ships,
# and any surface that calls a delivered capability unavailable.
run_claim_check() {
  python3 - "$1" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1]).resolve()
sys.path.insert(0, str(root / "installer"))
import opencode_workflow_contract as contract

manifest = contract.CAPABILITIES
effective = contract.effective_capabilities()
boundary = contract.OPEN_CODE_BOUNDARY
flat_boundary = re.sub(r"\s+", " ", boundary)
problems = []

# 1. A delivered claim needs the artifact that supports it; a denial needs the
#    artifact to be absent. This is the seed (#932/#933): keep the manifest at
#    delivered, delete the adapter, and the check must fail.
for capability, row in manifest.items():
    path = contract._evidence_path(row["evidence"])
    if row["status"] == "delivered" and not path.is_file():
        problems.append(f"{capability}: delivered but evidence is missing: {row['evidence']}")
    if effective[capability]["effective_status"] != row["status"]:
        problems.append(
            f"{capability}: manifest says {row['status']} but effective status is "
            f"{effective[capability]['effective_status']} (evidence {row['evidence']})"
        )
    if row["status"] == "gated" and path.exists():
        problems.append(f"{capability}: gated but evidence exists: {row['evidence']}")

# 2. A denial may not name an adapter that ships beside it.
plugins = root / "templates/project/.opencode/plugins"
adapters = sorted(path.stem for path in plugins.glob("rig-*.ts"))
for adapter in adapters:
    # A command name may contain an adapter stem (rig-session-name); only a
    # standalone mention is a denial naming the adapter.
    if re.search(rf"(?<![A-Za-z0-9_-]){re.escape(adapter)}(?![A-Za-z0-9_-])", boundary):
        problems.append(f"boundary names the shipped adapter {adapter}")

# 3. The boundary uses the manifest's own delivery and denial fragments, so a
#    status flip changes the rendered sentence in exactly one place.
for capability, row in effective.items():
    if row["effective_status"] == "delivered":
        marker = row.get("boundary_delivery", "")
        if marker and marker not in flat_boundary:
            problems.append(f"{capability}: boundary is missing delivery text {marker!r}")
    else:
        denial = row.get("boundary_denial", "")
        if denial and denial not in flat_boundary:
            problems.append(f"{capability}: boundary is missing denial text {denial!r}")

# 4. No surface may describe a delivered capability as unavailable.
UNAVAILABLE = (
    "unavailable",
    "not installed",
    "does not install",
    "remains gated",
    "stays gated",
    "not implemented",
)
SURFACES = (
    "README.md",
    "docs/how-it-works.md",
    "docs/customizing.md",
    "docs/opencode-runtime-contract.md",
    "docs/opencode-mutation-contract.md",
    "docs/opencode-lifecycle-adapter-plan.md",
    "docs/opencode-parity-acceptance-matrix.md",
    "templates/project/.claude/commands/rig-help.md",
)


def sentences(text):
    flat = re.sub(r"\s+", " ", text)
    return re.split(r"(?<=[.;:])\s+|\s*\|\s*", flat)


for relative in SURFACES:
    path = root / relative
    if not path.is_file():
        problems.append(f"missing surface: {relative}")
        continue
    text = path.read_text(encoding="utf-8")
    lowered = text.lower()
    for capability, row in effective.items():
        if row["effective_status"] != "delivered":
            continue
        for phrase in row.get("denial_phrases", []):
            if phrase.lower() in lowered:
                problems.append(f"{relative}: denies delivered {capability}: {phrase!r}")
        for term in row.get("claim_terms", []):
            for sentence in sentences(text):
                candidate = sentence.lower()
                if term.lower() not in candidate:
                    continue
                for token in UNAVAILABLE:
                    if token in candidate:
                        problems.append(
                            f"{relative}: calls delivered {capability} unavailable near "
                            f"{term!r}: {sentence.strip()[:160]!r}"
                        )
                        break

if problems:
    raise SystemExit("OpenCode capability claims disagree:\n" + "\n".join(problems))
PY
}

stage_fixture() {
  cp -R "$REPO_ROOT/installer" "$FIXTURE/installer"
  mkdir -p "$FIXTURE/templates/project" "$FIXTURE/docs"
  cp -R "$REPO_ROOT/templates/project/.opencode" "$FIXTURE/templates/project/.opencode"
  cp -R "$REPO_ROOT/templates/project/.claude" "$FIXTURE/templates/project/.claude"
  cp -R "$REPO_ROOT/templates/project/bin" "$FIXTURE/templates/project/bin"
  cp "$REPO_ROOT/README.md" "$FIXTURE/README.md"
  cp "$REPO_ROOT"/docs/how-it-works.md "$REPO_ROOT"/docs/customizing.md \
     "$REPO_ROOT"/docs/opencode-runtime-contract.md "$REPO_ROOT"/docs/opencode-mutation-contract.md \
     "$REPO_ROOT"/docs/opencode-lifecycle-adapter-plan.md \
     "$REPO_ROOT"/docs/opencode-parity-acceptance-matrix.md "$FIXTURE/docs/"
}

@test "the capability manifest agrees with the adapters and the composed boundary" {
  run run_claim_check "$REPO_ROOT"
  [ "$status" -eq 0 ]
}

@test "a delivered capability whose adapter is deleted fails the check" {
  # Seed from #932: the manifest still says delivered, the adapter is gone.
  stage_fixture
  run run_claim_check "$FIXTURE"
  [ "$status" -eq 0 ]
  rm -f "$FIXTURE/templates/project/.opencode/plugins/rig-session.ts"
  run run_claim_check "$FIXTURE"
  [ "$status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "binding: delivered but evidence is missing"
}

@test "a boundary denial that names a shipped adapter fails the check" {
  # Seed from #932: the adapter ships, the boundary denies it anyway.
  stage_fixture
  run run_claim_check "$FIXTURE"
  [ "$status" -eq 0 ]
  python3 - "$FIXTURE" <<'PY'
import pathlib
import sys
path = pathlib.Path(sys.argv[1]) / "installer/opencode_workflow_contract.py"
text = path.read_text()
text = text.replace(
    "OPEN_CODE_BOUNDARY = compose_boundary()",
    "OPEN_CODE_BOUNDARY = compose_boundary() + \" It does not install rig-session.\"",
)
path.write_text(text)
PY
  run run_claim_check "$FIXTURE"
  [ "$status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "boundary names the shipped adapter rig-session"
}

@test "a doc that calls a delivered capability unavailable fails the check" {
  stage_fixture
  run run_claim_check "$FIXTURE"
  [ "$status" -eq 0 ]
  printf '\nSession binding is unavailable in OpenCode.\n' >> "$FIXTURE/README.md"
  run run_claim_check "$FIXTURE"
  [ "$status" -ne 0 ]
  printf '%s' "$output" | grep -Fq "denies delivered binding"
}

@test "generated OpenCode commands and skills never deny a delivered capability" {
  run python3 "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$FIXTURE/commands" --base-branch main \
    "$REPO_ROOT"/templates/project/.claude/commands/rig-*.md
  [ "$status" -eq 0 ]
  run python3 "$REPO_ROOT/installer/generate-opencode-skills.py" \
    --output "$FIXTURE/skills" --base-branch main \
    "$REPO_ROOT"/templates/project/.claude/commands/rig-*.md
  [ "$status" -eq 0 ]
  python3 - "$REPO_ROOT" "$FIXTURE" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
generated = pathlib.Path(sys.argv[2])
sys.path.insert(0, str(root / "installer"))
import opencode_workflow_contract as contract

UNAVAILABLE = ("unavailable", "not installed", "does not install", "remains gated", "stays gated", "not implemented")
texts = {}
for path in (generated / "commands").glob("rig-*.md"):
    texts[str(path)] = path.read_text(encoding="utf-8")
for path in (generated / "skills").glob("rig-*/SKILL.md"):
    texts[str(path)] = path.read_text(encoding="utf-8")
assert texts, "no generated OpenCode artifacts"
problems = []
for capability, row in contract.effective_capabilities().items():
    if row["effective_status"] != "delivered":
        continue
    for phrase in row.get("denial_phrases", []):
        for name, text in texts.items():
            if phrase.lower() in text.lower():
                problems.append(f"{name}: denies delivered {capability}: {phrase!r}")
    for term in row.get("claim_terms", []):
        for name, text in texts.items():
            flat = re.sub(r"\s+", " ", text)
            for sentence in re.split(r"(?<=[.;:])\s+|\s*\|\s*", flat):
                candidate = sentence.lower()
                if term.lower() not in candidate:
                    continue
                for token in UNAVAILABLE:
                    if token in candidate:
                        problems.append(f"{name}: calls {capability} unavailable near {term!r}")
                        break
if problems:
    raise SystemExit("\n".join(problems))
PY
}

@test "the parity matrix status table agrees with the capability manifest" {
  python3 - "$REPO_ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
sys.path.insert(0, str(root / "installer"))
import opencode_workflow_contract as contract

matrix = (root / "docs/opencode-parity-acceptance-matrix.md").read_text(encoding="utf-8")
rows = {}
for line in matrix.splitlines():
    match = re.fullmatch(r"\|\s*`([a-z_]+)`\s*\|\s*(delivered|gated|partial)\s*\|.*\|", line)
    if match:
        rows[match.group(1)] = match.group(2)
assert rows, "no capability status table found in the parity matrix"
problems = []
for capability, row in contract.CAPABILITIES.items():
    if capability not in rows:
        problems.append(f"{capability}: missing from the parity matrix")
    elif rows[capability] != row["status"]:
        problems.append(
            f"{capability}: matrix says {rows[capability]}, manifest says {row['status']}"
        )
for capability in rows.keys() - contract.CAPABILITIES.keys():
    problems.append(f"{capability}: matrix row has no manifest capability")
if problems:
    raise SystemExit("\n".join(problems))
PY
}

@test "each row composes from its own status and every gated row is emitted" {
  python3 - "$REPO_ROOT" <<'PY'
import re
import sys

sys.path.insert(0, sys.argv[1] + "/installer")
import opencode_workflow_contract as contract


def flat(text):
    return " ".join(text.split())


def gated(capabilities, capability):
    return {**capabilities, capability: {**capabilities[capability], "effective_status": "gated"}}


base = contract.effective_capabilities()
rows = contract.CAPABILITIES

# Resolution stands alone when binding is gated: the #932 scenario must be
# representable instead of silently dropping the still-delivered resolution.
body = flat(contract.compose_boundary(gated(base, "binding")))
assert "a project-scoped session-binding adapter" not in body
assert rows["binding"]["boundary_denial"] in body
assert "It resolves an exact session from `OPENCODE_SESSION_ID`" in body
assert "The `/rig-session-end` command renders into the OpenCode command and skill set." in body

# wrap_command degrades independently of the session rows. The command claim
# belongs to this row alone: `/rig-session-end` may appear only in the denial, never in
# a sentence that says it runs.
body = flat(contract.compose_boundary(gated(base, "wrap_command")))
assert rows["wrap_command"]["boundary_denial"] in body
assert "The `/rig-session-end` command renders" not in body
assert "so `/rig-session-end`" not in body
for sentence in re.split(r"(?<=[.;:])\s+", body):
    if "/rig-session-end" in sentence:
        assert "unavailable" in sentence, sentence

# Each observation row degrades in place without dropping the others.
for capability in ("prompt_context_observation", "compaction_observation", "end_observed"):
    body = flat(contract.compose_boundary(gated(base, capability)))
    assert rows[capability]["boundary_denial"] in body, capability
    assert rows[capability]["boundary_delivery"] not in body, capability

# With every row gated, every denial is emitted and no delivery sentence remains.
all_gated = {name: {**row, "effective_status": "gated"} for name, row in base.items()}
body = flat(contract.compose_boundary(all_gated))
for capability, row in rows.items():
    assert row["boundary_denial"] in body, capability
    marker = row.get("boundary_delivery", "")
    if marker:
        assert marker not in body, capability
PY
}

@test "deleting an observation adapter or the wrap command degrades the boundary in place" {
  stage_fixture
  rm -f "$FIXTURE/templates/project/.opencode/plugins/rig-lifecycle.ts"
  rm -f "$FIXTURE/templates/project/.claude/commands/rig-session-end.md"
  python3 - "$FIXTURE" <<'PY'
import sys

sys.path.insert(0, sys.argv[1] + "/installer")
import opencode_workflow_contract as contract

body = " ".join(contract.OPEN_CODE_BOUNDARY.split())
rows = contract.CAPABILITIES
for capability in ("prompt_context_observation", "compaction_observation", "wrap_command"):
    assert rows[capability]["boundary_denial"] in body, capability
assert "prompt admission and context snapshots" not in body
assert "The `/rig-session-end` command renders" not in body
# The still-present event observer keeps its delivered sentence.
assert rows["end_observed"]["boundary_delivery"] in body
PY
}

@test "doctor and preflight report the capability manifest's statuses" {
  mkdir -p "$FIXTURE/doctor/.rig/memory" "$FIXTURE/doctor/bin"
  cp "$REPO_ROOT/templates/project/bin/rig" "$REPO_ROOT/templates/project/bin/rig-path.py" "$FIXTURE/doctor/bin/"
  chmod +x "$FIXTURE/doctor/bin/rig"
  cp -R "$REPO_ROOT/templates/project/.opencode" "$FIXTURE/doctor/.opencode"
  git -C "$FIXTURE/doctor" init -q
  printf '{"schema_version":1,"agents":["opencode"]}\n' > "$FIXTURE/doctor/.rig/install-targets.json"
  python3 - "$FIXTURE/doctor" <<'PY'
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
paths = []
for adapter in ("rig-guard", "rig-session", "rig-lifecycle", "rig-observer"):
    paths.append(f".opencode/plugins/{adapter}.ts")
    paths.append(f".opencode/{adapter}/core.mjs")
(root / ".rig/memory/.rig-manifest").write_text(
    "\n".join(f"deadbeef {path}" for path in paths) + "\n", encoding="utf-8"
)
(root / ".rig/memory/.rig-manifest.json").write_text(
    json.dumps({"entries": {path: {"owner": "rig", "source": "opencode-native", "provider": "opencode"} for path in paths}}),
    encoding="utf-8",
)
PY
  # Doctor exits nonzero in this minimal fixture for unrelated missing state;
  # the OpenCode details are what this check compares.
  run "$FIXTURE/doctor/bin/rig" doctor --json
  python3 - "$REPO_ROOT" "$output" <<'PY'
import json
import sys

sys.path.insert(0, sys.argv[1] + "/installer")
import opencode_workflow_contract as contract

checks = {item["name"]: item for item in json.loads(sys.argv[2])["checks"]}
text = " ".join(item["detail"] for name, item in checks.items() if name.startswith("opencode"))

# Each row maps to the doctor detail that states its truth. A capability flip
# fails here until the doctor text changes with it.
expectations = {
    "binding": (["session binding installed"], ["session binding is not recorded", "missing session-binding adapter"]),
    "resolution": (["exact resolution and wrap work when OPENCODE_SESSION_ID"], ["session binding is not recorded", "missing session-binding adapter"]),
    "prompt_context_observation": (["observed but not injected"], ["observer is not recorded", "missing prompt/context"]),
    "compaction_observation": (["observed but not injected"], ["observer is not recorded", "missing prompt/context"]),
    "end_observed": (["durable end is observed"], ["event observation is not recorded", "missing event observer"]),
    "compaction_injection": (["compaction records are injected"], ["not injected"]),
    "end_consumed": (["end is consumed"], ["not enforced at"]),
    "wrap_command": (["wrap work when OPENCODE_SESSION_ID"], ["session binding is not recorded", "missing session-binding adapter"]),
    "wrap_obligation": (["wrap obligations are installed"], ["wrap obligations are not installed"]),
    "subagent_control": (["subagent control policy is applied"], ["subagent control remains unavailable", "no subagent control policy is applied"]),
    "global_delivery": (["global delivery is available"], ["global delivery and subagent control are unavailable"]),
}
for capability, (delivered, gated) in expectations.items():
    expected = delivered if contract.CAPABILITIES[capability]["status"] == "delivered" else gated
    assert any(phrase in text for phrase in expected), (capability, contract.CAPABILITIES[capability]["status"], expected)
for capability, row in contract.CAPABILITIES.items():
    if row["status"] != "delivered":
        continue
    for phrase in row.get("denial_phrases", []):
        assert phrase.lower() not in text.lower(), (capability, phrase)
# Documented gap: no doctor check reports commit policy yet.
assert "commit policy" not in text.lower() and "commit-policy" not in text.lower()

statuses = contract.CAPABILITIES
observed = [name for name in ("prompt_context_observation", "compaction_observation", "end_observed")
            if statuses[name]["status"] == "delivered"]
expected_lifecycle = ("observation-only" if len(observed) == 3
                      else "partial-observation" if observed else "unsupported")
print(json.dumps({"lifecycle": expected_lifecycle,
                  "global_delivery": "supported" if statuses["global_delivery"]["status"] == "delivered" else "unsupported"}))
PY
  mkdir -p "$FIXTURE/preflight/bin" "$FIXTURE/preflight/project"
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.2\\n"\n' > "$FIXTURE/preflight/bin/opencode"
  chmod +x "$FIXTURE/preflight/bin/opencode"
  git -C "$FIXTURE/preflight/project" init -q
  run env PATH="$FIXTURE/preflight/bin:$PATH" python3 "$REPO_ROOT/installer/render-preflight.py" \
    --manifest "$REPO_ROOT/installer/capabilities.v1.json" --version 1.35.0 --operation install \
    --global-agent none --project-agent opencode --project-enabled \
    --global-destination "$FIXTURE/preflight/global" --project-destination "$FIXTURE/preflight/project"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json
import sys

payload = json.loads(sys.argv[1])["capabilities"]["opencode"]
assert payload["lifecycle"] == "observation-only", payload
assert payload["global_delivery"] == "unsupported", payload
PY
}

@test "preflight derives lifecycle from the manifest instead of a fixed string" {
  mkdir -p "$FIXTURE/preflight/bin" "$FIXTURE/preflight/project" "$FIXTURE/derive"
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.2\\n"\n' > "$FIXTURE/preflight/bin/opencode"
  chmod +x "$FIXTURE/preflight/bin/opencode"
  git -C "$FIXTURE/preflight/project" init -q
  cp -R "$REPO_ROOT/installer" "$FIXTURE/derive/installer"
  python3 - "$FIXTURE/derive/installer/opencode-capabilities.json" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
data = json.loads(path.read_text(encoding="utf-8"))
for row in data["capabilities"]:
    if row["id"] == "prompt_context_observation":
        row["status"] = "gated"
path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY
  run env PATH="$FIXTURE/preflight/bin:$PATH" python3 "$FIXTURE/derive/installer/render-preflight.py" \
    --manifest "$FIXTURE/derive/installer/capabilities.v1.json" --version 1.35.0 --operation install \
    --global-agent none --project-agent opencode --project-enabled \
    --global-destination "$FIXTURE/preflight/global" --project-destination "$FIXTURE/preflight/project"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json
import sys

payload = json.loads(sys.argv[1])["capabilities"]["opencode"]
assert payload["lifecycle"] == "partial-observation", payload
PY
}

@test "every OpenCode surface has a classed capability row with evidence, and every adapter is declared" {
  python3 - "$REPO_ROOT/installer/capabilities.v1.json" <<'PY'
import json
import pathlib
import sys

data = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
rows = [row for row in data["capabilities"] if "opencode" in row.get("agents", [])]
surfaces = {}
for row in rows:
    capability_class = row.get("class") or row.get("surface")
    if capability_class:
        surfaces.setdefault(capability_class, []).append(row)
        assert row.get("evidence"), row["id"]
        assert pathlib.Path(sys.argv[1]).resolve().parents[1].joinpath(row["evidence"]).is_file(), row["evidence"]
for surface in ("Delivery", "Enforcement", "Identity", "Observation"):
    assert surface in surfaces, (surface, sorted(surfaces))
declared = {
    artifact["path"]
    for row in rows
    for artifact in row.get("artifacts", [])
    if isinstance(artifact, dict) and artifact.get("path", "").startswith(".opencode/plugins/")
}
for adapter in ("guard", "session", "lifecycle", "observer"):
    assert f".opencode/plugins/rig-{adapter}.ts" in declared, adapter
PY
  run python3 "$REPO_ROOT/installer/check-capabilities.py" "$REPO_ROOT/installer/capabilities.v1.json"
  [ "$status" -eq 0 ]
}

@test "check-capabilities fails when an adapter ships without a manifest row" {
  stage_fixture
  run python3 "$FIXTURE/installer/check-capabilities.py" "$FIXTURE/installer/capabilities.v1.json"
  [ "$status" -eq 0 ]
  # Seed: a new adapter file exists but no capability row declares it.
  printf 'export default {}\n' > "$FIXTURE/templates/project/.opencode/plugins/rig-extra.ts"
  run python3 "$FIXTURE/installer/check-capabilities.py" "$FIXTURE/installer/capabilities.v1.json"
  [ "$status" -eq 2 ]
  printf '%s' "$output" | grep -Fq "ship without a manifest row: rig-extra"
}

@test "check-capabilities still enforces adapter rows when no capability class is modelled" {
  stage_fixture
  python3 - "$FIXTURE/installer/capabilities.v1.json" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
data = json.loads(path.read_text(encoding="utf-8"))
for row in data["capabilities"]:
    row.pop("class", None)
    row.pop("surface", None)
path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY
  run python3 "$FIXTURE/installer/check-capabilities.py" "$FIXTURE/installer/capabilities.v1.json"
  [ "$status" -eq 0 ]
  printf 'export default {}\n' > "$FIXTURE/templates/project/.opencode/plugins/rig-extra.ts"
  run python3 "$FIXTURE/installer/check-capabilities.py" "$FIXTURE/installer/capabilities.v1.json"
  [ "$status" -eq 2 ]
  printf '%s' "$output" | grep -Fq "ship without a manifest row: rig-extra"
}

@test "the manifest runtime contract matches all four adapter cores" {
  python3 - "$REPO_ROOT" <<'PY'
import json
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
manifest = json.loads((root / "installer/opencode-capabilities.json").read_text(encoding="utf-8"))
tested = list(manifest["tested_versions"])
pinned = manifest["pinned_version"]
assert tested == sorted(tested), tested
problems = []
for adapter in ("guard", "session", "lifecycle", "observer"):
    core = root / f"templates/project/.opencode/rig-{adapter}/core.mjs"
    text = core.read_text(encoding="utf-8")
    tested_match = re.search(r"TESTED_VERSIONS\s*=\s*Object\.freeze\(\[([^\]]*)\]\)", text)
    found = re.findall(r'"([0-9]+\.[0-9]+\.[0-9]+)"', tested_match.group(1)) if tested_match else []
    if found != tested:
        problems.append(f"{adapter}: core TESTED_VERSIONS {found} != manifest {tested}")
    pinned_match = re.search(r'export const SUPPORTED_VERSION = PINNED_VERSION', text)
    pin_match = re.search(r'export const PINNED_VERSION = "([0-9.]+)"', text)
    if not pinned_match or not pin_match or pin_match.group(1) != pinned:
        problems.append(f"{adapter}: pinned version does not match manifest {pinned}")
if problems:
    raise SystemExit("\n".join(problems))
PY
}

@test "preflight falls back instead of crashing on a wrong-shape OpenCode manifest" {
  stage_fixture
  mkdir -p "$FIXTURE/preflight/bin" "$FIXTURE/preflight/project"
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.5\\n"\n' > "$FIXTURE/preflight/bin/opencode"
  chmod +x "$FIXTURE/preflight/bin/opencode"
  git -C "$FIXTURE/preflight/project" init -q
  printf '[]\n' > "$FIXTURE/installer/opencode-capabilities.json"
  run env PATH="$FIXTURE/preflight/bin:$PATH" python3 "$FIXTURE/installer/render-preflight.py" \
    --manifest "$FIXTURE/installer/capabilities.v1.json" --version 1.35.0 --operation install \
    --global-agent none --project-agent opencode --project-enabled \
    --global-destination "$FIXTURE/preflight/global" --project-destination "$FIXTURE/preflight/project"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c 'import json,sys; d=json.load(sys.stdin); dep=[x for x in d["dependencies"] if x["id"]=="opencode"][0]; assert dep["status"] == "ok", dep'
}

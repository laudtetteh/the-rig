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

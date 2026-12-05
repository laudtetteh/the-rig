#!/usr/bin/env bats

# Repository-documentation currency gate (#898).
#
# Documentation currency used to be checked only at release time. These tests
# pin the per-change contract in the shipped prose: /rig-ship classifies the
# change, /rig-review carries a four-check documentation dimension, and the
# process file agrees word-for-word with the command. Each seed below pairs a
# documentation assertion with an evaluated fixture, so every test fails on a
# tree that does not ship the contract.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
SHIP="$REPO_ROOT/templates/project/.claude/commands/rig-ship.md"
REVIEW="$REPO_ROOT/templates/project/.claude/commands/rig-review.md"
WORKFLOW="$REPO_ROOT/templates/project/.rig/processes/SHIP_WORKFLOW.md"
PR_TEMPLATE="$REPO_ROOT/templates/project/.github/PULL_REQUEST_TEMPLATE.md"

@test "ship and workflow classification items agree word-for-word" {
  python3 - "$SHIP" "$WORKFLOW" <<'PY'
import pathlib
import sys

ship = pathlib.Path(sys.argv[1])
workflow = pathlib.Path(sys.argv[2])


def items(path):
    lines = path.read_text().splitlines()
    found = []
    for index, line in enumerate(lines):
        if not line.startswith("- [ ] **Repository docs**"):
            continue
        chunk = [line]
        for following in lines[index + 1:]:
            chunk.append(following)
            if "is a finding." in following:
                break
        else:
            raise SystemExit(f"{path}: unterminated Repository docs item")
        found.append(" ".join(" ".join(chunk).split()))
    return found


ship_items = items(ship)
workflow_items = items(workflow)
if len(ship_items) != 2:
    raise SystemExit(
        f"expected the classification twice in rig-ship.md "
        f"(pre-ship checklist and post-batch audit), found {len(ship_items)}"
    )
if len(workflow_items) != 1:
    raise SystemExit(
        f"expected the classification once in SHIP_WORKFLOW.md, "
        f"found {len(workflow_items)}"
    )
if len(set(ship_items + workflow_items)) != 1:
    raise SystemExit(
        "rig-ship.md and SHIP_WORKFLOW.md classification items differ:\n"
        + "\n---\n".join(ship_items + workflow_items)
    )
for required in (
    "`repository docs updated: <paths>`",
    "`no repository doc: <reason>`",
    'bare "docs" is not a pass',
    "The reason is",
    "is a finding.",
):
    if required not in ship_items[0]:
        raise SystemExit(f"classification item omits {required!r}")
PY
}

@test "a changed command flag with no repository doc and no reason is a finding" {
  python3 - "$SHIP" "$WORKFLOW" <<'PY'
import pathlib
import sys

ship = pathlib.Path(sys.argv[1]).read_text()
workflow = pathlib.Path(sys.argv[2]).read_text()

for name, text in (("rig-ship.md", ship), ("SHIP_WORKFLOW.md", workflow)):
    for phrase in (
        "user-facing surface changed (command,",
        "flag, config key, hook, or visible behaviour",
        "A changed public surface with no repository doc and no reason is a finding.",
    ):
        if " ".join(phrase.split()) not in " ".join(text.split()):
            raise SystemExit(f"{name} omits the changed-surface rule: {phrase!r}")


def classify(public_surface, doc_paths, reason="", rig_docs_only=False):
    """Reference reading of the documented contract."""
    if rig_docs_only:
        return "pass"
    if public_surface and not doc_paths:
        return "pass" if reason.strip() else "finding"
    return "pass"


seed = classify(["new --json flag"], [], "")
if seed != "finding":
    raise SystemExit(f"flag change with no repository doc passed: {seed}")
if classify(["new --json flag"], [], "internal refactor, no behaviour change") != "pass":
    raise SystemExit("a flag change with a stated reason did not pass")
if classify([], ["docs/customizing.md"], "") != "pass":
    raise SystemExit("a repository-doc update did not pass")
PY
}

@test "no repository doc without a reason fails" {
  python3 - "$SHIP" "$WORKFLOW" "$REVIEW" <<'PY'
import pathlib
import re
import sys

ship = " ".join(pathlib.Path(sys.argv[1]).read_text().split())
workflow = " ".join(pathlib.Path(sys.argv[2]).read_text().split())
review = " ".join(pathlib.Path(sys.argv[3]).read_text().split())

for name, text in (("rig-ship.md", ship), ("SHIP_WORKFLOW.md", workflow)):
    if "The reason is required; `no repository doc` alone is not a pass." not in text:
        raise SystemExit(f"{name} does not reject a reasonless classification")
if "a changed public surface with no repository doc and no reason is a finding" not in review.lower():
    raise SystemExit("rig-review.md does not make an unreasoned gap a finding")


def verdict(line):
    match = re.fullmatch(r"no repository doc:\s*(.*)", line.strip())
    if not match:
        return "finding"
    return "pass" if match.group(1).strip() else "finding"


for line, expected in (
    ("no repository doc", "finding"),
    ("no repository doc:", "finding"),
    ("no repository doc:   ", "finding"),
    ("no repository doc: internal refactor, no behaviour change", "pass"),
):
    actual = verdict(line)
    if actual != expected:
        raise SystemExit(f"{line!r}: expected {expected}, got {actual}")
PY
}

@test "provider applicability: a labelled Claude-only surface passes, an unlabelled overclaim fails" {
  python3 - "$REVIEW" <<'PY'
import pathlib
import sys

review = pathlib.Path(sys.argv[1]).read_text()
normalized = " ".join(review.split())

for phrase in (
    "**Provider applicability**",
    "a capability statement names the providers it applies to",
    "A provider-only surface is labelled as such and is never described as the generic path",
    "provider neutrality is not claimed where the code does not deliver it",
    "This applies to repository docs and to shipped template prose.",
):
    if " ".join(phrase.split()) not in normalized:
        raise SystemExit(f"rig-review.md omits provider rule: {phrase!r}")

PROVIDERS = ("Claude Code", "Codex", "OpenCode")


def provider_verdict(sentence, multi_provider=True):
    if not multi_provider:
        return "pass"
    return "pass" if any(provider in sentence for provider in PROVIDERS) else "finding"


seeds = (
    ("In Claude Code only, the lifecycle observer records session events.", "pass"),
    ("Codex exposes a parent ID for API-created child sessions.", "pass"),
    ("The lifecycle observer records every session event.", "finding"),
    ("This is the generic path for session events.", "finding"),
)
for sentence, expected in seeds:
    actual = provider_verdict(sentence)
    if actual != expected:
        raise SystemExit(f"{sentence!r}: expected {expected}, got {actual}")
PY
}

@test "a Rig-docs-only change never requires a repository-doc update" {
  python3 - "$SHIP" "$WORKFLOW" "$REVIEW" <<'PY'
import pathlib
import sys

ship = " ".join(pathlib.Path(sys.argv[1]).read_text().split())
workflow = " ".join(pathlib.Path(sys.argv[2]).read_text().split())
review = " ".join(pathlib.Path(sys.argv[3]).read_text().split())

for name, text in (("rig-ship.md", ship), ("SHIP_WORKFLOW.md", workflow)):
    if "Rig docs only, or shipped template prose" not in text:
        raise SystemExit(f"{name} does not name the Rig-docs-only exemption")
if "A Rig-docs-only change never requires a repository-doc update." not in review:
    raise SystemExit("rig-review.md does not exempt a Rig-docs-only change")


def requires_repository_doc(rig_docs_only, public_surface, doc_paths, reason=""):
    if rig_docs_only:
        return False
    return bool(public_surface and not doc_paths and not reason.strip())


if requires_repository_doc(True, [], [], ""):
    raise SystemExit("a Rig-docs-only change was required to update a repository doc")
if not requires_repository_doc(False, ["new command"], [], ""):
    raise SystemExit("a changed public surface without a doc was accepted")
PY
}

@test "rig-review carries the four-check documentation dimension and classification" {
  python3 - "$REVIEW" <<'PY'
import pathlib
import sys

review = pathlib.Path(sys.argv[1]).read_text()
normalized = " ".join(review.split())

if "## Step 4.6 — Repository documentation check" not in review:
    raise SystemExit("rig-review.md has no repository documentation step")
for check in (
    "**Changed surface named**",
    "**Claim still true**",
    "**Provider applicability**",
    "**Uncovered public surface is a finding**",
):
    if check not in review:
        raise SystemExit(f"rig-review.md omits check: {check}")
if "`repository docs updated: <paths>` or `no repository doc: <reason>`" not in normalized:
    raise SystemExit("rig-review.md does not state the ship classification line")
if "**Documentation currency**" not in review:
    raise SystemExit("rig-review.md has no Documentation currency findings category")
PY
}

@test "ship fallback PR body and the shipped PR template carry the classification" {
  python3 - "$SHIP" "$PR_TEMPLATE" <<'PY'
import pathlib
import sys

ship = pathlib.Path(sys.argv[1]).read_text()
template = pathlib.Path(sys.argv[2]).read_text()
line = "`repository docs updated: <paths>` or `no repository doc: <reason>`"

if "Report the repository-docs classification line in the pre-ship summary" not in " ".join(ship.split()):
    raise SystemExit("rig-ship.md does not require the line in the pre-ship summary")
for name, text in (("rig-ship.md", ship), ("PULL_REQUEST_TEMPLATE.md", template)):
    if "- Repository docs:" not in text:
        raise SystemExit(f"{name} has no Repository docs row")
    if line not in " ".join(text.split()):
        raise SystemExit(f"{name} row does not state both classifications")
PY
}

#!/usr/bin/env bats

# Repository-documentation currency gate (#898).
#
# Documentation currency used to be checked only at release time. These tests
# pin the per-change contract in the shipped prose and then drive every seed
# from the prose it just parsed, so flipping the meaning of any classification
# branch fails the suite instead of passing it. Each test also fails against a
# tree that does not ship the contract.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
SHIP="$REPO_ROOT/templates/project/.claude/commands/rig-ship.md"
REVIEW="$REPO_ROOT/templates/project/.claude/commands/rig-review-diff.md"
WORKFLOW="$REPO_ROOT/templates/project/.rig/processes/SHIP_WORKFLOW.md"
PR_TEMPLATE="$REPO_ROOT/templates/project/.github/PULL_REQUEST_TEMPLATE.md"

@test "classification item appears once per process location and is word-for-word identical" {
  run grep -c -F -- '- [ ] **Repository docs**' "$SHIP"
  [ "$status" -eq 0 ]
  [ "$output" -eq 2 ]

  run grep -c -F -- '- [ ] **Repository docs**' "$WORKFLOW"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]

  python3 - "$SHIP" "$WORKFLOW" <<'PY'
import pathlib
import sys

LABELS = (
    "`repository docs updated: <paths>`",
    "`repository docs already accurate: <paths>`",
    "`no repository doc: <reason>`",
)


def extract(path):
    text = pathlib.Path(path).read_text()
    start = text.index("- [ ] **Repository docs**")
    end = text.index("is a finding.", start) + len("is a finding.")
    return " ".join(text[start:end].split())


def branches(item):
    positions = []
    for label in LABELS:
        if label not in item:
            raise SystemExit(f"classification item omits branch {label}")
        positions.append(item.index(label))
    if positions != sorted(positions):
        raise SystemExit("classification branches are out of order")
    prose = item.index("Shipped template prose", positions[-1])
    ends = positions[1:] + [prose]
    return [item[start:end] for start, end in zip(positions, ends)]


def validate(item):
    updated, already, no_doc = branches(item)
    problems = []
    if "user-facing surface changed" not in updated:
        problems.append("updated branch does not require a changed surface")
    if "updated in this change set" not in updated:
        problems.append("updated branch does not require the doc update")
    if "doc-only correction" not in updated:
        problems.append("updated branch does not admit a docs-only stale-claim fix")
    if "already describes it correctly" not in already:
        problems.append("already-accurate branch does not assert the doc is correct")
    if "no edit is needed" not in already:
        problems.append("already-accurate branch does not conclude no edit is needed")
    if "no repository doc describes this change set" not in no_doc:
        problems.append("no-doc branch does not scope the change set")
    if "Rig docs only" not in no_doc:
        problems.append("no-doc branch omits the Rig-docs-only reason")
    if "Rig memory only" not in no_doc:
        problems.append("no-doc branch omits the Rig-memory-only reason")
    if "The reason is required" not in no_doc:
        problems.append("no-doc branch makes the reason optional")
    if "`no repository doc` alone is not a pass" not in no_doc:
        problems.append("no-doc branch accepts the bare classification")
    if "internal-only" in item:
        problems.append("classification still calls the no-doc set internal-only")
    if 'bare "docs" is not a pass' not in item:
        problems.append("classification accepts bare docs")
    if "Shipped template prose" not in item:
        problems.append("classification has no shipped-template-prose statement")
    if "product text" not in item or "not repository docs" not in item:
        problems.append("prose is not stated to be product text, not repository docs")
    if "provider-applicability check" not in item:
        problems.append("prose exemption does not retain the provider check")
    if "is a finding." not in item:
        problems.append("classification has no failure mode")
    if problems:
        raise SystemExit("\n".join(problems))
    return {
        "updated_edits_docs": "updated in this change set" in updated,
        "doc_only_correction": "doc-only correction" in updated,
        "already_accurate": "already describes it correctly" in already,
        "reason_required": "The reason is required" in no_doc
        and "alone is not a pass" in no_doc,
        "rig_only_listed": "Rig docs only" in no_doc,
        "prose_exempt": "product text" in item,
    }


ship_item = extract(sys.argv[1])
workflow_item = extract(sys.argv[2])
if ship_item != workflow_item:
    raise SystemExit(
        "rig-ship.md and SHIP_WORKFLOW.md classification items differ:\n"
        + ship_item
        + "\n---\n"
        + workflow_item
    )
validate(ship_item)
PY
}

@test "flip-the-meaning mutations of every classification branch are rejected" {
  python3 - "$SHIP" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
start = text.index("- [ ] **Repository docs**")
end = text.index("is a finding.", start) + len("is a finding.")
item = " ".join(text[start:end].split())


def validate(candidate):
    updated = candidate[candidate.index("`repository docs updated: <paths>`"):
                        candidate.index("`repository docs already accurate: <paths>`")]
    already = candidate[candidate.index("`repository docs already accurate: <paths>`"):
                        candidate.index("`no repository doc: <reason>`")]
    no_doc = candidate[candidate.index("`no repository doc: <reason>`"):
                       candidate.index("Shipped template prose")]
    must = (
        ("user-facing surface changed", updated, "updated branch"),
        ("updated in this change set", updated, "updated branch"),
        ("doc-only correction", updated, "updated branch"),
        ("already describes it correctly", already, "already branch"),
        ("no edit is needed", already, "already branch"),
        ("The reason is required", no_doc, "no-doc branch"),
        ("`no repository doc` alone is not a pass", no_doc, "no-doc branch"),
        ("is a finding.", candidate, "failure mode"),
        ('bare "docs" is not a pass', candidate, "bare-docs rule"),
        ("product text", candidate, "prose statement"),
    )
    missing = [label for phrase, body, label in must if phrase not in body]
    if missing:
        raise SystemExit("missing: " + ", ".join(missing))


validate(item)

mutations = (
    item.replace("updated in this change set", "not required to be updated"),
    item.replace("already describes it correctly", "may no longer describe it"),
    item.replace("The reason is required", "A reason is optional"),
    item.replace("`no repository doc` alone is not a pass",
                 "`no repository doc` alone is a pass"),
    item.replace("is a finding.", "is a pass."),
    item.replace("doc-only correction", "no documentation work at all"),
    item.replace('bare "docs" is not a pass', 'bare "docs" is acceptable'),
    item.replace("product text, not repository docs", "internal project state"),
)
for index, mutation in enumerate(mutations, 1):
    if mutation == item:
        raise SystemExit(f"mutation {index} did not alter the item")
    try:
        validate(mutation)
    except SystemExit:
        continue
    raise SystemExit(f"mutation {index} was accepted: {mutation}")
PY
}

@test "changed surface with no doc update and no reason is a finding" {
  python3 - "$SHIP" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
start = text.index("- [ ] **Repository docs**")
end = text.index("is a finding.", start) + len("is a finding.")
item = " ".join(text[start:end].split())
updated = item[item.index("`repository docs updated: <paths>`"):
               item.index("`repository docs already accurate: <paths>`")]
already = item[item.index("`repository docs already accurate: <paths>`"):
               item.index("`no repository doc: <reason>`")]
no_doc = item[item.index("`no repository doc: <reason>`"):
              item.index("Shipped template prose")]

# The flags below are read from the shipped prose; if a branch is flipped the
# corresponding flag is False and the seed expectation fails.
flags = {
    "updated": "updated in this change set" in updated,
    "doc_only": "doc-only correction" in updated,
    "already": "already describes it correctly" in already,
    "reason": "The reason is required" in no_doc
    and "alone is not a pass" in no_doc,
    "rig_only": "Rig docs only" in no_doc,
}


def classify(kind, doc_paths=(), reason=""):
    if kind == "updated":
        return "pass" if flags["updated"] and doc_paths else "finding"
    if kind == "docs_only_fix":
        return "pass" if flags["doc_only"] and doc_paths else "finding"
    if kind == "already":
        return "pass" if flags["already"] and doc_paths else "finding"
    if kind == "no_doc":
        return "pass" if flags["reason"] and reason.strip() else "finding"
    if kind == "rig_only":
        return "pass" if flags["rig_only"] else "finding"
    raise SystemExit(f"unknown seed kind {kind}")


seeds = (
    ("flag change, no doc, no reason", classify("no_doc", reason=""), "finding"),
    ("flag change, doc updated", classify("updated", ["README.md"]), "pass"),
    ("doc-only stale-claim fix", classify("docs_only_fix", ["docs/customizing.md"]), "pass"),
    ("documented behaviour already accurate",
     classify("already", ["docs/how-it-works.md"]), "pass"),
    ("internal refactor with stated reason",
     classify("no_doc", reason="behaviour-neutral refactor"), "pass"),
    ("Rig-docs-only change", classify("rig_only"), "pass"),
)
for label, actual, expected in seeds:
    if actual != expected:
        raise SystemExit(f"{label}: expected {expected}, got {actual}")
PY
}

@test "provider applicability: labelled Claude-only passes, negations and generic claims fail" {
  python3 - "$REVIEW" <<'PY'
import pathlib
import re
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
        raise SystemExit(f"rig-review-diff.md omits provider rule: {phrase!r}")

PROVIDER = re.compile(r"\b(Claude Code|Claude|Codex|OpenCode)\b", re.I)


def provider_clause(sentence):
    """A provider clause scopes a claim positively; a negation is not a scope."""
    match = PROVIDER.search(sentence)
    if not match:
        return False
    head, tail = sentence[:match.start()], sentence[match.end():]
    if re.search(r"\b(?:is|are)\s+not\s+(?:supported|available)", tail, re.I):
        return False
    if re.search(r"\b(?:does|do|did)\s+not\s+support\b", head, re.I):
        return False
    if re.search(r"\bnot\s+(?:available|supported|implemented)\s+in\b", head, re.I):
        return False
    if re.search(r"\bno\s+" + re.escape(match.group(1)) + r"\s+support\b", sentence, re.I):
        return False
    return True


seeds = (
    ("In Claude only, the lifecycle observer records session events.", True),
    ("Claude Code exposes a parent ID for API-created child sessions.", True),
    ("Codex exposes a parent ID for API-created child sessions.", True),
    ("The lifecycle observer records every session event.", False),
    ("This is the generic path for session events.", False),
    ("OpenCode is not supported.", False),
    ("The observer is not available in Codex; it is the generic path.", False),
)
for sentence, expected in seeds:
    actual = provider_clause(sentence)
    if actual != expected:
        raise SystemExit(f"{sentence!r}: expected {expected}, got {actual}")
PY
}

@test "Rig-docs-only change is exempt while shipped prose is a separate product-text case" {
  python3 - "$SHIP" "$REVIEW" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
start = text.index("- [ ] **Repository docs**")
end = text.index("is a finding.", start) + len("is a finding.")
item = " ".join(text[start:end].split())
no_doc = item[item.index("`no repository doc: <reason>`"):
              item.index("Shipped template prose")]
prose = item[item.index("Shipped template prose"):]

if "Rig docs only" not in no_doc:
    raise SystemExit("Rig-docs-only change is not listed as a no-doc reason")
if "Rig memory only" not in no_doc:
    raise SystemExit("Rig-memory-only change is not listed as a no-doc reason")
if "shipped template prose" in no_doc.lower():
    raise SystemExit("shipped template prose is still lumped into the internal-only set")
for phrase in (
    "product text",
    "not repository docs",
    "no repository-doc update",
    "shipped template prose only",
    "provider-applicability check",
):
    if phrase not in prose:
        raise SystemExit(f"prose exemption omits: {phrase!r}")

review = pathlib.Path(sys.argv[2]).read_text()
normalized = " ".join(review.split())
if "A Rig-docs-only change never requires a repository-doc update." not in normalized:
    raise SystemExit("rig-review-diff.md does not exempt a Rig-docs-only change")


def requires_repository_doc(rig_docs_only, public_surface, doc_paths, reason=""):
    if rig_docs_only:
        return False
    if reason.strip() == "shipped template prose only":
        return False
    return bool(public_surface and not doc_paths and not reason.strip())


if requires_repository_doc(True, [], [], ""):
    raise SystemExit("a Rig-docs-only change was required to update a repository doc")
if requires_repository_doc(False, [], [], "shipped template prose only"):
    raise SystemExit("a prose-only change was required to update a repository doc")
if not requires_repository_doc(False, ["new command"], [], ""):
    raise SystemExit("a changed public surface without a doc was accepted")
PY
}

@test "rig-review-diff carries the four checks and a report block for documentation currency" {
  python3 - "$REVIEW" <<'PY'
import pathlib
import sys

review = pathlib.Path(sys.argv[1]).read_text()
normalized = " ".join(review.split())

if "## Step 4.6 — Repository documentation check" not in review:
    raise SystemExit("rig-review-diff.md has no repository documentation step")
for check in (
    "**Changed surface named**",
    "**Claim still true**",
    "**Provider applicability**",
    "**Uncovered public surface is a finding**",
):
    if check not in review:
        raise SystemExit(f"rig-review-diff.md omits check: {check}")

for line in (
    "`repository docs updated: <paths>`",
    "`repository docs already accurate: <paths>`",
    "`no repository doc: <reason>`",
):
    if line not in normalized:
        raise SystemExit(f"rig-review-diff.md omits classification value {line}")

block = "- [CONFIRMED | UNREPRODUCIBLE] [finding] — [evidence] or None"
if review.count(block) != 6:
    raise SystemExit(
        f"report skeleton has {review.count(block)} finding blocks, expected six"
    )
findings = review.split("### Findings", 1)[1].split("### Verdict", 1)[0]
if "**Documentation currency**" not in findings:
    raise SystemExit("report skeleton has no Documentation currency block")
if "**Documentation currency**" not in review.split("## Step 5", 1)[1].split("## Step 6", 1)[0]:
    raise SystemExit("findings categories omit Documentation currency")

if "https://github.com/[UPSTREAM_REPO]/blob/main/docs/glossary.md" not in review:
    raise SystemExit("glossary reference is not the shipped rig-help URL form")
if "<repo>/docs/glossary.md" in review:
    raise SystemExit("glossary points at a file a fresh install never receives")
PY
}

@test "ship fallback body and PR template carry the three-way classification" {
  python3 - "$SHIP" "$PR_TEMPLATE" <<'PY'
import pathlib
import re
import sys

ship = pathlib.Path(sys.argv[1]).read_text()
template = pathlib.Path(sys.argv[2]).read_text()
normalized = " ".join(ship.split())
row = (
    "`repository docs updated: <paths>` | "
    "`repository docs already accurate: <paths>` | "
    "`no repository doc: <reason>`"
)

for name, text in (("rig-ship.md", ship), ("PULL_REQUEST_TEMPLATE.md", template)):
    if "- Repository docs:" not in text:
        raise SystemExit(f"{name} has no Repository docs row")
    if row not in " ".join(text.split()):
        raise SystemExit(f"{name} row does not carry all three classifications")

if "`Repository docs:` row under `## Dependency impact`" not in normalized:
    raise SystemExit("guidance does not place the line in the fallback body row")
if "The older `Docs/examples:` row is different" not in normalized:
    raise SystemExit("guidance does not distinguish Docs/examples from Repository docs")
if "`## Summary` section of the fallback body is the default home" in normalized:
    raise SystemExit("guidance still claims the line defaults to ## Summary")

after_notes = re.search(r"## Notes\n```\n\n([^\n]+)", ship)
if not after_notes or after_notes.group(1) != "Fill that section by tracker:":
    raise SystemExit(
        'the paragraph between the fenced body and "Fill that section by tracker:" '
        "breaks the reference to ## Closes"
    )
PY
}

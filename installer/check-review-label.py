#!/usr/bin/env python3
"""Enforce the `status: reviewed` PR label at the head it reviewed.

The label is a workflow signal, not the merge gate, and it does not move when a
branch is pushed. This check makes the signal honest: if a PR carries
`status: reviewed`, the head it points at must have a review recorded at that
same commit *and* a `Reviewed-SHA: <sha>` line in the PR body naming it.

Input is the JSON document printed by:

    gh pr view <number> \
      --json number,labels,headRefOid,body,isDraft,reviews

The same document can be written to a fixture file for offline tests. A PR
without the label always passes, and a draft is skipped: the label is meant for
PRs ready to review, and a draft's evidence is not yet meaningful.

Usage:
    gh pr view 42 --json ... | python3 installer/check-review-label.py --pr-number 42
    python3 installer/check-review-label.py --input fixture.json

Exit 0 when the PR is allowed to carry the label, 1 when the evidence does not
match the head, and 2 on a usage or input error.
"""

import argparse
import json
import re
import sys

DEFAULT_LABEL = "status: reviewed"

# "Reviewed-SHA: <sha>" on its own line in the PR body. Case-insensitive so a
# reviewer writing `reviewed-sha:` cannot silently bypass the check.
BODY_SHA_RE = re.compile(r"(?mi)^[ \t]*Reviewed-SHA:[ \t]*([0-9a-f]{7,40})[ \t]*$")


def label_names(labels):
    """Return every label name from a gh `labels` array.

    gh prints `[{"name": "status: reviewed", ...}]`; fixtures may use a bare
    string list. Both are accepted so the check does not depend on gh's shape.
    """
    names = []
    for label in labels or []:
        if isinstance(label, str):
            names.append(label)
        elif isinstance(label, dict):
            name = label.get("name")
            if isinstance(name, str):
                names.append(name)
    return names


def review_sha(review):
    """Return the commit a review was submitted against, from gh's shapes.

    `gh pr view --json reviews` exposes `commit.oid`; the REST API calls the
    same value `commit_id`. Accept both so the same script can read either.
    """
    if not isinstance(review, dict):
        return None
    commit = review.get("commit")
    if isinstance(commit, dict) and commit.get("oid"):
        return str(commit["oid"])
    for key in ("commit_id", "commitId", "sha", "oid"):
        if review.get(key):
            return str(review[key])
    return None


def body_shas(body):
    """Return every SHA named by a `Reviewed-SHA:` line in the PR body."""
    return [match.group(1).lower() for match in BODY_SHA_RE.finditer(body or "")]


def load_document(path):
    if path == "-":
        return json.load(sys.stdin)
    with open(path) as handle:
        return json.load(handle)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--input",
        default="-",
        help="PR JSON document, as printed by gh pr view (default: stdin)",
    )
    parser.add_argument(
        "--pr-number",
        type=int,
        help="PR number for messages; defaults to the document's number field",
    )
    parser.add_argument(
        "--label",
        default=DEFAULT_LABEL,
        help=f"label to enforce (default: {DEFAULT_LABEL!r})",
    )
    args = parser.parse_args()

    try:
        document = load_document(args.input)
    except (OSError, ValueError) as error:
        print(f"check-review-label: cannot read PR document: {error}", file=sys.stderr)
        return 2
    if not isinstance(document, dict):
        print("check-review-label: PR document is not a JSON object", file=sys.stderr)
        return 2

    number = args.pr_number if args.pr_number is not None else document.get("number")
    number = number if number is not None else "?"

    if args.label not in label_names(document.get("labels")):
        print(f"OK: PR #{number} does not carry {args.label!r}")
        return 0

    if document.get("isDraft") is True:
        print(f"OK: PR #{number} is a draft; {args.label!r} is ignored until it is ready")
        return 0

    head = str(document.get("headRefOid") or "").strip().lower()
    if not head:
        print(
            f"check-review-label: PR #{number} document has no headRefOid",
            file=sys.stderr,
        )
        return 2

    review_shas = {
        sha.lower() for sha in (review_sha(review) for review in document.get("reviews") or []) if sha
    }
    body_shas_at_head = body_shas(document.get("body"))

    problems = []
    if head not in review_shas:
        recorded = ", ".join(sorted(review_shas)) or "none"
        problems.append(
            f"no review is recorded at head {head} (review commit_ids: {recorded})"
        )
    if head not in body_shas_at_head:
        recorded = ", ".join(body_shas_at_head) or "none"
        problems.append(
            f"the PR body has no 'Reviewed-SHA: {head}' line (body SHAs: {recorded})"
        )

    if problems:
        print(
            f"FAIL: PR #{number} carries {args.label!r} but its head {head} is not the reviewed commit:"
        )
        for problem in problems:
            print(f"  - {problem}")
        print(
            "Set the label only after a review at this head, and record "
            "'Reviewed-SHA: <head>' in the PR body; push or re-review if the head moved."
        )
        return 1

    print(f"OK: PR #{number} is reviewed at head {head}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Fail-closed gate for the review and classification labels on a PR.

Non-draft PRs must carry exactly one status label, and it must be
`status: reviewed` backed by a `Reviewed commit: <sha>` / `Reviewed-SHA: <sha>`
record at the current head. Missing status labels, `status: needs review`, and
both status labels all fail. PRs must also carry at least one `type:` label and
at least one `area:` label; these are the project's label policy, not optional
metadata.

The label does not move when a branch is pushed. This check enforces both the
label transition and consistency with the recorded review head; the workflow's
rotation step moves pushed PRs back to `status: needs review` and infers a
`type:` label from the conventional title prefix when one is missing.

That is deliberately not the same as review *independence*. This repository
records reviews as PR comments, not GitHub review submissions, and a
single-account repository cannot approve its own PR. Requiring `APPROVED` would
therefore fail every compliant PR. Independence remains the maintainer's rule
(see `rig-watch-ci.md`'s merge gate); this script proves the label, required
classification labels, and the recorded review head agree.

A record is a line naming either accepted spelling -- `Reviewed commit: <sha>`
(shipped in `rig-review-diff.md` and `rig-watch-ci.md`) or `Reviewed-SHA: <sha>` -- in
the PR body, a PR comment, or a review body. Backticks, bold and a leading list
bullet around the keyword are tolerated. The newest record must name the head;
comments use `createdAt` and review bodies use `submittedAt` to order records,
with the PR body as the fallback before dated records. A 7-40 character SHA
prefix is enough; it is compared as a prefix of the head, never for exact
equality.

GitHub reviews are corroboration, not the record: a review at the head whose
state is `DISMISSED` or `CHANGES_REQUESTED` fails the check, while `COMMENTED`
neither passes nor fails on its own.

Input is the JSON document printed by:

    gh pr view <number> \
      --json number,labels,headRefOid,body,isDraft,reviews,comments

Exit 0 when the PR passes the gate, 1 when the label/record/classification is
incomplete or stale, and 2 on a usage or input error.

The workflow runs this file from the base branch, not from the PR checkout, so
a PR cannot weaken the check that judges it.
"""

import argparse
import datetime
import json
import re
import sys

# "Reviewed commit:" and "Reviewed-SHA:" on their own line, with optional list
# bullet and markdown decoration around the keyword. The SHA may carry further
# prose after it (rig-review-diff.md appends the subject), so no end anchor.
RECORD_RE = re.compile(
    r"(?im)^[ \t]*(?:[-*+][ \t]+)?[*_`]*"
    r"Reviewed(?:[ -](?:SHA|commit))[*_`]*:"
    r"[ \t*_`]*([0-9a-f]{7,40})\b"
)

# A review in one of these states at the head vetoes the label. `COMMENTED` is
# neither evidence for nor against; `APPROVED` is corroboration only, because
# this workflow does not require a GitHub review submission to exist.
BLOCKING_STATES = {"DISMISSED", "CHANGES_REQUESTED"}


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


def sha_matches(recorded, head):
    """True when `recorded` names `head`, allowing a 7-40 char prefix either way."""
    recorded = (recorded or "").lower()
    head = (head or "").lower()
    if len(recorded) < 7 or len(head) < 7:
        return False
    return head.startswith(recorded) or recorded.startswith(head)


def text_sources(document):
    """Text and timestamp for body, comment, and review-body records."""
    sources = [(None, document.get("body") or "")]
    for comment in document.get("comments") or []:
        if isinstance(comment, str):
            sources.append((None, comment))
        elif isinstance(comment, dict) and isinstance(comment.get("body"), str):
            sources.append((comment.get("createdAt"), comment["body"]))
    for review in document.get("reviews") or []:
        if isinstance(review, dict) and isinstance(review.get("body"), str):
            sources.append((review.get("submittedAt") or review.get("createdAt"),
                            review["body"]))
    return sources


def record_time(raw):
    """Parse GitHub's ISO timestamp; undated fixture records use source order."""
    if not isinstance(raw, str):
        return None
    try:
        when = datetime.datetime.fromisoformat(raw.replace("Z", "+00:00"))
        return when.replace(tzinfo=datetime.timezone.utc) if when.tzinfo is None else when
    except ValueError:
        return None


def recorded_shas(document):
    """SHA records ordered by their date when present, then source position."""
    records = []
    minimum = datetime.datetime.min.replace(tzinfo=datetime.timezone.utc)
    for source_order, (raw_time, body) in enumerate(text_sources(document)):
        when = record_time(raw_time)
        for line_order, match in enumerate(RECORD_RE.finditer(body)):
            rank = (when is not None, when or minimum, source_order, line_order)
            records.append((rank, match.group(1).lower()))
    return sorted(records)


def review_states_at_head(document, head):
    """Latest substantive review state at `head` (newest wins)."""
    reviews = []
    for index, review in enumerate(document.get("reviews") or []):
        if not isinstance(review, dict):
            continue
        sha = review_sha(review)
        if not sha or not sha_matches(sha, head):
            continue
        state = str(review.get("state") or "").upper()
        if not state or state == "COMMENTED":
            continue
        when = review.get("submittedAt") or review.get("createdAt") or ""
        reviews.append(((str(when), index), state))
    if not reviews:
        return []
    # Only a later substantive review (for example APPROVED) supersedes a
    # blocking dismissal/request; a COMMENTED review never clears a veto.
    return [sorted(reviews)[-1][1]]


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

    labels = label_names(document.get("labels"))
    status_labels = [name for name in ("status: reviewed", "status: needs review")
                     if name in labels]
    type_labels = [name for name in labels if name.startswith("type:")]
    area_labels = [name for name in labels if name.startswith("area:")]

    if document.get("isDraft") is True:
        print(f"OK: PR #{number} is a draft; review and classification labels are ignored until it is ready")
        return 0

    head = str(document.get("headRefOid") or "").strip().lower()
    if not head:
        print(
            f"check-review-label: PR #{number} document has no headRefOid",
            file=sys.stderr,
        )
        return 2

    problems = []
    if len(status_labels) == 0:
        problems.append("missing status label; use 'status: needs review' while open and rotate to 'status: reviewed' only after review")
    elif len(status_labels) > 1:
        problems.append("carries both 'status: needs review' and 'status: reviewed'; keep exactly one")
    elif status_labels[0] == "status: needs review":
        problems.append("still carries 'status: needs review'; a PR may merge only after independent review and the 'status: reviewed' label")
    if not type_labels:
        problems.append("missing required 'type:' label (for example type: feat, type: fix, type: chore, type: test)")
    if not area_labels:
        problems.append("missing required 'area:' label")

    records = recorded_shas(document)
    recorded = [sha for _, sha in records]
    newest = records[-1][1] if records else None
    states = review_states_at_head(document, head)

    if "status: reviewed" in labels:
        if not newest or not sha_matches(newest, head):
            mentioned = ", ".join(sorted(set(recorded))) or "none"
            problems.append(
                "newest 'Reviewed commit: <sha>' or 'Reviewed-SHA: <sha>' record "
                f"{newest or 'none'} does not match head {head} "
                f"(body/comment/review SHAs: {mentioned})"
            )
        blocking = sorted(state for state in set(states) if state in BLOCKING_STATES)
        if blocking:
            problems.append(
                f"a review at head {head} is {', '.join(blocking)}"
            )

    if problems:
        print(f"FAIL: PR #{number} does not satisfy the review/label gate at head {head}:")
        for problem in problems:
            print(f"  - {problem}")
        print(
            "Add the required labels and, after an independent review at this head, "
            "record 'Reviewed commit: <head>' (or 'Reviewed-SHA: <head>') in the PR "
            "body or a comment, then apply 'status: reviewed'."
        )
        return 1

    print(f"OK: PR #{number} is reviewed at head {head} with required classification labels")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

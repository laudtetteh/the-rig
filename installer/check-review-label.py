#!/usr/bin/env python3
"""Check that `status: reviewed` is backed by a review record at the PR head.

The label is a workflow signal, not the merge gate, and it does not move when a
branch is pushed. This check enforces *consistency*: if a PR carries
`status: reviewed`, the head it points at must be the head a reviewer recorded.

That is deliberately not the same as review *independence*. This repository
records reviews as PR comments, not GitHub review submissions, and a
single-account repository cannot approve its own PR. Requiring `APPROVED` would
therefore fail every compliant PR. Independence remains the maintainer's rule
(see `rig-watch-ci.md`'s merge gate); this script only proves the label and the
record agree on a commit.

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

Exit 0 when the PR is allowed to carry the label, 1 when the evidence does not
match the head, and 2 on a usage or input error.

The workflow runs this file from the base branch, not from the PR checkout, so
a PR cannot weaken the check that judges it.
"""

import argparse
import datetime
import json
import re
import sys

DEFAULT_LABEL = "status: reviewed"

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
    """States of every review recorded at `head`."""
    states = []
    for review in document.get("reviews") or []:
        sha = review_sha(review)
        if sha and sha_matches(sha, head):
            state = str(review.get("state") or "").upper()
            if state:
                states.append(state)
    return states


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

    records = recorded_shas(document)
    recorded = [sha for _, sha in records]
    newest = records[-1][1] if records else None
    states = review_states_at_head(document, head)

    problems = []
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
        print(
            f"FAIL: PR #{number} carries {args.label!r} but its head {head} is not a recorded review:"
        )
        for problem in problems:
            print(f"  - {problem}")
        print(
            "Label only after a review at this head, and record "
            "'Reviewed commit: <head>' (or 'Reviewed-SHA: <head>') in the PR body "
            "or a comment; push or re-review if the head moved."
        )
        return 1

    print(f"OK: PR #{number} is reviewed at head {head}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

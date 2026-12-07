#!/usr/bin/env bats
#
# tests/test_review_label_gate.bats — the `status: reviewed` label must point
# at the head that was actually reviewed.
#
# The gate reads the JSON document `gh pr view --json
# number,labels,headRefOid,body,isDraft,reviews` prints. These tests build that
# document directly so every branch of the check is exercised without a live
# GitHub PR: a review and body SHA at the head pass, a stale review or a missing
# body line fail, and a PR without the label (or a draft) is never failed.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
SCRIPT="$REPO_ROOT/installer/check-review-label.py"

HEAD_SHA="0123456789abcdef0123456789abcdef01234567"
STALE_SHA="89abcdef0123456789abcdef0123456789abcdef"

# fixture <path> <with-label> <head> <review-sha> <body> <draft>
#
# `with-label` and `draft` are yes/no; an empty `review-sha` means no reviews.
fixture() {
  python3 - "$@" <<'PY'
import json
import sys

path, with_label, head, review_sha, body, draft = sys.argv[1:7]
labels = [{"name": "status: needs review"}]
if with_label == "yes":
    labels.append({"name": "status: reviewed"})
reviews = []
if review_sha:
    reviews.append({"state": "APPROVED", "commit": {"oid": review_sha}})
document = {
    "number": 42,
    "labels": labels,
    "headRefOid": head,
    "body": body,
    "isDraft": draft == "yes",
    "reviews": reviews,
}
with open(path, "w") as handle:
    json.dump(document, handle)
PY
}

@test "reviewed label with a review and body SHA at the head passes" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes "$HEAD_SHA" "$HEAD_SHA" \
    "Reviewed-SHA: $HEAD_SHA" no

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 0 ] || {
    echo "expected pass, got $status: $output"
    return 1
  }
  case "$output" in
    *"OK: PR #42 is reviewed at head $HEAD_SHA"*) ;;
    *)
      echo "pass message did not name the reviewed head: $output"
      return 1
      ;;
  esac
}

@test "reviewed label with a stale review fails naming both SHAs" {
  # The body agrees with the stale review, so only the head comparison is
  # wrong — which is exactly the state a label-only workflow produces after a
  # push.
  fixture "$BATS_TEST_TMPDIR/pr.json" yes "$HEAD_SHA" "$STALE_SHA" \
    "Reviewed-SHA: $STALE_SHA" no

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "expected failure, got $status: $output"
    return 1
  }
  case "$output" in
    *"$HEAD_SHA"*) ;;
    *)
      echo "failure did not name the head SHA: $output"
      return 1
      ;;
  esac
  case "$output" in
    *"$STALE_SHA"*) ;;
    *)
      echo "failure did not name the reviewed SHA: $output"
      return 1
      ;;
  esac
}

@test "reviewed label with no body SHA line fails" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes "$HEAD_SHA" "$HEAD_SHA" \
    "Review findings go here." no

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "expected failure, got $status: $output"
    return 1
  }
  case "$output" in
    *"Reviewed-SHA: $HEAD_SHA"*) ;;
    *)
      echo "failure did not name the missing body line: $output"
      return 1
      ;;
  esac
}

@test "a PR without the reviewed label passes even with no evidence" {
  fixture "$BATS_TEST_TMPDIR/pr.json" no "$HEAD_SHA" "" "" no

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 0 ] || {
    echo "expected pass without the label, got $status: $output"
    return 1
  }
  case "$output" in
    *"does not carry"*) ;;
    *)
      echo "pass message did not say the label is absent: $output"
      return 1
      ;;
  esac
}

@test "a draft is ignored even when it carries the reviewed label" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes "$HEAD_SHA" "" "" yes

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 0 ] || {
    echo "expected a draft to pass, got $status: $output"
    return 1
  }
  case "$output" in
    *"is a draft"*) ;;
    *)
      echo "pass message did not explain the draft skip: $output"
      return 1
      ;;
  esac
}

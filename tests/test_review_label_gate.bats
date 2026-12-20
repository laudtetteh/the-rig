#!/usr/bin/env bats
#
# tests/test_review_label_gate.bats — the `status: reviewed` label must point
# at the head that was actually reviewed.
#
# The gate reads the JSON document `gh pr view --json
# number,labels,headRefOid,body,isDraft,reviews,comments` prints. These tests
# build that document directly so every branch of the check is exercised
# without a live GitHub PR: a recorded SHA at the head passes, a stale or
# missing record fails, and a PR without the label (or a draft) is never failed.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
SCRIPT="$REPO_ROOT/installer/check-review-label.py"
WORKFLOW="$REPO_ROOT/.github/workflows/review-label.yml"
ISSUE_WORKFLOW="$REPO_ROOT/.github/workflows/issue-labels.yml"

HEAD_SHA="0123456789abcdef0123456789abcdef01234567"
STALE_SHA="89abcdef0123456789abcdef0123456789abcdef"

# fixture <path> <with-label> <draft> <body> <review-state> <review-sha> [comment...]
#
# `with-label` and `draft` are yes/no. An empty review state means no reviews.
# Remaining arguments become PR comments, in order.
fixture() {
  python3 - "$1" "$2" "$3" "$4" "$5" "$6" "$HEAD_SHA" "${@:7}" <<'PY'
import json
import sys

path, with_label, draft, body, state, review_sha, head = sys.argv[1:8]
comments = [{"body": text} for text in sys.argv[8:]]
labels = [{"name": "status: needs review"}, {"name": "type: fix"}, {"name": "area: hooks"}]
if with_label == "yes":
    labels[0] = {"name": "status: reviewed"}
reviews = []
if state:
    review = {"state": state}
    if review_sha:
        review["commit"] = {"oid": review_sha}
    reviews.append(review)
document = {
    "number": 42,
    "labels": labels,
    "headRefOid": head,
    "body": body,
    "isDraft": draft == "yes",
    "reviews": reviews,
    "comments": comments,
}
with open(path, "w") as handle:
    json.dump(document, handle)
PY
}

@test "reviewed label with a recorded SHA at the head passes" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no "Reviewed-SHA: $HEAD_SHA" APPROVED "$HEAD_SHA"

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

@test "reviewed label with a stale review and stale record fails naming both SHAs" {
  # The body agrees with the stale review, so only the head comparison is
  # wrong — exactly the state a label-only workflow produces after a push.
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Reviewed commit: $STALE_SHA" APPROVED "$STALE_SHA"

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

@test "reviewed label with no recorded SHA line fails" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Review findings go here." APPROVED "$HEAD_SHA"

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "expected failure, got $status: $output"
    return 1
  }
  case "$output" in
    *"Reviewed commit"*) ;;
    *)
      echo "failure did not name the missing record: $output"
      return 1
      ;;
  esac
}

@test "a PR without the reviewed label fails instead of passing open" {
  fixture "$BATS_TEST_TMPDIR/pr.json" no no "" "" ""

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "expected failure without the reviewed label, got $status: $output"
    return 1
  }
  [[ "$output" == *"status: reviewed"* ]] || return 1
}

@test "a PR with no status label fails closed" {
  fixture "$BATS_TEST_TMPDIR/pr.json" no no "" "" ""
  python3 - "$BATS_TEST_TMPDIR/pr.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
document = json.loads(path.read_text())
document["labels"] = [label for label in document["labels"] if not label["name"].startswith("status:")]
path.write_text(json.dumps(document))
PY

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "expected failure with no status label, got $status: $output"
    return 1
  }
  [[ "$output" == *"missing status label"* ]] || return 1
}

@test "a PR with both status labels fails" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no "Reviewed commit: $HEAD_SHA" APPROVED "$HEAD_SHA"
  python3 - "$BATS_TEST_TMPDIR/pr.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
document = json.loads(path.read_text())
document["labels"].append({"name": "status: needs review"})
path.write_text(json.dumps(document))
PY

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "expected failure with both status labels, got $status: $output"
    return 1
  }
  [[ "$output" == *"both"* ]] || return 1
}

@test "missing type or area labels fail" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no "Reviewed commit: $HEAD_SHA" APPROVED "$HEAD_SHA"
  python3 - "$BATS_TEST_TMPDIR/pr.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
document = json.loads(path.read_text())
document["labels"] = [label for label in document["labels"] if not label["name"].startswith("type:")]
path.write_text(json.dumps(document))
PY
  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "expected missing type label to fail, got $status: $output"
    return 1
  }
  [[ "$output" == *"missing required 'type:' label"* ]] || return 1

  fixture "$BATS_TEST_TMPDIR/pr.json" yes no "Reviewed commit: $HEAD_SHA" APPROVED "$HEAD_SHA"
  python3 - "$BATS_TEST_TMPDIR/pr.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
document = json.loads(path.read_text())
document["labels"] = [label for label in document["labels"] if not label["name"].startswith("area:")]
path.write_text(json.dumps(document))
PY
  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "expected missing area label to fail, got $status: $output"
    return 1
  }
  [[ "$output" == *"missing required 'area:' label"* ]] || return 1
}

@test "a draft is ignored even when it carries the reviewed label" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes yes "" "" ""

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

@test "a COMMENTED review at the head neither passes nor fails on its own" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Reviewed commit: $HEAD_SHA" COMMENTED "$HEAD_SHA"

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 0 ] || {
    echo "COMMENTED should not fail a recorded head, got $status: $output"
    return 1
  }
}

@test "a DISMISSED review at the head fails even with a matching record" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Reviewed commit: $HEAD_SHA" DISMISSED "$HEAD_SHA"

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "a dismissed review should veto the label, got $status: $output"
    return 1
  }
  case "$output" in
    *"DISMISSED"*) ;;
    *)
      echo "failure did not name the dismissed review: $output"
      return 1
      ;;
  esac
}

@test "a CHANGES_REQUESTED review at the head fails even with a matching record" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Reviewed commit: $HEAD_SHA" CHANGES_REQUESTED "$HEAD_SHA"

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "a changes-requested review should veto the label, got $status: $output"
    return 1
  }
  case "$output" in
    *"CHANGES_REQUESTED"*) ;;
    *)
      echo "failure did not name the changes-requested review: $output"
      return 1
      ;;
  esac
}

@test "a later APPROVED review at the same head supersedes CHANGES_REQUESTED" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Reviewed commit: $HEAD_SHA" CHANGES_REQUESTED "$HEAD_SHA"
  python3 - "$BATS_TEST_TMPDIR/pr.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
document = json.loads(path.read_text())
document["reviews"][0]["submittedAt"] = "2026-12-08T17:00:00Z"
document["reviews"].append({"state": "APPROVED", "commit": {"oid": document["headRefOid"]}, "submittedAt": "2026-12-08T18:00:00Z"})
path.write_text(json.dumps(document))
PY

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 0 ] || {
    echo "later approval should clear the prior request for changes: $output"
    return 1
  }
}

@test "a later COMMENTED review does not clear a blocking CHANGES_REQUESTED state" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Reviewed commit: $HEAD_SHA" CHANGES_REQUESTED "$HEAD_SHA"
  python3 - "$BATS_TEST_TMPDIR/pr.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
document = json.loads(path.read_text())
document["reviews"][0]["submittedAt"] = "2026-12-08T17:00:00Z"
document["reviews"].append({"state": "COMMENTED", "commit": {"oid": document["headRefOid"]}, "submittedAt": "2026-12-08T18:00:00Z"})
path.write_text(json.dumps(document))
PY

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "COMMENTED should not clear a request for changes: $output"
    return 1
  }
}

@test "a 7-character SHA prefix matches the head" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Reviewed commit: ${HEAD_SHA:0:7}" COMMENTED "$HEAD_SHA"

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 0 ] || {
    echo "a 7-character prefix should match, got $status: $output"
    return 1
  }
}

@test "the shipped 'Reviewed commit:' spelling passes" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Reviewed commit: $HEAD_SHA" COMMENTED "$HEAD_SHA"

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 0 ]
}

@test "backticked and bold spellings pass" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "\`Reviewed-SHA:\` $HEAD_SHA" COMMENTED "$HEAD_SHA"
  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 0 ] || {
    echo "backticked spelling failed: $output"
    return 1
  }

  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "**Reviewed commit:** $HEAD_SHA" COMMENTED "$HEAD_SHA"
  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 0 ] || {
    echo "bold spelling failed: $output"
    return 1
  }
}

@test "a SHA recorded in a PR comment passes" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Findings in the comment." COMMENTED "$HEAD_SHA" \
    "Reviewed commit: $HEAD_SHA"

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 0 ] || {
    echo "a comment-recorded SHA should pass, got $status: $output"
    return 1
  }
}

@test "a newer stale comment overrides a matching body record" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Reviewed commit: $HEAD_SHA" "" "" "Reviewed commit: $STALE_SHA"
  python3 - "$BATS_TEST_TMPDIR/pr.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
document = json.loads(path.read_text())
document["comments"][0]["createdAt"] = "2026-12-08T18:00:00Z"
path.write_text(json.dumps(document))
PY

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "newest stale record should fail, got $status: $output"
    return 1
  }
  [[ "$output" == *"$STALE_SHA"* ]] || return 1
}

@test "a newer matching comment wins even when comments are returned out of order" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "Reviewed commit: $STALE_SHA" "" "" \
    "Reviewed commit: $HEAD_SHA" "Reviewed commit: $STALE_SHA"
  python3 - "$BATS_TEST_TMPDIR/pr.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
document = json.loads(path.read_text())
document["comments"][0]["createdAt"] = "2026-12-08T18:00:00Z"
document["comments"][1]["createdAt"] = "2026-12-08T17:00:00Z"
path.write_text(json.dumps(document))
PY

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 0 ] || {
    echo "newest matching record should pass, got $status: $output"
    return 1
  }
}

@test "a newer stale review-body record overrides a matching comment" {
  fixture "$BATS_TEST_TMPDIR/pr.json" yes no \
    "" COMMENTED "$HEAD_SHA" "Reviewed commit: $HEAD_SHA"
  python3 - "$BATS_TEST_TMPDIR/pr.json" "$STALE_SHA" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
document = json.loads(path.read_text())
document["comments"][0]["createdAt"] = "2026-12-08T17:00:00Z"
document["reviews"][0]["submittedAt"] = "2026-12-08T18:00:00Z"
document["reviews"][0]["body"] = "Reviewed commit: " + sys.argv[2]
path.write_text(json.dumps(document))
PY

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 1 ] || {
    echo "newest stale review-body record should fail, got $status: $output"
    return 1
  }
  [[ "$output" == *"$STALE_SHA"* ]] || return 1
}

@test "malformed JSON exits 2" {
  printf '{not json' > "$BATS_TEST_TMPDIR/pr.json"

  run python3 "$SCRIPT" --pr-number 42 --input "$BATS_TEST_TMPDIR/pr.json"
  [ "$status" -eq 2 ] || {
    echo "expected exit 2 for malformed input, got $status: $output"
    return 1
  }
}

@test "the review gate fails closed instead of skipping when rotation fails" {
  python3 - "$WORKFLOW" <<'PY' || return 1
from pathlib import Path
import sys
text = Path(sys.argv[1]).read_text()
check = text.split("\n  check:\n", 1)[1]
head, _, body = check.partition("    steps:\n")
if "always()" not in head or "needs.rotate" in head:
    raise SystemExit("check job condition must run regardless of rotate result")
if "needs.rotate.result != 'success' && needs.rotate.result != 'skipped'" not in body:
    raise SystemExit("check job lacks a fail-closed step for a failed rotation")
if "exit 1" not in body:
    raise SystemExit("fail-closed rotation step must exit non-zero")
PY
}

@test "label workflows infer scoped breaking-change titles (type(scope)!:)" {
  local workflow variable block script title expected actual
  for workflow in "$WORKFLOW" "$ISSUE_WORKFLOW"; do
    if [ "$workflow" = "$WORKFLOW" ]; then variable='PR_TITLE'; else variable='ISSUE_TITLE'; fi
    block="$(python3 - "$workflow" "$variable" <<'PY'
from pathlib import Path
import sys
text = Path(sys.argv[1]).read_text()
start = text.index('case "$' + sys.argv[2] + '" in')
end = text.index('esac', start) + len('esac')
print(text[start:end])
PY
)" || return 1
    script="$BATS_TEST_TMPDIR/label-case.sh"
    {
      printf '%s\n' 'set -eu' 'title="$1"' 'PR_TITLE="$title"' 'ISSUE_TITLE="$title"'
      printf '%s\n' "$block"
      printf '%s\n' 'printf "%s" "${inferred:-}"'
    } > "$script"
    for pair in \
      'feat(scope)!: breaking|type: feat' \
      'fix(scope)!: breaking|type: fix' \
      'chore(scope)!: breaking|type: chore' \
      'docs(scope)!: breaking|type: docs' \
      'test(scope)!: breaking|type: test' \
      'ci(scope)!: breaking|type: devops' \
      'build(scope)!: breaking|type: devops'; do
      title="${pair%%|*}"
      expected="${pair#*|}"
      actual="$(bash "$script" "$title")"
      [ "$actual" = "$expected" ] || {
        echo "$workflow: $title inferred '$actual', expected '$expected'"
        return 1
      }
    done
    if [ "$workflow" = "$ISSUE_WORKFLOW" ]; then
      actual="$(bash "$script" 'research(scope)!: breaking')"
      [ "$actual" = "type: research" ] || return 1
    fi
  done
}

@test "the workflow runs the base branch's checker on label and edit events" {
  grep -Fq 'types: [opened, synchronize, reopened, ready_for_review, labeled, unlabeled, edited]' "$WORKFLOW" \
    || { echo "workflow does not re-run on label/edit events"; false; }
  grep -Fq 'issues:' "$ISSUE_WORKFLOW" \
    || { echo "issue workflow does not label issues"; false; }
  grep -Fq 'branches: [main]' "$WORKFLOW" \
    || { echo "workflow is not scoped to the main base branch"; false; }
  grep -Fq 'git show "origin/${{ github.base_ref }}:installer/check-review-label.py"' "$WORKFLOW" \
    || { echo "workflow does not run the base branch copy of the checker"; false; }

  run grep -Fq '| python3 installer/check-review-label.py' "$WORKFLOW"
  [ "$status" -eq 1 ] || {
    echo "workflow still executes the PR checkout's checker"
    return 1
  }
  grep -Fq 'issues: write' "$WORKFLOW" \
    || { echo "workflow lacks label write permission"; false; }
  grep -Fq 'pull-requests: write' "$WORKFLOW" \
    || { echo "workflow lacks pull-request label write permission"; false; }
  grep -Fq 'name: rotate review labels' "$WORKFLOW" \
    || { echo "workflow lacks label rotation job"; false; }
  grep -Fq "github.event.action != 'labeled' && github.event.action != 'unlabeled'" "$WORKFLOW" \
    || { echo "rotation job can re-enter itself"; false; }
  grep -Fq 'status%3A%20reviewed' "$WORKFLOW" \
    || { echo "workflow does not remove a stale reviewed label"; false; }
  grep -Fq 'status: needs review' "$WORKFLOW" \
    || { echo "workflow does not restore needs review"; false; }
  grep -Fq "inferred='type: test'" "$WORKFLOW" \
    || { echo "workflow does not infer type labels"; false; }
}

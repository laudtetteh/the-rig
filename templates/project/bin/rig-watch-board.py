#!/usr/bin/env python3
"""Portable board queue for /rig-watch-ci. Only --merge can change a PR."""

import argparse
import datetime as dt
import fnmatch
import json
from pathlib import Path
import re
import subprocess
import sys
import time
import tempfile


RECORD = re.compile(
    r"(?im)^[ \t]*(?:[-*+][ \t]+)?[*_`]*"
    r"Reviewed(?:[ -](?:SHA|commit))[*_`]*:[ \t*_`]*([0-9a-f]{7,40})\b"
)
BLOCKING_REVIEWS = {"DISMISSED", "CHANGES_REQUESTED"}
CLEAN_VERDICT = re.compile(r"(?im)^[ \t]*(?:[-*+][ \t]+)?Review verdict:[ \t]*CLEAN[ \t]*$")
STALE_COMMENTS = ("rig-watch-ci: stale-reviewed-head",
                  "rig-watch: stale-reviewed-head")
STALE_COMMENT = STALE_COMMENTS[0]
RUN_ID = re.compile(r"/actions/runs/(\d+)")
TEST_LINE = re.compile(r"(?m)^\s*not ok\s+(\d+)\s+(.+)$")
CAUSE_LINE = re.compile(r"(?m)^\s*(?:#|\s*--)\s*(.+(?:Error|error|failed|FAIL|not found).*)$")


class WatchError(Exception):
    """A GitHub response or local prerequisite cannot be trusted."""


def command(*args, check=True):
    """Run a fixed argv command; never ask a shell to interpret PR content."""
    result = subprocess.run(args, text=True, capture_output=True, check=False)
    if check and result.returncode:
        raise WatchError(f"{' '.join(args[:3])}: {result.stderr.strip() or 'failed'}")
    return result


def gh_json(*args):
    """Read one JSON response from GitHub CLI."""
    result = command("gh", *args)
    try:
        return json.loads(result.stdout)
    except ValueError as error:
        raise WatchError(f"gh {' '.join(args[:2])}: unreadable JSON") from error


def names(labels):
    """Accept GitHub's label objects and simple fixture strings."""
    return {x if isinstance(x, str) else x.get("name") for x in labels or []
            if isinstance(x, (str, dict))}


def matches(recorded, head):
    """Use the same 7-40 character prefix rule as review-label CI."""
    recorded, head = str(recorded or "").lower(), str(head or "").lower()
    return len(recorded) >= 7 and len(head) >= 7 and head.startswith(recorded)


def timestamp(value):
    """Sort dated comment/review records after the PR body fallback."""
    try:
        return dt.datetime.fromisoformat(str(value).replace("Z", "+00:00")).timestamp()
    except (ValueError, TypeError, OverflowError):
        return None


def actor(item):
    """Read a GitHub actor login, when GitHub supplied one."""
    value = item.get("author") if isinstance(item, dict) else None
    return value.get("login") if isinstance(value, dict) else None


def clean_review_source(body, head):
    """Bind one clean verdict to exactly one current-head record in that source."""
    markers = list(RECORD.finditer(body))
    return (len(markers) == 1 and matches(markers[0].group(1), head)
            and bool(CLEAN_VERDICT.search(body)))


def review_evidence(pr):
    """Return current record and independently attributable reviewer evidence."""
    head = pr.get("headRefOid") or ""
    sources = [(None, pr.get("body") or "", None)]
    for item in pr.get("comments") or []:
        if isinstance(item, dict):
            sources.append((item.get("createdAt"), item.get("body") or "", actor(item)))
    for item in pr.get("reviews") or []:
        if isinstance(item, dict):
            sources.append((item.get("submittedAt") or item.get("createdAt"),
                            item.get("body") or "", actor(item)))
    records = []
    for source_index, (when, body, reviewer) in enumerate(sources):
        moment = timestamp(when)
        for line_index, match in enumerate(RECORD.finditer(body)):
            records.append(((moment is not None, moment or 0, source_index, line_index),
                            match.group(1).lower(), reviewer))
    records.sort()
    newest = records[-1] if records else None
    current = bool(newest and matches(newest[1], head))
    author = actor(pr)
    independent = bool(current and author and any(
        reviewer and reviewer != author and clean_review_source(body, head)
        for _, body, reviewer in sources
    ))
    for review in pr.get("reviews") or []:
        if not isinstance(review, dict):
            continue
        commit = review.get("commit")
        sha = commit.get("oid") if isinstance(commit, dict) else None
        sha = sha or next((review.get(key) for key in ("commit_id", "commitId", "sha", "oid")
                           if review.get(key)), None)
        if matches(sha, head) and str(review.get("state") or "").upper() in BLOCKING_REVIEWS:
            current = False
            independent = False
    return current, independent, newest[1] if newest else None


def check_state(number):
    """Read exact check names and buckets; an empty set is pending."""
    checks = gh_json("pr", "checks", str(number), "--json", "name,bucket,link")
    if not isinstance(checks, list):
        raise WatchError(f"#{number}: checks payload is not a list")
    buckets = [item.get("bucket") for item in checks]
    if any(bucket in ("fail", "cancel") for bucket in buckets):
        return "red", checks
    if checks and all(bucket in ("pass", "skipping") for bucket in buckets):
        return "green", checks
    return "pending", checks


def complete_ci(checks, required, minimum):
    """Require caller-declared job signatures, not just all checks seen so far."""
    if len(checks) < minimum:
        return f"only {len(checks)} checks appeared; expected at least {minimum}"
    names = [str(item.get("name") or "") for item in checks
             if item.get("bucket") == "pass"]
    missing = [pattern for pattern in required
               if not any(fnmatch.fnmatchcase(name, pattern) for name in names)]
    if missing:
        return "required checks absent: " + ", ".join(missing)
    return None


def failure_work_order(number, checks):
    """Report one concise failing-test lead per failed check, never whole logs."""
    orders = []
    for check in checks:
        if check.get("bucket") not in ("fail", "cancel"):
            continue
        link = check.get("link") or ""
        match = RUN_ID.search(link)
        log = command("gh", "run", "view", match.group(1), "--log-failed", check=False).stdout if match else ""
        test = TEST_LINE.search(log)
        cause = CAUSE_LINE.search(log)
        orders.append({"kind": "check", "check": check.get("name") or "unknown",
                       "test": f"{test.group(1)} {test.group(2).strip()}" if test else "unknown",
                       "cause": cause.group(1).strip()[:240] if cause else "inspect linked check log",
                       "link": link})
    return orders


def conflict_paths(pr):
    """Find actual paths with a read-only merge-tree when both commits exist locally."""
    base, head = pr.get("baseRefOid"), pr.get("headRefOid")
    if not base or not head:
        return []
    for sha in (base, head):
        if command("git", "cat-file", "-e", f"{sha}^{{commit}}", check=False).returncode:
            return []
    result = command("git", "merge-tree", "--write-tree", base, head, check=False)
    paths = re.findall(r"(?m)^CONFLICT \([^)]*\): .*? in (.+)$", result.stdout)
    return sorted(set(paths))


def classify(pr, hold_label, required=(), minimum=0, status_labels=True):
    """Classify one PR without mutating it."""
    number = pr["number"]
    check, checks = check_state(number)
    labels = names(pr.get("labels"))
    current, independent, recorded = review_evidence(pr)
    orders = failure_work_order(number, checks) if check == "red" else []
    conflicted = pr.get("mergeable") == "CONFLICTING" or pr.get("mergeStateStatus") == "DIRTY"
    if conflicted:
        paths = conflict_paths(pr)
        orders.append({"kind": "conflict", "base": pr.get("baseRefOid"),
                       "head": pr.get("headRefOid"), "paths": paths,
                       "cause": "conflicting paths available locally" if paths else
                                "conflicting paths unavailable locally; inspect in a scratch merge"})
    if pr.get("isDraft"):
        state = "draft"
    elif hold_label in labels:
        state = "held"
    elif conflicted:
        state = "conflicted"
    elif check == "red":
        state = "red"
    elif check == "pending":
        state = "pending"
    elif pr.get("mergeable") != "MERGEABLE":
        state = "mergeability-pending"
    elif status_labels and "status: reviewed" in labels and not current:
        state = "label-stale"
        orders.append({"kind": "review-label", "cause": "review the current head and update the reviewed-commit record"})
    elif status_labels and ("status: reviewed" not in labels or "status: needs review" in labels):
        state = "needs-review"
    else:
        state = "green-reviewed"
    gate = None
    if state == "green-reviewed":
        gate = complete_ci(checks, required, minimum)
        if not gate and not independent:
            gate = "independent CLEAN review provenance unavailable from GitHub records"
    return {"number": number, "head": pr.get("headRefOid"), "state": state,
            "checks": check, "reviewed": recorded, "independent": independent,
            "merge_gate": gate, "work_orders": orders}


def parse_duration(value):
    """Accept seconds or one s/m/h/d suffix for a bounded run."""
    match = re.fullmatch(r"(\d+)([smhd]?)", value)
    if not match:
        raise argparse.ArgumentTypeError("duration must be seconds or N[s|m|h|d]")
    return int(match.group(1)) * {"": 1, "s": 1, "m": 60, "h": 3600, "d": 86400}[match.group(2)]


def tracker():
    """Read the local project's tracker without querying another repository."""
    brain = Path("CLAUDE.md")
    if not brain.exists():
        return "github"
    match = re.search(r"(?m)^issue-tracking:\s*([^\s#]+)", brain.read_text())
    return match.group(1) if match else "github"


def comment_stale(pr, row, commented):
    """Comment once per stale head, including across resumed watch runs."""
    number, head = pr["number"], row["head"]
    marker = f"<!-- {STALE_COMMENT}={head} -->"
    markers = [f"<!-- {prefix}={head} -->" for prefix in STALE_COMMENTS]
    if (number, head) in commented or any(
        isinstance(item, dict) and any(
            candidate in str(item.get("body") or "") for candidate in markers)
        for item in pr.get("comments") or []
    ):
        return
    body = (f"{marker}\nThe `status: reviewed` label is stale at head `{head}`. "
            "Re-review this head and record `Reviewed commit: <head>` before merge.")
    command("gh", "pr", "comment", str(number), "--body", body)
    commented.add((number, head))


def board():
    """List and then re-read every open PR for current details."""
    listed = gh_json("pr", "list", "--state", "open", "--limit", "1000", "--json", "number")
    if not isinstance(listed, list):
        raise WatchError("open PR board is not a list")
    if len(listed) >= 1000:
        raise WatchError("open PR board hit the 1000-item limit; pagination required")
    fields = "number,title,author,body,comments,reviews,labels,isDraft,headRefOid,baseRefOid,mergeable,mergeStateStatus"
    return [gh_json("pr", "view", str(item["number"]), "--json", fields) for item in listed]


def pr_labels_enabled():
    """Read the project's pr-labels switch; absent keeps label gating on."""
    brain = Path("CLAUDE.md")
    if not brain.exists():
        return True
    match = re.search(r"(?m)^pr-labels:\s*(on|off)\b", brain.read_text())
    return not (match and match.group(1) == "off")


def metadata_inputs(scratch, document, paths):
    """Write only temporary PR inputs for the local metadata CLI."""
    pr_file, files_file = Path(scratch) / "pr.json", Path(scratch) / "files.txt"
    pr_file.write_text(json.dumps(document))
    files_file.write_text(paths)
    return pr_file, files_file


def merge_metadata(number):
    """Require the normal local merge-boundary metadata check to pass."""
    repo = Path.cwd()
    rig = repo / "templates/project/bin/rig"
    if not rig.exists():
        rig = repo / "bin/rig"
    if not rig.exists():
        raise WatchError(f"#{number}: bin/rig metadata gate is unavailable")
    fields = "number,state,isDraft,headRefOid,title,body,labels,commits"
    document = gh_json("pr", "view", str(number), "--json", fields)
    paths = command("gh", "pr", "diff", str(number), "--name-only").stdout
    with tempfile.TemporaryDirectory(prefix="rig-watch-board-") as scratch:
        pr_file, files_file = metadata_inputs(scratch, document, paths)
        args = [str(rig), "pr", "review-metadata", "--pr", str(pr_file),
                "--files", str(files_file)]
        brain = repo / "CLAUDE.md"
        setting = re.search(r"(?m)^pr-labels:\s*(on|off)\b", brain.read_text()) if brain.exists() else None
        if setting:
            args.extend(("--pr-labels", setting.group(1)))
        result = command(*args, check=False)
        if result.returncode:
            raise WatchError(f"#{number}: merge metadata gate refused: "
                             f"{(result.stdout or result.stderr).strip()[:240]}")


def merge_one(pr, row, hold_label, required, minimum, dry_run, status_labels=True):
    """Recheck the selected PR's exact head and checks immediately before merge."""
    number, head = pr["number"], row["head"]
    fields = "number,author,body,comments,reviews,labels,isDraft,headRefOid,mergeable,mergeStateStatus"
    fresh = gh_json("pr", "view", str(number), "--json", fields)
    fresh_row = classify(fresh, hold_label, required, minimum, status_labels)
    if fresh.get("headRefOid") != head or fresh_row["state"] != "green-reviewed" or fresh_row["merge_gate"]:
        return f"#{number}: merge refused; head, checks, review, or reviewer evidence changed"
    merge_metadata(number)
    if dry_run:
        return f"#{number}: dry-run; would merge head {head}"
    command("gh", "pr", "merge", str(number), "--merge", "--match-head-commit", head)
    return f"#{number}: merged head {head}"


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--board", action="store_true", required=True)
    parser.add_argument("--merge", action="store_true")
    parser.add_argument("--order", default="")
    parser.add_argument("--hold-label", default="hold")
    parser.add_argument("--require-review", action="store_true", default=True)
    parser.add_argument("--required-check", action="append", default=[], metavar="GLOB")
    parser.add_argument("--min-checks", type=int, default=0, metavar="N")
    parser.add_argument("--max-ticks", type=int)
    parser.add_argument("--expires", type=parse_duration)
    parser.add_argument("--once", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--interval", type=int, default=60)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    if args.interval < 1 or args.min_checks < 0 or (args.max_ticks is not None and args.max_ticks < 1):
        parser.error("interval and max-ticks must be positive; min-checks cannot be negative")
    try:
        order = [int(item) for item in args.order.split(",") if item]
    except ValueError:
        parser.error("--order wants comma-separated PR numbers")
    if args.merge and not order:
        parser.error("--merge requires --order so unlisted PRs cannot auto-merge")
    if args.merge and not args.once and (not args.required_check or args.min_checks < 1):
        parser.error("--merge requires --required-check GLOB and --min-checks N")
    if tracker() != "github":
        print("rig-watch-ci: board mode requires issue-tracking: github", file=sys.stderr)
        return 64
    start, tick = time.monotonic(), 0
    previous = {}
    commented = set()
    while True:
        tick += 1
        try:
            prs = board()
            status_labels = pr_labels_enabled()
            rows = [classify(pr, args.hold_label, args.required_check, args.min_checks,
                             status_labels) for pr in prs]
        except WatchError as error:
            print(f"rig-watch-ci: {error}", file=sys.stderr)
            return 1
        current = {row["number"]: row for row in rows}
        for row in rows:
            if previous.get(row["number"]) == row:
                continue
            if args.json:
                print(json.dumps({"tick": tick, "pr": row}), flush=True)
            else:
                print(f"#{row['number']} {row['state']} head={row['head']}", flush=True)
                if row["merge_gate"]:
                    print(f"  auto-merge blocked: {row['merge_gate']}", flush=True)
                for order_item in row["work_orders"]:
                    print(f"  work order: {json.dumps(order_item, sort_keys=True)}", flush=True)
        for departed in previous.keys() - current.keys():
            message = {"tick": tick, "pr": departed, "state": "no longer open"}
            print(json.dumps(message) if args.json else f"#{departed} no longer open", flush=True)
        previous = current
        if not prs:
            print(json.dumps({"summary": "board empty", "exit": 0}) if args.json else
                  "rig-watch-ci summary: board empty", flush=True)
            return 0
        if args.merge and not args.once and not args.dry_run:
            try:
                for pr, row in zip(prs, rows):
                    if row["state"] == "label-stale":
                        comment_stale(pr, row, commented)
            except WatchError as error:
                print(f"rig-watch-ci: {error}", file=sys.stderr)
                return 1
        if args.merge and not args.once:
            for number in order:
                selected = next(((pr, row) for pr, row in zip(prs, rows)
                                 if pr["number"] == number and row["state"] == "green-reviewed"
                                 and not row["merge_gate"]), None)
                if selected:
                    try:
                        print(merge_one(*selected, args.hold_label, args.required_check,
                                        args.min_checks, args.dry_run, status_labels), flush=True)
                    except WatchError as error:
                        print(f"rig-watch-ci: {error}", file=sys.stderr)
                        return 1
                    break  # one merge per tick
        if args.once or (args.max_ticks is not None and tick >= args.max_ticks) or (
                args.expires is not None and time.monotonic() - start >= args.expires):
            summary = f"{len(prs)} open {'PR' if len(prs) == 1 else 'PRs'}; stopped after {tick} tick(s)"
            print(json.dumps({"summary": summary, "exit": 0})
                  if args.json else f"rig-watch-ci summary: {summary}",
                  flush=True)
            return 0
        time.sleep(args.interval)


if __name__ == "__main__":
    raise SystemExit(main())

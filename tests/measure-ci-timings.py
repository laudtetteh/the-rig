#!/usr/bin/env python3
"""Measure per-file Bats wall clock from GitHub Actions logs.

Bats prints TAP (`ok N <title>`), and GitHub attaches a timestamp to every log
line. A result marks the end of its test, so the gap from the preceding result
(or the TAP plan for the first test) is its duration. Tests are
numbered continuously across the files of one shard, so cumulative `@test`
counts in the planner's current matrix map a test number back to its file.

Usage:
    python3 tests/measure-ci-timings.py --run 46555478796 --run 46558924499
    python3 tests/measure-ci-timings.py --log /tmp/a.log --log /tmp/b.log
    python3 tests/measure-ci-timings.py --run <id> --file tests/a.bats --write-weights

The shard count defaults to SHARD_COUNT in .github/workflows/ci.yml. A log from
an older plan has to name the count that produced it (`--shards 12`, or
`--matrix <saved plan>`), because TAP numbering only maps onto that plan.

Median across runs is reported; `--write-weights` appends sourced measurements
to per-file overrides in tests/.ci-shard-weights.d/. The baseline JSON is frozen.
Each record names the analysis checkout head used to map TAP numbers, which
must match the historical plan for its input logs; it is not a claim that every
hosted run used that head.
"""

import argparse
import json
import pathlib
import re
import statistics
import subprocess
import sys
from collections import defaultdict
from datetime import datetime

from ci_shard_weights import append_measurements, load_weights

REPO = pathlib.Path(__file__).resolve().parent.parent


def resolve_repo(override):
    """Prefer an explicit --repo, then the working tree the caller is in.

    The script ships inside tests/, so deriving the repo from its own path
    silently measures whichever checkout the script lives in. Measuring a
    historical log needs the checkout at that run's head, which is usually a
    different tree, so the caller's directory wins when it looks like a repo.
    """
    if override:
        return pathlib.Path(override).resolve()
    cwd = pathlib.Path.cwd()
    if (cwd / "tests/plan-ci-shards.py").is_file():
        return cwd
    return REPO


REPO = resolve_repo(None)
TIMESTAMP = re.compile(r"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+)Z (.*)$")
TAP = re.compile(r"^(?:not ok|ok) (\d+) ")
TAP_PLAN = re.compile(r"^1\.\.\d+(?:\s|$)")
SHARD_JOB = re.compile(r"bats test suite \(shard (\d+),")


def parse_timestamp(raw):
    head, _, fraction = raw.partition(".")
    if fraction:
        raw = f"{head}.{(fraction + '000000')[:6]}"
    return datetime.fromisoformat(raw)


def gh_log(run_id):
    result = subprocess.run(
        ["gh", "run", "view", str(run_id), "--log"],
        cwd=REPO,
        capture_output=True,
        text=True,
        check=True,
    )
    return result.stdout


def planned_matrix(shards):
    result = subprocess.run(
        [sys.executable, str(REPO / "tests/plan-ci-shards.py"), "--shards", str(shards)],
        cwd=REPO,
        capture_output=True,
        text=True,
        check=True,
    )
    return json.loads(result.stdout)["include"]


def historical_matrix(path, shards):
    """Load the shard plan that was in force when the log was produced.

    A run's TAP numbering only maps onto the plan that produced it: files are
    numbered in the order that plan lists them. Measure a historical log from a
    checkout of that run's head commit, or pass a saved plan here.
    """
    if path:
        data = json.loads(pathlib.Path(path).read_text())
        return data["include"] if isinstance(data, dict) else data
    return planned_matrix(shards)


def test_counts(files):
    counts = {}
    for name in files:
        path = REPO / name
        if not path.is_file():
            raise SystemExit(
                f"{name} is not present in this tree. TAP numbering maps onto the plan "
                "that produced it, so measure historical logs from the run's head commit."
            )
        counts[name] = len(re.findall(r"(?m)^@test ", path.read_text()))
    return counts


def file_seconds(log_text, matrix):
    rows = defaultdict(list)
    for line in log_text.splitlines():
        parts = line.split("\t", 2)
        if len(parts) != 3:
            continue
        job, step, rest = parts
        match = SHARD_JOB.match(job)
        if not match or step != "Run tests":
            continue
        stamp = TIMESTAMP.match(rest)
        if stamp:
            rows[int(match.group(1))].append((parse_timestamp(stamp.group(1)), stamp.group(2)))

    durations = defaultdict(list)
    for shard in matrix:
        files = shard["files"].split()
        events = rows.get(shard["shard"], [])
        results = []
        for when, text in events:
            tap = TAP.match(text)
            if tap:
                results.append((int(tap.group(1)), when))
        if not results:
            continue
        per_test = {}
        previous = next((when for when, text in events if TAP_PLAN.match(text)), events[0][0])
        for number, when in results:
            per_test[number] = max(0.0, (when - previous).total_seconds())
            previous = when
        counts = test_counts(files)
        cursor = 1
        for name in files:
            span = range(cursor, cursor + counts[name])
            durations[name].append(sum(per_test.get(number, 0.0) for number in span))
            cursor += counts[name]
    return durations


def workflow_shard_count():
    """Read SHARD_COUNT from the workflow the measurement is talking about.

    A literal default here diverges the moment ci.yml changes: TAP numbering
    only maps onto the plan that produced it, so a stale default silently
    measures the wrong files. `--shards` and `--matrix` still override this.
    """
    workflow = REPO / ".github/workflows/ci.yml"
    try:
        text = workflow.read_text()
    except OSError:
        raise SystemExit(f"cannot read {workflow}; pass --shards explicitly") from None
    match = re.search(r"(?m)^  SHARD_COUNT:[ \t]*(\d+)[ \t]*$", text)
    if not match:
        raise SystemExit(f"no SHARD_COUNT in {workflow}; pass --shards explicitly")
    return int(match.group(1))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--run", action="append", default=[], help="GitHub Actions run id")
    parser.add_argument("--log", action="append", default=[], help="saved `gh run view --log` file")
    parser.add_argument(
        "--shards",
        type=int,
        default=None,
        help="shard count used to plan (default: SHARD_COUNT from .github/workflows/ci.yml)",
    )
    parser.add_argument("--repo", help="checkout to measure (defaults to the current directory)")
    parser.add_argument(
        "--matrix",
        help="saved shard plan JSON for a historical log; defaults to planning the current tree",
    )
    parser.add_argument("--write-weights", action="store_true")
    parser.add_argument("--file", action="append", default=[],
                        help="report one Bats file; required and repeatable with --write-weights")
    args = parser.parse_args()

    global REPO
    REPO = resolve_repo(args.repo)
    shards = args.shards if args.shards is not None else workflow_shard_count()
    matrix = historical_matrix(args.matrix, shards)
    logs = [gh_log(run) for run in args.run]
    logs += [pathlib.Path(path).read_text(errors="replace") for path in args.log]
    if not logs:
        raise SystemExit("pass at least one --run or --log")

    merged = defaultdict(list)
    for text in logs:
        for name, values in file_seconds(text, matrix).items():
            merged[name].extend(values)
    medians = {name: statistics.median(values) for name, values in merged.items()}
    if args.write_weights and not args.file:
        raise SystemExit("--write-weights requires at least one --file")
    if args.file:
        missing = sorted(set(args.file) - set(medians))
        if missing:
            raise SystemExit(f"no TAP measurements for requested file(s): {', '.join(missing)}")
        medians = {name: medians[name] for name in dict.fromkeys(args.file)}

    weights_path = REPO / "tests/.ci-shard-weights.json"
    try:
        _, current = load_weights(weights_path)
    except (OSError, ValueError) as exc:
        raise SystemExit(f"invalid CI shard weights: {exc}") from exc
    print(f"{'file':60s} {'median':>8s} {'weight':>8s} {'ratio':>6s}")
    for name, seconds in sorted(medians.items(), key=lambda item: -item[1])[:30]:
        weight = current.get(name, 0.0)
        ratio = seconds / weight if weight else float("nan")
        print(f"{name:60s} {seconds:8.1f} {weight:8.1f} {ratio:6.2f}")

    if args.write_weights:
        if not medians:
            raise SystemExit("no TAP measurements found; no weights written")
        head = subprocess.run(
            ["git", "rev-parse", "HEAD"], cwd=REPO, capture_output=True,
            text=True, check=True,
        ).stdout.strip()
        sources = {
            "analysis_head": head,
            "run_ids": args.run,
            "log_files": [pathlib.Path(path).name for path in args.log],
            "matrix": pathlib.Path(args.matrix).name if args.matrix else f"planned:{shards}",
            "method": "median of preceding TAP result intervals, starting at the plan",
        }
        try:
            written = append_measurements(weights_path, medians, sources)
        except (OSError, ValueError) as exc:
            raise SystemExit(f"cannot write CI shard weights: {exc}") from exc
        for path in written:
            print(f"wrote {path}")
        if not written:
            print("measurements already recorded; no weights changed")


if __name__ == "__main__":
    main()

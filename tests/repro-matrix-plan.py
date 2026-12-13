#!/usr/bin/env python3
"""Validate the reproducibility-matrix plan and emit the CI job matrix.

The plan is the single source of the matrix cells. It is intentionally data,
not workflow YAML: every product combination of the four axes must be either a
case or an exclusion with a written reason, and that rule is enforced here so a
case cannot be dropped without saying why (or added twice without saying so).

Usage:
    repro-matrix-plan.py tests/repro-matrix-cases.json
    repro-matrix-plan.py --matrix tests/repro-matrix-cases.json
"""

import argparse
import itertools
import json
import re
import sys

AXES = ("version", "tracking", "providers", "class")
MIN_REASON_CHARS = 40


def axis_values(document):
    axes = document.get("axes")
    if not isinstance(axes, dict):
        raise ValueError("plan must contain an 'axes' object")
    unexpected = sorted(set(axes) - set(AXES))
    if unexpected:
        raise ValueError(f"unknown axes: {', '.join(unexpected)}")
    missing = sorted(set(AXES) - set(axes))
    if missing:
        raise ValueError(f"plan is missing axes: {', '.join(missing)}")
    values = {}
    for axis in AXES:
        entries = axes[axis]
        if not isinstance(entries, list) or not entries:
            raise ValueError(f"axis '{axis}' must be a non-empty list")
        if any(not isinstance(entry, str) or not entry for entry in entries):
            raise ValueError(f"axis '{axis}' values must be non-empty strings")
        if len(set(entries)) != len(entries):
            raise ValueError(f"axis '{axis}' contains duplicate values")
        values[axis] = list(entries)
    return values


def case_ids(document, values):
    cases = document.get("cases")
    if not isinstance(cases, list):
        raise ValueError("plan must contain a 'cases' list")
    seen = {}
    for index, case in enumerate(cases):
        if not isinstance(case, dict):
            raise ValueError(f"case {index} must be an object")
        extra = sorted(set(case) - set(AXES))
        if extra and not set(extra) <= {"roots", "baseline"}:
            raise ValueError(
                f"case {index} must have exactly the keys {', '.join(AXES)} "
                f"plus the optional 'roots' and 'baseline'; got "
                f"{', '.join(sorted(case))}"
            )
        if "baseline" in case:
            baseline = case["baseline"]
            if (
                not isinstance(baseline, str)
                or not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", baseline)
            ):
                raise ValueError(
                    f"case {index} 'baseline' must be an explicit release tag "
                    f"(vX.Y.Z): got {baseline!r}"
                )
            if case["version"] != "previous":
                raise ValueError(
                    f"case {index} pins baseline {baseline!r} on version="
                    f"{case['version']!r}; an explicit baseline only replaces "
                    f"the 'previous' release selection"
                )
        if "roots" in case:
            roots = case["roots"]
            if type(roots) is not int or roots not in (1, 2):
                raise ValueError(
                    f"case {index} 'roots' must be 1 or 2: 2 marks the A4 "
                    f"path pair the harness actually runs (roots a and b); "
                    f"got {roots!r}"
                )
        for axis in AXES:
            if case[axis] not in values[axis]:
                raise ValueError(
                    f"case {index} uses {axis}={case[axis]!r}, which is not an axis value"
                )
        key = tuple(case[axis] for axis in AXES)
        if key in seen:
            raise ValueError(f"case {index} duplicates case {seen[key]}: {'/'.join(key)}")
        seen[key] = index
    return seen


def exclusion_rules(document):
    exclusions = document.get("exclusions", [])
    if not isinstance(exclusions, list):
        raise ValueError("'exclusions' must be a list")
    rules = []
    for index, rule in enumerate(exclusions):
        if not isinstance(rule, dict):
            raise ValueError(f"exclusion {index} must be an object")
        when = rule.get("when")
        if not isinstance(when, dict) or not when:
            raise ValueError(f"exclusion {index} must contain a non-empty 'when' object")
        unknown = sorted(set(when) - set(AXES))
        if unknown:
            raise ValueError(f"exclusion {index} names unknown axes: {', '.join(unknown)}")
        reason = rule.get("reason")
        if not isinstance(reason, str) or len(reason.strip()) < MIN_REASON_CHARS:
            raise ValueError(
                f"exclusion {index} needs a reason of at least {MIN_REASON_CHARS} characters"
            )
        for axis, accepted in when.items():
            if not isinstance(accepted, list) or not accepted:
                raise ValueError(f"exclusion {index} axis '{axis}' must be a non-empty list")
        rules.append(when)
    return rules


def matches(cell, rule):
    return all(
        cell[AXES.index(axis)] in accepted for axis, accepted in rule.items()
    )


def validate(document):
    values = axis_values(document)
    covered = case_ids(document, values)
    rules = exclusion_rules(document)

    product = list(itertools.product(*(values[axis] for axis in AXES)))
    missing = []
    for cell in product:
        if cell in covered:
            for index, rule in enumerate(rules):
                if matches(cell, rule):
                    raise ValueError(
                        f"case {'/'.join(cell)} is both scheduled and matched by "
                        f"exclusion {index}"
                    )
            continue
        if not any(matches(cell, rule) for rule in rules):
            missing.append(cell)
    if missing:
        preview = "\n  ".join("/".join(cell) for cell in missing[:12])
        more = "" if len(missing) <= 12 else f"\n  ... and {len(missing) - 12} more"
        raise ValueError(
            f"{len(missing)} combination(s) are neither a case nor excluded:\n  {preview}{more}"
        )

    for index, rule in enumerate(rules):
        if not any(matches(cell, rule) and cell not in covered for cell in product):
            raise ValueError(f"exclusion {index} matches no scheduled-away cell (dead rule)")

    for axis in AXES:
        absent = [value for value in values[axis]
                  if not any(cell[AXES.index(axis)] == value for cell in covered)]
        if absent:
            raise ValueError(
                f"no case covers {axis} value(s): {', '.join(absent)}"
            )

    pairs = [case for case in document["cases"] if case.get("roots", 1) == 2]
    if not pairs:
        raise ValueError(
            "no case is marked as an A4 path pair (roots: 2); path "
            "independence would silently leave the matrix"
        )

    return {
        "axes": values,
        "cases": len(covered),
        "exclusions": len(rules),
        "cells": len(product),
        "excluded": len(product) - len(covered),
        "path_pairs": len(pairs),
    }


def emit_matrix(document, values):
    rows = []
    for case in document["cases"]:
        row = {
            "case": "/".join(case[axis] for axis in AXES),
            "version": case["version"],
            "tracking": case["tracking"],
            "providers": case["providers"],
            "class": case["class"],
        }
        if case.get("roots", 1) == 2:
            row["roots"] = case["roots"]
        if case.get("baseline"):
            row["baseline"] = case["baseline"]
        rows.append(row)
    rows.sort(key=lambda row: row["case"])
    return json.dumps({"include": rows}, separators=(",", ":"))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("plan", nargs="?", default="tests/repro-matrix-cases.json")
    parser.add_argument("--matrix", action="store_true",
                        help="print the GitHub Actions matrix JSON")
    args = parser.parse_args()

    try:
        with open(args.plan, encoding="utf-8") as handle:
            document = json.load(handle)
        if not isinstance(document, dict):
            raise ValueError("plan root must be an object")
        if document.get("schema_version") != 1:
            raise ValueError("plan must declare schema_version 1")
        summary = validate(document)
    except (OSError, ValueError) as exc:
        print(f"invalid reproducibility matrix plan: {exc}", file=sys.stderr)
        return 1

    if args.matrix:
        print(emit_matrix(document, summary["axes"]))
    else:
        print(
            "ok: {cases} cases, {exclusions} exclusions, {path_pairs} path "
            "pair(s), {cells} product cells ({excluded} excluded)".format(**summary)
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

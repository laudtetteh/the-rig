"""Load the frozen CI weight baseline with per-file measurement overrides."""

import json
import math
import os
import pathlib


OVERRIDE_DIR = ".ci-shard-weights.d"


def positive_number(value, label):
    try:
        number = float(value) if type(value) in (int, float) else float("nan")
    except (OverflowError, ValueError):
        number = float("nan")
    if not math.isfinite(number) or number <= 0:
        raise ValueError(f"{label} must be a positive finite number")
    return number


def override_path(weights_path, name):
    if not isinstance(name, str) or not name.startswith("tests/") or not name.endswith(".bats"):
        raise ValueError(f"invalid Bats weight path: {name!r}")
    basename = pathlib.PurePosixPath(name).name
    if name != f"tests/{basename}":
        raise ValueError(f"invalid Bats weight path: {name!r}")
    return pathlib.Path(weights_path).parent / OVERRIDE_DIR / f"{basename}.json"


def read_override(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"override must be a regular file: {path}")
    try:
        record = json.loads(path.read_text())
    except (OSError, UnicodeError, ValueError) as exc:
        raise ValueError(f"cannot read override {path}: {exc}") from exc
    if not isinstance(record, dict):
        raise ValueError(f"override must be an object: {path}")
    name = record.get("file")
    if override_path(path.parent.parent / ".ci-shard-weights.json", name) != path:
        raise ValueError(f"override filename does not match file: {path}")
    history = record.get("measurements")
    if not isinstance(history, list) or not history:
        raise ValueError(f"override needs measurements: {path}")
    for index, measurement in enumerate(history):
        if not isinstance(measurement, dict):
            raise ValueError(f"measurement {index} must be an object: {path}")
        positive_number(measurement.get("seconds"), f"measurement {index} in {path}")
        sources = measurement.get("sources")
        if not isinstance(sources, dict) or not sources.get("analysis_head") or not (
            sources.get("run_ids") or sources.get("log_files")
        ):
            raise ValueError(f"measurement {index} lacks provenance: {path}")
    return record


def load_weights(path):
    path = pathlib.Path(path)
    with path.open() as handle:
        baseline = json.load(handle)
    if not isinstance(baseline, dict):
        raise ValueError(f"weights baseline must be an object: {path}")
    default = positive_number(baseline.get("_default", 5.0), "default weight")
    weights = {
        name: positive_number(value, name)
        for name, value in baseline.items()
        if not name.startswith("_")
    }
    directory = path.parent / OVERRIDE_DIR
    if directory.exists() or directory.is_symlink():
        if directory.is_symlink() or not directory.is_dir():
            raise ValueError(f"override path must be a directory: {directory}")
        for entry in sorted(directory.iterdir()):
            if entry.name.startswith("."):
                continue
            if entry.suffix != ".json":
                raise ValueError(f"unexpected override file: {entry}")
            record = read_override(entry)
            weights[record["file"]] = float(record["measurements"][-1]["seconds"])
    return default, weights


def append_measurements(path, medians, sources):
    """Append one sourced measurement per file; leave the baseline unchanged."""
    path = pathlib.Path(path)
    directory = path.parent / OVERRIDE_DIR
    if directory.is_symlink() or (directory.exists() and not directory.is_dir()):
        raise ValueError(f"override path must be a directory: {directory}")
    pending = []
    for name, seconds in sorted(medians.items()):
        target = override_path(path, name)
        record = read_override(target) if target.exists() or target.is_symlink() else {
            "file": name, "measurements": []
        }
        try:
            measured = float(seconds) if type(seconds) in (int, float) else float("nan")
        except (OverflowError, ValueError):
            measured = float("nan")
        if not math.isfinite(measured) or measured < 0:
            raise ValueError(f"measured seconds for {name} must be nonnegative and finite")
        measurement = {
            "seconds": max(0.1, round(measured, 1)),
            "sources": sources,
        }
        if record["measurements"] and record["measurements"][-1] == measurement:
            continue
        record["measurements"].append(measurement)
        pending.append((target, record))
    if pending:
        directory.mkdir(exist_ok=True)
    for target, record in pending:
        temporary = target.with_name(f".{target.name}.{os.getpid()}.tmp")
        temporary.write_text(json.dumps(record, indent=2) + "\n")
        os.replace(temporary, target)
    return [target for target, _ in pending]

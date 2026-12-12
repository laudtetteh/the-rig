#!/usr/bin/env bats

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
CI="$REPO_ROOT/.github/workflows/ci.yml"

@test "ci gate aggregates every required job and fails on any non-success" {
  run python3 - "$CI" <<'PYEOF'
import pathlib, re, sys

text = pathlib.Path(sys.argv[1]).read_text()
match = re.search(r"^  ci-gate:\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|\Z)", text, re.M | re.S)
assert match, "ci-gate job is missing"
block = match.group(1)
# The ruleset pins the exact context string. A suffix ("ci gate v2") or a
# rename would silently unmatch it, so assert the whole line.
assert re.search(r"^    name: ci gate$", block, re.M), "ci-gate check name changed"
assert "if: always()" in block, "ci-gate must run when a dependency fails"

needs = re.search(r"needs: \[([^\]]+)\]", block)
assert needs, "ci-gate has no needs list"
required = {
    "classify", "plan-shards", "test", "test-shard-coverage", "macos-portability",
    "static", "security-recovery", "docs-checks",
}
actual = {item.strip() for item in needs.group(1).split(",")}
assert actual == required, (sorted(actual), sorted(required))

mapping = {
    "CLASSIFY": "classify", "PLAN": "plan-shards", "TEST": "test",
    "COVERAGE": "test-shard-coverage", "MACOS": "macos-portability",
    "STATIC": "static", "SECURITY": "security-recovery",
    "DOCS_CHECKS": "docs-checks",
}
for key, job in mapping.items():
    assert f"{key}: ${{{{ needs.{job}.result }}}}" in block, f"ci-gate {key} does not read {job}.result"
assert "DOCS: ${{ needs.classify.outputs.docs_only }}" in block, "ci-gate does not read the classification"
assert 'exit "$fail"' in block, "ci-gate never exits with the failure status"
print("ok")
PYEOF
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "ci gate is the only check a weight-bearing shard name cannot silently break" {
  # The ruleset requires this aggregate instead of the shard names because the
  # shard names embed their planned weight. Prove the workflow exposes exactly
  # one stable aggregate job.
  run python3 - "$CI" <<'PYEOF'
import pathlib, re, sys

text = pathlib.Path(sys.argv[1]).read_text()
jobs = re.findall(r"^  ([a-z][a-z0-9-]*):\n", text, re.M)
assert jobs.count("ci-gate") == 1, "expected exactly one ci-gate job"
assert len(jobs) == len(set(jobs)), "duplicate job ids"
print("ok")
PYEOF
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "ci gate script fails for every non-success result" {
  local script="$BATS_TEST_TMPDIR/gate.sh"
  python3 - "$CI" "$script" <<'PYEOF'
import pathlib, re, sys, textwrap

text = pathlib.Path(sys.argv[1]).read_text()
match = re.search(r"^  ci-gate:\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|\Z)", text, re.M | re.S)
assert match, "ci-gate job is missing"
run = re.search(r"^        run: \|\n(.*)", match.group(1), re.M | re.S)
assert run, "ci-gate has no run block"
pathlib.Path(sys.argv[2]).write_text(textwrap.dedent(run.group(1)))
PYEOF
  [ -f "$script" ] || return 1

  # gate <docs> <classify> <plan> <test> <coverage> <macos> <static> <security> <docs-checks>
  gate() {
    env DOCS="$1" CLASSIFY="$2" PLAN="$3" TEST="$4" COVERAGE="$5" MACOS="$6" \
      STATIC="$7" SECURITY="$8" DOCS_CHECKS="$9" bash "$script"
  }

  # Full mode: every job succeeded, and the docs-only job did not run.
  run gate false success success success success success success success skipped
  [ "$status" -eq 0 ] || { echo "full mode green set failed: $output"; return 1; }

  # Docs mode: the four matrix jobs are skipped and everything else succeeded.
  run gate true success skipped skipped skipped skipped success success success
  [ "$status" -eq 0 ] || { echo "docs mode green set failed: $output"; return 1; }

  # A skipped shard cannot pass without docs mode — the core #1079 guarantee.
  for broken in \
    "false success skipped success success success success success skipped" \
    "false success success success skipped success success success skipped" \
    "false success success success success skipped success success skipped" \
    "false success skipped skipped skipped skipped success success skipped" \
    "false failure success success success success success success skipped" \
    "false success success failure success success success success skipped" \
    "false success success success success success cancelled success skipped" \
    "false success success success success success success failure skipped" \
    "false success success success success success success success success" \
    ""; do
    # The empty DOCS value is full mode: an unknown classification must never be
    # read as docs mode.
    if [ -z "$broken" ]; then
      run gate "" success success success success success success success skipped
      [ "$status" -eq 0 ] || { echo "unknown docs mode was not treated as full"; return 1; }
      run gate "" success skipped success success success success success skipped
      [ "$status" -eq 1 ] || { echo "unknown docs mode with a skipped shard passed"; return 1; }
      continue
    fi
    run gate $broken
    [ "$status" -eq 1 ] || { echo "full mode accepted: $broken"; return 1; }
  done

  # Docs mode still fails when any fast-path job is not a success, or when a
  # matrix job did not actually skip.
  for broken in \
    "true success skipped skipped skipped skipped success failure success" \
    "true success skipped skipped skipped skipped success success skipped" \
    "true success skipped skipped skipped skipped success success failure" \
    "true failure skipped skipped skipped skipped success success success" \
    "true success success skipped skipped skipped success success success" \
    "true success skipped success skipped skipped success success success" \
    "true success skipped skipped success skipped success success success" \
    "true success skipped skipped skipped success success success success"; do
    run gate $broken
    [ "$status" -eq 1 ] || { echo "docs mode accepted: $broken"; return 1; }
  done
}

@test "ci gate aggregates every macOS job and reads its result" {
  # A macOS job that runs but is not aggregated can fail without turning
  # `ci gate` red — the worst failure shape, because branch protection only
  # sees the aggregate. Enumerate the jobs by their runner instead of trusting
  # a hard-coded list, so a new macOS job id is caught the moment it lands.
  run python3 - "$CI" <<'PYEOF'
import pathlib, re, sys

text = pathlib.Path(sys.argv[1]).read_text()
blocks = {
    match.group(1): match.group(2)
    for match in re.finditer(
        r"^  ([a-z][a-z0-9-]*):\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|\Z)",
        text,
        re.M | re.S,
    )
}
gate = blocks["ci-gate"]
needs_match = re.search(r"needs: \[([^\]]+)\]", gate)
assert needs_match, "ci-gate has no needs list"
needs = {item.strip() for item in needs_match.group(1).split(",")}

macos_jobs = [
    job for job, block in blocks.items()
    if re.search(r"(?m)^    runs-on: macos", block)
]
assert macos_jobs, "no macOS job found in ci.yml"
for job in macos_jobs:
    assert job in needs, f"macOS job {job} is not in ci-gate's needs: {sorted(needs)}"
    assert f"needs.{job}.result" in gate, (
        f"ci-gate does not read needs.{job}.result, so a red {job} passes the gate"
    )
print("ok")
PYEOF
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "macOS portability matrix keeps every subset file exactly once" {
  # The five-way split (#1093) is only safe if no test file is duplicated or
  # dropped and the groups fit GitHub's five concurrent macOS jobs. Freeze the
  # union: changing the macOS subset is then a deliberate edit to this list,
  # not a silent omission. The Ubuntu matrix remains the complete-suite gate.
  run python3 - "$CI" <<'PYEOF'
import pathlib, re, sys

text = pathlib.Path(sys.argv[1]).read_text()
match = re.search(r"^  macos-portability:\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|\Z)", text, re.M | re.S)
assert match, "macos-portability job is missing"
block = match.group(1)
matrix = re.search(r"^      matrix:\n(.*?)(?=^    steps:)", block, re.M | re.S)
assert matrix, "macos-portability has no matrix"

entries = re.findall(
    r"^          - group: (\S+)\n            files: >-\n"
    r"((?:              tests/\S+\n)+)",
    matrix.group(1),
    re.M,
)
assert entries, "macos-portability matrix lists no groups"

expected = {
    "tests/test_install_concurrency.bats",
    "tests/test_install_idempotence.bats",
    "tests/test_base_branch_manifest_freshness.bats",
    "tests/test_commit_policy_runtime.bats",
    "tests/test_codex_config_merge.bats",
    "tests/test_provider_reminders.bats",
    "tests/test_precommit_skip_list.bats",
    "tests/test_security_recovery_gates.bats",
    "tests/test_interactive_timeout.bats",
    "tests/test_commit_attribution.bats",
    "tests/test_hook_lifecycle.bats",
    "tests/test_contextual_tips.bats",
    "tests/test_install_d_part2.bats",
    "tests/test_upgrade_reports.bats",
    "tests/test_upgrade_reports_part2.bats",
    "tests/test_upgrade_recovery.bats",
}

groups = [name for name, _ in entries]
assert len(groups) == len(set(groups)), f"duplicate group names: {groups}"
# GitHub caps an account at five concurrent macOS jobs. A sixth leg queues
# behind this run's own legs, which raises the critical path instead of
# lowering it.
assert len(groups) <= 5, f"{len(groups)} macOS groups exceeds the 5-slot cap: {groups}"

root = pathlib.Path(sys.argv[1]).resolve().parent.parent.parent
seen = []
for name, files in entries:
    listed = [line.strip() for line in files.splitlines() if line.strip()]
    assert listed, f"group {name} has no files"
    for path in listed:
        assert path.startswith("tests/") and path.endswith(".bats"), path
        assert (root / path).is_file(), f"group {name} names a missing test: {path}"
        seen.append(path)

duplicates = sorted({path for path in seen if seen.count(path) > 1})
assert not duplicates, f"test files listed in more than one group: {duplicates}"
assert set(seen) == expected, (
    "macOS subset changed without updating this guard; "
    f"missing: {sorted(expected - set(seen))}; unexpected: {sorted(set(seen) - expected)}"
)
print("ok")
PYEOF
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

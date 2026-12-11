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
assert "name: ci gate" in block, "ci-gate check name changed"
assert "if: always()" in block, "ci-gate must run when a dependency fails"

needs = re.search(r"needs: \[([^\]]+)\]", block)
assert needs, "ci-gate has no needs list"
required = {
    "plan-shards", "test", "test-shard-coverage", "macos-portability",
    "static", "security-recovery",
}
actual = {item.strip() for item in needs.group(1).split(",")}
assert actual == required, (sorted(actual), sorted(required))

mapping = {
    "PLAN": "plan-shards", "TEST": "test", "COVERAGE": "test-shard-coverage",
    "MACOS": "macos-portability", "STATIC": "static", "SECURITY": "security-recovery",
}
for key, job in mapping.items():
    assert f"{key}: ${{{{ needs.{job}.result }}}}" in block, f"ci-gate {key} does not read {job}.result"
assert 'if [ "$result" != "success" ]' in block, "ci-gate does not fail on a non-success"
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
  run env PLAN=success TEST=success COVERAGE=success MACOS=success STATIC=success SECURITY=success bash "$script"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  for broken in TEST=failure TEST=cancelled COVERAGE=skipped MACOS=failure STATIC=cancelled SECURITY=failure; do
    run env PLAN=success TEST=success COVERAGE=success MACOS=success STATIC=success SECURITY=success "$broken" bash "$script"
    [ "$status" -eq 1 ] || { echo "$broken did not fail the gate"; return 1; }
  done
}

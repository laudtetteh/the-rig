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

#!/usr/bin/env bats
#
# tests/test_opencode_subagent_control.bats — #785 workstream C.
#
# Proves the plugin-level subagent control surface for the exact OpenCode
# V2.4.2 runtime: wait, bounded wait, steer, and interrupt. The shipped
# `rig-observer` remains observation-only; the fixture drives its own probe
# plugin so no control policy is installed by The Rig.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/subagent-control-contract.py"
  OBSERVER_PLUGIN="$REPO_ROOT/templates/project/.opencode/plugins/rig-observer.ts"
  OBSERVER_CORE="$REPO_ROOT/templates/project/.opencode/rig-observer/core.mjs"
}

@test "subagent control fixture is pinned to the exact V2.4.2 binary" {
  [ -f "$FIXTURE" ]
  run grep -F 'EXPECTED = "2.4.2"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'SHA256 = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'MODES = {"wait", "wait_timeout", "steer", "interrupt"}' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'AbortSignal.timeout(1200)' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'ctx.session.wait({ sessionID: child })' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'ctx.session.prompt({ sessionID: child' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'ctx.session.interrupt({ sessionID: child })' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'result.get("delivery") != "steer"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'get("interrupted") is not True' "$FIXTURE"
  [ "$status" -eq 0 ]
}

@test "shipped observer installs no subagent control policy" {
  run grep -F 'does not control or wait' "$OBSERVER_PLUGIN"
  [ "$status" -eq 0 ]
  run grep -E 'session\.(wait|interrupt|prompt|create)\(' "$OBSERVER_PLUGIN"
  [ "$status" -eq 1 ]
  run grep -E 'session\.(wait|interrupt|prompt|create)\(' "$OBSERVER_CORE"
  [ "$status" -eq 1 ]
  run grep -F '"control_policy_installed": False' "$FIXTURE"
  [ "$status" -eq 0 ]
}

@test "observer records carry the runtime durable replay key" {
  command -v node >/dev/null || skip "node is required for the OpenCode observer unit test"
  RECORDS="$REPO_ROOT/tests/fixtures/opencode/end-subagent-records.json"
  run node --input-type=module - "$OBSERVER_CORE" "$RECORDS" <<'JS'
import { readFileSync } from "node:fs"
import { pathToFileURL } from "node:url"
const core = await import(pathToFileURL(process.argv[2]).href)
const records = JSON.parse(readFileSync(process.argv[3], "utf8"))
const opts = { version: "2.4.2", supported: true }

const end = core.classify(records.durable_end, opts).record
if (!end || end.durableKey !== "ses_root0000000000000000000:22") {
  throw new Error(`end durable key: ${JSON.stringify(end)}`)
}
const child = core.classify(records.child_created, opts).record
if (!child || child.durableKey !== "ses_child000000000000000000:0") {
  throw new Error(`lineage durable key: ${JSON.stringify(child)}`)
}
const running = core.classify(records.job_running, opts).record
if (!running || running.durableKey !== null) {
  throw new Error(`non-durable job key: ${JSON.stringify(running)}`)
}
if (core.durableKeyOf({ durable: { aggregateID: "x" } }) !== null) {
  throw new Error("incomplete durable identity accepted")
}
JS
  [ "$status" -eq 0 ]
}

@test "docs record subagent control as proven but not installed" {
  MATRIX="$REPO_ROOT/docs/opencode-parity-acceptance-matrix.md"
  CONTRACT="$REPO_ROOT/docs/opencode-runtime-contract.md"
  run grep -F 'control surface proven' "$MATRIX"
  [ "$status" -eq 0 ]
  run grep -F 'ctx.session.wait' "$CONTRACT"
  [ "$status" -eq 0 ]
  run grep -F 'ctx.session.interrupt' "$CONTRACT"
  [ "$status" -eq 0 ]
  run grep -F 'delivery: "steer"' "$CONTRACT"
  [ "$status" -eq 0 ]
  run grep -F 'no subagent control policy' "$CONTRACT"
  [ "$status" -eq 0 ]
}

@test "V2.4.2 plugin can wait on, steer, and interrupt a real subagent" {
  [ "${RIG_OPENCODE_SUBAGENT_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_SUBAGENT_LIVE=1 for the exact installed V2.4.2 subagent-control probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"

  for mode in wait wait_timeout steer interrupt; do
    run python3 "$FIXTURE" "$OPENCODE_BIN" "$mode"
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    MODE="$mode" python3 - "$output" <<'PY'
import json, os, sys
evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2", evidence
assert evidence["binary_sha256"] == "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649", evidence
assert evidence["mode"] == os.environ["MODE"], evidence
assert evidence["child_id"] != evidence["parent_id"], evidence
assert evidence["control_policy_installed"] is False, evidence
mode = evidence["mode"]
if mode == "wait":
    assert evidence["control"]["ms"] >= evidence["child_delay_seconds"] * 800, evidence["control"]
    assert evidence["child_outcome"] == "succeeded", evidence
    assert "completed" in evidence["job_statuses"], evidence
elif mode == "wait_timeout":
    assert evidence["control"]["ms"] <= 3000, evidence["control"]
    assert evidence["child_outcome"] == "succeeded", evidence
elif mode == "steer":
    assert evidence["control"]["result"]["delivery"] == "steer", evidence["control"]
    assert evidence["child_model_requests_with_steer"] == 1, evidence
    assert "STEERED_DONE" in " ".join(evidence["child_assistant_texts"]), evidence
    assert evidence["job_statuses"].count("completed") == 1, evidence
    assert "STEERED_DONE" in " ".join(evidence["background_results"]), evidence
elif mode == "interrupt":
    assert evidence["control"]["result"]["interrupted"] is True, evidence["control"]
    assert "cancelled" in evidence["job_statuses"], evidence
    assert "aborted" in evidence["child_errors"], evidence
    assert evidence["child_outcome"] == "interrupted", evidence
    assert "cancelled" in " ".join(evidence["background_results"]), evidence
PY
  done
}

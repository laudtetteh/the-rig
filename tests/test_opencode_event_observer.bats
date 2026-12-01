#!/usr/bin/env bats
#
# tests/test_opencode_event_observer.bats — #752 Capabilities 5 and 6.
#
# The observer records two durable signals: `session.deleted` as the only end,
# and subagent lineage from `session.created` with a parent plus
# `experimental.job.updated`. It runs no wrap obligation and controls no
# subagent, so it is reported separately from the other adapters.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  PLUGIN="$REPO_ROOT/templates/project/.opencode/plugins/rig-observer.ts"
  CORE="$REPO_ROOT/templates/project/.opencode/rig-observer/core.mjs"
  RECORDS="$REPO_ROOT/tests/fixtures/opencode/end-subagent-records.json"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/end-observer-contract.py"
}

@test "event observer pins exactly OpenCode 2.4.2 and subscribes to the event stream" {
  [ -f "$PLUGIN" ]
  [ -f "$CORE" ]
  run grep -F 'SUPPORTED_VERSION = "2.4.2"' "$CORE"
  [ "$status" -eq 0 ]
  run grep -F 'ctx?.event?.subscribe' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'session.deleted' "$CORE"
  [ "$status" -eq 0 ]
  run grep -F 'experimental.job.updated' "$CORE"
  [ "$status" -eq 0 ]
}

@test "event observer claims no wrap obligation and no subagent control" {
  run grep -F 'does not run wrap obligations' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'does not control or wait' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'Observation only' "$PLUGIN"
  [ "$status" -eq 0 ]
}

@test "installer classifies the observer as Rig-owned and gates it on OpenCode" {
  run grep -F '.opencode/plugins/rig-observer.ts' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F '.opencode/rig-observer/*' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F 'is_opencode_native_adapter' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run grep -F 'has_agent "$PROJECT_AGENT" opencode' "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
}

@test "observer core treats idle as not-end and session.deleted as the only end" {
  command -v node >/dev/null || skip "node is required for the OpenCode observer unit test"
  run node --input-type=module - "$CORE" "$RECORDS" <<'JS'
import { readFileSync } from "node:fs"
import { pathToFileURL } from "node:url"
const core = await import(pathToFileURL(process.argv[2]).href)
const records = JSON.parse(readFileSync(process.argv[3], "utf8"))
const opts = { version: "2.4.2", supported: true }

const idle = core.classify(records.idle_is_not_end, opts)
if (idle.record !== null) throw new Error(`idle produced a record: ${JSON.stringify(idle)}`)
if (idle.reason !== "ignored") throw new Error(`idle reason: ${idle.reason}`)

const end = core.classify(records.durable_end, opts)
if (!end.record || end.record.kind !== "end") throw new Error(JSON.stringify(end))
if (end.record.signal !== "session.deleted") throw new Error(end.record.signal)
if (end.record.durable !== true) throw new Error("end not marked durable")

const rootEvent = core.classify(records.root_created, opts)
if (rootEvent.record !== null) throw new Error("root creation is not lineage")

const child = core.classify(records.child_created, opts)
if (!child.record || child.record.kind !== "lineage") throw new Error(JSON.stringify(child))
if (child.record.parentID !== "ses_root0000000000000000000") throw new Error(child.record.parentID)
if (child.record.sessionID !== "ses_child000000000000000000") throw new Error(child.record.sessionID)

const running = core.classify(records.job_running, opts)
if (!running.record || running.record.status !== "running") throw new Error(JSON.stringify(running))
const completed = core.classify(records.job_completed, opts)
if (!completed.record || completed.record.status !== "completed") throw new Error(JSON.stringify(completed))

// A replayed job update merges into the same edge and keeps the latest status.
const key = core.recordKey(running.record)
if (key !== core.recordKey(completed.record)) throw new Error("lineage key unstable")
const merged = core.mergeRecord(running.record, completed.record)
if (merged.status !== "completed" || merged.parentID !== "ses_root0000000000000000000") {
  throw new Error(JSON.stringify(merged))
}

const unrelated = core.classify(records.unrelated_event, opts)
if (unrelated.record !== null) throw new Error("unrelated event recorded")

// Fail closed: malformed payloads and unsupported versions never record.
for (const bad of [{}, { type: "session.deleted" }, { type: "session.created", parentID: "not-a-session", sessionID: "ses_ok00000000000000000000" }]) {
  const result = core.classify(bad, opts)
  if (result.record !== null) throw new Error(`malformed accepted: ${JSON.stringify(bad)}`)
}
const wrongVersion = core.classify(records.durable_end, { version: "2.5.0", supported: true })
if (wrongVersion.record !== null) throw new Error("unsupported version recorded")
JS
  [ "$status" -eq 0 ]
}

@test "observer live fixture is pinned and disclaims wrap and subagent control" {
  run grep -F 'EXPECTED = "2.4.2"' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"wrap_claim": False' "$FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"subagent_control_claim": False' "$FIXTURE"
  [ "$status" -eq 0 ]
}

@test "V2.4.2 observer records a durable end only after session.deleted" {
  [ "${RIG_OPENCODE_OBSERVER_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_OBSERVER_LIVE=1 for the exact installed V2.4.2 observer probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run python3 "$FIXTURE" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2"
assert evidence["ended_while_idle"] is False, evidence
assert evidence["end_records"], evidence
assert evidence["end_records"][0]["signal"] == "session.deleted"
assert evidence["get_after_delete_status"] == 404
assert evidence["wrap_claim"] is False
assert evidence["subagent_control_claim"] is False
PY
}

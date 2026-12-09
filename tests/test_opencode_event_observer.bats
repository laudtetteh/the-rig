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

@test "event observer accepts the tested OpenCode releases and subscribes to the event stream" {
  [ -f "$PLUGIN" ]
  [ -f "$CORE" ]
  run grep -F 'TESTED_VERSIONS = Object.freeze(["2.4.2", "2.4.5", "2.4.6", "2.5.0"])' "$CORE"
  [ "$status" -eq 0 ]
  run grep -F 'ctx?.event?.subscribe' "$PLUGIN"
  [ "$status" -eq 0 ]
  run grep -F 'session.deleted' "$CORE"
  [ "$status" -eq 0 ]
  run grep -F 'experimental.job.updated' "$CORE"
  [ "$status" -eq 0 ]
  # A durable end is handed to the documented consumer; the observer itself
  # still runs no wrap obligation and controls no subagent.
  run grep -F '"session", "reconcile"' "$PLUGIN"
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
if (end.record.durableKey !== "ses_root0000000000000000000:22") {
  throw new Error(`end durable key: ${end.record.durableKey}`)
}

const rootEvent = core.classify(records.root_created, opts)
if (rootEvent.record !== null) throw new Error("root creation is not lineage")

const child = core.classify(records.child_created, opts)
if (!child.record || child.record.kind !== "lineage") throw new Error(JSON.stringify(child))
if (child.record.parentID !== "ses_root0000000000000000000") throw new Error(child.record.parentID)
if (child.record.sessionID !== "ses_child000000000000000000") throw new Error(child.record.sessionID)
if (child.record.durableKey !== "ses_child000000000000000000:0") throw new Error(child.record.durableKey)

const running = core.classify(records.job_running, opts)
if (!running.record || running.record.status !== "running") throw new Error(JSON.stringify(running))
if (running.record.durableKey !== null) throw new Error("job update claimed a durable key")
const completed = core.classify(records.job_completed, opts)
if (!completed.record || completed.record.status !== "completed") throw new Error(JSON.stringify(completed))

// The runtime emits the job payload under `data.info` with `properties: null`.
// The tolerant reader must produce the same edge from that observed shape.
const dataInfo = core.classify(records.job_running_data_info, opts)
if (!dataInfo.record || dataInfo.record.kind !== "lineage") throw new Error(JSON.stringify(dataInfo))
if (dataInfo.record.status !== "running") throw new Error(JSON.stringify(dataInfo))
if (dataInfo.record.parentID !== "ses_root0000000000000000000") throw new Error(JSON.stringify(dataInfo))
if (dataInfo.record.sessionID !== "ses_child000000000000000000") throw new Error(JSON.stringify(dataInfo))
if (core.recordKey(dataInfo.record) !== core.recordKey(running.record)) {
  throw new Error("data.info job record produced a different edge")
}

// A replayed job update merges into the same edge and keeps the latest status.
const key = core.recordKey(running.record)
if (key !== core.recordKey(completed.record)) throw new Error("lineage key unstable")
const merged = core.mergeRecord(running.record, completed.record)
if (merged.status !== "completed" || merged.parentID !== "ses_root0000000000000000000") {
  throw new Error(JSON.stringify(merged))
}

const unrelated = core.classify(records.unrelated_event, opts)
if (unrelated.record !== null) throw new Error("unrelated event recorded")

// A job that is not a subagent must never become a lineage edge, and a job
// event that carries no child must never look like a session parenting itself.
const otherJob = core.classify(records.non_subagent_job, opts)
if (otherJob.record !== null) throw new Error("non-subagent job recorded as lineage")

// Fail closed: malformed payloads and unsupported versions never record.
for (const bad of [
  {},
  { type: "session.deleted" },
  { type: "session.created", parentID: "not-a-session", sessionID: "ses_ok00000000000000000000" },
  { type: "session.created", parentID: "ses_self000000000000000000", sessionID: "ses_self000000000000000000" },
  { type: "experimental.job.updated", properties: { info: { kind: "subagent", sessionID: "ses_root0000000000000000000", status: "running" } } },
  { type: "experimental.job.updated", properties: { info: { kind: "subagent", sessionID: "ses_root0000000000000000000", childSessionID: "ses_root0000000000000000000", status: "running" } } },
]) {
  const result = core.classify(bad, opts)
  if (result.record !== null) throw new Error(`malformed accepted: ${JSON.stringify(bad)}`)
}
const wrongVersion = core.classify(records.durable_end, { version: "2.5.1", supported: true })
if (wrongVersion.record !== null) throw new Error("unsupported version recorded")
JS
  [ "$status" -eq 0 ]
}

@test "observer live fixture is pinned and disclaims wrap and subagent control" {
  run grep -F 'EXPECTED = os.environ.get("EXPECTED_VERSION", "2.4.2")' "$FIXTURE"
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
assert evidence["messages_before_delete"] >= 2, evidence
assert evidence["ended_while_idle"] is False, evidence
assert evidence["end_records"], evidence
assert evidence["end_records"][0]["signal"] == "session.deleted"
assert evidence["get_after_delete_status"] == 404
assert evidence["wrap_claim"] is False
assert evidence["subagent_control_claim"] is False
PY
}

@test "OpenCode install records the observer and doctor reports it separately" {
  local target="$BATS_TEST_TMPDIR/oc-project"
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$target" "$bin"
  git -C "$target" init -q
  printf '{"scripts":{}}\n' > "$target/package.json"
  # CI has no OpenCode binary; the installer requires the pinned version.
  cat > "$bin/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$bin/opencode"
  run env PATH="$bin:$PATH" bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Test --tracking repo --strategy merge --project-agent opencode --yes
  [ "$status" -eq 0 ]
  [ -f "$target/.opencode/plugins/rig-observer.ts" ]
  [ -f "$target/.opencode/rig-observer/core.mjs" ]
  python3 - "$target" <<'PY'
import json, sys
from pathlib import Path
target = Path(sys.argv[1])
entries = json.loads((target / ".rig/memory/.rig-manifest.json").read_text())["entries"]
for rel in (".opencode/plugins/rig-observer.ts", ".opencode/rig-observer/core.mjs"):
    entry = entries[rel]
    assert entry["owner"] == "rig", (rel, entry)
    assert entry["source"] == "opencode-native", (rel, entry)
    assert entry["provider"] == "opencode", (rel, entry)
PY
  run "$target/bin/rig" doctor --json
  [ -n "$output" ]
  python3 - "$output" <<'PY'
import json, sys
checks = {item["name"]: item for item in json.loads(sys.argv[1])["checks"]}
observer = checks["opencode_event_observer"]
assert observer["state"] == "pass", observer
assert "durable end" in observer["detail"], observer
assert "wrap obligations are not installed and no subagent control policy is applied" in observer["detail"], observer
assert checks["opencode_guard_adapter"]["state"] == "pass", checks["opencode_guard_adapter"]
PY
}

@test "doctor fails when the observer is recorded but its files are missing" {
  local target="$BATS_TEST_TMPDIR/oc-missing"
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$target" "$bin"
  git -C "$target" init -q
  printf '{"scripts":{}}\n' > "$target/package.json"
  cat > "$bin/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$bin/opencode"
  run env PATH="$bin:$PATH" bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Test --tracking repo --strategy merge --project-agent opencode --yes
  [ "$status" -eq 0 ]
  rm -f "$target/.opencode/rig-observer/core.mjs"
  run "$target/bin/rig" doctor --json
  [ -n "$output" ]
  python3 - "$output" <<'PY'
import json, sys
checks = {item["name"]: item for item in json.loads(sys.argv[1])["checks"]}
observer = checks["opencode_event_observer"]
assert observer["state"] == "fail", observer
assert "missing event observer" in observer["detail"], observer
PY
}

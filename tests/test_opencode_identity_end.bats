#!/usr/bin/env bats
#
# tests/test_opencode_identity_end.bats — #785 workstreams A and B.
#
# Workstream A: the plugin surface was re-probed instead of trusting the earlier
# root-only observation. A derived session DOES report parentage
# (`ctx.session.get().parentID` for a child, `fork.sessionID` for a fork), so
# the session adapter records it and no longer calls root-only a runtime limit.
#
# Workstream B: `session.deleted` is the only end, it cascades, and its payload
# carries no parentage. Process exit and server shutdown emit `location.shutdown`
# but it is live-only (no durable envelope) and only synchronous work survives,
# so no wrap obligation is defined.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  IDENTITY_FIXTURE="$REPO_ROOT/tests/fixtures/opencode/identity-lineage-contract.py"
  END_FIXTURE="$REPO_ROOT/tests/fixtures/opencode/end-shutdown-contract.py"
  TUI_FIXTURE="$REPO_ROOT/tests/fixtures/opencode/tui-exit-contract.py"
  CORE="$REPO_ROOT/templates/project/.opencode/rig-session/core.mjs"
  OBSERVER_CORE="$REPO_ROOT/templates/project/.opencode/rig-observer/core.mjs"
}

@test "identity and end fixtures pin the exact runtime version and binary hash" {
  for fixture in "$IDENTITY_FIXTURE" "$END_FIXTURE" "$TUI_FIXTURE"; do
    [ -f "$fixture" ]
    run grep -F 'EXPECTED = "2.4.2"' "$fixture"
    [ "$status" -eq 0 ]
    run grep -F 'SHA256 = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"' "$fixture"
    [ "$status" -eq 0 ]
    # Disposable roots and a runtime-generated password: no fixture constant.
    run grep -F 'OPENCODE_DISABLE_MODELS_FETCH' "$fixture"
    [ "$status" -eq 0 ]
    run grep -F 'secrets.token_hex' "$fixture"
    [ "$status" -eq 0 ]
  done
}

@test "identity fixture covers child, fork, resume, and decline of inference" {
  run grep -F 'ctx.session.list' "$IDENTITY_FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'session.forked' "$IDENTITY_FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'fork_parentage_via_session_get' "$IDENTITY_FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'child_parentage_via_session_get' "$IDENTITY_FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F '"--fork"' "$IDENTITY_FIXTURE"
  [ "$status" -eq 0 ]
}

@test "end fixture disclaims a wrap obligation and probes shutdown persistence" {
  run grep -F 'defines no wrap obligation' "$END_FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'location.shutdown' "$END_FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'RIG_ES_SHUTDOWN_SYNC' "$END_FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'RIG_ES_SHUTDOWN_ASYNC' "$END_FIXTURE"
  [ "$status" -eq 0 ]
  run grep -F 'session.deleted' "$END_FIXTURE"
  [ "$status" -eq 0 ]
}

@test "session core reads native fork and child parentage and refuses malformed relations" {
  command -v node >/dev/null || skip "node is required for the OpenCode session unit test"
  run node --input-type=module - "$CORE" <<'JS'
import { pathToFileURL } from "node:url"
const core = await import(pathToFileURL(process.argv[2]).href)

// A root reports neither field and must stay a root.
const root = core.parentageFromSession({ id: "ses_root", parentID: null, fork: null }, "ses_root")
if (root.parentNativeSessionId !== null || root.relation !== null) throw new Error(JSON.stringify(root))

// A child reports parentID.
const child = core.parentageFromSession({ parentID: "ses_parent" }, "ses_child")
if (child.parentNativeSessionId !== "ses_parent" || child.relation !== "child") throw new Error(JSON.stringify(child))

// A fork reports fork.sessionID, and the boundary is not parentage.
const fork = core.parentageFromSession(
  { parentID: null, fork: { sessionID: "ses_source", boundary: { type: "through" } } }, "ses_fork")
if (fork.parentNativeSessionId !== "ses_source" || fork.relation !== "fork") throw new Error(JSON.stringify(fork))

// Fail closed: self-parentage, malformed parents, and missing records.
for (const [info, id] of [
  [{ parentID: "ses_self" }, "ses_self"],
  [{ parentID: "not-native" }, "ses_self"],
  [{ fork: { sessionID: 42 } }, "ses_self"],
  [{ fork: "ses_source" }, "ses_self"],
  [{}, "ses_self"],
  [null, "ses_self"],
]) {
  const result = core.parentageFromSession(info, id)
  if (result.parentNativeSessionId !== null || result.relation !== null) {
    throw new Error(`accepted malformed parentage: ${JSON.stringify({ info, id })}`)
  }
}

// The bind arguments carry the relation only with a parent.
const childArgs = core.buildBindArgs({ sessionID: "ses_child", parentNativeSessionId: "ses_parent", relation: "child" })
const expected = ["session", "bind", "--agent", "opencode", "--native-session-id", "ses_child",
  "--source", "hook", "--parent-native-session-id", "ses_parent", "--lineage-relation", "child"]
if (JSON.stringify(childArgs) !== JSON.stringify(expected)) throw new Error(JSON.stringify(childArgs))
const rootArgs = core.buildBindArgs({ sessionID: "ses_root" })
if (JSON.stringify(rootArgs) !== JSON.stringify(["session", "bind", "--agent", "opencode",
  "--native-session-id", "ses_root", "--source", "hook"])) throw new Error(JSON.stringify(rootArgs))
// An unknown relation must not be forwarded to the bind authority.
const unknown = core.buildBindArgs({ sessionID: "ses_x", parentNativeSessionId: "ses_p", relation: "sibling" })
if (unknown.includes("--lineage-relation")) throw new Error(JSON.stringify(unknown))
JS
  [ "$status" -eq 0 ]
}

@test "observer core records no end for location.shutdown or a live idle event" {
  command -v node >/dev/null || skip "node is required for the OpenCode observer unit test"
  run node --input-type=module - "$OBSERVER_CORE" <<'JS'
import { pathToFileURL } from "node:url"
const core = await import(pathToFileURL(process.argv[2]).href)
const opts = { version: "2.4.2", supported: true }
for (const event of [
  { type: "location.shutdown", data: {} },
  { type: "session.execution.succeeded", data: { sessionID: "ses_root" } },
  { type: "session.viewed", data: { sessionID: "ses_root" } },
]) {
  const result = core.classify(event, opts)
  if (result.record !== null) throw new Error(`recorded ${JSON.stringify(event)}: ${JSON.stringify(result)}`)
}
const end = core.classify({ type: "session.deleted", data: { sessionID: "ses_root" } }, opts)
if (!end.record || end.record.kind !== "end") throw new Error(JSON.stringify(end))
JS
  [ "$status" -eq 0 ]
}

@test "OpenCode bind records a native relation and rejects an invalid one" {
  local target="$BATS_TEST_TMPDIR/oc-relation"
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

  local rigdir
  if [ -f "$target/.rigpath" ]; then rigdir="$(cat "$target/.rigpath")"; else rigdir="$target/.rig"; fi

  run env RIG_ROOT="$target" RIG_DIR="$rigdir" "$target/bin/rig" session bind \
    --agent opencode --native-session-id ses_parent0001 --source hook
  [ "$status" -eq 0 ]

  run env RIG_ROOT="$target" RIG_DIR="$rigdir" "$target/bin/rig" session bind \
    --agent opencode --native-session-id ses_child0001 --source hook \
    --parent-native-session-id ses_parent0001 --lineage-relation child
  [ "$status" -eq 0 ]

  # The relation survives doctor's lineage graph and is recorded, not inferred.
  run env RIG_ROOT="$target" RIG_DIR="$rigdir" "$target/bin/rig" session doctor --json
  [ "$status" -eq 0 ]
  python3 - "$target" <<'PY'
import glob, json, sys
from pathlib import Path
records = []
for path in glob.glob(str(Path(sys.argv[1]) / ".rig/memory/sessions/session-*.json")):
    records.append(json.loads(Path(path).read_text()))
child = next(r for r in records if r["native"]["session_id"] == "ses_child0001")
assert child["lineage"]["kind"] == "fork", child["lineage"]
assert child["lineage"]["relation"] == "child", child["lineage"]
assert child["lineage"]["parent_native_session_id"] == "ses_parent0001", child["lineage"]
parent = next(r for r in records if r["native"]["session_id"] == "ses_parent0001")
assert parent["lineage"]["kind"] == "root", parent["lineage"]
assert "relation" not in parent["lineage"], parent["lineage"]
PY

  # The human-readable line names the relation, not the stored edge kind: a
  # derived child must not print "fork of".
  run env RIG_ROOT="$target" RIG_DIR="$rigdir" "$target/bin/rig" session current \
    --agent opencode --native-session-id ses_child0001
  [ "$status" -eq 0 ]
  case "$output" in *"child of"*) ;; *) return 1 ;; esac
  case "$output" in *"fork of"*) return 1 ;; esac

  # An unknown relation is refused before a record is written.
  run env RIG_ROOT="$target" RIG_DIR="$rigdir" "$target/bin/rig" session bind \
    --agent opencode --native-session-id ses_bad0001 --source hook \
    --parent-native-session-id ses_parent0001 --lineage-relation sibling
  [ "$status" -eq 3 ]
  case "$output" in *invalid_lineage_relation*) ;; *) return 1 ;; esac
}

@test "docs record the proven parentage and shutdown boundaries" {
  run grep -F 'fork' "$REPO_ROOT/docs/opencode-runtime-contract.md"
  [ "$status" -eq 0 ]
  run grep -F 'location.shutdown' "$REPO_ROOT/docs/opencode-runtime-contract.md"
  [ "$status" -eq 0 ]
  run grep -F 'location.shutdown' "$REPO_ROOT/docs/opencode-parity-acceptance-matrix.md"
  [ "$status" -eq 0 ]
}

@test "identity lineage live probe proves native child and fork parentage" {
  [ "${RIG_OPENCODE_IDENTITY_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_IDENTITY_LIVE=1 for the exact installed V2.4.2 identity probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run python3 "$IDENTITY_FIXTURE" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2"
assert evidence["fork_parentage_via_session_get"] is True, evidence
assert evidence["child_parentage_via_session_get"] is True, evidence
assert evidence["fork_hook_fired"] is True, evidence
assert evidence["session_get_ever_exposed_parentID"] is True, evidence
# The resumed fork must expose its source; the CLI fork must fire the hook.
assert evidence["resume_fork"]["session_gets"], evidence["resume_fork"]
assert evidence["resume_fork"]["session_gets"][0]["fork"], evidence["resume_fork"]
assert "fork" in evidence["cli_fork"]["hooks"], evidence["cli_fork"]
PY
}

@test "end and shutdown live probe proves the cascade, activity, and shutdown limits" {
  [ "${RIG_OPENCODE_END_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_END_LIVE=1 for the exact installed V2.4.2 end probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run python3 "$END_FIXTURE" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2"
cascade = evidence["cascade"]
# The root and every child end, and an unprompted session is not exempt.
assert cascade["root"] in cascade["deleted_session_ids"], cascade
assert cascade["active_child"] in cascade["deleted_session_ids"], cascade
assert cascade["idle_child"] in cascade["deleted_session_ids"], cascade
assert cascade["idle_root_deleted_events"], cascade
assert cascade["phantom_deleted_events"] == [], cascade
# The end payload has no parentage, and it is durable.
for event in cascade["deleted_events"]:
    assert list(event["data"].keys()) == ["sessionID"], event
    assert event["durable"] and event["durable"]["aggregateID"] == event["sessionID"], event
# Shutdown is live-only: no durable envelope, no session end.
for record in evidence["server_shutdown"]["shutdown_events"]:
    assert record["durable"] is None, record
assert evidence["standalone_complete"]["shutdown_events"], evidence
assert evidence["standalone_complete"]["deleted_events"] == [], evidence
# A shutdown handler can persist synchronously; delayed work is not guaranteed.
assert evidence["server_shutdown"]["sync_markers"] >= 1, evidence
PY
}

@test "TUI exit live probe proves the interface is not an end" {
  [ "${RIG_OPENCODE_TUI_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_TUI_LIVE=1 for the exact installed V2.4.2 TUI probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name the exact installed OpenCode 2.4.2 binary"
  run python3 "$TUI_FIXTURE" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json, sys
evidence = json.loads(sys.argv[1])
assert evidence["version"] == "2.4.2"
standalone = evidence["standalone"]
assert standalone["plugin_loaded"] is True, standalone
assert standalone["prompt_admitted"] is True, standalone
assert standalone["exit"] == 0, standalone
assert standalone["deleted_events"] == 0, standalone
assert standalone["shutdown_events"] >= 1, standalone
assert set(standalone["session_ids"]) & set(standalone["persisted_session_ids"] or []), standalone
background = evidence["background"]
assert background["plugin_loaded"] is True, background
assert background["exit"] == 0, background
assert background["service_alive_after_exit"] is True, background
assert background["deleted_events"] == 0, background
# The TUI client exit emits nothing; stopping the server does.
assert background["shutdown_events"] == 0, background
assert background["events_after_stop"], background
for event in background["events_after_stop"]:
    assert event["durable"] is None, event
assert background["sync_markers_delta_at_stop"] >= 1, background
PY
}

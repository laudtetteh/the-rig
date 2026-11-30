#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE="$REPO_ROOT/tests/fixtures/opencode/external-rig-mutation-contract.py"
}

@test "external Rig mutation fixture is pinned and makes no parity claim" {
  python3 - "$FIXTURE" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text(encoding="utf-8")
assert "EXPECTED_HASH" in source
assert '"protected_path_parity_claim": False' in source
assert "external/rig/memory/PROGRESS.md" in source
assert "external/rig/memory/DECISIONS.md" in source
PY
}

@test "external mutation timeout reaps the probe's background child" {
  run python3 - "$FIXTURE" "$BATS_TEST_TMPDIR" <<'PY'
import importlib.util
import os
from pathlib import Path
import signal
import subprocess
import sys

spec = importlib.util.spec_from_file_location("external_probe", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
root = Path(sys.argv[2])
pidfile = root / "child.pid"
script = root / "timeout.sh"
script.write_text(f'sleep 30 & echo $! > "{pidfile}"; wait\n')
pid = None
try:
    try:
        module.run_isolated_script(script, os.environ.copy(), timeout=0.3)
        raise AssertionError("probe unexpectedly completed")
    except SystemExit as exc:
        assert "owned process group killed" in str(exc)
    pid = int(pidfile.read_text())
    state = subprocess.run(["ps", "-p", str(pid), "-o", "stat="], capture_output=True, text=True)
    assert state.returncode != 0 or state.stdout.strip().startswith("Z"), state.stdout
finally:
    if pid is not None:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
PY
  [ "$status" -eq 0 ]
}

@test "pinned V2 plugin denies exact external Rig writes and two-target shell call" {
  [ "${RIG_OPENCODE_MUTATION_LIVE:-0}" = "1" ] || skip "set RIG_OPENCODE_MUTATION_LIVE=1 for exact V2.4.2 probe"
  [ -x "${OPENCODE_BIN:-}" ] || skip "OPENCODE_BIN must name exact V2.4.2 binary"
  run python3 "$FIXTURE" "$OPENCODE_BIN"
  [ "$status" -eq 0 ]
  python3 - "$output" <<'PY'
import json
import sys
result = json.loads(sys.argv[1])
assert result["version"] == "2.4.2"
assert result["external_rig_dir"] is True
assert result["external_write"] == {
    "tool": "write", "target_visible": True, "deny_prevented_mutation": True,
}
assert result["shell_two_targets"]["raw_command_visible"] is True
assert result["shell_two_targets"]["parsed_targets_available"] is False
assert result["shell_two_targets"]["deny_prevented_mutation"] is True
assert result["protected_path_parity_claim"] is False
PY
}

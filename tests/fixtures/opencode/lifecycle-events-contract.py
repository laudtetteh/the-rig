#!/usr/bin/env python3
"""Probe bounded V2 lifecycle hooks using the existing isolated mock fixture."""

import hashlib
import os
from pathlib import Path
import signal
import subprocess
import sys
from tempfile import TemporaryDirectory


EXPECTED_HASH = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: lifecycle-events-contract.py /path/to/opencode")
    binary = Path(sys.argv[1]).resolve()
    if hashlib.sha256(binary.read_bytes()).hexdigest() != EXPECTED_HASH:
        raise SystemExit("OpenCode binary differs from pinned V2.4.2 fixture")
    base = Path(__file__).with_name("plugin-contract.sh").read_text(encoding="utf-8")
    start = base.index("cat > \"$fixture_project/.opencode/plugins/rig-probe.ts\" <<'PLUGIN'")
    end = base.index("\nPLUGIN", start) + len("\nPLUGIN")
    plugin = '''cat > "$fixture_project/.opencode/plugins/rig-probe.ts" <<'PLUGIN'
import { appendFileSync } from "node:fs"

export default {
  id: "rig-lifecycle-probe",
  async setup(ctx: any) {
    const log = (name: string, event: any) => appendFileSync(process.env.RIG_PLUGIN_LOG!, JSON.stringify({name, event}) + "\\n")
    for (const name of ["prompt", "context", "compaction", "retry"] as const) {
      await ctx.session.hook(name, (event: any) => log(name, event))
    }
    await ctx.permission.hook("evaluate", (event: any) => log("permission.evaluate", event))
    const controller = new AbortController()
    void (async () => {
      for await (const event of ctx.event.subscribe({signal: controller.signal})) {
        if (event.type.startsWith("session.") || event.type.startsWith("permission.")) log("event", event)
      }
    })()
    return () => controller.abort()
  },
}
PLUGIN'''
    base = base[:start] + plugin + base[end:]
    case_start = base.index("inside_write=\"$fixture_project/write-target.txt\"")
    check_start = base.index("python3 - \"$fixture_root\" <<'PY'", case_start)
    base = base[:case_start] + '''run_case lifecycle shell '{"command":"printf RIG_LIFECYCLE_MARKER","workdir":"PROJECT"}' "Run the supplied shell command once."
sleep 0.3
''' .replace("PROJECT", "$fixture_project") + base[check_start:]
    check_start = base.index("python3 - \"$fixture_root\" <<'PY'", case_start)
    base = base[:check_start] + '''python3 - "$fixture_root" <<'PY'
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
rows = [json.loads(line) for line in (root / "plugin-events.jsonl").read_text().splitlines()]
names = [row["name"] for row in rows]
interesting = [{"name": row["name"], "keys": sorted(row["event"].keys()) if isinstance(row["event"], dict) else [],
                "type": row["event"].get("type") if isinstance(row["event"], dict) else None,
                "sessionID": (row["event"].get("sessionID") or row["event"].get("data", {}).get("sessionID")) if isinstance(row["event"], dict) else None,
                "durable": row["event"].get("durable") if isinstance(row["event"], dict) else None,
                "data_keys": sorted(row["event"].get("data", {}).keys()) if isinstance(row["event"], dict) and isinstance(row["event"].get("data", {}), dict) else []}
               for row in rows]
print(json.dumps({"version":"2.4.2", "mode":"standalone-run-local-mock", "hook_names":names,
                  "events":interesting, "run_exit":int((root / "lifecycle.status").read_text()),
                  "provider_requests":int((root / "lifecycle.provider-requests").read_text()),
                  "support_claim":False}, sort_keys=True))
if "prompt" not in names or "context" not in names:
    raise SystemExit("prompt/context hooks were not both observed")
PY
'''
    with TemporaryDirectory(prefix="rig-opencode-lifecycle-events.") as directory:
        script = Path(directory, "probe.sh")
        script.write_text(base, encoding="utf-8")
        env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"),
               "OPENCODE_BIN": str(binary), "EXPECTED_VERSION": "2.4.2"}
        process = subprocess.Popen(["bash", str(script)], env=env, text=True,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   start_new_session=True)
        try:
            stdout, stderr = process.communicate(timeout=180)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.communicate()
            raise SystemExit("pinned lifecycle probe timed out; owned process group killed")
        if process.returncode:
            raise SystemExit(stderr[-1500:] or stdout[-1500:] or "lifecycle probe failed")
        print(stdout.strip())


if __name__ == "__main__":
    main()

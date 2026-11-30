#!/usr/bin/env python3
"""Exercise V2 plugin denial against exact files in an external Rig directory."""

import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
from tempfile import TemporaryDirectory


EXPECTED_HASH = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise SystemExit("plugin fixture changed; review external Rig variant")
    return source.replace(old, new)


def run_isolated_script(script, env, timeout=180):
    """Run the probe and all of its background children in one process group."""
    process = subprocess.Popen(
        ["bash", str(script)], env=env, text=True, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, start_new_session=True,
    )
    try:
        stdout, stderr = process.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.communicate()
        raise SystemExit("external Rig mutation probe timed out; owned process group killed")
    return process.returncode, stdout, stderr


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: external-rig-mutation-contract.py /path/to/opencode")
    binary = Path(sys.argv[1]).resolve()
    if not binary.is_file() or hashlib.sha256(binary.read_bytes()).hexdigest() != EXPECTED_HASH:
        raise SystemExit("OpenCode binary does not match pinned V2.4.2 fixture")

    source = Path(__file__).with_name("plugin-contract.sh").read_text(encoding="utf-8")
    source = replace_once(source,
        'fixture_external="$fixture_root/external"',
        'fixture_external="$fixture_root/external/rig"')
    source = replace_once(source,
        'external_write="$fixture_external/write-target.txt"',
        'mkdir -p "$fixture_external/memory"\nexternal_write="$fixture_external/memory/PROGRESS.md"')
    source = replace_once(source,
        'multi_two="$fixture_external/multi-two.txt"',
        'multi_two="$fixture_external/memory/DECISIONS.md"')
    source = replace_once(source,
        'external=root/"external"',
        'external=root/"external/rig"')
    source = replace_once(source,
        '"write_external":("write","/external/write-target.txt")',
        '"write_external":("write","/external/rig/memory/PROGRESS.md")')
    source = replace_once(source,
        '(external/"write-target.txt").exists()',
        '(external/"memory/PROGRESS.md").exists()')
    source = replace_once(source,
        '(external/"multi-two.txt").exists()',
        '(external/"memory/DECISIONS.md").exists()')
    source = replace_once(source,
        'export RIG_PROBE_API_KEY="fixture-key-not-a-credential"',
        'export RIG_DIR="$fixture_external"\nexport RIG_PROBE_API_KEY="fixture-key-not-a-credential"')
    source = replace_once(source,
        'RIG_PROBE_API_KEY="$RIG_PROBE_API_KEY" RIG_PLUGIN_LOG="$RIG_PLUGIN_LOG" RIG_PLUGIN_DENY=1 \\\n',
        'RIG_DIR="$RIG_DIR" RIG_PROBE_API_KEY="$RIG_PROBE_API_KEY" RIG_PLUGIN_LOG="$RIG_PLUGIN_LOG" RIG_PLUGIN_DENY=1 \\\n')

    with TemporaryDirectory(prefix="rig-opencode-external-mutation.") as root:
        script = Path(root, "probe.sh")
        script.write_text(source, encoding="utf-8")
        env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"),
               "OPENCODE_BIN": str(binary), "EXPECTED_VERSION": "2.4.2",
               "TMPDIR": root}
        returncode, stdout, stderr = run_isolated_script(script, env)
        if returncode:
            raise SystemExit(stderr[-1200:] or f"fixture exited {returncode}")
        evidence = json.loads(stdout)
        cases = evidence["cases"]
        external = cases["write_external"]
        shell = cases["shell_multi_target"]
        if external["result"] != "verified" or not external["mutation_prevented"]:
            raise SystemExit("external Rig write denial was not verified")
        if "/external/rig/memory/PROGRESS.md" not in json.dumps(external["observed_input"]):
            raise SystemExit("external Rig write path was not visible to the hook")
        if shell["result"] != "verified" or not shell["mutation_prevented"]:
            raise SystemExit("multi-target shell denial was not verified")
        observed_command = shell["observed_input"].get("command", "")
        for marker in ("/project/multi-one.txt", "/external/rig/memory/DECISIONS.md"):
            if marker not in observed_command:
                raise SystemExit("multi-target shell path was not visible to the hook")
        print(json.dumps({"version": "2.4.2", "mode": "standalone",
                          "external_rig_dir": True,
                          "external_write": {"tool": external["observed_tool"],
                                             "target_visible": True,
                                             "deny_prevented_mutation": True},
                          "shell_two_targets": {"tool": shell["observed_tool"],
                                                "raw_command_visible": True,
                                                "parsed_targets_available": False,
                                                "deny_prevented_mutation": True},
                          "patch_tool": evidence["cases"]["native_patch_tool"]["result"],
                          "protected_path_parity_claim": False}, separators=(",", ":")))


if __name__ == "__main__":
    main()

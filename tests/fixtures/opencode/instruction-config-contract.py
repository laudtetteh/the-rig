#!/usr/bin/env python3
"""Probe exact V2 CLAUDE.md delivery with isolated mock-provider config."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory


EXPECTED_HASH = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"
MARKERS = (
    "ROOT_DISCOVERY_REQUEST", "NESTED_DISCOVERY_REQUEST",
    "ROOT_CLAUDE_DISCOVERY_MARKER", "NESTED_CLAUDE_DISCOVERY_MARKER",
)


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise SystemExit("discovery fixture changed; review instruction config variant")
    return source.replace(old, new)


def main():
    if len(sys.argv) not in (2, 3) or (len(sys.argv) == 3 and sys.argv[2] != "--fallback"):
        raise SystemExit("usage: instruction-config-contract.py /path/to/opencode [--fallback]")
    fallback = len(sys.argv) == 3
    binary = Path(sys.argv[1]).resolve()
    if hashlib.sha256(binary.read_bytes()).hexdigest() != EXPECTED_HASH:
        raise SystemExit("OpenCode binary does not match pinned V2.4.2 fixture")
    fixture = Path(__file__).with_name("discovery-contract.sh")
    source = fixture.read_text(encoding="utf-8")
    for name, marker in (("", "ROOT"), ("nested/", "NESTED")):
        source = replace_once(
            source,
            f"cat > \"$project/{name}AGENTS.md\" <<'EOF'\n{marker}_AGENTS_DISCOVERY_MARKER\nEOF\n",
            "",
        )
    skills = '  "skills": ["./.opencode/skills", "./.agents/skills", "./.claude/skills"]\n'
    if fallback:
        if '"instructions"' in source:
            raise SystemExit("base discovery fixture unexpectedly configures instructions")
    else:
        source = replace_once(source, skills, '  "instructions": ["CLAUDE.md"],\n' + skills)
    capture_call = 'python3 - "$capture" "$EXPECTED_VERSION" "$version_output"'
    source = replace_once(source, capture_call, 'cp "$capture" "$RIG_CAPTURE_OUT"\n' + capture_call)

    with TemporaryDirectory(prefix="rig-opencode-instruction-config.") as directory:
        script = Path(directory, "probe.sh")
        captured = Path(directory, "captured.jsonl")
        script.write_text(source, encoding="utf-8")
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "OPENCODE_BIN": str(binary),
            "EXPECTED_VERSION": "2.4.2",
            "RIG_CAPTURE_OUT": str(captured),
        }
        result = subprocess.run(
            ["bash", str(script)], env=env, text=True, capture_output=True, timeout=150,
        )
        if result.returncode:
            raise SystemExit(result.stderr[-1200:] or f"fixture exited {result.returncode}")
        records = [json.loads(line) for line in captured.read_text(encoding="utf-8").splitlines() if line.strip()]
        expected = {
            "ROOT_DISCOVERY_REQUEST": (1, 0),
            "NESTED_DISCOVERY_REQUEST": (1, 1),
        }
        outcomes = {}
        for sentinel, counts in expected.items():
            matching = [record for record in records if sentinel in json.dumps(record.get("messages", []))]
            if len(matching) < 2:
                raise SystemExit(f"missing initial/final model requests for {sentinel}")
            final = json.dumps(matching[-1].get("messages", []))
            observed = tuple(final.count(marker) for marker in MARKERS[2:])
            if observed != counts:
                raise SystemExit(f"CLAUDE.md instruction markers drifted for {sentinel}: {observed}")
            outcomes[sentinel] = {"matching_requests": len(matching), "root_claude": observed[0],
                                  "nested_claude": observed[1]}
        print(json.dumps({"version": "2.4.2", "mode": "standalone-run-local-mock",
                          "project_config": "disposable mock-provider config without instructions" if fallback else "disposable opencode.jsonc instructions:[CLAUDE.md]",
                          "instruction_mode": "default_claude_fallback" if fallback else "configured_claude",
                          "no_agents_files": True, "results": outcomes}, separators=(",", ":")))


if __name__ == "__main__":
    main()

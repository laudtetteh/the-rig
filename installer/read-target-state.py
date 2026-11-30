#!/usr/bin/env python3
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as handle: state = json.load(handle)
except (OSError, json.JSONDecodeError): sys.exit(2)
if state.get("schema_version") != 1: sys.exit(3)
agents = state.get("agents")
order = ("claude", "codex", "opencode")
if not isinstance(agents, list) or any(x not in order for x in agents) or len(agents) != len(set(agents)): sys.exit(2)
agents = [agent for agent in order if agent in agents]
if agents == []: print("none")
elif agents == ["claude"]: print("claude")
elif agents == ["codex"]: print("codex")
elif agents == ["opencode"]: print("opencode")
elif agents == ["claude", "codex"]: print("both")
elif agents == list(order): print("all")
else: print(",".join(agents))

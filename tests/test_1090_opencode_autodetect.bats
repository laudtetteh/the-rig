#!/usr/bin/env bats
# Issue #1090: an installed OpenCode project layer must stay selected on
# upgrade. The recorded install-targets.json selection can omit opencode while
# the generated .opencode/ tree is still on disk; without the upgrade-time
# auto-detect the tree freezes at whatever release last selected it.

load timeout

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  # The hosted CI image has no OpenCode CLI; preflight treats a selected
  # provider's binary as required. Pin a known version so these tests never
  # depend on the host's OpenCode installation.
  TEST_BIN="$TEST_ROOT/bin"
  mkdir -p "$TEST_BIN"
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.2\\n"\n' > "$TEST_BIN/opencode"
  chmod +x "$TEST_BIN/opencode"
}

teardown() { rm -rf "$TEST_ROOT"; }

# Overwrite the recorded project selection without touching anything else.
seed_project_selection() {
  python3 - "$TEST_PROJECT/.rig/install-targets.json" "$@" <<'PYEOF'
import json, sys

path, agents = sys.argv[1], sys.argv[2:]
with open(path) as handle:
    state = json.load(handle)
state["agents"] = agents
with open(path, "w") as handle:
    json.dump(state, handle, separators=(",", ":"))
    handle.write("\n")
PYEOF
}

project_agents() {
  python3 - "$TEST_PROJECT/.rig/install-targets.json" <<'PYEOF'
import json, sys

with open(sys.argv[1]) as handle:
    print(",".join(json.load(handle)["agents"]))
PYEOF
}

@test "upgrade keeps an installed OpenCode layer selected when the selector is omitted" {
  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --project-agent all \
    --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.opencode/commands/rig-lanes.md" ]

  # Simulate a release that added rig-lanes after the recorded selection (and
  # the local OpenCode tree) was last regenerated.
  rm -f "$TEST_PROJECT/.opencode/commands/rig-lanes.md"
  rm -rf "$TEST_PROJECT/.opencode/skills/rig-lanes"
  seed_project_selection claude codex
  [ "$(project_agents)" = "claude,codex" ]

  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --strategy upgrade --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.opencode/commands/rig-lanes.md" ]
  [ -f "$TEST_PROJECT/.opencode/skills/rig-lanes/SKILL.md" ]
  [ "$(project_agents)" = "claude,codex,opencode" ]
  # The recovery is named, not silent.
  [[ "$output" == *"Recovered installed provider layer: opencode"* ]] || return 1
}

@test "legacy manifest without provider provenance still detects the generated OpenCode tree" {
  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --project-agent all \
    --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]

  # Pre-provenance manifests carried no provider field; the generated
  # .opencode/commands tree is then the only evidence of the installed layer.
  python3 - "$TEST_PROJECT/.rig/memory/.rig-manifest.json" <<'PYEOF'
import json, sys

path = sys.argv[1]
with open(path) as handle:
    data = json.load(handle)
for entry in data.get("entries", {}).values():
    if isinstance(entry, dict):
        entry.pop("provider", None)
with open(path, "w") as handle:
    json.dump(data, handle, indent=2, sort_keys=True)
    handle.write("\n")
PYEOF
  seed_project_selection claude codex

  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --strategy upgrade --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ "$(project_agents)" = "claude,codex,opencode" ]
  [[ "$output" == *"Recovered installed provider layer: opencode"* ]] || return 1
}

@test "explicit selector wins and the unrefreshed OpenCode layer is named" {
  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --project-agent all \
    --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]

  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --strategy upgrade --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ "$(project_agents)" = "claude" ]
  [[ "$output" != *"Recovered installed provider layer"* ]] || return 1
  [[ "$output" == *"OpenCode project layer is installed but not selected"* ]] || return 1
  [[ "$output" == *"Degraded/skipped capabilities: "*"OpenCode project layer installed but not selected"* ]] || return 1
}

@test "a project without OpenCode artifacts is unaffected by the auto-detect" {
  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]

  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --strategy upgrade --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ "$(project_agents)" = "claude" ]
  [ ! -e "$TEST_PROJECT/.opencode" ]
  [[ "$output" != *"Recovered installed provider layer"* ]] || return 1
  [[ "$output" != *"OpenCode project layer is installed but not selected"* ]] || return 1
}

@test "a merge install never retrofits OpenCode from artifacts alone" {
  # Auto-detect is an upgrade-only repair. A non-upgrade run must honor the
  # selection it was given, even when .opencode/ already exists.
  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --project-agent all \
    --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]

  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  [ "$(project_agents)" = "claude" ]
  [[ "$output" != *"Recovered installed provider layer"* ]] || return 1
}

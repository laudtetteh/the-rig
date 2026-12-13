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

  # Remove the whole generated tree so only the manifest's recorded provider
  # can prove the layer is installed (this isolates the manifest path from the
  # legacy on-disk fallback).
  rm -rf "$TEST_PROJECT/.opencode"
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

  # Deselection is intentionally per-run: a later flagless upgrade restores an
  # installed OpenCode layer rather than leaving it frozen. The previous
  # explicit selector remains in effect, so only opencode is added back.
  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --strategy upgrade --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ "$(project_agents)" = "claude,opencode" ]
  [[ "$output" == *"Recovered installed provider layer: opencode"* ]] || return 1
}

@test "a modern manifest recording claude is authoritative over a foreign rig-shaped file" {
  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]

  # A user-authored file that merely looks like a generated command must not
  # re-add opencode: the manifest records provider provenance and says claude.
  mkdir -p "$TEST_PROJECT/.opencode/commands"
  printf 'user authored\n' > "$TEST_PROJECT/.opencode/commands/rig-deploy.md"

  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --strategy upgrade --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ "$(project_agents)" = "claude" ]
  [[ "$output" != *"Recovered installed provider layer"* ]] || return 1
  [[ "$output" != *"OpenCode project layer is installed but not selected"* ]] || return 1
}

@test "a symlinked .opencode/commands directory is not evidence of an installed layer" {
  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]

  # Legacy manifest: no provider provenance, so only on-disk evidence could
  # apply. A symlinked commands directory must still not count as generated.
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
  foreign="$TEST_ROOT/foreign-commands"
  mkdir -p "$foreign"
  printf 'user authored\n' > "$foreign/rig-deploy.md"
  mkdir -p "$TEST_PROJECT/.opencode"
  ln -s "$foreign" "$TEST_PROJECT/.opencode/commands"

  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --strategy upgrade --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ "$(project_agents)" = "claude" ]
  [[ "$output" != *"Recovered installed provider layer"* ]] || return 1
}

@test "a symlinked .opencode parent directory is not evidence of an installed layer" {
  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --project-agent claude \
    --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]

  # Legacy manifest: no provider provenance, so only on-disk evidence could
  # apply. `.opencode` itself points at a foreign tree, which makes the
  # `commands` probe a real directory reached through a symlinked parent.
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
  foreign="$TEST_ROOT/foreign-opencode"
  mkdir -p "$foreign/commands"
  printf 'user authored\n' > "$foreign/commands/rig-deploy.md"
  ln -s "$foreign" "$TEST_PROJECT/.opencode"

  run env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --strategy upgrade --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ "$(project_agents)" = "claude" ]
  [[ "$output" != *"Recovered installed provider layer"* ]] || return 1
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

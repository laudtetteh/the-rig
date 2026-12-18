#!/usr/bin/env bats

load timeout

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INSTALLER="$REPO_ROOT/install.sh"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
}

teardown() { rm -rf "$TEST_ROOT"; }

@test "switching global agents warns about the previous provider's orphaned layer" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent codex --strategy merge
  [ "$status" -eq 0 ]
  [ -f "$TEST_HOME/.agents/.rig-global-manifest" ]

  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent claude --strategy merge
  [ "$status" -eq 0 ]
  # Switching preserves the previous provider's files (documented policy), so
  # it must say they are now orphaned rather than silently freezing them.
  [ -f "$TEST_HOME/.agents/.rig-global-manifest" ]
  [[ "$output" == *"'codex'"* ]] || return 1
  [[ "$output" == *"remains installed"* ]] || return 1
  [[ "$output" == *"$TEST_HOME/.agents"* ]] || return 1
  [[ "$output" == *"--global-agent both"* ]] || return 1
  [[ "$output" == *"remove the orphaned files"* ]] || return 1
}

@test "re-selecting the previous global agent updates it instead of freezing it" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent codex --strategy merge
  [ "$status" -eq 0 ]
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent claude --strategy merge
  [ "$status" -eq 0 ]
  rm -f "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md"

  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent codex --strategy upgrade
  [ "$status" -eq 0 ]
  [ -f "$TEST_HOME/.agents/skills/rig-review-basics/SKILL.md" ]
  # The re-selected provider is managed again: Codex is never the orphan here
  # (the untouched Claude layer legitimately is, and stays warned about).
  [[ "$output" != *"'codex' remains installed"* ]] || return 1
}

@test "a no-selector global upgrade keeps targeting the recorded agent without warning" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent codex --strategy merge
  [ "$status" -eq 0 ]

  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --strategy upgrade < /dev/null
  [ "$status" -eq 0 ]
  [ -f "$TEST_HOME/.agents/.rig-global-manifest" ]
  [ ! -e "$TEST_HOME/.claude/.rig-global-manifest" ]
  [[ "$output" != *"remains installed"* ]] || return 1
}

@test "doctor reports the orphaned global layer after a provider switch" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent codex --strategy merge
  [ "$status" -eq 0 ]
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent claude --strategy merge
  [ "$status" -eq 0 ]
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]

  run env HOME="$TEST_HOME" bash -c 'cd "$1" && bin/rig doctor --json' _ "$TEST_PROJECT"
  # Other checks in a minimal fixture HOME may fail for unrelated reasons; the
  # assertion here is the orphaned-layer entry itself.
  printf '%s' "$output" | jq -e '.checks[] | select(.name == "global_layer_selection")
    | .state == "advisory" and (.detail | contains("codex")) and (.detail | contains(".agents"))' >/dev/null
}

@test "global-agent none warns about the preserved layer and doctor reports it (#873)" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent codex --strategy merge
  [ "$status" -eq 0 ]
  [ -f "$TEST_HOME/.agents/.rig-global-manifest" ]

  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent none --strategy upgrade
  [ "$status" -eq 0 ]
  # The layer is preserved, not deleted, and the run says so with both remedies.
  [ -f "$TEST_HOME/.agents/.rig-global-manifest" ]
  [[ "$output" == *"'codex' remains installed"* ]] || return 1
  [[ "$output" == *"$TEST_HOME/.agents"* ]] || return 1
  [[ "$output" == *"--global-agent both"* ]] || return 1
  [[ "$output" == *"remove the orphaned files"* ]] || return 1
  /usr/bin/grep -q '"agents":\[\]' "$TEST_HOME/.rig/install-targets.json"

  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  run env HOME="$TEST_HOME" bash -c 'cd "$1" && bin/rig doctor --json' _ "$TEST_PROJECT"
  printf '%s' "$output" | jq -e '.checks[] | select(.name == "global_layer_selection")
    | .state == "advisory" and (.detail | contains("codex")) and (.detail | contains(".agents"))' >/dev/null
  run env HOME="$TEST_HOME" bash -c 'cd "$1" && bin/rig doctor' _ "$TEST_PROJECT"
  [[ "$output" == *"global_layer_selection"* ]] || return 1
  [[ "$output" == *"no longer in the recorded selection"* ]] || return 1
}

@test "global-agent none with nothing installed stays quiet and reports no stale layer (#873)" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent none --strategy merge
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_HOME/.claude" ]
  [ ! -e "$TEST_HOME/.agents" ]
  [[ "$output" != *"remains installed"* ]] || return 1
  /usr/bin/grep -q '"agents":\[\]' "$TEST_HOME/.rig/install-targets.json"

  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  run env HOME="$TEST_HOME" bash -c 'cd "$1" && bin/rig doctor --json' _ "$TEST_PROJECT"
  printf '%s' "$output" | jq -e '.checks[] | select(.name == "global_layer_selection")
    | .state == "pass" and (.detail | contains("match the recorded selection"))' >/dev/null
}

@test "legacy no-selector project install remains Claude" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --strategy merge --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.claude/settings.json" ]
  /usr/bin/grep -q '"agents":\["claude"\]' "$TEST_PROJECT/.rig/install-targets.json"
}

@test "OpenCode is recognized as a project-only provider with lifecycle limits in preflight" {
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.2\\n"\n' > "$fake_bin/opencode"
  chmod +x "$fake_bin/opencode"
  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --project-agent opencode --target "$TEST_PROJECT" --preflight --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.layers.project.agents == ["opencode"] and .capabilities.opencode.project_delivery == "supported-project-tier" and .capabilities.opencode.project_instruction_loading == "verified-cli-mode" and (.capabilities.opencode.project_instruction_loading_scope | contains("TUI instruction loading and global precedence remain unverified")) and .capabilities.opencode.global_delivery == "unsupported" and .capabilities.opencode.lifecycle == "observation-only" and (.degraded_features | index("opencode-lifecycle-consumption")) and any(.dependencies[]; .id == "opencode" and .scope == "project" and .status == "ok" and .version == "2.4.2" and (.required_for | index("opencode-project-delivery")))' >/dev/null
  [ ! -e "$TEST_PROJECT/.rig" ]
}

@test "OpenCode preflight warns without writes when AGENTS may hide the Rig brain" {
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.2\\n"\n' > "$fake_bin/opencode"
  printf '#!/usr/bin/env bash\nprintf "codex 1.0.0\\n"\n' > "$fake_bin/codex"
  chmod +x "$fake_bin/opencode" "$fake_bin/codex"
  printf 'user instructions\n' > "$TEST_PROJECT/AGENTS.md"
  for selection in opencode codex,opencode; do
    run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" \
      --project-only --project-agent "$selection" --target "$TEST_PROJECT" --preflight --json
    [ "$status" -eq 0 ]
    printf '%s' "$output" | jq -e 'any(.warnings[]; .code == "opencode-agents-precedence") and
      (.degraded_features | index("opencode-project-brain-may-be-hidden")) and
      (.next_steps[0] | contains("Inspect project AGENTS.md"))' >/dev/null
    [ "$(cat "$TEST_PROJECT/AGENTS.md")" = 'user instructions' ]
    [ ! -e "$TEST_PROJECT/.rig" ]
  done
  rm "$TEST_PROJECT/AGENTS.md"
  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" \
    --project-only --project-agent opencode --target "$TEST_PROJECT" --preflight --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e 'all(.warnings[]; .code != "opencode-agents-precedence")' >/dev/null
}

@test "OpenCode preflight accepts exact tested releases and labels both tested minor gaps untested" {
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  for version in 2.4.2 2.4.5 2.4.6 2.5.0; do
    printf '#!/usr/bin/env bash\nprintf "opencode v%s\\n"\n' "$version" > "$fake_bin/opencode"
    chmod +x "$fake_bin/opencode"
    run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --project-agent opencode --target "$TEST_PROJECT" --preflight --json
    [ "$status" -eq 0 ]
    printf '%s' "$output" | jq -e --arg version "$version" 'any(.dependencies[]; .id == "opencode" and .status == "ok" and .version == $version) and all(.warnings[]; .code != "untested-opencode-runtime")' >/dev/null
  done
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.3\\n"\n' > "$fake_bin/opencode"
  chmod +x "$fake_bin/opencode"
  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --project-agent opencode --target "$TEST_PROJECT" --preflight --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e 'any(.dependencies[]; .id == "opencode" and .status == "untested" and .version == "2.4.3") and
    any(.warnings[]; .code == "untested-opencode-runtime") and
    (.degraded_features | index("opencode-untested-runtime")) and
    all(.errors[]; .code != "missing-opencode")' >/dev/null
  printf '#!/usr/bin/env bash\nprintf "opencode v2.5.1\\n"\n' > "$fake_bin/opencode"
  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --project-agent opencode --target "$TEST_PROJECT" --preflight --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e 'any(.dependencies[]; .id == "opencode" and .status == "untested" and .version == "2.5.1") and
    any(.warnings[]; .code == "untested-opencode-runtime") and
    (.degraded_features | index("opencode-untested-runtime"))' >/dev/null
}

@test "OpenCode preflight rejects versions outside the tested releases" {
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nprintf "opencode v2.6.0\\n"\n' > "$fake_bin/opencode"
  chmod +x "$fake_bin/opencode"
  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --project-agent opencode --target "$TEST_PROJECT" --preflight --json
  [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -e 'any(.errors[]; .code == "unsupported-version-opencode") and any(.dependencies[]; .id == "opencode" and .status == "unsupported")' >/dev/null
  [ ! -e "$TEST_PROJECT/.rig" ]
}

@test "OpenCode preflight distinguishes a missing CLI from an unsupported installed version" {
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.2\\n"\n' > "$fake_bin/opencode"
  chmod +x "$fake_bin/opencode"
  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" _RIG_TEST_MISSING_COMMANDS=opencode bash "$INSTALLER" --project-only --project-agent opencode --target "$TEST_PROJECT" --preflight --json
  [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -e 'any(.errors[]; .code == "missing-opencode") and any(.dependencies[]; .id == "opencode" and .status == "missing")' >/dev/null
}

@test "global OpenCode selection is rejected before writes" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent opencode --strategy merge
  [ "$status" -eq 2 ]
  [[ "$output" == *"OpenCode global support is unavailable"* ]] || return 1
  [ ! -e "$TEST_HOME/.claude" ]
}

@test "legacy both and all keep canonical target-state provider ordering" {
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  for provider in claude codex; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_bin/$provider"
    chmod +x "$fake_bin/$provider"
  done
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.2\\n"\n' > "$fake_bin/opencode"
  chmod +x "$fake_bin/opencode"
  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --project-agent codex,claude --target "$TEST_PROJECT" --preflight --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.layers.project.agents == ["claude","codex"]' >/dev/null
  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --project-agent all --target "$TEST_PROJECT" --preflight --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.layers.project.agents == ["claude","codex","opencode"]' >/dev/null
  printf '{"schema_version":1,"agents":["claude","codex"]}\n' > "$TEST_ROOT/both.json"
  printf '{"schema_version":1,"agents":["claude","codex","opencode"]}\n' > "$TEST_ROOT/all.json"
  [ "$(python3 "$REPO_ROOT/installer/read-target-state.py" "$TEST_ROOT/both.json")" = both ]
  [ "$(python3 "$REPO_ROOT/installer/read-target-state.py" "$TEST_ROOT/all.json")" = all ]
  cat > "$TEST_ROOT/provenance.json" <<'JSON'
{"schema_version":1,"entries":{"opencode.md":{"sha256":"a","provider":"opencode"},"claude-opencode.md":{"sha256":"a","provider":"claude,opencode"},"codex-opencode.md":{"sha256":"a","provider":"codex,opencode"},"all.md":{"sha256":"a","provider":"all"}}}
JSON
  run python3 "$REPO_ROOT/installer/validate-manifest-provenance.py" "$TEST_ROOT/provenance.json"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"ok":true'* && "$output" == *'"malformed":[]'* ]] || return 1
}

@test "upgrade preflight restores the persisted provider when no selector is supplied" {
  mkdir -p "$TEST_PROJECT/.rig"
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$TEST_PROJECT/.rig/install-targets.json"
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_bin/codex"
  chmod +x "$fake_bin/codex"
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.2\\n"\n' > "$fake_bin/opencode"
  chmod +x "$fake_bin/opencode"
  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --tracking repo --strategy upgrade --preflight --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.layers.project.agents == ["codex"]' >/dev/null

  printf '{"schema_version":1,"agents":["opencode"]}\n' > "$TEST_PROJECT/.rig/install-targets.json"
  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --tracking repo --strategy upgrade --preflight --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.layers.project.agents == ["opencode"] and any(.dependencies[]; .id == "opencode" and .version == "2.4.2")' >/dev/null
}

@test "install help names OpenCode project-only and lifecycle limits" {
  run bash "$INSTALLER" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"opencode"* && "$output" == *"lifecycle support are unavailable"* ]] || return 1
}

@test "interactive project menu exposes both mixed OpenCode provider targets" {
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.2\\n"\n' > "$fake_bin/opencode"
  chmod +x "$fake_bin/opencode"
  # The installer only shows the agent menu for an interactive run (issue #880:
  # any of --strategy/--target/--project-only/--global-only suppresses it), so
  # the driver starts with no flags, answers the notification prompt, picks
  # "New project", accepts the defaults for target/name/base branch, selects
  # repo tracking, and then drives the agent menu. Every read on the pty is
  # bounded (select + deadline), and the whole driver runs under the portable
  # alarm guard: a regression fails fast instead of parking the test for hours
  # (issue #820).
  run rig_timeout 90 python3 - "$INSTALLER" "$TEST_HOME" "$TEST_PROJECT" "$fake_bin" <<'PY'
import os, pty, select, subprocess, sys, time
installer, home, project, fake_bin = sys.argv[1:]

def drain(fd, budget):
    """Read whatever is buffered, bounded by a wall-clock budget."""
    data = bytearray()
    end = time.monotonic() + budget
    while True:
        remaining = end - time.monotonic()
        if remaining <= 0:
            break
        ready, _, _ = select.select([fd], [], [], min(0.1, remaining))
        if not ready:
            continue
        try:
            chunk = os.read(fd, 65536)
        except OSError:
            break
        if not chunk:
            break
        data.extend(chunk)
    return bytes(data)

# notification=n, intent=2 (New project) with no --strategy/--target, then the
# agent menu choice and the target-matrix confirmation. (The target/name/base
# prompts live in the project layer, after the menu, and are not reached before
# the forced preflight stop.)
prefix = b"n\n2\n"
for choice, missing, expected in ((b"5", "claude", "project=claude,opencode"),
                                 (b"6", "codex", "project=codex,opencode")):
    master, slave = pty.openpty()
    env = dict(os.environ, HOME=home, _RIG_DRIFT_DIR=project,
               PATH=f"{fake_bin}:/usr/bin:/bin:/usr/sbin:/sbin",
               _RIG_TEST_MISSING_COMMANDS=missing)
    process = subprocess.Popen(["bash", installer],
                               stdin=slave, stdout=slave, stderr=slave, env=env,
                               cwd=project, close_fds=True)
    os.close(slave)
    os.write(master, prefix + choice + b"\ny\n")
    output = bytearray()
    deadline = time.monotonic() + 30
    while process.poll() is None and time.monotonic() < deadline:
        output.extend(drain(master, 0.2))
    if process.poll() is None:
        process.kill()
        process.wait()
        os.close(master)
        raise SystemExit("interactive installer timed out")
    process.wait()
    output.extend(drain(master, 2.0))
    os.close(master)
    text = output.decode(errors="replace")
    if process.returncode != 1 or expected not in text:
        raise SystemExit(f"choice {choice!r} did not select {expected}: exit={process.returncode}; output={text}")
    if "5) Claude + OpenCode  6) Codex + OpenCode" not in text:
        raise SystemExit("interactive menu did not display both mixed-provider options")
PY
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.rig" ]
}

@test "interactive project menu falls through to the documented default on EOF" {
  # Issue #840 made an EOF on the agent menu take its documented default
  # (Claude) instead of exiting or looping. Issue #880 made the menu reachable
  # only for an interactive (no explicit selector) run, so the driver starts
  # with no flags, queues ^D for every prompt, and makes a required
  # prerequisite missing so the run stops after the menu instead of writing a
  # whole fixture tree.
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nprintf "opencode v2.4.2\\n"\n' > "$fake_bin/opencode"
  chmod +x "$fake_bin/opencode"
  run rig_timeout 60 python3 - "$INSTALLER" "$TEST_HOME" "$TEST_PROJECT" "$fake_bin" <<'PY'
import os, pty, select, subprocess, sys, time
installer, home, project, fake_bin = sys.argv[1:]
master, slave = pty.openpty()
env = dict(os.environ, HOME=home, _RIG_DRIFT_DIR=project,
           PATH=f"{fake_bin}:/usr/bin:/bin:/usr/sbin:/sbin",
           _RIG_TEST_MISSING_COMMANDS="claude")
process = subprocess.Popen(["bash", installer],
                           stdin=slave, stdout=slave, stderr=slave, env=env,
                           cwd=project, close_fds=True)
os.close(slave)
os.write(master, b"\x04" * 40)
output = bytearray()
deadline = time.monotonic() + 30
while process.poll() is None and time.monotonic() < deadline:
    ready, _, _ = select.select([master], [], [], 0.2)
    if ready:
        try:
            chunk = os.read(master, 65536)
        except OSError:
            break
        if chunk:
            output.extend(chunk)
if process.poll() is None:
    process.kill()
    process.wait()
    os.close(master)
    raise SystemExit("interactive installer did not fall through on EOF")
process.wait()
os.close(master)
text = output.decode(errors="replace")
if process.returncode != 1:
    raise SystemExit(f"EOF menu run exited {process.returncode}, expected the preflight failure: {text}")
if "project=claude" not in text:
    raise SystemExit(f"EOF did not take the documented Claude default: {text}")
PY
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.rig" ]
}

@test "codex-only project omits Claude integration and keeps shared Rig core" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent codex --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.claude/settings.json" ]
  [ -f "$TEST_PROJECT/CLAUDE.md" ]
  [ -f "$TEST_PROJECT/.codex/config.toml" ]
  python3 -c 'import ast,pathlib,re,sys; t=pathlib.Path(sys.argv[1]).read_text(); assert ast.literal_eval(re.search(r"project_doc_fallback_filenames\s*=\s*(\[[^]]*\])", t).group(1)) == ["CLAUDE.md"]' "$TEST_PROJECT/.codex/config.toml"
  [ -x "$TEST_PROJECT/bin/rig" ]
  /usr/bin/grep -q '"agents":\["codex"\]' "$TEST_PROJECT/.rig/install-targets.json"
}

@test "project-only none is an exact no-write success" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent none --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  [ -z "$(git -C "$TEST_PROJECT" status --porcelain)" ]
  [ ! -e "$TEST_PROJECT/.rig" ]
}

@test "global-only and both-layer none record the deselection without destination writes" {
  # #873: 'none' is recorded so the preserved layer is visible to doctor; the
  # files on disk are never deleted and no destination tree is created.
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-only --global-agent none --strategy merge
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_HOME/.claude" ]; [ ! -e "$TEST_HOME/.agents" ]
  /usr/bin/grep -q '"agents":\[\]' "$TEST_HOME/.rig/install-targets.json"

  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-agent none --project-agent none --target "$TEST_PROJECT" --strategy merge
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_HOME/.claude" ]; [ ! -e "$TEST_HOME/.agents" ]; [ ! -e "$TEST_PROJECT/.rig" ]
  /usr/bin/grep -q '"agents":\[\]' "$TEST_HOME/.rig/install-targets.json"
}

@test "normal install runs required preflight before writes" {
  run env HOME="$TEST_HOME" _RIG_TEST_MISSING_COMMANDS=claude bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --strategy merge
  [ "$status" -eq 1 ]
  [ ! -e "$TEST_PROJECT/.rig" ]; [ ! -e "$TEST_PROJECT/.claude" ]
  [[ "$output" == *"Required preflight checks failed before writes"* ]] || return 1
}

@test "preflight json without strategy is exactly one JSON document with public operation" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent none --target "$TEST_PROJECT" --preflight --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -s 'length')" -eq 1 ]
  [ "$(printf '%s' "$output" | jq -r '.operation')" = install ]
}

@test "preflight json reports the same project destination when stdout is redirected" {
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_bin/claude"
  chmod +x "$fake_bin/claude"
  redirected="$TEST_ROOT/preflight.json"

  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --tracking stealth --strategy agent-upgrade --preflight --json
  [ "$status" -eq 0 ]
  direct_status="$(printf '%s' "$output" | jq -r '.dependencies[] | select(.id == "project-destination") | .status')"

  run bash -c 'env HOME="$1" PATH="$2" bash "$3" --project-only --project-agent claude --target "$4" --tracking stealth --strategy agent-upgrade --preflight --json > "$5"' _ "$TEST_HOME" "$fake_bin:$PATH" "$INSTALLER" "$TEST_PROJECT" "$redirected"
  [ "$status" -eq 0 ]
  redirected_status="$(jq -r '.dependencies[] | select(.id == "project-destination") | .status' "$redirected")"

  [ "$direct_status" = ok ]
  [ "$redirected_status" = "$direct_status" ]
}

@test "preflight json annotates unwritable existing project destination without changing v1 status" {
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_bin/claude"
  chmod +x "$fake_bin/claude"
  chmod a-w "$TEST_PROJECT"

  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --tracking stealth --strategy agent-upgrade --preflight --json
  chmod u+w "$TEST_PROJECT"
  [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -e 'any(.dependencies[]; .id == "project-destination" and .status == "missing" and .detail == "unwritable")' >/dev/null
  printf '%s' "$output" | jq -e 'any(.errors[]; .code == "missing-project-destination")' >/dev/null
  printf '%s' "$output" | jq -e 'any(.warnings[]; .code == "unwritable-project-destination")' >/dev/null
}

@test "public operation maps upgrade and overwrite to upgrade and repair" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent none --target "$TEST_PROJECT" --strategy upgrade --preflight --json
  [ "$(printf '%s' "$output" | jq -r '.operation')" = upgrade ]
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent none --target "$TEST_PROJECT" --strategy overwrite --preflight --json
  [ "$(printf '%s' "$output" | jq -r '.operation')" = repair ]
}

@test "missing selector values exit 2 without writes" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent
  [ "$status" -eq 2 ]; [ ! -e "$TEST_PROJECT/.rig" ]
  run env HOME="$TEST_HOME" bash "$INSTALLER" --global-agent --project-agent none
  [ "$status" -eq 2 ]; [ ! -e "$TEST_HOME/.rig" ]
}

@test "preflight never invokes drift fetch" {
  fake_bin="$TEST_ROOT/bin"; mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nif [[ "$1" == "-C" && "$3" == "fetch" ]]; then echo fetch >> "$FETCH_LOG"; fi\nexec /usr/bin/git "$@"\n' > "$fake_bin/git"
  chmod +x "$fake_bin/git"
  run env HOME="$TEST_HOME" FETCH_LOG="$TEST_ROOT/fetch.log" PATH="$fake_bin:$PATH" bash "$INSTALLER" --project-only --project-agent none --target "$TEST_PROJECT" --preflight --json
  [ "$status" -eq 0 ]; [ ! -e "$TEST_ROOT/fetch.log" ]
}

@test "preflight reports applicable npx and sha256 dependencies" {
  printf '{}\n' > "$TEST_PROJECT/package.json"
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --preflight --json
  printf '%s' "$output" | jq -e 'any(.dependencies[]; .id=="sha256" and .classification=="optional")' >/dev/null
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --preflight --json
  printf '%s' "$output" | jq -e 'any(.dependencies[]; .id=="npx" and .classification=="project")' >/dev/null
}

@test "upgrade preserves persisted project target when selector is omitted" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent codex --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --strategy upgrade --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  /usr/bin/grep -q '"agents":\["codex"\]' "$TEST_PROJECT/.rig/install-targets.json"
  [ ! -e "$TEST_PROJECT/.claude/settings.json" ]
}

@test "Codex runtime retrofits an existing Claude-only project when selector is omitted" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.codex" ]

  run env HOME="$TEST_HOME" CODEX_THREAD_ID=codex-runtime bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --strategy merge --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.codex/hooks.json" ]
  [ -x "$TEST_PROJECT/.codex/hooks/rig-adapter.sh" ]
  [ -f "$TEST_PROJECT/.codex/config.toml" ]
  [ -f "$TEST_PROJECT/.agents/skills/rig-session-end/SKILL.md" ]
  /usr/bin/grep -q '"agents":\["claude","codex"\]' "$TEST_PROJECT/.rig/install-targets.json"
}

@test "explicit Claude selector is not overridden by a Codex runtime" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  run env HOME="$TEST_HOME" CODEX_THREAD_ID=codex-runtime bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.codex" ]
  /usr/bin/grep -q '"agents":\["claude"\]' "$TEST_PROJECT/.rig/install-targets.json"
}

@test "unrelated bin/rig does not make a fresh project auto-select Codex under a Codex runtime" {
  mkdir -p "$TEST_PROJECT/bin"
  printf '#!/usr/bin/env bash\nprintf project-tool\n' > "$TEST_PROJECT/bin/rig"

  run env HOME="$TEST_HOME" CODEX_THREAD_ID=codex-runtime bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --strategy merge --tracking repo < /dev/null
  [ "$status" -eq 0 ]
  /usr/bin/grep -q '"agents":\["claude"\]' "$TEST_PROJECT/.rig/install-targets.json"
  [ ! -e "$TEST_PROJECT/.codex" ]
}

@test "invalid selector exits 2 without writes" {
  local selector
  for selector in other 'claude,' ',claude' 'claude,,codex'; do
    run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent "$selector" --target "$TEST_PROJECT" --strategy merge
    [ "$status" -eq 2 ]
    [ ! -e "$TEST_PROJECT/.rig" ]
  done
}

@test "selector for disabled layer is rejected" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --global-agent claude --target "$TEST_PROJECT" --strategy merge
  [ "$status" -eq 2 ]
}

@test "JSON preflight is read-only and schema-versioned" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent none --target "$TEST_PROJECT" --strategy merge --preflight --json
  [ "$status" -eq 0 ]
  [[ "$output" == *'"schema_version":1'* ]] || return 1
  [[ "$output" == *'"ok":true'* ]] || return 1
  [ ! -e "$TEST_PROJECT/.rig" ]
}

@test "json without preflight is usage error" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --json < /dev/null
  [ "$status" -eq 2 ]
}

@test "upgrade preflight resolves persisted target and reports destinations and dependencies" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent codex --target "$TEST_PROJECT" --strategy merge --tracking repo
  [ "$status" -eq 0 ]
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --strategy upgrade --preflight --json
  [ "$status" -eq 0 ] || [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -e --arg dest "$TEST_PROJECT" '.layers.project.agents == ["codex"] and .layers.project.destination == $dest and any(.dependencies[]; .id == "codex" and .classification == "required")' >/dev/null
}

@test "upgrade preflight discovers default stealth metadata without a pointer" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent codex --target "$TEST_PROJECT" --strategy merge
  [ "$status" -eq 0 ]
  [ -f "$TEST_HOME/.rig/projects/project/install-targets.json" ]
  rm -f "$TEST_PROJECT/.rigpath"
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --strategy upgrade --preflight --json
  printf '%s' "$output" | jq -e '.layers.project.agents == ["codex"]' >/dev/null
}

@test "upgrade preflight discovers explicit external rig-dir metadata" {
  external="$TEST_ROOT/external-rig"
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent codex --target "$TEST_PROJECT" --tracking external --rig-dir "$external" --strategy merge
  [ "$status" -eq 0 ]; [ -f "$external/install-targets.json" ]
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --tracking external --rig-dir "$external" --strategy upgrade --preflight --json
  printf '%s' "$output" | jq -e '.layers.project.agents == ["codex"]' >/dev/null
}

@test "upgrade preflight fails closed on conflicting discovered metadata" {
  mkdir -p "$TEST_PROJECT/.rig" "$TEST_HOME/.rig/projects/project"
  printf '{"schema_version":1,"agents":["claude"]}\n' > "$TEST_PROJECT/.rig/install-targets.json"
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$TEST_HOME/.rig/projects/project/install-targets.json"
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --strategy upgrade --preflight --json
  [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -e 'any(.errors[]; .code=="target-metadata-invalid" and (.message | contains("conflicting")))' >/dev/null
}

@test "conclusive repo tracking ignores stale conflicting stealth metadata" {
  mkdir -p "$TEST_PROJECT/.rig" "$TEST_HOME/.rig/projects/project"
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$TEST_PROJECT/.rig/install-targets.json"
  printf '{"schema_version":1,"agents":["claude"]}\n' > "$TEST_HOME/.rig/projects/project/install-targets.json"
  git -C "$TEST_PROJECT" add .rig/install-targets.json
  git -C "$TEST_PROJECT" commit -qm 'test: track rig state'
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --strategy upgrade --preflight --json
  printf '%s' "$output" | jq -e '.layers.project.agents == ["codex"] and .ok == true' >/dev/null
}

@test "conclusive local tracking ignores stale conflicting stealth metadata" {
  mkdir -p "$TEST_PROJECT/.rig" "$TEST_HOME/.rig/projects/project"
  printf '{"schema_version":1,"agents":["codex"]}\n' > "$TEST_PROJECT/.rig/install-targets.json"
  printf '{"schema_version":1,"agents":["claude"]}\n' > "$TEST_HOME/.rig/projects/project/install-targets.json"
  printf '.rig/\n' >> "$TEST_PROJECT/.git/info/exclude"
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --strategy upgrade --preflight --json
  printf '%s' "$output" | jq -e '.layers.project.agents == ["codex"] and .ok == true' >/dev/null
}

@test "malformed persisted metadata is a structured preflight error" {
  mkdir -p "$TEST_PROJECT/.rig"
  printf '{bad json\n' > "$TEST_PROJECT/.rig/install-targets.json"
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --strategy upgrade --preflight --json
  [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -e 'any(.errors[]; .code == "target-metadata-invalid")' >/dev/null
}

@test "future metadata requires explicit selector and is not rewritten" {
  mkdir -p "$TEST_PROJECT/.rig"
  printf '{"schema_version":2,"agents":["codex"]}\n' > "$TEST_PROJECT/.rig/install-targets.json"
  before="$(shasum "$TEST_PROJECT/.rig/install-targets.json")"
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --target "$TEST_PROJECT" --strategy upgrade --preflight --json
  [ "$status" -eq 1 ]
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent codex --target "$TEST_PROJECT" --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]
  [ "$before" = "$(shasum "$TEST_PROJECT/.rig/install-targets.json")" ]
}

@test "unknown manifest smoke type is a hard preflight error" {
  fixture="$TEST_ROOT/bad-capabilities.json"
  printf '{"schema_version":1,"capabilities":[{"id":"bad","layer":"project","agents":["claude"],"smoke":[{"id":"bad","type":"shell","target":"x","required":true}]}]}\n' > "$fixture"
  run env HOME="$TEST_HOME" _RIG_CAPABILITY_MANIFEST="$fixture" bash "$INSTALLER" --project-only --project-agent claude --target "$TEST_PROJECT" --strategy merge --preflight --json
  [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -e 'any(.errors[]; .code == "capability-manifest-invalid")' >/dev/null
}

@test "required manifest smoke failure does not advance metadata" {
  fixture="$TEST_ROOT/failing-capabilities.json"
  printf '{"schema_version":1,"capabilities":[{"id":"missing","layer":"project","agents":["codex"],"smoke":[{"id":"must-exist","type":"exists","target":"never-created","required":true}]}]}\n' > "$fixture"
  run env HOME="$TEST_HOME" _RIG_CAPABILITY_MANIFEST="$fixture" bash "$INSTALLER" --project-only --project-agent codex --target "$TEST_PROJECT" --tracking repo --strategy merge
  [ "$status" -eq 1 ]
  [ ! -e "$TEST_PROJECT/.rig/install-targets.json" ]
  [[ "$output" == *"Postflight smoke failed"* ]] || return 1
}

@test "agent-plan reports missing runtime helpers without smoking the old install" {
  local fake_bin="$TEST_ROOT/fake-bin"
  mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_bin/claude"
  cp "$fake_bin/claude" "$fake_bin/codex"
  chmod +x "$fake_bin/claude" "$fake_bin/codex"

  local tracking agent helper case_project case_home before after
  for tracking in repo stealth; do
    case_project="$TEST_ROOT/$tracking/project"
    case_home="$TEST_ROOT/$tracking/home"
    mkdir -p "$case_project" "$case_home"
    git -C "$case_project" init -q
    if [ "$tracking" = repo ]; then
      agent=codex
      helper=rig-snapshot.py
    else
      agent=both
      helper=rig-session-resolve.py
    fi

    run env HOME="$case_home" PATH="$fake_bin:$PATH" bash "$INSTALLER" \
      --project-only --project-name Repro623 --target "$case_project" \
      --tracking "$tracking" --project-agent "$agent" --strategy agent-upgrade
    [ "$status" -eq 0 ]
    rm "$case_project/bin/$helper"
    before="$(find "$case_project" "$case_home" -type f -print0 | xargs -0 cksum | sort)"

    run env HOME="$case_home" PATH="$fake_bin:$PATH" bash "$INSTALLER" \
      --project-only --project-name Repro623 --target "$case_project" \
      --tracking "$tracking" --project-agent "$agent" --strategy agent-plan
    [ "$status" -eq 3 ]
    printf '%s' "$output" | jq -e --arg path "bin/$helper" \
      '.mode == "plan" and .status == "refused" and
       any(.artifacts[]; .path == $path and .action == "update")' >/dev/null
    after="$(find "$case_project" "$case_home" -type f -print0 | xargs -0 cksum | sort)"
    [ "$before" = "$after" ]
    [ ! -e "$case_project/bin/$helper" ]

    run env HOME="$case_home" PATH="$fake_bin:$PATH" bash "$INSTALLER" \
      --project-only --project-name Repro623 --target "$case_project" \
      --tracking "$tracking" --project-agent "$agent" --strategy agent-upgrade
    [ "$status" -eq 0 ]
    [ -f "$case_project/bin/$helper" ]
  done
}

@test "global-only agent-plan classifies an empty destination without postflight writes" {
  local fake_bin="$TEST_ROOT/fake-bin"
  mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_bin/claude"
  chmod +x "$fake_bin/claude"

  run env HOME="$TEST_HOME" PATH="$fake_bin:$PATH" bash "$INSTALLER" \
    --global-only --global-agent claude --strategy agent-plan
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.mode == "plan" and .status == "success"' >/dev/null
  [ ! -e "$TEST_HOME/.claude" ]
  [ ! -e "$TEST_HOME/.rig" ]
}

@test "agent-upgrade still fails required postflight smoke" {
  local manifest="$TEST_ROOT/failing-postflight.json"
  printf '{"schema_version":1,"capabilities":[{"id":"missing","layer":"project","agents":["codex"],"smoke":[{"id":"must-exist","type":"exists","target":"never-created","required":true}]}]}\n' > "$manifest"
  run env HOME="$TEST_HOME" _RIG_CAPABILITY_MANIFEST="$manifest" bash "$INSTALLER" \
    --project-only --project-agent codex --target "$TEST_PROJECT" \
    --tracking repo --strategy agent-upgrade
  [ "$status" -eq 1 ]
  [ ! -e "$TEST_PROJECT/.rig/install-targets.json" ]
  [[ "$output" == *"Postflight smoke failed"* ]] || return 1
}

@test "project capability contract detects missing runtime helpers" {
  manifest="$REPO_ROOT/installer/capabilities.v1.json"
  checker="$REPO_ROOT/installer/check-capabilities.py"
  mkdir -p "$TEST_PROJECT/bin"
  cp "$REPO_ROOT/templates/project/bin/rig" "$TEST_PROJECT/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$TEST_PROJECT/bin/rig-path.py"
  chmod +x "$TEST_PROJECT/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" "$TEST_PROJECT/bin/rig-session-resolve.py"
  cp "$REPO_ROOT/templates/project/bin/rig-session-index.py" "$TEST_PROJECT/bin/rig-session-index.py"
  cp "$REPO_ROOT/templates/project/bin/rig-snapshot.py" "$TEST_PROJECT/bin/rig-snapshot.py"
  mkdir -p "$TEST_PROJECT/.opencode/skills/rig-help" "$TEST_PROJECT/.opencode/commands"
  printf 'fixture skill\n' > "$TEST_PROJECT/.opencode/skills/rig-help/SKILL.md"
  printf 'fixture command\n' > "$TEST_PROJECT/.opencode/commands/rig-help.md"
  for adapter in guard session lifecycle observer; do
    mkdir -p "$TEST_PROJECT/.opencode/plugins" "$TEST_PROJECT/.opencode/rig-$adapter"
    cp "$REPO_ROOT/templates/project/.opencode/plugins/rig-$adapter.ts" "$TEST_PROJECT/.opencode/plugins/"
    cp "$REPO_ROOT/templates/project/.opencode/rig-$adapter/core.mjs" "$TEST_PROJECT/.opencode/rig-$adapter/"
  done
  python3 - "$manifest" <<'PY'
import json, sys
capability = next(c for c in json.load(open(sys.argv[1]))['capabilities'] if c['id'] == 'project-rig-core')
artifacts = {a['path'] for a in capability['artifacts'] if a['required']}
assert {'bin/rig-session-resolve.py', 'bin/rig-session-index.py', 'bin/rig-snapshot.py'} <= artifacts
assert 'opencode' in capability['agents']
PY
  run python3 "$checker" "$manifest" --layer project --agents opencode --root "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  run python3 "$checker" "$manifest" --layer project --agents none --root "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  rm "$TEST_PROJECT/bin/rig-session-resolve.py"
  run python3 "$checker" "$manifest" --layer project --agents none --root "$TEST_PROJECT"
  [ "$status" -eq 1 ]
  [[ "$output" == *'"id":"rig-session-resolver","type":"exists","target":"bin/rig-session-resolve.py","required":true,"status":"fail"'* ]] || return 1
  cp "$REPO_ROOT/templates/project/bin/rig-session-resolve.py" "$TEST_PROJECT/bin/rig-session-resolve.py"
  rm "$TEST_PROJECT/bin/rig-session-index.py"
  run python3 "$checker" "$manifest" --layer project --agents none --root "$TEST_PROJECT"
  [ "$status" -eq 1 ]
  [[ "$output" == *'"id":"rig-session-index","type":"exists","target":"bin/rig-session-index.py","required":true,"status":"fail"'* ]] || return 1
  cp "$REPO_ROOT/templates/project/bin/rig-session-index.py" "$TEST_PROJECT/bin/rig-session-index.py"
  rm "$TEST_PROJECT/bin/rig-snapshot.py"
  run python3 "$checker" "$manifest" --layer project --agents none --root "$TEST_PROJECT"
  [ "$status" -eq 1 ]
  [[ "$output" == *'"id":"rig-snapshot-writer","type":"exists","target":"bin/rig-snapshot.py","required":true,"status":"fail"'* ]] || return 1
  printf '{"schema_version":1,"capabilities":[{"id":"bad-agent","layer":"project","agents":["unknown"],"smoke":[]}]}' > "$TEST_ROOT/invalid-agent-capability.json"
  run python3 "$checker" "$TEST_ROOT/invalid-agent-capability.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *"invalid agent list in capability bad-agent"* ]] || return 1
}

@test "final summary reports matrix degradation smoke and Codex next step" {
  run env HOME="$TEST_HOME" bash "$INSTALLER" --project-only --project-agent codex --target "$TEST_PROJECT" --tracking repo --strategy merge
  [ "$status" -eq 0 ]
  [[ "$output" == *"Target matrix:"* ]] || return 1
  [[ "$output" == *"Degraded features:"* ]] || return 1
  [[ "$output" == *"Postflight smoke results:"* ]] || return 1
  [[ "$output" == *"Codex: launch 'codex'"* ]] || return 1
}

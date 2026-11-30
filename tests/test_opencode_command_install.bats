#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TEST_ROOT="$(mktemp -d)"
  TEST_HOME="$TEST_ROOT/home"
  TEST_PROJECT="$TEST_ROOT/project"
  TEST_RIG_DIR="$TEST_ROOT/rig-dir"
  TEST_BIN="$TEST_ROOT/bin"
  mkdir -p "$TEST_HOME" "$TEST_PROJECT/.opencode/commands" "$TEST_BIN"
  git -C "$TEST_PROJECT" init -q
  cat > "$TEST_BIN/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$TEST_BIN/opencode"
}

teardown() { rm -rf "$TEST_ROOT"; }

install_opencode() {
  env HOME="$TEST_HOME" PATH="$TEST_BIN:$PATH" bash "$REPO_ROOT/install.sh" \
    --project-only --project-agent opencode --target "$TEST_PROJECT" \
    --tracking stealth --rig-dir "$TEST_RIG_DIR" --strategy "$1"
}

@test "OpenCode command ownership is confined to exact Rig command files" {
  run bash -c '
    eval "$(sed -n "/^is_rig_owned()/,/^}/p" "$1")"
    eval "$(sed -n "/^is_generated_opencode_skill()/,/^}/p" "$1")"
    eval "$(sed -n "/^is_generated_opencode_command()/,/^}/p" "$1")"
    eval "$(sed -n "/^manifest_artifact_source()/,/^}/p" "$1")"
    is_generated_opencode_command .opencode/commands/rig-help.md || exit 1
    is_rig_owned .opencode/commands/rig-help.md || exit 1
    [[ "$(manifest_artifact_source .opencode/commands/rig-help.md)" == generated-opencode ]] || exit 1
    is_generated_opencode_command .opencode/commands/rig-user/nested.md && exit 1
    is_generated_opencode_command .opencode/commands/user-help.md && exit 1
    is_rig_owned .opencode/commands/rig-user/nested.md && exit 1
    exit 0
  ' _ "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]
}

@test "OpenCode commands install with provenance and preserve user command collisions" {
  printf 'user command\n' > "$TEST_PROJECT/.opencode/commands/rig-task.md"
  printf 'personal command\n' > "$TEST_PROJECT/.opencode/commands/personal.md"
  printf '{"plugin":["user-plugin"]}\n' > "$TEST_PROJECT/.opencode/opencode.jsonc"

  run install_opencode overwrite
  [ "$status" -eq 0 ]
  [ -f "$TEST_PROJECT/.opencode/commands/rig-help.md" ]
  [ "$(cat "$TEST_PROJECT/.opencode/commands/rig-task.md")" = 'user command' ]
  [ "$(cat "$TEST_PROJECT/.opencode/commands/personal.md")" = 'personal command' ]
  [ "$(cat "$TEST_PROJECT/.opencode/opencode.jsonc")" = '{"plugin":["user-plugin"]}' ]
  jq -e '.entries[".opencode/commands/rig-help.md"].owner == "rig" and
    .entries[".opencode/commands/rig-help.md"].source == "generated-opencode" and
    .entries[".opencode/commands/rig-help.md"].generator == "opencode-mirror" and
    .entries[".opencode/commands/rig-help.md"].provider == "opencode" and
    (.entries[".opencode/commands/rig-task.md"] == null)' \
    "$TEST_RIG_DIR/memory/.rig-manifest.json" >/dev/null
  git -C "$TEST_PROJECT" check-ignore -q .opencode/commands/rig-help.md
  if git -C "$TEST_PROJECT" check-ignore -q .opencode/commands/rig-task.md; then return 1; fi
  if git -C "$TEST_PROJECT" check-ignore -q .opencode/commands/personal.md; then return 1; fi
  run python3 "$REPO_ROOT/installer/audit-stealth.py" "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e 'any(.artifacts[]; .path == ".opencode/commands/rig-help.md" and .status == "excluded") and all(.artifacts[]; .path != ".opencode/commands/rig-task.md")' >/dev/null

  printf 'customized\n' > "$TEST_PROJECT/.opencode/commands/rig-help.md"
  run install_opencode upgrade
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_PROJECT/.opencode/commands/rig-help.md")" = customized ]
  [ "$(cat "$TEST_PROJECT/.opencode/commands/rig-task.md")" = 'user command' ]
}

@test "OpenCode upgrade retires only unchanged obsolete generated files and can roll them back" {
  run install_opencode merge
  [ "$status" -eq 0 ]
  local old_command="$TEST_PROJECT/.opencode/commands/rig-obsolete.md"
  local old_skill="$TEST_PROJECT/.opencode/skills/rig-obsolete/SKILL.md"
  mkdir -p "$(dirname "$old_skill")"
  cp "$TEST_PROJECT/.opencode/commands/rig-help.md" "$old_command"
  cp "$TEST_PROJECT/.opencode/skills/rig-help/SKILL.md" "$old_skill"
  printf 'user command\n' > "$TEST_PROJECT/.opencode/commands/rig-personal.md"
  python3 - "$TEST_RIG_DIR/memory/.rig-manifest" <<'PY'
import json
from pathlib import Path
import sys

manifest = Path(sys.argv[1])
metadata = Path(str(manifest) + ".json")
rows = (
    (".opencode/commands/rig-help.md", ".opencode/commands/rig-obsolete.md"),
    (".opencode/skills/rig-help/SKILL.md", ".opencode/skills/rig-obsolete/SKILL.md"),
)
doc = json.loads(metadata.read_text())
with manifest.open("a") as output:
    for old, new in rows:
        entry = dict(doc["entries"][old])
        doc["entries"][new] = entry
        # Copied files have the same digest as the known generated baseline.
        output.write(f"{entry['sha256']}  {new}\n")
metadata.write_text(json.dumps(doc))
PY
  printf 'customized skill\n' > "$old_skill"

  run install_opencode upgrade
  [ "$status" -eq 0 ]
  [ ! -e "$old_command" ]
  [ "$(cat "$old_skill")" = 'customized skill' ]
  [ "$(cat "$TEST_PROJECT/.opencode/commands/rig-personal.md")" = 'user command' ]

  local rollback_id
  rollback_id="$("$TEST_PROJECT/bin/rig" upgrade rollback --last --dry-run --json | jq -r .rollback_id)"
  [ -n "$rollback_id" ]
  local report snapshot
  report="$TEST_RIG_DIR/upgrade-reports/$rollback_id.json"
  snapshot="$(jq -r .metadata.snapshot_dir "$report")"
  cp "$snapshot/.rig-manifest.json" "$TEST_ROOT/saved-manifest.json"
  python3 - "$snapshot/.rig-manifest.json" <<'PY'
import json
from pathlib import Path
import sys

path = Path(sys.argv[1])
record = json.loads(path.read_text())
record["entries"][".opencode/commands/rig-obsolete.md"]["owner"] = "user"
path.write_text(json.dumps(record))
PY
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$rollback_id" --dry-run --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e 'any(.refused[]; .path == ".opencode/commands/rig-obsolete.md" and .reason == "path is not a Rig-managed rollback target")' >/dev/null
  cp "$TEST_ROOT/saved-manifest.json" "$snapshot/.rig-manifest.json"
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$rollback_id" --dry-run --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e 'any(.would_restore[]; .path == ".opencode/commands/rig-obsolete.md")' >/dev/null
  run "$TEST_PROJECT/bin/rig" upgrade rollback --id "$rollback_id" --confirm "$rollback_id"
  if [ "$status" -ne 0 ]; then printf 'rollback failed: %s\n' "$output" >&2; fi
  [ "$status" -eq 0 ]
  [ -f "$old_command" ]
  [ "$(cat "$old_skill")" = 'customized skill' ]
}

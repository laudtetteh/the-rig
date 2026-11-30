#!/usr/bin/env bats

setup() {
  SOURCE_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIXTURE_ROOT="$BATS_TEST_TMPDIR/opencode-bootstrap"
  PRIMARY="$FIXTURE_ROOT/primary"
  LINKED="$FIXTURE_ROOT/linked"
  RIG_STATE="$FIXTURE_ROOT/state"
  mkdir -p "$PRIMARY/bin" "$PRIMARY/.opencode/commands" "$RIG_STATE/memory"
  git -C "$PRIMARY" init -q
  git -C "$PRIMARY" config user.email test@example.com
  git -C "$PRIMARY" config user.name Test
  printf 'fixture\n' > "$PRIMARY/README"
  git -C "$PRIMARY" add README
  git -C "$PRIMARY" commit -qm seed
  git -C "$PRIMARY" worktree add -qb linked "$LINKED"
  cp "$SOURCE_ROOT/templates/project/bin/rig" "$PRIMARY/bin/rig"
  cp "$SOURCE_ROOT/templates/project/bin/rig-path.py" "$PRIMARY/bin/rig-path.py"
  printf '%s\n' "$RIG_STATE" > "$PRIMARY/.rigpath"
  printf 'personal command\n' > "$PRIMARY/.opencode/commands/rig-private.md"
  DIGEST="$(python3 - "$PRIMARY/.opencode/commands/rig-private.md" <<'PY'
import hashlib, pathlib, sys
print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())
PY
)"
  printf '%s  .opencode/commands/rig-private.md\n' "$DIGEST" > "$RIG_STATE/memory/.rig-manifest"
}

bootstrap() {
  run bash -c 'cd "$1" && "$2" worktree bootstrap' bash "$LINKED" "$PRIMARY/bin/rig"
  [ "$status" -eq 0 ]
}

@test "bootstrap refuses a user OpenCode command recorded only in the text manifest" {
  bootstrap
  [ ! -e "$LINKED/.opencode/commands/rig-private.md" ]
}

@test "bootstrap copies only matching Rig provenance and unchanged OpenCode content" {
  cat > "$RIG_STATE/memory/.rig-manifest.json" <<JSON
{"schema_version":1,"entries":{".opencode/commands/rig-private.md":{"sha256":"$DIGEST","owner":"user","source":"generated-opencode","generator":"opencode-mirror","provider":"opencode","type":"file"}}}
JSON
  bootstrap
  [ ! -e "$LINKED/.opencode/commands/rig-private.md" ]

  python3 - "$RIG_STATE/memory/.rig-manifest.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1]); data = json.loads(path.read_text())
data["entries"][".opencode/commands/rig-private.md"]["owner"] = "rig"
path.write_text(json.dumps(data))
PY
  bootstrap
  [ -f "$LINKED/.opencode/commands/rig-private.md" ]

  rm "$LINKED/.opencode/commands/rig-private.md"
  printf 'customized\n' > "$PRIMARY/.opencode/commands/rig-private.md"
  bootstrap
  [ ! -e "$LINKED/.opencode/commands/rig-private.md" ]
}

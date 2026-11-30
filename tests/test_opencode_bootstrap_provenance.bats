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

trust_private_command() {
  cat > "$RIG_STATE/memory/.rig-manifest.json" <<JSON
{"schema_version":1,"entries":{".opencode/commands/rig-private.md":{"sha256":"$DIGEST","owner":"rig","source":"generated-opencode","generator":"opencode-mirror","provider":"opencode","type":"file"}}}
JSON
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

@test "bootstrap refuses a symlink or FIFO OpenCode source even with trusted provenance" {
  trust_private_command
  mv "$PRIMARY/.opencode/commands/rig-private.md" "$FIXTURE_ROOT/original-command"
  ln -s "$FIXTURE_ROOT/original-command" "$PRIMARY/.opencode/commands/rig-private.md"
  bootstrap
  [ ! -e "$LINKED/.opencode/commands/rig-private.md" ]

  rm "$PRIMARY/.opencode/commands/rig-private.md"
  mkfifo "$PRIMARY/.opencode/commands/rig-private.md"
  bootstrap
  [ ! -e "$LINKED/.opencode/commands/rig-private.md" ]
}

@test "bootstrap refuses symlinked OpenCode destination parents and dangling leaves" {
  trust_private_command
  mkdir -p "$FIXTURE_ROOT/outside"
  ln -s "$FIXTURE_ROOT/outside" "$LINKED/.opencode"
  run bash -c 'cd "$1" && "$2" worktree bootstrap' bash "$LINKED" "$PRIMARY/bin/rig"
  [ "$status" -eq 3 ]
  [[ "$output" == *'parent '*' is a symlink'* ]] || return 1
  [ ! -e "$FIXTURE_ROOT/outside/commands/rig-private.md" ]

  rm "$LINKED/.opencode"
  mkdir -p "$LINKED/.opencode/commands"
  ln -s "$FIXTURE_ROOT/missing-command" "$LINKED/.opencode/commands/rig-private.md"
  run bash -c 'cd "$1" && "$2" worktree bootstrap' bash "$LINKED" "$PRIMARY/bin/rig"
  [ "$status" -eq 3 ]
  [[ "$output" == *'dangling symlink'* ]] || return 1
  [ ! -e "$FIXTURE_ROOT/missing-command" ]

  rm "$LINKED/.opencode/commands/rig-private.md"
  mkfifo "$LINKED/.opencode/commands/rig-private.md"
  bootstrap
  [ -p "$LINKED/.opencode/commands/rig-private.md" ]
}

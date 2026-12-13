#!/usr/bin/env bats
# Contract tests for templates/global/bin/rig-vibe and the VIBE.md cast file.
# Every assertion is written to fail against a missing or stubbed implementation.

setup() {
  VIBE="$BATS_TEST_DIRNAME/../templates/global/bin/rig-vibe"
  VIBE_DOC="$BATS_TEST_DIRNAME/../templates/global/rig/VIBE.md"
  VIBE_DISPATCHER="$BATS_TEST_DIRNAME/../templates/project/bin/rig"
  export RIG_VIBE_FILE="$BATS_TEST_TMPDIR/home/.rig/vibe.json"
  OUT_FILE="$BATS_TEST_TMPDIR/stdout"
  ERR_FILE="$BATS_TEST_TMPDIR/stderr"
  STATUS=0
  OUT=""
  ERR=""
}

# Run the CLI, keeping stdout, stderr, and the exit status separately. Bats-only
# helpers (run) collapse the streams, and warning assertions need them apart.
vibe() {
  STATUS=0
  "$VIBE" "$@" >"$OUT_FILE" 2>"$ERR_FILE" || STATUS=$?
  OUT="$(cat "$OUT_FILE")"
  ERR="$(cat "$ERR_FILE")"
}

# A deliberately read-only directory in the write-failure test must not make
# bats' own cleanup noisy when an assertion fails before the chmod restore.
teardown() {
  chmod -R u+rwX "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

seed_state() {
  mkdir -p "$(dirname "$RIG_VIBE_FILE")"
  printf '%s' "$1" >"$RIG_VIBE_FILE"
  cp "$RIG_VIBE_FILE" "$BATS_TEST_TMPDIR/before"
}

state_unchanged() {
  cmp -s "$BATS_TEST_TMPDIR/before" "$RIG_VIBE_FILE" || return 1
}

mode_of() {
  if stat -c %a "$1" >/dev/null 2>&1; then
    stat -c %a "$1"
  else
    stat -f %Lp "$1"
  fi
}

field() {
  python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$1" "$2"
}

json_keys() {
  python3 -c 'import json,sys; print(" ".join(sorted(json.loads(sys.argv[1]).keys())))' "$1"
}

@test "rig-vibe is an executable python3 CLI with help" {
  [ -x "$VIBE" ]
  head -1 "$VIBE" | grep -q '^#!/usr/bin/env python3$'
  vibe --help
  [ "$STATUS" -eq 0 ]
  printf '%s' "$OUT" | grep -q '^usage: rig-vibe'
  for name in avery joe moss bea rex wren mika neutral; do
    printf '%s' "$OUT" | grep -q "$name"
  done
}

@test "absent state reports the shipped default with a clean JSON contract" {
  vibe --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "avery" ]
  [ "$(field "$OUT" intensity)" = "normal" ]
  [ "$(field "$OUT" source)" = "shipped" ]
  [ "$(field "$OUT" default)" = "True" ]
  [ "$(field "$OUT" warning)" = "None" ]
  [ "$(json_keys "$OUT")" = "default intensity name ok path schema_version set_at source warning" ]
  [ ! -e "$RIG_VIBE_FILE" ]
}

@test "default state path is HOME/.rig/vibe.json when RIG_VIBE_FILE is unset" {
  local fake_home="$BATS_TEST_TMPDIR/fakehome"
  mkdir -p "$fake_home"
  run env -u RIG_VIBE_FILE HOME="$fake_home" "$VIBE" --json
  [ "$status" -eq 0 ]
  [ "$(field "$output" path)" = "$fake_home/.rig/vibe.json" ]
}

@test "set persists the vibe with a 0700 parent, a 0600 file, and schema fields" {
  vibe set joe --intensity low --json
  [ "$STATUS" -eq 0 ]
  [ "$(mode_of "$(dirname "$RIG_VIBE_FILE")")" = "700" ]
  [ "$(mode_of "$RIG_VIBE_FILE")" = "600" ]
  python3 - "$RIG_VIBE_FILE" <<'PY'
import json, re, sys
with open(sys.argv[1]) as handle:
    state = json.load(handle)
assert sorted(state) == ["epoch", "intensity", "name", "schema_version", "set_at", "source"], state
assert state["schema_version"] == 1, state
assert state["name"] == "joe" and state["intensity"] == "low", state
assert state["epoch"] == 1, state
assert state["source"] == "rig-vibe", state
assert re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", state["set_at"]), state
PY
  vibe --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "joe" ]
  [ "$(field "$OUT" intensity)" = "low" ]
  [ "$(field "$OUT" default)" = "False" ]
}

@test "set is atomic and leaves no temporary files behind" {
  vibe set moss
  [ "$STATUS" -eq 0 ]
  [ "$(ls -A "$(dirname "$RIG_VIBE_FILE")" | wc -l | tr -d ' ')" -eq 1 ]
  [ "$(ls -A "$(dirname "$RIG_VIBE_FILE")")" = "vibe.json" ]
}

@test "a failed write preserves the previous state and exits 5" {
  if [ "$(id -u)" -eq 0 ]; then
    skip "root bypasses directory permissions"
  fi
  seed_state '{"schema_version":1,"name":"bea","intensity":"normal","set_at":"2026-01-01T00:00:00Z","source":"rig-vibe"}'
  chmod 500 "$(dirname "$RIG_VIBE_FILE")"
  vibe set rex --json
  chmod 700 "$(dirname "$RIG_VIBE_FILE")"
  [ "$STATUS" -eq 5 ]
  [ "$(field "$OUT" error)" = "state_io" ]
  state_unchanged
  [ "$(find "$(dirname "$RIG_VIBE_FILE")" -name '.vibe.*.tmp' | wc -l | tr -d ' ')" -eq 0 ]
}

@test "unknown names exit 4 and never create state" {
  vibe set zed --json
  [ "$STATUS" -eq 4 ]
  [ "$(field "$OUT" error)" = "unknown_name" ]
  [ ! -e "$RIG_VIBE_FILE" ]
  vibe preview zed --json
  [ "$STATUS" -eq 4 ]
  [ "$(field "$OUT" error)" = "unknown_name" ]
}

@test "corrupt JSON falls back to the default with one warning and no write" {
  seed_state 'not-json-at-all'
  vibe --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "avery" ]
  [ "$(field "$OUT" warning)" = "state_corrupt" ]
  [ "$(printf '%s' "$ERR" | grep -c 'rig-vibe: warning:')" -eq 1 ]
  state_unchanged
}

@test "a wrong schema version falls back with one warning and no write" {
  seed_state '{"schema_version":2,"name":"joe","intensity":"normal","set_at":"2026-01-01T00:00:00Z","source":"rig-vibe"}'
  vibe --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "avery" ]
  [ "$(field "$OUT" warning)" = "state_schema" ]
  [ "$(printf '%s' "$ERR" | grep -c 'rig-vibe: warning:')" -eq 1 ]
  state_unchanged
}

@test "an unknown name inside state falls back with one warning and no write" {
  seed_state '{"schema_version":1,"name":"zed","intensity":"normal","set_at":"2026-01-01T00:00:00Z","source":"rig-vibe"}'
  vibe --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "avery" ]
  [ "$(field "$OUT" warning)" = "state_unknown_name" ]
  [ "$(printf '%s' "$ERR" | grep -c 'rig-vibe: warning:')" -eq 1 ]
  state_unchanged
}

@test "an oversized state file falls back with one warning and no write" {
  mkdir -p "$(dirname "$RIG_VIBE_FILE")"
  python3 -c 'print("{\"schema_version\":1,\"name\":\"" + "a" * 5000 + "\"}")' >"$RIG_VIBE_FILE"
  cp "$RIG_VIBE_FILE" "$BATS_TEST_TMPDIR/before"
  vibe --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "avery" ]
  [ "$(field "$OUT" warning)" = "state_too_large" ]
  [ "$(printf '%s' "$ERR" | grep -c 'rig-vibe: warning:')" -eq 1 ]
  state_unchanged
}

@test "a symlinked state path is refused, not followed" {
  local target="$BATS_TEST_TMPDIR/target.json"
  printf '%s' '{"schema_version":1,"name":"rex","intensity":"normal","set_at":"2026-01-01T00:00:00Z","source":"rig-vibe"}' >"$target"
  cp "$target" "$BATS_TEST_TMPDIR/before"
  mkdir -p "$(dirname "$RIG_VIBE_FILE")"
  ln -s "$target" "$RIG_VIBE_FILE"
  vibe --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "avery" ]
  [ "$(field "$OUT" warning)" = "state_symlink" ]
  [ "$(printf '%s' "$ERR" | grep -c 'rig-vibe: warning:')" -eq 1 ]
  cmp -s "$BATS_TEST_TMPDIR/before" "$target"
  [ -L "$RIG_VIBE_FILE" ]
}

@test "a mutating command refuses to write through a symlinked state path" {
  local target="$BATS_TEST_TMPDIR/target.json"
  printf '%s' '{"schema_version":1,"name":"rex","intensity":"normal","set_at":"2026-01-01T00:00:00Z","source":"rig-vibe"}' >"$target"
  cp "$target" "$BATS_TEST_TMPDIR/before"
  mkdir -p "$(dirname "$RIG_VIBE_FILE")"
  ln -s "$target" "$RIG_VIBE_FILE"
  vibe set joe
  [ "$STATUS" -eq 5 ]
  cmp -s "$BATS_TEST_TMPDIR/before" "$target"
  [ -L "$RIG_VIBE_FILE" ]
  vibe reset
  [ "$STATUS" -eq 5 ]
  cmp -s "$BATS_TEST_TMPDIR/before" "$target"
  [ -L "$RIG_VIBE_FILE" ]
}

@test "an existing parent is left as-is while the state file stays 0600" {
  mkdir -p "$(dirname "$RIG_VIBE_FILE")"
  chmod 0755 "$(dirname "$RIG_VIBE_FILE")"
  vibe set moss
  [ "$STATUS" -eq 0 ]
  [ "$(mode_of "$RIG_VIBE_FILE")" = "600" ]
  [ "$(mode_of "$(dirname "$RIG_VIBE_FILE")")" = "755" ]
}

@test "list reports the active vibe and every cast member with a backstory" {
  vibe set bea --json
  [ "$STATUS" -eq 0 ]
  vibe list --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" active)" = "bea" ]
  python3 - "$OUT" <<'PY'
import json, sys
document = json.loads(sys.argv[1])
assert [row["name"] for row in document["vibes"]] == [
    "avery", "joe", "moss", "bea", "rex", "wren", "mika", "neutral",
], document
assert [row["name"] for row in document["vibes"] if row["default"]] == ["avery"], document
for row in document["vibes"]:
    assert len(row["backstory"].split()) >= 6, row
    assert "\n" not in row["backstory"], row
PY
  vibe list
  [ "$STATUS" -eq 0 ]
  printf '%s' "$OUT" | grep -q '^active: bea$'
}

@test "preview prints three to five sample lines and writes nothing" {
  vibe preview joe --json
  [ "$STATUS" -eq 0 ]
  python3 - "$OUT" <<'PY'
import json, sys
document = json.loads(sys.argv[1])
assert document["name"] == "joe", document
assert 3 <= len(document["lines"]) <= 5, document
assert all(isinstance(line, str) and line for line in document["lines"]), document
PY
  [ ! -e "$RIG_VIBE_FILE" ]
  vibe preview joe --intensity low --json
  [ "$STATUS" -eq 0 ]
  python3 - "$OUT" <<'PY'
import json, sys
document = json.loads(sys.argv[1])
assert document["intensity"] == "low", document
assert len(document["lines"]) == 3, document
PY
}

@test "off switches to neutral and show agrees" {
  vibe set joe --json
  [ "$STATUS" -eq 0 ]
  vibe off --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "neutral" ]
  vibe --json
  [ "$(field "$OUT" name)" = "neutral" ]
  [ "$(field "$OUT" default)" = "False" ]
}

@test "reset deletes state and returns to the shipped default" {
  vibe set rex --json
  [ "$STATUS" -eq 0 ]
  [ -f "$RIG_VIBE_FILE" ]
  vibe reset --json
  [ "$STATUS" -eq 0 ]
  [ ! -e "$RIG_VIBE_FILE" ]
  [ "$(field "$OUT" name)" = "avery" ]
  [ "$(field "$OUT" source)" = "shipped" ]
  [ "$(field "$OUT" default)" = "True" ]
  vibe reset --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" default)" = "True" ]
}

@test "intensity changes only intensity and preserves the name" {
  vibe set bea --intensity low --json
  [ "$STATUS" -eq 0 ]
  vibe intensity normal --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "bea" ]
  [ "$(field "$OUT" intensity)" = "normal" ]
  vibe intensity low --json
  [ "$(field "$OUT" intensity)" = "low" ]
  [ "$(field "$OUT" name)" = "bea" ]
}

@test "intensity rejects anything outside low and normal with exit 2" {
  vibe intensity high --json
  [ "$STATUS" -eq 2 ]
  [ "$(field "$OUT" error)" = "usage" ]
  [ ! -e "$RIG_VIBE_FILE" ]
  vibe set joe --intensity extreme --json
  [ "$STATUS" -eq 2 ]
  [ "$(field "$OUT" error)" = "usage" ]
}

@test "usage errors exit 2 and carry a stable usage token in JSON" {
  vibe frobnicate --json
  [ "$STATUS" -eq 2 ]
  [ "$(field "$OUT" error)" = "usage" ]
  [ "$(json_keys "$OUT")" = "error message ok schema_version" ]
  vibe set --json
  [ "$STATUS" -eq 2 ]
  [ "$(field "$OUT" error)" = "usage" ]
  vibe --frobnicate
  [ "$STATUS" -eq 2 ]
}

@test "JSON output is one compact line with stable keys for every query command" {
  for command in "--json" "current --json" "list --json" "preview moss --json"; do
    # shellcheck disable=SC2086
    vibe $command
    [ "$STATUS" -eq 0 ]
    [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" -eq 1 ]
    printf '%s' "$OUT" | grep -q '^{.*}$'
  done
  vibe list --json
  [ "$(json_keys "$OUT")" = "active default ok schema_version vibes warning" ]
  vibe preview moss --json
  [ "$(json_keys "$OUT")" = "intensity lines name ok schema_version" ]
}

@test "set --json reports the new state in the same shape as show" {
  vibe set joe --json
  local set_output="$OUT"
  vibe --json
  [ "$(json_keys "$set_output")" = "$(json_keys "$OUT")" ]
  [ "$(field "$set_output" name)" = "joe" ]
  [ "$(field "$set_output" source)" = "rig-vibe" ]
  [ "$(field "$set_output" warning)" = "None" ]
}

@test "VIBE.md is the cast contract and matches the CLI cast" {
  [ -f "$VIBE_DOC" ]
  vibe list --json
  [ "$STATUS" -eq 0 ]
  python3 - "$VIBE_DOC" "$OUT" <<'PY'
import json, pathlib, sys

document = json.loads(sys.argv[2])
text = pathlib.Path(sys.argv[1]).read_text()
titles = {"avery": "Avery", "joe": "Joe", "moss": "Moss",
          "bea": "Bea", "rex": "Rex", "wren": "Wren",
          "mika": "Mika", "neutral": "Neutral"}

for row in document["vibes"]:
    heading = "## %s\n" % titles[row["name"]]
    assert heading in text, row["name"]
    section = text.split(heading, 1)[1].split("\n## ", 1)[0]
    assert "backstory: %s\n" % row["backstory"] in section, row["name"]
    assert ("default: yes" if row["default"] else "default: no") in section, row["name"]
PY
}

@test "doctor VIBE_NAMES matches the CLI cast and the VIBE.md cast table" {
  # templates/project/bin/rig hardcodes the names its doctor check accepts.
  # Derive the other two lists from their canonical sources and fail on any
  # divergence: a new cast member must land in the CLI, VIBE.md, and doctor
  # together, or doctor reports an install the CLI just accepted as unknown.
  [ -f "$VIBE_DISPATCHER" ]
  python3 - "$VIBE" "$VIBE_DOC" "$VIBE_DISPATCHER" <<'PY'
import json, os, pathlib, re, subprocess, sys, tempfile

cli, doc, dispatcher = sys.argv[1:4]

env = dict(os.environ)
env["RIG_VIBE_FILE"] = str(pathlib.Path(tempfile.mkdtemp()) / "vibe.json")
result = subprocess.run([cli, "list", "--json"], capture_output=True, text=True, env=env)
assert result.returncode == 0, result.stderr
cli_names = sorted(entry["name"] for entry in json.loads(result.stdout)["vibes"])

text = pathlib.Path(doc).read_text()
cast = text.split("\n## Cast\n", 1)[1].split("\n## ", 1)[0]
doc_names = sorted(re.findall(r"^\| `([a-z]+)` \|", cast, re.M))

source = pathlib.Path(dispatcher).read_text()
match = re.search(r"^VIBE_NAMES = frozenset\(\{([^}]*)\}\)$", source, re.M)
assert match is not None, "VIBE_NAMES assignment not found in templates/project/bin/rig"
doctor_names = sorted(re.findall(r'"([a-z]+)"', match.group(1)))

assert doctor_names == cli_names == doc_names, (
    "doctor VIBE_NAMES %s, CLI cast %s, VIBE.md cast %s"
    % (doctor_names, cli_names, doc_names))
PY
}

@test "VIBE.md tone tables and examples are complete for every vibe" {
  python3 - "$VIBE_DOC" <<'PY'
import pathlib, sys

text = pathlib.Path(sys.argv[1]).read_text()
sections = {}
for chunk in text.split("\n## ")[1:]:
    title, _, body = chunk.partition("\n")
    sections[title.strip()] = body

for title in ("Avery", "Joe", "Moss", "Bea", "Rex", "Wren", "Mika", "Neutral"):
    body = sections[title]
    for key in ("sentence_length", "humor", "warmth", "jargon", "emoji", "banned_phrases"):
        assert "%s:" % key in body, (title, key)
    good = [line for line in body.splitlines() if line.startswith("- good: ")]
    bad = [line for line in body.splitlines() if line.startswith("- bad: ")]
    assert len(good) == 5, (title, len(good))
    assert len(bad) == 5, (title, len(bad))

banned = sections["Global banned filler"]
for phrase in ('"Great question"', '"Certainly"', '"I\'d be happy to"', '"No worries"'):
    assert phrase in banned, phrase

for title in ("Avery", "Joe", "Moss", "Bea", "Rex", "Wren", "Mika", "Neutral"):
    body = sections[title]
    for phrase in ("Great question", "Certainly", "I'd be happy to", "No worries"):
        assert "- %s\n" % phrase in body, (title, phrase)

assert "Never" in sections["Where the voice applies"]
PY
}

@test "the new cast members round-trip through set and preview" {
  for name in wren mika; do
    vibe set "$name" --json
    [ "$STATUS" -eq 0 ]
    [ "$(field "$OUT" name)" = "$name" ]
    [ "$(field "$OUT" source)" = "rig-vibe" ]
    [ "$(field "$OUT" default)" = "False" ]
    vibe --json
    [ "$STATUS" -eq 0 ]
    [ "$(field "$OUT" name)" = "$name" ]

    vibe preview "$name" --intensity normal --json
    [ "$STATUS" -eq 0 ]
    [ "$(field "$OUT" name)" = "$name" ]
    python3 - "$OUT" "$name" <<'PY'
import json, sys
document = json.loads(sys.argv[1])
assert document["name"] == sys.argv[2], document
assert len(document["lines"]) == 4, document
assert all(line.strip() for line in document["lines"]), document
assert len(set(document["lines"])) == len(document["lines"]), document
PY

    vibe preview "$name" --intensity low
    [ "$STATUS" -eq 0 ]
    printf '%s' "$OUT" | grep -q "^vibe: $name (low)$"
    [ "$(printf '%s\n' "$OUT" | grep -c '^- ')" -eq 3 ]
  done
}

@test "list names every cast member including the new voices" {
  vibe list
  [ "$STATUS" -eq 0 ]
  for name in avery joe moss bea rex wren mika neutral; do
    printf '%s\n' "$OUT" | grep -q "^$name"
  done
  printf '%s\n' "$OUT" | grep -q '^wren - Sarcastic senior reviewer'
  printf '%s\n' "$OUT" | grep -q '^mika - Hype coach and wingman'
}

@test "failure text is byte-identical under every vibe" {
  local unknown_baseline=""
  local usage_baseline=""
  for name in avery joe moss bea rex wren mika neutral; do
    vibe set "$name" --intensity normal --json
    [ "$STATUS" -eq 0 ]
    [ "$(field "$OUT" name)" = "$name" ]

    # Unknown-name failure: the error bytes must not depend on the active vibe.
    vibe set zed --json
    [ "$STATUS" -eq 4 ]
    local unknown_now
    unknown_now="$(printf 'OUT[%s]\nERR[%s]' "$OUT" "$ERR")"
    if [ -z "$unknown_baseline" ]; then
      unknown_baseline="$unknown_now"
    else
      [ "$unknown_now" = "$unknown_baseline" ]
    fi

    # Usage failure: same rule, including the full usage table on stderr.
    vibe frobnicate
    [ "$STATUS" -eq 2 ]
    local usage_now
    usage_now="$(printf 'OUT[%s]\nERR[%s]' "$OUT" "$ERR")"
    if [ -z "$usage_baseline" ]; then
      usage_baseline="$usage_now"
    else
      [ "$usage_now" = "$usage_baseline" ]
    fi
  done
  printf '%s' "$unknown_baseline" | grep -q 'error: unknown vibe "zed"'
  printf '%s' "$usage_baseline" | grep -q 'error: unknown command "frobnicate"'
}

@test "VIBE.md makes the voice the default for prose with an exhaustive denylist" {
  python3 - "$VIBE_DOC" <<'PY'
import pathlib, sys

text = " ".join(pathlib.Path(sys.argv[1]).read_text().split())
where = text.split("Where the voice applies", 1)[1].split("Mechanical copy rules", 1)[0].lower()

# Default-on: prose is governed unless denylisted. An allowlist or an
# enumerated set of eligible surfaces inverts the contract.
for forbidden in (
    "narration only",
    "only where a sentence is already being written",
    "report headers and summaries",
):
    assert forbidden not in where, forbidden

for required in (
    "every assistant-authored sentence in every turn",
    "default for prose",
    "not a set of eligible commands or report types",
    "caps the flourish per response, not the number of vibed responses",
):
    assert required in where, required

for never in (
    "error and failure text",
    "security findings",
    "data-loss and irreversible-action confirmations",
    "approval gates",
    "cli/json output",
    "commit messages",
    "pr text",
    "ticket text",
    "anything the user pastes",
):
    assert never in where, never

for untouched in (
    "code blocks",
    "file contents",
    "quoted output",
    "command lines",
    "paths",
    "numbers",
    "counts",
    "orderings",
    "technical claims",
):
    assert untouched in where, untouched

assert "tips are not vibed" in where, "tips stay out of the voice"
assert "degradation is per provider" in where, "fallback is per provider, not a skip"
PY
}

@test "the voice contract and command body never frame the voice as an allowlist" {
  python3 - "$VIBE_DOC" "$BATS_TEST_DIRNAME/../templates/project/.claude/commands/rig-vibe.md" <<'PY'
import pathlib, sys

for path in sys.argv[1:]:
    text = " ".join(pathlib.Path(path).read_text().split()).lower()
    for forbidden in (
        "narration only",
        "only where a sentence is already being written",
        "the voice changes narration only",
    ):
        assert forbidden not in text, (path, forbidden)
PY
}

@test "current reports name, intensity, and a monotonic epoch" {
  vibe current --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" epoch)" = "0" ]
  [ "$(field "$OUT" default)" = "True" ]
  [ "$(field "$OUT" name)" = "avery" ]
  [ "$(json_keys "$OUT")" = "default epoch intensity name ok schema_version" ]
  [ ! -e "$RIG_VIBE_FILE" ]

  vibe set joe --json
  [ "$STATUS" -eq 0 ]
  vibe current --json
  [ "$(field "$OUT" epoch)" = "1" ]
  [ "$(field "$OUT" name)" = "joe" ]
  [ "$(field "$OUT" default)" = "False" ]

  vibe intensity low --json
  [ "$STATUS" -eq 0 ]
  vibe current --json
  [ "$(field "$OUT" epoch)" = "2" ]
  [ "$(field "$OUT" intensity)" = "low" ]

  vibe off --json
  [ "$STATUS" -eq 0 ]
  vibe current --json
  [ "$(field "$OUT" epoch)" = "3" ]
  [ "$(field "$OUT" name)" = "neutral" ]

  vibe current
  [ "$STATUS" -eq 0 ]
  [ "$(printf '%s\n' "$OUT" | head -1)" = "name: neutral" ]
  printf '%s\n' "$OUT" | grep -q '^epoch: 3$'

  vibe reset --json
  [ "$STATUS" -eq 0 ]
  vibe current --json
  [ "$(field "$OUT" epoch)" = "0" ]
  [ "$(field "$OUT" default)" = "True" ]
}

@test "a pre-epoch state file is read as revision 0 and never rewritten" {
  seed_state '{"schema_version":1,"name":"rex","intensity":"normal","set_at":"2026-01-01T00:00:00Z","source":"rig-vibe"}'
  vibe current --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "rex" ]
  [ "$(field "$OUT" epoch)" = "0" ]
  state_unchanged
  vibe set wren --json
  [ "$STATUS" -eq 0 ]
  vibe current --json
  [ "$(field "$OUT" epoch)" = "1" ]
  [ "$(field "$OUT" name)" = "wren" ]
}

@test "current falls back with one warning for every unusable state" {
  seed_state 'not-json-at-all'
  vibe current --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "avery" ]
  [ "$(field "$OUT" epoch)" = "0" ]
  [ "$(printf '%s' "$ERR" | grep -c 'rig-vibe: warning:')" -eq 1 ]
  state_unchanged

  seed_state '{"schema_version":1,"name":"joe","intensity":"normal","epoch":"two","set_at":"2026-01-01T00:00:00Z","source":"rig-vibe"}'
  vibe current --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "avery" ]
  [ "$(printf '%s' "$ERR" | grep -c 'rig-vibe: warning:')" -eq 1 ]
  state_unchanged

  local target="$BATS_TEST_TMPDIR/target.json"
  printf '%s' '{"schema_version":1,"name":"rex","intensity":"normal","epoch":4,"set_at":"2026-01-01T00:00:00Z","source":"rig-vibe"}' >"$target"
  cp "$target" "$BATS_TEST_TMPDIR/before"
  rm -f "$RIG_VIBE_FILE"
  mkdir -p "$(dirname "$RIG_VIBE_FILE")"
  ln -s "$target" "$RIG_VIBE_FILE"
  vibe current --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" epoch)" = "0" ]
  [ "$(printf '%s' "$ERR" | grep -c 'rig-vibe: warning:')" -eq 1 ]
  cmp -s "$BATS_TEST_TMPDIR/before" "$target"
}

@test "a state file with an invalid epoch falls back to the default" {
  seed_state '{"schema_version":1,"name":"joe","intensity":"normal","epoch":-1,"set_at":"2026-01-01T00:00:00Z","source":"rig-vibe"}'
  vibe current --json
  [ "$STATUS" -eq 0 ]
  [ "$(field "$OUT" name)" = "avery" ]
  [ "$(printf '%s' "$ERR" | grep -c 'rig-vibe: warning:')" -eq 1 ]
  state_unchanged
}

@test "cast members differ on opening words, sentence shape, and length band" {
  # Deterministic structural check over the shipped sample lines plus the
  # VIBE.md habit table. Two members may not share an opening, a sentence-count
  # vector, a length band, or a declared habit.
  vibe list --json
  [ "$STATUS" -eq 0 ]
  python3 - "$VIBE" "$VIBE_DOC" "$OUT" <<'PY'
import json, pathlib, re, subprocess, sys, tempfile, os

cli, doc, listing_raw = sys.argv[1:4]
members = [row["name"] for row in json.loads(listing_raw)["vibes"]]
env = dict(os.environ)
env["RIG_VIBE_FILE"] = str(pathlib.Path(tempfile.mkdtemp()) / "vibe.json")

cards = {}
for name in members:
    out = subprocess.run([cli, "preview", name, "--json"], capture_output=True,
                         text=True, env=env, check=True).stdout
    cards[name] = json.loads(out)["lines"]

text = pathlib.Path(doc).read_text()
habits_section = text.split("\n## Cast habits\n", 1)[1].split("\n## ", 1)[0]
table = dict(re.findall(r"^\| `([a-z]+)` \| [^|]+ \| [^|]+ \| ([^|]+?) \|$",
                        habits_section, re.M))
assert set(table) == set(members), (sorted(table), members)
habit_values = [table[name].strip().lower() for name in members]
assert len(set(habit_values)) == len(habit_values), habit_values

# The habit string alone can be reworded without changing the shape. Pin the
# primary structural keyword each member's habit must lead with, and require the
# set to be pairwise distinct: no two members may share a shape.
primaries = {
    "avery": "verdict",
    "joe": "object",
    "moss": "claim",
    "bea": "question",
    "rex": "label",
    "wren": "concession",
    "mika": "cheer",
}
for name, keyword in primaries.items():
    assert table[name].strip().lower().startswith(keyword), (name, table[name])
assert len(set(primaries.values())) == len(primaries), primaries

structured = [name for name in members if name != "neutral"]

def sentence_counts(lines):
    return tuple(len([part for part in re.split(r"(?<=[.!?])\s+", line.strip()) if part])
                 for line in lines)

def length_band(lines):
    lengths = [len(line.split()) for line in lines]
    return (min(lengths), max(lengths))

def opening(lines):
    return tuple(lines[0].split()[:2])

signatures = {
    "sentence shape": [sentence_counts(cards[name]) for name in structured],
    "length band": [length_band(cards[name]) for name in structured],
    "opening words": [opening(cards[name]) for name in structured],
}
for label, values in signatures.items():
    assert len(set(values)) == len(values), (label, list(zip(structured, values)))

for name in members:
    for line in cards[name]:
        assert not re.search(r"[\U0001F300-\U0001FAFF]", line), (name, "emoji")
        assert not re.search(r"\b(As %s|I am %s)\b" % (name, name), line, re.I), (name, "persona")
        for phrase in ("Great question", "Certainly", "I'd be happy to", "No worries"):
            assert phrase.lower() not in line.lower(), (name, phrase)
PY
}

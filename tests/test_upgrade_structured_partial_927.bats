#!/usr/bin/env bats
#
# tests/test_upgrade_structured_partial_927.bats -- issue #927 (structured half).
#
# #923 shipped structured helpers (JSON/TOML/frontmatter) as whole-file: one
# conflicting key refused the entire document, so every non-conflicting
# upstream key was lost. #927 replaces that contract: a structured file is
# partially merged, a conflicting key keeps the user's value (`ours`), and the
# conflicting keys are reported by name.
#
# These are helper-level seeds because that is where the contract lives; the
# install-level path (classification, conflict report, second-upgrade
# stability) is covered by the JSON scenario in
# tests/test_upgrade_partial_convergence_920.bats, which now asserts the
# partial outcome.
#
# Run with: bats tests/test_upgrade_structured_partial_927.bats

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

setup() {
  WORK="$BATS_TEST_TMPDIR/merge"
  mkdir -p "$WORK"
}

# Print one field of the helper's JSON report line. $1 is a Python expression
# over the parsed document `d`.
report_field() {
  printf '%s\n' "$1" | tail -1 | python3 -c "
import json, sys
d = json.load(sys.stdin)
print($2)
"
}

@test "JSON partial: conflicting key kept, every other upstream key applied, no-base still refused" {
  cat > "$WORK/base.json" <<'EOF'
{"name": "base", "version": 1, "nested": {"a": 1, "b": 2}}
EOF
  cat > "$WORK/current.json" <<'EOF'
{"name": "mine", "version": 1, "nested": {"a": 1, "b": 9}, "user_only": true}
EOF
  cat > "$WORK/incoming.json" <<'EOF'
{"name": "theirs", "version": 2, "nested": {"a": 1, "b": 3}, "new_key": "up"}
EOF

  run python3 "$REPO_ROOT/installer/merge-json.py" \
    --base "$WORK/base.json" --current "$WORK/current.json" \
    --incoming "$WORK/incoming.json" --output "$WORK/out.json"
  [ "$status" -eq 0 ]

  [ "$(report_field "$output" "d['ok']")" = "True" ]
  [ "$(report_field "$output" "d['partial']")" = "True" ]
  [ "$(report_field "$output" "d['kind']")" = "structured-partial" ]
  [ "$(report_field "$output" "sorted(d['conflict_keys'])")" = "['name', 'nested.b']" ]
  [ "$(report_field "$output" "d['conflicts'][0]['resolution']")" = "ours" ]
  [ "$(report_field "$output" "d['conflicts'][0]['current']")" = "mine" ]
  [ "$(report_field "$output" "d['conflicts'][0]['incoming']")" = "theirs" ]

  python3 - "$WORK/out.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1]))
assert data["name"] == "mine", data                    # conflict kept ours
assert data["version"] == 2, data                      # only incoming changed
assert data["nested"] == {"a": 1, "b": 9}, data         # nested conflict kept ours
assert data["user_only"] is True, data                 # user-only key preserved
assert data["new_key"] == "up", data                   # upstream addition applied
PY

  # `ask` without a tty never prompts: it keeps ours and says why, still
  # writing the partially merged file.
  run python3 "$REPO_ROOT/installer/merge-json.py" \
    --base "$WORK/base.json" --current "$WORK/current.json" \
    --incoming "$WORK/incoming.json" --output "$WORK/ask.json" \
    --conflicts ask </dev/null
  [ "$status" -eq 0 ]
  [ "$(report_field "$output" "d['mode']")" = "ours" ]
  [[ "$(report_field "$output" "d['fallback']")" == *"not a tty"* ]] || return 1
  grep -q '"name": "mine"' "$WORK/ask.json"

  # The #923 no-base refusal is unchanged: without a trusted base nothing is
  # written, and every differing key is still named.
  rm -f "$WORK/no-base.json"
  run python3 "$REPO_ROOT/installer/merge-json.py" \
    --current "$WORK/current.json" --incoming "$WORK/incoming.json" \
    --output "$WORK/no-base.json"
  [ "$status" -eq 1 ]
  [ "$(report_field "$output" "d['ok']")" = "False" ]
  [ "$(report_field "$output" "d['partial']")" = "False" ]
  [ "$(report_field "$output" "d['mode']")" = "whole-file" ]
  [[ "$(report_field "$output" "sorted(d['conflict_keys'])")" == *"nested.b"* ]] || return 1
  [ ! -e "$WORK/no-base.json" ]
}

@test "JSON invalid input is refused, not guessed, while a parseable partial still merges" {
  printf '{"name": "base"}\n' > "$WORK/base.json"
  printf '{"name": "mine", "broken":\n' > "$WORK/current.json"
  printf '{"name": "theirs", "new_key": "up"}\n' > "$WORK/incoming.json"

  run python3 "$REPO_ROOT/installer/merge-json.py" \
    --base "$WORK/base.json" --current "$WORK/current.json" \
    --incoming "$WORK/incoming.json" --output "$WORK/out.json"
  [ "$status" -eq 2 ]
  [ "$(report_field "$output" "d['ok']")" = "False" ]
  [ -n "$(report_field "$output" "d['error']")" ]
  [ ! -e "$WORK/out.json" ]

  # Parsing is per input, not per run: the same conflicting keys in a
  # well-formed file still take the partial path.
  printf '{"name": "mine"}\n' > "$WORK/current.json"
  run python3 "$REPO_ROOT/installer/merge-json.py" \
    --base "$WORK/base.json" --current "$WORK/current.json" \
    --incoming "$WORK/incoming.json" --output "$WORK/out.json"
  [ "$status" -eq 0 ]
  [ "$(report_field "$output" "d['partial']")" = "True" ]
  [ "$(report_field "$output" "d['kind']")" = "structured-partial" ]
  grep -q '"new_key": "up"' "$WORK/out.json"
  grep -q '"name": "mine"' "$WORK/out.json"
}

@test "TOML partial: scalar conflict kept, other table keys applied, comments preserved" {
  cat > "$WORK/base.toml" <<'EOF'
[extend]
useDefault = true

[allowlist]
description = "base"
paths = ["a"]
EOF
  cat > "$WORK/current.toml" <<'EOF'
# user header comment
[extend]
useDefault = false
# keep this comment

[allowlist]
description = "mine"
paths = ["a"]
EOF
  cat > "$WORK/incoming.toml" <<'EOF'
[extend]
useDefault = false
extra = 1

[allowlist]
description = "upstream"
paths = ["b"]
EOF

  run python3 "$REPO_ROOT/installer/merge-toml.py" \
    --base "$WORK/base.toml" --current "$WORK/current.toml" \
    --incoming "$WORK/incoming.toml" --output "$WORK/out.toml"
  [ "$status" -eq 0 ]
  [ "$(report_field "$output" "d['kind']")" = "structured-partial" ]
  [ "$(report_field "$output" "sorted(d['conflict_keys'])")" = "['allowlist.description']" ]
  [ "$(report_field "$output" "d['conflicts'][0]['resolution']")" = "ours" ]

  # Every non-conflicting key applied, including upstream's change to the
  # same table; comments outside the conflicting key survive.
  grep -q '^extra = 1$' "$WORK/out.toml"
  grep -q '^useDefault = false$' "$WORK/out.toml"
  grep -q '^paths = \["b"\]$' "$WORK/out.toml"
  grep -q '^# user header comment$' "$WORK/out.toml"
  grep -q '^# keep this comment$' "$WORK/out.toml"
  grep -q '^description = "mine"$' "$WORK/out.toml"
  run grep -q '^description = "upstream"$' "$WORK/out.toml"
  [ "$status" -ne 0 ]

  # Rendering must never produce a document that cannot be read back.
  run python3 - "$REPO_ROOT" "$WORK/out.toml" <<'PY'
import importlib.util
import sys

repo, path = sys.argv[1:3]
spec = importlib.util.spec_from_file_location(
    "merge_toml", repo + "/installer/merge-toml.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
assert module.validate_toml(open(path).read()) == ""
PY
  [ "$status" -eq 0 ]
}

@test "TOML invalid input (unbalanced table header) is refused, not guessed" {
  printf '[extend]\nuseDefault = true\n' > "$WORK/base.toml"
  printf '[broken\nuseDefault = false\n' > "$WORK/current.toml"
  printf '[extend]\nuseDefault = false\nextra = 1\n' > "$WORK/incoming.toml"

  run python3 "$REPO_ROOT/installer/merge-toml.py" \
    --base "$WORK/base.toml" --current "$WORK/current.toml" \
    --incoming "$WORK/incoming.toml" --output "$WORK/out.toml"
  [ "$status" -eq 2 ]
  [ "$(report_field "$output" "d['ok']")" = "False" ]
  [[ "$(report_field "$output" "d['error']")" == *"invalid TOML in current"* ]] || return 1
  [ ! -e "$WORK/out.toml" ]
}

@test "frontmatter partial: conflicting key kept, new key applied, comment preserved, unparseable refused" {
  cat > "$WORK/base.md" <<'EOF'
---
name: fixture
description: base description
---
Body line.
EOF
  cat > "$WORK/current.md" <<'EOF'
---
name: fixture
description: my description
# my comment
---
Body line.
EOF
  cat > "$WORK/incoming.md" <<'EOF'
---
name: fixture
description: upstream description
tools: read
---
Body line.
EOF

  run python3 "$REPO_ROOT/installer/merge-frontmatter-markdown.py" \
    --base "$WORK/base.md" --current "$WORK/current.md" \
    --incoming "$WORK/incoming.md" --output "$WORK/out.md"
  [ "$status" -eq 0 ]
  [ "$(report_field "$output" "d['kind']")" = "structured-partial" ]
  [ "$(report_field "$output" "sorted(d['conflict_keys'])")" = "['frontmatter.description']" ]

  grep -q '^description: my description$' "$WORK/out.md"
  grep -q '^tools: read$' "$WORK/out.md"
  grep -q '^# my comment$' "$WORK/out.md"
  grep -q '^Body line.$' "$WORK/out.md"
  # The new key belongs inside the block, not after the closing delimiter.
  python3 - "$WORK/out.md" <<'PY'
import sys

text = open(sys.argv[1]).read()
head, rest = text.split("---\n", 2)[1:]
assert "tools: read" in head, text
assert rest.lstrip().startswith("Body line."), text
PY

  # A frontmatter block this tool cannot parse is still refused whole rather
  # than partially rewritten.
  printf -- '---\n  nested: y\n---\nBody line.\n' > "$WORK/bad.md"
  run python3 "$REPO_ROOT/installer/merge-frontmatter-markdown.py" \
    --base "$WORK/base.md" --current "$WORK/bad.md" \
    --incoming "$WORK/incoming.md" --output "$WORK/bad-out.md"
  [ "$status" -eq 1 ]
  [ "$(report_field "$output" "d['ok']")" = "False" ]
  [ ! -e "$WORK/bad-out.md" ]
}

@test "a second upgrade with the manifest baseline at the incoming template is stable" {
  # The installer records "what Rig would install" as the manifest baseline,
  # never the merged bytes. After a partial write, the next run therefore
  # merges the merged file against the same incoming template with the
  # incoming file as its base: it must converge cleanly and byte-identically.
  local format
  for format in json toml frontmatter; do
    case "$format" in
      json)
        printf '{"a": 1, "b": 2}\n' > "$WORK/base.$format"
        printf '{"a": 9, "b": 2}\n' > "$WORK/current.$format"
        printf '{"a": 7, "b": 2}\n' > "$WORK/incoming.$format"
        helper=merge-json.py
        ;;
      toml)
        printf '[t]\na = 1\nb = 2\n' > "$WORK/base.$format"
        printf '[t]\na = 9\nb = 2\n' > "$WORK/current.$format"
        printf '[t]\na = 7\nb = 2\n' > "$WORK/incoming.$format"
        helper=merge-toml.py
        ;;
      frontmatter)
        printf -- '---\na: 1\nb: 2\n---\nBody.\n' > "$WORK/base.$format"
        printf -- '---\na: 9\nb: 2\n---\nBody.\n' > "$WORK/current.$format"
        printf -- '---\na: 7\nb: 2\n---\nBody.\n' > "$WORK/incoming.$format"
        helper=merge-frontmatter-markdown.py
        ;;
    esac

    run python3 "$REPO_ROOT/installer/$helper" \
      --base "$WORK/base.$format" --current "$WORK/current.$format" \
      --incoming "$WORK/incoming.$format" --output "$WORK/merged.$format"
    [ "$status" -eq 0 ]
    [ "$(report_field "$output" "d['partial']")" = "True" ]

    # Round two: baseline is the incoming template, exactly what the installer
    # records in the manifest after a partial convergence.
    run python3 "$REPO_ROOT/installer/$helper" \
      --base "$WORK/incoming.$format" --current "$WORK/merged.$format" \
      --incoming "$WORK/incoming.$format" --output "$WORK/merged2.$format"
    [ "$status" -eq 0 ]
    [ "$(report_field "$output" "d['ok']")" = "True" ]
    [ "$(report_field "$output" "d['partial']")" = "False" ]
    [ "$(report_field "$output" "d['conflicts']")" = "[]" ]
    cmp -s "$WORK/merged.$format" "$WORK/merged2.$format"
  done
}

@test "TOML no trailing newline never concatenates an appended key onto the last line" {
  # Root block: current's last line has no newline.
  printf 'title = "base"' > "$WORK/base-root.toml"
  printf 'title = "mine"' > "$WORK/current-root.toml"
  printf 'title = "theirs"\nextra = 1\n' > "$WORK/incoming-root.toml"
  run python3 "$REPO_ROOT/installer/merge-toml.py" \
    --base "$WORK/base-root.toml" --current "$WORK/current-root.toml" \
    --incoming "$WORK/incoming-root.toml" --output "$WORK/out-root.toml"
  [ "$status" -eq 0 ]
  [ "$(report_field "$output" "d['kind']")" = "structured-partial" ]
  [ "$(report_field "$output" "d['conflict_keys']")" = "['__root__.title']" ]
  grep -q '^extra = 1$' "$WORK/out-root.toml"
  run grep -q 'mine"extra' "$WORK/out-root.toml"
  [ "$status" -ne 0 ]
  run python3 - "$REPO_ROOT" "$WORK/out-root.toml" <<'PY'
import importlib.util
import sys

repo, path = sys.argv[1:3]
spec = importlib.util.spec_from_file_location(
    "merge_toml", repo + "/installer/merge-toml.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
text = open(path).read()
assert module.validate_toml(text) == "", text
assert 'title = "mine"\nextra = 1\n' in text, repr(text)
PY
  [ "$status" -eq 0 ]

  # Named table: current's last line has no newline.
  printf '[t]\ntitle = "base"' > "$WORK/base-table.toml"
  printf '[t]\ntitle = "mine"' > "$WORK/current-table.toml"
  printf '[t]\ntitle = "theirs"\nextra = 1\n' > "$WORK/incoming-table.toml"
  run python3 "$REPO_ROOT/installer/merge-toml.py" \
    --base "$WORK/base-table.toml" --current "$WORK/current-table.toml" \
    --incoming "$WORK/incoming-table.toml" --output "$WORK/out-table.toml"
  [ "$status" -eq 0 ]
  [ "$(report_field "$output" "d['kind']")" = "structured-partial" ]
  run python3 - "$REPO_ROOT" "$WORK/out-table.toml" <<'PY'
import importlib.util
import sys

repo, path = sys.argv[1:3]
spec = importlib.util.spec_from_file_location(
    "merge_toml", repo + "/installer/merge-toml.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
text = open(path).read()
assert module.validate_toml(text) == "", text
assert '[t]\ntitle = "mine"\nextra = 1\n' in text, repr(text)
PY
  [ "$status" -eq 0 ]

  # Header-only block with no trailing newline: the appended key must start on
  # its own line after the header.
  printf '[t]\n' > "$WORK/base-header.toml"
  printf '[t]' > "$WORK/current-header.toml"
  printf '[t]\nextra = 1\n' > "$WORK/incoming-header.toml"
  run python3 "$REPO_ROOT/installer/merge-toml.py" \
    --base "$WORK/base-header.toml" --current "$WORK/current-header.toml" \
    --incoming "$WORK/incoming-header.toml" --output "$WORK/out-header.toml"
  [ "$status" -eq 0 ]
  run python3 - "$REPO_ROOT" "$WORK/out-header.toml" <<'PY'
import importlib.util
import sys

repo, path = sys.argv[1:3]
spec = importlib.util.spec_from_file_location(
    "merge_toml", repo + "/installer/merge-toml.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
text = open(path).read()
assert module.validate_toml(text) == "", text
assert text == "[t]\nextra = 1\n", repr(text)
PY
  [ "$status" -eq 0 ]
}

@test "TOML multi-line string may contain a table-like line (gitleaks regex fixture)" {
  # The shipped .gitleaks.toml puts regexes in a multi-line array; a pattern
  # can legally be written as a line that starts with `[name]`. It is string
  # data, not a duplicate [allowlist] table.
  cat > "$WORK/base-gitleaks.toml" <<'EOF'
[extend]
useDefault = true

[allowlist]
regexes = ["""
[allowlist]
[A-Z0-9]{20}
"""]
EOF
  cat > "$WORK/current-gitleaks.toml" <<'EOF'
[extend]
useDefault = false

[allowlist]
regexes = ["""
[allowlist]
[A-Z0-9]{20}
"""]
EOF
  cat > "$WORK/incoming-gitleaks.toml" <<'EOF'
[extend]
useDefault = false
extra = 1

[allowlist]
regexes = ["""
[allowlist]
[A-Z0-9]{20}
"""]
EOF
  run python3 "$REPO_ROOT/installer/merge-toml.py" \
    --base "$WORK/base-gitleaks.toml" --current "$WORK/current-gitleaks.toml" \
    --incoming "$WORK/incoming-gitleaks.toml" --output "$WORK/out-gitleaks.toml"
  [ "$status" -eq 0 ]
  [ "$(report_field "$output" "d['ok']")" = "True" ]
  grep -q '^\[allowlist\]$' "$WORK/out-gitleaks.toml"
  grep -q '^\[A-Z0-9\]{20}$' "$WORK/out-gitleaks.toml"
  grep -q '^extra = 1$' "$WORK/out-gitleaks.toml"
  run python3 - "$REPO_ROOT" "$WORK/out-gitleaks.toml" <<'PY'
import importlib.util
import sys

repo, path = sys.argv[1:3]
spec = importlib.util.spec_from_file_location(
    "merge_toml", repo + "/installer/merge-toml.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
text = open(path).read()
assert module.validate_toml(text) == "", text
PY
  [ "$status" -eq 0 ]
}

@test "a prose body hunk is text-partial, not structured-partial" {
  printf -- '---\nname: x\n---\none\ntwo\n' > "$WORK/base-body.md"
  printf -- '---\nname: x\n---\none\nMINE\n' > "$WORK/current-body.md"
  printf -- '---\nname: x\n---\none\nUPSTREAM\n' > "$WORK/incoming-body.md"

  run python3 "$REPO_ROOT/installer/merge-frontmatter-markdown.py" \
    --base "$WORK/base-body.md" --current "$WORK/current-body.md" \
    --incoming "$WORK/incoming-body.md" --output "$WORK/out-body.md"
  [ "$status" -eq 0 ]
  [ "$(report_field "$output" "d['partial']")" = "True" ]
  # No structured key conflicted, so the helper must not claim the
  # structured-partial kind; install.sh labels this text-partial.
  [ "$(report_field "$output" "d.get('kind')")" = "None" ]
  [ "$(report_field "$output" "d['conflicts'][0]['path']")" = "body hunk 1" ]
  grep -q '^MINE$' "$WORK/out-body.md"
}

@test "an atomic body conflict is refused, nothing written, even with a frontmatter conflict" {
  printf -- '---\nname: x\ndescription: base\n---\none\ntwo\n' > "$WORK/base-atomic.md"
  printf -- '---\nname: x\ndescription: mine\n---\none\nMINE\n' > "$WORK/current-atomic.md"
  printf -- '---\nname: x\ndescription: theirs\n---\none\nUPSTREAM\n' > "$WORK/incoming-atomic.md"

  local py empty
  py="$(command -v python3)"
  empty="$WORK/empty-bin"
  mkdir -p "$empty"
  rm -f "$WORK/out-atomic.md"
  run env PATH="$empty" "$py" "$REPO_ROOT/installer/merge-frontmatter-markdown.py" \
    --base "$WORK/base-atomic.md" --current "$WORK/current-atomic.md" \
    --incoming "$WORK/incoming-atomic.md" --output "$WORK/out-atomic.md"
  [ "$status" -eq 1 ]
  [ "$(report_field "$output" "d['ok']")" = "False" ]
  [ "$(report_field "$output" "d['mode']")" = "whole-file" ]
  [[ "$(report_field "$output" "d['reason']")" == *"no line-level merge"* ]] || return 1
  [ ! -e "$WORK/out-atomic.md" ]
}

@test "frontmatter no-base refusal names the missing base, not an unparseable block" {
  printf -- '---\nname: x\ndescription: mine\n---\nBody.\n' > "$WORK/current-nobase.md"
  printf -- '---\nname: x\ndescription: theirs\n---\nBody.\n' > "$WORK/incoming-nobase.md"

  run python3 "$REPO_ROOT/installer/merge-frontmatter-markdown.py" \
    --current "$WORK/current-nobase.md" \
    --incoming "$WORK/incoming-nobase.md" --output "$WORK/out-nobase.md"
  [ "$status" -eq 1 ]
  [ "$(report_field "$output" "d['ok']")" = "False" ]
  [ "$(report_field "$output" "d['mode']")" = "whole-file" ]
  [ "$(report_field "$output" "d['no_base']")" = "True" ]
  [[ "$(report_field "$output" "d['reason']")" == *"no trusted historical base"* ]] || return 1
  [ ! -e "$WORK/out-nobase.md" ]
}

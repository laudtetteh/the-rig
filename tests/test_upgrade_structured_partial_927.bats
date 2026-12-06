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
  [[ "$(report_field "$output" "d['fallback']")" == *"not a tty"* ]]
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
  [[ "$(report_field "$output" "sorted(d['conflict_keys'])")" == *"nested.b"* ]]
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
  [[ "$(report_field "$output" "d['error']")" == *"invalid TOML in current"* ]]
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

#!/usr/bin/env bats
#
# tests/test_command_lint.bats — Structural linting for command markdown files
#
# Run with: bats tests/test_command_lint.bats
#
# Enforces four structural invariants across every .md file in
# templates/project/.claude/commands/:
#   1. H1 first line matches "# Command: /slug"
#   2. Slug in H1 matches the filename (rig-debug.md → /rig-debug)
#   3. At least one H2 section exists
#   4. No H2 header is missing a space after "##"

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
COMMAND_DIR="$REPO_ROOT/templates/project/.claude/commands"
DECISION_CONTRACT="$REPO_ROOT/templates/project/.rig/rules/decision-prompts.md"

# ── Helpers ───────────────────────────────────────────────────────────────────

_fail_with_list() {
  local label="$1"
  shift
  printf '%s:\n' "$label"
  printf '  %s\n' "$@"
  return 1
}

# ── Tests ─────────────────────────────────────────────────────────────────────

@test "command files: H1 first line matches '# Command: /slug' format" {
  local failures=()
  for f in "$COMMAND_DIR"/*.md; do
    local first
    first="$(head -1 "$f")"
    if ! echo "$first" | grep -qE '^# Command: /[a-z-]+$'; then
      failures+=("$(basename "$f"): got '${first}'")
    fi
  done
  [ "${#failures[@]}" -eq 0 ] || _fail_with_list "Malformed H1" "${failures[@]}"
}

@test "command files: slug in H1 matches filename" {
  local failures=()
  for f in "$COMMAND_DIR"/*.md; do
    local name first slug
    name="$(basename "$f" .md)"
    first="$(head -1 "$f")"
    slug="${first#\# Command: /}"
    if [[ "$slug" != "$name" ]]; then
      failures+=("$(basename "$f"): expected /${name}, H1 says /${slug}")
    fi
  done
  [ "${#failures[@]}" -eq 0 ] || _fail_with_list "Slug mismatch" "${failures[@]}"
}

@test "command files: all files have at least one H2 section" {
  local failures=()
  for f in "$COMMAND_DIR"/*.md; do
    if ! grep -q "^## " "$f"; then
      failures+=("$(basename "$f")")
    fi
  done
  [ "${#failures[@]}" -eq 0 ] || _fail_with_list "Missing H2 section" "${failures[@]}"
}

@test "command files: no H2 header missing space after '##'" {
  local failures=()
  for f in "$COMMAND_DIR"/*.md; do
    # Matches ## at line start followed by a char that is not # or space.
    # This catches "##Foo" but not "### Foo" (H3) or "## Foo" (valid H2).
    if grep -qE '^##[^# ]' "$f"; then
      failures+=("$(basename "$f")")
    fi
  done
  [ "${#failures[@]}" -eq 0 ] || _fail_with_list "H2 missing space after ##" "${failures[@]}"
}

# ── Provider marker blocks ────────────────────────────────────────────────────
#
# `rig:claude-target-only` blocks gate which `.claude/commands/...` references
# the provider transforms leave alone. Pairing is checked here with a parser of
# its own — two passes, fence spans then a marker stack — so a bug in the
# transform's parser cannot hide an invalid block from this guardrail.

check_marker_blocks() {
  python3 - "$1" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
start = "<!-- rig:claude-target-only:start -->"
end = "<!-- rig:claude-target-only:end -->"
token = "rig:claude-target-only:"
fence = re.compile(r"^ {0,3}(`{3,}|~{3,})")

failures = []
for path in sorted(root.glob("*.md")):
    lines = path.read_text(encoding="utf-8").splitlines()

    # Pass 1: every line that belongs to a fenced block, including markers.
    # A fence still open at EOF means every marker after it was read as
    # example text, so the caller must fail closed here too.
    fenced = set()
    open_fence = None
    open_fence_at = None
    for number, line in enumerate(lines, 1):
        match = fence.match(line)
        if open_fence is not None:
            fenced.add(number)
            if (match is not None and match.group(1)[0] == open_fence[0]
                    and len(match.group(1)) >= len(open_fence)):
                open_fence = None
                open_fence_at = None
        elif match is not None:
            fenced.add(number)
            open_fence = match.group(1)
            open_fence_at = number

    if open_fence is not None:
        failures.append(
            f"{path.name}:{open_fence_at}: code fence is never closed")

    # Pass 2: markers outside fences. A start while a block is open is a nest.
    open_starts = []
    for number, line in enumerate(lines, 1):
        if number in fenced:
            continue
        stripped = line.strip()
        if stripped == start:
            if open_starts:
                failures.append(
                    f"{path.name}:{number}: nested block (start at line {open_starts[-1]})")
            open_starts.append(number)
        elif stripped == end:
            if not open_starts:
                failures.append(f"{path.name}:{number}: end without a start")
            else:
                open_starts.pop()
        elif token in line:
            failures.append(f"{path.name}:{number}: marker is not on its own line")
    for number in open_starts:
        failures.append(f"{path.name}:{number}: start is never closed")

if failures:
    print("\n".join(failures))
    raise SystemExit(1)
PY
}

@test "command files: provider marker blocks are balanced, unnested, and fence-aware" {
  run check_marker_blocks "$COMMAND_DIR"
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "provider marker guardrail detects each malformed seed independently" {
  local bad="$BATS_TEST_TMPDIR/marker-seeds"
  mkdir -p "$bad"
  printf '%s\n' '<!-- rig:claude-target-only:start -->' \
    'unclosed' > "$bad/unbalanced-start.md"
  printf '%s\n' 'unclosed' \
    '<!-- rig:claude-target-only:end -->' > "$bad/unbalanced-end.md"
  printf '%s\n' '<!-- rig:claude-target-only:start -->' \
    '<!-- rig:claude-target-only:start -->' \
    '<!-- rig:claude-target-only:end -->' > "$bad/nested.md"
  printf '%s\n' 'text <!-- rig:claude-target-only:start -->' \
    '<!-- rig:claude-target-only:end -->' > "$bad/inline.md"
  printf '%s\n' '```markdown' \
    '<!-- rig:claude-target-only:start -->' \
    '```' \
    'a .claude/commands/rig-ship.md mention after a fenced example' > "$bad/fenced.md"
  # An unterminated fence above a genuine block: the block must not be read as
  # documentation, so the guardrail names the line where the fence opened.
  printf '%s\n' '```markdown' \
    '<!-- rig:claude-target-only:start -->' \
    'Protected: `.claude/commands/rig-ship.md`' > "$bad/unterminated-fence.md"

  run check_marker_blocks "$bad"
  [ "$status" -ne 0 ]
  local expected
  for expected in unbalanced-start unbalanced-end nested inline unterminated-fence; do
    [[ "$output" == *"$expected.md"* ]] || return 1
  done
  [[ "$output" == *"unterminated-fence.md:1: code fence is never closed"* ]] || return 1
  [ "${#lines[@]}" -ge 5 ]
  [[ "$output" != *"fenced.md"* ]] || return 1

  rm -rf "$bad"
  mkdir -p "$bad"
  cp "$COMMAND_DIR/rig-self-upgrade.md" "$bad/"
  run check_marker_blocks "$bad"
  [ "$status" -eq 0 ]
}

@test "provider marker guardrail checks fence balance even without markers" {
  local bad="$BATS_TEST_TMPDIR/fence-only"
  mkdir -p "$bad"
  printf '%s\n' '# Command: /rig-fixture' '## Notes' '```markdown' \
    'an example that never closes' > "$bad/open-fence.md"
  run check_marker_blocks "$bad"
  [ "$status" -ne 0 ]
  [ "$output" = "open-fence.md:3: code fence is never closed" ]
}

# ── Global manifest parsing guard (#872) ──────────────────────────────────────
#
# The global install manifest (.rig-global-manifest) is a text manifest of
# SHA256 lines; the installed version lives in the .rig-global-manifest.json
# sidecar written by write_manifest_metadata(). JSON-parsing the text manifest
# is the bug fixed in #865/#872, so this guard fails closed on it.

check_global_manifest_parses() {
  python3 - "$1" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
json_call = re.compile(r"\bjson\.loads?\s*\(")
fence = re.compile(r"^ {0,3}(`{3,}|~{3,})")
assignment = re.compile(r"^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$")
text_manifest = ".rig-global-manifest"
sidecar_marker = ".rig-global-manifest.json"
# Any `<var>.json` derivation proves the sidecar is consulted.
sidecar_derivation = re.compile(r"[A-Za-z0-9_}]\.json\b")

failures = []


def blocks_of(lines):
    out, current, start = [], None, None
    for number, line in enumerate(lines, 1):
        if current is None:
            if fence.match(line):
                current, start = [], number
        elif fence.match(line):
            out.append((start, current))
            current = None
        else:
            current.append(line)
    if current is not None:
        out.append((start, current))
    return out


def resolve(expr, assignments, seen=()):
    expr = expr.strip().strip("\"'")
    match = re.fullmatch(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?", expr)
    if match and match.group(1) in assignments and match.group(1) not in seen:
        return resolve(assignments[match.group(1)], assignments, seen + (match.group(1),))
    return expr


for path in sorted(root.glob("*.md")):
    for start, block in blocks_of(path.read_text(encoding="utf-8").splitlines()):
        body = "\n".join(block)
        if text_manifest not in body or not json_call.search(body):
            continue
        assignments = {}
        for line in block:
            match = assignment.match(line)
            if match:
                assignments[match.group(1)] = match.group(2).strip()

        # (1) A text-manifest path fed to a JSON parse — directly or through a
        # variable — is a violation even when a sidecar is also present.
        parsed = []
        for match in re.finditer(r"json\.loads?\s*\(\s*open\s*\(\s*([^)]*)\)", body):
            parsed.append(match.group(1))
        for match in re.finditer(
                r"with\s+open\s*\(\s*([^)]*)\)\s+as\s+([A-Za-z_][A-Za-z0-9_]*)", body):
            handle = match.group(2)
            if re.search(r"json\.loads?\s*\(\s*" + re.escape(handle) + r"\b", body):
                parsed.append(match.group(1))
        for match in re.finditer(r"json\.loads?\s*\(\s*[\"']([^\"']*)[\"']", body):
            parsed.append(match.group(1))
        violation = None
        for expr in parsed:
            resolved = resolve(expr, assignments)
            if text_manifest in resolved and sidecar_marker not in resolved \
                    and not resolved.endswith(".json"):
                violation = resolved
                break
        if violation:
            failures.append(
                f"{path.name}:{start}: JSON parse on text manifest ({violation})")
            continue

        # (2) A JSON parse that never derives a `.json` sidecar has no way to
        # read the version metadata, so the block is still the pre-fix shape.
        if not sidecar_derivation.search(body) and sidecar_marker not in body:
            failures.append(
                f"{path.name}:{start}: JSON parse without the .json sidecar")

if failures:
    print("\n".join(dict.fromkeys(failures)))
    raise SystemExit(1)
PY
}

@test "command files never JSON-parse the text global manifest" {
  run check_global_manifest_parses "$COMMAND_DIR"
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "global manifest parse guard fails on the pre-fix shape and passes after" {
  local bad="$BATS_TEST_TMPDIR/text-manifest-seeds"
  mkdir -p "$bad"

  # The exact pre-fix shape (#872): text manifests handed to a JSON parse and
  # no `.json` sidecar anywhere in the block.
  printf '%s\n' '# Command: /rig-fixture' '## Step' '```bash' \
    'python3 - "$CLAUDE_CONFIG_ROOT/.rig-global-manifest" "$CODEX_GLOBAL_ROOT/.rig-global-manifest" <<'"'"'PY'"'"'' \
    'import json' 'import sys' 'for path in sys.argv[1:]:' \
    '    with open(path) as handle:' \
    '        entries = json.load(handle).get("entries", {})' \
    '    print(path + ": ok")' 'PY' '```' > "$bad/pre-fix.md"

  # A direct parse reintroduced beside a sidecar derivation: rule 1 must catch
  # it even though the sidecar is mentioned.
  printf '%s\n' '# Command: /rig-fixture2' '## Step' '```bash' \
    'CLAUDE_MANIFEST="$HOME/.claude/.rig-global-manifest"' \
    'printf "%s\\n" "$CLAUDE_MANIFEST.json"' \
    'python3 - "$CLAUDE_MANIFEST" <<'"'"'PY'"'"'' \
    'import json, sys' \
    'print(json.load(open("$CLAUDE_MANIFEST")).get("entries", {}))' \
    'PY' '```' > "$bad/direct.md"

  run check_global_manifest_parses "$bad"
  [ "$status" -ne 0 ]
  [[ "$output" == *"pre-fix.md"* ]] || return 1
  [[ "$output" == *"direct.md"* ]] || return 1

  # The fix itself passes: rig-loose-ends and rig-self-upgrade read the sidecar.
  run check_global_manifest_parses "$COMMAND_DIR"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# ── rig-loose-ends global-layer version (#872) ────────────────────────────────────

# Extract the global-layer bash block from rig-loose-ends.md into $1.
extract_sweep_global_block() {
  python3 - "$COMMAND_DIR/rig-loose-ends.md" "$1" <<'PY'
from pathlib import Path
import sys

blocks, current = [], None
for line in Path(sys.argv[1]).read_text(encoding="utf-8").splitlines():
    if current is None and line.strip().startswith("```bash"):
        current = []
    elif current is not None and line.strip().startswith("```"):
        blocks.append("\n".join(current))
        current = None
    elif current is not None:
        current.append(line)
for block in blocks:
    if "not installed (no global manifest" in block:
        Path(sys.argv[2]).write_text(block + "\n", encoding="utf-8")
        break
else:
    raise SystemExit("global-layer block not found")
PY
}

write_sidecar() {
  local root="$1" version="$2"
  mkdir -p "$root"
  printf '# The Rig global manifest\n' > "$root/.rig-global-manifest"
  cat > "$root/.rig-global-manifest.json" <<EOF
{"schema_version": 1, "entries": {
  "CLAUDE.md": {"installer_version": "$version", "base_revision": "$version"}
}}
EOF
}

@test "rig-loose-ends global layer: a default install reports the sidecar version" {
  local home="$BATS_TEST_TMPDIR/home-default" block="$BATS_TEST_TMPDIR/sweep-default.sh"
  mkdir -p "$home"
  write_sidecar "$home/.claude" "1.16.0"
  extract_sweep_global_block "$block"

  run env HOME="$home" CLAUDE_CONFIG_DIR= CODEX_HOME= /bin/bash "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$home/.claude/.rig-global-manifest: 1.16.0"* ]] || return 1
  [[ "$output" == *"$home/.agents/.rig-global-manifest: not installed"* ]] || return 1
}

@test "rig-loose-ends global layer: a relocated CLAUDE_CONFIG_DIR reports its layer and version" {
  local home="$BATS_TEST_TMPDIR/home-relocated" root="$BATS_TEST_TMPDIR/claude-config"
  local block="$BATS_TEST_TMPDIR/sweep-relocated.sh"
  mkdir -p "$home"
  write_sidecar "$root" "1.17.0"
  extract_sweep_global_block "$block"

  run env HOME="$home" CLAUDE_CONFIG_DIR="$root" CODEX_HOME= /bin/bash "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$root/.rig-global-manifest: 1.17.0"* ]] || return 1

  # A relocated root with only the legacy layer still reports that layer.
  rm -f "$root/.rig-global-manifest" "$root/.rig-global-manifest.json"
  write_sidecar "$home/.claude" "1.18.0"
  run env HOME="$home" CLAUDE_CONFIG_DIR="$root" CODEX_HOME= /bin/bash "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$home/.claude/.rig-global-manifest: 1.18.0"* ]] || return 1
}

@test "rig-loose-ends global layer: a genuinely absent layer says not installed" {
  local home="$BATS_TEST_TMPDIR/home-absent" block="$BATS_TEST_TMPDIR/sweep-absent.sh"
  mkdir -p "$home"
  extract_sweep_global_block "$block"

  run env HOME="$home" CLAUDE_CONFIG_DIR= CODEX_HOME= /bin/bash "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$home/.claude/.rig-global-manifest: not installed"* ]] || return 1
  [[ "$output" == *"$home/.agents/.rig-global-manifest: not installed"* ]] || return 1
  [[ "$output" != *": unknown"* ]] || return 1
}

@test "rig-loose-ends global layer: a corrupt sidecar says unknown, never not installed" {
  local home="$BATS_TEST_TMPDIR/home-corrupt" block="$BATS_TEST_TMPDIR/sweep-corrupt.sh"
  mkdir -p "$home/.claude"
  printf '# The Rig global manifest\n' > "$home/.claude/.rig-global-manifest"
  printf 'this is not json\n' > "$home/.claude/.rig-global-manifest.json"
  extract_sweep_global_block "$block"

  run env HOME="$home" CLAUDE_CONFIG_DIR= CODEX_HOME= /bin/bash "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$home/.claude/.rig-global-manifest: unknown (text or unreadable manifest"* ]] || return 1
  [[ "$output" != *"$home/.claude/.rig-global-manifest: not installed"* ]] || return 1
}

@test "generated Codex and OpenCode rig-loose-ends carry the sidecar read" {
  local codex="$BATS_TEST_TMPDIR/sweep-codex" opencode="$BATS_TEST_TMPDIR/sweep-opencode"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$codex" --base-branch main "$COMMAND_DIR/rig-loose-ends.md"
  [ "$status" -eq 0 ]
  grep -Fq 'CLAUDE_SIDECAR="$CLAUDE_MANIFEST.json"' \
    "$codex/rig-loose-ends/references/command.md"

  run env PYTHONPATH="$REPO_ROOT/installer" python3 \
    "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$opencode" --base-branch main "$COMMAND_DIR/rig-loose-ends.md"
  [ "$status" -eq 0 ]
  grep -Fq 'CLAUDE_SIDECAR="$CLAUDE_MANIFEST.json"' "$opencode/rig-loose-ends.md"
}

# ── wrap / post-merge behavior spec ───────────────────────────────────────────

@test "wrap.md: contains Wrap report step section" {
  grep -q "## Wrap report step" "$COMMAND_DIR/rig-session-end.md"
}

@test "wrap checkpoint has an explicit exact-active route that stops before finalization" {
  run python3 - "$COMMAND_DIR/rig-session-end.md" <<'PY'
import pathlib, sys
s = pathlib.Path(sys.argv[1]).read_text()
route = s[s.index('## Checkpoint route'):s.index('> **RIG_DIR resolution:**')]
for required in ('/rig-session-end --checkpoint', 'confidence: exact', 'state: active',
                 'Checkpoint report', 'before changing any file',
                 'memory workflow-lock acquire --owner-anchor',
                 'memory write-snapshot', 'memory workflow-lock release --token',
                 '**Stop here.**', 'A later ordinary `/rig-session-end`'):
    assert required in route, required
assert route.index('Checkpoint report') < route.index('memory workflow-lock acquire') < route.index('memory write-snapshot') < route.index('memory workflow-lock release') < route.index('**Stop here.**')
for skipped in ('obligation clear', 'session completion', 'transcript pruning',
                'permission scan', 'PR freshness'):
    assert skipped in route[route.index('**Stop here.**'):], skipped
assert 'do not prompt for a commit' in route
assert 'If it is unresolved, ended, ambiguous, or unsafe' in route
PY
  [ "$status" -eq 0 ]
}

@test "wrap.md: Wrap report step defines collection phase and report format" {
  grep -q "Collection phase" "$COMMAND_DIR/rig-session-end.md"
  grep -q "This session" "$COMMAND_DIR/rig-session-end.md"
  grep -q "Wrap report —" "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'Codex `$rig-session-end` skill' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'Session: unresolved — no final session-file write performed' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq '**Final session name:**' "$COMMAND_DIR/rig-session-end.md"
}

@test "wrap.md: combined-task wrap report is final response" {
  grep -Fq 'multiple actions and an argument-free final wrap' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'turn must be the Wrap report' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'Do not end with an implementation report after a requested final wrap' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'Checkpoint report and saved-handoff result' "$COMMAND_DIR/rig-session-end.md"
}

@test "generated Codex wrap reference preserves the explicit checkpoint route" {
  local generated="$BATS_TEST_TMPDIR/generated"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$generated" --base-branch main "$COMMAND_DIR/rig-session-end.md"
  [ "$status" -eq 0 ]
  [ -f "$generated/rig-session-end/SKILL.md" ]
  grep -Fq '$rig-session-end --checkpoint' "$generated/rig-session-end/references/command.md"
  grep -Fq '## Checkpoint route — preserve the exact active session' "$generated/rig-session-end/references/command.md"
  grep -Fq 'checkpoint_verify_snapshot_identity' "$generated/rig-session-end/references/command.md"
}

@test "wrap.md: documents project-only scope and unresolved-session degraded mode" {
  grep -Fq '**Scope:** wrapping [project name] only' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'Cross-project work' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'run `/rig-post-merge` first' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'degraded mode' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'fabricate a' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'session UUID' "$COMMAND_DIR/rig-session-end.md"
}

@test "wrap.md: PROGRESS.md trim executes automatically — no confirmation gate" {
  # Must NOT contain the old 'Trim now?' prompt
  if grep -q "Trim now?" "$COMMAND_DIR/rig-session-end.md"; then return 1; fi
}

@test "wrap.md: ERRORS.md logging infers from context — no 'ask' prompt" {
  # Must NOT ask the user whether anything unexpected happened
  if grep -q "Did anything unexpected" "$COMMAND_DIR/rig-session-end.md"; then return 1; fi
}

@test "wrap.md: trim steps reference Wrap report — not standalone confirmations" {
  grep -q "note in the Wrap report" "$COMMAND_DIR/rig-session-end.md"
}

@test "post-merge.md: contains Post-merge report step section" {
  grep -q "## Post-merge report step" "$COMMAND_DIR/rig-post-merge.md"
}

@test "post-merge.md: Post-merge report step defines collection and report format" {
  grep -q "Collection phase" "$COMMAND_DIR/rig-post-merge.md"
  grep -q "Post-merge report —" "$COMMAND_DIR/rig-post-merge.md"
  grep -Fq 'Codex `$rig-post-merge` skill' "$COMMAND_DIR/rig-post-merge.md"
  grep -Fq 'Post-merge report — skipped' "$COMMAND_DIR/rig-post-merge.md"
  grep -Fq '**Final session name:**' "$COMMAND_DIR/rig-post-merge.md"
}

@test "post-merge.md: documents project-only scope and unresolved-session degraded mode" {
  grep -Fq '**Scope:** post-merge for [project name] only' "$COMMAND_DIR/rig-post-merge.md"
  grep -Fq 'Cross-project work' "$COMMAND_DIR/rig-post-merge.md"
  grep -Fq 'run `/rig-post-merge` for the merged project first, then run' "$COMMAND_DIR/rig-post-merge.md"
  grep -Fq 'In degraded mode for `not_found` or `ended_record`' "$COMMAND_DIR/rig-post-merge.md"
  grep -Fq 'do not fabricate a' "$COMMAND_DIR/rig-post-merge.md"
  grep -Fq 'session UUID' "$COMMAND_DIR/rig-post-merge.md"
}

@test "post-merge.md: executes POST_MERGE_WORKFLOW automatically after report" {
  grep -q "execute POST_MERGE_WORKFLOW steps" "$COMMAND_DIR/rig-post-merge.md"
}

@test "session naming commands share compact-safe evidence model" {
  local rule="$REPO_ROOT/templates/project/.rig/rules/session-naming.md" file
  # The compact-safe evidence contract lives in the shared rule; each caller
  # delegates to it instead of restating the guarantees inline (#1041).
  grep -Fq 'work completed before compaction' "$rule"
  grep -Fq 'snapshots, unrelated checkpoints' "$rule"
  grep -Fq 'validated `kind=continuation` parent' "$rule"
  for file in rig-session-name rig-session-end rig-post-merge; do
    grep -Fq '$RIG_DIR/rules/session-naming.md' "$COMMAND_DIR/$file.md"
    grep -Fq 'session-name suggest --json' "$COMMAND_DIR/$file.md"
    grep -Fq 'Session naming stopped:' "$COMMAND_DIR/$file.md"
  done
}

@test "rig-self-upgrade.md: --version separates installed layers from installer checkout" {
  grep -Fq 'GLOBAL_MANIFEST="$CLAUDE_CONFIG_ROOT/.rig-global-manifest"' "$COMMAND_DIR/rig-self-upgrade.md"
  # The version metadata lives in the .rig-global-manifest.json sidecar written
  # by write_manifest_metadata(); the text manifest is a hash list with no
  # version header. Reading the sidecar is deliberate and required (#865) —
  # this test previously asserted the opposite and locked in the bug.
  grep -Fq 'GLOBAL_MANIFEST_JSON="$GLOBAL_MANIFEST.json"' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'with open(sidecar) as fh:' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'print("not installed")' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'GLOBAL_LAYER_VERSION' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'INSTALLER_CHECKOUT="${RIG_INSTALLER_SRC:-}"' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'INSTALLER_BRANCH=$(git -C "$INSTALLER_CHECKOUT" rev-parse --abbrev-ref HEAD' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'INSTALLER_DIRTY="clean"' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'INSTALLER_DIRTY="dirty"' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'Global installed layer:' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'Preferred installer checkout:' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq '($INSTALLER_CHECKOUT, branch: $INSTALLER_BRANCH, state: $INSTALLER_DIRTY' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'global installed layer is at `$GLOBAL_LAYER_VERSION`' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'Installer checkout is at `$INSTALLER_VERSION` but latest release is `$GITHUB_VERSION`' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'Update the selected checkout' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 're-run `/rig-self-upgrade --version`' "$COMMAND_DIR/rig-self-upgrade.md"
}

@test "wrap and post-merge stop on external Rig memory permission failure" {
  for command in rig-session-end rig-post-merge; do
    grep -Fq 'Unable to write Rig memory lock' "$COMMAND_DIR/$command.md"
    grep -Fq 'Operation not permitted' "$COMMAND_DIR/$command.md"
    grep -Fq 'request scoped write approval for $RIG_DIR' "$COMMAND_DIR/$command.md"
    grep -Fq 'No further memory writes were attempted.' "$COMMAND_DIR/$command.md"
  done
}

@test "task uses the fixed PROGRESS anchor and run defers completion to post-merge" {
  grep -q 'immediately after the `## Format`' "$COMMAND_DIR/rig-task.md"
  grep -q "Never anchor the insertion to the" "$COMMAND_DIR/rig-task.md"
  grep -q "own prior PROGRESS edit from the same" "$COMMAND_DIR/rig-task.md"
  grep -Fq '/rig-post-merge` owns the single active-to-done move' "$COMMAND_DIR/rig-execute.md"
}

@test "rig-help baseline deny patterns match shipped settings.json" {
  grep -Fq '`rm -rf *`, `git push --force*`, `git push -f*`' "$COMMAND_DIR/rig-help.md"

  run grep -Eq 'DROP TABLE|TRUNCATE' "$COMMAND_DIR/rig-help.md"
  [ "$status" -ne 0 ]
}

@test "rig-help lists every shipped command and only documented sprint selection" {
  run python3 - "$COMMAND_DIR" <<'PY'
from pathlib import Path
import re
import sys

commands = Path(sys.argv[1])
help_text = (commands / "rig-help.md").read_text()
listed = set(re.findall(r"^\| `/([a-z-]+)(?: <[^`]+>)?` \|", help_text, re.M))
shipped = {path.stem for path in commands.glob("*.md")}
assert shipped <= listed, f"missing commands: {sorted(shipped - listed)}"
row = next(line for line in help_text.splitlines() if line.startswith("| `/rig-sprint` |"))
assert "--issues" not in row
for term in ("issue refs", "--all", "audit-only", "plan-only", "repair-and-plan", "resume"):
    assert term in row, term
PY
  [ "$status" -eq 0 ]
}

@test "post-merge summary specifies an input for snapshot writing" {
  run python3 - "$COMMAND_DIR/rig-post-merge.md" <<'PY'
from pathlib import Path
import sys

text = Path(sys.argv[1]).read_text()
summary = text.split("### Execution", 1)[1].split("All steps execute automatically", 1)[0]
line = next(line for line in summary.splitlines() if "memory write-snapshot" in line)
assert "--file" in line or "--stdin" in line, line
assert "--shared-only" in line
assert '"$SNAP_DRAFT"' in line, line
assert 'SNAP_DRAFT="$RIG_DIR/memory/.snapshot-draft-' in text
PY
  [ "$status" -eq 0 ]
}

@test "rig-self-feedback.md: quick-add mode uses structured memory helper" {
  grep -Fq '/rig-self-feedback --add "short title"' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq '## Quick-add mode (`--add`)' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq 'memory append-gap' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq -- '--scope "$SCOPE"' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq 'Do not mark the entry' "$COMMAND_DIR/rig-self-feedback.md"
}

@test "rig-self-feedback.md: triage mode delegates to validated workflow" {
  grep -Fq '/rig-self-feedback --triage' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq '## Triage mode (`--triage`)' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq '$RIG_DIR/processes/RIG_GAPS_TRIAGE.md' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq 'file-new' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq 'covered-open' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq 'covered-closed/stale' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq 'project-local' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq 'needs-more-evidence' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq 'separate explicit mutation approval' "$COMMAND_DIR/rig-self-feedback.md"
}

@test "new-task workflow uses shipped GitHub issue field for batches" {
  local process="$REPO_ROOT/templates/project/.rig/processes/NEW_TASK_WORKFLOW.md"
  local task="$REPO_ROOT/templates/project/.rig/tasks/backlog/TASK_example.md"
  grep -Fq '**GitHub issue**: #[N]' "$task"
  grep -Fq 'for GitHub projects `**GitHub issue**: [ref]`' "$process"
  grep -Fq 'for GitHub projects `**GitHub issue**: #N, #M`' "$process"
  if grep -Fq '**Issue**:' "$process"; then return 1; fi
}

@test "shipped tracker mutation examples require nearby exact action approval" {
  run python3 - "$REPO_ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1]) / "templates/project"
paths = list((root / ".claude/commands").glob("*.md"))
paths += list((root / ".rig/processes").glob("*.md"))
paths += list((root / ".rig/rules").glob("*.md"))
mutation = re.compile(r"\bgh\s+(?:issue\s+(?:create|edit|comment)|label\s+create|pr\s+comment|pr\s+edit\b[^\n]*--add-label)\b")
for command in ("gh issue create", "gh issue edit", "gh issue comment",
                "gh label create", "gh pr comment", "gh pr edit 1 --add-label bug"):
    assert mutation.search(command), command
assert not mutation.search("gh issue view 42")

def unguarded(lines):
    violations = []
    fence_start = None
    for index, line in enumerate(lines):
        if line.lstrip().startswith("```"):
            fence_start = index if fence_start is None else None
            continue
        if fence_start is None:
            continue
        label_assignment = bool(re.search(r"\bgh\s+pr\s+create\b", line)
                                and "--label" in "\n".join(lines[index:index + 15]).split("```")[0])
        if not mutation.search(line) and not label_assignment:
            continue
        context = " ".join(lines[max(0, fence_start - 16):fence_start]).lower()
        context = re.sub(r"\s+", " ", context)
        if "exact tracker write approval" not in context:
            violations.append((index + 1, line.strip()))
    return violations

for command in ("gh issue create", "gh issue edit", "gh issue comment",
                "gh label create", "gh pr comment", "gh pr edit 1 --add-label bug",
                "gh pr create --label bug"):
    assert unguarded(["```bash", command, "```"]), command
    assert not unguarded(["Exact tracker write approval: show and ask first.",
                          "```bash", command, "```"]), command

violations = []
for path in paths:
    for number, line in unguarded(path.read_text().splitlines()):
        violations.append(f"{path.relative_to(root)}:{number}: {line}")
assert not violations, "Unguarded tracker mutation examples:\n" + "\n".join(violations)
PY
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
  [ "$status" -eq 0 ]
}

@test "generated Codex task ship and rig-self-feedback retain tracker approval gates" {
  local generated="$BATS_TEST_TMPDIR/tracker-skills"
  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$generated" --base-branch main \
    "$COMMAND_DIR/rig-task.md" "$COMMAND_DIR/rig-ship.md" "$COMMAND_DIR/rig-self-feedback.md"
  [ "$status" -eq 0 ]
  for command in rig-task rig-ship rig-self-feedback; do
    [ -f "$generated/$command/references/command.md" ]
    grep -Fq 'Exact tracker write approval' "$generated/$command/references/command.md"
  done
}

@test "global and project policies require approval for each tracker write" {
  grep -Fq 'Require exact approval before every external tracker write' \
    "$REPO_ROOT/templates/global/CLAUDE.md"
  grep -Fq 'For a batch, repeat the' \
    "$REPO_ROOT/templates/project/.rig/rules/security.md"
  grep -Fq 'files it only after the user approves that individual write' \
    "$REPO_ROOT/templates/project/CLAUDE.md"
  grep -Fq 'Existing installations may retain a user-owned' \
    "$REPO_ROOT/docs/customizing.md"
}

@test "rig-self-feedback triage process names collect without provider invocation syntax" {
  local process="$REPO_ROOT/templates/project/.rig/processes/RIG_GAPS_TRIAGE.md"
  grep -Fq 'Run the `rig-self-feedback --collect` adapter for the active provider first' "$process"
  if grep -Eq '(^|[^A-Za-z0-9_./-])/(rig-self-feedback|[$]rig-self-feedback)' "$process"; then return 1; fi
}

@test "rig-execute.md surfaces scaffold generator refusals and verifies expected files" {
  grep -Fq "### Step 2 — Execute tasks in queue order" "$COMMAND_DIR/rig-execute.md"
  grep -Fq "Guard scaffold generators" "$COMMAND_DIR/rig-execute.md"
  grep -Fq "Capture the command exit status and read both stdout and stderr" "$COMMAND_DIR/rig-execute.md"
  grep -Fq "non-empty directory" "$COMMAND_DIR/rig-execute.md"
  grep -Fq "verify every expected file or directory exists" "$COMMAND_DIR/rig-execute.md"
  grep -Fq "Do not report the scaffold as" "$COMMAND_DIR/rig-execute.md"
}

@test "docs index convention is wired into feature doc commands" {
  grep -Fq 'docs/INDEX.md' "$COMMAND_DIR/rig-doc-list.md"
  grep -Fq 'runbooks/' "$COMMAND_DIR/rig-doc-list.md"
  grep -Fq 'reports/' "$COMMAND_DIR/rig-doc-list.md"
  grep -Fq 'spikes/' "$COMMAND_DIR/rig-doc-list.md"
  grep -Fq 'agent-ops/' "$COMMAND_DIR/rig-doc-list.md"
  grep -Fq 'not a catch-all bucket' "$COMMAND_DIR/rig-doc-list.md"
  grep -Fq 'docs/INDEX.md' "$COMMAND_DIR/rig-doc-write.md"
  grep -Fq 'Use this command only for product or business feature traces' "$COMMAND_DIR/rig-doc-write.md"
  grep -Fq 'docs/INDEX.md' "$COMMAND_DIR/rig-doc-refresh.md"
  grep -Fq 'docs/INDEX.md' "$COMMAND_DIR/rig-help.md"
  # Feature docs belong in the project repository. The one deliberate Rig-docs
  # exception is the retained-helper store (#611): reviewed helper bytes live
  # under $RIG_DIR/docs/helpers/ and are indexed there.
  run python3 - "$COMMAND_DIR" <<'PY'
from pathlib import Path
import sys

violations = []
for path in sorted(Path(sys.argv[1]).glob("*.md")):
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        start = 0
        while True:
            index = line.find("$RIG_DIR/docs", start)
            if index < 0:
                break
            if not line[index:].startswith("$RIG_DIR/docs/helpers"):
                violations.append(f"{path.name}:{number}: {line.strip()}")
                break
            start = index + len("$RIG_DIR/docs")
if violations:
    print("\n".join(violations))
    raise SystemExit(1)
PY
  [ "$status" -eq 0 ]
}

@test "rig-handoff preserves separate explicit consent gates" {
  grep -Fq 'only after the user explicitly agrees' "$COMMAND_DIR/rig-handoff.md"
  grep -Fq 'ask separately before running `/rig-session-end`' "$COMMAND_DIR/rig-handoff.md"
  grep -Fq 'Run it only after the user explicitly agrees' "$COMMAND_DIR/rig-handoff.md"
}

@test "rig-self-upgrade commands: every installer pull targets the installer checkout (#663)" {
  local f
  for f in "$COMMAND_DIR/rig-self-upgrade.md" \
           "$REPO_ROOT/templates/project/.rig/processes/UPGRADE_WORKFLOW.md" \
           "$REPO_ROOT/templates/global/commands/rig-self-upgrade.md"; do
    run grep -nE '&& git pull|^ *git pull' "$f"
    [ "$status" -ne 0 ] || { echo "bare git pull in $f: $output"; return 1; }
  done
  grep -Fq 'git -C "$INSTALLER_SRC" pull --ff-only origin main' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'git -C "$INSTALLER_SRC" pull --ff-only origin main' "$REPO_ROOT/templates/project/.rig/processes/UPGRADE_WORKFLOW.md"
}

@test "rig-self-upgrade commands: no force-add, sed manifest splice, mapfile, or hook clobber (#663)" {
  local f
  for f in "$COMMAND_DIR/rig-self-upgrade.md" \
           "$REPO_ROOT/templates/project/.rig/processes/UPGRADE_WORKFLOW.md"; do
    run grep -nE 'git add -f \.|sed -i .*\$rel|mapfile -d|cp "\$tpl" "\$dest"' "$f"
    [ "$status" -ne 0 ] || { echo "forbidden pattern in $f: $output"; return 1; }
  done
}

@test "rig-self-upgrade commands: .rigpath is read verbatim, never whitespace-stripped (#663)" {
  local f
  for f in "$COMMAND_DIR/rig-self-upgrade.md" \
           "$REPO_ROOT/templates/project/.rig/processes/UPGRADE_WORKFLOW.md"; do
    run grep -nE "tr -d '\[:space:\]' < [^|]*rigpath" "$f"
    [ "$status" -ne 0 ] || { echo "whitespace-stripping .rigpath read in $f: $output"; return 1; }
  done
}

@test "rig-self-upgrade.md: tracking detection mirrors install.sh rules (#663)" {
  grep -Fq '"$HOME/.rig/projects/"*' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'TRACKING="local"' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'TRACKING_ARGS+=(--rig-dir "$RIG_DIR")' "$COMMAND_DIR/rig-self-upgrade.md"
  run grep -F 'if [[ -d "$REPO/.husky" ]]; then TRACKING="external"' "$COMMAND_DIR/rig-self-upgrade.md"
  [ "$status" -ne 0 ]
}

@test "UPGRADE_WORKFLOW.md: commit approval follows staging and PR follows push (#663)" {
  local wf="$REPO_ROOT/templates/project/.rig/processes/UPGRADE_WORKFLOW.md"
  local stage_line touch_line push_line pr_line
  stage_line=$(grep -n 'git add -A --' "$wf" | head -1 | cut -d: -f1)
  touch_line=$(grep -n 'touch "$RIG_DIR/memory/.rig-commit-ok"' "$wf" | head -1 | cut -d: -f1)
  push_line=$(grep -n 'git push -u origin chore/rig-upgrade' "$wf" | head -1 | cut -d: -f1)
  pr_line=$(grep -n 'gh pr create --base "$BASE_BRANCH"' "$wf" | head -1 | cut -d: -f1)
  [ -n "$stage_line" ]
  [ -n "$touch_line" ]
  [ -n "$push_line" ]
  [ -n "$pr_line" ]
  [ "$stage_line" -lt "$touch_line" ]
  [ "$touch_line" -lt "$push_line" ]
  [ "$push_line" -lt "$pr_line" ]
  grep -Fq 'python3 "$INSTALLER_SRC/installer/repair-stealth.py"' "$wf"
}

@test "global rig-self-upgrade.md: asks before switching a non-main installer checkout (#663)" {
  local g="$REPO_ROOT/templates/global/commands/rig-self-upgrade.md"
  grep -Fq 'INSTALLER_BRANCH=$(git -C "$INSTALLER_SRC" branch --show-current' "$g"
  grep -Fq 'Wait for the user'"'"'s response. Only if they choose to switch' "$g"
  run grep -nE '^  git -C "\$INSTALLER_SRC" checkout main$' "$g"
  [ "$status" -ne 0 ]
}

@test "rig-self-upgrade.md: verifies Codex mirrors after command updates" {
  grep -Fq '.agents/skills/rig-session-end/SKILL.md' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'installer/generate-codex-skills.py' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq -- '--output "$CODEX_STAGE"' "$COMMAND_DIR/rig-self-upgrade.md"
  run grep -F -- '--output "$REPO/.agents/skills"' "$COMMAND_DIR/rig-self-upgrade.md"
  [ "$status" -ne 0 ]
  grep -Fq -- '--base-branch "$BASE_BRANCH"' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq -- '--skills-source "$INSTALLER_SRC/templates/project/.claude/skills"' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq '"${CODEX_COMMAND_SOURCES[@]}"' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'Do not patch generated `.agents/skills/*/references/command.md` files by hand' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'PROJECT_TARGETS_FILE="$RIG_DIR/install-targets.json"' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'CODEX_INFRA_STATUS' "$COMMAND_DIR/rig-self-upgrade.md"
  grep -Fq 'bin/rig session retrofit --agent codex --from-env --source resume --json' "$COMMAND_DIR/rig-self-upgrade.md"
}

# ── PR description freshness ───────────────────────────────────────────────────

@test "wrap.md: contains PR description freshness step" {
  grep -q "## PR description freshness step" "$COMMAND_DIR/rig-session-end.md"
}

@test "wrap.md: PR freshness checks final diff claims, not commit-subject substrings" {
  grep -q "Do not infer freshness from the commit-subject substring check alone" "$COMMAND_DIR/rig-session-end.md"
}

@test "wrap.md: PR freshness step skips silently when no open PR" {
  grep -q "skip silently" "$COMMAND_DIR/rig-session-end.md"
}

@test "rig-ship.md: Step 9 compares commits against existing PR description before prompting" {
  grep -q "compare the branch commits against the existing PR description" "$COMMAND_DIR/rig-ship.md"
}

@test "rig-ship.md: Step 9 skips housekeeping commit types in freshness check" {
  grep -qE "chore\(memory\)" "$COMMAND_DIR/rig-ship.md"
}

@test "rig-review-diff.md: requires dependency impact analysis before findings" {
  grep -Fq "## Step 4.5 — Dependency impact analysis" "$COMMAND_DIR/rig-review-diff.md"
  grep -Fq "Canonical sources and generated artifacts" "$COMMAND_DIR/rig-review-diff.md"
  grep -Fq "Upstream/downstream install and upgrade paths" "$COMMAND_DIR/rig-review-diff.md"
  grep -Fq "Dependency impact gaps" "$COMMAND_DIR/rig-review-diff.md"
}

@test "rig-ship.md: dependency impact gate is blocking and feeds PR evidence" {
  grep -Fq "## Step 4.6 — Dependency impact gate" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "This is a blocking gate" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "Generated artifacts: PASS / N/A / HOLD" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "Retain this matrix and reuse it in the pull request **Dependency impact** section" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "## Dependency impact" "$COMMAND_DIR/rig-ship.md"
}

@test "sprint workflow codifies Dependency Surface Audit planning gate" {
  local process="$REPO_ROOT/templates/project/.rig/processes/SPRINT_WORKFLOW.md"
  grep -Fq "Dependency Surface Audit (DSA)" "$process"
  grep -Fq "Upstream inputs" "$process"
  grep -Fq "Downstream dependents" "$process"
  grep -Fq "Generated artifacts" "$process"
  grep -Fq "Upgrade/install path" "$process"
  grep -Fq "Cross-agent parity" "$process"
  grep -Fq "Persistent state" "$process"
  grep -Fq "Validation hooks" "$process"
  grep -Fq "Dependency Surface Audit required by" "$COMMAND_DIR/rig-sprint.md"
}

@test "sprint workflow codifies multi-issue and multi-PR batch ledger" {
  local process="$REPO_ROOT/templates/project/.rig/processes/SPRINT_WORKFLOW.md"
  grep -Fq "N issues mapped to M PRs" "$process"
  grep -Fq "## Batch ledger" "$process"
  grep -Fq "| Issue | Task card | Lane | PR | Status | Verification | Post-merge |" "$process"
  grep -Fq "one closing keyword for every intended GitHub issue" "$process"
  grep -Fq "batch post-merge" "$process"
  grep -Fq "summary: one line per PR" "$process"
  grep -Fq "first-class" "$COMMAND_DIR/rig-sprint.md"
  grep -Fq "N-issues-to-M-PRs mapping" "$COMMAND_DIR/rig-sprint.md"
}

@test "ship and post-merge document batch issue and PR handling" {
  grep -Fq "multi-issue PR candidate" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "one closing line per" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "For multi-issue PRs" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "batch ledger" "$COMMAND_DIR/rig-post-merge.md"
  grep -Fq "verify each PR number, merge SHA" "$COMMAND_DIR/rig-post-merge.md"
  grep -Fq "one entry per PR or an explicit combined batch summary" "$COMMAND_DIR/rig-post-merge.md"
}

@test "delegated validation protocol forbids duplicate detached full-suite runs" {
  local process="$REPO_ROOT/templates/project/.rig/processes/SPRINT_WORKFLOW.md"
  grep -Fq "foreground tool calls" "$process"
  grep -Fq "exact command and" "$process"
  grep -Fq "tool/session identifier" "$process"
  grep -Fq "must not start duplicate validation" "$process"
  grep -Fq 'focused local tests are normal' "$process"
  grep -Fq "CI executes the complete suite" "$process"
}

@test "ship merge guidance verifies GitHub PR state after non-zero merge" {
  grep -Fq "## Step 10 — Merge verification and branch cleanup" "$COMMAND_DIR/rig-ship.md"
  grep -Fq 'gh pr view "$PR_NUMBER" --json state,mergedAt' "$COMMAND_DIR/rig-ship.md"
  grep -Fq "linked worktree" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "local cleanup failure" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "Do not run" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "destructive local branch cleanup" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "do not delete a local linked-worktree branch" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "delete only the remote branch after confirming the PR is merged" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "target" "$COMMAND_DIR/rig-ship.md"
  grep -Fq "PR head branch" "$COMMAND_DIR/rig-ship.md"
}

@test "rig-review-diff and rig-ship discover PR validation candidates safely" {
  for command in rig-review-diff rig-ship; do
    grep -Fq "Local verification" "$COMMAND_DIR/$command.md"
    grep -Fq "Validation" "$COMMAND_DIR/$command.md"
    grep -Fq "Test plan" "$COMMAND_DIR/$command.md"
    grep -Fq "validation candidates" "$COMMAND_DIR/$command.md"
    grep -Fq "PR-body" "$COMMAND_DIR/$command.md"
    grep -Fq "Never execute arbitrary" "$COMMAND_DIR/$command.md"
    grep -Fq "PR-body commands" "$COMMAND_DIR/$command.md"
    grep -Fq "validation plan" "$COMMAND_DIR/$command.md"
    grep -Fq "safety gates" "$COMMAND_DIR/$command.md"
    grep -Fq "YARN_NO_PROXY" "$COMMAND_DIR/$command.md"
    grep -Fq "env -u YARN_NO_PROXY" "$COMMAND_DIR/$command.md"
    grep -Fq "at most once" "$COMMAND_DIR/$command.md"
  done
}

@test "wrap and post-merge try ended-record retrofit before degraded mode" {
  for command in rig-session-end rig-post-merge; do
    grep -Fq 'session retrofit --agent codex --from-env --source resume --json' "$COMMAND_DIR/$command.md"
    grep -Fq 'session retrofit --agent claude --from-env --source resume --json' "$COMMAND_DIR/$command.md"
    grep -Fq 'active continuation' "$COMMAND_DIR/$command.md"
    grep -Fq 'degraded mode' "$COMMAND_DIR/$command.md"
  done
}

@test "rig-self-feedback.md: quick-add mode resolves REPO before helper invocation" {
  grep -Fq 'REPO=$(git rev-parse --show-toplevel)' "$COMMAND_DIR/rig-self-feedback.md"
  grep -Fq '"$REPO/bin/rig" memory append-gap' "$COMMAND_DIR/rig-self-feedback.md"
}

@test "sprint and connector adapters invoke the repository-local Rig CLI" {
  local sprint_skill="$REPO_ROOT/templates/project/.codex/skills/rig-sprint/SKILL.md"
  for adapter in "$COMMAND_DIR/rig-sprint.md" "$COMMAND_DIR/rig-connector-check.md" "$sprint_skill"; do
    grep -Fq 'REPO=$(git rev-parse --show-toplevel)' "$adapter"
    grep -Fq '"$REPO/bin/rig"' "$adapter"
  done
  grep -Fq '"$REPO/bin/rig" sprint audit|plan|status --json' "$COMMAND_DIR/rig-sprint.md"
  grep -Fq '"$REPO/bin/rig" sprint audit|plan|status --json' "$sprint_skill"
  grep -Fq '"$REPO/bin/rig" connector preflight' "$COMMAND_DIR/rig-connector-check.md"
}

@test "project brain points feature docs to the repository in every tracking mode" {
  local brain="$REPO_ROOT/templates/project/CLAUDE.md"
  grep -Fq 'including stealth and external installs' "$brain"
  grep -Fq 'project repository' "$brain"
  grep -Fq '`<repo>/docs/features/`' "$brain"
  grep -Fq '`rig-doc-load`' "$brain"
  if grep -Fq '/feature-doc`' "$brain"; then return 1; fi
  if grep -Fq '$RIG_DIR/docs/features/' "$brain"; then return 1; fi
  grep -Fq 'Transcript pruning is unavailable' "$brain"
  grep -Fq 'no retention setting' "$brain"
  grep -Fq 'automatic transcript scanning and permission promotion are disabled' "$COMMAND_DIR/rig-session-end.md"
}

@test "PR template captures dependency impact evidence" {
  local template="$REPO_ROOT/templates/project/.github/PULL_REQUEST_TEMPLATE.md"
  grep -Fq "## Dependency impact" "$template"
  grep -Fq "Generated artifacts:" "$template"
  grep -Fq "Downstream install/upgrade:" "$template"
  grep -Fq "Cross-agent/runtime parity:" "$template"
  grep -Fq "Runtime/config dependencies:" "$template"
}

@test "rig-help advertises dependency impact review gates" {
  grep -Fq "dependency impact" "$COMMAND_DIR/rig-help.md"
  grep -Fq "coverage, dependency impact, documentation currency, style" "$COMMAND_DIR/rig-help.md"
}

@test "wrap.md: transcript pruning reads no retention setting and skips ambiguous paths" {
  run grep -q "transcript-retention-days" "$COMMAND_DIR/rig-session-end.md"
  [ "$status" -ne 0 ]
  run grep -Fq '$HOME/.claude/projects' "$COMMAND_DIR/rig-session-end.md"
  [ "$status" -ne 0 ]
  grep -Fq 'Codex has no documented project-scoped transcript directory' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'Claude project directory mapping can collide' "$COMMAND_DIR/rig-session-end.md"
  run grep -Fq 'find "$TRANSCRIPT_DIR"' "$COMMAND_DIR/rig-session-end.md"
  [ "$status" -ne 0 ]
}

@test "post-merge housekeeping subjects pass the configured GitHub commit guard" {
  local workflow="$REPO_ROOT/templates/project/.rig/processes/POST_MERGE_WORKFLOW.md"
  local config="$BATS_TEST_TMPDIR/CLAUDE.md"
  printf 'issue-tracking: github\n' > "$config"
  local subjects
  subjects="$(python3 - "$workflow" <<'PY'
import pathlib, re, sys
text = pathlib.Path(sys.argv[1]).read_text()
subjects = re.findall(r'commit -m "([^"]+)"', text)
assert len(subjects) == 2, subjects
print('\n'.join(subject.replace('#N', '#664') for subject in subjects))
PY
)"
  while IFS= read -r subject; do
    python3 "$REPO_ROOT/templates/project/bin/rig-tracker-config.py" \
      validate-subject "$config" "$subject" >/dev/null || return 1
  done <<< "$subjects"
}

@test "ship dependency diff includes committed, staged, and new task files" {
  local remote="$BATS_TEST_TMPDIR/remote.git" repo="$BATS_TEST_TMPDIR/project"
  git init -q --bare "$remote"
  git init -q "$repo"
  mkdir -p "$repo/bin"
  cp "$REPO_ROOT/templates/project/bin/rig" "$repo/bin/rig"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$repo/bin/rig-path.py"
  chmod +x "$repo/bin/rig"
  git -C "$repo" checkout -qb main
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  git -C "$repo" remote add origin "$remote"
  printf 'base\n' > "$repo/base.md"
  git -C "$repo" add base.md
  git -C "$repo" commit -qm base
  git -C "$repo" push -q -u origin main
  git -C "$repo" checkout -qb feature
  printf 'feature\n' > "$repo/feature.md"
  git -C "$repo" add feature.md
  git -C "$repo" commit -qm feature
  printf 'staged\n' > "$repo/staged.md"
  git -C "$repo" add staged.md
  printf 'new\n' > "$repo/new.md"
  local block
  block="$(sed -n '/^# ship-changed-paths:start$/,/^# ship-changed-paths:end$/p' "$COMMAND_DIR/rig-ship.md")"
  run env REPO="$repo" BASE=main bash -c "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"feature.md"* && "$output" == *"staged.md"* && "$output" == *"new.md"* ]] || return 1
  [[ "$output" != *"base.md"* ]] || return 1

  # A failed first diff must not be hidden by later successful Git commands.
  local real_git wrapper="$BATS_TEST_TMPDIR/wrapper"
  real_git="$(command -v git)"
  mkdir -p "$wrapper"
  cat > "$wrapper/git" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == diff && "$2" == --name-only && "$3" == origin/main...HEAD ]]; then
  exit 99
fi
exec "$REAL_GIT" "$@"
SH
  chmod +x "$wrapper/git"
  run env REAL_GIT="$real_git" PATH="$wrapper:$PATH" REPO="$repo" BASE=main bash -c "$block"
  [ "$status" -ne 0 ]

  # Both copies of the command must carry the same explicit failure checks.
  [ "$(grep -Fc 'git diff --name-only "$REMOTE/$BASE"...HEAD || exit 1;' "$COMMAND_DIR/rig-ship.md")" -eq 2 ]
}

@test "wrap orphan scan finds active record under external Rig path with apostrophe" {
  local rig="$BATS_TEST_TMPDIR/Rig O'Brien"
  mkdir -p "$rig/memory/sessions/done"
  printf '{"lifecycle":{"state":"active"},"created_at":"2026-11-20","names":{"tentative":"review"}}\n' \
    > "$rig/memory/sessions/session-test.json"
  local block
  block="$(sed -n '/^# orphan-session-scan:start$/,/^# orphan-session-scan:end$/p' "$COMMAND_DIR/rig-session-end.md")"
  run env RIG_DIR="$rig" bash -c "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Orphan session (active, unwrapped): review"* ]] || return 1
  [[ "$output" == *"started 2026-11-20"* ]] || return 1
  [[ "$output" == *"session-test.json"* ]] || return 1

  # A historical flat record still reports its legacy timestamp.
  printf '{"status":"active","started_at":"2020-01-01","tentative_name":"legacy"}\n' \
    > "$rig/memory/sessions/session-legacy.json"
  run env RIG_DIR="$rig" bash -c "$block"
  [ "$status" -eq 0 ]
  [[ "$output" == *"legacy (started 2020-01-01"* ]] || return 1
}

@test "ship workflows push the branch before PR creation and find docs templates" {
  python3 - "$COMMAND_DIR/rig-ship.md" "$REPO_ROOT/templates/project/.rig/processes/SHIP_WORKFLOW.md" <<'PY'
import pathlib, sys
for file in sys.argv[1:]:
    text = pathlib.Path(file).read_text()
    assert text.index('git push -u "$PUSH_REMOTE" "$BRANCH"') < text.index('gh pr create')
    assert 'docs/pull_request_template.md' in text
    assert 'docs/PULL_REQUEST_TEMPLATE.md' in text
PY
}

@test "task completion has one post-merge owner across run and ship" {
  python3 - "$COMMAND_DIR/rig-execute.md" "$COMMAND_DIR/rig-ship.md" \
    "$REPO_ROOT/templates/project/.rig/processes/NEW_TASK_WORKFLOW.md" \
    "$REPO_ROOT/templates/project/.rig/processes/SHIP_WORKFLOW.md" \
    "$COMMAND_DIR/rig-post-merge.md" <<'PY'
import pathlib, sys
run, ship, task, workflow, post = [pathlib.Path(p).read_text() for p in sys.argv[1:]]
assert '/rig-post-merge` owns the single active-to-done move' in run
assert '/rig-post-merge' in ship
for text in (task, workflow):
    assert 'tasks/active/' in text and '`rig-post-merge`' in text
    assert 'until the PR merges' in text or 'after merge' in text
assert 'moves the task file from `$RIG_DIR/tasks/active/`' in post
assert '--retire-task' in post
PY
}

@test "review and workflow docs use remote base, resolved directories, and project CLI" {
  local process="$REPO_ROOT/templates/project/.rig/processes"
  grep -Fq 'git fetch "$REMOTE" "$BASE" || exit 1' "$COMMAND_DIR/rig-review-diff.md"
  grep -Fq 'git diff --stat "$REMOTE/$BASE"...HEAD || exit 1' "$COMMAND_DIR/rig-review-diff.md"
  grep -Fq 'git diff --name-only "$REMOTE/$BASE"...HEAD || exit 1' "$COMMAND_DIR/rig-review-diff.md"
  grep -Fq 'git diff "$REMOTE/$BASE"...HEAD || exit 1' "$COMMAND_DIR/rig-review-diff.md"
  grep -Fq 'DOCS_DIR="$REPO/docs"' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'DOCS_DIR="$REPO/docs"' "$COMMAND_DIR/rig-post-merge.md"
  grep -Fq 'bin/rig session resolve --json' "$REPO_ROOT/templates/project/.rig/memory/PROGRESS.md"
  grep -Fq '`confidence: exact`' "$REPO_ROOT/templates/project/.rig/memory/PROGRESS.md"
  grep -Fq '"$REPO/bin/rig" sprint audit' "$process/SPRINT_WORKFLOW.md"
  grep -Fq '"$REPO/bin/rig" connector preflight' "$process/CONNECTOR_PREFLIGHT.md"
  grep -Fq 'lint-command from CLAUDE.md' "$COMMAND_DIR/rig-ship.md"
}

@test "wrap.md: contains Permission scan opt-in section" {
  grep -q "## Permission scan (opt-in)" "$COMMAND_DIR/rig-session-end.md"
}

@test "wrap.md: permission scan checks .fewer-prompts-enabled sentinel" {
  grep -q ".fewer-prompts-enabled" "$COMMAND_DIR/rig-session-end.md"
}

@test "wrap.md: legacy permission sentinel reports disabled automatic promotion" {
  grep -Fq 'Permission scan skipped: Claude transcript directory mapping can collide' "$COMMAND_DIR/rig-session-end.md"
  grep -Fq 'automatic transcript scanning and permission promotion are disabled' "$COMMAND_DIR/rig-session-end.md"
}

@test "wrap.md: permission scan block reads no transcript or settings file" {
  local block
  block="$(sed -n '/^# permission-scan:start$/,/^# permission-scan:end$/p' "$COMMAND_DIR/rig-session-end.md")"
  [[ "$block" != *"jsonl"* ]] || return 1
  [[ "$block" != *"settings.json"* ]] || return 1
  [[ "$block" != *"python"* ]] || return 1
}

# ── Decision contract ─────────────────────────────────────────────────────────
#
# The owner has asked since the project's first weeks for a decision prompt the
# user can see and answer: multiple choice, the recommendation first and marked,
# and a free-form answer last. Prose paragraphs ending in "?" defeat that. The
# contract is provider-specific: OpenCode has a native `question` tool, Claude
# Code has `AskUserQuestion`, and Codex prints a fallback block. These checks
# fail closed when a command drops the pointer, a decision block is malformed,
# or /rig-loose-ends stops offering numbered, committable actions.

check_decision_contract() {
  python3 - "$1" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
if not path.is_file():
    print("missing contract: " + str(path))
    raise SystemExit(1)
text = path.read_text(encoding="utf-8")
problems = []

for heading in ("## Decide or act", "## One decision per turn", "## Option shape",
                "## Provider mapping", "## Fallback block",
                "## Action lists", "## Placement"):
    if heading not in text:
        problems.append("missing section: " + heading)

if "## Provider mapping" in text:
    section = text.split("## Provider mapping", 1)[1].split("\n## ", 1)[0]
    rows = {}
    for line in section.splitlines():
        if line.startswith("| ") and " | " in line:
            name = line.split("|")[1].strip()
            if name and name != "Provider":
                rows[name] = line
    for provider in ("OpenCode", "Claude Code", "Codex"):
        if provider not in rows:
            problems.append("provider mapping has no %s row" % provider)
    if "OpenCode" in rows:
        row = rows["OpenCode"]
        if "`question`" not in row:
            problems.append("OpenCode row does not name the native `question` tool")
        if "opencode.tool.question" not in row:
            problems.append("OpenCode row does not verify the installed tool id")
    if "Claude Code" in rows:
        if "`AskUserQuestion`" not in rows["Claude Code"]:
            problems.append("Claude Code row does not name `AskUserQuestion`")
    if "Codex" in rows:
        row = rows["Codex"]
        if "fallback" not in row.lower():
            problems.append("Codex row does not route to the fallback block")
        if "request_user_input" not in row or "experimental" not in row.lower():
            problems.append(
                "Codex row hides that `request_user_input` is experimental and off by default")
    if "no single mechanism is the generic path" not in text.lower():
        problems.append("the contract does not reject a generic mechanism")
else:
    problems.append("cannot inspect the provider mapping")

for phrase in ("(Recommended)", "Type your own answer", "DECISION —",
               "ACTIONS —", "2–4 choices", "one decision per turn",
               "last thing in the turn"):
    if phrase not in text:
        problems.append("contract is missing: %r" % phrase)

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PY
}

decision_blocks_check() {
  python3 - "$1" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
fence = re.compile(r"^(`{3,}|~{3,})")
option = re.compile(r"^(\d+)\.\s+(.*)$")
problems = []


def validate(name, start, body):
    options = []
    for offset, line in enumerate(body):
        match = option.match(line.strip())
        if match:
            options.append((int(match.group(1)), match.group(2).strip(), start + offset))
    if not 2 <= len(options) <= 4:
        problems.append("%s:%d: decision block has %d options; expected 2-4"
                        % (name, start, len(options)))
        return
    numbers = [number for number, _, _ in options]
    if numbers != list(range(1, len(options) + 1)):
        problems.append("%s:%d: options are not numbered sequentially from 1: %r"
                        % (name, start, numbers))
    if "(Recommended)" not in options[0][1]:
        problems.append("%s:%d: the first (recommended) option is not marked (Recommended)"
                        % (name, options[0][2]))
    if not options[-1][1].startswith("Type your own answer:"):
        problems.append("%s:%d: the last option is not the free-form answer"
                        % (name, options[-1][2]))
    for _, label, line in options[:-1]:
        if "Type your own answer" in label:
            problems.append("%s:%d: the free-form answer is not last" % (name, line))
    if "(Recommended)" in " ".join(label for _, label, _ in options[1:]):
        problems.append("%s:%d: a later option is also marked (Recommended)"
                        % (name, start))


for path in sorted(root.glob("*.md")):
    lines = path.read_text(encoding="utf-8").splitlines()
    for index, line in enumerate(lines):
        if not line.strip().startswith("DECISION — "):
            continue
        opener = index - 1
        while opener >= 0 and not lines[opener].strip():
            opener -= 1
        match = fence.match(lines[opener].strip()) if opener >= 0 else None
        if match is None:
            problems.append("%s:%d: decision block is not fenced" % (path.name, index + 1))
            continue
        marker = match.group(1)
        closer = index + 1
        while closer < len(lines):
            end = fence.match(lines[closer].strip())
            if end and end.group(1)[0] == marker[0] and len(end.group(1)) >= len(marker):
                break
            closer += 1
        if closer >= len(lines):
            problems.append("%s:%d: decision block fence is never closed"
                            % (path.name, index + 1))
            continue
        validate(path.name, index + 1, lines[index + 1:closer])

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PY
}

decision_refs_check() {
  python3 - "$1" "$2" <<'PY'
from pathlib import Path
import re
import sys

command_dir, contract = Path(sys.argv[1]), sys.argv[2]
asks = re.compile(
    r"ask(?:s|ed)?\s+(?:the user|them)\s+(?:which|what|whether)"
    r"|\bask:\s*\*\*[\"']?(?:which|what)"
    r"|\bwait for the user to (?:choose|pick|select|confirm which)"
    r"|\bask the user to (?:choose|pick|select)\b"
    r"|\bwrite this exact change\b",
    re.I,
)
problems = []
for path in sorted(command_dir.glob("*.md")):
    text = path.read_text(encoding="utf-8")
    if not asks.search(text):
        continue
    if "decision-prompts.md" in text or "decision contract" in text:
        continue
    problems.append("%s: asks a question without referencing %s"
                    % (path.name, contract))
if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PY
}

bare_question_check() {
  python3 - "$1" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
cue = re.compile(r"\b(?:ask|asks|asked|prompt|tell me|let me know|"
                 r"do you want|would you like)\b", re.I)
list_item = re.compile(r"^(?:[-*]|\d+\.)\s")
problems = []

for path in sorted(root.glob("*.md")):
    lines = path.read_text(encoding="utf-8").splitlines()
    in_fence = False
    paragraph = []
    start = 0

    def next_block(index):
        while index < len(lines) and not lines[index].strip():
            index += 1
        return lines[index].strip() if index < len(lines) else ""

    def check(next_line="", final=False):
        if not paragraph:
            return
        first = paragraph[0].strip()
        last = paragraph[-1].strip()
        # Structured surfaces stay structured: list items, headings, tables,
        # blockquotes, and a question that introduces a list or table are not
        # prose prompts.
        if any(line.strip().startswith((">", "|")) for line in paragraph):
            return
        if first.startswith(("#", "-", "*", "|")) or list_item.match(last):
            return
        if next_line.startswith(("|",)) or list_item.match(next_line) \
                or re.match(r"^\d+\.\s", next_line):
            return
        if not last.rstrip("\"'”’").endswith("?"):
            return
        if not (final or cue.search(" ".join(paragraph))):
            return
        problems.append("%s:%d: bare question outside a decision block: %s"
                        % (path.name, start, last[:100]))

    for index, line in enumerate(lines):
        if line.strip().startswith("```"):
            if in_fence:
                in_fence = False
            else:
                check(next_block(index))
                paragraph = []
                in_fence = True
            continue
        if in_fence:
            continue
        if not line.strip():
            check(next_block(index))
            paragraph = []
            continue
        if line.startswith("#"):
            check()
            paragraph = []
            continue
        if not paragraph:
            start = index + 1
        paragraph.append(line)
    check(final=True)

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PY
}

sweep_actions_check() {
  python3 - "$1" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
lines = text.splitlines()
problems = []
option = re.compile(r"^(\d+)\.\s+(.*)$")

for required in ("## Step 8 — Actions", "$RIG_DIR/rules/decision-prompts.md",
                 "No action runs before the selection",
                 "No actions selected. Nothing was written."):
    if required not in text:
        problems.append("rig-loose-ends.md: missing %r" % required)

starts = [i for i, line in enumerate(lines) if line.strip().startswith("ACTIONS — ")]
if not starts:
    problems.append("rig-loose-ends.md: no ACTIONS block")
else:
    index = starts[0]
    closer = index + 1
    while closer < len(lines) and not lines[closer].strip().startswith("```"):
        closer += 1
    body = [line.strip() for line in lines[index + 1:closer] if line.strip()]
    entries = [match for match in (option.match(line) for line in body) if match]
    if len(entries) < 2:
        problems.append("rig-loose-ends.md: ACTIONS has no numbered entries")
    else:
        if "(Recommended)" not in entries[0].group(2):
            problems.append("rig-loose-ends.md: the first action is not marked (Recommended)")
        if not entries[-1].group(2).startswith("Type your own action:"):
            problems.append("rig-loose-ends.md: the free-form action is not last")
        for match in entries[:-1]:
            if "Type your own action" in match.group(2):
                problems.append("rig-loose-ends.md: the free-form action is not last")
        if "exact command or edit" not in text:
            problems.append("rig-loose-ends.md: actions do not name the exact command or edit")

if problems:
    print("\n".join(problems))
    raise SystemExit(1)
PY
}

@test "decision contract is provider-specific and verifies each installed tool" {
  run check_decision_contract "$DECISION_CONTRACT"
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
  [ -f "$DECISION_CONTRACT" ]
}

@test "command decision blocks are recommended-first, free-form-last, and at most four" {
  run decision_blocks_check "$COMMAND_DIR"
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
}

@test "decision block guard detects each malformed seed independently" {
  local bad="$BATS_TEST_TMPDIR/decision-seeds"
  mkdir -p "$bad"
  printf '%s\n' '# Command: /rig-fixture' '## Ask' '```text' \
    'DECISION — Pick one' '1. Alpha (Recommended)' '2. Beta' \
    '3. Type your own answer: name it' '```' > "$bad/valid.md"
  printf '%s\n' '# Command: /rig-fixture' '## Ask' '```text' \
    'DECISION — Pick one' '1. Alpha' '2. Beta (Recommended)' \
    '3. Type your own answer: name it' '```' > "$bad/recommendation-not-first.md"
  printf '%s\n' '# Command: /rig-fixture' '## Ask' '```text' \
    'DECISION — Pick one' '1. Alpha (Recommended)' \
    '2. Type your own answer: name it' '3. Beta' '```' > "$bad/free-form-not-last.md"
  printf '%s\n' '# Command: /rig-fixture' '## Ask' '```text' \
    'DECISION — Pick one' '1. Alpha (Recommended)' '2. Beta' '3. Gamma' '4. Delta' \
    '5. Type your own answer: name it' '```' > "$bad/too-many.md"
  printf '%s\n' '# Command: /rig-fixture' '## Ask' '```text' \
    'DECISION — Pick one' '1. Alpha (Recommended)' '2. Beta' '```' > "$bad/no-free-form.md"

  run decision_blocks_check "$bad"
  [ "$status" -ne 0 ]
  local expected
  for expected in recommendation-not-first free-form-not-last too-many no-free-form; do
    [[ "$output" == *"$expected.md"* ]] || return 1
  done
  [[ "$output" != *"valid.md"* ]] || return 1

  rm -rf "$bad"
  mkdir -p "$bad"
  cp "$COMMAND_DIR/rig-loose-ends.md" "$bad/"
  run decision_blocks_check "$bad"
  [ "$status" -eq 0 ]
}

@test "commands that ask a question reference the shared decision contract" {
  run decision_refs_check "$COMMAND_DIR" "$DECISION_CONTRACT"
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi

  # Seed against a real command: remove rig-explore's decision block and put the
  # reviewer's bare prose question in its place. Both guards must fail.
  local seed="$BATS_TEST_TMPDIR/ask-seed"
  mkdir -p "$seed"
  python3 - "$COMMAND_DIR/rig-explore.md" "$seed/rig-explore.md" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
start = text.index("If no argument is given")
end = text.index("```", text.index("DECISION — What should I research?")) + 3
text = text[:start] + "If no argument is given, ask the user which topic to research?" + text[end:]
open(sys.argv[2], "w", encoding="utf-8").write(text)
PY
  run decision_refs_check "$seed" "$DECISION_CONTRACT"
  [ "$status" -ne 0 ]
  case "$output" in *"rig-explore.md"*) ;; *) return 1 ;; esac
  run bare_question_check "$seed"
  [ "$status" -ne 0 ]
  case "$output" in *"rig-explore.md"*) ;; *) return 1 ;; esac
}

@test "command files contain no bare question outside a decision block" {
  run bare_question_check "$COMMAND_DIR"
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi

  # A file that already references the contract must still fail when a bare
  # question is injected mid-file. The reference cannot hide the regression.
  local seed="$BATS_TEST_TMPDIR/bare-mid"
  mkdir -p "$seed"
  python3 - "$COMMAND_DIR/rig-loose-ends.md" "$seed/rig-loose-ends.md" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
marker = "## Step 4 — Repo state"
text = text.replace(marker, "Before Step 4, ask the user which remote to trust?\n\n" + marker, 1)
open(sys.argv[2], "w", encoding="utf-8").write(text)
PY
  run bare_question_check "$seed"
  [ "$status" -ne 0 ]
  case "$output" in *"rig-loose-ends.md"*) ;; *) return 1 ;; esac

  # The same copy without the injected question passes.
  cp "$COMMAND_DIR/rig-loose-ends.md" "$seed/clean-rig-sweep.md"
  rm -f "$seed/rig-loose-ends.md"
  run bare_question_check "$seed"
  [ "$status" -eq 0 ]
}

@test "a command ending in a bare question fails without the decision contract" {
  local seed="$BATS_TEST_TMPDIR/bare-tail"
  mkdir -p "$seed"
  printf '%s\n' '# Command: /rig-fixture' '## Ask' \
    'Explain the tradeoffs and then ask which approach to take?' \
    > "$seed/bare.md"
  run bare_question_check "$seed"
  [ "$status" -ne 0 ]
  case "$output" in *"bare.md"*) ;; *) return 1 ;; esac

  rm -f "$seed/bare.md"
  printf '%s\n' '# Command: /rig-fixture' '## Ask' \
    'Use `$RIG_DIR/rules/decision-prompts.md` for the choice.' \
    > "$seed/pointed.md"
  run bare_question_check "$seed"
  [ "$status" -eq 0 ]
}

@test "rig-loose-ends ends with numbered, recommended-first committable actions" {
  run sweep_actions_check "$COMMAND_DIR/rig-loose-ends.md"
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi

  # Derive the seed from the current real command by deleting its Step 8
  # section. Unlike a base-branch seed, this cannot rot when the change merges:
  # the canonical file must keep the section the guard enforces, and the seed
  # removes exactly that section and nothing else.
  local seed="$BATS_TEST_TMPDIR/sweep-seed"
  mkdir -p "$seed"
  python3 - "$COMMAND_DIR/rig-loose-ends.md" "$seed/rig-loose-ends.md" <<'PY'
import sys

text = open(sys.argv[1], encoding="utf-8").read()
heading = "## Step 8 — Actions\n"
start = text.index(heading)
end = text.find("\n## ", start + len(heading))
if end < 0:
    raise SystemExit("Step 8 is not followed by another section")
open(sys.argv[2], "w", encoding="utf-8").write(text[:start] + text[end + 1:])
PY
  if grep -q '## Step 8 — Actions' "$seed/rig-loose-ends.md"; then return 1; fi
  run sweep_actions_check "$seed/rig-loose-ends.md"
  [ "$status" -ne 0 ]
  case "$output" in *"no ACTIONS block"*|*"Step 8"*) ;; *) return 1 ;; esac
}

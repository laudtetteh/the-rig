#!/usr/bin/env bats
#
# tests/test_upgrade_historical_base.bats — Coverage for the content-addressed
# historical-base resolver (issue #560).
#
# Run with: bats tests/test_upgrade_historical_base.bats
#
# Context: installer/merge-*.py have always accepted a --base, but
# attempt_convergence_merge() in install.sh never supplied one, so every
# customized unstructured Rig-owned file conflicted by design (see the "no
# trusted base" notes in installer/merge-text3way.py). Issue #560 supplies
# that base.
#
# The resolver is content-addressed, not version-keyed. That is not a stylistic
# choice: on the real install that motivated this work
# (a downstream pilot project, Rig 1.27.1) all 16 refused Rig-owned
# files were tracked only in the legacy flat `.rig-manifest`, which records
# `sha256  path` and nothing else. base_revision was absent for 16 of 16, so a
# version-keyed lookup resolves zero of them. Matching the recorded SHA256
# against rendered template content across historical tags recovered 16/16 --
# at v1.14.0-v1.17.0, not the v1.27.1 base_revision would have claimed.
#
# The fixtures below are pilot-shaped: a synthetic installer-source git repo
# carrying several release tags, and a target whose baseline is recorded in a
# legacy flat manifest with no provenance metadata at all. Nothing here reads
# the developer's real checkouts.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
RESOLVER="$REPO_ROOT/installer/resolve-historical-base.py"

setup() {
  TEMP_DIR="$(mktemp -d)"
  SOURCE_REPO="$TEMP_DIR/rig-source"
  mkdir -p "$SOURCE_REPO"
  git -C "$SOURCE_REPO" init -q
  git -C "$SOURCE_REPO" config user.email "test@test.com"
  git -C "$SOURCE_REPO" config user.name "Test"
}

teardown() {
  rm -rf "$TEMP_DIR"
}

_sha256() {
  # `command -v`, not `||` on the pipeline: a pipeline exits with awk's status
  # (0 even on empty input), so the fallback never fires and this helper
  # silently returns "" on a host without sha256sum -- turning every hash
  # comparison into a vacuous "" = "" pass.
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

_sha256_string() {
  printf '%s' "$1" | { sha256sum 2>/dev/null || shasum -a 256; } | awk '{print $1}'
}

# Write one template file into the synthetic source tree.
_write_template() {
  # Separate statements on purpose: a single `local a=$1 b=$SOURCE/$a` expands
  # every right-hand side before any assignment takes effect, so `$a` would be
  # empty there.
  local rel="$1"
  local content="$2"
  local path="$SOURCE_REPO/templates/project/$rel"
  mkdir -p "$(dirname "$path")"
  printf '%s' "$content" > "$path"
}

# Write one global-layer template into the synthetic source tree.
_write_global_template() {
  local rel="$1" content="$2"
  local path="$SOURCE_REPO/templates/global/$rel"
  mkdir -p "$(dirname "$path")"
  printf '%s' "$content" > "$path"
}

# Commit everything currently staged and tag it as a release.
_release() {
  local tag="$1"
  git -C "$SOURCE_REPO" add -A
  git -C "$SOURCE_REPO" commit -qm "release $tag"
  git -C "$SOURCE_REPO" tag "$tag"
}

# Build a three-release history where a command file changes at each release.
# v1.14.0 content is the "old downstream baseline" a pilot-shaped install
# would still be sitting on.
_build_history() {
  _write_template ".claude/commands/wrap.md" "# wrap v1.14.0
Original body.
"
  _write_template ".claude/hooks/stop.sh" '#!/usr/bin/env bash
echo v1.14.0
'
  _write_template ".gitleaks.toml" 'title = "rig"
[allowlist]
description = "v1.14.0"
'
  _release "v1.14.0"

  _write_template ".claude/commands/wrap.md" "# wrap v1.17.0
Original body.
Added upstream line.
"
  _release "v1.17.0"

  _write_template ".claude/commands/wrap.md" "# wrap v1.29.0
Original body.
Added upstream line.
Newest upstream line.
"
  _release "v1.29.0"
}

_resolve() {
  run python3 "$RESOLVER" --source-repo "$SOURCE_REPO" "$@"
}

# ── Core contract: base proven by hash, from a provenance-free baseline ───────

@test "historical base: resolves a legacy flat-manifest baseline with no base_revision" {
  _build_history
  local baseline
  baseline="$(_sha256_string "# wrap v1.14.0
Original body.
")"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$baseline" \
    --output "$TEMP_DIR/base.out"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"ok":true'* ]] || return 1
  [[ "$output" == *'"base_tag":"v1.14.0"'* ]] || return 1
}

@test "historical base: resolved content is the exact recorded baseline" {
  _build_history
  local baseline
  baseline="$(_sha256_string "# wrap v1.14.0
Original body.
")"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$baseline" \
    --output "$TEMP_DIR/base.out"

  [ "$status" -eq 0 ]
  [ "$(_sha256 "$TEMP_DIR/base.out")" = "$baseline" ]
}

@test "historical base: picks the tag whose content matches, not the newest" {
  _build_history
  local baseline
  baseline="$(_sha256_string "# wrap v1.17.0
Original body.
Added upstream line.
")"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$baseline"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.17.0"'* ]] || return 1
}

@test "historical base: a wrong base_revision hint never changes the resolved base" {
  _build_history
  local baseline
  baseline="$(_sha256_string "# wrap v1.14.0
Original body.
")"

  # 1.29.0 is deliberately the wrong hint -- exactly the pilot-shaped case
  # where a version field would have pointed at the wrong template. The hint
  # only orders the scan; hash equality decides.
  _resolve --rel .claude/commands/wrap.md --recorded-hash "$baseline" \
    --hint-revision 1.29.0

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.14.0"'* ]] || return 1
}

@test "historical base: a correct hint short-circuits the tag scan" {
  _build_history
  local baseline
  baseline="$(_sha256_string "# wrap v1.14.0
Original body.
")"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$baseline" \
    --hint-revision 1.14.0

  [ "$status" -eq 0 ]
  # The checked-out-template candidate does not match here. It is not a tag,
  # so the counter reports only the hinted tag.
  [[ "$output" == *'"tags_scanned":1'* ]] || return 1
}

# ── Installed-version ancestry base (#930) ───────────────────────────────────

@test "historical base: installed version beats a stale recorded baseline" {
  _build_history
  # The manifest still records 1.14.0 while the project is on 1.17.0 -- the
  # shape that turned every intervening rename into an add/add conflict.
  local stale
  stale="$(_sha256_string "# wrap v1.14.0
Original body.
")"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$stale" \
    --installed-version 1.17.0 --output "$TEMP_DIR/base.out"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.17.0"'* ]] || return 1
  [[ "$output" == *'"base_source":"installed-version"'* ]] || return 1
  [ "$(_sha256 "$TEMP_DIR/base.out")" = "$(_sha256_string "# wrap v1.17.0
Original body.
Added upstream line.
")" ]
}

@test "historical base: installed version walks back when the old path is already renamed" {
  _build_history
  # v1.35.0 removes the old name entirely, so the installed release cannot
  # provide it. The nearest earlier release that could is the base.
  rm -f "$SOURCE_REPO/templates/project/.claude/commands/wrap.md"
  _write_template ".claude/commands/rig-wrap.md" "# rig-wrap v1.35.0
Body.
"
  _release "v1.35.0"

  _resolve --rel .claude/commands/wrap.md \
    --recorded-hash "$(_sha256_string 'irrelevant stale baseline')" \
    --installed-version 1.35.0 --output "$TEMP_DIR/base.out"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.29.0"'* ]] || return 1
  [[ "$output" == *'"base_source":"installed-version"'* ]] || return 1
  [ "$(_sha256 "$TEMP_DIR/base.out")" = "$(_sha256_string "# wrap v1.29.0
Original body.
Added upstream line.
Newest upstream line.
")" ]
}

@test "historical base: an unknown installed version falls back to the recorded hash" {
  _build_history
  local baseline
  baseline="$(_sha256_string "# wrap v1.14.0
Original body.
")"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$baseline" \
    --installed-version 9.9.9

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.14.0"'* ]] || return 1
  [[ "$output" == *'"base_source":"recorded-baseline"'* ]] || return 1
}

# ── Nearest-base selection (#942) ────────────────────────────────────────────
#
# A preserved customization still descends from the recorded baseline, which
# may be several releases older than the installed version. Anchoring only to
# the installed version treats upstream text added in between as a deletion on
# the user's side, so the resolver compares both shapes against the file on
# disk and keeps the nearer one.

@test "historical base: a preserved customization picks the nearer recorded baseline (#942)" {
  _build_history
  # The manifest recorded 1.14.0 and the file was preserved through the 1.17.0
  # upgrade, then edited. Anchoring to 1.17.0 makes the "Added upstream line."
  # paragraph look like a deletion; 1.14.0 is the shape it actually descends
  # from.
  local baseline current
  baseline="$(_sha256_string "# wrap v1.14.0
Original body.
")"
  current="$TEMP_DIR/current-wrap.md"
  printf '# wrap v1.14.0\nOriginal body.\nMy local edit.\n' > "$current"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$baseline" \
    --installed-version 1.17.0 --current "$current" \
    --output "$TEMP_DIR/base.out"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.14.0"'* ]] || return 1
  [[ "$output" == *'"base_source":"nearest"'* ]] || return 1
  [[ "$output" == *'"base_candidates"'* ]] || return 1
  [ "$(_sha256 "$TEMP_DIR/base.out")" = "$baseline" ]
}

@test "historical base: a file at the installed version still picks that base (#942)" {
  _build_history
  # Stale recorded baseline (1.14.0) but the file was rebaselined at 1.17.0 and
  # then edited: the installed shape is nearer, so #930's choice must survive.
  local stale current
  stale="$(_sha256_string "# wrap v1.14.0
Original body.
")"
  current="$TEMP_DIR/current-wrap.md"
  printf '# wrap v1.17.0\nOriginal body.\nAdded upstream line.\nMy local edit.\n' > "$current"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$stale" \
    --installed-version 1.17.0 --current "$current" \
    --output "$TEMP_DIR/base.out"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.17.0"'* ]] || return 1
  [[ "$output" == *'"base_source":"nearest"'* ]] || return 1
  [ "$(_sha256 "$TEMP_DIR/base.out")" = "$(_sha256_string "# wrap v1.17.0
Original body.
Added upstream line.
")" ]
}

@test "historical base: one available base is used without comparison (#942)" {
  _build_history
  # No readable current file, so the installed-version base keeps #930's
  # precedence even though the recorded baseline still resolves.
  local stale
  stale="$(_sha256_string "# wrap v1.14.0
Original body.
")"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$stale" \
    --installed-version 1.17.0 --current "$TEMP_DIR/absent.md" \
    --output "$TEMP_DIR/base.out"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.17.0"'* ]] || return 1
  [[ "$output" == *'"base_source":"installed-version"'* ]] || return 1
  [[ "$output" != *'"nearest"'* ]] || return 1
}

@test "historical base: an upstream-rendered baseline resolves after the placeholder conversion (#887)" {
  _build_history
  # A command file that ships the [UPSTREAM_REPO] placeholder. The manifest
  # records the rendered slug, so the resolver must offer the upstream
  # rendering as a candidate or every customized converted file refuses.
  local rel=".claude/commands/rig-help.md"
  _write_template "$rel" "See https://github.com/[UPSTREAM_REPO]/blob/main/README.md
"
  _release "v1.30.0"
  # Move the checked-out template on, so this exercises the tag scan rather
  # than the worktree candidate.
  printf 'worktree moved on\n' > "$SOURCE_REPO/templates/project/$rel"

  local slug baseline
  slug="$(awk '!/^[[:space:]]*#/ && NF { print $1; exit }' "$REPO_ROOT/installer/upstream-repo.txt")"
  baseline="$(_sha256_string "See https://github.com/$slug/blob/main/README.md
")"

  _resolve --rel "$rel" --recorded-hash "$baseline"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.30.0"'* ]] || return 1
}

# ── Checked-out template candidate ───────────────────────────────────────────

@test "historical base: resolves from the checked-out template before any tag" {
  _build_history
  # v1.29.0 content is what is checked out, and is also the baseline here --
  # the common real case of a file customized since the last install whose
  # template has not moved.
  local baseline
  baseline="$(_sha256_string "# wrap v1.29.0
Original body.
Added upstream line.
Newest upstream line.
")"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$baseline"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"worktree"'* ]] || return 1
  [[ "$output" == *'"tags_scanned":0'* ]] || return 1
}

@test "historical base: resolves from the checked-out template with no tags at all" {
  # A shallow clone has no tags. Convergence must still work for the common
  # case rather than degrading to refuse-always.
  _write_template ".claude/commands/wrap.md" "# wrap

Body.
"
  git -C "$SOURCE_REPO" add -A
  git -C "$SOURCE_REPO" commit -qm "no tags here"
  local baseline
  baseline="$(_sha256_string "# wrap

Body.
")"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$baseline" \
    --output "$TEMP_DIR/base.out"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"worktree"'* ]] || return 1
  [ "$(_sha256 "$TEMP_DIR/base.out")" = "$baseline" ]
}

@test "historical base: refuses helpfully when there are no tags and the tree does not match" {
  _write_template ".claude/commands/wrap.md" "# wrap

Body.
"
  git -C "$SOURCE_REPO" add -A
  git -C "$SOURCE_REPO" commit -qm "no tags here"

  _resolve --rel .claude/commands/wrap.md \
    --recorded-hash "$(_sha256_string 'some older release content')"

  [ "$status" -eq 1 ]
  [[ "$output" == *"no release tags"* ]] || return 1
  [[ "$output" == *"git fetch --tags"* ]] || return 1
}

@test "historical base: never follows a symlinked template in the checked-out tree" {
  _build_history
  local template="$SOURCE_REPO/templates/project/.claude/commands/linked.md"
  printf 'secret content\n' > "$TEMP_DIR/outside.md"
  ln -s "$TEMP_DIR/outside.md" "$template"

  _resolve --rel .claude/commands/linked.md \
    --recorded-hash "$(_sha256_string 'secret content
')"

  [ "$status" -eq 1 ]
  [[ "$output" == *'"ok":false'* ]] || return 1
}

# ── Artifact-kind coverage ───────────────────────────────────────────────────

@test "historical base: resolves a shell hook baseline" {
  _build_history
  local baseline
  baseline="$(_sha256_string '#!/usr/bin/env bash
echo v1.14.0
')"

  _resolve --rel .claude/hooks/stop.sh --recorded-hash "$baseline" \
    --output "$TEMP_DIR/base.out"

  [ "$status" -eq 0 ]
  # This hook is byte-identical across every fixture release, so several tags
  # reproduce the baseline and the newest matching one is reported. Assert on
  # the resolved *content*, which is what the merge actually consumes -- the
  # reported tag is provenance, and any tag yielding identical bytes is an
  # equally correct answer.
  [ "$(_sha256 "$TEMP_DIR/base.out")" = "$baseline" ]
}

@test "historical base: resolves a TOML baseline" {
  _build_history
  local baseline
  baseline="$(_sha256_string 'title = "rig"
[allowlist]
description = "v1.14.0"
')"

  _resolve --rel .gitleaks.toml --recorded-hash "$baseline"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"ok":true'* ]] || return 1
}

@test "historical base: resolves a process Markdown baseline" {
  _write_template ".rig/processes/SHIP_WORKFLOW.md" "# Ship
Step one.
"
  _release "v1.20.0"
  local baseline
  baseline="$(_sha256_string "# Ship
Step one.
")"

  _resolve --rel .rig/processes/SHIP_WORKFLOW.md --recorded-hash "$baseline"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"ok":true'* ]] || return 1
}

@test "historical base: resolves a dispatcher baseline" {
  _write_template "bin/rig" '#!/usr/bin/env bash
echo rig v1.20.0
'
  _release "v1.20.0"
  local baseline
  baseline="$(_sha256_string '#!/usr/bin/env bash
echo rig v1.20.0
')"

  _resolve --rel bin/rig --recorded-hash "$baseline"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"ok":true'* ]] || return 1
}

# ── Substitution ─────────────────────────────────────────────────────────────

@test "historical base: resolves a baseline that was substituted after copy" {
  _write_template "CLAUDE.md" "# [Project Name]

base-branch: [BASE_BRANCH]
"
  _release "v1.20.0"
  local baseline
  baseline="$(_sha256_string "# PilotProject

base-branch: develop
")"

  _resolve --rel CLAUDE.md --recorded-hash "$baseline" \
    --project-name "PilotProject" --base-branch "develop"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"ok":true'* ]] || return 1
}

@test "historical base: resolves an unsubstituted baseline for a non-allowlisted file" {
  # install.sh substitutes [BASE_BRANCH] only in an allowlist of files, so a
  # command file containing the placeholder lands on disk unsubstituted. Both
  # renderings are candidates; only the one that hashes correctly is accepted.
  _write_template ".claude/commands/task.md" "# task

Target: [BASE_BRANCH]
"
  _release "v1.20.0"
  local baseline
  baseline="$(_sha256_string "# task

Target: [BASE_BRANCH]
")"

  _resolve --rel .claude/commands/task.md --recorded-hash "$baseline" \
    --base-branch "develop"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"ok":true'* ]] || return 1
}

# ── Generated Codex mirrors ──────────────────────────────────────────────────

@test "historical base: reproduces a generated Codex mirror from the historical generator" {
  _write_template ".claude/commands/wrap.md" "# wrap

Run /wrap to finish.
"
  mkdir -p "$SOURCE_REPO/installer"
  cp "$REPO_ROOT/installer/generate-codex-skills.py" "$SOURCE_REPO/installer/"
  _release "v1.20.0"

  # Produce the artifact the same way the release would have.
  local out="$TEMP_DIR/gen"
  mkdir -p "$out"
  python3 "$SOURCE_REPO/installer/generate-codex-skills.py" --output "$out" \
    --base-branch develop "$SOURCE_REPO/templates/project/.claude/commands/wrap.md"
  local baseline
  baseline="$(_sha256 "$out/wrap/references/command.md")"

  _resolve --rel .agents/skills/wrap/references/command.md \
    --recorded-hash "$baseline" --base-branch develop \
    --output "$TEMP_DIR/gen-base.out"

  [ "$status" -eq 0 ]
  [[ "$output" == *'"generated":true'* ]] || return 1
  # Reproduced by replaying the generator, never copied from downstream.
  [ "$(_sha256 "$TEMP_DIR/gen-base.out")" = "$baseline" ]
}

@test "historical base: reproduces a generated mirror from a tag when the tree has moved on" {
  _write_template ".claude/commands/wrap.md" "# wrap

Run /wrap to finish.
"
  mkdir -p "$SOURCE_REPO/installer"
  cp "$REPO_ROOT/installer/generate-codex-skills.py" "$SOURCE_REPO/installer/"
  _release "v1.20.0"

  local out="$TEMP_DIR/gen"
  mkdir -p "$out"
  python3 "$SOURCE_REPO/installer/generate-codex-skills.py" --output "$out" \
    --base-branch develop "$SOURCE_REPO/templates/project/.claude/commands/wrap.md"
  local baseline
  baseline="$(_sha256 "$out/wrap/references/command.md")"

  # Move the checked-out command on, so only the tagged revision reproduces it.
  _write_template ".claude/commands/wrap.md" "# wrap

Rewritten upstream.
"
  _release "v1.21.0"

  _resolve --rel .agents/skills/wrap/references/command.md \
    --recorded-hash "$baseline" --base-branch develop

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.20.0"'* ]] || return 1
}

@test "historical base: refuses a generated mirror whose canonical command is unresolvable" {
  _write_template ".claude/commands/wrap.md" "# wrap
"
  mkdir -p "$SOURCE_REPO/installer"
  cp "$REPO_ROOT/installer/generate-codex-skills.py" "$SOURCE_REPO/installer/"
  _release "v1.20.0"

  _resolve --rel .agents/skills/no-such-command/SKILL.md \
    --recorded-hash "$(_sha256_string 'anything')" --base-branch develop

  [ "$status" -eq 1 ]
  [[ "$output" == *'"ok":false'* ]] || return 1
  [[ "$output" == *"no canonical Claude command"* ]] || return 1
}

@test "historical base: refuses a generated skill path with no <name>/<artifact> shape" {
  _build_history

  _resolve --rel .agents/skills/SKILL.md \
    --recorded-hash "$(_sha256_string 'anything')"

  [ "$status" -eq 1 ]
  [[ "$output" == *"no <name>/<artifact> shape"* ]] || return 1
}

# ── Global-layer templates ───────────────────────────────────────────────────

@test "historical base: resolves copied global-layer artifacts from templates/global" {
  _write_global_template "rig/global.md" "# global v1.41.0
"
  _write_global_template "rig-rules/workflow.md" "# workflow v1.41.0
"
  _write_global_template "rig/VIBE.md" "# vibe v1.41.0
"
  _write_global_template "commands/rig-self-upgrade.md" "# upgrade v1.41.0
"
  _write_global_template "bin/rig-vibe" "#!/usr/bin/env bash
echo v1.41.0
"
  _release "v1.41.0"

  local global_hash workflow_hash vibe_hash command_hash bin_hash
  global_hash="$(_sha256_string "# global v1.41.0
")"
  workflow_hash="$(_sha256_string "# workflow v1.41.0
")"
  vibe_hash="$(_sha256_string "# vibe v1.41.0
")"
  command_hash="$(_sha256_string "# upgrade v1.41.0
")"
  bin_hash="$(_sha256_string "#!/usr/bin/env bash
echo v1.41.0
")"

  for pair in \
    "codex-global|.agents/rig/global.md|$global_hash" \
    "codex-global|rig/global.md|$global_hash" \
    "codex-global|.agents/rig-rules/workflow.md|$workflow_hash" \
    "codex-global|rig-rules/workflow.md|$workflow_hash" \
    "codex-global|.claude/rig-rules/workflow.md|$workflow_hash" \
    "codex-global|.agents/rig/VIBE.md|$vibe_hash" \
    "codex-global|.agents/bin/rig-vibe|$bin_hash" \
    "claude-global|commands/rig-self-upgrade.md|$command_hash" \
    "claude-global|rig-rules/workflow.md|$workflow_hash" \
    "claude-global|VIBE.md|$vibe_hash" \
    "claude-global|bin/rig-vibe|$bin_hash"; do
    IFS='|' read -r layer rel hash <<< "$pair"
    run python3 "$RESOLVER" --source-repo "$SOURCE_REPO" --layer "$layer" \
      --rel "$rel" --recorded-hash "$hash" --render-modes "" \
      --output "$TEMP_DIR/base.out"
    [ "$status" -eq 0 ] || {
      echo "$layer $rel failed: $output"
      return 1
    }
    [[ "$output" == *'"ok":true'* ]] || return 1
    [ "$(_sha256 "$TEMP_DIR/base.out")" = "$hash" ] || return 1
  done

  # Without layer context, global paths retain the project-template refusal.
  _resolve --rel .agents/rig/global.md --recorded-hash "$global_hash"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no historical template exists"* ]] || return 1
}

@test "historical base: replays a generated Claude global skill at each tag" {
  _write_global_template "skills/rig-review-basics.md" "# Skill: rig-review-basics

> Triggered by: \"review this\"
> Installed at: \`~/.claude/skills/rig-review-basics.md\`

Body.
"
  _release "v1.41.0"
  _write_global_template "skills/rig-review-basics.md" "# Skill: rig-review-basics
Changed upstream body.
"
  _release "v1.42.0"

  local expected="$TEMP_DIR/claude-global-skill.out"
  python3 - "$expected" <<'PY'
import json
import pathlib
import re
import sys
raw = """# Skill: rig-review-basics

> Triggered by: "review this"
> Installed at: `~/.claude/skills/rig-review-basics.md`

Body.
"""
name = "rig-review-basics"
body = raw.replace(f"~/.claude/skills/{name}.md", f"~/.claude/skills/{name}/SKILL.md")
trigger = re.search(r"^> Triggered by: (.+)$", body, re.M)
description = f"Run The Rig {name} workflow"
if trigger:
    description += f" when asked {trigger.group(1)}"
pathlib.Path(sys.argv[1]).write_text(
    f"---\nname: {name}\ndescription: {json.dumps(description)}\n---\n\n{body}",
    encoding="utf-8",
)
PY
  local baseline
  baseline="$(_sha256 "$expected")"

  _resolve --layer claude-global --rel skills/rig-review-basics/SKILL.md \
    --recorded-hash "$baseline" --render-modes "" \
    --output "$TEMP_DIR/base.out"
  [ "$status" -eq 0 ] || {
    echo "$output"
    return 1
  }
  [[ "$output" == *'"generated":true'* ]] || return 1
  [[ "$output" == *'"base_tag":"v1.41.0"'* ]] || return 1
  [ "$(_sha256 "$TEMP_DIR/base.out")" = "$baseline" ]
}

@test "historical base: replays generated Codex global skills from global sources" {
  _write_global_template "commands/rig-self-upgrade.md" "# rig-self-upgrade

Run /rig-self-upgrade.
"
  _write_global_template "skills/rig-review-basics.md" "# Skill: rig-review-basics

> Triggered by: \"review this\"

Body.
"
  mkdir -p "$SOURCE_REPO/installer"
  cp "$REPO_ROOT/installer/generate-codex-skills.py" "$SOURCE_REPO/installer/"
  _release "v1.41.0"

  local out="$TEMP_DIR/gen"
  mkdir -p "$out"
  python3 "$SOURCE_REPO/installer/generate-codex-skills.py" --output "$out" \
    --base-branch main "$SOURCE_REPO/templates/global/commands/rig-self-upgrade.md" \
    --global-skills-source "$SOURCE_REPO/templates/global/skills"
  local command_baseline skill_baseline wrapper_baseline
  command_baseline="$(_sha256 "$out/rig-self-upgrade/references/command.md")"
  wrapper_baseline="$(_sha256 "$out/rig-self-upgrade/SKILL.md")"
  skill_baseline="$(_sha256 "$out/rig-review-basics/SKILL.md")"

  # Move the checked-out templates on, so the historical replay is exercised.
  _write_global_template "commands/rig-self-upgrade.md" "# changed upstream
"
  _write_global_template "skills/rig-review-basics.md" "# changed upstream
"
  _release "v1.42.0"

  for pair in \
    ".agents/skills/rig-self-upgrade/references/command.md|$command_baseline" \
    ".agents/skills/rig-review-basics/SKILL.md|$skill_baseline" \
    "skills/rig-review-basics/SKILL.md|$skill_baseline"; do
    IFS='|' read -r rel baseline <<< "$pair"
    _resolve --layer codex-global --rel "$rel" --recorded-hash "$baseline" \
      --render-modes "" --output "$TEMP_DIR/base.out"
    [ "$status" -eq 0 ] || {
      echo "$rel failed: $output"
      return 1
    }
    [[ "$output" == *'"generated":true'* ]] || return 1
    [[ "$output" == *'"base_tag":"v1.41.0"'* ]] || return 1
    [ "$(_sha256 "$TEMP_DIR/base.out")" = "$baseline" ] || return 1
  done

  # The command wrapper is identical across both releases, so the checked-out
  # template is an equally valid proof for it; content is what matters.
  _resolve --layer codex-global \
    --rel .agents/skills/rig-self-upgrade/SKILL.md \
    --recorded-hash "$wrapper_baseline" --render-modes "" \
    --output "$TEMP_DIR/base.out"
  [ "$status" -eq 0 ] || return 1
  [[ "$output" == *'"generated":true'* ]] || return 1
  [ "$(_sha256 "$TEMP_DIR/base.out")" = "$wrapper_baseline" ]
}

# ── Hostile manifest input ───────────────────────────────────────────────────

@test "historical base: refuses a manifest path that escapes the template tree" {
  _build_history
  # `rel` comes from the target project's manifest — the file this resolver
  # exists to distrust. Without a traversal guard this is an arbitrary file
  # read anywhere the installer can reach.
  printf 'secret content\n' > "$TEMP_DIR/outside.txt"

  _resolve --rel ../../../outside.txt \
    --recorded-hash "$(_sha256_string 'secret content
')" --output "$TEMP_DIR/leaked"

  [ "$status" -eq 1 ]
  [[ "$output" == *"escapes the template tree"* ]] || return 1
  [ ! -e "$TEMP_DIR/leaked" ]
}

@test "historical base: refuses an absolute manifest path" {
  _build_history

  _resolve --rel /etc/hosts --recorded-hash "$(_sha256_string 'anything')"

  [ "$status" -eq 1 ]
  [[ "$output" == *"not relative"* ]] || return 1
}

@test "historical base: refuses a manifest path with an embedded traversal" {
  _build_history

  _resolve --rel .claude/commands/../../../../outside.txt \
    --recorded-hash "$(_sha256_string 'anything')"

  [ "$status" -eq 1 ]
  [[ "$output" == *"escapes the template tree"* ]] || return 1
}

# ── I/O failures stay on the JSON contract ───────────────────────────────────

@test "historical base: an unwritable output path reports JSON, not a traceback" {
  _build_history
  local baseline
  baseline="$(_sha256_string "# wrap v1.14.0
Original body.
")"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$baseline" \
    --output "$TEMP_DIR/no-such-dir/base.out"

  # Exit 2 is the I/O code; exit 1 would misreport this as a refusal.
  [ "$status" -eq 2 ]
  [[ "$output" != *"Traceback"* ]] || return 1
  echo "$output" | python3 -c 'import json,sys; json.loads(sys.stdin.read())'
}

# ── Generated mirrors: a gap at one revision is not a dead end ───────────────

@test "historical base: keeps scanning when a command is absent at a newer tag" {
  # v1.10.0 has the command (and is the provable base); v1.11.0 removes it.
  # Aborting the scan at v1.11.0 would refuse a base v1.10.0 reproduces exactly.
  _write_template ".claude/commands/wrap.md" "# wrap

Original.
"
  mkdir -p "$SOURCE_REPO/installer"
  cp "$REPO_ROOT/installer/generate-codex-skills.py" "$SOURCE_REPO/installer/"
  _release "v1.10.0"

  local out="$TEMP_DIR/gen"
  mkdir -p "$out"
  python3 "$SOURCE_REPO/installer/generate-codex-skills.py" --output "$out" \
    --base-branch develop "$SOURCE_REPO/templates/project/.claude/commands/wrap.md"
  local baseline
  baseline="$(_sha256 "$out/wrap/references/command.md")"

  rm "$SOURCE_REPO/templates/project/.claude/commands/wrap.md"
  _write_template ".claude/commands/other.md" "# other
"
  _release "v1.11.0"

  _resolve --rel .agents/skills/wrap/references/command.md \
    --recorded-hash "$baseline" --base-branch develop

  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.10.0"'* ]] || return 1
}

# ── Refusals: never guess ────────────────────────────────────────────────────

@test "historical base: refuses when no revision reproduces the recorded baseline" {
  _build_history

  _resolve --rel .claude/commands/wrap.md \
    --recorded-hash "$(_sha256_string 'content that was never released')"

  [ "$status" -eq 1 ]
  [[ "$output" == *'"ok":false'* ]] || return 1
  [[ "$output" == *"no historical revision reproduces the recorded baseline"* ]] || return 1
  [[ "$output" == *'"repair_guidance"'* ]] || return 1
}

@test "historical base: refusal names how many revisions were scanned" {
  _build_history

  _resolve --rel .claude/commands/wrap.md \
    --recorded-hash "$(_sha256_string 'never released')"

  [ "$status" -eq 1 ]
  # Each distinct released revision of this file. The checked-out template is
  # examined first but is not a tag, so it is not included in this count.
  [[ "$output" == *'"tags_scanned":3'* ]] || return 1
}

@test "historical base: writes no output file when it refuses" {
  _build_history

  _resolve --rel .claude/commands/wrap.md \
    --recorded-hash "$(_sha256_string 'never released')" \
    --output "$TEMP_DIR/should-not-exist"

  [ "$status" -eq 1 ]
  [ ! -e "$TEMP_DIR/should-not-exist" ]
}

@test "historical base: refuses a path with no template of record" {
  _build_history

  _resolve --rel .rig/memory/PROGRESS.md \
    --recorded-hash "$(_sha256_string 'anything')"

  [ "$status" -eq 1 ]
  [[ "$output" == *"no historical template exists"* ]] || return 1
}

@test "historical base: refuses when the installer source is not a git work tree" {
  mkdir -p "$TEMP_DIR/not-a-repo"

  run python3 "$RESOLVER" --source-repo "$TEMP_DIR/not-a-repo" \
    --rel .claude/commands/wrap.md \
    --recorded-hash "$(_sha256_string 'anything')"

  [ "$status" -eq 1 ]
  [[ "$output" == *"not a git work tree"* ]] || return 1
}

@test "historical base: refuses when the installer source exposes no release tags" {
  _write_template ".claude/commands/wrap.md" "# wrap
"
  git -C "$SOURCE_REPO" add -A
  git -C "$SOURCE_REPO" commit -qm "no tags"

  _resolve --rel .claude/commands/wrap.md \
    --recorded-hash "$(_sha256_string 'anything')"

  [ "$status" -eq 1 ]
  [[ "$output" == *"no release tags"* ]] || return 1
}

@test "historical base: refuses a malformed recorded hash" {
  _build_history

  _resolve --rel .claude/commands/wrap.md --recorded-hash "not-a-sha256"

  [ "$status" -eq 1 ]
  [[ "$output" == *"not a SHA256 hex digest"* ]] || return 1
}

@test "historical base: emits exactly one machine-readable JSON line" {
  _build_history
  local baseline
  baseline="$(_sha256_string "# wrap v1.14.0
Original body.
")"

  _resolve --rel .claude/commands/wrap.md --recorded-hash "$baseline"

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" = "1" ]
  echo "$output" | python3 -c 'import json,sys; json.loads(sys.stdin.read())'
}

# ── pilot-shaped end-to-end fixture ───────────────────────────────────────

@test "pilot-shaped fixture: every legacy flat-manifest baseline resolves" {
  _build_history

  # A legacy flat manifest: sha256 + path, no provenance whatsoever. This is
  # exactly the shape that blocked the v1.29.0 rollout.
  local manifest="$TEMP_DIR/.rig-manifest"
  {
    echo "# The Rig manifest"
    echo "$(_sha256_string "# wrap v1.14.0
Original body.
")  .claude/commands/wrap.md"
    echo "$(_sha256_string '#!/usr/bin/env bash
echo v1.14.0
')  .claude/hooks/stop.sh"
    echo "$(_sha256_string 'title = "rig"
[allowlist]
description = "v1.14.0"
')  .gitleaks.toml"
  } > "$manifest"

  local resolved=0 total=0 line hash rel
  while read -r line; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    hash="${line%% *}"
    rel="${line##* }"
    total=$((total + 1))
    if python3 "$RESOLVER" --source-repo "$SOURCE_REPO" --rel "$rel" \
        --recorded-hash "$hash" >/dev/null 2>&1; then
      resolved=$((resolved + 1))
    fi
  done < "$manifest"

  [ "$total" -eq 3 ]
  [ "$resolved" -eq 3 ]
}

@test "pilot-shaped fixture: resolving a base mutates nothing in the source" {
  _build_history
  local before
  before="$(git -C "$SOURCE_REPO" status --porcelain)"

  _resolve --rel .claude/commands/wrap.md \
    --recorded-hash "$(_sha256_string "# wrap v1.14.0
Original body.
")" --output "$TEMP_DIR/base.out"

  [ "$status" -eq 0 ]
  [ "$(git -C "$SOURCE_REPO" status --porcelain)" = "$before" ]
  [ "$(git -C "$SOURCE_REPO" rev-parse HEAD)" = "$(git -C "$SOURCE_REPO" rev-parse v1.29.0)" ]
}

# ── #963: a baseline recorded before a project value changed ───────────────

@test "recorded render values reproduce a baseline after a base-branch change" {
  _write_template ".claude/commands/ship.md" "--base [BASE_BRANCH]
"
  git -C "$SOURCE_REPO" add -A
  git -C "$SOURCE_REPO" commit -qm "template"
  git -C "$SOURCE_REPO" tag v1.0.0

  local baseline
  baseline="$(_sha256_string "--base develop
")"

  # The manifest recorded the values this baseline was rendered with. Today's
  # project value is main, so only the recorded set can reproduce it.
  run python3 "$RESOLVER" --source-repo "$SOURCE_REPO" \
    --rel .claude/commands/ship.md --recorded-hash "$baseline" \
    --repo-root "$TEMP_DIR/project" --base-branch main \
    --project-name Test --recorded-render '{"base_branch":"develop"}'
  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_source":"worktree"'* ]] || return 1
}

@test "a legacy baseline with a changed base branch names the cause" {
  _write_template ".claude/commands/ship.md" "--base [BASE_BRANCH]
"
  git -C "$SOURCE_REPO" add -A
  git -C "$SOURCE_REPO" commit -qm "template"
  git -C "$SOURCE_REPO" tag v1.0.0

  local baseline
  baseline="$(_sha256_string "--base develop
")"

  # No recorded render values: the old value is unrecoverable, so the refusal
  # must name [BASE_BRANCH] instead of the generic no-historical-base text.
  run python3 "$RESOLVER" --source-repo "$SOURCE_REPO" \
    --rel .claude/commands/ship.md --recorded-hash "$baseline" \
    --repo-root "$TEMP_DIR/project" --base-branch main \
    --project-name Test
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not record"* ]] || return 1
  [[ "$output" == *"[BASE_BRANCH]"* ]] || return 1
}

@test "legacy base recovery extracts an old branch only when its rendered hash matches" {
  _write_template ".claude/commands/ship.md" "--base [BASE_BRANCH]
"
  _release v1.35.0
  mkdir -p "$TEMP_DIR/project/.claude/commands"
  printf '%s\n' '<!-- local note -->' '--base release/old' \
    > "$TEMP_DIR/project/.claude/commands/ship.md"
  local baseline
  baseline="$(_sha256_string "--base release/old
")"
  _resolve --rel .claude/commands/ship.md --recorded-hash "$baseline" \
    --repo-root "$TEMP_DIR/project" --current "$TEMP_DIR/project/.claude/commands/ship.md" \
    --base-branch develop --render-modes base --output "$TEMP_DIR/legacy-base.out"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$TEMP_DIR/legacy-base.out")" = '--base release/old' ]

  _resolve --rel .claude/commands/ship.md \
    --recorded-hash "$(_sha256_string 'unrelated forged hash')" \
    --repo-root "$TEMP_DIR/project" --current "$TEMP_DIR/project/.claude/commands/ship.md" \
    --base-branch develop --render-modes base
  [ "$status" -eq 1 ]
}

@test "legacy base recovery refuses when no old value survives on disk" {
  _write_template ".claude/commands/ship.md" "--base [BASE_BRANCH]
"
  _release v1.35.0
  mkdir -p "$TEMP_DIR/project/.claude/commands"
  printf '%s\n' '<!-- replaced all base lines -->' \
    > "$TEMP_DIR/project/.claude/commands/ship.md"
  _resolve --rel .claude/commands/ship.md \
    --recorded-hash "$(_sha256_string "--base release/old
")" \
    --repo-root "$TEMP_DIR/project" --current "$TEMP_DIR/project/.claude/commands/ship.md" \
    --base-branch develop --render-modes base
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not record"* ]] || return 1
}

@test "legacy base inference bounds work on ambiguous large files" {
  run python3 - "$RESOLVER" "$TEMP_DIR" <<'PY'
import importlib.util
import pathlib
import subprocess
import sys
from types import SimpleNamespace

spec = importlib.util.spec_from_file_location("historical_base", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
project = pathlib.Path(sys.argv[2]) / "project"
project.mkdir()
subprocess.run(["git", "-C", str(project), "init", "-q"], check=True)
current = project / "ship.md"
raw = "".join(f"prefix{i:03d} [BASE_BRANCH] suffix\n" for i in range(64)).encode()
current.write_text("noise\n" * 512 + "prefix063 release/old suffix\n")
args = SimpleNamespace(render_modes="base", recorded_render=None,
                       current=str(current), repo_root=str(project))
# A very late match is not worth an unbounded scan; the manifest proof will
# fail closed. A nearby match still recovers an ordinary legacy branch.
assert module.legacy_base_candidates(args, raw) == ["main"]
current.write_text("prefix000 release/old suffix\n" + "noise\n" * 512)
assert module.legacy_base_candidates(args, raw) == ["main", "release/old"]
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "legacy generated Codex mirror recovers the old base branch" {
  _write_template ".claude/commands/ship.md" "--base [BASE_BRANCH]
See https://github.com/[UPSTREAM_REPO]
"
  mkdir -p "$SOURCE_REPO/installer"
  cp "$REPO_ROOT/installer/generate-codex-skills.py" "$SOURCE_REPO/installer/"
  printf 'old/rig\n' > "$SOURCE_REPO/installer/upstream-repo.txt"
  _release v1.35.0
  printf 'new/rig\n' > "$SOURCE_REPO/installer/upstream-repo.txt"
  local generated="$TEMP_DIR/generated"
  RIG_UPSTREAM_REPO=old/rig python3 "$SOURCE_REPO/installer/generate-codex-skills.py" --output "$generated" \
    --base-branch release/old "$SOURCE_REPO/templates/project/.claude/commands/ship.md"
  local baseline="$(_sha256 "$generated/ship/references/command.md")"
  mkdir -p "$TEMP_DIR/project/.agents/skills/ship/references"
  cp "$generated/ship/references/command.md" \
    "$TEMP_DIR/project/.agents/skills/ship/references/command.md"
  _resolve --rel .agents/skills/ship/references/command.md \
    --recorded-hash "$baseline" --repo-root "$TEMP_DIR/project" \
    --current "$TEMP_DIR/project/.agents/skills/ship/references/command.md" \
    --base-branch develop --render-modes 'base upstream' \
    --output "$TEMP_DIR/generated-base.out"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(_sha256 "$TEMP_DIR/generated-base.out")" = "$baseline" ]
}

@test "a path's render modes substitute only the placeholders it receives" {
  _write_template ".claude/commands/upgrade.md" "--base [BASE_BRANCH]
see https://github.com/[UPSTREAM_REPO]/x
"
  git -C "$SOURCE_REPO" add -A
  git -C "$SOURCE_REPO" commit -qm "mixed template"
  git -C "$SOURCE_REPO" tag v1.0.0

  # The installer substitutes upstream only on this path; base stays literal.
  local baseline
  baseline="$(_sha256_string "--base [BASE_BRANCH]
see https://github.com/old/rig/x
")"

  run python3 "$RESOLVER" --source-repo "$SOURCE_REPO" \
    --rel .claude/commands/upgrade.md --recorded-hash "$baseline" \
    --repo-root "$TEMP_DIR/project" --base-branch main \
    --project-name Test --render-modes upstream \
    --recorded-render '{"upstream_repo":"old/rig"}'
  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_source":"worktree"'* ]] || return 1
}

@test "a verbatim path does not claim a base-branch cause" {
  _write_template ".rig/processes/UPGRADE_WORKFLOW.md" "--base [BASE_BRANCH]
"
  git -C "$SOURCE_REPO" add -A
  git -C "$SOURCE_REPO" commit -qm "verbatim template"
  git -C "$SOURCE_REPO" tag v1.0.0

  run python3 "$RESOLVER" --source-repo "$SOURCE_REPO" \
    --rel .rig/processes/UPGRADE_WORKFLOW.md \
    --recorded-hash "$(_sha256_string 'nothing that was ever released')" \
    --repo-root "$TEMP_DIR/project" --base-branch main \
    --project-name Test --render-modes ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"no historical revision reproduces"* ]] || return 1
  if [[ "$output" == *"[BASE_BRANCH]"* ]]; then
    echo "verbatim file wrongly claims a base-branch cause"
    return 1
  fi
}

@test "a legacy baseline recovers the install-time upstream slug from the tag" {
  _write_template ".claude/commands/help.md" "see https://github.com/[UPSTREAM_REPO]/blob/main/docs/glossary.md
"
  mkdir -p "$SOURCE_REPO/installer"
  printf 'old/rig\n' > "$SOURCE_REPO/installer/upstream-repo.txt"
  _release v1.0.0

  # The source retargets after the install; the template is unchanged, so only
  # the tag's own slug can reproduce the baseline.
  printf 'new/rig\n' > "$SOURCE_REPO/installer/upstream-repo.txt"
  _release v1.1.0

  local baseline
  baseline="$(_sha256_string "see https://github.com/old/rig/blob/main/docs/glossary.md
")"

  run python3 "$RESOLVER" --source-repo "$SOURCE_REPO" \
    --rel .claude/commands/help.md --recorded-hash "$baseline" \
    --repo-root "$TEMP_DIR/project" --base-branch main \
    --project-name Test
  [ "$status" -eq 0 ]
  [[ "$output" == *'"base_tag":"v1.0.0"'* ]] || return 1
  [[ "$output" == *'"base_source":"recorded-baseline"'* ]] || return 1
}

# ── #971: a retired path has no current template to describe it ──────────────

@test "a retired path widens to the legacy rendering after the restricted attempt fails" {
  # A pre-rename command received [BASE_BRANCH] from the installer of its own
  # release. Today's allowlist has no entry for that name, so --render-modes ""
  # (accurate: no current template) would try the raw bytes only and refuse an
  # untouched file's baseline.
  _write_template ".claude/commands/ship.md" "--base [BASE_BRANCH]
"
  _release v1.0.0

  local baseline
  baseline="$(_sha256_string "--base main
")"

  # Without the marker the path is treated as current: no widening, refusal.
  _resolve --rel .claude/commands/ship.md --recorded-hash "$baseline" \
    --repo-root "$TEMP_DIR/project" --base-branch main --project-name Test \
    --render-modes "" --output "$TEMP_DIR/before.out"
  [ "$status" -eq 1 ]

  # The caller marks it retired (no current template); the second attempt is
  # the legacy all-placeholder rendering that release actually wrote.
  _resolve --rel .claude/commands/ship.md --recorded-hash "$baseline" \
    --repo-root "$TEMP_DIR/project" --base-branch main --project-name Test \
    --render-modes "" --retired-path --output "$TEMP_DIR/after.out"
  [ "$status" -eq 0 ] || return 1
  [ "$(cat "$TEMP_DIR/after.out")" = "--base main" ]
}

@test "a retired path's mode-restricted attempt is not displaced by the legacy rendering" {
  # A retired path widens only as a *second* attempt. A baseline that today's
  # per-path policy can prove must still be proven that way: the wider set can
  # produce a different rendering (here [BASE_BRANCH] would also be
  # substituted), which must not mask the correct, restricted one.
  _write_template ".claude/commands/help.md" "--base [BASE_BRANCH]
see https://github.com/[UPSTREAM_REPO]/x
"
  _release v1.0.0

  local baseline
  baseline="$(_sha256_string "--base [BASE_BRANCH]
see https://github.com/old/rig/x
")"

  _resolve --rel .claude/commands/help.md --recorded-hash "$baseline" \
    --repo-root "$TEMP_DIR/project" --base-branch main --project-name Test \
    --render-modes upstream --recorded-render '{"upstream_repo":"old/rig"}' \
    --retired-path --output "$TEMP_DIR/restricted.out"
  [ "$status" -eq 0 ] || return 1
  [ "$(cat "$TEMP_DIR/restricted.out")" = "--base [BASE_BRANCH]
see https://github.com/old/rig/x" ]
}

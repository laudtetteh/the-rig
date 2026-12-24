#!/usr/bin/env bats
#
# tests/test_provider_governance_coverage.bats
#
# T7 of the 2026-12-06 provider audit (#986): a governance surface that names
# the supported providers must name all of them, or say out loud that it is
# scoped or defer to the authoritative declaration. The audit exists because
# nothing detected a two-provider claim: the product ships Claude Code, Codex,
# and OpenCode, and prose kept describing "Claude and Codex" as the set.
#
# The supported set is read from installer/capabilities.v1.json — the same
# manifest the installer and doctor use — never hard-coded here. Each surface
# is registered with one mode:
#
#   all          name every supported provider (a coverage claim).
#   claim        name none, one, or all of them. Naming two or more without the
#                rest is a supported-set claim, and fails unless the file
#                defers to the support matrix.
#   deferred     name a subset, and explicitly point at
#                installer/capabilities.v1.json or the parity/support matrix.
#                This is the T8 global-layer case: OpenCode has no Rig global
#                layer, so the global rule templates name the two roots that
#                exist and defer the declaration to the manifest.
#   scoped:<id>  a surface that exists for exactly one provider, e.g. the global
#                brain installed at the Claude config root. It may name that
#                provider alone, or all three, but it may not quietly grow a
#                second provider without the third — that is how the two-
#                provider drift starts.
#
# Boundary with the neighbouring guards:
#   - test_provider_text_paths.bats holds command/skill *path* prefixes and the
#     "both providers"/"either provider" grouping phrases in provider text.
#   - test_opencode_claim_consistency.bats holds capability-manifest claims
#     (delivered vs. gated) against the adapters and docs.
#   - This file holds provider *coverage* in the governance prose surfaces the
#     audit named (T3 rules/processes, T8 global rule roots), the two shipped
#     brains, the command templates that claim all-provider behaviour, the
#     repository docs index, and the release/verification docs. It does not
#     re-scan paths or capability statuses.
#
# Registry drift is also a failure: every command template that claims all
# supported providers must be registered, and every registered file must exist.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

# Runs the coverage checker against a repository root. `check` reports every
# violation; `copy` stages the registered surface set into a scratch tree so a
# test can seed a failure without editing the checkout.
provider_coverage() {
  python3 - "$@" <<'PY'
import json
import pathlib
import re
import shutil
import sys

PROVIDER_WORDS = {"claude": "Claude", "codex": "Codex", "opencode": "OpenCode"}

# A surface that names a subset defers only by naming the declaration that is
# authoritative for the provider set. A passing mention of a provider document
# elsewhere on the page does not count: the token must be one of these.
DEFERRAL = re.compile(
    r"installer/capabilities\.v1\.json"
    r"|capabilit(?:y|ies) manifest"
    r"|support matrix"
    r"|parity matrix"
    r"|opencode-parity-acceptance-matrix\.md"
)

# Command templates that state what every provider runs. A template enters the
# list when it claims all-provider behaviour, not when it describes one
# adapter's invocation form.
COMMANDS = (
    "rig-audit-claims", "rig-self-doctor", "rig-help", "rig-learn", "rig-self-improve",
    "rig-execute", "rig-ship", "rig-skills", "rig-status", "rig-loose-ends",
    "rig-task", "rig-self-upgrade", "rig-verify", "rig-vibe", "rig-watch-ci", "rig-session-end",
    "rig-sessions", "rig-session-retention",
)


def supported(root):
    manifest = root / "installer/capabilities.v1.json"
    data = json.loads(manifest.read_text(encoding="utf-8"))
    ids = {agent for row in data["capabilities"] for agent in row.get("agents", [])}
    unknown = ids - set(PROVIDER_WORDS)
    if unknown:
        raise SystemExit(
            f"installer/capabilities.v1.json declares {sorted(unknown)}; "
            "teach this guard the new provider's name before shipping it"
        )
    return ids


def registry(root):
    """Return {relative path: mode} for every guarded governance surface."""
    surfaces = {
        # The shipped project brain states the product's provider scope.
        "templates/project/CLAUDE.md": "all",
        # The global brain is installed only at the Claude config root and is
        # injected only by Claude Code; Codex and OpenCode read their own roots.
        "templates/global/CLAUDE.md": "scoped:claude",
        # The repository docs index exists to make provider contracts findable.
        "docs/INDEX.md": "all",
        # Release gates apply to every provider, so a partial provider set here
        # would silently shrink the release contract.
        "docs/release-verification.md": "claim",
    }
    for directory, mode in (
        ("templates/global/rig-rules", "deferred"),
        ("templates/project/.rig/rules", "claim"),
        ("templates/project/.rig/processes", "claim"),
    ):
        for path in sorted((root / directory).glob("*.md")):
            surfaces[str(path.relative_to(root))] = mode
    for command in COMMANDS:
        surfaces[f"templates/project/.claude/commands/{command}.md"] = "all"
    return surfaces


def names(text):
    return {agent for agent, word in PROVIDER_WORDS.items() if word in text}


def describe(agents):
    return ", ".join(PROVIDER_WORDS[agent] for agent in sorted(agents)) or "none"


def check(root):
    providers = supported(root)
    surfaces = registry(root)
    problems = []
    for relative, mode in sorted(surfaces.items()):
        path = root / relative
        if not path.is_file():
            problems.append(f"{relative}: registered governance surface is missing")
            continue
        text = path.read_text(encoding="utf-8")
        found = names(text)
        if mode == "all":
            if found == providers:
                continue
            missing = describe(providers - found)
            problems.append(f"{relative}: missing {missing} (names {describe(found)})")
        elif mode == "deferred":
            # A surface with no provider claim needs no deferral; one that names
            # the full set is complete. A subset must point at the declaration.
            if not found or found == providers or DEFERRAL.search(text):
                continue
            problems.append(
                f"{relative}: names {describe(found)} with no explicit deferral to "
                "installer/capabilities.v1.json or the support matrix"
            )
        elif mode.startswith("scoped:"):
            scope = mode.split(":", 1)[1]
            if found in ({scope}, providers, set()):
                continue
            problems.append(
                f"{relative}: scoped to {PROVIDER_WORDS[scope]} but names "
                f"{describe(found)}; missing {describe(providers - found)}"
            )
        elif mode == "claim":
            if len(found) < 2 or found == providers or DEFERRAL.search(text):
                continue
            problems.append(
                f"{relative}: names {describe(found)} as a supported set; "
                f"missing {describe(providers - found)}"
            )
        else:
            problems.append(f"{relative}: unknown registry mode {mode!r}")

    # A new command template that claims all providers must be registered, or a
    # later drop from it would go unseen.
    for path in sorted((root / "templates/project/.claude/commands").glob("*.md")):
        relative = str(path.relative_to(root))
        if relative in surfaces:
            continue
        found = names(path.read_text(encoding="utf-8"))
        if found == providers:
            problems.append(
                f"{relative}: claims all supported providers but is not registered "
                "in this guard"
            )

    if problems:
        print("\n".join(problems))
        raise SystemExit(1)
    print(f"checked {len(surfaces)} governance surfaces for "
          f"{describe(providers)} coverage")


def copy(root, destination):
    destination = pathlib.Path(destination)
    files = dict.fromkeys(registry(root))
    files["installer/capabilities.v1.json"] = None
    for relative in files:
        source = root / relative
        target = destination / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)


command = sys.argv[1]
if command == "check":
    check(pathlib.Path(sys.argv[2]))
elif command == "copy":
    copy(pathlib.Path(sys.argv[2]), sys.argv[3])
else:
    raise SystemExit(f"unknown command {command!r}")
PY
}

setup() {
  FIXTURE="$(mktemp -d)"
}

teardown() { rm -rf "$FIXTURE"; }

stage_surfaces() {
  provider_coverage copy "$REPO_ROOT" "$FIXTURE"
}

# Rewrites one staged file with every mention of a provider removed, so the
# seeded failure is the provider's absence rather than a hand-written fixture.
drop_provider() {
  python3 - "$1" "$2" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
if sys.argv[2] not in text:
    raise SystemExit(f"{path}: seed provider {sys.argv[2]!r} was not present")
path.write_text(text.replace(sys.argv[2], ""), encoding="utf-8")
PY
}

@test "the shipped governance tree names every supported provider" {
  run provider_coverage check "$REPO_ROOT"
  if [ "$status" -ne 0 ]; then printf '%s\n' "$output"; return 1; fi
  [[ "$output" == *"checked "*"governance surfaces"* ]] || return 1
}

@test "a brain file that drops a supported provider fails" {
  stage_surfaces
  run provider_coverage check "$FIXTURE"
  [ "$status" -eq 0 ]
  drop_provider "$FIXTURE/templates/project/CLAUDE.md" OpenCode
  run provider_coverage check "$FIXTURE"
  [ "$status" -ne 0 ]
  printf '%s\n' "$output"
  printf '%s' "$output" | grep -Fq "templates/project/CLAUDE.md: missing OpenCode" || return 1
}

@test "a command template that drops a supported provider fails" {
  stage_surfaces
  run provider_coverage check "$FIXTURE"
  [ "$status" -eq 0 ]
  drop_provider "$FIXTURE/templates/project/.claude/commands/rig-verify.md" OpenCode
  run provider_coverage check "$FIXTURE"
  [ "$status" -ne 0 ]
  printf '%s\n' "$output"
  printf '%s' "$output" \
    | grep -Fq "templates/project/.claude/commands/rig-verify.md: missing OpenCode" || return 1
}

@test "the docs index that drops a supported provider fails" {
  stage_surfaces
  run provider_coverage check "$FIXTURE"
  [ "$status" -eq 0 ]
  drop_provider "$FIXTURE/docs/INDEX.md" OpenCode
  run provider_coverage check "$FIXTURE"
  [ "$status" -ne 0 ]
  printf '%s\n' "$output"
  printf '%s' "$output" | grep -Fq "docs/INDEX.md: missing OpenCode" || return 1
}

@test "a scoped surface may not grow a second provider without the third" {
  stage_surfaces
  run provider_coverage check "$FIXTURE"
  [ "$status" -eq 0 ]
  # The global brain is Claude Code's; saying Codex loads it too would make it
  # a two-provider claim, and OpenCode would still be missing.
  printf '\nCodex loads a project AGENTS.md first.\n' \
    >> "$FIXTURE/templates/global/CLAUDE.md"
  run provider_coverage check "$FIXTURE"
  [ "$status" -ne 0 ]
  printf '%s\n' "$output"
  printf '%s' "$output" | grep -Fq "templates/global/CLAUDE.md: scoped to Claude" || return 1
  printf '%s' "$output" | grep -Fq "missing OpenCode" || return 1
}

@test "a global rule subset without its deferral fails" {
  stage_surfaces
  run provider_coverage check "$FIXTURE"
  [ "$status" -eq 0 ]
  # The global rule templates name the Claude and Codex roots and defer the
  # declaration to the capability manifest. Remove the deferral and the
  # two-provider subset is a claim again.
  python3 - "$FIXTURE/templates/global/rig-rules/global-skills.md" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
token = "installer/capabilities.v1.json"
if token not in text:
    raise SystemExit(f"{path}: deferral token {token!r} was not present")
path.write_text(text.replace(token, "the capability list"), encoding="utf-8")
PY
  run provider_coverage check "$FIXTURE"
  [ "$status" -ne 0 ]
  printf '%s\n' "$output"
  printf '%s' "$output" \
    | grep -Fq "templates/global/rig-rules/global-skills.md: names Claude, Codex with no explicit deferral" \
    || return 1
}

@test "a two-provider claim in a rule template fails and a neutral one does not" {
  stage_surfaces
  run provider_coverage check "$FIXTURE"
  [ "$status" -eq 0 ]
  # security.md and git-conventions.md are provider-neutral; the passing check
  # above is the no-false-positive half. Appending a two-provider claim to a
  # neutral rule must fail.
  printf '\nClaude and Codex share this rule.\n' \
    >> "$FIXTURE/templates/project/.rig/rules/coding-standards.md"
  run provider_coverage check "$FIXTURE"
  [ "$status" -ne 0 ]
  printf '%s\n' "$output"
  printf '%s' "$output" \
    | grep -Fq "templates/project/.rig/rules/coding-standards.md: names Claude, Codex" || return 1
  printf '%s' "$output" | grep -Fq "missing OpenCode" || return 1
}

@test "an unregistered command that claims every provider fails" {
  stage_surfaces
  run provider_coverage check "$FIXTURE"
  [ "$status" -eq 0 ]
  printf '# Command: /rig-fixture\n\nClaude Code, Codex, and OpenCode all run this.\n' \
    > "$FIXTURE/templates/project/.claude/commands/rig-fixture.md"
  run provider_coverage check "$FIXTURE"
  [ "$status" -ne 0 ]
  printf '%s\n' "$output"
  printf '%s' "$output" \
    | grep -Fq "templates/project/.claude/commands/rig-fixture.md: claims all supported providers but is not registered" \
    || return 1
}

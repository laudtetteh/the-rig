#!/usr/bin/env bash
# install.sh — The Rig installer
#
# Deploys The Rig's templates to your machine and/or a target project.
#
# Usage:
#   ./install.sh                  # Interactive mode — prompts for everything
#   ./install.sh --global-only    # Install the global layer: Claude Code instruction layer by default, plus any selected Codex skills (CLAUDE_CONFIG_DIR, default ~/.claude/)
#   ./install.sh --project-only   # Scaffold project layer only
#   ./install.sh --help           # Show usage
#   ./install.sh --version        # Print version and exit
#
# Requirements: bash 3.2+, coreutils (cp, mkdir, chmod, sed)
# Optional: gitleaks (for secret scanning), npm/npx (for Husky)

set -euo pipefail

# ── Colours ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
RESET='\033[0m'

# ── Helpers ───────────────────────────────────────────────────────────────────
# AGENT_MODE gates human-oriented stdout so agent-plan/agent-upgrade can emit a
# single machine-readable JSON document. Declared here (before first use) since
# these wrappers are defined at the very top of the script; the real value is
# set later during flag parsing. error() always writes to stderr, so it is
# never gated — fatal diagnostics must remain visible even in agent mode.
AGENT_MODE="${AGENT_MODE:-}"
info()    { [[ -n "$AGENT_MODE" ]] && return 0; echo -e "${BLUE}→${RESET} $*"; }
success() { [[ -n "$AGENT_MODE" ]] && return 0; echo -e "${GREEN}✓${RESET} $*"; }
warn()    { [[ -n "$AGENT_MODE" ]] && return 0; echo -e "${YELLOW}!${RESET} $*"; }
error()   { echo -e "${RED}✗${RESET} $*" >&2; }
bold()    { [[ -n "$AGENT_MODE" ]] && return 0; echo -e "${BOLD}$*${RESET}"; }
ask()     { [[ -n "$AGENT_MODE" ]] && return 0; echo -e "${BOLD}?${RESET} $*"; }
# Blank-line spacer for human-readable narrative sections. Retro-audit
# finding, PR #446: bare `echo ""` calls used purely for visual spacing were
# never routed through this file's own AGENT_MODE self-gating convention
# (every other narrative output helper above already is), so a real
# agent-plan/agent-upgrade run leaked several blank lines onto stdout ahead
# of its single documented JSON line -- a caller doing
# json.loads(stdout.strip().splitlines()[0]) still breaks on blank lines
# preceding the real content, and any strict "stdout is exactly one line"
# consumer breaks outright.
blank()   { [[ -n "$AGENT_MODE" ]] && return 0; echo ""; }

# ── Per-run temporary files (issue #724) ──────────────────────────────────────
# BSD mktemp replaces only a trailing run of X's, so a template such as
# /tmp/rig-settings-XXXXXX.json was created literally on macOS and two
# concurrent installs collided on one path. Every installer temp file now lives
# in one private directory per run, under $TMPDIR, with the X run last. The
# directory is created here, before anything can fail, so the EXIT trap can
# always remove what an early `set -e` exit left behind.
RIG_RUN_TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/rig-install.XXXXXX")"

# Print the path of a new empty file in this run's temp directory.
rig_temp_file() {
  mktemp "${RIG_RUN_TMPDIR}/$1.XXXXXX"
}

# EXIT handler for the whole installer. Legacy-adoption rollback (defined
# further down) runs first, with the installer's real exit status, then the
# per-run temp directory is removed.
rig_on_exit() {
  local status=$?
  if declare -F cleanup_legacy_adoption_on_exit >/dev/null; then
    cleanup_legacy_adoption_on_exit "$status" || true
  fi
  [[ -n "${RIG_RUN_TMPDIR:-}" && -d "$RIG_RUN_TMPDIR" ]] && rm -rf "$RIG_RUN_TMPDIR"
  return 0
}
trap rig_on_exit EXIT

# ── Interactive intent (issue #880) ──────────────────────────────────────────
# The installer asks questions in two shapes: confirmations, which have a safe
# documented default, and genuine choice menus (intent, strategy, agent target,
# tracking, components), which do not. A run may only do either when the
# operator did not already decide the run with flags. The whole rule lives
# here so every prompt site agrees:
#
#   interactive  = stdin is a terminal
#                  AND not agent-plan/agent-upgrade
#                  AND not --preflight/--json
#                  AND (the operator opened the intent menu, OR
#                       --strategy interactive was requested, OR
#                       none of --strategy/--target/--project-only/--global-only
#                       was passed)
#
# `--strategy interactive` is deliberately treated as interactive intent: it is
# itself a request to be asked per file. Any other explicit --strategy, or any
# --target/--project-only/--global-only, means the caller decided the run, so a
# tty must not block waiting for an answer the flags already imply.
#
# Audit of the prompt sites this gates (site → explicit-flag behavior):
#   * notification opt-in (main flow) → takes "off", states it
#   * stale-installer drift menu → warns and continues, like piped stdin
#   * intent/strategy/agent/tracking/component menus → suppressed; documented
#     defaults are taken (strategy falls back to the flag, agent to claude,
#     tracking to stealth, components to all)
#   * target/name/base-branch inputs → take their documented defaults
#   * every confirm() caller → takes its documented non-interactive default
#     (for file overwrites, the same one a non-tty CI run already took). Two
#     destructive questions deliberately default to "keep" instead: removing a
#     stale in-repo .rig/ (unless --tracking stealth|external or --rig-dir
#     explicitly requested the migration), and removing the installer's own
#     source tree on a tty with explicit flags (piped/CI stdin keeps its
#     historical remove default).
#   * per-file interactive-strategy prompt → only reachable for
#     --strategy interactive or an intent-menu Custom run
# The only prompt still reachable with an explicit flag is the intent menu when
# --strategy is absent: it selects the strategy, the run is not determined
# without it, and it is a menu rather than a confirmation.
installer_interactive() {
  [[ -t 0 ]] || return 1
  [[ -z "${AGENT_MODE:-}" ]] || return 1
  [[ "${PREFLIGHT_ONLY:-false}" != true ]] || return 1
  [[ "${JSON_OUTPUT:-false}" != true ]] || return 1
  [[ "${_INTENT_MENU_USED:-false}" != true ]] || return 0
  if [[ "${_FLAG_STRATEGY:-}" == "interactive" || "${COLLISION_STRATEGY:-}" == "interactive" ]]; then
    return 0
  fi
  [[ -z "${_FLAG_STRATEGY:-}" ]] || return 1
  [[ -z "${_FLAG_TARGET:-}" ]] || return 1
  [[ "${_FLAG_PROJECT_ONLY:-false}" != true ]] || return 1
  [[ "${_FLAG_GLOBAL_ONLY:-false}" != true ]] || return 1
  return 0
}

confirm() {
  local msg="$1"
  local default="${2:-n}"
  local prompt
  if [[ "$default" == "y" ]]; then prompt="[Y/n]"; else prompt="[y/N]"; fi
  # Non-interactive intent (piped stdin, agent mode, or flags that already
  # decided the run): accept the documented default without prompting. A tty
  # alone is not enough — that was the #880 bug.
  if ! installer_interactive; then
    [[ "$default" =~ ^[Yy]$ ]]
    return
  fi
  read -r -p "$(echo -e "${BOLD}?${RESET} ${msg} ${prompt} ")" answer || true
  answer="${answer:-$default}"
  [[ "$answer" =~ ^[Yy]$ ]]
}

# ── SHA256 helper ─────────────────────────────────────────────────────────────
# Portable: prefers sha256sum (Linux/GNU), falls back to shasum -a 256 (macOS).
# Returns empty string if neither is available.
sha256_file() {
  local file="$1"
  [[ -f "$file" ]] || { echo ""; return; }
  local hash=""
  if command -v sha256sum >/dev/null 2>&1; then
    hash="$(sha256sum "$file" 2>/dev/null | awk '{print $1}' || true)"
  fi
  if [[ -z "$hash" ]] && command -v shasum >/dev/null 2>&1; then
    hash="$(shasum -a 256 "$file" 2>/dev/null | awk '{print $1}' || true)"
  fi
  printf '%s\n' "$hash"
}

# Git places info/exclude and hooks in the common directory of a linked
# worktree. Resolve their actual paths rather than assuming TARGET/.git is a
# directory; avoid --path-format=absolute so older Git versions still work.
git_metadata_path() {
  local target="$1" relative="$2" resolved
  resolved="$(git -C "$target" rev-parse --git-path "$relative" 2>/dev/null)" || return 1
  [[ -n "$resolved" ]] || return 1
  case "$resolved" in
    /*) printf '%s\n' "$resolved" ;;
    *) printf '%s\n' "$(cd "$target" && pwd -P)/$resolved" ;;
  esac
}

git_common_dir() {
  local target="$1" resolved
  resolved="$(git -C "$target" rev-parse --git-common-dir 2>/dev/null)" || return 1
  [[ -n "$resolved" ]] || return 1
  case "$resolved" in
    /*) printf '%s\n' "$resolved" ;;
    *) printf '%s\n' "$(cd "$target" && pwd -P)/$resolved" ;;
  esac
}

git_hooks_dir() {
  local common
  common="$(git_common_dir "$1")" || return 1
  printf '%s/hooks\n' "$common"
}

git_exclude_contains() {
  local exclude
  exclude="$(git_metadata_path "$1" info/exclude)" || return 1
  grep -qF "$2" "$exclude" 2>/dev/null
}

# ── Rig-owned file classification ─────────────────────────────────────────────
# Returns 0 (true) if the file is infrastructure owned by The Rig (hooks, commands,
# processes). Used in overwrite mode to gate the user-modification warning — Rig-owned
# files are always overwritten silently; user-owned files prompt if customized.
# Returns 1 (false) for user-owned files (CLAUDE.md, rules, memory, tasks, github).
#
# NOTE: The manifest now tracks ALL files (not just Rig-owned), so the Upgrade
# strategy applies manifest-aware logic uniformly. is_rig_owned() is used for
# messaging/warning decisions only, not as a skip gate.
#
# Rig-owned:   bin/rig and its shipped helpers, .claude/hooks/,
#              .claude/commands/, .agents/skills/, the global Codex
#              notification helper at .agents/bin/rig-notify (#831), generated
#              .opencode/skills/rig-<name>/SKILL.md (one directory only),
#              .opencode/commands/rig-<name>.md (one file only),
#              .opencode/plugins/rig-guard.ts and .opencode/rig-guard/ (the
#              version-pinned pre-write enforcement adapter), and
#              .opencode/plugins/rig-lifecycle.ts and .opencode/rig-lifecycle/
#              (the version-pinned prompt/context + compaction observer),
#              .codex/skills/rig-sprint/SKILL.md, .codex/hooks.json, .codex/hooks/, .rig/processes/,
#              .rig/.gitignore (the repo-tracking ignore manifest for runtime state),
#              .rig/rules/protected-paths.txt, .husky/, .gitleaks.toml,
#              .git/hooks/ (stealth-mode installed hook scripts only), and the
#              global-layer rig-rules/*.md on-demand rule files (#798)
# User-owned:  CLAUDE.md, PROJECT_BRIEF.md, REVIEW.md (opt-in seed-once),
#              other .rig/rules/, .rig/memory/*.md, .rig/tasks/, .github/
# Special:     .claude/settings.json (always smart-merged, not manifest-tracked)
is_rig_owned() {
  local rel="$1"
  if is_generated_opencode_skill "$rel" || is_generated_opencode_command "$rel" || \
     is_opencode_native_adapter "$rel"; then
    return 0
  fi
  case "$rel" in
    bin/rig|bin/rig-vibe|bin/rig-session-retention|bin/rig-path.py|bin/rig-session-name.py|bin/rig-connector-preflight|bin/rig-sprint|bin/rig-tab-title-watch|bin/rig-watch-board.py|bin/rig-session-resolve.py|bin/rig-session-index.py|bin/rig-session-archive.py|bin/rig-session-reap.py|bin/rig_project_roots.py|bin/rig-snapshot.py|bin/rig-tracker-config.py|bin/rig-config|bin/rig-capture|\
    .claude/hooks/*|\
    .claude/commands/*|\
    .claude/agents/*|\
    .agents/skills/*|\
    .agents/bin/*|\
    .codex/skills/rig-sprint/SKILL.md|\
    .codex/hooks.json|\
    .codex/hooks/*|\
    .rig/processes/*|\
    .rig/contextual-tips.sh|\
    .rig/VIBE.md|\
    .rigpath|\
    .rig/.gitignore|\
    .rig/rules/protected-paths.txt|\
    .husky/*|\
    .git/hooks/*|\
    .gitleaks.toml)
      return 0 ;;
    rig-rules/*|.agents/rig-rules/*)
      # Global-layer on-demand rule files (#798). Both global manifests own
      # them: Claude keeps them beside CLAUDE.md, and a Codex global install
      # mirrors the same four files under the Codex root (#828 slice 2). A
      # project-root rules/ directory is not a Rig path. The `.agents/` form is
      # the default Codex layout; the bare form is the override layout.
      if [[ -n "${MANIFEST_FILE:-}" ]] && \
         { [[ "$MANIFEST_FILE" == "${GLOBAL_MANIFEST_FILE:-}" ]] || \
           [[ "$MANIFEST_FILE" == "${CODEX_GLOBAL_MANIFEST_FILE:-}" ]]; }; then
        return 0
      fi
      return 1 ;;
    rig/*|.agents/rig/*)
      # The Codex global brain at rig/global.md (#828 slice 2). Scoped to the
      # Codex global manifest so no project path and no Claude-layer path gains
      # this classification. The `.agents/` form is the default layout (no
      # CODEX_HOME override); the bare form is the override layout. The same
      # tree ships the voice contract at rig/VIBE.md (#1074).
      [[ -n "${MANIFEST_FILE:-}" && "$MANIFEST_FILE" == "${CODEX_GLOBAL_MANIFEST_FILE:-}" ]] && return 0
      return 1 ;;
    VIBE.md)
      # The voice contract at the Claude global root (#1074). Scoped to the
      # Claude global manifest so no project file can claim the name.
      [[ -n "${MANIFEST_FILE:-}" && "$MANIFEST_FILE" == "${GLOBAL_MANIFEST_FILE:-}" ]] && return 0
      return 1 ;;
    .claude/rig-rules/*)
      # The same files recorded in the Codex global manifest so a both-agent
      # install reports them for either provider (#798). is_rig_owned() has no
      # manifest argument, and this row is written while MANIFEST_FILE is still
      # the Claude global manifest, so accept either global manifest here.
      if [[ -n "${MANIFEST_FILE:-}" ]] && \
         { [[ "$MANIFEST_FILE" == "${GLOBAL_MANIFEST_FILE:-}" ]] || \
           [[ "$MANIFEST_FILE" == "${CODEX_GLOBAL_MANIFEST_FILE:-}" ]]; }; then
        return 0
      fi
      return 1 ;;
    *)
      return 1 ;;
  esac
}

is_generated_opencode_skill() {
  [[ "$1" =~ ^\.opencode/skills/rig-[^/]+/SKILL\.md$ ]]
}

is_generated_opencode_command() {
  [[ "$1" =~ ^\.opencode/commands/rig-[a-z0-9]+(-[a-z0-9]+)*\.md$ ]]
}

# Native OpenCode adapters are copied verbatim from templates/project and are
# Rig-owned. Unlike the generated command/skill mirrors they have no rename or
# retirement surface, so each is matched by exact path: pre-write guard
# (Capability 1), session binding (Capability 2), prompt/context + compaction
# observation (Capabilities 3 and 4), and durable end + lineage observation
# (Capabilities 5 and 6). Each is installed only for an OpenCode project target
# and no one of them implies the others.
is_opencode_native_adapter() {
  case "$1" in
    .opencode/plugins/rig-guard.ts|.opencode/rig-guard/*) return 0 ;;
    .opencode/plugins/rig-session.ts|.opencode/rig-session/*) return 0 ;;
    .opencode/plugins/rig-lifecycle.ts|.opencode/rig-lifecycle/*) return 0 ;;
    .opencode/plugins/rig-observer.ts|.opencode/rig-observer/*) return 0 ;;
  esac
  return 1
}

is_structurally_user_owned() {
  local rel="$1"
  [[ "$rel" == "" ]] && return 1
  if is_rig_owned "$rel"; then
    return 1
  fi
  return 0
}

is_project_upgrade_base() {
  local base="${1:-}"
  local rel="${2:-}"

  [[ -n "${TARGET:-}" && "$base" == "$TARGET" ]] && return 0
  if [[ "$rel" == .rig/* && -n "${EXTERNAL_RIG_DIR:-}" && "$base" == "$EXTERNAL_RIG_DIR" ]]; then
    return 0
  fi
  return 1
}

# The placeholder set a project template receives at install time, keyed by
# installed relative path. Everything else is copied verbatim, even when it
# mentions a placeholder as documentation or as its own comparison logic
# (bin/rig compares against [Project Name]; PROJECT_BRIEF.md's title is filled
# by the user; UPGRADE_WORKFLOW.md names [BASE_BRANCH]; rig-self-upgrade.md
# documents and compares against [BASE_BRANCH]). Rendering those would rewrite
# documentation and make the manifest baseline unreachable (#887 review).
project_template_placeholders() {
  case "$1" in
    CLAUDE.md) printf '%s' "base upstream name" ;;
    .claude/settings.json) printf '%s' "repo_root" ;;
    .claude/commands/rig-ship.md) printf '%s' "base upstream" ;;
    .claude/commands/rig-post-merge.md) printf '%s' "base upstream" ;;
    .rig/processes/SHIP_WORKFLOW.md) printf '%s' "base upstream" ;;
    .rig/processes/POST_MERGE_WORKFLOW.md) printf '%s' "base upstream" ;;
    .claude/commands/rig-self-feedback.md) printf '%s' "upstream" ;;
    .claude/commands/rig-help.md) printf '%s' "upstream" ;;
    .claude/commands/rig-review-diff.md) printf '%s' "upstream" ;;
    .claude/commands/rig-self-upgrade.md) printf '%s' "upstream" ;;
    *) printf '%s' "" ;;
  esac
}

# True when `$rel` is an artifact the current release ships: a project-template
# file exists at that installed path, or a generated Codex mirror's canonical
# Claude command still exists (generated skill trees have no template file of
# their own). A retired or renamed old path fails both. This is the only test
# that separates "today's path" from "historical path" for
# resolve_historical_base() (#971): an empty placeholder set is a real policy
# for a verbatim file, never a signal that the path is gone.
project_artifact_shipped() {
  local rel="$1" name
  [[ -e "$PROJECT_TEMPLATES/$rel" ]] && return 0
  case "$rel" in
    .agents/skills/*|.codex/skills/*)
      name="${rel#*/skills/}"
      name="${name%%/*}"
      [[ -n "$name" && -f "$PROJECT_TEMPLATES/.claude/commands/$name.md" ]]
      return
      ;;
  esac
  return 1
}

rendered_project_template_hash() {
  local src="$1"
  local base="${2:-}"
  local rel="${3:-}"

  is_project_upgrade_base "$base" "$rel" || return 0
  local modes
  modes="$(project_template_placeholders "$rel")"
  [[ -n "$modes" ]] || return 0
  grep -Eq '\[(REPO_ROOT|BASE_BRANCH|Project Name|UPSTREAM_REPO)\]' "$src" 2>/dev/null || return 0
  command -v python3 >/dev/null 2>&1 || return 0

  local target_abs rendered_hash rendered_tmp
  target_abs="$(cd "$TARGET" && pwd)"
  rendered_tmp="$(mktemp /tmp/rig-rendered-template-XXXXXX)"
  python3 - "$src" "$rendered_tmp" "$target_abs" "$BASE_BRANCH" "$PROJECT_NAME" "$UPSTREAM_REPO" "$modes" <<'PYEOF'
import json
import shlex
import sys

source, target, repo_root, base_branch, project_name, upstream_repo, mode = sys.argv[1:]
modes = set(mode.split())
with open(source, "r", encoding="utf-8") as fh:
    content = fh.read()
if "repo_root" in modes:
    # The placeholder is inside a JSON command string. Escape once for the
    # shell and once for JSON while retaining the template's exact formatting.
    repo_root = json.dumps(shlex.quote(repo_root), ensure_ascii=False)[1:-1]
    content = content.replace("[REPO_ROOT]", repo_root)
if "base" in modes:
    content = content.replace("[BASE_BRANCH]", base_branch)
if "name" in modes:
    content = content.replace("[Project Name]", project_name)
if "upstream" in modes and upstream_repo:
    # An unreadable slug source must leave the placeholder visible, not
    # replace it with an empty string.
    content = content.replace("[UPSTREAM_REPO]", upstream_repo)
with open(target, "w", encoding="utf-8") as fh:
    fh.write(content)
PYEOF
  rendered_hash="$(sha256_file "$rendered_tmp")"
  rm -f "$rendered_tmp"
  printf '%s\n' "$rendered_hash"
}

render_repo_root_settings() {
  local source="$1" destination="$2" repo_root="$3"
  python3 - "$source" "$destination" "$repo_root" <<'PYEOF'
import json
import pathlib
import shlex
import sys

source, destination, root = sys.argv[1:]
content = pathlib.Path(source).read_text(encoding="utf-8")
escaped = json.dumps(shlex.quote(root), ensure_ascii=False)[1:-1]
pathlib.Path(destination).write_text(content.replace("[REPO_ROOT]", escaped), encoding="utf-8")
PYEOF
}

# Deferred expected_sha256 descriptor for a row that writes DEST (#1107).
# A real run records the actual destination path and hashes the final on-disk
# file after every post-copy substitution has run. A dry run (agent-plan)
# cannot write the target, so it snapshots the would-be bytes and projects the
# same post-copy transforms onto that snapshot at finalization. Descriptors:
#   file:<dest>      real run, hash final on-disk file
#   project:<tmp>    dry run, project-scoped post-copy transforms
#   global:<tmp>     dry run, no project post-copy transforms
expected_write_descriptor() {
  local content="$1" dest="$2" base="${3:-}" rel="${4:-}" scope snap
  if [[ "${AGENT_DRY_RUN:-false}" != true ]]; then
    printf 'file:%s\n' "$dest"
    return 0
  fi
  scope="global"
  is_project_upgrade_base "$base" "$rel" && scope="project"
  snap="$(rig_temp_file expected-snapshot)"
  if [[ -f "$content" ]]; then
    cp "$content" "$snap" 2>/dev/null || : > "$snap"
  else
    : > "$snap"
  fi
  printf '%s:%s\n' "$scope" "$snap"
}

# expected_write_descriptor runs in a command substitution (a subshell), so
# remember the settings snapshot in the caller when the descriptor is
# project-scoped. A moved-project migrated row then starts from the same
# merged bytes the real run rewrites.
remember_expected_settings_snapshot() {
  case "${1:-}" in
    project:*) _DRY_RUN_SETTINGS_SNAPSHOT="${1#project:}" ;;
  esac
}

# ── Manifest helpers ──────────────────────────────────────────────────────────
# The manifest lives at $MANIFEST_FILE and records the SHA256 of each installed
# artifact at the time it was last installed by the installer. Format per line:
#   sha256hash  relative/path
# A versioned JSON companion records ownership/source/type/mode metadata while
# the text format remains readable by older installers.
#
# This allows the Upgrade strategy to distinguish Rig-owned artifacts that are
# safe to refresh from artifacts that need review. For owner=user entries, the
# manifest records provenance without granting overwrite permission.
#
# The manifest is committed to the repo (not gitignored) so the baseline travels
# with the project and any team member can run an Upgrade.

MANIFEST_FILE=""        # set during project-layer install (after RIG_DIR is resolved)

# ── Provider configuration roots (issue #706) ─────────────────────────────────
# Both providers document an environment override for their configuration
# tree. Resolve each root exactly once here so every global path below (install
# destination, manifest, upgrade comparison, postflight smoke, doctor check)
# measures the tree the provider actually reads. Unset variables keep the
# historical location, so default installs are byte-identical.
#
# Claude Code: CLAUDE_CONFIG_DIR replaces ~/.claude.
# Codex: CODEX_HOME replaces ~/.codex. Codex's user-level skills are discovered
# from $CODEX_HOME/skills when it is set and from $HOME/.agents/skills
# otherwise (the documented HOME-derived user root), so the Rig's generated
# Codex skills, their manifest, and the notification helper follow the same
# two-case rule instead of always writing $HOME/.agents.
_rig_claude_override="${CLAUDE_CONFIG_DIR:-}"
_rig_codex_override="${CODEX_HOME:-}"
CLAUDE_CONFIG_ROOT="${_rig_claude_override%/}"
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_ROOT:-$HOME/.claude}"
if [[ -n "$_rig_codex_override" ]]; then
  CODEX_GLOBAL_ROOT="${_rig_codex_override%/}"
  CODEX_GLOBAL_BASE="$CODEX_GLOBAL_ROOT"
  CODEX_GLOBAL_REL_PREFIX=""
else
  CODEX_GLOBAL_ROOT="$HOME/.agents"
  CODEX_GLOBAL_BASE="$HOME"
  CODEX_GLOBAL_REL_PREFIX=".agents/"
fi

# Codex's instruction root is $CODEX_HOME (default ~/.codex), not the Rig
# manifest root above. With CODEX_HOME unset the brain and rules live under
# ~/.agents while the user-owned AGENTS.md lives under ~/.codex, so the pointer
# block must carry an absolute brain path (#828 slice 2).
if [[ -n "$_rig_codex_override" ]]; then
  CODEX_INSTRUCTION_ROOT="$CODEX_GLOBAL_ROOT"
else
  CODEX_INSTRUCTION_ROOT="$HOME/.codex"
fi

GLOBAL_MANIFEST_FILE="$CLAUDE_CONFIG_ROOT/.rig-global-manifest"  # global layer manifest
CODEX_GLOBAL_MANIFEST_FILE="$CODEX_GLOBAL_ROOT/.rig-global-manifest"
# Legacy locations, consulted read-only by the upgrade when an override moved
# the root. Never written while an override is set (issue #706).
LEGACY_GLOBAL_MANIFEST_FILE="$HOME/.claude/.rig-global-manifest"
LEGACY_CODEX_GLOBAL_MANIFEST_FILE="$HOME/.agents/.rig-global-manifest"

# Base the global layer's guard/backup transaction uses. $HOME for any root
# under it (the default and most overrides), preserving ~/.rig-backup; only a
# root outside HOME needs its parent. Recovery (#893) and the brain migration
# (#835) must use this exact base, not $CLAUDE_DIR.
global_guard_base() {
  local claude_dir="$1"
  case "$claude_dir" in
    "$HOME"|"$HOME"/*) printf '%s\n' "$HOME" ;;
    *) printf '%s\n' "$(dirname "$claude_dir")" ;;
  esac
}

# File locks survive only while this shell holds descriptors 7–9. Python's
# flock uses the inherited descriptors; neither stale lock directories nor a
# platform-specific flock command are needed (Bash 3.2 and macOS compatible).
# HOME always carries global target state. External Claude/Codex roots need
# their own lock as another HOME can still point to the same shared root.
GLOBAL_WRITER_LOCK_HELD=false
GLOBAL_WRITER_LOCK_FILES=()
global_writer_lock_candidates() {
  python3 "$SCRIPT_DIR/installer/upgrade-lock.py" paths \
    "$HOME" \
    "$(global_guard_base "$CLAUDE_CONFIG_ROOT")" \
    "$(global_guard_base "$CODEX_GLOBAL_ROOT")"
}

acquire_global_writer_lock() {
  [[ "$GLOBAL_WRITER_LOCK_HELD" != true ]] || return 0
  local lockfile timeout project slot=0 fd candidates
  timeout="${RIG_GLOBAL_LOCK_TIMEOUT_SEC:-10}"
  project="${_FLAG_TARGET:-$PWD}"
  candidates="$(global_writer_lock_candidates)" || return 2
  [[ -n "$candidates" ]] || { error "No global upgrade lock roots resolved"; return 2; }
  while IFS= read -r lockfile; do
    slot=$((slot + 1))
    case "$slot" in
      1) fd=7 ;;
      2) fd=8 ;;
      3) fd=9 ;;
      *) error "Too many global upgrade lock roots"; release_global_writer_lock; return 2 ;;
    esac
    if ! python3 "$SCRIPT_DIR/installer/upgrade-lock.py" prepare "$lockfile"; then
      release_global_writer_lock
      return 2
    fi
    case "$slot" in
      1) if ! exec 7<"$lockfile"; then release_global_writer_lock; return 2; fi ;;
      2) if ! exec 8<"$lockfile"; then release_global_writer_lock; return 2; fi ;;
      3) if ! exec 9<"$lockfile"; then release_global_writer_lock; return 2; fi ;;
    esac
    if ! python3 "$SCRIPT_DIR/installer/upgrade-lock.py" acquire \
        "$lockfile" "$project" "$$" "$timeout" "$fd"; then
      case "$slot" in
        1) exec 7<&- ;;
        2) exec 8<&- ;;
        3) exec 9<&- ;;
      esac
      release_global_writer_lock
      return 2
    fi
    GLOBAL_WRITER_LOCK_FILES+=("$lockfile")
    GLOBAL_WRITER_LOCK_HELD=true
  done <<< "$candidates"
}

release_global_writer_lock() {
  if [[ "$GLOBAL_WRITER_LOCK_HELD" == true ]]; then
    local release_status=0 index fd
    # An ordinary release clears owner metadata. A crash leaves it behind so
    # the next writer can name the dead owner and print reclamation evidence.
    for ((index=${#GLOBAL_WRITER_LOCK_FILES[@]}-1; index>=0; index--)); do
      case "$index" in
        0) fd=7 ;;
        1) fd=8 ;;
        2) fd=9 ;;
      esac
      python3 "$SCRIPT_DIR/installer/upgrade-lock.py" release \
        "${GLOBAL_WRITER_LOCK_FILES[$index]}" "$fd" || release_status=2
      case "$index" in
        0) exec 7<&- ;;
        1) exec 8<&- ;;
        2) exec 9<&- ;;
      esac
    done
    GLOBAL_WRITER_LOCK_HELD=false
    GLOBAL_WRITER_LOCK_FILES=()
    return "$release_status"
  fi
}

global_manifest_digest() {
  local file="$1"
  if [[ -f "$file" ]]; then
    sha256_file "$file"
  else
    printf 'absent\n'
  fi
}

# Recovery writes both historical global transaction bases. Every call must
# happen under the same writer lock as the global layer, including a recheck
# after preflight had a chance to let another installer run.
recover_global_transactions() {
  local base recovered="${UPGRADE_RECOVERY_PERFORMED:-false}"
  base="$(global_guard_base "$CLAUDE_CONFIG_ROOT")"
  recover_upgrade_layer "$HOME" "$base" "$CLAUDE_CONFIG_ROOT" "$CODEX_GLOBAL_BASE" || return 2
  [[ "$UPGRADE_RECOVERY_PERFORMED" == true ]] && recovered=true
  recover_upgrade_transaction "$base" || return 2
  [[ "$UPGRADE_RECOVERY_PERFORMED" == true ]] && recovered=true
  if [[ "$CLAUDE_CONFIG_ROOT" != "$base" ]]; then
    recover_upgrade_transaction "$CLAUDE_CONFIG_ROOT" || return 2
    [[ "$UPGRADE_RECOVERY_PERFORMED" == true ]] && recovered=true
  fi
  if [[ "$CODEX_GLOBAL_BASE" != "$base" && "$CODEX_GLOBAL_BASE" != "$CLAUDE_CONFIG_ROOT" ]]; then
    recover_upgrade_transaction "$CODEX_GLOBAL_BASE" || return 2
    [[ "$UPGRADE_RECOVERY_PERFORMED" == true ]] && recovered=true
  fi
  UPGRADE_RECOVERY_PERFORMED="$recovered"
}

# ── INTERRUPTED TRANSACTION RECOVERY (#893) ──────────────────────────────────
# Defined before the global selection/all-none gate so --recover can run with
# no provider selector. The journal contains installer-generated relative
# paths only; recovery rejects anything that could escape the selected base or
# cross a symlink.
upgrade_relpath_safe() {
  local base="$1" rel="$2" component path
  [[ -n "$rel" && "$rel" != /* ]] || return 1
  case "$rel" in
    .|..|./*|../*|*/./*|*/../*|*//*|*$'\t'*|*$'\n'*|*$'\r'*) return 1 ;;
  esac
  path="$base"
  while IFS= read -r component; do
    [[ -n "$component" ]] || return 1
    path="$path/$component"
    [[ -L "$path" ]] && return 1
  done < <(printf '%s\n' "$rel" | tr '/' '\n')
  return 0
}

recover_upgrade_transaction() {
  local base="$1"
  local transaction="$base/.rig-backup/.in-progress"
  local journal="$transaction/.journal"
  UPGRADE_RECOVERY_PERFORMED=false
  [[ -f "$journal" ]] || return 0
  if [[ -L "$transaction" || ! -d "$transaction" ]]; then
    error "Unsafe interrupted upgrade transaction path: $transaction"
    return 2
  fi
  warn "Interrupted Rig upgrade detected; restoring its last transaction."
  local operation rel evidence destination backup recovery_failed=false
  while IFS=$'\t' read -r operation rel evidence; do
    [[ -n "$operation" && -n "$rel" ]] || continue
    if ! upgrade_relpath_safe "$base" "$rel" || ! upgrade_relpath_safe "$transaction" "$rel"; then
      error "Unsafe path in interrupted upgrade journal; recovery stopped: $rel"
      recovery_failed=true
      continue
    fi
    destination="$base/$rel"
    case "$operation" in
      backup)
        backup="$transaction/$rel"
        if [[ -f "$backup" && ! -L "$backup" ]]; then
          mkdir -p "$(dirname "$destination")"
          cp "$backup" "$destination"
        else
          error "Missing or unsafe backup in interrupted upgrade journal: $rel"
          recovery_failed=true
        fi
        ;;
      created)
        if [[ -f "$destination" || -L "$destination" ]]; then rm -f "$destination"; fi
        ;;
      claimed)
        # Legacy adoption links a prepared owner record exclusively. Its
        # inode is journaled before ln, so a losing race never deletes the
        # other writer's record during recovery.
        if [[ ! "$evidence" =~ ^[0-9]+:[0-9]+$ ]]; then
          error "Invalid owner identity in interrupted upgrade journal: $rel"
          recovery_failed=true
        elif [[ -f "$destination" && ! -L "$destination" ]]; then
          if [[ "$(legacy_owner_identity "$destination" 2>/dev/null || true)" == "$evidence" ]]; then
            rm -f "$destination"
          else
            warn "Preserved a different owner record during interrupted upgrade recovery: $rel"
          fi
        fi
        ;;
      *)
        error "Unknown operation in interrupted upgrade journal: $operation"
        recovery_failed=true
        ;;
    esac
  done < <(tac "$journal" 2>/dev/null || tail -r "$journal")
  if [[ "$recovery_failed" == true ]]; then
    error "Interrupted upgrade recovery stopped; review $journal and repair it before retrying."
    return 2
  fi
  rm -rf "$transaction"
  UPGRADE_RECOVERY_PERFORMED=true
  success "Interrupted upgrade restored (rolled back); rerun Upgrade to converge safely."
}

# A coordinator is present only for the new multi-base protocol. Historical
# per-base journals still use recover_upgrade_transaction() below it.
recover_upgrade_layer() {
  local anchor="$1" record="$1/.rig-backup/.layer-in-progress" state bases base index
  shift
  [[ -e "$record" || -L "$record" ]] || return 0
  python3 "$SCRIPT_DIR/installer/upgrade-journal.py" repair-begin "$record" || return 2
  [[ -e "$record" || -L "$record" ]] || return 0
  local allow=()
  local allowed_bases=("$@")
  for base in "$@"; do
    [[ -n "$base" ]] && allow+=(--allow-base "$base")
  done
  state="$(python3 "$SCRIPT_DIR/installer/upgrade-journal.py" state "$record" "${allow[@]}")" || return 2
  if [[ "$state" == open ]]; then
    for base in "${allowed_bases[@]}"; do
      [[ -n "$base" ]] || continue
      python3 "$SCRIPT_DIR/installer/upgrade-journal.py" \
        repair-unregistered-empty-base "$record" "$base" "${allow[@]}" || return 2
    done
  fi
  bases="$(python3 "$SCRIPT_DIR/installer/upgrade-journal.py" bases "$record" "${allow[@]}")" || return 2
  if [[ "$state" == committed ]]; then
    python3 "$SCRIPT_DIR/installer/upgrade-journal.py" verify "$record" "${allow[@]}" || return 2
    python3 "$SCRIPT_DIR/installer/upgrade-journal.py" finalize "$record" "${allow[@]}" || return 2
    UPGRADE_RECOVERY_PERFORMED=true
    success "Interrupted Rig upgrade completed forward; committed poststates matched."
  else
    local transaction_bases=()
    while IFS= read -r base; do
      [[ -n "$base" ]] && transaction_bases+=("$base")
    done <<< "$bases"
    for ((index=${#transaction_bases[@]}-1; index>=0; index--)); do
      python3 "$SCRIPT_DIR/installer/upgrade-journal.py" repair-empty-base \
        "$record" "${transaction_bases[$index]}" "${allow[@]}" || return 2
      recover_upgrade_transaction "${transaction_bases[$index]}" || return 2
    done
    python3 "$SCRIPT_DIR/installer/upgrade-journal.py" cleanup "$record" "${allow[@]}" || return 2
    UPGRADE_RECOVERY_PERFORMED=true
    success "Interrupted Rig upgrade rolled back across its transaction bases."
  fi
}

manifest_artifact_source() {
  local rel="$1" manifest_file="${2:-${MANIFEST_FILE:-}}"
  if [[ "$manifest_file" == "${CODEX_GLOBAL_MANIFEST_FILE:-}" ]]; then
    # A relocated Codex root records "skills/..." and "bin/..." (issue #706).
    case "$rel" in
      skills/*) echo generated-codex; return ;;
      bin/*) echo codex-native; return ;;
    esac
  fi
  if is_generated_opencode_skill "$1" || is_generated_opencode_command "$1"; then
    echo generated-opencode
    return
  fi
  if is_opencode_native_adapter "$1"; then
    echo opencode-native
    return
  fi
  case "$1" in
    .agents/bin/*) echo codex-native ;;
    .agents/skills/*) echo generated-codex ;;
    .codex/*) echo codex-native ;;
    .claude/*) echo claude-native ;;
    .rig/*) echo shared-rig ;;
    .rigpath|.husky/*|.git/hooks/*|.gitleaks.toml) echo project-tooling ;;
    rig-rules/*)
      # Global-layer on-demand rules (#798); only the global manifest records
      # these un-prefixed paths.
      if [[ "${MANIFEST_FILE:-}" == "${GLOBAL_MANIFEST_FILE:-}" ]]; then
        echo claude-native
      else
        echo project-user
      fi ;;
    *) echo project-user ;;
  esac
}

manifest_artifact_mode() {
  local path="$1"
  [[ -e "$path" || -L "$path" ]] || { echo ""; return; }
  if stat -c '%a' "$path" >/dev/null 2>&1; then
    stat -c '%a' "$path"
  else
    stat -f '%Lp' "$path"
  fi
}

write_manifest_metadata() {
  local hash="$1" rel="$2" manifest_file="$3" artifact_path="${4:-}"
  local render_values="${5:-}" metadata_file
  [[ -z "$hash" || -z "$rel" || -z "$manifest_file" ]] && return
  metadata_file="${manifest_file}.json"
  local owner="user" kind="missing" mode="" source generator provider layer_agent
  if is_rig_owned "$rel"; then owner="rig"; fi
  # Relocated Codex global artifacts are recorded from the Codex root and are
  # not visible to is_rig_owned(), which has no manifest argument (#706).
  if [[ "$manifest_file" == "$CODEX_GLOBAL_MANIFEST_FILE" ]]; then
    case "$rel" in
      skills/*|bin/*) owner="rig" ;;
    esac
  fi
  source="$(manifest_artifact_source "$rel" "$manifest_file")"
  if [[ -L "$artifact_path" ]]; then kind="symlink"
  elif [[ -f "$artifact_path" ]]; then kind="file"
  elif [[ -d "$artifact_path" ]]; then kind="directory"
  elif [[ -e "$artifact_path" ]]; then kind="other"
  fi
  mode="$(manifest_artifact_mode "$artifact_path")"

  # generator: the tool that actually produced this artifact's content.
  # Generated Codex skills and OpenCode skills/commands mirror the canonical
  # Claude command body through their provider-specific renderer; everything else is a
  # hand-authored template copied verbatim by install.sh itself. Keep this
  # mapping in sync with installer/validate-manifest-provenance.py.
  case "$source" in
    generated-codex) generator="codex-mirror" ;;
    generated-opencode) generator="opencode-mirror" ;;
    *) generator="install.sh" ;;
  esac

  # provider: which agent context this artifact belongs to, using the same
  # claude/codex/opencode/both/all/none vocabulary as GLOBAL_AGENT/PROJECT_AGENT/has_agent().
  # Provider-specific paths are unambiguous from their source classification;
  # shared paths (.rig/*, project tooling, plain user files) take on the
  # active agent selection for whichever layer this manifest belongs to.
  case "$manifest_file" in
    "$GLOBAL_MANIFEST_FILE"|"$CODEX_GLOBAL_MANIFEST_FILE") layer_agent="${GLOBAL_AGENT:-}" ;;
    *) layer_agent="${PROJECT_AGENT:-}" ;;
  esac
  case "$source" in
    generated-codex|codex-native) provider="codex" ;;
    generated-opencode|opencode-native) provider="opencode" ;;
    claude-native) provider="claude" ;;
    *)
      # Global-layer CLAUDE.md and personal skills fall through to the
      # generic "project-user" classification above -- manifest_artifact_
      # source() only recognizes a .claude/-prefixed rel as claude-native,
      # but the global layer records these un-prefixed ("CLAUDE.md",
      # "skills/$name.md"). Unlike the project layer's CLAUDE.md (which
      # really is Codex-shared, merged into .codex/config.toml as an
      # instruction fallback), the global CLAUDE.md/skills have no
      # Codex-side equivalent anywhere in this script -- Codex's global
      # artifacts are the entirely separate .agents/skills/* tree, already
      # correctly classified as generated-codex above. Treat these as
      # unambiguously Claude-only regardless of GLOBAL_AGENT, instead of
      # stamping them with the layer's agent selection (which could wrongly
      # record "both" or "codex" when --global-agent picks either).
      if [[ "$manifest_file" == "$GLOBAL_MANIFEST_FILE" && ( "$rel" == "CLAUDE.md" || "$rel" == skills/* || "$rel" == rig-rules/* ) ]]; then
        provider="claude"
      else
        provider="$layer_agent"
      fi
      ;;
  esac

  # base_revision: the trusted upstream template revision this artifact was
  # generated/copied from. There is no per-file template versioning today, so
  # the most trustworthy real signal available is the installer's own VERSION
  # at write time (the same value already recorded as installer_version).
  # The two fields are kept distinct on purpose: installer_version answers
  # "which installer executable performed this write" (housekeeping), while
  # base_revision answers "what upstream revision should a future three-way
  # merge diff against" (444-C provenance contract). They share a source
  # today only because no finer-grained per-template revision exists yet —
  # do not invent one.
  python3 - "$metadata_file" "$rel" "$hash" "$owner" "$source" "$kind" "$mode" "$INSTALLER_VERSION" "$generator" "$provider" "$render_values" <<'PYEOF'
import json, os, sys, tempfile

(path, rel, digest, owner, source, kind, mode, installer_version, generator,
 provider, render_json) = sys.argv[1:]
try:
    with open(path) as fh:
        data = json.load(fh)
except FileNotFoundError:
    data = {
        "schema": "https://the-rig.dev/schemas/manifest/v1",
        "schema_version": 1,
        "entries": {},
    }
if data.get("schema_version") != 1 or not isinstance(data.get("entries"), dict):
    raise SystemExit("invalid The Rig manifest metadata")
entry = {
    "sha256": digest,
    "owner": owner,
    "source": source,
    "type": kind,
    "mode": mode or None,
    "installer_version": installer_version,
    "base_revision": installer_version or None,
    "generator": generator or None,
    "provider": provider or None,
}
# Issue #963: the substitution values this baseline was rendered with. Written
# only for paths that receive substitution (see manifest_render_values), so an
# absent field is unambiguous: legacy entry, or a verbatim copy.
if render_json:
    try:
        render = json.loads(render_json)
    except ValueError:
        render = None
    if isinstance(render, dict) and render:
        entry["render"] = render
data["entries"][rel] = entry

directory = os.path.dirname(path) or "."
fd, temporary = tempfile.mkstemp(prefix=".rig-manifest.", dir=directory, text=True)
try:
    with os.fdopen(fd, "w") as fh:
        json.dump(data, fh, indent=2, sort_keys=True)
        fh.write("\n")
    os.replace(temporary, path)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)
PYEOF
}

# ── Manifest provenance validation ────────────────────────────────────────────
# Thin wrapper around installer/validate-manifest-provenance.py. Reports (does
# not silently ignore) malformed provenance fields in a manifest metadata
# file, entries that simply predate this metadata (legacy/unknown
# provenance — not an error), and — since issue #463 — entries whose
# base_revision claims an installer VERSION newer than the one currently
# running ($INSTALLER_VERSION), the same "impossible future state" class of
# bug _GLOBAL_STATE_FUTURE/_PROJECT_STATE_FUTURE catch for install-target
# metadata. Consumed by report_future_manifest_revisions() below during
# --strategy upgrade/agent-plan/agent-upgrade, and by `rig doctor`'s
# manifest_provenance gate (templates/project/bin/rig), which calls the
# underlying script directly with the project's installed .rig/VERSION.
validate_manifest_provenance() {
  local metadata_file="$1"
  if [[ ! -f "$metadata_file" ]]; then
    printf '%s\n' '{"ok":true,"checked":0,"malformed":[],"legacy_provenance":[],"future_revision":[]}'
    return 0
  fi
  python3 "$SCRIPT_DIR/installer/validate-manifest-provenance.py" "$metadata_file" --running-version "$INSTALLER_VERSION"
}

# Detects and records (never auto-fixes) manifest entries whose base_revision
# is a bogus/future installer version relative to the one currently running
# (issue #463). Mirrors report_stale_manifest_entries()'s call shape and
# feeds the same UPGRADE_REVIEW_REQUIRED aggregation, so agent-plan/
# agent-upgrade refuse (status "refused", exit 3) exactly as they already do
# for skipped-customized/conflict/stale findings — the closest existing
# precedent available inside this same upgrade-decision flow. A plain
# --strategy upgrade run still completes (exit 0) but surfaces the finding
# for manual review via RIG_UPGRADE_REVIEW_REQUIRED, same as those findings.
# Ordinary manifests (base_revision absent, legacy, or <= INSTALLER_VERSION)
# make this a complete no-op: zero findings, zero effect on
# UPGRADE_REVIEW_REQUIRED.
report_future_manifest_revisions() {
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  local metadata_file="$1" label="$2"
  [[ -f "$metadata_file" ]] || return 0
  # validate_manifest_provenance() exits 1 (not just non-zero-and-ignorable)
  # whenever it finds anything to report, including the future_revision
  # case this function exists to detect — under `set -euo pipefail`, an
  # unguarded "var=$(cmd)" assignment where cmd exits 1 kills the whole
  # script. `|| true` is required here, exactly like the existing
  # read_agent_state() call sites above use "|| _state_status=$?" for the
  # same reason.
  local provenance_json
  provenance_json="$(validate_manifest_provenance "$metadata_file")" || true
  local rel base_rev
  while IFS=$'\t' read -r rel base_rev; do
    [[ -n "$rel" ]] || continue
    UPGRADE_FUTURE_REVISION_COUNT=$((UPGRADE_FUTURE_REVISION_COUNT + 1))
    UPGRADE_FUTURE_REVISION_FILES[${#UPGRADE_FUTURE_REVISION_FILES[@]}]="$label:$rel (base_revision $base_rev > running $INSTALLER_VERSION)"
  done < <(python3 -c '
import json, sys
d = json.load(sys.stdin)
for e in d.get("future_revision") or []:
    print(e.get("path", "") + "\t" + e.get("base_revision", ""))
' <<< "$provenance_json")
  return 0
}

# Single reader/mutator for the two halves of a manifest pair:
#   <manifest_file>  classic text rows: "<sha256>  <rel>"
#   <metadata_file>  JSON companion: {"schema_version":1,"entries":{...},...}
# Both halves describe one inventory, and either can lag the other (legacy
# flat-only installs have no JSON sidecar; a partial write can leave a row in
# one half only). Callers must use this union projection instead of trusting
# only one half, filter unsafe relpaths, and keep track of whether metadata
# proved each row.
#
# Subcommands:
#   entries <manifest_file> <metadata_file>
#       Emit one tab-separated row per safe relpath, sorted:
#       rel, flat_hash, metadata_present (1|0), recorded_type, carried_to
#   has <manifest_file> <metadata_file> <rel>
#       Exit 0 when rel is in either half, 1 otherwise. A raw substring
#       pre-check avoids spawning Python for every absent retirement row.
#   remove <manifest_file> <metadata_file> <rel>
#       Atomically drop rel from every flat row and the JSON entries map.
#       Missing files stay missing; malformed metadata is never rewritten.
manifest_pair() {
  local command="$1"
  shift
  if [[ "$command" == has ]]; then
    local manifest_file="$1" metadata_file="$2" target_rel="$3"
    if [[ "${_MANIFEST_PAIR_CACHE_MANIFEST:-}" != "$manifest_file" || \
          "${_MANIFEST_PAIR_CACHE_METADATA:-}" != "$metadata_file" ]]; then
      _MANIFEST_PAIR_CACHE_MANIFEST="$manifest_file"
      _MANIFEST_PAIR_CACHE_METADATA="$metadata_file"
      _MANIFEST_PAIR_CACHE_FLAT=""
      _MANIFEST_PAIR_CACHE_META=""
      if [[ -f "$manifest_file" ]]; then
        _MANIFEST_PAIR_CACHE_FLAT="$(< "$manifest_file")"
      fi
      if [[ -f "$metadata_file" ]]; then
        _MANIFEST_PAIR_CACHE_META="$(< "$metadata_file")"
      fi
    fi
    if [[ "$_MANIFEST_PAIR_CACHE_FLAT" != *"$target_rel"* && \
          "$_MANIFEST_PAIR_CACHE_META" != *"$target_rel"* ]]; then
      return 1
    fi
  else
    # A mutating command changes membership, so the next has query must reload.
    _MANIFEST_PAIR_CACHE_MANIFEST=""
  fi
  python3 - "$command" "$@" <<'PYEOF'
import json, os, stat, sys, tempfile

command = sys.argv[1]
manifest_file = sys.argv[2] if len(sys.argv) > 2 else ""
metadata_file = sys.argv[3] if len(sys.argv) > 3 else ""
target_rel = sys.argv[4] if len(sys.argv) > 4 else ""


def is_safe_rel(rel):
    return (isinstance(rel, str) and bool(rel)
            and not rel.startswith("/")
            and ".." not in rel.split("/")
            and not any(ch in rel for ch in "\t\r\n\0"))


def read_flat(path):
    hashes = {}
    if not os.path.isfile(path):
        return hashes
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                stripped = line.rstrip("\n")
                if not stripped or stripped.lstrip().startswith("#"):
                    continue
                fields = stripped.split(None, 1)
                if len(fields) != 2:
                    continue
                digest, rel = fields
                if not is_safe_rel(rel):
                    continue
                hashes.setdefault(rel, digest)
    except OSError:
        pass
    return hashes


def read_metadata(path):
    if not os.path.isfile(path):
        return {}, {}
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return {}, {}
    if not isinstance(data, dict):
        return {}, {}
    entries = data.get("entries")
    if not isinstance(entries, dict):
        entries = {}
    carried = data.get("carried_renames")
    if not isinstance(carried, dict):
        carried = {}
    return entries, carried


def atomic_write(path, write_fn):
    directory = os.path.dirname(path) or "."
    try:
        mode = stat.S_IMODE(os.stat(path).st_mode)
    except OSError:
        mode = None
    fd, temporary = tempfile.mkstemp(prefix=".rig-manifest.", dir=directory, text=True)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            write_fn(fh)
        if mode is not None:
            os.chmod(temporary, mode)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


if command == "entries":
    flat = read_flat(manifest_file)
    entries, carried = read_metadata(metadata_file)
    metadata_rels = {
        rel: entry for rel, entry in entries.items()
        if is_safe_rel(rel)
    }
    for rel in sorted(set(flat) | set(metadata_rels)):
        entry = metadata_rels.get(rel)
        recorded_type = ""
        if isinstance(entry, dict) and isinstance(entry.get("type"), str):
            recorded_type = entry["type"]
        carried_to = ""
        marker = carried.get(rel)
        if isinstance(marker, dict) and isinstance(marker.get("to"), str):
            carried_to = marker["to"]
        metadata_present = "1" if rel in metadata_rels else "0"
        print("\t".join((rel, flat.get(rel, ""), metadata_present,
                         recorded_type, carried_to)))
elif command == "has":
    if not is_safe_rel(target_rel):
        raise SystemExit(1)
    flat = read_flat(manifest_file)
    if target_rel in flat:
        raise SystemExit(0)
    entries, _ = read_metadata(metadata_file)
    raise SystemExit(0 if target_rel in entries else 1)
elif command == "remove":
    if not is_safe_rel(target_rel):
        raise SystemExit(2)
    if os.path.isfile(manifest_file):
        try:
            with open(manifest_file, encoding="utf-8", errors="replace") as fh:
                lines = fh.readlines()
        except OSError:
            lines = []
        kept = []
        changed = False
        for line in lines:
            stripped = line.rstrip("\n")
            fields = []
            if stripped and not stripped.lstrip().startswith("#"):
                fields = stripped.split(None, 1)
            if len(fields) == 2 and fields[1] == target_rel:
                changed = True
                continue
            kept.append(line)
        if changed:
            def write_flat(fh):
                fh.writelines(kept)
            atomic_write(manifest_file, write_flat)
    if os.path.isfile(metadata_file):
        try:
            with open(metadata_file, encoding="utf-8") as fh:
                data = json.load(fh)
        except (OSError, ValueError):
            data = None
        if isinstance(data, dict) and isinstance(data.get("entries"), dict) and \
           target_rel in data["entries"]:
            del data["entries"][target_rel]
            def write_metadata(fh):
                json.dump(data, fh, indent=2, sort_keys=True)
                fh.write("\n")
            atomic_write(metadata_file, write_metadata)
else:
    raise SystemExit(2)
PYEOF
}

# Audit a manifest's tracked entries against what's actually on disk.
#
#   metadata_file  the *.json metadata companion to a .rig-manifest file
#   artifact_root  root that non-".rig/*" tracked paths resolve against
#   label          "global" | "project" — only used to prefix report lines
#   rig_root       optional; when set (external/stealth layouts), any tracked
#                  rel beginning with ".rig/" resolves against this root
#                  instead, with the ".rig/" prefix stripped first. This is
#                  required because external/stealth manifests mix two
#                  families of rel paths in the same file: ordinary
#                  project-rooted paths (.claude/, CLAUDE.md, .git/hooks/…)
#                  that live under $TARGET, and ".rig/…" paths whose actual
#                  files were relocated to $EXTERNAL_RIG_DIR without the
#                  ".rig/" prefix. Resolving every entry against a single
#                  root previously made every ".rig/*" entry look either
#                  falsely stale (root=$TARGET) or made every non-".rig/*"
#                  entry unreachable (root=$EXTERNAL_RIG_DIR) — so this
#                  audit was skipped entirely for external/stealth (issue
#                  #444, lane 444-E). Repo/local layouts never pass rig_root
#                  and behave exactly as before.
#
# Reports (never silently fixes) four disjoint categories:
#   missing            tracked path no longer exists — the only category
#                      --repair-stale is permitted to remove from the
#                      manifest; removing the entry does not touch the
#                      filesystem, there is nothing there to touch.
#   wrong-type         tracked path exists but its type (file/directory)
#                      no longer matches what the manifest recorded.
#   dangling-symlink   tracked path is a symlink whose target does not exist.
#   unexpected-symlink tracked path is now a symlink where the manifest did
#                      not record one.
# The last three are never auto-repaired, even with --repair-stale — the
# manifest metadata for those paths is left untouched pending explicit
# operator review, per the "never silently overwrite or silently fix" policy
# in TASK_444.
#
# managed=false (#906) audits a manifest for a provider this run no longer
# selects: its findings go to UPGRADE_PRESERVED_STALE_FILES and never drive
# --repair-stale or UPGRADE_REVIEW_REQUIRED. The caller reports that layer as
# preserved instead of letting it look clean.
report_stale_manifest_entries() {
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  local metadata_file="$1" artifact_root="$2" label="$3" rig_root="${4:-}" managed="${5:-true}"
  local manifest_file="${metadata_file%.json}"
  [[ -f "$metadata_file" || -f "$manifest_file" ]] || return 0
  local stale_count=0 category stale_rel entries_file
  entries_file="$(rig_temp_file manifest-pair-entries)" || return 0
  if ! manifest_pair entries "$manifest_file" "$metadata_file" > "$entries_file"; then
    rm -f "$entries_file"
    return 0
  fi
  while IFS=$'\t' read -r category stale_rel; do
    [[ -n "$stale_rel" ]] || continue
    stale_count=$((stale_count + 1))
    if [[ "$managed" != true ]]; then
      UPGRADE_PRESERVED_STALE_FILES[${#UPGRADE_PRESERVED_STALE_FILES[@]}]="$label:$category:$stale_rel"
      continue
    fi
    UPGRADE_STALE_FILES[${#UPGRADE_STALE_FILES[@]}]="$label:$category:$stale_rel"
    if [[ "$category" == missing ]]; then
      if [[ "$REPAIR_STALE" == true ]]; then
        repair_stale_manifest_entry "$metadata_file" "$manifest_file" "$stale_rel"
        info "Repaired stale manifest entry: $label:$stale_rel"
      else
        UPGRADE_STALE_UNREPAIRED_COUNT=$((UPGRADE_STALE_UNREPAIRED_COUNT + 1))
      fi
    else
      # wrong-type / dangling-symlink / unexpected-symlink are never
      # auto-repaired, even with --repair-stale — always requires review.
      warn "Stale manifest entry requires manual repair ($category): $label:$stale_rel"
      UPGRADE_STALE_UNREPAIRED_COUNT=$((UPGRADE_STALE_UNREPAIRED_COUNT + 1))
    fi
  done < <(python3 - "$entries_file" "$artifact_root" "$rig_root" <<'PYEOF'
import os, subprocess, sys

entries_file, root, rig_root = sys.argv[1:]

def resolve(rel):
    if rel.startswith(".git/hooks/"):
        result = subprocess.run(["git", "-C", root, "rev-parse", "--git-common-dir"],
                                capture_output=True, text=True, check=False)
        if result.returncode == 0 and result.stdout.strip():
            common = result.stdout.strip()
            if not os.path.isabs(common):
                common = os.path.join(root, common)
            return os.path.join(common, "hooks", rel[len(".git/hooks/"):])
    if rig_root and (rel == ".rig" or rel.startswith(".rig/")):
        stripped = rel[len(".rig/"):] if rel.startswith(".rig/") else ""
        return os.path.join(rig_root, stripped) if stripped else rig_root
    return os.path.join(root, rel)

with open(entries_file, encoding="utf-8") as fh:
    rows = [line.rstrip("\n").split("\t") for line in fh if line.strip()]

for row in rows:
    if len(row) != 5:
        continue
    rel, _flat_hash, _metadata_present, recorded_type, carried_to = row
    path = resolve(rel)

    if not os.path.lexists(path):
        # Issue #984: an old path that was carried into a successor and then
        # deleted on purpose is not a stale entry. The marker is the record of
        # that move; it stays as an inert audit trail.
        if carried_to:
            continue
        print(f"missing\t{rel}")
        continue

    is_symlink = os.path.islink(path)
    if is_symlink:
        if not os.path.exists(path):  # follows the link — False means dangling
            print(f"dangling-symlink\t{rel}")
        elif recorded_type not in ("", "symlink"):
            print(f"unexpected-symlink\t{rel}")
        continue

    if recorded_type in ("", "missing"):
        continue
    actual_type = "directory" if os.path.isdir(path) else ("file" if os.path.isfile(path) else "other")
    if recorded_type != actual_type:
        print(f"wrong-type\t{rel}")
PYEOF
  )
  rm -f "$entries_file"
  if [[ "$managed" == true && "$stale_count" -gt 0 ]]; then
    UPGRADE_STALE_COUNT=$((UPGRADE_STALE_COUNT + stale_count))
  fi
  return 0
}

# Audit every global manifest this run can see (#906): the selected Claude
# and/or Codex manifest, plus any manifest belonging to an unselected provider
# as a preserved layer. A Codex-only upgrade must not certify a Codex manifest
# through the (possibly deleted) Claude one.
audit_global_stale_manifests() {
  [[ "$COLLISION_STRATEGY" == upgrade && "$DO_GLOBAL" == true ]] || return 0
  local before

  if [[ -f "${GLOBAL_MANIFEST_FILE}.json" || -f "$GLOBAL_MANIFEST_FILE" ]]; then
    before="$UPGRADE_STALE_COUNT"
    if has_agent "$GLOBAL_AGENT" claude; then
      report_stale_manifest_entries "${GLOBAL_MANIFEST_FILE}.json" "$CLAUDE_DIR" global "" true
      UPGRADE_STALE_CLAUDE_COUNT=$((UPGRADE_STALE_COUNT - before))
      UPGRADE_AUDITED_GLOBAL_CLAUDE=true
    else
      report_stale_manifest_entries "${GLOBAL_MANIFEST_FILE}.json" "$CLAUDE_DIR" preserved-claude "" false
    fi
  fi

  if [[ -f "${CODEX_GLOBAL_MANIFEST_FILE}.json" || -f "$CODEX_GLOBAL_MANIFEST_FILE" ]]; then
    before="$UPGRADE_STALE_COUNT"
    if has_agent "$GLOBAL_AGENT" codex; then
      report_stale_manifest_entries "${CODEX_GLOBAL_MANIFEST_FILE}.json" "$CODEX_GLOBAL_BASE" codex-global "" true
      UPGRADE_STALE_CODEX_COUNT=$((UPGRADE_STALE_COUNT - before))
      UPGRADE_AUDITED_GLOBAL_CODEX=true
    else
      report_stale_manifest_entries "${CODEX_GLOBAL_MANIFEST_FILE}.json" "$CODEX_GLOBAL_BASE" preserved-codex "" false
    fi
  fi

  UPGRADE_PRESERVED_STALE_COUNT=${#UPGRADE_PRESERVED_STALE_FILES[@]}
  return 0
}

repair_stale_manifest_entry() {
  local metadata_file="$1" manifest_file="$2" rel="$3"
  local journal_paths=()
  if ! upgrade_manifest_mutation_allowed "$manifest_file" "$rel"; then
    return 0
  fi
  [[ ! -f "$metadata_file" ]] || journal_paths+=("$metadata_file")
  [[ ! -f "$manifest_file" ]] || journal_paths+=("$manifest_file")
  if [[ "${#journal_paths[@]}" -gt 0 ]]; then
    journal_manifest_mutation "$manifest_file" "${journal_paths[@]}" || return 1
  fi
  if ! manifest_pair remove "$manifest_file" "$metadata_file" "$rel"; then
    return 1
  fi
}

# The manifest that holds this root's prior baseline. When an override moved
# the provider root, an existing install still has its manifest at the legacy
# location; reading it lets the upgrade compare against the real baseline
# instead of treating every installed file as untracked and silently creating
# a second baseline (#706). Writes always target the resolved root.
manifest_legacy_fallback() {
  local manifest_file="$1"
  case "$manifest_file" in
    "$GLOBAL_MANIFEST_FILE")
      [[ "$GLOBAL_MANIFEST_FILE" != "$LEGACY_GLOBAL_MANIFEST_FILE" && \
         -f "$LEGACY_GLOBAL_MANIFEST_FILE" ]] && \
        printf '%s\n' "$LEGACY_GLOBAL_MANIFEST_FILE" ;;
    "$CODEX_GLOBAL_MANIFEST_FILE")
      [[ "$CODEX_GLOBAL_MANIFEST_FILE" != "$LEGACY_CODEX_GLOBAL_MANIFEST_FILE" && \
         -f "$LEGACY_CODEX_GLOBAL_MANIFEST_FILE" ]] && \
        printf '%s\n' "$LEGACY_CODEX_GLOBAL_MANIFEST_FILE" ;;
  esac
  return 0
}

# A legacy Codex manifest records $HOME-relative ".agents/..." paths. When
# CODEX_HOME relocated the root, first try the legacy form of a relocated rel
# ("skills/x" -> ".agents/skills/x"); rows that were never under .agents (the
# mirrored rule files) are tried unchanged by the caller.
manifest_legacy_rel() {
  local rel="$1" manifest_file="$2"
  if [[ "$manifest_file" == "$CODEX_GLOBAL_MANIFEST_FILE" && "$CODEX_GLOBAL_REL_PREFIX" == "" ]]; then
    case "$rel" in
      .agents/*) printf '%s\n' "$rel" ;;
      *) printf '%s\n' ".agents/$rel" ;;
    esac
  else
    printf '%s\n' "$rel"
  fi
}

read_manifest_hash() {
  # Returns the recorded hash for a given rel path, or empty string if not found.
  local rel="$1"
  local manifest_file="${2:-$MANIFEST_FILE}"
  local fallback="" read_rel hash
  if [[ -f "$manifest_file" ]]; then
    hash="$(grep "  ${rel}$" "$manifest_file" 2>/dev/null | awk '{print $1}' | head -1 || true)"
    [[ -n "$hash" ]] && { printf '%s\n' "$hash"; return 0; }
  fi
  # The resolved manifest can grow entries during this run; a rel it does not
  # record yet still has its pre-move baseline in the legacy manifest.
  fallback="$(manifest_legacy_fallback "$manifest_file")"
  [[ -n "$fallback" ]] || { echo ""; return 0; }
  read_rel="$(manifest_legacy_rel "$rel" "$manifest_file")"
  # grep exits 1 when no match; suppress it so set -eo pipefail doesn't kill the installer.
  hash="$(grep "  ${read_rel}$" "$fallback" 2>/dev/null | awk '{print $1}' | head -1 || true)"
  if [[ -z "$hash" && "$read_rel" != "$rel" ]]; then
    hash="$(grep "  ${rel}$" "$fallback" 2>/dev/null | awk '{print $1}' | head -1 || true)"
  fi
  [[ -n "$hash" ]] && printf '%s\n' "$hash"
  return 0
}

read_manifest_owner() {
  # Returns the recorded owner for a given rel path from the JSON metadata
  # companion, or empty string for legacy/plain manifests.
  local rel="$1"
  local manifest_file="${2:-$MANIFEST_FILE}"
  local metadata_file="${manifest_file}.json"
  local owner=""
  if [[ -f "$metadata_file" ]]; then
    owner="$(read_manifest_owner_from "$metadata_file" "$rel")"
    [[ -n "$owner" ]] && { printf '%s\n' "$owner"; return 0; }
  fi
  local fallback
  fallback="$(manifest_legacy_fallback "$manifest_file")"
  [[ -n "$fallback" ]] || { echo ""; return 0; }
  metadata_file="${fallback}.json"
  local legacy_rel
  legacy_rel="$(manifest_legacy_rel "$rel" "$manifest_file")"
  [[ -f "$metadata_file" ]] || { echo ""; return 0; }
  owner="$(read_manifest_owner_from "$metadata_file" "$legacy_rel")"
  if [[ -z "$owner" && "$legacy_rel" != "$rel" ]]; then
    owner="$(read_manifest_owner_from "$metadata_file" "$rel")"
  fi
  [[ -n "$owner" ]] && printf '%s\n' "$owner"
  return 0
}

# Print an entry's recorded owner from one metadata file (empty when absent).
read_manifest_owner_from() {
  local metadata_file="$1" rel="$2"
  [[ -f "$metadata_file" ]] || { echo ""; return 0; }
  python3 - "$metadata_file" "$rel" <<'PYEOF' || true
import json
import sys

path, rel = sys.argv[1:]
try:
    data = json.load(open(path))
except (OSError, ValueError):
    raise SystemExit(0)
entry = (data.get("entries") or {}).get(rel) or {}
owner = entry.get("owner")
if isinstance(owner, str):
    print(owner)
PYEOF
}

# The substituted values behind the baseline hash recorded for one path
# (issue #963). Only paths that receive substitution get an entry, and only
# the placeholders that path actually applies are recorded, so a verbatim copy
# never carries a misleading value. The historical-base resolver replays the
# baseline with these after a base-branch or upstream-slug change, instead of
# rendering history with today's values.
manifest_render_values() {
  local rel="$1" manifest_file="${2:-}" modes
  modes="$(project_template_placeholders "$rel")"
  # Generated Codex mirrors are rendered by the generator with the base branch
  # and upstream slug, even though their installed path is not in the copied
  # template allowlist. Record those values so a later base/slug change can
  # replay the baseline (#963).
  case "$rel" in
    .agents/skills/*|.codex/skills/*) modes="base upstream" ;;
  esac
  [[ -n "$modes" ]] || return 0
  # The global layer's CLAUDE.md shares the rel name but is installed verbatim.
  [[ "$manifest_file" == "${MANIFEST_FILE:-}" ]] || return 0
  case "$manifest_file" in
    "${GLOBAL_MANIFEST_FILE:-}"|"${CODEX_GLOBAL_MANIFEST_FILE:-}") return 0 ;;
  esac
  command -v python3 >/dev/null 2>&1 || return 0
  python3 - "$modes" "${BASE_BRANCH:-}" "${PROJECT_NAME:-}" "${UPSTREAM_REPO:-}" <<'PYEOF'
import json
import sys

modes = set(sys.argv[1].split())
base_branch, project_name, upstream = sys.argv[2:5]
values = {}
if "base" in modes and base_branch:
    values["base_branch"] = base_branch
if "name" in modes and project_name:
    values["project_name"] = project_name
if "upstream" in modes and upstream:
    values["upstream_repo"] = upstream
if values:
    print(json.dumps(values, sort_keys=True, separators=(",", ":")))
PYEOF
}

write_manifest_entry() {
  # Upsert: remove any existing entry for $rel, then append the new hash.
  local hash="$1"
  local rel="$2"
  local manifest_file="${3:-$MANIFEST_FILE}"
  local artifact_path="${4:-}"
  [[ -z "$hash" || -z "$manifest_file" ]] && return
  # agent-plan: classification only, never write the manifest.
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  if ! upgrade_manifest_mutation_allowed "$manifest_file" "$rel"; then
    return 0
  fi
  journal_manifest_mutation "$manifest_file" "$manifest_file" "${manifest_file}.json" || return 1
  # Capture the pre-run manifest pair before the FIRST entry is written, not
  # just before the first file write (issue #562). An up-to-date artifact
  # refreshes its manifest entry without ever calling _upgrade_write(), so
  # latching the snapshot there alone caught the flat manifest already mutated
  # and left rollback unable to restore it.
  snapshot_upgrade_metadata
  mkdir -p "$(dirname "$manifest_file")"
  if [[ ! -f "$manifest_file" ]]; then
    {
      echo "# The Rig manifest"
      echo "# Records the SHA256 of each Rig-owned file at last install."
      echo "# Used by the Upgrade strategy to detect user customizations."
      echo "# Committed to the repo. Do not edit manually."
    } > "$manifest_file"
  fi
  local tmp; tmp="$(mktemp)"
  grep -v "  ${rel}$" "$manifest_file" > "$tmp" 2>/dev/null || true
  echo "${hash}  ${rel}" >> "$tmp"
  mv "$tmp" "$manifest_file"
  write_manifest_metadata "$hash" "$rel" "$manifest_file" "$artifact_path" \
    "$(manifest_render_values "$rel" "$manifest_file")"
  _MANIFEST_PAIR_CACHE_MANIFEST=""
}

# Record the on-disk content of a Rig-owned artifact whose customization this
# upgrade deliberately preserved (converged, partially converged, or skipped).
# The manifest baseline stays the rendered template -- that is the contract that
# makes the next upgrade idempotent -- so this second hash is what lets doctor
# distinguish an intentional local edit from a hand-edit made after install
# without weakening the check for files that were never customized (#1009).
record_manifest_local_content() {
  local rel="$1" artifact="$2" manifest_file="${3:-$MANIFEST_FILE}"
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  local metadata_file="${manifest_file}.json" hash mode
  [[ -f "$metadata_file" ]] || return 0
  journal_manifest_mutation "$manifest_file" "$metadata_file" || return 1
  hash="$(sha256_file "$artifact")"
  [[ -n "$hash" ]] || return 0
  mode="$(manifest_artifact_mode "$artifact")"
  python3 - "$metadata_file" "$rel" "$hash" "$mode" <<'PYEOF'
import json, os, sys, tempfile

path, rel, digest, mode = sys.argv[1:]
try:
    with open(path) as fh:
        data = json.load(fh)
except (OSError, ValueError):
    raise SystemExit(0)
entries = data.get("entries")
entry = entries.get(rel) if isinstance(entries, dict) else None
if not isinstance(entry, dict) or entry.get("owner") != "rig":
    raise SystemExit(0)
entry["local_sha256"] = digest
entry["local_mode"] = mode or None
directory = os.path.dirname(path) or "."
fd, temporary = tempfile.mkstemp(prefix=".rig-manifest.", dir=directory, text=True)
try:
    with os.fdopen(fd, "w") as fh:
        json.dump(data, fh, indent=2, sort_keys=True)
        fh.write("\n")
    os.replace(temporary, path)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)
PYEOF
}

# The one-shot carry marker for a renamed path (issue #984): the successor it
# was carried into, the old file's content hash at that moment, the successor
# bytes written, and the template baseline recorded for it. Tab-joined; empty
# when the path was never carried. Stored at the top level of the metadata
# sidecar because write_manifest_metadata() replaces entries[rel] wholesale,
# and validate-manifest-provenance.py ignores keys outside "entries".
read_manifest_carry_marker() {
  local old_rel="$1" manifest_file="${2:-$MANIFEST_FILE}"
  local metadata_file="${manifest_file}.json"
  [[ -f "$metadata_file" ]] || { echo ""; return 0; }
  python3 - "$metadata_file" "$old_rel" <<'PYEOF' || true
import json
import sys

path, rel = sys.argv[1:]
try:
    with open(path) as fh:
        data = json.load(fh)
except (OSError, ValueError):
    raise SystemExit(0)
marker = (data.get("carried_renames") or {}).get(rel)
if not isinstance(marker, dict):
    raise SystemExit(0)
fields = [marker.get(key) for key in
          ("to", "source_sha256", "carried_sha256", "template_sha256")]
if not all(isinstance(value, str) and value for value in fields):
    raise SystemExit(0)
print("\t".join(fields))
PYEOF
}

# Record the migrated baseline a versioned migration established for one path
# (issue #925). The manifest entry already carries the baseline hash; this
# stores the bytes behind that hash as a content-addressed blob under
# `<manifest dir>/migration-baselines/<sha256>` (`<rig>/memory/
# migration-baselines/` for the project layer, the provider root for a global
# layer) and records only {sha256, migration, version, blob} in the metadata
# sidecar's top-level `migration_baselines` map keyed by layer-root rel. A
# later three-way merge can then use the migrated shape directly instead of
# proving it by scanning historical release tags, without duplicating whole
# files into the metadata JSON. Retention is manual: superseded blobs are
# harmless orphans and must not be pruned while any retained upgrade report or
# sidecar entry still references them.
#
# Caller contract: the bytes at PATH must be the baseline the step established
# (the same bytes the manifest row is written to). On replay, a future step
# that returns `details.path` for an already-applied step while the current
# file has been user-edited must not reach here with those user bytes as the
# baseline; 0001-pre-split-global-brain only names `path` when it is already
# the shipped core, so it cannot hit that case today.
#
# A no-op replay leaves both the blob and the sidecar byte-identical.
record_migration_baseline() {
  local rel="$1" path="$2" hash="$3" migration_id="$4"
  local manifest_file="${5:-$MANIFEST_FILE}"
  [[ -n "$rel" && -n "$path" && -n "$hash" && -n "$migration_id" ]] || return 0
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  local metadata_file="${manifest_file}.json"
  [[ -f "$metadata_file" ]] || return 0
  upgrade_manifest_mutation_allowed "$manifest_file" "$rel" || return 0
  local blob_rel="migration-baselines/${hash}"
  local check_status
  set +e
  python3 - "$metadata_file" "$rel" "$path" "$hash" "$migration_id" \
      "${INSTALLER_VERSION:-}" "$blob_rel" <<'PYEOF'
import hashlib
import json
import os
import sys

metadata, rel, path, digest, migration_id, version, blob_rel = sys.argv[1:8]
try:
    with open(metadata, encoding="utf-8") as handle:
        document = json.load(handle)
except (OSError, ValueError):
    raise SystemExit(2)
if not isinstance(document, dict) or document.get("schema_version") != 1:
    raise SystemExit(2)
try:
    with open(path, "rb") as handle:
        content = handle.read()
except OSError:
    raise SystemExit(2)
if hashlib.sha256(content).hexdigest() != digest:
    raise SystemExit(2)
entry = {
    "sha256": digest,
    "migration": migration_id,
    "version": version or None,
    "blob": blob_rel,
}
baselines = document.get("migration_baselines")
if not isinstance(baselines, dict):
    baselines = {}
existing = baselines.get(rel)
if isinstance(existing, dict):
    same = all(existing.get(key) == entry[key] for key in entry)
    if same and set(existing) == set(entry):
        blob_path = os.path.join(
            os.path.dirname(os.path.abspath(metadata)),
            *blob_rel.split("/")
        )
        try:
            with open(blob_path, "rb") as handle:
                blob = handle.read()
        except OSError:
            blob = None
        if blob is not None and hashlib.sha256(blob).hexdigest() == digest:
            raise SystemExit(3)
PYEOF
  check_status=$?
  set -e
  if [[ "$check_status" -eq 3 ]]; then
    return 0
  fi
  [[ "$check_status" -eq 0 ]] || return 1
  journal_manifest_mutation "$manifest_file" "$metadata_file" || return 1
  snapshot_upgrade_metadata
  python3 - "$metadata_file" "$rel" "$path" "$hash" "$migration_id" \
    "${INSTALLER_VERSION:-}" "$blob_rel" <<'PYEOF' || return 1
import hashlib
import json
import os
import sys
import tempfile

metadata, rel, path, digest, migration_id, version, blob_rel = sys.argv[1:8]
with open(metadata, encoding="utf-8") as handle:
    document = json.load(handle)
with open(path, "rb") as handle:
    content = handle.read()
if hashlib.sha256(content).hexdigest() != digest:
    raise SystemExit(2)
directory = os.path.dirname(os.path.abspath(metadata)) or "."
blob_path = os.path.join(directory, *blob_rel.split("/"))
os.makedirs(os.path.dirname(blob_path), exist_ok=True)
try:
    with open(blob_path, "rb") as handle:
        current_blob = handle.read()
except OSError:
    current_blob = None
if current_blob is None or hashlib.sha256(current_blob).hexdigest() != digest:
    descriptor, temporary_blob = tempfile.mkstemp(
        prefix=".migration-baseline.", dir=os.path.dirname(blob_path)
    )
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(content)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary_blob, blob_path)
        temporary_blob = None
    finally:
        if temporary_blob is not None and os.path.exists(temporary_blob):
            os.unlink(temporary_blob)
baselines = document.get("migration_baselines")
if not isinstance(baselines, dict):
    baselines = {}
baselines[rel] = {
    "sha256": digest,
    "migration": migration_id,
    "version": version or None,
    "blob": blob_rel,
}
document["migration_baselines"] = baselines
fd, temporary = tempfile.mkstemp(prefix=".rig-manifest.", dir=directory, text=True)
try:
    with os.fdopen(fd, "w") as handle:
        json.dump(document, handle, indent=2, sort_keys=True)
        handle.write("\n")
    os.replace(temporary, metadata)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)
PYEOF
  return 0
}

# Record that `old_rel` was carried into `to`, keyed by the content hash the old
# file had at that moment (issue #984). A later run with the same content is a
# no-op; an edit changes source_sha256 and the carry may run again. Additive
# schema v1 metadata: no schema bump, and a legacy install with no sidecar
# simply has no marker.
write_manifest_carry_marker() {
  local old_rel="$1" to="$2" source_sha="$3" carried_sha="$4" template_sha="$5"
  local manifest_file="${6:-$MANIFEST_FILE}" metadata_file
  [[ -n "$old_rel" && -n "$to" && -n "$manifest_file" ]] || return 0
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  upgrade_manifest_mutation_allowed "$manifest_file" "$to" || return 0
  journal_manifest_mutation "$manifest_file" "${manifest_file}.json" || return 1
  snapshot_upgrade_metadata
  metadata_file="${manifest_file}.json"
  mkdir -p "$(dirname "$metadata_file")"
  python3 - "$metadata_file" "$old_rel" "$to" "$source_sha" "$carried_sha" \
    "$template_sha" "$INSTALLER_VERSION" <<'PYEOF'
import json, os, sys, tempfile

(path, old_rel, to, source_sha, carried_sha,
 template_sha, version) = sys.argv[1:]
try:
    with open(path) as fh:
        data = json.load(fh)
except FileNotFoundError:
    data = {
        "schema": "https://the-rig.dev/schemas/manifest/v1",
        "schema_version": 1,
        "entries": {},
    }
except (OSError, ValueError):
    # An unreadable sidecar is the manifest writer's problem, not a reason to
    # abort a carry that already landed. Leave it for that writer to report.
    sys.exit(0)
if not isinstance(data, dict) or data.get("schema_version") != 1:
    sys.exit(0)
carried = data.get("carried_renames")
if not isinstance(carried, dict):
    carried = {}
carried[old_rel] = {
    "to": to,
    "source_sha256": source_sha,
    "carried_sha256": carried_sha,
    "template_sha256": template_sha,
    "version": version or None,
}
data["carried_renames"] = carried

directory = os.path.dirname(path) or "."
fd, temporary = tempfile.mkstemp(prefix=".rig-manifest.", dir=directory, text=True)
try:
    with os.fdopen(fd, "w") as fh:
        json.dump(data, fh, indent=2, sort_keys=True)
        fh.write("\n")
    os.replace(temporary, path)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)
PYEOF
}

# Record which installer version last completed a run over one installed
# layer (issue #871). Kept separate from every entry's base_revision on
# purpose: base_revision is the per-artifact template baseline a future
# three-way merge and rollback rely on, so a converged run that rewrites
# nothing must not claim those artifacts now derive from the new revision.
# /rig-self-upgrade --version prefers this run-level field for the layer version,
# which lets a no-op upgrade report the version it actually ran at without
# changing per-artifact baseline semantics.
stamp_manifest_last_run() {
  local manifest_file="${1:-${MANIFEST_FILE:-}}"
  local metadata_file="${manifest_file}.json"
  # A layer with no metadata sidecar is a legacy install; creating one here
  # would turn "no version metadata" into a fabricated layer version.
  [[ -n "$manifest_file" && -f "$metadata_file" ]] || return 0
  # F2: a missing/empty VERSION file yields "unknown" (or nothing). Never
  # record that as a run stamp: --version would then prefer it over the
  # per-entry aggregate that still carries real versions.
  [[ -n "${INSTALLER_VERSION:-}" && "$INSTALLER_VERSION" != unknown ]] || return 0
  # agent-plan: classification only, never write the sidecar.
  [[ "${AGENT_DRY_RUN:-false}" == true ]] && return 0
  journal_manifest_mutation "$manifest_file" "$metadata_file" || return 1
  python3 - "$metadata_file" "$INSTALLER_VERSION" <<'PYEOF'
import json, os, sys, tempfile

path, version = sys.argv[1:]
try:
    with open(path) as fh:
        data = json.load(fh)
except (OSError, ValueError):
    sys.exit(0)
if not isinstance(data, dict) or data.get("schema_version") != 1:
    sys.exit(0)
data["last_run_version"] = version

directory = os.path.dirname(path) or "."
fd, temporary = tempfile.mkstemp(prefix=".rig-manifest.", dir=directory, text=True)
try:
    with os.fdopen(fd, "w") as fh:
        json.dump(data, fh, indent=2, sort_keys=True)
        fh.write("\n")
    os.replace(temporary, path)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)
PYEOF
}

# ── Locate the script's own directory (works with symlinks) ───────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GLOBAL_TEMPLATES="$SCRIPT_DIR/templates/global"
PROJECT_TEMPLATES="$SCRIPT_DIR/templates/project"
INSTALLER_VERSION="$(cat "$SCRIPT_DIR/VERSION" 2>/dev/null || echo "unknown")"
CAPABILITY_MANIFEST="${_RIG_CAPABILITY_MANIFEST:-$SCRIPT_DIR/installer/capabilities.v1.json}"
# The upstream repository slug has exactly one source of truth. Templates ship
# an [UPSTREAM_REPO] placeholder; every render site below reads the value here
# so a fork retargets installer/upstream-repo.txt and nothing else (#887).
UPSTREAM_REPO=""
_UPSTREAM_REPO_MISSING=false
if [[ -r "$SCRIPT_DIR/installer/upstream-repo.txt" ]]; then
  UPSTREAM_REPO="$(awk '!/^[[:space:]]*#/ && NF { print $1; exit }' \
    "$SCRIPT_DIR/installer/upstream-repo.txt")"
fi
[[ -n "$UPSTREAM_REPO" ]] || _UPSTREAM_REPO_MISSING=true
_EARLY_PREFLIGHT=false
_EARLY_PREFLIGHT_JSON=false
# issue #476: the real AGENT_MODE assignment happens much later, inside the
# --strategy case statement below (it needs TARGET/COLLISION_STRATEGY
# resolution machinery that isn't set up yet this early). The drift check
# right below this loop runs before that point, so it can't just read
# AGENT_MODE -- it needs its own early, standalone lookahead over $@,
# exactly like the --preflight/--json scan above, to know whether
# agent-plan/agent-upgrade was requested before deciding whether it's safe
# to print unguarded narration or block on an interactive prompt.
_EARLY_AGENT_MODE=false
# Issue #880: the drift check below runs before the real flag parser, so it
# needs its own lookahead to know whether the caller already decided this run.
# Any of --strategy (except `interactive`, which asks to be prompted) /
# --target / --project-only / --global-only means a tty must not block on the
# stale-installer menu.
_EARLY_HAS_SELECTOR=false
_EARLY_STRATEGY_INTERACTIVE=false
_early_args=("$@")
for ((_early_i = 0; _early_i < ${#_early_args[@]}; _early_i++)); do
  case "${_early_args[$_early_i]}" in
    --preflight) _EARLY_PREFLIGHT=true ;;
    --json) _EARLY_PREFLIGHT_JSON=true ;;
    --global-only|--project-only) _EARLY_HAS_SELECTOR=true ;;
    --target) _EARLY_HAS_SELECTOR=true ;;
    # --recover and --repair-stale are single-word flags that the real parser
    # turns into strategy=upgrade (see the flag loop). They already decide the
    # run, so the drift check must not offer its menu on a tty for them either
    # (issue #880 review, F5).
    --recover|--repair-stale) _EARLY_HAS_SELECTOR=true ;;
    --strategy)
      _EARLY_HAS_SELECTOR=true
      # Last-wins, matching the real _FLAG_STRATEGY parser further down
      # (a plain forward-loop overwrite is naturally last-wins) -- every
      # occurrence must unconditionally reassign _EARLY_AGENT_MODE, not
      # just set it true and never reset it, or a duplicated --strategy
      # flag (e.g. "--strategy agent-plan --strategy merge") leaves this
      # true even though the run actually resolves to a human-capable
      # strategy (issue #483). Same last-wins rule for `interactive`.
      if [[ $((_early_i + 1)) -lt ${#_early_args[@]} ]]; then
        case "${_early_args[$((_early_i + 1))]}" in
          agent-plan|agent-upgrade) _EARLY_AGENT_MODE=true ;;
          *) _EARLY_AGENT_MODE=false ;;
        esac
        case "${_early_args[$((_early_i + 1))]}" in
          interactive) _EARLY_STRATEGY_INTERACTIVE=true ;;
          *) _EARLY_STRATEGY_INTERACTIVE=false ;;
        esac
      fi
      ;;
  esac
done
_EARLY_EXPLICIT_RUN=false
if [[ "$_EARLY_HAS_SELECTOR" == true && "$_EARLY_STRATEGY_INTERACTIVE" != true ]]; then
  _EARLY_EXPLICIT_RUN=true
fi

# ── Installer branch drift check ─────────────────────────────────────────────
# If the installer lives inside a git repo, check whether it's behind its
# remote tracking branch. A stale installer installs stale templates.
# Runs silently if there's no remote, no network, or no git.
# Tests can override _RIG_DRIFT_DIR to point to a mock repo.
#
# Never for agent-plan/agent-upgrade (issue #476): this block used to be
# gated only on _EARLY_PREFLIGHT, and every warn()/echo call inside it is
# either unconditional or gated on the real AGENT_MODE variable, which
# isn't assigned yet at this point in the script regardless of --strategy.
# That meant an agent-plan/agent-upgrade run whose installer checkout was
# behind its remote always leaked this block's narration onto stdout ahead
# of the documented single JSON document -- and, far worse, if stdin was
# also a TTY (not uncommon for CI runners or interactive agent sessions),
# fell into the interactive `read` a few lines down and hung indefinitely
# waiting for input that would never come.
_DRIFT_DIR="${_RIG_DRIFT_DIR:-$SCRIPT_DIR}"
if [[ "$_EARLY_PREFLIGHT" != true && "$_EARLY_AGENT_MODE" != true ]] && git -C "$_DRIFT_DIR" rev-parse --git-dir >/dev/null 2>&1; then
  git -C "$_DRIFT_DIR" fetch --quiet 2>/dev/null || true
  _TRACKING=$(git -C "$_DRIFT_DIR" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)
  if [[ -n "$_TRACKING" ]]; then
    _BEHIND=$(git -C "$_DRIFT_DIR" rev-list "HEAD..${_TRACKING}" --count 2>/dev/null || echo 0)
    if [[ "$_BEHIND" -gt 0 ]]; then
      warn "The installer is ${_BEHIND} commit(s) behind ${_TRACKING}."
      warn "Running from a stale version may install outdated hooks and commands."
      blank
      if [[ ! -t 0 || "$_EARLY_EXPLICIT_RUN" == true ]]; then
        # Non-interactive (CI / piped stdin), or an explicit-flag run on a
        # tty (issue #880): warn and continue, don't block on a menu.
        warn "Run: git -C \"$_DRIFT_DIR\" pull   to get the latest version first."
        warn "Proceeding with the current version..."
        blank
      else
        echo "  Options:"
        echo "    1) Update now and re-run (recommended)"
        echo "    2) Continue with current version"
        echo "    3) Exit"
        blank
        read -r -p "  Choice [1/2/3]: " _STALE_CHOICE || true
        case "${_STALE_CHOICE:-}" in
          1)
            info "Pulling latest..."
            git -C "$_DRIFT_DIR" pull
            exec "$SCRIPT_DIR/install.sh" "$@"
            ;;
          2)
            warn "Proceeding with stale installer. Some installed files may be outdated."
            blank
            ;;
          *)
            echo "Exiting."
            exit 0
            ;;
        esac
      fi
    fi
  fi
fi

# ── Parse flags ───────────────────────────────────────────────────────────────
DO_GLOBAL=true
DO_PROJECT=true
_FLAG_GLOBAL_ONLY=false
_FLAG_PROJECT_ONLY=false
ADOPT_LEGACY_RIG_DIR=false # explicit migration of pre-owner external installs
EXTERNAL_RIG_DIR=""   # set via --rig-dir <path>
RIG_TRACKING=""       # set during project-layer tracking detection; empty for global-only runs
_FLAG_STRATEGY=""     # set via --strategy <name>   (skips interactive prompt)
_FLAG_TARGET=""       # set via --target <path>     (skips interactive prompt)
_FLAG_PROJECT_NAME="" # set via --project-name <n>  (skips interactive prompt)
_FLAG_BASE_BRANCH=""  # set via --base-branch <n>   (skips interactive prompt)
_FLAG_TRACKING=""     # set via --tracking <mode>   (skips tracking prompt; orthogonal to --target)
_FLAG_PROJECTS_ROOT="" # explicit user-level project discovery root
# Issue #920: how a three-way text merge resolves the hunks that genuinely
# collide. `ours` keeps the user's side of each conflicting block while every
# non-conflicting upstream hunk is still applied; `markers` writes resolvable
# diff3 markers in place; `ask` prompts once per block and is interactive
# only (a non-tty stdin falls back to `ours` and says so). Invariant across
# all three: convergence is partial, never all-or-nothing per file.
UPGRADE_CONFLICT_MODE="ours"
RECOVER_ONLY=false
# Set by recover_upgrade_transaction() only after the transaction directory
# has actually been removed, so --recover never prints a false success.
UPGRADE_RECOVERY_PERFORMED=false
REPAIR_STALE=false
SKIP_GIT_HOOKS=false       # set via --skip-git-hooks    (stealth: skip .git/hooks/ writes)
INSTALL_FEATURE_DOCS=false # set via --feature-docs      (gates doc-feature/feature-context/etc.)
INSTALL_SUBAGENTS=false    # set via --subagents          (gates subagent-start.sh + SubagentStart hook)
INSTALL_AUTO_APPROVE_MD=false # set via --auto-approve-md (fresh project brain only)
INSTALL_REVIEW_POLICY=false # set via --review-policy     (seed-once root REVIEW.md)
INSTALL_CONTRIBUTE=false   # set via --contribute         (gates rig-self-feedback.md + rig-self-improve.md)
INSTALL_NOTIFICATIONS=false
_FLAG_NO_GITHUB_TEMPLATES=false # set via --no-github-templates (omit .github/)
_FLAG_GLOBAL_AGENT=""
_FLAG_PROJECT_AGENT=""
PREFLIGHT_ONLY=false
JSON_OUTPUT=false
# AGENT_MODE: "" (default) | "plan" (--strategy agent-plan) | "apply" (--strategy agent-upgrade).
# AGENT_DRY_RUN: true only for AGENT_MODE=plan. Every mutation primitive in this
# script (write_manifest_entry, backup_file, ensure_upgrade_transaction,
# record_created, write_agent_state, rewrite_project_root_references, the
# copy_file/_copy_upgrade_existing/_copy_global_file_upgrade family, and a
# handful of directly-guarded cp/mkdir/sed/chmod/rm call sites) checks this
# flag and no-ops when true, so agent-plan can run the real classification
# logic used by --strategy upgrade with zero writes to the target.
AGENT_DRY_RUN=false
# Set after a successful Codex project merge when the project is untrusted, so
# the install summary can say the merge is inert until the user grants trust
# (issue #818). Empty means Codex is not a selected target or the layer loads.
_CODEX_TRUST_DETAIL=""
_CODEX_TRUST_ACTION=""

for arg in "$@"; do
  case "$arg" in
    --global-only)      DO_PROJECT=false; _FLAG_GLOBAL_ONLY=true ;;
    --project-only)     DO_GLOBAL=false; _FLAG_PROJECT_ONLY=true ;;
    --adopt-legacy-rig-dir) ADOPT_LEGACY_RIG_DIR=true ;;
    --skip-git-hooks)   SKIP_GIT_HOOKS=true ;;
    --feature-docs)     INSTALL_FEATURE_DOCS=true ;;
    --subagents)        INSTALL_SUBAGENTS=true ;;
    --auto-approve-md)  INSTALL_AUTO_APPROVE_MD=true ;;
    --review-policy)    INSTALL_REVIEW_POLICY=true ;;
    --contribute)       INSTALL_CONTRIBUTE=true ;;
    --notifications)    INSTALL_NOTIFICATIONS=true ;;
    --no-github-templates) _FLAG_NO_GITHUB_TEMPLATES=true ;;
    --preflight)        PREFLIGHT_ONLY=true ;;
    --recover)          RECOVER_ONLY=true; _FLAG_STRATEGY="upgrade" ;;
    --repair-stale)     REPAIR_STALE=true; _FLAG_STRATEGY="upgrade" ;;
    --json)             JSON_OUTPUT=true ;;
    --global-agent|--project-agent|--projects-root)
      ;;
    --rig-dir|--strategy|--target|--project-name|--base-branch|--tracking|--projects-root|--conflicts)
      # two-arg flags; value captured in the loop below
      ;;
    --conflicts=*)
      UPGRADE_CONFLICT_MODE="${arg#--conflicts=}" ;;
    --version|-v)
      VERSION_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/VERSION"
      if [[ -f "$VERSION_FILE" ]]; then
        echo "The Rig v$(cat "$VERSION_FILE")"
      else
        echo "The Rig (VERSION file not found)"
      fi
      exit 0
      ;;
    --help|-h)
      echo "Usage: ./install.sh [options]"
      blank
      echo "Interactive (no flags): prompts 'What are you doing?' and guides from there."
      blank
      echo "Layer flags (override the intent menu):"
      echo "  --global-only         Install only the global layer. The provider is detected when"
      echo "                        --global-agent is omitted: the recorded selection, then claude"
      echo "                        if it is on PATH, then codex. A machine with neither CLI"
      echo "                        still gets a failure that names the working selector."
      echo "  --project-only        Scaffold project layer only"
      echo "                        --global-only and --project-only are mutually exclusive;"
      echo "                        omit both to install both layers."
      echo "  --global-agent <name> Global agent target: claude | codex | both | none"
      echo "                        Codex's global layer installs 6 personal skills, a Rig-owned"
      echo "                        brain at CODEX_HOME/rig/global.md (default ~/.agents) with"
      echo "                        mirrored rig-rules, and one pointer block in CODEX_HOME/AGENTS.md."
      echo "                        The block points at the brain; AGENTS.override.md wins."
      echo "                        OpenCode has no Rig global layer."
      echo "  --project-agent <name> Project agent target: claude | codex | opencode | both | all | comma-separated providers | none"
      echo "                        OpenCode is project-only; global and lifecycle support are unavailable."
      echo "  --preflight           Validate targets and prerequisites without writing"
      echo "  --recover             Restore the last interrupted upgrade transaction"
      echo "  --repair-stale        Remove only confirmed-missing manifest entries"
      echo "  --json                Emit JSON (valid only with --preflight)"
      blank
      echo "Non-interactive flags (bypass all prompts — useful for scripting and CI):"
      echo "  Any of --strategy/--target/--project-only/--global-only means the run is"
      echo "  non-interactive: confirmations take their documented default and say so."
      echo "  --strategy <name>     Set strategy directly."
      echo "                        Values: merge | skip | overwrite | upgrade | interactive |"
      echo "                                agent-plan | agent-upgrade"
      echo "                        merge    — new/drop-in install (safe default; smart-merges settings.json)"
      echo "                        skip     — only install files that don't exist yet"
      echo "                        upgrade  — auto-update unmodified Rig files; prompt on customized; skip user-owned"
      echo "                        overwrite — replace everything; back up originals"
      echo "                        agent-plan    — read-only: emit a JSON plan of what upgrade"
      echo "                                        would do; zero writes; exit 3 if any file"
      echo "                                        needs manual review (see UPGRADE_WORKFLOW.md)"
      echo "                        agent-upgrade — apply safe updates plus guarded convergence"
      echo "                                        for customized files; emit JSON; exit 3 if"
      echo "                                        any file was left for manual review"
      echo "  --target <path>       Set target project directory."
      echo "  --project-name <name> Set project name (used in CLAUDE.md substitution)."
      echo "  --base-branch <name>  Set base branch name. Default: the single base-branch:"
      echo "                        line in the target CLAUDE.md, then the configured"
      echo "                        git-remote's HEAD, then origin/HEAD, then main."
      echo "                        Substituted into workflow examples and CLAUDE.md."
      echo "  --tracking <mode>     Set .rig/ tracking mode without a prompt."
      echo "                        Values: repo | local | external | stealth"
      echo "                        repo     — .rig/ committed with the project (default)"
      echo "                        local    — .rig/ in .git/info/exclude; invisible to teammates"
      echo "                        external — .rig/ outside the repo (requires --rig-dir)"
      echo "                        stealth  — zero Rig traces; hooks go to .git/hooks/"
      echo "                        Orthogonal to --target: both can be used together."
      echo "  --projects-root <dir> Add an existing absolute directory to user-level project discovery."
      echo "  --conflicts <mode>    How a rig upgrade resolves a text hunk that both sides"
      echo "                        changed (issue #920):"
      echo "                        ours    — keep your side of each conflicting hunk; every"
      echo "                                  other upstream hunk still applies (default)"
      echo "                        markers — write resolvable diff3 markers in place"
      echo "                        ask     — prompt once per conflict block (tty only;"
      echo "                                  falls back to ours without a tty)"
      echo "                        Convergence is partial in every mode: a file is never"
      echo "                        skipped whole because one hunk collided."
      blank
      echo "Other:"
      echo "  --rig-dir <path>      Install .rig/ to an external path outside the repo."
      echo "                        Writes a .rigpath pointer file at the project root."
      echo "                        Useful for shared repos where teammates don't use The Rig."
      echo "  --adopt-legacy-rig-dir  Adopt an old external/stealth install with a manifest"
      echo "                        but no owner record. Requires --project-only, --target,"
      echo "                        --rig-dir, --tracking and --strategy upgrade."
      echo "  --feature-docs        Install feature-documentation commands (opt-in)."
      echo "                        Includes: /rig-doc-write, /rig-doc-list, /rig-doc-load,"
      echo "                        /rig-doc-refresh, docs/INDEX.md, and docs/features/README.md."
      echo "                        Skipped by default — add for projects that maintain"
      echo "                        end-to-end feature traces."
      echo "  --subagents           Install multi-agent hook (opt-in)."
      echo "                        Installs subagent-start.sh and wires the SubagentStart"
      echo "                        event in settings.json. Skipped by default — add for"
      echo "                        projects that use Claude Code multi-agent workflows."
      echo "  --auto-approve-md     Opt in to safe Rig Markdown note auto-approval for a"
      echo "                        fresh project CLAUDE.md; existing settings are preserved."
      echo "  --review-policy       Seed root REVIEW.md review-policy template (opt-in,"
      echo "                        user-owned, seed-once). Creates only when absent; never"
      echo "                        overwrites or updates an existing file under any strategy."
      echo "                        Claude Code reads root REVIEW.md natively; Rig review"
      echo "                        commands read it from the pinned base commit for all"
      echo "                        providers. Stealth mode excludes a seeded copy from git."
      echo "  --contribute          Install Rig contributor commands (opt-in)."
      echo "                        Installs /rig-self-feedback and /rig-self-improve. Useful for"
      echo "                        developers who maintain The Rig or a fork."
      echo "  --notifications       Enable audible/visual agent notifications (opt-in)."
      echo "                        Global layer only; has no effect with --project-only."
      echo "                        Claude: installs \$CLAUDE_CONFIG_DIR/bin/rig-notify"
      echo "                        (default ~/.claude/bin) and wires settings.json hooks."
      echo "                        Codex: installs \$CODEX_HOME/bin/rig-notify when"
      echo "                        CODEX_HOME is set (default ~/.agents/bin), which the"
      echo "                        project .codex hook adapter invokes. macOS only."
      echo "  --no-github-templates  Omit .github/ issue and PR templates (for projects"
      echo "                        tracked outside GitHub). A target CLAUDE.md that"
      echo "                        already declares a non-GitHub issue-tracking: value"
      echo "                        omits them by default."
      blank
      echo "Provider configuration roots (issue #706):"
      echo "  CLAUDE_CONFIG_DIR     Relocates the global Claude layer from ~/.claude."
      echo "  CODEX_HOME            Relocates global Codex skills and the notification"
      echo "                        helper from ~/.agents; Codex config reads honor it too."
      echo "                        When unset, the historical paths are used unchanged."
      echo "  --skip-git-hooks      Stealth mode only: skip writing hooks to .git/hooks/."
      echo "                        Use when the project already manages git hooks via Husky"
      echo "                        or another tool and you want to avoid the conflict."
      echo "  --version, -v         Print The Rig version and exit."
      exit 0
      ;;
  esac
done

# The slug is needed only when a project template is rendered. Keep --help and
# --version working on a partial source tree (they exit inside the loop above);
# a real render without the file warns and leaves the placeholder visible
# instead of failing the whole run.
if [[ "$_UPSTREAM_REPO_MISSING" == true && "$DO_PROJECT" == true ]]; then
  # stderr, not warn(): --preflight --json and agent mode own stdout.
  echo -e "${YELLOW}!${RESET} installer/upstream-repo.txt is missing a repository slug; [UPSTREAM_REPO] will not be rendered." >&2
fi

# Capture two-argument flag values
args=("$@")
for (( i=0; i<${#args[@]}; i++ )); do
  case "${args[$i]}" in
    --global-agent|--project-agent|--projects-root)
      if [[ $((i+1)) -ge ${#args[@]} || -z "${args[$((i+1))]:-}" || "${args[$((i+1))]:-}" == --* ]]; then
        error "${args[$i]} requires a value"
        exit 2
      fi ;;
  esac
  if [[ "${args[$i]}" == "--rig-dir" && $((i+1)) -lt ${#args[@]} ]]; then
    EXTERNAL_RIG_DIR="${args[$((i+1))]}"
  fi
  if [[ "${args[$i]}" == "--strategy" && $((i+1)) -lt ${#args[@]} ]]; then
    _FLAG_STRATEGY="${args[$((i+1))]}"
  fi
  if [[ "${args[$i]}" == "--conflicts" && $((i+1)) -lt ${#args[@]} ]]; then
    UPGRADE_CONFLICT_MODE="${args[$((i+1))]}"
  fi
  if [[ "${args[$i]}" == "--target" && $((i+1)) -lt ${#args[@]} ]]; then
    _FLAG_TARGET="${args[$((i+1))]}"
  fi
  if [[ "${args[$i]}" == "--project-name" && $((i+1)) -lt ${#args[@]} ]]; then
    _FLAG_PROJECT_NAME="${args[$((i+1))]}"
  fi
  if [[ "${args[$i]}" == "--base-branch" && $((i+1)) -lt ${#args[@]} ]]; then
    _FLAG_BASE_BRANCH="${args[$((i+1))]}"
  fi
  if [[ "${args[$i]}" == "--tracking" && $((i+1)) -lt ${#args[@]} ]]; then
    _FLAG_TRACKING="${args[$((i+1))]}"
  fi
  if [[ "${args[$i]}" == "--projects-root" && $((i+1)) -lt ${#args[@]} ]]; then
    _FLAG_PROJECTS_ROOT="${args[$((i+1))]}"
  fi
  if [[ "${args[$i]}" == "--global-agent" && $((i+1)) -lt ${#args[@]} ]]; then
    _FLAG_GLOBAL_AGENT="${args[$((i+1))]}"
  fi
  if [[ "${args[$i]}" == "--project-agent" && $((i+1)) -lt ${#args[@]} ]]; then
    _FLAG_PROJECT_AGENT="${args[$((i+1))]}"
  fi
done

if [[ "$_FLAG_GLOBAL_ONLY" == true && "$_FLAG_PROJECT_ONLY" == true ]]; then
  error "--global-only and --project-only are mutually exclusive; omit one to install its layer"
  exit 2
fi
if [[ -n "$_FLAG_PROJECTS_ROOT" && "$DO_PROJECT" != true ]]; then
  error "--projects-root requires the project layer"
  exit 2
fi
if [[ -n "$_FLAG_PROJECTS_ROOT" ]]; then
  _FLAG_PROJECTS_ROOT="$(python3 "$SCRIPT_DIR/installer/set-projects-root.py" check "$_FLAG_PROJECTS_ROOT")" || exit 2
fi

# Issue #920: an unknown conflict mode must fail loudly. Silently coercing it
# would leave the operator believing they picked `markers` when they got
# `ours`, which is the one distinction this flag exists to make.
case "$UPGRADE_CONFLICT_MODE" in
  ours|markers|ask) ;;
  *)
    error "--conflicts must be one of: ours | markers | ask (got '${UPGRADE_CONFLICT_MODE}')"
    exit 2
    ;;
esac

# Set AGENT_MODE/AGENT_DRY_RUN as soon as --strategy is known (rather than
# down in the intent-menu bypass block below) so the info/success/warn/bold/
# ask/confirm wrappers defined at the top of this script — and every banner
# or prompt printed between here and the intent-menu block — are already
# gated before anything runs. The intent-menu block below still owns setting
# COLLISION_STRATEGY itself.
case "$_FLAG_STRATEGY" in
  agent-plan)
    AGENT_MODE="plan"
    AGENT_DRY_RUN=true
    ;;
  agent-upgrade)
    AGENT_MODE="apply"
    AGENT_DRY_RUN=false
    ;;
esac

# Agent-target contract. Selectors are intentionally separate from layer flags.
if [[ "$JSON_OUTPUT" == true && "$PREFLIGHT_ONLY" != true ]]; then
  error "--json is valid only with --preflight"
  exit 2
fi
if [[ "$DO_GLOBAL" != true && -n "$_FLAG_GLOBAL_AGENT" ]] ||
   [[ "$DO_PROJECT" != true && -n "$_FLAG_PROJECT_AGENT" ]]; then
  error "An agent selector was supplied for a disabled layer"
  exit 2
fi
normalize_agent_target() {
  local value="$1" item result="" found_claude=false found_codex=false found_opencode=false
  case "$value" in
    none|claude|codex|opencode|both|all) printf '%s' "$value"; return 0 ;;
  esac
  [[ -n "$value" ]] || return 1
  [[ "$value" != ,* && "$value" != *, && "$value" != *,,* ]] || return 1
  local IFS=,
  local -a providers
  read -r -a providers <<< "$value"
  for item in "${providers[@]}"; do
    case "$item" in
      claude) [[ "$found_claude" == false ]] || return 1; found_claude=true ;;
      codex) [[ "$found_codex" == false ]] || return 1; found_codex=true ;;
      opencode) [[ "$found_opencode" == false ]] || return 1; found_opencode=true ;;
      *) return 1 ;;
    esac
  done
  [[ "$found_claude" == true || "$found_codex" == true || "$found_opencode" == true ]] || return 1
  [[ "$found_claude" != true ]] || result=claude
  if [[ "$found_codex" == true ]]; then result="${result:+$result,}codex"; fi
  if [[ "$found_opencode" == true ]]; then result="${result:+$result,}opencode"; fi
  if [[ "$result" == "claude,codex" ]]; then result=both; fi
  if [[ "$result" == "claude,codex,opencode" ]]; then result=all; fi
  printf '%s' "$result"
}
for _layer in global project; do
  case "$_layer" in global) _flag_var=_FLAG_GLOBAL_AGENT;; project) _flag_var=_FLAG_PROJECT_AGENT;; esac
  _agent_value="${!_flag_var:-}"
  [[ -n "$_agent_value" ]] || continue
  _normalized_agent_value="$(normalize_agent_target "$_agent_value")" || {
    error "Invalid agent target '$_agent_value' (expected claude, codex, opencode, both, all, comma-separated providers, or none)"
    exit 2
  }
  printf -v "$_flag_var" '%s' "$_normalized_agent_value"
done
case "${_FLAG_GLOBAL_AGENT:-}" in opencode|all|claude,opencode|codex,opencode)
  error "OpenCode global support is unavailable; select OpenCode only for the project layer"
  exit 2 ;;
esac
# Provider detection for the global layer (#828). An explicit selector always
# wins; a recorded selection is applied below, once
# ~/.rig/install-targets.json has been read. When neither exists, prefer a
# provider that is actually on PATH -- Claude first (the historical default),
# then Codex -- and fall back to Claude so a machine with neither CLI still
# fails with a message naming the working flag instead of silently doing
# nothing. _RIG_TEST_MISSING_COMMANDS keeps the choice deterministic in tests.
_provider_on_path() {
  local provider="$1"
  [[ ",${_RIG_TEST_MISSING_COMMANDS:-}," != *",${provider},"* ]] || return 1
  command -v "$provider" >/dev/null 2>&1
}

detect_global_agent() {
  local provider
  for provider in claude codex; do
    if _provider_on_path "$provider"; then
      printf '%s' "$provider"
      return 0
    fi
  done
  printf '%s' claude
}

GLOBAL_AGENT="${_FLAG_GLOBAL_AGENT:-}"
PROJECT_AGENT="${_FLAG_PROJECT_AGENT:-claude}"

if [[ "$ADOPT_LEGACY_RIG_DIR" == true ]] &&
   { [[ "$_FLAG_PROJECT_ONLY" != true || -z "$_FLAG_TARGET" || -z "$EXTERNAL_RIG_DIR" ]] ||
     [[ "$_FLAG_TRACKING" != external && "$_FLAG_TRACKING" != stealth ]] ||
     [[ "$_FLAG_STRATEGY" != upgrade && "$_FLAG_STRATEGY" != agent-plan &&
        "$_FLAG_STRATEGY" != agent-upgrade ]]; }; then
  error "--adopt-legacy-rig-dir requires --project-only, --target, --rig-dir, --tracking external|stealth, and an upgrade strategy"
  exit 2
fi

if [[ "$PREFLIGHT_ONLY" != true && "$JSON_OUTPUT" != true && "$INSTALL_NOTIFICATIONS" != true ]]; then
  if installer_interactive; then
    confirm "Enable audible/visual agent notifications?" "n" && INSTALL_NOTIFICATIONS=true || true
  else
    # Issue #880: an explicit strategy/target/layer decided this run, so take
    # the documented default instead of blocking a tty on a question the
    # caller never asked. State the choice so it is never a silent decision.
    # The --notifications hint is only useful when the global layer is part of
    # the run; for --project-only the flag is a documented no-op (issue #880
    # review, F3).
    if [[ "$DO_GLOBAL" == true ]]; then
      info "notifications: off (non-interactive, rerun with --notifications)"
    else
      info "notifications: off (project-only run installs no notification helper)"
    fi
  fi
fi

agent_json() {
  case "$1" in
    claude) printf '["claude"]' ;;
    codex) printf '["codex"]' ;;
    opencode) printf '["opencode"]' ;;
    both) printf '["claude","codex"]' ;;
    all) printf '["claude","codex","opencode"]' ;;
    none) printf '[]' ;;
    claude,opencode) printf '["claude","opencode"]' ;;
    codex,opencode) printf '["codex","opencode"]' ;;
    claude,codex,opencode) printf '["claude","codex","opencode"]' ;;
  esac
}
has_agent() {
  local set="$1" agent="$2"
  [[ "$set" == both && ( "$agent" == claude || "$agent" == codex ) ]] && return 0
  [[ "$set" == all ]] && return 0
  [[ ",$set," == *",$agent,"* ]]
}

# A disabled layer has no provider to report (#910). Keep the layer's stored
# agent value untouched for enablement decisions; this is display only.
layer_target_label() {
  local enabled="$1" agent="$2"
  if [[ "$enabled" == true ]]; then
    printf '%s' "$agent"
  else
    printf 'disabled'
  fi
}

project_has_existing_rig_install() {
  local target="$1" state_file="${2:-}"
  [[ -f "$target/.rigpath" || -f "$target/.rig/VERSION" ]] && return 0
  [[ -n "$state_file" && -f "$state_file" ]] && return 0
  return 1
}

maybe_enable_codex_runtime_project_target() {
  local target="$1" state_file="${2:-}"
  [[ "$DO_PROJECT" == true ]] || return 0
  # Upgrade and agent-plan/agent-upgrade must honor persisted target metadata
  # unless the operator explicitly asks to change it. Otherwise a Codex session
  # can turn a Claude-only project into "both" during a read-only release pilot
  # and fail smoke checks on Codex files the project never selected.
  [[ "$COLLISION_STRATEGY" != upgrade ]] || return 0
  [[ -z "$_FLAG_PROJECT_AGENT" && "$_INTERACTIVE_AGENT_CHOICE" != true ]] || return 0
  [[ -n "${CODEX_THREAD_ID:-}" ]] || return 0
  has_agent "$PROJECT_AGENT" codex && return 0
  [[ "$PROJECT_AGENT" == claude ]] || return 0
  project_has_existing_rig_install "$target" "$state_file" || return 0
  PROJECT_AGENT=both
}

# Add AGENT to a canonical agent selection (the normalized vocabulary that
# normalize_agent_target() produces). Never used to override an explicit
# selector -- only to keep an already-installed provider selected (#1090).
add_agent_to_selection() {
  local set="$1" agent="$2"
  has_agent "$set" "$agent" && { printf '%s' "$set"; return 0; }
  case "$set" in
    ""|none) printf '%s' "$agent" ;;
    both) printf 'all' ;;
    claude,codex) printf 'all' ;;
    *) printf '%s,%s' "$set" "$agent" ;;
  esac
}

# Succeed when this project already has an OpenCode project layer. The
# manifest's recorded provider is authoritative: once a manifest records
# provider provenance, only a recorded opencode provider proves the layer --
# a user-authored rig-shaped file must never re-add the provider. Generated
# artifacts on disk are a fallback for legacy manifests written before
# provenance was recorded, and only when `.opencode` and `.opencode/commands`
# are real directories (a symlink, at either level, is not evidence of a
# Rig-generated tree) (#1090, #1098).
project_has_opencode_layer() {
  local target="$1" manifest_json="${2:-}"
  python3 - "$manifest_json" "$target" <<'PYEOF'
import json, os, re, sys

manifest_path, target = sys.argv[1], sys.argv[2]
try:
    with open(manifest_path) as handle:
        entries = json.load(handle).get("entries")
except (OSError, ValueError, TypeError):
    entries = None

records_provider = False
legacy_opencode_entries = False
if isinstance(entries, dict):
    for rel, entry in entries.items():
        if not isinstance(entry, dict):
            continue
        provider = entry.get("provider")
        if not isinstance(provider, str) or not provider:
            # A manifest written before provider provenance can still name the
            # installed OpenCode tree; those legacy rows keep the on-disk
            # fallback meaningful for this provider.
            if isinstance(rel, str) and rel.startswith(".opencode/"):
                legacy_opencode_entries = True
            continue
        records_provider = True
        if provider == "all":
            tokens = {"claude", "codex", "opencode"}
        elif provider == "both":
            tokens = {"claude", "codex"}
        else:
            tokens = set(provider.split(","))
        if "opencode" in tokens:
            raise SystemExit(0)
# A manifest that records providers is authoritative even when it records only
# claude/codex: it says this project did not select opencode. The exception is
# a manifest whose OpenCode rows predate provenance -- those paths are still
# proven by the generated tree on disk.
if records_provider and not legacy_opencode_entries:
    raise SystemExit(1)

opencode_dir = os.path.join(target, ".opencode") if target else ""
commands = os.path.join(opencode_dir, "commands") if opencode_dir else ""
# A symlinked `.opencode` parent resolves `commands` to a real directory in a
# foreign tree; generated artifacts reached through it say nothing about what
# this project installed (#1098).
real_tree = bool(opencode_dir) and not os.path.islink(opencode_dir) and not os.path.islink(commands)
if real_tree and os.path.isdir(commands):
    try:
        names = os.listdir(commands)
    except OSError:
        names = []
    if any(re.fullmatch(r"rig-[a-z0-9]+(-[a-z0-9]+)*\.md", name) for name in names):
        raise SystemExit(0)
raise SystemExit(1)
PYEOF
}

# The `.rig-manifest.json` metadata path for the manifest that sits beside an
# `install-targets.json`. Repo tracking keeps both under `<target>/.rig/`;
# external and stealth tracking keep both under the external Rig directory.
# Either way the manifest is one directory down, in memory/.
manifest_json_for_state() {
  local state_file="${1:-}"
  [[ -n "$state_file" ]] || return 1
  printf '%s\n' "$(dirname "$state_file")/memory/.rig-manifest.json"
}

# Issue #1090: an OpenCode project layer that is already installed must keep
# being refreshed on upgrade. install-targets.json can lose a provider (or a
# pre-1.37 project can record only claude/codex) while the generated OpenCode
# tree remains on disk; without this, new Rig commands and skills silently
# never reach .opencode/commands or .opencode/skills. Mirror the Codex runtime
# auto-detect: only on upgrade, only when the operator gave no explicit
# selector, and only when the installed layer is proven (recorded manifest
# provider, or generated artifacts for a legacy manifest).
#
# An explicit --project-agent is honored for that run only. It rewrites the
# recorded selection, and a later flagless upgrade restores an installed
# OpenCode layer -- deliberately: a flagless upgrade must not leave the tree
# frozen, and the degraded summary line names both the skip and the restore.
maybe_enable_opencode_project_target() {
  local target="$1" manifest_json="${2:-}"
  [[ "$DO_PROJECT" == true ]] || return 0
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  [[ -z "$_FLAG_PROJECT_AGENT" && "$_INTERACTIVE_AGENT_CHOICE" != true ]] || return 0
  [[ "$PROJECT_AGENT" != none ]] || return 0
  has_agent "$PROJECT_AGENT" opencode && return 0
  project_has_opencode_layer "$target" "$manifest_json" || return 0
  PROJECT_AGENT="$(add_agent_to_selection "$PROJECT_AGENT" opencode)"
  _PROJECT_RECOVERED_OPENCODE=true
  return 0
}

read_agent_state() {
  local state_file="$1"
  [[ -f "$state_file" ]] || return 1
  python3 "$SCRIPT_DIR/installer/read-target-state.py" "$state_file"
}

legacy_owner_identity() {
  python3 - "$1" <<'PYEOF'
import os, sys
try:
    st = os.lstat(sys.argv[1])
except OSError:
    raise SystemExit(1)
print(f"{st.st_dev}:{st.st_ino}")
PYEOF
}

write_agent_state() {
  local state_file="$1" layer="$2" selection="$3" project_root="${4:-}" exclusive="${5:-false}" tmp selection_json
  # agent-plan: classification only, never write target-state metadata.
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  mkdir -p "$(dirname "$state_file")"
  tmp="$(mktemp "${state_file}.tmp.XXXXXX")"
  selection_json="$(agent_json "$selection")"
  python3 - "$tmp" "$layer" "$selection_json" "$INSTALLER_VERSION" "$project_root" <<'PYEOF'
import json, sys
path, layer, selection, version, project_root = sys.argv[1:]
data = {
    "schema": "https://the-rig.dev/schemas/install-targets/v1",
    "schema_version": 1,
    "layer": layer,
    "agents": json.loads(selection),
    "updated_by": {"installer_version": version},
}
if project_root:
    data["project_root"] = project_root
with open(path, "w") as f:
    json.dump(data, f, separators=(",", ":"))
    f.write("\n")
PYEOF
  if [[ "$exclusive" == true ]]; then
    # Atomic ownership claim: never replace a state file created after the
    # legacy-adoption validation, even if another installer raced this one.
    LEGACY_ADOPTION_OWNER_ID="$(legacy_owner_identity "$tmp")"
    LEGACY_ADOPTION_OWNER_SHA="$(sha256_file "$tmp")"
    if [[ "$COLLISION_STRATEGY" == upgrade && -n "$UPGRADE_TRANSACTION_BASE" ]]; then
      if ! journal_append claimed "${state_file#"$UPGRADE_TRANSACTION_BASE"/}" \
        "$LEGACY_ADOPTION_OWNER_ID"; then
        rm -f "$tmp"
        return 1
      fi
    fi
    if ! ln "$tmp" "$state_file"; then
      rm -f "$tmp"
      return 1
    fi
    LEGACY_ADOPTION_CREATED=true
    rm -f "$tmp" || true
  else
    mv "$tmp" "$state_file"
  fi
}

read_project_root() {
  local state_file="$1"
  python3 - "$state_file" <<'PYEOF'
import json, sys
try:
    with open(sys.argv[1]) as f:
        value = json.load(f).get("project_root", "")
except (OSError, ValueError, TypeError):
    value = ""
print(value if isinstance(value, str) else "")
PYEOF
}

_rewrite_project_root_file() {
  local path="$1" old_root="$2" new_root="$3" tmp
  [[ -f "$path" && -n "$old_root" && "$old_root" != "$new_root" ]] || return 0
  tmp="$(mktemp "${path}.tmp.XXXXXX")"
  if ! python3 - "$path" "$tmp" "$old_root" "$new_root" <<'PYEOF'
import json, sys
source, destination, old_root, new_root = sys.argv[1:]
with open(source) as f:
    data = json.load(f)
def rewrite(value):
    if isinstance(value, dict):
        return {key: rewrite(item) for key, item in value.items()}
    if isinstance(value, list):
        return [rewrite(item) for item in value]
    if isinstance(value, str):
        return value.replace(old_root, new_root)
    return value
with open(destination, "w") as f:
    json.dump(rewrite(data), f, indent=2)
    f.write("\n")
PYEOF
  then
    rm -f "$tmp"
    return 1
  fi
  mv "$tmp" "$path"
}

rewrite_project_root_references() {
  local path="$1" old_root="$2" new_root="$3"
  [[ -f "$path" && -n "$old_root" && "$old_root" != "$new_root" ]] || return 0
  # agent-plan: classification only, never rewrite moved-project paths.
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  _rewrite_project_root_file "$path" "$old_root" "$new_root"
}

run_capability_smoke() {
  local layer="$1" selection="$2" root="${3:-}" agents result status
  shift 3
  agents="$(agent_json "$selection" | tr -d '[]"' | tr -d ' ')"
  local -a root_args=()
  [[ -n "$root" ]] && root_args=(--root "$root")
  set +e
  result="$(python3 "$SCRIPT_DIR/installer/check-capabilities.py" "$CAPABILITY_MANIFEST" --layer "$layer" --agents "$agents" "${root_args[@]}" "$@")"; status=$?
  set -e
  printf '%s' "$result"
  return "$status"
}

# Global smoke for every selected provider against its own root (#828). A
# Codex-only selection used to run against the Claude root, which is how a
# zero-check result could still print "checks passed".
run_global_capability_smoke() {
  local selection="$1" agent root
  local -a docs=()
  for agent in claude codex; do
    has_agent "$selection" "$agent" || continue
    case "$agent" in
      claude) root="$CLAUDE_CONFIG_ROOT" ;;
      codex) root="$CODEX_GLOBAL_ROOT" ;;
      *) continue ;;
    esac
    if ! doc="$(run_capability_smoke global "$agent" "$root" --instruction-root "$CODEX_INSTRUCTION_ROOT")"; then
      # Keep the failing document: the caller prints it, and an empty
      # "Postflight smoke failed:" message is not actionable.
      printf '%s' "$doc"
      return 1
    fi
    docs[${#docs[@]}]="$doc"
  done
  if [[ "${#docs[@]}" -eq 0 ]]; then
    printf '{"ok":true,"results":[]}'
    return 0
  fi
  if [[ "${#docs[@]}" -eq 1 ]]; then
    printf '%s' "${docs[0]}"
    return 0
  fi
  python3 - "${docs[@]}" <<'PYEOF'
import json
import sys

out = {"ok": True, "results": []}
for raw in sys.argv[1:]:
    doc = json.loads(raw)
    out["results"].extend(doc.get("results") or [])
    out["ok"] = out["ok"] and bool(doc.get("ok", True))
print(json.dumps(out, separators=(",", ":")))
PYEOF
}

# Upgrade-only run accounting. Keep this separate from per-file output so an
# automated caller can determine whether a successful run still needs review.
UPGRADE_UPDATED_COUNT=0
UPGRADE_MERGED_COUNT=0
# Distinct from UPGRADE_MERGED_COUNT (settings.json's existing additive-dedup
# smart-merge). This counts files resolved by the general-purpose
# structure-aware/three-way convergence engine added in issue #444 lane
# 444-C -- see attempt_convergence_merge() below.
UPGRADE_CONVERGED_COUNT=0
UPGRADE_SKIPPED_CUSTOMIZED_COUNT=0
UPGRADE_SKIPPED_UNTRACKED_COUNT=0
UPGRADE_SKIPPED_CUSTOMIZED_FILES=()
UPGRADE_SKIPPED_CONFLICT_COUNT=0
UPGRADE_SKIPPED_CONFLICT_FILES=()
# Renamed artifacts preserved because the replacement is not installed by Rig
# (issue #920 review, R1). Never a hash mismatch on the old path -- that is a
# customization and is handled by carry-forward.
UPGRADE_SKIPPED_REPLACEMENT_COUNT=0
UPGRADE_SKIPPED_REPLACEMENT_FILES=()
# A write whose required backup could not be written (issue #855). Counted
# separately from a path-type conflict: the destination is fine, the backup
# location is not, so telling the user to "repair the conflicting path" would
# point them at deleting the very file that was correctly left alone.
UPGRADE_BACKUP_FAILED_COUNT=0
UPGRADE_BACKUP_FAILED_FILES=()
# Paths whose customized content agent-upgrade merged this run. Their manifest
# baseline is the incoming Rig template, never the merged result (#636).
UPGRADE_CONVERGED_FILES=()
# Issue #920: files where convergence applied every non-conflicting upstream
# hunk but at least one hunk collided and was resolved per
# $UPGRADE_CONFLICT_MODE. Applied (so they are not skips) yet still require
# review -- the caller never sees a silent "customized, skipped" for them.
UPGRADE_CONVERGED_PARTIAL_COUNT=0
UPGRADE_CONVERGED_PARTIAL_FILES=()
# Renamed artifacts whose preserved customization was merged into the new
# path this run (issue #920). Reported, never review-required by itself.
UPGRADE_CARRIED_FORWARD_COUNT=0
# Per-run directory holding one bounded JSON conflict report per artifact.
# Created lazily; stays empty when the run had nothing to report.
UPGRADE_CONFLICT_DIR=""
UPGRADE_CONFLICT_REPORTS=()   # "rel|report_path"
UPGRADE_CONFLICT_ENTRIES=()  # "rel|conflict_count|report_path"
# Absolute paths whose mode a convergence write deliberately preserved. The
# post-copy chmod pass must not re-enable a hook the user disabled with
# `chmod -x` (#920).
UPGRADE_PRESERVED_MODE_PATHS=()
UPGRADE_REMOVED_COUNT=0
UPGRADE_STALE_COUNT=0
# Subset of UPGRADE_STALE_COUNT that --repair-stale did not (and, for
# wrong-type/symlink categories, never will) resolve automatically. Drives
# UPGRADE_REVIEW_REQUIRED below without penalizing a run that just repaired
# every missing-entry finding it could.
UPGRADE_STALE_UNREPAIRED_COUNT=0
UPGRADE_STALE_FILES=()
# Per-provider global audit (issue #906). The selected provider's count rolls
# into UPGRADE_STALE_COUNT exactly as before; a manifest belonging to an
# unselected provider is reported separately as a preserved layer and never
# drives REPAIR_STALE or UPGRADE_REVIEW_REQUIRED.
UPGRADE_STALE_CLAUDE_COUNT=0
UPGRADE_STALE_CODEX_COUNT=0
UPGRADE_AUDITED_GLOBAL_CLAUDE=false
UPGRADE_AUDITED_GLOBAL_CODEX=false
UPGRADE_PRESERVED_STALE_FILES=()
UPGRADE_PRESERVED_STALE_COUNT=0
# Manifest entries whose base_revision claims an installer VERSION newer
# than the one currently running (issue #463) — see
# report_future_manifest_revisions()/validate_manifest_provenance() below.
# Always zero for an ordinary manifest; drives UPGRADE_REVIEW_REQUIRED the
# same way UPGRADE_STALE_UNREPAIRED_COUNT does.
UPGRADE_FUTURE_REVISION_COUNT=0
UPGRADE_FUTURE_REVISION_FILES=()
PROJECT_CLAUDE_PRESERVED_USER=false
# Issue #1090: set when the upgrade kept an already-installed OpenCode project
# layer selected after the recorded selection had dropped it, and when an
# explicit selector leaves an installed OpenCode layer unrefreshed.
_PROJECT_RECOVERED_OPENCODE=false
_PROJECT_PRESENT_UNSELECTED_OPENCODE=false
# Full per-artifact log, one entry per record_upgrade_result() call, encoded as
# "<rel>\x1e<result>\x1e<detail>\x1e<expected_sha256>" (US = 0x1E, never legal
# in a path or in the JSON-encoded detail payload). Consumed only by the
# agent-plan/agent-upgrade JSON emitter at the end of the script to build the
# "artifacts"/"conflicts" arrays; unrelated to (and additive with) the
# *_COUNT bookkeeping above, which existing human-oriented output already
# relies on unchanged. `detail` is an optional JSON-encoded array of specific
# conflicting keys/lines (see attempt_convergence_merge()); empty for every
# result code that predates issue #444 lane 444-C. `expected_sha256` is
# resolved at finalization after post-copy substitutions: real runs record a
# file:<dest> descriptor and hash the final on-disk bytes, while dry-run plans
# record a temp snapshot and project the same transforms onto it (#1107).
# Empty for rows that do not write.
UPGRADE_ARTIFACT_RECORDS=()
# Last dry-run snapshot of the would-be project settings content, so a later
# moved-project migrated row starts from the same merged bytes the real run
# rewrites (#1107).
_DRY_RUN_SETTINGS_SNAPSHOT=""

# Describe what a skipped customized Rig-owned file leaves outdated, so the
# classic upgrade summary states the impact instead of only listing a path.
# Echoes "<category>|<sentence>"; category is enforcement, parity or other.
skipped_customized_impact() {
  local rel="$1" name
  case "$rel" in
    .claude/hooks/pre-tool.sh|.claude/hooks/permission-request.sh|.codex/hooks/rig-adapter.sh|.codex/hooks.json|.husky/pre-commit|.husky/commit-msg|.git/hooks/pre-commit|.git/hooks/commit-msg|*rules/protected-paths.txt)
      printf 'enforcement|protected-path and commit policy still run your customized older copy'
      ;;
    .claude/commands/*.md)
      name="${rel##*/}"
      name="${name%.md}"
      if has_agent "${PROJECT_AGENT:-claude}" codex && \
         ! upgrade_skipped_path ".agents/skills/${name}/SKILL.md" ""; then
        printf 'parity|Claude /%s keeps your customized copy, but the Codex $%s skill was generated from current Rig source, so the two providers may now behave differently' "$name" "$name"
      else
        printf 'other|Claude /%s keeps your customized older copy' "$name"
      fi
      ;;
    *)
      printf 'other|keeps your customized older copy'
      ;;
  esac
}

# A converged Claude command keeps the user's merged copy while its generated
# Codex skill is rebuilt from current Rig source. Echoes the divergence
# sentence, or nothing when this path is not a command or Codex is not
# selected (#920).
merged_command_parity_impact() {
  local rel="$1" name
  case "$rel" in
    .claude/commands/*.md)
      name="${rel##*/}"
      name="${name%.md}"
      if has_agent "${PROJECT_AGENT:-claude}" codex && \
         ! upgrade_skipped_path ".agents/skills/${name}/SKILL.md" ""; then
        printf 'Claude /%s keeps your merged copy, but the Codex $%s skill was generated from current Rig source' "$name" "$name"
      fi
      ;;
  esac
}

record_upgrade_result() {
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  local result="$1" rel="${2:-}" detail="${3:-}" expected="${4:-}"
  UPGRADE_ARTIFACT_RECORDS[${#UPGRADE_ARTIFACT_RECORDS[@]}]="${rel}"$'\x1e'"${result}"$'\x1e'"${detail}"$'\x1e'"${expected}"
  case "$result" in
    updated) UPGRADE_UPDATED_COUNT=$((UPGRADE_UPDATED_COUNT + 1)) ;;
    merged) UPGRADE_MERGED_COUNT=$((UPGRADE_MERGED_COUNT + 1)) ;;
    converged)
      UPGRADE_CONVERGED_COUNT=$((UPGRADE_CONVERGED_COUNT + 1))
      UPGRADE_CONVERGED_FILES[${#UPGRADE_CONVERGED_FILES[@]}]="$rel"
      ;;
    converged-partial)
      UPGRADE_CONVERGED_PARTIAL_COUNT=$((UPGRADE_CONVERGED_PARTIAL_COUNT + 1))
      UPGRADE_CONVERGED_PARTIAL_FILES[${#UPGRADE_CONVERGED_PARTIAL_FILES[@]}]="$rel"
      ;;
    skipped-customized)
      UPGRADE_SKIPPED_CUSTOMIZED_COUNT=$((UPGRADE_SKIPPED_CUSTOMIZED_COUNT + 1))
      UPGRADE_SKIPPED_CUSTOMIZED_FILES[${#UPGRADE_SKIPPED_CUSTOMIZED_FILES[@]}]="$rel"
      ;;
    skipped-untracked)
      UPGRADE_SKIPPED_UNTRACKED_COUNT=$((UPGRADE_SKIPPED_UNTRACKED_COUNT + 1))
      ;;
    skipped-conflict)
      UPGRADE_SKIPPED_CONFLICT_COUNT=$((UPGRADE_SKIPPED_CONFLICT_COUNT + 1))
      UPGRADE_SKIPPED_CONFLICT_FILES[${#UPGRADE_SKIPPED_CONFLICT_FILES[@]}]="$rel"
      ;;
    skipped-replacement)
      UPGRADE_SKIPPED_REPLACEMENT_COUNT=$((UPGRADE_SKIPPED_REPLACEMENT_COUNT + 1))
      UPGRADE_SKIPPED_REPLACEMENT_FILES[${#UPGRADE_SKIPPED_REPLACEMENT_FILES[@]}]="$rel"
      ;;
    skipped-backup-failed)
      UPGRADE_BACKUP_FAILED_COUNT=$((UPGRADE_BACKUP_FAILED_COUNT + 1))
      UPGRADE_BACKUP_FAILED_FILES[${#UPGRADE_BACKUP_FAILED_FILES[@]}]="$rel"
      ;;
    removed) UPGRADE_REMOVED_COUNT=$((UPGRADE_REMOVED_COUNT + 1)) ;;
    carried-forward)
      # Issue #920: the old renamed path is preserved untouched, but its
      # customization now also lives at the new path, so it needs no manual
      # review of its own.
      UPGRADE_CARRIED_FORWARD_COUNT=$((UPGRADE_CARRIED_FORWARD_COUNT + 1))
      ;;
  esac
}

# Post-copy transforms applied to a dry-run snapshot of project
# .claude/settings.json: moved-project rewrite, optional SubagentStart
# injection, then the [REPO_ROOT] render. Mirrors the real project block.
_project_settings_postcopy_transform() {
  local file="$1"
  if [[ -n "${_PREVIOUS_PROJECT_ROOT:-}" && -n "${TARGET_ABS:-}" &&
        "$_PREVIOUS_PROJECT_ROOT" != "$TARGET_ABS" ]]; then
    _rewrite_project_root_file "$file" "$_PREVIOUS_PROJECT_ROOT" "$TARGET_ABS" || return 1
  fi
  if [[ "${INSTALL_SUBAGENTS:-false}" == true && -f "$file" ]]; then
    python3 - "$file" <<'PYEOF' 2>/dev/null || true
import json, sys
path = sys.argv[1]
try:
    with open(path) as handle:
        data = json.load(handle)
except Exception:
    raise SystemExit(0)
hooks = data.setdefault("hooks", {})
if "SubagentStart" not in hooks:
    hooks["SubagentStart"] = [{"hooks": [{"type": "command",
        "command": "bash [REPO_ROOT]/.claude/hooks/subagent-start.sh"}]}]
    with open(path, "w") as handle:
        json.dump(data, handle, indent=2)
        handle.write("\n")
PYEOF
  fi
  render_repo_root_settings "$file" "$file" "${TARGET_ABS:-$TARGET}" 2>/dev/null || true
  return 0
}

# Post-copy project template transforms for a dry-run snapshot: [Project Name]
# on CLAUDE.md, then [BASE_BRANCH]/[UPSTREAM_REPO] for the paths the real
# substitution block renders.
_project_template_postcopy_transform() {
  local file="$1" rel="$2" modes base_esc upstream_esc
  [[ -f "$file" ]] || return 0
  if [[ "$rel" == "CLAUDE.md" && "${PROJECT_CLAUDE_PRESERVED_USER:-false}" != true ]]; then
    python3 - "$file" "${PROJECT_NAME:-}" <<'PYEOF' 2>/dev/null || true
import pathlib, sys
path = pathlib.Path(sys.argv[1])
path.write_text(path.read_text(encoding="utf-8").replace("[Project Name]", sys.argv[2]), encoding="utf-8")
PYEOF
  fi
  modes="$(project_template_placeholders "$rel")"
  if [[ -n "$modes" ]] && project_artifact_shipped "$rel"; then
    base_esc="$(sed_escape_replacement "${BASE_BRANCH:-}")"
    upstream_esc="$(sed_escape_replacement "${UPSTREAM_REPO:-}")"
    case " $modes " in
      *" base "*) sed_inplace "s/\\[BASE_BRANCH\\]/${base_esc}/g" "$file" ;;
    esac
    case " $modes " in
      *" upstream "*) [[ -n "${UPSTREAM_REPO:-}" ]] && sed_inplace "s/\\[UPSTREAM_REPO\\]/${upstream_esc}/g" "$file" ;;
    esac
  fi
  if [[ "$rel" == "CLAUDE.md" && "${PROJECT_CLAUDE_PRESERVED_USER:-false}" != true ]]; then
    # Real post-copy tracking block: external/stealth rewrites .rig/ imports
    # to the external Rig directory before the auto-approve sed below.
    if [[ "${RIG_TRACKING:-}" == external || "${RIG_TRACKING:-}" == stealth ]]; then
      python3 - "$file" "${EXTERNAL_RIG_DIR:-}" <<'PYEOF' 2>/dev/null || true
import pathlib, sys
target, rig_dir = sys.argv[1:]
path = pathlib.Path(target)
content = path.read_text(encoding="utf-8")
content = content.replace("@.rig/", "@" + rig_dir + "/")
content = content.replace("`.rig/memory/", "`" + rig_dir + "/memory/")
content = content.replace("`.rig/tasks/", "`" + rig_dir + "/tasks/")
path.write_text(content, encoding="utf-8")
PYEOF
    fi
    # --auto-approve-md only rewrites a fresh project CLAUDE.md (one whose
    # destination did not pre-exist), after every substitution above.
    if [[ "${INSTALL_AUTO_APPROVE_MD:-false}" == true && "${_CLAUDE_MD_PREEXISTED:-true}" != true ]]; then
      sed_inplace 's/^auto-approve-md: off\([[:space:]]*#.*\)\{0,1\}$/auto-approve-md: on\1/' "$file"
    fi
  fi
  return 0
}

_expected_projected_hash() {
  local scope="$1" file="$2" rel="$3"
  if [[ ! -f "$file" ]]; then
    printf '\n'
    return 0
  fi
  if [[ "$scope" == "project" ]]; then
    if [[ "$rel" == ".claude/settings.json" ]]; then
      _project_settings_postcopy_transform "$file" || true
    else
      _project_template_postcopy_transform "$file" "$rel"
    fi
  fi
  sha256_file "$file"
}

# Resolve every deferred expected_sha256 descriptor after all writes and
# post-copy substitutions have finished. Real runs hash the final on-disk
# file; dry runs hash the transformed snapshot and remove it.
finalize_expected_hashes() {
  local index=0 record rel rest result detail desc hash scope path
  local -a resolved=()
  while [[ "$index" -lt "${#UPGRADE_ARTIFACT_RECORDS[@]}" ]]; do
    record="${UPGRADE_ARTIFACT_RECORDS[$index]}"
    index=$((index + 1))
    rel="${record%%$'\x1e'*}"
    rest="${record#*$'\x1e'}"
    result="${rest%%$'\x1e'*}"
    rest="${rest#*$'\x1e'}"
    detail="${rest%%$'\x1e'*}"
    case "$rest" in
      *$'\x1e'*) desc="${rest#*$'\x1e'}" ;;
      *) desc="" ;;
    esac
    hash=""
    case "$desc" in
      file:*)
        path="${desc#file:}"
        hash="$(sha256_file "$path")"
        ;;
      project:*|global:*)
        scope="${desc%%:*}"
        path="${desc#*:}"
        hash="$(_expected_projected_hash "$scope" "$path" "$rel")"
        rm -f "$path"
        ;;
      "")
        hash=""
        ;;
      *)
        # Direct hash fallback (no current writer passes one).
        hash="$desc"
        ;;
    esac
    resolved[${#resolved[@]}]="${rel}"$'\x1e'"${result}"$'\x1e'"${detail}"$'\x1e'"${hash}"
  done
  UPGRADE_ARTIFACT_RECORDS=()
  index=0
  while [[ "$index" -lt "${#resolved[@]}" ]]; do
    UPGRADE_ARTIFACT_RECORDS[${#UPGRADE_ARTIFACT_RECORDS[@]}]="${resolved[$index]}"
    index=$((index + 1))
  done
}

# Drop every earlier record for REL and roll back the counters it contributed.
# A rename carry-forward writes the new path AFTER the copy loop already
# classified it, and the agent contract allows exactly one classification per
# path: the later, more specific outcome wins (#920 review). Without this the
# artifact list carries both "unmodified-since-install" and "converged-partial"
# rows for one file and the summary counts both.
drop_upgrade_result() {
  local rel="$1" index=0 record result
  local -a survivors=()
  local -a kept_converged=()
  local -a kept_partial=()
  local -a kept_skipped=()
  local -a kept_conflict=()
  local -a kept_backup=()
  while [[ "$index" -lt "${#UPGRADE_ARTIFACT_RECORDS[@]}" ]]; do
    record="${UPGRADE_ARTIFACT_RECORDS[$index]}"
    index=$((index + 1))
    if [[ "${record%%$'\x1e'*}" != "$rel" ]]; then
      survivors[${#survivors[@]}]="$record"
      continue
    fi
    result="${record#*$'\x1e'}"
    result="${result%%$'\x1e'*}"
    case "$result" in
      updated) UPGRADE_UPDATED_COUNT=$((UPGRADE_UPDATED_COUNT - 1)) ;;
      merged) UPGRADE_MERGED_COUNT=$((UPGRADE_MERGED_COUNT - 1)) ;;
      converged) UPGRADE_CONVERGED_COUNT=$((UPGRADE_CONVERGED_COUNT - 1)) ;;
      converged-partial)
        UPGRADE_CONVERGED_PARTIAL_COUNT=$((UPGRADE_CONVERGED_PARTIAL_COUNT - 1)) ;;
      skipped-customized)
        UPGRADE_SKIPPED_CUSTOMIZED_COUNT=$((UPGRADE_SKIPPED_CUSTOMIZED_COUNT - 1)) ;;
      skipped-untracked)
        UPGRADE_SKIPPED_UNTRACKED_COUNT=$((UPGRADE_SKIPPED_UNTRACKED_COUNT - 1)) ;;
      skipped-conflict)
        UPGRADE_SKIPPED_CONFLICT_COUNT=$((UPGRADE_SKIPPED_CONFLICT_COUNT - 1)) ;;
      skipped-backup-failed)
        UPGRADE_BACKUP_FAILED_COUNT=$((UPGRADE_BACKUP_FAILED_COUNT - 1)) ;;
      removed) UPGRADE_REMOVED_COUNT=$((UPGRADE_REMOVED_COUNT - 1)) ;;
    esac
  done
  UPGRADE_ARTIFACT_RECORDS=()
  index=0
  while [[ "$index" -lt "${#survivors[@]}" ]]; do
    UPGRADE_ARTIFACT_RECORDS[${#UPGRADE_ARTIFACT_RECORDS[@]}]="${survivors[$index]}"
    index=$((index + 1))
  done
  # Rebuild the per-outcome name lists without REL.
  index=0
  while [[ "$index" -lt "${#UPGRADE_CONVERGED_FILES[@]}" ]]; do
    [[ "${UPGRADE_CONVERGED_FILES[$index]}" == "$rel" ]] || \
      kept_converged[${#kept_converged[@]}]="${UPGRADE_CONVERGED_FILES[$index]}"
    index=$((index + 1))
  done
  index=0
  while [[ "$index" -lt "${#UPGRADE_CONVERGED_PARTIAL_FILES[@]}" ]]; do
    [[ "${UPGRADE_CONVERGED_PARTIAL_FILES[$index]}" == "$rel" ]] || \
      kept_partial[${#kept_partial[@]}]="${UPGRADE_CONVERGED_PARTIAL_FILES[$index]}"
    index=$((index + 1))
  done
  index=0
  while [[ "$index" -lt "${#UPGRADE_SKIPPED_CUSTOMIZED_FILES[@]}" ]]; do
    [[ "${UPGRADE_SKIPPED_CUSTOMIZED_FILES[$index]}" == "$rel" ]] || \
      kept_skipped[${#kept_skipped[@]}]="${UPGRADE_SKIPPED_CUSTOMIZED_FILES[$index]}"
    index=$((index + 1))
  done
  index=0
  while [[ "$index" -lt "${#UPGRADE_SKIPPED_CONFLICT_FILES[@]}" ]]; do
    [[ "${UPGRADE_SKIPPED_CONFLICT_FILES[$index]}" == "$rel" ]] || \
      kept_conflict[${#kept_conflict[@]}]="${UPGRADE_SKIPPED_CONFLICT_FILES[$index]}"
    index=$((index + 1))
  done
  index=0
  while [[ "$index" -lt "${#UPGRADE_BACKUP_FAILED_FILES[@]}" ]]; do
    [[ "${UPGRADE_BACKUP_FAILED_FILES[$index]}" == "$rel" ]] || \
      kept_backup[${#kept_backup[@]}]="${UPGRADE_BACKUP_FAILED_FILES[$index]}"
    index=$((index + 1))
  done
  UPGRADE_CONVERGED_FILES=()
  UPGRADE_CONVERGED_PARTIAL_FILES=()
  UPGRADE_SKIPPED_CUSTOMIZED_FILES=()
  UPGRADE_SKIPPED_CONFLICT_FILES=()
  UPGRADE_BACKUP_FAILED_FILES=()
  index=0
  while [[ "$index" -lt "${#kept_converged[@]}" ]]; do
    UPGRADE_CONVERGED_FILES[${#UPGRADE_CONVERGED_FILES[@]}]="${kept_converged[$index]}"
    index=$((index + 1))
  done
  index=0
  while [[ "$index" -lt "${#kept_partial[@]}" ]]; do
    UPGRADE_CONVERGED_PARTIAL_FILES[${#UPGRADE_CONVERGED_PARTIAL_FILES[@]}]="${kept_partial[$index]}"
    index=$((index + 1))
  done
  index=0
  while [[ "$index" -lt "${#kept_skipped[@]}" ]]; do
    UPGRADE_SKIPPED_CUSTOMIZED_FILES[${#UPGRADE_SKIPPED_CUSTOMIZED_FILES[@]}]="${kept_skipped[$index]}"
    index=$((index + 1))
  done
  index=0
  while [[ "$index" -lt "${#kept_conflict[@]}" ]]; do
    UPGRADE_SKIPPED_CONFLICT_FILES[${#UPGRADE_SKIPPED_CONFLICT_FILES[@]}]="${kept_conflict[$index]}"
    index=$((index + 1))
  done
  index=0
  while [[ "$index" -lt "${#kept_backup[@]}" ]]; do
    UPGRADE_BACKUP_FAILED_FILES[${#UPGRADE_BACKUP_FAILED_FILES[@]}]="${kept_backup[$index]}"
    index=$((index + 1))
  done
  return 0
}

# Classify an upgrade destination without following its leaf or parent
# symlinks. The result is deliberately a small public vocabulary used by the
# upgrade summary and tests; no path content is emitted.
upgrade_destination_state() {
  python3 - "$1" "$2" <<'PYEOF'
import os
import sys

base, destination = (os.path.abspath(value) for value in sys.argv[1:])

try:
    if os.path.commonpath((base, destination)) != base:
        print("outside-root")
        raise SystemExit(0)
except ValueError:
    print("outside-root")
    raise SystemExit(0)

if os.path.islink(base):
    print("symlinked-root")
    raise SystemExit(0)

relative = os.path.relpath(destination, base)
parts = relative.split(os.sep)
current = base
for component in parts[:-1]:
    if component in ("", "."):
        continue
    current = os.path.join(current, component)
    if os.path.islink(current):
        print("symlinked-parent")
        raise SystemExit(0)
    if os.path.lexists(current) and not os.path.isdir(current):
        print("parent-wrong-type")
        raise SystemExit(0)

if not os.path.lexists(destination):
    print("missing")
elif os.path.islink(destination):
    print("symlink")
elif os.path.isfile(destination):
    print("regular-file")
elif os.path.isdir(destination):
    print("directory")
else:
    print("wrong-type")
PYEOF
}

record_upgrade_destination_conflict() {
  local rel="$1" state="$2"
  if [[ "$state" == "symlink" && ( "$rel" == .claude/* || "$rel" == .codex/* || "$rel" == .agents/skills/* ) ]]; then
    warn "Customized symlink detected: ${rel:-unknown}"
  else
    warn "Preserved conflicting upgrade destination: ${rel:-unknown} (${state})"
  fi
  record_upgrade_result skipped-conflict "$rel"
}

upgrade_set_executable_bits() {
  local directory="$1" pattern="$2" rel="$3" path
  if [[ -L "$directory" ]]; then
    record_upgrade_destination_conflict "$rel" symlinked-parent
    return 0
  fi
  # agent-plan: classification only, never change file modes.
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  while IFS= read -r -d '' path; do
    # A skipped customized file keeps the mode the user left, too.
    upgrade_skipped_path "${rel}$(basename "$path")" "$path" && continue
    # A converged file's mode was preserved on purpose (#920).
    mode_preserved_this_run "$path" && continue
    chmod +x "$path"
    refresh_executable_manifest_entry "$path" "${rel}$(basename "$path")"
  done < <(find -P "$directory" -maxdepth 1 -type f -name "$pattern" -print0)
}

# Succeed when this run left REL (at PATH) untouched as customized or
# conflicting. Post-copy passes must not refresh such a path's manifest hash:
# recording the user's content as the Rig baseline would make the next upgrade
# treat the customization as unmodified Rig content and replace it. A file this
# run wrote is never "skipped", even if a later manifest conflict recorded it.
upgrade_skipped_path() {
  local rel="$1" path="$2" skipped
  was_written_this_run "$path" && return 1
  for skipped in ${UPGRADE_SKIPPED_CUSTOMIZED_FILES[@]+"${UPGRADE_SKIPPED_CUSTOMIZED_FILES[@]}"} \
                 ${UPGRADE_SKIPPED_CONFLICT_FILES[@]+"${UPGRADE_SKIPPED_CONFLICT_FILES[@]}"}; do
    [[ "$skipped" == "$rel" ]] && return 0
  done
  return 1
}

# Succeed when agent-upgrade converged REL this run. Post-copy passes may still
# substitute or chmod such a file, but must keep its manifest baseline on the
# incoming template: recording the merged customization as the baseline would
# make the next upgrade treat it as unmodified Rig content and replace it.
upgrade_converged_path() {
  local rel="$1" converged
  for converged in \
      ${UPGRADE_CONVERGED_FILES[@]+"${UPGRADE_CONVERGED_FILES[@]}"} \
      ${UPGRADE_CONVERGED_PARTIAL_FILES[@]+"${UPGRADE_CONVERGED_PARTIAL_FILES[@]}"}; do
    [[ "$converged" == "$rel" ]] && return 0
  done
  return 1
}

refresh_executable_manifest_entry() {
  local path="$1" rel="$2"
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  [[ -f "$path" && ! -L "$path" ]] || return 0
  [[ -n "$(read_manifest_hash "$rel")" ]] || return 0
  upgrade_skipped_path "$rel" "$path" && return 0
  if upgrade_converged_path "$rel"; then
    # Chmod changed the on-disk mode, so refresh JSON mode metadata while
    # preserving the incoming template hash as the customization baseline.
    write_manifest_entry "$(read_manifest_hash "$rel")" "$rel" "$MANIFEST_FILE" "$path"
  else
    write_manifest_entry "$(sha256_file "$path")" "$rel" "$MANIFEST_FILE" "$path"
  fi
  # The chmod +x above happens AFTER _upgrade_write() recorded this file's
  # after-state, so the report's recorded mode is the pre-chmod one and
  # rollback refuses the file as "mode changed since the upgrade". This is the
  # fifth site of that class; the manifest half (#498) was here already and the
  # report half (#562) was not. Key it on the same (base, rel) copy_file used.
  local _x_base="$TARGET"
  if [[ ( "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ) &&
        -n "${EXTERNAL_RIG_DIR:-}" && "$path" == "$EXTERNAL_RIG_DIR"/* ]]; then
    _x_base="$EXTERNAL_RIG_DIR"
  fi
  if [[ -n "${_x_base:-}" && "$path" == "$_x_base"/* ]]; then
    record_report_artifact "refresh" "$_x_base" "${path#"$_x_base"/}" \
      "" "" "" "$(sha256_file "$path")" "$(manifest_artifact_mode "$path")" "file" ""
  fi
}

# Shared no-follow safety check for any direct-writer mutation: only a
# missing destination or an existing regular file is writable; anything
# else (symlink, directory, other) is refused rather than silently
# destroyed. Strategy-agnostic on purpose -- see upgrade_prepare_mutation()
# below for the upgrade-only wrapper most callers actually want, and
# _stealth_install_git_hook() for the one caller that needs this check
# unconditionally, regardless of COLLISION_STRATEGY (retro-audit finding,
# found by /rig-surface-review's first real end-to-end run on
# chore/1.24.0-retro-audit itself: upgrade_prepare_mutation()'s own
# upgrade-only guard, below, silently no-ops under every strategy except
# "upgrade" -- including "merge", the default for every fresh install --
# so the #451 symlink-refusal fix it was meant to deliver never actually
# applied to a merge-strategy re-run with an existing customized/symlinked
# hook. Proven via direct repro: a merge-strategy install onto a project
# with .git/hooks/pre-commit symlinked outside the project silently
# overwrote the symlink's target in place, printing "A backup will be
# saved..." while creating zero backup.)
# Run-scoped record of destinations this run has already written content to,
# via ANY code path (copy_file()'s create branch, _upgrade_write(),
# copy_codex_owned_initial(), etc.) -- not just this function's own callers.
# Strategy-agnostic and independent of UPGRADE_JOURNAL/record_created(),
# which are gated on COLLISION_STRATEGY==upgrade and no-op for every other
# strategy. guard_destination_before_write()'s regular-file classification
# cannot otherwise distinguish "this destination existed before this run
# started" from "this destination was written moments ago by an earlier step
# in this same run" -- both look identical: an existing regular file. A
# later guard call reaching a same-run creation must never take a second,
# spurious backup of it (there is no meaningful prior state to preserve);
# only a destination NOT in this list is genuinely pre-existing. Plain
# indexed array, not an associative one -- this script must run under
# bash 3.2 (macOS's stock, pre-GPLv3 bash), which has no `declare -A`.
# Issue #493 (found via #482's settings.json call-site migration: routing
# the SubagentStart-injection and [REPO_ROOT]-substitution steps through
# guard_destination_before_write() took a second, spurious backup of the
# same-run smart-merged settings.json, clobbering the smart-merge's own
# correct backup and breaking issue #470's regression test).
_RUN_WRITTEN_DESTINATIONS=()

mark_written_this_run() {
  local destination="$1"
  _RUN_WRITTEN_DESTINATIONS[${#_RUN_WRITTEN_DESTINATIONS[@]}]="$destination"
}

was_written_this_run() {
  local destination="$1" seen
  for seen in "${_RUN_WRITTEN_DESTINATIONS[@]:-}"; do
    [[ "$seen" == "$destination" ]] && return 0
  done
  return 1
}

guard_destination_before_write() {
  local base="$1" destination="$2" rel="$3" state
  state="$(upgrade_destination_state "$base" "$destination")"
  case "$state" in
    missing)
      # Journal a first-ever creation the same way copy_file()/
      # _copy_global_file_upgrade()'s own missing-destination branches
      # already do, so an interrupted run rolls back to "absent" rather
      # than leaving a half-written file with no recovery record.
      if ! ensure_upgrade_transaction "$base"; then
        note_backup_failure "$destination" "${BACKUP_DIR:-$base/.rig-backup}" "upgrade transaction could not be opened"
        return 1
      fi
      record_created "$base" "$destination"
      mark_written_this_run "$destination"
      return 0
      ;;
    regular-file)
      if was_written_this_run "$destination"; then
        return 0
      fi
      # A backup that cannot be written stops this write (#855): performing it
      # would destroy the only copy with no rollback path. backup_file() has
      # already named the destination and the reason, and bumped the run-level
      # failure count that drives the non-zero exit.
      if ! backup_file "$destination" "$base"; then
        record_upgrade_result skipped-backup-failed "$rel"
        return 1
      fi
      mark_written_this_run "$destination"
      return 0
      ;;
    *)
      record_upgrade_destination_conflict "$rel" "$state"
      return 1
      ;;
  esac
}

# Guard upgrade-only mutations that happen after the manifest-aware copy path.
# These operations must have the same no-follow semantics as copy_file(): only
# a missing destination or an existing regular file is writable. A conflict is
# reported once and preserved for explicit operator repair.
#
# Covers the "direct writer" mutation family that mutate a destination in
# place rather than copying a template file into it via copy_file(). Unlike
# copy_file()'s own upgrade path, these callers never called backup_file()
# themselves, so an interrupted run between two of these direct writes
# previously had nothing to roll back to (issue #444, lane 444-F). An
# existing regular-file destination is now journaled and backed up here,
# once, before the caller is allowed to mutate it — same transaction/journal
# machinery copy_file() already uses, so recover_upgrade_transaction()
# restores it identically.
#
# Upgrade-only by design: correct ONLY for callers whose write is itself
# semantically upgrade-only (comparing against a prior install's manifest
# baseline, or gated behind an enclosing `COLLISION_STRATEGY == upgrade`
# check the caller already has) -- for those, no-oping under every other
# strategy is the intended behavior. Settings merges, .rigpath, .rig/VERSION,
# target-state metadata, .codex/config.toml, and placeholder substitutions
# were originally routed through this wrapper on the mistaken assumption
# that they were all upgrade-only too, even though most of them write on
# every strategy (merge is the default for every fresh install) -- the
# wrapper silently skipped their symlink-refusal/backup protection outside
# an explicit --strategy upgrade run. Issue #482's audit swept every then-
# existing call site and migrated everything reached under a non-upgrade
# strategy to guard_destination_before_write() directly, matching the
# .git/hooks/*, notification-helper, global settings.json, and Codex-config
# precedent (issues #451/#470/#471, #477). Do NOT add a new caller here
# unless its write is provably upgrade-only by one of the two tests above --
# call guard_destination_before_write() directly instead, as every other
# direct-writer mutation in this file now does.
upgrade_prepare_mutation() {
  local base="$1" destination="$2" rel="$3"
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  guard_destination_before_write "$base" "$destination" "$rel"
}

# Strategy-agnostic on purpose, matching guard_destination_before_write() --
# its one call site (global .claude root creation) is reached under every
# strategy, not just upgrade (merge is the default for every fresh global
# install). Previously gated on COLLISION_STRATEGY==upgrade like
# upgrade_prepare_mutation() was before issue #482's audit, so a symlinked
# ~/.claude was silently followed under merge/skip/overwrite/interactive with
# no refusal or backup -- confirmed live: template files (CLAUDE.md, skills/,
# manifest) written straight through the symlink into the attacker-controlled
# target. Issue #489; out of #482's scope, which covered
# upgrade_prepare_mutation() call sites specifically.
upgrade_prepare_directory() {
  local base="$1" destination="$2" rel="$3" state
  state="$(upgrade_destination_state "$base" "$destination")"
  case "$state" in
    missing|directory) return 0 ;;
    *)
      record_upgrade_destination_conflict "$rel" "$state"
      return 1
      ;;
  esac
}

upgrade_manifest_base() {
  local manifest_file="$1"
  case "$manifest_file" in
    "$GLOBAL_MANIFEST_FILE") printf '%s\n' "$CLAUDE_CONFIG_ROOT" ;;
    "$CODEX_GLOBAL_MANIFEST_FILE") printf '%s\n' "$CODEX_GLOBAL_BASE" ;;
    *) dirname "$(dirname "$manifest_file")" ;;
  esac
}

# Manifest bookkeeping is part of the layer's crash state, even when an
# artifact itself was already current and only its metadata row is refreshed.
# Existing paths are backed up once; a missing pair member is recorded as a
# creation before its first write. Call only immediately before a real writer.
journal_manifest_mutation() {
  local manifest_file="$1" base destination rel
  shift
  [[ "$COLLISION_STRATEGY" == upgrade && "$AGENT_DRY_RUN" != true ]] || return 0
  base="$(upgrade_manifest_base "$manifest_file")"
  for destination in "$@"; do
    rel="${destination#"$base"/}"
    guard_destination_before_write "$base" "$destination" "$rel" || return 1
  done
}

# Strategy-agnostic on purpose, matching guard_destination_before_write() --
# called from write_manifest_entry() on nearly every write this script
# performs, under every strategy (merge is the default for every fresh
# install), not just upgrade. Previously gated on COLLISION_STRATEGY==upgrade
# like upgrade_prepare_mutation() was before issue #482's audit, so manifest-
# file symlink protection was effectively dead outside --strategy upgrade.
# Confirmed live: a symlinked .rig-manifest under --strategy merge was
# silently replaced with no refusal or warning (write_manifest_entry()'s
# rename-based write drops the symlink itself rather than following it, but
# still destroys it with zero protection). Issue #490; out of #482's scope,
# which covered upgrade_prepare_mutation() call sites specifically.
upgrade_manifest_mutation_allowed() {
  local manifest_file="$1" rel="$2" base state destination destination_rel
  base="$(upgrade_manifest_base "$manifest_file")"
  for destination in "$manifest_file" "${manifest_file}.json"; do
    state="$(upgrade_destination_state "$base" "$destination")"
    case "$state" in
      missing|regular-file) ;;
      *)
        # Every call site passes its OWN triggering file's $rel (e.g.
        # ".husky/pre-commit"), not the manifest's -- but the actual
        # conflict is always the shared manifest destination itself, not
        # whichever file happened to trigger this particular write. Using
        # record_upgrade_destination_conflict() here (as every other call
        # site in this file correctly does) would misattribute the warning
        # to $rel and repeat it once per file processed this run. Warn
        # about the real destination instead, once per run per distinct
        # manifest file -- _WARNED_MANIFEST_CONFLICTS is a plain delimited-
        # string set (bash 3.2 has no associative arrays). Still record
        # per-file bookkeeping under the caller's own $rel, unchanged --
        # that's genuinely about which files' manifest entries were
        # skipped, not about the conflict's location. Issue #503.
        #
        # destination_rel is computed per-iteration, inside the loop, NOT
        # once from $manifest_file before it -- the loop checks two
        # distinct destinations ($manifest_file and its .json sidecar),
        # and either one alone can be the actual conflict while the other
        # is genuinely missing/fine. Computing it once outside the loop
        # would misattribute a .json-sidecar-only conflict to the base
        # manifest path instead -- confirmed live during review.
        case "${_WARNED_MANIFEST_CONFLICTS:-}" in
          *"|${manifest_file}|"*) ;;
          *)
            destination_rel="${destination#"$base"/}"
            warn "Preserved conflicting upgrade destination: ${destination_rel} (${state}) — manifest bookkeeping skipped for every file this run until this is resolved"
            _WARNED_MANIFEST_CONFLICTS="${_WARNED_MANIFEST_CONFLICTS:-}|${manifest_file}|"
            ;;
        esac
        record_upgrade_result skipped-conflict "$rel"
        return 1
        ;;
    esac
  done
  return 0
}

# ── Portable in-place sed ─────────────────────────────────────────────────────
# GNU sed uses -i ""; macOS BSD sed uses -i ''
sed_inplace() {
  local pattern="$1"
  local file="$2"
  if sed --version 2>/dev/null | grep -q GNU; then
    sed -i "$pattern" "$file"
  else
    sed -i '' "$pattern" "$file"
  fi
}

# Escape a single-line literal for the replacement side of a sed `s/…/…/`
# expression that uses `/` as its delimiter: `\`, `/` and `&` are special
# there. Done with sed rather than ${var//…/…} because bash 5.2's
# patsub_replacement changes how `&` behaves in parameter substitution.
sed_escape_replacement() {
  printf '%s' "$1" | sed 's/[\/&\\]/\\&/g'
}

# ── Base-branch helpers (issue #659) ─────────────────────────────────────────
# Succeeds when "$1" is a branch name the installer can substitute safely.
# Git ref validity alone is not enough: Git accepts `$`, `(`, `;`, quotes and
# similar characters, and the substituted value lands inside shell snippets
# that agents run verbatim, so the accepted alphabet is also restricted.
is_supported_base_branch() {
  local name="$1"
  [[ -n "$name" ]] || return 1
  [[ "$name" =~ ^[A-Za-z0-9._/-]+$ ]] || return 1
  [[ "$name" != -* && "$name" != HEAD ]] || return 1
  if command -v git >/dev/null 2>&1; then
    git check-ref-format "refs/heads/$name" >/dev/null 2>&1
    return
  fi
  [[ "$name" != /* && "$name" != */ && "$name" != *//* && "$name" != *..* &&
     "$name" != .* && "$name" != */.* && "$name" != *.lock && "$name" != *. ]]
}

# Prints the base branch configured in a project CLAUDE.md, or nothing when
# none is configured. Mirrors `rig doctor`: a `base-branch:` line at the start
# of a line, value up to whitespace or `#`, with one pair of surrounding
# matching quotes removed (`"develop"` upgraded fine before #659 because the
# old sanitizer stripped the quotes). The unsubstituted template
# placeholder counts as unconfigured. More than one such line is ambiguous;
# the function prints the conflicting lines on stderr and returns 2.
read_configured_base_branch() {
  local claude_md="$1" values count
  [[ -f "$claude_md" ]] || return 0
  # Count declarations, not only parsed nonempty values. A blank second line
  # still makes the project configuration ambiguous.
  count="$(grep -c '^base-branch:' "$claude_md" 2>/dev/null || true)"
  if [[ "$count" -gt 1 ]]; then
    grep -n '^base-branch:' "$claude_md" >&2 || true
    return 2
  fi
  values="$(sed -n 's/^base-branch:[[:space:]]*\([^[:space:]#][^[:space:]#]*\).*/\1/p' "$claude_md" 2>/dev/null |
    sed -e 's/^"\(..*\)"$/\1/' -e "s/^'\(..*\)'\$/\1/" || true)"
  [[ -n "$values" ]] || return 0
  [[ "$values" == "[BASE_BRANCH]" ]] && return 0
  printf '%s' "$values"
}

# Exits with a clear error unless "$1" is a supported base branch name.
require_supported_base_branch() {
  is_supported_base_branch "$1" && return 0
  error "Unsupported base branch name: '$1'"
  error "Use a valid Git branch name made of letters, digits, '.', '_', '-' and '/'."
  exit 1
}

# Prints the base branch configured in CLAUDE.md "$1", exiting with a clear
# error when that file sets base-branch: more than once or to an unsupported
# name. Prints nothing when none is configured.
require_configured_base_branch() {
  local claude_md="$1" configured status=0
  configured="$(read_configured_base_branch "$claude_md")" || status=$?
  if [[ "$status" -ne 0 ]]; then
    error "$claude_md sets base-branch: more than once (lines above)."
    error "Keep exactly one base-branch: line (fenced examples count too), or pass --base-branch <name>."
    exit 1
  fi
  [[ -z "$configured" ]] || require_supported_base_branch "$configured"
  printf '%s' "$configured"
}

# Prints the base remote configured by `git-remote:` in CLAUDE.md "$1", or
# `origin` when the setting or the file is absent (#703). Delegates to the
# shipped resolver (`bin/rig base-remote`) so the installer's base detection
# and every installed workflow read the value the same way.
read_configured_git_remote() {
  local claude_md="$1" resolver="$SCRIPT_DIR/templates/project/bin/rig" value status=0
  if [[ -f "$resolver" ]]; then
    value="$(bash "$resolver" base-remote "$claude_md")" || status=$?
    if [[ "$status" -ne 0 ]]; then
      error "$claude_md has an invalid or duplicate git-remote: setting (resolver exit $status)."
      error "Keep exactly one git-remote: line naming a git remote, or remove it to use origin."
      exit 1
    fi
    printf '%s' "$value"
    return 0
  fi
  printf 'origin'
}

# ─────────────────────────────────────────────────────────────────────────────
if [[ "$JSON_OUTPUT" != true ]]; then
  blank
  bold "╔══════════════════════════════════════╗"
  bold "║         The Rig — Installer          ║"
  bold "╚══════════════════════════════════════╝"
  blank
fi

# ── INSTALL INTENT ────────────────────────────────────────────────────────────
# Ask what the user is trying to do, then derive strategy and layer flags from
# that intent. Users shouldn't need to know what "merge" vs "upgrade" means.
#
# Internal COLLISION_STRATEGY values (not user-visible in the main flow):
#   merge        — smart-merge settings.json; skip everything else
#                  used for: fresh install and drop-in (safe default)
#   upgrade      — update Rig-owned files; preserve user-owned files
#                  used for: upgrading an existing install
#   overwrite    — replace all Rig-owned files; back up originals
#                  used for: repair/reset
#   interactive  — ask per file (Custom path only)
#   skip         — skip all existing files (Custom path, or --strategy flag)
#
# The "merge" strategy name is kept internally for backward compat with
# --strategy merge. It is not shown in the intent menu.
#
# _SKIP_COMPONENT_SELECTION: set to true for intents 1–4 (install all components).
# Component selection is only shown for intent 5 (Custom).
# _INTENT_MENU_USED: set once the operator answers the intent menu. From then
# on the run IS interactive even if --project-only/--target were also passed —
# the operator is sitting at the prompt (issue #880).
_SKIP_COMPONENT_SELECTION=false
_INTENT_MENU_USED=false

if [[ -n "$_FLAG_STRATEGY" ]]; then
  # Non-interactive: --strategy flag bypasses the intent menu entirely.
  case "$_FLAG_STRATEGY" in
    interactive|skip|overwrite|merge|upgrade)
      COLLISION_STRATEGY="$_FLAG_STRATEGY"
      ;;
    agent-plan|agent-upgrade)
      # Agent-driven contract (issue #444, lane 444-A). Non-interactive-only —
      # deliberately absent from the interactive intent menu above so a human
      # can never land here by accident. Both modes reuse the exact same
      # discovery/classification code path as --strategy upgrade internally;
      # agent-plan additionally sets AGENT_DRY_RUN so every mutation primitive
      # it reaches becomes a no-op and the run is provably read-only.
      COLLISION_STRATEGY="upgrade"
      if [[ "$_FLAG_STRATEGY" == agent-plan ]]; then
        AGENT_MODE="plan"
        AGENT_DRY_RUN=true
      else
        AGENT_MODE="apply"
        AGENT_DRY_RUN=false
      fi
      ;;
    *)
      warn "Unknown --strategy value '${_FLAG_STRATEGY}' — defaulting to interactive."
      COLLISION_STRATEGY="interactive"
      ;;
  esac
  _SKIP_COMPONENT_SELECTION=true
elif [[ "$PREFLIGHT_ONLY" == true ]]; then
  # Read-only preflight must never enter the interactive intent flow.
  COLLISION_STRATEGY="merge"
  _SKIP_COMPONENT_SELECTION=true
else
  _INTENT_MENU_USED=true
  echo "What are you doing?"
  blank
  echo "  1) First install  — set up The Rig on this machine for the first time"
  echo "                      (installs global layer + scaffolds a project)"
  echo "  2) New project    — scaffold The Rig into a project"
  echo "                      (global layer already installed)"
  echo "  3) Upgrade        — update The Rig in a project that already has it"
  echo "                      (updates hooks, commands, and processes; preserves your files)"
  echo "  4) Repair         — overwrite all Rig-owned files and start fresh"
  echo "                      (backs up originals to .rig-backup/)"
  echo "  5) Custom         — full control over layers, strategy, and components"
  blank
  read -r -p "$(echo -e "${BOLD}?${RESET} Choose [1/2/3/4/5] (default: 2): ")" intent_input || true
  intent_input="${intent_input:-2}"

  case "$intent_input" in
    1)
      # First install: global layer + project scaffold, skip existing files.
      # --global-only / --project-only flags still override if provided.
      [[ "$DO_PROJECT" == true ]] && DO_GLOBAL=true
      COLLISION_STRATEGY="merge"
      _SKIP_COMPONENT_SELECTION=true
      ;;
    2)
      # New project or drop-in: project layer only, preserve anything existing,
      # smart-merge settings.json so existing Claude Code commands aren't lost.
      DO_GLOBAL=false
      COLLISION_STRATEGY="merge"
      _SKIP_COMPONENT_SELECTION=true
      ;;
    3)
      # Upgrade: project + global layers, update Rig-owned files, preserve yours.
      DO_GLOBAL=true
      COLLISION_STRATEGY="upgrade"
      _SKIP_COMPONENT_SELECTION=true
      ;;
    4)
      # Repair: project layer only, overwrite all Rig-owned files.
      DO_GLOBAL=false
      COLLISION_STRATEGY="overwrite"
      _SKIP_COMPONENT_SELECTION=true
      ;;
    5)
      # Custom: full interactive flow — strategy and component selection both shown.
      blank
      echo "Collision strategy:"
      echo "  1) Interactive  — ask me for each file"
      echo "  2) Skip         — keep all existing files, only install new ones"
      echo "  3) Overwrite    — replace everything (backs up originals to .rig-backup/)"
      echo "  4) Merge        — smart-merge .claude/settings.json; skip everything else"
      echo "  5) Upgrade      — update Rig-owned files; skip user-owned; diff on custom"
      blank
      read -r -p "$(echo -e "${BOLD}?${RESET} Choose strategy [1/2/3/4/5] (default: 2): ")" strategy_input || true
      strategy_input="${strategy_input:-2}"
      case "$strategy_input" in
        1) COLLISION_STRATEGY="interactive" ;;
        2) COLLISION_STRATEGY="skip" ;;
        3) COLLISION_STRATEGY="overwrite" ;;
        4) COLLISION_STRATEGY="merge" ;;
        5) COLLISION_STRATEGY="upgrade" ;;
        *)
          warn "Invalid choice — defaulting to Skip."
          COLLISION_STRATEGY="skip"
          ;;
      esac
      _SKIP_COMPONENT_SELECTION=false
      ;;
    *)
      warn "Invalid choice — defaulting to New project (2)."
      DO_GLOBAL=false
      COLLISION_STRATEGY="merge"
      _SKIP_COMPONENT_SELECTION=true
      ;;
  esac
fi

# The explicit scope flag wins even when an intent menu choice enables the
# global layer for its usual combined workflow, or when an EOF on stdin takes
# the menu default (2) and disables it.
if [[ "$_FLAG_PROJECT_ONLY" == true ]]; then
  DO_GLOBAL=false
  DO_PROJECT=true
fi
if [[ "$_FLAG_GLOBAL_ONLY" == true ]]; then
  DO_PROJECT=false
  DO_GLOBAL=true
fi

[[ "$JSON_OUTPUT" != true ]] && blank
if [[ "$JSON_OUTPUT" != true ]]; then info "Strategy: ${COLLISION_STRATEGY}"; blank; fi

choose_agent_target() {
  local layer="$1" default="${2:-claude}" choice
  echo "Agent target for the $layer layer:" >&2
  if [[ "$layer" == project ]]; then
    echo "  1) Claude  2) Codex  3) Both  4) None" >&2
    echo "  5) Claude + OpenCode  6) Codex + OpenCode  7) OpenCode  8) All" >&2
    read -r -p "$(echo -e "${BOLD}?${RESET} Choose [1/2/3/4/5/6/7/8] (default: ${default}): ")" choice || true
    [[ -n "$choice" ]] || { printf '%s' "$default"; return 0; }
    case "$choice" in 1) echo claude;; 2) echo codex;; 3) echo both;; 4) echo none;; 5) echo claude,opencode;; 6) echo codex,opencode;; 7) echo opencode;; 8) echo all;; *) error "Invalid target choice"; return 2;; esac
  else
    echo "  1) Claude  2) Codex  3) Both  4) None" >&2
    read -r -p "$(echo -e "${BOLD}?${RESET} Choose [1/2/3/4] (default: ${default}): ")" choice || true
    [[ -n "$choice" ]] || { printf '%s' "$default"; return 0; }
    case "$choice" in 1) echo claude;; 2) echo codex;; 3) echo both;; 4) echo none;; *) error "Invalid target choice"; return 2;; esac
  fi
}
_INTERACTIVE_AGENT_CHOICE=false

# Recorded global selection (#833 state file, now consulted for every
# strategy -- #828). Reading it before the menu keeps an operator who presses
# Enter on their installed provider instead of flipping layers when PATH
# changes between runs (shims, cron, CI).
GLOBAL_TARGET_STATE="$HOME/.rig/install-targets.json"
_GLOBAL_STATE_FUTURE=false
_GLOBAL_STATE_ERROR=""
PREVIOUS_GLOBAL_AGENT=""
_state_status=0
if [[ "$DO_GLOBAL" == true && -f "$GLOBAL_TARGET_STATE" ]]; then
  _saved_global="$(read_agent_state "$GLOBAL_TARGET_STATE")" || _state_status=$?
  PREVIOUS_GLOBAL_AGENT="${_saved_global:-}"
  if [[ "${_state_status:-0}" -eq 3 ]]; then
    if [[ "$COLLISION_STRATEGY" == upgrade ||
             "$COLLISION_STRATEGY" == agent-plan ||
             "$COLLISION_STRATEGY" == agent-upgrade ]]; then
      _GLOBAL_STATE_FUTURE=true
      [[ -n "$_FLAG_GLOBAL_AGENT" ]] || _GLOBAL_STATE_ERROR="future global metadata requires explicit selector"
    else
      # An unrecognized schema on a fresh write is replaced through the
      # normal backup guard; only an upgrade must fail closed on it.
      PREVIOUS_GLOBAL_AGENT=""
    fi
  elif [[ "${_state_status:-0}" -eq 2 ]]; then
    if [[ -n "$_FLAG_GLOBAL_AGENT" ]]; then
      # An explicit selector wins over unreadable state, matching the
      # documented precedence. With no selector the run stops with a message
      # that names both remedies.
      _GLOBAL_STATE_ERROR=""
    elif [[ "$COLLISION_STRATEGY" == upgrade ||
             "$COLLISION_STRATEGY" == agent-plan ||
             "$COLLISION_STRATEGY" == agent-upgrade ]]; then
      _GLOBAL_STATE_ERROR="malformed global target metadata; repair or remove $GLOBAL_TARGET_STATE, or pass --global-agent"
    else
      # A fresh write replaces the file through the normal backup guard.
      # Only an upgrade needs the recorded provider to be readable.
      _GLOBAL_STATE_ERROR=""
      PREVIOUS_GLOBAL_AGENT=""
    fi
  fi
fi
if [[ "$DO_GLOBAL" == true && -z "$_FLAG_GLOBAL_AGENT" ]]; then
  if [[ -n "$PREVIOUS_GLOBAL_AGENT" && -z "$_GLOBAL_STATE_ERROR" ]]; then
    GLOBAL_AGENT="$PREVIOUS_GLOBAL_AGENT"
  else
    GLOBAL_AGENT="$(detect_global_agent)"
  fi
elif [[ "$DO_GLOBAL" != true ]]; then
  # A disabled layer keeps today's label and never selects a provider.
  GLOBAL_AGENT=claude
fi

# Genuine choice menu: interactive only when the operator did not already
# decide the run with flags (issue #880). With explicit flags the defaults are
# already resolved, and asking here was the second tty hang.
if installer_interactive; then
  [[ "$DO_GLOBAL" == true && -z "$_FLAG_GLOBAL_AGENT" ]] && GLOBAL_AGENT="$(choose_agent_target global "$GLOBAL_AGENT")"
  [[ "$DO_PROJECT" == true && -z "$_FLAG_PROJECT_AGENT" ]] && PROJECT_AGENT="$(choose_agent_target project "$PROJECT_AGENT")"
  _INTERACTIVE_AGENT_CHOICE=true
  echo "Target matrix: global=$(layer_target_label "$DO_GLOBAL" "$GLOBAL_AGENT") project=$(layer_target_label "$DO_PROJECT" "$PROJECT_AGENT")"
  confirm "Continue with this target matrix?" "y" || exit 0
fi
[[ "$JSON_OUTPUT" != true ]] && info "Agent targets: global=$(layer_target_label "$DO_GLOBAL" "$GLOBAL_AGENT") project=$(layer_target_label "$DO_PROJECT" "$PROJECT_AGENT")"

# ── GLOBAL AGENT SWITCH (#833) ────────────────────────────────────────────────
# The global selection is single-valued. Switching preserves the previous
# provider's files instead of deleting them: removing a user's installed global
# skills because a flag changed would be destructive and irreversible. The
# price is silent staleness -- the preserved manifest, skills and helper stop
# being updated by every later run. Surface that, with both remedies, whenever
# the other provider's manifest is still on disk and that provider is not in
# this run's selection. Documented in docs/how-it-works.md ("Switching global
# agents").
warn_orphaned_global_layers() {
  local provider root manifest
  [[ "$JSON_OUTPUT" != true ]] || return 0
  # 'none' is a deliberate deselection, not a reason to stay silent: an
  # installed layer that stops being updated is exactly the orphan this
  # warning exists to surface (#833, #873).
  [[ "$DO_GLOBAL" == true ]] || return 0
  for provider in claude codex; do
    has_agent "$GLOBAL_AGENT" "$provider" && continue
    case "$provider" in
      claude) root="$CLAUDE_CONFIG_ROOT" ;;
      codex) root="$CODEX_GLOBAL_ROOT" ;;
      *) continue ;;
    esac
    manifest="$root/.rig-global-manifest"
    [[ -f "$manifest" ]] || continue
    warn "Global layer for '$provider' remains installed at $root, but this run's global selection is '$GLOBAL_AGENT'."
    warn "Those files will not be updated. Re-select it with --global-agent both (or --global-agent $provider), or remove the orphaned files at $root yourself."
  done
}
warn_orphaned_global_layers

# ── GLOBAL RECOVERY (#893) ────────────────────────────────────────────────────
# Recovery must not depend on a provider selector: --recover can arrive with
# GLOBAL_AGENT=none (a saved deselection) and the all-none fast path below
# would exit before the global layer ever ran. Resolve the same guard base the
# installer writes global transactions under ($HOME by default) and recover
# before selection or preflight can gate it.
#
# Two bases are legitimate for global transactions: the guard base ($HOME) for
# state/migration writes, and the Claude config root for the ordinary global
# copy path (which passes $CLAUDE_DIR to _upgrade_write). Recover both, with
# the guard base first, so neither historical layout is left interrupted.
if [[ "$DO_GLOBAL" == true && "$COLLISION_STRATEGY" == upgrade && "$AGENT_DRY_RUN" != true ]] &&
   { [[ "$RECOVER_ONLY" == true ]] || [[ "$GLOBAL_AGENT" != none ]]; }; then
  acquire_global_writer_lock || exit 2
  recover_global_transactions || exit 2
  release_global_writer_lock
  if [[ "$RECOVER_ONLY" == true ]]; then
    DO_GLOBAL=false
    if [[ "$DO_PROJECT" != true ]]; then
      if [[ "$UPGRADE_RECOVERY_PERFORMED" == true ]]; then
        echo "Recovery complete."
      else
        info "No interrupted global upgrade transaction found."
      fi
      exit 0
    fi
  fi
fi

{
  _preflight_target="${_FLAG_TARGET:-$(pwd)}"
  _repo_state="$_preflight_target/.rig/install-targets.json"
  _stealth_state="$HOME/.rig/projects/${_FLAG_PROJECT_NAME:-$(basename "$_preflight_target")}/install-targets.json"
  _pointer_state=""
  # Explicit storage selection does not need to read an existing pointer.
  # In particular, a symlink is a destination conflict handled by the
  # installer/agent-plan later; never follow it during state discovery.
  if [[ -z "${_FLAG_TRACKING:-}" && -z "$EXTERNAL_RIG_DIR" ]] &&
     [[ -e "$_preflight_target/.rigpath" || -L "$_preflight_target/.rigpath" ]]; then
    _pointer_state="$(python3 "$PROJECT_TEMPLATES/bin/rig-path.py" "$_preflight_target")/install-targets.json"
  fi
  _preflight_project_state="$_repo_state"
  _state_discovery_error=""
  if [[ "${_FLAG_TRACKING:-}" == repo || "${_FLAG_TRACKING:-}" == local ]]; then
    _preflight_project_state="$_repo_state"
  elif [[ "${_FLAG_TRACKING:-}" == external || "${_FLAG_TRACKING:-}" == stealth ]]; then
    _preflight_rig_dir="${EXTERNAL_RIG_DIR:-$HOME/.rig/projects/${_FLAG_PROJECT_NAME:-$(basename "$_preflight_target")}}"
    _preflight_project_state="$_preflight_rig_dir/install-targets.json"
  elif [[ -n "$EXTERNAL_RIG_DIR" ]]; then
    _preflight_project_state="$EXTERNAL_RIG_DIR/install-targets.json"
  elif [[ -n "$_pointer_state" ]]; then
    _preflight_project_state="$_pointer_state"
  elif [[ -d "$_preflight_target/.rig" && -n "$(git -C "$_preflight_target" ls-files -- ".rig/" 2>/dev/null)" ]]; then
    _preflight_project_state="$_repo_state"
  elif [[ -d "$_preflight_target/.rig" ]] &&
       { git_exclude_contains "$_preflight_target" '.rig/' ||
         /usr/bin/grep -qF '.rig/' "$_preflight_target/.gitignore" 2>/dev/null; }; then
    _preflight_project_state="$_repo_state"
  else
    # With no conclusive tracking evidence, compare all surviving candidates.
    _discovered_state=""
    for _candidate in "$_pointer_state" "$_repo_state" "$_stealth_state"; do
      [[ -n "$_candidate" && -f "$_candidate" ]] || continue
      if [[ -z "$_discovered_state" ]]; then _discovered_state="$_candidate"
      elif ! cmp -s "$_discovered_state" "$_candidate"; then
        _state_discovery_error="conflicting project target metadata: $_discovered_state and $_candidate"
      fi
    done
    if [[ -n "$_discovered_state" ]]; then _preflight_project_state="$_discovered_state"
    else _preflight_project_state="${_pointer_state:-$_stealth_state}"
    fi
  fi
  _state_args=()
  [[ -n "$_GLOBAL_STATE_ERROR" ]] && _state_args+=(--state-error "$_GLOBAL_STATE_ERROR")
  [[ -n "$_state_discovery_error" ]] && _state_args+=(--state-error "$_state_discovery_error")
  if [[ "$COLLISION_STRATEGY" == upgrade && "$DO_PROJECT" == true && -f "$_preflight_project_state" ]]; then
    _saved_project="$(read_agent_state "$_preflight_project_state")" || _project_state_status=$?
    if [[ "${_project_state_status:-0}" -eq 3 ]]; then
      [[ -n "$_FLAG_PROJECT_AGENT" ]] || { [[ "$JSON_OUTPUT" == true ]] || error "Future project target metadata requires --project-agent"; _state_args+=(--state-error "future project metadata requires explicit selector"); }
    elif [[ "${_project_state_status:-0}" -eq 2 ]]; then _state_args+=(--state-error "malformed project target metadata")
    elif [[ -z "$_FLAG_PROJECT_AGENT" ]]; then PROJECT_AGENT="$_saved_project"
    fi
  fi
  maybe_enable_codex_runtime_project_target "$_preflight_target" "$_preflight_project_state"
  maybe_enable_opencode_project_target "$_preflight_target" \
    "$(manifest_json_for_state "$_preflight_project_state" 2>/dev/null || true)"
  # A disabled layer must report no provider in preflight JSON (#910). Pass
  # "none" for that layer; the renderer already emits [] for enabled=false.
  _render_global_agent="$GLOBAL_AGENT"
  [[ "$DO_GLOBAL" == true ]] || _render_global_agent=none
  _render_project_agent="$PROJECT_AGENT"
  [[ "$DO_PROJECT" == true ]] || _render_project_agent=none
  _render_args=(--manifest "$CAPABILITY_MANIFEST" --version "$INSTALLER_VERSION" --operation "$COLLISION_STRATEGY" --global-agent "$_render_global_agent" --project-agent "$_render_project_agent" --global-destination "$CLAUDE_CONFIG_ROOT" --project-destination "$_preflight_target")
  # #828: check and report each selected global provider's own root. The map is
  # additive; without it the renderer keeps the single-destination contract.
  if [[ "$DO_GLOBAL" == true ]]; then
    _global_dest_map="$(python3 -c 'import json,sys; print(json.dumps({"claude": sys.argv[1], "codex": sys.argv[2]}))' "$CLAUDE_CONFIG_ROOT" "$CODEX_GLOBAL_ROOT")"
    _render_args+=(--global-destination-map "$_global_dest_map")
  fi
  [[ "$DO_GLOBAL" == true ]] && _render_args+=(--global-enabled)
  [[ "$DO_PROJECT" == true ]] && _render_args+=(--project-enabled)
  [[ "$DO_PROJECT" == true && "$PROJECT_AGENT" != none && -f "$_preflight_target/package.json" ]] && _render_args+=(--project-husky)
  set +e
  _preflight_json="$(python3 "$SCRIPT_DIR/installer/render-preflight.py" "${_render_args[@]}" ${_state_args[@]+"${_state_args[@]}"})"; _preflight_status=$?
  set -e
  # agent-plan/agent-upgrade must print exactly one JSON document on
  # stdout, as their own contract (and templates/project/.rig/processes/
  # UPGRADE_WORKFLOW.md) explicitly documents. Retro-audit finding, PR
  # #446: this narrative summary was gated only on JSON_OUTPUT (true only
  # for the separate, explicit --preflight --json mode), so it always
  # printed ahead of the real result on every agent-mode run -- a caller
  # doing json.loads(stdout) on the first/only line would break. AGENT_MODE
  # is non-empty for both agent-plan and agent-upgrade; suppress this
  # intermediate preflight narration (and its own separate JSON blob,
  # which is not the final single document either) for both.
  if [[ "$JSON_OUTPUT" == true ]]; then printf '%s\n' "$_preflight_json"
  elif [[ -z "$AGENT_MODE" ]]; then
    echo "Target matrix: global=$(layer_target_label "$DO_GLOBAL" "$GLOBAL_AGENT") project=$(layer_target_label "$DO_PROJECT" "$PROJECT_AGENT")"
    python3 -c 'import json,sys; d=json.load(sys.stdin); print("Missing prerequisites: " + (", ".join(x["id"] for x in d["dependencies"] if x["status"] != "ok" and x["classification"] != "optional") or "none")); print("Degraded features: " + (", ".join(d["degraded_features"]) or "none")); print("Next steps: " + (", ".join(d["next_steps"]) or "none"))' <<< "$_preflight_json"
  fi
  [[ "$PREFLIGHT_ONLY" == true ]] && exit "$_preflight_status"
  if [[ "$_preflight_status" -ne 0 ]]; then
    # Print the precise state failure before the generic line; the summary
    # above only prints missing/degraded ids.
    [[ -n "$_GLOBAL_STATE_ERROR" ]] && error "$_GLOBAL_STATE_ERROR"
    error "Required preflight checks failed before writes."; exit "$_preflight_status";
  fi
}
if [[ -n "$_GLOBAL_STATE_ERROR" ]]; then error "$_GLOBAL_STATE_ERROR"; [[ "$_GLOBAL_STATE_FUTURE" == true ]] && exit 2 || exit 1; fi

# --notifications is a global-layer capability: it installs a helper binary
# and, for Claude, wires settings.json. Accepting the flag on an invocation
# that cannot apply it used to be a silent no-op (issue #831). Say so instead,
# before the all-none fast path can swallow it too.
if [[ "$INSTALL_NOTIFICATIONS" == true && "$AGENT_DRY_RUN" != true ]]; then
  if [[ "$DO_GLOBAL" != true ]]; then
    warn "--notifications requires the global layer; no notification helper was installed."
  elif [[ "$GLOBAL_AGENT" == none ]]; then
    warn "--notifications has no target (global agent: none); no notification helper was installed."
  fi
fi

_all_enabled_none=true
[[ "$DO_GLOBAL" == true && "$GLOBAL_AGENT" != none ]] && _all_enabled_none=false
[[ "$DO_PROJECT" == true && "$PROJECT_AGENT" != none ]] && _all_enabled_none=false

# #873: --global-agent none is an explicit "stop managing the global layer",
# not an absent decision. Record it in the target metadata so doctor can
# report the preserved layer as an orphan, and so a later no-selector run
# reads 'none' instead of silently resuming the old provider. Nothing on disk
# is deleted. This must run before the all-none fast path below, which used to
# exit without writing the metadata or reaching the orphan warning at all.
if [[ "$DO_GLOBAL" == true && "$GLOBAL_AGENT" == none && "$AGENT_DRY_RUN" != true ]]; then
  acquire_global_writer_lock || exit 2
  # write_agent_state() is atomic (temp file + rename in the same directory).
  # The destination guard is not defined yet this early; that matters here
  # because the all-none fast path below exits before postflight, so this is
  # the only write this run makes. A non-file at GLOBAL_TARGET_STATE (for
  # example a directory) makes the rename land inside it instead of replacing
  # it, so fail visibly rather than record the deselection nowhere (#873).
  if [[ -e "$GLOBAL_TARGET_STATE" && ! -f "$GLOBAL_TARGET_STATE" ]]; then
    error "Cannot record the global deselection: $GLOBAL_TARGET_STATE is not a regular file."
    exit 1
  fi
  if [[ "$_GLOBAL_STATE_FUTURE" != true ]]; then
    write_agent_state "$GLOBAL_TARGET_STATE" global none \
      || { error "Could not record the global deselection in $GLOBAL_TARGET_STATE."; exit 1; }
  fi
  release_global_writer_lock
fi

if [[ "$_all_enabled_none" == true ]]; then
  success "All enabled layers selected none; no destination files were written."
  exit 0
fi

# ── BACKUP HELPER ─────────────────────────────────────────────────────────────
# Used by overwrite strategy. In stealth/external mode, backs up to
# $EXTERNAL_RIG_DIR/backups/<timestamp>/ so no traces land in the project repo.
# Otherwise backs up to <target>/.rig-backup/<timestamp>/
BACKUP_DIR=""
BACKUP_TS="$(date +%Y%m%d_%H%M%S)"
UPGRADE_JOURNAL=""
UPGRADE_TRANSACTION_ACTIVE=false
UPGRADE_TRANSACTION_BASE=""
UPGRADE_LAYER=global
UPGRADE_LAYER_STARTED=false
LEGACY_ADOPTION_CREATED=false
LEGACY_ADOPTION_OWNER_SHA=""
LEGACY_ADOPTION_OWNER_ID=""

# Called from rig_on_exit (the installer's single EXIT trap) with the exit
# status as $1; it only acts once this run has created the owner record.
cleanup_legacy_adoption_on_exit() {
  local status="${1:-0}"
  [[ "$status" -ne 0 && "$LEGACY_ADOPTION_CREATED" == true ]] || return 0
  # The owner record is created before the rest of the upgrade and its
  # transaction may be finalized as writes switch between project and Rig
  # roots. A failed run must not leave that provisional ownership behind.
  if [[ -f "$PROJECT_TARGET_STATE" && ! -L "$PROJECT_TARGET_STATE" ]] &&
     [[ "$(legacy_owner_identity "$PROJECT_TARGET_STATE")" == "$LEGACY_ADOPTION_OWNER_ID" ]] &&
     [[ "$(sha256_file "$PROJECT_TARGET_STATE")" == "$LEGACY_ADOPTION_OWNER_SHA" ]]; then
    rm -f "$PROJECT_TARGET_STATE"
    warn "Removed provisional legacy Rig owner record after failed upgrade."
  fi
}

# ── Durable upgrade report (issue #562) ───────────────────────────────────────
# The recovery journal above is deliberately minimal and is never copied into a
# report (see its comment). The report is a separate, richer artifact whose
# purpose is to be a rollback contract: it records, per changed path, enough
# state for `rig upgrade rollback` to verify nothing moved underneath it before
# restoring. Records accumulate in a temp file rather than a shell array because
# some writers run inside command substitutions, where an array assignment would
# be lost with the subshell.
UPGRADE_REPORT_JOURNAL=""
UPGRADE_REPORT_PATH=""
UPGRADE_ROLLBACK_ID=""
UPGRADE_VERSION_BEFORE=""

upgrade_report_enabled() {
  # agent-plan is a classification pass and must stay zero-write, so it never
  # opens a report. Only real upgrade-family mutations do.
  [[ "$COLLISION_STRATEGY" == upgrade && "$AGENT_DRY_RUN" != true ]]
}

init_upgrade_report() {
  upgrade_report_enabled || return 0
  [[ -z "$UPGRADE_REPORT_JOURNAL" ]] || return 0
  UPGRADE_REPORT_JOURNAL="$(mktemp)"
  UPGRADE_ROLLBACK_ID="${BACKUP_TS}_$$"
}

# Preserve the manifest pair and .rig/VERSION exactly once per run, before the
# first one is rewritten. Rollback has to restore this metadata alongside the
# files, or a rolled-back project would claim a version and a set of baseline
# hashes that no longer match its own contents (issue #562/#563).
UPGRADE_METADATA_SNAPSHOT=""
# Set when a manifest already existed at the start of this run — i.e. this is a
# genuine upgrade of an existing install rather than a first install.
UPGRADE_HAD_PRIOR_MANIFEST=false
# The version recorded in .rig/VERSION when the run started (issue #930),
# captured before the post-copy version bump.
UPGRADE_INSTALLED_VERSION=""

project_prior_manifest_exists() {
  [[ -n "${TARGET:-}" ]] || return 1
  [[ -n "${MANIFEST_FILE:-}" && -f "$MANIFEST_FILE" ]] && return 0
  [[ -f "$TARGET/.rig/memory/.rig-manifest" ]] && return 0
  if [[ -f "$TARGET/.rigpath" && ! -L "$TARGET/.rigpath" ]]; then
    local _prior_rig_dir
    _prior_rig_dir="$(python3 "$PROJECT_TEMPLATES/bin/rig-path.py" "$TARGET" 2>/dev/null || true)"
    [[ -n "$_prior_rig_dir" && -f "$_prior_rig_dir/memory/.rig-manifest" ]] && return 0
  fi
  return 1
}

snapshot_upgrade_metadata() {
  upgrade_report_enabled || return 0
  [[ -z "$UPGRADE_METADATA_SNAPSHOT" ]] || return 0
  [[ -n "${MANIFEST_FILE:-}" ]] || return 0
  # Rollback is project-layer only, and the global layer runs first with
  # MANIFEST_FILE temporarily pointing at a global manifest. Snapshotting then
  # would store global bookkeeping under a report that names the project
  # manifest. Skip without latching, so the first project-layer write still
  # captures the right pair.
  [[ "$MANIFEST_FILE" == "${GLOBAL_MANIFEST_FILE:-}" ]] && return 0
  [[ "$MANIFEST_FILE" == "${CODEX_GLOBAL_MANIFEST_FILE:-}" ]] && return 0
  # `${TARGET:-}`: TARGET is assigned inside the project layer, but this runs
  # from _upgrade_write(), which the global layer reaches first. A bare
  # dereference aborts the whole installer under `set -u`.
  [[ -n "${TARGET:-}" ]] || return 0
  # Was this a real upgrade, or a first install? A fresh install has no prior
  # state to return to, and recording its creations would make
  # `rig upgrade rollback --last` immediately after installing delete the whole
  # Rig installation — an uninstall wearing an upgrade's clothes. Decided here,
  # before the first manifest write, which is the last moment the answer is
  # still visible.
  if project_prior_manifest_exists; then
    UPGRADE_HAD_PRIOR_MANIFEST=true
  fi
  init_upgrade_report
  UPGRADE_METADATA_SNAPSHOT="$(mktemp -d)"
  local source target
  for source in "$MANIFEST_FILE" "${MANIFEST_FILE}.json"; do
    [[ -f "$source" && ! -L "$source" ]] || continue
    target="$UPGRADE_METADATA_SNAPSHOT/$(basename "$source")"
    cp "$source" "$target" 2>/dev/null || true
  done
  if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
    source="${EXTERNAL_RIG_DIR:-}/VERSION"
  else
    source="${TARGET:-}/.rig/VERSION"
  fi
  if [[ -f "$source" && ! -L "$source" ]]; then
    cp "$source" "$UPGRADE_METADATA_SNAPSHOT/VERSION" 2>/dev/null || true
  fi
}

# ── Global-layer upgrade report (issue #721) ─────────────────────────────────
# A project report may never carry a global mutation: `rig upgrade rollback`
# resolves every storage root under the project and would have to refuse half
# the plan, so the global layer keeps its own journal and writes its own report
# under $HOME/.rig/upgrade-reports. The 2026-12-10 owner decision records the
# boundary (one report never mixes the two trust domains) and the location.
#
# Only the *record format* is shared with the project writer: artifact lines use
# the same unit-separated field list, plus a leading provider root, so both
# documents describe a change the same way. The envelope differs (roots,
# origin project, provider selection) and the project envelope is a frozen
# contract that `rig upgrade rollback` already reads, so it is not reused here.
UPGRADE_GLOBAL_REPORT_JOURNAL=""
UPGRADE_GLOBAL_REPORT_PATH=""
UPGRADE_GLOBAL_ROLLBACK_ID=""
UPGRADE_GLOBAL_METADATA_SNAPSHOT=""
UPGRADE_GLOBAL_HAD_PRIOR_MANIFEST=false
UPGRADE_GLOBAL_MANIFEST_BEFORE_CLAUDE=""
UPGRADE_GLOBAL_MANIFEST_BEFORE_CLAUDE_META=""
UPGRADE_GLOBAL_MANIFEST_BEFORE_CODEX=""
UPGRADE_GLOBAL_MANIFEST_BEFORE_CODEX_META=""
UPGRADE_GLOBAL_ORIGIN_INVOCATION=""
UPGRADE_GLOBAL_ORIGIN_TARGET=""

global_report_dir() {
  printf '%s\n' "$HOME/.rig/upgrade-reports"
}

# Global or project? The manifest pair the run is currently writing through is
# the discriminator record_report_artifact() already used, so both layers agree
# on which side of the boundary a record belongs to.
global_report_scope() {
  [[ -n "${MANIFEST_FILE:-}" ]] || return 1
  [[ -n "${GLOBAL_MANIFEST_FILE:-}" && "$MANIFEST_FILE" == "$GLOBAL_MANIFEST_FILE" ]] && return 0
  [[ -n "${CODEX_GLOBAL_MANIFEST_FILE:-}" && "$MANIFEST_FILE" == "$CODEX_GLOBAL_MANIFEST_FILE" ]] && return 0
  return 1
}

# Which provider root owns a change. The global layer writes through several
# bases ($CLAUDE_CONFIG_ROOT, the Codex manifest base, the Claude guard base for
# CLAUDE.md), so the destination decides, never the base. "unknown" is recorded
# as-is: a future restore must refuse a change it cannot place, not guess.
global_report_root() {
  local base="$1" dest="$2"
  if [[ -n "${CLAUDE_CONFIG_ROOT:-}" && "$dest" == "$CLAUDE_CONFIG_ROOT"/* ]]; then
    printf 'claude\n'; return 0
  fi
  if [[ -n "${CODEX_GLOBAL_ROOT:-}" && "$dest" == "$CODEX_GLOBAL_ROOT"/* ]]; then
    printf 'codex\n'; return 0
  fi
  if [[ -n "${CODEX_INSTRUCTION_ROOT:-}" && "$dest" == "$CODEX_INSTRUCTION_ROOT"/* ]]; then
    printf 'codex\n'; return 0
  fi
  if [[ -n "${CODEX_GLOBAL_BASE:-}" && "${base:-}" == "$CODEX_GLOBAL_BASE" ]]; then
    printf 'codex\n'; return 0
  fi
  printf 'unknown\n'
}

# Both provider manifest pairs count: a legacy install can carry only the plain
# manifest, and a root an earlier release managed is still a prior install.
global_prior_manifest_exists() {
  local manifest
  for manifest in "${GLOBAL_MANIFEST_FILE:-}" "${CODEX_GLOBAL_MANIFEST_FILE:-}"; do
    [[ -n "$manifest" ]] || continue
    [[ -f "$manifest" || -f "${manifest}.json" ]] && return 0
  done
  if [[ -n "${LEGACY_GLOBAL_MANIFEST_FILE:-}" &&
        "${GLOBAL_MANIFEST_FILE:-}" != "$LEGACY_GLOBAL_MANIFEST_FILE" &&
        -f "$LEGACY_GLOBAL_MANIFEST_FILE" ]]; then
    return 0
  fi
  if [[ -n "${LEGACY_CODEX_GLOBAL_MANIFEST_FILE:-}" &&
        "${CODEX_GLOBAL_MANIFEST_FILE:-}" != "$LEGACY_CODEX_GLOBAL_MANIFEST_FILE" &&
        -f "$LEGACY_CODEX_GLOBAL_MANIFEST_FILE" ]]; then
    return 0
  fi
  return 1
}

init_global_upgrade_report() {
  [[ -n "$UPGRADE_GLOBAL_REPORT_JOURNAL" ]] && return 0
  UPGRADE_GLOBAL_REPORT_JOURNAL="$(rig_temp_file global-upgrade-report)"
  UPGRADE_GLOBAL_ROLLBACK_ID="${BACKUP_TS}_$$"
}

# Called once, under the global writer lock and before the global layer's first
# write. Decides "upgrade or first install" while that is still observable, and
# parks the pre-run manifest pair for the report's metadata directory.
begin_global_upgrade_report() {
  upgrade_report_enabled || return 0
  [[ -z "$UPGRADE_GLOBAL_REPORT_JOURNAL" ]] || return 0
  # No prior global manifest means a first install: there is no earlier state
  # to return to, so a report would offer a rollback that is really an
  # uninstall. Same rule the project writer applies.
  global_prior_manifest_exists || return 0
  UPGRADE_GLOBAL_HAD_PRIOR_MANIFEST=true
  init_global_upgrade_report
  UPGRADE_GLOBAL_METADATA_SNAPSHOT="$(mktemp -d "${RIG_RUN_TMPDIR}/global-report-metadata.XXXXXX")"
  UPGRADE_GLOBAL_ORIGIN_INVOCATION="$(pwd -P)"
  UPGRADE_GLOBAL_ORIGIN_TARGET="${_FLAG_TARGET:-}"
  UPGRADE_GLOBAL_MANIFEST_BEFORE_CLAUDE="$(global_manifest_digest "${GLOBAL_MANIFEST_FILE}")"
  UPGRADE_GLOBAL_MANIFEST_BEFORE_CLAUDE_META="$(global_manifest_digest "${GLOBAL_MANIFEST_FILE}.json")"
  UPGRADE_GLOBAL_MANIFEST_BEFORE_CODEX="$(global_manifest_digest "${CODEX_GLOBAL_MANIFEST_FILE}")"
  UPGRADE_GLOBAL_MANIFEST_BEFORE_CODEX_META="$(global_manifest_digest "${CODEX_GLOBAL_MANIFEST_FILE}.json")"
  # One subdirectory per root: both manifests share a basename, so a flat copy
  # would silently overwrite the Claude pair with the Codex one.
  local root source name
  for root in claude codex; do
    if [[ "$root" == claude ]]; then
      name="$GLOBAL_MANIFEST_FILE"
    else
      name="$CODEX_GLOBAL_MANIFEST_FILE"
    fi
    mkdir -p "$UPGRADE_GLOBAL_METADATA_SNAPSHOT/$root" 2>/dev/null || continue
    for source in "$name" "${name}.json"; do
      [[ -f "$source" && ! -L "$source" ]] || continue
      cp "$source" "$UPGRADE_GLOBAL_METADATA_SNAPSHOT/$root/$(basename "$source")" 2>/dev/null || true
    done
  done
  chmod 700 "$UPGRADE_GLOBAL_METADATA_SNAPSHOT" 2>/dev/null || true
}

# Record one changed global path in the global journal.
#   root \x1e operation \x1e base \x1e rel \x1e pre_hash \x1e pre_mode
#        \x1e pre_type \x1e post_hash \x1e post_mode \x1e post_type
#        \x1e backup_path \x1e absence_proof
# absence_proof is "lstat" only when an actual pre-write filesystem inspection
# observed the path absent; it is the proof global rollback requires before it
# may delete a report-created path. Never hardcode it.
record_global_report_artifact() {
  local operation="$1" base="$2" rel="$3"
  local pre_hash="$4" pre_mode="$5" pre_type="$6"
  local post_hash="$7" post_mode="$8" post_type="$9"
  local backup_path="${10:-}" absence_proof="${11:-}"
  local root
  [[ -n "$UPGRADE_GLOBAL_REPORT_JOURNAL" ]] || return 0
  root="$(global_report_root "${base%/}" "${base%/}/$rel")"
  printf '%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\n' \
    "$root" "$operation" "$base" "$rel" "$pre_hash" "$pre_mode" "$pre_type" \
    "$post_hash" "$post_mode" "$post_type" "$backup_path" "$absence_proof" \
    >> "$UPGRADE_GLOBAL_REPORT_JOURNAL"
}

# Record one changed path. Field order is fixed and unit-separated so the
# report writer can parse it without quoting rules.
#   operation \x1e base \x1e rel \x1e pre_hash \x1e pre_mode \x1e pre_type
#             \x1e post_hash \x1e post_mode \x1e post_type \x1e backup_path
record_report_artifact() {
  local operation="$1" base="$2" rel="$3"
  local pre_hash="$4" pre_mode="$5" pre_type="$6"
  local post_hash="$7" post_mode="$8" post_type="$9"
  local backup_path="${10:-}"
  upgrade_report_enabled || return 0
  # Global-layer records go to the global journal (issue #721) and never to the
  # project report: the guards below stay byte-for-byte as they were, so a
  # project report still cannot name a root outside the project.
  if global_report_scope; then
    record_global_report_artifact "$@"
    return 0
  fi
  # Project-layer artifacts only. The global layer runs FIRST, with
  # MANIFEST_FILE temporarily repointed and TARGET not yet assigned, so
  # without this a `--strategy upgrade` run that also touches the global
  # layer records entries rooted at ~/.claude into the project's report.
  # Rollback then refuses those (correctly — they are outside the project),
  # which makes the whole plan incomplete, skips the metadata restore, and
  # leaves the manifest disagreeing with the files on disk. Guarding
  # snapshot_upgrade_metadata() alone was not enough: that protects the
  # metadata snapshot, not the artifact records.
  [[ -n "${TARGET:-}" ]] || return 0
  [[ "${MANIFEST_FILE:-}" == "${GLOBAL_MANIFEST_FILE:-}" ]] && return 0
  [[ "${MANIFEST_FILE:-}" == "${CODEX_GLOBAL_MANIFEST_FILE:-}" ]] && return 0
  init_upgrade_report
  [[ -n "$UPGRADE_REPORT_JOURNAL" ]] || return 0
  printf '%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\n' \
    "$operation" "$base" "$rel" "$pre_hash" "$pre_mode" "$pre_type" \
    "$post_hash" "$post_mode" "$post_type" "$backup_path" \
    >> "$UPGRADE_REPORT_JOURNAL"
}

# Classify a path's current on-disk state without following symlinks.
upgrade_path_type() {
  local path="$1"
  if [[ -L "$path" ]]; then echo symlink
  elif [[ -d "$path" ]]; then echo directory
  elif [[ -f "$path" ]]; then echo file
  elif [[ -e "$path" ]]; then echo other
  else echo absent
  fi
}

upgrade_report_dir() {
  if [[ ( "$RIG_TRACKING" == "stealth" || "$RIG_TRACKING" == "external" ) && -n "${EXTERNAL_RIG_DIR:-}" ]]; then
    printf '%s\n' "${EXTERNAL_RIG_DIR}/upgrade-reports"
  else
    printf '%s\n' "${TARGET:-}/.rig/upgrade-reports"
  fi
}

# Issue #903/#920: a customized .rig/.gitignore used to be skipped as
# user-owned, leaving $RIG_DIR/upgrade-reports/ and $RIG_DIR/upgrade-conflicts/
# stageable. Preserve every user line and idempotently add each managed line.
# Never rebaseline: a user-customized ignore must stay reviewable and must
# never be overwritten (#903), and a managed line the installer adds is not
# the user's content.
#
# Issue #980: the same repair covers $RIG_DIR/.rig-backup/, the backup base
# direct-writer mutations use when they write under .rig/. An older install
# predates the line, so the next run has to add it rather than wait for a
# fresh install.
ensure_upgrade_artifacts_ignored() {
  local ignore_file="$1" rel="$2" entry
  [[ "$RIG_TRACKING" == repo ]] || return 0
  [[ "$AGENT_DRY_RUN" != true ]] || return 0
  [[ -f "$ignore_file" && ! -L "$ignore_file" ]] || return 0
  for entry in '/upgrade-reports/' '/upgrade-conflicts/' '/.rig-backup/'; do
    grep -qxF "$entry" "$ignore_file" && continue
    guard_destination_before_write "$TARGET" "$ignore_file" "$rel" || return 1
    if [[ -s "$ignore_file" ]] && [[ -n "$(tail -c 1 "$ignore_file")" ]]; then
      printf '\n' >> "$ignore_file"
    fi
    printf '%s\n' "$entry" >> "$ignore_file"
    success "Added ${entry} to ${rel}"
  done
  return 0
}

# Write the durable report for a completed upgrade-family mutation.
# Sets UPGRADE_REPORT_PATH on success. Never called for agent-plan.
write_upgrade_report() {
  upgrade_report_enabled || return 0
  [[ -n "$UPGRADE_REPORT_JOURNAL" && -s "$UPGRADE_REPORT_JOURNAL" ]] || return 0
  command -v python3 >/dev/null 2>&1 || return 0
  # No prior manifest means this run was a first install, not an upgrade.
  # There is no earlier state to roll back to, so offering one would be a lie.
  [[ "$UPGRADE_HAD_PRIOR_MANIFEST" == true ]] || return 0

  local report_dir report_path report_status metadata_dir=""
  # No project target means no project-layer report to write (rollback is
  # project-layer only). Also keeps `set -u` from aborting a global-only run.
  [[ -n "${TARGET:-}" ]] || return 0
  report_dir="$(upgrade_report_dir)"
  mkdir -p "$report_dir" 2>/dev/null || return 0
  # $$ as well as the timestamp: two runs starting in the same second would
  # otherwise overwrite each other's report, and rollback_id already carries it.
  report_path="$report_dir/${BACKUP_TS}_$$.json"

  # Park the pre-run manifest/VERSION beside the report rather than in a temp
  # directory, so the rollback contract survives this process exiting.
  if [[ -n "$UPGRADE_METADATA_SNAPSHOT" && -d "$UPGRADE_METADATA_SNAPSHOT" ]]; then
    metadata_dir="$report_dir/${BACKUP_TS}_$$.metadata"
    if mkdir -p "$metadata_dir" 2>/dev/null; then
      # `/.` not `/*`: the manifest pair is dotfiles (.rig-manifest and
      # .rig-manifest.json), which a bare glob silently skips — leaving a
      # rollback that restores VERSION but not the baseline hashes beside it.
      cp -R "$UPGRADE_METADATA_SNAPSHOT/." "$metadata_dir/" 2>/dev/null || true
      chmod 700 "$metadata_dir" 2>/dev/null || true
    else
      metadata_dir=""
    fi
  fi

  set +e
  python3 - "$UPGRADE_REPORT_JOURNAL" "$report_path" \
      "${AGENT_MODE:-classic}" "${1:-success}" "$UPGRADE_ROLLBACK_ID" \
      "$UPGRADE_VERSION_BEFORE" "$INSTALLER_VERSION" "${TARGET:-}" \
      "${EXTERNAL_RIG_DIR:-}" "$RIG_TRACKING" "${BACKUP_DIR:-}" \
      "${PREFLIGHT_SNAPSHOT_DIR:-}" "$metadata_dir" "${MANIFEST_FILE:-}" <<'PYEOF'
import json, os, shutil, sys, tempfile

(journal, report_path, mode, status, rollback_id, version_before,
 version_after, target, external_rig_dir, tracking, backup_root,
 snapshot_dir, metadata_dir, manifest_file) = sys.argv[1:15]

OPERATIONS = {"created", "modified", "deleted", "mode-only", "manifest-only"}
# "refresh" is not a change of its own. It corrects the after-state of a path
# this run already changed, for the post-copy substitution passes that rewrite
# a file after _upgrade_write() recorded it. A refresh for a path that was
# never changed is dropped: substitution on an already-substituted file is a
# no-op, and inventing a change with no backup would make rollback refuse it.
REFRESH = "refresh"


def sha256_of(path):
    import hashlib
    try:
        with open(path, "rb") as handle:
            return hashlib.sha256(handle.read()).hexdigest()
    except OSError:
        return None


def resolve_backup(path, expected_hash):
    """Re-point a backup recorded mid-transaction at its finalized location.

    Backups are written into <base>/.rig-backup/.in-progress/<rel> while the
    upgrade runs, and finish_upgrade_transaction() renames that directory to a
    timestamped one once the run completes. A report is a rollback contract, so
    a path that dangles the moment the run ends would be worse than useless.

    A single run can finalize several transactions against different bases, and
    a path backed up again in a later one holds POST-mutation content. Picking
    the newest directory that merely has the right name would therefore hand
    rollback the wrong bytes, so every candidate must hash to the pre-state
    this record captured. Content decides, not directory order.
    """
    def acceptable(candidate):
        if not candidate or not os.path.isfile(candidate):
            return False
        if not expected_hash:
            return False
        return sha256_of(candidate) == expected_hash

    if acceptable(path):
        return path
    marker = os.sep + ".in-progress" + os.sep
    if not path or marker not in path:
        return None
    head, _, tail = path.partition(marker)
    if backup_root:
        candidate = os.path.join(backup_root, tail)
        if acceptable(candidate):
            return candidate
    try:
        names = sorted(os.listdir(head), reverse=True)
    except OSError:
        return None
    for name in names:
        if name == ".in-progress":
            continue
        candidate = os.path.join(head, name, tail)
        if acceptable(candidate):
            return candidate
    return None


changes = []
with open(journal) as fh:
    for line in fh:
        line = line.rstrip("\n")
        if not line:
            continue
        fields = line.split("\x1e")
        if len(fields) < 10:
            continue
        (operation, base, rel, pre_hash, pre_mode, pre_type,
         post_hash, post_mode, post_type, backup_path) = fields[:10]
        if operation not in OPERATIONS and operation != REFRESH:
            continue
        entry = {
            "operation": operation,
            "storage_root": base,
            "path": rel,
            "before": {
                "hash": pre_hash or None,
                "mode": pre_mode or None,
                "type": pre_type or "absent",
            },
            "after": {
                "hash": post_hash or None,
                "mode": post_mode or None,
                "type": post_type or "absent",
            },
        }
        resolved_backup = resolve_backup(backup_path, pre_hash)
        if resolved_backup:
            entry["backup_path"] = resolved_backup
        elif entry["before"]["type"] == "absent":
            # Nothing existed to preserve. Stating that explicitly keeps
            # rollback from reading this as a *missing* backup: the correct
            # undo is to delete the created file, not to restore anything.
            entry["absent_before"] = True
        else:
            # Something existed but its backup cannot be located. Rollback must
            # refuse this path rather than silently skip it.
            entry["backup_missing"] = True
        changes.append(entry)

# Last write per path wins: a single run can legitimately touch a path more
# than once, and rollback cares about the net before/after, not each step.
collapsed = {}
for entry in changes:
    key = (entry["storage_root"], entry["path"])
    if key not in collapsed:
        if entry["operation"] == REFRESH:
            continue  # nothing this run changed; not a rollback candidate
        collapsed[key] = entry
        continue
    first = collapsed[key]
    if entry["operation"] == REFRESH:
        # Keep the original change, adopt only the corrected after-state.
        first["after"] = entry["after"]
        continue
    # A genuine second change to the same path this run: keep the earliest
    # before-state and its backup, and the latest after-state.
    entry["before"] = first["before"]
    # Re-derive the backup flags from the inherited before-state: the later
    # record carries no backup of its own, and leaving its own
    # absent_before/backup_missing set would contradict what it just inherited.
    entry.pop("absent_before", None)
    entry.pop("backup_missing", None)
    if "backup_path" in first:
        entry["backup_path"] = first["backup_path"]
    elif first.get("absent_before"):
        entry["absent_before"] = True
    elif first.get("backup_missing"):
        entry["backup_missing"] = True
    # A path created earlier in the run is still a creation overall, however
    # many times it was rewritten afterwards -- undoing it means deleting it.
    # But a path that was DELETED and then recreated nets out to a
    # modification: calling that "created" while it still carries the deleted
    # record's backup would tell rollback to delete a file it should restore.
    if first["operation"] == "created":
        entry["operation"] = "created"
    elif first["operation"] == "deleted" and entry["operation"] == "created":
        entry["operation"] = "modified"
    collapsed[key] = entry

# Drop no-op changes. A convergence whose merge result equals what was already
# on disk (base == incoming, so the user's version is simply kept) rewrites the
# file with identical bytes. Recording that as a change is misleading twice
# over: the report claims a file changed when it did not, and rollback would
# "restore" it on every run forever, since its post-state always matches.
collapsed = {
    key: entry for key, entry in collapsed.items()
    if not (
        entry["operation"] == "modified"
        and entry["before"]["hash"]
        and entry["before"]["hash"] == entry["after"]["hash"]
        and entry["before"].get("mode") == entry["after"].get("mode")
    )
}

if not collapsed:
    # Nothing actually changed, so there is nothing to roll back. Writing a
    # report anyway would drop a new file into the project on every no-op
    # upgrade — accumulating forever, and breaking the installer's own
    # idempotence contract ("a second consecutive upgrade makes no further
    # changes to the installed tree"). Exit 3 tells the caller to clean up.
    raise SystemExit(3)

target = os.path.realpath(target) if target else target
external_rig_dir = os.path.realpath(external_rig_dir) if external_rig_dir else external_rig_dir

# Park the POST-run manifest beside the pre-run pair in the same metadata
# snapshot. Rollback decides ownership from this snapshot, never from the live
# manifest, so a later edit cannot make an old path deletable. The pre-run
# manifest alone cannot say who owns a path this upgrade CREATED; the post-run
# one can (issue #1006).
post_manifest_candidates = []
if manifest_file:
    post_manifest_candidates.append(manifest_file + ".json")
if external_rig_dir:
    post_manifest_candidates.append(
        os.path.join(external_rig_dir, "memory", ".rig-manifest.json"))
if target:
    post_manifest_candidates.append(
        os.path.join(target, ".rig", "memory", ".rig-manifest.json"))
if metadata_dir and os.path.isdir(metadata_dir) and not os.path.islink(metadata_dir):
    for candidate in post_manifest_candidates:
        if os.path.isfile(candidate) and not os.path.islink(candidate):
            destination = os.path.join(metadata_dir, ".rig-manifest.after.json")
            try:
                shutil.copyfile(candidate, destination)
                os.chmod(destination, 0o600)
            except OSError:
                pass
            break

document = {
    "schema": "https://the-rig.dev/schemas/upgrade-report/v1",
    "schema_version": 1,
    "rollback_id": rollback_id,
    "mode": mode,
    "status": status,
    "tracking": tracking,
    "target": target,
    "rig_dir": external_rig_dir or None,
    "version": {"before": version_before or None, "after": version_after},
    "backup_root": backup_root or None,
    "preflight_snapshot": snapshot_dir or None,
    # Everything rollback needs to put the bookkeeping back exactly as it was.
    "metadata": {
        "snapshot_dir": metadata_dir or None,
        "manifest_file": manifest_file or None,
        "version_path": (
            os.path.join(external_rig_dir, "VERSION")
            if tracking in ("external", "stealth") and external_rig_dir
            else os.path.join(target, ".rig", "VERSION")
        ),
    },
    "changes": sorted(
        collapsed.values(), key=lambda e: (e["storage_root"], e["path"])
    ),
}

directory = os.path.dirname(os.path.abspath(report_path)) or "."
fd, temporary = tempfile.mkstemp(prefix=".rig-report.", dir=directory, text=True)
try:
    with os.fdopen(fd, "w") as fh:
        json.dump(document, fh, indent=2, sort_keys=True)
        fh.write("\n")
    os.chmod(temporary, 0o600)
    os.replace(temporary, report_path)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)
PYEOF
  report_status=$?
  set -e
  # Exit 3 is the deliberate "nothing changed, so no report" signal — not a
  # failure. Remove the metadata snapshot staged for a report that will not
  # exist, so a no-op upgrade leaves the tree byte-identical.
  if [[ "$report_status" -eq 3 ]]; then
    [[ -n "$metadata_dir" && -d "$metadata_dir" ]] && rm -rf "$metadata_dir"
    rmdir "$report_dir" 2>/dev/null || true
    return 0
  fi
  # A report that could not be written must never fail the upgrade that already
  # succeeded on disk; it just means no rollback candidate is offered.
  [[ "$report_status" -eq 0 ]] || { warn "Could not write the upgrade report."; return 0; }
  UPGRADE_REPORT_PATH="$report_path"
}

# Write the durable global-layer report for a completed upgrade-family run.
# A separate writer is required, not a preference: write_upgrade_report() is a
# project rollback contract whose every storage root must resolve under the
# project, and `rig upgrade rollback` refuses anything else. The 2026-12-10
# decision forbids one report from carrying both trust domains, so global
# mutations get this document in $HOME/.rig/upgrade-reports instead. The record
# format and the per-path collapse are shared semantics; the parse/collapse is
# duplicated rather than extracted so the project envelope stays frozen.
# Sets UPGRADE_GLOBAL_REPORT_PATH on success.
write_global_upgrade_report() {
  upgrade_report_enabled || return 0
  # A first global install has no prior manifest and no earlier state to return
  # to; begin_global_upgrade_report() already declined to open a journal, and
  # this repeats the check so a caller cannot force a report into existence.
  [[ "$UPGRADE_GLOBAL_HAD_PRIOR_MANIFEST" == true ]] || return 0
  [[ -n "$UPGRADE_GLOBAL_REPORT_JOURNAL" && -s "$UPGRADE_GLOBAL_REPORT_JOURNAL" ]] || return 0
  command -v python3 >/dev/null 2>&1 || return 0

  local report_dir report_path metadata_dir="" report_status origin_target selection=""
  if has_agent "$GLOBAL_AGENT" claude; then selection="claude"; fi
  if has_agent "$GLOBAL_AGENT" codex; then selection="${selection:+$selection,}codex"; fi
  origin_target="${TARGET:-$UPGRADE_GLOBAL_ORIGIN_TARGET}"
  report_dir="$(global_report_dir)"
  mkdir -p "$report_dir" 2>/dev/null || return 0
  # Global reports name every provider root, so the directory that holds them is
  # private to this user by construction, not by inheritance from the umask.
  chmod 700 "$report_dir" 2>/dev/null || true
  report_path="$report_dir/${BACKUP_TS}_$$.json"

  if [[ -n "$UPGRADE_GLOBAL_METADATA_SNAPSHOT" && -d "$UPGRADE_GLOBAL_METADATA_SNAPSHOT" ]]; then
    metadata_dir="$report_dir/${BACKUP_TS}_$$.metadata"
    if mkdir -p "$metadata_dir" 2>/dev/null; then
      cp -R "$UPGRADE_GLOBAL_METADATA_SNAPSHOT/." "$metadata_dir/" 2>/dev/null || true
      chmod 700 "$metadata_dir" 2>/dev/null || true
    else
      metadata_dir=""
    fi
  fi

  set +e
  python3 - "$UPGRADE_GLOBAL_REPORT_JOURNAL" "$report_path" \
      "${AGENT_MODE:-classic}" "${1:-success}" \
      "${UPGRADE_GLOBAL_ROLLBACK_ID:-${BACKUP_TS}_$$}" "$INSTALLER_VERSION" \
      "${RIG_TRACKING:-}" "$origin_target" "$UPGRADE_GLOBAL_ORIGIN_INVOCATION" \
      "${EXTERNAL_RIG_DIR:-}" "$selection" \
      "$CLAUDE_CONFIG_ROOT" "$GLOBAL_MANIFEST_FILE" "${GLOBAL_MANIFEST_FILE}.json" \
      "$UPGRADE_GLOBAL_MANIFEST_BEFORE_CLAUDE" "$(global_manifest_digest "${GLOBAL_MANIFEST_FILE}")" \
      "$UPGRADE_GLOBAL_MANIFEST_BEFORE_CLAUDE_META" "$(global_manifest_digest "${GLOBAL_MANIFEST_FILE}.json")" \
      "$CODEX_GLOBAL_ROOT" "$CODEX_INSTRUCTION_ROOT" \
      "$CODEX_GLOBAL_MANIFEST_FILE" "${CODEX_GLOBAL_MANIFEST_FILE}.json" \
      "$UPGRADE_GLOBAL_MANIFEST_BEFORE_CODEX" "$(global_manifest_digest "${CODEX_GLOBAL_MANIFEST_FILE}")" \
      "$UPGRADE_GLOBAL_MANIFEST_BEFORE_CODEX_META" "$(global_manifest_digest "${CODEX_GLOBAL_MANIFEST_FILE}.json")" \
      "$metadata_dir" <<'PYEOF'
import json, os, shutil, sys, tempfile

(journal, report_path, mode, status, rollback_id, version_after, tracking,
 origin_target, origin_invoked, origin_rig_dir, selection_raw,
 claude_root, claude_manifest, claude_manifest_meta,
 claude_before, claude_after, claude_meta_before, claude_meta_after,
 codex_root, codex_instruction_root, codex_manifest, codex_manifest_meta,
 codex_before, codex_after, codex_meta_before, codex_meta_after,
 metadata_dir) = sys.argv[1:28]

OPERATIONS = {"created", "modified", "deleted", "mode-only", "manifest-only"}
# A refresh corrects the after-state of a path this run already changed; it
# never invents a change of its own (same rule as the project writer).
REFRESH = "refresh"

selection = [item for item in selection_raw.split(",") if item]


def sha256_of(path):
    import hashlib
    try:
        with open(path, "rb") as handle:
            return hashlib.sha256(handle.read()).hexdigest()
    except OSError:
        return None


def resolve_backup(path, expected_hash):
    """Re-point an .in-progress backup at its finalized location.

    finalize_upgrade_layer() renames <base>/.rig-backup/.in-progress to a
    timestamped sibling before this report is written, so a recorded path that
    still says .in-progress would dangle. Content decides which candidate is
    right, never directory order: a later transaction against the same base
    holds POST-mutation bytes.
    """
    def acceptable(candidate):
        return bool(candidate) and bool(expected_hash) and os.path.isfile(candidate) \
            and sha256_of(candidate) == expected_hash

    if acceptable(path):
        return path
    marker = os.sep + ".in-progress" + os.sep
    if not path or marker not in path:
        return None
    head, _, tail = path.partition(marker)
    try:
        names = sorted(os.listdir(head), reverse=True)
    except OSError:
        return None
    for name in names:
        if name == ".in-progress":
            continue
        candidate = os.path.join(head, name, tail)
        if acceptable(candidate):
            return candidate
    return None


changes = []
with open(journal) as fh:
    for line in fh:
        line = line.rstrip("\n")
        if not line:
            continue
        fields = line.split("\x1e")
        if len(fields) < 11:
            continue
        (root, operation, base, rel, pre_hash, pre_mode, pre_type,
         post_hash, post_mode, post_type, backup_path) = fields[:11]
        absence_proof = fields[11] if len(fields) > 11 else ""
        if operation not in OPERATIONS and operation != REFRESH:
            continue
        entry = {
            "provider_root": root,
            "operation": operation,
            "storage_root": base,
            "path": rel,
            "before": {
                "hash": pre_hash or None,
                "mode": pre_mode or None,
                "type": pre_type or "absent",
            },
            "after": {
                "hash": post_hash or None,
                "mode": post_mode or None,
                "type": post_type or "absent",
            },
        }
        if absence_proof:
            entry["absence_proof"] = absence_proof
        resolved = resolve_backup(backup_path, pre_hash)
        if resolved:
            entry["backup_path"] = resolved
        elif entry["before"]["type"] == "absent":
            entry["absent_before"] = True
        else:
            entry["backup_missing"] = True
        changes.append(entry)

# Last write per path wins, first before-state and its backup are kept. Same
# contract as write_upgrade_report(); see its comments for each case.
collapsed = {}
for entry in changes:
    key = (entry["storage_root"], entry["path"])
    if key not in collapsed:
        if entry["operation"] == REFRESH:
            continue
        collapsed[key] = entry
        continue
    first = collapsed[key]
    if entry["operation"] == REFRESH:
        first["after"] = entry["after"]
        continue
    entry["before"] = first["before"]
    entry.pop("absent_before", None)
    entry.pop("backup_missing", None)
    if "backup_path" in first:
        entry["backup_path"] = first["backup_path"]
    elif first.get("absent_before"):
        entry["absent_before"] = True
    elif first.get("backup_missing"):
        entry["backup_missing"] = True
    if first["operation"] == "created":
        entry["operation"] = "created"
    elif first["operation"] == "deleted" and entry["operation"] == "created":
        entry["operation"] = "modified"
    if first.get("absence_proof"):
        entry["absence_proof"] = first["absence_proof"]
    collapsed[key] = entry

collapsed = {
    key: entry for key, entry in collapsed.items()
    if not (
        entry["operation"] == "modified"
        and entry["before"]["hash"]
        and entry["before"]["hash"] == entry["after"]["hash"]
        and entry["before"].get("mode") == entry["after"].get("mode")
    )
}

if not collapsed:
    # Nothing net changed, so there is nothing to roll back and no report to
    # offer. Exit 3 tells the caller to remove the staged metadata directory.
    raise SystemExit(3)


def recorded_version(root):
    """The version the previous run claimed for this root, from its pre-snapshot."""
    if not metadata_dir:
        return None
    path = os.path.join(metadata_dir, root, ".rig-global-manifest.json")
    try:
        with open(path) as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return None
    value = data.get("last_run_version")
    return value if isinstance(value, str) and value else None


version_before = recorded_version("claude") or recorded_version("codex")


def root_record(name, path, manifest, meta, before, after, meta_before,
                meta_after, extra=None):
    record = {
        "path": path or None,
        "selected": name in selection,
        "manifest": {
            "path": manifest or None,
            "metadata_path": meta or None,
            "before": before,
            "after": after,
            "metadata_before": meta_before,
            "metadata_after": meta_after,
        },
        "artifact_count": sum(
            1 for entry in collapsed.values() if entry["provider_root"] == name),
    }
    if extra:
        record.update(extra)
    # "changed" reports what the upgrade did, not what was selected: a selected
    # root whose files all converged is not a rollback candidate. The metadata
    # sidecar is excluded on purpose -- the deferred run stamp rewrites it for
    # every selected root, which would make "changed" true for a root this run
    # never touched.
    record["changed"] = bool(before != after or record["artifact_count"])
    return record


# Park the POST-run manifest pair beside the pre-run pair. Rollback decides
# ownership from this snapshot, never from a live manifest a later run rewrote.
if metadata_dir and os.path.isdir(metadata_dir) and not os.path.islink(metadata_dir):
    for name, manifest, meta in (("claude", claude_manifest, claude_manifest_meta),
                                 ("codex", codex_manifest, codex_manifest_meta)):
        target_dir = os.path.join(metadata_dir, name)
        try:
            os.makedirs(target_dir, exist_ok=True)
        except OSError:
            continue
        for source, filename in ((manifest, ".rig-global-manifest.after"),
                                 (meta, ".rig-global-manifest.after.json")):
            if source and os.path.isfile(source) and not os.path.islink(source):
                destination = os.path.join(target_dir, filename)
                try:
                    shutil.copyfile(source, destination)
                    os.chmod(destination, 0o600)
                except OSError:
                    pass

document = {
    "schema": "https://the-rig.dev/schemas/upgrade-report/v1",
    "schema_version": 1,
    "layer": "global",
    "rollback_id": rollback_id,
    "mode": mode,
    "status": status,
    "tracking": tracking or None,
    "origin_project": {
        "target": origin_target or None,
        "invoked_from": origin_invoked or None,
        "rig_dir": origin_rig_dir or None,
    },
    "provider_selection": selection,
    "version": {"before": version_before, "after": version_after},
    "roots": {
        "claude": root_record(
            "claude", claude_root, claude_manifest, claude_manifest_meta,
            claude_before, claude_after, claude_meta_before, claude_meta_after),
        "codex": root_record(
            "codex", codex_root, codex_manifest, codex_manifest_meta,
            codex_before, codex_after, codex_meta_before, codex_meta_after,
            {"instruction_root": codex_instruction_root or None}),
    },
    "metadata": {"snapshot_dir": metadata_dir or None},
    # Stated explicitly so a restore executor refuses to guess: these are layer
    # bookkeeping files the global layer writes outside the artifact journal.
    "coverage": {
        "artifact_roots": ["claude", "codex"],
        "excluded_global_bookkeeping": [
            ".rig/install-targets.json",
            "claude/.rig-state.json",
            "codex/.rig-state.json",
        ],
        "note": "Written after this report's artifact journal closed; a restore must treat them as out of scope for this report.",
    },
    "changes": sorted(
        collapsed.values(), key=lambda e: (e["storage_root"], e["path"])
    ),
}

directory = os.path.dirname(os.path.abspath(report_path)) or "."
fd, temporary = tempfile.mkstemp(prefix=".rig-global-report.", dir=directory, text=True)
try:
    with os.fdopen(fd, "w") as fh:
        json.dump(document, fh, indent=2, sort_keys=True)
        fh.write("\n")
    os.chmod(temporary, 0o600)
    os.replace(temporary, report_path)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)
PYEOF
  report_status=$?
  set -e
  if [[ "$report_status" -eq 3 ]]; then
    [[ -n "$metadata_dir" && -d "$metadata_dir" ]] && rm -rf "$metadata_dir"
    rmdir "$report_dir" 2>/dev/null || true
    return 0
  fi
  # A report that could not be written must never fail a global upgrade that
  # already succeeded on disk; it means no global rollback candidate is offered.
  [[ "$report_status" -eq 0 ]] || { warn "Could not write the global upgrade report."; return 0; }
  UPGRADE_GLOBAL_REPORT_PATH="$report_path"
}

# Upgrade transactions deliberately contain only operation types and relative
# paths. They are local recovery metadata, never copied to reports or printed
# with file contents. A fixed in-progress directory makes an interrupted run
# discoverable on the next invocation; successful runs are renamed to the
# timestamped backup directory below.
journal_append() {
  local operation="$1" rel="$2" evidence="${3:-}" tmp
  [[ -n "$UPGRADE_JOURNAL" ]] || return 0
  tmp="$(mktemp "${UPGRADE_JOURNAL}.tmp.XXXXXX")"
  if [[ -f "$UPGRADE_JOURNAL" ]]; then cat "$UPGRADE_JOURNAL" > "$tmp"; fi
  if [[ -n "$evidence" ]]; then
    printf '%s\t%s\t%s\n' "$operation" "$rel" "$evidence" >> "$tmp"
  else
    printf '%s\t%s\n' "$operation" "$rel" >> "$tmp"
  fi
  mv "$tmp" "$UPGRADE_JOURNAL"
}

init_backup_dir() {
  local base="$1"
  if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
    if [[ "$UPGRADE_TRANSACTION_ACTIVE" == true && "$UPGRADE_TRANSACTION_BASE" == "$base" ]]; then
      return
    fi
    if [[ "$UPGRADE_LAYER_STARTED" != true ]]; then
      if [[ "$UPGRADE_LAYER" == global ]]; then
        UPGRADE_LAYER_RECORD="$HOME/.rig-backup/.layer-in-progress"
      else
        UPGRADE_LAYER_RECORD="$TARGET/.rig-backup/.layer-in-progress"
      fi
      mkdir -p "$(dirname "$UPGRADE_LAYER_RECORD")" || return 1
      python3 "$SCRIPT_DIR/installer/upgrade-journal.py" begin "$UPGRADE_LAYER_RECORD" \
        --rollback-id "${BACKUP_TS}_$$" || return 1
      UPGRADE_LAYER_STARTED=true
    fi
    BACKUP_DIR="${base}/.rig-backup/.in-progress"
    UPGRADE_JOURNAL="$BACKUP_DIR/.journal"
    if [[ ! -e "$BACKUP_DIR" ]]; then
      if ! mkdir -p "$BACKUP_DIR" || ! : > "$UPGRADE_JOURNAL"; then
        error "Could not initialize the upgrade journal: $UPGRADE_JOURNAL"
        return 1
      fi
    elif [[ -L "$BACKUP_DIR" || ! -f "$UPGRADE_JOURNAL" || -L "$UPGRADE_JOURNAL" ]]; then
      error "Unsafe upgrade transaction: $BACKUP_DIR"
      return 1
    fi
    # Register only after the per-base transaction directory and journal are
    # usable. Otherwise a permission failure leaves a base in the layer
    # decision with no recoverable transaction, masking the original
    # backup-failed result as an unsafe recovery error on the next pass.
    python3 "$SCRIPT_DIR/installer/upgrade-journal.py" register "$UPGRADE_LAYER_RECORD" "$base" || return 1
    UPGRADE_TRANSACTION_ACTIVE=true
    UPGRADE_TRANSACTION_BASE="$base"
    return
  fi
  if [[ ( "$RIG_TRACKING" == "stealth" || "$RIG_TRACKING" == "external" ) && -n "$EXTERNAL_RIG_DIR" ]]; then
    BACKUP_DIR="${EXTERNAL_RIG_DIR}/backups/${BACKUP_TS}"
  else
    BACKUP_DIR="${base}/.rig-backup/${BACKUP_TS}"
  fi
  if ! mkdir -p "$BACKUP_DIR"; then
    error "Could not create the backup directory: $BACKUP_DIR"
    return 1
  fi
}

# Issue #855: a backup is the rollback contract for the write it precedes. A
# failed backup must stop that write instead of printing an error and
# continuing. These call sites are frequently reached from an `if` condition
# (guard_destination_before_write), where `set -e` is suspended by design, so
# each caller checks the status explicitly; the run-level count also forces a
# non-zero exit and a review-required result at the end.
BACKUP_FAILURE_COUNT=0
BACKUP_FAILED_PATHS=()

note_backup_failure() {
  local source="$1" backup_destination="$2" reason="${3:-unknown reason}"
  local seen already=false
  for seen in ${BACKUP_FAILED_PATHS[@]+"${BACKUP_FAILED_PATHS[@]}"}; do
    [[ "$seen" == "$source" ]] && already=true
  done
  if [[ "$already" != true ]]; then
    BACKUP_FAILED_PATHS[${#BACKUP_FAILED_PATHS[@]}]="$source"
  fi
  BACKUP_FAILURE_COUNT=$((BACKUP_FAILURE_COUNT + 1))
  error "Refusing to overwrite ${source}: could not create its backup at ${backup_destination} (${reason})."
}

backup_file() {
  local src="$1"
  local base="$2"
  # agent-plan: classification only, never write a backup.
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  if [[ -z "$BACKUP_DIR" || "$UPGRADE_TRANSACTION_BASE" != "$base" ]]; then
    if ! init_backup_dir "$base"; then
      note_backup_failure "$src" "${BACKUP_DIR:-$base/.rig-backup}" "backup directory could not be created"
      return 1
    fi
  fi
  local rel="${src#"$base"/}"
  local dest="${BACKUP_DIR}/${rel}" err
  # A single run can route the same destination through more than one
  # direct-writer mutation (e.g. CLAUDE.md: [Project Name] substitution,
  # then _subst_base_branch(), then the external/stealth @.rig/ rewrite).
  # BACKUP_TS is fixed for the whole run, so $dest is the same path across
  # every such call for a given destination -- if it already exists, an
  # earlier call this run already captured the file's true pre-run state;
  # a later call backing up again would silently overwrite that with this
  # run's own intermediate, already-mutated content instead (issue #482
  # review, filed as #491).
  [[ -e "$dest" ]] && return 0
  if ! err="$(mkdir -p "$(dirname "$dest")" 2>&1)"; then
    note_backup_failure "$src" "$dest" "${err:-mkdir failed}"
    return 1
  fi
  if ! err="$(cp "$src" "$dest" 2>&1)"; then
    rm -f "$dest"
    note_backup_failure "$src" "$dest" "${err:-cp failed}"
    return 1
  fi
  if ! journal_append backup "$rel"; then
    rm -f "$dest"
    note_backup_failure "$src" "$dest" "could not record the backup in the upgrade journal"
    return 1
  fi
}


# ── UNCONDITIONAL BACKUP-BEFORE-WRITE (issue #470) ────────────────────────────
# Every collision-path write that could overwrite an existing file MUST go
# through this function instead of calling `cp` directly. Backing up used to
# be a per-branch responsibility — each classification branch independently
# decided whether a backup was needed before its own `cp` call. That pattern
# is exactly what let a real historical bug (see docs/lessons-learned.md #14)
# silently destroy user-owned CLAUDE.md/PROJECT_BRIEF.md content with no
# recovery path: a classification branch wrongly concluded no backup was
# needed. This function makes "back up first" a structural invariant no
# classification branch can bypass, regardless of which strategy or code path
# led here — init_backup_dir() already branches correctly per
# $COLLISION_STRATEGY (transactional .in-progress dir for `upgrade`, a plain
# timestamped dir for every other strategy), so calling backup_file()
# unconditionally here is safe for all of them.
_upgrade_write() {
  local src="$1" dest="$2" base="$3"
  # agent-plan: classification only, never write or back up.
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  # Capture pre-state before anything mutates it. Every upgrade write funnels
  # through here, so this is the one place that sees both sides of a change
  # (issue #562).
  local _rep_rel="" _rep_pre_hash="" _rep_pre_mode="" _rep_pre_type="" _rep_backup=""
  snapshot_upgrade_metadata
  if upgrade_report_enabled && [[ -n "$base" && "$dest" == "$base"/* ]]; then
    _rep_rel="${dest#"$base"/}"
    _rep_pre_type="$(upgrade_path_type "$dest")"
    if [[ "$_rep_pre_type" == file ]]; then
      _rep_pre_hash="$(sha256_file "$dest")"
      _rep_pre_mode="$(manifest_artifact_mode "$dest")"
    fi
  fi
  if [[ ( -e "$dest" || -L "$dest" ) && -n "$base" ]]; then
    if ! backup_file "$dest" "$base"; then
      record_upgrade_result skipped-backup-failed "${_rep_rel:-${dest#"$base"/}}"
      return 1
    fi
    [[ -n "$_rep_rel" && -n "$BACKUP_DIR" && -f "$BACKUP_DIR/$_rep_rel" ]] &&
      _rep_backup="$BACKUP_DIR/$_rep_rel"
  fi
  cp "$src" "$dest"
  if [[ -n "$_rep_rel" ]]; then
    local _rep_op="modified"
    [[ "$_rep_pre_type" == absent ]] && _rep_op="created"
    record_report_artifact "$_rep_op" "$base" "$_rep_rel" \
      "$_rep_pre_hash" "$_rep_pre_mode" "$_rep_pre_type" \
      "$(sha256_file "$dest")" "$(manifest_artifact_mode "$dest")" "file" \
      "$_rep_backup"
  fi
  # See _RUN_WRITTEN_DESTINATIONS above guard_destination_before_write():
  # a later guard call reaching this same destination this run must know
  # it was just written, not genuinely pre-existing (issue #493).
  mark_written_this_run "$dest"
}

DIRECT_REPORT_BASE=""
DIRECT_REPORT_DEST=""
DIRECT_REPORT_REL=""
DIRECT_REPORT_PRE_HASH=""
DIRECT_REPORT_PRE_MODE=""
DIRECT_REPORT_PRE_TYPE=""
DIRECT_REPORT_PRE_ABSENT_PROOF=""

begin_direct_writer_report() {
  local base="$1" dest="$2" rel="$3"
  DIRECT_REPORT_BASE=""
  DIRECT_REPORT_DEST=""
  DIRECT_REPORT_REL=""
  DIRECT_REPORT_PRE_HASH=""
  DIRECT_REPORT_PRE_MODE=""
  DIRECT_REPORT_PRE_TYPE=""
  DIRECT_REPORT_PRE_ABSENT_PROOF=""
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  if upgrade_report_enabled && [[ -n "$base" && "$dest" == "$base"/* ]]; then
    snapshot_upgrade_metadata
    DIRECT_REPORT_BASE="$base"
    DIRECT_REPORT_DEST="$dest"
    DIRECT_REPORT_REL="$rel"
    DIRECT_REPORT_PRE_TYPE="$(upgrade_path_type "$dest")"
    if [[ "$DIRECT_REPORT_PRE_TYPE" == file ]]; then
      DIRECT_REPORT_PRE_HASH="$(sha256_file "$dest")"
      DIRECT_REPORT_PRE_MODE="$(manifest_artifact_mode "$dest")"
    elif [[ "$DIRECT_REPORT_PRE_TYPE" == absent ]]; then
      # upgrade_path_type() just inspected the path; carry that inspection
      # as the verified-absence proof for global rollback deletion.
      DIRECT_REPORT_PRE_ABSENT_PROOF="lstat"
    fi
  fi
}

finish_direct_writer_report() {
  [[ -n "$DIRECT_REPORT_REL" ]] || return 0
  local post_type post_hash="" post_mode="" operation="modified" backup_path=""
  local absence_proof=""
  post_type="$(upgrade_path_type "$DIRECT_REPORT_DEST")"
  if [[ "$post_type" == file ]]; then
    post_hash="$(sha256_file "$DIRECT_REPORT_DEST")"
    post_mode="$(manifest_artifact_mode "$DIRECT_REPORT_DEST")"
  fi
  if [[ "$DIRECT_REPORT_PRE_TYPE" == absent ]]; then
    operation="created"
    absence_proof="$DIRECT_REPORT_PRE_ABSENT_PROOF"
  fi
  if [[ "$DIRECT_REPORT_PRE_TYPE" == file && -n "$BACKUP_DIR" &&
        -f "$BACKUP_DIR/$DIRECT_REPORT_REL" ]]; then
    backup_path="$BACKUP_DIR/$DIRECT_REPORT_REL"
  fi
  record_report_artifact "$operation" "$DIRECT_REPORT_BASE" "$DIRECT_REPORT_REL" \
    "$DIRECT_REPORT_PRE_HASH" "$DIRECT_REPORT_PRE_MODE" "$DIRECT_REPORT_PRE_TYPE" \
    "$post_hash" "$post_mode" "$post_type" "$backup_path" "$absence_proof"
}

record_created() {
  local base="$1" destination="$2"
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  # agent-plan: classification only, never write the transaction journal.
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  journal_append created "${destination#"$base"/}"
}

ensure_upgrade_transaction() {
  local base="$1"
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  # agent-plan: classification only, never open a transaction/backup dir.
  [[ "$AGENT_DRY_RUN" == true ]] && return 0
  init_backup_dir "$base"
}

finish_upgrade_transaction() {
  # The layer coordinator retains every base until one durable decision is
  # recorded. Calls inside a layer only release the old single-base pointer.
  [[ "$UPGRADE_LAYER_STARTED" == true ]] && return 0
  [[ "$UPGRADE_TRANSACTION_ACTIVE" == true && -n "$BACKUP_DIR" ]] || return 0
  local final_dir final_parent suffix=0
  final_parent="$(dirname "$BACKUP_DIR")"
  final_dir="${final_parent}/${BACKUP_TS}_$$"
  # A single run can open and finalize more than one transaction against the
  # same base — init_backup_dir() above auto-finalizes and reopens whenever
  # ensure_upgrade_transaction()/backup_file() is called with a different
  # base than the currently active one (direct-writer mutations at several
  # points in the project layer legitimately alternate between $TARGET and
  # an external .rig/ root). BACKUP_TS and $$ are fixed for the whole run,
  # so a base revisited later would otherwise compute the exact same
  # final_dir as an earlier, already-finalized transaction; `mv` onto an
  # existing directory nests the new transaction's contents one level deep
  # (final_dir/.in-progress/…) instead of merging them at the top level,
  # silently scrambling the backup layout. Disambiguate with a counter
  # suffix so every finalized transaction directory is unique.
  while [[ -e "$final_dir" ]]; do
    suffix=$((suffix + 1))
    final_dir="${final_parent}/${BACKUP_TS}_${$}_${suffix}"
  done
  # A completed transaction remains as a recoverable backup, but no longer
  # looks interrupted to the next invocation.
  mv "$BACKUP_DIR" "$final_dir"
  BACKUP_DIR="$final_dir"
  UPGRADE_JOURNAL=""
  UPGRADE_TRANSACTION_ACTIVE=false
  UPGRADE_TRANSACTION_BASE=""
}

finalize_upgrade_layer() {
  [[ "$UPGRADE_LAYER_STARTED" == true ]] || return 0
  local final_backup=""
  if [[ -n "$UPGRADE_TRANSACTION_BASE" ]]; then
    final_backup="$(python3 "$SCRIPT_DIR/installer/upgrade-journal.py" \
      final-path "$UPGRADE_LAYER_RECORD" "$UPGRADE_TRANSACTION_BASE")" || return 2
  fi
  python3 "$SCRIPT_DIR/installer/upgrade-journal.py" commit "$UPGRADE_LAYER_RECORD" || return 2
  python3 "$SCRIPT_DIR/installer/upgrade-journal.py" verify "$UPGRADE_LAYER_RECORD" || return 2
  python3 "$SCRIPT_DIR/installer/upgrade-journal.py" finalize "$UPGRADE_LAYER_RECORD" || return 2
  UPGRADE_LAYER_STARTED=false
  UPGRADE_TRANSACTION_ACTIVE=false
  UPGRADE_TRANSACTION_BASE=""
  UPGRADE_JOURNAL=""
  BACKUP_DIR="$final_backup"
}

# ── PRE-FLIGHT SNAPSHOT (issue #472) ──────────────────────────────────────────
# Independent of and prior to the per-file backup_file()/_upgrade_write()
# mechanism above, which only ever backs up a file the copy loop actually
# decides to touch: takes one recursive "before" snapshot of the target
# project's Rig/provider footprint into its timestamped location. Capture
# logs are excluded, while the remaining tree can be diffed regardless of
# what the copy loop touches. Runs once per real upgrade-family invocation, before
# any project-layer write begins. agent-plan (AGENT_DRY_RUN=true) mutates
# nothing, so there is nothing to protect and no snapshot is taken.
PREFLIGHT_SNAPSHOT_DIR=""
# Capture logs are generated evidence, not installer inputs. Copy the rest of
# Rig's memory into a preflight snapshot without first copying large logs and
# deleting the duplicate. The source captures directory is never changed.
preflight_copy_rig_memory() {
  local src="$1" dst="$2" entry name mode
  mkdir -p "$dst" || return 1
  while IFS= read -r -d '' entry; do
    name="${entry##*/}"
    [[ "$name" == captures && -d "$entry" && ! -L "$entry" ]] && continue
    cp -R "$entry" "$dst/$name" || return 1
  done < <(find "$src" -mindepth 1 -maxdepth 1 -print0)
  mode="$(stat -c '%a' "$src" 2>/dev/null || stat -f '%Lp' "$src" 2>/dev/null)" || return 1
  chmod "$mode" "$dst" || return 1
}

preflight_copy_rig_tree() {
  local src="$1" dst="$2" skip_internal="$3" entry name mode
  mkdir -p "$dst" || return 1
  while IFS= read -r -d '' entry; do
    name="${entry##*/}"
    if [[ "$skip_internal" == true ]]; then
      case "$name" in backups|preflight-snapshots|.rig-backup) continue ;; esac
    fi
    if [[ "$name" == memory && -d "$entry" && ! -L "$entry" ]]; then
      preflight_copy_rig_memory "$entry" "$dst/memory" || return 1
    else
      cp -R "$entry" "$dst/$name" || return 1
    fi
  done < <(find "$src" -mindepth 1 -maxdepth 1 -print0)
  mode="$(stat -c '%a' "$src" 2>/dev/null || stat -f '%Lp' "$src" 2>/dev/null)" || return 1
  chmod "$mode" "$dst" || return 1
}

preflight_snapshot_project() {
  local base="$1"
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  [[ "$AGENT_DRY_RUN" == true ]] && return 0

  local snap_root
  if [[ ( "$RIG_TRACKING" == "stealth" || "$RIG_TRACKING" == "external" ) && -n "$EXTERNAL_RIG_DIR" ]]; then
    snap_root="${EXTERNAL_RIG_DIR}/preflight-snapshots"
  else
    snap_root="${base}/.rig-backup/preflight-snapshots"
  fi

  # Retention: keep the 5 most recent snapshots, pruning the oldest before
  # adding a new one. Scoped only to preflight-snapshots/ — independent of
  # the separately-accumulating per-file .rig-backup/<ts>_$$ dirs above,
  # which have no retention policy of their own (out of scope for #472).
  # Snapshot dirs are always our own "<timestamp>_<pid>" names (no spaces,
  # no newlines), so plain lexicographic `sort` on one-per-line output is
  # safe here without needing NUL-delimited find/sort (sort -z is GNU-only
  # and unavailable on macOS's BSD sort).
  if [[ -d "$snap_root" ]]; then
    local -a existing=()
    while IFS= read -r entry; do existing+=("$entry"); done < <(find "$snap_root" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort)
    local keep=4 count="${#existing[@]}" i
    if (( count > keep )); then
      for (( i = 0; i < count - keep; i++ )); do
        rm -rf "${existing[$i]}" || { error "Cannot prune old pre-flight snapshot: ${existing[$i]}"; exit 1; }
      done
    fi
  fi

  local snap_dir="${snap_root}/${BACKUP_TS}_$$"
  mkdir -p "$snap_dir" || { error "Cannot create pre-flight snapshot directory: $snap_dir"; exit 1; }

  local -a rel_paths=(
    "CLAUDE.md" "PROJECT_BRIEF.md" ".claude" ".agents" ".codex" ".opencode" ".mcp.json"
    ".playwright-mcp" ".github" ".gitleaks.toml" "docs/INDEX.md" "docs/features/README.md"
    ".husky" ".rigpath" "bin/rig" "bin/rig-path.py" "bin/rig-session-name.py" "bin/rig-watch-board.py" "bin/rig-session-resolve.py" "bin/rig-session-index.py" "bin/rig-session-archive.py" "bin/rig-session-reap.py" "bin/rig_project_roots.py" "bin/rig-snapshot.py" "bin/rig-tracker-config.py" "bin/rig-config" ".git/hooks" "bin/rig-capture"
  )
  # REVIEW.md is opt-in and user-owned, so the coarse touch-set parity list
  # above stays unchanged; capture an existing copy so upgrade rollback and
  # snapshots include a seeded or pre-existing review policy.
  if [[ -e "$base/REVIEW.md" || -L "$base/REVIEW.md" ]]; then
    rel_paths+=("REVIEW.md")
  fi
  # Tracked .rig/ lives at $base/.rig for repo/exclude tracking, so it's just
  # another base-relative path. external/stealth tracking is handled below —
  # $EXTERNAL_RIG_DIR lives outside $base entirely.
  [[ "$RIG_TRACKING" == "repo" || "$RIG_TRACKING" == "exclude" ]] && rel_paths+=(".rig")

  local rel src dst
  for rel in "${rel_paths[@]}"; do
    src="${base}/${rel}"
    [[ -e "$src" || -L "$src" ]] || continue
    dst="${snap_dir}/${rel}"
    mkdir -p "$(dirname "$dst")" || { error "Cannot create pre-flight snapshot directory: $(dirname "$dst")"; exit 1; }
    if [[ "$rel" == .rig && -d "$src" && ! -L "$src" ]]; then
      preflight_copy_rig_tree "$src" "$dst" false || { error "Pre-flight snapshot failed copying $src"; exit 1; }
    else
      cp -R "$src" "$dst" 2>/dev/null || { error "Pre-flight snapshot failed copying $src"; exit 1; }
    fi
  done

  # External/stealth .rig/ lives outside $base entirely, at $EXTERNAL_RIG_DIR
  # — which, in this mode, is also this snapshot's own ancestor directory
  # (preflight-snapshots/, backups/, and .rig-backup/ all live inside it;
  # tracked-mode .rig/ never includes .rig-backup/ in the first place, since
  # that lives as a sibling of $base/.rig, not inside it — excluding it here
  # too keeps both tracking modes' snapshot contents consistent). Copy real
  # contents in under snap_dir/.rig, skipping all three so the snapshot never
  # recurses into the snapshot/backup mechanism itself or balloons in size by
  # re-embedding the separately-accumulating, retention-less per-file
  # backup/transaction history on every run. Capture logs are omitted by the
  # same helper used for in-repo .rig/; their originals remain in Rig memory.
  if [[ ( "$RIG_TRACKING" == "stealth" || "$RIG_TRACKING" == "external" ) && -n "$EXTERNAL_RIG_DIR" && -d "$EXTERNAL_RIG_DIR" ]]; then
    preflight_copy_rig_tree "$EXTERNAL_RIG_DIR" "${snap_dir}/.rig" true || {
      error "Pre-flight snapshot failed copying $EXTERNAL_RIG_DIR"
      exit 1
    }
  fi

  # Deliberately left for a future consumer (issue #473's post-upgrade
  # doctor validation is expected to diff this snapshot against
  # post-upgrade state) -- not read anywhere else in this change.
  PREFLIGHT_SNAPSHOT_DIR="$snap_dir"
  info "Pre-flight snapshot: $snap_dir"
}

# ── BREAKING CHANGE CHECK ─────────────────────────────────────────────────────
# Print any "### Changed — BREAKING" bullets from CHANGELOG sections that are
# newer than $current_version, then prompt the user to confirm before continuing.
# Silent (returns 0) when: version is unknown, changelog missing, or no breaking
# changes exist in the upgrade range.
_show_breaking_changes() {
  local current_version="$1"
  local changelog="$2"

  [[ "$current_version" == "unknown" ]] && return 0
  [[ -f "$changelog" ]] || return 0

  local breaking_lines
  breaking_lines=$(awk -v ver="$current_version" '
    BEGIN { stop=0; in_breaking=0 }
    /^## \[/ {
      if (index($0, "[" ver "]") > 0) { stop=1 }
      in_breaking=0
    }
    stop { next }
    /^### .*BREAKING/ { in_breaking=1; next }
    /^### / { in_breaking=0 }
    in_breaking && /^- / { print; next }
    # A continuation line runs until the next "### " header, with no
    # blank-line boundary of its own (issue #481 fixed the common case:
    # a 2-space-indented wrapped bullet, matching every real entry in this
    # CHANGELOG.md as of this fix). An indented aside placed after a blank
    # line inside the same BREAKING section, before the next header, would
    # still be swept into the preceding bullet output -- not a known case
    # in this file today, but worth knowing if the format ever grows one.
    in_breaking && /^  / { print }
  ' "$changelog")

  [[ -n "$breaking_lines" ]] || return 0

  blank
  warn "Breaking changes since v${current_version} — review before upgrading:"
  blank
  # warn()/blank() above already self-gate on AGENT_MODE, but this raw echo
  # loop printing each CHANGELOG bullet did not (issue #475) -- reachable by
  # any agent-plan/agent-upgrade run against a project whose installed
  # version has a BREAKING changelog entry ahead of it, violating the
  # documented "exactly one JSON document on stdout" contract those modes
  # rely on. The Rig's own CHANGELOG.md has a real BREAKING section under
  # [1.18.0], so this was concretely reachable, not just theoretical.
  if [[ -z "$AGENT_MODE" ]]; then
    while IFS= read -r line; do
      echo "  $line"
    done <<< "$breaking_lines"
  fi
  blank
  if installer_interactive; then
    if ! confirm "Continue upgrade with the above breaking changes?" "y"; then
      info "Upgrade cancelled. No files were modified."
      exit 0
    fi
  else
    # Issue #880: do not ask a question the caller did not ask to be asked.
    # "Continue" is the documented default (and already what piped/CI stdin
    # takes); say so instead of silently landing on it.
    info "Continuing past the breaking changes above (non-interactive default: continue)."
  fi
  blank
}

# ── SMART MERGE: .claude/settings.json ───────────────────────────────────────
# Merges The Rig's hooks into an existing settings.json without duplicating
# any hook that already has the same command string.
# Requires Python 3 (guaranteed on macOS/Linux).
merge_settings_json() {
  local existing="$1"   # path to the existing settings.json
  local incoming="$2"   # path to The Rig's settings.json (with [REPO_ROOT] already substituted)
  local output="$3"     # where to write the merged result
  local project_root="$4"  # same lexical absolute root used to render incoming

  if ! command -v python3 >/dev/null 2>&1; then
    warn "python3 not found — cannot merge settings.json. Skipping."
    return 1
  fi

  python3 - "$existing" "$incoming" "$output" "$project_root" << 'PYEOF'
import json, pathlib, shlex, sys

existing_path, incoming_path, output_path, project_root = sys.argv[1:]

with open(existing_path) as f:
    existing = json.load(f)
with open(incoming_path) as f:
    incoming = json.load(f)

existing.setdefault("hooks", {})

# Earlier installers wrote unquoted project paths into Rig-owned hook commands.
# A project path containing '&' also left a literal [REPO_ROOT] fragment after
# sed replacement. Remove only those stale Rig command registrations; retain
# unrelated user hooks and let the merge add the canonical quoted command.
for event, incoming_entries in incoming.get("hooks", {}).items():
    canonical = {
        h.get("command", "")
        for entry in incoming_entries for h in entry.get("hooks", [])
    }
    legacy = set()
    for command in canonical:
        try:
            argv = shlex.split(command)
        except ValueError:
            continue
        if len(argv) != 2 or argv[0] != "bash":
            continue
        hook_path = pathlib.Path(argv[1])
        if hook_path.parent != pathlib.Path(project_root) / ".claude" / "hooks":
            continue
        suffix = "/.claude/hooks/" + hook_path.name
        raw = "bash " + project_root + suffix
        corrupted = "bash " + project_root.replace("&", "[REPO_ROOT]") + suffix
        legacy.update((raw, corrupted, corrupted.replace("[REPO_ROOT]", shlex.quote(project_root))))
    kept_entries = []
    for entry in existing.get("hooks", {}).get(event, []):
        kept = []
        for hook in entry.get("hooks", []):
            command = hook.get("command", "")
            if command in legacy and command not in canonical:
                continue
            kept.append(hook)
        if kept:
            entry["hooks"] = kept
            kept_entries.append(entry)
    if event in existing["hooks"]:
        existing["hooks"][event] = kept_entries

# Remove hook entries for scripts that have been removed from the template.
# When a script is merged into another (e.g. session-end.sh → stop.sh), any
# existing installations still reference the old script. Strip those entries
# before adding the new ones so the installed settings.json stays clean.
_stale_scripts = ["session-end.sh"]
for event in list(existing.get("hooks", {}).keys()):
    existing["hooks"][event] = [
        entry for entry in existing["hooks"][event]
        if not any(
            any(sc in h.get("command", "") for sc in _stale_scripts)
            for h in entry.get("hooks", [])
        )
    ]
    if not existing["hooks"][event]:
        del existing["hooks"][event]

for event, incoming_hooks in incoming.get("hooks", {}).items():
    existing.setdefault("hooks", {}).setdefault(event, [])
    # Collect the command strings already registered for this event
    existing_commands = set()
    for entry in existing["hooks"][event]:
        for h in entry.get("hooks", []):
            cmd = h.get("command", "")
            if cmd:
                existing_commands.add(cmd)  # rig-debug-ok
    # Append incoming hooks whose command isn't already present
    for entry in incoming_hooks:
        for h in entry.get("hooks", []):
            cmd = h.get("command", "")
            if cmd not in existing_commands:
                existing["hooks"][event].append(entry)
                existing_commands.add(cmd)  # rig-debug-ok
                break  # each entry is a unit; add it once

# Migrate the two legacy Rig-owned /tmp grants. Match exact strings so user
# permissions and similar-looking Write patterns remain untouched. If the Edit
# replacement is already present, remove only the obsolete Write entry.
legacy_allow_replacements = {
    "Write(/tmp/*.md)": "Edit(/tmp/*.md)",
    "Write(/tmp/*.txt)": "Edit(/tmp/*.txt)",
}
existing_permissions = existing.get("permissions", {})
existing_allow = existing_permissions.get("allow", []) or []
existing_allow_values = set(existing_allow)
migrated_allow = []
for pattern in existing_allow:
    replacement = legacy_allow_replacements.get(pattern)
    if replacement:
        if replacement not in existing_allow_values and replacement not in migrated_allow:
            migrated_allow.append(replacement)
    else:
        migrated_allow.append(pattern)
if migrated_allow != existing_allow:
    existing.setdefault("permissions", {})["allow"] = migrated_allow

# Merge permissions.allow (dedup by pattern string)
incoming_allow = incoming.get("permissions", {}).get("allow", [])
if incoming_allow:
    existing_allow = existing.get("permissions", {}).get("allow", []) or []
    existing_allow_set = set(existing_allow)
    new_patterns = [p for p in incoming_allow if p not in existing_allow_set]
    if new_patterns:
        existing.setdefault("permissions", {}).setdefault("allow", []).extend(new_patterns)

# Merge permissions.deny (dedup by pattern string)
incoming_deny = incoming.get("permissions", {}).get("deny", [])
if incoming_deny:
    existing_deny = existing.get("permissions", {}).get("deny", []) or []
    existing_deny_set = set(existing_deny)
    new_deny = [p for p in incoming_deny if p not in existing_deny_set]
    if new_deny:
        existing.setdefault("permissions", {}).setdefault("deny", []).extend(new_deny)

with open(output_path, "w") as f:
    json.dump(existing, f, indent=2)
    f.write("\n")
PYEOF
}

# ── COPY FILE (respects collision strategy) ───────────────────────────────────
# copy_file <src> <dest> [base_dir] [rel]
#
# base_dir  used for backup paths in overwrite/upgrade mode
# rel       relative path of this file (e.g. ".claude/hooks/pre-tool.sh")
#           used for manifest tracking and is_rig_owned() classification
copy_file() {
  local src="$1"
  local dest="$2"
  local base="${3:-}"
  local rel="${4:-}"
  local dir destination_state
  dir="$(dirname "$dest")"

  if [[ -n "$base" ]]; then
    destination_state="$(upgrade_destination_state "$base" "$dest")"
    case "$destination_state" in
      symlink|symlinked-parent|symlinked-root|parent-wrong-type|outside-root|directory|wrong-type)
        record_upgrade_destination_conflict "$rel" "$destination_state"
        return 0
        ;;
    esac
  fi

  # agent-plan: classification only, never create the destination directory.
  [[ "$AGENT_DRY_RUN" == true ]] || mkdir -p "$dir"

  if [[ ! -e "$dest" && ! -L "$dest" ]]; then
    if [[ "$COLLISION_STRATEGY" == upgrade && -n "$base" ]]; then
      ensure_upgrade_transaction "$base"
      record_created "$base" "$dest"
    fi
    # No collision — always install (agent-plan: classification only, no write)
    if [[ "$AGENT_DRY_RUN" != true ]]; then
      cp "$src" "$dest"
      # See _RUN_WRITTEN_DESTINATIONS above guard_destination_before_write()
      # (issue #493): a later guard call reaching this same destination this
      # run must know it was just created, not genuinely pre-existing.
      mark_written_this_run "$dest"
      # Creations are the bulk of a real version-to-version upgrade, and this
      # branch never reaches _upgrade_write(), which only runs when the
      # destination already exists. Without this the rollback contract is
      # near-empty for exactly the upgrades that change the most (issue #562).
      if upgrade_report_enabled && [[ -n "$base" && "$dest" == "$base"/* ]]; then
        snapshot_upgrade_metadata
        record_report_artifact "created" "$base" "${dest#"$base"/}" \
          "" "" "absent" \
          "$(sha256_file "$dest")" "$(manifest_artifact_mode "$dest")" "file" "" \
          "lstat"
      fi
    fi
    local _created_expected=""
    if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
      _created_expected="$(expected_write_descriptor "$src" "$dest" "$base" "$rel")"
      if [[ "$rel" == ".claude/settings.json" ]]; then
        remember_expected_settings_snapshot "$_created_expected"
      fi
    fi
    success "Created ${dest#${base}/}"
    record_upgrade_result updated "${rel:-${dest#${base}/}}" "" "$_created_expected"
    # Record ALL files in the manifest (not just Rig-owned) so the Upgrade
    # strategy can later detect whether any file has been customized.
    # settings.json is excluded — it's always smart-merged, not hash-tracked.
    if [[ -n "$rel" && "$(basename "$rel")" != "settings.json" ]]; then
      write_manifest_entry "$(sha256_file "$dest")" "$rel" "$MANIFEST_FILE" "$dest"
    fi
    return
  fi

  # A matching command name may already belong to the project. Only a prior
  # Rig manifest entry can authorize replacing it under any install strategy.
  if is_generated_opencode_command "$rel" &&
     [[ "$(read_manifest_owner "$rel")" != rig ]]; then
    info "Preserved user-owned or untracked OpenCode command: ${rel}"
    record_upgrade_result skipped-untracked "$rel"
    return
  fi

  # File exists — apply strategy
  case "$COLLISION_STRATEGY" in
    interactive)
      # Only reachable for --strategy interactive or an intent-menu Custom
      # run; both are an explicit request to be asked per file (#880).
      if confirm "Overwrite existing: ${dest#${base}/}?"; then
        _upgrade_write "$src" "$dest" "$base"
        success "Updated ${dest#${base}/}"
        if [[ -n "$rel" && "$(basename "$rel")" != "settings.json" ]]; then
          write_manifest_entry "$(sha256_file "$dest")" "$rel" "$MANIFEST_FILE" "$dest"
        fi
      else
        info "Skipped ${dest#${base}/}"
      fi
      ;;
    skip)
      info "Skipped (exists): ${dest#${base}/}"
      ;;
    overwrite)
      if is_generated_opencode_skill "$rel" &&
         [[ "$(read_manifest_owner "$rel")" != rig ]]; then
        info "Preserved user-owned or untracked OpenCode skill: ${rel}"
        record_upgrade_result skipped-untracked "$rel"
        return
      fi
      # For user-owned files that have been customized since install:
      # warn and require confirmation before overwriting. The documented
      # contract for this strategy is "replace all Rig-owned files" — user-
      # owned files were never meant to be blindly replaced, customized or
      # not. A missing manifest entry must be treated exactly like a detected
      # customization (same as issue #140's fix for the `upgrade` strategy):
      # we cannot prove the file is untouched, so never silently overwrite it.
      if [[ -n "$rel" ]] && ! is_rig_owned "$rel" && [[ "$(basename "$rel")" != "settings.json" ]]; then
        local _dest_hash _manifest_hash _src_hash
        _dest_hash="$(sha256_file "$dest")"
        _src_hash="$(sha256_file "$src")"
        _manifest_hash="$(read_manifest_hash "$rel")"
        if [[ -z "$_manifest_hash" ]]; then
          blank
          warn "User-owned file with no recorded baseline: ${rel}"
          echo "  This file has never been tracked by an Upgrade run, so whether"
          echo "  it's been customized can't be determined. A backup will be"
          echo "  saved to .rig-backup/ before overwriting."
          blank
          # Issue #880: the explicit-flag default is "no" (keep the user's
          # file), so no user-owned file is ever lost without an interactive
          # "yes"; _upgrade_write backs up before writing when it is given.
          if ! confirm "Overwrite ${rel} with the new template?" "n"; then
            info "Skipped (kept your version, recorded its current hash): ${rel}"
            write_manifest_entry "$_dest_hash" "$rel" "$MANIFEST_FILE" "$dest"
            return
          fi
        elif [[ "$_dest_hash" != "$_manifest_hash" && "$_dest_hash" != "$_src_hash" ]]; then
          blank
          warn "User-modified file: ${rel}"
          echo "  Your version differs from what The Rig originally installed."
          echo "  A backup will be saved to .rig-backup/ before overwriting."
          blank
          # Same #880 default as above: keep the user's modified file.
          if ! confirm "Overwrite ${rel} with the new template?" "n"; then
            info "Skipped (kept your version): ${rel}"
            return
          fi
        fi
      fi
      _upgrade_write "$src" "$dest" "$base"
      success "Overwrote ${dest#${base}/}"
      if [[ -n "$rel" && "$(basename "$rel")" != "settings.json" ]]; then
        write_manifest_entry "$(sha256_file "$dest")" "$rel" "$MANIFEST_FILE" "$dest"
      fi
      ;;
    merge)
      # settings.json gets special treatment; everything else is skipped
      if [[ "$(basename "$dest")" == "settings.json" && "$dest" == *".claude/settings.json" ]]; then
        local tmp_merged tmp_src_subst abs_target
        tmp_merged="$(rig_temp_file settings-merged)"
        # Substitute [REPO_ROOT] in a temp copy of the incoming template before
        # merging, so dedup can compare identical command strings (not template
        # placeholders vs real paths).
        tmp_src_subst="$(rig_temp_file settings-src)"
        abs_target="$(cd "$TARGET" && pwd)"
        render_repo_root_settings "$src" "$tmp_src_subst" "$abs_target"
        if merge_settings_json "$dest" "$tmp_src_subst" "$tmp_merged" "$abs_target"; then
          _upgrade_write "$tmp_merged" "$dest" "$base"
          success "Merged .claude/settings.json"
        else
          info "Skipped settings.json (merge failed — see warning above)"
        fi
        rm -f "$tmp_merged" "$tmp_src_subst"
      else
        info "Skipped (exists): ${dest#${base}/}"
      fi
      ;;
    upgrade)
      _copy_file_upgrade "$src" "$dest" "$base" "$rel"
      ;;
  esac
}

# Codex artifacts historically preserved every existing destination outside an
# Upgrade. Keep that contract for merge/skip/overwrite while establishing a
# manifest baseline for future manifest-aware upgrades.
copy_codex_owned_initial() {
  local src="$1" dest="$2" base="$3" rel="$4" manifest_file="${5:-$MANIFEST_FILE}"
  mkdir -p "$(dirname "$dest")"
  if [[ -e "$dest" || -L "$dest" ]]; then
    info "Preserved existing: ${dest#${base}/}"
    if [[ -f "$dest" && ! -L "$dest" ]]; then
      write_manifest_entry "$(sha256_file "$dest")" "$rel" "$manifest_file" "$dest"
    fi
    return
  fi
  cp "$src" "$dest"
  # See _RUN_WRITTEN_DESTINATIONS above guard_destination_before_write()
  # (issue #493): a later guard call reaching this same destination this run
  # must know it was just created, not genuinely pre-existing.
  mark_written_this_run "$dest"
  success "Created ${dest#${base}/}"
  write_manifest_entry "$(sha256_file "$dest")" "$rel" "$manifest_file" "$dest"
}

# ── STRUCTURE-AWARE / THREE-WAY CONVERGENCE ENGINE (issue #444, lane 444-C) ──
# Only reachable from _copy_upgrade_existing()'s "customized" branch below,
# and only when AGENT_MODE is set (--strategy agent-plan/agent-upgrade).
# Interactive, skip, overwrite, merge, and plain --strategy upgrade never
# call this — their o/s/d prompt and non-interactive skip-with-review
# behavior are unchanged byte-for-byte.
#
# A trusted base IS available since issue #560: installer/resolve-historical-
# base.py recovers the exact content the manifest recorded as this artifact's
# baseline, proven by SHA256 equality against historical release tags in the
# installer source. Every merge helper below is therefore called with
# --base/--current/--incoming and can apply the real three-way rule.
#
# When no base can be *proven*, the helpers still receive only
# --current/--incoming and degrade to the conservative 2-way rule: a
# key/section/line that differs between the current (customized) file and the
# incoming template is reported as a conflict rather than guessed — see
# installer/_convergence_common.py. Degrading is never silent; the refusal
# carries the resolver's precise reason.
agent_convergence_merge_tool() {
  local rel="$1"
  case "$rel" in
    */settings.json|settings.json) echo "" ;;  # already smart-merged elsewhere, never here
    *.json) echo "merge-json.py" ;;
    *.toml) echo "merge-toml.py" ;;
    .claude/commands/*.md|.claude/agents/*.md|.rig/processes/*.md) echo "merge-frontmatter-markdown.py" ;;
    *) echo "merge-text3way.py" ;;
  esac
}

# The base_revision recorded for one artifact in the JSON manifest companion,
# or empty when the entry is legacy/absent. Used only to order the historical
# scan below — never as the lookup key. Every real blocker this feature was
# built for (see issue #560) has no base_revision at all.
read_manifest_base_revision() {
  local rel="$1"
  local metadata_file="${2:-$MANIFEST_FILE}.json"
  [[ -f "$metadata_file" ]] || { echo ""; return 0; }
  command -v python3 >/dev/null 2>&1 || { echo ""; return 0; }
  python3 - "$metadata_file" "$rel" <<'PYEOF' 2>/dev/null || true
import json, sys
path, rel = sys.argv[1:3]
try:
    with open(path) as fh:
        entries = json.load(fh).get("entries", {})
except (OSError, ValueError):
    print("")
else:
    print((entries.get(rel) or {}).get("base_revision") or "")
PYEOF
}

# The substitution values recorded with one baseline (issue #963), as compact
# JSON, or empty for a legacy entry / a path copied verbatim.
read_manifest_render_values() {
  local rel="$1"
  local metadata_file="${2:-$MANIFEST_FILE}.json"
  [[ -f "$metadata_file" ]] || { echo ""; return 0; }
  command -v python3 >/dev/null 2>&1 || { echo ""; return 0; }
  python3 - "$metadata_file" "$rel" <<'PYEOF' 2>/dev/null || true
import json, sys
path, rel = sys.argv[1:3]
try:
    with open(path) as fh:
        entry = (json.load(fh).get("entries", {}) or {}).get(rel) or {}
except (OSError, ValueError):
    entry = {}
render = entry.get("render")
if isinstance(render, dict) and render:
    print(json.dumps(render, sort_keys=True, separators=(",", ":")))
PYEOF
}

# Resolve the base recorded by a versioned migration for one artifact (#925).
# The migration wiring stores the migrated baseline bytes as a content-
# addressed blob and names it in the manifest metadata sidecar's
# `migration_baselines` map. A record is trusted only when its sha256 equals
# the manifest baseline hash the merge is resolving, its blob path is the
# canonical content-addressed one, and the blob's bytes still hash to that
# value, so a stale, hand-edited, or wrong blob record cannot become a guessed
# base. On success prints two lines: the temp file holding the base content
# and the source "migrated-baseline". Returns 1 when no matching record
# exists, leaving the caller to fall back to resolve_historical_base().
resolve_migrated_baseline() {
  local rel="$1" manifest_hash="$2" manifest_file="${3:-$MANIFEST_FILE}"
  [[ -n "$rel" && -n "$manifest_hash" && -n "$manifest_file" ]] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  local metadata_file="${manifest_file}.json"
  [[ -f "$metadata_file" ]] || return 1
  python3 - "$metadata_file" "$rel" "$manifest_hash" <<'PYEOF' 2>/dev/null
import hashlib
import json
import os
import sys
import tempfile

metadata, rel, expected = sys.argv[1:4]
if len(expected) != 64 or any(ch not in "0123456789abcdef" for ch in expected):
    raise SystemExit(1)
try:
    with open(metadata, encoding="utf-8") as handle:
        document = json.load(handle)
except (OSError, ValueError):
    raise SystemExit(1)
baselines = document.get("migration_baselines")
entry = baselines.get(rel) if isinstance(baselines, dict) else None
expected_blob = "migration-baselines/" + expected
if not isinstance(entry, dict) or entry.get("sha256") != expected:
    raise SystemExit(1)
if entry.get("blob") != expected_blob:
    raise SystemExit(1)
blob_path = os.path.join(
    os.path.dirname(os.path.abspath(metadata)),
    *expected_blob.split("/")
)
try:
    with open(blob_path, "rb") as handle:
        content = handle.read()
except OSError:
    raise SystemExit(1)
if hashlib.sha256(content).hexdigest() != expected:
    raise SystemExit(1)
fd, temporary = tempfile.mkstemp(prefix=".rig-migbase.")
with os.fdopen(fd, "wb") as handle:
    handle.write(content)
print(temporary)
print("migrated-baseline")
PYEOF
}

# Resolve the trusted historical base for one customized artifact.
# On success prints two lines: the temp file holding the proven base content
# and the selection source (installed-version, recorded-baseline, worktree, or
# nearest). On failure prints the resolver's refusal reason. Called from a
# command substitution, so like attempt_convergence_merge() it must return
# everything via stdout.
resolve_historical_base() {
  local rel="$1" manifest_hash="$2" installed_version="${3:-}"
  local manifest_file="${4:-${MANIFEST_FILE:-}}"
  local layer="project" out hint status reason recorded_render render_modes
  local -a version_arg=() render_arg=()
  [[ -n "$manifest_hash" ]] || { echo "no recorded manifest baseline"; return 1; }
  command -v python3 >/dev/null 2>&1 || { echo "python3 unavailable"; return 1; }
  [[ -f "$SCRIPT_DIR/installer/resolve-historical-base.py" ]] || {
    echo "historical-base resolver not installed"; return 1
  }
  if [[ -n "$manifest_file" ]]; then
    if [[ "$manifest_file" == "${GLOBAL_MANIFEST_FILE:-}" || \
          "$manifest_file" == "${LEGACY_GLOBAL_MANIFEST_FILE:-}" ]]; then
      layer="claude-global"
    elif [[ "$manifest_file" == "${CODEX_GLOBAL_MANIFEST_FILE:-}" || \
            "$manifest_file" == "${LEGACY_CODEX_GLOBAL_MANIFEST_FILE:-}" ]]; then
      layer="codex-global"
    fi
  fi
  hint="$(read_manifest_base_revision "$rel" "$manifest_file")"
  # The placeholders this path actually receives. A file can document a
  # placeholder without substituting it (rig-self-upgrade.md documents base/root but
  # is upstream-only), so the resolver must not render the documented ones
  # (#963). Generated Codex mirrors are rendered by the generator with base and
  # upstream even though their path is not in the copied-template allowlist.
  # Global-layer templates are copied verbatim or generated with fixed values,
  # so they are never rendered with the project's placeholders.
  render_modes=""
  if [[ "$layer" == "project" ]]; then
    render_modes="$(project_template_placeholders "$rel")"
    case "$rel" in
      .agents/skills/*|.codex/skills/*) render_modes="base upstream" ;;
    esac
  fi
  # Issue #971: the mode set above describes what Rig ships *today*. A retired
  # or renamed old path has no current template, and its baseline was rendered
  # by an older installer whose policy this release no longer describes, so an
  # empty set would make the baseline unprovable and report an untouched file
  # as a user customization. Mark the path so the resolver retries with the
  # legacy unrestricted rendering after the restricted attempt fails. Safe
  # because no template is written from a path Rig no longer ships. A path
  # that still ships keeps exactly the restricted behaviour (#963).
  # Global-layer paths use their own template map and are never marked
  # retired here.
  local -a shipped_arg=()
  if [[ "$layer" == "project" ]]; then
    project_artifact_shipped "$rel" || shipped_arg=(--retired-path)
  fi
  # The manifest hash was recorded against the *absolute* target path (see
  # rendered_project_template_hash(), which uses `cd "$TARGET" && pwd`), but
  # $TARGET is stored raw from --target and may be relative. Passing the raw
  # value would substitute a different [REPO_ROOT] than the one on record, so
  # no rendering would ever match and every [REPO_ROOT]-bearing artifact would
  # refuse. Pass the same absolute form, and pass the values unconditionally so
  # an empty PROJECT_NAME still substitutes the empty string the installer used.
  # `:-` on each: these are assigned during the project-layer flow, but this
  # helper is also reachable from a global-layer copy, where an unset name
  # would abort the installer under `set -u`.
  local repo_root_abs
  repo_root_abs="$(cd "${TARGET:-}" 2>/dev/null && pwd)" || repo_root_abs="${TARGET:-}"
  # Issue #930: rename carry-forward passes the version the project was on
  # before this run so the resolver can anchor to that release's shape instead
  # of a possibly stale per-entry base_revision. Empty for every other caller,
  # which keeps the content-addressed contract unchanged.
  if [[ -n "$installed_version" ]]; then
    version_arg=(--installed-version "$installed_version")
  fi
  # Issue #963: the values this baseline was rendered with. Passing them lets
  # the resolver reproduce a baseline recorded before a base-branch or
  # upstream-slug change; a legacy entry yields nothing and the resolver falls
  # back to its historical/tag scan.
  recorded_render="$(read_manifest_render_values "$rel" "$manifest_file")"
  if [[ -n "$recorded_render" ]]; then
    render_arg=(--recorded-render "$recorded_render")
  fi
  out="$(mktemp)"
  trap 'rm -f "$out"' RETURN
  set +e
  reason="$(python3 "$SCRIPT_DIR/installer/resolve-historical-base.py" \
    --source-repo "$SCRIPT_DIR" \
    --rel "$rel" \
    --layer "$layer" \
    --recorded-hash "$manifest_hash" \
    ${hint:+--hint-revision "$hint"} \
    "${version_arg[@]+"${version_arg[@]}"}" \
    "${render_arg[@]+"${render_arg[@]}"}" \
    --repo-root "$repo_root_abs" \
    --current "$repo_root_abs/$rel" \
    --base-branch "${BASE_BRANCH:-}" \
    --project-name "${PROJECT_NAME:-}" \
    --render-modes "$render_modes" \
    ${shipped_arg[@]+"${shipped_arg[@]}"} \
    --output "$out" 2>/dev/null)"
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    trap - RETURN
    # Two lines: the base file and the resolver's selection source (#942).
    # Callers split on the newline; the report carries the source so a
    # preserved-customization base choice is auditable.
    local base_source=""
    base_source="$(python3 -c 'import json,sys
try:
    print(json.loads(sys.argv[1]).get("base_source", ""))
except Exception:
    print("")' "$reason" 2>/dev/null || true)"
    printf '%s\n%s\n' "$out" "$base_source"
    return 0
  fi
  rm -f "$out"
  trap - RETURN
  python3 -c '
import json, sys
try:
    doc = json.loads(sys.argv[1])
    reason = doc.get("reason", "base resolution failed")
    guidance = doc.get("repair_guidance", "")
    print(reason + (("; " + guidance) if guidance else ""))
except Exception:
    print("base resolution failed")
' "$reason" 2>/dev/null || echo "base resolution failed"
  return 1
}

# ── CONFLICT REPORTING (#920) ────────────────────────────────────────────────
# One directory per run under $RIG_DIR/upgrade-conflicts/, so a rerun never
# overwrites the previous run's evidence. Reports are bounded: at most 50
# conflicts per artifact and 400 characters per snippet, with the true count
# and a "truncated" flag recorded, so an enormous merge cannot turn a summary
# into a megabyte of terminal.
upgrade_conflict_root() {
  if [[ ( "$RIG_TRACKING" == "stealth" || "$RIG_TRACKING" == "external" ) && -n "${EXTERNAL_RIG_DIR:-}" ]]; then
    printf '%s\n' "${EXTERNAL_RIG_DIR}/upgrade-conflicts"
  else
    printf '%s\n' "${TARGET:-}/.rig/upgrade-conflicts"
  fi
}

ensure_upgrade_conflict_dir() {
  [[ -n "$UPGRADE_CONFLICT_DIR" ]] && return 0
  [[ -n "${TARGET:-}" ]] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  [[ "$AGENT_DRY_RUN" != true ]] || return 1
  local root run
  root="$(upgrade_conflict_root)"
  [[ -n "$root" ]] || return 1
  run="${BACKUP_TS:-$(date +%Y%m%d_%H%M%S)}_$$"
  if ! mkdir -p "$root/$run" 2>/dev/null; then
    return 1
  fi
  UPGRADE_CONFLICT_DIR="$root/$run"
  return 0
}

# write_conflict_report REL KIND DETAIL_JSON [MERGED_OUTPUT]
# Prints the report path on success, nothing on failure. Never fails the run:
# a report is evidence, not a mutation, and losing it must not undo a merge.
write_conflict_report() {
  local rel="$1" kind="$2" detail="$3" merged="${4:-}"
  [[ -n "${TARGET:-}" ]] || return 0
  ensure_upgrade_conflict_dir || return 0
  python3 - "$rel" "$kind" "$detail" "$UPGRADE_CONFLICT_DIR" "$merged" <<'PYEOF' 2>/dev/null || return 0
import hashlib
import json
import os
import sys

rel, kind, detail_raw, directory, merged = sys.argv[1:6]
try:
    doc = json.loads(detail_raw) if detail_raw else {}
except ValueError:
    doc = {}
if isinstance(doc, list):
    doc = {"conflicts": doc}
conflicts = doc.get("conflicts") or []
LIMIT = 50
SNIP = 400


def trim(value):
    if not isinstance(value, str):
        return value
    if len(value) <= SNIP:
        return value
    return value[:SNIP] + "..."


bounded = []
for entry in conflicts[:LIMIT]:
    if not isinstance(entry, dict):
        continue
    bounded.append({
        "path": trim(entry.get("path", "")),
        "lines": trim(entry.get("lines", "")),
        "resolution": entry.get("resolution", ""),
        "base": trim(entry.get("base", "")),
        "current": trim(entry.get("current", "")),
        "incoming": trim(entry.get("incoming", "")),
    })
safe = "".join(ch if (ch.isalnum() or ch in "._-") else "_" for ch in rel)
# A short content hash keeps two different paths that sanitise to the same
# string (a-x.md vs a/x.md) from overwriting each other's report.
suffix = hashlib.sha256(rel.encode("utf-8")).hexdigest()[:8]
payload = {
    "schema_version": 1,
    "path": rel,
    # #927: a helper may name its own partial kind (structured-partial).
    # Only the generic text label is overridden, so a rename report
    # keeps "rename-carried-partial" and a refusal keeps "refused".
    "kind": ((doc.get("kind") if kind == "text-partial" else "") or kind),
    "mode": doc.get("mode", ""),
    "fallback": doc.get("fallback", ""),
    "reason": doc.get("reason", ""),
    "no_base": bool(doc.get("no_base")),
    "base_source": doc.get("base_source", ""),
    "conflict_count": len(conflicts),
    "conflicts": bounded,
    "truncated": len(conflicts) > LIMIT,
}
if merged:
    payload["merged_output"] = merged
target = os.path.join(directory, safe + "-" + suffix + ".json")
with open(target, "w") as handle:
    json.dump(payload, handle, indent=2)
    handle.write("\n")
print(target)
PYEOF
}

# Remember one report for the summary and the agent-mode JSON document.
# Runs in the parent shell (unlike write_conflict_report, which is called from
# a command substitution), so this is where UPGRADE_CONFLICT_DIR must be
# initialised: a directory created inside the subshell would never be visible
# to the summary line or the agent document.
record_conflict_report() {
  local rel="$1" count="$2" path="$3"
  [[ -n "$path" ]] || return 0
  ensure_upgrade_conflict_dir || return 0
  UPGRADE_CONFLICT_REPORTS[${#UPGRADE_CONFLICT_REPORTS[@]}]="${rel}|${path}"
  UPGRADE_CONFLICT_ENTRIES[${#UPGRADE_CONFLICT_ENTRIES[@]}]="${rel}|${count}|${path}"
}

# Split attempt_convergence_merge()'s JSON document into the MERGE_* globals.
# `read` runs in the current shell (process substitution, not a pipeline), so
# the values survive for the caller; a pipeline would lose them in a subshell.
read_merge_report() {
  local raw="$1" parsed
  parsed="$(python3 - "$raw" <<'PYEOF' 2>/dev/null
import json, sys

try:
    doc = json.loads(sys.argv[1])
    assert isinstance(doc, dict)
except Exception:
    doc = {}


def flat(value):
    return str(value).replace("\x1f", " ")


if not doc.get("ok"):
    status = "refused"
elif doc.get("partial"):
    status = "partial"
else:
    status = "clean"
print("\x1f".join([
    status,
    flat(doc.get("output", "")),
    json.dumps(doc.get("conflicts") or [], separators=(",", ":")),
    json.dumps(doc.get("conflict_keys") or [], separators=(",", ":")),
    flat(doc.get("mode", "")),
    flat(doc.get("fallback", "")),
    flat(doc.get("reason", "")),
    flat(doc.get("base_source", "")),
]))
PYEOF
)"
  MERGE_STATUS="refused"
  MERGE_OUTPUT=""
  MERGE_CONFLICTS="[]"
  MERGE_KEYS="[]"
  MERGE_MODE=""
  MERGE_FALLBACK=""
  MERGE_REASON=""
  MERGE_BASE_SOURCE=""
  if [[ -n "$parsed" ]]; then
    IFS=$'\x1f' read -r MERGE_STATUS MERGE_OUTPUT MERGE_CONFLICTS MERGE_KEYS \
      MERGE_MODE MERGE_FALLBACK MERGE_REASON MERGE_BASE_SOURCE <<< "$parsed"
  fi
}

# True when a convergence write this run kept PATH's existing mode, so the
# post-copy executable-bit pass must leave it alone.
mode_preserved_this_run() {
  local path="$1" candidate
  for candidate in ${UPGRADE_PRESERVED_MODE_PATHS[@]+"${UPGRADE_PRESERVED_MODE_PATHS[@]}"}; do
    [[ "$candidate" == "$path" ]] && return 0
  done
  return 1
}

# Write a merged result without changing the file's existing mode. `cp`
# adopts the source file's mode, so a user who disabled a hook with
# `chmod -x` would have it silently re-enabled by a convergence that applied
# an unrelated upstream hunk. The merged content is ours; the mode is theirs.
_merged_write_preserving_mode() {
  local merged="$1" dest="$2" base="$3" mode=""
  if [[ -f "$dest" && ! -L "$dest" ]]; then
    mode="$(manifest_artifact_mode "$dest")"
  fi
  if [[ -n "$mode" ]]; then
    chmod "$mode" "$merged" 2>/dev/null || true
  fi
  UPGRADE_PRESERVED_MODE_PATHS[${#UPGRADE_PRESERVED_MODE_PATHS[@]}]="$dest"
  _upgrade_write "$merged" "$dest" "$base"
}

# Attempt a convergence merge for one customized file. The caller invokes
# this via command substitution ($(...)), which runs it in a subshell -- so,
# unlike most helpers in this script, it cannot hand data back through a
# global variable (any assignment would be lost when the subshell exits).
# Everything it returns goes through stdout as exactly one JSON document:
#   exit 0 -> {"ok":true,"partial":<bool>,"output":"<temp path>",
#              "conflicts":[...],"mode":...,"fallback":...}
#   exit 1 -> {"ok":false,"output":"","conflicts":[...],"conflict_keys":[...],
#              "mode":...,"fallback":...,"reason":...}
# The caller must parse it with read_merge_report(); the raw JSON is never
# evaluated as shell. Never writes to $dest itself.
attempt_convergence_merge() {
  local src="$1" dest="$2" rel="$3" manifest_hash="${4:-}" installed_version="${5:-}"
  local manifest_file="${6:-${MANIFEST_FILE:-}}"
  local tool out report status base base_arg base_failure resolved base_source
  local _mode="$UPGRADE_CONFLICT_MODE" _mode_note="" _stderr_target="/dev/null"
  command -v python3 >/dev/null 2>&1 || {
    printf '{"ok":false,"output":"","conflicts":[],"reason":"python3 unavailable"}\n'
    return 1
  }
  tool="$(agent_convergence_merge_tool "$rel")"
  [[ -n "$tool" ]] || {
    printf '{"ok":false,"output":"","conflicts":[],"reason":"no merge helper for this path"}\n'
    return 1
  }
  # A proven base turns the conservative 2-way rule into a real three-way
  # merge. #925: a path whose layer ran a versioned migration has its migrated
  # baseline recorded in the manifest metadata; use those bytes directly and
  # only fall back to proving a historical base from release tags when no
  # recorded baseline matches. Failure here is not fatal: the helpers still run
  # without --base and report a conflict rather than guessing.
  base_arg=()
  base=""
  base_source=""
  if resolved="$(resolve_migrated_baseline "$rel" "$manifest_hash" "$manifest_file")"; then
    base="${resolved%%$'\n'*}"
    base_source="migrated-baseline"
    base_arg=(--base "$base")
    base_failure=""
  elif resolved="$(resolve_historical_base "$rel" "$manifest_hash" "$installed_version" "$manifest_file")"; then
    base="${resolved%%$'\n'*}"
    if [[ "$resolved" == *$'\n'* ]]; then
      base_source="${resolved#*$'\n'}"
    fi
    base_arg=(--base "$base")
    base_failure=""
  else
    # The failure text is the whole command output; `base` is unset on this
    # path. Reading it here aborted the function under bash 3.2 `set -u`.
    base_failure="$resolved"
    base=""
  fi
  out="$(mktemp)"
  # Agent mode is an output contract and never prompts, even on a tty: its
  # whole reason to exist is a single JSON document. An explicit ask is
  # honoured as ours and the report says so.
  if [[ -n "$AGENT_MODE" && "$_mode" == "ask" ]]; then
    _mode="ours"
    _mode_note="agent mode never prompts; --conflicts=ask treated as ours"
  fi
  # The ask prompt is written to stderr (stdout is the JSON contract), so
  # stderr must reach the terminal in that one mode instead of /dev/null.
  [[ "$_mode" == "ask" ]] && _stderr_target="/dev/stderr"
  set +e
  # "${base_arg[@]+"${base_arg[@]}"}" -- bash 3.2 (macOS default) treats an
  # empty array as unbound under `set -u`, so the plain "${base_arg[@]}" form
  # would abort the installer whenever no base was resolved.
  report="$(python3 "$SCRIPT_DIR/installer/$tool" "${base_arg[@]+"${base_arg[@]}"}" \
    --current "$dest" --incoming "$src" --output "$out" \
    --conflicts "$_mode" 2>"$_stderr_target")"
  status=$?
  set -e
  [[ -n "$base" ]] && rm -f "$base"
  if [[ "$status" -eq 0 ]]; then
    python3 -c '
import json, sys
try:
    doc = json.loads(sys.argv[1]) if sys.argv[1] else {}
    assert isinstance(doc, dict)
except Exception:
    doc = {}
note = sys.argv[3]
fallback = doc.get("fallback", "")
if note:
    fallback = note + (("; " + fallback) if fallback else "")
out = {
    "ok": True,
    "partial": bool(doc.get("partial")),
    "output": sys.argv[2],
    "conflicts": doc.get("conflicts") or [],
    "conflict_keys": doc.get("conflict_keys") or [],
    "mode": doc.get("mode", ""),
    "fallback": fallback,
    "reason": doc.get("reason", ""),
    "kind": doc.get("kind", ""),
    "base_source": sys.argv[4],
}
print(json.dumps(out, separators=(",", ":")))
' "$report" "$out" "$_mode_note" "$base_source" 2>/dev/null || printf '{"ok":true,"partial":false,"output":"%s","conflicts":[]}\n' "$out"
    return 0
  fi
  rm -f "$out"
  python3 -c '
import json, sys
try:
    doc = json.loads(sys.argv[1]) if sys.argv[1] else {}
    assert isinstance(doc, dict)
except Exception:
    doc = {}
conflicts = doc.get("conflicts") or []
if not isinstance(conflicts, list):
    conflicts = []
base_failure = sys.argv[2]
if base_failure:
    conflicts.insert(0, {
        "path": "historical base",
        "current": base_failure,
        "incoming": "",
    })
note = sys.argv[3]
fallback = doc.get("fallback", "")
if note:
    fallback = note + (("; " + fallback) if fallback else "")
out = {
    "ok": False,
    "partial": False,
    "output": "",
    "conflicts": conflicts,
    "conflict_keys": doc.get("conflict_keys") or [],
    "mode": doc.get("mode", ""),
    "fallback": fallback,
    # #963: when no base could be resolved, the resolver reason names the
    # actual cause (for example a changed base branch). The merge helper
    # generic "no trusted historical base" sentence would hide it.
    "reason": base_failure or doc.get("reason", ""),
    "no_base": bool(doc.get("no_base") or base_failure),
    "base_source": sys.argv[4],
}
print(json.dumps(out, separators=(",", ":")))
' "$report" "$base_failure" "$_mode_note" "$base_source" 2>/dev/null || echo '{"ok":false,"output":"","conflicts":[]}'
  return 1
}

# The manifest baseline to record after convergence: what Rig itself would
# install at this path, never the merged result, so the local customization
# stays detectable on the next upgrade (#636). Rendering follows
# project_template_placeholders(), the same per-path policy the install
# substitution and the upgrade comparison use; files that only mention a
# placeholder as documentation keep their raw hash.
converged_manifest_baseline() {
  local src="$1" base="$2" rel="$3" new_hash="$4" baseline
  case "$rel" in
    CLAUDE.md|.claude/commands/*.md|.rig/processes/*.md)
      baseline="$(rendered_project_template_hash "$src" "${base:-}" "$rel")"
      ;;
    *) baseline="" ;;
  esac
  [[ -n "$baseline" ]] || baseline="$new_hash"
  printf '%s\n' "$baseline"
}

# Per-file overwrite/skip/diff prompt for a customized Rig-owned file that no
# partial merge could resolve (issue #880's interactive contract, unchanged by
# #920). Records its own upgrade result.
prompt_customized_file_choice() {
  local src="$1" dest="$2" base="$3" rel="$4" new_hash="$5" manifest_file="$6" choice
  while true; do
    # Distinguish an empty line (valid: re-prompt) from EOF. Treating EOF as
    # an empty answer would spin this loop forever on a closed stdin; keep
    # the user's file and stop instead (#840 review).
    if ! read -r -p "$(echo -e "  ${BOLD}?${RESET} (o)verwrite  (s)kip  (d)iff  [o/s/d]: ")" choice; then
      blank
      info "No input — keeping your version: ${rel}"
      record_manifest_local_content "$rel" "$dest" "$manifest_file"
      record_upgrade_result skipped-customized "$rel"
      return
    fi
    case "${choice:-}" in
      o|O)
        _upgrade_write "$src" "$dest" "$base"
        local _prompt_expected
        _prompt_expected="$(expected_write_descriptor "$src" "$dest" "$base" "$rel")"
        success "Updated (overwritten): ${rel}"
        record_upgrade_result updated "$rel" "" "$_prompt_expected"
        write_manifest_entry "$new_hash" "$rel" "$manifest_file" "$dest"
        return
        ;;
      s|S)
        info "Skipped (kept your version): ${rel}"
        record_manifest_local_content "$rel" "$dest" "$manifest_file"
        record_upgrade_result skipped-customized "$rel"
        return
        ;;
      d|D)
        blank
        echo "  ── diff: your version (a) → new Rig version (b) ──"
        diff -u "$dest" "$src" | head -100 || true
        echo "  ── end diff ──"
        blank
        ;;
      *)
        echo "  Please enter o, s, or d."
        ;;
    esac
  done
}

# ── UPGRADE STRATEGY HANDLER ──────────────────────────────────────────────────
# Separated for readability. Called by copy_file() when COLLISION_STRATEGY=upgrade.
#
# Decision tree for a file that already exists at $dest:
#
#   settings.json       → always smart-merge (same as "merge" strategy)
#   Rig-owned files:
#     dest == src       → already up to date, skip
#     dest == manifest  → unmodified since install → overwrite silently (with backup)
#     dest != manifest  → user has customized it  → show diff, prompt o/s/d
#     no manifest entry → first upgrade run → overwrite silently (with backup)
#
#   User-owned files:
#     preserve untouched when manifest metadata marks owner=user. The manifest
#     baseline lets future runs distinguish accepted local content from unknown
#     drift; it must never turn project memory/briefs/brains into auto-update
#     candidates.
#
# SHA256 unavailable: falls back to byte-level cmp(1). If files differ and
# sha256 is absent, prompts without a diff (can't reliably detect customization).
_copy_upgrade_existing() {
  local src="$1"
  local dest="$2"
  local base="${3:-}"
  local rel="${4:-}"
  local manifest_file="$5"
  local settings_mode="$6"
  local rig_owned_default="$7"

  # Never follow a destination symlink while upgrading. In particular, a
  # dangling link must not turn a generated Rig artifact into an arbitrary
  # write outside the target. Require explicit removal before regeneration.
  if [[ -L "$dest" ]]; then
    warn "Customized symlink detected: ${rel}"
    info "Skipped symlink; remove it explicitly to install the generated file."
    record_upgrade_result skipped-conflict "$rel"
    return
  fi

  # ── settings.json: always smart-merge ──────────────────────────────────────
  if [[ "$settings_mode" == "smart-merge" && "$(basename "$dest")" == "settings.json" && "$dest" == *".claude/settings.json" ]]; then
    local tmp_merged tmp_src_subst abs_target
    tmp_merged="$(rig_temp_file settings-merged)"
    # Substitute [REPO_ROOT] before merging so dedup compares real paths,
    # not template placeholders vs already-substituted existing commands.
    tmp_src_subst="$(rig_temp_file settings-src)"
    abs_target="$(cd "$TARGET" && pwd)"
    render_repo_root_settings "$src" "$tmp_src_subst" "$abs_target"
    if merge_settings_json "$dest" "$tmp_src_subst" "$tmp_merged" "$abs_target"; then
      if cmp -s "$tmp_merged" "$dest"; then
        info "Up to date: ${rel}"
        record_upgrade_result up-to-date "$rel"
        rm -f "$tmp_merged" "$tmp_src_subst"
        return
      fi
      # agent-plan: classification only, never write the merged result.
      if [[ "$AGENT_DRY_RUN" != true ]]; then
        [[ -n "$base" ]] && ensure_upgrade_transaction "$base"
        _upgrade_write "$tmp_merged" "$dest" "$base"
      fi
      local _merged_settings_expected
      _merged_settings_expected="$(expected_write_descriptor "$tmp_merged" "$dest" "$base" "$rel")"
      remember_expected_settings_snapshot "$_merged_settings_expected"
      success "Merged .claude/settings.json"
      record_upgrade_result merged "$rel" "" "$_merged_settings_expected"
    else
      info "Skipped settings.json (merge failed — see warning above)"
    fi
    rm -f "$tmp_merged" "$tmp_src_subst"
    return
  fi

  # ── Manifest-aware handling (applies to all files) ─────────────────────────
  local new_hash dest_hash manifest_hash
  new_hash="$(sha256_file "$src")"
  dest_hash="$(sha256_file "$dest")"
  manifest_hash="$(read_manifest_hash "$rel" "$manifest_file")"
  local manifest_owner
  manifest_owner="$(read_manifest_owner "$rel" "$manifest_file")"

  if { is_generated_opencode_skill "$rel" || is_generated_opencode_command "$rel"; } &&
     [[ "$manifest_owner" != rig ]]; then
    info "Preserved user-owned or untracked OpenCode artifact: ${rel}"
    record_upgrade_result skipped-untracked "$rel"
    return
  fi

  # Handle SHA256 unavailable: fall back to byte-level comparison
  if [[ -z "$new_hash" ]]; then
    if cmp -s "$src" "$dest"; then
      info "Up to date: ${rel}"
      record_upgrade_result up-to-date "$rel"
    else
      warn "sha256 unavailable — cannot detect customizations in: ${rel}"
      # Issue #880: explicit flags take the documented default ("y", update),
      # exactly as piped/CI stdin already did; _upgrade_write keeps a backup.
      if confirm "Overwrite ${rel} with new version?" "y"; then
        _upgrade_write "$src" "$dest" "$base"
        local _sha_missing_expected
        _sha_missing_expected="$(expected_write_descriptor "$src" "$dest" "$base" "$rel")"
        success "Updated: ${rel}"
        record_upgrade_result updated "$rel" "" "$_sha_missing_expected"
      else
        info "Skipped: ${rel}"
        record_upgrade_result skipped-customized "$rel"
      fi
    fi
    return
  fi

  # The global-layer CLAUDE.md is user-owned even when the manifest cannot
  # prove it: legacy flat manifests recorded its hash before the JSON
  # companion carried an owner field, and the global base is never a project
  # base, so is_project_upgrade_base() cannot vouch for it (#1086). Without
  # this arm a legacy-tracked global brain fell through to the project-template
  # reverse render below, which dereferenced $BASE_BRANCH — a variable the
  # global-only path never resolves — under `set -u`.
  if [[ -n "$manifest_hash" ]] &&
     [[ "$rig_owned_default" != true ]] && is_structurally_user_owned "$rel" &&
     { [[ "$manifest_owner" == user ]] ||
       { [[ -z "$manifest_owner" && "$dest_hash" != "$manifest_hash" &&
          "$rel" == "CLAUDE.md" && "$manifest_file" == "$GLOBAL_MANIFEST_FILE" ]]; } ||
       { [[ -z "$manifest_owner" ]] && is_project_upgrade_base "${base:-}" "$rel"; }; }; then
    info "Skipped (user-owned): ${rel}"
    if [[ "$rel" == "CLAUDE.md" && -n "${TARGET:-}" && "${base:-}" == "$TARGET" ]]; then
      PROJECT_CLAUDE_PRESERVED_USER=true
    fi
    record_upgrade_result preserved-user "$rel"
    return
  fi

  if [[ "$dest_hash" == "$new_hash" ]]; then
    info "Up to date: ${rel}"
    record_upgrade_result up-to-date "$rel"
    return
  fi

  local rendered_hash
  rendered_hash="$(rendered_project_template_hash "$src" "${base:-}" "$rel")"
  if [[ -n "$rendered_hash" && "$dest_hash" == "$rendered_hash" ]]; then
    info "Up to date: ${rel}"
    record_upgrade_result up-to-date "$rel"
    if [[ "$AGENT_DRY_RUN" != true ]]; then
      write_manifest_entry "$dest_hash" "$rel" "$manifest_file" "$dest"
    fi
    return
  fi

  # Placeholder modes are a project-template policy, keyed by installed rel
  # path — and a global-layer file can share a project rel name (CLAUDE.md).
  # Gate on the same predicate rendered_project_template_hash() uses so a
  # global file is never reverse-rendered as a project template, and keep the
  # $BASE_BRANCH read guarded: the global-only path never resolves it (#1086).
  local _render_modes=""
  if is_project_upgrade_base "${base:-}" "$rel"; then
    _render_modes="$(project_template_placeholders "$rel")"
  fi
  if [[ -n "$manifest_hash" && "$dest_hash" != "$manifest_hash" && -n "$_render_modes" &&
        -n "${BASE_BRANCH:-}" ]]; then
    local raw_dest raw_dest_hash
    if [[ -n "$rendered_hash" && "$dest_hash" == "$rendered_hash" ]]; then
      info "Up to date: ${rel}"
      record_upgrade_result up-to-date "$rel"
      if [[ "$AGENT_DRY_RUN" != true ]]; then
        write_manifest_entry "$dest_hash" "$rel" "$manifest_file" "$dest"
      fi
      return
    fi

    raw_dest="$(mktemp /tmp/rig-base-branch-raw-dest-XXXXXX)"
    python3 - "$dest" "${BASE_BRANCH:-}" "$_render_modes" "$raw_dest" <<'PYEOF'
import sys

source, base_branch, mode, target = sys.argv[1:]
modes = set(mode.split())
with open(source, "r", encoding="utf-8") as fh:
    content = fh.read()
# Only the base-branch arm is reachable here: [UPSTREAM_REPO] did not exist in
# any pre-substitution manifest, and CLAUDE.md's [Project Name] path is always
# preserved as user-owned. The reverse render exists for legacy raw manifests.
if "base" in modes:
    content = content.replace(base_branch, "[BASE_BRANCH]")
with open(target, "w", encoding="utf-8") as fh:
    fh.write(content)
PYEOF
    raw_dest_hash="$(sha256_file "$raw_dest")"
    rm -f "$raw_dest"
    if [[ -n "$raw_dest_hash" && "$raw_dest_hash" == "$manifest_hash" ]]; then
      if [[ "$AGENT_DRY_RUN" != true ]]; then
        _upgrade_write "$src" "$dest" "$base"
        write_manifest_entry "$new_hash" "$rel" "$manifest_file" "$dest"
      fi
      local _legacy_restore_expected
      _legacy_restore_expected="$(expected_write_descriptor "$src" "$dest" "$base" "$rel")"
      success "Updated: ${rel}"
      record_upgrade_result updated "$rel" "" "$_legacy_restore_expected"
      return
    fi
  fi

  if [[ -z "$manifest_hash" ]]; then
    # No manifest entry. Two cases:
    #   Rig-owned:  first upgrade before manifest tracking existed → safe to overwrite,
    #               except newly tracked Codex artifacts whose provenance is unknown.
    #   User-owned: never tracked (e.g. CLAUDE.md, PROJECT_BRIEF.md, memory files).
    #               We can't tell if the user customized it, so skip safely.
    if [[ "$rel" == .agents/skills/* || "$rel" == .codex/hooks.json || "$rel" == .codex/hooks/* ]] || \
       { [[ "$manifest_file" == "$CODEX_GLOBAL_MANIFEST_FILE" && "$rel" == skills/* ]]; }; then
      warn "Preserved untracked Codex artifact: ${rel}"
      info "Recorded its current hash; rerun Upgrade after reviewing it."
      record_upgrade_result skipped-customized "$rel"
      write_manifest_entry "$dest_hash" "$rel" "$manifest_file" "$dest"
    elif [[ "$rel" == rig-rules/* || "$rel" == .agents/rig-rules/* ]]; then
      # A user may create or edit an on-demand rule before the first Rig
      # upgrade that ships it (documented in docs/customizing.md). With no
      # manifest entry there is no proof it is ours, so preserve it — and do
      # not record a baseline, which would let the next Upgrade treat it as
      # unmodified and overwrite it (#798 review, D1).
      warn "Preserved user-owned rule file: ${rel}"
      info "Delete or move it to receive the Rig template version."
      record_upgrade_result skipped-customized "$rel"
    elif [[ "$manifest_file" == "$CODEX_GLOBAL_MANIFEST_FILE" && \
            ( "$rel" == rig/* || "$rel" == .agents/rig/* ) ]]; then
      # The Codex global brain follows the same no-proof-no-baseline rule as
      # the on-demand rules above (#828 slice 2). A present brain with no
      # manifest entry may be a user edit; preserve it and do not claim it.
      warn "Preserved untracked Codex global brain: ${rel}"
      info "Delete or move it to receive the Rig template version."
      record_upgrade_result skipped-customized "$rel"
    elif [[ "$rig_owned_default" == true ]] || is_rig_owned "$rel"; then
      _upgrade_write "$src" "$dest" "$base"
      local _untracked_owned_expected
      _untracked_owned_expected="$(expected_write_descriptor "$src" "$dest" "$base" "$rel")"
      success "Updated: ${rel}"
      record_upgrade_result updated "$rel" "" "$_untracked_owned_expected"
      write_manifest_entry "$new_hash" "$rel" "$manifest_file" "$dest"
    else
      info "Skipped (user-owned, no prior manifest entry): ${rel}"
      record_upgrade_result skipped-untracked "$rel"
      # Record the current hash so future upgrades can detect customizations.
      write_manifest_entry "$dest_hash" "$rel" "$manifest_file" "$dest"
    fi
  elif [[ "$dest_hash" == "$manifest_hash" ]]; then
    # Matches manifest → unmodified since install. Safe to overwrite.
    _upgrade_write "$src" "$dest" "$base"
    local _manifest_match_expected
    _manifest_match_expected="$(expected_write_descriptor "$src" "$dest" "$base" "$rel")"
    success "Updated: ${rel}"
    record_upgrade_result updated "$rel" "" "$_manifest_match_expected"
    write_manifest_entry "$new_hash" "$rel" "$manifest_file" "$dest"
  else
    # dest_hash differs from manifest_hash -- user has customized this file.
    # Issue #920: convergence runs for EVERY strategy=upgrade run, not only
    # agent mode, because the all-or-nothing rule was the UX killer: one
    # overlapping hunk discarded every non-conflicting upstream change. A
    # clean merge is applied silently; a partial merge applies the
    # non-conflicting hunks and records the resolution of each conflicting
    # block (ours / markers / ask) with a bounded report. Only a result that
    # genuinely cannot be produced falls through to the old skip/prompt path.
    #
    # `--strategy interactive` never reaches this function: copy_file() owns
    # that strategy's per-file prompt (issue #880), so it cannot be silently
    # converged behind the operator's back.
    local _merge_raw _merge_rc _conflict_count _report_path
    _merge_rc=0
    if _merge_raw="$(attempt_convergence_merge "$src" "$dest" "$rel" "$manifest_hash" "" "$manifest_file")"; then
      _merge_rc=0
    else
      _merge_rc=1
    fi
    read_merge_report "$_merge_raw"
    _conflict_count="$(python3 -c 'import json, sys
try:
    print(len(json.loads(sys.argv[1])))
except Exception:
    print(0)' "$MERGE_CONFLICTS" 2>/dev/null || echo 0)"

    if [[ "$_merge_rc" -eq 0 ]]; then
      local _converged_expected
      _converged_expected="$(expected_write_descriptor "$MERGE_OUTPUT" "$dest" "$base" "$rel")"
      if [[ "$AGENT_DRY_RUN" != true ]]; then
        _merged_write_preserving_mode "$MERGE_OUTPUT" "$dest" "$base"
        # Baseline = what Rig itself would install here, so the merged
        # customization stays detectable as customized (#636).
        write_manifest_entry \
          "$(converged_manifest_baseline "$src" "${base:-}" "$rel" "$new_hash")" \
          "$rel" "$manifest_file" "$dest"
        record_manifest_local_content "$rel" "$dest" "$manifest_file"
      fi
      rm -f "$MERGE_OUTPUT"
      if [[ "$MERGE_STATUS" == "partial" ]]; then
        _report_path="$(write_conflict_report "$rel" "text-partial" "$_merge_raw")"
        record_conflict_report "$rel" "$_conflict_count" "$_report_path"
        if [[ -z "$AGENT_MODE" ]]; then
          blank
          warn "Converged with conflicts: ${rel}"
          echo "  ${_conflict_count} conflicting block(s) kept your side; every other upstream change was applied."
          [[ -n "$MERGE_BASE_SOURCE" ]] && echo "  Base selection: ${MERGE_BASE_SOURCE}"
          [[ "$MERGE_MODE" == "markers" ]] && echo "  Resolve the markers in place: grep -n '^<<<<<<<' '$dest'"
          if [[ -n "$MERGE_FALLBACK" ]]; then
            echo "  ${MERGE_FALLBACK}"
          fi
          [[ -n "$_report_path" ]] && echo "  Conflict report: $_report_path"
          blank
        fi
        record_upgrade_result converged-partial "$rel" "$MERGE_CONFLICTS" "$_converged_expected"
        return
      fi
      success "Converged: ${rel}"
      record_upgrade_result converged "$rel" "" "$_converged_expected"
      return
    fi

    # No partial merge was possible: no provable base, a structured document
    # that cannot be parsed, or the merge helper is unavailable. Record
    # the specific conflict anyway -- a silent "customized, skipped" is what
    # #920 exists to remove -- and write the same bounded report.
    _report_path="$(write_conflict_report "$rel" "refused" "$_merge_raw")"
    record_conflict_report "$rel" "$_conflict_count" "$_report_path"
    if [[ -z "$AGENT_MODE" ]]; then
      blank
      warn "Customized file detected: ${rel}"
      echo "  Your version differs from what The Rig originally installed."
      echo "  The new Rig version also modifies this file, and the overlap"
      echo "  cannot be merged automatically."
      if [[ -n "$MERGE_REASON" ]]; then
        echo "  ${MERGE_REASON}"
      fi
      if [[ -n "$MERGE_FALLBACK" ]]; then
        echo "  ${MERGE_FALLBACK}"
      fi
      if [[ "$MERGE_KEYS" != "[]" ]]; then
        echo "  Conflicting keys: $(printf '%s' "$MERGE_KEYS" | tr -d '[]"' | sed 's/,/, /g')"
      fi
      if [[ -n "$_report_path" ]]; then
        echo "  Conflict report: $_report_path"
      fi
      blank
    fi
    if [[ -n "$AGENT_MODE" ]]; then
      info "Non-interactive mode — merge conflict, skipping: ${rel}"
      info "Run the installer interactively to review and update this file."
      record_manifest_local_content "$rel" "$dest" "$manifest_file"
      record_upgrade_result skipped-customized "$rel" "$MERGE_CONFLICTS"
      return
    fi
    # Non-interactive (CI / piped stdin, or an explicit-flag run on a tty —
    # issue #880): skip without prompting. The default is the safe one: keep
    # the user's file and report it for manual review.
    if [[ ! -t 0 ]] || ! installer_interactive; then
      info "Non-interactive mode — skipping customized file: ${rel}"
      info "Run the installer interactively to review and update this file."
      record_manifest_local_content "$rel" "$dest" "$manifest_file"
      record_upgrade_result skipped-customized "$rel" "$MERGE_CONFLICTS"
      return
    fi
    # An interactive upgrade that reached a non-convergeable file asks per
    # file, exactly as before #920.
    prompt_customized_file_choice "$src" "$dest" "$base" "$rel" "$new_hash" "$manifest_file"
  fi
}

_copy_file_upgrade() {
  _copy_upgrade_existing "$1" "$2" "${3:-}" "${4:-}" \
    "$MANIFEST_FILE" smart-merge false
}

# ── GLOBAL UPGRADE HANDLER ───────────────────────────────────────────────────
# Thin global-layer wrapper around the shared existing-file upgrade handler.
# Files passed here default to Rig-owned (global skills/hooks paths like
# "skills/$name" don't match is_rig_owned()'s patterns, so they need this
# forced default to stay auto-updatable) — the caller never passes PROFILE.md
# (personal data that must never be auto-overwritten). CLAUDE.md is the same
# class of exception: it's explicitly user-owned (is_rig_owned() already
# knows this), so its caller passes rig_owned_default=false explicitly rather
# than relying on this function's true-by-default (issue #470/#471 review —
# the global CLAUDE.md previously took the unconditional-overwrite branch on
# a missing manifest entry regardless of is_rig_owned(), the exact bug class
# this hardening pass exists to eliminate, just at the global layer).
_copy_global_file_upgrade() {
  local src="$1"
  local dest="$2"
  local base="${3:-}"
  local rel="${4:-}"
  local manifest_file="${5:-$GLOBAL_MANIFEST_FILE}"
  local rig_owned_default="${6:-true}"
  local destination_state

  destination_state="$(upgrade_destination_state "$base" "$dest")"
  case "$destination_state" in
    symlinked-parent|symlinked-root|parent-wrong-type|outside-root|directory|wrong-type)
      record_upgrade_destination_conflict "$rel" "$destination_state"
      return 0
      ;;
  esac

  if [[ ! -e "$dest" && ! -L "$dest" ]]; then
    # agent-plan: classification only, never create the directory or write.
    if [[ "$AGENT_DRY_RUN" != true ]]; then
      mkdir -p "$(dirname "$dest")"
    fi
    ensure_upgrade_transaction "$base"
    record_created "$base" "$dest"
    [[ "$AGENT_DRY_RUN" == true ]] || cp "$src" "$dest"
    local _global_created_expected
    _global_created_expected="$(expected_write_descriptor "$src" "$dest" "$base" "$rel")"
    success "Created: ${rel}"
    record_upgrade_result updated "$rel" "" "$_global_created_expected"
    write_manifest_entry "$(sha256_file "$dest")" "$rel" "$manifest_file" "$dest"
    if upgrade_report_enabled && [[ -n "$base" && "$dest" == "$base"/* ]]; then
      record_report_artifact "created" "$base" "${dest#"$base"/}" \
        "" "" "absent" \
        "$(sha256_file "$dest")" "$(manifest_artifact_mode "$dest")" "file" "" \
        "lstat"
    fi
    return
  fi
  _copy_upgrade_existing "$src" "$dest" "$base" "$rel" \
    "$manifest_file" none "$rig_owned_default"
}

# ── GLOBAL BRAIN SPLIT MIGRATION (#835) ──────────────────────────────────────
# The #819 split shipped a smaller always-on core plus on-demand rig-rules/
# files. Fresh installs got it; upgraded installs did not, because the global
# CLAUDE.md is structurally user-owned and the upgrade preserves it.
#
# This is a deterministic, content-based migration — never a silent overwrite
# of a customized brain:
#   * installed file hashes to a known shipped pre-split template
#     -> replace it with the current core (normal backup/journal path);
#   * anything else -> keep it and write the current core beside it as
#     CLAUDE.md.rig-new, then print the exact diff/merge command.
# The hashes below are the complete set of distinct upstream global-brain
# templates shipped between v1.16.0 and v1.32.1, the last pre-split release.
GLOBAL_BRAIN_PRE_SPLIT_HASHES=(
  f427b05b86f837b91fe8d963b89c4a10c247acad221c7084c10c7c6ef2aa618b
  64548c2c0d30ee7b6ecb870da5494e01d3780a08e0a05d9c07cf16f4d75b2cba
  c3e47f7723575299a6204ce5deb5174b3441138a08b0cc398bd73aaf8b6e2f02
  2d578878dca84094348afa7a911e3934a4ae477d26b201925d6bd7562c52d463
)

global_brain_matches_known_pre_split() {
  local file="$1" hash known
  hash="$(sha256_file "$file")"
  [[ -n "$hash" ]] || return 1
  for known in "${GLOBAL_BRAIN_PRE_SPLIT_HASHES[@]}"; do
    [[ "$hash" == "$known" ]] && return 0
  done
  return 1
}

migrate_pre_split_global_brain() {
  local src="$1" dest="$2" rel="$3" manifest_file="$4"
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 1
  [[ "$rel" == "CLAUDE.md" && "$manifest_file" == "$GLOBAL_MANIFEST_FILE" ]] || return 1
  [[ -f "$dest" && ! -L "$dest" ]] || return 1

  # #925: the versioned chain runs before the copy loop. When it migrated this
  # brain it already wrote the manifest entry and the report artifact, so the
  # copy loop must count the file as updated instead of re-classifying the
  # freshly written core as a user-owned skip (which an agent upgrade reports
  # as refused). A customized brain is not written by the chain, so it still
  # falls through to the preserve-and-sidecar path below.
  if was_written_this_run "$dest"; then
    local _chain_written_expected
    _chain_written_expected="$(expected_write_descriptor "$src" "$dest" "" "$rel")"
    record_upgrade_result updated "$rel" "" "$_chain_written_expected"
    return 0
  fi

  local new_hash dest_hash sidecar
  new_hash="$(sha256_file "$src")"
  dest_hash="$(sha256_file "$dest")"
  [[ -n "$new_hash" && -n "$dest_hash" ]] || return 1
  [[ "$dest_hash" != "$new_hash" ]] || return 1
  # Preserve the normal no-follow/symlinked-parent refusal. If the destination
  # is not a regular file under the guard base, let _copy_global_file_upgrade
  # classify the conflict instead of writing through a link.
  [[ "$(upgrade_destination_state "$CLAUDE_GUARD_BASE" "$dest")" == regular-file ]] || return 1

  if global_brain_matches_known_pre_split "$dest"; then
    if [[ "$AGENT_DRY_RUN" != true ]]; then
      # Use the guard base ($HOME) so an interrupted migration is recoverable
      # by --recover, which resolves the same base (#893).
      if ! _upgrade_write "$src" "$dest" "$CLAUDE_GUARD_BASE"; then
        return 0
      fi
      write_manifest_entry "$new_hash" "$rel" "$manifest_file" "$dest"
    fi
    local _global_migrated_expected
    _global_migrated_expected="$(expected_write_descriptor "$src" "$dest" "" "$rel")"
    success "Migrated: ${rel} (adopted the on-demand rule split)"
    record_upgrade_result updated "$rel" "" "$_global_migrated_expected"
    return 0
  fi

  sidecar="${dest}.rig-new"
  if [[ "$AGENT_DRY_RUN" != true ]] && ! cmp -s "$src" "$sidecar"; then
    # A file this migration creates under the global root. It is not in the
    # manifest, so only the report can tell a later rollback it exists.
    begin_direct_writer_report "$CLAUDE_GUARD_BASE" "$sidecar" \
      "${sidecar#"$CLAUDE_GUARD_BASE"/}"
    if [[ -e "$sidecar" || -L "$sidecar" ]]; then
      ensure_upgrade_transaction "$CLAUDE_GUARD_BASE"
      if ! backup_file "$sidecar" "$CLAUDE_GUARD_BASE"; then
        warn "Refusing to overwrite ${sidecar}: its backup could not be written."
        return 0
      fi
    fi
    cp "$src" "$sidecar"
    finish_direct_writer_report
  fi
  warn "Global brain is customized or not a known shipped template; keeping it: ${rel}"
  info "New split core written beside it: ${rel}.rig-new"
  info "Review and merge with: diff -u \"$dest\" \"$sidecar\""
  info "Then replace ${rel} with the merged result; your local edits stay in the same file."
  # Let the normal user-owned/manifest-aware path decide whether this file is
  # skipped, preserved, or updated. It never overwrites a file whose hash
  # differs from its recorded baseline, and the sidecar is already available.
  return 1
}

# ── TIP CATALOG ADOPTION (#1076) ─────────────────────────────────────────────
# Tip catalogs shipped by prior releases. They were recorded as user-owned
# files, so a plain upgrade would preserve them forever. Adoption is allowed
# only for one of these exact contents, unmodified since the manifest recorded
# it; any other catalog is preserved and the current one is written beside it.
# The catalog is a shell script, so the incoming content is parsed before the
# live file is replaced and restored from the upgrade backup if the installed
# copy ever fails `bash -n`.
CONTEXTUAL_TIPS_LEGACY_SHA256="52cc9331c17a59150fb7acf0dcd7ea4df8bfa23283be07f50c9cbc3d9e884dd8 03cb600d6f54bbffd851d30034a4c934e952f6f83d5d93ff0f2db1b131311038 206cee5b6d8307daa83f8412c46810ff253b494c62f6d3ff3d5f9fd8ebd3bf7a 7cd1963b11f38036923f0ab1f5bd165171dac419e3ac9704f4f1dcd4b7c8f299 70acd5c4655a9431c542ce35751de385a4eb30391c68737c58c1770b584d1cdd 4ec93c369a4017b3f1e9684332a525cbce989c962ee924b0a64843ebaccef96f db6afeda804a34a4f87883047a192a1b6740ec98744221e1891862209d9b6750"

migrate_contextual_tips_catalog() {
  local src="$1" dest="$2" base="$3" rel="$4" manifest_file="${5:-$MANIFEST_FILE}"
  local new_hash dest_hash manifest_hash owner sidecar check
  new_hash="$(sha256_file "$src")"
  manifest_hash="$(read_manifest_hash "$rel" "$manifest_file")"
  owner="$(read_manifest_owner "$rel" "$manifest_file")"

  # A symlinked catalog is never adopted or followed.
  if [[ -L "$dest" ]]; then
    warn "Customized symlink detected: ${rel}"
    record_upgrade_result skipped-conflict "$rel"
    return
  fi

  # Exact template bytes are not a customization, even when older installs
  # recorded the catalog as user-owned or lost its manifest entry. Converge by
  # promoting the manifest record to Rig provenance with the current baseline;
  # never write a .rig-new sidecar for a file that already matches.
  if [[ -f "$dest" ]]; then
    dest_hash="$(sha256_file "$dest")"
    if [[ -n "$new_hash" && -n "$dest_hash" && "$dest_hash" == "$new_hash" ]]; then
      if [[ "$owner" == rig && "$manifest_hash" == "$dest_hash" ]]; then
        info "Up to date: ${rel}"
        record_upgrade_result up-to-date "$rel"
        return
      fi
      if [[ "$AGENT_DRY_RUN" != true ]]; then
        write_manifest_entry "$dest_hash" "$rel" "$manifest_file" "$dest"
      fi
      local _tips_exact_expected
      _tips_exact_expected="$(expected_write_descriptor "$src" "$dest" "$base" "$rel")"
      success "Updated: ${rel}"
      record_upgrade_result updated "$rel" "" "$_tips_exact_expected"
      return
    fi
  fi

  # Already classified by this or a later installer: normal Rig-owned upgrade
  # semantics (unchanged updates in place, a customization is preserved).
  if [[ "$owner" == rig ]]; then
    _copy_file_upgrade "$src" "$dest" "$base" "$rel"
    return
  fi

  if [[ ! -e "$dest" && ! -L "$dest" ]]; then
    copy_file "$src" "$dest" "$base" "$rel"
    return
  fi

  dest_hash="$(sha256_file "$dest")"

  # Adoption requires both proofs: the known pre-CLI content and an identical
  # manifest baseline. Anything else keeps the user's file.
  local shipped_catalog=false
  case " $CONTEXTUAL_TIPS_LEGACY_SHA256 " in
    *" $dest_hash "*) shipped_catalog=true ;;
  esac
  if [[ "$shipped_catalog" == true &&
        -n "$manifest_hash" && "$manifest_hash" == "$dest_hash" ]]; then
    check="$(mktemp "${TMPDIR:-/tmp}/rig-tips-check.XXXXXX")" || return 0
    if ! cp "$src" "$check" || ! bash -n "$check" 2>/dev/null; then
      rm -f "$check"
      warn "Refusing to install a tip catalog that fails bash -n: ${rel}"
      record_upgrade_result skipped-customized "$rel"
      return 0
    fi
    rm -f "$check"
    if ! _upgrade_write "$src" "$dest" "$base"; then
      return 0
    fi
    if ! bash -n "$dest" 2>/dev/null; then
      warn "Installed tip catalog failed validation; restoring your file: ${rel}"
      local _restore_rel="${dest#"$base"/}"
      if [[ -n "${BACKUP_DIR:-}" && -f "$BACKUP_DIR/$_restore_rel" ]]; then
        cp -p "$BACKUP_DIR/$_restore_rel" "$dest"
      fi
      record_upgrade_result skipped-customized "$rel"
      return 0
    fi
    write_manifest_entry "$new_hash" "$rel" "$manifest_file" "$dest"
    local _tips_expected
    _tips_expected="$(expected_write_descriptor "$src" "$dest" "$base" "$rel")"
    success "Updated: ${rel}"
    record_upgrade_result updated "$rel" "" "$_tips_expected"
    return
  fi

  # Customized, untracked, or no-manifest: preserve the live catalog and offer
  # the current one beside it. No baseline is written, so a later upgrade
  # cannot mistake the user's file for unmodified Rig content.
  sidecar="${dest}.rig-new"
  if [[ "$AGENT_DRY_RUN" != true && ! -L "$sidecar" ]] && ! cmp -s "$src" "$sidecar" 2>/dev/null; then
    cp "$src" "$sidecar"
  fi
  warn "Preserved customized or unproven tip catalog: ${rel}"
  info "New catalog written beside it: ${rel}.rig-new"
  info "Review and merge with: diff -u \"$dest\" \"$sidecar\""
  record_upgrade_result skipped-customized "$rel"
}


# ── RETIRED RIG ARTIFACTS (issues #714, #612) ───────────────────────────────
# Upgrade removes an installed Rig artifact that the current release no
# longer ships, but only when the manifest proves it unchanged; anything else
# is preserved with a warning. Two tables feed one routine
# (retire_rig_artifacts):
#
#   RENAMED_RIG_ARTIFACTS  "layer|old_rel|new_rel|builtin"
#       The artifact moved to new_rel. The old file goes only once the
#       replacement is installed and intact. builtin names the Claude Code
#       built-in the old name shadowed (empty when none).
#   RETIRED_RIG_ARTIFACTS  "layer|old_rel|reason"
#       The artifact has no replacement. A customized copy is a conflict
#       for the operator to review, since there is nowhere to move it.
#
# layer is project, claude-global or codex-global. Every project-layer old_rel
# must also be listed in LEGACY_DELETED_RIG_PATHS in templates/project/bin/rig,
# or `rig upgrade rollback` refuses to restore it; tests enforce this and that
# no old_rel is still shipped. Plain indexed arrays: bash 3.2 has no
# associative arrays. Append rows; never reuse an old_rel for new content.
#
# The flat-to-directory move of global Claude skills (skills/<name>.md ->
# skills/<name>/SKILL.md) is a rename of every shipped skill, so its rows are
# generated from templates/global/skills by global_skill_layout_rows.
#
# Neither table can express a wildcard. Bytecode paths an unclean template tree
# once installed are matched by pattern instead -- see
# retire_manifest_bytecode_paths() below.
RENAMED_RIG_ARTIFACTS=(
  "project|.claude/commands/handoff-checklist.md|.claude/commands/rig-handoff.md|"
  # Remaining project commands receive Rig-owned names in #715.
  "project|.claude/commands/task.md|.claude/commands/rig-task.md|"
  "project|.claude/commands/wrap.md|.claude/commands/rig-session-end.md|"
  "project|.claude/commands/sprint.md|.claude/commands/rig-sprint.md|"
  "project|.claude/commands/kickoff.md|.claude/commands/rig-kickoff.md|"
  "project|.claude/commands/recon.md|.claude/commands/rig-explore.md|"
  "project|.claude/commands/post-merge.md|.claude/commands/rig-post-merge.md|"
  "project|.claude/commands/session-name.md|.claude/commands/rig-session-name.md|"
  "project|.claude/commands/doc-feature.md|.claude/commands/rig-doc-write.md|"
  "project|.claude/commands/doc-list.md|.claude/commands/rig-doc-list.md|"
  "project|.claude/commands/feature-context.md|.claude/commands/rig-doc-load.md|"
  "project|.claude/commands/pre-release-review.md|.claude/commands/rig-review-release.md|"
  "project|.claude/commands/refresh-feature-doc.md|.claude/commands/rig-doc-refresh.md|"
  "project|.claude/commands/connector-preflight.md|.claude/commands/rig-connector-check.md|"
  "project|.codex/skills/sprint/SKILL.md|.codex/skills/rig-sprint/SKILL.md|"
  "project|.claude/commands/status.md|.claude/commands/rig-status.md|/status"
  "project|.claude/commands/code-review.md|.claude/commands/rig-review-diff.md|/code-review"
  "project|.claude/commands/debug.md|.claude/commands/rig-debug.md|/debug"
  "project|.claude/commands/run.md|.claude/commands/rig-execute.md|/run"
  "project|.claude/commands/ship.md|.claude/commands/rig-ship.md|/ship"
  "project|.agents/skills/status/SKILL.md|.agents/skills/rig-status/SKILL.md|"
  "project|.agents/skills/status/references/command.md|.agents/skills/rig-status/references/command.md|"
  "project|.agents/skills/code-review/SKILL.md|.agents/skills/rig-review-diff/SKILL.md|"
  "project|.agents/skills/code-review/references/command.md|.agents/skills/rig-review-diff/references/command.md|"
  "project|.agents/skills/debug/SKILL.md|.agents/skills/rig-debug/SKILL.md|"
  "project|.agents/skills/debug/references/command.md|.agents/skills/rig-debug/references/command.md|"
  "project|.agents/skills/run/SKILL.md|.agents/skills/rig-execute/SKILL.md|"
  "project|.agents/skills/run/references/command.md|.agents/skills/rig-execute/references/command.md|"
  "project|.agents/skills/ship/SKILL.md|.agents/skills/rig-ship/SKILL.md|"
  "project|.agents/skills/ship/references/command.md|.agents/skills/rig-ship/references/command.md|"
  "project|.agents/skills/handoff-checklist/SKILL.md|.agents/skills/rig-handoff/SKILL.md|"
  "project|.agents/skills/handoff-checklist/references/command.md|.agents/skills/rig-handoff/references/command.md|"
  "project|.agents/skills/task/SKILL.md|.agents/skills/rig-task/SKILL.md|"
  "project|.agents/skills/task/references/command.md|.agents/skills/rig-task/references/command.md|"
  "project|.agents/skills/wrap/SKILL.md|.agents/skills/rig-session-end/SKILL.md|"
  "project|.agents/skills/wrap/references/command.md|.agents/skills/rig-session-end/references/command.md|"
  "project|.agents/skills/sprint/SKILL.md|.agents/skills/rig-sprint/SKILL.md|"
  "project|.agents/skills/sprint/references/command.md|.agents/skills/rig-sprint/references/command.md|"
  "project|.agents/skills/kickoff/SKILL.md|.agents/skills/rig-kickoff/SKILL.md|"
  "project|.agents/skills/kickoff/references/command.md|.agents/skills/rig-kickoff/references/command.md|"
  "project|.agents/skills/recon/SKILL.md|.agents/skills/rig-explore/SKILL.md|"
  "project|.agents/skills/recon/references/command.md|.agents/skills/rig-explore/references/command.md|"
  "project|.agents/skills/post-merge/SKILL.md|.agents/skills/rig-post-merge/SKILL.md|"
  "project|.agents/skills/post-merge/references/command.md|.agents/skills/rig-post-merge/references/command.md|"
  "project|.agents/skills/session-name/SKILL.md|.agents/skills/rig-session-name/SKILL.md|"
  "project|.agents/skills/session-name/references/command.md|.agents/skills/rig-session-name/references/command.md|"
  "project|.agents/skills/doc-feature/SKILL.md|.agents/skills/rig-doc-write/SKILL.md|"
  "project|.agents/skills/doc-feature/references/command.md|.agents/skills/rig-doc-write/references/command.md|"
  "project|.agents/skills/doc-list/SKILL.md|.agents/skills/rig-doc-list/SKILL.md|"
  "project|.agents/skills/doc-list/references/command.md|.agents/skills/rig-doc-list/references/command.md|"
  "project|.agents/skills/feature-context/SKILL.md|.agents/skills/rig-doc-load/SKILL.md|"
  "project|.agents/skills/feature-context/references/command.md|.agents/skills/rig-doc-load/references/command.md|"
  "project|.agents/skills/pre-release-review/SKILL.md|.agents/skills/rig-review-release/SKILL.md|"
  "project|.agents/skills/pre-release-review/references/command.md|.agents/skills/rig-review-release/references/command.md|"
  "project|.agents/skills/refresh-feature-doc/SKILL.md|.agents/skills/rig-doc-refresh/SKILL.md|"
  "project|.agents/skills/refresh-feature-doc/references/command.md|.agents/skills/rig-doc-refresh/references/command.md|"
  "project|.agents/skills/connector-preflight/SKILL.md|.agents/skills/rig-connector-check/SKILL.md|"
  "project|.agents/skills/connector-preflight/references/command.md|.agents/skills/rig-connector-check/references/command.md|"
  "claude-global|skills/code-review/SKILL.md|skills/rig-review-basics/SKILL.md|/code-review"
  "claude-global|skills/code-review.md|skills/rig-review-basics/SKILL.md|/code-review"
  "claude-global|skills/debug/SKILL.md|skills/rig-debug-basics/SKILL.md|/debug"
  "claude-global|skills/debug.md|skills/rig-debug-basics/SKILL.md|/debug"
  "claude-global|skills/explain/SKILL.md|skills/rig-explain-basics/SKILL.md|"
  "claude-global|skills/explain.md|skills/rig-explain-basics/SKILL.md|"
  "claude-global|skills/refactor/SKILL.md|skills/rig-refactor-basics/SKILL.md|"
  "claude-global|skills/refactor.md|skills/rig-refactor-basics/SKILL.md|"
  "claude-global|skills/write-tests/SKILL.md|skills/rig-write-tests-basics/SKILL.md|"
  "claude-global|skills/write-tests.md|skills/rig-write-tests-basics/SKILL.md|"
  "codex-global|.agents/skills/explain/SKILL.md|.agents/skills/rig-explain-basics/SKILL.md|"
  "codex-global|.agents/skills/refactor/SKILL.md|.agents/skills/rig-refactor-basics/SKILL.md|"
  "codex-global|.agents/skills/write-tests/SKILL.md|.agents/skills/rig-write-tests-basics/SKILL.md|"
  "codex-global|.agents/skills/code-review/SKILL.md|.agents/skills/rig-review-basics/SKILL.md|"
  "codex-global|.agents/skills/debug/SKILL.md|.agents/skills/rig-debug-basics/SKILL.md|"
  # Purpose-name renames in #1146; old paths map directly to final names.
  "project|.claude/commands/rig-upgrade.md|.claude/commands/rig-self-upgrade.md|"
  "project|.agents/skills/rig-upgrade/SKILL.md|.agents/skills/rig-self-upgrade/SKILL.md|"
  "project|.agents/skills/rig-upgrade/references/command.md|.agents/skills/rig-self-upgrade/references/command.md|"
  "project|.claude/commands/rig-doctor.md|.claude/commands/rig-self-doctor.md|"
  "project|.agents/skills/rig-doctor/SKILL.md|.agents/skills/rig-self-doctor/SKILL.md|"
  "project|.agents/skills/rig-doctor/references/command.md|.agents/skills/rig-self-doctor/references/command.md|"
  "project|.claude/commands/rig-version.md|.claude/commands/rig-self-version.md|"
  "project|.agents/skills/rig-version/SKILL.md|.agents/skills/rig-self-version/SKILL.md|"
  "project|.agents/skills/rig-version/references/command.md|.agents/skills/rig-self-version/references/command.md|"
  "project|.claude/commands/rig-gaps.md|.claude/commands/rig-self-feedback.md|"
  "project|.agents/skills/rig-gaps/SKILL.md|.agents/skills/rig-self-feedback/SKILL.md|"
  "project|.agents/skills/rig-gaps/references/command.md|.agents/skills/rig-self-feedback/references/command.md|"
  "project|.claude/commands/rig-watch.md|.claude/commands/rig-watch-ci.md|"
  "project|.agents/skills/rig-watch/SKILL.md|.agents/skills/rig-watch-ci/SKILL.md|"
  "project|.agents/skills/rig-watch/references/command.md|.agents/skills/rig-watch-ci/references/command.md|"
  "project|.claude/commands/rig-recon.md|.claude/commands/rig-explore.md|"
  "project|.agents/skills/rig-recon/SKILL.md|.agents/skills/rig-explore/SKILL.md|"
  "project|.agents/skills/rig-recon/references/command.md|.agents/skills/rig-explore/references/command.md|"
  "project|.claude/commands/rig-wrap.md|.claude/commands/rig-session-end.md|"
  "project|.agents/skills/rig-wrap/SKILL.md|.agents/skills/rig-session-end/SKILL.md|"
  "project|.agents/skills/rig-wrap/references/command.md|.agents/skills/rig-session-end/references/command.md|"
  "project|.claude/commands/rig-do.md|.claude/commands/rig-cli.md|"
  "project|.agents/skills/rig-do/SKILL.md|.agents/skills/rig-cli/SKILL.md|"
  "project|.agents/skills/rig-do/references/command.md|.agents/skills/rig-cli/references/command.md|"
  "project|.claude/commands/rig-doc-feature.md|.claude/commands/rig-doc-write.md|"
  "project|.agents/skills/rig-doc-feature/SKILL.md|.agents/skills/rig-doc-write/SKILL.md|"
  "project|.agents/skills/rig-doc-feature/references/command.md|.agents/skills/rig-doc-write/references/command.md|"
  "project|.claude/commands/rig-feature-context.md|.claude/commands/rig-doc-load.md|"
  "project|.agents/skills/rig-feature-context/SKILL.md|.agents/skills/rig-doc-load/SKILL.md|"
  "project|.agents/skills/rig-feature-context/references/command.md|.agents/skills/rig-doc-load/references/command.md|"
  "project|.claude/commands/rig-refresh-feature-doc.md|.claude/commands/rig-doc-refresh.md|"
  "project|.agents/skills/rig-refresh-feature-doc/SKILL.md|.agents/skills/rig-doc-refresh/SKILL.md|"
  "project|.agents/skills/rig-refresh-feature-doc/references/command.md|.agents/skills/rig-doc-refresh/references/command.md|"
  "project|.claude/commands/rig-pre-release-review.md|.claude/commands/rig-review-release.md|"
  "project|.agents/skills/rig-pre-release-review/SKILL.md|.agents/skills/rig-review-release/SKILL.md|"
  "project|.agents/skills/rig-pre-release-review/references/command.md|.agents/skills/rig-review-release/references/command.md|"
  "project|.claude/commands/rig-review-comments.md|.claude/commands/rig-review-pr-comments.md|"
  "project|.agents/skills/rig-review-comments/SKILL.md|.agents/skills/rig-review-pr-comments/SKILL.md|"
  "project|.agents/skills/rig-review-comments/references/command.md|.agents/skills/rig-review-pr-comments/references/command.md|"
  "project|.claude/commands/rig-review.md|.claude/commands/rig-review-diff.md|"
  "project|.agents/skills/rig-review/SKILL.md|.agents/skills/rig-review-diff/SKILL.md|"
  "project|.agents/skills/rig-review/references/command.md|.agents/skills/rig-review-diff/references/command.md|"
  "project|.claude/commands/rig-connector-preflight.md|.claude/commands/rig-connector-check.md|"
  "project|.agents/skills/rig-connector-preflight/SKILL.md|.agents/skills/rig-connector-check/SKILL.md|"
  "project|.agents/skills/rig-connector-preflight/references/command.md|.agents/skills/rig-connector-check/references/command.md|"
  "project|.claude/commands/rig-task-inventory.md|.claude/commands/rig-self-task-status.md|"
  "project|.agents/skills/rig-task-inventory/SKILL.md|.agents/skills/rig-self-task-status/SKILL.md|"
  "project|.agents/skills/rig-task-inventory/references/command.md|.agents/skills/rig-self-task-status/references/command.md|"
  "project|.claude/commands/rig-memory.md|.claude/commands/rig-memory-check.md|"
  "project|.agents/skills/rig-memory/SKILL.md|.agents/skills/rig-memory-check/SKILL.md|"
  "project|.agents/skills/rig-memory/references/command.md|.agents/skills/rig-memory-check/references/command.md|"
  "project|.claude/commands/rig-run.md|.claude/commands/rig-execute.md|"
  "project|.agents/skills/rig-run/SKILL.md|.agents/skills/rig-execute/SKILL.md|"
  "project|.agents/skills/rig-run/references/command.md|.agents/skills/rig-execute/references/command.md|"
  "project|.claude/commands/rig-audit.md|.claude/commands/rig-audit-claims.md|"
  "project|.agents/skills/rig-audit/SKILL.md|.agents/skills/rig-audit-claims/SKILL.md|"
  "project|.agents/skills/rig-audit/references/command.md|.agents/skills/rig-audit-claims/references/command.md|"
  "project|.claude/commands/rig-sweep.md|.claude/commands/rig-loose-ends.md|"
  "project|.agents/skills/rig-sweep/SKILL.md|.agents/skills/rig-loose-ends/SKILL.md|"
  "project|.agents/skills/rig-sweep/references/command.md|.agents/skills/rig-loose-ends/references/command.md|"
  "claude-global|commands/rig-upgrade.md|commands/rig-self-upgrade.md|"
  "codex-global|.agents/skills/rig-upgrade/SKILL.md|.agents/skills/rig-self-upgrade/SKILL.md|"
  "codex-global|.agents/skills/rig-upgrade/references/command.md|.agents/skills/rig-self-upgrade/references/command.md|"
  "project|.claude/commands/rig-propose.md|.claude/commands/rig-self-improve.md|"
  "project|.agents/skills/rig-propose/SKILL.md|.agents/skills/rig-self-improve/SKILL.md|"
  "project|.agents/skills/rig-propose/references/command.md|.agents/skills/rig-self-improve/references/command.md|"
)

RETIRED_RIG_ARTIFACTS=(
  "project|.claude/hooks/session-end.sh|merged into stop.sh in v1.21.0"
)

# Print one RENAMED-format row per shipped global Claude skill, moving its
# pre-directory flat file to the directory layout.
global_skill_layout_rows() {
  local skill_src stem
  for skill_src in "$GLOBAL_TEMPLATES/skills/"*.md; do
    [[ -f "$skill_src" ]] || continue
    stem="$(basename "$skill_src" .md)"
    printf 'claude-global|skills/%s.md|skills/%s/SKILL.md|\n' "$stem" "$stem"
  done
}

# True when `rel` (relative to `base`) is a regular, non-symlinked file whose
# content matches the manifest entry Rig wrote for it. That entry exists only
# when Rig itself installed the file, so a user-owned file at the same path
# (no entry, or a different hash) never counts as the replacement.
rig_installed_intact() {
  local base="$1" rel="$2" manifest_file="$3" recorded
  [[ "$(upgrade_destination_state "$base" "$base/$rel")" == regular-file ]] || return 1
  recorded="$(read_manifest_hash "$rel" "$manifest_file")"
  [[ -n "$recorded" && "$recorded" == "$(sha256_file "$base/$rel")" ]]
}

# The replacement gate. A real run requires the replacement installed and
# intact. agent-plan writes nothing, so it accepts a missing replacement (the
# run would create it) or a regular file Rig already owns (the run would
# update it), and still refuses a user-owned file at the new path or one the
# run could not write (a symlinked parent, a directory, another file type).
# True when a renamed artifact's successor proves Rig installed it: either the
# on-disk content still matches its recorded baseline, or the path carries a
# Rig-owned manifest entry while the on-disk content differs. The second case
# is a converged or carried-forward customization: convergence never records
# the merged bytes as the baseline, so a difference means "customized here",
# not "replacement missing". Requiring a Rig-owned entry keeps a user file at
# the new name from authorizing the old file's removal.
rig_installed_successor() {
  local base="$1" rel="$2" manifest_file="$3" recorded owner
  rig_installed_intact "$base" "$rel" "$manifest_file" && return 0
  recorded="$(read_manifest_hash "$rel" "$manifest_file")"
  [[ -n "$recorded" ]] || return 1
  owner="$(read_manifest_owner "$rel" "$manifest_file")"
  [[ "$owner" == rig ]] || return 1
  [[ "$(upgrade_destination_state "$base" "$base/$rel")" == regular-file ]]
}

# The replacement gate. A real run requires the replacement installed by Rig
# and either intact or converged (see rig_installed_successor). agent-plan
# writes nothing, so it accepts a missing replacement (the run would create
# it) or a regular file Rig already owns (the run would update/converge it),
# and still refuses a user-owned file at the new path or one the run could
# not write (a symlinked parent, a directory, another file type).
retire_replacement_ready() {
  local base="$1" rel="$2" manifest_file="$3" state
  if [[ "$AGENT_DRY_RUN" != true ]]; then
    rig_installed_successor "$base" "$rel" "$manifest_file"
    return
  fi
  state="$(upgrade_destination_state "$base" "$base/$rel")"
  [[ "$state" == missing ]] && return 0
  [[ "$state" == regular-file && -n "$(read_manifest_hash "$rel" "$manifest_file")" ]]
}

# True when an existing old artifact is provably unchanged Rig content: it has
# a manifest entry and either matches it, or (project commands only) matches a
# rendered historical Rig release. The second proof covers installs from before
# #498, whose manifest recorded the pre-[BASE_BRANCH] hash of ship.md. On
# failure, prints why the historical proof was unavailable (empty when the file
# simply differs), so a tagless installer source is not reported as a user edit.
rig_artifact_unchanged() {
  local layer="$1" base="$2" rel="$3" manifest_file="$4" recorded current proven
  recorded="$(read_manifest_hash "$rel" "$manifest_file")"
  [[ -n "$recorded" ]] || return 1
  current="$(sha256_file "$base/$rel")"
  [[ "$current" == "$recorded" ]] && return 0
  [[ "$layer" == project && "$rel" == .claude/commands/*.md ]] || return 1
  if proven="$(resolve_historical_base "$rel" "$current" "" "$manifest_file")"; then
    # Success is two lines: the base file, then the recorded selection reason.
    rm -f "${proven%%$'\n'*}"
    return 0
  fi
  # Only the resolver's "proof unavailable" refusals are surfaced; a plain
  # content mismatch stays a customization. Match its known message prefixes.
  case "$proven" in
    "installer source exposes no release tags"*|"no release tags"*|\
    "could not list tags"*|"installer source is not a git work tree"*|\
    "installer source is not a directory"*|"historical-base resolver not installed"*|\
    "python3 unavailable"*) printf '%s' "$proven" ;;
  esac
  return 1
}

# Translate a Codex retirement row's canonical ".agents/..." path to the
# active global layout. Relocated roots record "skills/..." and "bin/...".
codex_global_rel() {
  local rel="$1"
  if [[ "$CODEX_GLOBAL_REL_PREFIX" == ".agents/" ]]; then
    printf '%s\n' "$rel"
  else
    case "$rel" in
      .agents/*) printf '%s\n' "${rel#.agents/}" ;;
      *) printf '%s\n' "$rel" ;;
    esac
  fi
}

# Print "base|manifest" for a retirement layer, or nothing for an unknown one.
retire_layer_root() {
  case "$1" in
    project) printf '%s|%s' "$TARGET" "$MANIFEST_FILE" ;;
    claude-global) printf '%s|%s' "$CLAUDE_DIR" "$GLOBAL_MANIFEST_FILE" ;;
    codex-global) printf '%s|%s' "$CODEX_GLOBAL_BASE" "$CODEX_GLOBAL_MANIFEST_FILE" ;;
  esac
}

# Print why one existing retired artifact must be preserved, or nothing when
# it may be removed. Read-only. Output is "kind|detail" with kind one of
# replacement, state, customized. An empty new_rel means no replacement, so
# there is no replacement gate.
retire_blocker() {
  local layer="$1" old_rel="$2" new_rel="$3" root base manifest_file state note
  root="$(retire_layer_root "$layer")"
  base="${root%%|*}"; manifest_file="${root#*|}"
  if [[ -n "$new_rel" ]] && ! retire_replacement_ready "$base" "$new_rel" "$manifest_file"; then
    printf 'replacement|'
    return 0
  fi
  state="$(upgrade_destination_state "$base" "$base/$old_rel")"
  if [[ "$state" != regular-file ]]; then
    printf 'state|%s' "$state"
    return 0
  fi
  if ! note="$(rig_artifact_unchanged "$layer" "$base" "$old_rel" "$manifest_file")"; then
    printf 'customized|%s' "$note"
  fi
  return 0
}

# A generated Codex skill is a pair: SKILL.md only points at
# references/command.md. Print the other half of a pair entry (old and new
# rel, "|"-joined; the new half is empty when there is no replacement), or
# nothing for a non-skill entry.
retire_skill_sibling() {
  local old_rel="$1" new_rel="$2" layer="${3:-}" sib_new=""
  case "$old_rel" in
    .agents/skills/*/SKILL.md)
      [[ -z "$new_rel" ]] || sib_new="${new_rel%SKILL.md}references/command.md"
      printf '%s|%s' "${old_rel%SKILL.md}references/command.md" "$sib_new" ;;
    .agents/skills/*/references/command.md)
      [[ -z "$new_rel" ]] || sib_new="${new_rel%references/command.md}SKILL.md"
      printf '%s|%s' "${old_rel%references/command.md}SKILL.md" "$sib_new" ;;
    skills/*/SKILL.md)
      [[ "$layer" == codex-global ]] || return 0
      [[ -z "$new_rel" ]] || sib_new="${new_rel%SKILL.md}references/command.md"
      printf '%s|%s' "${old_rel%SKILL.md}references/command.md" "$sib_new" ;;
    skills/*/references/command.md)
      [[ "$layer" == codex-global ]] || return 0
      [[ -z "$new_rel" ]] || sib_new="${new_rel%references/command.md}SKILL.md"
      printf '%s|%s' "${old_rel%references/command.md}SKILL.md" "$sib_new" ;;
  esac
}

# Remove now-empty directories left by a retired generated skill, deepest
# first, never above `stop`.
remove_empty_retired_dirs() {
  local dir="$1" stop="$2"
  while [[ "$dir" != "$stop" && "$dir" == "$stop"/* ]]; do
    rmdir "$dir" 2>/dev/null || return 0
    dir="$(dirname "$dir")"
  done
}

# How a retirement is reported. "renamed": the artifact moved to a new name;
# "layout": a flat global Claude skill moved into its skill directory;
# "obsolete": the artifact has no replacement.
retire_style() {
  local layer="$1" old_rel="$2" new_rel="$3" stem
  if [[ -z "$new_rel" ]]; then
    printf 'obsolete'
    return 0
  fi
  stem="${old_rel#skills/}"; stem="${stem%.md}"
  if [[ "$layer" == claude-global && "$old_rel" == "skills/$stem.md" && "$new_rel" == "skills/$stem/SKILL.md" ]]; then
    printf 'layout'
  else
    printf 'renamed'
  fi
}

# ── RENAME CARRY-FORWARD (#920, #927, #984) ──────────────────────────────────
# A renamed Rig artifact whose user copy is customized used to be preserved
# with the advice "move your changes there and delete the old file". That
# leaves the customization only on the retired path, where the new Rig never
# reads it. Merge it into the new path instead, with the same conflict modes
# and the same partial rule, and leave the old file exactly as it was.
#
# The incoming side is the new path's freshly installed content: the caller
# already proved it is intact Rig content (retire_replacement_ready), so it is
# the template this release ships at the new name. After a first carry the
# successor holds that template plus the carried content, so a later carry of
# newly edited old content merges against the pristine template instead (see
# the marker block in carry_forward_renamed_customization). The base is the old
# path's recorded manifest hash, proven by the historical-base resolver. The
# successor's manifest baseline is always the template, never the merged bytes
# (#984). Returns 0 when a merge result was applied, 2 when the old content was
# already carried, and 1 when it cannot be carried; otherwise the caller keeps
# its previous preserve-and-warn behaviour untouched.
#
# Project-layer paths are not all rooted at $TARGET. Under external/stealth
# tracking .rig/* lives at $EXTERNAL_RIG_DIR without its .rig/ prefix, while
# every other artifact stays under $TARGET. These two helpers are the single
# place that mapping is expressed, so the mapped rows and the general pass
# resolve the same file.
project_layer_manifest_base() {
  local rel="$1"
  if [[ "$rel" == .rig/* &&
        ( "$RIG_TRACKING" == external || "$RIG_TRACKING" == stealth ) &&
        -n "${EXTERNAL_RIG_DIR:-}" ]]; then
    printf '%s\n' "$EXTERNAL_RIG_DIR"
  else
    printf '%s\n' "$TARGET"
  fi
}

project_layer_rel_path() {
  local rel="$1"
  if [[ "$rel" == .rig/* &&
        ( "$RIG_TRACKING" == external || "$RIG_TRACKING" == stealth ) &&
        -n "${EXTERNAL_RIG_DIR:-}" ]]; then
    printf '%s/%s\n' "$EXTERNAL_RIG_DIR" "${rel#.rig/}"
  else
    printf '%s/%s\n' "$TARGET" "$rel"
  fi
}

# Print the checked-out global template path for a copied global artifact,
# or nothing for generated global skills (their successor bytes come from the
# generator and already carry a manifest baseline).
global_carried_template_path() {
  local layer="$1" rel="$2"
  case "$layer" in
    claude-global)
      case "$rel" in
        commands/*|rig-rules/*|bin/*) printf '%s\n' "$GLOBAL_TEMPLATES/$rel" ;;
        VIBE.md) printf '%s\n' "$GLOBAL_TEMPLATES/rig/VIBE.md" ;;
        skills/*/*) ;;
        skills/*.md) printf '%s\n' "$GLOBAL_TEMPLATES/$rel" ;;
      esac ;;
    codex-global)
      case "$rel" in
        .agents/rig/global.md|rig/global.md)
          printf '%s\n' "$GLOBAL_TEMPLATES/rig/global.md" ;;
        .agents/rig/VIBE.md|rig/VIBE.md)
          printf '%s\n' "$GLOBAL_TEMPLATES/rig/VIBE.md" ;;
        .agents/rig-rules/*)
          printf '%s\n' "$GLOBAL_TEMPLATES/rig-rules/${rel#.agents/rig-rules/}" ;;
        rig-rules/*)
          printf '%s\n' "$GLOBAL_TEMPLATES/$rel" ;;
        .claude/rig-rules/*)
          printf '%s\n' "$GLOBAL_TEMPLATES/rig-rules/${rel#.claude/rig-rules/}" ;;
        .agents/bin/*|bin/*)
          printf '%s\n' "$GLOBAL_TEMPLATES/bin/${rel##*/}" ;;
      esac ;;
  esac
  return 0
}

# Record the successor's manifest baseline after a rename carry (issue #984).
# The baseline is what Rig would install at the new path -- the rendered project
# template, via the same helper the copy loop uses -- never the carried bytes.
# A missing entry is filled; an entry the released bug rebased to the carried
# bytes (recorded == the merge result on disk) has its recorded baseline
# repaired on the next carry. That repair is to the manifest record only: the
# copy loop has already run this pass, so the file on disk is untouched.
# Anything else is left alone, and a generated Codex mirror with no
# $PROJECT_TEMPLATES source keeps whatever it already has rather than inventing
# a value.
record_carried_successor_baseline() {
  local layer="$1" new_rel="$2" new_path="$3" base="$4" manifest_file="$5"
  local recorded rendered successor_hash template_path
  [[ -n "$manifest_file" ]] || return 0
  recorded="$(read_manifest_hash "$new_rel" "$manifest_file")"
  rendered=""
  if [[ "$layer" == project ]]; then
    if [[ -f "$PROJECT_TEMPLATES/$new_rel" ]]; then
      rendered="$(converged_manifest_baseline \
        "$PROJECT_TEMPLATES/$new_rel" "$base" "$new_rel" \
        "$(sha256_file "$PROJECT_TEMPLATES/$new_rel")")"
    fi
  else
    template_path="$(global_carried_template_path "$layer" "$new_rel")"
    if [[ -n "$template_path" && -f "$template_path" && ! -L "$template_path" ]]; then
      rendered="$(sha256_file "$template_path")"
    fi
  fi
  [[ -n "$rendered" ]] || return 0
  successor_hash="$(sha256_file "$new_path")"
  if [[ -z "$recorded" ]]; then
    write_manifest_entry "$rendered" "$new_rel" "$manifest_file" "$new_path"
  elif [[ "$rendered" != "$recorded" && -n "$successor_hash" &&
          "$recorded" == "$successor_hash" ]]; then
    write_manifest_entry "$rendered" "$new_rel" "$manifest_file" "$new_path"
  fi
  return 0
}

carry_forward_renamed_customization() {
  local layer="$1" old_rel="$2" new_rel="$3" manifest_file="$4"
  local base old_path new_path old_hash new_hash raw report_path
  local marker marker_to marker_source marker_carried marker_template
  local carry_incoming root template_path
  # Returns:
  #   0  a merge result was applied (under AGENT_DRY_RUN: could be applied)
  #   1  cannot carry: no provable base, refused merge, unsupported layout
  #   2  already carried: the marker proves the old file still has exactly the
  #      content that was carried into this successor, so there is nothing to
  #      merge and nothing to write except the baseline heal (#984)
  if [[ "$layer" == project ]]; then
    [[ -n "${TARGET:-}" ]] || return 1
    old_path="$(project_layer_rel_path "$old_rel")"
    new_path="$(project_layer_rel_path "$new_rel")"
    base="$(project_layer_manifest_base "$new_rel")"
  else
    root="$(retire_layer_root "$layer")"
    [[ -n "$root" ]] || return 1
    base="${root%%|*}"
    old_path="$base/$old_rel"
    new_path="$base/$new_rel"
  fi
  [[ -f "$old_path" && ! -L "$old_path" ]] || return 1
  [[ -f "$new_path" && ! -L "$new_path" ]] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  old_hash="$(read_manifest_hash "$old_rel" "$manifest_file")"
  [[ -n "$old_hash" ]] || return 1

  # A carried rename is a one-shot move (#984). The marker records the exact
  # old-file content that was carried, so a second run is a no-op instead of
  # merging the old file against its own previous merged result. An edit after
  # the carry changes the hash and falls through to a fresh carry below. Read
  # before the dry-run guard so a plan reaches the same state an apply will.
  carry_incoming="$new_path"
  if [[ -n "$manifest_file" ]]; then
    marker="$(read_manifest_carry_marker "$old_rel" "$manifest_file")"
    if [[ -n "$marker" ]]; then
      IFS=$'\t' read -r marker_to marker_source marker_carried marker_template <<< "$marker"
      if [[ "$marker_to" == "$new_rel" ]]; then
        if [[ -n "$marker_source" && "$marker_source" == "$(sha256_file "$old_path")" ]]; then
          record_carried_successor_baseline "$layer" "$new_rel" "$new_path" "$base" "$manifest_file"
          return 2
        fi
        # A previous carry already delivered this old file into the
        # successor, so its current bytes are "template + carried content".
        # Merge the newly edited old content against the pristine template
        # instead of against that previous result: appending to the old path
        # is then a pure addition rather than a competing edit of the same
        # trailing region. Only a verbatim template is safe here; a
        # substituted one would reintroduce raw placeholders.
        if [[ "$layer" == project ]]; then
          if [[ -f "$PROJECT_TEMPLATES/$new_rel" &&
                -z "$(project_template_placeholders "$new_rel")" ]]; then
            carry_incoming="$PROJECT_TEMPLATES/$new_rel"
          fi
        else
          template_path="$(global_carried_template_path "$layer" "$new_rel")"
          if [[ -n "$template_path" && -f "$template_path" && ! -L "$template_path" ]]; then
            carry_incoming="$template_path"
          fi
        fi
      fi
    fi
  fi

  [[ "$AGENT_DRY_RUN" != true ]] || return 1
  new_hash="$(sha256_file "$new_path")"
  [[ -n "$new_hash" ]] || return 1

  # #930: anchor the base to the version this project was on when the run
  # started, not to the per-entry baseline the manifest may still record from
  # several releases earlier. Otherwise every command rename introduced since
  # that baseline is an add/add conflict and the default `ours` keeps the old
  # name in the new skill.
  raw="$(attempt_convergence_merge "$carry_incoming" "$old_path" "$old_rel" "$old_hash" "${UPGRADE_INSTALLED_VERSION:-}" "$manifest_file")" || true
  read_merge_report "$raw"
  if [[ "$MERGE_STATUS" == "refused" ]]; then
    # No partial merge possible for this pair. Keep the existing warning so
    # the customization is still reported, never silently dropped.
    return 1
  fi

  local carry_expected
  carry_expected="$(expected_write_descriptor "$MERGE_OUTPUT" "$new_path" "$base" "$new_rel")"
  _upgrade_write "$MERGE_OUTPUT" "$new_path" "$base"
  rm -f "$MERGE_OUTPUT"
  # Baseline is what Rig itself would install at the new path, never the
  # carried bytes (#984). Recording the merged file made the customization
  # look "unmodified since install", so the next copy loop -- or the run after
  # the preserved old path was deleted, when this carry no longer runs --
  # overwrote it with the template.
  record_carried_successor_baseline "$layer" "$new_rel" "$new_path" "$base" "$manifest_file"
  # Mark this old content as carried so the next run is a no-op. source_sha256
  # is the old file before the merge (the merge never touches it), carried_sha
  # the successor after it, template_sha the baseline just recorded.
  write_manifest_carry_marker "$old_rel" "$new_rel" \
    "$(sha256_file "$old_path")" "$(sha256_file "$new_path")" \
    "$(read_manifest_hash "$new_rel" "$manifest_file")" "$manifest_file"
  if [[ "$MERGE_STATUS" == "partial" ]]; then
    report_path="$(write_conflict_report "$new_rel" "rename-carried-partial" "$raw")"
    record_conflict_report "$new_rel" "$(printf '%s' "$MERGE_CONFLICTS" | python3 -c 'import json,sys
try:
    print(len(json.load(sys.stdin)))
except Exception:
    print(0)' 2>/dev/null || echo 0)" "$report_path"
    warn "Carried customization from $old_rel into $new_rel with conflicts"
    info "  Every non-overlapping upstream change was applied; the old file is kept."
    [[ -n "$MERGE_BASE_SOURCE" ]] && info "  Base selection: ${MERGE_BASE_SOURCE}"
    info "  Delete $old_rel once $new_rel is reviewed."
    [[ -n "$report_path" ]] && info "  Conflict report: $report_path"
    # The copy loop already classified the new path this run; replace that row
    # so one path has exactly one classification and one action (#920 review).
    drop_upgrade_result "$new_rel"
    record_upgrade_result converged-partial "$new_rel" "$MERGE_CONFLICTS" "$carry_expected"
  else
    success "Carried customization from $old_rel into $new_rel"
    info "  The old file is preserved; delete $old_rel once $new_rel is reviewed."
    drop_upgrade_result "$new_rel"
    record_upgrade_result converged "$new_rel" "" "$carry_expected"
  fi
  record_upgrade_result carried-forward "$old_rel"
  return 0
}

# True when a project-layer path is a regular, non-symlinked file Rig owns in
# the manifest — intact (content still matches the recorded baseline) or
# converged/carried (Rig-owned entry, different bytes). Mirrors
# rig_installed_successor() but resolves the external .rig/* layout too.
project_layer_successor_ready() {
  local rel="$1" disk state recorded owner
  disk="$(project_layer_rel_path "$rel")"
  state="$(upgrade_destination_state "$(project_layer_manifest_base "$rel")" "$disk")"
  [[ "$state" == regular-file ]] || return 1
  recorded="$(read_manifest_hash "$rel" "$MANIFEST_FILE")"
  [[ -n "$recorded" ]] || return 1
  [[ "$(sha256_file "$disk")" == "$recorded" ]] && return 0
  owner="$(read_manifest_owner "$rel" "$MANIFEST_FILE")"
  [[ "$owner" == rig ]]
}

# Print every currently shipped project template path that could be the
# successor of `old_rel`, one per line, sorted. A candidate proves lineage
# only when the old path's recorded baseline is byte-identical to its template
# after rendering; every other difference is left for a human. The template's
# raw hash settles every artifact without placeholders; only the handful that
# carry a substituted placeholder need rendering. #925: when the old path's
# manifest baseline has a verified migrated-baseline record, render the
# candidate with today's project values here and compare to that baseline;
# the same hash/canonical-blob/byte-hash checks as the merge engine decide
# whether the record is trusted. Otherwise (or on any mismatch) fall through
# unchanged to the historical-base resolver, accepting only its worktree
# (current-release) answer, never a historical coincidence.
general_rename_successors() {
  local old_rel="$1" old_hash="$2" manifest_file="${3:-$MANIFEST_FILE}"
  local rel template raw resolved base_file migrated migrated_base rendered
  migrated_base=""
  if [[ -n "$old_rel" && -n "$old_hash" ]]; then
    if migrated="$(resolve_migrated_baseline "$old_rel" "$old_hash" "$manifest_file")"; then
      migrated_base="${migrated%%$'\n'*}"
    fi
  fi
  while IFS= read -r rel; do
    [[ -n "$rel" && "$rel" != "$old_rel" ]] || continue
    template="$PROJECT_TEMPLATES/$rel"
    [[ -f "$template" && ! -L "$template" ]] || continue
    project_layer_successor_ready "$rel" || continue
    raw="$(sha256_file "$template")"
    if [[ "$raw" == "$old_hash" ]]; then
      printf '%s\n' "$rel"
      continue
    fi
    # Substitution is the only way a different raw template can land as the
    # old baseline on disk. No placeholder, no proof.
    grep -qE '\[(REPO_ROOT|BASE_BRANCH|Project Name|UPSTREAM_REPO)\]' "$template" || continue
    if [[ -n "$migrated_base" ]]; then
      rendered="$(rendered_project_template_hash "$template" "$TARGET" "$rel")"
      if [[ -n "$rendered" && "$rendered" == "$old_hash" ]]; then
        printf '%s\n' "$rel"
        continue
      fi
    fi
    if resolved="$(resolve_historical_base "$rel" "$old_hash" "" "$manifest_file")"; then
      base_file="${resolved%%$'\n'*}"
      [[ -n "$base_file" ]] && rm -f "$base_file"
      [[ "${resolved#*$'\n'}" == "worktree" ]] && printf '%s\n' "$rel"
    fi
  done < <(cd "$PROJECT_TEMPLATES" && find . -type f \
             ! -path '*__pycache__*' ! -name '*.pyc' -print |
             sed 's#^\./##' | LC_ALL=C sort)
  if [[ -n "$migrated_base" ]]; then
    rm -f "$migrated_base"
  fi
}

# Print "rel<TAB>recorded-baseline" for every Rig-owned manifest entry. The
# flat manifest carries the baseline hash; the JSON companion carries the
# owner. Both are required: a path with no proven owner is never treated as a
# Rig artifact here, and a path with no recorded baseline has nothing to match
# a successor against.
general_retired_manifest_entries() {
  local manifest_file="$1" metadata_file="${1}.json"
  python3 - "$manifest_file" "$metadata_file" <<'PYEOF' 2>/dev/null || true
import json
import sys

manifest, metadata = sys.argv[1:3]
flat = {}
try:
    with open(manifest, encoding="utf-8") as handle:
        for line in handle:
            line = line.rstrip("\n")
            if not line or line.lstrip().startswith("#"):
                continue
            parts = line.split(None, 1)
            if len(parts) != 2:
                continue
            digest, rel = parts
            if len(digest) == 64 and all(c in "0123456789abcdef" for c in digest):
                flat[rel] = digest
except OSError:
    pass
try:
    with open(metadata, encoding="utf-8") as handle:
        entries = (json.load(handle) or {}).get("entries") or {}
except (OSError, ValueError):
    entries = {}
if not isinstance(entries, dict):
    entries = {}
for rel, entry in entries.items():
    if not isinstance(rel, str) or not isinstance(entry, dict):
        continue
    if entry.get("owner") != "rig":
        continue
    digest = flat.get(rel) or entry.get("sha256")
    if isinstance(digest, str) and len(digest) == 64:
        sys.stdout.write(rel + "\t" + digest + "\n")
PYEOF
}

# ── GENERAL RENAME CARRY-FORWARD (#927) ──────────────────────────────────────
# RENAMED_RIG_ARTIFACTS lists the renames we already know. This pass covers a
# rename the table does not: a Rig-owned manifest entry the current release no
# longer ships whose on-disk copy is customized, when exactly one installed
# path is proven to be its successor by template provenance (the recorded
# baseline is byte-identical to that path's template, after rendering).
#
# Provenance, not similarity: a rename that also rewrote the body cannot be
# proven from bytes, so it stays a loud failure here (and needs a table row or
# the versioned migrations in #925). Zero candidates (no successor) and more
# than one (byte-identical duplicates) are refused, the old file is preserved,
# and no customization is guessed onto an unrelated file. This is the
# fail-closed rule #920 established, extended to paths the table never named.
carry_forward_unmapped_renames() {
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  [[ "$AGENT_DRY_RUN" != true ]] || return 0
  [[ -n "${TARGET:-}" && -n "${MANIFEST_FILE:-}" && -n "${PROJECT_TEMPLATES:-}" ]] || return 0

  local expected handled entry layer old_rel new_rel builtin reason rel recorded disk
  local successors count marker marker_to marker_source marker_carried marker_template
  expected=$'\n'
  while IFS= read -r rel; do
    expected+="$rel"$'\n'
  done < <(cd "$PROJECT_TEMPLATES" && find . -type f \
             ! -path '*__pycache__*' ! -name '*.pyc' -print |
             sed 's#^\./##')
  # Paths a table already owns are never reconsidered here: a mapped rename
  # that carried successfully leaves its old file in place by contract, and a
  # second classification of the same path would double-count the run.
  handled=$'\n'
  for entry in "${RENAMED_RIG_ARTIFACTS[@]}"; do
    IFS='|' read -r layer old_rel new_rel builtin <<< "$entry"
    if [[ "$layer" == project ]]; then handled+="$old_rel"$'\n'; fi
  done
  for entry in "${RETIRED_RIG_ARTIFACTS[@]}"; do
    IFS='|' read -r layer old_rel reason <<< "$entry"
    if [[ "$layer" == project ]]; then handled+="$old_rel"$'\n'; fi
  done

  while IFS=$'\t' read -r rel recorded; do
    [[ -n "$rel" && -n "$recorded" ]] || continue
    # Generated trees are rebuilt every run from the canonical source; their
    # old/new names are the generator's business, not a manifest entry's.
    case "$rel" in
      .agents/*|.codex/skills/*|.opencode/*|.git/hooks/*) continue ;;
    esac
    [[ "$expected" == *$'\n'"$rel"$'\n'* ]] && continue
    [[ "$handled" == *$'\n'"$rel"$'\n'* ]] && continue
    disk="$(project_layer_rel_path "$rel")"
    [[ -f "$disk" && ! -L "$disk" ]] || continue
    # Only a genuine customization needs carrying. An unchanged retired file
    # has nothing to move and is left for the normal stale-entry reporting.
    [[ "$(sha256_file "$disk")" != "$recorded" ]] || continue

    # #984: an unmapped rename already carried is a no-op. Check the marker
    # before the resolver scan -- the recorded source hash still matching the
    # old file, plus a successor that is still installed Rig content, is proof
    # nothing has moved since.
    marker="$(read_manifest_carry_marker "$rel" "$MANIFEST_FILE")"
    if [[ -n "$marker" ]]; then
      IFS=$'\t' read -r marker_to marker_source marker_carried marker_template <<< "$marker"
      if [[ -n "$marker_to" && -n "$marker_source" &&
            "$marker_source" == "$(sha256_file "$disk")" ]] &&
         project_layer_successor_ready "$marker_to"; then
        continue
      fi
    fi

    successors="$(general_rename_successors "$rel" "$recorded")"
    if [[ -z "$successors" ]]; then
      warn "Preserved retired Rig artifact with a customization and no provable successor: $rel"
      info "  Rig no longer ships this path, and no installed template reproduces its recorded baseline."
      info "  Your changes stay in $rel; merge them manually or add a rename row before deleting it."
      record_upgrade_result skipped-customized "$rel"
      continue
    fi
    count="$(printf '%s\n' "$successors" | wc -l | tr -d ' ')"
    if [[ "$count" -gt 1 ]]; then
      warn "Preserved retired Rig artifact with an ambiguous successor: $rel"
      info "  Several installed templates reproduce its recorded baseline, so Rig will not guess:"
      while IFS= read -r new_rel; do
        [[ -n "$new_rel" ]] && info "    candidate: $new_rel"
      done <<< "$successors"
      info "  Your changes stay in $rel; resolve the successor by hand and delete the old file."
      record_upgrade_result skipped-customized "$rel"
      continue
    fi
    if carry_forward_renamed_customization project "$rel" "$successors" "$MANIFEST_FILE"; then
      continue
    fi
    warn "Preserved retired Rig artifact whose customization could not be carried: $rel -> $successors"
    info "  The merge was refused (no provable base or an unparseable document); your changes stay in $rel."
    record_upgrade_result skipped-customized "$rel"
  done < <(general_retired_manifest_entries "$MANIFEST_FILE" | LC_ALL=C sort)
  return 0
}


# Report why a retirement was blocked and record the upgrade result. A
# customized renamed or layout artifact is skipped-customized (the changes
# belong in the replacement); with no replacement it is a conflict the
# operator must review.
report_retire_blocker() {
  local style="$1" layer="$2" old_rel="$3" new_rel="$4" why="$5" blocker="$6" noun detail
  case "$style" in
    layout)
      case "${blocker%%|*}" in
        replacement)
          info "Preserved legacy Claude skill until the new skill is installed: $old_rel" ;;
        state)
          warn "Preserved legacy Claude skill requiring review: $old_rel (${blocker#*|})"
          record_upgrade_result skipped-conflict "$old_rel" ;;
        *)
          warn "Preserved customized legacy Claude skill: $old_rel"
          record_upgrade_result skipped-customized "$old_rel" ;;
      esac
      return 0 ;;
    obsolete)
      noun="Rig artifact"
      [[ "$old_rel" != .claude/hooks/* ]] || noun="legacy hook"
      case "${blocker%%|*}" in
        state)
          case "${blocker#*|}" in
            symlinked-parent|symlinked-root)
              warn "Preserved $noun with symlinked parent: $old_rel" ;;
            symlink)
              warn "Preserved $noun symlink: $old_rel"
              info "Remove it explicitly after reviewing its target." ;;
            *)
              warn "Preserved $noun with unsupported file type: $old_rel"
              info "Repair the path explicitly before retrying the upgrade." ;;
          esac ;;
        pair)
          detail="${blocker#pair|}"
          warn "Preserved $noun with its skill: $old_rel (${detail%%|*} must stay, so the whole skill stays)" ;;
        *)
          warn "Preserved $noun requiring review: $old_rel ($why)"
          info "The file is customized or has no trusted manifest baseline; no deletion was performed." ;;
      esac
      record_upgrade_result skipped-conflict "$old_rel"
      return 0 ;;
  esac
  case "${blocker%%|*}" in
    replacement)
      warn "Preserved renamed Rig artifact because its replacement is not installed by Rig: $old_rel ($why)"
      info "Install $new_rel as Rig content, then delete the old file."
      record_upgrade_result skipped-replacement "$old_rel" ;;
    state)
      warn "Preserved renamed Rig artifact requiring review (${blocker#*|}): $old_rel ($why)"
      record_upgrade_result skipped-conflict "$old_rel" ;;
    customized)
      if [[ -n "${blocker#*|}" ]]; then
        warn "Preserved renamed Rig artifact that could not be proven unchanged: $old_rel ($why). ${blocker#*|}"
      else
        warn "Preserved customized renamed Rig artifact: $old_rel ($why). Rig now ships $new_rel; move your changes there and delete the old file."
      fi
      record_upgrade_result skipped-customized "$old_rel" ;;
    pair)
      detail="${blocker#pair|}"
      warn "Preserved renamed Rig artifact with its skill: $old_rel (${detail%%|*} must stay, so the whole skill stays)"
      if [[ "${detail##*|}" == customized ]]; then
        record_upgrade_result skipped-customized "$old_rel"
      else
        record_upgrade_result skipped-conflict "$old_rel"
      fi ;;
  esac
}

# Retire one artifact during an upgrade. Removal requires all of: upgrade
# strategy; for a rename, the replacement installed by Rig and intact; the old
# path a regular file under non-symlinked parents; proof that it is unchanged
# Rig content; and, for a generated Codex skill, the same for the other half
# of the pair, so a skill is never left half-deleted. Anything else is
# preserved with a warning, so no customization is lost. agent-plan only
# reports. builtin applies to renames, reason to retirements without one.
retire_rig_artifact() {
  local layer="$1" old_rel="$2" new_rel="$3" builtin="$4" reason="$5"
  local root base manifest_file old_path why blocker sibling sib_old sib_new sib_kind style noun
  local _rm_hash="" _rm_mode="" _rm_backup="" carry_rc=1
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  root="$(retire_layer_root "$layer")"
  [[ -n "$root" ]] || return 0
  base="${root%%|*}"; manifest_file="${root#*|}"
  old_path="$base/$old_rel"
  if [[ ! -e "$old_path" && ! -L "$old_path" ]]; then
    # The artifact was already removed or archived, but a stale row can still
    # sit in either half of the manifest pair (legacy upgrades retired the file
    # before pair cleanup existed). Bookkeeping only: no filesystem path is
    # touched, and agent-plan stays read-only.
    manifest_pair has "$manifest_file" "${manifest_file}.json" "$old_rel" || return 0
    if ! upgrade_manifest_mutation_allowed "$manifest_file" "$old_rel"; then
      return 0
    fi
    if [[ "$AGENT_DRY_RUN" == true ]]; then
      info "Would drop stale manifest row for retired Rig artifact: $old_rel"
      return 0
    fi
    snapshot_upgrade_metadata
    if ! repair_stale_manifest_entry "${manifest_file}.json" "$manifest_file" "$old_rel"; then
      return 1
    fi
    info "Dropped stale manifest row for retired Rig artifact: $old_rel"
    return 0
  fi
  style="$(retire_style "$layer" "$old_rel" "$new_rel")"
  if [[ "$style" == obsolete ]]; then
    why="$reason"
  elif [[ -n "$builtin" ]]; then
    if [[ "$builtin" == /ship ]]; then
      why="Claude Code never loads a custom command named ship"
    else
      why="it shadows Claude Code's built-in $builtin"
    fi
  else
    why="it is the retired Codex name for ${new_rel}"
  fi
  blocker="$(retire_blocker "$layer" "$old_rel" "$new_rel")"
  sibling="$(retire_skill_sibling "$old_rel" "$new_rel" "$layer")"
  if [[ -z "$blocker" && -n "$sibling" ]]; then
    sib_old="${sibling%%|*}"; sib_new="${sibling#*|}"
    if [[ -e "$base/$sib_old" || -L "$base/$sib_old" ]]; then
      sib_kind="$(retire_blocker "$layer" "$sib_old" "$sib_new")"
      [[ -z "$sib_kind" ]] || blocker="pair|$sib_old|${sib_kind%%|*}"
    fi
  fi
  if [[ -n "$blocker" && -n "$new_rel" && "${blocker%%|*}" == customized ]]; then
    # Issue #920: carry the customization into the new path rather than
    # leaving it only on a dead path. Falls back to the warning below when no
    # merge result is possible (no provable base, structured conflict).
    # Issue #984: status 2 means this rename was already carried and the old
    # file is unchanged since; report it as carried-forward with no warning and
    # no skipped-customized, so a plan exits 0. A real run has nothing to count
    # a second time, so its summary stays at 0 for this path.
    if carry_forward_renamed_customization "$layer" "$old_rel" "$new_rel" "$manifest_file"; then
      carry_rc=0
    else
      carry_rc=$?
    fi
    if [[ "$carry_rc" -eq 0 || "$carry_rc" -eq 2 ]]; then
      if [[ "$carry_rc" -eq 2 && "$AGENT_DRY_RUN" == true ]]; then
        record_upgrade_result carried-forward "$old_rel"
      fi
      return 0
    fi
  fi
  if [[ -n "$blocker" ]]; then
    report_retire_blocker "$style" "$layer" "$old_rel" "$new_rel" "$why" "$blocker"
    return 0
  fi
  if ! upgrade_manifest_mutation_allowed "$manifest_file" "$old_rel"; then
    return 0
  fi
  noun="Rig artifact"
  [[ "$old_rel" != .claude/hooks/* ]] || noun="legacy hook"
  if [[ "$AGENT_DRY_RUN" == true ]]; then
    case "$style" in
      layout) info "Would migrate legacy Claude skill: $old_rel" ;;
      obsolete) info "Would remove obsolete $noun: $old_rel ($why)" ;;
      *) info "Would retire renamed Rig artifact: $old_rel -> $new_rel" ;;
    esac
    record_upgrade_result removed "$old_rel"
    return 0
  fi
  ensure_upgrade_transaction "$base"
  snapshot_upgrade_metadata
  # Both layers need the pre-state: global retirement is now listed by the
  # global report (issue #721), so the same proof the project report needs is
  # captured here regardless of layer.
  if upgrade_report_enabled; then
    _rm_hash="$(sha256_file "$old_path")"
    _rm_mode="$(manifest_artifact_mode "$old_path")"
  fi
  backup_file "$old_path" "$base" || return 1
  [[ -n "$_rm_hash" && -n "$BACKUP_DIR" && -f "$BACKUP_DIR/$old_rel" ]] &&
    _rm_backup="$BACKUP_DIR/$old_rel"
  if ! rm -f "$old_path"; then
    error "Could not retire Rig artifact: $old_rel"
    return 1
  fi
  if [[ -n "$_rm_hash" ]]; then
    record_report_artifact "deleted" "$base" "$old_rel" \
      "$_rm_hash" "$_rm_mode" "file" "" "" "absent" "$_rm_backup"
  fi
  repair_stale_manifest_entry "${manifest_file}.json" "$manifest_file" "$old_rel"
  remove_empty_retired_dirs "$(dirname "$old_path")" "$base"
  case "$style" in
    layout)
      success "Migrated legacy Claude skill: $old_rel" ;;
    obsolete)
      success "Removed obsolete $noun: $old_rel ($why)" ;;
    *)
      success "Retired renamed Rig artifact: $old_rel -> $new_rel" ;;
  esac
  if [[ "$layer" != project && "$style" != layout ]]; then
    info "Backup: ${BACKUP_DIR}/${old_rel} (global changes are not covered by rig upgrade rollback; see #721)"
  fi
  record_upgrade_result removed "$old_rel"
}

# Retire every listed artifact of one layer: the generated global skill layout
# rows first, then RENAMED_RIG_ARTIFACTS, then RETIRED_RIG_ARTIFACTS. Project
# command and Codex skill entries for a provider this run does not install are
# skipped: their replacements will never be installed, and an old Codex skill
# shadows no Claude Code built-in (doctor reports it as advisory). This keeps
# agent-plan and agent-upgrade in step.
retire_rig_artifacts() {
  local want="$1" entry layer old_rel new_rel builtin reason
  local -a rows=()
  if [[ "$want" == claude-global ]]; then
    while IFS= read -r entry; do
      [[ -n "$entry" ]] && rows+=("$entry|")
    done < <(global_skill_layout_rows)
  fi
  for entry in "${RENAMED_RIG_ARTIFACTS[@]}"; do
    rows+=("$entry|")
  done
  for entry in "${RETIRED_RIG_ARTIFACTS[@]}"; do
    IFS='|' read -r layer old_rel reason <<< "$entry"
    rows+=("$layer|$old_rel|||$reason")
  done
  for entry in "${rows[@]}"; do
    IFS='|' read -r layer old_rel new_rel builtin reason <<< "$entry"
    [[ "$layer" == "$want" ]] || continue
    if [[ "$layer" == codex-global ]]; then
      old_rel="$(codex_global_rel "$old_rel")"
      new_rel="$(codex_global_rel "$new_rel")"
    fi
    if [[ "$layer" == project ]]; then
      case "$old_rel" in
        .claude/commands/*) [[ "${INSTALL_COMMANDS:-false}" == true ]] || continue ;;
        .agents/*|.codex/skills/*) has_agent "${PROJECT_AGENT:-}" codex || continue ;;
        .opencode/skills/*) is_generated_opencode_skill "$old_rel" || continue; has_agent "${PROJECT_AGENT:-}" opencode || continue ;;
        .opencode/commands/*) is_generated_opencode_command "$old_rel" || continue; has_agent "${PROJECT_AGENT:-}" opencode || continue ;;
      esac
    fi
    retire_rig_artifact "$layer" "$old_rel" "$new_rel" "$builtin" "$reason" || return 1
  done
}

# Retire generated OpenCode files whose canonical command no longer ships.
# The JSON provenance must explicitly identify a Rig-generated OpenCode file;
# legacy and malformed entries are preserved. retire_rig_artifact() supplies
# the unchanged-content, regular-file, backup, and rollback gates.
retire_obsolete_opencode_artifacts() {
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  has_agent "${PROJECT_AGENT:-}" opencode || return 0
  local metadata="${MANIFEST_FILE}.json" candidates="$RIG_RUN_TMPDIR/opencode-retirement-candidates" old_rel expected
  [[ -f "$metadata" ]] || return 0
  if ! python3 - "$metadata" > "$candidates" <<'PYEOF'
import json
import re
import sys

path = sys.argv[1]
try:
    entries = json.load(open(path, encoding="utf-8")).get("entries", {})
except (OSError, ValueError, AttributeError):
    raise SystemExit("OpenCode retirement requires valid manifest provenance")
if not isinstance(entries, dict):
    raise SystemExit("OpenCode retirement requires object manifest entries")
skill = re.compile(r"\.opencode/skills/rig-[a-z0-9]+(?:-[a-z0-9]+)*/SKILL\.md\Z")
command = re.compile(r"\.opencode/commands/rig-[a-z0-9]+(?:-[a-z0-9]+)*\.md\Z")
for rel, entry in entries.items():
    if not isinstance(rel, str) or not (skill.fullmatch(rel) or command.fullmatch(rel)):
        continue
    if not isinstance(entry, dict) or any(entry.get(key) != value for key, value in (
        ("owner", "rig"), ("source", "generated-opencode"),
        ("generator", "opencode-mirror"), ("provider", "opencode"),
    )):
        continue
    sys.stdout.buffer.write(rel.encode("utf-8") + b"\0")
PYEOF
  then
    warn "Could not inspect OpenCode retirement provenance; preserving old generated files."
    return 0
  fi
  while IFS= read -r -d '' old_rel; do
    if (( ${#OPENCODE_EXPECTED_PATHS[@]} > 0 )); then
      for expected in "${OPENCODE_EXPECTED_PATHS[@]}"; do
        [[ "$old_rel" == "$expected" ]] && continue 2
      done
    fi
    retire_rig_artifact project "$old_rel" "" "" "no longer generated by the current Rig commands" || return 1
  done < "$candidates"
}

# ── Bytecode rows written by a dirty template tree (issues #791, #795) ──────
# #791 stopped the install copy from carrying __pycache__/*.pyc into a project.
# A project installed from an unclean tree before that keeps two leftovers: the
# bytecode files themselves (retirement is list-driven and the template no
# longer ships a matching source, so nothing ever looks at those paths) and the
# manifest rows for them, which survive every upgrade as noise about files the
# installer should never have written. RETIRED_RIG_ARTIFACTS matches exact
# paths only, so this wildcard rule is its own routine instead of a table row.
# It is deliberately NOT the same as a retirement row: a row would have to name
# every bytecode path, and new ones appear whenever a maintainer imports a
# helper.
#
# Per row, the gates are the ones retire_rig_artifact() already uses: upgrade
# strategy only, a regular file under non-symlinked parents, and content that
# still matches the hash the manifest recorded -- proof the installer wrote it
# and the user did not. A matching bin/ path is backed up, removed, and its row
# dropped. A path whose content differs is the user's file now: it is preserved
# with its row kept, reported as a customization (record_upgrade_result
# skipped-customized) -- the same classification the copy path gives any
# tracked file whose content no longer matches its baseline, and the same
# reason an obsolete Rig artifact with no replacement keeps its row (default
# branch of report_retire_blocker). A bytecode path outside bin/ is preserved
# too (only bin/ is in scope for deletion) but its row is still dropped,
# because no clean install ever shipped it. A missing path is pure bookkeeping:
# the row is dropped, no filesystem work.
#
# Bytecode removal is intentionally not recorded in the durable upgrade report.
# `rig upgrade rollback` validates every deleted path against an allowlist
# derived from the post-upgrade manifest (templates/project/bin/rig,
# load_allowed_change_paths()). A bytecode row is recorded owner=user /
# source=project-user (it matches no rig-owned pattern), and that combination is
# never in the allowlist -- such a path was already un-restorable before this
# change. Recording the deletion anyway would guarantee a refusal, and one
# refused path makes the whole rollback exit 3 and skip restoring the
# manifest/VERSION snapshot for every other path in the run. Turning a bytecode
# cleanup into a rollback regression would be much worse than leaving the .pyc
# out of the rollback contract; backup_file() still stores the content under
# .rig-backup/ so it can be restored by hand.
retire_bytecode_path() {
  local rel="$1" path="$TARGET/$1" manifest_file="$MANIFEST_FILE"
  local metadata_file="${MANIFEST_FILE}.json" recorded state
  recorded="$(read_manifest_hash "$rel" "$manifest_file")"
  state="$(upgrade_destination_state "$TARGET" "$path")"
  case "$state" in
    missing)
      # Bookkeeping only: nothing on disk to touch, so the rows go in both
      # halves of the manifest pair. snapshot_upgrade_metadata() first: when a
      # stale row is the run's only mutation, it is also the last moment the
      # pre-run manifest pair can be captured for rollback.
      if [[ "$AGENT_DRY_RUN" != true ]] && \
         upgrade_manifest_mutation_allowed "$manifest_file" "$rel"; then
        snapshot_upgrade_metadata
        repair_stale_manifest_entry "$metadata_file" "$manifest_file" "$rel"
        info "Dropped stale bytecode manifest row: $rel"
      else
        info "Would drop stale bytecode manifest row: $rel"
      fi
      return 0 ;;
    regular-file) ;;
    *)
      warn "Preserved bytecode path requiring review ($state): $rel"
      record_upgrade_result skipped-conflict "$rel"
      return 0 ;;
  esac
  if [[ -z "$recorded" || "$recorded" != "$(sha256_file "$path")" ]]; then
    warn "Preserved customized bytecode path: $rel"
    info "No deletion was performed; the manifest row still records this path."
    record_upgrade_result skipped-customized "$rel"
    return 0
  fi
  if [[ "$rel" != bin/* ]]; then
    if [[ "$AGENT_DRY_RUN" == true ]]; then
      info "Would drop the manifest row and preserve this bytecode path outside bin/: $rel"
      return 0
    fi
    snapshot_upgrade_metadata
    repair_stale_manifest_entry "$metadata_file" "$manifest_file" "$rel"
    info "Preserved bytecode path outside bin/: $rel"
    return 0
  fi
  if [[ "$AGENT_DRY_RUN" == true ]]; then
    info "Would remove stale bytecode artifact: $rel"
    record_upgrade_result removed "$rel"
    return 0
  fi
  if ! upgrade_manifest_mutation_allowed "$manifest_file" "$rel"; then
    return 0
  fi
  ensure_upgrade_transaction "$TARGET"
  snapshot_upgrade_metadata
  backup_file "$path" "$TARGET" || return 1
  if ! rm -f "$path"; then
    error "Could not remove stale bytecode artifact: $rel"
    return 1
  fi
  repair_stale_manifest_entry "$metadata_file" "$manifest_file" "$rel"
  remove_empty_retired_dirs "$(dirname "$path")" "$TARGET"
  success "Removed stale bytecode artifact: $rel"
  record_upgrade_result removed "$rel"
}

# Drop every manifest row matching *__pycache__* or *.pyc, removing the
# corresponding file when retire_bytecode_path() can prove Rig installed it.
# Rows are read from both halves of the manifest pair: the text file carries
# the recorded hash, the JSON companion can outlive it after a partial write.
retire_manifest_bytecode_paths() {
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  local manifest_file="$MANIFEST_FILE" metadata_file="${MANIFEST_FILE}.json"
  local candidates="$RIG_RUN_TMPDIR/bytecode-paths" rel
  [[ -f "$manifest_file" ]] || return 0
  if ! python3 - "$manifest_file" "$metadata_file" > "$candidates" <<'PYEOF'
import json
import os
import sys

manifest_file, metadata_file = sys.argv[1:]
rels = set()
try:
    with open(manifest_file) as fh:
        for line in fh:
            fields = line.rstrip("\n").split(None, 1)
            if len(fields) == 2:
                rels.add(fields[1])
except OSError:
    pass
if os.path.isfile(metadata_file):
    try:
        with open(metadata_file) as fh:
            entries = json.load(fh).get("entries", {})
    except (OSError, ValueError):
        entries = {}
    if isinstance(entries, dict):
        rels.update(rel for rel in entries if isinstance(rel, str))
for rel in sorted(rels):
    if rel.startswith("/") or ".." in rel.split("/"):
        continue
    sys.stdout.buffer.write(rel.encode("utf-8") + b"\0")
PYEOF
  then
    warn "Could not inspect the manifest for bytecode rows; leaving them in place."
    return 0
  fi
  while IFS= read -r -d '' rel; do
    case "$rel" in
      *__pycache__*|*.pyc) ;;
      *) continue ;;
    esac
    retire_bytecode_path "$rel" || return 1
  done < "$candidates"
  return 0
}

# Install a single Rig-owned hook script into .git/hooks/ during a stealth
# install/upgrade (issue #444, lane 444-G). .git/hooks/ sits outside git
# tracking and outside the manifest's normal template-copy path, so a plain
# `cp` here could silently destroy a hand-written or third-party hook with
# no manifest record and no backup. This routes the write through the same
# manifest + backup/journal machinery every other Rig-owned artifact uses:
#
#   - Destination missing              → first install, no backup needed.
#   - Destination is a symlink         → never followed/inspected; treated
#                                         as customized (same no-follow rule
#                                         copy_file() uses for other assets).
#   - No manifest entry for this hook  → never verified as Rig-installed;
#                                         treated as customized/foreign.
#   - Manifest entry, hash matches     → unmodified Rig-installed hook.
#   - Manifest entry, hash differs     → user has customized this hook.
#
# Interactive/noninteractive (non-agent) runs keep the existing overwrite
# behavior unchanged — the hook is always installed — but a customized hook
# is now backed up first via backup_file(), and every write updates the
# manifest so future runs can detect drift. Agent-upgrade mode
# (AGENT_MODE=apply) never overwrites a customized hook: it refuses and
# reports the path in conflicts[] via the existing skipped-customized
# classification, matching the refusal contract used elsewhere in #444.
_stealth_install_git_hook() {
  local hook_src="$1" hook_dest="$2" hook_name="$3"
  local rel=".git/hooks/${hook_name}"
  local storage_rel="hooks/${hook_name}"
  local customized=false
  local src_hash
  src_hash="$(sha256_file "$hook_src")"

  if [[ -L "$hook_dest" ]]; then
    customized=true
  elif [[ -f "$hook_dest" ]]; then
    local dest_hash manifest_hash
    dest_hash="$(sha256_file "$hook_dest")"
    if [[ -n "$src_hash" && "$dest_hash" == "$src_hash" ]]; then
      write_manifest_entry "$dest_hash" "$rel" "$MANIFEST_FILE" "$hook_dest"
      record_upgrade_result up-to-date "$rel"
      return 0
    fi
    manifest_hash="$(read_manifest_hash "$rel" "$MANIFEST_FILE")"
    if [[ -z "$manifest_hash" ]]; then
      # No manifest baseline yet -- e.g. this hook was installed by a Rig
      # version before hook manifest tracking existed. Unlike a real hash
      # mismatch, this alone doesn't mean customized: fall back to comparing
      # against the INCOMING hook directly, matching _copy_file_upgrade()'s
      # own no-manifest-entry handling for every other Rig-owned file
      # (issue #495) -- an installed hook that already matches what would be
      # installed is not a customization, just a missing baseline, and
      # should never be permanently misreported as needing manual review.
      if [[ "$dest_hash" == "$src_hash" ]]; then
        write_manifest_entry "$dest_hash" "$rel" "$MANIFEST_FILE" "$hook_dest"
        record_upgrade_result up-to-date "$rel"
        return 0
      fi
      customized=true
    elif [[ "$dest_hash" != "$manifest_hash" ]]; then
      customized=true
    fi
  elif [[ -e "$hook_dest" ]]; then
    # Exists but is neither a regular file nor a symlink (e.g. a directory) —
    # treat as customized/unsafe rather than guessing.
    customized=true
  fi

  if [[ "$customized" == true ]]; then
    # agent-plan (AGENT_MODE=plan) must detect and report this conflict via
    # the same skipped-customized classification agent-upgrade (AGENT_MODE=
    # apply) refuses on — otherwise agent-plan could report status:"success"
    # right before agent-upgrade refuses on the identical project (issue
    # #458). Detection above always runs; only the actual overwrite below is
    # gated on AGENT_DRY_RUN, so plan mode reports without ever writing.
    if [[ "$AGENT_MODE" == "apply" || "$AGENT_MODE" == "plan" ]]; then
      warn "Stealth: customized git hook preserved (agent-upgrade refuses to overwrite): $rel"
      record_upgrade_result skipped-customized "$rel"
      return 0
    fi
    warn "Stealth: customized or unrecognized git hook detected: $rel"
    echo "  A backup will be saved to .rig-backup/ (or the external backups/ dir) before installing the Rig hook."
  fi

  # Routes through the same no-follow, refuse-on-symlink choke point every
  # other direct-writer mutation uses (issue #470/#471's review found this
  # hand-rolled -f/-L/-e check had a gap: a symlinked .git/hooks/<name>
  # matched neither branch, so no backup/journal happened here, yet the cp
  # below still ran — cp follows an existing symlink and silently overwrites
  # whatever it points to, in place, with no recovery path, even if that
  # target lives outside the project entirely. A dangling symlink hit the
  # same gap and crashed the installer mid-transaction under set -e.
  #
  # Calls guard_destination_before_write() directly, NOT the
  # upgrade_prepare_mutation() wrapper -- that wrapper only runs under
  # COLLISION_STRATEGY==upgrade, but this function installs hooks under
  # every strategy (merge is the default for every fresh install). Retro-
  # audit finding, found by /rig-surface-review's first real end-to-end
  # run: calling the wrapper here made this whole check a silent no-op
  # under merge/skip/overwrite/interactive, so the #451 symlink-refusal
  # fix never actually applied outside an explicit --strategy upgrade run.
  guard_destination_before_write "$GIT_COMMON_DIR" "$hook_dest" "$storage_rel" || return 0
  # Capture the pre-state before the write. This function never routes through
  # copy_file()/_upgrade_write(), so without an explicit record a stealth
  # .git/hooks/ rewrite sits entirely outside the rollback contract: the hook
  # is replaced and its manifest entry updated, but `rig upgrade rollback`
  # reports a clean success while silently leaving the new hook in place. In
  # stealth mode those hooks ARE the Rig — gitleaks scanning, commit-msg
  # validation, PROGRESS logging — so a user rolling back precisely because a
  # new hook broke their workflow would be told it worked and keep it.
  local _gh_pre_hash="" _gh_pre_mode="" _gh_pre_type="" _gh_backup=""
  if upgrade_report_enabled; then
    _gh_pre_type="$(upgrade_path_type "$hook_dest")"
    if [[ "$_gh_pre_type" == file ]]; then
      _gh_pre_hash="$(sha256_file "$hook_dest")"
      _gh_pre_mode="$(manifest_artifact_mode "$hook_dest")"
    fi
  fi
  # agent-plan: classification only, never write the hook file.
  [[ "$AGENT_DRY_RUN" == true ]] || cp "$hook_src" "$hook_dest"
  [[ "$AGENT_DRY_RUN" == true ]] || chmod +x "$hook_dest"
  if [[ "$AGENT_DRY_RUN" != true ]] && upgrade_report_enabled; then
    [[ -n "$BACKUP_DIR" && -f "$BACKUP_DIR/$storage_rel" ]] && _gh_backup="$BACKUP_DIR/$storage_rel"
    local _gh_op="modified"
    [[ "$_gh_pre_type" == absent ]] && _gh_op="created"
    record_report_artifact "$_gh_op" "$GIT_COMMON_DIR" "$storage_rel" \
      "$_gh_pre_hash" "$_gh_pre_mode" "$_gh_pre_type" \
      "$(sha256_file "$hook_dest")" "$(manifest_artifact_mode "$hook_dest")" "file" \
      "$_gh_backup"
  fi
  write_manifest_entry "$(sha256_file "$hook_dest")" "$rel" "$MANIFEST_FILE" "$hook_dest"
  local _stealth_expected
  _stealth_expected="$(expected_write_descriptor "$hook_src" "$hook_dest" "" "$rel")"
  success "Stealth: installed $hook_name → .git/hooks/"
  record_upgrade_result updated "$rel" "" "$_stealth_expected"
}

# ── PRE-INSTALL BASELINE (#1075) ─────────────────────────────────────────────
# Capture the pre-install state exactly once per layer, before its first write.
# `begin` never overwrites a published baseline; `finish` runs on the same
# success gate that writes .rig-state.json and fills the `after` descriptors.
# Upgrade, agent-plan, preflight, and --recover mutate an existing layer, so
# they never start a baseline.
baseline_capture_begin() {
  [[ "$AGENT_DRY_RUN" == true || "$COLLISION_STRATEGY" == upgrade ||
     "$RECOVER_ONLY" == true || "$PREFLIGHT_ONLY" == true ]] && return 0
  python3 "$SCRIPT_DIR/installer/install-baseline.py" begin \
    --installer-version "$INSTALLER_VERSION" "$@"
}

baseline_capture_finish() {
  local file="$1"
  # An upgrade or recovery must never finalize a stale staging record: its
  # `after` bytes would describe the upgraded tree, not the first install.
  [[ "$AGENT_DRY_RUN" == true || "$COLLISION_STRATEGY" == upgrade ||
     "$RECOVER_ONLY" == true || "$PREFLIGHT_ONLY" == true ]] && return 0
  [[ -e "${file}.staging" ]] || return 0
  python3 "$SCRIPT_DIR/installer/install-baseline.py" finish --file "$file" \
    || { error "Could not finalize the pre-install baseline at $file."; return 1; }
}

# #1075: an upgrade that creates a layer has no pre-install state to capture
# after the fact. Say so explicitly instead of leaving a silently
# un-uninstallable install; the uninstall planner will refuse with an
# inventory for this layer (the documented no-baseline rule).
warn_upgrade_without_baseline() {
  [[ "$COLLISION_STRATEGY" == upgrade && "$AGENT_DRY_RUN" != true ]] || return 0
  if [[ "$DO_GLOBAL" == true && "$GLOBAL_AGENT" != none ]]; then
    if has_agent "$GLOBAL_AGENT" claude &&
       [[ ! -e "$HOME/.rig/install-baselines/global-claude.json" ]]; then
      warn "Global Claude layer has no pre-install baseline; it cannot be cleanly uninstalled."
    fi
    if has_agent "$GLOBAL_AGENT" codex &&
       [[ ! -e "$HOME/.rig/install-baselines/global-codex.json" ]]; then
      warn "Global Codex layer has no pre-install baseline; it cannot be cleanly uninstalled."
    fi
  fi
  if [[ "$DO_PROJECT" == true && "$PROJECT_AGENT" != none ]]; then
    local rig_dir="$TARGET/.rig"
    if [[ "$RIG_TRACKING" == external || "$RIG_TRACKING" == stealth ]]; then
      rig_dir="$EXTERNAL_RIG_DIR"
    fi
    [[ -e "$rig_dir/memory/install-baseline.json" ]] ||
      warn "Project layer has no pre-install baseline; it cannot be cleanly uninstalled."
  fi
}

# ── VERSIONED UPGRADE MIGRATIONS (#925) ──────────────────────────────────────
# The ordered chain in installer/migrations/ replaces proving a historical base
# by rendering old release tags. installer/migrations.py owns the chain and
# records every id it applies in the layer's #924 state file; install.sh owns
# the upgrade transaction, so the chain runs here -- under the global writer
# lock and before the copy loop -- and this script supplies the two things the
# runner deliberately does not do:
#
#   * the pre-run installed version, read from the live stamp (or the state
#     record for a global layer, which has no .rig/VERSION) before this run
#     rewrites it. The record's installer_version names the version that
#     *completed* the last run, so passing it back would hide a step's FLOOR on
#     the first post-#924 upgrade;
#   * the manifest baseline and a report entry for every path a step rewrote,
#     so a later upgrade does not report the migrated file as customized.
#
# Fail closed but read-only first: `plan` runs the same selection and FLOOR
# checks without writing, so below-floor, state-from-newer-installer and a
# precondition mismatch abort before the runner (or the copy loop) touches a
# single file. A refusal relays the runner's canonical JSON error verbatim.
#
# Only a layer with an existing state record can migrate: a pre-#924 layer has
# nowhere to record an id and no pre-run version to check a FLOOR against, so
# it keeps the legacy copy-loop behavior and gets its first record at the end
# of this run.
#
# The only shipped step migrates the *global* brain and declares
# `LAYER = "global"`, so the runner reads the layer from the state record and
# never offers it a project root (whose user-owned CLAUDE.md shares the
# filename). The same helper is wired for the two global layers and the
# project layer; a project layer with no applicable step still runs plan/apply
# as a true no-op, and a project-layer step declares `LAYER = "project"`.
upgrade_migrations_version_le() {
  python3 - "$1" "$2" <<'PY'
import re
import sys

def parse(value):
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", value or "")
    return tuple(int(part) for part in match.groups()) if match else None

left, right = parse(sys.argv[1]), parse(sys.argv[2])
raise SystemExit(0 if left is not None and right is not None and left <= right else 1)
PY
}

# Print the version this layer was at before the run. The live stamp wins when
# the layer has one; a global layer only has the state record, which has not
# been rewritten yet at this point in the run. Exit 1 when neither is usable.
upgrade_migrations_pre_run_version() {
  python3 - "$1" "${2:-}" <<'PY'
import json
import re
import sys

state_path, stamp_path = sys.argv[1:3]
version = re.compile(r"^\d+\.\d+\.\d+$")
if stamp_path:
    try:
        with open(stamp_path, "r", encoding="utf-8") as handle:
            value = handle.read().strip()
    except (OSError, UnicodeError):
        value = ""
    if version.match(value):
        print(value)
        raise SystemExit(0)
try:
    with open(state_path, "r", encoding="utf-8") as handle:
        value = json.load(handle).get("installer_version")
except (OSError, UnicodeError, ValueError):
    raise SystemExit(1)
if not isinstance(value, str) or not version.match(value):
    raise SystemExit(1)
print(value)
PY
}

upgrade_migrations_refuse() {
  local label="$1" error_file="$2"
  error "Versioned migrations refused the ${label} layer; the upgrade stopped before any file in that layer was copied."
  if [[ -s "$error_file" ]]; then
    cat "$error_file" >&2
  else
    printf '%s\n' '{"error":{"code":"migration-refused","message":"the migration runner refused this layer"},"ok":false}' >&2
  fi
}

# run_upgrade_migrations LABEL STATE ROOT MANIFEST BASE [VERSION-STAMP] [EXTERNAL-RIG-DIR]
# EXTERNAL-RIG-DIR is the project layer's relocated `.rig/` tree under
# external/stealth tracking. Paths a project step rewrites there are outside
# ROOT, so the wiring maps them to their manifest key `.rig/<rel>` and uses the
# external directory as the report/backup base instead of dropping the row.
run_upgrade_migrations() {
  local label="$1" state="$2" root="$3" manifest_file="$4" base="$5"
  local stamp="${6:-}" external_root="${7:-}"
  [[ "$COLLISION_STRATEGY" == upgrade ]] || return 0
  # agent-plan classifies only: it must not write state, manifest, or files.
  [[ "$AGENT_DRY_RUN" != true ]] || return 0
  [[ -f "$state" ]] || return 0
  [[ -n "$base" && -n "$manifest_file" ]] || return 0
  [[ -n "$INSTALLER_VERSION" && "$INSTALLER_VERSION" != unknown ]] || return 0

  local version plan_file error_file apply_file
  if ! version="$(upgrade_migrations_pre_run_version "$state" "$stamp")"; then
    warn "Versioned migrations skipped for the ${label} layer: its pre-run version is unknown."
    return 0
  fi
  # A downgrade has no forward chain to run. Refuse to spend the chain's
  # invalid-range error on it: the legacy copy path has always allowed the tree
  # to be rewritten downward.
  if ! upgrade_migrations_version_le "$version" "$INSTALLER_VERSION"; then
    warn "Versioned migrations skipped for the ${label} layer: ${version} is newer than installer ${INSTALLER_VERSION}."
    return 0
  fi

  plan_file="$(rig_temp_file "migrations-plan-${label//[^A-Za-z0-9]/_}")"
  error_file="$(rig_temp_file "migrations-error-${label//[^A-Za-z0-9]/_}")"
  if ! python3 "$SCRIPT_DIR/installer/migrations.py" plan \
      --state "$state" --root "$root" \
      --from "$version" --to "$INSTALLER_VERSION" --json \
      >"$plan_file" 2>"$error_file"; then
    upgrade_migrations_refuse "$label" "$error_file"
    return 2
  fi
  # A mismatch is a plan decision, not a runner failure, so surface it in the
  # same structured shape before apply can record an earlier step.
  if ! python3 - "$plan_file" >/dev/null <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    plan = json.load(handle)
steps = plan.get("steps") or []
for step in steps:
    if step.get("status") == "mismatch":
        refusal = {
            "ok": False,
            "error": {
                "code": "precondition-mismatch",
                "message": "migration %s refuses this layer: %s"
                % (step.get("id"), step.get("reason") or "no reason given"),
                "migration": step.get("id"),
                "reason": step.get("reason") or "",
                "requested": "%s -> %s" % (plan.get("from"), plan.get("to")),
                "applied": [],
            },
        }
        sys.stderr.write(
            json.dumps(refusal, sort_keys=True, separators=(",", ":")) + "\n"
        )
        raise SystemExit(3)
PY
  then
    # The mismatch branch already wrote its canonical JSON to stderr; the
    # helper only needs to add the human line and stop.
    error "Versioned migrations refused the ${label} layer; the upgrade stopped before any file in that layer was copied."
    return 2
  fi
  # Always run `apply`, even when every step is already recorded. The runner
  # writes nothing for a completed chain, and its recorded-step report carries
  # the read-only precondition details a provenance repair needs; gating on
  # "unrecorded steps exist" is exactly what left a stale baseline unhealed
  # after a crash (review F2).
  # Before apply writes anything, inspect every path the plan says a step
  # may rewrite or create as a sidecar and back up an existing one. The
  # migration step refuses to replace an existing .rig-new whose exact bytes
  # are not already in this backup, and a rewritten brain needs a backup for
  # `rig upgrade rollback` to restore it. The report below records the real
  # pre-state (never a hardcoded "absent") plus the actual lstat-verified
  # absence proof for a genuine create.
  local sidecar_pre_file
  sidecar_pre_file="$(rig_temp_file "migrations-sidecar-pre-${label//[^A-Za-z0-9]/_}")"
  if ! python3 - "$plan_file" "$root" "$base" "$external_root" >"$sidecar_pre_file" <<'PY'
import hashlib
import json
import os
import sys

plan_path, root, base, external = sys.argv[1:5]
root_abs = os.path.abspath(root)
base_abs = os.path.abspath(base)
external_abs = os.path.abspath(external) if external else ""

def map_path(path):
    """Return (manifest_rel, report_rel, report_base) for a step-written path."""
    path_abs = os.path.abspath(path)
    layer_rel = os.path.relpath(path_abs, root_abs)
    if layer_rel != ".." and not layer_rel.startswith(".." + os.sep):
        return layer_rel, os.path.relpath(path_abs, base_abs), base_abs
    if external_abs:
        ext_rel = os.path.relpath(path_abs, external_abs)
        if ext_rel != ".." and not ext_rel.startswith(".." + os.sep):
            return ".rig/" + ext_rel, ext_rel, external_abs
    return None

with open(plan_path, "r", encoding="utf-8") as handle:
    plan = json.load(handle)
seen = set()
for step in plan.get("steps") or []:
    if step.get("status") != "apply":
        continue
    details = step.get("details") or {}
    candidates = []
    sidecar = details.get("sidecar")
    if isinstance(sidecar, str) and sidecar:
        candidates.append(("sidecar", os.path.abspath(sidecar)))
    path = details.get("path")
    # A step that returns `sidecar` is preserving the existing path; only a
    # rewrite plan without a sidecar replaces the target itself.
    if (isinstance(path, str) and path
            and not (isinstance(sidecar, str) and sidecar)):
        candidates.append(("path", os.path.abspath(path)))
    for kind, target in candidates:
        if (kind, target) in seen:
            continue
        seen.add((kind, target))
        mapped = map_path(target)
        if mapped is None:
            continue
        layer_rel, base_rel, report_base = mapped
        if any(part in ("", ".", "..") for part in layer_rel.split(os.sep)):
            continue
        if any(part in ("", ".", "..") for part in base_rel.split(os.sep)):
            continue
        if os.path.islink(target):
            state = "symlink"
        elif os.path.isdir(target):
            state = "directory"
        elif os.path.isfile(target):
            state = "file"
        elif os.path.lexists(target):
            state = "other"
        else:
            state = "absent"
        digest = ""
        mode = ""
        if state == "file":
            with open(target, "rb") as handle:
                digest = hashlib.sha256(handle.read()).hexdigest()
            mode = oct(os.stat(target, follow_symlinks=False).st_mode & 0o777)[2:]
        print("\x1e".join((kind, target, layer_rel, base_rel, report_base,
                           state, digest, mode)))
PY
  then
    error "Versioned migrations could not inspect paths for the ${label} layer; no file was written."
    return 2
  fi
  # The env base a step uses to verify an overwritten sidecar's backup must
  # match the base backup_file actually used. Default to the layout's backup
  # base (the relocated external rig tree when project .rig/ lives there, the
  # layer base otherwise), then record every backed-up sidecar's base/dir pair;
  # a single layer can have sidecars under both its root and its external rig
  # tree, and each pair lives under its own transaction directory.
  local migration_backup_base="$base"
  [[ -n "$external_root" ]] && migration_backup_base="$external_root"
  local migration_pre_file migration_backup_pairs=""
  migration_pre_file="$(rig_temp_file "migrations-pre-${label//[^A-Za-z0-9]/_}")"
  : > "$migration_pre_file"
  if [[ -s "$sidecar_pre_file" ]]; then
    local sp_kind sp_path sp_layer_rel sp_base_rel sp_report_base sp_state sp_hash sp_mode sp_backup_path
    while IFS=$'\x1e' read -r sp_kind sp_path sp_layer_rel sp_base_rel sp_report_base sp_state sp_hash sp_mode; do
      [[ -n "$sp_path" ]] || continue
      [[ -n "$sp_report_base" ]] || sp_report_base="$base"
      sp_backup_path=""
      if [[ "$sp_state" == "file" ]]; then
        if ! backup_file "$sp_path" "$sp_report_base"; then
          error "Versioned migrations could not back up ${sp_kind} ${sp_layer_rel}; refusing to overwrite it."
          return 2
        fi
        sp_backup_path="${BACKUP_DIR:-}/${sp_base_rel}"
        migration_backup_base="$sp_report_base"
        if [[ "$sp_kind" == "sidecar" ]]; then
          migration_backup_pairs="${migration_backup_pairs}${sp_report_base}"$'\x1e'"${BACKUP_DIR:-}"$'\n'
        fi
      elif [[ "$sp_state" != "absent" && "$sp_kind" == "sidecar" ]]; then
        error "Versioned migrations refuse to overwrite a ${sp_state} sidecar: ${sp_layer_rel}"
        return 2
      fi
      printf '%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\n' \
        "$sp_kind" "$sp_path" "$sp_layer_rel" "$sp_base_rel" "$sp_report_base" \
        "$sp_state" "$sp_hash" "$sp_mode" "$sp_backup_path" >> "$migration_pre_file"
    done < "$sidecar_pre_file"
  fi
  local migration_backup_pairs_json=""
  if [[ -n "$migration_backup_pairs" ]]; then
    if ! migration_backup_pairs_json="$(MIG_PAIRS="$migration_backup_pairs" python3 - <<'PY'
import json
import os

pairs = []
seen = set()
for line in os.environ.get("MIG_PAIRS", "").split("\n"):
    if "\x1e" not in line:
        continue
    base, directory = line.split("\x1e", 1)
    key = (base, directory)
    if base and directory and key not in seen:
        seen.add(key)
        pairs.append({"base": base, "dir": directory})
print(json.dumps(pairs, separators=(",", ":")))
PY
)"; then
      error "Versioned migrations could not encode sidecar backup bases for the ${label} layer."
      return 2
    fi
  fi

  apply_file="$(rig_temp_file "migrations-apply-${label//[^A-Za-z0-9]/_}")"
  if ! RIG_MIGRATION_BACKUP_BASE="$migration_backup_base" RIG_MIGRATION_BACKUP_DIR="${BACKUP_DIR:-}" \
      RIG_MIGRATION_BACKUP_PAIRS="$migration_backup_pairs_json" \
      python3 "$SCRIPT_DIR/installer/migrations.py" apply \
      --state "$state" --root "$root" \
      --from "$version" --to "$INSTALLER_VERSION" --json \
      >"$apply_file" 2>"$error_file"; then
    upgrade_migrations_refuse "$label" "$error_file"
    return 2
  fi

  # The runner records the ids and rewrites the files; this loop restores the
  # two layer facts it does not touch. A path a step rewrote must get a new
  # manifest baseline (or the next upgrade calls it customized) and a report
  # entry (or the change is invisible to the run's journal). A sidecar the step
  # created is reported but stays out of the manifest: it is not Rig-owned.
  local status layer_rel base_rel path pre_hash post_hash step_id post_mode rows
  local pre_type pre_mode absence_proof report_base backup_path
  if ! rows="$(python3 - "$apply_file" "$root" "$base" "$migration_pre_file" \
      "$external_root" <<'PY'
import hashlib
import json
import os
import sys

apply_path, root, base, pre_path, external = sys.argv[1:6]
root_abs = os.path.abspath(root)
base_abs = os.path.abspath(base)
external_abs = os.path.abspath(external) if external else ""

def digest(path):
    try:
        with open(path, "rb") as handle:
            return hashlib.sha256(handle.read()).hexdigest()
    except OSError:
        return ""

def map_path(path):
    """Return (manifest_rel, report_rel, report_base) for a step-written path."""
    path_abs = os.path.abspath(path)
    layer_rel = os.path.relpath(path_abs, root_abs)
    if layer_rel != ".." and not layer_rel.startswith(".." + os.sep):
        return layer_rel, os.path.relpath(path_abs, base_abs), base_abs
    if external_abs:
        ext_rel = os.path.relpath(path_abs, external_abs)
        if ext_rel != ".." and not ext_rel.startswith(".." + os.sep):
            return ".rig/" + ext_rel, ext_rel, external_abs
    return None

def valid_rel(rel):
    return not any(part in ("", ".", "..") for part in rel.split(os.sep))

pre_records = {}
with open(pre_path, "r", encoding="utf-8") as handle:
    for raw in handle:
        raw = raw.rstrip("\n")
        if not raw:
            continue
        fields = raw.split("\x1e")
        if len(fields) != 9:
            continue
        (sp_kind, sp_path, sp_layer, sp_base, sp_report_base, sp_state,
         sp_hash, sp_mode, sp_backup) = fields
        record = {
            "kind": sp_kind,
            "path": sp_path,
            "layer": sp_layer,
            "base": sp_base,
            "report_base": sp_report_base,
            "state": sp_state,
            "hash": sp_hash,
            "mode": sp_mode,
            "backup": sp_backup,
        }
        pre_records[os.path.abspath(sp_path)] = record

with open(apply_path, "r", encoding="utf-8") as handle:
    result = json.load(handle)
for step in result.get("steps") or []:
    status = step.get("status")
    if status not in ("applied", "skipped", "already-applied"):
        continue
    step_id = step.get("id") or ""
    details = step.get("details")
    if not isinstance(details, dict):
        continue
    path = details.get("path")
    if not isinstance(path, str) or os.path.islink(path) or not os.path.isfile(path):
        continue
    # Two rels: the manifest and the copy loop key a layer file relative to the
    # layer root ("CLAUDE.md"); the upgrade report keys it relative to the
    # guard base actually written (".claude/CLAUDE.md"). Using the base rel for
    # the manifest writes a phantom ".claude/CLAUDE.md" key and leaves the real
    # row stale, which is the #1115 review's F1. Under external/stealth project
    # tracking a `.rig/` rewrite lives outside the target root at
    # $EXTERNAL_RIG_DIR; its manifest key is `.rig/<rel>` and its report/backup
    # base is that external directory.
    sidecar = details.get("sidecar")
    if isinstance(sidecar, str) and os.path.isfile(sidecar):
        # A preserved brain: only the first run creates the sidecar, and the
        # brain's manifest baseline must never be re-pointed at user content.
        if status != "applied":
            continue
        side_map = map_path(sidecar)
        if side_map is None:
            continue
        side_layer, side_base, side_report_base = side_map
        if not valid_rel(side_layer) or not valid_rel(side_base):
            continue
        pre = pre_records.get(os.path.abspath(sidecar))
        if pre is None:
            pre_type, pre_hash, pre_mode, proof, pre_backup = "unknown", "", "", "", ""
        else:
            pre_type = pre.get("state") or "unknown"
            pre_hash = pre.get("hash") or ""
            pre_mode = pre.get("mode") or ""
            pre_backup = pre.get("backup") or ""
            proof = "lstat" if pre_type == "absent" else ""
        print("\x1e".join(("sidecar", side_layer, side_base, sidecar,
                           pre_hash, digest(sidecar), step_id, pre_type,
                           pre_mode, proof, side_report_base, pre_backup)))
        continue
    mapped = map_path(path)
    if mapped is None:
        continue
    layer_rel, base_rel, step_report_base = mapped
    if not valid_rel(layer_rel) or not valid_rel(base_rel):
        continue
    pre_hash = details.get("previous_sha256") if status == "applied" else ""
    if not isinstance(pre_hash, str):
        pre_hash = ""
    pre = pre_records.get(os.path.abspath(path)) if status == "applied" else None
    pre_mode = ""
    pre_backup = ""
    if pre is not None:
        if pre.get("hash"):
            pre_hash = pre.get("hash")
        pre_mode = pre.get("mode") or ""
        pre_backup = pre.get("backup") or ""
    print("\x1e".join((status, layer_rel, base_rel, path, pre_hash,
                       digest(path), step_id, "", pre_mode, "",
                       step_report_base, pre_backup)))
PY
)"; then
    error "Versioned migrations applied to the ${label} layer but their result could not be read; the manifest was not refreshed."
    return 2
  fi
  if [[ -z "$rows" ]]; then
    return 0
  fi
  while IFS=$'\x1e' read -r status layer_rel base_rel path pre_hash post_hash step_id pre_type pre_mode absence_proof report_base backup_path; do
    [[ -n "$path" ]] || continue
    [[ -n "$report_base" ]] || report_base="$base"
    post_mode="$(manifest_artifact_mode "$path")"
    if [[ "$status" == "sidecar" ]]; then
      if [[ "$pre_type" == "absent" ]]; then
        record_report_artifact "created" "$report_base" "$base_rel" \
          "" "" "absent" "$post_hash" "$post_mode" "file" "" "$absence_proof"
      elif [[ "$pre_type" == "file" ]]; then
        [[ -n "$backup_path" ]] || backup_path="${report_base%/}/.rig-backup/.in-progress/${base_rel}"
        record_report_artifact "modified" "$report_base" "$base_rel" \
          "$pre_hash" "$pre_mode" "file" "$post_hash" "$post_mode" "file" "$backup_path"
      else
        error "Versioned migrations recorded an unsafe sidecar pre-state for ${layer_rel}: ${pre_type}"
        return 2
      fi
      info "Migration sidecar written: ${layer_rel}"
      continue
    fi
    if [[ "$status" == "applied" ]]; then
      record_report_artifact "modified" "$report_base" "$base_rel" \
        "$pre_hash" "${pre_mode:-$post_mode}" "file" "$post_hash" "$post_mode" "file" "$backup_path"
      if ! write_manifest_entry "$post_hash" "$layer_rel" "$manifest_file" "$path"; then
        error "Versioned migrations rewrote ${layer_rel} but its manifest entry could not be written."
        return 2
      fi
      if ! record_migration_baseline "$layer_rel" "$path" "$post_hash" \
          "$step_id" "$manifest_file"; then
        error "Versioned migrations rewrote ${layer_rel} but its migration baseline could not be recorded."
        return 2
      fi
      mark_written_this_run "$path"
      success "Migrated: ${layer_rel} (versioned migration chain)"
      continue
    fi
    # skipped / already-applied: the id is recorded, but a crash between the
    # runner's atomic replace and this manifest write leaves the baseline
    # stale. A re-run must heal it instead of reporting a no-op forever. The
    # step's current shape is the authority: these rows only exist when the
    # precondition named a regular file as already the shipped content.
    if [[ "$(read_manifest_hash "$layer_rel" "$manifest_file")" != "$post_hash" ]]; then
      if ! write_manifest_entry "$post_hash" "$layer_rel" "$manifest_file" "$path"; then
        error "Versioned migrations could not repair the manifest baseline for ${layer_rel}."
        return 2
      fi
      mark_written_this_run "$path"
      info "Repaired manifest baseline: ${layer_rel}"
    fi
    # Backfill or heal the recorded migration baseline even on a no-op
    # replay: a state id recorded by an older slice, or before a crash, may
    # have no baseline blob beside the manifest yet. The helper leaves the
    # metadata and blob byte-identical when the record is already current.
    # Caveat for future steps: `path` is only a baseline here when the step's
    # contract guarantees the current bytes are the shipped shape; a step
    # returning `path` for an already-applied step over user-edited bytes must
    # not reach this backfill (0001 cannot hit that today).
    if ! record_migration_baseline "$layer_rel" "$path" "$post_hash" \
        "$step_id" "$manifest_file"; then
      error "Versioned migrations could not record the migration baseline for ${layer_rel}."
      return 2
    fi
  done <<< "$rows"
  return 0
}

# ── BASE BRANCH PRE-FLIGHT ───────────────────────────────────────────────────
# Reject an unusable base branch before the global layer writes anything
# (issue #659). The project layer re-resolves it once the target is final;
# this only covers what is already known from the flags.
if [[ "$DO_PROJECT" == true ]]; then
  if [[ -n "$_FLAG_BASE_BRANCH" ]]; then
    require_supported_base_branch "$_FLAG_BASE_BRANCH"
  elif [[ -n "$_FLAG_TARGET" ]]; then
    require_configured_base_branch "$_FLAG_TARGET/CLAUDE.md" >/dev/null
  fi
fi

# ── GLOBAL LAYER ─────────────────────────────────────────────────────────────
if [[ "$DO_GLOBAL" == true && "$GLOBAL_AGENT" != none ]]; then
  if [[ "$AGENT_DRY_RUN" != true ]]; then
    acquire_global_writer_lock || exit 2
    if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
      recover_global_transactions || exit 2
    fi
  fi
  bold "── Global layer ──"
  blank

  CLAUDE_DIR="$CLAUDE_CONFIG_ROOT"
  CLAUDE_ROOT_PARENT="$(dirname "$CLAUDE_CONFIG_ROOT")"
  # Guard/backup base matches the pre-gate recovery above and the postflight
  # state write: $HOME for any root under it, the parent for an outside root.
  CLAUDE_GUARD_BASE="$(global_guard_base "$CLAUDE_CONFIG_ROOT")"
  SKILLS_DIR="$CLAUDE_DIR/skills"
  COMMANDS_DIR="$CLAUDE_DIR/commands"
  DEST_CLAUDE="$CLAUDE_DIR/CLAUDE.md"

  # #1075: capture the pre-install state before the first global write. A layer
  # that already carries a manifest or a state record is an upgrade, not a
  # first install, and is skipped here.
  if has_agent "$GLOBAL_AGENT" claude &&
     [[ ! -e "${GLOBAL_MANIFEST_FILE}.json" && ! -e "$GLOBAL_MANIFEST_FILE" &&
        ! -e "$CLAUDE_CONFIG_ROOT/.rig-state.json" ]]; then
    baseline_capture_begin --file "$HOME/.rig/install-baselines/global-claude.json" \
      --layer global --host claude --root "$CLAUDE_CONFIG_ROOT" \
      --templates "$GLOBAL_TEMPLATES" \
      || warn "Could not capture the pre-install Claude baseline; this layer cannot be cleanly uninstalled."
  fi
  if has_agent "$GLOBAL_AGENT" codex &&
     [[ ! -e "${CODEX_GLOBAL_MANIFEST_FILE}.json" && ! -e "$CODEX_GLOBAL_MANIFEST_FILE" &&
        ! -e "$CODEX_GLOBAL_ROOT/.rig-state.json" ]]; then
    baseline_capture_begin --file "$HOME/.rig/install-baselines/global-codex.json" \
      --layer global --host codex --root "$CODEX_GLOBAL_BASE" \
      --templates "$GLOBAL_TEMPLATES" --rel-prefix "$CODEX_GLOBAL_REL_PREFIX" \
      --agents-file "$CODEX_INSTRUCTION_ROOT/AGENTS.md" \
      || warn "Could not capture the pre-install Codex baseline; this layer cannot be cleanly uninstalled."
  fi

  if [[ "$RECOVER_ONLY" != true ]]; then
  # Point manifest helpers at the global manifest for this section.
  _SAVED_MANIFEST_FILE="$MANIFEST_FILE"
  MANIFEST_FILE="$GLOBAL_MANIFEST_FILE"

  # Decide "upgrade or first install" and park the pre-run manifest pair before
  # the first global write. Under the lock acquired above (issue #721).
  begin_global_upgrade_report

  # issue #463: must run BEFORE any write below. A legitimate content update
  # to an entry this run would otherwise silently overwrite a tampered/future
  # base_revision with the real running INSTALLER_VERSION via the normal
  # write_manifest_metadata() path, erasing the evidence before a later
  # check could see it — checking here, against the manifest exactly as it
  # exists before this run's own writes, is what agent-plan already gets for
  # free (it never writes at all); this gives agent-upgrade the same view.
  report_future_manifest_revisions "${GLOBAL_MANIFEST_FILE}.json" global

  # #828 slice 2 review: validate the Codex pointer layout before ANY global
  # write. A duplicate, unbalanced, or out-of-order marker pair must refuse the
  # layer without leaving skills, rules, or manifest entries under the Codex
  # root. The pointer write itself still takes its own backup below.
  if has_agent "$GLOBAL_AGENT" codex; then
    _codex_agents_file="$CODEX_INSTRUCTION_ROOT/AGENTS.md"
    if ! python3 "$SCRIPT_DIR/installer/codex-global-brain.py" check --file "$_codex_agents_file" >/dev/null; then
      error "Refusing to update the Codex global pointer block; $_codex_agents_file was left unchanged."
      exit 1
    fi
  fi

  # ── VERSIONED MIGRATIONS (#925) ────────────────────────────────────────────
  # Under the writer lock, before the first global copy. A refusal here exits
  # with the runner's canonical error and leaves the layer unwritten.
  if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
    if has_agent "$GLOBAL_AGENT" claude; then
      run_upgrade_migrations "global:claude" \
        "$CLAUDE_CONFIG_ROOT/.rig-state.json" "$CLAUDE_CONFIG_ROOT" \
        "$GLOBAL_MANIFEST_FILE" "$CLAUDE_GUARD_BASE" "" || exit 2
    fi
    if has_agent "$GLOBAL_AGENT" codex; then
      run_upgrade_migrations "global:codex" \
        "$CODEX_GLOBAL_ROOT/.rig-state.json" "$CODEX_GLOBAL_ROOT" \
        "$CODEX_GLOBAL_MANIFEST_FILE" "$CODEX_GLOBAL_BASE" "" || exit 2
    fi
  fi

  if has_agent "$GLOBAL_AGENT" claude; then
  if upgrade_prepare_directory "$CLAUDE_ROOT_PARENT" "$CLAUDE_DIR" ".claude"; then
    # agent-plan: classification only, never create the global Claude root.
    [[ "$AGENT_DRY_RUN" == true ]] || mkdir -p "$CLAUDE_DIR" "$SKILLS_DIR" "$COMMANDS_DIR"
  else
    info "Preserving conflicting global Claude root: .claude"
  fi

  if [[ "$INSTALL_NOTIFICATIONS" == true && "$AGENT_DRY_RUN" != true ]]; then
    # guard_destination_before_write() directly, NOT the upgrade_prepare_mutation()
    # wrapper -- that wrapper only runs under COLLISION_STRATEGY==upgrade, but
    # notifications can be installed under any strategy (--notifications works
    # alongside the default merge strategy too). Same gap and same fix as
    # _stealth_install_git_hook()'s guard_destination_before_write() call
    # (issue #451/#470/#471): under merge/skip/overwrite/interactive,
    # upgrade_prepare_mutation() silently no-ops and returns success without
    # ever checking for a symlinked or conflicting destination (issue #477).
    if guard_destination_before_write "$CLAUDE_GUARD_BASE" "$CLAUDE_DIR/bin/rig-notify" "bin/rig-notify"; then
      mkdir -p "$CLAUDE_DIR/bin"
      # Report the helper like any other global artifact. Nothing else in the
      # global layer touches it, so without this a notifications-only upgrade
      # mutates a global file and writes no report at all (#721 review).
      begin_direct_writer_report "$CLAUDE_GUARD_BASE" "$CLAUDE_DIR/bin/rig-notify" \
        "${CLAUDE_DIR#"$CLAUDE_GUARD_BASE"/}/bin/rig-notify"
      cp "$GLOBAL_TEMPLATES/bin/rig-notify" "$CLAUDE_DIR/bin/rig-notify"
      chmod +x "$CLAUDE_DIR/bin/rig-notify"
      finish_direct_writer_report
    else
      info "Skipped notification helper due to a conflicting destination or a failed backup."
    fi
    if guard_destination_before_write "$CLAUDE_GUARD_BASE" "$CLAUDE_DIR/settings.json" "settings.json"; then
      begin_direct_writer_report "$CLAUDE_GUARD_BASE" "$CLAUDE_DIR/settings.json" \
        "${CLAUDE_DIR#"$CLAUDE_GUARD_BASE"/}/settings.json"
      _notif_channel=terminal_bell
      [[ -n "${KITTY_WINDOW_ID:-}" ]] && _notif_channel=kitty
      [[ -n "${GHOSTTY_RESOURCES_DIR:-}" ]] && _notif_channel=ghostty
      [[ "${TERM_PROGRAM:-}" == iTerm.app ]] && _notif_channel=iterm2
      python3 - "$CLAUDE_DIR/settings.json" "$_notif_channel" "$CLAUDE_DIR" <<'PYEOF'
import json, os, shlex, sys, tempfile
p, channel, claude_dir = sys.argv[1:]
try:
    data = json.load(open(p)) if os.path.exists(p) else {}
except Exception as e:
    print(f"Invalid Claude settings JSON: {e}", file=sys.stderr); raise SystemExit(1)
data["preferredNotifChannel"] = channel
hooks = data.setdefault("hooks", {})
# Absolute resolved path (#706): a relocated CLAUDE_CONFIG_DIR must still
# produce a hook the provider can execute, without falling back to ~/.claude.
cmd = "bash " + shlex.quote(os.path.join(claude_dir, "bin", "rig-notify"))
# Replace a prior rig-notify command entry for the same event argument so a
# relocated path does not duplicate a stale ~/.claude hook.
def _stale_notify(item, arg):
    return any(
        isinstance(hook, dict)
        and hook.get("type") == "command"
        and str(hook.get("command", "")).endswith(f"/bin/rig-notify {arg}")
        for hook in item.get("hooks", [])
    ) if isinstance(item, dict) else False
for event, arg in (("Notification","notification"),("Stop","stop"),("SubagentStop","subagent-stop"),("PermissionRequest","permission-request")):
    entry={"hooks":[{"type":"command","command":f"{cmd} {arg}"}]}
    existing = hooks.setdefault(event, [])
    existing[:] = [item for item in existing if not _stale_notify(item, arg)]
    if not any(entry == x for x in existing): existing.append(entry)
d=os.path.dirname(p); os.makedirs(d, exist_ok=True)
fd,tmp=tempfile.mkstemp(dir=d)
try:
    with os.fdopen(fd,"w") as f:
        json.dump(data,f,indent=2); f.write("\n")
    with open(tmp) as f:
        json.load(f)
    os.replace(tmp,p)
except BaseException:
    try: os.unlink(tmp)
    except OSError: pass
    raise
PYEOF
      finish_direct_writer_report
    else
      info "Skipped notification settings due to a conflicting destination or a failed backup."
    fi
  fi

  # ── CLAUDE.md ──────────────────────────────────────────────────────────────
  if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
    # rig_owned_default=false: CLAUDE.md is user-owned (see is_rig_owned()'s
    # own classification comment), unlike the skills files below — a missing
    # manifest entry must default to skip-and-warn, not silent overwrite.
    # The one deterministic exception is the #819 brain split: an exact old
    # shipped template migrates to the new core, while a customized brain is
    # preserved and gets CLAUDE.md.rig-new beside it (#835).
    if ! migrate_pre_split_global_brain "$GLOBAL_TEMPLATES/CLAUDE.md" "$DEST_CLAUDE" "CLAUDE.md" "$GLOBAL_MANIFEST_FILE"; then
      _copy_global_file_upgrade "$GLOBAL_TEMPLATES/CLAUDE.md" "$DEST_CLAUDE" "$CLAUDE_DIR" "CLAUDE.md" "$GLOBAL_MANIFEST_FILE" false
    fi
  else
    copy_file "$GLOBAL_TEMPLATES/CLAUDE.md" "$DEST_CLAUDE" "$CLAUDE_DIR" "CLAUDE.md"
  fi

  # ── On-demand rule files (#798) ────────────────────────────────────────────
  # The always-on CLAUDE.md is capped at 200 lines; longer material lives here
  # and is read only when a task needs it. These are Rig-owned, so an unchanged
  # file updates in place and a user-edited one is preserved with a warning.
  if compgen -G "$GLOBAL_TEMPLATES/rig-rules/*.md" >/dev/null; then
    for rule_src in "$GLOBAL_TEMPLATES/rig-rules/"*.md; do
      rule_name="$(basename "$rule_src")"
      rule_rel="rig-rules/$rule_name"
      if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
        _copy_global_file_upgrade "$rule_src" "$CLAUDE_DIR/$rule_rel" "$CLAUDE_DIR" "$rule_rel" "$GLOBAL_MANIFEST_FILE"
      else
        copy_file "$rule_src" "$CLAUDE_DIR/$rule_rel" "$CLAUDE_DIR" "$rule_rel"
      fi
      # Both-agent installs record the same files in the Codex global manifest.
      # No second copy: the instruction files are Claude's, but the global
      # inventory must show them for either provider (#798). Mirror the hash the
      # Claude manifest recorded so a preserved customization is not re-based.
      # These `.claude/rig-rules/*` rows are preserved compatibility entries for
      # existing both-agent installs, not a second install: Codex gets its own
      # `rig-rules/` copies below (#828 slice 2).
      if [[ "$AGENT_DRY_RUN" != true ]] && has_agent "$GLOBAL_AGENT" codex; then
        rule_hash="$(read_manifest_hash "$rule_rel" "$GLOBAL_MANIFEST_FILE")"
        if [[ -n "$rule_hash" && -f "$CLAUDE_DIR/$rule_rel" ]]; then
          write_manifest_entry "$rule_hash" ".claude/$rule_rel" \
            "$CODEX_GLOBAL_MANIFEST_FILE" "$CLAUDE_DIR/$rule_rel"
        fi
      fi
    done
  fi

  # ── Skills ────────────────────────────────────────────────────────────────
  _CLAUDE_SKILL_STAGE="$(mktemp -d /tmp/rig-claude-global-skills-XXXXXX)"
  for skill_src in "$GLOBAL_TEMPLATES/skills/"*.md; do
    skill_name="$(basename "$skill_src")"
    skill_stem="${skill_name%.md}"
    skill_rel="skills/$skill_stem/SKILL.md"
    skill_dest="$CLAUDE_DIR/$skill_rel"
    skill_generated="$_CLAUDE_SKILL_STAGE/$skill_name"
    python3 - "$skill_src" "$skill_generated" "$skill_stem" <<'PYEOF'
import json, pathlib, re, sys
source, destination, name = sys.argv[1:]
body = pathlib.Path(source).read_text(encoding="utf-8")
body = body.replace(f"~/.claude/skills/{name}.md", f"~/.claude/skills/{name}/SKILL.md")
trigger = re.search(r'^> Triggered by: (.+)$', body, re.M)
description = f"Run The Rig {name} workflow"
if trigger:
    description += f" when asked {trigger.group(1)}"
pathlib.Path(destination).write_text(
    f"---\nname: {name}\ndescription: {json.dumps(description)}\n---\n\n{body}",
    encoding="utf-8",
)
PYEOF
    if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
      _copy_global_file_upgrade "$skill_generated" "$skill_dest" "$CLAUDE_DIR" "$skill_rel"
    else
      copy_file "$skill_generated" "$skill_dest" "$CLAUDE_DIR" "$skill_rel"
    fi
  done
  rm -rf "$_CLAUDE_SKILL_STAGE"

  # ── Global commands ───────────────────────────────────────────────────────
  if compgen -G "$GLOBAL_TEMPLATES/commands/*.md" >/dev/null; then
    for command_src in "$GLOBAL_TEMPLATES/commands/"*.md; do
      command_name="$(basename "$command_src")"
      command_dest="$COMMANDS_DIR/$command_name"
      if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
        _copy_global_file_upgrade "$command_src" "$command_dest" "$CLAUDE_DIR" "commands/$command_name"
      else
        copy_file "$command_src" "$command_dest" "$CLAUDE_DIR" "commands/$command_name"
      fi
    done
  fi
  # Retirement needs both the rendered skills and the global commands on disk.
  retire_rig_artifacts claude-global || exit 1

  # ── Voice CLI and contract (#1074) ────────────────────────────────────────
  # The canonical CLI is copied byte-equal into every installed root; the
  # contract ships beside the global brain so a machine without a project can
  # still read the cast. No provider wrapper re-implements either.
  _claude_vibe_rel="bin/rig-vibe"
  _claude_vibe_dest="$CLAUDE_DIR/$_claude_vibe_rel"
  if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
    _copy_global_file_upgrade "$GLOBAL_TEMPLATES/bin/rig-vibe" \
      "$_claude_vibe_dest" "$CLAUDE_DIR" "$_claude_vibe_rel" "$GLOBAL_MANIFEST_FILE"
    if [[ "$AGENT_DRY_RUN" != true && -f "$_claude_vibe_dest" && ! -L "$_claude_vibe_dest" ]]; then
      chmod +x "$_claude_vibe_dest"
      if upgrade_report_enabled; then
        record_report_artifact "refresh" "$CLAUDE_DIR" "$_claude_vibe_rel" \
          "" "" "" "$(sha256_file "$_claude_vibe_dest")" \
          "$(manifest_artifact_mode "$_claude_vibe_dest")" "file" ""
      fi
    fi
  elif guard_destination_before_write "$CLAUDE_GUARD_BASE" "$_claude_vibe_dest" "$_claude_vibe_rel"; then
    if [[ "$AGENT_DRY_RUN" != true ]]; then
      mkdir -p "$CLAUDE_DIR/bin"
      cp "$GLOBAL_TEMPLATES/bin/rig-vibe" "$_claude_vibe_dest"
      chmod +x "$_claude_vibe_dest"
      success "Created $_claude_vibe_rel"
      write_manifest_entry "$(sha256_file "$_claude_vibe_dest")" \
        "$_claude_vibe_rel" "$GLOBAL_MANIFEST_FILE" "$_claude_vibe_dest"
    fi
  else
    warn "Skipped the voice CLI due to a conflicting destination; voice injection will be unavailable."
  fi

  # ── Session-retention CLI (#1165) ─────────────────────────────────────────
  # Standalone helper following the rig-vibe multi-root pattern: byte-equal
  # across the Claude, Codex, and project bin roots. No provider wrapper
  # re-implements the policy or session adapters.
  _claude_sr_rel="bin/rig-session-retention"
  _claude_sr_dest="$CLAUDE_DIR/$_claude_sr_rel"
  if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
    _copy_global_file_upgrade "$GLOBAL_TEMPLATES/bin/rig-session-retention" \
      "$_claude_sr_dest" "$CLAUDE_DIR" "$_claude_sr_rel" "$GLOBAL_MANIFEST_FILE"
    if [[ "$AGENT_DRY_RUN" != true && -f "$_claude_sr_dest" && ! -L "$_claude_sr_dest" ]]; then
      chmod +x "$_claude_sr_dest"
      if upgrade_report_enabled; then
        record_report_artifact "refresh" "$CLAUDE_DIR" "$_claude_sr_rel" \
          "" "" "" "$(sha256_file "$_claude_sr_dest")" \
          "$(manifest_artifact_mode "$_claude_sr_dest")" "file" ""
      fi
    fi
  elif guard_destination_before_write "$CLAUDE_GUARD_BASE" "$_claude_sr_dest" "$_claude_sr_rel"; then
    if [[ "$AGENT_DRY_RUN" != true ]]; then
      mkdir -p "$CLAUDE_DIR/bin"
      cp "$GLOBAL_TEMPLATES/bin/rig-session-retention" "$_claude_sr_dest"
      chmod +x "$_claude_sr_dest"
      success "Created $_claude_sr_rel"
      write_manifest_entry "$(sha256_file "$_claude_sr_dest")" \
        "$_claude_sr_rel" "$GLOBAL_MANIFEST_FILE" "$_claude_sr_dest"
    fi
  else
    warn "Skipped the session-retention CLI due to a conflicting destination."
  fi
  if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
    _copy_global_file_upgrade "$GLOBAL_TEMPLATES/rig/VIBE.md" "$CLAUDE_DIR/VIBE.md" \
      "$CLAUDE_DIR" "VIBE.md" "$GLOBAL_MANIFEST_FILE"
  else
    copy_file "$GLOBAL_TEMPLATES/rig/VIBE.md" "$CLAUDE_DIR/VIBE.md" "$CLAUDE_DIR" "VIBE.md"
  fi
  fi

  if has_agent "$GLOBAL_AGENT" codex; then
    _CODEX_GLOBAL_STAGE="$(mktemp -d /tmp/rig-codex-global-skills-XXXXXX)"
    _global_generator_args=(--output "$_CODEX_GLOBAL_STAGE" --base-branch main)
    if compgen -G "$GLOBAL_TEMPLATES/commands/*.md" >/dev/null; then
      _global_generator_args+=("$GLOBAL_TEMPLATES/commands/"*.md)
    fi
    _global_generator_args+=(--global-skills-source "$GLOBAL_TEMPLATES/skills")
    if ! python3 "$SCRIPT_DIR/installer/generate-codex-skills.py" \
      "${_global_generator_args[@]}"; then
      rm -rf "$_CODEX_GLOBAL_STAGE"
      error "Could not generate global Codex skills."
      exit 1
    fi
    while IFS= read -r -d '' _global_skill_src; do
      _global_skill_rel="${_global_skill_src#"$_CODEX_GLOBAL_STAGE"/}"
      _global_codex_rel="${CODEX_GLOBAL_REL_PREFIX}skills/$_global_skill_rel"
      if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
        _copy_global_file_upgrade "$_global_skill_src" \
          "$CODEX_GLOBAL_BASE/$_global_codex_rel" "$CODEX_GLOBAL_BASE" "$_global_codex_rel" \
          "$CODEX_GLOBAL_MANIFEST_FILE"
      else
        copy_codex_owned_initial "$_global_skill_src" \
          "$CODEX_GLOBAL_BASE/$_global_codex_rel" "$CODEX_GLOBAL_BASE" "$_global_codex_rel" \
          "$CODEX_GLOBAL_MANIFEST_FILE"
      fi
    done < <(find "$_CODEX_GLOBAL_STAGE" -type f -print0)
    rm -rf "$_CODEX_GLOBAL_STAGE"

    # Notifications for Codex (issue #831). The Claude branch above wires
    # settings.json because Claude owns its global hook config; Codex's hooks
    # are per-project (.codex/hooks.json), so the global layer's job is only to
    # install the helper those hooks call. templates/project/.codex/hooks/
    # rig-adapter.sh looks for it in the resolved Codex global root before
    # falling back to the Claude path, so a Codex-only machine is no longer
    # inert.
    if [[ "$INSTALL_NOTIFICATIONS" == true && "$AGENT_DRY_RUN" != true ]]; then
      _codex_notify_rel="${CODEX_GLOBAL_REL_PREFIX}bin/rig-notify"
      _codex_notify_dest="$CODEX_GLOBAL_BASE/$_codex_notify_rel"
      if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
        _copy_global_file_upgrade "$GLOBAL_TEMPLATES/bin/rig-notify" \
          "$_codex_notify_dest" "$CODEX_GLOBAL_BASE" "$_codex_notify_rel" \
          "$CODEX_GLOBAL_MANIFEST_FILE"
        # The manifest-aware copy path writes content only; the adapter tests
        # -x before invoking the helper, so without this a Codex install under
        # --strategy upgrade would still be inert (issue #831).
        if [[ -f "$_codex_notify_dest" && ! -L "$_codex_notify_dest" ]]; then
          chmod +x "$_codex_notify_dest"
          # Same class as refresh_executable_manifest_entry(): the chmod lands
          # after _upgrade_write() recorded the mode, so correct the report's
          # after-state or a global rollback would refuse the helper.
          if upgrade_report_enabled; then
            record_report_artifact "refresh" "$CODEX_GLOBAL_BASE" "$_codex_notify_rel" \
              "" "" "" "$(sha256_file "$_codex_notify_dest")" \
              "$(manifest_artifact_mode "$_codex_notify_dest")" "file" ""
          fi
        fi
      elif guard_destination_before_write "$CODEX_GLOBAL_BASE" "$_codex_notify_dest" "$_codex_notify_rel"; then
        mkdir -p "$CODEX_GLOBAL_ROOT/bin"
        cp "$GLOBAL_TEMPLATES/bin/rig-notify" "$_codex_notify_dest"
        chmod +x "$_codex_notify_dest"
        success "Created $_codex_notify_rel"
        write_manifest_entry "$(sha256_file "$_codex_notify_dest")" \
          "$_codex_notify_rel" "$CODEX_GLOBAL_MANIFEST_FILE" "$_codex_notify_dest"
      else
        warn "Skipped Codex notification helper due to a conflicting destination; Codex notifications will not fire."
      fi
      if [[ -x "$_codex_notify_dest" ]]; then
        info "Codex notifications: $_codex_notify_rel is invoked by the project .codex hook adapter."
      fi
    fi

    # ── Codex global brain and pointer block (#828 slice 2) ────────────────
    # The brain and its on-demand rules are Rig-owned files under the Codex
    # manifest root. AGENTS.md stays user-owned: exactly one managed block is
    # merged into it and every byte outside that block is preserved. Never
    # write AGENTS.override.md, config.toml, prompts/, global hooks, or trust
    # state. The marker layout was validated before any global write above.
    _codex_brain_rel="$(codex_global_rel ".agents/rig/global.md")"
    _codex_brain_dest="$CODEX_GLOBAL_BASE/$_codex_brain_rel"
    _codex_rules_rel="$(codex_global_rel ".agents/rig-rules")"
    _codex_rules_dir="$CODEX_GLOBAL_BASE/$_codex_rules_rel"

    _codex_saved_manifest_file="$MANIFEST_FILE"
    MANIFEST_FILE="$CODEX_GLOBAL_MANIFEST_FILE"
    if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
      _copy_global_file_upgrade "$GLOBAL_TEMPLATES/rig/global.md" "$_codex_brain_dest" \
        "$CODEX_GLOBAL_BASE" "$_codex_brain_rel" "$CODEX_GLOBAL_MANIFEST_FILE"
    else
      copy_file "$GLOBAL_TEMPLATES/rig/global.md" "$_codex_brain_dest" \
        "$CODEX_GLOBAL_BASE" "$_codex_brain_rel"
    fi
    if compgen -G "$GLOBAL_TEMPLATES/rig-rules/*.md" >/dev/null; then
      for rule_src in "$GLOBAL_TEMPLATES/rig-rules/"*.md; do
        rule_name="$(basename "$rule_src")"
        rule_rel="$(codex_global_rel ".agents/rig-rules/$rule_name")"
        rule_dest="$CODEX_GLOBAL_BASE/$rule_rel"
        if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
          _copy_global_file_upgrade "$rule_src" "$rule_dest" "$CODEX_GLOBAL_BASE" \
            "$rule_rel" "$CODEX_GLOBAL_MANIFEST_FILE"
        else
          copy_file "$rule_src" "$rule_dest" "$CODEX_GLOBAL_BASE" "$rule_rel"
        fi
      done
    fi
    MANIFEST_FILE="$_codex_saved_manifest_file"

    # ── Codex voice CLI and contract (#1074) ───────────────────────────────
    _codex_vibe_rel="${CODEX_GLOBAL_REL_PREFIX}bin/rig-vibe"
    _codex_vibe_dest="$CODEX_GLOBAL_BASE/$_codex_vibe_rel"
    if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
      _copy_global_file_upgrade "$GLOBAL_TEMPLATES/bin/rig-vibe" \
        "$_codex_vibe_dest" "$CODEX_GLOBAL_BASE" "$_codex_vibe_rel" \
        "$CODEX_GLOBAL_MANIFEST_FILE"
      if [[ "$AGENT_DRY_RUN" != true && -f "$_codex_vibe_dest" && ! -L "$_codex_vibe_dest" ]]; then
        chmod +x "$_codex_vibe_dest"
        if upgrade_report_enabled; then
          record_report_artifact "refresh" "$CODEX_GLOBAL_BASE" "$_codex_vibe_rel" \
            "" "" "" "$(sha256_file "$_codex_vibe_dest")" \
            "$(manifest_artifact_mode "$_codex_vibe_dest")" "file" ""
        fi
      fi
    elif guard_destination_before_write "$CODEX_GLOBAL_BASE" "$_codex_vibe_dest" "$_codex_vibe_rel"; then
      if [[ "$AGENT_DRY_RUN" != true ]]; then
        mkdir -p "$CODEX_GLOBAL_ROOT/bin"
        cp "$GLOBAL_TEMPLATES/bin/rig-vibe" "$_codex_vibe_dest"
        chmod +x "$_codex_vibe_dest"
        success "Created $_codex_vibe_rel"
        write_manifest_entry "$(sha256_file "$_codex_vibe_dest")" \
          "$_codex_vibe_rel" "$CODEX_GLOBAL_MANIFEST_FILE" "$_codex_vibe_dest"
      fi
    else
      warn "Skipped the Codex voice CLI due to a conflicting destination."
    fi

    # ── Codex session-retention CLI (#1165) ────────────────────────────────
    _codex_sr_rel="${CODEX_GLOBAL_REL_PREFIX}bin/rig-session-retention"
    _codex_sr_dest="$CODEX_GLOBAL_BASE/$_codex_sr_rel"
    if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
      _copy_global_file_upgrade "$GLOBAL_TEMPLATES/bin/rig-session-retention" \
        "$_codex_sr_dest" "$CODEX_GLOBAL_BASE" "$_codex_sr_rel" \
        "$CODEX_GLOBAL_MANIFEST_FILE"
      if [[ "$AGENT_DRY_RUN" != true && -f "$_codex_sr_dest" && ! -L "$_codex_sr_dest" ]]; then
        chmod +x "$_codex_sr_dest"
        if upgrade_report_enabled; then
          record_report_artifact "refresh" "$CODEX_GLOBAL_BASE" "$_codex_sr_rel" \
            "" "" "" "$(sha256_file "$_codex_sr_dest")" \
            "$(manifest_artifact_mode "$_codex_sr_dest")" "file" ""
        fi
      fi
    elif guard_destination_before_write "$CODEX_GLOBAL_BASE" "$_codex_sr_dest" "$_codex_sr_rel"; then
      if [[ "$AGENT_DRY_RUN" != true ]]; then
        mkdir -p "$CODEX_GLOBAL_ROOT/bin"
        cp "$GLOBAL_TEMPLATES/bin/rig-session-retention" "$_codex_sr_dest"
        chmod +x "$_codex_sr_dest"
        success "Created $_codex_sr_rel"
        write_manifest_entry "$(sha256_file "$_codex_sr_dest")" \
          "$_codex_sr_rel" "$CODEX_GLOBAL_MANIFEST_FILE" "$_codex_sr_dest"
      fi
    else
      warn "Skipped the Codex session-retention CLI due to a conflicting destination."
    fi

    _codex_vibe_doc_rel="$(codex_global_rel ".agents/rig/VIBE.md")"
    _codex_saved_manifest_for_vibe="$MANIFEST_FILE"
    MANIFEST_FILE="$CODEX_GLOBAL_MANIFEST_FILE"
    if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
      _copy_global_file_upgrade "$GLOBAL_TEMPLATES/rig/VIBE.md" \
        "$CODEX_GLOBAL_BASE/$_codex_vibe_doc_rel" "$CODEX_GLOBAL_BASE" \
        "$_codex_vibe_doc_rel" "$CODEX_GLOBAL_MANIFEST_FILE"
    else
      copy_codex_owned_initial "$GLOBAL_TEMPLATES/rig/VIBE.md" \
        "$CODEX_GLOBAL_BASE/$_codex_vibe_doc_rel" "$CODEX_GLOBAL_BASE" "$_codex_vibe_doc_rel" \
        "$CODEX_GLOBAL_MANIFEST_FILE"
    fi
    MANIFEST_FILE="$_codex_saved_manifest_for_vibe"

    if [[ "$AGENT_DRY_RUN" != true ]]; then
      [[ -d "$CODEX_INSTRUCTION_ROOT" ]] || mkdir -p "$CODEX_INSTRUCTION_ROOT"
      _codex_block_tmp="$(mktemp "${_codex_agents_file}.rig-block.XXXXXX")"
      set +e
      _codex_block_status="$(python3 "$SCRIPT_DIR/installer/codex-global-brain.py" plan \
        --file "$_codex_agents_file" --brain "$_codex_brain_dest" \
        --rules-dir "$_codex_rules_dir" --output "$_codex_block_tmp")"
      _codex_block_rc=$?
      set -e
      if [[ "$_codex_block_rc" -ne 0 ]]; then
        rm -f "$_codex_block_tmp"
        error "Refusing to update the Codex global pointer block; $_codex_agents_file was left unchanged."
        exit "$_codex_block_rc"
      fi
      if [[ "$_codex_block_status" == "changed" ]]; then
        if guard_destination_before_write "$CODEX_GLOBAL_BASE" \
          "$_codex_agents_file" "AGENTS.md"; then
          # The pointer block is a real change to a provider-root file written
          # outside copy_file(), so the global report needs it recorded like
          # any other (issue #721).
          begin_direct_writer_report "$CODEX_GLOBAL_BASE" "$_codex_agents_file" \
            "${_codex_agents_file#"$CODEX_GLOBAL_BASE"/}"
          mv "$_codex_block_tmp" "$_codex_agents_file"
          finish_direct_writer_report
          success "Updated the Rig global brain pointer in $_codex_agents_file"
        else
          rm -f "$_codex_block_tmp"
          warn "Skipped the Rig global brain pointer due to a conflicting destination or a failed backup."
        fi
      else
        rm -f "$_codex_block_tmp"
        info "Up to date: $_codex_agents_file (Rig global brain pointer)"
      fi
    fi

    retire_rig_artifacts codex-global || exit 1
  fi

  # #871: the run-level version stamp is recorded at the end of the run, after
  # refusal aggregation — see the DONE section. Stamping here would advance it
  # even for an agent-mode run that later refuses (exit 3).

  # Restore manifest pointer
  MANIFEST_FILE="$_SAVED_MANIFEST_FILE"

  finish_upgrade_transaction

  blank
  fi
fi

if [[ "$DO_GLOBAL" == true ]]; then
  # A plan describes the incoming install while the current install can still
  # lack required artifacts. Smoke the destination only after an actual apply.
  if [[ "$AGENT_DRY_RUN" != true ]]; then
    _global_smoke="$(run_global_capability_smoke "$GLOBAL_AGENT")" || { error "Postflight smoke failed: $_global_smoke"; exit 1; }
  fi
  if [[ "$_GLOBAL_STATE_FUTURE" != true ]] && \
     guard_destination_before_write "$HOME" "$GLOBAL_TARGET_STATE" ".rig/install-targets.json"; then
    write_agent_state "$GLOBAL_TARGET_STATE" global "$GLOBAL_AGENT"
  fi
  if [[ "$AGENT_DRY_RUN" != true ]]; then
    success "Postflight targets: global=$GLOBAL_AGENT; smoke=$_global_smoke"
  fi
fi
if [[ "$COLLISION_STRATEGY" == upgrade && "$DO_GLOBAL" == true ]]; then
  # Audit every manifest this run manages (#906). Claude entries resolve under
  # $CLAUDE_DIR (the copy_file call installing CLAUDE.md uses that base, not
  # $HOME); Codex entries resolve under $CODEX_GLOBAL_BASE ($HOME by default).
  # A manifest for a provider no longer selected is reported as a preserved
  # layer instead of being silently skipped.
  audit_global_stale_manifests
  # report_future_manifest_revisions() for this layer already ran earlier,
  # before any global-layer write — see the call right after MANIFEST_FILE
  # is pointed at GLOBAL_MANIFEST_FILE, above. Running it here too would
  # double-count, and would miss entries a legitimate write this run already
  # silently corrected (issue #463).
fi

# Finalize any transaction still open before resetting BACKUP_DIR between
# layers -- retro-audit finding, root cause of the "interrupted upgrade
# transaction exists" regression the unconditional end-of-script
# finish_upgrade_transaction() call (below, near "── Done ──") didn't
# actually fix: this reset blindly clears BACKUP_DIR without finalizing
# first. UPGRADE_TRANSACTION_ACTIVE stays true, but with BACKUP_DIR now
# empty, finish_upgrade_transaction()'s own guard
# ([[ "$UPGRADE_TRANSACTION_ACTIVE" == true && -n "$BACKUP_DIR" ]]) can
# never be satisfied again -- the original .rig-backup/.in-progress from
# before this reset is silently orphaned no matter how many finalize calls
# run afterward, since none of them can rediscover its path. Confirmed live
# on a real, previously-installed machine: a stale .in-progress from an
# earlier global-layer run (predating this fix) sat unfinalized for days,
# invisibly, until the next such run hit it and refused with "recovery is
# required."
finalize_upgrade_layer
BACKUP_DIR=""
# The run-level stamp is deferred until project work finishes. Remember the
# exact global sidecars before releasing the lock, then refuse to stamp a
# different writer's result when we reacquire at the end of the run.
_GLOBAL_CLAUDE_META_AFTER_LAYER=""
_GLOBAL_CODEX_META_AFTER_LAYER=""
if [[ "$DO_GLOBAL" == true && "$GLOBAL_AGENT" != none && "$AGENT_DRY_RUN" != true ]]; then
  _GLOBAL_CLAUDE_META_AFTER_LAYER="$(global_manifest_digest "${GLOBAL_MANIFEST_FILE}.json")"
  _GLOBAL_CODEX_META_AFTER_LAYER="$(global_manifest_digest "${CODEX_GLOBAL_MANIFEST_FILE}.json")"
fi
release_global_writer_lock

# The global layer runs before the project layer. Keep its skip count so the
# final guidance offers a project-only route only for project customizations.
UPGRADE_GLOBAL_SKIPPED_CUSTOMIZED_COUNT="$UPGRADE_SKIPPED_CUSTOMIZED_COUNT"

# ── PROJECT LAYER ─────────────────────────────────────────────────────────────
if [[ "$DO_PROJECT" == true ]]; then
  UPGRADE_LAYER=project
  UPGRADE_LAYER_STARTED=false
  bold "── Project layer ──"
  blank

  # Determine target directory
  if [[ -n "$_FLAG_TARGET" ]]; then
    TARGET="$_FLAG_TARGET"
  else
    DEFAULT_TARGET="$(pwd)"
    # Independent-review finding on issue #476: this prompt had no `-t 0`
    # guard at all (unlike every sibling prompt below it), so it read
    # unconditionally whenever --target was omitted -- reachable by an
    # agent-plan/agent-upgrade invocation with a real TTY attached and no
    # --target flag, hanging exactly like the drift check and base-branch
    # prompt did before their fixes.
    #
    # Regression found by tests/test_install.bats after the first attempt
    # at this fix added a `-t 0` check here (matching the sibling prompts'
    # pattern): unlike those siblings, this call site's original absence of
    # a `-t 0` guard was load-bearing -- several existing tests drive the
    # interactive installer non-interactively via a piped heredoc (e.g.
    # "stealth mode: warns when .husky/ exists in target project"), which
    # is not a TTY, relying on this prompt reading its answer from stdin
    # regardless. Adding `-t 0` silently skipped that read and defaulted to
    # $(pwd) instead, desynchronizing every subsequent piped answer (the
    # tracking-menu choice consumed the target path meant for this prompt).
    # `-z "$AGENT_MODE"` closes the agent-mode hang; the `-t 0` /
    # installer_interactive half added for issue #880 closes the explicit-flag
    # hang on a real terminal, while a plain `read` on non-agent, non-tty
    # stdin (closed, /dev/null, or a heredoc) still never blocks -- it returns
    # immediately, empty on EOF or populated from the pipe, exactly matching
    # this call site's original safe behavior.
    if [[ -z "$AGENT_MODE" ]] && { [[ ! -t 0 ]] || installer_interactive; }; then
      ask "Target project directory?"
      read -r -p "    Path [${DEFAULT_TARGET}]: " TARGET_INPUT || true
      TARGET="${TARGET_INPUT:-$DEFAULT_TARGET}"
    else
      TARGET="$DEFAULT_TARGET"
    fi
  fi

  if [[ ! -d "$TARGET" ]]; then
    error "Directory does not exist: $TARGET"
    exit 1
  fi
  # The layer coordinator persists transaction bases for the next process.
  # Resolve a relative --target before any journal can record that path.
  TARGET="$(cd "$TARGET" && pwd -P)"

  # This user-level setting is never inferred from --target, including test
  # targets. A flag or interactive answer is the only write authorization.
  if [[ -z "$_FLAG_PROJECTS_ROOT" && -z "$_FLAG_TARGET" && -z "$_FLAG_STRATEGY" && -t 0 && -z "$AGENT_MODE" ]]; then
    ask "Add a project discovery root to ~/.rig/config.json? (blank skips)"
    read -r -p "    Absolute directory: " _FLAG_PROJECTS_ROOT || true
  fi
  if [[ -n "$_FLAG_PROJECTS_ROOT" ]]; then
    _FLAG_PROJECTS_ROOT="$(python3 "$SCRIPT_DIR/installer/set-projects-root.py" check "$_FLAG_PROJECTS_ROOT")" || exit 2
  fi

  _TARGET_GIT_TOP="$(git -C "$TARGET" rev-parse --show-toplevel 2>/dev/null || true)"
  if [[ -n "$_TARGET_GIT_TOP" ]] &&
     [[ "$(cd "$_TARGET_GIT_TOP" && pwd -P)" != "$(cd "$TARGET" && pwd -P)" ]]; then
    error "Target must be the Git worktree root, not a directory inside another repository: $TARGET"
    exit 1
  fi
  if [[ -z "$_TARGET_GIT_TOP" ]]; then
    warn "$TARGET does not appear to be a git repository."
    if [[ -n "$_FLAG_TARGET" ]]; then
      warn "Continuing non-interactively (--target provided)."
    elif ! confirm "Continue anyway?"; then
      # Issue #880: with explicit flags but no --target this defaults to "no"
      # (the safe answer, same as piped stdin), so say why the run stopped.
      info "Stopped: the target is not a git repository."
      exit 0
    fi
  fi

  if [[ -n "$_FLAG_PROJECT_NAME" ]]; then
    PROJECT_NAME="$_FLAG_PROJECT_NAME"
  else
    DEFAULT_PROJECT_NAME="$(basename "$TARGET")"
    # Independent-review finding on issue #476: same class as the
    # base-branch prompt fix above -- this `-t 0` check had no AGENT_MODE
    # guard, so it blocked under a real TTY whenever --project-name was
    # omitted, regardless of --strategy. Since issue #880 the same rule also
    # suppresses it for flag-driven tty runs; the name falls back to the
    # target directory's basename.
    if installer_interactive; then
      ask "Project name (used in CLAUDE.md)?"
      read -r -p "    Name [${DEFAULT_PROJECT_NAME}]: " PROJECT_NAME_INPUT || true
      PROJECT_NAME="${PROJECT_NAME_INPUT:-$DEFAULT_PROJECT_NAME}"
    else
      PROJECT_NAME="$DEFAULT_PROJECT_NAME"
    fi
  fi

  # Keep ordinary project-name punctuation, including characters that were
  # previously lost from stealth directory names. Template replacement below
  # uses literal Python strings, so &, | and apostrophes need no sed escaping.
  # Slashes and control characters remain excluded from directory names.
  PROJECT_NAME="$(printf '%s' "$PROJECT_NAME" | tr -dc "A-Za-z0-9 ._&|'-")"
  if [[ -z "$PROJECT_NAME" ]]; then
    PROJECT_NAME="$(basename "$TARGET")"
    warn "Project name contained only invalid characters — using directory name: $PROJECT_NAME"
  fi

  blank

  # ── BASE BRANCH ──────────────────────────────────────────────────────────────
  # The main integration branch for this repo (main, master, integration, etc.).
  # Substituted into workflow examples in CLAUDE.md, processes, and commands.
  # Precedence: --base-branch, then the `base-branch:` already configured in
  # the target's CLAUDE.md (the file every runtime workflow reads, so an
  # upgrade must never substitute anything else into workflow files -- issue
  # #659), then the configured git-remote's HEAD, then origin/HEAD, then main.
  _CONFIGURED_BASE=""
  if [[ -z "$_FLAG_BASE_BRANCH" ]]; then
    # Not in a $(...) subshell: require_configured_base_branch exits the
    # installer on an ambiguous or unsupported value.
    require_configured_base_branch "$TARGET/CLAUDE.md" >/dev/null
    _CONFIGURED_BASE="$(read_configured_base_branch "$TARGET/CLAUDE.md")"
  else
    # The flag wins, but remember CLAUDE.md's value to warn about a split.
    _CONFIGURED_BASE="$(read_configured_base_branch "$TARGET/CLAUDE.md" 2>/dev/null)" || _CONFIGURED_BASE=""
  fi
  if [[ -n "$_FLAG_BASE_BRANCH" ]]; then
    BASE_BRANCH="$_FLAG_BASE_BRANCH"
  elif [[ -n "$_CONFIGURED_BASE" ]]; then
    BASE_BRANCH="$_CONFIGURED_BASE"
  else
    # Try to auto-detect from git. The configured base remote wins; origin/HEAD
    # remains a fallback for an old project that names a remote it never added.
    _DETECTED_BASE=""
    if command -v git >/dev/null 2>&1 && git -C "$TARGET" rev-parse --git-dir >/dev/null 2>&1; then
      _BASE_REMOTE="$(read_configured_git_remote "$TARGET/CLAUDE.md")" || exit 1
      # git symbolic-ref exits 128 when there's no remote; pipefail would propagate that.
      _DETECTED_BASE="$(git -C "$TARGET" symbolic-ref "refs/remotes/$_BASE_REMOTE/HEAD" 2>/dev/null | sed "s|refs/remotes/$_BASE_REMOTE/||")" || true
      if [[ -z "$_DETECTED_BASE" && "$_BASE_REMOTE" != "origin" ]]; then
        _DETECTED_BASE="$(git -C "$TARGET" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's|refs/remotes/origin/||')" || true
      fi
    fi
    _DEFAULT_BASE="${_DETECTED_BASE:-main}"
    # Only prompt when stdin is a TTY (skip in non-interactive/CI contexts).
    # Also never for agent-plan/agent-upgrade (found live while testing
    # issue #476's fix): a real TTY attached to an agent invocation reached
    # this exact same "-t 0" pattern and blocked on this read too, just
    # like the branch-drift check did before that fix -- AGENT_MODE is
    # already reliably assigned by this point in execution (the --strategy
    # case statement runs during flag parsing, well before this point), so
    # this fix is a straightforward extra guard rather than needing its own
    # early lookahead. Issue #880 extends the same guard to every flag-driven
    # tty run: with an explicit strategy/target/layer, the detected default is
    # taken instead of blocking for an answer the caller never asked to give.
    if installer_interactive; then
      ask "What is the base branch for this repo?"
      read -r -p "    Branch [${_DEFAULT_BASE}]: " _BASE_INPUT || true
      BASE_BRANCH="${_BASE_INPUT:-$_DEFAULT_BASE}"
    else
      BASE_BRANCH="$_DEFAULT_BASE"
    fi
  fi
  # Reject rather than rewrite: silently stripping characters once turned
  # `release/v2` into `releasev2` in every substituted workflow (issue #659).
  require_supported_base_branch "$BASE_BRANCH"
  if [[ -n "$_CONFIGURED_BASE" && -z "$_FLAG_BASE_BRANCH" ]]; then
    info "Base branch: $BASE_BRANCH (from CLAUDE.md base-branch:)"
  else
    info "Base branch: $BASE_BRANCH"
  fi
  # CLAUDE.md is user-owned and is never rewritten here, so a differing
  # --base-branch leaves the runtime workflows and commit guards (which read
  # CLAUDE.md) on another branch until the user updates it. Agent modes add
  # the same split to their structured JSON warning list below; raw warn()
  # output would break callers that parse the combined output as JSON.
  # /rig-self-upgrade passes CLAUDE.md's own value, so it cannot create this split.
  if [[ -n "$_FLAG_BASE_BRANCH" && -n "$_CONFIGURED_BASE" &&
        "$_CONFIGURED_BASE" != "$BASE_BRANCH" ]]; then
    warn "CLAUDE.md still says base-branch: $_CONFIGURED_BASE, but workflow files were rendered with --base-branch $BASE_BRANCH."
    warn "Update base-branch: in $TARGET/CLAUDE.md to $BASE_BRANCH (runtime workflows and commit guards read it), or re-run without --base-branch."
  fi
  blank

  # ── GIT TRACKING FOR .rig/ ────────────────────────────────────────────────
  # How should .rig/ appear (or not appear) in git?
  # --tracking flag takes precedence; --rig-dir alone implies external (backward-compat).
  # When neither is set, show the interactive prompt — including when --target is provided.
  RIG_TRACKING="stealth"   # default: zero Rig traces in git
  RIGPATH_FILE=""       # absolute path to .rigpath (set if external or stealth mode)

  # An explicit stealth/external migration is the only case where removing an
  # existing in-repo .rig/ under explicit flags is what the caller asked for
  # (issue #880 review, F1). Captured before the tracking branch below, while
  # EXTERNAL_RIG_DIR can only have come from --rig-dir.
  _TRACKING_MIGRATION_REQUESTED=false
  if [[ "$_FLAG_TRACKING" == "stealth" || "$_FLAG_TRACKING" == "external" ]] ||
     { [[ -z "$_FLAG_TRACKING" && -n "$EXTERNAL_RIG_DIR" ]]; }; then
    _TRACKING_MIGRATION_REQUESTED=true
  fi

  # ── Auto-detect existing tracking mode ────────────────────────────────────
  # When the target already has an in-repo .rig/ and the caller gave neither
  # --tracking nor --rig-dir (and there is no .rigpath), infer the prior mode
  # from git state instead of defaulting to stealth. This used to run only for
  # --strategy upgrade; issue #880 review (F1) found that a plain
  # `--strategy merge` into a repo-tracked install therefore fell through to
  # stealth and then to the "remove the stale in-repo .rig/?" cleanup. The
  # auto-detect now applies to every strategy: a merge must not silently
  # migrate (and delete) an existing install's memory.
  if [[ -z "$_FLAG_TRACKING" && -z "$EXTERNAL_RIG_DIR" \
        && ! -f "$TARGET/.rigpath" && -d "$TARGET/.rig" ]]; then
    if [[ -n "$(git -C "$TARGET" ls-files -- ".rig/" 2>/dev/null)" ]]; then
      _FLAG_TRACKING="repo"
      info "Auto-detected existing tracking mode: repo (.rig/ is git-committed)"
    elif git_exclude_contains "$TARGET" '.rig/' \
         || grep -qF '.rig/' "$TARGET/.gitignore" 2>/dev/null; then
      _FLAG_TRACKING="local"
      info "Auto-detected existing tracking mode: local (.rig/ is git-excluded)"
    fi
  fi

  if [[ -n "$_FLAG_TRACKING" ]]; then
    # --tracking flag: validate and apply without prompting
    case "$_FLAG_TRACKING" in
      repo)
        RIG_TRACKING="repo"
        ;;
      local)
        RIG_TRACKING="exclude"
        ;;
      external)
        if [[ -z "$EXTERNAL_RIG_DIR" ]]; then
          error "--tracking external requires --rig-dir <path>"
          exit 1
        fi
        RIG_TRACKING="external"
        ;;
      stealth)
        RIG_TRACKING="stealth"
        if [[ -z "$EXTERNAL_RIG_DIR" ]]; then
          EXTERNAL_RIG_DIR="${HOME}/.rig/projects/${PROJECT_NAME}"
        fi
        ;;
      *)
        error "Invalid --tracking value '${_FLAG_TRACKING}'. Valid: repo, local, external, stealth"
        exit 1
        ;;
    esac
  elif [[ -n "$EXTERNAL_RIG_DIR" ]]; then
    # --rig-dir was provided (without --tracking): backward-compatible external mode.
    RIG_TRACKING="external"
  elif [[ -e "$TARGET/.rigpath" || -L "$TARGET/.rigpath" ]]; then
    # Existing .rigpath detected — auto-detect tracking mode without prompting.
    # Avoids writing .rig/ files to the wrong location when --tracking is omitted.
    EXTERNAL_RIG_DIR=$(python3 "$PROJECT_TEMPLATES/bin/rig-path.py" "$TARGET")
    if [[ "$EXTERNAL_RIG_DIR" == "${HOME}/.rig/projects/"* ]]; then
      RIG_TRACKING="stealth"
    else
      RIG_TRACKING="external"
    fi
    info "Detected .rigpath — using ${RIG_TRACKING} mode: $EXTERNAL_RIG_DIR"
  elif [[ -n "$AGENT_MODE" ]] || { [[ -t 0 ]] && ! installer_interactive; }; then
    # Independent-review finding on issue #476: this whole interactive
    # tracking-mode menu had no `-t 0` guard at all -- it read
    # unconditionally whenever none of --tracking/--rig-dir/.rigpath were
    # present, reachable by an agent-plan/agent-upgrade invocation with a
    # real TTY attached. Fall back to the menu's own documented default
    # (stealth) instead of prompting, matching option 4 below exactly.
    # Issue #880: a flag-driven tty run takes the same documented default
    # instead of blocking. Non-tty stdin still reaches the menu below so
    # piped answers (and EOF, which defaults to the same option 4) keep
    # working exactly as before.
    RIG_TRACKING="stealth"
    EXTERNAL_RIG_DIR="${HOME}/.rig/projects/${PROJECT_NAME}"
  else
    echo "How should .rig/ be tracked in git?"
    blank
    echo "  1) In the repo      — committed with the project (not recommended for shared repos)"
    echo "  2) Local only       — added to .git/info/exclude; invisible to teammates, no .gitignore change"
    echo "  3) External         — install .rig/ to a path outside this repo entirely"
    echo "  4) Stealth          — zero Rig traces in git: all Rig files excluded or external; (default)"
    echo "                        git hooks go to .git/hooks/ (no Husky required)"
    echo "                        Use for multi-contributor repos where teammates must not see Rig files."
    blank
    read -r -p "$(echo -e "${BOLD}?${RESET} Choose [1/2/3/4] (default: 4): ")" rig_tracking_input || true
    rig_tracking_input="${rig_tracking_input:-4}"

    case "$rig_tracking_input" in
      1) RIG_TRACKING="repo" ;;
      2) RIG_TRACKING="exclude" ;;
      3) RIG_TRACKING="external"
         ask "External path for .rig/ files?"
         read -r -p "    Path: " EXTERNAL_RIG_DIR || true
         if [[ -z "$EXTERNAL_RIG_DIR" ]]; then
           error "External path cannot be empty."
           exit 1
         fi
         ;;
      4) RIG_TRACKING="stealth"
         # Default the external .rig/ path — user can override
         _STEALTH_DEFAULT_RIG="${HOME}/.rig/projects/${PROJECT_NAME}"
         blank
         echo "  Stealth mode: all Rig artifacts will be excluded from git tracking."
         echo "  .rig/ files will be stored outside this repo."
         read -r -p "$(echo -e "  ${BOLD}?${RESET} External .rig/ path (default: ${_STEALTH_DEFAULT_RIG}): ")" EXTERNAL_RIG_DIR || true
         EXTERNAL_RIG_DIR="${EXTERNAL_RIG_DIR:-$_STEALTH_DEFAULT_RIG}"
         ;;
      *)
        warn "Invalid choice — defaulting to 'In the repo'."
        RIG_TRACKING="repo"
        ;;
    esac
  fi

  # Resolve and validate the external path (if applicable)
  if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
    # Expand ~ and resolve to absolute path
    EXTERNAL_RIG_DIR="${EXTERNAL_RIG_DIR/#\~/$HOME}"
    LEGACY_ADOPTION_PENDING=false
    if [[ "$ADOPT_LEGACY_RIG_DIR" == true ]]; then
      # The flag is the owner's explicit authorization to bind a pre-owner
      # manifest to this checkout. Validate before any project-layer write;
      # the first write below will be the guarded owner record, after the
      # pre-flight snapshot has captured the old installation.
      if ! python3 - "$TARGET" "$EXTERNAL_RIG_DIR" "$PROJECT_TEMPLATES/bin/rig-path.py" <<'PYEOF'
import hashlib, os, pathlib, re, stat, subprocess, sys

target, rig, helper = map(pathlib.Path, sys.argv[1:])
pointer = target / ".rigpath"
state = rig / "install-targets.json"
manifest = rig / "memory" / ".rig-manifest"

def regular(path):
    try:
        return stat.S_ISREG(path.lstat().st_mode)
    except OSError:
        return False

def matching_artifact(base, rel, digest):
    path = base / rel
    if not regular(path):
        return False
    current = path.parent
    while current != base:
        if current.is_symlink():
            return False
        current = current.parent
    try:
        return hashlib.sha256(path.read_bytes()).hexdigest() == digest.lower()
    except OSError:
        return False

if not target.is_dir() or target.is_symlink() or not rig.is_dir() or rig.is_symlink():
    raise SystemExit(1)
home = pathlib.Path(os.environ["HOME"])
if home.is_symlink():
    raise SystemExit(1)
boundary = home if rig == home or home in rig.parents else pathlib.Path(rig.anchor)
current = rig
while current != boundary:
    if current.is_symlink():
        raise SystemExit(1)
    current = current.parent
if state.exists() or state.is_symlink():
    raise SystemExit(1)
if not regular(pointer) or not regular(manifest):
    raise SystemExit(1)
for path in (rig / "memory", rig / "backups", rig / "preflight-snapshots", rig / ".rig-backup"):
    if path.is_symlink() or (path.exists() and not path.is_dir()):
        raise SystemExit(1)
resolved = subprocess.run([sys.executable, str(helper), str(target)],
                          capture_output=True, text=True, check=False)
if resolved.returncode or os.path.realpath(resolved.stdout.strip()) != os.path.realpath(rig):
    raise SystemExit(1)
target_files = {"CLAUDE.md", "bin/rig", ".claude/settings.json"}
target_prefixes = (".claude/commands/", ".claude/hooks/", ".codex/", "bin/")
rig_files = {".rig/VERSION", ".rig/memory/PROGRESS.md", ".rig/memory/ERRORS.md"}
tracked_target = tracked_rig = False
try:
    lines = manifest.read_text(encoding="utf-8").splitlines()
except (OSError, UnicodeError):
    raise SystemExit(1)
for line in lines:
    if line.startswith("#") or not line.strip():
        continue
    match = re.fullmatch(r"[0-9a-fA-F]{64}  (.+)", line)
    if not match:
        raise SystemExit(1)
    rel = match.group(1)
    digest = line[:64]
    parts = pathlib.PurePosixPath(rel).parts
    if not parts or rel.startswith("/") or any(part in (".", "..") for part in parts):
        raise SystemExit(1)
    if (rel in target_files or rel.startswith(target_prefixes)) and matching_artifact(target, rel, digest):
        tracked_target = True
    if rel in rig_files and matching_artifact(rig, rel[5:], digest):
        tracked_rig = True
if not tracked_target or not tracked_rig:
    raise SystemExit(1)
PYEOF
      then
        error "Legacy Rig adoption refused: pointer, manifest, artifact, owner, or backup boundary is unsafe: $EXTERNAL_RIG_DIR"
        exit 1
      fi
      LEGACY_ADOPTION_PENDING=true
    fi
    # A same-name project must not inherit another project's memory or
    # manifest. An existing install is accepted only when its own pointer
    # names this directory and its recorded root is this exact target.
    if [[ "$LEGACY_ADOPTION_PENDING" != true ]] &&
       { [[ -f "$EXTERNAL_RIG_DIR/install-targets.json" ]] ||
         [[ -L "$EXTERNAL_RIG_DIR/install-targets.json" ]] ||
         [[ -f "$EXTERNAL_RIG_DIR/memory/.rig-manifest" ]]; }; then
      # The helper prints the exact refusal reason on stdout; the messages
      # below distinguish an unsafe pointer from a verified foreign owner so
      # the maintainer is not told an owner was found when none was (#713).
      _owner_refusal_reason=""
      if ! _owner_refusal_reason="$(python3 - "$TARGET" "$EXTERNAL_RIG_DIR" "$PROJECT_TEMPLATES/bin/rig-path.py" <<'PYEOF'
import json, os, pathlib, subprocess, sys

target, rig, helper = sys.argv[1:]
pointer = pathlib.Path(target) / ".rigpath"
state = pathlib.Path(rig) / "install-targets.json"
if state.is_symlink() or not state.is_file():
    print("owner-state")
    raise SystemExit(1)
try:
    prior = json.loads(state.read_text(encoding="utf-8")).get("project_root")
except (OSError, ValueError, TypeError):
    print("owner-state")
    raise SystemExit(1)
if not isinstance(prior, str) or not prior:
    print("owner-state")
    raise SystemExit(1)
if os.path.realpath(prior) != os.path.realpath(target):
    print("foreign-owner")
    raise SystemExit(1)
if pointer.is_symlink():
    print("pointer-symlink")
    raise SystemExit(1)
elif pointer.is_file():
    resolved = subprocess.run([sys.executable, helper, target],
                              capture_output=True, text=True, check=False)
    if resolved.returncode or os.path.realpath(resolved.stdout.strip()) != os.path.realpath(rig):
        print("pointer-mismatch")
        raise SystemExit(1)
PYEOF
      )"; then
        case "$_owner_refusal_reason" in
          pointer-symlink)
            error "Refusing a symlinked .rigpath pointer: $TARGET/.rigpath"
            error "The pointer is not a regular file, so following it could bind this project to an unintended Rig directory. Replace it with a regular file or remove it before installing."
            ;;
          foreign-owner)
            error "Rig directory already belongs to another project: $EXTERNAL_RIG_DIR"
            error "Choose a distinct --rig-dir or project name before installing."
            ;;
          *)
            error "Rig directory ownership could not be verified safely: $EXTERNAL_RIG_DIR"
            error "The recorded owner, pointer, or ownership metadata is missing, malformed, or unsafe; refusing before any write."
            ;;
        esac
        exit 1
      fi
    fi
    if [[ "$AGENT_DRY_RUN" == true ]]; then
      # agent-plan: classification only, never create the external .rig/ dir.
      # An existing install (the realistic agent-plan target) already has this
      # directory; canonicalize it read-only. A missing directory here means
      # the install is in an unusual state outside 444-A's scope — leave the
      # path unresolved rather than mutate the filesystem to find out.
      [[ -d "$EXTERNAL_RIG_DIR" ]] && EXTERNAL_RIG_DIR="$(cd "$EXTERNAL_RIG_DIR" && pwd)"
    else
      mkdir -p "$EXTERNAL_RIG_DIR" || { error "Cannot create directory: $EXTERNAL_RIG_DIR"; exit 1; }
      EXTERNAL_RIG_DIR="$(cd "$EXTERNAL_RIG_DIR" && pwd)"
    fi
    RIGPATH_FILE="$TARGET/.rigpath"
    info "External .rig/ location: $EXTERNAL_RIG_DIR"
  fi

  # ── Manifest path ─────────────────────────────────────────────────────────
  # Stored in .rig/memory/ so it lives alongside the other memory files.
  # For external .rig/ installs, it follows .rig/ to the external directory.
  # The manifest is committed to the repo (not gitignored) — see memory/.gitignore.
  if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
    MANIFEST_FILE="$EXTERNAL_RIG_DIR/memory/.rig-manifest"
  else
    MANIFEST_FILE="$TARGET/.rig/memory/.rig-manifest"
  fi
  PROJECT_TARGET_STATE="$(dirname "$(dirname "$MANIFEST_FILE")")/install-targets.json"
  # issue #463: must run BEFORE any write below, against the manifest exactly
  # as it exists at the start of this run — see the matching global-layer
  # call and comment above for the full explanation of why this cannot run
  # in postflight instead.
  report_future_manifest_revisions "${MANIFEST_FILE}.json" project
  if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
    # agent-plan: classification only, never recover an interrupted transaction.
    if [[ "$AGENT_DRY_RUN" != true ]]; then
      # Upgrade bookkeeping can journal .git/info/exclude under the common
      # directory for repo, external, and stealth tracking. A linked worktree
      # keeps that directory outside TARGET, so recovery must allow it even
      # when the project is not in stealth mode.
      _RECOVERY_GIT_COMMON="$(git_common_dir "$TARGET" || true)"
      _RECOVERY_MANIFEST_BASE="$(upgrade_manifest_base "$MANIFEST_FILE")"
      recover_upgrade_layer "$TARGET" "$TARGET" "${EXTERNAL_RIG_DIR:-}" \
        "$_RECOVERY_GIT_COMMON" "$_RECOVERY_MANIFEST_BASE" || exit 2
      recover_upgrade_transaction "$TARGET"
      if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
        recover_upgrade_transaction "$EXTERNAL_RIG_DIR"
      fi
      [[ -z "$_RECOVERY_GIT_COMMON" ]] || recover_upgrade_transaction "$_RECOVERY_GIT_COMMON"
    fi
    if [[ "$RECOVER_ONLY" == true ]]; then exit 0; fi
    # Take the whole-tree "known good before" snapshot only after any
    # interrupted prior transaction has been recovered, so it reflects
    # consistent state — never a mid-rollback one.
    preflight_snapshot_project "$TARGET"
  fi
  _PROJECT_STATE_FUTURE=false
  PREVIOUS_PROJECT_AGENT=""
  if [[ "$COLLISION_STRATEGY" == upgrade && -f "$PROJECT_TARGET_STATE" ]]; then
    _saved_project="$(read_agent_state "$PROJECT_TARGET_STATE")" || _project_state_status=$?
    PREVIOUS_PROJECT_AGENT="${_saved_project:-}"
    _PREVIOUS_PROJECT_ROOT=""
    if [[ "${_project_state_status:-0}" -ne 2 && "${_project_state_status:-0}" -ne 3 ]]; then
      _PREVIOUS_PROJECT_ROOT="$(read_project_root "$PROJECT_TARGET_STATE")"
    fi
    if [[ "${_project_state_status:-0}" -eq 3 ]]; then
      _PROJECT_STATE_FUTURE=true
      [[ -n "$_FLAG_PROJECT_AGENT" ]] || { error "Future project target metadata requires --project-agent"; exit 2; }
    elif [[ "${_project_state_status:-0}" -eq 2 ]]; then error "Malformed project target metadata: $PROJECT_TARGET_STATE"; exit 1
    elif [[ -z "$_FLAG_PROJECT_AGENT" && "$_INTERACTIVE_AGENT_CHOICE" != true ]]; then PROJECT_AGENT="$_saved_project"
    fi
  fi
  maybe_enable_codex_runtime_project_target "$TARGET" "$PROJECT_TARGET_STATE"
  # Issue #1090: the OpenCode tree is only rendered when opencode is in the
  # selection, so a saved selection that dropped it freezes the installed
  # .opencode/ layer. The recorded manifest provider (or, for legacy manifests,
  # the generated artifacts on disk) proves the layer is already installed.
  maybe_enable_opencode_project_target "$TARGET" "${MANIFEST_FILE}.json"
  _PROJECT_PRESENT_UNSELECTED_OPENCODE=false
  if [[ "$PROJECT_AGENT" != none ]] && ! has_agent "$PROJECT_AGENT" opencode &&
     project_has_opencode_layer "$TARGET" "${MANIFEST_FILE}.json"; then
    _PROJECT_PRESENT_UNSELECTED_OPENCODE=true
  fi

  # #1075: capture the pre-install state before the first project write. This
  # runs after every read-only refusal gate above (future/malformed target
  # metadata) and after the provider settlement above, so a refused run leaves
  # no staging record and the captured providers match what the copy loop will
  # actually install.
  _baseline_rig_dir="$TARGET/.rig"
  if [[ "$RIG_TRACKING" == external || "$RIG_TRACKING" == stealth ]]; then
    _baseline_rig_dir="$EXTERNAL_RIG_DIR"
  fi
  # A project layer with no provider has no .rig-state.json success gate, so a
  # baseline started here could never be finalized. Leave it uncaptured and let
  # a later uninstall refuse with an inventory (the documented no-baseline rule).
  if [[ "$PROJECT_AGENT" != none &&
        ! -e "$_baseline_rig_dir/memory/.rig-manifest" &&
        ! -e "$_baseline_rig_dir/memory/.rig-manifest.json" &&
        ! -e "$_baseline_rig_dir/.rig-state.json" && ! -e "$_baseline_rig_dir/VERSION" ]]; then
    case "$PROJECT_AGENT" in
      both) _baseline_providers="claude,codex" ;;
      all) _baseline_providers="claude,codex,opencode" ;;
      none|"") _baseline_providers="" ;;
      *) _baseline_providers="$PROJECT_AGENT" ;;
    esac
    _baseline_ignore=(--ignore-file .gitignore)
    [[ -d "$TARGET/.git" ]] && _baseline_ignore+=(--ignore-file ".git/info/exclude")
    if baseline_capture_begin --file "$_baseline_rig_dir/memory/install-baseline.json" \
      --layer project --host project --root "$TARGET" --rig-dir "$_baseline_rig_dir" \
      --target "$TARGET" --templates "$PROJECT_TEMPLATES" \
      --providers "$_baseline_providers" --tracking "$RIG_TRACKING" \
      "${_baseline_ignore[@]}"; then
      BASELINE_PROJECT_STARTED=true
    else
      warn "Could not capture the pre-install project baseline; this layer cannot be cleanly uninstalled."
    fi
  fi
  # Issue #930: remember the version this project was on before this run
  # rewrites .rig/VERSION (that happens after the copy loop, far too late for
  # rename carry-forward). Resolving the historical base at this release, not
  # at a possibly stale per-entry base_revision, keeps a later release's
  # rename from becoming an add/add conflict.
  UPGRADE_INSTALLED_VERSION=""
  if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
    _installed_version_file="$EXTERNAL_RIG_DIR/VERSION"
  else
    _installed_version_file="$TARGET/.rig/VERSION"
  fi
  if [[ -L "$_installed_version_file" ]]; then
    # Do not follow it: an unexpected symlink could name a release this
    # project was never on and silently pick the wrong ancestry base. Say so
    # and fall back to the recorded-baseline scan instead of skipping mutely.
    warn "Installed-version base unavailable: ${_installed_version_file} is a symlink; using the recorded baseline."
  elif [[ -f "$_installed_version_file" ]]; then
    # `read` returns 1 at EOF when the file has no trailing newline but still
    # assigns the content; `|| true` keeps that anchor instead of blanking it.
    IFS= read -r UPGRADE_INSTALLED_VERSION < "$_installed_version_file" || true
  fi
  # ── BREAKING CHANGE GATE (upgrade only) ───────────────────────────────────
  # Read the project's installed Rig version and surface any breaking changes
  # between it and the incoming installer version before touching any files.
  # Tests can override _RIG_TEST_CHANGELOG to point to a controlled fixture.
  if [[ "$COLLISION_STRATEGY" == "upgrade" ]]; then
    _installed_version="${UPGRADE_INSTALLED_VERSION:-unknown}"
    _changelog_path="${_RIG_TEST_CHANGELOG:-$SCRIPT_DIR/CHANGELOG.md}"
    _show_breaking_changes "$_installed_version" "$_changelog_path"
  fi

  # ── VERSIONED MIGRATIONS (#925) ────────────────────────────────────────────
  # Same transaction as the global layers: under the writer lock, before the
  # project copy loop, with the pre-run installed version from the live stamp.
  # The runner reads the layer from the state record, so global-only steps are
  # never offered here; a layer with no applicable steps runs as a true no-op.
  # A refusal exits with the runner's canonical error and leaves the project
  # layer uncopied. A pre-#924 layer has no state record and keeps the legacy
  # copy-loop behavior until its first recorded run.
  if [[ "$COLLISION_STRATEGY" == upgrade && "$PROJECT_AGENT" != none &&
        "$AGENT_DRY_RUN" != true ]]; then
    _project_migration_state="$(dirname "$PROJECT_TARGET_STATE")/.rig-state.json"
    _project_migration_stamp="$_installed_version_file"
    [[ -L "$_installed_version_file" ]] && _project_migration_stamp=""
    _project_migration_external=""
    if [[ "$RIG_TRACKING" == external || "$RIG_TRACKING" == stealth ]]; then
      _project_migration_external="$EXTERNAL_RIG_DIR"
    fi
    if [[ -f "$_project_migration_state" && -f "$MANIFEST_FILE" ]]; then
      acquire_global_writer_lock || exit 2
      if run_upgrade_migrations "project" \
          "$_project_migration_state" "$TARGET" "$MANIFEST_FILE" "$TARGET" \
          "$_project_migration_stamp" "$_project_migration_external"; then
        release_global_writer_lock
      else
        _project_migration_status=$?
        release_global_writer_lock
        exit "$_project_migration_status"
      fi
    fi
  fi

  blank

  # Succeeds when CLAUDE.md "$1" already declares issue-tracking: to a value other
  # than github. An absent line or an absent file counts as github (the shipped
  # default), so a fresh install and an existing GitHub project keep .github/.
  target_declares_non_github_tracker() {
    local claude_md="$1" count value
    [[ -f "$claude_md" ]] || return 1
    count="$(grep -c '^issue-tracking:' "$claude_md" 2>/dev/null || true)"
    [[ "${count:-0}" -eq 1 ]] || return 1
    value="$(sed -n 's/^issue-tracking:[[:space:]]*\([^[:space:]#][^[:space:]#]*\).*/\1/p' "$claude_md" 2>/dev/null |
      sed -e 's/^"\(..*\)"$/\1/' -e "s/^'\(..*\)'\$/\1/" || true)"
    [[ -n "$value" && "$value" != "github" ]]
  }

  # ── COMPONENT SELECTION ───────────────────────────────────────────────────
  # Skipped for intents 1–4 and when --target flag is provided.
  # Only shown for Custom (intent 5) when the user hasn't bypassed interactivity.
  if [[ "$_SKIP_COMPONENT_SELECTION" == true || -n "$_FLAG_TARGET" ]]; then
    component_choice="a"
  else
    echo "Which components do you want to install?"
    blank
    echo "  a) All (recommended)"
    echo "  b) Let me choose"
    blank
    read -r -p "$(echo -e "${BOLD}?${RESET} Choose [a/b] (default: a): ")" component_choice || true
    component_choice="${component_choice:-a}"
  fi

  # Component flags (all default to true)
  INSTALL_CLAUDE_MD=true
  INSTALL_MEMORY=true
  INSTALL_TASKS=true
  INSTALL_PROCESSES=true
  INSTALL_RULES=true
  INSTALL_CLAUDE_HOOKS=true
  INSTALL_COMMANDS=true
  INSTALL_GIT_HOOKS=true
  INSTALL_PROJECT_BRIEF=true
  # GitHub issue/PR templates are opt-out for non-GitHub trackers (#704). An
  # absent setting, a fresh target, and an existing GitHub project all keep
  # today's behavior; --no-github-templates wins over the automatic default.
  _GITHUB_TEMPLATES_DEFAULT="y"
  if target_declares_non_github_tracker "$TARGET/CLAUDE.md"; then
    _GITHUB_TEMPLATES_DEFAULT="n"
  fi
  [[ "$_GITHUB_TEMPLATES_DEFAULT" == "y" ]] && INSTALL_GITHUB=true || INSTALL_GITHUB=false

  if ! has_agent "$PROJECT_AGENT" claude; then
    INSTALL_CLAUDE_HOOKS=false
    INSTALL_COMMANDS=false
    INSTALL_SUBAGENTS=false
  fi

  if [[ "$component_choice" == "b" ]]; then
    # Show context-aware paths for .rig/ components
    RIG_LABEL=".rig/"
    if [[ "$RIG_TRACKING" == "external" ]]; then
      RIG_LABEL="${EXTERNAL_RIG_DIR}/"
    fi
    blank
    confirm "Install CLAUDE.md (project brain template)?" "y"     && INSTALL_CLAUDE_MD=true    || INSTALL_CLAUDE_MD=false
    confirm "Install memory system (${RIG_LABEL}memory/, PROGRESS, ERRORS)?" "y" && INSTALL_MEMORY=true   || INSTALL_MEMORY=false
    confirm "Install task lifecycle (${RIG_LABEL}tasks/backlog, active, done)?" "y" && INSTALL_TASKS=true  || INSTALL_TASKS=false
    confirm "Install process workflows (${RIG_LABEL}processes/)?" "y"  && INSTALL_PROCESSES=true   || INSTALL_PROCESSES=false
    confirm "Install rules (${RIG_LABEL}rules/)?" "y"                  && INSTALL_RULES=true        || INSTALL_RULES=false
    confirm "Install Claude Code hooks (.claude/hooks/, settings.json)?" "y" && INSTALL_CLAUDE_HOOKS=true || INSTALL_CLAUDE_HOOKS=false
    confirm "Install slash commands (.claude/commands/)?" "y"      && INSTALL_COMMANDS=true    || INSTALL_COMMANDS=false
    confirm "Install git hooks (.husky/, .gitleaks.toml)?" "y"     && INSTALL_GIT_HOOKS=true   || INSTALL_GIT_HOOKS=false
    confirm "Install GitHub templates (.github/)?" "$_GITHUB_TEMPLATES_DEFAULT" && INSTALL_GITHUB=true || INSTALL_GITHUB=false
    confirm "Install PROJECT_BRIEF.md template?" "y"               && INSTALL_PROJECT_BRIEF=true || INSTALL_PROJECT_BRIEF=false
    blank
  fi
  # The explicit flag is authoritative in every mode.
  if [[ "$_FLAG_NO_GITHUB_TEMPLATES" == true ]]; then
    INSTALL_GITHUB=false
  fi
  if [[ "$INSTALL_GITHUB" != true && "$_FLAG_NO_GITHUB_TEMPLATES" != true &&
        "$_GITHUB_TEMPLATES_DEFAULT" == "n" ]]; then
    info "GitHub templates: omitted (CLAUDE.md declares a non-GitHub issue-tracking: value; use the interactive answer or install them manually if needed)."
  fi

  blank
  info "Scaffolding into: $TARGET"
  _CLAUDE_MD_PREEXISTED=false
  if [[ -e "$TARGET/CLAUDE.md" || -L "$TARGET/CLAUDE.md" ]]; then
    _CLAUDE_MD_PREEXISTED=true
  fi
  info "Project name:     $PROJECT_NAME"
  if [[ "$RIG_TRACKING" == "external" ]]; then
    info ".rig/ location:   $EXTERNAL_RIG_DIR (external)"
  elif [[ "$RIG_TRACKING" == "exclude" ]]; then
    info ".rig/ tracking:   local only (.git/info/exclude)"
  elif [[ "$RIG_TRACKING" == "stealth" ]]; then
    info ".rig/ location:   $EXTERNAL_RIG_DIR (stealth — all Rig files excluded from git)"
  fi
  blank

  # ── FILE → COMPONENT MAPPING ──────────────────────────────────────────────
  # Returns 0 (install) or 1 (skip) for a given relative path.
  should_install_file() {
    local rel="$1"
    case "$rel" in
      CLAUDE.md)                           [[ "$INSTALL_CLAUDE_MD" == true ]]      ;;
      PROJECT_BRIEF.md)                    [[ "$INSTALL_PROJECT_BRIEF" == true ]]  ;;
      REVIEW.md)                           [[ "$INSTALL_REVIEW_POLICY" == true ]]  ;;
      .rig/memory/*)                       [[ "$INSTALL_MEMORY" == true ]]         ;;
      .rig/tasks/*)                        [[ "$INSTALL_TASKS" == true ]]          ;;
      .rig/processes/*)                    [[ "$INSTALL_PROCESSES" == true ]]      ;;
      .rig/rules/protected-paths.txt)      [[ "$INSTALL_CLAUDE_HOOKS" == true ]] || has_agent "$PROJECT_AGENT" codex ;;
      .rig/rules/*)                        [[ "$INSTALL_RULES" == true ]]          ;;
      .claude/hooks/subagent-start.sh)     [[ "$INSTALL_SUBAGENTS" == true ]] || has_agent "$PROJECT_AGENT" codex ;;
      .claude/hooks/*)                     [[ "$INSTALL_CLAUDE_HOOKS" == true ]] || has_agent "$PROJECT_AGENT" codex ;;
      .claude/settings*)                   [[ "$INSTALL_CLAUDE_HOOKS" == true ]]   ;;
      .codex/*)                            has_agent "$PROJECT_AGENT" codex        ;;
      .opencode/plugins/*|\
      .opencode/rig-guard/*|\
      .opencode/rig-session/*|\
      .opencode/rig-lifecycle/*|\
      .opencode/rig-observer/*)            has_agent "$PROJECT_AGENT" opencode     ;;
      .claude/commands/rig-doc-write.md|\
      .claude/commands/rig-doc-list.md|\
      .claude/commands/rig-doc-load.md|\
      .claude/commands/rig-doc-refresh.md|\
      docs/INDEX.md|\
      docs/features/*)                     [[ "$INSTALL_FEATURE_DOCS" == true ]]   ;;
      .claude/commands/rig-self-feedback.md|\
      .claude/commands/rig-self-improve.md)     [[ "$INSTALL_CONTRIBUTE" == true ]]     ;;
      .claude/commands/*|\
      .claude/agents/*)                    [[ "$INSTALL_COMMANDS" == true ]]       ;;
      .husky/*|.gitleaks.toml)             [[ "$INSTALL_GIT_HOOKS" == true ]]      ;;
      .github/*)                           [[ "$INSTALL_GITHUB" == true ]]         ;;
      *)                                   return 0 ;;  # install unknown files by default
    esac
  }

  # Codex skills use the same component choices as Claude commands, but do not
  # require the Claude command destination itself to be enabled.
  should_install_codex_command() {
    local rel="$1"
    case "$rel" in
      .claude/commands/rig-doc-write.md|\
      .claude/commands/rig-doc-list.md|\
      .claude/commands/rig-doc-load.md|\
      .claude/commands/rig-doc-refresh.md)
        [[ "$INSTALL_FEATURE_DOCS" == true ]] ;;
      .claude/commands/rig-self-feedback.md|\
      .claude/commands/rig-self-improve.md)
        [[ "$INSTALL_CONTRIBUTE" == true ]] ;;
      .claude/commands/*)
        return 0 ;;
      *)
        return 1 ;;
    esac
  }

  # ── UPGRADE AUTO-DETECT: enable feature-docs if already installed ─────────
  # Preserve the opt-in component when either provider has an old or current
  # feature-doc artifact; command renames must not require repeating the flag.
  if [[ "$INSTALL_FEATURE_DOCS" != true ]]; then
    for _fd_check in \
      "$TARGET/.claude/commands/doc-feature.md" \
      "$TARGET/.claude/commands/doc-list.md" \
      "$TARGET/.claude/commands/feature-context.md" \
      "$TARGET/.claude/commands/refresh-feature-doc.md" \
      "$TARGET/.claude/commands/rig-doc-feature.md" \
      "$TARGET/.claude/commands/rig-feature-context.md" \
      "$TARGET/.claude/commands/rig-refresh-feature-doc.md" \
      "$TARGET/.claude/commands/rig-doc-write.md" \
      "$TARGET/.claude/commands/rig-doc-list.md" \
      "$TARGET/.claude/commands/rig-doc-load.md" \
      "$TARGET/.claude/commands/rig-doc-refresh.md" \
      "$TARGET/.agents/skills/doc-feature/SKILL.md" \
      "$TARGET/.agents/skills/doc-list/SKILL.md" \
      "$TARGET/.agents/skills/feature-context/SKILL.md" \
      "$TARGET/.agents/skills/refresh-feature-doc/SKILL.md" \
      "$TARGET/.agents/skills/rig-doc-feature/SKILL.md" \
      "$TARGET/.agents/skills/rig-feature-context/SKILL.md" \
      "$TARGET/.agents/skills/rig-refresh-feature-doc/SKILL.md" \
      "$TARGET/.agents/skills/rig-doc-write/SKILL.md" \
      "$TARGET/.agents/skills/rig-doc-list/SKILL.md" \
      "$TARGET/.agents/skills/rig-doc-load/SKILL.md" \
      "$TARGET/.agents/skills/rig-doc-refresh/SKILL.md"; do
      if [[ -f "$_fd_check" ]]; then
        INSTALL_FEATURE_DOCS=true
        break
      fi
    done
  fi

  # ── UPGRADE AUTO-DETECT: enable subagents if already installed ─────────────
  if [[ "$INSTALL_SUBAGENTS" != true && -f "$TARGET/.claude/hooks/subagent-start.sh" ]]; then
    INSTALL_SUBAGENTS=true
  fi

  # ── UPGRADE AUTO-DETECT: enable contribute if already installed ─────────────
  if [[ "$INSTALL_CONTRIBUTE" != true ]]; then
    for _cc_check in \
      "$TARGET/.claude/commands/rig-gaps.md" \
      "$TARGET/.claude/commands/rig-propose.md" \
      "$TARGET/.claude/commands/rig-self-feedback.md" \
      "$TARGET/.claude/commands/rig-self-improve.md" \
      "$TARGET/.agents/skills/rig-gaps/SKILL.md" \
      "$TARGET/.agents/skills/rig-propose/SKILL.md" \
      "$TARGET/.agents/skills/rig-self-feedback/SKILL.md" \
      "$TARGET/.agents/skills/rig-self-improve/SKILL.md"; do
      if [[ -f "$_cc_check" ]]; then
        INSTALL_CONTRIBUTE=true
        break
      fi
    done
  fi

  # A non-interactive upgrade cannot ask which opt-in components to retain.
  # Warn when project instructions still reference a component that the unset
  # flag would skip, so the operator can rerun with the matching explicit flag.
  if [[ "$COLLISION_STRATEGY" == upgrade && -f "$TARGET/CLAUDE.md" ]]; then
    if [[ "$INSTALL_FEATURE_DOCS" != true ]] && \
      grep -Eq 'doc-feature|doc-list|feature-context|refresh-feature-doc|rig-doc-write|rig-doc-load|rig-doc-refresh|docs/INDEX.md|docs/features' "$TARGET/CLAUDE.md"; then
      warn "CLAUDE.md references feature-docs files that Upgrade will skip; rerun with --feature-docs."
    fi
    if [[ "$INSTALL_CONTRIBUTE" != true ]] && \
       grep -Eq 'rig-gaps|rig-self-feedback|rig-self-improve' "$TARGET/CLAUDE.md"; then
      warn "CLAUDE.md references contribute files that Upgrade will skip; rerun with --contribute."
    fi
    if [[ "$INSTALL_SUBAGENTS" != true ]] && \
       grep -Fq 'subagent-start.sh' "$TARGET/CLAUDE.md"; then
      warn "CLAUDE.md references subagent files that Upgrade will skip; rerun with --subagents."
    fi
  fi

  # User-owned instruction files are never rewritten, so name the retired
  # commands they still mention (issue #714).
  if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
    for _retired_ref_file in CLAUDE.md AGENTS.md; do
      [[ -f "$TARGET/$_retired_ref_file" && ! -L "$TARGET/$_retired_ref_file" ]] || continue
      if grep -Eq '(^|[^A-Za-z0-9_./$-])/(status|code-review|debug|run|ship|task|wrap|sprint|kickoff|recon|post-merge|session-name|doc-feature|doc-list|feature-context|pre-release-review|refresh-feature-doc|connector-preflight|explain|refactor|write-tests|rig-upgrade|rig-doctor|rig-version|rig-gaps|rig-watch|rig-recon|rig-wrap|rig-do|rig-doc-feature|rig-feature-context|rig-refresh-feature-doc|rig-pre-release-review|rig-review-comments|rig-review|rig-connector-preflight|rig-task-inventory|rig-memory|rig-run|rig-audit|rig-sweep|rig-propose)([^A-Za-z0-9_/-]|$)|(^|[^A-Za-z0-9_./$-])\$(code-review|ship|task|wrap|sprint|kickoff|recon|post-merge|session-name|doc-feature|doc-list|feature-context|pre-release-review|refresh-feature-doc|connector-preflight|explain|refactor|write-tests|rig-upgrade|rig-doctor|rig-version|rig-gaps|rig-watch|rig-recon|rig-wrap|rig-do|rig-doc-feature|rig-feature-context|rig-refresh-feature-doc|rig-pre-release-review|rig-review-comments|rig-review|rig-connector-preflight|rig-task-inventory|rig-memory|rig-run|rig-audit|rig-sweep|rig-propose)([^A-Za-z0-9_/-]|$)' \
        "$TARGET/$_retired_ref_file"; then
        warn "$_retired_ref_file mentions renamed Rig commands or skills. Update those references by hand using the rig- names shown in /rig-help or the Codex skill list; Upgrade preserves user-owned instructions. Mentions of Claude Code built-ins can stay."
      fi
    done
  fi

  if [[ "${LEGACY_ADOPTION_PENDING:-false}" == true && "$AGENT_DRY_RUN" != true ]]; then
    [[ -n "$PREFLIGHT_SNAPSHOT_DIR" && -d "$PREFLIGHT_SNAPSHOT_DIR/.rig" ]] || {
      error "Legacy Rig adoption requires a completed pre-flight backup."
      exit 1
    }
    if [[ "$(upgrade_destination_state "$EXTERNAL_RIG_DIR" "$PROJECT_TARGET_STATE")" != missing ]]; then
      error "Legacy Rig adoption found a conflicting owner record."
      exit 1
    fi
    ensure_upgrade_transaction "$EXTERNAL_RIG_DIR"
    begin_direct_writer_report "$EXTERNAL_RIG_DIR" "$PROJECT_TARGET_STATE" "install-targets.json"
    if ! write_agent_state "$PROJECT_TARGET_STATE" project "$PROJECT_AGENT" "$(cd "$TARGET" && pwd)" true; then
      error "Legacy Rig adoption lost the owner-record race; no owner was overwritten."
      exit 1
    fi
    # write_agent_state journaled the prepared inode before the exclusive
    # link; recovery removes only that exact owner record.
    mark_written_this_run "$PROJECT_TARGET_STATE"
    finish_direct_writer_report
    success "Adopted legacy Rig directory for this project: $EXTERNAL_RIG_DIR"
  fi

  # ── COPY PROJECT FILES ────────────────────────────────────────────────────
  REVIEW_POLICY_CREATED=false
  while IFS= read -r -d '' src_file; do
    rel="${src_file#$PROJECT_TEMPLATES/}"
    # Never install Python bytecode. A dirty template tree -- any test or
    # developer that imported a helper from templates/project/bin -- would
    # otherwise copy __pycache__ into the project, and a fresh stealth install
    # is asserted to be bytecode-free.
    if [[ "$rel" == *__pycache__* || "$rel" == *.pyc ]]; then
      continue
    fi
    if ! should_install_file "$rel"; then
      info "Component not selected — skipped: $rel"
      continue
    fi

    # REVIEW.md is an opt-in, user-owned, seed-once review policy. Create it
    # only when --review-policy selected it and nothing exists at the root;
    # never merge, upgrade, or overwrite an existing file under any strategy.
    # It is manifest-tracked as owner=user so upgrades and uninstall preserve it.
    if [[ "$rel" == "REVIEW.md" ]]; then
      if [[ -e "$TARGET/REVIEW.md" || -L "$TARGET/REVIEW.md" ]]; then
        info "Preserved existing REVIEW.md (user-owned, seed-once; not overwritten)"
        if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
          if [[ -n "$(read_manifest_hash "REVIEW.md")" ]]; then
            record_upgrade_result preserved-user "REVIEW.md"
          else
            record_upgrade_result skipped-untracked "REVIEW.md"
          fi
        fi
        continue
      fi
      if [[ "$RIG_TRACKING" == "stealth" ]]; then
        info "Stealth: seeding REVIEW.md locally; it is excluded from git and is not a shared base-branch policy unless you track it yourself."
      fi
      copy_file "$src_file" "$TARGET/REVIEW.md" "$TARGET" "REVIEW.md"
      if [[ "$AGENT_DRY_RUN" != true && -f "$TARGET/REVIEW.md" && ! -L "$TARGET/REVIEW.md" ]]; then
        REVIEW_POLICY_CREATED=true
      fi
      continue
    fi

    # The tip catalog needs provenance-aware adoption; the generic
    # manifest-aware path would preserve or merge it without the required
    # known-content proof (#1076).
    if [[ "$rel" == ".rig/contextual-tips.sh" && "$COLLISION_STRATEGY" == upgrade ]]; then
      if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
        _tips_dest="$EXTERNAL_RIG_DIR/${rel#.rig/}"
        _tips_base="$EXTERNAL_RIG_DIR"
      else
        _tips_dest="$TARGET/$rel"
        _tips_base="$TARGET"
      fi
      migrate_contextual_tips_catalog "$src_file" "$_tips_dest" "$_tips_base" "$rel"
      continue
    fi

    # Route .rig/ files to the external directory when applicable.
    # In stealth mode: skip .husky/ entirely (hooks go to .git/hooks/ later).
    # Always pass $rel (the template-relative path) as the 4th arg so
    # copy_file() can classify the file and update the manifest.
    if [[ "$RIG_TRACKING" == "stealth" && "$rel" == .husky/* ]]; then
      info "Stealth mode — deferring to .git/hooks/: $rel"
      continue
    elif [[ ( "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ) && "$rel" == .rig/* ]]; then
      rig_rel="${rel#.rig/}"
      dest_file="$EXTERNAL_RIG_DIR/$rig_rel"
      copy_file "$src_file" "$dest_file" "$EXTERNAL_RIG_DIR" "$rel"
    elif [[ "$rel" == .codex/* && "$COLLISION_STRATEGY" != upgrade ]]; then
      copy_codex_owned_initial "$src_file" "$TARGET/$rel" "$TARGET" "$rel"
    else
      dest_file="$TARGET/$rel"
      copy_file "$src_file" "$dest_file" "$TARGET" "$rel"
    fi
  done < <(find "$PROJECT_TEMPLATES" -type f -print0)

  # #903/#920: reconcile the repo-tracking ignore even when .rig/.gitignore is
  # a preserved customization. The copy loop has already installed/updated it.
  if [[ "$RIG_TRACKING" == repo ]]; then
    ensure_upgrade_artifacts_ignored "$TARGET/.rig/.gitignore" ".rig/.gitignore"
  fi

  # The voice CLI is canonical in templates/global/bin and must stay byte-equal
  # in every installed root (#1074). The project copy is what the session-start
  # hook resolves first, so it is installed for every project regardless of the
  # provider selection. VIBE.md travels with the project Rig directory.
  # A minimal installer source (some upgrade fixtures copy only the project
  # templates) legitimately lacks templates/global; skip the pair rather than
  # fail the whole install. A full source always ships both files.
  if [[ -f "$GLOBAL_TEMPLATES/bin/rig-vibe" ]]; then
    copy_file "$GLOBAL_TEMPLATES/bin/rig-vibe" "$TARGET/bin/rig-vibe" "$TARGET" "bin/rig-vibe"
    if [[ "$AGENT_DRY_RUN" != true && -f "$TARGET/bin/rig-vibe" && ! -L "$TARGET/bin/rig-vibe" ]]; then
      chmod +x "$TARGET/bin/rig-vibe"
    fi
    refresh_executable_manifest_entry "$TARGET/bin/rig-vibe" "bin/rig-vibe"
  fi
  if [[ -f "$GLOBAL_TEMPLATES/bin/rig-session-retention" ]]; then
    copy_file "$GLOBAL_TEMPLATES/bin/rig-session-retention" \
      "$TARGET/bin/rig-session-retention" "$TARGET" "bin/rig-session-retention"
    if [[ "$AGENT_DRY_RUN" != true && -f "$TARGET/bin/rig-session-retention" && ! -L "$TARGET/bin/rig-session-retention" ]]; then
      chmod +x "$TARGET/bin/rig-session-retention"
    fi
    refresh_executable_manifest_entry "$TARGET/bin/rig-session-retention" "bin/rig-session-retention"
  fi
  if [[ -f "$GLOBAL_TEMPLATES/rig/VIBE.md" ]]; then
    if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
      _vibe_doc_dest="$EXTERNAL_RIG_DIR/VIBE.md"
      _vibe_doc_base="$EXTERNAL_RIG_DIR"
    else
      _vibe_doc_dest="$TARGET/.rig/VIBE.md"
      _vibe_doc_base="$TARGET"
    fi
    copy_file "$GLOBAL_TEMPLATES/rig/VIBE.md" "$_vibe_doc_dest" "$_vibe_doc_base" ".rig/VIBE.md"
  fi

  # Codex discovers repository skills under .agents/skills/. Generate one
  # skill per selected Rig command from the canonical Claude command body so
  # the two agent targets do not acquire independently maintained workflows.
  # Generation happens in a staging directory. Generated skills use the same
  # manifest-aware ownership and customization protection as template files.
  if has_agent "$PROJECT_AGENT" codex; then
    _CODEX_SKILL_STAGE="$(mktemp -d /tmp/rig-codex-skills-XXXXXX)"
    _CODEX_COMMAND_SOURCES=()
    while IFS= read -r -d '' _command_src; do
      _command_rel="${_command_src#$PROJECT_TEMPLATES/}"
      if should_install_codex_command "$_command_rel"; then
        _CODEX_COMMAND_SOURCES+=("$_command_src")
      fi
    done < <(find "$PROJECT_TEMPLATES/.claude/commands" -maxdepth 1 -type f -name '*.md' -print0)

    if ! python3 "$SCRIPT_DIR/installer/generate-codex-skills.py" \
      --output "$_CODEX_SKILL_STAGE" --base-branch "$BASE_BRANCH" \
      --skills-source "$PROJECT_TEMPLATES/.claude/skills" \
      "${_CODEX_COMMAND_SOURCES[@]}"; then
      rm -rf "$_CODEX_SKILL_STAGE"
      error "Could not generate Codex command skills."
      exit 1
    fi

    while IFS= read -r -d '' _skill_src; do
      _skill_rel=".agents/skills/${_skill_src#"$_CODEX_SKILL_STAGE"/}"
      if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
        copy_file "$_skill_src" "$TARGET/$_skill_rel" "$TARGET" "$_skill_rel"
      else
        copy_codex_owned_initial "$_skill_src" \
          "$TARGET/$_skill_rel" "$TARGET" "$_skill_rel"
      fi
    done < <(find "$_CODEX_SKILL_STAGE" -type f -print0)
    rm -rf "$_CODEX_SKILL_STAGE"
  fi

  # OpenCode 2.4.2's checked project skill root is .opencode/skills/. Render
  # the same selected canonical command sources used for Codex, but keep the
  # OpenCode artifacts in a separate tree with their own provider provenance.
  OPENCODE_EXPECTED_PATHS=()
  if has_agent "$PROJECT_AGENT" opencode; then
    _OPENCODE_SKILL_STAGE="$(mktemp -d /tmp/rig-opencode-skills-XXXXXX)"
    _OPENCODE_COMMAND_SOURCES=()
    while IFS= read -r -d '' _command_src; do
      _command_rel="${_command_src#$PROJECT_TEMPLATES/}"
      if should_install_codex_command "$_command_rel"; then
        _OPENCODE_COMMAND_SOURCES+=("$_command_src")
      fi
    done < <(find "$PROJECT_TEMPLATES/.claude/commands" -maxdepth 1 -type f -name '*.md' -print0)

    # Render both families before installing either, so a rejected command
    # template cannot leave a newly installed skill set behind.
    _OPENCODE_COMMAND_STAGE="$RIG_RUN_TMPDIR/opencode-commands"
    if ! python3 "$SCRIPT_DIR/installer/generate-opencode-commands.py" \
      --output "$_OPENCODE_COMMAND_STAGE" --base-branch "$BASE_BRANCH" \
      "${_OPENCODE_COMMAND_SOURCES[@]}"; then
      rm -rf "$_OPENCODE_SKILL_STAGE"
      error "Could not generate OpenCode project commands."
      exit 1
    fi

    if ! python3 "$SCRIPT_DIR/installer/generate-opencode-skills.py" \
      --output "$_OPENCODE_SKILL_STAGE" --base-branch "$BASE_BRANCH" \
      "${_OPENCODE_COMMAND_SOURCES[@]}"; then
      rm -rf "$_OPENCODE_SKILL_STAGE"
      error "Could not generate OpenCode project skills."
      exit 1
    fi

    while IFS= read -r -d '' _skill_src; do
      _skill_rel=".opencode/skills/${_skill_src#"$_OPENCODE_SKILL_STAGE"/}"
      is_generated_opencode_skill "$_skill_rel" || {
        error "Refused unexpected OpenCode skill path: $_skill_rel"
        exit 1
      }
      OPENCODE_EXPECTED_PATHS+=("$_skill_rel")
      copy_file "$_skill_src" "$TARGET/$_skill_rel" "$TARGET" "$_skill_rel"
    done < <(find "$_OPENCODE_SKILL_STAGE" -type f -print0)
    rm -rf "$_OPENCODE_SKILL_STAGE"

    while IFS= read -r -d '' _command_src; do
      _command_rel=".opencode/commands/${_command_src#"$_OPENCODE_COMMAND_STAGE"/}"
      is_generated_opencode_command "$_command_rel" || {
        error "Refused unexpected OpenCode command path: $_command_rel"
        exit 1
      }
      OPENCODE_EXPECTED_PATHS+=("$_command_rel")
      copy_file "$_command_src" "$TARGET/$_command_rel" "$TARGET" "$_command_rel"
    done < <(find "$_OPENCODE_COMMAND_STAGE" -maxdepth 1 -type f -name 'rig-*.md' -print0)
  fi

  # Codex supports CLAUDE.md as a project-instruction fallback. Merge the
  # supported setting without replacing existing user fallback names or other
  # project configuration. Existing AGENTS.md files remain untouched and take
  # precedence according to Codex's instruction discovery order.
  if has_agent "$PROJECT_AGENT" codex; then
    _CODEX_CONFIG="$TARGET/.codex/config.toml"
    # guard_destination_before_write() directly, NOT upgrade_prepare_mutation()
    # -- same gap and fix as the notification-helper call sites above and the
    # .git/hooks/* fix (issue #451/#470/#471): the wrapper silently no-ops
    # under every strategy except "upgrade", so a merge-strategy install with
    # --project-agent codex never actually refused a symlinked/conflicting
    # .codex/config.toml (issue #477).
    if guard_destination_before_write "$TARGET" "$_CODEX_CONFIG" ".codex/config.toml"; then
      # Codex silently truncates its instruction chain at project_doc_max_bytes
      # (32 KiB by default) at startup, and the files nearest the working
      # directory are the ones it drops. Report the post-merge headroom here,
      # before the fallback is written. This is a read-only prediction and it
      # never blocks the install: refusing an install (or an upgrade) because
      # instructions are already long would strand the project on an old Rig
      # version. `rig doctor` is the gate that fails on an over-limit chain.
      _codex_chain_err="$(mktemp "${TMPDIR:-/tmp}/rig-codex-chain.XXXXXX" 2>/dev/null || true)"
      if [[ -n "$_codex_chain_err" ]]; then
        _codex_chain_report="$(python3 "$SCRIPT_DIR/installer/merge-codex-config.py" \
          --chain-report "$TARGET" 2>"$_codex_chain_err" || true)"
        _codex_chain_failure="$(head -n 1 "$_codex_chain_err" 2>/dev/null || true)"
        rm -f "$_codex_chain_err"
      else
        _codex_chain_report="$(python3 "$SCRIPT_DIR/installer/merge-codex-config.py" \
          --chain-report "$TARGET" 2>/dev/null || true)"
        _codex_chain_failure=""
      fi
      if [[ -z "$_codex_chain_report" ]]; then
        # A silent skip would hide a broken evaluation, which is exactly the
        # case the check exists to catch.
        warn "Could not evaluate the Codex instruction chain${_codex_chain_failure:+: $_codex_chain_failure}"
      else
        _codex_chain_state="${_codex_chain_report%%$'\t'*}"
        _codex_chain_rest="${_codex_chain_report#*$'\t'}"
        _codex_chain_detail="${_codex_chain_rest%%$'\t'*}"
        _codex_chain_fix="${_codex_chain_rest#*$'\t'}"
        case "$_codex_chain_state" in
          fail)
            warn "Codex instruction chain is over its limit: $_codex_chain_detail. Fix: $_codex_chain_fix"
            ;;
          advisory)
            warn "Codex instruction chain is close to its limit: $_codex_chain_detail. Fix: $_codex_chain_fix"
            ;;
        esac
      fi
      # agent-plan: classification only, never invoke the merge script --
      # it performs a real write via merge-codex-config.py's atomic_write()
      # (including creating .codex/config.toml and its parent directory if
      # absent). Retro-audit finding, PR #446: this call had no
      # AGENT_DRY_RUN gate at all, unlike every other direct-writer
      # mutation in this file -- agent-plan (documented and relied upon
      # elsewhere as "zero writes, read-only") actually mutated
      # .codex/config.toml whenever --project-agent codex/both was passed.
      if [[ "$AGENT_DRY_RUN" != true ]]; then
        begin_direct_writer_report "$TARGET" "$_CODEX_CONFIG" ".codex/config.toml"
        if ! _codex_merge_result="$(python3 "$SCRIPT_DIR/installer/merge-codex-config.py" "$_CODEX_CONFIG")"; then
          error "Codex project config was not changed. Fix $_CODEX_CONFIG and retry."
          exit 1
        fi
        finish_direct_writer_report
        success "Codex project instructions: CLAUDE.md fallback ${_codex_merge_result}"
        # The merge is inert until Codex trusts the project: project .codex/
        # layers are gated on [projects."<path>"] trust_level in the user
        # config. Report that in the install summary instead of reporting a
        # merge Codex silently ignores (issue #818). Reuses the same trust
        # lookup as the instruction-chain preflight above. This never blocks
        # the install -- trust is the user's decision.
        _codex_trust_root="$(cd "$TARGET" && pwd)"
        _codex_trust_report="$(python3 "$SCRIPT_DIR/installer/merge-codex-config.py" \
          --trust-report "$_codex_trust_root" 2>/dev/null || true)"
        if [[ "${_codex_trust_report%%$'\t'*}" == untrusted ]]; then
          _codex_trust_rest="${_codex_trust_report#*$'\t'}"
          _CODEX_TRUST_DETAIL="${_codex_trust_rest%%$'\t'*}"
          _CODEX_TRUST_ACTION="${_codex_trust_rest#*$'\t'}"
        fi
      fi
    else
      info "Skipped Codex project config due to a conflicting destination."
    fi
  fi

  # ── WRITE INSTALLER VERSION INTO .rig/VERSION ─────────────────────────────
  # No static template file — write the running installer's version directly
  # so the installed project always reports the correct Rig version without
  # requiring a separate template file bump on every release.
  _RIG_VER_DEST=""
  if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
    _RIG_VER_DEST="$EXTERNAL_RIG_DIR/VERSION"
  else
    _RIG_VER_DEST="$TARGET/.rig/VERSION"
  fi
  if [[ -n "$_RIG_VER_DEST" ]]; then
    if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
      _rig_version_base="$EXTERNAL_RIG_DIR"
    else
      _rig_version_base="$TARGET"
    fi
    if guard_destination_before_write "$_rig_version_base" "$_RIG_VER_DEST" ".rig/VERSION"; then
      # Record the version this project was on before the bump, while the old
      # value is still readable (issue #562: reports state version before/after).
      if [[ -f "$_RIG_VER_DEST" ]]; then
        IFS= read -r UPGRADE_VERSION_BEFORE < "$_RIG_VER_DEST" || UPGRADE_VERSION_BEFORE=""
      fi
      # agent-plan: classification only, never write .rig/VERSION.
      if [[ "$AGENT_DRY_RUN" != true ]]; then
        mkdir -p "$(dirname "$_RIG_VER_DEST")" 2>/dev/null || true
        echo "$INSTALLER_VERSION" > "$_RIG_VER_DEST"
        write_manifest_entry "$(sha256_file "$_RIG_VER_DEST")" ".rig/VERSION" "$MANIFEST_FILE" "$_RIG_VER_DEST"
      fi
    else
      info "Skipped .rig/VERSION due to a conflicting destination."
    fi
  fi

  # ── SUBSTITUTE PLACEHOLDERS ───────────────────────────────────────────────
  TARGET_ABS="$(cd "$TARGET" && pwd)"

  # A moved project keeps its installed target metadata, but generated
  # absolute paths in settings still point at the old root. Rewrite the JSON
  # atomically before the normal placeholder substitution so hooks remain
  # bound to the current project without touching unrelated files.
  # Audited under issue #482's upgrade_prepare_mutation() call-site sweep and
  # deliberately left on the upgrade-only wrapper, unlike the other call
  # sites this sweep migrated to guard_destination_before_write(): the
  # enclosing `COLLISION_STRATEGY == upgrade` check right below already
  # restricts this whole block to upgrade-only, so the wrapper's own gate
  # is correct here, not a silent no-op under merge/skip/overwrite --
  # moved-project detection (_PREVIOUS_PROJECT_ROOT) is inherently an
  # upgrade-only concept in the first place.
  if [[ "$COLLISION_STRATEGY" == upgrade && -n "${_PREVIOUS_PROJECT_ROOT:-}" &&
        "$_PREVIOUS_PROJECT_ROOT" != "$TARGET_ABS" ]]; then
    if upgrade_prepare_mutation "$TARGET" "$TARGET/.claude/settings.json" ".claude/settings.json"; then
      rewrite_project_root_references "$TARGET/.claude/settings.json" \
        "$_PREVIOUS_PROJECT_ROOT" "$TARGET_ABS" || {
        error "Could not update moved-project paths in .claude/settings.json."
        exit 1
      }
      _migrated_source="$_DRY_RUN_SETTINGS_SNAPSHOT"
      _migrated_expected=""
      if [[ -z "$_migrated_source" || ! -f "$_migrated_source" ]]; then
        _migrated_source="$TARGET/.claude/settings.json"
      fi
      _migrated_expected="$(expected_write_descriptor \
        "$_migrated_source" "$TARGET/.claude/settings.json" \
        "$TARGET" ".claude/settings.json")"
      remember_expected_settings_snapshot "$_migrated_expected"
      success "Updated moved-project paths in .claude/settings.json"
      record_upgrade_result migrated ".claude/settings.json" "" "$_migrated_expected"
    fi
  fi

  TARGET_CLAUDE="$TARGET/CLAUDE.md"
  if [[ "$PROJECT_CLAUDE_PRESERVED_USER" != true && -f "$TARGET_CLAUDE" ]] && \
     guard_destination_before_write "$TARGET" "$TARGET_CLAUDE" "CLAUDE.md"; then
    # agent-plan: classification only, never substitute placeholders.
    if [[ "$AGENT_DRY_RUN" != true ]]; then
      python3 - "$TARGET_CLAUDE" "$PROJECT_NAME" <<'PYEOF'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
path.write_text(path.read_text(encoding="utf-8").replace("[Project Name]", sys.argv[2]), encoding="utf-8")
PYEOF
      success "Substituted [Project Name] in CLAUDE.md"
    fi
  fi

  # ── INJECT SubagentStart hook when --subagents is active ─────────────────
  # The settings.json template omits SubagentStart by default (it's opt-in).
  # When INSTALL_SUBAGENTS=true (via --subagents or auto-detect), inject the
  # SubagentStart entry with [REPO_ROOT] placeholder; it is substituted below.
  #
  # Migrated (back) to guard_destination_before_write() -- issue #493. This
  # step and the [REPO_ROOT] substitution step right below it both run
  # immediately after the SAME settings.json was just created or smart-merged
  # earlier in this SAME run (see the "settings.json: always smart-merge"
  # branch in copy_file(), whose own _upgrade_write() call already correctly
  # backs up a genuinely pre-existing settings.json before overwriting it).
  # guard_destination_before_write() previously couldn't distinguish "this
  # file existed before this run started" from "this file was written
  # moments ago by an earlier step in this same run" -- migrating this call
  # site took a second, spurious backup of the just-created/just-merged
  # file, silently clobbering the smart-merge's own correct backup (broke
  # issue #470's regression test) -- reverted to upgrade_prepare_mutation()
  # to unblock at the time. #493 fixed the root cause: every write path that
  # can reach settings.json earlier in the same run (copy_file()'s create
  # branch, _upgrade_write()) now calls mark_written_this_run(), and
  # guard_destination_before_write() skips the backup entirely for a
  # same-run creation via was_written_this_run() -- safe to migrate back.
  if [[ "$INSTALL_SUBAGENTS" == true && "$AGENT_DRY_RUN" != true && -f "$TARGET/.claude/settings.json" ]] && \
     guard_destination_before_write "$TARGET" "$TARGET/.claude/settings.json" ".claude/settings.json"; then
    if command -v python3 >/dev/null 2>&1; then
      python3 - "$TARGET/.claude/settings.json" <<'PYEOF' 2>/dev/null || true
import json, sys
path = sys.argv[1]
with open(path) as f:
    s = json.load(f)
hooks = s.setdefault('hooks', {})
if 'SubagentStart' not in hooks:
    hooks['SubagentStart'] = [{'hooks': [{'type': 'command',
        'command': 'bash [REPO_ROOT]/.claude/hooks/subagent-start.sh'}]}]
    with open(path, 'w') as f:
        json.dump(s, f, indent=2)
        f.write('\n')
PYEOF
      success "Wired SubagentStart hook in .claude/settings.json"
    fi
  fi

  # Substitute [REPO_ROOT] in settings.json with the absolute project path.
  # This step runs after copy/merge to ensure the final file has the real
  # path. Migrated (back) to guard_destination_before_write() -- see the
  # SubagentStart injection comment immediately above for why (issue #493).
  TARGET_SETTINGS="$TARGET/.claude/settings.json"
  if [[ -f "$TARGET_SETTINGS" ]] && \
     guard_destination_before_write "$TARGET" "$TARGET_SETTINGS" ".claude/settings.json"; then
    # agent-plan: classification only, never substitute placeholders.
    if [[ "$AGENT_DRY_RUN" != true ]]; then
      _settings_rendered="$(rig_temp_file settings-rendered)"
      render_repo_root_settings "$TARGET_SETTINGS" "$_settings_rendered" "$TARGET_ABS"
      cat "$_settings_rendered" > "$TARGET_SETTINGS"
      rm -f "$_settings_rendered"
      success "Substituted [REPO_ROOT] in .claude/settings.json → $TARGET_ABS"
      # settings.json is rewritten here after copy_file recorded it, so its
      # recorded after-state is stale for exactly the same reason
      # _subst_base_branch()'s files were (issue #562). Refresh it, or rollback
      # refuses the file as "edited since the upgrade".
      record_report_artifact "refresh" "$TARGET" ".claude/settings.json" \
        "" "" "" "$(sha256_file "$TARGET_SETTINGS")" \
        "$(manifest_artifact_mode "$TARGET_SETTINGS")" "file" ""
    fi
  fi

  # Render the placeholders project_template_placeholders() assigns to this
  # path. The call sites below only nominate candidate files; the per-path
  # policy decides what (if anything) is substituted, so documentation that
  # names a placeholder is left alone.
  _BASE_ESC="$(sed_escape_replacement "$BASE_BRANCH")"
  _UPSTREAM_ESC="$(sed_escape_replacement "$UPSTREAM_REPO")"
  _subst_base_branch() {
    local f="$1" base="$TARGET" rel target_rig_dir="${_TARGET_RIG_DIR:-}" modes
    [[ -f "$f" ]] || return 0
    rel="${f#"$TARGET"/}"
    if [[ -n "$target_rig_dir" && "$f" == "$target_rig_dir/"* ]]; then
      base="$target_rig_dir"
      rel=".rig/${f#"$target_rig_dir"/}"
    fi
    modes="$(project_template_placeholders "$rel")"
    [[ -n "$modes" ]] || return 0
    if [[ "$rel" == "CLAUDE.md" && "$PROJECT_CLAUDE_PRESERVED_USER" == true ]]; then
      return 0
    fi
    # Only a path this release still ships may have its baseline rewritten
    # below. retire_rig_artifacts() runs after this block, so a retired (or
    # renamed) old path is still on disk and still allowlisted here, and its
    # on-disk bytes may be the user's customization, not Rig content. Refreshing
    # the baseline to those bytes makes the flat/JSON entry match the disk, so
    # the later general carry pass skips the path as unmodified (its "disk hash
    # differs from baseline" gate), so the successor is installed clean --
    # silently losing the customization (#1056). Returning here keeps the
    # retired path's baseline at the rendered template the retiring release
    # wrote, which is what proves its successor by template provenance.
    project_artifact_shipped "$rel" || return 0
    # A customized or conflicting file this run skipped is not substituted and
    # its manifest baseline is not refreshed. Check before the destination
    # guard, which backs the file up and marks it as written this run.
    upgrade_skipped_path "$rel" "$f" && return 0
    guard_destination_before_write "$base" "$f" "$rel" || return 0
    # agent-plan: classification only, never substitute placeholders.
    [[ "$AGENT_DRY_RUN" == true ]] && return 0
    case " $modes " in
      *" base "*) sed_inplace "s/\\[BASE_BRANCH\\]/${_BASE_ESC}/g" "$f" ;;
    esac
    case " $modes " in
      *" upstream "*) [[ -n "$UPSTREAM_REPO" ]] && sed_inplace "s/\\[UPSTREAM_REPO\\]/${_UPSTREAM_ESC}/g" "$f" ;;
    esac
    # Refresh the manifest hash for whatever this substitution just changed.
    # A manifest entry recorded earlier in this same run (by copy_file()'s
    # write_manifest_entry() call, before this substitution ever ran) goes
    # stale against the content this run itself just wrote -- confirmed
    # live under --strategy agent-upgrade: 4 of 5 updated files (every one
    # containing [BASE_BRANCH]) kept their pre-substitution hash in both
    # manifest files despite fresh on-disk content, misclassifying an
    # untouched file as "customized" on the very next upgrade. Issue #498.
    # Every path reaching here is still shipped (the project_artifact_shipped
    # guard above), so this refresh can never turn a retired path's baseline
    # into its customized bytes (#1056).
    upgrade_converged_path "$rel" || \
      write_manifest_entry "$(sha256_file "$f")" "$rel" "$MANIFEST_FILE" "$f"
    # The durable upgrade report goes stale here for exactly the same reason
    # (issue #562). _upgrade_write() recorded this file's after-state before
    # the substitution above, so a later `rig upgrade rollback` would compare
    # the pre-substitution hash against real on-disk content and refuse the
    # file as "edited since the upgrade". Re-record the true after-state; the
    # report writer keeps the first entry's before/backup and the last
    # entry's after.
    # The refresh must key on the SAME (base, rel) pair copy_file() used, or
    # the collapse in write_upgrade_report() will not match it to the recorded
    # change and will silently drop it -- leaving a stale `after` hash that
    # makes rollback refuse the file as "edited since the upgrade".
    #
    # `$base` above is the *manifest* base (the .rig root for .rig/* paths).
    # copy_file() instead uses $EXTERNAL_RIG_DIR for external/stealth tracking
    # and $TARGET for repo/local -- where the in-repo .rig lives *under*
    # $TARGET, so the manifest base and the copy base differ.
    local _report_base="$TARGET"
    if [[ ( "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ) &&
          -n "${EXTERNAL_RIG_DIR:-}" && "$f" == "$EXTERNAL_RIG_DIR"/* ]]; then
      _report_base="$EXTERNAL_RIG_DIR"
    fi
    if [[ "$f" == "$_report_base"/* ]]; then
      record_report_artifact "refresh" "$_report_base" "${f#"$_report_base"/}" \
        "" "" "" "$(sha256_file "$f")" "$(manifest_artifact_mode "$f")" "file" ""
    fi
  }
  _subst_base_branch "$TARGET/CLAUDE.md"
  _subst_base_branch "$TARGET/.claude/commands/rig-ship.md"
  _subst_base_branch "$TARGET/.claude/commands/rig-post-merge.md"
  # These four command files carry [UPSTREAM_REPO] but no usable
  # [BASE_BRANCH] site (rig-self-upgrade's are literal documentation). Before #887
  # they were never passed here, so a converted template would ship the raw
  # placeholder. project_template_placeholders() limits them to the slug.
  _subst_base_branch "$TARGET/.claude/commands/rig-self-feedback.md"
  _subst_base_branch "$TARGET/.claude/commands/rig-help.md"
  _subst_base_branch "$TARGET/.claude/commands/rig-review-diff.md"
  _subst_base_branch "$TARGET/.claude/commands/rig-self-upgrade.md"
  # .rig/processes/ may be in-repo or external
  _TARGET_RIG_DIR="$TARGET/.rig"
  if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
    _TARGET_RIG_DIR="$EXTERNAL_RIG_DIR"
  fi
  _subst_base_branch "$_TARGET_RIG_DIR/processes/POST_MERGE_WORKFLOW.md"
  _subst_base_branch "$_TARGET_RIG_DIR/processes/SHIP_WORKFLOW.md"
  success "Substituted [BASE_BRANCH] → $BASE_BRANCH and [UPSTREAM_REPO] → $UPSTREAM_REPO in workflow files"

  # Renamed commands are retired only after the replacements are installed and
  # [BASE_BRANCH]-substituted, so the manifest proves each replacement intact.
  retire_rig_artifacts project || exit 1
  # #927: renames the table never named are matched by template provenance and
  # carried the same way; an unproven successor is preserved and reported.
  carry_forward_unmapped_renames || exit 1
  retire_obsolete_opencode_artifacts || exit 1
  # Bytecode rows an earlier install recorded from an unclean template tree
  # (#791 stopped writing new ones, #795 cleans up the existing leftovers).
  retire_manifest_bytecode_paths || exit 1

  # agent-plan: most of the tracking-mode bookkeeping below (.rigpath, git
  # excludes, stale in-repo .rig/ cleanup) never calls record_upgrade_result
  # and isn't part of the UPGRADE_*_COUNT bookkeeping the schema mirrors.
  # Skip it outright under AGENT_DRY_RUN rather than guarding each of its
  # ~15 individual writes, since it produces nothing agent-plan needs to
  # report and must not run in a read-only preflight.
  #
  # Stealth .git/hooks/ install (lane 444-G) is the one exception, and it is
  # deliberately NOT nested inside this guard (see the standalone stealth
  # hook-install block right after this block closes, issue #458). It DOES
  # call record_upgrade_result (updated/skipped-customized), so agent-plan
  # needs it to run its customization detection even under AGENT_DRY_RUN —
  # otherwise agent-plan could report status:"success" right before
  # agent-upgrade refuses (exit 3) on the exact same customized hook.
  # _stealth_install_git_hook() itself gates every actual filesystem mutation
  # behind AGENT_DRY_RUN, so running it here under agent-plan still writes
  # nothing; it only classifies and records.
  # .rigpath's conflict-detection must run unconditionally, same as
  # .rig/VERSION above and the git-hook fix below it -- only the actual
  # write stays gated on AGENT_DRY_RUN. Retro-audit finding, PR #460: this
  # upgrade_prepare_mutation() call used to live entirely inside the
  # AGENT_DRY_RUN guard, so agent-plan never evaluated .rigpath's
  # destination state at all -- a real conflict there (e.g. a symlinked
  # .rigpath) would surface for the first time as an agent-upgrade refusal
  # the plan never warned about, the exact failure mode issue #458 was
  # filed to eliminate for the git-hook install loop.
  _RIGPATH_MUTATION_OK=false
  if [[ ( "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ) && -n "$RIGPATH_FILE" ]] \
     && guard_destination_before_write "$TARGET" "$RIGPATH_FILE" ".rigpath"; then
    _RIGPATH_MUTATION_OK=true
  fi

  if [[ "$AGENT_DRY_RUN" != true ]]; then

  # ── EXTERNAL .rig/ — write .rigpath and update git excludes ──────────────
  if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
    # Write the pointer file so hooks can resolve RIG_DIR at runtime
    if [[ "$_RIGPATH_MUTATION_OK" == true ]]; then
      begin_direct_writer_report "$TARGET" "$RIGPATH_FILE" ".rigpath"
      echo "$EXTERNAL_RIG_DIR" > "$RIGPATH_FILE"
      finish_direct_writer_report
      # #1075: record manifest provenance for the pointer so uninstall can
      # prove the installed bytes and delete a Rig-created pointer or restore
      # a pre-existing one from the baseline instead of keeping it unrestorable.
      write_manifest_entry "$(sha256_file "$RIGPATH_FILE")" ".rigpath" \
        "$MANIFEST_FILE" "$RIGPATH_FILE"
      success "Created .rigpath → $EXTERNAL_RIG_DIR"
    else
      info "Skipped .rigpath due to a conflicting destination."
    fi

    # Exclude .rigpath from git tracking (per-clone, not shared via .gitignore)
    GIT_EXCLUDE="$(git_metadata_path "$TARGET" info/exclude || true)"
    GIT_COMMON_DIR="$(dirname "$(dirname "$GIT_EXCLUDE")")"
    if [[ -f "$GIT_EXCLUDE" ]]; then
      if guard_destination_before_write "$GIT_COMMON_DIR" "$GIT_EXCLUDE" "info/exclude"; then
        begin_direct_writer_report "$GIT_COMMON_DIR" "$GIT_EXCLUDE" "info/exclude"
        # Anchor to the repository root; migrate a legacy unanchored line.
        if grep -qxF ".rigpath" "$GIT_EXCLUDE" 2>/dev/null; then
          _rig_exclude_tmp="$(mktemp "${TMPDIR:-/tmp}/rig-exclude.XXXXXX")"
          grep -vxF ".rigpath" "$GIT_EXCLUDE" > "$_rig_exclude_tmp" || true
          mv "$_rig_exclude_tmp" "$GIT_EXCLUDE"
        fi
        if ! grep -qxF "/.rigpath" "$GIT_EXCLUDE" 2>/dev/null; then
          echo "/.rigpath" >> "$GIT_EXCLUDE"
          success "Added /.rigpath to .git/info/exclude"
        else
          info "/.rigpath already in .git/info/exclude"
        fi
        finish_direct_writer_report
      else
        info "Skipped .git/info/exclude update due to a conflicting destination."
      fi
    else
      warn ".git/info/exclude not found — add '.rigpath' to your .gitignore manually"
    fi

    # Update CLAUDE.md @imports to use absolute paths for the external .rig/ dir
    TARGET_CLAUDE="$TARGET/CLAUDE.md"
    if [[ "$PROJECT_CLAUDE_PRESERVED_USER" != true && -f "$TARGET_CLAUDE" ]] && \
       guard_destination_before_write "$TARGET" "$TARGET_CLAUDE" "CLAUDE.md"; then
      python3 - "$TARGET_CLAUDE" "$EXTERNAL_RIG_DIR" <<'PYEOF'
import pathlib
import sys

target, rig_dir = sys.argv[1:]
path = pathlib.Path(target)
content = path.read_text(encoding="utf-8")
content = content.replace("@.rig/", "@" + rig_dir + "/")
content = content.replace("`.rig/memory/", "`" + rig_dir + "/memory/")
content = content.replace("`.rig/tasks/", "`" + rig_dir + "/tasks/")
path.write_text(content, encoding="utf-8")
PYEOF
      success "Updated CLAUDE.md to reference external .rig/ path"
      # Refresh the manifest hash for whatever this rewrite just changed --
      # same staleness bug #498 fixed for _subst_base_branch()'s touches,
      # just a third CLAUDE.md mutation site that fix didn't reach (this one
      # only runs for external/stealth tracking, after _subst_base_branch()
      # already ran and correctly refreshed the hash for its own edit).
      write_manifest_entry "$(sha256_file "$TARGET_CLAUDE")" "CLAUDE.md" "$MANIFEST_FILE" "$TARGET_CLAUDE"
      # And refresh the durable upgrade report's after-state for the same
      # reason (issue #562) -- otherwise rollback reads this file as edited
      # since the upgrade and refuses it.
      record_report_artifact "refresh" "$TARGET" "CLAUDE.md" "" "" "" \
        "$(sha256_file "$TARGET_CLAUDE")" "$(manifest_artifact_mode "$TARGET_CLAUDE")" "file" ""
    fi

    # Stale in-repo .rig/ cleanup: if the project has an old in-repo .rig/
    # (e.g. migrating from repo/local to stealth/external), offer to remove it.
    if [[ -d "$TARGET/.rig" ]]; then
      blank
      warn "In-repo .rig/ found at $TARGET/.rig/ — superseded by the external install at $EXTERNAL_RIG_DIR."
      if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
        warn "Left in place because upgrade rollback cannot restore a removed .rig/ directory."
        warn "Remove it manually after validating the upgrade:"
        warn "  rm -rf \"$TARGET/.rig\""
      else
        # Issue #880 review (F1): the non-interactive default is "keep" unless
        # the caller explicitly asked to migrate to stealth/external with
        # --tracking or --rig-dir. Deleting memory/ under flags is data loss,
        # and a local-tracking .rig/ may never have been in git. An interactive
        # operator can still say yes; a flag-driven run only removes it when
        # the migration itself was requested.
        _stale_rig_default="n"
        [[ "$_TRACKING_MIGRATION_REQUESTED" == true ]] && _stale_rig_default="y"
        if confirm "Remove the stale in-repo .rig/ now?" "$_stale_rig_default"; then
          rm -rf "$TARGET/.rig"
          success "Removed stale in-repo .rig/"
        else
          warn "Left in place. Remove it manually to clean git status:"
          warn "  rm -rf \"$TARGET/.rig\""
        fi
      fi
    fi
  fi

  # Apply a fresh user's explicit opt-in after every Rig-owned CLAUDE.md
  # substitution, including the external/stealth path rewrite above. Its
  # template-off manifest baseline stays intact. CLAUDE.md is user-owned, so
  # its explicit local value is preserved by the upgrade ownership rule.
  if [[ "$INSTALL_AUTO_APPROVE_MD" == true && "$_CLAUDE_MD_PREEXISTED" != true &&
        "$AGENT_DRY_RUN" != true && -f "$TARGET/CLAUDE.md" ]] &&
     guard_destination_before_write "$TARGET" "$TARGET/CLAUDE.md" "CLAUDE.md"; then
    sed_inplace 's/^auto-approve-md: off\([[:space:]]*#.*\)\{0,1\}$/auto-approve-md: on\1/' "$TARGET/CLAUDE.md"
    record_report_artifact "refresh" "$TARGET" "CLAUDE.md" \
      "" "" "" "$(sha256_file "$TARGET/CLAUDE.md")" \
      "$(manifest_artifact_mode "$TARGET/CLAUDE.md")" "file" ""
  fi

  # ── REPO/LOCAL/EXTERNAL: keep project-root upgrade backups out of git ────
  # .rig-backup/ holds pre-upgrade copies of the user's own files: local
  # customizations, and anything secret that only ever lived in them. Nothing
  # ignored it in repo/local tracking, so one routine `git add -A` after an
  # upgrade staged the whole tree (#980). External tracking has the same
  # project-root backup transaction even though $RIG_DIR itself is external
  # (#1013). .git/info/exclude is the right scope
  # for a per-clone artifact: every install/upgrade writes it here without
  # touching a user-owned tracked file, and "local only" already promises no
  # .gitignore change (see the tracking menu). The legacy in-repo layout,
  # $RIG_DIR/.rig-backup/, is additionally covered by the tracked
  # .rig/.gitignore entry (template + ensure_upgrade_artifacts_ignored).
  # Stealth already excludes the project-root tree in its own per-clone block.
  if [[ "$RIG_TRACKING" == "repo" || "$RIG_TRACKING" == "exclude" ||
        "$RIG_TRACKING" == "external" ]]; then
    GIT_EXCLUDE="$(git_metadata_path "$TARGET" info/exclude || true)"
    GIT_COMMON_DIR="$(dirname "$(dirname "$GIT_EXCLUDE")")"
    if [[ -f "$GIT_EXCLUDE" ]]; then
      if guard_destination_before_write "$GIT_COMMON_DIR" "$GIT_EXCLUDE" "info/exclude"; then
        begin_direct_writer_report "$GIT_COMMON_DIR" "$GIT_EXCLUDE" "info/exclude"
        # Anchored to the repository root. An unanchored legacy line matches
        # at any depth, so it already covers this path — avoid a duplicate.
        if grep -qxF "/.rig-backup/" "$GIT_EXCLUDE" 2>/dev/null ||
           grep -qxF ".rig-backup/" "$GIT_EXCLUDE" 2>/dev/null; then
          info "/.rig-backup/ already in .git/info/exclude"
        else
          printf "\n# The Rig upgrade backups — local pre-upgrade copies, never committed\n/.rig-backup/\n" >> "$GIT_EXCLUDE"
          success "Added /.rig-backup/ to .git/info/exclude (backups stay local)"
        fi
        finish_direct_writer_report
      else
        info "Skipped .git/info/exclude update due to a conflicting destination."
      fi
    else
      warn ".git/info/exclude not found — add '.rig-backup/' to your .gitignore manually"
    fi
  fi

  # ── LOCAL-ONLY: add .rig/ to .git/info/exclude ───────────────────────────
  if [[ "$RIG_TRACKING" == "exclude" ]]; then
    GIT_EXCLUDE="$(git_metadata_path "$TARGET" info/exclude || true)"
    GIT_COMMON_DIR="$(dirname "$(dirname "$GIT_EXCLUDE")")"
    if [[ -f "$GIT_EXCLUDE" ]]; then
      if guard_destination_before_write "$GIT_COMMON_DIR" "$GIT_EXCLUDE" "info/exclude"; then
        begin_direct_writer_report "$GIT_COMMON_DIR" "$GIT_EXCLUDE" "info/exclude"
        if ! grep -qF ".rig/" "$GIT_EXCLUDE"; then
          printf "\n# The Rig system files — local only, not shared with teammates\n.rig/\n" >> "$GIT_EXCLUDE"
          success "Added .rig/ to .git/info/exclude (local only — teammates won't see it)"
        else
          info ".rig/ already in .git/info/exclude"
        fi
        finish_direct_writer_report
      else
        info "Skipped .git/info/exclude update due to a conflicting destination."
      fi
    else
      warn ".git/info/exclude not found — add '.rig/' to your .gitignore manually"
    fi
  fi

  # ── STEALTH MODE: exclude all Rig artifacts + wire hooks to .git/hooks/ ──
  if [[ "$RIG_TRACKING" == "stealth" ]]; then
    GIT_EXCLUDE="$(git_metadata_path "$TARGET" info/exclude || true)"
    GIT_COMMON_DIR="$(dirname "$(dirname "$GIT_EXCLUDE")")"
    if [[ -f "$GIT_EXCLUDE" ]]; then
      if guard_destination_before_write "$GIT_COMMON_DIR" "$GIT_EXCLUDE" "info/exclude"; then
        begin_direct_writer_report "$GIT_COMMON_DIR" "$GIT_EXCLUDE" "info/exclude"
        # Helper: append entry only if not already present.
        # -x (whole-line) matters here: without it, a substring match on
        # "bin/rig" is satisfied by an already-written "bin/rig-sprint" line,
        # silently skipping the real "bin/rig" entry depending on find(1)'s
        # enumeration order. Exact-line matching removes that ordering hazard
        # for every entry, not just the bin/rig* ones.
        # Entries are anchored to the repository root. An unanchored ".claude/"
        # matches a directory of that name at any depth, which silently hides
        # template sources and new files under them (it hid a shipped command
        # template twice). Anchoring also migrates a legacy unanchored line the
        # installer previously wrote for the same path.
        _stealth_exclude() {
          local entry="/${1#/}"
          local legacy="${1#/}"
          local tmp
          if [ "$legacy" != "$entry" ] && grep -qxF "$legacy" "$GIT_EXCLUDE" 2>/dev/null; then
            tmp="$(mktemp "${TMPDIR:-/tmp}/rig-exclude.XXXXXX")"
            grep -vxF "$legacy" "$GIT_EXCLUDE" > "$tmp" || true
            mv "$tmp" "$GIT_EXCLUDE"
            info "Stealth: anchored legacy exclude $legacy -> $entry"
          fi
          if ! grep -qxF "$entry" "$GIT_EXCLUDE" 2>/dev/null; then
            echo "$entry" >> "$GIT_EXCLUDE"
            success "Stealth: excluded $entry from git"
          else
            info "Stealth: $entry already in .git/info/exclude"
          fi
        }

        if ! grep -qxF "# The Rig — stealth mode: all Rig artifacts excluded from git tracking" "$GIT_EXCLUDE" 2>/dev/null; then
          printf "\n# The Rig — stealth mode: all Rig artifacts excluded from git tracking\n" >> "$GIT_EXCLUDE"
        fi
        _stealth_exclude "CLAUDE.md"
        _stealth_exclude "PROJECT_BRIEF.md"
        if [[ "${REVIEW_POLICY_CREATED:-false}" == true ]]; then
          _stealth_exclude "REVIEW.md"
        fi
        _stealth_exclude ".claude/"
        _stealth_exclude ".agents/"
        _stealth_exclude ".codex/"
        if [[ -f "$MANIFEST_FILE" ]]; then
          while IFS=' ' read -r _stealth_hash _stealth_rel; do
            if is_generated_opencode_skill "$_stealth_rel" ||
               is_generated_opencode_command "$_stealth_rel" ||
               is_opencode_native_adapter "$_stealth_rel"; then
              _stealth_exclude "$_stealth_rel"
            fi
          done < "$MANIFEST_FILE"
        fi
        _stealth_exclude ".mcp.json"
        _stealth_exclude ".playwright-mcp/"
        _stealth_exclude ".github/"
        _stealth_exclude ".gitleaks.toml"
        _stealth_exclude "docs/INDEX.md"
        _stealth_exclude "docs/features/README.md"
        _stealth_exclude ".rig-backup/"
        _stealth_exclude ".rig/"
        # Exclude every generated launcher under bin/ — not just bin/rig.
        # Enumerated from the installer's own templates/project/bin/ source
        # rather than a hardcoded per-name list or a "bin/rig*" glob:
        #   - a hardcoded list drifts the moment a new launcher ships (this is
        #     exactly how bin/rig-connector-preflight, bin/rig-sprint, and
        #     bin/rig-tab-title-watch went unexcluded — they were added to
        #     templates/project/bin/ without a matching entry here);
        #   - a "bin/rig*" glob in .git/info/exclude is future-proof but would
        #     also silently swallow an unrelated file a project author later
        #     adds at bin/rig-<anything>, hiding it from git without their
        #     knowledge — not a call this installer should make on a user's
        #     behalf without asking.
        # Enumerating our own template source excludes exactly (and only)
        # what we install, with zero drift on future launcher additions and
        # zero risk of over-excluding a file we did not generate.
        if [[ -d "$PROJECT_TEMPLATES/bin" ]]; then
          while IFS= read -r -d '' _launcher_src; do
            _stealth_exclude "bin/$(basename "$_launcher_src")"
          done < <(find "$PROJECT_TEMPLATES/bin" -type f -print0)
        else
          _stealth_exclude "bin/rig"
        fi
        # rig-vibe ships from templates/global/bin (it is copied into the
        # project bin by the global-helper step), so the project-bin
        # enumeration above cannot see it. Name it explicitly; do not add a
        # bin/rig* glob, for the over-exclusion reason above.
        [[ -f "$GLOBAL_TEMPLATES/bin/rig-vibe" ]] && _stealth_exclude "bin/rig-vibe"
        [[ -f "$GLOBAL_TEMPLATES/bin/rig-session-retention" ]] && _stealth_exclude "bin/rig-session-retention"
        finish_direct_writer_report
      else
        info "Skipped stealth .git/info/exclude update due to a conflicting destination."
      fi
      # .rigpath is already excluded by the external-mode block above
    else
      warn ".git/info/exclude not found — stealth exclusions could not be applied."
      warn "Add manually: CLAUDE.md, PROJECT_BRIEF.md, REVIEW.md (when seeded with --review-policy), .claude/, .agents/, .codex/, generated .opencode/skills/rig-<name>/SKILL.md and .opencode/commands/rig-<name>.md paths, .opencode/plugins/rig-guard.ts, .opencode/rig-guard/, .opencode/plugins/rig-lifecycle.ts, .opencode/rig-lifecycle/, .mcp.json, .playwright-mcp/, .github/, .gitleaks.toml, docs/INDEX.md, docs/features/README.md, bin/rig*, .rigpath"
    fi
  fi

  fi # AGENT_DRY_RUN tracking-mode bookkeeping guard

  # #1075: the project baseline and its blobs can hold provider config bytes.
  # A repo-tracked .rig/ is committed, so keep the baseline local explicitly.
  if [[ "${BASELINE_PROJECT_STARTED:-false}" == true &&
        "$RIG_TRACKING" == repo && "$AGENT_DRY_RUN" != true ]]; then
    _baseline_exclude_file="$(git_metadata_path "$TARGET" info/exclude || true)"
    if [[ -n "$_baseline_exclude_file" ]]; then
      for _baseline_exclude_line in "/.rig/memory/install-baseline.json" \
                                  "/.rig/memory/install-baseline.blobs/"; do
        grep -qxF "$_baseline_exclude_line" "$_baseline_exclude_file" 2>/dev/null ||
          printf '%s\n' "$_baseline_exclude_line" >> "$_baseline_exclude_file"
      done
    fi
  fi

  # ── STEALTH MODE: wire hooks to .git/hooks/ (issue #458) ─────────────────
  # Deliberately outside the AGENT_DRY_RUN guard above: agent-plan needs
  # _stealth_install_git_hook()'s customization detection and
  # record_upgrade_result calls to run so a customized hook is reported via
  # conflicts[] during a read-only plan, not only during agent-upgrade.
  # _stealth_install_git_hook() itself gates every actual write (backup,
  # cp, chmod, manifest entry) behind AGENT_DRY_RUN, so this still performs
  # zero filesystem mutations under agent-plan — only classification.
  if [[ "$RIG_TRACKING" == "stealth" ]]; then
    # Copy .husky/ hook scripts directly to .git/hooks/ (Husky-free, per-clone)
    GIT_COMMON_DIR="$(git_common_dir "$TARGET" || true)"
    GIT_HOOKS_DIR="$GIT_COMMON_DIR/hooks"
    HUSKY_SRC="$PROJECT_TEMPLATES/.husky"
    CUSTOM_HOOKS_PATH="$(git -C "$TARGET" config --get core.hooksPath 2>/dev/null || true)"
    if [[ -n "$CUSTOM_HOOKS_PATH" ]]; then
      warn "Stealth: core.hooksPath is configured ($CUSTOM_HOOKS_PATH); Rig cannot safely replace hooks there."
      warn "Rig git hooks were not installed. Integrate them into core.hooksPath manually or unset it and rerun."
    elif [[ "$SKIP_GIT_HOOKS" == true ]]; then
      info "Stealth: --skip-git-hooks set — skipping .git/hooks/ writes."
    else
      # Warn when the target project already manages hooks via Husky — the Rig
      # hooks written here may be overwritten silently by 'npm install'/'prepare'.
      if [[ -d "$TARGET/.husky" ]]; then
        warn "Stealth: .husky/ detected — project already manages git hooks."
        warn "  Rig hooks written to .git/hooks/ may be overwritten by 'npm install' or 'prepare'."
        warn "  Re-run with --skip-git-hooks to skip .git/hooks/ writes."
      fi
      if [[ -d "$HUSKY_SRC" && -d "$GIT_HOOKS_DIR" ]]; then
        for hook_src in "$HUSKY_SRC"/pre-commit "$HUSKY_SRC"/commit-msg \
                        "$HUSKY_SRC"/post-commit "$HUSKY_SRC"/post-merge \
                        "$HUSKY_SRC"/filter-commit-message-inplace.sh; do
          hook_name="$(basename "$hook_src")"
          hook_dest="$GIT_HOOKS_DIR/$hook_name"
          if [[ -f "$hook_src" ]]; then
            _stealth_install_git_hook "$hook_src" "$hook_dest" "$hook_name"
          fi
        done
      else
        warn "Stealth: .git/hooks/ not found — git hooks were not installed."
      fi
    fi
  fi

  # ── EXECUTABLE BITS ───────────────────────────────────────────────────────
  HUSKY_DIR="$TARGET/.husky"
  CLAUDE_HOOKS_DIR="$TARGET/.claude/hooks"
  CODEX_HOOKS_DIR="$TARGET/.codex/hooks"
  RIG_DISPATCHER="$TARGET/bin/rig"

  if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
    if [[ -d "$HUSKY_DIR" || -L "$HUSKY_DIR" ]]; then
      upgrade_set_executable_bits "$HUSKY_DIR" '*' '.husky/'
      success "Set executable bits on .husky/ hooks"
    fi

    if [[ -d "$CLAUDE_HOOKS_DIR" || -L "$CLAUDE_HOOKS_DIR" ]]; then
      upgrade_set_executable_bits "$CLAUDE_HOOKS_DIR" '*.sh' '.claude/hooks/'
      success "Set executable bits on .claude/hooks/ scripts"
    fi

    if has_agent "$PROJECT_AGENT" codex && \
       [[ -d "$CODEX_HOOKS_DIR" || -L "$CODEX_HOOKS_DIR" ]]; then
      upgrade_set_executable_bits "$CODEX_HOOKS_DIR" '*.sh' '.codex/hooks/'
      success "Set executable bits on Codex hook adapters"
    fi

    if [[ -L "$RIG_DISPATCHER" ]]; then
      record_upgrade_destination_conflict 'bin/rig' symlink
    elif [[ -f "$RIG_DISPATCHER" ]]; then
      # agent-plan: classification only, never change file modes.
      # A skipped or converged (including partially converged) dispatcher
      # keeps the mode the user left (#920).
      [[ "$AGENT_DRY_RUN" == true ]] || upgrade_skipped_path bin/rig "$RIG_DISPATCHER" || \
        mode_preserved_this_run "$RIG_DISPATCHER" || chmod +x "$RIG_DISPATCHER"
      refresh_executable_manifest_entry "$RIG_DISPATCHER" "bin/rig"
      success "Set executable bit on bin/rig"
    fi
  else
    if [[ -d "$HUSKY_DIR" ]]; then
      chmod +x "$HUSKY_DIR/"* 2>/dev/null || true
      while IFS= read -r -d '' _hook_path; do refresh_executable_manifest_entry "$_hook_path" ".husky/$(basename "$_hook_path")"; done < <(find -P "$HUSKY_DIR" -maxdepth 1 -type f -print0)
      success "Set executable bits on .husky/ hooks"
    fi

    if [[ -d "$CLAUDE_HOOKS_DIR" ]]; then
      chmod +x "$CLAUDE_HOOKS_DIR/"*.sh 2>/dev/null || true
      while IFS= read -r -d '' _hook_path; do refresh_executable_manifest_entry "$_hook_path" ".claude/hooks/$(basename "$_hook_path")"; done < <(find -P "$CLAUDE_HOOKS_DIR" -maxdepth 1 -type f -name '*.sh' -print0)
      success "Set executable bits on .claude/hooks/ scripts"
    fi

    if has_agent "$PROJECT_AGENT" codex && [[ -d "$CODEX_HOOKS_DIR" ]]; then
      chmod +x "$CODEX_HOOKS_DIR/"*.sh 2>/dev/null || true
      while IFS= read -r -d '' _hook_path; do refresh_executable_manifest_entry "$_hook_path" ".codex/hooks/$(basename "$_hook_path")"; done < <(find -P "$CODEX_HOOKS_DIR" -maxdepth 1 -type f -name '*.sh' -print0)
      success "Set executable bits on Codex hook adapters"
    fi

    if [[ -f "$RIG_DISPATCHER" ]]; then
      chmod +x "$RIG_DISPATCHER"
      refresh_executable_manifest_entry "$RIG_DISPATCHER" "bin/rig"
      success "Set executable bit on bin/rig"
    fi
  fi

  # ── HUSKY INITIALIZATION ──────────────────────────────────────────────────
  # Skipped in stealth mode — hooks are already wired to .git/hooks/ above.
  # Also skipped entirely in agent mode: confirm() already defaults to "no"
  # non-interactively, but Husky init is an external side effect (npm/npx)
  # outside the file-convergence contract this lane implements — never run it
  # from agent-plan or agent-upgrade regardless of default behavior.
  if [[ "$INSTALL_GIT_HOOKS" == true && "$RIG_TRACKING" != "stealth" && -z "$AGENT_MODE" ]]; then
    if [[ -f "$TARGET/package.json" ]]; then
      blank
      info "package.json detected."
      if confirm "Initialize Husky? (runs: npx husky install)"; then
        if command -v npx >/dev/null 2>&1; then
          if (cd "$TARGET" && npx husky install); then
            success "Husky initialized"
          else
            warn "Husky initialization failed — run it manually:"
            echo "    cd $TARGET && npx husky install"
            echo "  If you see a permission error on node_modules/.bin/husky:"
            echo "    chmod +x $TARGET/node_modules/.bin/husky"
          fi
        else
          warn "npx not found — run 'npx husky install' manually in $TARGET"
        fi
      fi
    else
      warn "No package.json found in $TARGET."
      echo "  Husky requires a package.json. To set it up later:"
      echo "    cd $TARGET && npm init -y && npm install --save-dev husky && npx husky install"
    fi
  fi

  # ── BACKUP REPORT ─────────────────────────────────────────────────────────
  if [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR" ]]; then
    blank
    info "Originals backed up to: $BACKUP_DIR"
  fi

  # ── HUSKY HOOK CHANGE NOTICE (non-stealth only) ────────────────────────────
  # In stealth mode hooks land in .git/hooks/ (not tracked by git). In repo/local
  # mode, .husky/ files are in the working tree — surface any modifications so the
  # user knows to stage and commit them. The next session would otherwise flag the
  # hooks as stale without any indication they need committing.
  if [[ "$RIG_TRACKING" != "stealth" ]]; then
    _husky_changed=$(git -C "$TARGET" status --porcelain -- ".husky/" 2>/dev/null \
      | grep -v "^??" || true)
    if [[ -n "$_husky_changed" ]]; then
      blank
      info "Hook files modified — stage and commit to apply them:"
      while IFS= read -r _line; do
        info "  $_line"
      done <<< "$_husky_changed"
      info "  git add .husky/ && git commit -m 'chore(hooks): update Rig git hooks'"
    fi
  fi

  # Persist only after the selected layer and its required smoke checks succeed.
  if [[ "$AGENT_DRY_RUN" != true ]]; then
    _project_smoke="$(run_capability_smoke project "$PROJECT_AGENT" "$TARGET")" || { error "Postflight smoke failed: $_project_smoke"; exit 1; }
  fi
  if [[ "$_PROJECT_STATE_FUTURE" != true ]]; then
    if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
      _project_state_base="$EXTERNAL_RIG_DIR"
      _project_state_rel="install-targets.json"
    else
      _project_state_base="$TARGET"
      _project_state_rel=".rig/install-targets.json"
    fi
    if [[ "${LEGACY_ADOPTION_PENDING:-false}" == true && "$AGENT_DRY_RUN" != true ]]; then
      [[ -f "$PROJECT_TARGET_STATE" && ! -L "$PROJECT_TARGET_STATE" &&
         "$(sha256_file "$PROJECT_TARGET_STATE")" == "$LEGACY_ADOPTION_OWNER_SHA" ]] || {
        error "Legacy Rig owner record changed during upgrade; preserving the conflicting record."
        exit 1
      }
    elif guard_destination_before_write "$_project_state_base" "$PROJECT_TARGET_STATE" "$_project_state_rel"; then
      begin_direct_writer_report "$_project_state_base" "$PROJECT_TARGET_STATE" "$_project_state_rel"
      write_agent_state "$PROJECT_TARGET_STATE" project "$PROJECT_AGENT" "$TARGET_ABS"
      finish_direct_writer_report
    fi
  fi
  if [[ "$AGENT_DRY_RUN" != true ]]; then
    success "Postflight targets: project=$PROJECT_AGENT; smoke=$_project_smoke"
  fi

  # The project layer has completed its final state write. Commit before the
  # report is assembled so its backup path names the finalized directory.
  finalize_upgrade_layer

  if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
    if [[ "$RIG_TRACKING" == "external" || "$RIG_TRACKING" == "stealth" ]]; then
      # See report_stale_manifest_entries()'s rig_root doc comment: external/
      # stealth manifests mix $TARGET-rooted and $EXTERNAL_RIG_DIR-rooted
      # rels in one file, so both roots must be passed (issue #444, lane
      # 444-E — this audit was previously skipped outright for these two
      # layouts).
      report_stale_manifest_entries "${MANIFEST_FILE}.json" "$TARGET" project "$EXTERNAL_RIG_DIR"
    else
      report_stale_manifest_entries "${MANIFEST_FILE}.json" "$TARGET" project
    fi
    # report_future_manifest_revisions() for this layer already ran earlier,
    # before any project-layer write — see the call right after
    # PROJECT_TARGET_STATE is set, above. Running it here too would
    # double-count, and would miss entries a legitimate write this run
    # already silently corrected (issue #463).
  fi

  blank
fi

# ── GITLEAKS CHECK ────────────────────────────────────────────────────────────
blank
bold "── Checking dependencies ──"
blank

# Resolve gitleaks through the same helper the commit hook and preflight use
# (#915). The hook is executed in resolve-only mode in a subshell: sourcing it
# would let its own `exit 0` terminate the installer. Running the shared
# implementation keeps RIG_GITLEAKS_PATH_ONLY and RIG_GITLEAKS_FALLBACK_DIRS
# authoritative here too, so the final summary cannot disagree with what a
# commit would actually use.
GITLEAKS_OK=false
if [[ ",${_RIG_TEST_MISSING_COMMANDS:-}," != *",gitleaks,"* ]]; then
  _gitleaks_resolver="$SCRIPT_DIR/templates/project/.husky/pre-commit"
  if [[ -f "$_gitleaks_resolver" ]] && \
     [[ -n "$(RIG_GITLEAKS_RESOLVE_ONLY=1 /bin/sh "$_gitleaks_resolver" 2>/dev/null)" ]]; then
    GITLEAKS_OK=true
  fi
fi

if [[ "$GITLEAKS_OK" == true ]]; then
  success "gitleaks is installed — secret scanning is active"
else
  warn "gitleaks is NOT installed — secret scanning will be skipped on commits"
  # Retro-audit finding, PR #446 follow-up: these two lines were plain
  # echo, not routed through the warn()/blank() AGENT_MODE-gating
  # convention above -- the only leak of its kind still reachable when
  # gitleaks isn't on PATH, breaking agent-plan/agent-upgrade's "exactly
  # one JSON document on stdout" contract in exactly that environment.
  if [[ -z "$AGENT_MODE" ]]; then
    echo "  Install it: brew install gitleaks"
    echo "  Docs: https://github.com/gitleaks/gitleaks"
  fi
fi

# ── IN-PLACE CLEANUP ─────────────────────────────────────────────────────────
# If the installer was run from inside the target project directory (i.e. the user
# cloned The Rig directly into their project folder), offer to remove the Rig's
# own source files — they've been consumed by the installer and don't belong in
# the project.
#
# Files removed are Rig-specific repo files only. Scaffolded project files
# (CLAUDE.md, memory/, processes/, rules/, tasks/, .claude/, .husky/, etc.)
# are never touched.
#
# Never run in agent mode: this is a destructive rm -rf outside the
# file-convergence contract, and agent-plan must be provably read-only.
if [[ "$DO_PROJECT" == true && -n "${TARGET_ABS:-}" && -z "$AGENT_MODE" ]]; then
  SCRIPT_ABS="$(cd "$SCRIPT_DIR" && pwd)"
  if [[ "$SCRIPT_ABS" == "$TARGET_ABS" ]]; then
    # Guard: if install.sh is committed in this repo, we're inside The Rig's own
    # source tree — skip cleanup to avoid deleting project source files.
    if ! git -C "$SCRIPT_ABS" ls-files --error-unmatch install.sh &>/dev/null 2>&1; then
      blank
      warn "The installer was run from inside the target project directory."
      echo "  The following The Rig source files are no longer needed in your project:"
      blank
      echo "    templates/     — scaffolding source (already consumed)"
      echo "    docs/          — The Rig's own architecture docs"
      echo "    CHANGELOG.md   — The Rig's changelog"
      echo "    install.sh     — this installer"
      echo "    LICENSE        — The Rig's MIT license"
      echo "    README.md      — The Rig's README (replace with your project's)"
      blank
      echo "  Your project files (CLAUDE.md, .rig/, .claude/, .husky/, PROJECT_BRIEF.md, etc.)"
      echo "  are NOT affected."
      blank
      # Issue #880 review (F2): three cases, and piped/CI keeps its historical
      # contract:
      #   * interactive (tty and no deciding flags, or the intent menu ran):
      #     ask [Y/n], exactly as before
      #   * tty with explicit flags: keep — deleting the installer's own source
      #     tree is one-way, so flags alone must not infer it
      #   * piped/CI stdin: confirm() historically returned its "y" default, so
      #     remove (the CI contract this test suite asserts)
      _remove_rig_sources=false
      if installer_interactive; then
        confirm "Remove these Rig source files from your project directory?" "y" \
          && _remove_rig_sources=true || true
      elif [[ ! -t 0 ]]; then
        _remove_rig_sources=true
      fi
      if [[ "$_remove_rig_sources" == true ]]; then
        for rig_file in templates docs CHANGELOG.md install.sh LICENSE README.md; do
          if [[ -e "$TARGET_ABS/$rig_file" ]]; then
            rm -rf "${TARGET_ABS:?}/$rig_file"
            success "Removed $rig_file"
          fi
        done
        blank
        warn "README.md was removed. Create a new one for your project:"
        echo "  Your project description, setup instructions, and usage go here."
      else
        if installer_interactive; then
          info "Skipped cleanup. Remove them manually when you're ready:"
        else
          info "Kept The Rig source files (non-interactive default: keep). Remove them manually when you're ready:"
        fi
        echo "    cd $TARGET_ABS"
        echo "    rm -rf templates/ docs/ CHANGELOG.md install.sh LICENSE README.md"
      fi
    fi
  fi
fi

# ── DONE ──────────────────────────────────────────────────────────────────────
UPGRADE_REVIEW_REQUIRED=0
# Issue #855: a write whose backup failed was refused, so the run is not a
# success even under a non-upgrade strategy. This also makes agent mode report
# status="refused" and exit 3 instead of claiming success.
if [[ "$BACKUP_FAILURE_COUNT" -gt 0 ]]; then UPGRADE_REVIEW_REQUIRED=1; fi
if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
  [[ "$UPGRADE_SKIPPED_CUSTOMIZED_COUNT" -gt 0 ]] && UPGRADE_REVIEW_REQUIRED=1
  [[ "$UPGRADE_SKIPPED_CONFLICT_COUNT" -gt 0 ]] && UPGRADE_REVIEW_REQUIRED=1
  [[ "$UPGRADE_SKIPPED_REPLACEMENT_COUNT" -gt 0 ]] && UPGRADE_REVIEW_REQUIRED=1
  # Issue #920: a partial convergence is applied, not skipped, but its
  # conflicting blocks still need a human eye -- that is why agent mode must
  # exit 3 rather than claim a clean success.
  [[ "$UPGRADE_CONVERGED_PARTIAL_COUNT" -gt 0 ]] && UPGRADE_REVIEW_REQUIRED=1
  [[ "$UPGRADE_STALE_UNREPAIRED_COUNT" -gt 0 ]] && UPGRADE_REVIEW_REQUIRED=1
  # issue #463: a manifest entry claiming a future/bogus base_revision is
  # never silently accepted — same fail-closed treatment as the findings
  # above, which is what drives agent-plan/agent-upgrade's "refused" exit 3
  # below for this condition too.
  [[ "$UPGRADE_FUTURE_REVISION_COUNT" -gt 0 ]] && UPGRADE_REVIEW_REQUIRED=1
fi

# ── RUN-LEVEL VERSION STAMP (#871) ────────────────────────────────────────────
# A converged run rewrites nothing, so no per-artifact entry refreshes its
# version. Stamp the installer version that actually completed the run for
# each global layer that ran, so --version reports it instead of the stale
# per-entry maximum. This must happen after the aggregation above: a refused
# agent-mode run (exit 3) may have written only some safe paths, so it must
# not claim the layer is at the running version. A failed backup also refuses
# its write (#855) and must not stamp. A classic upgrade that skipped a
# customized file still converged everything it was allowed to, so it does
# stamp.
_global_stamp_allowed=true
if [[ "$BACKUP_FAILURE_COUNT" -gt 0 ]]; then _global_stamp_allowed=false; fi
if [[ "$UPGRADE_SKIPPED_CONFLICT_COUNT" -gt 0 ]]; then _global_stamp_allowed=false; fi
if [[ -n "$AGENT_MODE" && "$UPGRADE_REVIEW_REQUIRED" -eq 1 ]]; then _global_stamp_allowed=false; fi

# ── PER-LAYER STATE RECORD (#924 A1) ──────────────────────────────────────────
# One authoritative state file per layer, written only after a run that
# succeeded under the same gate as the version stamp above (a refused
# agent-mode run or a refused backup must not claim a successful run). The
# manifest remains the per-file provenance authority; this record carries only
# layer-level facts. agent-plan and --preflight write nothing: agent-plan sets
# AGENT_DRY_RUN, and --preflight exits long before this point. A run that
# changes no layer fact preserves the existing last_successful_run, so a
# converged upgrade leaves the record byte-identical (idempotence).
#
# No backup transaction is opened here. The state file is derived metadata
# (install-targets.json and the manifest are untouched), and guard's
# transaction machinery would repoint BACKUP_DIR away from the project layer
# just before the upgrade report and summary read it. installer/rig-state.py
# itself refuses a symlinked or non-regular state file and writes atomically
# at mode 0600; a symlinked layer directory (dotfile-managed ~/.claude, an
# exported $CODEX_HOME) is resolved and allowed.
write_layer_state() {
  local path="$1" layer="$2" providers="$3" tracking="$4"
  local -a state_args
  state_args=(write --path "$path" --layer "$layer" --providers "$providers" \
    --installer-version "$INSTALLER_VERSION")
  [[ -n "$tracking" ]] && state_args+=(--tracking "$tracking")
  if [[ "$layer" == project ]]; then
    # The global templates render neither token, so a global record must not
    # carry placeholders that describe no file it installed.
    [[ -n "${BASE_BRANCH:-}" ]] && state_args+=(--placeholder "BASE_BRANCH=$BASE_BRANCH")
    [[ -n "${UPSTREAM_REPO:-}" ]] && state_args+=(--placeholder "UPSTREAM_REPO=$UPSTREAM_REPO")
    [[ -n "${PROJECT_NAME:-}" ]] && state_args+=(--placeholder "PROJECT_NAME=$PROJECT_NAME")
    state_args+=(--placeholder "RIG_DIR=$(dirname "$path")")
  fi
  python3 "$SCRIPT_DIR/installer/rig-state.py" "${state_args[@]}"
}

# Every state write happens before any manifest stamp below, so a refused
# state write cannot leave a sidecar claiming this run succeeded. When both
# layers run, the project record is written after the global state record
# succeeds: a global-step failure must leave no project record behind.
write_project_state() {
  local providers="$PROJECT_AGENT" state_path _baseline_file
  [[ "$providers" == both ]] && providers="claude,codex"
  [[ "$providers" == all ]] && providers="claude,codex,opencode"
  _baseline_file="$TARGET/.rig/memory/install-baseline.json"
  if [[ "$RIG_TRACKING" == external || "$RIG_TRACKING" == stealth ]]; then
    _baseline_file="$EXTERNAL_RIG_DIR/memory/install-baseline.json"
  fi
  baseline_capture_finish "$_baseline_file" || return 1
  state_path="$(dirname "$PROJECT_TARGET_STATE")/.rig-state.json"
  write_layer_state "$state_path" project "$providers" "${RIG_TRACKING:-}" \
    || { error "Could not record the project state at $state_path."; return 1; }
}

if [[ "$_global_stamp_allowed" == true && "$DO_GLOBAL" == true &&
      "$GLOBAL_AGENT" != none && "$AGENT_DRY_RUN" != true ]]; then
  # Project work ran after the global layer. Reacquire briefly for this final
  # shared write; never hold the global lock across the project layer.
  acquire_global_writer_lock || exit 2
  if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
    recover_global_transactions || exit 2
  fi
  if [[ "$(global_manifest_digest "${GLOBAL_MANIFEST_FILE}.json")" != "$_GLOBAL_CLAUDE_META_AFTER_LAYER" ||
        "$(global_manifest_digest "${CODEX_GLOBAL_MANIFEST_FILE}.json")" != "$_GLOBAL_CODEX_META_AFTER_LAYER" ]]; then
    error "A global manifest changed while this run worked on the project layer; refusing to stamp an intervening writer's result. Rerun the upgrade."
    exit 2
  fi
  # This late stamp is a separate global transaction after project work.
  # Coordinate it under HOME while the global writer lock is held; a crash
  # here must never leave a HOME base registered under the project decision.
  UPGRADE_LAYER=global
  UPGRADE_LAYER_STARTED=false
  if has_agent "$GLOBAL_AGENT" claude; then
    baseline_capture_finish "$HOME/.rig/install-baselines/global-claude.json" || exit 1
    write_layer_state "$CLAUDE_CONFIG_ROOT/.rig-state.json" global claude "" \
      || { error "Could not record the Claude global state at $CLAUDE_CONFIG_ROOT/.rig-state.json."; exit 1; }
  fi
  if has_agent "$GLOBAL_AGENT" codex; then
    baseline_capture_finish "$HOME/.rig/install-baselines/global-codex.json" || exit 1
    write_layer_state "$CODEX_GLOBAL_ROOT/.rig-state.json" global codex "" \
      || { error "Could not record the Codex global state at $CODEX_GLOBAL_ROOT/.rig-state.json."; exit 1; }
  fi
  if [[ "$DO_PROJECT" == true && "$PROJECT_AGENT" != none ]]; then
    write_project_state || exit 1
  fi
  # Both layer records are durable; only now may the sidecars claim success.
  if has_agent "$GLOBAL_AGENT" claude; then
    stamp_manifest_last_run "$GLOBAL_MANIFEST_FILE"
  fi
  if has_agent "$GLOBAL_AGENT" codex; then
    stamp_manifest_last_run "$CODEX_GLOBAL_MANIFEST_FILE"
  fi
  finalize_upgrade_layer || exit 2
  release_global_writer_lock
elif [[ "$_global_stamp_allowed" == true && "$AGENT_DRY_RUN" != true &&
        "$DO_PROJECT" == true && "$PROJECT_AGENT" != none ]]; then
  write_project_state || exit 1
fi

warn_upgrade_without_baseline

# ── GLOBAL UPGRADE REPORT (issue #721) ────────────────────────────────────────
# Written here, not at the end of the global layer, so the recorded manifest
# digests and backup references describe the finished run: the deferred stamp
# above rewrites both global manifest sidecars after the layer itself ends, and
# a report whose "after" digest no longer matches the live manifest could never
# authorize a rollback. This is still under the global writer lock (reacquired
# only for this write), and it runs for a refused run too: a refused run may
# have written safe global paths before refusing, exactly like the project
# report (issue #562).
if [[ "$DO_GLOBAL" == true && "$GLOBAL_AGENT" != none && "$AGENT_DRY_RUN" != true ]] &&
   [[ "$UPGRADE_GLOBAL_HAD_PRIOR_MANIFEST" == true ]] &&
   [[ -n "$UPGRADE_GLOBAL_REPORT_JOURNAL" && -s "$UPGRADE_GLOBAL_REPORT_JOURNAL" ]]; then
  # A report that cannot be written must never fail an upgrade that already
  # succeeded on disk, so a lock this late run cannot take (another writer is
  # active) is a warning, not an exit.
  if acquire_global_writer_lock; then
    if [[ "$UPGRADE_REVIEW_REQUIRED" -eq 1 ]]; then
      write_global_upgrade_report "refused"
    else
      write_global_upgrade_report "success"
    fi
    release_global_writer_lock
  else
    warn "Could not write the global upgrade report: another global writer holds the lock."
  fi
fi

if [[ -n "$AGENT_MODE" ]]; then
  # ── Agent-driven contract result (issue #444, lane 444-A) ──────────────────
  # agent-plan/agent-upgrade emit exactly one JSON document on stdout instead
  # of the human-oriented summary below (info/success/warn/bold/ask are
  # no-ops in AGENT_MODE; this is the only stdout content they produce).
  #
  # Exit code 3 is new and dedicated to this contract. It is deliberately
  # distinct from the two exit codes already in use elsewhere in this script:
  # 1 is the general fatal-error code, and 2 is reserved for malformed or
  # missing project/global target metadata (see the --strategy/--global-agent/
  # --project-agent parsing earlier in this file). Neither of those means
  # "the run completed but left something for a human to review" — reusing
  # either would make that state indistinguishable from a crash or a bad
  # flag. status="refused" + exit 3 together mean: nothing was silently
  # overwritten or silently accepted as converged; a customized or
  # conflicting file needs manual review before this project is fully
  # upgraded. A run with zero customized/conflicting files exits 0 with
  # status="success", whether or not anything was actually updated.
  _agent_status="success"
  [[ "$UPGRADE_REVIEW_REQUIRED" -eq 1 ]] && _agent_status="refused"
  # A refused run can still have mutated safe paths before refusing, so the
  # report is written for both outcomes (issue #562). agent-plan never reaches
  # here with AGENT_DRY_RUN true because write_upgrade_report() no-ops on it.
  write_upgrade_report "$_agent_status"
  # Resolve expected_sha256 descriptors now that every write and post-copy
  # substitution (including moved-project settings rewrite, SubagentStart
  # injection, [REPO_ROOT]/[BASE_BRANCH]/[Project Name] rendering, rename
  # carry-forward, and stealth hook install) has finished (#1107).
  finalize_expected_hashes
  # Writers intentionally outside the plan row vocabulary (#1107), and why
  # apply must not verify them:
  #   * .rig/VERSION (and external $RIG_DIR/VERSION): stamped directly with the
  #     installer version; it has no template/manifest classification row, so a
  #     plan row would have no matching post-apply "none" row and apply's
  #     update check would diverge. The upgrade report/rollback metadata owns
  #     its pre/post state instead.
  #   * .codex/config.toml CLAUDE.md-fallback merge: an additive edit to a
  #     shared user config via merge-codex-config.py, not a Rig-owned file
  #     with a path baseline; the plan vocabulary cannot express a partial
  #     shared-file merge without claiming the whole file.
  #   * Global --notifications helper (bin/rig-notify) and global
  #     settings.json hook wiring: written only in the global layer, while
  #     `rig apply` is project-only; the project plan does not claim them.
  #   * .rig-new sidecars (global brain split, contextual-tips catalog):
  #     advisory copies written beside a preserved file, not the live target
  #     path; the main path is reported as a skip and apply must not delete or
  #     verify sidecars.
  # The artifact log is passed via a temp file, not a pipe: python3 - <<'PYEOF'
  # already claims stdin to read its own script source, so piping data into
  # the same stdin would silently discard it (the heredoc redirect wins over
  # the pipe for that fd). A file argv sidesteps the conflict entirely.
  _agent_records_file="$(mktemp)"
  printf '%s\n' "${UPGRADE_ARTIFACT_RECORDS[@]:-}" > "$_agent_records_file"
  _agent_reports_file="$(mktemp)"
  printf '%s\n' "${UPGRADE_CONFLICT_REPORTS[@]:-}" > "$_agent_reports_file"
  # A combined run can write both a project report and a global report. The
  # project report stays the default pointer (the frozen contract); a
  # global-only run, or any run where the project layer wrote no report (for
  # example only the global layer mutated, or a fresh project with no prior
  # manifest), points at the global report instead, so report_path/rollback_id
  # are never silently absent while a report exists (#1192).
  _agent_report_path="$UPGRADE_REPORT_PATH"
  _agent_rollback_id="$UPGRADE_ROLLBACK_ID"
  if [[ -z "$_agent_report_path" && -n "$UPGRADE_GLOBAL_REPORT_PATH" ]]; then
    _agent_report_path="$UPGRADE_GLOBAL_REPORT_PATH"
    _agent_rollback_id="$UPGRADE_GLOBAL_ROLLBACK_ID"
  fi
  _agent_json="$(python3 - \
    "$AGENT_MODE" "$_agent_status" "$_agent_records_file" \
    "$UPGRADE_UPDATED_COUNT" "$UPGRADE_MERGED_COUNT" "$UPGRADE_REMOVED_COUNT" \
    "$UPGRADE_SKIPPED_CUSTOMIZED_COUNT" "$UPGRADE_SKIPPED_CONFLICT_COUNT" \
    "$UPGRADE_SKIPPED_UNTRACKED_COUNT" "$UPGRADE_STALE_COUNT" "$UPGRADE_CONVERGED_COUNT" \
    "$_agent_report_path" "$_agent_rollback_id" \
    "$_FLAG_BASE_BRANCH" "${_CONFIGURED_BASE:-}" "${BASE_BRANCH:-}" \
    "$UPGRADE_CONVERGED_PARTIAL_COUNT" "$_agent_reports_file" \
    "$UPGRADE_CONFLICT_DIR" <<'PYEOF'
import json, sys

mode, status, records_path = sys.argv[1], sys.argv[2], sys.argv[3]
(updated, merged, removed, skipped_customized, skipped_conflict,
 skipped_untracked, stale, converged) = (int(x) for x in sys.argv[4:12])
report_path, rollback_id = sys.argv[12], sys.argv[13]
override_base, configured_base, rendered_base = sys.argv[14:17]
converged_partial = int(sys.argv[17])
reports_path = sys.argv[18]
conflict_dir = sys.argv[19]

# result-code (as passed to record_upgrade_result in install.sh) -> fields.
CLASSIFICATION = {
    "updated": "unmodified-since-install",
    "merged": "settings-mergeable",
    # issue #444 lane 444-C: resolved by the structure-aware/three-way
    # convergence engine (installer/merge-*.py), not the existing
    # additive-dedup smart-merge for settings.json (that is "merged" above).
    # NOTE: this heredoc is nested inside a $(...) command substitution --
    # bash 3.2 (macOS default) mis-tracks quote balance if a heredoc body
    # here contains a literal apostrophe, so avoid them in this block.
    "converged": "converged",
    # Issue #920: non-conflicting upstream hunks applied, but at least one
    # hunk collided and was resolved per --conflicts. Applied, so it is not a
    # skip, yet the caller must review it.
    "converged-partial": "converged-partial",
    "removed": "obsolete",
    "carried-forward": "carried-forward",
    "migrated": "moved-project-reference",
    "up-to-date": "up-to-date",
    "preserved-user": "user-owned-preserved",
    "skipped-untracked": "user-owned-untracked",
    "skipped-customized": "customized",
    "skipped-conflict": "conflict",
    # Issue #920 review R1: a renamed artifact whose successor is not owned by
    # Rig. Never reuse "conflict" here -- that reason names a type/symlink
    # problem, which is not what a missing replacement is.
    "skipped-replacement": "replacement-missing",
    "skipped-backup-failed": "backup-failed",
}
ACTION = {
    "updated": "update",
    "merged": "merge",
    "converged": "merge",
    "converged-partial": "merge",
    "removed": "remove",
    "carried-forward": "skip",
    "migrated": "rewrite",
    "up-to-date": "none",
    "preserved-user": "skip",
    "skipped-untracked": "skip",
    "skipped-customized": "skip",
    "skipped-conflict": "skip",
    "skipped-replacement": "skip",
    "skipped-backup-failed": "skip",
}
REASON = {
    "updated": "template file updated to the incoming Rig version",
    "merged": "settings.json merged (smart-merge) with the incoming Rig version",
    "converged": (
        "local customization preserved while incorporating conflict-free "
        "incoming Rig changes via structure-aware or three-way merge"
    ),
    "converged-partial": (
        "partial merge applied: every non-conflicting incoming Rig change "
        "landed, and each conflicting block was resolved per --conflicts"
    ),
    "removed": "obsolete Rig-owned artifact retired",
    "carried-forward": (
        "old renamed artifact preserved; its customization was merged into "
        "the new path"
    ),
    "migrated": "path references rewritten for a moved project root",
    "up-to-date": "already matches the incoming Rig version; no action needed",
    "preserved-user": "user-owned file intentionally preserved untouched",
    "skipped-untracked": "user-owned file with no prior manifest baseline; preserved untouched",
    "skipped-customized": "local content differs from the recorded Rig baseline (customized)",
    "skipped-conflict": "destination path has an unsupported type/symlink/location conflict",
    "skipped-replacement": (
        "renamed artifact preserved because its replacement is not installed "
        "as Rig content"
    ),
    "skipped-backup-failed": "a required backup could not be written, so the file was left unchanged",
}
REPAIR_GUIDANCE = {
    "converged-partial": (
        "Review each conflicting block that kept your side (or the markers, "
        "for --conflicts=markers). The per-file conflict report under "
        "$RIG_DIR/upgrade-conflicts/ names the line ranges and snippets; "
        "every non-conflicting upstream change was already applied."
    ),
    "skipped-customized": (
        "Resolve manually and re-run, or restore the file from .rig-backup/ "
        "and accept the incoming template on the next upgrade."
    ),
    "skipped-conflict": (
        "Remove or repair the conflicting path explicitly (wrong type, "
        "symlink, or out-of-root location), then re-run the upgrade."
    ),
    "skipped-replacement": (
        "Install the replacement at the new path as Rig content (repair any "
        "conflicting destination first), then delete the old file."
    ),
    "skipped-backup-failed": (
        "Make the backup location writable (or free space) and re-run the "
        "upgrade. The file itself was not modified and needs no repair."
    ),
}

artifacts = []
conflicts = []
with open(records_path) as fh:
    records_text = fh.read()
for line in records_text.split("\n"):
    if not line:
        continue
    path, sep, rest = line.partition("\x1e")
    if not sep:
        continue
    result, sep2, rest2 = rest.partition("\x1e")
    if sep2:
        detail_raw, _, expected_sha = rest2.partition("\x1e")
    else:
        detail_raw, expected_sha = "", ""
    entry = {
        "path": path,
        "classification": CLASSIFICATION.get(result, result),
        "action": ACTION.get(result, "unknown"),
        "reason": REASON.get(result, result),
    }
    if expected_sha:
        entry["expected_sha256"] = expected_sha
    artifacts.append(entry)
    if result in REPAIR_GUIDANCE:
        # issue #444 lane 444-C: when the convergence engine attempted a
        # merge and hit a real conflict, detail_raw is a JSON-encoded array
        # of the specific keys/lines that conflicted (see
        # attempt_convergence_merge() in install.sh and installer/merge-*.py).
        # Empty for every path that never reached the convergence engine
        # (e.g. no python3, unsupported destination conflict).
        try:
            details = json.loads(detail_raw) if detail_raw else []
            if not isinstance(details, list):
                details = []
        except ValueError:
            details = []
        conflicts.append({
            "path": path,
            "reason": entry["reason"],
            "repair_guidance": REPAIR_GUIDANCE[result],
            "details": details,
        })

warnings = []
if override_base and configured_base and configured_base != rendered_base:
    warnings.append({
        "code": "base_branch_config_split",
        "configured_base_branch": configured_base,
        "rendered_base_branch": rendered_base,
        "message": (
            "CLAUDE.md still names a different base branch; update its "
            "base-branch value or rerun without --base-branch."
        ),
    })

doc = {
    "schema_version": 1,
    "mode": mode,
    "status": status,
    "summary": {
        "updated": updated,
        "merged": merged,
        "converged": converged,
        # Issue #920: partial convergence is applied but review-required, so
        # it is counted separately from a clean convergence and from a skip.
        "converged_partial": converged_partial,
        "removed_obsolete": removed,
        "skipped_customized": skipped_customized,
        "skipped_conflict": skipped_conflict,
        "skipped_untracked": skipped_untracked,
        "stale": stale,
        # Not passed as argv: derived from the records so the shell needs no
        # extra counter argument and the value can never drift from the
        # artifact list it summarizes.
        "skipped_backup_failed": sum(
            1 for entry in artifacts if entry["classification"] == "backup-failed"
        ),
        "skipped_replacement": sum(
            1 for entry in artifacts if entry["classification"] == "replacement-missing"
        ),
        # Issue #920: derived, like skipped_backup_failed, so the count cannot
        # drift from the artifact rows it summarizes.
        "carried_forward": sum(
            1 for entry in artifacts if entry["classification"] == "carried-forward"
        ),
    },
    "artifacts": artifacts,
    "conflicts": conflicts,
    "warnings": warnings,
}
# Present only when a durable report was actually written, so a consumer can
# tell "no rollback candidate" from "rollback available" without guessing.
if report_path:
    doc["report_path"] = report_path
if report_path and rollback_id:
    doc["rollback_id"] = rollback_id
# Issue #920: per-artifact conflict reports, when any were written. The list
# mirrors the summary line ("Conflict reports: <dir>") so a machine consumer
# never has to guess the path.
conflict_reports = []
try:
    with open(reports_path) as fh:
        for line in fh.read().split("\n"):
            if not line or "|" not in line:
                continue
            rel, _, path = line.partition("|")
            conflict_reports.append({"path": rel, "report_path": path})
except OSError:
    pass
if conflict_reports:
    doc["conflict_reports"] = conflict_reports
if conflict_dir:
    doc["conflict_report_dir"] = conflict_dir
if converged_partial:
    doc["partial_convergence"] = True
print(json.dumps(doc, separators=(",", ":")))
PYEOF
)"
  rm -f "$_agent_records_file"
  rm -f "$_agent_reports_file"
  printf '%s\n' "$_agent_json"
  if [[ "$_agent_status" == "refused" ]]; then
    exit 3
  fi
  exit 0
fi

blank
if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
  write_upgrade_report "success"
  bold "── Upgrade summary ──"
  echo "Updated: $UPGRADE_UPDATED_COUNT"
  echo "Merged: $UPGRADE_MERGED_COUNT"
  echo "Converged: $UPGRADE_CONVERGED_COUNT"
  echo "Converged with conflicts (review required): $UPGRADE_CONVERGED_PARTIAL_COUNT"
  echo "Removed obsolete: $UPGRADE_REMOVED_COUNT"
  echo "Carried forward from renamed paths: $UPGRADE_CARRIED_FORWARD_COUNT"
  echo "Skipped customized: $UPGRADE_SKIPPED_CUSTOMIZED_COUNT"
  echo "Skipped conflicts: $UPGRADE_SKIPPED_CONFLICT_COUNT"
  if [[ "$UPGRADE_BACKUP_FAILED_COUNT" -gt 0 ]]; then
    echo "Refused (backup failed): $UPGRADE_BACKUP_FAILED_COUNT"
  fi
  echo "Skipped untracked user-owned: $UPGRADE_SKIPPED_UNTRACKED_COUNT"
  echo "Stale/missing tracked artifacts: $UPGRADE_STALE_COUNT"
  if [[ "$UPGRADE_AUDITED_GLOBAL_CODEX" == true ]]; then
    if [[ "$UPGRADE_AUDITED_GLOBAL_CLAUDE" == true ]]; then
      echo "  claude global: $UPGRADE_STALE_CLAUDE_COUNT"
    fi
    echo "  codex global: $UPGRADE_STALE_CODEX_COUNT"
  fi
  echo "Future/bogus manifest base_revision: $UPGRADE_FUTURE_REVISION_COUNT"
  if [[ "$UPGRADE_STALE_COUNT" -gt 0 ]]; then
    echo "Stale artifacts requiring explicit repair or migration:"
    for _stale_file in "${UPGRADE_STALE_FILES[@]}"; do
      echo "  - $_stale_file"
    done
  fi
  if [[ "$UPGRADE_PRESERVED_STALE_COUNT" -gt 0 ]]; then
    echo "Preserved layer for unselected provider (not repaired): $UPGRADE_PRESERVED_STALE_COUNT stale manifest entries"
    for _preserved_file in "${UPGRADE_PRESERVED_STALE_FILES[@]}"; do
      echo "  - $_preserved_file"
    done
  fi
  if [[ "$UPGRADE_CONVERGED_PARTIAL_COUNT" -gt 0 ]]; then
    UPGRADE_REVIEW_REQUIRED=1
    echo "Converged with conflicts (applied; each conflicting block needs review):"
    for _partial_file in "${UPGRADE_CONVERGED_PARTIAL_FILES[@]}"; do
      _partial_report=""
      for _entry in ${UPGRADE_CONFLICT_ENTRIES[@]+"${UPGRADE_CONFLICT_ENTRIES[@]}"}; do
        [[ "${_entry%%|*}" == "$_partial_file" ]] || continue
        _partial_report="${_entry##*|}"
        break
      done
      if [[ -n "$_partial_report" ]]; then
        echo "  - $_partial_file — conflict report: $_partial_report"
      else
        echo "  - $_partial_file"
      fi
    done
  fi
  if [[ -n "$UPGRADE_CONFLICT_DIR" ]]; then
    echo "Conflict reports for this run: $UPGRADE_CONFLICT_DIR"
  fi
  _SKIP_DEGRADED=""
  _PROJECT_PARITY_DIVERGENCE=false
  if [[ "$UPGRADE_SKIPPED_CUSTOMIZED_COUNT" -gt 0 ]]; then
    UPGRADE_REVIEW_REQUIRED=1
    _skip_enforcement=0
    _skip_parity=0
    echo "Customized files requiring manual review:"
    for _skipped_file in "${UPGRADE_SKIPPED_CUSTOMIZED_FILES[@]}"; do
      _skip_impact="$(skipped_customized_impact "$_skipped_file")"
      case "${_skip_impact%%|*}" in
        enforcement) _skip_enforcement=$((_skip_enforcement + 1)) ;;
        parity) _skip_parity=$((_skip_parity + 1)) ;;
      esac
      echo "  - $_skipped_file — ${_skip_impact#*|}"
    done
    [[ "$_skip_enforcement" -gt 0 ]] && \
      _SKIP_DEGRADED="protected-path/commit enforcement (${_skip_enforcement} customized hook file(s) not updated)"
    if [[ "$_skip_parity" -gt 0 ]]; then
      [[ -n "$_SKIP_DEGRADED" ]] && _SKIP_DEGRADED+=", "
      _SKIP_DEGRADED+="Claude/Codex workflow parity (${_skip_parity} customized command(s))"
    fi
  fi
  # Issue #920: a converged or partially converged Claude command still runs
  # the user's code while the Codex skill is generated from current Rig source,
  # so provider divergence is real for it too. A *partially* converged
  # enforcement hook is reported separately: its conflicting block kept the
  # user's older logic, so enforcement there is genuinely stale. A cleanly
  # converged hook is not called degraded -- it was updated, and its remaining
  # edits are intentional.
  if [[ "${#UPGRADE_CONVERGED_FILES[@]}" -gt 0 || "$UPGRADE_CONVERGED_PARTIAL_COUNT" -gt 0 ]]; then
    _converged_parity=0
    _converged_enforcement=0
    _CONVERGED_PARITY_FILES=()
    for _converged_file in \
        ${UPGRADE_CONVERGED_FILES[@]+"${UPGRADE_CONVERGED_FILES[@]}"} \
        ${UPGRADE_CONVERGED_PARTIAL_FILES[@]+"${UPGRADE_CONVERGED_PARTIAL_FILES[@]}"}; do
      _parity_text="$(merged_command_parity_impact "$_converged_file")"
      if [[ -n "$_parity_text" ]]; then
        _converged_parity=$((_converged_parity + 1))
        _PROJECT_PARITY_DIVERGENCE=true
        _CONVERGED_PARITY_FILES[${#_CONVERGED_PARITY_FILES[@]}]="$_converged_file|$_parity_text"
      fi
    done
    for _converged_file in ${UPGRADE_CONVERGED_PARTIAL_FILES[@]+"${UPGRADE_CONVERGED_PARTIAL_FILES[@]}"}; do
      _converged_impact="$(skipped_customized_impact "$_converged_file")"
      case "${_converged_impact%%|*}" in
        enforcement) _converged_enforcement=$((_converged_enforcement + 1)) ;;
      esac
    done
    if [[ "${#_CONVERGED_PARITY_FILES[@]}" -gt 0 ]]; then
      echo "Merged commands that diverge from their generated Codex skill:"
      for _parity_entry in "${_CONVERGED_PARITY_FILES[@]}"; do
        echo "  - ${_parity_entry%%|*} — ${_parity_entry#*|}"
      done
    fi
    if [[ "$_converged_parity" -gt 0 ]]; then
      [[ -n "$_SKIP_DEGRADED" ]] && _SKIP_DEGRADED+=", "
      _SKIP_DEGRADED+="Claude/Codex workflow parity (${_converged_parity} merged command(s))"
    fi
    if [[ "$_converged_enforcement" -gt 0 ]]; then
      [[ -n "$_SKIP_DEGRADED" ]] && _SKIP_DEGRADED+=", "
      _SKIP_DEGRADED+="protected-path/commit enforcement (${_converged_enforcement} partially converged hook file(s); conflicting blocks kept yours)"
    fi
  fi
  if [[ "$UPGRADE_SKIPPED_CONFLICT_COUNT" -gt 0 ]]; then
    UPGRADE_REVIEW_REQUIRED=1
    echo "Conflicting legacy artifacts requiring explicit repair:"
    for _conflict_file in "${UPGRADE_SKIPPED_CONFLICT_FILES[@]}"; do
      echo "  - $_conflict_file"
    done
  fi
  if [[ "$UPGRADE_SKIPPED_REPLACEMENT_COUNT" -gt 0 ]]; then
    UPGRADE_REVIEW_REQUIRED=1
    echo "Renamed artifacts preserved because their replacement is not installed by Rig:"
    for _replacement_file in "${UPGRADE_SKIPPED_REPLACEMENT_FILES[@]}"; do
      echo "  - $_replacement_file — install the replacement, then delete the old file"
    done
  fi
  if [[ "$UPGRADE_BACKUP_FAILED_COUNT" -gt 0 ]]; then
    UPGRADE_REVIEW_REQUIRED=1
    echo "Writes refused because a required backup could not be written (files left unchanged):"
    for _backup_failed_file in ${UPGRADE_BACKUP_FAILED_FILES[@]+"${UPGRADE_BACKUP_FAILED_FILES[@]}"}; do
      echo "  - $_backup_failed_file"
    done
    echo "  Make the backup location writable (or free space) and rerun; these files need no repair."
  fi
  if [[ "$UPGRADE_FUTURE_REVISION_COUNT" -gt 0 ]]; then
    UPGRADE_REVIEW_REQUIRED=1
    echo "Manifest entries claiming a future/bogus base_revision (issue #463 — requires review):"
    for _future_file in "${UPGRADE_FUTURE_REVISION_FILES[@]}"; do
      echo "  - $_future_file"
    done
  fi
  if [[ "$_PROJECT_PARITY_DIVERGENCE" == true ]]; then
    # The Claude and Codex providers now run different logic; that is a review
    # surface even though every file converged.
    UPGRADE_REVIEW_REQUIRED=1
  fi
  # Issue #1090: never let an installed provider layer present in the project
  # disappear from the summary just because the recorded selection omitted it.
  if [[ "${_PROJECT_PRESENT_UNSELECTED_OPENCODE:-false}" == true ]]; then
    echo "OpenCode project layer is installed but not selected (generated commands and skills will not be refreshed this run; a later flagless upgrade re-selects it):"
    echo "  - .opencode/commands, .opencode/skills — rerun with --project-agent $(add_agent_to_selection "$PROJECT_AGENT" opencode) to refresh them"
    [[ -n "$_SKIP_DEGRADED" ]] && _SKIP_DEGRADED+=", "
    _SKIP_DEGRADED+="OpenCode project layer installed but not selected (generated commands and skills not refreshed this run; a later flagless upgrade re-selects it)"
  fi
  if [[ "${_PROJECT_RECOVERED_OPENCODE:-false}" == true ]]; then
    echo "Recovered installed provider layer: opencode was present in the project but missing from the recorded selection; it is selected again for this upgrade."
  fi
  # Where the evidence lives, and how to undo this run (issue #562/#563).
  [[ -n "$BACKUP_DIR" ]] && echo "Backups: $BACKUP_DIR"
  [[ -n "${PREFLIGHT_SNAPSHOT_DIR:-}" ]] && echo "Preflight snapshot: $PREFLIGHT_SNAPSHOT_DIR"
  if [[ -n "$UPGRADE_REPORT_PATH" ]]; then
    echo "Upgrade report: $UPGRADE_REPORT_PATH"
    echo "Roll back this upgrade: bin/rig upgrade rollback --id $UPGRADE_ROLLBACK_ID --dry-run"
  fi
  python3 -c 'import json,sys
d=json.load(sys.stdin)
missing=[x["id"] for x in d["dependencies"] if x["status"] != "ok" and x["classification"] != "optional"]
print("Selected agents: global=%s project=%s" % (sys.argv[1], sys.argv[2]))
print("Missing prerequisites: " + (", ".join(missing) or "none"))
degraded=list(d["degraded_features"]) + ([sys.argv[3]] if sys.argv[3] else [])
print("Degraded/skipped capabilities: " + (", ".join(degraded) or "none"))
print("Exact next steps: " + ("; ".join(d["next_steps"]) or "none"))' "$(layer_target_label "$DO_GLOBAL" "$GLOBAL_AGENT")" "$(layer_target_label "$DO_PROJECT" "$PROJECT_AGENT")" "${_SKIP_DEGRADED:-}" <<< "$_preflight_json"
  if [[ "$DO_GLOBAL" == true ]]; then
    _global_smoke_count="$(python3 -c 'import json,sys
try:
    print(len(json.loads(sys.argv[1]).get("results") or []))
except Exception:
    print(0)' "${_global_smoke:-}" 2>/dev/null || echo 0)"
    if [[ "$_global_smoke_count" -eq 0 ]]; then
      echo "Global smoke tests: no capability checks apply to this selection."
    else
      echo "Global smoke tests (expected signal: passed): ${_global_smoke:-none}"
    fi
  fi
  [[ "$DO_PROJECT" == true ]] && echo "Project smoke tests (expected signal: passed): ${_project_smoke:-none}"
  blank
fi

# Safety net for a transaction opened by a future late metadata writer. The
# project layer normally commits before the report so backup paths are stable.
# Keeping this final call prevents a newly added writer from leaving a live
# coordinator behind after a successful run.
finalize_upgrade_layer

# Commit the explicit user-level selection only after a successful install.
if [[ "$DO_PROJECT" == true && -n "$_FLAG_PROJECTS_ROOT" && "$AGENT_DRY_RUN" != true && "$PREFLIGHT_ONLY" != true ]]; then
  python3 "$SCRIPT_DIR/installer/set-projects-root.py" write "$_FLAG_PROJECTS_ROOT" >/dev/null
fi

bold "── Done ──"
blank
if [[ "$BACKUP_FAILURE_COUNT" -gt 0 ]]; then
  echo "Writes refused because their backup could not be written:"
  for _backup_failed_path in ${BACKUP_FAILED_PATHS[@]+"${BACKUP_FAILED_PATHS[@]}"}; do
    echo "  - $_backup_failed_path"
  done
  blank
fi
if [[ "$COLLISION_STRATEGY" != upgrade ]]; then
  echo "Target matrix: global=$(layer_target_label "$DO_GLOBAL" "$GLOBAL_AGENT") project=$(layer_target_label "$DO_PROJECT" "$PROJECT_AGENT")"
  echo "Missing required prerequisites: none"
  if [[ "$GITLEAKS_OK" == true ]]; then echo "Degraded features: none"; else echo "Degraded features: secret-scanning (gitleaks missing)"; fi
fi
[[ "$DO_GLOBAL" == true && "$GLOBAL_AGENT" == none ]] && echo "Preserved deselected global agent files (no cleanup performed)."
[[ "$DO_PROJECT" == true && "$PROJECT_AGENT" == none ]] && echo "Preserved deselected project agent files (no cleanup performed)."
[[ -n "${PREVIOUS_GLOBAL_AGENT:-}" && "$PREVIOUS_GLOBAL_AGENT" != "$GLOBAL_AGENT" ]] && echo "Preserved prior global target files: $PREVIOUS_GLOBAL_AGENT."
[[ -n "${PREVIOUS_PROJECT_AGENT:-}" && "$PREVIOUS_PROJECT_AGENT" != "$PROJECT_AGENT" ]] && echo "Preserved prior project target files: $PREVIOUS_PROJECT_AGENT."
if [[ "$COLLISION_STRATEGY" != upgrade ]]; then
  _smoke_total=0
  for _smoke_doc in "${_global_smoke:-}" "${_project_smoke:-}"; do
    [[ -n "$_smoke_doc" ]] || continue
    _smoke_count="$(python3 -c 'import json,sys
try:
    print(len(json.loads(sys.argv[1]).get("results") or []))
except Exception:
    print(0)' "$_smoke_doc" 2>/dev/null || echo 0)"
    _smoke_total=$((_smoke_total + _smoke_count))
  done
  if [[ "$_smoke_total" -gt 0 ]]; then
    echo "Postflight smoke results: manifest-derived checks passed."
  else
    echo "Postflight smoke results: no capability checks apply to this selection."
  fi
fi
if [[ "$BACKUP_FAILURE_COUNT" -gt 0 ]]; then
  # The fatal refusal is emitted after this block, so claiming a complete
  # install or upgrade here would contradict the exit status (#855).
  echo "The Rig run finished with refused writes; the files listed above were left unchanged."
  echo "Fix the backup location and rerun. Later steps assume the full install:"
elif [[ "$COLLISION_STRATEGY" == upgrade && "${UPGRADE_REVIEW_REQUIRED:-0}" -eq 1 ]]; then
  echo "The Rig upgrade finished but is not fully converged: the files listed above need review."
  echo "Your selected strategy was kept."
  # A global-only run has no project target, and guarded convergence covers
  # project files only. A provider divergence from a converged project command
  # warrants the route even when nothing was skipped (#920).
  if [[ "$DO_PROJECT" == true && -n "${TARGET:-}" &&
        ( "$UPGRADE_SKIPPED_CUSTOMIZED_COUNT" -gt "$UPGRADE_GLOBAL_SKIPPED_CUSTOMIZED_COUNT" ||
          "$UPGRADE_CONVERGED_PARTIAL_COUNT" -gt 0 ||
          "${_PROJECT_PARITY_DIVERGENCE:-false}" == true ) ]]; then
    _route_tracking="$RIG_TRACKING"
    [[ "$_route_tracking" == exclude ]] && _route_tracking=local
    # Print a self-contained command that can be copied from any directory.
    # Every path is shell-quoted; raw interpolation inside double quotes would
    # execute command substitutions embedded in a legitimate path name.
    _route_target="$(cd "$TARGET" && pwd -L)"
    _route_target="$(printf '%q' "$_route_target")"
    _route_base_branch="$(printf '%q' "$BASE_BRANCH")"
    _route_project_agent="$(printf '%q' "$PROJECT_AGENT")"
    _route_flags=" --base-branch $_route_base_branch --project-agent $_route_project_agent"
    [[ -n "$_route_tracking" ]] && _route_flags+=" --tracking $_route_tracking"
    if [[ ( "$RIG_TRACKING" == external || "$RIG_TRACKING" == stealth ) && -n "${EXTERNAL_RIG_DIR:-}" ]]; then
      _route_rig_dir="$(printf '%q' "$EXTERNAL_RIG_DIR")"
      _route_flags+=" --rig-dir $_route_rig_dir"
    fi
    [[ "$SKIP_GIT_HOOKS" == true ]] && _route_flags+=" --skip-git-hooks"
    _route_installer="$(printf '%q' "$SCRIPT_DIR/install.sh")"
    echo "To converge customized project files with guarded merging, preview with"
    echo "  $_route_installer --project-only --target $_route_target${_route_flags} --strategy agent-plan"
    echo "then apply the same command with --strategy agent-upgrade (or run /rig-self-upgrade)."
  else
    echo "Review each listed file, or rerun the installer interactively to decide per file."
  fi
  echo "Other next steps:"
elif [[ "$COLLISION_STRATEGY" == upgrade ]]; then
  echo "The Rig upgrade is complete. Next steps:"
else
  echo "The Rig is installed. Next steps:"
fi
blank

_next_step=1
if [[ "$DO_GLOBAL" == true ]] && has_agent "$GLOBAL_AGENT" claude; then
  echo "  $_next_step. Fill in $CLAUDE_CONFIG_ROOT/CLAUDE.md:"
  echo "     - '## Stack defaults' — the languages and frameworks you use"
  echo "     - '## Personal context' — your name, role, and working style"
  _next_step=$((_next_step + 1))
  echo "  $_next_step. Optional: $CLAUDE_CONFIG_ROOT/rig-rules/ holds the longer on-demand rules"
  _next_step=$((_next_step + 1))
  blank
fi

if [[ "$DO_GLOBAL" == true ]] && has_agent "$GLOBAL_AGENT" codex; then
  echo "  Codex personal skills are installed under $CODEX_GLOBAL_ROOT/skills/."
  echo "  Codex global brain: $CODEX_GLOBAL_ROOT/rig/global.md (on-demand rules: $CODEX_GLOBAL_ROOT/rig-rules/)"
  if [[ -f "$CODEX_INSTRUCTION_ROOT/AGENTS.override.md" ]]; then
    echo "  Codex: $CODEX_INSTRUCTION_ROOT/AGENTS.override.md takes precedence, so the Rig pointer is not loaded."
  else
    echo "  Codex sees the pointer through one Rig-managed block in $CODEX_INSTRUCTION_ROOT/AGENTS.md."
  fi
  blank
fi

if [[ "$DO_PROJECT" == true ]]; then
  echo "  $_next_step. Fill in ${TARGET:-your-project}/CLAUDE.md"
  echo "     (stack, conventions, off-limits paths)"
  blank
  _next_step=$((_next_step + 1))
  if has_agent "$PROJECT_AGENT" claude; then
    echo "  $_next_step. Open a Claude Code session in your project and run /rig-kickoff or /rig-task"
    blank
  fi
  if has_agent "$PROJECT_AGENT" codex; then
    echo "  $_next_step. Open a Codex session in your project and run \$rig-kickoff or \$rig-task"
    blank
  fi
  if has_agent "$PROJECT_AGENT" opencode; then
    echo "  $_next_step. Open an OpenCode session in your project and run /rig-kickoff or /rig-task"
    echo "     Generated commands: .opencode/commands; generated skills: .opencode/skills"
    blank
    # Provider-aware remediation: OpenCode's verified project mode (v2.4.2/v2.4.5 CLI)
    # reads a project AGENTS.md before CLAUDE.md, so the Rig brain can be
    # hidden unless it is included there too.
    if [[ -n "${TARGET:-}" && -f "$TARGET/AGENTS.md" ]]; then
      echo "  OpenCode: project AGENTS.md takes precedence over CLAUDE.md in the verified"
      echo "  v2.4.2/v2.4.5 CLI. Include the Rig brain in AGENTS.md explicitly."
      blank
    fi
  fi
fi

if has_agent "$GLOBAL_AGENT" codex || has_agent "$PROJECT_AGENT" codex; then
  if [[ -n "${_CODEX_TRUST_DETAIL:-}" ]]; then
    echo "  Codex project layer is inactive: $_CODEX_TRUST_DETAIL"
    echo "  To grant trust: $_CODEX_TRUST_ACTION."
    echo "  Trust is your decision; The Rig does not record it for you."
    blank
  fi
  echo "  Codex: launch 'codex' and verify native project guidance."
  echo "  Codex hooks: open /hooks, review The Rig project hooks, and trust their current definitions."
  echo "  Any change to .codex/hooks.json (including an upgrade) re-arms this review."
fi

echo "Documentation: https://github.com/$UPSTREAM_REPO"
blank
if [[ "$COLLISION_STRATEGY" == upgrade ]]; then
  echo "RIG_UPGRADE_REVIEW_REQUIRED=$UPGRADE_REVIEW_REQUIRED"
fi
if [[ "$BACKUP_FAILURE_COUNT" -gt 0 ]]; then
  error "$BACKUP_FAILURE_COUNT write(s) were refused because a required backup could not be written; the protected files were left unchanged. Fix the backup location and rerun."
  exit 1
fi

# UPGRADE_WORKFLOW.md — Upgrading The Rig

> Upgrade every selected provider surface: Claude-native files under the project `.claude/` and the Claude global root (`$CLAUDE_CONFIG_DIR`, default `~/.claude`), Codex configuration/hooks and generated `.agents/skills`, and OpenCode project delivery under `.opencode/` (OpenCode has no Rig global layer). Shared `.rig` contracts are authoritative; provider-specific files retain their labeled adapter role. A global layer is upgraded when the project targets Claude or Codex and that layer's resolved manifest exists.

> Use this when upgrading The Rig in this project.
> Read before running the installer — each failure mode below is real and
> has been observed in the field.

---

## Overview

An upgrade can update the global agent layer, the current project's Rig-managed
layer, or both. Identify the installer checkout that contains the version you
want to install before surveying changes. Set `RIG_INSTALLER_SRC` to that
checkout when it is not the current repository.

The installer (`install.sh`) handles the project layer automatically through
its Upgrade strategy. The global layer is provider-specific: Claude's
`CLAUDE.md` and `rig-rules/` still require a manual diff when the resolved
Claude global layer exists, while Codex's generated skills are refreshed
through the installer. A project that targets only OpenCode has no Rig global
layer at all (OpenCode still loads its own global config root).

---

## Pre-flight checklist

Before starting:

- [ ] Run the `rig-session-end` command to snapshot current session state
- [ ] Check for `$RIG_DIR/memory/.post-merge-pending` — if present, run the `rig-post-merge` command first
- [ ] Note the current version: `cat "$RIG_DIR/VERSION"`
- [ ] Confirm no in-flight task work you don't want to checkpoint
- [ ] Set `RIG_INSTALLER_SRC` to the installer repository root, unless this repository contains `install.sh` and `<repo>/templates/project/`

---

## Step 1 — Locate and update the installer source

```bash
REPO=$(git rev-parse --show-toplevel) || exit 1
INSTALLER_SRC="${RIG_INSTALLER_SRC:-}"
if [[ -z "$INSTALLER_SRC" && -f "$REPO/install.sh" && -d "$REPO/templates/project" ]]; then
  INSTALLER_SRC="$REPO"
fi
if [[ -z "$INSTALLER_SRC" || ! -f "$INSTALLER_SRC/install.sh" ]]; then
  echo "Set RIG_INSTALLER_SRC to the checkout containing install.sh and templates/project/." >&2
  exit 1
fi
if [[ "$INSTALLER_SRC" != "$REPO" ]]; then
  if [[ "$(git -C "$INSTALLER_SRC" branch --show-current 2>/dev/null)" == "main" ]]; then
    git -C "$INSTALLER_SRC" pull --ff-only origin main
  else
    echo "Installer checkout is not on main; review its branch before using it."
  fi
fi
cat "$INSTALLER_SRC/VERSION"   # confirm the version to install
```

Do not use a different checkout merely because it is nearby. Set
`RIG_INSTALLER_SRC` explicitly when the installer checkout is outside the
current repository.

---

## Step 2 — Survey what changed

Before touching anything, know exactly what the upgrade will affect:

Installed paths are resolved per tracking mode, using the same rules as
install.sh: `$RIG_DIR/` files live at the `.rigpath` target in stealth/external
installs, and stealth installs keep their git hooks in `.git/hooks/` instead
of `.husky/`. `[BASE_BRANCH]` is substituted before comparing.

```bash
REPO=$(git rev-parse --show-toplevel) || exit 1
INSTALLER_SRC="${RIG_INSTALLER_SRC:-}"
if [[ -z "$INSTALLER_SRC" && -f "$REPO/install.sh" && -d "$REPO/templates/project" ]]; then
  INSTALLER_SRC="$REPO"
fi
if [[ -z "$INSTALLER_SRC" || ! -f "$INSTALLER_SRC/install.sh" ]]; then
  echo "Set RIG_INSTALLER_SRC to the checkout containing install.sh and templates/project/." >&2
  exit 1
fi
TEMPLATES="$INSTALLER_SRC/templates/project"
RIG_DIR="$REPO/.rig"
HOOKS_DIR="$REPO/.husky"
if [[ -f "$REPO/.rigpath" ]]; then
  # First line verbatim, CR/LF stripped only: interior spaces belong to the path.
  IFS= read -r RIG_DIR < "$REPO/.rigpath" || true
  RIG_DIR="${RIG_DIR%$'\r'}"
  # install.sh: a .rigpath under $HOME/.rig/projects/ is stealth (hooks in
  # .git/hooks/); any other .rigpath is external (hooks stay in .husky/).
  [[ "$RIG_DIR" == "$HOME/.rig/projects/"* ]] && HOOKS_DIR="$REPO/.git/hooks"
fi
BASE_BRANCH=$(grep "^base-branch:" "$REPO/CLAUDE.md" 2>/dev/null | awk '{print $2}' | tr -d '[:space:]' || true)
BASE_BRANCH="${BASE_BRANCH:-main}"

# Survey only the provider surfaces this project selected. install.sh records
# the selection in install-targets.json; a pre-metadata install has none and is
# Claude-only by history. OpenCode has project files but no Rig global layer.
PROJECT_AGENTS="claude"
if [[ -f "$RIG_DIR/install-targets.json" ]]; then
  PROJECT_AGENTS=$(python3 - "$RIG_DIR/install-targets.json" <<'PY' 2>/dev/null || echo none
import json, sys
with open(sys.argv[1]) as fh:
    print(",".join(json.load(fh).get("agents", [])) or "none")
PY
)
fi
CLAUDE_SELECTED=false
CODEX_SELECTED=false
case ",$PROJECT_AGENTS," in *",claude,"*) CLAUDE_SELECTED=true ;; esac
case ",$PROJECT_AGENTS," in *",codex,"*) CODEX_SELECTED=true ;; esac

for src in \
  ".claude/hooks/pre-tool.sh" \
  ".claude/hooks/post-tool.sh" \
  ".claude/hooks/stop.sh" \
  ".claude/commands/rig-ship.md" \
  ".claude/commands/rig-session-end.md" \
  ".claude/commands/rig-task.md" \
  ".claude/commands/rig-post-merge.md" \
  ".claude/commands/rig-session-name.md" \
  ".codex/hooks.json" \
  ".codex/hooks/rig-adapter.sh" \
  ".husky/pre-commit" \
  ".husky/post-commit" \
  ".husky/commit-msg" \
  ".husky/post-merge" \
  ".rig/processes/SHIP_WORKFLOW.md" \
  ".rig/processes/NEW_TASK_WORKFLOW.md" \
  ".rig/processes/POST_MERGE_WORKFLOW.md"; do
  case "$src" in
    .claude/*) [[ "$CLAUDE_SELECTED" == true ]] || continue ;;
    .codex/*)  [[ "$CODEX_SELECTED" == true ]] || continue ;;
  esac
  tpl="$TEMPLATES/$src"
  case "$src" in
    .rig/*)   installed="$RIG_DIR/${src#.rig/}" ;;
    .husky/*) installed="$HOOKS_DIR/${src#.husky/}" ;;
    *)        installed="$REPO/$src" ;;
  esac
  if [[ ! -f "$tpl" ]]; then
    echo "NO_TPL:  $src"
  elif [[ ! -f "$installed" ]]; then
    echo "MISSING: $src"
  elif sed "s/\[BASE_BRANCH\]/${BASE_BRANCH}/g" "$tpl" | cmp -s - "$installed"; then
    echo "same:    $src"
  else
    echo "CHANGED: $src"
  fi
done
```

---

## Step 3 — Upgrade the global layer (provider-gated)

The global layer is not one directory, and it does not exist for every
installation. Upgrade the layers that exist for the providers this project can
use, exactly as the `rig-self-upgrade` command's Phase 4 does. The gate derives the
refresh target from the global manifests that are installed, not from the
recorded selection alone: a layer removed by hand is not reinstalled by an
upgrade, and a project that targets Claude or Codex refreshes whichever of
those global layers exists. A project that targets only OpenCode skips the
phase, because OpenCode has no Rig global layer.

| Provider | Eligible when | Global artifacts | Resolved root |
|---|---|---|---|
| Claude | the project targets `claude` or `codex`, and the resolved layer manifest exists | `CLAUDE.md`, `rig-rules/*.md`, `skills/<stem>/SKILL.md`, `commands/rig-self-upgrade.md`, `.rig-global-manifest` | `$CLAUDE_CONFIG_DIR`, default `~/.claude` |
| Codex | the project targets `claude` or `codex`, and the resolved layer manifest exists | generated `skills/<stem>/SKILL.md`, `bin/rig-notify`, `.rig-global-manifest`; on a both-provider install the Codex manifest also inventories the shared `rig-rules/*.md` files stored under the Claude root | `$CODEX_HOME`, default `~/.agents` |
| OpenCode | never — OpenCode is project-only | none | n/a |

The default roots are named in the overview and in that table. Every command
below uses the resolved variable, so a relocated `CLAUDE_CONFIG_DIR` or
`CODEX_HOME` is measured where the provider actually reads. A layer exists when
its resolved `.rig-global-manifest` does; installed-target metadata alone is not
proof. When a relocation leaves a legacy-only manifest at the historical
default, the gate follows Phase 4: it warns and refreshes the layer at the
resolved root.

Run 3a first, then 3b and 3c in the same shell — 3b and 3c read the gate
variables 3a sets.

### 3a — Resolve the provider gate

```bash
# upgrade-workflow 3a: resolve the provider gate
REPO=$(git rev-parse --show-toplevel) || exit 1
RIG_DIR="$REPO/.rig"
if [[ -f "$REPO/.rigpath" ]]; then
  IFS= read -r RIG_DIR < "$REPO/.rigpath" || true
  RIG_DIR="${RIG_DIR%$'\r'}"
fi
# Phase 0f parity: a pre-metadata install predates provider selection and is
# Claude by history. Malformed or empty metadata falls back to "none" and
# cannot select a global layer, instead of aborting under set -e.
PROJECT_AGENTS="claude"
if [[ -f "$RIG_DIR/install-targets.json" ]]; then
  PROJECT_AGENTS=$(python3 - "$RIG_DIR/install-targets.json" <<'PY' 2>/dev/null || echo none
import json, sys
with open(sys.argv[1]) as fh:
    print(",".join(json.load(fh).get("agents", [])) or "none")
PY
)
  if [[ -z "$PROJECT_AGENTS" ]]; then
    PROJECT_AGENTS="none"
  fi
fi
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_DIR:-}"
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_ROOT%/}"
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_ROOT:-$HOME/.claude}"
CODEX_GLOBAL_ROOT="${CODEX_HOME:-}"
CODEX_GLOBAL_ROOT="${CODEX_GLOBAL_ROOT%/}"
CODEX_GLOBAL_ROOT="${CODEX_GLOBAL_ROOT:-$HOME/.agents}"
CLAUDE_GLOBAL=false
CODEX_GLOBAL=false
CLAUDE_GLOBAL_LEGACY=false
CODEX_GLOBAL_LEGACY=false
if [[ -f "$CLAUDE_CONFIG_ROOT/.rig-global-manifest" ]]; then
  CLAUDE_GLOBAL=true
elif [[ -n "${CLAUDE_CONFIG_DIR:-}" && -f "$HOME/.claude/.rig-global-manifest" ]]; then
  CLAUDE_GLOBAL=true
  CLAUDE_GLOBAL_LEGACY=true
fi
if [[ -f "$CODEX_GLOBAL_ROOT/.rig-global-manifest" ]]; then
  CODEX_GLOBAL=true
elif [[ -n "${CODEX_HOME:-}" && -f "$HOME/.agents/.rig-global-manifest" ]]; then
  CODEX_GLOBAL=true
  CODEX_GLOBAL_LEGACY=true
fi
HAVE_GLOBAL=false
if [[ "$CLAUDE_GLOBAL" == true || "$CODEX_GLOBAL" == true ]]; then
  HAVE_GLOBAL=true
fi
# Phase 4 parity: a project can use a global layer when it targets Claude or
# Codex. The refresh target then comes from the manifests that exist, not from
# the recorded selection (#830).
PROJECT_HAS_GLOBAL_AGENT=false
case ",$PROJECT_AGENTS," in
  *",claude,"*|*",codex,"*) PROJECT_HAS_GLOBAL_AGENT=true ;;
esac
GLOBAL_PHASE=skip
GLOBAL_SELECTION=none
GLOBAL_LAYERS=""
if [[ "$HAVE_GLOBAL" != true ]]; then
  if [[ ",$PROJECT_AGENTS," == *",opencode,"* ]]; then
    echo "GLOBAL_PHASE=skip: no global layer for OpenCode (project-only install)"
  else
    echo "GLOBAL_PHASE=skip: no global layer for this project's providers (${PROJECT_AGENTS:-none})"
  fi
elif [[ "$PROJECT_HAS_GLOBAL_AGENT" != true ]]; then
  if [[ ",$PROJECT_AGENTS," == *",opencode,"* ]]; then
    echo "GLOBAL_PHASE=skip: no global layer for OpenCode (project-only install)"
  else
    echo "GLOBAL_PHASE=skip: project providers (${PROJECT_AGENTS:-none}) have no global layer"
  fi
else
  GLOBAL_PHASE=run
  if [[ "$CLAUDE_GLOBAL" == true ]]; then
    GLOBAL_SELECTION=claude
    GLOBAL_LAYERS="Claude ($CLAUDE_CONFIG_ROOT/CLAUDE.md + $CLAUDE_CONFIG_ROOT/skills)"
  fi
  if [[ "$CODEX_GLOBAL" == true ]]; then
    if [[ "$GLOBAL_SELECTION" == "claude" ]]; then
      GLOBAL_SELECTION=both
      GLOBAL_LAYERS="$GLOBAL_LAYERS; Codex ($CODEX_GLOBAL_ROOT/skills)"
    else
      GLOBAL_SELECTION=codex
      GLOBAL_LAYERS="Codex ($CODEX_GLOBAL_ROOT/skills)"
    fi
  fi
  if [[ "$CLAUDE_GLOBAL_LEGACY" == true ]]; then
    echo "⚠️ Claude global manifest is only at the historical default; CLAUDE_CONFIG_DIR resolves to $CLAUDE_CONFIG_ROOT. Refresh writes the layer to the resolved root."
  fi
  if [[ "$CODEX_GLOBAL_LEGACY" == true ]]; then
    echo "⚠️ Codex global manifest is only at the historical default; CODEX_HOME resolves to $CODEX_GLOBAL_ROOT. Refresh writes the layer to the resolved root."
  fi
  echo "GLOBAL_PHASE=run selection=$GLOBAL_SELECTION layers=$GLOBAL_LAYERS"
fi
```

- `GLOBAL_PHASE=skip` with "no global layer for OpenCode": say "This project
  targets only project-only providers; OpenCode has no Rig global layer, so there
  is nothing to upgrade globally." Jump to Step 4. Never pass `opencode` to
  `--global-agent`.
- `GLOBAL_PHASE=skip` with "no global layer": say "No global Rig layer is
  installed for this project's providers; nothing to upgrade globally." Jump
  to Step 4. Do not run 3b or 3c and do not ask. An explicit `--scope=global`
  in the `rig-self-upgrade` command can still ask for a layer, but it cannot invent
  one.
- `GLOBAL_PHASE=run`: continue. `$GLOBAL_LAYERS` names exactly the layers that
  exist; use it in every prompt instead of a literal default root.

### 3b — Refresh the resolved global layers through the installer

This is the single refresh path for the installed global skill trees:
`$CLAUDE_CONFIG_ROOT/skills/<stem>/SKILL.md` for Claude and
`$CODEX_GLOBAL_ROOT/skills/<stem>/SKILL.md` for Codex. The Codex tree is
generated from the installer's global skills source by
`installer/generate-codex-skills.py`, and `install.sh` is the only writer that
also records the manifest entries the next upgrade and `bin/rig doctor` depend
on. Never hand-edit, hand-copy, or hand-generate either tree. The installer also
preserves a customized skill and the user-owned `CLAUDE.md`; 3c handles the
remaining Claude instruction-file diff.

**Do NOT use `--strategy overwrite` for the global layer.** It replaces a
customized `CLAUDE.md` with the template's `[PLACEHOLDER]` values.

```bash
if [[ -z "${GLOBAL_PHASE:-}" ]]; then
  echo "Run the Step 3a gate first in this shell; GLOBAL_PHASE is unset." >&2
  exit 1
fi
REPO=$(git rev-parse --show-toplevel) || exit 1
INSTALLER_SRC="${RIG_INSTALLER_SRC:-}"
if [[ -z "$INSTALLER_SRC" && -f "$REPO/install.sh" && -d "$REPO/templates/project" ]]; then
  INSTALLER_SRC="$REPO"
fi
if [[ "$GLOBAL_PHASE" != "run" ]]; then
  echo "Global refresh: no global layer for this project's providers (skipping)"
elif [[ -z "$INSTALLER_SRC" || ! -f "$INSTALLER_SRC/install.sh" ]]; then
  echo "Set RIG_INSTALLER_SRC to the checkout containing install.sh and templates/project/." >&2
  exit 1
else
  if bash "$INSTALLER_SRC/install.sh" --global-only \
      --global-agent "$GLOBAL_SELECTION" --strategy agent-upgrade; then
    GLOBAL_REFRESH_STATUS=0
  else
    GLOBAL_REFRESH_STATUS=$?
  fi
  case "$GLOBAL_REFRESH_STATUS" in
    0) echo "Global layer refreshed: $GLOBAL_LAYERS" ;;
    3) echo "Global layer refreshed; customized files need review (see the installer's conflicts[] above)" ;;
    *) echo "⚠️ Global refresh failed (exit $GLOBAL_REFRESH_STATUS); the installed global files were left as they were." ;;
  esac
fi
```

Exit `3` is the installer's normal "refused" result for a customized skill: the
safe actions were applied and the remaining files are reported in `conflicts[]`.
It is not a failed refresh.

### 3c — Diff the Claude global instruction files

Only when the resolved Claude global layer exists and the project targets
Claude or Codex. Codex has no equivalent global instruction file in the Rig's
global layer: its generated skills and manifest were refreshed in 3b, and the
shared `rig-rules/*.md` inventory entries the Codex manifest records on a
both-provider install point at the Claude root. Never edit those entries by
hand.

```bash
if [[ -z "${GLOBAL_PHASE:-}" ]]; then
  echo "Run the Step 3a gate first in this shell; GLOBAL_PHASE is unset." >&2
  exit 1
fi
REPO=$(git rev-parse --show-toplevel) || exit 1
INSTALLER_SRC="${RIG_INSTALLER_SRC:-}"
if [[ -z "$INSTALLER_SRC" && -f "$REPO/install.sh" && -d "$REPO/templates/project" ]]; then
  INSTALLER_SRC="$REPO"
fi
if [[ "$GLOBAL_PHASE" != "run" || "${CLAUDE_GLOBAL:-false}" != true ]]; then
  echo "Global CLAUDE.md: not installed (no Claude global layer; skipping)"
  if [[ "$GLOBAL_PHASE" == "run" && "${CODEX_GLOBAL:-false}" == true ]]; then
    test ! -d "$CODEX_GLOBAL_ROOT/skills" || find "$CODEX_GLOBAL_ROOT/skills" -name SKILL.md | sort
    echo "manifest: $CODEX_GLOBAL_ROOT/.rig-global-manifest"
  fi
elif [[ -z "$INSTALLER_SRC" || ! -f "$INSTALLER_SRC/install.sh" ]]; then
  echo "Set RIG_INSTALLER_SRC to the checkout containing install.sh and templates/project/." >&2
  exit 1
else
  diff -u "$CLAUDE_CONFIG_ROOT/CLAUDE.md" "$INSTALLER_SRC/templates/global/CLAUDE.md" || true
  for f in "$INSTALLER_SRC"/templates/global/rig-rules/*.md; do
    name=$(basename "$f")
    cmp -s "$CLAUDE_CONFIG_ROOT/rig-rules/$name" "$f" || echo "CHANGED: rig-rules/$name"
  done
fi
```

Apply only the changed sections of `$CLAUDE_CONFIG_ROOT/CLAUDE.md` and
`$CLAUDE_CONFIG_ROOT/rig-rules/*.md`. Preserve:

- Existing native import directives and personal customizations
- Any personal hard rules or stack defaults you have added
- Any project-specific global customizations

Do not overwrite either destination wholesale from shipped template prose;
replace only the section that changed. If only the Codex global layer exists,
3b refreshed its skills and this step skips without touching a Claude path.

---

## Step 4 — Run the installer for the project layer

The log is appended to, never overwritten: a re-run of this step (after a
failed run, a stale-log refusal in Step 7, or the Step 5 VERSION fix) reports
already-written files only as "Up to date", so each run's "Created"/"Updated"
lines must accumulate until the upgrade commit removes the log.

Pass the tracking mode explicitly (same rules as install.sh, with `.rigpath`
read verbatim so a path containing spaces survives) instead of relying on the
installer's own auto-detection, and keep the installer's output inside `.git/`
(never staged) so Step 7 can stage exactly the files it reports as written:

```bash
REPO=$(git rev-parse --show-toplevel) || exit 1
INSTALLER_SRC="${RIG_INSTALLER_SRC:-}"
if [[ -z "$INSTALLER_SRC" && -f "$REPO/install.sh" && -d "$REPO/templates/project" ]]; then
  INSTALLER_SRC="$REPO"
fi
if [[ -z "$INSTALLER_SRC" || ! -f "$INSTALLER_SRC/install.sh" ]]; then
  echo "Set RIG_INSTALLER_SRC to a checkout containing install.sh and templates/project/." >&2
  exit 1
fi
GIT_EXCLUDE=$(git -C "$REPO" rev-parse --git-path info/exclude)
[[ "$GIT_EXCLUDE" == /* ]] || GIT_EXCLUDE="$REPO/$GIT_EXCLUDE"
if [[ -f "$REPO/.rigpath" ]]; then
  IFS= read -r RIG_DIR < "$REPO/.rigpath" || true
  RIG_DIR="${RIG_DIR%$'\r'}"
  if [[ "$RIG_DIR" == "$HOME/.rig/projects/"* ]]; then TRACKING="stealth"; else TRACKING="external"; fi
  TRACKING_ARGS=(--tracking "$TRACKING" --rig-dir "$RIG_DIR")
elif [[ -n "$(git -C "$REPO" ls-files -- .rig/)" ]]; then
  TRACKING_ARGS=(--tracking repo)
elif grep -qF '.rig/' "$GIT_EXCLUDE" 2>/dev/null || grep -qF '.rig/' "$REPO/.gitignore" 2>/dev/null; then
  TRACKING_ARGS=(--tracking local)
else
  TRACKING_ARGS=(--tracking repo)
fi
# Pass the configured base branch explicitly so the upgrade can never render
# workflow files with a different one. When CLAUDE.md sets
# base-branch: more than once, omit the flag so install.sh stops with its
# ambiguity error instead of this step guessing a value.
BASE_BRANCH=$(sed -n 's/^base-branch:[[:space:]]*\([^[:space:]#][^[:space:]#]*\).*/\1/p' "$REPO/CLAUDE.md" 2>/dev/null |
  sed -e 's/^"\(..*\)"$/\1/' -e "s/^'\(..*\)'\$/\1/" | head -1 || true)
REMOTE=$("$REPO/bin/rig" base-remote) || exit 1
if [[ -z "$BASE_BRANCH" || "$BASE_BRANCH" == "[BASE_BRANCH]" ]]; then
  BASE_BRANCH=$(git -C "$REPO" symbolic-ref --quiet "refs/remotes/$REMOTE/HEAD" 2>/dev/null | sed "s|^refs/remotes/$REMOTE/||" || true)
  if [[ -z "$BASE_BRANCH" && "$REMOTE" != "origin" ]]; then
    BASE_BRANCH=$(git -C "$REPO" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null | sed 's|^refs/remotes/origin/||' || true)
  fi
fi
BASE_BRANCH="${BASE_BRANCH:-main}"
if [[ "$(grep -c '^base-branch:' "$REPO/CLAUDE.md" 2>/dev/null || true)" -gt 1 ]]; then
  BASE_BRANCH_ARGS=()
else
  BASE_BRANCH_ARGS=(--base-branch "$BASE_BRANCH")
fi
UPGRADE_LOG=$(git -C "$REPO" rev-parse --git-path rig-self-upgrade.log)
[[ "$UPGRADE_LOG" == /* ]] || UPGRADE_LOG="$REPO/$UPGRADE_LOG"
# Record install.sh's own exit status: a plain `| tee` would report tee's
# status and hide an installer failure (this form also works under
# `set -euo pipefail`).
INSTALL_STATUS_FILE=$(mktemp)
{ "$INSTALLER_SRC/install.sh" --project-only --strategy upgrade "${TRACKING_ARGS[@]}" \
    ${BASE_BRANCH_ARGS[@]+"${BASE_BRANCH_ARGS[@]}"} --target "$REPO" 2>&1 && echo 0 > "$INSTALL_STATUS_FILE" || echo $? > "$INSTALL_STATUS_FILE"; } \
  | tee -a "$UPGRADE_LOG"
INSTALL_STATUS=$(cat "$INSTALL_STATUS_FILE")
rm -f "$INSTALL_STATUS_FILE"
if [[ "$INSTALL_STATUS" -ne 0 ]]; then
  touch "$UPGRADE_LOG.failed"
  echo "❌ install.sh exited $INSTALL_STATUS — stop here. Output is in $UPGRADE_LOG."
else
  rm -f "$UPGRADE_LOG.failed"
fi
```

If the block printed `❌ install.sh exited ...`, stop: fix the reported
problem and re-run this step. Do not continue to Step 5; Step 7 refuses to
stage without a successful run's log.

The installer will:
- Auto-update Rig-owned files that haven't been locally modified (manifest hash matches)
- Prompt on locally modified Rig-owned files (in non-interactive mode, defaults to skip)
- Smart-merge `.claude/settings.json` without duplicating hooks
- Regenerate selected Codex skills and OpenCode commands/skills, and update
  Rig-owned `.codex` hook and `.opencode` plugin artifacts
- Skip user-owned files (CLAUDE.md, rules, memory, tasks, .github)

---

## Step 5 — Fix VERSION and manifest (if needed)

The `$RIG_DIR/VERSION` should be updated automatically by the upgrade. Verify:

```bash
cat "$RIG_DIR/VERSION"   # should show the new version
```

If it still shows the old version, fix manually:

```bash
echo "X.Y.Z" > "$RIG_DIR/VERSION"
if command -v sha256sum >/dev/null 2>&1; then
  NEW_HASH=$(sha256sum "$RIG_DIR/VERSION" | awk '{print $1}')
elif command -v shasum >/dev/null 2>&1; then
  NEW_HASH=$(shasum -a 256 "$RIG_DIR/VERSION" | awk '{print $1}')
else
  echo "ERROR: sha256sum or shasum is required to update the manifest." >&2
  exit 1
fi
# Edit "$RIG_DIR/memory/.rig-manifest" and replace the old VERSION hash with $NEW_HASH
```

---

## Step 6 — Verify

Run the checks for the providers the project selected. OpenCode has project
files but no Rig global layer, so it has no global check here.

```bash
REPO=$(git rev-parse --show-toplevel) || exit 1
RIG_DIR="$REPO/.rig"
if [[ -f "$REPO/.rigpath" ]]; then
  IFS= read -r RIG_DIR < "$REPO/.rigpath" || true
  RIG_DIR="${RIG_DIR%$'\r'}"
fi
cat "$RIG_DIR/VERSION"                   # confirm new version
PROJECT_AGENTS="claude"
if [[ -f "$RIG_DIR/install-targets.json" ]]; then
  PROJECT_AGENTS=$(python3 - "$RIG_DIR/install-targets.json" <<'PY' 2>/dev/null || echo none
import json, sys
with open(sys.argv[1]) as fh:
    print(",".join(json.load(fh).get("agents", [])))
PY
)
fi
case ",$PROJECT_AGENTS," in *",claude,"*)
  cat .claude/settings.json | python3 -c \
    "import json,sys; s=json.load(sys.stdin); \
     [print(k, len(v), 'entries') for k,v in s.get('hooks',{}).items()]"
                                           # confirm exactly 1 entry per hook event
  ls .claude/commands/                     # confirm all commands present
;; esac
case ",$PROJECT_AGENTS," in *",codex,"*)
  test ! -d .agents/skills || find .agents/skills -name SKILL.md | sort
  test ! -d .codex || bin/rig doctor --json # validate selected Codex wiring
;; esac
case ",$PROJECT_AGENTS," in *",opencode,"*)
  test ! -d .opencode || bin/rig doctor --json # validate selected OpenCode wiring
;; esac
git diff --stat                          # review all changes before committing
```

---

## Step 7 — Commit the upgrade

After verifying the installed files, decide how to commit them.

```bash
git diff --stat   # count the modified files
```

| Files changed | Strategy |
|---|---|
| 1–3 files | Direct `chore(rig):` commit to the configured base branch acceptable only if `housekeeping: direct-push`; with `ask`, ask the user to choose `direct-push` for this commit or a branch and PR |
| 4+ files | **Branch + PR** — regardless of `housekeeping:` setting |

`housekeeping:` governs every direct push to the base branch, upgrades
included. The small-upgrade direct-commit allowance comes from `direct-push`;
`pr-required` uses a branch and PR. If resolving `ask` changes `CLAUDE.md`,
count that change too; four or more changed files still require a PR.

What can be committed depends on the tracking mode (install.sh's rules):

| Mode | How install.sh identifies it | What to stage |
|---|---|---|
| stealth | `.rigpath` points under `$HOME/.rig/projects/` | Nothing — every Rig artifact is in `.git/info/exclude` or outside the repo; skip this step |
| external | `.rigpath` points anywhere else | Only the project files the installer wrote (`$RIG_DIR/` is outside the repo) |
| local | no `.rigpath`; `$RIG_DIR/` in the git exclude file or `.gitignore` | Same as external — never stage `$RIG_DIR/` |
| repo | no `.rigpath`; `$RIG_DIR/` is git-tracked | The files the installer wrote, plus its `$RIG_DIR/` bookkeeping (`VERSION`, manifest, `install-targets.json`, `contextual-tips.sh`) |

For any upgrade that modifies 4 or more files (hooks, commands, process files, VERSION),
run these steps in order from the project root. Replace `X.Y.Z` with the new version.

1. Detect the tracking mode **before** creating a branch. Stealth installs have
   nothing to commit — stop here for them:

```bash
ROOT=$(git rev-parse --show-toplevel)
cd "$ROOT"
GIT_EXCLUDE=$(git rev-parse --git-path info/exclude)
[[ "$GIT_EXCLUDE" == /* ]] || GIT_EXCLUDE="$ROOT/$GIT_EXCLUDE"
TRACKING="repo"
if [[ -f .rigpath ]]; then
  IFS= read -r RIGPATH_DIR < .rigpath || true
  RIGPATH_DIR="${RIGPATH_DIR%$'\r'}"
  TRACKING="external"
  [[ "$RIGPATH_DIR" == "$HOME/.rig/projects/"* ]] && TRACKING="stealth"
elif [[ -z "$(git ls-files -- .rig/)" ]] && \
     { grep -qF '.rig/' "$GIT_EXCLUDE" 2>/dev/null || grep -qF '.rig/' .gitignore 2>/dev/null; }; then
  TRACKING="local"
fi
echo "Tracking mode: $TRACKING"
```

   If it prints `stealth`, skip the rest of this step.

2. Create the branch:

```bash
git checkout -b chore/rig-upgrade-vX.Y.Z
```

3. Stage exactly the files the Step 4 installer run reported as written —
   never whole directories (that sweeps in unrelated user edits to commands or
   `settings.json`) and never `git add -f` (that stages ignored files such as
   `.claude/settings.local.json` and turns `.claude/worktrees/*` checkouts into
   embedded repositories). Ignored or unchanged paths are skipped. The block
   refuses to stage if the Step 4 log is missing or older than the installed
   `$RIG_DIR/VERSION` (a stale log from an earlier run). Installer lines are
   colourised (`ESC[0;32m✓ESC[0m Created bin/rig`) and come in two styles —
   `Updated: <path>` / `Created: <path>`, and `Created <path>` /
   `Updated <path>` / `Overwrote <path>` without a colon — so colours are
   stripped first and a candidate is kept only if it names a real file (or a
   tracked file the run removed). Anything else changed under Rig-managed
   paths is listed for review, never staged automatically:

```bash
ROOT=$(git rev-parse --show-toplevel)
cd "$ROOT"
GIT_EXCLUDE=$(git rev-parse --git-path info/exclude)
[[ "$GIT_EXCLUDE" == /* ]] || GIT_EXCLUDE="$ROOT/$GIT_EXCLUDE"
TRACKING="repo"
RIG_DIR="$ROOT/.rig"
if [[ -f .rigpath ]]; then
  TRACKING="external"
  IFS= read -r RIG_DIR < .rigpath || true
  RIG_DIR="${RIG_DIR%$'\r'}"
elif [[ -z "$(git ls-files -- .rig/)" ]] && \
     { grep -qF '.rig/' "$GIT_EXCLUDE" 2>/dev/null || grep -qF '.rig/' .gitignore 2>/dev/null; }; then
  TRACKING="local"
fi
UPGRADE_LOG=$(git rev-parse --git-path rig-self-upgrade.log)
[[ "$UPGRADE_LOG" == /* ]] || UPGRADE_LOG="$ROOT/$UPGRADE_LOG"
if [[ ! -f "$UPGRADE_LOG" ]]; then
  echo "❌ No installer log at $UPGRADE_LOG — re-run Step 4 before staging."
elif [[ -f "$UPGRADE_LOG.failed" ]]; then
  echo "❌ The last Step 4 installer run failed — fix it and re-run Step 4 before staging."
elif [[ -f "$RIG_DIR/VERSION" && "$UPGRADE_LOG" -ot "$RIG_DIR/VERSION" ]]; then
  echo "❌ $UPGRADE_LOG is older than $RIG_DIR/VERSION (stale log) — re-run Step 4 before staging."
else
  ESC=$(printf '\033')
  WRITTEN=()
  while IFS= read -r line; do
    msg="${line#*✓ }"
    path=""
    case "$msg" in
      "Merged .claude/settings.json"*|"Updated moved-project paths in .claude/settings.json"*)
        path=".claude/settings.json" ;;
      "Updated (overwritten): "*) path="${msg#Updated (overwritten): }" ;;
      "Updated: "*)               path="${msg#Updated: }" ;;
      "Converged: "*)             path="${msg#Converged: }" ;;
      "Created: "*)               path="${msg#Created: }" ;;
      "Removed obsolete legacy hook: "*) path="${msg#Removed obsolete legacy hook: }" ;;
      "Created "*)                path="${msg#Created }" ;;
      "Updated "*)                path="${msg#Updated }" ;;
      "Overwrote "*)              path="${msg#Overwrote }" ;;
    esac
    # Project-layer copy helpers print paths relative to the external Rig
    # dir in stealth/external mode ("Created processes/X.md"); never let such a
    # line stage a same-named project file.
    if [[ -n "$path" && "$RIG_DIR" != "$ROOT/.rig" && "$path" != .rig/* && -e "$RIG_DIR/$path" ]]; then
      path=""
    fi
    [[ -n "$path" ]] && WRITTEN+=("$path")
  done < <(sed "s/${ESC}\[[0-9;]*m//g" "$UPGRADE_LOG")
  if [[ "$TRACKING" == "repo" ]]; then
    WRITTEN+=(.rig/VERSION .rig/memory/.rig-manifest .rig/memory/.rig-manifest.json \
      .rig/install-targets.json .rig/contextual-tips.sh)
  fi
  BOOKKEEPING=" .rig/VERSION .rig/memory/.rig-manifest .rig/memory/.rig-manifest.json .rig/install-targets.json .rig/contextual-tips.sh "
  STAGE=()
  REAL_CHANGES=0
  for p in ${WRITTEN[@]+"${WRITTEN[@]}"}; do
    case "$p" in
      .git/*) continue ;;
      .rig/*) [[ "$TRACKING" == "repo" ]] || continue ;;
    esac
    if [[ ! -e "$p" && -z "$(git ls-files -- "$p")" ]]; then continue; fi
    if git check-ignore -q -- "$p"; then continue; fi
    if [[ -z "$(git status --porcelain -- "$p")" ]]; then continue; fi
    STAGE+=("$p")
    [[ "$BOOKKEEPING" == *" $p "* ]] || REAL_CHANGES=$((REAL_CHANGES + 1))
  done
  if [[ ${#STAGE[@]} -gt 0 && "$REAL_CHANGES" -eq 0 ]]; then
    # Only installer bookkeeping would be committed: the log no longer names
    # the files this upgrade changed (e.g. it was rotated), so staging now
    # would commit VERSION/manifest without the content they describe.
    echo "❌ Only .rig bookkeeping files would be staged; the installer log names none of the upgraded files."
    echo "   Nothing staged. Review 'git status', then stage the upgrade's files explicitly."
    STAGE=()
  fi
  if [[ ${#STAGE[@]} -gt 0 ]]; then
    git add -A -- "${STAGE[@]}"
  fi
  git diff --cached --stat
  MANAGED=(.claude .husky .agents .codex .github .gitleaks.toml .mcp.json \
    CLAUDE.md PROJECT_BRIEF.md docs/INDEX.md docs/features 'bin/rig*')
  if [[ "$TRACKING" == "repo" ]]; then MANAGED+=(.rig); fi
  LEFTOVER=$(git status --porcelain --untracked-files=all -- "${MANAGED[@]}" \
    ':(exclude).claude/settings.local.json' ':(exclude).claude/worktrees' \
    | awk 'substr($0, 2, 1) != " "' || true)
  if [[ -n "$LEFTOVER" ]]; then
    echo "Not staged — other changes under Rig-managed paths (review each; stage only what you intend):"
    printf '%s\n' "$LEFTOVER"
  fi
fi
```

   If the block printed `❌`, staging failed, or nothing is staged, stop — do
   not create a commit approval. If it listed unstaged changes, decide which
   (if any) belong in the upgrade commit and stage only those. Then review the
   staged list and get the user's approval.

4. Only after staging succeeded and the user approved, create the current
   worktree's one-use approval and commit. The Step 4 log is removed once the
   commit lands so it can never be reused for a later upgrade:

```bash
ROOT=$(git rev-parse --show-toplevel)
COMMIT_OK=$(git -C "$ROOT" rev-parse --git-path rig-commit-ok)
[[ "$COMMIT_OK" == /* ]] || COMMIT_OK="$ROOT/$COMMIT_OK"
touch "$COMMIT_OK"
```

Run the guarded commit in a separate shell call:

```bash
ROOT=$(git rev-parse --show-toplevel)
UPGRADE_LOG=$(git -C "$ROOT" rev-parse --git-path rig-self-upgrade.log)
[[ "$UPGRADE_LOG" == /* ]] || UPGRADE_LOG="$ROOT/$UPGRADE_LOG"
RIG_COMMIT_POLICY=guarded git commit -m "chore(rig): upgrade to The Rig vX.Y.Z [#N]" \
  && rm -f "$UPGRADE_LOG" "$UPGRADE_LOG.failed"
```

5. Push the branch, then open the PR against the configured base branch:

```bash
ROOT=$(git rev-parse --show-toplevel)
BASE_BRANCH=$(grep "^base-branch:" "$ROOT/CLAUDE.md" 2>/dev/null | awk '{print $2}' | tr -d '[:space:]' || true)
BASE_BRANCH="${BASE_BRANCH:-main}"
git push -u origin chore/rig-upgrade-vX.Y.Z
gh pr create --base "$BASE_BRANCH" --head chore/rig-upgrade-vX.Y.Z \
  --title "chore(rig): upgrade to vX.Y.Z" \
  --body "Upgrades The Rig from vOLD to vNEW. See CHANGELOG for details."
```

> **Why branch + PR for larger upgrades?** `housekeeping:` governs all direct
> pushes to the base branch, including upgrades. Even with `direct-push`, four
> or more changed files require a branch and PR because changes to hooks,
> commands, and process files affect every future session.

---

## Known gotchas when extending hooks

**`git add` inside a pre-commit hook fails on Git 2.39+**

Git 2.39+ holds the index lock for the entire duration of the pre-commit hook. Any
`git add` call inside the hook (or scripts it invokes) fails with:

```
fatal: Unable to create '.git/index.lock': File exists.
Another git process seems to be running in this repository
```

Use `git update-index --add <file>` instead — it stages individual files without
acquiring the index lock and works correctly inside hooks on all Git versions.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| Installer checkout is on a feature branch | Review the branch and switch to the intended stable branch before updating it. |
| `settings.json` has duplicate hook entries | Remove duplicates manually; each event should have exactly one entry |
| `$RIG_DIR/VERSION` still shows old version after installer | Update manually: `echo "X.Y.Z" > $RIG_DIR/VERSION` then fix manifest hash |
| A Rig-owned file was skipped as customized | Review the diff and use the installer's guided update or copy from `"$INSTALLER_SRC/templates/project/<path>"` after confirming the destination. |
| Global CLAUDE.md was overwritten with placeholders | Restore from `.rig-backup/` and re-apply surgical edits |
| The upgrade completed but you want it undone | `bin/rig upgrade rollback --last --dry-run`, review the plan, then `bin/rig upgrade rollback --id <rollback-id> --confirm <rollback-id>`. Restores only what that upgrade changed |
| Rollback refuses a file as "edited since the upgrade" | Working as intended — something changed it after the upgrade and rollback will not discard that. Resolve the file yourself, then re-run |
| Rollback exits `3` | Some paths were refused. Nothing went wrong, but the upgrade is not fully reversed — read `refused[]` in `--json`. Exit `0` means fully undone, `70` means a restore actually failed |
| `--dry-run` and `--confirm` together is rejected | Deliberate. They are mutually exclusive so the belt-and-braces invocation can never be the destructive one |
| Rollback says "no upgrade reports found" | Either the project predates durable reports, or the run changed nothing so no report was written. A first install never writes one — there is no earlier state to return to |
| Every file refuses with a base-resolution reason | Fetch the relevant release tags in the installer checkout and re-run; this is not a genuine content conflict. |
| An upgrade was *interrupted* (killed, disk full, permission error) | Use `install.sh --recover`, not rollback. Recovery restores an in-flight transaction; rollback undoes a completed one |

---

## Choosing an installer checkout

Set `RIG_INSTALLER_SRC` to the repository root whose templates you intend to install. If the current repository contains both `install.sh` and `<repo>/templates/project/`, it can serve as the installer source. Check its branch and version before proceeding.

---

## Agent-driven upgrade contract (`--strategy agent-plan` / `--strategy agent-upgrade`)

> These two `--strategy` values are non-interactive-only: they are accepted by `install.sh --strategy <value>`
> but never offered as a numbered choice in the interactive "What are you
> doing?" menu, so an interactive human user can never land in agent mode by
> accident.

### When to use these instead of `--strategy upgrade`

Use `--strategy agent-plan` when a calling agent or script needs a
machine-readable, read-only preview of what an upgrade would do before
deciding whether to run it — for example inside the `rig-self-upgrade` survey phase
(see `<repo>/templates/project/.claude/commands/rig-self-upgrade.md`, section 1c-bis).

Use `--strategy agent-upgrade` when a calling agent or script wants to apply
the same safe/convergeable actions `--strategy upgrade` already applies (file
creation, unmodified-file updates, `settings.json` smart-merge, obsolete-hook
retirement), but needs a single JSON result document instead of parsing
human-oriented stdout text, and needs a reliable, distinct exit code that
means "something needs a human" rather than "crashed" or "bad flag."

Both modes run the same artifact discovery/classification as `--strategy
upgrade` — there is one classification code path in `install.sh`, shared by all
three strategies. Convergence is a property of the upgrade path itself, not of
agent mode: `--strategy upgrade` runs exactly the same guarded merge for a
customized Rig-owned file. Agent mode is an *output contract* (one JSON
document, exit `3` when anything needs review), never a different merge
strategy. Convergence is also **partial** in every mode — see "Conflict modes
and partial convergence" below.

### `agent-plan` — read-only preflight

```bash
install.sh --project-only --target "$(pwd)" --tracking repo --strategy agent-plan
```

- Performs **zero writes** to the target (or the global layer, if the global
  layer is also selected). No file is created, modified, deleted, backed up,
  or has its mode changed. No manifest entry, transaction journal, or
  target-state file is written.
- Prints exactly one JSON document on stdout (see schema below) and exits.
- Exit code `0` when `status` is `"success"`. Exit code `3` when `status` is
  `"refused"` (see below). A different exit code means a genuine fatal error
  unrelated to conflicts (for example, the target directory does not exist) —
  the same class of error that would make plain `--strategy upgrade` exit `1`
  today.

### `agent-upgrade` — apply guarded convergence

```bash
install.sh --project-only --target "$(pwd)" --tracking repo --strategy agent-upgrade
```

- Applies the safe file operations `--strategy upgrade` already applies
  non-interactively: creates missing tracked files, updates files whose
  installed hash still matches the manifest baseline, smart-merges
  `.claude/settings.json`, and retires obsolete Rig-owned artifacts (for
  example the legacy `session-end.sh` hook merged into `stop.sh`).
- Attempts guarded convergence for customized Rig-owned files before reporting
  them as manual-review conflicts.
- Never prompts, even if stdin happens to be a TTY.
- Never silently overwrites a customized file. A customized file is updated
  only when the merge preserves local edits; every non-conflicting incoming
  hunk is applied, and a conflicting hunk is resolved per the conflict mode
  (default `ours`, see below). A partial result is applied and reported, never
  silently accepted as a clean convergence.
- Prints the same JSON schema as `agent-plan` (with `"mode":"apply"`) and
  uses the same exit codes (`0` success, `3` refused).
- Writes a durable upgrade report and adds `report_path` and `rollback_id` to
  the JSON (see below).
- Adds `conflict_reports` and `conflict_report_dir` when convergence wrote
  per-artifact conflict reports (see "Conflict reports" below).

### Conflict modes and partial convergence

A file is no longer all-or-nothing. When a trusted base exists and the
line-level merge reports conflicts, the installer still writes the merged
file: **every non-conflicting upstream hunk is applied**, and each conflicting
hunk is resolved by `--conflicts`:

| Mode | Non-interactive | Behaviour on a conflicting hunk |
|---|---|---|
| `ours` (default) | yes | keep your side of that block |
| `markers` | yes | write diff3 markers (`<<<<<<< yours` / `||||||| base` / `=======` / `>>>>>>> incoming`) so you can resolve in place |
| `ask` | no | prompt once per conflicting block with base/yours/incoming: keep mine, take upstream, or markers. With stdin not a tty it falls back to `ours` and says so |

`--conflicts` is accepted by `install.sh` for `--strategy upgrade`,
`agent-plan`, and `agent-upgrade`. The default is `ours` in every mode;
`ask` is opt-in and never prompts without a terminal. Agent mode is an output
contract, not a merge strategy: it runs the same partial merge, reports it as
`classification: "converged-partial"`, and exits `3` because review is still
required.

Structured documents (JSON, TOML, frontmatter key blocks) merge partially too:
every non-conflicting key is applied, and a conflicting key keeps your value
(the `ours` default) or is prompted per key with `ask`.
`markers` is not a meaningful syntax for a key/value document, so it is
treated as `ours` with a `fallback` note. Each conflicting key is reported by
name (`conflict_keys`) and in the conflict report. Formatting is preserved
where the format allows it: JSON is re-emitted as indented JSON, and TOML
tables and frontmatter blocks are patched line-by-line so comments and blank
lines survive. A TOML block whose keys span multiple lines (such as
`.gitleaks.toml`'s `[allowlist]` regex array) remains atomic: on a conflict it
keeps your whole block and is reported. A structured file is refused whole
only when a side cannot be parsed, or when no trusted base exists; it is never
refused merely because one key conflicts.

A file is skipped as `customized` only when no partial merge is possible at
all: no provable historical base, an unavailable merge helper, or a
structured document that cannot be parsed.

### Conflict reports

Each run that has anything to report writes one bounded JSON file per artifact
under `$RIG_DIR/upgrade-conflicts/<timestamp>_<pid>/`. `$RIG_DIR` is the
project's `.rig` directory for repo/local tracking and the external Rig
directory for stealth/external tracking, exactly as for upgrade reports:

- repo/local tracking: `$RIG_DIR/upgrade-conflicts/`
- stealth/external tracking: `$RIG_DIR/upgrade-conflicts/`

Each file records the path, the outcome kind (`text-partial`,
`structured-partial`, `rename-carried-partial`, or `refused`), the effective
mode and any fallback, the true conflict count, and up to 50 conflicts with
base/yours/incoming snippets (400 characters each, `"truncated": true` beyond
that) plus the merged-output line ranges. A rerun writes a new directory;
earlier reports are never overwritten. The directory is gitignored in
repo-tracked projects and named in the upgrade summary.

### Rename carry-forward

When a renamed Rig-owned artifact is retired and the user's copy at the old path
is customized, the installer merges old base → user's old file → the newly
installed template at the new path, with the same conflict modes and the same
partial rule. The old file is preserved untouched. The customization therefore
lands on the live path instead of being left only on the retired one; the old
path is reported as `carried-forward` rather than as a manual-review skip.

The base for this merge is the template at the version the project was on when
the upgrade started (`$RIG_DIR/VERSION` before the bump), falling back to the
nearest earlier release where the old name still existed. A per-entry manifest
baseline can be several releases stale; anchoring to it would turn every
command rename introduced since into an add/add conflict resolved `ours`, and
the newly installed skill would keep the old names.

The successor's manifest baseline stays the rendered template, never the merged
bytes, so the customization remains detectable as a customization. The carry
happens **once**: the manifest records the exact old-file content that was
carried, and a later run over the same content does nothing — no merge, no
second report, no review. If you edit the preserved old file again, the next
upgrade carries that new content too. Because the baseline is still the
template, deleting the preserved old file once you have reviewed the successor
is safe and needs no review: nothing overwrites your merged copy, and the
recorded carry makes the missing old path expected rather than stale. A
replacement that Rig did not install is reported as `replacement-missing` —
never as a type/symlink conflict.

A rename the built-in table does not name is matched by template provenance,
not by guessing: when a retired Rig-owned path has a customized copy and its
recorded baseline is byte-identical, after placeholder rendering, to exactly one
installed template, that template is its successor and the same carry applies.
Two byte-identical candidates, or none, are refused loudly — the old file and
its customization are preserved, and the summary names the path (and every
candidate when ambiguous). A rename that also rewrote the body has no provable
successor and is reported the same way; add a row to the rename table (or a
versioned migration) for that case.

### Trusted merge bases

Guarded convergence needs to know which side actually changed a customized
file, which means it needs the file's original content — not just its hash.
For ordinary convergence the base is recovered **by content, not by version
number**: the installer takes the baseline SHA256 the manifest recorded and
finds the template revision that reproduces it exactly, checking the
installer's checked-out templates first and then its release tags. A base is
accepted only on exact hash equality, so it is proven rather than assumed.
Rename carry-forward is the deliberate exception described above: it anchors
to the installed version's template because the recorded baseline is often
older than the content on disk.

Two consequences worth knowing:

- Projects tracked only in the **legacy flat manifest** — which records a hash
  and nothing else, with no `base_revision` — converge fine. The recorded hash
  is all the resolver needs.
- The installer source must be a git checkout whose **release tags are
  reachable**. In a shallow clone with no tags, only the currently checked-out
  template can serve as a base; anything older refuses with that reason rather
  than guessing. `git -C <installer-source> fetch --tags` restores full
  coverage.

When a base is proven, Markdown prose bodies and unstructured files merge
line-level, so edits to different parts of the same file combine cleanly.
Overlapping edits to the same region are resolved per `--conflicts` (see
"Conflict modes and partial convergence") and reported as a partial merge,
hunk by hunk; they no longer discard the rest of the file's upstream changes.

### Durable upgrade reports

Every completed upgrade-family mutation writes one report:

- repo/local tracking: `$RIG_DIR/upgrade-reports/YYYYMMDD_HHMMSS_PID.json`
- stealth/external tracking: `$RIG_DIR/upgrade-reports/YYYYMMDD_HHMMSS_PID.json`

`agent-plan` writes **no** report — it is a zero-write classification pass.

The report is a rollback contract rather than an audit log. Per changed path it
records the operation, the storage root and relative path, before/after hash,
mode and type, and either a backup path or an explicit `absent_before`.
Alongside that it records the rollback id, version before/after, backup root,
preflight snapshot, and a snapshot of the manifest pair and `$RIG_DIR/VERSION` as
they stood before the run.

The operations actually emitted are `created`, `modified`, and `deleted`. The
schema reserves `mode-only` and `manifest-only` for changes that alter nothing
but a file's mode or its manifest entry; nothing emits them today, so do not
rely on their presence.

The report JSON itself records paths and metadata only — never file contents,
and never the recovery journal. It is written `0600`. Note that the pre-run
manifest pair and `$RIG_DIR/VERSION` *are* copied verbatim into a sibling
`YYYYMMDD_HHMMSS_PID.metadata/` directory next to the report, because rollback has
to restore them; that directory is mode `0700`.

### Undoing a completed upgrade

```bash
bin/rig upgrade rollback --last --dry-run
bin/rig upgrade rollback --id <rollback-id> --dry-run
bin/rig upgrade rollback --id <rollback-id> --confirm <rollback-id>
```

Rollback restores only the paths the selected report records as changed — never
the whole preflight snapshot, which would also revert unrelated work done
since. It verifies each path still matches the report's recorded after-state
before touching it, and refuses:

- any path edited since the upgrade (your later work is never discarded);
- any destination that is now a symlink, a directory, or the wrong type;
- any path that would escape its storage root, or cross a symlinked parent;
- any change whose backup is missing or no longer matches the recorded
  pre-state.

It restores the manifest pair and `$RIG_DIR/VERSION` alongside the files — but only
when every path succeeded. Reverting the bookkeeping while some file stayed at
its post-upgrade content would claim a state the tree is not in, and every later
upgrade would then misclassify files as customized. It writes its own durable
rollback report either way.

Exit codes: `0` fully undone, `3` some paths refused (nothing went wrong, but
the upgrade is not fully reversed), `70` a restore actually failed. `3` matches
the agent-mode refusal contract above, so a caller can tell "undone" from
"declined" without parsing the JSON.

> `install.sh --recover` is a different operation: it restores an **interrupted**
> transaction from `.rig-backup/.in-progress`. Rollback undoes a **completed**
> run. Use recovery for a run that died partway; use rollback for a run that
> finished and that you have decided against.

### Refusal semantics and exit code 3

If classification would place **any** file in the customized-skip or
conflict-skip bucket — anything the current interactive `--strategy upgrade`
would leave for manual review — both `agent-plan` and `agent-upgrade` set
`status` to `"refused"` in the JSON output and exit with code `3`. This is
intentional: The Rig's policy is to never silently accept a stale customized
artifact as converged. A run with zero customized or conflicting files exits
`0` with `status: "success"`, whether or not anything was actually updated.

Exit code `3` is dedicated to this contract and does not collide with the two
exit codes `install.sh` already uses elsewhere:

| Exit code | Meaning |
|---|---|
| `0` | Success (interactive/non-interactive strategies), or agent mode with `status: "success"` |
| `1` | General fatal error (used throughout `install.sh`) |
| `2` | Malformed or missing project/global target metadata (`--strategy`/`--global-agent`/`--project-agent` parsing) |
| `3` | Agent mode only: `status: "refused"` — at least one artifact needs manual review |

### JSON schema

```json
{
  "schema_version": 1,
  "mode": "plan | apply",
  "status": "success | refused | error",
  "summary": {
    "updated": 0,
    "merged": 0,
    "removed_obsolete": 0,
    "skipped_customized": 0,
    "skipped_conflict": 0,
    "skipped_untracked": 0,
    "stale": 0
  },
  "artifacts": [
    {
      "path": "relative/path/from/target/root",
      "classification": "up-to-date | unmodified-since-install | settings-mergeable | obsolete | moved-project-reference | user-owned-untracked | customized | conflict",
      "action": "none | update | merge | remove | rewrite | skip",
      "reason": "human-readable explanation of the classification"
    }
  ],
  "conflicts": [
    {
      "path": "relative/path/from/target/root",
      "reason": "human-readable explanation",
      "repair_guidance": "concrete next step for a human or a follow-up agent run"
    }
  ],
  "report_path": "absolute path to this run's durable report (project or global)",
  "rollback_id": "identifier to pass to bin/rig upgrade rollback; add --global when report_path is a global report"
}
```

`report_path` names either the project report under `$RIG_DIR/upgrade-reports/`
(top-level `target`, `tracking`, `metadata`, and `changes[]`) or, when the
project layer wrote none and a global report exists, the global report under
`$HOME/.rig/upgrade-reports/` (top-level `"layer": "global"`,
`origin_project`, `provider_selection`, `roots.claude`/`roots.codex`,
`coverage`, and `changes[]`). The two report schemas are distinct and not
interchangeable:

- Project report:
  `bin/rig upgrade rollback --id <rollback_id> --dry-run`, then
  `bin/rig upgrade rollback --id <rollback_id> --confirm <rollback_id>`.
- Global report:
  `bin/rig upgrade rollback --global --id <rollback_id> --dry-run`, then
  `bin/rig upgrade rollback --global --id <rollback_id> --confirm <rollback_id>`.
  Only the latest global report is eligible.

`report_path` and `rollback_id` appear only when a report was written (a real
mutation or global migration), so `agent-plan` output never carries them and
their absence means "no rollback candidate", not an error. Their presence adds
no extra stdout narration — the document is still exactly one machine-readable
JSON object.

- `summary` mirrors the same `UPGRADE_*_COUNT` bookkeeping the human-oriented
  `--strategy upgrade` summary already prints (`Updated:`, `Merged:`,
  `Removed obsolete:`, `Skipped customized:`, `Skipped conflicts:`,
  `Skipped untracked user-owned:`, `Stale/missing tracked artifacts:`).
- `artifacts` contains one entry per file the classification logic actually
  evaluated (every file that contributes to `summary`, plus files found to
  already be up to date). It does not enumerate files outside that
  classification path (for example stealth git-hook installation or Husky
  initialization) — those are not part of the `UPGRADE_*_COUNT` contract
  today and are outside the scope of this preview.
- `conflicts` is non-empty only when `status` is `"refused"`, and contains
  exactly the artifacts whose `classification` is `"customized"` or
  `"conflict"`.
- `status: "error"` is reserved for a future lane; a genuine fatal error in
  the current implementation exits before any JSON is printed, the same way
  a fatal error in plain `--strategy upgrade` does today.

### Example: a clean plan (`status: "success"`)

```json
{"schema_version":1,"mode":"plan","status":"success","summary":{"updated":0,"merged":1,"removed_obsolete":0,"skipped_customized":0,"skipped_conflict":0,"skipped_untracked":0,"stale":0},"artifacts":[{"path":".claude/hooks/pre-tool.sh","classification":"up-to-date","action":"none","reason":"already matches the incoming Rig version; no action needed"},{"path":".claude/settings.json","classification":"settings-mergeable","action":"merge","reason":"settings.json merged (smart-merge) with the incoming Rig version"}],"conflicts":[]}
```

### Example: a refused result (`status: "refused"`, exit 3)

```json
{"schema_version":1,"mode":"apply","status":"refused","summary":{"updated":1,"merged":1,"removed_obsolete":0,"skipped_customized":1,"skipped_conflict":0,"skipped_untracked":0,"stale":0},"artifacts":[{"path":".claude/commands/rig-status.md","classification":"unmodified-since-install","action":"update","reason":"template file updated to the incoming Rig version"},{"path":".claude/settings.json","classification":"settings-mergeable","action":"merge","reason":"settings.json merged (smart-merge) with the incoming Rig version"},{"path":"CLAUDE.md","classification":"customized","action":"skip","reason":"local content differs from the recorded Rig baseline (customized)"}],"conflicts":[{"path":"CLAUDE.md","reason":"local content differs from the recorded Rig baseline (customized)","repair_guidance":"Resolve manually and re-run, or restore the file from .rig-backup/ and accept the incoming template on the next upgrade."}]}
```

In this example, `agent-upgrade` still updated `.claude/commands/rig-status.md`
and merged `.claude/settings.json` — the safe/convergeable actions — while
leaving `CLAUDE.md` completely untouched and reporting it in `conflicts`
with concrete repair guidance. The overall run still exits `3` because at
least one file was left for manual review.

### Structure-aware/three-way convergence (`converged` / `converged-partial`)

Customized files with known structured formats can use a guarded merge step.
The installer runs a real merge step for every customized file under
`--strategy upgrade`, `agent-plan`, and `agent-upgrade` (it is part of the
upgrade path itself, not an agent-mode extra). When a customized file would
otherwise fall into the `skipped-customized` bucket, the file's extension and
path first route it to one of four narrowly-scoped merge helpers under
`installer/`:

| File pattern | Helper |
|---|---|
| `*.json` (except `settings.json`, which is always smart-merged elsewhere and never reaches this path) | `merge-json.py` — key-level three-way merge |
| `*.toml` | `merge-toml.py` — section/key-aware merge |
| `.claude/commands/*.md`, `.claude/agents/*.md`, `$RIG_DIR/processes/*.md` | `merge-frontmatter-markdown.py` — structural frontmatter merge; whole-side-wins body when only one side changed, explicit conflict when both changed |
| everything else | `merge-text3way.py` — plain-text fallback; whole-file rules first, then a line-level three-way merge when a trusted base is available |

A trusted base **is** supplied: `attempt_convergence_merge()` resolves one via
`installer/resolve-historical-base.py` and passes `--base` to every helper
above. With it, Markdown prose bodies and unstructured text merge line-level
through `git merge-file`, so edits to different parts of the same file combine
cleanly and only genuinely overlapping edits conflict.

When no base can be *proven* — see "Trusted merge bases" above — the helpers
run without `--base` and fall back to the conservative rule: a key or line that
differs between the customized file and the incoming template is reported as a
conflict rather than guessed. A refusal in that state usually means the
installer source has no reachable release tags, not that the file genuinely
conflicts; the refusal reason says which.

A successful merge is recorded as a new `converged` classification instead of
forcing a refusal:

```json
{"path":"relative/path","classification":"converged","action":"merge","reason":"local customization preserved while incorporating conflict-free incoming Rig changes via structure-aware or three-way merge"}
```

When some hunks overlap, the merge is still written: the non-conflicting
upstream hunks are applied and each overlapping hunk is resolved by
`--conflicts` (`ours` keeps your side, `markers` writes diff3 markers, `ask`
prompts per block on a terminal). That outcome is `converged-partial`:

```json
{"path":"relative/path","classification":"converged-partial","action":"merge","reason":"partial merge applied: every non-conflicting incoming Rig change landed, and each conflicting block was resolved per --conflicts"}
```

It appears in `conflicts[]` (with per-hunk `details`) and keeps exit `3`,
because the resolved blocks still need review. `conflict_reports` maps the path
to its bounded report file.

A file stays `skipped-customized` only when no partial merge is possible — no
provable base, an unavailable helper, or a structured document that cannot be
parsed. A parseable structured conflict is applied partially, and its
conflicting keys are named through `conflict_keys` and `details`, so even the
refusal case is never a silent skip:

```json
{"path":"relative/path","reason":"local content differs from the recorded Rig baseline (customized)","repair_guidance":"Resolve manually and re-run, or restore the file from .rig-backup/ and accept the incoming template on the next upgrade.","details":["settings.timeout","hooks.pre-commit"]}
```

The `summary` object gains `converged` and `converged_partial` counts alongside
the fields already documented above.

### Stale-manifest categories for every tracking layout

Before this support was added, external and stealth manifests (which mix ordinary
project-rooted paths with `$RIG_DIR/…` paths that were relocated to the external
Rig directory) resolved every tracked entry against a single root, which made
stale-manifest auditing either falsely flag every `$RIG_DIR/…` entry or make
every other entry unreachable — so the audit was skipped entirely for those
two layouts. It now resolves each entry against the correct root (project
root for ordinary paths, the external Rig directory for `$RIG_DIR/…` paths) and
reports four disjoint categories instead of a single flat "missing" list:

| Category | Meaning | Auto-repaired by `--repair-stale`? |
|---|---|---|
| `missing` | The tracked path no longer exists at all | Yes — the only category this is ever true for, because removing the manifest entry doesn't touch a filesystem path that isn't there |
| `wrong-type` | The path exists, but its type (file vs. directory) no longer matches what the manifest recorded | No — always requires manual review |
| `dangling-symlink` | The path is a symlink whose target no longer exists | No — always requires manual review |
| `unexpected-symlink` | The path is now a symlink where the manifest recorded a non-symlink type | No — always requires manual review |

The three non-`missing` categories are never auto-repaired, on purpose:
silently rewriting the manifest for a path whose real-world state doesn't
match what was recorded would be exactly the kind of silent
accept-as-converged behavior the installer's safety policy forbids. In agent
mode, any unrepaired stale entry (not just `wrong-type`/symlink findings —
a `missing` entry left unrepaired because `--repair-stale` wasn't passed
counts too) now also drives `status: "refused"`/exit `3`, the same as a
customized or conflicting file.

### Complete transaction/backup coverage for direct-writer mutations

Several install/upgrade code paths mutate a destination file in place rather
than copying a template through `copy_file()` — settings-merge writes,
`.rigpath`, `$RIG_DIR/VERSION`, install-target state metadata, `.codex/config.toml`,
and `[PLACEHOLDER]` substitutions. Before this lane, none of those call sites
invoked `backup_file()` themselves, so a run interrupted between two of them
had nothing recorded to roll back to. They now route through
`upgrade_prepare_mutation()`, which journals and backs up an existing
regular-file destination before the caller is allowed to mutate it — the
same transaction machinery `copy_file()`'s own upgrade path already used, so
`--recover` restores these mutations identically to any other tracked write.

### Safe `.git/hooks/` lifecycle in stealth mode

Stealth-mode `.git/hooks/` writes previously bypassed the manifest and
backup system entirely (a plain `cp` over whatever was already there). They
are now manifest-tracked and customization-aware, using the same
missing/unmodified/customized states as every other Rig-owned artifact: a
hook with no manifest entry, a hash mismatch against its manifest entry, or a
symlink destination is treated as customized or foreign, never silently
overwritten — under every install strategy, not only `upgrade`. In ordinary
interactive/non-interactive (non-agent) runs the hook is still always
installed, but a customized one is backed up first. In `agent-upgrade` mode
(`AGENT_MODE=apply`), a customized hook is never overwritten — it is refused
and reported in `conflicts[]` via the existing `skipped-customized`
classification, exactly like any other customized artifact.

### Post-upgrade verification: `bin/rig doctor` gates

Post-upgrade verification runs through the installed project's `bin/rig doctor`. `install.sh` and direct `agent-upgrade` runs do not invoke it. The `rig-self-upgrade` command runs `bin/rig doctor --json` after project-layer upgrades and surfaces gate failures. When invoking the installer directly, run `bin/rig doctor --json` afterward to check the installed project.

| Gate | Verifies | Reports "skipped" (not "failed") when |
|---|---|---|
| `manifest_provenance` | Every `.rig-manifest.json` entry's `owner`/`source`/`generator`/`provider`/`type` is within its known vocabulary (delegates to `installer/validate-manifest-provenance.py`). Reported only where that script is present | No manifest metadata file exists |
| `stealth_status` | No Rig-generated artifact is tracked by git or visible-and-unignored in a stealth/external install (delegates to `installer/audit-stealth.py`). Reported only where that script is present | The project isn't a stealth/external install, or the git directory can't be classified (e.g. a linked worktree) |
| `manifest_mode_hash` | Every Rig-owned artifact's file mode and content hash still match the manifest (catches hand-edits made outside the installer) | No manifest metadata file exists |
| `stale_manifest_entries` | No manifest entry points at a path that no longer exists on disk at all | No manifest metadata file exists |
| `idempotence` | Not verified live — `doctor` is read-only and has no safe way to mutate/roll back a real project tree from inside itself. This check appears only when its supporting validation tool is available | Always, where reported; it never "fails" on its own |

Some checks depend on validation tools that are not included in every project
install. When those tools are absent, `doctor` omits the associated checks;
that is expected and does not indicate a failed upgrade.

### Repair guidance by finding

**Stealth `tracked_leak` / `untracked_leak` (from `stealth_status` or a
direct `installer/audit-stealth.py` run):** run the repair tool from the
installer checkout (it never ships into the project itself):
`python3 "$INSTALLER_SRC/installer/repair-stealth.py" <target>`. Set
`INSTALLER_SRC` as described in Step 1. It appends any missing
pattern to `.git/info/exclude` for artifacts classified as a leak — additive
only, never rewrites or removes an existing exclude line, never touches the
git index. A `tracked_leak` (a Rig-generated file that was actually
committed) is reported in the tool's `still_tracked` list but is **not**
fixed automatically, because an exclude pattern has no effect on a path git
already tracks — untrack it explicitly with `git rm --cached <path>`, review
the resulting diff, then commit.

**Stale manifest entry reported as `wrong-type`, `dangling-symlink`, or
`unexpected-symlink`:** manual review required, always — see "Stale-manifest
categories" above for why these three are never auto-repaired. Inspect the
path, determine whether it's a deliberate local change or accidental drift,
and either restore the expected type or correct the manifest entry before
re-running the upgrade.

**`agent-plan`/`agent-upgrade` exits `3` with `status: "refused"`:** every
safe/convergeable action was already applied, including every conflict-free
structure-aware merge support could apply — only the
files listed in `conflicts[]` are still untouched. For each one, either
resolve it manually (reconcile the customization with the incoming change,
or restore from `.rig-backup/` and re-run to accept the incoming template)
or re-run with a strategy that explicitly accepts the incoming version for
that file (interactive `--strategy upgrade` will prompt per file). Re-running
`agent-upgrade` unchanged against the same unresolved conflict refuses again
by design — that is not a bug to retry around. The `rig-self-upgrade` command's
Phase 2b-agent presents each `conflicts[]` entry (`path`/`reason`/`repair_guidance`)
automatically when running in `agent` mode — see
`<repo>/templates/project/.claude/commands/rig-self-upgrade.md`, section 2b-agent.

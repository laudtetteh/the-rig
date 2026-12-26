# Command: /rig-self-upgrade

Upgrades The Rig in this project to the latest version available in the installer source.

Handles all known upgrade scenarios: repo, local, external, and stealth tracking; user-modified
files; global layer; VERSION staleness; and settings.json deduplication. Each phase is
gated — survey before touching anything, confirm before committing.

For consolidated operator guidance on strategy defaults, report and backup
locations, conflict resolution, recovery, rollback, and exit codes, consult
`$INSTALLER_SRC/docs/upgrade-runbook.md` in the refreshed installer source. The
repository's `$INSTALLER_SRC/docs/upgrade-reproducibility-matrix.md` defines
the validation cases; it is a CI specification, not a per-project procedure.

> **Global-first bootstrap:** when a global Rig command is available, prefer it.
> A project-installed `/rig-self-upgrade` can be older than the incoming release it is
> about to install. Before running project-layer upgrade steps, refresh the
> configured installer checkout (set `RIG_INSTALLER_SRC` when it is outside the
> current repository), then read and follow the command at
> `$INSTALLER_SRC/templates/project/.claude/commands/rig-self-upgrade.md`. Treat this
> project file as a shim once the refreshed installer-source command is loaded.

> **RIG_DIR resolution (stealth/external mode):** Resolve `$RIG_DIR/` before every
> project-scope step. `--version` and `--scope=global` must still work when no
> project checkout is available; in those modes, skip project-only probes if
> `git rev-parse --show-toplevel` fails. Pre-v1.30 targets lack `bin/rig-path.py`;
> the inline helper uses it only when it is a regular non-symlink file and
> otherwise applies the same one-line `.rigpath` rules with traversal and
> control-character refusals.
>
> ```bash
> # Resolve $RIG_DIR like bin/rig-path.py. Prefer the installed helper only when
> # it is a regular non-symlink file; pre-v1.30 targets lack it.
> _rig_resolve_dir() {
>   local root="$1" helper="" pointer="" out=""
>   helper="$root/bin/rig-path.py"
>   if [[ -f "$helper" && ! -L "$helper" ]]; then
>     python3 "$helper" "$root" || return $?
>     return 0
>   fi
>   pointer="$root/.rigpath"
>   if [[ ! -e "$pointer" && ! -L "$pointer" ]]; then
>     printf '%s\n' "$root/.rig"
>     return 0
>   fi
>   if [[ -L "$pointer" || ! -f "$pointer" ]]; then
>     printf '.rigpath must be a regular file\n' >&2
>     return 3
>   fi
>   if ! out=$(python3 - "$pointer" "$root" <<'PY'
> import pathlib, sys
> pointer, root = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]).resolve()
> try:
>     lines = pointer.read_text(encoding="utf-8").splitlines()
> except (OSError, UnicodeError):
>     lines = []
> if len(lines) != 1 or not lines[0]:
>     print(".rigpath must contain one nonempty path", file=sys.stderr)
>     raise SystemExit(3)
> value = lines[0]
> if any(ord(ch) < 32 or 127 <= ord(ch) < 160 for ch in value):
>     print(".rigpath contains a control character", file=sys.stderr)
>     raise SystemExit(3)
> path = pathlib.Path(value)
> if ".." in path.parts:
>     print(".rigpath must not contain a traversal component", file=sys.stderr)
>     raise SystemExit(3)
> print(path if path.is_absolute() else root / path)
> PY
>   ); then
>     return 3
>   fi
>   printf '%s\n' "$out"
> }
>
> REPO=$(git rev-parse --show-toplevel)
> if [[ -e "$REPO/.rigpath" || -L "$REPO/.rigpath" ]]; then
>   # First line only, CR/LF stripped -- never strip interior spaces, or a
>   # path such as ".../projects/my app" silently becomes ".../projects/myapp".
>   RIG_DIR=$(_rig_resolve_dir "$REPO") || exit 1
> else
>   RIG_DIR="$REPO/.rig"
> fi
> ```

---

## Flags

```
/rig-self-upgrade                  # default: upgrade project layer, then offer applicable global layer
/rig-self-upgrade --version        # print versions only — no upgrade triggered
/rig-self-upgrade --scope=project  # upgrade project layer only (skip Phase 4 global)
/rig-self-upgrade --scope=global   # upgrade global layer only (skip Phases 1–3 project)
/rig-self-upgrade --scope=both     # select both layers; confirm global changes in Phase 4
/rig-self-upgrade --mode=agent     # skip the Phase 2 mode prompt: force guarded convergence (install.sh --strategy agent-upgrade)
/rig-self-upgrade --mode=classic   # skip the Phase 2 mode prompt: force the conservative installer (install.sh --strategy upgrade)
```

Before invoking the installer, resolve and confirm agent targets independently
for every selected layer. Project targets accept `claude`, `codex`, `opencode`,
`both`, `all`, `none`, or a comma-separated set of distinct providers. Legacy
`both` means Claude Code plus Codex; `all` means Claude Code, Codex, and OpenCode.
Canonical global targets are `claude`, `codex`, `both`, or `none`; the installer
also accepts `claude,codex` and normalizes it to `both`. OpenCode has no Rig global
layer, so never pass it in `--global-agent`. Pass chosen values as
`--global-agent VALUE` and `--project-agent VALUE` for their respective layers.
When the user does not request a change, omit the selector so the installer can
reuse its versioned install-target metadata. Never delete integration files when
an agent is deselected. For agent-driven/noninteractive execution, ask the user
for any unresolved choice before invoking the installer, then run the same
command through `--preflight --json` and stop on a nonzero result.

### `--version` flag (early exit)

If the user passes `--version`, skip all phases and print version info only:

```bash
# Resolve $RIG_DIR like bin/rig-path.py. Prefer the installed helper only when
# it is a regular non-symlink file; pre-v1.30 targets lack it.
_rig_resolve_dir() {
  local root="$1" helper="" pointer="" out=""
  helper="$root/bin/rig-path.py"
  if [[ -f "$helper" && ! -L "$helper" ]]; then
    python3 "$helper" "$root" || return $?
    return 0
  fi
  pointer="$root/.rigpath"
  if [[ ! -e "$pointer" && ! -L "$pointer" ]]; then
    printf '%s\n' "$root/.rig"
    return 0
  fi
  if [[ -L "$pointer" || ! -f "$pointer" ]]; then
    printf '.rigpath must be a regular file\n' >&2
    return 3
  fi
  if ! out=$(python3 - "$pointer" "$root" <<'PY'
import pathlib, sys
pointer, root = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]).resolve()
try:
    lines = pointer.read_text(encoding="utf-8").splitlines()
except (OSError, UnicodeError):
    lines = []
if len(lines) != 1 or not lines[0]:
    print(".rigpath must contain one nonempty path", file=sys.stderr)
    raise SystemExit(3)
value = lines[0]
if any(ord(ch) < 32 or 127 <= ord(ch) < 160 for ch in value):
    print(".rigpath contains a control character", file=sys.stderr)
    raise SystemExit(3)
path = pathlib.Path(value)
if ".." in path.parts:
    print(".rigpath must not contain a traversal component", file=sys.stderr)
    raise SystemExit(3)
print(path if path.is_absolute() else root / path)
PY
  ); then
    return 3
  fi
  printf '%s\n' "$out"
}

if REPO=$(git rev-parse --show-toplevel 2>/dev/null); then
  if [[ -e "$REPO/.rigpath" || -L "$REPO/.rigpath" ]]; then
    RIG_DIR=$(_rig_resolve_dir "$REPO") || exit 1
  else
    RIG_DIR="$REPO/.rig"
  fi
else
  REPO=""
  RIG_DIR=""
fi

# Project installed version
if [[ -n "$RIG_DIR" ]]; then
  PROJECT_VERSION=$(cat "$RIG_DIR/VERSION" 2>/dev/null || echo "not installed")
  PROJECT_TS=$(stat -f "%Sm" -t "%Y-%m-%d %H:%M" "$RIG_DIR/VERSION" 2>/dev/null \
    || stat -c "%y" "$RIG_DIR/VERSION" 2>/dev/null | cut -d' ' -f1-2 | cut -c1-16 \
    || echo "unknown")
else
  PROJECT_VERSION="not in project"
  PROJECT_TS="n/a"
fi

# Provider configuration roots (#706/#852). Resolve exactly as install.sh does:
# CLAUDE_CONFIG_DIR relocates the Claude global layer, CODEX_HOME the Codex one;
# unset keeps the historical location. Every global path below uses these, so a
# relocated install is measured where the provider actually reads.
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_DIR:-}"
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_ROOT%/}"
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_ROOT:-$HOME/.claude}"
CODEX_GLOBAL_ROOT="${CODEX_HOME:-}"
CODEX_GLOBAL_ROOT="${CODEX_GLOBAL_ROOT%/}"
CODEX_GLOBAL_ROOT="${CODEX_GLOBAL_ROOT:-$HOME/.agents}"

# The global layer is per provider (#904). The version below checks each installed
# provider independently: a Codex-only machine has a real layer at
# $CODEX_GLOBAL_ROOT even when the Claude manifest does not exist, and one
# combined verdict used to deny it. The global layer does not install a VERSION
# file. The resolved root's .rig-global-manifest is the installed-artifact
# provenance source, and its JSON sidecar (.rig-global-manifest.json, written by
# write_manifest_metadata()) carries the version. The text manifest itself
# records only SHA256 lines and its header carries no version, so it must never
# be parsed as JSON (#865).

# _rig_global_version MANIFEST SIDECAR -- print the layer version, "unknown" when
# the layer exists but carries no readable version, or "not installed" when
# neither file exists. A present layer whose sidecar is missing or corrupt
# reports "unknown"; only a genuinely absent layer says "not installed".
# Prefer last_run_version (the installer that last converged the layer) so a
# no-op upgrade reports its own version even though no artifact was rewritten.
# Older sidecars without that field fall back to the numerically newest
# per-entry version -- never lexicographic, which would rank 1.9.0 above 1.10.0.
_rig_global_version() {
  python3 - "$1" "$2" <<'PY' 2>/dev/null || echo "unknown"
import json, os, sys
manifest, sidecar = sys.argv[1], sys.argv[2]

def version_key(value):
    parts = []
    for token in str(value).split("."):
        digits = "".join(ch for ch in token if ch.isdigit())
        parts.append(int(digits) if digits else 0)
    return (parts, str(value))

version = None
try:
    with open(sidecar) as fh:
        data = json.load(fh)
    if isinstance(data, dict):
        last_run = data.get("last_run_version")
        if isinstance(last_run, str) and last_run.strip() and last_run.strip() != "unknown":
            version = last_run.strip()
        else:
            entries = data.get("entries", {})
            if isinstance(entries, dict):
                candidates = [
                    entry.get("base_revision") or entry.get("installer_version")
                    for entry in entries.values()
                    if isinstance(entry, dict)
                    and (entry.get("base_revision") or entry.get("installer_version"))
                ]
                if candidates:
                    version = max(candidates, key=version_key)
except (OSError, ValueError, AttributeError):
    pass
if version:
    print(version)
elif os.path.exists(manifest) or os.path.exists(sidecar):
    print("unknown")
else:
    print("not installed")
PY
}

# _rig_global_ts MANIFEST SIDECAR -- print the layer's last-modified stamp as
# exactly one line. The BSD form must be gated on its exit status, not on
# whether it printed: GNU stat reads "%Sm" as an operand, prints filesystem
# info for the real path, and still exits non-zero, so a plain `||` fallback
# would append a second stamp line (#904).
_rig_global_ts() {
  local source="$1" ts=""
  [[ -f "$source" ]] || source="$2"
  if ts=$(stat -f "%Sm" -t "%Y-%m-%d %H:%M" "$source" 2>/dev/null); then
    :
  else
    ts=$(stat -c "%y" "$source" 2>/dev/null | cut -d' ' -f1-2 | cut -c1-16) || ts=""
  fi
  printf '%s\n' "${ts:-unknown}"
}

# Claude global layer.
GLOBAL_MANIFEST="$CLAUDE_CONFIG_ROOT/.rig-global-manifest"
GLOBAL_MANIFEST_JSON="$GLOBAL_MANIFEST.json"
# A relocated root may still hold only the legacy manifest until the next
# upgrade rewrites it. Report that layer's provenance instead of "not installed".
GLOBAL_MANIFEST_LEGACY=false
if [[ ! -f "$GLOBAL_MANIFEST" && ! -f "$GLOBAL_MANIFEST_JSON" \
      && -n "${CLAUDE_CONFIG_DIR:-}" \
      && ( -f "$HOME/.claude/.rig-global-manifest" || -f "$HOME/.claude/.rig-global-manifest.json" ) ]]; then
  GLOBAL_MANIFEST="$HOME/.claude/.rig-global-manifest"
  GLOBAL_MANIFEST_JSON="$GLOBAL_MANIFEST.json"
  GLOBAL_MANIFEST_LEGACY=true
fi
GLOBAL_LAYER_VERSION=$(_rig_global_version "$GLOBAL_MANIFEST" "$GLOBAL_MANIFEST_JSON")
GLOBAL_LAYER_TS=$(_rig_global_ts "$GLOBAL_MANIFEST" "$GLOBAL_MANIFEST_JSON")

# Codex global layer, resolved the same way: CODEX_HOME relocates it and the
# legacy ~/.agents manifest is still reported when a relocated root is empty.
CODEX_GLOBAL_MANIFEST="$CODEX_GLOBAL_ROOT/.rig-global-manifest"
CODEX_GLOBAL_MANIFEST_JSON="$CODEX_GLOBAL_MANIFEST.json"
CODEX_GLOBAL_MANIFEST_LEGACY=false
if [[ ! -f "$CODEX_GLOBAL_MANIFEST" && ! -f "$CODEX_GLOBAL_MANIFEST_JSON" \
      && -n "${CODEX_HOME:-}" \
      && ( -f "$HOME/.agents/.rig-global-manifest" || -f "$HOME/.agents/.rig-global-manifest.json" ) ]]; then
  CODEX_GLOBAL_MANIFEST="$HOME/.agents/.rig-global-manifest"
  CODEX_GLOBAL_MANIFEST_JSON="$CODEX_GLOBAL_MANIFEST.json"
  CODEX_GLOBAL_MANIFEST_LEGACY=true
fi
CODEX_GLOBAL_LAYER_VERSION=$(_rig_global_version "$CODEX_GLOBAL_MANIFEST" "$CODEX_GLOBAL_MANIFEST_JSON")
CODEX_GLOBAL_LAYER_TS=$(_rig_global_ts "$CODEX_GLOBAL_MANIFEST" "$CODEX_GLOBAL_MANIFEST_JSON")

# "not installed" is the only state that means the provider has no layer at all;
# "unknown" still proves the layer exists. Report one line per installed
# provider -- never collapse the two into a single verdict. Claude alone keeps
# the historical single line byte for byte.
CLAUDE_GLOBAL_INSTALLED=false
[[ "$GLOBAL_LAYER_VERSION" == "not installed" ]] || CLAUDE_GLOBAL_INSTALLED=true
CODEX_GLOBAL_INSTALLED=false
[[ "$CODEX_GLOBAL_LAYER_VERSION" == "not installed" ]] || CODEX_GLOBAL_INSTALLED=true
if [[ "$CLAUDE_GLOBAL_INSTALLED" == true && "$CODEX_GLOBAL_INSTALLED" == true ]]; then
  GLOBAL_LAYER_REPORT="Global installed layer (claude): $GLOBAL_LAYER_VERSION   (manifest: $GLOBAL_LAYER_TS)
Global installed layer (codex):  $CODEX_GLOBAL_LAYER_VERSION   (manifest: $CODEX_GLOBAL_LAYER_TS)"
elif [[ "$CLAUDE_GLOBAL_INSTALLED" == true ]]; then
  GLOBAL_LAYER_REPORT="Global installed layer:         $GLOBAL_LAYER_VERSION   (manifest: $GLOBAL_LAYER_TS)"
elif [[ "$CODEX_GLOBAL_INSTALLED" == true ]]; then
  GLOBAL_LAYER_REPORT="Global installed layer (codex):  $CODEX_GLOBAL_LAYER_VERSION   (manifest: $CODEX_GLOBAL_LAYER_TS)"
else
  GLOBAL_LAYER_REPORT="Global installed layer:         not installed (manifest: unknown)"
fi

# Configured installer checkout version. This supplies future upgrades; it
# does not prove which version is already installed globally.
INSTALLER_CHECKOUT="${RIG_INSTALLER_SRC:-}"
if [[ -z "$INSTALLER_CHECKOUT" && -n "$REPO" && -f "$REPO/install.sh" && -d "$REPO/templates/project" ]]; then
  INSTALLER_CHECKOUT="$REPO"
fi
if [[ -n "$INSTALLER_CHECKOUT" && -f "$INSTALLER_CHECKOUT/install.sh" ]]; then
  INSTALLER_VERSION=$(cat "$INSTALLER_CHECKOUT/VERSION" 2>/dev/null || echo "unknown")
  INSTALLER_TS=$(stat -f "%Sm" -t "%Y-%m-%d %H:%M" "$INSTALLER_CHECKOUT/VERSION" 2>/dev/null \
    || stat -c "%y" "$INSTALLER_CHECKOUT/VERSION" 2>/dev/null | cut -d' ' -f1-2 | cut -c1-16 \
    || echo "unknown")
  INSTALLER_BRANCH=$(git -C "$INSTALLER_CHECKOUT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
  if git -C "$INSTALLER_CHECKOUT" diff --quiet --ignore-submodules -- 2>/dev/null \
    && git -C "$INSTALLER_CHECKOUT" diff --cached --quiet --ignore-submodules -- 2>/dev/null; then
    INSTALLER_DIRTY="clean"
  else
    INSTALLER_DIRTY="dirty"
  fi
else
  INSTALLER_CHECKOUT="not configured"
  INSTALLER_VERSION="not configured"
  INSTALLER_TS="unknown"
  INSTALLER_BRANCH="unknown"
  INSTALLER_DIRTY="unknown"
fi

# Latest GitHub release (requires gh CLI; graceful fallback if unavailable)
GITHUB_VERSION=""
GITHUB_DATE=""
if command -v gh >/dev/null 2>&1; then
  _gh_json=$(gh release view --repo [UPSTREAM_REPO] --json tagName,publishedAt 2>/dev/null || true)
  if [[ -n "$_gh_json" ]]; then
    GITHUB_VERSION=$(echo "$_gh_json" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['tagName'])" 2>/dev/null || true)
    GITHUB_DATE=$(echo "$_gh_json" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['publishedAt'][:10])" 2>/dev/null || true)
  fi
fi

# Installed agent target metadata (agent support, not just VERSION files)
if [[ -n "$RIG_DIR" ]]; then
  PROJECT_TARGETS_FILE="$RIG_DIR/install-targets.json"
  PROJECT_AGENTS=$(python3 - "$PROJECT_TARGETS_FILE" <<'PY' 2>/dev/null || echo "unknown"
import json, sys
with open(sys.argv[1]) as fh:
    print(",".join(json.load(fh).get("agents", [])) or "none")
PY
)
else
  PROJECT_TARGETS_FILE=""
  PROJECT_AGENTS="not in project"
fi
GLOBAL_TARGETS_FILE="$HOME/.rig/install-targets.json"
GLOBAL_AGENTS=$(python3 - "$GLOBAL_TARGETS_FILE" <<'PY' 2>/dev/null || echo "unknown"
import json, sys
with open(sys.argv[1]) as fh:
    print(",".join(json.load(fh).get("agents", [])) or "none")
PY
)

CODEX_INFRA_STATUS="not selected"
if [[ -n "$REPO" && ",$PROJECT_AGENTS," == *",codex,"* ]]; then
  missing_codex=()
  [[ -f "$REPO/.codex/hooks.json" ]] || missing_codex+=(".codex/hooks.json")
  [[ -x "$REPO/.codex/hooks/rig-adapter.sh" ]] || missing_codex+=(".codex/hooks/rig-adapter.sh executable")
  [[ -f "$REPO/.codex/config.toml" ]] || missing_codex+=(".codex/config.toml")
  [[ -d "$REPO/.agents/skills" ]] || missing_codex+=(".agents/skills")
  if [[ "${#missing_codex[@]}" -eq 0 ]]; then
    CODEX_INFRA_STATUS="complete"
  else
    CODEX_INFRA_STATUS="missing: ${missing_codex[*]}"
  fi
fi

if [[ "${GLOBAL_MANIFEST_LEGACY:-false}" == true ]]; then
  echo "⚠️ Global manifest is only at $GLOBAL_MANIFEST; the next upgrade writes it to $CLAUDE_CONFIG_ROOT/.rig-global-manifest."
fi
if [[ "${CODEX_GLOBAL_MANIFEST_LEGACY:-false}" == true ]]; then
  echo "⚠️ Codex global manifest is only at $CODEX_GLOBAL_MANIFEST; the next upgrade writes it to $CODEX_GLOBAL_ROOT/.rig-global-manifest."
fi
```

Output:

> ```
> Rig version info
> ─────────────────────────────────────────
> Project ($RIG_DIR/VERSION):         1.16.0   (last modified: 2026-05-18 11:41)
> Global installed layer:         1.16.0   (manifest: 2026-05-18 10:50)
> Preferred installer checkout:   $INSTALLER_VERSION ($INSTALLER_CHECKOUT, branch: $INSTALLER_BRANCH, state: $INSTALLER_DIRTY, last modified: $INSTALLER_TS)
> Latest GitHub release:          v1.16.0  (published: 2026-05-18)
> Project agent targets:          claude,codex
> Global agent targets:           claude
> Codex project infrastructure:   complete
> ```

The `Global installed layer` line comes from `$GLOBAL_LAYER_REPORT`: print it
verbatim, because it holds one line per provider that actually has a layer.

- **Claude only** — unchanged, exactly the line above.
- **Codex only** — the layer is reported, never denied:
  ```
  Global installed layer (codex):  1.33.0   (manifest: 2026-05-18 10:50)
  ```
- **Both** — one line per provider:
  ```
  Global installed layer (claude): 1.16.0   (manifest: 2026-05-18 10:50)
  Global installed layer (codex):  1.33.0   (manifest: 2026-05-18 10:50)
  ```
- **Neither** — `Global installed layer:         not installed (manifest: unknown)`.

A provider with no layer is omitted when the other provider has one; do not add a
"not installed" line for it, and never collapse the two global layers (Claude and
Codex) into one verdict. OpenCode has no Rig global layer to report.
A layer whose sidecar is missing or corrupt reports `unknown` for that provider
only, leaving the other provider's line untouched. Relocated roots
(`CLAUDE_CONFIG_DIR`, `CODEX_HOME`) and the legacy `~/.claude` / `~/.agents`
fallback are applied per provider by the block above.

If `GITHUB_VERSION` is empty (gh not available or network failed), print instead:
> ```
> Latest GitHub release:          (unavailable — gh not found or no network)
> ```

After printing the version and target lines, apply these checks in order:

1. For **each installed provider** (Claude when `$CLAUDE_GLOBAL_INSTALLED` is
   true, Codex when `$CODEX_GLOBAL_INSTALLED` is true), if `$PROJECT_VERSION` is
   not `not in project` and that provider's layer version differs, warn for that
   provider only. A provider with no layer is never compared.
   > "⚠️ Project is at `$PROJECT_VERSION` but global installed layer is at `$GLOBAL_LAYER_VERSION`. Run `/rig-self-upgrade` to sync."
   >
   > "⚠️ Project is at `$PROJECT_VERSION` but the Codex global installed layer is at `$CODEX_GLOBAL_LAYER_VERSION`. Run `/rig-self-upgrade` to sync."

2. If an installer checkout is configured and its version differs from `$GITHUB_VERSION`
   (compare after stripping a leading `v`):
   > "⚠️ Installer checkout is at `$INSTALLER_VERSION` but latest release is `$GITHUB_VERSION`.
   > Update the selected checkout, then re-run `/rig-self-upgrade --version`."

3. If `$PROJECT_VERSION` is not `not in project`, and a GitHub version was
   retrieved and it differs from `$PROJECT_VERSION` (compare after stripping a
   leading `v` from `$GITHUB_VERSION`):
   > "⚠️ A newer release is available: `$GITHUB_VERSION`. Set `RIG_INSTALLER_SRC` to the checkout you intend to use, then run `/rig-self-upgrade`."

4. If `CODEX_THREAD_ID` is set, `$PROJECT_AGENTS` is not `not in project`, and
   `$PROJECT_AGENTS` does not include `codex`:
   > "⚠️ This is a Codex session, but the project target metadata is `$PROJECT_AGENTS`.
   > Run `/rig-self-upgrade --scope=project --mode=agent` or install with `--project-agent both` to retrofit Codex project support."

5. If `CODEX_THREAD_ID` is set, `$PROJECT_AGENTS` is not `not in project`, and
   `$CODEX_INFRA_STATUS` is not `complete`:
   > "⚠️ Codex project support is incomplete: `$CODEX_INFRA_STATUS`.
   > Run `/rig-self-upgrade --scope=project --mode=agent`, then verify with `bin/rig doctor --json`."

6. If `CODEX_THREAD_ID` is set, `$REPO` is not empty, and `bin/rig session
   resolve --json` reports `reason: not_found`:
   > "⚠️ Current Codex thread is not bound to Rig session memory.
   > After the project target is converged, run: `bin/rig session retrofit --agent codex --from-env --source resume --json`."

7. If all versions and target surfaces are in sync: say nothing extra.

Then stop — do not proceed to Phase 0.

### `--scope` flag

Read the scope flag before Phase 0. The effective default depends on the layers
this install can actually use, resolved at the start of Phase 0 (0f) and again
in Phase 4:

- the project targets Claude or Codex **and** a global manifest exists under
  the resolved provider root (`CLAUDE_CONFIG_DIR`, default `~/.claude`, for
  Claude; `CODEX_HOME`, default `~/.agents`, for Codex) → the default is `both`;
- otherwise (an OpenCode-only project, no global layer installed, a
  project-only install, or `--global-agent none`) → the default is project
  scope, and a global upgrade must be requested explicitly with
  `--scope=global`.

- `--scope=project`: set `SKIP_GLOBAL=true`. Phase 4 is skipped entirely.
- `--scope=global`: set `SKIP_PROJECT=true`. Project checkout and `$RIG_DIR`
  are optional. Skip Phase 0 project session checks plus Phases 1, 2, and 3;
  resolve the installer source, then jump directly to Phase 4.
- `--scope=both`: explicitly select both layers (no skip); Phase 4 still asks
  before changing whichever global layers exist.

For `--scope=project` and `--scope=both`, these flags do not suppress the Phase
0 session state check — always run 0a first. For `--scope=global`, do not read
project memory flags or `$RIG_DIR`; a global-only invocation must work outside a
Git project.

### `--mode` flag

Read the mode flag before Phase 0. It selects how Phase 2 (2-mode below) applies
the project-layer upgrade, and short-circuits the interactive mode prompt in
2-mode when present.

- `--mode=agent`: set `UPGRADE_MODE=agent` — Phase 2 runs `install.sh --strategy
  agent-upgrade` (guarded convergence).
- `--mode=classic`: set `UPGRADE_MODE=classic` — Phase 2 runs `install.sh
  --strategy upgrade` (the original per-file interactive review flow), unchanged
  from before agent-driven convergence existed.
- Neither flag passed: `UPGRADE_MODE` is unset here; 2-mode asks the user (or
  applies the non-interactive default) once Phase 2 is reached.

`--mode` has no effect when `--scope=global` skips Phase 2 entirely.

---

## Phase 0 — Pre-flight

Skip Phase 0 entirely when `SKIP_PROJECT=true` from `--scope=global`. Resolve
the installer source using Phase 0c, then continue directly to Phase 4.

### 0a — Session state

Check for housekeeping flags through the shared marker-state contract before
touching anything:

```bash
STATUS_JSON=$("$REPO/bin/rig" session obligation status --json 2>/dev/null || true)
STATUS_JSON="$STATUS_JSON" python3 - <<'PY'
import json, os
try:
    data = json.loads(os.environ["STATUS_JSON"])
except Exception:
    raise SystemExit(0)
wrap = (data.get("wrap") or {}).get("classification")
post = data.get("post_merge") or {}
if wrap in ("current", "legacy"):
    print("wrap-needed")
if wrap == "project":
    print("project-reminder")
if post.get("pending") is True:
    print("post-merge-pending")
PY
```

- On `wrap-needed` (classification `current` or `legacy`): say "⚠️ A previous session ended without `/rig-session-end`. Run `/rig-session-end`
  first to avoid losing state — or say 'skip wrap' to proceed anyway." Wait for the user.
- On `project-reminder` (classification `project`): report only a non-blocking project reminder that unscoped PROGRESS entries still need expansion; do not claim the previous session failed to wrap.
- On `post-merge-pending` (`post_merge.pending` true): say "⚠️ A merge landed since last `/rig-post-merge`. Run
  `/rig-post-merge` first — or say 'skip post-merge' to proceed anyway." Wait for the user.
- Other-anchor-only wrap markers are not attributed to this session and produce no missing-wrap warning.
- If no line is printed: proceed silently.

### 0b — Record current version

```bash
CURRENT_VERSION=$(cat "$RIG_DIR/VERSION" 2>/dev/null || echo "unknown")
echo "Current Rig version: $CURRENT_VERSION"
```

### 0c — Locate installer source

Check in order:

```bash
# Use an explicit installer checkout when configured.
if [[ -n "${RIG_INSTALLER_SRC:-}" ]]; then
  if [[ -f "$RIG_INSTALLER_SRC/install.sh" && -d "$RIG_INSTALLER_SRC/templates/project" ]]; then
    INSTALLER_SRC="$RIG_INSTALLER_SRC"
  else
    echo "❌ RIG_INSTALLER_SRC must point to a checkout containing install.sh and templates/project/."
    # Stop and ask the user to provide a valid path
  fi

# The current repository can be the installer source when it contains its files.
elif [[ -n "$REPO" && -f "$REPO/install.sh" && -d "$REPO/templates/project" ]]; then
  INSTALLER_SRC="$REPO"

else
  echo "❌ Cannot locate installer source."
  echo "   Set RIG_INSTALLER_SRC to a checkout containing install.sh and templates/project/."
  # Stop and ask the user to provide the path
fi

if [[ -n "${INSTALLER_SRC:-}" ]]; then
  echo "Installer source: $INSTALLER_SRC"
fi
```

If no installer is found, stop and tell the user. Do not guess or invent a path.

### 0d — Branch check (non-dev mode only)

If `$INSTALLER_SRC` is NOT `$REPO` (i.e. using an external installer source):

```bash
INSTALLER_BRANCH=$(git -C "$INSTALLER_SRC" branch --show-current 2>/dev/null || echo "")
INSTALLER_VERSION=$(cat "$INSTALLER_SRC/VERSION" 2>/dev/null || echo "unknown")
```

- If `$INSTALLER_BRANCH` is empty (detached HEAD or not a git repo): warn and ask whether
  to continue.
- If `$INSTALLER_BRANCH` is not `main`: say exactly —
  > "⚠️ Installer source is on branch '`$INSTALLER_BRANCH`', not `main`.
  > Upgrading from a non-stable branch may install unreviewed changes.
  > Switch with: `git -C "$INSTALLER_SRC" checkout main && git -C "$INSTALLER_SRC" pull --ff-only origin main`
  > Proceed anyway?" 
  Wait for the user's response.
- If `$INSTALLER_BRANCH == main`: proceed.

Record the outcome as `INSTALLER_ON_MAIN=true` when `$INSTALLER_BRANCH` is
`main`, and `INSTALLER_ON_MAIN=false` when the user chose to proceed on another
branch or a detached HEAD. Phase 1a reads it so it never pulls `main` into a
non-`main` installer branch.

Report what version will be installed:
> "Upgrading: **$CURRENT_VERSION → $INSTALLER_VERSION**"

### 0e — CLAUDE.md path sanity check

Detect whether `CLAUDE.md` contains paths that belong to a different tracking mode.
This can happen when an upgrade was run with the wrong tracking flag, writing stealth
absolute paths into a repo-tracked project's `CLAUDE.md`.

This check needs to know the tracking mode, but Phase 1c (the phase that
normally computes `$TRACKING`) hasn't run yet at Phase 0e — detect it locally
here instead of assuming a variable set by a later phase:

```bash
# Resolve $RIG_DIR like bin/rig-path.py. Prefer the installed helper only when
# it is a regular non-symlink file; pre-v1.30 targets lack it.
_rig_resolve_dir() {
  local root="$1" helper="" pointer="" out=""
  helper="$root/bin/rig-path.py"
  if [[ -f "$helper" && ! -L "$helper" ]]; then
    python3 "$helper" "$root" || return $?
    return 0
  fi
  pointer="$root/.rigpath"
  if [[ ! -e "$pointer" && ! -L "$pointer" ]]; then
    printf '%s\n' "$root/.rig"
    return 0
  fi
  if [[ -L "$pointer" || ! -f "$pointer" ]]; then
    printf '.rigpath must be a regular file\n' >&2
    return 3
  fi
  if ! out=$(python3 - "$pointer" "$root" <<'PY'
import pathlib, sys
pointer, root = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]).resolve()
try:
    lines = pointer.read_text(encoding="utf-8").splitlines()
except (OSError, UnicodeError):
    lines = []
if len(lines) != 1 or not lines[0]:
    print(".rigpath must contain one nonempty path", file=sys.stderr)
    raise SystemExit(3)
value = lines[0]
if any(ord(ch) < 32 or 127 <= ord(ch) < 160 for ch in value):
    print(".rigpath contains a control character", file=sys.stderr)
    raise SystemExit(3)
path = pathlib.Path(value)
if ".." in path.parts:
    print(".rigpath must not contain a traversal component", file=sys.stderr)
    raise SystemExit(3)
print(path if path.is_absolute() else root / path)
PY
  ); then
    return 3
  fi
  printf '%s\n' "$out"
}

CLAUDE_MD="$REPO/CLAUDE.md"
if [[ -f "$CLAUDE_MD" ]]; then
  # Local, self-contained tracking-mode detection (Phase 1c computes the
  # same value later for the rest of the command; duplicated here rather
  # than referenced forward, since Phase 0e always runs first). Mirrors
  # install.sh's own upgrade auto-detection: a .rigpath under
  # $HOME/.rig/projects/ is stealth, any other .rigpath is external; without
  # a .rigpath, a git-tracked .rig/ is repo and a .rig/ excluded via
  # .git/info/exclude or .gitignore is local. The exclude file is resolved
  # through git so a linked worktree (where .git is a file) still works.
  _git_exclude=$(git -C "$REPO" rev-parse --git-path info/exclude 2>/dev/null || echo ".git/info/exclude")
  [[ "$_git_exclude" == /* ]] || _git_exclude="$REPO/$_git_exclude"
  if [[ -e "$REPO/.rigpath" || -L "$REPO/.rigpath" ]]; then
    _rigpath_dir=$(_rig_resolve_dir "$REPO") || exit 1
    _rigpath_dir="${_rigpath_dir%$'\r'}"
    if [[ "$_rigpath_dir" == "$HOME/.rig/projects/"* ]]; then
      TRACKING="stealth"
    else
      TRACKING="external"
    fi
  elif [[ -n "$(git -C "$REPO" ls-files -- .rig/ 2>/dev/null)" ]]; then
    TRACKING="repo"
  elif grep -qF '.rig/' "$_git_exclude" 2>/dev/null \
       || grep -qF '.rig/' "$REPO/.gitignore" 2>/dev/null; then
    TRACKING="local"
  else
    TRACKING="repo"
  fi

  # Check for stealth-style absolute paths (e.g. /Users/name/.rig/projects/)
  STEALTH_PATHS=$(grep -E '/\.rig/projects/' "$CLAUDE_MD" 2>/dev/null || true)

  if [[ -n "$STEALTH_PATHS" && ( "$TRACKING" == "repo" || "$TRACKING" == "local" ) ]]; then
    echo "⚠️  Path mismatch in CLAUDE.md:"
    echo "   CLAUDE.md contains absolute stealth paths but this is a $TRACKING-tracked install (Rig state is at $REPO/.rig)."
    echo "   These paths point to a directory that likely does not exist:"
    echo "$STEALTH_PATHS" | head -5
    echo ""
    echo "   This causes the agent to fail silently when Bash is unavailable."
    echo "   Options:"
    echo "   [f] Fix — rewrite context-loading and @import paths to use repository-relative $REPO/.rig paths"
    echo "   [s] Skip — leave CLAUDE.md unchanged (mismatch persists)"
  fi
fi
```

If user chooses **[f]**: make the following substitutions in `$CLAUDE_MD`:

1. Replace the numbered context-loading list (lines starting with `1.`, `2.`, etc. that
   reference an absolute `$RIG_DIR/projects/*/memory/` path) with relative equivalents:
   - The existing Rig memory directory's `memory/CONTEXT_SNAPSHOT.md` → `$RIG_DIR/memory/CONTEXT_SNAPSHOT.md`
   - `memory/PROGRESS.md` → `$RIG_DIR/memory/PROGRESS.md`
   - `memory/ERRORS.md` → `$RIG_DIR/memory/ERRORS.md`
   - `memory/DECISIONS.md` → `$RIG_DIR/memory/DECISIONS.md`
   - `tasks/active/` → `$RIG_DIR/tasks/active/`
2. Replace imports that point into the old Rig rules directory with imports to the corresponding rules under the project's selected Rig tracking location.
3. Replace the "External $RIG_DIR/ note" block with the external-path context note from the
   current template.

Then confirm: "CLAUDE.md paths corrected to relative `$RIG_DIR/` references."

If user chooses **[s]**: note the skip and continue.

If CLAUDE.md does not exist, or tracking is not `repo` or `local`, or no stealth paths found: skip silently.

### 0f — Resolve provider layers

Resolve once, here, which layers this install actually has, and carry these
flags through every later phase. Never infer a provider from a directory that
merely exists: a deselected provider's files are preserved on purpose, so a
leftover `.claude/` proves nothing about the current target selection.

```bash
# rig-self-upgrade 0f: resolve provider layers from install-targets.json
PROJECT_TARGETS_FILE="$RIG_DIR/install-targets.json"
PROJECT_AGENTS=""
if [[ -f "$PROJECT_TARGETS_FILE" ]]; then
  if ! PROJECT_AGENTS=$(python3 - "$PROJECT_TARGETS_FILE" <<'PY' 2>/dev/null
import json, sys
with open(sys.argv[1]) as fh:
    print(",".join(json.load(fh).get("agents", [])))
PY
  ); then
    PROJECT_AGENTS="__invalid__"
  fi
else
  # Metadata predates agent targets: Claude was the only provider such an
  # install could have used. Never assume Codex or OpenCode the same way.
  PROJECT_AGENTS="claude"
  echo "Project targets: no install-targets.json — assuming Claude (pre-metadata install)."
fi
if [[ "$PROJECT_AGENTS" == "__invalid__" ]]; then
  echo "⚠️ $PROJECT_TARGETS_FILE could not be read — assuming Claude (pre-metadata install)."
  PROJECT_AGENTS="claude"
fi

CLAUDE_PROJECT=false
CODEX_PROJECT=false
OPENCODE_PROJECT=false
case ",$PROJECT_AGENTS," in *",claude,"*)   CLAUDE_PROJECT=true ;; esac
case ",$PROJECT_AGENTS," in *",codex,"*)    CODEX_PROJECT=true ;; esac
case ",$PROJECT_AGENTS," in *",opencode,"*) OPENCODE_PROJECT=true ;; esac

# A global layer is proven by its manifest, not by the target selection:
# install.sh writes the manifest under the resolved provider root
# (CLAUDE_CONFIG_DIR, default ~/.claude; CODEX_HOME, default ~/.agents).
# OpenCode has no Rig global layer, and a project-only or "--global-agent none"
# install has neither. Resolve the roots exactly as install.sh does (#706): a
# check that only looks at ~/.claude reports "none" for a working relocated
# install (#852).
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
  # The provider reads only $CLAUDE_CONFIG_ROOT, so a manifest solely at the
  # legacy root is a split install. Report the layer rather than "none"; the
  # refresh writes it to the resolved root.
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

# Names of the layers that actually exist. Every Phase 4 prompt and the Phase 5
# summary use these strings, so the command never advertises a layer the
# install does not have.
GLOBAL_LAYERS=""
if [[ "$CLAUDE_GLOBAL" == true ]]; then
  GLOBAL_LAYERS="Claude ($CLAUDE_CONFIG_ROOT/CLAUDE.md + $CLAUDE_CONFIG_ROOT/skills)"
fi
if [[ "$CODEX_GLOBAL" == true ]]; then
  GLOBAL_LAYERS="${GLOBAL_LAYERS:+$GLOBAL_LAYERS; }Codex ($CODEX_GLOBAL_ROOT/skills)"
fi
if [[ "$CLAUDE_GLOBAL_LEGACY" == true ]]; then
  echo "⚠️ Claude global manifest is only at ~/.claude/.rig-global-manifest; CLAUDE_CONFIG_DIR resolves to $CLAUDE_CONFIG_ROOT. The upgrade writes the layer to the resolved root."
fi
if [[ "$CODEX_GLOBAL_LEGACY" == true ]]; then
  echo "⚠️ Codex global manifest is only at ~/.agents/.rig-global-manifest; CODEX_HOME resolves to $CODEX_GLOBAL_ROOT. The upgrade writes the layer to the resolved root."
fi
PROJECT_LAYERS=""
if [[ "$CLAUDE_PROJECT" == true ]]; then PROJECT_LAYERS="Claude"; fi
if [[ "$CODEX_PROJECT" == true ]]; then
  PROJECT_LAYERS="${PROJECT_LAYERS:+$PROJECT_LAYERS, }Codex"
fi
if [[ "$OPENCODE_PROJECT" == true ]]; then
  PROJECT_LAYERS="${PROJECT_LAYERS:+$PROJECT_LAYERS, }OpenCode"
fi

echo "Project layers: ${PROJECT_LAYERS:-none} (targets: ${PROJECT_AGENTS:-none})"
echo "Global layers:  ${GLOBAL_LAYERS:-none}"
```

If the metadata is `__invalid__` and the user knows otherwise, ask which
providers the install has and set the flags by hand; do not guess.

---

## Phase 1 — Pull + Survey (read-only)

> **Scope gate:** If `SKIP_PROJECT=true` (from `--scope=global`), skip Phases 1, 2,
> and 3 entirely. Jump to Phase 4.

### 1a — Pull installer source to latest

If `$INSTALLER_SRC` is NOT `$REPO` and Phase 0d recorded `INSTALLER_ON_MAIN=true`:

```bash
# Always -C the installer checkout: a bare `git pull` here would run in the
# project and fast-forward the user's own branch instead.
if ! git -C "$INSTALLER_SRC" pull --ff-only origin main 2>&1; then
  echo "❌ Could not fast-forward $INSTALLER_SRC to origin/main."
fi
INSTALLER_VERSION=$(cat "$INSTALLER_SRC/VERSION" 2>/dev/null || echo "unknown")
echo "Installer now at: $INSTALLER_VERSION"
```

If the fast-forward fails, stop and report the output; do not upgrade from a
checkout that diverged from `origin/main` unless the user explicitly says to
proceed.

If the user chose in Phase 0d to proceed on a non-`main` branch or detached
HEAD (`INSTALLER_ON_MAIN=false`): skip the pull — pulling `main` into that
branch would merge unrelated history into it. Upgrade from the checkout as-is.

If `$INSTALLER_SRC` IS `$REPO`: skip — dev repo is already on the correct state.

### 1b — Breaking-change gate

Read `$INSTALLER_SRC/CHANGELOG.md` and extract all `### Changed — BREAKING` bullets
from sections newer than `$CURRENT_VERSION` (i.e., above the `## [$CURRENT_VERSION]`
header in the file). Sections are in descending order; stop collecting at
`## [$CURRENT_VERSION]`.

```bash
CHANGELOG="$INSTALLER_SRC/CHANGELOG.md"
```

If `$CHANGELOG` does not exist or `$CURRENT_VERSION` is `"unknown"`: skip silently and
continue to 1c.

Otherwise, collect the breaking-change bullets. If **no breaking changes** exist in
the range: say briefly —
> "No breaking changes since v$CURRENT_VERSION. Proceeding."

If **breaking changes exist**: display them in full, then say —
> "⚠️ Breaking changes since v$CURRENT_VERSION:
>
> [list of bullets, verbatim from CHANGELOG]
>
> Review the above before proceeding. Type **go** to continue the upgrade, or
> **cancel** to abort. No files will be modified until you confirm."

Wait for the user's response. If they say **cancel** (or anything other than
**go** / **yes** / **proceed** / **continue**): say "Upgrade cancelled. No files
were modified." and stop. Do not proceed to 1c.

### 1c — Detect tracking mode and key paths

Mirror install.sh's own tracking-mode rules exactly (install.sh decides by
the `.rigpath` target and by git state, never by whether `.husky/` exists):

| Mode | install.sh rule | `$RIG_DIR/` lives at | Git hooks |
|---|---|---|---|
| `stealth` | `.rigpath` points under `$HOME/.rig/projects/` | `.rigpath` target | `.git/hooks/` (manifest-managed by install.sh) |
| `external` | `.rigpath` points anywhere else | `.rigpath` target | `.husky/` (tracked) |
| `repo` | no `.rigpath`; `$RIG_DIR/` is git-tracked | `$REPO/.rig` | `.husky/` (tracked) |
| `local` | no `.rigpath`; `$RIG_DIR/` is in the git exclude file (`git rev-parse --git-path info/exclude`) or `.gitignore` | `$REPO/.rig` (excluded) | `.husky/` (tracked) |

```bash
# Resolve $RIG_DIR like bin/rig-path.py. Prefer the installed helper only when
# it is a regular non-symlink file; pre-v1.30 targets lack it.
_rig_resolve_dir() {
  local root="$1" helper="" pointer="" out=""
  helper="$root/bin/rig-path.py"
  if [[ -f "$helper" && ! -L "$helper" ]]; then
    python3 "$helper" "$root" || return $?
    return 0
  fi
  pointer="$root/.rigpath"
  if [[ ! -e "$pointer" && ! -L "$pointer" ]]; then
    printf '%s\n' "$root/.rig"
    return 0
  fi
  if [[ -L "$pointer" || ! -f "$pointer" ]]; then
    printf '.rigpath must be a regular file\n' >&2
    return 3
  fi
  if ! out=$(python3 - "$pointer" "$root" <<'PY'
import pathlib, sys
pointer, root = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]).resolve()
try:
    lines = pointer.read_text(encoding="utf-8").splitlines()
except (OSError, UnicodeError):
    lines = []
if len(lines) != 1 or not lines[0]:
    print(".rigpath must contain one nonempty path", file=sys.stderr)
    raise SystemExit(3)
value = lines[0]
if any(ord(ch) < 32 or 127 <= ord(ch) < 160 for ch in value):
    print(".rigpath contains a control character", file=sys.stderr)
    raise SystemExit(3)
path = pathlib.Path(value)
if ".." in path.parts:
    print(".rigpath must not contain a traversal component", file=sys.stderr)
    raise SystemExit(3)
print(path if path.is_absolute() else root / path)
PY
  ); then
    return 3
  fi
  printf '%s\n' "$out"
}

# Resolve the base remote through bin/rig base-remote when the target supports
# it (v1.35+). Pre-v1.35 targets exit 64 for the unknown subcommand; then parse
# git-remote: from CLAUDE.md with the same single-value grammar and fail closed
# on duplicate or invalid settings.
_rig_base_remote() {
  local root="$1" config="" value="" count="" status=0 output=""
  config="$root/CLAUDE.md"
  if [[ -f "$root/bin/rig" && -x "$root/bin/rig" ]]; then
    output=$("$root/bin/rig" base-remote 2>/dev/null) || status=$?
    if [[ "$status" -eq 0 ]]; then
      printf '%s\n' "$output"
      return 0
    fi
    if [[ "$status" -ne 64 ]]; then
      "$root/bin/rig" base-remote >/dev/null || true
      return "$status"
    fi
  fi
  if [[ ! -e "$config" && ! -L "$config" ]]; then
    value="origin"
  else
    if [[ ! -f "$config" ]]; then
      printf 'ERROR: %s must be a regular file\n' "$config" >&2
      return 2
    fi
    count="$(grep -c '^git-remote:' "$config" 2>/dev/null || true)"
    if [[ "${count:-0}" -gt 1 ]]; then
      printf 'ERROR: %s sets git-remote: more than once:\n' "$config" >&2
      grep -n '^git-remote:' "$config" >&2 || true
      return 2
    fi
    value="$(sed -n 's/^git-remote:[[:space:]]*//p' "$config" 2>/dev/null | head -1)"
    value="${value%"${value##*[![:space:]]}"}"
    case "$value" in
      \"*) value="${value#\"}"; value="${value%%\"*}" ;;
      \'*) value="${value#\'}"; value="${value%%\'*}" ;;
      *) value="${value%%#*}"; value="${value%"${value##*[![:space:]]}"}" ;;
    esac
    if [[ "$value" == *[[:space:]]* ]]; then
      printf "ERROR: invalid git-remote value '%s' in %s (one value expected)\n" "$value" "$config" >&2
      return 2
    fi
    value="${value:-origin}"
    case "$value" in
      -*|/*|*/|.*|*..*|*[!A-Za-z0-9._/-]*)
        printf "ERROR: invalid git-remote value '%s' in %s (use a git remote name)\n" "$value" "$config" >&2
        return 2
        ;;
    esac
  fi
  printf '%s\n' "$value"
}

# Tracking mode
# Read .rigpath's first line verbatim (CR/LF stripped only): interior spaces
# are part of the path, and passing a mangled path as --rig-dir would make
# install.sh write into the wrong directory and rewrite .rigpath.
# The git exclude file is resolved through git so linked worktrees work too.
GIT_EXCLUDE=$(git -C "$REPO" rev-parse --git-path info/exclude 2>/dev/null || echo ".git/info/exclude")
[[ "$GIT_EXCLUDE" == /* ]] || GIT_EXCLUDE="$REPO/$GIT_EXCLUDE"
if [[ -e "$REPO/.rigpath" || -L "$REPO/.rigpath" ]]; then
  RIG_DIR=$(_rig_resolve_dir "$REPO") || exit 1
  if [[ "$RIG_DIR" == "$HOME/.rig/projects/"* ]]; then
    TRACKING="stealth"
    HOOKS_DIR="$REPO/.git/hooks"
  else
    TRACKING="external"
    HOOKS_DIR="$REPO/.husky"
  fi
else
  RIG_DIR="$REPO/.rig"
  HOOKS_DIR="$REPO/.husky"
  if [[ -n "$(git -C "$REPO" ls-files -- .rig/ 2>/dev/null)" ]]; then
    TRACKING="repo"
  elif grep -qF '.rig/' "$GIT_EXCLUDE" 2>/dev/null \
       || grep -qF '.rig/' "$REPO/.gitignore" 2>/dev/null; then
    TRACKING="local"
  else
    TRACKING="repo"
  fi
fi

# install.sh requires --rig-dir for external tracking, and without it would
# default a stealth install to $HOME/.rig/projects/<project-name> instead of
# the directory .rigpath already points at -- always pass the resolved one.
TRACKING_ARGS=(--tracking "$TRACKING")
if [[ "$TRACKING" == "stealth" || "$TRACKING" == "external" ]]; then
  TRACKING_ARGS+=(--rig-dir "$RIG_DIR")
fi

TEMPLATES="$INSTALLER_SRC/templates/project"
# The repository slug is the other placeholder the installer renders. Reading
# it from the single source keeps this survey from reporting a pristine
# converted file as changed (#887). The survey pattern is assembled from two
# pieces because install.sh replaces every contiguous upstream-repo
# placeholder in this file; a literal one here would be rewritten into the slug.
UPSTREAM_REPO=$(grep -v '^[[:space:]]*#' "$INSTALLER_SRC/installer/upstream-repo.txt" 2>/dev/null \
  | grep -v '^[[:space:]]*$' | head -1)
UPSTREAM_SLOT_PATTERN='\[UPSTREAM_'
UPSTREAM_SLOT_PATTERN+='REPO\]'
# The base branch every workflow file is rendered with. Resolve it with the
# installer's own precedence (exactly one CLAUDE.md `base-branch:` line, then
# the configured git-remote's HEAD, then origin/HEAD, then main) and pass it
# explicitly to every install.sh call below, so an upgrade can never substitute
# a different branch.
# On duplicate lines BASE_BRANCH stays empty: `--base-branch ""` counts as no
# flag, so install.sh itself stops with its ambiguity error.
REMOTE=$(_rig_base_remote "$REPO") || exit 1
BASE_BRANCH_VALUES=$(sed -n 's/^base-branch:[[:space:]]*\([^[:space:]#][^[:space:]#]*\).*/\1/p' "$REPO/CLAUDE.md" 2>/dev/null |
  sed -e 's/^"\(..*\)"$/\1/' -e "s/^'\(..*\)'\$/\1/" || true)
BASE_BRANCH_COUNT=$(grep -c '^base-branch:' "$REPO/CLAUDE.md" 2>/dev/null || true)
BASE_BRANCH=""
if [[ "$BASE_BRANCH_COUNT" -gt 1 ]]; then
  echo "❌ $REPO/CLAUDE.md sets base-branch: more than once:"
  grep -n '^base-branch:' "$REPO/CLAUDE.md"
else
  BASE_BRANCH="$BASE_BRANCH_VALUES"
  if [[ -z "$BASE_BRANCH" || "$BASE_BRANCH" == "[BASE_BRANCH]" ]]; then
    BASE_BRANCH=$(git -C "$REPO" symbolic-ref --quiet "refs/remotes/$REMOTE/HEAD" 2>/dev/null | sed "s|^refs/remotes/$REMOTE/||" || true)
    if [[ -z "$BASE_BRANCH" && "$REMOTE" != "origin" ]]; then
      BASE_BRANCH=$(git -C "$REPO" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null | sed 's|^refs/remotes/origin/||' || true)
    fi
  fi
  BASE_BRANCH="${BASE_BRANCH:-main}"
fi
```

If this printed `❌ … more than once`, stop here: show the user the listed
lines and ask them to keep exactly one `base-branch:` line in `CLAUDE.md`
before re-running `/rig-self-upgrade`. Never pick one of the values yourself.

### 1c-bis — Structured plan via `install.sh --strategy agent-plan`

`install.sh` accepts `--strategy agent-plan`: a
read-only, non-interactive invocation that runs the exact same artifact
discovery/classification as `--strategy upgrade`, performs zero writes to the
target, and emits one JSON document on stdout describing every discovered
artifact and its classification/action/reason. This is available as a
structured, machine-readable alternative (or supplement) to the manual
per-file `_diff_tpl` survey in 1d/1e below — it can shortcut or cross-check
that survey for the file families install.sh itself tracks (everything
counted in the installer's `UPGRADE_*_COUNT` bookkeeping).

```bash
AGENT_PLAN_JSON=$(bash "$INSTALLER_SRC/install.sh" --project-only \
  --target "$REPO" "${TRACKING_ARGS[@]}" --base-branch "$BASE_BRANCH" \
  --strategy agent-plan)
AGENT_PLAN_STATUS=$?
```

`$AGENT_PLAN_STATUS` is `0` when `status` is `"success"` (no file needs manual
review) and `3` when `status` is `"refused"` (at least one customized or
conflicting file needs manual review — see the `conflicts` array in the JSON
for `path`/`reason`/`repair_guidance` per file). A dedicated exit code other
than `0`/`3` means a genuine fatal error unrelated to conflicts (e.g. a
missing target). Full schema and example documents are in
`$RIG_DIR/processes/UPGRADE_WORKFLOW.md`.

**Scope note — what this command actually wires today.** This survey step
(1c-bis) always runs `agent-plan` as a read-only preview, regardless of which
mode Phase 2 ends up using. What Phase 2 does with that preview depends on
`UPGRADE_MODE` (see 2-mode below):

- `UPGRADE_MODE=agent` (the recommended, and non-interactive default, mode):
  Phase 2 invokes `install.sh --strategy agent-upgrade` — the real guarded
  convergence engine, including the structure-aware/
  three-way merge for customized files with a known format. Phase 2b presents
  the JSON `status`/`conflicts[]` result directly; it does not re-ask the
  user to decide anything the engine already resolved. Phase 3 invokes
  `bin/rig doctor --json` and surfaces any gate failure before the command
  declares completion.
- `UPGRADE_MODE=classic`: Phase 2 invokes `install.sh --strategy upgrade` —
  the original choice-driven installer run, with the original manual
  `[a]ccept template` / `[k]eep yours` / `[s]how full file` decision per
  customized file in Phase 2b. Classic convergence is no weaker than agent
  mode: the same partial merge runs, and `--conflicts=ours|markers|ask`
  selects how a colliding hunk is resolved (default `ours`). Only a file with
  no possible partial merge (no provable base, or a structured document that
  cannot be parsed) reaches the manual prompt.

Both modes still route through the same artifact discovery/classification code
path in `install.sh`, and both run the same guarded merge. Agent mode differs
in its *output contract* — one JSON document and exit `3` when review is
required — never in the merge strategy. Convergence is partial in every mode:
non-conflicting upstream hunks are always applied, and a conflicting hunk is
resolved per `--conflicts` instead of skipping the file whole. See
`UPGRADE_WORKFLOW.md` → "Conflict modes and partial convergence" and
"Agent-driven upgrade contract" for the full JSON schema and exit-code table.

### 1d — Survey changed files

For each key Rig-owned file, compare the installed version to the template.
Render the same placeholders install.sh writes for that path: `[BASE_BRANCH]`,
`[REPO_ROOT]`, and the upstream-repository placeholder. Three command files
(`rig-self-feedback`, `rig-help`, `rig-self-upgrade`) receive only the repository slug —
their `[BASE_BRANCH]` text is documentation, not a template slot — so leave the
branch placeholder unrendered for them.

```bash
# The converted command files install with only the slug rendered (#887).
_tpl_renders_base() {
  case "${1##*/}" in
    rig-self-feedback.md|rig-help.md|rig-review-diff.md|rig-self-upgrade.md) return 1 ;;
  esac
  return 0
}

_diff_tpl() {
  local rel="$1" tpl_path="$2" installed_path="$3"
  if [[ ! -f "$tpl_path" ]]; then echo "NO_TEMPLATE: $rel"; return; fi
  if [[ ! -f "$installed_path" ]]; then echo "MISSING:     $rel"; return; fi
  local tmp; tmp=$(mktemp)
  if _tpl_renders_base "$rel"; then
    sed "s/\[BASE_BRANCH\]/${BASE_BRANCH}/g; s|\[REPO_ROOT\]|${REPO}|g; s|${UPSTREAM_SLOT_PATTERN}|${UPSTREAM_REPO}|g" "$tpl_path" > "$tmp"
  else
    # Slug only: install writes no [BASE_BRANCH] or [REPO_ROOT] into these.
    sed "s|${UPSTREAM_SLOT_PATTERN}|${UPSTREAM_REPO}|g" "$tpl_path" > "$tmp"
  fi
  if diff -q "$installed_path" "$tmp" >/dev/null 2>&1; then
    echo "up-to-date:  $rel"
  else
    echo "CHANGED:     $rel"
  fi
  rm -f "$tmp"
}
```

Survey these files (adjust paths based on `$TRACKING`):

**Claude hooks** — iterate the template directory so new hooks are never missed.
`subagent-start.sh` is opt-in (`--subagents`, or automatic when Codex is a
selected agent) — it is never installed by default, so treat a missing copy
of it as expected, not a real gap. Detect whether it was actually opted into
by checking whether it's already wired into `.claude/settings.json`'s
`SubagentStart` hook or referenced in `CLAUDE.md`, matching how install.sh's
own `agent-plan`/`agent-upgrade` classify it (see install.sh's
`INSTALL_SUBAGENTS` gate). This reconciles Phase 1d's own survey with Phase
1c-bis's `agent-plan` output, which already omits this file correctly when
not opted into — without this check, Phase 1d's raw survey would report a
false `MISSING` that agent-plan doesn't:
```bash
if [[ "${CLAUDE_PROJECT:-false}" != true ]]; then
  echo "=== Surveying Claude hooks: skipped (Claude is not a project target) ==="
else
  for tpl in "$TEMPLATES/.claude/hooks/"*.sh; do
    [[ -f "$tpl" ]] || continue
    f=$(basename "$tpl")
    if [[ "$f" == "subagent-start.sh" && ! -f "$REPO/.claude/hooks/$f" ]]; then
      if grep -Fq '"SubagentStart"' "$REPO/.claude/settings.json" 2>/dev/null || \
         grep -Fq 'subagent-start.sh' "$REPO/CLAUDE.md" 2>/dev/null; then
        : # was opted into but the hook file itself is missing -- a real gap, fall through
      else
        echo "skip (opt-in, not installed): .claude/hooks/$f"
        continue
      fi
    fi
    _diff_tpl ".claude/hooks/$f" "$tpl" "$REPO/.claude/hooks/$f"
  done
fi
```

**Claude commands** — iterate the template directory:
```bash
if [[ "${CLAUDE_PROJECT:-false}" != true ]]; then
  echo "=== Surveying Claude commands: skipped (Claude is not a project target) ==="
else
  for tpl in "$TEMPLATES/.claude/commands/"*.md; do
    [[ -f "$tpl" ]] || continue
    f=$(basename "$tpl")
    _diff_tpl ".claude/commands/$f" "$tpl" "$REPO/.claude/commands/$f"
  done
fi
```

**Git hooks** (location depends on tracking mode):
```bash
echo "=== Surveying git hooks (${TRACKING} mode) ==="
for f in pre-commit commit-msg post-commit post-merge filter-commit-message-inplace.sh; do
  if [[ "$TRACKING" == "stealth" ]]; then
    _diff_tpl ".husky/$f" "$TEMPLATES/.husky/$f" "$REPO/.git/hooks/$f"
  else
    _diff_tpl ".husky/$f" "$TEMPLATES/.husky/$f" "$REPO/.husky/$f"
  fi
done
```

**Process files** (location: `$RIG_DIR/processes/`):
```bash
echo "=== Surveying process files ==="
for tpl in "$TEMPLATES/.rig/processes/"*.md; do
  [[ -f "$tpl" ]] || continue
  f=$(basename "$tpl")
  _diff_tpl ".rig/processes/$f" "$tpl" "$RIG_DIR/processes/$f"
done
```

**Note on `[BASE_BRANCH]` diffs (applies to every survey above, both upgrade
modes):** `_diff_tpl` already substitutes `[BASE_BRANCH]` before comparing, but
this is a plain-text simulation of install.sh's own manifest/hash-based
classification (Phase 1c-bis's `agent-plan` output) — the two can disagree in
edge cases (confirmed live on `UPGRADE_WORKFLOW.md`: Phase 1d's own `_diff_tpl`
reported `CHANGED` purely from a `[BASE_BRANCH]` mismatch that `agent-plan`
correctly classified as `up-to-date`). If Phase 1d's survey and Phase 1c-bis's
`agent-plan` disagree on a file, **`agent-plan`'s classification is
authoritative** — it's install.sh's own real hash comparison, not a
reconstruction of it. Phase 1d's survey exists for quick human-readable
visibility only; don't block or re-litigate a decision based on it alone.
This was previously documented only in Phase 2b-classic's own "Note on
`[BASE_BRANCH]` diffs" (still accurate for that specific interactive-diff
context) — restated here so agent-mode users get the same guidance without
needing to fall back to classic mode to find it.

**Other tracked files**:
```bash
_diff_tpl ".rig/VERSION" "$TEMPLATES/.rig/VERSION" "$RIG_DIR/VERSION"
_diff_tpl ".gitleaks.toml" "$TEMPLATES/.gitleaks.toml" "$REPO/.gitleaks.toml"
```

### 1e — Check for user-modified Rig-owned files

Read the manifest to find files where the installed hash differs from the manifest hash.
These are files the user has edited since install — the installer will skip them.

```bash
MANIFEST="$RIG_DIR/memory/.rig-manifest"
if [[ -f "$MANIFEST" ]]; then
  while IFS= read -r line; do
    [[ "$line" =~ ^# ]] && continue; [[ -z "$line" ]] && continue
    manifest_hash=$(echo "$line" | awk '{print $(1)}')
    rel_path=$(echo "$line" | awk '{print $(2)}')
    # .rig/-prefixed entries live at the external $RIG_DIR in stealth/external
    # tracking, not $REPO/.rig/ -- resolving them as $REPO/$rel_path silently
    # skips every one of them (the -f check finds nothing there and the loop
    # just continues), undercounting real customizations. For repo/local
    # tracking $RIG_DIR already equals $REPO/.rig, so this resolves to the
    # same path either way.
    if [[ "$rel_path" == .rig/* ]]; then
      installed_path="$RIG_DIR/${rel_path#.rig/}"
    else
      installed_path="$REPO/$rel_path"
    fi
    [[ -f "$installed_path" ]] || continue
    if command -v sha256sum >/dev/null 2>&1; then
      current_hash=$(sha256sum "$installed_path" 2>/dev/null | awk '{print $(1)}')
    elif command -v shasum >/dev/null 2>&1; then
      current_hash=$(shasum -a 256 "$installed_path" 2>/dev/null | awk '{print $(1)}')
    else
      echo "ERROR: sha256sum or shasum is required to inspect the manifest." >&2
      exit 1
    fi
    [[ -n "$current_hash" ]] || { echo "ERROR: Could not hash $installed_path." >&2; exit 1; }
    [[ "$current_hash" != "$manifest_hash" ]] && echo "USER-MODIFIED: $rel_path"
  done < "$MANIFEST"
fi
```

### 1f — Present the plan and wait

Display a summary table before touching anything:

```
=== Rig Upgrade Plan: $CURRENT_VERSION → $INSTALLER_VERSION ===

Files to auto-update (Rig-owned, unmodified):
  [list from survey]

Files that need review (Rig-owned, user-modified — installer will ask):
  [list from manifest check]

Files already up to date:
  [count]

Missing files to create:
  [list]
```

Then say:
> "Ready to upgrade. Proceed?"

**Wait for confirmation before Phase 2**, in an interactive session with a
user available to respond.

For an agent-driven/noninteractive execution context with no user available
to respond, proceed to Phase 2 directly without waiting — matching Phase
2-mode's own non-interactive fallback a few steps later (default to
`UPGRADE_MODE=agent`, which never silently overwrites a customized file; see
"Refusal semantics and exit code 3" in `UPGRADE_WORKFLOW.md`). Treating this
prompt and Phase 2-mode's prompt inconsistently — blocking here but not
there — would leave a fully noninteractive run hung on this step alone.

### 1g — Initialise result accumulators

Declare these arrays before Phase 2 begins. Every sub-phase appends to them;
Phase 5 reads them to produce an accurate summary.

```bash
UPGRADE_MODE=""          # "agent" or "classic" — set in Phase 2, 2-mode
UPGRADED=()              # files applied: classic mode's auto-updates, or agent
                         # mode's update/merge/remove actions
CONVERGED=()             # agent mode only: customized files merged via
                         # structure-aware/three-way convergence
AGENT_CONFLICTS=()       # agent mode only: paths still needing manual review
                         # (classification "customized" or "conflict")
CUSTOMIZED_ACCEPTED=()   # classic mode only: user-modified files where user chose [a]ccept
CUSTOMIZED_KEPT=()       # classic mode only: user-modified files where user chose [k]eep
SKIPPED_BASE_BRANCH=()   # classic mode only: files skipped due to [BASE_BRANCH] false-positive
FIXED=()                 # manual corrections (VERSION, settings.json, commands)
DOCTOR_FAILURES=()       # bin/rig doctor gate names that failed post-upgrade
GLOBAL_UPDATED=()        # global layer sections/skills updated
GLOBAL_SKIPPED=()        # global layer sections/skills kept by user
RIG_WRITTEN_PATHS=()     # exact project-relative paths this run wrote, created,
                         # merged, or removed -- the only paths Phase 5a stages
```

---

## Phase 2 — Project layer upgrade

### 2-mode — Choose the upgrade mode

If `--mode=agent` or `--mode=classic` was passed (see Flags → `--mode`), set
`UPGRADE_MODE` to that value directly and skip the prompt below.

Otherwise, in an interactive session, ask the user:

> "Two ways to apply this upgrade:
> - **[g] Guarded convergence (recommended)** — runs `install.sh --strategy
>   agent-upgrade`. Applies every safe/convergeable change automatically —
>   including conflict-free structure-aware merges of customized Rig-owned
>   files while preserving local edits — never prompts per file, and reports
>   any file that still needs manual review with concrete repair guidance
>   instead of asking you to decide file-by-file.
> - **[c] Classic upgrade** — runs `install.sh --strategy upgrade`, the
>   original interactive `[a]ccept template` / `[k]eep yours` / `[s]how full
>   file` flow for every customized file.
>
> Which do you want? [g/c]"

Wait for the response. Map `g` / `guarded` / `agent` → `UPGRADE_MODE=agent`;
`c` / `classic` → `UPGRADE_MODE=classic`. On any other input, re-ask once;
if still unclear, default to `agent`.

For an agent-driven/noninteractive execution context with no `--mode` flag and
no user available to prompt, default to `UPGRADE_MODE=agent` directly without
asking — convergence is partial in every mode and never silently overwrites
the user's side of a conflict (a conflicting hunk keeps the user's side by
default, or is listed in `conflicts[]` when no partial merge is possible, per
"Refusal semantics and exit code 3" in `UPGRADE_WORKFLOW.md`), and it produces
the structured JSON result Phase 3's `bin/rig doctor` check expects to reason
about.

Then continue to **2a-agent** if `UPGRADE_MODE=agent`, or **2a-classic** if
`UPGRADE_MODE=classic`. Both paths converge again at **2c**.

---

### 2a-agent — Run the guarded convergence engine

```bash
AGENT_UPGRADE_JSON=$(bash "$INSTALLER_SRC/install.sh" --project-only \
  --target "$REPO" "${TRACKING_ARGS[@]}" --base-branch "$BASE_BRANCH" \
  --strategy agent-upgrade)
AGENT_UPGRADE_STATUS=$?
echo "$AGENT_UPGRADE_JSON" | python3 -m json.tool  # pretty-print for the user
```

Interpret `$AGENT_UPGRADE_STATUS`:

- **`0`** — `status` is `"success"`. Every discovered artifact converged; no
  file needs manual review. Continue to 2b-agent (it reports nothing to
  review and moves straight on).
- **`3`** — `status` is `"refused"`. Every safe/convergeable action was still
  applied (see `summary.updated`, `summary.merged`, `summary.converged`, and
  `summary.converged_partial` in the JSON) — this is not a failed run. At
  least one artifact still needs review: either it was partially converged
  (non-conflicting upstream hunks applied, each conflicting block resolved per
  `--conflicts` and recorded in `conflict_reports`) or it could not be merged
  at all and remains untouched. Both are listed in `conflicts[]`. Continue to
  2b-agent to present it.
- **Any other exit code** — a genuine fatal error unrelated to conflicts (for
  example a missing target directory). Show `$AGENT_UPGRADE_JSON` verbatim
  (or, if it is empty, say the command produced no output), stop, and do not
  proceed to 2c or Phase 3.

**Only if `$AGENT_UPGRADE_STATUS` was `0` or `3`**, capture the durable report
identifiers. Skip this block entirely for any other exit code — you already
stopped there, and `$AGENT_UPGRADE_JSON` may be empty, which would make these
commands fail with a JSON parse error.

Both keys are present only when a real mutation was applied, so absence means
"no rollback candidate", not an error:

```bash
UPGRADE_REPORT_PATH="$(echo "$AGENT_UPGRADE_JSON" | python3 -c "
import json, sys
print(json.load(sys.stdin).get('report_path', ''))
")"
UPGRADE_ROLLBACK_ID="$(echo "$AGENT_UPGRADE_JSON" | python3 -c "
import json, sys
print(json.load(sys.stdin).get('rollback_id', ''))
")"
```

Parse the JSON to populate the result accumulators:

```bash
echo "$AGENT_UPGRADE_JSON" | python3 -c "
import json, sys
d = json.load(sys.stdin)
for a in d['artifacts']:
    if a['classification'] in ('converged', 'converged-partial'):
        print('CONVERGED\t' + a['path'])
    elif a['action'] in ('update', 'merge', 'remove', 'rewrite'):
        print('UPGRADED\t' + a['path'] + ' (' + a['action'] + ')')
    if a['action'] in ('update', 'merge', 'remove', 'rewrite'):
        print('WRITTEN\t' + a['path'])
for c in d['conflicts']:
    print('CONFLICT\t' + c['path'])
"
```

Read each tab-separated output line and append to the matching accumulator:
lines starting `CONVERGED` → `CONVERGED+=("$path")`; lines starting `UPGRADED`
→ `UPGRADED+=("$path")`; lines starting `CONFLICT` → `AGENT_CONFLICTS+=("$path")`;
lines starting `WRITTEN` → `RIG_WRITTEN_PATHS+=("$path")` (the bare path the
installer actually wrote, merged, or removed).

### 2b-agent — Present unresolved conflicts

If `AGENT_CONFLICTS` is empty (i.e. `$AGENT_UPGRADE_STATUS` was `0`): say
"No files need manual review — every artifact converged automatically." and
continue to 2c.

Otherwise, for each entry in `$AGENT_UPGRADE_JSON`'s `conflicts[]` array,
present it exactly as the engine reported it — read `path`, `reason`, and
`repair_guidance` straight from the JSON. Do not invent guidance text and do
not offer an `[a]ccept`/`[k]eep` choice here: the engine already applied every
action it was willing to take automatically, so what remains is genuinely
unresolved and requires the manual step named in `repair_guidance`.

```
⚠️ N file(s) need manual review (guarded convergence left these untouched):

  path:            <conflicts[i].path>
  reason:          <conflicts[i].reason>
  repair guidance: <conflicts[i].repair_guidance>

  [... one block per conflicts[] entry ...]
```

Then say:
> "These files were left exactly as they were — nothing above was silently
> overwritten or silently accepted. Resolve them using the repair guidance
> above on your own schedule, then re-run `/rig-self-upgrade` to re-check. The
> rest of this upgrade already applied; continuing to verification."

Continue to 2c regardless of whether conflicts were found — a refused result
still applied every safe action, so post-upgrade verification is still
meaningful.

---

### 2a-classic — Run the installer

```bash
INSTALLER_STATUS=0
installer_output=$("$INSTALLER_SRC/install.sh" \
  --project-only \
  --strategy upgrade \
  "${TRACKING_ARGS[@]}" \
  --base-branch "$BASE_BRANCH" \
  --target "$REPO" 2>&1) || INSTALLER_STATUS=$?
echo "$installer_output"  # show full output to user
echo "install.sh exit status: $INSTALLER_STATUS"
```

If `$INSTALLER_STATUS` is not `0`, stop and report the output — do not parse
it or continue to 2b-classic.

Parse the captured output to populate result accumulators. The installer's
`success()` lines look like `ESC[0;32m✓ESC[0m Created bin/rig` (ANSI colour
codes, then `✓ `, then the message), so strip the colour codes first and match
on the message. Both message styles occur: the upgrade path prints
`Updated: <path>` / `Created: <path>` with a colon, while the project-layer
copy helpers print `Created <path>` / `Updated <path>` / `Overwrote <path>`
without one. A candidate is kept only if it names a real file (or a tracked
file the run removed), which drops count lines such as `Updated: 3` and
non-path messages such as `Created .rigpath → ...`:

```bash
ESC=$(printf '\033')
plain_output=$(printf '%s\n' "$installer_output" | sed "s/${ESC}\[[0-9;]*m//g")
while IFS= read -r line; do
  msg="${line#*✓ }"
  written=""
  case "$msg" in
    "Merged .claude/settings.json"*|"Updated moved-project paths in .claude/settings.json"*)
      written=".claude/settings.json" ;;
    "Updated (overwritten): "*) written="${msg#Updated (overwritten): }" ;;
    "Updated: "*)               written="${msg#Updated: }" ;;
    "Converged: "*)             written="${msg#Converged: }" ;;
    "Created: "*)               written="${msg#Created: }" ;;
    "Removed obsolete legacy hook: "*) written="${msg#Removed obsolete legacy hook: }" ;;
    "Created "*)                written="${msg#Created }" ;;
    "Updated "*)                written="${msg#Updated }" ;;
    "Overwrote "*)              written="${msg#Overwrote }" ;;
  esac
  [[ -n "$written" ]] || continue
  # In stealth/external mode the project-layer copy helpers print paths
  # relative to the external Rig dir ("Created processes/X.md"); never let
  # such a line stand for a same-named project file.
  if [[ "$RIG_DIR" != "$REPO/.rig" && "$written" != .rig/* && -e "$RIG_DIR/$written" ]]; then
    continue
  fi
  case "$written" in
    .rig/*) [[ -e "$RIG_DIR/${written#.rig/}" ]] || continue ;;
    *) [[ -e "$REPO/$written" || -n "$(git -C "$REPO" ls-files -- "$written")" ]] || continue ;;
  esac
  UPGRADED+=("$written")
  RIG_WRITTEN_PATHS+=("$written")
done <<< "$plain_output"
```

Watch for:
- `"Updated: ..."`, `"Created ..."`, `"Created: ..."`, `"Converged: ..."` — file was written ✓ → added to `UPGRADED[]` and `RIG_WRITTEN_PATHS[]`
- `"Up to date: ..."` — file already current ✓
- `"Merged .claude/settings.json"` — settings merged ✓
- `"Customized file detected: ..."` — user-modified file was skipped; handle in 2b-classic
- `"Skipped (user-owned...): ..."` — expected; ignore
- Any `ERROR` or non-zero exit — stop and report

### 2b-classic — Handle skipped "Customized" files

For each file the installer reported as `"Customized file detected:"`:

1. Show what changed in the template. `$rel` is the same manifest-relative path
   format install.sh's own "Customized file detected:" output uses — for a
   `$RIG_DIR/`-prefixed path in stealth/external tracking, that file lives under
   the external `$RIG_DIR`, not `$REPO/.rig/` (identical reasoning to Phase 1e
   above; see the path-resolution note):
   ```bash
   tmp=$(mktemp)
   if _tpl_renders_base "$rel"; then
     sed "s/\[BASE_BRANCH\]/${BASE_BRANCH}/g; s|\[REPO_ROOT\]|${REPO}|g; s|${UPSTREAM_SLOT_PATTERN}|${UPSTREAM_REPO}|g" \
       "$TEMPLATES/$rel" > "$tmp"
   else
     sed "s|${UPSTREAM_SLOT_PATTERN}|${UPSTREAM_REPO}|g" \
       "$TEMPLATES/$rel" > "$tmp"
   fi
   if [[ "$rel" == .rig/* ]]; then
     installed_path="$RIG_DIR/${rel#.rig/}"
   else
     installed_path="$REPO/$rel"
   fi
   diff "$installed_path" "$tmp"
   rm -f "$tmp"
   ```

2. Tell the user exactly what the diff shows.

3. Offer these options:
   > - **[a] Accept template** — overwrite with the new version (backup saved to `.rig-backup/`)
   > - **[k] Keep yours** — skip this file (your edits stay; you may miss upstream fixes)
   > - **[s] Show full file** — read both versions in full before deciding

4. If user chooses **[a]**: copy the template (with substitutions) over the installed file
   at `$installed_path` (resolved in step 1 above — the external `$RIG_DIR` path for
   `$RIG_DIR/`-prefixed files in stealth/external tracking, `$REPO/$rel` otherwise).
   Then update the manifest entry and record the result. `$rel` contains `/`
   and `.`, so never splice it into a `sed` address or regex (that errors on
   BSD sed and, on GNU sed, silently rewrites every manifest line containing
   `.claude`); this structured update matches the path field exactly and works
   the same on macOS and Linux (the block is flush-left on purpose: the
   embedded Python is indentation-sensitive):

```bash
MANIFEST="$RIG_DIR/memory/.rig-manifest"
REL="$rel"
if python3 - "$MANIFEST" "$REL" "$installed_path" <<'PY'
import hashlib, json, os, sys, tempfile

manifest, rel, artifact = sys.argv[1:]
with open(artifact, "rb") as fh:
    digest = hashlib.sha256(fh.read()).hexdigest()

def write_atomic(path, text):
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(fd, "w") as fh:
        fh.write(text)
    os.chmod(tmp, os.stat(path).st_mode & 0o777)
    os.replace(tmp, path)

if not os.path.isfile(manifest):
    sys.exit("error: manifest not found at " + manifest + " -- re-run install.sh "
             "--strategy upgrade instead of editing the manifest by hand")

# Flat manifest: "<sha256>  <rel>" lines. Match the path field exactly --
# never as a regex -- so "/" and "." in $REL cannot corrupt other entries.
out, found = [], False
with open(manifest) as fh:
    for line in fh.read().splitlines():
        fields = line.split(None, 1)
        if not line.startswith("#") and len(fields) == 2 and fields[1] == rel:
            if not found:
                out.append(digest + "  " + rel)
            found = True
            continue
        out.append(line)
if not found:
    # Never invent a flat-only entry: install.sh writes the flat line and the
    # .rig-manifest.json sidecar together, and a half-entry confuses doctor.
    sys.exit("error: " + rel + " has no manifest entry; re-run install.sh "
             "--strategy upgrade so the installer records it")
write_atomic(manifest, "\n".join(out) + "\n")

# Metadata sidecar (.rig-manifest.json), when present: keep its hash in sync
# so bin/rig doctor's manifest_mode_hash gate agrees with the flat manifest.
meta = manifest + ".json"
if os.path.exists(meta):
    with open(meta) as fh:
        data = json.load(fh)
    entry = data.get("entries", {}).get(rel)
    if isinstance(entry, dict):
        entry["sha256"] = digest
        write_atomic(meta, json.dumps(data, indent=2, sort_keys=True) + "\n")
print("manifest: " + rel + " -> " + digest)
PY
then
  CUSTOMIZED_ACCEPTED+=("$rel")
  RIG_WRITTEN_PATHS+=("$rel")
else
  echo "Manifest not updated for $rel -- not recording it as accepted."
fi
```

5. If user chooses **[k]**: log a note and move on:
   ```bash
   CUSTOMIZED_KEPT+=("$rel")
   ```

**Note on placeholder diffs:** If the only differences are `[BASE_BRANCH]` or the
upstream-repository placeholder vs the actual branch name / repository slug, that is a
known false positive — the file content is effectively identical. Skip it automatically
and say: "Skipped `$rel` — only branch/repository substitution differs (expected)."
   ```bash
   SKIPPED_BASE_BRANCH+=("$rel")
   ```

### 2c — Stealth: verify `.git/hooks/` (read-only)

If `$TRACKING == stealth`, install.sh itself already wrote the stealth git hooks
to `.git/hooks/` during Phase 2 (under every strategy). Those writes are
manifest-tracked and customization-aware: an unmodified hook is updated, a
customized or foreign hook is backed up first in classic mode and refused (and
listed in `conflicts[]`) in agent mode, and `--skip-git-hooks` suppresses them
entirely. Do **not** `cp` templates over `.git/hooks/` here — that bypasses the
manifest, the backup, and the customization refusal, and silently destroys a
hook the user customized.

Only report the resulting state:

```bash
if [[ "$TRACKING" == "stealth" ]]; then
  for f in pre-commit commit-msg post-commit post-merge filter-commit-message-inplace.sh; do
    tpl="$TEMPLATES/.husky/$f"
    dest="$REPO/.git/hooks/$f"
    [[ -f "$tpl" ]] || continue
    if [[ ! -f "$dest" ]]; then
      echo "missing:    .git/hooks/$f"
    elif cmp -s "$tpl" "$dest"; then
      echo "up-to-date: .git/hooks/$f"
    else
      echo "differs:    .git/hooks/$f"
    fi
  done
fi
```

For any hook reported `differs` or `missing`, do not repair it by hand. A
classic (non-agent) run never leaves a merely customized hook behind — it backs
it up to `.rig-backup/` and installs the template — so the remaining causes are:

- agent mode refused a customized hook: it is listed in `conflicts[]`; follow
  its `repair_guidance`;
- the hook path is a symlink or another non-regular file, which install.sh
  always refuses to overwrite: inspect and replace it explicitly;
- the upgrade ran with `--skip-git-hooks`, which skips `.git/hooks/` entirely;
- `.git/hooks/` did not exist (install.sh warns "git hooks were not
  installed").

After fixing the cause, re-run `install.sh --project-only --strategy upgrade
"${TRACKING_ARGS[@]}" --base-branch "$BASE_BRANCH" --target "$REPO"` so the installer writes the hook and
records its manifest hash.

---

## Phase 3 — Post-upgrade verification

### 3a — VERSION check

```bash
INSTALLED_VERSION=$(cat "$RIG_DIR/VERSION" 2>/dev/null || echo "missing")
EXPECTED_VERSION=$(cat "$INSTALLER_SRC/VERSION")
```

- If `$INSTALLED_VERSION == $EXPECTED_VERSION`: ✓ say so.
- If they differ: fix it (block flush-left because the embedded Python is
  indentation-sensitive; the manifest update matches the path field exactly
  instead of splicing it into a `sed` regex):

```bash
echo "$EXPECTED_VERSION" > "$RIG_DIR/VERSION"
MANIFEST="$RIG_DIR/memory/.rig-manifest"
REL=".rig/VERSION"
installed_path="$RIG_DIR/VERSION"
if python3 - "$MANIFEST" "$REL" "$installed_path" <<'PY'
import hashlib, json, os, sys, tempfile

manifest, rel, artifact = sys.argv[1:]
with open(artifact, "rb") as fh:
    digest = hashlib.sha256(fh.read()).hexdigest()

def write_atomic(path, text):
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(fd, "w") as fh:
        fh.write(text)
    os.chmod(tmp, os.stat(path).st_mode & 0o777)
    os.replace(tmp, path)

if not os.path.isfile(manifest):
    sys.exit("error: manifest not found at " + manifest + " -- re-run install.sh "
             "--strategy upgrade instead of editing the manifest by hand")

# Flat manifest: "<sha256>  <rel>" lines. Match the path field exactly --
# never as a regex -- so "/" and "." in $REL cannot corrupt other entries.
out, found = [], False
with open(manifest) as fh:
    for line in fh.read().splitlines():
        fields = line.split(None, 1)
        if not line.startswith("#") and len(fields) == 2 and fields[1] == rel:
            if not found:
                out.append(digest + "  " + rel)
            found = True
            continue
        out.append(line)
if not found:
    # Never invent a flat-only entry: install.sh writes the flat line and the
    # .rig-manifest.json sidecar together, and a half-entry confuses doctor.
    sys.exit("error: " + rel + " has no manifest entry; re-run install.sh "
             "--strategy upgrade so the installer records it")
write_atomic(manifest, "\n".join(out) + "\n")

# Metadata sidecar (.rig-manifest.json), when present: keep its hash in sync
# so bin/rig doctor's manifest_mode_hash gate agrees with the flat manifest.
meta = manifest + ".json"
if os.path.exists(meta):
    with open(meta) as fh:
        data = json.load(fh)
    entry = data.get("entries", {}).get(rel)
    if isinstance(entry, dict):
        entry["sha256"] = digest
        write_atomic(meta, json.dumps(data, indent=2, sort_keys=True) + "\n")
print("manifest: " + rel + " -> " + digest)
PY
then
  echo "Fixed .rig/VERSION: $INSTALLED_VERSION → $EXPECTED_VERSION"
  FIXED+=(".rig/VERSION: $INSTALLED_VERSION → $EXPECTED_VERSION")
  RIG_WRITTEN_PATHS+=(".rig/VERSION")
else
  echo "VERSION written but its manifest entry was not updated -- see the error above."
fi
```

### 3b — settings.json deduplication check

Only when Claude is a project target (0f). A Codex-only or OpenCode-only
project has no `.claude/settings.json`, and this step must not try to open it.

```bash
if [[ "${CLAUDE_PROJECT:-false}" != true ]]; then
  echo "settings.json: not selected (Claude is not a project target; nothing to deduplicate)"
elif [[ ! -f "$REPO/.claude/settings.json" ]]; then
  echo "settings.json: not present (Claude is a project target but .claude/settings.json is missing; re-run the project upgrade)"
else
python3 -c "
import json
with open('$REPO/.claude/settings.json') as f:
    s = json.load(f)
issues = []
for event, entries in s.get('hooks', {}).items():
    if len(entries) > 1:
        issues.append(f'{event}: {len(entries)} entries (expected 1)')
if issues:
    for i in issues: print('DUPLICATE:', i)
else:
    print('settings.json: OK (1 entry per event)')
"
fi
```

If duplicates are found, remove them: each hook event (`PreToolUse`, `PostToolUse`, `Stop`)
should have **exactly one** entry. Keep the first occurrence; delete the rest. Write the
cleaned file back with `json.dump(..., indent=2)`. Record the fix:
```bash
FIXED+=("settings.json: removed duplicate hook entries")
RIG_WRITTEN_PATHS+=(".claude/settings.json")
```

<!-- rig:claude-target-only:start -->
### 3c — Commands inventory check

Only when Claude is a project target (0f). When it is not, do not inventory
`.claude/commands/` and never offer to install a Claude command set into a
project that did not select Claude.

```bash
if [[ "${CLAUDE_PROJECT:-false}" != true ]]; then
  echo "commands: not selected (Claude is not a project target; no .claude/commands/ inventory)"
elif [[ ! -d "$REPO/.claude/commands" ]]; then
  echo "commands: no .claude/commands/ directory (Claude is a project target but the command set is missing; re-run the project upgrade)"
else
  ls "$REPO/.claude/commands/"
fi
```

When Claude *is* a project target, every command in `$TEMPLATES/.claude/commands/`
should be present. List any that are missing and offer to install them. For each
one installed:
```bash
FIXED+=("commands: installed $name")
RIG_WRITTEN_PATHS+=(".claude/commands/$name")
```
<!-- rig:claude-target-only:end -->

### 3d — `bin/rig doctor` postflight gates

Run the installed project's own `bin/rig doctor` to verify its gates pass on
the state the upgrade just produced. `doctor` emits well over twenty named
checks — do not assume a fixed list. The upgrade-critical ones are
`manifest_mode_hash`, `stale_manifest_entries`, `codex_skill_parity`, and the
`upgrade_pattern_*` family (`manifest_provenance`, `stealth_status` and
`idempotence` appear only when their supporting validation tools are present);
`<repo>/docs/customizing.md` carries the full table.
Read whatever `checks[]` the JSON actually returns rather than a list
memorised from this file:

```bash
if [[ -x "$REPO/bin/rig" ]]; then
  DOCTOR_JSON=$("$REPO/bin/rig" doctor --json)
  DOCTOR_STATUS=$?
else
  DOCTOR_JSON=""
  DOCTOR_STATUS=127
fi
```

If `$REPO/bin/rig` does not exist or is not executable, the project may predate
the `doctor` command. Say "bin/rig doctor is not available in this project yet —
skipping postflight gates." and continue to Phase 4. Do not treat this as a
failure.

Otherwise, parse `$DOCTOR_JSON`:

```bash
echo "$DOCTOR_JSON" | python3 -c "
import json, sys
d = json.load(sys.stdin)
for c in d['checks']:
    if not c['ok']:
        print('FAIL\t' + c['name'] + '\t' + c['detail'])
print('OVERALL\t' + str(d['ok']))
"
```

Append the gate name from each `FAIL` line to `DOCTOR_FAILURES`.

- If the parsed `OVERALL` value is `True` (equivalently, `$DOCTOR_STATUS` was
  `0`): say "bin/rig doctor: all gates passed." and continue to Phase 4.
- If `False` (`$DOCTOR_STATUS` was `1`): present each failing gate's name and
  `detail` string exactly as `bin/rig doctor --json` reported it, then say:
  > "⚠️ bin/rig doctor found `${#DOCTOR_FAILURES[@]}` gate failure(s) after
  > this upgrade (listed above). These are separate from the "skipped" gates
  > that are expected steady state on an ordinary install (see
  > `UPGRADE_WORKFLOW.md`) — a failure here means a check actually ran and
  > found a real mismatch. Review each one before treating the upgrade as
  > complete; this does not block continuing to Phase 4/5, but it must appear
  > in the Phase 5 summary."
  Continue to Phase 4 — do not stop the command, but carry `DOCTOR_FAILURES`
  into the Phase 5 summary so it is never silently dropped.

---

## Phase 4 — Global layer upgrade (optional)

> **Scope gate:** If `SKIP_GLOBAL=true` (from `--scope=project`), skip Phase 4
> entirely. Jump to Phase 5. Otherwise this phase runs only when the install
> actually has a global layer **and** the project selected a provider that owns
> one. Resolve both here (Phase 0f resolves the same values for the project
> phase; they are repeated because `--scope=global` skips Phase 0):

```bash
# rig-self-upgrade Phase 4 gate: which global layers exist, and can this project use them?
GLOBAL_UPDATED=()
GLOBAL_SKIPPED=()
# Resolve the provider roots exactly as install.sh does (#706): the manifest
# follows CLAUDE_CONFIG_DIR / CODEX_HOME, so a legacy-only probe reports "none"
# for a relocated install (#852).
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

# Project selection. 0f already resolved it when the project phase ran; a
# --scope=global invocation skips Phase 0, so read the metadata here too.
if [[ -z "${PROJECT_AGENTS:-}" && -n "${RIG_DIR:-}" && -f "$RIG_DIR/install-targets.json" ]]; then
  PROJECT_AGENTS=$(python3 - "$RIG_DIR/install-targets.json" <<'PY' 2>/dev/null || true
import json, sys
with open(sys.argv[1]) as fh:
    print(",".join(json.load(fh).get("agents", [])))
PY
)
fi
PROJECT_HAS_GLOBAL_AGENT=false
case ",${PROJECT_AGENTS:-}," in
  *",claude,"*|*",codex,"*) PROJECT_HAS_GLOBAL_AGENT=true ;;
esac

# An explicit --scope=global also skips Phase 0, which leaves SKIP_PROJECT=true
# and no project selection; honor the explicit request rather than inferring a
# skip from a missing project.
GLOBAL_EXPLICIT=false
if [[ "${SKIP_PROJECT:-false}" == true ]]; then GLOBAL_EXPLICIT=true; fi

if [[ "${SKIP_GLOBAL:-false}" == true ]]; then
  echo "GLOBAL_PHASE=skip: project scope selected (--scope=project)"
elif [[ "$CLAUDE_GLOBAL" != true && "$CODEX_GLOBAL" != true ]]; then
  echo "GLOBAL_PHASE=skip: no global Rig layer installed for this project's agents"
  SKIP_GLOBAL=true
elif [[ "$GLOBAL_EXPLICIT" != true && "$PROJECT_HAS_GLOBAL_AGENT" != true ]]; then
  echo "GLOBAL_PHASE=skip: project agents (${PROJECT_AGENTS:-none}) have no global layer"
  SKIP_GLOBAL=true
else
  GLOBAL_LAYERS=""
  if [[ "$CLAUDE_GLOBAL" == true ]]; then
    GLOBAL_LAYERS="Claude ($CLAUDE_CONFIG_ROOT/CLAUDE.md + $CLAUDE_CONFIG_ROOT/skills)"
  fi
  if [[ "$CODEX_GLOBAL" == true ]]; then
    GLOBAL_LAYERS="${GLOBAL_LAYERS:+$GLOBAL_LAYERS; }Codex ($CODEX_GLOBAL_ROOT/skills)"
  fi
  if [[ "$CLAUDE_GLOBAL_LEGACY" == true ]]; then
    echo "⚠️ Claude global manifest is only at ~/.claude/.rig-global-manifest; CLAUDE_CONFIG_DIR resolves to $CLAUDE_CONFIG_ROOT. Refresh writes the layer to the resolved root."
  fi
  if [[ "$CODEX_GLOBAL_LEGACY" == true ]]; then
    echo "⚠️ Codex global manifest is only at ~/.agents/.rig-global-manifest; CODEX_HOME resolves to $CODEX_GLOBAL_ROOT. Refresh writes the layer to the resolved root."
  fi
  echo "GLOBAL_PHASE=run layers=$GLOBAL_LAYERS"
fi
```

- `GLOBAL_PHASE=skip` with "project scope selected": obey `--scope=project` and
  jump to Phase 5.
- `GLOBAL_PHASE=skip` with "no global Rig layer installed": this is a
  project-only or `--global-agent none` install. Say
  "No global Rig layer is installed for this project's agents; nothing to
  upgrade globally." and jump to Phase 5. Do not run 4a/4b and do not ask.
  An explicit `--scope=global` cannot invent a layer that was never installed —
  report the same message and stop.
- `GLOBAL_PHASE=skip` with "project agents ... have no global layer": an
  OpenCode-only project has no global layer even when this machine has one
  installed for another project's providers. Say "This project targets
  `$PROJECT_AGENTS`; none of those providers install a global layer, so there
  is nothing to upgrade globally." and jump to Phase 5. A deliberate
  `--scope=global` overrides this skip.
- `GLOBAL_PHASE=run`: continue. `$GLOBAL_LAYERS` names exactly the layers that
  exist; use it in every prompt below instead of a hardcoded `~/.claude/`.

If `--scope=both` or no scope flag: ask the user:
> "Do you also want to upgrade the global layer ($GLOBAL_LAYERS)?"

If **no**: skip to Phase 5.

If **yes**: proceed.

### 4a — Refresh the global layer through the installer

Only when `HAVE_GLOBAL=true`. This is the single refresh path for the installed
global skill trees in every provider: `$CLAUDE_CONFIG_ROOT/skills/<stem>/SKILL.md`
and `$CODEX_GLOBAL_ROOT/skills/`. The Codex tree is generated from the installer's
global skills source by `installer/generate-codex-skills.py`, and `install.sh` is
the only writer that also records the manifest entries the next upgrade and
`bin/rig doctor` depend on. Never hand-edit, hand-copy, or hand-generate either
tree.

Derive the provider selection from the manifests that actually exist, not from
`~/.rig/install-targets.json`: the manifest is the proof that a layer is
installed, so a layer the user removed is not reinstalled by an upgrade, and a
mixed install still passes `both`. The installer preserves the user-owned global
`CLAUDE.md` and any customized skill instead of overwriting them; 4b handles the
remaining instruction-file diff.

```bash
# rig-self-upgrade 4a: refresh the global layer through install.sh
if [[ "${HAVE_GLOBAL:-false}" != true ]]; then
  echo "Global refresh: no global layer installed (skipping)"
else
  if [[ "${CLAUDE_GLOBAL:-false}" == true && "${CODEX_GLOBAL:-false}" == true ]]; then
    GLOBAL_SELECTION="both"
  elif [[ "${CLAUDE_GLOBAL:-false}" == true ]]; then
    GLOBAL_SELECTION="claude"
  else
    GLOBAL_SELECTION="codex"
  fi
  if bash "$INSTALLER_SRC/install.sh" --global-only \
      --global-agent "$GLOBAL_SELECTION" --strategy agent-upgrade; then
    GLOBAL_REFRESH_STATUS=0
  else
    GLOBAL_REFRESH_STATUS=$?
  fi
  case "$GLOBAL_REFRESH_STATUS" in
    0) GLOBAL_UPDATED+=("global layer: $GLOBAL_LAYERS") ;;
    3) GLOBAL_UPDATED+=("global layer: refreshed; customized files need review (see the installer's conflicts[] above)") ;;
    *) echo "⚠️ Global refresh failed (exit $GLOBAL_REFRESH_STATUS); the installed global files were left as they were." ;;
  esac
fi
```

Exit `3` is the installer's normal "refused" result for a customized skill: the
safe actions were applied and the remaining files are reported in `conflicts[]`.
It is not a failed refresh.

### 4b — Diff global CLAUDE.md

Only when `CLAUDE_GLOBAL=true`; Codex has no equivalent global instruction file
in the Rig's global layer.

```bash
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_DIR:-}"
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_ROOT%/}"
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_ROOT:-$HOME/.claude}"
if [[ "${CLAUDE_GLOBAL:-false}" != true ]]; then
  echo "Global CLAUDE.md: not installed (no Claude global layer; skipping)"
else
  diff -u "$CLAUDE_CONFIG_ROOT/CLAUDE.md" "$INSTALLER_SRC/templates/global/CLAUDE.md" || true
fi
```

Show the diff to the user. Identify which **sections** changed (look for `## Section Name`
headings in the diff). Do NOT overwrite the file wholesale — that would destroy:
- Existing native import directives and personal customizations
- Any personal hard rules or stack defaults the user has added
- Any project-specific global customizations

For each changed section, present:
> "Section `## [Section Name]` changed in the template. Apply this update?"
> [show the template version of the section]

If the user says yes: replace only that section in `$CLAUDE_CONFIG_ROOT/CLAUDE.md` and record it:
```bash
GLOBAL_UPDATED+=("CLAUDE.md: ## $section_name")
```
If the user says no or skip:
```bash
GLOBAL_SKIPPED+=("CLAUDE.md: ## $section_name")
```

---

## Phase 5 — Wrap-up

Print a summary using the result accumulators populated in Phases 2–4:

```bash
if [[ "${SKIP_PROJECT:-false}" == true ]]; then
  echo "=== Global Rig upgrade complete ==="
  echo ""
  if [[ ${#GLOBAL_UPDATED[@]} -gt 0 || ${#GLOBAL_SKIPPED[@]} -gt 0 ]]; then
    echo "Global layer:"
    for f in "${GLOBAL_UPDATED[@]}"; do printf '  updated: %s\n' "$f"; done
    for f in "${GLOBAL_SKIPPED[@]}"; do printf '  kept:    %s\n' "$f"; done
  else
    echo "Global layer: already current"
  fi
  # Stop here for global-only runs.
else

echo "=== Upgrade complete: $CURRENT_VERSION → $EXPECTED_VERSION (mode: $UPGRADE_MODE) ==="
echo ""

if [[ ${#UPGRADED[@]} -gt 0 ]]; then
  echo "Auto-updated (${#UPGRADED[@]}):"
  printf '  %s\n' "${UPGRADED[@]}"
else
  echo "Auto-updated: (none — all files already current)"
fi
echo ""

if [[ "$UPGRADE_MODE" == "agent" ]]; then
  if [[ ${#CONVERGED[@]} -gt 0 ]]; then
    echo "Converged (structure-aware/three-way merge, customization preserved):"
    printf '  %s\n' "${CONVERGED[@]}"
  else
    echo "Converged: (none)"
  fi
  echo ""
  if [[ ${#AGENT_CONFLICTS[@]} -gt 0 ]]; then
    echo "Needs manual review (${#AGENT_CONFLICTS[@]} — see repair guidance presented in 2b-agent):"
    printf '  %s\n' "${AGENT_CONFLICTS[@]}"
  else
    echo "Needs manual review: (none — status was success)"
  fi
else
  if [[ ${#CUSTOMIZED_ACCEPTED[@]} -gt 0 || ${#CUSTOMIZED_KEPT[@]} -gt 0 || ${#SKIPPED_BASE_BRANCH[@]} -gt 0 ]]; then
    echo "Reviewed (customized files):"
    for f in "${CUSTOMIZED_ACCEPTED[@]}"; do printf '  accepted: %s\n' "$f"; done
    for f in "${CUSTOMIZED_KEPT[@]}";    do printf '  kept:     %s\n' "$f"; done
    for f in "${SKIPPED_BASE_BRANCH[@]}"; do printf '  skipped (BASE_BRANCH only): %s\n' "$f"; done
  else
    echo "Reviewed: (no customized files)"
  fi
fi
echo ""

if [[ ${#FIXED[@]} -gt 0 ]]; then
  echo "Fixed (${#FIXED[@]}):"
  printf '  %s\n' "${FIXED[@]}"
fi
echo ""

if [[ ${#DOCTOR_FAILURES[@]} -gt 0 ]]; then
  echo "bin/rig doctor: ${#DOCTOR_FAILURES[@]} gate failure(s):"
  printf '  %s\n' "${DOCTOR_FAILURES[@]}"
else
  echo "bin/rig doctor: all gates passed (or unavailable — see Phase 3d)"
fi
echo ""

if [[ ${#GLOBAL_UPDATED[@]} -gt 0 || ${#GLOBAL_SKIPPED[@]} -gt 0 ]]; then
  echo "Global layer:"
  for f in "${GLOBAL_UPDATED[@]}"; do printf '  updated: %s\n' "$f"; done
  for f in "${GLOBAL_SKIPPED[@]}"; do printf '  kept:    %s\n' "$f"; done
elif [[ "${HAVE_GLOBAL:-false}" == true ]]; then
  echo "Global layer: skipped"
else
  echo "Global layer: none installed for this project's agents"
fi
fi
```

If `SKIP_PROJECT=true`, stop after the global-only summary. Do not run the
project test reminder, project doctor warning, project Codex mirror check, or
commit strategy recommendation.

If this project has Bats tests, remind the user:
> "Run the focused tests documented by this project for any changed or repaired behavior."

If `DOCTOR_FAILURES` is non-empty, repeat the warning before moving on:
> "⚠️ `bin/rig doctor` reported gate failures above — resolve them before
> considering this upgrade fully verified."

If the project target includes Codex and any `.claude/commands/*.md` file was
updated, verify the generated skill mirror before considering the upgrade
complete:

```bash
test -d "$REPO/.agents/skills"
test -f "$REPO/.agents/skills/rig-session-end/SKILL.md"
test -f "$REPO/.agents/skills/rig-session-end/references/command.md"
test -f "$REPO/.agents/skills/rig-post-merge/SKILL.md"
test -f "$REPO/.agents/skills/rig-post-merge/references/command.md"
```

If any check fails, first compute the mirror set this project should have,
using the same opt-in selection as install.sh's `should_install_codex_command`
(the feature-docs and contribute command families are mirrored only when that
opt-in is already installed in this project). Generate into a temporary
staging directory and compare — never generate straight into
`$REPO/.agents/skills`: existing mirrors are manifest-tracked (a customized one
must not be overwritten) and the generator refuses to write over existing
skill files anyway. This block uses no `mapfile`, so it runs on macOS's stock
bash 3.2:

```bash
_rig_optin_installed() {
  local name
  for name in "$@"; do
    if [[ -f "$REPO/.claude/commands/$name.md" || -f "$REPO/.agents/skills/$name/SKILL.md" ]]; then
      return 0
    fi
  done
  return 1
}
FEATURE_DOCS=false
CONTRIBUTE=false
_rig_optin_installed rig-doc-write rig-doc-list rig-doc-load rig-doc-refresh && FEATURE_DOCS=true
_rig_optin_installed rig-self-feedback rig-self-improve && CONTRIBUTE=true

CODEX_COMMAND_SOURCES=()
for src in "$INSTALLER_SRC/templates/project/.claude/commands/"*.md; do
  [[ -f "$src" ]] || continue
  case "$(basename "$src" .md)" in
    rig-doc-write|rig-doc-list|rig-doc-load|rig-doc-refresh)
      [[ "$FEATURE_DOCS" == true ]] || continue ;;
    rig-self-feedback|rig-self-improve)
      [[ "$CONTRIBUTE" == true ]] || continue ;;
  esac
  CODEX_COMMAND_SOURCES+=("$src")
done

CODEX_STAGE=$(mktemp -d)
python3 "$INSTALLER_SRC/installer/generate-codex-skills.py" \
  --output "$CODEX_STAGE" \
  --base-branch "$BASE_BRANCH" \
  --skills-source "$INSTALLER_SRC/templates/project/.claude/skills" \
  "${CODEX_COMMAND_SOURCES[@]}"

(cd "$CODEX_STAGE" && find . -type f | sed 's|^\./||' | sort) | while IFS= read -r rel; do
  if [[ ! -f "$REPO/.agents/skills/$rel" ]]; then
    echo "missing: .agents/skills/$rel"
  elif ! cmp -s "$CODEX_STAGE/$rel" "$REPO/.agents/skills/$rel"; then
    echo "differs: .agents/skills/$rel"
  fi
done
rm -rf "$CODEX_STAGE"
```

If any mirror is `missing`, restore it through install.sh — it regenerates
exactly the selected skills, writes them through its manifest-aware copy, and
records each one in the manifest — then re-run the checks:

```bash
REPAIR_ARGS=()
[[ "$FEATURE_DOCS" == true ]] && REPAIR_ARGS+=(--feature-docs)
[[ "$CONTRIBUTE" == true ]] && REPAIR_ARGS+=(--contribute)
bash "$INSTALLER_SRC/install.sh" --project-only --target "$REPO" \
  "${TRACKING_ARGS[@]}" --base-branch "$BASE_BRANCH" \
  ${REPAIR_ARGS[@]+"${REPAIR_ARGS[@]}"} --strategy agent-upgrade
```

A mirror reported as `differs` is a customized (manifest-protected) mirror
that install.sh already reported in `conflicts[]` or as a customized file;
leave it alone and follow that guidance instead of overwriting it.

Do not patch generated `.agents/skills/*/references/command.md` files by hand
without making the matching canonical command change first.

### 5a — Commit strategy recommendation

Count the total modified files:

```bash
TOTAL_CHANGED=$((${#UPGRADED[@]} + ${#CONVERGED[@]} + ${#CUSTOMIZED_ACCEPTED[@]} + ${#FIXED[@]}))
```

What is committable depends on the tracking mode, using the same rules as
Phase 1c (which mirror install.sh):

- **`stealth`** — every Rig artifact (`.claude/`, `.agents/`, `.codex/`,
  Rig-owned `.opencode/commands/rig-*.md` and `.opencode/skills/rig-*/SKILL.md`,
  `bin/rig*`, `CLAUDE.md`, `.rigpath`, ...) is listed in `.git/info/exclude`,
  `$RIG_DIR/` lives outside the repo, and hooks live in `.git/hooks/`. There is
  nothing to commit. Say:
  > "**Commit strategy:** N/A — this is a stealth-tracked project. Every file
  > this upgrade changed is excluded from git or lives outside the repo;
  > there is nothing to commit."
  and skip the rest of this phase.
- **`external`** — `$RIG_DIR/` lives outside the repo (only `.rigpath` is
  excluded), but `.claude/`, `.husky/`, `.agents/skills/`, `.codex/`,
  Rig-owned `.opencode/commands/rig-*.md` and `.opencode/skills/rig-*/SKILL.md`,
  and `bin/rig*` are ordinary tracked project files. Commit only files this
  upgrade actually wrote.
- **`local`** — `$RIG_DIR/` is excluded via `.git/info/exclude` (or
  `.gitignore`); never stage it. `.claude/`, `.husky/`, `.agents/skills/`,
  `.codex/`, Rig-owned `.opencode/commands/rig-*.md` and
  `.opencode/skills/rig-*/SKILL.md`, and `bin/rig*` are tracked. Commit only
  files this upgrade actually wrote.
- **`repo`** — the Rig-owned `$RIG_DIR/` paths (`processes/`, `rules/`,
  `VERSION`, and the manifest) are tracked too. Commit them along with the
  project-level paths.

For `repo`, `local`, and `external`, recommend the branch strategy first:

- `$TOTAL_CHANGED` > 3: "**Commit strategy:** `$TOTAL_CHANGED` files were
  modified — use a branch and PR, even if `housekeeping: direct-push` is set.
  The setting governs every direct push to the base branch, upgrades included;
  the small-upgrade allowance below does not apply to four or more files."
- `$TOTAL_CHANGED` <= 3: "**Commit strategy:** Only `$TOTAL_CHANGED` file(s)
  changed — a direct `chore(rig): upgrade to $EXPECTED_VERSION [#N]` commit to
  `$BASE_BRANCH` is acceptable only if `housekeeping: direct-push` is set.
  With `pr-required`, use a branch and PR. With `ask`, state both routes and
  wait for the user's explicit choice; this is a commit approval gate, so keep
  it plain per `$RIG_DIR/rules/decision-prompts.md`."

If the choice changes `CLAUDE.md`, include it in `$TOTAL_CHANGED` and recount
before applying the 1–3-file allowance. Four or more files still require a PR.

When the user wants to commit, run these steps in order.

1. **Branch** (skip only for an accepted direct commit to `$BASE_BRANCH`):

```bash
cd "$REPO"
UPGRADE_BRANCH="chore/rig-upgrade-$EXPECTED_VERSION"
git checkout -b "$UPGRADE_BRANCH"
```

2. **Stage exactly the paths this upgrade wrote — never whole directories,
   never with `git add -f`.** `RIG_WRITTEN_PATHS` (filled in Phases 2–3 from
   the installer's own report) lists every file the run created, updated,
   merged, or removed. Staging directories instead would sweep in unrelated
   user edits (custom commands, `settings.json` tweaks), and force-adding
   would stage ignored files such as `.claude/settings.local.json` or turn
   `.claude/worktrees/*` checkouts into embedded repositories. `$RIG_DIR/` paths
   are staged only in `repo` mode, together with the installer's own
   bookkeeping files there (`$RIG_DIR/VERSION`, the manifest pair,
   `install-targets.json`, `contextual-tips.sh`). Ignored or unchanged paths
   are skipped. The block is safe under `set -euo pipefail` on bash 3.2:

```bash
cd "$REPO"
RIG_STAGE_PATHS=()
_rig_stage_candidate() {
  local p="$1"
  case "$p" in
    ""|.git/*) return 0 ;;
    .rig/*) [[ "$TRACKING" == "repo" ]] || return 0 ;;
  esac
  # Keep a path that exists, or one git still tracks (a Rig-removed file).
  if [[ ! -e "$p" && -z "$(git ls-files -- "$p")" ]]; then return 0; fi
  if git check-ignore -q -- "$p"; then return 0; fi
  if [[ -z "$(git status --porcelain -- "$p")" ]]; then return 0; fi
  RIG_STAGE_PATHS+=("$p")
}
for p in ${RIG_WRITTEN_PATHS[@]+"${RIG_WRITTEN_PATHS[@]}"}; do
  _rig_stage_candidate "$p"
done
RIG_REAL_STAGED=${#RIG_STAGE_PATHS[@]}
if [[ "$TRACKING" == "repo" ]]; then
  for p in .rig/VERSION .rig/memory/.rig-manifest .rig/memory/.rig-manifest.json \
           .rig/install-targets.json .rig/contextual-tips.sh; do
    _rig_stage_candidate "$p"
  done
fi
if [[ ${#RIG_STAGE_PATHS[@]} -gt 0 && "$RIG_REAL_STAGED" -eq 0 ]]; then
  # RIG_WRITTEN_PATHS named nothing that changed (e.g. the accumulators were
  # lost between shell sessions), so only VERSION/manifest bookkeeping would
  # be committed without the content it describes.
  echo "❌ Only .rig bookkeeping files would be staged; RIG_WRITTEN_PATHS names none of the upgraded files."
  echo "   Nothing staged. Re-derive RIG_WRITTEN_PATHS from Phase 2, or stage the upgrade's files explicitly."
  RIG_STAGE_PATHS=()
fi
if [[ ${#RIG_STAGE_PATHS[@]} -gt 0 ]]; then
  git add -A -- "${RIG_STAGE_PATHS[@]}"
fi
git diff --cached --stat

# Anything else changed under Rig-managed paths is listed, never auto-staged:
# installer edits that print no path (settings.json hook wiring, [REPO_ROOT]
# substitution, CLAUDE.md rewrites, the .codex/config.toml fallback merge,
# executable-bit fixes) as well as unrelated user edits. The user decides.
RIG_MANAGED_PATHSPECS=(.claude .husky .agents .codex .github .gitleaks.toml .mcp.json \
  ':(glob).opencode/commands/rig-*.md' ':(glob).opencode/skills/rig-*/SKILL.md' \
  CLAUDE.md PROJECT_BRIEF.md docs/INDEX.md docs/features 'bin/rig*')
if [[ "$TRACKING" == "repo" ]]; then
  RIG_MANAGED_PATHSPECS+=(.rig)
fi
RIG_LEFTOVER=$(git status --porcelain --untracked-files=all -- "${RIG_MANAGED_PATHSPECS[@]}" \
  ':(exclude).claude/settings.local.json' ':(exclude).claude/worktrees' \
  | awk 'substr($(0), 2, 1) != " "' || true)
if [[ -n "$RIG_LEFTOVER" ]]; then
  echo "Not staged — other changes under Rig-managed paths (review each; stage only what you intend):"
  printf '%s\n' "$RIG_LEFTOVER"
fi
```

   If the block lists unstaged changes, show them to the user and ask which,
   if any, belong in the upgrade commit; stage only the ones they name.

   If `git add` failed or `git diff --cached --stat` prints nothing, stop and
   report it — do not create a commit approval for an empty or failed stage.
   Show the staged list to the user and wait for approval.

3. **Commit** — only after staging succeeded and the user approved. Create the
   one-use approval sentinel in a separate shell call immediately before the
   commit; run the commit below in its own Bash call:

```bash
cd "$REPO"
COMMIT_OK=$(git -C "$REPO" rev-parse --git-path rig-commit-ok)
[[ "$COMMIT_OK" == /* ]] || COMMIT_OK="$REPO/$COMMIT_OK"
touch "$COMMIT_OK"
```

```bash
cd "$REPO"
RIG_COMMIT_POLICY=guarded git commit -m "chore(rig): upgrade to The Rig $EXPECTED_VERSION [#N]"
```

4. **Push, then open the PR** against the configured base branch (for an
   accepted direct commit, `git push origin "$BASE_BRANCH"` instead and skip
   the PR):

```bash
cd "$REPO"
git push -u origin "$UPGRADE_BRANCH"
gh pr create --base "$BASE_BRANCH" --head "$UPGRADE_BRANCH" \
  --title "chore(rig): upgrade to $EXPECTED_VERSION" \
  --body "Upgrades The Rig from $CURRENT_VERSION to $EXPECTED_VERSION. See CHANGELOG for details."
```

If `$UPGRADE_REPORT_PATH` is non-empty, always close the summary with the
evidence trail and the exact undo command, so the user never has to ask where
the upgrade's record went or how to reverse it:

> "**Evidence and undo**
> - Report: `$UPGRADE_REPORT_PATH`
> - Backups: `$BACKUP_DIR`
> - Roll back this upgrade:
>   `bin/rig upgrade rollback --id $UPGRADE_ROLLBACK_ID --dry-run`
>   then, to apply it:
>   `bin/rig upgrade rollback --id $UPGRADE_ROLLBACK_ID --confirm $UPGRADE_ROLLBACK_ID`
>
> Rollback restores only the paths this upgrade changed. It refuses any file
> edited since, so review the dry run before confirming. For an *interrupted*
> upgrade use `install.sh --recover` instead — that is a different operation."

If `$UPGRADE_REPORT_PATH` is empty, say instead:
> "No durable report was written, so there is no rollback candidate for this
> run. That is expected when nothing was mutated."

Then say:
> "Upgrade complete. What's next?"

---

## Troubleshooting reference

| Symptom | Fix |
|---|---|
| Installer not found | Set `RIG_INSTALLER_SRC` to the installer repository root containing `install.sh` and `<installer-repo>/templates/project/`, or run from that root |
| Installer on wrong branch | Review the selected branch and switch to the intended stable branch before updating it. |
| `settings.json` still has duplicates after upgrade | Run Phase 3b manually; edit file directly |
| `$RIG_DIR/VERSION` shows old version | Run Phase 3a fix block manually |
| A Rig-owned file wasn't updated (no prompt either) | Copy from template manually: `cp $TEMPLATES/$rel $REPO/$rel` — or, for a Rig-state logical `$rel` under stealth/external tracking, strip its logical prefix with `rig_prefix=.rig; cp "$TEMPLATES/$rel" "$RIG_DIR/${rel#"$rig_prefix"/}"` |
| Global CLAUDE.md was overwritten with placeholders | Restore from `.rig-backup/` + re-apply surgical edits |
| `git add` in hook fails with `index.lock` | Use `git update-index --add <file>` inside hooks instead of `git add` |
| `agent-upgrade` exits `3` (`status: "refused"`) | Not a failure — every safe action was still applied. Resolve each `conflicts[]` entry using its own `repair_guidance`, then re-run `/rig-self-upgrade` |
| `bin/rig doctor` reports a gate failure after upgrade | Review the failing gate's `detail` string (Phase 3d); it names the exact mismatch (e.g. hash drift, stale manifest entry) |
| `bin/rig doctor` not found | The project predates the `doctor` command — Phase 3d skips cleanly; re-run `/rig-self-upgrade` after this upgrade completes to install it |
| The upgrade landed but you want it undone | `bin/rig upgrade rollback --last --dry-run`, review the plan, then re-run with `--confirm <rollback-id>`. Restores only what this upgrade changed |
| Rollback refuses a file as "edited since the upgrade" | Working as intended — something changed it after the upgrade and rollback will not discard that. Resolve or revert the file yourself, then re-run |
| Rollback says "no upgrade reports found" | The project predates durable reports, or nothing was mutated. Use `.rig-backup/` manually |
| An upgrade was *interrupted* (killed, disk full, permission error) | Use `install.sh --recover`, not rollback — recovery restores an in-flight transaction, rollback undoes a completed one |

Full upgrade docs: `$RIG_DIR/processes/UPGRADE_WORKFLOW.md`

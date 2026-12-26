# Agent install guide

> The Rig installs Claude Code and Codex integrations plus a project-only OpenCode delivery tier for the tested V2.4.2/V2.4.5/V2.4.6/V2.5.0 runtimes. OpenCode receives generated commands and skills plus the `rig-guard`, `rig-session`, `rig-lifecycle`, and `rig-observer` project adapters; it has no Rig global layer, wrap obligation, or subagent control policy.

How to install The Rig non-interactively — exact flag combinations for every scenario.

Use this when Claude Code, Codex, or OpenCode is helping a user install or upgrade The Rig.
The installer is interactive by default; the flags below bypass all prompts.

---

## Installer flags reference

| Flag | Values | What it does |
|---|---|---|
| `--global-only` | — | Install only the global layer. Without `--global-agent`, selects the recorded layer, then Claude if `claude` is on `PATH`, then Codex if `codex` is; installs the Claude instruction layer when Claude is selected (`CLAUDE_CONFIG_DIR`, default `~/.claude/`) and the full Codex global layer (skills, brain, mirrored rules, pointer block) for `codex` or `both` |
| `--project-only` | — | Install only the project layer (target repo) |
| `--global-agent` | `claude` \| `codex` \| `both` \| `none` | Select global integrations independently; this explicit choice wins over detection. `opencode` is rejected because OpenCode has no Rig global layer |
| `--project-agent` | `claude` \| `codex` \| `opencode` \| `both` \| `all` \| comma-separated providers \| `none` | Select project integrations independently; `both` stays Claude+Codex, `all` selects all three |
| `--preflight` | — | Validate the resolved matrix and prerequisites without writing |
| `--json` | — | With `--preflight`, emit schema-versioned JSON only |
| `--target <path>` | absolute path | Project directory to install into |
| `--base-branch <name>` | branch name | Substitute the project's base branch into templates |
| `--tracking` | `repo` \| `local` \| `external` \| `stealth` | How `.rig/` is tracked in git |
| `--strategy` | `merge` \| `upgrade` \| `overwrite` \| `skip` \| `interactive` \| `agent-plan` \| `agent-upgrade` | How to handle existing files |
| `--rig-dir <path>` | absolute path | Where to put `.rig/` when using external or stealth tracking |
| `--project-name <name>` | string | Project name substituted into templates |
| `--skip-git-hooks` | — | Skip writing to `.git/hooks/` (stealth + existing Husky setup); without an active Rig `commit-msg` hook, visible guarded agent commits use the limited PreToolUse approval gate |
| `--recover` | — | Restore an interrupted transaction without applying a new version |
| `--repair-stale` | — | Audit both halves of the manifest pair and drop genuinely missing entries from both; wrong-type and symlink entries still require manual review |
| `--feature-docs` | — | Install optional feature documentation helpers |
| `--subagents` | — | Install optional subagent hook support |
| `--contribute` | — | Enable opt-in contribution helpers |
| `--notifications` | — | Install optional notification support. Global layer only: Claude gets `$CLAUDE_CONFIG_DIR/bin/rig-notify` (default `~/.claude/bin`) plus settings hooks; Codex gets `$CODEX_HOME/bin/rig-notify` when `CODEX_HOME` is set, and `~/.agents/bin/rig-notify` otherwise, invoked by the project `.codex` hook adapter |
| `--review-policy` | — | Seed root `REVIEW.md` review-policy template (opt-in, user-owned, seed-once). Creates only when absent and never overwrites or updates an existing file under any strategy. Claude Code reads root `REVIEW.md` natively (v2.1.333+); Rig review commands read it from the pinned base commit for every provider. Stealth mode excludes a seeded copy from git |

**Tracking modes:**

| Mode | `.rig/` location | git visibility |
|---|---|---|
| `repo` | Inside the project repo, committed | Visible to all contributors |
| `local` | Inside the project repo, gitignored | Local only |
| `external` | Outside the repo (explicit `--rig-dir`) | Invisible; `.rigpath` file points to it |
| `stealth` | Outside the repo (`~/.rig/projects/<name>/` default) | Zero traces in git |

**Strategy modes:**

| Strategy | Existing files | When to use |
|---|---|---|
| `merge` | Creates missing files, skips existing | Fresh install on a new project |
| `upgrade` | Updates Rig-owned files if unchanged; detects customizations | Upgrading an existing install |
| `overwrite` | Replaces all Rig-owned files unconditionally | Repair/reset |
| `skip` | Never overwrites anything | Safe read-only test |
| `interactive` | Asks per file (Custom path only) | Human-supervised, file-by-file review |
| `agent-plan` | Zero writes; emits a JSON preview of upgrade classification and guarded convergence; exits `3` if any file needs manual review | Agent/script preflight before applying an upgrade |
| `agent-upgrade` | Applies safe updates plus guarded convergence for customized Rig-owned files; emits a JSON result; exits `3` if any file was left for manual review | Agent/script-driven guarded upgrade with a machine-readable result |

`agent-plan` and `agent-upgrade` are non-interactive-only: they are accepted by
`--strategy` but never offered in the interactive "What are you doing?" menu, so
a human user can never land in agent mode by accident.

If `--global-agent` is omitted, the global layer is detected in this order: an
earlier run's recorded selection, Claude when `claude` is on `PATH`, Codex when
`codex` is on `PATH`, then Claude as a fallback. The fallback is not silent: its
next step names `--global-agent codex|both|none`, so a machine with no Claude CLI
no longer stops with only "Launch claude". A project-only run on that machine
names `--project-agent codex|opencode`. Upgrades reuse the last successful
selection from `~/.rig/install-targets.json` and the resolved project
`.rig/install-targets.json`; explicit selectors take precedence. Selecting `none`
or deselecting an agent never removes files from an earlier install.
A flagless upgrade re-selects a proven installed OpenCode project layer, while an
explicit `--project-agent` deselection lasts for that run only and the summary
names both the skip and the later restore.
When every enabled layer explicitly resolves to `none`, the command is a verified
no-op: it reports the matrix and writes neither destination files nor target metadata.
Postflight capability checks run against the selected layer; when no check applies
to that selection, the installer reports "no capability checks apply" instead of
describing an empty run as passed.

When the project target includes Codex, the installer preserves `CLAUDE.md` as the
single project-brain source and adds it to Codex's
`project_doc_fallback_filenames` in `.codex/config.toml`. Existing fallback names
and unrelated Codex settings are preserved. Codex's native `AGENTS.override.md`
and `AGENTS.md` files take precedence over configured fallback names; the installer
does not replace, rename, or remove either file.

Codex loads a project's `.codex/` layer only when that project is trusted, so the
merge is written but inert until then. The installer never refuses over this: it
reports the path and the trust action in its summary. Grant trust by opening
`codex` in the project and choosing "Trust and continue", or by running
`codex exec --trust` there. An explicitly untrusted project needs its
`trust_level` updated in `$CODEX_HOME/config.toml` instead, because `--trust`
does not override an explicit untrusted decision.

For an OpenCode project target, the installer accepts exact V2.4.2/V2.4.5/V2.4.6/V2.5.0
releases, reports other `2.4.x` and `2.5.x` releases as untested with a warning,
keeps the transitional project brain in `CLAUDE.md`, and generates Rig commands
and skills at `.opencode/commands/rig-*.md` and `.opencode/skills/rig-*/SKILL.md`.
It installs the project-scoped guard, native session binding, lifecycle observer,
and durable event observer. The V2.4.2/V2.4.5 standalone instruction fixtures
loaded `CLAUDE.md` without an explicit `instructions` setting when no
`AGENTS.md` file took precedence; the 2.4.6/2.5.0 probes did not recheck that
instruction behavior or command and skill discovery. The installer does not
write `opencode.json`, `opencode.jsonc`, user plugins, or MCP settings. OpenCode
is project-only: `--global-agent opencode` is rejected. Wrap obligations,
commit-policy parity, TUI instruction loading, and global installation remain
unverified or gated. `bin/rig doctor --json` reports those limits separately. See the
[runtime contract](opencode-runtime-contract.md) and
[parity matrix](opencode-parity-acceptance-matrix.md).

Run a read-only machine check before automation:

```bash
./install.sh --project-only --project-agent both --target /path/to/project \
  --strategy upgrade --preflight --json
```

Exit 0 means required checks passed (optional features may still be degraded),
exit 1 means a prerequisite failed, and exit 2 means the invocation or metadata
schema is invalid. The installer never installs external dependencies itself.
The same preflight evaluation runs automatically before every normal install and
aborts before the first destination write when a required prerequisite is missing.

gitleaks is resolved once, by the helper in `.husky/pre-commit`; the preflight and
the installer's final dependency summary run that helper in resolve-only mode, so
they cannot disagree with a commit about whether secret scanning is available.
`RIG_GITLEAKS_FALLBACK_DIRS` overrides the directories searched after `PATH`
(default `/usr/local/bin /opt/homebrew/bin`), and `RIG_GITLEAKS_PATH_ONLY=1`
restricts the lookup to `PATH`. See
[troubleshooting](troubleshooting.md#gitleaks-is-installed-but-the-hook-or-installer-says-it-is-missing)
for the symptoms and the exact commands.

---

## Prompts and explicit flags (issue #880)

A terminal is not, by itself, a reason to ask. The installer treats a run as
**interactive** only when stdin is a tty, no agent strategy is selected, and none of
`--strategy`, `--target`, `--project-only`, or `--global-only` was passed (or the
operator answered the intent menu, or asked for `--strategy interactive`).

With explicit flags, confirmation prompts take their documented default and say what
was chosen instead of blocking. Destructive questions default to keeping data:

| Site | Asks | Reachable with an explicit flag? | What happens now |
|---|---|---|---|
| Notification opt-in | Enable notifications? | `--strategy`/`--target`/layer flags | Global layer: default off, prints `notifications: off (non-interactive, rerun with --notifications)`. `--project-only`: `notifications: off (project-only run installs no notification helper)` — the flag is a documented no-op there |
| Installer drift check | Update / continue / exit | Any selector, including `--recover`/`--repair-stale` (they imply `--strategy upgrade`), before parsing | Warns and continues with the current version |
| Intent menu | What are you doing? | Only when `--strategy` is omitted | Still interactive; it selects the strategy, so defaulting it could silently merge instead of upgrade |
| Agent target menu | Global/project agents | Same flags | Suppressed; the global default is detected (recorded selection, then Claude on `PATH`, then Codex on `PATH`), the project default stays `claude`, or the explicit selector is used |
| Project target path | Target directory? | Same flags (non-tty piped stdin is still read) | Defaults to the current directory on a tty |
| Project name | Name? | Same flags | Directory basename |
| Base branch | Branch? | Same flags | Configured value, then `origin/HEAD`, then `main` |
| Tracking menu | repo/local/external/stealth | Same flags | An existing in-repo `.rig/` is auto-detected as repo/local on any strategy; otherwise the menu default (stealth) with its default external path. Non-tty piped answers still work |
| Breaking-changes gate | Continue upgrade? | Same flags | Default continue, and says so |
| Interactive-strategy overwrite | Overwrite this file? | `--strategy interactive` only | Still interactive: that strategy is a request to be asked per file |
| Upgrade customized file | `(o)verwrite / (s)kip / (d)iff` | `--strategy interactive` only | Still interactive: that strategy is a request to be asked per file. Every other upgrade run first converges the file partially (`--conflicts`, default `ours`): non-conflicting upstream hunks are applied, a colliding hunk keeps the user's side or writes markers, and the result is reported with a conflict report. The prompt is reached only when no partial merge is possible |
| User-owned file under `overwrite` | Overwrite it? | Same flags | Default **no** — never lose a user file; a backup is still taken when answered yes |
| sha256 unavailable | Overwrite with the new version? | Same flags | Default yes (with backup), matching piped stdin |
| Stale in-repo `.rig/` cleanup | Remove it? | Same flags | Default **keep**, unless `--tracking stealth`/`external` or `--rig-dir` explicitly requested the migration (then default remove, matching piped stdin) |
| Husky init | Run `npx husky install`? | Same flags | Default no; no external command runs |
| Component selection | Which components? | No (intent-menu Custom path only, and skipped when `--target` is given) | Unchanged |
| Self-install source cleanup | Remove `install.sh`/`templates/`/`docs/`? | Yes, when the installer runs from inside the target | Piped/CI stdin keeps the historical default (remove). A tty with explicit flags defaults to **keep** and prints the manual command. Interactive runs still get the `[Y/n]` confirm |
| Non-git target (no `--target`) | Continue anyway? | Only without `--target` | Default no, and explains why the run stopped |

`--notifications` still forces notifications on, and
`--strategy agent-plan|agent-upgrade` still behaves exactly as before (never prompts).

---

### OpenCode-only project (tested V2.4.2/V2.4.5/V2.4.6/V2.5.0)

```bash
./install.sh --project-only --project-agent opencode \
  --target /path/to/project --tracking stealth --strategy merge
```

Use `--project-agent claude,opencode` or `codex,opencode` for mixed projects;
`both` remains Claude+Codex. Run `bin/rig doctor --json` from the installed
project after installation. OpenCode commands and skills are project files;
there is no Rig-managed OpenCode global install; the project tier installs a native session-binding adapter that records runtime-reported fork/child parentage, while wrap obligations and lifecycle support remain gated.

The final next-step block follows the selected project agent, so an
OpenCode-only install is not silent:

```
  2. Open an OpenCode session in your project and run /rig-kickoff or /rig-task
     Generated commands: .opencode/commands; generated skills: .opencode/skills
```

A mixed selection prints one launch line per selected provider. When the project
already has an `AGENTS.md`, the same block adds a warning: in the verified
V2.4.2/V2.4.5 CLI that file takes precedence over `CLAUDE.md`, so the Rig brain must be
included there explicitly.

Contextual tips are delivered from the project tier for every provider. On
OpenCode, the project `rig-lifecycle` adapter adds at most one tip at the first
model request of a user session, reading the same local catalog the Claude Code
and Codex session-start hooks use; subagent sessions receive none. See
[Rig tips](rig-tips.md) for the catalog, triggers, and controls.

---

### 1 — First-time global install (once per machine)

```bash
cd ~/tools/the-rig
./install.sh --global-only --strategy merge
# Claude targets only — fill in the "## Stack defaults" and "## Personal context" sections:
$EDITOR "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/CLAUDE.md"
```

The Claude global layer installs `CLAUDE_CONFIG_DIR/CLAUDE.md` (default
`~/.claude/CLAUDE.md`), the on-demand rules under `CLAUDE_CONFIG_DIR/rig-rules/`,
`CLAUDE_CONFIG_DIR/skills/`, and the global bootstrap command at
`CLAUDE_CONFIG_DIR/commands/rig-self-upgrade.md` when the selection includes Claude
(selected when `claude` is on `PATH` with no explicit selector and no earlier
recorded selection). That instruction file and its
`rig-rules/` remain Claude Code's own. When the selection includes Codex (`--global-agent
codex` or `both`), 6 personal skills are generated under `$CODEX_HOME/skills/` when
`CODEX_HOME` is set, and under `~/.agents/skills/` otherwise, including the matching
`$rig-self-upgrade` bootstrap skill. The same selection installs a Rig-owned brain at
`$CODEX_HOME/rig/global.md` (`~/.agents/rig/global.md` when `CODEX_HOME` is unset),
mirrors the four
on-demand rules beside it, and merges one managed pointer block into
`$CODEX_HOME/AGENTS.md` (the Codex instruction root; `~/.codex/AGENTS.md` when
`CODEX_HOME` is unset). The block names the brain
path; Codex does not inline the brain, and `AGENTS.override.md` takes precedence.
OpenCode has no Rig global layer (its runtime
still loads its own global config root), and `--global-agent opencode` is rejected.
Selecting both agents installs both delivery surfaces while project workflows remain
shared across all projects on the machine. Run this once per machine, not per project.

#### Provider configuration roots

The installer resolves each provider root once and uses it for the install
destination, the global manifest, the upgrade comparison, and `rig doctor`:

| Provider | Environment override | Default |
|---|---|---|
| Claude Code | `CLAUDE_CONFIG_DIR` | `~/.claude` |
| Codex | `CODEX_HOME` | Two roots when `CODEX_HOME` is unset: `~/.codex` is the instruction root (`AGENTS.md`, `config.toml`), and `~/.agents` is the Rig artifact root (brain at `rig/global.md`, mirrored `rig-rules/`, generated skills, notification helper, and manifest). When set, `CODEX_HOME` is both roots |

When an override is set, the installer never writes the legacy path. An
upgrade with a relocated root reads the existing `~/.claude` or `~/.agents`
manifest as its baseline, so unchanged files update in place and customized
files are still preserved instead of being treated as untracked. `rig doctor`
fails `provider_config_roots` when a manifest and the provider config root
disagree.

#### Delivery roots and runtime skill discovery

`--global-agent` and `--project-agent` independently select which providers
receive The Rig's global and project delivery layers. They select install
destinations; they do not filter the skill sources a provider discovers at
runtime. To install both layers, omit `--global-only` and `--project-only`; when
the same provider is selected in both layers, it receives Rig skills at both
its global and project roots. The word `both` in either provider selector means
both providers for that layer, not both runtime skill scopes.

`--global-only` and `--project-only` skip the other layer for that run; they do
not remove files installed by an earlier run. The Rig preserves those files and
reports their paths so you can review them before changing the selected scopes.

| Host | Global/user skill roots | Project skill roots | Picker and visibility controls |
|---|---|---|---|
| Codex | `$HOME/.agents/skills` (the discovery guide's user root; `CODEX_HOME` can relocate Codex state) | `.agents/skills` in the current directory and its ancestors through the repository root | Type `$name` to mention a skill or `/skills` to browse skills. `skills.config` disables by exact name (all matching skills) or absolute `SKILL.md` path (one file); the last matching rule wins. Project `.codex/config.toml` is read only for trusted projects. [Skill discovery and controls](https://learn.chatgpt.com/docs/build-skills?kbid=111697) · [Config reference](https://learn.chatgpt.com/docs/config-file/config-reference) |
| Claude Code | `~/.claude/skills` for local terminal sessions, plus managed and account-synced sources where configured | `.claude/skills` from the current directory through its parents to the repository root | The `/` menu combines skills, legacy `.claude/commands/` files, and built-in commands. `skillOverrides` visibility is name-level; a personal same-name skill takes precedence over a project skill. [Skill locations and precedence](https://code.claude.com/docs/en/skills) |
| OpenCode | `~/.config/opencode/skills`, plus global compatibility roots `~/.claude/skills` and `~/.agents/skills` | `.opencode/skills`, plus project compatibility roots `.claude/skills` and `.agents/skills` in the directory tree | Slash commands come from command definitions; skills are advertised to the model and loaded by ID or `@skill-id`. Visibility controls are ID-level: `opencode/autoinvoke: false` hides from the model list but permits explicit loading; a denied `skill` permission hides and blocks that ID. [Skill discovery and visibility](https://opencode.ai/docs/skills/) · [Slash commands](https://opencode.ai/docs/commands/) · [Permissions](https://opencode.ai/docs/permissions/) |

These hosts can combine global/user and project skill sources, so a skill
selector may show entries from both. A slash-command list may instead combine
commands and built-ins; it is not necessarily a skill inventory. The Rig reads
its own install manifests for `/rig-skills` (Codex `$rig-skills`) and will show
each Rig-provided skill's source scope, manifest-recorded path, and saved global
and project provider targets. It does not inventory unrelated user or plugin
skills and does not write host-owned skill preferences.

When OpenCode finds the same skill ID in multiple roots, the later-registered
source supplies the loaded definition; a project `.opencode/skills` entry can
therefore override an earlier global or compatibility entry. Different IDs,
such as a legacy name and its `rig-` prefixed name, remain separate. Codex may
list same-name skills from project and user roots separately, while Claude's
same-name personal skill takes precedence over a project skill in its combined
slash menu. The inventory reports Rig manifest and saved installer-target
state, but it does not evaluate each host's visibility preferences or predict
the final selector contents.

---

### 2 — New project (committed `.rig/`)

For solo projects where The Rig files are committed to the repo:

```bash
cd ~/tools/the-rig
./install.sh \
  --project-only \
  --target /path/to/project \
  --tracking repo \
  --strategy merge \
  --project-name "MyProject"
```

---

### 3 — New project (local `.rig/`, gitignored)

For shared repos where you want `.rig/` on disk but invisible to git:

```bash
cd ~/tools/the-rig
./install.sh \
  --project-only \
  --target /path/to/project \
  --tracking local \
  --strategy merge \
  --project-name "MyProject"
```

---

### 4 — New project (stealth — zero git traces)

For shared repos where teammates must never see any Rig files:

```bash
cd ~/tools/the-rig
./install.sh \
  --project-only \
  --target /path/to/project \
  --tracking stealth \
  --strategy merge \
  --project-name "MyProject"
```

`.rig/` goes to `~/.rig/projects/MyProject/` by default. Use `--rig-dir` to override:

```bash
./install.sh \
  --project-only \
  --target /path/to/project \
  --tracking stealth \
  --rig-dir ~/.rig/projects/custom-name \
  --strategy merge \
  --project-name "MyProject"
```

---

### 5 — New project (external directory)

For repos where `.rig/` lives outside but isn't fully hidden:

```bash
cd ~/tools/the-rig
./install.sh \
  --project-only \
  --target /path/to/project \
  --tracking external \
  --rig-dir ~/.rig/projects/my-project \
  --strategy merge \
  --project-name "MyProject"
```

---

### 6 — Upgrade existing install

Pull the latest Rig source, then upgrade the project layer:

```bash
cd ~/tools/the-rig
git pull

./install.sh \
  --project-only \
  --target /path/to/project \
  --strategy upgrade
```

The upgrade strategy auto-updates Rig-owned files (hooks, commands, processes) when
unchanged, detects customizations and prompts, and always skips user-owned files
(`CLAUDE.md`, `rules/`, `memory/`, `.github/`).

When Claude is the selected global layer, the global `CLAUDE.md` is user-owned,
with one deterministic exception: when it
still matches a known shipped pre-split template **exactly**, the upgrade replaces
it with the current core and the on-demand `rig-rules/` files. Every other brain
is preserved. A customized (or otherwise unrecognized) brain gets the new core
written beside it as `CLAUDE.md.rig-new`, plus the exact `diff -u` command to
merge it yourself; the installer never rewrites the brain itself.

The installer and `rig doctor` project the manifest pair as the union of the
classic flat manifest (`$RIG_DIR/memory/.rig-manifest`) and its JSON companion
(`$RIG_DIR/memory/.rig-manifest.json`), ignoring unsafe relpaths. A missing
row present in either half is reported stale, and `--repair-stale` removes it
from both. A legacy flat-only manifest without a JSON sidecar is still audited
and its missing flat row removed; normal upgrade bookkeeping (for example
writing `.rig/VERSION`) may create or rewrite the sidecar for other entries
before the audit runs. `rig doctor`'s command and Codex-skill expected sets
use the same union, so a stale flat-only alias is reported consistently before
repair and clears after it. Retiring a Rig artifact also drops its rows from
both halves when the old file is already missing or archived. The installer
still reports wrong-type and symlink findings as manual-review items.

An incoming file whose bytes already equal the installed copy converges
instead of being reported customized. For `.rig/contextual-tips.sh`, an exact
template match promotes an unproven or user-owned manifest record to
`owner=rig` with the current baseline and reports it updated (an already
Rig-owned match is reported up to date), exits 0, and never writes a
`.rig-new` sidecar; differing catalog bytes keep the preserve-and-sidecar
behavior.

---

### 7 — New machine setup

When re-cloning a project that already has The Rig installed:

```bash
# 1. Clone The Rig to a permanent location
git clone https://github.com/laudtetteh/the-rig.git ~/tools/the-rig

# 2. Install the global layer
#    Without --global-agent: recorded selection, then Claude on PATH, then
#    Codex on PATH. Pass --global-agent claude|codex|both|none to override.
cd ~/tools/the-rig
./install.sh --global-only --strategy merge

# 3. Claude targets only: fill in the "## Stack defaults" and "## Personal context" sections of the global brain
$EDITOR "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/CLAUDE.md"

# 4. Clone your project
git clone <project-url> ~/code/my-project

# 5. Re-run the project installer (wires hooks, restores local files).
#    Use the tracking mode the project was originally installed with.
./install.sh \
  --project-only \
  --target ~/code/my-project \
  --tracking <repo|local|external|stealth> \
  --strategy merge
```

Pick `--tracking` to match the original install — a fresh clone cannot tell you:

- **repo** — `.rig/` is committed, so it arrives with the clone.
- **local** — `.rig/` was excluded from git and does not arrive with the clone;
  restore it from a backup or re-create it with this command.
- **stealth** or **external** — the Rig directory lives outside the repo, and
  `.rigpath` is excluded through `.git/info/exclude`, so neither the directory
  nor `.rigpath` exists in a fresh clone. Restore the Rig directory from a
  backup, sync, or the old machine (stealth defaults to
  `~/.rig/projects/<project-name>/`), then pass `--rig-dir <that path>` (and the
  original `--project-name` for stealth) so the installer writes a new
  `.rigpath` pointing at it. External tracking always needs `--rig-dir`. On the
  old machine, `cat <project>/.rigpath` shows the path that was in use.

---

### 8 — Both layers at once (fresh machine, fresh project)

```bash
cd ~/tools/the-rig
./install.sh \
  --target /path/to/project \
  --tracking repo \
  --strategy merge \
  --project-name "MyProject"
# (omitting --global-only and --project-only runs both layers)
```

---

### 9 — Agent-driven guarded upgrade

For a calling agent or script that needs a machine-readable preview before
applying an upgrade, run `agent-plan` first, inspect the JSON, then run
`agent-upgrade`:

```bash
cd ~/tools/the-rig
git pull

# 1. Read-only preview — zero writes and no upgrade report, prints one JSON
#    document, exits 3 if anything would need manual review.
./install.sh --project-only --target /path/to/project --strategy agent-plan

# 2. If the plan's "status" is "success", apply safe updates plus guarded
#    convergence and get a JSON result back. When a durable report is written,
#    the result includes report_path and rollback_id.
./install.sh --project-only --target /path/to/project --strategy agent-upgrade
```

Both commands exit `0` with `"status": "success"` when nothing needs manual
review, and exit `3` with `"status": "refused"` when at least one artifact is
customized or conflicting. On exit `3`, read the JSON's `conflicts[]` array —
each entry has `path`, `reason`, and `repair_guidance` — and present those
fields verbatim to the user rather than inventing guidance text. Full JSON
schema, exit-code table, and classification semantics:
`.rig/processes/UPGRADE_WORKFLOW.md`'s "Agent-driven upgrade contract" section.

When `agent-upgrade` writes a durable report, scripted callers should read
`report_path` and `rollback_id` from the JSON result. The report schema and the
rollback command depend on which layer wrote the report:

- A **project report** under `$RIG_DIR/upgrade-reports/` has top-level
  `target`, `tracking`, `metadata`, and `changes[]`. The rollback id is the
  confirmation token for `bin/rig upgrade rollback --id <rollback_id> --dry-run`
  followed by
  `bin/rig upgrade rollback --id <rollback_id> --confirm <rollback_id>`.
- A **global report** under `$HOME/.rig/upgrade-reports/` has top-level
  `"layer": "global"`, `origin_project`, `provider_selection`,
  `roots.claude`/`roots.codex`, `coverage`, and `changes[]`. Roll back with
  `bin/rig upgrade rollback --global --id <rollback_id> --dry-run` followed by
  `bin/rig upgrade rollback --global --id <rollback_id> --confirm <rollback_id>`.
  Only the latest global report is eligible, and global rollback verifies every
  recorded global root, artifact, and manifest pair against the report's
  poststate.

A manifest entry whose `base_revision` claims an installer version newer
than the one currently running is treated the same way as any other
unresolved finding: both commands refuse (exit `3`) with repair guidance,
rather than silently trusting a future or bogus revision claim.

---

## Agent-guided install selection

The downstream `/rig-install`, `$rig-install`, and OpenCode `rig-install` command adapters were retired.
Use this document directly when an agent needs guided install selection: collect
the target project path, tracking mode, agent target, and strategy, then emit the
exact `install.sh` command for review before running it.

---

## Post-install checklist

After any install, verify:

```bash
# Claude hooks are executable
ls -la /path/to/project/.claude/hooks/

# Git hooks are executable — repo, local, or external tracking
ls -la /path/to/project/.husky/
# Git hooks are executable — stealth tracking (no .husky/ is written)
ls -la /path/to/project/.git/hooks/pre-commit /path/to/project/.git/hooks/commit-msg \
  /path/to/project/.git/hooks/post-commit /path/to/project/.git/hooks/post-merge \
  /path/to/project/.git/hooks/filter-commit-message-inplace.sh
# commit-msg refuses every commit if filter-commit-message-inplace.sh is missing

# settings.json wired
cat /path/to/project/.claude/settings.json | grep pre-tool

# Provider-neutral health check from inside the project
cd /path/to/project && bin/rig doctor --json
```

Skip the Git hook checks when the install used `--skip-git-hooks` or declined
Git hooks. `/rig-status --health` in Claude Code or OpenCode, or
`$rig-status --health` in Codex, gives the same check as a readable report.

For stealth/external installs, also confirm:
```bash
# .rigpath exists and points to the right place
cat /path/to/project/.rigpath

# No Rig traces in git status
git -C /path/to/project status
```

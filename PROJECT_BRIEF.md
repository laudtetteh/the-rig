# Project Brief: The Rig

---

## What is this?

**One-liner:** A workflow system that makes Claude Code and Codex sessions consistent, recoverable, and production-safe across any project.

The shared `.rig` workflow is provider-neutral. Claude commands/hooks and Codex skills/hooks are adapters over that layer; provider-native lifecycle and configuration details remain explicitly labeled.

**Problem statement:** Agent sessions are stateless and ephemeral. Without structure, every Claude Code or Codex session starts from scratch: no memory of what was built, no enforced process for shipping, no protection against common mistakes (committing secrets, writing to wrong directories, making architectural decisions without review). Left unchecked, an AI coding agent is fast but fragile — great for individual files, unreliable for multi-session projects.

**Solution:** The Rig installs a persistent memory system, governed process workflows, provider adapters that enforce safety rules, and command/skill surfaces that implement consistent patterns (task intake, PR shipping, session wrap). The installer is a single Bash script that scaffolds these files into any project. Once installed, the agent follows The Rig's processes rather than improvising — producing consistent, auditable results across sessions.

---

## Who is it for?

**Primary user:** Developers using Claude Code or Codex as an AI coding tool on real projects — not demos, not one-off scripts.

**Secondary user:** Teams where engineers use Claude Code and/or Codex on a shared repo; The Rig's stealth mode keeps it invisible to teammates who don't use it.

**Scale at launch:** Solo developers and small teams (1–5 engineers), including concurrent sessions across supported agents.

---

## What it ships

The Rig is actively developed; the current release is recorded in [`VERSION`](VERSION). These are the shipped components:

### Installer (`install.sh`)
- Single-file Bash installer with seven strategies: merge (new install), skip,
  overwrite, upgrade, interactive, plus agent-driven `agent-plan` (read-only JSON
  preview) and `agent-upgrade` (applies safe convergence, JSON result, exit 3 on
  any unresolved conflict)
- Manifest tracking (SHA256 of all installed files, plus a JSON companion
  carrying per-artifact provenance: `owner`/`source`/`generator`/`provider`/
  `base_revision`) — upgrade strategy detects user customizations before
  overwriting; historical merge bases are proven by SHA256 equality against
  release-tagged template content, while `base_revision` only orders the scan
- Stealth mode: Rig runtime/config paths (`.rig/`, `.claude/`, `.agents/`,
  `.codex/`) are git-excluded; `.rig/` is external by default, while an
  explicit in-checkout `--rig-dir` keeps it in the project. Public files such
  as `PROJECT_BRIEF.md` and `.github/` may remain tracked. Hooks in
  `.git/hooks/` are manifest-tracked and backed up under agent-driven upgrades
- Non-interactive mode (`--strategy`, `--target`, `--tracking`, `--base-branch`
  flags, plus repair/recovery and feature toggles) for scripting and CI
- Self-install detection, `[BASE_BRANCH]` and `[REPO_ROOT]` placeholder substitution
- A Bats test suite, sharded in hosted CI

### Project layer (scaffolded into target projects)
- **Memory system**: `PROGRESS.md` (auto-logged by post-commit hook), `ERRORS.md`, `PROJECT_CONVENTIONS.md` (approved rules), `CONTEXT_SNAPSHOT.md` (written by `/rig-session-end`), `DECISIONS.md`, `RIG_GAPS.md`
- **Processes**: ten process files covering task intake, work modes, sprint
  planning, multi-lane board operation, shipping, debugging, connector
  preflight, upgrades, post-merge housekeeping, and Rig gaps triage
- **Command/skill adapters**: Claude slash commands are generated as corresponding Codex `$name` skills from one canonical source
- **Agent hooks**: canonical Claude handlers plus a Codex hook manifest/adapter enforce the same safety and lifecycle contracts
- **Git hooks**: `pre-commit` (gitleaks secret scanning), `commit-msg` (tool footer removal, Conventional Commits, tracker references and guarded-commit approval), `post-commit` (late-footer checks and progress stubs), `post-merge` (merge reminder)
- **Configurable project settings**: `issue-tracking`, `secret-scanner`, `commit-cleanup`, `base-branch`, `housekeeping`

### Global agent layers
- Claude: `~/.claude/CLAUDE.md`, personal skills, and
  `~/.claude/commands/rig-self-upgrade.md`
- Codex: generated personal skills under the Rig artifact root
  (`$CODEX_HOME/skills/` when set, `~/.agents/skills/` otherwise), including the
  global `$rig-self-upgrade` bootstrap skill, plus a Rig-owned `rig/global.md` brain,
  mirrored `rig-rules/`, and one managed pointer block in `$CODEX_HOME/AGENTS.md`
  (the Codex instruction root, default `~/.codex`)

---

## Current upgrade architecture highlights

- **Agent-driven convergence**: `agent-plan`/`agent-upgrade` strategies with a
  JSON result contract and exit-3 refusal semantics; `/rig-self-upgrade` now wires
  its Phase 2 to this orchestrator via `--mode=agent` (default) / `--mode=classic`
- **Global-first upgrade bootstrap**: `/rig-self-upgrade` and `$rig-self-upgrade` refresh
  the preferred installer checkout first, then load the latest workflow text
  before mutating project layers.
- **Manifest provenance**: `base_revision`/`generator`/`provider` fields on every
  manifest entry, plus future/bogus `base_revision` gating. `base_revision` is
  not trusted as a lookup key; matching content hashes prove the historical base.
- **Fixed stealth-exclusion coverage**: every generated launcher sibling under
  `bin/` is now git-excluded (closes a leak affecting real installed projects)
- **Complete transaction/backup coverage**: direct-writer mutations (including
  `.claude/settings.json` merges) are now journaled and recoverable
- **Safe stealth `.git/hooks/` lifecycle**: hooks are manifest-tracked, backed
  up before overwrite, and agent-upgrade refuses on customization
- **`bin/rig doctor`**: postflight gates documented in `docs/customizing.md`,
  including manifest provenance, stealth status, Codex parity/runtime, tracker,
  and upgrade-pattern checks

---

## Not in scope

- GUI or web interface
- Cloud sync of memory files
- Native Windows support (POSIX Bash; WSL2 works)
- Providers beyond Claude Code and Codex

---

## Stack

| Layer | Choice |
|---|---|
| Installer | Bash entry point with Python 3 helpers for structured merges and generation; `set -euo pipefail` |
| Templates | Markdown (commands, processes, rules) + Bash (hooks) |
| Tests | bats-core |
| CI | GitHub Actions |
| Hosting | GitHub (source only — no server) |

---

## Constraints

**Timeline:** Ongoing — shipped, actively maintained

**Must NOT use:** Runtime dependencies beyond Bash, Python 3, standard command-line utilities, and `git`; `gh` and `gitleaks` are optional for their respective workflows

**Existing code:** This IS the existing code — `install.sh` in this repository.

---

## Success metrics

- Upgrade path never breaks an existing install
- The complete Bats suite passes on every commit through hosted CI, the authoritative
  complete-suite gate
- A new user can install The Rig and complete a first Claude `/rig-task` → `/rig-ship` or Codex `$rig-task` → `$rig-ship` cycle without reading docs
- Memory survives context compaction — next session picks up exactly where the last one left off

---

## Open questions / backlog themes

- [ ] Provider-neutral project brain migration from provider-named instruction
      files to the `.rig/project.md` model described in
      `docs/provider-neutral-project-brain.md`

# Command: /rig-doc-list

Show the documentation index for this project without loading full doc files.

## What this does

> **Project docs resolution:** Documentation lives in the project tree even when
> `$RIG_DIR/` uses stealth or external tracking. Resolve the project root before
> reading any doc paths.
> ```bash
> REPO=$(git rev-parse --show-toplevel)
> DOCS_DIR="$REPO/docs"
> ```

1. Read `$DOCS_DIR/INDEX.md`.
   - If absent: say "No `<repo>/docs/INDEX.md` found. Create one with a one-liner per file in `<repo>/docs/`. Use `features/` only for product feature traces. Use `runbooks/` for repeatable operational procedures, `reports/` for one-off validation/audit/status reports, `spikes/` for research packages, and `agent-ops/` for Rig/Claude/Codex/browser/MCP operating notes."
2. Display the table.
3. Use the decision contract at `$RIG_DIR/rules/decision-prompts.md`:

   ```text
   DECISION — Which doc should I load into context?
   1. `docs/INDEX.md` (Recommended) — the index names every doc
   2. The most recently modified doc under `docs/`
   3. Type your own answer: name the doc or path
   ```

## Usage

```
/rig-doc-list
```

## When to use

Before loading a doc file — use this to identify which file covers the topic you need
without loading large files unnecessarily.

## Notes

- Reads `$DOCS_DIR/INDEX.md` only — does not scan or read the doc files themselves
- The index is maintained manually; update it when a doc is added or its scope changes
- New non-feature docs should use clear category folders: `runbooks/`,
  `reports/`, `spikes/`, `agent-ops/`, `records/`, or a project-specific
  category listed in `<repo>/docs/INDEX.md`
- `<repo>/docs/features/` is not a catch-all bucket; feature traces only belong there
- **Do not display `$DOCS_DIR/features/README.md` here.** Feature docs are a separate
  system managed by `/rig-doc-feature` and `/rig-feature-context` — `/rig-doc-list` shows the
  general docs index only.

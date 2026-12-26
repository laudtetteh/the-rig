# Issue #1215 — sticky housekeeping marker revalidation

## Revalidation (2026-12-26, 408dca3)

Revalidated against base `408dca3` in this worktree with a focused temp fixture
copying the shipped `bin/rig`, `rig-path.py`, `rig-session-resolve.py`,
`session-start.sh`, and `prompt-submit.sh`.

Root cause still present at `408dca3`:

1. **Codex unscoped PROGRESS stub preserves `.wrap-needed`.**
   - Bind a Codex session, `session obligation mark --kind wrap`, add an
     untagged `Auto-logged by post-commit hook` PROGRESS stub, then run
     `session obligation clear --kind wrap --adopt-legacy-if-marker-token <token>`.
   - Result: exit 0, `{"legacy_preserved": true, "cleared_global": false}`, and
     `.wrap-needed` remains with `unscoped_progress=<uuid>`.
   - `session-start.sh` classifies that marker `legacy` and re-emits
     “The last session ended without running `$rig-session-end`” on every later
     session, even though wrap cleared the session's anchor.
2. **Other-anchor marker is silent in hooks but static brain warns on bare existence.**
   - `anchor=<other-session>` in `.wrap-needed` produces no wrap warning from
     `session-start.sh` or `prompt-submit.sh`, confirming #1170's hook fix.
   - The global and project brains still say `If
     $RIG_DIR/memory/.wrap-needed exists: say exactly ...`, so the static
     fallback attributes the other session's marker to every session.
3. **Legacy/empty wrap marker warns and plain clear refuses.**
   - Empty `.wrap-needed` triggers the hook warning and
     `session obligation clear --kind wrap` returns exit 3 with
     `{"reason": "legacy_adoption_required", "no_write": true}` and no recovery
     detail.
4. **Post-merge owner/merge mismatch refuses and leaves unconditional warnings.**
   - Marker `merge_sha=oldmerge`, `anchor=<other-session>`:
     - clear with verified `--merge-sha newmerge` → exit 3, `merge_mismatch`;
     - clear with matching `oldmerge` → exit 3, `marker_owner_mismatch`.
   - Marker remains, and both `session-start.sh` and `prompt-submit.sh` warn
     unconditionally on `[[ -f POST_MERGE_PENDING ]]`. No adoption/repair path
     exists for an older verified merge or another session's same-SHA marker.

Code citations checked against `408dca3`:

- `templates/project/bin/rig` `session_obligation()` —
  `pending_unscoped_stub` sets `reviewed=False` and appends
  `unscoped_progress=...`; post-merge clear rejects `merge_sha` and anchor
  mismatches without a recovery option.
- `templates/project/.claude/hooks/stop.sh:114-144,235-237` — untagged stub
  writes `unscoped_progress`; native SessionEnd can recreate wrap reminders.
- `templates/project/.claude/hooks/session-start.sh:460-471` and
  `templates/project/.claude/hooks/prompt-submit.sh:340-349,502-513` — wrap
  classification exists, post-merge warning is bare `-f`.
- `templates/global/CLAUDE.md`, `templates/global/rig/global.md`,
  `templates/project/CLAUDE.md` — existence-only fallback rules.
- `templates/project/.husky/post-merge` — single-owner, single-SHA marker writer
  (unchanged by this fix).
- `templates/project/.claude/commands/rig-session-end.md` and
  `rig-post-merge.md` — partial-clear and owner-mismatch recovery were not
  documented.

Related issues/PRs checked: #1215 is open and not duplicated; #1170 is closed
(hook anchor scoping; static brain and project-only marker behavior remained
sticky); #607 is closed (exact marker reconciliation; no older/other-owner
adoption path existed). No existing decision or PR in this base fixes these
paths.

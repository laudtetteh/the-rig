# Command: /rig-handoff

Review unfinished work, prepare a concise session close-out, and show a handoff prompt in chat.

## What this does

Run the close-out sequence only with the user's existing permission for each write. The command itself does not authorize tracker writes, post-merge housekeeping, or session finalization.

## Usage

```
/rig-handoff [--preferences]
```

| Flag | Effect |
|---|---|
| `--preferences` | Show the session preferences and working style section in Step 5. Without it, the section and its heading are omitted entirely. |

## Step 1 — Decide whether this is a stopping point

Use the current conversation and `/rig-next` to list unfinished work, open approvals, unresolved decision-ledger entries, live `/rig-watch-ci` watchers, and the next action. Say whether the session is at a logical stopping point. If it is not, identify what must finish first and stop before finalizing the session.

## Step 2 — Resolve every unfinished item

For each unfinished item, identify the owning active task or create a proposed task draft. Before creating or changing a tracker item, show the exact tracker, title, body, labels, and repository and wait for approval of that specific write. Do not file a GitHub issue from an unverified claim. Include every open item from the session decision ledger and every active task card's `## OPEN DECISIONS` block: mark an ID open only when it matches the current session's ledger output, and mark other IDs `unverified` rather than resolved. Carry unresolved ledger IDs and questions into the handoff prompt. Close ledger entries only after the user has answered them, using the existing ledger with that answer; never self-resolve or close an entry on the agent's own inference.

## Step 3 — Run the full accuracy audit

Run `/rig-audit-claims --full`. Reproduce technical claims and present its stale/valid/uncertain table. Apply verified local fixes under the normal test and review gates. Keep tracker writes, release actions, and changes outside the audited scope behind their existing approval requirements.

## Step 4 — Ask before housekeeping or finalization

If `.post-merge-pending` exists, explain what merge remains to process and ask whether to run `/rig-post-merge`. Run it only after the user explicitly agrees. After post-merge is complete, ask separately before running `/rig-session-end`; `/rig-session-end` may update project memory and complete the exact session. If the user does not agree, leave the flag or session state untouched and report the next action.

## Step 5 — Show one handoff prompt in chat

### Opt-in section — session preferences and working style

Show this section only when the user invoked the command with `--preferences`. Without the flag, omit the section and its heading entirely: do not print `none observed`, a placeholder, or an empty heading.

With `--preferences`, display a section titled **Session preferences and working style** before the handoff prompt. Derive it from this conversation only. Include only what the user stated or corrected — never infer a preference from the agent's behaviour, the agent's own suggestions, or the shape of the work.

Collect three kinds of item:

- **Repeated instructions** — an instruction the user gave more than once. Quote it and state how many times it appeared.
- **Corrections** — a point where the user corrected the agent or changed its approach. Quote the correction.
- **Stated preferences and working style** — a durable preference the user stated about verbosity, ordering, risk tolerance, tooling, or naming. Keep it distinct from a one-off constraint that applies only to this task.

For every item, print exactly one classification:

- `codified (<file or rule path>)` — the preference already lives in that file or rule; name it.
- `propose codification (offer /rig-learn with target <path>)` — no file holds it yet. Offer `/rig-learn` with the narrowest target path; do not run it and do not write the target.
- `session-scoped (not durable)` — the instruction or constraint applies only to this task or session. Do not present it as a preference.

If the session produced no repeated instruction, correction, or stated preference, print `none observed` inside the section. The section appears only with `--preferences`.

Example shape (illustrative; do not copy these items):

```
### Session preferences and working style
- Repeated instruction (2×): "run the focused test file, not the full suite" — codified (`$RIG_DIR/rules/verification.md`)
- Correction: "fail closed instead of adding a fallback" — propose codification (offer /rig-learn with target `$RIG_DIR/rules/coding-standards.md`)
- "Use the hotfix branch for this release" — session-scoped (not durable)
```

This section is display-only, exactly like the handoff prompt: it never edits `PROJECT_CONVENTIONS.md`, a skill, a rule, or any other file. Offering `/rig-learn` is an offer, not a write; saving an item requires the user's separate approval through that command.

The handoff prompt is display-only: write a short prompt in chat that points the next agent to the repository's resolved `$RIG_DIR/memory/CONTEXT_SNAPSHOT.md` and active task cards. Include only the scope the user actually stated and any exact pending approval. Do not restate the full snapshot, create a new issue, or write a prompt file by default.

A handoff is also where a still-running watcher becomes visible. Read the registry before writing the prompt:

```bash
WATCH_REGISTRY="$RIG_DIR/memory/.rig-watch"
if [ -d "$WATCH_REGISTRY" ]; then
  python3 - "$WATCH_REGISTRY" <<'PY'
import json
import os
import sys

registry = sys.argv[1]


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


for name in sorted(os.listdir(registry)):
    if not name.endswith(".json"):
        continue
    try:
        with open(os.path.join(registry, name), encoding="utf-8") as handle:
            data = json.load(handle)
    except (OSError, ValueError):
        print("- %s: unreadable entry" % name)
        continue
    pid = data.get("pid")
    owner = str(data.get("anchor") or "")[:8] or "unattributed"
    state = "running" if isinstance(pid, int) and alive(pid) else "stale (dead pid)"
    print("- %s: pid %s, session %s, %s; status %s; log %s" % (
        name, pid, owner, state,
        data.get("status_file") or "-", data.get("log_file") or "-"))
PY
fi
```

Name each live watcher, its owner, and its artifact paths in the handoff prompt so
the next session can read the current state or stop it deliberately. Report a
watcher owned by another session as that session's; never stop it from a handoff.
A stale entry (dead pid) is reported as stale and left for `/rig-session-end` or
`rig doctor` to clean. The handoff never signals a process and never removes a
registry entry.

If the user explicitly asks to save the prompt, overwrite only `$RIG_DIR/memory/NEXT_SESSION_PROMPT.md` after showing the exact content. Never create dated copies or save the prompt elsewhere.

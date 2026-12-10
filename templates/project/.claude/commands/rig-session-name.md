# Command: /rig-session-name

Suggest or update the current session name using the single canonical generator. This
command can run at any point; it does not wrap or complete the session.

## Steps

1. Read `$RIG_DIR/rules/session-naming.md` completely. Resolve `REPO` and `RIG_DIR`
   using the installed Rig path (`.rigpath` when present).
2. From the current conversation, enumerate every completed or merged work unit
   since the session began, including work recovered after compaction. Include a
   milestone only when established in this session. Do not infer missing facts from
   project history. If the current session is a continuation, the generator may add
   evidence only from its validated exact parent chain.
3. Confirm the evidence list is complete. Capture the shared generator result; do
   not construct a name or tier yourself:

   ```bash
   if ! NAMING_JSON=$(printf '%s\n' "$NAMING_EVIDENCE_JSON" | \
     "$REPO/bin/rig" session-name suggest --json); then
     printf 'Session naming stopped: %s\n' "$NAMING_JSON" >&2
     exit 1
   fi
   NAMING_NAME=$(printf '%s' "$NAMING_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["name"])')
   NAMING_ANCHOR=$(printf '%s' "$NAMING_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("session_anchor") or "")')
   printf '**Suggested session name:**\n`%s`\n' "$NAMING_NAME"
   ```

   The JSON has `complete:true`, optional `milestone`, and `units` with `id`,
   `type`, `area`, `summary`, and `refs`. If the tool fails closed or the list
   cannot be verified as complete, explain what is missing and do not suggest a
   complete name. If `NAMING_ANCHOR` is empty, label this as a conversation-only
   suggestion; do not offer a session-file update or call the writer.
4. For an exact active anchor, present the returned `name` for confirmation or
   editing. Never apply it automatically. Preserve any user-supplied name verbatim.
5. After confirmation, if and only if `NAMING_ANCHOR` is nonempty, resolve again
   and verify the identity is unchanged. Use only the atomic writer, passing the
   confirmed string as one opaque argument:

   ```bash
   [[ -n "$NAMING_ANCHOR" ]] || exit 1
   "$REPO/bin/rig" session-name set --tentative "$CONFIRMED_NAME" # early
   "$REPO/bin/rig" session-name set --final "$CONFIRMED_NAME"     # later
   ```

   Run only the appropriate one. The writer rechecks project, provider, native id,
   anchor, lifecycle, and lock state. Never write names to `CONTEXT_SNAPSHOT.md`.

If no meaningful work is attributable yet, report that no reliable name can be
suggested. End with the session anchor, proposed/confirmed name, and whether it was
written.

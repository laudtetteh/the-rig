# Installed OpenCode delivery probe

**Issue:** #751
**Runtime:** OpenCode V2.4.2, executable SHA-256 `7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649`
**Mode:** foreground loopback API server in a disposable project, HOME, and XDG roots
**Fixture:** [`installed-delivery-contract.py`](../tests/fixtures/opencode/installed-delivery-contract.py)

The fixture ran this branch's real `install.sh` with `--project-only --project-agent opencode --tracking repo --strategy merge`. The install succeeded and generated `.opencode/commands/rig-help.md` and `.opencode/skills/rig-help/SKILL.md`. Both had exact Rig-owned `generated-opencode`/`opencode-mirror` provenance, contained the canonical `rig-help` instruction marker and the OpenCode capability boundary, and contained no OpenCode shell block. No user OpenCode config was installed by the fixture.

It then started the pinned runtime's API server in that project. `POST /api/session/{id}/command` for `rig-help` returned HTTP 204 and persisted the generated command body, including the canonical marker. `POST /api/experimental/session/{id}/skill` for `rig-help` persisted the generated skill body. The first probe attempt incorrectly required HTTP 200 for the command; a diagnostic rerun showed HTTP 204 with the expected persisted body, and the final run passed both assertions. The output records only the mode, version, and Boolean results; temporary project, home, and server were removed.

After the workflow-content fix at `af5dccc`, the exact fixture was rerun against that head. The generated command and skill persisted the OpenCode capability boundary through their respective API calls. This proves installed artifact discovery and API invocation for this exact binary and mode. It does not prove TUI registration, command reload or collision precedence, model execution of these instructions, lifecycle hooks, or other OpenCode versions. The skill API is experimental. Those surfaces remain capability-gated.

To repeat the isolated live check:

```bash
OPENCODE_INSTALLED_DELIVERY_LIVE=1 OPENCODE_BIN=/path/to/pinned/opencode \
  bats tests/test_opencode_installed_delivery.bats
```

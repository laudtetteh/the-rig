#!/usr/bin/env bash
# post-compact.sh
#
# Runs after Claude Code finishes compacting the context (PostCompact event).
#
# PostCompact has no decision control and Claude Code discards its
# systemMessage/continue fields. A user-facing summary of the hook's stdout may
# be shown, but nothing it prints reaches the model (hooks reference for
# 2.1.333, "PostCompact"). So it prints nothing rather than claiming an
# injection that never happens.
#
# Delivery is handled by session-start.sh on the SessionStart that follows
# compaction (source=compact): it reads the checkpoint pre-compact.sh wrote,
# preserves its leading header, enforces the 10,000-character budget, and adds
# the stale-context advisory (#901).
#
# PostCompact must never block, so this hook always exits 0.

exit 0

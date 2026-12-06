---
name: Bug
about: Something is broken or behaving incorrectly
title: "fix: "
labels: "type: fix"
assignees: ""
---

## What happened
<!-- Describe the bug. -->

## Expected behaviour
<!-- What should have happened instead? -->

## Steps to reproduce
1.
2.
3.

## Environment
<!-- OS, tool versions, relevant config. -->

## Provider evidence
<!-- Complete when this touches a provider surface (Claude Code, Codex, OpenCode) or makes a version claim; write "not provider-specific" when it does not. Matches the "Provider claims" rule in $RIG_DIR/rules/verification.md. -->

- **Provider and surface**: <!-- Claude Code / Codex / OpenCode / all — and which surface: hooks, skills, commands, installer, docs. -->
- **Observed version range**: <!-- package@version → package@version where it reproduces; `latest` is not a version. -->
- **Channel**: <!-- stable / preview / nightly; the channel the observed version shipped on. -->
- **Fixed-in version**: <!-- package@version that carries the fix, or "unverified" — a closed issue is not a fix. -->
- **Current stable**: <!-- newest stable at filing time, and the review cursor it was compared against. -->
- **Prior art**: <!-- upstream fix, maintained workaround, or duplicate issue/PR; say "none found" if so. -->
- **Coexistence**: <!-- what happens when another provider's hooks, instructions, or config are already installed. -->
- **Probe**: <!-- exact command or runtime observation that demonstrates this; "verified-doc" if only documentation supports it. -->

## Notes
<!-- Logs, related issues. Delete if empty. -->

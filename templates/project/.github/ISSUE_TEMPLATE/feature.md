---
name: Feature
about: New functionality or capability
title: "feat: "
labels: "type: feat"
assignees: ""
---

## What
<!-- What should be built? Be specific. -->

## Why
<!-- What problem does this solve or what value does it add? -->

## Acceptance criteria
- [ ]
- [ ]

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
<!-- Implementation hints, constraints, open questions. Delete if empty. -->

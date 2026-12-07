---
name: Provider spike
about: Evidence-backed provider or platform finding; one finding per issue
title: "spike: "
labels: ""
assignees: ""
---

<!--
One finding per issue. A provider or platform spike that bundles five claims
cannot be reviewed, probed, or closed cleanly.

Label every claim: verified-doc (primary record read), reported (credible
secondary or vendor statement about a future build), unverified (a lead), or
absent (no record found). Never write "works" or "supported" without a probe
result. This issue is a planning artifact, not a support claim.
-->

## Provider evidence

<!-- Complete every field when this touches a provider surface, and write
"not provider-specific" when it does not. Matches the "Provider claims" rule in
$RIG_DIR/rules/verification.md. -->

- **Provider and surface**: <!-- Name the provider and the exact surface: Claude Code, Codex, OpenCode, GitHub Copilot CLI, Copilot VS Code, Cursor Agents Window, grok TUI, Gemini CLI, Qwen Code, Kiro CLI, Cline CLI/extension, Windows/WSL2 — and one of delivery, enforcement, identity, observation, or platform/shell. Include the package name when two lines share a product name. -->
- **Observed version range**: <!-- The provider/tool version range where the finding was observed, and the exact build/checksum when the claim is runtime-specific. Distinguish provider version from model version. Example: "CLI 1.0.117-1.0.121". -->
- **Channel**: <!-- stable / preview / nightly / prerelease; the channel the observed version shipped on, and the date checked. -->
- **Fixed-in version**: <!-- The release that carries the fix, if any. A closed issue is not a fix: name the release or write "unconfirmed". Write "none found" when no vendor fix exists. Delete only if the field truly does not apply, and say why. -->
- **Current stable**: <!-- Latest stable version verified at spike time and whether the finding reproduces there: "fixed, no longer reproduces" or "still reproduces on X". -->
- **Prior art**: <!-- Canonical fix, accepted community workaround, third-party tool, or "no known fix". Record the source and date, what it actually solves, its limits, and its cost. Prefer two independent corroborating sources before treating a workaround as reliable. If a vendor fix already covers this, close the issue as already solved. -->
- **Coexistence**: <!-- What happens when The Rig (or another provider's config) is installed in the same repo? Cover duplicate hooks, shared instruction files, skill/command name collisions, one provider reading another's config, and upgrade/uninstall ordering. Name the provider tier the finding assumes (global vs project). -->
- **Probe**: <!-- The exact, runnable probe that would turn this finding into a fact. State the positive control (allow) as well as the negative case (deny/block), the isolated HOME/XDG/config root, and the raw payload or output to capture. A probe that cannot fail is worse than no probe. -->

```bash
# Paste the probe command or fixture path here.
```

Expected result:

<!-- What pass and fail look like. Include the version gate and the negative
control. -->

### Surface(s)

- [ ] Delivery — instructions, commands, skills, rules
- [ ] Enforcement — hook, deny, pre-write guard, commit policy
- [ ] Identity — session binding, resume, fork, parentage
- [ ] Observation — lifecycle events, compaction, end, logs
- [ ] Platform / shell — WSL2, Git Bash, native Windows, path dialect
- [ ] Other:

## Corroboration

<!-- Links and labels for each source: official docs, changelog, issue state,
source at a tag, npm metadata, vendor staff statement, independent reproduction.
List contradictions explicitly rather than picking the convenient one. -->

| Source | Date | Label | What it establishes |
|---|---|---|---|
|  |  |  |  |

## Provider impact

<!-- Which Rig capability this blocks or enables: delivery, pre-write guard,
session binding, compaction snapshot, wrap obligation, doctor canary, install
lifecycle. Name the affected consumers and whether the impact is provider-wide,
mode-specific, or surface-specific. -->

## Support tier

<!-- One of: first-class, project-tier, next, later, next-wave, watch, platform.
State what the tier is today and what evidence would move it. Do not claim a
tier move from documentation alone. -->

- Current tier:
- Tier after this finding (if proven):
- Blocking gate:

## Claim discipline

- [ ] Every claim above carries `verified-doc`, `reported`, `unverified`, or `absent`.
- [ ] Unknown cells say `unknown`; none say "works" or "supported".
- [ ] The observed, fixed-in, and current-stable versions are recorded.
- [ ] The probe includes an allow/positive control.
- [ ] No support claim is made from documentation alone.

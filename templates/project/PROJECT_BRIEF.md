# Project Brief: [Project Name]

> Fill this in before running the `rig-kickoff` command. The agent reads this file to understand
> what it's building. Be specific — vague briefs produce vague scaffolding.
> Delete placeholder lines once filled. Delete sections that genuinely don't apply.

---

## What is this?

**One-liner:** [What does this product do? Complete this sentence: "A tool that helps [who] [do what]."]

**Problem statement:** [What problem exists today, and who has it? 2–4 sentences max.]

**Solution:** [What does this product do to solve that problem? What's the core value proposition?]

---

## Who is it for?

**Primary user:** [Job title or role — e.g. "Solo developer managing client projects"]

**Secondary user (if any):** [e.g. "End users of the apps the developer builds"]

**Scale at launch:** [e.g. "Single user (me)", "Small team (< 10)", "Public SaaS"]

---

## MVP features

> List only what's needed for a usable v1. Ruthlessly exclude nice-to-haves.

- [ ] [Feature 1 — one sentence, user-facing outcome]
- [ ] [Feature 2]
- [ ] [Feature 3]
- [ ] [Feature 4]

---

## Out of scope for v1

> Listing what you're NOT building is just as important as what you are.

- [Thing that would be great but isn't needed to ship]
- [Feature that's v2 territory]
- [Integration that can wait]

---

## Stack

> Fill in your choices. Leave blank if you want the agent to recommend.

| Layer | Choice |
|---|---|
| Backend | [e.g. FastAPI / Python 3.12, or "recommend"] |
| Frontend | [e.g. Next.js / React, or "none", or "recommend"] |
| Database | [e.g. PostgreSQL, MongoDB, SQLite, or "recommend"] |
| Auth | [e.g. JWT, OAuth via Auth0, magic link, invite-only, or "recommend"] |
| Hosting | [e.g. Fly.io, Vercel + Railway, AWS, or "TBD"] |
| Testing | [e.g. pytest + Vitest, or "TBD"] |

---

## Constraints

**Timeline:** [Hard deadline, or "none"]

**Budget:** [If relevant — e.g. "free tier only", "$X/month infra budget"]

**Must integrate with:** [Existing systems, APIs, or data sources this must connect to]

**Must NOT use:** [Technologies, services, or approaches that are off-limits and why]

**Existing code:** [Link or path to any existing code this builds on, or "greenfield"]

---

## Success metrics

> How will you know v1 is a success? Be specific enough to test.

- [e.g. "Can create an account and complete core workflow in < 2 minutes"]
- [e.g. "All API endpoints return < 200ms under normal load"]
- [e.g. "Works on mobile without horizontal scrolling"]

---

## Open questions

> Things you haven't decided yet. The agent will help you resolve these during kickoff.

- [ ] [e.g. "Should users be able to share projects with others in v1?"]
- [ ] [e.g. "Do we need offline support?"]

# Review independence

The two-pairs-of-eyes rule is a project convention. On GitHub it is only as
strong as the repository settings behind it: the host will accept an approval
from any account that can read the repository, including a bot, and a review
given for one commit survives a push unless something dismisses it.

This document is the operator recipe for the host-side half. It covers the
ruleset settings, a CODEOWNERS pattern for agent configuration, and an audit
that answers "did an agent identity approve this?". None of it is enforced by
The Rig's installer or hooks. These are settings a repository owner applies,
and the last section says what they still cannot check.

## Ruleset recipe

Use a repository ruleset that targets the base branch. In the GitHub UI:
**Settings → Rules → Rulesets → New branch ruleset**. Set **Enforcement status**
to **Active**, target the default branch, and leave the bypass list empty. A
bypass actor is the same hole in a different place.

The ruleset needs repository admin to create. Organization-wide rulesets need an
organization owner. If you do not have that access, hand this section to whoever
does; the rest of the review still works without it, it is just convention.

| GitHub setting | Ruleset API field | What it closes |
|---|---|---|
| **Require a pull request before merging** | rule type `pull_request` | Direct pushes and self-merge |
| **Required approvals** (set to `2`) | `required_approving_review_count` | A bot approval, or one person with two accounts, counting as the only human |
| **Dismiss stale pull request approvals when new commits are pushed** | `dismiss_stale_reviews_on_push` | An approval that survives a force-push or a follow-up commit |
| **Require review from Code Owners** | `require_code_owner_review` | An agent-config path reaching the base branch without the named owner seeing it |
| **Require approval of the most recent reviewable push** | `require_last_push_approval` | A second reviewer who approved the previous head; the last pusher cannot be the only approver |

Two settings do related work and are both worth having. Dismissing stale
approvals clears an approval when the head moves. Requiring approval of the most
recent reviewable push refuses a merge when the newest push has no approval,
which also covers the case where the settings were applied after the PR opened.

The equivalent API call is:

```bash
gh api --method POST repos/:owner/:repo/rulesets --input - <<'JSON'
{
  "name": "review independence",
  "target": "branch",
  "enforcement": "active",
  "conditions": {
    "ref_name": {
      "include": ["~DEFAULT_BRANCH"],
      "exclude": []
    }
  },
  "rules": [
    {
      "type": "pull_request",
      "parameters": {
        "required_approving_review_count": 2,
        "dismiss_stale_reviews_on_push": true,
        "require_code_owner_review": true,
        "require_last_push_approval": true,
        "required_review_thread_resolution": true
      }
    },
    {
      "type": "non_fast_forward"
    }
  ]
}
JSON
```

The `non_fast_forward` rule blocks force pushes to the base branch. A `403` or
`404` from this call means the token is not a repository admin; the UI names
above are authoritative and the API field names are the convenience path.

Verify the ruleset with a throwaway pull request: get one approval, then push an
empty commit. The approval must be dismissed and the merge must stay blocked
until it is approved again. If neither happens, the ruleset is not matching the
branch or is not active.

Approval counts are still counts. Two bot accounts satisfy "two approvals" in
the same way two humans do; that is what the audit below is for.

## CODEOWNERS for agent configuration

CODEOWNERS assigns review responsibility by path. It is only enforced when
**Require review from Code Owners** is on. Put the file at `.github/CODEOWNERS`
so it is discoverable next to the workflow definitions.

This repository tracks its agent configuration under `templates/project/`, so
the pattern names those paths:

```text
# Agent configuration. A change here changes what every session may do.
/templates/project/.claude/hooks/     @your-handle
/templates/project/.claude/commands/  @your-handle
/templates/project/.rig/rules/        @your-handle
/templates/project/.rig/processes/    @your-handle
/.github/workflows/                   @your-handle
```

An installed project has the same directories at the repository root instead:

```text
# Agent configuration. A change here changes what every session may do.
/.claude/hooks/      @your-handle
/.claude/commands/   @your-handle
/.rig/rules/         @your-handle
/.rig/processes/     @your-handle
/.mcp.json           @your-handle
/.github/workflows/  @your-handle
```

The pattern must match the paths that are actually tracked in the repository
you are protecting. CODEOWNERS matches repository paths; it does not know about
an ignored or externally stored directory, so a pattern for a path GitHub never
receives protects nothing. Run `git ls-files` on the directory and use the path
it prints.

For a stealth install, `.claude/` and `.rig/` live outside the repository at
`$RIG_DIR` (for example `~/.rig/projects/<project>/`). GitHub cannot see those
files, and a ruleset on the project repository will not cover them. Protect the
repository that actually stores the external directory with the same ruleset
and CODEOWNERS pattern, or record that the external copy has no review gate. Do
not add a CODEOWNERS line for a path GitHub never receives.

The MCP configuration needs the same treatment. A tracked `.mcp.json` belongs
in CODEOWNERS because it changes which servers a session may call. On this
machine, The Rig's own MCP wiring lives in `~/.claude.json`, outside version
control; that file has no pull-request review path, so protect the machine that
holds it rather than pretending a repository rule covers it.

## Agent-identity audit

An approval is a login and a timestamp. Both are observable, and neither proves
a person read the diff. Start with the reviews on the pull request:

```bash
gh api repos/:owner/:repo/pulls/<N>/reviews \
  --jq '.[] | {login: .user.login, type: .user.type, state: .state, at: .submitted_at, commit: .commit_id}'
```

Read the `type` field first. `Bot` means a GitHub App or bot account, including
Copilot and `github-actions[bot]`; `User` means a human account, which may still
be a second account of the author. Common logins to look for are `Copilot`,
`copilot-pull-request-reviewer[bot]`, `github-actions[bot]`, `dependabot[bot]`,
and any login ending in `[bot]`.

Check the commit trailers for an agent-authored change:

```bash
gh api repos/:owner/:repo/pulls/<N>/commits \
  --jq '.[] | {sha: .sha, author: .commit.author.name, date: .commit.committer.date, message: .commit.message}'
```

A `Co-authored-by:` or `Signed-off-by:` trailer naming a bot is an agent
identity, even when the commit author is a person who dispatched it. The same
applies when the author is `copilot-swe-agent[bot]` or another automation
account.

For a PR approved in under a minute, compare times rather than the review body:

```bash
gh api repos/:owner/:repo/pulls/<N> \
  --jq '{created: .created_at, head: .head.sha, author: .user.login}'
```

If `submitted_at` is less than a minute after `created_at`, or `commit_id` is not
the current head, the approval is not evidence of reading. Neither number is
proof on its own, but they are enough to ask the reviewer what they checked.

The decision rule is simple: **an approval from an agent or bot account is not a
second pair of eyes.** It can be part of the history; it cannot be the
independent review the merge gate requires. If the only approvals on a PR are
bots, the author, or accounts you cannot attribute, the gate is unmet. Either
request a human review, or have the owner revalidate each finding against the
code, which is the same single-review path the project convention allows.

## The limit

These settings check *who* approved and *whether the approval is current*. They
cannot check *what the reviewer read*. A human can approve a 900-line diff in
ten seconds and the ruleset will call it a current human approval.

That half is the evidence block from `/rig-verify` (#976): the reviewed commit,
the diff size and scope, check results with counts, CI at that exact head, and
the review labelled pre-commit or post-commit. The merge gate reads that block
before it asks for approval. Review independence makes the approval real;
`/rig-verify` makes the review's content checkable.

## What not to build

No enforcement service, no GitHub App, and no AI reviewer. GitHub already
provides the settings, and an AI reviewer reintroduces the problem this document
is about: a provider review is still a bot approval, so a Copilot approval is
not independent evidence. Anything a reviewer should check beyond who approved
belongs in `/rig-verify`'s evidence, not in another service that has to be
operated and trusted.

# Command: /rig-loose-ends

Answer "what am I forgetting?" after work has landed. This is a **post-work omission audit**: enumerate every artifact this session produced, verify each claim against the tree, the CLI, or a primary source, and report what is wrong, unfiled, or left dirty — ranked by blast radius.

**Distinct from `/rig-self-feedback`:** `/rig-self-feedback` collects friction with The Rig's own workflow into `RIG_GAPS.md` for contributor review. It is a feedback channel, not a session audit, and it never inspects the tracker, task files, worktrees, or other projects. `/rig-loose-ends` does all four and does not read or write `RIG_GAPS.md`.

**Distinct from `/rig-audit-claims`:** `/rig-audit-claims` verifies that claimed fixes are real — it takes what was asserted and checks it. `/rig-loose-ends` asks what was never claimed, never filed, or left dirty. A clean `/rig-audit-claims` can coexist with an unopened follow-up, a stale task file, and a corrupt session record; that is exactly the gap this command finds. Different question, different output.

## Read-only contract

Steps 1–7 are **read-only**. Until the user approves the filing step:

- Do not create, edit, comment on, label, close, or reopen any GitHub issue or PR.
- Do not edit repository files, task files, or Rig memory.
- Do not create, switch, or delete branches; do not commit, push, tag, or open a PR.
- Do not run `bin/rig doctor fix`, `install.sh`, `git worktree prune` (without `-n`), `bin/rig session archive`, or `bin/rig session repair`.
- Do not "fix while auditing." A verified defect is reported, not repaired. Repair is a separate request after the report.

The only writes in this command are the approved issue creation in **Filing step — separate approval**, the actions the user selects in **Step 8 — Actions**, plus a scratch `$BODY_FILE` outside the repository that holds the issue body. Nothing else is written: no repository file, task file, memory entry, tracker field, branch, or worktree. If a step seems to require another write to continue, stop and say so instead.

An empty finding section is a valid and expected result. Never add a finding to make the report look thorough, and never present a hypothesis as verified.

## Usage

```
/rig-loose-ends
```

No flags. Scope is this working session plus the state it left behind.

## Scope and command ledger

Resolve the two roots before reading anything:

```bash
REPO=$(git rev-parse --show-toplevel)
if [ -e "$REPO/.rigpath" ] || [ -L "$REPO/.rigpath" ]; then
  RIG_DIR=$(python3 "$REPO/bin/rig-path.py" "$REPO") || exit 1
else
  RIG_DIR="$REPO/.rig"
fi
# Strip a trailing "# comment" and trailing whitespace, as the Rig's own shlex-based reader does.
BASE=$(sed -n 's/^base-branch:[[:space:]]*//p' "$REPO/CLAUDE.md" 2>/dev/null |
  sed -e 's/[[:space:]]#.*$//' -e 's/[[:space:]]*$//' | head -1)
BASE=${BASE:-main}
TRACKER=$(sed -n 's/^issue-tracking:[[:space:]]*//p' "$REPO/CLAUDE.md" 2>/dev/null |
  sed -e 's/[[:space:]]#.*$//' -e 's/[[:space:]]*$//' | head -1)
TRACKER=${TRACKER:-github}
REMOTE=$("$REPO/bin/rig" base-remote) || exit 1
```

`$TRACKER` is one of `github`, `linear`, `trello`, `gus`, or `none` (absent means `github`). It decides how far the tracker steps can go: see **Tracker coverage** below. Do not assume GitHub because the repository is hosted there.

Read the exact session first:

```bash
"$REPO/bin/rig" session resolve --json
```

Record `confidence`, `state`, and `session_file`. When `session_file` is present, read the session window from that record: `created_at` for the start, then `updated_at` (preferred) or `lifecycle.last_event_at` for the latest activity — the index also prefers `updated_at` over `last_event_at`. A legacy flat record may carry `started_at` instead; use it only when `created_at` is absent. There is no `started_at` field in the resolve payload and no `created_at` in the payload either — the payload names the file, and the file holds the times. If the result is not `confidence: exact` and `state: active`, say so in **What could not be determined** and fall back to the timestamps of the files and tracker items themselves — never borrow another session's window.

Then open a **command ledger**: a running list of every command you execute, verbatim, with a one-line result. The ledger is part of the report (see **Commands this audit runs**), so another agent can reproduce the audit without reading this file.

Never infer tracker state from local memory, task files, or a prior conversation. If `gh` is missing or unauthenticated, every tracker item becomes a "could not be determined" entry with that reason.

## Tracker coverage

`$TRACKER` bounds what this audit may claim:

- **`github`** — issue and PR queries through `gh` are authoritative once `gh auth status` succeeds.
- **`linear`, `trello`, `gus`** — issues live in another system. `gh issue ...` against a GitHub-hosted repository returns an unrelated issue list, so its results are never evidence here. Do not run the issue queries; mark every issue-dependent item (Step 1 issue bodies, Step 2 mapping, Step 3 issue state, Step 6 search, and filing) as could-not-determine with reason `issue-tracking: $TRACKER; this audit queries GitHub only`. PR queries apply only when the remote is GitHub; otherwise they are undetermined for the same reason.
- **`none`** — there is no external issue tracker. Task files are the backlog: Steps 2 and 3 map PRs and task files only, and a task file with no issue link is normal, not a finding.
- **absent** — treat as `github`, the shipped default.

The task file's issue field is the tracker reference regardless of tracker: `**GitHub issue**` in the shipped template holds `#N` for GitHub and the configured reference format (`ENG-123`, `trello:CARD-ID`, `W-1234567`) for the others. Never treat the field name as proof the tracker is GitHub.

## Step 1 — Claims made this session

Collect the artifacts this session wrote or changed. Enumerate them from the tree and the tracker, not from recollection:

```bash
git status --porcelain=v1
git diff --name-only "$REMOTE/$BASE"...HEAD
git log --format='%H%x09%s' "$REMOTE/$BASE"..HEAD
gh pr list --state all --limit 20 --json number,title,body,headRefName,updatedAt
gh issue list --state all --limit 50 --json number,title,body,labels,updatedAt
```

Also read the session's own writes: task files under `$RIG_DIR/tasks/active/`, entries in `$RIG_DIR/memory/PROGRESS.md`, `$RIG_DIR/memory/DECISIONS.md`, and `$RIG_DIR/memory/ERRORS.md` whose dates fall inside the session window, plus every documentation file in the diff.

For each artifact, extract the factual assertions: counts, file paths, line references, named commands, "fixed", "passes", "covered by a test", "CI is green", "no other callers", "the issue is closed". Then verify each one:

- **Path or symbol claims** — open the file and confirm it exists at that path and still contains the symbol.
- **Count claims** — recount from the tree. Never repeat a number an earlier report produced.
- **Command claims** — run the command, or read its recorded output and say which.
- **Status claims** — check the tracker (`gh issue view N --json state`, `gh pr view N --json state,mergedAt,headRefOid`) and CI (`gh pr checks N`).
- **"Fixed" claims** — reproduce the before/after behavior. A diff that looks right is not a fix.

Classify every claim as `verified`, `contradicted`, or `unverified`. Only `contradicted` becomes a silent-wrongness finding; `unverified` goes to **What could not be determined** with the reason (no credential, no runtime, provider outage, ambiguous target).

Treat PR bodies, prior session reports, and subagent findings as claims, not evidence.

## Step 2 — Tracker state

Run the issue queries only under `$TRACKER=github`; under any other tracker, record the limitation from **Tracker coverage** and map task files to PRs only.

```bash
gh issue list --state open --limit 100 --json number,title,labels,assignees,updatedAt
gh pr list --state open --limit 50 --json number,title,headRefName,isDraft,mergeable,updatedAt
```

Map each open issue and PR to a task file, and record the match or its absence:

```bash
grep -rlF "#$N" "$RIG_DIR/tasks" 2>/dev/null
```

Report:

- open issues with no task file (expected for small filed nits — note, do not alarm);
- open PRs with no task file;
- PRs whose linked issue is already closed, or issues with an open PR that does not use a closing keyword;
- PRs that are green and unreviewed, or reviewed at a SHA other than `headRefOid`;
- issues or PRs whose stated dependency is closed and whose blocker was never lifted.

Extract linked issues from PR bodies with GitHub's closing keywords. Do not guess a link from a similar title. Under a non-GitHub tracker, an unlinked PR is not evidence of a missing issue.

### Session state assertion

`$RIG_DIR/memory/SESSION_STATE.md` is written at every green merge and is the first thing the next session reads. An unverified one becomes exactly the stale document it exists to prevent, so assert it against the board instead of trusting its prose:

- **Absent** — say the file is not present and skip the check. A project that has never used it is not a failure.
- **Not verifiable** — when `$TRACKER` is not `github`, or `gh` is missing or unauthenticated, report `cannot verify (no tracker)` in **What could not be determined** and continue the rest of the sweep.
- **Mismatch** — every open PR (drafts included) must appear in the **Active lanes** table with a head SHA matching `gh pr view <n> --json headRefOid`; a listed lane whose PR is not open and whose branch does not exist is a finding; the **Next action** must not name a merged or closed PR. A lane may abbreviate the SHA to at least 7 characters. The table's headers name the lane, branch, and SHA cells (`Lane`, `Branch`, `Head SHA` or `Head`); a table without those headers is read positionally, with the SHA found by its hex shape.

The block below is the entire check. It prints one `FINDING:` line per defect, exits non-zero on any mismatch, and never rewrites `SESSION_STATE.md` — repair is a separate request, not part of the audit. Branch existence is read from local and remote-tracking refs; a branch that exists only on the remote and has never been fetched is treated as absent, so fetch before sweeping when that matters.

```bash
# session-state-check:start
# Read-only: compares SESSION_STATE.md to the live board. Never rewrites it.
STATE_FILE="$RIG_DIR/memory/SESSION_STATE.md"
if [ ! -f "$STATE_FILE" ]; then
  echo "session state: not present at $STATE_FILE — check skipped"
elif [ "$TRACKER" != "github" ]; then
  echo "session state: cannot verify (no tracker: issue-tracking is $TRACKER) — check skipped"
elif ! command -v gh >/dev/null 2>&1 || ! gh auth status >/dev/null 2>&1; then
  echo "session state: cannot verify (no tracker: gh is missing or unauthenticated) — check skipped"
else
  python3 - "$STATE_FILE" "$REPO" "$REMOTE" <<'PY'
import json
import re
import subprocess
import sys

state_path, repo, remote = sys.argv[1:4]


def gh(*args):
    return subprocess.run(["gh", *args], capture_output=True, text=True)


def cannot_verify(reason):
    print("session state: cannot verify (no tracker: %s) — check skipped" % reason)
    raise SystemExit(0)


listed = gh("pr", "list", "--state", "open", "--limit", "200",
            "--json", "number,title,headRefOid,isDraft,headRefName")
if listed.returncode != 0:
    cannot_verify(listed.stderr.strip() or "gh pr list failed")
try:
    open_rows = json.loads(listed.stdout or "[]")
except ValueError:
    cannot_verify("gh pr list returned unreadable JSON")

board = {}
closed = {}
unreadable_heads = set()
for row in open_rows:
    number = int(row["number"])
    # The rule names `gh pr view <n> --json headRefOid` as the authority, so the
    # head is re-read per PR rather than trusted from the list payload alone.
    detail = gh("pr", "view", str(number), "--json", "number,state,headRefOid")
    head = str(row.get("headRefOid") or "")
    if detail.returncode == 0:
        try:
            info = json.loads(detail.stdout or "{}")
        except ValueError:
            info = {}
        state = str(info.get("state") or "OPEN").upper()
        head = str(info.get("headRefOid") or "")
        if state in ("MERGED", "CLOSED"):
            closed[number] = state
            continue
    if not head:
        # A partial gh failure must not accuse a correct lane of a bad SHA.
        unreadable_heads.add(number)
    board[number] = {"title": str(row.get("title") or ""), "head": head}

try:
    with open(state_path, encoding="utf-8", errors="replace") as handle:
        text = handle.read()
except OSError:
    print("session state: cannot verify (unreadable state file: %s) — check skipped"
          % state_path)
    raise SystemExit(0)
lines = text.splitlines()


def section(heading):
    for index, line in enumerate(lines):
        match = re.match(r"^(#+)\s*" + heading + r"\b", line.strip(), re.I)
        if not match:
            continue
        level = len(match.group(1))
        body = []
        for following in lines[index + 1:]:
            deeper = re.match(r"^(#+)\s", following)
            if deeper and len(deeper.group(1)) <= level:
                break
            body.append(following)
        return body
    return None


def is_separator(cells):
    return bool(cells) and all(
        not value or re.fullmatch(r":?-{2,}:?", value) for value in cells
    )


table = []
for line in section("Active lanes") or []:
    stripped = line.strip()
    if stripped.startswith("|"):
        table.append([value.strip() for value in stripped.strip("|").split("|")])

# The header row is optional: a recognised header names the columns, and a
# headerless table is read positionally.
header = None
rows = table
if len(table) >= 2 and is_separator(table[1]):
    header, rows = table[0], table[2:]
elif table and is_separator(table[0]):
    rows = table[1:]


def column(names, fallback):
    for index, name in enumerate(header or []):
        lowered = name.lower()
        if any(token in lowered for token in names):
            return index
    return fallback


# Never assume a fixed column order. "Head SHA" and "Head" both name the SHA
# column; with no named column the SHA is found by its shape per row.
sha_index = column(("sha", "head"), None)
lane_index = column(("lane",), 0)
branch_index = column(("branch",), 1)
# A declared PR column is part of the lane's identity; free text in a gate or
# next-action cell is not.
pr_index = column(("pull request",), None)
if pr_index is None:
    for index, name in enumerate(header or []):
        if name.lower().strip() in ("pr", "#", "pull"):
            pr_index = index
            break

PR_REF = re.compile(r"#(\d+)")
HEX_TOKEN = re.compile(r"\b[0-9a-fA-F]{7,40}\b")
SHORT_HEX = re.compile(r"\b[0-9a-fA-F]{4,40}\b")


def cell(cells, index):
    if index is None or index >= len(cells):
        return ""
    return cells[index].strip()


def lane_numbers(cells):
    # Only the lane's own identifier cells name its PR: the lane cell and a
    # declared PR column. A "#12" in a gate note or a next action belongs to
    # that cell, not to the lane.
    raw = cell(cells, lane_index)
    if pr_index is not None:
        raw += " " + cell(cells, pr_index)
    return sorted({int(value) for value in PR_REF.findall(raw)})


def lane_branch(cells):
    raw = cell(cells, branch_index).strip("`* ")
    if raw.lower() in ("", "-", "n/a", "none", "none yet"):
        return ""
    match = re.search(r"[A-Za-z0-9._/-]+", raw)
    return match.group(0) if match else ""


def lane_sha(cells):
    if sha_index is not None:
        match = SHORT_HEX.search(cell(cells, sha_index))
        if not match:
            return "", "missing"
        value = match.group(0)
        return (value, "short") if len(value) < 7 else (value, None)
    for value in cells:
        match = HEX_TOKEN.search(value)
        if match:
            return match.group(0), None
    return "", "missing"


def branch_exists(branch):
    if not branch:
        return False
    for ref in ("refs/heads/" + branch, "refs/remotes/%s/%s" % (remote, branch)):
        found = subprocess.run(
            ["git", "-C", repo, "rev-parse", "--verify", "--quiet", ref],
            capture_output=True, text=True,
        )
        if found.returncode == 0:
            return True
    return False


findings, notes = [], []


def finding(message):
    if message not in findings:
        findings.append(message)


for number in sorted(board):
    entry = board[number]
    matching = [cells for cells in rows if number in lane_numbers(cells)]
    if not matching:
        finding("open PR #%d (%s) is missing from Active lanes"
                % (number, entry["title"] or "untitled"))
        continue
    if number in unreadable_heads or not entry["head"]:
        notes.append("PR #%d cannot verify (gh): head SHA unavailable; SHA check skipped"
                     % number)
        continue
    for cells in matching:
        actual, problem = lane_sha(cells)
        expected = entry["head"]
        if problem == "missing":
            finding("lane for PR #%d lists no head SHA (current head %s)"
                    % (number, expected))
        elif problem == "short":
            finding("lane for PR #%d lists head %s, which is shorter than 7 characters"
                    % (number, actual))
        elif not expected.lower().startswith(actual.lower()):
            finding("lane for PR #%d lists head %s but the current head is %s"
                    % (number, actual, expected))

for cells in rows:
    label = cell(cells, 0).strip("`* ") or "unnamed lane"
    numbers = lane_numbers(cells)
    branch = lane_branch(cells)
    if numbers and not any(number in board for number in numbers):
        refs = ", ".join("#%d" % number for number in numbers)
        if branch_exists(branch):
            notes.append("lane %r names %s, which %s not open; branch %s still exists"
                         % (label, refs, "are" if len(numbers) > 1 else "is", branch))
        else:
            finding("lane %r names %s, which %s no open PR, and no branch %s exists"
                    % (label, refs, "have" if len(numbers) > 1 else "has",
                       branch or "(none)"))
    elif not numbers:
        if branch_exists(branch):
            notes.append("lane %r has no PR; branch %s exists" % (label, branch))
        else:
            finding("lane %r has no open PR and no branch" % (label,))

next_text = "\n".join(section("Next action") or [])
next_text += "\n" + "\n".join(
    re.findall(r"\*\*Next action\*\*:?\s*(.*)", text, re.I)
)
for number in sorted({int(value) for value in PR_REF.findall(next_text)}):
    state = closed.get(number)
    if state is None and number in board:
        continue
    if state is None:
        detail = gh("pr", "view", str(number), "--json", "number,state,mergedAt")
        if detail.returncode != 0:
            notes.append("Next action names #%d; its state could not be read" % number)
            continue
        try:
            state = str(json.loads(detail.stdout or "{}").get("state") or "").upper()
        except ValueError:
            notes.append("Next action names #%d; gh returned unreadable JSON" % number)
            continue
    if state in ("MERGED", "CLOSED"):
        finding("Next action names #%d, which is already %s"
                % (number, state.lower()))

for note in notes:
    print("NOTE: " + note)
for item in findings:
    print("FINDING: " + item)
if findings:
    print("session state: FAILED (%d finding(s)) against %d open PR(s)"
          % (len(findings), len(board)))
    raise SystemExit(1)
print("session state: ok (%d open PR(s) matched, %d lane(s) examined)"
      % (len(board), len(rows)))
PY
fi
# session-state-check:end
```

A failing block means the sweep's verdict is **failed**, not a warning. Report each `FINDING:` at rank 1 (**Silent wrongness**) with the block's own output as evidence: the state file is what the next session trusts, so a disagreement with the board is misinformation, not hygiene. Do not edit the state file to make the check pass during the audit.

## Step 3 — Task-file state

Read every file under `$RIG_DIR/tasks/active/`, `$RIG_DIR/tasks/backlog/`, and `$RIG_DIR/tasks/done/`. For each, extract `**Status**`, `**GitHub issue**`, `**Branch**`, and `**PR**`, then check them against the tracker:

```bash
gh issue view "$ISSUE" --json number,state,title
gh pr view "$PR" --json number,state,mergedAt,headRefName
```

Report:

- **active** files whose issue is closed or whose PR merged — the card should have moved to done;
- **backlog** items whose issue is closed or whose PR merged — already shipped but still queued;
- **active** files with no issue and no PR while the branch exists (in-flight work with no tracker anchor);
- in-flight branches or PRs with no task file at all (from Step 2);
- task files whose `**Branch**` or `**PR**` field is stale or names a deleted branch;
- active files untouched since well before the current session with no progress entry.

Do not move, rewrite, or archive task files. Report the one-line fix ("move to `$RIG_DIR/tasks/done/` after verifying the merge SHA" / "close as already shipped").

## Step 4 — Repo state

```bash
git status --porcelain=v1
git stash list
git branch --no-merged "$REMOTE/$BASE"
git for-each-ref --format='%(refname:short)' refs/heads "refs/remotes/$REMOTE"
git worktree list --porcelain
git worktree prune -n -v
```

For each local branch, ask the tracker whether it has a PR. PRs are a GitHub concept in this Rig: run this only when the remote is GitHub, and mark branch-without-PR as undetermined otherwise.

```bash
gh pr list --state all --head "$BRANCH" --json number,state,mergedAt
```

Report:

- **dirty tree** — every uncommitted or untracked path, classified as intended work, scratch artifact, or leftover;
- **untracked artifacts** that should be ignored, deleted, or committed — name them, do not remove them;
- **stale worktrees** — prunable entries, worktrees under a temporary directory, and worktrees whose branch is merged into the base with no open PR;
- **branches with no PR** — local or remote, merged or unmerged, with the branch's age;
- **unpushed commits** on the current branch (`git log "<upstream>/<branch>"..HEAD --oneline`, tolerating a missing upstream). Compare against the branch's own upstream when it has one, because a branch push does not follow the configured base remote.

Never delete a branch or worktree as part of the audit. A stale worktree is a finding with a suggested command, not an action.

## Step 5 — Related projects

Discover projects generically. Do not hardcode a machine's project list, directory names, or account paths.

```bash
"$REPO/bin/rig" session index --json
```

**A non-zero exit with a complete payload is a completed query, not a failed one.** `rig-session-index.py` prints the full JSON and then exits `0` when `errors` is empty and `2` when it is not. On a machine that needs sweeping, the index is expected to exit `2`. Read `ok`, `coverage`, `sessions`, and `errors`; do not skip this step because the exit status was 2. Exit `3` is different: it is a refusal (`invalid_input`, `invalid_project_filter`) and the payload says so — report the refusal and its reason instead of treating it as a query result. When only this repository is needed, `"$REPO/bin/rig" session index --json --project current` confines the status and the rows to the current project.

Use only what the Rig's own index reports:

- `coverage.projects_roots` — the configured discovery roots (`projects_roots_source` says `legacy` when the fallback is in use; `missing_projects_roots` lists configured roots that do not exist);
- `coverage.scopes[]` — every Rig directory the index actually read (`rig_dir`, `sources`, `record_count`, `status`, `error_count`);
- `sessions[]` — each record's `project`, `project_label`, `state`, `ambiguous`, `schema`, and `provenance.rig_dir`;
- `errors[]` — record-level failures with their `reason`.

Derive the project list from those values: the current repository plus every row whose `project` is a non-null path. Skip `project: null` rows rather than interpolating an empty path into `"$PROJECT/bin/rig"`; report them as "record without a checkout" with their `provenance.rig_dir` and `project_label`. Dedupe by `project_identity` when it is present, falling back to `provenance.rig_dir` plus `project_label`, because several worktrees and records share one identity and would otherwise be audited repeatedly.

For each discovered project directory:

```bash
"$PROJECT/bin/rig" doctor --json
cat "$PROJECT/.rig/VERSION" 2>/dev/null \
  || python3 "$PROJECT/bin/rig-path.py" "$PROJECT" | while IFS= read -r d; do cat "$d/VERSION"; done
```

`bin/rig doctor` is read-only; never run `doctor fix`. If a project has no `bin/rig`, mark it undetermined with that reason instead of skipping it.

Report three classes:

1. **Behind** — the resolved installed `VERSION` is lower than this checkout's `VERSION`. Compare numeric components explicitly; do not decide from a string sort:

   ```bash
   python3 - "$INSTALLED" "$CURRENT" <<'PY'
   import sys

   def parts(value):
       value = value.strip()
       if not value or any(not part.isdigit() for part in value.split(".")):
           return None
       return [int(part) for part in value.split(".")]

   installed, current = parts(sys.argv[1]), parts(sys.argv[2])
   if installed is None or current is None:
       print("cannot determine")
   elif installed < current:
       print("behind")
   elif installed == current:
       print("current")
   else:
       print("ahead-or-unknown")
   PY
   ```

   An empty or unreadable version prints `cannot determine`; it is never treated as `current`. Say so in **What could not be determined** rather than guessing.
2. **Half-migrated** — `doctor --json` reports any check with `state: "fail"`, especially `manifest_mode_hash`, `manifest_provenance`, `stale_manifest_entries`, `claude_commands`, `codex_skill_parity`, `stealth_status`, and `install_targets`. Name the check, its `detail`, and its `fix` text. A `skipped` check is not a failure; say why it was skipped.
3. **Session records in an error state** — any `errors[]` entry from the index, any scope whose `status` is not `indexed` or `no_session_directory`, any row with `ambiguous: true`, and any count the index reports as `legacy_count`. Summarize counts per project and name one representative record path.

Also flag version skew between the project layer and the global layer. The global layer installs no `VERSION` file; its version comes from manifest metadata. Every install writes the text manifest (`.rig-global-manifest`), which records SHA256 lines and carries no version. Newer installs also write the `.rig-global-manifest.json` sidecar (by `write_manifest_metadata()`) beside it; that sidecar is the only place the installed version appears. Report the sidecar's version when it is readable, `unknown` when the manifest or sidecar exists but the sidecar is missing or corrupt, and `not installed` only when neither file exists. Never parse the text manifest as JSON. Check the Claude and Codex global manifests in the roots the providers actually read: `CLAUDE_CONFIG_DIR` (default `~/.claude`) and `CODEX_HOME` (default `~/.agents`). OpenCode has no Rig global manifest.

```bash
# Provider configuration roots (#706/#852): resolved exactly as the installer
# resolves them.
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_DIR:-}"
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_ROOT%/}"
CLAUDE_CONFIG_ROOT="${CLAUDE_CONFIG_ROOT:-$HOME/.claude}"
CODEX_GLOBAL_ROOT="${CODEX_HOME:-}"
CODEX_GLOBAL_ROOT="${CODEX_GLOBAL_ROOT%/}"
CODEX_GLOBAL_ROOT="${CODEX_GLOBAL_ROOT:-$HOME/.agents}"

# The global layer installs no VERSION file. Each root's text manifest records
# SHA256 lines only; the JSON sidecar written by write_manifest_metadata()
# carries the version. Never parse the text manifest as JSON (#865/#872).
CLAUDE_MANIFEST="$CLAUDE_CONFIG_ROOT/.rig-global-manifest"
CLAUDE_SIDECAR="$CLAUDE_MANIFEST.json"
# A relocated root may hold only the legacy manifest until the next upgrade
# rewrites it. Report that layer's provenance instead of "not installed".
if [ ! -f "$CLAUDE_MANIFEST" ] && [ ! -f "$CLAUDE_SIDECAR" ] \
   && [ -n "${CLAUDE_CONFIG_DIR:-}" ] \
   && { [ -f "$HOME/.claude/.rig-global-manifest" ] || [ -f "$HOME/.claude/.rig-global-manifest.json" ]; }; then
  CLAUDE_MANIFEST="$HOME/.claude/.rig-global-manifest"
  CLAUDE_SIDECAR="$CLAUDE_MANIFEST.json"
fi
CODEX_MANIFEST="$CODEX_GLOBAL_ROOT/.rig-global-manifest"
CODEX_SIDECAR="$CODEX_MANIFEST.json"
if [ ! -f "$CODEX_MANIFEST" ] && [ ! -f "$CODEX_SIDECAR" ] \
   && [ -n "${CODEX_HOME:-}" ] \
   && { [ -f "$HOME/.agents/.rig-global-manifest" ] || [ -f "$HOME/.agents/.rig-global-manifest.json" ]; }; then
  CODEX_MANIFEST="$HOME/.agents/.rig-global-manifest"
  CODEX_SIDECAR="$CODEX_MANIFEST.json"
fi

python3 - "$CLAUDE_MANIFEST" "$CLAUDE_SIDECAR" "$CODEX_MANIFEST" "$CODEX_SIDECAR" <<'PY'
import json
import os
import sys


def version_key(value):
    # Dotted components compared numerically: 1.10.0 outranks 1.9.0.
    parts = []
    for token in str(value).split("."):
        digits = "".join(ch for ch in token if ch.isdigit())
        parts.append(int(digits) if digits else 0)
    return (parts, str(value))


def layer_version(manifest, sidecar):
    version = None
    try:
        with open(sidecar) as handle:
            data = json.load(handle)
        if isinstance(data, dict):
            # last_run_version is the installer that last converged the layer;
            # it survives a no-op upgrade that rewrites no artifact entry (#871).
            last_run = data.get("last_run_version")
            if isinstance(last_run, str) and last_run.strip() and last_run.strip() != "unknown":
                version = last_run.strip()
            else:
                entries = data.get("entries", {})
                if isinstance(entries, dict):
                    candidates = [
                        entry.get("base_revision") or entry.get("installer_version")
                        for entry in entries.values()
                        if isinstance(entry, dict)
                        and (entry.get("base_revision") or entry.get("installer_version"))
                    ]
                    if candidates:
                        version = max(candidates, key=version_key)
    except (OSError, ValueError, AttributeError):
        pass
    if version:
        return version
    if os.path.exists(manifest) or os.path.exists(sidecar):
        return "unknown (text or unreadable manifest; no version metadata)"
    return "not installed (no global manifest at the resolved provider root)"


for manifest, sidecar in ((sys.argv[1], sys.argv[2]), (sys.argv[3], sys.argv[4])):
    print(manifest + ": " + layer_version(manifest, sidecar))
PY
```

Do not modify another project. Do not run its tests, upgrade it, or "clean it up" during the audit.

## Step 6 — Unfiled work

Sweep the session's own outputs for work that was named but never ticketed:

```bash
git log --format='%B' "$REMOTE/$BASE"..HEAD
gh pr view "$PR" --json body,comments
gh pr view "$PR" --comments
```

Also read the session's reports, review threads, `PROGRESS.md` entries, `DECISIONS.md` notes, and task-file "Follow-ups" sections for phrases such as `follow-up`, `nit`, `later`, `out of scope`, `should also`, `TODO`, `worth filing`, and `not blocking`.

For each candidate, search the tracker and task files before calling it unfiled:

```bash
gh issue list --state all --search "$PHRASE" --limit 20 --json number,title,state
grep -rilF "$PHRASE" "$RIG_DIR/tasks" 2>/dev/null
```

The tracker search runs only under `$TRACKER=github`. Under any other tracker, search the task files and the session artifacts only, and mark the tracker search undetermined with `issue-tracking: $TRACKER` — a GitHub result would otherwise make an already-filed item look unfiled.

Report only items that match no open issue, no closed issue, and no task file. State where the item was named and what one-line issue would capture it. Do not file it here.

## Step 7 — Rank the report

Rank by blast radius, not by category. A clean-looking repo with one false claim outranks a dirty tree.

1. **Silent wrongness** — a claim in a shipped artifact (issue, PR body, doc, memory entry) that the tree or CLI contradicts; corrupt or ambiguous persistent state that will mislead the next agent; a fix that is not fixed.
2. **Blocked work** — in-flight work with no task file or tracker anchor; an active task whose issue or PR already closed; a half-migrated project that cannot take the next upgrade; a branch with no PR that someone is waiting on.
3. **Hygiene** — dirty trees, untracked scratch files, stale worktrees, unpushed commits, unfiled nits, version skew with no active consequence.

Emit one item per defect, in rank order:

```markdown
### 1. <what is wrong, in one line>

- **What is wrong:** <the defect, stated as a fact you verified>
- **Evidence:** <command run + the output that proves it, or file:line>
- **Blast radius:** <who or what is misled, blocked, or broken; name the next consumer>
- **Fix:** <one line — the exact action or command>
- **State:** reproduced | verified-by-inspection | question
```

Then print a short header before the list: session confidence, project, base branch, number of artifacts inspected, and the count per rank. If a rank has no findings, write `None.` under it and continue — an empty rank is a result, not a gap in the audit.

Use `question` only for a suspected defect you could not reproduce. A `question` never ranks above a reproduced defect in the same class.

The two vocabularies map directly: a Step 1 claim marked `contradicted` becomes an item whose state is `reproduced` once you reproduce it, or `question` if you cannot; a `verified` claim never becomes a finding; an `unverified` claim goes to **What could not be determined** and is not an item. `verified-by-inspection` means you read the exact file or record and confirmed the assertion, but did not execute a runtime path — use it only when execution is unnecessary or unavailable, and say which.

## What could not be determined

This is its own section, never folded into the findings. One line per unknown:

```markdown
- **<what is unknown>** — reason: <missing credential / no runtime / provider error / ambiguous target / scope not available>. Would be settled by: <the check that would answer it>.
```

Typical entries: tracker state when `gh` is unauthenticated; another project's doctor result when it has no `bin/rig`; a claim that needs a deployed environment; a session window that was not `exact`; a version comparison where one side was unreadable; the session state assertion when `gh` is unavailable or `issue-tracking` is not `github`.

Never convert an unknown into a pass. "No findings" for a section you could not execute is wrong; say the section could not be executed and why.

## Method rules

- **Reproduce, do not recall.** Every defect is reproduced from the current tree, the CLI, or a primary source. If it cannot be reproduced, it is a question.
- **Never invent a finding to fill the report.** No speculative risks, no "consider also", no restating the generic best practice as a defect.
- **Unverified is not true.** A claim you could not check is reported as unverified, never as accurate.
- **No count you did not compute.** If a number came from an earlier report, recompute it or drop it.
- **Do not audit the audit.** This command does not review its own output for defects; it reports them and stops.
- **One session, no scope creep.** Do not fold in another session's unfinished work unless it appears in the tracker, the tree, or the task files you were told to read.

## Step 8 — Actions

End the report with a numbered action list, built with the action-list format in
`$RIG_DIR/rules/decision-prompts.md`:

```text
ACTIONS — pick the ones to run (numbers, `all`, or `none`)
1. <fix> (Recommended) — `<exact command or edit>`
2. <fix> — `<exact command or edit>`
3. Type your own action: describe it and the command it should run
```

Every actionable finding gets exactly one action, and every action names the
exact command or edit it performs:

- Recommended actions come first, each marked `(Recommended)`. Put the smallest
  safe repair of a reproduced silent-wrongness finding first.
- A `question`-state finding and a could-not-determine item never gets an
  action. Do not include an action whose content is only "investigate"; name
  what it changes.
- A tracker write, commit, push, destructive command, or repair keeps its own
  exact approval. Selecting it authorizes starting that step, not skipping the
  gate.
- No action runs before the selection. The audit itself remains read-only.

When the user answers:

- `none`, `no`, or an empty answer: report "No actions selected. Nothing was written." and stop.
- `all`: execute every numbered action in list order. `all` is a bulk selection,
  not a bulk approval: each tracker write, commit, push, destructive command,
  or repair still stops at its own gate.
- numbers: execute exactly those actions, in list order. Quote the exact command
  or edit before running it.
- a free-form answer: treat it as an action only when it names a concrete
  command or edit. Otherwise say what is ambiguous and reprint the list once.
- an action whose target changed after the report (a moved file, a closed PR, a
  new commit): stop that action, report the drift, and do not substitute a
  different repair.

Report one line per action: `✓ <action> — <result>` or
`✗ <action> — <reason>`. Do not re-audit the audit, and do not add an action
the user did not pick.

## Filing step — separate approval

Read-only ends at the report. Filing starts only when the user explicitly asks to file something from it.

**Filing is GitHub-only.** When `$TRACKER` is not `github`, write the issue draft as text, hand it to the user, and stop — do not call `gh issue create` in a repository whose tracker is elsewhere.

1. Search for an existing issue first and show the result of the search (skip the search under a non-GitHub tracker; say it was skipped and why):

   ```bash
   gh issue list --state all --search "$TITLE_OR_PHRASE" --limit 20 --json number,title,state,url
   ```

   If a match exists, propose a comment or a link instead of a new issue.

2. Show the exact proposed issue — repository, title, full body, and labels — and wait. One issue at a time.

3. **Exact tracker write approval** is required for each issue: the user must approve that specific title, body, repository, and every label after seeing them. A request to "file these" covers the review, not the write; show each one immediately before creating it. If the proposal changes after approval, show it again and get a new approval.

4. Only then create it:

```bash
# Repeat --label once per label; omit it entirely when the label set is empty.
gh issue create --title "$TITLE" --body-file "$BODY_FILE" --label "$LABEL"
```

`$BODY_FILE` is a scratch file outside the repository. Do not pass a heredoc that the shell will expand.

5. Report each created URL. Do not edit files, commit, push, or open a PR as part of filing. Any repair the report recommends stays a recommendation until the user asks for it separately.

Never create an issue for a `question`-state item without saying it is unverified in the issue body. Never file a finding the report marked as could-not-determine.

## Commands this audit runs

Paste the session's own ledger into the report. At minimum it contains:

```text
git rev-parse --show-toplevel
python3 bin/rig-path.py <repo>                     # only when .rigpath exists
sed -n 's/^base-branch:[[:space:]]*//p' <repo>/CLAUDE.md
sed -n 's/^issue-tracking:[[:space:]]*//p' <repo>/CLAUDE.md
bin/rig session resolve --json
bin/rig base-remote                               # configured base remote (default origin)
cat <session-file>                                 # created_at, lifecycle.last_event_at
cat <rig-dir>/memory/SESSION_STATE.md              # Active lanes vs. the open board
gh pr list --state open --limit 200 --json number,title,headRefOid,isDraft,headRefName
git status --porcelain=v1
git diff --name-only <remote>/<base>...HEAD
git log --format='%H%x09%s' <remote>/<base>..HEAD
git log --format='%B' <remote>/<base>..HEAD
git log "origin/<branch>"..HEAD --oneline          # branch's own upstream; tolerate none
git stash list
git branch --no-merged <remote>/<base>
git for-each-ref --format='%(refname:short)' refs/heads refs/remotes/<remote>
git worktree list --porcelain
git worktree prune -n -v
gh issue list --state open --limit 100 --json number,title,labels,assignees,updatedAt
gh issue list --state all --limit 50 --json number,title,body,labels,updatedAt
gh issue list --state all --search "$PHRASE" --limit 20 --json number,title,state
gh pr list --state open --limit 50 --json number,title,headRefName,isDraft,mergeable,updatedAt
gh pr list --state all --head <branch> --json number,state,mergedAt
gh issue view <n> --json number,state,title
gh pr view <n> --json number,state,mergedAt,headRefOid,body,comments
gh pr view <n> --comments
gh pr checks <n>
grep -rlF '#<n>' <rig-dir>/tasks
grep -rilF "$PHRASE" <rig-dir>/tasks
bin/rig session index --json                       # add --project current to confine the result
bin/rig doctor --json                              # per discovered project
cat <rig-dir>/VERSION
python3 - <installed> <current>                    # version comparison
python3 - <claude-manifest> <agents-manifest>      # global-layer version
```

Some commands may be unavailable (`gh`, a missing `bin/rig`, an unreadable version). Name the ones you skipped in **What could not be determined**; do not silently omit them from the ledger.

## Relationship to other commands

| Command | Question it answers | Writes |
|---|---|---|
| `/rig-loose-ends` | What did we assert, file, leave dirty, and never track? | Nothing until the filing step is approved |
| `/rig-self-feedback` | What friction with The Rig itself should contributors see? | `RIG_GAPS.md` entries; issues only via its own opt-in submit flow |
| `/rig-audit-claims` | Are the claims we made actually true? | Verified local documentation and memory corrections |
| `/rig-next` | What should happen next in this session? | Nothing |
| `/rig-session-end` | How do we close this session cleanly? | Memory, snapshot, task handoffs |

Run `/rig-loose-ends` at the end of a working session, before `/rig-session-end`, or any time a batch of issues and PRs was produced and nobody has asked what was missed.

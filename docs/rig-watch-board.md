# Rig watch board queue

`/rig-watch-ci --board` classifies every open GitHub pull request in one pass.
`--once` prints the current board and work orders without merging. A long run
polls until the board is empty or a caller-supplied `--max-ticks` or `--expires`
bound is reached. The named-PR `/rig-watch-ci --pr N` poller remains available.

To allow ordered merges, declare the queue explicitly:

```bash
/rig-watch-ci --board --merge --order 123,456 \
  --required-check '[CI_JOB_GLOB]' --min-checks [EXPECTED_CHECK_COUNT] --max-ticks 30
```

Only PRs listed in `--order` can merge. Each tick merges at most one. Drafts,
hold-labelled PRs, conflicts, pending or failed checks, stale reviewed-commit
records, and unknown mergeability remain on the board. Red checks produce a
short work order with the check, test ID/title when present in the failed job
log, and one cause line. Conflicts list actual paths when the local base and
head commits are available for a read-only `git merge-tree`; otherwise the
work order asks the owning lane to inspect a scratch merge.

For an actual merge run, fill in the required check pattern and minimum count
from the project's hosted CI contract. Repeat `--required-check` for each job
family. This prevents a feature-base PR with only lightweight checks from
appearing ready while the full suite has never run. `--once` is read-only and
does not require these inputs, even if `--merge` is present.
An active `--merge` run comments once per PR/head when a reviewed label is stale; the
comment's marker prevents duplicates after a restart. `--once` and `--dry-run`
never post that comment.

The review gate requires `status: reviewed` and the newest `Reviewed commit:`
or `Reviewed-SHA:` line in the PR body, a comment, or a review body to name the
current head. GitHub review commit IDs are corroboration, not a required review
record. Automatic merge also requires a reviewer-attributed record from an
actor other than the PR author, naming the head and carrying `Review verdict:
CLEAN`. Finding-bearing reviews require author revalidation through the normal
human merge gate. If GitHub data cannot prove independence, the watcher refuses
automatic merge. This single-account repository can still use board mode for
classification and keep human merges.
The helper re-reads the selected PR and checks, runs the local PR metadata
review, and calls `gh pr merge --match-head-commit`. It never resolves conflicts
or changes branches. `--dry-run` runs the gates without a merge call.

The command file at `templates/project/.claude/commands/rig-watch-ci.md` is the
canonical workflow. `templates/project/bin/rig-watch-board.py` is its portable
board helper; no provider scheduler is required. Keep the review obligation
in the owning task card so a stopped session can resume it.

#!/usr/bin/env bash
# Deterministic, local-only feature discovery catalog.
#
# Adapters set REPO, RIG_DIR, and RIG_TIP_SOURCE, then call collect_contextual_tip.
# Catalog rows are: priority|id|evidence function|suppression function|copy.
# Evidence and suppression names are static; project content is never evaluated.
#
# The same file is also a small CLI for people:
#   contextual-tips.sh --list            every tip, its state, and its invocation
#   contextual-tips.sh --show <id>       print one tip on request
#   contextual-tips.sh --mark <id>       record that one tip was delivered
#   contextual-tips.sh --reset [id]      clear one or all one-time sentinels
# Listing and requesting never spend a sentinel. Delivery callers select a
# candidate first and mark it only after the provider accepted the context, so
# a failed emit never costs the tip's 30-day cooldown.

# A command counts as installed when the project carries any provider's
# artifact for it: the Claude command file, a generated Codex skill, a
# hand-maintained Codex skill (sprint), or an OpenCode command/skill. A
# Codex-only install has no .claude/commands directory and an OpenCode-only
# install has no .claude or .agents tree, so every layout must be checked.
# Tips are delivered by the Claude Code and Codex session-start hooks, the
# Claude/Codex prompt-submit hook mid-session, and the OpenCode lifecycle
# adapter's context hook. All three share this availability check.
tip_command_available() {
  [[ -f "$REPO/.claude/commands/$1.md" ||
    -f "$REPO/.agents/skills/$1/SKILL.md" ||
    -f "$REPO/.codex/skills/$1/SKILL.md" ||
    -f "$REPO/.opencode/commands/$1.md" ||
    -f "$REPO/.opencode/skills/$1/SKILL.md" ]]
}

# Evidence of use is a whole command invocation (/name or $name) sitting where a
# command word would sit. A path, a filename, or a shell snippet is not:
#   "docs/rig-task"      → no (path segment)
#   "see /rig-task.md"   → no (a file, not a command)
#   "cd ~/rig-task"      → no (home-relative path)
#   "echo $rig_task"     → no (shell variable)
# A sentence-final "/rig-task." still counts.
tip_command_already_used() {
  local name="$1" escaped invocation prefix suffix
  local files=("$RIG_DIR/memory/PROGRESS.md" "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md")
  # Escape ERE metacharacters so a name such as "a.b" matches only itself.
  escaped=$(printf '%s' "$name" | sed 's/[][\.*^$+?(){}|/]/\\&/g')
  # A "/" or "$" only opens an invocation when it is not glued to a path
  # ("docs/rig-task", "~/rig-task"), and the name must not run into a path
  # character or a filename extension ("/rig-task.md", "/rig-task-list").
  prefix='(^|[^A-Za-z0-9_./~-])'
  suffix='([^A-Za-z0-9_/.~-]|$)'
  if [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    # "$name" is exactly how a shell variable expands, so an un-hyphenated name
    # can only be evidenced by the slash form. A missed suppression costs one
    # extra tip; a false one hides the tip forever.
    invocation="/${escaped}"
  else
    invocation="[/\$]${escaped}"
  fi
  grep -Eq -- "${prefix}${invocation}${suffix}" "${files[@]}" 2>/dev/null ||
    grep -Eq -- "${prefix}${invocation}\.[[:space:]]*$" "${files[@]}" 2>/dev/null
}

# How the active provider invokes a Rig workflow, matching session-start.sh's
# rig_workflow_invocation: /name for Claude and OpenCode, $name for Codex.
tip_invocation() {
  case "${RIG_AGENT:-claude}" in
    claude|opencode) printf '/%s' "$1" ;;
    codex) printf '$%s' "$1" ;;
    *) printf 'the %s workflow' "$1" ;;
  esac
}

# Replaces each {name} placeholder in catalog copy with the provider's
# invocation. Only catalog text reaches this; project content never does.
tip_render_copy() {
  local copy="$1" name pattern='\{([a-z][a-z0-9-]*)\}'
  while [[ "$copy" =~ $pattern ]]; do
    name="${BASH_REMATCH[1]}"
    copy="${copy//\{$name\}/$(tip_invocation "$name")}"
  done
  printf '%s' "$copy"
}

tip_sentinel_mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || printf '0'
}

tip_recently_shown() {
  local sentinel="$1" window="${RIG_TIP_RESET_SECONDS:-2592000}" now mtime age
  [[ -f "$sentinel" ]] || return 1
  now="$(date +%s 2>/dev/null || printf '0')"
  mtime="$(tip_sentinel_mtime "$sentinel")"
  [[ "$now" =~ ^[0-9]+$ && "$mtime" =~ ^[0-9]+$ && "$window" =~ ^[0-9]+$ ]] || return 0
  age=$((now - mtime))
  [[ "$age" -lt "$window" ]]
}

# Prints the SHA256 of one file, or fails when no portable hashing tool exists.
# A missing tool must never turn into a "customized" claim.
tip_file_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" 2>/dev/null | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'
  else
    return 1
  fi
}

# ── Evidence ─────────────────────────────────────────────────────────────────

evidence_errors_logged() {
  [[ -f "$RIG_DIR/memory/ERRORS.md" ]] &&
    grep -Eq '^## \[[0-9]{4}-[0-9]{2}-[0-9]{2}\] — ' "$RIG_DIR/memory/ERRORS.md" 2>/dev/null
}
suppress_debug() { ! tip_command_available rig-debug || tip_command_already_used rig-debug; }

evidence_gaps_logged() {
  [[ -f "$RIG_DIR/memory/RIG_GAPS.md" ]] &&
    grep -Eq '^## \[[0-9]{4}-[0-9]{2}-[0-9]{2}\] — ' "$RIG_DIR/memory/RIG_GAPS.md" 2>/dev/null
}
suppress_rig_gaps() { ! tip_command_available rig-self-feedback || tip_command_already_used rig-self-feedback; }

# Prints the single base-branch: value CLAUDE.md configures (one pair of
# surrounding quotes removed), or nothing when it is absent, still the
# template placeholder, or set more than once.
tip_configured_base_branch() {
  local values
  values=$(sed -n 's/^base-branch:[[:space:]]*\([^[:space:]#][^[:space:]#]*\).*/\1/p' "$REPO/CLAUDE.md" 2>/dev/null |
    sed -e 's/^"\(..*\)"$/\1/' -e "s/^'\(..*\)'\$/\1/" || true)
  [[ -n "$values" && "$values" != *$'\n'* && "$values" != "[BASE_BRANCH]" ]] || return 0
  printf '%s' "$values"
}

# Prints the ref to compare against HEAD. The configured base wins; a fresh
# clone may only have the remote-tracking ref. Fails when neither is present.
tip_base_ref() {
  local base remote
  base=$(tip_configured_base_branch)
  remote=$("$REPO/bin/rig" base-remote 2>/dev/null || true)
  remote=${remote:-origin}
  if [[ -n "$base" ]]; then
    if git -C "$REPO" show-ref --verify --quiet "refs/heads/$base"; then
      printf 'refs/heads/%s' "$base"
      return 0
    elif git -C "$REPO" show-ref --verify --quiet "refs/remotes/$remote/$base"; then
      printf 'refs/remotes/%s/%s' "$remote" "$base"
      return 0
    elif [[ "$remote" != "origin" ]] &&
      git -C "$REPO" show-ref --verify --quiet "refs/remotes/origin/$base"; then
      printf 'refs/remotes/origin/%s' "$base"
      return 0
    fi
    return 1
  fi
  if git -C "$REPO" show-ref --verify --quiet refs/heads/main; then
    printf 'refs/heads/main'
  elif git -C "$REPO" show-ref --verify --quiet refs/heads/master; then
    printf 'refs/heads/master'
  else
    return 1
  fi
}

# True when no tracked file has an uncommitted edit. Untracked scratch files
# are ignored: requiring a pristine untracked set would make every fresh install
# look dirty before its first commit.
tip_worktree_clean() {
  [[ -z "$(git -C "$REPO" status --porcelain --untracked-files=no 2>/dev/null)" ]]
}

# True when HEAD is a non-base branch with at least one committed file change
# and no uncommitted edit still in flight. The old fixed two-commit threshold
# fired on empty commits and on half-finished work; a settled real diff is the
# deterministic moment a review pass is actionable.
evidence_reviewable_branch() {
  local branch base changed remote
  branch=$(git -C "$REPO" symbolic-ref --quiet --short HEAD 2>/dev/null || true)
  [[ -n "$branch" ]] || return 1
  base=$(tip_base_ref) || return 1
  case "$base" in
    refs/remotes/*/*) remote="${base#refs/remotes/}"; remote="${remote%%/*}" ;;
    *) remote=origin ;;
  esac
  [[ "$branch" != "${base#refs/heads/}" && "$branch" != "${base#refs/remotes/$remote/}" ]] || return 1
  tip_worktree_clean || return 1
  changed=$(git -C "$REPO" diff --name-only "$base...HEAD" 2>/dev/null | wc -l | tr -d ' ')
  [[ "$changed" =~ ^[0-9]+$ ]] && [[ "$changed" -ge 1 ]]
}
suppress_code_review() { ! tip_command_available rig-review-diff || tip_command_already_used rig-review-diff; }

evidence_sprint() {
  [[ -f "$RIG_DIR/memory/PROGRESS.md" ]] || return 1
  local count
  count=$(grep -oE '\[#[0-9]+\]' "$RIG_DIR/memory/PROGRESS.md" 2>/dev/null | sort -u | wc -l | tr -d ' ')
  [[ "${count:-0}" -ge 3 ]]
}
suppress_sprint() { ! tip_command_available rig-sprint || tip_command_already_used rig-sprint; }

evidence_task_tracking() {
  local sessions active
  sessions=$(find "$RIG_DIR/memory/sessions" -type f -name 'session-*.json' 2>/dev/null | wc -l | tr -d ' ')
  active=$(find "$RIG_DIR/tasks/active" -maxdepth 1 -type f -name '*.md' ! -name 'TASK_example*' 2>/dev/null | wc -l | tr -d ' ')
  [[ "${sessions:-0}" -gt 1 && "${active:-0}" -eq 0 ]]
}
suppress_task_tracking() { ! tip_command_available rig-task || tip_command_already_used rig-task; }

evidence_session_name() {
  local count
  count=$(git -C "$REPO" rev-list --count HEAD 2>/dev/null || printf '0')
  [[ "$count" =~ ^[0-9]+$ ]] && [[ "$count" -ge 1 ]]
}
suppress_session_name() { ! tip_command_available rig-session-name || tip_command_already_used rig-session-name; }

evidence_project_docs_without_index() {
  [[ -d "$REPO/docs" ]] && [[ ! -f "$REPO/docs/INDEX.md" ]]
}
suppress_project_docs_without_index() { [[ -f "$REPO/docs/INDEX.md" ]]; }

# A brief exists and no work is recorded yet: the one moment /rig-kickoff is
# meant to run. Dated PROGRESS sections, active tasks, or done tasks all mean
# creation already happened, so the tip stays silent.
evidence_kickoff_pending() {
  local progress="$RIG_DIR/memory/PROGRESS.md" tasks
  [[ -f "$REPO/PROJECT_BRIEF.md" ]] || return 1
  if [[ -f "$progress" ]] &&
    grep -Eq '^## \[[0-9]{4}-[0-9]{2}-[0-9]{2}\]' "$progress" 2>/dev/null; then
    return 1
  fi
  tasks=$(find "$RIG_DIR/tasks/active" "$RIG_DIR/tasks/done" -maxdepth 1 -type f \
    -name '*.md' ! -name 'TASK_example*' 2>/dev/null | wc -l | tr -d ' ')
  [[ "${tasks:-0}" -eq 0 ]]
}
suppress_kickoff() { ! tip_command_available rig-kickoff || tip_command_already_used rig-kickoff; }

# An intake task is sitting in tasks/active: the durable hand-off point from
# intake to the run/ship gate.
evidence_task_active() {
  local file
  for file in "$RIG_DIR"/tasks/active/*.md; do
    [[ -f "$file" && "${file##*/}" != TASK_example* ]] && return 0
  done
  return 1
}
suppress_task_active() {
  ! tip_command_available rig-execute || ! tip_command_available rig-ship ||
    tip_command_already_used rig-execute || tip_command_already_used rig-ship
}

# A pull-request merge among the ten newest commits whose PR number is absent
# from PROGRESS.md. Restricting to recent history keeps an old, trimmed log
# entry from resurfacing as a pending merge.
evidence_post_merge_recent() {
  local pr
  [[ -f "$RIG_DIR/memory/PROGRESS.md" ]] || return 1
  pr=$(git -C "$REPO" log -n 10 --format='%s' 2>/dev/null |
    sed -n 's/^Merge pull request #\([0-9][0-9]*\).*/\1/p' | head -1)
  [[ -n "$pr" ]] || return 1
  ! grep -Fq "#$pr" "$RIG_DIR/memory/PROGRESS.md"
}
suppress_post_merge() { ! tip_command_available rig-post-merge || tip_command_already_used rig-post-merge; }

# PROGRESS.md has a dated entry newer than the snapshot's Last updated day.
# Equal days mean the snapshot still covers the work; a later entry means a
# session ended without a wrap.
evidence_wrap_due() {
  local snapshot="$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  local progress="$RIG_DIR/memory/PROGRESS.md" snap newest
  [[ -f "$snapshot" && -f "$progress" ]] || return 1
  snap=$(sed -n 's/^[[:space:]]*\*\*Last updated:\*\*[[:space:]]*\([0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\).*/\1/p' \
    "$snapshot" 2>/dev/null | head -1)
  [[ -n "$snap" ]] || return 1
  newest=$(grep -oE '^## \[[0-9]{4}-[0-9]{2}-[0-9]{2}\]' "$progress" 2>/dev/null |
    sed -e 's/^## \[//' -e 's/\]$//' | sort | tail -1)
  [[ -n "$newest" && "$newest" > "$snap" ]]
}
suppress_wrap_status() { ! tip_command_available rig-session-end || tip_command_already_used rig-session-end; }

# settings.json exists but is not valid JSON. A hand-edited settings file is
# the most common install break, and /rig-self-doctor names the exact problem.
evidence_settings_broken() {
  local settings="$REPO/.claude/settings.json"
  [[ -f "$settings" ]] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  ! python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$settings" 2>/dev/null
}
suppress_doctor() { ! tip_command_available rig-self-doctor || tip_command_already_used rig-self-doctor; }

# Feature docs are installed and indexed, so /rig-doc-load has real
# material to load. Requires the index so the docs-index tip owns the gap case.
evidence_feature_docs() {
  local file
  [[ -f "$REPO/docs/INDEX.md" ]] || return 1
  for file in "$REPO"/docs/features/*.md; do
    [[ -f "$file" && "${file##*/}" != README.md ]] && return 0
  done
  return 1
}
suppress_feature_docs() {
  ! tip_command_available rig-doc-load || tip_command_already_used rig-doc-load
}

# Two or more durable session records: the point where listing, searching, or
# archiving them is worth knowing about.
evidence_session_records() {
  local count
  count=$(find "$RIG_DIR/memory/sessions" -type f -name 'session-*.json' 2>/dev/null | wc -l | tr -d ' ')
  [[ "${count:-0}" -ge 2 ]]
}
suppress_sessions() { ! tip_command_available rig-sessions || tip_command_already_used rig-sessions; }

# A hand-maintained Codex skill exists (one not generated from a Claude
# command). /rig-skills reports it with its owner and provider availability.
evidence_hand_maintained_skills() {
  local file
  for file in "$REPO"/.codex/skills/*/SKILL.md; do
    [[ -f "$file" ]] && return 0
  done
  return 1
}
suppress_skills() { ! tip_command_available rig-skills || tip_command_already_used rig-skills; }

# A task moved to tasks/done after the last PROGRESS.md write: work closed
# without the memory update that /rig-loose-ends audits for.
evidence_sweep_done_task() {
  local progress="$RIG_DIR/memory/PROGRESS.md" found
  [[ -f "$progress" ]] || return 1
  found=$(find "$RIG_DIR/tasks/done" -maxdepth 1 -type f -name '*.md' -newer "$progress" 2>/dev/null)
  [[ -n "$found" ]]
}
suppress_sweep() { ! tip_command_available rig-loose-ends || tip_command_already_used rig-loose-ends; }

# The project CLI was invoked by hand. /rig-cli reaches the same verbs through
# any provider, so the manual habit is the evidence the shortcut is useful.
evidence_cli_used_directly() {
  local files=("$RIG_DIR/memory/PROGRESS.md" "$RIG_DIR/memory/CONTEXT_SNAPSHOT.md")
  grep -Eq '(^|[^A-Za-z0-9_-])bin/rig[[:space:]]+[a-z]' "${files[@]}" 2>/dev/null
}
suppress_do() { ! tip_command_available rig-cli || tip_command_already_used rig-cli; }

# A linked worktree resolves its git dir and common dir to different paths. A
# submodule shares one git dir, so it is not worktree evidence.
evidence_worktree_linked() {
  local gitdir common
  gitdir=$(git -C "$REPO" rev-parse --git-dir 2>/dev/null) || return 1
  common=$(git -C "$REPO" rev-parse --git-common-dir 2>/dev/null) || return 1
  [[ -n "$gitdir" && -n "$common" && "$gitdir" != "$common" ]]
}
suppress_worktree() { ! tip_command_available rig-worktree || tip_command_already_used rig-worktree; }

# An installed rules file no longer matches its manifest hash. That is the
# installer's own definition of a customization; if hashing is unavailable the
# tip stays silent rather than guessing. Rules live under $RIG_DIR/rules/ in
# every tracking mode, including external and stealth where that directory is
# outside the repository.
evidence_customized_rules() {
  local manifest="$RIG_DIR/memory/.rig-manifest" rule rel recorded current
  [[ -f "$manifest" ]] || return 1
  for rule in "$RIG_DIR"/rules/*; do
    [[ -f "$rule" ]] || continue
    rel=".rig/rules/${rule##*/}"
    recorded=$(awk -v r="$rel" '$2 == r {print $1; exit}' "$manifest" 2>/dev/null)
    [[ -n "$recorded" ]] || continue
    current=$(tip_file_sha256 "$rule") || return 1
    [[ -n "$current" && "$current" != "$recorded" ]] && return 0
  done
  return 1
}
suppress_customization() { ! tip_command_available rig-self-upgrade || tip_command_already_used rig-self-upgrade; }

# At least 400 added or removed lines against the base: a change big enough
# that an adversarial pass is worth offering. Binary hunks are skipped, not
# counted as zero.
evidence_large_branch() {
  local branch base lines
  branch=$(git -C "$REPO" symbolic-ref --quiet --short HEAD 2>/dev/null || true)
  [[ -n "$branch" ]] || return 1
  base=$(tip_base_ref) || return 1
  [[ "$branch" != "${base#refs/heads/}" && "$branch" != "${base#refs/remotes/origin/}" ]] || return 1
  lines=$(git -C "$REPO" diff --numstat "$base...HEAD" 2>/dev/null |
    awk '$1 ~ /^[0-9]+$/ {n += $1} $2 ~ /^[0-9]+$/ {n += $2} END {print n + 0}')
  [[ "$lines" =~ ^[0-9]+$ ]] && [[ "$lines" -ge 400 ]]
}
suppress_redteam() { ! tip_command_available rig-redteam || tip_command_already_used rig-redteam; }

# The snapshot is present (otherwise the hook exits before tips) but lost its
# freshness marker, which is what memory validate and repair-markers exist for.
evidence_snapshot_marker_missing() {
  local snapshot="$RIG_DIR/memory/CONTEXT_SNAPSHOT.md"
  [[ -f "$snapshot" ]] || return 1
  ! grep -Fq '**Last updated:**' "$snapshot" 2>/dev/null
}
suppress_memory() { ! tip_command_available rig-memory-check || tip_command_already_used rig-memory-check; }

# A Rig install whose version cannot be read. /rig-self-version reports what is
# recorded; /rig-self-doctor diagnoses the incomplete install behind it.
evidence_version_unknown() {
  [[ -f "$RIG_DIR/memory/.rig-manifest" ]] || return 1
  ! [[ -s "$RIG_DIR/VERSION" ]]
}
suppress_version() { ! tip_command_available rig-self-version || tip_command_already_used rig-self-version; }

# An active task card carries an open entry in its Review obligation table.
# Settled rows (merged, abandoned, ready-to-merge) do not count.
evidence_watch_pending() {
  grep -Eq '\|[[:space:]]*(pending-checks|checks-failed|green-unreviewed|delta-review-needed)[[:space:]]*\|' \
    "$RIG_DIR"/tasks/active/*.md 2>/dev/null
}
suppress_watch() { ! tip_command_available rig-watch-ci || tip_command_already_used rig-watch-ci; }

# Prefer the remote-tracking base over a possibly stale local base, so a local
# checkout that has not fast-forwarded cannot make already-merged remote work
# look in flight. Falls back to the local base when no remote ref exists.
tip_lanes_base_ref() {
  local base remote ref
  base=$(tip_configured_base_branch)
  remote=$("$REPO/bin/rig" base-remote 2>/dev/null || true)
  remote=${remote:-origin}
  if [[ -n "$base" ]]; then
    for ref in "refs/remotes/$remote/$base" "refs/heads/$base" \
      "refs/remotes/origin/$base"; do
      git -C "$REPO" show-ref --verify --quiet "$ref" && {
        printf '%s' "$ref"
        return 0
      }
    done
    return 1
  fi
  for ref in "refs/remotes/$remote/main" "refs/remotes/$remote/master" \
    refs/heads/main refs/heads/master; do
    git -C "$REPO" show-ref --verify --quiet "$ref" && {
      printf '%s' "$ref"
      return 0
    }
  done
  return 1
}

# Count local branches that have commits not yet pushed to their upstream, or
# not contained in the base when the branch has no upstream. Each branch is
# counted once by name, so a pushed branch with an extra local commit is one
# unit of work, not two. Remote-tracking refs are never counted directly, so a
# stale local base cannot resurrect already-merged remote branches.
tip_unpushed_branch_count() {
  local base base_name branch upstream ahead count=0
  base=$(tip_lanes_base_ref) || return 1
  base_name=$(tip_configured_base_branch)
  while IFS= read -r branch; do
    [[ -n "$branch" ]] || continue
    [[ "refs/heads/$branch" == "$base" ]] && continue
    if [[ -n "$base_name" ]]; then
      [[ "$branch" == "$base_name" ]] && continue
    else
      case "$branch" in main|master) continue ;; esac
    fi
    upstream=$(git -C "$REPO" rev-parse --abbrev-ref --symbolic-full-name \
      "$branch@{upstream}" 2>/dev/null || true)
    if [[ -n "$upstream" ]]; then
      ahead=$(git -C "$REPO" rev-list --count "$upstream..refs/heads/$branch" \
        2>/dev/null || printf '0')
    else
      ahead=$(git -C "$REPO" rev-list --count "$base..refs/heads/$branch" \
        2>/dev/null || printf '0')
    fi
    [[ "$ahead" =~ ^[0-9]+$ ]] && [[ "$ahead" -gt 0 ]] && count=$((count + 1))
  done < <(git -C "$REPO" for-each-ref --format='%(refname:short)' \
    refs/heads 2>/dev/null)
  printf '%s' "$count"
}

# The lanes board is missing, or older than the repository's newest commit.
# Both are local facts; the tip never runs `gh`.
evidence_lanes_board() {
  local board="$RIG_DIR/memory/LANES.md" newest mtime count
  tip_lanes_base_ref >/dev/null || return 1
  count=$(tip_unpushed_branch_count) || return 1
  [[ "${count:-0}" -ge 2 ]] || return 1
  [[ -f "$board" ]] || return 0
  newest=$(git -C "$REPO" log -1 --format=%ct 2>/dev/null || printf '0')
  mtime=$(tip_sentinel_mtime "$board")
  [[ "$newest" =~ ^[0-9]+$ && "$mtime" =~ ^[0-9]+$ && "$mtime" -lt "$newest" ]]
}
suppress_lanes() { ! tip_command_available rig-lanes || tip_command_already_used rig-lanes; }

# Two or more dated ERRORS.md entries: repeated failures are the evidence that
# a codified guard, not another one-off fix, is the durable answer.
evidence_learn_due() {
  local count
  count=$(grep -cE '^## \[[0-9]{4}-[0-9]{2}-[0-9]{2}\] — ' "$RIG_DIR/memory/ERRORS.md" 2>/dev/null || true)
  [[ "${count:-0}" -ge 2 ]]
}
suppress_learn() { ! tip_command_available rig-learn || tip_command_already_used rig-learn; }

# An upgrade left a recovery journal or a conflict report. The actions differ
# from a normal upgrade: recover or roll back, then converge again. Repo
# tracking writes the journal under the repository root; external and stealth
# tracking write it under $RIG_DIR.
evidence_upgrade_interrupted() {
  local found
  [[ -f "$REPO/.rig-backup/.in-progress/.journal" ]] && return 0
  [[ -f "$RIG_DIR/.rig-backup/.in-progress/.journal" ]] && return 0
  found=$(find "$RIG_DIR/upgrade-conflicts" -mindepth 2 -maxdepth 2 -type f 2>/dev/null)
  [[ -n "$found" ]]
}
suppress_upgrade() { ! tip_command_available rig-self-upgrade || tip_command_already_used rig-self-upgrade; }

# Coverage decision: No tip for rig-session-retention. Provider session state
# is not local Rig evidence, and reading provider transcripts or SQLite
# databases is out of scope.
tip_catalog() {
  cat <<'CATALOG'
110|doctor-settings|evidence_settings_broken|suppress_doctor|Rig tip (workflow): .claude/settings.json is not valid JSON, so hooks cannot be trusted. Run {rig-self-doctor} to diagnose the install, then fix the file before starting work.
105|debug-errors|evidence_errors_logged|suppress_debug|Rig tip (workflow): ERRORS.md contains a recorded failure. Run {rig-debug} to investigate the observed error with a saved hypothesis trail.
100|kickoff-pending|evidence_kickoff_pending|suppress_kickoff|Rig tip (workflow): PROJECT_BRIEF.md is present and no work is recorded yet. Run {rig-kickoff} once to scaffold this project from the brief.
95|rig-self-feedback|evidence_gaps_logged|suppress_rig_gaps|Rig tip (workflow): RIG_GAPS.md contains workflow friction. Run {rig-self-feedback} to review and format the observed gaps for action.
90|task-run-ship|evidence_task_active|suppress_task_active|Rig tip (workflow): a task file is active. Run {rig-execute} to drive it, then {rig-ship} to commit and close it through the sequential gate.
85|post-merge-recent|evidence_post_merge_recent|suppress_post_merge|Rig tip (workflow): the newest pull-request merge is not recorded in PROGRESS.md. Run {rig-post-merge} to verify the merge and do housekeeping.
80|wrap-status|evidence_wrap_due|suppress_wrap_status|Rig tip (workflow): PROGRESS.md has entries newer than your context snapshot. Run {rig-status} for current state, {rig-next} for the next action, then {rig-session-end} to save a fresh snapshot; {rig-handoff} prepares a chat-only handoff.
78|upgrade-interrupted|evidence_upgrade_interrupted|suppress_upgrade|Rig tip (workflow): a Rig upgrade left a recovery journal or conflict report. Run {rig-self-upgrade} to converge, or `install.sh --recover` to roll the interrupted transaction back.
76|code-review|evidence_reviewable_branch|suppress_code_review|Rig tip (workflow): this feature branch has committed changes and no edited tracked files. Run {rig-review-diff} for a focused review before shipping.
74|feature-docs|evidence_feature_docs|suppress_feature_docs|Rig tip (project): indexed feature docs exist. Run {rig-doc-load} before changing that code, {rig-doc-list} to see them, {rig-doc-write} to add one, or {rig-doc-refresh} after a change.
72|redteam-scale|evidence_large_branch|suppress_redteam|Rig tip (workflow): this branch changes at least 400 lines against its base. Run {rig-redteam} for an adversarial, reproduction-first audit.
70|sprint|evidence_sprint|suppress_sprint|Rig tip (workflow): PROGRESS.md references at least three distinct issues. Run {rig-sprint} to plan and batch that multi-issue work.
68|worktree-linked|evidence_worktree_linked|suppress_worktree|Rig tip (capability): this is a linked Git worktree. Run {rig-worktree} to restore Rig artifacts the worktree is missing.
66|customized-rules|evidence_customized_rules|suppress_customization|Rig tip (capability): an installed Rig rule file differs from its manifest hash. Your edit is preserved and reported by {rig-self-upgrade}; see docs/customizing.md.
60|task-tracking|evidence_task_tracking|suppress_task_tracking|Rig tip (workflow): multiple sessions exist with no active task. Run {rig-task} to give multi-file work a recovery anchor.
58|sweep-done-task|evidence_sweep_done_task|suppress_sweep|Rig tip (workflow): a task was moved to tasks/done after the last PROGRESS.md write. Run {rig-loose-ends} to audit that nothing was left unrecorded.
57|lanes-board|evidence_lanes_board|suppress_lanes|Rig tip (workflow): this repository has at least two branches with unpushed commits and no current lanes board. Run {rig-lanes} --lanes 5 to fill a durable multi-lane board and drive the work to merged.
56|learn-repeated|evidence_learn_due|suppress_learn|Rig tip (workflow): ERRORS.md holds two or more dated failures. Run {rig-learn} to codify the correction as one narrow rule or skill.
54|memory-markers|evidence_snapshot_marker_missing|suppress_memory|Rig tip (project): CONTEXT_SNAPSHOT.md is missing its Last updated marker. Run {rig-memory-check} to validate memory files and repair unambiguous markers.
52|watch-obligation|evidence_watch_pending|suppress_watch|Rig tip (workflow): an active task has an open review obligation. Resume it with {rig-watch-ci} so the pending checks are not lost.
50|session-name|evidence_session_name|suppress_session_name|Rig tip (workflow): this repository has committed work. Run {rig-session-name} to anchor this session with a name that survives compaction.
48|do-passthrough|evidence_cli_used_directly|suppress_do|Rig tip (capability): this project calls the Rig CLI directly. Run {rig-cli} to reach any CLI verb through the active provider, with arguments forwarded verbatim.
46|version-unknown|evidence_version_unknown|suppress_version|Rig tip (project): the installed Rig VERSION file is missing. Run {rig-self-version} to see what is recorded and {rig-self-doctor} to diagnose the install.
45|project-docs-index|evidence_project_docs_without_index|suppress_project_docs_without_index|Rig tip (project): docs/ exists without docs/INDEX.md. Add a short docs/INDEX.md so project documentation has one discoverable entry point.
44|session-records|evidence_session_records|suppress_sessions|Rig tip (capability): this project has multiple Rig session records. Run {rig-sessions} to list, search, or archive them.
42|skills-inventory|evidence_hand_maintained_skills|suppress_skills|Rig tip (capability): a hand-maintained Codex skill is installed. Run {rig-skills} for the skill inventory with scope and per-provider availability.
CATALOG
}

# ── Person-facing entry points ────────────────────────────────────────────────

contextual_tips_usage() {
  cat <<'USAGE'
Usage: contextual-tips.sh --list
       contextual-tips.sh --show <id>
       contextual-tips.sh --mark <id>
       contextual-tips.sh --reset [id]
       contextual-tips.sh --help

--list   Print every tip as id, category, priority, state, and copy.
--show   Print one tip by id, regardless of its evidence or sentinel.
--mark   Record one tip as delivered (writes its one-time sentinel).
--reset  Clear one tip's sentinel, or all sentinels when no id is given.
         --show, --mark, and --reset exit 4 when the id is not in the catalog.
         --mark exits 5 when the sentinel cannot be written.
USAGE
}

contextual_tips_list() {
  local priority id evidence suppression copy category state
  while IFS='|' read -r priority id evidence suppression copy; do
    [[ "$priority" =~ ^[0-9]+$ && "$id" =~ ^[a-z][a-z0-9-]*$ &&
      "$evidence" =~ ^[a-z_]+$ && "$suppression" =~ ^[a-z_]+$ ]] || continue
    category=$(printf '%s' "$copy" | sed -n 's/^Rig tip (\([a-z]*\)):.*/\1/p')
    if tip_recently_shown "$RIG_DIR/memory/tips/.tip-${id}-shown"; then
      state="shown"
    elif "$evidence" 2>/dev/null; then
      state="evidenced"
    else
      state="idle"
    fi
    if "$suppression" 2>/dev/null; then state="${state}+suppressed"; fi
    printf '%s\t%s\t%s\t%s\t%s\n' \
      "$id" "${category:-workflow}" "$priority" "$state" "$(tip_render_copy "$copy")"
  done < <(tip_catalog)
}

contextual_tips_known_id() {
  local wanted="$1" priority id evidence suppression copy
  while IFS='|' read -r priority id evidence suppression copy; do
    [[ "$id" == "$wanted" ]] && return 0
  done < <(tip_catalog)
  return 1
}

contextual_tips_show() {
  local wanted="$1" priority id evidence suppression copy
  [[ -n "$wanted" ]] || { contextual_tips_usage >&2; return 2; }
  while IFS='|' read -r priority id evidence suppression copy; do
    [[ "$id" == "$wanted" ]] || continue
    tip_render_copy "$copy"
    printf '\n'
    return 0
  done < <(tip_catalog)
  printf 'contextual-tips.sh: unknown tip id: %s\n' "$wanted" >&2
  return 4
}

contextual_tips_mark() {
  local wanted="${1:-}" sentinel
  [[ -n "$wanted" ]] || { contextual_tips_usage >&2; return 2; }
  if ! contextual_tips_known_id "$wanted"; then
    printf 'contextual-tips.sh: unknown tip id: %s\n' "$wanted" >&2
    return 4
  fi
  sentinel="$RIG_DIR/memory/tips/.tip-${wanted}-shown"
  if ! mkdir -p "$RIG_DIR/memory/tips" 2>/dev/null; then
    printf 'contextual-tips.sh: cannot create %s\n' "$RIG_DIR/memory/tips" >&2
    return 5
  fi
  if ! touch "$sentinel" 2>/dev/null; then
    printf 'contextual-tips.sh: cannot write %s\n' "$sentinel" >&2
    return 5
  fi
}

contextual_tips_reset() {
  local wanted="${1:-}" removed=0 sentinel
  if [[ -n "$wanted" ]]; then
    if ! contextual_tips_known_id "$wanted"; then
      printf 'contextual-tips.sh: unknown tip id: %s\n' "$wanted" >&2
      return 4
    fi
    sentinel="$RIG_DIR/memory/tips/.tip-${wanted}-shown"
    if [[ -f "$sentinel" ]]; then
      rm -f "$sentinel" && removed=1
    fi
  else
    for sentinel in "$RIG_DIR"/memory/tips/.tip-*-shown; do
      [[ -f "$sentinel" ]] || continue
      rm -f "$sentinel" && removed=$((removed + 1))
    done
  fi
  printf 'contextual-tips.sh: reset %s sentinel(s)\n' "$removed"
}

# Resolve REPO and RIG_DIR the same way the runtime does: the repository root,
# then .rigpath when the Rig directory lives outside it.
contextual_tips_resolve_paths() {
  if [[ -z "${REPO:-}" ]]; then
    REPO=$(git -C "${PWD:-.}" rev-parse --show-toplevel 2>/dev/null || printf '%s' "${PWD:-.}")
  fi
  if [[ -z "${RIG_DIR:-}" ]]; then
    if [[ -f "$REPO/.rigpath" ]]; then
      IFS= read -r RIG_DIR < "$REPO/.rigpath" || true
      RIG_DIR="${RIG_DIR%$'\r'}"
      [[ "$RIG_DIR" == /* ]] || RIG_DIR="$REPO/$RIG_DIR"
    fi
    [[ -n "${RIG_DIR:-}" ]] || RIG_DIR="$REPO/.rig"
  fi
}

contextual_tips_main() {
  contextual_tips_resolve_paths
  case "${1:-}" in
    --list|list) contextual_tips_list ;;
    --show|show) contextual_tips_show "${2:-}" ;;
    --mark|mark) contextual_tips_mark "${2:-}" ;;
    --reset|reset) contextual_tips_reset "${2:-}" ;;
    --help|-h|help) contextual_tips_usage ;;
    *)
      contextual_tips_usage >&2
      return 2
      ;;
  esac
}

# ── Deterministic selection ───────────────────────────────────────────────────

# Print the selected candidate as "<id>\t<copy>" without spending a sentinel.
# Callers deliver the copy and then call mark_contextual_tip, so a delivery that
# the provider never accepted does not consume the tip's 30-day cooldown.
# Selection is deterministic: the highest priority, catalog order on a tie.
select_contextual_tip() {
  [[ "$RIG_TIP_SOURCE" == "startup" || "$RIG_TIP_SOURCE" == "resume" ||
    "$RIG_TIP_SOURCE" == "prompt" || "$RIG_TIP_SOURCE" == "fork" ]] || return 0
  [[ -f "$RIG_DIR/memory/.rig-tips-disabled" ]] && return 0

  local priority id evidence suppression copy sentinel
  local best_priority=-1 best_id="" best_copy=""
  while IFS='|' read -r priority id evidence suppression copy; do
    [[ "$priority" =~ ^[0-9]+$ && -n "$id" && "$evidence" =~ ^[a-z_]+$ && "$suppression" =~ ^[a-z_]+$ ]] || continue
    sentinel="$RIG_DIR/memory/tips/.tip-${id}-shown"
    tip_recently_shown "$sentinel" && continue
    "$evidence" 2>/dev/null || continue
    "$suppression" 2>/dev/null && continue
    if [[ "$priority" -gt "$best_priority" ]]; then
      best_priority="$priority"
      best_id="$id"
      best_copy="$copy"
    fi
  done < <(tip_catalog)

  [[ -n "$best_id" ]] || return 0
  printf '%s\t%s' "$best_id" "$(tip_render_copy "$best_copy")"
}

# Record that one selected tip was delivered. Returns nonzero when the catalog
# cannot write its sentinel; the caller has already delivered the copy.
mark_contextual_tip() {
  local id="${1:-}"
  [[ -n "$id" ]] || return 1
  mkdir -p "$RIG_DIR/memory/tips" 2>/dev/null || return 1
  touch "$RIG_DIR/memory/tips/.tip-${id}-shown" 2>/dev/null
}

# Select and immediately mark. Kept for callers that deliver the returned copy
# verbatim (the OpenCode lifecycle adapter); new callers must use select and
# mark separately so marking follows a successful emit.
collect_contextual_tip() {
  local selected id copy
  selected=$(select_contextual_tip) || return 0
  [[ -n "$selected" ]] || return 0
  id="${selected%%$'\t'*}"
  copy="${selected#*$'\t'}"
  mark_contextual_tip "$id" || return 0
  printf '%s' "$copy"
}

# Run the CLI only on direct execution. Hooks and tests source this file, and
# the guard stays last so a direct run exits with the CLI's status.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  contextual_tips_main "$@"
fi

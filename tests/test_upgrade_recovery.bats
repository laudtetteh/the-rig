#!/usr/bin/env bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"

setup() {
  TEMP_DIR="$(mktemp -d)"
  LOCK_TEST_FILES=()
  TEST_PROJECT="$TEMP_DIR/project"
  mkdir -p "$TEST_PROJECT"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.email test@test.com
  git -C "$TEST_PROJECT" config user.name Test
}

teardown() {
  if [[ -n "${LOCK_HOLDER_PID:-}" ]]; then
    kill "$LOCK_HOLDER_PID" 2>/dev/null || true
    wait "$LOCK_HOLDER_PID" 2>/dev/null || true
  fi
  local lock_path
  for lock_path in "${LOCK_TEST_FILES[@]}"; do rm -f "$lock_path"; done
  rm -rf "$TEMP_DIR"
}

recover() {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --recover
}

@test "recover restores backed-up files and removes the interrupted journal" {
  printf 'original user configuration\n' > "$TEST_PROJECT/CLAUDE.md"
  mkdir -p "$TEST_PROJECT/.rig-backup/.in-progress"
  printf 'original user configuration\n' > "$TEST_PROJECT/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  printf 'partially overwritten configuration\n' > "$TEST_PROJECT/CLAUDE.md"

  recover

  [ "$status" -eq 0 ]
  grep -Fxq 'original user configuration' "$TEST_PROJECT/CLAUDE.md"
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  [[ "$output" == *"Interrupted upgrade restored"* ]] || return 1
}

@test "recover removes files recorded as created by an interrupted upgrade" {
  printf 'generated file\n' > "$TEST_PROJECT/.rig-generated"
  mkdir -p "$TEST_PROJECT/.rig-backup/.in-progress"
  printf 'created\t.rig-generated\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"

  recover

  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.rig-generated" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
}

@test "successful upgrade finalizes its journal as a recoverable backup" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade

  [ "$status" -eq 0 ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  [ "$(find "$TEST_PROJECT/.rig-backup" -name .journal -type f | wc -l | tr -d ' ')" -ge 1 ]
}

@test "recover rejects traversal entries without deleting the transaction" {
  printf 'outside sentinel\n' > "$TEMP_DIR/outside.txt"
  mkdir -p "$TEST_PROJECT/.rig-backup/.in-progress"
  printf 'created\t../outside.txt\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"

  recover

  [ "$status" -ne 0 ]
  grep -Fxq 'outside sentinel' "$TEMP_DIR/outside.txt"
  [ -f "$TEST_PROJECT/.rig-backup/.in-progress/.journal" ]
  [[ "$output" == *"Unsafe path in interrupted upgrade journal"* ]] || return 1
}

@test "recover rejects symlinked journal destinations without external writes" {
  mkdir -p "$TEMP_DIR/outside-dir"
  ln -s "$TEMP_DIR/outside-dir" "$TEST_PROJECT/escape"
  mkdir -p "$TEST_PROJECT/.rig-backup/.in-progress/escape"
  printf 'created\tescape/created.txt\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"

  recover

  [ "$status" -ne 0 ]
  [ ! -e "$TEMP_DIR/outside-dir/created.txt" ]
  [ -f "$TEST_PROJECT/.rig-backup/.in-progress/.journal" ]
  [[ "$output" == *"Unsafe path in interrupted upgrade journal"* ]] || return 1
}

@test "recover processes both global and project layers before exiting" {
  GLOBAL_HOME="$TEMP_DIR/home"
  mkdir -p "$GLOBAL_HOME/.claude/.rig-backup/.in-progress"
  printf 'global original\n' > "$GLOBAL_HOME/.claude/CLAUDE.md"
  printf 'global original\n' > "$GLOBAL_HOME/.claude/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\n' > "$GLOBAL_HOME/.claude/.rig-backup/.in-progress/.journal"
  printf 'global partial\n' > "$GLOBAL_HOME/.claude/CLAUDE.md"

  mkdir -p "$TEST_PROJECT/.rig-backup/.in-progress"
  printf 'project original\n' > "$TEST_PROJECT/CLAUDE.md"
  printf 'project original\n' > "$TEST_PROJECT/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  printf 'project partial\n' > "$TEST_PROJECT/CLAUDE.md"

  run env HOME="$GLOBAL_HOME" bash "$INSTALLER" \
    --target "$TEST_PROJECT" --project-name Test --tracking repo \
    --global-agent claude --project-agent claude --recover

  [ "$status" -eq 0 ]
  grep -Fxq 'global original' "$GLOBAL_HOME/.claude/CLAUDE.md"
  grep -Fxq 'project original' "$TEST_PROJECT/CLAUDE.md"
  [ ! -e "$GLOBAL_HOME/.claude/.rig-backup/.in-progress" ]
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
  [[ "$output" == *"Interrupted upgrade restored"* ]] || return 1
}

@test "recover exits cleanly after a global-only transaction" {
  GLOBAL_HOME="$TEMP_DIR/home"
  mkdir -p "$GLOBAL_HOME/.claude/.rig-backup/.in-progress"
  printf 'global original\n' > "$GLOBAL_HOME/.claude/CLAUDE.md"
  printf 'global original\n' > "$GLOBAL_HOME/.claude/.rig-backup/.in-progress/CLAUDE.md"
  printf 'backup\tCLAUDE.md\n' > "$GLOBAL_HOME/.claude/.rig-backup/.in-progress/.journal"
  printf 'global partial\n' > "$GLOBAL_HOME/.claude/CLAUDE.md"

  run env HOME="$GLOBAL_HOME" bash "$INSTALLER" \
    --global-only --global-agent claude --recover

  [ "$status" -eq 0 ]
  grep -Fxq 'global original' "$GLOBAL_HOME/.claude/CLAUDE.md"
  [ ! -e "$GLOBAL_HOME/.claude/.rig-backup/.in-progress" ]
  [[ "$output" == *"Recovery complete."* ]] || return 1
}

@test "a global-agent-codex upgrade never leaves an orphaned in-progress transaction (retro-audit finding, found by the whole-branch review before merge)" {
  # Root cause: BACKUP_DIR="" between the global and project layers was
  # unconditional -- it never checked whether a transaction was still
  # active before wiping the pointer needed to finalize it. This was
  # reachable before this fix too (in principle, for any layer-boundary
  # transaction left open), but making upgrade_prepare_mutation()'s
  # missing-destination branch actually open a transaction (a separate fix
  # in this same audit) made it concretely reachable via
  # install-targets.json's first-ever write, right after the global Codex
  # skills loop's own transaction. Confirmed live on a real, previously-
  # installed machine: this exact scenario left a stale .in-progress
  # sitting unfinalized for days, invisibly, until the next such run hit it
  # and refused with "interrupted upgrade transaction exists... recovery is
  # required" -- on a completely clean, otherwise-successful upgrade.
  local fake_home="$TEMP_DIR/fake-home-codex"
  mkdir -p "$fake_home"

  run env HOME="$fake_home" bash "$INSTALLER" \
    --global-only --global-agent codex --strategy upgrade
  [ "$status" -eq 0 ]
  [ ! -e "$fake_home/.rig-backup/.in-progress" ]

  # The real-world symptom: a second, otherwise-unrelated run must still
  # succeed -- it must not hit a phantom "interrupted transaction" left by
  # the first.
  run env HOME="$fake_home" bash "$INSTALLER" \
    --global-only --global-agent codex --strategy upgrade
  [ "$status" -eq 0 ]
  [ ! -e "$fake_home/.rig-backup/.in-progress" ]
}

# ── Issue #444, lane 444-F: transaction coverage for direct-writer mutations ──
#
# Before this lane, upgrade_prepare_mutation() only classified a destination
# (missing/regular-file/conflict) for the smaller set of mutations that write
# a destination in place rather than going through copy_file() — settings.json
# smart-merges (in the moved-project/SubagentStart/[REPO_ROOT] rewrite steps),
# .rigpath, .rig/VERSION, .codex/config.toml, target-state metadata, and the
# [BASE_BRANCH]/[Project Name] substitutions. It never called backup_file(),
# so an existing destination at one of these points had nothing recorded to
# roll back to. These tests prove each of those points now journals a backup
# before mutating, and that recovery restores it.

@test "recover restores a customized .claude/settings.json backed up mid-merge" {
  mkdir -p "$TEST_PROJECT/.claude"
  printf '{"hooks":{}}\n' > "$TEST_PROJECT/.claude/settings.json"
  mkdir -p "$TEST_PROJECT/.rig-backup/.in-progress/.claude"
  printf '{"hooks":{}}\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.claude/settings.json"
  printf 'backup\t.claude/settings.json\n' > "$TEST_PROJECT/.rig-backup/.in-progress/.journal"
  printf '{"hooks":{},"partial":true}\n' > "$TEST_PROJECT/.claude/settings.json"

  recover

  [ "$status" -eq 0 ]
  grep -Fxq '{"hooks":{}}' "$TEST_PROJECT/.claude/settings.json"
  [ ! -e "$TEST_PROJECT/.rig-backup/.in-progress" ]
}

@test "upgrade backs up a customized project settings.json before smart-merging it" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  python3 -c "
import json
p = '$TEST_PROJECT/.claude/settings.json'
d = json.load(open(p))
d.setdefault('permissions', {}).setdefault('allow', []).append('Bash(echo rig-444f-marker:*)')
json.dump(d, open(p, 'w'), indent=2)
"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  # The pre-merge (customized) content must be recoverable from a backup —
  # not just discarded once merge_settings_json() folds it into the new file.
  run grep -rl 'rig-444f-marker' "$TEST_PROJECT/.rig-backup"
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}

@test "upgrade backs up .rig/VERSION and project target-state metadata before rewriting them" {
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  run find "$TEST_PROJECT/.rig-backup" -path '*.rig/VERSION'
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  run find "$TEST_PROJECT/.rig-backup" -path '*.rig/install-targets.json'
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}

@test "upgrade backs up .rigpath before rewriting it in stealth mode" {
  local rig_ext="$TEMP_DIR/external-rig"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$rig_ext" --strategy upgrade
  [ "$status" -eq 0 ]

  # A relative pointer that resolves to the same owned Rig directory is safe
  # to canonicalize; a pointer to another directory now fails closed.
  local relative_rig
  relative_rig="$(python3 - "$TEST_PROJECT" "$rig_ext" <<'PY'
import os, sys
print(os.path.relpath(sys.argv[2], sys.argv[1]))
PY
)"
  printf '%s\n' "$relative_rig" > "$TEST_PROJECT/.rigpath"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$rig_ext" --strategy upgrade
  [ "$status" -eq 0 ]

  # .rigpath is corrected back to the real external dir...
  grep -Fxq "$rig_ext" "$TEST_PROJECT/.rigpath"
  # ...and the prior relative value is recoverable from a backup.
  run grep -rlF "$relative_rig" "$TEST_PROJECT/.rig-backup"
  [ "$status" -eq 0 ]
  [ -n "$output" ]

  # A pointer to a different directory must fail before any upgrade write.
  local owner_before
  owner_before="$(shasum -a 256 "$rig_ext/install-targets.json")"
  printf '%s\n' '/tmp/some-other-rig-dir-that-does-not-exist' > "$TEST_PROJECT/.rigpath"
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking stealth --rig-dir "$rig_ext" --strategy upgrade
  [ "$status" -ne 0 ]
  [[ "$output" == *'Rig directory ownership could not be verified safely'* ]] || return 1
  [ "$(shasum -a 256 "$rig_ext/install-targets.json")" = "$owner_before" ]
  grep -Fxq '/tmp/some-other-rig-dir-that-does-not-exist' "$TEST_PROJECT/.rigpath"
}

@test "finalized transactions against the same base never collide within one run" {
  # A single project-layer upgrade run can legitimately open and finalize more
  # than one transaction (e.g. $TARGET-rooted and an external .rig/-rooted
  # base in external/stealth tracking, or $TARGET vs $TARGET/.rig in
  # repo/local tracking via the [BASE_BRANCH] substitution step). BACKUP_TS
  # and $$ are fixed for the whole run, so revisiting a base previously used
  # this run must not make finish_upgrade_transaction() compute a final_dir
  # that already exists — that used to make `mv` nest the new transaction's
  # contents one level inside the old one instead of leaving two clean,
  # independently-readable transaction directories.
  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  python3 -c "
import json
p = '$TEST_PROJECT/.claude/settings.json'
d = json.load(open(p))
d.setdefault('permissions', {}).setdefault('allow', []).append('Bash(echo rig-444f-marker:*)')
json.dump(d, open(p, 'w'), indent=2)
"

  run bash "$INSTALLER" --project-only --target "$TEST_PROJECT" \
    --project-name Test --tracking repo --strategy upgrade
  [ "$status" -eq 0 ]

  run find "$TEST_PROJECT/.rig-backup" -name ".in-progress"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "global writer lock names the live owner and refuses a second upgrade on timeout" {
  local global_home="$TEMP_DIR/global-home"
  local helper="$REPO_ROOT/installer/upgrade-lock.py"
  local lock
  mkdir -p "$global_home"
  lock="$(python3 "$helper" paths "$global_home")"
  LOCK_TEST_FILES+=("$lock")
  python3 "$helper" prepare "$lock"

  bash -c 'exec 9<"$1"; python3 "$2" acquire "$1" first-project "$$" 2; exec sleep 90' \
    _ "$lock" "$helper" > "$TEMP_DIR/lock-holder.log" 2>&1 &
  LOCK_HOLDER_PID=$!
  local i
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    grep -Fq first-project "$lock" && break
    sleep 0.1
  done
  grep -Fq first-project "$lock"

  run env HOME="$global_home" RIG_GLOBAL_LOCK_TIMEOUT_SEC=1 \
    bash "$INSTALLER" --global-only --global-agent claude --strategy upgrade \
      --target "$TEST_PROJECT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Global upgrade lock busy"* ]] || return 1
  [[ "$output" == *"first-project"* ]] || return 1
  [[ "$output" == *"timed out waiting"* ]] || return 1
  [ ! -e "$global_home/.claude/CLAUDE.md" ]
}

@test "global writer lock coordinates a shared external root across different homes" {
  local helper="$REPO_ROOT/installer/upgrade-lock.py"
  local shared_root="$TEMP_DIR/shared-claude"
  local other_home="$TEMP_DIR/other-home"
  local lock
  mkdir -p "$other_home"
  lock="$(python3 "$helper" paths "$shared_root")"
  LOCK_TEST_FILES+=("$lock")
  python3 "$helper" prepare "$lock"

  bash -c 'exec 9<"$1"; python3 "$2" acquire "$1" shared-root-holder "$$" 2; exec sleep 90' \
    _ "$lock" "$helper" > "$TEMP_DIR/lock-holder.log" 2>&1 &
  LOCK_HOLDER_PID=$!
  local i
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    grep -Fq shared-root-holder "$lock" && break
    sleep 0.1
  done
  grep -Fq shared-root-holder "$lock"

  run env HOME="$other_home" CLAUDE_CONFIG_DIR="$shared_root/.claude" \
    RIG_GLOBAL_LOCK_TIMEOUT_SEC=1 bash "$INSTALLER" --global-only \
      --global-agent claude --strategy upgrade --recover
  [ "$status" -eq 2 ]
  [[ "$output" == *"shared-root-holder"* ]] || return 1
  [[ "$output" == *"timed out waiting"* ]] || return 1
  [ ! -e "$shared_root" ]
}

@test "global writer lock reclaims dead-owner metadata with evidence" {
  local lock="$TEMP_DIR/.rig-global-upgrade.lock"
  local helper="$REPO_ROOT/installer/upgrade-lock.py"
  python3 "$helper" prepare "$lock"
  printf '{"project":"dead-project","pid":99999999,"started_at":"old","process_start":"old"}\n' > "$lock"

  run bash -c 'exec 9<"$1"; python3 "$2" acquire "$1" next-project "$$" 2' \
    _ "$lock" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Reclaimed stale global upgrade lock"* ]] || return 1
  [[ "$output" == *"dead-project"* ]] || return 1
  [[ "$output" == *"recorded process is no longer running"* ]] || return 1
  grep -Fq next-project "$lock"
}

@test "global writer lock clears metadata on an ordinary release" {
  local lock="$TEMP_DIR/.rig-global-upgrade.lock"
  local helper="$REPO_ROOT/installer/upgrade-lock.py"
  python3 "$helper" prepare "$lock"

  run bash -c 'exec 9<"$1"; python3 "$2" acquire "$1" first-project "$$" 2; python3 "$2" release "$1"' \
    _ "$lock" "$helper"
  [ "$status" -eq 0 ]
  [ ! -s "$lock" ]

  run bash -c 'exec 9<"$1"; python3 "$2" acquire "$1" second-project "$$" 2' \
    _ "$lock" "$helper"
  [ "$status" -eq 0 ]
  [[ "$output" != *"Reclaimed stale global upgrade lock"* ]] || return 1
}

@test "global writer lock refuses a symlink without changing its target" {
  local global_home="$TEMP_DIR/global-home"
  local helper="$REPO_ROOT/installer/upgrade-lock.py"
  local lock
  mkdir -p "$global_home"
  lock="$(python3 "$helper" paths "$global_home")"
  LOCK_TEST_FILES+=("$lock")
  printf 'keep outside\n' > "$TEMP_DIR/outside-lock"
  ln -s "$TEMP_DIR/outside-lock" "$lock"

  run env HOME="$global_home" bash "$INSTALLER" --global-only \
    --global-agent claude --strategy upgrade --recover
  [ "$status" -eq 2 ]
  [ "$(cat "$TEMP_DIR/outside-lock")" = "keep outside" ]
  [[ "$output" == *"Global upgrade lock"* ]] || return 1
}

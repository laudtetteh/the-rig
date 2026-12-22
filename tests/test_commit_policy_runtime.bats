#!/usr/bin/env bats

load timeout

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TEST_PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$TEST_PROJECT/.rig/memory"
  git -C "$TEST_PROJECT" init -q
  git -C "$TEST_PROJECT" config user.name 'Rig Test'
  git -C "$TEST_PROJECT" config user.email 'rig@example.test'
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit --allow-empty -qm initial
  git -C "$TEST_PROJECT" branch -m main
  git -C "$TEST_PROJECT" switch -qc fix/runtime
  printf 'issue-tracking: none\n' > "$TEST_PROJECT/CLAUDE.md"
  printf '# Progress\n\n---\n' > "$TEST_PROJECT/.rig/memory/PROGRESS.md"
  install_hooks native
}

install_hooks() {
  local layout="$1" hook_dir
  if [ "$layout" = husky ]; then
    hook_dir="$TEST_PROJECT/.husky"
    mkdir -p "$hook_dir"
    git -C "$TEST_PROJECT" config core.hooksPath .husky
  else
    hook_dir="$TEST_PROJECT/.git/hooks"
    git -C "$TEST_PROJECT" config --unset core.hooksPath 2>/dev/null || true
  fi
  cp "$REPO_ROOT/templates/project/.husky/commit-msg" "$hook_dir/commit-msg"
  cp "$REPO_ROOT/templates/project/.husky/post-commit" "$hook_dir/post-commit"
  cp "$REPO_ROOT/templates/project/.husky/post-merge" "$hook_dir/post-merge"
  cp "$REPO_ROOT/templates/project/.husky/filter-commit-message-inplace.sh" "$hook_dir/filter-commit-message-inplace.sh"
  mkdir -p "$TEST_PROJECT/bin"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$TEST_PROJECT/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig-tracker-config.py" "$TEST_PROJECT/bin/rig-tracker-config.py"
  cp "$REPO_ROOT/templates/project/bin/rig-config" "$TEST_PROJECT/bin/rig-config"
  chmod +x "$hook_dir/commit-msg" "$hook_dir/post-commit" "$hook_dir/post-merge" "$TEST_PROJECT/bin/rig-config"
}

approval_path() {
  local repo="$1" value
  value="$(git -C "$repo" rev-parse --git-path rig-commit-ok)"
  case "$value" in
    /*) ;;
    *) value="$repo/$value" ;;
  esac
  printf '%s\n' "$value"
}

commit_msg_sh_e() {
  local message="$1"
  shift
  printf '%s\n' "$message" > "$BATS_TEST_TMPDIR/commit-message"
  run env "$@" bash -c 'cd "$1" && exec sh -e .git/hooks/commit-msg "$2"' _ \
    "$TEST_PROJECT" "$BATS_TEST_TMPDIR/commit-message"
}

@test "commit-msg is safe under Husky sh -e when optional settings are missing" {
  printf 'issue-tracking: none\n' > "$TEST_PROJECT/CLAUDE.md"
  commit_msg_sh_e 'feat: missing every optional setting'
  [ "$status" -eq 0 ] || return 1

  printf 'issue-tracking: none\nbranch-prefixes: fix/\n' > "$TEST_PROJECT/CLAUDE.md"
  commit_msg_sh_e 'feat: missing subject limit'
  [ "$status" -eq 0 ] || return 1

  printf 'issue-tracking: none\ncommit-subject-max-length: 72\n' > "$TEST_PROJECT/CLAUDE.md"
  commit_msg_sh_e 'feat: missing branch prefixes'
  [ "$status" -eq 0 ] || return 1

  printf 'issue-tracking: none\nbranch-prefixes: fix/\ncommit-subject-max-length: 72\n' > "$TEST_PROJECT/CLAUDE.md"
  commit_msg_sh_e 'feat: missing commit types'
  [ "$status" -eq 0 ] || return 1
}

@test "commit-msg under sh -e reports malformed declared settings cleanly" {
  local setting message expected entry
  for entry in \
    'branch-prefixes: feature//|feat: malformed prefix|Invalid branch prefix' \
    'commit-subject-max-length: zero|feat: malformed limit|must be a positive integer' \
    'commit-types: feat//|feat: malformed types|contains an invalid type' \
    'commit-cleanup: maybe|feat: malformed cleanup|Fix the commit-cleanup: line' \
    'branch-prefixes:|feat: empty prefixes|must be a comma-separated list' \
    'commit-subject-max-length:|feat: empty limit|must be a positive integer'; do
    setting="${entry%%|*}"
    entry="${entry#*|}"
    message="${entry%%|*}"
    expected="${entry#*|}"
    printf 'issue-tracking: none\n%s\n' "$setting" > "$TEST_PROJECT/CLAUDE.md"
    commit_msg_sh_e "$message"
    [ "$status" -ne 0 ] || return 1
    [[ "$output" == *"$expected"* ]] || { echo "Missing '$expected' in: $output" >&3; return 1; }
  done
}

@test "SKIP_COMMIT_VALIDATION under sh -e cannot bypass guarded base-branch policy" {
  git -C "$TEST_PROJECT" switch -q main
  printf 'issue-tracking: none\nhousekeeping: pr-required\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  commit_msg_sh_e 'chore: blocked on base branch' RIG_COMMIT_POLICY=guarded SKIP_COMMIT_VALIDATION=1
  [ "$status" -ne 0 ]
  [[ "$output" == *"Commit to 'main' blocked"* ]] || return 1
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]

  approval
  commit_msg_sh_e 'chore: blocked on base branch' RIG_COMMIT_POLICY=guarded SKIP_COMMIT_VALIDATION=1
  [ "$status" -ne 0 ]
  git -C "$TEST_PROJECT" switch -q fix/runtime
  printf 'issue-tracking: none\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  commit_msg_sh_e 'not a conventional subject' RIG_COMMIT_POLICY=guarded SKIP_COMMIT_VALIDATION=1
  [ "$status" -eq 0 ]
}

@test "commit-msg accepts a configured tracker and reference pattern" {
  printf "issue-tracking: Jira # team tracker\nissue-ref-pattern: '[A-Z]+-[0-9]+'\nissue-ref-example: APP-123\n" > "$TEST_PROJECT/CLAUDE.md"
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: add intake [APP-123]'
  [ "$status" -eq 0 ]
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: reject wrong ref [bad-123]'
  [ "$status" -ne 0 ]
  [[ "$output" == *'[APP-123]'* ]] || return 1
}

@test "commit-msg accepts project-configured custom commit types" {
  printf 'issue-tracking: none\ncommit-types: feat,fix,build\n' > "$TEST_PROJECT/CLAUDE.md"
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'build: compile assets'
  [ "$status" -eq 0 ]
}

@test "commit-msg preserves legacy defaults when the shared config reader is absent" {
  rm "$TEST_PROJECT/bin/rig-config"
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: legacy default'
  [ "$status" -eq 0 ]
}

@test "commit-msg enforces configured branch prefixes and exempts valid prefixes and base branch" {
  printf 'issue-tracking: none\nbranch-prefixes: feature/,chore/\n' > "$TEST_PROJECT/CLAUDE.md"
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: wrong branch'
  [ "$status" -ne 0 ]
  [[ "$output" == *'branch prefix'* ]] || return 1
  git -C "$TEST_PROJECT" branch -m feature/custom
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: configured prefix'
  [ "$status" -eq 0 ]
  git -C "$TEST_PROJECT" checkout -qb develop
  printf 'base-branch: develop\nissue-tracking: none\nbranch-prefixes: feature/,chore/\n' > "$TEST_PROJECT/CLAUDE.md"
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: base branch remains usable'
  [ "$status" -eq 0 ]
}

@test "commit-msg rejects a malformed configured branch prefix" {
  printf 'issue-tracking: none\nbranch-prefixes: feature//\n' > "$TEST_PROJECT/CLAUDE.md"
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: malformed prefix'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Invalid branch prefix 'feature//' in CLAUDE.md"* ]] || return 1
}

@test "commit-msg enforces a configured subject length" {
  printf 'issue-tracking: none\ncommit-subject-max-length: 12\n' > "$TEST_PROJECT/CLAUDE.md"
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: subject is too long'
  [ "$status" -ne 0 ]
  [[ "$output" == *'subject limit'* ]] || return 1
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: short'
  [ "$status" -eq 0 ]
}

@test "tracker helper uses POSIX extended regular expressions for task references" {
  printf "issue-tracking: jira\nissue-ref-pattern: '[[:upper:]]+-[[:digit:]]+'\n" > "$TEST_PROJECT/CLAUDE.md"
  run python3 "$TEST_PROJECT/bin/rig-tracker-config.py" validate-ref "$TEST_PROJECT/CLAUDE.md" APP-123
  [ "$status" -eq 0 ]
  run python3 "$TEST_PROJECT/bin/rig-tracker-config.py" validate-ref "$TEST_PROJECT/CLAUDE.md" app-123
  [ "$status" -ne 0 ]
}

@test "tracker helper refuses a nonregular project configuration" {
  mkfifo "$BATS_TEST_TMPDIR/config-pipe"
  local guard
  guard="$(rig_test_timeout_seconds 10)"
  run python3 - "$TEST_PROJECT/bin/rig-tracker-config.py" "$BATS_TEST_TMPDIR/config-pipe" "$guard" <<'PY'
import subprocess, sys
result = subprocess.run([sys.executable, sys.argv[1], "show", sys.argv[2]],
                        capture_output=True, text=True, timeout=float(sys.argv[3]))
print(result.stderr)
raise SystemExit(result.returncode)
PY
  [ "$status" -ne 0 ]
  [[ "$output" == *"regular file"* ]] || return 1
}

@test "commit-msg accepts generic bracketed refs without a pattern" {
  printf 'issue-tracking: shortcut\n' > "$TEST_PROJECT/CLAUDE.md"
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: add intake [sc-123]'
  [ "$status" -eq 0 ]
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: missing ref'
  [ "$status" -ne 0 ]
}

@test "commit-msg preserves Linear Trello and GUS reference presets" {
  local tracker ref
  for tracker in linear trello gus; do
    case "$tracker" in
      linear) ref=ENG-123 ;;
      trello) ref=trello:a1B2c3 ;;
      gus) ref=W-1234567 ;;
    esac
    printf 'issue-tracking: %s\n' "$tracker" > "$TEST_PROJECT/CLAUDE.md"
    run git -C "$TEST_PROJECT" commit --allow-empty -m "feat: preset [$ref]"
    [ "$status" -eq 0 ] || return 1
  done
}

@test "commit-msg rejects duplicate tracker settings instead of disabling validation" {
  printf 'issue-tracking: github\nissue-tracking: none\n' > "$TEST_PROJECT/CLAUDE.md"
  run git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: missing ref'
  [ "$status" -ne 0 ]
  [[ "$output" == *'duplicate issue-tracking'* ]] || return 1
}

approval() { touch "$(approval_path "$TEST_PROJECT")"; }
commit_count() { git -C "$TEST_PROJECT" rev-list --count HEAD; }

@test "missing and stale approval errors name the separate sentinel call" {
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: guidance [#593]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"create sentinel in a separate shell call"* ]] || return 1
  approval
  touch -t 200001010000 "$(approval_path "$TEST_PROJECT")"
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: guidance [#593]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"stale"* && "$output" == *"separate shell call"* ]] || return 1
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
}

@test "commit-msg capability argument is side-effect-free and not an approval bypass" {
  run env RIG_COMMIT_POLICY=guarded bash -c 'cd "$1" && .git/hooks/commit-msg --rig-policy-probe' _ "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  [ "$output" = 'rig-commit-policy-v1' ]
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: probe [#593]'
  [ "$status" -ne 0 ]
  [[ "$output" == *'Approval is missing'* ]] || return 1
}

@test "guarded progress stub tags a supplied session anchor for SessionEnd" {
  approval
  run env RIG_COMMIT_POLICY=guarded RIG_SESSION_ANCHOR=anchor-a \
    git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: tagged [#593]'
  [ "$status" -eq 0 ]
  hash="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  grep -Fq "[$hash] <!-- sid:anchor-a -->" "$TEST_PROJECT/.rig/memory/PROGRESS.md"
}

@test "generated script and escaped git cannot commit without approval" {
  printf '#!/bin/sh\ngit -C "%s" commit --allow-empty -m "fix: generated [#593]"\n' "$TEST_PROJECT" > "$BATS_TEST_TMPDIR/generated.sh"
  chmod +x "$BATS_TEST_TMPDIR/generated.sh"
  run env RIG_COMMIT_POLICY=guarded "$BATS_TEST_TMPDIR/generated.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *'Approval is missing'* ]] || return 1
  run env RIG_COMMIT_POLICY=guarded bash -c 'g\it -C "$1" commit --allow-empty -m "fix: escaped [#593]"' _ "$TEST_PROJECT"
  [ "$status" -ne 0 ]
  [[ "$output" == *'Approval is missing'* ]] || return 1
  [ "$(commit_count)" -eq 1 ]
}

@test "SKIP_COMMIT_VALIDATION cannot bypass approval, but human commits remain possible" {
  run env RIG_COMMIT_POLICY=guarded SKIP_COMMIT_VALIDATION=1 git -C "$TEST_PROJECT" commit --allow-empty -m 'anything'
  [ "$status" -ne 0 ]
  [[ "$output" == *'Approval is missing'* ]] || return 1
  approval
  run env SKIP_COMMIT_VALIDATION=1 git -C "$TEST_PROJECT" commit --allow-empty -m 'human commit'
  [ "$status" -eq 0 ]
  [ -f "$(approval_path "$TEST_PROJECT")" ]
  if grep -q 'Auto-logged' "$TEST_PROJECT/.rig/memory/PROGRESS.md"; then return 1; fi
  run env RIG_COMMIT_POLICY=guarded SKIP_COMMIT_VALIDATION=1 git -C "$TEST_PROJECT" commit --allow-empty -m 'agent commit'
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
  grep -q 'Auto-logged by post-commit' "$TEST_PROJECT/.rig/memory/PROGRESS.md"
}

@test "approval is consumed once across repeated attempts and on a rejected branch" {
  approval
  run env RIG_COMMIT_POLICY=guarded bash -c 'git -C "$1" commit --allow-empty -m "fix: first [#593]" && git -C "$1" commit --allow-empty -m "fix: second [#593]"' _ "$TEST_PROJECT"
  [ "$status" -ne 0 ]
  [ "$(commit_count)" -eq 2 ]
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
  git -C "$TEST_PROJECT" switch -q main
  printf 'issue-tracking: none\nhousekeeping: direct-push\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded SKIP_COMMIT_VALIDATION=1 git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: blocked [#593]'
  [ "$status" -ne 0 ]
  [[ "$output" == *'Direct-to-main commit blocked'* ]] || return 1
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
}

@test "commit-msg protects the configured base branch like main" {
  git -C "$TEST_PROJECT" switch -qc develop
  printf 'issue-tracking: none\nbase-branch: develop\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: blocked [#659]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Commit to 'develop' blocked"* ]] || return 1

  printf 'issue-tracking: none\nbase-branch: develop\nhousekeeping: direct-push\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: blocked [#659]'
  [ "$status" -ne 0 ]
  [[ "$output" == *'Direct-to-develop commit blocked'* ]] || return 1
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'docs: allowed [#659]'
  [ "$status" -eq 0 ]
  [ "$(git -C "$TEST_PROJECT" log -1 --format=%s)" = 'docs: allowed [#659]' ]

  git -C "$TEST_PROJECT" switch -qc feat/on-top
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: feature branch [#659]'
  [ "$status" -eq 0 ]
}

@test "commit-msg enforces pr-required, ask, and direct-push on the base branch" {
  git -C "$TEST_PROJECT" switch -q main
  printf 'issue-tracking: none\nhousekeeping: pr-required\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'docs: blocked [#699]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Commit to 'main' blocked"* ]] || return 1

  printf 'issue-tracking: none\nhousekeeping: ask\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'docs: ask [#699]'
  [ "$status" -ne 0 ]
  [[ "$output" == *'Ask the user'* ]] || return 1
  [[ "$output" == *'set housekeeping: direct-push'* ]] || return 1

  printf 'issue-tracking: none\nhousekeeping: direct-push\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'docs: allowed [#699]'
  [ "$status" -eq 0 ]
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'feat: blocked [#699]'
  [ "$status" -ne 0 ]
  [[ "$output" == *'Direct-to-main commit blocked'* ]] || return 1

  printf 'issue-tracking: none\nhousekeeping: direct-push\nhousekeeping: ask\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'docs: duplicate [#699]'
  [ "$status" -ne 0 ]
  [[ "$output" == *'Invalid housekeeping setting'* ]] || return 1
}

@test "commit-msg protects a configured base branch containing a slash" {
  git -C "$TEST_PROJECT" switch -qc release/v2
  printf 'issue-tracking: none\nbase-branch: release/v2\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: blocked [#659]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Commit to 'release/v2' blocked"* ]] || return 1
}

@test "commit-msg protects a quoted configured base branch" {
  git -C "$TEST_PROJECT" switch -qc develop
  printf 'issue-tracking: none\nbase-branch: "develop"\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: blocked [#659]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Commit to 'develop' blocked"* ]] || return 1

  printf "issue-tracking: none\nbase-branch: 'develop'  # integration\n" > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: blocked [#659]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Commit to 'develop' blocked"* ]] || return 1
}

@test "prepared -F subject created in same shell call determines direct-push policy" {
  git -C "$TEST_PROJECT" switch -q main
  printf 'issue-tracking: none\nhousekeeping: direct-push\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded bash -c 'printf "docs: approved [#593]\n" > "$1"; git -C "$2" commit --allow-empty -F "$1"' _ "$BATS_TEST_TMPDIR/message" "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  [ "$(git -C "$TEST_PROJECT" log -1 --format=%s)" = 'docs: approved [#593]' ]
  approval
  run env RIG_COMMIT_POLICY=guarded bash -c 'printf "fix: blocked [#593]\n" > "$1"; git -C "$2" commit --allow-empty -F "$1"' _ "$BATS_TEST_TMPDIR/message" "$TEST_PROJECT"
  [ "$status" -ne 0 ]
  [[ "$output" == *'Direct-to-main commit blocked'* ]] || return 1
}

@test "Git environment overrides use the committed linked worktree approval and progress" {
  linked="$BATS_TEST_TMPDIR/linked"
  git -C "$TEST_PROJECT" worktree add -qb fix/linked "$linked"
  mkdir -p "$linked/.rig/memory"
  mkdir -p "$linked/bin"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$linked/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig-tracker-config.py" "$linked/bin/rig-tracker-config.py"
  printf '# Linked progress\n\n---\n' > "$linked/.rig/memory/PROGRESS.md"
  approval
  linked_git_dir="$(git -C "$linked" rev-parse --absolute-git-dir)"
  run env RIG_COMMIT_POLICY=guarded GIT_DIR="$linked_git_dir" GIT_WORK_TREE="$linked" git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: linked [#593]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"$(approval_path "$linked")"* ]] || return 1
  [ -f "$(approval_path "$TEST_PROJECT")" ]
  touch "$(approval_path "$linked")"
  run env RIG_COMMIT_POLICY=guarded GIT_DIR="$linked_git_dir" GIT_WORK_TREE="$linked" git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: linked [#593]'
  [ "$status" -eq 0 ]
  hash="$(git -C "$linked" rev-parse HEAD)"
  grep -Fq "$hash" "$linked/.rig/memory/PROGRESS.md"
  if grep -Fq "$hash" "$TEST_PROJECT/.rig/memory/PROGRESS.md"; then return 1; fi
}

@test "guarded stub preserves existing CRLF and UTF-8 text under a C locale" {
  local progress hash
  progress="$TEST_PROJECT/.rig/memory/PROGRESS.md"
  PROGRESS_F="$progress" python3 -c 'import os; open(os.environ["PROGRESS_F"],"wb").write("# Progress — café\r\n\r\n---\r\nTail\r\n".encode("utf-8"))'
  approval
  run env LC_ALL=C PYTHONUTF8=0 RIG_COMMIT_POLICY=guarded \
    git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: locale [#593]'
  [ "$status" -eq 0 ]
  hash="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  PROGRESS_F="$progress" COMMIT_HASH="$hash" python3 -c 'import os; data=open(os.environ["PROGRESS_F"],"rb").read(); assert "# Progress — café\r\n\r\n---\r\n".encode("utf-8") in data and b"Tail\r\n" in data and os.environ["COMMIT_HASH"].encode() in data'
}

@test "shared external progress lock serializes guarded commits from two worktrees" {
  local linked external progress ready release locker first_hook second_hook hash_a hash_b i
  local fakebin real_python ready_a ready_b
  linked="$BATS_TEST_TMPDIR/progress-linked"
  external="$BATS_TEST_TMPDIR/shared-progress-rig"
  git -C "$TEST_PROJECT" worktree add -qb fix/progress-linked "$linked"
  mkdir -p "$linked/bin"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$linked/bin/rig-path.py"
  mkdir -p "$external/memory"
  progress="$external/memory/PROGRESS.md"
  printf '# Shared progress\n\n---\n' > "$progress"
  printf '%s\n' "$external" > "$TEST_PROJECT/.rigpath"
  printf '%s\n' "$external" > "$linked/.rigpath"
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit --allow-empty -qm 'fix: primary [#593]'
  git -C "$linked" -c core.hooksPath=/dev/null commit --allow-empty -qm 'fix: linked [#593]'
  hash_a="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  hash_b="$(git -C "$linked" rev-parse HEAD)"
  [ "$hash_a" != "$hash_b" ]

  ready="$BATS_TEST_TMPDIR/lock-ready"
  release="$BATS_TEST_TMPDIR/lock-release"
  python3 - "$external/memory/.progress.lock" "$ready" "$release" <<'PY' &
import fcntl, pathlib, sys, time
lock_path, ready, release = map(pathlib.Path, sys.argv[1:])
with open(lock_path, "a+") as lock:
    fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
    ready.touch()
    deadline = time.monotonic() + 5
    while not release.exists() and time.monotonic() < deadline:
        time.sleep(0.02)
PY
  locker=$!
  for i in 1 2 3 4 5 6 7 8 9 10; do
    [ -e "$ready" ] && break
    sleep 0.05
  done
  [ -e "$ready" ]
  fakebin="$BATS_TEST_TMPDIR/python-probe-bin"
  mkdir -p "$fakebin"
  real_python="$(command -v python3)"
  cat > "$fakebin/python3" <<'SH'
#!/bin/sh
: > "$RIG_TEST_READY_FILE"
exec "$RIG_TEST_REAL_PYTHON" "$@"
SH
  chmod +x "$fakebin/python3"
  ready_a="$BATS_TEST_TMPDIR/hook-a-ready"
  ready_b="$BATS_TEST_TMPDIR/hook-b-ready"
  (cd "$TEST_PROJECT" && RIG_TEST_READY_FILE="$ready_a" RIG_TEST_REAL_PYTHON="$real_python" \
    PATH="$fakebin:$PATH" RIG_COMMIT_POLICY=guarded .git/hooks/post-commit) &
  first_hook=$!
  (cd "$linked" && RIG_TEST_READY_FILE="$ready_b" RIG_TEST_REAL_PYTHON="$real_python" \
    PATH="$fakebin:$PATH" RIG_COMMIT_POLICY=guarded "$TEST_PROJECT/.git/hooks/post-commit") &
  second_hook=$!
  for i in {1..40}; do
    [ -e "$ready_a" ] && [ -e "$ready_b" ] && break
    sleep 0.05
  done
  [ -e "$ready_a" ] && [ -e "$ready_b" ]
  sleep 0.5
  kill -0 "$first_hook" 2>/dev/null || { touch "$release"; return 1; }
  kill -0 "$second_hook" 2>/dev/null || { touch "$release"; return 1; }
  if grep -Fq "$hash_a" "$progress" || grep -Fq "$hash_b" "$progress"; then
    touch "$release"
    return 1
  fi
  touch "$release"
  wait "$locker"
  wait "$first_hook"
  wait "$second_hook"
  [ "$(grep -Fc "$hash_a" "$progress")" -eq 1 ]
  [ "$(grep -Fc "$hash_b" "$progress")" -eq 1 ]
}

@test "stealth .rigpath and Husky layout use the per-worktree approval" {
  install_hooks husky
  external="$BATS_TEST_TMPDIR/external-rig"
  mkdir -p "$external/memory"
  printf '# External progress\n\n---\n' > "$external/memory/PROGRESS.md"
  printf '%s\n' "$external" > "$TEST_PROJECT/.rigpath"
  touch "$external/memory/.rig-commit-ok"
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: external [#593]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Approval is missing"* ]] || return 1
  [ -f "$external/memory/.rig-commit-ok" ]
  rm "$external/memory/.rig-commit-ok"
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: external [#593]'
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
  grep -Fq "$(git -C "$TEST_PROJECT" rev-parse HEAD)" "$external/memory/PROGRESS.md"
}

@test "guarded approval is isolated per linked worktree sharing an external Rig dir" {
  local linked_a="$BATS_TEST_TMPDIR/isolated-a" linked_b="$BATS_TEST_TMPDIR/isolated-b"
  local external="$BATS_TEST_TMPDIR/shared-approval-rig"
  git -C "$TEST_PROJECT" worktree add -qb fix/isolated-a "$linked_a"
  git -C "$TEST_PROJECT" worktree add -qb fix/isolated-b "$linked_b"
  mkdir -p "$external/memory" "$linked_a/bin" "$linked_b/bin"
  printf '# Shared progress\n\n---\n' > "$external/memory/PROGRESS.md"
  printf '%s\n' "$external" > "$TEST_PROJECT/.rigpath"
  printf '%s\n' "$external" > "$linked_a/.rigpath"
  printf '%s\n' "$external" > "$linked_b/.rigpath"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$linked_a/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig-path.py" "$linked_b/bin/rig-path.py"
  cp "$REPO_ROOT/templates/project/bin/rig-tracker-config.py" "$linked_a/bin/rig-tracker-config.py"
  cp "$REPO_ROOT/templates/project/bin/rig-tracker-config.py" "$linked_b/bin/rig-tracker-config.py"
  touch "$(approval_path "$linked_a")" "$(approval_path "$linked_b")"
  [ "$(approval_path "$linked_a")" != "$(approval_path "$linked_b")" ]

  run env RIG_COMMIT_POLICY=guarded git -C "$linked_a" commit --allow-empty -m 'fix: isolated a [#593]'
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$linked_a")" ]
  [ -f "$(approval_path "$linked_b")" ]
  run env RIG_COMMIT_POLICY=guarded git -C "$linked_b" commit --allow-empty -m 'fix: isolated b [#593]'
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$linked_b")" ]
  grep -Fq "$(git -C "$linked_a" rev-parse HEAD)" "$external/memory/PROGRESS.md"
  grep -Fq "$(git -C "$linked_b" rev-parse HEAD)" "$external/memory/PROGRESS.md"
}

@test "hookless fallback logs the linked worktree and leaves main progress untouched" {
  linked="$BATS_TEST_TMPDIR/linked-hookless"
  git -C "$TEST_PROJECT" worktree add -qb fix/linked-hookless "$linked"
  mkdir -p "$linked/.rig/memory" "$TEST_PROJECT/.claude/hooks"
  printf '# Linked progress\n\n---\n' > "$linked/.rig/memory/PROGRESS.md"
  cp "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" "$TEST_PROJECT/.claude/hooks/pre-tool.sh"
  cp "$REPO_ROOT/templates/project/.claude/hooks/post-tool.sh" "$TEST_PROJECT/.claude/hooks/post-tool.sh"
  mv "$TEST_PROJECT/.git/hooks/commit-msg" "$TEST_PROJECT/.git/hooks/commit-msg.saved"
  mv "$TEST_PROJECT/.git/hooks/post-commit" "$TEST_PROJECT/.git/hooks/post-commit.saved"
  touch "$(approval_path "$linked")"
  command="RIG_COMMIT_POLICY=guarded git -C '$linked' commit --allow-empty -m 'fix: linked fallback [#593]'"
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_use_id":"linked-fallback","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$TEST_PROJECT" "$command")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' _ "$TEST_PROJECT" "$payload"
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$linked")" ]

  run env RIG_COMMIT_POLICY=guarded git -C "$linked" commit --allow-empty -m 'fix: linked fallback [#593]'
  [ "$status" -eq 0 ]
  commit_output="$output"
  post_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"linked-fallback","tool_response":{"stdout":sys.argv[1]}}))' "$commit_output")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$post_payload"
  [ "$status" -eq 0 ]
  hash="$(git -C "$linked" rev-parse HEAD)"
  grep -Fq "$hash" "$linked/.rig/memory/PROGRESS.md"
  if grep -Fq "$hash" "$TEST_PROJECT/.rig/memory/PROGRESS.md"; then return 1; fi
}

@test "custom commit-msg hook still logs when post-commit is missing" {
  local hooks command payload commit_output post_payload hash
  hooks="$TEST_PROJECT/.custom-hooks"
  mkdir -p "$hooks" "$TEST_PROJECT/.claude/hooks"
  cp "$REPO_ROOT/templates/project/.husky/commit-msg" "$hooks/commit-msg"
  cp "$REPO_ROOT/templates/project/.husky/filter-commit-message-inplace.sh" "$hooks/filter-commit-message-inplace.sh"
  cp "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" "$TEST_PROJECT/.claude/hooks/pre-tool.sh"
  cp "$REPO_ROOT/templates/project/.claude/hooks/post-tool.sh" "$TEST_PROJECT/.claude/hooks/post-tool.sh"
  chmod +x "$hooks/commit-msg"
  git -C "$TEST_PROJECT" config core.hooksPath .custom-hooks
  approval
  command='RIG_COMMIT_POLICY=guarded git commit --allow-empty -m "fix: custom hooks [#593]"'
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_use_id":"custom-hook-commit","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$TEST_PROJECT" "$command")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' _ "$TEST_PROJECT" "$payload"
  [ "$status" -eq 0 ]
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: custom hooks [#593]'
  [ "$status" -eq 0 ]
  commit_output="$output"
  post_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"custom-hook-commit","tool_response":{"stdout":sys.argv[1]}}))' "$commit_output")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$post_payload"
  [ "$status" -eq 0 ]
  hash="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  grep -Fq "$hash" "$TEST_PROJECT/.rig/memory/PROGRESS.md"
  [ "$(grep -Fc "$hash" "$TEST_PROJECT/.rig/memory/PROGRESS.md")" -eq 1 ]
}

@test "PostToolUse fallback does not duplicate an active post-commit stub" {
  local command payload commit_output post_payload hash
  mkdir -p "$TEST_PROJECT/.claude/hooks"
  cp "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" "$TEST_PROJECT/.claude/hooks/pre-tool.sh"
  cp "$REPO_ROOT/templates/project/.claude/hooks/post-tool.sh" "$TEST_PROJECT/.claude/hooks/post-tool.sh"
  approval
  command='RIG_COMMIT_POLICY=guarded git commit --allow-empty -m "fix: one stub [#593]"'
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_use_id":"native-hook-commit","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$TEST_PROJECT" "$command")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' _ "$TEST_PROJECT" "$payload"
  [ "$status" -eq 0 ]
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: one stub [#593]'
  [ "$status" -eq 0 ]
  commit_output="$output"
  post_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"native-hook-commit","tool_response":{"stdout":sys.argv[1]}}))' "$commit_output")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$post_payload"
  [ "$status" -eq 0 ]
  hash="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  [ "$(grep -Fc "$hash" "$TEST_PROJECT/.rig/memory/PROGRESS.md")" -eq 1 ]
}

@test "hookless pending events in an external Rig dir log two worktrees out of order" {
  local linked_a linked_b external command payload_a payload_b output_a output_b post_a post_b id_a id_b
  linked_a="$BATS_TEST_TMPDIR/hookless-a"
  linked_b="$BATS_TEST_TMPDIR/hookless-b"
  external="$BATS_TEST_TMPDIR/invoking-rig"
  git -C "$TEST_PROJECT" worktree add -qb fix/hookless-a "$linked_a"
  git -C "$TEST_PROJECT" worktree add -qb fix/hookless-b "$linked_b"
  mkdir -p "$linked_a/.rig/memory" "$linked_b/.rig/memory" "$external/memory" "$TEST_PROJECT/.claude/hooks"
  printf '# A progress\n\n---\n' > "$linked_a/.rig/memory/PROGRESS.md"
  printf '# B progress\n\n---\n' > "$linked_b/.rig/memory/PROGRESS.md"
  printf '%s\n' "$external" > "$TEST_PROJECT/.rigpath"
  cp "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" "$TEST_PROJECT/.claude/hooks/pre-tool.sh"
  cp "$REPO_ROOT/templates/project/.claude/hooks/post-tool.sh" "$TEST_PROJECT/.claude/hooks/post-tool.sh"
  mv "$TEST_PROJECT/.git/hooks/commit-msg" "$TEST_PROJECT/.git/hooks/commit-msg.saved"
  mv "$TEST_PROJECT/.git/hooks/post-commit" "$TEST_PROJECT/.git/hooks/post-commit.saved"

  touch "$(approval_path "$linked_a")"
  command="RIG_COMMIT_POLICY=guarded git -C '$linked_a' commit --allow-empty -m 'fix: first [#593]'"
  payload_a="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_use_id":"fallback-a","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$TEST_PROJECT" "$command")"
  command="RIG_COMMIT_POLICY=guarded git -C '$linked_b' commit --allow-empty -m 'fix: second [#593]'"
  payload_b="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_use_id":"fallback-b","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$TEST_PROJECT" "$command")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' _ "$TEST_PROJECT" "$payload_a"
  [ "$status" -eq 0 ]
  touch "$(approval_path "$linked_b")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/pre-tool.sh' _ "$TEST_PROJECT" "$payload_b"
  [ "$status" -eq 0 ]
  id_a="$(python3 -c 'import hashlib; print(hashlib.sha256(b"fallback-a").hexdigest()[:16])')"
  id_b="$(python3 -c 'import hashlib; print(hashlib.sha256(b"fallback-b").hexdigest()[:16])')"
  [ -f "$external/memory/.rig-commit-fallback-pending-$id_a" ]
  [ -f "$external/memory/.rig-commit-fallback-pending-$id_b" ]

  run env RIG_COMMIT_POLICY=guarded git -C "$linked_a" commit --allow-empty -m 'fix: first [#593]'
  [ "$status" -eq 0 ]
  output_a="$output"
  run env RIG_COMMIT_POLICY=guarded git -C "$linked_b" commit --allow-empty -m 'fix: second [#593]'
  [ "$status" -eq 0 ]
  output_b="$output"
  post_a="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"fallback-a","tool_response":{"stdout":sys.argv[1]}}))' "$output_a")"
  post_b="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"fallback-b","tool_response":{"stdout":sys.argv[1]}}))' "$output_b")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$post_b"
  [ "$status" -eq 0 ]
  run bash -c 'cd "$1" && printf "%s" "$2" | bash .claude/hooks/post-tool.sh' _ "$TEST_PROJECT" "$post_a"
  [ "$status" -eq 0 ]
  grep -Fq "$(git -C "$linked_a" rev-parse HEAD)" "$linked_a/.rig/memory/PROGRESS.md"
  grep -Fq "$(git -C "$linked_b" rev-parse HEAD)" "$linked_b/.rig/memory/PROGRESS.md"
  [ ! -e "$external/memory/.rig-commit-fallback-pending-$id_a" ]
  [ ! -e "$external/memory/.rig-commit-fallback-pending-$id_b" ]
}

@test "hookless PostToolUse from outside Git logs target and preserves branch warning" {
  local outside command payload commit_output post_payload warning_payload hash
  outside="$BATS_TEST_TMPDIR/outside-git"
  mkdir -p "$outside" "$TEST_PROJECT/.claude/hooks"
  cp "$REPO_ROOT/templates/project/.claude/hooks/pre-tool.sh" "$TEST_PROJECT/.claude/hooks/pre-tool.sh"
  cp "$REPO_ROOT/templates/project/.claude/hooks/post-tool.sh" "$TEST_PROJECT/.claude/hooks/post-tool.sh"
  mv "$TEST_PROJECT/.git/hooks/commit-msg" "$TEST_PROJECT/.git/hooks/commit-msg.saved"
  mv "$TEST_PROJECT/.git/hooks/post-commit" "$TEST_PROJECT/.git/hooks/post-commit.saved"
  PROGRESS_F="$TEST_PROJECT/.rig/memory/PROGRESS.md" python3 -c 'import os; open(os.environ["PROGRESS_F"],"wb").write("# Progress — café\r\n\r\n---\r\nTail\r\n".encode("utf-8"))'
  approval
  command="RIG_COMMIT_POLICY=guarded git -C '$TEST_PROJECT' commit --allow-empty -m 'fix: outside [#593]'"
  payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_use_id":"outside-git","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$outside" "$command")"
  run bash -c 'cd "$1" && printf "%s" "$2" | bash "$3"' _ "$outside" "$payload" "$TEST_PROJECT/.claude/hooks/pre-tool.sh"
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: outside [#593]'
  [ "$status" -eq 0 ]
  commit_output="$output"
  post_payload="$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"outside-git","tool_response":{"stdout":sys.argv[1]}}))' "$commit_output")"
  run env LC_ALL=C PYTHONUTF8=0 RIG_SESSION_ANCHOR=outside-anchor bash -c 'cd "$1" && printf "%s" "$2" | bash "$3"' _ "$outside" "$post_payload" "$TEST_PROJECT/.claude/hooks/post-tool.sh"
  [ "$status" -eq 0 ]
  hash="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  grep -Fq "$hash" "$TEST_PROJECT/.rig/memory/PROGRESS.md"
  grep -Fq "<!-- sid:outside-anchor -->" "$TEST_PROJECT/.rig/memory/PROGRESS.md"
  PROGRESS_F="$TEST_PROJECT/.rig/memory/PROGRESS.md" python3 -c 'import os; data=open(os.environ["PROGRESS_F"],"rb").read(); assert "# Progress — café\r\n\r\n---\r\n".encode("utf-8") in data and b"Tail\r\n" in data'

  warning_payload='{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":{"stdout":"Switched to a new branch '\''weird'\''"}}'
  run bash -c 'cd "$1" && printf "%s" "$2" | bash "$3"' _ "$outside" "$warning_payload" "$TEST_PROJECT/.claude/hooks/post-tool.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"doesn't follow naming conventions"* ]] || return 1
}

@test "stale approval expires before an actual commit" {
  approval
  touch -t 200001010000 "$(approval_path "$TEST_PROJECT")"
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: stale [#593]'
  [ "$status" -ne 0 ]
  [[ "$output" == *'stale'* ]] || return 1
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
}

@test "guarded cherry-pick replay does not consume approval or log a stub" {
  printf 'source\n' > "$TEST_PROJECT/source.txt"
  git -C "$TEST_PROJECT" add source.txt
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit -qm 'fix: source [#593]'
  source_sha="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  git -C "$TEST_PROJECT" switch -q main
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" cherry-pick "$source_sha"
  [ "$status" -eq 0 ]
  [ -f "$(approval_path "$TEST_PROJECT")" ]
  if grep -q 'Auto-logged' "$TEST_PROJECT/.rig/memory/PROGRESS.md"; then return 1; fi
}

@test "guarded rebase replay does not consume approval or log a stub" {
  printf 'topic\n' > "$TEST_PROJECT/topic.txt"
  git -C "$TEST_PROJECT" add topic.txt
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit -qm 'fix: topic [#593]'
  git -C "$TEST_PROJECT" switch -q main
  printf 'base\n' > "$TEST_PROJECT/base.txt"
  git -C "$TEST_PROJECT" add base.txt
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit -qm 'chore: base [#593]'
  git -C "$TEST_PROJECT" switch -q fix/runtime
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" rebase main
  [ "$status" -eq 0 ]
  [ -f "$(approval_path "$TEST_PROJECT")" ]
  if grep -q 'Auto-logged' "$TEST_PROJECT/.rig/memory/PROGRESS.md"; then return 1; fi
}

@test "guarded generated merge commit requires one approval and logs final SHA" {
  git -C "$TEST_PROJECT" switch -qc fix/merge-source
  printf 'topic\n' > "$TEST_PROJECT/topic.txt"
  git -C "$TEST_PROJECT" add topic.txt
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit -qm 'fix: topic [#593]'
  git -C "$TEST_PROJECT" switch -q fix/runtime
  printf 'base\n' > "$TEST_PROJECT/base.txt"
  git -C "$TEST_PROJECT" add base.txt
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit -qm 'chore: base [#593]'

  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" merge --no-ff -m 'chore: merge topic [#593]' fix/merge-source
  [ "$status" -ne 0 ]
  [[ "$output" == *'Approval is missing'* ]] || return 1
  if grep -q 'Auto-logged' "$TEST_PROJECT/.rig/memory/PROGRESS.md"; then return 1; fi
  [ ! -e "$(git -C "$TEST_PROJECT" rev-parse --absolute-git-dir)/rig-merge-progress-pending" ]
  git -C "$TEST_PROJECT" merge --abort

  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" merge --no-ff -m 'chore: merge topic [#593]' fix/merge-source
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
  [ ! -e "$(git -C "$TEST_PROJECT" rev-parse --absolute-git-dir)/rig-merge-progress-pending" ]
  hash="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  grep -Fq "$hash" "$TEST_PROJECT/.rig/memory/PROGRESS.md"
  grep -Fq "merge_sha=$hash" "$TEST_PROJECT/.rig/memory/.post-merge-pending"
  [ "$(grep -Fc "$hash" "$TEST_PROJECT/.rig/memory/PROGRESS.md")" -eq 1 ]
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: second [#593]'
  [ "$status" -ne 0 ]
  [[ "$output" == *'Approval is missing'* ]] || return 1
  [ ! -e "$(git -C "$TEST_PROJECT" rev-parse --absolute-git-dir)/rig-merge-progress-pending" ]
}

@test "guarded manual merge completion enforces base-branch policy and logs final SHA" {
  git -C "$TEST_PROJECT" switch -q main
  git -C "$TEST_PROJECT" switch -qc fix/conflict
  printf 'topic\n' > "$TEST_PROJECT/conflict.txt"
  git -C "$TEST_PROJECT" add conflict.txt
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit -qm 'fix: topic [#593]'
  git -C "$TEST_PROJECT" switch -q main
  printf 'main\n' > "$TEST_PROJECT/conflict.txt"
  git -C "$TEST_PROJECT" add conflict.txt
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit -qm 'chore: main [#593]'
  run git -C "$TEST_PROJECT" merge --no-ff fix/conflict
  [ "$status" -ne 0 ]
  [ -f "$(git -C "$TEST_PROJECT" rev-parse --absolute-git-dir)/MERGE_HEAD" ]
  printf 'resolved\n' > "$TEST_PROJECT/conflict.txt"
  git -C "$TEST_PROJECT" add conflict.txt

  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit -m 'chore: resolved merge [#593]'
  [ "$status" -ne 0 ]
  [[ "$output" == *'Approval is missing'* ]] || return 1
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit -m 'chore: resolved merge [#593]'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Commit to 'main' blocked"* ]] || return 1
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]

  printf 'issue-tracking: none\nhousekeeping: direct-push\n' > "$TEST_PROJECT/CLAUDE.md"
  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit -m 'fix: resolved merge [#593]'
  [ "$status" -ne 0 ]
  [[ "$output" == *'Direct-to-main commit blocked'* ]] || return 1
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]

  approval
  run env RIG_COMMIT_POLICY=guarded git -C "$TEST_PROJECT" commit -m 'chore: resolved merge [#593]'
  [ "$status" -eq 0 ]
  [ ! -f "$(approval_path "$TEST_PROJECT")" ]
  [ ! -e "$(git -C "$TEST_PROJECT" rev-parse --absolute-git-dir)/rig-merge-progress-pending" ]
  hash="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  grep -Fq "$hash" "$TEST_PROJECT/.rig/memory/PROGRESS.md"
  [ "$(grep -Fc "$hash" "$TEST_PROJECT/.rig/memory/PROGRESS.md")" -eq 1 ]
}

@test "post-merge honors post-commit executability and native shebang" {
  local hook_dir merge_marker first second
  git -C "$TEST_PROJECT" switch -qc fix/merge-probe-source
  printf 'topic\n' > "$TEST_PROJECT/topic.txt"
  git -C "$TEST_PROJECT" add topic.txt
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit -qm 'fix: topic [#593]'
  git -C "$TEST_PROJECT" switch -q fix/runtime
  printf 'base\n' > "$TEST_PROJECT/base.txt"
  git -C "$TEST_PROJECT" add base.txt
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit -qm 'chore: base [#593]'
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null merge --no-ff -qm 'chore: merge topic [#593]' fix/merge-probe-source
  hook_dir="$TEST_PROJECT/.git/hooks"
  merge_marker="$(git -C "$TEST_PROJECT" rev-parse --absolute-git-dir)/rig-merge-progress-pending"
  first="$(git -C "$TEST_PROJECT" rev-parse 'HEAD^1')"
  second="$(git -C "$TEST_PROJECT" rev-parse 'HEAD^2')"
  printf '%s\n%s\n' "$first" "$second" > "$merge_marker"
  chmod -x "$hook_dir/post-commit"
  run env RIG_COMMIT_POLICY=guarded bash -c 'cd "$1" && .git/hooks/post-merge 0' _ "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  [[ "$output" == *'post-commit hook is unavailable'* ]] || return 1
  [ ! -e "$merge_marker" ]
  if grep -q 'Auto-logged' "$TEST_PROJECT/.rig/memory/PROGRESS.md"; then return 1; fi

  cat > "$hook_dir/post-commit" <<'PYHOOK'
#!/usr/bin/env python3
import os
with open(os.environ["RIG_TEST_PY_MARKER"], "w") as marker:
    marker.write("executed")
PYHOOK
  chmod +x "$hook_dir/post-commit"
  printf '%s\n%s\n' "$first" "$second" > "$merge_marker"
  run env RIG_COMMIT_POLICY=guarded RIG_TEST_PY_MARKER="$BATS_TEST_TMPDIR/python-post-commit" \
    bash -c 'cd "$1" && .git/hooks/post-merge 0' _ "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/python-post-commit")" = executed ]
  [ ! -e "$merge_marker" ]
}

@test "generated guarded merge logs final SHA and reports a blocked late-footer amend" {
  local hook_dir pre final
  git -C "$TEST_PROJECT" switch -qc fix/footer-source
  printf 'topic\n' > "$TEST_PROJECT/topic.txt"
  git -C "$TEST_PROJECT" add topic.txt
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit -qm 'fix: topic [#593]'
  git -C "$TEST_PROJECT" switch -q fix/runtime
  printf 'base\n' > "$TEST_PROJECT/base.txt"
  git -C "$TEST_PROJECT" add base.txt
  git -C "$TEST_PROJECT" -c core.hooksPath=/dev/null commit -qm 'chore: base [#593]'
  hook_dir="$TEST_PROJECT/.git/hooks"
  mv "$hook_dir/commit-msg" "$hook_dir/commit-msg-real"
  cat > "$hook_dir/commit-msg" <<'WRAPPER'
#!/bin/sh
"$(dirname "$0")/commit-msg-real" "$1" || exit $?
printf '\nGenerated with Codex.\n' >> "$1"
WRAPPER
  chmod +x "$hook_dir/commit-msg"
  mv "$hook_dir/post-merge" "$hook_dir/post-merge-real"
  cat > "$hook_dir/post-merge" <<'WRAPPER'
#!/bin/sh
git rev-parse HEAD > "$RIG_TEST_MERGE_PRE_AMEND"
"$(dirname "$0")/post-merge-real" "$@"
WRAPPER
  chmod +x "$hook_dir/post-merge"
  approval
  run env RIG_COMMIT_POLICY=guarded RIG_POST_COMMIT_AUTO_AMEND=1 RIG_TEST_MERGE_PRE_AMEND="$BATS_TEST_TMPDIR/merge-pre" \
    git -C "$TEST_PROJECT" merge --no-ff -m 'chore: merge topic [#593]' fix/footer-source
  [ "$status" -eq 0 ]
  pre="$(cat "$BATS_TEST_TMPDIR/merge-pre")"
  final="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  if [ "$pre" = "$final" ]; then
    [[ "$output" == *'could not amend a late AI footer'* ]] || return 1
  fi
  grep -Fq "$final" "$TEST_PROJECT/.rig/memory/PROGRESS.md"
  [ "$(grep -Fc "$final" "$TEST_PROJECT/.rig/memory/PROGRESS.md")" -eq 1 ]
  grep -Fq "merge_sha=$final" "$TEST_PROJECT/.rig/memory/.post-merge-pending"
}

@test "post-commit logs final SHA once after opted-in late-footer amend" {
  hook_dir="$TEST_PROJECT/.git/hooks"
  mv "$hook_dir/commit-msg" "$hook_dir/commit-msg-real"
  cat > "$hook_dir/commit-msg" <<'WRAPPER'
#!/bin/sh
"$(dirname "$0")/commit-msg-real" "$1" || exit $?
printf '\nGenerated with Codex.\n' >> "$1"
WRAPPER
  chmod +x "$hook_dir/commit-msg"
  mv "$hook_dir/post-commit" "$hook_dir/post-commit-real"
  cat > "$hook_dir/post-commit" <<'WRAPPER'
#!/bin/sh
git rev-parse HEAD > "$RIG_TEST_PRE_AMEND"
"$(dirname "$0")/post-commit-real"
WRAPPER
  chmod +x "$hook_dir/post-commit"
  approval
  run env RIG_COMMIT_POLICY=guarded RIG_POST_COMMIT_AUTO_AMEND=1 RIG_TEST_PRE_AMEND="$BATS_TEST_TMPDIR/pre-amend" git -C "$TEST_PROJECT" commit --allow-empty -m 'fix: footer [#593]'
  [ "$status" -eq 0 ]
  pre="$(cat "$BATS_TEST_TMPDIR/pre-amend")"
  final="$(git -C "$TEST_PROJECT" rev-parse HEAD)"
  [ "$pre" != "$final" ]
  grep -Fq "$final" "$TEST_PROJECT/.rig/memory/PROGRESS.md"
  if grep -Fq "$pre" "$TEST_PROJECT/.rig/memory/PROGRESS.md"; then return 1; fi
  [ "$(grep -c 'Auto-logged' "$TEST_PROJECT/.rig/memory/PROGRESS.md")" -eq 1 ]
  run env RIG_COMMIT_POLICY=guarded bash -c 'cd "$1" && .git/hooks/post-commit-real' _ "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'Auto-logged' "$TEST_PROJECT/.rig/memory/PROGRESS.md")" -eq 1 ]
  payload='{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":{"stdout":"[fix/runtime abc1234] fix: footer"}}'
  run bash -c 'cd "$1" && printf "%s" "$2" | bash "$3/templates/project/.claude/hooks/post-tool.sh"' _ "$TEST_PROJECT" "$payload" "$REPO_ROOT"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'Auto-logged' "$TEST_PROJECT/.rig/memory/PROGRESS.md")" -eq 1 ]
}

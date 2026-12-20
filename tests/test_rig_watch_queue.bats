#!/usr/bin/env bats

setup() {
  export CASE_DIR="$BATS_TEST_TMPDIR/project"
  export GH_FIXTURE="$BATS_TEST_TMPDIR/fixture.json"
  export GH_CALLS="$BATS_TEST_TMPDIR/gh-calls"
  mkdir -p "$CASE_DIR/bin" "$BATS_TEST_TMPDIR/fake-bin"
  cp "$BATS_TEST_DIRNAME/../templates/project/bin/rig-watch-board.py" "$CASE_DIR/bin/rig-watch-board.py"
  cat > "$CASE_DIR/bin/rig" <<'SH'
#!/usr/bin/env bash
printf 'metadata %s\n' "$*" >> "$GH_CALLS"
if [ "${RIG_METADATA_FAIL:-0}" = 1 ]; then
  printf 'metadata findings\n'
  exit 3
fi
SH
  chmod +x "$CASE_DIR/bin/rig"
  printf 'issue-tracking: github\n' > "$CASE_DIR/CLAUDE.md"
  cat > "$BATS_TEST_TMPDIR/fake-bin/gh" <<'PY'
#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
with Path(os.environ['GH_CALLS']).open('a') as out:
    out.write(' '.join(args) + '\n')
data = json.loads(Path(os.environ['GH_FIXTURE']).read_text())
if data.get('unauth'):
    print('authentication required', file=sys.stderr)
    sys.exit(1)
if args[:2] == ['pr', 'list']:
    print(json.dumps([{'number': int(key)} for key in data['prs']]))
elif args[:2] == ['pr', 'view']:
    item = dict(data['prs'][args[2]])
    if data.get('move_head') and args[2] == '1':
        calls = Path(os.environ['GH_CALLS']).read_text().count('pr view 1 ')
        if calls >= 2: item['headRefOid'] = 'f' * 40
    print(json.dumps(item))
elif args[:2] == ['pr', 'checks']:
    print(json.dumps(data['checks'][args[2]]))
elif args[:2] == ['pr', 'diff']:
    print('tests/example.bats')
elif args[:2] == ['pr', 'merge']:
    pass
elif args[:2] == ['pr', 'comment']:
    data['prs'][args[2]]['comments'].append({'body':args[args.index('--body')+1],
                                              'author':{'login':'watcher'},
                                              'createdAt':'2026-12-09T01:00:00Z'})
    Path(os.environ['GH_FIXTURE']).write_text(json.dumps(data))
elif args[:2] == ['run', 'view']:
    print(data.get('log', ''))
else:
    print('unexpected gh call: ' + ' '.join(args), file=sys.stderr)
    sys.exit(2)
PY
  chmod +x "$BATS_TEST_TMPDIR/fake-bin/gh"
  export PATH="$BATS_TEST_TMPDIR/fake-bin:$PATH"
  python3 - "$GH_FIXTURE" <<'PY'
import json, sys
def pr(number):
    head = str(number) * 40
    return {'number':number, 'title':f'fix: #{number}', 'author':{'login':'author'},
            'body':f'Reviewed commit: {head}', 'comments':[
                {'body':f'Reviewed commit: {head}\nReview verdict: CLEAN', 'author':{'login':'reviewer'},
                 'createdAt':'2026-12-09T00:00:00Z'}],
            'reviews':[], 'labels':[{'name':'status: reviewed'}], 'isDraft':False,
            'headRefOid':head, 'baseRefOid':'a'*40, 'mergeable':'MERGEABLE',
            'mergeStateStatus':'CLEAN'}
data={'prs':{'1':pr(1),'2':pr(2)},
      'checks':{'1':[{'name':'tests','bucket':'pass','link':''}],
                '2':[{'name':'tests','bucket':'pass','link':''}]}}
open(sys.argv[1], 'w').write(json.dumps(data))
PY
}

change_fixture() {
  python3 - "$GH_FIXTURE" "$1" <<'PY'
import json, sys
p, mode = sys.argv[1:]
d = json.load(open(p))
if mode == 'no-independent': d['prs']['1']['comments'] = []
elif mode == 'no-clean-verdict':
    d['prs']['1']['comments'][0]['body'] = 'Reviewed commit: ' + '1'*40
elif mode == 'ambiguous-clean':
    d['prs']['1']['comments'][0]['body'] = ('Reviewed commit: ' + 'a'*40 +
        '\nReview verdict: CLEAN\nReviewed commit: ' + '1'*40)
elif mode == 'lightweight-only':
    d['checks']['1'] = [{'name':'GitGuardian','bucket':'pass','link':''}]
elif mode == 'suite-skipped': d['checks']['1'][0]['bucket'] = 'skipping'
elif mode == 'stale': d['prs']['1']['comments'][0]['body'] = 'Reviewed commit: ' + 'f'*40
elif mode == 'draft': d['prs']['1']['isDraft'] = True
elif mode == 'hold':
    d['prs']['1']['isDraft'] = False
    d['prs']['1']['labels'].append({'name':'hold'})
elif mode == 'red':
    d['checks']['1'] = [{'name':'bats shard 1','bucket':'fail',
                         'link':'https://github.com/org/repo/actions/runs/999/job/1'}]
    d['log'] = 'not ok 17 review is current\n# AssertionError: stale head failed\n'
elif mode == 'conflict': d['prs']['1']['mergeable'] = 'CONFLICTING'
elif mode == 'unauth': d['unauth'] = True
elif mode == 'empty': d['prs'] = {}
elif mode == 'needs-review': d['prs']['1']['labels'] = [{'name':'status: needs review'}]
elif mode == 'no-status-labels': d['prs']['1']['labels'] = []
elif mode == 'move-head': d['move_head'] = True
json.dump(d, open(p,'w'))
PY
}

@test "board: green reviewed PRs merge one per tick in declared order" {
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 2,1 --required-check tests --min-checks 1 --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'#2: merged head'* ]] || return 1
  [ "$(grep -c '^pr merge ' "$GH_CALLS")" -eq 1 ]
  grep -Fq 'pr merge 2 --merge --match-head-commit' "$GH_CALLS"
}

@test "board: once classifies but never merges, even with merge flags" {
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 2,1 --once' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'#1 green-reviewed'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: missing independent reviewer evidence refuses automatic merge" {
  change_fixture no-independent
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1 --json' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"independent": false'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: a review record without a clean verdict refuses automatic merge" {
  change_fixture no-clean-verdict
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1 --json' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"independent": false'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: an old clean verdict cannot bless a newer record in one source" {
  change_fixture ambiguous-clean
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1 --json' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"independent": false'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: lightweight-only checks cannot satisfy required suite" {
  change_fixture lightweight-only
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'required checks absent: tests'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: a skipped required suite does not satisfy CI completeness" {
  change_fixture suite-skipped
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'required checks absent: tests'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: merge mode requires a declared CI signature" {
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 2 ]
  [[ "$output" == *'requires --required-check GLOB and --min-checks N'* ]] || return 1
  [ ! -e "$GH_CALLS" ]
}

@test "board: stale reviewed label refuses merge at moved head" {
  change_fixture stale
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --once' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'#1 label-stale'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
  if grep -q '^pr comment ' "$GH_CALLS"; then return 1; fi
}

@test "board: active watcher comments on stale label once per PR head" {
  change_fixture stale
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^pr comment 1 ' "$GH_CALLS")" -eq 1 ]
  grep -Fq 'rig-watch-ci: stale-reviewed-head=' "$GH_CALLS"
}

@test "board: a pre-upgrade stale comment marker prevents a duplicate comment" {
  change_fixture stale
  python3 - "$GH_FIXTURE" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
head = '1' * 40
data['prs']['1']['comments'].append({
    'body': f'<!-- rig-watch: stale-reviewed-head={head} -->\npre-upgrade marker',
    'author': {'login': 'watcher'},
    'createdAt': '2026-12-09T01:00:00Z'})
json.dump(data, open(path, 'w'))
PY
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'#1 label-stale'* ]] || return 1
  if grep -q '^pr comment ' "$GH_CALLS"; then return 1; fi
}

@test "board: pr-labels off does not require status labels" {
  change_fixture no-status-labels
  printf 'issue-tracking: github\npr-labels: off\n' > "$CASE_DIR/CLAUDE.md"
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'#1 green-reviewed'* ]] || return 1
  [[ "$output" == *'#1: merged head'* ]] || return 1
  grep -Fq 'pr merge 1 --merge --match-head-commit' "$GH_CALLS"
}

@test "board: pr-labels off never sends stale-label comments" {
  change_fixture stale
  printf 'issue-tracking: github\npr-labels: off\n' > "$CASE_DIR/CLAUDE.md"
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'auto-merge blocked'* ]] || return 1
  [[ "$output" != *'label-stale'* ]] || return 1
  if grep -q '^pr comment ' "$GH_CALLS"; then return 1; fi
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: an ordinary long watch remains read-only" {
  change_fixture stale
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'#1 label-stale'* ]] || return 1
  if grep -q '^pr comment ' "$GH_CALLS"; then return 1; fi
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: needs-review label refuses a green PR" {
  change_fixture needs-review
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --once' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'#1 needs-review'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: a head move at the merge boundary refuses merge" {
  change_fixture move-head
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'merge refused; head, checks, review, or reviewer evidence changed'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: draft and hold states cannot merge" {
  change_fixture draft
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --once' _ "$CASE_DIR"
  [[ "$output" == *'#1 draft'* ]] || return 1
  change_fixture hold
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --once' _ "$CASE_DIR"
  [[ "$output" == *'#1 held'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: failed check work order names test and cause without full log" {
  change_fixture red
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --once --json' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'17 review is current'* ]] || return 1
  [[ "$output" == *'AssertionError: stale head failed'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: conflict lists actual paths when merge-tree can inspect commits" {
  change_fixture conflict
  cat > "$BATS_TEST_TMPDIR/fake-bin/git" <<'SH'
#!/usr/bin/env bash
case "$1" in
  cat-file) exit 0 ;;
  merge-tree) printf 'CONFLICT (content): Merge conflict in tests/shared.bats\n'; exit 1 ;;
esac
exit 2
SH
  chmod +x "$BATS_TEST_TMPDIR/fake-bin/git"
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --once --json' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"state": "conflicted"'* ]] || return 1
  [[ "$output" == *'tests/shared.bats'* ]] || return 1
}

@test "board: unauthenticated gh fails clearly" {
  change_fixture unauth
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --once' _ "$CASE_DIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *'authentication required'* ]] || return 1
}

@test "board: non-GitHub tracker stops before calling gh" {
  printf 'issue-tracking: none\n' > "$CASE_DIR/CLAUDE.md"
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --once' _ "$CASE_DIR"
  [ "$status" -eq 64 ]
  [[ "$output" == *'requires issue-tracking: github'* ]] || return 1
  [ ! -e "$GH_CALLS" ]
}

@test "board: dry run checks metadata but makes no merge call" {
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1 --dry-run' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *'#1: dry-run; would merge head'* ]] || return 1
  grep -q '^metadata ' "$GH_CALLS"
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: metadata findings fail closed before merge" {
  export RIG_METADATA_FAIL=1
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --merge --order 1 --required-check tests --min-checks 1 --max-ticks 1' _ "$CASE_DIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *'merge metadata gate refused'* ]] || return 1
  if grep -q '^pr merge ' "$GH_CALLS"; then return 1; fi
}

@test "board: empty board completes without waiting" {
  change_fixture empty
  run bash -c 'cd "$1" && python3 bin/rig-watch-board.py --board --max-ticks 2' _ "$CASE_DIR"
  [ "$status" -eq 0 ]
  if grep -q '^pr view ' "$GH_CALLS"; then return 1; fi
}

@test "board: command, help, README, and docs index expose the same mode" {
  run python3 - "$BATS_TEST_DIRNAME/.." <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
command = (root / 'templates/project/.claude/commands/rig-watch-ci.md').read_text()
help_text = (root / 'templates/project/.claude/commands/rig-help.md').read_text()
readme = (root / 'README.md').read_text()
index = (root / 'docs/INDEX.md').read_text()
assert '/rig-watch-ci --board' in command
assert '--merge --order' in command
assert 'rig-watch-board.py' in command
assert '--board' in help_text and 'independently reviewed' in readme
assert 'rig-watch-board.md' in index
PY
  [ "$status" -eq 0 ]
}

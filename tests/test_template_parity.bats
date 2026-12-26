#!/usr/bin/env bats

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

setup() {
  TEST_ROOT="$(mktemp -d)"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

@test "the repo root bin/ is never tracked (dogfood tooling stays untracked)" {
  # Root `bin/` is the dogfood copy; the shipped source is
  # templates/project/bin/. A tracked root file creates two silent copies.
  run git -C "$REPO_ROOT" ls-files bin
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "template source never ships a generated .rigpath pointer" {
  run find "$REPO_ROOT/templates" -name .rigpath -print
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "template source has no untracked or ignored build artifacts" {
  run git -C "$REPO_ROOT" ls-files --others --exclude-standard templates
  [ "$status" -eq 0 ]
  [ -z "$output" ] || { echo "untracked files under templates: $output"; false; }
  run git -C "$REPO_ROOT" ls-files --others --ignored --exclude-standard templates
  [ "$status" -eq 0 ]
  [ -z "$output" ] || { echo "ignored files under templates: $output"; false; }
}

@test "project GitHub templates have canonical source parity" {
  for rel in \
    .github/PULL_REQUEST_TEMPLATE.md \
    .github/ISSUE_TEMPLATE/bug.md \
    .github/ISSUE_TEMPLATE/chore.md \
    .github/ISSUE_TEMPLATE/feature.md; do
    [ -f "$REPO_ROOT/$rel" ]
    [ -f "$REPO_ROOT/templates/project/$rel" ]
    cmp -s "$REPO_ROOT/$rel" "$REPO_ROOT/templates/project/$rel"
  done
}

@test "README component counts match canonical template inventory" {
  [ "$(find "$REPO_ROOT/templates/global/skills" -maxdepth 1 -type f -name '*.md' | wc -l | tr -d ' ')" -eq 6 ]
  [ "$(find "$REPO_ROOT/templates/global/rig-rules" -maxdepth 1 -type f -name '*.md' | wc -l | tr -d ' ')" -eq 4 ]
  [ "$(find "$REPO_ROOT/templates/project/.rig/processes" -maxdepth 1 -type f -name '*.md' | wc -l | tr -d ' ')" -eq 10 ]
  [ "$(find "$REPO_ROOT/templates/project/.rig/rules" -maxdepth 1 -type f | wc -l | tr -d ' ')" -eq 8 ]
  grep -Fq '| On-demand global rules (4) |' "$REPO_ROOT/README.md"
  grep -Fq '| Processes (10) |' "$REPO_ROOT/README.md"
  grep -Fq '| Rules (8) |' "$REPO_ROOT/README.md"
}

@test "full project install covers every project template file or documents an explicit exception" {
  local target missing_report fake_bin
  target="$TEST_ROOT/project"
  missing_report="$TEST_ROOT/missing.txt"
  fake_bin="$TEST_ROOT/bin"
  mkdir -p "$target" "$fake_bin"
  git -C "$target" init -q
  printf '%s\n' '{"scripts":{}}' > "$target/package.json"
  # CI has no OpenCode binary. The installer requires the pinned version for an
  # OpenCode project target, so supply the exact reported version.
  cat > "$fake_bin/opencode" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'opencode v2.4.2\n'; fi
SH
  chmod +x "$fake_bin/opencode"

  run env PATH="$fake_bin:$PATH" bash "$REPO_ROOT/install.sh" --project-only --target "$target" \
    --project-name Test --tracking repo --strategy merge \
    --project-agent all --feature-docs --subagents --contribute
  [ "$status" -eq 0 ]

  python3 - "$REPO_ROOT/templates/project" "$target" > "$missing_report" <<'PYEOF'
import os
import sys

template_root, target = sys.argv[1:]
# REVIEW.md is an explicit opt-in seed (install.sh --review-policy); a
# default install deliberately leaves the root file absent.
explicit_exceptions = {"REVIEW.md"}

missing = []
for root, dirs, files in os.walk(template_root):
    # #791: the installer never ships Python bytecode, so a cache directory or
    # .pyc under templates/ can never be "missing" from the install target. A
    # test or shipped command that imports a module from templates/ must run
    # with `python3 -B`; this skip only keeps the walk honest if a cache
    # appears.
    dirs[:] = [name for name in dirs if name != "__pycache__"]
    for name in files:
        if name.endswith(".pyc"):
            continue
        rel = os.path.relpath(os.path.join(root, name), template_root)
        if rel in explicit_exceptions:
            continue
        if not os.path.exists(os.path.join(target, rel)):
            missing.append(rel)

for rel in sorted(missing):
    print(rel)
raise SystemExit(1 if missing else 0)
PYEOF

  [ ! -s "$missing_report" ] || { echo "template files not installed:"; cat "$missing_report"; false; }
}

@test "project template ships canonical docs index" {
  [ -f "$REPO_ROOT/templates/project/docs/INDEX.md" ]
  grep -Fq '[`features/README.md`](features/README.md)' "$REPO_ROOT/templates/project/docs/INDEX.md"
}

@test "tracked source docs index links only to tracked files" {
  python3 - "$REPO_ROOT" <<'PYEOF'
import pathlib
import re
import subprocess
import sys

root = pathlib.Path(sys.argv[1])
tracked = set(subprocess.check_output(
    ["git", "-C", str(root), "ls-files", "--", "docs/"], text=True
).splitlines())
index = (root / "docs/INDEX.md").read_text()
for target in re.findall(r"\]\(([^)#]+)(?:#[^)]*)?\)", index):
    if "://" in target:
        continue
    source_path = (pathlib.Path("docs") / target).as_posix()
    if source_path not in tracked:
        raise SystemExit(f"untracked docs index link: {target}")
PYEOF
}

@test "README links canonical docs index instead of duplicating doc list" {
  grep -Fq '[docs/INDEX.md](docs/INDEX.md)' "$REPO_ROOT/README.md"
  run grep -F '[How it works](docs/how-it-works.md)' "$REPO_ROOT/README.md"
  [ "$status" -ne 0 ]
}

@test "every tracked doc under docs/ is listed in the docs index" {
  # The original defect was a tracked, unindexed doc that no test could see:
  # the existing check only proves index -> tracked, not tracked -> index.
  # Nested docs are included: a category subdirectory is still a tracked doc
  # with no other discovery path.
  python3 - "$REPO_ROOT" <<'PYEOF'
import pathlib
import subprocess
import sys

repo = pathlib.Path(sys.argv[1])
tracked = subprocess.run(
    ["git", "-C", str(repo), "ls-files", "docs"], capture_output=True, text=True, check=True
).stdout.split()
index = (repo / "docs/INDEX.md").read_text()
missing = [
    path for path in tracked
    if path != "docs/INDEX.md"
    and f"({path.split('/', 1)[1]})" not in index
]
if missing:
    raise SystemExit("tracked docs missing from docs/INDEX.md: " + ", ".join(missing))
PYEOF
}

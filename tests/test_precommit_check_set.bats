#!/usr/bin/env bats
# tests/test_precommit_check_set.bats — guards the local pre-commit check map (#1128).
#
# The shipped verification rule maps guarded file classes to the focused check
# that must run immediately before committing. Every repository path named in
# that section has to resolve, so renaming or deleting a guard test fails here
# instead of silently leaving lanes with a dead command.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
RULES="$REPO_ROOT/templates/project/.rig/rules/verification.md"
WORKFLOW="$REPO_ROOT/templates/project/.rig/processes/LANES_WORKFLOW.md"

check_mapping() {
  python3 - "$1" "$2" <<'PYEOF'
import glob
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1]).resolve()
mapping = pathlib.Path(sys.argv[2]).read_text()
heading = "## Local pre-commit check set"
if heading not in mapping:
    raise SystemExit(f"missing section: {heading}")
section = mapping.split(heading, 1)[1].split("\n## ", 1)[0]

token = re.compile(r"(?:\./)((?:tests|templates|docs|installer|\.github)/[A-Za-z0-9_./*-]+)")
refs = sorted(set(token.findall(section)))
if not refs:
    raise SystemExit("pre-commit check set names no repository paths")

missing = []
for rel in refs:
    rel = rel.rstrip(".")
    if any(ch in rel for ch in "*?["):
        if not glob.glob(str(root / rel)):
            missing.append(rel)
    elif not (root / rel).exists():
        missing.append(rel)
if missing:
    raise SystemExit(
        "pre-commit check set references missing paths:\n" + "\n".join(missing)
    )
print(f"verified {len(refs)} repository paths")
PYEOF
}

@test "pre-commit check set names only existing repository paths" {
  run check_mapping "$REPO_ROOT" "$RULES"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -Fq "verified "
}

@test "pre-commit check set guard fails when a referenced path does not exist" {
  local seeded="$BATS_TEST_TMPDIR/verification.md"
  sed 's#tests/test_bats_assertion_safety.bats#tests/test_missing_guard.bats#' \
    "$RULES" > "$seeded"
  run check_mapping "$REPO_ROOT" "$seeded"
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | grep -Fq "tests/test_missing_guard.bats"
}

check_portability() {
  python3 - "$1" <<'PYEOF'
import pathlib
import re
import sys

mapping = pathlib.Path(sys.argv[1]).read_text()
heading = "## Local pre-commit check set"
if heading not in mapping:
    raise SystemExit(f"missing section: {heading}")
section = mapping.split(heading, 1)[1].split("\n## ", 1)[0]

rows = [line for line in section.splitlines() if line.startswith("|")]
commands = []
for row in rows:
    for cell in row.split("|"):
        for span in re.findall(r"`([^`]+)`", cell):
            if "./" in span and re.search(r"\b(?:bats|python3|bash -n)\s+\./|SHARD_COUNT=", span):
                commands.append(span)
if not commands:
    raise SystemExit("pre-commit check set defines no repository-path commands")

problems = []
for command in commands:
    if "[ -f " not in command and "[ -d " not in command:
        problems.append(command)
    if re.match(r"\s*(?:bats|python3)\s+\./", command):
        problems.append(command)
if problems:
    raise SystemExit("unguarded pre-commit commands:\n" + "\n".join(problems))

lowered = section.lower()
if "exists" not in lowered or "skip" not in lowered:
    raise SystemExit("pre-commit check set lacks existence-aware guidance for downstream projects")
print(f"guarded {len(commands)} commands")
PYEOF
}

@test "pre-commit check set guards every repository-path command by existence" {
  run check_portability "$RULES"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -Fq "guarded "
}

@test "pre-commit check set portability guard rejects an unguarded missing-file command" {
  local seeded="$BATS_TEST_TMPDIR/verification-unguarded.md"
  python3 - "$RULES" "$seeded" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text()
old = "`if [ -f ./tests/test_bats_assertion_safety.bats ]; then bats ./tests/test_bats_assertion_safety.bats; fi`"
new = "`bats ./tests/test_bats_assertion_safety.bats`"
if old not in text:
    raise SystemExit("guarded bats row not found")
pathlib.Path(sys.argv[2]).write_text(text.replace(old, new, 1))
PY
  run check_portability "$seeded"
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | grep -Fq "tests/test_bats_assertion_safety.bats"
}

@test "guarded pre-commit commands are no-ops in a downstream project without the Rig guards" {
  local downstream="$BATS_TEST_TMPDIR/downstream"
  mkdir -p "$downstream/tests" "$downstream/bin"
  : > "$downstream/tests/foo.bats"
  cat > "$downstream/bin/bats" <<'SH'
#!/usr/bin/env bash
printf 'called\n' >> "$BATS_CALLED_MARKER"
exit 99
SH
  chmod +x "$downstream/bin/bats"
  run env BATS_CALLED_MARKER="$BATS_TEST_TMPDIR/bats-called" PATH="$downstream/bin:$PATH" \
    python3 - "$RULES" "$downstream" <<'PY'
import pathlib
import re
import subprocess
import sys

mapping = pathlib.Path(sys.argv[1]).read_text()
downstream = pathlib.Path(sys.argv[2])
section = mapping.split("## Local pre-commit check set", 1)[1].split("\n## ", 1)[0]
commands = []
for line in section.splitlines():
    if not line.startswith("|"):
        continue
    for cell in line.split("|"):
        for span in re.findall(r"`([^`]+)`", cell):
            if "./" in span and re.search(r"\b(?:bats|python3|bash -n)\s+\./|SHARD_COUNT=", span):
                commands.append(span)
if not commands:
    raise SystemExit("no guarded commands found")
for command in commands:
    result = subprocess.run(["bash", "-c", command], cwd=downstream,
                            capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit(f"command failed without Rig guards: {command}: {result.stderr}")
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$BATS_TEST_TMPDIR/bats-called" ] || { echo "a guarded bats command ran"; return 1; }
}

@test "lane dispatch prompt points at the local pre-commit check set" {
  grep -Fq "Immediately before committing" "$WORKFLOW"
  grep -Fq 'pre-commit check set in `$RIG_DIR/rules/verification.md`' "$WORKFLOW"
}

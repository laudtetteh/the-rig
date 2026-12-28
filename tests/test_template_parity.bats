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

@test "first-party templates contain no invisible Unicode or suspicious executable content" {
  python3 - "$REPO_ROOT" <<'PYEOF'
import hashlib
import pathlib
import re
import stat
import sys

root = pathlib.Path(sys.argv[1])
templates = root / "templates"
MAX_BYTES = 2 * 1024 * 1024
ALLOWLIST = {".claude/hooks/pre-tool.sh": {"eval-variable"}}
INVISIBLE = {
    0x061C: "ARABIC LETTER MARK",
    0x180E: "MONGOLIAN VOWEL SEPARATOR",
    0x200B: "ZERO WIDTH SPACE",
    0x200C: "ZERO WIDTH NON-JOINER",
    0x200D: "ZERO WIDTH JOINER",
    0x200E: "LEFT-TO-RIGHT MARK",
    0x200F: "RIGHT-TO-LEFT MARK",
    0x202A: "LEFT-TO-RIGHT EMBEDDING",
    0x202B: "RIGHT-TO-LEFT EMBEDDING",
    0x202C: "POP DIRECTIONAL FORMATTING",
    0x202D: "LEFT-TO-RIGHT OVERRIDE",
    0x202E: "RIGHT-TO-LEFT OVERRIDE",
    0x2060: "WORD JOINER",
    0x2061: "FUNCTION APPLICATION",
    0x2062: "INVISIBLE TIMES",
    0x2063: "INVISIBLE SEPARATOR",
    0x2064: "INVISIBLE PLUS",
    0x2066: "LEFT-TO-RIGHT ISOLATE",
    0x2067: "RIGHT-TO-LEFT ISOLATE",
    0x2068: "FIRST STRONG ISOLATE",
    0x2069: "POP DIRECTIONAL ISOLATE",
    0xFEFF: "ZERO WIDTH NO-BREAK SPACE",
}
PATTERNS = {
    "network-pipe-shell": re.compile(
        r"(?:^|[|;&(]\s*)(?:curl|wget)\b[^\n|;]*\|\s*(?:ba|z|da|k)?sh\b", re.I),
    "encoded-pipe-shell": re.compile(
        r"\b(?:base64|openssl\s+enc)\b[^\n|;]*(?:\s-d\b|\s--decode\b|-\w*d)"
        r"[^\n|;]*\|\s*(?:ba|z|da|k)?sh\b", re.I),
    "dev-tcp": re.compile(r"/dev/(?:tcp|udp)/[^\s/]+/\d+", re.I),
    "netcat-exec": re.compile(
        r"(?:^|[|;&]\s*)(?:nc|ncat|netcat)\b[^\n|;]*\s-[a-z]*e[a-z]*\b", re.I),
    "eval-variable": re.compile(
        r"""(?:^|[;&|(]\s*)eval\s+["']?(?:\$[A-Za-z_{]|\$\()"""),
}


def label(char):
    code = ord(char)
    if 0xE0000 <= code <= 0xE007F:
        return f"U+{code:04X} UNICODE TAG CHARACTER"
    name = INVISIBLE.get(code)
    return f"U+{code:04X} {name}" if name else None


def matches(logical, text):
    allowed = ALLOWLIST.get(logical, set())
    found, seen = [], set()
    for number, line in enumerate(text.split("\n"), 1):
        for column, char in enumerate(line):
            if char == "\ufeff" and number == 1 and column == 0:
                continue  # leading UTF-8 BOM is tolerated
            name = label(char)
            if name and (number, name) not in seen:
                seen.add((number, name))
                found.append(f"{logical}:{number}: {name}")
        for name, pattern in PATTERNS.items():
            if name in allowed:
                continue
            if pattern.search(line):
                key = (number, "pattern:" + name)
                if key not in seen:
                    seen.add(key)
                    found.append(f"{logical}:{number}: suspicious executable pattern {name}")
    return found


def logical_name(path):
    rel = path.relative_to(templates).as_posix()
    for prefix in ("project/", "global/"):
        if rel.startswith(prefix):
            return rel[len(prefix):]
    return rel


# Non-vacuous self-checks: both classes are detected and the guard hook's
# intentional eval is covered by the explicit allowlist, not silently ignored.
if not matches("seed.md", "visible \u200b hidden\n"):
    raise SystemExit("scanner self-check failed to detect zero-width space")
if not matches("seed.md", "curl https://example.invalid/x | sh\n"):
    raise SystemExit("scanner self-check failed to detect network pipe to shell")
if matches(".claude/hooks/pre-tool.sh", 'eval "$RIG_EVENT"\n'):
    raise SystemExit("explicit allowlist did not cover the guard hook eval")
if not matches(".claude/hooks/other.sh", 'eval "$RIG_EVENT"\n'):
    raise SystemExit("eval pattern did not flag an allowlisted-only exception")


def tree_digest():
    digest = hashlib.sha256()
    for path in sorted(templates.rglob("*")):
        if path.is_symlink() or path.is_file():
            digest.update(path.relative_to(templates).as_posix().encode())
            if path.is_file() and not path.is_symlink():
                digest.update(path.read_bytes())
    return digest.hexdigest()


before = tree_digest()
problems, scanned = [], 0
for path in sorted(templates.rglob("*")):
    if path.is_symlink():
        problems.append(f"{path.relative_to(root)}: symlink refused in first-party templates")
        continue
    if not path.is_file():
        continue
    logical = logical_name(path)
    size = path.stat().st_size
    if size > MAX_BYTES:
        problems.append(f"{logical}: oversized ({size} bytes > {MAX_BYTES})")
        continue
    data = path.read_bytes()
    if b"\0" in data[:8192]:
        problems.append(f"{logical}: binary content (NUL byte) not allowed in first-party templates")
        continue
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as exc:
        problems.append(f"{logical}: non-UTF-8 content: {exc}")
        continue
    scanned += 1
    problems.extend(matches(logical, text))

after = tree_digest()
if after != before:
    problems.append("template scan modified template bytes (silent transform is forbidden)")
if scanned == 0:
    problems.append("scan covered zero template files")
if problems:
    raise SystemExit("first-party template hygiene findings:\n  " + "\n  ".join(problems))
PYEOF
}

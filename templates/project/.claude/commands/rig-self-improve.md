# Command: /rig-self-improve

Use this command when you believe a change to The Rig's governance files would
improve the system. Governance files — `$RIG_DIR/processes/`, `$RIG_DIR/rules/`, `.husky/`,
`CLAUDE.md`, and `.claude/hooks/` — require human application under this
workflow. Claude Code and Codex also protect them with `pre-tool.sh` when their
adapters are installed. OpenCode has no equivalent lifecycle hook, but an
OpenCode project install ships a project-scoped pre-write guard
(`.opencode/plugins/rig-guard.ts`) that denies `write` and `edit` mutations of a
protected path and denies `shell` commands whose raw text references one. No
hook is not no protection.

This command is the approved path for proposing changes to them.

Project conventions are different. Current, explicitly approved operating rules
and preferences belong in `$RIG_DIR/memory/PROJECT_CONVENTIONS.md`, which is
agent-writable. They still require explicit user approval before the agent adds,
removes, or materially changes one. This command does not create a bypass for
governance files and does not apply governance proposals.

---

## What this does

Instead of modifying a governance file directly, the agent:

1. Writes the proposed change to `/tmp/rig-proposal-[name].md`
2. Shows you the complete before/after diff in the proposal document
3. Records the exact target path, the approved source block, the approved
   replacement, and the target's source SHA-256
4. Explains why the change is warranted (symptom, pattern, or lesson)
5. Waits for your explicit approval before anything is touched
6. On approval: generates a temporary single-use human-run shell script that
   applies only that recorded target and replacement — **only the human runs
   the script; the agent never executes it**

**Why the agent can't apply it directly:** this workflow reserves governance
changes for human application, including after an approved proposal. Claude Code
and Codex additionally block direct writes through `pre-tool.sh` when installed.
OpenCode has no lifecycle hook, but its project pre-write guard refuses the same
direct mutations. That is protection without a hook, so the agent must not treat
a guard refusal as a failure to route around. If the guard returns
`RIG_PROTECTED_PATH_DENIED`, that refusal is the delivery format: report it and
keep the proposal as the hand-off. The human applies governance changes.

**How to apply after approval:**

The agent shows the complete before/after diff first and waits for explicit
approval of that exact change. Approval does not make a protected path
agent-writable; it authorizes preparing a hand-off for the human.

After approval, the agent records the exact target path and approved change,
then uses the reference generator below to produce a temporary single-use shell
script. The generator writes the script to a temporary location (never into the
repository or `$RIG_DIR` as a durable Rig helper) and prints the target path,
backup path, script path, source SHA-256, and replacement SHA-256.

The generated script is constrained to the recorded target and exact
replacement. Before it writes anything it verifies the approved source content
and source SHA-256, and it requires the approved source block to occur exactly
once. A changed target, a missing match, or multiple matches causes a refusal
with no write. The script's first mandatory step creates and verifies a backup
of the target, including an untracked target; it preserves the target's
original bytes and permissions, records the backup path and source SHA-256, and
refuses to continue if the backup cannot be created or verified. The script
writes the replacement atomically in the target's directory, preserving the
target's permissions, and prints the target, backup path, script path, and
digests. It refuses with no write on any backup failure or divergence.

**Only the human runs the generated script; the agent must never execute it.**
The script crosses the protected-file boundary, not the agent. The agent waits
for the human to run it and report the result, then verifies the result: the
target must match the approved replacement and replacement SHA-256, and the
backup must exist with the recorded source SHA-256. After verification the agent
logs the change in `$RIG_DIR/memory/PROGRESS.md` and removes the temporary
proposal and temporary script. If the human reports a refusal, no change was
made; report the refusal reason and keep the target untouched.

The temporary script is not retained as a durable Rig helper unless separately
reviewed and retained. Ordinary runs leave no durable helper behind. There is
no agent-run approved-apply shortcut, and no guard is weakened: Claude Code and
Codex `pre-tool.sh` still blocks direct governance writes when installed, and an
OpenCode project pre-write guard still refuses them. A guard refusal is the
delivery format, not an error to work around.

### Approved apply helper reference

After the human approved the exact change, export the approved values and run
the reference generator block below directly as a `python3 -` heredoc in the
same Bash command. Do not save the generator and invoke `bash "$GENERATOR"`:
the protected-path guard refuses unresolved interpreter script paths, while it
allows this `python3 -` heredoc form.

```text
export APPROVED_APPLY_TARGET='<exact-target-path>'
export APPROVED_APPLY_OLD_BLOCK='<file containing the exact approved source block>'
export APPROVED_APPLY_NEW_BLOCK='<file containing the exact approved replacement>'
export APPROVED_APPLY_SOURCE_SHA256='<target source SHA-256 recorded at approval>'
export APPROVED_APPLY_BACKUP='<recorded durable backup path>'
export APPROVED_APPLY_SCRIPT='<temporary script output path>'

# Then paste the reference generator block below into the same Bash command.
```

Omit `APPROVED_APPLY_SCRIPT` to let the generator choose a temporary path. The
generator refuses a script path outside a temporary directory or inside a Git
worktree, so the helper is never retained as a durable Rig helper.

<!-- rig-self-improve-apply-generate:start -->
```bash
python3 - <<'RIGGEN'
import base64
import hashlib
import os
import pathlib
import re
import sys
import tempfile

b64 = lambda data: base64.b64encode(data).decode("ascii")


def refuse(message, code=64):
    print("refused: " + message, file=sys.stderr)
    raise SystemExit(code)


def required_env(name):
    value = os.environ.get(name, "").strip()
    if not value:
        print("usage: export APPROVED_APPLY_TARGET, APPROVED_APPLY_OLD_BLOCK, "
              "APPROVED_APPLY_NEW_BLOCK, APPROVED_APPLY_SOURCE_SHA256, and "
              "APPROVED_APPLY_BACKUP (and optionally APPROVED_APPLY_SCRIPT), "
              "then run this generator block directly with python3 -",
              file=sys.stderr)
        raise SystemExit(64)
    return value


target = pathlib.Path(os.path.abspath(os.path.expanduser(
    required_env("APPROVED_APPLY_TARGET"))))
backup = pathlib.Path(os.path.abspath(os.path.expanduser(
    required_env("APPROVED_APPLY_BACKUP"))))
expected = required_env("APPROVED_APPLY_SOURCE_SHA256").lower()
script_arg = os.environ.get("APPROVED_APPLY_SCRIPT", "").strip()
if not re.fullmatch(r"[0-9a-f]{64}", expected):
    refuse("expected SHA-256 must be 64 lowercase hexadecimal characters")
if target.is_symlink() or not target.is_file():
    refuse("target is not a regular file: " + str(target))
if os.path.realpath(str(backup)) == os.path.realpath(str(target)):
    refuse("backup path must differ from the target path")
try:
    old_block = pathlib.Path(
        required_env("APPROVED_APPLY_OLD_BLOCK")).read_bytes()
    new_block = pathlib.Path(
        required_env("APPROVED_APPLY_NEW_BLOCK")).read_bytes()
    source = target.read_bytes()
except OSError as error:
    refuse("cannot read approved inputs: " + str(error))
if not old_block:
    refuse("approved source block is empty")
if old_block == new_block:
    refuse("approved change is a no-op")
source_sha = hashlib.sha256(source).hexdigest()
if source_sha != expected:
    refuse("target source SHA-256 does not match the approved source digest")

hits = 0
start = 0
while True:
    index = source.find(old_block, start)
    if index < 0:
        break
    hits += 1
    start = index + len(old_block)
if hits == 0:
    refuse("approved source block is missing from the target")
if hits > 1:
    refuse("approved source block matches multiple times in the target")

replacement = source.replace(old_block, new_block, 1)
replacement_sha = hashlib.sha256(replacement).hexdigest()

if script_arg:
    script = pathlib.Path(os.path.abspath(os.path.expanduser(script_arg)))
    temp_roots = {
        tempfile.gettempdir(), "/tmp", "/var/tmp", "/private/tmp",
        "/private/var/tmp", "/var/folders", "/private/var/folders",
    }

    def inside(path, root):
        try:
            pathlib.Path(os.path.realpath(str(path))).relative_to(
                os.path.realpath(root))
            return True
        except ValueError:
            return False

    def in_git_worktree(path):
        current = pathlib.Path(os.path.realpath(str(path)))
        for candidate in (current, current.parent, *current.parents):
            if os.path.exists(os.path.join(str(candidate), ".git")):
                return True
        return False

    if not any(inside(script, root) for root in temp_roots):
        refuse("script path must be inside a temporary directory; temporary "
               "apply scripts are not durable Rig helpers")
    if in_git_worktree(script):
        refuse("script path must be inside a temporary directory outside a Git "
               "worktree; temporary apply scripts are not durable Rig helpers")
    if os.path.lexists(str(script)):
        refuse("script path already exists: " + str(script))
    if not script.parent.is_dir():
        refuse("script parent directory does not exist: " + str(script.parent))
    try:
        fd = os.open(str(script), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o700)
    except OSError as error:
        refuse("cannot create script: " + str(error))
else:
    try:
        fd, temp_path = tempfile.mkstemp(prefix="rig-approved-apply-", suffix=".sh")
    except OSError as error:
        refuse("cannot create temporary script: " + str(error))
    script = pathlib.Path(temp_path)

script_body = """#!/usr/bin/env bash
set -euo pipefail
python3 - "${0}" <<'PY'
import base64
import hashlib
import os
import pathlib
import stat
import sys
import tempfile

TARGET = os.fsdecode(base64.b64decode("__TARGET_B64__"))
OLD = base64.b64decode("__OLD_B64__")
NEW = base64.b64decode("__NEW_B64__")
EXPECTED_SHA = "__EXPECTED_SHA__"
NEW_SHA_EXPECTED = "__REPLACEMENT_SHA__"
BACKUP = os.fsdecode(base64.b64decode("__BACKUP_B64__"))
SCRIPT = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else ""


def fail(reason, code):
    print("refused: " + reason)
    print("target: " + TARGET)
    print("backup: " + BACKUP)
    print("script: " + SCRIPT)
    print("expected_source_sha256: " + EXPECTED_SHA)
    raise SystemExit(code)


def occurrences(data, needle):
    count = 0
    start = 0
    while True:
        index = data.find(needle, start)
        if index < 0:
            break
        count += 1
        if count > 1:
            break
        start = index + len(needle)
    return count


target = pathlib.Path(TARGET)
backup = pathlib.Path(BACKUP)
if target.is_symlink() or not target.is_file():
    fail("target is not a regular file: " + TARGET, 9)
try:
    source = target.read_bytes()
    source_stat = os.stat(TARGET)
except OSError as error:
    fail("cannot read target: " + str(error), 9)

hits = occurrences(source, OLD)
if hits == 0:
    fail("approved source block is missing from the target", 11)
if hits > 1:
    fail("approved source block matches multiple times in the target", 12)
actual_sha = hashlib.sha256(source).hexdigest()
if actual_sha != EXPECTED_SHA:
    fail("target source SHA-256 mismatch (expected " + EXPECTED_SHA
         + ", found " + actual_sha + ")", 10)
replacement = source.replace(OLD, NEW, 1)
if hashlib.sha256(replacement).hexdigest() != NEW_SHA_EXPECTED:
    fail("replacement digest mismatch", 10)
mode = stat.S_IMODE(source_stat.st_mode)
if os.path.realpath(BACKUP) == os.path.realpath(TARGET):
    fail("backup path must differ from the target path", 20)

# First mandatory step: create and verify the backup before any target write.
backup_tmp = None
try:
    backup.parent.mkdir(parents=True, exist_ok=True)
    if os.path.lexists(BACKUP):
        raise FileExistsError("backup path already exists: " + BACKUP)
    fd, backup_tmp = tempfile.mkstemp(
        prefix="." + backup.name + ".", dir=str(backup.parent))
    with os.fdopen(fd, "wb") as handle:
        handle.write(source)
        handle.flush()
        os.fsync(handle.fileno())
    os.chmod(backup_tmp, mode)
    os.replace(backup_tmp, BACKUP)
    backup_tmp = None
except OSError as error:
    if backup_tmp and os.path.exists(backup_tmp):
        try:
            os.unlink(backup_tmp)
        except OSError:
            pass
    fail("cannot create backup: " + str(error), 20)

try:
    backup_bytes = backup.read_bytes()
    backup_mode = stat.S_IMODE(os.stat(BACKUP).st_mode)
except OSError as error:
    fail("cannot read backup for verification: " + str(error), 21)
if backup_bytes != source or hashlib.sha256(backup_bytes).hexdigest() != EXPECTED_SHA:
    try:
        os.unlink(BACKUP)
    except OSError:
        pass
    fail("backup bytes do not match the source; removed the unverified backup", 21)
if backup_mode != mode:
    try:
        os.unlink(BACKUP)
    except OSError:
        pass
    fail("backup permissions do not match the source; removed the unverified backup", 21)

# Re-verify the target immediately before writing in case it changed during backup.
try:
    latest = target.read_bytes()
except OSError as error:
    fail("cannot re-read target: " + str(error), 10)
if latest != source or hashlib.sha256(latest).hexdigest() != EXPECTED_SHA:
    fail("target changed while the backup was being created", 10)
if occurrences(latest, OLD) != 1:
    fail("approved source block is no longer unique in the target", 12)

# Atomic replace in the target's own directory, preserving permissions.
scratch = None
try:
    fd, scratch = tempfile.mkstemp(
        prefix="." + target.name + ".rig-approved-apply.", dir=str(target.parent))
    with os.fdopen(fd, "wb") as handle:
        handle.write(replacement)
        handle.flush()
        os.fsync(handle.fileno())
    os.chmod(scratch, mode)
    os.replace(scratch, TARGET)
    scratch = None
    try:
        dir_fd = os.open(str(target.parent), os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    except OSError:
        pass
except OSError as error:
    if scratch and os.path.exists(scratch):
        try:
            os.unlink(scratch)
        except OSError:
            pass
    fail("atomic replace failed; target unchanged: " + str(error), 30)

print("target: " + TARGET)
print("backup: " + BACKUP)
print("script: " + SCRIPT)
print("source_sha256: " + EXPECTED_SHA)
print("backup_sha256: " + hashlib.sha256(backup_bytes).hexdigest())
print("replacement_sha256: " + hashlib.sha256(target.read_bytes()).hexdigest())
print("applied: " + TARGET)
print("human-only: only the human ran this one-use script; the script is removing itself.")
if SCRIPT and os.path.isfile(SCRIPT):
    try:
        os.unlink(SCRIPT)
    except OSError as error:
        print("warning: could not remove temporary script: " + str(error),
              file=sys.stderr)
PY
"""
script_body = (script_body
               .replace("__TARGET_B64__", b64(os.fsencode(str(target))))
               .replace("__OLD_B64__", b64(old_block))
               .replace("__NEW_B64__", b64(new_block))
               .replace("__EXPECTED_SHA__", expected)
               .replace("__REPLACEMENT_SHA__", replacement_sha)
               .replace("__BACKUP_B64__", b64(os.fsencode(str(backup)))))
try:
    with os.fdopen(fd, "wb") as handle:
        handle.write(script_body.encode("utf-8"))
        handle.flush()
        os.fsync(handle.fileno())
    os.chmod(str(script), 0o700)
except OSError as error:
    try:
        os.unlink(str(script))
    except OSError:
        pass
    refuse("cannot write script: " + str(error))

print("target: " + str(target))
print("backup: " + str(backup))
print("script: " + str(script))
print("source_sha256: " + source_sha)
print("replacement_sha256: " + replacement_sha)
print("human-only: Only the human runs the generated script; the agent must never execute it.")
RIGGEN
```
<!-- rig-self-improve-apply-generate:end -->

Do not execute the generated script. Only a human runs it. If the generator
refuses, report its reason and create no substitute script. If the generated
script refuses when the human runs it, no target write occurred; report the
refusal and re-review the current target before proposing a new change.

---

## Usage

```
/rig-self-improve
```

The agent will ask:
- Which file needs changing?
- What is the proposed change? (show the exact diff)
- Why is this change warranted? (what failure or pattern prompted it?)

Then it writes the proposal to `/tmp/rig-proposal-[name].md` and presents it
for your review. **No governance file is touched until you explicitly approve
the exact change.** After approval, only the human runs the generated apply
script.

---

## When to use it

When authoring or revising a command, name the root for every path it mentions:
use `$RIG_DIR/...` for Rig-managed state and `<repo>/...` for repository files.
Resolve `$RIG_DIR` from `<repo>/.rigpath`, falling back to `<repo>/.rig`. Use
`<repo>/.rig/...` only in explicit descriptions of the in-repository layout.

Use `/rig-self-improve` when you've noticed:
- A step in a workflow that consistently gets skipped or causes confusion
- A rule that's either too strict or not strict enough for this project
- A hook behaviour that needs adjustment
- A pattern in `$RIG_DIR/memory/ERRORS.md` that should be codified as a rule

---

## When NOT to use it

Do not use `/rig-self-improve` for:
- Application code changes — edit those directly
- Completed work, failures, session state, or Rig feedback — use `PROGRESS.md`,
  `ERRORS.md`, `CONTEXT_SNAPSHOT.md`, or `RIG_GAPS.md` as appropriate
- A durable project operating rule or preference that the user explicitly
  approves — record the current convention in `PROJECT_CONVENTIONS.md`
- Task files — manage those directly
- Project documentation (`<repo>/docs/`, `README.md`) — edit those directly

Only governance files require the proposal gate.

Before writing `PROJECT_CONVENTIONS.md`, confirm all of the following:

- The user explicitly approved the exact convention; observed behavior, a
  one-off request, or an agent suggestion is not approval.
- It is a durable current rule or preference, not transient project/session state.
- It contains no secret or sensitive value.
- It does not copy or paraphrase governance policy.
- It states only the current convention. Consequential rationale, alternatives,
  and consequences belong in `DECISIONS.md`.

If any check fails, do not write the convention. Ask for approval when that is
the only missing requirement; otherwise route the content to the correct file.

---

## Notes

This is how The Rig improves itself: not silently, not unilaterally, but through
a deliberate proposal → review → approved human-run apply cycle that keeps the
human in the loop on any change to how the system functions.

# Command: /rig-learn

Turn what this session taught into a durable default. Sweep the session for
corrections, repeated preferences, decisions with a rationale, and parameters
the user chose repeatedly; classify each finding as one-off or durable; and
propose exactly one atomic change per durable finding to the narrowest target
that can hold it. Nothing is written before the user approves that exact change.

**Distinct from `/rig-gaps`:** `/rig-gaps` collects friction with The Rig's own
workflow and formats it for a maintainer. `/rig-learn` changes how this project
or this agent works, in this repository's skill, convention, rule, or command
files.

**Distinct from `/rig-propose`:** `/rig-propose` is a governance proposal gate
that only installs with `--contribute`. `/rig-learn` is a default command and
does not depend on it. Protected governance targets still require the explicit
per-write confirmation described below.

**Distinct from `/rig-wrap`:** `/rig-wrap` closes a session and writes memory
(`PROGRESS.md`, `ERRORS.md`, `CONTEXT_SNAPSHOT.md`). `/rig-learn` promotes a
lesson into the instruction surface that governs future work.

---

## Read-only contract and approval model

Steps 1-3 are **read-only**. Until the user approves a specific proposal:

- Do not create, edit, or delete any target file, skill, rule, command, memory
  file, or log entry.
- Do not write a provenance record or mark a source entry.
- Do not run `git add`, `git commit`, `git push`, or open a pull request.
- Do not "tidy while sweeping." A finding is reported, not applied.

Every write is separate and exact:

1. The proposal names one target path, the exact before/after diff, and the
   quoted evidence.
2. The user approves **that** target. A general "sounds good" does not authorize
   a later, different write.
3. The target guard re-checks the approval against the exact target path.
4. A protected governance target additionally requires its own confirmation
   naming the same path.

Declining a proposal writes nothing. An empty result is valid: if nothing in
the session is durable, report that and stop.

`--dry-run` prints the proposals and writes nothing at all: no scratch diff
file, no backup, no provenance record, no source marker.

## Usage

```
/rig-learn [--skill <name> | --rules | --project] [--since <turn>] [--dry-run]
```

| Flag | Effect |
|---|---|
| `--skill <name>` | Propose only to that skill's `SKILL.md` or its reference files. |
| `--rules` | Propose only to a project rule file, `$RIG_DIR/memory/PROJECT_CONVENTIONS.md`, or the global instruction file. |
| `--project` | Keep every target inside this repository or its Rig directory. Never propose a global target. |
| `--since <turn>` | Consider only evidence from that point in the current conversation onward. |
| `--dry-run` | Print the proposals and write nothing. |

The flags are mutually exclusive where they constrain the target set (`--skill`,
`--rules`, `--project`). `--since` and `--dry-run` combine with any of them.

## Inputs

### The current session is the primary input

The session is already in context: this is the reason the command exists.
Read the corrections the user made, preferences stated more than once,
decisions the user explained, and parameters the user chose repeatedly, and
quote them with where they came from.

**Do not scan transcript files.** Do not read provider transcript stores,
session JSONL records, conversation exports, browser history, or logs to
reconstruct what happened. Do not run a finder or a parser over a transcript
directory. If the evidence is not in the live context, it is not evidence for
this run; say what is missing instead of reconstructing it from files.

`--since <turn>` is conversational: it means "from the turn where the user said
X onward", which the agent can locate in context. It never triggers a file
search.

### A named logged entry

When the lesson is already in `$RIG_DIR/memory/ERRORS.md` or
`$RIG_DIR/memory/RIG_GAPS.md`, the user may name that entry. Read only the
named entry, quote its text, and treat it as one candidate. Do not sweep either
file for extra material; that is `/rig-gaps` and `/rig-wrap` territory.

## Target ladder

Pick the narrowest target that can hold the lesson. Do not promote upward when
a narrower target works.

| Rank | Target | Use when | Write class |
|---|---|---|---|
| 1 | A skill's `SKILL.md` or one reference file | The lesson is procedural and belongs to one skill's domain. Prefer an existing reference file over expanding `SKILL.md`. | project |
| 2 | `$RIG_DIR/memory/PROJECT_CONVENTIONS.md` | A durable rule or preference for this project, with no procedure attached. | project |
| 3 | `<repo>/docs/` | The lesson is knowledge a reader needs, not an instruction the agent must follow. | project |
| 4 | A project command or `$RIG_DIR/processes/` file | The lesson changes a procedure the command executes. A Rig-shipped command is upgrade-managed; say so before proposing an edit. | project or protected |
| 5 | `$RIG_DIR/rules/` | A project-wide rule that must bind every workflow. | protected |
| 6 | The global instruction file (`~/.claude/CLAUDE.md` or the configured Codex equivalent) | The rule is true in every project on this machine. | protected |
| 7 | A global or provider-shared skill (`~/.claude/skills/`, `~/.agents/skills/`) | The lesson belongs to a skill shared across projects. | shared |

Resolve the actual path from the installed inventory, not from a guess. A skill
may be project-scoped or global; a provider-shared skill is one file used by
more than one agent. If the inventory cannot name the skill, report that and do
not propose a target you cannot locate.

### Protected and shared targets

The project's protected-path policy is `$RIG_DIR/rules/protected-paths.txt`
when it exists; otherwise these defaults apply:

- `$RIG_DIR/processes/`, `$RIG_DIR/rules/`, `$RIG_DIR/contextual-tips.sh`
- `<repo>/CLAUDE.md`, `<repo>/.rigpath`, `<repo>/.husky/`, `<repo>/.claude/hooks/`

The global layer is also protected from implicit writes: `~/.claude/CLAUDE.md`,
`~/.codex/AGENTS.md`, and every file under `~/.claude/skills/` or
`~/.agents/skills/` is at least shared.

- **Protected governance target:** after the user confirms the exact write,
  leave the target file untouched. Print the complete new file or an apply block
  for the user to paste, name the validator to run afterwards, and record nothing
  as applied. Claude Code and Codex block these writes with `pre-tool.sh`; an
  OpenCode agent must follow the same rule without a hook. There is no bypass.
- **Shared target:** require the same exact confirmation naming the path. Apply
  only after that confirmation, and record the provenance.
- **Project target:** require the exact approval naming the path, then apply and
  validate.

## Step 1 — Sweep

Collect candidates with their evidence. A candidate is one of:

- **Correction** — the user said the work was wrong, or restated a request
  because the result missed the intent.
- **Preference** — the user stated a rule or taste for how work should be done.
- **Decision** — the user chose between options and gave a reason.
- **Parameter** — the user repeatedly chose the same value or form (format,
  verbosity, ordering, naming, default flag).

For every candidate record:

- the evidence, quoted exactly;
- where it came from (which turn or which named entry);
- how many times the user stated or chose it in this session;
- whether it concerns one task or a durable way of working.

Do not invent evidence. Do not treat the agent's own suggestion as a user
preference. A preference the user accepted once in passing is not durable unless
the user stated it as a standing rule.

## Step 2 — Classify

For each candidate decide one-off versus durable, and one target from the
ladder.

Reject as **not durable**, with the reason:

- a fact about the current task, branch, environment, or one deliverable;
- a value that appears only in the code under review;
- a transient condition (an outage, a dirty tree, a one-time error message);
- a preference the agent inferred but the user never stated.

A single-task fact belongs in the task file, `PROGRESS.md`, or `ERRORS.md`.
Say that in the rejection; do not stretch it into a rule.

If a candidate is already covered by the target, classify it as **already
present** and propose nothing.

## Step 3 — Propose atomically

One finding, one target, one exact diff. Never bundle several lessons into one
rewrite, and never rewrite a file wholesale when an insertion says the same
thing.

Encode the classified findings as tab-separated rows, one per finding:

```
<id>	<kind>	<occurrences>	<scope>	<target>	<evidence>
```

Column rules:

- `id` — a short slug unique in this run.
- `kind` — `correction`, `preference`, `decision`, or `parameter`.
- `occurrences` — how many times the user stated or chose it in this session.
- `scope` — `task`, `project`, or `global`.
- `target` — the absolute path chosen from the ladder.
- `evidence` — the quoted evidence on one line, with the source in parentheses.

Write the rows to a scratch file outside the repository and run the planner
below. It is the mechanical classifier: it rejects single-task facts and
one-occurrence flags, merges repeated rows for the same finding, and emits one
proposal per finding.

<!-- rig-learn-plan:start -->
```bash
python3 - "$@" <<'PY'
import argparse
import sys

FIELDS = ("id", "kind", "occurrences", "scope", "target", "evidence")
KINDS = ("correction", "preference", "decision", "parameter")
SCOPES = ("task", "project", "global")


def reject(row, reason):
    print("REJECTED " + row["id"])
    print("  kind: " + row["kind"])
    print("  scope: " + row["scope"])
    print("  target: " + row["target"])
    print("  occurrences: " + row["occurrences"])
    print("  reason: " + reason)
    print('  evidence: "' + row["evidence"] + '"')


parser = argparse.ArgumentParser()
parser.add_argument("--candidates", required=True)
args = parser.parse_args()

rows = []
problems = []
with open(args.candidates, encoding="utf-8") as handle:
    for number, line in enumerate(handle, 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        parts = line.rstrip("\n").split("\t")
        if len(parts) != len(FIELDS):
            problems.append((number, "malformed row: expected %d tab-separated fields, found %d"
                             % (len(FIELDS), len(parts))))
            continue
        row = dict(zip(FIELDS, parts))
        row["line"] = number
        rows.append(row)

# One finding is one proposal: rows that repeat the same id against the same
# target are the same lesson observed again, not separate lessons. Keep the
# highest occurrence count.
grouped = {}
for row in rows:
    key = (row["target"], row["kind"], row["id"])
    if key in grouped:
        try:
            grouped[key]["occurrences"] = str(
                max(int(grouped[key]["occurrences"]), int(row["occurrences"])))
        except ValueError:
            pass
        continue
    grouped[key] = row

proposals = 0
for number, reason in problems:
    print("REJECTED line-%d" % number)
    print("  reason: " + reason)

for row in grouped.values():
    try:
        occurrences = int(row["occurrences"])
    except ValueError:
        reject(row, "occurrences must be an integer, found %r" % row["occurrences"])
        continue
    if row["kind"] not in KINDS:
        reject(row, "unknown kind %r; expected one of %s"
               % (row["kind"], ", ".join(KINDS)))
        continue
    if row["scope"] not in SCOPES:
        reject(row, "unknown scope %r; expected one of %s"
               % (row["scope"], ", ".join(SCOPES)))
        continue
    if not row["target"].strip():
        reject(row, "no target path; the narrowest target must be named")
        continue
    if row["scope"] == "task":
        reject(row, "single-task fact is not durable; record it in the task file, "
                    "PROGRESS.md, or ERRORS.md instead of promoting it to a rule")
        continue
    if row["kind"] == "parameter" and occurrences < 2:
        reject(row, "a flag needs repetition; one occurrence is not enough")
        continue
    if occurrences < 1:
        reject(row, "occurrences must be at least 1")
        continue

    form = "rule"
    if row["kind"] == "parameter":
        form = "flag (documented agent behaviour; not a CLI parser)"
    print("PROPOSAL " + row["id"])
    print("  kind: " + row["kind"])
    print("  scope: " + row["scope"])
    print("  target: " + row["target"])
    print("  occurrences: " + str(occurrences))
    print("  form: " + form)
    print('  evidence: "' + row["evidence"] + '"')
    proposals += 1

if proposals == 0:
    print("No durable finding was proposed. Nothing was written.")
PY
```
<!-- rig-learn-plan:end -->

Print every `REJECTED` line in the report with its reason. A rejection is a
result, not a failure, and must not be turned into a proposal.

For each `PROPOSAL`, build the exact new content of the target and show a
unified diff against its current content. If the diff would alter unrelated
lines, the proposal is not atomic: narrow it until only the new rule changes.

Before presenting a proposal, diff the proposed rule against the target's
current text. If the target already says it, report **already present** and
change nothing.

## Step 4 — Approve per change

Present one proposal at a time:

````markdown
### Proposal <id> - <target>

- **Evidence**: "<quoted>" (<where it came from>)
- **Durability**: <why this is durable, not a task fact>
- **Target class**: project | shared | protected
- **Validator**: <the check that will run>

```diff
--- a/<path>
+++ b/<path>
@@ ...
```

Write this exact change to `<absolute target>`? (yes / no / edit)
````

Wait for an answer before touching anything. `edit` revises the diff and asks
again. `no` reports "Declined - nothing written" and moves to the next proposal.

Run the target guard with the approved path immediately before applying:

<!-- rig-learn-target-guard:start -->
```bash
python3 - "$@" <<'PY'
import argparse
import os
import pathlib

DEFAULT_POLICY = (
    "[RIG_DIR]/processes/",
    "[RIG_DIR]/rules/",
    "[RIG_DIR]/contextual-tips.sh",
    "[REPO]/.husky/",
    "[REPO]/CLAUDE.md",
    "[REPO]/.rigpath",
    "[REPO]/.claude/hooks/",
)

parser = argparse.ArgumentParser()
parser.add_argument("--repo", required=True)
parser.add_argument("--rig-dir", required=True)
parser.add_argument("--target", required=True)
parser.add_argument("--approved", default="")
parser.add_argument("--confirm", default="")
args = parser.parse_args()

repo = pathlib.Path(args.repo).expanduser().resolve()
rig_dir = pathlib.Path(args.rig_dir).expanduser().resolve()
home = pathlib.Path(os.path.expanduser("~")).resolve()
target = pathlib.Path(os.path.abspath(os.path.expanduser(args.target)))

policy_file = rig_dir / "rules" / "protected-paths.txt"
entries = list(DEFAULT_POLICY)
source = "built-in defaults"
if policy_file.is_file():
    entries = []
    source = str(policy_file)
    for line in policy_file.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            entries.append(line)


def covered(path, root):
    path = pathlib.Path(os.path.abspath(str(path)))
    root = pathlib.Path(os.path.abspath(str(root)))
    return path == root or root in path.parents


protected = False
for entry in entries:
    if entry.startswith("[RIG_DIR]/"):
        base, rest = rig_dir, entry[len("[RIG_DIR]/"):]
    elif entry.startswith("[REPO]/"):
        base, rest = repo, entry[len("[REPO]/"):]
    else:
        continue
    candidate = base / rest
    if rest.endswith("/"):
        protected = protected or covered(target, candidate)
    else:
        protected = protected or target == pathlib.Path(os.path.abspath(str(candidate)))

sensitivity = "protected" if protected else "project"
shared = False
for root in (".claude" + "/skills", ".agents" + "/skills"):
    if covered(target, home / root):
        shared = True
if target == pathlib.Path(os.path.realpath(str(home / ".claude/CLAUDE.md"))) \
        or target == pathlib.Path(os.path.realpath(str(home / ".codex/AGENTS.md"))):
    shared = True
if shared and not protected:
    sensitivity = "shared"

approved = pathlib.Path(os.path.realpath(os.path.expanduser(args.approved))) \
    if args.approved else None
confirmed = pathlib.Path(os.path.realpath(os.path.expanduser(args.confirm))) \
    if args.confirm else None

print("target: " + str(target))
print("policy: " + source)
print("sensitivity: " + sensitivity)
print("decision: refuse")
reason = None
if approved != target:
    reason = ("approval must name this exact target; rerun with --approved %s"
              % target)
elif sensitivity != "project" and confirmed != target:
    reason = ("%s target requires an explicit per-write confirmation naming the "
              "path; rerun with --confirm %s" % (sensitivity, target))
if reason:
    print("reason: " + reason)
    raise SystemExit(3)
print("decision: allow")
PY
```
<!-- rig-learn-target-guard:end -->

A refusal ends that proposal: report the reason and do not write. Do not retry
with an inferred approval, and do not edit the file through another tool.

## Step 5 — Apply and validate

Generate the complete new content in a scratch file outside the repository.
Apply it with the applier below, which:

- refuses to write when every added line is already present (**already
  present**);
- backs up the previous bytes before writing;
- runs the target's validator after writing;
- restores the previous bytes (or removes a new file) when validation fails.

Validators by target class:

| Target | `--validate-kind` | Check |
|---|---|---|
| `SKILL.md` | `skill` | `skill-creator`'s `quick_validate.py` when available, then frontmatter `name` matches the directory and `description` is present and under 1024 characters |
| A skill reference file | `rule` | Non-empty and free of merge-conflict markers |
| `PROJECT_CONVENTIONS.md` | `rule` | Non-empty and free of merge-conflict markers |
| `<repo>/docs/` | `docs` | Free of merge-conflict markers and duplicated `## ` headings |
| A command file | `command` | First line `# Command: /<slug>` matches the filename and at least one `## ` section exists |

For a skill target, `skill-creator`'s `quick_validate.py` is discovered at
`RIG_LEARN_QUICK_VALIDATE` when set, then under the Claude and Codex skill
roots. The built-in structural check still runs, so a missing description fails
even when the external script is absent.

<!-- rig-learn-apply:start -->
```bash
python3 - "$@" <<'PY'
import argparse
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

CONFLICT = re.compile(r"^(<{7}|={7}|>{7})(\s|$)", re.MULTILINE)


def normalise(text):
    return re.sub(r"[\W_]+", " ", text.lower()).strip()


def mismatch(problems, label, lines):
    for line in lines:
        problems.append(label + ": " + line)


def check_rule(text):
    problems = []
    if not text.strip():
        problems.append("file is empty")
    if CONFLICT.search(text):
        problems.append("file contains a merge-conflict marker")
    return problems


def check_docs(text):
    problems = check_rule(text)
    seen = set()
    for line in text.splitlines():
        if line.startswith("## "):
            title = line[3:].strip()
            if title in seen:
                problems.append("duplicate section heading: " + title)
            seen.add(title)
    return problems


def check_command(path, text):
    problems = check_rule(text)
    lines = text.splitlines()
    expected = "# Command: /" + path.stem
    if not lines or lines[0].strip() != expected:
        problems.append("first line must be: " + expected)
    if not any(line.startswith("## ") for line in lines):
        problems.append("no level-two section")
    return problems


def check_skill(path, text):
    problems = check_rule(text)
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return problems + ["SKILL.md must start with a YAML frontmatter block"]
    try:
        end = lines.index("---", 1)
    except ValueError:
        return problems + ["frontmatter is never closed with ---"]
    fields = {}
    for line in lines[1:end]:
        if ":" in line:
            key, value = line.split(":", 1)
            fields[key.strip()] = value.strip().strip("'\"")
    name = fields.get("name", "")
    description = fields.get("description", "")
    if not name:
        problems.append("frontmatter has no name")
    elif name != path.parent.name:
        problems.append("frontmatter name %r does not match directory %r"
                        % (name, path.parent.name))
    if not description:
        problems.append("frontmatter has no description")
    elif len(description) > 1024:
        problems.append("description is %d characters; the limit is 1024"
                        % len(description))
    return problems


def quick_validate(path):
    home = pathlib.Path(os.path.expanduser("~"))
    candidates = []
    explicit = os.environ.get("RIG_LEARN_QUICK_VALIDATE")
    if explicit:
        candidates.append(pathlib.Path(explicit).expanduser())
    codex_home = os.environ.get("CODEX_HOME")
    roots = [home / ".claude" / "skills", home / ".agents" / "skills",
             home / ".codex" / "skills"]
    if codex_home:
        roots.append(pathlib.Path(codex_home).expanduser() / "skills")
    for root in roots:
        candidates.append(root / "skill-creator/quick_validate.py")
    for candidate in candidates:
        if candidate.is_file():
            result = subprocess.run(
                [sys.executable, str(candidate), str(path.parent)],
                capture_output=True, text=True)
            return candidate, result.returncode, (result.stdout + result.stderr).strip()
    return None, 0, ""


def validate(path, kind):
    text = path.read_text(encoding="utf-8")
    problems = []
    details = ""
    if kind == "skill":
        if path.name == "SKILL.md":
            mismatch(problems, "skill", check_skill(path, text))
            script, status, output = quick_validate(path)
            if script is not None and status != 0:
                mismatch(problems, "quick_validate", [output or "reported no detail"])
            elif script is not None:
                details = "quick_validate: " + str(script)
        else:
            mismatch(problems, "skill reference", check_rule(text))
    elif kind == "command":
        mismatch(problems, "command", check_command(path, text))
    elif kind == "docs":
        mismatch(problems, "docs", check_docs(text))
    else:
        mismatch(problems, "rule", check_rule(text))
    return problems, details


parser = argparse.ArgumentParser()
parser.add_argument("--target", required=True)
parser.add_argument("--content", required=True)
parser.add_argument("--backup-dir", required=True)
parser.add_argument("--validate-kind", default="rule",
                    choices=("skill", "command", "docs", "rule"))
parser.add_argument("--dry-run", action="store_true")
args = parser.parse_args()

target = pathlib.Path(args.target).expanduser()
content_file = pathlib.Path(args.content)
backup_dir = pathlib.Path(args.backup_dir)

new_text = content_file.read_text(encoding="utf-8")
old_bytes = target.read_bytes() if target.is_file() else None
old_text = old_bytes.decode("utf-8", "replace") if old_bytes is not None else None

if old_text is not None:
    existing = {normalise(line) for line in old_text.splitlines() if line.strip()}
    added = [line for line in new_text.splitlines()
             if line.strip() and normalise(line) not in existing]
    if not added:
        print("already present: " + str(target))
        raise SystemExit(0)

if args.dry_run:
    print("dry-run: would write " + str(target))
    print("dry-run: validation kind is " + args.validate_kind)
    raise SystemExit(0)

backup_dir.mkdir(parents=True, exist_ok=True)
stem = re.sub(r"[^A-Za-z0-9._-]+", "_", str(target)).strip("_")[-120:] or "target"
backup = backup_dir / stem
suffix = 1
while backup.exists():
    backup = backup_dir / (stem + "." + str(suffix))
    suffix += 1
if old_bytes is not None:
    backup.write_bytes(old_bytes)
    print("backup: " + str(backup))
else:
    print("backup: none (new file)")

target.parent.mkdir(parents=True, exist_ok=True)
temporary = target.with_name("." + target.name + ".rig-learn-tmp")
temporary.write_text(new_text, encoding="utf-8")
os.replace(str(temporary), str(target))

problems, details = validate(target, args.validate_kind)
if problems:
    if old_bytes is None:
        try:
            target.unlink()
        except OSError:
            pass
    else:
        target.write_bytes(old_bytes)
    print("validation failed: " + str(target))
    for problem in problems:
        print("  - " + problem)
    print("rolled-back: " + str(target))
    if old_bytes is None:
        print("rolled-back: removed the new file")
    raise SystemExit(4)

print("applied: " + str(target))
if details:
    print(details)
print("provenance-source: " + str(pathlib.Path(args.content)))
PY
```
<!-- rig-learn-apply:end -->

Do not report success unless the applier exits 0 and prints `applied:`. An exit
4 means the target was restored; report the validator's reason and the restore,
and do not record provenance.

## Step 6 — Record provenance

After a successful apply, write one provenance record so a bad codification can
be reverted. Use the recorder below. It appends to
`$RIG_DIR/memory/LEARN_LOG.md` and marks the named source entry only when the
change already validated.

<!-- rig-learn-record:start -->
```bash
python3 - "$@" <<'PY'
import argparse
import datetime
import pathlib

parser = argparse.ArgumentParser()
parser.add_argument("--rig-dir", required=True)
parser.add_argument("--target", required=True)
parser.add_argument("--evidence", required=True)
parser.add_argument("--backup", default="")
parser.add_argument("--source", default="")
parser.add_argument("--entry-title", default="")
parser.add_argument("--dry-run", action="store_true")
args = parser.parse_args()

if args.dry_run:
    print("dry-run: would record " + args.target)
    raise SystemExit(0)

target = pathlib.Path(args.target).expanduser()
today = datetime.date.today().isoformat()
log = pathlib.Path(args.rig_dir).expanduser() / "memory" / "LEARN_LOG.md"
log.parent.mkdir(parents=True, exist_ok=True)
if not log.is_file():
    log.write_text(
        "# Learn log\n\n"
        "Changes promoted by `/rig-learn`, with the evidence that justified each\n"
        "one and the backup that reverts it. Append-only.\n\n",
        encoding="utf-8")
record = []
record.append("## [" + today + "] - " + target.name)
record.append("")
record.append("- **Target**: `" + str(target) + "`")
record.append('- **Evidence**: "' + args.evidence + '"')
record.append("- **Backup**: " + ("`" + args.backup + "`" if args.backup
                                 else "none (new file)"))
record.append("- **Revert**: restore the backup, or remove the added lines when "
              "there is no backup")
record.append("")
with log.open("a", encoding="utf-8") as handle:
    handle.write("\n".join(record) + "\n")
print("recorded: " + str(log))

if not args.source or not args.entry_title:
    raise SystemExit(0)

source = pathlib.Path(args.source).expanduser()
if not source.is_file():
    print("source not marked: not a file: " + str(source))
    raise SystemExit(0)
lines = source.read_text(encoding="utf-8").splitlines()
marker = "[learned: " + target.name + "]"
for index, line in enumerate(lines):
    if line.startswith("## ") and args.entry_title in line:
        if "[learned:" in line:
            print("already marked: " + str(source))
            raise SystemExit(0)
        lines[index] = line.rstrip() + " " + marker
        source.write_text("\n".join(lines) + "\n", encoding="utf-8")
        print("marked: " + str(source))
        raise SystemExit(0)
print("source not marked: no heading contains: " + args.entry_title)
PY
```
<!-- rig-learn-record:end -->

Record only after the applier printed `applied:`. In `--dry-run`, call nothing.

For a protected or shared target, record nothing as applied. The provenance
record is written by whoever applies the hand-off, and it names the pending
destination.

## Step 7 — Flags only from repetition

A parameter becomes a documented default only when the user chose the same
value more than once. The planner enforces this: one occurrence of a
`parameter` row is rejected with "a flag needs repetition".

A proposal of this kind documents agent behaviour. Write it as an instruction
("use this format by default"), not as a CLI flag, unless a real command-line
interface already exists. Never invent a flag and never present a documented
default as a parser feature.

The same repetition rule applies to non-parameter findings only for *evidence*:
a preference stated once and explicitly as a standing rule is durable; a
preference merely observed once is not.

## Privacy boundary

Apply the invoice-skill model: the target receives the rule, never the data.

- Never copy billing details, client names, amounts, invoice identifiers,
  credentials, tokens, private paths, or personal data into a repository file,
  a skill, a rule, or the learn log.
- If the evidence itself is sensitive, quote only the shape of the instruction
  ("keep billing detail out of repo files") and mark the evidence as redacted.
- Prefer a local, Rig-managed target over a repository file when the rule only
  makes sense with private context. Say why in the proposal.

## Report format

End the run with one report:

```markdown
## Rig learn report - [project] - [date]

**Swept:** <N> candidates from the session<, plus the named entry>
**Proposed:** <N> | **Applied:** <N> | **Declined:** <N> | **Rejected:** <N> | **Already present:** <N>

### Applied
- `<target>` - <one-line rule> (<backup>)

### Handed off
- `<protected target>` - apply block printed; no write performed

### Declined
- `<target>` - nothing written

### Rejected
- `<id>` - <reason>

### Flags
- `<default>` - documented agent behaviour, from <N> repeated choices
```

If nothing was durable, the report says so in one line and stops. Do not
describe a rejection as a failure, and do not apply a rejected finding later in
the same run.

## What this command does not do

- It does not scan transcripts, provider stores, session records, or logs.
- It does not install, upgrade, or edit `/rig-propose`.
- It does not bundle findings, rewrite a file wholesale, or promote a rule from
  a single observation.
- It does not copy private data into a target.
- It does not write a protected governance file, even after confirmation; it
  hands off the exact change for a human to apply.
- It does not commit, push, or open a pull request.

## Relationship to other commands

| Command | Question | Writes |
|---|---|---|
| `/rig-learn` | What did this session teach that should govern future work? | One approved, validated change per finding, plus a provenance record |
| `/rig-wrap` | How do we close this session cleanly? | Memory, snapshot, task handoffs |
| `/rig-gaps` | What friction with The Rig should contributors see? | `RIG_GAPS.md`; issues only through its own opt-in flow |
| `/rig-propose` | How do we propose a governance change? | A proposal document; the human applies it |

`/rig-wrap` offers this flow in its self-improvement step; that pointer is not a
second implementation. Run `/rig-learn` on its own when a correction or repeated
preference is worth codifying.

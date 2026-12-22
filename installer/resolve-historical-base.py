#!/usr/bin/env python3
"""Resolve a trusted historical merge base for one customized Rig-owned file.

Issue #560. Supplies the `--base` that installer/merge-*.py have always
accepted but never received (see attempt_convergence_merge() in install.sh and
the "no trusted base" notes in merge-text3way.py / _convergence_common.py).

Why content-addressed rather than version-keyed
-----------------------------------------------
The obvious design is "look the template up at the manifest's recorded
base_revision". Live analysis of a real blocked downstream install
(a downstream pilot project, Rig 1.27.1) disproved that premise: all 16
customized Rig-owned files that the v1.29.0 agent-plan refused are tracked only
in the legacy flat `.rig-manifest`, which records `sha256  path` and nothing
else. base_revision was absent for 16 of 16, so a version-keyed resolver would
have resolved none of them. A content-addressed scan recovered 16/16 exactly --
at v1.14.0-v1.17.0, not the v1.27.1 that base_revision would have claimed had
it been present.

So the manifest's recorded SHA256 is the lookup key, and a candidate base is
accepted only when its rendered content hashes to exactly that value. The base
is therefore *proven*, never *claimed*. base_revision, when present, is used
only to order the scan so the likely tag is tried first.

This also means installer-source worktree dirtiness is deliberately NOT a
refusal reason: every candidate is read from an immutable committed tag object
via `git show <tag>:<path>`, and is then verified by hash equality. Uncommitted
edits in the source checkout cannot influence the result. What *is* required is
that the source is a git work tree exposing this project's release tags.

Rendering
---------
A candidate's raw template bytes are not what landed on disk. The installer
substitutes [REPO_ROOT], [BASE_BRANCH], and [Project Name] after copy (see
rendered_project_template_hash() in install.sh), so the comparison is always
against post-substitution content. Callers pass the project's values; omitted
values leave their placeholder untouched, which is correct for the many
artifacts that contain no placeholder at all.

Generated Codex mirrors
-----------------------
`.agents/skills/<name>/...` and `.codex/skills/<name>/...` are generated, not
copied. Their base is reproduced by replaying the *historical* generator
(installer/generate-codex-skills.py at the candidate tag) over the *historical*
Claude command tree at that same tag -- never inferred from downstream content.

Usage:
    resolve-historical-base.py --source-repo DIR --rel PATH \
        --recorded-hash SHA256 [--hint-revision X.Y.Z] \
        [--installed-version X.Y.Z] [--current PATH] \
        [--repo-root PATH] [--base-branch BRANCH] [--project-name NAME] \
        [--recorded-render JSON] [--render-modes MODES] [--retired-path] \
        [--output FILE] [--max-tags N]

`--installed-version` is the version the target was on when this upgrade run
started (.rig/VERSION before the bump). Supplying it adds an ancestry base:
the template at that release, or the nearest earlier release where the
artifact still existed. That is what rename carry-forward needs (#930). The
recorded baseline is still resolved when it is available, and #942 keeps
whichever of the two is nearer to the file on disk. Without the flag,
resolution is the unchanged content-addressed scan.

`--retired-path` marks a path with no current template (retired or renamed).
Its baseline may predate the current per-path substitution policy, so when the
`--render-modes` attempt finds no proof the resolver retries with the legacy
unrestricted rendering (#971). It is only valid for such a path.

Prints one JSON report line to stdout and exits 0 (resolved, base written to
--output when given), 1 (refused, with a precise `reason`), or 2 (I/O failure).
"""
import argparse
import difflib
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

TEMPLATE_ROOT = "templates/project"
GLOBAL_TEMPLATE_ROOT = "templates/global"
GLOBAL_COMMANDS_DIR = "templates/global/commands"
GLOBAL_SKILLS_DIR = "templates/global/skills"
GENERATOR_PATH = "installer/generate-codex-skills.py"
COMMANDS_DIR = "templates/project/.claude/commands"
_TAG_PATTERN = re.compile(r"^v(\d+)(?:\.(\d+))*$")
_SKILL_PREFIXES = (".agents/skills/", ".codex/skills/")
LAYERS = ("project", "claude-global", "codex-global")
LEGACY_MAX_LINE_COMPARISONS = 16384


class Refusal(Exception):
    """Raised with a precise, user-actionable reason. Never a stack trace."""

    def __init__(self, reason, **extra):
        super().__init__(reason)
        self.reason = reason
        self.extra = extra


# ── git plumbing ──────────────────────────────────────────────────────────────

def git_env():
    """Environment with ambient git redirection stripped.

    `git -C <dir>` does NOT override an exported GIT_DIR: with GIT_DIR set,
    every read would silently come from a different repository, breaking this
    module's central claim that candidates are committed objects from the
    installer source.
    """
    env = dict(os.environ)
    for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE",
                 "GIT_OBJECT_DIRECTORY", "GIT_COMMON_DIR",
                 "GIT_ALTERNATE_OBJECT_DIRECTORIES"):
        env.pop(name, None)
    return env


def git(source_repo, *args):
    """Run one git command in the source repo, returning (rc, stdout-bytes)."""
    proc = subprocess.run(
        ("git", "-C", source_repo) + args,
        capture_output=True,
        env=git_env(),
        stdin=subprocess.DEVNULL,
    )
    return proc.returncode, proc.stdout


def require_git_source(source_repo):
    if not os.path.isdir(source_repo):
        raise Refusal(
            "installer source is not a directory: %s" % source_repo,
            repair_guidance="Point --source-repo at a git checkout of The Rig.",
        )
    rc, _ = git(source_repo, "rev-parse", "--is-inside-work-tree")
    if rc != 0:
        raise Refusal(
            "installer source is not a git work tree: %s" % source_repo,
            repair_guidance=(
                "Historical bases are read from release tags. Re-run against a "
                "git clone of The Rig rather than an extracted archive."
            ),
        )


def version_key(tag):
    parts = tag.lstrip("v").split(".")
    key = []
    for part in parts:
        try:
            key.append(int(part))
        except ValueError:
            key.append(-1)
    return tuple(key)


def release_tags(source_repo):
    """Release tags, newest version first."""
    rc, out = git(source_repo, "tag", "--list", "v*")
    if rc != 0:
        raise Refusal("could not list tags in the installer source")
    tags = [t for t in out.decode("utf-8", "replace").split() if _TAG_PATTERN.match(t)]
    if not tags:
        raise Refusal(
            "installer source exposes no release tags",
            repair_guidance=(
                "Fetch tags in the installer source (git fetch --tags) so "
                "historical template revisions are reachable."
            ),
        )
    return sorted(tags, key=version_key, reverse=True)


def ordered_candidates(tags, hint_revision):
    """Newest-first, but with the hinted revision tried first when present.

    Ordering is a speed optimization only. Correctness comes from hash
    equality, so a wrong or missing hint can never produce a wrong base.
    """
    if not hint_revision:
        return tags
    hint_tag = hint_revision if hint_revision.startswith("v") else "v" + hint_revision
    if hint_tag not in tags:
        return tags
    return [hint_tag] + [t for t in tags if t != hint_tag]


def show(source_repo, tag, path):
    """Committed bytes of `path` at `tag`, or None when absent there."""
    rc, out = git(source_repo, "show", "%s:%s" % (tag, path))
    return out if rc == 0 else None


def object_ids(source_repo, revs):
    """Resolve many `<tag>:<path>` revs to object ids in one git process.

    A release history is long (The Rig has ~37 tags) but a given template
    usually has only a handful of distinct revisions across all of them.
    Resolving ids in one `cat-file --batch-check` and then deduplicating means
    the expensive work — reading and rendering content — happens once per
    *distinct* revision instead of once per tag.

    Returns a list aligned with `revs`, holding the object id or None.
    """
    if not revs:
        return []
    proc = subprocess.run(
        ("git", "-C", source_repo, "cat-file", "--batch-check"),
        input="\n".join(revs).encode("utf-8") + b"\n",
        capture_output=True,
        env=git_env(),
    )
    if proc.returncode != 0:
        return [None] * len(revs)
    resolved = []
    for line in proc.stdout.decode("utf-8", "replace").splitlines():
        fields = line.split()
        # "<oid> <type> <size>" on success, "<rev> missing" otherwise.
        if len(fields) >= 3 and fields[1] == "blob":
            resolved.append(fields[0])
        else:
            resolved.append(None)
    while len(resolved) < len(revs):
        resolved.append(None)
    return resolved[: len(revs)]


def read_object(source_repo, oid):
    """Bytes of one object id, or None."""
    rc, out = git(source_repo, "cat-file", "blob", oid)
    return out if rc == 0 else None


def tree_id(source_repo, tag, path):
    """Object id of a tree at `tag`, or None when absent."""
    rc, out = git(source_repo, "rev-parse", "%s:%s" % (tag, path))
    if rc != 0:
        return None
    return out.decode("utf-8", "replace").strip() or None


# ── rendering ─────────────────────────────────────────────────────────────────

def renderings(raw, values, modes=None):
    """Every rendering of `raw` that could legitimately have landed on disk.

    The installer does not substitute uniformly. Which placeholders apply
    depends on the installed relative path (project_template_placeholders() in
    install.sh): [BASE_BRANCH] in CLAUDE.md and the ship/post-merge workflows,
    [UPSTREAM_REPO] in those plus rig-self-feedback/rig-help/rig-self-upgrade, [REPO_ROOT]
    only in settings.json, and [Project Name] only in CLAUDE.md. Templates that
    merely document a placeholder are copied verbatim. Which set applied also
    varied across the releases this resolver scans.

    `modes` is the path's substitution set, passed by install.sh as
    `--render-modes` (space-separated: repo_root, base, name, upstream). A
    file can contain a placeholder as documentation while the installer only
    substitutes another one — `rig-self-upgrade.md` is upstream-only but documents
    base and repo root. Substituting the documented ones produces a rendering
    that never landed on disk and hides the real baseline (#963). When the
    caller omits `modes`, the historical all-placeholders behaviour is kept
    for direct resolver invocations.

    `modes=None` is the legacy unrestricted form. It is no longer reached for
    a current path through `--render-modes ""` — an empty set means "verbatim"
    — but it remains the second attempt a retired path may need (#971); see
    `render_mode_sets()`.

    `values` is (repo_root, base_branch, project_name, upstream). Issue #963:
    callers pass more than one set — today's project values and the values the
    manifest recorded when the baseline was written — because a base-branch or
    upstream-slug change after install otherwise makes the historical template
    unhashable.

    Returned newest-intent-first with duplicates removed.
    """
    repo_root, base_branch, project_name, upstream = values
    if modes is None:
        active = {"repo_root", "base", "name", "upstream"}
    else:
        active = {mode for mode in modes.split() if mode}
    candidates = [raw]
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        return candidates  # binary artifact: substitution does not apply
    substituted = text
    # `is not None`, not truthiness: an explicitly empty value is still a
    # substitution the installer performed, and treating it as "not supplied"
    # would leave the placeholder in place and fail to match the baseline.
    if "repo_root" in active and repo_root is not None:
        substituted = substituted.replace("[REPO_ROOT]", repo_root)
    if "base" in active and base_branch is not None:
        substituted = substituted.replace("[BASE_BRANCH]", base_branch)
    if "name" in active and project_name is not None:
        substituted = substituted.replace("[Project Name]", project_name)
    if "upstream" in active and upstream is not None:
        substituted = substituted.replace("[UPSTREAM_REPO]", upstream)
    encoded = substituted.encode("utf-8")
    if encoded != raw:
        candidates.append(encoded)
    return candidates


def sha256(data):
    return hashlib.sha256(data).hexdigest()


# ── candidate production ──────────────────────────────────────────────────────

def is_generated_skill(rel, layer="project"):
    if layer == "project":
        return rel.startswith(_SKILL_PREFIXES)
    if layer == "claude-global":
        return bool(re.fullmatch(r"skills/[^/]+/SKILL\.md", rel))
    if layer == "codex-global":
        normalized = rel
        for prefix in (".agents/", ".codex/"):
            if normalized.startswith(prefix):
                normalized = normalized[len(prefix):]
                break
        return normalized.startswith("skills/")
    return False


def skill_command_name(rel, layer="project"):
    """`.agents/skills/wrap/SKILL.md` -> ('wrap', 'SKILL.md')."""
    if layer == "claude-global":
        match = re.fullmatch(r"skills/([^/]+)/SKILL\.md", rel)
        if match:
            return match.group(1), "SKILL.md"
        raise Refusal(
            "generated skill path has no <name>/<artifact> shape: %s" % rel,
            repair_guidance=(
                "Only generated skill artifacts under a skill directory "
                "can be reproduced from a historical global template."
            ),
        )
    prefixes = _SKILL_PREFIXES
    if layer == "codex-global":
        prefixes = (".agents/skills/", ".codex/skills/", "skills/")
    for prefix in prefixes:
        if rel.startswith(prefix):
            remainder = rel[len(prefix):]
            name, _, inner = remainder.partition("/")
            if not name or not inner:
                raise Refusal(
                    "generated skill path has no <name>/<artifact> shape: %s" % rel,
                    repair_guidance=(
                        "Only generated skill artifacts under a skill directory "
                        "can be reproduced from a historical Claude command."
                    ),
                )
            return name, inner
    raise Refusal("not a generated skill path: %s" % rel)


def require_safe_rel(rel):
    """Reject a relative path that could escape the template tree.

    `rel` is read from the target project's manifest — the very file whose
    contents this resolver exists to distrust. A `rel` containing `..` would
    otherwise turn `worktree_candidate()` into an arbitrary file read anywhere
    the installer can reach. (Tag-side candidates are already safe: git refuses
    to resolve `templates/project/../x` in a `<tag>:<path>` spec.)
    """
    if not rel or rel.startswith("/") or os.path.isabs(rel):
        raise Refusal(
            "manifest path is not relative: %s" % rel,
            repair_guidance="Repair the manifest entry; its path must be relative.",
        )
    normalized = os.path.normpath(rel)
    if normalized == ".." or normalized.startswith("../") or "\x00" in rel:
        raise Refusal(
            "manifest path escapes the template tree: %s" % rel,
            repair_guidance="Repair the manifest entry; its path must stay inside the project.",
        )


def template_path_for(rel, layer="project"):
    """Map an installed relative path to its template path in the source tree."""
    if layer == "project":
        return "%s/%s" % (TEMPLATE_ROOT, rel)
    if layer == "claude-global":
        if rel.startswith("commands/"):
            return "%s/%s" % (GLOBAL_TEMPLATE_ROOT, "commands/" + rel[len("commands/"):])
        if rel.startswith("rig-rules/"):
            return "%s/%s" % (GLOBAL_TEMPLATE_ROOT, "rig-rules/" + rel[len("rig-rules/"):])
        if rel == "VIBE.md":
            return "%s/%s" % (GLOBAL_TEMPLATE_ROOT, "rig/VIBE.md")
        if rel.startswith("bin/"):
            return "%s/%s" % (GLOBAL_TEMPLATE_ROOT, "bin/" + rel[len("bin/"):])
        if rel.startswith("skills/") and rel.endswith(".md") \
                and "/" not in rel[len("skills/"):]:
            # Legacy flat Claude skill copied before the directory layout.
            return "%s/%s" % (GLOBAL_TEMPLATE_ROOT, rel)
        return None
    if layer == "codex-global":
        if rel in (".agents/rig/global.md", "rig/global.md"):
            return "%s/%s" % (GLOBAL_TEMPLATE_ROOT, "rig/global.md")
        if rel in (".agents/rig/VIBE.md", "rig/VIBE.md"):
            return "%s/%s" % (GLOBAL_TEMPLATE_ROOT, "rig/VIBE.md")
        for prefix in (".agents/rig-rules/", "rig-rules/", ".claude/rig-rules/"):
            if rel.startswith(prefix):
                return "%s/%s" % (GLOBAL_TEMPLATE_ROOT,
                                  "rig-rules/" + rel[len(prefix):])
        for prefix in (".agents/bin/", "bin/"):
            if rel.startswith(prefix):
                return "%s/%s" % (GLOBAL_TEMPLATE_ROOT,
                                  "bin/" + rel[len(prefix):])
        return None
    return None


def copied_candidate(source_repo, tag, rel, layer="project"):
    template = template_path_for(rel, layer)
    return show(source_repo, tag, template) if template else None


def claude_global_skill(raw, name):
    """Replay the installer's Claude global skill generation for one template."""
    if raw is None:
        return None
    try:
        body = raw.decode("utf-8")
    except UnicodeDecodeError:
        return None
    body = body.replace(f"~/.claude/skills/{name}.md",
                        f"~/.claude/skills/{name}/SKILL.md")
    trigger = re.search(r"^> Triggered by: (.+)$", body, re.M)
    description = f"Run The Rig {name} workflow"
    if trigger:
        description += f" when asked {trigger.group(1)}"
    return (
        f"---\nname: {name}\ndescription: {json.dumps(description)}\n---\n\n{body}"
    ).encode("utf-8")


def tree_markdown_files(source_repo, tag, directory):
    """Markdown file names directly under `directory` at `tag`."""
    rc, listing = git(source_repo, "ls-tree", "--name-only",
                      "%s:%s" % (tag, directory))
    if rc != 0:
        return []
    return sorted(
        n for n in listing.decode("utf-8", "replace").split("\n")
        if n.endswith(".md")
    )


def generated_global_candidate(source_repo, tag, rel, seen_sources, upstream=None):
    """Reproduce one generated Codex global-layer artifact at `tag`."""
    name, inner = skill_command_name(rel, "codex-global")
    generator = show(source_repo, tag, GENERATOR_PATH)
    if generator is None:
        return None
    command_files = tree_markdown_files(source_repo, tag, GLOBAL_COMMANDS_DIR)
    skill_files = tree_markdown_files(source_repo, tag, GLOBAL_SKILLS_DIR)
    if ("%s.md" % name) not in command_files \
            and ("%s.md" % name) not in skill_files:
        return None
    seen_sources.append(tag)
    workdir = tempfile.mkdtemp(prefix=".rig-histbase-global.")
    try:
        generator_file = os.path.join(workdir, "generate-codex-skills.py")
        with open(generator_file, "wb") as handle:
            handle.write(generator)
        commands_dir = os.path.join(workdir, "commands")
        os.makedirs(commands_dir)
        sources = []
        for filename in command_files:
            blob = show(source_repo, tag,
                        "%s/%s" % (GLOBAL_COMMANDS_DIR, filename))
            if blob is None:
                continue
            path = os.path.join(commands_dir, filename)
            with open(path, "wb") as handle:
                handle.write(blob)
            sources.append(path)
        skills_dir = os.path.join(workdir, "global-skills")
        os.makedirs(skills_dir)
        for filename in skill_files:
            blob = show(source_repo, tag,
                        "%s/%s" % (GLOBAL_SKILLS_DIR, filename))
            if blob is None:
                continue
            with open(os.path.join(skills_dir, filename), "wb") as handle:
                handle.write(blob)
        return replay_generator_sources(
            generator_file, sorted(sources), name, inner,
            base_branch="main", upstream=upstream,
            global_skills_dir=skills_dir,
        )
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def generated_candidate(source_repo, tag, rel, base_branch, seen_commands,
                        upstream=None, layer="project"):
    """Reproduce one generated Codex skill artifact at `tag`.

    Replays the historical generator over the historical command tree. Both
    come from the tag, so downstream content never influences the base.

    Appends `tag` to `seen_commands` when the canonical Claude command existed
    at that revision, so the caller can tell "no revision ever had this
    command" from "this particular revision did not".

    `upstream` is the slug installer/upstream-repo.txt held at that tag, used
    when the baseline predates render-value recording (#963).
    """
    if layer == "claude-global":
        name, inner = skill_command_name(rel, layer)
        if inner != "SKILL.md":
            return None
        raw = show(source_repo, tag, "%s/%s.md" % (GLOBAL_SKILLS_DIR, name))
        if raw is None:
            return None
        seen_commands.append(tag)
        return claude_global_skill(raw, name)
    if layer == "codex-global":
        return generated_global_candidate(
            source_repo, tag, rel, seen_commands, upstream
        )

    name, inner = skill_command_name(rel, layer)

    generator = show(source_repo, tag, GENERATOR_PATH)
    if generator is None:
        return None  # generator did not exist at this tag

    command_files = tree_markdown_files(source_repo, tag, COMMANDS_DIR)
    if "%s.md" % name not in command_files:
        # Skip this revision rather than aborting the scan. A command can be
        # absent at one tag and present (and provable) at an older one — every
        # skill whose command postdates the earliest tag hits this — so raising
        # here would refuse a base that a later candidate reproduces exactly.
        # Whether *any* revision had the command is decided by the caller.
        return None
    seen_commands.append(tag)

    workdir = tempfile.mkdtemp(prefix=".rig-histbase.")
    try:
        commands_dir = os.path.join(workdir, "commands")
        os.makedirs(commands_dir)
        for filename in command_files:
            blob = show(source_repo, tag, "%s/%s" % (COMMANDS_DIR, filename))
            if blob is None:
                continue
            with open(os.path.join(commands_dir, filename), "wb") as handle:
                handle.write(blob)

        generator_file = os.path.join(workdir, "generate-codex-skills.py")
        with open(generator_file, "wb") as handle:
            handle.write(generator)

        return replay_generator(generator_file, commands_dir, name, inner,
                                base_branch, upstream)
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def parse_upstream_values(text):
    """The single slug in an upstream-repo.txt body, or None.

    install.sh accepts the first non-comment field; the resolver has always
    required exactly one value line, which is what the shipped file contains.
    Keeping that rule means a malformed file degrades to "no historical slug",
    never to a guessed one.
    """
    values = [line.strip() for line in text.splitlines()
              if line.strip() and not line.lstrip().startswith("#")]
    return values[0] if len(values) == 1 else None


def upstream_repo_value():
    """Return the current tree's upstream slug, or None when unreadable.

    installer/upstream-repo.txt is the single source of truth (#887). A
    historical generator is replayed from a temp directory that holds only the
    .py file, so the value is passed through RIG_UPSTREAM_REPO instead.
    """
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        "upstream-repo.txt")
    try:
        with open(path, encoding="utf-8") as handle:
            return parse_upstream_values(handle.read())
    except OSError:
        return None


def tag_upstream_values(source_repo, tags):
    """Map each release tag to the slug installer/upstream-repo.txt had there.

    Issue #963 (legacy manifests). A baseline recorded before render values
    were recorded on the entry still carries the slug of the install that
    produced it. For a fork that retargeted after install, the tag the file was
    installed from is the only surviving copy of that value. Blob ids are
    resolved in one `cat-file --batch-check`, so the historical scan reads each
    distinct slug file once rather than once per tag.
    """
    if not tags:
        return {}
    revs = ["%s:installer/upstream-repo.txt" % tag for tag in tags]
    oids = object_ids(source_repo, revs)
    by_oid = {}
    values = {}
    for tag, oid in zip(tags, oids):
        if oid is None:
            continue
        if oid not in by_oid:
            blob = read_object(source_repo, oid)
            by_oid[oid] = parse_upstream_values(
                blob.decode("utf-8", "replace")
            ) if blob is not None else None
        if by_oid[oid] is not None:
            values[tag] = by_oid[oid]
    return values


def replay_generator_sources(generator_file, sources, name, inner, base_branch,
                             upstream=None, global_skills_dir=None):
    """Run one generator over an explicit source list and return an artifact."""
    output_dir = tempfile.mkdtemp(prefix=".rig-histbase-out.")
    try:
        try:
            # The historical generator alone has no sibling upstream-repo.txt
            # (issue #887). Supply the slug the install used so a converted
            # template's [UPSTREAM_REPO] renders exactly as the downstream
            # install did: the tag's own value when replaying history (#963),
            # otherwise the current tree's single source. Generators older
            # than the placeholder ignore the variable.
            env = dict(os.environ)
            rendered_upstream = upstream if upstream is not None else upstream_repo_value()
            if rendered_upstream:
                env["RIG_UPSTREAM_REPO"] = rendered_upstream
            command = [
                sys.executable, generator_file, "--output", output_dir,
                "--base-branch", base_branch or "[BASE_BRANCH]",
            ] + sources
            if global_skills_dir:
                command += ["--global-skills-source", global_skills_dir]
            proc = subprocess.run(
                command,
                capture_output=True,
                env=env,
                # A historical generator that hangs or reads stdin would
                # otherwise stall the upgrade, or eat the interactive
                # installer's input.
                stdin=subprocess.DEVNULL,
                timeout=60,
            )
        except (OSError, subprocess.TimeoutExpired):
            return None
        if proc.returncode != 0:
            return None
        produced = os.path.join(output_dir, name, inner)
        if not os.path.isfile(produced):
            return None
        with open(produced, "rb") as handle:
            return handle.read()
    finally:
        shutil.rmtree(output_dir, ignore_errors=True)


def replay_generator(generator_file, commands_dir, name, inner, base_branch,
                     upstream=None, global_skills_dir=None):
    """Run one generator over one command tree and return the named artifact."""
    sources = sorted(
        os.path.join(commands_dir, filename)
        for filename in os.listdir(commands_dir)
        if filename.endswith(".md")
    )
    if not sources and not global_skills_dir:
        return None
    return replay_generator_sources(
        generator_file, sources, name, inner, base_branch, upstream,
        global_skills_dir=global_skills_dir
    )


def generated_from_tree(args, generator_file, commands_dir, upstream=None,
                        base_branch=None):
    """Reproduce a generated skill artifact from on-disk generator + commands."""
    layer = getattr(args, "layer", "project")
    name, inner = skill_command_name(args.rel, layer)
    if layer == "codex-global":
        skills_dir = os.path.join(args.source_repo, GLOBAL_SKILLS_DIR)
        if not os.path.isdir(commands_dir) or not os.path.isdir(skills_dir):
            return None
        if not os.path.isfile(os.path.join(commands_dir, "%s.md" % name)) \
                and not os.path.isfile(os.path.join(skills_dir, "%s.md" % name)):
            return None
        sources = sorted(
            os.path.join(commands_dir, filename)
            for filename in os.listdir(commands_dir)
            if filename.endswith(".md")
        )
        return replay_generator_sources(
            generator_file, sources, name, inner, "main", upstream,
            global_skills_dir=skills_dir,
        )
    if not os.path.isfile(os.path.join(commands_dir, "%s.md" % name)):
        return None
    return replay_generator(
        generator_file, commands_dir, name, inner,
        base_branch or args.base_branch, upstream
    )


def worktree_candidate(args, generated):
    """The installer's own checked-out template, as a base candidate.

    Tried before any tag, for two reasons. It is the single most likely base
    in practice -- a file installed at version N whose template has not
    changed since is still customized relative to N -- and resolving it needs
    no tags at all, so convergence keeps working in a shallow clone.

    It is exactly as safe as a tag candidate: the content still has to hash to
    the manifest's recorded baseline before it is accepted.
    """
    layer = getattr(args, "layer", "project")
    if generated:
        if layer == "claude-global":
            name, inner = skill_command_name(args.rel, layer)
            if inner != "SKILL.md":
                return None
            path = os.path.join(args.source_repo, GLOBAL_SKILLS_DIR,
                                "%s.md" % name)
            if not os.path.isfile(path) or os.path.islink(path):
                return None
            try:
                with open(path, "rb") as handle:
                    return claude_global_skill(handle.read(), name)
            except OSError:
                return None
        generator = os.path.join(args.source_repo, GENERATOR_PATH)
        if layer == "codex-global":
            commands = os.path.join(args.source_repo, GLOBAL_COMMANDS_DIR)
        else:
            commands = os.path.join(args.source_repo, COMMANDS_DIR)
        if not os.path.isfile(generator) or not os.path.isdir(commands):
            return None
        recorded = recorded_render_values(args)
        return generated_from_tree(
            args, generator, commands,
            recorded.get("upstream_repo"), recorded.get("base_branch")
        )

    template = template_path_for(args.rel, layer)
    if template is None:
        return None
    path = os.path.join(args.source_repo, template)
    if not os.path.isfile(path) or os.path.islink(path):
        return None
    try:
        with open(path, "rb") as handle:
            return handle.read()
    except OSError:
        return None


def candidate_contents(args, candidates, generated, seen_commands,
                       tag_upstreams=None):
    """Yield (tag, raw-bytes-or-None) for each candidate, skipping repeats.

    Deduplication is what keeps this affordable. A template that never changed
    across 37 releases is read and rendered once, not 37 times; a generated
    skill is replayed once per distinct (generator, command-tree) pair rather
    than once per tag. Tags whose revision was already tried are skipped
    entirely, so `tags_scanned` reports distinct tag revisions examined — the
    number that actually reflects the historical search.

    The historical upstream slug joins the dedup key (#963): an unchanged
    template that was installed under two different slugs must still be tried
    under both, or a retargeted fork's baseline is unprovable.
    """
    tag_upstreams = tag_upstreams or {}
    layer = getattr(args, "layer", "project")
    if generated:
        recorded = recorded_render_values(args)
        seen = set()
        if layer == "claude-global":
            name, inner = skill_command_name(args.rel, layer)
            if inner != "SKILL.md":
                return
            template = "%s/%s.md" % (GLOBAL_SKILLS_DIR, name)
            oids = object_ids(
                args.source_repo,
                ["%s:%s" % (tag, template) for tag in candidates],
            )
            for tag, oid in zip(candidates, oids):
                key = (oid, tag_upstreams.get(tag))
                if oid is None or key in seen:
                    continue
                seen.add(key)
                raw = read_object(args.source_repo, oid)
                rendered = claude_global_skill(raw, name)
                if rendered is None:
                    continue
                seen_commands.append(tag)
                yield tag, rendered
            return
        if layer == "codex-global":
            for tag in candidates:
                generator = tree_id(args.source_repo, tag, GENERATOR_PATH)
                commands = tree_id(args.source_repo, tag, GLOBAL_COMMANDS_DIR)
                skills = tree_id(args.source_repo, tag, GLOBAL_SKILLS_DIR)
                key = (generator, commands, skills, tag_upstreams.get(tag))
                if generator is None or key in seen:
                    continue
                seen.add(key)
                yield tag, generated_candidate(
                    args.source_repo, tag, args.rel, "main",
                    seen_commands, tag_upstreams.get(tag),
                    layer="codex-global",
                )
            return
        for tag in candidates:
            generator = tree_id(args.source_repo, tag, GENERATOR_PATH)
            commands = tree_id(args.source_repo, tag, COMMANDS_DIR)
            if generator is None or commands is None:
                continue
            bases = [recorded.get("base_branch", args.base_branch)]
            if "base_branch" not in recorded:
                command = show(args.source_repo, tag, "%s/%s.md" % (
                    COMMANDS_DIR, skill_command_name(args.rel, layer)[0]))
                bases.extend(legacy_base_candidates(args, command))
            for base in dict.fromkeys(bases):
                key = (generator, commands, tag_upstreams.get(tag), base)
                if key in seen:
                    continue
                seen.add(key)
                yield tag, generated_candidate(
                    args.source_repo, tag, args.rel, base,
                    seen_commands, tag_upstreams.get(tag)
                )
        return

    template = template_path_for(args.rel, layer)
    if template is None:
        return
    oids = object_ids(
        args.source_repo, ["%s:%s" % (tag, template) for tag in candidates]
    )
    seen = set()
    for tag, oid in zip(candidates, oids):
        key = (oid, tag_upstreams.get(tag))
        if oid is None or key in seen:
            continue
        seen.add(key)
        yield tag, read_object(args.source_repo, oid)


# ── resolution ────────────────────────────────────────────────────────────────

def recorded_render_values(args):
    """The substitution values the manifest recorded with the baseline.

    Issue #963. Older manifests have no such field; an empty dict leaves the
    resolver on the pre-existing behaviour. Only known keys are accepted so a
    hand-edited manifest cannot inject arbitrary replacement text.
    """
    doc = getattr(args, "recorded_render", None)
    if not isinstance(doc, dict):
        return {}
    return {
        key: doc[key]
        for key in ("base_branch", "project_name", "upstream_repo")
        if isinstance(doc.get(key), str)
    }


def legacy_base_candidates(args, raw=None):
    """Bounded guesses for a pre-render-metadata base branch (#1014).

    The release template does not record a project's old --base-branch value.
    Its documented default was main; an unchanged placeholder-bearing line in
    the customized file can reveal another value. Neither is trusted until the
    complete rendered bytes match the manifest's SHA256.
    """
    if ("base" not in (args.render_modes or "").split() or
            "base_branch" in recorded_render_values(args)):
        return []
    candidates = ["main"]
    if raw is None or not args.current:
        return candidates
    try:
        # A customized file is untrusted input. Keep inference work bounded;
        # the historical default remains available when the file is too large.
        if len(raw) > 1048576 or os.path.getsize(args.current) > 1048576:
            return candidates
        with open(args.current, encoding="utf-8", newline="") as handle:
            current_lines = handle.read().splitlines()
        template_lines = raw.decode("utf-8").splitlines()
    except (OSError, UnicodeError):
        return candidates
    comparisons = 0
    for line in template_lines:
        if line.count("[BASE_BRANCH]") != 1 or len(line) > 512:
            continue
        prefix, suffix = line.split("[BASE_BRANCH]")
        pattern = re.compile(r"^" + re.escape(prefix) +
                             r"([A-Za-z0-9._/-]{1,128})" +
                             re.escape(suffix) + r"$")
        for current_line in current_lines:
            comparisons += 1
            if comparisons > LEGACY_MAX_LINE_COMPARISONS:
                # No candidate is trusted without the manifest hash. A large
                # ambiguous file can refuse convergence rather than consume
                # unbounded time trying to infer its former branch.
                return candidates
            if len(current_line) > 640:
                continue
            match = pattern.fullmatch(current_line)
            if match and match.group(1) not in candidates:
                value = match.group(1)
                rc, _ = git(args.repo_root, "check-ref-format", "refs/heads/" + value)
                if rc == 0:
                    candidates.append(value)
                    if len(candidates) >= 32:
                        return candidates
    return candidates


def render_value_sets(args, alternate_upstream=None, alternate_bases=()):
    """The value sets a baseline could have been rendered with, in order.

    Today's project values first (the common case), then the values recorded
    on the manifest entry, then one historical upstream slug when the caller
    is testing a template from a release. Every set still has to hash to the
    recorded baseline, so extra sets widen proof without weakening it.
    """
    current_upstream = upstream_repo_value()
    current = (args.repo_root, args.base_branch, args.project_name,
               current_upstream)
    recorded = recorded_render_values(args)
    seen = set()

    def first(values):
        if values in seen:
            return False
        seen.add(values)
        return True

    if first(current):
        yield current
    if recorded:
        alternate = (
            args.repo_root,
            recorded.get("base_branch", args.base_branch),
            recorded.get("project_name", args.project_name),
            recorded.get("upstream_repo", current_upstream),
        )
        if first(alternate):
            yield alternate
    if alternate_upstream is not None:
        historical = (args.repo_root, args.base_branch, args.project_name,
                      alternate_upstream)
        if first(historical):
            yield historical
    for base in alternate_bases:
        for upstream in (current_upstream, alternate_upstream):
            if upstream is None:
                continue
            historical = (args.repo_root, base, args.project_name, upstream)
            if first(historical):
                yield historical


def render_mode_sets(args):
    """The substitution-mode sets to try for one baseline, in order.

    The mode-restricted policy install.sh passes describes the path *today*.
    A retired or renamed old path has no current template (#971), and its
    baseline was rendered by an older installer that may have substituted
    placeholders the current policy no longer assigns to that path. For those
    paths -- and only those, which the caller marks with `--retired-path` --
    the legacy unrestricted rendering is tried as a *second* attempt after the
    current policy fails. Keeping it second means a proof the current policy
    can produce always wins, and a current path never widens: that is what
    #963 fixed. Widening is safe for a retired path because there is no
    current template there, so no rendered upstream document can be written
    from it.

    `None` means unrestricted; `""` means verbatim (raw bytes only).
    """
    current = getattr(args, "render_modes", None)
    if not getattr(args, "retired_path", False) or current is None:
        return [current]
    return [current, None]


def matches(args, raw, alternate_upstream=None):
    """The rendering of `raw` that equals the recorded baseline, or None."""
    if raw is None:
        return None
    for values in render_value_sets(
        args, alternate_upstream, legacy_base_candidates(args, raw)
    ):
        for modes in render_mode_sets(args):
            for rendered in renderings(raw, values, modes):
                if sha256(rendered) == args.recorded_hash:
                    return rendered
    return None


def installed_version_tag(tags, version):
    """The release tag matching `version`, or None when it is not a release.

    Accepts "1.31.1" and "v1.31.1". A version with no tag (a dev checkout, a
    typo, an un-fetched release) must not silently anchor to a different
    release, so callers fall back to the content-addressed scan instead.
    """
    want = (version or "").strip()
    if not want:
        return None
    tag = want if want.startswith("v") else "v" + want
    return tag if tag in tags else None


def _line_distance(left, right):
    """Cheap line-level distance between two rendered candidates.

    Only used to pick which rendering of one template best matches the file
    on disk; a handful of candidates at most, never a full merge.
    """
    if left == right:
        return 0
    left_lines = left.splitlines()
    right_lines = right.splitlines()
    matcher = difflib.SequenceMatcher(None, left_lines, right_lines, autojunk=False)
    return sum(
        (i2 - i1) + (j2 - j1)
        for tag, i1, i2, j1, j2 in matcher.get_opcodes()
        if tag != "equal"
    )


def select_rendering(args, raw):
    """The rendering of `raw` closest to the file being upgraded.

    A template is installed post-substitution, so a raw base with [BASE_BRANCH]
    still in it would show a phantom difference against every real file.
    `renderings()` yields the plausible forms; when the caller supplies the
    current path, the one that most closely resembles it wins. Without a
    current file (a resolver-only invocation), the fully substituted form is
    the best guess because that is what the installer writes.
    """
    candidates = []
    seen = set()
    for values in render_value_sets(args):
        for modes in render_mode_sets(args):
            for rendered in renderings(raw, values, modes):
                if rendered not in seen:
                    seen.add(rendered)
                    candidates.append(rendered)
    if not candidates:
        candidates = [raw]
    if args.current:
        try:
            with open(args.current, encoding="utf-8", newline="") as handle:
                current_text = handle.read()
        except OSError:
            current_text = None
    else:
        current_text = None
    if current_text is not None:
        return min(
            candidates,
            key=lambda rendered: _line_distance(
                rendered.decode("utf-8", "replace"), current_text
            ),
        )
    return candidates[-1]


def version_anchored_base(args):
    """The template at (or nearest below) the version installed before upgrade.

    Issue #930. A rename carry-forward merges an old artifact into its
    successor. The manifest's recorded hash may describe a baseline several
    releases older than the content on disk (the generated Codex skills on a
    real 1.31.1 install still recorded 1.27.1), so a hash match produces a
    four-version-old base and every intervening rename becomes an add/add
    conflict resolved `ours`. Anchoring to the version the run started from --
    walking back only when the old path no longer exists at that release --
    yields the shape the old file actually descends from, so a rename-only
    difference is applied from the incoming template.

    This base is *ancestry*, not a hash proof: the caller already established
    that the old file is a genuine customization by other means. Deliberately
    ignore `--recorded-hash` here; honoring it is the stale-base bug.
    """
    try:
        tags = release_tags(args.source_repo)
    except Refusal:
        # No usable tag history means no ancestry base. Fall back to the
        # content-addressed scan (which may still resolve via the worktree)
        # instead of turning a resolver limitation into a hard refusal.
        return None
    anchor = installed_version_tag(tags, args.installed_version)
    if anchor is None:
        return None
    anchor_key = version_key(anchor)
    candidates = [tag for tag in tags if version_key(tag) <= anchor_key]
    if args.max_tags and args.max_tags > 0:
        candidates = candidates[: args.max_tags]

    generated = is_generated_skill(args.rel, args.layer)
    seen_commands = []
    scanned = 0
    tag_upstreams = tag_upstream_values(args.source_repo, candidates)
    for tag, raw in candidate_contents(
        args, candidates, generated, seen_commands, tag_upstreams
    ):
        scanned += 1
        if raw is None:
            continue
        return tag, select_rendering(args, raw), scanned, "installed-version"
    return None


def content_addressed_base(args, generated):
    """The base proven by the manifest's recorded hash, or raise Refusal."""
    scanned = 0
    seen_template = False
    # Tags at which the canonical Claude command existed, for generated skills.
    seen_commands = []

    # The checked-out template first: most likely base, and needs no tags.
    worktree_raw = worktree_candidate(args, generated)
    if worktree_raw is not None:
        seen_template = True
        rendered = matches(args, worktree_raw)
        if rendered is not None:
            return "worktree", rendered, scanned, "worktree"

    try:
        tags = release_tags(args.source_repo)
    except Refusal:
        # No tags is only fatal if the worktree candidate did not already
        # settle it. Re-raise with the template context we now have.
        if seen_template:
            raise Refusal(
                "no release tags, and the current template does not reproduce "
                "the recorded baseline for %s" % args.rel,
                repair_guidance=(
                    "Fetch tags in the installer source (git fetch --tags) so "
                    "historical template revisions become reachable, then "
                    "re-run the upgrade."
                ),
                tags_scanned=scanned,
            )
        raise

    candidates = ordered_candidates(tags, args.hint_revision)
    if args.max_tags and args.max_tags > 0:
        candidates = candidates[: args.max_tags]

    tag_upstreams = tag_upstream_values(args.source_repo, candidates)
    # #963: which placeholders could explain a baseline that no candidate
    # reproduces. Only meaningful when the manifest predates render recording.
    # A file that documents a placeholder but never substitutes it must not
    # claim that placeholder as the cause (rig-self-upgrade.md documents [BASE_BRANCH]
    # and [REPO_ROOT] but only receives [UPSTREAM_REPO]).
    modes = getattr(args, "render_modes", None)
    if modes is None:
        wanted = {"[BASE_BRANCH]", "[UPSTREAM_REPO]"}
    else:
        active = set(modes.split())
        wanted = set()
        if "base" in active:
            wanted.add("[BASE_BRANCH]")
        if "upstream" in active:
            wanted.add("[UPSTREAM_REPO]")
    generated_command = None
    if generated and args.layer == "project":
        generated_command = "%s/%s.md" % (
            COMMANDS_DIR, skill_command_name(args.rel, args.layer)[0]
        )
    saw_placeholders = set()
    for tag, raw in candidate_contents(
        args, candidates, generated, seen_commands, tag_upstreams
    ):
        scanned += 1
        if raw is None:
            continue
        seen_template = True
        if not generated:
            for placeholder in wanted:
                if placeholder.encode("utf-8") in raw:
                    saw_placeholders.add(placeholder)
        elif not recorded_render_values(args) and generated_command:
            source_command = show(args.source_repo, tag, generated_command)
            if source_command is not None:
                for placeholder in wanted:
                    if placeholder.encode("utf-8") in source_command:
                        saw_placeholders.add(placeholder)
        rendered = matches(args, raw, tag_upstreams.get(tag))
        if rendered is not None:
            return tag, rendered, scanned, "recorded-baseline"

    if generated and not seen_commands:
        skill_name = skill_command_name(args.rel, args.layer)[0]
        if args.layer == "project":
            raise Refusal(
                "generated skill '%s' has no canonical Claude command at any "
                "revision" % skill_name,
                repair_guidance=(
                    "The skill was generated from a command that exists at no "
                    "released revision. Regenerate skills with "
                    "installer/generate-codex-skills.py instead of merging."
                ),
                tags_scanned=scanned,
            )
        raise Refusal(
            "generated global skill '%s' has no template or source command at "
            "any revision" % skill_name,
            repair_guidance=(
                "The global skill was generated from a template that exists "
                "at no released revision. Restore it from .rig-backup/ and "
                "accept the incoming template, or resolve it manually."
            ),
            tags_scanned=scanned,
        )
    if not seen_template:
        raise Refusal(
            "no historical template exists for %s in the installer source" % args.rel,
            repair_guidance=(
                "This path has no template of record (it may be generated at "
                "install time, or retired). Resolve it manually rather than "
                "merging against a guessed base."
            ),
            tags_scanned=scanned,
        )
    if saw_placeholders and not recorded_render_values(args):
        # #963: name the cause instead of the generic "no trusted base". A
        # base-branch or upstream-repo change after install is the common
        # reason a legacy manifest's baseline stops matching; without the
        # recorded value there is nothing safe left to try.
        names = " and ".join(sorted(saw_placeholders))
        raise Refusal(
            "the recorded baseline for %s was rendered with an earlier %s "
            "value that this manifest does not record" % (args.rel, names),
            repair_guidance=(
                "the base branch or installer/upstream-repo.txt changed after "
                "this baseline was recorded. The file is preserved; accept the "
                "incoming template or merge manually. Upgrades that record "
                "render values converge without this step."
            ),
            tags_scanned=scanned,
            recorded_hash=args.recorded_hash,
            placeholders=sorted(saw_placeholders),
        )
    raise Refusal(
        "no historical revision reproduces the recorded baseline for %s" % args.rel,
        repair_guidance=(
            "The manifest baseline does not match any released template "
            "revision, so no base can be proven. Restore the file from "
            ".rig-backup/ and accept the incoming template, or resolve the "
            "differences manually."
        ),
        tags_scanned=scanned,
        recorded_hash=args.recorded_hash,
    )


def current_text(args):
    """The file being upgraded, when the caller supplied and it is readable."""
    if not args.current:
        return None
    try:
        with open(args.current, encoding="utf-8", newline="") as handle:
            return handle.read()
    except OSError:
        return None


def resolve(args):
    """Choose the historical base nearest to the file on disk (#930, #942).

    Two bases can be available for the same artifact:

    - the installed-version shape (#930), which is correct when the file was
      rebaselined by the upgrade that installed that version;
    - the recorded-baseline shape, which is correct when the file was
      preserved (interactive skip/EOF, a refused convergence, or an upgrade
      run by a pre-#920 installer) and therefore still descends from an older
      manifest baseline.

    Comparing both against the current file picks the nearer one instead of
    guessing which lifecycle produced it. Without a readable current file the
    comparison is undefined, so the installed-version base keeps the #930
    precedence. A tie also keeps it: that base is the safer default when the
    file fits both shapes equally well.

    Returns (tag, content, scanned, source, detail). `source` is
    "installed-version", "recorded-baseline", "worktree", or "nearest".
    """
    require_git_source(args.source_repo)
    require_safe_rel(args.rel)

    generated = is_generated_skill(args.rel, args.layer)
    if generated:
        # Raises Refusal early for a structurally unusable skill path, before
        # anything is scanned.
        skill_command_name(args.rel, args.layer)

    anchored = version_anchored_base(args) if args.installed_version else None

    recorded = None
    recorded_refusal = None
    try:
        recorded = content_addressed_base(args, generated)
    except Refusal as refusal:
        recorded_refusal = refusal

    if anchored is not None and recorded is not None:
        if anchored[0] == recorded[0] and anchored[1] == recorded[1]:
            # Both pointers describe the same bytes; there is nothing to choose.
            return anchored + ({},)
        on_disk = current_text(args)
        if on_disk is None:
            return anchored + ({},)
        anchored_distance = _line_distance(
            anchored[1].decode("utf-8", "replace"), on_disk
        )
        recorded_distance = _line_distance(
            recorded[1].decode("utf-8", "replace"), on_disk
        )
        chosen = anchored if anchored_distance <= recorded_distance else recorded
        detail = {
            "base_candidates": {
                "installed-version": {
                    "tag": anchored[0],
                    "distance": anchored_distance,
                },
                "recorded-baseline": {
                    "tag": recorded[0],
                    "distance": recorded_distance,
                },
            }
        }
        return chosen[0], chosen[1], anchored[2] + recorded[2], "nearest", detail
    if anchored is not None:
        return anchored + ({},)
    if recorded is not None:
        return recorded + ({},)
    # Neither base exists. Preserve the recorded-hash refusal: it is the one
    # that names the manifest baseline the user can act on.
    raise recorded_refusal or Refusal(
        "no historical base could be resolved for %s" % args.rel
    )


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source-repo", required=True)
    parser.add_argument("--rel", required=True)
    parser.add_argument("--recorded-hash", required=True)
    parser.add_argument("--hint-revision")
    parser.add_argument("--installed-version")
    parser.add_argument("--current")
    parser.add_argument("--repo-root")
    parser.add_argument("--base-branch")
    parser.add_argument("--project-name")
    parser.add_argument(
        "--layer",
        choices=LAYERS,
        default="project",
        help=(
            "manifest layer being resolved: project, claude-global, or "
            "codex-global. Global layers map to templates/global and replay "
            "the global skill generators; default project preserves the "
            "project-template behavior."
        ),
    )
    parser.add_argument(
        "--recorded-render",
        help=(
            "JSON object of the substitution values recorded with the "
            "manifest baseline (base_branch/project_name/upstream_repo). "
            "Issue #963: lets a baseline recorded before a base-branch or "
            "upstream-slug change still be reproduced."
        ),
    )
    parser.add_argument(
        "--render-modes",
        default=None,
        help=(
            "Space-separated placeholder modes this path actually substitutes "
            "(repo_root, base, name, upstream), from "
            "project_template_placeholders() in install.sh. Omitted preserves "
            "the historical all-placeholders behaviour; empty means the file "
            "is copied verbatim."
        ),
    )
    parser.add_argument("--output")
    parser.add_argument(
        "--retired-path",
        action="store_true",
        help=(
            "mark that the installed path has no current template (it was "
            "retired or renamed). Only valid for such a path: after the "
            "mode-restricted attempt fails, the resolver retries with the "
            "legacy unrestricted rendering (#971). Passing this for a path "
            "Rig still ships would weaken the #963 guarantee."
        ),
    )
    parser.add_argument("--max-tags", type=int, default=0)
    args = parser.parse_args()
    if args.recorded_render:
        try:
            parsed = json.loads(args.recorded_render)
        except ValueError:
            parsed = None
        args.recorded_render = parsed if isinstance(parsed, dict) else None
    else:
        args.recorded_render = None

    if not re.fullmatch(r"[0-9a-f]{64}", args.recorded_hash or ""):
        print(json.dumps({
            "ok": False,
            "reason": "recorded hash is not a SHA256 hex digest",
            "rel": args.rel,
        }, separators=(",", ":")))
        return 1

    try:
        tag, content, scanned, source, detail = resolve(args)
    except Refusal as refusal:
        doc = {"ok": False, "rel": args.rel, "reason": refusal.reason}
        doc.update(refusal.extra)
        print(json.dumps(doc, separators=(",", ":")))
        return 1
    except OSError as exc:
        print(json.dumps({
            "ok": False, "rel": args.rel, "reason": str(exc),
        }, separators=(",", ":")))
        return 2

    if args.output:
        # Writing the base is as much part of the contract as resolving it: a
        # bare traceback here would print no JSON at all and exit 1, the code
        # reserved for "refused". The caller sends stderr to /dev/null, so it
        # would see a refusal it cannot explain.
        try:
            directory = os.path.dirname(os.path.abspath(args.output)) or "."
            fd, temporary = tempfile.mkstemp(dir=directory, prefix=".rig-histbase.")
            try:
                with os.fdopen(fd, "wb") as handle:
                    handle.write(content)
                os.replace(temporary, args.output)
            finally:
                if os.path.exists(temporary):
                    os.unlink(temporary)
        except OSError as exc:
            print(json.dumps({
                "ok": False, "rel": args.rel,
                "reason": "could not write the resolved base: %s" % exc,
            }, separators=(",", ":")))
            return 2

    doc = {
        "ok": True,
        "rel": args.rel,
        "base_tag": tag,
        "base_source": source,
        "tags_scanned": scanned,
        "generated": is_generated_skill(args.rel, args.layer),
    }
    doc.update(detail or {})
    print(json.dumps(doc, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())

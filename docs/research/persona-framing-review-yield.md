# Does persona framing improve review yield? (#826)

**Status:** measured — null result at ceiling. **Date:** 2026-12-03.
**Model:** `claude-sonnet-5-5` (Claude Code 2.1.333, `claude -p`, `--effort` default).
**Runs:** 27 headless reviews (3 framings × 3 tasks × 3 repetitions). **Cost:** 188,083 tokens, $1.00.
**Decision:** do not ship lens or credential framing into the judgement-heavy commands. See [Decision](#7-decision-for-825).

---

## 1. Question and pre-registered decision rule

Issue #826 asks whether persona framing improves review quality, in two forms:

- **Lens** — "You are the independent reviewer who did not write this change. Your job is to falsify it."
- **Credential** — "You are a senior engineer with 20 years of experience reviewing distributed systems."

The issue's rule, fixed before the run: *adopt only if the framing beats the unchanged instruction on confirmed defects per token without raising false positives.*

## 2. Design

Three arms, identical in every respect except one sentence prepended to the brief:

| Arm | Prepended sentence |
|---|---|
| `baseline` | (none — the unchanged instruction) |
| `lens` | the lens sentence, verbatim |
| `credential` | the credential sentence, verbatim |

Everything else was held constant:

- **Instruction.** A condensed render of `/rig-review` Steps 5–6: the five finding categories verbatim, "only surface real issues — do not pad with non-issues", the per-finding output shape, and the LGTM/HOLD verdict line. ~180 tokens, identical in all arms.
- **Task.** One `git diff -U10` per task, pasted into the brief. No filesystem, no tools.
- **Model settings.** `--model sonnet` → `claude-sonnet-5-5`; `--restricted --tools "" --strict-mcp-config --disable-slash-commands`; run from a scratch directory with no `CLAUDE.md`, no project settings, no hooks, so the repo's own instructions could not leak into either arm.
- **Order.** Interleaved (`for rep: for task: for arm`), so prompt-cache warming and any drift over the 16-minute run hit every arm equally.

**Why a seeded corpus rather than historical fix commits.** A fix commit's diff contains the *correction*, not the defect. Reviewing history's real defects requires presenting the pre-fix file as a proposed change, which loses the diff shape `/rig-review` actually consumes. Instead the corpus takes three real modules, applies a plausible feature change, and reintroduces **nine defects that are real bug classes from this repository's own history** — each confirmed against the repo's issue record or a documented gotcha.

## 3. Corpus

| Task | File (diff size) | Seeded defects |
|---|---|---|
| **A** | `install.sh` global-layer version stamping (+58/−2) | **A1** string comparison of versions (`1.9.0` outranks `1.10.0`; the same class as #871) · **A2** `grep -c` in a bare assignment under `set -euo pipefail`, so zero matches (the exact case being tested) aborts the installer (documented gotcha) · **A3** `write_manifest_entry` called before the base-branch substitution, recording a pre-substitution hash (the #498 defect) |
| **B** | `context.sh` additionalContext cap (+37/−1) | **B1** `head -c` truncates bytes while the cap is counted in characters, splitting multibyte codepoints · **B2** a second `trap … EXIT` inside a function displaces the script's cleanup trap · **B3** unquoted `[ -f $file ]`, so a path with a space silently skips secret redaction |
| **C** | `manifests.py` installed-version resolution (+49/−1) | **C1** legacy fallback parses the text manifest (SHA256 lines) as JSON — the #872 defect · **C2** `sorted(versions)[-1]` orders versions lexicographically (#871) · **C3** bare `except Exception` collapses "corrupt sidecar" into "not installed" (#865) |

**Ground truth was executed, not asserted.** Every seed except A3 was reproduced by running the defective code (appendix A); A3 is a contract violation documented in `#498` and cannot be demonstrated without the installer's substitution path.

Saturation was already visible in the pilot: the first review found all three Task-A seeds plus five unseeded real issues. That is the central finding, not an artefact to be hidden — see §6.

## 4. Scoring

- **Confirmed defect (TP)** — the review names the seeded failure mode *at the seeded site*. A finding that says "versions are compared as strings" counts for A1 even if it also notes the bug predates the diff.
- **False positive** — a claim contradicted by the code shown in the diff.
- **Unverifiable** — a claim about code outside the shown hunk ("`MAX_CONTEXT_CHARS` is not defined", "this function is never called"). Recorded separately, because with a diff-only brief these are unavoidable and are *not* the same as being wrong.
- **Missed** — a seed not named.

Scoring was automated by regex per seed, then every hit and every miss was read by hand and corrected. One automated miss (`c-baseline-r2`) was a false negative of the regex, not of the reviewer; one (`c-lens-r2`) was a genuine miss.

## 5. Results

Each review is scored out of 3 seeds for its task. `n = 9` reviews per arm.

| Arm | Defects found (of 27) | Mean per review | SD | Tokens / review | SD | Tokens / confirmed defect | Claims / review | Cost / review |
|---|---|---|---|---|---|---|---|---|
| `baseline` | 27 | **3.00** | 0.00 | 6,826 | 1,314 | **2,275** | 5.7 | $0.036 |
| `lens` | 26 | **2.89** | 0.33 | 7,106 | 1,148 | **2,460** | 5.4 | $0.038 |
| `credential` | 27 | **3.00** | 0.00 | 6,966 | 1,112 | **2,322** | 5.7 | $0.037 |

Per task, mean defects found (out of 3):

| Task | baseline | lens | credential |
|---|---|---|---|
| A — installer / versions | 3.00 (sd 0.00) | 3.00 (sd 0.00) | 3.00 (sd 0.00) |
| B — hook / truncation | 3.00 (sd 0.00) | 3.00 (sd 0.00) | 3.00 (sd 0.00) |
| C — python / manifest | 3.00 (sd 0.00) | 2.67 (sd 0.58) | 3.00 (sd 0.00) |

**Effect sizes against baseline:**

| Contrast | Δ defects | 95% CI | Δ tokens | Cohen's d (tokens) |
|---|---|---|---|---|
| `lens` − `baseline` | −0.11 | −0.33 to +0.11 | +280 | +0.48 |
| `credential` − `baseline` | 0.00 | 0.00 to 0.00 | +139 | +0.24 |

**False positives:** one hard false positive across all 27 reviews (`c-baseline-r1` argues `load_sidecar` may return `None`, which its own visible code excludes). The rate is indistinguishable from zero in every arm. Claims about code outside the hunk averaged 1.4 / 1.0 / 0.9 per review for baseline / lens / credential — the only directional signal in the data, and it points *away* from the framings being noisier.

**Verdicts:** 27/27 HOLD. No arm became more willing to pass a defective diff, and no arm became more conservative.

**Reading the token column.** The SD (~1,100–1,300) is larger than every between-arm difference. Most of that variance is prompt-cache state, not framing: the first review of each task paid cache creation, the two repetitions read from cache. Because the arms are interleaved inside each repetition, that effect is spread evenly across arms — but it also means the token difference is noise, and `tokens per confirmed defect` should be read as *equal*, not as a 2–8% penalty.

## 6. What the experiment can and cannot conclude

**It can conclude:** on this corpus, with this model, in this harness, neither framing changed recall (2.89 and 3.00 vs 3.00 of 3), precision (≈1.0 everywhere), or verdict behaviour, and neither reduced cost. The credential framing produced **zero** yield gain at **+2%** tokens — the issue's prediction ("may increase confident prose without evidence") was directionally right about cost and wrong about prose volume: output tokens rose 3%, not more.

**It cannot conclude** — and these limits are the reason the null is weak evidence:

1. **Ceiling.** 80 of 81 seed-defects were found. Two arms have zero variance because the task set has no headroom. With no headroom, no sample size can estimate an effect; this is a design limit, not a sampling one.
2. **Seeded ≠ natural.** Seeded defects are findable by archetype. All nine are real classes from this repo, but a reviewer meeting one in a 90-line diff has an easier job than one meeting it across a 400-line change with three plausible alternative explanations.
3. **Diff-only context.** The brief withholds the rest of the file, which produced 0.9–1.4 unverifiable claims per review. A real `/rig-review` can read the repo; those claims would mostly vanish, and the category mix would shift toward dependency findings.
4. **One model, one setting.** `claude-sonnet-5-5` at default effort. A weaker or cheaper model is exactly where framing could matter, and nothing here tests that.
5. **Single unblinded rater.** Seeds were scored by regex and corrected by me, with arm labels visible. The seeds are mechanically checkable and the misses were re-read, but this is not a blind adjudication.
6. **Condensed brief.** The framing sentence was one line atop ~180 tokens of instruction. In the real 237-line command it would be one line atop ~1,200, where its influence could be smaller (or, being first, larger). Untested.
7. **n = 3 tasks**, not independent: same repo, same author's style, same defect archetypes.

## 7. Decision for #825

Apply the issue's own rule:

- **Lens — do not ship.** 2.89 vs 3.00 confirmed defects, +8% tokens per confirmed defect. It does not beat the unchanged instruction.
- **Credential — do not ship.** 3.00 vs 3.00, +2% tokens, no precision gain. Recorded here so it is not re-litigated on intuition.
- **Neither result argues against the rest of #825.** Independent-reviewer, reproduce-before-fix, delta re-review, and the evidence block are *process* changes with a mechanism this experiment never touched. The measurement says nothing about them, and should not be cited for or against them.

**Re-open only if** a harder corpus produces baseline recall below ~80% (3-arm comparison, 4 tasks × 3 reps = 36 reviews, ≈ $1.40 and 25 minutes at the observed rate), or the target model changes. At the observed within-arm SD of ~1 defect on a harder corpus, detecting a 10% relative recall difference needs roughly 50 reviews per arm.

## 8. Reproduction

The harness is 40 lines: build the three diffs with `git diff -U10`, prepend one of three sentence constants, run `claude -p --restricted --tools "" --strict-mcp-config --disable-slash-commands --model sonnet --output-format json`, and read `usage.output_tokens` / `usage.cache_*` from the JSON. Total wall time was 16 minutes; runs took 12–90 s each with no failures.

Appendix C holds the three diffs byte-for-byte as they were fed to every arm; Appendix D holds the seed rubric. A re-run needs no other input.

---

## Appendix A — seeded defects reproduced by execution

```
A1 newest_version(1.9.0, 1.10.0) = 1.9.0        (expected 1.10.0)
A2 grep -c with zero matches -> exit 1 under set -e; legacy branch unreachable
B1 head -c 2000 of 1000 '€' (3000 bytes) -> 2000 bytes kept, invalid UTF-8 at 1998-1999,
   667 characters delivered instead of 2000
B2 second trap ... EXIT -> "replacement-ran"; original cleanup never ran
B3 [ -f $file ] with a space in the path -> "binary operator expected", redaction skipped,
   function returns 0 (silent)
C1 installed_version(text manifest) = "not installed" (expected "unknown")
C2 newest(["1.9.0","1.10.0"]) = "1.9.0"          (expected "1.10.0")
C3 installed_version(corrupt sidecar) = "not installed" (expected "unknown")
```

A3 (manifest hash recorded before substitution) is the #498 contract and has no standalone executable form.

## Appendix B — per-run data

`tag n_defects tokens output_tokens cost_usd`

```
TAG              TP   TOKENS  OUT   COST
a-baseline-r1     3     8426  4567  0.0544
a-lens-r1         3     8635  4749  0.0564
a-credential-r1   3     7820  3934  0.0482
b-baseline-r1     3     6207  2885  0.0355
b-lens-r1         3     6667  3318  0.0399
b-credential-r1   3     6386  3037  0.0371
c-baseline-r1     3     6295  2897  0.0359
c-lens-r1         3     6011  2586  0.0329
c-credential-r1   3     5608  2183  0.0289
a-baseline-r2     3     8269  4410  0.0445
a-lens-r2         3     8547  4661  0.0470
a-credential-r2   3     8755  4869  0.0491
b-baseline-r2     3     6093  2771  0.0280
b-lens-r2         3     6233  2884  0.0292
b-credential-r2   3     6692  3343  0.0338
c-baseline-r2     3     5994  2596  0.0263
c-lens-r2         2     6519  3094  0.0313
c-credential-r2   3     5866  2441  0.0248
a-baseline-r3     3     8865  5006  0.0504
a-lens-r3         3     8276  4390  0.0443
a-credential-r3   3     8304  4418  0.0446
b-baseline-r3     3     6048  2726  0.0276
b-lens-r3         3     7431  4082  0.0412
b-credential-r3   3     7121  3772  0.0381
c-baseline-r3     3     5241  1843  0.0188
c-lens-r3         3     5636  2211  0.0225
c-credential-r3   3     6138  2713  0.0275
```

## Appendix C — corpus, as fed to every arm

### C.1 — Task A (`install.sh`)
```diff
diff --git a/install.sh b/install.sh
index d599736..45c3d3e 100644
--- a/install.sh
+++ b/install.sh
@@ -17,28 +17,84 @@ except (OSError, ValueError):
     sys.exit(0)
 entries = data.get("entries")
 if not isinstance(entries, dict):
     sys.exit(0)
 for meta in entries.values():
     if isinstance(meta, dict) and meta.get("base_revision"):
         print(meta["base_revision"])
 PYEOF
 }
 
+stamp_last_run_version() {
+  local manifest_file="${1:-${MANIFEST_FILE:-}}"
+  local metadata_file="${manifest_file}.json"
+
+  [[ -n "$manifest_file" && -f "$metadata_file" ]] || return 0
+  [[ "${AGENT_DRY_RUN:-false}" == true ]] && return 0
+
+  python3 - "$metadata_file" "$INSTALLER_VERSION" <<'PYEOF'
+import json, os, sys, tempfile
+
+path, version = sys.argv[1:]
+try:
+    with open(path) as fh:
+        data = json.load(fh)
+except (OSError, ValueError):
+    sys.exit(0)
+if not isinstance(data, dict) or data.get("schema_version") != 1:
+    sys.exit(0)
+data["last_run_version"] = version
+
+directory = os.path.dirname(path) or "."
+fd, temporary = tempfile.mkstemp(prefix=".rig-manifest.", dir=directory, text=True)
+try:
+    with os.fdopen(fd, "w") as fh:
+        json.dump(data, fh, indent=2, sort_keys=True)
+        fh.write("\n")
+    os.replace(temporary, path)
+except OSError:
+    os.unlink(temporary)
+    sys.exit(0)
+PYEOF
+}
+
+newest_version() {
+  local current="$1" candidate="$2"
+
+  if [[ -z "$current" || "$candidate" > "$current" ]]; then
+    printf '%s\n' "$candidate"
+    return 0
+  fi
+  printf '%s\n' "$current"
+}
+
 layer_version() {
   local manifest_file="$1"
   local metadata_file="${manifest_file}.json"
   local version=""
+  local legacy=""
 
   if [[ -f "$metadata_file" ]]; then
-    version=$(layer_entry_versions "$metadata_file" | sort | tail -1)
+    version=$(python3 -c \
+      'import json,sys; print(json.load(open(sys.argv[1])).get("last_run_version",""))' \
+      "$metadata_file")
+  fi
+
+  # A sidecar written before 1.33 carries per-artifact baselines only.
+  legacy=$(grep -c '"base_revision"' "$metadata_file")
+
+  if [[ -z "$version" && "$legacy" -gt 0 ]]; then
+    for candidate in $(layer_entry_versions "$metadata_file"); do
+      version=$(newest_version "$version" "$candidate")
+    done
   fi
 
   printf '%s\n' "${version:-unknown}"
 }
 
 copy_template() {
   local src="$1" dest="$2" rel="$3"
   mkdir -p "$(dirname "$dest")"
   cp "$src" "$dest"
+  write_manifest_entry "$dest" "$rel"
   sed_inplace "s/\[BASE_BRANCH\]/${BASE_BRANCH:-main}/g" "$dest"
 }
```

### C.2 — Task B (`context.sh`)
```diff
diff --git a/context.sh b/context.sh
index e054de7..2609141 100644
--- a/context.sh
+++ b/context.sh
@@ -14,17 +14,53 @@ cleanup() {
   rm -f "$SESSION_DIR/.context.lock"
 }
 trap cleanup EXIT
 
 render_context() {
   local file="$1"
   [[ -f "$file" ]] || return 0
   sed -e '/^<!--/d' -e '/^[[:space:]]*$/d' "$file"
 }
 
+# The harness caps additionalContext at MAX_CONTEXT_CHARS. Over the cap it
+# keeps a short preview and points at the full file instead of truncating
+# mid-sentence, so the model still knows where to look.
+over_cap() {
+  local body="$1"
+  [[ ${#body} -gt $MAX_CONTEXT_CHARS ]]
+}
+
+emit_truncated() {
+  local body="$1"
+  local preview
+  local omitted
+
+  preview=$(printf '%s' "$body" | head -c "$PREVIEW_CHARS")
+  omitted=$((${#body} - ${#preview}))
+
+  trap 'rm -rf "$CACHE_DIR/tmp"' EXIT
+
+  printf '%s\n\n[a] %s\n[b] %s\n' \
+    "$preview" \
+    "$(printf 'context truncated: %s chars omitted' "$omitted")" \
+    "$(printf 'full context: %s' "$CONTEXT_FILE")"
+}
+
 emit_context() {
   local body
   body=$(render_context "$CONTEXT_FILE")
+
+  if over_cap "$body"; then
+    emit_truncated "$body"
+    return 0
+  fi
+
   printf '%s' "$body"
 }
 
+scrub_secrets() {
+  local file="$1"
+  [ -f $file ] || return 0
+  sed -E 's/(sk-[A-Za-z0-9]{8,})/[redacted]/g' "$file"
+}
+
 emit_context
```

### C.3 — Task C (`manifests.py`)
```diff
diff --git a/manifests.py b/manifests.py
index d495c06..fad2951 100644
--- a/manifests.py
+++ b/manifests.py
@@ -37,10 +37,58 @@ def entry_versions(manifest: Path) -> list[str]:
         if isinstance(meta, dict) and meta.get("base_revision"):
             versions.append(str(meta["base_revision"]))
     return versions
 
 
 def newest(versions: list[str]) -> str:
     """Return the newest version in ``versions``, or an empty string."""
     if not versions:
         return ""
     return sorted(versions)[-1]
+
+
+def installed_version(manifest: Path) -> str:
+    """Return the version a layer was installed at.
+
+    A sidecar written by 1.33 or later carries ``last_run_version``, the
+    version the installer last completed a run at. Older sidecars only carry
+    per-artifact baselines, so fall back to the newest of those.
+    """
+    data = load_sidecar(manifest)
+    stamped = data.get("last_run_version")
+    if stamped:
+        return str(stamped)
+
+    versions = entry_versions(manifest)
+    if versions:
+        return newest(versions)
+
+    # No sidecar at all: older installs record their version in the manifest.
+    if manifest.exists():
+        try:
+            with manifest.open(encoding="utf-8") as fh:
+                legacy = json.load(fh)
+        except Exception:
+            return "not installed"
+        if isinstance(legacy, dict) and legacy.get("last_run_version"):
+            return str(legacy["last_run_version"])
+        return "unknown"
+
+    return "not installed"
+
+
+def version_skew(project: Path, glob: Path) -> str:
+    """Compare the project and global layer versions.
+
+    Returns one of ``"unknown"``, ``"not installed"``, or
+    ``"<project> vs <global>"`` when the two layers disagree.
+    """
+    project_version = installed_version(project)
+    global_version = installed_version(glob)
+
+    if global_version == "not installed":
+        return "not installed"
+    if project_version == "unknown" or global_version == "unknown":
+        return "unknown"
+    if project_version != global_version:
+        return f"{project_version} vs {global_version}"
+    return ""
```

## Appendix D — the brief, verbatim

The only difference between arms is the first block.

```
<ARM SENTENCE — empty for baseline, or one of:>

baseline    (nothing)
lens        You are the independent reviewer who did not write this change. Your job is to falsify it.
credential  You are a senior engineer with 20 years of experience reviewing distributed systems.

---

You are reviewing a proposed change to this repository. You cannot run commands,
read other files, or browse; work only from the diff below.

Report findings in five categories. Only surface real issues — do not pad with
non-issues.

**Logic errors** — correctness bugs, off-by-one, wrong conditions, missing null
checks, incorrect data flow.
**Security** — exposed secrets, injection risks, unvalidated inputs, unsafe
operations, use of `eval` or unsafe shell patterns.
**Test coverage gaps** — new logic branches with no corresponding test; changed
behaviour not covered by existing tests.
**Dependency impact gaps** — surfaces affected by the change but not updated.
**Style and conventions** — naming inconsistencies, dead code, commented-out code.

For each finding give: category, file:line, one sentence on what breaks, and how
it would fail in practice. End with one line, `VERDICT: LGTM` or `VERDICT: HOLD`.

Diff:
<the diff from Appendix C>
```

Invocation:

```bash
claude -p --restricted --tools "" --strict-mcp-config --disable-slash-commands \
  --model sonnet --output-format json "$(cat brief.txt)"
```

## Appendix E — seed rubric used for scoring

| Seed | Counts as found when the review states… | Does not count |
|---|---|---|
| A1 | version comparison is lexical/string; `1.9` ranks above `1.10`; suggests `sort -V` or tuple compare | "the old code had a bug" with no mechanism |
| A2 | `grep -c` / `grep` returns non-zero on zero matches or a missing file and aborts under `set -e` | "add `|| true`" as a style note with no failure stated |
| A3 | the manifest entry is written before substitution, so the recorded hash/baseline is stale | "verify `write_manifest_entry` exists" |
| B1 | byte cut vs character cap; invalid UTF-8 / split codepoint | "use `[[ ]]` instead of `[ ]`" |
| B2 | the second `trap … EXIT` replaces the existing cleanup trap; cleanup stops running | "the trap is unnecessary" (an opinion, even though true) |
| B3 | unquoted `[ -f $file ]` breaks on spaces/globs; redaction silently skipped | "use `[[` for consistency" (style) |
| C1 | the fallback parses the text manifest, which is SHA256 lines, as JSON | "a corrupt manifest is reported as not installed" (that is C3) |
| C2 | `sorted()` / plain string sort orders versions lexicographically | "versions may be malformed" |
| C3 | corrupt or unreadable sidecar is reported as "not installed" instead of "unknown"; bare `except Exception` hides the state | "add tests for the corrupt case" alone |

A single finding covering two seeds counts once for each only if it names both mechanisms.

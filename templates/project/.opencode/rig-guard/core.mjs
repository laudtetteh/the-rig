// The Rig — OpenCode pre-write enforcement core (Capability 1).
//
// This module is deliberately plain ESM so it can be unit-tested with Node
// without loading the OpenCode runtime. It contains no lifecycle, session,
// compaction, or subagent logic. The only capability it implements is
// refusing a mutation whose target resolves to a Rig-protected path.
//
// Version contract: OpenCode 2.4.2 only. `rig-guard.ts` reads the runtime
// version from `ctx.app.version` and passes it here; unknown versions are
// still checked conservatively but are never reported as supported.

import { readFileSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";

export const SUPPORTED_VERSION = "2.4.2";

// Tool names that can create, modify, or delete a filesystem path. Unknown
// tool names are ignored: they are not mutation-capable in the verified
// runtime, and guessing would produce false denials for read-only tools.
export const MUTATION_TOOLS = new Set([
  "write",
  "edit",
  "multiedit",
  "patch",
  "apply_patch",
  "shell",
  "bash",
]);

// Every Rig adapter entry point and its core module, plus the repository's Rig
// pointer. These are always protected, whatever the project's policy file says
// and whether or not the manifest is readable: an agent must not be able to
// disable governance by editing a sibling adapter or repointing `.rigpath` at a
// decoy directory. The installer/upgrade path is unaffected because it never
// reaches this module — the guard only inspects agent tool events.
export const ALWAYS_PROTECTED = [
  "[REPO]/.rigpath",
  "[REPO]/.opencode/plugins/rig-guard.ts",
  "[REPO]/.opencode/rig-guard/core.mjs",
  "[REPO]/.opencode/plugins/rig-session.ts",
  "[REPO]/.opencode/rig-session/core.mjs",
  "[REPO]/.opencode/plugins/rig-lifecycle.ts",
  "[REPO]/.opencode/rig-lifecycle/core.mjs",
  "[REPO]/.opencode/plugins/rig-observer.ts",
  "[REPO]/.opencode/rig-observer/core.mjs",
];

// Built-in fallback used when the project has no protected-paths rules file.
// Keep this list in sync with templates/project/.rig/rules/protected-paths.txt.
export const DEFAULT_RULES = [
  "[RIG_DIR]/processes/",
  "[RIG_DIR]/rules/",
  "[RIG_DIR]/contextual-tips.sh",
  "[REPO]/.husky/",
  "[REPO]/CLAUDE.md",
  "[REPO]/.rigpath",
  "[REPO]/.claude/hooks/",
  "[REPO]/.claude/settings.json",
  "[REPO]/.claude/settings.local.json",
  "[REPO]/.mcp.json",
  "[REPO]/AGENTS.md",
  "[REPO]/GEMINI.md",
  "[REPO]/.github/workflows/",
  "[REPO]/.codex/hooks.json",
  "[REPO]/.codex/hooks/",
  "[REPO]/.codex/config.toml",
  "[REPO]/.cursor/hooks/",
  "[REPO]/.cursor/hooks.json",
  "[REPO]/.cursor/mcp.json",
  "[REPO]/.cursor/permissions.json",
  "[REPO]/opencode.json",
  "[REPO]/opencode.jsonc",
  "[REPO]/.opencode/rig-guard/",
  "[REPO]/.gitleaks.toml",
  ...ALWAYS_PROTECTED,
];

const PATH_FIELDS = ["path", "filePath", "file", "target", "filename"];

function readText(file, readFile) {
  try {
    return readFile(file, "utf8");
  } catch {
    return null;
  }
}

/** Resolve the Rig data directory for a project root (.rigpath wins). */
export function resolveRigDir(root, readFile = readFileSync) {
  const pointer = path.join(root, ".rigpath");
  const raw = readText(pointer, readFile);
  if (raw) {
    const first = raw.split(/\r?\n/, 1)[0].trim();
    if (first) return path.resolve(root, first);
  }
  return path.join(root, ".rig");
}

/** Expand [RIG_DIR]/ and [REPO]/ rule prefixes into absolute paths. */
export function parseRules(text, { root, rigDir }) {
  const rules = [];
  for (const rawLine of String(text || "").split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || line.startsWith("#")) continue;
    let absolute = null;
    if (line.startsWith("[RIG_DIR]/")) absolute = path.join(rigDir, line.slice("[RIG_DIR]/".length));
    else if (line.startsWith("[REPO]/")) absolute = path.join(root, line.slice("[REPO]/".length));
    else continue;
    const isDirectory = /\/$/.test(line);
    rules.push({ raw: line, absolute, directory: isDirectory });
  }
  return rules;
}

/** Load project rules, falling back to the built-in minimum set. */
export function loadRules({ root, rigDir, readFile = readFileSync }) {
  const rulesFile = path.join(rigDir, "rules", "protected-paths.txt");
  const text = readText(rulesFile, readFile);
  const parsed = text === null ? [] : parseRules(text, { root, rigDir });
  // The built-in minimum is always unioned, not only used when the policy is
  // absent: an old customized policy must not un-protect the surfaces this
  // version knows about.
  const merged = [...parsed, ...parseRules(DEFAULT_RULES.join("\n"), { root, rigDir })];
  const rules = [];
  for (const rule of merged) {
    const absolute = canonicalPath(rule.absolute);
    if (!rules.some((existing) => existing.absolute === absolute && existing.directory === rule.directory)) {
      rules.push({ ...rule, absolute });
    }
  }
  // Every adapter entry/core file and the .rigpath pointer are always
  // protected, even if a project rule file omits them or the manifest is
  // unreadable. An agent must not be able to disable governance by editing a
  // sibling adapter or repointing the project at a decoy directory.
  for (const raw of ALWAYS_PROTECTED) {
    for (const rule of parseRules(raw, { root, rigDir })) {
      const canonical = canonicalPath(rule.absolute);
      if (!rules.some((existing) => existing.absolute === canonical)) {
        rules.push({ ...rule, absolute: canonical });
      }
    }
  }
  return rules;
}

function expandHome(value) {
  if (value === "~") return homedir();
  if (value.startsWith("~/")) return path.join(homedir(), value.slice(2));
  return value;
}

/**
 * Resolve a path the way the operating system does: component by component,
 * left to right. Each existing component is resolved with `realpathSync`
 * before the next `..` is applied, so `..` climbs the resolved (symlink-safe)
 * parent rather than the lexical one. `link/../x` where `link` is a symlink to
 * a directory therefore resolves to `dirname(target)/x`, matching what an OS
 * write actually touches. For a path that does not exist yet, the nearest
 * existing ancestor is realpath-resolved and the remaining components are
 * appended unchanged.
 */
export function canonicalPath(value, cwd) {
  const expanded = expandHome(String(value));
  let absolute;
  if (path.isAbsolute(expanded)) {
    absolute = expanded;
  } else {
    const base = cwd == null ? "" : String(cwd);
    absolute = path.isAbsolute(base) ? joinRaw(base, expanded) : path.resolve(base || ".", expanded);
  }
  return resolveLeftToRight(absolute);
}

/** Join a base and a relative path without normalizing away a `..`. */
function joinRaw(base, rel) {
  if (!rel) return base;
  if (!base) return rel;
  return base.replace(/\/+$/, "") + path.sep + rel;
}

/**
 * Resolve components left to right, realpath-ing each existing prefix so that
 * a following `..` acts on the resolved parent. Non-existent trailing
 * components are collected in order and re-appended after the last existing
 * ancestor. A `..` after a non-existent component cancels that component (the
 * OS treats `missing/..` as the current directory), otherwise it climbs the
 * resolved parent.
 */
function resolveLeftToRight(absolute) {
  const root = path.parse(absolute).root;
  const rest = absolute.slice(root.length);
  const components = rest.split(path.sep).filter((component) => component !== "" && component !== ".");
  let current = root;
  const suffix = [];
  for (const component of components) {
    if (component === "..") {
      if (suffix.length > 0) suffix.pop();
      else if (current !== root) current = path.dirname(current);
      continue;
    }
    const candidate = current === root ? root + component : current + path.sep + component;
    try {
      current = realpathSync(candidate);
    } catch {
      suffix.push(component);
    }
  }
  return path.join(current, ...suffix);
}

/** True when a canonical target is the protected file or inside a protected dir. */
export function isProtectedTarget(target, rules, cwd) {
  const canonical = canonicalPath(target, cwd);
  for (const rule of rules) {
    if (rule.directory) {
      if (canonical === rule.absolute || canonical.startsWith(rule.absolute + path.sep)) return true;
    } else if (canonical === rule.absolute) {
      return true;
    }
  }
  return false;
}

/** Minimal shell tokenizer: keeps quoted text together and splits operators. */
export function tokenizeShell(command) {
  const tokens = [];
  let current = "";
  let quote = null;
  const push = () => {
    if (current) tokens.push(current);
    current = "";
  };
  for (let i = 0; i < command.length; i += 1) {
    const char = command[i];
    if (quote) {
      if (char === "\\" && quote === '"' && i + 1 < command.length) {
        current += command[i + 1];
        i += 1;
      } else if (char === quote) {
        quote = null;
      } else {
        current += char;
      }
      continue;
    }
    if (char === "'" || char === '"') {
      quote = char;
      continue;
    }
    if (char === "\\" && i + 1 < command.length) {
      current += command[i + 1];
      i += 1;
      continue;
    }
    if (/\s/.test(char) || ";&|<>()`".includes(char)) {
      push();
      continue;
    }
    current += char;
  }
  push();
  return tokens;
}

function expandShellVariables(command, { root, rigDir }) {
  return String(command)
    .replace(/\$\{RIG_DIR\}/g, rigDir)
    .replace(/\$RIG_DIR\b/g, rigDir)
    .replace(/\$\{REPO\}/g, root)
    .replace(/\$REPO\b/g, root);
}

function pathCandidatesFromPatch(text) {
  const targets = [];
  for (const rawLine of String(text).split(/\r?\n/)) {
    const line = rawLine.trimEnd();
    let match;
    if ((match = line.match(/^\*\*\* (?:Add|Update|Delete) File: (.+)$/))) targets.push(match[1]);
    else if ((match = line.match(/^\+\+\+ (?:b\/)?(.+)$/))) targets.push(match[1]);
    else if ((match = line.match(/^--- (?:a\/)?(.+)$/))) targets.push(match[1]);
    else if ((match = line.match(/^diff --git a\/(.+) b\/(.+)$/))) targets.push(match[2]);
  }
  return targets;
}

/**
 * Extract every path a tool call intends to mutate.
 * Returns `{ targets, raw, unparseable }`; `unparseable` forces a denial
 * because an uninspected mutation cannot be proven safe.
 */
export function extractTargets(tool, input, cwd, rigDir = "") {
  const targets = [];
  let raw = null;

  if (tool === "write" || tool === "edit" || tool === "multiedit") {
    for (const field of PATH_FIELDS) {
      if (typeof input[field] === "string" && input[field]) targets.push(input[field]);
    }
    if (Array.isArray(input.edits)) {
      for (const edit of input.edits) {
        if (edit && typeof edit === "object") {
          for (const field of PATH_FIELDS) {
            if (typeof edit[field] === "string" && edit[field]) targets.push(edit[field]);
          }
        }
      }
    }
    if (!targets.length) return { targets, raw, unparseable: true };
    return { targets, raw, unparseable: false };
  }

  if (tool === "patch" || tool === "apply_patch") {
    const patchText = [input.patch, input.diff].find((value) => typeof value === "string");
    if (patchText) {
      raw = patchText;
      targets.push(...pathCandidatesFromPatch(patchText));
    }
    for (const collection of [input.files, input.edits, input.changes]) {
      if (!Array.isArray(collection)) continue;
      for (const item of collection) {
        if (typeof item === "string") targets.push(item);
        else if (item && typeof item === "object") {
          for (const field of PATH_FIELDS) {
            if (typeof item[field] === "string" && item[field]) targets.push(item[field]);
          }
        }
      }
    }
    if (!targets.length) return { targets, raw, unparseable: true };
    return { targets, raw, unparseable: false };
  }

  if (tool === "shell" || tool === "bash") {
    const command = [input.command, input.cmd, input.script].find((value) => typeof value === "string");
    if (!command) return { targets, raw, unparseable: true };
    raw = command;
    const expanded = expandShellVariables(command, { root: cwd, rigDir });
    for (const token of tokenizeShell(expanded)) {
      const candidate = token.includes("=") ? token.slice(token.indexOf("=") + 1) : token;
      if (!candidate) continue;
      if (candidate.startsWith("/") || candidate.startsWith("~/") || candidate === "~" || candidate.includes("/") || /^\.{1,2}\//.test(candidate)) {
        targets.push(candidate);
      }
    }
    // Shell parsing is not authoritative. A raw substring match against every
    // protected rule catches `cd`, variables, and concatenated commands that
    // tokenization alone would miss.
    const normalized = expandShellVariables(command, { root: cwd, rigDir }).replace(/\s+/g, " ");
    return { targets, raw: normalized, unparseable: false };
  }

  return { targets, raw, unparseable: false };
}

function rawMentionsProtected(raw, rules, cwd) {
  if (!raw) return false;
  const candidates = [raw, raw.replace(/['"]/g, "")];
  for (const rule of rules) {
    const fragment = rule.raw.replace(/^\[RIG_DIR\]\//, "").replace(/^\[REPO\]\//, "").replace(/\/$/, "");
    for (const candidate of candidates) {
      if (candidate.includes(rule.absolute)) return true;
      const relative = path.relative(cwd, rule.absolute);
      if (relative && !relative.startsWith("..") && candidate.includes(relative)) return true;
      // A bare fragment is only meaningful with a path separator or as an
      // exact filename token. Directory rules must not match ordinary words
      // such as "rules" or "processes" in an unrelated command.
      if (fragment.includes("/") && candidate.includes(fragment)) return true;
      if (!rule.directory && !fragment.includes("/") && candidate.split(/\s+/).includes(fragment)) return true;
    }
  }
  return false;
}

/**
 * Decide whether an OpenCode `execute.before` event must be denied.
 * `supported` records whether the runtime version matched the pinned
 * contract; enforcement itself is conservative on unknown versions.
 */
export function decide({ event, rigDir, rules, cwd, version, supported }) {
  const tool = typeof event?.tool === "string" ? event.tool : event?.info?.name;
  if (!tool || !MUTATION_TOOLS.has(tool)) {
    return { deny: false, supported: Boolean(supported), version, reason: null };
  }
  if (!event || typeof event !== "object" || !event.input || typeof event.input !== "object") {
    return { deny: true, supported: Boolean(supported), version, reason: `${tool} payload has no inspectable input object` };
  }
  const rawWorkdir = typeof event.input.workdir === "string" ? event.input.workdir : cwd;
  const workdir = path.isAbsolute(rawWorkdir) ? rawWorkdir : canonicalPath(rawWorkdir, cwd);
  const extraction = extractTargets(tool, event.input, workdir, rigDir);
  if (extraction.unparseable) {
    return { deny: true, supported: Boolean(supported), version, reason: `${tool} payload could not be fully inspected` };
  }
  for (const target of extraction.targets) {
    if (isProtectedTarget(target, rules, workdir)) {
      return { deny: true, supported: Boolean(supported), version, reason: `protected path: ${target}` };
    }
  }
  if (rawMentionsProtected(extraction.raw, rules, workdir)) {
    return { deny: true, supported: Boolean(supported), version, reason: `${tool} command references a protected path` };
  }
  return { deny: false, supported: Boolean(supported), version, reason: null };
}

// The Rig — OpenCode pre-write enforcement core (Capability 1).
//
// This module is deliberately plain ESM so it can be unit-tested with Node
// without loading the OpenCode runtime. It contains no lifecycle, session,
// compaction, or subagent logic. The only capability it implements is
// refusing a mutation whose target resolves to a Rig-protected path.
//
// Version contract: OpenCode 2.4.5 is the pinned release; 2.4.2 is the
// previously tested release. `rig-guard.ts` reads the runtime version from
// `ctx.app.version` and passes it here; unknown versions are still checked
// conservatively but are never reported as supported. Preflight classifies a
// runtime inside the tested minor line but outside TESTED_VERSIONS as
// "untested", which is distinct from an absent adapter (#985).

import { readFileSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";

export const PINNED_VERSION = "2.4.5";
export const TESTED_VERSIONS = Object.freeze(["2.4.2", "2.4.5"]);
// Kept for record/evidence consumers that name the adapter contract version.
export const SUPPORTED_VERSION = PINNED_VERSION;

/** Whether this runtime release was exercised by the shipped contract probes. */
export function isTestedVersion(version) {
  return TESTED_VERSIONS.includes(version);
}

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
  "[REPO]/.claude/hooks/",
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
  const rules = (parsed.length ? parsed : parseRules(DEFAULT_RULES.join("\n"), { root, rigDir }))
    .map((rule) => ({ ...rule, absolute: canonicalPath(rule.absolute) }));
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

// ── Read-intent Bash allowlist ──────────────────────────────────────────────
// A shell command that names a protected path is allowed only when every
// simple command in it is provably read-only. The same table drives
// templates/project/.claude/hooks/pre-tool.sh; tests/fixtures/security holds a
// shared verdict table that runs against both surfaces so they cannot drift.
// Default deny: anything this module cannot prove read-only is refused.
const UNIQUE_PROTECTED_BASENAMES = new Set([
  ".mcp.json", "CLAUDE.md", "AGENTS.md", "GEMINI.md", "opencode.json",
  "opencode.jsonc", "protected-paths.txt", "contextual-tips.sh",
  "pre-tool.sh", "pre-commit", "commit-msg", ".rigpath", ".gitleaks.toml",
  "rig-guard.ts", "rig-session.ts", "rig-lifecycle.ts", "rig-observer.ts",
]);

const RESERVED_WORDS = new Set([
  "if", "then", "elif", "else", "fi", "for", "while", "until", "do",
  "done", "case", "esac", "select", "function", "coproc", "time", "{", "}",
]);

const WRAPPER_COMMANDS = new Set([
  "sudo", "doas", "env", "timeout", "xargs", "nice", "exec", "command",
  "nohup", "stdbuf", "setsid", "busybox", "ionice", "chroot", "time",
]);

const READ_ONLY_COMMANDS = new Set([
  "cat", "head", "tail", "less", "grep", "rg", "awk", "sed", "shasum",
  "sha256sum", "stat", "ls", "find", "tr", "diff", "cmp", "wc", "sort",
  "cut", "echo", "printf", "test", "[", "[[", "true", "false", ":", "exit",
  "return",
]);

const GIT_READ_SUBCOMMANDS = new Set(["diff", "status", "log", "show", "add"]);
const FIND_WRITE_ACTIONS = [
  "-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0",
  "-fprintf", "-fls",
];

function quotedStripped(text) {
  return String(text)
    .replace(/['"\\]/g, "")
    .replace(/\s+/g, " ")
    .replace(/\/+/g, "/")
    .toLowerCase();
}

function spliceNormalized(text) {
  return String(text)
    .replace(/''|""/g, "")
    .replace(/\\(.)/g, "$1")
    .replace(/\s+/g, " ")
    .replace(/\/+/g, "/")
    .toLowerCase();
}

function protectedForms(root, rigDir, rules) {
  const forms = [];
  // Rule targets are canonical; compare against canonical roots so a project
  // reached through a symlink (on macOS, /tmp -> /private/tmp) still yields
  // the repo-relative forms the shipped commands use.
  const rootCanonical = canonicalPath(root);
  const rigCanonical = canonicalPath(rigDir);
  const add = (form, raw) => {
    if (form && !forms.some((entry) => entry.form === form)) forms.push({ form, raw });
  };
  for (const rule of rules) {
    const clean = path.normalize(rule.absolute);
    if (clean === path.join(rootCanonical, ".git")) continue;
    add(clean, rule.raw);
    const repoRelative = path.relative(rootCanonical, clean);
    if (repoRelative && repoRelative !== ".." && !repoRelative.startsWith(".." + path.sep)) {
      add(repoRelative, rule.raw);
      add("$REPO/" + repoRelative, rule.raw);
      add("${REPO}/" + repoRelative, rule.raw);
    }
    const rigRelative = path.relative(rigCanonical, clean);
    if (rigRelative && rigRelative !== ".." && !rigRelative.startsWith(".." + path.sep)) {
      add("$RIG_DIR/" + rigRelative, rule.raw);
      add("${RIG_DIR}/" + rigRelative, rule.raw);
    }
    const base = path.basename(clean);
    if (UNIQUE_PROTECTED_BASENAMES.has(base)) add(base, rule.raw);
  }
  return forms;
}

function protectedReference(command, forms) {
  const stripped = quotedStripped(command);
  for (const entry of forms) {
    if (entry.form && stripped.includes(entry.form.toLowerCase())) return entry;
  }
  return null;
}

function readBalanced(text, start) {
  let depth = 0;
  let index = start;
  while (index < text.length) {
    const char = text[index];
    if (char === "\\") { index += 2; continue; }
    if (char === "'") {
      const end = text.indexOf("'", index + 1);
      if (end < 0) throw new Error("unterminated quote");
      index = end + 1;
      continue;
    }
    if (char === '"') {
      index += 1;
      while (index < text.length && text[index] !== '"') {
        index += text[index] === "\\" ? 2 : 1;
      }
      if (index >= text.length) throw new Error("unterminated quote");
      index += 1;
      continue;
    }
    if (char === "(") depth += 1;
    else if (char === ")") {
      depth -= 1;
      if (depth === 0) return index;
    }
    index += 1;
  }
  throw new Error("unbalanced substitution");
}

function stripSubstitutions(text) {
  const inner = [];
  let out = "";
  let index = 0;
  while (index < text.length) {
    const char = text[index];
    if (char === "\\") { out += text.slice(index, index + 2); index += 2; continue; }
    if (char === "'") {
      const end = text.indexOf("'", index + 1);
      if (end < 0) throw new Error("unterminated quote");
      out += text.slice(index, end + 1);
      index = end + 1;
      continue;
    }
    if (text.startsWith("$((", index)) {
      const end = text.indexOf("))", index + 3);
      if (end < 0) throw new Error("unbalanced arithmetic");
      out += "RIGSUB";
      index = end + 2;
      continue;
    }
    if (text.startsWith("$(", index)) {
      const end = readBalanced(text, index + 1);
      inner.push(text.slice(index + 2, end));
      out += "RIGSUB";
      index = end + 1;
      continue;
    }
    if (char === "`") {
      const end = text.indexOf("`", index + 1);
      if (end < 0) throw new Error("unterminated backtick");
      inner.push(text.slice(index + 1, end));
      out += "RIGSUB";
      index = end + 1;
      continue;
    }
    out += char;
    index += 1;
  }
  return { placeholder: out, inner };
}

function shellLex(text) {
  const tokens = [];
  let index = 0;
  const operatorChars = " \t\r\n;|&()<>";
  while (index < text.length) {
    const char = text[index];
    if (char === " " || char === "\t" || char === "\r") { index += 1; continue; }
    if (char === "\n") {
      tokens.push({ value: "\n", raw: "\n", quoted: false, op: true });
      index += 1;
      continue;
    }
    if (char === "#" && (tokens.length === 0 || tokens[tokens.length - 1].op)) {
      while (index < text.length && text[index] !== "\n") index += 1;
      continue;
    }
    const pair = text.slice(index, index + 2);
    if (["&&", "||", ">>", "<<", ">|", "&>", ">&", "<>"].includes(pair)) {
      tokens.push({ value: pair, raw: pair, quoted: false, op: true });
      index += 2;
      continue;
    }
    if (";|&()<>".includes(char)) {
      tokens.push({ value: char, raw: char, quoted: false, op: true });
      index += 1;
      continue;
    }
    const start = index;
    let value = "";
    let quoted = false;
    while (index < text.length) {
      const current = text[index];
      if (operatorChars.includes(current)) break;
      if (current === "\\") {
        quoted = true;
        index += 1;
        if (index < text.length) { value += text[index]; index += 1; }
        continue;
      }
      if (current === "'") {
        quoted = true;
        index += 1;
        while (index < text.length && text[index] !== "'") { value += text[index]; index += 1; }
        if (index >= text.length) throw new Error("unterminated single quote");
        index += 1;
        continue;
      }
      if (current === '"') {
        quoted = true;
        index += 1;
        while (index < text.length && text[index] !== '"') {
          if (text[index] === "\\" && index + 1 < text.length) {
            value += text[index + 1];
            index += 2;
            continue;
          }
          value += text[index];
          index += 1;
        }
        if (index >= text.length) throw new Error("unterminated double quote");
        index += 1;
        continue;
      }
      value += current;
      index += 1;
    }
    tokens.push({ value, raw: text.slice(start, index), quoted, op: false });
  }
  return tokens;
}

function expandPath(value, root, rigDir, cwd) {
  let expanded = String(value)
    .split("${RIG_DIR}").join(rigDir).split("$RIG_DIR").join(rigDir)
    .split("${REPO}").join(root).split("$REPO").join(root)
    .split("${PWD}").join(cwd).split("$PWD").join(cwd);
  if (expanded === "~") expanded = homedir();
  else if (expanded.startsWith("~/")) expanded = path.join(homedir(), expanded.slice(2));
  return canonicalPath(expanded, cwd);
}

function validateReadCommand(name, args) {
  const values = args.map((token) => token.value);
  if (["cat", "head", "tail", "less", "shasum", "sha256sum", "stat", "ls",
       "tr", "cmp", "wc", "cut", "echo", "printf", "test", "[", "[[",
       "true", "false", ":", "exit", "return"].includes(name)) {
    return "";
  }
  if (name === "grep") return "";
  if (name === "rg") {
    for (const value of values) {
      if (value === "--pre" || value === "--pre-glob" || value.startsWith("--pre=")) {
        return "ripgrep preprocessor";
      }
    }
    return "";
  }
  if (name === "sort") {
    for (const value of values) {
      if (value === "-o" || value === "--output" || value === "--compress-program"
          || value.startsWith("--output=")) return "sort output file";
    }
    return "";
  }
  if (name === "diff") {
    for (const value of values) {
      if (value === "-o" || value === "--output" || value.startsWith("--output=")) {
        return "diff output file";
      }
    }
    return "";
  }
  if (name === "find") {
    for (const value of values) {
      if (FIND_WRITE_ACTIONS.some((action) => value.startsWith(action))) {
        return "find write action";
      }
    }
    return "";
  }
  if (name === "sed") {
    for (const value of values) {
      if (value === "--in-place" || value.startsWith("--in-place=")) return "sed in-place edit";
      if (/^-[^-]*i/.test(value)) return "sed in-place edit";
    }
    return "";
  }
  if (name === "awk") {
    for (const value of values) {
      if (value === "-i" || value === "--include") return "awk in-place edit";
      if (!value.startsWith("-") && (value.includes("system") || value.includes("getline")
          || value.includes(">") || value.includes("|"))) return "awk program can write";
    }
    return "";
  }
  return "command is not read-only";
}

function validateGit(args) {
  let index = 0;
  while (index < args.length) {
    const value = args[index].value;
    if (value === "-C") { index += 2; continue; }
    if (value.startsWith("-C") && value.length > 2) { index += 1; continue; }
    if (value === "-c" || value === "--config-env" || value.startsWith("--config-env=")
        || (value.startsWith("-c") && value.length > 2)) return "git config override";
    if (["--git-dir", "--work-tree", "--namespace", "--exec-path", "--super-prefix"].includes(value)
        || ["--git-dir=", "--work-tree=", "--namespace=", "--exec-path=", "--super-prefix="]
          .some((prefix) => value.startsWith(prefix))) return "git repository override";
    if (["--no-pager", "--paginate", "--literal-pathspecs", "--no-replace-objects", "-P"].includes(value)) {
      index += 1;
      continue;
    }
    break;
  }
  if (index >= args.length) return "git without a subcommand";
  const subcommand = args[index].value;
  if (!GIT_READ_SUBCOMMANDS.has(subcommand)) return "git subcommand " + subcommand;
  for (const token of args.slice(index + 1)) {
    const value = token.value;
    if (value === "-o" || value === "--output" || value.startsWith("--output=")) return "git output file";
    if (value === "--ext-diff" || value === "--textconv"
        || value.startsWith("--ext-diff=") || value.startsWith("--textconv=")) return "git external diff";
  }
  return "";
}

function validatePython(args, root, rigDir, cwd) {
  if (!args.length) return "python without a script";
  const script = args[0].value;
  if (script.startsWith("-") || script === "-") return "python inline or option";
  const target = expandPath(script, root, rigDir, cwd);
  const roots = [canonicalPath(path.join(root, "bin")), canonicalPath(path.join(rigDir, "bin"))];
  if (!roots.some((entry) => target === entry || target.startsWith(entry + path.sep))) {
    return "python script outside bin";
  }
  for (const token of args.slice(1)) {
    if (token.value === "-c" || token.value === "-m") return "python inline code";
  }
  return "";
}

function validateRigConfig(args) {
  if (args.length && ["get", "list", "show"].includes(args[0].value)) return "";
  return "rig-config write subcommand";
}

function validateRig(args) {
  const values = args.map((token) => token.value);
  if (!values.length) return "bin/rig without a subcommand";
  if (["--version", "--help", "-h", "version", "help", "doctor", "status", "check",
       "verify", "sessions", "preflight"].includes(values[0])) return "";
  if (values[0] === "config" && values.length > 1
      && ["get", "list", "show"].includes(values[1])) return "";
  if (values[0] === "worktree" && values.length > 1 && values[1] === "list") return "";
  return "bin/rig write subcommand " + values[0];
}

function validateBashHelper(args, root, rigDir, cwd) {
  let index = 0;
  while (index < args.length && args[index].value.startsWith("-")) {
    if (args[index].value === "--") { index += 1; break; }
    return "shell option " + args[index].value;
  }
  if (index >= args.length) return "shell without a script";
  const target = expandPath(args[index].value, root, rigDir, cwd);
  const expected = canonicalPath(path.join(rigDir, "contextual-tips.sh"));
  if (target !== expected) return "shell script outside the Rig helper";
  const rest = args.slice(index + 1).map((token) => token.value);
  if (!rest.length) return "";
  if (["--list", "list", "--help", "-h"].includes(rest[0])) return "";
  if (rest[0] === "--show" && rest.length === 2) return "";
  return "helper write mode " + rest[0];
}

function checkSimpleCommand(tokens, root, rigDir, cwd) {
  if (!tokens.length) return "";
  for (let index = 0; index < tokens.length; index += 1) {
    const token = tokens[index];
    if (token.op && token.value === "<<") return "heredoc body";
    if (token.op && [">", ">>", ">|", "&>", ">&", "<>"].includes(token.value)) {
      const target = index + 1 < tokens.length ? tokens[index + 1].value : "";
      if (target === "/dev/null") continue;
      if ((token.value === ">&" || token.value === "&>") && /^&?[0-9]+$/.test(target)) continue;
      return "output redirection";
    }
  }
  const first = tokens[0];
  if (!first.op && /^[A-Za-z_][A-Za-z0-9_]*\+?=/.test(first.value)) {
    if (tokens.length === 1) return "";
    if (tokens.length > 1 && tokens[1].op && tokens[1].value === "(") {
      let depth = 0;
      for (let index = 1; index < tokens.length; index += 1) {
        if (tokens[index].op && tokens[index].value === "(") depth += 1;
        else if (tokens[index].op && tokens[index].value === ")") {
          depth -= 1;
          if (depth === 0) {
            if (index !== tokens.length - 1) return "grouping after assignment";
            return "";
          }
        }
      }
      return "unbalanced grouping";
    }
  }
  for (const token of tokens) {
    if (token.op && (token.value === "(" || token.value === ")")) {
      return "subshell or process substitution";
    }
  }
  let index = 0;
  while (index < tokens.length && !tokens[index].op
         && /^[A-Za-z_][A-Za-z0-9_]*\+?=/.test(tokens[index].value)) {
    index += 1;
  }
  if (index >= tokens.length) return "";
  for (const token of tokens.slice(0, index)) {
    if (!token.op && !token.quoted && token.value === "!") return "negation";
  }
  const args = tokens.slice(index);
  if (args[0].op) return "operator in command position";
  const nameToken = args[0];
  const name = nameToken.value;
  if (nameToken.quoted || nameToken.raw !== name) return "quote-spliced command name " + name;
  if (name === "!" || RESERVED_WORDS.has(name)) return "control flow " + name;
  if (WRAPPER_COMMANDS.has(name)) return "wrapper prefix " + name;
  if (name === "read") {
    return tokens.some((token) => token.op && token.value === "<") ? "" : "read without input";
  }
  if (name === "git") return validateGit(args.slice(1));
  if (name === "python3") return validatePython(args.slice(1), root, rigDir, cwd);
  if (name === "bin/rig-config" || name === "rig-config") return validateRigConfig(args.slice(1));
  if (name === "bin/rig" || name === "rig") return validateRig(args.slice(1));
  if (name === "bash" || name === "sh") return validateBashHelper(args.slice(1), root, rigDir, cwd);
  if (READ_ONLY_COMMANDS.has(name)) return validateReadCommand(name, args.slice(1));
  return "command is not read-only";
}

function checkProtectedTokens(tokens, root, rigDir, cwd) {
  const commands = [];
  let current = [];
  for (const token of tokens) {
    if (token.op && [";", "&&", "||", "|", "&", "\n"].includes(token.value)) {
      commands.push(current);
      current = [];
    } else {
      current.push(token);
    }
  }
  commands.push(current);
  for (const command of commands) {
    const reason = checkSimpleCommand(command, root, rigDir, cwd);
    if (reason) return reason;
  }
  return "";
}

/**
 * Decide a shell command against the protected-path read allowlist.
 * Exported so the shared verdict table can run the same decision the runtime
 * hook uses, without booting OpenCode.
 */
function protectedLabel(raw, root, rigDir) {
  const value = raw.replace(/\/$/, "");
  if (value.startsWith("[REPO]/")) return path.join(root, value.slice("[REPO]/".length));
  if (value.startsWith("[RIG_DIR]/")) return path.join(rigDir, value.slice("[RIG_DIR]/".length));
  return value;
}

export function decideBash(command, { root, rigDir, rules, cwd }) {
  const hint = " Use the read tool to inspect the file; a change requires a human or /rig-propose.";
  const refuse = (message) => ({ deny: true, reason: message + hint });
  const forms = protectedForms(root, rigDir, rules);
  const hit = protectedReference(command, forms);
  if (!hit) return { deny: false, reason: null };
  const label = protectedLabel(hit.raw, root, rigDir);
  if (!spliceNormalized(command).includes(hit.form.toLowerCase())) {
    return refuse(label + " (quote-spliced name)");
  }
  let stripped;
  try {
    stripped = stripSubstitutions(command);
  } catch {
    return refuse(label + " (unparseable shell quoting)");
  }
  for (const body of stripped.inner) {
    const nested = decideBash(body, { root, rigDir, rules, cwd });
    if (nested.deny) return nested;
  }
  let tokens;
  try {
    tokens = shellLex(stripped.placeholder);
  } catch {
    return refuse(label + " (unparseable shell quoting)");
  }
  const reason = checkProtectedTokens(tokens, root, rigDir, cwd);
  return reason ? refuse(label + ": " + reason) : { deny: false, reason: null };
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
export function decide({ event, root, rigDir, rules, cwd, version, supported }) {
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
  if (tool === "shell" || tool === "bash") {
    // Shell intent is decided by the read allowlist, not by whether a path
    // token appears: a read of a protected path is allowed, a write or an
    // unprovable command is denied.
    const command = [event.input.command, event.input.cmd, event.input.script]
      .find((value) => typeof value === "string");
    const decision = decideBash(command, { root, rigDir, rules, cwd: workdir });
    return decision.deny
      ? { deny: true, supported: Boolean(supported), version, reason: decision.reason }
      : { deny: false, supported: Boolean(supported), version, reason: null };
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

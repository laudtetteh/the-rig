// The Rig — OpenCode pre-write enforcement core (Capability 1).
//
// This module is deliberately plain ESM so it can be unit-tested with Node
// without loading the OpenCode runtime. It contains no lifecycle, session,
// compaction, or subagent logic. The only capability it implements is
// refusing a mutation whose target resolves to a Rig-protected path.
//
// Version contract: OpenCode 2.5.0 is pinned; 2.4.2, 2.4.5, and
// 2.4.6 are also tested releases. `rig-guard.ts` reads the runtime version from
// `ctx.app.version` and passes it here; unknown versions are still checked
// conservatively but are never reported as supported. Preflight classifies a
// runtime inside the tested minor line but outside TESTED_VERSIONS as
// "untested", which is distinct from an absent adapter (#985).

import { createHash } from "node:crypto";
import { lstatSync, readFileSync, realpathSync, statSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { homedir } from "node:os";
import path from "node:path";

export const PINNED_VERSION = "2.5.0";
export const TESTED_VERSIONS = Object.freeze(["2.4.2", "2.4.5", "2.4.6", "2.5.0"]);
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
  "[REPO]/.git",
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
// Keep this list identical to templates/project/.rig/rules/protected-paths.txt;
// a missing or older policy file must never widen what an agent may write.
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
  "[REPO]/bin/rig",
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
  "[REPO]/.opencode/plugins/rig-guard.ts",
  "[REPO]/.opencode/rig-guard/core.mjs",
  "[REPO]/.opencode/plugins/rig-session.ts",
  "[REPO]/.opencode/rig-session/core.mjs",
  "[REPO]/.opencode/plugins/rig-lifecycle.ts",
  "[REPO]/.opencode/rig-lifecycle/core.mjs",
  "[REPO]/.opencode/plugins/rig-observer.ts",
  "[REPO]/.opencode/rig-observer/core.mjs",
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
  // The shipped minimum set is a floor, not a fallback: an older policy file
  // that predates newer governance paths must not widen what an agent may
  // write, and a project cannot remove an entry by editing its own copy. This
  // mirrors the Claude hook, which always adds the same critical paths before
  // it reads the policy file.
  for (const raw of DEFAULT_RULES) {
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
// A Bash command that names a protected path is allowed only when it is
// provably read-only, or when every write it makes resolves outside the
// protected set. This analyzer mirrors, call for call, the Python block in
// templates/project/.claude/hooks/pre-tool.sh; tests/fixtures/security runs
// one verdict table against both surfaces.
//
// Scope: the guard constrains the statements that can reach a protected path.
// A statement that names none is outside this guard, so a shell program that
// reads config in one statement and runs tests in another still passes.
const UNIQUE_PROTECTED_BASENAMES = new Set([
  ".mcp.json", "CLAUDE.md", "AGENTS.md", "GEMINI.md", "opencode.json",
  "opencode.jsonc", "protected-paths.txt", "contextual-tips.sh",
  "pre-tool.sh", "pre-commit", "commit-msg", ".rigpath", ".gitleaks.toml",
  "rig-guard.ts", "rig-session.ts", "rig-lifecycle.ts", "rig-observer.ts",
]);

const STRUCTURE_WORDS = new Set([
  "if", "then", "elif", "else", "fi", "while", "until", "do", "done",
  "esac", "}", "{", "!", "function", "time", "coproc", "select",
]);

const WRAPPER_COMMANDS = new Set([
  "sudo", "doas", "env", "timeout", "xargs", "nice", "exec", "command",
  "nohup", "stdbuf", "setsid", "busybox", "ionice", "chroot", "eval",
]);

const READ_ONLY_COMMANDS = new Set([
  "cat", "head", "tail", "less", "grep", "rg", "sed", "awk", "shasum",
  "sha256sum", "stat", "ls", "find", "tr", "diff", "cmp", "wc", "sort",
  "cut", "echo", "printf", "pwd",
]);

const WRITE_COMMANDS = new Set([
  "tee", "cp", "mv", "rm", "rmdir", "ln", "install", "truncate", "dd",
  "shred", "unlink", "touch", "mkdir", "chmod", "chown", "chgrp", "rsync",
  "scp", "setfacl", "chattr",
]);

const GIT_READ_SUBCOMMANDS = new Set([
  "diff", "status", "log", "show", "add", "ls-files", "rev-parse",
  "rev-list", "check-ignore", "symbolic-ref", "merge-base", "describe",
  "cat-file", "grep", "blame", "fetch",
]);

const GIT_WRITE_SUBCOMMANDS = new Set([
  "checkout", "restore", "rm", "mv", "apply", "clean", "reset", "switch",
  "rebase", "merge", "commit", "stash", "push", "gc", "prune",
]);

const GIT_RESET_UNSAFE_FLAGS = new Set(["--hard", "--merge", "--keep"]);
const GIT_RESET_SAFE_FLAGS = new Set([
  "--soft", "--mixed", "-q", "--quiet", "--no-refresh", "--refresh", "-N",
  "--intent-to-add",
]);
const GIT_RESET_SAFE_SHORT = new Set(["q", "N"]);

const FIND_WRITE_ACTIONS = [
  "-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0",
  "-fprintf", "-fls",
];

const RIG_READ_HELPERS = new Set(["_diff_tpl"]);
const RIG_SESSION_READ = new Set(["list", "current", "resolve", "index",
                                  "doctor", "legacy"]);
const DOCTOR_FIX_CHECKS = new Set(["worktree_bootstrap", "codex_skill_parity"]);
const SHELL_INTERPRETERS = new Set(["bash", "sh", "zsh", "dash", "ksh"]);

const PY_WRITE_CALL = /\bwrite_text\s*\(|\bwrite_bytes\s*\(|\bunlink\s*\(|\brmtree\s*\(|\brename\s*\(|\breplace\s*\(|\bremove\s*\(|\brmdir\s*\(|\bmkdir\s*\(|\bmakedirs\s*\(|\bchmod\s*\(|\bchown\s*\(|\bsystem\s*\(|\bpopen\s*\(|\bos\.exec|\bexec\s*\(|\beval\s*\(/;
const PY_OPEN_WRITE = /\bopen\s*\([^()\n]{0,300}?,\s*["'][^"']*[wax+][^"']*["']/;
const PY_SHELL_RUN = /\bsubprocess\b|\bPopen\b|\bos\.system\b|\bos\.popen\b/;
const PY_SHELL_WRITER = /\btee\b|\bcp\b|\bmv\b|\brm\b|\bsed\b|\bsort\b|\bchmod\b|\bchown\b|\btouch\b|\btruncate\b|\bdd\b|\bshred\b|\binstall\b|\bln\b|shell\s*=\s*True/;
const JS_WRITE_CALL = /writeFileSync|writeFile\s*\(|appendFileSync|appendFile\s*\(|createWriteStream|rmSync|unlinkSync|renameSync|mkdirSync|execSync|spawnSync|\bexec\s*\(|\bspawn\s*\(/;
const TEMP_SENTINEL = "/tmp/__rig_temp__";
const UNKNOWN_SENTINEL = "/__rig_unknown__";

function decodeCEscapes(body) {
  const mapping = { n: "\n", t: "\t", r: "\r", a: "\a", b: "\b", f: "\f",
                    v: "\v", "\\": "\\", "'": "'", '"': '"', e: "\x1b", E: "\x1b" };
  let out = "";
  let index = 0;
  while (index < body.length) {
    const char = body[index];
    if (char !== "\\" || index + 1 >= body.length) { out += char; index += 1; continue; }
    const next = body[index + 1];
    if (next === "x") {
      const digits = body.slice(index + 2, index + 4);
      if (/^[0-9a-fA-F]+$/.test(digits)) { out += String.fromCharCode(parseInt(digits, 16)); index += 2 + digits.length; }
      else { out += next; index += 2; }
      continue;
    }
    if (next === "u" || next === "U") {
      const width = next === "u" ? 4 : 8;
      const digits = body.slice(index + 2, index + 2 + width);
      if (digits.length === width && /^[0-9a-fA-F]+$/.test(digits)) {
        out += String.fromCodePoint(parseInt(digits, 16));
        index += 2 + digits.length;
      } else { out += next; index += 2; }
      continue;
    }
    if (/[0-7]/.test(next)) {
      let digits = "";
      let cursor = index + 1;
      while (cursor < body.length && digits.length < 3 && /[0-7]/.test(body[cursor])) {
        digits += body[cursor];
        cursor += 1;
      }
      out += String.fromCharCode(parseInt(digits, 8));
      index = cursor;
      continue;
    }
    out += mapping[next] ?? next;
    index += 2;
  }
  return out;
}

function ansiCDecode(text) {
  let out = "";
  let index = 0;
  let quote = null;
  while (index < text.length) {
    const char = text[index];
    if (quote !== null) {
      out += char;
      if (char === "\\" && quote === '"' && index + 1 < text.length) {
        out += text[index + 1];
        index += 2;
        continue;
      }
      if (char === quote) quote = null;
      index += 1;
      continue;
    }
    if (char === "'" || char === '"') {
      quote = char;
      out += char;
      index += 1;
      continue;
    }
    if (text.startsWith("$'", index)) {
      let body = "";
      let cursor = index + 2;
      let closed = false;
      while (cursor < text.length) {
        const current = text[cursor];
        if (current === "\\" && cursor + 1 < text.length) {
          body += text.slice(cursor, cursor + 2);
          cursor += 2;
          continue;
        }
        if (current === "'") { cursor += 1; closed = true; break; }
        body += current;
        cursor += 1;
      }
      if (!closed) { out += text.slice(index); break; }
      out += decodeCEscapes(body);
      index = cursor;
      continue;
    }
    out += char;
    index += 1;
  }
  return out;
}

function heredocSpans(line) {
  // Only an unquoted << starts a heredoc. A << inside a quoted string is
  // data; treating it as a heredoc would swallow the rest of the command and
  // hide a later write.
  const spans = [];
  let index = 0;
  let quote = null;
  while (index < line.length) {
    const char = line[index];
    if (quote !== null) {
      if (char === "\\" && quote === '"' && index + 1 < line.length) { index += 2; continue; }
      if (char === quote) quote = null;
      index += 1;
      continue;
    }
    if (char === "'" || char === '"') { quote = char; index += 1; continue; }
    if (line.startsWith("<<<", index)) { index += 3; continue; }
    if (line.startsWith("<<", index)) {
      let cursor = index + 2;
      let stripTabs = false;
      if (line[cursor] === "-") { stripTabs = true; cursor += 1; }
      while (cursor < line.length && " \t".includes(line[cursor])) cursor += 1;
      let quoted = false;
      let delimiter = "";
      if (line[cursor] === "'" || line[cursor] === '"') {
        const mark = line[cursor];
        const end = line.indexOf(mark, cursor + 1);
        if (end < 0) break;
        delimiter = line.slice(cursor + 1, end);
        quoted = true;
        cursor = end + 1;
      } else {
        const match = /^\\?([A-Za-z_][A-Za-z0-9_]*)/.exec(line.slice(cursor));
        if (!match) { index += 2; continue; }
        delimiter = match[1];
        if (line[cursor] === "\\") quoted = true;
        cursor += match[0].length;
      }
      if (delimiter) spans.push({ start: index, end: cursor, delimiter, quoted, stripTabs });
      index = cursor;
      continue;
    }
    index += 1;
  }
  return spans;
}

function stripHeredocs(text) {
  const lines = text.split("\n");
  const clean = [];
  const docs = [];
  let index = 0;
  while (index < lines.length) {
    const line = lines[index];
    const spans = heredocSpans(line);
    if (!spans.length) { clean.push(line); index += 1; continue; }
    let rebuilt = line;
    for (const span of [...spans].reverse()) {
      rebuilt = rebuilt.slice(0, span.start) + rebuilt.slice(span.end);
    }
    clean.push(rebuilt);
    index += 1;
    for (const span of spans) {
      const body = [];
      while (index < lines.length) {
        const content = span.stripTabs ? lines[index].replace(/^\t+/, "") : lines[index];
        if (content === span.delimiter) { index += 1; break; }
        body.push(lines[index]);
        index += 1;
      }
      docs.push({ body: body.join("\n"), consumer: line, quoted: span.quoted });
    }
  }
  return { clean: clean.join("\n"), docs };
}

function stripComments(text) {
  const out = [];
  for (const line of text.split("\n")) {
    let quote = null;
    let cut = line.length;
    let index = 0;
    while (index < line.length) {
      const char = line[index];
      if (quote !== null) {
        if (char === "\\" && quote === '"' && index + 1 < line.length) { index += 2; continue; }
        if (char === quote) quote = null;
        index += 1;
        continue;
      }
      if (char === "'" || char === '"') quote = char;
      else if (char === "#" && (index === 0 || " \t;|&()<>".includes(line[index - 1]))) {
        cut = index;
        break;
      }
      index += 1;
    }
    out.push(line.slice(0, cut));
  }
  return out.join("\n");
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

function stripSubstitutions(text, unquotedHeredoc = false) {
  const inner = [];
  let out = "";
  let index = 0;
  let inDouble = false;
  while (index < text.length) {
    const char = text[index];
    if (char === "\\") { out += text.slice(index, index + 2); index += 2; continue; }
    if (!unquotedHeredoc && char === '"') { inDouble = !inDouble; out += char; index += 1; continue; }
    if (!unquotedHeredoc && char === "'" && !inDouble) {
      const end = text.indexOf("'", index + 1);
      if (end < 0) throw new Error("unterminated quote");
      out += text.slice(index, end + 1);
      index = end + 1;
      continue;
    }
    if (text.startsWith("$((", index)) {
      const end = text.indexOf("))", index + 3);
      if (end < 0) throw new Error("unbalanced arithmetic");
      out += "RIGARITH";
      index = end + 2;
      continue;
    }
    if (text.startsWith("$(", index)) {
      const end = readBalanced(text, index + 1);
      inner.push(text.slice(index + 2, end));
      out += "RIGSUB" + (inner.length - 1);
      index = end + 1;
      continue;
    }
    if (char === "`") {
      const end = text.indexOf("`", index + 1);
      if (end < 0) throw new Error("unterminated backtick");
      inner.push(text.slice(index + 1, end));
      out += "RIGSUB" + (inner.length - 1);
      index = end + 1;
      continue;
    }
    out += char;
    index += 1;
  }
  return { placeholder: out, inner };
}

function splitBraceParts(body) {
  const parts = [];
  let current = "";
  let depth = 0;
  let index = 0;
  while (index < body.length) {
    const char = body[index];
    if (char === "\\" && index + 1 < body.length) { current += body.slice(index, index + 2); index += 2; continue; }
    if (char === "{") depth += 1;
    else if (char === "}") depth -= 1;
    else if (char === "," && depth === 0) { parts.push(current); current = ""; index += 1; continue; }
    current += char;
    index += 1;
  }
  parts.push(current);
  return parts;
}

function braceAlternatives(value, depth = 0) {
  // Shell brace expansion: {a,b} becomes two words. A text matcher must see
  // both, or {.mcp,}.json hides .mcp.json from the guard. ${...} is parameter
  // expansion, not a brace list.
  if (depth > 4 || value.length > 4096) return [value];
  let index = 0;
  while (index < value.length) {
    const char = value[index];
    if (char === "$" && value[index + 1] === "{") {
      const end = value.indexOf("}", index + 2);
      if (end < 0) return [value];
      index = end + 1;
      continue;
    }
    if (char === "{") {
      let level = 0;
      let cursor = index;
      while (cursor < value.length) {
        const current = value[cursor];
        if (current === "\\") { cursor += 2; continue; }
        if (current === "{") level += 1;
        else if (current === "}") {
          level -= 1;
          if (level === 0) break;
        }
        cursor += 1;
      }
      if (cursor >= value.length) return [value];
      const parts = splitBraceParts(value.slice(index + 1, cursor));
      if (parts.length < 2) { index = cursor + 1; continue; }
      const prefix = value.slice(0, index);
      const suffix = value.slice(cursor + 1);
      const results = [];
      for (const part of parts) {
        results.push(...braceAlternatives(prefix + part + suffix, depth + 1));
        if (results.length > 64) return [value];
      }
      return results;
    }
    index += 1;
  }
  return [value];
}

/** POSIX-ish tokenizer with quote, comment, and continuation handling. */
function shellLex(text) {
  const tokens = [];
  let index = 0;
  const operators = " \t\r\n;|&()<>";
  while (index < text.length) {
    const char = text[index];
    if (" \t\r".includes(char)) { index += 1; continue; }
    if (char === "\n") {
      tokens.push({ value: "\n", raw: "\n", quoted: false, op: true });
      index += 1;
      continue;
    }
    if (char === "#" && (index === 0 || " \t\r\n;|&()<>".includes(text[index - 1]))) {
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
    while (index < text.length && !operators.includes(text[index])) {
      const current = text[index];
      if (current === "\\") {
        quoted = true;
        index += 1;
        if (index < text.length) {
          if (text[index] === "\n") { index += 1; continue; }
          value += text[index];
          index += 1;
        }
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
          if (text[index] === "\\" && index + 1 < text.length) { value += text[index + 1]; index += 2; continue; }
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
    const word = value;
    if (!quoted && word.includes("{")) {
      let alternatives = braceAlternatives(word);
      if (alternatives.length > 64) alternatives = [word];
      for (const alternative of alternatives) {
        tokens.push({ value: alternative, raw: alternative, quoted: false, op: false });
      }
    } else {
      tokens.push({ value: word, raw: text.slice(start, index), quoted, op: false });
    }
  }
  return tokens;
}

function globToRegex(pattern) {
  let out = "^";
  try {
    for (let index = 0; index < pattern.length; index += 1) {
      const char = pattern[index];
      if (char === "*") out += ".*";
      else if (char === "?") out += ".";
      else if (char === "[") {
        let cursor = index + 1;
        let body = "";
        if (pattern[cursor] === "]" || pattern[cursor] === "!") { body += "\\" + pattern[cursor]; cursor += 1; }
        while (cursor < pattern.length && pattern[cursor] !== "]") { body += pattern[cursor]; cursor += 1; }
        out += "[" + body.replace(/\\/g, "\\\\") + "]";
        index = cursor;
      } else out += char.replace(/[.+^${}()|\\]/g, "\\$&");
    }
    return new RegExp(out + "$", "i");
  } catch {
    // A malformed glob (for example a bracket inside interpreter code) is not
    // a path pattern; it matches nothing rather than denying as uninspectable.
    return /$^/;
  }
}

function patternHitsProtected(pattern, forms) {
  const normalized = normalizeWordJS(pattern);
  for (const entry of forms) {
    const form = normalizeWordJS(entry.form);
    if (!form) continue;
    if (globToRegex(pattern).test(form) || globToRegex("*" + form + "*").test(normalized)) {
      return entry;
    }
  }
  for (const base of UNIQUE_PROTECTED_BASENAMES) {
    const lower = base.toLowerCase();
    if (globToRegex(pattern).test(lower) || globToRegex(pattern.replace(/^\.\//, "")).test(lower)) {
      return { form: base, raw: base };
    }
  }
  return null;
}

function normalizeWordJS(value) {
  return String(value).replace(/\/+/g, "/").toLowerCase();
}

function quotedStripped(text) {
  return String(text)
    .replace(/['"\\]/g, "")
    .replace(/\s+/g, " ")
    .replace(/\/+/g, "/")
    .toLowerCase();
}

function protectedForms(root, rigDir, rules) {
  const forms = [];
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

function protectedFormInText(form, text) {
  if (!form) return false;
  const normalized = normalizeWordJS(form);
  if (normalized.endsWith("/")) return text.includes(normalized);
  const boundary = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-";
  let start = 0;
  while (start <= text.length) {
    const index = text.indexOf(normalized, start);
    if (index < 0) return false;
    const before = index > 0 ? text[index - 1] : "";
    const after = index + normalized.length < text.length ? text[index + normalized.length] : "";
    if ((!before || !boundary.includes(before)) && (!after || !boundary.includes(after))) {
      return true;
    }
    start = index + 1;
  }
  return false;
}

function protectedReference(command, forms) {
  const stripped = quotedStripped(command);
  for (const entry of forms) {
    if (entry.form && protectedFormInText(entry.form, stripped)) return entry;
  }
  return null;
}

function protectedLabel(raw, root, rigDir) {
  const value = String(raw).replace(/\/$/, "");
  if (value.startsWith("[REPO]/")) return path.join(root, value.slice("[REPO]/".length));
  if (value.startsWith("[RIG_DIR]/")) return path.join(rigDir, value.slice("[RIG_DIR]/".length));
  return value;
}

function protectedMatchPath(target, rules, includeAncestors = false) {
  const canonical = canonicalPath(target);
  for (const rule of rules) {
    if (rule.directory) {
      if (canonical === rule.absolute || canonical.startsWith(rule.absolute + path.sep)) return rule.raw;
    } else if (canonical === rule.absolute) return rule.raw;
    if (includeAncestors) {
      if (rule.absolute === canonical || rule.absolute.startsWith(canonical + path.sep)) return rule.raw;
    }
  }
  return "";
}

function resolveWord(value, ctx) {
  if (!value || value.startsWith(UNKNOWN_SENTINEL)) return null;
  let expanded = String(value)
    .split("${REPO}").join(ctx.root).split("$REPO").join(ctx.root)
    .split("${RIG_DIR}").join(ctx.rigDir).split("$RIG_DIR").join(ctx.rigDir)
    .split("${PWD}").join(ctx.cwd || ctx.root).split("$PWD").join(ctx.cwd || ctx.root)
    .split("${HOME}").join(homedir()).split("$HOME").join(homedir());
  if (expanded === "~") expanded = homedir();
  else if (expanded.startsWith("~/")) expanded = path.join(homedir(), expanded.slice(2));
  if (expanded.includes("$") || expanded.includes("`")) return null;
  return canonicalPath(expanded, ctx.cwd || undefined);
}

function wordIsProtected(value, ctx, forms) {
  if (!value || value.startsWith(UNKNOWN_SENTINEL)) return null;
  const normalized = quotedStripped(value);
  for (const entry of forms) {
    const form = normalizeWordJS(entry.form);
    if (protectedFormInText(form, normalized)) return entry;
  }
  const base = path.basename(normalized.replace(/\/+$/, "")).toLowerCase();
  if ([...UNIQUE_PROTECTED_BASENAMES].some((name) => name.toLowerCase() === base)) {
    return { form: base, raw: base };
  }
  if (/[*?[]/.test(value) && !value.includes(" ") && value.length <= 256) {
    const hit = patternHitsProtected(value, forms);
    if (hit) return hit;
  }
  const resolved = resolveWord(value, ctx);
  if (resolved === null) return null;
  const rule = protectedMatchPath(resolved, ctx.rules);
  return rule ? { form: rule, raw: rule } : null;
}

function wordIsExactProtected(value, ctx, forms) {
  const normalized = quotedStripped(value).replace(/\/+$/, "");
  if (!normalized) return false;
  for (const entry of forms) {
    const form = normalizeWordJS(entry.form).replace(/\/+$/, "");
    if (form && (normalized === form || normalized === form.replace(/^\.\//, ""))) return true;
  }
  const base = path.basename(normalized);
  if ([...UNIQUE_PROTECTED_BASENAMES].some((name) => name.toLowerCase() === base.toLowerCase())) return true;
  const resolved = resolveWord(value, ctx);
  return Boolean(resolved && protectedMatchPath(resolved, ctx.rules));
}

function checkWritePath(value, ctx, label, ancestors = false) {
  if (["/dev/null", "/dev/stdout", "/dev/stderr", "-"].includes(value)) return;
  if (/^&?[0-9]+$/.test(value)) return;
  if (value.startsWith(UNKNOWN_SENTINEL)) throw new Error(label + " to an unresolved target");
  const hit = wordIsProtected(value, ctx, ctx.forms);
  if (hit) throw new Error(label + " into protected path " + hit.form);
  const resolved = resolveWord(value, ctx);
  if (resolved === null) {
    if (value.includes("$")) throw new Error(label + " to an unresolved target");
    return;
  }
  if (ancestors) {
    // Removing, moving, or rewriting a directory that contains a protected
    // path is a protected write even though the directory itself is not a
    // policy entry (.claude, .rig, .github, the repo root).
    const entry = protectedMatchPath(resolved, ctx.rules, true);
    if (entry) throw new Error(label + " of protected ancestor " + entry);
  }
}

function wordIsAncestorProtected(value, ctx) {
  const resolved = resolveWord(value, ctx);
  if (resolved === null) return null;
  return protectedMatchPath(resolved, ctx.rules, true) || null;
}

function wordsOf(args) {
  return args.filter((token) => !token.op).map((token) => token.value);
}

function checkReader(name, args, ctx, scope) {
  const values = wordsOf(args);
  if (["cat", "head", "tail", "less", "shasum", "sha256sum", "stat", "ls",
       "tr", "cmp", "wc", "cut", "echo", "printf", "grep", "pwd"].includes(name)) return;
  if (name === "rg") {
    for (const value of values) {
      if (["--pre", "--pre-glob"].includes(value) || value.startsWith("--pre=")) {
        throw new Error("ripgrep preprocessor");
      }
    }
    return;
  }
  if (name === "sort") {
    for (let index = 0; index < values.length; index += 1) {
      const value = values[index];
      if (value === "-o" || value === "--output") {
        if (index + 1 < values.length) checkWritePath(values[index + 1], ctx, "sort output");
        else throw new Error("sort output without a target");
      } else if (value.startsWith("--output=")) {
        checkWritePath(value.split("=").slice(1).join("="), ctx, "sort output");
      } else if (value.startsWith("-o") && value.length > 2 && !value.startsWith("--")) {
        checkWritePath(value.slice(2), ctx, "sort output");
      } else if (value === "--compress-program" || value.startsWith("--compress-program=")) {
        throw new Error("sort compress program");
      }
    }
    return;
  }
  if (name === "diff") {
    for (const value of values) {
      if (value === "-o" || value === "--output" || value.startsWith("--output=")) {
        throw new Error("diff output file");
      }
      if (value.startsWith("-o") && value.length > 2 && !value.startsWith("--")) {
        throw new Error("diff output file");
      }
    }
    return;
  }
  if (name === "find") {
    const writeAction = values.some((value) => FIND_WRITE_ACTIONS.some((action) => value.startsWith(action)));
    if (writeAction) {
      const roots = [];
      for (const value of values) {
        if (value.startsWith("-") || value.startsWith("(") || value.startsWith("!") || value.startsWith(")")) break;
        roots.push(value);
      }
      for (const root of roots) checkWritePath(root, ctx, "find write action", true);
      if (scope) throw new Error("find write action");
    }
    return;
  }
  if (name === "sed") { checkSed(values, ctx); return; }
  if (name === "awk") { checkAwk(values); return; }
  throw new Error("command is not read-only");
}

function sedPrograms(values) {
  const programs = [];
  let explicit = false;
  for (let index = 0; index < values.length; index += 1) {
    const value = values[index];
    if (value === "-e" || value === "--expression") {
      if (index + 1 < values.length) programs.push(values[index + 1]);
      explicit = true;
      index += 1;
      continue;
    }
    if (value.startsWith("--expression=")) { programs.push(value.split("=").slice(1).join("=")); explicit = true; continue; }
    if (value.startsWith("-e") && value.length > 2) { programs.push(value.slice(2)); explicit = true; continue; }
    if (value === "-f" || value === "--file" || value.startsWith("--file=")
        || (value.startsWith("-f") && value.length > 2 && !value.startsWith("--"))) {
      throw new Error("sed script file");
    }
    if (value.startsWith("-")) continue;
    if (!explicit) { programs.push(value); explicit = true; }
  }
  return programs;
}

function sedWriteTargets(program) {
  const targets = [];
  let index = 0;
  let atCommand = true;
  while (index < program.length) {
    const char = program[index];
    if ("\n;{}".includes(char)) { atCommand = true; index += 1; continue; }
    if (" \t".includes(char)) { index += 1; continue; }
    if (atCommand) {
      if (char === "w" || char === "W") {
        const rest = program.slice(index + 1).replace(/^\s+/, "");
        const name = rest.split(/[\s;}]/)[0];
        if (name) targets.push(name);
        return targets;
      }
      if (char === "e") return ["__execute__"];
      if ("sSyY".includes(char)) {
        const delim = program[index + 1];
        if (!delim) return targets;
        let cursor = index + 2;
        let fields = 0;
        while (cursor < program.length && fields < 2) {
          if (program[cursor] === "\\") { cursor += 2; continue; }
          if (program[cursor] === delim) fields += 1;
          cursor += 1;
        }
        while (cursor < program.length && !";}\n".includes(program[cursor])) {
          if ("wWe".includes(program[cursor])) return ["__execute__"];
          cursor += 1;
        }
        index = cursor;
        atCommand = false;
        continue;
      }
      atCommand = false;
    }
    index += 1;
  }
  return targets;
}

function checkSed(values, ctx) {
  let inPlace = false;
  for (const value of values) {
    if (value === "--in-place" || value.startsWith("--in-place=") || /^-[^-]*i/.test(value)) {
      inPlace = true;
    }
  }
  for (const program of sedPrograms(values)) {
    const targets = sedWriteTargets(program);
    if (targets.includes("__execute__")) throw new Error("sed write or execute command");
    for (const target of targets) checkWritePath(target, ctx, "sed write");
  }
  if (inPlace) {
    for (const value of values) {
      if (value.startsWith("-")) continue;
      checkWritePath(value, ctx, "sed in-place edit");
    }
  }
}

function checkAwk(values) {
  let program = null;
  for (const value of values) {
    if (value === "-f" || value === "--file" || value.startsWith("--file=")
        || (value.startsWith("-f") && value.length > 2 && !value.startsWith("--"))) {
      throw new Error("awk script file");
    }
    if (["-i", "--include", "-E"].includes(value) || value.startsWith("--include=")) {
      throw new Error("awk include file");
    }
    if (value.startsWith("-")) continue;
    if (program === null) program = value;
  }
  if (program && /\bsystem\s*\(|\bgetline\b|\bprint[f]?\b[^\n;]*[>|]|\|/.test(program)) {
    throw new Error("awk program can write");
  }
}

function gitConfigExecutesExternal(ctx) {
  for (const query of [["--get", "diff.external"],
                       ["--get-regexp", "^diff\\..*\\.command$"],
                       ["--get-regexp", "^diff\\..*\\.textconv$"]]) {
    try {
      const output = execFileSync("git", ["-C", ctx.root, "config", ...query],
                                  { encoding: "utf8", timeout: 5000, stdio: ["ignore", "pipe", "ignore"] });
      if (output.trim()) return true;
    } catch (error) {
      if (error && typeof error.status === "number" && error.status === 1) continue;
      return true;
    }
  }
  return false;
}

function gitRefPreservesProtected(ref, ctx) {
  if (!ref || ref.startsWith("-") || ref.includes("$") || ref.includes(String.fromCharCode(96))) return false;
  try {
    const target = execFileSync("git", ["-C", ctx.root, "rev-parse", "--verify", "--quiet", ref + "^{commit}"],
                                { encoding: "utf8", timeout: 5000, stdio: ["ignore", "pipe", "ignore"] }).trim();
    const changed = execFileSync("git", ["-C", ctx.root, "diff", "--name-only", "-z", "--no-renames",
                                         "--no-ext-diff", "--no-textconv", "HEAD", target],
                                 { encoding: "utf8", timeout: 5000, stdio: ["ignore", "pipe", "ignore"] });
    return changed.split("\0").every((relative) => !relative
      || !protectedMatchPath(path.join(ctx.root, relative), ctx.rules));
  } catch {
    return false;
  }
}

function checkGitReset(rest) {
  // --soft moves only HEAD and --mixed updates only the index; neither
  // changes a working-tree file, so a protected path cannot be replaced.
  // Refuse the working-tree-changing modes and any unrecognized option.
  let optionsDone = false;
  for (const value of rest) {
    if (!optionsDone && value === "--") { optionsDone = true; continue; }
    if (optionsDone) continue;
    if (GIT_RESET_UNSAFE_FLAGS.has(value)) {
      throw new Error("git reset " + value + " can replace protected files; use "
        + "git reset --soft <commit> or git reset --mixed <commit> to "
        + "move history without changing working-tree files");
    }
    if (value.startsWith("--")) {
      if (!GIT_RESET_SAFE_FLAGS.has(value)) {
        throw new Error("git reset option " + value + " is not a proven safe "
          + "reset mode; use git reset --soft <commit> or "
          + "git reset --mixed <commit>");
      }
    } else if (value.startsWith("-") && value.length > 1) {
      if (![...value.slice(1)].every((char) => GIT_RESET_SAFE_SHORT.has(char))) {
        throw new Error("git reset option " + value + " is not a proven safe "
          + "reset mode; use git reset --soft <commit> or "
          + "git reset --mixed <commit>");
      }
    }
  }
}

function checkGit(values, ctx) {
  let index = 0;
  let subcommandIndex = null;
  while (index < values.length) {
    const value = values[index];
    if (value === "-C") { index += 2; continue; }
    if (value.startsWith("-C") && value.length > 2) { index += 1; continue; }
    if (value === "-c" || value === "--config-env" || value.startsWith("--config-env=")
        || (value.startsWith("-c") && value.length > 2)) throw new Error("git config override");
    if (["--git-dir", "--work-tree", "--namespace", "--exec-path", "--super-prefix"].includes(value)
        || ["--git-dir=", "--work-tree=", "--namespace=", "--exec-path=", "--super-prefix="]
          .some((prefix) => value.startsWith(prefix))) {
      throw new Error("git repository override");
    }
    if (["--no-pager", "--paginate", "--literal-pathspecs", "--no-replace-objects", "-P"].includes(value)) {
      index += 1;
      continue;
    }
    subcommandIndex = index;
    break;
  }
  if (subcommandIndex === null) throw new Error("git without a subcommand");
  const subcommand = values[subcommandIndex];
  const rest = values.slice(subcommandIndex + 1);
  if (subcommand === "clean") {
    const options = rest.includes("--") ? rest.slice(0, rest.indexOf("--")) : rest;
    const dryRun = options.some((value) => value === "--dry-run"
      || (value.startsWith("-") && !value.startsWith("--") && value.slice(1).includes("n")));
    if (options.length && dryRun) return;
    throw new Error("git clean can remove protected files");
  }
  if (subcommand === "reset") { checkGitReset(rest); return; }
  if (subcommand === "checkout" || subcommand === "switch") {
    const branchFlag = subcommand === "checkout" ? "-b" : "-c";
    if (rest.length === 2 && rest[0] === branchFlag) return;
    if (rest.length === 1 && gitRefPreservesProtected(rest[0], ctx)) return;
    throw new Error("git " + subcommand + " can replace protected files");
  }
  if (GIT_WRITE_SUBCOMMANDS.has(subcommand)) throw new Error("git write subcommand " + subcommand);
  if (!GIT_READ_SUBCOMMANDS.has(subcommand)) throw new Error("git subcommand " + subcommand);
  if (subcommand === "diff") {
    if (rest.some((value) => ["--ext-diff", "--textconv"].includes(value)
        || value.startsWith("--ext-diff=") || value.startsWith("--textconv="))) {
      throw new Error("git external diff");
    }
    if (!rest.includes("--no-ext-diff") && !rest.includes("--no-textconv")) {
      if (gitConfigExecutesExternal(ctx)) throw new Error("git diff with a config-defined external command");
    }
  }
  for (const value of rest) {
    if (value === "-o" || value === "--output" || value.startsWith("--output=")) {
      throw new Error("git output file");
    }
  }
}

function doctorFixAllowlisted(name, args, ctx) {
  const values = wordsOf(args);
  if (values.length < 2 || values[0] !== "doctor" || values[1] !== "fix") return false;
  let checkName = null;
  let confirmSeen = false;
  let jsonSeen = false;
  let index = 2;
  while (index < values.length) {
    const value = values[index];
    if (value === "--check") {
      if (checkName !== null || index + 1 >= values.length) return false;
      checkName = values[index + 1];
      if (!DOCTOR_FIX_CHECKS.has(checkName)) return false;
      index += 2;
      continue;
    }
    if (value === "--confirm") {
      if (confirmSeen) return false;
      confirmSeen = true;
    } else if (value === "--json") {
      if (jsonSeen) return false;
      jsonSeen = true;
    } else {
      return false;
    }
    index += 1;
  }
  if (checkName === null) return false;
  let lexical = String(name);
  if (lexical === "~") lexical = homedir();
  else if (lexical.startsWith("~/")) lexical = path.join(homedir(), lexical.slice(2));
  if (!path.isAbsolute(lexical)) lexical = path.join(ctx.cwd || ctx.root, lexical);
  lexical = path.normalize(lexical);
  const trusted = path.join(ctx.root, "bin", "rig");
  const manifest = path.join(ctx.rigDir, "memory", ".rig-manifest");
  try {
    const info = lstatSync(lexical);
    if (!info.isFile()) return false;
    if (canonicalPath(lexical) !== canonicalPath(trusted)) return false;
    const trustedInfo = lstatSync(trusted);
    if (!trustedInfo.isFile()) return false;
    const content = readFileSync(trusted);
    const manifestText = readFileSync(manifest, "utf8");
    let expected = null;
    for (const line of manifestText.split(/\r?\n/)) {
      const match = /^([0-9a-fA-F]{64})\s+bin\/rig$/.exec(line);
      if (match) {
        expected = match[1].toLowerCase();
        break;
      }
    }
    if (expected === null) return false;
    return createHash("sha256").update(content).digest("hex") === expected;
  } catch {
    return false;
  }
}

function checkRigCli(values) {
  if (!values.length) throw new Error("bin/rig without a subcommand");
  if (["--version", "--help", "-h", "version", "help"].includes(values[0])) return;
  if (values[0] === "doctor") {
    if (values.length > 1 && values[1] === "fix") {
      throw new Error("bin/rig doctor fix writes protected files");
    }
    return;
  }
  if (values[0] === "base-remote") return;
  if (values[0] === "config" && values.length > 1
      && ["get", "list", "show"].includes(values[1])) return;
  if (values[0] === "task" && values.length > 1 && values[1] === "inventory") return;
  if (values[0] === "session" && values.length > 1 && RIG_SESSION_READ.has(values[1])) return;
  throw new Error("bin/rig subcommand " + values[0]);
}

function checkRigConfig(values) {
  if (values.length && ["get", "list", "show"].includes(values[0])) return;
  throw new Error("rig-config write subcommand");
}

function scriptLanguage(consumer) {
  const lowered = consumer.toLowerCase();
  if (/(?<![a-z0-9_.-])(?:python3?|python)(?![a-z0-9_.-])/.test(lowered)) return "python";
  if (/(?<![a-z0-9_.-])node(?![a-z0-9_.-])/.test(lowered)) return "javascript";
  if (/(?<![a-z0-9_.-])(?:bash|sh|zsh|dash|ksh)(?![a-z0-9_.-])/.test(lowered)) return "shell";
  return "";
}

function codeWritesProtected(code, language, forms) {
  const strippedCode = quotedStripped(code);
  const references = forms.filter((entry) => entry.form
    && protectedFormInText(entry.form, strippedCode));
  if (!references.length) return "";
  const lines = code.split("\n");
  const tainted = new Set();
  for (const line of lines) {
    const match = /^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.+)$/.exec(line);
    if (match && references.some((entry) => protectedFormInText(entry.form, quotedStripped(match[2])))) {
      tainted.add(match[1]);
    }
  }
  for (let index = 0; index < lines.length; index += 1) {
    const window = lines.slice(Math.max(0, index - 2), index + 3).join("\n");
    const normalized = quotedStripped(window);
    const referenced = references.some((entry) => protectedFormInText(entry.form, normalized));
    const usedTainted = [...tainted].some((name) => new RegExp("\\b" + name + "\\b").test(window));
    if (!(referenced || usedTainted)) continue;
    if (language === "python") {
      if (PY_OPEN_WRITE.test(window) || PY_WRITE_CALL.test(window)) return "inline code writes a protected path";
      if (PY_SHELL_RUN.test(window) && PY_SHELL_WRITER.test(window)) return "inline code runs a writer on a protected path";
    } else if (language === "javascript" && JS_WRITE_CALL.test(window)) {
      return "inline code writes a protected path";
    }
  }
  return "";
}

function analyzeCode(text, language, depth, ctx) {
  if (depth > 6) return "nested code limit";
  if (text.length > 512000) return "inline code too large to inspect";
  return codeWritesProtected(text, language, ctx.forms);
}

function readScript(targetPath) {
  try {
    if (statSync(targetPath).size > 512000) return null;
    return readFileSync(targetPath, "utf8");
  } catch { return null; }
}

function analyzeHeredoc(doc, depth, env, ctx) {
  const language = scriptLanguage(doc.consumer);
  if (language === "shell") return analyzeScript(doc.body, depth + 1, env, ctx);
  if (language === "python" || language === "javascript") return analyzeCode(doc.body, language, depth + 1, ctx);
  if (!doc.quoted) {
    try {
      const stripped = stripSubstitutions(doc.body, true);
      for (const inner of stripped.inner) {
        const reason = analyzeScript(inner, depth + 1, env, ctx);
        if (reason) return reason;
      }
    } catch { return ""; }
  }
  return "";
}

function unresolvedInstallerWord(word) {
  const cleaned = String(word).replace(/^['"]|['"]$/g, "");
  return ["INSTALLER_SRC", "RIG_INSTALLER_SRC"].some((name) =>
    cleaned === "$" + name + "/install.sh" || cleaned === "${" + name + "}/install.sh");
}

function trustedInstallerScript(word, env, ctx) {
  const expanded = expandWord(word, env, ctx);
  if (expanded.unknown || expanded.value.includes("$") || expanded.value.includes("`")) return false;
  let value = expanded.value;
  if (value === "~") value = homedir();
  else if (value.startsWith("~/")) value = path.join(homedir(), value.slice(2));
  if (!path.isAbsolute(value)) {
    if (ctx.cwd == null) return false;
    value = path.join(ctx.cwd, value);
  }
  const lexical = path.normalize(value);
  try {
    const info = lstatSync(lexical);
    if (!info.isFile()) return false;
    const real = realpathSync(lexical);
    const root = path.dirname(real);
    if (path.basename(real) !== "install.sh") return false;
    if (!statSync(path.join(root, "templates", "project")).isDirectory()) return false;
    if (!lstatSync(path.join(root, "VERSION")).isFile()) return false;
    const header = readFileSync(real, "utf8").slice(0, 4096);
    return header.includes("The Rig installer");
  } catch {
    return false;
  }
}

function checkInterpreter(name, args, ctx, env, depth) {
  const values = wordsOf(args);
  if (values.length && values[0] === "-") return "";
  let index = 0;
  while (index < values.length && values[index].startsWith("-")) {
    const value = values[index];
    if (value === "--") { index += 1; break; }
    if (name.startsWith("python") && value === "-c") {
      return analyzeCode(values[index + 1] || "", "python", depth + 1, ctx);
    }
    if (name.startsWith("python") && value === "-m") return "python module execution";
    if (name.startsWith("python") && ["-B", "-u", "-E", "-s", "-S", "-q", "-I"].includes(value)) { index += 1; continue; }
    if (name.startsWith("python") && ["-W", "-X"].includes(value)) { index += 2; continue; }
    if (name === "node" && ["-e", "--eval", "-p", "--print"].includes(value)) {
      return analyzeCode(values[index + 1] || "", "javascript", depth + 1, ctx);
    }
    if (SHELL_INTERPRETERS.has(name) && value === "-c") {
      return analyzeScript(values[index + 1] || "", depth + 1, env, ctx);
    }
    if (value === "-") return "";
    return "unsupported interpreter option " + value;
  }
  if (index >= values.length) return "interpreter without a script";
  const script = values[index];
  if (script === "-") return "";
  if (SHELL_INTERPRETERS.has(name)) {
    const expanded = expandWord(script, env, ctx);
    if (expanded.unknown) {
      if (unresolvedInstallerWord(script)) return "";
    } else if (trustedInstallerScript(script, env, ctx)) {
      return "";
    }
  }
  const resolved = resolveWord(script, ctx);
  if (resolved === null) return "unresolved script path";
  const content = readScript(resolved);
  if (content === null) return "script could not be read";
  if (name.startsWith("python")) return analyzeCode(content, "python", depth + 1, ctx);
  if (name === "node") return analyzeCode(content, "javascript", depth + 1, ctx);
  return analyzeScript(content, depth + 1, env, ctx);
}

function checkHelperMode(values) {
  if (!values.length) return;
  if (["--list", "list", "--help", "-h"].includes(values[0])) return;
  if (values[0] === "--show" && values.length === 2) return;
  throw new Error("helper write mode " + values[0]);
}

function checkBashHelper(name, args, ctx, env, depth) {
  const values = wordsOf(args);
  if (!values.length) throw new Error("shell without a script");
  if (values[0] === "-c") return analyzeScript(values[1] || "", depth + 1, env, ctx);
  const resolved = resolveWord(values[0], ctx);
  const helper = canonicalPath(path.join(ctx.rigDir, "contextual-tips.sh"));
  if (resolved === helper) { checkHelperMode(values.slice(1)); return ""; }
  return checkInterpreter(name, args, ctx, env, depth);
}

function inScope(args, ctx, env) {
  for (const token of args) {
    if (token.op) continue;
    for (const name of ctx.tainted) {
      if (token.value.includes("$" + name) || token.value.includes("${" + name)) return true;
    }
    const expanded = expandWord(token.value, env, ctx);
    if (expanded.unknown) continue;
    if (wordIsProtected(expanded.value, ctx, ctx.forms)) return true;
  }
  return false;
}

function hasAncestorArg(args, ctx, env) {
  for (const token of args) {
    if (token.op) continue;
    const expanded = expandWord(token.value, env, ctx);
    if (expanded.unknown) continue;
    if (wordIsAncestorProtected(expanded.value, ctx)) return true;
  }
  return false;
}

function splitAssign(word) {
  if (!word.includes("=")) return null;
  const index = word.indexOf("=");
  const name = word.slice(0, index);
  if (!/^[A-Za-z_][A-Za-z0-9_]*\+?$/.test(name)) return null;
  return { name: name.replace(/\+$/, ""), value: word.slice(index + 1) };
}

function inferSubstitution(inner, env, ctx) {
  const normalized = inner.trim().replace(/\s+/g, " ");
  if (/^git\s+(-C\s+\S+\s+)?rev-parse\s+--show-toplevel$/.test(normalized)) return ctx.root;
  if (/^git\s+(-C\s+\S+\s+)?rev-parse\s+--git-path\s+\S+$/.test(normalized)) {
    return path.join(ctx.root, ".git", normalized.split(" ").pop());
  }
  if (normalized === "pwd" || normalized === "pwd -P") return ctx.cwd;
  if (/^mktemp(\s|$)/.test(normalized)) return TEMP_SENTINEL;
  if (/rig-path\.py/.test(normalized)) return ctx.rigDir;
  if (/^cat\s+\S*rigpath\S*$/.test(normalized)) return ctx.rigDir;
  return null;
}

function expandWord(word, env, ctx) {
  if (word.includes("RIGSUB")) {
    const match = /^RIGSUB(\d+)$/.exec(word);
    if (match) {
      const number = Number(match[1]);
      const substitutions = ctx.substitutions || [];
      if (Number.isInteger(number) && number < substitutions.length) {
        const inferred = inferSubstitution(substitutions[number], env, ctx);
        if (inferred !== null) return { value: inferred, unknown: false };
      }
    }
    return { value: UNKNOWN_SENTINEL, unknown: true };
  }
  let unknown = false;
  let value = word;
  let result = "";
  let index = 0;
  while (index < value.length) {
    const char = value[index];
    if (char !== "$") { result += char; index += 1; continue; }
    let body = "";
    if (value.startsWith("${", index)) {
      const end = value.indexOf("}", index + 2);
      if (end < 0) { unknown = true; result += UNKNOWN_SENTINEL; break; }
      body = value.slice(index + 2, end);
      index = end + 1;
    } else {
      const match = /^\$([A-Za-z_][A-Za-z0-9_]*)/.exec(value.slice(index));
      if (!match) { result += char; index += 1; continue; }
      body = match[1];
      index += match[0].length;
    }
    let name = body;
    let fallback = null;
    let alt = null;
    let strip = null;
    for (const operator of [":-", ":+", "%", "#"]) {
      const position = body.indexOf(operator);
      if (position > 0) {
        name = body.slice(0, position);
        const rest = body.slice(position + operator.length);
        if (operator === ":-") fallback = rest;
        else if (operator === ":+") alt = rest;
        else strip = operator;
        break;
      }
    }
    if (name.endsWith("[@]") || name.endsWith("[*]")) name = name.slice(0, -3);
    if (alt !== null) { result += alt; continue; }
    let current = env[name];
    if (current == null && ["HOME", "PWD", "TMPDIR"].includes(name)) {
      current = { HOME: homedir(), PWD: ctx.cwd, TMPDIR: "/tmp" }[name];
    }
    if (current == null) {
      if (fallback !== null) current = fallback;
      else { unknown = true; result += UNKNOWN_SENTINEL; continue; }
    }
    if (strip === "%") current = current.replace(/\r+$/, "");
    result += current;
  }
  return { value: result, unknown };
}

function checkSimple(stmt, ctx, env, depth) {
  let index = 0;
  while (index < stmt.length) {
    const token = stmt[index];
    if (token.op) break;
    const assignment = splitAssign(token.value);
    if (!assignment) break;
    const { name, value } = assignment;
    if (index + 1 < stmt.length && stmt[index + 1].op && stmt[index + 1].value === "(") {
      let cursor = index + 2;
      let level = 1;
      const elements = [];
      while (cursor < stmt.length && level) {
        if (stmt[cursor].op && stmt[cursor].value === "(") level += 1;
        else if (stmt[cursor].op && stmt[cursor].value === ")") level -= 1;
        else if (level === 1 && !stmt[cursor].op) elements.push(stmt[cursor].value);
        cursor += 1;
      }
      ctx.tainted.delete(name);
      for (const element of elements) {
        const expanded = expandWord(element, env, ctx);
        if (!expanded.unknown && wordIsProtected(expanded.value, ctx, ctx.forms)) {
          ctx.tainted.add(name);
          break;
        }
      }
      env[name] = null;
      index = cursor;
      continue;
    }
    if (value.startsWith("RIGSUB")) {
      const number = Number(value.replace(/[^0-9]/g, ""));
      const inner = Number.isInteger(number) && number < ctx.substitutions.length
        ? ctx.substitutions[number] : "";
      env[name] = inferSubstitution(inner, env, ctx);
    } else {
      const expanded = expandWord(value, env, ctx);
      env[name] = expanded.unknown ? null : expanded.value.replace(/^['"]|['"]$/g, "");
    }
    index += 1;
  }
  if (index >= stmt.length) return;
  if (!stmt[index].op && ["export", "local", "declare", "readonly", "typeset"].includes(stmt[index].value)) {
    for (const token of stmt.slice(index + 1)) {
      if (token.op) continue;
      const assignment = splitAssign(token.value);
      if (assignment) {
        const expanded = expandWord(assignment.value, env, ctx);
        env[assignment.name] = expanded.unknown ? null : expanded.value.replace(/^['"]|['"]$/g, "");
      }
    }
    return;
  }
  let hasInput = false;
  const commandTokens = [];
  let cursor = index;
  while (cursor < stmt.length) {
    const token = stmt[cursor];
    if (token.op) {
      if ([">", ">>", ">|", "&>", "<>", ">&"].includes(token.value)) {
        const rawTarget = cursor + 1 < stmt.length ? stmt[cursor + 1].value : "";
        if (token.value === ">&" && (/^[0-9]+$/.test(rawTarget) || rawTarget === "-")) {
          cursor += 2;
          continue;
        }
        const expanded = expandWord(rawTarget, env, ctx);
        if (expanded.unknown) throw new Error("output redirection to an unresolved target");
        checkWritePath(expanded.value, ctx, "output redirection");
        cursor += 2;
        continue;
      }
      if (["<", "<<<"].includes(token.value)) { hasInput = true; cursor += 2; continue; }
      cursor += 1;
      continue;
    }
    if (/^[0-9]+$/.test(token.value) && cursor + 1 < stmt.length && stmt[cursor + 1].op
        && [">", ">>", ">|", "&>", "<>", ">&", "<", "<<"].includes(stmt[cursor + 1].value)) {
      cursor += 1;
      continue;
    }
    commandTokens.push(token);
    cursor += 1;
  }
  if (!commandTokens.length) return;
  for (const token of commandTokens) {
    const expanded = expandWord(token.value, env, ctx);
    if (expanded.unknown) continue;
    const raw = token.raw;
    let inner = raw;
    if (inner.length >= 2 && inner[0] === inner[inner.length - 1] && (inner[0] === "'" || inner[0] === '"')) {
      inner = inner.slice(1, -1);
    }
    if ((inner.includes("'") || inner.includes('"')) && wordIsExactProtected(expanded.value, ctx, ctx.forms)) {
      throw new Error("quote-spliced protected name " + expanded.value);
    }
  }
  const nameToken = commandTokens[0];
  const expandedName = expandWord(nameToken.value, env, ctx);
  if (expandedName.unknown || !expandedName.value) return;
  const name = expandedName.value;
  const base = path.basename(name);
  const args = commandTokens.slice(1);
  if (name === "cd" || name === "pushd") {
    const targetToken = args.find((token) => !token.op && !token.value.startsWith("-"));
    if (!targetToken) { ctx.cwd = null; return; }
    const expanded = expandWord(targetToken.value, env, ctx);
    ctx.cwd = expanded.unknown ? null : resolveWord(expanded.value, ctx);
    return;
  }
  if (name === "popd") { ctx.cwd = null; return; }
  if (["exit", "return", "break", "continue", ":", "true", "false", "pwd",
       "test", "[", "[["].includes(name)) return;
  if (name === "read") {
    if (hasInput) {
      for (const token of args) {
        if (!token.op && !token.value.startsWith("-") && token.value) { env[token.value] = ctx.rigDir; break; }
      }
    }
    return;
  }
  if (name === "source" || name === ".") {
    const values = wordsOf(args);
    if (!values.length) return;
    const resolved = resolveWord(values[0], ctx);
    const content = resolved ? readScript(resolved) : null;
    if (content === null) {
      if (inScope(args, ctx, env)) throw new Error("sourced script could not be read");
      return;
    }
    const reason = analyzeScript(content, depth + 1, env, ctx);
    if (reason) throw new Error(reason);
    return;
  }
  if (RIG_READ_HELPERS.has(name)) return;
  const scope = inScope(args, ctx, env);
  if (WRAPPER_COMMANDS.has(name)) {
    const values = wordsOf(args);
    if (name === "command" && (values[0] === "-v" || values[0] === "-V")) return;
    if (scope || hasAncestorArg(args, ctx, env)) throw new Error("wrapper prefix " + name);
    return;
  }
  if (name === "git") {
    const targets = [];
    const values = args.filter((token) => !token.op);
    for (let index = 0; index < values.length; index += 1) {
      const value = values[index].value;
      if (value === "-C") { index += 1; continue; }
      if (value.startsWith("-C")) continue;
      targets.push(values[index]);
    }
    if (scope || hasAncestorArg(targets, ctx, env)
        || values.some((token) => ["clean", "reset", "checkout", "switch"].includes(token.value))) {
      checkGit(wordsOf(args), ctx);
    }
    return;
  }
  if (base === "python3" || base === "python") {
    const reason = checkInterpreter(base, args, ctx, env, depth);
    if (reason) throw new Error(reason);
    return;
  }
  if (base === "node") {
    const reason = checkInterpreter("node", args, ctx, env, depth);
    if (reason) throw new Error(reason);
    return;
  }
  if (["bash", "sh", "zsh", "dash", "ksh"].includes(name)) {
    const reason = checkBashHelper(name, args, ctx, env, depth);
    if (reason) throw new Error(reason);
    return;
  }
  if (base === "rig" || name === "bin/rig" || name === "./bin/rig" || name.endsWith("/bin/rig")) {
    const values = wordsOf(args);
    if (values[0] === "doctor" && values[1] === "fix") {
      if (!doctorFixAllowlisted(name, args, ctx)) {
        throw new Error("bin/rig doctor fix writes protected files");
      }
      return;
    }
    if (scope) checkRigCli(values);
    return;
  }
  if (base === "rig-config" || name === "bin/rig-config" || name.endsWith("/bin/rig-config")) {
    if (scope) checkRigConfig(wordsOf(args));
    return;
  }
  if (base === "rig-tracker-config.py") {
    if (scope && wordsOf(args)[0] !== "show") throw new Error("rig-tracker-config write subcommand");
    return;
  }
  if (base === "rig-path.py") return;
  if (READ_ONLY_COMMANDS.has(name)) {
    const findWrite = name === "find" && args.some((token) => !token.op
      && FIND_WRITE_ACTIONS.some((action) => token.value.startsWith(action)));
    if (scope || findWrite) checkReader(name, args, ctx, scope);
    return;
  }
  if (WRITE_COMMANDS.has(name)) { checkWriter(name, args, ctx, env); return; }
  if (scope || wordIsProtected(name, ctx, ctx.forms)) throw new Error("command is not read-only");
}

function attachedShortTarget(value) {
  // cp/mv/install/ln accept -tDIR and cp accepts clusters such as -DtDIR.
  if (!value.startsWith("-") || value.startsWith("--") || value === "-") return null;
  const body = value.slice(1);
  for (let index = 0; index < body.length; index += 1) {
    if (body[index] === "t") return body.slice(index + 1);
  }
  return null;
}

function checkWriter(name, args, ctx, env) {
  const values = args.filter((token) => !token.op).map((token) => token.value);
  let directory = null;
  const consumed = new Set();
  if (["cp", "mv", "install", "ln", "rsync", "scp"].includes(name)) {
    for (let position = 0; position < values.length; position += 1) {
      const value = values[position];
      if (value === "-t" || value === "--target-directory") {
        if (position + 1 < values.length) {
          directory = values[position + 1];
          consumed.add(position + 1);
        }
        consumed.add(position);
      } else if (value.startsWith("--target-directory=")) {
        directory = value.split("=").slice(1).join("=");
        consumed.add(position);
      } else if (["cp", "mv", "install", "ln"].includes(name)) {
        const attached = attachedShortTarget(value);
        if (attached !== null) {
          consumed.add(position);
          if (attached) directory = attached;
          else if (position + 1 < values.length) {
            directory = values[position + 1];
            consumed.add(position + 1);
          }
        }
      }
    }
  }
  const positionals = values.filter((value, position) => !consumed.has(position) && !value.startsWith("-"));
  const recursive = values.some((value) => ["-r", "-R", "-a", "--recursive", "--archive"].includes(value)
    || (/^-[A-Za-z]*[rRa]/.test(value) && !value.startsWith("--")));
  const checks = [];
  if (name === "mv") {
    const destination = directory !== null ? directory : (positionals.length ? positionals[positionals.length - 1] : null);
    if (destination !== null) checks.push([destination, false]);
    const sources = directory === null && positionals.length ? positionals.slice(0, -1) : positionals;
    for (const source of sources) checks.push([source, true]);
  } else if (name === "ln") {
    for (const value of positionals) checks.push([value, true]);
  } else if (["cp", "install", "rsync", "scp"].includes(name)) {
    const destination = directory !== null ? directory : (positionals.length ? positionals[positionals.length - 1] : null);
    if (destination !== null) {
      // cp into the project root creates one child per source. Check those
      // children so an ordinary `cp -r /tmp/x .` stays allowed while copying
      // a protected basename (or an ancestor of one) is still refused.
      const expandedDestination = expandWord(destination, env, ctx);
      const resolvedDestination = expandedDestination.unknown ? null : resolveWord(expandedDestination.value, ctx);
      if (name === "cp" && recursive && resolvedDestination === canonicalPath(ctx.root)) {
        const sources = directory === null ? positionals.slice(0, -1) : positionals;
        for (const source of sources) {
          const expanded = expandWord(source, env, ctx);
          if (expanded.unknown) throw new Error("cp write to an unresolved source");
          if (expanded.value.endsWith("/") || expanded.value.endsWith("/.")
              || expanded.value.endsWith("/..") || [".", ".."].includes(expanded.value)) {
            checks.push([destination, true]);
            continue;
          }
          const basename = path.basename(expanded.value.replace(/\/+$/, ""));
          checks.push([path.join(ctx.root, basename), true]);
        }
      } else {
        checks.push([destination, recursive]);
      }
    }
  } else if (name === "dd") {
    for (const value of values) {
      if (value.startsWith("of=")) checks.push([value.split("=").slice(1).join("="), false]);
    }
  } else if (["rm", "rmdir", "chmod", "chown", "chgrp", "shred", "truncate", "setfacl", "chattr"].includes(name)) {
    for (const value of positionals) checks.push([value, true]);
  } else {
    for (const value of positionals) checks.push([value, false]);
  }
  for (const [target, ancestors] of checks) {
    const expanded = expandWord(target, env, ctx);
    checkWritePath(expanded.value, ctx, name + " write", ancestors);
  }
}

function collectSimple(tokens, index) {
  const stmt = [];
  while (index < tokens.length) {
    const token = tokens[index];
    if (token.op && [";", "&&", "||", "|", "&", "\n", "(", ")"].includes(token.value)) {
      if (token.value === "(" && stmt.length && !stmt[stmt.length - 1].op
          && /^[A-Za-z_][A-Za-z0-9_]*\+?=$/.test(stmt[stmt.length - 1].value)) {
        let level = 0;
        while (index < tokens.length) {
          stmt.push(tokens[index]);
          if (tokens[index].op && tokens[index].value === "(") level += 1;
          else if (tokens[index].op && tokens[index].value === ")") {
            level -= 1;
            if (level === 0) { index += 1; break; }
          }
          index += 1;
        }
        continue;
      }
      break;
    }
    if (!token.op && STRUCTURE_WORDS.has(token.value)) {
      if (stmt.length) break;
      index += 1;
      continue;
    }
    stmt.push(token);
    index += 1;
  }
  return { stmt, index };
}

function skipTest(tokens, index) {
  const opener = tokens[index].value;
  const closer = opener === "[[" ? "]]" : "]";
  let level = 1;
  index += 1;
  while (index < tokens.length) {
    const token = tokens[index];
    if (!token.op && token.value === opener) level += 1;
    else if (!token.op && token.value === closer) {
      level -= 1;
      if (level === 0) return index + 1;
    }
    index += 1;
  }
  return index;
}

function walkCase(tokens, index, ctx, env, depth) {
  while (index < tokens.length && !(!tokens[index].op && tokens[index].value === "in")) index += 1;
  index += 1;
  let expectingPattern = true;
  while (index < tokens.length) {
    const token = tokens[index];
    if (!token.op && token.value === "esac") return index + 1;
    if (expectingPattern) {
      while (index < tokens.length && !(tokens[index].op && tokens[index].value === ")")) index += 1;
      index += 1;
      expectingPattern = false;
      continue;
    }
    if (token.op) {
      if (token.value === ";" && index + 1 < tokens.length && tokens[index + 1].op
          && tokens[index + 1].value === ";") {
        index += 2;
        expectingPattern = true;
        continue;
      }
      index += 1;
      continue;
    }
    if (STRUCTURE_WORDS.has(token.value)) { index += 1; continue; }
    if (token.value === "for") {
      while (index < tokens.length && !(!tokens[index].op && tokens[index].value === "do")) index += 1;
      continue;
    }
    if (token.value === "case") { index = walkCase(tokens, index + 1, ctx, env, depth); continue; }
    const collected = collectSimple(tokens, index);
    index = collected.index;
    if (!collected.stmt.length) { index += 1; continue; }
    checkSimple(collected.stmt, ctx, env, depth);
  }
  return index;
}

function walkTokens(tokens, ctx, env, depth) {
  let index = 0;
  const scopes = [];
  while (index < tokens.length) {
    const token = tokens[index];
    if (token.op) {
      if (token.value === "(") {
        if (index + 1 < tokens.length && tokens[index + 1].op && tokens[index + 1].value === "(") {
          index += 2;
          while (index < tokens.length && !(tokens[index].op && tokens[index].value === ")"
                 && index + 1 < tokens.length && tokens[index + 1].op && tokens[index + 1].value === ")")) {
            index += 1;
          }
          index += 2;
          continue;
        }
        scopes.push(ctx.cwd);
        index += 1;
        continue;
      }
      if (token.value === ")") { ctx.cwd = scopes.length ? scopes.pop() : null; index += 1; continue; }
      index += 1;
      continue;
    }
    if (token.value === "[" || token.value === "[[") { index = skipTest(tokens, index); continue; }
    if (token.value === "for") {
      while (index < tokens.length && !(!tokens[index].op && tokens[index].value === "do")) index += 1;
      continue;
    }
    if (token.value === "case") { index = walkCase(tokens, index + 1, ctx, env, depth); continue; }
    if (STRUCTURE_WORDS.has(token.value)) { index += 1; continue; }
    if (index + 3 < tokens.length && tokens[index + 1].op && tokens[index + 1].value === "("
        && tokens[index + 2].op && tokens[index + 2].value === ")"
        && tokens[index + 3].op && tokens[index + 3].value === "{") {
      index += 4;
      continue;
    }
    const collected = collectSimple(tokens, index);
    index = collected.index;
    if (!collected.stmt.length) { index += 1; continue; }
    checkSimple(collected.stmt, ctx, env, depth);
  }
}

function analyzeScript(text, depth, env, ctx) {
  if (depth > 6) return "nested script limit";
  if (text.length > 1024000) return "script too large to inspect";
  const heredocs = stripHeredocs(text);
  const clean = ansiCDecode(stripComments(heredocs.clean));
  let placeholder;
  let substitutions;
  try {
    const stripped = stripSubstitutions(clean);
    placeholder = stripped.placeholder;
    substitutions = stripped.inner;
  } catch { return "unparseable shell quoting"; }
  let tokens;
  try { tokens = shellLex(placeholder); } catch { return "unparseable shell quoting"; }
  const local = { ...env };
  const innerCtx = { ...ctx, substitutions, tainted: new Set() };
  for (const token of tokens) {
    if (token.op) continue;
    const assignment = splitAssign(token.value);
    if (!assignment) continue;
    const { name, value } = assignment;
    if (value.startsWith("RIGSUB")) {
      const number = Number(value.replace(/[^0-9]/g, ""));
      if (Number.isInteger(number) && number < substitutions.length) {
        local[name] = inferSubstitution(substitutions[number], local, innerCtx);
      }
      continue;
    }
    if (value.includes("$")) continue;
    local[name] = value.replace(/^['"]|['"]$/g, "");
  }
  for (const inner of substitutions) {
    const reason = analyzeScript(inner, depth + 1, local, innerCtx);
    if (reason) return reason;
  }
  try { walkTokens(tokens, innerCtx, local, depth); } catch (error) {
    if (error instanceof Error) return error.message;
    throw error;
  }
  for (const doc of heredocs.docs) {
    const reason = analyzeHeredoc(doc, depth, local, innerCtx);
    if (reason) return reason;
  }
  return "";
}

function protectedAccess(command, { root, rigDir, rules, cwd }) {
  const forms = protectedForms(root, rigDir, rules);
  const ctx = { root, rigDir, rules, forms, cwd, substitutions: [], tainted: new Set() };
  const seed = { REPO: root, RIG_DIR: rigDir, PWD: cwd, HOME: homedir(), TMPDIR: "/tmp" };
  const env = globalThis.process?.env || {};
  for (const envName of ["INSTALLER_SRC", "RIG_INSTALLER_SRC"]) {
    if (env[envName]) seed[envName] = env[envName];
  }
  let reason = "";
  try {
    reason = analyzeScript(command, 0, seed, ctx);
  } catch {
    const hit = protectedReference(command, forms);
    return hit ? { reason: protectedLabel(hit.raw, root, rigDir) + " (uninspectable command)",
                    category: "protected-path" } : null;
  }
  if (!reason) return null;
  let category = "protected-path";
  if (reason.startsWith("unsupported interpreter option ")) {
    category = "unsupported-interpreter-option";
  } else if (reason.startsWith("git reset ")) {
    category = "unsafe-git-reset";
  }
  const hit = protectedReference(command, forms);
  const message = hit ? protectedLabel(hit.raw, root, rigDir) + ": " + reason : reason;
  return { reason: message, category };
}

/**
 * Decide a shell command against the protected-path read allowlist.
 * Exported so the shared verdict table can run the same decision the runtime
 * hook uses, without booting OpenCode.
 */
export function decideBash(command, { root, rigDir, rules, cwd }) {
  const refusal = protectedAccess(command, { root, rigDir, rules, cwd });
  if (!refusal) return { deny: false, reason: null, category: null };
  const hints = {
    "unsupported-interpreter-option":
      " Only documented interpreter options are accepted; use Python -I for isolated mode and pass inline code with -c so the script body is inspected.",
    "unsafe-git-reset":
      " Use git reset --soft <commit> or git reset --mixed <commit> to move history without changing working-tree files.",
    "protected-path":
      " Use the read tool to inspect the file; a change requires a human or /rig-self-improve.",
  };
  return {
    deny: true,
    reason: refusal.reason + (hints[refusal.category] || hints["protected-path"]),
    category: refusal.category,
  };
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
      ? { deny: true, supported: Boolean(supported), version, reason: decision.reason,
          category: decision.category || "protected-path" }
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

// The comment lexer `npm run check:comments` reads the tree with.
//
// This is a port of the scanner in `tools/comment-audit.mjs` from the audit
// that justified the experiment (see docs/experiments/comment-discipline.md).
// The audit's report validates it two ways: its Python half matched CPython's
// tokenizer and `ast` exactly on 79 files, and its TypeScript/JavaScript half
// reconciled every surviving `//` and `/*` in comment-blanked source against
// strings, template literals and regex literals. Keeping the same algorithm is
// the cheapest way to inherit that validation.
//
// What changed in the port:
//
//   * Python and SQL are dropped. This repository has neither: `git ls-files`
//     holds `.ts .js .mjs .sh .css` and no `.py`/`.sql`, so their scanners would
//     be dead code that still had to be trusted.
//   * The scanners return `codeText` (comments blanked, newlines kept) only.
//     The audit also kept token offsets for its ±4-line context printing; that
//     is `readContext` below.
//   * Nothing here classifies, samples or decides. This module only answers
//     "what are the comment units in this tree", so the policy in
//     `comment-policy.ts` can be read and tested on its own.
//
// A **unit** is the audit's definition, kept deliberately: one maximal run of
// same-marker full-line comments, one block comment, or one trailing comment on
// a code line. Trailing comments never merge, because two annotations on two
// statements are two claims; counting units rather than lines is what stops a
// ten-line paragraph from outvoting a one-line comment ten times over.

import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
import { join, relative } from "node:path";

export type CommentLang = "js" | "css" | "sh";
export type CommentKind = "line" | "block";

export interface CommentUnit {
  /** Path relative to the scanned root, with forward slashes. */
  file: string;
  startLine: number;
  endLine: number;
  kind: CommentKind;
  /** True when nothing but whitespace precedes the marker on its line. */
  ownLine: boolean;
  /** The unit's text: marker stripped, runs joined with newlines. */
  text: string;
  /** sha256 of `text`, so a baseline entry survives a move but not an edit. */
  textSha: string;
  lang: CommentLang;
}

export interface Inventory {
  root: string;
  files: string[];
  units: CommentUnit[];
}

/** The extensions the audit counted, which is exactly this repository's tree. */
export const IN_SCOPE_EXTENSIONS = [".ts", ".js", ".mjs", ".sh", ".css"] as const;

const LANG_BY_EXT: Record<string, CommentLang> = {
  ".ts": "js",
  ".js": "js",
  ".mjs": "js",
  ".css": "css",
  ".sh": "sh",
};

// Pinned third-party code and other checkouts are not this tree's prose. The
// audit excluded the same directories, and `web/vendor/` is hash-checked by
// test/vendor.test.ts: counting minified library text as first-party comments
// would put someone else's three comments in the population.
const EXCLUDES = [
  /(^|\/)node_modules\//,
  /(^|\/)web\/vendor\//,
  /(^|\/)\.worktrees\//,
  /(^|\/)\.pi\/git\//,
];

interface Token {
  start: number;
  end: number;
  startLine: number;
  endLine: number;
  kind: CommentKind;
  ownLine: boolean;
  text: string;
}

interface ScanResult {
  tokens: Token[];
  codeText: string;
}

export function sha256(text: string): string {
  return createHash("sha256").update(text).digest("hex");
}

function lineLookup(text: string): (pos: number) => number {
  const starts = [0];
  for (let i = 0; i < text.length; i++) if (text.charCodeAt(i) === 10) starts.push(i + 1);
  return (pos) => {
    let lo = 0;
    let hi = starts.length - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      const at = starts[mid] ?? 0;
      if (at <= pos) lo = mid;
      else hi = mid - 1;
    }
    return lo + 1;
  };
}

function onlyWhitespaceBefore(text: string, i: number): boolean {
  const start = text.lastIndexOf("\n", i - 1) + 1;
  for (let k = start; k < i; k++) {
    const c = text.charAt(k);
    if (c !== " " && c !== "\t" && c !== "\r" && c !== "\f" && c !== "\v") return false;
  }
  return true;
}

function blankComments(text: string, spans: Array<{ start: number; end: number }>): string {
  if (spans.length === 0) return text;
  const chars = text.split("");
  for (const { start, end } of spans) {
    for (let k = start; k < end; k++) if (chars[k] !== "\n") chars[k] = " ";
  }
  return chars.join("");
}

/** Collects units as the scanner walks. `i` is the marker, `j` the exclusive
 *  end, so the text is everything after `markerLength` — including a block
 *  comment's closing `*\/`, which keeps offsets easy to reason about. */
function makeSink(text: string) {
  const lineOf = lineLookup(text);
  const tokens: Token[] = [];
  const spans: Array<{ start: number; end: number }> = [];
  return {
    tokens,
    spans,
    push(i: number, j: number, markerLength: number, kind: CommentKind): void {
      // A CR owned by a CRLF checkout is not part of the comment: text hashes,
      // and therefore baseline entries, must not depend on line endings.
      const body = text.slice(i + markerLength, j).replace(/\r$/, "");
      tokens.push({
        start: i,
        end: j,
        startLine: lineOf(i),
        endLine: lineOf(Math.max(i, j - 1)),
        kind,
        ownLine: onlyWhitespaceBefore(text, i),
        text: body,
      });
      spans.push({ start: i, end: j });
    },
  };
}

// ---------------------------------------------------------------------------
// TypeScript / JavaScript / ESM: `//`, `/* *\/`, quoted strings, template
// literals with `${…}` nesting, and regex literals.
// ---------------------------------------------------------------------------

function scanJs(text: string): ScanResult {
  const sink = makeSink(text);
  const n = text.length;
  const isWordChar = (c: string): boolean => /[A-Za-z0-9_$]/.test(c);
  const regexPunct = new Set("(,=:[!&|?{};+-*%~^<>".split(""));
  const regexWords = new Set(
    "return typeof case do else in of new delete void throw instanceof yield await".split(" "),
  );
  let i = 0;
  let prevSig = ""; // last significant char outside comments and strings
  let prevWord = "";

  function skipTemplateExpr(from: number): number {
    let j = from;
    let depth = 1;
    while (j < n) {
      const c = text.charAt(j);
      if (c === "\\") {
        j += 2;
        continue;
      }
      // A `${…}` holds ordinary code, comments included: web/ templates put
      // explanatory `//` blocks inside these interpolations.
      if (c === "/" && text.charAt(j + 1) === "/") {
        let k = j + 2;
        while (k < n && text.charAt(k) !== "\n") k++;
        sink.push(j, k, 2, "line");
        j = k;
        continue;
      }
      if (c === "/" && text.charAt(j + 1) === "*") {
        let k = j + 2;
        while (k < n && !(text.charAt(k) === "*" && text.charAt(k + 1) === "/")) k++;
        const end = Math.min(k + 2, n);
        sink.push(j, end, 2, "block");
        j = end;
        continue;
      }
      if (c === '"' || c === "'" || c === "`") {
        j = skipString(j, c);
        continue;
      }
      if (c === "{") depth++;
      else if (c === "}") {
        depth--;
        if (depth === 0) return j + 1;
      }
      j++;
    }
    return j;
  }

  function skipString(from: number, quote: string): number {
    let j = from + 1;
    while (j < n) {
      const c = text.charAt(j);
      if (c === "\\") {
        j += 2;
        continue;
      }
      if (c === "\n") {
        // Unterminated single/double-quoted string: stop at the newline rather
        // than swallowing the rest of the file. Template literals may span.
        j++;
        if (quote !== "`") return j;
        continue;
      }
      if (c === quote) return j + 1;
      if (quote === "`" && c === "$" && text.charAt(j + 1) === "{") {
        j = skipTemplateExpr(j + 2);
        continue;
      }
      j++;
    }
    return j;
  }

  function skipRegex(from: number): number {
    let j = from + 1;
    let inClass = false;
    while (j < n) {
      const c = text.charAt(j);
      if (c === "\\") {
        j += 2;
        continue;
      }
      if (c === "\n") return j;
      if (c === "[") inClass = true;
      else if (c === "]") inClass = false;
      else if (c === "/" && !inClass) {
        j++;
        while (j < n && /[a-z]/i.test(text.charAt(j))) j++;
        return j;
      }
      j++;
    }
    return j;
  }

  while (i < n) {
    const c = text.charAt(i);
    if (c === "/" && text.charAt(i + 1) === "/") {
      let j = i + 2;
      while (j < n && text.charAt(j) !== "\n") j++;
      sink.push(i, j, 2, "line");
      i = j;
      continue;
    }
    if (c === "/" && text.charAt(i + 1) === "*") {
      let j = i + 2;
      while (j < n && !(text.charAt(j) === "*" && text.charAt(j + 1) === "/")) j++;
      const end = Math.min(j + 2, n);
      sink.push(i, end, 2, "block");
      i = end;
      continue;
    }
    if (c === "/" && (prevSig === "" || regexPunct.has(prevSig) || regexWords.has(prevWord))) {
      i = skipRegex(i);
      prevSig = ")";
      prevWord = "";
      continue;
    }
    if (c === '"' || c === "'" || c === "`") {
      i = skipString(i, c);
      prevSig = c;
      prevWord = "";
      continue;
    }
    if (isWordChar(c)) {
      let j = i;
      while (j < n && isWordChar(text.charAt(j))) j++;
      prevWord = text.slice(i, j);
      prevSig = "a";
      i = j;
      continue;
    }
    if (!/\s/.test(c)) {
      prevSig = c;
      prevWord = "";
    }
    i++;
  }
  return { tokens: sink.tokens, codeText: blankComments(text, sink.spans) };
}

// ---------------------------------------------------------------------------
// CSS: `/* … *\/`, with quoted strings skipped.
// ---------------------------------------------------------------------------

function scanCss(text: string): ScanResult {
  const sink = makeSink(text);
  const n = text.length;
  let i = 0;
  while (i < n) {
    const c = text.charAt(i);
    if (c === "/" && text.charAt(i + 1) === "*") {
      let j = i + 2;
      while (j < n && !(text.charAt(j) === "*" && text.charAt(j + 1) === "/")) j++;
      const end = Math.min(j + 2, n);
      sink.push(i, end, 2, "block");
      i = end;
      continue;
    }
    if (c === '"' || c === "'") {
      let j = i + 1;
      while (j < n && text.charAt(j) !== c) j += text.charAt(j) === "\\" ? 2 : 1;
      i = j + 1;
      continue;
    }
    i++;
  }
  return { tokens: sink.tokens, codeText: blankComments(text, sink.spans) };
}

// ---------------------------------------------------------------------------
// POSIX shell: `#` comments (only at the start of a word), quoting, and
// heredocs, whose bodies are generated data rather than comments in the script.
// ---------------------------------------------------------------------------

function scanShell(text: string): ScanResult {
  const sink = makeSink(text);
  const n = text.length;
  let i = 0;
  let wordStart = true;
  const heredocs: Array<{ text: string; stripTabs: boolean }> = []; // pending, oldest first

  const skipHeredocBody = (from: number): number => {
    const delim = heredocs.shift();
    let j = from;
    while (j < n && delim !== undefined) {
      let e = text.indexOf("\n", j);
      if (e === -1) e = n;
      const body = text.slice(j, e).replace(/\r$/, "");
      const candidate = delim.stripTabs ? body.replace(/^\t+/, "") : body;
      j = Math.min(e + 1, n);
      if (candidate === delim.text) break;
    }
    return j;
  };

  while (i < n) {
    const c = text.charAt(i);
    if (c === "\n") {
      i++;
      // A heredoc's body begins on the line after the `<<DELIM` line.
      if (heredocs.length > 0) i = skipHeredocBody(i);
      wordStart = true;
      continue;
    }
    if (c === " " || c === "\t" || c === "\r") {
      wordStart = true;
      i++;
      continue;
    }
    if (c === "#" && wordStart) {
      let j = i;
      while (j < n && text.charAt(j) !== "\n") j++;
      sink.push(i, j, 1, "line");
      i = j;
      continue;
    }
    if (c === "'") {
      let j = i + 1;
      while (j < n && text.charAt(j) !== "'") j++;
      i = j + 1;
      wordStart = false;
      continue;
    }
    if (c === '"') {
      let j = i + 1;
      while (j < n && text.charAt(j) !== '"') j += text.charAt(j) === "\\" ? 2 : 1;
      i = j + 1;
      wordStart = false;
      continue;
    }
    if (c === "\\") {
      i += 2;
      continue;
    }
    if (c === "<" && text.charAt(i + 1) === "<" && text.charAt(i + 2) !== "<") {
      let j = i + 2;
      let stripTabs = false;
      if (text.charAt(j) === "-") {
        stripTabs = true;
        j++;
      }
      while (j < n && (text.charAt(j) === " " || text.charAt(j) === "\t")) j++;
      let delim = "";
      if (text.charAt(j) === '"' || text.charAt(j) === "'") {
        const q = text.charAt(j++);
        while (j < n && text.charAt(j) !== q) delim += text.charAt(j++);
        j++;
      } else {
        while (j < n && /[A-Za-z0-9_@.]/.test(text.charAt(j))) delim += text.charAt(j++);
      }
      if (delim) heredocs.push({ text: delim, stripTabs });
      i = j;
      wordStart = false;
      continue;
    }
    if (c === ";" || c === "|" || c === "&" || c === "(" || c === ")" || c === "{" || c === "}") {
      wordStart = true;
      i++;
      continue;
    }
    wordStart = false;
    i++;
  }
  return { tokens: sink.tokens, codeText: blankComments(text, sink.spans) };
}

function scanFile(text: string, lang: CommentLang): ScanResult {
  switch (lang) {
    case "js":
      return scanJs(text);
    case "css":
      return scanCss(text);
    case "sh":
      return scanShell(text);
  }
}

/**
 * Build one file's units. `file` is only recorded on the unit, so a caller can
 * scan in-memory text for a test without inventing a path.
 */
export function buildUnits(file: string, text: string, lang: CommentLang): CommentUnit[] {
  const scan = scanFile(text, lang);
  const tokens = [...scan.tokens].sort((a, b) => a.start - b.start);
  const merged: Array<Omit<CommentUnit, "textSha" | "lang">> = [];

  for (const tok of tokens) {
    const last = merged[merged.length - 1];
    const mergeable =
      tok.kind === "line" &&
      tok.ownLine &&
      last !== undefined &&
      last.kind === "line" &&
      last.ownLine &&
      last.endLine + 1 === tok.startLine;
    if (mergeable && last !== undefined) {
      last.endLine = tok.endLine;
      last.text += "\n" + tok.text;
      continue;
    }
    merged.push({
      file,
      startLine: tok.startLine,
      endLine: tok.endLine,
      kind: tok.kind,
      ownLine: tok.ownLine,
      text: tok.text,
    });
  }

  return merged.map((unit) => ({ ...unit, textSha: sha256(unit.text), lang }));
}

/** Every comment unit in the given files, in path order. */
export function scanFiles(root: string, files: readonly string[]): Inventory {
  const units: CommentUnit[] = [];
  for (const file of [...files].sort()) {
    const lang = LANG_BY_EXT[file.slice(file.lastIndexOf("."))];
    if (lang === undefined) continue;
    const text = readFileSync(join(root, file), "utf8");
    units.push(...buildUnits(file, text, lang));
  }
  return { root, files: [...files].sort(), units };
}

function trackedFiles(root: string): string[] {
  try {
    const out = execFileSync("git", ["ls-files", "-z"], {
      cwd: root,
      encoding: "utf8",
      maxBuffer: 64 * 1024 * 1024,
      stdio: ["ignore", "pipe", "pipe"],
    });
    return out.split("\0").filter(Boolean);
  } catch {
    // Not a git checkout (a fixture tree, or a tarball): fall back to the
    // files on disk so the check still has something to read.
    const found: string[] = [];
    const walk = (dir: string): void => {
      for (const entry of readdirSync(join(root, dir), { withFileTypes: true })) {
        const rel = dir === "" ? entry.name : `${dir}/${entry.name}`;
        if (EXCLUDES.some((re) => re.test(rel))) continue;
        if (entry.isDirectory()) walk(rel);
        else if (entry.isFile()) found.push(rel);
      }
    };
    walk("");
    return found;
  }
}

/**
 * The whole tracked tree, filtered the way the audit filtered it: `git ls-files`
 * only, so an untracked or ignored file cannot leak into the population.
 */
export function scanTree(root: string): Inventory {
  const inScope = trackedFiles(root)
    .filter((rel) => (IN_SCOPE_EXTENSIONS as readonly string[]).includes(rel.slice(rel.lastIndexOf("."))))
    .filter((rel) => !EXCLUDES.some((re) => re.test(rel)))
    .sort();
  const inventory = scanFiles(root, inScope);
  return { ...inventory, root };
}

/** The unit's source with `context` lines either side, for a labelling pass. */
export function readContext(root: string, unit: CommentUnit, context = 4): string {
  const text = readFileSync(join(root, unit.file), "utf8");
  const lines = text.split("\n");
  const from = Math.max(1, unit.startLine - context);
  const to = Math.min(lines.length, unit.endLine + context);
  const shown: string[] = [];
  for (let n = from; n <= to; n++) {
    const mark = n >= unit.startLine && n <= unit.endLine ? ">" : " ";
    shown.push(`${mark} ${String(n).padStart(5)} ${lines[n - 1] ?? ""}`);
  }
  return shown.join("\n");
}

/** A unit's stable id across runs, content-addressed like the audit's. */
export function unitId(unit: CommentUnit): string {
  return sha256(`${unit.file}:${unit.startLine}`).slice(0, 8);
}

/** `path` relative to `root`, forwards-slashed, for messages. */
export function relativePath(root: string, file: string): string {
  return relative(root, join(root, file)).split("\\").join("/");
}

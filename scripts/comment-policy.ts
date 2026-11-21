// The policy `npm run check:comments` enforces, and its decision numbers.
//
// The experiment this implements is docs/experiments/comment-discipline.md: a
// comment that announces a dodge must name an owner and an expiry, and the list
// of ones that do not may only shrink. Nothing here bans a comment: an ordinary
// comment is not read by this module at all, and a declared one passes.
//
// Two rules shape the trigger, both taken from the audit that justified the
// experiment:
//
//   * **The trigger must sit in the unit's first sentence.** The audit
//     classified a unit by its *primary assertion*, not by content share, which
//     is how it could call a 26-line module header an invariant while one of its
//     paragraphs justified a redundancy. A header that mentions the word in
//     passing is a contract; a comment that opens with it is defending a shape.
//     `firstSentenceLine` is the mechanical approximation of that rule.
//   * **The lexicon is fixed for the experiment's duration.** Every number in
//     the baseline is a ratio over this exact pattern, so widening it mid-flight
//     would silently restate the baseline and the win condition. Extending it is
//     a new experiment, not a maintenance change.

import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import type { CommentUnit, Inventory } from "./comment-scan.ts";
import { readContext, unitId } from "./comment-scan.ts";

/**
 * The words this codebase uses when it names a dodge rather than a rule.
 *
 * `defensive` is deliberately narrow: "Parse a cache file defensively" is a
 * description of a tolerant parser, not a defence of an odd shape, while
 * "Defensive only: the parser refuses first" is the shape under experiment.
 * A bare `temporary` is out for the same reason (a temporary *directory* is a
 * mechanic); `temporarily` is in, because "temporarily skip" is a dodge.
 */
export const TRIGGER_RE =
  /\bwork[ -]?around\b|\bhack(?:s|ed|y)?\b|\bkludge\b|\bband[ -]aid\b|\b(?:FIXME|XXX)\b|\bfor now\b|\btemporarily\b|\bbackstop\b|\b(?:defensive(?:ly)? only|only (?:a|as a) defensive)\b|\bin case\b|\buntil then\b/i;

/** The declaration syntax. One line, greppable, identical in `//`, `/*` and `#`. */
export const TRAILER_RE = /WORKAROUND\(\s*owner:\s*([^,)]*?)\s*,\s*expires:\s*([^,)]*?)\s*\)/;

/** A task id (AGENTS.md tells commits to use them), a handle, or an issue. */
const OWNER_RE = /^(?:P\d+-\d+[a-z]?|@[a-z0-9][a-z0-9-]*|#\d+)$/i;

const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

/** The most prose a declaration may be missing and still count as a defence. */
export const MIN_PROSE_WORDS = 8;

/** How far out an expiry may be. A year is a decision to keep the shape. */
export const MAX_HORIZON_DAYS = 365;

const DAY = 24 * 60 * 60 * 1000;

/** `YYYY-MM-DD` in UTC, so two machines agree. */
export function isoDate(date: Date): string {
  return date.toISOString().slice(0, 10);
}

function parseDay(value: string): number | undefined {
  if (!DATE_RE.test(value)) return undefined;
  const at = Date.parse(`${value}T00:00:00Z`);
  return Number.isNaN(at) ? undefined : at;
}

/**
 * The unit's first sentence-bearing line: the first line with prose on it,
 * after the `*` gutter a block comment carries. A unit whose trigger is only in
 * a later line is a contract with a passing mention, not a defence.
 */
export function firstSentenceLine(text: string): string {
  for (const line of text.split("\n")) {
    const stripped = line.replace(/^[\s*]+/, "").replace(/[\s*]+$/, "");
    if (stripped !== "") return stripped;
  }
  return "";
}

/** Does this unit announce a dodge, by the fixed lexicon? */
export function announces(unit: CommentUnit): boolean {
  return TRIGGER_RE.test(firstSentenceLine(unit.text));
}

/** The declaration's prose, with the trailer and comment markers removed. */
export function proseOf(text: string): string {
  return text
    .replace(TRAILER_RE, " ")
    .replace(/\/\*|\*\/|^\s*\/\/|^\s*#/gm, " ")
    .replace(/^\s*\*/gm, " ");
}

export function proseWords(text: string): number {
  return (proseOf(text).match(/[A-Za-z][A-Za-z'’-]*/g) ?? []).length;
}

export interface Declaration {
  /** The text the trailer declares itself to be about. */
  owner: string;
  expires: string;
}

export function findDeclaration(text: string): Declaration | undefined {
  const match = TRAILER_RE.exec(text);
  if (match === null) return undefined;
  return { owner: (match[1] ?? "").trim(), expires: (match[2] ?? "").trim() };
}

/**
 * Why a declaration is not acceptable, or `undefined` when it is. A declared
 * unit is never baselinable, so every reason here is a hard failure: an expired
 * or malformed declaration is exactly the state the experiment exists to stop.
 */
export function declarationProblem(
  unit: CommentUnit,
  today: Date,
  horizonDays: number = MAX_HORIZON_DAYS,
): string | undefined {
  const declaration = findDeclaration(unit.text);
  if (declaration === undefined) {
    return "announces a dodge with no WORKAROUND(owner: …, expires: YYYY-MM-DD) line";
  }
  if (!OWNER_RE.test(declaration.owner)) {
    return `owner "${declaration.owner}" is not a task id (P5-04), a handle (@name) or an issue (#123)`;
  }
  const expiresAt = parseDay(declaration.expires);
  if (expiresAt === undefined) {
    return `expires "${declaration.expires}" is not a YYYY-MM-DD date`;
  }
  const todayAt = Date.parse(`${isoDate(today)}T00:00:00Z`);
  if (expiresAt < todayAt) {
    return `expired on ${declaration.expires}: fix the shape or re-justify it with a new date`;
  }
  if (expiresAt - todayAt > horizonDays * DAY) {
    return `expires ${declaration.expires} is more than ${horizonDays} days out: an indefinite dodge is a decision, not a comment`;
  }
  const words = proseWords(unit.text);
  if (words < MIN_PROSE_WORDS) {
    return `the declaration has ${words} words of prose beside it; ${MIN_PROSE_WORDS} are needed to name the defect`;
  }
  return undefined;
}

// ---------------------------------------------------------------------------
// The ratchet
// ---------------------------------------------------------------------------

export interface BaselineEntry {
  file: string;
  /** Best-effort line, refreshed by `--prune`; the match is on file + text hash. */
  line: number;
  textSha: string;
}

export interface Baseline {
  schema: number;
  method: string;
  recordedAt: string;
  entries: BaselineEntry[];
}

export const BASELINE_SCHEMA = 1;

export function emptyBaseline(today: Date): Baseline {
  return { schema: BASELINE_SCHEMA, method: "scripts/comment-discipline.ts", recordedAt: isoDate(today), entries: [] };
}

export function loadBaseline(path: string): Baseline {
  const raw = readFileSync(path, "utf8");
  const parsed = JSON.parse(raw) as Partial<Baseline>;
  if (parsed.schema !== BASELINE_SCHEMA) {
    throw new Error(`${path}: schema ${String(parsed.schema)} is not ${BASELINE_SCHEMA}`);
  }
  if (!Array.isArray(parsed.entries)) throw new Error(`${path}: entries is not an array`);
  const entries: BaselineEntry[] = [];
  for (const entry of parsed.entries) {
    if (typeof entry?.file !== "string" || typeof entry.textSha !== "string" || typeof entry.line !== "number") {
      throw new Error(`${path}: an entry needs file, line and textSha`);
    }
    entries.push({ file: entry.file, line: entry.line, textSha: entry.textSha });
  }
  return {
    schema: BASELINE_SCHEMA,
    method: typeof parsed.method === "string" ? parsed.method : "scripts/comment-discipline.ts",
    recordedAt: typeof parsed.recordedAt === "string" ? parsed.recordedAt : "",
    entries,
  };
}

function keyOf(file: string, textSha: string): string {
  return `${file}\0${textSha}`;
}

export interface Finding {
  unit: CommentUnit;
  reason: string;
}

export interface InspectResult {
  units: number;
  announced: number;
  declaredValid: number;
  declaredBroken: number;
  baselined: number;
  /** Announced and undeclared, minus the baselined ones: these fail the check. */
  violations: Finding[];
  /** Declared but not acceptable: never baselinable, so these also fail. */
  broken: Finding[];
  /** Baseline rows whose unit no longer violates: they must be pruned. */
  stale: BaselineEntry[];
  /** Announced ÷ units, the experiment's headline share. */
  share: number;
  /** Rows still in the baseline after this run (the ratchet's position). */
  baselineSize: number;
}

/**
 * Classify the tree against the baseline. A **declared** unit is judged and
 * either passes or fails; a declared unit can never be baselined, which is what
 * makes an expiry date load-bearing. An **undeclared** unit passes only if it
 * is in the baseline, and every baseline row must still match one — so the
 * baseline can shrink but never silently grow.
 */
export function inspect(
  inventory: Inventory,
  options: { baseline: Baseline; today: Date; horizonDays?: number },
): InspectResult {
  const wanted = new Set(options.baseline.entries.map((entry) => keyOf(entry.file, entry.textSha)));
  const live = new Set<string>();
  const violations: Finding[] = [];
  const broken: Finding[] = [];
  let announced = 0;
  let declaredValid = 0;
  let declaredBroken = 0;
  let baselined = 0;

  for (const unit of inventory.units) {
    if (!announces(unit)) continue;
    announced++;
    const declaration = findDeclaration(unit.text);
    if (declaration !== undefined) {
      const problem = declarationProblem(unit, options.today, options.horizonDays);
      if (problem === undefined) {
        declaredValid++;
      } else {
        declaredBroken++;
        broken.push({ unit, reason: problem });
      }
      continue;
    }
    const key = keyOf(unit.file, unit.textSha);
    if (wanted.has(key)) {
      baselined++;
      live.add(key);
      continue;
    }
    violations.push({ unit, reason: declarationProblem(unit, options.today, options.horizonDays) ?? "needs a declaration" });
  }

  const stale = options.baseline.entries.filter((entry) => !live.has(keyOf(entry.file, entry.textSha)));
  return {
    units: inventory.units.length,
    announced,
    declaredValid,
    declaredBroken,
    baselined,
    violations,
    broken,
    stale,
    share: inventory.units.length === 0 ? 0 : announced / inventory.units.length,
    baselineSize: options.baseline.entries.length - stale.length,
  };
}

/** Everything currently undeclared, in path order: a fresh baseline. */
export function buildBaseline(inventory: Inventory, today: Date): Baseline {
  const entries: BaselineEntry[] = [];
  for (const unit of inventory.units) {
    if (!announces(unit)) continue;
    if (findDeclaration(unit.text) !== undefined) continue;
    entries.push({ file: unit.file, line: unit.startLine, textSha: unit.textSha });
  }
  const baseline = emptyBaseline(today);
  baseline.entries = entries;
  return baseline;
}

/**
 * The ratchet's only write: drop rows that no longer match, refresh the line
 * numbers of the rest. It never adds a row — growing the baseline means deleting
 * the file and recording a new one, which is a reviewable act, not a repair.
 */
export function pruneBaseline(inventory: Inventory, baseline: Baseline): Baseline {
  const current = new Map<string, CommentUnit>();
  for (const unit of inventory.units) {
    if (!announces(unit) || findDeclaration(unit.text) !== undefined) continue;
    current.set(keyOf(unit.file, unit.textSha), unit);
  }
  const entries: BaselineEntry[] = [];
  for (const entry of baseline.entries) {
    const unit = current.get(keyOf(entry.file, entry.textSha));
    if (unit === undefined) continue;
    entries.push({ file: entry.file, line: unit.startLine, textSha: entry.textSha });
  }
  return { ...baseline, entries };
}

// ---------------------------------------------------------------------------
// The sampled gate
// ---------------------------------------------------------------------------
//
// The lexicon only reaches the dodges that announce themselves. The audit's
// method — a 30-unit draw read with source context and classified — is what can
// see the rest, so the experiment's win condition needs it at the end. The draw
// and the label join live here so the decision is a command, not prose.

/** sfc32 seeded from a published string: reproducible in any JS engine. */
function seededRng(seed: string): () => number {
  const digest = createHash("sha256").update(seed).digest();
  let a = digest.readUInt32LE(0);
  let b = digest.readUInt32LE(4);
  let c = digest.readUInt32LE(8);
  let d = digest.readUInt32LE(12);
  return () => {
    a >>>= 0;
    b >>>= 0;
    c >>>= 0;
    d >>>= 0;
    let t = (a + b) | 0;
    a = b ^ (b >>> 9);
    b = (c + (c << 3)) | 0;
    c = (c << 21) | (c >>> 11);
    d = (d + 1) | 0;
    t = (t + d) | 0;
    c = (c + t) | 0;
    return (t >>> 0) / 4294967296;
  };
}

/** A uniform draw over the inventory, sorted by id so the seed is the only input. */
export function drawUnits(inventory: Inventory, size: number, seed: string): CommentUnit[] {
  // One hash per unit, not one per comparison: `unitId` is a sha256, and a
  // comparator that recomputes it turns a 3,600-unit draw into 40,000 digests.
  const keyed = inventory.units.map((unit) => ({ id: unitId(unit), unit }));
  keyed.sort((one, two) => (one.id < two.id ? -1 : one.id > two.id ? 1 : 0));
  const random = seededRng(seed);
  for (let i = keyed.length - 1; i > 0; i--) {
    const j = Math.floor(random() * (i + 1));
    const at = keyed[i];
    const other = keyed[j];
    if (at === undefined || other === undefined) continue;
    keyed[i] = other;
    keyed[j] = at;
  }
  return keyed.slice(0, size).map((entry) => entry.unit);
}

export const SAMPLE_CLASSES = ["I", "E", "WJ", "N"] as const;
export type SampleClass = (typeof SAMPLE_CLASSES)[number];

export interface LabelEntry {
  id: string;
  file: string;
  textSha: string;
  class: SampleClass;
  why: string;
}

export interface Labels {
  schema: number;
  seed: string;
  size: number;
  entries: LabelEntry[];
}

export interface SampleReport {
  drawn: number;
  labelled: number;
  problems: string[];
  counts: Record<SampleClass, number>;
  workaroundShare: number;
  /** WJ units with no acceptable declaration: the gate's real question. */
  undeclaredWorkarounds: Finding[];
}

/**
 * Join a labels file to the draw it was taken from. A label is pinned to the
 * unit's text hash, so an edit after labelling fails the join instead of
 * quietly changing a number — the audit's rule, kept.
 */
export function inspectLabels(
  inventory: Inventory,
  labels: Labels,
  today: Date,
  horizonDays: number = MAX_HORIZON_DAYS,
): SampleReport {
  const drawn = drawUnits(inventory, labels.size, labels.seed);
  const problems: string[] = [];
  const byId = new Map(labels.entries.map((entry) => [entry.id, entry]));
  const counts: Record<SampleClass, number> = { I: 0, E: 0, WJ: 0, N: 0 };
  const undeclaredWorkarounds: Finding[] = [];
  let labelled = 0;

  for (const unit of drawn) {
    const id = unitId(unit);
    const entry = byId.get(id);
    if (entry === undefined) {
      problems.push(`${unit.file}:${unit.startLine} (${id}) has no label`);
      continue;
    }
    if (entry.textSha !== unit.textSha) {
      problems.push(`${unit.file}:${unit.startLine} (${id}) changed since it was labelled`);
      continue;
    }
    if (!SAMPLE_CLASSES.includes(entry.class)) {
      problems.push(`${unit.file}:${unit.startLine} (${id}) has class "${String(entry.class)}"`);
      continue;
    }
    counts[entry.class]++;
    labelled++;
    if (entry.class === "WJ" && declarationProblem(unit, today, horizonDays) !== undefined) {
      undeclaredWorkarounds.push({
        unit,
        reason: declarationProblem(unit, today, horizonDays) ?? "needs a declaration",
      });
    }
  }
  return {
    drawn: drawn.length,
    labelled,
    problems,
    counts,
    workaroundShare: drawn.length === 0 ? 0 : counts.WJ / drawn.length,
    undeclaredWorkarounds,
  };
}

/** Read a labels file, with its own shape checks separate from the join. */
export function loadLabels(path: string): Labels {
  const parsed = JSON.parse(readFileSync(path, "utf8")) as Partial<Labels>;
  if (typeof parsed.seed !== "string" || typeof parsed.size !== "number" || !Array.isArray(parsed.entries)) {
    throw new Error(`${path}: needs seed, size and entries`);
  }
  return {
    schema: typeof parsed.schema === "number" ? parsed.schema : 1,
    seed: parsed.seed,
    size: parsed.size,
    entries: parsed.entries as LabelEntry[],
  };
}

/** The draw, printed for a reader: id, path, class-able text and context. */
export function formatDraw(root: string, units: readonly CommentUnit[], context: number): string {
  const blocks: string[] = [];
  for (const unit of units) {
    blocks.push(
      `--- ${unitId(unit)}  ${unit.file}:${unit.startLine}-${unit.endLine}  [${unit.kind}]\n` +
        readContext(root, unit, context),
    );
  }
  return blocks.join("\n\n");
}

/** Control files a labels pass needs to know about, for `--help` and messages. */
export function labelsExample(): string {
  return JSON.stringify(
    {
      schema: 1,
      seed: "comment-discipline-v1",
      size: 30,
      entries: [{ id: "0123abcd", file: "src/server/app.ts", textSha: "…", class: "WJ", why: "one clause" }],
    },
    null,
    2,
  );
}

/** Kept for the report: the baseline's path is a literal in one place. */
export const BASELINE_PATH = "scripts/comment-discipline-baseline.json";

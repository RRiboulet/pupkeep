// `npm run check:comments` — the gate for docs/experiments/comment-discipline.md.
//
//   npm run check:comments                     check the tree; exit 1 on a violation
//   npm run check:comments -- --json           the same numbers, machine-readable
//   npm run check:comments -- --prune          drop baseline rows that no longer match
//   npm run check:comments -- --init-baseline  record a new baseline (refuses to overwrite)
//   npm run check:comments -- --draw 30        print a sample to classify by hand
//   npm run check:comments -- --labels f.json  join that sample's labels and report
//
// The check is the experiment's intervention: a comment that announces a dodge
// must carry `WORKAROUND(owner: …, expires: YYYY-MM-DD)` and name the defect in
// prose beside it. Existing ones are baselined, and the baseline may only
// shrink. Nothing else about a comment is inspected — there is no blanket ban,
// no line budget and no suppression allowance.
//
// Exit codes: 0 pass, 1 the gate fails (a violation, a broken declaration, a
// stale baseline row, or a labels file that does not join), 2 usage or I/O.

import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import { dirname, isAbsolute, join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { scanTree } from "./comment-scan.ts";
import {
  BASELINE_PATH,
  MIN_PROSE_WORDS,
  buildBaseline,
  drawUnits,
  emptyBaseline,
  formatDraw,
  inspect,
  inspectLabels,
  isoDate,
  labelsExample,
  loadBaseline,
  loadLabels,
  pruneBaseline,
  type Baseline,
  type Finding,
  type InspectResult,
} from "./comment-policy.ts";

const USAGE = `pupkeep comment discipline — a declared dodge is owned and expiring

Usage: npm run check:comments -- [options]

  --root <dir>        scan another checkout (default: this one)
  --today <date>      judge expiry against YYYY-MM-DD (default: today, UTC)
  --baseline <file>   baseline path (default: ${BASELINE_PATH})
  --json              print the report as JSON
  --prune             remove baseline rows that no longer match; never adds
  --init-baseline     write a baseline from the current tree; refuses to overwrite
  --draw <n>          print n comment units with context, for classification
  --seed <string>     seed for --draw (default: comment-discipline-v1)
  --context <n>       source lines around a drawn unit (default: 4)
  --labels <file>     join a labels file to its draw and report the WJ share

A declaration is one line inside the unit:

  // WORKAROUND(owner: P5-04, expires: 2027-01-15) The parser refuses a stored
  // list, so validate before writing: a refused document fails the next boot.

owner: a task id (P5-04), a handle (@name) or an issue (#123). expires: a future
date within 365 days. At least ${MIN_PROSE_WORDS} words of prose must name the
defect the shape avoids.

Labels, for the sampled gate at the end of the experiment:

${labelsExample()}
`;

function fatal(message: string): never {
  process.stderr.write(`check:comments: ${message}\n`);
  process.exit(2);
}

interface Options {
  root: string;
  today: Date;
  baselinePath: string;
  json: boolean;
  prune: boolean;
  initBaseline: boolean;
  draw: number | undefined;
  seed: string;
  context: number;
  labelsPath: string | undefined;
}

function readOptions(argv: readonly string[]): Options {
  const parsed = parseArgs({
    args: [...argv],
    options: {
      root: { type: "string" },
      today: { type: "string" },
      baseline: { type: "string" },
      json: { type: "boolean", default: false },
      prune: { type: "boolean", default: false },
      "init-baseline": { type: "boolean", default: false },
      draw: { type: "string" },
      seed: { type: "string", default: "comment-discipline-v1" },
      context: { type: "string", default: "4" },
      labels: { type: "string" },
      help: { type: "boolean", default: false },
    },
    strict: true,
    allowPositionals: false,
  });
  if (parsed.values.help === true) {
    process.stdout.write(USAGE);
    process.exit(0);
  }
  const root = parsed.values.root === undefined ? process.cwd() : resolve(parsed.values.root);
  const todayText = parsed.values.today ?? isoDate(new Date());
  const today = new Date(`${todayText}T00:00:00Z`);
  if (Number.isNaN(today.getTime())) fatal(`--today ${todayText} is not a YYYY-MM-DD date`);
  const drawText = parsed.values.draw;
  const draw = drawText === undefined ? undefined : Number(drawText);
  if (draw !== undefined && (!Number.isInteger(draw) || draw < 1)) {
    fatal(`--draw ${String(drawText)} is not a positive integer`);
  }
  const context = Number(parsed.values.context);
  if (!Number.isInteger(context) || context < 0) fatal(`--context ${String(parsed.values.context)} is not a whole number`);
  const requested = parsed.values.baseline;
  return {
    root,
    today,
    baselinePath: requested === undefined ? join(root, BASELINE_PATH) : isAbsolute(requested) ? requested : join(root, requested),
    json: parsed.values.json,
    prune: parsed.values.prune,
    initBaseline: parsed.values["init-baseline"],
    draw,
    seed: parsed.values.seed,
    context,
    labelsPath: parsed.values.labels === undefined ? undefined : resolve(parsed.values.labels),
  };
}

function percent(share: number): string {
  return `${(share * 100).toFixed(2)}%`;
}

function findings(list: readonly Finding[]): string[] {
  return list.map((item) => `  ${item.unit.file}:${item.unit.startLine}\n    ${item.reason}`);
}

function humanReport(
  result: InspectResult,
  files: number,
  baselinePath: string,
  baseline: Baseline,
): string[] {
  const lines = [
    `comment-discipline: ${files} files, ${result.units} comment units`,
    `  announce a dodge ${result.announced} (${percent(result.share)} of units) · declared and acceptable ${result.declaredValid} · broken declarations ${result.declaredBroken} · baselined ${result.baselined}`,
    `  baseline ${baselinePath}: ${result.baselineSize} rows, recorded ${baseline.recordedAt || "never"}`,
  ];
  if (result.violations.length > 0) {
    lines.push("", `new undeclared dodges (${result.violations.length}):`, ...findings(result.violations));
    lines.push("", "  fix: declare each one with an owner and an expiry, or state the rule instead.");
  }
  if (result.broken.length > 0) {
    lines.push("", `declarations that do not hold (${result.broken.length}):`, ...findings(result.broken));
  }
  if (result.stale.length > 0) {
    lines.push("", `baseline rows that no longer match (${result.stale.length}):`);
    for (const entry of result.stale) lines.push(`  ${entry.file}:${entry.line}`);
    lines.push("  fix: npm run check:comments -- --prune   (the baseline only shrinks)");
  }
  const ok = result.violations.length === 0 && result.broken.length === 0 && result.stale.length === 0;
  lines.push("", ok ? "check: pass" : "check: FAIL");
  return lines;
}

function writeJson(path: string, value: unknown): void {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, `${JSON.stringify(value, null, 2)}\n`, "utf8");
}

function main(): number {
  const opts = readOptions(process.argv.slice(2));
  const inventory = scanTree(opts.root);

  if (opts.draw !== undefined) {
    const size = Math.min(opts.draw, inventory.units.length);
    const drawn = drawUnits(inventory, size, opts.seed);
    process.stdout.write(`${formatDraw(opts.root, drawn, opts.context)}\n`);
    process.stdout.write(
      `\n${size} of ${inventory.units.length} units · seed "${opts.seed}" · classify each as I, E, WJ or N, then write the labels file\n`,
    );
    return 0;
  }

  if (opts.labelsPath !== undefined) {
    if (!existsSync(opts.labelsPath)) fatal(`${opts.labelsPath} does not exist`);
    const labels = loadLabels(opts.labelsPath);
    const sample = inspectLabels(inventory, labels, opts.today);
    const lines = [
      `comment-discipline sample: ${sample.labelled}/${sample.drawn} labelled · seed "${labels.seed}"`,
      `  I ${sample.counts.I} · E ${sample.counts.E} · WJ ${sample.counts.WJ} · N ${sample.counts.N}`,
      `  WJ share ${percent(sample.workaroundShare)}`,
    ];
    if (sample.problems.length > 0) {
      lines.push("", ...sample.problems.map((problem) => `  ${problem}`));
    }
    if (sample.undeclaredWorkarounds.length > 0) {
      lines.push("", `WJ units without an acceptable declaration (${sample.undeclaredWorkarounds.length}):`);
      lines.push(...findings(sample.undeclaredWorkarounds));
    }
    const ok = sample.problems.length === 0 && sample.undeclaredWorkarounds.length === 0;
    lines.push("", ok ? "sample: pass" : "sample: FAIL");
    process.stdout.write(`${lines.join("\n")}\n`);
    return ok ? 0 : 1;
  }

  if (opts.initBaseline) {
    if (existsSync(opts.baselinePath)) {
      fatal(`${opts.baselinePath} exists; the baseline only shrinks (use --prune, or delete it deliberately)`);
    }
    const baseline = buildBaseline(inventory, opts.today);
    writeJson(opts.baselinePath, baseline);
    const share = inventory.units.length === 0 ? 0 : baseline.entries.length / inventory.units.length;
    process.stdout.write(
      `recorded ${baseline.entries.length} baseline rows in ${opts.baselinePath}\n` +
        `${baseline.entries.length} announced dodges of ${inventory.units.length} comment units (${percent(share)})\n`,
    );
    return 0;
  }

  const baseline = existsSync(opts.baselinePath) ? loadBaseline(opts.baselinePath) : emptyBaseline(opts.today);

  if (opts.prune) {
    const pruned = pruneBaseline(inventory, baseline);
    writeJson(opts.baselinePath, pruned);
    const removed = baseline.entries.length - pruned.entries.length;
    process.stdout.write(
      `pruned ${removed} row${removed === 1 ? "" : "s"}; baseline now ${pruned.entries.length} rows in ${opts.baselinePath}\n`,
    );
    return 0;
  }

  const result = inspect(inventory, { baseline, today: opts.today });
  if (opts.json) {
    process.stdout.write(
      `${JSON.stringify(
        {
          root: opts.root,
          files: inventory.files.length,
          units: result.units,
          announced: result.announced,
          share: result.share,
          declaredValid: result.declaredValid,
          declaredBroken: result.declaredBroken,
          baselined: result.baselined,
          baselineRows: result.baselineSize,
          baselineRecordedAt: baseline.recordedAt,
          violations: result.violations.map((item: Finding) => ({
            file: item.unit.file,
            line: item.unit.startLine,
            reason: item.reason,
          })),
          broken: result.broken.map((item: Finding) => ({
            file: item.unit.file,
            line: item.unit.startLine,
            reason: item.reason,
          })),
          stale: result.stale,
        },
        null,
        2,
      )}\n`,
    );
  } else {
    process.stdout.write(`${humanReport(result, inventory.files.length, opts.baselinePath, baseline).join("\n")}\n`);
  }
  return result.violations.length === 0 && result.broken.length === 0 && result.stale.length === 0 ? 0 : 1;
}

process.exit(main());

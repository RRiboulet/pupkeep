// The comment-discipline experiment (docs/experiments/comment-discipline.md).
//
// Three kinds of assertion live here, and they fail for different reasons:
//
//   * the scanner, against fixtures that are the audit's own validation cases —
//     a `//` in a string, a `//` inside a `${…}`, a heredoc body, a CSS custom
//     property. If one of these drifts, every number in the experiment does.
//   * the policy and the ratchet, on a fixture tree: an undeclared dodge fails,
//     a declared one passes, the baseline absorbs the current rows and never
//     absorbs a new one, and an expiry is load-bearing.
//   * the repository itself, which must pass its own gate. `npm test` is where a
//     human finds out locally; CI runs the same script as its own step.

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { after, test } from "node:test";
import { buildUnits, scanFiles, scanTree, sha256 } from "../scripts/comment-scan.ts";
import {
  buildBaseline,
  declarationProblem,
  drawUnits,
  emptyBaseline,
  inspect,
  inspectLabels,
  loadBaseline,
  pruneBaseline,
  type Baseline,
  type Labels,
} from "../scripts/comment-policy.ts";

const ROOT = join(import.meta.dirname, "..");
const BASELINE = join(ROOT, "scripts", "comment-discipline-baseline.json");
const TODAY = new Date("2026-11-21T00:00:00Z");

const fixtures: string[] = [];
after(async () => {
  await Promise.all(fixtures.map((dir) => rm(dir, { recursive: true, force: true })));
});

async function fixture(files: Record<string, string>): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "pupkeep-comments-"));
  fixtures.push(dir);
  for (const [name, text] of Object.entries(files)) {
    await mkdir(dirname(join(dir, name)), { recursive: true });
    await writeFile(join(dir, name), text, "utf8");
  }
  return dir;
}

function unitsOf(name: string, text: string) {
  return buildUnits(name, text, name.endsWith(".css") ? "css" : name.endsWith(".sh") ? "sh" : "js");
}

// --- the scanner -----------------------------------------------------------

test("a run of full-line comments is one unit, and a trailing comment is its own", () => {
  const units = unitsOf(
    "a.ts",
    [
      "// one rule, stated in two lines",
      "// because it needs the second",
      "const a = 1; // trailing one",
      "const b = 2; // trailing two",
      "",
    ].join("\n"),
  );
  assert.equal(units.length, 3, "the run merges; each trailing comment stands alone");
  assert.equal(units[0]?.text, " one rule, stated in two lines\n because it needs the second");
  assert.equal(units[1]?.ownLine, false);
  assert.equal(units[2]?.ownLine, false);
});

test("a block comment is one unit however many lines it spans", () => {
  const units = unitsOf("a.ts", "/**\n * first\n * second\n */\nconst a = 1;\n");
  assert.equal(units.length, 1);
  assert.equal(units[0]?.kind, "block");
  assert.equal(units[0]?.startLine, 1);
  assert.equal(units[0]?.endLine, 4);
});

test("a `//` inside a string, and a `#private` field, are not comments", () => {
  const units = unitsOf(
    "a.ts",
    ['const url = "https://example.test/a//b";', "class A {", "  #secret = 1;", "}", ""].join("\n"),
  );
  assert.deepEqual(units, []);
});

test("a `//` inside a template interpolation is a comment, not swallowed as string text", () => {
  // The audit found this bug in its own scanner: web/ templates keep explanatory
  // comments inside `${…}`, and a scanner that treats the whole template as a
  // string drops them.
  const units = unitsOf("a.js", ["const x = html`", "  ${/* inner */ (value)}", "`;", ""].join("\n"));
  assert.equal(units.length, 1);
  assert.match(units[0]?.text ?? "", /inner/);
});

test("a regex literal does not open a comment", () => {
  const units = unitsOf("a.ts", ["const ok = /a\\/b/.test(value);", "// real comment", ""].join("\n"));
  assert.equal(units.length, 1);
  assert.equal(units[0]?.text, " real comment");
});

test("CSS block comments count, and a custom property is not one", () => {
  const units = unitsOf("a.css", [":root {", "  --brand: #fff;", "}", "/* one rule */", ""].join("\n"));
  assert.equal(units.length, 1);
  assert.equal(units[0]?.text, " one rule */");
});

test("a shell heredoc body is generated data, not comments in the script", () => {
  const units = unitsOf("a.sh", ["# real comment", "cat <<'EOF' > /tmp/x", "# generated, not a comment", "EOF", ""].join("\n"));
  assert.equal(units.length, 1);
  assert.equal(units[0]?.text, " real comment");
});

test("the scanner reproduces the audit's inventory for this repository", () => {
  // The audit counted 216 in-scope files and 3,616 units at c6888b4 and used
  // those numbers to justify this experiment. The port must agree, or the
  // baseline is not the population the audit measured. The files this change
  // adds are counted too, so the assertion is a floor plus the audit's exact
  // per-language split for the original tree.
  const inventory = scanTree(ROOT);
  assert.ok(inventory.files.length >= 216, `only ${inventory.files.length} files in scope`);
  assert.ok(inventory.units.length >= 3616, `only ${inventory.units.length} comment units`);
  // Exact anchors from the audit's table: this change adds no CSS and no shell
  // file, so a drift here is a scanner bug, not new prose.
  assert.equal(inventory.units.filter((unit) => unit.lang === "css").length, 26);
  assert.equal(inventory.units.filter((unit) => unit.lang === "sh").length, 67);
});

// --- the declaration -------------------------------------------------------

function declared(owner: string, expires: string, prose: string): string {
  return `// WORKAROUND(owner: ${owner}, expires: ${expires}) ${prose}`;
}

const DEFECT = "The parser refuses a stored list, so validate before writing: a refused document fails the next boot.";

test("a complete declaration is accepted", () => {
  const [unit] = unitsOf("a.ts", `${declared("P5-04", "2027-01-15", DEFECT)}\n`);
  assert.ok(unit);
  assert.equal(declarationProblem(unit, TODAY), undefined);
});

test("each way a declaration can be incomplete is named", () => {
  const cases: Array<[string, string, RegExp]> = [
    ["// A backstop: the parser refuses a stored list, so validate before storing.", "no declaration", /no WORKAROUND/],
    [declared("TBD", "2027-01-15", DEFECT), "owner", /not a task id/],
    [declared("P5-04", "2026-11-20", DEFECT), "past expiry", /expired on 2026-11-20/],
    [declared("P5-04", "2028-01-01", DEFECT), "far expiry", /more than 365 days out/],
    [declared("P5-04", "2027-01-15", "skip it"), "prose", /words of prose/],
    ["// WORKAROUND(owner: P5-04) " + DEFECT, "no expiry", /no WORKAROUND/],
  ];
  for (const [text, label, reason] of cases) {
    const [unit] = unitsOf("a.ts", `${text}\n`);
    assert.ok(unit, label);
    assert.match(declarationProblem(unit, TODAY) ?? "", reason, label);
  }
});

// --- the ratchet -----------------------------------------------------------

const BAD = "// Backstop: a document the parser refuses would fail the next boot, so validate it here.\nconst a = 1;\n";
const GOOD = `${declared("P5-04", "2027-01-15", DEFECT)}\nconst a = 1;\n`;

async function inspected(dir: string, baseline: Baseline, today: Date = TODAY) {
  const inventory = scanFiles(dir, ["a.ts"]);
  return { inventory, result: inspect(inventory, { baseline, today }) };
}

test("an undeclared dodge fails; a declared one passes", async () => {
  const bad = await fixture({ "a.ts": BAD });
  const badResult = (await inspected(bad, emptyBaseline(TODAY))).result;
  assert.equal(badResult.violations.length, 1);
  assert.equal(badResult.declaredValid, 0);

  const good = await fixture({ "a.ts": GOOD });
  const goodResult = (await inspected(good, emptyBaseline(TODAY))).result;
  assert.equal(goodResult.violations.length, 0);
  assert.equal(goodResult.declaredValid, 1);
  assert.equal(goodResult.announced, 1);
});

test("a recorded baseline absorbs today's rows and nothing added later", async () => {
  const dir = await fixture({ "a.ts": BAD });
  const inventory = scanFiles(dir, ["a.ts"]);
  const baseline = buildBaseline(inventory, TODAY);
  assert.equal(baseline.entries.length, 1);

  const first = (await inspected(dir, baseline)).result;
  assert.equal(first.violations.length, 0);
  assert.equal(first.baselined, 1);
  assert.equal(first.stale.length, 0);

  await writeFile(join(dir, "a.ts"), BAD + "// Defensive only: the list is re-read, so a bad write does not wedge boot.\nconst b = 2;\n", "utf8");
  const second = (await inspected(dir, baseline)).result;
  assert.equal(second.violations.length, 1, "the baseline does not absorb a new row");
  assert.match(second.violations[0]?.reason ?? "", /no WORKAROUND/);
});

test("fixing a baselined comment leaves a stale row, and prune is the only way to drop it", async () => {
  const dir = await fixture({ "a.ts": BAD });
  const inventory = scanFiles(dir, ["a.ts"]);
  const baseline = buildBaseline(inventory, TODAY);

  await writeFile(join(dir, "a.ts"), GOOD, "utf8");
  const fixed = (await inspected(dir, baseline)).result;
  assert.equal(fixed.declaredValid, 1);
  assert.equal(fixed.stale.length, 1, "the row must be removed explicitly");

  const pruned = pruneBaseline(scanFiles(dir, ["a.ts"]), baseline);
  assert.equal(pruned.entries.length, 0);
  const afterPrune = (await inspected(dir, pruned)).result;
  assert.equal(afterPrune.stale.length, 0);
  assert.equal(afterPrune.violations.length, 0);
});

test("an expiry is load-bearing: it is never grandfathered by the baseline", async () => {
  const dir = await fixture({ "a.ts": `${declared("P5-04", "2026-12-01", DEFECT)}\nconst a = 1;\n` });
  const inventory = scanFiles(dir, ["a.ts"]);
  const baseline = buildBaseline(inventory, TODAY);
  assert.equal(baseline.entries.length, 0, "a declared unit is never baselined");

  const beforeExpiry = (await inspected(dir, baseline, new Date("2026-11-30T00:00:00Z"))).result;
  assert.equal(beforeExpiry.broken.length, 0);
  const afterExpiry = (await inspected(dir, baseline, new Date("2026-12-02T00:00:00Z"))).result;
  assert.equal(afterExpiry.broken.length, 1);
  assert.match(afterExpiry.broken[0]?.reason ?? "", /expired on 2026-12-01/);
});

test("--init-baseline refuses to overwrite, and the CLI's exit codes say pass or fail", async () => {
  const dir = await fixture({ "a.ts": BAD });
  const run = (...args: string[]) =>
    spawnSync(process.execPath, [join(ROOT, "scripts", "comment-discipline.ts"), "--root", dir, ...args], {
      encoding: "utf8",
    });

  const unbaselined = run();
  assert.equal(unbaselined.status, 1, unbaselined.stdout);
  assert.match(unbaselined.stdout, /new undeclared dodges \(1\)/);

  const init = run("--init-baseline");
  assert.equal(init.status, 0, init.stderr);
  const second = run("--init-baseline");
  assert.equal(second.status, 2, "a second init must not silently replace the baseline");
  assert.match(second.stderr, /only shrinks/);

  const passing = run();
  assert.equal(passing.status, 0, passing.stdout);
  assert.match(passing.stdout, /check: pass/);

  await writeFile(join(dir, "a.ts"), GOOD, "utf8");
  const stale = run();
  assert.equal(stale.status, 1, "the fixed row must be pruned, not left behind");
  assert.match(stale.stdout, /baseline rows that no longer match/);
  const pruned = run("--prune");
  assert.equal(pruned.status, 0, pruned.stderr);
  assert.equal(run().status, 0);
});

// --- the repository's own gate ---------------------------------------------

test("this repository passes its own comment gate, exactly", () => {
  const inventory = scanTree(ROOT);
  const baseline = loadBaseline(BASELINE);
  const result = inspect(inventory, { baseline, today: new Date() });
  const detail = [...result.violations, ...result.broken].map((item) => `${item.unit.file}:${item.unit.startLine}: ${item.reason}`);
  assert.deepEqual(detail, []);
  assert.deepEqual(
    result.stale.map((entry) => `${entry.file}:${entry.line}`),
    [],
    "a stale baseline row means a comment was fixed without pruning",
  );
});

test("the baseline records rows, not a budget: its size is the count", async () => {
  const baseline = JSON.parse(await readFile(BASELINE, "utf8")) as Baseline;
  assert.equal(baseline.schema, 1);
  assert.equal(baseline.method, "scripts/comment-discipline.ts");
  assert.match(baseline.recordedAt, /^\d{4}-\d{2}-\d{2}$/);
  assert.ok(baseline.entries.length > 0, "the experiment starts with the tree's real rows");
  assert.ok(baseline.entries.length < 30, `the trigger must stay precise, got ${baseline.entries.length}`);
});

// --- the sampled gate ------------------------------------------------------

test("the draw is deterministic and covers distinct units", () => {
  const inventory = scanTree(ROOT);
  const one = drawUnits(inventory, 30, "comment-discipline-v1");
  const two = drawUnits(inventory, 30, "comment-discipline-v1");
  assert.deepEqual(
    one.map((unit) => `${unit.file}:${unit.startLine}`),
    two.map((unit) => `${unit.file}:${unit.startLine}`),
  );
  assert.equal(new Set(one.map((unit) => unit.textSha)).size, 30);
  const other = drawUnits(inventory, 30, "comment-discipline-v2");
  assert.notDeepEqual(
    one.map((unit) => unit.file),
    other.map((unit) => unit.file),
  );
});

test("labels are pinned to text: an edited comment fails the join instead of changing a count", async () => {
  const dir = await fixture({ "a.ts": BAD + GOOD });
  const inventory = scanFiles(dir, ["a.ts"]);
  const drawn = drawUnits(inventory, inventory.units.length, "fixture");
  const labels: Labels = {
    schema: 1,
    seed: "fixture",
    size: inventory.units.length,
    entries: drawn.map((unit) => ({
      id: sha256(`${unit.file}:${unit.startLine}`).slice(0, 8),
      file: unit.file,
      textSha: unit.textSha,
      class: unit.text.includes("Backstop") ? "WJ" : "I",
      why: "fixture",
    })),
  };
  const joined = inspectLabels(inventory, labels, TODAY);
  assert.deepEqual(joined.problems, []);
  assert.equal(joined.counts.WJ, 1);
  assert.equal(joined.workaroundShare, 0.5);
  assert.equal(joined.undeclaredWorkarounds.length, 1, "the WJ unit is not declared");

  labels.entries[0]!.textSha = sha256("edited");
  const edited = inspectLabels(inventory, labels, TODAY);
  assert.equal(edited.problems.length, 1);
  assert.match(edited.problems[0] ?? "", /changed since it was labelled/);
});

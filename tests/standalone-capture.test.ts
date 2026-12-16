import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { mkdir, readFile, rm } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import ts from 'typescript';

// The render frame is a browser module, so its standalone-capture helpers are bundled with the text-flow package
// replaced by a recorder and loaded here against a small DOM stand-in. The tests exercise the structural/diagnostic
// split directly and keep the standalone panel's wiring checked.
type IssueLike = { message: string; code?: string; [key: string]: unknown };
type SpreadResult = { sheet: HTMLElement; boxes: Map<string, HTMLElement> };
type ValidateSpread = (container: HTMLElement, spread: unknown, template: unknown, format: unknown, where: string,
  warnings: IssueLike[], errors: IssueLike[], photos?: unknown, location?: unknown, diagnostics?: boolean) => SpreadResult;
type FlowResult = { elapsed: number; results: { retries: number; failed?: boolean; unresolved?: boolean; bandBlocked?: boolean }[]; overflowText: string };
type FlowCall = { html: string; boxes: HTMLElement[]; strategy: string; groups: number[] };
type FlowText = (template: unknown, book: unknown, source: string, chain: readonly { spread: string; box: string; source: string; page?: string; composition?: string }[],
  boxesOf: (spread: string) => Map<string, HTMLElement>, located: (spread: string, text: string) => IssueLike, errors: IssueLike[], warnings: IssueLike[],
  diagnostics?: boolean) => void;
type FlowCoverTexts = (covers: unknown, book: unknown, texts: readonly { spread: string; box: string; source: string }[],
  boxes: Map<string, HTMLElement>, errors: IssueLike[], warnings: IssueLike[], diagnostics?: boolean) => void;

type Rect = { left: number; top: number; right: number; bottom: number; width: number; height: number };

class FakeElement {
  dataset: Record<string, string | undefined>;
  attributes: Map<string, string>;
  clientWidth = 10;
  clientHeight = 10;
  childElementCount = 0;
  firstElementChild: FakeElement | null = null;
  parentElement: FakeElement | null = null;
  lang = '';
  textContent = '';
  rectCalls = 0;
  rect: Rect;

  constructor({ dataset = {}, attributes = new Map<string, string>(), rect }: { dataset?: Record<string, string | undefined>; attributes?: Map<string, string>; rect?: Partial<Rect> } = {}) {
    this.dataset = dataset;
    this.attributes = attributes;
    this.rect = { left: 0, top: 0, right: 100, bottom: 100, width: 100, height: 100, ...rect };
  }

  getBoundingClientRect() {
    this.rectCalls++;
    return this.rect;
  }

  matches(selector: string) {
    return selector === '.if-sheet' && this.dataset.ifSheet === '';
  }

  closest(selector: string): FakeElement | null {
    let node: FakeElement | null = this;
    while (node) {
      if (selector === '[data-if-page]' && node.dataset.ifPage !== undefined) return node;
      if (selector.includes('[data-box-rect]') && node.dataset.boxRect !== undefined) return node;
      if (selector.includes('[data-box]') && node.dataset.box !== undefined) return node;
      if (selector.includes('[data-element]') && node.dataset.element !== undefined) return node;
      node = node.parentElement;
    }
    return null;
  }

  querySelector(_selector: string): FakeElement | null {
    return null;
  }

  querySelectorAll(_selector: string): FakeElement[] {
    return [];
  }

  hasAttribute(name: string) {
    return this.attributes.has(name);
  }

  getAttribute(name: string) {
    return this.attributes.get(name) ?? null;
  }

  removeAttribute(name: string) {
    this.attributes.delete(name);
    if (name === 'lang') this.lang = '';
  }
}

class FakeSheet extends FakeElement {
  declared: FakeElement[] = [];
  rects: FakeElement[] = [];
  queries: string[] = [];

  constructor() {
    super({ dataset: { ifSheet: '' } });
  }

  override querySelectorAll(selector: string): FakeElement[] {
    this.queries.push(selector);
    if (selector === '[data-box], [data-element]') return this.declared;
    if (selector === '[data-box-rect]') return this.rects;
    if (selector === '[data-issue]' || selector === '[data-edit]') return [];
    if (selector === '[data-box][data-box-type="markdown"]') return this.declared.filter((node) => node.dataset.box !== undefined && node.dataset.boxType === 'markdown');
    return [];
  }
}

let validateSpread: ValidateSpread;
let flowText: FlowText;
let flowCoverTexts: FlowCoverTexts;
let harnessFile = '';
const globals = globalThis as unknown as Record<string, unknown>;
const previous = new Map<string, unknown>();

before(async () => {
  for (const key of ['HTMLElement', 'document', 'window', '__flowRun']) previous.set(key, globals[key]);
  globals.HTMLElement = FakeElement;
  globals.document = { createRange: () => ({}) };
  globals.window = {};
  globals.__flowRun = () => ({ elapsed: 0, results: [], overflowText: '' });

  const root = process.cwd();
  const outDir = join(root, '.build', 'unit');
  await mkdir(outDir, { recursive: true });
  harnessFile = join(outDir, 'render-standalone-capture-' + process.pid + '-' + Date.now() + '.mjs');
  const source = await readFile(resolve('src/render.tsx'), 'utf8');
  await build({
    stdin: { contents: "export { validateSpread, flowText, flowCoverTexts } from './src/render.tsx';", resolveDir: root, sourcefile: 'harness.ts', loader: 'ts' },
    outfile: harnessFile, bundle: true, platform: 'node', format: 'esm', packages: 'external', logLevel: 'silent',
    loader: { '.css': 'empty' },
    plugins: [{
      name: 'standalone-capture-harness',
      setup(plugin) {
        plugin.onLoad({ filter: /[\\/]src[\\/]render\.tsx$/ }, async () => ({
          contents: source + '\nexport { validateSpread, flowText, flowCoverTexts };\n', loader: 'tsx',
        }));
        plugin.onResolve({ filter: /^\.\/text-flow$/ }, () => ({ path: 'text-flow', namespace: 'stub' }));
        plugin.onLoad({ filter: /.*/, namespace: 'stub' }, () => ({
          contents: 'export const flow = { run(html, boxes, strategy, groups) { return globalThis.__flowRun(html, boxes, strategy, groups); } };', loader: 'js',
        }));
      },
    }],
  });
  const loaded = await import(pathToFileURL(harnessFile).href) as { validateSpread: ValidateSpread; flowText: FlowText; flowCoverTexts: FlowCoverTexts };
  validateSpread = loaded.validateSpread;
  flowText = loaded.flowText;
  flowCoverTexts = loaded.flowCoverTexts;
});

after(async () => {
  if (harnessFile) await rm(harnessFile, { force: true });
  for (const [key, value] of previous) {
    if (value === undefined) delete globals[key]; else globals[key] = value;
  }
});

const spreadTemplate = {
  spreads: {
    plain: {
      label: 'Plain', span: 'spread', parameters: {},
      boxes: {
        hero: { type: 'photo', label: 'Hero', parameters: {} },
        story: { type: 'markdown', label: 'Story', parameters: {} },
      },
      elements: {},
    },
  },
};
const spread = {
  id: 's1', definition: 'plain', params: {},
  boxes: { hero: { params: {}, photo: 'missing' }, story: { params: {}, text: 'body' } },
  elements: {},
};
const format = { spreadWidth: 100, resolution: undefined };

function spreadFixture() {
  const sheet = new FakeSheet();
  const hero = new FakeElement({ dataset: { box: 'hero', boxType: 'photo' }, attributes: new Map([['data-empty', '']]) });
  const story = new FakeElement({ dataset: { box: 'story', boxType: 'markdown' } });
  const rect = new FakeElement({ dataset: { boxRect: 'story', rect: '1' } });
  sheet.declared = [hero, story];
  sheet.rects = [rect];
  const container = new FakeElement();
  container.firstElementChild = sheet;
  container.childElementCount = 1;
  return { sheet, hero, story, rect, container: container as unknown as HTMLElement };
}

test('silent spread validation keeps geometry and boxes while skipping discarded checks and measurements', () => {
  const { sheet, hero, story, container } = spreadFixture();
  const frozen = Object.freeze([]) as unknown as IssueLike[];
  const result = validateSpread(container, spread, spreadTemplate, format, 's1', frozen, frozen, undefined, undefined, false);
  assert.equal(result.sheet, sheet as unknown as HTMLElement);
  assert.deepEqual([...result.boxes.keys()], ['hero', 'story', 'story#1']);
  assert.equal(result.boxes.get('hero'), hero as unknown as HTMLElement);
  assert.equal(result.boxes.get('story#1'), sheet.rects[0] as unknown as HTMLElement);
  assert.equal(sheet.rectCalls, 0);
  assert.equal(hero.rectCalls, 0);
  assert.equal(story.rectCalls, 0);
  assert.ok(!sheet.queries.includes('[data-issue]'), 'silent validation does not scan template findings');
  assert.ok(!sheet.queries.includes('[data-edit]'), 'silent validation does not resolve edit marks');
});

test('default spread validation still reports findings and measures boxes for other callers', () => {
  const { sheet, hero, container } = spreadFixture();
  const errors: IssueLike[] = [], warnings: IssueLike[] = [];
  const result = validateSpread(container, spread, spreadTemplate, format, 's1', warnings, errors);
  assert.equal(result.sheet, sheet as unknown as HTMLElement);
  assert.ok(errors.some((issue) => issue.code === 'photo-missing' && issue.box === 'hero'), 'photo-missing finding is kept');
  assert.equal(sheet.rectCalls, 1);
  assert.equal(hero.rectCalls, 1);
  assert.ok(sheet.queries.includes('[data-issue]'));
  assert.ok(sheet.queries.includes('[data-edit]'));
});

test('silent spread validation still throws structural errors', () => {
  const frozen = Object.freeze([]) as unknown as IssueLike[];
  const run = (mutate: (fixture: ReturnType<typeof spreadFixture>) => void) => {
    const fixture = spreadFixture();
    mutate(fixture);
    return () => validateSpread(fixture.container, spread, spreadTemplate, format, 's1', frozen, frozen, undefined, undefined, false);
  };
  assert.throws(run(({ sheet }) => { sheet.declared = sheet.declared.filter((node) => node.dataset.box !== 'story'); }), /missing boxes: story/);
  assert.throws(run(({ hero }) => { hero.clientWidth = 0; }), /has no area/);
  assert.throws(run(({ sheet, hero }) => { sheet.declared.push(hero); }), /unknown, duplicate, or incompatible box/);
  assert.throws(run(({ rect }) => { rect.dataset.boxRect = 'ghost'; }), /without the box itself/);
});

const flowBox = (dataset: Record<string, string | undefined> = {}) => new FakeElement({ dataset });
const flowBook = {
  texts: { story: '---\nlang: de-ch\n---\nHello **world**' },
  project: { texts: { story: 'texts/story.md' } },
};
const flowTemplate = { spreads: {}, parameters: {} };
const flowResult = (overflowText = '', failed = false) => ({ elapsed: 0, results: failed ? [{ retries: 0, failed: true }] : [], overflowText });

test('silent text flow still applies language, composes and flows while skipping diagnostics', () => {
  const calls: FlowCall[] = [];
  let result = flowResult();
  globals.__flowRun = (html: string, boxes: HTMLElement[], strategy: string, groups: number[]) => {
    calls.push({ html, boxes, strategy, groups });
    return result;
  };
  let located = 0;
  const locatedFn = (spread: string, text: string): IssueLike => { located++; return { message: text, spread }; };
  const frozen = Object.freeze([]) as unknown as IssueLike[];
  const box = flowBox();
  const boxesOf = () => new Map([['body', box as unknown as HTMLElement]]);
  const chain = [{ spread: 's1', box: 'body', source: 'story' }];

  // A failed/overflowing flow still runs into the boxes; only its discarded findings are skipped.
  result = flowResult('leftover', true);
  flowText(flowTemplate, flowBook, 'story', chain, boxesOf, locatedFn, frozen, frozen, false);
  assert.equal(located, 0);
  assert.equal(calls.length, 1);
  assert.match(calls[0].html, /Hello <strong[^>]*>world<\/strong>/);
  assert.deepEqual(calls[0].boxes, [box]);
  assert.deepEqual(calls[0].groups, [0]);
  assert.equal(box.lang, 'de-CH');

  // A missing composition falls back to Markdown and still flows when findings are discarded.
  calls.length = 0;
  const fallbackBox = flowBox();
  flowText(flowTemplate, flowBook, 'story', [{ ...chain[0], composition: 'missing' }], () => new Map([['body', fallbackBox as unknown as HTMLElement]]),
    locatedFn, frozen, frozen, false);
  assert.equal(located, 0);
  assert.equal(calls.length, 1);
  assert.match(calls[0].html, /Hello/);
  assert.equal(fallbackBox.lang, 'de-CH');

  // A missing source is still left alone (no flow into boxes), without recording a finding.
  calls.length = 0;
  flowText(flowTemplate, flowBook, 'missing', [{ spread: 's1', box: 'body', source: 'missing' }], boxesOf, locatedFn, frozen, frozen, false);
  assert.equal(calls.length, 0);
  assert.equal(located, 0);
});

test('default text flow still reports composition, overflow and missing-source findings', () => {
  let result = flowResult('leftover', true);
  globals.__flowRun = () => result;
  const box = flowBox();
  const boxesOf = () => new Map([['body', box as unknown as HTMLElement]]);
  const locatedFn = (spread: string, text: string): IssueLike => ({ message: text, spread });
  const errors: IssueLike[] = [], warnings: IssueLike[] = [];
  flowText(flowTemplate, flowBook, 'story', [{ spread: 's1', box: 'body', source: 'story', composition: 'missing' }], boxesOf, locatedFn, errors, warnings);
  assert.ok(errors.some((issue) => issue.code === 'text-composition-failed'));
  assert.ok(errors.some((issue) => issue.code === 'text-overflow'));
  assert.equal(errors.some((issue) => issue.code === 'text-source-missing'), false);

  const missingErrors: IssueLike[] = [], missingWarnings: IssueLike[] = [];
  flowText(flowTemplate, flowBook, 'missing', [{ spread: 's1', box: 'body', source: 'missing' }], boxesOf, locatedFn, missingErrors, missingWarnings);
  assert.ok(missingErrors.some((issue) => issue.code === 'text-source-missing'));
});

test('cover text flow passes the silent mode through and default callers keep cover findings', () => {
  const calls: { html: string; boxes: HTMLElement[] }[] = [];
  globals.__flowRun = (html: string, boxes: HTMLElement[]) => { calls.push({ html, boxes }); return flowResult('leftover', true); };
  const texts = [{ spread: '.cover', box: 'blurb', source: 'story' }];
  const frozen = Object.freeze([]) as unknown as IssueLike[];

  const silentBox = flowBox();
  flowCoverTexts(flowTemplate, flowBook, texts, new Map([['blurb', silentBox as unknown as HTMLElement]]), frozen, frozen, false);
  assert.equal(calls.length, 1);
  assert.equal(silentBox.lang, 'de-CH');

  const fullBox = flowBox();
  const errors: IssueLike[] = [], warnings: IssueLike[] = [];
  flowCoverTexts(flowTemplate, flowBook, texts, new Map([['blurb', fullBox as unknown as HTMLElement]]), errors, warnings);
  const overflow = errors.find((issue) => issue.code === 'text-overflow');
  assert.ok(overflow);
  assert.match(overflow.message, /does not fit in box blurb on the cover/);
  assert.equal(overflow.cover, true);
  assert.equal(fullBox.lang, 'de-CH');
});

test('standalone canvas and thumbnail capture wires silent validation and text flow', async () => {
  const source = await readFile(resolve('src/render.tsx'), 'utf8');
  const file = ts.createSourceFile('render.tsx', source, ts.ScriptTarget.Latest);
  // Check the diagnostics argument of each call, including calls nested in map callbacks.
  const flags = new Map([['validateSpread', 9], ['flowCoverTexts', 6], ['flowText', 8]]);
  const seen = new Set<string>();
  function visit(node: ts.Node, inPanel = false) {
    if (ts.isVariableDeclaration(node) && ts.isIdentifier(node.name) && node.name.text === 'runPanelBatch') inPanel = true;
    if (inPanel && ts.isCallExpression(node) && ts.isIdentifier(node.expression)) {
      const name = node.expression.text;
      const index = flags.get(name);
      if (index !== undefined) {
        assert.equal(node.arguments[index]?.kind, ts.SyntaxKind.FalseKeyword, name + ' must disable diagnostics');
        seen.add(name);
      }
    }
    ts.forEachChild(node, (child) => visit(child, inPanel));
  }
  visit(file);
  assert.deepEqual(seen, new Set(flags.keys()));
});

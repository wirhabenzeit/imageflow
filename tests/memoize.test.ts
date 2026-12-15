import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { mm, printFormat, resolveFormat } from '../src/format';
import { projectSchema } from '../src/project';
import type { RenderProject } from '../src/project';
import { capabilities, contract1Capabilities } from '../src/runtime-exports';
import { chooseFormat, memoize, runtime, setTemplateAssets, setTemplateFiles, SpreadView, templateSchema } from '../src/template';
import type { RenderContext } from '../src/template';

test('memoize joins the runtime as an extension capability', () => {
  assert.equal(runtime.memoize, memoize);
  assert.ok(capabilities.includes('memoize'));
  assert.ok(!(contract1Capabilities as readonly string[]).includes('memoize'), 'added after the contract-1 baseline was frozen');
});

test('memoize reuses results for equal primitive arguments and keeps types apart', () => {
  let calls = 0;
  const parse = memoize((text: string, scale: number, flag: boolean) => {
    calls++;
    return { text, scale, flag, at: calls };
  });
  const first = parse('track', 2, true);
  assert.deepEqual(parse('track', 2, true), first);
  assert.deepEqual(parse('track', 2, false), { text: 'track', scale: 2, flag: false, at: 2 });
  assert.deepEqual(parse('other', 2, true), { text: 'other', scale: 2, flag: true, at: 3 });
  assert.deepEqual(parse('2', 2, true), { text: '2', scale: 2, flag: true, at: 4 }, 'a string and a number never collide');
  assert.deepEqual(parse('track', 2, true), first);
  assert.equal(calls, 4);
  // No arguments, and the edge numbers of Map equality.
  let zero = 0;
  const constant = memoize(() => ++zero);
  assert.equal(constant(), 1);
  assert.equal(constant(), 1);
  const number = memoize((value: number) => ({ value, n: ++calls }));
  assert.equal(number(NaN), number(NaN));
  assert.equal(number(-0), number(0));
  assert.equal(number(Infinity), number(Infinity));
  assert.equal(number(-Infinity), number(-Infinity));
});

test('memoize rejects non-primitive arguments before calling the function', () => {
  let calls = 0;
  const fn = memoize((value: unknown, other?: unknown) => { calls++; return other === undefined ? value : other; }) as (value: unknown, other?: unknown) => unknown;
  assert.throws(() => fn({}), /primitive arguments only; argument 0 is an object/);
  assert.throws(() => fn([1]), /primitive arguments only; argument 0 is an object/);
  assert.throws(() => fn(() => 1), /primitive arguments only; argument 0 is a function/);
  assert.throws(() => fn('ok', new Date()), /argument 1 is an object/);
  assert.equal(calls, 0);
  const symbol = Symbol('s');
  assert.equal(fn(symbol), symbol);
  assert.equal(fn(symbol), symbol);
  assert.equal(fn('ok', null), null);
  assert.equal(calls, 2);
});

test('memoize freezes results deeply so a caller cannot corrupt the cache', () => {
  let calls = 0;
  const parse = memoize((text: string) => {
    calls++;
    const points = [[1, 2], [3, 4]];
    return { text, points, meta: { count: points.length } };
  });
  const result = parse('a');
  assert.ok(Object.isFrozen(result));
  assert.ok(Object.isFrozen(result.points));
  assert.ok(Object.isFrozen(result.points[0]));
  assert.ok(Object.isFrozen(result.meta));
  assert.throws(() => { (result.points as number[][]).push([5, 6]); }, TypeError);
  assert.throws(() => { result.meta.count = 99; }, TypeError);
  assert.deepEqual(parse('a').points, [[1, 2], [3, 4]]);
  assert.equal(calls, 1);
  // A pre-frozen top level still gets its nested values frozen, and cycles do not overflow.
  const cyclic: { frozen: boolean; child?: unknown } = { frozen: true };
  cyclic.child = cyclic;
  const frozen = memoize(() => Object.freeze({ nested: { value: 1 }, cyclic }))();
  assert.ok(Object.isFrozen(frozen.nested));
  assert.ok(Object.isFrozen(frozen.cyclic));
});

test('memoize does not cache failures', () => {
  let calls = 0;
  const parse = memoize((text: string) => {
    calls++;
    if (text === 'bad') throw new Error('invalid GPX');
    return { text };
  });
  assert.throws(() => parse('bad'), /invalid GPX/);
  assert.throws(() => parse('bad'), /invalid GPX/);
  assert.equal(calls, 2);
  assert.deepEqual(parse('good'), { text: 'good' });
  assert.deepEqual(parse('good'), { text: 'good' });
  assert.equal(calls, 3);
});

test('memoize bounds the cache and evicts the least recently used result', () => {
  let calls = 0;
  const fn = memoize((text: string) => ({ text, call: ++calls }), { maxEntries: 2 });
  assert.equal(fn('a').call, 1);
  assert.equal(fn('b').call, 2);
  assert.equal(fn('a').call, 1, 'a was used again, so b is now the oldest');
  assert.equal(fn('c').call, 3, 'c evicts b');
  assert.equal(fn('a').call, 1, 'a is still cached');
  assert.equal(fn('b').call, 4, 'b was evicted');
  assert.throws(() => memoize(() => 1, { maxEntries: 0 }), /positive integer/);
  assert.throws(() => memoize(() => 1, { maxEntries: 1.5 }), /positive integer/);
  assert.throws(() => memoize('not a function' as unknown as () => number), /expects a function/);
});

test('memoize caches are cleared when the template is replaced', () => {
  let calls = 0;
  const fn = memoize((text: string) => ({ text, call: ++calls }));
  const first = fn('same text');
  assert.equal(fn('same text'), first);
  // Loading another template calls setTemplateAssets before its module evaluates.
  setTemplateAssets({});
  try {
    const next = fn('same text');
    assert.notEqual(next, first);
    assert.equal(next.call, 2);
  } finally {
    setTemplateAssets({});
  }
});

test('memoized parsing is shared across layouts in one render and follows file content', () => {
  let parses = 0;
  const parseGpx = memoize((text: string) => {
    parses++;
    return { length: text.length, points: [[1, 2]] };
  });
  const header = printFormat({ label: 'F', trim: { width: mm(100), height: mm(100) },
    bleed: { all: mm(0), binding: mm(0) }, safe: mm(5), pageCount: { min: 2, max: 20, step: 2 }, ends: 'inside-covers' });
  const template = chooseFormat(templateSchema.parse({ id: 'memo', version: '1', contract: 1, requires: ['memoize'],
    format: header, parameters: {},
    spreads: {
      stage: { label: 'Stage', boxes: { route: { type: 'markdown', label: 'Route', parameters: { track: runtime.p.file({ label: 'Track', accept: ['.gpx'] }) } } },
        render: (ctx: RenderContext) => {
          const text = runtime.file(String(ctx.boxes.route.params.track))!.text;
          return createElement(runtime.Spread, {}, createElement('p', { 'data-stage': ctx.spread }, String(ctx.boxes.route.params.track) + ':' + parseGpx(text).length));
        } },
      table: { label: 'Table', render: () => createElement(runtime.Spread, {}, createElement('p', null, parseGpx(runtime.file('track')!.text).length)) },
    } }));
  const project = projectSchema.parse({ schemaVersion: 1, title: 'Memo', template: { id: 'memo', version: '1' },
    files: { track: 'files/route.gpx' },
    spreads: [
      { id: 'one', definition: 'stage', boxes: { route: { params: { track: 'track' } } } },
      { id: 'two', definition: 'stage', boxes: { route: { params: { track: 'track' } } } },
      { id: 'table', definition: 'table' },
    ] });
  setTemplateAssets({});
  setTemplateFiles({ track: { name: 'route.gpx', extension: '.gpx', text: 'route text' } });
  try {
    const render = (book: RenderProject) => renderToStaticMarkup(createElement('div', null, project.spreads.map((spread, i) =>
      createElement(SpreadView, { key: spread.id, book, template, format: resolveFormat(template.format), spread,
        page: { left: i * 2 + 1, right: i * 2 + 2 }, index: { pages: 6, anchors: [] }, positions: {}, renderPhotos: false }))));
    const book = { project, photos: {}, texts: {}, files: { track: { name: 'route.gpx', extension: '.gpx', text: 'route text' } },
      mode: 'export', template: { script: '', assets: {} } } as RenderProject;
    const first = render(book);
    assert.equal(parses, 1, 'the two stages and the table parse the shared text once');
    assert.match(first, /data-stage="one">track:10/);
    assert.match(first, /data-stage="two">track:10/);
    assert.equal(render(book), first, 'a warm cache prints the same page as a cold one');
    assert.equal(parses, 1);
    // A replaced file with other text is parsed anew; later renders reuse it.
    const replacedBook = { ...book, files: { ...book.files, track: { name: 'route.gpx', extension: '.gpx', text: 'a much longer route' } } } as RenderProject;
    setTemplateFiles(replacedBook.files);
    project.files.track = 'files/route.gpx';
    const changed = render(replacedBook);
    assert.equal(parses, 2);
    assert.match(changed, /data-stage="one">track:19/);
    assert.equal(render(replacedBook), changed);
    assert.equal(parses, 2);
  } finally {
    setTemplateFiles({});
    setTemplateAssets({});
  }
});

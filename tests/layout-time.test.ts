import assert from 'node:assert/strict';
import { mkdtemp, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import * as React from 'react';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import * as jsx from 'react/jsx-runtime';
import { diagnosticsSince } from '../desktop/authoring-service';
import { loadProject, renderData } from '../desktop/project';
import { copySample } from '../desktop/sample-book.mjs';
import { configureSourceStore, SourceStore } from '../desktop/source-store';
import { mm, pageSequence, printFormat, resolveFormat } from '../src/format';
import { layoutFootprint } from '../src/layouts';
import { measureLayouts, slowLayoutMs, slowLayoutWarnings, stopMeasuringLayouts } from '../src/layout-time';
import type { LayoutTime } from '../src/layout-time';
import { projectSchema } from '../src/project';
import type { RenderProject } from '../src/project';
import { bookIndex, chooseFormat, memoize, normalizeTemplate, Page, runtime, setTemplateAssets, setTemplateFiles, Spread, SpreadView, templateSchema } from '../src/template';
import type { Template } from '../src/template';
import { textAssignments } from '../src/text-assignments';

// The Book check's `layout-slow` warning (src/layout-time.ts). The clock is moved by hand where a layout "burns" time,
// so these tests neither wait nor depend on the machine; one layout burns real time.
let skipped = 0;
const now = performance.now.bind(performance);
performance.now = () => now() + skipped;
const takes = (ms: number) => { skipped += ms; };
const located = (spread: string, message: string) => ({ message, spread, where: 'Sheet ' + spread });

/** Renders every sheet of a book once, as the check's frame does, and returns what each layout took. */
function check(book: RenderProject, template: Template): LayoutTime[] {
  const times = measureLayouts();
  const sequence = pageSequence(book.project.spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format);
  const index = bookIndex(book, template, sequence), { positions } = textAssignments(book, template);
  for (const [i, spread] of book.project.spreads.entries()) renderToStaticMarkup(createElement(SpreadView, { book, template, format: resolveFormat(template.format),
    spread, page: sequence.spreads[i].page, index, positions, renderPhotos: true }));
  return [...times.values()];
}

const format = printFormat({ label: 'Book', trim: { width: mm(100), height: mm(120) }, bleed: mm(3), safe: mm(5),
  pageCount: { min: 2, max: 100, step: 2 }, ends: 'inside-covers' });
const template = (spreads: object) => chooseFormat(templateSchema.parse({ id: 't', version: '1', contract: 1, format, spreads }));
const book = (spreads: object[]): RenderProject => ({ project: projectSchema.parse({ title: 'Book', schemaVersion: 2, template: { id: 't', version: '1' }, spreads }),
  photos: {}, files: {}, texts: {}, mode: 'export', template: { script: '', assets: {} } });
const warnings = (input: RenderProject, declared: Template) => slowLayoutWarnings(check(input, declared), located);

test('a layout that burns time warns, naming the sheet and the layout with the time; its neighbours do not', () => {
  const declared = template({
    quick: { label: 'Quick', render: () => createElement(Spread) },
    search: { label: 'Search', render: () => {
      const until = now() + slowLayoutMs + 20;
      while (now() < until) Math.sqrt(until);
      return createElement(Spread);
    } },
  });
  const [warning, ...rest] = warnings(book([{ id: 'a', definition: 'quick' }, { id: 'b', definition: 'search' }, { id: 'c', definition: 'quick' }]), declared);
  assert.deepEqual(rest, []);
  assert.deepEqual([warning.code, warning.spread, warning.where, warning.details!.layout], ['layout-slow', 'b', 'Sheet b', 'search']);
  assert.match(warning.message, /^Layout search takes \d\.\d s to render, so this sheet is slow to open\.$/);
  assert.ok(Number(warning.details!.renderMs) >= slowLayoutMs);
  assert.match(warning.suggestion!, /once per render.*memoize\(\)/);
});

test('work in the components a layout returns counts, on its own page of a split sheet', () => {
  const Titles = () => { takes(700); return null; };
  const declared = template({
    page: { label: 'Page', span: 'page', render: () => createElement(Page, null, createElement('div', null, createElement(Titles))) },
    plain: { label: 'Plain', span: 'page', render: () => createElement(Page) },
    full: { label: 'Full', render: () => createElement(Spread) },
  });
  const found = warnings(book([{ id: 'a', definition: 'full', split: true, pages: { left: { definition: 'plain' }, right: { definition: 'page' } } }]), declared);
  assert.deepEqual(found.map(({ spread, page, details }) => [spread, page, details!.layout]), [['a', 'right', 'page']]);
  assert.match(found[0].message, /takes 0\.7 s/);
});

test('the threshold is 0.5 s', () => {
  const at = (ms: number) => slowLayoutWarnings([{ spread: 'a', layout: 'x', ms }], located).length;
  assert.deepEqual([at(499), at(500)], [0, 1]);
});

test('a memoized result counts once per render, also when a kept frame has it cached already', () => {
  const parse = memoize((_text: string) => { takes(600); return 1; });
  const declared = template({ track: { label: 'Track', render: () => { parse('gpx'); parse('gpx'); return createElement(Spread); } } });
  const input = book([{ id: 'a', definition: 'track' }, { id: 'b', definition: 'track' }]);
  const fresh = warnings(input, declared), kept = warnings(input, declared);
  assert.deepEqual(fresh.map(({ spread }) => spread), ['a'], 'the first sheet that uses it');
  assert.deepEqual(kept.map(({ spread, message }) => [spread, message]), fresh.map(({ spread, message }) => [spread, message]));
  assert.match(fresh[0].message, /takes 0\.6 s/);
});

test('nothing is measured outside a check, such as in an export', () => {
  const declared = template({ slow: { label: 'Slow', render: () => { takes(900); return createElement(Spread); } } });
  const times = measureLayouts();
  stopMeasuringLayouts();
  const input = book([{ id: 'a', definition: 'slow' }]);
  const sequence = pageSequence(input.project.spreads.map((spread) => layoutFootprint(spread, declared.spreads)), format);
  renderToStaticMarkup(createElement(SpreadView, { book: input, template: declared, format: resolveFormat(format), spread: input.project.spreads[0],
    page: sequence.spreads[0].page, index: bookIndex(input, declared, sequence), positions: {}, renderPhotos: false }));
  assert.equal(times.size, 0);
});

test('a later check that measures another time does not report the same slow layout to an agent as new', () => {
  const seen = new Map<string, ReadonlySet<string>>();
  const found = (seconds: number, layout = 'search') => [{ code: 'layout-slow', stage: 'render', severity: 'warning', message: 'Layout ' + layout + ' takes ' + seconds + ' s.',
    location: { spread: 'b' }, details: { layout, renderMs: seconds * 1000 } }] as Parameters<typeof diagnosticsSince>[2];
  diagnosticsSince(seen, 's', found(5.1));
  assert.deepEqual(diagnosticsSince(seen, 's', found(5.3)).diagnostics, []);
  assert.equal(diagnosticsSince(seen, 's', found(5.3, 'other')).diagnostics.length, 1, 'another layout is');
});

for (const name of ['starter', 'calendar', 'typography']) test('no layout of the ' + name + ' sample is slow', async (t) => {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-layout-time-')));
  t.after(async () => { await SourceStore.drain(); await SourceStore.release(join(work, 'book')); await rm(work, { recursive: true, force: true }); });
  configureSourceStore(join(work, 'source-cache'));
  const folder = join(work, 'book');
  // The whole starter: the lean copy of the unit tests has no map library, which its template sets up when it loads.
  await copySample(resolve('sample', name), folder);
  const opened = await loadProject(folder, join(work, 'cache'));
  Object.assign(globalThis, { ImageFlowRuntime: runtime, ImageFlowReact: React, ImageFlowJSX: jsx });
  const bundle = join(work, 'template.mjs');
  await writeFile(bundle, opened.assets.files.get('template.js')!);
  const input = renderData(opened, 'check', 'export');
  setTemplateAssets(input.template.assets);
  setTemplateFiles(input.files);
  const declared = chooseFormat(templateSchema.parse(normalizeTemplate((await import(pathToFileURL(bundle).href)).default)), input.project.format);
  const times = check(input, declared);
  assert.ok(times.length >= input.project.spreads.length, 'every sheet was measured');
  const slowest = times.reduce((most, time) => time.ms > most.ms ? time : most);
  t.diagnostic('slowest: ' + slowest.layout + ' on ' + slowest.spread + ', ' + slowest.ms.toFixed(1) + ' ms');
  assert.deepEqual(slowLayoutWarnings(times, located), []);
});

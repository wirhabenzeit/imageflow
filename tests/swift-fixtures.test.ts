// The print format, the page sequence and the cover geometry are rules in two languages: the page that draws a book has them here, the app in mac/Sources/BookCore/Template (`PrintFormat`,
// `PageSequence`, `CoverFormat`). Both run against the same fixtures, which are those of mac/Tests/BookCoreTests (`TemplateTests`, `SheetListTests`): a rule changed in one language alone fails here or there.
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { test } from 'node:test';
import { resolveCover } from '../src/cover';
import type { CoverFormat } from '../src/cover';
import { pageLabel, pageSequence, resolveFormat, sheetPages } from '../src/format';
import type { PrintFormat, ResolvedFormat, SheetPage, Span } from '../src/format';

type Info = { printFormats: Record<string, PrintFormat>; coverFormats?: Record<string, CoverFormat> };
type Sides = ('left' | 'right')[] | null;
type Fixture = {
  info: Info;
  sizes: { format: string; label: string; resolved: ResolvedFormat }[];
  covers: { format: string; pages: number; provisional?: boolean; madeFor?: number; geometry?: object }[];
  sequences: { format: string; runs: [Span, Sides, number][]; shown: string; pages: string; count: number; issues: object[]; shortfall?: object }[];
};
const folder = new URL('../mac/Tests/BookCoreTests/Fixtures/', import.meta.url);
const read = <T>(path: string): T => JSON.parse(readFileSync(new URL(path, folder), 'utf8'));
const named = (kind: string) => readdirSync(new URL(kind, folder)).filter((name) => name.endsWith('.json')).map((name) => name.slice(0, -5));
/** As JSON has it: without the fields that are undefined. */
const plain = (value: unknown): unknown => JSON.parse(JSON.stringify(value));
const templates = named('template').map((name) => ({ name, ...read<Fixture>('template/' + name + '.json') }));

test('the sizes of a print format are those the app has', () => {
  let count = 0;
  for (const { name, info, sizes } of templates) for (const { format, label, resolved } of sizes) {
    assert.equal(info.printFormats[format].label, label);
    assert.deepEqual(plain(resolveFormat(info.printFormats[format])), resolved, name + ' ' + format);
    count++;
  }
  for (const name of named('sheet-list')) {
    const { template, formats } = read<{ template: string | Info; formats: { format: string; pages: SheetPage[] }[] }>('sheet-list/' + name + '.json');
    const held = typeof template === 'string' ? read<{ info?: Info; template?: Info }>(template + '.json') : { info: template };
    const info = (held.info ?? held.template)!;
    for (const { format, pages } of formats) { assert.deepEqual(plain(sheetPages(resolveFormat(info.printFormats[format]))), pages, name + ' ' + format); count++; }
  }
  assert.ok(count > 20, String(count));
});

test('a book\'s pages and what is wrong with them are what the app says', () => {
  let count = 0;
  for (const { name, info, sequences } of templates) for (const { format, runs, ...expected } of sequences) {
    const spans = runs.flatMap(([span, sides, times]) => Array.from({ length: times }, () => ({ span, ...(sides ? { sides } : {}) })));
    const { spreads, count: pages, issues, shortfall } = pageSequence(spans, info.printFormats[format]);
    assert.deepEqual(plain({ shown: spreads.map(({ span, sides }) => sides[0] === 'page' ? 'page' : span).join(' '), pages: spreads.map(({ page }) => pageLabel(page)).join(' '), count: pages, issues, shortfall }),
      expected, name + ' ' + format + ' ' + JSON.stringify(runs));
    count++;
  }
  assert.ok(count > 500, String(count));
});

test('the cover for a number of pages is the one the app has', () => {
  let count = 0;
  for (const { name, info, covers } of templates) for (const { format, pages, provisional, madeFor, geometry } of covers) {
    const cover = resolveCover({ interior: info.printFormats[format], cover: info.coverFormats?.[format] }, pages), what = name + ' ' + format + ' ' + pages;
    if (cover.status === 'unavailable') { assert.equal(geometry, undefined, what); continue; }
    const { output, ...made } = cover.geometry;
    assert.deepEqual([cover.status === 'provisional', cover.status === 'provisional' ? cover.previewPages : cover.interiorPages], [provisional, madeFor], what);
    assert.deepEqual(plain(made), geometry, what);
    count++;
  }
  assert.ok(count > 100, String(count));
});

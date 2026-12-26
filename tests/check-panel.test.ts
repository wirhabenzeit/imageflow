import assert from 'node:assert/strict';
import test from 'node:test';
import { transform } from 'esbuild';
import { templateLocation } from '../desktop/source-location';
import { checkPanel, statusPanel } from '../src/check-panel';
import { cachedPreviewText } from '../src/source-locations';
import type { Issue, RenderStatus } from '../src/desktop';
import { templateLocator } from '../src/template-location';

// Only what the panel reads of a book.
const book = { project: { spreads: [], params: {}, texts: { story: 'texts/story.md' }, files: { track: 'files/track.gpx' } }, texts: { story: '# The way north\n\nIt rained.' },
  photos: { p1: { title: 'Harbour' } }, sources: { 'photo:p2': { kind: 'photo', id: 'p2', name: 'IMG_2.jpg' } } } as unknown as Parameters<typeof checkPanel>[0];
const low = (source: string, extra: Partial<Issue> = {}): Issue => ({ message: source + ' is 170 ppi (minimum 180).', code: 'photo-resolution-low', spread: 's1', box: 'hero', source, sourceKind: 'photo',
  details: { ppi: 170, minimumPpi: 180 }, ...extra });

test('the panel has one row per problem, names instead of IDs, and what tells each place from the others', () => {
  const rows = checkPanel(book, { errors: [low('p1'), low('p2', { spread: 's2', page: 'right' })], warnings: [
    { message: 'Text story is longer than its boxes.', code: 'template:note', source: 'story', spread: 's3' },
    { message: 'The file track cannot be drawn.', code: 'template:note', source: 'track', cover: true }] }, (_, contents) => contents.split('\n')[0].slice(2));
  assert.deepEqual(rows.map(({ level, title, items }) => [level, title, items.length]), [['error', 'Low resolution', 2], ['warning', 'Note', 2]]);
  assert.deepEqual(rows[0].items.map(({ source, text, spread, page, box }) => [source?.name, text, spread, page, box]),
    [['Harbour', '170 ppi, needs 180', 's1', undefined, 'hero'], ['IMG_2.jpg', '170 ppi, needs 180', 's2', 'right', 'hero']]);
  assert.deepEqual(rows[1].items.map(({ source }) => [source?.kind, source?.name]), [['text', 'The way north'], ['file', 'track.gpx']]);
  assert.deepEqual(rows[1].messages, ['Text The way north is longer than its boxes.', 'The file track.gpx cannot be drawn.']);
  assert.equal(new Set(rows.flatMap(({ items }) => items.map(({ key }) => key))).size, 4, 'each place has a key of its own');
  assert.equal(rows[0].items[0].copy.includes('p1 is 170 ppi'), true, 'the copied message is the finding’s own');
});

test('originals that are elsewhere are one informational row, with a title per sheet', () => {
  const away = (source: string, extra: Partial<Issue>): Issue => ({ message: cachedPreviewText('Original missing'), code: 'source-unavailable', source, sourceKind: 'photo', state: 'missing', away: 'other-mac', ...extra });
  const [row, ...others] = checkPanel(book, { errors: [away('p1', { spread: 's1' }), away('p2', { spread: 's1' }), away('p2', { cover: true })], warnings: [] });
  assert.equal(others.length, 0);
  assert.deepEqual([row.level, row.away, row.title], ['info', 'other-mac', '2 originals are on another Mac. Needed for printing.']);
  assert.deepEqual(row.scoped, { s1: '2 originals are on another Mac. Needed for printing.', '.cover': '1 original is on another Mac. Needed for printing.' });
});

test('what the app found itself comes with the page’s findings, with its place in the template', () => {
  const ready = { state: 'ready', id: 'x', pages: 4, errors: [], warnings: [low('p1')] } as unknown as RenderStatus;
  const rows = statusPanel(book, ready, undefined, [{ message: "Type 'number' is not assignable to type 'string'.", code: 'typescript-error', path: 'template/index.tsx', line: 4, column: 2 }]);
  assert.deepEqual(rows.map(({ title }) => title), ['TypeScript error', 'Low resolution']);
  assert.deepEqual(rows[0].items.map(({ path, line, column }) => [path, line, column]), [['template/index.tsx', 4, 2]]);
  assert.match(rows[0].items[0].copy, /\(template\/index\.tsx:4\)$/);
});

test('a layout that threw names the line of the template, as the Electron app does', async () => {
  const source = 'export function a(x: number) {\n  if (x > 1) {\n    throw new Error("one");\n  }\n  return x;\n}\n';
  const { code, map } = await transform(source, { loader: 'ts', sourcemap: true, sourcefile: 'index.tsx', format: 'esm' });
  const lines = code.split('\n'), line = lines.findIndex((text) => text.includes('throw')), column = lines[line].indexOf('throw');
  const stack = 'Error: one\n    at r (https://host/assets/render.js:9:9)\n    at a (https://host/render/x/template/template.js:' + (line + 1) + ':' + (column + 3) + ')';
  const locate = templateLocator(map)!;
  const expected = templateLocation(stack, { assets: { files: new Map([['template.js.map', Buffer.from(map)]]) } } as unknown as Parameters<typeof templateLocation>[1]);
  assert.deepEqual(expected?.line, 3);
  assert.deepEqual(locate(stack), expected);
  assert.equal(locate('Error\n    at r (https://host/assets/render.js:1:1)'), undefined);
  assert.equal(templateLocator('not a map'), undefined);
  const failed = { state: 'error', message: 'x', layoutFailures: [{ spread: 's1', message: 'Layout could not render: one', stack }] } as unknown as RenderStatus;
  const [row] = statusPanel(book, failed, locate);
  assert.deepEqual([row.title, row.items[0].spread, row.items[0].path, row.items[0].line], ['Layout failed', 's1', 'template/index.tsx', 3]);
});

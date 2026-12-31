import assert from 'node:assert/strict';
import { test } from 'node:test';
import { contactSheetLayout, fixtureBannerHeight } from '../src/authoring-artwork';
import type { TemplateInfo } from '../src/desktop';
import { fixtureRequestSchema } from '../src/fixtures';
import { mm } from '../src/format';
import type { PrintFormat } from '../src/format';
import { parseMcpArguments } from '../src/mcp-contract';
import { p } from '../src/parameters';
import type { Project } from '../src/project';

const format = (label: string, width: number): PrintFormat => ({
  label, trim: { width: mm(width), height: mm(200) },
  bleed: { top: mm(3), bottom: mm(3), outside: mm(3), binding: mm(0) },
  safe: { top: mm(10), bottom: mm(10), outside: mm(10), binding: mm(10) },
  structure: { delivery: 'pages', ends: 'single-pages', pageCount: { min: 2, max: 200, step: 2 } },
  output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
});
const template: TemplateInfo = {
  version: '1', parameters: {}, formatId: 'square', formats: { square: 'Square', landscape: 'Landscape' }, format: format('Square', 200),
  spreads: {
    main: { label: 'Story', span: 'spread', parameters: { heading: p.string({ label: 'Heading', default: 'North', multiline: true, maxLength: 40 }) },
      boxes: { hero: { type: 'photo', label: 'Hero', parameters: {} }, story: { type: 'markdown', label: 'Story', parameters: {} } }, elements: {} },
    chapter: { label: 'Divider', span: 'spread', parameters: { rule: p.boolean({ label: 'Rule', default: false }) }, boxes: {}, elements: {} },
    map: { label: 'Map', span: 'spread', parameters: {}, boxes: {},
      elements: { route: { label: 'Route', parameters: { track: p.file({ label: 'Track', accept: ['.gpx'] }) } } } },
    cover: { label: 'Cover', span: 'spread', parameters: { title: p.string({ label: 'Title', default: '', placeholder: 'Summer' }) }, boxes: {}, elements: {} },
  },
};

test('fixture contact sheets reserve a banner inside the requested edge', () => {
  for (const maxEdge of [128, 600, 1600]) {
    const header = fixtureBannerHeight(maxEdge);
    const sizes = [{ widthMm: 400, heightMm: 200 }, { widthMm: 200, heightMm: 200 }, { widthMm: 200, heightMm: 300 }];
    const grid = contactSheetLayout(sizes, maxEdge, 2, header);
    assert.ok(Math.max(grid.width, grid.height) <= maxEdge);
    assert.ok(grid.cells.every(({ y, label }) => y >= header && label.y + label.height <= grid.height));
  }
  assert.deepEqual(contactSheetLayout([{ widthMm: 100, heightMm: 100 }], 400, 1), contactSheetLayout([{ widthMm: 100, heightMm: 100 }], 400, 1, 0));
});

test('check_book accepts fixtures only on their own', () => {
  const project = 'handle';
  assert.doesNotThrow(() => parseMcpArguments('check_book', { project, fixtures: { formats: 'all', preview: {} } }));
  assert.throws(() => parseMcpArguments('check_book', { project, fixtures: {}, preview: { target: { spread: 'one' } } }), /fixtures/);
  assert.throws(() => parseMcpArguments('check_book', { project, fixtures: { cases: ['huge'] } }));
  assert.throws(() => parseMcpArguments('check_book', { project, fixtures: { preview: { maxEdge: 64 } } }));
});

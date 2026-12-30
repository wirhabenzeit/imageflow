import assert from 'node:assert/strict';
import { test } from 'node:test';
import { contactSheetLayout, fixtureBannerHeight } from '../src/authoring-artwork';
import type { TemplateInfo } from '../src/desktop';
import { FixtureError, fixtureFiles, fixtureMarkdown, fixtureProject, fixtureRequestSchema, planFixtures, sampleExtension, valuesLabel } from '../src/fixtures';
import type { FixtureSourceIds } from '../src/fixtures';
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
const ids: FixtureSourceIds = { photo: { landscape: 'land', portrait: 'port' }, file: (extension) => 'file' + extension.replace('.', '-'),
  sample: (extension, variant) => variant + extension.replace('.', '-') };
const plan = (request: unknown = {}) => planFixtures(template, fixtureRequestSchema.parse(request));

test('fixture plans cover every applicable layout and case and list what they skip', () => {
  const result = plan();
  assert.deepEqual(result.formats, ['square']);
  assert.deepEqual(result.cells.map(({ layout, case: fixture }) => layout + '/' + fixture), [
    'main/typical', 'main/long-text', 'main/empty', 'main/portrait-photos',
    'chapter/typical',
    'map/typical', 'map/empty', 'map/malformed-files', 'map/alternate-files',
    'cover/typical', 'cover/long-text', 'cover/empty',
  ]);
  assert.ok(result.skipped.some(({ layout, case: fixture, reason }) => layout === 'chapter' && fixture === 'long-text' && /no string/.test(reason)));
  assert.ok(result.skipped.some(({ layout, case: fixture }) => layout === 'main' && fixture === 'malformed-files'));
  assert.ok(result.skipped.some(({ format: skipped, reason }) => skipped === 'landscape' && /Not requested/.test(reason)));
  assert.equal(new Set(result.cells.map(({ spread }) => spread)).size, result.cells.length);
  assert.equal(result.cells[1].label, 'Story · Long text');

  assert.deepEqual(plan({ formats: 'all' }).formats, ['square', 'landscape']);
  assert.ok(!plan({ formats: 'all' }).skipped.some(({ format: skipped }) => skipped));
  assert.throws(() => plan({ layouts: ['missing'] }), { code: 'LAYOUT_NOT_FOUND' });
  assert.throws(() => plan({ formats: ['a4'] }), { code: 'FORMAT_NOT_FOUND' });
  assert.throws(() => plan({ preview: { cells: [{ layout: 'chapter', case: 'empty' }] } }), { code: 'FIXTURE_NOT_FOUND' });
  assert.throws(() => plan({ formats: ['square'], preview: { printFormat: 'landscape' } }), { code: 'FIXTURE_NOT_FOUND' });
  const preview = plan({ layouts: ['main'], cases: ['empty', 'typical'], preview: { cells: [{ layout: 'main', case: 'empty' }] } });
  assert.deepEqual(preview.cells.map(({ case: fixture }) => fixture), ['empty', 'typical']);
  assert.deepEqual(preview.preview?.cells.map(({ case: fixture }) => fixture), ['empty']);
  assert.equal(preview.preview?.maxEdge, 1200);
});

test('fixture skip advice respects the per-check format limit', () => {
  const five: TemplateInfo = { ...template, formats: { a: 'A', b: 'B', c: 'C', d: 'D', e: 'E' }, formatId: 'a' };
  const explicit = planFixtures(five, fixtureRequestSchema.parse({ formats: ['a', 'b', 'c', 'd'] }));
  const skippedE = explicit.skipped.find(({ format: skipped }) => skipped === 'e');
  assert.ok(skippedE && !/"all"/.test(skippedE.reason) && skippedE.reason.includes('formats: ["e"]'), skippedE?.reason);
  const current = planFixtures(five, fixtureRequestSchema.parse({}));
  assert.match(current.skipped.find(({ format: skipped }) => skipped === 'b')!.reason, /formats: \["b","c","d","e"\]/);
  const all = planFixtures(five, fixtureRequestSchema.parse({ formats: 'all' }));
  assert.deepEqual(all.formats, ['a', 'b', 'c', 'd']);
  assert.match(all.skipped.find(({ format: skipped }) => skipped === 'e')!.reason, /formats: \["e"\]/);
});

test('fixture plans stay bounded and report the cells they leave out', () => {
  const many: TemplateInfo = { ...template, spreads: Object.fromEntries(Array.from({ length: 30 }, (_, i) => ['layout' + i, template.spreads.main])) };
  const result = planFixtures(many, fixtureRequestSchema.parse({}));
  assert.equal(result.layouts.length, 24);
  assert.equal(result.cells.length, 48);
  assert.ok(result.skipped.some(({ layout, case: fixture, reason }) => layout === 'layout24' && !fixture && /24 layouts/.test(reason)));
  assert.ok(result.skipped.some(({ reason }) => /48 fixtures/.test(reason)));
  assert.ok(!fixtureRequestSchema.safeParse({ layouts: Array.from({ length: 25 }, (_, i) => 'l' + i) }).success);
});

test('fixture spreads carry synthetic content for each case without touching saved spreads', () => {
  const saved: Project = { schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, format: 'square',
    params: { tone: 'warm' }, texts: { real: 'texts/real.md' }, files: {}, spreads: [{ id: 'one', definition: 'main', params: {}, boxes: {}, elements: {} }] };
  const cells = plan({ formats: ['landscape'] }).cells;
  const { project, markdown } = fixtureProject(saved, template, 'landscape', cells, ids);
  assert.equal(project.format, 'landscape');
  assert.deepEqual(project.params, { tone: 'warm' });
  assert.equal(saved.spreads.length, 1);
  assert.deepEqual(project.spreads.map(({ id }) => id), cells.map(({ spread }) => spread));
  const spread = (layout: string, fixture: string) => project.spreads.find(({ id }) => id === 'fixture-' + fixture + '-' + layout)!;

  assert.equal(spread('main', 'typical').params.heading, 'North');
  assert.equal(spread('main', 'typical').boxes.hero.photo, 'land');
  assert.equal(spread('main', 'portrait-photos').boxes.hero.photo, 'port');
  const long = spread('main', 'long-text');
  assert.equal(String(long.params.heading).length, 40);
  assert.equal(markdown[String(long.boxes.story.text)], fixtureMarkdown.long);
  assert.ok(fixtureMarkdown.long.split(/\s+/).length > 2000);
  assert.notEqual(long.boxes.story.text, spread('main', 'typical').boxes.story.text);
  assert.equal(markdown[String(spread('main', 'typical').boxes.story.text)], fixtureMarkdown.typical);
  const empty = spread('main', 'empty');
  assert.equal(empty.params.heading, '');
  assert.equal(empty.boxes.hero.photo, undefined);
  assert.equal(empty.boxes.story.text, undefined);
  assert.equal(spread('map', 'malformed-files').elements.route.params.track, 'file-gpx');
  assert.equal(spread('map', 'typical').elements.route.params.track, 'typical-gpx');
  assert.equal(spread('map', 'alternate-files').elements.route.params.track, 'alternate-gpx');
  assert.equal(spread('map', 'empty').elements.route.params.track, undefined);
  assert.equal(spread('cover', 'typical').params.title, 'Summer');
  assert.equal(project.texts.real, 'texts/real.md');
});

test('synthetic GPX fixtures are valid tracks with and without elevation', () => {
  const { typical, alternate } = fixtureFiles['.gpx'];
  const segments = (text: string) => text.match(/<trkseg>/g)?.length ?? 0;
  const points = (text: string) => [...text.matchAll(/<trkpt lat="([-\d.]+)" lon="([-\d.]+)">/g)].map(([, lat, lon]) => [Number(lat), Number(lon)]);
  assert.equal(segments(typical), 1);
  assert.equal(typical.match(/<ele>/g)?.length, points(typical).length);
  assert.ok(points(typical).length > 100);
  assert.equal(segments(alternate), 3);
  assert.ok(!alternate.includes('<ele>') && !alternate.includes('<time>'));
  for (const [lat, lon] of [...points(typical), ...points(alternate)]) assert.ok(Math.abs(lat - 46.5) < 0.2 && Math.abs(lon - 8.1) < 0.2);
  assert.equal(sampleExtension(['.GPX', '.txt']), '.gpx');
  assert.equal(sampleExtension(['.csv']), undefined);
});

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

test('facing-page fixtures exercise every allowed side with independent text and blank disallowed sides', () => {
  const pages: TemplateInfo = { ...template, spreads: {
    either: { ...template.spreads.main, span: 'page' },
    left: { ...template.spreads.main, span: 'page', sides: ['left'] },
    right: { ...template.spreads.main, span: 'page', sides: ['right'] },
  } };
  const cells = planFixtures(pages, fixtureRequestSchema.parse({ cases: ['typical'] })).cells;
  assert.deepEqual(cells.map(({ layout }) => layout), ['either', 'left', 'right']);
  const saved: Project = { schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' },
    params: {}, texts: {}, files: {}, spreads: [] };
  const { project, markdown } = fixtureProject(saved, pages, 'square', cells, ids);
  assert.equal(project.schemaVersion, 2);
  assert.ok(project.spreads.every(({ split, boxes }) => split && !Object.keys(boxes).length));
  const [either, left, right] = project.spreads;
  assert.deepEqual(Object.keys(either.pages!), ['left', 'right']);
  assert.deepEqual(Object.keys(left.pages!), ['left']);
  assert.deepEqual(Object.keys(right.pages!), ['right']);
  assert.equal(either.pages!.left!.boxes.hero.photo, 'land');
  assert.equal(either.pages!.right!.boxes.hero.photo, 'land');
  const leftText = either.pages!.left!.boxes.story.text!;
  const rightText = either.pages!.right!.boxes.story.text!;
  assert.notEqual(leftText, rightText);
  assert.equal(markdown[leftText], fixtureMarkdown.typical);
  assert.equal(markdown[rightText], fixtureMarkdown.typical);
  // Independent state objects keep a fixture's page edits from mutating its facing fixture.
  either.pages!.left!.params.heading = 'Edited';
  assert.equal(either.pages!.right!.params.heading, 'North');
  assert.equal(saved.schemaVersion, 1);
  assert.deepEqual(saved.spreads, []);

  const calendar: TemplateInfo = { ...pages, structures: { calendar: { facingPages: false, pageCount: { min: 1, max: 20, step: 1 } } } };
  const standalone = fixtureProject(saved, calendar, 'calendar', cells, ids);
  assert.equal(standalone.project.schemaVersion, 1);
  assert.ok(standalone.project.spreads.every(({ split, pages, boxes }) => !split && !pages && boxes.story.text));
});

test('fixtures test settings at the values a request gives, and choose the layouts that have them (API-021)', () => {
  const settings: TemplateInfo = { ...template,
    parameters: { dayHeads: p.boolean({ label: 'Day heads', default: true }), paper: p.enum({ label: 'Paper', options: ['white', 'cream'], default: 'white' }) },
    spreads: { ...template.spreads,
      grid: { label: 'Grid', span: 'spread', parameters: { cells: p.enum({ label: 'Cells', options: ['fit', 'fill'], default: 'fit' }) },
        boxes: { one: { type: 'photo', label: 'One', parameters: { edge: p.enum({ label: 'Edge', options: ['margin', 'bleed'], default: 'margin' }) } } },
        elements: { caption: { label: 'Caption', parameters: { size: p.integer({ label: 'Size', default: 9, min: 6, max: 14 }) } } } },
    } };
  const planned = (request: unknown) => planFixtures(settings, fixtureRequestSchema.parse(request));
  const chosen = planned({ params: { cells: 'fill', edge: 'bleed', size: 12 }, cases: ['typical'] });
  assert.deepEqual(chosen.layouts, ['grid'], 'without layouts, those with the settings');
  assert.deepEqual(chosen.values, { params: { cells: 'fill', edge: 'bleed', size: 12 } });
  const named = planned({ params: { cells: 'fill' }, layouts: ['grid', 'main'] });
  assert.deepEqual(named.layouts, ['grid']);
  assert.ok(named.skipped.some(({ layout, reason }) => layout === 'main' && /none of the settings/.test(reason)));
  assert.deepEqual(planned({ params: { cells: 'fill' }, document: { paper: 'cream' }, layouts: ['grid', 'main'] }).layouts, ['grid', 'main'],
    'a document setting is tested in every named layout');
  assert.deepEqual(planned({ params: { cells: 'fill' }, document: {}, layouts: ['grid', 'main'] }).layouts, ['grid'],
    'an empty document sets nothing, so a layout without the settings is still skipped');

  const error = (request: unknown) => {
    try { planned(request); } catch (caught) { return caught as FixtureError; }
    assert.fail('expected an error');
  };
  assert.deepEqual([error({ params: { cell: 'fill' } }).code, error({ params: { cell: 'fill' } }).message],
    ['PARAMETER_NOT_FOUND', 'No tested layout has a setting cell. Did you mean cells?']);
  assert.match(error({ params: { dayHeads: false } }).message, /document setting: pass it in document/);
  assert.match(error({ params: { cells: 'wide' } }).message, /^grid · cells cannot be "wide"; it takes one of fit, fill\.$/);
  assert.match(error({ params: { size: 20 } }).message, /a whole number from 6 up to 14/);
  assert.match(error({ params: { heading: 'North' } }).message, /the fixture cases fill it/);
  assert.match(error({ document: { paper: 'blue' } }).message, /^Document · paper cannot be "blue"/);
  assert.equal(error({ document: { papr: 'white' } }).code, 'PARAMETER_NOT_FOUND');

  // The values reach every fixture's layout, boxes and elements, and the fixture book's document settings.
  const { project } = fixtureProject({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, format: 'square',
    params: { dayHeads: true, paper: 'white' }, texts: {}, files: {}, spreads: [] }, settings, 'square', chosen.cells, ids,
    { params: { cells: 'fill', edge: 'bleed', size: 12 }, document: { dayHeads: false } });
  const spread = project.spreads[0];
  assert.deepEqual([spread.params.cells, spread.boxes.one.params.edge, spread.elements.caption.params.size], ['fill', 'bleed', 12]);
  assert.equal(spread.boxes.one.photo, 'land', 'the case still fills the content');
  assert.deepEqual(project.params, { dayHeads: false, paper: 'white' });
  assert.equal(valuesLabel({ params: { cells: 'fill' }, document: { dayHeads: false } }), 'dayHeads false, cells fill');
  assert.equal(valuesLabel({ params: { theme: 'dark' }, document: { theme: 'light' } }), 'theme light, theme dark', 'one name in both is named twice');
});

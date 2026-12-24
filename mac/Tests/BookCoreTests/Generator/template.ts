// What a template declares, for the panels: its declarations as the page reports them, which of them are refused, and what
// the helpers of src/ make of them (sizes, covers, page sequences, variants, values).
import { join } from 'node:path';
import { readDeclarations } from '../../../service/template-reader';
import { resolveCover } from '../../../../src/cover';
import { coverLayoutsOffered, withDefaultCover } from '../../../../src/default-cover';
import type { TemplateInfo } from '../../../../src/desktop';
import { editorOwnedDocument } from '../../../../src/editor-session';
import { hasFacingPages, inch, mm, pageLabel, pageSequence, printFormat, pt, resolveFormat } from '../../../../src/format';
import type { PrintFormat, Span } from '../../../../src/format';
import { familyLayouts, pickerAxes, pickerFamily, resolveVariant } from '../../../../src/layouts';
import { p, resolveParams } from '../../../../src/parameters';
import type { Parameter, Parameters } from '../../../../src/parameters';
import { boxDeclaration } from '../../../../src/photo-sets';
import { chooseFormat, templateInfo, templateSchema } from '../../../../src/template';
import { byLine, clone, inFormat, Random, readTemplate, seedOf } from './shared';
import type { Fixture, Json } from './shared';

/** A template that declares everything there is, which no sample does. */
export function complete(): Json {
  const all = (length: Json) => ({ top: length, right: length, bottom: length, left: length });
  const output = { container: 'pdf', colorSpace: 'sRGB', transparency: 'forbid', resolution: { min: 150, target: 300, max: 600 }, minTextSize: pt(6), maxFileSize: 250_000_000 } as const;
  const render = () => null, component = () => null;
  const every = {
    flag: p.boolean({ label: 'Flag', description: 'Turns it on.', default: true }), words: p.string({ label: 'Words', default: 'a', multiline: true, maxLength: 40, placeholder: 'Write' }),
    marked: p.string({ label: 'Marked', default: '*a*', markdown: 'inline', maxLength: 8 }), count: p.integer({ label: 'Count', default: 2, min: 1, max: 12, step: 2, unit: 'pt' }),
    ratio: p.number({ label: 'Ratio', default: 0.5, min: 0, max: 1, step: 0.05, unit: '%' }), choice: p.enum({ label: 'Choice', options: { b: 'Second', a: 'First', 7: 'Seventh' }, default: 'a' }),
    plain: p.enum({ label: 'Plain choice', options: ['x', 'y z'], default: 'x' }), accent: p.color({ label: 'Accent', default: '#AAbbcc' }),
    day: p.date({ label: 'Day', default: '2026-02-01', min: '2025-01-01', max: '2027-12-31', precision: 'day' }), month: p.date({ label: 'Month', default: '2026-02-01', precision: 'month' }),
    track: p.file({ label: 'Track', accept: ['.gpx', '.json'] }),
    stops: p.list({ label: 'Stops', description: 'Places on the way.', min: 1, max: 3, default: [{ id: 'one', name: 'Bodø' }, { km: 4 }],
      item: { name: p.string({ label: 'Name', default: '-', maxLength: 12, placeholder: 'Place' }), 9: p.boolean({ label: 'Nine', default: false }), km: p.number({ label: 'Kilometres', default: 0, min: 0, unit: 'km' }) } }),
  };
  const controls = ['flag', { parameter: 'words', label: 'Text', description: 'What it says.', when: { flag: true, choice: ['a', 'b'] } },
    { group: 'Numbers', description: 'How many.', when: { choice: 'a' }, controls: ['count', { group: 'Inner', controls: [{ parameter: 'ratio' }], when: { count: [1, 3] } }, 'accent'] }];
  const boxes = {
    hero: { type: 'photo', label: 'Photo', parameters: { ...every, caption: p.boolean({ label: 'Caption', default: false, shows: 'caption' }) }, controls, bar: ['ratio', 'flag'] },
    body: { type: 'markdown', label: 'Text', flowOrder: 2, composition: 'columns', bar: [] }, aside: { type: 'markdown', label: 'Aside', flowOrder: 1 },
    strip: { type: 'photoSet', label: 'Strip', min: 1, max: 3, parameters: every, controls, bar: ['flag'] }, more: { type: 'photoSet', label: 'More' },
  };
  const { strip: _strip, more: _more, body: { flowOrder: _order, ...body }, aside: _aside, ...rest } = boxes;
  const elements = {
    map: { label: 'Map', parameters: every, controls: ['flag'], bar: ['flag'], editor: { label: 'Edit map', parameters: ['track', 'stops'], spread: ['zoom'], component, presentation: 'inline' } },
    chart: { label: 'Chart', parameters: every, editor: { parameters: ['track'], component } }, line: { label: 'Line' },
  };
  const variant = (family: string, tags: Json, more: Json = {}) => ({ label: family + ' ' + Object.values(tags).join(' '), family, variant: tags, render, ...more });
  const cover = (outer: string) => ({ kind: 'wrap', outer: { kind: outer, insets: all(mm(10)) }, safe: { back: all(mm(5)), spine: all(mm(2)), front: { ...all(mm(5)), left: mm(9.3) } } });
  const facing = printFormat({ label: 'Square', trim: { width: pt(846), height: pt(846) }, bleed: { all: pt(9), binding: pt(0) }, safe: { all: pt(18), binding: pt(36) }, pageCount: { min: 20, max: 241, step: 2 } });
  return {
    id: 'complete', version: '3.1', label: 'Complete', description: 'Everything at once.', basedOn: { id: 'starter', version: '1' }, preview: './preview.jpg', language: 'en', contract: 1,
    requires: ['layout-family-choices', 'cover-box-bar'], network: ['https://tiles.example.com', 'https://*.example.org:8443', 'https://tiles.example.com'],
    parameters: { ...every, title: p.string({ label: 'Title', default: 'Untitled' }), subtitle: p.string({ label: 'Subtitle', default: '' }) }, controls,
    editors: { titles: { label: 'Titles', parameters: ['title'], component, presentation: 'inline' }, other: { parameters: ['subtitle'], component } },
    formats: { square: facing, 2024: printFormat({ label: 'Lay-flat', trim: { width: inch(11), height: inch(8.5) }, bleed: { all: inch(0.125), binding: inch(0.0625) }, safe: inch(0.25), delivery: 'spreads', pageCount: { min: 28, max: 112, step: 4 }, output }),
      uncovered: { ...facing, label: 'No cover', structure: { ...facing.structure, ends: 'inside-covers', facingPages: true } },
      wall: printFormat({ label: 'Wall calendar', facingPages: false, trim: { width: mm(297), height: mm(210.1) }, bleed: { top: mm(3), bottom: mm(4), left: mm(5), right: mm(1.7) }, safe: { all: mm(5), left: mm(12) }, pageCount: { min: 13, max: 14, step: 1 }, output: { transparency: 'forbid' } }) },
    defaultFormat: 'square',
    coverFormats: {
      square: { ...cover('bleed'), height: pt(864), panels: { back: pt(879), front: pt(878.5) }, flaps: { safe: { back: all(pt(18)), front: all(pt(18)) } }, output,
        safe: { back: all(pt(18)), spine: all(pt(17)), front: all(pt(18)) },
        widths: { kind: 'page-bands', bands: [[20, 50, 33, 284], [52, 100, 41, 280], [102, 160, 54, 273], [162, 241, 66, 267]].map(([from, to, spine, flap]) => ({ from, to, value: { spine: pt(spine), flaps: { back: pt(flap), front: pt(flap + .1) } } })) } },
      2024: { ...cover('wrap'), height: mm(296), panels: { back: mm(296), front: mm(296) }, widths: { kind: 'fixed', value: { spine: mm(11.5) } }, foldAvoidance: { back: mm(12), front: mm(0) }, output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' } },
      wall: { ...cover('wrap'), height: mm(210), panels: { back: mm(297), front: mm(297) }, widths: { kind: 'fixed', value: { spine: mm(3) } }, foldAvoidance: { back: mm(8), front: mm(7.7) }, output },
    },
    coverLayouts: {
      only2024: { label: 'Wrapped', formats: ['2024', 'wall'], parameters: every, controls, boxes: { ...rest, body: { ...body, controls: [] } }, elements: { map: { ...elements.map, editor: { ...elements.map.editor, spread: undefined } } }, render },
      plain: { label: 'Plain', render }, square: { label: 'Square only', formats: ['square'], render },
    },
    compositions: { columns: () => null },
    layoutFamilies: {
      grid: { label: 'Grid', picker: { choice: { tag: 'size', options: { 2: 'Two', 3: 'Three' } } } },
      tiles: { label: 'Tiles', picker: { label: 'Tile', choices: [{ tag: 'size', label: 'Size', options: { small: 'S', large: 'L' } }, { tag: 'columns', label: 'Columns', options: { 1: 'One', 2: 'Two' } }, { tag: 'framed', label: 'Frame', options: { true: 'Yes', false: 'No' } }] } },
      drawn: { label: 'Drawn', picker: { label: 'Style', component, choices: [{ tag: 'style', label: 'Style', options: { a: 'A', b: 'B' } }] } },
      alone: { label: 'Alone', picker: { component } }, named: { label: 'Named', picker: { label: 'Which', choice: { tag: 'kind', options: { x: 'X', y: 'Y' } } } }, loose: { label: 'Loose' },
    },
    spreads: {
      everything: { label: 'Everything', parameters: { ...every, zoom: p.number({ label: 'Zoom', default: 1 }) }, controls, boxes, elements, render, anchors: () => [], credits: () => [] },
      page: { label: 'Page', span: 'page', render }, left: { label: 'Left', span: 'page', sides: ['left'], controls: [], render }, 12: { label: 'Twelve', span: 'page', sides: ['right', 'left'], render, credits: () => [] },
      grid2: variant('grid', { size: 2 }), grid3: variant('grid', { size: 3 }),
      // Not every combination exists, and `extra` is a tag no axis chooses by: it decides only where all tags count.
      ...Object.fromEntries([['small', 1, true, 'p'], ['small', 2, true, 'q'], ['large', 1, false, 'q'], ['large', 2, false, 'p'], ['large', 2, true, 'q'], ['small', 1, false, 'q']]
        .map(([size, columns, framed, extra], n) => ['tiles' + n, variant('tiles', { size, columns, framed, extra })])),
      drawnA: variant('drawn', { style: 'a' }), drawnB: variant('drawn', { style: 'b' }), alone1: { label: 'Alone 1', family: 'alone', render }, alone2: { label: 'Alone 2', family: 'alone', render },
      nameX: variant('named', { kind: 'x' }), nameY: variant('named', { kind: 'y' }), loose1: { label: 'Loose 1', family: 'loose', render }, loose2: { label: 'Loose 2', family: 'loose', render },
    },
    openingSpreads: [{ layout: 'everything', params: { count: 3 } }, { pages: { left: { layout: 'left', params: {} }, right: { params: {} } } }, { layout: 'everything', params: {} }],
  };
}

/** The declarations of a template made here, as JSON. */
export const declarationsOf = (template: Json): Json => {
  const { spreads, ...rest } = template, declared = templateSchema.parse({ ...rest, spreads });
  return JSON.parse(JSON.stringify(templateInfo(chooseFormat(declared))));
};

const pathsOf = (value: Json, path: Json[] = []): Json[][] => value && typeof value === 'object' ? [path, ...Object.entries(value).flatMap(([key, v]) => pathsOf(v, [...path, Array.isArray(value) ? Number(key) : key]))] : [path];

/** Single changes of the declarations: `{ path, value }`, or a removal without `value`, and what the service says of them. */
function checkCases(info: Json, count: number, random: Random, asked: Json[]): Json[] {
  const { next, pick, int } = random, all = pathsOf(info);
  const values: Json[] = [null, true, false, 0, 1, -1, 1.5, 4, 1e21, '', ' ', 'x', 'a b', 'constructor', 'é', 'left', 'photo', 'page', 'photoSet', 'dialog', 'pdf', 'pt', 'wrap', 'spreads', 'single-pages', '#12345g', '2026-02-30', '2026-01-01', '.GPX', 'https://a.b', 'x'.repeat(201), 'x'.repeat(1001),
    [], {}, [1], ['x'], ['flag', 'flag'], { a: 1 }, { value: 0, unit: 'mm' }, { value: 5000, unit: 'mm' }, { value: 3, unit: 'cm' }, { group: 'G', controls: ['flag'] }, { parameter: 'flag', when: { flag: [] } }, { type: 'boolean', label: 'B', default: false }, { type: 'boolean', label: 'B', default: 1 }, { kind: 'fixed', value: {} }];
  const keys = ['label', 'description', 'default', 'type', 'min', 'max', 'step', 'unit', 'options', 'labels', 'precision', 'accept', 'item', 'shows', 'markdown', 'controls', 'bar', 'editor', 'boxes', 'elements', 'parameters', 'family', 'variant', 'sides', 'span', 'picker', 'choice', 'choices', 'component',
    'flaps', 'foldAvoidance', 'resolution', 'left', 'outside', 'value', 'kind', 'delivery', 'facingPages', 'when', 'group', 'parameter', 'spread', 'future', '7', 'bad key', '__proto__', 'id', 'network', 'basedOn', 'printFormats', 'structures'];
  const cases: Json[] = [], seen = new Set<string>();
  while (cases.length < count + asked.length) {
    const wanted = asked[cases.length], path = pick(all), target = path.reduce((value, key) => value[key], info), kind = next();
    let change: Json;
    if (wanted) change = wanted;
    else if (kind < .45 && target && typeof target === 'object') change = { path: [...path, Array.isArray(target) ? int(target.length + 1) : pick(keys)], value: pick(values) };
    else if (!path.length) continue;
    else change = kind < .7 ? { path } : { path, value: pick(values) };
    const name = JSON.stringify(change);
    if (seen.has(name)) { if (wanted) throw new Error('Asked twice: ' + name); continue; }
    seen.add(name);
    const changed = clone(info), parent = change.path.slice(0, -1).reduce((value: Json, key: Json) => value[key], changed), key = change.path.at(-1);
    if ('value' in change) Object.defineProperty(parent, key, { value: change.value, enumerable: true, configurable: true, writable: true }); else if (Array.isArray(parent)) parent.splice(key, 1); else delete parent[key];
    try {
      readDeclarations(JSON.stringify({ info: changed, defaultFormatId: 'x' }));
      cases.push(change);
    } catch (error) { cases.push({ ...change, refused: (error as Error).message }); }
  }
  return cases;
}
/** What chance does not find, in `complete`. */
function askedChecks(info: Json): Json[] {
  const set = (path: Json[], ...values: Json[]) => values.map((value) => ({ path, value }));
  const parameter = (...values: Json[]) => set(['parameters', 'made'], ...values.map((value) => ({ label: 'M', ...value }))), list = { type: 'list', item: { a: { type: 'integer', label: 'A', default: 1 } }, default: [] };
  const square = ['format'], band = ['coverFormats', 'square', 'widths', 'bands', 0];
  return [
    ...set(['network'], ['http://a.b'], ['https://a'], ['https://a.b/'], ['https://a.b:'], ['https://a.b:123456'], ['https://a.b:12345'], ['https://*.a'], ['https://*.a.b'], ['https://a..b'], ['https://A.b'], ['https://a.b\n'], ['https://-.-'], ['https://a.b:1:2'], Array(20).fill('https://a.b'), Array(21).fill('https://a.b')),
    ...set(['parameters', 'flag', 'description'], '😀'.repeat(1000), '😀'.repeat(1001), ' ' + 'x'.repeat(1000) + ' ', '\u00a0'),
    ...set(['controls'], [], null, ['__x'], [{ parameter: 'flag', label: '😀'.repeat(200) }], [{ parameter: 'flag', label: 'x'.repeat(201) }], [{ parameter: 'flag', future: 1 }], [{ group: 'G', controls: [] }], [{ group: 'G', controls: [{ group: 'H', controls: ['flag'], when: { flag: [true, 'x', 1] } }] }], [{ parameter: 'flag', group: 'G', controls: ['flag'] }], [{ parameter: 'nowhere' }]),
    ...parameter({ type: 'integer', default: 1.5 }, { type: 'integer', default: 2 ** 53 }, { type: 'integer', default: 3, max: 2 }, { type: 'number', default: 1, step: 0 }, { type: 'string', default: 'abc', maxLength: 2 }, { type: 'string', default: '*ab*', maxLength: 2, markdown: 'inline' }, { type: 'string', default: '*ab*', maxLength: 2 },
      { type: 'enum', default: 'z', options: ['a'] }, { type: 'enum', default: 'a', options: [] }, { type: 'enum', default: 'a', options: ['a'], labels: { 'any key': 'x' } }, { type: 'enum', default: 'a', options: ['a'], labels: { a: 1 } }, { type: 'color', default: '#ABCDEF' }, { type: 'date', default: '2024-02-29' }, { type: 'date', default: '2025-02-29' }, { type: 'date', default: '2025-01-01', min: '2025-01-02' },
      { type: 'file', default: '', accept: ['.abcdefghij'] }, { type: 'file', default: '', accept: ['.abcdefghijk'] }, { type: 'file', default: '', accept: [] }, { type: 'file', default: 'x', accept: ['.a'] }, { type: 'future', default: 1 },
      list, { ...list, min: 1 }, { ...list, min: 3, max: 2 }, { ...list, max: 0 }, { ...list, item: {} }, { ...list, item: { id: list.item.a } }, { ...list, item: { b: list } }, { ...list, default: [{ id: 'x', a: 2 }] }, { ...list, default: [{ a: 2 }] }, { ...list, default: [{ id: 'x' }, { id: 'x' }] }, { ...list, default: [{ id: 'x', b: 2 }] }, { ...list, default: [{ id: 'x', a: null }] }),
    ...set([...square, 'bleed'], { ...info.format.bleed, left: mm(1) }, { ...info.format.bleed, binding: mm(400) }, mm(3)), ...set([...square, 'safe', 'outside'], mm(290)), ...set([...square, 'trim', 'width'], mm(0), mm(5), mm(1200)),
    ...set([...square, 'structure'], { ...info.format.structure, facingPages: false }, { ...info.format.structure, delivery: 'spreads' }, { ...info.format.structure, pageCount: { min: 4, max: 2, step: 2 } }, { ...info.format.structure, pageCount: { min: 4, max: 8, step: 1 } }, { facingPages: false, pageCount: { min: 4, max: 8, step: 1 } }, null),
    ...set(['printFormats', 'wall', 'structure', 'delivery'], 'pages'), ...set(['printFormats', 'wall', 'bleed', 'outside'], mm(1)), ...set(['printFormats', '2024', 'output', 'resolution'], { min: 3, target: 2, max: 4 }, { min: 1, target: 1, max: 1 }), ...set(['printFormats', '2024', 'output', 'future'], 1),
    ...set([...band, 'to'], 19, 20), ...set([...band, 'future'], 1), ...set([...band, 'value', 'flaps', 'back'], pt(0)), ...set(['coverFormats', 'square', 'output', 'future'], 1), ...set(['coverFormats', 'square', 'widths', 'kind'], 'fixed', 'other'), ...set(['coverFormats', 'square', 'widths', 'bands'], []),
    ...set(['spreads', 'everything', 'boxes', 'hero', 'flowOrder'], 1.5, '1'), ...set(['spreads', 'grid2', 'variant'], {}, { 'bad key': 1 }, { a: null }, { a: false }), ...set(['structures', 'square'], {}, null), ...set(['openingSpreads'], [], [1], [{}]),
    ...set(['layoutFamilies', 'grid', 'picker'], {}, { component: false }, { component: true }, { choices: [] }), ...set(['editors', 'other', 'presentation'], 'dialog', 'other'), ...set(['formats'], {}, { a: 1 }), ...set(['basedOn'], { id: 'x' }, { id: 'x', version: '', future: 1 }),
  ];
}

const formatsOf = (info: Json) => Object.entries<PrintFormat>(info.printFormats);
function sizeCases(info: Json): Json[] { return formatsOf(info).map(([format, declared]) => ({ format, label: declared.label, resolved: resolveFormat(declared) })); }
function coverCases(info: Json): Json[] {
  return formatsOf(info).flatMap(([format, interior]) => {
    const cover = info.coverFormats?.[format], { min, max, step } = interior.structure.pageCount, bands = cover?.widths.kind === 'page-bands' ? cover.widths.bands : [];
    const counts = new Set([0, 1, min - 1, min, min + 1, min + step, max - step, max, max + 1, ...bands.flatMap(({ from, to }: Json) => [from, to, to + 1])]);
    return [...counts].filter((pages) => pages >= 0).map((pages) => {
      const found = resolveCover({ interior, cover }, pages);
      return { format, pages, ...(found.status === 'unavailable' ? {} : { provisional: found.status === 'provisional', madeFor: found.status === 'provisional' ? found.previewPages : pages, geometry: { ...found.geometry, output: undefined } }) };
    });
  });
}
/** Which cover a book has that names a format, or none, and saved a cover, or none. */
function defaultCoverCases(info: Json): Json[] {
  const layouts = Object.keys(info.coverLayouts ?? {}), saved = [undefined, ...[...layouts, 'gone'].map((definition) => ({ params: { a: 1 }, definition, boxes: {}, elements: {}, future: 1 }))];
  return [undefined, ...Object.keys(info.printFormats), 'no_such_format'].flatMap((format) => saved.map((cover: Json) => {
    const template = inFormat(info, format) as TemplateInfo, project = { ...(format === undefined ? {} : { format }), ...(cover ? { cover } : {}) };
    return { format, cover, offered: Object.keys(coverLayoutsOffered(project, template)), result: withDefaultCover(project, template).cover };
  }));
}
/** Books as runs of alike layouts: `[span, sides, how many]`. */
function sequenceCases(info: Json, { int, pick }: Random): Json[] {
  type Run = [Span, ('left' | 'right')[] | null, number];
  const kinds: [Span, ('left' | 'right')[] | null][] = [['spread', null], ['spread', null], ['page', null], ['page', ['left']], ['page', ['right']], ['page', ['right', 'left']]];
  return formatsOf(info).flatMap(([format, declared]) => {
    const { min, max } = declared.structure.pageCount, books: Run[][] = [[], ...kinds.slice(1).map((kind): Run[] => [[...kind, 1]])];
    const inner = hasFacingPages(declared) ? 'spread' : 'page', per = inner === 'spread' ? 2 : 1;
    for (const pages of new Set([min - 2, min - 1, min, min + 1, min + 2, max, max + 1, max + 2])) if (pages > 2) books.push([['page', null, 1], [inner, null, Math.floor((pages - 2) / per)], ['page', null, 1]], [[inner, null, Math.ceil(pages / per)]]);
    for (let n = 0; n < 25; n++) books.push(Array.from({ length: 2 + int(5) }, (): Run => [...pick(kinds), 1]));
    return books.map((runs) => {
      const made = pageSequence(runs.flatMap(([span, sides, times]) => Array.from({ length: times }, () => ({ span, ...(sides ? { sides } : {}) }))), declared);
      return { format, runs, shown: made.spreads.map(({ span }) => hasFacingPages(declared) ? span : 'page').join(' '), pages: made.spreads.map(({ page }) => pageLabel(page)).join(' '), count: made.count, issues: made.issues, shortfall: made.shortfall };
    });
  });
}
function familyCases(info: Json): { families: Json[]; variants: Json[] } {
  const layouts = info.spreads, declared = info.layoutFamilies ?? {}, other = Object.keys(layouts).find((id) => !layouts[id].family);
  const families = Object.keys(declared).map((family) => ({ family, axes: pickerAxes(declared[family]), layouts: familyLayouts(layouts, family), picked: familyLayouts(layouts, family).filter((id) => pickerFamily(layouts, id, declared) === family) }));
  const variants = families.flatMap(({ family, axes, layouts: ids }) => axes.flatMap(({ tag, options }) => [...Object.keys(options), 'nope'].flatMap((value) => [undefined, other, 'gone', ...ids].map((current) =>
    ({ family, tag, value, current, any: resolveVariant(layouts, family, current, tag, value), axes: resolveVariant(layouts, family, current, tag, value, axes.map((axis) => axis.tag)) })))));
  return { families, variants };
}

type Scope = { path: string[]; parameters: Parameters };
function scopesOf(info: Json): Scope[] {
  return pathsOf(info).filter((path) => path.at(-1) === 'parameters' && !path.includes('editors') && !path.includes('editor')).map((path) => ({ path: path as string[], parameters: path.reduce((value, key) => value[key], info) }))
    .filter(({ parameters }) => !Array.isArray(parameters) && Object.keys(parameters).length);
}
/** Saved values, allowed ones and others, and those the layout is drawn with. */
function valueCases(info: Json, count: number, { next, pick, int }: Random): Json[] {
  const plain = [true, false, 0, 1, 3, 2.5, -4, 0.25, '', 'x', 'A longer text than allowed, or not', '**ab** *c*', '#00ff00', '2026-05-05', '2030-01-01', 'a b'];
  const value = (param: Parameter): Json => {
    if (param.type === 'enum' && next() < .6) return pick(param.options);
    if (param.type !== 'list' || next() < .1) return next() < .25 ? clone(param.default) : pick(plain);
    return Array.from({ length: int(5) }, (_, n) => ({ ...(next() < .9 ? { id: next() < .15 ? 'same' : next() < .1 ? 'bad id' : 'i' + n } : {}),
      ...Object.fromEntries(Object.entries(param.item).filter(() => next() < .7).map(([key, field]) => [key, value(field)])), ...(next() < .1 ? { undeclared: 1 } : {}) }));
  };
  const scopes = scopesOf(info);
  return scopes.length ? Array.from({ length: Math.max(count, scopes.length) }, (_, n) => {
    const { path, parameters } = scopes[n % scopes.length];
    const saved = { ...Object.fromEntries(Object.entries(parameters).filter(() => next() < .8).map(([key, param]) => [key, value(param)])), undeclared: 1 };
    return { path, saved, resolved: resolveParams(parameters, saved) };
  }) : [];
}
/** Each photo set's first item, as a box. */
const itemCases = (info: Json): Json[] => Object.entries<Json>(info.spreads).flatMap(([layout, declared]) => Object.keys(declared.boxes).filter((id) => declared.boxes[id].type === 'photoSet')
  .map((set) => ({ layout, set, box: boxDeclaration(declared, { sets: { [set]: ['item'] } }, 'item') })));

/** The templates of the repository, and one that declares everything. `root` is the repository. */
export async function templateFixtures(root: string): Promise<Fixture[]> {
  const folders: [string, string][] = [...['starter', 'calendar', 'typography'].flatMap((name): [string, string][] => [[name, 'sample/' + name], ['released-' + name, 'tests/compat/books/' + name]]),
    ['field-notes', 'tests/fixtures/field-notes'], ['spread-starter', 'tests/fixtures/spread-starter']];
  const templates: [string, Json][] = [['complete', declarationsOf(complete())]];
  for (const [name, folder] of folders) templates.push([name, await readTemplate(join(root, folder, 'template'), undefined)]);
  return templates.map(([name, info]) => {
    const isComplete = name === 'complete', random = new Random(seedOf('template ' + name));
    const cases: Record<string, Json[]> = { checks: checkCases(info, isComplete ? 900 : 60, random, isComplete ? askedChecks(info) : []), sizes: sizeCases(info), covers: coverCases(info), defaultCovers: defaultCoverCases(info),
      sequences: sequenceCases(info, random), ...familyCases(info), values: valueCases(info, isComplete ? 120 : 20, random), items: itemCases(info) };
    return { name, text: byLine({ info, editorOwned: editorOwnedDocument(info), ...cases }, Object.keys(cases)),
      report: { template: name, ...Object.fromEntries(Object.entries(cases).map(([kind, list]) => [kind, list.length])), refused: cases.checks.filter((item) => item.refused).length } };
  });
}

import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { closest, declarationWarnings as check, loadIssues, removedFeatures, renamedFields } from '../src/declaration-check';
import type { Schema } from '../src/declaration-check';
import { formatSchema, mm, printFormat, pt, resolveFormat } from '../src/format';
import { geometry } from '../src/geometry';
import { languageTag } from '../src/language';
import { p } from '../src/parameters';
import { projectSchema } from '../src/project';
import type { RenderProject } from '../src/project';
import { box, chooseFormat, defineTemplate, normalizeTemplate, runtime, spreadFor, SpreadView, templateInfo, templateSchema, unsupportedTemplate } from '../src/template';
import type { RenderContext } from '../src/template';

const templateInfoOf = (declared: Parameters<typeof chooseFormat>[0]) => templateInfo(chooseFormat(declared));
const declarationWarnings = (declared: unknown) => check(declared, templateSchema as unknown as Schema);

const format = printFormat({
  label: 'Square', trim: { width: mm(200), height: mm(200) }, bleed: { all: mm(3), binding: mm(0) }, safe: mm(12),
  pageCount: { min: 2, max: 20, step: 2 }, ends: 'inside-covers',
});

test('enum label maps normalize to the existing saved parameter shape', () => {
  const choices = { en: 'English', de: 'Deutsch' };
  const short = p.enum({ label: 'Language', options: choices, default: 'de' });
  assert.deepEqual(short, p.enum({ label: 'Language', options: ['en', 'de'], labels: choices, default: 'de' }));
  assert.equal(templateSchema.safeParse({ id: 'enum', version: '1', contract: 1, format, parameters: { language: short },
    spreads: { main: { label: 'Main', render: () => null } } }).success, true);
  choices.de = 'German';
  assert.equal(short.labels.de, 'Deutsch');
  const numeric = p.enum({ label: 'Year', options: { older: 'Older', 2024: 'This year', 10: 'Ten', 2: 'Two' }, default: '2024' });
  assert.deepEqual(numeric.options, ['2', '10', '2024', 'older']);
  assert.deepEqual(p.enum({ label: 'Year', options: ['older', '2024', '10', '2'], default: '2024' }).options, ['older', '2024', '10', '2']);
});

test('printFormat expands inset shorthands into an ordinary, complete PrintFormat', () => {
  assert.deepEqual(format, {
    label: 'Square', trim: { width: mm(200), height: mm(200) },
    bleed: { top: mm(3), bottom: mm(3), outside: mm(3), binding: mm(0) },
    safe: { top: mm(12), bottom: mm(12), outside: mm(12), binding: mm(12) },
    structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } },
    output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
  });
  const explicit = { top: mm(1), bottom: mm(2), outside: mm(3), binding: mm(4) };
  const custom = printFormat({ label: 'C', trim: { width: mm(100), height: mm(100) }, bleed: explicit, safe: explicit,
    pageCount: { min: 4, max: 40, step: 4 }, output: { transparency: 'forbid', minTextSize: pt(6) } });
  assert.deepEqual(custom.bleed, explicit);
  assert.deepEqual(custom.output, { container: 'pdf', colorSpace: 'sRGB', transparency: 'forbid', minTextSize: pt(6) });
  assert.equal(custom.structure.ends, 'single-pages');
});

test('output fields under their names from before 1.0.0 are named with their replacement', () => {
  const old = { ...format, output: { ...format.output, minimumTextSize: pt(6), maximumFileSize: { pages: 1 }, resolution: { minimum: 150, target: 300, maximum: 300 } } };
  assert.deepEqual(renamedFields({ format: old }), [
    { path: 'format.output.minimumTextSize', message: 'minimumTextSize was renamed minTextSize. Use format.output.minTextSize.' },
    { path: 'format.output.maximumFileSize', message: 'maximumFileSize was renamed maxFileSize. Use format.output.maxFileSize.' },
    { path: 'format.output.resolution.minimum', message: 'minimum was renamed min. Use format.output.resolution.min.' },
    { path: 'format.output.resolution.maximum', message: 'maximum was renamed max. Use format.output.resolution.max.' },
  ]);
  assert.deepEqual(renamedFields({ formats: { a4: { output: { minimumTextSize: pt(6) } } }, coverFormats: { a4: { output: { maximumFileSize: 1 } } } }).map(({ path }) => path),
    ['formats.a4.output.minimumTextSize', 'coverFormats.a4.output.maximumFileSize']);
  const current = { ...format, output: { ...format.output, minTextSize: pt(6), maxFileSize: 1, resolution: { min: 150, target: 300, max: 300 } } };
  assert.deepEqual(renamedFields({ format: current, formats: undefined, coverFormats: null }), []);
  assert.ok(formatSchema.safeParse(current).success);
  assert.deepEqual(renamedFields(null), []);
});

test('a renamed output field is reported once, not also as an unknown property', () => {
  const old = { ...format, output: { ...format.output, minimumTextSize: pt(6), resolution: { minimum: 150, target: 300, maximum: 300 } } };
  const declared = { id: 'renamed', version: '1', contract: 1, format: old, lable: 'Old', spreads: { main: { label: 'Main', render: () => null } } };
  const renamed = renamedFields(declared);
  const warnings = declarationWarnings(declared);
  const unknown = warnings.filter(({ code }) => code === 'declaration-unknown-property').map(({ path }) => path);
  for (const { path } of renamed) assert.ok(unknown.includes(path), path + ' is unknown to the schema');
  const issues = loadIssues(renamed, [{ path: 'format.output.resolution.min', message: 'Invalid input' }], warnings);
  assert.deepEqual(issues.map(({ path }) => path), ['format.output.minimumTextSize', 'format.output.resolution.minimum',
    'format.output.resolution.maximum', 'format.output.resolution.min', 'lable']);
  assert.match(issues[0].message, /renamed minTextSize/);
});

test('box.photos declares explicitly named photo boxes', () => {
  assert.deepEqual(box.photos(['one', 'two'], (id, i) => 'Photo ' + (i + 1) + ' ' + id), {
    one: { type: 'photo', label: 'Photo 1 one', parameters: {} }, two: { type: 'photo', label: 'Photo 2 two', parameters: {} },
  });
});

test('declarations removed before 1.0.0 stop the load and name what replaces them', () => {
  assert.ok(formatSchema.safeParse(format).success);
  const fonts = { ...format, output: { ...format.output, fonts: { allowType3: false, allowSystemFonts: false } } };
  const render = () => null;
  const declared = { id: 'removed', version: '1', contract: 1, format: fonts,
    spreads: { title: { label: 'Title', span: 'right', render }, main: { label: 'Main', render }, end: { label: 'End', span: 'left', render } } };
  const removed = removedFeatures(declared);
  assert.deepEqual(removed, [
    { path: 'format.output.fonts', message: 'output.fonts was removed. Print always rejects Type 3 fonts and fonts outside the template bundle. Remove format.output.fonts.' },
    { path: 'spreads.title.span', message: "span: 'right' was removed. Declare the layout with page() and sides: ['right'], and render <Page> in page-local coordinates." },
    { path: 'spreads.end.span', message: "span: 'left' was removed. Declare the layout with page() and sides: ['left'], and render <Page> in page-local coordinates." },
  ]);
  assert.deepEqual(removedFeatures({ formats: { a4: fonts }, coverFormats: { a4: { output: { fonts: {} } } } }).map(({ path }) => path),
    ['formats.a4.output.fonts', 'coverFormats.a4.output.fonts']);
  // The schema ignores output.fonts as an unknown property and rejects the spans; each is reported once, as removed.
  const parsed = templateSchema.safeParse(declared);
  assert.equal(parsed.success, false);
  const schemaIssues = parsed.error!.issues.map((issue) => ({ path: issue.path.join('.'), message: issue.message }));
  assert.deepEqual(schemaIssues.map(({ path }) => path).sort(), ['spreads.end.span', 'spreads.title.span']);
  const warnings = check(declared, templateSchema as unknown as Schema);
  assert.ok(warnings.some(({ code, path }) => code === 'declaration-unknown-property' && path === 'format.output.fonts'));
  assert.deepEqual(loadIssues(removed, schemaIssues, warnings), removed);
  // A strict object names its unknown keys at its own path: dropped when all are retired, kept when another is not.
  const cover = [{ path: 'coverFormats.a4.output.fonts', message: 'output.fonts was removed.' }];
  assert.deepEqual(loadIssues(cover, [{ path: 'coverFormats.a4.output', message: 'Unrecognized key: "fonts"' }], []), cover);
  const mixed = { path: 'coverFormats.a4.output', message: 'Unrecognized keys: "fonts", "colour"' };
  assert.deepEqual(loadIssues(cover, [mixed], []), [...cover, mixed]);
  // Current declarations report nothing, whatever shape the rest has.
  assert.deepEqual(removedFeatures({ format, spreads: { main: { label: 'Main', span: 'page', sides: ['left'], render } } }), []);
  assert.deepEqual(removedFeatures({ format: null, spreads: 'none' }), []);
  assert.deepEqual(removedFeatures(undefined), []);
  // A format's file-size limit is one number, as a cover format's always was.
  assert.deepEqual(removedFeatures({ format: { output: { maxFileSize: { pages: 500, cover: 2 } } }, formats: { a4: { output: { maxFileSize: { pages: 7 } } } },
    coverFormats: { wrap: { output: { maxFileSize: 2 } } } }), [
    { path: 'format.output.maxFileSize', message: 'maxFileSize is one number of bytes now, not { pages }. Use format.output.maxFileSize: 500. The cover\'s limit goes in its cover format, as its output.maxFileSize.' },
    { path: 'formats.a4.output.maxFileSize', message: 'maxFileSize is one number of bytes now, not { pages }. Use formats.a4.output.maxFileSize: 7.' },
  ]);
  assert.deepEqual(removedFeatures({ format: { output: { maxFileSize: 1 } } }), []);
});

test('a template for a later contract asks for a newer ImageFlow', () => {
  const declared = { id: 'later', version: '1', format, spreads: { main: { label: 'Main', render: () => null } } };
  const later = templateSchema.safeParse({ ...declared, contract: 2 });
  assert.equal(later.success, false);
  assert.match(later.error!.issues.find(({ path }) => path[0] === 'contract')!.message, /newer version of ImageFlow \(template contract 2;.*Update ImageFlow/);
  // Anything else that is not the contract keeps the schema's own message.
  const wrong = templateSchema.safeParse({ ...declared, contract: 'one' });
  assert.doesNotMatch(wrong.error!.issues.find(({ path }) => path[0] === 'contract')!.message, /Update ImageFlow/);
  assert.ok(templateSchema.safeParse({ ...declared, contract: 1 }).success);
});

test('a template for a later ImageFlow is known before its declaration is checked', () => {
  // What a later contract may look like: fields contract 1 rejects, names it retired, properties it does not know.
  const later = { id: { name: 'later' }, version: 2, contract: 2, layouts: {}, format: { ...format, output: { ...format.output, maximumFileSize: 1 } } };
  assert.deepEqual(unsupportedTemplate(later), { path: 'contract',
    message: 'This template was made for a newer version of ImageFlow (template contract 2; this version runs contract 1). Update ImageFlow to use it.' });
  const capable = unsupportedTemplate({ id: 'x', version: '1', contract: 1, requires: ['physical-covers', 'holograms', 7], holograms: {} });
  assert.equal(capable?.path, 'requires');
  assert.match(capable!.message, /does not provide: holograms\. Update ImageFlow\./);
  for (const fine of [{ contract: 1 }, { contract: 1, requires: ['physical-covers'] }, { contract: '2' }, { contract: 0 }, { contract: 1.5 }, { requires: 'all' }, null, 'template']) {
    assert.equal(unsupportedTemplate(fine), undefined, JSON.stringify(fine));
  }
});

test('contract 1 accepts calendar and map declarations without feature opt-ins', () => {
  const declared = defineTemplate({
    id: 'baseline', version: '1', contract: 1,
    format: printFormat({ label: 'Calendar', facingPages: false, trim: { width: mm(210), height: mm(297) },
      bleed: mm(3), safe: mm(10), pageCount: { min: 1, max: 12, step: 1 } }),
    parameters: { markedDates: p.string({ label: 'Marked dates', default: '' }) },
    editors: { dates: { parameters: ['markedDates'], component: () => null } },
    network: ['https://tiles.example.com'],
    openingSpreads: [{ layout: 'month' }],
    spreads: ({ spread }) => ({ month: spread({
      label: 'Month', boxes: { hero: box.photo('Photo') }, elements: { map: { label: 'Map' } },
      render: (ctx) => createElement(runtime.Spread, {}, createElement(ctx.Element, { id: 'map' },
        createElement(runtime.RenderedImage, { draw: async () => new Blob(), inputs: {} }))),
    }) }),
  });
  const parsed = templateSchema.parse(declared);
  assert.equal(parsed.requires, undefined);
  assert.equal(parsed.spreads.month.span, 'page');
  assert.ok(parsed.editors?.dates);
  assert.deepEqual(parsed.network, ['https://tiles.example.com']);
  assert.deepEqual(declarationWarnings(declared), []);
  assert.equal(templateSchema.safeParse({ ...parsed, contract: 2 }).success, false);
});

test('spreads declared as a builder function normalize to the record ImageFlow validates', () => {
  const render = () => null;
  const declared = defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({ main: spread({ label: 'Main', render }) }) });
  assert.deepEqual(declared, { id: 't', version: '1', contract: 1, format, spreads: { main: { label: 'Main', render } } });
  // A template exported without defineTemplate is normalized when it loads.
  const raw = { id: 't', version: '1', contract: 1, format, spreads: ({ spread }: { spread: <T>(value: T) => T }) => ({ main: spread({ label: 'Main', render }) }) };
  assert.ok(templateSchema.safeParse(normalizeTemplate(raw)).success);
  assert.equal(normalizeTemplate(declared), declared);
});

test('unknown declaration properties are reported with the property they probably meant', () => {
  assert.equal(closest('paramters', ['parameters', 'spreads']), 'parameters');
  assert.equal(closest('Label', ['label']), 'label');
  assert.equal(closest('colour', ['label', 'default']), undefined);
  const warnings = declarationWarnings({
    id: 't', version: '1', contract: 1, paramters: {}, format: { ...format, trim: { ...format.trim, widht: mm(1) } },
    spreads: {
      main: {
        label: 'Main', render: () => null, boxs: {},
        parameters: { heading: { type: 'string', label: 'H', default: '', mutliline: true, maxLength: 9 }, size: { type: 'number', label: 'S', default: 1, maxLength: 3 } },
        elements: { map: { label: 'Map', editor: { parameters: [], component: () => null, presentaton: 'dialog' } } },
      },
    },
  });
  assert.deepEqual(warnings.map(({ path, details }) => [path, details.didYouMean]), [
    ['paramters', 'parameters'], ['format.trim.widht', 'width'],
    ['spreads.main.boxs', 'boxes'], ['spreads.main.parameters.heading.mutliline', 'multiline'], ['spreads.main.parameters.size.maxLength', undefined],
    ['spreads.main.elements.map.editor.presentaton', 'presentation'],
  ]);
  assert.ok(warnings.every(({ code }) => code === 'declaration-unknown-property'));
  assert.match(warnings[0].message, /^Template: ImageFlow does not know property paramters and ignores it\.$/);
  assert.equal(warnings[0].suggestion, 'Rename paramters to parameters.');
  // Known keys come from the schema, per parameter type.
  assert.match(warnings[4].suggestion, /Known here: label, description, min, max, step, unit, type, default\./);
  // A valid declaration has no findings, whatever extra data render functions close over.
  assert.deepEqual(declarationWarnings(defineTemplate({ id: 't', version: '1', contract: 1, formats: { a: format }, defaultFormat: 'a',
    parameters: { accent: p.color({ label: 'A', default: '#000000' }) }, spreads: { main: { label: 'Main', render: () => null } } })), []);
});

test('spreads typed with spreadFor() must match the template\'s document parameters', () => {
  const accent = p.color({ label: 'Accent', default: '#000000' });
  const typed = spreadFor({ accent, paper: p.enum({ label: 'Paper', default: 'warm', options: ['warm', 'white'] }) });
  const warnings = declarationWarnings({
    id: 't', version: '1', contract: 1, format,
    parameters: { accent, paper: p.enum({ label: 'Paper', default: 'white', options: ['warm', 'white'] }) },
    spreads: { main: typed({ label: 'Main', render: () => null }) },
  });
  assert.deepEqual(warnings.map(({ code, details }) => [code, details.parameter]), [['declaration-document-mismatch', 'paper']]);
  const missing = declarationWarnings({ id: 't', version: '1', contract: 1, format, spreads: { main: typed({ label: 'Main', render: () => null }) } });
  assert.deepEqual(missing.map(({ details }) => details.parameter), ['accent', 'paper']);
  assert.match(missing[0].message, /ctx\.document\.accent is undefined/);
  // The same object passed to both is never reported.
  const document = { accent };
  assert.deepEqual(declarationWarnings({ id: 't', version: '1', contract: 1, format, parameters: document,
    spreads: { main: spreadFor(document)({ label: 'Main', render: () => null }) } }), []);
});

function renderSpread(render: (ctx: RenderContext) => unknown, mode: 'edit' | 'export', params: Record<string, string> = {}) {
  const template = chooseFormat(templateSchema.parse(defineTemplate({
    id: 'text', version: '1', contract: 1, format,
    parameters: { title: p.string({ label: 'Book title', default: 'Atlas' }) },
    spreads: ({ spread }) => ({ main: spread({
      label: 'Main', parameters: { heading: p.string({ label: 'Heading', default: '', placeholder: 'Add a heading' }), note: p.string({ label: 'Note', default: '' }) },
      boxes: { hero: box.photo('Hero', { credit: p.string({ label: 'Credit', default: 'Me' }) }), story: box.markdown('Story') },
      elements: { note: { label: 'Note' } },
      render: render as never,
    }) }),
  })));
  const project = projectSchema.parse({ schemaVersion: 1, title: 'Text', template: { id: 'text', version: '1' }, spreads: [{ id: 'one', definition: 'main', params }] });
  const book = { project, photos: {}, texts: {}, files: {}, mode, template: { script: '', assets: {} } } as RenderProject;
  const resolved = resolveFormat(template.format);
  return renderToStaticMarkup(createElement(SpreadView, { book, template, format: resolved, spread: project.spreads[0],
    page: { left: 1, right: 2 }, index: { pages: 2, anchors: [] }, positions: {}, renderPhotos: false }));
}

test('rect places platform components; style wins over it', () => {
  const html = renderSpread((ctx) => createElement(runtime.Spread, null,
    createElement(ctx.PhotoBox, { id: 'hero', rect: ctx.geometry.page('left', 'bleed') }),
    createElement(ctx.MarkdownBox, { id: 'story', rect: { x: 10, y: 20, width: 30, height: 40 }, style: { height: 'auto', fontSize: '9pt' } }),
    createElement(ctx.Element, { id: 'note', rect: ctx.geometry.inset(ctx.geometry.page('right', 'safe'), 5) })), 'export');
  assert.match(html, /data-box="hero"[^>]*style="position:absolute;left:-3mm;top:-3mm;width:203mm;height:206mm"/);
  assert.match(html, /data-box="story"[^>]*style="position:absolute;left:10mm;top:20mm;width:30mm;height:auto;font-size:9pt"/);
  assert.match(html, /data-element="note"[^>]*style="position:absolute;left:217mm;top:17mm;width:166mm;height:166mm"/);
});

test('ctx.geometry applies the spread format to the geometry helpers', () => {
  let bound: RenderContext['geometry'] | undefined;
  renderSpread((ctx) => { bound = ctx.geometry; return null; }, 'export');
  const resolved = resolveFormat(format);
  assert.deepEqual(bound!.page('right', 'safe'), geometry.page(resolved, 'right', 'safe'));
  assert.deepEqual(bound!.spread('bleed'), geometry.spread(resolved, 'bleed'));
  assert.deepEqual(bound!.design({ width: 100, height: 100 }).left(10, 10, 50, 50), geometry.design(resolved, { width: 100, height: 100 }).left(10, 10, 50, 50));
});

test('ctx.Text shows a string parameter, marks it for editing and shows a placeholder only in the editor', () => {
  const layout = (ctx: RenderContext) => createElement(runtime.Spread, null,
    createElement(ctx.Text, { parameter: 'heading', as: 'h1', rect: { x: 0, y: 0, width: 10, height: 10 }, className: 'title' }),
    createElement(ctx.Text, { parameter: 'note', placeholder: 'Write a note' }),
    createElement(ctx.Text, { parameter: 'document.title', as: 'span' }),
    createElement(ctx.Text, { parameter: 'boxes.hero.credit', as: 'figcaption' }));
  const edit = renderSpread(layout, 'edit');
  assert.match(edit, /<h1 data-edit="heading" data-empty="" class="title" style="position:absolute;left:0mm;top:0mm;width:10mm;height:10mm"><span class="if-text-placeholder">Add a heading<\/span><\/h1>/);
  assert.match(edit, /<p data-edit="note" data-empty=""><span class="if-text-placeholder">Write a note<\/span><\/p>/);
  assert.match(edit, /<span data-edit="document.title">Atlas<\/span>/);
  assert.match(edit, /<figcaption data-edit="boxes.hero.credit">Me<\/figcaption>/);
  const exported = renderSpread(layout, 'export', { heading: 'North <cape>' });
  assert.match(exported, /<h1 data-edit="heading" class="title" style="[^"]*">North &lt;cape&gt;<\/h1>/);
  assert.match(exported, /<p data-edit="note"><\/p>/);
  assert.throws(() => renderSpread((ctx) => createElement(ctx.Text, { parameter: 'missing' }), 'export'), /does not declare/);
});

test('layout families: declared variants load, and every family rule is checked when the template loads', () => {
  const render = () => null;
  const picker = { label: 'Grid size', component: () => null };
  const grid = (variant?: Record<string, string | number | boolean>, extra: Record<string, unknown> = {}) =>
    ({ label: 'Grid', family: 'grid', render, ...(variant ? { variant } : {}), ...extra });
  const parse = (spreads: Record<string, unknown>, layoutFamilies: Record<string, unknown> = { grid: { label: 'Photo grid', picker } }) =>
    templateSchema.safeParse({ id: 't', version: '1', contract: 1, format, layoutFamilies, spreads });
  const problems = (result: ReturnType<typeof parse>) => result.success ? [] : result.error.issues.map(({ path, message }) => path.join('.') + ': ' + message);

  const valid = parse({ four: grid({ size: '2x2' }), nine: grid({ size: '3x3' }), text: { label: 'Text', render } });
  assert.ok(valid.success, problems(valid).join('\n'));
  assert.deepEqual(valid.data.spreads.nine.variant, { size: '3x3' });
  // Without a picker and without tags, a family only groups its layouts.
  assert.ok(parse({ four: grid(), nine: grid() }, { grid: { label: 'Photo grid' } }).success);

  assert.match(problems(parse({ four: grid(), nine: { ...grid(), family: 'grids' } })).join('\n'),
    /^spreads\.nine\.family: Layout nine is in family grids, which layoutFamilies does not declare\. Declared families: grid\./m);
  assert.match(problems(parse({ four: grid(), nine: grid(), text: { label: 'Text', render, variant: { size: 'a' } } })).join('\n'),
    /^spreads\.text\.variant: Layout text has variant tags but no family/m);
  assert.match(problems(parse({ four: grid(), text: { label: 'Text', render } })).join('\n'),
    /^layoutFamilies\.grid: Family grid \(Photo grid\) has only layout four\. A family groups at least two layouts/m);
  assert.match(problems(parse({ four: grid(), nine: grid(undefined, { span: 'page' }) })).join('\n'),
    /^layoutFamilies\.grid: The layouts of family grid have different page footprints \(four: spread, nine: page\)/m);
  assert.match(problems(parse({ four: grid({ size: '2x2' }), nine: grid() })).join('\n'),
    /^layoutFamilies\.grid: In family grid, four declare variant tags but nine do not\. Tag every variant, or none\./m);
  assert.match(problems(parse({ four: grid({ size: '2x2', text: false }), nine: grid({ text: false, size: '2x2' }) })).join('\n'),
    /^spreads\.nine\.variant: Layouts four and nine of family grid have the same variant tags/m);
  assert.ok(!parse({ four: grid(), nine: grid() }, { grid: { label: 'Photo grid', picker: { component: 'Picker' } } }).success);
});

test('layout families: a built-in choice picker names one option per variant by one tag', () => {
  const render = () => null;
  const grid = (size?: string) => ({ label: 'Grid', family: 'grid', render, ...(size ? { variant: { size } } : {}) });
  const choice = (options: Record<string, string>, tag = 'size') => ({ grid: { label: 'Photo grid', picker: { label: 'Grid size', choice: { tag, options } } } });
  const parse = (spreads: Record<string, unknown>, layoutFamilies: Record<string, unknown>) =>
    templateSchema.safeParse({ id: 't', version: '1', contract: 1, format, layoutFamilies, spreads });
  const problems = (result: ReturnType<typeof parse>) => result.success ? [] : result.error.issues.map(({ path, message }) => path.join('.') + ': ' + message);
  const options = { '2x2': '2 × 2', '3x3': '3 × 3' };

  const valid = parse({ four: grid('2x2'), nine: grid('3x3') }, choice(options));
  assert.ok(valid.success, problems(valid).join('\n'));
  assert.match(problems(parse({ four: grid('2x2'), nine: grid('4x4') }, choice(options))).join('\n'),
    /^layoutFamilies\.grid\.picker\.choice\.options: Family grid's choice names no option for size: "4x4" \(layout nine\)/m);
  assert.match(problems(parse({ four: grid('2x2'), nine: grid('4x4') }, choice(options))).join('\n'),
    /^layoutFamilies\.grid\.picker\.choice\.options\.3x3: Family grid's choice offers "3x3", but no layout of the family has size: "3x3"/m);
  assert.match(problems(parse({ four: grid('2x2'), nine: grid('3x3') }, choice(options, 'rows'))).join('\n'),
    /^spreads\.four\.variant: Layout four of family grid has no tag rows, which the family's picker chooses by/m);
  assert.match(problems(parse({ four: { ...grid(), variant: { size: '2x2', text: true } }, nine: { ...grid(), variant: { size: '2x2', text: false } } },
    choice({ '2x2': '2 × 2', '3x3': '3 × 3' }))).join('\n'), /^spreads\.nine\.variant: Layouts four and nine of family grid have the same size \("2x2"\)/m);
  assert.match(problems(parse({ four: grid('2x2'), nine: grid('3x3') }, choice({ '2x2': '2 × 2' }))).join('\n'), /A choice offers at least two options/);
  // A component stands beside `choices`, never beside `choice`: ImageFlow 1.0 requires exactly one of `choice` and `component`, so a
  // 1.0 build would refuse that pair. One axis in `choices` declares a single tag; its axes are checked all the same.
  const component = () => null;
  const withComponent = (spreads: Record<string, unknown>) => parse(spreads, { grid: { label: 'Photo grid',
    picker: { component, choices: [{ tag: 'size', label: 'Grid size', options }] } } });
  const both = withComponent({ four: grid('2x2'), nine: grid('3x3') });
  assert.ok(both.success, problems(both).join('\n'));
  assert.match(problems(withComponent({ four: grid('2x2'), nine: grid('4x4') })).join('\n'),
    /^layoutFamilies\.grid\.picker\.choices\.0\.options: Family grid's Grid size choice names no option for size: "4x4" \(layout nine\)/m);
  const rejected = parse({ four: grid('2x2'), nine: grid('3x3') }, { grid: { label: 'Photo grid', picker: { choice: { tag: 'size', options }, component } } });
  assert.deepEqual(problems(rejected), ['layoutFamilies.grid.picker: A picker cannot have a component beside a choice. Declare the axis as picker.choices with one axis beside the component, because ImageFlow 1.0 rejects a component beside a choice.']);
  assert.match(problems(parse({ four: grid('2x2'), nine: grid('3x3') }, { grid: { label: 'Photo grid', picker: { label: 'Grid size' } } })).join('\n'),
    /A picker has a choice, choices or a component/);
});

test('layout families: multi-axis choices pick the variant by every axis tag', async () => {
  const { pickerAxes, resolveVariant } = await import('../src/layouts');
  const render = () => null;
  const photo = (size: string, style: string) => ({ label: 'Photo', family: 'photo', render, variant: { size, style } });
  const axes: { tag: string; label: string; options: Record<string, string> }[] = [
    { tag: 'size', label: 'Size', options: { s: 'Small', l: 'Large' } },
    { tag: 'style', label: 'Style', options: { plain: 'Plain', framed: 'Framed' } },
  ];
  const parse = (spreads: Record<string, unknown>, choices: unknown = axes) => templateSchema.safeParse({ id: 't', version: '1', contract: 1, format,
    requires: ['layout-family-choices'], layoutFamilies: { photo: { label: 'Photo', picker: { choices } } }, spreads });
  const problems = (result: ReturnType<typeof parse>) => result.success ? [] : result.error.issues.map(({ path, message }) => path.join('.') + ': ' + message);
  const all = { sp: photo('s', 'plain'), sf: photo('s', 'framed'), lp: photo('l', 'plain'), lf: photo('l', 'framed') };

  const valid = parse(all);
  assert.ok(valid.success, problems(valid).join('\n'));
  // The declaration (which carries no component) reaches the editor as plain data.
  assert.deepEqual(valid.success && templateInfo(valid.data as never).layoutFamilies?.photo.picker, { choices: axes });
  // An axis tag every variant has, naming every value, and no two variants with the same combination.
  assert.match(problems(parse({ ...all, lf: photo('l', 'rounded') })).join('\n'), /choices\.1\.options: Family photo's Style choice names no option for style: "rounded" \(layout lf\)/);
  assert.match(problems(parse({ ...all, lf: photo('l', 'plain') })).join('\n'), /Layouts lp and lf of family photo have the same size and style/);
  // A missing combination is fine (the closest variant is chosen); a value no variant has is not.
  assert.ok(parse({ sp: photo('s', 'plain'), sf: photo('s', 'framed'), lp: photo('l', 'plain') }).success);
  assert.match(problems(parse({ sp: photo('s', 'plain'), sf: photo('s', 'framed') })).join('\n'),
    /choices\.0\.options\.l: Family photo's Size choice offers "l", but no layout of the family has size: "l"/);
  assert.match(problems(parse(all, [axes[0], axes[0]])).join('\n'), /name the tag size twice/);
  assert.match(problems(parse(all, [])).join('\n'), /Choices name at least one axis/);
  assert.match(problems(templateSchema.safeParse({ id: 't', version: '1', contract: 1, format, spreads: all, requires: ['layout-family-choices'],
    layoutFamilies: { photo: { label: 'Photo', picker: { choice: { tag: 'size', options: axes[0].options }, choices: axes } } } })).join('\n'),
    /A picker has either a choice \(one tag\) or choices \(several tags\), not both/);
  // A template whose picker is `choices` alone lists the capability: a 1.0 build ignores `choices` and would only say that a
  // picker needs a choice or a component. The message names the fix; with it listed, a build without the capability asks for an update.
  const unrequired = templateSchema.safeParse({ id: 't', version: '1', contract: 1, format, layoutFamilies: { photo: { label: 'Photo', picker: { choices: axes } } }, spreads: all });
  assert.match(problems(unrequired).join('\n'), /layoutFamilies\.photo\.picker\.choices: Family photo's picker uses choices.*Add 'layout-family-choices' to the template's requires/);
  assert.ok(parse(all).success);
  // With a component beside them the axes are its fallback, and a 1.0 build draws the component: no `requires` entry. The
  // axes are checked as without a component.
  const component = () => null;
  const enhanced = (choices: unknown, spreads: Record<string, unknown> = all) => templateSchema.safeParse({ id: 't', version: '1', contract: 1, format,
    layoutFamilies: { photo: { label: 'Photo', picker: { component, choices } } }, spreads });
  assert.ok(enhanced(axes).success, problems(enhanced(axes) as never).join('\n'));
  assert.match(problems(enhanced(axes, { ...all, lf: photo('l', 'rounded') }) as never).join('\n'), /choices\.1\.options: Family photo's Style choice names no option for style: "rounded" \(layout lf\)/);
  assert.match(problems(enhanced(axes, { ...all, lf: photo('l', 'plain') }) as never).join('\n'), /Layouts lp and lf of family photo have the same size and style/);
  assert.match(problems(enhanced([]) as never).join('\n'), /Choices name at least one axis/);
  const { unsupportedTemplate } = await import('../src/template');
  const { capabilities } = await import('../src/runtime-exports');
  assert.ok((capabilities as readonly string[]).includes('layout-family-choices'));
  assert.equal(unsupportedTemplate({ contract: 1, requires: ['layout-family-choices'] }), undefined);
  assert.equal(unsupportedTemplate({ contract: 1, requires: ['layout-family-choices-next'] })?.message.startsWith(
    'This template requires ImageFlow features this app does not provide: layout-family-choices-next. Update ImageFlow.'), true);
  // `choices` is a known property: no unknown-property finding for it.
  const declared = { id: 't', version: '1', contract: 1, layoutFamilies: { photo: { label: 'Photo', picker: { choices: axes } } }, spreads: all };
  assert.deepEqual(check(declared, templateSchema as unknown as Schema).filter(({ path }) => path.includes('picker')), []);

  // One control per axis; the single choice stays one axis, labelled as its picker.
  assert.deepEqual(pickerAxes({ label: 'Photo', picker: { choices: axes } }).map(({ tag }) => tag), ['size', 'style']);
  assert.deepEqual(pickerAxes({ label: 'Photo', picker: { label: 'Grid size', choice: axes[0] } }).map(({ label, tag }) => [label, tag]), [['Grid size', 'size']]);
  assert.deepEqual(pickerAxes({ label: 'Photo', picker: {} }), []);
  // A component beside the axes: the axes stay (they are the fallback), but the desktop app draws the component.
  const { drawsAxes } = await import('../src/layouts');
  assert.deepEqual(pickerAxes({ label: 'Photo', picker: { component: true, choices: axes } }).map(({ tag }) => tag), ['size', 'style']);
  assert.deepEqual([{ choices: axes }, { choice: axes[0] }, { component: true, choices: axes }, { component: true }, {}].map((picker) => drawsAxes({ label: 'Photo', picker })),
    [true, true, false, false, false]);
  assert.equal(drawsAxes(undefined), false);
  // Choosing a value of one axis keeps the other's current value; without such a variant, the closest.
  const layouts = Object.fromEntries(Object.entries(all).map(([id, layout]) => [id, { ...layout, span: 'spread' as const, boxes: {}, elements: {}, parameters: {} }]));
  assert.equal(resolveVariant(layouts as never, 'photo', 'sp', 'size', 'l'), 'lp');
  assert.equal(resolveVariant(layouts as never, 'photo', 'sp', 'style', 'framed'), 'sf');
  assert.equal(resolveVariant(layouts as never, 'photo', 'lf', 'size', 's'), 'sf');
  const { lf: _lf, ...partial } = layouts;
  assert.equal(resolveVariant(partial as never, 'photo', 'sf', 'size', 'l'), 'lp');
  assert.equal(resolveVariant(partial as never, 'photo', 'sp', 'size', 'xl'), undefined);

  // What a control shows: an option per value, each the variant it leads to, and the current variant's own value.
  const { axisOptions } = await import('../src/layouts');
  assert.deepEqual(axisOptions(layouts as never, 'photo', 'sp', axes[0], axes), { options: [{ value: 'sp', label: 'Small' }, { value: 'lp', label: 'Large' }], shown: 'sp' });
  // A missing combination keeps an option per value and shows the current variant's.
  assert.deepEqual(axisOptions(partial as never, 'photo', 'sf', axes[0], axes), { options: [{ value: 'sf', label: 'Small' }, { value: 'lp', label: 'Large' }], shown: 'sf' });
  // No current layout, or one outside the family: every option is offered and none is shown as chosen.
  assert.equal(axisOptions(layouts as never, 'photo', '', axes[0], axes).shown, undefined);
  assert.equal(axisOptions(layouts as never, 'photo', 'elsewhere', axes[1], axes).shown, undefined);
  assert.equal(axisOptions(layouts as never, 'photo', '', axes[0], axes).options.length, 2);
  // A single choice is one axis: its options are the variants themselves, in the order named, as before choices existed.
  const sizes = { s: { ...layouts.sp, variant: { size: 's' } }, l: { ...layouts.lp, variant: { size: 'l' } } };
  assert.deepEqual(axisOptions(sizes as never, 'photo', 'l', axes[0]), { options: [{ value: 's', label: 'Small' }, { value: 'l', label: 'Large' }], shown: 'l' });
  // Number tags match their option keys.
  const columns = { two: { ...layouts.sp, variant: { columns: 2 } }, three: { ...layouts.sp, variant: { columns: 3 } } };
  assert.deepEqual(axisOptions(columns as never, 'photo', 'three', { tag: 'columns', label: 'Columns', options: { 2: 'Two', 3: 'Three' } }),
    { options: [{ value: 'two', label: 'Two' }, { value: 'three', label: 'Three' }], shown: 'three' });
  // Only the picker's axes decide the closest variant: a tag no control chooses by does not.
  const tagged = { sp: { ...layouts.sp, variant: { size: 's', style: 'plain', tone: 'dark' } }, sf: { ...layouts.sf, variant: { size: 's', style: 'framed', tone: 'dark' } },
    lf: { ...layouts.lf, variant: { size: 'l', style: 'framed', tone: 'light' } }, lp: { ...layouts.lp, variant: { size: 'l', style: 'plain', tone: 'light' } } };
  const { lp: _lp, ...gap } = tagged;
  assert.equal(resolveVariant(gap as never, 'photo', 'sp', 'size', 'l', ['size', 'style']), 'lf');
  assert.equal(resolveVariant(tagged as never, 'photo', 'sp', 'style', 'framed', ['size', 'style']), 'sf');
});

test('templateInfo reports families and each layout\'s family and tags, without the picker component', async () => {
  const { templateInfo } = await import('../src/template');
  const render = () => null;
  const parsed = templateSchema.parse({ id: 't', version: '1', contract: 1, format,
    layoutFamilies: { grid: { label: 'Photo grid', picker: { label: 'Grid size', component: () => null } }, pairs: { label: 'Pairs' } },
    spreads: {
      four: { label: '2×2', family: 'grid', variant: { size: 2 }, render }, nine: { label: '3×3', family: 'grid', variant: { size: 3 }, render },
      a: { label: 'A', family: 'pairs', render }, b: { label: 'B', family: 'pairs', render },
    } });
  const info = templateInfo(chooseFormat(parsed));
  // The component itself stays in the render frame; the editor learns only that one exists.
  assert.deepEqual(info.layoutFamilies, { grid: { label: 'Photo grid', picker: { label: 'Grid size', component: true } }, pairs: { label: 'Pairs' } });
  assert.equal(info.spreads.nine.family, 'grid');
  assert.deepEqual(info.spreads.nine.variant, { size: 3 });
  // Plain data: it survives structured cloning, which refuses a function.
  assert.doesNotThrow(() => structuredClone(info));
  // A built-in choice is plain data, so the editor draws it itself.
  const chosen = templateInfo(chooseFormat(templateSchema.parse({ id: 't', version: '1', contract: 1, format,
    layoutFamilies: { grid: { label: 'Photo grid', picker: { label: 'Grid size', choice: { tag: 'size', options: { 2: '2 × 2', 3: '3 × 3' } } } } },
    spreads: { four: { label: '2×2', family: 'grid', variant: { size: 2 }, render }, nine: { label: '3×3', family: 'grid', variant: { size: 3 }, render } } })));
  assert.deepEqual(chosen.layoutFamilies, { grid: { label: 'Photo grid', picker: { label: 'Grid size', choice: { tag: 'size', options: { 2: '2 × 2', 3: '3 × 3' } } } } });
});

test('an element editor may edit declared layout parameters, each by one editor, without a generated control', () => {
  const caption = p.string({ label: 'Caption', default: '' });
  const show = p.boolean({ label: 'Show', default: true });
  const component = () => null;
  const declare = (spread: Record<string, unknown>) => templateSchema.safeParse({
    id: 't', version: '1', contract: 1, format, spreads: { main: { label: 'Main', render: () => null, ...spread } },
  });
  const messages = (result: ReturnType<typeof declare>) => result.success ? [] : result.error.issues.map(({ message }) => message);
  const ok = declare({ parameters: { caption, title: caption }, controls: ['title'],
    elements: { stamp: { label: 'Stamp', parameters: { show }, editor: { parameters: ['show'], spread: ['caption'], component } } } });
  assert.ok(ok.success, JSON.stringify(messages(ok)));
  assert.deepEqual(templateInfoOf(ok.data!).spreads.main.elements.stamp.editor,
    { label: undefined, parameters: ['show'], spread: ['caption'], presentation: 'dialog' });
  // An editor that only edits layout parameters is fine; one that edits nothing is not.
  assert.ok(declare({ parameters: { caption }, elements: { stamp: { label: 'Stamp', editor: { parameters: [], spread: ['caption'], component } } } }).success);
  assert.deepEqual(messages(declare({ elements: { stamp: { label: 'Stamp', editor: { parameters: [], component } } } })),
    ['An element editor needs at least one parameter to edit, of the element or of the layout (spread).']);
  assert.deepEqual(messages(declare({ parameters: { caption },
    elements: { stamp: { label: 'Stamp', editor: { parameters: [], spread: ['captoin'], component } } } })),
  ["Element stamp's editor edits layout parameter captoin, which this layout does not declare."]);
  assert.deepEqual(messages(declare({ parameters: { caption }, elements: {
    a: { label: 'A', editor: { parameters: [], spread: ['caption'], component } },
    b: { label: 'B', editor: { parameters: [], spread: ['caption'], component } },
  } })), ['Layout parameter caption is edited by the editors of both a and b. Give it to one editor.']);
  assert.deepEqual(messages(declare({ parameters: { caption }, controls: ['caption'],
    elements: { stamp: { label: 'Stamp', editor: { parameters: [], spread: ['caption'], component } } } })),
  ['Control caption is edited by the custom editor, so it has no generated control.']);
});

test('parameter descriptions survive normalization at every scope and change nothing else', () => {
  const zoom = 'Higher values zoom in; 1 shows the whole route.';
  const declared = (description?: string) => ({ id: 't', version: '1', contract: 1, format,
    parameters: { language: p.enum({ label: 'Language', options: { en: 'English', de: 'Deutsch' }, default: 'en', description: 'Language of month names.' }) },
    spreads: { main: { label: 'Main', render: () => null,
      parameters: { gap: p.integer({ label: 'Gap', default: 6, min: 2, max: 20, unit: 'mm', description: '  Space between photos.  ' }) },
      boxes: { hero: box.photo('Hero', { tilt: p.number({ label: 'Tilt', default: 0, min: -10, max: 10, unit: '°', description: 'Positive turns clockwise.' }) }) },
      elements: { map: { label: 'Map', parameters: { zoom: p.number({ label: 'Zoom', default: 1, min: 1, max: 8, step: .1, ...(description ? { description } : {}) }) } } } } } });
  const info = templateInfoOf(templateSchema.parse(declared(zoom)));
  assert.equal(info.parameters.language.description, 'Language of month names.');
  assert.deepEqual(info.spreads.main.parameters.gap, { label: 'Gap', description: 'Space between photos.', type: 'integer', default: 6, min: 2, max: 20, unit: 'mm' });
  assert.equal(info.spreads.main.boxes.hero.parameters?.tilt.description, 'Positive turns clockwise.');
  assert.equal(info.spreads.main.elements.map.parameters?.zoom.description, zoom);
  // Without a description the declaration is exactly what it was.
  const plain = templateInfoOf(templateSchema.parse(declared()));
  assert.equal('description' in plain.spreads.main.elements.map.parameters!.zoom, false);
  assert.deepEqual({ ...info.spreads.main.elements.map.parameters!.zoom, description: undefined }, { ...plain.spreads.main.elements.map.parameters!.zoom, description: undefined });
  assert.deepEqual(declarationWarnings(declared(zoom)), []);
  // Empty and overlong descriptions are declaration errors, not silently dropped text.
  assert.equal(templateSchema.safeParse(declared('   ')).success, false);
  assert.equal(templateSchema.safeParse(declared('x'.repeat(1001))).success, false);
  assert.equal(templateSchema.safeParse(declared('x'.repeat(1000))).success, true);
});

test('language is a BCP 47 tag, kept in its canonical form (API-024)', () => {
  assert.equal(languageTag('de'), 'de');
  assert.equal(languageTag('de-ch'), 'de-CH');
  assert.equal(languageTag(' en-GB '), 'en-GB');
  assert.equal(languageTag('sr-Latn-RS'), 'sr-Latn-RS');
  for (const bad of ['', ' ', 'de_CH', 'x', 'de--CH', 42, null]) assert.equal(languageTag(bad), undefined, String(bad));
  const declared = (language: unknown) => templateSchema.safeParse({ id: 'lang', version: '1', contract: 1, format, language,
    spreads: { main: { label: 'Main', render: () => null } } });
  const parsed = declared('de-ch');
  assert.ok(parsed.success);
  assert.equal(parsed.data.language, 'de-CH');
  assert.equal(chooseFormat(parsed.data).language, 'de-CH');
  const wrong = declared('German (Swiss)');
  assert.ok(!wrong.success);
  assert.deepEqual(wrong.error.issues[0].path, ['language']);
  assert.match(wrong.error.issues[0].message, /BCP 47 language tag such as 'de', 'de-CH'/);
  assert.equal(declared(['de']).success, false);
  assert.equal(declared(undefined).success, true);
  // The property is declared, so it is not reported as unknown.
  assert.deepEqual(declarationWarnings({ id: 'lang', version: '1', contract: 1, format, language: 'de', spreads: { main: { label: 'Main', render: () => null } } }), []);
});

test('lang on platform components overrides the book language for a part (API-024)', () => {
  const html = renderSpread((ctx) => createElement(runtime.Spread, { lang: 'de' },
    createElement(ctx.MarkdownBox, { id: 'story', lang: 'de-ch', rects: [{ x: 0, y: 0, width: 10, height: 10 }, { x: 20, y: 0, width: 10, height: 10 }] }),
    createElement(ctx.Element, { id: 'note', lang: 'en' }),
    createElement(ctx.Text, { parameter: 'document.title', lang: 'fr' }),
    createElement(ctx.PhotoBox, { id: 'hero' })), 'export');
  assert.match(html, /class="if-spread"[^>]*lang="de"/);
  assert.equal(html.match(/data-box-type="markdown"[^>]*lang="de-CH" data-box-lang="de-CH"/g)?.length, 2);
  assert.match(html, /data-element="note"[^>]*lang="en"/);
  assert.match(html, /<p data-edit="document.title"[^>]*lang="fr"/);
  assert.doesNotMatch(html, /data-box="hero"[^>]*lang=/);
  // Without `lang`, nothing is set: the page's own language applies.
  assert.doesNotMatch(renderSpread((ctx) => createElement(runtime.Spread, null, createElement(ctx.Text, { parameter: 'document.title' })), 'export'), /lang=/);
  assert.throws(() => renderSpread(() => createElement(runtime.Spread, { lang: 'Deutsch (Schweiz)' }), 'export'),
    /Spread lang "Deutsch \(Schweiz\)" is not a language tag\. Use a BCP 47 language tag/);
  assert.throws(() => renderSpread((ctx) => createElement(runtime.Spread, null, createElement(ctx.Text, { parameter: 'heading', lang: 'de_DE' })), 'export'),
    /Text heading lang "de_DE" is not a language tag/);
});

test('an unknown property of a photo box, a Markdown box or a photo set is reported, in its parameters too', () => {
  // A box's `type` picks its schema: an enum for photo and Markdown boxes, a literal for a photo set (issue 423).
  const parameters = { caption: { type: 'string', label: 'Caption', default: '', defualt: '' } };
  const declared = { id: 'boxes', version: '1', contract: 1, format, spreads: { main: { label: 'Main', render: () => null, boxes: {
    hero: { type: 'photo', label: 'Photo', parameters, lable: 'Photo' },
    body: { type: 'markdown', label: 'Story', parameters: {}, flowOder: 1 },
    phones: { type: 'photoSet', label: 'Phone photos', parameters, maxx: 3 },
  } } } };
  const unknown = declarationWarnings(declared).filter(({ code }) => code === 'declaration-unknown-property').map(({ path }) => path);
  assert.deepEqual(unknown.sort(), ['spreads.main.boxes.body.flowOder', 'spreads.main.boxes.hero.lable', 'spreads.main.boxes.hero.parameters.caption.defualt',
    'spreads.main.boxes.phones.maxx', 'spreads.main.boxes.phones.parameters.caption.defualt']);
});

test('layout families: the editor gets the axes and a flag that a component exists, never the component', () => {
  const render = () => null;
  const photo = (size: string) => ({ label: 'Photo', family: 'photo', render, variant: { size } });
  const axis = { tag: 'size', label: 'Size', options: { s: 'Small', l: 'Large' } };
  const info = (picker: Record<string, unknown>) => {
    const parsed = templateSchema.safeParse({ id: 't', version: '1', contract: 1, format, requires: ['layout-family-choices'],
      layoutFamilies: { photo: { label: 'Photo', picker } }, spreads: { s: photo('s'), l: photo('l') } });
    assert.ok(parsed.success, parsed.success ? '' : parsed.error.issues.map(({ message }) => message).join('\n'));
    return templateInfo(parsed.data as never).layoutFamilies?.photo.picker;
  };
  assert.deepEqual(info({ component: () => null, choices: [axis] }), { component: true, choices: [axis] });
  assert.deepEqual(info({ label: 'Size', choice: { tag: 'size', options: axis.options } }), { label: 'Size', choice: { tag: 'size', options: axis.options } });
  assert.deepEqual(info({ component: () => null }), { component: true });
  assert.deepEqual(info({ choices: [axis] }), { choices: [axis] });
  // The editor gets the declaration across a structured clone, which a function would break: the component is a flag only.
  const cloned = structuredClone(info({ component: () => null, choices: [axis] }));
  assert.deepEqual(cloned, { component: true, choices: [axis] });
  assert.equal(cloned?.component, true);
});

test('a component beside choices loads on a 1.0 build, and a component beside a choice does not', async () => {
  const { z } = await import('zod');
  // The picker of ImageFlow 1.0, frozen (v1.0.0 src/template.tsx): `choices` is not a key it knows, so it is dropped, and
  // exactly one of `choice` and `component` must remain.
  const picker10 = z.object({
    label: z.string().min(1).optional(),
    component: z.custom<() => null>((value) => typeof value === 'function').optional(),
    choice: z.object({ tag: z.string().min(1), options: z.record(z.string(), z.string().min(1)) }).strict().optional(),
  }).refine((picker) => !!picker.component !== !!picker.choice, 'A picker has either a choice or a component.');
  const options = { s: 'Small', l: 'Large' };
  const choice = { tag: 'size', options };
  const choices = [{ tag: 'size', label: 'Size', options }];
  const component = () => null;
  // The recommended form: the extra key is dropped and the component remains.
  const recommended = picker10.safeParse({ label: 'Size', component, choices });
  assert.ok(recommended.success);
  assert.equal(recommended.data.component, component);
  assert.equal('choices' in recommended.data, false);
  // The rejected form, and the 1.0 forms that stay valid.
  assert.equal(picker10.safeParse({ label: 'Size', component, choice }).success, false);
  assert.ok(picker10.safeParse({ component }).success);
  assert.ok(picker10.safeParse({ choice }).success);
  // 1.0 warns of the unknown key and suggests renaming it: the suggestion must not be followed.
  assert.equal(closest('choices', ['label', 'component', 'choice']), 'choice');
  // This build agrees with 1.0 on all three forms, and gives the pair that 1.0 rejects its own explanation.
  const render = () => null;
  const photo = (size: string) => ({ label: 'Photo', family: 'photo', render, variant: { size } });
  const loads = (picker: Record<string, unknown>) => templateSchema.safeParse({ id: 't', version: '1', contract: 1, format, layoutFamilies: { photo: { label: 'Photo', picker } },
    spreads: { s: photo('s'), l: photo('l') } }).success;
  assert.equal(loads({ component, choices }), picker10.safeParse({ component, choices }).success);
  assert.equal(loads({ component, choice }), picker10.safeParse({ component, choice }).success);
  assert.equal(loads({ component }), picker10.safeParse({ component }).success);
  assert.equal(loads({ choice }), picker10.safeParse({ choice }).success);
});

test('a picker with a component and choices is drawn as the component, and reports the axes', async () => {
  const { drawsAxes, pickerAxes } = await import('../src/layouts');
  const render = () => null;
  const photo = (size: string) => ({ label: 'Photo', family: 'photo', render, variant: { size } });
  const axis = { tag: 'size', label: 'Size', options: { s: 'Small', l: 'Large' } };
  const parsed = templateSchema.safeParse({ id: 't', version: '1', contract: 1, format,
    layoutFamilies: { photo: { label: 'Photo', picker: { component: () => null, choices: [axis] } } }, spreads: { s: photo('s'), l: photo('l') } });
  assert.ok(parsed.success, parsed.success ? '' : parsed.error.issues.map(({ message }) => message).join('\n'));
  const family = templateInfo(parsed.data as never).layoutFamilies?.photo;
  assert.deepEqual(family?.picker, { component: true, choices: [axis] });
  // The desktop app draws the component; the axes beside it are for a host without components.
  assert.equal(drawsAxes(family), false);
  assert.deepEqual(pickerAxes(family), [axis]);
});

test('a picker that is a component only is warned about; one with axes, or a built-in one, is not', () => {
  const render = () => null;
  const photo = (size: string) => ({ label: 'Photo', family: 'photo', render, variant: { size } });
  const options = { s: 'Small', l: 'Large' };
  const warned = (picker: Record<string, unknown>) => declarationWarnings({ id: 't', version: '1', contract: 1, format,
    layoutFamilies: { photo: { label: 'Photo', picker } }, spreads: { s: photo('s'), l: photo('l') } })
    .filter(({ code }) => code === 'declaration-picker-component-only');
  const [only] = warned({ component: () => null });
  assert.equal(only.path, 'layoutFamilies.photo.picker');
  assert.deepEqual(only.details, { family: 'photo' });
  assert.match(only.message, /the picker of family Photo is a component only\. Apps that draw their own controls can show only one variant of the family\./);
  assert.match(only.suggestion, /Declare the axes .* as picker\.choices/);
  assert.deepEqual(warned({ component: () => null, choices: [{ tag: 'size', label: 'Size', options }] }), []);
  assert.deepEqual(warned({ choice: { tag: 'size', options } }), []);
});

test('a host without picker components reports a component-only picker once, as what it does not draw', async () => {
  const { capabilitiesFor } = await import('../src/runtime-exports');
  const photo = (size: string) => ({ label: 'Photo', family: 'photo', render: () => null, variant: { size } });
  const declared = { id: 't', version: '1', contract: 1, format,
    layoutFamilies: { photo: { label: 'Photo', picker: { component: () => null } } }, spreads: { s: photo('s'), l: photo('l') } };
  const codes = (host: readonly string[]) => check(declared, templateSchema as unknown as Schema, host)
    .map(({ code }) => code).filter((code) => code.startsWith('declaration-picker-') || code.startsWith('declaration-host-'));
  assert.deepEqual(codes(capabilitiesFor()), ['declaration-picker-component-only']);
  assert.deepEqual(codes(capabilitiesFor({ without: ['picker-components'] })), ['declaration-host-picker']);
  assert.deepEqual(codes(capabilitiesFor({ without: ['panel-editors'] })), ['declaration-picker-component-only']);
});

test('a host without a surface gets a warning for what degrades; the desktop app gets none', async () => {
  const { hostSurfaceWarnings } = await import('../src/declaration-check');
  const { capabilities, capabilitiesFor, hostSurfaces, contract1Capabilities } = await import('../src/runtime-exports');
  const render = () => null;
  const component = () => null;
  const options = { s: 'Small', l: 'Large' };
  const photo = (size: string) => ({ label: 'Photo', family: 'photo', render, variant: { size } });
  const editor = { label: 'Pick days', parameters: ['days', 'mode'], component, presentation: 'dialog' as const };
  const declared = {
    id: 't', version: '1', contract: 1, format,
    layoutFamilies: {
      photo: { label: 'Photo', picker: { component, choices: [{ tag: 'size', label: 'Size', options }] } },
      single: { label: 'Single', picker: { component } },
      plain: { label: 'Plain', picker: { choice: { tag: 'size', options } } },
    },
    parameters: { days: p.string({ label: 'Days', default: '' }), mode: p.string({ label: 'Mode', default: '' }) },
    editors: { calendar: editor },
    spreads: { s: photo('s'), l: photo('l'), map: { label: 'Map', render, elements: { pin: { label: 'Pin', parameters: { x: p.number({ label: 'X', default: 0 }) },
      editor: { parameters: ['x'], spread: ['zoom'], component, presentation: 'inline' as const } }, plain: { label: 'Plain', parameters: {} } } } },
  };
  // The desktop app has every surface, so the check finds nothing; so does the list `declarationWarnings` defaults to.
  assert.deepEqual(hostSurfaceWarnings(declared, capabilities), []);
  assert.deepEqual(declarationWarnings(declared).filter(({ code }) => code.startsWith('declaration-host-')), []);
  // The surfaces are the last capabilities, after the contract-1 baseline, and `capabilitiesFor` only removes what is named.
  assert.deepEqual(capabilitiesFor(), capabilities);
  assert.deepEqual(hostSurfaces, ['picker-components', 'panel-editors']);
  assert.ok(hostSurfaces.every((name) => capabilities.includes(name) && !(contract1Capabilities as readonly string[]).includes(name)));
  assert.deepEqual(capabilitiesFor({ without: ['panel-editors'] }), capabilities.filter((name) => name !== 'panel-editors'));
  assert.deepEqual(capabilitiesFor({ without: [...hostSurfaces] }), capabilities.filter((name) => !(hostSurfaces as readonly string[]).includes(name)));
  // A host without picker components: a family with axes shows them, one without reaches one variant; a built-in picker is unaffected.
  const noPickers = hostSurfaceWarnings(declared, capabilitiesFor({ without: ['picker-components'] }));
  assert.deepEqual(noPickers.map(({ code, path, details }) => [code, path, details.shown]), [
    ['declaration-host-picker', 'layoutFamilies.photo.picker', 'choices'], ['declaration-host-picker', 'layoutFamilies.single.picker', 'none']]);
  assert.match(noPickers[0].message, /does not draw picker components\. The picker of family Photo is shown as its declared choices\./);
  assert.match(noPickers[1].message, /The picker of family Single is not shown, so only one variant of the family is reachable\./);
  // A host without panel editors: each document and element editor, named, with the parameters it owns.
  const noEditors = hostSurfaceWarnings(declared, capabilitiesFor({ without: ['panel-editors'] }));
  assert.deepEqual(noEditors.map(({ code, path, details }) => [code, path, details.parameters]), [
    ['declaration-host-editor', 'editors.calendar', 'days, mode'],
    ['declaration-host-editor', 'spreads.map.elements.pin.editor', 'x, zoom (layout)']]);
  assert.match(noEditors[0].message, /The document editor calendar owns days, mode, which are shown as generated controls\./);
  assert.match(noEditors[1].message, /The editor of element pin in layout map owns x, zoom \(layout\), which are shown as generated controls\./);
  // Both missing: both lists, in the same order; the warnings flow through declarationWarnings for a given host.
  const bare = capabilitiesFor({ without: [...hostSurfaces] });
  assert.equal(hostSurfaceWarnings(declared, bare).length, 4);
  assert.equal(check(declared, templateSchema as unknown as Schema, bare).filter(({ code }) => code.startsWith('declaration-host-')).length, 4);
  // Other declarations are unaffected: no editors, no families, no findings.
  assert.deepEqual(hostSurfaceWarnings({ id: 't', version: '1', contract: 1, format, spreads: { s: photo('s') } }, bare), []);
  assert.deepEqual(hostSurfaceWarnings(undefined, bare), []);
});

test('a host without surfaces still lists layout-family-choices, which a template reads to tell a build that knows the surface names', async () => {
  const { capabilitiesFor, hostSurfaces, contract1Capabilities } = await import('../src/runtime-exports');
  const bare = capabilitiesFor({ without: [...hostSurfaces] });
  // The test the docs give: a build without `layout-family-choices` predates the names (1.0 does), so an absent surface is unknown there.
  const hasSurface = (host: readonly string[], name: string) => !host.includes('layout-family-choices') || host.includes(name);
  assert.equal(hasSurface(capabilitiesFor(), 'picker-components'), true);
  assert.equal(hasSurface(bare, 'picker-components'), false);
  assert.equal(hasSurface(contract1Capabilities, 'picker-components'), true);
  assert.equal(hasSurface(contract1Capabilities, 'panel-editors'), true);
  // The surface names come after `layout-family-choices`, so a build that lists them lists it.
  const all = capabilitiesFor();
  for (const name of hostSurfaces) assert.ok(all.indexOf(name) > all.indexOf('layout-family-choices'));
});

test('a template can require a host surface, and a host without it refuses the template without advising an update', async () => {
  const { capabilitiesFor } = await import('../src/runtime-exports');
  const bare = capabilitiesFor({ without: ['picker-components'] });
  for (const name of ['picker-components', 'panel-editors']) assert.equal(unsupportedTemplate({ contract: 1, requires: [name] }), undefined);
  assert.equal(unsupportedTemplate({ contract: 1, requires: ['panel-editors'] }, bare), undefined);
  const refused = unsupportedTemplate({ contract: 1, requires: ['memoize', 'picker-components'] }, bare);
  assert.deepEqual(refused, { path: 'requires',
    message: 'This template requires controls this app does not draw: picker-components. This app provides: ' + bare.join(', ') + '.' });
  // A name no build knows keeps the advice to update, beside what no update adds.
  assert.equal(unsupportedTemplate({ contract: 1, requires: ['holograms', 'picker-components'] }, bare)?.message,
    'This template requires ImageFlow features this app does not provide: holograms. Update ImageFlow. ' +
    'This template requires controls this app does not draw: picker-components. This app provides: ' + bare.join(', ') + '.');
  assert.equal(unsupportedTemplate({ contract: 1, requires: ['holograms'] }, bare)?.message,
    'This template requires ImageFlow features this app does not provide: holograms. Update ImageFlow. This app provides: ' + bare.join(', ') + '.');
});

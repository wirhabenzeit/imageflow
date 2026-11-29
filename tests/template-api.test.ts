import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mm, resolveFormat } from '../src/format';
import type { PrintFormat } from '../src/format';
import { geometry } from '../src/geometry';
import { capabilities, runtimeExports } from '../src/runtime-exports';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { frameView, projectSchema, renderView } from '../src/project';
import type { RenderProject, RenderView } from '../src/project';
import { box, chooseFormat, issue, runtime, SpreadView, templateIssueSchema, templateSchema } from '../src/template';
import type { RenderContext } from '../src/template';

// Asymmetric insets and a binding bleed, so a helper that mirrors or ignores them fails.
const format = resolveFormat({
  label: 'Asymmetric', trim: { width: mm(200), height: mm(150) },
  bleed: { top: mm(3), bottom: mm(5), outside: mm(4), binding: mm(2) },
  safe: { top: mm(10), bottom: mm(12), outside: mm(8), binding: mm(15) },
  structure: { delivery: 'pages', ends: 'single-pages', pageCount: { min: 2, max: 20, step: 2 } },
  output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
} as PrintFormat);

test('page and spread areas follow trim, asymmetric safe insets and outer bleed', () => {
  assert.deepEqual(geometry.page(format, 'left'), { x: 0, y: 0, width: 200, height: 150 });
  assert.deepEqual(geometry.page(format, 'right'), { x: 200, y: 0, width: 200, height: 150 });
  // Safe insets mirror: outside on the left page's left edge, binding next to the fold.
  assert.deepEqual(geometry.page(format, 'left', 'safe'), { x: 8, y: 10, width: 177, height: 128 });
  assert.deepEqual(geometry.page(format, 'right', 'safe'), { x: 215, y: 10, width: 177, height: 128 });
  // Bleed extends the outer edges only; the binding bleed shows the facing page.
  assert.deepEqual(geometry.page(format, 'left', 'bleed'), { x: -4, y: -3, width: 204, height: 158 });
  assert.deepEqual(geometry.page(format, 'right', 'bleed'), { x: 200, y: -3, width: 204, height: 158 });
  assert.deepEqual(geometry.spread(format), { x: 0, y: 0, width: 400, height: 150 });
  assert.deepEqual(geometry.spread(format, 'safe'), { x: 8, y: 10, width: 384, height: 128 });
  assert.deepEqual(geometry.spread(format, 'bleed'), { x: -4, y: -3, width: 408, height: 158 });
  assert.equal(geometry.spread(format, 'bleed').width, format.spreadWidth);
});

test('insets, grids and design coordinates are explicit millimetre arithmetic', () => {
  const area = { x: 10, y: 20, width: 100, height: 60 };
  assert.deepEqual(geometry.inset(area, 5), { x: 15, y: 25, width: 90, height: 50 });
  assert.deepEqual(geometry.inset(area, { left: 10, bottom: 20 }), { x: 20, y: 20, width: 90, height: 40 });
  const cells = geometry.grid(area, { columns: 3, rows: 2, columnGap: 5, rowGap: 10 });
  assert.equal(cells.length, 6);
  assert.deepEqual(cells[0], { x: 10, y: 20, width: 30, height: 25 });
  assert.deepEqual(cells[4], { x: 45, y: 55, width: 30, height: 25 });
  assert.deepEqual(geometry.grid(area, { columns: 2, gap: 10 }).map(({ x, width, height }) => [x, width, height]), [[10, 45, 60], [65, 45, 60]]);
  // A 100 × 100 design canvas on a 200 × 150 trim: x scales by 2, y by 1.5; the right page starts at the trim width.
  const design = geometry.design(format, { width: 100, height: 100 });
  assert.deepEqual(design.left(10, 10, 50, 20), { x: 20, y: 15, width: 100, height: 30 });
  assert.deepEqual(design.right(10, 10, 50, 20), { x: 220, y: 15, width: 100, height: 30 });
  assert.equal(design.width(5), 10);
  assert.equal(design.height(4), 6);
  assert.equal(design.scaleX, 2);
  assert.equal(design.scaleY, 1.5);
  assert.equal(design.length(10, 'pt', 'x'), '20.00pt');
  assert.equal(design.length(10, 'mm', 'y'), '15.00mm');
  assert.equal(design.length(10, 'pt', 'min'), '15.00pt');
  assert.equal(design.length(10, 'px', 'max'), '20.00px');
  assert.throws(() => geometry.design(format, { width: 0, height: 100 }), /positive finite/);
  assert.deepEqual(geometry.css({ x: -4, y: 2.5, width: 10, height: 20 }), { position: 'absolute', left: '-4mm', top: '2.5mm', width: '10mm', height: '20mm' });
});

test('box helpers keep IDs at the declaration and issue() encodes a structured finding', () => {
  assert.deepEqual(box.photo('Hero'), { type: 'photo', label: 'Hero', parameters: {} });
  assert.deepEqual(box.markdown('Story', { flowOrder: 2 }), { type: 'markdown', label: 'Story', parameters: {}, flowOrder: 2 });
  const attributes = issue({ code: 'gpx-invalid', message: 'Bad track.', element: 'route', parameter: 'track', file: 'fl-1', details: { line: 3 } });
  assert.equal(attributes['data-issue'], 'Bad track.');
  assert.deepEqual(templateIssueSchema.parse(JSON.parse(attributes['data-issue-info'])),
    { code: 'gpx-invalid', message: 'Bad track.', severity: 'warning', element: 'route', parameter: 'track', file: 'fl-1', details: { line: 3 } });
  assert.equal(templateIssueSchema.safeParse({ code: 'Not A Code', message: 'x' }).success, false);
});

test('the runtime exports exactly the listed helpers and checks a template\'s required capabilities', () => {
  assert.deepEqual(Object.keys(runtime).sort(), [...runtimeExports].sort());
  const template = (requires?: string[]) => ({
    id: 'needs', version: '1', contract: 1, ...(requires ? { requires } : {}), parameters: {},
    format: { label: 'F', trim: { width: mm(100), height: mm(100) },
      bleed: { top: mm(0), bottom: mm(0), outside: mm(0), binding: mm(0) }, safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
      structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } },
      output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' } },
    spreads: { main: { label: 'Main', render: () => null } },
  });
  assert.ok(templateSchema.safeParse(template()).success);
  assert.ok(templateSchema.safeParse(template([...capabilities])).success);
  const missing = templateSchema.safeParse(template(['anchors', 'teleport', 'time-travel']));
  assert.equal(missing.success, false);
  assert.match(missing.error!.issues[0].message, /does not provide: teleport, time-travel\. Update ImageFlow/);
});

test('platform components forward issue() markers to their own node', () => {
  const found = (code: string) => issue({ code, message: 'Problem ' + code + '.', severity: 'error' });
  const render = (ctx: RenderContext) => createElement(runtime.Spread, found('on-spread'),
    createElement(ctx.PhotoBox, { id: 'hero', ...found('on-photo') }),
    createElement(ctx.MarkdownBox, { id: 'story', ...found('on-markdown') }),
    createElement(ctx.Element, { id: 'note', ...found('on-element') }, 'Note'));
  const template = chooseFormat(templateSchema.parse({
    id: 'issues', version: '1', contract: 1, parameters: {},
    format: { label: 'F', trim: { width: mm(100), height: mm(100) },
      bleed: { top: mm(0), bottom: mm(0), outside: mm(0), binding: mm(0) }, safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
      structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } },
      output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' } },
    spreads: { main: { label: 'Main', boxes: { hero: box.photo('Hero'), story: box.markdown('Story') }, elements: { note: { label: 'Note' } }, render } },
  }));
  const project = projectSchema.parse({ schemaVersion: 1, title: 'Issues', template: { id: 'issues', version: '1' }, spreads: [{ id: 'one', definition: 'main' }] });
  const book = { project, photos: {}, texts: {}, files: {}, mode: 'export', template: { script: '', assets: {} } } as RenderProject;
  const html = renderToStaticMarkup(createElement(SpreadView, { book, template, format: resolveFormat(template.format), spread: project.spreads[0],
    page: { left: 1, right: 2 }, index: { pages: 2, anchors: [] }, positions: {}, renderPhotos: false }));
  // Each finding sits on the node the component renders, where the Book check finds it and its owner.
  const marked = [...html.matchAll(/<div ([^>]*data-issue-info="[^"]*"[^>]*)>/g)].map(([, attributes]) => [
    attributes.match(/data-box="(\w+)"|data-element="(\w+)"|class="(if-spread)"/)!.slice(1).find(Boolean),
    attributes.match(/&quot;code&quot;:&quot;([a-z-]+)&quot;/)![1],
  ]);
  assert.deepEqual(marked, [['if-spread', 'on-spread'], ['hero', 'on-photo'], ['story', 'on-markdown'], ['note', 'on-element']]);
});

test('Text inherits display-only fallback for empty values, with explicit hiding and editor hints', () => {
  const source = { id: 'text', version: '1', contract: 1, parameters: {},
    format: { label: 'F', trim: { width: mm(100), height: mm(100) },
      bleed: { top: mm(0), bottom: mm(0), outside: mm(0), binding: mm(0) }, safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
      structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } },
      output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' } } };
  const render = (value: string, mode: 'edit' | 'export', hidden = false, fallback = '<Photo caption>') => {
    const template = chooseFormat(templateSchema.parse({ ...source, spreads: { main: { label: 'Main',
      parameters: { place: { type: 'string', label: 'Place', default: '' } }, render: (ctx: RenderContext) =>
        createElement(runtime.Spread, {}, createElement(ctx.Text, { parameter: 'place', fallback, fallbackLabel: 'photo caption', hidden })) } } }));
    const project = projectSchema.parse({ schemaVersion: 1, title: 'Text', template: { id: 'text', version: '1' },
      spreads: [{ id: 'one', definition: 'main', params: { place: value } }] });
    const book = { project, photos: {}, texts: {}, files: {}, mode, template: { script: '', assets: {} } } as RenderProject;
    const html = renderToStaticMarkup(createElement(SpreadView, { book, template, format: resolveFormat(template.format), spread: project.spreads[0],
      page: { left: 1, right: 2 }, index: { pages: 2, anchors: [] }, positions: {}, renderPhotos: false }));
    assert.equal(project.spreads[0].params.place, value);
    return html;
  };
  assert.match(render('', 'edit'), /class="if-text-inherited" title="Using photo caption">&lt;Photo caption&gt;/);
  assert.match(render(' \n ', 'export'), />&lt;Photo caption&gt;<\/p>/);
  assert.doesNotMatch(render('', 'export'), /if-text-inherited/);
  assert.match(render('Custom', 'export'), />Custom<\/p>/);
  assert.doesNotMatch(render('', 'edit', true), /data-edit="place"/);
  assert.match(render(' ', 'edit', false, ''), /if-text-placeholder/);
});

test('render view tells the canvas apart from thumbnails and layout previews, and platform placeholders follow it', () => {
  const source = { id: 'view', version: '1', contract: 1, parameters: {},
    format: { label: 'F', trim: { width: mm(100), height: mm(100) },
      bleed: { top: mm(0), bottom: mm(0), outside: mm(0), binding: mm(0) }, safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
      structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } },
      output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' } } };
  const seen: string[] = [];
  const template = chooseFormat(templateSchema.parse({ ...source, spreads: { main: { label: 'Main',
    parameters: { place: { type: 'string', label: 'Place', default: '' } },
    boxes: { hero: { type: 'photo', label: 'Hero' }, story: { type: 'markdown', label: 'Story' } },
    render: (ctx: RenderContext) => {
      seen.push(ctx.mode + ':' + ctx.view);
      return createElement(runtime.Spread, {}, createElement(ctx.Text, { parameter: 'place' }),
        createElement(ctx.PhotoBox, { id: 'hero' }), createElement(ctx.MarkdownBox, { id: 'story' }));
    } } } }));
  const project = projectSchema.parse({ schemaVersion: 1, title: 'View', template: { id: 'view', version: '1' },
    spreads: [{ id: 'one', definition: 'main' }] });
  const render = (mode: 'edit' | 'export', view?: RenderView) => {
    const book = { project, photos: {}, texts: {}, files: {}, mode, view, template: { script: '', assets: {} } } as RenderProject;
    return renderToStaticMarkup(createElement(SpreadView, { book, template, format: resolveFormat(template.format), spread: project.spreads[0],
      page: { left: 1, right: 2 }, index: { pages: 2, anchors: [] }, positions: {}, renderPhotos: false }));
  };
  const canvas = render('edit');
  assert.match(canvas, /if-text-placeholder/);
  assert.match(canvas, /Drop a photo/);
  assert.match(canvas, /Drop a Markdown file/);
  const views = { thumbnail: render('edit', 'thumbnail'), preview: render('edit', 'layout-preview'), export: render('export'), exportCanvas: render('export', 'canvas') };
  for (const html of Object.values(views)) {
    assert.doesNotMatch(html, /Drop a photo|Drop a Markdown file|if-text-placeholder/);
    if (html !== views.preview) assert.doesNotMatch(html, /if-placeholder/);
    // Edit markers stay, so checks and the canvas can still name what each node shows.
    assert.match(html, /data-edit="place"/);
  }
  // Layout previews of empty boxes show a glyph for the kind of content each takes, not the canvas's drop hints.
  assert.match(views.preview, /data-glyph="photo"/);
  assert.match(views.preview, /data-glyph="text"/);
  assert.deepEqual(seen, ['edit:canvas', 'edit:thumbnail', 'edit:layout-preview', 'export:export', 'export:export']);
});

test('inline Text validates its opt-in and string binding and renders pure multiline artwork', () => {
  const render = ({ requires = [], type = 'string', presentation = 'inline', mode = 'edit', value = 'First\nSecond' }:
    { requires?: string[]; type?: string; presentation?: string; mode?: 'edit' | 'export'; value?: string } = {}) => {
    const template = chooseFormat(templateSchema.parse({ id: 'text', version: '1', contract: 1, requires,
      format: { label: 'F', trim: { width: mm(100), height: mm(100) },
        bleed: { top: mm(0), bottom: mm(0), outside: mm(0), binding: mm(0) }, safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
        structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } },
        output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' } },
      spreads: { main: { label: 'Main', parameters: { heading: type === 'string' ? { type, label: 'Heading', default: '', multiline: true }
        : { type: 'number', label: 'Number', default: 1 } }, render: (ctx: RenderContext) =>
        createElement(runtime.Spread, {}, createElement(ctx.Text, { parameter: 'heading', presentation: presentation as 'inline' })) } } }));
    const project = projectSchema.parse({ schemaVersion: 1, title: 'Text', template: { id: 'text', version: '1' },
      spreads: [{ id: 'one', definition: 'main', params: { heading: value } }] });
    const book = { project, photos: {}, texts: {}, files: {}, mode, template: { script: '', assets: {} } } as RenderProject;
    return renderToStaticMarkup(createElement(SpreadView, { book, template, format: resolveFormat(template.format), spread: project.spreads[0],
      page: { left: 1, right: 2 }, index: { pages: 2, anchors: [] }, positions: {}, renderPhotos: false }));
  };
  assert.match(render({ requires: [] }), /data-inline-text/);
  assert.match(render({ requires: ['inline-text'] }), /data-inline-text/);
  assert.throws(() => render({ type: 'number' }), /string parameter/);
  assert.throws(() => render({ presentation: 'panel' }), /presentation must be 'inline' or 'dialog'/);
  assert.doesNotMatch(render({ presentation: 'dialog' }), /data-inline-text/);
  assert.match(render(), /data-multiline/);
  assert.doesNotMatch(render(), /white-space:/);
  assert.match(render({ value: '' }), /if-text-placeholder/);
  const artwork = render({ mode: 'export' });
  assert.match(artwork, />First\nSecond<\/p>/);
  assert.doesNotMatch(artwork, /contenteditable|data-text-editor|iframe|textbox/);
  assert.doesNotMatch(render({ value: '', mode: 'export' }), /if-text-placeholder/);
});

test('Text with paragraphs renders one <p> per paragraph and validates multiline and container tag', () => {
  const render = ({ multiline = true, markdown = false, as, mode = 'edit', value = 'First\n\nSecond', fallback }:
    { multiline?: boolean; markdown?: boolean; as?: 'div' | 'blockquote' | 'figcaption' | 'p' | 'h1'; mode?: 'edit' | 'export'; value?: string; fallback?: string } = {}) => {
    const template = chooseFormat(templateSchema.parse({ id: 'text', version: '1', contract: 1,
      format: { label: 'F', trim: { width: mm(100), height: mm(100) },
        bleed: { top: mm(0), bottom: mm(0), outside: mm(0), binding: mm(0) }, safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
        structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } },
        output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' } },
      spreads: { main: { label: 'Main', parameters: { intro: { type: 'string', label: 'Intro', default: '', multiline, ...(markdown ? { markdown: 'inline' } : {}) } },
        render: (ctx: RenderContext) => createElement(runtime.Spread, {},
          createElement(ctx.Text, { parameter: 'intro', presentation: 'inline', paragraphs: true, ...(as ? { as } : {}), fallback })) } } }));
    const project = projectSchema.parse({ schemaVersion: 1, title: 'Text', template: { id: 'text', version: '1' },
      spreads: [{ id: 'one', definition: 'main', params: { intro: value } }] });
    const book = { project, photos: {}, texts: {}, files: {}, mode, template: { script: '', assets: {} } } as RenderProject;
    return renderToStaticMarkup(createElement(SpreadView, { book, template, format: resolveFormat(template.format), spread: project.spreads[0],
      page: { left: 1, right: 2 }, index: { pages: 2, anchors: [] }, positions: {}, renderPhotos: false }));
  };
  const html = render({ mode: 'export', value: 'First line\ncontinued\n\nSecond paragraph' });
  assert.match(html, /<div[^>]*data-edit="intro"[^>]*data-inline-text=""[^>]*data-multiline=""[^>]*data-paragraphs=""[^>]*><p>First line\ncontinued<\/p><p>Second paragraph<\/p><\/div>/);
  assert.match(render({ as: 'blockquote', mode: 'export' }), /<blockquote[^>]*data-paragraphs=""[^>]*><p>First<\/p><p>Second<\/p><\/blockquote>/);
  assert.match(render({ markdown: true, mode: 'export', value: '**Bold** one\n\n*Italic* two' }),
    /<p><strong>Bold<\/strong> one<\/p><p><em>Italic<\/em> two<\/p>/);
  assert.match(render({ value: '', mode: 'edit' }), /<div[^>]*data-empty=""[^>]*><p><span class="if-text-placeholder">Intro<\/span><\/p><\/div>/);
  assert.match(render({ value: '', mode: 'export' }), /<div[^>]*data-paragraphs=""><\/div>/);
  assert.match(render({ value: '', fallback: 'One\n\nTwo', mode: 'export' }), /<p>One<\/p><p>Two<\/p>/);
  assert.throws(() => render({ multiline: false }), /multiline string parameter/);
  assert.throws(() => render({ as: 'p' }), /cannot render as p/);
  assert.throws(() => render({ as: 'h1' }), /cannot render as h1/);
});

test('only the book frame is the canvas; other and unknown frames are previews, and export is always export', () => {
  assert.equal(frameView('book'), 'canvas');
  assert.equal(frameView('thumbs'), 'thumbnail');
  assert.equal(frameView('layouts'), 'layout-preview');
  assert.equal(frameView('something-new'), 'thumbnail');
  assert.equal(frameView(null), 'thumbnail');
  assert.equal(renderView({ mode: 'export', view: 'canvas' }), 'export');
  assert.equal(renderView({ mode: 'edit' }), 'canvas');
});

test('Text shows formatting only for markdown strings, and never as HTML', () => {
  const render = (markdown: boolean, value: string, fallback?: string) => {
    const template = chooseFormat(templateSchema.parse({ id: 'text', version: '1', contract: 1,
      format: { label: 'F', trim: { width: mm(100), height: mm(100) },
        bleed: { top: mm(0), bottom: mm(0), outside: mm(0), binding: mm(0) }, safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
        structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } },
        output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' } },
      spreads: { main: { label: 'Main', parameters: { heading: { type: 'string', label: 'Heading', default: '', ...(markdown ? { markdown: 'inline' } : {}) } },
        render: (ctx: RenderContext) => createElement(runtime.Spread, {}, createElement(ctx.Text, { parameter: 'heading', as: 'h1', fallback }),
          createElement('p', { className: 'own' }, createElement(runtime.FormattedText, { value: String(ctx.params.heading) })),
          createElement('p', { className: 'plain' }, runtime.plainText(String(ctx.params.heading)))) } } }));
    const project = projectSchema.parse({ schemaVersion: 1, title: 'Text', template: { id: 'text', version: '1' },
      spreads: [{ id: 'one', definition: 'main', params: { heading: value } }] });
    const book = { project, photos: {}, texts: {}, files: {}, mode: 'export', template: { script: '', assets: {} } } as RenderProject;
    return renderToStaticMarkup(createElement(SpreadView, { book, template, format: resolveFormat(template.format), spread: project.spreads[0],
      page: { left: 1, right: 2 }, index: { pages: 2, anchors: [] }, positions: {}, renderPhotos: false }));
  };
  const formatted = render(true, 'A **bold**, *italic* and ~~gone~~ <b>tag</b>');
  assert.match(formatted, /<h1[^>]*>A <strong>bold<\/strong>, <em>italic<\/em> and <s>gone<\/s> &lt;b&gt;tag&lt;\/b&gt;<\/h1>/);
  assert.match(formatted, /<p class="own">A <strong>bold<\/strong>/);
  assert.match(formatted, /<p class="plain">A bold, italic and gone &lt;b&gt;tag&lt;\/b&gt;<\/p>/);
  assert.match(render(false, 'A **bold** word'), /<h1[^>]*>A \*\*bold\*\* word<\/h1>/, 'plain strings keep their asterisks');
  assert.match(render(true, '', '**inherited**'), /<h1[^>]*>\*\*inherited\*\*<\/h1>/, 'display-only fallback text stays plain');
  assert.ok(capabilities.includes('formatted-text'));
  assert.ok(runtimeExports.includes('FormattedText') && runtimeExports.includes('plainText'));
});

test('decorative marks text, boxes and elements so the Book check can skip them', () => {
  const render = (decorative?: boolean) => {
    const template = chooseFormat(templateSchema.parse({ id: 'decor', version: '1', contract: 1,
      format: { label: 'F', trim: { width: mm(100), height: mm(100) },
        bleed: { top: mm(0), bottom: mm(0), outside: mm(0), binding: mm(0) }, safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
        structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } },
        output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' } },
      spreads: { main: { label: 'Main', parameters: { word: { type: 'string', label: 'Word', default: 'Big' } },
        boxes: { text: { type: 'markdown', label: 'Text' } }, elements: { art: { label: 'Art' } },
        render: (ctx: RenderContext) => createElement(runtime.Spread, {},
          createElement(ctx.Text, { parameter: 'word', decorative }),
          createElement(ctx.MarkdownBox, { id: 'text', decorative }),
          createElement(ctx.Element, { id: 'art', decorative })) } } }));
    const project = projectSchema.parse({ schemaVersion: 1, title: 'Decor', template: { id: 'decor', version: '1' },
      spreads: [{ id: 'one', definition: 'main', params: {} }] });
    const book = { project, photos: {}, texts: {}, files: {}, mode: 'export', template: { script: '', assets: {} } } as RenderProject;
    return renderToStaticMarkup(createElement(SpreadView, { book, template, format: resolveFormat(template.format), spread: project.spreads[0],
      page: { left: 1, right: 2 }, index: { pages: 2, anchors: [] }, positions: {}, renderPhotos: false }));
  };
  assert.equal(render(true).match(/data-decorative=""/g)?.length, 3);
  assert.doesNotMatch(render(false), /data-decorative/);
  assert.doesNotMatch(render(), /data-decorative/);
});

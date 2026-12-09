import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { resolveCover } from '../src/cover';
import type { PrintSpecification } from '../src/cover';
import { mm, pageSequence, printFormat } from '../src/format';
import { coverInstance, projectSchema } from '../src/project';
import type { RenderProject } from '../src/project';
import { capabilities, contract1Capabilities } from '../src/runtime-exports';
import { bookIndex, box, chooseFormat, CoverSheet, coverTemplate, normalizeTemplate, Spread, templateSchema } from '../src/template';
import type { CoverRenderContext, TextComposition } from '../src/template';
import { textAssignments } from '../src/text-assignments';

const all = (length: ReturnType<typeof mm>) => ({ top: length, right: length, bottom: length, left: length });
const format = printFormat({ label: 'Book', trim: { width: mm(200), height: mm(240) },
  bleed: { all: mm(3), binding: mm(0) }, safe: { all: mm(10), binding: mm(18) }, pageCount: { min: 2, max: 100, step: 2 }, ends: 'inside-covers' });
const jacket = {
  kind: 'wrap', height: mm(246), panels: { back: mm(206), front: mm(206) },
  widths: { kind: 'fixed', value: { spine: mm(12), flaps: { back: mm(90), front: mm(90) } } },
  outer: { kind: 'bleed', insets: all(mm(3)) },
  safe: { back: all(mm(10)), spine: all(mm(1)), front: all(mm(10)) },
  flaps: { safe: { back: all(mm(8)), front: all(mm(8)) } },
  output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
} satisfies NonNullable<PrintSpecification['cover']>;

const flapSource = '---\ntitle: Romsdalen\nlang: de\n---\n\n## Deutsch\n\nEin Sommer.\n\n## English\n\nA summer.\n';
const storySource = 'Day one.\n';
let seen: CoverRenderContext | undefined;
const declaration = (coverBoxes: Record<string, unknown>) => ({
  id: 'jacket', version: '1', contract: 1, format, parameters: {},
  compositions: { flap: ({ blocks }: TextComposition) => blocks.map((block) => block.node) },
  spreads: { story: { label: 'Story', parameters: {}, boxes: { body: box.markdown('Story') }, render: () => createElement(Spread) } },
  coverFormats: { default: jacket },
  coverLayouts: { wrap: { label: 'Wrap', parameters: {}, boxes: coverBoxes, render: (ctx: CoverRenderContext) => {
    seen = ctx;
    return createElement(ctx.MarkdownBox, { id: 'frontFlap', rect: { x: 0, y: 0, width: 80, height: 200 } });
  } } },
});
const problems = (coverBoxes: Record<string, unknown>) =>
  templateSchema.safeParse(normalizeTemplate(declaration(coverBoxes))).error?.issues.map(({ path, message }) => path.join('.') + ': ' + message) ?? [];
const flap = { type: 'markdown', label: 'Front flap text', parameters: {}, composition: 'flap' };
const template = chooseFormat(templateSchema.parse(normalizeTemplate(declaration({ frontFlap: flap }))));

function book(cover: string | undefined, story: string | undefined): RenderProject {
  return {
    project: projectSchema.parse({ schemaVersion: 2, title: 'Jacket', template: { id: 'jacket', version: '1' },
      texts: { flap: 'texts/Summary.md', story: 'texts/story.md' },
      spreads: [{ id: 's1', definition: 'story', params: {}, boxes: story ? { body: { text: story, params: {} } } : {}, elements: {} }],
      cover: { definition: 'wrap', params: {}, boxes: cover ? { frontFlap: { text: cover, params: {} } } : {}, elements: {} } }),
    mode: 'export', template: { script: '', assets: {} }, photos: {}, texts: { flap: flapSource, story: storySource }, files: {},
  };
}

test('a cover layout declares Markdown boxes, with a composition but no flow order', () => {
  assert.deepEqual(problems({ frontFlap: flap }), []);
  assert.deepEqual(problems({ frontFlap: { ...flap, composition: undefined } }), []);
  assert.ok(problems({ frontFlap: { ...flap, flowOrder: 2 } }).some((message) => message.startsWith('coverLayouts.wrap.boxes.frontFlap.flowOrder: A cover text starts and ends in its box')));
  assert.ok(problems({ frontFlap: { ...flap, composition: 'missing' } }).includes(
    'coverLayouts.wrap.boxes.frontFlap.composition: Box frontFlap names composition missing, which the template\'s compositions do not declare.'));
  assert.ok(problems({ hero: { type: 'photo', label: 'Hero', parameters: {}, composition: 'flap' } }).some((message) => message.endsWith('Only Markdown boxes name a composition.')));
  // Photo sets stay off the cover, with the message that says why.
  assert.ok(problems({ phones: { type: 'photoSet', label: 'Phones', parameters: {} } }).some((message) => message.includes('a cover layout cannot declare one')));
  assert.ok(contract1Capabilities.includes('cover-text') && capabilities.includes('cover-text'));
});

test('a cover text is a placement of its own, never part of a chain inside the book', () => {
  const both = textAssignments(book('flap', 'flap'), template);
  // Inside the book the text flows as before; the cover box is listed apart, and the flow does not continue into it.
  assert.deepEqual(both.chains.get('flap')!.map(({ spread, box }) => [spread, box]), [['s1', 'body']]);
  assert.deepEqual(both.cover, [{ spread: coverInstance, box: 'frontFlap', source: 'flap', composition: 'flap' }]);
  assert.equal(both.positions['s1:body'].partCount, 1);
  assert.deepEqual(both.positions[coverInstance + ':frontFlap'], { part: 1, partCount: 1, title: 'Summary.md', meta: { title: 'Romsdalen', lang: 'de' } });
  // A cover without a layout, or a template without cover layouts, places nothing there.
  const unset = book('flap', undefined);
  unset.project.cover!.definition = 'gone';
  assert.deepEqual(textAssignments(unset, template).cover, []);
  // Nor does a format without a cover: a cover saved for another format is not shown, so it places no text.
  assert.deepEqual(textAssignments(book('flap', undefined), { ...template, coverFormats: {} }).cover, []);
  assert.deepEqual(textAssignments(book('flap', undefined), { ...template, unknownChoice: true } as typeof template).cover, []);
});

test('ctx.book.texts lists cover placements after the pages\', and texts only the cover places after the book\'s', () => {
  const sequence = pageSequence(['spread'], template.format);
  const both = bookIndex(book('flap', 'flap'), template, sequence).texts!;
  assert.deepEqual(both.map(({ id, boxes }) => [id, boxes.map(({ spread, cover, part, pageNumbers }) => ({ spread, cover, part, pageNumbers }))]), [
    ['flap', [{ spread: 's1', cover: undefined, part: 1, pageNumbers: { left: 1, right: 2 } }, { spread: coverInstance, cover: true, part: 1, pageNumbers: {} }]],
  ]);
  const apart = bookIndex(book('flap', 'story'), template, sequence).texts!;
  assert.deepEqual(apart.map(({ id, title, meta, boxes }) => [id, title, meta, boxes.map(({ box }) => box)]), [
    ['story', 'story.md', {}, ['body']],
    ['flap', 'Summary.md', { title: 'Romsdalen', lang: 'de' }, ['frontFlap']],
  ]);
});

test('the cover layout draws a Markdown box that reads its text\'s position', () => {
  const input = book('flap', undefined);
  const sequence = pageSequence(['spread'], template.format);
  const cover = resolveCover({ interior: template.format, cover: jacket }, 2);
  assert.notEqual(cover.status, 'unavailable');
  if (cover.status === 'unavailable') return;
  seen = undefined;
  const html = renderToStaticMarkup(createElement(CoverSheet, { book: input, template: coverTemplate(template), cover: input.project.cover,
    geometry: cover.geometry, interiorPages: 2, index: bookIndex(input, template, sequence), positions: textAssignments(input, template).positions }));
  assert.match(html, /data-box="frontFlap" data-box-type="markdown"/);
  // Assigned in the layout's render, which TypeScript does not see run.
  const ctx = seen as CoverRenderContext | undefined;
  assert.equal(ctx?.boxes.frontFlap.text?.title, 'Summary.md');
  assert.equal(ctx?.boxes.frontFlap.text?.part, 1);
  assert.deepEqual(ctx?.book.texts.map(({ id }) => id), ['flap']);
});

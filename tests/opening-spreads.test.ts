import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mm, printFormat } from '../src/format';
import { p } from '../src/parameters';
import { projectSchema } from '../src/project';
import { chooseFormat, templateInfo, templateSchema } from '../src/template';

const render = () => null;
const pages = (ends: 'single-pages' | 'inside-covers') => printFormat({
  label: ends, trim: { width: mm(200), height: mm(200) }, bleed: mm(3), safe: mm(10), pageCount: { min: 2, max: 40, step: 2 }, ends,
});
const spreads = {
  title: { label: 'Title', span: 'page', sides: ['right'], render },
  story: { label: 'Story', parameters: { heading: p.string({ label: 'Heading', default: '', maxLength: 10 }) }, render },
  closing: { label: 'Closing', span: 'page', sides: ['left'], render },
};
const declare = (openingSpreads: unknown, formats: Record<string, unknown> = { single: pages('single-pages') }) =>
  templateSchema.safeParse({ id: 't', version: '1', contract: 1, formats, spreads, openingSpreads });
const messages = (result: ReturnType<typeof declare>) => result.success ? [] : result.error.issues.map(({ path, message }) => path.join('.') + ': ' + message);

test('opening spreads are optional, and valid ones reach templateInfo with their order and values', () => {
  assert.ok(declare(undefined).success);
  const result = declare([{ layout: 'title' }, { layout: 'story', params: { heading: 'Day one' } }, { layout: 'closing' }]);
  assert.ok(result.success, messages(result).join('\n'));
  const info = templateInfo(chooseFormat(result.data));
  assert.deepEqual(info.openingSpreads, [
    { layout: 'title', params: {} }, { layout: 'story', params: { heading: 'Day one' } }, { layout: 'closing', params: {} },
  ]);
  assert.deepEqual(templateInfo(chooseFormat(declare(undefined).data!)).openingSpreads, []);
});

test('opening spreads must name declared layouts and set their own parameters to allowed values', () => {
  assert.deepEqual(messages(declare([{ layout: 'cover' }])),
    ['openingSpreads.0.layout: Layout cover is not declared in spreads. Declared layouts: title, story, closing.']);
  assert.deepEqual(messages(declare([{ layout: 'story', params: { subtitle: 'x', heading: 'Far too long a heading' } }])), [
    'openingSpreads.0.params.subtitle: Layout story has no parameter subtitle.',
    'openingSpreads.0.params.heading: "Far too long a heading" is not an allowed value for Heading in layout story.',
  ]);
  assert.ok(!declare([{ layout: 'story', extra: true }]).success);
});

test('page layouts in opening spreads must sit at a book end every format allows, on a side they allow', () => {
  assert.deepEqual(messages(declare([{ layout: 'story' }, { layout: 'title' }])),
    ['openingSpreads.1.layout: Page layout title is not allowed at this book position.']);
  assert.deepEqual(messages(declare([{ layout: 'closing' }, { layout: 'story' }])),
    ['openingSpreads.0.layout: Page layout closing is not allowed at this book position.']);
  // A format without single pages at the ends rejects them anywhere.
  assert.deepEqual(messages(declare([{ layout: 'title' }, { layout: 'story' }], { single: pages('single-pages'), covers: pages('inside-covers') })),
    ['openingSpreads.0.layout: Page layout title is not allowed at this book position.']);
});

test('opening page pairs reject spread layouts, side restrictions, invalid parameters and end positions', () => {
  const declaration = (entry: unknown, format = pages('inside-covers')) => templateSchema.safeParse({ id: 'pages', version: '1', contract: 1, format,
    spreads: { spread: { label: 'Spread', render }, right: { label: 'Right', span: 'page', sides: ['right'], render } }, openingSpreads: [entry] });
  for (const entry of [{ pages: { left: { layout: 'spread' } } }, { pages: { left: { layout: 'right' } } },
    { pages: { right: { layout: 'missing' } } }, { pages: { right: { layout: 'right', params: { unknown: true } } } }, { pages: {} }]) {
    assert.equal(declaration(entry).success, false, JSON.stringify(entry));
  }
  assert.equal(declaration({ pages: { right: { layout: 'right' } } }, pages('single-pages')).success, false);
  assert.equal(declaration({ pages: { right: { layout: 'right' } } }, printFormat({ facingPages: false, label: 'Calendar',
    trim: { width: mm(100), height: mm(100) }, bleed: mm(3), safe: mm(5), pageCount: { min: 1, max: 20, step: 1 } }) as never).success, false);
});

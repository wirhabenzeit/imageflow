import assert from 'node:assert/strict';
import { test } from 'node:test';
import { declarationWarnings } from '../src/declaration-check';
import type { Schema } from '../src/declaration-check';
import { formatSchema, mm, pageSequence, printFormat, spanFits } from '../src/format';
import type { FacingFormat } from '../src/format';
import { projectSchema } from '../src/project';
import { chooseFormat, templateInfo, templateSchema } from '../src/template';

// #46: under ends: 'single-pages' the format requires the book to open on a single right page and close on a single
// left page, with full spreads between them.
const blurb = printFormat({ label: 'Blurb', trim: { width: mm(200), height: mm(200) }, bleed: mm(3), safe: mm(10),
  pageCount: { min: 2, max: 100, step: 2 } });
const saal = { ...blurb, label: 'Saal', structure: { ...blurb.structure, ends: 'inside-covers' as const } } satisfies FacingFormat;
// An end layout is a page layout that allows only its own side.
const layout = (side?: 'left' | 'right') => ({ label: side ?? 'Body', ...(side ? { span: 'page', sides: [side] } : {}), render: () => null });
const right = { span: 'page' as const, sides: ['right'] as const }, left = { span: 'page' as const, sides: ['left'] as const };
const declared = templateSchema.parse({ id: 'ends', version: '1', contract: 1, formats: { blurb, saal },
  spreads: { title: layout('right'), body: layout(), other: layout(), closing: layout('left') } });
const template = templateInfo(chooseFormat(declared, 'blurb'));
const ids = (spreads: { id: string }[] | undefined) => spreads?.map(({ id }) => id);

test("delivery: 'spreads' cannot have single end pages, and printFormat defaults its ends to inside covers", () => {
  const parsed = formatSchema.safeParse({ ...blurb, structure: { ...blurb.structure, delivery: 'spreads' } });
  assert.equal(parsed.success, false);
  assert.deepEqual(parsed.error!.issues.map(({ path }) => path.join('.')), ['structure.ends']);
  assert.match(parsed.error!.issues[0].message, /cannot open on a single right page/);
  const spreads = printFormat({ label: 'Lay-flat', trim: { width: mm(200), height: mm(200) }, bleed: mm(3), safe: mm(10),
    pageCount: { min: 2, max: 100, step: 2 }, delivery: 'spreads' });
  assert.equal(spreads.structure.ends, 'inside-covers');
  assert.ok(formatSchema.safeParse(spreads).success);
});

test('the page sequence requires a single right page first and a single left page last', () => {
  assert.deepEqual(pageSequence([right, 'spread', 'spread', left], blurb).issues, []);
  assert.deepEqual(pageSequence(['page', 'spread', 'spread', 'page'], blurb).issues, []);
  assert.deepEqual(pageSequence(['spread', 'spread', right, left], blurb).issues.slice(0, 1), [{ kind: 'end',
    text: 'Spread 1 is a full spread, but Blurb requires the book to open on a single right page. Switch it to a page layout that allows the right side.' }]);
  assert.deepEqual(pageSequence([right, 'spread', left, 'spread'], blurb).issues.filter(({ kind }) => kind === 'end'), [{ kind: 'end',
    text: 'Spread 4 is a full spread, but Blurb requires the book to close on a single left page. Switch it to a page layout that allows the left side.' }]);
  assert.deepEqual(pageSequence([right, right, left], blurb).issues.filter(({ kind }) => kind !== 'count'), [{ kind: 'layout',
    text: 'Spread 2 uses a single-page layout without being shown as pages. Choose a spread layout or split it into page layouts.' }]);
  // A page layout at an end must allow that end's side.
  assert.deepEqual(pageSequence([left, 'spread', left], blurb).issues, [{ kind: 'layout',
    text: 'Spread 1 requires a single right page, but this layout allows only the left side. Choose a page layout that allows right.' }]);
  assert.match(pageSequence([right], blurb).issues[0].text, /only its opening page, but Blurb requires it to close on a single left page/);
  // Inside covers take full spreads throughout.
  assert.deepEqual(pageSequence(['spread', 'spread'], saal).issues, []);
  // Without single ends, a page layout that is not shown as pages does not fit.
  assert.deepEqual(pageSequence([right, 'spread', 'spread'], saal).issues[0].kind, 'layout');
  assert.match(pageSequence([right, 'spread', 'spread'], saal).issues[0].text, /single-page layout without being shown as pages/);
  assert.equal(spanFits('page', saal), true);
  assert.equal(spanFits('spread', blurb), true);
});

const book = projectSchema.parse({ schemaVersion: 1, title: 'Ends', template: { id: 'ends', version: '1' },
  spreads: [['t', 'title'], ['a', 'body'], ['b', 'body'], ['c', 'closing']].map(([id, definition]) => ({ id, definition })) }).spreads;

test('declarations warn about a book end no page layout allows', () => {
  const warned = (spreads: Record<string, unknown>, format: unknown) =>
    declarationWarnings({ id: 'ends', version: '1', contract: 1, format, spreads }, templateSchema as unknown as Schema)
      .filter(({ code }) => code === 'declaration-ends-missing' || code === 'declaration-span-unused').map(({ code, path, details }) => [code, path, details.side]);
  assert.deepEqual(warned({ body: layout(), closing: layout('left') }, blurb), [['declaration-ends-missing', 'spreads', 'right']]);
  assert.deepEqual(warned({ title: layout('right'), body: layout() }, blurb), [['declaration-ends-missing', 'spreads', 'left']]);
  assert.deepEqual(warned({ title: layout('right'), body: layout(), closing: layout('left') }, blurb), []);
  // A page layout for either side serves both ends; inside covers require none.
  assert.deepEqual(warned({ page: { ...layout(), span: 'page' }, body: layout() }, blurb), []);
  assert.deepEqual(warned({ title: layout('right'), body: layout() }, saal), []);
  const [missing] = declarationWarnings({ id: 'ends', version: '1', contract: 1, format: blurb, spreads: { body: layout() } }, templateSchema as unknown as Schema)
    .filter(({ code }) => code === 'declaration-ends-missing');
  assert.match(missing.message, /open on a single right page, but no page layout allows the right side/);
  assert.match(missing.suggestion, /Add a page layout \(page\(\), or span: 'page'\) that allows the right side/);
});

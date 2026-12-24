import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mm, pageSequence, printFormat } from '../src/format';
import { layoutFootprint } from '../src/layouts';
import { projectSchema } from '../src/project';
import type { RenderProject } from '../src/project';
import { p } from '../src/parameters';
import { bookIndex, chooseFormat, pageTitles, SpreadError, templateSchema } from '../src/template';
import type { Template } from '../src/template';

const render = () => null;
const months = ['January', 'February', 'March', 'April'];

function titles(format: object, spreads: Record<string, object>, sheets: object[], failed?: (spread: string, error: unknown) => void) {
  const template: Template = chooseFormat(templateSchema.parse({ id: 'titles', version: '1', contract: 1, format,
    parameters: { first: p.number({ label: 'First month', default: 0, min: 0, max: 3 }) }, spreads }));
  const input: RenderProject = { project: projectSchema.parse({ title: 'Titles', schemaVersion: 2, template: { id: 'titles', version: '1' }, spreads: sheets }),
    photos: {}, files: {}, texts: {}, mode: 'edit', template: { script: '', assets: {} } };
  const sequence = pageSequence(input.project.spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format);
  return pageTitles(input, template, sequence, bookIndex(input, template, sequence), {}, failed);
}

// A wall calendar: no facing pages, each month page named after its place among the month pages.
const calendar = printFormat({ label: 'Calendar', trim: { width: mm(420), height: mm(297) }, facingPages: false,
  bleed: mm(3), safe: mm(5), pageCount: { min: 1, max: 36, step: 1 } });
type Context = { book: { anchors(id: string): { page: number }[] }; pageNumbers: { number?: number }; document: { first: number } };
const calendarLayouts = (title: (ctx: Context) => unknown) => ({
  cover: { label: 'Cover', render },
  month: { label: 'Month', anchors: () => [{ id: 'month' }], title, render },
});
const monthTitle = (ctx: Context) =>
  months[ctx.document.first + ctx.book.anchors('month').findIndex((anchor) => anchor.page === ctx.pageNumbers.number)];

test('a layout names its pages from where they are in the book', () => {
  const sheets = [{ id: 'cover', definition: 'cover' }, { id: 'a', definition: 'month' }, { id: 'b', definition: 'month' }, { id: 'c', definition: 'month' }];
  // A layout without `title` keeps its label: its sheet is left out.
  assert.deepEqual(titles(calendar, calendarLayouts(monthTitle), sheets), { a: 'January', b: 'February', c: 'March' });
  // Moving a page renames it.
  assert.deepEqual(titles(calendar, calendarLayouts(monthTitle), [sheets[0], sheets[3], sheets[1], sheets[2]]), { c: 'January', a: 'February', b: 'March' });
});

test('an empty title keeps the label, and an invalid one is an error of its layout', () => {
  const sheets = [{ id: 'a', definition: 'month' }];
  assert.deepEqual(titles(calendar, calendarLayouts(() => undefined), sheets), {});
  assert.deepEqual(titles(calendar, calendarLayouts(() => '  '), sheets), {});
  assert.throws(() => titles(calendar, calendarLayouts(() => 7), sheets),
    (error: unknown) => error instanceof SpreadError && error.spread === 'a' && /Month names its page with 7/.test(error.message));
  // Values JSON cannot show are still reported as the layout's error.
  const circular: Record<string, unknown> = {};
  circular.self = circular;
  for (const [value, shown] of [[10n, '10'], [circular, '[object Object]'], [Symbol('month'), 'Symbol(month)'], [() => 'May', '() =>']] as const) {
    assert.throws(() => titles(calendar, calendarLayouts(() => value), sheets),
      (error: unknown) => error instanceof SpreadError && error.message.includes('names its page with ' + shown));
  }
  assert.throws(() => titles(calendar, calendarLayouts(() => { throw new Error('no month'); }), sheets),
    (error: unknown) => error instanceof SpreadError && error.spread === 'a' && /Month could not name its page: no month/.test(error.message));
});

test('a caller that takes the errors gets the names of the other sheets', () => {
  const layouts = { month: { label: 'Month', parameters: { name: p.string({ label: 'Name', default: '' }) },
    title: ({ params }: { params: { name: string } }) => { if (params.name === 'bad') throw new Error('no month'); return params.name; }, render } };
  const errors: [string, string][] = [];
  const sheets = ['May', 'bad', 'June'].map((name) => ({ id: name.toLowerCase(), definition: 'month', params: { name } }));
  assert.deepEqual(titles(calendar, layouts, sheets, (spread, error) => errors.push([spread, (error as Error).message])), { may: 'May', june: 'June' });
  assert.deepEqual(errors, [['bad', 'Month could not name its page: no month']]);
});

test('a sheet shown as two pages joins its pages\' names, with labels for the others', () => {
  const book = printFormat({ label: 'Book', trim: { width: mm(100), height: mm(120) },
    bleed: mm(3), safe: mm(5), pageCount: { min: 2, max: 100, step: 2 }, ends: 'inside-covers' });
  const layouts = {
    full: { label: 'Full', render },
    named: { label: 'Named', span: 'page', parameters: { heading: p.string({ label: 'Heading', default: '' }) },
      title: ({ params, pageNumbers, side }: { params: { heading: string }; pageNumbers: object; side: string }) =>
        params.heading + ' ' + side + ' ' + JSON.stringify(pageNumbers), render },
    plain: { label: 'Plain', span: 'page', render },
  };
  assert.deepEqual(titles(book, layouts, [
    { id: 'one', definition: 'full', split: true, pages: { left: { definition: 'named', params: { heading: 'Day 1' } }, right: { definition: 'plain' } } },
    { id: 'two', definition: 'full', split: true, pages: { right: { definition: 'named', params: { heading: 'Day 2' } } } },
    { id: 'three', definition: 'full' },
  ]), { one: 'Day 1 left {"left":1} / Plain', two: 'Blank page / Day 2 right {"right":4}' });
});

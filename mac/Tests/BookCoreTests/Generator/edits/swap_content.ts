import { History } from './cases';
import type { MakeCases } from './cases';
import { shown } from './operations';

export const swap_content: MakeCases = (cases, amounts) => {
  const op = 'swap_content', project = cases.open().book.project, first = project.spreads[0].id, a = { spread: 'a', box: 'b' };
  for (const operation of [{ op }, { op, from: a }, { op, from: 5, to: a }, { op, from: { ...a, more: 1 }, to: a }, { op, from: { spread: 'a', box: 'b b' }, to: a }, { op, from: { cover: true, box: 'b' }, to: { box: 'b' } }]) cases.add('malformed', [operation]);
  for (const [from, to] of [[{ spread: first, box: 'hero' }, { spread: 'none', box: 'hero' }], [{ spread: first, box: 'hero' }, { cover: true, box: 'hero' }], [{ spread: first, box: 'herp' }, { spread: first, box: 'hero' }]]) cases.add('target', [{ op, from, to }]);
  // The key of an item with a letter too many: the ones like it are named.
  for (const spread of project.spreads) for (const [page, state] of shown(spread)) for (const [set, items] of Object.entries<string[]>(state.sets ?? {}).slice(0, 1)) {
    const at = { spread: spread.id, ...(page ? { page } : {}) };
    cases.add('mistyped item', [{ op, from: { ...at, box: items[0] + 'x' }, to: { ...at, box: items[0] } }]);
    cases.add('set', [{ op, from: { ...at, box: items[0] }, to: { ...at, box: set } }]);
  }
  // Boxes that hold what their layout does not show there, and sources the book does not list (books.ts).
  const box = (spread: string, box: string) => ({ spread, box });
  if (cases.book.name === 'everything') for (const [from, to] of [[box('odd', 'hero'), box('every', 'hero')], [box('every', 'hero'), box('odd', 'hero')], [box('odd', 'body'), box('every', 'body')], [box('every', 'body'), box('odd', 'body')],
    [box('unlisted', 'hero'), box('every', 'hero')], [box('every', 'hero'), box('unlisted', 'hero')], [box('unlisted', 'body'), box('every', 'body')], [box('every', 'body'), box('unlisted', 'body')]]) cases.add('stored content', [{ op, from, to }]);
  for (let n = 0; n < amounts.swaps; n++) {
    const history = new History(cases.open());
    for (let i = 0; i < 20; i++) if (i % 7 === 6) history.undo(); else history.apply([cases.pick.swap(history.session.book.project)]);
    cases.addSteps('swaps', history.steps);
  }
};

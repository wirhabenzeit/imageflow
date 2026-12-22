import type { MakeCases } from './cases';
import { applying, isVariant, setAt, setsOf, sheet, stored, withSet } from './boxes';

export const move_set_item: MakeCases = (cases) => {
  const op = 'move_set_item', { project } = cases.open().book, name = cases.book.name, move = (address: object, item: unknown, before: unknown) => ({ op, ...address, item, before });
  if (name === 'starter') for (const operation of [{ op, spread: 'a', box: 'b', item: 'a' }, move({ spread: 'a', box: 'b' }, 'a', 5), move({ spread: 'a', box: 'b' }, 'a', 'a b'), move({ spread: 'a', box: 'b' }, null, null), move({ cover: true, box: 'b' }, 'a', null)]) cases.add('malformed', [operation]);
  const keys = ['a', 'b', 'c'].map((letter) => 'days-' + letter.repeat(8)), [a, b, c] = keys, { address, step } = withSet(cases, keys, cases.book.template.spreads.dayByDay && 'dayByDay');
  // Every place for every item, the one it has included; each from the same order.
  const all = keys.flatMap((item, at) => [...keys, null].filter((before) => before !== item).map((before) => ({ operation: move(address, item, before), stays: (before ?? undefined) === keys[at + 1] })));
  for (const some of name === 'starter' ? [all.slice(0, 5), all.slice(5)] : [cases.random.some(all, 3)]) cases.addSteps('move', [step, ...some.flatMap(({ operation, stays }) => [applying(operation), ...(stays ? [] : name === 'starter' ? ['undo' as const] : ['undo' as const, 'redo' as const, 'undo' as const])])]);
  if (!isVariant(cases.book)) cases.addSteps('move', [step, applying(move(address, a, null), move(address, c, b)), applying(move(address, a, null)), 'undo', 'redo']);
  cases.addSteps('refused', [step, applying(move(address, a, null), move(address, b, b)), applying(move(address, 'days-aaaaaaax', null)), applying(move(address, a, 'days-ccccccc')), applying(move({ ...address, box: 'nights' }, a, c))]);
  if (name === 'starter') cases.addSteps('layout gone', [withSet(cases, keys, 'dropped').step, applying(move(address, a, null)), applying(move({ ...address, box: 'nights' }, a, null)), 'undo', 'redo']);
  if (name !== 'everything') return;
  for (const set of setsOf(project, cases.book.template).filter(({ items }) => items.length > 1)) cases.add('stored content', [move(setAt(set), set.items.at(-1)!, set.items[0])], 'undo');
  cases.add('refused', [move({ spread: 'every', box: 'hero' }, 'a', null)]);
  cases.add('refused', [move({ spread: 'half', page: 'left', box: 'strip' }, 'a', null)]);
  const [first] = sheet(project, 'pages').pages.right.sets.days;
  cases.addSteps('blank page', [stored((project) => { delete sheet(project, 'pages').pages.right.definition; }), applying(move({ spread: 'pages', page: 'right', box: 'days' }, first, null)), 'undo']);
};

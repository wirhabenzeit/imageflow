import type { MakeCases } from './cases';

export const move_spread: MakeCases = (cases) => {
  const op = 'move_spread', project = cases.open().book.project, ids = project.spreads.map(({ id }) => id), first = ids[0];
  for (const operation of [{ op }, { op, spread: 'a' }, { op, spread: 5, after: null }, { op, spread: 'a b', after: null }, { op, spread: '$', after: null }, { op, spread: 'a', after: null, extra: 1 },
    { op, spread: 'a', after: null, extra: 1, more: 2 }, { op, spread: 5, after: null, extra: 1 }, { op, spread: 'a'.repeat(300), after: null },
    { op, spread: 'no_such_spread', after: null }, { op, spread: first, after: 'no_such_spread' }, { op, spread: '$ref', after: null }, { op, spread: first, after: '$ref' }]) cases.add('refused', [operation]);
  for (const operation of cases.pick.moves(project)) cases.add('move', [operation]);
  // Spreads from the end put between others: the ones that got other page numbers lie in several runs, of which four are named.
  for (const count of [2, 4, 5, 6]) if (ids.length > 3 * count + 2) cases.add('several', Array.from({ length: count }, (_, n) => ({ op, spread: ids[ids.length - 2 - n], after: ids[1 + 2 * n] })), 'undo');
};

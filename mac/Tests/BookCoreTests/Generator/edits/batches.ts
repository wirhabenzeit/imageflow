// Batches that are no list of operations, and what holds for a batch whatever the commands in it.
import type { MakeCases } from './cases';

export const batches: MakeCases = (cases) => {
  const spread = cases.open().book.project.spreads[0].id, move = { op: 'move_spread', spread, after: null };
  for (const operations of ['x', [], {}, null, [{}], [5], [null], [[]], [{ op: 'nope' }], [{ op: 5 }], JSON.parse('[{"op":"move_spread","spread":"a","after":null,"__proto__":1}]'),
    Array.from({ length: 101 }, () => move), [move, { ...move, spread: 5 }], [move, { op: 'switch_layout' }]]) cases.addRaw('malformed', operations);
};

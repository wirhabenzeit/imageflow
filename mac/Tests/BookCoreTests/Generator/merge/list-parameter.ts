// List parameters merge by item.
import type { MakeMerges } from './cases';
import type { Json } from '../shared';

export const listParameter: MakeMerges = (cases) => {
  const { add, edits: { list } } = cases;
  const items = [{ id: 'a', n: 1, s: 'x' }, { id: 'b', n: 1 }, { id: 'c', n: 1 }, { id: 'd', n: 1 }], [la, lb, lc, ld] = items;
  for (const [label, x, y] of [['fields', [{ ...la, n: 2 }, lb, lc, ld], [{ ...la, s: 'y' }, lb, lc, ld]], ['field', [{ ...la, n: 2 }, lb, lc, ld], [{ ...la, n: 3 }, lb, lc, ld]], ['delete-edit', [lb, lc, ld], [{ ...la, n: 3 }, lb, lc, ld]], ['orders', [lb, la, lc, ld], [la, lb, ld, lc]], ['order-conflict', [lb, lc, la, ld], [lb, lc, ld, la]], ['adds', [la, { id: 'x', n: 1 }, lb, lc, ld], [la, { id: 'y', n: 1 }, lb, lc, ld]], ['delete-and-move', [la, lc, ld], [ld, la, lb, lc]], ['no-longer-a-list', [la], []], ['without-ids', [{ n: 1 }], [{ n: 2 }]]] as [string, Json[], Json[]][]) add(label, [list(...x)], [list(...y)], [list(...items)]);
  add('added-on-both', [list(la, lb)], [list(lb, { ...lc, n: 4 })]);
};

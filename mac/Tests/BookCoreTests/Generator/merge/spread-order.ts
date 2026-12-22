// Order of the spreads.
import type { MakeMerges } from './cases';

export const spreadOrder: MakeMerges = (cases) => {
  const { add, edits: { ids, cmd, raw, param, move, remove, insert }, random: { shuffle } } = cases;
  for (let i = 0; i < 3; i++) {
    const [a, b, c, d, e] = i === 0 ? ids : shuffle(ids);
    add('different-moves', [move(a, c)], [move(d, b)]);
    add('same-spread', [move(a, c)], [move(a, d)]);
    add('move-and-remove', [move(a, c)], [remove(a)]);
    add('move-and-remove-anchor', [move(a, c)], [remove(c)]);
    add('insert-and-move-neighbour', [insert('merge_new', b)], [move(b, d)]);
    add('insert-and-remove-neighbour', [insert('merge_new', b)], [remove(b)]);
    add('insert-on-both', [insert('merge_new', b), insert('merge_new2', 'merge_new')], [insert('merge_other', b)]);
    add('remove-and-edit', [remove(a)], [param(a, 'merge_a', 1)]);
    add('many-moves', [move(a, null), move(b, e), move(c, d)], [move(e, a), move(b, null), remove(d)]);
  }
  add('same-move', [move(ids[0], ids[2])], [move(ids[0], ids[2])]);
  add('reversed', [raw((p) => { p.spreads.reverse(); })], [move(ids[0], ids[2]), insert('merge_new', ids[1])]);
  add('same-id-added', [insert('merge_new', ids[0])], [insert('merge_new', ids[2]), param('merge_new', 'merge_a', 'other')]);
  add('commands', [cmd({ op: 'move_spread', spread: ids[1], after: ids[3] })], [cmd({ op: 'remove_spread', spread: ids[2] })]);
};

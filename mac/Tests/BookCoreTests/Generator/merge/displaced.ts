// Content set aside.
import type { MakeMerges } from './cases';

export const displaced: MakeMerges = (cases) => {
  const { add, edits: { ids, param, aside } } = cases;
  add('add-on-both', [aside('x', 'y')], [aside('x', 'z')], [aside('x')]); add('remove-and-add', [aside()], [aside('x', 'z', 'z')], [aside('x')]); add('twice', [aside('x', 'x')], [aside('x', 'x', 'x')], [aside('x')]);

  add('one-side-more', [aside('x', 'y')], [], [aside('x')]); add('one-side-none', [aside()], [], [aside('x')]); add('one-side-first', [aside('x')], [param(ids[0], 'merge_a', 1)]); add('both-alike', [aside('x', 'y')], [aside('x', 'y'), param(ids[0], 'merge_a', 1)], [aside('x')]);
};

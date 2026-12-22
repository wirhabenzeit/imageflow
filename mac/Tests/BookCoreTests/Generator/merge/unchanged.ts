// One side unchanged, and both alike.
import type { MakeMerges } from './cases';

export const unchanged: MakeMerges = (cases) => {
  const { add, edits: { ids, p0, text, param, move, photo, field } } = cases;
  const several = [field('title', 'New'), param(ids[1], 'merge_a', 1), move(ids[0], ids[1]), photo(p0, { title: 'T' }), text('Changed.\n')];
  add('one-side', several, []); add('neither', [], []); add('both-alike', several, several);
};

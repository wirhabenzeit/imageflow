import type { MakeCases } from './cases';

export const switch_layout: MakeCases = (cases, amounts) => {
  const op = 'switch_layout', book = cases.open().book, a = { op, spread: 'a', definition: 'photo' };
  for (const operation of [{ op }, { op, definition: 'photo' }, { ...a, cover: true }, { op, cover: true, definition: 'photo', page: 'left' }, { ...a, page: 'middle' }, { ...a, definition: 5 }, { ...a, cover: false }, { ...a, definition: '' }]) cases.add('malformed', [operation]);
  for (const { op: operation, refused } of cases.pick.switches(book, amounts.switches)) cases.add(refused ? 'refused' : 'switch', [operation], 'undo');
  if (cases.book.name !== 'everything') return;

  // To pages and back to a spread. `every` has an element with a value of its own, which goes along; `clash` holds items
  // of the same keys in its three states, of which some get a new one; a side of `half` is blank.
  const to = (spread: string, definition: string, page?: 'left' | 'right') => [{ op, spread, ...(page ? { page } : {}), definition }];
  for (const [spread, one, whole] of [['every', 'everything', 'everythingSpread'], ['clash', 'dayByDayPage', 'dayByDay'], ['half', 'everything', 'everythingSpread'], ['pages', 'dayByDayPage', 'dayByDay']]) for (const page of ['left', 'right'] as const) {
    const other = page === 'left' ? 'right' : 'left';
    cases.add('to pages and back', to(spread, one, page), to(spread, one, other), to(spread, whole), 'undo', 'undo', 'redo', to(spread, 'photo', other), to(spread, whole), to(spread, 'panorama'), 'undo');
  }
};

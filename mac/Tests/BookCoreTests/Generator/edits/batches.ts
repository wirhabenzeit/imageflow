// Batches that are no list of operations, and what holds for a batch whatever the commands in it.
import type { MakeCases } from './cases';
import { layoutsOf } from './inserts';

export const batches: MakeCases = (cases) => {
  const spread = cases.open().book.project.spreads[0].id, move = { op: 'move_spread', spread, after: null };
  for (const operations of ['x', [], {}, null, [{}], [5], [null], [[]], [{ op: 'nope' }], [{ op: 5 }], JSON.parse('[{"op":"move_spread","spread":"a","after":null,"__proto__":1}]'),
    Array.from({ length: 101 }, () => move), [move, { ...move, spread: 5 }], [move, { op: 'switch_layout' }]]) cases.addRaw('malformed', operations);

  // The number of operations is looked at before the operations.
  const many = Array.from({ length: 100 }, () => move);
  for (const operations of [[...many, 5], [{ op: 'nope' }, ...many], [...many, { ...move, spread: 5 }]]) cases.addRaw('too many and malformed', operations);

  // Names for new spreads, which later operations use wherever a spread is named.
  const ids = cases.open().book.project.spreads.map(({ id }) => id), layouts = layoutsOf(cases.book.template).fitting, [one, other] = [layouts[0].id, layouts.at(-1).id];
  const insert = (ref: string, after: string | null = ids[0]) => ({ op: 'insert_spread', definition: one, after, ref }), key = Object.keys(layouts[0].parameters)[0], box = Object.keys(layouts[0].boxes)[0];
  cases.add('reference', [insert('a'), insert('b', '$a'), { op: 'move_spread', spread: '$a', after: '$b' }, { op: 'switch_layout', spread: '$b', definition: other }], 'undo', 'redo');
  if (key) cases.add('reference', [insert('a'), { op: 'set_parameter', scope: 'spread', spread: '$a', key, value: layouts[0].parameters[key].default }], 'undo', 'redo');
  if (box) cases.add('reference', [insert('a'), insert('b'), { op: 'swap_content', from: { spread: '$a', box }, to: { spread: '$b', box } }], 'undo', 'redo');
  cases.add('reference', [insert('constructor'), { op: 'move_spread', spread: '$constructor', after: ids[1] }], 'undo');
  // A name belongs to one spread and to one batch.
  cases.add('refused reference', [insert('a'), insert('a')]);
  cases.add('refused reference', [insert('a'), { op: 'remove_spread', spread: '$a' }, insert('a')]);
  cases.add('refused reference', [{ op: 'move_spread', spread: '$a', after: null }, insert('a')]);
  cases.add('refused reference', [insert('a')], [{ op: 'remove_spread', spread: '$a' }]);
  cases.add('refused reference', [insert('a'), { op: 'move_spread', spread: '$A', after: null }]);
  cases.add('refused reference', [insert('a'), { op: 'move_spread', spread: '$toString', after: null }]);
  // All or nothing: whatever came before the operation that is refused, the book and its history stay as they were.
  const changes = [{ op: 'set_title', title: 'Never seen' }, { op: 'select_format', format: Object.keys(cases.book.template.formats).at(-1) }, insert('a'), { op: 'remove_spread', spread: ids[1] }];
  for (let n = 1; n <= changes.length; n++) cases.add('refused at the end', [{ op: 'set_title', title: 'Before' }], 'undo', [...changes.slice(0, n), { op: 'remove_spread', spread: 'no_such_spread' }], 'redo', 'undo');
  cases.add('the most there may be', Array.from({ length: 100 }, (_, n) => ({ op: 'set_title', title: 'Title ' + n })), 'undo', 'redo');
};

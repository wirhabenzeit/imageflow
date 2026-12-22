import type { MakeCases } from './cases';
import { back, dropIdleSteps, history, refusals, someLists, three } from './lists';

export const move_list_item: MakeCases = (cases) => {
  const { book, random } = cases, project = cases.open().book.project, op = 'move_list_item';
  refusals(cases, op, { id: 'start', after: null });
  for (const { before, list: { at, param, items }, more } of someLists(cases)) {
    const move = (id: string, after: string | null) => ({ op, ...at, id, after }), start = [...before, { op: 'set_parameter', ...at, value: three(random, param, project) }];
    if (items.length > 1) cases.add('item', [...before, move(items[0].id, items.at(-1).id)], ...back(more));
    if (more || !items.length) cases.add('after a set', [...start, move('a', 'b')], ...back(more));
    if (!more) continue;
    // Where it is already: nothing happens to a saved list, but a default is saved.
    if (items.length) cases.add('same place', [...before, move(items[0].id, null)], 'undo');
    cases.add('after a set', [...start, move('c', null), move('a', 'b')], 'undo');
    cases.add('same place', [...start, move('b', 'a')], 'undo');
    cases.add('refused', [...start, move('a', 'a')]);
    cases.add('refused', [...start, move('no_item', 'no_item')]);
    cases.add('refused', [...start, move('a', 'no_item')]);
  }
  if (book.name === 'lists') {
    const move = (id: unknown, after: unknown) => ({ op, scope: 'document', key: 'stops', id, after });
    for (const operation of [move('one', undefined), move('one', 5), move('one', ''), move(null, null), move(undefined, 'one'), { ...move('one', null), before: 'two' }]) cases.add('malformed', [operation]);
    cases.add('there and back', [move('one', 'two')], [move('two', 'one')], 'undo', 'undo', 'redo', 'redo');
  }
  history(cases, [op, 'insert_list_item', 'update_list_item', 'remove_list_item', 'reset_parameter']);
  dropIdleSteps(cases);
};

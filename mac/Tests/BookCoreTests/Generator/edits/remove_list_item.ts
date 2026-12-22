import type { MakeCases } from './cases';
import { back, dropIdleSteps, history, refusals, someLists, three } from './lists';

export const remove_list_item: MakeCases = (cases) => {
  const { book, random } = cases, project = cases.open().book.project, op = 'remove_list_item';
  refusals(cases, op, { id: 'start' });
  for (const { before, list: { at, param, items }, more } of someLists(cases)) {
    const remove = (id: string) => ({ op, ...at, id }), start = [...before, { op: 'set_parameter', ...at, value: three(random, param, project) }];
    if (items.length) cases.add('item', [...before, remove(random.pick(items).id)], ...back(more));
    if (more || !items.length) cases.add('after a set', [...start, remove('c'), remove('a')], ...back(more));
    if (!more) continue;
    // In a batch of its own, where `$a` is no longer known.
    cases.add('after a set', start, [remove('b')], 'undo');
    // The last one leaves an empty list saved, where the list may be empty.
    cases.add('all', [...start, remove('a'), remove('c'), remove('b')], 'undo');
    cases.add('refused', [...start, remove('no_item')]);
    cases.add('refused', [...start, remove('a'), remove('a')]);
  }
  if (book.name === 'lists') {
    const remove = (id: unknown) => ({ op, scope: 'document', key: 'stops', id });
    for (const operation of [remove(undefined), remove(null), remove(5), remove(''), remove('bad id'), remove('toString'), { ...remove('one'), item: {} }]) cases.add('malformed', [operation]);
    cases.add('there and back', [remove('two'), { op: 'insert_list_item', scope: 'document', key: 'stops', item: { id: 'two', name: 'Stop two', km: 1 } }], 'undo');
  }
  history(cases, [op, 'insert_list_item']);
  dropIdleSteps(cases);
};

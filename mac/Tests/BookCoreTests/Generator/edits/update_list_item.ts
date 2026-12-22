import type { MakeCases } from './cases';
import { back, dropIdleSteps, fields, history, refusals, someLists, three } from './lists';

export const update_list_item: MakeCases = (cases) => {
  const { book, random } = cases, project = cases.open().book.project, op = 'update_list_item';
  refusals(cases, op, { id: 'start', values: {} });
  for (const { before, list: { at, param, items }, more } of someLists(cases)) {
    const update = (id: string, values: unknown = fields(random, param, project)) => ({ op, ...at, id, values });
    // The items there are, or the default's, which are then saved with all their fields.
    if (items.length) {
      cases.add('item', [...before, update(random.pick(items).id)], ...back(more));
      cases.add('no values', [...before, update(items[0].id, {})], 'undo');
    }
    const value = three(random, param, project), start = [...before, { op: 'set_parameter', ...at, value }], { id, ...same } = value[2];
    if (more || !items.length) cases.add('after a set', [...start, update('b'), update('a')], ...back(more));
    if (!more) continue;
    cases.add('the same', [...start, update(id, same)], 'undo');
    cases.add('refused', [...start, update('no_item')]);
    cases.add('refused', [...start, update('a', { id: 'a' })]);
    cases.add('refused', [...start, update('no_item', { id: 'z', undeclared: 1 })]);
    cases.add('refused', [...start, update('a', { undeclared: 1 })]);
  }
  if (book.name === 'lists') {
    const update = (values: unknown, id: unknown = 'two') => ({ op, scope: 'document', key: 'stops', id, values });
    for (const operation of [update(undefined), update(null), update({ name: [1] }), update({ 'bad key': 1 }), update({}, 5), update({}, 'bad id'), update({}, null), { ...update({}), after: null }]) cases.add('malformed', [operation]);
    // New fields follow those the item has, but for one that looks like a number.
    for (const values of ['{"seen":false,"name":"x"}', '{"7":"y"}', '{"km":1}', '{"km":-0}', '{"__proto__":5}', '{"name":"e\u0301"}', '{"track":"upper"}']) cases.add('fields', [update(JSON.parse(values))], 'undo', 'redo');
    cases.add('fields', [update({ km: 0 }, 'one')], 'undo');
    cases.add('fields', [update({ km: -0 }, 'one')], 'undo');
    for (const values of [{ km: -1 }, { name: 'x'.repeat(13) }, { track: 'table' }, { track: 'no_such_file' }, { seen: 1, km: 'x', name: 2, 7: 3 }]) cases.add('refused value', [update(values)]);
  }
  history(cases, [op, 'insert_list_item']);
  dropIdleSteps(cases);
};

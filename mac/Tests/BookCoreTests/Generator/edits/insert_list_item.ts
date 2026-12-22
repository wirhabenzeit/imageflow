import type { MakeCases } from './cases';
import { back, dropIdleSteps, fields, history, refusals, someLists, three } from './lists';

export const insert_list_item: MakeCases = (cases) => {
  const { book, random } = cases, project = cases.open().book.project, op = 'insert_list_item';
  refusals(cases, op, { item: {} });
  for (const { before, list: { at, param, items }, more } of someLists(cases)) {
    const item = () => fields(random, param, project), ids = items.map(({ id }) => id), insert = (item: unknown, after?: unknown) => ({ op, ...at, item, ...(after !== undefined ? { after } : {}) });
    cases.add('item', [...before, insert(item())], ...back(more));
    if (!more) continue;
    cases.add('item', [...before, insert({ ...item(), id: 'new' }, null)], 'undo');
    if (ids.length) cases.add('item', [...before, insert({ id: 'new', ...item() }, ids[0])], ...back(more));
    cases.add('several', [...before, { op: 'set_parameter', ...at, value: three(random, param, project).slice(0, 1) }, insert({ id: 'n1' }), insert({ id: 'n2' }, 'n1'), insert({ id: 'n3' }, null)], 'undo');
    cases.add('refused', [...before, insert(item(), 'no_item')]);
    cases.add('refused', [...before, insert({ id: 'new' }, 'new')]);
    cases.add('refused', [...before, insert({ id: 'new' }), insert({ id: 'new' })]);
    cases.add('refused', [...before, insert({ undeclared: 1 })]);
    if (param.max) cases.add('one too many', [...before, { op: 'set_parameter', ...at, value: Array.from({ length: param.max }, (_, n) => ({ id: 'i' + n })) }, insert({})]);
  }
  if (book.name === 'lists') {
    const insert = (item: unknown, more = {}) => ({ op, scope: 'document', key: 'stops', item, ...more });
    for (const item of [undefined, null, [], 'x', { name: null }, { name: ['x'] }, { name: {} }, { 'bad key': 1 }, { constructor: 1 }]) cases.add('malformed', [insert(item)]);
    for (const after of [5, '', 'bad id', true]) cases.add('malformed', [insert({}, { after })]);
    // An ID that is no text, or no identifier.
    for (const id of [5, 1.50, 1e21, -0, true, false, 'one', '', 'bad id', 'ö', 'valueOf', 'x'.repeat(300)]) cases.add('id', [insert({ id })]);
    // JavaScript puts a key that looks like a number first, and zod leaves out `__proto__`, whatever it holds.
    for (const item of ['{"name":"x","7":"y"}', '{"7":"y","km":1,"id":"own","name":"x"}', '{"name":"x","__proto__":[1]}', '{"km":-0}', '{"km":1.50}']) cases.add('fields', [insert(JSON.parse(item))], 'undo', 'redo');
    for (const item of [{ km: -1 }, { km: '1' }, { name: 'x'.repeat(13) }, { seen: 'yes' }, { km: -1, name: 5, seen: 0, track: 'bad id' }]) cases.add('refused value', [insert(item)]);
    // A file has to be one the book lists, and of a kind the field takes.
    for (const track of ['', 'kvaenan', 'upper', 'linked', 'table', 'no_such_file']) cases.add('file', [insert({ id: 'f', track })], 'undo');
  }
  history(cases, [op, 'remove_list_item']);
  dropIdleSteps(cases);
};

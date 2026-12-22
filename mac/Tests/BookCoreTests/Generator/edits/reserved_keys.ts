// A template may give a parameter, a box, an element or the field of a list item the name `prototype`: the commands take
// it, but a book that holds it as a key is not saved (`reservedKeyPath` of src/project.ts). What counts is the book the
// whole batch ends with.
import { clone, pretty } from '../shared';
import type { Book } from '../shared';
import { History } from './cases';
import type { MakeCases } from './cases';
import { dropIdleSteps } from './lists';
import type { Op } from './operations';

const name = 'prototype';
export function reservedBook(starter: Book): Book {
  const template = clone(starter.template), project = JSON.parse(starter.project), string = (label: string) => ({ type: 'string', label, default: '' });
  const parameters = { plain: string('Plain'), [name]: string('Reserved'), list: { type: 'list', label: 'List', default: [], item: { note: string('Note'), [name]: string('Reserved') } },
    // Its item gets every field with the first change.
    filled: { type: 'list', label: 'Filled', default: [{ id: 'a' }, { id: 'b' }], item: { [name]: string('Reserved') } } };
  const box = { type: 'photo', label: 'Photo', parameters }, element = { label: 'Element', parameters }, layout = { parameters, boxes: { hero: box, [name]: box }, elements: { chart: element, [name]: element } };
  Object.assign(template, { parameters, spreads: { wide: { label: 'Wide', span: 'spread', ...layout }, page: { label: 'Page', span: 'page', ...layout } }, coverLayouts: { wrap: { label: 'Wrap', ...layout } }, layoutFamilies: {}, openingSpreads: [] });
  const state = (definition: string) => ({ definition, params: {}, boxes: {}, elements: {} });
  Object.assign(project, { bookId: '33333333-2222-4333-8444-555555555555', params: {}, texts: {}, files: {},
    spreads: [{ id: 'one', ...state('wide') }, { id: 'two', ...state('wide'), split: true, pages: { left: state('page'), right: state('page') } }, { id: 'three', ...state('wide') }] });
  delete project.cover;
  return { name: 'reserved', project: pretty(project), photos: pretty(Object.fromEntries(Object.entries(JSON.parse(starter.photos)).slice(0, 2))), template };
}

export const reserved_keys: MakeCases = (cases) => {
  const places: Op[] = [{ scope: 'document' }, { scope: 'spread', spread: 'three' }, { scope: 'spread', spread: 'two', page: 'right' }, { scope: 'cover' },
    ...['box', 'element'].flatMap((scope) => [{ spread: 'one' }, { spread: 'two', page: 'left' }, { cover: true }].map((at) => ({ scope, owner: 'hero', ...at, ...(scope === 'element' ? { owner: 'chart' } : {}) })))];
  const set = (at: Op, key: string, value: unknown = 'x'): Op => ({ op: 'set_parameter', ...at, key, value }), reset = (at: Op, key: string): Op => ({ op: 'reset_parameter', ...at, key });
  const insert = (at: Op, item: Op, key = 'list'): Op => ({ op: 'insert_list_item', ...at, key, item });
  for (const at of places) {
    cases.add('key', [set(at, name)]);
    cases.add('key taken away', [set(at, name), set(at, 'plain'), reset(at, name)], 'undo', 'redo');
    cases.add('field', [insert(at, { id: 'a', note: 'n' }), insert(at, { id: 'b', [name]: 'x' })]);
    cases.add('field taken away', [insert(at, { id: 'a', [name]: 'x' }), set(at, 'plain'), reset(at, 'list')], 'undo', 'redo');
  }
  // A box or element of that name, also with an ordinary key, and when only an empty entry of the box is left.
  for (const scope of ['box', 'element']) for (const at of [{ spread: 'one' }, { spread: 'two', page: 'left' }, { cover: true }]) {
    const owner = { scope, owner: name, ...at };
    cases.add('owner', [set(owner, 'plain')]);
    cases.add('owner reset', [set(owner, 'plain'), reset(owner, 'plain')]);
  }
  const root = places[0], one = places[1];
  cases.add('item', [set(root, 'list', [{ id: 'a' }, { id: 'b', [name]: 'x' }])]);
  cases.add('item', [set(root, 'list', [{ id: 'a' }, { id: 'b' }]), { op: 'update_list_item', ...root, key: 'list', id: 'b', values: { [name]: 'x' } }]);
  cases.add('item removed', [insert(root, { id: 'a' }), insert(root, { id: 'b', [name]: 'x' }), { op: 'remove_list_item', ...root, key: 'list', id: 'b' }], 'undo', 'redo');
  cases.add('default', [{ op: 'move_list_item', ...root, key: 'filled', id: 'a', after: 'b' }]);
  // New spreads: the place is that in the book the batch ends with, and one that is removed again does not count.
  const spread = (more: Op): Op => ({ op: 'insert_spread', definition: 'wide', ref: 'new', after: 'one', ...more });
  cases.add('new spread', [spread({ params: { [name]: 'x' } })]);
  cases.add('new spread', [spread({ boxes: { [name]: { params: {} } } }), { op: 'move_spread', spread: '$new', after: 'two' }]);
  cases.add('new spread', [spread({ elements: { chart: { params: { list: [{ id: 'a', [name]: 'x' }] } } } })]);
  cases.add('new spread removed', [spread({ params: { [name]: 'x' } }), { op: 'remove_spread', spread: '$new' }, set(root, 'plain')], 'undo', 'redo');
  cases.add('spread moved', [set({ scope: 'spread', spread: 'two', page: 'right' }, name), { ...spread({}), after: 'two' }, { op: 'move_spread', spread: 'two', after: '$new' }]);
  // The first in the file is named: parameters, spreads in order, then the cover, unless the book has saved one.
  const cover = { scope: 'cover' }, first = { scope: 'spread', spread: 'one' };
  cases.add('several', [set(cover, name), set(one, name), set(first, name), set(root, name)]);
  cases.add('several', [set(cover, name), set(one, name), set(first, name)]);
  cases.add('several', [set(cover, name), set(one, name)]);
  cases.add('several', [set(cover, 'plain')], [set(one, name), set(cover, name)], 'undo', 'redo');
  // An operation that is refused comes first, wherever it stands.
  cases.add('refused operation', [set(root, name), { op: 'remove_spread', spread: 'no_such_spread' }]);
  // A refused batch is no step.
  const history = new History(cases.open());
  history.apply([set(root, 'plain', '1')]);
  history.apply([set(root, name)]);
  history.undo();
  history.apply([set(one, name)]);
  history.redo();
  history.apply([set(root, name), reset(root, name)]);
  history.undo();
  cases.addSteps('history', history.steps);
  dropIdleSteps(cases);
};

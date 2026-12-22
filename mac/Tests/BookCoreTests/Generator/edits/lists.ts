// What the cases of `reset_parameter` and of the four commands for single list items share: a book full of lists, the
// places a parameter can be saved in, and items for a list.
import type { Project } from '../../../../../src/project';
import { withDefaultCover } from '../../../../../src/default-cover';
import { clone, pretty } from '../shared';
import type { Book, Json, Random } from '../shared';
import { History, run } from './cases';
import type { Cases } from './cases';
import { isRefusal } from '../session';
import { layoutsOf } from './inserts';
import { shown } from './operations';
import type { Op } from './operations';
import { validValues } from './values';

/** A small book for these five commands alone. The samples have lists on one element, and none has a default; here there is
 * one in every scope, with defaults, with fields a JavaScript object reorders, and saved lists the template no longer allows. */
export function listBook(starter: Book): Book {
  const project = JSON.parse(starter.project), template = clone(starter.template), photos = Object.keys(JSON.parse(starter.photos)), text = Object.keys(project.texts)[0];
  const string = (label: string, more = {}) => ({ type: 'string', label, default: '', ...more });
  // The default items lack fields, which the first change of an item fills in, and name them in another order.
  const stops = { type: 'list', label: 'Stops', min: 1, max: 4, default: [{ km: 3, id: 'start', name: 'Here' }, { id: 'end', '7': 'seven' }],
    item: { name: string('Name', { maxLength: 12 }), km: { type: 'number', label: 'Kilometres', default: 0.5, min: 0 }, '7': string('Seven', { default: 'none' }), seen: { type: 'boolean', label: 'Seen', default: true }, track: { type: 'file', label: 'Track', default: '', accept: ['.gpx'] } } };
  const free = { type: 'list', label: 'Free', default: [], item: { note: string('Note'), '10': { type: 'number', label: 'Ten', default: 10 } } };
  const parameters = { stops, free, plain: string('Plain'), count: { type: 'integer', label: 'Count', default: 2 } };
  const boxes = { hero: { type: 'photo', label: 'Photo', parameters }, body: { type: 'markdown', label: 'Text', parameters: { free } }, strip: { type: 'photoSet', label: 'Strip', max: 2, parameters } };
  const layout = { parameters, boxes, elements: { chart: { label: 'Chart', parameters } } };
  template.parameters = parameters;
  template.spreads = { wide: { label: 'Wide', span: 'spread', ...layout }, page: { label: 'Page', span: 'page', ...layout }, bare: { label: 'Bare', span: 'spread', parameters: {}, boxes: {}, elements: {} } };
  template.coverLayouts = { wrap: { label: 'Wrap', parameters, boxes: { hero: boxes.hero, body: boxes.body }, elements: layout.elements }, jacket: { label: 'Jacket', formats: ['blurbJacket'], parameters: { free }, boxes: {}, elements: {} } };
  template.layoutFamilies = {};
  template.openingSpreads = [];

  const state = (definition: string, more: Json = {}) => ({ definition, params: {}, boxes: {}, elements: {}, ...more });
  const list = (...ids: string[]) => ids.map((id, n) => ({ id, name: 'Stop ' + id, km: n }));
  const saved = { params: { stops: list('a', 'b', 'c') }, boxes: { hero: { photo: photos[0], params: { stops: list('h') } }, body: { text, params: { free: [{ id: 'x', '10': 1, note: 'n' }] } }, 'strip-1': { photo: photos[1], params: { stops: list('i', 'j') } }, 'strip-2': { photo: photos[2], params: {} }, 'strip-3': { photo: photos[3], params: { plain: 'beyond what the set shows' } } },
    sets: { strip: ['strip-1', 'strip-2', 'strip-3'] }, elements: { chart: { params: { stops: list('e', 'f') } } } };
  // Everything that can be wrong with a saved list, and values the template no longer declares.
  const broken: Json = { short: [], long: list('a', 'b', 'c', 'd', 'e'), twice: list('a', 'a'), name: [{ id: 'bad id' }], missing: [{ name: 'no id' }], undeclared: [{ id: 'a', colour: 'red' }], value: [{ id: 'a', km: -1 }], text: 'no list', several: [{ id: 'a', km: 'x', colour: 1 }, { id: 'a' }] };
  project.bookId = '22222222-2222-4333-8444-555555555555';
  project.params = { stops: list('one', 'two'), gone: 'no longer declared', plain: 'p' };
  project.files = { ...project.files, table: 'files/table.csv', upper: 'files/UPPER.GPX', linked: { path: '/tracks/linked.gpx', linked: true } };
  project.cover = undefined;
  project.spreads = [
    { id: 'empty', ...state('wide') }, { id: 'full', ...state('wide', clone(saved)) },
    { id: 'pages', ...state('wide'), split: true, pages: { left: state('page', clone(saved)), right: state('page') } },
    { id: 'half', ...state('wide', { params: { plain: 'behind the pages' } }), split: true, pages: { right: state('page', { params: { free: [] } }) } },
    { id: 'old', ...state('bare', clone({ ...saved, elements: { chart: { params: { plain: 'x' }, future: 'lost with the last value' }, gone: { params: { a: 1, b: 2 } }, none: { params: {} } }, boxes: { ...saved.boxes, gone: { params: { a: 1 } } } })) },
    { id: 'dropped', ...state('no_longer_there', { params: { stops: list('a') } }) },
    ...Object.entries(broken).map(([name, stops]) => ({ id: 'broken-' + name, ...state('wide', { params: { stops } }) }))];
  return { name: 'lists', project: pretty(project), photos: pretty(Object.fromEntries(Object.entries(JSON.parse(starter.photos)).slice(0, 4))), template };
}

type Values = Record<string, Json>;
/** A place parameters are saved in: how an operation names it, what is declared for it, and what is saved. */
export type Target = { at: Op; params: Record<string, Json>; saved: Values };
export function targets(project: Project, template: Json): Target[] {
  const all: Target[] = [{ at: { scope: 'document' }, params: template.parameters, saved: project.params }];
  const add = (layout: Json, state: Json, scope: string, address: Op) => {
    all.push({ at: { scope, ...(scope === 'cover' ? {} : address) }, params: layout?.parameters ?? {}, saved: state.params });
    const sets: Json = state.sets ?? {}, keys = Object.entries<Json>(layout?.boxes ?? {}).flatMap(([id, box]) => box.type === 'photoSet' ? sets[id] ?? [] : [id]);
    const declared = (key: string) => layout?.boxes[key] ?? layout?.boxes[Object.keys(sets).find((id) => sets[id].includes(key)) ?? ''];
    for (const owner of new Set<string>([...keys, ...Object.keys(state.boxes)])) all.push({ at: { scope: 'box', owner, ...address }, params: declared(owner)?.parameters ?? {}, saved: state.boxes[owner]?.params ?? {} });
    for (const owner of new Set([...Object.keys(layout?.elements ?? {}), ...Object.keys(state.elements)])) all.push({ at: { scope: 'element', owner, ...address }, params: layout?.elements[owner]?.parameters ?? {}, saved: state.elements[owner]?.params ?? {} });
  };
  const cover: Json = withDefaultCover(project, template).cover;
  if (cover) add(template.coverLayouts?.[cover.definition], cover, 'cover', { cover: true });
  for (const spread of project.spreads) for (const [page, state] of shown(spread)) add(template.spreads[state.definition], state, 'spread', { spread: spread.id, ...(page ? { page } : {}) });
  return all;
}
/** One of each kind of place: every scope, on a spread, on a page and on the cover. */
export const ofEachKind = <T extends { at: Op }>(random: Random, all: T[]): T[] =>
  [...new Map(random.shuffle(all).map((one) => [[one.at.scope, !!one.at.page, !!one.at.cover].join(), one])).values()];

/** A list with the items it has now: those saved, or those of its default. */
export type List = { at: Op; param: Json; items: Json[] };
export const lists = (project: Project, template: Json): List[] => targets(project, template).flatMap(({ at, params, saved }) =>
  Object.entries(params).filter(([, param]) => param.type === 'list').map(([key, param]) => ({ at: { ...at, key }, param, items: Array.isArray(saved[key]) ? saved[key] : param.default })));

/** Values for some fields of an item, in any order. */
export function fields(random: Random, param: Json, project: Project, count = 1 + random.int(3)): Values {
  return Object.fromEntries(random.some(Object.entries<Json>(param.item), count).map(([key, field]) => {
    // No text of 300 characters, and no file of a kind the field does not take.
    const values = validValues(random, field, undefined, project).filter((value) => String(value).length < 40 && (field.type !== 'file' || value === ''));
    return [key, values[0] ?? field.default];
  }));
}
/** Three items to start from, where a list has too few. */
export const three = (random: Random, param: Json, project: Project) => ['a', 'b', 'c'].map((id) => ({ id, ...fields(random, param, project, 1) }));

/** A list of the book, or one on a new spread `$a` where no spread shows a layout with a list. The operations go before those
 * of a case. `more`: one of the few that get every case, to keep the fixtures small. There is none in a template without lists. */
export function someLists(cases: Cases): { before: Op[]; list: List; more: boolean }[] {
  const project = cases.open().book.project, { template } = cases.book, found = ofEachKind(cases.random, lists(project, template).filter(({ at }) => !String(at.spread).startsWith('broken')));
  if (found.length) return found.map((list, n) => ({ before: [], list, more: n === 0 }));
  for (const layout of layoutsOf(template).fitting) for (const [owner, element] of Object.entries<Json>(layout.elements)) for (const [key, param] of Object.entries<Json>(element.parameters)) {
    if (param.type !== 'list') continue;
    return [{ before: [{ op: 'insert_spread', definition: layout.id, after: project.spreads[0].id, ref: 'a' }], list: { at: { scope: 'element', owner, spread: '$a', key }, param, items: param.default }, more: cases.book.name === 'starter' }];
  }
  return [];
}

/** What is refused alike by the four item commands: `rest` is a valid remainder of the operation. */
export function refusals(cases: Cases, op: string, rest: Op) {
  const { book } = cases, project = cases.open().book.project, first = project.spreads[0].id, all = targets(project, book.template);
  const one = { op, scope: 'document', key: 'k', ...rest };
  cases.add('target', [one]);
  cases.add('target', [{ ...one, scope: 'spread', spread: 'no_such_spread' }]);
  cases.add('target', [{ ...one, scope: 'element', spread: first, owner: 'no_element' }]);
  cases.add('target', [{ ...one, scope: 'cover' }]);
  const scalar = all.flatMap(({ at, params }) => Object.entries(params).filter(([, param]) => param.type !== 'list').map(([key]) => ({ at: { ...at, key } })));
  for (const { at } of ofEachKind(cases.random, scalar).slice(0, 4)) cases.add('no list', [{ op, ...at, ...rest }]);
  if (!someLists(cases).length) cases.refusedHere = 'The template declares no list.';
  if (book.name !== 'lists') return;
  for (const operation of [{ op }, { ...one, scope: 'wat' }, { ...one, key: 'constructor' }, { ...one, spread: first }, { ...one, extra: 1 }, { ...one, scope: 'box', spread: first }]) cases.add('malformed', [operation]);
  for (const { id } of project.spreads) if (id.startsWith('broken')) cases.add('saved list not allowed', [{ op, scope: 'spread', spread: id, key: 'stops', ...rest }]);
  // It is possible again once the list is another.
  cases.add('list reset first', [{ op: 'reset_parameter', scope: 'spread', spread: 'broken-long', key: 'stops' }, { op, scope: 'spread', spread: 'broken-long', key: 'stops', ...rest }], 'undo', 'redo');
  // Pages asked for where there are none, left out where there are, and a blank one; a name no operation gave.
  const at = (more: Op) => ({ op, scope: 'spread', key: 'stops', ...more, ...rest });
  for (const more of [{ spread: 'pages' }, { spread: 'empty', page: 'left' }, { spread: 'half', page: 'left' }, { spread: '$none' }]) cases.add('no such state', [at(more)]);
  // The cover is that of the format the batch chose, and of the one it goes back to.
  const jacket = { scope: 'cover', key: 'free' };
  cases.add('cover of another format', [{ op: 'select_format', format: 'blurbJacket' }, { op: 'switch_layout', cover: true, definition: 'jacket' }, { op: 'set_parameter', ...jacket, value: [{ id: 'other' }, { id: 'start' }] }, { op, ...jacket, ...rest }],
    [{ op: 'select_format', format: 'square' }, { op, scope: 'cover', key: 'stops', ...rest }], 'undo', 'undo', 'redo', 'redo');
}

/** Undo, and Redo where a list gets every case. */
export const back = (more: boolean): ('undo' | 'redo')[] => more ? ['undo', 'redo'] : ['undo'];

/** A random history of these commands on every kind of place, among them such as are refused. */
export function history(cases: Cases, kinds: string[], steps = ['lists', 'everything'].includes(cases.book.name) ? 6 : 3) {
  const { random } = cases, { pick, next, int } = random, made = new History(cases.open());
  if (cases.refusedHere) return;
  // The IDs of new spreads are the same each time, so later batches can name the one with the list.
  if (kinds.length > 1) made.apply(someLists(cases)[0]?.before ?? []);
  const operation = (): Op | undefined => {
    const project = made.session.book.project, op = pick(kinds);
    if (op === 'reset_parameter') {
      const { at, params, saved } = pick(ofEachKind(random, targets(project, cases.book.template).filter(({ params, saved }) => Object.keys({ ...params, ...saved }).length)));
      return { op, ...at, key: pick(Object.keys(next() < .8 && Object.keys(saved).length ? saved : { ...params, ...saved })) };
    }
    const all = ofEachKind(random, lists(project, cases.book.template));
    if (!all.length) return undefined;
    const { at, param, items } = pick(all), ids = items.map(({ id }) => id as string), id = ids.length ? pick(ids) : 'none', other = pick([null, ...ids]);
    if (op === 'insert_list_item' || !ids.length) return { op: 'insert_list_item', ...at, item: { ...(next() < .5 ? { id: 'n' + int(50) } : {}), ...fields(random, param, project) }, ...(next() < .5 ? { after: other } : {}) };
    return { op, ...at, id, ...(op === 'update_list_item' ? { values: fields(random, param, project) } : op === 'move_list_item' ? { after: other === id ? null : other } : {}) };
  };
  for (let n = 0; n < steps; n++) {
    const r = n ? next() : 0;
    if (r < .62) made.apply(Array.from({ length: 1 + int(2) }, operation).filter((op) => op !== undefined)); else if (r < .85) made.undo(); else made.redo();
  }
  if (made.steps.length) cases.addSteps('history', made.steps);
}

/** Leaves out every Undo and Redo that has nothing to go back to, which the cases and histories above may ask for. */
export function dropIdleSteps(cases: Cases) {
  for (const { steps } of cases.all) {
    const session = cases.open(), busy = steps.filter((step) => {
      try { const { written } = run(session, step); return typeof step !== 'string' || !!written.project || !!written.photos; } catch (error) { if (!isRefusal(error)) throw error; return true; }
    });
    steps.splice(0, steps.length, ...busy);
  }
}

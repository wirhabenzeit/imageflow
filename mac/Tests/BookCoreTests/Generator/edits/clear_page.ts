import type { MakeCases } from './cases';
import { layoutsOf } from './inserts';
import type { Op } from './operations';
import { addTried, editing, inner, mixedHistory, noFacingPages, toFacingPages } from './sheets';

const sides = ['left', 'right'] as const;
export const clear_page: MakeCases = (cases) => {
  const op = 'clear_page', { random, book: { name, template } } = cases, { project } = cases.open().book, ids = project.spreads.map(({ id }) => id), spreads = inner(project);
  const clear = (spread: unknown, page: unknown = 'left'): Op => ({ op, spread, page }), start = toFacingPages(cases), isFull = name === 'everything';
  if (isFull) {
    for (const operation of [{ op }, { op, spread: 'half' }, { op, page: 'left' }, clear(5), clear('a b'), clear('$'), clear('half', 'middle'), clear('half', null), clear('half', 5), { ...clear('half'), definition: 'photo' }, { ...clear('half'), cover: true }]) cases.add('malformed', [operation]);
    for (const spread of ['no_such_spread', '$none', 'cover']) cases.add('refused', [clear(spread)]);
  }
  // The single pages at the ends, and any page of a format without facing pages.
  for (const spread of [ids[0], ids[2], ids.at(-1)]) addTried(cases, 'place', [clear(spread)], 'undo');
  if (!start) { cases.refusedHere = noFacingPages; return; }

  // Each kind of spread, more of them in the book that has them all: a page that shows something, one that is blank
  // already (the answer is the same), and what comes back.
  for (const { id } of isFull ? spreads : random.some(spreads, 3)) for (const page of random.shuffle(sides)) {
    addTried(cases, 'page', [...start, clear(id, page)], 'undo', 'redo');
  }
  for (const { id } of random.some(spreads, isFull ? 3 : 1)) cases.add('both', [...start, clear(id, 'right')], [clear(id)], [clear(id)], 'undo', 'undo', 'redo');
  const { pages, spreads: wide } = layoutsOf(template), split = spreads.filter((spread) => spread.split), whole = spreads.filter((spread) => !spread.split);
  for (const { id } of [...random.some(split, isFull ? 3 : 1), ...(isFull ? random.some(whole, 2) : [])]) {
    cases.add('and laid out again', [...start, clear(id, 'left')], [{ op: 'switch_layout', spread: id, page: 'left', definition: random.pick(pages).id }], 'undo', [{ op: 'switch_layout', spread: id, definition: random.pick(wide).id }], [clear(id, 'right')], 'undo', 'undo', 'redo');
  }
  // What a batch makes of it: a page that is blank has no state to address, and a new spread is cleared by its name.
  const insert = { op: 'insert_spread', definition: wide[0].id, after: ids[0], ref: 'a' };
  cases.add('reference', [...start, insert, clear('$a'), clear('$a', 'right')], 'undo', 'redo');
  cases.add('reference', [...start, insert, clear('$a'), { op: 'set_parameter', scope: 'spread', spread: '$a', page: 'left', key: 'x', value: 1 }]);
  cases.add('refused at the end', [...start, clear(ids[1]), clear(ids.at(-1))]);

  // Layouts the template no longer has.
  if (['everything', 'starter', 'large'].includes(name)) {
    cases.addSteps('a layout that is gone', [editing(split[0].id, ({ pages }) => { pages.left.definition = 'gone'; }), { apply: [clear(split[0].id, 'left')], random: 0 }, { apply: [clear(split[0].id, 'right')], random: 0 }, 'undo', 'undo', 'undo']);
    cases.addSteps('a layout that is gone', [editing(whole[0].id, (spread) => { spread.definition = 'gone'; }), { apply: [clear(whole[0].id, 'right')], random: 0 }, 'undo', 'redo']);
  }
  mixedHistory(cases, (now) => random.some(inner(now), 1 + random.int(2)).map(({ id }) => clear(id, random.pick(sides))));
};

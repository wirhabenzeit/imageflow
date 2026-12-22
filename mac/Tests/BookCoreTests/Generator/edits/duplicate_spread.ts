import type { Json } from '../shared';
import type { MakeCases } from './cases';
import type { Op } from './operations';
import { addTried, editing, inner, mixedHistory, toFacingPages } from './sheets';

export const duplicate_spread: MakeCases = (cases) => {
  const op = 'duplicate_spread', { random, book: { name, template } } = cases, { project, photoIndex } = cases.open().book, ids = project.spreads.map(({ id }) => id), spreads = inner(project), [first, second] = ids, last = ids.at(-1)!;
  const copy = (spread: unknown, more: Op = {}): Op => ({ op, spread, ...more });
  if (name === 'everything') {
    for (const operation of [{ op }, copy(5), copy(null), copy('a b'), copy('$'), copy(second, { ref: null }), copy(second, { ref: '$a' }), copy(second, { ref: 'a b' }), copy(second, { after: 5 }), copy(second, { after: '$' }), copy(second, { page: 'left' }), copy(second, { ref: 5, after: 5 })]) cases.add('malformed', [operation]);
    // The original is looked for before the place, and the place before the name.
    for (const operation of [copy('no_such_spread'), copy('$none', { after: 'no_such_spread' }), copy(second, { after: 'no_such_spread' }), copy(second, { after: '$none' }), copy('cover')]) cases.add('refused', [operation]);
    cases.add('refused', [copy(second, { ref: 'a' }), copy(second, { ref: 'a', after: 'no_such_spread' })]);
  }
  // Each spread with all it holds, where it goes by itself: the pages at the ends of a book have no place beside them.
  for (const id of name === 'everything' ? ids : [first, ...random.some(spreads, 2).map((spread) => spread.id), last]) addTried(cases, 'spread', [copy(id)], 'undo', 'redo');
  for (const id of name === 'everything' ? [second, last] : [second]) for (const after of [null, first, ids.at(-2), last]) addTried(cases, 'place', [copy(id, { after })], 'undo');
  // The page that no longer opens or closes the book is made anew from the one at the other end.
  addTried(cases, 'a missing end', [{ op: 'remove_spread', spread: first }, copy(last, { after: null })], 'undo', 'redo');
  addTried(cases, 'a missing end', [{ op: 'remove_spread', spread: last }, copy(first, { after: ids.at(-2) })], 'undo');

  // Copies of copies, by name, and of what the batch changed before; a later change is of the copy alone.
  cases.add('reference', [copy(second, { ref: 'a' }), copy('$a', { ref: 'b' }), copy('$a', { after: '$b' }), { op: 'move_spread', spread: '$b', after: second }], 'undo', 'redo');
  cases.add('reference', [copy(second, { ref: 'a' }), copy(second, { ref: 'a' })]);
  cases.add('reference', [copy(second, { ref: 'a' }), { op: 'remove_spread', spread: second }], 'undo', 'redo');
  const changes = cases.pick.parameters(project, 12).filter(({ spread }) => spread && spread !== first && spread !== last).slice(0, name === 'everything' ? 2 : 1);
  for (const change of changes) cases.add('changed', [change, copy(change.spread, { ref: 'a' }), { op: 'move_spread', spread: '$a', after: second }], 'undo', 'redo');
  for (const change of changes.slice(1)) cases.add('changed', [copy(change.spread, { ref: 'a' }), { ...change, spread: '$a' }], 'undo', 'redo');
  if (toFacingPages(cases)?.length === 0) cases.add('changed', [copy(second, { ref: 'a' }), { op: 'clear_page', spread: '$a', page: 'left' }, { op: 'swap_pages', spread: '$a' }], 'undo', 'redo');
  // What a copy has to take along although no page of it shows it: content set aside, and crops in the boxes of the spread itself.
  const whole = spreads.filter((spread) => !spread.split), original = whole.find(({ definition }) => template.spreads[definition]?.span !== 'page') ?? whole[0], photo = Object.keys(photoIndex)[0];
  if (['everything', 'quirks', 'calendar'].includes(name)) {
    const cropped = (zoom: number): Json => ({ photo, params: {}, crops: { [original.definition]: { centerX: .25, centerY: .75, zoom } }, focus: { centerX: .1, centerY: .9 } });
    const steps = (change: Json) => cases.addSteps('kept content', [editing(original.id, (spread) => { Object.assign(spread, change); }), { apply: [copy(original.id)], random: 0 }, 'undo', 'redo']);
    steps({ displaced: [{ from: 'spread', box: 'a', state: cropped(1.5) }, { from: 'left', box: 'b', state: { photo, params: {} } }] });
    steps({ boxes: { ...original.boxes, own: cropped(2) } });
  }
  // The bytes of an ID that is there already give it again.
  if (name === 'everything') cases.addSteps('an ID twice', [{ apply: [copy(second)], random: 0 }, { apply: [copy(second)], random: 0 }, { apply: [copy(second)], random: 40 }, 'undo', 'undo', 'redo']);
  mixedHistory(cases, (now) => random.some(inner(now), 1 + random.int(2)).map(({ id }) => copy(id, random.next() < .3 ? { after: random.pick(now.spreads).id } : {})));
};

import type { MakeCases } from './cases';
import { applying, isVariant, setAt, setsOf, sheet, stored, whole, withSet } from './boxes';

export const add_set_items: MakeCases = (cases) => {
  const op = 'add_set_items', { project, photoIndex } = cases.open().book, photos = Object.keys(photoIndex), name = cases.book.name, add = (address: object, sources: unknown, more = {}) => ({ op, ...address, sources, ...more });
  if (name === 'starter') {
    const a = { spread: 'a', box: 'b' };
    for (const operation of [{ op, ...a }, add(a, []), add(a, 'a'), add(a, ['a', 5]), add(a, ['a b']), add(a, Array(101).fill('a')), add(a, Array(101).fill(5)), add(a, ['a'], { before: null }), add({ cover: true, box: 'b' }, ['a']), add({ ...a, cover: true }, ['a']), add({ box: 'b' }, ['a']), add(a, ['a'], { after: 'b' })]) cases.add('malformed', [operation]);
  }
  // A layout with a set, where the template has one.
  const spread = whole(cases);
  cases.add('no set', [add({ spread, box: 'days' }, [photos[0]])]);
  cases.add('no set', [add({ spread, box: 'hero' }, [photos[0]])]);
  if (!cases.book.template.spreads.dayByDay) { cases.refusedHere = 'no layout of the template shows a photo set'; return; }
  const { address, step } = withSet(cases, [], 'dayByDay');
  // The first items, the same photo twice among them; then one before another, and in one batch with commands on new ones.
  cases.addSteps('add', [step, applying(add(address, [photos[0], photos[1], photos[0]])), { apply: [add(address, [photos[2]])], random: 40 }, 'undo', 'undo', 'redo', 'redo']);
  const kept = withSet(cases, ['days-aaaaaaaa', 'days-bbbbbbbb'], 'dayByDay'), before = (item: string) => ({ before: item });
  cases.addSteps('before', [kept.step, applying(add(address, [photos[0], photos[1]], before('days-aaaaaaaa')), add(address, [photos[2]], before('days-bbbbbbbb'))), 'undo', 'redo']);
  cases.addSteps('refused', [kept.step, applying(add(address, [photos[0]], before('days-bbbbbbbc'))), applying(add(address, [photos[0]]), add(address, [photos[1], 'no_photo'])), applying(add(address, ['no_photo'], before('none')))]);
  if (isVariant(cases.book)) return;
  // The bytes are the same each time, so the keys made first are taken.
  cases.addSteps('taken keys', [kept.step, applying(add(address, [photos[0], photos[1]])), applying(add(address, [photos[2]]))]);
  // The layout of the batch itself, and a set that is kept for another one.
  if (sheet(project, spread).definition === 'cover') cases.addSteps('layout', [applying({ op: 'switch_layout', spread, definition: 'dayByDayPage' }, add(address, [photos[0]])), 'undo', 'redo']);
  if (name === 'starter') {
    cases.addSteps('layout gone', [withSet(cases, ['days-aaaaaaaa'], 'dropped').step, applying(add(address, [photos[0]]))]);
    cases.add('new spread', [{ op: 'insert_spread', definition: 'dayByDay', after: spread, ref: 'new' }, add({ spread: '$new', box: 'days' }, [photos[0], photos[1]])], 'undo', 'redo');
  }
  if (name === 'starter') cases.addSteps('kept set', [withSet(cases, ['days-aaaaaaaa']).step, applying(add(address, [photos[0]]))]);

  if (name !== 'everything') return;
  const sets = setsOf(project, cases.book.template), at = (id: string, box: string, page?: string) => ({ spread: id, box, ...(page ? { page } : {}) });
  for (const set of sets) {
    const room = set.max === undefined ? 3 : Math.max(0, set.max - set.items.length);
    if (room) cases.add('room', [add(setAt(set), photos.slice(0, Math.min(room, 3)), set.items.length ? before(set.items.at(-1)!) : {})], 'undo');
    if (set.max !== undefined && set.max < 10) cases.add('full', [add(setAt(set), Array.from({ length: room + 1 }, (_, n) => photos[n % photos.length]))]);
  }
  cases.add('full', [add(at('odd', 'strip'), [photos[0], photos[1]]), add(at('odd', 'strip'), [photos[0], photos[1]])]);
  // The most that one operation can ask for, which is more than the set takes.
  cases.add('full', [add(at('days', 'days'), Array.from({ length: 100 }, (_, n) => photos[n % photos.length]))]);
  cases.addSteps('full', [stored((project) => { const state = sheet(project, 'days-over'); state.sets.days.splice(3).forEach((key: string) => { delete state.boxes[key]; }); }), applying(add(at('days-over', 'days'), photos.slice(0, 2))), applying(add(at('days-over', 'days'), photos.slice(0, 1)))]);
  for (const address of [at('pages', 'days'), at('half', 'strip', 'left'), at('odd', 'hero'), at('none', 'days')]) cases.add('refused', [add(address, [photos[0]])]);
};

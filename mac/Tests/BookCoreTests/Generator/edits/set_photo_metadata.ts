import { History } from './cases';
import type { MakeCases } from './cases';
import type { Op } from './operations';
import { coverUses, isSecond, isThorough } from './uses';

const words = ['A new one', '', ' padded ', 'Å “quoted” \\ \n line', 'é', 'e\u0301', '😀'], fields = ['title', 'caption', 'credit', 'altText'];

export const set_photo_metadata: MakeCases = (cases) => {
  const op = 'set_photo_metadata', { random } = cases, { photoIndex } = cases.open().book, ids = Object.keys(photoIndex), all = isThorough(cases), first = ids[0];
  const set = (photo: unknown, values: unknown): Op => ({ op, photo, values });
  if (all || isSecond(cases)) for (const operation of [{ op }, { op, photo: first }, { op, values: {} }, set(5, {}), set('a b', {}), set('constructor', {}), set(first, null), set(first, []), set(first, { title: 5 }), set(first, { altText: true, more: 1 }), set(first, { path: 'photos/other.jpg' }),
    set(first, { path: 'x', linked: true }), { ...set(first, {}), extra: 1 }]) cases.add('malformed', [operation]);
  for (const photo of ['no_such_photo', 'toString', first + 'x']) cases.add('refused', [set(photo, { title: 'x' })]);

  // Each photo once, those from a catalog too, with some of the fields new, some taken away and some as they are.
  for (const [n, photo] of (all ? ids : [ids[0], ...ids.slice(-3)]).entries()) cases.add('photo', [set(photo, { [fields[n % 4]]: words[n % words.length], [fields[(n + 1) % 4]]: null })], 'undo', 'redo');
  cases.add('all fields', [set(first, Object.fromEntries(fields.map((field, n) => [field, words[n]])))], [set(first, Object.fromEntries(fields.map((field) => [field, null])))], [set(first, { credit: null })], 'undo', 'undo', 'redo', 'redo');
  cases.add('no change', [set(first, {})], [set(first, { title: photoIndex[first].title ?? null })], [set(ids[1], { credit: null })]);
  // Letters that look alike are not the same.
  cases.add('alike', [set(first, { title: 'é' })], [set(first, { title: 'e\u0301' })], [set(first, { title: 'e\u0301' })], 'undo', 'undo');
  // One that goes and comes back is where it was among the keys, so nothing changed.
  cases.add('and back', [set(first, { title: null }), set(first, { title: photoIndex[first].title ?? 'x' })], 'undo');
  cases.add('refused later', [set(first, { title: 'x' }), set('no_such_photo', { title: 'x' })]);
  for (const { ops, photo } of coverUses(cases).slice(0, all ? 2 : 1)) cases.add('on the cover', ops, [set(photo, { caption: 'On the cover' })], 'undo', 'redo');

  if (!all && !isSecond(cases)) return;
  const history = new History(cases.open());
  for (let i = 0; i < 12; i++) if (i % 5 === 4) history.undo(); else if (i % 6 === 5) history.redo(); else history.apply(random.some(ids, 1 + random.int(2)).map((id) => set(id, { [random.pick(fields)]: random.pick([null, ...words]) })));
  cases.addSteps('history', history.steps);
};

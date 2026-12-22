import type { MakeCases } from './cases';
import { layoutsOf } from './inserts';
import { applying, hasCover, hasJacket, jacket, placesOf, sheet, stored, whole } from './boxes';

export const assign_source: MakeCases = (cases) => {
  const op = 'assign_source', { project, photoIndex } = cases.open().book, photos = Object.keys(photoIndex), texts = Object.keys(project.texts), all = placesOf(project, cases.book.template), { pick } = cases.random;
  const photo = all.find(({ type, state }) => type === 'photo' && state?.photo && !state.crops)!, text = all.find(({ type, state }) => type === 'markdown' && state?.text), cropped = all.find(({ state }) => state?.crops);
  const put = (address: object, source: string, kind = 'photo') => ({ op, ...address, kind, source }), another = (held: string, among: string[]) => pick(among.filter((id) => id !== held));
  if (cases.book.name === 'starter') for (const operation of [{ op }, { op, spread: 'a', box: 'b' }, { op, spread: 'a', box: 'b', kind: 'file', source: 'a' }, { op, spread: 'a', box: 'b', kind: 'photo' }, { op, spread: 'a', kind: 'photo', source: 'a' }, { op, box: 'b', kind: 'photo', source: 'a' },
    { op, spread: 'a', cover: true, box: 'b', kind: 'photo', source: 'a' }, { op, spread: 'a', box: 'b', kind: 'text', source: 'a.md' }, { op, spread: 'a', box: 'b', kind: 'photo', source: 'constructor' }, { op, spread: 'a', box: 'b', kind: 'photo', source: 'a', centerX: 1 }]) cases.add('malformed', [operation]);

  if (!photo) return;
  cases.add('photo', [put(photo.address, another(photo.state.photo, photos))], 'undo', 'redo');
  // It is there already; the answer says so.
  cases.add('there already', [put(photo.address, photo.state.photo)]);
  if (text) {
    cases.add('text', [put(text.address, another(text.state.text, texts), 'text')], 'undo', 'redo');
    cases.add('there already', [put(text.address, text.state.text, 'text'), put(photo.address, another(photo.state.photo, photos)), put(photo.address, photo.state.photo)]);
    cases.add('refused', [put(text.address, photos[0])]);
    cases.add('refused', [put(text.address, photos[0], 'text')]);
  }
  // The same photo again takes its crop and its turn away.
  if (cropped) cases.add('cropped', [put(cropped.address, cropped.state.photo)], 'undo');
  cases.add('cropped', [{ op: 'set_crop', ...photo.address, centerX: .3, centerY: .5, zoom: 2, rotation: 90, mirror: true }], [put(photo.address, photo.state.photo)], 'undo', 'undo');
  cases.add('refused', [put(photo.address, photos[0], 'text')]);
  // The operation before the one that is refused does not count either.
  cases.add('refused', [put(photo.address, another(photo.state.photo, photos)), put(photo.address, 'no_photo')]);
  cases.add('refused', [put({ ...photo.address, box: 'herp' }, photos[0])]);
  const layout = layoutsOf(cases.book.template).fitting.find(({ boxes }) => boxes.hero);
  if (layout) cases.add('new spread', [{ op: 'insert_spread', definition: layout.id, after: project.spreads[0].id, ref: 'new' }, put({ spread: '$new', box: 'hero' }, photos[0]), put({ spread: '$new', box: 'hero' }, photos[1])], 'undo', 'redo');

  // The cover: the default one, which is saved only now, and in a format with texts on it.
  if (!hasCover(cases)) cases.add('cover', [put({ cover: true, box: 'hero' }, photos[0])]);
  else cases.add('cover', [put({ cover: true, box: 'hero' }, photos[0])], [put({ cover: true, box: 'hero' }, photos[0])], [put({ cover: true, box: 'hero' }, photos[1])], 'undo', 'undo', 'redo');
  if (hasCover(cases) && hasJacket(cases.book)) cases.add('cover', jacket, [put({ cover: true, box: 'backText' }, texts[0], 'text'), put({ cover: true, box: 'hero' }, photos[0])], 'undo', 'redo');
  // A layout the template dropped.
  const first = whole(cases);
  if (cases.book.name === 'starter') cases.addSteps('layout gone', [stored((project) => { sheet(project, first).definition = 'dropped'; }), applying(put({ spread: first, box: 'hero' }, photos[0]))]);

  // One of these alone is enough for the same photo to be a change.
  if (cases.book.name === 'starter') for (const more of [{ focus: { centerX: .25, centerY: .5 } }, { rotation: 90 }, { mirror: true }]) {
    cases.addSteps('only ' + Object.keys(more)[0], [stored((project) => { sheet(project, first).boxes.hero = { photo: photos[0], params: {}, ...more }; }), applying(put({ spread: first, box: 'hero' }, photos[0])), 'undo', 'redo']);
  }

  if (cases.book.name !== 'everything') return;
  const box = (spread: string, box: string, page?: string) => ({ spread, box, ...(page ? { page } : {}) }), over = sheet(project, 'days-over').sets.days;
  // Items, one of them beyond what the set shows, and boxes that hold the other kind or a source the book does not list.
  for (const [address, source, kind] of [[box('days', sheet(project, 'days').sets.days[1]), photos[0]], [box('days-over', over[5]), photos[1]], [box('every', 'hero'), photos[2]], [box('odd', 'hero'), photos[0]], [box('odd', 'body'), texts[0], 'text'],
    [box('unlisted', 'hero'), photos[3]], [box('half', 'body', 'right'), texts[1], 'text'], [box('pages', 'hero', 'left'), photos[0]]] as const) cases.add('stored content', [put(address, source, kind)], 'undo');
  for (const address of [box('days', 'days'), box('days', over[0]), box('pages', 'hero'), box('days', 'hero', 'left'), box('half', 'hero', 'left'), box('unlisted', 'strip')]) cases.add('refused', [put(address, photos[0])]);
  cases.add('refused', [put(box('unlisted', 'hero'), 'no_photo')]);
};

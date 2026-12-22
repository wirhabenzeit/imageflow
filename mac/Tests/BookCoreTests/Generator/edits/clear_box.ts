import type { MakeCases } from './cases';
import { applying, hasCover, hasJacket, jacket, placesOf, sheet, stored, whole, withSet } from './boxes';

export const clear_box: MakeCases = (cases) => {
  const op = 'clear_box', { project, photoIndex } = cases.open().book, photos = Object.keys(photoIndex), texts = Object.keys(project.texts), all = placesOf(project, cases.book.template), name = cases.book.name;
  const photo = all.find(({ state }) => state?.photo && !state.crops)!, text = all.find(({ state }) => state?.text), cropped = all.find(({ state }) => state?.crops), clear = (address: object) => ({ op, ...address });
  if (name === 'starter') for (const operation of [{ op }, { op, spread: 'a' }, { op, spread: 'a', box: 'b', set: 'c' }, { op, cover: false, box: 'b' }]) cases.add('malformed', [operation]);

  if (!photo) return;
  // The second time there is nothing to clear, and the answer names nothing.
  cases.add('photo', [clear(photo.address)], [clear(photo.address)], 'undo', 'redo');
  if (text) cases.add('text', [clear(text.address)], 'undo', 'redo');
  if (cropped) cases.add('cropped', [clear(cropped.address)], 'undo');
  cases.add('refused', [clear(photo.address), clear({ ...photo.address, box: 'herp' })]);
  cases.add('refused', [clear({ ...photo.address, spread: 'none' })]);
  if (!hasCover(cases)) cases.add('cover', [clear({ cover: true, box: 'hero' })]);
  else cases.add('cover', [clear({ cover: true, box: 'hero' })], [{ op: 'assign_source', cover: true, box: 'hero', kind: 'photo', source: photos[0] }], [clear({ cover: true, box: 'hero' })], 'undo', 'redo');

  // Content for another layout stays in its box, which keeps its parameters; a box of no layout goes with them.
  const id = whole(cases), put = (box: string, state: object) => stored((project) => { sheet(project, id).boxes[box] = state; });
  const other = Object.values<any>(cases.book.template.spreads).flatMap(({ boxes }) => Object.keys(boxes)).find((box) => !Object.hasOwn(cases.book.template.spreads[sheet(project, id).definition].boxes, box)) ?? 'hero';
  cases.addSteps('other layout', [put(other, { photo: photos[0], params: { kept: 1 }, unknownKey: 'stays' }), applying(clear({ spread: id, box: other })), 'undo']);
  cases.addSteps('no layout', [put('old_box', { photo: photos[0], params: { gone: 1 }, unknownKey: 'goes' }), applying(clear({ spread: id, box: 'old_box' })), 'undo', 'redo']);
  // Parameters alone are no content.
  cases.addSteps('no layout', [put('old_box', { params: { kept: 1 } }), applying(clear({ spread: id, box: 'old_box' }))]);

  const { address, step } = withSet(cases, ['days-aaaaaaaa', 'days-bbbbbbbb', 'days-cccccccc']);
  cases.addSteps('kept set', [step, applying(clear({ ...address, box: 'days-bbbbbbbb' })), applying(clear(address)), 'undo', 'redo']);
  if (name === 'starter') {
    cases.add('removed spread', [clear(photo.address), { op: 'remove_spread', spread: 'coast' }, clear({ spread: 'weather', box: 'hero' }), { op: 'remove_spread', spread: photo.address.spread }], 'undo', 'redo');
    // A set comes before the box of the same ID that the layout shows.
    cases.addSteps('set of the same name', [stored((project) => { const state = sheet(project, id); state.sets = { hero: ['k1'] }; state.boxes.k1 = { photo: photos[0], params: {} }; }), applying(clear({ spread: id, box: 'hero' })), applying(clear({ spread: id, box: 'hero' })), 'undo', 'undo']);
    cases.addSteps('layout gone', [stored((project) => { sheet(project, id).definition = 'dropped'; }), applying(clear({ spread: id, box: 'hero' })), applying(clear({ spread: id, box: 'second' }))]);
  }
  if (hasCover(cases) && hasJacket(cases.book)) {
    // The cover keeps a text for a layout of another format, and one for no layout.
    cases.addSteps('cover for another format', [stored((project) => { project.cover = { definition: 'wrapPhoto', params: {}, elements: {}, boxes: { backText: { text: texts[0], params: { kept: 1 } }, old_box: { text: texts[0], params: { gone: 1 } } } }; }),
      applying(clear({ cover: true, box: 'backText' })), applying(clear({ cover: true, box: 'old_box' })), applying(clear({ cover: true, box: 'backFlap' })), 'undo', 'undo']);
    cases.add('cover', [...jacket, { op: 'assign_source', cover: true, box: 'backFlap', kind: 'text', source: texts[0] }], [clear({ cover: true, box: 'backFlap' })], 'undo');
  }

  if (name !== 'everything') return;
  const box = (spread: string, box: string, page?: string) => ({ spread, box, ...(page ? { page } : {}) }), items = (id: string) => sheet(project, id).sets.days;
  for (const address of [box('days', items('days')[0]), box('days', 'days'), box('days-over', items('days-over')[5]), box('days-over', 'days'), box('every', 'hero'), box('every', 'body'), box('odd', 'hero'), box('odd', 'body'), box('unlisted', 'hero'),
    box('half', sheet(project, 'half').pages.right.sets.strip[0], 'right'), box('half', 'strip', 'right'), box('pages', 'days', 'right'), box('clash', 'days')]) cases.add('stored content', [clear(address)], 'undo');
  // Sets without items, and what cannot be addressed.
  cases.add('empty', [clear(box('odd', 'strip')), clear(box('odd', 'more')), clear(box('half', 'hero', 'right'))]);
  for (const address of [box('days', items('days')[0] + 'x'), box('pages', 'hero'), box('half', 'hero', 'left'), box('odd', 'days'), box('aside', 'third')]) cases.add('refused', [clear(address)]);
  cases.addSteps('blank page', [stored((project) => { delete sheet(project, 'pages').pages.right.definition; }), applying(clear(box('pages', 'days', 'right'))), applying(clear(box('pages', 'hero', 'right'))), 'undo']);
};

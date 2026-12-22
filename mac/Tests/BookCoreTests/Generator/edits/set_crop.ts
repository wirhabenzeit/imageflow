import type { MakeCases } from './cases';
import { applying, hasCover, isVariant, placesOf, sheet, stored, whole } from './boxes';

/** A path that goes from each item to every item once, itself included. */
function everyPair<T>(items: T[]): T[] {
  const left = items.map(() => items.map((_, n) => n)), path: number[] = [], stack = [0];
  while (stack.length) { const next = left[stack.at(-1)!].pop(); if (next === undefined) path.push(stack.pop()!); else stack.push(next); }
  return path.reverse().map((n) => items[n]);
}

export const set_crop: MakeCases = (cases) => {
  const op = 'set_crop', { project, photoIndex } = cases.open().book, photos = Object.keys(photoIndex), all = placesOf(project, cases.book.template), name = cases.book.name, { next, int } = cases.random;
  const photo = all.find(({ state }) => state?.photo && !state.crops)!, text = all.find(({ state }) => state?.text), cropped = all.find(({ state }) => state?.crops);
  const crop = (address: object, centerX: number, centerY: number, zoom: number, more = {}) => ({ op, ...address, centerX, centerY, zoom, ...more }), full = { centerX: .5, centerY: .5, zoom: 1 };
  if (name === 'starter') {
    const a = { op, spread: 'a', box: 'b' };
    for (const operation of [a, { ...a, centerX: 1, centerY: 1 }, { ...a, ...full, centerX: '1' }, { ...a, ...full, centerX: -.01 }, { ...a, ...full, centerY: 1.01 }, { ...a, ...full, zoom: .99 }, { ...a, ...full, zoom: 20.5 }, { ...a, ...full, rotation: 45 }, { ...a, ...full, rotation: null },
      { ...a, ...full, rotation: '90' }, { ...a, ...full, mirror: 1 }, { ...a, ...full, mirror: null }, { ...a, ...full, turn: 'left' }, { ...a, ...full, page: 'middle' }]) cases.add('malformed', [operation]);
  }

  if (!photo) return;
  // A crop, the same again, which changes nothing, and the centred fill, which is not saved.
  cases.add('crop', [crop(photo.address, .25, 1, 1.5)], [crop(photo.address, .25, 1, 1.5)], [crop(photo.address, .5, .5, 1)], 'undo', 'undo', 'redo');
  cases.add('crop', [crop(photo.address, 0, next(), 20), crop(photo.address, .5, .5, 1)]);
  cases.add('crop', [crop(photo.address, .5, .5, 1.0001)], 'undo');
  // The same values as those saved. A key of a newer version in the saved crop does not outlast it.
  if (cropped) { const { centerX, centerY, zoom } = cropped.state.crops[cropped.definition] ?? full; cases.add('saved crop', [crop(cropped.address, centerX, centerY, zoom)], 'undo'); cases.add('saved crop', [crop(cropped.address, .5, .5, 1, { rotation: 90 })], 'undo'); }

  cases.add('refused', [crop(photo.address, .1, .2, 3), crop({ ...photo.address, box: 'herp' }, .1, .2, 3)]);
  cases.add('refused', [{ op: 'clear_box', ...photo.address }, crop(photo.address, .1, .2, 3)]);
  if (text) cases.add('refused', [crop(text.address, .1, .2, 3)]);
  // The default cover has a box but no photo.
  cases.add('cover', [crop({ cover: true, box: 'hero' }, .1, .2, 3)]);
  if (hasCover(cases)) cases.add('cover', [{ op: 'assign_source', cover: true, box: 'hero', kind: 'photo', source: photos[0] }, crop({ cover: true, box: 'hero' }, .1, .2, 3, { rotation: 180 })], [crop({ cover: true, box: 'hero' }, .5, .5, 1, { rotation: 0 })], 'undo', 'redo');

  // From one way to stand to another. The crops of all layouts and the focus follow, and each step rounds. What a newer
  // version saved with the crop of another layout stays.
  const ways = [0, 90, 180, 270].flatMap((rotation) => [false, true].map((mirror) => ({ rotation, mirror }))), turned = whole(cases), box = all.find(({ address }) => address.spread === turned)?.address.box ?? 'hero';
  const start = (project: any) => { sheet(project, turned).boxes[box] = { photo: photos[0], params: {}, crops: { zebra: { centerX: .123456, centerY: .98765, zoom: 1.23456, newer: 1 }, 7: { centerX: 0, centerY: .00005, zoom: 2 } }, focus: { centerX: .33335, centerY: 1 } }; };
  if (all.some(({ address }) => address.spread === turned)) {
    const path = name === 'starter' ? everyPair(ways) : cases.random.some(ways, 4), turns = path.map((way) => crop({ spread: turned, box }, int(101) / 100, next(), 1 + int(20) / 10, way));
    // Several in a batch: a mistake in one shows in the crops of the other layouts after the last.
    const batches = Array.from({ length: Math.ceil(turns.length / 8) }, (_, n) => applying(...turns.slice(n * 8, n * 8 + 8)));
    cases.addSteps('turn', [stored(start), ...batches, 'undo', 'redo']);
    cases.addSteps('turn', [stored(start), applying(crop({ spread: turned, box }, .5, .5, 1, { mirror: true })), applying(crop({ spread: turned, box }, .5, .5, 1, { rotation: 270 })), applying(crop({ spread: turned, box }, .5, .5, 1)), applying(crop({ spread: turned, box }, .5, .5, 1, { rotation: 0, mirror: false }))]);
    if (isVariant(cases.book)) return;
    // The crop of the shown layout goes behind the others when it is saved again, which counts as a change.
    const shown = sheet(project, turned).definition;
    cases.addSteps('order of the crops', [stored((project) => { sheet(project, turned).boxes[box] = { photo: photos[0], params: {}, crops: { [shown]: { centerX: .25, centerY: .5, zoom: 2 }, zebra: { centerX: .1, centerY: .2, zoom: 3 } }, focus: { centerX: .25, centerY: .5 } }; }),
      applying(crop({ spread: turned, box }, .25, .5, 2)), applying(crop({ spread: turned, box }, .25, .5, 2)), 'undo']);
  }

  if (name === 'starter') {
    cases.addSteps('layout gone', [stored((project) => { sheet(project, turned).definition = 'dropped'; }), applying(crop({ spread: turned, box: 'hero' }, .1, .2, 3))]);
    // Together with commands for the spread itself: each crop is saved for the layout there is at that moment.
    const ids = project.spreads.map(({ id }) => id), wide = { spread: 'coast', box: 'hero' };
    cases.add('other layout', [crop(wide, .1, .2, 3), { op: 'switch_layout', spread: 'coast', definition: 'panorama' }, crop(wide, .3, .4, 2, { rotation: 90 })], 'undo', 'redo');
    cases.add('moved spread', [crop(wide, .1, .2, 3), { op: 'move_spread', spread: 'coast', after: ids[4] }, crop(wide, .3, .4, 2)], 'undo', 'redo');
    cases.add('new spread', [{ op: 'insert_spread', definition: 'opener', after: ids[0], ref: 'new', boxes: { hero: { photo: photos[0] } } }, crop({ spread: '$new', box: 'hero' }, .1, .2, 3)], 'undo', 'redo');
  }
  if (name !== 'everything') return;
  const at = (spread: string, box: string, page?: string) => ({ spread, box, ...(page ? { page } : {}) }), over = sheet(project, 'days-over').sets.days;
  for (const [address, more] of [[at('days', sheet(project, 'days').sets.days[2]), { rotation: 90 }], [at('days-over', over[5]), {}], [at('every', 'hero'), { rotation: 0 }], [at('every', 'hero'), { mirror: false }], [at('every', 'hero'), {}], [at('pages', 'hero', 'left'), { mirror: true }],
    [at('half', sheet(project, 'half').pages.right.sets.strip[0], 'right'), {}]] as const) cases.add('stored content', [crop(address, .2, .7, 2, more)], 'undo');
  for (const address of [at('odd', 'hero'), at('odd', 'body'), at('unlisted', 'hero'), at('days', 'days'), at('half', 'hero', 'right'), at('half', 'hero', 'left')]) cases.add('refused', [crop(address, .2, .7, 2)]);
};

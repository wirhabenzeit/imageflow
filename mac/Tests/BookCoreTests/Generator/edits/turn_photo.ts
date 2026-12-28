import type { MakeCases } from './cases';
import { applying, hasCover, placesOf, sheet, stored, whole } from './boxes';

export const turn_photo: MakeCases = (cases) => {
  const op = 'turn_photo', { project, photoIndex } = cases.open().book, photos = Object.keys(photoIndex), all = placesOf(project, cases.book.template), name = cases.book.name;
  const photo = all.find(({ state }) => state?.photo), text = all.find(({ state }) => state?.text), bys = ['left', 'right', 'flip-horizontal', 'flip-vertical'];
  const by = (address: object, how: string) => ({ op, ...address, by: how });
  if (name === 'starter') {
    const a = { op, spread: 'a', box: 'b' };
    for (const operation of [a, { ...a, by: 'up' }, { ...a, by: 90 }, { ...a, by: null }, { ...a, by: 'Left' }, { ...a, by: 'left', rotation: 90 }, { ...a, by: 'left', page: 'middle' },
      { op, box: 'b', by: 'left' }, { op, cover: true, spread: 'a', box: 'b', by: 'left' }]) cases.add('malformed', [operation]);
  }

  if (!photo) return;
  // Each way, and back: four quarter turns and two flips of a kind leave the photo as it stood.
  for (const how of bys) cases.add('turn', [by(photo.address, how)], 'undo', 'redo');
  cases.add('round', [by(photo.address, 'right'), by(photo.address, 'right'), by(photo.address, 'right'), by(photo.address, 'right')]);
  cases.add('round', [by(photo.address, 'flip-vertical'), by(photo.address, 'flip-vertical')], [by(photo.address, 'left'), by(photo.address, 'right')]);

  cases.add('refused', [by(photo.address, 'left'), by({ ...photo.address, box: 'herp' }, 'left')]);
  cases.add('refused', [{ op: 'clear_box', ...photo.address }, by(photo.address, 'left')]);
  if (text) cases.add('refused', [by(text.address, 'left')]);
  // The default cover has a box but no photo.
  cases.add('cover', [by({ cover: true, box: 'hero' }, 'right')]);
  if (hasCover(cases)) cases.add('cover', [{ op: 'assign_source', cover: true, box: 'hero', kind: 'photo', source: photos[0] }, by({ cover: true, box: 'hero' }, 'flip-horizontal')], 'undo');

  // The crops of all layouts and the focus follow, and each step rounds. What a newer version saved with a crop stays.
  const turned = whole(cases), box = all.find(({ address }) => address.spread === turned)?.address.box;
  if (!box) return;
  const start = (project: any) => { sheet(project, turned).boxes[box] = { photo: photos[0], params: {}, focus: { centerX: .33335, centerY: .00005 },
    crops: { zebra: { centerX: .123456, centerY: .98765, zoom: 1.23456, newer: 1 }, 7: { centerX: 0, centerY: 1, zoom: 1 } }, rotation: 90, mirror: true }; };
  const path = name === 'starter' ? bys.flatMap((first) => bys.map((second) => [first, second])).flat() : cases.random.some(bys, 3);
  cases.addSteps('crops follow', [stored(start), ...path.map((how) => applying(by({ spread: turned, box }, how))), 'undo', 'redo']);
  // Several in a batch, and together with a crop: a mistake in one shows after the last.
  cases.addSteps('crops follow', [stored(start), applying(...bys.map((how) => by({ spread: turned, box }, how)), { op: 'set_crop', spread: turned, box, centerX: .2, centerY: .7, zoom: 2 }, by({ spread: turned, box }, 'left')), 'undo']);
};

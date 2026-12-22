// The photos the book lists.
import type { MakeMerges } from './cases';

export const photo: MakeMerges = (cases) => {
  const { add, edits: { ids, p0, cmd, raw, param, assign, photoBoxes, list, aside, cover, withCover, photo, without, added, own, prepared } } = cases;
  const lightroom = (n: string, more = {}) => ({ lightroom: { catalog: 'CATALOG-0001', uuid: 'UUID-0000-' + n, ...more } }), apple = (n: string, more = {}) => ({ photos: { cloud: 'cloud:00' + n + ':xyz', ...more } });
  add('added-on-both', [added('merge_one', own)], [added('merge_two', own)]); add('same-id-added', [added('merge_one', own)], [added('merge_one', { path: 'photos/other.jpg', title: 'Quay' })]);
  add('removed-and-placed', [without('merge_photo')], [assign(photoBoxes[0] ?? { spread: ids[0], box: 'merge_box' }, { photo: 'merge_photo' })], prepared);
  add('removed-and-named-by-parameter', [without('merge_photo')], [param(ids[0], 'merge_a', 'merge_photo')], prepared); add('removed-and-in-list', [without('merge_photo')], [list({ id: 'a', pic: 'merge_photo', n: 1 })], prepared);
  add('removed-and-edited', [without('merge_photo')], [photo('merge_photo', { title: 'Edited' })], prepared); add('removed-on-both', [without('merge_photo')], [without('merge_photo')], prepared);
  add('removed-edited-and-placed', [without('merge_photo')], [photo('merge_photo', { title: 'Edited' }), assign({ spread: ids[0], box: 'merge_box' }, { photo: 'merge_photo', mirror: true }), aside('x')], [...prepared, raw((p) => { p.params.merge_a = 'merge_photo'; })]);
  add('metadata', [photo('merge_photo', { title: 'One' })], [photo('merge_photo', { title: 'Two', caption: 'new' })], prepared); add('metadata-fields', [photo('merge_photo', { title: 'One' })], [photo('merge_photo', { credit: 'Me', altText: 'é' })], prepared);
  add('metadata-removed', [photo('merge_photo', { title: undefined })], [photo('merge_photo', { title: 'Two' })], prepared); add('commands', [cmd({ op: 'set_photo_metadata', photo: p0, values: { title: 'One' } })], [cmd({ op: 'set_photo_metadata', photo: p0, values: { title: 'Two', caption: 'new' } })]);
  add('relinked-and-titled', [photo('merge_photo', { path: '/Volumes/a/merge.jpg', linked: true })], [photo('merge_photo', { title: 'Two' })], prepared); add('sources', [photo('merge_photo', { path: 'photos/a.jpg' })], [photo('merge_photo', { path: 'photos/b.jpg' })], prepared);
  add('linked-paths', [photo('merge_photo', { path: '/a/x.jpg' })], [photo('merge_photo', { path: '/b/y.jpg', title: 'Two' })], [added('merge_photo', { path: '/c/z.jpg', linked: true })]);
  add('lightroom', [photo('merge_photo', { ...lightroom('0002'), title: 'L' })], [photo('merge_photo', { ...lightroom('0003', { name: 'x.dng' }) })], [added('merge_photo', lightroom('0001'))]); add('lightroom-name', [photo('merge_photo', lightroom('0001', { name: 'a.dng' }))], [photo('merge_photo', { title: 'Two' })], [added('merge_photo', lightroom('0001'))]);
  add('apple', [photo('merge_photo', { ...apple('2', { local: 'LOCAL-0001/L0' }) })], [photo('merge_photo', { ...apple('3', { name: 'x.heic' }), caption: 'c' })], [added('merge_photo', apple('1'))]); add('provider-changed', [added('merge_photo', { ...lightroom('0009'), title: 'Harbour' })], [photo('merge_photo', { title: 'Two', future: 1 })], prepared);

  // A photo that is taken out by a choice, wherever the book shows it: on the cover, set aside, in a parameter.
  add('removed-from-the-cover', [without('merge_photo')], [photo('merge_photo', { title: 'Edited' })], [...prepared, cover((c) => { c.boxes.hero = { photo: 'merge_photo', crops: { wide: { centerX: .5, centerY: .5, zoom: 2 } }, focus: { centerX: .5, centerY: .5 }, rotation: 90, mirror: true, params: { pic: 'merge_photo', kept: 1 } }; c.params.pic = 'merge_photo'; c.elements.spine.params.pic = 'merge_photo'; })]);
  add('removed-and-placed-on-the-cover', [without('merge_photo')], [cover((c) => { c.boxes.hero.photo = 'merge_photo'; })], [...prepared, ...withCover]);
  // An entry that is a file and names, for a newer version, something in Lightroom: with the sides' halves it is neither.
  add('merged-into-none', [added('merge_photo', { title: 'Harbour', ...lightroom('0002') })], [photo('merge_photo', { lightroom: 6 })], [added('merge_photo', { ...own, lightroom: 5 })]);
};

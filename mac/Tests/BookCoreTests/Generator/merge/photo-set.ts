// Photo sets.
import type { MakeMerges } from './cases';
import type { Edit, Version } from './edits';
import type { Json } from '../shared';

export const photoSet: MakeMerges = (cases) => {
  const { add, edits: { raw, shown, set } } = cases;
  const pics = [set('a', 'b', 'c')], item = (k: string, change: (b: Json) => void): Edit => raw((p) => change(shown(p.spreads[0]).boxes['pics-' + k]));
  add('add-on-both', [set('a', 'x', 'b', 'c')], [set('a', 'b', 'c', 'y')], pics); add('order-on-both', [set('b', 'c', 'a')], [set('b', 'a', 'c')], pics);
  add('remove-and-edit', [set('a', 'c')], [item('b', (b) => { b.params.merge_a = 1; })], pics); add('remove-and-move', [set('a', 'c')], [set('b', 'a', 'c')], pics);
  add('cleared-item', [raw((p) => { const s = shown(p.spreads[0]); s.sets.pics = ['pics-a', 'pics-c']; s.boxes['pics-b'] = { params: { kept: 1 } }; })], [item('b', (b) => { b.params.merge_a = 1; })], pics);
  add('emptied', [set()], [set('a', 'b', 'c', 'x')], pics); add('made-on-both', [set('a', 'b')], [set('b', 'c')]);
  add('photo-removed', [raw((p, photos) => { set('a', 'b')({ files: { project: p } } as Version); delete photos.merge_photo; })], [raw((_p, photos) => { photos.merge_photo.title = 'Edited'; }), item('c', (b) => { b.params.merge_a = 1; })], [raw((_p, photos) => { photos.merge_photo = { path: 'photos/merge.jpg' }; }), set('a', 'b', 'c'), item('c', (b) => { b.photo = 'merge_photo'; })]);
};

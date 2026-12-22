// Both sides edit, nothing collides.
import type { MakeMerges } from './cases';

export const disjoint: MakeMerges = (cases) => {
  const { add, edits: { ids, photoIds, cmd, raw, shown, param, box, assign, photoBoxes, targets }, random: { pick, shuffle } } = cases;
  const two = () => shuffle(ids).slice(0, 2) as [string, string];
  for (let i = 0; i < 4; i++) { const [x, y] = two(); add('spreads', [param(x, 'merge_a', i)], [param(y, 'merge_a', 'é' + i)]); add('parameters-of-one-spread', [param(x, 'merge_a', 1.5)], [param(x, 'merge_b', true)]); }
  for (let i = 0; i < 4 && targets.length > 1; i++) { const [x, y] = shuffle(targets); add('declared-parameters', [cmd({ ...x.op, value: pick(x.values) })], [cmd({ ...y.op, value: pick(y.values) })]); }
  { const [x, y] = [photoBoxes[0], photoBoxes.at(-1)!]; if (x) { add('boxes', [assign(x, { photo: pick(photoIds) })], [box(y, (b) => { b.focus = { centerX: .25, centerY: .75 }; })]); add('crop-and-parameter', [box(x, (b) => { b.crops = { ...b.crops, wide: { centerX: .5, centerY: .5, zoom: 2 } }; })], [box(x, (b) => { b.params.merge_a = 2; })]); add('crop-and-mirror', [box(x, (b) => { b.mirror = true; })], [box(x, (b) => { b.rotation = 90; })]); } }
  add('title-and-spread', [cmd({ op: 'set_title', title: 'Another title' })], [param(ids[0], 'merge_a', 1)]);
  add('elements', [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 1 } }; })], [raw((p) => { shown(p.spreads[0]).elements.merge_y = { params: { a: 1 } }; })]);
};

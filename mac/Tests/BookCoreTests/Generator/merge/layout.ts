// Layouts, and spreads shown as pages.
import type { MakeMerges } from './cases';

export const layout: MakeMerges = (cases) => {
  const { add, edits: { ids, photoIds, cmd, raw, param, box, assign, photoBoxes, switches, remove, definition, page }, random } = cases;
  const { pick } = random;
  const some = switches(random);
  for (const op of some.slice(0, 9)) {
    add('switch-and-parameter', [cmd(op)], [param(op.spread, 'merge_a', 1)]);
    const at = photoBoxes.find((b) => b.spread === op.spread);
    if (at) { add('switch-and-replace', [cmd(op)], [assign(at, { photo: pick(photoIds) })]); add('switch-and-crop', [cmd(op)], [box(at, (b) => { b.focus = { centerX: .1, centerY: .2 }; })]); }
    const other = some.find((o) => o.spread === op.spread && o.definition !== op.definition);
    if (other) add('switch-on-both', [cmd(op)], [cmd(other)]);
  }
  add('definitions', [definition(ids[0], 'merge_one')], [definition(ids[0], 'merge_two')]);
  add('definition-and-remove', [definition(ids[1], 'merge_one')], [remove(ids[1])]);
  add('split-on-both', [page('left', 1)], [page('right', 2)]);
  add('split-same-page', [page('left', 1)], [page('left', 2)]);
  add('split-and-merge', [raw((p) => { delete p.spreads[0].split; })], [page('left', 2)], [page('left', 1), page('right', 1)]);
  add('page-removed', [raw((p) => { delete p.spreads[0].pages.left; })], [page('left', 2)], [page('left', 1), page('right', 1)]);
};

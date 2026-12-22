// The cover.
import type { MakeMerges } from './cases';

export const cover: MakeMerges = (cases) => {
  const { add, edits: { ids, p1, cmd, param, targets, cover, withCover, noCover } } = cases;
  add('one-side', [cover((c) => { c.params.tone = 'light'; })], [param(ids[0], 'merge_a', 1)], withCover);
  add('both-parameters', [cover((c) => { c.params.tone = 'light'; })], [cover((c) => { c.params.size = 2; })], withCover);
  add('both-same-parameter', [cover((c) => { c.params.tone = 'light'; })], [cover((c) => { c.params.tone = 'red'; })], withCover);
  add('both-boxes', [cover((c) => { c.boxes.hero.photo = p1; })], [cover((c) => { c.boxes.hero.crops = { wide: { centerX: .5, centerY: .5, zoom: 1.5 } }; })], withCover);
  add('added-on-one', [cover(() => {})], [param(ids[0], 'merge_a', 1)], [noCover]);
  add('added-on-both', [cover(() => {})], [cover((c) => { c.params.tone = 'red'; c.params.extra = 1; })], [noCover]);
  add('removed-and-edited', [noCover], [cover((c) => { c.params.tone = 'red'; })], withCover);
  add('layouts', [cover((c) => { c.definition = 'merge_one'; })], [cover((c) => { c.definition = 'merge_two'; c.elements.spine.params.size = 11; })], withCover);
  const coverTargets = targets.filter(({ op }) => op.scope === 'cover' || op.cover); if (coverTargets.length > 1) add('declared', [cmd({ ...coverTargets[0].op, value: coverTargets[0].values[1] })], [cmd({ ...coverTargets[1].op, value: coverTargets[1].values[1] })], [noCover]);
};

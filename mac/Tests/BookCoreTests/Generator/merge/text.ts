// Text bodies.
import type { MakeMerges } from './cases';
import type { Json } from '../shared';
import { textBodies } from './bodies';

export const text: MakeMerges = (cases) => {
  const { add, edits: { text, refs } } = cases;
  const bodies = textBodies(cases.edits);
  for (const [label, x, y, base] of bodies) add(label, [text(x)], [text(y)], base !== undefined ? [text(base)] : []);
  add('without-the-bodies', [text('one'), (v) => { (v as Json).noTexts = true; }], [text('two')]);
  add('edited-and-removed', [text('Edited.\n')], [refs('texts', 'merge_notes', undefined)]);
};

// Versions no build writes, whose merge the schema refuses.
import type { MakeMerges } from './cases';

export const invalid: MakeMerges = (cases) => {
  const { add, edits: { ids, param } } = cases;
  add('project', [param(ids[0], 'merge_a', 1)], [param(ids[1], 'merge_a', 1)], [], (p) => { p.title = '  '; });
  add('spread', [param(ids[0], 'merge_a', 1)], [], [], (p) => { p.spreads[2].split = true; delete p.spreads[2].pages; p.spreads[2].sets = { pics: ['none'] }; });
};

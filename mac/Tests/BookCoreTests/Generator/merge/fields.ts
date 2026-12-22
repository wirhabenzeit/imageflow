// Book fields, and keys this version does not know.
import type { MakeMerges } from './cases';

export const fields: MakeMerges = (cases) => {
  const { add, edits: { raw, field } } = cases;
  add('title', [field('title', 'One')], [field('title', 'Two')]); add('import-mode', [field('importMode', 'link')], [field('importMode', 'copy')]); add('format', [field('format', 'merge_one')], [field('format', 'merge_two')]);
  add('unknown-keys', [field('future', { a: 1 }), field('later', 1)], [field('future', { a: 2 }), field('2030', [])]); add('template-version', [raw((p) => { p.template.version = '98'; })], [raw((p) => { p.template.version = '99'; p.template.origin = 'x'; })]); add('template-replaced', [raw((p) => { p.template.id = 'merge_other'; })], [field('title', 'Two')]); add('template-replaced-on-both', [raw((p) => { p.template.id = 'merge_other'; })], [raw((p) => { p.template.id = 'merge_other'; })]);
  add('spread-unknown-key', [raw((p) => { p.spreads[0].future = 1; })], [raw((p) => { p.spreads[0].future = 2; p.spreads[0].later = {}; })]);
};

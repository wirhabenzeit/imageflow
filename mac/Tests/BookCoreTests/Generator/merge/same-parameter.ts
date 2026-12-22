// The same value on both sides.
import type { MakeMerges } from './cases';

export const sameParameter: MakeMerges = (cases) => {
  const { add, edits: { ids, cmd, raw, shown, param, targets }, random: { pick } } = cases;
  for (const [label, x, y] of [['equal', 5, 5], ['numbers', 5, 7], ['strings', 'Old harbour', 'New  harbour\nand a longer line to cut, é'], ['cut-in-emoji', 'a'.repeat(34) + '😀😀', 'e\u0301'.repeat(20)], ['removed', undefined, 7], ['types', true, 'true'], ['composed', 'é', 'e\u0301'], ['float', .1 + .2, .3], ['lists', [{ n: 1 }], [{ n: 2 }]]] as const) {
    const id = pick(ids); add(label, [param(id, 'merge_a', x)], [param(id, 'merge_a', y)], [param(id, 'merge_a', 1)]);
  }
  for (let i = 0; i < 5 && targets.length; i++) { const x = pick(targets); add('declared', [cmd({ ...x.op, value: x.values[0] })], [cmd({ ...x.op, value: x.values[1] })]); }
  add('book', [raw((p) => { p.params.merge_a = 'x'; })], [raw((p) => { p.params.merge_a = 'y'; })]);
  add('added-on-both', [raw((p) => { p.params['7'] = 1; p.params.merge_z = 1; })], [raw((p) => { p.params['7'] = 1; p.params['3'] = 2; })]);
  add('element', [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 2 } }; })], [raw((p) => { delete shown(p.spreads[0]).elements.merge_x; })], [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 1 } }; })]);
  add('element-both', [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 2 }, more: 1 }; })], [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 3 }, more: 2 }; })], [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 1 } }; })]);
};

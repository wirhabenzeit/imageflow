// What a box holds, and how.
import type { MakeMerges } from './cases';

export const box: MakeMerges = (cases) => {
  const { add, edits: { ids, photoIds, raw, spreadOf, shown, box, assign, photoBoxes, refs }, random: { shuffle } } = cases;
  for (const at of shuffle(photoBoxes).slice(0, 2)) {
    const crop = (zoom: number, x: number) => box(at, (b) => { b.crops = { wide: { centerX: x, centerY: 1 / 3, zoom } }; });
    add('replace-on-both', [assign(at, { photo: photoIds[0] })], [assign(at, { photo: photoIds[1] ?? photoIds[0] })]);
    add('replace-and-crop', [assign(at, { photo: photoIds.at(-1) })], [crop(2, .5)]);
    add('crop-on-both', [crop(1.125, .125)], [crop(2.675, .005)]); add('crop-ties', [crop(1.375, .145)], [crop(19.995, .285)]);
    add('focus-on-both', [box(at, (b) => { b.focus = { centerX: .145, centerY: .5 }; })], [box(at, (b) => { b.focus = { centerX: .555, centerY: 1 }; })]);
    add('clear-and-replace', [assign(at, {})], [assign(at, { photo: photoIds[0] })]);
    add('photo-and-text', [assign(at, { text: 'merge_notes' })], [assign(at, { photo: photoIds[0] })]);
    add('removed-and-edited', [raw((p) => { delete shown(spreadOf(p, at.spread)).boxes[at.box]; })], [crop(3, .5)]);
    add('unknown-key', [box(at, (b) => { b.future = { a: 1 }; })], [box(at, (b) => { b.future = { a: 2 }; b.later = [1]; })]);
    add('parameter', [box(at, (b) => { b.params.merge_a = 1; })], [box(at, (b) => { b.params.merge_a = 2; })]);
  }
  { const at = { spread: ids[0], box: 'merge_box' }, second = refs('texts', 'merge_second', 'texts/merge-second.md'), third = refs('texts', 'merge_third', 'texts/merge-third.md');
    add('another-text-on-both', [assign(at, { text: 'merge_second' })], [assign(at, { text: 'merge_third' })], [second, third, assign(at, { text: 'merge_notes' })]);
    add('text-on-both', [assign(at, { text: 'merge_second' })], [assign(at, { text: 'merge_notes' })], [second]);
    add('text-replaced-and-cleared', [assign(at, { text: 'merge_second' })], [assign(at, {})], [second, assign(at, { text: 'merge_notes' })]); }
};

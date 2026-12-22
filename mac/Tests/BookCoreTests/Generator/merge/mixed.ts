// Several edits a side, of every kind. They are listed here and not drawn from the other families, so that those can grow.
// An edit that does not apply after the others is left out.
import { clone } from '../shared';
import type { Json } from '../shared';
import { textBodies } from './bodies';
import type { MakeMerges } from './cases';
import type { Edit } from './edits';

export const mixed: MakeMerges = ({ add, edits, random, mixed: count }) => {
  const { int, pick, shuffle, some } = random;
  const { ids, photoIds, p0, p1, note, data, cmd, raw, text, shown, param, box, assign, photoBoxes, targets, list, move, remove, insert, definition, page, set, aside, cover, noCover, photo, added, own, refs, blob, field, tpl } = edits;
  const photoBox = () => pick(photoBoxes), element = (id: string, params: Json) => raw((p) => { shown(p.spreads[0]).elements[id] = { params }; });
  const pool: Edit[] = [
    ...ids.flatMap((id, n) => [param(id, 'merge_a', n), param(id, 'merge_a', 'é' + n), param(id, 'merge_b', n % 2 === 0), param(id, 'merge_a', undefined)]),
    ...some(targets, 16).map(({ op, values }) => cmd({ ...op, value: pick(values) })), ...edits.switches(random).slice(0, 10).map((op) => cmd(op)),
    ...Array.from({ length: 6 }, () => { const [a, b] = shuffle(ids); return move(a, b); }), move(ids[1], null), move(ids[2], null), remove(pick(ids)), remove(pick(ids)), cmd({ op: 'remove_spread', spread: pick(ids) }), raw((p) => { p.spreads.reverse(); }),
    insert('merge_new', ids[0]), insert('merge_new', ids[2]), insert('merge_new2', 'merge_new'), insert('merge_other', ids[1]), insert('merge_other', null),
    definition(ids[0], 'merge_one'), definition(ids[0], 'merge_two'), definition(ids[1], 'merge_one'), page('left', 1), page('left', 2), page('right', 2), raw((p) => { delete p.spreads[0].split; }),
    ...(photoBoxes.length ? Array.from({ length: 5 }, () => [assign(photoBox(), { photo: pick(photoIds) }), assign(photoBox(), {}), assign(photoBox(), { text: 'merge_notes' }), box(photoBox(), (b) => { b.crops = { ...b.crops, wide: { centerX: .5, centerY: 1 / 3, zoom: 2 } }; }),
      box(photoBox(), (b) => { b.focus = { centerX: .25, centerY: .75 }; }), box(photoBox(), (b) => { b.rotation = 90; }), box(photoBox(), (b) => { b.mirror = true; }), box(photoBox(), (b) => { b.params.merge_a = 1; }), box(photoBox(), (b) => { b.future = { a: 1 }; })]).flat() : []),
    set('a', 'b'), set('b', 'c'), set('b', 'a', 'x'), set(), aside('x'), aside('x', 'y'), aside('x', 'x'), aside(), element('merge_x', { a: 1 }), element('merge_x', { a: 2 }), element('merge_y', { a: 1 }),
    list({ id: 'a', n: 1 }, { id: 'b', n: 1 }), list({ id: 'b', n: 4 }, { id: 'c', n: 1 }), list(), raw((p) => { p.params.merge_a = 'x'; }), raw((p) => { p.params['7'] = 1; p.params['3'] = 2; }),
    cover((c) => { c.params.tone = 'light'; }), cover((c) => { c.params.tone = 'red'; c.params.size = 2; }), cover((c) => { c.boxes.hero = { photo: p1, params: {} }; }), cover((c) => { c.definition = 'merge_one'; }), noCover,
    added('merge_one', own), added('merge_one', { path: 'photos/other.jpg', title: 'Quay' }), added('merge_two', own), photo(p0, { title: 'One' }), photo(p0, { title: 'Two', caption: 'new' }), photo(p1, { credit: 'Me' }), cmd({ op: 'set_photo_metadata', photo: p1, values: { title: 'Two' } }),
    refs('texts', 'merge_notes', undefined), refs('texts', 'merge_notes', note.replace('merge', 'one')), refs('texts', 'merge_notes', { path: note, dialect: 'one' }), refs('texts', 'merge_notes', { path: '/a/b.md', linked: true }), refs('texts', 'merge_new', 'texts/one-notes.md'),
    refs('files', 'merge_data', undefined), refs('files', 'merge_data', { path: '/c/d.md', linked: true }), refs('files', 'merge_new', data.replace('merge', 'one')), blob('one'), blob('two'),
    field('title', 'One'), field('title', 'Two'), cmd({ op: 'set_title', title: 'Another title' }), field('importMode', 'link'), field('format', 'merge_one'), field('future', { a: 1 }), field('future', { a: 2 }), field('2030', []),
    raw((p) => { p.template.version = '98'; }), raw((p) => { p.template.version = '99'; p.template.origin = 'x'; }), raw((p) => { p.spreads[0].future = 1; }), raw((p) => { p.spreads[0].later = {}; }),
    tpl('template/index.tsx', 'a'), tpl('template/index.tsx', 'b'), tpl('template/lib/map.ts'), tpl('template/é.ts', 'a'),
  ];
  const attempt = (edit: Edit): Edit => (v) => { const next = clone(v); try { edit(next); edits.checked(next); } catch { return; } Object.assign(v, next); };
  const bodies = textBodies(edits);
  for (let i = 0; i < count; i++) {
    const side = () => Array.from({ length: i % 2 ? 2 + int(5) : 8 + int(18) }, () => attempt(pick(pool)));
    add(i % 2 ? 'few' : 'many', [...side(), text(pick(bodies)[1])], [...side(), text(pick(bodies)[2])]);
  }
};

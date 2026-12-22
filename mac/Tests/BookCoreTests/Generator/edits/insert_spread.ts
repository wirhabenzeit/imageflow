import { History } from './cases';
import type { MakeCases } from './cases';
import { initialContent, layoutsOf } from './inserts';
import type { Op } from './operations';
import type { Json } from '../shared';
import { refusedValues } from './values';

export const insert_spread: MakeCases = (cases) => {
  const op = 'insert_spread', { book: { template }, random } = cases, book = cases.open().book, { project } = book, ids = project.spreads.map(({ id }) => id), { all, spreads, pages, fitting } = layoutsOf(template);
  const layout = fitting[0], definition = layout.id, one = { op, definition }, photo = Object.keys(book.photoIndex)[0], text = Object.keys(project.texts)[0], place = { centerX: .5, centerY: .5, zoom: 1 };
  const insert = (layout: Json, more: Op = {}): Op => ({ op, definition: layout.id, ...more });
  for (const operation of [{ op }, { op, definition: 5 }, { op, definition: 'a b' }, { ...one, more: 1 }, { ...one, ref: null }, { ...one, ref: 'a b' }, { ...one, ref: '$a' }, { ...one, ref: '' }, { ...one, after: 5 }, { ...one, after: 'a b' }, { ...one, after: '$' },
    { ...one, params: null }, { ...one, params: [] }, { ...one, params: 'x' }, { ...one, params: { 'a b': 1 } }, { ...one, params: { a: null } }, { ...one, params: { a: { b: 1 } } }, { ...one, params: { a: [1] } }, { ...one, params: { 'a b': null } },
    { ...one, boxes: [] }, { ...one, boxes: { hero: 5 } }, { ...one, boxes: { 'a b': {} } }, { ...one, boxes: { hero: { photo: 5 } } }, { ...one, boxes: { hero: { photo, text } } }, { ...one, boxes: { hero: { crops: {} } } }, { ...one, boxes: { hero: { text, focus: { centerX: 0, centerY: 0 } } } },
    { ...one, boxes: { hero: { photo, rotation: 90 } } }, { ...one, boxes: { hero: { params: { a: null } } } }, { ...one, boxes: { hero: { photo, text, more: 1 } } },
    ...[{ centerX: 2 }, { centerX: -.1 }, { centerY: '0' }, { zoom: .5 }, { zoom: 21 }, { zoom: null }, { more: 1 }].map((wrong) => ({ ...one, boxes: { hero: { photo, crops: { wide: { ...place, ...wrong } } } } })),
    { ...one, boxes: { hero: { photo, crops: { 'a b': place } } } }, { ...one, boxes: { hero: { photo, focus: { centerX: .5 } } } }, { ...one, boxes: { hero: { photo, focus: { centerX: .5, centerY: 1.5 } } } }, { ...one, boxes: { hero: { photo, focus: place } } },
    { ...one, elements: null }, { ...one, elements: { a: null } }, { ...one, elements: { a: { more: 1 } } }, { ...one, elements: { a: { params: 5 } } }, { ...one, elements: { 'a b': {} } }]) cases.add('malformed', [operation]);
  // Keys that are names in JavaScript: zod leaves out the first, whatever it holds.
  for (const params of ['{"__proto__":{"a":1}}', '{"constructor":1}', '{"toString":true}']) cases.add('name of JavaScript', [{ ...one, params: JSON.parse(params) }]);
  for (const boxes of ['{"__proto__":5}', '{"constructor":{}}']) cases.add('name of JavaScript', [{ ...one, boxes: JSON.parse(boxes), elements: JSON.parse('{"__proto__":5}') }]);

  // What the layout does not take.
  for (const wrong of ['no_such_layout', definition.slice(0, -1) + 'z', 'toString']) cases.add('refused', [{ op, definition: wrong }]);
  for (const operation of [{ ...one, params: { no_parameter: 1 } }, { ...one, boxes: { no_box: {} } }, { ...one, boxes: { no_box: { photo } } }, { ...one, elements: { no_element: {} } }, { ...one, after: 'no_such_spread' }, { ...one, after: '$none' }]) cases.add('refused', [operation]);
  // The first box of each kind there is, with its kind of content and with the other.
  for (const type of ['photo', 'markdown', 'photoSet']) {
    const holder = all.find(({ boxes }) => Object.values<Json>(boxes).some((box) => box.type === type)), id = holder && Object.entries<Json>(holder.boxes).find(([, box]) => box.type === type)![0], other = all.find(({ span, boxes }) => span !== holder?.span && boxes[id]?.type === 'photo'), bare = all.find(({ span, boxes }) => span === holder?.span && !boxes[id]);
    if (holder) for (const box of [{}, { photo }, { text }, { photo: 'no_photo' }, { text: 'no_text' }, { params: { no_parameter: 1 } }, { photo, crops: { no_layout: place } }, { photo, crops: { [holder.id]: place, ...(other ? { [other.id]: place } : {}) } }, ...(bare ? [{ photo, crops: { [bare.id]: place } }] : [])]) cases.add('box ' + type, [insert(holder, { boxes: { [id]: box }, after: ids[0] })]);
  }
  for (const holder of fitting) for (const [key, param] of random.some(Object.entries<Json>(holder.parameters), 2)) cases.add('refused value', [insert(holder, { params: { [key]: random.pick(refusedValues(param)) } })]);

  // Every layout at every kind of place, empty and with contents.
  const places: Op[] = [{}, { after: null }, { after: ids[0] }, { after: ids.at(-2) }, { after: ids.at(-1) }];
  for (const layout of [...random.some(spreads, 3), ...random.some(pages, 3)]) for (const place of places) cases.add('place', [insert(layout, place)], 'undo', 'redo');
  for (const layout of all) cases.add('contents', [insert(layout, { after: ids[0], ...initialContent(random, layout, book) })], 'undo', 'redo');
  for (const layout of random.some(fitting, 4)) cases.add('some contents', [insert(layout, { ...initialContent(random, layout, book, .5) })], 'undo');
  // Pages without a side of their own, and with the one that no longer opens or closes the book.
  for (const layout of [pages.find(({ sides }) => !sides), pages.find(({ sides }) => sides?.join() === 'left'), pages.find(({ sides }) => sides?.join() === 'right')]) if (layout) {
    for (const [removed, after] of [[ids[0], null], [ids.at(-1), ids.at(-2)]]) cases.add('a missing end', [{ op: 'remove_spread', spread: removed }, insert(layout, { after })], 'undo', 'redo');
    for (const [removed] of [[ids[0]], [ids.at(-1)]]) cases.add('a missing end', [{ op: 'remove_spread', spread: removed }, insert(layout)], 'undo');
  }
  // The first spreads of an empty book.
  for (const layout of [spreads[0], pages[0]]) if (layout) for (const after of [undefined, null]) {
    cases.add('an empty book', ids.map((spread) => ({ op: 'remove_spread', spread })), [insert(layout, after === undefined ? {} : { after })], [insert(layout)], [insert(spreads[0] ?? layout)], 'undo', 'undo', 'undo', 'undo', 'redo', 'redo');
  }

  // Several in a batch, and what later operations do with them. The bytes of an ID that is there already give it again.
  const at = { after: ids[0] };
  cases.add('several', [insert(layout, { ...at, ref: 'a' }), insert(layout, { after: '$a', ref: 'b' }), insert(layout, { after: '$a' })], 'undo', 'redo');
  cases.add('several', [insert(layout, { ...at, ref: 'z' }), insert(layout, { ...at, ref: '10' }), insert(layout, { ...at, ref: '9' })], 'undo');
  cases.addSteps('an ID twice', [{ apply: [insert(layout, at)], random: 0 }, { apply: [insert(layout, at)], random: 0 }, { apply: [insert(layout, { ...at, ref: 'a' })], random: 0 }, { apply: [insert(layout, at)], random: 40 }]);

  for (let n = 0; n < 3; n++) {
    const history = new History(cases.open());
    for (let i = 0; i < 14; i++) {
      const now = history.session.book, r = random.next(), chosen = random.pick(fitting);
      if (r < .4) history.apply([insert(chosen, { ...(now.project.spreads.length && random.next() < .7 ? { after: random.pick(now.project.spreads).id } : {}), ref: 'new', ...initialContent(random, chosen, now, .5) }), ...(random.next() < .5 ? [{ op: 'move_spread', spread: '$new', after: ids[0] }] : [])]);
      else if (r < .6) history.apply([random.pick([...cases.pick.moves(now.project).slice(0, 10), ...cases.pick.parameters(now.project, 6), { op: 'remove_spread', spread: random.pick(now.project.spreads).id }])]);
      else if (r < .85) history.undo(); else history.redo();
    }
    cases.addSteps('history', history.steps);
  }
};

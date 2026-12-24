import type { MakeCases } from './cases';
import { initialContent, layoutsOf } from './inserts';
import type { Op } from './operations';
import { addTried, inner, mixedHistory, noFacingPages, toFacingPages } from './sheets';
import type { Json } from '../shared';

export const insert_page_pair: MakeCases = (cases) => {
  const op = 'insert_page_pair', { random, book: { name, template } } = cases, { book } = cases.open(), ids = book.project.spreads.map(({ id }) => id), { spreads, pages: all } = layoutsOf(template), pages = all.filter(({ sides }) => !sides);
  const pair = (left?: Json, right?: Json, more: Op = {}): Op => ({ op, ...more, pages: { ...(left ? { left } : {}), ...(right ? { right } : {}) } }), definition = pages[0].id, page = { definition }, at = { after: ids[0] }, start = toFacingPages(cases);
  if (name === 'everything') {
    const photo = Object.keys(book.photoIndex)[0];
    for (const operation of [{ op }, { op, pages: null }, { op, pages: [] }, pair(), pair({ params: { flag: true } }), pair({}, { boxes: { hero: {} } }), { op, pages: { left: null } }, { op, pages: { left: page, middle: page } }, { op, pages: { middle: page } }, pair({ definition: 5 }), pair({ definition: null }, page), pair({ definition: '' }),
      pair(page, { definition: 'a b' }), pair({ ...page, id: 'a' }), pair({ ...page, params: { 'a b': 1 } }), pair({ ...page, boxes: { hero: { photo, text: 'x' } } }), pair({ ...page, elements: { a: { more: 1 } } }), pair(page, page, { ref: null }), pair(page, page, { after: 5 }), pair(page, page, { definition }), pair({ definition: 5 }, page, { ref: 5, after: 5 })]) cases.add('malformed', [operation]);
    // Of several things that are wrong the first counts: the left page, then the right one, then the place, then the name.
    for (const operation of [pair({ definition: 'no_such_layout' }), pair(page, { definition: 'phot' }), pair({ definition: 'toString' }), pair({ definition: spreads[0].id }), pair(page, { definition: spreads[0].id }), pair(undefined, { definition: 'leftOnly' }), pair({ definition: 'leftOnly' }, { definition: 'leftOnly' }),
      pair({ params: { flag: true } }, page), pair(page, { boxes: { hero: {} } }), pair(page, { elements: { a: {} } }), pair({ params: { a: 1 } }, { definition: 'no_such_layout' }),
      pair({ definition: 'photo', params: { no_parameter: 1 } }), pair(page, { definition: 'photo', boxes: { no_box: {} } }), pair({ definition: 'photo', boxes: { hero: { text: Object.keys(book.project.texts)[0] } } }), pair({ definition: 'photo', boxes: { hero: { photo: 'no_photo' } } }), pair(page, { definition: 'photo', elements: { no_element: {} } }),
      pair({ definition: 'photo', boxes: { hero: { photo, crops: { [spreads[0].id]: { centerX: .5, centerY: .5, zoom: 1 } } } } }), pair({ definition: 'everything', boxes: { strip: { photo } } }), pair(page, page, { after: 'no_such_spread' }), pair(page, { definition: 'no_such_layout' }, { after: 'no_such_spread' }),
      ...['no_such_layout', 'textPage'].map((crop) => pair({ definition: 'photo', boxes: { hero: { photo, crops: { [crop]: { centerX: .5, centerY: .5, zoom: 1 } } } } })), pair(page, { definition: 'everything', boxes: { body: { text: 'no_text' } } }), pair(page, page, { after: '$none' })]) cases.add('refused', [operation]);
    cases.add('one side only', [pair({ definition: 'leftOnly' }, page, at)], 'undo', 'redo');
    cases.add('name of JavaScript', [pair(JSON.parse('{"params":{"__proto__":1},"boxes":{"__proto__":5}}'), page, at)], 'undo');
  }
  // Refused in a format without facing pages, whatever else is wrong with it.
  addTried(cases, 'place', [pair(page, page)], 'undo', 'redo');
  if (start?.length !== 0) cases.add('no facing pages', [pair({ definition: 'no_such_layout' })]);
  if (!start) { cases.refusedHere = noFacingPages; return; }

  // A side that is left out has no state; one without a layout has an empty one.
  for (const [left, right] of name === 'everything' ? [[page, undefined], [undefined, page], [page, {}], [{}, page]] : [[undefined, page], [page, {}]]) cases.add('blank side', [...start, pair(left, right, at)], 'undo', 'redo');
  for (const [left, right] of [[{}, {}], [{}, undefined], [undefined, {}]] as const) cases.add('two blank pages', [...start, pair(left, right, { ...at, ref: 'a' })], [{ op: 'switch_layout', spread: ids[0], page: 'left', definition }], 'undo', 'undo', 'redo');
  cases.add('two blank pages', [...start, pair({}, {}, { ...at, ref: 'a' }), { op: 'switch_layout', spread: '$a', page: 'right', definition }], 'undo', 'redo');
  for (const after of name === 'everything' ? [null, ids[0], ids[1], ids.at(-2), ids.at(-1)] : [null, ids[1], ids.at(-1)]) addTried(cases, 'place', [...start, pair(page, undefined, { after })], 'undo');
  // Every layout with contents, in the book that has all kinds, on both sides; some elsewhere.
  const filled = (layout: Json, share = 1) => ({ definition: layout.id, ...initialContent(random, layout, book, share) }), chosen = name === 'everything' ? pages : random.some(pages, 2);
  chosen.forEach((layout, n) => addTried(cases, 'contents', [...start, pair(filled(layout), n % 3 ? page : filled(chosen[(n + 1) % chosen.length], .5), at)], 'undo', 'redo'));

  // The first of an empty book, and in a book that lacks its end.
  cases.add('an empty book', [...start, ...ids.map((spread) => ({ op: 'remove_spread', spread }))], [pair(page, page)], [pair(page, page, { after: null })], 'undo', 'redo');
  addTried(cases, 'a missing end', [...start, { op: 'remove_spread', spread: ids.at(-1) }, pair(page, page)], 'undo');
  // By name, and what later operations do with its pages.
  const layout = random.pick(pages), key = Object.keys(pages.find(({ parameters }) => Object.keys(parameters).length)?.parameters ?? {})[0], holder = pages.find(({ parameters }) => Object.keys(parameters).includes(key));
  cases.add('reference', [...start, pair(page, page, { ...at, ref: 'a' }), pair(undefined, page, { after: '$a', ref: 'b' }), { op: 'switch_layout', spread: '$b', page: 'left', definition: layout.id }, { op: 'swap_pages', spread: '$b' }], 'undo', 'redo');
  if (holder) cases.add('reference', [...start, pair(page, { definition: holder.id }, { ...at, ref: 'a' }), { op: 'set_parameter', scope: 'spread', spread: '$a', page: 'right', key, value: holder.parameters[key].default }], 'undo', 'redo');
  cases.add('refused reference', [...start, pair(page, page, { ...at, ref: 'a' }), pair(page, page, { ...at, ref: 'a' })]);
  if (name === 'everything') cases.addSteps('an ID twice', [{ apply: [...start, pair(page, page, at)], random: 0 }, { apply: [pair(page, page, at)], random: 0 }, 'undo', 'redo']);
  const some = () => name === 'everything' ? filled(random.pick(pages), .3) : { definition: random.pick(pages).id };
  mixedHistory(cases, (now) => [pair(...(random.next() < .3 ? [undefined, some()] : [some(), page]) as [Json, Json], { after: random.pick([now.spreads[0], ...inner(now)].slice(0, -1)).id })]);
};

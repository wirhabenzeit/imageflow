import type { MakeCases, Step } from './cases';
import { layoutsOf } from './inserts';
import type { Op } from './operations';
import { editing, inner, mixedHistory, toFacingPages } from './sheets';
import type { Json } from '../shared';

export const swap_pages: MakeCases = (cases) => {
  const op = 'swap_pages', { random, book: { name, template } } = cases, book = cases.open().book, { project } = book, ids = project.spreads.map(({ id }) => id), spreads = inner(project);
  const swap = (spread: unknown): Op => ({ op, spread }), step = (...operations: Op[]): Step => ({ apply: operations, random: 0 }), split = spreads.filter((spread) => spread.split), whole = spreads.find((spread) => !spread.split)!;
  if (name === 'everything') {
    for (const operation of [{ op }, swap(5), swap(null), swap('a b'), swap('$'), { ...swap('half'), page: 'left' }, { ...swap('half'), cover: true }]) cases.add('malformed', [operation]);
    for (const spread of ['no_such_spread', '$none', 'cover']) cases.add('refused', [swap(spread)]);
    // `clash` keeps two pages while it shows a whole spread.
    cases.add('not split', [swap('clash')]);
  }
  for (const spread of [ids[0], whole.id]) cases.add('not split', [swap(spread)]);

  // A page and its contents, crops and photo sets go to the other side, which in `half` was blank.
  for (const { id } of name === 'everything' ? split : random.some(split, 3)) cases.add('pages', [swap(id)], 'undo', 'redo', [swap(id)]);
  if (split.length > 1) cases.add('several', [swap(split[0].id), swap(split[1].id), swap(split[0].id)], 'undo', 'redo');

  // States that the books here do not hold: what a page set aside goes with it, a key of a newer version beside the two
  // pages is lost, and pages that are the same change nothing although the answer says so. The format does not matter:
  // a split sheet has two pages to swap also in a book without facing pages.
  const { id, definition } = whole, photo = Object.keys(book.photoIndex)[0], one = Object.keys(template.spreads)[0];
  const page = (more: Json = {}): Json => ({ definition: one, params: {}, boxes: {}, elements: {}, ...more }), aside = (from: string, box: string) => ({ from, box, state: { photo, params: {} } });
  const halves = (left?: Json, right?: Json, more: Json = {}) => editing(id, (spread) => { Object.assign(spread, { definition, split: true, pages: { ...(left ? { left } : {}), ...(right ? { right } : {}) } }, more); });
  if (['everything', 'quirks', 'calendar'].includes(name)) {
    cases.addSteps('set aside', [halves(page(), page({ boxes: { b: { photo, params: {} } } }), { displaced: [aside('left', 'a'), aside('spread', 'b'), aside('right', 'c'), aside('left', 'd')] }), step(swap(id)), 'undo', 'redo', step(swap(id))]);
    cases.addSteps('a newer key', [editing(id, (spread) => { Object.assign(spread, { split: true, pages: { later: { keep: 1 }, left: page({ laterInPage: 2 }), right: page() }, displaced: [{ ...aside('left', 'a'), laterAside: 3 }] }); }), step(swap(id)), 'undo', 'redo']);
    cases.addSteps('blank', [halves(page({ definition: undefined, params: { kept: 1 } }), page()), step(swap(id)), 'undo']);
  }
  cases.addSteps('the same', [halves(page(), page()), step(swap(id)), 'undo', 'redo']);
  cases.addSteps('blank', [halves(undefined, page({ definition: undefined })), step(swap(id)), 'undo']);
  cases.addSteps('a layout that is gone', [halves(page(), page({ definition: 'gone' })), step(swap(id))]);

  // A layout for one side only, on that side and on the other one, where it may come from an older template.
  if (Object.hasOwn(template.spreads, 'leftOnly')) {
    const only = page({ definition: 'leftOnly' });
    for (const [left, right] of [[only, page()], [page(), only], [only, only], [only, undefined], [undefined, only], [only, page({ definition: 'gone' })], [page({ definition: 'gone' }), only]]) cases.addSteps('one side only', [halves(left, right), step(swap(id)), 'undo']);
  }

  // Together with what makes a sheet split.
  const start = toFacingPages(cases), { pages } = layoutsOf(template);
  if (start) {
    const pair = { op: 'insert_page_pair', ref: 'a', after: ids[0], pages: { left: { definition: pages[0].id }, right: {} } };
    cases.add('reference', [...start, pair, swap('$a'), { op: 'clear_page', spread: '$a', page: 'right' }, swap('$a')], 'undo', 'redo');
    cases.add('made split', [...start, { op: 'switch_layout', spread: id, page: 'left', definition: random.pick(pages.filter((layout) => !layout.sides)).id }, swap(id)], 'undo', 'redo');
    if (split.length) cases.add('refused at the end', [...start, swap(split[0].id), swap(ids[0])]);
  }
  mixedHistory(cases, (now) => { const chosen = random.some(inner(now).filter((spread) => spread.split), 1 + random.int(2)); return chosen.map((spread) => swap(spread.id)); });
};

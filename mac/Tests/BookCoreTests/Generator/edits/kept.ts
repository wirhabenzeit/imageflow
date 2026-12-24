// What the cases of the two commands for content set aside share: sheets that hold some.
import type { Json } from '../shared';
import { applying, hasCover, isVariant, placesOf, sheet, stored, whole } from './boxes';
import type { Cases, Step } from './cases';

export type Kept = { name: string; address: Json; box?: string; page?: string; item: Json; step: Step };

/** A shown box for each kind of content set aside: under a box no layout shows, on a hidden page, in the place of other content, and as a set. */
export function keptIn(cases: Cases): Kept[] {
  const { project, photoIndex } = cases.open().book, photos = Object.keys(photoIndex), texts = Object.keys(project.texts), id = whole(cases), template = cases.book.template;
  const boxes = Object.entries<Json>(template.spreads[project.spreads.find((spread) => spread.id === id)!.definition!]?.boxes ?? {});
  const photoBox = boxes.find(([, { type }]) => type === 'photo')?.[0], textBox = boxes.find(([, { type }]) => type === 'markdown')?.[0];
  if (!photoBox || !photos.length) return [];
  const last = photos.at(-1)!, address = { spread: id }, on = (edit: (state: Json) => void) => stored((project) => edit(sheet(project, id)));
  const kept: Kept[] = [
    { name: 'other box', address, box: photoBox, item: { location: 'spread', box: 'old_box', source: last }, step: on((state) => { state.boxes.old_box = { photo: last, crops: { photo: { centerX: .25, centerY: .5, zoom: 2 } }, params: { gone: 1 }, unknownKey: 'stays' }; }) },
    { name: 'hidden page', address, box: photoBox, item: { location: 'left', box: photoBox, source: last }, step: on((state) => { state.pages = { ...state.pages, left: { params: {}, elements: {}, boxes: { [photoBox]: { photo: last, params: { kept: 1 } } } } }; }) },
    { name: 'replaced', address, box: photoBox, item: { location: 'right', box: 'hero', source: last, displaced: 1 }, step: on((state) => { state.displaced = [photos[0], last, photos[0]].map((photo, n) => ({ from: 'right', box: 'hero', state: { photo, params: { n } } })); }) },
    { name: 'last replaced', address, box: photoBox, item: { location: 'spread', box: 'hero', source: last, displaced: 0 }, step: on((state) => { state.displaced = [{ from: 'spread', box: 'hero', state: { photo: last, params: {} } }]; }) },
    { name: 'kept set', address, box: photoBox, item: { location: 'left', box: 'gone', source: last }, step: on((state) => { state.pages = { ...state.pages, left: { params: {}, elements: {}, sets: { gone: ['gone-aaaaaaaa', 'gone-bbbbbbbb'] }, boxes: { 'gone-aaaaaaaa': { photo: last, params: {} }, 'gone-bbbbbbbb': { photo: photos[0], params: {} } } } }; }) },
  ];
  if (textBox && texts.length) kept.push({ name: 'text', address, box: textBox, item: { location: 'spread', box: 'old_text', source: texts[0] }, step: on((state) => { state.boxes.old_text = { text: texts[0], params: {} }; }) });
  if (hasCover(cases)) kept.push({ name: 'cover', address: { cover: true }, box: 'hero', item: { location: 'spread', box: 'old_box', source: last },
    step: stored((project) => { project.cover = { definition: 'wrapPhoto', params: {}, elements: {}, boxes: { hero: { photo: photos[0], params: { stays: 1 } }, old_box: { photo: last, params: {} } } }; }) });
  // A page of a split spread, with content for the spread as a whole.
  const paged = placesOf(project, template).find(({ address, type, set }) => address.page && type === 'photo' && !set && address.spread !== id);
  if (paged) kept.push({ name: 'page', address: { spread: paged.address.spread }, page: paged.address.page, box: paged.address.box, item: { location: 'spread', box: 'wide', source: last },
    step: stored((project) => { sheet(project, paged.address.spread!).boxes.wide = { photo: last, params: {} }; }) });
  return isVariant(cases.book) ? kept.filter(({ name }) => ['other box', 'cover', 'page'].includes(name)) : kept;
}
export const target = ({ box, page }: Kept) => ({ ...(page ? { page } : {}), box });
export const emptied = (kept: Kept) => applying({ op: 'clear_box', ...kept.address, ...target(kept) });
/** What a command refuses whatever it does with the item. */
export function refusedItems(cases: Cases, op: string, more: Json = {}): void {
  const [kept] = keptIn(cases);
  if (!kept) return;
  for (const [address, item] of [[{ spread: 'none' }, {}], [{}, { source: 'none' }], [{}, { box: 'none' }], [{}, { location: 'right' }], [{}, { displaced: 0 }], [{ spread: undefined, cover: true }, {}]])
    cases.addSteps('not set aside', [kept.step, applying({ op, ...kept.address, item: { ...kept.item, ...item }, ...more, ...address })]);
}
const item = { location: 'spread', box: 'b', source: 's' };
export const malformedItems: Json[] = [{}, { spread: 'a' }, { item }, { spread: 'a', cover: true, item }, { spread: 'a', item, more: 1 }, { spread: 'a', item: 5 }, { spread: 'a', item: { ...item, location: 'top' } }, { spread: 'a', item: { ...item, more: 1 } },
  { spread: 'a', item: { ...item, box: 'a b' } }, { spread: 'a', item: { box: 'b' } }, ...[-1, 1.5, '1', null, 1e300, -1.5].map((displaced) => ({ spread: 'a', item: { ...item, displaced } }))];

// What the cases of the box commands share, and histories in which these commands follow each other.
import { withDefaultCover } from '../../../../../src/default-cover';
import type { Project, ProjectFiles } from '../../../../../src/project';
import type { Json } from '../shared';
import { History } from './cases';
import type { Cases, MakeCases, Step } from './cases';
import { shown } from './operations';
import type { Address, Op } from './operations';

export type SetAddress = Address & { items: string[]; max?: number };
/** A box that a state shows: a fixed one, or an item of a set. */
export type Place = { address: Address; type: 'photo' | 'markdown'; state: Json; definition: string; set?: string };

export function placesOf(project: Project, template: Json): Place[] {
  return project.spreads.flatMap((spread) => shown(spread).flatMap(([page, state]) => Object.entries<Json>(template.spreads[state.definition]?.boxes ?? {}).flatMap(([id, { type }]) => {
    const place = (box: string, more = {}) => ({ address: { spread: spread.id, ...(page ? { page } : {}), box }, state: state.boxes[box], definition: state.definition, ...more });
    return type === 'photoSet' ? (state.sets?.[id] ?? []).map((key: string) => ({ ...place(key, { set: id }), type: 'photo' as const })) : [{ ...place(id), type }];
  })));
}
export function setsOf(project: Project, template: Json): SetAddress[] {
  return project.spreads.flatMap((spread) => shown(spread).flatMap(([page, state]) => Object.entries<Json>(template.spreads[state.definition]?.boxes ?? {}).filter(([, { type }]) => type === 'photoSet')
    .map(([box, { max }]) => ({ spread: spread.id, ...(page ? { page } : {}), box, items: state.sets?.[box] ?? [], max }))));
}
/** Where a set is, without what is in it. */
export const setAt = ({ spread, page, box }: SetAddress): Address => ({ spread, ...(page ? { page } : {}), box });

/** The book changed so that a state is as no command (of those there are) makes it. */
export const stored = (edit: (project: Json) => void): Step => ({ record: {}, edit: ({ project }) => edit(project) });
export const sheet = (project: Json, id: string): Json => project.spreads.find((spread: Json) => spread.id === id);
/** The first spread shown whole; its layout and boxes can be replaced. */
export const whole = (cases: Cases): string => { const { spreads } = cases.open().book.project; return (spreads.find((spread) => !spread.split) ?? spreads[0]).id; };
/** The starter in another print format. Boxes do not depend on that, so it has fewer cases. */
export const isVariant = ({ name }: { name: string }) => ['inside-covers', 'single-pages', 'single-sheets'].includes(name);
/** Whether the book has a cover that commands can change: a format with one, which the book is in. */
export const hasCover = (cases: Cases) => !!withDefaultCover(cases.open().book.project, cases.book.template).cover;
/** That spread with a photo set of these items. Where the layout shows none, the set is kept for another one. */
export function withSet(cases: Cases, keys: string[], definition?: string): { address: Address; step: Step } {
  const spread = whole(cases), photos = Object.keys(cases.open().book.photoIndex);
  return { address: { spread, box: 'days' }, step: stored((project) => {
    const state = sheet(project, spread);
    if (definition) state.definition = definition;
    if (keys.length) { state.sets = { days: keys }; keys.forEach((key, n) => { state.boxes[key] = { photo: photos[n % photos.length], params: {} }; }); }
  }) };
}
export const applying = (...operations: unknown[]): Step => ({ apply: operations, random: 0 });
/** The cover layout with texts, which only another format of the starter's template has. */
export const jacket = [{ op: 'select_format', format: 'blurbJacket' }, { op: 'switch_layout', cover: true, definition: 'jacket' }];
export const hasJacket = ({ template }: { template: Json }) => !!template.coverLayouts?.jacket;

/** A command that finds something to do, or now and then one that is refused. */
function anyBoxCommand(cases: Cases, { project, photoIndex }: ProjectFiles): Op {
  const { pick: make, random: { pick, next, int, some } } = cases, template = make.template, places = placesOf(project, template), sets = setsOf(project, template), filled = sets.filter(({ items }) => items.length);
  const photos = Object.keys(photoIndex), texts = Object.keys(project.texts), kind = next(), cover = hasCover(cases) && next() < .1;
  if (kind < .3 && sets.length) {
    const set = pick(sets), before = set.items.length && next() < .5 ? { before: pick(set.items) } : {};
    return { op: 'add_set_items', ...setAt(set), sources: some(photos, 1 + int(3)), ...before };
  }
  if (kind < .4 && filled.length) { const set = pick(filled); return { op: 'move_set_item', ...setAt(set), item: pick(set.items), before: next() < .3 ? null : pick(set.items) }; }
  if (kind < .47 && filled.length) { const set = pick(filled); return { op: 'remove_set_item', ...setAt(set), item: pick(set.items) }; }
  const { address, type, state } = pick(places), box = cover ? { cover: true, box: 'hero' } : address;
  if (kind < .65 && (cover || type === 'photo') || !texts.length) return { op: 'assign_source', ...box, kind: 'photo', source: pick(photos) };
  if (kind < .7) return { op: 'assign_source', ...address, kind: type === 'photo' ? 'photo' : 'text', source: pick(type === 'photo' ? photos : texts) };
  if (kind < .8) return { op: 'clear_box', ...(filled.length && next() < .2 ? setAt(pick(filled)) : box) };
  if (kind < .86) return make.swap(project);
  const pictures = places.filter((place) => place.state?.photo && Object.hasOwn(photoIndex, place.state.photo)), target = pictures.length && !state?.photo ? pick(pictures).address : address;
  return { op: 'set_crop', ...target, centerX: next(), centerY: int(101) / 100, zoom: 1 + int(40) / 10, ...(next() < .5 ? { rotation: pick([0, 90, 180, 270]) } : {}), ...(next() < .3 ? { mirror: next() < .5 } : {}) };
}

export const box_histories: MakeCases = (cases, amounts) => {
  const { next, int, pick } = cases.random, everything = cases.book.name === 'everything';
  for (let n = 0; n < Math.ceil(amounts.drags / 4); n++) {
    const history = new History(cases.open());
    if (!everything && cases.book.template.spreads.dayByDay) history.record({}, (files) => { sheet(files.project, whole(cases)).definition = 'dayByDay'; });
    for (let i = everything ? 10 : isVariant(cases.book) ? 6 : 8; i > 0; i--) {
      const r = next(), book = history.session.book;
      if (r < .75) history.apply(Array.from({ length: 1 + int(2) }, () => anyBoxCommand(cases, book)));
      else if (r < .8) history.apply(cases.random.some(cases.pick.switches(book, 6).filter(({ refused }) => !refused), 1).map(({ op }) => op));
      else pick([() => history.undo(), () => history.undo(), () => history.redo()])();
    }
    cases.addSteps('boxes', history.steps);
  }
};

import type { MakeCases } from './cases';
import { applying, sheet, stored, whole, withSet } from './boxes';
import { emptied, keptIn, malformedItems, refusedItems, target } from './kept';

export const place_kept: MakeCases = (cases) => {
  const op = 'place_kept', to = { box: 'b' }, item = { location: 'spread', box: 'b', source: 's' };
  if (cases.book.name === 'starter') for (const fields of [...malformedItems.map((fields) => ({ ...fields, to })), { spread: 'a', item }, { spread: 'a', item, to: { page: 'top', box: 'b' } }, { spread: 'a', item, to: { spread: 'a', box: 'b' } }, { spread: 'a', item, to, swap: false },
    { cover: true, item, to: { page: 'left', box: 'b' } }]) cases.add('malformed', [{ op, ...fields }]);
  const all = keptIn(cases);
  for (const kept of all) {
    const place = { op, ...kept.address, item: kept.item, to: target(kept) };
    // Into the empty box; the second time it is no longer set aside.
    cases.addSteps(kept.name, [kept.step, emptied(kept), applying(place), 'undo', 'redo', applying(place)]);
    cases.addSteps(kept.name + ', box filled', [kept.step, applying(place), applying({ ...place, swap: true }), 'undo', 'redo']);
  }
  refusedItems(cases, op, { to: { box: 'hero' } });
  const [kept] = all;
  if (!kept) return;
  for (const to of [{ box: 'none' }, { box: kept.box, page: 'left' }, { box: 'old_box' }]) cases.addSteps('no such box', [kept.step, applying({ op, ...kept.address, item: kept.item, to })]);
  const text = all.find(({ name }) => name === 'text');
  if (text) cases.addSteps('other kind', [kept.step, text.step, applying({ op, ...kept.address, item: kept.item, to: target(text) }), applying({ op, ...text.address, item: text.item, to: target(kept) })]);
  const { template } = cases.book, withDays = Object.entries<any>(template.spreads).find(([, { boxes }]) => boxes.days?.type === 'photoSet')?.[0];
  if (withDays) {
    const { step } = withSet(cases, ['days-aaaaaaaa'], withDays);
    // An item of a set, and the set, are no boxes of their own.
    for (const box of ['days', 'days-aaaaaaaa']) cases.addSteps('set', [step, kept.step, applying({ op, ...kept.address, item: kept.item, to: { box } }), applying({ op, ...kept.address, item: kept.item, to: { box }, swap: true })]);
  }
  cases.addSteps('layout gone', [kept.step, stored((project) => { sheet(project, whole(cases)).definition = 'dropped'; }), applying({ op, ...kept.address, item: kept.item, to: target(kept) })]);
};

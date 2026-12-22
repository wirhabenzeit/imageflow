import type { MakeCases } from './cases';
import { applying, setAt, setsOf, sheet, stored, whole, withSet } from './boxes';

export const remove_set_item: MakeCases = (cases) => {
  const op = 'remove_set_item', { project } = cases.open().book, name = cases.book.name, remove = (address: object, item: unknown) => ({ op, ...address, item });
  if (name === 'starter') for (const operation of [{ op, spread: 'a', box: 'b' }, remove({ spread: 'a', box: 'b' }, 'a b'), remove({ cover: true, box: 'b' }, 'a'), { ...remove({ spread: 'a', box: 'b' }, 'a'), before: 'b' }]) cases.add('malformed', [operation]);
  // From a set that is shown, or kept where the template has no layout for it. With the last item the set goes.
  const { address, step } = withSet(cases, ['days-aaaaaaaa', 'days-bbbbbbbb'], cases.book.template.spreads.dayByDay && 'dayByDay');
  cases.addSteps('remove', [step, applying(remove(address, 'days-aaaaaaaa')), applying(remove(address, 'days-bbbbbbbb')), 'undo', 'undo', 'redo', 'redo']);
  cases.addSteps('refused', [step, applying(remove(address, 'days-aaaaaaaa'), remove(address, 'days-aaaaaaaa')), applying(remove(address, 'days-aaaaaaab')), applying(remove({ ...address, box: 'nights' }, 'days-aaaaaaaa'))]);
  if (name === 'starter') {
    const kept = withSet(cases, ['days-aaaaaaaa', 'days-bbbbbbbb']), spread = whole(cases);
    cases.addSteps('kept set', [kept.step, applying(remove(address, 'days-bbbbbbbb')), 'undo']);
    // A box of the layout comes before a set of the same ID here.
    cases.addSteps('refused', [stored((project) => { const state = sheet(project, spread); state.sets = { hero: ['k1'] }; state.boxes.k1 = { ...state.boxes.hero }; }), applying(remove({ spread, box: 'hero' }, 'k1'))]);
    cases.addSteps('layout gone', [withSet(cases, ['days-aaaaaaaa', 'days-bbbbbbbb'], 'dropped').step, applying(remove(address, 'days-aaaaaaaa')), applying(remove({ ...address, box: 'nights' }, 'days-bbbbbbbb'))]);
  }
  if (name !== 'everything') return;
  for (const set of setsOf(project, cases.book.template).filter(({ items }) => items.length)) cases.add('stored content', [remove(setAt(set), set.items.at(-1)!)], 'undo');
  const days = sheet(project, 'days').sets.days;
  cases.add('refused', [remove({ spread: 'days', box: 'days' }, days[0].slice(0, -1))]);
  cases.add('refused', [remove({ spread: 'pages', box: 'days' }, days[0])]);
  cases.add('refused', [remove({ spread: 'odd', box: 'strip' }, 'strip-1')]);
  cases.addSteps('blank page', [stored((project) => { delete sheet(project, 'pages').pages.right.definition; }), applying(remove({ spread: 'pages', page: 'right', box: 'days' }, sheet(project, 'pages').pages.right.sets.days[0])), applying(remove({ spread: 'pages', page: 'right', box: 'strip' }, 'a')), 'undo']);
};
